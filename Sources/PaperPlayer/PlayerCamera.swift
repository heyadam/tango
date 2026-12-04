#if os(iOS)
import AVFoundation
import PaperEngine
import PaperHost
import PaperModel
import SwiftUI
import UIKit

/// Asking for the camera, once: the system asks the person the first time, and after that
/// the answer they gave is known without asking again.
enum CameraAccess {
    static func ask() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    /// The phone's back camera, as an input a session can take.
    static func backCamera() -> AVCaptureDeviceInput? {
        let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? AVCaptureDevice.default(for: .video)
        return device.flatMap { try? AVCaptureDeviceInput(device: $0) }
    }

    /// Starting and stopping a session blocks, so both happen here, one at a time.
    nonisolated static let queue = DispatchQueue(label: "com.tango.player.camera", qos: .userInitiated)

    /// Starts `session`, and says on the main actor whether it runs: a session that could
    /// not start says so only afterwards.
    static func run(_ session: AVCaptureSession, then done: @escaping @MainActor @Sendable (Bool) -> Void) {
        nonisolated(unsafe) let session = session
        queue.async {
            session.startRunning()
            let running = session.isRunning
            Task { @MainActor in done(running) }
        }
    }

    static func halt(_ session: AVCaptureSession) {
        nonisolated(unsafe) let session = session
        queue.async { session.stopRunning() }
    }
}

/// Watches a running session for what stops it: an error, or the camera taken away for a
/// while (another app, a call, the system under pressure). Stops watching when it goes.
final class SessionWatch {
    private var tokens: [any NSObjectProtocol] = []

    /// `failed` gets the error's code; `mediaServicesWereReset` is one a session recovers
    /// from by starting again.
    init(
        _ session: AVCaptureSession,
        failed: @escaping @MainActor @Sendable (AVError.Code?) -> Void,
        interrupted: @escaping @MainActor @Sendable () -> Void,
        resumed: @escaping @MainActor @Sendable () -> Void
    ) {
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { note in
                let code = (note.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code
                MainActor.assumeIsolated { failed(code) }
            },
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { _ in
                MainActor.assumeIsolated { interrupted() }
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { _ in
                MainActor.assumeIsolated { resumed() }
            },
        ]
    }

    isolated deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
}

// MARK: The prototype's camera

/// The camera a prototype's Camera views show and its Camera patch takes photos with: the
/// phone's back camera, as the Mac's `DeviceServices` gives the Viewer the Mac's.
final class PlayerCamera: NSObject {
    /// Hands a value to the runtime, as `PlayerDevice` does.
    private let report: (String, Value) -> Void
    /// A photo arrived, as the `camera.captured` pulse.
    private let captured: () -> Void
    /// Keeps a photo and names it. The host's `PictureStore` keeps them, so a prototype
    /// closed and opened again (a new view on the same host) still shows its photos.
    private let keep: (CGImage) -> String
    /// Values changed: the display link runs again.
    var onChange: (() -> Void)?

    private var wanted = false
    private var session: AVCaptureSession?
    private var photoOutput: AVCapturePhotoOutput?
    private var watch: SessionWatch?
    /// Whether the session runs and is not interrupted: what `camera.available` says.
    private(set) var isAvailable = false
    /// The live picture, for Camera views. nil until the camera is set up.
    private(set) var previewLayer: AVCaptureVideoPreviewLayer?

    init(report: @escaping (String, Value) -> Void, captured: @escaping () -> Void, keep: @escaping (CGImage) -> String) {
        self.report = report
        self.captured = captured
        self.keep = keep
    }

    func start() {
        wanted = true
        setAvailable(false)
        Task {
            let allowed = await CameraAccess.ask()
            guard allowed, wanted, session == nil, let input = CameraAccess.backCamera() else { return }
            let session = AVCaptureSession()
            session.sessionPreset = .photo
            let output = AVCapturePhotoOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else { return }
            session.addInput(input)
            session.addOutput(output)
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            self.session = session
            photoOutput = output
            previewLayer = preview
            watch = SessionWatch(
                session,
                failed: { [weak self] code in self?.sessionFailed(code) },
                interrupted: { [weak self] in self?.setAvailable(false) },
                resumed: { [weak self] in self?.setAvailable(true) }
            )
            run(session)
            // The preview layer is there now: Camera views pick it up on the next frame.
            onChange?()
        }
    }

    func stop() {
        wanted = false
        watch = nil
        if let session { CameraAccess.halt(session) }
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        photoOutput = nil
        session = nil
        setAvailable(false)
    }

    func capture() {
        // Only a running session with a live picture takes one: AVFoundation stops the app
        // when asked for a photo with no active video connection.
        guard isAvailable, let photoOutput, session?.isRunning == true,
              let connection = photoOutput.connection(with: .video), connection.isActive, connection.isEnabled
        else { return }
        // The player is held upright: the photo is too.
        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    /// Available is said once the session runs, not when it was asked to: a prototype that
    /// takes a photo as soon as the camera is available gets one.
    private func run(_ session: AVCaptureSession) {
        let id = ObjectIdentifier(session)
        CameraAccess.run(session) { [weak self] running in
            guard let self, let current = self.session, ObjectIdentifier(current) == id else { return }
            self.setAvailable(running)
        }
    }

    private func sessionFailed(_ code: AVError.Code?) {
        setAvailable(false)
        // The media services came back: the session starts again, as Apple's samples do.
        if code == .mediaServicesWereReset, let session { run(session) }
    }

    private func setAvailable(_ available: Bool) {
        isAvailable = available
        report("camera.available", .bool(available))
        onChange?()
    }

    fileprivate func received(photo data: Data) {
        // Decoded upright: a phone's photo is stored turned, with its orientation written.
        guard let image = PictureStore.decode(data) else { return }
        report("camera.photo", .text(keep(image)))
        captured()
        onChange?()
    }
}

extension PlayerCamera: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation() else { return }
        Task { @MainActor [weak self] in self?.received(photo: data) }
    }
}

// MARK: Scanning the pairing code

/// The camera, looking for a QR code. Each code is reported once, however many frames it
/// stays in view; a camera that cannot start, or stops, says why through `failed`.
struct CodeScanner: UIViewRepresentable {
    let found: (String) -> Void
    let failed: (String) -> Void

    func makeUIView(context: Context) -> ScannerView {
        let view = ScannerView()
        view.found = found
        view.failed = failed
        return view
    }

    func updateUIView(_ view: ScannerView, context: Context) {
        view.found = found
        view.failed = failed
    }

    static func dismantleUIView(_ view: ScannerView, coordinator: ()) {
        view.stop()
    }

    final class ScannerView: UIView, AVCaptureMetadataOutputObjectsDelegate {
        var found: (String) -> Void = { _ in }
        var failed: (String) -> Void = { _ in }
        private var session: AVCaptureSession?
        private var watch: SessionWatch?
        /// It said why it cannot scan: it does not try again.
        private var gaveUp = false
        private let preview = AVCaptureVideoPreviewLayer()
        /// Codes already reported: the camera sees one again on every frame.
        private var reported: Set<String> = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            preview.videoGravity = .resizeAspectFill
            layer.addSublayer(preview)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            preview.frame = bounds
        }

        /// Started once on screen, not while SwiftUI makes the view: a failure changes the
        /// sheet, which SwiftUI does not allow in the middle of an update.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { start() }
        }

        private func start() {
            guard session == nil, !gaveUp else { return }
            guard let input = CameraAccess.backCamera() else { return fail("This iPhone has no camera to scan with.") }
            let session = AVCaptureSession()
            let output = AVCaptureMetadataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                return fail("The camera cannot scan right now.")
            }
            session.addInput(input)
            session.addOutput(output)
            // Types can be set only once the output is in a session.
            guard output.availableMetadataObjectTypes.contains(.qr) else { return fail("The camera cannot read codes.") }
            output.metadataObjectTypes = [.qr]
            output.setMetadataObjectsDelegate(self, queue: .main)
            preview.session = session
            self.session = session
            watch = SessionWatch(
                session,
                failed: { [weak self] code in self?.sessionFailed(code) },
                // Taken away for a while (a call, another app): the picture comes back by itself.
                interrupted: {},
                resumed: {}
            )
            run(session)
        }

        private func run(_ session: AVCaptureSession) {
            let id = ObjectIdentifier(session)
            CameraAccess.run(session) { [weak self] running in
                guard let self, let current = self.session, ObjectIdentifier(current) == id, !running else { return }
                self.fail("The camera could not start.")
            }
        }

        private func sessionFailed(_ code: AVError.Code?) {
            if code == .mediaServicesWereReset, let session { return run(session) }
            fail("The camera stopped.")
        }

        /// Says why it cannot scan, after the current update, and lets the camera go.
        private func fail(_ why: String) {
            gaveUp = true
            stop()
            // Held here, not through the view: the sheet takes the view away when it hears.
            let failed = failed
            Task { @MainActor in failed(why) }
        }

        func stop() {
            watch = nil
            if let session { CameraAccess.halt(session) }
            session = nil
        }

        nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            let texts = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
            MainActor.assumeIsolated {
                for text in texts where reported.insert(text).inserted { found(text) }
            }
        }
    }
}
#endif
