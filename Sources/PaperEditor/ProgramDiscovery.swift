import Foundation

/// Finding the agent programs a person installed themselves: Codex (`codex`) and Antigravity
/// (`agy`). As with Node, an app started from the Finder does not have the shell's PATH, so
/// each is looked for on the PATH this process has, then where the person's login shell says,
/// then where their installers put them.
extension ProcessTransport {
    private static var cachedPrograms: [String: (url: URL, checkedAt: TimeInterval)] = [:]

    /// The program called `name`, or nil when it is not installed.
    static func findProgram(_ name: String) async -> URL? {
        let now = ProcessInfo.processInfo.systemUptime
        let files = FileManager.default
        if let cached = cachedPrograms[name], now - cached.checkedAt < nodeCacheTTL, files.isExecutableFile(atPath: cached.url.path) {
            return cached.url
        }
        let environment = ProcessInfo.processInfo.environment
        func keep(_ path: String) -> URL {
            let url = URL(fileURLWithPath: path)
            cachedPrograms[name] = (url, now)
            return url
        }
        if let found = pathCandidates(environment["PATH"], program: name).first(where: files.isExecutableFile) { return keep(found) }
        // As for Node: a login shell is only asked when there is no terminal to take over.
        let terminal = open("/dev/tty", O_RDONLY | O_NOCTTY)
        if terminal >= 0 { close(terminal) }
        if terminal < 0 {
            for shell in loginShells(environment["SHELL"]) {
                guard let output = try? await run(
                    URL(fileURLWithPath: shell), ["-lic", "command -v \(shellQuoted(name))"], in: nil, environment: nil, timeout: shellTimeout
                ) else { continue }
                if let found = shellCandidates(output).first(where: files.isExecutableFile) { return keep(found) }
                break
            }
        }
        let fallbacks = programCandidates(name, home: files.homeDirectoryForCurrentUser) { folder in
            (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        }
        return fallbacks.first(where: files.isExecutableFile).map(keep)
    }

    /// `name` in each folder of a PATH, in order.
    static func pathCandidates(_ path: String?, program name: String) -> [String] {
        (path ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/\(name)" }
    }

    /// Where installers put a program: its own installer and Homebrew, then wherever npm's
    /// global packages go under each way of installing Node (newest nvm version first).
    static func programCandidates(_ name: String, home: URL, listing: (URL) -> [String]) -> [String] {
        var candidates = [
            home.appendingPathComponent(".local/bin/\(name)").path,
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
        ]
        // OpenCode's own installer puts it in a folder of its own.
        candidates += [".opencode/bin", ".volta/bin",".bun/bin", ".npm-global/bin", ".local/share/mise/shims", ".asdf/shims"]
            .map { home.appendingPathComponent("\($0)/\(name)").path }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        candidates += newestFirst(listing(nvm)).map { nvm.appendingPathComponent("\($0)/bin/\(name)").path }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    /// The environment a found program is started with: its own folder on the PATH, and
    /// Node's when there is one, since a program installed with npm is a script Node runs.
    static func programEnvironment(_ program: URL, node: URL?) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let folders = [program.deletingLastPathComponent().path] + (node.map { [$0.deletingLastPathComponent().path] } ?? [])
        environment["PATH"] = (folders + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        return environment
    }

    /// A folder of its own for one chat with an agent program, empty, so the program's own
    /// file tools have nothing of the person's to work in. Removed when the chat's line closes.
    static func chatFolder() throws -> URL {
        let folder = directory.deletingLastPathComponent().appendingPathComponent("Chats/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
