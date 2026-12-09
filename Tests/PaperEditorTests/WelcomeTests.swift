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
            usesAccount: { $0 == .claude },
            accountReady: [],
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
            usesAccount: { _ in false },
            accountReady: [],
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
            usesAccount: { _ in false },
            accountReady: [],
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
            usesAccount: { $0 == .claude },
            accountReady: [.claude],
            localModels: [],
            rememberedModel: .sonnet
        )
        #expect(status.isAvailable)
        #expect(status.readyProviders == [.claude])
        #expect(status.preferredModel == .sonnet)
    }

    /// Each provider that can sign in is ready on its account when its program is, whatever
    /// its key; on a key, when it has one, whatever its program.
    @Test func aiStatusFollowsEachProvidersSignIn() throws {
        let defaults = try #require(UserDefaults(suiteName: "WelcomeTests.\(UUID().uuidString)"))
        for provider in [AssistantProvider.claude, .openAI, .gemini] {
            func ready(account: Bool, programReady: Bool, key: Bool) -> Bool {
                WelcomeAIStatus.resolve(
                    hasKey: { key && $0 == provider.keyAccount },
                    usesAccount: { account && $0 == provider },
                    accountReady: programReady ? [provider] : [],
                    localModels: [],
                    rememberedModel: .opus,
                    defaults: defaults
                ).readyProviders.contains(provider)
            }
            #expect(ready(account: true, programReady: true, key: false), "\(provider)")
            #expect(!ready(account: true, programReady: false, key: true), "\(provider)")
            #expect(ready(account: false, programReady: false, key: true), "\(provider)")
            #expect(!ready(account: false, programReady: true, key: false), "\(provider)")
        }
        // OpenAI on its account, ready: its first model is the one offered.
        let status = WelcomeAIStatus.resolve(
            hasKey: { _ in false }, usesAccount: { $0 == .openAI }, accountReady: [.openAI],
            localModels: [], rememberedModel: .opus, defaults: defaults
        )
        #expect(status.readyProviders == [.openAI])
        #expect(status.preferredModel == AssistantSession.Model.openAI[0])
    }

    /// The dock's model is checked again once the probes have run: an id agy no longer lists
    /// moves to one it does, as the chat itself would move it.
    @MainActor @Test func theDocksModelIsOneTheMenuOffers() throws {
        let suite = "WelcomeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
        let status = WelcomeAIStatus.resolve(
            hasKey: { _ in false }, usesAccount: { $0 == .gemini || $0 == .claude }, accountReady: [.gemini],
            localModels: ["llama3"], rememberedModel: .opus, defaults: defaults
        )
        #expect(status.readyProviders == [.gemini, .local])
        // agy has not listed any yet: every id stands, as for the chat.
        let argon = AssistantSession.Model(.gemini, "gemini-4-argon")
        #expect(status.validated(argon, defaults: defaults) == argon)
        // It has: one it lists stays, one it does not gives way to the first it does.
        defaults.set("gemini-4-neon\ngemini-4-carbon", forKey: AssistantSettings.antigravityModelsKey)
        #expect(status.validated(argon, defaults: defaults) == AssistantSession.Model(.gemini, "gemini-4-neon"))
        let carbon = AssistantSession.Model(.gemini, "gemini-4-carbon")
        #expect(status.validated(carbon, defaults: defaults) == carbon)
        // A provider not ready, or a local model not listed, takes the preferred one.
        #expect(status.validated(.sonnet, defaults: defaults) == status.preferredModel)
        #expect(status.validated(AssistantSession.Model(.local, "gone"), defaults: defaults) == status.preferredModel)
        #expect(status.validated(AssistantSession.Model(.local, "llama3"), defaults: defaults) == AssistantSession.Model(.local, "llama3"))
    }

    /// Each provider's probe is shown as it answers: a slow agy holds back only Gemini.
    @MainActor @Test func eachProbeIsPublishedAsItAnswers() async {
        final class Gate { var open = false; var published: [(AssistantProvider, Bool)] = [] }
        let gate = Gate()
        let probe: @MainActor (AssistantProvider) async -> Bool = { provider in
            if provider == .gemini { while !gate.open { try? await Task.sleep(for: .milliseconds(2)) } }
            return provider != .openAI
        }
        let run = Task { await WelcomeAIStatus.probeAccounts([.claude, .openAI, .gemini], probe: probe) { gate.published.append(($0, $1)) } }
        #expect(await eventually(within: 30) { gate.published.count == 2 })
        #expect(Set(gate.published.map(\.0)) == [.claude, .openAI])
        #expect(gate.published.first { $0.0 == .claude }?.1 == true)
        #expect(gate.published.first { $0.0 == .openAI }?.1 == false)
        gate.open = true
        await run.value
        #expect(gate.published.count == 3 && gate.published.last?.0 == .gemini && gate.published.last?.1 == true)

        // A run cancelled (the settings changed) publishes nothing more.
        let stale = Gate()
        let slow: @MainActor (AssistantProvider) async -> Bool = { _ in
            while !stale.open { try? await Task.sleep(for: .milliseconds(2)) }
            return true
        }
        let cancelled = Task { await WelcomeAIStatus.probeAccounts([.gemini], probe: slow) { stale.published.append(($0, $1)) } }
        try? await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        stale.open = true
        await cancelled.value
        #expect(stale.published.isEmpty)
    }

    @Test func codexSignInIsWhatLoginStatusSays() {
        #expect(WelcomeAIStatus.isSignedIn(codexStatus: "Logged in using ChatGPT\n", exitCode: 0))
        #expect(WelcomeAIStatus.isSignedIn(codexStatus: "WARNING: something\nLogged in using ChatGPT\n", exitCode: 0))
        // Signed in, but not on a ChatGPT account: the chat would refuse it.
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "API key configured - sk-test-***00000\nAuthentication is checked when you send a request.\n", exitCode: 0))
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "Logged in using an API key - sk-…\n", exitCode: 0))
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "Logged in using access token\n", exitCode: 0))
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "Logged in using Amazon Bedrock API key\n", exitCode: 0))
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "Not logged in\n", exitCode: 1))
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "Not logged in\n", exitCode: 0))
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "Logged in using ChatGPT", exitCode: 1))
        #expect(!WelcomeAIStatus.isSignedIn(codexStatus: "", exitCode: 0))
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

    /// A prompt a paired phone sent carries its photo, and says where it came from: the
    /// window opened for it is the one sent to phones.
    @MainActor @Test func promptLaunchFromAPhoneCarriesItsPhotoAndSaysSo() {
        let launch = WelcomePromptLaunch()
        let photo = [AssistantReference(.media(AssistantMedia(name: "Photo", frames: [.init(time: 0, data: Data([1]))], duration: nil, thumbnail: nil)))]
        launch.enqueue(prompt: "Build a timer", model: .opus, references: photo, fromPhone: true, now: 100)
        let request = launch.consume(for: NSObject(), now: 101)
        #expect(request?.references == photo && request?.fromPhone == true)
        // One typed on the Mac has neither.
        launch.enqueue(prompt: "Build a timer", model: .opus, now: 200)
        let typed = launch.consume(for: NSObject(), now: 201)
        #expect(typed?.references.isEmpty == true && typed?.fromPhone == false)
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

    /// A phone's prompt is for the new document opened for it: a file the person opens at
    /// that moment does not take it, and it is still there for the window that should.
    @MainActor @Test func aPhonesPromptGoesOnlyToAWindowWithNoFile() {
        let launch = WelcomePromptLaunch()
        launch.enqueue(prompt: "A timer", model: .opus, fromPhone: true, now: 100)
        #expect(launch.consume(for: NSObject(), hasFile: true, now: 101) == nil)
        #expect(launch.isPending(now: 101))
        #expect(launch.consume(for: NSObject(), hasFile: false, now: 102)?.prompt == "A timer")
        // The person's own goes to whatever opens next, as before.
        launch.enqueue(prompt: "Mine", model: .opus, now: 200)
        #expect(launch.consume(for: NSObject(), hasFile: true, now: 201)?.prompt == "Mine")
    }
}
