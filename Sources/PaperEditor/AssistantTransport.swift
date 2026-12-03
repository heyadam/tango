import AppKit
import CryptoKit
import Foundation

/// The line to whatever talks to the model: the Node program for Claude (`ProcessTransport`)
/// or the app itself for everyone else (`ChatTransport`). Messages are JSON objects; see
/// `Assistant/sidecar.mjs` for the ones that exist.
public protocol AssistantTransport: AnyObject {
    /// Called on the main actor for each message that arrives.
    var onMessage: (([String: Any]) -> Void)? { get set }
    /// Called once when the line closes, with what went wrong if anything did.
    var onClose: ((String?) -> Void)? { get set }
    /// Gets the other end running. `progress` reports slow steps, such as a first-time install.
    func start(progress: @escaping (String) -> Void) async throws
    func send(_ message: [String: Any])
    func stop()
    /// Has the model read the instructions before the first message, so a server that keeps
    /// what it read (oMLX) answers that message sooner. Only a line to a server on this Mac
    /// does; the task it gives can be cancelled to give the request up.
    func warm(systemPrompt: String, agents: Bool, questions: Bool) -> Task<Void, Never>?
}

extension AssistantTransport {
    public func warm(systemPrompt: String, agents: Bool, questions: Bool) -> Task<Void, Never>? { nil }
}

public struct AssistantSetupError: Error, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// Runs the assistant's Node program. Its files ship inside the app and are installed,
/// with their dependencies, in Application Support the first time they are needed.
public final class ProcessTransport: AssistantTransport {
    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private let errors = LineBuffer()
    private var stoppedOnPurpose = false
    /// A Claude API key to answer on, in place of this Mac's Claude login.
    private let apiKey: String?
    private let needsKey: Bool

    /// With `needsKey` the line only opens with a key: the person chose to answer on one.
    public init(apiKey: String? = nil, needsKey: Bool = false) {
        self.apiKey = apiKey
        self.needsKey = needsKey
    }

    /// Where the assistant's program is installed.
    public static var directory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Tango/Assistant", isDirectory: true)
    }

    /// The Claude Code program that came with the Agent SDK, used for signing in.
    public static var claudeExecutable: URL? { claudeExecutable(in: directory) }

    static func claudeExecutable(in directory: URL) -> URL? {
        let modules = directory.appendingPathComponent("node_modules/@anthropic-ai")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: modules.path)) ?? []
        for name in names where name.hasPrefix("claude-agent-sdk-darwin") {
            let candidate = modules.appendingPathComponent(name).appendingPathComponent("claude")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Discovers and caches the Node binary in the background when the Assistant opens in
    /// Claude Account mode, so the first message does not pay shell-discovery latency.
    private static var prewarmed = false
    public static func prewarmSetup() {
        guard !prewarmed, !AssistantSettings.claudeUsesKey() else { return }
        prewarmed = true
        Task { _ = try? await findNode() }
    }

    public func start(progress: @escaping (String) -> Void) async throws {
        if needsKey, apiKey == nil {
            throw AssistantSetupError(message: "Add a Claude API key in Settings (Command-comma), or choose to use this Mac's Claude login there. Then send your message again.")
        }
        let node = try await Self.findNode()
        let directory = Self.directory
        try await Self.install(into: directory, node: node, progress: progress)
        // Stopped while Node was being found or installed: do not start what nobody will talk to.
        guard !stoppedOnPurpose else { throw CancellationError() }
        try launch(node, arguments: ["sidecar.mjs"], in: directory, environment: Self.environment(node: node))
    }

    /// Starts the program and wires its three pipes. Separate from `start` so tests can run
    /// a small shell script in place of Node and the sidecar.
    func launch(_ executable: URL, arguments: [String], in directory: URL?, environment: [String: String]?) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let environment { process.environment = environment }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        // The line closes once the program has exited and everything it wrote has been read,
        // so its last messages (an error, `done`) are never lost to the exit.
        let ending = Ending(grace: Self.drainGrace) { [weak self] status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.closed(status: status) }
            }
        }
        let lines = LineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // The end of the pipe: a handler left in place is called again at once, forever.
                handle.readabilityHandler = nil
                ending.end()
                return
            }
            let complete = lines.append(data)
            guard !complete.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for line in complete {
                        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                        self?.onMessage?(object)
                    }
                }
            }
        }
        let errors = self.errors
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { errors.keep(data) }
        }
        process.terminationHandler = { finished in ending.exit(finished.terminationStatus) }
        // Writing to a helper that has just died must be an error, not the end of the app.
        signal(SIGPIPE, SIG_IGN)
        do {
            try process.run()
        } catch {
            Self.clearNodeCache()
            throw error
        }
        Self.track(process)
        self.process = process
        self.stdout = stdout
        self.stderr = stderr
        input = stdin.fileHandleForWriting
    }

    private var stdout: Pipe?
    private var stderr: Pipe?

    private func closed(status: Int32) {
        stdout?.fileHandleForReading.readabilityHandler = nil
        stderr?.fileHandleForReading.readabilityHandler = nil
        stdout = nil
        stderr = nil
        let detail = errors.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let failed = status != 0 && !stoppedOnPurpose
        if let process { Self.running.removeAll { $0 === process } }
        process = nil
        input = nil
        onClose?(failed ? (detail.isEmpty ? "The agent stopped (code \(status))." : detail) : nil)
    }

    /// How long after the program exits its output may still be arriving.
    static let drainGrace: TimeInterval = 2
    /// How long a program asked to stop has before it is killed.
    static let stopGrace: TimeInterval = 3

    /// What goes down the line for a message: `start` takes the assistant's tools along
    /// (`ChatRequest.sidecarTools`, the schemas outside agents are given, so the Node program
    /// has none of its own to drift), and the key, when there is one.
    static func outgoing(_ message: [String: Any], apiKey: String?) -> [String: Any] {
        guard message["type"] as? String == "start" else { return message }
        var start = message
        start["tools"] = ChatRequest.sidecarTools(
            agents: message["agents"] as? Bool ?? false, questions: message["questions"] as? Bool ?? false
        )
        if let apiKey { start["apiKey"] = apiKey }
        return start
    }

    /// Writes go out one at a time, off the main thread: a message with pictures is megabytes,
    /// and a pipe the other end is slow to read would otherwise stop the app.
    private let writer = DispatchQueue(label: "tango.assistant.stdin")

    public func send(_ message: [String: Any]) {
        guard let input, process?.isRunning == true,
              var data = try? JSONSerialization.data(withJSONObject: Self.outgoing(message, apiKey: apiKey))
        else { return }
        data.append(0x0A)
        writer.async { try? input.write(contentsOf: data) }
    }

    public func stop() {
        stoppedOnPurpose = true
        if let input {
            // After whatever is still being written.
            writer.async { try? input.close() }
        }
        if let process { Self.end(process, grace: Self.stopGrace) }
        input = nil
    }

    isolated deinit {
        stoppedOnPurpose = true
        stdout?.fileHandleForReading.readabilityHandler = nil
        stderr?.fileHandleForReading.readabilityHandler = nil
        if let input { writer.async { try? input.close() } }
        if let process { Self.end(process, grace: Self.stopGrace) }
    }

    /// Asks a program to stop and kills it if it has not after `grace` seconds: an
    /// interactive shell ignores SIGTERM, and a Node stuck in a loop never gets to it.
    /// A program started by `Process` leads a process group of its own, and the signals go
    /// to the whole group: the Claude program Node starts goes with it.
    nonisolated static func end(_ process: Process, grace: TimeInterval) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        guard pid > 0 else { return }
        // Who is in the group now, each known by when it started: after the grace, only
        // those still the same programs are killed, also when the leader has exited (a child
        // that ignores SIGTERM) and its number may be someone else's.
        let members = groupMembers(of: pid)
        signalGroup(of: pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            killSurvivors(members)
        }
    }

    /// A program in a process group, and when it started: together they say it is still
    /// the same program, which its number alone does not.
    struct GroupMember: Hashable, Sendable {
        let pid: pid_t
        let started: UInt64
    }

    /// The programs in the group `pgid` leads, the leader among them.
    nonisolated static func groupMembers(of pgid: pid_t) -> [GroupMember] {
        let capacity = 256
        var pids = [pid_t](repeating: 0, count: capacity)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pgid), buffer.baseAddress, Int32(buffer.count))
        }
        let count = max(0, Int(bytes) / MemoryLayout<pid_t>.size)
        var found = pids.prefix(count).filter { $0 > 0 }
        if !found.contains(pgid) { found.append(pgid) }
        return found.compactMap { pid in startTime(of: pid).map { GroupMember(pid: pid, started: $0) } }
    }

    /// When `pid` started, in microseconds, or nil when there is no such program.
    nonisolated static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
    }

    /// SIGKILL to each of `members` still running as the program it was.
    nonisolated static func killSurvivors(_ members: [GroupMember]) {
        for member in members where startTime(of: member.pid) == member.started {
            kill(member.pid, SIGKILL)
        }
    }

    /// Sends `signal` to the group `pid` leads, or to `pid` alone if it leads none.
    nonisolated static func signalGroup(of pid: pid_t, _ signal: Int32) {
        if getpgid(pid) == pid || getpgid(pid) == -1 {
            if kill(-pid, signal) == 0 { return }
        }
        kill(pid, signal)
    }

    /// The assistant programs running now, so quitting the app ends them. Kept as the
    /// processes, not their numbers: one that has exited is let go of (`closed`), and one is
    /// only signalled while `Process` says it is still the program it started, so a number
    /// macOS has given to another program since is never hit.
    private static var running: [Process] = []
    private static var quitObserver: NSObjectProtocol?

    private static func track(_ process: Process) {
        running.removeAll { !$0.isRunning }
        running.append(process)
        guard quitObserver == nil else { return }
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated { endAll() }
        }
    }

    /// Ends every assistant program, now: asked to stop, then killed after a moment.
    /// For quitting, when nothing after this runs.
    static func endAll(grace: TimeInterval = 0.5) {
        let live = running.filter(\.isRunning)
        running = []
        guard !live.isEmpty else { return }
        let members = live.flatMap { groupMembers(of: $0.processIdentifier) }
        for process in live { signalGroup(of: process.processIdentifier, SIGTERM) }
        let deadline = Date().addingTimeInterval(grace)
        while Date() < deadline, members.contains(where: { startTime(of: $0.pid) == $0.started }) { usleep(20_000) }
        killSurvivors(members)
    }

    /// The Terminal script that signs in to Claude with the program at `claude`. The path is
    /// single-quoted, so a folder with a quote, a dollar sign or a backtick runs nothing.
    static func signInScript(claude: URL) -> String {
        "#!/bin/zsh\nclear\n\(shellQuoted(claude.path)) auth login\necho\necho \"You can close this window and go back to tango.\"\n"
    }

    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Setting up

    private static func environment(node: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let bin = node.deletingLastPathComponent().path
        environment["PATH"] = bin + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        return environment
    }

    /// How long a login shell has to say where Node is: a slow or broken profile must not
    /// leave the assistant waiting for ever.
    static let shellTimeout: TimeInterval = 10

    /// Installs in progress, by folder. Two chats (or two windows) starting at once share
    /// one `npm ci` rather than running two in the same folder, which corrupts it.
    private static var installs: [String: SharedRun] = [:]

    /// One piece of setup that several callers wait on, each told what it says.
    final class SharedRun {
        private(set) var said: String?
        private var listeners: [(String) -> Void] = []
        var task: Task<Void, Error>?

        func listen(_ progress: @escaping (String) -> Void) {
            if let said { progress(said) }
            listeners.append(progress)
        }

        func say(_ message: String) {
            said = message
            for listener in listeners { listener(message) }
        }
    }

    /// Runs `work` for `key`, or waits for the run of it already under way.
    static func coalesced(
        _ key: String, progress: @escaping (String) -> Void,
        work: @escaping @MainActor (_ progress: @escaping (String) -> Void) async throws -> Void
    ) async throws {
        if let running = installs[key], let task = running.task {
            running.listen(progress)
            return try await task.value
        }
        let run = SharedRun()
        run.listen(progress)
        run.task = Task { try await work { [weak run] message in run?.say(message) } }
        installs[key] = run
        defer { if installs[key] === run { installs[key] = nil } }
        try await run.task!.value
    }

    /// Copies the program out of the app and installs what it depends on, when either is
    /// missing or the app brought a newer version. Callers at the same time share one install.
    static func install(into directory: URL, node: URL, progress: @escaping (String) -> Void) async throws {
        try await coalesced(directory.standardizedFileURL.path, progress: progress) { progress in
            try await installNow(into: directory, node: node, progress: progress)
        }
    }

    private static func installNow(into directory: URL, node: URL, progress: @escaping (String) -> Void) async throws {
        guard let source = Bundle.module.url(forResource: "Assistant", withExtension: nil) else {
            throw AssistantSetupError(message: "The assistant's files are missing from the app.")
        }
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // The lockfile pins every package and its hash, so each Mac installs exactly what
        // was tested and nothing published later.
        for name in ["package.json", "package-lock.json", "sidecar.mjs"] {
            let fresh = try Data(contentsOf: source.appendingPathComponent(name))
            let target = directory.appendingPathComponent(name)
            if (try? Data(contentsOf: target)) != fresh { try fresh.write(to: target, options: .atomic) }
        }
        // What was installed is known only once `npm ci` has finished: a marker written then
        // says for which package files. An install cut short, or one that failed, leaves none
        // (or an old one), so the next start installs again.
        let marker = directory.appendingPathComponent(installedMarker)
        let wanted = try installStamp(in: directory)
        guard needsInstall(in: directory) else { return }
        try? files.removeItem(at: marker)
        progress("Setting up the agent. This takes a minute the first time.")
        let npm = node.deletingLastPathComponent().appendingPathComponent("npm")
        guard files.isExecutableFile(atPath: npm.path) else {
            throw AssistantSetupError(message: "npm was not found next to Node at \(node.path).")
        }
        do {
            _ = try await run(
                npm, ["ci", "--no-audit", "--no-fund"], in: directory, environment: environment(node: node), timeout: installTimeout
            )
        } catch {
            throw AssistantSetupError(message: "Could not install the agent: \(error.localizedDescription)")
        }
        try wanted.write(to: marker, atomically: true, encoding: .utf8)
    }

    /// The file whose contents say which package files the installed dependencies are for.
    static let installedMarker = ".installed"
    /// How long `npm ci` may take before it is given up on.
    static let installTimeout: TimeInterval = 600

    /// Whether `directory` lacks a finished install of the package files it holds.
    static func needsInstall(in directory: URL) -> Bool {
        let files = FileManager.default
        guard let wanted = try? installStamp(in: directory),
              (try? String(contentsOf: directory.appendingPathComponent(installedMarker), encoding: .utf8)) == wanted
        else { return true }
        // The Claude program comes in an optional package: an install that left it out
        // (npm told to skip optional ones) is not finished, whatever the marker says.
        return !files.fileExists(atPath: directory.appendingPathComponent("node_modules/@anthropic-ai/claude-agent-sdk").path)
            || claudeExecutable(in: directory) == nil
    }

    /// A digest of the package files in `directory`: what the marker holds after an install.
    static func installStamp(in directory: URL) throws -> String {
        var hash = SHA256()
        for name in ["package.json", "package-lock.json"] {
            hash.update(data: try Data(contentsOf: directory.appendingPathComponent(name)))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Runs a program to the end and returns what it printed. With `timeout`, one that has
    /// not finished by then is stopped, and that is an error.
    static func run(
        _ executable: URL, _ arguments: [String], in directory: URL?, environment: [String: String]?,
        timeout: TimeInterval? = nil
    ) async throws -> String {
        let holder = RunningProcess()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await runToEnd(executable, arguments, in: directory, environment: environment, timeout: timeout, holder: holder)
        } onCancel: {
            holder.cancel()
        }
    }

    /// The process `run` started, for whoever cancels it from another thread.
    nonisolated final class RunningProcess: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        /// Keeps `process`, or ends it at once when the run was cancelled before it started.
        func hold(_ process: Process) {
            lock.lock()
            self.process = process
            let ended = cancelled
            lock.unlock()
            if ended { ProcessTransport.end(process, grace: 1) }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let process = self.process
            lock.unlock()
            if let process { ProcessTransport.end(process, grace: 1) }
        }
    }

    private static func runToEnd(
        _ executable: URL, _ arguments: [String], in directory: URL?, environment: [String: String]?,
        timeout: TimeInterval?, holder: RunningProcess
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = directory
            if let environment { process.environment = environment }
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice
            let collected = LineBuffer(), problems = LineBuffer()
            // Finished once it has exited and its output has been read to the end.
            let ending = Ending(grace: drainGrace) { status in
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                if status == 0 {
                    continuation.resume(returning: collected.text)
                } else {
                    let detail = problems.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: AssistantSetupError(message: detail.isEmpty ? "It stopped with code \(status)." : detail))
                }
            }
            output.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    ending.end()
                } else {
                    collected.keep(data)
                }
            }
            errors.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil } else { problems.keep(data) }
            }
            process.terminationHandler = { finished in ending.exit(finished.terminationStatus) }
            do {
                try process.run()
            } catch {
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
                return
            }
            holder.hold(process)
            // `npm ci` and the shell asked for Node are ended on quit too.
            track(process)
            if let timeout {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning { end(process, grace: 1) }
                }
            }
        }
    }
}

/// Says a program is done once it has exited and its output has reached its end, so what it
/// wrote last is read before anyone hears it closed. Output that never ends (a child that
/// kept the pipe open) is given up on `grace` seconds after the exit. Calls `done` once.
nonisolated final class Ending: @unchecked Sendable {
    private let lock = NSLock()
    private let grace: TimeInterval
    private var status: Int32?
    private var ended = false
    private var fired = false
    private let done: (Int32) -> Void

    init(grace: TimeInterval, done: @escaping (Int32) -> Void) {
        self.grace = grace
        self.done = done
    }

    func exit(_ status: Int32) {
        lock.lock()
        self.status = status
        lock.unlock()
        fireIfReady()
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in fire(force: true) }
    }

    func end() {
        lock.lock()
        ended = true
        lock.unlock()
        fireIfReady()
    }

    private func fireIfReady() { fire(force: false) }

    private func fire(force: Bool) {
        lock.lock()
        guard !fired, let status, ended || force else { lock.unlock(); return }
        fired = true
        lock.unlock()
        done(status)
    }
}

/// Collects bytes arriving on a background thread and hands back whole lines.
nonisolated final class LineBuffer: @unchecked Sendable {
    /// The longest line kept. Past it the line is dropped up to its newline, so a stream
    /// that never ends a line cannot fill memory.
    static let longestLine = 64 << 20

    private let lock = NSLock()
    private var pending = Data()
    /// How much of `pending` has been looked through and holds no newline.
    private var scanned = 0
    /// Dropping a line that grew too long, until its newline.
    private var skipping = false
    private var kept = Data()
    private let longest: Int
    /// How many lines were dropped for being too long.
    private(set) var dropped = 0

    init(longestLine: Int = LineBuffer.longestLine) {
        longest = longestLine
    }

    /// Adds bytes and returns the lines they complete. Each byte is looked at once, and what
    /// was read is removed once per call, not once per line.
    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        var consumed = 0
        pending.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var at = scanned
            while at < raw.count, let found = memchr(base + at, 0x0A, raw.count - at) {
                let newline = base.distance(to: UnsafeRawPointer(found))
                if skipping {
                    skipping = false
                } else {
                    lines.append(String(decoding: UnsafeRawBufferPointer(rebasing: raw[consumed..<newline]), as: UTF8.self))
                }
                consumed = newline + 1
                at = consumed
            }
        }
        if consumed > 0 { pending.removeSubrange(pending.startIndex..<pending.startIndex + consumed) }
        scanned = pending.count
        if pending.count > longest {
            pending = Data()
            scanned = 0
            if !skipping { dropped += 1 }
            skipping = true
        }
        return lines
    }

    /// Bytes waiting for their newline.
    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    /// Keeps the most recent output, for reporting what went wrong.
    func keep(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        kept.append(data)
        if kept.count > 8000 { kept.removeFirst(kept.count - 8000) }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: kept, as: UTF8.self)
    }
}
