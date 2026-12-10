import AVFoundation
import Dispatch
import os

/// The app has one audio session. A voice ending must leave it active while a meter
/// or recording still needs it, and a voice starting must leave the input route alone.
final class HostAudioSession {
    enum Mode { case playback, input }

    private struct ActivationState {
        var attempt: UInt64 = 0
        var lastSucceeded: UInt64 = 0
    }

    private var counts: [Mode: Int] = [:]
    private var mode: Mode?
    private(set) var isActive = false
    private let configure: (Mode) throws -> Void
    private let setActive: (Bool) throws -> Void
    private var deactivationObserver: (any NSObjectProtocol)?
    private var deactivationHandlers: [UUID: () -> Void] = [:]
    private nonisolated let activationState = OSAllocatedUnfairLock(initialState: ActivationState())

    nonisolated func currentActivationGeneration() -> UInt64 {
        activationState.withLock { $0.attempt }
    }

    init(configure: @escaping (Mode) throws -> Void, setActive: @escaping (Bool) throws -> Void) {
        self.configure = configure
        self.setActive = setActive
    }

    isolated deinit {
        if let deactivationObserver {
            NotificationCenter.default.removeObserver(deactivationObserver)
        }
    }

    #if os(iOS)
    static let shared: HostAudioSession = {
        let shared = HostAudioSession(
            configure: { mode in
                let session = AVAudioSession.sharedInstance()
                switch mode {
                case .input:
                    try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers, .allowBluetoothA2DP])
                    // The SDK default mutes haptics and system sounds during recording; opt in so prototype haptics keep working while the mic is active.
                    try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                case .playback:
                    try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                }
            },
            setActive: { active in
                try AVAudioSession.sharedInstance().setActive(active, options: active ? [] : .notifyOthersOnDeactivation)
            }
        )
        shared.deactivationObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak shared] note in
            let byApp = (note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext)?.source == .app
            guard !byApp, let generation = shared?.currentActivationGeneration() else { return }
            DispatchQueue.main.async { [weak shared] in
                MainActor.assumeIsolated {
                    shared?.noteDeactivated(ifGeneration: generation)
                }
            }
        }
        return shared
    }()
    #endif

    func observeDeactivation(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        deactivationHandlers[id] = handler
        return id
    }

    func removeDeactivationObserver(_ id: UUID) {
        deactivationHandlers.removeValue(forKey: id)
    }

    func noteDeactivated(ifGeneration expected: UInt64? = nil) {
        if let expected, expected < activationState.withLock({ $0.lastSucceeded }) { return }
        isActive = false
        for id in Array(deactivationHandlers.keys) {
            deactivationHandlers[id]?()
        }
    }

    func ensureActive() throws {
        guard !counts.isEmpty, !isActive else { return }
        try apply(activateIfInactive: true)
    }

    func acquire(_ mode: Mode) throws {
        counts[mode, default: 0] += 1
        do {
            try apply(activateIfInactive: true)
        } catch {
            remove(mode)
            throw error
        }
    }

    func release(_ mode: Mode) {
        guard counts[mode] != nil else { return }
        remove(mode)
        do {
            try apply(activateIfInactive: false)
        } catch {
            NSLog("tango could not update its audio session: %@", error.localizedDescription)
        }
    }

    private func remove(_ mode: Mode) {
        let count = counts[mode, default: 0] - 1
        counts[mode] = count > 0 ? count : nil
    }

    private func apply(activateIfInactive: Bool) throws {
        guard !counts.isEmpty else {
            mode = nil
            guard isActive else { return }
            isActive = false
            try setActive(false)
            return
        }
        let wanted: Mode = counts[.input] != nil ? .input : .playback
        if !isActive {
            guard activateIfInactive else {
                // Drop stale cached mode if active holders changed while deactivated so next acquire re-configures.
                if wanted != mode { mode = nil }
                return
            }
            if wanted != mode {
                try configure(wanted)
                mode = wanted
            }
            let attempt = activationState.withLock { state -> UInt64 in
                state.attempt += 1
                return state.attempt
            }
            try setActive(true)
            activationState.withLock { $0.lastSucceeded = attempt }
            isActive = true
            return
        }
        if wanted != mode {
            try configure(wanted)
            mode = wanted
        }
    }
}
