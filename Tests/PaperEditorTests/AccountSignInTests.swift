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

    @Test func theWarningNamesOnlyTheProgramsInUse() {
        let tail = " signed in on this Mac. It is for development on your own Mac only: a build you distribute must use API keys."
        #expect(AISettingsPane.accountWarning(for: []) == nil)
        // Providers with no program never appear.
        #expect(AISettingsPane.accountWarning(for: [.openRouter, .local]) == nil)
        // Nor does Antigravity: Google's terms allow its CLI in another app over ACP.
        #expect(AISettingsPane.accountWarning(for: [.gemini]) == nil)
        let cases: [([AssistantProvider], String)] = [
            ([.claude], "the Claude Code program"),
            ([.openAI], "the Codex program"),
            ([.claude, .openAI], "the Claude Code and Codex programs"),
            ([.claude, .gemini], "the Claude Code program"),
            ([.openAI, .gemini], "the Codex program"),
            ([.claude, .openAI, .gemini], "the Claude Code and Codex programs"),
        ]
        for (providers, named) in cases {
            #expect(AISettingsPane.accountWarning(for: providers) == "Account sign-in uses \(named)\(tail)", "\(providers)")
        }
    }

    @Test func theWarningFollowsTheSettings() throws {
        let defaults = try defaults()
        // Claude is on its login unless a key is chosen.
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults))?.contains("Claude Code program") == true)
        defaults.set(true, forKey: AssistantSettings.claudeUsesKeyKey)
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults)) == nil)
        defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
        #expect(AssistantSettings.accountProviders(defaults) == [.gemini])
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults)) == nil)
        defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
        #expect(AISettingsPane.accountWarning(for: AssistantSettings.accountProviders(defaults))?.contains("the Codex program") == true)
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
        #expect(AssistantSession.signInCommand(for: .claude).arguments == ["auth", "login"])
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
