import AppKit
import Foundation
import Network
import Observation

/// One HTTP request, read from the bytes a connection has delivered so far.
nonisolated struct HTTPRequest: Equatable {
    var method: String
    var path: String
    /// Header names are lowercased.
    var headers: [String: String]
    var body: Data

    enum Parsed: Equatable {
        /// More bytes are needed.
        case incomplete
        case invalid
        /// A whole request, and how many bytes it took.
        case request(HTTPRequest, length: Int)
    }

    static let headerLimit = 64 * 1024
    static let bodyLimit = 32 * 1024 * 1024

    static func parse(_ data: Data) -> Parsed {
        let separator = Data("\r\n\r\n".utf8)
        let searchEnd = min(data.endIndex, data.startIndex + headerLimit + separator.count)
        guard let end = data.range(of: separator, in: data.startIndex..<searchEnd) else {
            if data.count <= headerLimit { return .incomplete }
            if data.count < headerLimit + separator.count {
                let minSuffix = data.count - headerLimit
                for count in minSuffix..<separator.count where data.suffix(count) == separator.prefix(count) {
                    return .incomplete
                }
            }
            return .invalid
        }
        guard end.lowerBound - data.startIndex <= headerLimit else { return .invalid }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst()
        guard !requestLine.contains("\r"), !requestLine.contains("\n") else { return .invalid }
        let start = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard start.count == 3, !start[0].isEmpty, !start[1].isEmpty,
              start[2] == "HTTP/1.1" || start[2] == "HTTP/1.0" else { return .invalid }

        var headers: [String: String] = [:]
        let singleValuedHeaders: Set<String> = ["content-length", "host", "origin"]
        for line in lines {
            guard !line.contains("\r"), !line.contains("\n") else { return .invalid }
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, name.allSatisfy({ let value = $0.asciiValue ?? 0; return value > 0x20 && value < 0x7f }) else {
                return .invalid
            }
            if singleValuedHeaders.contains(name), headers[name] != nil {
                return .invalid
            }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        // HTTP/1.0 closes after its answer unless it asks to be kept open.
        if start[2] == "HTTP/1.0", headers["connection"]?.lowercased() != "keep-alive" { headers["connection"] = "close" }

        let path = String(start[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        if let encoding = headers["transfer-encoding"] {
            // Only chunked, and never with a length too: a request that says both is how one
            // request is smuggled inside another.
            guard encoding.lowercased() == "chunked", headers["content-length"] == nil else { return .invalid }
            switch decodeChunks(data, from: end.upperBound) {
            case .incomplete: return .incomplete
            case .invalid: return .invalid
            case let .body(body, next):
                let request = HTTPRequest(method: String(start[0]), path: path, headers: headers, body: body)
                return .request(request, length: next - data.startIndex)
            }
        }
        var length = 0
        if let stated = headers["content-length"] {
            guard !stated.isEmpty,
                  stated.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let count = Int(stated),
                  count <= bodyLimit else { return .invalid }
            length = count
        }

        let bodyStart = end.upperBound
        guard data.endIndex - bodyStart >= length else { return .incomplete }
        let request = HTTPRequest(
            method: String(start[0]), path: path, headers: headers,
            body: Data(data[bodyStart..<bodyStart + length])
        )
        return .request(request, length: bodyStart + length - data.startIndex)
    }

    enum Chunked: Equatable {
        case incomplete
        case invalid
        /// The body put back together, and the index just past the request.
        case body(Data, next: Int)
    }

    /// The longest chunk-size line (with any extensions) or trailer line read.
    static let chunkLineLimit = 4096

    /// Reads a `Transfer-Encoding: chunked` body that begins at `start`: chunks of a size in
    /// hex, each on its own line, ending with a chunk of size 0 and any trailers (ignored),
    /// then an empty line. The body together is held to `bodyLimit`, as a stated length is.
    static func decodeChunks(_ data: Data, from start: Int) -> Chunked {
        let crlf = Data("\r\n".utf8)
        // Where each chunk's bytes are, and how many there are in all. The body is copied
        // out once, when the last chunk has come: a request still arriving costs a walk over
        // its size lines on each read, never a copy of what came before.
        var pieces: [Range<Int>] = []
        var total = 0
        var position = start
        while true {
            let searchEnd = min(data.endIndex, position + chunkLineLimit + crlf.count)
            guard let lineEnd = data.range(of: crlf, in: position..<searchEnd) else {
                return data.endIndex - position > chunkLineLimit ? .invalid : .incomplete
            }
            guard let line = String(data: data[position..<lineEnd.lowerBound], encoding: .ascii) else { return .invalid }
            let digits = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !digits.isEmpty, digits.count <= 8, digits.allSatisfy(\.isHexDigit),
                  let size = Int(digits, radix: 16), size <= bodyLimit - total else { return .invalid }
            position = lineEnd.upperBound
            if size == 0 {
                // Trailers, one a line, end with an empty line.
                let trailersStart = position
                var line = position
                while true {
                    let searchEnd = min(data.endIndex, line + chunkLineLimit + crlf.count)
                    guard let end = data.range(of: crlf, in: line..<searchEnd) else {
                        return data.endIndex - line > chunkLineLimit ? .invalid : .incomplete
                    }
                    if end.lowerBound == line {
                        var body = Data(capacity: total)
                        for piece in pieces { body.append(data[piece]) }
                        return .body(body, next: end.upperBound)
                    }
                    line = end.upperBound
                    guard line - trailersStart <= headerLimit else { return .invalid }
                }
            }
            guard data.endIndex - position >= size + crlf.count else { return .incomplete }
            guard data[(position + size)..<(position + size + crlf.count)] == crlf else { return .invalid }
            pieces.append(position..<(position + size))
            total += size
            position += size + crlf.count
        }
    }

    /// Whether the headers have arrived, the body has not, and the client is waiting to be
    /// told to send it (`Expect: 100-continue`).
    static func awaitsContinue(_ data: Data) -> Bool {
        let separator = Data("\r\n\r\n".utf8)
        let searchEnd = min(data.endIndex, data.startIndex + headerLimit + separator.count)
        guard let end = data.range(of: separator, in: data.startIndex..<searchEnd),
              end.lowerBound - data.startIndex <= headerLimit,
              let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return false }
        return head.lowercased().components(separatedBy: "\r\n").contains {
            $0.hasPrefix("expect:") && $0.contains("100-continue")
        }
    }

    /// Whether `value` (a Host header, with optional port) names this Mac itself.
    static func isLoopback(_ value: String) -> Bool {
        let lowered = value.lowercased()
        let host: Substring
        let port: Substring?
        if lowered.hasPrefix("[") {
            guard let close = lowered.firstIndex(of: "]") else { return false }
            host = lowered[...close]
            let remainder = lowered[lowered.index(after: close)...]
            if remainder.isEmpty {
                port = nil
            } else if remainder.hasPrefix(":") {
                port = remainder.dropFirst()
            } else {
                return false
            }
        } else if let colon = lowered.firstIndex(of: ":") {
            host = lowered[..<colon]
            port = lowered[lowered.index(after: colon)...]
        } else {
            host = lowered[...]
            port = nil
        }

        if let port {
            guard !port.isEmpty,
                  port.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let number = UInt16(port),
                  number > 0 else { return false }
        }

        return host == "127.0.0.1" || host == "localhost" || host == "[::1]"
    }

    /// A web page in a browser can reach a local port; it cannot fake these two headers.
    /// Refusing anything that did not set out for this Mac by name stops DNS rebinding.
    /// And a browser says where a page came from (`Origin`) on every request a page can
    /// make here, which a coding agent never does: so anything with an Origin is a web
    /// page, including one served by some other program on this Mac, and is refused.
    var comesFromThisMac: Bool {
        guard let host = headers["host"], Self.isLoopback(host) else { return false }
        return headers["origin"] == nil
    }
}

nonisolated struct HTTPResponse: Equatable {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    var encoded: Data {
        let reasons = [
            200: "OK", 202: "Accepted", 204: "No Content", 400: "Bad Request", 401: "Unauthorized",
            403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
        ]
        var text = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\n"
        var all = headers
        all["Content-Length"] = "\(body.count)"
        for (name, value) in all.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
        return Data((text + "\r\n").utf8) + body
    }
}

/// Carries MCP over HTTP on this Mac only: `POST /mcp` with one JSON-RPC message, answered
/// with JSON. There is no stream from the server, so `GET` is refused, as the protocol allows.
///
/// The app's shared server (`AgentService`) answers each request at once. A chat's own tool
/// server (`ChatToolServer`) answers later, when the person's document has run the call:
/// requests on one connection are then answered one at a time, in order, and a connection
/// waiting for its answer is never closed for being idle. A connection with as many requests
/// waiting as it may (`mostWaiting`, `mostWaitingBytes`) is not read until answers make room.
public final class AgentListener {
    public static let path = "/mcp"
    public static let defaultMaxConnections = 32
    public static let defaultIdleTimeout: TimeInterval = 30

    public enum State: Equatable {
        case starting
        case listening(port: UInt16)
        case failed(String)
    }

    private final class ClientConnection: Hashable {
        let connection: NWConnection
        private let idleTimeout: TimeInterval
        private var onClose: ((ClientConnection) -> Void)?
        var buffer = Data()
        var toldToContinue = false
        /// Requests read and not yet answered, for a listener that answers later.
        var queue: [HTTPRequest] = [] {
            didSet { queuedBytes = queue.reduce(0) { $0 + $1.body.count } }
        }
        /// The bodies `queue` holds, together.
        private(set) var queuedBytes = 0
        /// The body of the request whose answer is being worked out, or 0.
        var answerTask: Task<Void, Never>?
        var answeringBytes = 0
        /// Reading stopped because the connection has as much waiting as it may: what is
        /// unread waits in the socket, and in `buffer`, until answers make room.
        var paused = false
        /// Requests read and not yet answered, the one being worked out among them.
        var waiting: Int { queue.count + (answering ? 1 : 0) }
        /// The bodies of the requests `waiting` counts, together.
        var waitingBytes: Int { queuedBytes + answeringBytes }
        /// The client finished sending while reading was paused.
        var sawEnd = false
        /// Whether an answer is being worked out: the idle timer waits for it.
        var answering = false {
            didSet {
                guard answering else { return }
                idleTimer?.cancel()
                idleTimer = nil
            }
        }
        /// The client said it is done sending: close once everything queued is answered.
        var closeWhenAnswered = false
        private var pendingSends = 0
        private var finishAfterSends = false
        private var closed = false
        private var idleTimer: DispatchSourceTimer?
        private var requestTimer: DispatchSourceTimer?

        init(connection: NWConnection, idleTimeout: TimeInterval, onClose: @escaping (ClientConnection) -> Void) {
            self.connection = connection
            self.idleTimeout = idleTimeout
            self.onClose = onClose
        }

        nonisolated static func == (lhs: ClientConnection, rhs: ClientConnection) -> Bool {
            lhs === rhs
        }

        nonisolated func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(self))
        }

        var isClosed: Bool { closed }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    switch state {
                    case .failed, .cancelled:
                        self?.close()
                    default:
                        break
                    }
                }
            }
            connection.start(queue: .main)
            resetIdleTimer()
        }

        func resetIdleTimer() {
            guard !closed, !answering else { return }
            if let timer = idleTimer {
                timer.schedule(deadline: .now() + idleTimeout)
            } else {
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.schedule(deadline: .now() + idleTimeout)
                timer.setEventHandler { [weak self] in
                    MainActor.assumeIsolated {
                        self?.close()
                    }
                }
                timer.resume()
                idleTimer = timer
            }
        }

        func resetRequestTimer() {
            guard !closed else { return }
            if let timer = requestTimer {
                timer.schedule(deadline: .now() + idleTimeout)
            } else {
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.schedule(deadline: .now() + idleTimeout)
                timer.setEventHandler { [weak self] in
                    MainActor.assumeIsolated {
                        self?.close()
                    }
                }
                timer.resume()
                requestTimer = timer
            }
        }

        func clearRequestTimer() {
            requestTimer?.cancel()
            requestTimer = nil
        }

        func send(_ data: Data) {
            guard !closed else { return }
            pendingSends += 1
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingSends -= 1
                    if error != nil || (self.finishAfterSends && self.pendingSends == 0) {
                        self.close()
                    }
                }
            })
        }

        func sendAndClose(_ data: Data) {
            guard !closed else { return }
            finishAfterSends = true
            clearRequestTimer()
            resetIdleTimer()
            pendingSends += 1
            connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingSends -= 1
                    if error != nil || self.pendingSends == 0 {
                        self.close()
                    }
                }
            })
        }

        func finishWhenDrained() {
            guard !closed else { return }
            finishAfterSends = true
            clearRequestTimer()
            if pendingSends == 0 {
                close()
                return
            }
            resetIdleTimer()
            pendingSends += 1
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingSends -= 1
                    if error != nil || self.pendingSends == 0 {
                        self.close()
                    }
                }
            })
        }

        func close() {
            guard !closed else { return }
            closed = true
            answerTask?.cancel()
            answerTask = nil
            queue.removeAll()
            idleTimer?.cancel()
            idleTimer = nil
            requestTimer?.cancel()
            requestTimer = nil
            buffer.removeAll(keepingCapacity: false)
            connection.stateUpdateHandler = nil
            connection.cancel()
            let callback = onClose
            onClose = nil
            callback?(self)
        }
    }

    /// How requests that passed the listener's own checks are answered.
    private enum Answering {
        /// At once, in the order they came: the app's shared server.
        case now((HTTPRequest) -> HTTPResponse)
        /// When the answer is ready.
        case later(@MainActor (HTTPRequest) async -> HTTPResponse)
    }

    private let answering: Answering
    private let maxConnections: Int
    /// What one connection may have waiting for answers, for a listener that answers later:
    /// past either, it is not read until answers make room. A request's own size limit
    /// (`HTTPRequest.bodyLimit`) bounds one request, not how many are sent before answers.
    private let mostWaiting: Int
    private let mostWaitingBytes: Int
    public static let defaultMostWaiting = 8
    public static let defaultMostWaitingBytes = 8 * 1024 * 1024
    private let idleTimeout: TimeInterval
    private var listener: NWListener?
    private var connections: Set<ClientConnection> = []
    public private(set) var state = State.starting
    public var onState: ((State) -> Void)?

    var activeConnectionCount: Int { connections.count }
    /// Requests read and not yet answered, on every connection.
    var waitingRequestCount: Int { connections.reduce(0) { $0 + $1.waiting } }
    /// The bodies of those requests, together.
    var waitingByteCount: Int { connections.reduce(0) { $0 + $1.waitingBytes } }

    public init(
        server: AgentServer,
        maxConnections: Int = AgentListener.defaultMaxConnections,
        idleTimeout: TimeInterval = AgentListener.defaultIdleTimeout
    ) {
        answering = .now { request in
            guard let answer = server.handle(request.body) else { return HTTPResponse(status: 202) }
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: answer)
        }
        self.maxConnections = max(1, maxConnections)
        self.idleTimeout = max(0.01, idleTimeout)
        mostWaiting = .max
        mostWaitingBytes = .max
    }

    /// A listener whose `POST /mcp` requests (from this Mac, by name, with no `Origin`) are
    /// answered by `handler`, which may take as long as it needs.
    init(
        maxConnections: Int = AgentListener.defaultMaxConnections,
        idleTimeout: TimeInterval = AgentListener.defaultIdleTimeout,
        mostWaiting: Int = AgentListener.defaultMostWaiting,
        mostWaitingBytes: Int = AgentListener.defaultMostWaitingBytes,
        handler: @escaping @MainActor (HTTPRequest) async -> HTTPResponse
    ) {
        answering = .later(handler)
        self.maxConnections = max(1, maxConnections)
        self.idleTimeout = max(0.01, idleTimeout)
        self.mostWaiting = max(1, mostWaiting)
        self.mostWaitingBytes = max(1, mostWaitingBytes)
    }

    /// The port listened on, once listening: the one the system chose for port 0.
    public var port: UInt16? {
        if case let .listening(port) = state { return port }
        return nil
    }

    /// Starts listening on 127.0.0.1 and waits until it is, returning the port (the one the
    /// system chose, for port 0).
    /// Gives up, stopping the listener, when it is not listening within `seconds`.
    func listen(port: UInt16 = 0, within seconds: TimeInterval = 10) async throws -> UInt16 {
        let previous = onState
        defer { onState = previous }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            var finished = false
            func finish(_ result: Result<UInt16, Error>) {
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }
            // Told by the listener's own callback, never by polling: one missed is never waited on.
            onState = { state in
                previous?(state)
                switch state {
                case let .listening(port): finish(.success(port))
                case let .failed(problem): finish(.failure(AssistantSetupError(message: problem)))
                case .starting: break
                }
            }
            start(port: port)
            switch state {
            case let .listening(port): finish(.success(port))
            case let .failed(problem): finish(.failure(AssistantSetupError(message: problem)))
            case .starting: break
            }
            guard !finished else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !finished else { return }
                self?.stop()
                finish(.failure(AssistantSetupError(message: "Could not listen on this Mac within \(String(format: "%.0f", seconds)) seconds.")))
            }
        }
    }

    isolated deinit {
        stop()
    }

    /// Starts listening on 127.0.0.1. Port 0 lets the system pick one.
    public func start(port: UInt16) {
        stop()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready: self.set(.listening(port: listener.port?.rawValue ?? port))
                    case let .failed(error): self.set(.failed(error.localizedDescription))
                    case let .waiting(error): self.set(.failed(error.localizedDescription))
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated {
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    self.accept(connection)
                }
            }
            self.listener = listener
            set(.starting)
            listener.start(queue: .main)
        } catch {
            set(.failed(error.localizedDescription))
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        let active = connections
        connections.removeAll()
        for client in active {
            client.close()
        }
    }

    private func set(_ new: State) {
        state = new
        onState?(new)
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < maxConnections else {
            connection.cancel()
            return
        }
        let client = ClientConnection(connection: connection, idleTimeout: idleTimeout) { [weak self] client in
            self?.connections.remove(client)
        }
        connections.insert(client)
        client.start()
        read(client)
    }

    private func read(_ client: ClientConnection) {
        guard !client.isClosed else { return }
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self, weak client] data, _, finished, error in
            MainActor.assumeIsolated {
                guard let client, !client.isClosed else { return }
                guard let self, error == nil else {
                    client.close()
                    return
                }
                self.process(client, data: data, finished: finished)
            }
        }
    }

    /// Reads what has arrived on a connection: answers its whole requests, or queues them for
    /// a listener that answers later, then reads on (or stops reading while that queue is full).
    /// `resumed` is reading starting again after a pause, which stopped the request timer.
    private func process(_ client: ClientConnection, data: Data?, finished: Bool, resumed: Bool = false) {
        let hadIncompleteRequest = !client.buffer.isEmpty
        if let data { client.buffer.append(data) }
        var outgoing = Data()
        var parsedAnyRequest = false
        while true {
            switch HTTPRequest.parse(client.buffer) {
            case .incomplete:
                if case .later = self.answering, finished {
                    // Answers still owed go out before the end.
                    client.buffer = Data()
                    client.closeWhenAnswered = true
                    // Nothing more is read, so no request is half read: only the answers are waited for.
                    client.clearRequestTimer()
                    self.answerNext(client)
                    return
                }
                if case .later = self.answering { self.answerNext(client) }
                if finished {
                    if outgoing.isEmpty {
                        client.finishWhenDrained()
                    } else {
                        client.sendAndClose(outgoing)
                    }
                    return
                }
                if !outgoing.isEmpty {
                    client.send(outgoing)
                }
                // curl asks before sending a large body, and waits a second for the answer.
                if !client.toldToContinue, HTTPRequest.awaitsContinue(client.buffer) {
                    client.toldToContinue = true
                    client.send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
                }
                // A request half read that would take the connection past what it may have
                // waiting is read no further until answers make room; with nothing else
                // waiting it is always read, however large.
                if case .later = self.answering, self.cannotTake(client.buffer.count, on: client) {
                    pause(client, finished: false)
                    return
                }
                client.resetIdleTimer()
                if client.buffer.isEmpty {
                    client.clearRequestTimer()
                } else if parsedAnyRequest || !hadIncompleteRequest || resumed {
                    // A request begun gets its deadline; one that waited out a pause gets it again.
                    client.resetRequestTimer()
                }
                self.read(client)
                return
            case .invalid:
                if case .later = self.answering, client.answering || !client.queue.isEmpty {
                    // Answers to the requests before it go first; this one gets none.
                    client.buffer = Data()
                    client.closeWhenAnswered = true
                    // Nothing more is read, so no request is half read: only the answers are waited for.
                    client.clearRequestTimer()
                    self.answerNext(client)
                    return
                }
                outgoing.append(HTTPResponse(status: 400).encoded)
                client.sendAndClose(outgoing)
                return
            case let .request(request, length):
                // A request that would take the connection past the bytes it may have waiting
                // stays in the buffer, unread, until answers make room (alone it always fits).
                if case .later = self.answering, self.cannotTake(request.body.count, on: client) {
                    pause(client, finished: finished)
                    return
                }
                parsedAnyRequest = true
                client.toldToContinue = false
                client.buffer = length == client.buffer.count ? Data() : Data(client.buffer.dropFirst(length))
                if case .later = self.answering {
                    client.queue.append(request)
                    // Nothing after a request that closes is read.
                    if request.headers["connection"]?.lowercased().contains("close") == true {
                        client.buffer = Data()
                        client.closeWhenAnswered = true
                        // Nothing more is read, so no request is half read: only the answers are waited for.
                        client.clearRequestTimer()
                        self.answerNext(client)
                        return
                    }
                    // As much is waiting as one connection may have: nothing more is
                    // read until answers make room.
                    if self.isFull(client) {
                        pause(client, finished: finished)
                        return
                    }
                    continue
                }
                outgoing.append(self.respond(to: request).encoded)
                // A client that said it closes after this answer gets it, then the end.
                if request.headers["connection"]?.lowercased().contains("close") == true {
                    client.buffer = Data()
                    client.sendAndClose(outgoing)
                    return
                }
            }
        }
    }

    /// Whether a connection has as much waiting for answers as it may, counting the one
    /// being worked out.
    private func isFull(_ client: ClientConnection) -> Bool {
        client.waiting >= mostWaiting || client.waitingBytes >= mostWaitingBytes
    }

    /// Whether `bytes` more would take a connection past the bytes it may have waiting. One
    /// with nothing waiting takes anything, so a request larger than the budget runs alone.
    private func cannotTake(_ bytes: Int, on client: ClientConnection) -> Bool {
        client.waiting > 0 && bytes > mostWaitingBytes - client.waitingBytes
    }

    /// Stops reading a connection until answers make room (`answerNext` reads on). What is in
    /// the buffer stays there; the end of the stream, if it came, is seen again when reading
    /// resumes. The answer being worked out holds the idle timer, and a request half read
    /// waits unread, so its deadline stops until reading resumes.
    private func pause(_ client: ClientConnection, finished: Bool) {
        client.paused = true
        client.clearRequestTimer()
        if finished { client.sawEnd = true }
        answerNext(client)
    }

    /// The answer the listener gives itself, before any server sees the request: refused
    /// when it is not from this Mac, not for `/mcp`, or not a `POST`. Nil when it may go on.
    static func screen(_ request: HTTPRequest) -> HTTPResponse? {
        guard request.comesFromThisMac else { return HTTPResponse(status: 403) }
        guard request.path == path else { return HTTPResponse(status: 404) }
        if request.method == "DELETE" { return HTTPResponse(status: 204) }
        guard request.method == "POST" else { return HTTPResponse(status: 405, headers: ["Allow": "POST, DELETE"]) }
        return nil
    }

    /// The answer to a request, at once: for a listener that answers later, only its refusals.
    func respond(to request: HTTPRequest) -> HTTPResponse {
        if let refused = Self.screen(request) { return refused }
        guard case let .now(answer) = answering else { return HTTPResponse(status: 503) }
        return answer(request)
    }

    /// The answer to a request, however long it takes.
    func answer(_ request: HTTPRequest) async -> HTTPResponse {
        if let refused = Self.screen(request) { return refused }
        switch answering {
        case let .now(answer): return answer(request)
        case let .later(answer): return await answer(request)
        }
    }

    /// Answers the oldest request a connection is waiting on, then the next, one at a time so
    /// the answers go back in the order the requests came. While one is worked out the idle
    /// timer waits: a tool call may wait many minutes for the person.
    private func answerNext(_ client: ClientConnection) {
        guard !client.isClosed, !client.answering else { return }
        guard !client.queue.isEmpty else {
            if client.closeWhenAnswered { client.finishWhenDrained() }
            return
        }
        let request = client.queue.removeFirst()
        client.answeringBytes = request.body.count
        client.answering = true
        client.answerTask = Task { [weak self, weak client] in
            guard let self else { return }
            let response = await self.answer(request)
            guard let client, !client.isClosed else { return }
            client.answerTask = nil
            client.answering = false
            client.answeringBytes = 0
            if request.headers["connection"]?.lowercased().contains("close") == true
                || (client.closeWhenAnswered && client.queue.isEmpty) {
                client.queue.removeAll()
                client.sendAndClose(response.encoded)
                return
            }
            client.send(response.encoded)
            client.resetIdleTimer()
            self.answerNext(client)
            // Room again: what was left unread is read now, then the socket.
            if client.paused, !client.isClosed, !self.isFull(client) {
                client.paused = false
                self.process(client, data: nil, finished: client.sawEnd, resumed: true)
            }
        }
    }
}

/// The app's one agent server: on unless switched off in Settings.
@Observable
public final class AgentService {
    public static let shared = AgentService()
    public static let firstPort: UInt16 = 47821
    private static let enabledKey = "agentServerEnabled"

    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? start() : stop()
        }
    }
    public private(set) var state: AgentListener.State?
    /// Live MCP activity for non-intrusive status pills in the editor and Settings.
    public private(set) var activeTool: String?
    public private(set) var lastToolName: String?
    public private(set) var lastToolAt: Date?
    public private(set) var totalCalls = 0
    @ObservationIgnored private var clearActivityTask: Task<Void, Never>?
    @ObservationIgnored private var listener: AgentListener?
    @ObservationIgnored private var attempt: UInt16 = 0
    @ObservationIgnored private var quitObserver: NSObjectProtocol?
    /// Where the active port/URL is written so local tools can discover fallback ports (47822..47830).
    @ObservationIgnored var discoveryFile: URL?
    /// The port tried first, and how many after it are tried when it is taken.
    private let basePort: UInt16
    private let retries: UInt16

    public static var defaultDiscoveryFile: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Tango/mcp.json")
    }

    private init() {
        basePort = Self.firstPort
        retries = 9
        discoveryFile = Self.defaultDiscoveryFile
        isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.removeDiscoveryFile() }
        }
    }

    /// A service of its own, for tests: on, and never written to the defaults.
    init(firstPort: UInt16, retries: UInt16, discoveryFile: URL? = nil) {
        basePort = firstPort
        self.retries = retries
        self.discoveryFile = discoveryFile
        isEnabled = true
    }

    /// Notes an MCP tool invocation so the UI can show brief live presence.
    public func noteActivity(_ tool: String?) {
        clearActivityTask?.cancel()
        if let tool {
            activeTool = tool
            lastToolName = tool
            lastToolAt = Date()
            totalCalls += 1
        } else {
            // Keep the pill visible briefly so fast tool calls remain legible to the designer.
            clearActivityTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                self?.activeTool = nil
            }
        }
    }

    private func writeDiscoveryFile(port: UInt16) {
        guard let file = discoveryFile else { return }
        let payload: [String: Any] = [
            "url": "http://127.0.0.1:\(port)\(AgentListener.path)",
            "port": Int(port),
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private func removeDiscoveryFile() {
        guard let file = discoveryFile else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// Whether a listener is held: none once every port was tried and failed.
    var hasListener: Bool { listener != nil }

    public var port: UInt16? {
        if case let .listening(port) = state { return port }
        return nil
    }

    public var address: String? {
        port.map { "http://127.0.0.1:\($0)\(AgentListener.path)" }
    }

    /// Call once when the app launches.
    public func startIfEnabled() {
        if isEnabled, listener == nil { start() }
    }

    private func start() {
        attempt = 0
        listen()
    }

    private func listen() {
        let server = AgentServer()
        server.onActivity = { [weak self] tool in self?.noteActivity(tool) }
        let listener = AgentListener { request in
            guard let answer = await server.handleLive(request.body) else { return HTTPResponse(status: 202) }
            return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: answer)
        }
        listener.onState = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener else { return }
            guard case .failed = state else {
                self.state = state
                if case let .listening(port) = state { self.writeDiscoveryFile(port: port) }
                return
            }
            // A listener that could not take its port may wait for it for ever: let it go.
            listener.onState = nil
            listener.stop()
            // Another copy of the app, or anything else, may hold the port: try the next few.
            if self.attempt < self.retries {
                self.attempt += 1
                self.listen()
            } else {
                self.listener = nil
                self.state = state
                self.removeDiscoveryFile()
            }
        }
        self.listener = listener
        listener.start(port: basePort &+ attempt)
    }

    private func stop() {
        listener?.onState = nil
        listener?.stop()
        listener = nil
        state = nil
        removeDiscoveryFile()
    }
}
