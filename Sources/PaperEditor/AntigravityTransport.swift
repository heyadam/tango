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
/// `agy acp` speaks the Agent Client Protocol (JSON-RPC over its pipes). It has its own tools,
/// but runs in an empty folder of the chat's own (`ProcessTransport.chatFolder`), sandboxed,
/// and is allowed only the chat's tools: those come from a `ChatToolServer` it is given as an
/// HTTP MCP server, every other tool's permission request is refused, and it may not read or
/// write the app's files or run its terminals (no `fs` or `terminal` capability). It has no
/// system prompt option, so the prompt is the workspace's `AGENTS.md`.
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
    /// `acp` runs the program as an ACP agent over its pipes. `--process-per-session` is what
    /// its docs say an HTTP MCP server from the client needs; `--sandbox` keeps whatever it
    /// runs in the system's containment; telemetry stays off.
    static let arguments = ["acp", "--process-per-session", "--disable-telemetry", "--sandbox"]

    private let line: AntigravityLine
    private let findProgram: () async -> URL?
    private let makeFolder: () throws -> URL
    private let defaults: UserDefaults
    let peer = JSONRPCPeer(includesVersion: true)
    let toolServer: ChatToolServer

    private(set) var folder: URL?
    private var initialized = false
    private(set) var sessionID: String?
    private var creatingSession = false
    /// Messages waiting for the session: never dropped.
    private var queued: [[String: Any]] = []
    private var stoppedOnPurpose = false
    private var closed = false
    /// Why the session could not be made, said to each message after.
    private var failure: String?
    /// Whether the program takes pictures in a prompt.
    private var takesImages = true
    /// The session's options (model, thinking level), as the program last listed them.
    private(set) var configOptions: [[String: Any]] = []
    /// The thinking level asked for, applied before each turn.
    private var effort: String?
    private var thoughtThisTurn = false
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
        toolServer: ChatToolServer = ChatToolServer()
    ) {
        self.line = line
        self.findProgram = findProgram
        self.makeFolder = makeFolder
        self.defaults = defaults
        self.toolServer = toolServer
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
        guard let program = await findProgram() else { throw AssistantSetupError(message: Self.notFound) }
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
            let answer = try await peer.request("initialize", [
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
            ])
            let capabilities = answer["agentCapabilities"] as? [String: Any] ?? [:]
            let prompts = capabilities["promptCapabilities"] as? [String: Any]
            takesImages = prompts?["image"] as? Bool ?? false
        } catch {
            close()
            if error is CancellationError { throw error }
            throw AssistantSetupError(message: Self.words(for: error))
        }
        initialized = true
        pump()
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
            if type == "start", sessionID == nil, failure == nil {
                queued.removeFirst()
                creatingSession = true
                Task { [weak self] in
                    await self?.createSession(message)
                    self?.creatingSession = false
                    self?.pump()
                }
                return
            }
            guard sessionID != nil || failure != nil else { return }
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

    private func createSession(_ start: [String: Any]) async {
        guard let folder, let url = toolServer.url else { return }
        toolServer.tools = ChatRequest.sidecarTools(
            agents: start["agents"] as? Bool ?? false, questions: start["questions"] as? Bool ?? false
        )
        effort = start["effort"] as? String
        do {
            // The program has no option for a system prompt; it reads the workspace's AGENTS.md.
            try Data((start["systemPrompt"] as? String ?? "").utf8).write(to: folder.appendingPathComponent("AGENTS.md"), options: .atomic)
            let answer = try await peer.request("session/new", [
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
            if let models = option(.model) {
                let values = Self.values(of: models).map(\.value)
                if !values.isEmpty { defaults.set(values.joined(separator: "\n"), forKey: AssistantSettings.antigravityModelsKey) }
                if let wanted = start["model"] as? String, let value = Self.match(model: wanted, in: values),
                   value != models["currentValue"] as? String, let configID = models["id"] as? String {
                    try? await setOption(configID, value)
                }
            }
            await applyEffort()
            let model = option(.model)?["currentValue"] as? String ?? start["model"] as? String
            if let model { emit(["type": "model", "model": model]) }
        } catch {
            failure = Self.words(for: error)
            // Said by the turn waiting for it, if one is, else now.
            if !queued.contains(where: { $0["type"] as? String == "user" }) {
                emit(["type": "error", "message": failure ?? ""])
            }
        }
    }

    private func prompt(_ message: [String: Any]) {
        guard let sessionID else {
            emit(["type": "error", "message": failure ?? "Antigravity has no conversation open."])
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
        Task { [weak self] in
            guard let self else { return }
            await self.applyEffort()
            do {
                let answer = try await self.peer.request("session/prompt", ["sessionId": sessionID, "prompt": blocks])
                if let problem = Self.problem(stopReason: answer["stopReason"] as? String) {
                    self.emit(["type": "error", "message": problem])
                }
            } catch {
                self.emit(["type": "error", "message": Self.words(for: error)])
            }
            self.announced.removeAll()
            self.emit(["type": "done"])
        }
    }

    /// What a turn's end says went wrong, if anything: nothing for an answer finished or
    /// stopped by the person.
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

    /// The session's option of a kind: by its category, else by its id.
    func option(_ kind: OptionKind) -> [String: Any]? {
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

    /// The program's model for one of the app's Gemini ids: the same, else the first that
    /// begins with it (the program may add a suffix).
    static func match(model: String, in values: [String]) -> String? {
        let wanted = model.lowercased()
        return values.first { $0.lowercased() == wanted } ?? values.first { $0.lowercased().hasPrefix(wanted) }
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

    private func applyEffort() async {
        guard let effort, !effort.isEmpty, let thinking = option(.thinking), let configID = thinking["id"] as? String,
              let value = Self.match(effort: effort, in: Self.values(of: thinking)),
              value != thinking["currentValue"] as? String else { return }
        try? await setOption(configID, value)
    }

    private func setOption(_ configID: String, _ value: String) async throws {
        guard let sessionID else { return }
        let answer = try await peer.request("session/set_config_option", ["sessionId": sessionID, "configId": configID, "value": value])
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
        for (key, value) in update where !(value is NSNull) { fields[key] = value }
        seen[id] = fields
        guard !announcedIDs.contains(id), let name = chatTool(fields) else { return }
        announcedIDs.insert(id)
        announced.append((id, name, fields["rawInput"] as? [String: Any]))
        emit(["type": "tool_start", "name": name, "useId": id])
    }

    /// Which of the chat's tools an ACP tool call is, or nil when it is one of the program's
    /// own. The protocol has no field naming an MCP server, so it is read from the call's
    /// `name` or `title`, which must be the tool's name, alone or after the server's
    /// (`tango__edit_document`, `mcp_tango_edit_document`, `tango/edit_document`…), possibly
    /// followed by a space, colon or bracket. A call the program says reads, edits, deletes,
    /// moves, searches, runs or fetches is never one.
    func chatTool(_ fields: [String: Any]) -> String? {
        if let kind = fields["kind"] as? String, !["other", "think"].contains(kind) { return nil }
        let names = toolServer.tools.compactMap { $0["name"] as? String }.sorted { $0.count > $1.count }
        for key in ["name", "title"] {
            guard let said = fields[key] as? String else { continue }
            if let name = Self.toolName(in: said, names: names) { return name }
        }
        return nil
    }

    static func toolName(in said: String, names: [String]) -> String? {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let server = ChatToolServer.name
        for name in names {
            let lowered = name.lowercased()
            var forms = [lowered]
            for separator in ["__", "_", "/", ".", ":", "-"] { forms.append(server + separator + lowered) }
            forms += ["mcp__\(server)__\(lowered)", "mcp_\(server)_\(lowered)", "mcp/\(server)/\(lowered)"]
            for form in forms {
                if text == form { return name }
                if text.hasPrefix(form), let next = text.dropFirst(form.count).first, [" ", "(", ":"].contains(next) { return name }
            }
        }
        return nil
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
    /// oldest of that name.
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
        let failed = status != 0 && !stoppedOnPurpose
        let problem = failed ? Self.words(for: detail.isEmpty ? "The agent stopped (code \(status))." : detail) : nil
        peer.close(problem ?? "Antigravity stopped.")
        close()
        onClose?(problem)
    }

    /// Whether the program refused for want of a sign-in (ACP's `auth_required`).
    static func isSignedOut(_ error: Error) -> Bool {
        if let error = error as? JSONRPCError, error.code == -32000 { return true }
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
}
