import Foundation
import PaperEngine
import PaperGallery
import Testing
@testable import PaperEditor

struct WelcomeTests {
    @Test func recentsKeepTangoFilesThatAreStillThere() {
        let urls = [
            URL(fileURLWithPath: "/Users/me/Work/Onboarding.tango"),
            URL(fileURLWithPath: "/Users/me/Work/notes.txt"),
            URL(fileURLWithPath: "/Users/me/Gone.tango"),
            URL(fileURLWithPath: "/Users/me/Work/./Onboarding.tango"),
            URL(fileURLWithPath: "/Volumes/Shared/Team.tango"),
            FileManager.default.temporaryDirectory.appendingPathComponent("Gallery-1/Card That Opens.tango"),
        ]
        let recents = WelcomeRecent.list(urls, home: "/Users/me", exists: { !$0.path.hasSuffix("Gone.tango") }, modified: { _ in nil })
        #expect(recents.map(\.name) == ["Onboarding", "Team"])
        #expect(recents.map(\.folder) == ["~/Work", "/Volumes/Shared"])
    }

    @Test func theHomeFolderIsOnlyAbbreviatedWhole() {
        #expect(WelcomeRecent.abbreviated("/Users/me", home: "/Users/me") == "~")
        #expect(WelcomeRecent.abbreviated("/Users/meg/Work", home: "/Users/me") == "/Users/meg/Work")
    }

    @Test func featuredExamplesAreTheGallerysFirst() {
        #expect(WelcomeView.featuredItems.map(\.id) == Gallery.items.prefix(WelcomeView.featuredCount).map(\.id))
        #expect(WelcomeView.featuredItems.count == WelcomeView.featuredCount)
    }

    // MARK: - Infinite Carousel Math

    @Test func wrappedIndexHandlesNegativeAndLargeSlots() {
        #expect(InfiniteCarouselMath.wrappedIndex(0, count: 12) == 0)
        #expect(InfiniteCarouselMath.wrappedIndex(12, count: 12) == 0)
        #expect(InfiniteCarouselMath.wrappedIndex(15, count: 12) == 3)
        #expect(InfiniteCarouselMath.wrappedIndex(-1, count: 12) == 11)
        #expect(InfiniteCarouselMath.wrappedIndex(-13, count: 12) == 11)
        #expect(InfiniteCarouselMath.wrappedIndex(5, count: 0) == 0)
    }

    @Test func shortestStepWrapsAroundCircularTrack() {
        #expect(InfiniteCarouselMath.shortestStep(from: 11, to: 0, count: 12) == 1)
        #expect(InfiniteCarouselMath.shortestStep(from: 0, to: 11, count: 12) == -1)
        #expect(InfiniteCarouselMath.shortestStep(from: 2, to: 4, count: 12) == 2)
        #expect(InfiniteCarouselMath.shortestStep(from: 4, to: 2, count: 12) == -2)
        #expect(InfiniteCarouselMath.shortestStep(from: 3, to: 3, count: 12) == 0)
    }

    @Test func carouselTransformIsSymmetricAndPeaksAtCenter() {
        let center = InfiniteCarouselMath.transform(distance: 0)
        let left = InfiniteCarouselMath.transform(distance: -1)
        let right = InfiniteCarouselMath.transform(distance: 1)
        let far = InfiniteCarouselMath.transform(distance: 3)

        #expect(center.isCentered)
        #expect(center.scale == 1)
        #expect(center.xOffset == 0)
        #expect(center.rotationDegrees == 0)
        #expect(center.opacity == 1)

        #expect(!left.isCentered && !right.isCentered)
        #expect(left.xOffset == -right.xOffset)
        #expect(left.rotationDegrees == -right.rotationDegrees)
        #expect(left.scale == right.scale)
        #expect(center.zIndex > right.zIndex)
        #expect(right.zIndex > far.zIndex)
        #expect(right.scale > far.scale)
        #expect(right.opacity > far.opacity)
    }

    @Test func hitSlotFindsCenterSideAndMissesEmptyStage() {
        let stage = CGSize(width: 1000, height: 310)
        let cardWidth: CGFloat = 128
        let cardHeight: CGFloat = 276

        #expect(InfiniteCarouselMath.hitSlot(at: CGPoint(x: 500, y: 155), in: stage, position: 2, cardWidth: cardWidth, cardHeight: cardHeight) == 2)
        #expect(InfiniteCarouselMath.hitSlot(at: CGPoint(x: 654, y: 160), in: stage, position: 2, cardWidth: cardWidth, cardHeight: cardHeight) == 3)
        #expect(InfiniteCarouselMath.hitSlot(at: CGPoint(x: 346, y: 160), in: stage, position: 2, cardWidth: cardWidth, cardHeight: cardHeight) == 1)
        #expect(InfiniteCarouselMath.hitSlot(at: CGPoint(x: 15, y: 155), in: stage, position: 2, cardWidth: cardWidth, cardHeight: cardHeight) == nil)
    }

    // MARK: - AI Availability & Launch Handoff

    @Test func aiStatusIsUnavailableWhenNoProviderIsHookedUp() {
        let status = WelcomeAIStatus.resolve(
            hasKey: { _ in false },
            claudeUsesKey: false,
            claudeAccountReady: false,
            localModels: [],
            rememberedModel: .opus
        )
        #expect(!status.isAvailable)
        #expect(status.readyProviders.isEmpty)
    }

    @Test func aiStatusSelectsReadyProviderAndFallsBackFromUnreadyRememberedModel() {
        let geminiModel = AssistantSession.Model.gemini[0]
        let status = WelcomeAIStatus.resolve(
            hasKey: { $0 == AssistantProvider.gemini.keyAccount },
            claudeUsesKey: true,
            claudeAccountReady: false,
            localModels: [],
            rememberedModel: .opus
        )
        #expect(status.isAvailable)
        #expect(status.readyProviders == [.gemini])
        #expect(status.preferredModel == geminiModel)
    }

    @Test func aiStatusKeepsRememberedLocalModelWhenListed() {
        let local = AssistantSession.Model(.local, "qwen3-32b")
        let status = WelcomeAIStatus.resolve(
            hasKey: { _ in false },
            claudeUsesKey: true,
            claudeAccountReady: false,
            localModels: ["llama3", "qwen3-32b"],
            rememberedModel: local
        )
        #expect(status.isAvailable)
        #expect(status.readyProviders == [.local])
        #expect(status.preferredModel == local)
    }

    @Test func aiStatusRecognizesClaudeAccountWhenReady() {
        let status = WelcomeAIStatus.resolve(
            hasKey: { _ in false },
            claudeUsesKey: false,
            claudeAccountReady: true,
            localModels: [],
            rememberedModel: .sonnet
        )
        #expect(status.isAvailable)
        #expect(status.readyProviders == [.claude])
        #expect(status.preferredModel == .sonnet)
    }

    @Test func claudeSignInIsWhatAuthStatusSays() {
        #expect(WelcomeAIStatus.isSignedIn(authStatus: Data(#"{"loggedIn": true, "authMethod": "claude.ai"}"#.utf8)))
        #expect(!WelcomeAIStatus.isSignedIn(authStatus: Data(#"{"loggedIn": false}"#.utf8)))
        #expect(!WelcomeAIStatus.isSignedIn(authStatus: Data("Not logged in".utf8)))
        #expect(!WelcomeAIStatus.isSignedIn(authStatus: Data()))
    }

    @Test func claudeProgramPrefersTheBundledOneThenKnownInstalls() {
        let home = URL(fileURLWithPath: "/Users/me")
        let bundled = URL(fileURLWithPath: "/Bundled/claude")
        #expect(WelcomeAIStatus.claudeProgram(home: home, bundled: bundled, isExecutable: { _ in true }) == bundled)
        #expect(WelcomeAIStatus.claudeProgram(home: home, bundled: nil, isExecutable: { $0 == "/opt/homebrew/bin/claude" })?.path == "/opt/homebrew/bin/claude")
        #expect(WelcomeAIStatus.claudeProgram(home: home, bundled: nil, isExecutable: { _ in false }) == nil)
    }

    @MainActor @Test func promptLaunchConsumesOnceAndExpiresStaleRequests() {
        let launch = WelcomePromptLaunch()
        let window = NSObject()
        launch.enqueue(prompt: "   ", model: .opus, now: 100)
        #expect(launch.consume(for: window, now: 101) == nil)

        launch.enqueue(prompt: "  Build a timer  ", model: .sonnet, now: 100)
        let opened = NSObject()
        let first = launch.consume(for: opened, now: 105)
        #expect(first?.prompt == "Build a timer")
        #expect(first?.model == .sonnet)
        #expect(launch.consume(for: NSObject(), now: 106) == nil)

        launch.enqueue(prompt: "Expired prompt", model: .opus, now: 200)
        #expect(launch.consume(for: NSObject(), now: 200 + WelcomePromptLaunch.maxAge + 1) == nil)
    }

    /// A window already open when the prompt was sent (a tab brought forward, a restored
    /// window) never takes it; the window opened for it does.
    @MainActor @Test func promptLaunchGoesOnlyToAWindowOpenedAfterIt() {
        let launch = WelcomePromptLaunch()
        let older = NSObject()
        #expect(launch.consume(for: older, now: 10) == nil)

        launch.enqueue(prompt: "Build a timer", model: .opus, now: 100)
        #expect(launch.consume(for: older, now: 101) == nil)
        let opened = NSObject()
        #expect(launch.consume(for: opened, now: 102)?.prompt == "Build a timer")

        // The next prompt is not for that window either, once it is open.
        launch.enqueue(prompt: "Another", model: .opus, now: 200)
        #expect(launch.consume(for: opened, now: 201) == nil)
        #expect(launch.consume(for: older, now: 201) == nil)
        #expect(launch.consume(for: NSObject(), now: 202)?.prompt == "Another")
    }
}
