import AVFoundation

/// The app has one audio session. A voice ending must leave it active while a meter
/// or recording still needs it, and a voice starting must leave the input route alone.
final class HostAudioSession {
    enum Mode { case playback, input }

    private var counts: [Mode: Int] = [:]
    private var mode: Mode?
    private let configure: (Mode) throws -> Void
    private let setActive: (Bool) throws -> Void

    init(configure: @escaping (Mode) throws -> Void, setActive: @escaping (Bool) throws -> Void) {
        self.configure = configure
        self.setActive = setActive
    }

    #if os(iOS)
    static let shared = HostAudioSession(
        configure: { mode in
            let session = AVAudioSession.sharedInstance()
            switch mode {
            case .input:
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers, .allowBluetoothA2DP])
                // The SDK default silences haptics and system sounds during recording.
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            case .playback:
                try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            }
        },
        setActive: { active in
            try AVAudioSession.sharedInstance().setActive(active, options: active ? [] : .notifyOthersOnDeactivation)
        }
    )
    #endif

    func acquire(_ mode: Mode) throws {
        counts[mode, default: 0] += 1
        do {
            try apply()
        } catch {
            remove(mode)
            throw error
        }
    }

    func release(_ mode: Mode) {
        guard counts[mode] != nil else { return }
        remove(mode)
        do {
            try apply()
        } catch {
            NSLog("tango could not update its audio session: %@", error.localizedDescription)
        }
    }

    private func remove(_ mode: Mode) {
        let count = counts[mode, default: 0] - 1
        counts[mode] = count > 0 ? count : nil
    }

    private func apply() throws {
        guard !counts.isEmpty else {
            guard mode != nil else { return }
            mode = nil
            try setActive(false)
            return
        }
        let wanted: Mode = counts[.input] != nil ? .input : .playback
        guard wanted != mode else { return }
        try configure(wanted)
        if mode == nil { try setActive(true) }
        mode = wanted
    }
}
