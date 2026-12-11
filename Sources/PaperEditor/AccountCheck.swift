import Foundation

/// What a provider on an account was found to be on this Mac, asked of its own program:
/// Claude Code (`claude auth status`), Codex (`codex login status`), Antigravity (a session
/// opened) or OpenCode (`OpenCodeTransport.check`). Welcome reads only whether it is ready; Settings shows the rest, with the step
/// that fixes it (`fix`).
enum AccountCheck: Equatable, Sendable {
    case signedIn
    /// agy opened a session (or opencode was found ready) within the last hour and can still
    /// be found. It is not asked again, since agy keeps every session it opens, so it may have
    /// signed out since: Settings says "Ready", not "Signed in". The chat forgets the hour
    /// when agy refuses.
    case readyRecently
    /// Its program is there and says it is signed out.
    case signedOut(AssistantProvider)
    /// Codex is signed in, but not with ChatGPT (an API key, an access token), which the
    /// agent does not answer on.
    case otherLogin(AssistantProvider)
    /// OpenCode is signed in, but its account has no OpenCode Go subscription, which is what
    /// the agent answers on.
    case noSubscription(AssistantProvider)
    /// Its program is not on this Mac: Claude Code, Codex or Antigravity's `agy`.
    case missing(AssistantProvider)
    /// Node.js is not on this Mac, which the Claude agent runs on.
    case missingNode
    /// Its program did not say, so nothing is said of the sign-in: it took too long
    /// (`timedOut`, which checking again may clear), or it failed or answered in words not
    /// known here, which it will likely do again.
    case unknown(AssistantProvider, timedOut: Bool)

    var isReady: Bool { self == .signedIn || self == .readyRecently }

    /// What the header says beside the provider's name; nil when the problem row says it.
    var status: ProviderStatus? {
        switch self {
        case .signedIn: .ready("Signed in")
        case .readyRecently: .ready("Ready")
        default: nil
        }
    }

    /// What is wrong and the step that fixes it; nil while it is ready.
    var fix: AccountFix? {
        switch self {
        case .signedIn, .readyRecently:
            return nil
        case let .signedOut(provider):
            guard provider.hasAccountSignIn else { return nil }
            let account = switch provider {
            case .openAI: "ChatGPT account"
            case .gemini: "Google account"
            case .openCode: "OpenCode account"
            default: "Claude account"
            }
            return AccountFix(
                title: "\(Self.program(provider)) isn't signed in",
                detail: "Sign in with your \(account) in Terminal and your browser, then come back to Tango.",
                signIn: provider
            )
        case let .otherLogin(provider):
            guard provider.hasAccountSignIn else { return nil }
            return AccountFix(
                title: "\(Self.program(provider)) isn't signed in with ChatGPT",
                detail: "The agent answers on your ChatGPT account. Sign in with it, or choose API Key above.",
                signIn: provider
            )
        case let .noSubscription(provider):
            return AccountFix(
                title: "\(Self.program(provider)) has no Go subscription",
                detail: "The agent answers on OpenCode Go. Subscribe with the account OpenCode is signed in to, or choose API Key above.",
                link: ("Subscribe to OpenCode Go", URL(string: "https://opencode.ai/go")!)
            )
        case .missing(.openCode):
            return AccountFix(
                title: "OpenCode not found",
                detail: "Install it in Terminal (or with npm install -g @opencode/cli), then sign in.",
                command: "curl -fsSL https://opencode.ai/v2/install | bash"
            )
        case .missing(.claude):
            return AccountFix(title: "Claude Code not found", detail: "Install it in Terminal, then sign in.", command: "curl -fsSL https://claude.ai/install.sh | bash")
        case .missing(.openAI):
            return AccountFix(title: "Codex not found", detail: "Install it in Terminal, then sign in.", command: "npm install -g @openai/codex")
        case let .missing(provider):
            guard provider.hasAccountSignIn else { return nil }
            return AccountFix(title: "\(Self.program(provider)) not found", detail: "Install it in Terminal, then sign in.", command: "curl -fsSL https://antigravity.google/cli/install.sh | bash")
        case .missingNode:
            return AccountFix(title: "Node.js not found", detail: "The agent runs on Node.js 18 or later.", link: ("Download Node.js", URL(string: "https://nodejs.org")!))
        case let .unknown(provider, timedOut: true):
            guard provider.hasAccountSignIn else { return nil }
            return AccountFix(title: "Couldn't check \(Self.program(provider))", detail: "It didn't answer in time. Check again in a moment.")
        case let .unknown(provider, timedOut: false):
            guard provider.hasAccountSignIn else { return nil }
            return AccountFix(
                title: "Couldn't check \(Self.program(provider))",
                detail: "It didn't say whether it's signed in. Run this in Terminal to see what's wrong.",
                command: AssistantSession.statusCommand(for: provider)
            )
        }
    }

    private static func program(_ provider: AssistantProvider) -> String {
        provider.accountProgram ?? provider.name
    }

    // MARK: Asking

    /// Asks a provider's program whether it can answer on its account.
    static func check(_ provider: AssistantProvider, probes: AccountProbes? = nil) async -> AccountCheck {
        let probes = probes ?? AccountProbes.active
        switch provider {
        case .claude:
            // The agent runs Claude Code through Node, signed in or not.
            guard await probes.findNode() != nil else { return .missingNode }
            if let token = probes.environment["CLAUDE_CODE_OAUTH_TOKEN"], !token.isEmpty { return .signedIn }
            guard let claude = await probes.claudeProgram() else { return .missing(.claude) }
            guard let status = await probes.claudeAuthStatus(claude) else { return .unknown(.claude, timedOut: true) }
            return reading(claudeStatus: status)
        case .openAI:
            guard let codex = await probes.findProgram("codex") else { return .missing(.openAI) }
            guard let status = await probes.codexStatus(codex) else { return .unknown(.openAI, timedOut: true) }
            return reading(codexStatus: String(decoding: status.output, as: UTF8.self), exitCode: status.exitCode)
        case .gemini:
            return await probes.antigravity()
        case .openCode:
            return await probes.openCode()
        case .xai, .openRouter, .local:
            return .unknown(provider, timedOut: false)
        }
    }

    /// What asking this Mac's `opencode` found, as Settings and Welcome show it. A failure
    /// says nothing of the sign-in.
    static func reading(openCode check: OpenCodeTransport.Check) -> AccountCheck {
        switch check {
        case .ready: .signedIn
        case .signedOut: .signedOut(.openCode)
        case .noSubscription: .noSubscription(.openCode)
        case .missing: .missing(.openCode)
        case .failed: .unknown(.openCode, timedOut: false)
        }
    }

    /// Reads `claude auth status`'s JSON: `"loggedIn"` true or false, anything else unknown.
    static func reading(claudeStatus data: Data) -> AccountCheck {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = object["loggedIn"] as? Bool else { return .unknown(.claude, timedOut: false) }
        return loggedIn ? .signedIn : .signedOut(.claude)
    }

    /// Reads `codex login status`. Codex 0.172 prints "Logged in using ChatGPT" on its error
    /// stream; on an API key "API key configured - sk-…" (older versions "Logged in using an
    /// API key"), and other logins "Logged in using" something else (an access token,
    /// Bedrock), none of them the ChatGPT account the chat answers on. Signed out it prints
    /// "Not logged in" and ends with 1. A login counts only when it ended well.
    static func reading(codexStatus text: String, exitCode: Int32) -> AccountCheck {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(where: { $0.lowercased().hasPrefix("not logged in") }) { return .signedOut(.openAI) }
        guard exitCode == 0 else { return .unknown(.openAI, timedOut: false) }
        if lines.contains(where: { $0.hasPrefix("Logged in using ChatGPT") }) { return .signedIn }
        if lines.contains(where: { $0.hasPrefix("Logged in using") || $0.hasPrefix("API key configured") }) {
            return .otherLogin(.openAI)
        }
        return .unknown(.openAI, timedOut: false)
    }
}

/// How to fix a provider on an account that cannot answer: what is wrong, then the one step
/// that fixes it (signing in from Terminal, a command to run, or a page to open).
struct AccountFix {
    var title: String
    var detail: String
    var command: String?
    var link: (title: String, url: URL)?
    /// Signs in to this provider's program from Terminal (`AssistantSession.signInLaunch`),
    /// found where Tango finds it, so it works when the program is not on Terminal's PATH.
    var signIn: AssistantProvider?
}

/// Where `AccountCheck.check` asks, so tests can answer in their place.
struct AccountProbes {
    var environment: [String: String]
    var findNode: () async -> URL?
    var claudeProgram: () async -> URL?
    var claudeAuthStatus: (URL) async -> Data?
    var findProgram: (String) async -> URL?
    var codexStatus: (URL) async -> (output: Data, exitCode: Int32)?
    var antigravity: () async -> AccountCheck
    var openCode: () async -> AccountCheck = { .unknown(.openCode, timedOut: false) }

    /// Used in place of `live` when set (e.g. headless previews), so previews never spawn
    /// `claude`, `codex`, `agy` or `opencode` subprocesses. Mirrors `DeviceLink.replacement`.
    static var replacement: AccountProbes?
    static var active: AccountProbes { replacement ?? live }

    static var live: AccountProbes {
        AccountProbes(
            environment: ProcessInfo.processInfo.environment,
            findNode: { try? await ProcessTransport.findNode() },
            claudeProgram: { await WelcomeAIStatus.findClaude() },
            claudeAuthStatus: { claude in
                // Installed with npm, Claude Code is a script Node runs, as Codex can be.
                let environment = ProcessTransport.programEnvironment(claude, node: try? await ProcessTransport.findNode())
                return await WelcomeAIStatus.statusOutput(of: claude, ["auth", "status"], environment: environment)?.output
            },
            findProgram: { await ProcessTransport.findProgram($0) },
            codexStatus: { codex in
                // Installed with npm, Codex is a script Node runs: Node's folder goes on its PATH.
                let environment = ProcessTransport.programEnvironment(codex, node: try? await ProcessTransport.findNode())
                return await WelcomeAIStatus.statusOutput(of: codex, ["login", "status"], environment: environment, withErrors: true)
            },
            antigravity: { await WelcomeAIStatus.checkAntigravity() },
            openCode: { await WelcomeAIStatus.checkOpenCode() }
        )
    }
}
