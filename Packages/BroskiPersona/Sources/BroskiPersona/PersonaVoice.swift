import Accelerate
@preconcurrency import AVFoundation
import Observation

/// Gives a persona a voice and animates it in sync with what it says.
///
/// Two ways in:
/// - `say(_:)` speaks text with the best installed on-device voice (free, offline, real time).
/// - `enqueue(_:)` / `enqueuePCM16(_:sampleRate:)` play streamed audio as it arrives, for a
///   real-time AI voice (OpenAI Realtime, ElevenLabs, Gemini Live and similar all stream PCM chunks).
///
/// Every buffer is analysed before it plays (loudness in 10 ms steps) and the animation reads that
/// timeline against the player's own clock, so syllables land exactly on time, even when a stream
/// stutters. The engine turns the loudness into motion: the head swells and nods on syllables, the
/// eyes pop and glow, and the gradient flows.
@MainActor
@Observable
public final class PersonaVoice {
    private let persona: PersonaEngine
    @ObservationIgnored private let playback = SpeechPlayback()
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()

    /// Create one per engine and keep it (it wires itself into the engine's speech animation).
    public init(engine: PersonaEngine) {
        persona = engine
        let playback = playback
        engine.speechLevel = { playback.levelNow() }
    }

    /// Speak `text` with the on-device voice. Interrupts anything already playing.
    public func say(_ text: String) {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice
        utterance.prefersAssistiveTechnologySettings = false
        synthesizer.write(utterance, toBufferCallback: Self.writer(into: playback))
    }

    /// Queue a chunk of streamed audio (any PCM format; it's converted as needed). Chunks play back
    /// to back; a gap in the stream becomes a pause.
    public nonisolated func enqueue(_ buffer: AVAudioPCMBuffer) {
        playback.enqueue(buffer)
    }

    /// Queue a chunk of 16-bit little-endian mono PCM, the format most real-time voice APIs stream
    /// (OpenAI Realtime sends 24 kHz, base64-encoded: decode it and pass the bytes here).
    public nonisolated func enqueuePCM16(_ data: Data, sampleRate: Double = 24_000) {
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let out = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = frames
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<Int(frames) { out[i] = Float(Int16(littleEndian: samples[i])) / 32768 }
        }
        playback.enqueue(buffer)
    }

    /// Start the microphone for a voice conversation: 24 kHz mono 16-bit PCM in ~40 ms chunks,
    /// with echo cancellation against the persona's own voice (voice processing on the shared audio
    /// engine). While `muted`, chunks are silence so a full-duplex session's clock keeps running.
    /// Throws if microphone access is denied or the input can't start.
    public func startMicrophone(_ onChunk: @escaping @Sendable (Data) -> Void) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw MicrophoneError.denied }
        try await playback.startMicrophone(onChunk)
    }

    public func stopMicrophone() {
        playback.stopMicrophone()
    }

    public var isMicrophoneMuted: Bool {
        get { playback.isMuted }
        set { playback.isMuted = newValue }
    }

    public enum MicrophoneError: Error { case denied, unavailable }

    /// Stop talking now.
    public func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        playback.stop()
    }

    /// The highest-quality installed voice for the current language (premium > enhanced > default).
    private static var bestVoice: AVSpeechSynthesisVoice? {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        let prefix = String(language.prefix(2))
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(prefix) }
        return voices.max { a, b in
            if a.quality != b.quality { return a.quality.rawValue < b.quality.rawValue }
            return (a.language == language ? 1 : 0) < (b.language == language ? 1 : 0)
        } ?? AVSpeechSynthesisVoice(language: language)
    }

    // Built outside the main actor: the synthesizer calls it on its own queue.
    private nonisolated static func writer(into playback: SpeechPlayback) -> (AVAudioBuffer) -> Void {
        { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
            playback.enqueue(pcm)
        }
    }
}

/// Plays queued PCM and keeps a loudness timeline in step with it. Buffers arrive on whatever queue
/// the voice source uses; all audio work happens on one serial queue that the main thread never
/// waits on (starting the engine can itself wait on the main thread). The animation reads the level
/// on the main thread under a brief lock that's never held across an audio call.
final class SpeechPlayback: @unchecked Sendable {
    private let queue = DispatchQueue(label: "broski.speech", qos: .userInteractive)
    private let audio = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    // Owned by `queue`.
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var carry: [Float] = []
    #if os(iOS)
    private var sessionReady = false
    #endif
    // Shared with the main thread, under `lock`.
    private let lock = NSLock()
    /// Loudness (dBFS) per 10 ms hop, indexed by the player's sample time.
    private var timeline: [Float] = []
    private var scheduledEnd: AVAudioFramePosition = 0
    private var hop = 480

    // Microphone (owned by `queue`, except `muted`).
    private var micConverter: AVAudioConverter?
    private var micOn = false
    private let muteLock = NSLock()
    private var muted = false
    var isMuted: Bool {
        get { muteLock.lock(); defer { muteLock.unlock() }; return muted }
        set { muteLock.lock(); muted = newValue; muteLock.unlock() }
    }

    init() {
        audio.attach(player)
        // macOS (and iOS on a route change) stops the engine when the audio hardware is reconfigured,
        // e.g. when another app or a second engine grabs the microphone, or the output device changes.
        // Rewire and restart, or the persona falls silent until relaunch.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio,
                                               queue: nil) { [weak self] _ in
            self?.queue.async { self?.recoverFromConfigurationChange() }
        }
    }

    private func recoverFromConfigurationChange() {
        AudioLog.write("configuration change (running=\(audio.isRunning), mic=\(micOn))")
        player.stop()
        format = nil   // the next chunk reconnects the player for the new hardware format
        carry.removeAll()
        withState { $0.timeline.removeAll(); $0.scheduledEnd = 0 }
        if micOn {
            audio.prepare()
            do { try audio.start() } catch { AudioLog.write("restart after change failed: \(error)") }
        }
    }

    func startMicrophone(_ onChunk: @escaping @Sendable (Data) -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.beginMicrophone(onChunk)
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    func stopMicrophone() {
        queue.async {
            guard self.micOn else { return }
            self.micOn = false
            self.audio.inputNode.removeTap(onBus: 0)
            let wasRunning = self.audio.isRunning
            self.audio.stop()
            try? self.audio.inputNode.setVoiceProcessingEnabled(false)
            self.player.stop()
            self.withState { $0.timeline.removeAll(); $0.scheduledEnd = 0 }
            if wasRunning { try? self.audio.start() }
        }
    }

    private func beginMicrophone(_ onChunk: @escaping @Sendable (Data) -> Void) throws {
        guard !micOn else { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        sessionReady = true
        #endif
        // Voice processing (echo cancellation) must be switched on with the engine stopped; the
        // player's output then runs through the same unit, so the mic doesn't hear the persona.
        audio.stop()
        player.stop()
        withState { $0.timeline.removeAll(); $0.scheduledEnd = 0 }
        let input = audio.inputNode
        try? input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target)
        else { throw PersonaVoice.MicrophoneError.unavailable }
        micConverter = converter
        let muteLock = muteLock
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.04), format: format) { [weak self] buffer, _ in
            guard let self, let data = self.convertMicrophone(buffer, converter: converter, target: target) else { return }
            muteLock.lock()
            let silent = self.muted
            muteLock.unlock()
            onChunk(silent ? Data(count: data.count) : data)
        }
        audio.prepare()
        do { try audio.start() } catch {
            AudioLog.write("microphone engine start failed: \(error)")
            throw error
        }
        micOn = true
        AudioLog.write("microphone on: \(format.sampleRate) Hz, \(format.channelCount) ch, voice processing \(input.isVoiceProcessingEnabled)")
    }

    private nonisolated func convertMicrophone(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter,
                                               target: AVAudioFormat) -> Data? {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return nil }
        return Data(bytes: samples, count: Int(out.frameLength) * 2)
    }

    func enqueue(_ input: AVAudioPCMBuffer) {
        // The source may reuse its buffer, so take a copy before hopping queues.
        guard let copy = Self.copy(input) else { return }
        queue.async { self.play(copy) }
    }

    func stop() {
        queue.async {
            self.player.stop()
            self.carry.removeAll()
            self.withState { $0.timeline.removeAll(keepingCapacity: true); $0.scheduledEnd = 0 }
        }
    }

    /// The voice's loudness right now (dBFS), or nil when nothing is playing.
    func levelNow() -> Double? {
        guard let t = currentSampleTime(), t >= 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard t < scheduledEnd else { return nil }
        let index = Int(t) / hop
        return index < timeline.count ? Double(timeline[index]) : nil
    }

    // MARK: Queue work

    private func play(_ input: AVAudioPCMBuffer) {
        guard let buffer = prepare(input) else { return }
        let rate = buffer.format.sampleRate
        let now = currentSampleTime()

        // Long idle since the last chunk: restart the clock rather than log a long silence.
        if let now, now > withState({ $0.scheduledEnd }) + AVAudioFramePosition(rate) {
            player.stop()
            player.play()
            carry.removeAll()
            withState { $0.timeline.removeAll(keepingCapacity: true); $0.scheduledEnd = 0 }
        }
        // Behind the clock (first chunk, or the stream paused)? Start this chunk just ahead of now,
        // and fill the timeline's gap with silence.
        // Keep latency low. A live stream is continuous (silence included) and arrives with jitter:
        // a late chunk restarts just ahead of the clock, then the delayed ones land in a burst and
        // queue behind it, and with no gaps in the stream that backlog would never drain. So when
        // more than a quarter second is queued, drop silent chunks (never speech) to catch up.
        if let clock = currentSampleTime() {
            let backlog = withState { $0.scheduledEnd } - clock
            if backlog > AVAudioFramePosition(rate * 0.25), Self.isSilent(buffer) { return }
        }
        let start = (currentSampleTime() ?? 0) + AVAudioFramePosition(rate * 0.06)
        let gap = withState { state -> Int in
            let gap = max(0, Int(start - state.scheduledEnd))
            if gap > 0 { state.scheduledEnd = start }
            return gap
        }
        if gap > 0 { appendSilence(frames: gap) }

        let at = withState { $0.scheduledEnd }
        player.scheduleBuffer(buffer, at: AVAudioTime(sampleTime: at, atRate: rate))
        appendLevels(buffer)
        withState { $0.scheduledEnd += AVAudioFramePosition(buffer.frameLength) }
    }

    /// Converts to deinterleaved float (what the player and the meter want) and makes sure the
    /// player is wired for this format and running.
    private func prepare(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: input.format.sampleRate,
                                         channels: input.format.channelCount, interleaved: false)
        else { return nil }
        var buffer = input
        if input.format != target {
            if converter?.inputFormat != input.format || converter?.outputFormat != target {
                converter = AVAudioConverter(from: input.format, to: target)
            }
            guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: input.frameLength)
            else { return nil }
            do { try converter.convert(to: out, from: input) } catch { return nil }
            buffer = out
        }

        if format != target {
            // A new voice format: rewire, and start a fresh timeline.
            player.stop()
            audio.disconnectNodeOutput(player)
            audio.connect(player, to: audio.mainMixerNode, format: target)
            format = target
            carry.removeAll()
            withState { $0.hop = max(1, Int(target.sampleRate / 100)); $0.timeline.removeAll(); $0.scheduledEnd = 0 }
        }
        #if os(iOS)
        if !sessionReady {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP])
            try? session.setActive(true)
            sessionReady = true
        }
        #endif
        if !audio.isRunning {
            audio.prepare()
            do { try audio.start() } catch {
                AudioLog.write("playback engine start failed: \(error)")
                return nil
            }
        }
        if !player.isPlaying {
            player.play()
            carry.removeAll()
            withState { $0.timeline.removeAll(); $0.scheduledEnd = 0 }
        }
        return buffer
    }

    private static func isSilent(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let channel = buffer.floatChannelData?[0] else { return false }
        for i in 0..<Int(buffer.frameLength) where abs(channel[i]) > 0.004 { return false }
        return true
    }

    private func appendSilence(frames: Int) {
        let hop = withState { $0.hop }
        let total = carry.count + frames
        withState { $0.timeline.append(contentsOf: repeatElement(-100, count: total / hop)) }
        carry = Array(repeating: 0, count: total % hop)
    }

    private func appendLevels(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let hop = withState { $0.hop }
        carry.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        var levels: [Float] = []
        var start = 0
        while carry.count - start >= hop {
            var rms: Float = 0
            carry.withUnsafeBufferPointer { p in
                vDSP_rmsqv(p.baseAddress! + start, 1, &rms, vDSP_Length(hop))
            }
            levels.append(20 * log10(max(rms, 1e-5)))
            start += hop
        }
        carry.removeFirst(start)
        withState { $0.timeline.append(contentsOf: levels) }
    }

    // MARK: Helpers

    private struct State {
        var timeline: [Float]
        var scheduledEnd: AVAudioFramePosition
        var hop: Int
    }

    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        var state = State(timeline: timeline, scheduledEnd: scheduledEnd, hop: hop)
        timeline = []   // avoid a copy while `body` mutates
        let result = body(&state)
        timeline = state.timeline
        scheduledEnd = state.scheduledEnd
        hop = state.hop
        return result
    }

    private func currentSampleTime() -> AVAudioFramePosition? {
        guard player.isPlaying, let node = player.lastRenderTime,
              let time = player.playerTime(forNodeTime: node) else { return nil }
        return time.sampleTime
    }

    private static func copy(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let out = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength) else { return nil }
        out.frameLength = input.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        for (s, t) in zip(source, target) {
            guard let from = s.mData, let to = t.mData else { continue }
            memcpy(to, from, Int(min(s.mDataByteSize, t.mDataByteSize)))
        }
        return out
    }
}

/// A small diagnostics log for audio failures (no audio or transcripts), in the app's temporary
/// directory (on the Mac: ~/Library/Containers/com.joeblau.broski/Data/tmp/audio.log).
enum AudioLog {
    private static let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio.log")
    private static let lock = NSLock()

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        lock.lock()
        defer { lock.unlock() }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
