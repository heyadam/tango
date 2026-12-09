import Foundation

/// A line the Codex app server is spoken to over: `CodexProcessLine` in production, or a fake in tests.
protocol CodexLine: AnyObject {
    var onLine: (([String: Any]) -> Void)? { get set }
    var onClose: ((_ status: Int32, _ errors: String) -> Void)? { get set }
    func open(in folder: URL) async throws
    func send(_ object: [String: Any])
    func stop()
}

/// `codex app-server`, run as a program over its pipes.
final class CodexProcessLine: CodexLine {
    typealias Program = (_ folder: URL) async throws -> (executable: URL, arguments: [String], environment: [String: String]?)
    private let process = JSONLineProcess()
    private let program: Program

    init(program: @escaping Program = CodexProcessLine.codex) { self.program = program }
    var onLine: (([String: Any]) -> Void)? { get { process.onLine } set { process.onLine = newValue } }
    var onClose: ((Int32, String) -> Void)? { get { process.onClose } set { process.onClose = newValue } }
    func send(_ object: [String: Any]) { process.send(object) }
    func stop() { process.stop() }

    func open(in folder: URL) async throws {
        let found = try await program(folder)
        try process.launch(found.executable, arguments: found.arguments, in: folder, environment: found.environment)
    }

    static func codex(in folder: URL) async throws -> (executable: URL, arguments: [String], environment: [String: String]?) {
        guard let codex = await ProcessTransport.findProgram("codex") else {
            throw AssistantSetupError(message: "Codex was not found on this Mac. Install it (`npm install -g @openai/codex` or `brew install codex`), then try again.")
        }
        let environment = ProcessTransport.programEnvironment(codex, node: try? await ProcessTransport.findNode())
        return try await launching(codex, in: folder, environment: environment)
    }

    static func launching(_ codex: URL, in folder: URL, environment: [String: String]) async throws -> (executable: URL, arguments: [String], environment: [String: String]?) {
        // User MCP servers would be exposed to Codex without approval: list them first and pass
        // overrides turning each one off, failing closed if the listing cannot be read.
        guard let listed = await output(of: codex, ["mcp", "list", "--json"], in: folder, environment: environment) else {
            throw AssistantSetupError(message: CodexConfinement.serversNotOff("`codex mcp list --json` failed or did not answer within \(Int(CodexConfinement.listTimeout)) seconds"))
        }
        return (codex, CodexConfinement.arguments(turningOff: try CodexConfinement.serverSettings(inList: listed)), environment)
    }

    /// Reads full stdout via a temporary file: MCP listings can exceed the small pipe buffer
    /// that `ProcessTransport.run` drains in memory. Nil on failure or timeout.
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
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + CodexConfinement.listTimeout) {
                if process.isRunning { ProcessTransport.end(process, grace: 1) }
            }
        }
        return finished ? (try? String(contentsOf: file, encoding: .utf8)) : nil
    }
}

/// Answers through the Codex signed in on this Mac (`codex app-server`) on the person's
/// ChatGPT account and not an API key. Built-in Codex tools are disabled (`CodexConfinement`),
/// approval prompts are declined, and the model acts only through Tango's dynamic tools.
public final class CodexTransport: AssistantTransport {
    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?

    private let line: CodexLine
    private let defaults: UserDefaults
    private let makeFolder: () throws -> URL
    private let peer = JSONRPCPeer(includesVersion: false)
    private let startTimeout: TimeInterval
    private let threadTimeout: TimeInterval
    private let retryTimeout: TimeInterval

    private var folder: URL?
    private var startMessage: [String: Any]?
    private var threadID: String?
    private var stoppedOnPurpose = false
    private var closed = false
    private var ready = false
    private var gaveUp = false
    private var openingThread = false
    /// Messages sent before `thread/start` completed, submitted in order once `threadID` arrives.
    private var beforeThread: [[String: Any]] = []
    private var model: String?
    private var effort: String?
    /// Starting effort reported by `thread/start`; sent on Default turns since turn effort persists.
    private var threadEffort: String?
    private var fast = false
    private var usedFastTier = false
    private var models: [String: CodexConfinement.ModelEntry] = [:]
    private var rateLimitResets: [String: Date] = [:]
    private var rateLimitReset: Date? { rateLimitResets.values.max() }

    private enum Turn { case idle, starting(UUID, sendsFast: Bool, resetsFast: Bool), running(String) }
    private var turn = Turn.idle
    /// Input sent while `turn/start` is in flight, steered once the turn ID arrives.
    private var steering: [(input: [[String: Any]], wantFast: Bool)] = []
    /// Steers that missed the active turn, combined into the next turn on `turn/completed`.
    private var afterTurn: [(input: [[String: Any]], wantFast: Bool)] = []
    private var interruptWanted = false
    private var turnInterrupted = false
    private var wroteText = false
    private var textItem: String?
    private var lastError: String?
    private var retryError: String?
    private var reasoningItems: Set<String> = []
    private var summaryItems: Set<String> = []
    private var contentReasoning: [(id: String, index: Int, text: String)] = []
    private var retryWatchdog: Task<Void, Never>?
    private var steerTask: Task<Void, Never>?
    private var steerGeneration = 0
    private var pendingCalls: [(id: Any, params: [String: Any])] = []
    private var waitingCalls: [(call: String, request: Any)] = []
    private var pictureCount = 0

    public convenience init() {
        self.init(line: CodexProcessLine(), defaults: .standard, makeFolder: ProcessTransport.chatFolder)
    }

    init(line: CodexLine, defaults: UserDefaults, startTimeout: TimeInterval = 90, threadTimeout: TimeInterval = 90, retryTimeout: TimeInterval = 45, makeFolder: @escaping () throws -> URL) {
        self.line = line
        self.defaults = defaults
        self.makeFolder = makeFolder
        self.startTimeout = startTimeout
        self.threadTimeout = threadTimeout
        self.retryTimeout = retryTimeout
    }

    nonisolated static let listTimeout: TimeInterval = CodexConfinement.listTimeout
    static let featuresOff = CodexConfinement.featuresOff
    static func arguments(turningOff servers: [String] = []) -> [String] { CodexConfinement.arguments(turningOff: servers) }
    static func serverSettings(inList text: String) throws -> [String] { try CodexConfinement.serverSettings(inList: text) }
    nonisolated static func serversNotOff(_ reason: String) -> String { CodexConfinement.serversNotOff(reason) }
    static func tomlString(_ text: String) -> String { CodexConfinement.tomlString(text) }
    static func accountProblem(_ answer: [String: Any]) -> String? { CodexConfinement.accountProblem(answer) }
    static func fastTier(of model: [String: Any]) -> String? { CodexConfinement.fastTier(of: model) }
    static func plain(_ text: String) -> String { CodexConfinement.plain(text) }
    static func dynamicTools(agents: Bool, questions: Bool) -> [[String: Any]] {
        ChatRequest.sidecarTools(agents: agents, questions: questions).map { $0.merging(["type": "function"]) { _, new in new } }
    }

    // MARK: Starting

    public func start(progress: @escaping (String) -> Void) async throws {
        let folder = try makeFolder()
        self.folder = folder
        peer.write = { [weak self] in self?.line.send($0) }
        peer.onNotification = { [weak self] in self?.notified($0, $1) }
        peer.onRequest = { [weak self] in self?.asked($0, $1, $2) }
        line.onLine = { [weak self] in self?.peer.receive($0) }
        line.onClose = { [weak self] in self?.lineClosed(status: $0, errors: $1) }
        let timeout = startTimeout, silence = "Codex did not answer. Try again, or run `codex` in Terminal to check it works."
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
                "capabilities": ["experimentalApi": true, "optOutNotificationMethods": ["turn/diff/updated"]],
            ])
            peer.notify("initialized")
            if let problem = Self.accountProblem(try await peer.request("account/read", [:])) {
                throw AssistantSetupError(message: problem)
            }
            await listModels()
            guard !stoppedOnPurpose else { throw CancellationError() }
            if gaveUp { throw JSONRPCError(code: 0, message: silence) }
        } catch {
            if stoppedOnPurpose { throw CancellationError() }
            stop()
            throw error
        }
        ready = true
        openThread()
    }

    private func listModels() async {
        var ids: [String] = []
        var cursor: String?
        for _ in 0..<10 {
            guard let answer = try? await peer.request("model/list", cursor.map { ["cursor": $0] } ?? [:]) else { break }
            for raw in answer["data"] as? [[String: Any]] ?? [] {
                guard let entry = CodexConfinement.modelEntry(raw) else { continue }
                models[entry.id] = entry
                if !entry.hidden { ids.append(entry.id) }
            }
            cursor = answer["nextCursor"] as? String
            if cursor == nil { break }
        }
        if !ids.isEmpty { defaults.set(ids.joined(separator: "\n"), forKey: AssistantSettings.codexModelsKey) }
    }

    /// A turn's effort persists for later turns on the thread, so Default sends `threadEffort` back.
    private var defaultEffort: String? { threadEffort ?? model.flatMap { models[$0]?.defaultEffort } }
    private var fastTier: String? {
        guard let model, let entry = models[model] else { return "priority" }
        return entry.fastTier
    }
    private var takesImages: Bool { model.flatMap { models[$0]?.inputModalities }?.contains("image") ?? true }

    private func openThread() {
        guard ready, !closed, let start = startMessage, threadID == nil, !openingThread else { return }
        openingThread = true
        var params: [String: Any] = [
            "cwd": folder?.path ?? "", "approvalPolicy": "never", "sandbox": "read-only", "ephemeral": true,
            "baseInstructions": start["systemPrompt"] as? String ?? "",
            "dynamicTools": Self.dynamicTools(agents: start["agents"] as? Bool ?? false, questions: start["questions"] as? Bool ?? false),
        ]
        if let model { params["model"] = model }
        if fast, let tier = fastTier { params["serviceTier"] = tier }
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
                guard openingThread, !closed else { return }
                guard let id = (answer["thread"] as? [String: Any])?["id"] as? String else {
                    throw AssistantSetupError(message: "Codex did not start a conversation.")
                }
                threadID = id
                threadEffort = answer["reasoningEffort"] as? String
                if params["serviceTier"] != nil { usedFastTier = true }
                if let named = answer["model"] as? String ?? (answer["thread"] as? [String: Any])?["model"] as? String {
                    model = named
                    emit(["type": "model", "model": named])
                }
                let held = beforeThread
                beforeThread = []
                openingThread = false
                for message in held { submit(message) }
            } catch {
                guard openingThread, !closed else { return }
                failThread(CodexConfinement.rpcErrorMessage(error, rateLimitReset: rateLimitReset))
            }
        }
    }

    private func failThread(_ problem: String) {
        guard !closed else { return }
        openingThread = false
        emit(["type": "error", "message": problem])
        if !beforeThread.isEmpty { emit(["type": "done"]) }
        beforeThread = []
        endLine()
    }

    // MARK: Messages from the app

    public func send(_ message: [String: Any]) {
        guard !closed else { return }
        switch message["type"] as? String {
        case "start" where startMessage == nil:
            startMessage = message
            model = (message["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            effort = message["effort"] as? String
            fast = message["fast"] as? Bool ?? false
            openThread()
        case "effort": effort = message["effort"] as? String
        case "fast": fast = message["on"] as? Bool ?? false
        case "user": threadID == nil ? beforeThread.append(message) : submit(message)
        case "tool_result": answerCall(message)
        case "interrupt": interrupt()
        default: break
        }
    }

    private func submit(_ message: [String: Any]) {
        let input = CodexConfinement.userBlocks(for: message, takesImages: takesImages, folder: folder, pictureCount: &pictureCount)
        switch turn {
        case .idle: startTurn(input)
        case .starting: steering.append((input, fast))
        case .running(let id): steer(input, into: id, wantFast: fast)
        }
    }

    private func startTurn(_ input: [[String: Any]], wantFast: Bool? = nil) {
        guard let threadID else { return }
        let attempt = UUID()
        let sendsFast = wantFast ?? fast
        let resetsFast = !sendsFast && usedFastTier
        turn = .starting(attempt, sendsFast: sendsFast, resetsFast: resetsFast)
        cancelRetryWatchdog()
        wroteText = false
        textItem = nil
        lastError = nil
        reasoningItems = []
        summaryItems = []
        contentReasoning = []
        var params: [String: Any] = ["threadId": threadID, "input": input, "summary": "auto"]
        if let level = ChatRequest.reasoning(effort, supported: model.flatMap { models[$0]?.efforts }) ?? defaultEffort {
            params["effort"] = level
        }
        if sendsFast {
            params["serviceTier"] = fastTier ?? "default"
        } else if resetsFast {
            params["serviceTier"] = "default"
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await peer.request("turn/start", params)
                if let id = (answer["turn"] as? [String: Any])?["id"] as? String { began(id, expectedAttempt: attempt) }
            } catch {
                guard !closed, case .starting(let current, _, _) = turn, current == attempt else { return }
                resetActiveTurn()
                emit(["type": "error", "message": CodexConfinement.rpcErrorMessage(error, rateLimitReset: rateLimitReset)])
                emit(["type": "done"])
            }
        }
    }

    private func began(_ id: String, expectedAttempt: UUID? = nil) {
        guard case .starting(let current, let sendsFast, let resetsFast) = turn, expectedAttempt == nil || current == expectedAttempt else { return }
        if sendsFast { usedFastTier = true } else if resetsFast { usedFastTier = false }
        turn = .running(id)
        let deferred = pendingCalls
        pendingCalls = []
        if interruptWanted {
            interruptWanted = false
            for call in deferred { refuseToolCall(call.id) }
            sendInterrupt(id)
            return
        }
        for call in deferred {
            if (call.params["turnId"] as? String) == id { dispatchToolCall(call.id, call.params) } else { refuseToolCall(call.id) }
        }
        let held = steering
        steering = []
        for item in held { steer(item.input, into: id, wantFast: item.wantFast) }
    }

    private func steer(_ input: [[String: Any]], into id: String, wantFast: Bool) {
        guard let threadID else { return }
        let gen = steerGeneration
        let previous = steerTask
        steerTask = Task { [weak self] in
            _ = await previous?.value
            guard let self, !self.closed, self.steerGeneration == gen else { return }
            guard case .running(let active) = self.turn, active == id else {
                if case .idle = self.turn { self.startTurn(input, wantFast: wantFast) } else { self.afterTurn.append((input, wantFast)) }
                return
            }
            do {
                _ = try await self.peer.request("turn/steer", ["threadId": threadID, "expectedTurnId": id, "input": input])
            } catch {
                guard !self.closed, self.steerGeneration == gen else { return }
                if case .idle = self.turn { self.startTurn(input, wantFast: wantFast) } else { self.afterTurn.append((input, wantFast)) }
            }
        }
    }

    private func interrupt() {
        steerGeneration &+= 1
        cancelRetryWatchdog()
        releaseCalls()
        steering = []
        afterTurn = []
        contentReasoning = []
        switch turn {
        case .running(let id):
            turnInterrupted = true
            sendInterrupt(id)
        case .starting:
            turnInterrupted = true
            interruptWanted = true
        case .idle where !beforeThread.isEmpty:
            beforeThread = []
            emit(["type": "done"])
        case .idle:
            break
        }
    }

    private func sendInterrupt(_ id: String) {
        guard let threadID else { return }
        Task { [weak self] in _ = try? await self?.peer.request("turn/interrupt", ["threadId": threadID, "turnId": id]) }
    }

    private func answerCall(_ message: [String: Any]) {
        guard let id = message["id"] as? String, let index = waitingCalls.firstIndex(where: { $0.call == id }) else { return }
        peer.respond(to: waitingCalls.remove(at: index).request, result: CodexConfinement.toolOutput(for: message, takesImages: takesImages))
    }

    private func releaseCalls() {
        let pending = pendingCalls
        pendingCalls = []
        for call in pending { refuseToolCall(call.id) }
        let waiting = waitingCalls
        waitingCalls = []
        for call in waiting {
            peer.respond(to: call.request, result: ["contentItems": [["type": "inputText", "text": "Stopped by the user."]], "success": false])
        }
    }

    private func resetActiveTurn() {
        cancelRetryWatchdog()
        steerTask = nil
        let pending = pendingCalls
        pendingCalls = []
        for call in pending { refuseToolCall(call.id) }
        turn = .idle
        interruptWanted = false
        turnInterrupted = false
        waitingCalls = []
        steering = []
        contentReasoning = []
    }

    // MARK: Messages from Codex

    private func emit(_ message: [String: Any]) { onMessage?(message) }
    private func ours(_ params: [String: Any]) -> Bool {
        guard let threadID else { return false }
        return (params["threadId"] as? String) == threadID
    }

    private func notified(_ method: String, _ params: [String: Any]) {
        if method == "account/rateLimits/updated" {
            CodexConfinement.updateRateLimitResets(&rateLimitResets, from: params)
            return
        }
        guard ours(params) else { return }
        switch method {
        case "turn/started":
            cancelRetryWatchdog()
            if let id = (params["turn"] as? [String: Any])?["id"] as? String { began(id) }
        case "item/started":
            cancelRetryWatchdog()
            guard let item = params["item"] as? [String: Any], let id = item["id"] as? String else { return }
            if item["type"] as? String == "dynamicToolCall" {
                flushContentReasoning()
                emit(["type": "tool_start", "name": item["tool"] as? String ?? "", "useId": id])
            } else if item["type"] as? String == "reasoning" {
                thinking(id)
            }
        case "item/completed":
            cancelRetryWatchdog()
            if let item = params["item"] as? [String: Any], item["type"] as? String == "reasoning", let id = item["id"] as? String {
                flushContentReasoning(for: id)
            }
        case "item/agentMessage/delta":
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            cancelRetryWatchdog()
            flushContentReasoning()
            let item = params["itemId"] as? String
            if item != textItem {
                if wroteText { emit(["type": "text", "delta": "\n\n"]) }
                textItem = item
            }
            wroteText = true
            emit(["type": "text", "delta": delta])
        case "item/reasoning/summaryTextDelta":
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            cancelRetryWatchdog()
            if let item = params["itemId"] as? String { noteSummaryReasoning(item) }
            emit(["type": "thought", "delta": delta])
        case "item/reasoning/summaryPartAdded":
            cancelRetryWatchdog()
            if let item = params["itemId"] as? String { noteSummaryReasoning(item) }
            if (params["summaryIndex"] as? NSNumber)?.doubleValue ?? 0 > 0 { emit(["type": "thought", "delta": "\n\n"]) }
        case "item/reasoning/textDelta":
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            cancelRetryWatchdog()
            guard let item = params["itemId"] as? String else {
                emit(["type": "thought", "delta": delta])
                return
            }
            thinking(item)
            guard !summaryItems.contains(item) else { return }
            let idx = (params["contentIndex"] as? NSNumber)?.intValue ?? 0
            if let pos = contentReasoning.firstIndex(where: { $0.id == item }) {
                if idx > contentReasoning[pos].index { contentReasoning[pos].text += "\n\n" }
                contentReasoning[pos].index = max(contentReasoning[pos].index, idx)
                contentReasoning[pos].text += delta
            } else {
                contentReasoning.append((item, idx, delta))
            }
        case "error":
            let detail = CodexConfinement.errorMessage(params["error"] as? [String: Any], rateLimitReset: rateLimitReset)
            if params["willRetry"] as? Bool == true {
                if let detail { retryError = detail }
                startRetryWatchdog()
            } else {
                cancelRetryWatchdog()
                if let detail { lastError = detail }
            }
        case "turn/completed":
            completed(params["turn"] as? [String: Any] ?? [:])
        default: break
        }
    }

    private func thinking(_ item: String) {
        if reasoningItems.insert(item).inserted { emit(["type": "thinking"]) }
    }

    private func noteSummaryReasoning(_ item: String) {
        thinking(item)
        summaryItems.insert(item)
        contentReasoning.removeAll { $0.id == item }
    }

    private func flushContentReasoning(for target: String? = nil) {
        for entry in contentReasoning where (target == nil || entry.id == target) && !summaryItems.contains(entry.id) && !entry.text.isEmpty {
            emit(["type": "thought", "delta": entry.text])
        }
        if let target { contentReasoning.removeAll { $0.id == target } } else { contentReasoning.removeAll() }
    }

    /// Total timeout budget across all `willRetry` retries in a turn (not reset on subsequent retries).
    private func startRetryWatchdog() {
        if case .idle = turn { return }
        guard retryWatchdog == nil, !closed else { return }
        let timeout = retryTimeout
        retryWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self, !closed else { return }
            self.retryTimedOut()
        }
    }

    private func cancelRetryWatchdog() {
        retryWatchdog?.cancel()
        retryWatchdog = nil
        retryError = nil
    }

    private func retryTimedOut() {
        let detail = retryError
        guard !closed else {
            cancelRetryWatchdog()
            return
        }
        steerGeneration &+= 1
        switch turn {
        case .idle:
            cancelRetryWatchdog()
            return
        case .running(let id): sendInterrupt(id)
        case .starting: break
        }
        releaseCalls()
        afterTurn = []
        resetActiveTurn()
        emit(["type": "error", "message": detail ?? lastError ?? "Codex timed out while retrying."])
        emit(["type": "done"])
        endLine()
    }

    private func completed(_ finished: [String: Any]) {
        switch turn {
        case .running(let id) where finished["id"] as? String != nil && finished["id"] as? String != id: return
        case .idle: return
        case .starting(_, let sendsFast, let resetsFast) where finished["status"] as? String != "failed":
            if sendsFast { usedFastTier = true } else if resetsFast { usedFastTier = false }
        default: break
        }
        flushContentReasoning()
        resetActiveTurn()
        if finished["status"] as? String == "failed" {
            let message = CodexConfinement.errorMessage(finished["error"] as? [String: Any], rateLimitReset: rateLimitReset)
                ?? lastError ?? "Codex could not answer."
            emit(["type": "error", "message": message])
        }
        emit(["type": "done"])
        let next = afterTurn
        afterTurn = []
        if let last = next.last { startTurn(next.flatMap(\.input), wantFast: last.wantFast) }
    }

    private func asked(_ id: Any, _ method: String, _ params: [String: Any]) {
        if method == "item/tool/call" {
            guard ours(params), !turnInterrupted else {
                refuseToolCall(id)
                return
            }
            switch turn {
            case .idle: refuseToolCall(id)
            case .starting: if interruptWanted { refuseToolCall(id) } else { pendingCalls.append((id, params)) }
            case .running(let active):
                if (params["turnId"] as? String) == active { dispatchToolCall(id, params) } else { refuseToolCall(id) }
            }
        } else if let refusal = CodexConfinement.refusal(for: method) {
            peer.respond(to: id, result: refusal)
        } else {
            peer.fail(id, message: "Tango does not support \(method).")
        }
    }

    private func refuseToolCall(_ id: Any) {
        peer.respond(to: id, result: ["contentItems": [["type": "inputText", "text": "Not available."]], "success": false])
    }

    private func dispatchToolCall(_ id: Any, _ params: [String: Any]) {
        cancelRetryWatchdog()
        flushContentReasoning()
        let call = params["callId"] as? String ?? UUID().uuidString
        let raw = params["arguments"]
        let input = (raw as? [String: Any])
            ?? (raw as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        waitingCalls.append((call, id))
        emit(["type": "tool_call", "id": call, "name": params["tool"] as? String ?? "", "input": input ?? [:], "useId": call])
    }

    // MARK: Ending

    private func closeResources(peerMessage: String) {
        steerGeneration &+= 1
        cancelRetryWatchdog()
        steerTask = nil
        peer.close(peerMessage)
        pendingCalls = []
        waitingCalls = []
        if let folder {
            self.folder = nil
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func lineClosed(status: Int32, errors: String) {
        guard !closed else { return }
        closed = true
        let detail = Self.plain(errors)
        let problem = (status != 0 && !stoppedOnPurpose) ? (detail.isEmpty ? "Codex stopped (code \(status))." : detail) : nil
        closeResources(peerMessage: problem ?? "Codex stopped.")
        if ready { onClose?(problem) }
    }

    private func endLine() {
        guard !closed else { return }
        closed = true
        stoppedOnPurpose = true
        line.onClose = nil
        line.stop()
        closeResources(peerMessage: "Codex stopped.")
        onClose?(nil)
    }

    public func stop() {
        stoppedOnPurpose = true
        line.stop()
        closeResources(peerMessage: "Stopped.")
    }

    isolated deinit {
        retryWatchdog?.cancel()
        line.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }
}
