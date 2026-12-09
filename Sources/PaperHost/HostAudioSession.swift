import AVFoundation

/// The app has one audio session. A voice ending must leave it active while a meter
/// or recording still needs it, and a voice starting must leave the input route alone.
final class HostAudioSession {
    enum Role { case playback, meter, recording }
    enum Mode { case playback, input }

    private var roles: [Role: Int] = [:]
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
            case .input: try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
            case .playback: try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            }
        },
        setActive: { active in
            try AVAudioSession.sharedInstance().setActive(active, options: active ? [] : .notifyOthersOnDeactivation)
        }
    )
    #endif

    func acquire(_ role: Role) throws {
        roles[role, default: 0] += 1
        do {
            try apply()
        } catch {
            remove(role)
            throw error
        }
    }

    func release(_ role: Role) {
        guard roles[role] != nil else { return }
        remove(role)
        do {
            try apply()
        } catch {
            NSLog("tango could not update its audio session: %@", error.localizedDescription)
        }
    }

    private func remove(_ role: Role) {
        let count = roles[role, default: 0] - 1
        roles[role] = count > 0 ? count : nil
    }

    private func apply() throws {
        guard !roles.isEmpty else {
            guard mode != nil else { return }
            mode = nil
            try setActive(false)
            return
        }
        let wanted: Mode = roles[.meter] != nil || roles[.recording] != nil ? .input : .playback
        guard wanted != mode else { return }
        try configure(wanted)
        if mode == nil { try setActive(true) }
        mode = wanted
    }
}
