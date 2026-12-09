import AVFoundation
import Foundation

/// A microphone level in 0…1, or nil while the microphone is unavailable.
public final class AudioLevelMeter {
    private let permission: MicrophonePermission
    private let capture: (@escaping @Sendable (Double) -> Void) -> (() -> Void)?
    private var generation: UUID?
    private var stopCapture: (() -> Void)?

    public convenience init() {
        self.init(permission: requestMicrophone, capture: Self.startCapture)
    }

    init(
        permission: @escaping MicrophonePermission,
        capture: @escaping (@escaping @Sendable (Double) -> Void) -> (() -> Void)?
    ) {
        self.permission = permission
        self.capture = capture
    }

    public func start(report: @escaping @MainActor (Double?) -> Void) {
        guard generation == nil else { return }
        let token = UUID()
        generation = token
        report(nil)
        permission { [weak self] granted in
            guard let self, granted, self.generation == token else { return }
            self.stopCapture = self.capture { [weak self] level in
                Task { @MainActor in
                    guard let self, self.generation == token, self.stopCapture != nil else { return }
                    report(level)
                }
            }
            if self.stopCapture != nil { report(0) }
        }
    }

    public func stop() {
        generation = nil
        stopCapture?()
        stopCapture = nil
    }

    isolated deinit { stop() }

    private static func startCapture(report: @escaping @Sendable (Double) -> Void) -> (() -> Void)? {
        #if os(iOS)
        guard (try? HostAudioSession.shared.acquire(.meter)) != nil else { return nil }
        #endif
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        if format.channelCount > 0, format.sampleRate > 0 {
            installLevelTap(on: input, format: format, report: report)
            if (try? engine.start()) != nil {
                return {
                    input.removeTap(onBus: 0)
                    engine.stop()
                    #if os(iOS)
                    HostAudioSession.shared.release(.meter)
                    #endif
                }
            }
            input.removeTap(onBus: 0)
        }
        #if os(iOS)
        HostAudioSession.shared.release(.meter)
        #endif
        return nil
    }

    /// The tap runs on an audio thread, so it must not inherit the main actor.
    private nonisolated static func installLevelTap(
        on input: AVAudioInputNode, format: AVAudioFormat, report: @escaping @Sendable (Double) -> Void
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
            let rms = (sum / Float(buffer.frameLength)).squareRoot()
            // Map roughly -50 dB…0 dB onto 0…1.
            let decibels = 20 * log10(max(rms, 0.000_01))
            report(Double(min(max((decibels + 50) / 50, 0), 1)))
        }
    }
}

typealias MicrophonePermission = (@escaping @MainActor @Sendable (Bool) -> Void) -> Void

func requestMicrophone(_ reply: @escaping @MainActor @Sendable (Bool) -> Void) {
    #if os(iOS)
    AVAudioApplication.requestRecordPermission { granted in
        Task { @MainActor in reply(granted) }
    }
    #else
    AVCaptureDevice.requestAccess(for: .audio) { granted in
        Task { @MainActor in reply(granted) }
    }
    #endif
}
