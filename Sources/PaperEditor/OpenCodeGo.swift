import Foundation

/// OpenCode Go on an API key: its models, and how each is spoken to at Go's gateway
/// (`https://opencode.ai/inference/go`). A placeholder with the names the rest of the app
/// uses: the catalog and the routing are being written.
enum GoCatalog {
    /// Go's models as JSON (`[CatalogModel]`), as its gateway last listed them.
    static let catalogKey = "assistantOpenCodeGoCatalog"

    /// The models last listed, for the menu.
    static func models(_ defaults: UserDefaults = .standard) -> [CatalogModel] {
        []
    }

    /// Asks the gateway for its models (no key needed) and keeps them. Nil when it could not.
    @discardableResult
    static func refresh(defaults: UserDefaults = .standard) async -> [CatalogModel]? {
        nil
    }

    /// How a chat with a Go model on a key is spoken to: the address and dialect its API
    /// family takes, the headers Go asks of a client, and what the catalog says it can do.
    static func config(model: String, key: String?, defaults: UserDefaults = .standard) -> ChatTransport.Config {
        ChatTransport.Config(
            name: "OpenCode Go", base: URL(string: "https://opencode.ai/inference/go/openai/v1")!, key: key, model: model
        )
    }
}
