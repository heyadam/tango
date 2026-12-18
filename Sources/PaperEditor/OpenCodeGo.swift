import Foundation
import PaperHost
import PaperModel

/// OpenCode Go on an API key: the models its gateway lists, and a `ChatTransport` line to
/// each at the address and in the dialect it is spoken to in. Go is several APIs behind one
/// key, so which one a model answers over comes from the catalog, not from the provider.
/// The ids are Go's own (`kimi-k3`, `gpt-6-luna`, `claude-haiku-5-5`), never `opencode-go/…`.
public enum GoCatalog {
    /// The catalog last fetched, as JSON (`[CatalogModel]`), in the defaults.
    static let catalogKey = "assistantOpenCodeGoCatalog"
    /// The name a chat's errors give.
    static let name = "OpenCode Go"
    /// Where Go lists its models. It needs no key.
    static let modelsBase = URL(string: "https://opencode.ai/inference/go/v1")!
    /// Where the OpenAI APIs are, Chat Completions and Responses both.
    static let openAIBase = URL(string: "https://opencode.ai/inference/go/openai/v1")!
    /// Where the Anthropic Messages API is.
    static let anthropicBase = URL(string: "https://opencode.ai/inference/go/anthropic/v1")!

    /// Go's words for its APIs (`api` in the models list), and which of them `ChatTransport` speaks.
    enum API {
        static let completions = "chat-completions"
        static let responses = "responses"
        static let messages = "messages"
        /// Those spoken natively, the most fitting first when a model offers several.
        static let spoken = [completions, responses, messages]
    }

    /// Whether a model whose own API `ChatTransport` does not speak (Gemini's
    /// `generate-content`) is offered on a key, asked over Chat Completions. Go's docs say
    /// every text model also works through the other APIs, which Console translates, but
    /// that is a claim about the gateway nobody has seen on a real key: until it is, such a
    /// model is left off a key's menu, not offered and then refused at the first message.
    /// The login reaches it either way. Turn this on once a real key has answered one.
    static let translatesOtherAPIs = false

    // MARK: The catalog

    /// Every model the catalog lists, as last fetched.
    static func models(_ defaults: UserDefaults = .standard) -> [CatalogModel] {
        AssistantSettings.catalog(in: defaults.string(forKey: catalogKey) ?? "")
    }

    /// The models a key can reach (`answersOnKey`). The login reaches them all.
    static func keyModels(_ defaults: UserDefaults = .standard) -> [CatalogModel] {
        models(defaults).filter(answersOnKey)
    }

    static func model(_ id: String, _ defaults: UserDefaults = .standard) -> CatalogModel? {
        models(defaults).first { $0.id == id }
    }

    /// Whether `ChatTransport` can talk to this model on a key: in its own API, or in Chat
    /// Completions when the gateway translates.
    static func answersOnKey(_ model: CatalogModel) -> Bool {
        guard let api = model.api else { return true }
        return API.spoken.contains(api) || translatesOtherAPIs
    }

    typealias Fetch = (URLRequest) async throws -> (Data, Int)

    /// Fetches the catalog and keeps it in the defaults. Nil when it could not, or when the
    /// answer listed nothing: the catalog kept from before stays.
    @discardableResult
    static func refresh(defaults: UserDefaults = .standard, fetch: Fetch = AIService.load) async -> [CatalogModel]? {
        let request = ChatRequest.models(base: modelsBase, key: nil, headers: ["User-Agent": userAgent])
        guard let (data, status) = try? await fetch(request), status == 200,
              let models = parse(data), !models.isEmpty else { return nil }
        defaults.set(AssistantSettings.text(of: models), forKey: catalogKey)
        return models
    }

    /// `refresh` for a run with no window (papertool), giving up on the list after `timeout`
    /// seconds. Whether there is a catalog to route by afterwards, fetched now or kept from before.
    public static func refresh(timeout: TimeInterval, defaults: UserDefaults = .standard) async -> Bool {
        await refresh(defaults: defaults) { request in
            var request = request
            request.timeoutInterval = timeout
            return try await AIService.load(request)
        }
        return !models(defaults).isEmpty
    }

    /// The chat models in Go's models list, with what it says of each. Decision and embedding
    /// models cannot hold a chat and are left out, as is anything that is not a model. Nil
    /// when the answer is not a list of models at all.
    static func parse(_ data: Data) -> [CatalogModel]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["data"] as? [Any] else { return nil }
        var seen = Set<String>()
        return list.compactMap { item -> CatalogModel? in
            guard let entry = item as? [String: Any],
                  let id = entry["id"] as? String, !id.isEmpty,
                  (entry["type"] as? String).map({ $0 == "chat" }) ?? true,
                  seen.insert(id).inserted else { return nil }
            return model(id: id, entry)
        }
    }

    private static func model(id: String, _ entry: [String: Any]) -> CatalogModel {
        let capabilities = entry["capabilities"] as? [String: Any]
        let reasoning = capabilities?["reasoning"] as? [String: Any]
        let tools = capabilities?["tools"] as? [String: Any]
        let inputs = ((entry["modalities"] as? [String: Any])?["input"] as? [Any])?.compactMap { $0 as? String }
        let efforts = (reasoning?["effort"] as? [Any])?.compactMap { $0 as? String }
        let context = number((entry["limit"] as? [String: Any])?["context"])
        let name = (entry["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return CatalogModel(
            id: id, name: name,
            // `owned_by` is always "opencode"; the canonical id names who made it.
            maker: (entry["canonical_id"] as? String).flatMap(CatalogModel.maker(of:)),
            summary: (entry["description"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            contextLength: context.flatMap { $0 > 0 ? $0.whole : nil },
            // A subscription: what a model costs is a share of the allowance, not a price.
            tools: tools?["supported"] as? Bool,
            vision: inputs.map { $0.contains { $0 == "image" || $0.hasPrefix("image/") } },
            reasoning: reasoning?["supported"] as? Bool,
            efforts: efforts.flatMap { $0.isEmpty ? nil : $0 },
            created: number(entry["created"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
            api: api(of: entry)
        )
    }

    /// The API a model is asked over: the one Go recommends when it is spoken here, else the
    /// first spoken one it offers, else its own.
    private static func api(of entry: [String: Any]) -> String? {
        let offered = (entry["api"] as? [String: Any]).map { Array($0.keys) } ?? []
        let recommended = entry["recommended_api"] as? String
        if let recommended, API.spoken.contains(recommended) { return recommended }
        if let spoken = API.spoken.first(where: offered.contains) { return spoken }
        return recommended ?? offered.sorted().first
    }

    private static func number(_ value: Any?) -> Double? {
        let double = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return double.flatMap { $0.isFinite ? $0 : nil }
    }

    // MARK: The line

    /// A line to a Go model on a key, in the dialect and at the address its API takes, with
    /// what the catalog says of it applied. A model not in the catalog (named on the command
    /// line) is asked over Chat Completions and assumed able. Each config is one conversation:
    /// it carries a session id of its own, as Go asks.
    static func config(model: String, key: String?, defaults: UserDefaults = .standard) -> ChatTransport.Config {
        config(model: model, key: key, catalog: self.model(model, defaults))
    }

    static func config(model: String, key: String?, catalog: CatalogModel?) -> ChatTransport.Config {
        let api = catalog?.api ?? API.completions
        var config = ChatTransport.Config(
            name: name, base: openAIBase, key: key, model: model,
            dialect: api == API.responses ? .responses : api == API.messages ? .anthropic : .completions
        )
        if api == API.messages {
            config.base = anthropicBase
            config.sendsKeyAsBearer = true
            config.asksClaudeFallbacks = false
        }
        config.follow(catalog)
        config.headers = ["User-Agent": userAgent, "x-opencode-session": UUID().uuidString.lowercased()]
        config.explain = { status, body in problem(status: status, body: body) }
        return config
    }

    /// The client's own user agent, which Go asks for in place of an SDK's.
    static var userAgent: String {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "1"
        return "Tango/\(version)"
    }

    // MARK: Errors

    /// Go's failures in the person's words: a key it does not take, a key whose account has no
    /// Go, and a limit reached (with when it comes back, when the answer says). Nil for
    /// anything else, which `AIService.problem` words and `ChatTransport` asks again when it is
    /// a 429 or a 5xx: a plain rate limit or a busy upstream passes.
    static func problem(status: Int, body: String, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        let object = errorObject(in: body)
        let error = object?["error"] as? [String: Any]
        let message = (error?["message"] as? String ?? (object?["error"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let codes = codes(in: object)
        switch status {
        case 401:
            return "The OpenCode Go API key was not accepted. Check it in Settings (Command-comma), or make a new one at opencode.ai."
        case 403:
            if codes.contains("entitlementerror") || refusesStanding(object) || message.lowercased().contains("subscription") {
                return "This API key's account has no OpenCode Go subscription. Subscribe at opencode.ai/go, then send your message again."
            }
            // A proxy's or a firewall's 403 says nothing of Go: it is not called a missing subscription.
            return "OpenCode Go refused the request (403)." + (message.isEmpty ? "" : " " + sentence(message))
        case 400..<500:
            guard let limit = limit(status: status, codes: codes, message: message, object: object) else { return nil }
            let reset = resetTime(in: object, now: now).map {
                " It comes back \($0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)))."
            } ?? ""
            switch limit {
            case .allowance:
                return "Your OpenCode Go allowance is used up.\(reset) Until then, pick a free model, or turn on Extra Usage at opencode.ai."
            case .workspaceBudget:
                return "Your OpenCode workspace has reached its usage limit, so model use is paused.\(reset) A workspace admin can change the limit at opencode.ai."
            case .modelBudget:
                return "You have reached the spend limit for this model.\(reset) Pick another model to keep going."
            case .free:
                return "The free models' allowance is used up.\(reset) Pick a model your Go subscription covers."
            case .account:
                let said = message.isEmpty ? "." : ": " + sentence(message)
                return "OpenCode Go stopped this request at a limit on your account\(said)\(reset) See your usage and billing at opencode.ai."
            }
        default:
            return nil
        }
    }

    /// The limits Go's gateway (OpenCode Console) stops a request at, as opencode's own client
    /// tells them apart (`classifyProviderFailure` in `packages/ai/src/provider-error.ts`, and
    /// `toSessionError` in `packages/core/src/session/to-session-error.ts`).
    enum Limit: Equatable {
        /// The Go subscription's 5-hour, weekly or monthly limit: `GoUsageLimitError`
        /// (`provider.go-limit`), or a 402.
        case allowance
        /// A Console budget pausing all paid models: `BudgetLimitError` (`provider.budget-limit`).
        case workspaceBudget
        /// A Console budget on the model asked for: `BudgetLimitError` with `"coverage": "models"`
        /// (`provider.model-budget-limit`).
        case modelBudget
        /// The free models' allowance: `FreeUsageLimitError` (`provider.free-limit`), whose
        /// message reads "Rate limit exceeded" though it is no throttle.
        case free
        /// Another cap on the account (`provider.quota`): an account code opencode counts as a
        /// quota, or a 429 whose words name one.
        case account
    }

    /// Codes opencode reads as a quota on the account, whatever the status, lowercased.
    static let quotaCodes: Set<String> = ["insufficient_quota", "usage_not_included", "billing_error", "creditlimitexceeded"]

    /// Words that make a 429 a quota rather than a throttle, opencode's `QUOTA_TEXT`. Read
    /// only once the error's codes have named no limit. The pattern is a constant, so `try!`
    /// cannot fail at run time; `OpenCodeGoTests` matches with it, which pins that it compiles.
    private static let quotaWords = try! NSRegularExpression(
        pattern: #"insufficient[-_\s]?(?:quota|balance)|(?<!token_)quota[-_\s]?exceeded|budget exceeded|usage limit|(?<!rate[-_\s]?)limit exhausted|package has expired|plan does not yet include"#,
        options: [.caseInsensitive]
    )

    /// Which limit a 4xx names, if any. A plain rate limit ("Rate limit exceeded", "Too many
    /// requests") names none: it is a throttle and is asked again.
    static func limit(status: Int, codes: Set<String>, message: String, object: [String: Any]?) -> Limit? {
        if codes.contains("gousagelimiterror") { return .allowance }
        if codes.contains("budgetlimiterror") {
            return (firstValue(named: "coverage", in: object) as? String) == "models" ? .modelBudget : .workspaceBudget
        }
        if codes.contains("freeusagelimiterror") { return .free }
        if !codes.isDisjoint(with: quotaCodes) { return .account }
        if status == 402 { return .allowance }
        let range = NSRange(message.startIndex..., in: message)
        if status == 429, quotaWords.firstMatch(in: message, range: range) != nil { return .account }
        return nil
    }

    /// The error codes a body carries, lowercased, from where opencode's `providerCodes` looks:
    /// the body's `code` and `error_type`, the error's `code`, `type`, `status` and
    /// `error_type`, its metadata's `error_type`, and the reasons of Google's `details`.
    static func codes(in object: [String: Any]?) -> Set<String> {
        guard let object else { return [] }
        let error = object["error"] as? [String: Any]
        let details = (error?["details"] as? [Any])?.compactMap { ($0 as? [String: Any])?["reason"] } ?? []
        let values: [Any?] = [
            object["code"], object["error_type"], error?["code"], error?["type"], error?["status"], error?["error_type"],
            (error?["metadata"] as? [String: Any])?["error_type"],
        ] + details
        return Set(values.compactMap { ($0 as? String)?.lowercased() })
    }

    /// Whether a 403 is Console's refusal for the subscription's standing: its top-level
    /// metadata names a standing (none, upcoming, lapsed, paused, ended) and a Console
    /// workspace, as opencode's `GoRefusal` reads it.
    private static func refusesStanding(_ object: [String: Any]?) -> Bool {
        guard let metadata = object?["metadata"] as? [String: Any],
              let reason = metadata["reason"] as? String, ["none", "upcoming", "lapsed", "paused", "ended"].contains(reason),
              let workspace = metadata["workspace"] as? String else { return false }
        return workspace.range(of: #"^(?:org|wrk)_[\w-]+$"#, options: .regularExpression) != nil
    }

    /// A message ending as a sentence does.
    private static func sentence(_ message: String) -> String {
        [".", "!", "?"].contains(where: message.hasSuffix) ? message : message + "."
    }

    /// The first value under a name, in the object or anything inside it.
    private static func firstValue(named name: String, in value: Any?) -> Any? {
        if let object = value as? [String: Any] {
            if let found = object[name] { return found }
            return object.values.lazy.compactMap { firstValue(named: name, in: $0) }.first
        }
        if let list = value as? [Any] { return list.lazy.compactMap { firstValue(named: name, in: $0) }.first }
        return nil
    }

    /// The JSON of an error, whole or as a stream's last event.
    private static func errorObject(in body: String) -> [String: Any]? {
        var text = body
        for line in body.split(separator: "\n") {
            if let payload = EventStream.payload(String(line)) { text = String(decoding: payload, as: UTF8.self) }
        }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// When the allowance comes back, from the first of the names a body might give it under:
    /// a time (ISO 8601, or seconds since 1970) or a wait in seconds. Only a time within the
    /// next two months is believed.
    static func resetTime(in object: [String: Any]?, now: Date) -> Date? {
        guard let object else { return nil }
        let names = ["resetsAt", "resets_at", "resetAt", "reset_at", "retry_after", "retryAfter"]
        for name in names {
            if let value = object[name], let date = date(value, now: now) { return date }
        }
        for value in object.values {
            if let inner = value as? [String: Any], let date = resetTime(in: inner, now: now) { return date }
            // Google's envelope keeps it in a detail's metadata.
            for item in value as? [Any] ?? [] {
                if let inner = item as? [String: Any], let date = resetTime(in: inner, now: now) { return date }
            }
        }
        return nil
    }

    private static func date(_ value: Any, now: Date) -> Date? {
        var date: Date?
        if let text = value as? String {
            let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            date = (try? fractional.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
            if date == nil, let seconds = Double(text) { date = when(seconds, now: now) }
        } else if let number = number(value) {
            date = when(number, now: now)
        }
        guard let date, date > now.addingTimeInterval(-60), date < now.addingTimeInterval(62 * 86_400) else { return nil }
        return date
    }

    /// A number as a time: milliseconds or seconds since 1970 when it is that large, else a wait.
    private static func when(_ number: Double, now: Date) -> Date? {
        guard number.isFinite, number >= 0 else { return nil }
        if number > 1e12 { return Date(timeIntervalSince1970: number / 1000) }
        if number > 1e9 { return Date(timeIntervalSince1970: number) }
        return now.addingTimeInterval(number)
    }
}
