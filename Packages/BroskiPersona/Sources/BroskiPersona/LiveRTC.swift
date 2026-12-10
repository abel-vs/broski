@preconcurrency import WebRTC
import Foundation

/// The WebRTC side of a GPT Live call: a peer connection straight to OpenAI carrying the microphone
/// up and the persona's voice down (WebRTC's own capture, echo cancellation, jitter buffer and
/// playout, so there's no app-side playback queue), plus the `oai-events` data channel for session
/// events. `GPTLive` owns the conversation logic; this owns the plumbing.
///
/// Handshake (as the Cody chess relay does it): create an SDP offer, `POST /v1/live/sessions` with
/// `{ session, transport: { type: "webrtc", sdp } }`, apply the answer SDP from the response.
final class LiveRTC: NSObject, @unchecked Sendable {
    /// Events from the data channel, as parsed JSON, delivered on the main actor.
    var onEvent: (@MainActor ([String: Any]) -> Void)?
    /// The data channel opened (events can be sent).
    var onOpen: (@MainActor () -> Void)?
    /// The connection failed or closed.
    var onClosed: (@MainActor (String?) -> Void)?

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory()
    }()

    private let peer: RTCPeerConnection
    private let microphone: RTCAudioTrack
    private let events: RTCDataChannel
    private let lock = NSLock()
    private var outputLevel: Double?   // dBFS, from the inbound audio stats
    private var statsTimer: DispatchSourceTimer?
    private var closed = false

    override init() {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        peer = Self.factory.peerConnection(with: config, constraints: constraints, delegate: nil)!
        let source = Self.factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        microphone = Self.factory.audioTrack(with: source, trackId: "mic")
        peer.add(microphone, streamIds: ["broski"])
        let channel = RTCDataChannelConfiguration()
        channel.isOrdered = true
        events = peer.dataChannel(forLabel: "oai-events", configuration: channel)!
        super.init()
        peer.delegate = self
        events.delegate = self
    }

    /// Mute the microphone without ending the call (a disabled track sends silence, which keeps
    /// the session's clock running).
    var isMicrophoneEnabled: Bool {
        get { microphone.isEnabled }
        set { microphone.isEnabled = newValue }
    }

    /// The persona's voice loudness right now (dBFS), nil when silent or unknown.
    var level: Double? {
        lock.lock()
        defer { lock.unlock() }
        return outputLevel
    }

    /// Negotiate with OpenAI. `session` is the session config as JSON. Throws if the session can't be created.
    func connect(apiKey: String, session sessionJSON: Data) async throws {
        let session = try JSONSerialization.jsonObject(with: sessionJSON)
        let offer = try await createOffer()
        try await setLocal(offer)
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/live/sessions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "session": session,
            "transport": ["type": "webrtc", "sdp": offer.sdp],
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status), let transport = body?["transport"] as? [String: Any],
              let answer = transport["sdp"] as? String
        else {
            let message = ((body?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)"
            throw LiveError.create(message)
        }
        try await setRemote(RTCSessionDescription(type: .answer, sdp: answer))
        startStats()
    }

    func send(_ event: [String: Any]) {
        guard events.readyState == .open, let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        events.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    func close() {
        lock.lock()
        let already = closed
        closed = true
        lock.unlock()
        guard !already else { return }
        statsTimer?.cancel()
        statsTimer = nil
        events.close()
        peer.close()
    }

    enum LiveError: LocalizedError {
        case create(String), negotiation
        var errorDescription: String? {
            switch self {
            case .create(let message): message
            case .negotiation: "Couldn't negotiate the audio connection"
            }
        }
    }

    // MARK: Private

    private func createOffer() async throws -> RTCSessionDescription {
        let constraints = RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveAudio": "true"], optionalConstraints: nil)
        return try await withCheckedThrowingContinuation { done in
            peer.offer(for: constraints) { sdp, error in
                if let sdp { done.resume(returning: sdp) } else { done.resume(throwing: error ?? LiveError.negotiation) }
            }
        }
    }

    private func setLocal(_ sdp: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            peer.setLocalDescription(sdp) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    private func setRemote(_ sdp: RTCSessionDescription) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            peer.setRemoteDescription(sdp) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    /// Neither side hands the app PCM, so the persona's loudness comes from the inbound audio's
    /// `audioLevel` stat, polled fast enough for lively animation.
    private func startStats() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.peer.statistics { [weak self] report in
                var level: Double?
                for stats in report.statistics.values where stats.type == "inbound-rtp" {
                    guard stats.values["kind"] as? String == "audio",
                          let value = (stats.values["audioLevel"] as? NSNumber)?.doubleValue else { continue }
                    level = value > 0.0005 ? 20 * log10(value) : nil
                }
                guard let self else { return }
                self.lock.lock()
                self.outputLevel = level
                self.lock.unlock()
            }
        }
        timer.resume()
        statsTimer = timer
    }

    private func deliver(_ data: Data) {
        Task { @MainActor [weak self] in
            guard let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            self?.onEvent?(event)
        }
    }

    private func reportClosed(_ reason: String?) {
        lock.lock()
        let already = closed
        lock.unlock()
        guard !already else { return }
        Task { @MainActor [weak self] in self?.onClosed?(reason) }
    }
}

extension LiveRTC: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        if newState == .failed { reportClosed("The audio connection failed") }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        if newState == .failed { reportClosed("The audio connection failed") }
    }
}

extension LiveRTC: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        switch dataChannel.readyState {
        case .open: Task { @MainActor [weak self] in self?.onOpen?() }
        case .closed: reportClosed(nil)
        default: break
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        deliver(buffer.data)
    }
}
