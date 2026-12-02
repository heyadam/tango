import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// OpenRouter as a provider, and the model picker it shares with local servers: reading a
/// `models` answer, finding in it, and what choosing a model changes.
@Suite struct ModelCatalogTests {
    typealias Model = AssistantSession.Model

    /// The shape OpenRouter answered with in December 2026, cut down.
    static let openRouter = #"""
    {"data": [
      {"id": "z-ai/glm-5.4", "name": "Z.ai: GLM 5.4", "created": 1796186836, "description": "Flagship.",
       "context_length": 1048576,
       "architecture": {"input_modalities": ["text", "image", "video"], "output_modalities": ["text"]},
       "pricing": {"prompt": "0.0000014", "completion": "0.0000044"},
       "supported_parameters": ["max_tokens", "reasoning", "reasoning_effort", "tool_choice", "tools"],
       "reasoning": {"supported_efforts": ["max", "high", "low"]}},
      {"id": "z-ai/glm-5.4:batch", "name": "Z.ai: GLM 5.4 (batch)", "created": 1796186836},
      {"id": "scaledown/toolcall:free", "name": "ScaleDown: Toolcall (free)", "created": 1796000000,
       "context_length": 32768,
       "architecture": {"input_modalities": ["text"]},
       "pricing": {"prompt": "0", "completion": "0"},
       "supported_parameters": ["tools"]},
      {"id": "openrouter/auto", "name": "Auto Router", "created": 1700000000,
       "pricing": {"prompt": "-1", "completion": "-1"},
       "supported_parameters": ["temperature"]}
    ]}
    """#

    static var catalog: [CatalogModel] {
        OpenRouterCatalog.chattable(ModelCatalog.parse(Data(openRouter.utf8)) ?? [])
    }

    // MARK: Reading

    @Test func openRoutersCatalogIsReadWithWhatItSaysOfEachModel() throws {
        let models = Self.catalog
        // The batch variant cannot answer a chat, so it is not offered.
        #expect(models.map(\.id) == ["z-ai/glm-5.4", "scaledown/toolcall:free", "openrouter/auto"])
        let glm = try #require(models.first)
        #expect(glm.name == "GLM 5.4" && glm.maker == "Z.ai" && glm.summary == "Flagship.")
        #expect(glm.contextLength == 1_048_576 && glm.tools == true && glm.vision == true && glm.reasoning == true)
        #expect(glm.efforts == ["max", "high", "low"])
        #expect(abs((glm.inputPrice ?? 0) - 1.4) < 1e-9 && abs((glm.outputPrice ?? 0) - 4.4) < 1e-9)
        #expect(ModelCatalog.context(glm.contextLength) == "1M")
        let us = Locale(identifier: "en_US")
        #expect(ModelCatalog.price(glm, locale: us) == "$1.40 / $4.40")

        let free = models[1]
        #expect(free.isFree && ModelCatalog.price(free) == "Free" && free.vision == false && free.reasoning == false)
        // A router prices at -1, "it depends": no price is shown rather than a wrong one.
        #expect(models[2].inputPrice == nil && ModelCatalog.price(models[2]) == nil && models[2].tools == false)
    }

    @Test func aLocalServersListGivesIdsAndWhateverElseItSays() throws {
        // oMLX and LM Studio answer in OpenAI's shape, often with only ids.
        let openAI = #"{"object": "list", "data": [{"id": "mlx-community/Qwen3-Coder-30B", "object": "model", "owned_by": "omlx"}, {"id": "gemma-4", "max_model_len": 131072}]}"#
        let models = try #require(ModelCatalog.parse(Data(openAI.utf8)))
        #expect(models.map(\.name) == ["Qwen3-Coder-30B", "gemma-4"])
        // The maker is the id's, not a server that calls every model its own.
        #expect(models[0].maker == "mlx-community" && models[1].maker == nil)
        #expect(models[1].contextLength == 131_072 && ModelCatalog.context(131_072) == "131K")
        // Nothing said is not "no".
        #expect(models[0].tools == nil && models[0].vision == nil && models[0].inputPrice == nil)
        // Ollama's own shape, and nonsense.
        #expect(ModelCatalog.parse(Data(#"{"models": [{"name": "llama3:8b"}]}"#.utf8))?.map(\.id) == ["llama3:8b"])
        #expect(ModelCatalog.parse(Data(#"{"data": [{"id": "x", "context_length": 1e300, "created": "nan"}]}"#.utf8))?.first?.created == nil)
        // An empty list is a server with none; an answer that is no list at all is not one.
        #expect(ModelCatalog.parse(Data(#"{"data": []}"#.utf8))?.isEmpty == true)
        #expect(ModelCatalog.parse(Data("not json".utf8)) == nil)
        #expect(ModelCatalog.parse(Data("<html>Sign in</html>".utf8)) == nil)
        #expect(ModelCatalog.parse(Data(#"{"error": "nope"}"#.utf8)) == nil)
        // `:batch` means a batch-only variant on OpenRouter alone: a local server's is kept.
        #expect(ModelCatalog.parse(Data(#"{"data": [{"id": "mine:batch"}]}"#.utf8))?.map(\.id) == ["mine:batch"])
    }

    // MARK: Finding

    @Test func findingMatchesEveryWordAndOnlyANoHidesAModel() {
        let models = Self.catalog + [CatalogModel(id: "local-model")]
        func ids(_ filter: ModelCatalog.Filter, _ order: ModelCatalog.Order = .newest, chosen: Set<String> = []) -> [String] {
            ModelCatalog.find(in: models, filter: filter, order: order, chosen: chosen).map(\.id)
        }
        #expect(ids(.init(text: "z.ai glm")) == ["z-ai/glm-5.4"])
        #expect(ids(.init(text: "GLM  toolcall")).isEmpty)
        // The router says it has no tools; the local model says nothing, so it stays.
        #expect(ids(.init(toolsOnly: true)) == ["z-ai/glm-5.4", "scaledown/toolcall:free", "local-model"])
        #expect(ids(.init(visionOnly: true)) == ["z-ai/glm-5.4", "openrouter/auto", "local-model"])
        #expect(ids(.init(freeOnly: true)) == ["scaledown/toolcall:free"])
        #expect(ids(.init(maker: "Z.ai")) == ["z-ai/glm-5.4"])
        #expect(ids(.init(chosenOnly: true), chosen: ["local-model"]) == ["local-model"])
        // Newest first, with the server's order where no date is said; cheapest first.
        #expect(ids(.init()) == ["z-ai/glm-5.4", "scaledown/toolcall:free", "openrouter/auto", "local-model"])
        #expect(ids(.init(), .price).prefix(2) == ["scaledown/toolcall:free", "z-ai/glm-5.4"])
        #expect(ids(.init(), .context).first == "z-ai/glm-5.4")
        #expect(ModelCatalog.makers(in: models).count == 3)
    }

    // MARK: OpenRouter as a provider

    @Test func openRouterModelsAreNamedStoredAndOffered() throws {
        let suite = "ModelCatalogTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = try #require(Model(named: "openrouter:scaledown/toolcall:free"))
        #expect(model == Model(.openRouter, "scaledown/toolcall:free"))
        #expect(Model(stored: model.id) == model)
        #expect(Model.models(for: .openRouter, defaults: defaults).isEmpty)

        let chosen = Self.catalog.prefix(2)
        defaults.set(AssistantSettings.text(of: Array(chosen)), forKey: AssistantSettings.openRouterModelsKey)
        #expect(Model.models(for: .openRouter, defaults: defaults).map(\.rawValue) == ["z-ai/glm-5.4", "scaledown/toolcall:free"])
        #expect(AssistantSettings.openRouterModel("z-ai/glm-5.4", defaults)?.name == "GLM 5.4")
        #expect(AssistantSettings.catalog(in: "garbage").isEmpty)
    }

    @Test func anOpenRouterModelIsSpokenToAsItSaidItCould() async throws {
        let suite = "ModelCatalogTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = AIKeys(vault: MemoryVault(), defaults: defaults)
        defaults.set(AssistantSettings.text(of: Self.catalog), forKey: AssistantSettings.openRouterModelsKey)

        // Without a key it says where to add one.
        let glm = Model(.openRouter, "z-ai/glm-5.4")
        let keyless = try #require(AssistantProvider.transport(for: glm, keys: keys, defaults: defaults) as? ChatTransport)
        await #expect(throws: AssistantSetupError.self) { try await keyless.start { _ in } }

        try keys.set("or-key", account: AIKeys.openRouter)
        let line = try #require(AssistantProvider.transport(for: glm, keys: keys, defaults: defaults) as? ChatTransport)
        try await line.start { _ in }
        #expect(line.config.key == "or-key" && line.config.dialect == .completions)
        #expect(line.config.base.absoluteString == "https://openrouter.ai/api/v1")
        #expect(line.config.sendsPictures && line.config.sendsEffort && line.config.sendsTools && !line.config.sendsFast)

        // One that said it cannot see or think is not sent pictures or a thinking level.
        let plain = try #require(AssistantProvider.transport(for: Model(.openRouter, "scaledown/toolcall:free"), keys: keys, defaults: defaults) as? ChatTransport)
        #expect(!plain.config.sendsPictures && !plain.config.sendsEffort && plain.config.sendsTools)
        // One that cannot call tools is not sent them: OpenRouter refuses the request if it is.
        let router = try #require(AssistantProvider.transport(for: Model(.openRouter, "openrouter/auto"), keys: keys, defaults: defaults) as? ChatTransport)
        #expect(!router.config.sendsTools)
        let talk = try #require(try JSONSerialization.jsonObject(with: ChatRequest.build(router.config, effort: nil, system: "s", messages: []).httpBody ?? Data()) as? [String: Any])
        #expect(talk["tools"] == nil)
        // One never described (typed on the command line) is assumed able.
        let unknown = try #require(AssistantProvider.transport(for: Model(.openRouter, "x/y"), keys: keys, defaults: defaults) as? ChatTransport)
        #expect(unknown.config.sendsPictures && unknown.config.sendsEffort)

        let request = ChatRequest.build(line.config, effort: "max", system: "s", messages: [])
        #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer or-key")
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
        #expect(body["tools"] != nil)
        // GLM takes max, so Max is sent as asked rather than capped at high.
        #expect(body["reasoning_effort"] as? String == "max")
    }

    @Test func aThinkingLevelIsTheNearestTheModelTakes() {
        // Unsaid, the levels stop at high, as OpenAI's and Gemini's compatible APIs want.
        #expect(ChatRequest.reasoning("max") == "high" && ChatRequest.reasoning("medium") == "medium")
        let glm = ["max", "high", "low"]
        #expect(ChatRequest.reasoning("max", supported: glm) == "max")
        #expect(ChatRequest.reasoning("xhigh", supported: glm) == "high")
        #expect(ChatRequest.reasoning("medium", supported: glm) == "low")
        #expect(ChatRequest.reasoning("low", supported: ["high"]) == "high")
        #expect(ChatRequest.reasoning(nil, supported: glm) == nil)
    }

    @Test func openRoutersThinkingIsSentBackWithTheCallsItLedTo() {
        var stream = ChatStream(request: 0)
        func line(_ delta: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": delta]]])
            return "data: " + String(data: data, encoding: .utf8)!
        }
        _ = stream.read(line(["reasoning": "Let me ", "reasoning_details": [["type": "reasoning.text", "text": "Let me ", "index": 0, "format": "anthropic-claude-v1", "signature": NSNull()]]]))
        _ = stream.read(line(["reasoning": "look.", "reasoning_details": [["type": "reasoning.text", "text": "look.", "index": 0, "signature": "sig"]]]))
        _ = stream.read(line(["reasoning_details": [["type": "reasoning.encrypted", "data": "abc", "index": 1]]]))
        _ = stream.read(line(["tool_calls": [["index": 0, "id": "call_1", "function": ["name": "get_document", "arguments": "{}"]]]]))
        let details = stream.message["reasoning_details"] as? [[String: Any]] ?? []
        #expect(details.count == 2)
        #expect(details.first?["text"] as? String == "Let me look.")
        #expect(details.first?["signature"] as? String == "sig" && details.first?["format"] as? String == "anthropic-claude-v1")
        #expect(details.last?["data"] as? String == "abc")
        #expect((stream.message["tool_calls"] as? [[String: Any]])?.count == 1)

        // A server that sends none adds nothing to the message.
        #expect(ChatStream(request: 1).message["reasoning_details"] == nil)
    }

    @Test func aRemovedModelIsNotWhereTheNextChatStarts() throws {
        let suite = "ModelCatalogTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let all = Self.catalog
        defaults.set(AssistantSettings.text(of: all), forKey: AssistantSettings.openRouterModelsKey)
        let free = Model(.openRouter, "scaledown/toolcall:free")
        AssistantSettings.remember(free, in: defaults)
        #expect(AssistantSettings.model(defaults) == free)
        // Taken out of the menu, it gives way to the first OpenRouter model left, then to Opus.
        defaults.set(AssistantSettings.text(of: all.filter { $0.id != free.rawValue }), forKey: AssistantSettings.openRouterModelsKey)
        #expect(AssistantSettings.model(defaults) == Model(.openRouter, "z-ai/glm-5.4"))
        defaults.set("[]", forKey: AssistantSettings.openRouterModelsKey)
        #expect(AssistantSettings.model(defaults) == .opus)
        // Likewise a local model hidden from the menu.
        defaults.set("a\nb", forKey: AssistantSettings.localModelsKey)
        AssistantSettings.remember(Model(.local, "a"), in: defaults)
        defaults.set("a", forKey: AssistantSettings.localHiddenModelsKey)
        #expect(AssistantSettings.model(defaults) == Model(.local, "b"))

        // The Thinking menu is offered only to a model that thinks.
        #expect(AssistantSettings.thinks(Model(.openRouter, "z-ai/glm-5.4"), openRouterModels: all))
        #expect(!AssistantSettings.thinks(free, openRouterModels: all))
        #expect(!AssistantSettings.thinks(Model(.local, "a"), openRouterModels: all))
        #expect(AssistantSettings.thinks(.opus, openRouterModels: []))
    }

    // MARK: The local server's menu

    @Test func localModelsTakenOutOfTheMenuStayOutAndNewOnesComeIn() throws {
        #expect(AssistantSettings.shownLocalModels(listed: "a\nb\nc", hidden: "b\ngone") == ["a", "c"])
        #expect(AssistantSettings.shownLocalModels(listed: "a\nb\nc\nd", hidden: "b") == ["a", "c", "d"])

        let status = WelcomeAIStatus.resolve(
            hasKey: { $0 == AIKeys.openRouter }, claudeUsesKey: true, claudeAccountReady: false,
            localModels: [], openRouterModels: ["z-ai/glm-5.4"], rememberedModel: .opus
        )
        #expect(status.readyProviders == [.openRouter])
        #expect(status.preferredModel == Model(.openRouter, "z-ai/glm-5.4"))
        // A key with nothing chosen offers nothing yet.
        let none = WelcomeAIStatus.resolve(
            hasKey: { $0 == AIKeys.openRouter }, claudeUsesKey: true, claudeAccountReady: false,
            localModels: [], rememberedModel: .opus
        )
        #expect(!none.isAvailable)
    }
}
