import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#else
import CoreAudio
#endif

/// A microphone level in 0…1, or nil while the microphone is unavailable.
public final class AudioLevelMeter {
    enum CaptureEvent {
        case interrupted
        case restart
    }

    private final class CaptureSession {
        private let engine: AVAudioEngine
        private var configObserver: (any NSObjectProtocol)?
        private var hasTap = false
        private var isEngineRunning = true
        private var isStopped = false

        init(engine: AVAudioEngine, onEvent: @escaping @MainActor @Sendable (CaptureEvent) -> Void) {
            self.engine = engine
            // Register on posting queue and hop async on the serial main queue so AVAudioEngine never stops synchronously inside its callback and notifications preserve posting order.
            configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.isStopped else { return }
                        self.stopEngine()
                        onEvent(.restart)
                    }
                }
            }
        }

        func markTapInstalled() {
            hasTap = true
        }

        private func stopEngine() {
            guard isEngineRunning else { return }
            isEngineRunning = false
            if hasTap {
                hasTap = false
                engine.inputNode.removeTap(onBus: 0)
            }
            engine.stop()
            #if os(iOS)
            HostAudioSession.shared.release(.input)
            #endif
        }

        func stop() {
            guard !isStopped else { return }
            isStopped = true
            stopEngine()
            if let configObserver {
                NotificationCenter.default.removeObserver(configObserver)
                self.configObserver = nil
            }
        }

        isolated deinit { stop() }
    }

    private let permission: MicrophonePermission
    private let capture: (@escaping @Sendable (Double) -> Void, @escaping @MainActor @Sendable (CaptureEvent) -> Void) -> (() -> Void)?
    private let deliver: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
    private let observeSystemEvents: Bool
    private var systemObservers: [any NSObjectProtocol] = []
    #if os(iOS)
    private var deactivationToken: UUID?
    private var isInterrupted = false
    #else
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    #endif
    private var generation: UUID?
    private var captureGeneration: UUID?
    private var stopCapture: (() -> Void)?
    private var report: (@MainActor (Double?) -> Void)?
    private var isAvailable = false

    public convenience init() {
        self.init(permission: requestMicrophone, capture: Self.startCapture, observeSystemEvents: true)
    }

    init(
        permission: @escaping MicrophonePermission,
        capture: @escaping (@escaping @Sendable (Double) -> Void, @escaping @MainActor @Sendable (CaptureEvent) -> Void) -> (() -> Void)?,
        deliver: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = { work in Task { @MainActor in work() } },
        observeSystemEvents: Bool = false
    ) {
        self.permission = permission
        self.capture = capture
        self.deliver = deliver
        self.observeSystemEvents = observeSystemEvents
    }

    public func start(report: @escaping @MainActor (Double?) -> Void) {
        guard generation == nil else { return }
        let token = UUID()
        generation = token
        self.report = report
        isAvailable = false
        #if os(iOS)
        isInterrupted = false
        #endif
        report(nil)
        guard generation == token else { return }
        permission { [weak self] granted in
            guard let self, granted, self.generation == token else { return }
            self.installSystemObservers(token: token)
            self.beginCapture(token: token)
        }
    }

    public func stop() {
        generation = nil
        captureGeneration = nil
        isAvailable = false
        #if os(iOS)
        isInterrupted = false
        #endif
        report = nil
        removeSystemObservers()
        let currentStop = stopCapture
        stopCapture = nil
        currentStop?()
    }

    isolated deinit { stop() }

    private func installSystemObservers(token: UUID) {
        guard observeSystemEvents else { return }
        removeSystemObservers()
        let center = NotificationCenter.default
        #if os(iOS)
        // Own session deactivation, route changes, and resumption at the meter level so recovery survives failed startups and capture restarts.
        deactivationToken = HostAudioSession.shared.observeDeactivation { [weak self] in
            guard let self, self.generation == token else { return }
            self.isInterrupted = true
            self.captureGeneration = nil
            let currentStop = self.stopCapture
            self.stopCapture = nil
            currentStop?()
            if self.isAvailable {
                self.isAvailable = false
                self.report?(nil)
            }
        }
        systemObservers.append(center.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] note in
            let shouldResume = (note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext)?.recommendation != .shouldNotResume
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token, shouldResume else { return }
                    self.isInterrupted = false
                    guard !self.isAvailable else { return }
                    self.beginCapture(token: token)
                }
            }
        })
        systemObservers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token else { return }
                    self.isInterrupted = false
                    guard !self.isAvailable else { return }
                    self.beginCapture(token: token)
                }
            }
        })
        systemObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            let shouldRetry: Bool = switch reason {
            case .newDeviceAvailable, .oldDeviceUnavailable, .routeConfigurationChange, .wakeFromSleep:
                true
            default:
                false
            }
            guard shouldRetry else { return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token, !self.isAvailable, !self.isInterrupted else { return }
                    self.beginCapture(token: token)
                }
            }
        })
        #else
        // Retry on macOS audio device reconnection or default-input switches when no capture is available.
        systemObservers.append(center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let isAudio = (note.object as? AVCaptureDevice)?.hasMediaType(.audio) ?? false
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token, !self.isAvailable, isAudio else { return }
                    self.beginCapture(token: token)
                }
            }
        })
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == token, !self.isAvailable else { return }
                self.beginCapture(token: token)
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener) == noErr {
            defaultInputListener = listener
        }
        #endif
    }

    private func removeSystemObservers() {
        #if os(iOS)
        if let deactivationToken {
            HostAudioSession.shared.removeDeactivationObserver(deactivationToken)
            self.deactivationToken = nil
        }
        #else
        if let defaultInputListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, defaultInputListener)
            self.defaultInputListener = nil
        }
        #endif
        for observer in systemObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        systemObservers.removeAll()
    }

    private func beginCapture(token: UUID) {
        guard generation == token else { return }
        let captureToken = UUID()
        let deliver = self.deliver
        let nextStop = capture(
            { [weak self] level in
                deliver {
                    guard let self, self.generation == token, self.captureGeneration == captureToken,
                          self.isAvailable, self.stopCapture != nil else { return }
                    self.report?(level)
                }
            },
            { [weak self] event in
                guard let self, self.generation == token, self.captureGeneration == captureToken, self.stopCapture != nil else { return }
                switch event {
                case .interrupted:
                    if self.isAvailable {
                        self.isAvailable = false
                        self.report?(nil)
                    }
                case .restart:
                    if self.isAvailable {
                        self.isAvailable = false
                        self.report?(nil)
                    }
                    self.beginCapture(token: token)
                }
            }
        )
        guard generation == token else {
            nextStop?()
            return
        }
        if let nextStop {
            let previousStop = stopCapture
            captureGeneration = captureToken
            stopCapture = nextStop
            previousStop?()
            guard generation == token else { return }
            isAvailable = true
            report?(0)
        }
    }

    private static func startCapture(
        report: @escaping @Sendable (Double) -> Void,
        onEvent: @escaping @MainActor @Sendable (CaptureEvent) -> Void
    ) -> (() -> Void)? {
        for attempt in 0..<2 {
            #if os(iOS)
            // Session activation can fail during an interruption or when another app owns audio; return nil so the meter stays unavailable.
            guard (try? HostAudioSession.shared.acquire(.input)) != nil else { return nil }
            #endif
            let engine = AVAudioEngine()
            // Register configuration observer before accessing inputNode/starting so route changes during startup are observed.
            let session = CaptureSession(engine: engine, onEvent: onEvent)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate.isFinite, format.sampleRate > 0 else {
                session.stop()
                return nil
            }
            if (try? installLevelTap(on: input, format: format, report: report)) != nil {
                session.markTapInstalled()
                // Engine start can fail when no input hardware is available or the format changed concurrently; retry once on a fresh engine.
                if (try? engine.start()) != nil {
                    return { session.stop() }
                }
            }
            session.stop()
            if attempt == 1 { return nil }
        }
        return nil
    }

    nonisolated static func tapBufferSize(for sampleRate: Double) -> AVAudioFrameCount {
        // installAudioTap supports buffer durations in [100, 400] ms.
        guard sampleRate.isFinite, sampleRate > 0 else { return 4_800 }
        return AVAudioFrameCount(min(max((sampleRate * 0.1).rounded(.up), 1), 192_000))
    }

    /// The tap runs on an audio thread, so it must not inherit the main actor.
    private nonisolated static func installLevelTap(
        on input: AVAudioInputNode, format: AVAudioFormat, report: @escaping @Sendable (Double) -> Void
    ) throws {
        try input.installAudioTap(onBus: 0, bufferSize: tapBufferSize(for: format.sampleRate), format: format) { buffer, _ in
            guard buffer.format.channelCount > 0, buffer.frameLength > 0,
                  case .float(let samples) = buffer.channelData(0), !samples.isEmpty else { return }
            let stride = max(buffer.stride, 1)
            let count = min(buffer.frameLength, (samples.count + stride - 1) / stride)
            var sum: Float = 0
            for index in 0..<count {
                let sample = samples[index * stride]
                sum += sample * sample
            }
            let rms = (sum / Float(count)).squareRoot()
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
