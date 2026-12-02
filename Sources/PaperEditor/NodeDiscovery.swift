import Foundation

/// A Node.js version, as `node --version` prints it (`v20.18.1`) or a version manager names
/// its folder. A prerelease or build suffix is dropped: `v22.0.0-rc.1` reads as 22.0.0.
struct NodeVersion: Comparable, CustomStringConvertible, Sendable {
    var major: Int
    var minor: Int
    var patch: Int

    init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init?(_ text: String) {
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.first == "v" || trimmed.first == "V" { trimmed = trimmed.dropFirst() }
        guard let core = trimmed.split(maxSplits: 1, whereSeparator: { $0 == "-" || $0 == "+" }).first else { return nil }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        while numbers.count < 3 { numbers.append(0) }
        self.init(numbers[0], numbers[1], numbers[2])
    }

    static func < (a: NodeVersion, b: NodeVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    var description: String { "v\(major).\(minor).\(patch)" }

    /// The oldest Node the assistant's packages run on: the Agent SDK's `engines` in
    /// `Assistant/package-lock.json`.
    static let minimum = NodeVersion(18, 14, 0)
}

/// Finding a Node new enough for the assistant. An app started from the Finder does not have
/// the shell's PATH, so Node is looked for on the PATH this process has, then where the
/// person's login shell says, then where installers and version managers put it.
extension ProcessTransport {
    /// Cached Node binary from a recent lookup (short TTL so concurrent/burst launches skip
    /// repeated login-shell probes while Node upgrades via nvm/Homebrew are picked up without
    /// relaunching the app).
    private static var cachedNode: (url: URL, checkedAt: TimeInterval)?
    static var nodeCacheTTL: TimeInterval = 60

    static func clearNodeCache() { cachedNode = nil }

    /// Looks on the PATH this process has. An app started from the Finder does not have
    /// the shell's PATH, so then a login shell is asked where Node is, and last the usual places.
    /// A Node older than `NodeVersion.minimum` is passed over; if that is all there is, the
    /// error says to update it.
    static func findNode() async throws -> URL {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cachedNode,
           now - cached.checkedAt < nodeCacheTTL,
           FileManager.default.isExecutableFile(atPath: cached.url.path) {
            return cached.url
        }
        let environment = ProcessInfo.processInfo.environment
        var search = NodeSearch()
        // Started from a shell, the PATH is already the shell's.
        if let found = await search.first(in: pathCandidates(environment["PATH"])) {
            let url = URL(fileURLWithPath: found)
            cachedNode = (url, now)
            return url
        }
        // An interactive shell started under a terminal tries to take the terminal over and
        // is stopped for it, for good. So it is only asked when there is no terminal.
        let terminal = open("/dev/tty", O_RDONLY | O_NOCTTY)
        if terminal >= 0 { close(terminal) }
        if terminal < 0 {
            for shell in loginShells(environment["SHELL"]) {
                guard let output = try? await run(URL(fileURLWithPath: shell), ["-lic", "command -v node"], in: nil, environment: nil, timeout: shellTimeout)
                else { continue }
                let paths = shellCandidates(output)
                guard !paths.isEmpty else { continue }
                if let found = await search.first(in: paths) {
                    let url = URL(fileURLWithPath: found)
                    cachedNode = (url, now)
                    return url
                }
                break
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fallbacks = fallbackCandidates(home: home) { folder in
            (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        }
        if let found = await search.first(in: fallbacks) {
            let url = URL(fileURLWithPath: found)
            cachedNode = (url, now)
            return url
        }
        throw AssistantSetupError(message: search.problem)
    }

    /// `node` in each folder of a PATH, in order.
    static func pathCandidates(_ path: String?) -> [String] {
        (path ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/node" }
    }

    /// The shells to ask: the person's own (`$SHELL`), then zsh and bash, each once.
    static func loginShells(_ shell: String?) -> [String] {
        var shells: [String] = []
        if let shell, shell.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: shell) { shells.append(shell) }
        for fallback in ["/bin/zsh", "/bin/bash"] where !shells.contains(fallback) { shells.append(fallback) }
        return shells
    }

    /// The paths a login shell printed for `command -v node`, last first: a profile may print
    /// other things before it.
    static func shellCandidates(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).reversed()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") }
    }

    /// Where installers and version managers put Node, most likely first: Homebrew and the
    /// nodejs.org installer, Volta, mise, asdf, nodenv and fnm's shims or default, then every
    /// version nvm and fnm hold, newest first. `listing` gives a folder's entries.
    static func fallbackCandidates(home: URL, listing: (URL) -> [String]) -> [String] {
        func inHome(_ path: String) -> String { home.appendingPathComponent(path).path }
        let fnmRoots = [".local/share/fnm", "Library/Application Support/fnm", ".fnm"].map { home.appendingPathComponent($0) }
        var candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        candidates += [
            ".volta/bin/node",
            ".local/share/mise/shims/node",
            ".asdf/shims/node",
            ".nodenv/shims/node",
        ].map(inHome)
        candidates += fnmRoots.map { $0.appendingPathComponent("aliases/default/bin/node").path }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        candidates += newestFirst(listing(nvm)).map { nvm.appendingPathComponent("\($0)/bin/node").path }
        for root in fnmRoots {
            let versions = root.appendingPathComponent("node-versions")
            candidates += newestFirst(listing(versions)).map { versions.appendingPathComponent("\($0)/installation/bin/node").path }
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    /// Version folders (`v20.18.1`) newest first, by number: `v9` is older than `v22`, and
    /// `v20.9.0` older than `v20.18.0`. Folders that are not versions are left out.
    static func newestFirst(_ names: [String]) -> [String] {
        names.compactMap { name in NodeVersion(name).map { (name, $0) } }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    /// What `node --version` says, or nil when it is not a Node that runs.
    static func nodeVersion(at path: String) async -> NodeVersion? {
        guard let output = try? await run(URL(fileURLWithPath: path), ["--version"], in: nil, environment: nil, timeout: versionTimeout)
        else { return nil }
        return output.split(whereSeparator: \.isNewline).lazy.compactMap { NodeVersion(String($0)) }.first
    }

    /// How long `node --version` has: a version manager's shim may install before it answers.
    static let versionTimeout: TimeInterval = 10

    /// The candidates tried so far, and the ones too old to use.
    struct NodeSearch {
        private var tried = Set<String>()
        private(set) var tooOld: [(path: String, version: NodeVersion)] = []
        var isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
        var version: (String) async -> NodeVersion? = { await ProcessTransport.nodeVersion(at: $0) }

        /// The first of `paths` not tried before that is a Node at least `NodeVersion.minimum`.
        mutating func first(in paths: [String]) async -> String? {
            for path in paths where tried.insert(path).inserted && isExecutable(path) {
                guard let found = await version(path) else { continue }
                if found >= NodeVersion.minimum { return path }
                tooOld.append((path, found))
            }
            return nil
        }

        /// What to tell the person when nothing was found.
        var problem: String {
            guard let newest = tooOld.max(by: { $0.version < $1.version }) else {
                return "The assistant needs Node.js, which was not found. Install it from nodejs.org or with `brew install node`, then try again."
            }
            return "The assistant needs Node.js \(NodeVersion.minimum) or later, and the newest found is \(newest.version) at \(newest.path). Update it from nodejs.org or with `brew upgrade node`, then try again."
        }
    }
}
