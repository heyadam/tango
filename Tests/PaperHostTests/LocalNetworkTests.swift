import Foundation
import Network
import PaperEngine
import PaperModel
import Synchronization
import Testing
@testable import PaperHost

/// Answers with a body, or a redirect, by the first part of the path, offline.
private nonisolated final class LocalStub: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable {
        case body(String)
        case redirect(String)
    }

    static let answers = Mutex<[String: Answer]>([:])
    static let reached = Mutex<Set<String>>([])

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LocalStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        _ = Self.reached.withLock { $0.insert(url.absoluteString) }
        let key = url.path.split(separator: "/").first.map(String.init) ?? ""
        switch Self.answers.withLock({ $0[key] }) {
        case let .body(text):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        }
    }

    override func stopLoading() {}
}

/// A plain HTTP server on this Mac's loopback that answers every request with "hello",
/// and keeps the first bytes each connection sent, to tell an HTTP request from a TLS hello.
private final class HelloServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "hello-server")
    private final class Heard: Sendable { let first = Mutex<[Data]>([]) }
    private let heard = Heard()

    /// The first bytes of each connection made to it.
    var connections: [Data] { heard.first.withLock { $0 } }

    /// The connections that began an HTTP request (`GET /x HTTP/1.1`…) rather than a TLS
    /// hello (a handshake record, `0x16`).
    var httpRequests: Int {
        connections.filter { first in
            ["GET ", "POST ", "PUT ", "PATCH ", "DELETE ", "HEAD ", "OPTIONS "].contains { first.starts(with: Data($0.utf8)) }
        }.count
    }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [queue, heard] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                heard.first.withLock { $0.append(data ?? Data()) }
                let reply = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            let resumed = Mutex(false)
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if !resumed.withLock({ let was = $0; $0 = true; return was }) {
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                case let .failed(error):
                    if !resumed.withLock({ let was = $0; $0 = true; return was }) { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}

/// A shared prototype may not reach this device or its network: the classifier, https and
/// wss on port 443 only, the request, its redirects, a real local server that must hear no
/// request, and the host's sockets and videos.
@Suite struct LocalNetworkTests {
    @Test func localDestinationsAreKnownInEveryForm() {
        let local = [
            "localhost", "LOCALHOST.", "api.localhost", "router", "nas", "printer.local", "nas.lan", "box.home", "db.internal",
            "thing.home.arpa", "intranet.corp", "127.0.0.1", "127.1", "0x7f.1", "0x7f000001", "2130706433", "0177.0.0.1",
            "0.0.0.0", "0", "10.1.2.3", "100.64.0.1", "100.127.255.255", "169.254.169.254", "172.16.0.1", "172.31.255.255",
            "192.168.1.1", "192.168.1.1.", "0xc0.0xa8.1.1", "3232235777", "0300.0250.1.1", "192.0.0.8", "198.18.0.1",
            "224.0.0.251", "255.255.255.255",
            "::1", "[::1]", "::", "[::]", "fe80::1", "[fe80::1%en0]", "fc00::1", "fd12:3456::1", "fec0::1", "ff02::fb",
            "::ffff:127.0.0.1", "[::ffff:192.168.0.1]", "::ffff:c0a8:1", "::192.168.0.1", "64:ff9b::192.168.1.1",
            "2002:c0a8:0101::1", "", "[", "a..b", "::zz",
        ]
        for host in local {
            #expect(PrototypeNetwork.isLocalDestination(host: host), "\(host)")
        }
        let internet = [
            "example.com", "share.test", "api.github.com", "8.8.8.8", "1.1.1.1", "100.63.255.255", "100.128.0.1",
            "172.15.0.1", "172.32.0.1", "192.169.0.1", "169.255.0.1", "11.0.0.1", "2606:4700::1111", "[2001:4860:4860::8888]",
            "64:ff9b::808:808", "::ffff:8.8.8.8", "2002:0808:0808::1", "local.example.com", "home.example.com",
        ]
        for host in internet {
            #expect(!PrototypeNetwork.isLocalDestination(host: host), "\(host)")
        }
        // As URLs carry them.
        #expect(PrototypeNetwork.isLocalDestination(URL(string: "http://[::1]:8080/x")))
        #expect(PrototypeNetwork.isLocalDestination(URL(string: "https://0x7f.1/")))
        #expect(!PrototypeNetwork.isLocalDestination(URL(string: "https://example.com/")))
    }

    private func send(
        _ url: String, method: String = "GET", session: URLSession, reachesLocalNetwork: Bool, checksDestination: Bool = true
    ) async -> NetworkResponse {
        await withCheckedContinuation { continuation in
            _ = PrototypeNetwork.send(
                NetworkRequest(url: url, method: method, body: method == "GET" ? "" : #"{"reboot":true}"#), session: session, maxBytes: 1024,
                reachesLocalNetwork: reachesLocalNetwork, checksDestination: checksDestination
            ) { continuation.resume(returning: $0) }
        }
    }

    @Test func aSharedPrototypeReachesOnlyHttpsAndWssOnTheUsualPort() {
        let allowed = [
            "https://api.example.com/x", "https://api.example.com:443/x", "wss://chat.example.com/socket", "HTTPS://Example.com/",
        ]
        for url in allowed {
            #expect(PrototypeNetwork.restrictedRefusal(for: URL(string: url)) == nil, "\(url)")
        }
        let insecure = [
            "http://api.example.com/x", "ws://chat.example.com/", "https://api.example.com:8443/x", "https://api.example.com:80/",
            "wss://chat.example.com:11211/", "ftp://example.com/",
        ]
        for url in insecure {
            #expect(PrototypeNetwork.restrictedRefusal(for: URL(string: url)) == PrototypeNetwork.secureOnly, "\(url)")
        }
        for url in ["https://192.168.1.1/", "https://localhost/", "wss://nas.local/", "http://10.0.0.1/", "https://[::1]:443/"] {
            #expect(PrototypeNetwork.restrictedRefusal(for: URL(string: url)) == PrototypeNetwork.localRefusal, "\(url)")
        }
        #expect(PrototypeNetwork.restrictedRefusal(for: nil) == PrototypeNetwork.localRefusal)
        // Standing for a public name that resolved locally: only the scheme is left to check.
        #expect(PrototypeNetwork.restrictedRefusal(for: URL(string: "https://127.0.0.1:8080/"), checksDestination: false) == nil)
        #expect(PrototypeNetwork.restrictedRefusal(for: URL(string: "http://127.0.0.1:8080/"), checksDestination: false) == PrototypeNetwork.secureOnly)
    }

    @Test func aLinkedPrototypesRequestToTheLocalNetworkIsRefused() async throws {
        let session = LocalStub.session()
        defer { session.finishTasksAndInvalidate() }
        let token = "local-" + UUID().uuidString
        LocalStub.answers.withLock { $0[token] = .body("fine") }

        // An address on this network: refused before anything is sent.
        let refused = await send("http://192.168.1.1/\(token)/admin", session: session, reachesLocalNetwork: false)
        #expect(refused.error == PrototypeNetwork.localRefusal)
        #expect(refused.status == 0 && refused.body.isEmpty)
        #expect(!LocalStub.reached.withLock { $0.contains("http://192.168.1.1/\(token)/admin") })

        // A place on the internet: answered as ever (the connection's check finds nothing to
        // refuse, so it must have run before the end).
        let fine = await send("https://api.example.com/\(token)/x", session: session, reachesLocalNetwork: false)
        #expect(fine.error == nil)
        #expect(String(decoding: fine.body, as: UTF8.self) == "fine")

        // Plain http, or another port, even on the internet: refused, nothing sent.
        for url in ["http://api.example.com/\(token)/plain", "https://api.example.com:8443/\(token)/port"] {
            let insecure = await send(url, session: session, reachesLocalNetwork: false)
            #expect(insecure.error == PrototypeNetwork.secureOnly)
            #expect(insecure.status == 0 && insecure.body.isEmpty)
            #expect(!LocalStub.reached.withLock { $0.contains(url) })
        }
        // Unless the prototype is the person's own.
        let plain = await send("http://api.example.com/\(token)/plain", session: session, reachesLocalNetwork: true)
        #expect(plain.error == nil && String(decoding: plain.body, as: UTF8.self) == "fine")

        // A prototype from the Mac, Files or AirDrop still reaches its own network.
        let mine = await send("http://192.168.1.1/\(token)/admin", session: session, reachesLocalNetwork: true)
        #expect(mine.error == nil)
    }

    @Test func aRedirectToTheLocalNetworkIsNotFollowed() async throws {
        let session = LocalStub.session()
        defer { session.finishTasksAndInvalidate() }
        let token = "bounce-" + UUID().uuidString
        let target = "http://10.0.0.1/\(token)-target/router"
        LocalStub.answers.withLock {
            $0[token] = .redirect(target)
            $0[token + "-target"] = .body("router page")
        }
        let answer = await send("https://bounce.example.com/\(token)/x", session: session, reachesLocalNetwork: false)
        #expect(answer.error == PrototypeNetwork.localRefusal)
        #expect(answer.body.isEmpty)
        #expect(!LocalStub.reached.withLock { $0.contains(target) })
    }

    /// A redirect from an https place to plain http, or to another port, is not followed
    /// either: a public name there could lead anywhere by the time it is reached.
    @Test func aRedirectToPlainHttpOrAnotherPortIsNotFollowed() async throws {
        let session = LocalStub.session()
        defer { session.finishTasksAndInvalidate() }
        for target in ["http://rebound.example.com/", "https://rebound.example.com:11211/"] {
            let token = "downgrade-" + UUID().uuidString
            let to = target + token + "-target/x"
            LocalStub.answers.withLock {
                $0[token] = .redirect(to)
                $0[token + "-target"] = .body("service")
            }
            let answer = await send("https://bounce.example.com/\(token)/x", session: session, reachesLocalNetwork: false)
            #expect(answer.error == PrototypeNetwork.secureOnly, "\(target)")
            #expect(answer.status == 0 && answer.body.isEmpty)
            #expect(!LocalStub.reached.withLock { $0.contains(to) }, "\(target)")
            // The person's own prototype follows it as before.
            let own = await send("https://bounce.example.com/\(token)/x", session: session, reachesLocalNetwork: true)
            #expect(String(decoding: own.body, as: UTF8.self) == "service", "\(target)")
        }
    }

    /// A name that looks public but resolves to this network (DNS rebinding, between the
    /// name's check and the connection) gets no request: here a real server on this Mac,
    /// with the name and port checks left out to stand for such a name, sent through the
    /// app's own session. Plain http is never sent; https reaches it only as a TLS hello,
    /// which it cannot answer for the name, and the connection's address withholds the rest.
    @Test(.timeLimit(.minutes(2))) func aServiceOnThisNetworkReceivesNoRequestFromASharedPrototype() async throws {
        let server = try HelloServer()
        let port = try await server.start()
        defer { server.stop() }
        let session = PrototypeNetwork.session

        // Plain http, a POST that would change something: no connection is made at all.
        for method in ["GET", "POST"] {
            let refused = await send(
                "http://127.0.0.1:\(port)/reboot", method: method, session: session, reachesLocalNetwork: false, checksDestination: false
            )
            #expect(refused.error == PrototypeNetwork.secureOnly)
            #expect(refused.status == 0 && refused.body.isEmpty)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.connections.isEmpty)

        // https: the server hears a TLS hello and no HTTP request.
        let secure = await send(
            "https://127.0.0.1:\(port)/reboot", method: "POST", session: session, reachesLocalNetwork: false, checksDestination: false
        )
        #expect(secure.error != nil)
        #expect(secure.status == 0 && secure.body.isEmpty)
        #expect(!server.connections.isEmpty)
        #expect(server.connections.allSatisfy { $0.first == 0x16 })
        #expect(server.httpRequests == 0)

        // The person's own prototype reaches it as before, and it is heard as a request.
        let open = await send("http://127.0.0.1:\(port)/x", session: session, reachesLocalNetwork: true)
        #expect(String(decoding: open.body, as: UTF8.self) == "hello")
        #expect(server.httpRequests == 1)
    }

    /// The host passes the rule on: a linked prototype's request and socket to this
    /// network are answered at once, with nothing left in flight or open.
    /// A socket streams, so nothing can be withheld once the address it reached is known:
    /// a shared prototype's socket has its name looked up first, and one that leads to a
    /// local address (a public name for a device at home, with a certificate of its own) is
    /// refused before anything is opened.
    @Test func aSocketToANameThatResolvesLocallyIsRefused() async throws {
        let sockets = PrototypeSockets()
        defer { sockets.closeAll() }
        let heard = Mutex<[UUID: WebSocketEvent]>([:])
        sockets.report = { id, event in heard.withLock { $0[id] = event } }
        sockets.resolver = { host in host == "home.example.com" ? ["93.184.216.34", "192.168.1.20"] : ["93.184.216.34"] }

        let inward = UUID()
        sockets.handle(WebSocketRequest(id: inward, action: .connect(url: "wss://home.example.com/", headers: [:])), refusesLocal: true)
        sockets.handle(WebSocketRequest(id: inward, action: .send("hello")))
        #expect(sockets.count == 1)
        for _ in 0..<200 where heard.withLock({ $0[inward] }) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(heard.withLock { $0[inward] } == .failed(PrototypeNetwork.localRefusal))
        #expect(sockets.count == 0)

        // Closed while its name was looked up: never opened.
        let closed = UUID()
        sockets.handle(WebSocketRequest(id: closed, action: .connect(url: "wss://example.com/", headers: [:])), refusesLocal: true)
        sockets.handle(WebSocketRequest(id: closed, action: .close))
        #expect(sockets.count == 0)

        // A name that leads only to the internet is opened once looked up.
        let outward = UUID()
        sockets.handle(WebSocketRequest(id: outward, action: .connect(url: "wss://example.com/", headers: [:])), refusesLocal: true)
        for _ in 0..<5 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(20))
        #expect(sockets.count == 1)
        #expect(heard.withLock { $0[closed] } == nil)

        // What is sent while a name is looked up waits, up to a limit: past it the socket
        // fails, so a prototype sending every frame cannot queue without end.
        let slow = PrototypeSockets()
        defer { slow.closeAll() }
        let failed = Mutex<[UUID: WebSocketEvent]>([:])
        slow.report = { id, event in failed.withLock { $0[id] = event } }
        slow.resolver = { _ in
            try? await Task.sleep(for: .seconds(30))
            return ["93.184.216.34"]
        }
        let flooded = UUID()
        slow.handle(WebSocketRequest(id: flooded, action: .connect(url: "wss://example.com/", headers: [:])), refusesLocal: true)
        for _ in 0..<PrototypeSockets.mostWaiting { slow.handle(WebSocketRequest(id: flooded, action: .send("x"))) }
        #expect(slow.count == 1)
        slow.handle(WebSocketRequest(id: flooded, action: .send("x")))
        #expect(slow.count == 0)
        for _ in 0..<200 where failed.withLock({ $0[flooded] }) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(failed.withLock { $0[flooded] } == .failed("Too much was sent before the connection opened."))
        // By bytes too: one message over the limit.
        let heavy = UUID()
        slow.handle(WebSocketRequest(id: heavy, action: .connect(url: "wss://example.com/", headers: [:])), refusesLocal: true)
        slow.handle(WebSocketRequest(id: heavy, action: .send(String(repeating: "x", count: PrototypeSockets.mostWaitingBytes + 1))))
        #expect(slow.count == 0)

        // A name that cannot be looked up is refused too: the connection would look it up
        // again, where no check sees the answer.
        #expect(PrototypeNetwork.lookupRefusal([]) != nil)
        #expect(PrototypeNetwork.lookupRefusal(["93.184.216.34", "10.0.0.2"]) == PrototypeNetwork.localRefusal)
        #expect(PrototypeNetwork.lookupRefusal(["93.184.216.34", "2606:2800:220:1::1"]) == nil)

        // A shared prototype's request goes the same way: nothing is sent to a name that
        // leads to this network.
        let package = DocumentPackage(document: Document(screen: Layer(name: "Screen", kind: .screen)))
        let host = PrototypeHost(package: package, reachesLocalNetwork: false)
        defer { host.stop() }
        host.sockets.resolver = { _ in ["192.168.1.20"] }
        host.runtime.requestHandler?(NetworkRequest(url: "https://home.example.com/api"))
        #expect(host.requestsInFlight == 1)
        for _ in 0..<200 where host.requestsInFlight != 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(host.requestsInFlight == 0)

        // The system's resolver gives numeric addresses, and none for a name there is not.
        #expect(await PrototypeSockets.addresses(of: "127.0.0.1") == ["127.0.0.1"])
        #expect(await PrototypeSockets.addresses(of: "no-such-name.invalid").isEmpty)
    }

    @Test func aHostThatMayNotReachTheLocalNetworkRefusesRequestsAndSockets() async throws {
        let package = DocumentPackage(document: Document(screen: Layer(name: "Screen", kind: .screen)))
        let linked = PrototypeHost(package: package, reachesLocalNetwork: false)
        defer { linked.stop() }
        #expect(!linked.reachesLocalNetwork)
        linked.runtime.requestHandler?(NetworkRequest(url: "http://127.0.0.1:9/x"))
        #expect(linked.requestsInFlight == 0)
        linked.runtime.webSocketHandler?(WebSocketRequest(id: UUID(), action: .connect(url: "ws://127.0.0.1:9/", headers: [:])))
        #expect(linked.sockets.count == 0)
        #expect(linked.renderer.videoURL?("http://192.168.1.20/movie.mp4") == nil)
        #expect(linked.renderer.videoURL?("http://example.com/movie.mp4") == nil)
        // Nor from https: a playlist's segments and redirects are loaded unchecked.
        #expect(linked.renderer.videoURL?("https://example.com/movie.mp4") == nil)
        #expect(linked.renderer.videoURL?("https://example.com/live.m3u8") == nil)
        // Plain http and ws to the internet are refused too, with nothing sent or opened.
        linked.runtime.requestHandler?(NetworkRequest(url: "http://example.com/x"))
        #expect(linked.requestsInFlight == 0)
        linked.runtime.webSocketHandler?(WebSocketRequest(id: UUID(), action: .connect(url: "ws://example.com/", headers: [:])))
        linked.runtime.webSocketHandler?(WebSocketRequest(id: UUID(), action: .connect(url: "wss://example.com:8443/", headers: [:])))
        #expect(linked.sockets.count == 0)

        let own = PrototypeHost(package: package)
        defer { own.stop() }
        own.runtime.requestHandler?(NetworkRequest(url: "http://127.0.0.1:9/x"))
        #expect(own.requestsInFlight == 1)
        own.runtime.webSocketHandler?(WebSocketRequest(id: UUID(), action: .connect(url: "ws://127.0.0.1:9/", headers: [:])))
        #expect(own.sockets.count == 1)
        #expect(own.renderer.videoURL?("http://192.168.1.20/movie.mp4") != nil)
    }
}
