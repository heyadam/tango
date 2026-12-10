import Testing
@testable import PaperHost

@Suite struct HostAudioSessionTests {
    @Test func keepsInputAndPlaybackActiveUntilTheirLastUserLeaves() throws {
        var modes: [HostAudioSession.Mode] = []
        var activations: [Bool] = []
        let session = HostAudioSession(configure: { modes.append($0) }, setActive: { activations.append($0) })

        try session.acquire(.playback)
        try session.acquire(.input)
        try session.acquire(.input)
        try session.acquire(.playback)
        session.release(.playback)
        session.release(.input)
        #expect(modes == [.playback, .input])
        #expect(activations == [true])

        session.release(.input)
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
        #expect(throws: Unavailable.self) { try session.acquire(.input) }
        session.release(.playback)
        #expect(activations == [true, false])
    }

    @Test func systemDeactivationClearsActivationSoNextAcquireReactivatesEvenInSameMode() throws {
        var modes: [HostAudioSession.Mode] = []
        var activations: [Bool] = []
        let session = HostAudioSession(configure: { modes.append($0) }, setActive: { activations.append($0) })

        try session.acquire(.input)
        try session.acquire(.input)
        #expect(modes == [.input])
        #expect(activations == [true])

        // System deactivation marks session inactive without dropping remaining holders,
        // and releasing one holder does not reactivate while interrupted.
        session.noteDeactivated()
        session.release(.input)
        #expect(activations == [true])

        // Re-acquiring while still in .input explicitly reactivates the session.
        try session.acquire(.input)
        #expect(modes == [.input])
        #expect(activations == [true, true])

        session.release(.input)
        session.release(.input)
        #expect(activations == [true, true, false])
    }

    @Test func ensureActiveReactivatesHeldPlaybackAndDeactivationHandlersSeeClearedState() throws {
        var modes: [HostAudioSession.Mode] = []
        var activations: [Bool] = []
        let session = HostAudioSession(configure: { modes.append($0) }, setActive: { activations.append($0) })

        var observedStates: [Bool] = []
        let observerID = session.observeDeactivation {
            observedStates.append(session.isActive)
        }

        try session.acquire(.playback)
        try session.ensureActive()
        #expect(activations == [true])

        // System deactivation clears isActive before notifying observers, and ensureActive reactivates without adding a refcount.
        session.noteDeactivated()
        #expect(observedStates == [false])
        try session.ensureActive()
        #expect(session.isActive)
        #expect(modes == [.playback])
        #expect(activations == [true, true])

        // Removing the observer stops further deactivation callbacks; a single release still deactivates.
        session.removeDeactivationObserver(observerID)
        session.noteDeactivated()
        #expect(observedStates == [false])

        try session.ensureActive()
        session.release(.playback)
        #expect(activations == [true, true, true, false])
    }

    @Test func staleDeactivationGenerationNeverInvalidatesNewActivation() throws {
        var activations: [Bool] = []
        let session = HostAudioSession(configure: { _ in }, setActive: { activations.append($0) })
        var callbackCount = 0
        _ = session.observeDeactivation { callbackCount += 1 }

        try session.acquire(.input)
        let staleGeneration = session.currentActivationGeneration()
        session.release(.input)
        try session.acquire(.playback)
        #expect(session.isActive)

        // Queued deactivation from the earlier activation must not clear the fresh activation.
        session.noteDeactivated(ifGeneration: staleGeneration)
        #expect(session.isActive)
        #expect(callbackCount == 0)

        session.release(.playback)
        #expect(activations == [true, false, true, false])
    }

    @Test func deactivationDuringSetActiveTrueTargetsTheNewActivation() throws {
        var capturedGeneration: UInt64?
        var session: HostAudioSession!
        session = HostAudioSession(
            configure: { _ in },
            setActive: { active in
                if active {
                    capturedGeneration = session.currentActivationGeneration()
                }
            }
        )

        try session.acquire(.playback)
        let captured = try #require(capturedGeneration)
        session.noteDeactivated(ifGeneration: captured)
        #expect(!session.isActive)

        session.release(.playback)
    }

    @Test func failedActivationAfterCategorySwitchStillRestoresPlaybackOnRetry() throws {
        struct Unavailable: Error {}
        var modes: [HostAudioSession.Mode] = []
        var activations: [Bool] = []
        var shouldFailActivation = false
        let session = HostAudioSession(
            configure: { modes.append($0) },
            setActive: { active in
                if active, shouldFailActivation { throw Unavailable() }
                activations.append(active)
            }
        )

        try session.acquire(.playback)
        session.noteDeactivated()
        shouldFailActivation = true
        #expect(throws: Unavailable.self) { try session.acquire(.input) }

        shouldFailActivation = false
        try session.ensureActive()
        #expect(session.isActive)
        #expect(modes == [.playback, .input, .playback])

        session.release(.playback)
        #expect(activations == [true, true, false])
    }

    @Test func queuedDeactivationStillFiresAfterReleaseAndFailedReacquire() throws {
        struct Unavailable: Error {}
        var shouldFailActivation = false
        let session = HostAudioSession(
            configure: { _ in },
            setActive: { active in
                if active, shouldFailActivation { throw Unavailable() }
            }
        )
        var callbackCount = 0
        _ = session.observeDeactivation { callbackCount += 1 }

        try session.acquire(.input)
        let queued = session.currentActivationGeneration()
        session.release(.input)

        shouldFailActivation = true
        #expect(throws: Unavailable.self) { try session.acquire(.input) }

        // A failed re-acquire did not activate a newer session, so an earlier queued deactivation must still run.
        session.noteDeactivated(ifGeneration: queued)
        #expect(callbackCount == 1)
    }
}
