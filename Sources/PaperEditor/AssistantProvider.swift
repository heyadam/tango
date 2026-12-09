import CryptoKit
import Foundation
import PaperEngine
import PaperModel

/// Who can answer in the assistant. Each is spoken to directly on its API key
/// (`ChatTransport`), or, for the four with an agent program of their own, through that
/// program signed in on this Mac: Claude Code by the Agent SDK in the Node program
/// (`ProcessTransport`), Codex (`CodexTransport`), Antigravity (`AntigravityTransport`) and
/// OpenCode (`OpenCodeTransport`).
public enum AssistantProvider: String, CaseIterable, Identifiable, Sendable {
    case claude
    case openAI
    case gemini
    case xai
    /// OpenCode Go, a subscription at opencode.ai: one allowance across models from many
    /// makers. Through the `opencode` signed in on this Mac, or on a Go key (`GoCatalog`).
    case openCode
    /// One key for models from many makers, at openrouter.ai. The person chooses which of
    /// its hundreds the menu offers (`ModelPickerView`).
    case openRouter
    /// A server on this Mac or this network that speaks OpenAI's API: oMLX, Ollama, LM Studio.
    case local

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .claude: "Claude"
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        case .xai: "xAI"
        case .openRouter: "OpenRouter"
        case .local: "Local"
        case .openCode: "OpenCode Go"
        }
    }

    /// The account its key is saved under in `AIKeys`. Claude and OpenAI share theirs with
    /// the AI patches.
    var keyAccount: String {
        switch self {
        case .claude: AIProvider.anthropic.rawValue
        case .openAI: AIProvider.openAI.rawValue
        case .gemini: AIKeys.gemini
        case .xai: AIKeys.xai
        case .openRouter: AIKeys.openRouter
        case .local: AIKeys.local
        case .openCode: AIKeys.openCode
        }
    }

    /// Whether it can answer through an agent program signed in on this Mac, in place of an
    /// API key: Claude Code, Codex, Antigravity or OpenCode. For development on one's own Mac only:
    /// a build that is given to others answers on keys.
    var hasAccountSignIn: Bool { accountProgram != nil }

    /// The program whose sign-in on this Mac it can answer through.
    var accountProgram: String? {
        switch self {
        case .claude: "Claude Code"
        case .openAI: "Codex"
        case .gemini: "Antigravity"
        case .openCode: "OpenCode"
        case .xai, .openRouter, .local: nil
        }
    }

    /// What the account that program is signed in to is called.
    var accountName: String? {
        switch self {
        case .claude: "Claude Account"
        case .openAI: "ChatGPT Account"
        case .gemini: "Google Account"
        case .openCode: "OpenCode Account"
        case .xai, .openRouter, .local: nil
        }
    }

    /// Where a person gets a key.
    var consoleURL: URL? {
        switch self {
        case .claude: AIKeys.consoleURL(for: .anthropic)
        case .openAI: AIKeys.consoleURL(for: .openAI)
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .xai: URL(string: "https://console.x.ai")
        case .openRouter: URL(string: "https://openrouter.ai/settings/keys")
        // Go's page in the OpenCode console, where it is subscribed to and its keys made.
        case .openCode: URL(string: "https://opencode.ai/console/go")
        case .local: nil
        }
    }

    /// How it is spoken to directly in Swift (`ChatTransport`). Claude uses `.anthropic` when
    /// answering on an API key, and `ProcessTransport` (Node/Agent SDK) when using this Mac's
    /// Claude Account login. OpenCode Go speaks a different one per model (`GoCatalog.config`
    /// says which); `.completions` is only what most of its models take.
    var dialect: ChatTransport.Dialect {
        switch self {
        case .claude: .anthropic
        case .openAI, .xai: .responses
        case .gemini, .openRouter, .local, .openCode: .completions
        }
    }

    /// What to call it while waiting for its first word.
    var waitName: String { self == .local ? "the local model" : name }

    /// Where its API is. OpenCode Go's address depends on the model (`GoCatalog.config`):
    /// this is the one its Chat Completions models are at.
    func baseURL(defaults: UserDefaults = .standard) -> URL? {
        switch self {
        case .claude: URL(string: "https://api.anthropic.com/v1")
        case .openAI: URL(string: "https://api.openai.com/v1")
        case .gemini: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")
        case .xai: URL(string: "https://api.x.ai/v1")
        case .openRouter: ModelCatalog.openRouterURL
        case .local: AssistantSettings.localURL(defaults)
        case .openCode: URL(string: "https://opencode.ai/inference/go/openai/v1")
        }
    }

    /// A line to a model over direct HTTP (`ChatTransport`), for a caller that has the key and
    /// address itself (`papertool`, which reads them from its environment and options).
    public static func chatTransport(
        for model: AssistantSession.Model, base: URL? = nil, key: String?, seesPictures: Bool = true
    ) -> AssistantTransport? {
        if model.provider == .openCode {
            // Go's address and dialect follow the model, so its own config is used whole.
            var config = GoCatalog.config(model: model.rawValue, key: key)
            if let base { config.base = base }
            if !seesPictures { config.sendsPictures = false }
            return ChatTransport(config)
        }
        guard let base = base ?? model.provider.baseURL() else { return nil }
        let modelID = model.provider == .claude && model.rawValue.isEmpty ? AIRequest.claudeOpus : model.rawValue
        var config = ChatTransport.Config(
            name: model.provider == .local ? "The local model" : model.provider.name, base: base, key: key,
            model: modelID, sendsPictures: seesPictures, sendsEffort: model.provider != .local,
            sendsFast: model.provider == .openAI || model.provider == .claude, dialect: model.provider.dialect,
            sendsUsage: model.provider != .local
        )
        if model.provider == .openRouter { config.follow(AssistantSettings.openRouterModel(model.rawValue)) }
        if model.provider == .xai { config.efforts = Self.xaiEfforts(for: model.rawValue) }
        return ChatTransport(config)
    }

    /// What a line to this model was opened with that only a new line can change: whether it
    /// answers through the program signed in on this Mac or on an API key (`ChatTransport`).
    /// Updating the key value itself is picked up live by `ChatTransport.currentKey` on the next request.
    static func credentials(
        for model: AssistantSession.Model, keys: AIKeys = .shared, defaults: UserDefaults = .standard
    ) -> String? {
        guard model.provider.hasAccountSignIn else { return nil }
        return AssistantSettings.usesAccount(model.provider, defaults) ? "account" : "key"
    }

    /// The line a chat with this model talks over, as Settings chooses it (for Claude, the
    /// login on this Mac or the API key). For papertool, which wraps it to log a run.
    public static func configuredTransport(for model: AssistantSession.Model) -> AssistantTransport {
        transport(for: model)
    }

    /// The line a chat with this model talks over.
    static func transport(
        for model: AssistantSession.Model, keys: AIKeys = .shared, defaults: UserDefaults = .standard
    ) -> AssistantTransport {
        let provider = model.provider
        let key = keys.key(account: provider.keyAccount)
        switch provider {
        case .claude:
            guard AssistantSettings.claudeUsesKey(defaults) else { return ProcessTransport() }
            let problem = key == nil
                ? "Add a Claude API key in Settings (Command-comma), or choose to use this Mac's Claude login there. Then send your message again."
                : nil
            let base = provider.baseURL(defaults: defaults) ?? URL(string: "https://api.anthropic.com/v1")!
            let modelID = model.rawValue.isEmpty ? AIRequest.claudeOpus : model.rawValue
            let keyFor = { keys.key(account: AssistantProvider.claude.keyAccount) }
            let transport = ChatTransport(
                ChatTransport.Config(
                    name: "Claude", base: base, key: keyFor(), model: modelID,
                    sendsPictures: true, sendsEffort: true, sendsFast: true, dialect: .anthropic
                ),
                problem: problem
            )
            transport.currentKey = keyFor
            return transport
        case .openAI where AssistantSettings.usesAccount(.openAI, defaults):
            return CodexTransport()
        case .gemini where AssistantSettings.usesAccount(.gemini, defaults):
            return AntigravityTransport()
        case .openCode:
            guard AssistantSettings.openCodeUsesKey(defaults) else { return OpenCodeTransport() }
            let problem = key == nil
                ? "Add an OpenCode Go API key in Settings (Command-comma), or choose to use this Mac's OpenCode login there. Then send your message again."
                : nil
            let keyFor = { keys.key(account: AssistantProvider.openCode.keyAccount) }
            let transport = ChatTransport(GoCatalog.config(model: model.rawValue, key: keyFor(), defaults: defaults), problem: problem)
            transport.currentKey = keyFor
            return transport
        case .openAI, .gemini, .xai, .openRouter, .local:
            var problem: String?
            if provider != .local, key == nil {
                let article = provider == .openAI || provider == .xai ? "an" : "a"
                problem = "Add \(article) \(provider.name) API key in Settings (Command-comma), then send your message again."
            }
            let base = provider.baseURL(defaults: defaults)
            if base == nil { problem = "The local server's address in Settings (Command-comma) is not one that can be reached." }
            // A key taken from oMLX goes to oMLX only.
            let keyFor = { provider == .local ? AssistantSettings.localKey(for: base, keys: keys, defaults: defaults) : keys.key(account: provider.keyAccount) }
            var config = ChatTransport.Config(
                name: provider == .local ? "The local model" : provider.name,
                base: base ?? URL(string: "http://localhost")!, key: keyFor(), model: model.rawValue,
                sendsPictures: provider != .local || AssistantSettings.localSeesPictures(defaults),
                sendsEffort: provider != .local, sendsFast: provider == .openAI, dialect: provider.dialect,
                sendsUsage: provider != .local
            )
            if provider == .openRouter { config.follow(AssistantSettings.openRouterModel(model.rawValue, defaults)) }
            if provider == .xai { config.efforts = Self.xaiEfforts(for: model.rawValue) }
            let transport = ChatTransport(config, problem: problem)
            transport.currentKey = keyFor
            return transport
        }
    }

    static func xaiEfforts(for modelID: String) -> [String] {
        let id = modelID.lowercased()
        let matches = { (prefix: String) in id == prefix || id.hasPrefix(prefix + "-") }
        if matches("grok-4.7") || matches("grok-4.6") { return ["low", "medium", "high", "xhigh"] }
        if matches("grok-4.5") { return ["low", "medium", "high"] }
        // Clamp grok-4.3 and any unknown ID (e.g., typed in papertool) to the lowest common levels.
        return ["low", "medium"]
    }
}

extension ChatTransport.Config {
    /// What OpenRouter said of a model when it was chosen: one it says cannot see is not sent
    /// pictures, one that does not think is not given a level, one that cannot call tools is
    /// not sent them, and one that names its levels gets the nearest. A model never described
    /// (named on the command line) is assumed able.
    mutating func follow(_ model: CatalogModel?) {
        guard let model else { return }
        if model.vision == false { sendsPictures = false }
        if model.reasoning == false { sendsEffort = false }
        if model.tools == false { sendsTools = false }
        efforts = model.efforts
    }
}

/// What the assistant keeps in the defaults.
enum AssistantSettings {
    /// Whether Claude answers on the saved API key and not on this Mac's Claude login.
    static let claudeUsesKeyKey = "assistantClaudeUsesKey"
    /// Whether OpenAI's models answer through the Codex signed in on this Mac, and Gemini's
    /// through Antigravity, and not on their API keys. Off unless chosen, where Claude's
    /// login is on unless a key is chosen: that is what each did before there was a choice.
    static let openAIUsesAccountKey = "assistantOpenAIUsesAccount"
    static let geminiUsesAccountKey = "assistantGeminiUsesAccount"
    /// Whether OpenCode Go answers through the `opencode` signed in on this Mac and not on the
    /// saved Go key. Off unless chosen, as Codex's and Antigravity's: nothing runs `opencode`
    /// on a Mac whose person has not asked for it.
    static let openCodeUsesAccountKey = "assistantOpenCodeUsesAccount"
    /// The models the Codex and the Antigravity on this Mac last listed, one per line, so the
    /// menu offers what the account can use.
    static let codexModelsKey = "assistantCodexModels"
    static let antigravityModelsKey = "assistantAntigravityModels"
    static let localURLKey = "assistantLocalURL"
    static let localSeesPicturesKey = "assistantLocalSeesPictures"
    /// Whether local models get the full instructions; off, they get the compact ones,
    /// which they read much sooner.
    static let localFullPromptKey = "assistantLocalFullPrompt"
    /// The models the local server listed when it was last asked, so the menu has them
    /// without asking again.
    static let localModelsKey = "assistantLocalModels"
    /// The local server's models the person took out of the menu, one per line. A model the
    /// server lists later is in the menu until taken out.
    static let localHiddenModelsKey = "assistantLocalHiddenModels"
    /// The OpenRouter models the menu offers, as JSON (`[CatalogModel]`), with what OpenRouter
    /// said of each when it was chosen.
    static let openRouterModelsKey = "assistantOpenRouterModels"
    /// The model the last chat was given, as `Model.id`.
    static let modelKey = "assistantModel"
    /// Up to three recently chosen models, newline-separated `Model.id`s, newest first.
    static let recentModelsKey = "assistantRecentModels"
    /// Whether answers are asked for fast, and whether the assistant may hand work to
    /// agents of its own. Both cost more, and both are remembered.
    static let fastKey = "assistantFast"
    static let agentsKey = "assistantAgents"
    /// Whether the person has been told once that these cost more.
    static let costSaidKey = "assistantCostSaid"

    static func fast(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: fastKey) }
    static func agents(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: agentsKey) }

    /// Servers people run, and where each listens: oMLX where its own settings say, the
    /// others where they listen unless told otherwise.
    static var localPresets: [(name: String, url: String)] {
        [
            ("oMLX", OMLXSettings.read()?.url ?? OMLXSettings.standardURL),
            ("Ollama", "http://localhost:11434/v1"),
            ("LM Studio", "http://localhost:1234/v1"),
        ]
    }

    /// The address a local key was taken from oMLX for. While set, the key goes to that
    /// server only; a key typed in goes to whichever server is set, and clears it.
    static let localKeyServerKey = "assistantLocalKeyServer"

    /// The local key to send to a server: none when it was taken for another.
    static func localKey(for base: URL?, keys: AIKeys = .shared, defaults: UserDefaults = .standard) -> String? {
        guard let key = keys.key(account: AIKeys.local) else { return nil }
        if let scope = defaults.string(forKey: localKeyServerKey), !scope.isEmpty, !sameServer(url(from: scope), base) { return nil }
        return key
    }

    /// Whether an address is a server on this Mac.
    static func isOnThisMac(_ url: URL?) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url?.host?.lowercased() ?? "")
    }

    /// The preset an address is, counting localhost and 127.0.0.1 as the same Mac.
    static func preset(for address: String) -> String? {
        guard let url = url(from: address) else { return nil }
        return localPresets.first { sameServer(Self.url(from: $0.url), url) }?.name
    }

    static func sameServer(_ a: URL?, _ b: URL?) -> Bool {
        func loopback(_ host: String?) -> String? {
            ["localhost", "127.0.0.1", "::1"].contains(host?.lowercased() ?? "") ? "localhost" : host?.lowercased()
        }
        guard let a, let b else { return false }
        return a.scheme == b.scheme && loopback(a.host) == loopback(b.host) && a.port == b.port && a.path == b.path
    }

    static func claudeUsesKey(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: claudeUsesKeyKey)
    }

    static func openCodeUsesKey(_ defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: openCodeUsesAccountKey)
    }

    /// Whether a provider answers through the program signed in on this Mac.
    static func usesAccount(_ provider: AssistantProvider, _ defaults: UserDefaults = .standard) -> Bool {
        switch provider {
        case .claude: !claudeUsesKey(defaults)
        case .openAI: defaults.bool(forKey: openAIUsesAccountKey)
        case .gemini: defaults.bool(forKey: geminiUsesAccountKey)
        case .openCode: !openCodeUsesKey(defaults)
        case .xai, .openRouter, .local: false
        }
    }

    /// The providers answering through a program's sign-in: what Settings warns about.
    static func accountProviders(_ defaults: UserDefaults = .standard) -> [AssistantProvider] {
        AssistantProvider.allCases.filter { usesAccount($0, defaults) }
    }

    /// The models a provider's program listed for its account, when it has been asked.
    static func accountModels(_ provider: AssistantProvider, _ defaults: UserDefaults = .standard) -> [String] {
        switch provider {
        case .openAI: models(in: defaults.string(forKey: codexModelsKey) ?? "")
        case .gemini: models(in: defaults.string(forKey: antigravityModelsKey) ?? "")
        case .openCode: models(in: defaults.string(forKey: OpenCodeTransport.modelsKey) ?? "")
        default: []
        }
    }

    static func localCompact(_ defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: localFullPromptKey)
    }

    static func localSeesPictures(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: localSeesPicturesKey)
    }

    /// Kept as lines of text, so a view can follow them with `AppStorage`.
    static func localModels(_ defaults: UserDefaults = .standard) -> [String] {
        models(in: defaults.string(forKey: localModelsKey) ?? "")
    }

    static func models(in lines: String) -> [String] {
        lines.split(separator: "\n").map(String.init)
    }

    /// The local models the menu offers: those listed, less those taken out.
    static func shownLocalModels(listed: String, hidden: String) -> [String] {
        let hidden = Set(models(in: hidden))
        return models(in: listed).filter { !hidden.contains($0) }
    }

    static func shownLocalModels(_ defaults: UserDefaults = .standard) -> [String] {
        shownLocalModels(listed: defaults.string(forKey: localModelsKey) ?? "", hidden: defaults.string(forKey: localHiddenModelsKey) ?? "")
    }

    static func openRouterModels(_ defaults: UserDefaults = .standard) -> [CatalogModel] {
        catalog(in: defaults.string(forKey: openRouterModelsKey) ?? "")
    }

    static func openRouterModel(_ id: String, _ defaults: UserDefaults = .standard) -> CatalogModel? {
        openRouterModels(defaults).first { $0.id == id }
    }

    /// Chosen models kept as text, so a view can follow them with `AppStorage`.
    static func catalog(in text: String) -> [CatalogModel] {
        (try? JSONDecoder().decode([CatalogModel].self, from: Data(text.utf8))) ?? []
    }

    static func text(of catalog: [CatalogModel]) -> String {
        (try? JSONEncoder().encode(catalog)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    /// The local server's address, when what was typed is an http(s) address with a host.
    static func localURL(_ defaults: UserDefaults = .standard) -> URL? {
        url(from: defaults.string(forKey: localURLKey) ?? localPresets[0].url)
    }

    static func url(from text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        // An address with no path is the server itself: its API is under /v1.
        return url.path.isEmpty ? url.appendingPathComponent("v1") : url
    }

    /// The model a new chat starts with: the last one chosen, or Opus. An OpenRouter or local
    /// model since taken out of the menu gives way to the first its provider still offers, so
    /// a chat never starts on a model the person removed (and on none of what was said of it).
    /// Likewise an OpenAI or Gemini model only its program listed, once that provider is back
    /// on a key, or a built-in id its program did not list while on an account (`offered`).
    static func model(_ defaults: UserDefaults = .standard) -> AssistantSession.Model {
        let remembered = defaults.string(forKey: modelKey).flatMap(AssistantSession.Model.init(stored:)) ?? .opus
        return offered(remembered, defaults)
    }

    /// The model itself while its provider's menu still offers it, otherwise the first that
    /// menu offers, or Opus. Claude's are always offered. OpenAI and Gemini on an account whose
    /// program has not listed its models yet keep any id: the menu shows the built-in ones
    /// only until the program says which the account may use. OpenCode Go keeps any id while
    /// the list its way of answering offers is still empty (not probed, or the catalog not
    /// fetched yet), so a remembered model does not turn into Opus.
    static func offered(_ model: AssistantSession.Model, _ defaults: UserDefaults = .standard) -> AssistantSession.Model {
        switch model.provider {
        case .claude:
            return model
        case .openAI, .gemini:
            if usesAccount(model.provider, defaults), accountModels(model.provider, defaults).isEmpty { return model }
        case .openCode:
            let listed = usesAccount(.openCode, defaults)
                ? accountModels(.openCode, defaults)
                : GoCatalog.models(defaults).map(\.id)
            if listed.isEmpty { return model }
        case .xai, .openRouter, .local:
            break
        }
        let offered = AssistantSession.Model.models(for: model.provider, defaults: defaults)
        return offered.contains(model) ? model : offered.first ?? .opus
    }

    /// Whether the model takes a thinking level: not a local one, nor one OpenRouter's or
    /// Go's catalog says does not think.
    static func thinks(
        _ model: AssistantSession.Model, openRouterModels: [CatalogModel], goModels: [CatalogModel]? = nil
    ) -> Bool {
        switch model.provider {
        case .local: false
        case .openRouter: openRouterModels.first { $0.id == model.rawValue }?.reasoning != false
        case .openCode: (goModels ?? GoCatalog.models()).first { $0.id == model.rawValue }?.reasoning != false
        default: true
        }
    }

    static func remember(_ model: AssistantSession.Model, in defaults: UserDefaults = .standard) {
        defaults.set(model.id, forKey: modelKey)
        recordRecent(model, in: defaults)
    }

    static func recentModels(in lines: String) -> [AssistantSession.Model] {
        models(in: lines).compactMap(AssistantSession.Model.init(stored:))
    }

    static func recentModels(_ defaults: UserDefaults = .standard) -> [AssistantSession.Model] {
        recentModels(in: defaults.string(forKey: recentModelsKey) ?? "")
    }

    static func recordRecent(_ model: AssistantSession.Model, in defaults: UserDefaults = .standard, limit: Int = 3) {
        var list = recentModels(defaults).filter { $0 != model }
        list.insert(model, at: 0)
        if list.count > limit { list = Array(list.prefix(limit)) }
        defaults.set(list.map(\.id).joined(separator: "\n"), forKey: recentModelsKey)
    }

    /// Whether a provider exposes a Fast Mode tier here (Claude and OpenAI).
    static func supportsFast(_ provider: AssistantProvider) -> Bool {
        provider == .claude || provider == .openAI
    }
}

extension AssistantSession {
    /// A model that can answer: a provider and the id it knows the model by. Update the
    /// lists here when a new generation ships.
    public struct Model: Hashable, Identifiable, Sendable {
        public var provider: AssistantProvider
        /// The id sent to the provider. Empty is Claude's own default.
        public var rawValue: String

        public init(_ provider: AssistantProvider, _ id: String) {
            self.provider = provider
            rawValue = id
        }

        /// Whatever the signed-in Claude account uses when no model is named.
        public static let standard = Model(.claude, "")
        public static let fable = Model(.claude, "claude-fable-5-2")
        /// Fable is offered to the assistant only; the others are Generate Text's ids.
        public static let opus = Model(.claude, AIRequest.claudeOpus)
        public static let sonnet = Model(.claude, AIRequest.claudeSonnet)
        public static let haiku = Model(.claude, AIRequest.claudeHaiku)

        /// The Claude models on offer.
        public static let allCases: [Model] = [.standard, .fable, .opus, .sonnet, .haiku]
        /// OpenAI's are the ones the Generate Text patch offers.
        public static let openAI: [Model] = AIRequest.openAITextModels.map { Model(.openAI, $0) }
        public static let gemini: [Model] = ["gemini-4-argon", "gemini-3.8-flash", "gemini-3.1-flash-lite"]
            .map { Model(.gemini, $0) }
        public static let xai: [Model] = ["grok-4.7", "grok-4.6", "grok-4.5", "grok-4.3"].map { Model(.xai, $0) }

        /// What the menu lists for a provider. A local server's are the ones it last listed.
        static func models(for provider: AssistantProvider, defaults: UserDefaults = .standard) -> [Model] {
            switch provider {
            case .claude:
                return allCases
            case .openAI, .gemini:
                // On an account, what its program said the account may use, once it has.
                let listed = AssistantSettings.usesAccount(provider, defaults) ? AssistantSettings.accountModels(provider, defaults) : []
                if !listed.isEmpty { return listed.map { Model(provider, $0) } }
                return provider == .openAI ? openAI : gemini
            case .xai:
                return xai
            case .openRouter:
                return AssistantSettings.openRouterModels(defaults).map { Model(.openRouter, $0.id) }
            case .local:
                return models(listed: AssistantSettings.shownLocalModels(defaults))
            case .openCode:
                return openCode(defaults)
            }
        }

        /// OpenCode Go's: on the login, what this Mac's `opencode` listed, or Go's catalog
        /// until it has (so the menu is not empty before the first probe); on a key, the catalog.
        static func openCode(_ defaults: UserDefaults = .standard) -> [Model] {
            // The key's list: only the models `ChatTransport` can reach on a key.
            let catalog = GoCatalog.keyModels(defaults).map(\.id)
            guard AssistantSettings.usesAccount(.openCode, defaults) else { return catalog.map { Model(.openCode, $0) } }
            let listed = AssistantSettings.accountModels(.openCode, defaults)
            return (listed.isEmpty ? catalog : listed).map { Model(.openCode, $0) }
        }

        static func models(listed ids: [String]) -> [Model] { ids.map { Model(.local, $0) } }

        public var id: String { "\(provider.rawValue):\(rawValue)" }

        public var title: String {
            // OpenRouter's ids carry their maker (`z-ai/glm-5.4`); the menu shows its name.
            if provider == .openRouter {
                return AssistantSettings.openRouterModel(rawValue)?.name ?? CatalogModel.shortName(of: rawValue)
            }
            // Go's ids are its own (`kimi-k3`); its catalog names them.
            if provider == .openCode {
                return GoCatalog.models().first { $0.id == rawValue }?.name ?? rawValue
            }
            guard provider == .claude else { return rawValue }
            return self == .standard ? "Default" : Self.name(of: rawValue)
        }

        /// A model as the command line names it: `fable`, `opus`, `sonnet` or `haiku` for
        /// Claude's, and `openai:<id>`, `gemini:<id>`, `xai:<id>`, `openrouter:<id>`,
        /// `opencode:<id>` or `local:<id>` for anyone else's.
        public init?(named name: String) {
            if let colon = name.firstIndex(of: ":") {
                let id = String(name[name.index(after: colon)...])
                guard !id.isEmpty else { return nil }
                switch name[..<colon].lowercased() {
                case "claude", "anthropic":
                    guard let match = Model(named: id) ?? Self.allCases.first(where: { $0.rawValue == id }) else { return nil }
                    self = match
                case "openai": self = Model(.openAI, id)
                case "gemini", "google": self = Model(.gemini, id)
                case "xai", "grok": self = Model(.xai, id)
                case "openrouter": self = Model(.openRouter, id)
                case "local": self = Model(.local, id)
                case "opencode", "opencode-go": self = Model(.openCode, id)
                default: return nil
                }
                return
            }
            guard let match = Self.allCases.first(where: { $0 != .standard && $0.rawValue.contains("-\(name.lowercased())-") }) else {
                return nil
            }
            self = match
        }

        /// A model from its `id`, as the defaults keep it.
        init?(stored: String) {
            guard let colon = stored.firstIndex(of: ":"),
                  let provider = AssistantProvider(rawValue: String(stored[..<colon])) else { return nil }
            let id = String(stored[stored.index(after: colon)...])
            guard provider == .claude || !id.isEmpty else { return nil }
            self.init(provider, id)
        }

        /// A model id as people say it: `claude-opus-5-5` is "Opus 5.5". Other providers'
        /// ids are shown as they are.
        public static func name(of id: String) -> String {
            guard id.lowercased().hasPrefix("claude") else { return id }
            var parts = id.lowercased().split(whereSeparator: { $0 == "-" || $0 == "[" }).map(String.init)
            if parts.first == "claude" { parts.removeFirst() }
            let words = parts.prefix { Int($0) == nil }.map(\.capitalized)
            // Version numbers are short; a long run of digits is a release date.
            let version = parts.dropFirst(words.count).prefix { Int($0) != nil && $0.count <= 2 }
            guard !words.isEmpty else { return id }
            return (words + (version.isEmpty ? [] : [version.joined(separator: ".")])).joined(separator: " ")
        }
    }
}

/// What oMLX keeps in `~/.omlx/settings.json` that a client needs: where it listens (its
/// menu bar app lets a person change the port, so 8000 is only where it starts) and the key
/// it asks for.
struct OMLXSettings: Equatable {
    static let standardURL = "http://localhost:8000/v1"

    var url: String
    var key: String?

    static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> OMLXSettings? {
        let file = home.appending(path: ".omlx/settings.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return parse(data)
    }

    static func parse(_ data: Data) -> OMLXSettings? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let server = root["server"] as? [String: Any] ?? [:]
        let port = (server["port"] as? NSNumber)?.doubleValue.whole ?? 8000
        guard (1...65535).contains(port) else { return nil }
        // A server listening everywhere is reached here on this Mac.
        var host = server["host"] as? String ?? "127.0.0.1"
        if ["", "0.0.0.0", "::"].contains(host) { host = "127.0.0.1" }
        if host.contains(":") { host = "[\(host)]" }
        let auth = root["auth"] as? [String: Any] ?? [:]
        let key = (auth["api_key"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return OMLXSettings(url: "http://\(host):\(port)/v1", key: key)
    }
}
