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

/// A plain HTTP server on this Mac's loopback that answers every request with "hello".
private final class HelloServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "hello-server")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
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

/// A prototype opened from a link may not reach this device or its network: the
/// classifier, the request, its redirects, the address the connection reached, and the
/// host's sockets and videos.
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
        _ url: String, session: URLSession, reachesLocalNetwork: Bool, checksNames: Bool = true
    ) async -> NetworkResponse {
        await withCheckedContinuation { continuation in
            _ = PrototypeNetwork.send(
                NetworkRequest(url: url), session: session, maxBytes: 1024,
                reachesLocalNetwork: reachesLocalNetwork, checksNames: checksNames
            ) { continuation.resume(returning: $0) }
        }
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

    /// A name that looks public but resolves to this network is caught by the address the
    /// connection reached: here a real server on this Mac, with the name check left out so
    /// only the connection's can catch it.
    @Test(.timeLimit(.minutes(2))) func theAddressTheConnectionReachedIsChecked() async throws {
        let server = try HelloServer()
        let port = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let url = "http://127.0.0.1:\(port)/x"
        let open = await send(url, session: session, reachesLocalNetwork: true)
        #expect(String(decoding: open.body, as: UTF8.self) == "hello")
        let refused = await send(url, session: session, reachesLocalNetwork: false, checksNames: false)
        #expect(refused.error == PrototypeNetwork.localRefusal)
        #expect(refused.body.isEmpty)
    }

    /// The host passes the rule on: a linked prototype's request and socket to this
    /// network are answered at once, with nothing left in flight or open.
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
        #expect(linked.renderer.videoURL?("https://example.com/movie.mp4") != nil)

        let own = PrototypeHost(package: package)
        defer { own.stop() }
        own.runtime.requestHandler?(NetworkRequest(url: "http://127.0.0.1:9/x"))
        #expect(own.requestsInFlight == 1)
        own.runtime.webSocketHandler?(WebSocketRequest(id: UUID(), action: .connect(url: "ws://127.0.0.1:9/", headers: [:])))
        #expect(own.sockets.count == 1)
        #expect(own.renderer.videoURL?("http://192.168.1.20/movie.mp4") != nil)
    }
}
