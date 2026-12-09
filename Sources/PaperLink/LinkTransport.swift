import CryptoKit
import Foundation
import Network

/// The link's sockets: a connection that carries frames, the Mac's listener and the
/// phone's browser. Thin on purpose: what a frame is, and what to send when, are
/// `LinkFrame`, `LinkOutbox` and `LinkInbox`, which need no socket to test.
///
/// Every callback arrives on the main queue.
public enum LinkTransport {
    /// The Bonjour service a Mac with the link on advertises.
    public static let service = "_tango._tcp"

    /// TLS keyed with the pairing key (a pre-shared key, TLS 1.2), over TCP. A side
    /// without the key cannot finish the handshake, so it neither reads nor is read.
    public static func parameters(key: LinkKey) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let secret = key.bytes.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("tango".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, secret as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
        )
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        // Every connection proves it has the key: a session is never taken up again from
        // a ticket, which would let a later connection in on an earlier one's proof.
        sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
        sec_protocol_options_set_tls_tickets_enabled(tls.securityProtocolOptions, false)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        // Near each other is enough: no shared Wi-Fi network is needed.
        parameters.includePeerToPeer = true
        return parameters
    }
}

/// Buffers incoming bytes from a socket and parses complete frames using a read cursor,
/// compacting at most once per read batch instead of copying the tail after every frame.
struct LinkReadBuffer {
    private(set) var storage = Data()
    private(set) var offset = 0
    /// How many times `compact()` copied remaining unread bytes; for tests.
    private(set) var compactions = 0

    var unreadCount: Int { storage.count - offset }

    mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        storage.append(data)
    }

    mutating func next(largestPayload: Int = LinkFrame.largestPayload) -> LinkFrame.Parsed {
        guard offset < storage.count else { return .incomplete }
        let parsed = LinkFrame.parse(storage[offset...], largestPayload: largestPayload)
        if case let .frame(_, length) = parsed {
            offset += length
        }
        return parsed
    }

    mutating func compact() {
        guard offset > 0 else { return }
        if offset >= storage.count {
            storage = Data()
        } else {
            storage = Data(storage[offset...])
            compactions += 1
        }
        offset = 0
    }

    mutating func clear() {
        storage = Data()
        offset = 0
    }
}

/// One end of the link. Frames in, frames out.
@MainActor
public final class LinkConnection {
    public enum State: Equatable, Sendable {
        case connecting
        case ready
        /// Over, with the reason when it was not asked for.
        case closed(String?)
    }

    private let connection: NWConnection
    private var buffer = LinkReadBuffer()
    private var waitingWork: DispatchWorkItem?
    private var isReading = false
    /// How long to allow a transient `.waiting` state before closing the connection.
    var waitingTimeout: TimeInterval = 5
    /// The largest payload taken from the other side: a frame that announces more closes
    /// the connection before any of it is kept. The Mac, which a phone sends no files,
    /// sets it to the largest picture a phone may send.
    public var largestPayload = LinkFrame.largestPayload
    public private(set) var state = State.connecting
    public var onState: ((State) -> Void)?
    public var onFrame: ((LinkFrame) -> Void)?

    public init(_ connection: NWConnection) {
        self.connection = connection
    }

    public convenience init(to endpoint: NWEndpoint, key: LinkKey) {
        self.init(NWConnection(to: endpoint, using: LinkTransport.parameters(key: key)))
    }

    isolated deinit {
        waitingWork?.cancel()
        connection.cancel()
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.connectionChanged(state) }
        }
        connection.start(queue: .main)
    }

    /// What the socket said about itself. Internal so tests can say it too.
    func connectionChanged(_ new: NWConnection.State) {
        switch new {
        case .ready:
            cancelWaitingTimer()
            let shouldRead = !isReading
            isReading = true
            set(.ready)
            if shouldRead { read() }
        case let .failed(error):
            finish(error.localizedDescription)
        case let .waiting(error):
            handleWaiting(error)
        case .cancelled:
            finish(nil)
        default: break
        }
    }

    /// Whether the socket is waiting for the network to come back, before it connected or
    /// after: a ready connection that loses its path waits too, and gives up all the same.
    private(set) var isWaiting = false

    private func handleWaiting(_ error: NWError) {
        if case .closed = state { return }
        guard Self.isTransientWaiting(error) else {
            finish(error.localizedDescription)
            return
        }
        cancelWaitingTimer()
        isWaiting = true
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isWaiting else { return }
                self.finish(error.localizedDescription)
            }
        }
        waitingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + waitingTimeout, execute: work)
    }

    private func cancelWaitingTimer() {
        isWaiting = false
        waitingWork?.cancel()
        waitingWork = nil
    }

    static func isTransientWaiting(_ error: NWError) -> Bool {
        switch error {
        case .tls:
            return false
        case let .posix(code):
            switch code {
            case .ENETDOWN, .ENETUNREACH, .ENETRESET, .EHOSTDOWN, .EHOSTUNREACH, .EADDRNOTAVAIL, .EAGAIN:
                return true
            default:
                return false
            }
        case let .dns(code):
            // kDNSServiceErr_PolicyDenied (-65570) means local network permission was refused.
            return code != -65570
        case .wifiAware:
            return true
        @unknown default:
            return false
        }
    }

    private func set(_ new: State) {
        guard state != new else { return }
        state = new
        onState?(new)
    }

    private func finish(_ reason: String?) {
        cancelWaitingTimer()
        buffer.clear()
        if case .closed = state { return }
        set(.closed(reason))
        connection.cancel()
    }

    public func close() {
        finish(nil)
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if case .closed = self.state { return }
                if let data { self.buffer.append(data) }
                defer { self.buffer.compact() }
                while true {
                    switch self.buffer.next(largestPayload: self.largestPayload) {
                    case .incomplete:
                        if isComplete || error != nil { return self.finish(error?.localizedDescription) }
                        return self.read()
                    case .invalid:
                        return self.finish("The other side sent something that is not tango's.")
                    case let .frame(frame, _):
                        self.onFrame?(frame)
                        if case .closed = self.state { return }
                    }
                }
            }
        }
    }

    /// Encodes and sends a frame. If encoding fails (for example `LinkError.tooLarge`), the
    /// connection closes with a reason so neither side deadlocks waiting for an unsent frame,
    /// and the error is returned to the caller.
    @discardableResult
    public func send(_ frame: LinkFrame) -> (any Error)? {
        guard state == .ready else { return nil }
        let data: Data
        do {
            data = try frame.encoded()
        } catch {
            let reason = (error as? LinkError) == .tooLarge
                ? "A frame was too large to send."
                : error.localizedDescription
            finish(reason)
            return error
        }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            MainActor.assumeIsolated { self?.finish(error.localizedDescription) }
        })
        return nil
    }

    @discardableResult
    public func send(_ message: LinkMessage) -> (any Error)? {
        send(LinkFrame(message))
    }
}

/// The Mac's side: listens for paired phones.
@MainActor
public final class LinkServer {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case listening(port: UInt16)
        /// Not listening yet, and not given up: macOS is asking whether tango may use the
        /// local network, or the network is away. The listener stays, and goes on to
        /// `listening` by itself when it can.
        case waiting(String)
        case failed(String)
    }

    private(set) var listener: NWListener?
    var hasListener: Bool { listener != nil }
    public private(set) var state = State.stopped
    public var onState: ((State) -> Void)?
    /// A phone with the key connected. It is not started yet: set its callbacks, then `start()`.
    public var onConnection: ((LinkConnection) -> Void)?

    public init() {}

    isolated deinit {
        listener?.cancel()
    }

    /// `advertises` puts the Mac on the local network under `name` for phones to find. Off
    /// in tests, which connect by port and must not make macOS ask about the network.
    public func start(key: LinkKey, name: String, advertises: Bool, port: UInt16 = 0) {
        stop()
        set(.starting)
        do {
            let parameters = LinkTransport.parameters(key: key)
            if !advertises {
                parameters.includePeerToPeer = false
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
                parameters.allowLocalEndpointReuse = true
            }
            let listener = try advertises && port != 0
                ? NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
                : NWListener(using: parameters)
            if advertises { listener.service = NWListener.Service(name: name, type: LinkTransport.service) }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated { self?.listenerChanged(state, from: listener) }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                MainActor.assumeIsolated {
                    // Only from the listener running now: one stopped (Play on iPhone turned
                    // off, the pairing key changed) may still have a connection queued.
                    guard let self, let listener, self.listener === listener else { return connection.cancel() }
                    self.onConnection?(LinkConnection(connection))
                }
            }
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            set(.failed(error.localizedDescription))
        }
    }

    /// What a listener said about itself. One that is not this server's own any more (it
    /// was stopped, or started again, or is gone) is not heard: a weak capture that is nil
    /// must not pass for the server's nil listener. Internal so tests can say it too.
    func listenerChanged(_ new: NWListener.State, from listener: NWListener?) {
        guard let listener, self.listener === listener else { return }
        switch new {
        case .ready: set(.listening(port: listener.port?.rawValue ?? 0))
        case let .failed(error): fail(error.localizedDescription)
        case let .waiting(error):
            // A port another listener holds will not free itself: that is a failure, which
            // the owner retries. Anything else (the Local Network prompt on first run) is
            // waited out with the listener kept, so allowing it goes straight to ready.
            if case .posix(.EADDRINUSE) = error {
                fail(error.localizedDescription)
            } else {
                set(.waiting(error.localizedDescription))
            }
        case .cancelled:
            self.listener = nil
            set(.stopped)
        default: break
        }
    }

    private func fail(_ reason: String) {
        let old = listener
        listener = nil
        old?.cancel()
        set(.failed(reason))
    }

    public func stop() {
        let old = listener
        listener = nil
        old?.cancel()
        set(.stopped)
    }

    private func set(_ new: State) {
        guard state != new else { return }
        state = new
        onState?(new)
    }
}

/// The phone's side: finds Macs with the link on.
@MainActor
public final class LinkBrowser {
    public struct Found: Identifiable, Equatable, Sendable {
        public let name: String
        public let endpoint: NWEndpoint
        public var id: NWEndpoint { endpoint }

        public init(name: String, endpoint: NWEndpoint) {
            self.name = name
            self.endpoint = endpoint
        }
    }

    private var browser: NWBrowser?
    public private(set) var found: [Found] = []
    public var onChange: (([Found]) -> Void)?

    public init() {}

    isolated deinit {
        browser?.cancel()
    }

    public func start() {
        stop()
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: LinkTransport.service, domain: nil), using: parameters)
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated { self?.browserChanged(state, from: browser) }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            MainActor.assumeIsolated { self?.resultsChanged(results, from: browser) }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    var isBrowsing: Bool { browser != nil }
    /// How long a failed browser rests before it is started again.
    var restartDelay: TimeInterval = 1

    /// Whether `browser` is still this one's own: not stopped, not replaced, not gone. A weak
    /// capture that is nil must not pass for a stopped browser's nil, or a stopped browser
    /// would start itself again.
    private func owns(_ browser: NWBrowser?) -> Bool {
        guard let browser, let current = self.browser else { return false }
        return current === browser
    }

    /// A browser that failed (the app was suspended, the network changed) finds nothing
    /// more by itself: it is started again. Internal so tests can say it too.
    func browserChanged(_ state: NWBrowser.State, from browser: NWBrowser?) {
        guard owns(browser), case .failed = state else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + restartDelay) { [weak self, weak browser] in
            MainActor.assumeIsolated {
                guard let self, self.owns(browser) else { return }
                self.start()
            }
        }
    }

    func resultsChanged(_ results: Set<NWBrowser.Result>, from browser: NWBrowser?) {
        guard owns(browser) else { return }
        found = results.compactMap { result in
            guard case let .service(name, _, _, _) = result.endpoint else { return nil }
            return Found(name: name, endpoint: result.endpoint)
        }.sorted { ($0.name, $0.endpoint.debugDescription) < ($1.name, $1.endpoint.debugDescription) }
        onChange?(found)
    }

    public func stop() {
        let old = browser
        browser = nil
        old?.cancel()
        found = []
        onChange?([])
    }
}
