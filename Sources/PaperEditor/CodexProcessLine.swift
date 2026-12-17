import Foundation

/// A line the Codex app server is spoken to over: the `codex app-server` program
/// (`CodexProcessLine`), or a fake one in tests. Messages are JSON objects, one per line.
protocol CodexLine: AnyObject {
    var onLine: (([String: Any]) -> Void)? { get set }
    /// Called once when the line has closed: the program's exit code and the last of what it
    /// wrote to standard error.
    var onClose: ((_ status: Int32, _ errors: String) -> Void)? { get set }
    /// Starts the other end, working in `folder`.
    func open(in folder: URL) async throws
    func send(_ object: [String: Any])
    func stop()
}

/// `codex app-server`, run as a program over its pipes.
final class CodexProcessLine: CodexLine {
    /// What to run: found when the line opens, so a test can run a script in Codex's place.
    typealias Program = (_ folder: URL) async throws -> (executable: URL, arguments: [String], environment: [String: String]?)
    private let process = JSONLineProcess()
    private let program: Program

    init(program: @escaping Program = CodexProcessLine.codex) {
        self.program = program
    }

    var onLine: (([String: Any]) -> Void)? {
        get { process.onLine }
        set { process.onLine = newValue }
    }

    var onClose: ((Int32, String) -> Void)? {
        get { process.onClose }
        set { process.onClose = newValue }
    }

    func send(_ object: [String: Any]) {
        process.send(object)
    }

    func stop() {
        process.stop()
    }

    func open(in folder: URL) async throws {
        let found = try await program(folder)
        try process.launch(found.executable, arguments: found.arguments, in: folder, environment: found.environment)
    }

    /// The Codex installed on this Mac, with its own tools and the person's MCP servers off.
    static func codex(in folder: URL) async throws -> (executable: URL, arguments: [String], environment: [String: String]?) {
        guard let codex = await ProcessTransport.findProgram("codex") else {
            throw AssistantSetupError(message: "Codex was not found on this Mac. Install it (`npm install -g @openai/codex` or `brew install codex`), then try again.")
        }
        let environment = ProcessTransport.programEnvironment(codex, node: try? await ProcessTransport.findNode())
        return try await launching(codex, in: folder, environment: environment)
    }

    /// How `codex` is started for a chat in `folder`.
    static func launching(_ codex: URL, in folder: URL, environment: [String: String]) async throws -> (executable: URL, arguments: [String], environment: [String: String]?) {
        // The MCP servers in the person's Codex settings would be tools the model could call,
        // with nobody asked: each is turned off by name, which only a listing says. Without a
        // listing that can be read, Codex is not started at all.
        guard let listed = await output(of: codex, ["mcp", "list", "--json"], in: folder, environment: environment) else {
            throw AssistantSetupError(message: CodexConfinement.serversNotOff("`codex mcp list --json` failed or did not answer within \(Int(CodexConfinement.listTimeout)) seconds"))
        }
        return (codex, CodexConfinement.arguments(turningOff: try CodexConfinement.serverSettings(inList: listed)), environment)
    }

    /// All a program prints, through a file: the listing is tens of kilobytes, more than
    /// `ProcessTransport.run` keeps. Nil when it could not start, failed or took too long.
    nonisolated static func output(of program: URL, _ arguments: [String], in folder: URL, environment: [String: String]) async -> String? {
        let file = folder.appendingPathComponent(".output-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: file.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: file)
        else { return nil }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
        }
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let finished: Bool = await withCheckedContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + CodexConfinement.listTimeout) {
                if process.isRunning { ProcessTransport.end(process, grace: 1) }
            }
        }
        return finished ? (try? String(contentsOf: file, encoding: .utf8)) : nil
    }
}
