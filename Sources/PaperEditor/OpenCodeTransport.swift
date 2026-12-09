import Foundation

/// OpenCode Go through the `opencode` program signed in on this Mac (`opencode acp`), in place
/// of a key.
///
/// `opencode acp` speaks the Agent Client Protocol (JSON-RPC over its pipes; `ACPTransport` is
/// that line). It starts a private server of its own, not the person's background service,
/// and uses their data folder, so their login. Left to itself it would also bring their whole
/// setup: their other providers' models, plugins, MCP servers, skills, rules and default agent.
/// So it is confined by its environment alone (`environment(folder:)`): no `OPENCODE*`
/// variable of the person's shell, a config folder of the chat's own holding only the chat's
/// agent (`writeAgent`), the project's config and Claude Code's files not read, and a config
/// given inline (`config`) that makes that agent, `tango`, the only one, Go's models the only
/// ones, the chat's tool server the only MCP server, and the chat's tools the only tools.
/// opencode 2.4.3 hides from the model the tools that config refuses. `verifySession` checks
/// the session it made is that one before anything is sent.
///
/// The system prompt is the body of the agent's file, never part of the inline config:
/// opencode 2.4.3 replaces `{env:NAME}` and `{file:path}` in a config's text with a variable's
/// value or a file's contents before reading it, and the prompt holds text from the document.
/// An agent file is read as it is.
///
/// A session is deleted when the line ends (`session/delete`), so Tango's chats do not pile up
/// in the person's opencode history.
public final class OpenCodeTransport: ACPTransport {
    override class var programName: String { "OpenCode" }
    override class var answererName: String { GoCatalog.name }
    override class var executable: String { "opencode" }
    override class var notFound: String {
        "OpenCode's `opencode` was not found on this Mac. Install it from opencode.ai, then try again."
    }
    override class var signedOut: String { "OpenCode is not signed in on this Mac." }
    override class var silent: String { "OpenCode did not answer. Try again, or run `opencode` in Terminal to check it works." }
    static let noSubscription = "This Mac's OpenCode account has no OpenCode Go subscription. Subscribe at opencode.ai/go, then try again."
    /// A login Go refused at a prompt: signed out since, or a subscription that lapsed.
    static let refused = "OpenCode Go refused this Mac's OpenCode login: it is not signed in on this Mac any more, or its Go subscription has lapsed."
    /// The Go models this Mac's `opencode` last listed, one per line, without their
    /// `opencode-go/` prefix (`kimi-k3`), for the menu.
    static let modelsKey = "assistantOpenCodeModels"
    /// When they were last listed by a session that opened (a `Date`'s seconds).
    override class var refreshedKey: String { "assistantOpenCodeModelsRefreshed" }
    override class var menuModelsKey: String? { modelsKey }
    override class var launchesWithSession: Bool { true }
    /// Every `OPENCODE_*` setting, and `OPENCODE`, which opencode sets for what it runs.
    override class var clearedEnvironment: [String] { ["OPENCODE"] }

    /// The provider whose models the chat answers on, and the prefix of their ids.
    static let provider = "opencode-go"
    static var prefix: String { "\(provider)/" }
    /// The chat's agent, the only one the session may run as.
    static let agentName = "tango"
    /// The config folder, inside the chat's folder: the agent's file alone.
    static let configFolder = "opencode-config"
    /// The prompt a session that only lists the models is made with: never sent to a model,
    /// but never empty, as an empty one brings back opencode's own.
    static let listingPrompt = "You are Tango's design assistant."

    override func launchArguments(_ launch: Launch) -> [String] { ["acp"] }

    /// Why a listing session's agent file could not be written, if it could not.
    private var agentFileProblem: String?

    /// A session that only lists the models gets an agent with `listingPrompt`; a chat's was
    /// written with its own prompt (`writeFiles`).
    override func launchEnvironment(_ launch: Launch) -> [String: String] {
        if launch.systemPrompt == nil {
            // Unwritten, the agent is missing and the session fails rather than open as another:
            // why is kept, so the failure is not put down to opencode.
            do {
                try Self.writeAgent(in: launch.folder, prompt: Self.listingPrompt)
                agentFileProblem = nil
            } catch {
                agentFileProblem = "Tango could not write the file OpenCode reads its instructions from: \(error.localizedDescription)"
            }
        }
        return Self.environment(folder: launch.folder)
    }

    /// What confines opencode, added to an environment with no `OPENCODE*` variable left.
    static func environment(folder: URL) -> [String: String] {
        let config = folder.appendingPathComponent(configFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        return [
            "OPENCODE_CONFIG_DIR": config.path,
            "OPENCODE_CONFIG_PROJECT_DISABLE": "1",
            "OPENCODE_DISABLE_CLAUDE_CODE": "1",
            "OPENCODE_DISABLE_AUTOUPDATE": "1",
            // opencode 2.4.3 ignores a config it cannot read without saying so: the session is
            // checked for the agent it makes (`verifySession`).
            "OPENCODE_CONFIG_CONTENT": self.config,
        ]
    }

    /// What every agent may do: nothing but call the chat's tools.
    static var permissions: [[String: String]] {
        [
            ["action": "*", "resource": "*", "effect": "deny"],
            ["action": "execute", "resource": "*", "effect": "deny"],
            ["action": "\(ChatToolServer.name)_*", "resource": "*", "effect": "allow"],
        ]
    }

    /// The config the chat runs under, as JSON, the same for every chat and holding nothing
    /// of the document: `tango`, the agent in the config folder (`writeAgent`), the only
    /// primary one (opencode's `build` and `plan` off, so a missing agent fails rather than
    /// falling back to them), everything refused but the chat's tools, and only Go's models
    /// and the chat's MCP server in use; no skills, plugins, web search, instructions files,
    /// sharing, snapshots or titles.
    static var config: String {
        let tools = "\(ChatToolServer.name)_*"
        let config: [String: Any] = [
            "$schema": "https://opencode.ai/config.json",
            "default_agent": agentName,
            "share": "disabled",
            "automations": false,
            "snapshots": false,
            "warming": false,
            "instructions": [String](),
            "skills": [String](),
            "permissions": permissions,
            "agents": [
                "build": ["disabled": true],
                "plan": ["disabled": true],
                "title": ["disabled": true],
            ],
            "policies": [
                ["action": "provider.use", "resource": "*", "effect": "deny"],
                ["action": "provider.use", "resource": provider, "effect": "allow"],
                ["action": "mcp.use", "resource": "*", "effect": "deny"],
                ["action": "mcp.use", "resource": ChatToolServer.name, "effect": "allow"],
                ["action": "skill.use", "resource": "*", "effect": "deny"],
                ["action": "plugin.use", "resource": "*", "effect": "deny"],
                ["action": "websearch.use", "resource": "*", "effect": "deny"],
                ["action": "tool.use", "resource": "*", "effect": "deny"],
                ["action": "tool.use", "resource": tools, "effect": "allow"],
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The agent's file, with the system prompt, before opencode is launched.
    override func writeFiles(in folder: URL, systemPrompt prompt: String) throws {
        try Self.writeAgent(in: folder, prompt: prompt)
    }

    /// The agent's file in the config folder: `agents/tango.md`.
    static func agentFile(in folder: URL) -> URL {
        folder.appendingPathComponent(configFolder, isDirectory: true)
            .appendingPathComponent("agents", isDirectory: true)
            .appendingPathComponent("\(agentName).md")
    }

    /// The agent's frontmatter, the same for every chat: the prompt is never in it.
    static var agentFrontmatter: String {
        func quoted(_ text: String) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        var lines = ["---", "description: \(quoted("Tango's design assistant"))", "mode: primary", "permissions:"]
        for rule in permissions {
            lines.append("  - action: \(quoted(rule["action"] ?? ""))")
            lines.append("    resource: \(quoted(rule["resource"] ?? ""))")
            lines.append("    effect: \(quoted(rule["effect"] ?? ""))")
        }
        lines.append("---")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The agent's file's text: the frontmatter, then the prompt as its body, as it is.
    /// opencode 2.4.3 reads only the first frontmatter, so a line of `---` in the prompt is
    /// the prompt's.
    static func agentText(prompt: String) -> String {
        agentFrontmatter + prompt + "\n"
    }

    /// Writes the agent's file. An empty prompt is refused, as opencode 2.4.3 then gives the
    /// agent its own coding prompt without saying so.
    static func writeAgent(in folder: URL, prompt: String) throws {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AssistantSetupError(message: "OpenCode was not started: Tango's instructions for it were empty. Try again.")
        }
        let file = agentFile(in: folder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(agentText(prompt: prompt).utf8).write(to: file, options: .atomic)
    }

    // MARK: The session

    /// Words for a session that is not the confined one asked for.
    static let unconfined = "OpenCode did not start as Tango's own agent, so the chat was not opened. Update OpenCode, then try again."

    /// The session must run as the `tango` agent and no other, on Go's models only.
    override func verifySession(_ answer: [String: Any]) async throws {
        if let agentFileProblem { throw AssistantSetupError(message: agentFileProblem) }
        guard Self.isConfined(configOptions) else { throw AssistantSetupError(message: Self.unconfined) }
    }

    /// Whether a session's options are the confined chat's: the `mode` option (the agent) is
    /// `tango` and offers nothing else, and every model offered is one of Go's.
    static func isConfined(_ configOptions: [[String: Any]]) -> Bool {
        let modes = configOptions.first { $0["category"] as? String == "mode" } ?? configOptions.first { $0["id"] as? String == "mode" }
        guard let modes, modes["currentValue"] as? String == agentName,
              values(of: modes).map(\.value) == [agentName] else { return false }
        guard let models = option(.model, in: configOptions) else { return false }
        let offered = values(of: models).map(\.value)
        return !offered.isEmpty && offered.allSatisfy { $0.hasPrefix(prefix) }
    }

    /// Chooses the model asked for, exactly, and fails the session rather than answer on
    /// another: one this account's Go does not offer is not set at all, and one set is read
    /// back. With none asked for, the session's own, which must be Go's. The model said is
    /// the app's id, without the prefix.
    override func chooseModel(_ wanted: String?) async throws {
        guard let models = option(.model), let configID = models["id"] as? String else {
            throw AssistantSetupError(message: Self.unconfined)
        }
        let current = models["currentValue"] as? String
        var target = current ?? ""
        if let wanted, !wanted.isEmpty {
            target = Self.prefix + (wanted.hasPrefix(Self.prefix) ? String(wanted.dropFirst(Self.prefix.count)) : wanted)
            guard Self.values(of: models).contains(where: { $0.value == target }) else {
                throw AssistantSetupError(message: "This Mac's OpenCode Go does not offer \(Self.id(of: target)). Choose another model.")
            }
            if target != current {
                do {
                    try await setOption(configID, target)
                } catch {
                    throw AssistantSetupError(message: "OpenCode could not switch to \(Self.id(of: target)): \(error.localizedDescription)")
                }
            }
        }
        guard let now = option(.model)?["currentValue"] as? String, now == target, now.hasPrefix(Self.prefix) else {
            throw AssistantSetupError(message: "OpenCode did not switch to \(Self.id(of: target)), so the chat was not opened.")
        }
        emit(["type": "model", "model": Self.id(of: now)])
    }

    /// The app's id for one of opencode's (`opencode-go/kimi-k3` is `kimi-k3`).
    static func id(of value: String) -> String {
        value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
    }

    /// The model answering, by the app's id.
    var currentModel: String? {
        (option(.model)?["currentValue"] as? String).map(Self.id(of:))
    }

    /// Go's models, by the app's ids.
    override class func menuModels(from values: [String]) -> [String] {
        values.filter { $0.hasPrefix(prefix) }.map(id(of:))
    }

    /// opencode 2.4.3 names a call of an MCP tool `<server>_<tool>`, in `name` and in `title`,
    /// with kind `other`.
    override func chatTool(_ fields: [String: Any]) -> String? {
        if let kind = fields["kind"] as? String, kind != "other" { return nil }
        guard let said = (fields["name"] as? String) ?? (fields["title"] as? String) else { return nil }
        return Self.toolName(in: said, names: chatToolNames)
    }

    /// The tool a call's name is: exactly `tango_<tool>`.
    static func toolName(in said: String, names: [String]) -> String? {
        let prefix = "\(ChatToolServer.name)_"
        guard said.hasPrefix(prefix) else { return nil }
        let tool = String(said.dropFirst(prefix.count))
        return names.first { $0 == tool }
    }

    /// opencode takes pictures whatever the model (`promptCapabilities.image`), and swaps one
    /// for a note of its own to a model that cannot see: the catalog decides instead.
    override var sendsPictures: Bool {
        guard agentTakesImages else { return false }
        guard let model = currentModel else { return true }
        return GoCatalog.model(model, defaults)?.vision != false
    }

    /// opencode runs a prompt that begins with "/" as one of its commands: a space before it
    /// is meant to make it the person's text. Not proven: `/init` came back as text on 2.4.3,
    /// but opencode may trim a prompt before it looks, and no command with a visible effect
    /// (`/compact`) has been tried. A command that did run would do so under the chat's
    /// deny-all agent.
    override func promptText(_ text: String) -> String {
        text.hasPrefix("/") ? " " + text : text
    }

    /// The session is deleted, so it is not left in the person's opencode history.
    override func sessionEnding(_ sessionID: String) {
        askBeforeStopping("session/delete", ["sessionId": sessionID])
    }

    // MARK: Problems

    /// Signed out, or signed in without Go: opencode 2.4.3 answers `session/new` with -32603
    /// "Internal error: No models are available" (`CatalogNotReady`) for both. ACP's
    /// `auth_required` too.
    override class func isSignedOut(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return isCatalogNotReady(text) || lowered.contains("authentication required") || lowered.contains("auth_required")
    }

    /// opencode 2.4.3's "No models are available" (`CatalogNotReady`), which signed out and
    /// signed in without Go share.
    static func isCatalogNotReady(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("no models are available") || lowered.contains("catalognotready")
    }

    /// A session refused for want of models is told apart by asking for the account: signed
    /// in, it is the subscription that is missing. A probe that cannot tell keeps the signed-out
    /// words, which offer to sign in: the step that helps a person who is not.
    override func words(forSession error: Error) async -> String {
        if let agentFileProblem { return agentFileProblem }
        let said = words(for: error)
        let text = (error as? JSONRPCError)?.message ?? error.localizedDescription
        guard Self.isCatalogNotReady(text), let program, await accountProbe(program) == true else { return said }
        return Self.noSubscription
    }

    override func words(forPrompt error: Error) -> String {
        guard let error = error as? JSONRPCError else { return words(for: error) }
        if Self.isRefusedLogin(error) { Self.forgetReady(in: defaults) }
        return Self.words(forPrompt: error)
    }

    /// Whether a prompt's failure is Go refusing the login: ACP's `auth_required`, which
    /// opencode 2.4.3 sends as -32000 "Authentication required". -32000 is also JSON-RPC's
    /// general server error, so the code alone is not taken for it: another failure with
    /// that code keeps its own words and leaves what was found ready alone.
    static func isRefusedLogin(_ error: JSONRPCError) -> Bool {
        guard error.code == -32000 else { return false }
        let said = (error.message + " " + (error.data?["errorName"] ?? "")).lowercased()
        return said.contains("authentication required") || said.contains("auth_required") || said.contains("unauthorized")
    }

    /// What a prompt's failure says. opencode 2.4.3 names Go's own failures in the error's
    /// `data` (`errorName`, and `retryAfterMs` when it knows when to try again).
    static func words(forPrompt error: JSONRPCError, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        if isRefusedLogin(error) { return refused }
        let name = error.data?["errorName"] ?? ""
        guard ["provider.go-limit", "provider.quota", "provider.budget-limit"].contains(name) else { return error.message }
        let wait = error.data?["retryAfterMs"].flatMap(Double.init)
        let when = wait.flatMap { $0.isFinite && $0 > 0 && $0 < 62 * 86_400_000 ? now.addingTimeInterval($0 / 1000) : nil }
        let after = when.map {
            " Try again after \($0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)))."
        } ?? " Try again later."
        return "Your OpenCode Go allowance is used up.\(after)"
    }

    // MARK: Checking

    /// How asking this Mac's `opencode` went: ready to answer on Go, not signed in, signed in
    /// to an account without Go, not installed, or failed some other way (which says nothing
    /// about the sign-in).
    enum Check: Equatable {
        case ready, signedOut, noSubscription, missing, failed
    }

    /// Whether `opencode` has an OpenCode account signed in, asked of a program found; nil
    /// when that could not be told. Set by tests.
    var accountProbe: (URL) async -> Bool? = { await OpenCodeTransport.hasAccount(program: $0) }

    /// Asks this Mac's `opencode` whether it can answer on Go, keeping the models it offers
    /// for the menu (`modelsKey`): it opens a confined session with no tools and deletes it.
    /// Nothing is sent to a model. Signed out and signed in without Go look the same to the
    /// session; `opencode auth list` tells them apart.
    static func check(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> Check {
        await OpenCodeTransport(line: JSONLineProcess(), defaults: defaults, setupTimeout: setupTimeout).check()
    }

    func check() async -> Check {
        switch await checkSession() {
        case .missing:
            return .missing
        case .failed:
            return .failed
        case .opened:
            guard Self.isConfined(configOptions) else {
                Self.forgetReady(in: defaults)
                return .failed
            }
            return .ready
        case .signedOut:
            // A probe that could not tell says nothing of the sign-in.
            guard let program, let signedIn = await accountProbe(program) else { return .failed }
            return signedIn ? .noSubscription : .signedOut
        }
    }

    /// Whether `opencode auth list` lists an OpenCode account: an `opencode` integration with
    /// a connection. Asked with a private server (`--standalone`), not the person's background
    /// service, under the same confinement as a chat. What it prints is read for that alone.
    /// Nil when it could not be told.
    static func hasAccount(program: URL) async -> Bool? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-opencode-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: folder) }
        var environment = ProcessTransport.programEnvironment(program, node: nil).filter { !$0.key.hasPrefix("OPENCODE") }
        guard (try? writeAgent(in: folder, prompt: listingPrompt)) != nil else { return nil }
        environment.merge(self.environment(folder: folder)) { $1 }
        guard let status = await WelcomeAIStatus.statusOutput(
            of: program, ["auth", "list", "--standalone", "--format", "json"], environment: environment
        ), status.exitCode == 0 else { return nil }
        return listsAccount(status.output)
    }

    /// Reads `opencode auth list --format json` (opencode 2.4.3): a list of integrations, each
    /// with an `id` and its `connections`. Nil when it is not that list.
    static func listsAccount(_ data: Data) -> Bool? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        return list.contains { item in
            guard let entry = item as? [String: Any], let id = entry["id"] as? String,
                  id == "opencode" || id == provider else { return false }
            return !(entry["connections"] as? [Any] ?? []).isEmpty
        }
    }
}
