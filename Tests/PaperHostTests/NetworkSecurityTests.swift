import Foundation
import PaperEngine
import PaperModel
import Synchronization
import Testing
@testable import PaperHost

/// In-memory URLProtocol for deterministic, offline testing of `PrototypeNetwork` and `WebAssets`.
private nonisolated final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, MockURLProtocol) -> Void

    private static let handlers = Mutex<[String: Handler]>([:])
    private static let stopped = Mutex<Set<String>>([])

    static func register(token: String, handler: @escaping Handler) {
        handlers.withLock { $0[token] = handler }
    }

    static func unregister(token: String) {
        _ = handlers.withLock { $0.removeValue(forKey: token) }
        _ = stopped.withLock { $0.remove(token) }
    }

    static func wasStopped(token: String) -> Bool {
        stopped.withLock { $0.contains(token) }
    }

    static func session(delegate: (any URLSessionDelegate)? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private func token(for request: URLRequest) -> String? {
        guard let path = request.url?.path else { return nil }
        return path.split(separator: "/").first.map(String.init)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let key = token(for: request),
              let handler = Self.handlers.withLock({ $0[key] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        handler(request, self)
    }

    override func stopLoading() {
        if let key = token(for: request) {
            _ = Self.stopped.withLock { $0.insert(key) }
        }
    }
}

@Suite struct NetworkSecurityTests {
    @Test func prototypeNetworkRejectsNonHTTPSchemesAndEmptyHosts() {
        let disallowed = [
            "file:///etc/passwd",
            "data:text/plain;base64,SGVsbG8=",
            "ftp://example.com/file",
            "http:///no-host",
            "https://",
            "not-a-url",
        ]
        for address in disallowed {
            var received: NetworkResponse?
            let task = PrototypeNetwork.send(NetworkRequest(url: address)) { received = $0 }
            #expect(task == nil, "Expected nil task for \(address)")
            #expect(received?.status == 0, "Expected status 0 for \(address)")
            #expect(received?.error == "That is not a web address.", "Expected rejection error for \(address)")
        }
    }

    @Test func prototypeNetworkSessionIsEphemeralAndIsolated() {
        let config = PrototypeNetwork.session.configuration
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCache == nil)
        #expect(config.urlCredentialStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieAcceptPolicy == .never)
    }

    @Test func prototypeNetworkGuardsAllLoopbackForms() throws {
        for host in ["127.0.0.1", "127.0.0.2", "0.0.0.0", "localhost", "localhost.", "foo.localhost", "[::1]", "[::ffff:127.0.0.1]"] {
            let url = try #require(URL(string: "http://\(host):47821/mcp"))
            let guarded = PrototypeNetwork.guarded(URLRequest(url: url))
            #expect(guarded.value(forHTTPHeaderField: "Origin") == "null", "Expected Origin: null for \(host)")
        }
        let remote = try #require(URL(string: "https://api.example.com/v1"))
        #expect(PrototypeNetwork.guarded(URLRequest(url: remote)).value(forHTTPHeaderField: "Origin") == nil)
    }

    @Test func prototypeHTTPAndWebSocketRequestsDropInvalidHeaderNames() throws {
        let headers = [
            "Authorization": "Bearer t", "X-Valid_1": "kept",
            "Origin ": "dropped", "Cookie ": "dropped", "X-Foo: bar": "dropped",
            "X-Name\n": "dropped", "": "dropped", "Sécurity": "dropped",
        ]
        let url = try #require(URL(string: "https://example.com/live"))
        let http = PrototypeNetwork.urlRequest(for: NetworkRequest(url: url.absoluteString, headers: headers), url: url)
        let socket = try #require(PrototypeSockets.handshake(for: "wss://example.com/live", headers: headers))
        for request in [http, socket] {
            let fields = try #require(request.allHTTPHeaderFields)
            #expect(Set(fields.keys.map { $0.lowercased() }) == ["authorization", "x-valid_1"])
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
            #expect(request.value(forHTTPHeaderField: "X-Valid_1") == "kept")
        }
    }

    @Test(arguments: [
        ("get", "GET"), ("  pOsT\t", "POST"), ("PUT", "PUT"), ("PATCH", "PATCH"),
        ("DELETE", "DELETE"), (" head ", "HEAD"), ("options", "OPTIONS"),
        ("TRACE", "GET"), ("POST\n", "GET"), ("PO\r\nST", "GET"),
    ]) func prototypeNetworkNormalizesMethodsBeforeAttachingABody(method: String, expected: String) throws {
        let url = try #require(URL(string: "https://example.com/live"))
        let body = "{}"
        let request = PrototypeNetwork.urlRequest(for: NetworkRequest(url: url.absoluteString, method: method, body: body), url: url)
        #expect(request.httpMethod == expected)
        if expected == "GET" || expected == "HEAD" {
            #expect(request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
        } else {
            #expect(request.httpBody == Data(body.utf8))
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        }
    }

    /// A WebSocket's handshake goes by a Network Request's rules: only ws and wss with a
    /// host, no headers that belong to the connection, and `Origin: null` to the agent port.
    @Test func aWebSocketHandshakeGoesByTheNetworkRules() throws {
        for address in ["http://example.com/live", "file:///etc/passwd", "ws:///no-host", "wss://", "not-a-url"] {
            #expect(PrototypeSockets.handshake(for: address, headers: [:]) == nil, "Expected no handshake for \(address)")
        }
        let headers = ["Authorization": "Bearer t", "Origin": "https://evil.example", "Cookie": "a=b", "Sec-WebSocket-Protocol": "x"]
        let remote = try #require(PrototypeSockets.handshake(for: "wss://chat.example/live", headers: headers))
        #expect(remote.url?.absoluteString == "wss://chat.example/live")
        #expect(remote.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(remote.value(forHTTPHeaderField: "Origin") == nil)
        #expect(remote.value(forHTTPHeaderField: "Cookie") == nil && remote.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == nil)
        let agent = try #require(PrototypeSockets.handshake(for: "ws://127.0.0.1:47821/mcp", headers: headers))
        #expect(agent.url?.absoluteString == "ws://127.0.0.1:47821/mcp")
        #expect(agent.value(forHTTPHeaderField: "Origin") == "null")
    }

    /// Only a normal close is no error. A server's refusal says why, and a redirect, which
    /// is never followed, says so.
    @Test func aWebSocketThatStopsSaysWhy() throws {
        let refused = try #require(URLSessionWebSocketTask.CloseCode(rawValue: 4001))
        let cases: [(URLSessionWebSocketTask.CloseCode, Data?, Int?, WebSocketEvent)] = [
            (.normalClosure, Data(), 101, .closed),
            (.noStatusReceived, Data(), 101, .closed),
            (.policyViolation, Data("bad token".utf8), 101, .failed("bad token")),
            (refused, Data(), 101, .failed("The server closed the connection (4001).")),
            (.invalid, nil, 302, .failed("The server redirected the connection, and redirects are not followed.")),
            (.invalid, nil, 403, .failed("The server answered 403 instead of opening a WebSocket.")),
        ]
        for (code, reason, status, expected) in cases {
            #expect(PrototypeSockets.ending(code: code, reason: reason, status: status, error: URLError(.badServerResponse)) == expected)
        }
    }

    @Test func prototypeNetworkAbortsOnExpectedContentLengthAndStreamingSizeCap() async throws {
        // 1. Expected content length larger than cap aborts before buffering any body.
        let token1 = "proto-ecl-" + UUID().uuidString
        let sentChunksAfterCancel = Mutex(false)
        MockURLProtocol.register(token: token1) { request, proto in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "5000"]
            )!
            proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !MockURLProtocol.wasStopped(token: token1) {
                sentChunksAfterCancel.withLock { $0 = true }
            }
            proto.client?.urlProtocolDidFinishLoading(proto)
        }
        defer { MockURLProtocol.unregister(token: token1) }

        let session1 = MockURLProtocol.session()
        defer { session1.finishTasksAndInvalidate() }
        let answer1: NetworkResponse = await withCheckedContinuation { continuation in
            _ = PrototypeNetwork.send(
                NetworkRequest(url: "https://api.example.com/\(token1)/big"),
                session: session1, maxBytes: 1024
            ) { response in
                continuation.resume(returning: response)
            }
        }
        #expect(answer1.error == "The answer was too large.")
        #expect(answer1.body.isEmpty)

        // 2. Streaming chunks without Content-Length abort as soon as cap is exceeded.
        let token2 = "proto-stream-" + UUID().uuidString
        MockURLProtocol.register(token: token2) { request, proto in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
            proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x41, count: 600))
            proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x42, count: 600))
            proto.client?.urlProtocolDidFinishLoading(proto)
        }
        defer { MockURLProtocol.unregister(token: token2) }

        let session2 = MockURLProtocol.session()
        defer { session2.finishTasksAndInvalidate() }
        let answer2: NetworkResponse = await withCheckedContinuation { continuation in
            _ = PrototypeNetwork.send(
                NetworkRequest(url: "https://api.example.com/\(token2)/stream"),
                session: session2, maxBytes: 1024
            ) { response in
                continuation.resume(returning: response)
            }
        }
        #expect(answer2.error == "The answer was too large.")
        #expect(answer2.body.isEmpty)
    }

    @Test func aServicesRequestIsRedirectedOnlyToItsOwnHosts() async throws {
        let token = "proto-polyhaven-" + UUID().uuidString
        let away = Mutex(false)
        MockURLProtocol.register(token: token) { request, proto in
            let url = request.url!
            if url.host == "evil.example" {
                away.withLock { $0 = true }
                let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                proto.client?.urlProtocol(proto, didReceive: ok, cacheStoragePolicy: .notAllowed)
                proto.client?.urlProtocolDidFinishLoading(proto)
                return
            }
            let target = URL(string: "https://evil.example/\(token)/assets")!
            let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            proto.client?.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
        }
        defer { MockURLProtocol.unregister(token: token) }
        let session = MockURLProtocol.session()
        defer { session.finishTasksAndInvalidate() }
        let answer: NetworkResponse = await withCheckedContinuation { continuation in
            _ = PrototypeNetwork.send(
                NetworkRequest(url: "https://api.polyhaven.com/\(token)/assets"),
                session: session, maxBytes: 1024, redirectsTo: { PolyHaven.isAllowed($0) }
            ) { continuation.resume(returning: $0) }
        }
        #expect(answer.status == 0 && answer.body.isEmpty)
        #expect(!away.withLock { $0 })
    }

    @Test func prototypeNetworkBlocksFileRedirectAndGuardsLoopbackRedirect() async throws {
        let token = "proto-redir-" + UUID().uuidString
        let fileRequested = Mutex(false)
        let loopbackOrigin = Mutex<String?>(nil)
        MockURLProtocol.register(token: token) { request, proto in
            let url = request.url!
            if url.scheme == "file" {
                fileRequested.withLock { $0 = true }
                proto.client?.urlProtocol(proto, didFailWithError: URLError(.unsupportedURL))
                return
            }
            if url.path.hasSuffix("/to-file") {
                let target = URL(string: "file:///etc/passwd")!
                let redirect = HTTPURLResponse(
                    url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target.absoluteString]
                )!
                proto.client?.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
                return
            }
            if url.path.hasSuffix("/to-loopback") {
                let target = URL(string: "http://127.0.0.2:47821/\(token)/mcp")!
                let redirect = HTTPURLResponse(
                    url: url, statusCode: 307, httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target.absoluteString]
                )!
                proto.client?.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
                return
            }
            loopbackOrigin.withLock { $0 = request.value(forHTTPHeaderField: "Origin") }
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            proto.client?.urlProtocol(proto, didReceive: ok, cacheStoragePolicy: .notAllowed)
            proto.client?.urlProtocol(proto, didLoad: Data("ok".utf8))
            proto.client?.urlProtocolDidFinishLoading(proto)
        }
        defer { MockURLProtocol.unregister(token: token) }

        let session = MockURLProtocol.session()
        defer { session.finishTasksAndInvalidate() }

        let fileResp: NetworkResponse = await withCheckedContinuation { continuation in
            _ = PrototypeNetwork.send(
                NetworkRequest(url: "https://api.example.com/\(token)/to-file"),
                session: session, maxBytes: 1024
            ) { continuation.resume(returning: $0) }
        }
        #expect(fileRequested.withLock { $0 } == false)
        #expect(fileResp.status == 0)
        #expect(fileResp.error == "That is not a web address.")

        let loopbackResp: NetworkResponse = await withCheckedContinuation { continuation in
            _ = PrototypeNetwork.send(
                NetworkRequest(url: "https://api.example.com/\(token)/to-loopback"),
                session: session, maxBytes: 1024
            ) { continuation.resume(returning: $0) }
        }
        #expect(loopbackResp.status == 200)
        #expect(loopbackOrigin.withLock { $0 } == "null")
    }

    @Test func prototypeNetworkReturnedTaskCanCancelInFlightRequest() async {
        let token = "proto-cancel-" + UUID().uuidString
        MockURLProtocol.register(token: token) { request, proto in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
            // Intentionally never finish so cancellation terminates it.
        }
        defer { MockURLProtocol.unregister(token: token) }

        let session = MockURLProtocol.session()
        defer { session.finishTasksAndInvalidate() }

        let answer: NetworkResponse = await withCheckedContinuation { continuation in
            let task = PrototypeNetwork.send(
                NetworkRequest(url: "https://api.example.com/\(token)/hang"),
                session: session, maxBytes: 1024
            ) { continuation.resume(returning: $0) }
            #expect(task != nil)
            task?.cancel()
        }
        #expect(answer.error != nil)
    }

    @Test func webAssetsReChecksGoogleHostAllowlistOnRedirectsAndCapsStreamingSize() async throws {
        let token = "google-" + UUID().uuidString
        let evilReached = Mutex(false)
        MockURLProtocol.register(token: token) { request, proto in
            let url = request.url!
            if url.host == "evil.example" {
                evilReached.withLock { $0 = true }
                proto.client?.urlProtocol(proto, didFailWithError: URLError(.unsupportedURL))
                return
            }
            if url.path.hasSuffix("/redirect-evil") {
                let target = URL(string: "https://evil.example/\(token)/stolen")!
                let redirect = HTTPURLResponse(
                    url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target.absoluteString]
                )!
                proto.client?.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
                return
            }
            if url.path.hasSuffix("/redirect-google") {
                let target = URL(string: "https://fonts.gstatic.com/\(token)/ok.svg")!
                let redirect = HTTPURLResponse(
                    url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                    headerFields: ["Location": target.absoluteString]
                )!
                proto.client?.urlProtocol(proto, wasRedirectedTo: URLRequest(url: target), redirectResponse: redirect)
                return
            }
            if url.path.hasSuffix("/oversized") {
                let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                proto.client?.urlProtocol(proto, didReceive: ok, cacheStoragePolicy: .notAllowed)
                proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x31, count: 600))
                proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x32, count: 600))
                proto.client?.urlProtocolDidFinishLoading(proto)
                return
            }
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            proto.client?.urlProtocol(proto, didReceive: ok, cacheStoragePolicy: .notAllowed)
            proto.client?.urlProtocol(proto, didLoad: Data("<svg/>".utf8))
            proto.client?.urlProtocolDidFinishLoading(proto)
        }
        defer { MockURLProtocol.unregister(token: token) }

        let session = MockURLProtocol.session()
        defer { session.finishTasksAndInvalidate() }

        // Redirect to a non-Google host is rejected and never contacted.
        let evilRedirect = try #require(URL(string: "https://fonts.googleapis.com/\(token)/redirect-evil"))
        await #expect(throws: URLError.self) {
            _ = try await WebAssets.fetchFromGoogle(url: evilRedirect, session: session, maxBytes: 1024)
        }
        #expect(evilReached.withLock { $0 } == false)

        // Redirect between allowlisted Google hosts succeeds.
        let googleRedirect = try #require(URL(string: "https://fonts.googleapis.com/\(token)/redirect-google"))
        let svg = try await WebAssets.fetchFromGoogle(url: googleRedirect, session: session, maxBytes: 1024)
        #expect(svg == Data("<svg/>".utf8))

        // Streaming response exceeding maxBytes is aborted while streaming.
        let oversized = try #require(URL(string: "https://fonts.gstatic.com/\(token)/oversized"))
        await #expect(throws: URLError.self) {
            _ = try await WebAssets.fetchFromGoogle(url: oversized, session: session, maxBytes: 1024)
        }
    }
}
