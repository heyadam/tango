import Foundation
import Testing
@testable import PaperEditor

/// OpenCode Go as a provider: answering through the `opencode` signed in on this Mac or on a
/// Go key, as Settings chooses, the models the menu offers either way, and what Settings and
/// the chat say of its sign-in.
@MainActor @Suite struct OpenCodeProviderTests {
    private typealias Model = AssistantSession.Model

    private func defaults(_ test: String = #function) throws -> UserDefaults {
        let name = "OpenCodeProviderTests.\(test).\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: Settings

    /// Off unless chosen, as Codex's and Antigravity's: nothing runs `opencode` unasked.
    @Test func aKeyAnswersUnlessTheLoginIsChosen() throws {
        let defaults = try defaults()
        let kimi = Model(.openCode, "kimi-k3")
        #expect(AssistantProvider.openCode.hasAccountSignIn)
        #expect(!AssistantSettings.usesAccount(.openCode, defaults))
        #expect(!AssistantSettings.accountProviders(defaults).contains(.openCode))
        #expect(AssistantProvider.credentials(for: kimi, defaults: defaults) == "key")

        defaults.set(true, forKey: AssistantSettings.openCodeUsesAccountKey)
        #expect(AssistantSettings.usesAccount(.openCode, defaults))
        #expect(AssistantSettings.accountProviders(defaults).contains(.openCode))
        #expect(AssistantProvider.credentials(for: kimi, defaults: defaults) == "account")
    }

    @Test func itsNamesAndItsKey() {
        let provider = AssistantProvider.openCode
        #expect(provider.name == "OpenCode Go")
        #expect(provider.accountProgram == "OpenCode")
        #expect(provider.accountName == "OpenCode Account")
        #expect(provider.keyAccount == AIKeys.openCode)
        #expect(AIKeys.accounts.contains(AIKeys.openCode))
        #expect(provider.consoleURL?.host == "opencode.ai")
    }

    @Test func theLoginIsTheProgramAndAKeyIsADirectLine() async throws {
        let defaults = try defaults()
        let keys = AIKeys(vault: MemoryVault(), defaults: defaults)
        let kimi = Model(.openCode, "kimi-k3")
        defaults.set(true, forKey: AssistantSettings.openCodeUsesAccountKey)
        #expect(AssistantProvider.transport(for: kimi, keys: keys, defaults: defaults) is OpenCodeTransport)

        defaults.set(false, forKey: AssistantSettings.openCodeUsesAccountKey)
        // Without a key it says where to add one, or to go back to the login.
        let keyless = try #require(AssistantProvider.transport(for: kimi, keys: keys, defaults: defaults) as? ChatTransport)
        do {
            try await keyless.start { _ in }
            Issue.record("A line with no key started")
        } catch let error as AssistantSetupError {
            #expect(error.message.contains("Add an OpenCode Go API key in Settings"))
            #expect(error.message.contains("this Mac's OpenCode login"))
        }

        try keys.set("go-key", account: AIKeys.openCode)
        let line = try #require(AssistantProvider.transport(for: kimi, keys: keys, defaults: defaults) as? ChatTransport)
        #expect(line.config.model == "kimi-k3")
        #expect(line.config.key == "go-key")
        #expect(line.currentKey?() == "go-key")
        try await line.start { _ in }
        line.stop()
    }

    @Test func papertoolsLineIsGosOwn() throws {
        let line = try #require(AssistantProvider.chatTransport(for: Model(.openCode, "kimi-k3"), key: "go-key", seesPictures: false) as? ChatTransport)
        #expect(line.config.model == "kimi-k3" && line.config.key == "go-key")
        #expect(!line.config.sendsPictures)
        #expect(line.config.base.host == "opencode.ai")
    }

    // MARK: The menu

    @Test func theMenuOffersWhatTheLoginListed() throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AssistantSettings.openCodeUsesAccountKey)
        // Nothing listed yet (and no catalog): the menu is empty, and a remembered model stays
        // rather than turning into Opus.
        let remembered = Model(.openCode, "glm-6")
        #expect(Model.models(for: .openCode, defaults: defaults).isEmpty)
        #expect(AssistantSettings.offered(remembered, defaults) == remembered)
        AssistantSettings.remember(remembered, in: defaults)
        #expect(AssistantSettings.model(defaults) == remembered)

        defaults.set("kimi-k3\ngpt-6-luna\nclaude-haiku-5-5", forKey: OpenCodeTransport.modelsKey)
        #expect(AssistantSettings.accountModels(.openCode, defaults) == ["kimi-k3", "gpt-6-luna", "claude-haiku-5-5"])
        #expect(Model.models(for: .openCode, defaults: defaults).map(\.rawValue) == ["kimi-k3", "gpt-6-luna", "claude-haiku-5-5"])
        #expect(Model.models(for: .openCode, defaults: defaults).allSatisfy { $0.provider == .openCode })
        // Once listed, a model the login no longer offers gives way to the first it does.
        #expect(AssistantSettings.offered(remembered, defaults) == Model(.openCode, "kimi-k3"))
        #expect(AssistantSettings.offered(Model(.openCode, "gpt-6-luna"), defaults) == Model(.openCode, "gpt-6-luna"))
    }

    @Test func onAKeyTheMenuIsGosCatalogNotWhatTheLoginListed() throws {
        let defaults = try defaults()
        defaults.set("kimi-k3", forKey: OpenCodeTransport.modelsKey)
        defaults.set(false, forKey: AssistantSettings.openCodeUsesAccountKey)
        #expect(Model.models(for: .openCode, defaults: defaults).map(\.rawValue) == GoCatalog.models(defaults).map(\.id))
        // While the catalog is empty a remembered model is kept.
        if GoCatalog.models(defaults).isEmpty {
            #expect(AssistantSettings.offered(Model(.openCode, "glm-6"), defaults) == Model(.openCode, "glm-6"))
        }
    }

    /// Go's catalog as `GoCatalog.refresh` keeps it.
    private let catalog = [
        CatalogModel(id: "kimi-k3", name: "Kimi K3", vision: true, api: GoCatalog.API.completions),
        CatalogModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", vision: true, api: GoCatalog.API.messages),
        CatalogModel(id: "gemini-4-argon", name: "Gemini 4 Argon", api: "generate-content"),
    ]

    @Test func onAKeyTheMenuIsTheModelsAKeyReaches() throws {
        let defaults = try defaults()
        defaults.set(AssistantSettings.text(of: catalog), forKey: GoCatalog.catalogKey)
        defaults.set("hy4-flash", forKey: OpenCodeTransport.modelsKey)
        defaults.set(false, forKey: AssistantSettings.openCodeUsesAccountKey)
        let keyModels = GoCatalog.keyModels(defaults).map(\.id)
        #expect(!keyModels.isEmpty)
        #expect(Model.models(for: .openCode, defaults: defaults).map(\.rawValue) == keyModels)
        // What the login listed is not offered on a key; a model the key cannot reach gives way.
        #expect(!keyModels.contains("hy4-flash"))
        #expect(AssistantSettings.offered(Model(.openCode, "hy4-flash"), defaults) == Model(.openCode, keyModels[0]))
    }

    @Test func aModelIsTitledByGosCatalog() throws {
        // `title` reads the catalog the app keeps; it is put back as it was in the same turn.
        let standard = UserDefaults.standard
        let kept = standard.string(forKey: GoCatalog.catalogKey)
        standard.set(AssistantSettings.text(of: catalog), forKey: GoCatalog.catalogKey)
        let kimi = Model(.openCode, "kimi-k3").title
        let haiku = Model(.openCode, "claude-haiku-5-5").title
        let unknown = Model(.openCode, "not-in-the-catalog").title
        if let kept { standard.set(kept, forKey: GoCatalog.catalogKey) } else { standard.removeObject(forKey: GoCatalog.catalogKey) }
        #expect(kimi == "Kimi K3")
        #expect(haiku == "Claude Haiku 5.5")
        #expect(unknown == "not-in-the-catalog")
    }

    @Test func theLoginsMenuIsTheCatalogUntilOpenCodeHasListedItsOwn() throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AssistantSettings.openCodeUsesAccountKey)
        defaults.set(AssistantSettings.text(of: catalog), forKey: GoCatalog.catalogKey)
        // Not yet asked: the catalog, so the menu is not empty before the first check.
        #expect(Model.models(for: .openCode, defaults: defaults).map(\.rawValue) == GoCatalog.keyModels(defaults).map(\.id))
        // Once `opencode` has listed what this account's Go offers, that.
        defaults.set("hy4-flash\nkimi-k3", forKey: OpenCodeTransport.modelsKey)
        #expect(Model.models(for: .openCode, defaults: defaults).map(\.rawValue) == ["hy4-flash", "kimi-k3"])
    }

    @Test func aModelIsNamedOnTheCommandLineWithItsPrefix() {
        #expect(Model(named: "opencode:kimi-k3") == Model(.openCode, "kimi-k3"))
        #expect(Model(named: "opencode-go:gpt-6-luna") == Model(.openCode, "gpt-6-luna"))
        #expect(Model(named: "OpenCode:claude-haiku-5-5") == Model(.openCode, "claude-haiku-5-5"))
        #expect(Model(named: "opencode:") == nil)
        #expect(Model(stored: "openCode:kimi-k3") == Model(.openCode, "kimi-k3"))
        // Not in the catalog, a model is shown by its id.
        #expect(Model(.openCode, "made-up-model").title == "made-up-model")
    }

    @Test func aModelThinksUnlessGosCatalogSaysItDoesNot() {
        let goModels = [CatalogModel(id: "kimi-k3", reasoning: true), CatalogModel(id: "plain", reasoning: false)]
        #expect(AssistantSettings.thinks(Model(.openCode, "kimi-k3"), openRouterModels: [], goModels: goModels))
        #expect(!AssistantSettings.thinks(Model(.openCode, "plain"), openRouterModels: [], goModels: goModels))
        #expect(AssistantSettings.thinks(Model(.openCode, "unknown"), openRouterModels: [], goModels: goModels))
    }

    @Test func theMenuAsksForAKeyOnlyOnAKey() {
        #expect(AssistantComposer.needsKey(.openCode, usesAccount: false, hasKey: false))
        #expect(!AssistantComposer.needsKey(.openCode, usesAccount: false, hasKey: true))
        #expect(!AssistantComposer.needsKey(.openCode, usesAccount: true, hasKey: false))
    }

    // MARK: Signing in

    private func probes(_ openCode: @escaping () async -> AccountCheck) -> AccountProbes {
        AccountProbes(
            environment: [:],
            findNode: { nil },
            claudeProgram: { nil },
            claudeAuthStatus: { _ in nil },
            findProgram: { _ in nil },
            codexStatus: { _ in nil },
            antigravity: { .unknown(.gemini, timedOut: false) },
            openCode: openCode
        )
    }

    @Test func eachAnswerOfTheProgramIsShownWithItsFix() async throws {
        #expect(await AccountCheck.check(.openCode, probes: probes { .signedIn }) == .signedIn)
        let cases: [(OpenCodeTransport.Check, AccountCheck)] = [
            (.ready, .signedIn),
            (.signedOut, .signedOut(.openCode)),
            (.noSubscription, .noSubscription(.openCode)),
            (.missing, .missing(.openCode)),
            (.failed, .unknown(.openCode, timedOut: false)),
        ]
        for (answer, check) in cases {
            #expect(AccountCheck.reading(openCode: answer) == check)
        }

        let signedOut = try #require(AccountCheck.signedOut(.openCode).fix)
        #expect(signedOut.title == "OpenCode isn't signed in")
        #expect(signedOut.detail.contains("OpenCode account") && signedOut.signIn == .openCode)

        let noGo = try #require(AccountCheck.noSubscription(.openCode).fix)
        #expect(noGo.title.contains("no Go subscription"))
        #expect(noGo.link?.url.absoluteString == "https://opencode.ai/go")
        #expect(noGo.signIn == nil && !AccountCheck.noSubscription(.openCode).isReady)
        #expect(AccountCheck.noSubscription(.openCode).status == nil)

        let missing = try #require(AccountCheck.missing(.openCode).fix)
        #expect(missing.title == "OpenCode not found")
        #expect(missing.command == "curl -fsSL https://opencode.ai/v2/install | bash")
        #expect(missing.detail.contains("npm install -g @opencode/cli"))

        let unknown = try #require(AccountCheck.unknown(.openCode, timedOut: false).fix)
        #expect(unknown.command == "opencode auth list")
    }

    @Test func aReadyCheckCountsForAnHourAndIsShared() async throws {
        let defaults = try defaults()
        let now = Date(timeIntervalSince1970: 1_000_000)
        var asked = 0
        let found: @MainActor () async -> URL? = { URL(fileURLWithPath: "/usr/local/bin/opencode") }
        #expect(await WelcomeAIStatus.checkOpenCode(defaults: defaults, now: now, find: found) { _ in asked += 1; return .ready } == .signedIn)
        #expect(defaults.double(forKey: OpenCodeTransport.refreshedKey) == now.timeIntervalSince1970)
        // Within the hour it is not asked again while `opencode` can be found.
        #expect(await WelcomeAIStatus.checkOpenCode(defaults: defaults, now: now.addingTimeInterval(600), find: found) { _ in asked += 1; return .ready } == .readyRecently)
        #expect(asked == 1)
        // Gone since: missing, and the hour is forgotten.
        #expect(await WelcomeAIStatus.checkOpenCode(defaults: defaults, now: now.addingTimeInterval(600), find: { nil }) { _ in asked += 1; return .ready } == .missing(.openCode))
        #expect(defaults.double(forKey: OpenCodeTransport.refreshedKey) == 0)
        // An hour later it is asked again; an account without Go is not ready and keeps no hour.
        #expect(await WelcomeAIStatus.checkOpenCode(defaults: defaults, now: now.addingTimeInterval(4000), find: found) { _ in asked += 1; return .noSubscription } == .noSubscription(.openCode))
        #expect(asked == 2 && defaults.double(forKey: OpenCodeTransport.refreshedKey) == 0)

        // Settings and Welcome asking at once share one check.
        let other = try self.defaults("shared")
        final class Count { var value = 0 }
        let shared = Count()
        let first = Task { @MainActor in
            await WelcomeAIStatus.checkOpenCode(defaults: other, now: now, find: found) { _ in
                shared.value += 1
                try? await Task.sleep(for: .milliseconds(50))
                return .ready
            }
        }
        let second = Task { @MainActor in
            await WelcomeAIStatus.checkOpenCode(defaults: other, now: now, find: found) { _ in shared.value += 1; return .ready }
        }
        let answers = [await first.value, await second.value]
        #expect(answers.allSatisfy { $0 == .signedIn || $0 == .readyRecently })
        #expect(shared.value == 1)
    }

    @Test func signedOutIsASignInProblemAndNoGoIsNot() {
        #expect(AssistantSession.isSignInProblem(OpenCodeTransport.signedOut))
        #expect(!AssistantSession.isSignInProblem(OpenCodeTransport.noSubscription))
        #expect(!AssistantSession.isSignInProblem(OpenCodeTransport.notFound))
        #expect(AssistantSession.signedOutText(for: .openCode) == "OpenCode is not signed in on this Mac. Sign in with your OpenCode account, then send your message again.")
        #expect(AssistantSession.signInTitle(for: .openCode) == "Sign In to OpenCode…")
        let command = AssistantSession.signInCommand(for: .openCode)
        #expect(command.program == "opencode" && command.arguments == ["auth", "login"])
        #expect(AssistantSession.statusCommand(for: .openCode) == "opencode auth list")
    }

    @Test func theWarningNamesOpenCodeWhileItIsOnItsLogin() {
        #expect(AISettingsPane.accountWarning(for: [.openCode]) == "Account sign-in uses the OpenCode program signed in on this Mac. It is for development on your own Mac only: a build you distribute must use API keys.")
        #expect(AISettingsPane.accountWarning(for: [.claude, .openCode])?.contains("the Claude Code and OpenCode programs") == true)
    }

    @Test func opencodesInstallerFolderIsSearched() {
        let candidates = ProcessTransport.programCandidates("opencode", home: URL(fileURLWithPath: "/Users/me")) { _ in [] }
        #expect(candidates.contains("/Users/me/.opencode/bin/opencode"))
    }
}
