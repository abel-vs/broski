import AVFoundation
import Foundation
import Observation

/// A live, full-duplex voice conversation with OpenAI's GPT Live (`gpt-live-1`), spoken through a
/// persona. The call runs over WebRTC, straight to OpenAI: the microphone goes up and the model's
/// voice comes down through WebRTC's own low-latency audio path (capture, echo cancellation, jitter
/// buffer, playout), so there's no app-side playback queue. Session events (transcripts, expression
/// decisions) arrive on the `oai-events` data channel; the persona animates from the voice's live
/// loudness. Interruptions are handled by the model: talk over it and it stops.
///
/// A `session.thinking.append` cue makes it say something unprompted.
///
/// This connects with an API key directly, which is right for local development only. A shipping
/// app should mint short-lived grants on a server and connect through a relay, as the chess app does.
@MainActor
@Observable
public final class GPTLive {
    public enum Status: Equatable {
        case off, connecting, live
        case failed(String)
    }

    public private(set) var status = Status.off
    /// What the persona is saying (the current turn).
    public private(set) var transcript = ""
    /// What it last heard you say.
    public private(set) var heard = ""
    /// The microphone couldn't start (permission denied or no input): the call can talk but not hear.
    public private(set) var micUnavailable = false
    public var isOn: Bool { status == .connecting || status == .live }

    /// Mute your microphone without ending the call.
    public var isMuted = false {
        didSet { rtc?.isMicrophoneEnabled = !isMuted }
    }

    /// GPT Live voice, e.g. meridian, marin, cedar, vesper, ballad, ash, coral, sage.
    public var voiceName = "meridian"

    /// Let the Decisions API pick expressions and head moves in step with the conversation: what the
    /// persona says (smile at a joke, think, look surprised) and how it reacts while you talk.
    /// Applies to the next call.
    public var expressive = true
    /// The last reaction the Decisions API picked (for display), e.g. "smile".
    public private(set) var lastReaction: String?

    private let voice: PersonaVoice
    private let persona: PersonaEngine
    @ObservationIgnored private var rtc: LiveRTC?
    /// The persona's usual loudness source (local speech), restored after the call.
    @ObservationIgnored private var savedSpeechLevel: (() -> Double?)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var lastTranscriptAt = Date.distantPast
    @ObservationIgnored private var reactions = ReactionDirector()
    @ObservationIgnored private var greeted = false

    public init(voice: PersonaVoice, engine: PersonaEngine) {
        self.voice = voice
        persona = engine
    }

    /// The API key from the environment (`OPENAI_API_KEY`), for local development.
    public static var environmentKey: String? {
        let key = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

    /// Start a call. `greet` makes the persona open with a short hello.
    public func start(apiKey: String? = GPTLive.environmentKey, greet: Bool = true) {
        guard !isOn else { return }
        guard let apiKey else {
            status = .failed("No OpenAI API key (set OPENAI_API_KEY)")
            return
        }
        generation += 1
        let id = generation
        status = .connecting
        transcript = ""
        heard = ""
        micUnavailable = false
        lastReaction = nil
        reactions = ReactionDirector()
        greeted = false

        // Local speech and the call's audio would talk over each other.
        voice.stop()
        let rtc = LiveRTC()
        self.rtc = rtc
        rtc.isMicrophoneEnabled = !isMuted
        rtc.onEvent = { [weak self] event in
            guard let self, self.generation == id, let type = event["type"] as? String else { return }
            self.handle(type, event, id: id, greet: greet)
        }
        rtc.onOpen = { [weak self] in
            guard let self, self.generation == id else { return }
            self.went(live: id, greet: greet)
        }
        rtc.onClosed = { [weak self] reason in
            guard let self, self.generation == id else { return }
            if let reason { self.fail(reason) } else { self.finish() }
        }
        savedSpeechLevel = persona.speechLevel
        persona.speechLevel = { [weak rtc] in rtc?.level }
        let session = (try? JSONSerialization.data(withJSONObject: sessionConfig())) ?? Data()
        Task { [weak self] in
            do {
                try await Self.checkMicrophone()
            } catch {
                self?.micUnavailable = true
            }
            do {
                try await rtc.connect(apiKey: apiKey, session: session)
            } catch {
                guard let self, self.generation == id else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    /// End the call.
    public func stop() {
        guard rtc != nil || isOn else { return }
        if status == .live { rtc?.send(["type": "session.close"]) }
        let closing = rtc
        rtc = nil   // let the close frame go out before hanging up
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            closing?.close()
        }
        finish()
    }

    /// Prompt it to say something (a typed line from you, or an app event), as a transient cue.
    public func cue(_ text: String) {
        guard status == .live else { return }
        rtc?.send(["type": "session.thinking.append", "content": text, "delegation_id": NSNull()])
    }

    // MARK: Private

    private func sessionConfig() -> [String: Any] {
        let who = persona.character.isPiece
            ? "\(persona.character.title), a cheerful, cheeky chess \(persona.character.rawValue) with big glowing eyes"
            : "Broski, a friendly, playful character with a glowing head and big expressive eyes"
        return [
            "model": "gpt-live-1",
            "instructions": [
                "You are \(who), living in the Broski app. You're on a live voice call with the user.",
                "Speak naturally and briefly: one or two short sentences at a time, warm and a little funny.",
                "Listen while speaking; if the user talks over you, stop and respond to them.",
                "You love chess, but chat about anything. Never invent facts you can't know, like the user's board.",
            ].joined(separator: " "),
            "audio": ["output": ["voice": voiceName]],
            "triggers": expressive ? ReactionDirector.triggers : [],
        ]
    }

    /// The events channel is open: the call is live. The greeting waits for `session.started` (a cue
    /// sent before the session is ready can be dropped), with a fallback in case that never comes.
    private func went(live id: Int, greet: Bool) {
        guard status != .live else { return }
        status = .live
        guard greet else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.generation == id else { return }
            self.greetOnce()
        }
    }

    private func greetOnce() {
        guard !greeted else { return }
        greeted = true
        cue("The call just connected. Say one brief, casual hello and invite them to talk. Then listen.")
    }

    private func handle(_ type: String, _ event: [String: Any], id: Int, greet: Bool) {
        switch type {
        case "session.started":
            went(live: id, greet: greet)
            if greet { greetOnce() }
        case "session.output_transcript.delta":
            reactions.noteSource(event["event_id"] as? String)
            if let delta = event["delta"] as? String {
                // A fresh turn after a pause starts a new caption.
                if Date().timeIntervalSince(lastTranscriptAt) > 2.5 { transcript = "" }
                transcript += delta
                lastTranscriptAt = Date()
            }
        case "session.input_transcript.delta":
            reactions.noteSource(event["event_id"] as? String)
            if let delta = event["delta"] as? String { heard += delta }
        case "decision.event":
            if let gesture = reactions.reaction(for: event) {
                lastReaction = gesture.rawValue
                if gesture == .sleep {
                    sleepWhenQuiet(id: id)
                } else {
                    persona.perform(gesture)
                }
            }
        case "error":
            let message = (event["error"] as? [String: Any])?["message"] as? String ?? "GPT Live error"
            if status != .live { fail(message) }
        case "session.closed":
            finish()
        default:
            break
        }
    }

    /// Saying goodnight puts it to sleep, but only once it stops talking (talking wakes it up).
    private func sleepWhenQuiet(id: Int) {
        Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.generation == id else { return }
                if !self.persona.isSpeaking {
                    if !self.persona.isAsleep { self.persona.perform(.sleep) }
                    return
                }
            }
        }
    }

    private static func checkMicrophone() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw PersonaVoice.MicrophoneError.denied }
    }

    /// Wind down after the call ends (or fails).
    private func finish() {
        generation += 1
        rtc?.close()
        rtc = nil
        if let saved = savedSpeechLevel { persona.speechLevel = saved }
        savedSpeechLevel = nil
        if isOn { status = .off }
    }

    private func fail(_ message: String) {
        finish()
        status = .failed(message)
    }
}
