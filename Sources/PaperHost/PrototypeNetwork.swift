import Foundation
import PaperEngine
import PaperModel
import Synchronization

/// Sends the requests a prototype's Network Request patches ask for. The runtime does no
/// I/O: whatever hosts it (the Mac's Viewer, the player on a phone) hands them here.
public nonisolated enum PrototypeNetwork {
    /// Largest response a prototype's Network Request patch will buffer (10 MB).
    public static let largestAnswer = 10_000_000

    /// Headers a prototype or a script may not set: they belong to the connection, or would
    /// let it pose as a browser or carry cookies.
    public static let forbiddenHeaders: Set<String> = [
        "host", "content-length", "connection", "cookie", "cookie2", "origin", "transfer-encoding",
        "upgrade", "te", "trailer", "keep-alive", "expect", "proxy-authorization", "proxy-connection", "user-agent",
    ]
    private static let methods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
    private static let headerNameCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+.^_`|~-")

    /// What a request from a shared prototype is answered with when it would reach this
    /// device or another on its network.
    public static let localRefusal = "A shared prototype cannot reach devices on this network."

    /// What a request or socket from a shared prototype is answered with when it is not
    /// https or wss on the usual port (`restrictedRefusal(for:)`).
    public static let secureOnly = "A shared prototype can only reach https and wss addresses on port 443."

    /// Why a prototype that may not reach this device's network (`reachesLocalNetwork` off)
    /// may not send to `url`, or nil when it may: a local address or name
    /// (`localRefusal`), or anything but https or wss on port 443 (`secureOnly`).
    ///
    /// The name is checked before the connection, but what it resolves to can change by the
    /// time the connection is made (DNS rebinding), and URLSession cannot be held to the
    /// address that was checked. TLS is what holds: a name that now leads to a service on
    /// this network gets a TLS hello and nothing more, since that service cannot show a
    /// certificate for the name, and the request is only written once one is shown. Port 443
    /// keeps even the hello (whose session ticket a server can choose) away from services
    /// that read it as commands. The session trusts only the system's certificates, and
    /// neither app has an App Transport Security exception.
    ///
    /// `checksDestination` off leaves out the name and port, for tests that stand for a name
    /// that resolved locally; the scheme is always checked.
    public static func restrictedRefusal(for url: URL?, checksDestination: Bool = true) -> String? {
        if checksDestination, isLocalDestination(url) { return localRefusal }
        guard let scheme = url?.scheme?.lowercased(), scheme == "https" || scheme == "wss" else { return secureOnly }
        if checksDestination, let port = url?.port, port != 443 { return secureOnly }
        return nil
    }

    // MARK: Local destinations

    /// Whether `host` (a URL's host, or an address a connection reached) is this device or
    /// one on its network rather than a place on the internet: `localhost` and names under
    /// it, a single-label name (`router`, `nas`), names under the suffixes local networks use
    /// (`.local`, `.lan`, `.home`, `.internal`, `.home.arpa`…), and addresses in the loopback,
    /// private, link-local, shared (CGNAT), unique-local, multicast and reserved ranges, in
    /// every form a URL's host can spell an IPv4 address (dotted, shortened, decimal, hex,
    /// octal) and as IPv4-mapped, -compatible, NAT64 or 6to4 IPv6. A host that is not a
    /// name or an address counts as local: it is refused, not guessed at.
    ///
    /// A public name that resolves to a private address is not caught here: only the
    /// address a connection reached (`URLSessionTaskTransactionMetrics.remoteAddress`) says
    /// that, and `send` checks it too.
    public static func isLocalDestination(host: String) -> Bool {
        var name = host.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if name.contains(":") {
            // An IPv6 address; a zone (`fe80::1%en0`) only says which interface.
            let address = name.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
            var bytes = in6_addr()
            guard inet_pton(AF_INET6, address, &bytes) == 1 else { return true }
            return withUnsafeBytes(of: bytes) { isLocal(ipv6: Array($0)) }
        }
        while name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty else { return true }
        if let ipv4 = numericIPv4(name) { return isLocal(ipv4: ipv4) }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        // `router`, `nas`, `localhost`: a name with no dot is looked up on the local network.
        guard labels.count > 1, !labels.contains(where: \.isEmpty) else { return true }
        let last = String(labels[labels.count - 1])
        if localSuffixes.contains(last) { return true }
        return labels.count >= 2 && labels[labels.count - 2] == "home" && last == "arpa"
    }

    /// Top-level names that only a local network answers (RFC 6761, 6762, 8375 and the ones
    /// routers use).
    private static let localSuffixes: Set<String> = [
        "localhost", "local", "lan", "home", "internal", "intranet", "localdomain", "private", "corp", "router", "gateway",
    ]

    /// Whether an IPv4 address (host order) is not on the internet.
    static func isLocal(ipv4 address: UInt32) -> Bool {
        let a = address >> 24, b = (address >> 16) & 0xFF, c = (address >> 8) & 0xFF
        return a == 0 // this network
            || a == 10 // private
            || (a == 100 && (64...127).contains(b)) // shared address space (CGNAT)
            || a == 127 // loopback
            || (a == 169 && b == 254) // link-local
            || (a == 172 && (16...31).contains(b)) // private
            || (a == 192 && b == 0 && c == 0) // IETF protocol assignments
            || (a == 192 && b == 168) // private
            || (a == 198 && (b == 18 || b == 19)) // benchmarking
            || a >= 224 // multicast, reserved and broadcast
    }

    /// Whether an IPv6 address (16 bytes) is not on the internet. One that carries an IPv4
    /// address (mapped, compatible, NAT64, 6to4) goes by that address.
    static func isLocal(ipv6 bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        func ipv4(at index: Int) -> UInt32 {
            UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16 | UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
        }
        // `::` and `::1`, and `::a.b.c.d` (IPv4-compatible).
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return isLocal(ipv4: ipv4(at: 12)) }
        // `::ffff:a.b.c.d`: IPv4-mapped.
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF { return isLocal(ipv4: ipv4(at: 12)) }
        // `64:ff9b::a.b.c.d`: NAT64, as a phone on an IPv6-only network reaches IPv4.
        if bytes[0..<12] == [0x00, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0] { return isLocal(ipv4: ipv4(at: 12)) }
        // `2002:a.b.c.d::`: 6to4.
        if bytes[0] == 0x20, bytes[1] == 0x02 { return isLocal(ipv4: ipv4(at: 2)) }
        return (bytes[0] & 0xFE) == 0xFC // unique local, fc00::/7
            || (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80) // link-local, fe80::/10
            || (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0xC0) // site-local, fec0::/10
            || bytes[0] == 0xFF // multicast
    }

    /// An IPv4 address in any form a URL's host can spell it: dotted (`192.168.1.1`),
    /// shortened (`127.1`), decimal (`3232235777`), hex (`0xc0a80101`) or octal (`0300.0250.1.1`)
    /// parts. Nil for anything else.
    static func numericIPv4(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt64] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.count <= 12 else { return nil }
            let value: UInt64?
            if part.hasPrefix("0x") {
                value = part.count > 2 ? UInt64(part.dropFirst(2), radix: 16) : 0
            } else if part.count > 1, part.hasPrefix("0") {
                value = UInt64(part.dropFirst(), radix: 8)
            } else {
                value = UInt64(part, radix: 10)
            }
            guard let value else { return nil }
            values.append(value)
        }
        var result: UInt64 = 0
        for (index, value) in values.dropLast().enumerated() {
            guard value <= 0xFF else { return nil }
            result |= value << UInt64(24 - 8 * index)
        }
        let lastBits = UInt64(32 - 8 * (values.count - 1))
        guard values[values.count - 1] < (1 << lastBits) else { return nil }
        return UInt32(result | values[values.count - 1])
    }

    /// Whether a URL leads somewhere on this device's network (`isLocalDestination(host:)`).
    public static func isLocalDestination(_ url: URL?) -> Bool {
        guard let host = url?.host(percentEncoded: false) else { return true }
        return isLocalDestination(host: host)
    }

    /// Why a shared prototype may not connect to a name, from the addresses it was looked up
    /// to (`PrototypeSockets.addresses(of:)`): one of them is on this device's network, or
    /// there are none, when the connection would look the name up again unseen. Nil when
    /// every address is on the internet. This is what stops a public name that points at a
    /// local device holding a certificate for it, which would otherwise be handed a whole
    /// request; a name that changes its answer after the lookup is stopped by TLS.
    public static func lookupRefusal(_ addresses: [String]) -> String? {
        if addresses.isEmpty { return "The server could not be found." }
        return addresses.contains(where: { isLocalDestination(host: $0) }) ? localRefusal : nil
    }

    /// Whether a finished request's connection reached an address on this device's network:
    /// what a name that looked public resolved to. A proxy's address is the proxy's, so it
    /// says nothing.
    public static func reachedLocalAddress(_ metrics: URLSessionTaskMetrics) -> Bool {
        metrics.transactionMetrics.contains { transaction in
            guard !transaction.isProxyConnection, let address = transaction.remoteAddress else { return false }
            return isLocalDestination(host: address)
        }
    }

    // MARK: Requests

    /// Only http and https addresses with a host are allowed, blocking `file://`, `data://`,
    /// and similar local schemes both initially and on redirects.
    public static func isAllowedURL(_ url: URL?) -> Bool {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return false }
        return true
    }

    /// What a Network Request patch's request becomes. Invalid and connection-owned headers
    /// are dropped, a body goes with methods other than GET and HEAD, and a request to this device
    /// carries `Origin: null`, which the app's agent port refuses: a document must not drive
    /// the app.
    /// `userAgent` is the host's own, set after the headers the request asks for, so only a
    /// host (never a prototype or a script) names the app to a service whose terms ask it to.
    public static func urlRequest(for request: NetworkRequest, url: URL, userAgent: String? = nil) -> URLRequest {
        var outgoing = URLRequest(url: url, timeoutInterval: 20)
        let normalized = request.method.trimmingCharacters(in: .whitespaces).uppercased()
        let method = methods.contains(normalized) ? normalized : "GET"
        outgoing.httpMethod = method
        outgoing.httpShouldHandleCookies = false
        outgoing.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        var hasContentType = false
        for (name, value) in request.headers {
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(headerNameCharacters.contains) else { continue }
            let lowered = name.lowercased()
            guard !forbiddenHeaders.contains(lowered), !lowered.hasPrefix("proxy-"), !lowered.hasPrefix("sec-") else { continue }
            // A line break would start a header of its own.
            guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { continue }
            if lowered == "content-type" { hasContentType = true }
            outgoing.setValue(value, forHTTPHeaderField: name)
        }
        if let userAgent { outgoing.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        if method != "GET", method != "HEAD", !request.body.isEmpty {
            outgoing.httpBody = Data(request.body.utf8)
            if !hasContentType { outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        }
        return guarded(outgoing)
    }

    /// A request to this device carries `Origin: null`, which the app's agent port refuses.
    /// Applied to the first request and again to every redirect, since an answer from
    /// anywhere can send a POST on to 127.0.0.1 with its body.
    public static func guarded(_ request: URLRequest) -> URLRequest {
        var request = request
        if ExtensionManifest.isLoopback(request.url?.host ?? "") {
            request.setValue("null", forHTTPHeaderField: "Origin")
        }
        return request
    }

    /// Ephemeral session for prototype requests: no shared cookies, credentials, or disk
    /// cache across prototypes, and every redirect is re-checked for scheme/host and loopback.
    public static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard PrototypeNetwork.isAllowedURL(request.url) else {
                completionHandler(nil)
                task.cancel()
                return
            }
            completionHandler(PrototypeNetwork.guarded(request))
        }
    }

    /// Streams one prototype request, re-checking redirects and aborting if the response
    /// exceeds `maxBytes`.
    private final class Transfer: NSObject, URLSessionDataDelegate, Sendable {
        private struct State: Sendable {
            var report: (@MainActor @Sendable (NetworkResponse) -> Void)?
            var body = Data()
            var answer: HTTPURLResponse?
            var rejectedRedirect = false
            var tooLarge = false
            /// Why the request, a redirect or its connection went where a shared prototype may
            /// not (`restrictedRefusal(for:)`, or this device's network by address).
            var refusal: String?
            /// Whether the connection's addresses have been seen (they arrive just before
            /// the end).
            var sawMetrics = false
        }

        private let state: Mutex<State>
        private let maxBytes: Int
        /// Where a redirect may go: any web address, or (a service's request) only its hosts.
        private let allows: @Sendable (URL?) -> Bool
        /// Whether this request may not reach this device's network: its prototype is a shared one.
        private let refusesLocal: Bool

        init(
            maxBytes: Int, allows: @escaping @Sendable (URL?) -> Bool, refusesLocal: Bool,
            report: @escaping @MainActor @Sendable (NetworkResponse) -> Void
        ) {
            self.maxBytes = maxBytes
            self.allows = allows
            self.refusesLocal = refusesLocal
            self.state = Mutex(State(report: report))
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard PrototypeNetwork.isAllowedURL(request.url), allows(request.url) else {
                state.withLock { $0.rejectedRedirect = true }
                completionHandler(nil)
                task.cancel()
                return
            }
            // A redirect is checked as the first request is, scheme and port included.
            if refusesLocal, let refusal = PrototypeNetwork.restrictedRefusal(for: request.url) {
                state.withLock { $0.refusal = refusal }
                completionHandler(nil)
                task.cancel()
                return
            }
            completionHandler(PrototypeNetwork.guarded(request))
        }

        /// The addresses the request's connections reached, which URLSession hands over just
        /// before the request ends, and so before its answer goes to the prototype. This only
        /// withholds an answer: what keeps the request itself from a local service is TLS
        /// (`restrictedRefusal(for:)`).
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            let local = refusesLocal && PrototypeNetwork.reachedLocalAddress(metrics)
            state.withLock { state in
                state.sawMetrics = true
                if local, state.refusal == nil { state.refusal = PrototypeNetwork.localRefusal }
            }
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            let http = response as? HTTPURLResponse
            let reject = state.withLock { state -> Bool in
                state.answer = http
                if state.rejectedRedirect || state.refusal != nil {
                    return true
                }
                if response.expectedContentLength > Int64(maxBytes) {
                    state.tooLarge = true
                    state.body.removeAll(keepingCapacity: false)
                    return true
                }
                return false
            }
            completionHandler(reject ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let cancel = state.withLock { state -> Bool in
                guard !state.tooLarge, !state.rejectedRedirect, state.refusal == nil else { return false }
                if data.count > maxBytes - state.body.count {
                    state.tooLarge = true
                    state.body.removeAll(keepingCapacity: false)
                    return true
                }
                state.body.append(data)
                return false
            }
            if cancel { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (report, answer) = state.withLock { state -> ((@MainActor @Sendable (NetworkResponse) -> Void)?, NetworkResponse) in
                let report = state.report
                state.report = nil
                var headers: [String: String] = [:]
                for (name, value) in state.answer?.allHeaderFields ?? [:] {
                    if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
                }
                // Where the connection went is known before the end; should it ever not be,
                // the answer is withheld rather than handed over unchecked.
                let refusal = refusesLocal ? state.refusal ?? (state.sawMetrics ? nil : PrototypeNetwork.localRefusal) : nil
                let local = refusal != nil
                var failure = error?.localizedDescription
                if let refusal {
                    failure = refusal
                } else if state.rejectedRedirect {
                    failure = "That is not a web address."
                } else if state.tooLarge {
                    failure = "The answer was too large."
                }
                let withheld = state.tooLarge || state.rejectedRedirect || local
                let response = NetworkResponse(
                    status: (state.rejectedRedirect || local) ? 0 : (state.answer?.statusCode ?? 0),
                    body: withheld ? Data() : state.body,
                    error: failure,
                    headers: headers
                )
                return (report, response)
            }
            guard let report else { return }
            Task { @MainActor in report(answer) }
        }
    }

    /// Sends a patch's request and reports the answer on the main actor. What is not an
    /// http(s) web address is answered at once, with nothing sent. Returns the in-flight
    /// task so callers can cancel it when restarting or closing a prototype.
    ///
    /// `reachesLocalNetwork` off (a shared prototype) refuses this device and others on its
    /// network, which a native request reaches with no same-origin rule to stop it: an
    /// address or name that is local is answered at once with `localRefusal`, and anything
    /// but https on port 443 with `secureOnly`, with nothing sent; a redirect to either is
    /// not followed. A public name that resolves to a local address reaches no further than
    /// a TLS hello (`restrictedRefusal(for:)`), and the answer, if any, is withheld once the
    /// address the connection reached is seen.
    @discardableResult
    @MainActor
    public static func send(
        _ request: NetworkRequest, userAgent: String? = nil, redirectsTo allows: @escaping @Sendable (URL?) -> Bool = { _ in true },
        reachesLocalNetwork: Bool = true,
        report: @escaping @MainActor @Sendable (NetworkResponse) -> Void
    ) -> URLSessionDataTask? {
        send(
            request, session: session, maxBytes: largestAnswer, userAgent: userAgent, redirectsTo: allows,
            reachesLocalNetwork: reachesLocalNetwork, report: report
        )
    }

    /// What the app calls itself to services that ask (Poly Haven's terms do).
    public static let appUserAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "Tango/" + (version ?? "dev") + " (+https://github.com/heyadam/tango)"
    }()

    @discardableResult
    @MainActor
    static func send(
        _ request: NetworkRequest, session: URLSession, maxBytes: Int, userAgent: String? = nil,
        redirectsTo allows: @escaping @Sendable (URL?) -> Bool = { _ in true },
        reachesLocalNetwork: Bool = true, checksDestination: Bool = true,
        report: @escaping @MainActor @Sendable (NetworkResponse) -> Void
    ) -> URLSessionDataTask? {
        guard let url = URL(string: request.url), isAllowedURL(url) else {
            report(NetworkResponse(status: 0, error: "That is not a web address."))
            return nil
        }
        // `checksDestination` off is for tests only: it stands for a public name that
        // resolves to a local address, which only TLS and the connection's check catch.
        if !reachesLocalNetwork, let refusal = restrictedRefusal(for: url, checksDestination: checksDestination) {
            report(NetworkResponse(status: 0, error: refusal))
            return nil
        }
        let task = session.dataTask(with: urlRequest(for: request, url: url, userAgent: userAgent))
        task.delegate = Transfer(maxBytes: maxBytes, allows: allows, refusesLocal: !reachesLocalNetwork, report: report)
        task.resume()
        return task
    }
}
