#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel

// The WebSocket patch (spec 7.6). Like Network Request, the runtime does no I/O: the patch
// asks its host to connect, send and close with `Runtime.webSocketHandler`, and the host
// reports what happened with `Runtime.update(webSocket:_:)`.

/// What a WebSocket patch wants done with its socket.
public struct WebSocketRequest: Sendable, Hashable {
    public enum Action: Sendable, Hashable {
        /// Open a socket to `url`, a ws or wss address, with `headers` on the handshake.
        case connect(url: String, headers: [String: String])
        /// Send a text message on it.
        case send(String)
        /// Close it. Nothing more is reported for it.
        case close
    }

    /// The socket: the same for everything done with it, new for each connect.
    public let id: UUID
    public let action: Action

    public init(id: UUID, action: Action) {
        self.id = id
        self.action = action
    }
}

/// What the host reports about a socket.
public enum WebSocketEvent: Sendable, Hashable {
    case connected
    /// A message came. A binary one arrives as its bytes read as UTF-8.
    case message(String)
    /// The server closed the socket.
    case closed
    /// It could not connect, or it broke.
    case failed(String)
}

/// The sockets WebSocket patches have asked for, kept by the runtime.
struct WebSocketBook {
    var handler: ((WebSocketRequest) -> Void)?
    /// Sockets the host has not said are closed. Reports about any other are ignored.
    var open: Set<UUID> = []
    /// What the host reported, by socket, handed to the patch at its next turns.
    var events: [UUID: WebSocketQueue] = [:]

    /// Sockets a document may have open or opening at once, so components or many patches
    /// connecting on start cannot open without end.
    static let mostOpen = 16
    static let tooMany = "Only \(mostOpen) WebSockets can be open at once."
}

/// What the host reported about one socket, waiting for its patch to take it a frame at a
/// time. A server faster than the frames, or a Viewer that is hidden, loses the oldest
/// messages rather than filling memory; the newest event, which is the close or failure
/// when there is one, is always kept.
struct WebSocketQueue {
    private(set) var events: [WebSocketEvent] = []
    private var bytes = 0

    static let mostWaiting = 256
    static let mostWaitingBytes = 4_000_000

    var isEmpty: Bool { events.isEmpty }

    mutating func append(_ event: WebSocketEvent) {
        events.append(event)
        bytes += Self.size(of: event)
        while events.count > 1, events.count > Self.mostWaiting || bytes > Self.mostWaitingBytes {
            bytes -= Self.size(of: events.removeFirst())
        }
    }

    mutating func next() -> WebSocketEvent? {
        guard !events.isEmpty else { return nil }
        let event = events.removeFirst()
        bytes -= Self.size(of: event)
        return event
    }

    private static func size(of event: WebSocketEvent) -> Int {
        if case let .message(text) = event { text.utf8.count } else { 0 }
    }
}

/// What a WebSocket patch remembers between frames.
struct WebSocketState: Sendable {
    var socket: UUID?
    var started = false
}

extension StandardPatches {
    static let webSocket = PatchDefinition(
        kind: "webSocket",
        name: "WebSocket",
        category: .data,
        summary: "Keeps a connection open to a ws or wss address, sends Message when Send pulses, and outputs each message that comes, as JSON when it is JSON. Connected and Error show how the connection is.",
        inputs: [
            PortSpec("url", "URL", .text),
            PortSpec("message", "Message", .text),
            PortSpec("send", "Send", .pulse),
            PortSpec("connect", "Connect", .pulse),
            PortSpec("auto", "Connect on Start", .bool, .bool(true)),
            PortSpec("close", "Close", .pulse),
            PortSpec("headers", "Headers", .text),
        ],
        outputs: [
            PortSpec("connecting", "Connecting", .bool),
            PortSpec("connected", "Connected", .bool),
            PortSpec("lastMessage", "Last Message", .json),
            PortSpec("text", "Text", .text),
            PortSpec("received", "Received", .pulse),
            PortSpec("failed", "Failed", .pulse),
            PortSpec("error", "Error", .text),
        ]
    )
}

extension Runtime {
    /// Opens, sends on and closes WebSocket patches' sockets. Without one, they fail.
    public var webSocketHandler: ((WebSocketRequest) -> Void)? {
        get { webSockets.handler }
        set { webSockets.handler = newValue }
    }

    /// Reports what happened to a socket passed to `webSocketHandler`. The host should then
    /// tick the runtime again.
    public func update(webSocket id: UUID, _ event: WebSocketEvent) {
        guard webSockets.open.contains(id) else { return }
        webSockets.events[id, default: WebSocketQueue()].append(event)
        switch event {
        case .closed, .failed: webSockets.open.remove(id)
        case .connected, .message: break
        }
        setNeedsFrame()
    }

    /// Sockets still open: for tests.
    var openWebSocketCount: Int { webSockets.open.count }

    /// Closes a socket and forgets what came for it.
    func closeWebSocket(_ id: UUID) {
        let handler = webSockets.handler
        if webSockets.open.remove(id) != nil { handler?(WebSocketRequest(id: id, action: .close)) }
        webSockets.events[id] = nil
    }

    /// Closes every socket, as `restart()` does.
    func closeWebSockets() {
        for id in webSockets.open { closeWebSocket(id) }
        webSockets.events = [:]
    }

    /// Runs a WebSocket patch for a frame. Like Network Request it is not lifted over loops:
    /// it reads the first value of each input and has one row. A message is handed over a
    /// frame at a time, so a Received cabled to a counter or a list sees every one. What the
    /// host reported is taken before Send is looked at, so one frame never shows both an open
    /// socket and "not open". Returns whether a later frame needs to see what changed.
    func evaluateWebSocket(_ loops: [[Value]], _ ports: [Port], rows: inout [[Value]], states: inout [(any Sendable)?]) -> Bool {
        // Inputs: url, message, send, connect, auto, close, headers.
        // Outputs: connecting, connected, lastMessage, text, received, failed, error.
        let inputs = zip(loops, ports).map { $0.first ?? $1.defaultValue }
        guard !rows.isEmpty, inputs.count >= 7 else { return false }
        var state = states.first as? WebSocketState ?? WebSocketState()
        var row = rows[0]
        var changed = false
        func fail(_ problem: String) {
            row[0] = .bool(false)
            row[1] = .bool(false)
            row[5] = .pulse(true)
            row[6] = .text(problem)
            changed = true
        }

        if inputs[5].pulseValue, let socket = state.socket {
            closeWebSocket(socket)
            state.socket = nil
            row[0] = .bool(false)
            row[1] = .bool(false)
            changed = true
        }
        let url = inputs[0].textValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Connect on Start waits until it is on and has a URL; a manual Connect counts as
        // started too so toggling Connect on Start on later does not replace an open socket.
        if inputs[3].pulseValue || (!state.started && inputs[4].boolValue), !url.isEmpty {
            state.started = true
            if let socket = state.socket { closeWebSocket(socket) }
            let id = UUID()
            state.socket = id
            row[0] = .bool(true)
            row[1] = .bool(false)
            row[6] = .text("")
            changed = true
            if let handler = webSockets.handler, webSockets.open.count < WebSocketBook.mostOpen {
                webSockets.open.insert(id)
                var headers: [String: String] = [:]
                for field in NetworkRequest.fields(inputs[6].textValue, separator: ":", splitsOnAmpersand: false) {
                    headers[field.name] = field.value
                }
                handler(WebSocketRequest(id: id, action: .connect(url: url, headers: headers)))
            } else {
                state.socket = nil
                fail(webSockets.handler == nil ? "This player cannot open WebSockets." : WebSocketBook.tooMany)
            }
        }

        if let socket = state.socket, var waiting = webSockets.events.removeValue(forKey: socket) {
            taking: while let event = waiting.next() {
                switch event {
                case .connected:
                    row[0] = .bool(false)
                    row[1] = .bool(true)
                case let .message(text):
                    row[0] = .bool(false)
                    row[1] = .bool(true)
                    row[2] = Value.parseJSON(text) ?? .text(text)
                    row[3] = .text(text)
                    row[4] = .pulse(true)
                    break taking
                case .closed:
                    state.socket = nil
                    row[0] = .bool(false)
                    row[1] = .bool(false)
                    break taking
                case let .failed(problem):
                    state.socket = nil
                    fail(problem)
                    break taking
                }
            }
            if !waiting.isEmpty, state.socket != nil { webSockets.events[socket] = waiting }
            changed = true
        }

        // An empty Message is never sent. A socket the host has closed while what it reported
        // still waits takes nothing: that close or failure shows in a later frame.
        let message = inputs[1].textValue
        if inputs[2].pulseValue, !message.isEmpty {
            if let socket = state.socket {
                if webSockets.open.contains(socket) { webSockets.handler?(WebSocketRequest(id: socket, action: .send(message))) }
            } else {
                fail("The WebSocket is not open.")
            }
        }
        rows[0] = row
        states = [state]
        return changed
    }
}
