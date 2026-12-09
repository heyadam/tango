import Foundation

/// What the other side of a JSON-RPC line said went wrong.
struct JSONRPCError: Error, LocalizedError, Equatable {
    var code: Int
    var message: String
    /// The text and number fields of the error's `data`, when it is an object (numbers as
    /// text): what a program adds to say which failure it is.
    var data: [String: String]? = nil
    var errorDescription: String? { message }
}

/// One side of a JSON-RPC conversation, as the Codex app server and the Agent Client
/// Protocol (Antigravity) speak it over a program's pipes: requests that wait for their
/// answer, notifications, and the requests the other side makes of us. It does no reading
/// or writing itself: `receive` takes each message that arrived, and `write` sends one.
final class JSONRPCPeer {
    /// Whether messages carry `"jsonrpc": "2.0"`. Codex leaves it out; ACP requires it.
    let includesVersion: Bool
    var write: (([String: Any]) -> Void)?
    var onNotification: ((_ method: String, _ params: [String: Any]) -> Void)?
    /// A request from the other side, to be answered with `respond(to:result:)` or
    /// `fail(_:code:message:)` using the same id.
    var onRequest: ((_ id: Any, _ method: String, _ params: [String: Any]) -> Void)?

    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<Answer, Error>] = [:]
    private var closedWith: String?

    /// An answer on its way across a continuation: JSON, only ever touched on the main actor.
    private struct Answer: @unchecked Sendable {
        var result: [String: Any]
    }

    init(includesVersion: Bool) {
        self.includesVersion = includesVersion
    }

    private func envelope(_ message: [String: Any]) -> [String: Any] {
        guard includesVersion else { return message }
        var message = message
        message["jsonrpc"] = "2.0"
        return message
    }

    /// Asks and waits for the answer. Throws what the other side said went wrong, or that
    /// the line closed first.
    func request(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        if let closedWith { throw JSONRPCError(code: 0, message: closedWith) }
        let id = nextID
        nextID += 1
        let answer = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Answer, Error>) in
            waiting[id] = continuation
            write?(envelope(["id": id, "method": method, "params": params]))
        }
        return answer.result
    }

    func notify(_ method: String, _ params: [String: Any]? = nil) {
        var message: [String: Any] = ["method": method]
        if let params { message["params"] = params }
        write?(envelope(message))
    }

    func respond(to id: Any, result: [String: Any]) {
        write?(envelope(["id": id, "result": result]))
    }

    func fail(_ id: Any, code: Int = -32601, message: String) {
        write?(envelope(["id": id, "error": ["code": code, "message": message]]))
    }

    /// Takes one message that arrived: an answer to a request of ours, a request of theirs,
    /// or a notification.
    func receive(_ message: [String: Any]) {
        if let method = message["method"] as? String {
            let params = message["params"] as? [String: Any] ?? [:]
            if let id = message["id"], !(id is NSNull) {
                if let onRequest { onRequest(id, method, params) } else { fail(id, message: "Not supported: \(method)") }
            } else {
                onNotification?(method, params)
            }
            return
        }
        guard let id = (message["id"] as? NSNumber)?.intValue, let continuation = waiting.removeValue(forKey: id) else { return }
        if let error = message["error"] as? [String: Any] {
            continuation.resume(throwing: JSONRPCError(
                code: (error["code"] as? NSNumber)?.intValue ?? 0,
                message: error["message"] as? String ?? "The request failed.",
                data: (error["data"] as? [String: Any])?.compactMapValues { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
            ))
        } else {
            continuation.resume(returning: Answer(result: message["result"] as? [String: Any] ?? [:]))
        }
    }

    /// The line closed: everyone still waiting is told so, and so is whoever asks later.
    func close(_ problem: String) {
        guard closedWith == nil else { return }
        closedWith = problem
        let left = waiting
        waiting = [:]
        for continuation in left.values { continuation.resume(throwing: JSONRPCError(code: 0, message: problem)) }
    }
}
