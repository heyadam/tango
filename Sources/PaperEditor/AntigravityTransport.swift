import Foundation

/// A program spoken to in lines of JSON, as `AntigravityTransport` needs one: `JSONLineProcess`
/// in the app, a fake in tests.
protocol AntigravityLine: AnyObject {
    var onLine: (([String: Any]) -> Void)? { get set }
    var onClose: ((_ status: Int32, _ errors: String) -> Void)? { get set }
    func launch(_ executable: URL, arguments: [String], in directory: URL?, environment: [String: String]?) throws
    func send(_ object: [String: Any])
    func stop()
}

extension JSONLineProcess: AntigravityLine {}

/// Gemini through the Antigravity program signed in on this Mac (`agy`), in place of a key.
///
/// `agy acp` speaks the Agent Client Protocol (JSON-RPC over its pipes). It runs in an empty
/// folder of the chat's own (`ProcessTransport.chatFolder`), sandboxed, as a custom agent the
/// folder defines (`agentName`, `agentFile`): the system prompt is that agent's, and it has
/// none of the program's built-in file, shell, web or sub-agent tools, nor its default prompt
/// or the person's rules. What it keeps (agy 1.5.23): MCP resource listing and reading, and
/// `manage_task` (its background tasks, of which it can start none). The chat's tools come from
/// a `ChatToolServer` it is given as an HTTP MCP server; a permission request for anything
/// else is refused, and it may not read or write the app's files or run its terminals (no
/// `fs` or `terminal` capability).
///
/// That agent is found by its file: a program that cannot find it falls back to its default
/// agent without saying so, whose built-in tools only the sandbox, the empty folder and the
/// permission answers then contain (reading files is not asked about).
///
/// This translates both ways between ACP and the assistant's line (`Assistant/sidecar.mjs`
/// lists its messages): `start` makes the session, `user` is a prompt, `session/update`s are
/// text, thoughts and tool starts, and the tool server's calls are `tool_call`s answered by
/// `tool_result`.
public final class AntigravityTransport: AssistantTransport {
    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?

    static let notFound = "Antigravity's `agy` was not found on this Mac. Install it from antigravity.google, then try again."
    static let signedOut = "Antigravity is not signed in on this Mac."
    static let stopped = "Stopped by the user."
    static let silent = "Antigravity did not answer. Try again, or run `agy` in Terminal to check it works."
    /// The custom agent the chat runs as, defined in the chat's folder.
    static let agentName = "tango-chat"
    /// `acp` runs the program as an ACP agent over its pipes. `--process-per-session` is what
    /// its docs say an HTTP MCP server from the client needs; `--sandbox` keeps whatever it
    /// runs in the system's containment; telemetry stays off; `--agent` is the chat's agent.
    static let arguments = ["acp", "--process-per-session", "--disable-telemetry", "--sandbox", "--agent", agentName]
    /// When the models were last listed by a session that opened (a `Date`'s seconds).
    static let refreshedKey = "assistantAntigravityModelsRefreshed"

    private let line: AntigravityLine
    private let findProgram: () async -> URL?
    private let makeFolder: () throws -> URL
    private let defaults: UserDefaults
    /// How long each setup request (`initialize`, `session/new`, an option) may take. Never
    /// applied to a prompt or a tool call, which may wait minutes for the person.
    private let setupTimeout: TimeInterval
    let peer = JSONRPCPeer(includesVersion: true)
    let toolServer: ChatToolServer

    private(set) var folder: URL?
    private var initialized = false
    private(set) var sessionID: String?
    private var creatingSession = false
    /// Messages waiting for the session: never dropped.
    private var queued: [[String: Any]] = []
    private var stoppedOnPurpose = false
    /// The line was ended by this side, not by the program failing: its exit says nothing.
    private var endedOnPurpose = false
    private var closed = false
    /// A setup request went unanswered past its deadline: the program is given up.
    private var gaveUp = false
    /// Whether the program takes pictures in a prompt.
    private var takesImages = true
    /// The session's options (model, thinking level), as the program last listed them.
    private(set) var configOptions: [[String: Any]] = []
    /// The thinking level asked for, applied before each turn; nil is the program's own.
    private var effort: String?
    /// The thinking level the session started at: what Default goes back to.
    private var startingThought: String?
    private var thoughtThisTurn = false
    private var sawUsageUpdateThisTurn = false
    /// Turns made but not yet sent, and those of them stopped before they could be.
    private var unsent: Set<Int> = []
    private var stoppedUnsent: Set<Int> = []
    private var nextTurn = 1
    /// The ACP tool calls seen, by id: what each update said, merged.
    private var seen: [String: [String: Any]] = [:]
    /// Calls of the chat's own tools announced with `tool_start` and not yet matched with the
    /// call the tool server received.
    private var announced: [(useId: String, name: String, input: [String: Any]?)] = []
    private var announcedIDs: Set<String> = []
    /// Tool calls waiting for the app's `tool_result`, by the id the app was given.
    private var waiting: [String: CheckedContinuation<ChatToolServer.Result, Never>] = [:]
    private var nextCall = 1

    public convenience init() {
        self.init(line: JSONLineProcess())
    }

    init(
        line: AntigravityLine,
        findProgram: @escaping () async -> URL? = { await ProcessTransport.findProgram("agy") },
        makeFolder: @escaping () throws -> URL = { try ProcessTransport.chatFolder() },
        defaults: UserDefaults = .standard,
        toolServer: ChatToolServer = ChatToolServer(),
        setupTimeout: TimeInterval = 45
    ) {
        self.line = line
        self.findProgram = findProgram
        self.makeFolder = makeFolder
        self.defaults = defaults
        self.toolServer = toolServer
        self.setupTimeout = setupTimeout
        peer.write = { [weak self] message in self?.line.send(message) }
        peer.onNotification = { [weak self] method, params in self?.notified(method, params) }
        peer.onRequest = { [weak self] id, method, params in self?.asked(id, method, params) }
        line.onLine = { [weak self] message in self?.peer.receive(message) }
        line.onClose = { [weak self] status, detail in self?.lineClosed(status: status, detail: detail) }
    }

    isolated deinit {
        release(Self.stopped)
        line.stop()
        toolServer.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Starting

    public func start(progress: @escaping (String) -> Void) async throws {
        guard let program = await findProgram() else {
            Self.forgetReady(in: defaults)
            throw AssistantSetupError(message: Self.notFound)
        }
        guard !stoppedOnPurpose else { throw CancellationError() }
        do {
            let folder = try makeFolder()
            self.folder = folder
            toolServer.onCall = { [weak self] name, arguments in
                guard let self else { return ChatToolServer.Result(text: Self.stopped, isError: true) }
                return await self.call(name, arguments)
            }
            try await toolServer.start()
            guard !stoppedOnPurpose else { throw CancellationError() }
            try line.launch(
                program, arguments: Self.arguments, in: folder,
                environment: ProcessTransport.programEnvironment(program, node: nil)
            )
            let answer = try await setupRequest("initialize", Self.initializeParams)
            let capabilities = answer["agentCapabilities"] as? [String: Any] ?? [:]
            let prompts = capabilities["promptCapabilities"] as? [String: Any]
            takesImages = prompts?["image"] as? Bool ?? false
        } catch {
            close()
            if error is CancellationError { throw error }
            throw AssistantSetupError(message: words(for: error))
        }
        initialized = true
        pump()
    }

    static var initializeParams: [String: Any] {
        [
            "protocolVersion": 1,
            // Nothing of this Mac's files or terminals: the chat's tools are all it gets.
            "clientCapabilities": [
                "fs": ["readTextFile": false, "writeTextFile": false],
                "terminal": false,
            ],
            "clientInfo": [
                "name": "tango", "title": "Tango",
                "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1",
            ],
        ]
    }

    /// A request made while setting up, given up with the whole line if the program has not
    /// answered in `setupTimeout`: a program alive but silent must not leave the chat waiting.
    private func setupRequest(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let timeout = setupTimeout
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self else { return }
            self.gaveUp = true
            self.peer.close(Self.silent)
        }
        defer { watchdog.cancel() }
        return try await peer.request(method, params)
    }

    // MARK: The app's messages

    public func send(_ message: [String: Any]) {
        guard !closed else { return }
        queued.append(message)
        pump()
    }

    public func stop() {
        stoppedOnPurpose = true
        closed = true
        close()
    }

    /// Ends the program, the tool server and the chat's folder. The line says it closed when
    /// the program has gone.
    private func close() {
        release(Self.stopped)
        line.stop()
        toolServer.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    /// Handles what was sent, in order, once there is a session to send it to. `start` makes
    /// the session; what comes before it is made waits.
    private func pump() {
        guard initialized, !creatingSession, !closed else { return }
        while let message = queued.first {
            let type = message["type"] as? String
            if type == "start", sessionID == nil {
                queued.removeFirst()
                creatingSession = true
                Task { [weak self] in
                    await self?.createSession(message)
                    self?.creatingSession = false
                    self?.pump()
                }
                return
            }
            guard sessionID != nil else { return }
            queued.removeFirst()
            handle(message)
        }
    }

    private func handle(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "user":
            prompt(message)
        case "tool_result":
            guard let id = message["id"] as? String, let continuation = waiting.removeValue(forKey: id) else { return }
            let images = message["images"] as? [String] ?? []
            let types = message["imageMediaTypes"] as? [String] ?? []
            continuation.resume(returning: ChatToolServer.Result(
                text: message["text"] as? String ?? "",
                images: images.enumerated().map { index, data in (data, index < types.count ? types[index] : "image/jpeg") },
                isError: message["isError"] as? Bool ?? false
            ))
        case "interrupt":
            // A turn not yet sent is not sent at all.
            stoppedUnsent.formUnion(unsent)
            if let sessionID { peer.notify("session/cancel", ["sessionId": sessionID]) }
            release(Self.stopped)
        case "effort":
            // From the next turn.
            effort = message["effort"] as? String
        default:
            // `fast` has no counterpart; a second `start` has nothing to do.
            break
        }
    }

    private func emit(_ message: [String: Any]) {
        onMessage?(message)
    }

    // MARK: The session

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

    private func createSession(_ start: [String: Any]) async {
        guard let folder, let url = toolServer.url else {
            sessionFailed("Antigravity's chat could not be set up. Try again.")
            return
        }
        toolServer.tools = ChatRequest.sidecarTools(
            agents: start["agents"] as? Bool ?? false, questions: start["questions"] as? Bool ?? false
        )
        effort = start["effort"] as? String
        do {
            let prompt = start["systemPrompt"] as? String ?? ""
            let agents = folder.appendingPathComponent(".agents/agents", isDirectory: true)
            try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
            try Data(Self.agentFile(prompt: prompt).utf8).write(to: agents.appendingPathComponent("\(Self.agentName).md"), options: .atomic)
            // Read only should the agent not be found, so the prompt still arrives.
            try Data(prompt.utf8).write(to: folder.appendingPathComponent("AGENTS.md"), options: .atomic)
            let answer = try await setupRequest("session/new", [
                "cwd": folder.path,
                "mcpServers": [[
                    "type": "http",
                    "name": ChatToolServer.name,
                    "url": url.absoluteString,
                    "headers": [["name": "Authorization", "value": toolServer.authorization]],
                ]],
            ])
            guard let id = answer["sessionId"] as? String else {
                throw AssistantSetupError(message: "Antigravity did not start a conversation.")
            }
            sessionID = id
            configOptions = answer["configOptions"] as? [[String: Any]] ?? []
            Self.keepModels(of: configOptions, in: defaults)
            await chooseModel(start["model"] as? String)
            startingThought = option(.thinking)?["currentValue"] as? String
            await applyEffort()
            if gaveUp { throw JSONRPCError(code: 0, message: Self.silent) }
        } catch {
            sessionFailed(words(for: error))
        }
    }

    /// Chooses the model asked for, and says which answers: the one asked for if the program
    /// offers it, else its own, said once.
    private func chooseModel(_ wanted: String?) async {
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

    /// The session could not be made: said to the turn waiting for it (which then ends), and
    /// the line is ended, so the next message starts again (a sign-in made meanwhile counts).
    private func sessionFailed(_ problem: String) {
        guard !closed else { return }
        emit(["type": "error", "message": problem])
        if queued.contains(where: { $0["type"] as? String == "user" }) { emit(["type": "done"]) }
        queued.removeAll()
        endLine()
    }

    /// Ends the line from this side, saying nothing more: what went wrong was said already.
    private func endLine() {
        guard !closed else { return }
        closed = true
        endedOnPurpose = true
        line.onClose = nil
        peer.close("Antigravity stopped.")
        close()
        onClose?(nil)
    }

    private func prompt(_ message: [String: Any]) {
        guard let sessionID else {
            emit(["type": "error", "message": "Antigravity has no conversation open."])
            emit(["type": "done"])
            return
        }
        var blocks: [[String: Any]] = [["type": "text", "text": message["text"] as? String ?? ""]]
        for picture in message["images"] as? [[String: Any]] ?? [] {
            guard let data = picture["data"] as? String else { continue }
            if takesImages {
                blocks.append(["type": "image", "data": data, "mimeType": picture["mediaType"] as? String ?? "image/png"])
            } else {
                blocks.append(["type": "text", "text": "(A picture, \(picture["label"] as? String ?? "attached"), could not be shown to this model.)"])
            }
        }
        thoughtThisTurn = false
        sawUsageUpdateThisTurn = false
        let turn = nextTurn
        nextTurn += 1
        unsent.insert(turn)
        Task { [weak self] in
            guard let self else { return }
            await self.applyEffort()
            // Stopped before it went (Stop pressed while the session was being made, or while
            // the thinking level was set): nothing is sent, and the turn simply ends. Should
            // that setting have timed out, the line is given up too, saying nothing more, so
            // the next message starts a new one.
            self.unsent.remove(turn)
            guard self.stoppedUnsent.remove(turn) == nil, !self.closed else {
                self.emit(["type": "done"])
                if self.gaveUp { self.endLine() }
                return
            }
            if self.gaveUp {
                self.emit(["type": "error", "message": Self.silent])
                self.emit(["type": "done"])
                self.endLine()
                return
            }
            do {
                let answer = try await self.peer.request("session/prompt", ["sessionId": sessionID, "prompt": blocks])
                // Prefer live `usage_update` notifications (true context occupancy); `session/prompt`'s
                // `usage` sums tokens across the whole tool loop, so only use it as a fallback.
                if !self.sawUsageUpdateThisTurn, let usage = answer["usage"] as? [String: Any] {
                    self.emitUsage(usage)
                }
                if let problem = Self.problem(stopReason: answer["stopReason"] as? String) {
                    self.emit(["type": "error", "message": problem])
                }
            } catch {
                self.emit(["type": "error", "message": self.words(for: error)])
            }
            self.announced.removeAll()
            self.emit(["type": "done"])
        }
    }

    /// What a turn's end says went wrong, if anything: nothing for an answer finished or
    /// stopped by the person (`cancelled`).
    static func problem(stopReason: String?) -> String? {
        switch stopReason {
        case "max_tokens": "Gemini stopped because the answer reached the most it may write."
        case "max_turn_requests": "Gemini stopped because the answer took more steps than it may."
        case "refusal": "Gemini declined to answer this."
        default: nil
        }
    }

    // MARK: Options

    enum OptionKind {
        case model, thinking
    }

    /// The session's option of a kind: by its category (agy 1.5.23 says `model` and
    /// `thought_level`), else by its id.
    func option(_ kind: OptionKind) -> [String: Any]? {
        Self.option(kind, in: configOptions)
    }

    static func option(_ kind: OptionKind, in configOptions: [[String: Any]]) -> [String: Any]? {
        let category = kind == .model ? "model" : "thought_level"
        if let found = configOptions.first(where: { $0["category"] as? String == category }) { return found }
        return configOptions.first { option in
            let id = (option["id"] as? String ?? "").lowercased()
            switch kind {
            case .model: return id == "model"
            case .thinking: return id.contains("thought") || id.contains("thinking") || id.contains("effort")
            }
        }
    }

    /// Keeps the models a session offers, for the menu.
    static func keepModels(of configOptions: [[String: Any]], in defaults: UserDefaults) {
        guard let models = option(.model, in: configOptions) else { return }
        let values = values(of: models).map(\.value)
        guard !values.isEmpty else { return }
        defaults.set(values.joined(separator: "\n"), forKey: AssistantSettings.antigravityModelsKey)
    }

    /// An option's choices, flattened out of any groups.
    static func values(of option: [String: Any]) -> [(value: String, name: String)] {
        var found: [(String, String)] = []
        for item in option["options"] as? [[String: Any]] ?? [] {
            if let group = item["options"] as? [[String: Any]] {
                for inner in group { if let value = inner["value"] as? String { found.append((value, inner["name"] as? String ?? value)) } }
            } else if let value = item["value"] as? String {
                found.append((value, item["name"] as? String ?? value))
            }
        }
        return found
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

    /// The program's thinking level for one of the app's (`AssistantSession.Effort`).
    static func match(effort: String, in choices: [(value: String, name: String)]) -> String? {
        let words: [String] = switch effort.lowercased() {
        case "low": ["low"]
        case "medium": ["medium", "med"]
        case "high": ["high"]
        case "xhigh": ["xhigh", "x-high", "extra", "extra high", "extra_high", "extra-high"]
        case "max": ["max", "maximum"]
        default: []
        }
        guard !words.isEmpty else { return nil }
        let said = choices.map { ($0.value, [$0.value.lowercased(), $0.name.lowercased()]) }
        if let exact = said.first(where: { _, names in names.contains(where: words.contains) }) { return exact.0 }
        return said.first(where: { _, names in names.contains { name in words.contains { name.hasPrefix($0) } } })?.0
    }

    /// Sets the thinking level asked for, or the one the session started at for Default.
    private func applyEffort() async {
        guard let thinking = option(.thinking), let configID = thinking["id"] as? String else { return }
        let value: String?
        if let effort, !effort.isEmpty {
            value = Self.match(effort: effort, in: Self.values(of: thinking))
        } else {
            value = startingThought
        }
        guard let value, value != thinking["currentValue"] as? String else { return }
        // A level this model does not offer leaves the one it has.
        try? await setOption(configID, value)
    }

    private func setOption(_ configID: String, _ value: String) async throws {
        guard let sessionID else { return }
        let answer = try await setupRequest("session/set_config_option", ["sessionId": sessionID, "configId": configID, "value": value])
        if let options = answer["configOptions"] as? [[String: Any]] { configOptions = options }
    }

    // MARK: The program's messages

    private func notified(_ method: String, _ params: [String: Any]) {
        guard method == "session/update", let update = params["update"] as? [String: Any] else { return }
        switch update["sessionUpdate"] as? String {
        case "agent_message_chunk":
            if let text = Self.text(of: update["content"]), !text.isEmpty { emit(["type": "text", "delta": text]) }
        case "agent_thought_chunk":
            if !thoughtThisTurn {
                thoughtThisTurn = true
                emit(["type": "thinking"])
            }
            if let text = Self.text(of: update["content"]), !text.isEmpty { emit(["type": "thought", "delta": text]) }
        case "tool_call", "tool_call_update":
            noteToolCall(update)
        case "usage_update":
            sawUsageUpdateThisTurn = true
            emitUsage(update)
        default:
            break
        }
    }

    private func emitUsage(_ fields: [String: Any]) {
        let input = AssistantContextWindow.nonNegativeInt(fields["inputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(fields["input_tokens"])
        let output = AssistantContextWindow.nonNegativeInt(fields["outputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(fields["output_tokens"])
        let cached = AssistantContextWindow.nonNegativeInt(fields["cachedReadTokens"])
            ?? AssistantContextWindow.nonNegativeInt(fields["cached_read_tokens"])
        let used = AssistantContextWindow.nonNegativeInt(fields["used"])
            ?? AssistantContextWindow.nonNegativeInt(fields["totalTokens"])
            ?? ((input != nil || output != nil) ? (input ?? 0) + (output ?? 0) : nil)
        guard let used, used > 0 else { return }
        var payload: [String: Any] = ["type": "usage", "used": used]
        if let input { payload["input"] = input }
        if let output { payload["output"] = output }
        if let cached, cached > 0 { payload["cached"] = cached }
        if let limit = AssistantContextWindow.nonNegativeInt(fields["size"])
            ?? AssistantContextWindow.nonNegativeInt(fields["contextWindow"]), limit > 0 {
            payload["limit"] = limit
        }
        emit(payload)
    }

    private static func text(of content: Any?) -> String? {
        guard let content = content as? [String: Any], content["type"] as? String == "text" else { return nil }
        return content["text"] as? String
    }

    /// Keeps what an update says of a tool call, and announces one of the chat's own tools
    /// the first time it is recognized.
    private func noteToolCall(_ update: [String: Any]) {
        guard let id = update["toolCallId"] as? String else { return }
        var fields = seen[id] ?? [:]
        for (key, value) in update where !(value is NSNull) { fields[key] = value }
        seen[id] = fields
        guard !announcedIDs.contains(id), let name = chatTool(fields) else { return }
        announcedIDs.insert(id)
        announced.append((id, name, fields["rawInput"] as? [String: Any]))
        emit(["type": "tool_start", "name": name, "useId": id])
    }

    /// Which of the chat's tools an ACP tool call is, or nil when it is anything else. agy
    /// (1.5.23) names an MCP tool's call `mcp_<server>_<tool>` in a `name` field beside ACP's
    /// own, with kind `other` (and a title, "Run mcp_tango_edit_document", which is never
    /// read: only the program's own name for a tool it registered counts).
    func chatTool(_ fields: [String: Any]) -> String? {
        if let kind = fields["kind"] as? String, kind != "other" { return nil }
        guard let said = fields["name"] as? String else { return nil }
        return Self.toolName(in: said, names: toolServer.tools.compactMap { $0["name"] as? String })
    }

    /// The tool a call's `name` is: exactly `mcp_tango_<tool>`.
    static func toolName(in said: String, names: [String]) -> String? {
        let prefix = "mcp_\(ChatToolServer.name)_"
        guard said.hasPrefix(prefix) else { return nil }
        let tool = String(said.dropFirst(prefix.count))
        return names.first { $0 == tool }
    }

    private func asked(_ id: Any, _ method: String, _ params: [String: Any]) {
        switch method {
        case "session/request_permission":
            peer.respond(to: id, result: ["outcome": permission(params)])
        default:
            // fs/*, terminal/* and anything else: this client offers none of it.
            peer.fail(id, code: -32601, message: "Not supported: \(method)")
        }
    }

    /// Allows once a call of the chat's own tools; refuses everything else.
    func permission(_ params: [String: Any]) -> [String: Any] {
        let call = params["toolCall"] as? [String: Any] ?? [:]
        if call["toolCallId"] is String { noteToolCall(call) }
        var fields = (call["toolCallId"] as? String).flatMap { seen[$0] } ?? [:]
        for (key, value) in call where !(value is NSNull) { fields[key] = value }
        let options = params["options"] as? [[String: Any]] ?? []
        func option(_ kind: String) -> String? {
            options.first { $0["kind"] as? String == kind }?["optionId"] as? String
        }
        if chatTool(fields) != nil, let allow = option("allow_once") {
            return ["outcome": "selected", "optionId": allow]
        }
        if let reject = option("reject_once") ?? option("reject_always") {
            return ["outcome": "selected", "optionId": reject]
        }
        return ["outcome": "cancelled"]
    }

    // MARK: Tool calls

    /// A call the tool server received: handed to the app, answered by its `tool_result`.
    private func call(_ name: String, _ arguments: [String: Any]) async -> ChatToolServer.Result {
        guard !closed, !stoppedOnPurpose else { return ChatToolServer.Result(text: Self.stopped, isError: true) }
        let id = "call-\(nextCall)"
        nextCall += 1
        var message: [String: Any] = ["type": "tool_call", "id": id, "name": name, "input": arguments]
        if let useId = claim(name, arguments) { message["useId"] = useId }
        return await withCheckedContinuation { continuation in
            waiting[id] = continuation
            emit(message)
        }
    }

    /// The announced call this one is: the one of that name with the same input, else the
    /// oldest of that name (agy's `rawInput` holds a summary of its own, not the arguments).
    private func claim(_ name: String, _ arguments: [String: Any]) -> String? {
        let given = NSDictionary(dictionary: arguments)
        var at = announced.firstIndex { $0.name == name && $0.input.map { NSDictionary(dictionary: $0).isEqual(given) } == true }
        if at == nil { at = announced.firstIndex { $0.name == name } }
        guard let at else { return nil }
        return announced.remove(at: at).useId
    }

    /// Answers every call still waiting, as an error.
    private func release(_ text: String) {
        let left = waiting
        waiting = [:]
        for continuation in left.values { continuation.resume(returning: ChatToolServer.Result(text: text, isError: true)) }
    }

    // MARK: Closing

    private func lineClosed(status: Int32, detail: String) {
        closed = true
        let failed = status != 0 && !stoppedOnPurpose && !endedOnPurpose
        let problem = failed ? words(for: detail.isEmpty ? "The agent stopped (code \(status))." : detail) : nil
        peer.close(problem ?? "Antigravity stopped.")
        close()
        onClose?(problem)
    }

    /// Whether the program refused for want of a sign-in. agy 1.5.23 answers `session/new`
    /// signed out with ACP's `auth_required`: code -32000, "Authentication required". Other
    /// -32000 errors keep their own words.
    static func isSignedOut(_ error: Error) -> Bool {
        if let error = error as? JSONRPCError { return isSignedOut(error.message) }
        return isSignedOut(error.localizedDescription)
    }

    static func isSignedOut(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("authentication required") || lowered.contains("auth_required")
    }

    static func words(for error: Error) -> String {
        isSignedOut(error) ? signedOut : error.localizedDescription
    }

    static func words(for text: String) -> String {
        isSignedOut(text) ? signedOut : text
    }

    /// The words for a problem, forgetting that agy was found ready when it says it is signed
    /// out, so the next probe asks it again.
    private func words(for error: Error) -> String {
        if Self.isSignedOut(error) { Self.forgetReady(in: defaults) }
        return Self.words(for: error)
    }

    private func words(for text: String) -> String {
        if Self.isSignedOut(text) { Self.forgetReady(in: defaults) }
        return Self.words(for: text)
    }

    /// Forgets when a session last opened (`refreshedKey`): agy was found signed out or gone,
    /// so Welcome's probe (`WelcomeAIStatus.probeAntigravity`) asks it again.
    static func forgetReady(in defaults: UserDefaults) {
        defaults.removeObject(forKey: refreshedKey)
    }

    // MARK: The models, before any chat

    /// How opening a session went: it opened (agy is installed and signed in), agy refused
    /// for want of a sign-in, agy is not on this Mac, or it failed some other way (silent,
    /// ended, offline), which says nothing about the sign-in.
    enum SessionCheck: Equatable {
        case opened, signedOut, missing, failed
    }

    /// Opens a session with nothing in it, keeps the models it offers for the menu, and ends.
    /// Nothing is sent to a model. True when a session opened (agy is installed and signed in).
    func listModels() async -> Bool {
        await checkSession() == .opened
    }

    /// `listModels`, saying why a session did not open.
    func checkSession() async -> SessionCheck {
        guard let program = await findProgram() else {
            Self.forgetReady(in: defaults)
            return .missing
        }
        defer { stop() }
        do {
            let folder = try makeFolder()
            self.folder = folder
            try line.launch(
                program, arguments: Self.arguments, in: folder,
                environment: ProcessTransport.programEnvironment(program, node: nil)
            )
            _ = try await setupRequest("initialize", Self.initializeParams)
            let answer = try await setupRequest("session/new", ["cwd": folder.path, "mcpServers": [[String: Any]]()])
            guard answer["sessionId"] is String else {
                Self.forgetReady(in: defaults)
                return .failed
            }
            Self.keepModels(of: answer["configOptions"] as? [[String: Any]] ?? [], in: defaults)
            defaults.set(Date().timeIntervalSince1970, forKey: Self.refreshedKey)
            return .opened
        } catch {
            // Not ready, whatever the reason: the next probe asks again.
            Self.forgetReady(in: defaults)
            return Self.isSignedOut(error) ? .signedOut : .failed
        }
    }

    /// Asks this Mac's `agy` which models its account offers, and keeps them for the menu
    /// (`AssistantSettings.antigravityModelsKey`): it starts, opens a session in an empty
    /// folder of its own and ends, sending no prompt, within `setupTimeout` a request. True
    /// when a session opened, so Antigravity is installed and signed in.
    @discardableResult
    static func refreshModels(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> Bool {
        await checkSession(defaults: defaults, setupTimeout: setupTimeout) == .opened
    }

    /// `refreshModels`, saying why a session did not open.
    static func checkSession(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> SessionCheck {
        let transport = AntigravityTransport(line: JSONLineProcess(), defaults: defaults, setupTimeout: setupTimeout)
        return await transport.checkSession()
    }
}
