@preconcurrency import AVFoundation
import Foundation
import Vision

/// Lets Broski make eye contact: watches the front camera for a face and points the persona at it.
/// Nothing leaves the device; frames are analysed with Vision and dropped.
@MainActor
@Observable
public final class FaceAttention {
    public enum Status: Equatable, Sendable {
        case off, starting, watching, sawYou, denied, unavailable
    }

    public private(set) var status: Status = .off
    private let engine: PersonaEngine
    private var tracker: FaceTracker?
    private var lastSeen: Date?

    public init(engine: PersonaEngine) {
        self.engine = engine
    }

    public var isOn: Bool { tracker != nil }

    public func toggle() { isOn ? stop() : start() }

    public func start() {
        guard tracker == nil else { return }
        status = .starting
        Task {
            guard await Self.requestAccess() else {
                status = AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined ? .off : .denied
                return
            }
            let tracker = makeTracker()
            guard tracker.start() else {
                status = .unavailable
                return
            }
            self.tracker = tracker
            status = .watching
        }
    }

    private func makeTracker() -> FaceTracker {
        FaceTracker { [weak self] center in
            Task { @MainActor in self?.receive(center) }
        }
    }

    public func stop() {
        tracker?.stop()
        tracker = nil
        status = .off
        engine.attend(to: nil, source: .face)
    }

    private func receive(_ center: SIMD2<Double>?) {
        guard tracker != nil else { return }
        guard let center else {
            if let lastSeen, Date().timeIntervalSince(lastSeen) > 1.5, status == .sawYou { status = .watching }
            return
        }
        // First sighting after a while: a little hello.
        if lastSeen.map({ Date().timeIntervalSince($0) > 4 }) ?? true {
            engine.perform(.smile)
        }
        lastSeen = Date()
        status = .sawYou
        // The camera sits above the screen: bias the target down so Broski looks at your eyes,
        // not over your head. Exaggerate a little so small head moves are noticeable.
        engine.attend(to: SIMD2(center.x * 1.4, center.y * 1.2 - 0.15), source: .face)
    }

    private static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}

/// Camera + Vision pipeline. Lives off the main actor; reports face centres in -1…1 (+y up,
/// +x towards the viewer's right as they face the screen), or nil when no face is visible.
private final class FaceTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "broski.face", qos: .userInitiated)
    private let report: @Sendable (SIMD2<Double>?) -> Void
    private var frame = 0

    init(report: @escaping @Sendable (SIMD2<Double>?) -> Void) {
        self.report = report
    }

    func start() -> Bool {
        #if os(iOS)
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        #else
        let device = AVCaptureDevice.default(for: .video)
        #endif
        guard let device, let input = try? AVCaptureDeviceInput(device: device) else { return false }

        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        guard session.canAddInput(input) else { session.commitConfiguration(); return false }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else { session.commitConfiguration(); return false }
        session.addOutput(output)
        if let connection = output.connection(with: .video) {
            #if os(iOS)
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            #endif
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
        session.commitConfiguration()
        queue.async { self.session.startRunning() }
        return true
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frame += 1
        guard frame % 2 == 0, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
        guard let face = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else {
            report(nil)
            return
        }
        let box = face.boundingBox   // normalised, origin bottom-left, un-mirrored camera image
        // Un-mirrored: when you move to your right you move left in the image.
        report(SIMD2((0.5 - Double(box.midX)) * 2, (Double(box.midY) - 0.5) * 2))
    }
}
