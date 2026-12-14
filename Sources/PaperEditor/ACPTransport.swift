import Foundation

/// A program spoken to in lines of JSON, as `ACPTransport` needs one: `JSONLineProcess` in the
/// app, a fake in tests.
protocol ACPLine: AnyObject {
    var onLine: (([String: Any]) -> Void)? { get set }
    var onClose: ((_ status: Int32, _ errors: String) -> Void)? { get set }
    func launch(_ executable: URL, arguments: [String], in directory: URL?, environment: [String: String]?) throws
    func send(_ object: [String: Any])
    func stop()
}

/// The name the line had when Antigravity was its only program.
typealias AntigravityLine = ACPLine

extension JSONLineProcess: ACPLine {}

/// A model through an agent program signed in on this Mac that speaks the Agent Client
/// Protocol (JSON-RPC over its pipes), in place of a key.
///
/// The program runs in an empty folder of the chat's own (`ProcessTransport.chatFolder`). The
/// chat's tools come from a `ChatToolServer` it is given as an HTTP MCP server; a permission
/// request for anything else is refused, and it may not read or write the app's files or run
/// its terminals (no `fs` or `terminal` capability).
///
/// This translates both ways between ACP and the assistant's line (`Assistant/sidecar.mjs`
/// lists its messages): `start` makes the session, `user` is a prompt, `session/update`s are
/// text, thoughts and tool starts, and the tool server's calls are `tool_call`s answered by
/// `tool_result`.
///
/// What differs from one program to another is a subclass's (`AntigravityTransport`): it
/// overrides the members under "The program" below. Each has the plainest ACP behaviour by
/// default; the ones a program must supply say so.
public class ACPTransport: AssistantTransport {
    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?

    static let stopped = "Stopped by the user."

    let line: ACPLine
    private let findProgram: (() async -> URL?)?
    private let makeFolder: () throws -> URL
    let defaults: UserDefaults
    /// How long each setup request (`initialize`, `session/new`, an option) may take. Never
    /// applied to a prompt or a tool call, which may wait minutes for the person.
    private let setupTimeout: TimeInterval
    let peer = JSONRPCPeer(includesVersion: true)
    let toolServer: ChatToolServer

    private(set) var folder: URL?
    /// The program found by `start` (launched there or with the session, `launchesWithSession`)
    /// or by `checkSession`.
    private(set) var program: URL?
    private var initialized = false
    private(set) var sessionID: String?
    private var creatingSession = false
    /// Messages waiting for the session: never dropped.
    private var queued: [[String: Any]] = []
    private var stoppedOnPurpose = false
    /// The line was ended by this side, not by the program failing: its exit says nothing.
    private var endedOnPurpose = false
    private(set) var closed = false
    /// The program has gone: nothing more can be said to it.
    private var programEnded = false
    /// `sessionEnding` has been called.
    private var sessionEndSaid = false
    /// A request `askBeforeStopping` wrote as the line ended, which the program is stopped
    /// once it has answered, and how long it is given.
    private var lastRequest: (id: String, grace: TimeInterval)?
    /// The program is to be stopped when it has answered `lastRequest`, not before.
    private var stoppingLater = false
    /// A setup request went unanswered past its deadline: the program is given up.
    private(set) var gaveUp = false
    /// Whether the program takes pictures in a prompt, whatever the model
    /// (`promptCapabilities.image` in its answer to `initialize`).
    private(set) var agentTakesImages = true
    /// The session's options (model, thinking level), as the program last listed them.
    var configOptions: [[String: Any]] = []
    /// The thinking level asked for, applied before each turn; nil is the program's own.
    private var effort: String?
    /// The thinking level the session started at: what Default goes back to.
    var startingThought: String?
    private var thoughtThisTurn = false
    /// Whether the program said how full the context is during this turn (`usage_update`).
    private var sawUsageUpdateThisTurn = false
    /// Turns made but not yet sent, and those of them stopped before they could be.
    private var unsent: Set<Int> = []
    private var stoppedUnsent: Set<Int> = []
    private var nextTurn = 1
    /// The ACP tool calls seen, by id: what each update said, merged.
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

    /// `findProgram` nil looks for `executable` (`ProcessTransport.findProgram`).
    required init(
        line: ACPLine,
        findProgram: (() async -> URL?)? = nil,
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
        if !stoppingLater { line.stop() }
        toolServer.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: The program

    /// The program's name in what the chat says ("Antigravity stopped.", "Antigravity did not
    /// start a conversation."). Each program supplies it.
    class var programName: String { "The agent" }

    /// Who a turn's stop reason says stopped (`problem(stopReason:)`): the models' name.
    class var answererName: String { programName }

    /// The executable's name, looked for with `ProcessTransport.findProgram`. Each program
    /// supplies it.
    class var executable: String { programName.lowercased() }

    /// Whether the program needs Node.js on its PATH (`ProcessTransport.programEnvironment`),
    /// as a program installed with npm does.
    class var needsNode: Bool { false }

    /// Whether the program is launched only when the session is made (`start` arrives), with
    /// the system prompt known, rather than in `start(progress:)`. Then `start(progress:)` only
    /// finds the program and starts the tool server, and launching, `initialize` and
    /// `session/new` happen together, a failure of any of them said as a session's is.
    class var launchesWithSession: Bool { false }

    /// Words for a program not found on this Mac, saying where to get it.
    class var notFound: String { "\(programName) was not found on this Mac." }

    /// Words for a program that refused for want of a sign-in (`isSignedOut`).
    class var signedOut: String { "\(programName) is not signed in on this Mac." }

    /// Words for a program that left a setup request unanswered past its deadline.
    class var silent: String { "\(programName) did not answer. Try again." }

    /// The defaults key the menu reads this program's models from (`keepModels`); nil keeps none.
    class var menuModelsKey: String? { nil }

    /// When the models were last listed by a session that opened (a `Date`'s seconds): what
    /// Welcome's probe reads to skip asking again within the hour.
    class var refreshedKey: String { "assistant\(programName)ModelsRefreshed" }

    /// The models kept for the menu out of the values of the session's model option, as they
    /// are stored: all of them by default.
    class func menuModels(from values: [String]) -> [String] { values }

    /// What the program is launched with, at launch, with the chat's folder, the tool server's
    /// address and the system prompt when they are known.
    struct Launch {
        var folder: URL
        /// Nil when listing the models (`checkSession`), which serves no tools.
        var toolServer: ToolServerAddress?
        /// Known only when the program launches with the session (`launchesWithSession`).
        var systemPrompt: String?
    }

    /// Where the chat's tool server listens and what it asks of a caller.
    struct ToolServerAddress {
        var url: URL
        /// The `Authorization` header's value.
        var authorization: String
    }

    /// The arguments the program is launched with.
    func launchArguments(_ launch: Launch) -> [String] { [] }

    /// Environment variables added to the program's own (`ProcessTransport.programEnvironment`),
    /// replacing any of the same name.
    func launchEnvironment(_ launch: Launch) -> [String: String] { [:] }

    /// The beginnings of names of variables left out of the environment the program inherits,
    /// before `launchEnvironment` is added: settings of its own that the person's shell may
    /// carry. None by default.
    class var clearedEnvironment: [String] { [] }

    /// The environment the program is launched with: this app's (`ProcessTransport.programEnvironment`),
    /// less what `clearedEnvironment` names, with `launchEnvironment` added.
    final func environment(inherited: [String: String], _ launch: Launch) -> [String: String] {
        let cleared = Self.clearedEnvironment
        var environment = inherited.filter { name, _ in !cleared.contains { name.hasPrefix($0) } }
        environment.merge(launchEnvironment(launch)) { $1 }
        return environment
    }

    /// Writes what the program reads from the chat's folder, before `session/new`.
    func writeFiles(in folder: URL, systemPrompt: String) throws {}

    /// The `session/new` params: the folder, and the tool server as an HTTP MCP server when
    /// there is one. A program may leave the server out (given another way) or add fields.
    func sessionParams(folder: URL, toolServer: ToolServerAddress?) -> [String: Any] {
        var servers: [[String: Any]] = []
        if let toolServer {
            servers.append([
                "type": "http",
                "name": ChatToolServer.name,
                "url": toolServer.url.absoluteString,
                "headers": [["name": "Authorization", "value": toolServer.authorization]],
            ])
        }
        return ["cwd": folder.path, "mcpServers": servers]
    }

    /// Checks the session just made, before its model is chosen or any prompt is sent: throwing
    /// fails the session, the error said as `sessionFailed` says it.
    func verifySession(_ answer: [String: Any]) async throws {}

    /// Chooses the model `start` asked for, and says which answers with a `model` message.
    /// Throwing fails the session instead (a program that must not answer on another model).
    /// By default nothing is chosen and the program's own model is said.
    func chooseModel(_ wanted: String?) async throws {
        if let current = option(.model)?["currentValue"] as? String {
            emit(["type": "model", "model": current])
        } else if let wanted {
            emit(["type": "model", "model": wanted])
        }
    }

    /// Which of the chat's tools an ACP tool call is, or nil when it is anything else, given
    /// every field its updates have said, merged. Only a call this names is announced, matched
    /// to the tool server's call and allowed. Each program supplies it; by default nothing is.
    func chatTool(_ fields: [String: Any]) -> String? { nil }

    /// Whether the pictures in a prompt go to the current model, rather than a line saying
    /// one could not be shown.
    var sendsPictures: Bool { agentTakesImages }

    /// Words for a prompt the program failed.
    func words(forPrompt error: Error) -> String { words(for: error) }

    /// Words for a session that could not be made, which may ask the program more first.
    func words(forSession error: Error) async -> String { words(for: error) }

    /// The text of a prompt as the program is sent it: the person's, by default.
    func promptText(_ text: String) -> String { text }

    /// Called once, while the program is still running, when this side ends the line on a
    /// session it made (stopped, failed, or listed): a request or notification sent here is
    /// written before the program is stopped, and its answer is not waited for, unless it is
    /// sent with `askBeforeStopping`. Not called when the transport is let go without `stop()`,
    /// as nothing can be written then.
    func sessionEnding(_ sessionID: String) {}

    /// Asks the program something as the line ends (from `sessionEnding`), and stops it once it
    /// has answered, or after `grace`, rather than at once: a program stopped at once may not
    /// have done what it was asked. The answer is not read.
    final func askBeforeStopping(_ method: String, _ params: [String: Any], grace: TimeInterval = 2) {
        let id = "tango-ending-\(UUID().uuidString)"
        line.send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        lastRequest = (id, grace)
    }

    /// Whether the program refused for want of a sign-in: ACP's `auth_required`. agy 1.5.23
    /// answers `session/new` signed out with it: code -32000, "Authentication required".
    /// Other -32000 errors keep their own words.
    class func isSignedOut(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("authentication required") || lowered.contains("auth_required")
    }

    /// What a turn's end says went wrong, if anything: nothing for an answer finished or
    /// stopped by the person (`cancelled`).
    class func problem(stopReason: String?) -> String? {
        switch stopReason {
        case "max_tokens": "\(answererName) stopped because the answer reached the most it may write."
        case "max_turn_requests": "\(answererName) stopped because the answer took more steps than it may."
        case "refusal": "\(answererName) declined to answer this."
        default: nil
        }
    }

    // MARK: Starting

    public func start(progress: @escaping (String) -> Void) async throws {
        let found: URL? = if let findProgram { await findProgram() } else { await ProcessTransport.findProgram(Self.executable) }
        guard let program = found else {
            Self.forgetReady(in: defaults)
            throw AssistantSetupError(message: Self.notFound)
        }
        self.program = program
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
            if !Self.launchesWithSession {
                try await launch(program, Launch(folder: folder, toolServer: toolServerAddress))
            }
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

    private var toolServerAddress: ToolServerAddress? {
        toolServer.url.map { ToolServerAddress(url: $0, authorization: toolServer.authorization) }
    }

    /// Launches the program in the chat's folder and says hello (`initialize`), noting whether
    /// it takes pictures.
    private func launch(_ program: URL, _ launch: Launch) async throws {
        let node = Self.needsNode ? try await ProcessTransport.findNode() : nil
        let environment = environment(inherited: ProcessTransport.programEnvironment(program, node: node), launch)
        try line.launch(program, arguments: launchArguments(launch), in: launch.folder, environment: environment)
        let answer = try await setupRequest("initialize", Self.initializeParams)
        let capabilities = answer["agentCapabilities"] as? [String: Any] ?? [:]
        let prompts = capabilities["promptCapabilities"] as? [String: Any]
        agentTakesImages = prompts?["image"] as? Bool ?? false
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
        endSession()
        release(Self.stopped)
        if let last = lastRequest {
            lastRequest = nil
            stoppingLater = true
            Self.stop(line, whenAnswered: last.id, within: last.grace)
        } else if !stoppingLater {
            line.stop()
        }
        toolServer.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    /// Stops the program once it has answered the request `id`, or after `grace`, whichever
    /// comes first, whatever becomes of the transport meanwhile. Then the line's reader is put
    /// back and the wait ended, so nothing holds the line any more.
    private static func stop(_ line: ACPLine, whenAnswered id: String, within grace: TimeInterval) {
        final class Once {
            var done = false
            var timer: Task<Void, Never>?
        }
        let once = Once()
        let reader = line.onLine
        let finish = { [weak line] in
            guard !once.done else { return }
            once.done = true
            once.timer?.cancel()
            once.timer = nil
            line?.onLine = reader
            line?.stop()
        }
        line.onLine = { message in
            reader?(message)
            if message["method"] == nil, message["id"] as? String == id { finish() }
        }
        // The line is held until the program is stopped, however long the transport lasts.
        once.timer = Task {
            try? await Task.sleep(for: .seconds(grace))
            withExtendedLifetime(line) { finish() }
        }
    }

    /// Gives the program its last word on the session (`sessionEnding`), once, while it runs.
    private func endSession() {
        guard !programEnded, !sessionEndSaid, let sessionID else { return }
        sessionEndSaid = true
        sessionEnding(sessionID)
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
            var text = message["text"] as? String ?? ""
            let images = message["images"] as? [String] ?? []
            let types = message["imageMediaTypes"] as? [String] ?? []
            if !sendsPictures, !images.isEmpty { text += "\n(\(images.count) picture(s) could not be shown to this model.)" }
            continuation.resume(returning: ChatToolServer.Result(
                text: text,
                images: sendsPictures ? images.enumerated().map { index, data in (data, index < types.count ? types[index] : "image/jpeg") } : [],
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

    func emit(_ message: [String: Any]) {
        onMessage?(message)
    }

    // MARK: The session

    private func createSession(_ start: [String: Any]) async {
        guard let folder, let address = toolServerAddress else {
            sessionFailed("\(Self.programName)'s chat could not be set up. Try again.")
            return
        }
        toolServer.tools = ChatRequest.sidecarTools(
            agents: start["agents"] as? Bool ?? false, questions: start["questions"] as? Bool ?? false
        )
        effort = start["effort"] as? String
        do {
            let prompt = start["systemPrompt"] as? String ?? ""
            try writeFiles(in: folder, systemPrompt: prompt)
            if Self.launchesWithSession {
                guard let program else { throw AssistantSetupError(message: Self.notFound) }
                try await launch(program, Launch(folder: folder, toolServer: address, systemPrompt: prompt))
            }
            let answer = try await setupRequest("session/new", sessionParams(folder: folder, toolServer: address))
            guard let id = answer["sessionId"] as? String else {
                throw AssistantSetupError(message: "\(Self.programName) did not start a conversation.")
            }
            sessionID = id
            configOptions = answer["configOptions"] as? [[String: Any]] ?? []
            Self.keepModels(of: configOptions, in: defaults)
            try await verifySession(answer)
            try await chooseModel(start["model"] as? String)
            startingThought = option(.thinking)?["currentValue"] as? String
            await applyEffort()
            if gaveUp { throw JSONRPCError(code: 0, message: Self.silent) }
        } catch {
            sessionFailed(await words(forSession: error))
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
        endSession()
        closed = true
        endedOnPurpose = true
        line.onClose = nil
        peer.close("\(Self.programName) stopped.")
        close()
        onClose?(nil)
    }

    private func prompt(_ message: [String: Any]) {
        guard let sessionID else {
            emit(["type": "error", "message": "\(Self.programName) has no conversation open."])
            emit(["type": "done"])
            return
        }
        var blocks: [[String: Any]] = [["type": "text", "text": promptText(message["text"] as? String ?? "")]]
        for picture in message["images"] as? [[String: Any]] ?? [] {
            guard let data = picture["data"] as? String else { continue }
            if sendsPictures {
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
                if let problem = Self.turnProblem(stopReason: answer["stopReason"] as? String, error: answer["error"], meta: answer["_meta"]) {
                    self.emit(["type": "error", "message": problem])
                }
            } catch {
                self.emit(["type": "error", "message": self.words(forPrompt: error)])
            }
            self.announced.removeAll()
            self.seen.removeAll()
            self.emit(["type": "done"])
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

    /// Keeps the models a session offers, for the menu (`menuModels(from:)`, under `menuModelsKey`).
    class func keepModels(of configOptions: [[String: Any]], in defaults: UserDefaults) {
        guard let key = menuModelsKey, let models = option(.model, in: configOptions) else { return }
        let values = menuModels(from: values(of: models).map(\.value))
        guard !values.isEmpty else { return }
        defaults.set(values.joined(separator: "\n"), forKey: key)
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

    /// The program's thinking level for one of the app's (`AssistantSession.Effort`).
    class func match(effort: String, in choices: [(value: String, name: String)]) -> String? {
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

    /// Sets one of the session's options (`session/set_config_option`), keeping the options
    /// the program lists back.
    func setOption(_ configID: String, _ value: String) async throws {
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
            configOptionsUpdated(update)
        }
    }

    /// Says how full the context is (`usage`), from a `usage_update` or a prompt's `usage`.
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
        for (key, value) in update where !(value is NSNull) && keepsToolField(key) { fields[key] = value }
        seen[id] = fields
        guard !announcedIDs.contains(id), let name = chatTool(fields) else { return }
        announcedIDs.insert(id)
        announced.append((id, name, toolInput(of: fields)))
        emit(["type": "tool_start", "name": name, "useId": id])
    }

    func configOptionsUpdated(_ update: [String: Any]) {}

    func keepsToolField(_ key: String) -> Bool { true }

    func toolInput(of fields: [String: Any]) -> [String: Any]? { fields["rawInput"] as? [String: Any] }

    class func turnProblem(stopReason: String?, error _: Any?, meta _: Any?) -> String? { problem(stopReason: stopReason) }

    /// The names of the chat's tools, as the tool server offers them.
    var chatToolNames: [String] {
        toolServer.tools.compactMap { $0["name"] as? String }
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

    /// The announced call: the same input, else the oldest of that name.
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
        programEnded = true
        let failed = status != 0 && !stoppedOnPurpose && !endedOnPurpose
        let problem = failed ? words(for: detail.isEmpty ? "The agent stopped (code \(status))." : detail) : nil
        peer.close(problem ?? "\(Self.programName) stopped.")
        close()
        onClose?(problem)
    }

    static func isSignedOut(_ error: Error) -> Bool {
        if let error = error as? JSONRPCError { return isSignedOut(error.message) }
        return isSignedOut(error.localizedDescription)
    }

    class func words(for error: Error) -> String {
        isSignedOut(error) ? signedOut : error.localizedDescription
    }

    class func words(for text: String) -> String {
        isSignedOut(text) ? signedOut : text
    }

    /// The words for a problem, forgetting that the program was found ready when it says it is
    /// signed out, so the next probe asks it again.
    final func words(for error: Error) -> String {
        if Self.isSignedOut(error) { Self.forgetReady(in: defaults) }
        return Self.words(for: error)
    }

    private func words(for text: String) -> String {
        if Self.isSignedOut(text) { Self.forgetReady(in: defaults) }
        return Self.words(for: text)
    }

    /// Forgets when a session last opened (`refreshedKey`): the program was found signed out
    /// or gone, so Welcome's probe asks it again.
    static func forgetReady(in defaults: UserDefaults) {
        defaults.removeObject(forKey: refreshedKey)
    }

    // MARK: The models, before any chat

    /// How opening a session went: it opened (the program is installed and signed in), it
    /// refused for want of a sign-in, it is not on this Mac, or it failed some other way
    /// (silent, ended, offline), which says nothing about the sign-in.
    enum SessionCheck: Equatable {
        case opened, signedOut, missing, failed
    }

    /// Opens a session with nothing in it, keeps the models it offers for the menu, and ends.
    /// Nothing is sent to a model. True when a session opened (the program is installed and
    /// signed in).
    func listModels() async -> Bool {
        await checkSession() == .opened
    }

    /// `listModels`, saying why a session did not open.
    func checkSession() async -> SessionCheck {
        let found: URL? = if let findProgram { await findProgram() } else { await ProcessTransport.findProgram(Self.executable) }
        guard let program = found else {
            Self.forgetReady(in: defaults)
            return .missing
        }
        self.program = program
        defer { stop() }
        do {
            let folder = try makeFolder()
            self.folder = folder
            try await launch(program, Launch(folder: folder))
            let answer = try await setupRequest("session/new", sessionParams(folder: folder, toolServer: nil))
            guard let id = answer["sessionId"] as? String else {
                Self.forgetReady(in: defaults)
                return .failed
            }
            sessionID = id
            configOptions = answer["configOptions"] as? [[String: Any]] ?? []
            Self.keepModels(of: configOptions, in: defaults)
            defaults.set(Date().timeIntervalSince1970, forKey: Self.refreshedKey)
            return .opened
        } catch {
            // Not ready, whatever the reason: the next probe asks again.
            Self.forgetReady(in: defaults)
            return Self.isSignedOut(error) ? .signedOut : .failed
        }
    }

    /// Asks this Mac's program which models its account offers, and keeps them for the menu
    /// (`menuModelsKey`): it starts, opens a session in an empty folder of its own and ends,
    /// sending no prompt, within `setupTimeout` a request. True when a session opened, so the
    /// program is installed and signed in.
    @discardableResult
    static func refreshModels(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> Bool {
        await checkSession(defaults: defaults, setupTimeout: setupTimeout) == .opened
    }

    /// `refreshModels`, saying why a session did not open.
    static func checkSession(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> SessionCheck {
        let transport = Self(line: JSONLineProcess(), defaults: defaults, setupTimeout: setupTimeout)
        return await transport.checkSession()
    }
}
