import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// The WebSocket patch: what it asks the host for, and how it shows what the host reports.
@Suite struct WebSocketTests {
    let frame = 1.0 / 60.0

    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// A card whose Interaction's tap drives input `to` of a WebSocket patch.
    func setUp(tapping to: String, inputs: [String: Value] = [:]) -> (Runtime, NodeID, Box<[WebSocketRequest]>) {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 300, height: 300)),
        ])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        var settings: [String: Value] = ["url": .text("wss://chat.example/live")]
        settings.merge(inputs) { $1 }
        let socket = PatchNode(kind: "webSocket", inputs: settings)
        var graph = Graph(nodes: [touch, socket])
        graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: socket.id, port: to))
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        let sent = Box<[WebSocketRequest]>([])
        runtime.webSocketHandler = { sent.value.append($0) }
        runtime.tick(dt: frame)
        return (runtime, socket.id, sent)
    }

    func tap(_ runtime: Runtime) {
        runtime.send(.touchDown(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
    }

    func out(_ runtime: Runtime, _ node: NodeID, _ port: String) -> Value {
        runtime.outputValue(PortRef(node: node, port: port)) ?? .text("missing")
    }

    @Test func itConnectsOnStartReceivesTextAndJSONAndSends() throws {
        let (runtime, socket, sent) = setUp(tapping: "send", inputs: [
            "message": .text(#"{"say":"hi"}"#), "headers": .text("Authorization: Bearer t"),
        ])
        let id = try #require(sent.value.first?.id)
        #expect(sent.value == [WebSocketRequest(id: id, action: .connect(url: "wss://chat.example/live", headers: ["Authorization": "Bearer t"]))])
        #expect(out(runtime, socket, "connecting") == .bool(true))

        runtime.update(webSocket: id, .connected)
        runtime.tick(dt: frame)
        #expect(out(runtime, socket, "connecting") == .bool(false))
        #expect(out(runtime, socket, "connected") == .bool(true))

        // Two messages in one frame are handed over one a frame, so a counter sees both.
        runtime.update(webSocket: id, .message(#"{"price": 3}"#))
        runtime.update(webSocket: id, .message("plain"))
        runtime.tick(dt: frame)
        #expect(out(runtime, socket, "lastMessage") == .object(["price": .number(3)]))
        #expect(out(runtime, socket, "received").pulseValue)
        runtime.tick(dt: frame)
        #expect(out(runtime, socket, "lastMessage") == .text("plain"))
        #expect(out(runtime, socket, "text") == .text("plain"))
        #expect(out(runtime, socket, "received").pulseValue)
        runtime.tick(dt: frame)
        #expect(!out(runtime, socket, "received").pulseValue)
        #expect(!runtime.needsAnotherFrame)

        tap(runtime)
        #expect(sent.value.last == WebSocketRequest(id: id, action: .send(#"{"say":"hi"}"#)))
    }

    @Test func aFailureSaysWhyAndSendingThenFails() throws {
        let (runtime, socket, sent) = setUp(tapping: "send", inputs: ["message": .text("hello")])
        let id = try #require(sent.value.first?.id)
        runtime.update(webSocket: id, .failed("Connection refused"))
        runtime.tick(dt: frame)
        #expect(out(runtime, socket, "failed").pulseValue)
        #expect(out(runtime, socket, "error") == .text("Connection refused"))
        #expect(out(runtime, socket, "connecting") == .bool(false))
        #expect(runtime.openWebSocketCount == 0)
        // With nothing open, Send asks the host for nothing and says so.
        tap(runtime)
        #expect(sent.value.count == 1)
        #expect(out(runtime, socket, "error") == .text("The WebSocket is not open."))
    }

    @Test func closeRestartAndDeletingThePatchCloseTheSocket() throws {
        let (runtime, socket, sent) = setUp(tapping: "close")
        let first = try #require(sent.value.first?.id)
        runtime.update(webSocket: first, .connected)
        runtime.tick(dt: frame)
        tap(runtime)
        #expect(sent.value.last == WebSocketRequest(id: first, action: .close))
        #expect(out(runtime, socket, "connected") == .bool(false))

        // A restart connects anew, and closes what is open then.
        runtime.restart()
        runtime.tick(dt: frame)
        let second = try #require(sent.value.last?.id)
        #expect(second != first && runtime.openWebSocketCount == 1)
        runtime.restart()
        #expect(sent.value.last == WebSocketRequest(id: second, action: .close))
        // What comes for a closed socket is ignored and wakes nothing.
        runtime.tick(dt: frame)
        runtime.tick(dt: frame)
        runtime.update(webSocket: second, .message("late"))
        #expect(!runtime.needsAnotherFrame)

        let third = try #require(sent.value.last?.id)
        var document = runtime.document
        document.graph.remove(socket)
        runtime.update(document: document)
        #expect(sent.value.last == WebSocketRequest(id: third, action: .close))
        #expect(runtime.openWebSocketCount == 0)
    }

    @Test func connectOnStartOffWaitsAndAConnectReplacesTheSocket() throws {
        let (runtime, socket, sent) = setUp(tapping: "connect", inputs: ["auto": .bool(false)])
        #expect(sent.value.isEmpty)
        tap(runtime)
        let first = try #require(sent.value.first?.id)
        runtime.update(webSocket: first, .connected)
        runtime.tick(dt: frame)
        // Connect while open closes that socket and opens another.
        tap(runtime)
        let second = try #require(sent.value.last?.id)
        #expect(Array(sent.value.dropFirst()) == [
            WebSocketRequest(id: first, action: .close),
            WebSocketRequest(id: second, action: .connect(url: "wss://chat.example/live", headers: [:])),
        ])
        #expect(second != first && runtime.openWebSocketCount == 1)
        #expect(out(runtime, socket, "connecting") == .bool(true) && out(runtime, socket, "connected") == .bool(false))
        runtime.update(webSocket: first, .message("late"))
        runtime.tick(dt: frame)
        #expect(!out(runtime, socket, "received").pulseValue)
        // A host with no handler fails at once.
        runtime.webSocketHandler = nil
        tap(runtime)
        #expect(out(runtime, socket, "error") == .text("This player cannot open WebSockets."))
    }

    @Test func aFastServerLosesTheOldestMessagesButNotTheClose() throws {
        let (runtime, socket, sent) = setUp(tapping: "send", inputs: ["message": .text("hi")])
        let id = try #require(sent.value.first?.id)
        runtime.update(webSocket: id, .connected)
        runtime.tick(dt: frame)
        for number in 1...300 { runtime.update(webSocket: id, .message("m\(number)")) }
        runtime.update(webSocket: id, .closed)
        runtime.tick(dt: frame)
        #expect(out(runtime, socket, "text") == .text("m46"))
        // Send while the close still waits sends nothing and shows no failure beside Connected.
        tap(runtime)
        #expect(sent.value.count == 1)
        #expect(!out(runtime, socket, "failed").pulseValue && out(runtime, socket, "connected") == .bool(true))
        for _ in 0..<260 { runtime.tick(dt: frame) }
        #expect(out(runtime, socket, "text") == .text("m300"))
        #expect(out(runtime, socket, "connected") == .bool(false) && out(runtime, socket, "error") == .text(""))
        #expect(!runtime.needsAnotherFrame)

        // By size too: what fits in the bytes allowed, and the failure after it.
        var queue = WebSocketQueue()
        for _ in 0..<6 { queue.append(.message(String(repeating: "x", count: 1_000_000))) }
        queue.append(.failed("gone"))
        #expect(queue.events.count == 5 && queue.events.last == .failed("gone"))
    }

    @Test func aDocumentOpensOnlySoManySockets() {
        let patches = (0...WebSocketBook.mostOpen).map { _ in PatchNode(kind: "webSocket", inputs: ["url": .text("wss://chat.example/live")]) }
        let runtime = Runtime(document: Document(graph: Graph(nodes: patches)))
        let sent = Box<[WebSocketRequest]>([])
        runtime.webSocketHandler = { sent.value.append($0) }
        runtime.tick(dt: frame)
        #expect(sent.value.count == WebSocketBook.mostOpen)
        #expect(patches.filter { out(runtime, $0.id, "error") == .text(WebSocketBook.tooMany) }.count == 1)
    }

    /// A URL that arrives a frame late, from a cable or an edit, still connects on start.
    @Test func connectOnStartWaitsForAURL() {
        var document = Document(graph: Graph(nodes: [PatchNode(kind: "webSocket", inputs: ["url": .text("")])]))
        let runtime = Runtime(document: document)
        let sent = Box<[WebSocketRequest]>([])
        runtime.webSocketHandler = { sent.value.append($0) }
        runtime.tick(dt: frame)
        #expect(sent.value.isEmpty)
        document.graph.nodes[0].inputs["url"] = .text("wss://chat.example/live")
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(sent.value.map(\.action) == [.connect(url: "wss://chat.example/live", headers: [:])])
    }

    /// Connect on Start waits for its toggle too, leaves a manual socket alone, and keeps empty text messages.
    @Test func connectOnStartWaitsForToggleAndDeliversEmptyMessage() throws {
        let (runtime, socket, sent) = setUp(tapping: "close", inputs: ["auto": .bool(false)])
        #expect(sent.value.isEmpty)

        // Turning Connect on Start on later connects once, and an empty text message still arrives.
        var document = runtime.document
        let index = try #require(document.graph.nodes.firstIndex(where: { $0.id == socket }))
        document.graph.nodes[index].inputs["auto"] = .bool(true)
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(sent.value.map(\.action) == [.connect(url: "wss://chat.example/live", headers: [:])])
        let first = try #require(sent.value.first?.id)
        runtime.update(webSocket: first, .connected)
        runtime.tick(dt: frame)
        runtime.update(webSocket: first, .message("hi"))
        runtime.tick(dt: frame)
        runtime.update(webSocket: first, .message(""))
        runtime.tick(dt: frame)
        #expect(out(runtime, socket, "received").pulseValue)
        #expect(out(runtime, socket, "text") == .text(""))
        #expect(out(runtime, socket, "lastMessage") == .text(""))

        // Closing does not trigger Connect on Start again.
        tap(runtime)
        #expect(sent.value.last == WebSocketRequest(id: first, action: .close))
        runtime.tick(dt: frame)
        #expect(sent.value.count == 2)

        // Turning Connect on Start on after a manual Connect does not replace the open socket.
        let (manualRuntime, manualSocket, manualSent) = setUp(tapping: "connect", inputs: ["auto": .bool(false)])
        #expect(manualSent.value.isEmpty)
        tap(manualRuntime)
        #expect(manualSent.value.count == 1)
        var manualDoc = manualRuntime.document
        let manualIndex = try #require(manualDoc.graph.nodes.firstIndex(where: { $0.id == manualSocket }))
        manualDoc.graph.nodes[manualIndex].inputs["auto"] = .bool(true)
        manualRuntime.update(document: manualDoc)
        manualRuntime.tick(dt: frame)
        #expect(manualSent.value.count == 1)
    }
}
