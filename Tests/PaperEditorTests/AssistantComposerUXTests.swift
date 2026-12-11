import Foundation
import Testing
@testable import PaperEditor

@Suite struct AssistantComposerUXTests {
    /// Minimal fake transport that captures outgoing messages and lets tests push incoming events.
    final class ScriptedTransport: AssistantTransport {
        var onMessage: (([String: Any]) -> Void)?
        var onClose: ((String?) -> Void)?
        var sent: [[String: Any]] = []

        func start(progress: @escaping (String) -> Void) async throws {}
        func stop() {}
        func send(_ message: [String: Any]) { sent.append(message) }
    }

    // MARK: - Context Window Limits, Formatting & Severity

    @Test func contextLimitPriorityAndFormatting() {
        let orModel = CatalogModel(id: "z-ai/glm-5.4", name: "GLM 5.4", maker: "Z.ai", contextLength: 131_072)

        // Reported transport limit always wins.
        #expect(AssistantContextWindow.limit(for: .opus, reported: 1_000_000) == 1_000_000)
        // Claude defaults to 200K unless a 1M variant is indicated.
        #expect(AssistantContextWindow.limit(for: .opus) == 200_000)
        #expect(AssistantContextWindow.limit(for: .standard, answeringModel: "claude-opus-5-5[1m]") == 1_000_000)
        // OpenAI and Gemini built-in limits.
        #expect(AssistantContextWindow.limit(for: .init(.openAI, "gpt-6.3-astra")) == 400_000)
        #expect(AssistantContextWindow.limit(for: .init(.gemini, "gemini-4-argon")) == 1_000_000)
        // OpenRouter reads catalog metadata; unknown local models return nil rather than guessing.
        #expect(AssistantContextWindow.limit(for: .init(.openRouter, "z-ai/glm-5.4"), openRouterModels: [orModel]) == 131_072)
        #expect(AssistantContextWindow.limit(for: .init(.local, "qwen3-32b")) == nil)

        #expect(AssistantContextWindow.format(850) == "850")
        #expect(AssistantContextWindow.format(12_400) == "12.4K")
        #expect(AssistantContextWindow.format(148_200) == "148K")
        #expect(AssistantContextWindow.format(1_000_000) == "1M")
    }

    @Test func contextUsageSeverityAndWarningThresholds() {
        let normal = AssistantSession.ContextUsage(used: 100_000, limit: 200_000)
        #expect(normal.percent == 50)
        #expect(normal.severity == .normal)
        #expect(!normal.shouldWarn)

        let caution = AssistantSession.ContextUsage(used: 150_000, limit: 200_000)
        #expect(caution.percent == 75)
        #expect(caution.severity == .caution)
        #expect(!caution.shouldWarn)

        let warning = AssistantSession.ContextUsage(used: 172_000, limit: 200_000)
        #expect(warning.percent == 86)
        #expect(warning.severity == .caution)
        #expect(warning.shouldWarn)

        let critical = AssistantSession.ContextUsage(used: 184_000, limit: 200_000)
        #expect(critical.percent == 92)
        #expect(critical.severity == .critical)
        #expect(critical.shouldWarn)

        let unknownLimit = AssistantSession.ContextUsage(used: 25_000, limit: nil)
        #expect(unknownLimit.fraction == nil)
        #expect(unknownLimit.percent == nil)
        #expect(unknownLimit.severity == .normal)
        #expect(!unknownLimit.shouldWarn)
    }

    // MARK: - AssistantSession Usage Handling & Fallback Estimation

    @Test func sessionTracksExactUsageAndResetsOnNewChat() async throws {
        let store = DocumentStore()
        let transport = ScriptedTransport()
        let session = AssistantSession(store: store, model: .opus) { transport }

        await session.send("Build a button")
        transport.onMessage?(["type": "usage", "used": 84_500, "input": 82_000, "cached": 60_000, "output": 2_500, "limit": 200_000])
        transport.onMessage?(["type": "text", "delta": "Done."])
        transport.onMessage?(["type": "done"])

        let usage = try #require(session.contextUsage)
        #expect(usage.used == 84_500)
        #expect(usage.limit == 200_000)
        #expect(usage.inputTokens == 82_000)
        #expect(usage.cachedTokens == 60_000)
        #expect(usage.outputTokens == 2_500)
        #expect(usage.isEstimated == false)
        #expect(usage.percent == 42)

        session.dismissedContextWarning = true
        session.newChat()
        #expect(session.contextUsage == nil)
        #expect(!session.dismissedContextWarning)
    }

    @Test func sessionEstimatesUsageWhenTransportOmitsIt() async {
        let store = DocumentStore()
        let transport = ScriptedTransport()
        let session = AssistantSession(store: store, model: .opus) { transport }

        await session.send("Make a card")
        transport.onMessage?(["type": "text", "delta": "Added a card to your screen."])
        transport.onMessage?(["type": "done"])

        #expect(session.contextUsage != nil)
        #expect(session.contextUsage?.isEstimated == true)
        #expect((session.contextUsage?.used ?? 0) > 0)
        #expect(session.contextUsage?.limit == 200_000)
    }

    // MARK: - ChatStream Usage Parsing (Anthropic, Responses, Completions)

    @Test func chatStreamParsesAnthropicUsageEvents() throws {
        var stream = ChatStream(request: 1, dialect: .anthropic)
        let startEvents = stream.read(#"data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1200,"cache_creation_input_tokens":800,"cache_read_input_tokens":18000,"output_tokens":4}}}"#)
        let startUsage = try #require(startEvents.first { $0["type"] as? String == "usage" })
        #expect(startUsage["input"] as? Int == 20_000)
        #expect(startUsage["cached"] as? Int == 18_000)
        #expect(startUsage["output"] as? Int == 4)
        #expect(startUsage["used"] as? Int == 20_004)

        let deltaEvents = stream.read(#"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":640}}"#)
        let deltaUsage = try #require(deltaEvents.first { $0["type"] as? String == "usage" })
        #expect(deltaUsage["input"] as? Int == 20_000)
        #expect(deltaUsage["output"] as? Int == 640)
        #expect(deltaUsage["used"] as? Int == 20_640)
    }

    @Test func chatStreamParsesResponsesAndCompletionsUsage() throws {
        var responses = ChatStream(request: 1, dialect: .responses)
        let respEvents = responses.read(#"data: {"type":"response.completed","response":{"usage":{"input_tokens":34000,"output_tokens":1200,"total_tokens":35200,"input_tokens_details":{"cached_tokens":12000}}}}"#)
        let respUsage = try #require(respEvents.first { $0["type"] as? String == "usage" })
        #expect(respUsage["used"] as? Int == 35_200)
        #expect(respUsage["input"] as? Int == 34_000)
        #expect(respUsage["output"] as? Int == 1_200)
        #expect(respUsage["cached"] as? Int == 12_000)

        // Chat Completions sends a final chunk with empty `choices` and `usage`.
        var completions = ChatStream(request: 1, dialect: .completions)
        let compEvents = completions.read(#"data: {"choices":[],"usage":{"prompt_tokens":15000,"completion_tokens":500,"total_tokens":15500,"prompt_tokens_details":{"cached_tokens":4000}}}"#)
        let compUsage = try #require(compEvents.first { $0["type"] as? String == "usage" })
        #expect(compUsage["used"] as? Int == 15_500)
        #expect(compUsage["input"] as? Int == 15_000)
        #expect(compUsage["output"] as? Int == 500)
        #expect(compUsage["cached"] as? Int == 4_000)
    }

    // MARK: - Model Index Search, Provider Filtering & Recents

    @Test func modelIndexGroupsSearchesFiltersAndResolvesRecents() {
        let orModels = [
            CatalogModel(id: "z-ai/glm-5.4", name: "GLM 5.4", maker: "Z.ai", contextLength: 131_072, vision: false),
            CatalogModel(id: "anthropic/claude-sonnet-5", name: "Claude Sonnet 5", maker: "Anthropic", contextLength: 200_000, vision: true),
        ]
        let groups = AssistantModelIndex.groups(
            localModels: "qwen3-32b\nllama-4-scout",
            hiddenLocalModels: "llama-4-scout",
            openRouterModels: orModels,
            usesAccount: { $0 == .claude },
            hasKey: { $0 == AssistantProvider.openRouter.keyAccount || $0 == AssistantProvider.openAI.keyAccount }
        )

        let claude = groups.first { $0.provider == .claude }
        let openAI = groups.first { $0.provider == .openAI }
        let gemini = groups.first { $0.provider == .gemini }
        let openRouter = groups.first { $0.provider == .openRouter }
        let local = groups.first { $0.provider == .local }

        #expect(claude?.isReady == true)
        #expect(openAI?.isReady == true)
        #expect(gemini?.isReady == false)
        #expect(gemini?.setupAction == "Add a Key in Settings…")
        #expect(openRouter?.entries.count == 2)
        #expect(openRouter?.entries.first?.contextBadge == "131K")
        #expect(openRouter?.entries.first?.supportsVision == false)
        #expect(local?.entries.map(\.model.rawValue) == ["qwen3-32b"])

        // Multi-word search across maker, title, and provider name.
        let searchZai = AssistantModelIndex.filtered(groups: groups, selectedProvider: nil, query: "z.ai glm")
        #expect(searchZai.flatMap(\.entries).map(\.model.rawValue) == ["z-ai/glm-5.4"])

        // Provider filter scopes cleanly.
        let localOnly = AssistantModelIndex.filtered(groups: groups, selectedProvider: .local, query: "")
        #expect(localOnly.count == 1 && localOnly[0].provider == .local)

        // Recents only keep currently offered models in recency order.
        let recents = AssistantModelIndex.recentEntries(
            from: [
                .init(.openRouter, "z-ai/glm-5.4"),
                .init(.gemini, "gemini-4-argon"), // unconfigured -> excluded
                .opus,
            ],
            in: groups
        )
        #expect(recents.map(\.model) == [.init(.openRouter, "z-ai/glm-5.4"), .opus])
    }

    @Test func recentModelsPersistWithCapAndDeduplication() {
        let suiteName = "AssistantComposerUXTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AssistantSettings.recordRecent(.opus, in: defaults)
        AssistantSettings.recordRecent(.sonnet, in: defaults)
        AssistantSettings.recordRecent(.haiku, in: defaults)
        AssistantSettings.recordRecent(.fable, in: defaults)
        #expect(AssistantSettings.recentModels(defaults) == [.fable, .haiku, .sonnet])

        // Re-selecting an earlier model promotes it to the top without duplicating.
        AssistantSettings.recordRecent(.sonnet, in: defaults)
        #expect(AssistantSettings.recentModels(defaults) == [.sonnet, .fable, .haiku])
    }

    @Test func modelIndexHandlesDuplicateOpenRouterIDsSafely() {
        let duplicates = [
            CatalogModel(id: "z-ai/glm-5.4", name: "GLM 5.4", maker: "Z.ai", contextLength: 131_072),
            CatalogModel(id: "z-ai/glm-5.4", name: "GLM 5.4 Duplicate", maker: "Z.ai", contextLength: 65_536),
        ]
        let groups = AssistantModelIndex.groups(
            localModels: "",
            hiddenLocalModels: "",
            openRouterModels: duplicates,
            usesAccount: { $0 == .claude },
            hasKey: { $0 == AssistantProvider.openRouter.keyAccount }
        )
        let openRouter = groups.first { $0.provider == .openRouter }
        #expect(openRouter?.isReady == true)
        #expect(openRouter?.entries.first?.contextBadge == "131K")
    }

    @Test func branchingChatViaSetAgentsCarriesPendingVariations() async {
        let store = DocumentStore()
        let chats = AssistantChats(store: store, model: .opus) { ScriptedTransport() }
        let original = chats.current
        await original.send("Build a card")
        // Simulate picking 3 variations before enabling Multi-Agent on a chat that branches.
        original.variations = 3
        chats.setAgents(true)

        #expect(chats.current.id != original.id)
        #expect(chats.current.agents == true)
        #expect(chats.current.variations == 3)
        #expect(original.variations == 0)
    }

    @Test func cloudNonReasoningModelsStillRequestStreamUsageWhileLocalOmitsIt() throws {
        var openRouter = ChatTransport.Config(
            name: "OpenRouter",
            base: ModelCatalog.openRouterURL,
            key: "sk-or-test",
            model: "openai/gpt-4o-mini",
            sendsPictures: true,
            sendsEffort: true,
            dialect: .completions,
            sendsUsage: true
        )
        // Non-reasoning model turns off `sendsEffort`, but must still request usage.
        openRouter.follow(CatalogModel(id: "openai/gpt-4o-mini", reasoning: false))
        #expect(!openRouter.sendsEffort)
        let cloudRequest = ChatRequest.build(openRouter, effort: "high", system: "", messages: [["role": "user", "content": "Hi"]])
        let cloudBody = try #require(try JSONSerialization.jsonObject(with: cloudRequest.httpBody ?? Data()) as? [String: Any])
        #expect((cloudBody["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)

        let local = ChatTransport.Config(
            name: "Local",
            base: URL(string: "http://localhost:8000/v1")!,
            key: nil,
            model: "qwen3-32b",
            sendsPictures: false,
            sendsEffort: false,
            dialect: .completions,
            sendsUsage: false
        )
        let localRequest = ChatRequest.build(local, effort: nil, system: "", messages: [["role": "user", "content": "Hi"]])
        let localBody = try #require(try JSONSerialization.jsonObject(with: localRequest.httpBody ?? Data()) as? [String: Any])
        #expect(localBody["stream_options"] == nil)
    }

    // MARK: - AssistantMotion & Reduce Motion Gating

    @Test func assistantMotionResolvesSpringsAndHonorsReduceMotion() {
        #expect(AssistantMotion.resolve(AssistantMotion.hover, reduceMotion: false) == AssistantMotion.hover)
        #expect(AssistantMotion.resolve(AssistantMotion.hover, reduceMotion: true) == nil)
        #expect(AssistantMotion.resolve(AssistantMotion.segment, reduceMotion: false) == AssistantMotion.segment)
        #expect(AssistantMotion.resolve(AssistantMotion.segment, reduceMotion: true) == nil)

        var count = 0
        let normalResult = AssistantMotion.animate(AssistantMotion.control, reduceMotion: false) {
            count += 1
            return "animated"
        }
        let reducedResult = AssistantMotion.animate(AssistantMotion.control, reduceMotion: true) {
            count += 1
            return "reduced"
        }
        #expect(normalResult == "animated")
        #expect(reducedResult == "reduced")
        #expect(count == 2)
    }

    @Test func sendNowPromotesAndDispatchesQueuedMessageWhileWorkingOrHeld() async throws {
        let store = DocumentStore()
        let transport = ScriptedTransport()
        let session = AssistantSession(store: store, model: .opus) { transport }

        await session.send("First turn")
        await session.send("Second queued")
        await session.send("Third queued")
        #expect(session.isWorking)
        #expect(session.queued.map(\.text) == ["Second queued", "Third queued"])

        // Promoting the second queued message interrupts the live turn and moves it to the front.
        let thirdID = try #require(session.queued.last?.id)
        await session.sendNow(thirdID)
        #expect(session.queued.map(\.text) == ["Third queued", "Second queued"])
        #expect(session.status == AssistantSession.redirecting)
        #expect(transport.sent.contains { $0["type"] as? String == "interrupt" })

        // Once the interrupted turn settles, the promoted message dispatches automatically.
        transport.onMessage?(["type": "done"])
        await eventually { session.entries.last?.text == "Third queued" }
        #expect(session.isWorking)
        #expect(session.queued.map(\.text) == ["Second queued"])

        // Manually stopping holds the remaining queue until Send Now dispatches it while idle.
        session.stop()
        transport.onMessage?(["type": "done"])
        await eventually { !session.isWorking }
        #expect(session.queued.map(\.text) == ["Second queued"])

        let secondID = try #require(session.queued.first?.id)
        await session.sendNow(secondID)
        #expect(session.isWorking)
        #expect(session.queued.isEmpty)
        #expect(session.entries.last?.text == "Second queued")
    }

    @Test func relativeTimestampFormatsShortRelativeStrings() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(UserMessageHoverTrayModifier.relativeTime(from: now.addingTimeInterval(-12), now: now) == "Just now")
        #expect(UserMessageHoverTrayModifier.relativeTime(from: now.addingTimeInterval(-180), now: now) == "3m ago")
        #expect(UserMessageHoverTrayModifier.relativeTime(from: now.addingTimeInterval(-7_200), now: now) == "2h ago")
        #expect(UserMessageHoverTrayModifier.relativeTime(from: now.addingTimeInterval(-172_800), now: now) == "2d ago")
    }
}
