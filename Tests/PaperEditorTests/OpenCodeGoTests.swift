import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// OpenCode Go on an API key: its models list read into the catalog, the address, dialect and
/// headers each model's line is opened with, and Go's failures in words. Nothing here reaches
/// the network: Go's answers are the shapes it gave in December 2026, and the authenticated
/// ones are faked.
@Suite struct OpenCodeGoTests {
    typealias Server = ChatTransportTests.Server

    /// `GET https://opencode.ai/inference/go/v1/models` in December 2026, cut down: one model
    /// per API, one with two, a decision and an embedding model, and an entry that is no model.
    static let list = #"""
    {"object": "list", "data": [
      {"id": "kimi-k3", "object": "model", "created": 1796834805, "owned_by": "opencode", "name": "Kimi K3",
       "canonical_id": "moonshotai/kimi-k3", "type": "chat", "description": "Moonshot's agentic model.",
       "modalities": {"input": ["text", "image/jpeg", "image/png", "video/mp4"], "output": ["text"]},
       "capabilities": {"tools": {"supported": true}, "reasoning": {"supported": true, "effort": ["max"]}},
       "limit": {"context": 1048576, "output": 262144},
       "cost": {"text": {"input": {"price": 0.6}, "output": {"price": 2.5}}},
       "api": {"chat-completions": {"base_url": "https://opencode.ai/inference/go/openai/v1",
               "compatibility": {"reasoning_field": "reasoning_content"}}},
       "recommended_api": "chat-completions"},
      {"id": "gpt-6-luna", "object": "model", "created": 1796000000, "owned_by": "opencode", "name": "GPT-6 Luna",
       "canonical_id": "openai/gpt-6-luna", "type": "chat",
       "modalities": {"input": ["text", "image/jpeg", "image/png", "application/pdf"], "output": ["text"]},
       "capabilities": {"tools": {"supported": true}, "reasoning": {"supported": true, "effort": ["none", "low", "medium", "high", "xhigh", "max"]}},
       "limit": {"context": 1050000},
       "api": {"responses": {"base_url": "https://opencode.ai/inference/go/openai/v1"}}, "recommended_api": "responses"},
      {"id": "claude-haiku-5-5", "object": "model", "owned_by": "opencode", "name": "Claude Haiku 5.5",
       "canonical_id": "anthropic/claude-haiku-5-5", "type": "chat",
       "modalities": {"input": ["text", "image/png"], "output": ["text"]},
       "capabilities": {"tools": {"supported": true}, "reasoning": {"supported": true, "toggle": true, "effort": ["low", "medium", "high", "xhigh", "max"]}},
       "limit": {"context": 1000000},
       "api": {"messages": {"base_url": "https://opencode.ai/inference/go/anthropic/v1"}}, "recommended_api": "messages"},
      {"id": "qwen3.8-max", "object": "model", "owned_by": "opencode", "name": "Qwen3.8 Max",
       "canonical_id": "alibaba/qwen3.8-max", "type": "chat",
       "modalities": {"input": ["text"], "output": ["text"]},
       "capabilities": {"tools": {"supported": true}, "reasoning": {"supported": true, "toggle": true, "effort": ["low", "medium", "xhigh"]}},
       "api": {"messages": {"base_url": "https://opencode.ai/inference/go/anthropic/v1"}}, "recommended_api": "messages"},
      {"id": "minimax-m4", "object": "model", "owned_by": "opencode", "name": "MiniMax M4", "type": "chat",
       "modalities": {"input": ["text"]},
       "capabilities": {"tools": {"supported": true}, "reasoning": {"supported": true}},
       "api": {"messages": {}, "chat-completions": {}}, "recommended_api": "chat-completions"},
      {"id": "gemini-4-argon", "object": "model", "owned_by": "opencode", "name": "Gemini 4 Argon",
       "canonical_id": "google/gemini-4-argon", "type": "chat",
       "modalities": {"input": ["text", "image/png", "audio/wav"]},
       "capabilities": {"tools": {"supported": true}, "reasoning": {"supported": true, "effort": ["low", "medium", "high"]}},
       "api": {"generate-content": {"base_url": "https://opencode.ai/inference/go/google/v1beta"},
               "interactions": {"base_url": "https://opencode.ai/inference/go/google/v1beta"}},
       "recommended_api": "interactions"},
      {"id": "jev-1.14", "type": "decision", "name": "Jev 1.14", "api": {"systemone": {}}},
      {"id": "text-embedding-3-small", "type": "embedding", "name": "text-embedding-3-small", "api": {"embeddings": {}}},
      {"id": "odd", "type": "chat", "created": "soon", "limit": {"context": 1e308}, "modalities": "text",
       "capabilities": {"tools": "yes", "reasoning": {"effort": [1, "low"]}}, "api": []},
      {"name": "no id"},
      "not a model",
      {"id": "kimi-k3", "type": "chat", "name": "Kimi K3 again"}
    ]}
    """#

    static var catalog: [CatalogModel] { GoCatalog.parse(Data(list.utf8)) ?? [] }

    static func defaults(_ name: String) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "OpenCodeGoTests.\(name)"))
        defaults.removePersistentDomain(forName: "OpenCodeGoTests.\(name)")
        return defaults
    }

    static func model(_ id: String) -> CatalogModel? { catalog.first { $0.id == id } }

    static func request(_ config: ChatTransport.Config, effort: String? = nil) -> URLRequest {
        ChatRequest.build(config, effort: effort, system: "You build prototypes.", messages: [["role": "user", "content": "Hi"]])
    }

    static func body(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }

    // MARK: The catalog

    @Test func gosListIsReadWithItsAPIAndWhatItSaysOfEachModel() throws {
        let models = Self.catalog
        // Decision and embedding models hold no chat; what is no model is skipped, a repeat too.
        #expect(models.map(\.id) == ["kimi-k3", "gpt-6-luna", "claude-haiku-5-5", "qwen3.8-max", "minimax-m4", "gemini-4-argon", "odd"])

        let kimi = try #require(models.first)
        #expect(kimi.name == "Kimi K3" && kimi.maker == "moonshotai" && kimi.summary == "Moonshot's agentic model.")
        #expect(kimi.api == "chat-completions" && kimi.vision == true && kimi.tools == true && kimi.reasoning == true)
        #expect(kimi.efforts == ["max"] && kimi.contextLength == 1_048_576)
        #expect(kimi.created == Date(timeIntervalSince1970: 1_796_834_805))
        // A subscription: no price is shown, nor is anything called free.
        #expect(kimi.inputPrice == nil && !kimi.isFree)

        #expect(Self.model("gpt-6-luna")?.api == "responses")
        #expect(Self.model("claude-haiku-5-5")?.api == "messages")
        #expect(Self.model("qwen3.8-max")?.vision == false)
        // Two APIs: the one Go recommends. A toggle without levels thinks, at no named level.
        #expect(Self.model("minimax-m4")?.api == "chat-completions" && Self.model("minimax-m4")?.efforts == nil)
        // Gemini's own APIs are not spoken here: it keeps Go's word for them.
        #expect(Self.model("gemini-4-argon")?.api == "interactions" && Self.model("gemini-4-argon")?.vision == true)

        // Shapes that are not what Go says are not believed, and do not stop the reading.
        let odd = try #require(Self.model("odd"))
        #expect(odd.created == nil && odd.vision == nil && odd.tools == nil && odd.reasoning == nil && odd.api == nil)
        #expect(odd.efforts == ["low"] && odd.contextLength == 1_000_000_000_000_000)
        #expect(odd.name == "odd" && odd.maker == nil)

        #expect(GoCatalog.parse(Data("<html>Sign in</html>".utf8)) == nil)
        #expect(GoCatalog.parse(Data(#"{"error": "nope"}"#.utf8)) == nil)
        #expect(GoCatalog.parse(Data(#"{"data": []}"#.utf8))?.isEmpty == true)
    }

    @Test func aCatalogKeptBeforeTheAPIWasSaidStillReads() throws {
        // What an OpenRouter catalog in the defaults looked like before `api` was added.
        let old = #"[{"id":"z-ai/glm-5.4","name":"GLM 5.4","maker":"Z.ai","contextLength":1048576,"tools":true,"vision":true,"efforts":["high"]}]"#
        let models = AssistantSettings.catalog(in: old)
        #expect(models.count == 1 && models[0].name == "GLM 5.4" && models[0].api == nil && models[0].efforts == ["high"])
        // And the new field goes into the text and comes back.
        let again = AssistantSettings.catalog(in: AssistantSettings.text(of: Self.catalog))
        #expect(again == Self.catalog)
    }

    @Test func refreshingKeepsTheCatalogAndAFailureKeepsTheOldOne() async throws {
        let defaults = try Self.defaults("refresh")
        var asked: [URLRequest] = []
        let fetched = await GoCatalog.refresh(defaults: defaults) { request in
            asked.append(request)
            return (Data(Self.list.utf8), 200)
        }
        #expect(fetched?.count == 7)
        #expect(GoCatalog.models(defaults).map(\.id) == fetched?.map(\.id))
        #expect(GoCatalog.model("gpt-6-luna", defaults)?.api == "responses")
        // The list needs no key, and is asked for as Tango.
        #expect(asked.first?.url?.absoluteString == "https://opencode.ai/inference/go/v1/models")
        #expect(asked.first?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(asked.first?.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Tango/") == true)

        // An error, a page that is no list, an empty list and no network leave it as it was.
        #expect(await GoCatalog.refresh(defaults: defaults) { _ in (Data(#"{"error":"down"}"#.utf8), 503) } == nil)
        #expect(await GoCatalog.refresh(defaults: defaults) { _ in (Data("<html></html>".utf8), 200) } == nil)
        #expect(await GoCatalog.refresh(defaults: defaults) { _ in (Data(#"{"data":[]}"#.utf8), 200) } == nil)
        #expect(await GoCatalog.refresh(defaults: defaults) { _ in throw URLError(.notConnectedToInternet) } == nil)
        #expect(GoCatalog.models(defaults).count == 7)
        // A key's menu leaves out a model whose API is not spoken here (Gemini's), until the
        // gateway translating it has been seen on a real key.
        let onKey = GoCatalog.keyModels(defaults)
        #expect(!onKey.isEmpty && onKey.allSatisfy { $0.api.map(GoCatalog.API.spoken.contains) ?? true })
        #expect(!onKey.contains { $0.id == "gemini-4-argon" })
        #expect(GoCatalog.translatesOtherAPIs == false)
        defaults.removePersistentDomain(forName: "OpenCodeGoTests.refresh")
    }

    // MARK: The line

    @Test func eachAPIIsSpokenAtItsAddressInItsDialect() throws {
        let completions = GoCatalog.config(model: "kimi-k3", key: "sk-go", catalog: Self.model("kimi-k3"))
        let request = Self.request(completions, effort: "low")
        #expect(completions.dialect == .completions && completions.name == "OpenCode Go")
        #expect(request.url?.absoluteString == "https://opencode.ai/inference/go/openai/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-go")
        // Kimi K3 takes only max: the level asked for is the nearest it takes.
        #expect(Self.body(request)["reasoning_effort"] as? String == "max")
        #expect(Self.body(request)["model"] as? String == "kimi-k3")

        let responses = GoCatalog.config(model: "gpt-6-luna", key: "sk-go", catalog: Self.model("gpt-6-luna"))
        let asked = Self.request(responses, effort: "xhigh")
        #expect(responses.dialect == .responses && !responses.sendsFast)
        #expect(asked.url?.absoluteString == "https://opencode.ai/inference/go/openai/v1/responses")
        #expect(asked.value(forHTTPHeaderField: "Authorization") == "Bearer sk-go")
        #expect((Self.body(asked)["reasoning"] as? [String: Any])?["effort"] as? String == "xhigh")

        // Messages: Go takes the key as a bearer token, and is asked for none of Claude's extras.
        let messages = GoCatalog.config(model: "qwen3.8-max", key: "sk-go", catalog: Self.model("qwen3.8-max"))
        let sent = Self.request(messages, effort: "high")
        #expect(messages.dialect == .anthropic && !messages.sendsPictures)
        #expect(sent.url?.absoluteString == "https://opencode.ai/inference/go/anthropic/v1/messages")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer sk-go")
        #expect(sent.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(sent.value(forHTTPHeaderField: "anthropic-version") != nil)
        #expect(sent.value(forHTTPHeaderField: "anthropic-beta") == nil && Self.body(sent)["fallbacks"] == nil)
        // Qwen takes low, medium and xhigh: high is the nearest below.
        #expect((Self.body(sent)["output_config"] as? [String: Any])?["effort"] as? String == "medium")

        // Gemini, if asked for by name all the same (papertool), goes over Chat Completions.
        let gemini = GoCatalog.config(model: "gemini-4-argon", key: "sk-go", catalog: Self.model("gemini-4-argon"))
        #expect(gemini.dialect == .completions && gemini.base == GoCatalog.openAIBase)

        // A model the catalog does not have is asked over Chat Completions, and assumed able.
        let named = GoCatalog.config(model: "new-model", key: "sk-go", defaults: try Self.defaults("unnamed"))
        #expect(named.dialect == .completions && named.base == GoCatalog.openAIBase)
        #expect(named.sendsPictures && named.sendsEffort && named.sendsTools && named.efforts == nil)
    }

    @Test func aRefreshedCatalogRoutesTheLineFromTheDefaults() async throws {
        // What papertool does on a key: refresh into the defaults, then build the line from them.
        let defaults = try Self.defaults("routes")
        await GoCatalog.refresh(defaults: defaults) { _ in (Data(Self.list.utf8), 200) }
        func address(_ model: String) -> String? {
            Self.request(GoCatalog.config(model: model, key: "sk-go", defaults: defaults)).url?.absoluteString
        }
        #expect(address("claude-haiku-5-5") == "https://opencode.ai/inference/go/anthropic/v1/messages")
        #expect(address("gpt-6-luna") == "https://opencode.ai/inference/go/openai/v1/responses")
        #expect(address("kimi-k3") == "https://opencode.ai/inference/go/openai/v1/chat/completions")
        #expect(!GoCatalog.config(model: "qwen3.8-max", key: "sk-go", defaults: defaults).sendsPictures)
        defaults.removePersistentDomain(forName: "OpenCodeGoTests.routes")
    }

    @Test func claudeAndTheOtherProvidersSendWhatTheySentBefore() throws {
        let claude = ChatTransport.Config(
            name: "Claude", base: URL(string: "https://api.anthropic.com/v1")!, key: "sk-ant", model: "claude-opus-5", dialect: .anthropic
        )
        let request = Self.request(claude, effort: "xhigh")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-ant")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") != nil && Self.body(request)["fallbacks"] as? String == "default")
        // Claude takes every level as it is.
        #expect((Self.body(request)["output_config"] as? [String: Any])?["effort"] as? String == "xhigh")
        #expect(request.value(forHTTPHeaderField: "x-opencode-session") == nil)

        let openAI = ChatTransport.Config(name: "OpenAI", base: URL(string: "https://api.openai.com/v1")!, key: "sk", model: "gpt")
        let sent = Self.request(openAI)
        #expect(sent.value(forHTTPHeaderField: "x-opencode-session") == nil)
        #expect(sent.allHTTPHeaderFields?.keys.sorted() == ["Accept", "Authorization", "Content-Type"])
        #expect(ChatRequest.models(base: openAI.base, key: nil).allHTTPHeaderFields?.isEmpty ?? true)
    }

    @Test func aChatIsOneSessionAsTango() async throws {
        let server = Server([(200, [ChatTransportTests.words("One.")]), (200, [ChatTransportTests.words("Two.")])])
        let config = GoCatalog.config(model: "kimi-k3", key: "sk-go", catalog: Self.model("kimi-k3"))
        let session = AssistantSession(store: DocumentStore(), model: .init(.openAI, "kimi-k3")) {
            let transport = ChatTransport(config)
            transport.lines = server.lines
            return transport
        }
        await session.send("Hello")
        #expect(await eventually { !session.isWorking && server.requests.count == 1 })
        await session.send("Again")
        #expect(await eventually { !session.isWorking && server.requests.count == 2 })

        let ids = server.requests.map { $0.value(forHTTPHeaderField: "x-opencode-session") }
        #expect(ids.count == 2 && ids[0] != nil && ids[0] == ids[1])
        #expect(UUID(uuidString: ids[0] ?? "") != nil)
        let agents = server.requests.map { $0.value(forHTTPHeaderField: "User-Agent") }
        #expect(agents.allSatisfy { $0 == GoCatalog.userAgent } && GoCatalog.userAgent.hasPrefix("Tango/"))

        // Another chat is another session.
        let other = GoCatalog.config(model: "kimi-k3", key: "sk-go", catalog: Self.model("kimi-k3"))
        #expect(other.headers["x-opencode-session"] != config.headers["x-opencode-session"])
    }

    @Test func gosThoughtsStreamAsThoughts() async throws {
        let server = Server([(200, [
            ChatTransportTests.chunk(["reasoning_content": "The title is "]),
            ChatTransportTests.chunk(["reasoning_content": "black."]),
            ChatTransportTests.words("Done."),
            "data: [DONE]",
        ])])
        let transport = ChatTransport(GoCatalog.config(model: "kimi-k3", key: "sk-go", catalog: Self.model("kimi-k3")))
        transport.lines = server.lines
        var events: [[String: Any]] = []
        transport.onMessage = { events.append($0) }
        transport.send(["type": "start", "systemPrompt": "You build prototypes."])
        transport.send(["type": "user", "text": "Make it red"])
        #expect(await eventually { events.last?["type"] as? String == "done" })
        let kinds = events.compactMap { $0["type"] as? String }.filter { $0 != "model" }
        #expect(kinds == ["thinking", "thought", "thought", "text", "done"])
        #expect(events.filter { $0["type"] as? String == "thought" }.compactMap { $0["delta"] as? String }.joined() == "The title is black.")
    }

    // MARK: Errors

    @Test func gosFailuresAreSaidInThePersonsWords() {
        // The bodies Go answered with in December 2026.
        let refused = #"{"error":{"type":"authentication_error","message":"Invalid credential"}}"#
        #expect(GoCatalog.problem(status: 401, body: refused)?.hasPrefix("The OpenCode Go API key was not accepted.") == true)
        #expect(GoCatalog.problem(status: 500, body: "oops") == nil)
    }

    @Test func onlyGosOwnRefusalIsCalledAMissingSubscription() {
        let none = "This API key's account has no OpenCode Go subscription. Subscribe at opencode.ai/go, then send your message again."
        // The refusal Go's docs show, and the one opencode's client reads by its metadata.
        let entitlement = #"{"type":"error","error":{"type":"EntitlementError","message":"OpenCode Go subscription required."}}"#
        #expect(GoCatalog.problem(status: 403, body: entitlement) == none)
        let standing = #"{"error":{"type":"permission_error","message":"Not allowed."},"metadata":{"workspace":"wrk_go","reason":"ended"}}"#
        #expect(GoCatalog.problem(status: 403, body: standing) == none)
        let required = #"{"error":{"type":"permission_error","message":"An active OpenCode Go subscription is required to use OpenCode Go models."}}"#
        #expect(GoCatalog.problem(status: 403, body: required) == none)

        // A proxy's or a firewall's 403 says nothing of a subscription.
        #expect(GoCatalog.problem(status: 403, body: "") == "OpenCode Go refused the request (403).")
        let page = "<html><head><title>Attention Required! | Cloudflare</title></head><body>Sorry, you have been blocked</body></html>"
        #expect(GoCatalog.problem(status: 403, body: page) == "OpenCode Go refused the request (403).")
        let region = GoCatalog.problem(status: 403, body: #"{"error":{"type":"forbidden","message":"Region not served."}}"#)
        #expect(region == "OpenCode Go refused the request (403). Region not served.")
        // A standing with no Console workspace is not Go's.
        let foreign = #"{"error":{"type":"permission_error","message":"Denied"},"metadata":{"reason":"ended"}}"#
        #expect(GoCatalog.problem(status: 403, body: foreign) == "OpenCode Go refused the request (403). Denied.")
    }

    @Test func gosLimitsAreSaidWithWhenTheyComeBack() {
        let now = Date(timeIntervalSince1970: 1_796_450_000)
        let utc = TimeZone(identifier: "UTC")!
        let us = Locale(identifier: "en_US")
        func said(_ status: Int, _ body: String) -> String? {
            GoCatalog.problem(status: status, body: body, now: now, locale: us, timeZone: utc)
        }
        // Go's limit as opencode's own tests give it (`provider.go-limit`), here with a time.
        let limited = #"{"type":"error","error":{"type":"GoUsageLimitError","message":"Go usage limit exceeded","resetsAt":"2026-12-07T00:00:00.000Z"},"metadata":{"workspace":"wrk_go_limit","limitName":"weekly"}}"#
        #expect(said(429, limited)?.hasPrefix("Your OpenCode Go allowance is used up. It comes back Dec 7, 2026") == true)
        // As a stream's last event, with a wait in seconds.
        let streamed = "event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"GoUsageLimitError\",\"message\":\"Go usage limit exceeded\",\"retry_after\":3600}}\n"
        #expect(said(429, streamed)?.hasPrefix("Your OpenCode Go allowance is used up. It comes back") == true)
        // No time said: none is made up.
        let bare = #"{"type":"error","error":{"type":"GoUsageLimitError","message":"Go usage limit exceeded"},"metadata":{"limitName":"5 hour"}}"#
        #expect(said(429, bare) == "Your OpenCode Go allowance is used up. Until then, pick a free model, or turn on Extra Usage at opencode.ai.")
        // A 402 is the allowance, whatever it says.
        #expect(said(402, "") == "Your OpenCode Go allowance is used up. Until then, pick a free model, or turn on Extra Usage at opencode.ai.")

        // Console's budgets: one on the model asked for, and one on all of them (Google's envelope).
        let model = #"{"type":"error","error":{"type":"BudgetLimitError","message":"A budget policy for this model has been reached."},"metadata":{"coverage":"models","resetsAt":"2026-12-31T00:00:00.000Z"}}"#
        let spend = said(429, model)
        #expect(spend?.hasPrefix("You have reached the spend limit for this model. It comes back Dec 31, 2026") == true)
        #expect(spend?.hasSuffix(" Pick another model to keep going.") == true)
        let all = #"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":"Policy budget exceeded","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"BudgetLimitError","domain":"opencode.ai","metadata":{"coverage":"all","resetsAt":"2026-12-07T00:00:00.000Z"}}]}}"#
        #expect(said(429, all)?.hasPrefix("Your OpenCode workspace has reached its usage limit, so model use is paused. It comes back Dec 7, 2026") == true)
        // The free models' limit, though its message reads as a throttle.
        let free = #"{"type":"error","error":{"type":"FreeUsageLimitError","message":"Rate limit exceeded. Please try again later."}}"#
        #expect(said(429, free) == "The free models' allowance is used up. Pick a model your Go subscription covers.")
        // Other caps on the account, by code or by a 429's words.
        let credit = #"{"type":"error","error":{"type":"CreditLimitExceeded","message":"Credit limit exceeded."}}"#
        #expect(said(402, credit) == "OpenCode Go stopped this request at a limit on your account: Credit limit exceeded. See your usage and billing at opencode.ai.")
        #expect(said(429, #"{"error":{"message":"Account budget exceeded"}}"#)?.hasPrefix("OpenCode Go stopped this request at a limit on your account: Account budget exceeded.") == true)
        #expect(said(400, #"{"error":{"code":"insufficient_quota","message":"Request failed"}}"#)?.hasPrefix("OpenCode Go stopped") == true)
    }

    @Test func aThrottleOrABusyUpstreamIsNoLimit() {
        // These are asked again, and worded as for any provider.
        #expect(GoCatalog.problem(status: 429, body: #"{"error":{"type":"rate_limit_error","message":"Rate limit exceeded"}}"#) == nil)
        #expect(GoCatalog.problem(status: 429, body: #"{"error":{"message":"Too many requests"}}"#) == nil)
        #expect(GoCatalog.problem(status: 429, body: #"{"error":{"message":"User 10s request rate limit exhausted (3 of 3)."}}"#) == nil)
        #expect(GoCatalog.problem(status: 429, body: #"{"error":{"message":"Weekly limit reached"}}"#) == nil)
        #expect(GoCatalog.problem(status: 429, body: "") == nil)
        #expect(GoCatalog.problem(status: 503, body: #"{"error":{"type":"server_error","message":"insufficient capacity"}}"#) == nil)
        // Not even a 5xx that names a limit: only a 4xx is one.
        #expect(GoCatalog.problem(status: 503, body: #"{"error":{"type":"GoUsageLimitError","message":"Go usage limit exceeded"}}"#) == nil)
    }

    @Test(arguments: [
        (429, #"{"error":{"type":"rate_limit_error","message":"Rate limit exceeded"}}"#),
        (503, #"{"error":{"type":"server_error","message":"insufficient capacity"}}"#),
    ])
    func aThrottleIsAskedAgain(status: Int, body: String) async throws {
        let server = Server([(status, [body]), (200, [ChatTransportTests.words("Made it.")])])
        let session = AssistantSession(store: DocumentStore(), model: .init(.openAI, "kimi-k3")) {
            let transport = ChatTransport(GoCatalog.config(model: "kimi-k3", key: "sk-go", catalog: Self.model("kimi-k3")))
            transport.lines = server.lines
            transport.sleep = { _ in }
            return transport
        }
        await session.send("Hello")
        #expect(await eventually { !session.isWorking })
        #expect(server.requests.count == 2)
        #expect(session.entries.last?.kind != .problem)
        #expect(!session.entries.contains { $0.text.contains("allowance") })
    }

    @Test func aSpentAllowanceIsSaidOnceAndNotAskedAgain() async throws {
        let body = #"{"type":"error","error":{"type":"GoUsageLimitError","message":"Go usage limit exceeded"},"metadata":{"workspace":"wrk_go_limit","limitName":"weekly"}}"#
        let server = Server([(429, [body]), (200, [ChatTransportTests.words("Too late.")])])
        let session = AssistantSession(store: DocumentStore(), model: .init(.openAI, "kimi-k3")) {
            let transport = ChatTransport(GoCatalog.config(model: "kimi-k3", key: "sk-go", catalog: Self.model("kimi-k3")))
            transport.lines = server.lines
            transport.sleep = { _ in }
            return transport
        }
        await session.send("Hello")
        #expect(await eventually { !session.isWorking })
        #expect(server.requests.count == 1)
        #expect(session.entries.last?.kind == .problem)
        #expect(session.entries.last?.text.hasPrefix("Your OpenCode Go allowance is used up.") == true)

        // A refused key through the same line.
        let refused = Server([(401, [#"{"error":{"type":"authentication_error","message":"Invalid credential"}}"#])])
        let second = AssistantSession(store: DocumentStore(), model: .init(.openAI, "kimi-k3")) {
            let transport = ChatTransport(GoCatalog.config(model: "kimi-k3", key: "sk-bad", catalog: Self.model("kimi-k3")))
            transport.lines = refused.lines
            return transport
        }
        await second.send("Hello")
        #expect(await eventually { !second.isWorking })
        #expect(second.entries.last?.text.hasPrefix("The OpenCode Go API key was not accepted.") == true)
    }
}
