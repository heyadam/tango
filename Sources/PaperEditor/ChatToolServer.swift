import Foundation

/// An MCP server of one chat's own, for an agent program that takes its tools from MCP
/// (Antigravity's `agy`): the chat's tools and nothing else, on 127.0.0.1 at a port the
/// system chooses, answered only to whoever shows the chat's random token. Each call is
/// handed to `onCall` and answered when that returns, however long the person takes.
///
/// It speaks what the app's shared server (`AgentServer`) speaks: streamable HTTP, one
/// JSON-RPC message per `POST /mcp`, answered with JSON, carried by an `AgentListener`.
final class ChatToolServer {
    /// What a tool call came to: its text, its pictures (base64), and whether it failed.
    struct Result {
        var text: String
        var images: [(data: String, mediaType: String)] = []
        var isError = false
    }

    /// The name the server gives itself, and the one the chat's agent program is told.
    static let name = "tango"

    /// The secret a request must carry as `Authorization: Bearer <token>`.
    let token: String
    /// The chat's tools, as `ChatRequest.sidecarTools` gives them: `{name, description, inputSchema}`.
    var tools: [[String: Any]]
    /// Runs one call and says what it came to.
    var onCall: (@MainActor (_ name: String, _ arguments: [String: Any]) async -> Result)?

    private var listener: AgentListener?
    private let idleTimeout: TimeInterval
    /// How long listening may take to begin before starting fails.
    private let startTimeout: TimeInterval
    /// For tests of what uses the server without its sockets: never listens, and says it
    /// is at this port. Calls are made with `handle`.
    private let pretendPort: UInt16?
    private var pretending = false

    init(
        tools: [[String: Any]] = [], token: String = ChatToolServer.newToken(),
        idleTimeout: TimeInterval = AgentListener.defaultIdleTimeout, startTimeout: TimeInterval = 10,
        pretendPort: UInt16? = nil
    ) {
        self.tools = tools
        self.token = token
        self.idleTimeout = idleTimeout
        self.startTimeout = startTimeout
        self.pretendPort = pretendPort
    }

    isolated deinit {
        listener?.stop()
    }

    /// 32 random bytes, as hex.
    static func newToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    /// Starts listening and returns the port.
    @discardableResult
    func start() async throws -> UInt16 {
        if let pretendPort {
            pretending = true
            return pretendPort
        }
        if let port = listener?.port { return port }
        let listener = AgentListener(maxConnections: 8, idleTimeout: idleTimeout) { [weak self] request in
            guard let self else { return HTTPResponse(status: 503) }
            return await self.respond(to: request)
        }
        self.listener = listener
        do {
            return try await listener.listen(port: 0, within: startTimeout)
        } catch {
            if self.listener === listener { self.listener = nil }
            throw error
        }
    }

    func stop() {
        pretending = false
        listener?.stop()
        listener = nil
    }

    var port: UInt16? { pretending ? pretendPort : listener?.port }

    /// Where the server is, once it listens.
    var url: URL? { port.map { URL(string: "http://127.0.0.1:\($0)\(AgentListener.path)")! } }

    /// The header that opens the door, as a client sends it.
    var authorization: String { "Bearer \(token)" }

    // MARK: Requests

    /// Answers one HTTP request that the listener let through (from this Mac, `POST /mcp`).
    func respond(to request: HTTPRequest) async -> HTTPResponse {
        if let refused = AgentListener.screen(request) { return refused }
        guard let given = request.headers["authorization"] else {
            return HTTPResponse(status: 401, headers: ["WWW-Authenticate": "Bearer"])
        }
        guard Self.same(given, authorization) else { return HTTPResponse(status: 403) }
        guard let answer = await handle(request.body) else { return HTTPResponse(status: 202) }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: answer)
    }

    /// Compares in time that does not depend on where the two differ.
    static func same(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Answers one JSON-RPC message, or a batch. Nil when nothing is owed (notifications).
    func handle(_ body: Data) async -> Data? {
        guard let parsed = try? JSONSerialization.jsonObject(with: body) else {
            return AgentServer.encode(AgentServer.failure(id: NSNull(), code: -32700, message: "Parse error"))
        }
        if let batch = parsed as? [Any] {
            var answers: [[String: Any]] = []
            for item in batch {
                if let answer = await answer(item) { answers.append(answer) }
            }
            return answers.isEmpty ? nil : AgentServer.encode(answers)
        }
        return await answer(parsed).map(AgentServer.encode)
    }

    private func answer(_ any: Any) async -> [String: Any]? {
        guard let message = any as? [String: Any], let method = message["method"] as? String else {
            if let message = any as? [String: Any], message["result"] != nil || message["error"] != nil { return nil }
            return AgentServer.failure(id: NSNull(), code: -32600, message: "Invalid request")
        }
        // Notifications (`notifications/initialized`, `notifications/cancelled`) are owed nothing.
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return AgentServer.success(id: id, [
                "protocolVersion": AgentServer.protocolVersions.contains(asked) ? asked : AgentServer.protocolVersions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": Self.name, "version": "1"],
            ])
        case "ping":
            return AgentServer.success(id: id, [:])
        case "tools/list":
            // Ask agy 1.5.26+ not to defer Tango MCP tools behind lazy `call_mcp_tool` search.
            let advertised = tools.map { tool -> [String: Any] in
                var copy = tool
                var meta = copy["_meta"] as? [String: Any] ?? [:]
                var antigravity = meta["antigravity"] as? [String: Any] ?? [:]
                antigravity["alwaysLoad"] = true
                meta["antigravity"] = antigravity
                copy["_meta"] = meta
                return copy
            }
            return AgentServer.success(id: id, ["tools": advertised])
        case "tools/call":
            guard let name = params["name"] as? String, tools.contains(where: { $0["name"] as? String == name }) else {
                return AgentServer.failure(id: id, code: -32602, message: "Unknown tool \(params["name"] ?? "")")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let result = await onCall?(name, arguments) ?? Result(text: "This chat has ended.", isError: true)
            return AgentServer.success(id: id, AgentServer.toolResult(result.text, images: result.images, isError: result.isError))
        default:
            return AgentServer.failure(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }
}
