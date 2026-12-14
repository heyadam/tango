import Foundation

/// Gemini through the Antigravity program signed in on this Mac (`agy`), in place of a key.
///
/// `agy acp` speaks the Agent Client Protocol (JSON-RPC over its pipes; `ACPTransport` is that
/// line). It runs in an empty folder of the chat's own (`ProcessTransport.chatFolder`),
/// sandboxed, as a custom agent the folder defines (`agentName`, `agentFile`): the system
/// prompt is that agent's, and it has none of the program's built-in file, shell, web or
/// sub-agent tools, nor its default prompt or the person's rules. What it keeps (agy 1.5.23):
/// MCP resource listing and reading, and `manage_task` (its background tasks, of which it can
/// start none). The chat's tools come from a `ChatToolServer` it is given as an HTTP MCP
/// server; a permission request for anything else is refused, and it may not read or write
/// the app's files or run its terminals (no `fs` or `terminal` capability).
///
/// That agent is found by its file: a program that cannot find it falls back to its default
/// agent without saying so, whose built-in tools only the sandbox, the empty folder and the
/// permission answers then contain (reading files is not asked about).
public final class AntigravityTransport: ACPTransport {
    override class var programName: String { "Antigravity" }
    override class var answererName: String { "Gemini" }
    override class var executable: String { "agy" }
    override class var notFound: String {
        "Antigravity's `agy` was not found on this Mac. Install it from antigravity.google, then try again."
    }
    override class var signedOut: String { "Antigravity is not signed in on this Mac." }
    override class var silent: String { "Antigravity did not answer. Try again, or run `agy` in Terminal to check it works." }
    override class var menuModelsKey: String? { AssistantSettings.antigravityModelsKey }
    /// When the models were last listed by a session that opened (a `Date`'s seconds).
    override class var refreshedKey: String { "assistantAntigravityModelsRefreshed" }

    /// The custom agent the chat runs as, defined in the chat's folder.
    static let agentName = "tango-chat"
    /// `acp` runs the program as an ACP agent over its pipes. `--process-per-session` is what
    /// its docs say an HTTP MCP server from the client needs; `--sandbox` keeps whatever it
    /// runs in the system's containment; telemetry stays off; `--agent` is the chat's agent.
    static let arguments = ["acp", "--process-per-session", "--disable-telemetry", "--sandbox", "--agent", agentName]

    override class var clearedEnvironment: [String] { Array(AntigravityAccount.removedEnvironment) }

    override func launchEnvironment(_ launch: Launch) -> [String: String] {
        ["AGY_CLI_DISABLE_AUTO_UPDATE": "true", "PYTHONUNBUFFERED": "1", "BROWSER": "/usr/bin/false"]
    }

    override func launchArguments(_ launch: Launch) -> [String] { Self.arguments }

    /// The folder of a model probe, kept so its conversation can be removed after the program ends.
    private var probeFolder: URL?

    override func sessionParams(folder: URL, toolServer: ToolServerAddress?) -> [String: Any] {
        if toolServer == nil { probeFolder = folder }
        var params = super.sessionParams(folder: folder, toolServer: toolServer)
        if toolServer != nil {
            params["_meta"] = ["antigravity": ["eagerMcpServers": [ChatToolServer.name]]]
        }
        return params
    }

    /// The chat's agent: the program's own prompt, tools and the person's rules left out
    /// (`excludeDefaultComponents`), no built-in tools (`tools: []`), and the system prompt as
    /// its body. The MCP servers given in `session/new` are kept.
    static func agentFile(prompt: String) -> String {
        """
        ---
        name: \(agentName)
        description: Tango's design assistant, with the chat's own tools only.
        mainAgent: true
        subagent: false
        excludeDefaultComponents: true
        tools: []
        ---

        \(prompt)

        """
    }

    override func writeFiles(in folder: URL, systemPrompt prompt: String) throws {
        let agents = folder.appendingPathComponent(".agents/agents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try Data(Self.agentFile(prompt: prompt).utf8).write(to: agents.appendingPathComponent("\(Self.agentName).md"), options: .atomic)
        // Read only should the agent not be found, so the prompt still arrives.
        try Data(prompt.utf8).write(to: folder.appendingPathComponent("AGENTS.md"), options: .atomic)
    }

    /// Chooses the model asked for, and says which answers: the one asked for if the program
    /// offers it, else its own, said once.
    override func chooseModel(_ wanted: String?) async throws {
        guard let models = option(.model) else {
            if let wanted { emit(["type": "model", "model": wanted]) }
            return
        }
        let values = Self.values(of: models).map(\.value)
        var chose = true
        if let wanted, !wanted.isEmpty {
            if let value = Self.match(model: wanted, in: values) {
                if value != models["currentValue"] as? String, let configID = models["id"] as? String {
                    chose = (try? await setOption(configID, value)) != nil
                }
            } else {
                chose = false
            }
        }
        guard !closed, !gaveUp else { return }
        let current = option(.model)?["currentValue"] as? String
        if let current { emit(["type": "model", "model": current]) }
        if !chose, let wanted {
            let instead = current.map { " It answers with \($0)." } ?? ""
            emit(["type": "error", "message": "Antigravity does not offer \(wanted) on this account.\(instead)"])
        }
    }

    /// The program's model for an id: the same; else the first that begins with it (a suffix
    /// added); else the longest that it begins with followed by a dash (an id with a level, as
    /// `agy models` lists them: `gemini-4-neon-high` is `gemini-4-neon`).
    static func match(model: String, in values: [String]) -> String? {
        let wanted = model.lowercased()
        if let same = values.first(where: { $0.lowercased() == wanted }) { return same }
        if let longer = values.first(where: { $0.lowercased().hasPrefix(wanted) }) { return longer }
        return values.filter { wanted.hasPrefix($0.lowercased() + "-") }.max { $0.count < $1.count }
    }

    /// Which of the chat's tools an ACP tool call is, or nil when it is anything else. agy
    /// (1.5.23) names an MCP tool's call `mcp_<server>_<tool>` in a `name` field beside ACP's
    /// own, with kind `other`. agy 1.5.26 may instead call `call_mcp_tool` with kind `execute`.
    override func chatTool(_ fields: [String: Any]) -> String? {
        if Self.isLazyCall(fields) {
            guard fields["kind"] as? String == "execute" else { return nil }
            let input = fields["rawInput"] as? [String: Any] ?? [:]
            guard input["ServerName"] as? String == ChatToolServer.name, let tool = input["ToolName"] as? String else { return nil }
            return chatToolNames.first { $0 == tool }
        }
        if let kind = fields["kind"] as? String, kind != "other" { return nil }
        guard let said = fields["name"] as? String else { return nil }
        return Self.toolName(in: said, names: chatToolNames)
    }

    static func isLazyCall(_ fields: [String: Any]) -> Bool {
        fields["name"] as? String == "call_mcp_tool"
    }

    override func configOptionsUpdated(_ update: [String: Any]) {
        guard update["sessionUpdate"] as? String == "config_option_update",
              let options = update["configOptions"] as? [[String: Any]] else { return }
        let previous = option(.model)?["currentValue"] as? String
        configOptions = options
        if let model = option(.model)?["currentValue"] as? String, !model.isEmpty, model != previous {
            emit(["type": "model", "model": model])
        }
        let thinking = option(.thinking)
        if startingThought != nil, thinking == nil || !Self.values(of: thinking ?? [:]).contains(where: { $0.value == startingThought }) {
            startingThought = thinking?["currentValue"] as? String
        }
    }

    override func keepsToolField(_ key: String) -> Bool { key != "content" && key != "rawOutput" }

    override func toolInput(of fields: [String: Any]) -> [String: Any]? {
        let input = fields["rawInput"] as? [String: Any]
        return Self.isLazyCall(fields) ? input?["Arguments"] as? [String: Any] : input
    }

    override class func match(effort: String, in choices: [(value: String, name: String)]) -> String? {
        ACPConfigOptions.match(effort: effort, in: choices)
    }

    override class func words(for error: Error) -> String { AntigravityAccount.words(for: error) }
    override class func words(for text: String) -> String { AntigravityAccount.words(for: text) }

    override class func turnProblem(stopReason: String?, error: Any?, meta: Any?) -> String? {
        AntigravityAccount.problem(stopReason: stopReason, error: error, meta: meta)
    }

    /// A session with no model choices does not count as a fresh model list, so Welcome asks again.
    /// The conversation the probe opened is removed once the program has gone.
    override func checkSession() async -> SessionCheck {
        let result = await super.checkSession()
        if result == .opened {
            let values = Self.values(of: option(.model) ?? [:])
            if Self.menuModels(from: values.map(\.value)).isEmpty {
                defaults.removeObject(forKey: Self.refreshedKey)
            }
        }
        if let id = sessionID, let folder = probeFolder {
            probeFolder = nil
            let deadline = Date().addingTimeInterval(ProcessTransport.stopGrace + 2)
            while !closed, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            if closed { AntigravityAccount.removeProbeSession(id, folder: folder) }
        }
        return result
    }

    /// Tries `agy usage` and `agy models` before opening an ACP session.
    override class func checkSession(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> SessionCheck {
        guard let program = await ProcessTransport.findProgram(executable) else {
            forgetReady(in: defaults)
            return .missing
        }
        if let check = await AntigravityAccount.checkSessionless(program: program, defaults: defaults) {
            return check
        }
        return await super.checkSession(defaults: defaults, setupTimeout: setupTimeout)
    }

    /// The tool a call's `name` is: exactly `mcp_tango_<tool>`.
    static func toolName(in said: String, names: [String]) -> String? {
        let prefix = "mcp_\(ChatToolServer.name)_"
        guard said.hasPrefix(prefix) else { return nil }
        let tool = String(said.dropFirst(prefix.count))
        return names.first { $0 == tool }
    }
}
