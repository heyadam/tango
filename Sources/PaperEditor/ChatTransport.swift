import Foundation
import PaperHost
import PaperModel

/// The line to a model that is not Claude: OpenAI, Gemini, or a server on this Mac. One
/// loop serves them, in one of two dialects of OpenAI's API: Chat Completions, which Gemini
/// and local servers speak, and Responses, which OpenAI's own newer models need for tools.
/// It runs in the app, with no Node, and says what the Node program says for Claude (`Assistant/sidecar.mjs` lists
/// the messages), so a chat does not know which of the two it is talking to: the same four
/// tools, the same building while the model writes.
public final class ChatTransport: AssistantTransport {
    /// The ways of speaking a tool-calling conversation directly from Swift.
    public enum Dialect: Sendable {
        /// `chat/completions`: messages, with tool calls on the assistant's (Gemini, local servers).
        case completions
        /// `responses`: a list of items, where a call and its answer are items of their own (OpenAI).
        case responses
        /// `messages`: Anthropic Messages API with native prompt caching and tool_result images (Claude API key).
        case anthropic
    }

    public struct Config {
        /// Who answers, for the words of an error.
        public var name: String
        /// Where the API is: `chat/completions` and `models` are found under it.
        public var base: URL
        public var key: String?
        public var model: String
        /// Whether the model is shown pictures. One that reads only text is told there was one.
        public var sendsPictures = true
        /// Whether a thinking level is passed on.
        public var sendsEffort = true
        /// Whether Chat Completions requests `stream_options.include_usage` (cloud endpoints
        /// support it regardless of reasoning support; omitted for unknown local servers).
        public var sendsUsage = true
        /// Whether it has a faster, dearer way of answering to ask for: OpenAI's Fast tier.
        public var sendsFast = false
        public var dialect = Dialect.completions
        /// Whether the tools are sent. OpenRouter refuses a request with tools to a model it
        /// says cannot call them, so such a model can only talk.
        public var sendsTools = true
        /// The thinking levels the model takes, when it said (OpenRouter's `supported_efforts`).
        /// Nil caps them at high, as OpenAI's and Gemini's compatible APIs do.
        public var efforts: [String]?
        /// Whether the Anthropic dialect sends the key as `Authorization: Bearer`, as gateways
        /// that speak Messages for other models do (OpenCode Go), and not as Anthropic's `x-api-key`.
        public var sendsKeyAsBearer = false
        /// Whether the Anthropic dialect asks for Claude's own extras: a fallback model when the
        /// one asked for is busy, and the beta header that turns it on. Another model behind
        /// the same API is not sent them.
        public var asksClaudeFallbacks = true
        /// Headers sent with every request besides those of the dialect, such as a client's own
        /// user agent and a conversation's id (OpenCode Go asks for both).
        public var headers: [String: String] = [:]
        /// The words for a failed answer that this server says in its own way, from its status
        /// and body; nil leaves them to `AIService.problem`. An answer it explains is not retried.
        public var explain: ((Int, String) -> String?)?

        public init(
            name: String, base: URL, key: String?, model: String, sendsPictures: Bool = true, sendsEffort: Bool = true,
            sendsFast: Bool = false, dialect: Dialect = .completions, sendsUsage: Bool = true
        ) {
            self.dialect = dialect
            self.sendsFast = sendsFast
            self.name = name
            self.base = base
            self.key = key
            self.model = model
            self.sendsPictures = sendsPictures
            self.sendsEffort = sendsEffort
            self.sendsUsage = sendsUsage
        }
    }

    /// What a tool gave, carried across the wait for it. It only ever moves on the main actor.
    private struct Answer: @unchecked Sendable {
        var value: [String: Any]
    }

    typealias Lines = (URLRequest) async throws -> (Int, AsyncThrowingStream<String, Error>)

    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?

    /// How many times the model may be asked in one answer, as the Node program allows Claude.
    static let mostTurns = 80
    /// A chat that leads agents has more to do in one answer.
    static let mostTurnsLeading = 200
    /// HTTP status codes worth retrying with exponential backoff (rate limits and transient upstream failures).
    static let retryableStatuses: Set<Int> = [429, 500, 502, 503, 529]
    /// Maximum automatic retries per HTTP turn.
    static let maxRetries = 3

    private(set) var config: Config
    /// Reads the saved key again before each request, so one replaced in Settings after
    /// it was refused is the one the next message goes out with.
    var currentKey: (() -> String?)?
    /// Why the line cannot open, such as a key that was never entered.
    private let problem: String?
    /// How the request is sent; tests answer it themselves.
    var lines: Lines = ChatTransport.stream
    /// Backoff sleep between retries; tests replace this to avoid waiting.
    var sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    private var system = ""
    private var effort: String?
    /// Whether answers are asked for at the provider's fast tier.
    private var fast = false
    /// Whether the model is given the tools for handing work to agents.
    private var agents = false
    /// Whether the model is given the tool for asking the person (`QuestionTool`).
    private var questions = false
    /// What was last said about the tier answers come at, so it is said once.
    private var saidTier: String?
    /// The conversation as the API takes it.
    private(set) var messages: [[String: Any]] = []
    private var answering: Task<Void, Never>?
    /// Tool calls the app has been asked to run, by the id it answers with.
    private var waiting: [String: CheckedContinuation<Answer, Never>] = [:]
    private var asked = 0
    private var requests = 0
    private var stopped = false

    public init(_ config: Config, problem: String? = nil) {
        self.config = config
        self.problem = problem
    }

    public func start(progress: @escaping (String) -> Void) async throws {
        if let problem { throw AssistantSetupError(message: problem) }
    }

    /// Sends the instructions and tools with a placeholder message, asking for one word and
    /// not waiting for it. A server that keeps its prompt cache then has the start of every
    /// request of this chat read before the person sends the first.
    public func warm(systemPrompt: String, agents: Bool, questions: Bool) -> Task<Void, Never>? {
        // Only a server on this Mac: the instructions name the document's components, and
        // are not sent elsewhere for a message that may never be.
        guard problem == nil, AssistantSettings.isOnThisMac(config.base) else { return nil }
        var config = config
        if let key = currentKey?() { config.key = key }
        let request = ChatRequest.build(
            config, effort: nil, agents: agents, questions: questions, system: systemPrompt,
            messages: [ChatRequest.user(".", pictures: [], shown: config.sendsPictures, dialect: config.dialect)],
            warming: true
        )
        let lines = lines
        return Task {
            // Read to the end, so the request runs its course; what it says does not matter.
            // Cancelling the task gives the request up.
            guard let (_, stream) = try? await lines(request) else { return }
            do { for try await _ in stream {} } catch {}
        }
    }

    public func send(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "start":
            system = message["systemPrompt"] as? String ?? ""
            effort = message["effort"] as? String
            fast = message["fast"] as? Bool ?? false
            agents = message["agents"] as? Bool ?? false
            questions = message["questions"] as? Bool ?? false
            if !config.model.isEmpty { onMessage?(["type": "model", "model": config.model]) }
        case "effort":
            effort = message["effort"] as? String
        case "fast":
            fast = message["on"] as? Bool ?? false
            saidTier = nil
        case "agents":
            agents = message["on"] as? Bool ?? false
        case "user":
            let next = ChatRequest.user(
                message["text"] as? String ?? "", pictures: message["images"] as? [[String: Any]] ?? [],
                shown: config.sendsPictures, dialect: config.dialect
            )
            // Strict OpenAI-compatible local servers and Anthropic reject adjacent user messages.
            if (config.dialect == .completions || config.dialect == .anthropic),
               let last = messages.last, last["role"] as? String == "user" {
                messages[messages.count - 1] = ChatRequest.mergingUser(last, with: next, dialect: config.dialect)
            } else {
                messages.append(next)
            }
            guard answering == nil else { return }
            answering = Task { [weak self] in await self?.answer() }
        case "tool_result":
            guard let id = message["id"] as? String else { return }
            waiting.removeValue(forKey: id)?.resume(returning: Answer(value: message))
        case "interrupt":
            answering?.cancel()
            letGo()
        default:
            break
        }
    }

    public func stop() {
        stopped = true
        answering?.cancel()
        letGo()
    }

    isolated deinit {
        stopped = true
        answering?.cancel()
        letGo()
    }

    /// Answers every call the app was asked to run, so nothing waits on a stopped answer.
    private func letGo() {
        let all = waiting
        waiting = [:]
        for continuation in all.values {
            continuation.resume(returning: Answer(value: ["text": "Stopped by the user.", "isError": true]))
        }
    }

    private func emit(_ message: [String: Any]) {
        guard !stopped else { return }
        onMessage?(message)
    }

    // MARK: Answering

    /// One answer: asks the model, runs the tools it calls, and asks again with what they
    /// gave, until it has nothing more to call.
    private func answer() async {
        var failure: String?
        /// The conversation as the person's message left it, to go back to if no answer comes.
        let asked = messages.count
        var reader = ChatStream(request: 0, dialect: config.dialect)
        /// Whether what `reader` read is in the conversation yet.
        var kept = true
        /// Whether an earlier request of this answer said anything, so the next words start apart.
        var spoke = false
        do {
            var turns = 0
            while true {
                turns += 1
                let most = agents ? Self.mostTurnsLeading : Self.mostTurns
                guard turns <= most else {
                    failure = "The agent stopped after \(most) steps. Send a message to let it go on."
                    break
                }
                requests += 1
                if let currentKey { config.key = currentKey() }
                reader = ChatStream(request: requests, dialect: config.dialect)
                kept = false
                let request = ChatRequest.build(
                    config, effort: effort, fast: fast, agents: agents, questions: questions, system: system, messages: messages
                )
                let (status, stream) = try await sendWithRetry(request)
                guard status == 200 else {
                    var body = ""
                    for try await line in stream { body += line + "\n" }
                    failure = config.explain?(status, body) ?? AIService.problem(status: status, body: Data(body.utf8), name: config.name)
                    break
                }
                // An answer of 200 that is not a stream of events (a proxy's page, plain JSON)
                // is kept whole, to say what it was instead of ending with nothing.
                var events = 0
                var other = ""
                for try await line in stream {
                    if EventStream.payload(line) != nil || line.hasPrefix("data:") || line.hasPrefix("event:") {
                        events += 1
                    } else if other.utf8.count < 64_000 {
                        other += line + "\n"
                    }
                    for event in reader.read(line) {
                        if spoke, event["type"] as? String == "text" {
                            spoke = false
                            emit(["type": "text", "delta": "\n\n"])
                        }
                        emit(event)
                    }
                }
                try Task.checkCancellation()
                // Words held back in case they began a tag are said once nothing more comes.
                for event in reader.finish() {
                    if spoke, event["type"] as? String == "text" {
                        spoke = false
                        emit(["type": "text", "delta": "\n\n"])
                    }
                    emit(event)
                }
                // The answer says which tier served it: a fast request can come back standard.
                if fast, config.sendsFast, let tier = reader.tier, tier != saidTier {
                    saidTier = tier
                    let isFast = ChatRequest.fastTiers.contains(tier)
                    emit(["type": "fast", "state": isFast ? "on" : "off", "reason": isFast ? NSNull() : "tier:\(tier)" as Any])
                }
                if let problem = reader.failure {
                    failure = problem
                    break
                }
                if events == 0 {
                    let said = AIService.problem(status: status, body: Data(other.utf8), name: config.name)
                    failure = other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "\(config.name) sent an empty answer." : (said == "\(config.name) answered 200." ? "\(config.name) sent an answer that could not be read." : said)
                    break
                }
                messages += reader.items
                kept = true
                spoke = spoke || !reader.text.isEmpty
                let calls = reader.calls
                guard !calls.isEmpty else { break }
                var pictures: [(tool: String, data: String, mediaType: String)] = []
                var anthropicResults: [(call: ChatStream.Call, text: String, isError: Bool, pictures: [(data: String, mediaType: String)])] = []
                for call in calls {
                    let result: [String: Any]
                    if Task.isCancelled {
                        result = ["text": "Stopped by the user.", "isError": true]
                    } else if let input = call.input {
                        result = await ask(call, input: input)
                    } else {
                        // What was built from a call that cannot be read is taken back.
                        emit(["type": "tool_abandoned", "useId": call.useId])
                        result = ["text": "The arguments of this call were not valid JSON. Call it again.", "isError": true]
                    }
                    let images = result["images"] as? [String] ?? []
                    let types = result["imageMediaTypes"] as? [String] ?? []
                    let callPictures: [(data: String, mediaType: String)] = images.enumerated().map { index, data in
                        (data, index < types.count ? types[index] : "image/jpeg")
                    }
                    if config.dialect == .anthropic {
                        anthropicResults.append((
                            call, result["text"] as? String ?? "", result["isError"] as? Bool ?? false, callPictures
                        ))
                    } else {
                        messages.append(ChatRequest.answer(to: call, result["text"] as? String ?? "", dialect: config.dialect))
                        for pic in callPictures { pictures.append((call.name, pic.data, pic.mediaType)) }
                    }
                }
                if config.dialect == .anthropic {
                    messages.append(ChatRequest.anthropicToolResults(anthropicResults, shown: config.sendsPictures))
                } else if !pictures.isEmpty {
                    // A tool's answer is text only in Completions/Responses, so pictures follow as a message.
                    messages.append(ChatRequest.pictures(pictures, shown: config.sendsPictures, dialect: config.dialect))
                }
                try Task.checkCancellation()
            }
        } catch {
            if Task.isCancelled {
                // What was said before Stop stays in the conversation.
                if !kept, !reader.text.isEmpty { messages.append(ChatRequest.said(reader.text, dialect: config.dialect)) }
            } else {
                failure = Self.words(for: error, config: config)
            }
        }
        answering = nil
        // Nothing answered the person's message: it leaves the conversation, so sending it
        // again does not put two of theirs in a row.
        if failure != nil, messages.count == asked, asked > 0, messages[asked - 1]["role"] as? String == "user" {
            messages.removeLast()
        }
        if let failure { emit(["type": "error", "message": failure]) }
        emit(["type": "done"])
    }

    /// Sends a request with bounded exponential backoff on transient HTTP 429/5xx or dropped
    /// connections so rapid ideation and 6-way Multi-Agent fan-outs do not fail on momentary hiccups.
    private func sendWithRetry(_ request: URLRequest) async throws -> (Int, AsyncThrowingStream<String, Error>) {
        var attempt = 0
        while true {
            do {
                let (status, stream) = try await lines(request)
                if Self.retryableStatuses.contains(status), attempt < Self.maxRetries {
                    // Drain error stream before retrying.
                    var lines: [String] = []
                    do { for try await line in stream { lines.append(line) } } catch {}
                    try Task.checkCancellation()
                    // A server that says why in words of its own (an allowance used up) is not
                    // asked again: the same answer would come back.
                    if let explain = config.explain, explain(status, lines.map { $0 + "\n" }.joined()) != nil {
                        return (status, AsyncThrowingStream { continuation in
                            for line in lines { continuation.yield(line) }
                            continuation.finish()
                        })
                    }
                    let delay = min(0.5 * pow(2.0, Double(attempt)), 8.0) + Double.random(in: 0...0.25)
                    attempt += 1
                    try await sleep(delay)
                    continue
                }
                return (status, stream)
            } catch let error as URLError
                where [.networkConnectionLost, .timedOut].contains(error.code) && attempt < Self.maxRetries {
                try Task.checkCancellation()
                let delay = min(0.5 * pow(2.0, Double(attempt)), 8.0) + Double.random(in: 0...0.25)
                attempt += 1
                try await sleep(delay)
            }
        }
    }

    /// Has the app run a call, and waits for what it gives.
    private func ask(_ call: ChatStream.Call, input: [String: Any]) async -> [String: Any] {
        asked += 1
        let id = "call-\(asked)"
        let message: [String: Any] = ["type": "tool_call", "id": id, "name": call.name, "input": input, "useId": call.useId]
        let answer: Answer = await withCheckedContinuation { continuation in
            waiting[id] = continuation
            emit(message)
            // Nobody is listening any more: do not wait for an answer that cannot come.
            if stopped { waiting.removeValue(forKey: id)?.resume(returning: Answer(value: ["text": "Stopped.", "isError": true])) }
        }
        return answer.value
    }

    static func words(for error: Error, config: Config) -> String {
        if let url = error as? URLError, [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .timedOut, .notConnectedToInternet].contains(url.code) {
            let place = ExtensionManifest.isLoopback(config.base.host ?? "")
                ? "the server at \(config.base.absoluteString). Is it running?"
                : "\(config.base.host ?? config.name)."
            return "Could not reach \(place)"
        }
        return error.localizedDescription
    }

    // MARK: The network

    /// Sends a request and gives its answer line by line. A request to this Mac says so in a
    /// way the app's own agent port refuses, on every redirect too (`PrototypeNetwork.session`).
    static func stream(_ request: URLRequest) async throws -> (Int, AsyncThrowingStream<String, Error>) {
        try await EventStream.lines(of: request)
    }

    /// The models a server has, as its `models` endpoint lists them.
    static func models(base: URL, key: String?) async throws -> [String] {
        let (data, response) = try await PrototypeNetwork.session.data(for: ChatRequest.models(base: base, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw AssistantSetupError(message: AIService.problem(status: status, body: data, name: "The server"))
        }
        return ChatRequest.modelIDs(in: data)
    }

    /// The models a server has, with whatever it says of each (`ModelCatalog.parse`).
    static func catalog(base: URL, key: String?) async throws -> [CatalogModel] {
        let (data, response) = try await PrototypeNetwork.session.data(for: ChatRequest.models(base: base, key: key))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw AssistantSetupError(message: AIService.problem(status: status, body: data, name: "The server"))
        }
        guard let models = ModelCatalog.parse(data) else {
            throw AssistantSetupError(message: "The server answered, but not with a list of models. Is the address its API's, ending in /v1?")
        }
        return models
    }
}

// MARK: - Server-Sent Events

/// What the assistant's chats and the AI patches share to read a streamed answer: sending
/// it, its lines as they arrive, and the JSON of each `data:` line.
enum EventStream {
    /// Sends a request through `PrototypeNetwork.session` (ephemeral, and guarded on every
    /// redirect) and gives the answer's status and its lines as they come. Cancelling the
    /// stream's reader cancels the request.
    static func lines(
        of request: URLRequest, session: URLSession = PrototypeNetwork.session
    ) async throws -> (Int, AsyncThrowingStream<String, Error>) {
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (status, stream)
    }

    /// The JSON an event's `data:` line carries; nil for any other line and for `[DONE]`.
    static func payload(_ line: String) -> Data? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return nil }
        return Data(payload.utf8)
    }

    /// The same, as an object.
    static func object(_ line: String) -> [String: Any]? {
        payload(line).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
}

// MARK: - Requests

/// What is sent: plain functions, so tests read them without a network.
enum ChatRequest {
    /// The assistant's built-in tools, from the schemas outside agents are given
    /// (`AgentServer.tools`), without the argument that picks a document.
    static let tools: [(name: String, description: String, parameters: Any)] = {
        let names = ["get_document", "edit_document", "view_prototype", "interact_prototype", "inspect_prototype", "undo", "redo"] + AssistantToolbox.diagnosticNames
        var list: [(name: String, description: String, parameters: Any)] = AgentServer.tools.compactMap { tool in
            guard let name = tool["name"] as? String, names.contains(name),
                  var schema = tool["inputSchema"] as? [String: Any] else { return nil }
            var properties = schema["properties"] as? [String: Any] ?? [:]
            properties["document"] = nil
            properties["variation"] = nil
            schema["properties"] = properties
            // The assistant has no get_reference: what it holds is in its instructions.
            let description = (tool["description"] as? String ?? "").replacingOccurrences(of: "get_reference", with: "your instructions")
            return (name, description, plain(schema))
        }
        // Recordings are asynchronous and belong to the built-in chat. Share the
        // interaction vocabulary, including view targeting and multi-touch.
        if let schema = list.first(where: { $0.name == "interact_prototype" })?.parameters as? [String: Any],
           var properties = schema["properties"] as? [String: Any] {
            properties.removeValue(forKey: "frames")
            properties["seconds"] = ["type": "number", "description": "Total clip length including steps, 0.25–8 seconds (default 3)."]
            properties["review"] = ["type": "array", "items": ["type": "number"],
                                    "description": "Send this alone to inspect 1–12 timestamps in seconds from this chat’s latest clip. Returns nearest frames without recording again."] as [String: Any]
            properties["samples"] = ["type": "integer", "description": "Number of frames to inspect, 2–12 (default 8)."]
            properties["live"] = ["type": "boolean", "description": "Observe the running Viewer. Defaults to true if available and no steps or screen. Use false for a fresh run."]
            list.append(("record_prototype",
                         "Record a silent movie to debug motion. Returns chronological timestamped images. Optional steps (up to 60) or screen run on an isolated copy and cannot be combined with live:true.",
                         ["type": "object", "properties": properties] as [String: Any]))
        }
        return list
    }()

    /// The same tools for the Node program, which turns each JSON Schema into the Agent
    /// SDK's own (`Assistant/sidecar.mjs`, `shapeOf`).
    static func sidecarTools(agents: Bool = false, questions: Bool = false) -> [[String: Any]] {
        tools(agents: agents, questions: questions).map { ["name": $0.name, "description": $0.description, "inputSchema": $0.parameters] }
    }

    /// The tools of a chat: the seven, the one for asking the person when someone is there to
    /// answer, and those for handing work to agents when it may.
    static func tools(agents: Bool, questions: Bool = false) -> [(name: String, description: String, parameters: Any)] {
        tools + (questions ? [QuestionTool.tool] : []) + (agents ? AgentTools.tools : [])
    }

    static func tools(for dialect: ChatTransport.Dialect, agents: Bool = false, questions: Bool = false) -> [[String: Any]] {
        var list = tools(agents: agents, questions: questions).map { tool -> [String: Any] in
            switch dialect {
            case .completions:
                return ["type": "function", "function": ["name": tool.name, "description": tool.description, "parameters": tool.parameters]]
            case .responses:
                // Not strict: an operation is an object of any shape, which strict schemas cannot say.
                return ["type": "function", "name": tool.name, "description": tool.description, "parameters": tool.parameters, "strict": false]
            case .anthropic:
                return ["name": tool.name, "description": tool.description, "input_schema": tool.parameters]
            }
        }
        // Cache the tool definitions prefix on Anthropic Messages API.
        if dialect == .anthropic, !list.isEmpty {
            list[list.count - 1]["cache_control"] = ["type": "ephemeral"]
        }
        return list
    }

    /// A schema every provider takes: Gemini refuses a list of choices on anything but text.
    static func plain(_ schema: Any) -> Any {
        if let list = schema as? [Any] { return list.map(plain) }
        guard var object = schema as? [String: Any] else { return schema }
        if object["enum"] != nil, object["type"] as? String != "string" { object["enum"] = nil }
        return object.mapValues(plain)
    }

    /// The tiers OpenAI names when an answer came fast ("priority" is its older word for it).
    static let fastTiers: Set<String> = ["fast", "priority", "ultrafast"]

    static func build(
        _ config: ChatTransport.Config, effort: String?, fast: Bool = false, agents: Bool = false, questions: Bool = false, system: String,
        messages: [[String: Any]], withTools: Bool = true, warming: Bool = false
    ) -> URLRequest {
        var body: [String: Any] = ["model": config.model, "stream": true]
        // A warm-up wants the prompt read, not an answer: one token, all at once.
        if warming {
            body["stream"] = false
            body[config.dialect == .responses ? "max_output_tokens" : "max_tokens"] = 1
        }
        let outgoingMessages = prunedMessages(messages, keepingToolPictures: 2, dialect: config.dialect)
        let level = config.sendsEffort ? reasoning(effort, supported: config.efforts) : nil
        let path: String
        switch config.dialect {
        case .completions:
            path = "chat/completions"
            body["messages"] = (system.isEmpty ? [] : [["role": "system", "content": system]]) + outgoingMessages
            if let level { body["reasoning_effort"] = level }
            // Cloud OpenAI-compatible endpoints (Gemini, OpenRouter) report token usage on the
            // final chunk when requested; omit on local servers that may reject unknown fields.
            if !warming, config.sendsUsage { body["stream_options"] = ["include_usage": true] }
        case .responses:
            path = "responses"
            body["input"] = outgoingMessages
            if !system.isEmpty { body["instructions"] = system }
            responsesEffort(level, into: &body)
            // Nothing is kept on the server, so what the model thought comes back sealed and
            // is sent again with the conversation, which a call's answer needs.
            body["store"] = false
            body["include"] = ["reasoning.encrypted_content"]
            // OpenAI's Fast mode: the same model, quicker, at a premium. Off is said outright:
            // left out, a project whose own default is Fast would go on being billed for it
            // with the switch off.
            if config.sendsFast { body["service_tier"] = fast ? "fast" : "default" }
        case .anthropic:
            path = "messages"
            body["max_tokens"] = warming ? 1 : 32_768
            if !system.isEmpty {
                body["system"] = [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]]
            }
            body["messages"] = withAnthropicCacheBreakpoint(outgoingMessages)
            if config.sendsEffort, let effort, !effort.isEmpty {
                // A model that named its levels gets the nearest it takes; Claude takes them all.
                let taken = config.efforts == nil ? effort : reasoning(effort, supported: config.efforts)
                if let taken { body["output_config"] = ["effort": taken] }
            }
            if config.asksClaudeFallbacks, !config.model.contains("haiku") {
                body["fallbacks"] = "default"
            }
            if config.sendsFast, fast {
                body["service_tier"] = "auto"
            }
        }
        if withTools, config.sendsTools { body["tools"] = tools(for: config.dialect, agents: agents, questions: questions) }
        var request = URLRequest(url: config.base.appendingPathComponent(path), timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if config.dialect == .anthropic {
            if let key = config.key, !key.isEmpty {
                if config.sendsKeyAsBearer {
                    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                } else {
                    request.setValue(key, forHTTPHeaderField: "x-api-key")
                }
            }
            request.setValue(AIService.anthropicVersion, forHTTPHeaderField: "anthropic-version")
            if config.asksClaudeFallbacks, !config.model.contains("haiku") {
                request.setValue(AIService.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
            }
        } else if let key = config.key, !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        for (field, value) in config.headers { request.setValue(value, forHTTPHeaderField: field) }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return PrototypeNetwork.guarded(request)
    }

    static func models(base: URL, key: String?, headers: [String: String] = [:]) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("models"), timeoutInterval: 15)
        if let key, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        return PrototypeNetwork.guarded(request)
    }

    static func modelIDs(in data: Data) -> [String] {
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = object?["data"] as? [[String: Any]] ?? object?["models"] as? [[String: Any]] ?? []
        return list.compactMap { $0["id"] as? String ?? $0["name"] as? String }.sorted()
    }

    /// How the Responses API takes a thinking level; the AI patches send theirs this way too.
    static func responsesEffort(_ level: String?, into body: inout [String: Any]) {
        if let level { body["reasoning"] = ["effort": level] }
    }

    /// The assistant's thinking levels, least first, as OpenRouter names them too.
    static let efforts = ["minimal", "low", "medium", "high", "xhigh", "max"]

    /// The assistant's thinking levels as these APIs name them: they stop at high, unless the
    /// model said which it takes.
    static func reasoning(_ effort: String?, supported: [String]? = nil) -> String? {
        let taken = efforts.indices.filter { supported?.contains(efforts[$0]) == true }
        if !taken.isEmpty, let effort, let wanted = efforts.firstIndex(of: effort) {
            // The level asked for, or the nearest the model takes below it, or its lowest.
            return efforts[taken.last { $0 <= wanted } ?? taken[0]]
        }
        return switch effort {
        case "low", "medium", "high": effort
        case "xhigh", "max": "high"
        default: nil
        }
    }

    /// A message of the person's. Pictures follow the text, each after the line that says
    /// what it is, as they do for Claude.
    static func user(_ text: String, pictures: [[String: Any]], shown: Bool, dialect: ChatTransport.Dialect = .completions) -> [String: Any] {
        guard !pictures.isEmpty else { return ["role": "user", "content": text] }
        guard shown else {
            let count = pictures.count == 1 ? "A picture was" : "\(pictures.count) pictures were"
            return ["role": "user", "content": text + "\n\n[\(count) attached, but this model is not shown pictures.]"]
        }
        var content = [words(text, dialect)]
        for picture in pictures {
            if let label = picture["label"] as? String, !label.isEmpty { content.append(words(label, dialect)) }
            let type = picture["mediaType"] as? String ?? "image/jpeg"
            content.append(image(picture["data"] as? String ?? "", type: type, dialect))
        }
        return ["role": "user", "content": content]
    }

    /// What tools drew, which a tool's own answer cannot carry.
    static func pictures(_ pictures: [(tool: String, data: String, mediaType: String)], shown: Bool, dialect: ChatTransport.Dialect = .completions) -> [String: Any] {
        guard shown else {
            return ["role": "user", "content": "[The prototype was drawn, but this model is not shown pictures. Go by get_document.]"]
        }
        var content: [[String: Any]] = []
        for picture in pictures {
            content.append(words("A picture from \(picture.tool):", dialect))
            content.append(image(picture.data, type: picture.mediaType, dialect))
        }
        return ["role": "user", "content": content]
    }

    /// Merges two adjacent user messages into one multimodal content array so strict
    /// chat templates never see two consecutive `user` roles.
    static func mergingUser(_ first: [String: Any], with second: [String: Any], dialect: ChatTransport.Dialect) -> [String: Any] {
        func blocks(_ message: [String: Any]) -> [[String: Any]] {
            if let list = message["content"] as? [[String: Any]] { return list }
            if let text = message["content"] as? String { return [words(text, dialect)] }
            return []
        }
        return ["role": "user", "content": blocks(first) + blocks(second)]
    }

    /// Native Anthropic tool results with inline image blocks.
    static func anthropicToolResults(
        _ results: [(call: ChatStream.Call, text: String, isError: Bool, pictures: [(data: String, mediaType: String)])],
        shown: Bool
    ) -> [String: Any] {
        let blocks: [[String: Any]] = results.map { item in
            var block: [String: Any] = ["type": "tool_result", "tool_use_id": item.call.id]
            if item.isError { block["is_error"] = true }
            if item.pictures.isEmpty || !shown {
                let text = !item.pictures.isEmpty && !shown
                    ? item.text + "\n[The prototype was drawn, but this model is not shown pictures.]"
                    : item.text
                block["content"] = text
            } else {
                var content: [[String: Any]] = [["type": "text", "text": item.text]]
                for pic in item.pictures {
                    content.append(image(pic.data, type: pic.mediaType, .anthropic))
                }
                block["content"] = content
            }
            return block
        }
        return ["role": "user", "content": blocks]
    }

    /// Places a prompt cache breakpoint on the last user message so multi-turn conversations
    /// cache the growing history across tool rounds.
    static func withAnthropicCacheBreakpoint(_ messages: [[String: Any]]) -> [[String: Any]] {
        guard let lastUser = messages.lastIndex(where: { $0["role"] as? String == "user" }) else { return messages }
        var copy = messages
        var msg = copy[lastUser]
        if let text = msg["content"] as? String {
            msg["content"] = [["type": "text", "text": text, "cache_control": ["type": "ephemeral"]]]
        } else if var blocks = msg["content"] as? [[String: Any]], !blocks.isEmpty {
            blocks[blocks.count - 1]["cache_control"] = ["type": "ephemeral"]
            msg["content"] = blocks
        }
        copy[lastUser] = msg
        return copy
    }

    /// Keeps only the most recent `keepingToolPictures` turns of tool-returned prototype
    /// screenshots in the outgoing payload, replacing older ones with a short note so long
    /// ideation chats do not re-upload megabytes of stale screenshots on every turn.
    static func prunedMessages(_ messages: [[String: Any]], keepingToolPictures limit: Int, dialect: ChatTransport.Dialect) -> [[String: Any]] {
        if dialect == .anthropic {
            func hasToolResultImage(_ message: [String: Any]) -> Bool {
                guard message["role"] as? String == "user", let blocks = message["content"] as? [[String: Any]] else { return false }
                return blocks.contains { block in
                    guard block["type"] as? String == "tool_result", let inner = block["content"] as? [[String: Any]] else { return false }
                    return inner.contains { $0["type"] as? String == "image" }
                }
            }
            let indices = messages.indices.filter { hasToolResultImage(messages[$0]) }
            guard indices.count > limit else { return messages }
            let drop = Set(indices.dropLast(limit))
            return messages.enumerated().map { index, message in
                guard drop.contains(index), let blocks = message["content"] as? [[String: Any]] else { return message }
                let trimmed: [[String: Any]] = blocks.map { block in
                    guard block["type"] as? String == "tool_result", let inner = block["content"] as? [[String: Any]] else { return block }
                    var updated = block
                    updated["content"] = inner.map { part -> [String: Any] in
                        part["type"] as? String == "image" ? ["type": "text", "text": "[Earlier prototype screenshot omitted]"] : part
                    }
                    return updated
                }
                var copy = message
                copy["content"] = trimmed
                return copy
            }
        }
        func isToolPictureLabel(_ part: [String: Any]) -> Bool {
            (part["text"] as? String)?.hasPrefix("A picture from ") == true
        }
        func isImageBlock(_ part: [String: Any]) -> Bool {
            let type = part["type"] as? String ?? ""
            return type == "image_url" || type == "input_image"
        }
        func hasToolPicturePair(_ message: [String: Any]) -> Bool {
            guard message["role"] as? String == "user", let parts = message["content"] as? [[String: Any]], parts.count >= 2 else {
                return false
            }
            for i in 0..<(parts.count - 1) where isToolPictureLabel(parts[i]) && isImageBlock(parts[i + 1]) {
                return true
            }
            return false
        }
        let indices = messages.indices.filter { hasToolPicturePair(messages[$0]) }
        guard indices.count > limit else { return messages }
        let drop = Set(indices.dropLast(limit))
        return messages.enumerated().map { index, message in
            guard drop.contains(index), let parts = message["content"] as? [[String: Any]] else { return message }
            // Only replace image blocks immediately preceded by "A picture from …" so any
            // user-attached reference pictures merged into the same user turn stay intact.
            var trimmed: [[String: Any]] = []
            trimmed.reserveCapacity(parts.count)
            var i = 0
            while i < parts.count {
                if i + 1 < parts.count, isToolPictureLabel(parts[i]), isImageBlock(parts[i + 1]) {
                    trimmed.append(parts[i])
                    trimmed.append(words("[Earlier prototype screenshot omitted]", dialect))
                    i += 2
                } else {
                    trimmed.append(parts[i])
                    i += 1
                }
            }
            var copy = message
            copy["content"] = trimmed
            return copy
        }
    }

    /// What a tool gave, as the answer to the call that asked.
    static func answer(to call: ChatStream.Call, _ text: String, dialect: ChatTransport.Dialect) -> [String: Any] {
        switch dialect {
        case .completions: ["role": "tool", "tool_call_id": call.id, "content": text]
        case .responses: ["type": "function_call_output", "call_id": call.id, "output": text]
        case .anthropic: ["type": "tool_result", "tool_use_id": call.id, "content": text]
        }
    }

    /// Words of the model's that were cut short, kept in the conversation.
    static func said(_ text: String, dialect: ChatTransport.Dialect) -> [String: Any] {
        switch dialect {
        case .completions: ["role": "assistant", "content": text]
        case .responses: ["role": "assistant", "content": [["type": "output_text", "text": text]]]
        case .anthropic: ["role": "assistant", "content": [["type": "text", "text": text]]]
        }
    }

    static func words(_ text: String, _ dialect: ChatTransport.Dialect) -> [String: Any] {
        ["type": dialect == .responses ? "input_text" : "text", "text": text]
    }

    static func image(_ base64: String, type: String, _ dialect: ChatTransport.Dialect) -> [String: Any] {
        let url = "data:\(type);base64,\(base64)"
        switch dialect {
        case .completions: return ["type": "image_url", "image_url": ["url": url]]
        case .responses: return ["type": "input_image", "image_url": url]
        case .anthropic: return ["type": "image", "source": ["type": "base64", "media_type": type, "data": base64]]
        }
    }
}

// MARK: - Reading the answer

/// Reads one streamed answer, a line at a time, and says what to tell the chat as it goes.
struct ChatStream {
    /// A tool call the model wrote.
    struct Call {
        /// The provider's id for it, which the tool's answer must name.
        var id: String
        /// Ours, which never repeats in a chat (some servers call every call `call_0`).
        var useId: String
        var name = ""
        var arguments = ""
        /// What else came with the call, sent back as it was: Gemini keeps a signature there.
        var extra: [String: Any] = [:]
        var scanner = ItemScanner()
        var announced = false

        /// The arguments as an object; nil when they are not one.
        var input: [String: Any]? {
            let text = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return [:] }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        }
    }

    /// Which request of the chat this is, for ids of its own.
    let request: Int
    let dialect: ChatTransport.Dialect
    /// What a Responses or Anthropic answer was made of, to send back as it came.
    private var outputs: [[String: Any]] = []
    /// Open content blocks in an Anthropic SSE stream, keyed by block index.
    private var anthropicBlocks: [Int: [String: Any]] = [:]
    private(set) var text = ""
    private var order: [Int] = []
    private var byIndex: [Int: Call] = [:]
    private(set) var failure: String?
    /// The tier a Responses answer says it was served at.
    private(set) var tier: String?
    /// Latest Anthropic turn's input/cached token counts from `message_start`, paired with
    /// `message_delta`'s cumulative output count so context occupancy stays accurate.
    private var anthropicInputTokens = 0
    private var anthropicCachedTokens = 0
    private var thinking = false
    /// Reasoning a local server left in the words.
    private var tags = ThinkTags()
    /// What OpenRouter says of a model's thinking (`reasoning_details`), pieced together as it
    /// streams. Sent back with the answer: Claude and Gemini through OpenRouter refuse the
    /// request after a tool call without the thinking (and its signature) that led to it.
    private(set) var reasoningDetails: [[String: Any]] = []

    init(request: Int, dialect: ChatTransport.Dialect = .completions) {
        self.request = request
        self.dialect = dialect
    }

    /// The answer as the conversation keeps it, in the dialect it came in.
    var items: [[String: Any]] {
        if dialect == .anthropic {
            return outputs.isEmpty ? [] : [["role": "assistant", "content": outputs]]
        }
        guard dialect == .responses else { return [message] }
        return outputs.map { item in
            // A call that cannot be read is kept as an empty one, or the next request is refused.
            guard item["type"] as? String == "function_call", let index = order.first(where: { byIndex[$0]?.id == item["call_id"] as? String }),
                  byIndex[index]?.input == nil else { return item }
            return item.merging(["arguments": "{}"]) { $1 }
        }
    }

    var calls: [Call] { order.compactMap { byIndex[$0] } }

    /// The answer as the conversation keeps it.
    var message: [String: Any] {
        var message: [String: Any] = ["role": "assistant", "content": text.isEmpty ? NSNull() : text as Any]
        if !order.isEmpty {
            message["tool_calls"] = calls.map { call -> [String: Any] in
                var item = call.extra
                item["id"] = call.id
                item["type"] = "function"
                // A call that cannot be read is kept as an empty one, or the next request is refused.
                item["function"] = ["name": call.name, "arguments": call.input == nil ? "{}" : (call.arguments.isEmpty ? "{}" : call.arguments)]
                return item
            }
        }
        if !reasoningDetails.isEmpty { message["reasoning_details"] = reasoningDetails }
        return message
    }

    /// Adds streamed pieces of `reasoning_details`: a piece with the index and type of one
    /// already begun goes on with it (its text, summary or sealed data run on, other fields
    /// are taken when given); any other begins a new one.
    static func merge(_ pieces: [[String: Any]], into details: inout [[String: Any]]) {
        for piece in pieces {
            guard let index = piece["index"] as? Int,
                  let at = details.firstIndex(where: { $0["index"] as? Int == index && $0["type"] as? String == piece["type"] as? String })
            else {
                details.append(piece)
                continue
            }
            var detail = details[at]
            for (key, value) in piece where !(value is NSNull) {
                if ["text", "summary", "data"].contains(key), let more = value as? String {
                    detail[key] = (detail[key] as? String ?? "") + more
                } else {
                    detail[key] = value
                }
            }
            details[at] = detail
        }
    }

    /// Takes one line of the stream and gives the messages for the chat that it completes.
    mutating func read(_ line: String) -> [[String: Any]] {
        guard let chunk = EventStream.object(line) else { return [] }
        if let error = chunk["error"] {
            failure = (error as? [String: Any])?["message"] as? String ?? (error as? String) ?? "The model reported an error."
            return []
        }
        if dialect == .responses { return readResponse(chunk) }
        if dialect == .anthropic { return readAnthropic(chunk) }
        var out: [[String: Any]] = []
        if let usage = chunk["usage"] as? [String: Any],
           let message = Self.completionsUsageMessage(usage) {
            out.append(message)
        }
        guard let choice = (chunk["choices"] as? [[String: Any]])?.first else { return out }
        let delta = choice["delta"] as? [String: Any] ?? choice["message"] as? [String: Any] ?? [:]

        // oMLX and LM Studio send the reasoning as `reasoning_content`, Ollama as `reasoning`;
        // a server with no reasoning parser leaves it in the words, inside <think> tags.
        let thought = delta["reasoning_content"] as? String ?? delta["reasoning"] as? String ?? ""
        think(thought, into: &out)
        if let details = delta["reasoning_details"] as? [[String: Any]] {
            Self.merge(details, into: &reasoningDetails)
        }
        if let words = delta["content"] as? String, !words.isEmpty {
            say(tags.read(words, atStart: text.isEmpty), into: &out)
        }
        for piece in delta["tool_calls"] as? [[String: Any]] ?? [] {
            let function = piece["function"] as? [String: Any] ?? [:]
            let id = piece["id"] as? String ?? ""
            // Servers that leave the index out send each call whole, one after another.
            // Without an id either, a piece that names a function begins a call and one that
            // does not goes on with the last.
            let continues = id.isEmpty && (function["name"] as? String ?? "").isEmpty
            let index = piece["index"] as? Int
                ?? order.first { !id.isEmpty && byIndex[$0]?.id == id }
                ?? (continues ? order.last : nil)
                ?? (order.max() ?? -1) + 1
            var call = byIndex[index] ?? Call(id: "", useId: "use-\(request)-\(index)")
            if byIndex[index] == nil { order.append(index) }
            if !id.isEmpty { call.id = id }
            if call.id.isEmpty { call.id = "call_\(request)_\(index)" }
            if let name = function["name"] as? String, !name.isEmpty { call.name = name }
            for (key, value) in piece where !["index", "id", "type", "function"].contains(key) { call.extra[key] = value }
            if !call.announced, !call.name.isEmpty {
                call.announced = true
                thinking = false
                out.append(["type": "tool_start", "name": call.name, "useId": call.useId])
            }
            if let more = function["arguments"] as? String, !more.isEmpty {
                call.arguments += more
                for item in call.scanner.read(more) {
                    out.append(["type": "tool_item", "name": call.name, "useId": call.useId, "item": item])
                }
            }
            byIndex[index] = call
        }
        return out
    }
}

extension ChatStream {
    /// What was held back when the stream ends: the start of what looked like a tag, said
    /// as what it turned out to be.
    mutating func finish() -> [[String: Any]] {
        var out: [[String: Any]] = []
        say(tags.finish(), into: &out)
        return out
    }

    /// Pieces of the words, each the thought or the answer.
    private mutating func say(_ pieces: [(Bool, String)], into out: inout [[String: Any]]) {
        for (isThought, piece) in pieces {
            if isThought {
                think(piece, into: &out)
            } else {
                thinking = false
                text += piece
                out.append(["type": "text", "delta": piece])
            }
        }
    }

    /// Says the model began to think, then passes on what it thought, so the person can
    /// read along while a slow model works.
    private mutating func think(_ thought: String, into out: inout [[String: Any]]) {
        guard !thought.isEmpty else { return }
        if !thinking {
            thinking = true
            out.append(["type": "thinking"])
        }
        out.append(["type": "thought", "delta": thought])
    }
}

/// Splits words that open with `<think>` into the thought and the answer after
/// `</think>`, holding back a tag cut in two by the stream until the rest arrives.
struct ThinkTags {
    private enum State { case undecided, inside, outside }
    private var state = State.undecided
    private var held = ""
    /// Just after `</think>`: the blank line between the thought and the answer, which may
    /// come in pieces of its own, is not the answer.
    private var afterThought = false

    static let open = "<think>"
    static let close = "</think>"

    /// The pieces of these words, each marked whether it is thought. `atStart` says no
    /// answer has been written yet, so a tag here opens the answer's thought.
    mutating func read(_ words: String, atStart: Bool) -> [(Bool, String)] {
        var rest = held + words
        held = ""
        var pieces: [(Bool, String)] = []
        while !rest.isEmpty {
            switch state {
            case .undecided:
                let trimmed = rest.drop { $0.isWhitespace }
                if !atStart {
                    state = .outside
                } else if trimmed.hasPrefix(Self.open) {
                    rest = String(trimmed.dropFirst(Self.open.count))
                    state = .inside
                } else if Self.open.hasPrefix(String(trimmed)) {
                    held = rest
                    return pieces
                } else {
                    state = .outside
                }
            case .inside:
                if let end = rest.range(of: Self.close) {
                    let thought = String(rest[..<end.lowerBound])
                    if !thought.isEmpty { pieces.append((true, thought)) }
                    rest = String(rest[end.upperBound...])
                    state = .outside
                    afterThought = true
                } else {
                    // Keep back what could be the start of the closing tag.
                    let keep = Self.partialSuffix(of: rest, toward: Self.close)
                    let thought = String(rest.dropLast(keep))
                    if !thought.isEmpty { pieces.append((true, thought)) }
                    held = String(rest.suffix(keep))
                    return pieces
                }
            case .outside:
                // The answer after the thought begins without the blank line between.
                if afterThought {
                    rest = String(rest.drop { $0.isNewline })
                    guard !rest.isEmpty else { return pieces }
                    afterThought = false
                }
                pieces.append((false, rest))
                return pieces
            }
        }
        return pieces
    }

    /// What is still held when no more words will come: inside a thought it was thought,
    /// otherwise it was words that only looked like the start of a tag.
    mutating func finish() -> [(Bool, String)] {
        defer { held = "" }
        guard !held.isEmpty else { return [] }
        return [(state == .inside, held)]
    }

    /// How many characters at the end of `text` begin `tag`.
    private static func partialSuffix(of text: String, toward tag: String) -> Int {
        for length in stride(from: min(tag.count - 1, text.count), through: 1, by: -1)
        where tag.hasPrefix(String(text.suffix(length))) {
            return length
        }
        return 0
    }
}

extension ChatStream {
    /// One event of a Responses stream.
    private mutating func readResponse(_ event: [String: Any]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let index = event["output_index"] as? Int ?? (order.max() ?? -1) + 1
        let item = event["item"] as? [String: Any] ?? [:]

        /// The call an item is, known from now on; says so the first time.
        func call(for item: [String: Any], at index: Int, into out: inout [[String: Any]]) -> Call {
            if let known = byIndex[index] { return known }
            order.append(index)
            var call = Call(id: item["call_id"] as? String ?? item["id"] as? String ?? "call_\(request)_\(index)", useId: "use-\(request)-\(index)")
            call.name = item["name"] as? String ?? ""
            call.announced = true
            thinking = false
            out.append(["type": "tool_start", "name": call.name, "useId": call.useId])
            return call
        }
        /// Takes arguments that arrived whole, when none had streamed.
        func fill(_ call: inout Call, with arguments: String?, into out: inout [[String: Any]]) {
            guard call.arguments.isEmpty, let arguments, !arguments.isEmpty else { return }
            call.arguments = arguments
            for item in call.scanner.read(arguments) {
                out.append(["type": "tool_item", "name": call.name, "useId": call.useId, "item": item])
            }
        }

        if let served = (event["response"] as? [String: Any])?["service_tier"] as? String { tier = served }
        switch event["type"] as? String {
        case "response.output_text.delta":
            guard let words = event["delta"] as? String, !words.isEmpty else { break }
            thinking = false
            text += words
            out.append(["type": "text", "delta": words])
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            think(event["delta"] as? String ?? "", into: &out)
        case "response.output_item.added":
            if item["type"] as? String == "function_call" {
                byIndex[index] = call(for: item, at: index, into: &out)
            } else if item["type"] as? String == "reasoning", !thinking {
                thinking = true
                out.append(["type": "thinking"])
            }
        case "response.function_call_arguments.delta":
            guard var known = byIndex[index], let more = event["delta"] as? String, !more.isEmpty else { break }
            known.arguments += more
            for item in known.scanner.read(more) {
                out.append(["type": "tool_item", "name": known.name, "useId": known.useId, "item": item])
            }
            byIndex[index] = known
        case "response.output_item.done":
            outputs.append(item)
            guard item["type"] as? String == "function_call" else { break }
            var known = call(for: item, at: index, into: &out)
            fill(&known, with: item["arguments"] as? String, into: &out)
            byIndex[index] = known
        case "response.completed":
            if let usage = (event["response"] as? [String: Any])?["usage"] as? [String: Any],
               let message = Self.responsesUsageMessage(usage) {
                out.append(message)
            }
        case "response.failed":
            let response = event["response"] as? [String: Any]
            failure = (response?["error"] as? [String: Any])?["message"] as? String ?? "The model could not answer."
        case "error":
            failure = event["message"] as? String ?? "The model reported an error."
        default:
            break
        }
        return out
    }

    /// One event of an Anthropic Messages API SSE stream.
    private mutating func readAnthropic(_ event: [String: Any]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let index = event["index"] as? Int ?? 0
        switch event["type"] as? String {
        case "message_start":
            let message = event["message"] as? [String: Any]
            if let model = message?["model"] as? String, !model.isEmpty {
                out.append(["type": "model", "model": model])
            }
            if let usage = message?["usage"] as? [String: Any] {
                let baseInput = AssistantContextWindow.nonNegativeInt(usage["input_tokens"]) ?? 0
                let cacheWrite = AssistantContextWindow.nonNegativeInt(usage["cache_creation_input_tokens"]) ?? 0
                let cacheRead = AssistantContextWindow.nonNegativeInt(usage["cache_read_input_tokens"]) ?? 0
                let output = AssistantContextWindow.nonNegativeInt(usage["output_tokens"]) ?? 0
                anthropicInputTokens = baseInput + cacheWrite + cacheRead
                anthropicCachedTokens = cacheRead
                let used = anthropicInputTokens + output
                if used > 0 {
                    var payload: [String: Any] = ["type": "usage", "used": used, "input": anthropicInputTokens, "output": output]
                    if cacheRead > 0 { payload["cached"] = cacheRead }
                    out.append(payload)
                }
            }
        case "content_block_start":
            guard let block = event["content_block"] as? [String: Any], let kind = block["type"] as? String else { break }
            switch kind {
            case "thinking":
                anthropicBlocks[index] = ["type": "thinking", "thinking": block["thinking"] as? String ?? "", "signature": block["signature"] as? String ?? ""]
                if !thinking {
                    thinking = true
                    out.append(["type": "thinking"])
                }
            case "redacted_thinking":
                anthropicBlocks[index] = block
                if !thinking {
                    thinking = true
                    out.append(["type": "thinking"])
                }
            case "text":
                let initial = block["text"] as? String ?? ""
                anthropicBlocks[index] = ["type": "text", "text": initial]
                if !initial.isEmpty {
                    thinking = false
                    text += initial
                    out.append(["type": "text", "delta": initial])
                }
            case "tool_use":
                let id = block["id"] as? String ?? "toolu_\(request)_\(index)"
                let name = block["name"] as? String ?? ""
                var call = Call(id: id, useId: "use-\(request)-\(index)", name: name, announced: true)
                if let initialInput = block["input"] as? [String: Any], !initialInput.isEmpty,
                   let data = try? JSONSerialization.data(withJSONObject: initialInput),
                   let json = String(data: data, encoding: .utf8) {
                    call.arguments = json
                }
                order.append(index)
                byIndex[index] = call
                anthropicBlocks[index] = ["type": "tool_use", "id": id, "name": name]
                thinking = false
                out.append(["type": "tool_start", "name": name, "useId": call.useId])
            default:
                anthropicBlocks[index] = block
            }
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any], let kind = delta["type"] as? String else { break }
            switch kind {
            case "text_delta":
                guard let piece = delta["text"] as? String, !piece.isEmpty else { break }
                thinking = false
                text += piece
                if var block = anthropicBlocks[index] {
                    block["text"] = (block["text"] as? String ?? "") + piece
                    anthropicBlocks[index] = block
                }
                out.append(["type": "text", "delta": piece])
            case "thinking_delta":
                guard let piece = delta["thinking"] as? String, !piece.isEmpty else { break }
                if var block = anthropicBlocks[index] {
                    block["thinking"] = (block["thinking"] as? String ?? "") + piece
                    anthropicBlocks[index] = block
                }
                think(piece, into: &out)
            case "signature_delta":
                if let sig = delta["signature"] as? String, var block = anthropicBlocks[index] {
                    block["signature"] = (block["signature"] as? String ?? "") + sig
                    anthropicBlocks[index] = block
                }
            case "input_json_delta":
                guard var call = byIndex[index], let piece = delta["partial_json"] as? String, !piece.isEmpty else { break }
                call.arguments += piece
                for item in call.scanner.read(piece) {
                    out.append(["type": "tool_item", "name": call.name, "useId": call.useId, "item": item])
                }
                byIndex[index] = call
            default:
                break
            }
        case "content_block_stop":
            guard var block = anthropicBlocks.removeValue(forKey: index) else { break }
            if block["type"] as? String == "tool_use", let call = byIndex[index] {
                block["input"] = call.input ?? [:]
            }
            outputs.append(block)
        case "message_delta":
            if (event["delta"] as? [String: Any])?["stop_reason"] as? String == "refusal" {
                failure = "Claude declined to answer that."
            }
            if let usage = event["usage"] as? [String: Any],
               let output = AssistantContextWindow.nonNegativeInt(usage["output_tokens"]) {
                let input = AssistantContextWindow.nonNegativeInt(usage["input_tokens"]).map { base -> Int in
                    let cacheWrite = AssistantContextWindow.nonNegativeInt(usage["cache_creation_input_tokens"]) ?? 0
                    let cacheRead = AssistantContextWindow.nonNegativeInt(usage["cache_read_input_tokens"]) ?? 0
                    return base + cacheWrite + cacheRead
                } ?? anthropicInputTokens
                let used = input + output
                if used > 0 {
                    var payload: [String: Any] = ["type": "usage", "used": used, "input": input, "output": output]
                    if anthropicCachedTokens > 0 { payload["cached"] = anthropicCachedTokens }
                    out.append(payload)
                }
            }
        case "error":
            let inner = event["error"] as? [String: Any]
            failure = inner?["message"] as? String ?? event["message"] as? String ?? "Claude could not answer."
        default:
            break
        }
        return out
    }

    private static func completionsUsageMessage(_ usage: [String: Any]) -> [String: Any]? {
        let prompt = AssistantContextWindow.nonNegativeInt(usage["prompt_tokens"]) ?? AssistantContextWindow.nonNegativeInt(usage["input_tokens"])
        let completion = AssistantContextWindow.nonNegativeInt(usage["completion_tokens"]) ?? AssistantContextWindow.nonNegativeInt(usage["output_tokens"])
        let total = AssistantContextWindow.nonNegativeInt(usage["total_tokens"])
        let used = total ?? ((prompt != nil || completion != nil) ? (prompt ?? 0) + (completion ?? 0) : nil)
        guard let used, used > 0 else { return nil }
        var payload: [String: Any] = ["type": "usage", "used": used]
        if let prompt { payload["input"] = prompt }
        if let completion { payload["output"] = completion }
        if let details = usage["prompt_tokens_details"] as? [String: Any],
           let cached = AssistantContextWindow.nonNegativeInt(details["cached_tokens"]), cached > 0 {
            payload["cached"] = cached
        }
        return payload
    }

    private static func responsesUsageMessage(_ usage: [String: Any]) -> [String: Any]? {
        let input = AssistantContextWindow.nonNegativeInt(usage["input_tokens"])
        let output = AssistantContextWindow.nonNegativeInt(usage["output_tokens"])
        let total = AssistantContextWindow.nonNegativeInt(usage["total_tokens"])
        let used = total ?? ((input != nil || output != nil) ? (input ?? 0) + (output ?? 0) : nil)
        guard let used, used > 0 else { return nil }
        var payload: [String: Any] = ["type": "usage", "used": used]
        if let input { payload["input"] = input }
        if let output { payload["output"] = output }
        if let details = usage["input_tokens_details"] as? [String: Any],
           let cached = AssistantContextWindow.nonNegativeInt(details["cached_tokens"]), cached > 0 {
            payload["cached"] = cached
        }
        return payload
    }
}

/// Finds each operation of a batch (or step of a run) in a call's JSON while it is still
/// being written: the objects of the list that is the call's one argument, as in
/// `{"operations":[{…},{…}]}`. The same as the Node program's for Claude.
struct ItemScanner {
    private var bytes: [UInt8] = []
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var start: Int?

    mutating func read(_ piece: String) -> [[String: Any]] {
        var items: [[String: Any]] = []
        for byte in piece.utf8 {
            bytes.append(byte)
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                if depth == 3, byte == UInt8(ascii: "{") { start = bytes.count - 1 }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 3, byte == UInt8(ascii: "}"), let from = start {
                    if let item = (try? JSONSerialization.jsonObject(with: Data(bytes[from...]))) as? [String: Any] { items.append(item) }
                    start = nil
                }
                depth -= 1
            default:
                break
            }
        }
        return items
    }
}
