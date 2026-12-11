import Foundation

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
    /// How long the handshake (and the model list) may take.
    private let startTimeout: TimeInterval
    /// How long starting the conversation (`thread/start`) may take.
    private let threadTimeout: TimeInterval
    private let retryTimeout: TimeInterval

    private var folder: URL?
    private var startMessage: [String: Any]?
    private var threadID: String?
    private var stoppedOnPurpose = false
    private var closed = false
    /// The handshake is done: a thread can be asked for.
    private var ready = false
    /// The handshake took too long and was given up on.
    private var gaveUp = false
    private var openingThread = false
    /// The person's messages sent before the thread existed, sent once it does.
    private var beforeThread: [[String: Any]] = []
    // The conversation, as start and later messages set it.
    private var model: String?
    private var effort: String?
    /// The thread's own effort when it started (the person's Codex settings, or the model's).
    /// A turn's effort stays for the turns after it, so Default sends this back.
    private var threadEffort: String?
    private var fast = false
    /// What Codex said each of its models takes, from `model/list`.
    private var models: [String: CodexConfinement.ModelEntry] = [:]
    private var rateLimitResets: [String: Date] = [:]
    private var rateLimitReset: Date? { rateLimitResets.values.max() }

    // The turn under way.
    private enum Turn { case idle, starting(UUID), running(String) }
    private var turn = Turn.idle
    /// Input sent while the turn was being started, steered into it once it has an id.
    private var steering: [[[String: Any]]] = []
    /// Input Codex would not steer into the turn: the next turn starts with it.
    private var afterTurn: [[[String: Any]]] = []
    private var interruptWanted = false
    private var turnInterrupted = false
    private var wroteText = false
    private var textItem: String?
    private var lastError: String?
    private var retryError: String?
    private var retryTurnID: String?
    private var reasoningItems: Set<String> = []
    private var summaryItems: Set<String> = []
    private var contentReasoning: [(id: String, index: Int, text: String)] = []
    private var retryWatchdog: Task<Void, Never>?
    private var steerTask: Task<Void, Never>?
    private var steerGeneration = 0
    /// Turn start attempts that timed out before `turn/start` answered; late replies are interrupted and ignored.
    private var timedOutAttempts: Set<UUID> = []
    /// Remote turn IDs already timed out locally so late notifications or completions cannot affect later turns.
    private var ignoredTurnIDs: Set<String> = []
    private var pendingCalls: [(id: Any, params: [String: Any])] = []
    /// Tool calls waiting for the app's answer: the call's id, and the request to answer.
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

    static let featuresOff = CodexConfinement.featuresOff
    static func arguments(turningOff servers: [String] = []) -> [String] { CodexConfinement.arguments(turningOff: servers) }
    static func serverSettings(inList text: String) throws -> [String] { try CodexConfinement.serverSettings(inList: text) }
    static func tomlString(_ text: String) -> String { CodexConfinement.tomlString(text) }
    static func accountProblem(_ answer: [String: Any]) -> String? { CodexConfinement.accountProblem(answer) }
    static func plain(_ text: String) -> String { CodexConfinement.plain(text) }
    /// Tango's tools as Codex's dynamic tools.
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
            await listModels()
            guard !stoppedOnPurpose else { throw CancellationError() }
            // The list's own failure is let go, but not the line given up on meanwhile.
            if gaveUp { throw JSONRPCError(code: 0, message: silence) }
        } catch {
            // Stopped while starting: nobody is waiting for what went wrong.
            if stoppedOnPurpose { throw CancellationError() }
            stop()
            throw error
        }
        ready = true
        openThread()
    }

    /// Keeps the models the account can use, for the menu, and what each takes.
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

    /// The effort a turn on Default asks for: the thread's when it started, or else the model's.
    /// A turn's effort persists for later turns on the thread, so Default sends `threadEffort` back.
    private var defaultEffort: String? { threadEffort ?? model.flatMap { models[$0]?.defaultEffort } }
    /// The tier fast mode asks for: the model's own, or the one Codex has called fast, when
    /// the model was never described.
    private var fastTier: String? {
        guard let model, let entry = models[model] else { return "priority" }
        return entry.fastTier
    }
    private var takesImages: Bool { model.flatMap { models[$0]?.inputModalities }?.contains("image") ?? true }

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
        // Normal turns and tool calls have no wall-clock deadline because a model or user prompt
        // may legitimately wait minutes; only stalled `willRetry: true` reconnect loops are
        // bounded (`retryTimeout`, 45 s) so repeated transient failures do not hang indefinitely.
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
        case "user":
            if threadID == nil {
                beforeThread.append(message)
            } else {
                submit(message)
            }
        case "tool_result": answerCall(message)
        case "interrupt": interrupt()
        default: break
        }
    }

    private func submit(_ message: [String: Any]) {
        let input = CodexConfinement.userBlocks(for: message, takesImages: takesImages, folder: folder, pictureCount: &pictureCount)
        switch turn {
        case .idle: startTurn(input)
        case .starting: steering.append(input)
        case .running(let id): steer(input, into: id)
        }
    }

    private func startTurn(_ input: [[String: Any]]) {
        guard let threadID else { return }
        let attempt = UUID()
        turn = .starting(attempt)
        cancelRetryWatchdog()
        wroteText = false
        textItem = nil
        lastError = nil
        reasoningItems = []
        summaryItems = []
        contentReasoning = []
        var params: [String: Any] = ["threadId": threadID, "input": input, "summary": "auto"]
        // A turn's effort stays for the turns after it: Default is sent as the thread's own.
        if let level = ChatRequest.reasoning(effort, supported: model.flatMap { models[$0]?.efforts }) ?? defaultEffort {
            params["effort"] = level
        }
        // Always send "default" when Fast is off so a service_tier in ~/.codex/config.toml never applies unseen.
        params["serviceTier"] = fast ? (fastTier ?? "default") : "default"
        Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await peer.request("turn/start", params)
                if let id = (answer["turn"] as? [String: Any])?["id"] as? String {
                    if timedOutAttempts.remove(attempt) != nil {
                        if ignoredTurnIDs.insert(id).inserted { sendInterrupt(id) }
                        return
                    }
                    began(id, expectedAttempt: attempt)
                } else {
                    timedOutAttempts.remove(attempt)
                }
            } catch {
                timedOutAttempts.remove(attempt)
                guard !closed, case .starting(let current) = turn, current == attempt else { return }
                resetActiveTurn()
                emit(["type": "error", "message": CodexConfinement.rpcErrorMessage(error, rateLimitReset: rateLimitReset)])
                emit(["type": "done"])
            }
        }
    }

    /// The turn has its id: what waited on it goes.
    private func began(_ id: String, expectedAttempt: UUID? = nil) {
        guard !ignoredTurnIDs.contains(id) else { return }
        guard case .starting(let current) = turn, expectedAttempt == nil || current == expectedAttempt else { return }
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
        for input in held { steer(input, into: id) }
    }

    private func steer(_ input: [[String: Any]], into id: String) {
        guard let threadID else { return }
        let gen = steerGeneration
        let previous = steerTask
        steerTask = Task { [weak self] in
            _ = await previous?.value
            guard let self, !self.closed, self.steerGeneration == gen else { return }
            guard case .running(let active) = self.turn, active == id else {
                if case .idle = self.turn { self.startTurn(input) } else { self.afterTurn.append(input) }
                return
            }
            do {
                _ = try await self.peer.request("turn/steer", ["threadId": threadID, "expectedTurnId": id, "input": input])
            } catch {
                guard !self.closed, self.steerGeneration == gen else { return }
                // The turn ended first: the message starts the next one.
                if case .idle = self.turn { self.startTurn(input) } else { self.afterTurn.append(input) }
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
        peer.respond(to: waitingCalls.remove(at: index).request, result: CodexConfinement.toolOutput(for: message, takesImages: takesImages))
    }

    /// Answers every call still waiting, so the turn can end.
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
    /// Whether a notification is about this chat's thread (an agent Codex started has its own).
    private func ours(_ params: [String: Any]) -> Bool {
        guard let threadID else { return false }
        return (params["threadId"] as? String) == threadID
    }

    private func notificationTurnID(_ params: [String: Any]) -> String? {
        params["turnId"] as? String ?? (params["turn"] as? [String: Any])?["id"] as? String
    }

    private func notified(_ method: String, _ params: [String: Any]) {
        if method == "account/rateLimits/updated" {
            CodexConfinement.updateRateLimitResets(&rateLimitResets, from: params)
            return
        }
        guard ours(params) else { return }
        if let turnID = notificationTurnID(params) {
            if ignoredTurnIDs.contains(turnID) { return }
            if case .running(let active) = turn, turnID != active { return }
        }
        switch method {
        case "turn/started":
            if let id = (params["turn"] as? [String: Any])?["id"] as? String {
                if case .idle = turn, !timedOutAttempts.isEmpty {
                    ignoredTurnIDs.insert(id)
                    sendInterrupt(id)
                    return
                }
                cancelRetryWatchdog()
                began(id)
            } else {
                cancelRetryWatchdog()
            }
        case "item/started":
            if case .idle = turn { return }
            cancelRetryWatchdog()
            guard let item = params["item"] as? [String: Any], let id = item["id"] as? String else { return }
            if item["type"] as? String == "dynamicToolCall" {
                flushContentReasoning()
                emit(["type": "tool_start", "name": item["tool"] as? String ?? "", "useId": id])
            } else if item["type"] as? String == "reasoning" {
                thinking(id)
            }
        case "item/completed":
            if case .idle = turn { return }
            cancelRetryWatchdog()
            if let item = params["item"] as? [String: Any], item["type"] as? String == "reasoning", let id = item["id"] as? String {
                flushContentReasoning(for: id)
            }
        case "item/agentMessage/delta":
            if case .idle = turn { return }
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            cancelRetryWatchdog()
            flushContentReasoning()
            let item = params["itemId"] as? String
            if item != textItem {
                // A second message in one answer starts a paragraph of its own.
                if wroteText { emit(["type": "text", "delta": "\n\n"]) }
                textItem = item
            }
            wroteText = true
            emit(["type": "text", "delta": delta])
        case "item/reasoning/summaryTextDelta":
            if case .idle = turn { return }
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return }
            cancelRetryWatchdog()
            if let item = params["itemId"] as? String { noteSummaryReasoning(item) }
            emit(["type": "thought", "delta": delta])
        case "item/reasoning/summaryPartAdded":
            if case .idle = turn { return }
            cancelRetryWatchdog()
            if let item = params["itemId"] as? String { noteSummaryReasoning(item) }
            if (params["summaryIndex"] as? NSNumber)?.doubleValue ?? 0 > 0 { emit(["type": "thought", "delta": "\n\n"]) }
        case "item/reasoning/textDelta":
            if case .idle = turn { return }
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
            if case .idle = turn { return }
            let detail = CodexConfinement.errorMessage(params["error"] as? [String: Any], rateLimitReset: rateLimitReset)
            if params["willRetry"] as? Bool == true {
                let turnID = notificationTurnID(params) ?? {
                    if case .running(let active) = turn { return active }
                    return nil
                }()
                // Codex 0.174 requires turnId on ErrorNotification; while .running falls back
                // to the active turn, ignore a retryable error during .starting without turnId so
                // a timed-out attempt always knows which turn to ignore.
                guard let turnID else { return }
                if let detail { retryError = detail }
                retryTurnID = turnID
                startRetryWatchdog()
            } else {
                cancelRetryWatchdog()
                if let detail { lastError = detail }
            }
        case "thread/tokenUsage/updated":
            emitTokenUsage(params)
        case "turn/completed":
            completed(params["turn"] as? [String: Any] ?? [:])
        default: break
        }
    }

    private func emitTokenUsage(_ params: [String: Any]) {
        if let payload = CodexConfinement.tokenUsagePayload(params, fallbackLimit: model.flatMap { models[$0]?.contextWindow }) {
            emit(payload)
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
        retryTurnID = nil
    }

    private func retryTimedOut() {
        let detail = retryError
        let startingTurnID = retryTurnID
        guard !closed else {
            cancelRetryWatchdog()
            return
        }
        steerGeneration &+= 1
        switch turn {
        case .idle:
            cancelRetryWatchdog()
            return
        case .running(let id):
            ignoredTurnIDs.insert(id)
            sendInterrupt(id)
        case .starting(let attempt):
            timedOutAttempts.insert(attempt)
            if let id = startingTurnID {
                ignoredTurnIDs.insert(id)
                sendInterrupt(id)
            }
        }
        releaseCalls()
        afterTurn = []
        resetActiveTurn()
        emit(["type": "error", "message": detail ?? lastError ?? "Codex timed out while retrying."])
        emit(["type": "done"])
    }

    private func completed(_ finished: [String: Any]) {
        let finishedID = finished["id"] as? String
        if let finishedID, ignoredTurnIDs.contains(finishedID) { return }
        switch turn {
        case .running(let id) where finishedID != nil && finishedID != id: return
        case .idle: return
        default: break
        }
        flushContentReasoning()
        resetActiveTurn()
        if finished["status"] as? String == "failed" {
            let message = CodexConfinement.errorMessage(finished["error"] as? [String: Any], rateLimitReset: rateLimitReset)
                ?? lastError ?? "Codex could not answer."
            emit(["type": "error", "message": message])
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
        if method == "item/tool/call" {
            let callTurn = params["turnId"] as? String
            guard ours(params), !turnInterrupted, !(callTurn.map(ignoredTurnIDs.contains) ?? false) else {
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
