import Foundation
import Network
import Testing
@testable import PaperEditor

/// A chat's own MCP server, and the listener answering later that carries it.
@MainActor
struct ChatToolServerTests {
    private static let tools: [[String: Any]] = [
        ["name": "view_prototype", "description": "Look.", "inputSchema": ["type": "object"]],
        ["name": "edit_document", "description": "Edit.", "inputSchema": ["type": "object"]],
    ]

    private func json(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func body(_ message: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: message)
    }

    // MARK: The listener, answering later

    private func connect(_ port: UInt16) async throws -> NWConnection {
        let connection = NWConnection(host: .ipv4(.loopback), port: try #require(NWEndpoint.Port(rawValue: port)), using: .tcp)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            connection.stateUpdateHandler = { state in
                MainActor.assumeIsolated {
                    guard !resumed else { return }
                    switch state {
                    case .ready: resumed = true; continuation.resume()
                    case let .failed(error): resumed = true; continuation.resume(throwing: error)
                    case .cancelled: resumed = true; continuation.resume(throwing: CancellationError())
                    default: break
                    }
                }
            }
            connection.start(queue: .main)
        }
        return connection
    }

    /// Reads until the listener closes, or `enough` holds for what has arrived. Past `seconds`
    /// the test lets the connection go itself (a cancelled connection ends its pending read), so
    /// a listener that never answers fails the test rather than hanging the run.
    private func read(_ connection: NWConnection, within seconds: Double = 60, until enough: (String) -> Bool = { _ in false }) async -> String {
        let watchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            connection.cancel()
        }
        defer { watchdog.cancel() }
        var collected = Data()
        while true {
            let (chunk, complete, error): (Data?, Bool, NWError?) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                    continuation.resume(returning: (data, isComplete, error))
                }
            }
            if let chunk { collected.append(chunk) }
            let text = String(decoding: collected, as: UTF8.self)
            if complete || error != nil || enough(text) { return text }
        }
    }

    private func readUntilClose(_ connection: NWConnection) async -> String {
        await read(connection)
    }

    private func post(_ text: String, port: UInt16, close: Bool = false) -> Data {
        Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(close ? "Connection: close\r\n" : "")Content-Length: \(text.utf8.count)\r\n\r\n\(text)".utf8)
    }

    @Test func aSlowAnswerOutlivesTheIdleTimeout() async throws {
        var gate: CheckedContinuation<Void, Never>?
        let listener = AgentListener(idleTimeout: 0.25) { request in
            await withCheckedContinuation { gate = $0 }
            return HTTPResponse(status: 200, body: request.body)
        }
        defer { listener.stop() }
        let port = try await listener.listen(within: 120)
        let client = try await connect(port)
        defer { client.cancel() }
        client.send(content: post("slow", port: port, close: true), completion: .contentProcessed { _ in })
        // Never reached, the connection is let go rather than read for ever.
        guard await eventually(within: 60, { gate != nil }) else {
            Issue.record("the request never reached the handler")
            return
        }
        // Several idle timeouts pass while the answer is worked out: the connection stays.
        try await Task.sleep(for: .seconds(1))
        #expect(listener.activeConnectionCount == 1)
        gate?.resume()
        let reply = await readUntilClose(client)
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"), "got: \(reply)")
        #expect(reply.hasSuffix("slow"))
        // Once answered, the idle timer runs again.
        #expect(await eventually(within: 60) { listener.activeConnectionCount == 0 })
    }

    /// A closing request that came in two reads had its request deadline armed by the first:
    /// it must not cut the connection while the answer is worked out.
    @Test func aClosingRequestReadInPartsWaitsForItsSlowAnswer() async throws {
        var gate: CheckedContinuation<Void, Never>?
        let listener = AgentListener(idleTimeout: 0.25) { request in
            await withCheckedContinuation { gate = $0 }
            return HTTPResponse(status: 200, body: request.body)
        }
        defer { listener.stop() }
        let port = try await listener.listen(within: 120)
        let client = try await connect(port)
        defer { client.cancel() }
        let whole = post("slow", port: port, close: true)
        client.send(content: whole.prefix(whole.count - 2), completion: .contentProcessed { _ in })
        // The rest follows 0.1 s later from another queue, not after a sleep here: this test
        // runs on the main actor, where another test's long stretch would hold the sleep's
        // return past the listener's 0.25 s for a request, and the listener would rightly
        // drop a request that never finished arriving (on CI's runner it did).
        let rest = whole.suffix(2)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
            client.send(content: rest, completion: .contentProcessed { _ in })
        }
        guard await eventually(within: 60, { gate != nil }) else {
            Issue.record("the request never reached the handler")
            return
        }
        try await Task.sleep(for: .seconds(1))
        #expect(listener.activeConnectionCount == 1)
        gate?.resume()
        let reply = await readUntilClose(client)
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"), "got: \(reply)")
        #expect(reply.hasSuffix("slow"))
    }

    @Test func answersGoBackInTheOrderTheRequestsCame() async throws {
        let listener = AgentListener(idleTimeout: 5) { request in
            if request.body == Data("first".utf8) { try? await Task.sleep(for: .milliseconds(200)) }
            return HTTPResponse(status: 200, body: request.body)
        }
        defer { listener.stop() }
        let port = try await listener.listen(within: 120)
        let client = try await connect(port)
        defer { client.cancel() }
        client.send(content: post("first", port: port) + post("second", port: port, close: true), completion: .contentProcessed { _ in })
        let reply = await readUntilClose(client)
        let first = try #require(reply.range(of: "first")), second = try #require(reply.range(of: "second"))
        #expect(first.lowerBound < second.lowerBound)
        // The listener's own refusals still come first.
        let refused = HTTPRequest(method: "POST", path: "/mcp", headers: ["host": "evil.example"], body: Data())
        #expect(await listener.answer(refused).status == 403)
        #expect(listener.respond(to: HTTPRequest(method: "POST", path: "/mcp", headers: ["host": "127.0.0.1"], body: Data())).status == 503)
    }

    @Test func aConnectionHasOnlySoMuchWaitingAndIsReadOnceThereIsRoom() async throws {
        // A cap on the count, then one on the bytes: either stops reading at two waiting, the
        // one being answered among them.
        for (count, bytes) in [(2, AgentListener.defaultMostWaitingBytes), (AgentListener.defaultMostWaiting, 10)] {
            var gate: CheckedContinuation<Void, Never>?
            let listener = AgentListener(idleTimeout: 5, mostWaiting: count, mostWaitingBytes: bytes) { request in
                if request.body == Data("req-1".utf8) { await withCheckedContinuation { gate = $0 } }
                return HTTPResponse(status: 200, body: request.body)
            }
            defer { listener.stop() }
            let port = try await listener.listen(within: 120)
            let client = try await connect(port)
            defer { client.cancel() }
            // Six at once, the last saying it closes; the first is answered only when let go.
            var all = Data()
            for index in 1...6 { all += post("req-\(index)", port: port, close: index == 6) }
            client.send(content: all, completion: .contentProcessed { _ in })
            guard await eventually(within: 60, { gate != nil && listener.waitingRequestCount == 2 }) else {
                Issue.record("never had two waiting, the first among them (\(listener.waitingRequestCount))")
                return
            }
            // Nothing more is read while the first is worked out, and the connection stays.
            try await Task.sleep(for: .milliseconds(200))
            #expect(listener.waitingRequestCount == 2)
            #expect(listener.activeConnectionCount == 1)
            gate?.resume()
            // Room again: the rest is read, every request is answered in order, then the end.
            let reply = await readUntilClose(client)
            let places = try (1...6).map { try #require(reply.range(of: "req-\($0)")).lowerBound }
            #expect(places == places.sorted(), "got: \(reply)")
            #expect(reply.components(separatedBy: "HTTP/1.1 200 OK").count == 7)
            #expect(await eventually(within: 60) { listener.activeConnectionCount == 0 })
        }
    }

    @Test func theEndOfTheStreamWhilePausedIsSeenOnceTheAnswersAreOut() async throws {
        var gate: CheckedContinuation<Void, Never>?
        let listener = AgentListener(idleTimeout: 5, mostWaiting: 2) { request in
            if request.body == Data("req-1".utf8) { await withCheckedContinuation { gate = $0 } }
            return HTTPResponse(status: 200, body: request.body)
        }
        defer { listener.stop() }
        let port = try await listener.listen(within: 120)
        let client = try await connect(port)
        defer { client.cancel() }
        // Five requests, none saying it closes, then the client says it is done sending.
        var all = Data()
        for index in 1...5 { all += post("req-\(index)", port: port) }
        client.send(content: all, completion: .contentProcessed { _ in })
        client.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        guard await eventually(within: 60, { gate != nil && listener.waitingRequestCount == 2 }) else {
            Issue.record("never paused with two waiting (\(listener.waitingRequestCount))")
            return
        }
        #expect(listener.activeConnectionCount == 1)
        gate?.resume()
        // Every request is answered, in order, and only then does the connection end.
        let reply = await readUntilClose(client)
        let places = try (1...5).map { try #require(reply.range(of: "req-\($0)")).lowerBound }
        #expect(places == places.sorted(), "got: \(reply)")
        #expect(reply.components(separatedBy: "HTTP/1.1 200 OK").count == 6)
        #expect(await eventually(within: 60) { listener.activeConnectionCount == 0 })
    }

    @Test func aRequestHalfReadGetsItsDeadlineAgainAfterAPause() async throws {
        var gate: CheckedContinuation<Void, Never>?
        let listener = AgentListener(idleTimeout: 0.3, mostWaiting: 1) { request in
            if request.body == Data("req-1".utf8) { await withCheckedContinuation { gate = $0 } }
            return HTTPResponse(status: 200, body: request.body)
        }
        defer { listener.stop() }
        let port = try await listener.listen(within: 120)
        let client = try await connect(port)
        defer { client.cancel() }
        // One request fills the connection; the start of a second waits unread behind it.
        let partial = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Slow: ".utf8)
        client.send(content: post("req-1", port: port) + partial, completion: .contentProcessed { _ in })
        guard await eventually(within: 60, { gate != nil }) else {
            Issue.record("the request never reached the handler")
            return
        }
        // Paused longer than the timeouts: the request being answered holds the connection.
        try await Task.sleep(for: .milliseconds(600))
        #expect(listener.activeConnectionCount == 1)
        gate?.resume()
        let first = await read(client) { $0.contains("req-1") }
        #expect(first.contains("req-1"), "got: \(first)")
        // A client that drips the rest a byte at a time keeps the idle timer awake, but the
        // half-read request has its deadline again, so the connection is let go anyway.
        var dripped = 0
        while listener.activeConnectionCount > 0, dripped < 60 {
            client.send(content: Data("a".utf8), completion: .contentProcessed { _ in })
            dripped += 1
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(listener.activeConnectionCount == 0, "still open after \(dripped) drips")
    }

    @Test func theByteBudgetCountsTheAnswerBeingWorkedOutAndLetsALargeRequestRunAlone() async throws {
        var gate: CheckedContinuation<Void, Never>?
        var probe: AgentListener?
        // What was waiting each time an answer began: the requests, and their bodies together.
        var seen: [(count: Int, bytes: Int)] = []
        let budget = 10
        let listener = AgentListener(idleTimeout: 5, mostWaiting: 8, mostWaitingBytes: budget) { request in
            if let probe { seen.append((probe.waitingRequestCount, probe.waitingByteCount)) }
            if request.body == Data("req-01".utf8) { await withCheckedContinuation { gate = $0 } }
            return HTTPResponse(status: 200, body: request.body)
        }
        probe = listener
        defer { listener.stop() }
        let port = try await listener.listen(within: 120)
        let client = try await connect(port)
        defer { client.cancel() }
        // Six bytes each, but for one of twenty: larger than the whole budget.
        let large = String(repeating: "L", count: 20)
        let bodies = ["req-01", "req-02", large, "req-04"]
        var all = Data()
        for (index, text) in bodies.enumerated() { all += post(text, port: port, close: index == bodies.count - 1) }
        client.send(content: all, completion: .contentProcessed { _ in })
        guard await eventually(within: 60, { gate != nil }) else {
            Issue.record("the request never reached the handler")
            return
        }
        // The first, being answered, counts: a second of six bytes would pass the budget, so
        // it is left unread.
        try await Task.sleep(for: .milliseconds(200))
        #expect(listener.waitingRequestCount == 1)
        #expect(listener.waitingByteCount == 6)
        gate?.resume()
        let reply = await readUntilClose(client)
        let places = try bodies.map { try #require(reply.range(of: $0)).lowerBound }
        #expect(places == places.sorted(), "got: \(reply)")
        #expect(reply.components(separatedBy: "HTTP/1.1 200 OK").count == bodies.count + 1)
        // Never past the budget, but for the large request, which ran alone.
        #expect(seen.count == bodies.count)
        #expect(seen.allSatisfy { $0.bytes <= budget || $0.count == 1 }, "\(seen)")
        #expect(seen.contains { $0.bytes == 20 && $0.count == 1 })
        #expect(await eventually(within: 60) { listener.activeConnectionCount == 0 })
    }

    // MARK: The server

    @Test func aRequestWithoutTheTokenIsRefused() async throws {
        let server = ChatToolServer(tools: Self.tools, startTimeout: 120)
        defer { server.stop() }
        try await server.start()
        let url = try #require(server.url)
        func status(_ authorization: String?) async throws -> Int {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
            request.httpBody = try body(["jsonrpc": "2.0", "id": 1, "method": "ping"])
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        #expect(try await status(nil) == 401)
        #expect(try await status("Bearer nope") == 403)
        #expect(try await status(server.authorization) == 200)

        // From a web page, or a name that is not this Mac's: refused whatever it carries.
        let page = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: http://localhost\r\nAuthorization: \(server.authorization)\r\nContent-Length: 2\r\n\r\n{}"
        guard case let .request(request, _) = HTTPRequest.parse(Data(page.utf8)) else { Issue.record("not parsed"); return }
        #expect(await server.respond(to: request).status == 403)
        #expect(server.token.count == 64 && server.token != ChatToolServer().token)
    }

    @Test func itListsItsToolsAndAnswersCalls() async throws {
        let server = ChatToolServer(tools: Self.tools, startTimeout: 120)
        var called: [(String, [String: Any])] = []
        server.onCall = { name, arguments in
            called.append((name, arguments))
            if name == "view_prototype" {
                return ChatToolServer.Result(text: "A picture.", images: [("aGk=", "image/png")])
            }
            return ChatToolServer.Result(text: "No such view.", isError: true)
        }

        let hello = try json(await server.handle(body(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])))
        let result = try #require(hello["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect((result["serverInfo"] as? [String: Any])?["name"] as? String == "tango")
        #expect(await server.handle(try body(["jsonrpc": "2.0", "method": "notifications/initialized"])) == nil)
        #expect(try json(await server.handle(body(["jsonrpc": "2.0", "id": 2, "method": "ping"])))["result"] != nil)

        let listed = try json(await server.handle(body(["jsonrpc": "2.0", "id": 3, "method": "tools/list"])))
        let tools = try #require((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == ["view_prototype", "edit_document"])

        let looked = try json(await server.handle(body(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "view_prototype", "arguments": ["seconds": 1]]])))
        let lookedResult = try #require(looked["result"] as? [String: Any])
        let content = try #require(lookedResult["content"] as? [[String: Any]])
        #expect(content.count == 2)
        #expect(content[0]["text"] as? String == "A picture.")
        #expect(content[1]["type"] as? String == "image" && content[1]["data"] as? String == "aGk=" && content[1]["mimeType"] as? String == "image/png")
        #expect(lookedResult["isError"] as? Bool == false)
        #expect(called.first?.0 == "view_prototype" && called.first?.1["seconds"] as? Int == 1)

        let failed = try json(await server.handle(body(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "edit_document", "arguments": [:]]])))
        #expect((failed["result"] as? [String: Any])?["isError"] as? Bool == true)

        // A tool the chat was not given is not called.
        let unknown = try json(await server.handle(body(["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "run_shell"]])))
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32602)
        #expect(called.count == 2)
        let missing = try json(await server.handle(body(["jsonrpc": "2.0", "id": 7, "method": "resources/list"])))
        #expect((missing["error"] as? [String: Any])?["code"] as? Int == -32601)
    }
}
