import Foundation
import Testing
@testable import PaperEditor

/// Claude, OpenAI and Gemini answering through Claude Code, Codex and Antigravity signed in
/// on this Mac: what Settings warns, what the menu offers, and what a signed-out program says.
@MainActor @Suite struct AccountSignInTests {
    private func defaults(_ test: String = #function) throws -> UserDefaults {
        let name = "AccountSignInTests.\(test).\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: Settings

    /// Probes that answer as a Mac with everything installed and signed in, for each test to
    /// change one thing.
    private func probes() -> AccountProbes {
        AccountProbes(
            environment: [:],
            findNode: { URL(fileURLWithPath: "/usr/local/bin/node") },
            claudeProgram: { URL(fileURLWithPath: "/usr/local/bin/claude") },
            claudeAuthStatus: { _ in Data(#"{"loggedIn": true}"#.utf8) },
            findProgram: { URL(fileURLWithPath: "/usr/local/bin/\($0)") },
            codexStatus: { _ in (Data("Logged in using ChatGPT\n".utf8), 0) },
            antigravity: { .signedIn }
        )
    }

    @Test func claudeIsAskedForNodeThenItsProgramThenItsSignIn() async {
        var probes = probes()
        #expect(await AccountCheck.check(.claude, probes: probes) == .signedIn)
        probes.claudeAuthStatus = { _ in Data(#"{"loggedIn": false}"#.utf8) }
        #expect(await AccountCheck.check(.claude, probes: probes) == .signedOut(.claude))
        // Timed out, or words not known here: nothing is said of the sign-in.
        probes.claudeAuthStatus = { _ in nil }
        #expect(await AccountCheck.check(.claude, probes: probes) == .unknown(.claude, timedOut: true))
        probes.claudeAuthStatus = { _ in Data("Error: something".utf8) }
        #expect(await AccountCheck.check(.claude, probes: probes) == .unknown(.claude, timedOut: false))
        probes.claudeProgram = { nil }
        #expect(await AccountCheck.check(.claude, probes: probes) == .missing(.claude))
        probes.environment = ["CLAUDE_CODE_OAUTH_TOKEN": "token"]
        #expect(await AccountCheck.check(.claude, probes: probes) == .signedIn)
        probes.findNode = { nil }
        #expect(await AccountCheck.check(.claude, probes: probes) == .missingNode)
    }

    @Test func codexIsAskedForItsProgramThenItsLogin() async {
        var probes = probes()
        #expect(await AccountCheck.check(.openAI, probes: probes) == .signedIn)
        probes.codexStatus = { _ in (Data("Not logged in\n".utf8), 1) }
        #expect(await AccountCheck.check(.openAI, probes: probes) == .signedOut(.openAI))
        probes.codexStatus = { _ in (Data("API key configured - sk-test-***00000\n".utf8), 0) }
        #expect(await AccountCheck.check(.openAI, probes: probes) == .otherLogin(.openAI))
        probes.codexStatus = { _ in (Data("Logged in using access token\n".utf8), 0) }
        #expect(await AccountCheck.check(.openAI, probes: probes) == .otherLogin(.openAI))
        // Failed (Node missing for an npm Codex, a crash) or timed out.
        probes.codexStatus = { _ in (Data("env: node: No such file or directory\n".utf8), 127) }
        #expect(await AccountCheck.check(.openAI, probes: probes) == .unknown(.openAI, timedOut: false))
        probes.codexStatus = { _ in nil }
        #expect(await AccountCheck.check(.openAI, probes: probes) == .unknown(.openAI, timedOut: true))
        probes.findProgram = { _ in nil }
        #expect(await AccountCheck.check(.openAI, probes: probes) == .missing(.openAI))
    }

    @Test func antigravitySaysWhyASessionDidNotOpen() async {
        let suite = "AccountSignInTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let agy: @MainActor () async -> URL? = { URL(fileURLWithPath: "/usr/local/bin/agy") }
        let answers: [(AntigravityTransport.SessionCheck, AccountCheck)] = [
            (.opened, .signedIn), (.signedOut, .signedOut(.gemini)), (.missing, .missing(.gemini)), (.failed, .unknown(.gemini, timedOut: false)),
        ]
        for (session, check) in answers {
            defaults.removeObject(forKey: AntigravityTransport.refreshedKey)
            #expect(await WelcomeAIStatus.checkAntigravity(defaults: defaults, find: agy, open: { _ in session }) == check)
        }
        // A session opened in the last hour is not opened again, and says only "Ready".
        let now = Date(timeIntervalSince1970: 1_000_000)
        defaults.set(now.timeIntervalSince1970 - 600, forKey: AntigravityTransport.refreshedKey)
        var opened = 0
        #expect(await WelcomeAIStatus.checkAntigravity(defaults: defaults, now: now, find: agy, open: { _ in opened += 1; return .opened }) == .readyRecently)
        #expect(opened == 0)
        #expect(AccountCheck.readyRecently.status == .ready("Ready"))
        #expect(AccountCheck.readyRecently.isReady)
    }

    @Test func eachProviderIsShownWithoutWaitingForASlowOne() async {
        final class Gate { var open = false }
        let gate = Gate()
        var shown: [AssistantProvider: AccountCheck] = [:]
        let run = Task {
            await WelcomeAIStatus.eachAnswer([.openAI, .gemini], probe: { provider -> AccountCheck in
                guard provider == .gemini else { return .missing(.openAI) }
                while !gate.open { try? await Task.sleep(for: .milliseconds(2)) }
                return .signedIn
            }) { provider, check in
                shown[provider] = check
            }
        }
        // Codex's problem is shown while agy is still opening its session.
        #expect(await eventually(within: 30) { shown[.openAI] == .missing(.openAI) })
        #expect(shown[.gemini] == nil)
        gate.open = true
        await run.value
        #expect(shown[.gemini] == .signedIn)
    }

    @Test func eachProblemSaysHowToFixIt() {
        #expect(AccountCheck.signedIn.status == .ready("Signed in"))
        #expect(AccountCheck.signedIn.fix == nil)
        #expect(AccountCheck.readyRecently.fix == nil)
        // A sign-in runs the program Tango found, not a command that may not be on the PATH.
        for provider in [AssistantProvider.claude, .openAI, .gemini] {
            #expect(AccountCheck.signedOut(provider).fix?.signIn == provider)
            #expect(AccountCheck.signedOut(provider).fix?.command == nil)
            #expect(AccountCheck.signedOut(provider).status == nil)
            #expect(AccountCheck.missing(provider).fix?.command != nil)
            // Timed out, checking again may do; failed, it says what to run to see why.
            #expect(AccountCheck.unknown(provider, timedOut: true).fix?.signIn == nil)
            #expect(AccountCheck.unknown(provider, timedOut: true).fix?.command == nil)
            #expect(AccountCheck.unknown(provider, timedOut: true).fix?.detail.contains("in time") == true)
            #expect(AccountCheck.unknown(provider, timedOut: false).fix?.command == AssistantSession.statusCommand(for: provider))
            #expect(AccountCheck.unknown(provider, timedOut: false).fix?.detail.contains("in time") == false)
        }
        #expect(AccountCheck.otherLogin(.openAI).fix?.signIn == .openAI)
        #expect(AccountCheck.missing(.claude).fix?.command == "curl -fsSL https://claude.ai/install.sh | bash")
        #expect(AccountCheck.missing(.openAI).fix?.command == "npm install -g @openai/codex")
        #expect(AccountCheck.missing(.gemini).fix?.command == "curl -fsSL https://antigravity.google/cli/install.sh | bash")
        #expect(AccountCheck.missingNode.fix?.link?.url.absoluteString == "https://nodejs.org")
        #expect(AccountCheck.unknown(.gemini, timedOut: true).fix?.title == "Couldn't check Antigravity")
        #expect(AssistantSession.statusCommand(for: .claude) == "claude auth status")
        #expect(AssistantSession.statusCommand(for: .openAI) == "codex login status")
        #expect(AssistantSession.statusCommand(for: .gemini) == "agy usage --json")
    }

    @Test func theWarningNamesOnlyTheProgramsInUse() {
        let tail = " signed in on this Mac. It is for development on your own Mac only: a build you distribute must use API keys."
        #expect(AISettingsPane.accountWarning(for: []) == nil)
        // Providers with no program never appear.
        #expect(AISettingsPane.accountWarning(for: [.openRouter, .local]) == nil)
        // Nor does Antigravity: Google's terms allow its CLI in another app over ACP.
        #expect(AISettingsPane.accountWarning(for: [.gemini]) == nil)
        // Nor Codex: OpenAI's app-server docs allow its ChatGPT sign-in in a local or open-source app.
        #expect(AISettingsPane.accountWarning(for: [.openAI]) == nil)
        #expect(AISettingsPane.accountWarning(for: [.openAI, .gemini]) == nil)
        let cases: [([AssistantProvider], String)] = [
            ([.claude], "the Claude Code program"),
            ([.claude, .openAI], "the Claude Code program"),
            ([.claude, .gemini], "the Claude Code program"),
            ([.claude, .openAI, .gemini], "the Claude Code program"),
        ]
        for (providers, named) in cases {
            #expect(AISettingsPane.accountWarning(for: providers) == "Account sign-in uses \(named)\(tail)", "\(providers)")
        }
    }

    @Test func theWarningFollowsTheSettings() throws {
        let defaults = try defaults()
        // Claude is on its login unless a key is chosen; OpenCode Go once its login is.
        defaults.set(true, forKey: AssistantSettings.openCodeUsesAccountKey)
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults))?.contains("the Claude Code and OpenCode programs") == true)
        defaults.set(false, forKey: AssistantSettings.openCodeUsesAccountKey)
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults))?.contains("the Claude Code program") == true)
        defaults.set(true, forKey: AssistantSettings.claudeUsesKeyKey)
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults)) == nil)
        defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
        #expect(AssistantSettings.accountProviders(defaults) == [.gemini])
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults)) == nil)
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults)) == nil)
        // Claude back on its login brings the warning back, naming Claude Code alone.
        defaults.set(false, forKey: AssistantSettings.claudeUsesKeyKey)
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults))?.contains("the Claude Code program") == true)
    }

    // MARK: The model menu

    @Test func onlyAProviderOnAKeyWithoutOneAsksForAKey() {
        for provider in [AssistantProvider.openAI, .gemini] {
            #expect(AssistantComposer.needsKey(provider, usesAccount: false, hasKey: false))
            #expect(!AssistantComposer.needsKey(provider, usesAccount: false, hasKey: true))
            #expect(!AssistantComposer.needsKey(provider, usesAccount: true, hasKey: false))
        }
        #expect(AssistantComposer.needsKey(.openRouter, usesAccount: false, hasKey: false))
        // Claude and local servers never offer a key in the menu.
        #expect(!AssistantComposer.needsKey(.claude, usesAccount: false, hasKey: false))
        #expect(!AssistantComposer.needsKey(.local, usesAccount: false, hasKey: false))
    }

    // MARK: Signed out

    @Test func signedOutProgramsAreSignInProblems() {
        for problem in [
            "Codex is not signed in on this Mac.",
            "Antigravity is not signed in on this Mac.",
            "Authentication required. Please sign in.",
            "Not logged in. Run `codex login` first.",
            "unexpected status 401 Unauthorized",
        ] {
            #expect(AssistantSession.isSignInProblem(problem), "\(problem)")
        }
        for problem in [
            "Codex was not found on this Mac. Install it, then run `codex login`.",
            "Antigravity's `agy` was not found on this Mac. Install it and sign in with `agy`.",
            "The agent stopped (code 1).", "Overloaded", "line 4012 of sidecar.mjs", "rate_limit_error",
        ] {
            #expect(!AssistantSession.isSignInProblem(problem), "\(problem)")
        }
    }

    @Test func theSignInButtonNamesTheProgram() {
        #expect(AssistantSession.signInTitle(for: .claude) == "Sign In to Claude…")
        #expect(AssistantSession.signInTitle(for: .openAI) == "Sign In to Codex…")
        #expect(AssistantSession.signInTitle(for: .gemini) == "Sign In to Antigravity…")
        #expect(AssistantSession.signInCommand(for: .openAI).program == "codex")
        #expect(AssistantSession.signInCommand(for: .openAI).arguments == ["login"])
        #expect(AssistantSession.signInCommand(for: .gemini).program == "agy")
        #expect(AssistantSession.signInCommand(for: .gemini).arguments == ["acp", "--login"])
        #expect(AssistantSession.signInCommand(for: .claude).arguments == ["auth", "login"])
    }

    @Test func antigravitySignInAndStatusCommandsUseAcpLoginAndUsageJson() {
        let command = AssistantSession.signInCommand(for: .gemini)
        #expect(command.program == "agy")
        #expect(command.arguments == ["acp", "--login"])
        #expect(command.byHand.contains("agy acp --login"))
        #expect(AssistantSession.statusCommand(for: .gemini) == "agy usage --json")
    }

    private func session(_ model: AssistantSession.Model, _ defaults: UserDefaults) -> (AssistantSession, FakeTransport) {
        let transport = FakeTransport()
        let session = AssistantSession(store: DocumentStore(), model: model) { transport }
        session.defaults = defaults
        return (session, transport)
    }

    @Test func aSignedOutAccountOffersSigningInToItsProgram() async throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
        let expected: [(AssistantSession.Model, String, String)] = [
            (AssistantSession.Model(.openAI, "gpt"), "Codex is not signed in on this Mac.", "Sign in with your ChatGPT account, then send your message again."),
            (AssistantSession.Model(.gemini, "gemini-4-argon"), "Antigravity is not signed in on this Mac.", "Sign in with your Google account, then send your message again."),
            (.opus, "Claude is not signed in on this Mac.", "Sign in with your Claude account, then send your message again."),
        ]
        for (model, problem, advice) in expected {
            let (session, transport) = session(model, defaults)
            await session.send("Hi")
            transport.onClose?(problem)
            let last = try #require(session.entries.last)
            #expect(last.kind == .signIn, "\(model)")
            #expect(last.text == "\(problem) \(advice)")
        }
    }

    @Test func aProgramThatIsNotInstalledIsAPlainProblem() async throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        let (session, transport) = session(AssistantSession.Model(.openAI, "gpt"), defaults)
        await session.send("Hi")
        let problem = "Codex was not found on this Mac. Install it, then run `codex login`."
        transport.onClose?(problem)
        #expect(session.entries.last?.kind == .problem)
        #expect(session.entries.last?.text == problem)
    }

    @Test func aKeyOpenAIRefusesSaysSoAsBefore() async throws {
        let defaults = try defaults()
        let (session, transport) = session(AssistantSession.Model(.openAI, "gpt"), defaults)
        await session.send("Hi")
        let problem = "OpenAI refused the API key. Check it in Settings (Command-comma)."
        transport.onClose?(problem)
        #expect(session.entries.last?.kind == .problem)
        #expect(session.entries.last?.text == problem)
    }

    /// A session whose credentials follow `defaults`, as the app's do.
    private func tracked(_ model: AssistantSession.Model, _ defaults: UserDefaults) -> (AssistantSession, () -> FakeTransport?) {
        var made: [FakeTransport] = []
        let session = AssistantSession(store: DocumentStore(), model: model, makeTransport: {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }, credentials: { AssistantProvider.credentials(for: $0, defaults: defaults) })
        session.defaults = defaults
        return (session, { made.last })
    }

    @Test func aProblemIsReadByHowTheLineWasOpenedNotTheSettingNow() async throws {
        let defaults = try defaults()
        // Opened on Codex, then switched to a key: Codex signed out still offers signing in.
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        let (onAccount, accountLine) = tracked(AssistantSession.Model.openAI[0], defaults)
        await onAccount.send("Hi")
        defaults.set(false, forKey: AssistantSettings.openAIUsesAccountKey)
        try #require(accountLine()).onClose?("Codex is not signed in on this Mac.")
        #expect(onAccount.entries.last?.kind == .signIn)

        // Opened on a key, then switched to Codex: a 401 is the key's, a plain problem.
        let (onKey, keyLine) = tracked(AssistantSession.Model.openAI[0], defaults)
        await onKey.send("Hi")
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        try #require(keyLine()).onClose?("unexpected status 401 Unauthorized")
        #expect(onKey.entries.last?.kind == .problem)

        // A line that fails to start is read the same way.
        defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
        var failing: FakeTransport?
        let starting = AssistantSession(store: DocumentStore(), model: AssistantSession.Model(.gemini, "gemini-4-argon"), makeTransport: {
            let transport = FakeTransport()
            transport.startsSlowly = true
            transport.startError = AssistantSetupError(message: "Antigravity is not signed in on this Mac.")
            failing = transport
            return transport
        }, credentials: { AssistantProvider.credentials(for: $0, defaults: defaults) })
        starting.defaults = defaults
        let sending = Task { await starting.send("Hi") }
        #expect(await eventually(within: 60) { failing?.isStarting == true })
        defaults.set(false, forKey: AssistantSettings.geminiUsesAccountKey)
        failing?.finishStarting()
        await sending.value
        #expect(starting.entries.last?.kind == .signIn)
    }

    // MARK: Models only a program listed

    @Test func aModelOnlyTheProgramListedGivesWayOnAKey() throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        defaults.set("gpt-codex-only\ngpt-other", forKey: AssistantSettings.codexModelsKey)
        let codexOnly = AssistantSession.Model(.openAI, "gpt-codex-only")
        AssistantSettings.remember(codexOnly, in: defaults)
        #expect(AssistantSettings.model(defaults) == codexOnly)
        // Back on a key, the public API's first model.
        defaults.set(false, forKey: AssistantSettings.openAIUsesAccountKey)
        let builtIn = try #require(AssistantSession.Model.models(for: .openAI, defaults: defaults).first)
        #expect(AssistantSettings.model(defaults) == builtIn)
        #expect(builtIn != codexOnly)

        // The other way: a built-in id the account's program did not list gives way to its first.
        let geminiBuiltIn = try #require(AssistantSession.Model.models(for: .gemini, defaults: defaults).first)
        AssistantSettings.remember(geminiBuiltIn, in: defaults)
        defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
        // Until the program has listed any, the built-in ids stand.
        #expect(AssistantSettings.model(defaults) == geminiBuiltIn)
        defaults.set("gemini-agy-1\ngemini-agy-2", forKey: AssistantSettings.antigravityModelsKey)
        #expect(AssistantSettings.model(defaults) == AssistantSession.Model(.gemini, "gemini-agy-1"))
        // Claude's are always offered.
        #expect(AssistantSettings.offered(.sonnet, defaults) == .sonnet)
    }

    @Test func anOpenChatLeavesAModelItsMenuNoLongerOffers() async throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        defaults.set("gpt-codex-only", forKey: AssistantSettings.codexModelsKey)
        let codexOnly = AssistantSession.Model(.openAI, "gpt-codex-only")
        let (session, line) = tracked(codexOnly, defaults)
        await session.send("Hi")
        let first = try #require(line())
        first.onMessage?(["type": "done"])
        // Switched to a key: the chat is put on a model the key's menu offers, keeping what was said.
        defaults.set(false, forKey: AssistantSettings.openAIUsesAccountKey)
        let builtIn = try #require(AssistantSession.Model.models(for: .openAI, defaults: defaults).first)
        session.followSettings()
        #expect(session.model == builtIn)
        #expect(session.entries.contains { $0.kind == .user && $0.text == "Hi" })
        // The next message goes out on a new line, with that model.
        await session.send("Again")
        let second = try #require(line())
        #expect(second !== first && first.stopped)
        #expect(second.sent("start").first?["model"] as? String == builtIn.rawValue)

        // A line still open on the sign-in it was made with keeps its model.
        defaults.set("gpt-a\ngpt-b", forKey: AssistantSettings.codexModelsKey)
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        let (kept, keptLine) = tracked(AssistantSession.Model(.openAI, "gpt-a"), defaults)
        await kept.send("Hi")
        try #require(keptLine()).onMessage?(["type": "done"])
        defaults.set("gpt-b", forKey: AssistantSettings.codexModelsKey)
        kept.followSettings()
        #expect(kept.model == AssistantSession.Model(.openAI, "gpt-a"))
    }

    /// Switched to a key and back before the next message: the sign-in matches the open line
    /// again, but the model shown moved, so the next message must go to the model shown.
    @Test func switchingTheSignInAndBackAnswersWithTheModelShown() async throws {
        let cases: [(AssistantSession.Model, String, String)] = [
            (AssistantSession.Model(.openAI, "gpt-codex-only"), AssistantSettings.openAIUsesAccountKey, AssistantSettings.codexModelsKey),
            (AssistantSession.Model(.gemini, "gemini-antigravity-only"), AssistantSettings.geminiUsesAccountKey, AssistantSettings.antigravityModelsKey),
        ]
        for (accountOnly, usesAccount, listed) in cases {
            let defaults = try defaults("\(#function).\(accountOnly.provider)")
            defaults.set(true, forKey: usesAccount)
            defaults.set(accountOnly.rawValue, forKey: listed)
            let (session, line) = tracked(accountOnly, defaults)
            await session.send("Hi")
            let first = try #require(line())
            #expect(first.sent("start").first?["model"] as? String == accountOnly.rawValue)
            first.onMessage?(["type": "done"])
            // To a key: the shown model moves to one the key's menu offers.
            defaults.set(false, forKey: usesAccount)
            session.followSettings()
            let shown = session.model
            #expect(shown != accountOnly)
            // And back, before sending: the line matches the sign-in again, the shown model stays.
            defaults.set(true, forKey: usesAccount)
            session.followSettings()
            #expect(session.model == shown)
            #expect(session.entries.contains { $0.kind == .user && $0.text == "Hi" })
            // The next message goes out on a new line, started on the model shown.
            await session.send("Again")
            let second = try #require(line())
            #expect(second !== first && first.stopped)
            #expect(second.sent("start").first?["model"] as? String == session.model.rawValue)
        }
    }

    // MARK: Signing in

    @Test func theSignInScriptMakesItsFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AccountSignInTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Tango/Assistant")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        let script = try AssistantSession.writeSignInScript("#!/bin/sh\necho hi\n", named: "Sign In to Codex.command", in: folder)
        #expect(script == folder.appendingPathComponent("Sign In to Codex.command"))
        #expect(try String(contentsOf: script, encoding: .utf8) == "#!/bin/sh\necho hi\n")
        #expect(FileManager.default.isExecutableFile(atPath: script.path))
        // A second time, into the folder now there, replaces it.
        _ = try AssistantSession.writeSignInScript("#!/bin/sh\n", named: "Sign In to Codex.command", in: folder)
        #expect(try String(contentsOf: script, encoding: .utf8) == "#!/bin/sh\n")
    }

    @Test func aKeyClaudeRefusesIsReportedOnTheKey() async throws {
        let defaults = try defaults()
        defaults.set(true, forKey: AssistantSettings.claudeUsesKeyKey)
        let (session, transport) = session(.opus, defaults)
        await session.send("Hi")
        transport.onClose?("API Error: 401 Unauthorized")
        #expect(session.entries.last?.kind == .problem)
        #expect(session.entries.last?.text == "Claude refused the API key. Check it in Settings (Command-comma).")
    }
}
