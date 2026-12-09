import Foundation
import Synchronization

/// A prototype shared on the web: a page's "Open in tango" is
/// `tango://open?url=<https link to a .tangoz>`. The player asks the person before it
/// downloads anything, then downloads it with no cookies and nothing kept, over https only,
/// up to `mostBytes`, and keeps and plays it as it does a file opened from Files.
public nonisolated enum SharedPrototype {
    /// The most a shared prototype's download may be.
    public static let mostBytes = 256 << 20
    /// How long the download may take in all, and wait for any one piece.
    public static let timeout: TimeInterval = 120
    public static let requestTimeout: TimeInterval = 30

    /// The https link a `tango://open?url=…` link names, or nil for any other link or one
    /// that names no https place.
    public static func link(from url: URL) -> URL? {
        guard url.scheme?.lowercased() == "tango",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              // `tango://open?…` has `open` as its host; `tango:open?…` as its path.
              (parts.host?.lowercased() == "open" || (parts.host == nil && parts.path.lowercased() == "open")),
              let items = parts.queryItems,
              items.filter({ $0.name == "url" }).count == 1,
              let text = items.first(where: { $0.name == "url" })?.value,
              let target = URL(string: text)
        else { return nil }
        return isAllowed(target) ? target : nil
    }

    /// Whether a prototype may be downloaded from here (or a download redirected here):
    /// https, with a host, and no name and password in it.
    public static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty,
              url.user(percentEncoded: false) == nil, url.password(percentEncoded: false) == nil
        else { return false }
        return true
    }

    /// The name a downloaded prototype is kept under: the file's, without `.tangoz`, or the site's.
    public static func name(for url: URL) -> String {
        let file = url.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? ""
        if !file.isEmpty, file != "/" { return String(file.prefix(80)) }
        return url.host(percentEncoded: false) ?? "Shared Prototype"
    }

    public enum DownloadError: Error, Equatable, LocalizedError {
        case notAllowed
        case tooLarge
        /// The server answered with something other than success (a 404, a redirect elsewhere).
        case status(Int)
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .notAllowed: "tango opens shared prototypes only from secure (https) links."
            case .tooLarge: "This prototype is larger than \(SharedPrototype.mostBytes >> 20) MB."
            case let .status(code): "The prototype could not be downloaded (the server answered \(code))."
            case let .failed(reason): "The prototype could not be downloaded: \(reason)"
            }
        }
    }

    /// A session that keeps nothing: no cookies sent or stored, no cache, no credentials.
    public static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    /// Downloads a shared prototype's bytes. `configuration` is replaced in tests.
    public static func download(
        _ url: URL, configuration: URLSessionConfiguration = configuration(), mostBytes: Int = mostBytes
    ) async throws -> Data {
        guard isAllowed(url) else { throw DownloadError.notAllowed }
        let download = CappedDownload(mostBytes: mostBytes)
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                download.start(session.dataTask(with: request), continuation: continuation)
            }
        } onCancel: {
            download.cancel()
        }
    }
}

/// Collects one download's bytes and stops it the moment it would be too large, follows
/// redirects only to https, and finishes once.
private nonisolated final class CappedDownload: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var data = Data()
        var task: URLSessionDataTask?
        var continuation: CheckedContinuation<Data, Error>?
        var failure: SharedPrototype.DownloadError?
    }

    private let mostBytes: Int
    private let state = Mutex(State())

    init(mostBytes: Int) {
        self.mostBytes = mostBytes
    }

    func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Data, Error>) {
        state.withLock {
            $0.task = task
            $0.continuation = continuation
        }
        task.resume()
    }

    func cancel() {
        state.withLock { $0.task }?.cancel()
    }

    /// Ends the download with `result`, once; the task is cancelled if still going.
    private func finish(_ result: Result<Data, Error>) {
        let (continuation, task) = state.withLock { state in
            defer {
                state.continuation = nil
                state.data = Data()
            }
            return (state.continuation, state.task)
        }
        guard let continuation else { return }
        task?.cancel()
        continuation.resume(with: result)
    }

    private func fail(_ error: SharedPrototype.DownloadError) {
        state.withLock { $0.failure = $0.failure ?? error }
        finish(.failure(error))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let url = request.url, SharedPrototype.isAllowed(url) {
            completionHandler(request)
        } else {
            fail(.notAllowed)
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            fail(.status(http.statusCode))
            completionHandler(.cancel)
        } else if response.expectedContentLength > Int64(mostBytes) {
            fail(.tooLarge)
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let tooLarge = state.withLock { state -> Bool in
            guard state.continuation != nil else { return false }
            guard state.data.count + data.count <= mostBytes else { return true }
            state.data.append(data)
            return false
        }
        if tooLarge { fail(.tooLarge) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (data, failure) = state.withLock { ($0.data, $0.failure) }
        if let failure {
            finish(.failure(failure))
        } else if let error {
            if (error as? URLError)?.code == .cancelled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(SharedPrototype.DownloadError.failed(error.localizedDescription)))
            }
        } else {
            finish(.success(data))
        }
    }
}
