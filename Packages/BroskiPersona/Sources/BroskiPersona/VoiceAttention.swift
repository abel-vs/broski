import Accelerate
import AVFoundation
import Observation

@Observable @MainActor
public final class VoiceAttention {
    public enum Status { case off, starting, listening, denied, unavailable }
    public private(set) var status = Status.off
    public var isOn: Bool { status == .starting || status == .listening }

    private let persona: PersonaEngine
    private var capture: AVAudioEngine?
    private var generation = 0
    private var dynamics = VoiceDynamics()
    #if DEBUG
    private var lastLog = Date.distantPast
    #endif
    private var monitor: Task<Void, Never>?
    #if os(iOS)
    private var ownsSession = false
    #endif

    public init(engine: PersonaEngine) { persona = engine }

    public func toggle() {
        if isOn { stop(); return }
        generation += 1
        let id = generation
        status = .starting
        Task { [self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard generation == id else { return }
            guard allowed else { status = .denied; return }
            do {
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                ownsSession = true
                #endif
                let audio = AVAudioEngine()
                let input = audio.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else {
                    fail()
                    return
                }
                capture = audio
                input.installTap(onBus: 0, bufferSize: 2048, format: nil,
                                 block: Self.meter { [weak self] level, dt in
                    Task { @MainActor in
                        guard let self, self.generation == id, self.status == .listening else { return }
                        self.persona.voiceResponse = self.dynamics.sample(level: level, duration: dt)
                        #if DEBUG
                        if Date().timeIntervalSince(self.lastLog) > 1 {
                            self.lastLog = Date()
                            print("[broski] mic level", String(format: "%.1f dBFS", level))
                        }
                        #endif
                    }
                })
                try audio.start()
                status = .listening
                #if DEBUG
                print("[broski] mic started:", format)
                #endif
                monitor = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard let self, self.generation == id else { return }
                        if !audio.isRunning { self.fail(); return }
                    }
                }
            } catch {
                #if DEBUG
                print("[broski] mic failed:", error)
                #endif
                fail()
            }
        }
    }

    // Only scalar levels cross from the audio callback to the animation.
    private nonisolated static func meter(_ report: @escaping @Sendable (Double, Double) -> Void) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            var rms: Float = 0
            vDSP_rmsqv(data[0], vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
            report(20 * log10(max(Double(rms), 0.0001)), Double(buffer.frameLength) / buffer.format.sampleRate)
        }
    }

    private func fail() {
        stop()
        status = .unavailable
    }

    public func stop() {
        generation += 1
        monitor?.cancel()
        monitor = nil
        capture?.stop()
        capture?.inputNode.removeTap(onBus: 0)
        capture = nil
        #if os(iOS)
        if ownsSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsSession = false
        }
        #endif
        dynamics = VoiceDynamics()
        persona.voiceResponse = PoseDelta()
        status = .off
    }
}
