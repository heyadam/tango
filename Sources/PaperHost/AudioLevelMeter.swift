import AVFoundation
import Foundation

/// A microphone level in 0…1, or nil while the microphone is unavailable.
public final class AudioLevelMeter {
    enum CaptureEvent {
        case interrupted
        case restart
    }

    private final class CaptureSession {
        private let engine: AVAudioEngine
        private var configObserver: (any NSObjectProtocol)?
        #if os(iOS)
        private var interruptionObserver: (any NSObjectProtocol)?
        #endif
        private var isEngineRunning = true
        private var isStopped = false

        init(engine: AVAudioEngine, onEvent: @escaping @MainActor @Sendable (CaptureEvent) -> Void) {
            self.engine = engine
            let center = NotificationCenter.default
            configObserver = center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isStopped, self.isEngineRunning else { return }
                    onEvent(.restart)
                }
            }
            #if os(iOS)
            interruptionObserver = center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] note in
                let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                MainActor.assumeIsolated {
                    guard let self, !self.isStopped, let rawType,
                          let type = AVAudioSession.InterruptionType(rawValue: rawType)
                    else { return }
                    switch type {
                    case .began:
                        self.stopEngine()
                        onEvent(.interrupted)
                    case .ended:
                        onEvent(.restart)
                    @unknown default:
                        break
                    }
                }
            }
            #endif
        }

        private func stopEngine() {
            guard isEngineRunning else { return }
            isEngineRunning = false
            if let configObserver {
                NotificationCenter.default.removeObserver(configObserver)
                self.configObserver = nil
            }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            #if os(iOS)
            HostAudioSession.shared.release(.input)
            #endif
        }

        func stop() {
            guard !isStopped else { return }
            isStopped = true
            stopEngine()
            #if os(iOS)
            if let interruptionObserver {
                NotificationCenter.default.removeObserver(interruptionObserver)
                self.interruptionObserver = nil
            }
            #endif
        }

        isolated deinit { stop() }
    }

    private let permission: MicrophonePermission
    private let capture: (@escaping @Sendable (Double) -> Void, @escaping @MainActor @Sendable (CaptureEvent) -> Void) -> (() -> Void)?
    private var generation: UUID?
    private var captureGeneration: UUID?
    private var stopCapture: (() -> Void)?
    private var isAvailable = false

    public convenience init() {
        self.init(permission: requestMicrophone, capture: Self.startCapture)
    }

    init(
        permission: @escaping MicrophonePermission,
        capture: @escaping (@escaping @Sendable (Double) -> Void, @escaping @MainActor @Sendable (CaptureEvent) -> Void) -> (() -> Void)?
    ) {
        self.permission = permission
        self.capture = capture
    }

    public func start(report: @escaping @MainActor (Double?) -> Void) {
        guard generation == nil else { return }
        let token = UUID()
        generation = token
        isAvailable = false
        report(nil)
        permission { [weak self] granted in
            guard let self, granted, self.generation == token else { return }
            self.beginCapture(token: token, report: report)
        }
    }

    public func stop() {
        generation = nil
        captureGeneration = nil
        isAvailable = false
        stopCapture?()
        stopCapture = nil
    }

    isolated deinit { stop() }

    private func beginCapture(token: UUID, report: @escaping @MainActor (Double?) -> Void) {
        let captureToken = UUID()
        captureGeneration = captureToken
        stopCapture = capture(
            { [weak self] level in
                Task { @MainActor in
                    guard let self, self.generation == token, self.captureGeneration == captureToken, self.stopCapture != nil else { return }
                    report(level)
                }
            },
            { [weak self] event in
                guard let self, self.generation == token, self.captureGeneration == captureToken, self.stopCapture != nil else { return }
                switch event {
                case .interrupted:
                    if self.isAvailable {
                        self.isAvailable = false
                        report(nil)
                    }
                case .restart:
                    self.stopCapture?()
                    self.stopCapture = nil
                    self.captureGeneration = nil
                    if self.isAvailable {
                        self.isAvailable = false
                        report(nil)
                    }
                    self.beginCapture(token: token, report: report)
                }
            }
        )
        if stopCapture != nil {
            isAvailable = true
            report(0)
        } else {
            captureGeneration = nil
        }
    }

    private static func startCapture(
        report: @escaping @Sendable (Double) -> Void,
        onEvent: @escaping @MainActor @Sendable (CaptureEvent) -> Void
    ) -> (() -> Void)? {
        #if os(iOS)
        // Session activation can fail during an interruption or when another app owns audio; return nil so the meter stays unavailable.
        guard (try? HostAudioSession.shared.acquire(.input)) != nil else { return nil }
        #endif
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        if format.channelCount > 0, format.sampleRate > 0 {
            installLevelTap(on: input, format: format, report: report)
            // Engine start can fail when no input hardware is available or the format changed concurrently; return nil so the meter stays unavailable.
            if (try? engine.start()) != nil {
                let session = CaptureSession(engine: engine, onEvent: onEvent)
                return { session.stop() }
            }
            input.removeTap(onBus: 0)
        }
        #if os(iOS)
        HostAudioSession.shared.release(.input)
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
