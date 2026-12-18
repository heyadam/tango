import Foundation
import PaperEngine
import PaperModel

/// Opens the sockets a prototype's WebSocket patches ask for. The runtime does no I/O:
/// whatever hosts it (the Mac's Viewer, the player on a phone) hands their connect, send and
/// close here through `PrototypeHost`, and what happens is reported on the main actor for
/// `Runtime.update(webSocket:_:)`.
public final class PrototypeSockets {
    /// Where what happened to a socket goes.
    var report: ((UUID, WebSocketEvent) -> Void)?
    /// Sockets open or opening, by the id the patch gave.
    private var open: [UUID: URLSessionWebSocketTask] = [:]
    private let session: URLSession

    /// The largest message a socket takes (1 MB): a larger one fails it.
    static let largestMessage = 1_000_000

    /// Sockets whose name is being looked up before they are opened (`refusesLocal`), by the
    /// attempt's token, and what was sent on each meanwhile.
    private var resolving: [UUID: UUID] = [:]
    private var waiting: [UUID: [String]] = [:]
    /// The most that may wait on one socket while its name is looked up, which can take the
    /// resolver many seconds: a prototype that sends every frame would otherwise queue
    /// without end. Past either, the socket fails.
    static let mostWaiting = 64
    static let mostWaitingBytes = largestMessage
    /// The addresses a name leads to. Replaced in tests.
    var resolver: @Sendable (String) async -> [String] = PrototypeSockets.addresses(of:)

    init(session: URLSession = PrototypeNetwork.session) {
        self.session = session
    }

    /// How many sockets are open or opening.
    public var count: Int { open.count + resolving.count }

    /// The handshake for a WebSocket patch's address: a ws or wss address with a host, else
    /// nil. It is checked and built as the http or https address it stands for, so it goes
    /// by a Network Request's rules (`PrototypeNetwork.urlRequest`): headers that belong to
    /// the connection dropped, no cookies, and `Origin: null` to this device, which the
    /// app's agent port refuses.
    nonisolated static func handshake(for address: String, headers: [String: String]) -> URLRequest? {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), scheme == "ws" || scheme == "wss"
        else { return nil }
        guard let socket = parts.url else { return nil }
        parts.scheme = scheme == "ws" ? "http" : "https"
        guard let web = parts.url, PrototypeNetwork.isAllowedURL(web) else { return nil }
        var request = PrototypeNetwork.urlRequest(for: NetworkRequest(url: web.absoluteString, headers: headers), url: web)
        request.url = socket
        return request
    }

    /// `refusesLocal` is for a shared prototype, which may not reach this device's network:
    /// the name is looked up first, and a socket to one that leads to a local address, or
    /// to none that could be found, is refused (`PrototypeNetwork.lookupRefusal`). A socket streams, and the address its connection reached is known only once
    /// it has ended, so unlike a request's answer nothing could be withheld afterwards. This
    /// is what stops a public name that points at a local device holding a certificate for
    /// it; a name that changes its answer after the lookup is stopped by TLS, as a request is.
    func handle(_ request: WebSocketRequest, refusesLocal: Bool = false) {
        switch request.action {
        case let .connect(url, headers):
            if refusesLocal, let host = Self.handshake(for: url, headers: headers)?.url?.host(percentEncoded: false) {
                resolve(host, thenConnect: request.id, to: url, headers: headers)
            } else {
                connect(request.id, to: url, headers: headers)
            }
        case let .send(text):
            if resolving[request.id] != nil {
                let id = request.id
                let held = waiting[id] ?? []
                if held.count >= Self.mostWaiting || held.reduce(text.utf8.count, { $0 + $1.utf8.count }) > Self.mostWaitingBytes {
                    resolving[id] = nil
                    waiting[id] = nil
                    // Told after the runtime's own call has returned, as every other report is.
                    Task { [weak self] in self?.report?(id, .failed("Too much was sent before the connection opened.")) }
                } else {
                    waiting[id] = held + [text]
                }
            } else {
                send(text, on: request.id)
            }
        case .close:
            resolving[request.id] = nil
            waiting[request.id] = nil
            open.removeValue(forKey: request.id)?.cancel(with: .normalClosure, reason: nil)
        }
    }

    /// Closes every socket: the prototype started over, or its host went away.
    public func closeAll() {
        for task in open.values { task.cancel(with: .normalClosure, reason: nil) }
        open.removeAll()
        resolving.removeAll()
        waiting.removeAll()
    }

    private func resolve(_ host: String, thenConnect id: UUID, to address: String, headers: [String: String]) {
        let attempt = UUID()
        resolving[id] = attempt
        waiting[id] = nil
        Task { [weak self, resolver] in
            let found = await resolver(host)
            // Closed, or connected again, while the name was looked up.
            guard let self, self.resolving[id] == attempt else { return }
            self.resolving[id] = nil
            let sent = self.waiting.removeValue(forKey: id) ?? []
            if let refusal = PrototypeNetwork.lookupRefusal(found) {
                self.report?(id, .failed(refusal))
                return
            }
            self.connect(id, to: address, headers: headers)
            for text in sent { self.send(text, on: id) }
        }
    }

    /// The numeric addresses the system's resolver gives for a name; none when it has none.
    nonisolated static func addresses(of host: String) async -> [String] {
        await Task.detached {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
            defer { freeaddrinfo(list) }
            var found: [String] = []
            var next = list
            while let entry = next {
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                    // A link-local IPv6 address names its interface after a `%`.
                    let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    found.append(String(text.prefix { $0 != "%" }))
                }
                next = entry.pointee.ai_next
            }
            return found
        }.value
    }

    private func connect(_ id: UUID, to address: String, headers: [String: String]) {
        guard let handshake = Self.handshake(for: address, headers: headers) else {
            // Told after the runtime's own call has returned, as every other report is.
            Task { [weak self] in self?.report?(id, .failed("That is not a ws or wss address.")) }
            return
        }
        let task = session.webSocketTask(with: handshake)
        task.maximumMessageSize = Self.largestMessage
        task.delegate = Handshake { [weak self] in
            guard let self, self.open[id] != nil else { return }
            self.report?(id, .connected)
        }
        open[id] = task
        task.resume()
        listen(id, task)
    }

    private func send(_ text: String, on id: UUID) {
        guard let task = open[id] else { return }
        Self.send(text, on: task) { [weak self] problem in self?.end(id, .failed(problem)) }
    }

    /// Takes the next message, and only once it is handed over waits for another, so they
    /// arrive in order.
    private func listen(_ id: UUID, _ task: URLSessionWebSocketTask) {
        Self.receive(on: task) { [weak self] event in
            guard let self, let task = self.open[id] else { return }
            guard let event else {
                self.listen(id, task)
                return
            }
            if case .message = event {
                self.listen(id, task)
                self.report?(id, event)
            } else {
                self.end(id, event)
            }
        }
    }

    private func end(_ id: UUID, _ event: WebSocketEvent) {
        guard let task = open.removeValue(forKey: id) else { return }
        task.cancel()
        report?(id, event)
    }

    private nonisolated static func receive(on task: URLSessionWebSocketTask, then deliver: @escaping @MainActor @Sendable (WebSocketEvent?) -> Void) {
        task.receive { result in
            let event: WebSocketEvent?
            switch result {
            case let .success(.string(text)): event = .message(text)
            case let .success(.data(data)): event = .message(String(decoding: data, as: UTF8.self))
            case .success: event = nil
            case let .failure(error):
                event = ending(code: task.closeCode, reason: task.closeReason, status: (task.response as? HTTPURLResponse)?.statusCode, error: error)
            }
            Task { @MainActor in deliver(event) }
        }
    }

    /// How a socket that stopped receiving ended. Only a normal close is no error: a server
    /// refusing with a code says why in its reason, or gives the code. A handshake answered
    /// with anything but 101 (a redirect, which is never followed, or a refusal) says so.
    nonisolated static func ending(code: URLSessionWebSocketTask.CloseCode, reason: Data?, status: Int?, error: any Error) -> WebSocketEvent {
        switch code {
        case .normalClosure, .goingAway, .noStatusReceived: return .closed
        case .invalid: break
        default:
            let words = reason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            return .failed(words.isEmpty ? "The server closed the connection (\(code.rawValue))." : words)
        }
        if let status, (300..<400).contains(status) { return .failed("The server redirected the connection, and redirects are not followed.") }
        if let status, status != 101 { return .failed("The server answered \(status) instead of opening a WebSocket.") }
        let problem = error as NSError
        if problem.domain == NSPOSIXErrorDomain, problem.code == Int(EMSGSIZE) { return .failed("A message came that is larger than 1 MB.") }
        return .failed(error.localizedDescription)
    }

    private nonisolated static func send(_ text: String, on task: URLSessionWebSocketTask, failed: @escaping @MainActor @Sendable (String) -> Void) {
        task.send(.string(text)) { error in
            guard let error else { return }
            let problem = error.localizedDescription
            Task { @MainActor in failed(problem) }
        }
    }

    /// Says when the handshake is done, and follows no redirect: an answer from anywhere
    /// could send the handshake on to this device.
    private nonisolated final class Handshake: NSObject, URLSessionWebSocketDelegate, Sendable {
        private let opened: @MainActor @Sendable () -> Void

        init(opened: @escaping @MainActor @Sendable () -> Void) {
            self.opened = opened
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol chosen: String?) {
            let opened = opened
            Task { @MainActor in opened() }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
