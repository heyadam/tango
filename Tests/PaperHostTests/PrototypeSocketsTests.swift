import Foundation
import Network
import PaperEngine
import Testing
@testable import PaperHost

/// `PrototypeSockets` against a real WebSocket server on this Mac: the order messages come
/// in, the 1 MB limit, and that a closed socket reports nothing more.
@Suite struct PrototypeSocketsTests {
    final class Log {
        var events: [(id: UUID, what: WebSocketEvent)] = []

        func texts(_ id: UUID) -> [String] {
            events.compactMap { event in
                guard event.id == id, case let .message(text) = event.what else { return nil }
                return text
            }
        }

        func has(_ id: UUID, _ what: WebSocketEvent) -> Bool {
            events.contains { $0.id == id && $0.what == what }
        }

        func ended(_ id: UUID) -> Bool {
            events.contains { event in
                guard event.id == id else { return false }
                if case .failed = event.what { return true }
                return event.what == .closed
            }
        }
    }

    /// Waits on the main actor, where every report lands. In a full run other tests can hold
    /// it for seconds, so the wait is long, as `eventually` in PaperEditorTests is.
    func waitFor(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(120)
        while !done() {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for the socket")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test(.timeLimit(.minutes(5))) func aSocketTalksToARealServerAndEndsQuietly() async throws {
        let server = try EchoServer()
        let port = try await server.start()
        defer { server.stop() }
        let sockets = PrototypeSockets()
        let log = Log()
        sockets.report = { log.events.append(($0, $1)) }
        let address = "ws://127.0.0.1:\(port)/live"

        // The greeting arrives in the order it was sent, and a send is answered.
        let id = UUID()
        sockets.handle(WebSocketRequest(id: id, action: .connect(url: address, headers: [:])))
        try await waitFor { log.texts(id).count == 3 && log.has(id, .connected) }
        #expect(log.texts(id) == ["one", "two", "three"])
        sockets.handle(WebSocketRequest(id: id, action: .send("hi")))
        try await waitFor { log.texts(id).count == 4 }
        #expect(log.texts(id).last == "echo: hi")

        // A real empty text frame still delivers an empty message.
        sockets.handle(WebSocketRequest(id: id, action: .send("empty")))
        try await waitFor { log.texts(id).count == 5 }
        #expect(log.texts(id).last == "")

        // A message over 1 MB fails the socket and says why.
        sockets.handle(WebSocketRequest(id: id, action: .send("big")))
        let tooBig = WebSocketEvent.failed("A message came that is larger than 1 MB.")
        try await waitFor { log.ended(id) }
        #expect(log.has(id, tooBig))
        #expect(sockets.count == 0)

        // Once closeAll has run, a receive still waiting reports nothing.
        let quiet = UUID()
        sockets.handle(WebSocketRequest(id: quiet, action: .connect(url: address, headers: [:])))
        try await waitFor { log.texts(quiet).count == 3 && log.has(quiet, .connected) }
        let before = log.events.count
        sockets.closeAll()
        #expect(sockets.count == 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(log.events.count == before)
    }
}

/// A WebSocket server on 127.0.0.1 for these tests. It greets each connection with "one",
/// "two" and "three", answers "big" with a message over 1 MB, and echoes anything else.
private nonisolated final class EchoServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "PrototypeSocketsTests.EchoServer")
    private var connections: [NWConnection] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: parameters)
    }

    /// Starts listening and returns the port.
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (started: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    started.resume(returning: listener.port?.rawValue ?? 0)
                case let .failed(error):
                    listener.stateUpdateHandler = nil
                    started.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [self] connection in serve(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() {
        queue.sync {
            for connection in connections { connection.cancel() }
            connections.removeAll()
        }
        listener.cancel()
    }

    private func serve(_ connection: NWConnection) {
        connections.append(connection)
        connection.stateUpdateHandler = { [self] state in
            guard case .ready = state else { return }
            for text in ["one", "two", "three"] { send(text, on: connection) }
            receive(on: connection)
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [self] data, _, _, error in
            guard error == nil, let data else { return }
            let text = String(decoding: data, as: UTF8.self)
            let reply = switch text {
            case "big": String(repeating: "x", count: 1_100_000)
            case "empty": ""
            default: "echo: \(text)"
            }
            send(reply, on: connection)
            receive(on: connection)
        }
    }

    private func send(_ text: String, on connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}
