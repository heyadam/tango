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
/// a `ChatToolServer` it is given as an HTTP MCP server, loaded up front (agy 1.5.26 otherwise
/// loads them lazily through `call_mcp_tool`); a permission request for anything else is
/// refused, and it may not read or write the app's files or run its terminals (no `fs` or
/// `terminal` capability). Its environment and account words are `AntigravityAccount`'s.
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
    static let signedOut = AntigravityAccount.signedOut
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
    let findProgram: () async -> URL?
    let makeFolder: () throws -> URL
    let defaults: UserDefaults
    /// How long each setup request (`initialize`, `session/new`, an option) may take. Never
    /// applied to a prompt or a tool call, which may wait minutes for the person.
    private let setupTimeout: TimeInterval
    /// Where agy keeps its conversations, for removing a probe's (`AntigravityAccount.homes`).
    let agyHomes: [URL]
    let peer = JSONRPCPeer(includesVersion: true)
    let toolServer: ChatToolServer

    var folder: URL?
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
    /// The launch's own temporary folder, removed once the program has gone.
    private var temporary: URL?
    var launchedLine = false
    var lineEnded = false
    /// Whether the program takes pictures in a prompt.
    private var takesImages = true
    /// The session's options (model, thinking level), as the program last listed them.
    private(set) var configOptions: [[String: Any]] = []
    /// The thinking level asked for, applied before each turn; nil is the program's own.
    private var effort: String?
    /// The thinking level the session started at: what Default goes back to.
    private var startingThought: String?
    private var thoughtThisTurn = false
    /// Turns made but not yet sent, and those of them stopped before they could be.
    private var unsent: Set<Int> = []
    private var stoppedUnsent: Set<Int> = []
    private var nextTurn = 1
    /// The ACP tool calls seen this turn, by id: what each update said, merged, less what they
    /// carried back (`content`, `rawOutput`), which may be megabytes of pictures.
    private(set) var seen: [String: [String: Any]] = [:]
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
        setupTimeout: TimeInterval = 45,
        agyHomes: [URL] = AntigravityAccount.homes
    ) {
        self.line = line
        self.findProgram = findProgram
        self.makeFolder = makeFolder
        self.defaults = defaults
        self.toolServer = toolServer
        self.setupTimeout = setupTimeout
        self.agyHomes = agyHomes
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
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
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
            try launch(program, in: folder)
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

    /// Starts the program in a folder, in an environment of its own. For a real `JSONLineProcess`,
    /// `Foundation.Process`'s termination handler owns `TMPDIR` removal so it runs even if the
    /// transport is released before the child exits.
    func launch(_ program: URL, in folder: URL) throws {
        let temp = AntigravityAccount.makeTemporaryFolder()
        let processLine = line as? JSONLineProcess
        if let processLine, let temp {
            processLine.onProcessExit = { try? FileManager().removeItem(at: temp) }
            temporary = nil
        } else {
            temporary = temp
        }
        do {
            try line.launch(program, arguments: Self.arguments, in: folder, environment: AntigravityAccount.environment(for: program, temporary: temp))
            launchedLine = true
        } catch {
            processLine?.onProcessExit = nil
            temporary = nil
            if let temp { try? FileManager.default.removeItem(at: temp) }
            throw error
        }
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
    func setupRequest(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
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
            var text = message["text"] as? String ?? ""
            // A model that takes no pictures is told of them instead (as in a prompt).
            if !takesImages, !images.isEmpty { text += "\n(\(images.count) picture(s) could not be shown to this model.)" }
            continuation.resume(returning: ChatToolServer.Result(
                text: text,
                images: takesImages ? images.enumerated().map { index, data in (data, index < types.count ? types[index] : Self.mediaType(of: data)) } : [],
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

    /// A base64 picture's type, from its first bytes.
    static func mediaType(of base64: String) -> String {
        Data(base64Encoded: String(base64.prefix(16))).map(AssistantToolResult.mediaType(for:)) ?? "image/png"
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
                // agy 1.5.26 loads a client's MCP tools lazily unless told to load them up front.
                "_meta": ["antigravity": ["eagerMcpServers": [ChatToolServer.name]]],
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
        line.onClose = { [weak self] _, _ in self?.lineEnded = true }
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
                let details = [answer["error"], answer["_meta"]].compactMap { $0 }
                if let problem = AntigravityAccount.problem(stopReason: answer["stopReason"] as? String, details: details) {
                    self.emit(["type": "error", "message": problem])
                }
            } catch {
                self.emit(["type": "error", "message": self.words(for: error)])
            }
            self.announced.removeAll()
            self.seen.removeAll()
            self.emit(["type": "done"])
        }
    }

    /// What a turn's end says went wrong, if anything (`AntigravityAccount.problem`).
    static func problem(stopReason: String?) -> String? {
        AntigravityAccount.problem(stopReason: stopReason)
    }

    // MARK: Options (`ACPConfigOptions`)

    typealias OptionKind = ACPConfigOptions.OptionKind

    func option(_ kind: OptionKind) -> [String: Any]? {
        ACPConfigOptions.option(kind, in: configOptions)
    }

    static func option(_ kind: OptionKind, in configOptions: [[String: Any]]) -> [String: Any]? {
        ACPConfigOptions.option(kind, in: configOptions)
    }

    @discardableResult
    static func keepModels(of configOptions: [[String: Any]], in defaults: UserDefaults) -> Bool {
        ACPConfigOptions.keepModels(of: configOptions, in: defaults)
    }

    static func values(of option: [String: Any]) -> [(value: String, name: String)] {
        ACPConfigOptions.values(of: option)
    }

    static func match(model: String, in values: [String]) -> String? {
        ACPConfigOptions.match(model: model, in: values)
    }

    static func match(effort: String, in choices: [(value: String, name: String)]) -> String? {
        ACPConfigOptions.match(effort: effort, in: choices)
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
        // A level this model does not offer, and none below it, leaves the one it has.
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
        case "config_option_update":
            // The options changed on the program's side (e.g., model fallback or offered levels).
            guard let options = update["configOptions"] as? [[String: Any]] else { return }
            let previousModel = option(.model)?["currentValue"] as? String
            configOptions = options
            if let updatedModel = option(.model)?["currentValue"] as? String, !updatedModel.isEmpty, updatedModel != previousModel {
                emit(["type": "model", "model": updatedModel])
            }
            if let thinking = option(.thinking) {
                if let start = startingThought, !Self.values(of: thinking).contains(where: { $0.value == start }) {
                    startingThought = thinking["currentValue"] as? String
                }
            } else {
                startingThought = nil
            }
        default:
            break
        }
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
        for (key, value) in update where !(value is NSNull) && !Self.carriedBack.contains(key) { fields[key] = value }
        seen[id] = fields
        guard !announcedIDs.contains(id), let name = chatTool(fields) else { return }
        announcedIDs.insert(id)
        let input = fields["rawInput"] as? [String: Any]
        announced.append((id, name, Self.isLazyCall(fields) ? input?["Arguments"] as? [String: Any] : input))
        emit(["type": "tool_start", "name": name, "useId": id])
    }

    /// What a tool call's updates carry back, never read and not kept.
    static let carriedBack: Set<String> = ["content", "rawOutput"]

    /// Which of the chat's tools an ACP tool call is, or nil when it is anything else. agy
    /// (1.5.23) names an MCP tool's call `mcp_<server>_<tool>` in a `name` field beside ACP's
    /// own, with kind `other` (and a title, "Run mcp_tango_edit_document", which is never
    /// read: only the program's own name for a tool it registered counts). agy 1.5.26 may
    /// instead reach one lazily through its `call_mcp_tool` (kind `execute`), whose input names
    /// the server and tool: ours only when it names this server and a tool it has.
    func chatTool(_ fields: [String: Any]) -> String? {
        let names = toolServer.tools.compactMap { $0["name"] as? String }
        if Self.isLazyCall(fields) {
            let input = fields["rawInput"] as? [String: Any] ?? [:]
            guard input["ServerName"] as? String == ChatToolServer.name, let tool = input["ToolName"] as? String else { return nil }
            return names.first { $0 == tool }
        }
        if let kind = fields["kind"] as? String, kind != "other" { return nil }
        guard let said = fields["name"] as? String else { return nil }
        return Self.toolName(in: said, names: names)
    }

    /// Whether the program's own name for a call is its lazy MCP call (never the title).
    static func isLazyCall(_ fields: [String: Any]) -> Bool {
        fields["name"] as? String == "call_mcp_tool"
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
        lineEnded = true
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
        temporary = nil
        let failed = status != 0 && !stoppedOnPurpose && !endedOnPurpose
        let problem = failed ? words(for: detail.isEmpty ? "The agent stopped (code \(status))." : detail) : nil
        peer.close(problem ?? "Antigravity stopped.")
        close()
        onClose?(problem)
    }

    static func isSignedOut(_ error: Error) -> Bool { AntigravityAccount.isSignedOut(error) }
    static func isSignedOut(_ text: String) -> Bool { AntigravityAccount.isSignedOut(text) }
    static func words(for error: Error) -> String { AntigravityAccount.words(for: error) }
    static func words(for text: String) -> String { AntigravityAccount.words(for: text) }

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
}
