import Foundation

/// A line the Codex app server is spoken to over: the `codex app-server` program
/// (`CodexProcessLine`), or a fake one in tests. Messages are JSON objects, one per line.
protocol CodexLine: AnyObject {
    var onLine: (([String: Any]) -> Void)? { get set }
    /// Called once when the line has closed: the program's exit code and the last of what it
    /// wrote to standard error.
    var onClose: ((_ status: Int32, _ errors: String) -> Void)? { get set }
    /// Starts the other end, working in `folder`.
    func open(in folder: URL) async throws
    func send(_ object: [String: Any])
    func stop()
}

/// `codex app-server`, run as a program over its pipes.
final class CodexProcessLine: CodexLine {
    /// What to run: found when the line opens, so a test can run a script in Codex's place.
    typealias Program = (_ folder: URL) async throws -> (executable: URL, arguments: [String], environment: [String: String]?)

    private let process = JSONLineProcess()
    private let program: Program

    init(program: @escaping Program = CodexProcessLine.codex) {
        self.program = program
    }

    var onLine: (([String: Any]) -> Void)? {
        get { process.onLine }
        set { process.onLine = newValue }
    }

    var onClose: ((Int32, String) -> Void)? {
        get { process.onClose }
        set { process.onClose = newValue }
    }

    func open(in folder: URL) async throws {
        let found = try await program(folder)
        try process.launch(found.executable, arguments: found.arguments, in: folder, environment: found.environment)
    }

    func send(_ object: [String: Any]) { process.send(object) }
    func stop() { process.stop() }

    /// The Codex installed on this Mac, with its own tools and the person's MCP servers off.
    static func codex(in folder: URL) async throws -> (executable: URL, arguments: [String], environment: [String: String]?) {
        guard let codex = await ProcessTransport.findProgram("codex") else {
            throw AssistantSetupError(message: "Codex was not found on this Mac. Install it (`npm install -g @openai/codex` or `brew install codex`), then try again.")
        }
        let environment = ProcessTransport.programEnvironment(codex, node: try? await ProcessTransport.findNode())
        return try await launching(codex, in: folder, environment: environment)
    }

    /// How `codex` is started for a chat in `folder`.
    static func launching(_ codex: URL, in folder: URL, environment: [String: String]) async throws -> (executable: URL, arguments: [String], environment: [String: String]?) {
        // The MCP servers in the person's Codex settings would be tools the model could call,
        // with nobody asked: each is turned off by name, which only a listing says. Without a
        // listing that can be read, Codex is not started at all.
        guard let listed = await output(of: codex, ["mcp", "list", "--json"], in: folder, environment: environment) else {
            throw AssistantSetupError(message: CodexTransport.serversNotOff("`codex mcp list --json` failed or did not answer within \(Int(CodexTransport.listTimeout)) seconds"))
        }
        return (codex, CodexTransport.arguments(turningOff: try CodexTransport.serverSettings(inList: listed)), environment)
    }

    /// All a program prints, through a file: the listing is tens of kilobytes, more than
    /// `ProcessTransport.run` keeps. Nil when it could not start, failed or took too long.
    nonisolated static func output(of program: URL, _ arguments: [String], in folder: URL, environment: [String: String]) async -> String? {
        let file = folder.appendingPathComponent(".output-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else { return nil }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
        }
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let finished: Bool = await withCheckedContinuation { continuation in
            process.terminationHandler = { ended in continuation.resume(returning: ended.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + CodexTransport.listTimeout) {
                if process.isRunning { ProcessTransport.end(process, grace: 1) }
            }
        }
        guard finished else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }
}

/// Answers through the Codex signed in on this Mac (`codex app-server`), on the person's
/// ChatGPT account and not an API key. It speaks the app server's JSON-RPC and turns it into
/// the messages `Assistant/sidecar.mjs` sends, so the session cannot tell the two apart.
///
/// Codex's own tools are turned off as far as its settings allow (`arguments`), the thread is
/// read-only, never asks for approval and works in an empty folder of its own, and every
/// approval Codex asks for anyway is declined: the model acts only through Tango's tools,
/// given to it as dynamic tools.
public final class CodexTransport: AssistantTransport {
    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?

    private let line: CodexLine
    private let defaults: UserDefaults
    private let makeFolder: () throws -> URL
    private let peer = JSONRPCPeer(includesVersion: false)

    private var folder: URL?
    private var stoppedOnPurpose = false
    private var closed = false
    /// The handshake is done: a thread can be asked for.
    private var ready = false
    /// The handshake took too long and was given up on.
    private var gaveUp = false

    // The conversation, as `start` and later messages set it.
    private var startMessage: [String: Any]?
    private var openingThread = false
    private var threadID: String?
    /// The person's messages sent before the thread existed, sent once it does.
    private var beforeThread: [[String: Any]] = []
    private var model: String?
    private var effort: String?
    private var fast = false

    /// What Codex said each of its models takes, from `model/list`.
    private var efforts: [String: [String]] = [:]
    private var defaultEfforts: [String: String] = [:]
    /// The thread's own effort when it started (the person's Codex settings, or the model's).
    /// A turn's effort stays for the turns after it, so Default sends this back.
    private var threadEffort: String?
    private var fastTiers: [String: String] = [:]
    private var contextWindows: [String: Int] = [:]

    // The turn under way.
    private enum Turn { case idle, starting, running(String) }
    private var turn = Turn.idle
    /// Input sent while the turn was being started, steered into it once it has an id.
    private var steering: [[[String: Any]]] = []
    /// Input Codex would not steer into the turn: the next turn starts with it.
    private var afterTurn: [[[String: Any]]] = []
    private var interruptWanted = false
    private var wroteText = false
    private var textItem: String?
    private var reasoningItems: Set<String> = []
    private var lastError: String?
    /// Tool calls waiting for the app's answer: the call's id, and the request to answer.
    private var waitingCalls: [(call: String, request: Any)] = []
    private var pictureCount = 0

    public convenience init() {
        self.init(line: CodexProcessLine(), defaults: .standard, makeFolder: ProcessTransport.chatFolder)
    }

    /// How long the handshake (and the model list) may take.
    private let startTimeout: TimeInterval
    /// How long starting the conversation (`thread/start`) may take.
    private let threadTimeout: TimeInterval

    init(line: CodexLine, defaults: UserDefaults, startTimeout: TimeInterval = 90, threadTimeout: TimeInterval = 90, makeFolder: @escaping () throws -> URL) {
        self.line = line
        self.defaults = defaults
        self.startTimeout = startTimeout
        self.threadTimeout = threadTimeout
        self.makeFolder = makeFolder
    }

    /// How long `codex mcp list` has to answer.
    nonisolated static let listTimeout: TimeInterval = 15

    /// Codex's own tools, turned off: features that do not exist in a version are ignored by
    /// it (with a warning), so naming one this version lacks never stops it starting.
    static let featuresOff = [
        "shell_tool", "unified_exec", "view_image", "image_generation", "apps", "plugins", "remote_plugin",
        "multi_agent", "multi_agent_v2", "browser_use", "browser_use_external", "computer_use", "in_app_browser",
        "memories", "goals", "sleep_tool", "skill_search", "tool_suggest", "hooks",
    ]

    /// The program's arguments: settings that turn its tools off (`serverSettings` for the
    /// person's MCP servers), then the app server on its pipes.
    static func arguments(turningOff servers: [String] = []) -> [String] {
        let settings = [#"web_search="disabled""#] + featuresOff.map { "features.\($0)=false" } + servers
        return settings.flatMap { ["-c", $0] } + ["app-server", "--listen", "stdio://"]
    }

    /// The setting that turns off every MCP server `codex mcp list --json` names, or none for
    /// a listing that names none. It fails, rather than start Codex with a server on, when
    /// the listing cannot be read.
    ///
    /// It is one inline table, `mcp_servers={"name"={enabled=false,…},…}`: Codex merges it into
    /// the person's servers (it clears none, so `mcp_servers={}` alone does nothing), and a
    /// quoted key spells any name, where a dotted path (`mcp_servers.<name>.enabled`) cannot
    /// spell one with a dot or a quote in it. A server a plugin brings, not the person's
    /// config, is a server of its own there, which Codex refuses to start without a transport:
    /// so each is given a placeholder of its own kind, never run, since the server is off.
    static func serverSettings(inList text: String) throws -> [String] {
        guard let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any] else {
            throw AssistantSetupError(message: serversNotOff("`codex mcp list --json` printed a listing Tango could not read"))
        }
        var seen: Set<String> = []
        var entries: [String] = []
        for item in list {
            guard let server = item as? [String: Any], let name = server["name"] as? String else {
                throw AssistantSetupError(message: serversNotOff("`codex mcp list --json` listed a server with no name"))
            }
            guard seen.insert(name).inserted else { continue }
            let kind = (server["transport"] as? [String: Any])?["type"] as? String ?? "stdio"
            let placeholder = kind == "stdio" ? #"command="false""# : #"url="http://127.0.0.1:9/""#
            entries.append("\(tomlString(name))={enabled=false,\(placeholder)}")
        }
        return entries.isEmpty ? [] : ["mcp_servers={\(entries.joined(separator: ","))}"]
    }

    /// Why Codex was not started: its MCP servers could not all be turned off.
    nonisolated static func serversNotOff(_ reason: String) -> String {
        "Codex was not started: Tango could not turn off the MCP servers in your Codex settings for this chat (\(reason)). Run `codex mcp list` in Terminal to check them, then try again."
    }

    /// A TOML basic string: quoted, with quotes, backslashes and control characters escaped.
    static func tomlString(_ text: String) -> String {
        var quoted = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": quoted += "\\\""
            case "\\": quoted += "\\\\"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                quoted += String(format: "\\u%04X", scalar.value)
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "\""
    }

    // MARK: Starting

    final class MenuRefresh {
        private var running = false
        private var nextAttempt: ContinuousClock.Instant?

        func run(now: () -> ContinuousClock.Instant = { .now }, makeProbe: () -> CodexTransport) async {
            guard !running else { return }
            if let nextAttempt, now() < nextAttempt { return }
            running = true
            defer { running = false }
            // Only a connected account with a transient listing failure retries
            // quickly. Missing programs and sign-in failures need time to resolve.
            let delay: Duration
            do {
                let refreshed = try await makeProbe().refreshModels()
                delay = .seconds(refreshed ? 60 : 5)
            } catch {
                delay = .seconds(60)
            }
            nextAttempt = now().advanced(by: delay)
        }
    }

    private static let menuRefresh = MenuRefresh()

    /// Let a refresh finish even if the menu closes. All windows share the same cache.
    static func refreshModelsForMenu() {
        guard AccountProbes.replacement == nil else { return }
        Task {
            await menuRefresh.run {
                CodexTransport(line: CodexProcessLine(), defaults: .standard,
                               startTimeout: 20, makeFolder: ProcessTransport.chatFolder)
            }
        }
    }

    /// A short-lived connection that never starts a conversation.
    func refreshModels() async throws -> Bool {
        defer { stop() }
        return try await connect()
    }

    public func start(progress: @escaping (String) -> Void) async throws {
        _ = try await connect()
        openThread()
    }

    /// A chat can still start when Codex could not refresh the account model list.
    private func connect() async throws -> Bool {
        let folder = try makeFolder()
        self.folder = folder
        peer.write = { [weak self] in self?.line.send($0) }
        peer.onNotification = { [weak self] in self?.notified($0, $1) }
        peer.onRequest = { [weak self] in self?.asked($0, $1, $2) }
        line.onLine = { [weak self] in self?.peer.receive($0) }
        line.onClose = { [weak self] in self?.lineClosed(status: $0, errors: $1) }
        // A Codex that never answers (a stuck sign-in, no network) must not leave the chat
        // waiting for ever: its requests are given up, and starting fails.
        let timeout = startTimeout
        let silence = "Codex did not answer. Try again, or run `codex` in Terminal to check it works."
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, !ready, !closed else { return }
            gaveUp = true
            peer.close(silence)
        }
        defer { watchdog.cancel() }
        do {
            try await line.open(in: folder)
            guard !stoppedOnPurpose else { throw CancellationError() }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
            _ = try await peer.request("initialize", [
                "clientInfo": ["name": "tango", "title": "Tango", "version": version],
                "capabilities": ["experimentalApi": true],
            ])
            peer.notify("initialized")
            if let problem = Self.accountProblem(try await peer.request("account/read", [:])) {
                throw AssistantSetupError(message: problem)
            }
            let refreshed = await listModels()
            guard !stoppedOnPurpose else { throw CancellationError() }
            // The list's own failure is let go, but not the line given up on meanwhile.
            if gaveUp { throw JSONRPCError(code: 0, message: silence) }
            ready = true
            return refreshed
        } catch {
            // Stopped while starting: nobody is waiting for what went wrong.
            if stoppedOnPurpose { throw CancellationError() }
            stop()
            throw error
        }
    }

    /// What is wrong with the account `account/read` names, for OpenAI on a ChatGPT account:
    /// nil when it is one. Codex signed in with an API key (`type: apiKey`), or set to answer
    /// through another provider, would answer, but not on the account the person chose: that
    /// is said in words that are not read as signed out (`AssistantSession.isSignInProblem`),
    /// since signing in again does not change it.
    static func accountProblem(_ answer: [String: Any]) -> String? {
        guard let account = answer["account"] as? [String: Any] else {
            if answer["requiresOpenaiAuth"] as? Bool == false { return otherProvider }
            return "Codex is not signed in on this Mac."
        }
        switch account["type"] as? String {
        case "chatgpt":
            return nil
        case "apiKey":
            return "Codex on this Mac is signed in with an API key, not a ChatGPT account. Run `codex logout` in Terminal, then send your message again to sign in with your ChatGPT account. To answer on a key instead, choose API Key for OpenAI in Settings (Command-comma)."
        default:
            return otherProvider
        }
    }

    private static let otherProvider = "Codex on this Mac is set to answer through another provider, not a ChatGPT account. Set it back to OpenAI in your Codex settings, or choose API Key for OpenAI in Settings (Command-comma)."

    /// Keeps the models the account can use, for the menu, and what each takes.
    private func listModels() async -> Bool {
        var ids: [String] = []
        var cursor: String?
        // Bound work even if a server repeats its cursor. Beyond ten pages, keep
        // the previous menu intact rather than hiding models on the missing pages.
        for _ in 0..<10 {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            guard let answer = try? await peer.request("model/list", params),
                  let models = answer["data"] as? [[String: Any]] else { return false }
            for model in models {
                guard let id = model["id"] as? String ?? model["model"] as? String else { continue }
                ids.append(id)
                efforts[id] = (model["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
                fastTiers[id] = Self.fastTier(of: model)
                if let effort = model["defaultReasoningEffort"] as? String { defaultEfforts[id] = effort }
                if let cw = AssistantContextWindow.nonNegativeInt(model["contextWindow"])
                    ?? AssistantContextWindow.nonNegativeInt(model["maxContextTokens"]), cw > 0 {
                    contextWindows[id] = cw
                }
            }
            cursor = answer["nextCursor"] as? String
            if cursor == nil { break }
        }
        guard cursor == nil, !ids.isEmpty else { return false }
        defaults.set(ids.joined(separator: "\n"), forKey: AssistantSettings.codexModelsKey)
        return true
    }

    /// The service tier a model calls fast, if it has one.
    static func fastTier(of model: [String: Any]) -> String? {
        let tiers = model["serviceTiers"] as? [[String: Any]] ?? []
        if let tier = tiers.first(where: { ($0["name"] as? String)?.lowercased() == "fast" || $0["id"] as? String == "priority" }) {
            return tier["id"] as? String
        }
        return (model["additionalSpeedTiers"] as? [String])?.contains("fast") == true ? "fast" : nil
    }

    /// The effort a turn on Default asks for: the thread's when it started, or else the model's.
    private var defaultEffort: String? {
        threadEffort ?? model.flatMap { defaultEfforts[$0] }
    }

    /// The tier fast mode asks for: the model's own, or the one Codex has called fast, when
    /// the model was never described.
    private var fastTier: String? {
        guard let model, efforts[model] != nil else { return "priority" }
        return fastTiers[model]
    }

    private func openThread() {
        guard ready, !closed, let start = startMessage, threadID == nil, !openingThread else { return }
        openingThread = true
        var params: [String: Any] = [
            "cwd": folder?.path ?? "",
            "approvalPolicy": "never",
            "sandbox": "read-only",
            "ephemeral": true,
            "baseInstructions": start["systemPrompt"] as? String ?? "",
            "dynamicTools": Self.dynamicTools(agents: start["agents"] as? Bool ?? false, questions: start["questions"] as? Bool ?? false),
        ]
        if let model { params["model"] = model }
        if fast, let tier = fastTier { params["serviceTier"] = tier }
        // A Codex that stays up but never answers must not leave the chat waiting for ever.
        // Only setting up has a deadline: a turn, or a tool call, may wait minutes for the person.
        let timeout = threadTimeout
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, openingThread, !closed else { return }
            failThread("Codex did not start a conversation. Try again, or run `codex` in Terminal to check it works.")
        }
        Task { [weak self] in
            defer { deadline.cancel() }
            guard let self else { return }
            do {
                let answer = try await peer.request("thread/start", params)
                // Given up on meanwhile (the line is ended): what it says now is too late.
                guard openingThread, !closed else { return }
                guard let id = (answer["thread"] as? [String: Any])?["id"] as? String else {
                    throw AssistantSetupError(message: "Codex did not start a conversation.")
                }
                threadID = id
                threadEffort = answer["reasoningEffort"] as? String
                if let named = answer["model"] as? String ?? (answer["thread"] as? [String: Any])?["model"] as? String {
                    model = named
                    emit(["type": "model", "model": named])
                }
                openingThread = false
                let held = beforeThread
                beforeThread = []
                for message in held { submit(message) }
            } catch {
                guard openingThread, !closed else { return }
                failThread(error.localizedDescription)
            }
        }
    }

    /// The thread could not be started: said once (a turn waiting for it then ends), and the
    /// line is ended, so the next message starts a fresh Codex rather than meet the same error.
    private func failThread(_ problem: String) {
        guard !closed else { return }
        openingThread = false
        emit(["type": "error", "message": problem])
        if !beforeThread.isEmpty { emit(["type": "done"]) }
        beforeThread = []
        endLine()
    }

    /// Tango's tools as Codex's dynamic tools.
    static func dynamicTools(agents: Bool, questions: Bool) -> [[String: Any]] {
        ChatRequest.sidecarTools(agents: agents, questions: questions).map { tool in
            var spec = tool
            spec["type"] = "function"
            return spec
        }
    }

    // MARK: Messages from the app

    public func send(_ message: [String: Any]) {
        guard !closed else { return }
        switch message["type"] as? String {
        case "start":
            guard startMessage == nil else { return }
            startMessage = message
            model = (message["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            effort = message["effort"] as? String
            fast = message["fast"] as? Bool ?? false
            openThread()
        case "effort":
            effort = message["effort"] as? String
        case "fast":
            fast = message["on"] as? Bool ?? false
        case "user":
            if threadID == nil {
                beforeThread.append(message)
            } else {
                submit(message)
            }
        case "tool_result":
            answerCall(message)
        case "interrupt":
            interrupt()
        default:
            break
        }
    }

    private func submit(_ message: [String: Any]) {
        let input = userInput(message)
        switch turn {
        case .idle: startTurn(input)
        case .starting: steering.append(input)
        case .running(let id): steer(input, into: id)
        }
    }

    /// The person's words, then each picture after the line that says what it is. Pictures
    /// go as files in the chat's folder, which Codex reads itself.
    private func userInput(_ message: [String: Any]) -> [[String: Any]] {
        var input: [[String: Any]] = [["type": "text", "text": message["text"] as? String ?? ""]]
        for picture in message["images"] as? [[String: Any]] ?? [] {
            guard let data = (picture["data"] as? String).flatMap({ Data(base64Encoded: $0) }), let folder else { continue }
            if let label = picture["label"] as? String, !label.isEmpty { input.append(["type": "text", "text": label]) }
            pictureCount += 1
            let kind = (picture["mediaType"] as? String ?? "image/jpeg").split(separator: "/").last.map(String.init) ?? "jpeg"
            let file = folder.appendingPathComponent("picture-\(pictureCount).\(kind == "jpeg" ? "jpg" : kind)")
            guard (try? data.write(to: file)) != nil else { continue }
            input.append(["type": "localImage", "path": file.path])
        }
        return input
    }

    private func startTurn(_ input: [[String: Any]]) {
        guard let threadID else { return }
        turn = .starting
        wroteText = false
        textItem = nil
        reasoningItems = []
        lastError = nil
        var params: [String: Any] = ["threadId": threadID, "input": input, "summary": "auto"]
        // A turn's effort stays for the turns after it: Default is sent as the thread's own.
        if let level = ChatRequest.reasoning(effort, supported: model.flatMap { efforts[$0] }) ?? defaultEffort { params["effort"] = level }
        params["serviceTier"] = fast ? (fastTier ?? "default") : "default"
        Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await peer.request("turn/start", params)
                if let id = (answer["turn"] as? [String: Any])?["id"] as? String { began(id) }
            } catch {
                guard !closed, case .starting = turn else { return }
                turn = .idle
                steering = []
                emit(["type": "error", "message": error.localizedDescription])
                emit(["type": "done"])
            }
        }
    }

    /// The turn has its id: what waited on it goes.
    private func began(_ id: String) {
        guard case .starting = turn else { return }
        turn = .running(id)
        if interruptWanted {
            interruptWanted = false
            sendInterrupt(id)
            return
        }
        let held = steering
        steering = []
        for input in held { steer(input, into: id) }
    }

    private func steer(_ input: [[String: Any]], into id: String) {
        guard let threadID else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await peer.request("turn/steer", ["threadId": threadID, "expectedTurnId": id, "input": input])
            } catch {
                guard !closed else { return }
                // The turn ended first: the message starts the next one.
                if case .idle = turn { startTurn(input) } else { afterTurn.append(input) }
            }
        }
    }

    private func interrupt() {
        releaseCalls()
        steering = []
        afterTurn = []
        switch turn {
        case .running(let id):
            sendInterrupt(id)
        case .starting:
            interruptWanted = true
        case .idle:
            // Messages still waiting for the conversation to start are given up.
            if !beforeThread.isEmpty {
                beforeThread = []
                emit(["type": "done"])
            }
        }
    }

    private func sendInterrupt(_ id: String) {
        guard let threadID else { return }
        Task { [weak self] in _ = try? await self?.peer.request("turn/interrupt", ["threadId": threadID, "turnId": id]) }
    }

    private func answerCall(_ message: [String: Any]) {
        guard let id = message["id"] as? String, let index = waitingCalls.firstIndex(where: { $0.call == id }) else { return }
        let request = waitingCalls.remove(at: index).request
        var items: [[String: Any]] = [["type": "inputText", "text": message["text"] as? String ?? ""]]
        let images = message["images"] as? [String] ?? []
        let types = message["imageMediaTypes"] as? [String] ?? []
        for (index, data) in images.enumerated() {
            let type = index < types.count ? types[index] : "image/jpeg"
            items.append(["type": "inputImage", "imageUrl": "data:\(type);base64,\(data)"])
        }
        peer.respond(to: request, result: ["contentItems": items, "success": !(message["isError"] as? Bool ?? false)])
    }

    /// Answers every call still waiting, so the turn can end.
    private func releaseCalls() {
        let waiting = waitingCalls
        waitingCalls = []
        for call in waiting {
            peer.respond(to: call.request, result: [
                "contentItems": [["type": "inputText", "text": "Stopped by the user."]], "success": false,
            ])
        }
    }

    // MARK: Messages from Codex

    private func emit(_ message: [String: Any]) {
        onMessage?(message)
    }

    /// Whether a notification is about this chat's thread (an agent Codex started has its own).
    private func ours(_ params: [String: Any]) -> Bool {
        guard let thread = params["threadId"] as? String else { return true }
        return thread == threadID
    }

    private func notified(_ method: String, _ params: [String: Any]) {
        guard ours(params) else { return }
        switch method {
        case "turn/started":
            if let id = (params["turn"] as? [String: Any])?["id"] as? String { began(id) }
        case "item/started":
            guard let item = params["item"] as? [String: Any], let id = item["id"] as? String else { return }
            switch item["type"] as? String {
            case "dynamicToolCall":
                emit(["type": "tool_start", "name": item["tool"] as? String ?? "", "useId": id])
            case "reasoning":
                thinking(id)
            default:
                break
            }
        case "item/agentMessage/delta":
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            let item = params["itemId"] as? String
            if item != textItem {
                // A second message in one answer starts a paragraph of its own.
                if wroteText { emit(["type": "text", "delta": "\n\n"]) }
                textItem = item
            }
            wroteText = true
            emit(["type": "text", "delta": delta])
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            if let item = params["itemId"] as? String { thinking(item) }
            emit(["type": "thought", "delta": delta])
        case "item/reasoning/summaryPartAdded":
            if (params["summaryIndex"] as? NSNumber)?.doubleValue ?? 0 > 0 { emit(["type": "thought", "delta": "\n\n"]) }
        case "error":
            if params["willRetry"] as? Bool != true, let message = (params["error"] as? [String: Any])?["message"] as? String {
                lastError = message
            }
        case "thread/tokenUsage/updated":
            emitTokenUsage(params)
        case "turn/completed":
            completed(params["turn"] as? [String: Any] ?? [:])
        default:
            break
        }
    }

    private func emitTokenUsage(_ params: [String: Any]) {
        let info = params["tokenUsage"] as? [String: Any] ?? params
        let latest: [String: Any]
        if let last = info["last"] as? [String: Any] ?? info["last_token_usage"] as? [String: Any] {
            latest = last
        } else if info["total"] != nil || info["total_token_usage"] != nil {
            // Never fall back to a cumulative thread total; it overstates context occupancy.
            return
        } else {
            latest = info
        }
        let input = AssistantContextWindow.nonNegativeInt(latest["inputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["input_tokens"])
        let output = AssistantContextWindow.nonNegativeInt(latest["outputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["output_tokens"])
        let cached = AssistantContextWindow.nonNegativeInt(latest["cachedInputTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["cached_input_tokens"])
        let total = AssistantContextWindow.nonNegativeInt(latest["totalTokens"])
            ?? AssistantContextWindow.nonNegativeInt(latest["total_tokens"])
        let used = total ?? ((input != nil || output != nil) ? (input ?? 0) + (output ?? 0) : nil)
        guard let used, used > 0 else { return }
        var payload: [String: Any] = ["type": "usage", "used": used]
        if let input { payload["input"] = input }
        if let output { payload["output"] = output }
        if let cached, cached > 0 { payload["cached"] = cached }
        let limit = AssistantContextWindow.nonNegativeInt(info["modelContextWindow"])
            ?? AssistantContextWindow.nonNegativeInt(info["model_context_window"])
            ?? model.flatMap { contextWindows[$0] }
        if let limit, limit > 0 { payload["limit"] = limit }
        emit(payload)
    }

    private func thinking(_ item: String) {
        guard reasoningItems.insert(item).inserted else { return }
        emit(["type": "thinking"])
    }

    private func completed(_ finished: [String: Any]) {
        switch turn {
        case .running(let id) where finished["id"] as? String != nil && finished["id"] as? String != id:
            return
        case .idle:
            return
        default:
            break
        }
        turn = .idle
        interruptWanted = false
        waitingCalls = []
        steering = []
        if finished["status"] as? String == "failed" {
            let error = finished["error"] as? [String: Any]
            emit(["type": "error", "message": error?["message"] as? String ?? lastError ?? "Codex could not answer."])
        }
        if let usage = finished["usage"] as? [String: Any] {
            emitTokenUsage(usage)
        }
        emit(["type": "done"])
        let next = afterTurn
        afterTurn = []
        if !next.isEmpty { startTurn(next.flatMap { $0 }) }
    }

    /// Codex asks: a tool call is passed on, everything else is declined.
    private func asked(_ id: Any, _ method: String, _ params: [String: Any]) {
        switch method {
        case "item/tool/call":
            guard ours(params) else {
                peer.respond(to: id, result: ["contentItems": [["type": "inputText", "text": "Not available."]], "success": false])
                return
            }
            let call = params["callId"] as? String ?? UUID().uuidString
            var input = params["arguments"] as? [String: Any]
            if input == nil, let text = params["arguments"] as? String {
                input = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            }
            waitingCalls.append((call, id))
            emit(["type": "tool_call", "id": call, "name": params["tool"] as? String ?? "", "input": input ?? [:], "useId": call])
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            peer.respond(to: id, result: ["decision": "decline"])
        case "execCommandApproval", "applyPatchApproval":
            peer.respond(to: id, result: ["decision": ["denied": ["rejection": "Tango does not allow this. Use Tango's tools."]]])
        case "item/permissions/requestApproval":
            peer.respond(to: id, result: ["permissions": [String: Any](), "scope": "turn"])
        case "mcpServer/elicitation/request":
            peer.respond(to: id, result: ["action": "decline"])
        case "item/tool/requestUserInput":
            peer.respond(to: id, result: ["answers": [String: Any]()])
        default:
            peer.fail(id, message: "Tango does not support \(method).")
        }
    }

    // MARK: Ending

    private func lineClosed(status: Int32, errors: String) {
        guard !closed else { return }
        closed = true
        let detail = Self.plain(errors)
        let failed = status != 0 && !stoppedOnPurpose
        let problem = failed ? (detail.isEmpty ? "Codex stopped (code \(status))." : detail) : nil
        peer.close(problem ?? "Codex stopped.")
        waitingCalls = []
        removeFolder()
        // While starting, what went wrong is what `start` throws.
        if ready { onClose?(problem) }
    }

    /// Ends the line from this side, saying nothing more: what went wrong was said already, so
    /// the session drops the transport (`onClose(nil)` after a `done` reports nothing) and the
    /// next message starts Codex again.
    private func endLine() {
        guard !closed else { return }
        closed = true
        stoppedOnPurpose = true
        line.onClose = nil
        line.stop()
        peer.close("Codex stopped.")
        waitingCalls = []
        removeFolder()
        onClose?(nil)
    }

    /// What Codex wrote to standard error, without its colours.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func removeFolder() {
        guard let folder else { return }
        self.folder = nil
        try? FileManager.default.removeItem(at: folder)
    }

    public func stop() {
        stoppedOnPurpose = true
        line.stop()
        peer.close("Stopped.")
        removeFolder()
    }

    isolated deinit {
        line.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }
}
