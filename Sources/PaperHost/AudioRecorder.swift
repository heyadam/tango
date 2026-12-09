import AVFoundation
import Foundation
import PaperEngine

/// Records a Transcribe patch's hold. The caller owns a finished clip until it has
/// been read. Pending permission, short clips and cancelled holds are cleaned up here.
public final class AudioRecorder {
    private struct Capture {
        let file: URL
        let stop: () -> TimeInterval
    }

    private let permission: MicrophonePermission
    private let capture: (URL) -> (() -> TimeInterval)?
    private var waiting: [UUID: UUID] = [:]
    private var captures: [UUID: Capture] = [:]
    public var recordingIDs: [UUID] { Array(captures.keys) }

    public convenience init() {
        self.init(permission: requestMicrophone, capture: Self.startCapture)
    }

    init(permission: @escaping MicrophonePermission, capture: @escaping (URL) -> (() -> TimeInterval)?) {
        self.permission = permission
        self.capture = capture
    }

    public func start(_ id: UUID, report: @escaping @MainActor (AIUpdate) -> Void) {
        cancel(id)
        let token = UUID()
        waiting[id] = token
        permission { [weak self] granted in
            guard let self, self.waiting[id] == token else { return }
            self.waiting[id] = nil
            guard granted else { return report(.failed(Self.microphoneDenied)) }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("transcribe-\(id.uuidString).m4a")
            guard let stop = self.capture(file) else {
                Self.discard(file)
                return report(.failed("The microphone could not start recording."))
            }
            self.captures[id] = Capture(file: file, stop: stop)
            report(.recording(true))
        }
    }

    public func stop(_ id: UUID, report: (AIUpdate) -> Void) -> URL? {
        let pending = waiting.removeValue(forKey: id) != nil
        let capture = captures.removeValue(forKey: id)
        guard pending || capture != nil else { return nil }
        let duration = capture?.stop() ?? 0
        report(.recording(false))
        if let capture {
            if duration > 0.2 { return capture.file }
            Self.discard(capture.file)
        }
        report(.finished(text: "", picture: ""))
        return nil
    }

    public func cancel(_ id: UUID) {
        waiting[id] = nil
        if let capture = captures.removeValue(forKey: id) {
            _ = capture.stop()
            Self.discard(capture.file)
        }
    }

    func cancelAll(report: (UUID) -> Void = { _ in }) {
        for id in Array(waiting.keys) + recordingIDs {
            cancel(id)
            report(id)
        }
    }

    isolated deinit { cancelAll() }

    public static func discard(_ file: URL) {
        // Temporary clips may already be removed or never written; ignore cleanup errors.
        try? FileManager.default.removeItem(at: file)
    }

    static let microphoneDenied: String = {
        #if os(iOS)
        "tango may not use the microphone. Allow it in Settings > Privacy & Security > Microphone."
        #else
        "tango may not use the microphone. Allow it in System Settings > Privacy & Security > Microphone."
        #endif
    }()

    private static func startCapture(_ file: URL) -> (() -> TimeInterval)? {
        #if os(iOS)
        // Session activation can fail during an interruption or when another app owns audio; return nil so the patch reports failure.
        guard (try? HostAudioSession.shared.acquire(.input)) != nil else { return nil }
        #endif
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        // Recorder setup can fail if the audio format or temporary path is unavailable; return nil after releasing the session.
        guard let recorder = try? AVAudioRecorder(url: file, settings: settings), recorder.record() else {
            #if os(iOS)
            HostAudioSession.shared.release(.input)
            #endif
            return nil
        }
        return {
            let duration = recorder.currentTime
            recorder.stop()
            #if os(iOS)
            HostAudioSession.shared.release(.input)
            #endif
            return duration
        }
    }
}
