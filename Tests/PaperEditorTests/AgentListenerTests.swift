import Foundation
import Network
import Testing
@testable import PaperEditor

@Suite struct AgentListenerTests {
    private func post(_ body: String, host: String = "127.0.0.1:47821", extra: String = "") -> Data {
        Data("POST /mcp HTTP/1.1\r\nHost: \(host)\r\nContent-Type: application/json\r\n\(extra)Content-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }

    @Test func aRequestIsReadOnceAllOfItHasArrived() throws {
        let whole = post(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)
        #expect(HTTPRequest.parse(whole.prefix(20)) == .incomplete)
        #expect(HTTPRequest.parse(whole.dropLast(3)) == .incomplete)
        guard case let .request(request, length) = HTTPRequest.parse(whole + Data("POST".utf8)) else {
            Issue.record("not parsed")
            return
        }
        #expect(length == whole.count)
        #expect(request.method == "POST" && request.path == "/mcp")
        #expect(request.headers["content-type"] == "application/json")
        #expect(String(decoding: request.body, as: UTF8.self).contains("ping"))

        // A slice that does not start at index 0, as a connection's buffer does after the first request.
        let two = whole + whole
        #expect(HTTPRequest.parse(two.dropFirst(whole.count)) == .request(request, length: whole.count))

        // curl asks before sending a big body; only then, and only until the body is here.
        let asking = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n".utf8)
        #expect(HTTPRequest.awaitsContinue(asking))
        #expect(!HTTPRequest.awaitsContinue(whole.dropLast(3)))
        #expect(!HTTPRequest.awaitsContinue(asking.prefix(30)))

        #expect(HTTPRequest.parse(Data("hello\r\n\r\n".utf8)) == .invalid)
        #expect(HTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nContent-Length: -4\r\n\r\n".utf8)) == .invalid)
        // A chunked body that has not arrived yet is waited for.
        #expect(HTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) == .incomplete)
    }

    @Test func onlyRequestsMeantForThisMacAreAnswered() throws {
        let listener = AgentListener(server: AgentServer(documents: OpenDocuments()))
        func status(_ data: Data) -> Int {
            guard case let .request(request, _) = HTTPRequest.parse(data) else { return 0 }
            return listener.respond(to: request).status
        }
        let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        #expect(status(post(ping)) == 200)
        #expect(status(post(ping, host: "localhost:47821")) == 200)
        // A web page, even one served from this Mac, is not a coding agent.
        #expect(status(post(ping, extra: "Origin: http://localhost:3000\r\n")) == 403)
        #expect(status(post(ping, extra: "Origin: null\r\n")) == 403)
        // A page on the web that resolved its own name to 127.0.0.1.
        #expect(status(post(ping, host: "evil.example:47821")) == 403)
        #expect(status(post(ping, extra: "Origin: https://evil.example\r\n")) == 403)
        #expect(status(post(ping, host: "127.0.0.1.evil.example")) == 403)

        #expect(status(post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)) == 202)
        #expect(status(Data("GET /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)) == 405)
        #expect(status(Data("POST /other HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n".utf8)) == 404)
    }

    @Test func aRealClientCanTalkToItOverHTTP() async throws {
        let store = DocumentStore()
        let documents = OpenDocuments()
        documents.open(store, name: "Untitled")
        let listener = AgentListener(server: AgentServer(documents: documents))
        defer { listener.stop() }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.onState = { state in
                switch state {
                case let .listening(port): continuation.resume(returning: port)
                case let .failed(problem): continuation.resume(throwing: CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: problem]))
                case .starting: break
                }
            }
            listener.start(port: 0)
        }
        listener.onState = nil

        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/mcp")))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        func send(_ message: [String: Any]) async throws -> [String: Any] {
            request.httpBody = try JSONSerialization.data(withJSONObject: message)
            let (data, response) = try await URLSession.shared.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        let hello = try await send(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
        #expect((hello["result"] as? [String: Any])?["serverInfo"] != nil)
        // The same connection is used again for the next request.
        _ = try await send(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
            "name": "edit_document",
            "arguments": ["operations": [["op": "add_view", "kind": "ellipse", "name": "Dot"]]],
        ]])
        #expect(store.document.screen.children.first?.name == "Dot")
    }

    // MARK: - Parser Hardening

    @Test func oversizedHeadersAreRejectedEvenInASingleChunk() {
        let prefix = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Pad: "
        let exactPadCount = HTTPRequest.headerLimit - prefix.utf8.count
        let exactHeaders = prefix + String(repeating: "a", count: exactPadCount)
        let exactRequest = Data((exactHeaders + "\r\n\r\n").utf8)
        guard case let .request(parsed, length) = HTTPRequest.parse(exactRequest) else {
            Issue.record("expected headers at exact headerLimit to parse")
            return
        }
        #expect(length == exactRequest.count)
        #expect(parsed.headers["x-pad"]?.count == exactPadCount)

        // Split right across the terminating CRLFCRLF at exact headerLimit stays incomplete until finished.
        #expect(HTTPRequest.parse(Data((exactHeaders + "\r\n").utf8)) == .incomplete)

        // One byte over headerLimit must be rejected even when \r\n\r\n arrives in the same chunk.
        let overHeaders = prefix + String(repeating: "a", count: exactPadCount + 1)
        #expect(HTTPRequest.parse(Data((overHeaders + "\r\n\r\n").utf8)) == .invalid)
        #expect(HTTPRequest.parse(Data((overHeaders + "\r\n\r\n{}").utf8)) == .invalid)
        #expect(HTTPRequest.parse(Data(repeating: UInt8(ascii: "A"), count: HTTPRequest.headerLimit + 1)) == .invalid)

        // awaitsContinue also ignores oversized headers.
        let overExpect = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nExpect: 100-continue\r\nX-Pad: "
            + String(repeating: "a", count: HTTPRequest.headerLimit) + "\r\n\r\n"
        #expect(!HTTPRequest.awaitsContinue(Data(overExpect.utf8)))
    }

    @Test func transferEncodingAndDuplicateHeadersAreRejected() {
        // CL.TE and TE.CL smuggling attempts: Transfer-Encoding is refused even alongside Content-Length.
        let smuggleCases = [
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\nhello",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\nhello",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\nTransfer-Encoding: identity\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\ntransfer-encoding: chunked\r\ncontent-length: 0\r\n\r\n",
        ]
        for raw in smuggleCases {
            #expect(HTTPRequest.parse(Data(raw.utf8)) == .invalid, "\(raw)")
        }

        // Duplicate Content-Length, Host, or Origin headers must be rejected instead of overwritten.
        let duplicateCases = [
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\n{}",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\ncontent-length: 5\r\n\r\n{}",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: evil.example\r\nContent-Length: 0\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: evil.example\r\nhost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: https://evil.example\r\nOrigin: null\r\nContent-Length: 0\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: null\r\norigin: null\r\nContent-Length: 0\r\n\r\n",
        ]
        for raw in duplicateCases {
            #expect(HTTPRequest.parse(Data(raw.utf8)) == .invalid, "\(raw)")
        }

        // Malformed Content-Length, whitespace before colon, and bare LF/CR smuggling.
        let malformedCases = [
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: +2\r\n\r\n{}",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2, 2\r\n\r\n{}",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost : 127.0.0.1\r\nContent-Length: 0\r\n\r\n",
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\nOrigin: https://evil.example\r\nContent-Length: 0\r\n\r\n",
            "POST /mcp HTTP/1.1\r\n: value\r\nHost: 127.0.0.1\r\n\r\n",
        ]
        for raw in malformedCases {
            #expect(HTTPRequest.parse(Data(raw.utf8)) == .invalid, "\(raw)")
        }
    }

    @Test func isLoopbackRejectsCraftedHostsAndInvalidPorts() {
        let allowed = [
            "127.0.0.1",
            "127.0.0.1:47821",
            "127.0.0.1:1",
            "127.0.0.1:65535",
            "localhost",
            "LOCALHOST:47821",
            "[::1]",
            "[::1]:47821",
        ]
        for host in allowed {
            #expect(HTTPRequest.isLoopback(host), "expected loopback: \(host)")
        }

        let refused = [
            "evil.com://127.0.0.1",
            "evil.com://127.0.0.1:47821",
            "http://127.0.0.1",
            "http://localhost:47821",
            "[::1]evil.com",
            "[::1]evil.com:47821",
            "[::1]/mcp",
            "[::1",
            "[::1]:",
            "[::1]:abc",
            "[::1]:47821evil",
            "[::1]:0",
            "[::1]:65536",
            "127.0.0.1:",
            "127.0.0.1:abc",
            "127.0.0.1:+47821",
            "127.0.0.1:47821:80",
            "127.0.0.1:0",
            "127.0.0.1:65536",
            "127.0.0.1:99999",
            "localhost:",
            "localhost:abc",
            "127.0.0.1.evil.example",
            "::1",
            "",
        ]
        let listener = AgentListener(server: AgentServer(documents: OpenDocuments()))
        let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        for host in refused {
            #expect(!HTTPRequest.isLoopback(host), "expected non-loopback: \(host)")
            if case let .request(request, _) = HTTPRequest.parse(post(ping, host: host)) {
                #expect(listener.respond(to: request).status == 403, "expected 403 for \(host)")
            }
        }
    }

    // MARK: - Socket Lifecycle

    private func startListener(
        maxConnections: Int = AgentListener.defaultMaxConnections,
        idleTimeout: TimeInterval = AgentListener.defaultIdleTimeout
    ) async throws -> (AgentListener, UInt16) {
        let listener = AgentListener(
            server: AgentServer(documents: OpenDocuments()),
            maxConnections: maxConnections,
            idleTimeout: idleTimeout
        )
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.onState = { state in
                guard !resumed else { return }
                switch state {
                case let .listening(port):
                    resumed = true
                    continuation.resume(returning: port)
                case let .failed(problem):
                    resumed = true
                    continuation.resume(throwing: CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: problem]))
                case .starting:
                    break
                }
            }
            listener.start(port: 0)
        }
        listener.onState = nil
        return (listener, port)
    }

    private func connectClient(port: UInt16) async throws -> NWConnection {
        let connection = NWConnection(
            host: .ipv4(.loopback),
            port: try #require(NWEndpoint.Port(rawValue: port)),
            using: .tcp
        )
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            connection.stateUpdateHandler = { state in
                MainActor.assumeIsolated {
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        resumed = true
                        continuation.resume()
                    case let .failed(error):
                        resumed = true
                        continuation.resume(throwing: error)
                    case .cancelled:
                        resumed = true
                        continuation.resume(throwing: CancellationError())
                    default:
                        break
                    }
                }
            }
            connection.start(queue: .main)
        }
        return connection
    }

    private func readUntilClose(_ connection: NWConnection) async -> (Data, NWError?) {
        var collected = Data()
        while true {
            let (chunk, complete, error): (Data?, Bool, NWError?) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                    continuation.resume(returning: (data, isComplete, error))
                }
            }
            if let chunk { collected.append(chunk) }
            if complete || error != nil {
                return (collected, error)
            }
        }
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func halfClosedClientReceivesFullResponse() async throws {
        let (listener, port) = try await startListener()
        defer { listener.stop() }

        let ping = #"{"jsonrpc":"2.0","id":7,"method":"ping"}"#
        let payload = post(ping, host: "127.0.0.1:\(port)")

        // Send a single request and immediately half-close (TCP FIN in the same send).
        let single = try await connectClient(port: port)
        defer { single.cancel() }
        single.send(content: payload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        let (singleReply, _) = await readUntilClose(single)
        let singleText = String(decoding: singleReply, as: UTF8.self)
        #expect(singleText.hasPrefix("HTTP/1.1 200 OK\r\n"), "got: \(singleText)")
        #expect(singleText.contains(#""id":7"#), "got: \(singleText)")

        // Send two pipelined requests followed by an immediate half-close.
        let pipelined = try await connectClient(port: port)
        defer { pipelined.cancel() }
        let secondPayload = post(#"{"jsonrpc":"2.0","id":8,"method":"ping"}"#, host: "127.0.0.1:\(port)")
        pipelined.send(content: payload + secondPayload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        let (pipelinedReply, _) = await readUntilClose(pipelined)
        let pipelinedText = String(decoding: pipelinedReply, as: UTF8.self)
        #expect(pipelinedText.contains(#""id":7"#), "got: \(pipelinedText)")
        #expect(pipelinedText.contains(#""id":8"#), "got: \(pipelinedText)")

        // Send a CL.TE smuggled request over the wire and confirm 400 Bad Request is delivered.
        let bad = try await connectClient(port: port)
        defer { bad.cancel() }
        let smuggled = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n{}".utf8)
        bad.send(content: smuggled, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        let (badReply, _) = await readUntilClose(bad)
        #expect(String(decoding: badReply, as: UTF8.self).hasPrefix("HTTP/1.1 400 Bad Request\r\n"))

        #expect(await waitUntil { listener.activeConnectionCount == 0 })
    }

    @Test func concurrentConnectionCapRejectsExcessAndRecovers() async throws {
        let (listener, port) = try await startListener(maxConnections: 2, idleTimeout: 5)
        defer { listener.stop() }

        let first = try await connectClient(port: port)
        let second = try await connectClient(port: port)
        defer {
            first.cancel()
            second.cancel()
        }
        #expect(await waitUntil { listener.activeConnectionCount == 2 })

        // A third connection exceeds the cap of 2 and must be closed without answering.
        let third = try await connectClient(port: port)
        defer { third.cancel() }
        let ping = post(#"{"jsonrpc":"2.0","id":9,"method":"ping"}"#, host: "127.0.0.1:\(port)")
        third.send(content: ping, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        let (thirdReply, _) = await readUntilClose(third)
        #expect(thirdReply.isEmpty)
        #expect(listener.activeConnectionCount == 2)

        // Closing one active socket frees a slot so a new client succeeds.
        first.cancel()
        #expect(await waitUntil { listener.activeConnectionCount == 1 })

        let fourth = try await connectClient(port: port)
        defer { fourth.cancel() }
        fourth.send(content: ping, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        let (fourthReply, _) = await readUntilClose(fourth)
        #expect(String(decoding: fourthReply, as: UTF8.self).hasPrefix("HTTP/1.1 200 OK\r\n"))
    }

    @Test func stalledAndSlowlorisSocketsTimeOut() async throws {
        let (listener, port) = try await startListener(maxConnections: 4, idleTimeout: 0.15)
        defer { listener.stop() }

        // Silent idle socket is closed after idleTimeout.
        let silent = try await connectClient(port: port)
        defer { silent.cancel() }
        #expect(await waitUntil { listener.activeConnectionCount == 1 })
        let (silentData, _) = await readUntilClose(silent)
        #expect(silentData.isEmpty)
        #expect(await waitUntil { listener.activeConnectionCount == 0 })

        // Slowloris socket dripping 1 byte every 50ms still times out on the incomplete request.
        let slow = try await connectClient(port: port)
        defer { slow.cancel() }
        slow.send(content: Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Slow: ".utf8), completion: .contentProcessed { _ in })
        let dripTask = Task {
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(50))
                slow.send(content: Data("a".utf8), completion: .contentProcessed { _ in })
            }
        }
        defer { dripTask.cancel() }
        let (slowData, _) = await readUntilClose(slow)
        dripTask.cancel()
        #expect(slowData.isEmpty)
        #expect(await waitUntil { listener.activeConnectionCount == 0 })
    }

    // MARK: - Chunked bodies and ports

    private func chunked(_ chunks: [String], host: String = "127.0.0.1", trailers: String = "") -> Data {
        var raw = "POST /mcp HTTP/1.1\r\nHost: \(host)\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n"
        for chunk in chunks { raw += String(chunk.utf8.count, radix: 16) + "\r\n" + chunk + "\r\n" }
        raw += "0\r\n" + trailers + "\r\n"
        return Data(raw.utf8)
    }

    /// HTTP/1.0 closes after its answer unless it asks to be kept open.
    @Test func http10ClosesAfterItsAnswer() {
        guard case let .request(plain, _) = HTTPRequest.parse(Data("GET /mcp HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n".utf8)) else {
            Issue.record("not parsed")
            return
        }
        #expect(plain.headers["connection"] == "close")
        guard case let .request(kept, _) = HTTPRequest.parse(Data("GET /mcp HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n".utf8)) else {
            Issue.record("not parsed")
            return
        }
        #expect(kept.headers["connection"] == "keep-alive")
    }

    @Test func aChunkedBodyIsPutBackTogether() throws {
        let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        let whole = chunked([String(ping.prefix(10)), String(ping.dropFirst(10))])
        guard case let .request(request, length) = HTTPRequest.parse(whole + Data("POST".utf8)) else {
            Issue.record("not parsed")
            return
        }
        #expect(length == whole.count)
        #expect(String(decoding: request.body, as: UTF8.self) == ping)
        // Every prefix is waited on, never refused.
        for cut in stride(from: 1, to: whole.count, by: 3) {
            #expect(HTTPRequest.parse(whole.prefix(cut)) == .incomplete, "cut at \(cut)")
        }
        // Extensions on the size line and trailers are allowed and left out of the body.
        let size = String(ping.utf8.count, radix: 16).uppercased()
        let extended = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: Chunked\r\n\r\n\(size);name=value\r\n\(ping)\r\n0\r\nX-Checksum: 1\r\n\r\n".utf8)
        guard case let .request(withExtras, _) = HTTPRequest.parse(extended) else {
            Issue.record("not parsed")
            return
        }
        #expect(withExtras.body == Data(ping.utf8))

        let head = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n"
        let refused = [
            head + "zz\r\nhello\r\n0\r\n\r\n",       // not hex
            head + "\r\nhello\r\n0\r\n\r\n",         // no size
            head + "5\r\nhelloX\r\n0\r\n\r\n",       // a chunk longer than it said
            head + "-5\r\nhello\r\n0\r\n\r\n",       // a sign
            head + "fffffffff\r\n",                    // more digits than any allowed size
            head + String(HTTPRequest.bodyLimit + 1, radix: 16) + "\r\n",   // over the limit at once
            head + String(repeating: "1", count: HTTPRequest.chunkLineLimit + 10),   // a size line with no end
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: gzip, chunked\r\n\r\n0\r\n\r\n",
        ]
        for raw in refused {
            #expect(HTTPRequest.parse(Data(raw.utf8)) == .invalid, "\(raw.prefix(120))")
        }
        // Chunks that together pass the limit are refused, though each is under it.
        let half = String(HTTPRequest.bodyLimit / 2 + 1, radix: 16)
        let filler = String(repeating: "a", count: HTTPRequest.bodyLimit / 2 + 1)
        let tooMuch = Data((head + half + "\r\n" + filler + "\r\n" + half + "\r\n").utf8)
        #expect(HTTPRequest.parse(tooMuch) == .invalid)
    }

    @Test func aChunkedRequestIsAnsweredOverTheWire() async throws {
        let (listener, port) = try await startListener()
        defer { listener.stop() }
        let ping = #"{"jsonrpc":"2.0","id":9,"method":"ping"}"#
        let client = try await connectClient(port: port)
        defer { client.cancel() }
        client.send(content: chunked([String(ping.prefix(7)), String(ping.dropFirst(7))], host: "127.0.0.1:\(port)"),
                    contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        let (reply, _) = await readUntilClose(client)
        let text = String(decoding: reply, as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"), "got: \(text)")
        #expect(text.contains(#""id":9"#), "got: \(text)")
    }

    @Test func aPortInUseIsNotShared() async throws {
        let (first, port) = try await startListener()
        defer { first.stop() }
        // A second copy of the app must not listen on the same port as the first.
        let second = AgentListener(server: AgentServer(documents: OpenDocuments()))
        defer { second.stop() }
        var failed = false
        second.onState = { state in
            if case .failed = state { failed = true }
        }
        second.start(port: port)
        #expect(await eventually { failed })
    }

    @Test func aServiceThatRunsOutOfPortsLetsItsListenerGo() async throws {
        let (first, port) = try await startListener()
        defer { first.stop() }
        let service = AgentService(firstPort: port, retries: 0)
        service.startIfEnabled()
        #expect(await eventually {
            if case .failed = service.state { return true }
            return false
        })
        #expect(!service.hasListener)
        #expect(service.port == nil)
    }
}
