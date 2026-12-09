import Foundation

/// OpenCode Go through the `opencode` program signed in on this Mac (`opencode acp`), in place
/// of a key. A placeholder with the names the rest of the app uses: the line itself is being
/// written.
public final class OpenCodeTransport: AssistantTransport {
    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?

    static let notFound = "OpenCode's `opencode` was not found on this Mac. Install it from opencode.ai, then try again."
    static let signedOut = "OpenCode is not signed in on this Mac."
    static let noSubscription = "This Mac's OpenCode account has no OpenCode Go subscription."
    /// The Go models this Mac's `opencode` last listed, one per line, without their
    /// `opencode-go/` prefix (`kimi-k3`), for the menu.
    static let modelsKey = "assistantOpenCodeModels"
    /// When they were last listed by a probe that found it ready (a `Date`'s seconds).
    static let refreshedKey = "assistantOpenCodeModelsRefreshed"

    /// How asking this Mac's `opencode` went: ready to answer on Go, not signed in, signed in
    /// to an account without Go, not installed, or failed some other way (which says nothing
    /// about the sign-in).
    enum Check: Equatable {
        case ready, signedOut, noSubscription, missing, failed
    }

    public init() {}

    public func start(progress: @escaping (String) -> Void) async throws {
        throw AssistantSetupError(message: "OpenCode's sign-in is not available in this build yet.")
    }

    public func send(_ message: [String: Any]) {}

    public func stop() {}

    /// Asks this Mac's `opencode` whether it can answer on Go, keeping the models it offers
    /// for the menu (`modelsKey`). Nothing is sent to a model.
    static func check(defaults: UserDefaults = .standard) async -> Check {
        .failed
    }
}
