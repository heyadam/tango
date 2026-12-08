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
        let method = methods.contains(normalized) && !request.method.contains(where: \.isNewline) ? normalized : "GET"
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
        }

        private let state: Mutex<State>
        private let maxBytes: Int
        /// Where a redirect may go: any web address, or (a service's request) only its hosts.
        private let allows: @Sendable (URL?) -> Bool

        init(maxBytes: Int, allows: @escaping @Sendable (URL?) -> Bool, report: @escaping @MainActor @Sendable (NetworkResponse) -> Void) {
            self.maxBytes = maxBytes
            self.allows = allows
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
            completionHandler(PrototypeNetwork.guarded(request))
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            let http = response as? HTTPURLResponse
            let reject = state.withLock { state -> Bool in
                state.answer = http
                if state.rejectedRedirect {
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
                guard !state.tooLarge, !state.rejectedRedirect else { return false }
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
                var failure = error?.localizedDescription
                if state.rejectedRedirect {
                    failure = "That is not a web address."
                } else if state.tooLarge {
                    failure = "The answer was too large."
                }
                let response = NetworkResponse(
                    status: state.rejectedRedirect ? 0 : (state.answer?.statusCode ?? 0),
                    body: (state.tooLarge || state.rejectedRedirect) ? Data() : state.body,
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
    @discardableResult
    @MainActor
    public static func send(
        _ request: NetworkRequest, userAgent: String? = nil, redirectsTo allows: @escaping @Sendable (URL?) -> Bool = { _ in true },
        report: @escaping @MainActor @Sendable (NetworkResponse) -> Void
    ) -> URLSessionDataTask? {
        send(request, session: session, maxBytes: largestAnswer, userAgent: userAgent, redirectsTo: allows, report: report)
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
        report: @escaping @MainActor @Sendable (NetworkResponse) -> Void
    ) -> URLSessionDataTask? {
        guard let url = URL(string: request.url), isAllowedURL(url) else {
            report(NetworkResponse(status: 0, error: "That is not a web address."))
            return nil
        }
        let task = session.dataTask(with: urlRequest(for: request, url: url, userAgent: userAgent))
        task.delegate = Transfer(maxBytes: maxBytes, allows: allows, report: report)
        task.resume()
        return task
    }
}
