import Foundation
import PaperModel

/// A read-only subscription. Every file in a download is pinned to the same commit.
/// GitHub credentials belong to a subscription in Keychain, never to the library.
nonisolated struct GitHubLibrary: Codable, Hashable, Sendable {
    let repository: String
    let branch: String
    let path: String

    typealias Problem = DesignSystem.Problem
    typealias Read = @Sendable (URLRequest, Int) async throws -> Data
    static let vault = KeychainVault(service: "com.tango.design-systems", label: "Tango GitHub library")

    init(repository: String, branch: String, path: String) throws {
        func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
        var repo = clean(repository)
        if repo.hasPrefix("https://github.com/") { repo.removeFirst("https://github.com/".count) }
        if repo.hasSuffix("/") { repo.removeLast() }
        if repo.hasSuffix(".git") { repo.removeLast(4) }
        let ref = clean(branch), folder = clean(path)
        func valid(_ value: String) -> Bool {
            value.components(separatedBy: "/").allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("\0")
            }
        }
        guard valid(repo), repo.components(separatedBy: "/").count == 2,
              repo.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_./".contains($0)) }),
              valid(ref), valid(folder), folder.hasSuffix(".tangolibrary") else {
            throw Problem.invalid("Enter a GitHub owner/repository, branch and a relative path ending in .tangolibrary.")
        }
        self.repository = repo
        self.branch = ref
        self.path = folder
    }

    /// GitHub folder links omit the boundary between a branch and its path.
    /// Honor an explicitly entered branch with slashes. Keep both fields editable.
    static func folderLink(_ text: String, branch: String) -> Self? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.host == "github.com", url.user == nil, url.password == nil else { return nil }
        let parts = url.pathComponents.dropFirst().map { $0 }
        guard parts.count >= 5, parts[2] == "tree" else { return nil }
        let tail = parts.dropFirst(3).joined(separator: "/")
        let ref = !branch.isEmpty && tail.hasPrefix(branch + "/") ? branch : parts[3]
        return try? Self(repository: parts[0] + "/" + parts[1], branch: ref,
                         path: String(tail.dropFirst(ref.count + 1)))
    }

    private func request(_ url: URL, token: String?, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Tango-Design-Systems", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return request
    }

    /// An unchanged branch costs one request. Local edits and prototype updates are separate.
    func fetch(after previous: String?, token: String?, read: Read = Self.download) async throws -> (String, DocumentPackage)? {
        let api = URL(string: "https://api.github.com/repos/")!.appending(path: repository)
        let ref = api.appending(path: "git/ref/heads/" + branch)
        struct Ref: Decodable {
            struct Commit: Decodable { let sha: String }
            let object: Commit
        }
        let head = try await read(request(ref, token: token, accept: "application/vnd.github+json"), 64 * 1024)
        let sha = try JSONDecoder().decode(Ref.self, from: head).object.sha
        guard sha.count == 40, sha.allSatisfy(\.isHexDigit) else { throw Problem.invalid("Invalid GitHub revision.") }
        if sha == previous { return nil }
        func file(_ name: String, limit: Int) async throws -> Data {
            let url: URL
            if token != nil {
                url = api.appending(path: "contents/" + path + "/" + name).appending(queryItems: [URLQueryItem(name: "ref", value: sha)])
            } else {
                url = URL(string: "https://raw.githubusercontent.com/")!.appending(path: repository + "/" + sha + "/" + path + "/" + name)
            }
            let data = try await read(request(url, token: token, accept: "application/vnd.github.raw+json"), limit)
            guard data.count <= limit else { throw Problem.invalid("Design system exceeds the download limit.") }
            return data
        }
        let manifest = try await file("library.json", limit: 2 * 1024 * 1024)
        let index = try DesignSystem.Manifest.read(manifest)
        var remaining = DesignSystem.maximumBytes - manifest.count
        var files = ["library.json": FileWrapper(regularFileWithContents: manifest)]
        var components: [String: FileWrapper] = [:], assets: [String: FileWrapper] = [:]
        for name in index.paths {
            try Task.checkCancellation()
            let bytes = try await file(name, limit: remaining)
            remaining -= bytes.count
            let wrapper = FileWrapper(regularFileWithContents: bytes)
            if name.hasPrefix("assets/") { assets[String(name.dropFirst(7))] = wrapper }
            else if name.hasPrefix("components/") { components[String(name.dropFirst(11))] = wrapper }
            else { files[name] = wrapper }
        }
        files["components"] = FileWrapper(directoryWithFileWrappers: components)
        files["assets"] = FileWrapper(directoryWithFileWrappers: assets)
        return (sha, try DocumentPackage(library: FileWrapper(directoryWithFileWrappers: files)))
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private static func download(_ request: URLRequest, limit: Int) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw Problem.invalid("GitHub returned \(status) for \(request.url?.lastPathComponent ?? "the library"). Check access, branch and package path.")
        }
        guard response.expectedContentLength <= limit else { throw Problem.invalid("Library download is too large.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw Problem.invalid("Library download is too large.") }
            data.append(byte)
        }
        return data
    }
}
