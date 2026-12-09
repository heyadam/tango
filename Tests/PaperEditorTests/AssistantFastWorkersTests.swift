import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite(.serialized)
@MainActor
struct AssistantFastWorkersTests {
    private func withDefaults(_ name: String = #function, _ body: (UserDefaults) throws -> Void) throws {
        let suite = "AssistantFastWorkersTests.\(name).\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    private func childSession(
        model: AssistantSession.Model,
        effort: AssistantSession.Effort = .standard,
        fastWorkers: Bool = true,
        defaults: UserDefaults
    ) -> AssistantSession {
        let store = DocumentStore()
        let lead = AssistantSession(store: store, model: model) { FakeTransport() }
        lead.defaults = defaults
        lead.effort = effort
        lead.fastWorkers = fastWorkers
        return lead.child(store: store.privateCopy())
    }

    @Test func effortCapsStandardAndHighLevelsToMediumWhileKeepingLighterLevels() throws {
        try withDefaults { defaults in
            for effort in [AssistantSession.Effort.standard, .high, .xhigh, .max] {
                let child = childSession(model: .opus, effort: effort, fastWorkers: true, defaults: defaults)
                #expect(child.effort == .medium, "Expected \(effort) to cap at .medium")
            }
            for effort in [AssistantSession.Effort.low, .medium] {
                let child = childSession(model: .opus, effort: effort, fastWorkers: true, defaults: defaults)
                #expect(child.effort == effort, "Expected \(effort) to remain unchanged")
            }
            let disabled = childSession(model: .opus, effort: .standard, fastWorkers: false, defaults: defaults)
            #expect(disabled.effort == .standard)

            // Non-reasoning gpt-4* and local/unannotated OpenRouter models never synthesize reasoning.effort.
            let gpt4Worker = childSession(model: AssistantSession.Model(.openAI, "gpt-4.1-mini"), effort: .standard, fastWorkers: true, defaults: defaults)
            #expect(gpt4Worker.effort == .standard)
            let gpt4Config = try #require(AssistantProvider.chatTransport(for: gpt4Worker.model, key: "sk-test") as? ChatTransport).config
            let gpt4Req = ChatRequest.build(gpt4Config, effort: gpt4Worker.effort.rawValue, system: "s", messages: [])
            let gpt4Body = try #require(try JSONSerialization.jsonObject(with: gpt4Req.httpBody ?? Data()) as? [String: Any])
            #expect(gpt4Body["reasoning"] == nil)

            let localWorker = childSession(model: AssistantSession.Model(.local, "qwen3-coder"), effort: .standard, fastWorkers: true, defaults: defaults)
            #expect(localWorker.effort == .standard)

            let unannotatedOR = CatalogModel(id: "custom/model", name: "Custom", reasoning: nil)
            let reasoningOR = CatalogModel(id: "custom/thinker", name: "Thinker", reasoning: true)
            defaults.set(AssistantSettings.text(of: [unannotatedOR, reasoningOR]), forKey: AssistantSettings.openRouterModelsKey)
            let orWorker = childSession(model: AssistantSession.Model(.openRouter, "custom/model"), effort: .standard, fastWorkers: true, defaults: defaults)
            #expect(orWorker.effort == .standard)
            let orThinker = childSession(model: AssistantSession.Model(.openRouter, "custom/thinker"), effort: .standard, fastWorkers: true, defaults: defaults)
            #expect(orThinker.effort == .medium)
        }
    }

    @Test func claudeDownshiftsOpusAndFableWithoutUpshiftingLighterModels() throws {
        try withDefaults { defaults in
            #expect(childSession(model: .opus, defaults: defaults).model == .sonnet)
            #expect(childSession(model: .fable, defaults: defaults).model == .sonnet)
            #expect(childSession(model: .sonnet, defaults: defaults).model == .sonnet)
            #expect(childSession(model: .haiku, defaults: defaults).model == .haiku)
            #expect(childSession(model: .standard, defaults: defaults).model == .standard)
        }
    }

    @Test func openAIDownshiftsAPIAndCodexModelsWithoutUpshiftingMiniOrLuna() throws {
        try withDefaults { defaults in
            // API key fallback stays within Model.openAI (`gpt-6-luna`), without upshifting lighter models.
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-6.2-astra"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-6-luna"))
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-6.2-sol"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-6-luna"))
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-6-luna"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-6-luna"))
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-5.4-mini"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-5.4-mini"))

            // Codex account listed models: `gpt-5.4` -> `gpt-5.4-mini`, `gpt-6.2-astra` -> `gpt-6-luna`.
            defaults.set(true, forKey: AssistantSettings.openAIUsesAccountKey)
            defaults.set("gpt-5.4\ngpt-5.4-mini", forKey: AssistantSettings.codexModelsKey)
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-5.4"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-5.4-mini"))
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-5.4-mini"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-5.4-mini"))

            defaults.set("gpt-6.2-astra\ngpt-6-luna", forKey: AssistantSettings.codexModelsKey)
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-6.2-astra"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-6-luna"))
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-6-luna"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-6-luna"))

            // Never selects an unlisted model if the account lists no lighter option.
            defaults.set("gpt-6.2-astra", forKey: AssistantSettings.codexModelsKey)
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-6.2-astra"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-6.2-astra"))

            // Account mode with an empty account model list keeps the lead model unchanged instead of falling back to API models.
            defaults.set("", forKey: AssistantSettings.codexModelsKey)
            #expect(childSession(model: AssistantSession.Model(.openAI, "gpt-5.4"), defaults: defaults).model == AssistantSession.Model(.openAI, "gpt-5.4"))
        }
    }

    @Test func geminiAndAntigravityDownshiftWithoutUpshiftingFlashOrLighterModels() throws {
        try withDefaults { defaults in
            // Gemini API key: `gemini-4-argon` -> `gemini-3.8-flash`.
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-4-argon"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-3.8-flash"))
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-3.8-flash"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-3.8-flash"))
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-3.1-flash-lite"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-3.1-flash-lite"))

            // Antigravity account: `gemini-4-neon` -> `gemini-4-hydrogen`, `claude-opus-5-5` -> `claude-sonnet-5-5`.
            defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
            defaults.set(
                "gemini-4-neon\ngemini-4-hydrogen\ngemini-4-carbon\nclaude-opus-5-5\nclaude-sonnet-5-5",
                forKey: AssistantSettings.antigravityModelsKey
            )
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-4-neon"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-4-hydrogen"))
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-4-carbon"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-4-hydrogen"))
            #expect(childSession(model: AssistantSession.Model(.gemini, "claude-opus-5-5"), defaults: defaults).model == AssistantSession.Model(.gemini, "claude-sonnet-5-5"))
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-4-hydrogen"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-4-hydrogen"))
            #expect(childSession(model: AssistantSession.Model(.gemini, "claude-sonnet-5-5"), defaults: defaults).model == AssistantSession.Model(.gemini, "claude-sonnet-5-5"))

            // Suffixed Antigravity model IDs match preferred order rather than jumping to another maker.
            defaults.set("gemini-4-neon-high\ngemini-4-hydrogen-high\nclaude-sonnet-5-5", forKey: AssistantSettings.antigravityModelsKey)
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-4-neon-high"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-4-hydrogen-high"))

            // Account mode with an empty Antigravity model list preserves the lead model unchanged.
            defaults.set("", forKey: AssistantSettings.antigravityModelsKey)
            #expect(childSession(model: AssistantSession.Model(.gemini, "gemini-4-neon"), defaults: defaults).model == AssistantSession.Model(.gemini, "gemini-4-neon"))
        }
    }

    @Test func openRouterAndLocalModelsStayUnchanged() throws {
        try withDefaults { defaults in
            let openRouter = AssistantSession.Model(.openRouter, "anthropic/claude-opus-4")
            let local = AssistantSession.Model(.local, "qwen3-coder")
            #expect(childSession(model: openRouter, defaults: defaults).model == openRouter)
            #expect(childSession(model: local, defaults: defaults).model == local)
        }
    }

    @Test func fastNoticeNamesAntigravityModelInsteadOfHardcodingGemini() throws {
        try withDefaults { defaults in
            let apiSession = AssistantSession(store: DocumentStore(), model: AssistantSession.Model(.gemini, "gemini-4-argon")) { FakeTransport() }
            apiSession.defaults = defaults
            apiSession.fast = true
            #expect(apiSession.fastNotice?.hasPrefix("Gemini has no fast mode") == true)

            defaults.set(true, forKey: AssistantSettings.geminiUsesAccountKey)
            let agySession = AssistantSession(store: DocumentStore(), model: AssistantSession.Model(.gemini, "claude-opus-5-5")) { FakeTransport() }
            agySession.defaults = defaults
            agySession.fast = true
            #expect(agySession.fastNotice?.hasPrefix("claude-opus-5-5 has no fast mode") == true)
        }
    }

    @Test func openAIFlagshipTransportPreservesXHighEffort() throws {
        try withDefaults { defaults in
            let keys = AIKeys(vault: MemoryVault(), defaults: defaults)
            try keys.set("sk-test", account: AssistantProvider.openAI.keyAccount)
            for id in ["gpt-6.2-astra", "gpt-5.4"] {
                let model = AssistantSession.Model(.openAI, id)
                let transport = try #require(AssistantProvider.transport(for: model, keys: keys, defaults: defaults) as? ChatTransport)
                #expect(transport.config.efforts == ["low", "medium", "high", "xhigh"])
                let request = ChatRequest.build(transport.config, effort: "xhigh", system: "s", messages: [])
                let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
                #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "xhigh")

                let maxRequest = ChatRequest.build(transport.config, effort: "max", system: "s", messages: [])
                let maxBody = try #require(try JSONSerialization.jsonObject(with: maxRequest.httpBody ?? Data()) as? [String: Any])
                #expect((maxBody["reasoning"] as? [String: Any])?["effort"] as? String == "xhigh")

                let cliTransport = try #require(AssistantProvider.chatTransport(for: model, key: "sk-test") as? ChatTransport)
                #expect(cliTransport.config.efforts == ["low", "medium", "high", "xhigh"])
            }
            let o4Transport = try #require(AssistantProvider.chatTransport(for: AssistantSession.Model(.openAI, "o4-mini"), key: "sk-test") as? ChatTransport)
            #expect(o4Transport.config.efforts == nil)
            // `ChatRequest.reasoning("xhigh")` without supported efforts stays `"high"`.
            #expect(ChatRequest.reasoning("xhigh") == "high")
        }
    }
}
