import AVFoundation
import Testing
@testable import PaperHost

@Suite struct HostAudioSessionTests {
    @Test func keepsInputAndPlaybackActiveUntilTheirLastUserLeaves() throws {
        var modes: [HostAudioSession.Mode] = []
        var activations: [Bool] = []
        let session = HostAudioSession(configure: { modes.append($0) }, setActive: { activations.append($0) })

        try session.acquire(.playback)
        try session.acquire(.meter)
        try session.acquire(.recording)
        try session.acquire(.playback)
        session.release(.playback)
        session.release(.recording)
        #expect(modes == [.playback, .input])
        #expect(activations == [true])

        session.release(.meter)
        #expect(modes == [.playback, .input, .playback])
        #expect(activations == [true])
        session.release(.playback)
        #expect(activations == [true, false])
    }

    @Test func aFailedAcquisitionDoesNotKeepTheSessionActive() throws {
        struct Unavailable: Error {}
        var activations: [Bool] = []
        let session = HostAudioSession(
            configure: { if $0 == .input { throw Unavailable() } },
            setActive: { activations.append($0) }
        )
        try session.acquire(.playback)
        #expect(throws: Unavailable.self) { try session.acquire(.meter) }
        session.release(.playback)
        #expect(activations == [true, false])
    }

    #if os(iOS)
    @Test func liveSharedSessionSwitchesBetweenPlaybackAndPlayAndRecordOnIOS() throws {
        let hostSession = HostAudioSession.shared
        let avSession = AVAudioSession.sharedInstance()
        try hostSession.acquire(.playback)
        defer { hostSession.release(.playback) }
        #expect(avSession.category == .playback)

        try hostSession.acquire(.meter)
        defer { hostSession.release(.meter) }
        #expect(avSession.category == .playAndRecord)

        try hostSession.acquire(.recording)
        #expect(avSession.category == .playAndRecord)
        hostSession.release(.recording)
        #expect(avSession.category == .playAndRecord)

        hostSession.release(.meter)
        #expect(avSession.category == .playback)
    }
    #endif
}
