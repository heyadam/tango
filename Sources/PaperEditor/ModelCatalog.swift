import Foundation
import PaperModel

/// One model a server offers, as much as its `models` endpoint says about it. OpenRouter says
/// a lot (name, maker, context, price, whether it calls tools or sees pictures); a local
/// server such as oMLX, Ollama or LM Studio often says only the id, so every detail but the
/// id is optional, and nil means "not said", never "no".
struct CatalogModel: Codable, Hashable, Identifiable, Sendable {
    var id: String
    /// The name to show, without the maker: "GLM 5.4" for OpenRouter's "Z.ai: GLM 5.4".
    var name: String
    /// Who made it: "Z.ai", or the part of the id before its slash.
    var maker: String?
    var summary: String?
    var contextLength: Int?
    /// Dollars per million tokens read and written. Nil when not said; zero is free.
    var inputPrice: Double?
    var outputPrice: Double?
    /// Whether it can call tools, which the agent cannot work without.
    var tools: Bool?
    /// Whether it is shown pictures.
    var vision: Bool?
    /// Whether it takes a thinking level.
    var reasoning: Bool?
    /// The thinking levels it takes, when it says (OpenRouter's `reasoning.supported_efforts`).
    var efforts: [String]?
    var created: Date?
    /// Which API the model is spoken to over, in the words of the server that listed it, when
    /// it serves several behind one key: OpenCode Go's `chat-completions`, `responses` or
    /// `messages`. Nil for a server with only one.
    var api: String?

    init(
        id: String, name: String? = nil, maker: String? = nil, summary: String? = nil, contextLength: Int? = nil,
        inputPrice: Double? = nil, outputPrice: Double? = nil, tools: Bool? = nil, vision: Bool? = nil,
        reasoning: Bool? = nil, efforts: [String]? = nil, created: Date? = nil, api: String? = nil
    ) {
        self.id = id
        self.name = name ?? Self.shortName(of: id)
        self.maker = maker ?? Self.maker(of: id)
        self.summary = summary
        self.contextLength = contextLength
        self.inputPrice = inputPrice
        self.outputPrice = outputPrice
        self.tools = tools
        self.vision = vision
        self.reasoning = reasoning
        self.efforts = efforts
        self.created = created
        self.api = api
    }

    var isFree: Bool { inputPrice == 0 && outputPrice == 0 }

    /// The id without its maker: `qwen3-32b` for `qwen/qwen3-32b`.
    static func shortName(of id: String) -> String {
        guard let slash = id.lastIndex(of: "/") else { return id }
        let rest = id[id.index(after: slash)...]
        return rest.isEmpty ? id : String(rest)
    }

    /// The maker an id names before its slash, with OpenRouter's `~` for "latest" taken off.
    static func maker(of id: String) -> String? {
        guard let slash = id.firstIndex(of: "/") else { return nil }
        let maker = id[..<slash].trimmingCharacters(in: CharacterSet(charactersIn: "~"))
        return maker.isEmpty ? nil : maker
    }
}

/// Reading a `models` answer, and finding and ordering what it lists.
enum ModelCatalog {
    /// Where OpenRouter lists its models. It needs no key.
    static let openRouterURL = URL(string: "https://openrouter.ai/api/v1")!

    /// The models in a `models` answer: OpenAI's shape (`data: [{id}]`), Ollama's
    /// (`models: [{name}]`), and the details OpenRouter, vLLM and LM Studio add to it.
    /// Nil when the answer is not a list of models at all (a page from a proxy, say), which is
    /// not the same as a server with none: the list kept from before is not replaced by it.
    static func parse(_ data: Data) -> [CatalogModel]? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["data"] as? [[String: Any]] ?? object["models"] as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return list.compactMap { entry -> CatalogModel? in
            guard let id = entry["id"] as? String ?? entry["name"] as? String, !id.isEmpty,
                  seen.insert(id).inserted else { return nil }
            return model(id: id, entry)
        }
    }

    private static func model(id: String, _ entry: [String: Any]) -> CatalogModel {
        var name: String?
        var maker: String?
        // OpenRouter names a model "Maker: Name"; the maker is shown apart from it.
        if let full = (entry["name"] as? String).flatMap({ $0 == id ? nil : $0 }) {
            if let colon = full.range(of: ": ") {
                maker = String(full[..<colon.lowerBound])
                name = String(full[colon.upperBound...])
            } else {
                name = full
            }
        }
        if maker == nil { maker = (entry["owned_by"] as? String).flatMap(usefulOwner) }

        let architecture = entry["architecture"] as? [String: Any]
        let inputs = architecture?["input_modalities"] as? [String]
            ?? (entry["capabilities"] as? [String]).map { $0.contains("vision") ? ["text", "image"] : ["text"] }
        let parameters = entry["supported_parameters"] as? [String]
        let pricing = entry["pricing"] as? [String: Any]

        let context = number(entry["context_length"]) ?? number(entry["max_model_len"])
            ?? number((entry["top_provider"] as? [String: Any])?["context_length"])
            ?? number(entry["max_context_length"])
        return CatalogModel(
            id: id, name: name, maker: maker,
            summary: (entry["description"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            contextLength: context.flatMap { $0 > 0 ? $0.whole : nil },
            inputPrice: perMillion(pricing?["prompt"]),
            outputPrice: perMillion(pricing?["completion"]),
            tools: parameters.map { $0.contains("tools") },
            vision: inputs.map { $0.contains("image") },
            reasoning: parameters.map { $0.contains("reasoning") || $0.contains("reasoning_effort") },
            efforts: ((entry["reasoning"] as? [String: Any])?["supported_efforts"] as? [String]).flatMap { $0.isEmpty ? nil : $0 },
            created: number(entry["created"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        )
    }

    /// An owner worth showing: servers that list everything as theirs say nothing by it.
    private static func usefulOwner(_ owner: String) -> String? {
        ["", "system", "organization_owner", "library", "omlx", "user", "vllm", "llamacpp"].contains(owner.lowercased()) ? nil : owner
    }

    private static func number(_ value: Any?) -> Double? {
        let double = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return double.flatMap { $0.isFinite ? $0 : nil }
    }

    /// A price per token as dollars per million. OpenRouter's router models price at -1:
    /// "it depends", which is not said here.
    private static func perMillion(_ value: Any?) -> Double? {
        guard let perToken = number(value), perToken >= 0 else { return nil }
        return (perToken * 1_000_000).clampedFinite
    }

    // MARK: Finding

    enum Order: String, CaseIterable, Identifiable {
        case newest, name, price, context
        var id: String { rawValue }
        var title: String {
            switch self {
            case .newest: "Newest"
            case .name: "Name"
            case .price: "Price"
            case .context: "Context"
            }
        }
    }

    struct Filter: Equatable {
        var text = ""
        var maker: String?
        var toolsOnly = false
        var visionOnly = false
        var freeOnly = false
        var chosenOnly = false
    }

    /// The models that match, in order. Every word typed must appear in the name, id or maker.
    /// A detail a server did not say does not hide a model: only a "no" does.
    static func find(
        in models: [CatalogModel], filter: Filter, order: Order, chosen: Set<String> = []
    ) -> [CatalogModel] {
        let words = filter.text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let matching = models.filter { model in
            if filter.chosenOnly, !chosen.contains(model.id) { return false }
            if filter.toolsOnly, model.tools == false { return false }
            if filter.visionOnly, model.vision == false { return false }
            if filter.freeOnly, !model.isFree { return false }
            if let maker = filter.maker, model.maker != maker { return false }
            let haystack = "\(model.name) \(model.id) \(model.maker ?? "")".lowercased()
            return words.allSatisfy(haystack.contains)
        }
        return sorted(matching, by: order)
    }

    static func sorted(_ models: [CatalogModel], by order: Order) -> [CatalogModel] {
        switch order {
        case .newest:
            // The server's own order breaks ties, and is all there is when no dates are given.
            models.enumerated().sorted { a, b in
                let (x, y) = (a.element.created ?? .distantPast, b.element.created ?? .distantPast)
                return x != y ? x > y : a.offset < b.offset
            }.map(\.element)
        case .name:
            models.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .price:
            // Cheapest first, by what a turn of the agent mostly pays for: reading.
            models.sorted { ($0.inputPrice ?? .infinity, $0.outputPrice ?? .infinity, $0.name) < ($1.inputPrice ?? .infinity, $1.outputPrice ?? .infinity, $1.name) }
        case .context:
            models.sorted { ($0.contextLength ?? 0, $1.name) > ($1.contextLength ?? 0, $0.name) }
        }
    }

    /// The makers that have models, most models first.
    static func makers(in models: [CatalogModel]) -> [String] {
        let counts = Dictionary(grouping: models.compactMap(\.maker), by: { $0 }).mapValues(\.count)
        return counts.keys.sorted { (counts[$0]!, $1) > (counts[$1]!, $0) }
    }

    // MARK: Words

    /// "128K", "1M": a context length as model pages give it.
    static func context(_ tokens: Int?) -> String? {
        guard let tokens, tokens > 0 else { return nil }
        if tokens >= 1_000_000 {
            // Some count a million as 2^20 tokens, some as 10^6.
            let millions = tokens % 1_048_576 == 0 ? Double(tokens / 1_048_576) : Double(tokens) / 1_000_000
            return "\(millions.formatted(.number.precision(.fractionLength(0...1))))M"
        }
        if tokens >= 1000 { return "\((Double(tokens) / 1000).rounded().formatted(.number.precision(.fractionLength(0))))K" }
        return "\(tokens)"
    }

    /// "$1.40 / $4.40", "Free": what a million tokens in and out cost.
    static func price(_ model: CatalogModel, locale: Locale = .current) -> String? {
        if model.isFree { return "Free" }
        guard let input = model.inputPrice, let output = model.outputPrice else { return nil }
        return "\(dollars(input, locale: locale)) / \(dollars(output, locale: locale))"
    }

    static func dollars(_ value: Double, locale: Locale = .current) -> String {
        value.formatted(.currency(code: "USD").locale(locale).precision(.fractionLength(value < 0.1 && value > 0 ? 3 : 2)))
    }
}
