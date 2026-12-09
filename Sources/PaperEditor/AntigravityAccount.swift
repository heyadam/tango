import Darwin
import Foundation

/// What `AntigravityTransport` needs of the account `agy` runs as, apart from the protocol:
/// the environment it starts in, the words for what its account refused, and tidying away the
/// conversation a probe opened.
enum AntigravityAccount {
    static let signedOut = "Antigravity is not signed in on this Mac."
    static let quota = "You have reached your Antigravity quota for this period. Try again later, or choose another model."
    static let rateLimited = "Antigravity's rate limit was reached. Wait a few minutes, then try again."
    static let capacity = "This model has no capacity on Antigravity right now. Try again shortly, or choose another model."
    static let validation = "Antigravity needs your Google account verified. Run `agy` in Terminal to verify it, then try again."
    static let subscription = "This model needs an Antigravity plan your account does not have. Choose another model."
    static let forbidden = "Antigravity refused this account (error 403). Run `agy` in Terminal to check its sign-in."

    // MARK: The environment

    /// What the person's shell may export that would quietly put `agy` on an API key or a
    /// cloud project instead of the Google account signed in, or confuse its Electron parts.
    static let removedEnvironment: Set<String> = [
        "GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GENAI_USE_VERTEXAI", "GOOGLE_APPLICATION_CREDENTIALS",
        "GOOGLE_CLOUD_PROJECT", "GOOGLE_CLOUD_LOCATION", "GOOGLE_CLOUD_QUOTA_PROJECT", "GCLOUD_PROJECT",
        "CLOUDSDK_CORE_PROJECT", "ELECTRON_RUN_AS_NODE", "CHROME_CRASHPAD_PIPE_NAME",
    ]

    /// The environment `agy acp` starts in: the given one without `removedEnvironment`, never
    /// updating itself, writing its output at once, opening no browser, and unpacking itself
    /// (it is a one-file bundle of about a gigabyte) into `temporary` when given.
    static func environment(_ base: [String: String], temporary: URL?) -> [String: String] {
        var environment = base.filter { !removedEnvironment.contains($0.key.uppercased()) }
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        environment["PYTHONUNBUFFERED"] = "1"
        environment["BROWSER"] = "/usr/bin/false"
        if let temporary { environment["TMPDIR"] = temporary.path + "/" }
        return environment
    }

    static func environment(for program: URL, temporary: URL?) -> [String: String] {
        environment(ProcessTransport.programEnvironment(program, node: nil), temporary: temporary)
    }

    /// A temporary folder for one launch, removed once the program has gone, so what it
    /// unpacked goes with it however it ended. Short, as sockets inside it must stay short.
    static func makeTemporaryFolder() -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("agy-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        return (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) == nil ? nil : folder
    }

    // MARK: What went wrong

    /// Whether the program refused for want of a sign-in. agy answers `session/new` signed out
    /// with ACP's `auth_required`: code -32000, "Authentication required". Other -32000 errors
    /// keep their own words.
    static func isSignedOut(_ error: Error) -> Bool {
        if let error = error as? JSONRPCError { return isSignedOut(error.message) }
        return isSignedOut(error.localizedDescription)
    }

    static func isSignedOut(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("authentication required") || lowered.contains("auth_required")
    }

    static func words(for error: Error) -> String {
        if isSignedOut(error) { return signedOut }
        if let rpc = error as? JSONRPCError, let found = failure(in: rpc.message) { return found }
        return failure(in: error.localizedDescription) ?? error.localizedDescription
    }

    static func words(for text: String) -> String {
        if isSignedOut(text) { return signedOut }
        return failure(in: text) ?? text
    }

    /// What a turn's end says went wrong, if anything: an account failure in what came with it
    /// (`session/prompt`'s `error` or `_meta`), else its stop reason. Normal completion (`end_turn`)
    /// ignores `_meta` so incidental status codes in metadata cannot surface as errors; cancelled
    /// turns report nothing.
    static func problem(stopReason: String?, error: Any? = nil, meta: Any? = nil) -> String? {
        if stopReason == "cancelled" { return nil }
        if let error, let found = failure(in: text(of: error)) { return found }
        if stopReason != "end_turn", let meta, let found = failure(in: text(of: meta)) { return found }
        switch stopReason {
        case "max_tokens": return "Antigravity stopped because the answer reached the most it may write."
        case "max_turn_requests": return "Antigravity stopped because the answer took more steps than it may."
        case "refusal": return "Antigravity declined to answer this."
        default: return nil
        }
    }

    static func problem(stopReason: String?, details: [Any]) -> String? {
        if stopReason == "cancelled" { return nil }
        if stopReason != "end_turn", let found = failure(in: details.map(text(of:)).joined(separator: "\n")) {
            return found
        }
        return problem(stopReason: stopReason)
    }

    /// The words for an account failure written in a Google API error, as agy passes them on
    /// ("Error 429, Message: …, Status: RESOURCE_EXHAUSTED", "RESOURCE_EXHAUSTED (code 429): …",
    /// or the HTTP body's JSON); nil when the text names none.
    static func failure(in text: String) -> String? {
        guard !text.isEmpty else { return nil }
        if names("QUOTA_EXHAUSTED", in: text) { return quota }
        if names("MODEL_CAPACITY_EXHAUSTED", in: text) { return capacity }
        if names("VALIDATION_REQUIRED", in: text) { return validation }
        if names("SUBSCRIPTION_REQUIRED", in: text) { return subscription }
        let status = httpStatus(in: text)
        if names("RESOURCE_EXHAUSTED", in: text) || status == 429 { return rateLimited }
        if status == 403 { return forbidden }
        if let status, (500...599).contains(status) { return "Antigravity's service failed (error \(status)). Try again in a moment." }
        return nil
    }

    /// Whether a status code is said whole, not as part of a longer one.
    private static func names(_ code: String, in text: String) -> Bool {
        text.range(of: "(?<![A-Z_])\(code)(?![A-Z_])", options: .regularExpression) != nil
    }

    /// The HTTP status an error gives, scanning all matches and prioritizing actionable
    /// failures (`429`, `403`, `5xx`) over leading non-error statuses such as `"status": 200`.
    private static func httpStatus(in text: String) -> Int? {
        let pattern = #"(?i)\b(error|code|status|http)"?\s*[:=(]?\s*(code\s+)?\d{3}\b"#
        var codes: [Int] = []
        var cursor = text.startIndex
        while let found = text.range(of: pattern, options: .regularExpression, range: cursor..<text.endIndex) {
            if let code = Int(text[found].suffix(3)) { codes.append(code) }
            cursor = found.upperBound
        }
        if codes.contains(429) { return 429 }
        if codes.contains(403) { return 403 }
        return codes.first { (500...599).contains($0) }
    }

    private static func text(of value: Any) -> String {
        if let text = value as? String { return text }
        if JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }

    // MARK: Sessionless probe (`agy usage --json` & `agy models`)

    /// Parses `agy models` output (`<slug>\t<label>` lines), stripping trailing effort suffixes
    /// and status headers while preserving order.
    static func parseModels(_ data: Data) -> [String] {
        let suffixes = ["-extra-low", "-extra-high", "-low", "-medium", "-high", "-xhigh", "-minimal", "-max"]
        var seen: Set<String> = []
        var ids: [String] = []
        for rawLine in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let tab = line.firstIndex(of: "\t") else { continue }
            var slug = String(line[..<tab]).trimmingCharacters(in: .whitespaces)
            guard !slug.isEmpty else { continue }
            for suffix in suffixes where slug.hasSuffix(suffix) {
                slug = String(slug.dropLast(suffix.count))
                break
            }
            if seen.insert(slug).inserted { ids.append(slug) }
        }
        return ids
    }

    /// Reads `agy usage --json` output: `.opened` when JSON reports `"status": "SUCCESS"`,
    /// `.signedOut` when auth errors appear, or `nil` when inconclusive (e.g. older CLI).
    static func readUsage(_ data: Data, exitCode: Int32) -> AntigravityTransport.SessionCheck? {
        let text = String(decoding: data, as: UTF8.self)
        if isSignedOut(text) { return .signedOut }
        guard exitCode == 0 else { return nil }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            ?? jsonObjectSlice(in: text)
        guard let status = json?["status"] as? String else { return nil }
        return status.uppercased() == "SUCCESS" ? .opened : nil
    }

    private static func jsonObjectSlice(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        let slice = Data(text[start...end].utf8)
        return try? JSONSerialization.jsonObject(with: slice) as? [String: Any]
    }

    private nonisolated final class SubprocessState: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var exited = false
        private var exitCode: Int32 = 0
        private var timedOut = false
        private var waiters: [CheckedContinuation<Int32, Never>] = []

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func finish(_ status: Int32) {
            lock.lock()
            exited = true
            exitCode = status
            let pending = waiters
            waiters.removeAll()
            lock.unlock()
            for waiter in pending { waiter.resume(returning: status) }
        }

        func markTimedOut() {
            lock.lock()
            timedOut = true
            lock.unlock()
        }

        var didTimeOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return timedOut
        }

        var isExited: Bool {
            lock.lock()
            defer { lock.unlock() }
            return exited
        }

        var snapshot: Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }

        func waitExit() async -> Int32 {
            await withCheckedContinuation { continuation in
                lock.lock()
                if exited {
                    let status = exitCode
                    lock.unlock()
                    continuation.resume(returning: status)
                    return
                }
                waiters.append(continuation)
                lock.unlock()
            }
        }

        static func drain(fd: Int32, into state: SubprocessState) -> Bool {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    state.append(Data(buffer[..<count]))
                } else if count == 0 {
                    return true
                } else if errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
        }
    }

    /// Runs a short CLI probe while draining output asynchronously via a non-blocking read source
    /// without waiting for grandchild EOF or blocking cooperative pool threads. On timeout,
    /// escalates to SIGKILL and awaits process exit before returning nil so temporary directories
    /// are never removed while the child is still alive.
    nonisolated static func runSubprocess(
        _ program: URL, _ arguments: [String], environment: [String: String], timeout: TimeInterval = 5
    ) async -> (Data, Int32)? {
        let state = SubprocessState()
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        let output = Pipe()
        let reader = output.fileHandleForReading
        let writer = output.fileHandleForWriting
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { ended in state.finish(ended.terminationStatus) }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            try? writer.close()
            try? reader.close()
            return nil
        }
        try? writer.close()

        let fd = reader.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        let readQueue = DispatchQueue(label: "tango.agy.probe.read")
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
        source.setEventHandler {
            let eof = SubprocessState.drain(fd: fd, into: state)
            if eof || state.didTimeOut { source.cancel() }
        }
        source.setCancelHandler { try? reader.close() }
        source.resume()

        let pid = process.processIdentifier
        let killer = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, !state.isExited else { return }
            state.markTimedOut()
            process.terminate()
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, !state.isExited else { return }
            if pid > 0 { kill(pid, SIGKILL) }
        }

        let status = await state.waitExit()
        killer.cancel()
        if state.didTimeOut {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                readQueue.async {
                    source.cancel()
                    continuation.resume()
                }
            }
            return nil
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            readQueue.async {
                if !source.isCancelled { _ = SubprocessState.drain(fd: fd, into: state) }
                source.cancel()
                continuation.resume()
            }
        }
        return (state.snapshot, status)
    }

    /// Runs `agy usage --json` (and `agy models` when signed in) without opening an ACP probe
    /// session. Returns `nil` when sessionless probing cannot decide, so callers fall back to ACP.
    static func checkSessionless(
        program: URL,
        defaults: UserDefaults,
        now: Date = Date(),
        timeout: TimeInterval = 5,
        run: ((URL, [String], [String: String]) async -> (Data, Int32)?)? = nil
    ) async -> AntigravityTransport.SessionCheck? {
        let runner = run ?? { program, args, env in
            await runSubprocess(program, args, environment: env, timeout: timeout)
        }
        let temp = makeTemporaryFolder()
        defer { if let temp { try? FileManager.default.removeItem(at: temp) } }
        let env = environment(for: program, temporary: temp)
        guard let (usageData, exitCode) = await runner(program, ["usage", "--json"], env),
              let check = readUsage(usageData, exitCode: exitCode) else { return nil }
        if check == .signedOut {
            AntigravityTransport.forgetReady(in: defaults)
            return .signedOut
        }
        if check == .opened {
            guard let (modelsData, modelsExit) = await runner(program, ["models"], env) else { return nil }
            let modelsText = String(decoding: modelsData, as: UTF8.self)
            if isSignedOut(modelsText) {
                AntigravityTransport.forgetReady(in: defaults)
                return .signedOut
            }
            guard modelsExit == 0 else { return nil }
            let models = parseModels(modelsData)
            guard !models.isEmpty else { return nil }
            defaults.set(models.joined(separator: "\n"), forKey: AssistantSettings.antigravityModelsKey)
            defaults.set(now.timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        }
        return check
    }

    // MARK: A probe's conversation

    /// Where agy keeps its conversations: `antigravity` (1.5.26) and `antigravity-cli` (before).
    static var homes: [URL] {
        let gemini = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini", isDirectory: true)
        return ["antigravity", "antigravity-cli"].map { gemini.appendingPathComponent($0, isDirectory: true) }
    }

    /// Removes the conversation a probe opened, once its program has gone: agy saves every
    /// session, so each hourly probe would leave an "(untitled)" chat in `agy conversations`.
    /// Only a conversation whose own database names the probe's folder (a random name no other
    /// conversation has) is removed, so nothing of the person's is ever touched.
    static func removeProbeSession(_ id: String, folder: URL, in homes: [URL] = homes) {
        let mark = Data(folder.lastPathComponent.utf8)
        guard UUID(uuidString: id) != nil, mark.count >= 32 else { return }
        let files = FileManager.default
        for home in homes {
            let base = home.appendingPathComponent("conversations", isDirectory: true).appendingPathComponent(id).path
            let logs = [".db", ".db-wal"].compactMap { try? Data(contentsOf: URL(fileURLWithPath: base + $0), options: .mappedIfSafe) }
            guard logs.contains(where: { $0.range(of: mark) != nil }) else { continue }
            for suffix in [".db", ".db-wal", ".db-shm", ".db-journal", ".meta"] { try? files.removeItem(atPath: base + suffix) }
            try? files.removeItem(at: home.appendingPathComponent("brain", isDirectory: true).appendingPathComponent(id, isDirectory: true))
            try? files.removeItem(at: home.appendingPathComponent("annotations", isDirectory: true).appendingPathComponent("\(id).pbtxt"))
        }
    }
}

extension AntigravityTransport {
    // MARK: The models, before any chat

    /// How opening a session went: it opened (agy is installed and signed in), agy refused
    /// for want of a sign-in, agy is not on this Mac, or it failed some other way (silent,
    /// ended, offline), which says nothing about the sign-in.
    enum SessionCheck: Equatable {
        case opened, signedOut, missing, failed
    }

    /// Opens a session with nothing in it, keeps the models it offers for the menu, and ends.
    /// Nothing is sent to a model. True when a session opened (agy is installed and signed in).
    func listModels() async -> Bool {
        await checkSession() == .opened
    }

    /// `listModels`, saying why a session did not open. The conversation it opened is removed
    /// once the program has gone (`AntigravityAccount.removeProbeSession`).
    func checkSession() async -> SessionCheck {
        guard let program = await findProgram() else {
            Self.forgetReady(in: defaults)
            return .missing
        }
        var check = SessionCheck.failed
        var opened: String?
        let folder = try? makeFolder()
        self.folder = folder
        do {
            guard let folder else { throw CancellationError() }
            try launch(program, in: folder)
            _ = try await setupRequest("initialize", Self.initializeParams)
            let answer = try await setupRequest("session/new", ["cwd": folder.path, "mcpServers": [[String: Any]]()])
            opened = answer["sessionId"] as? String
            if opened != nil {
                if Self.keepModels(of: answer["configOptions"] as? [[String: Any]] ?? [], in: defaults) {
                    defaults.set(Date().timeIntervalSince1970, forKey: Self.refreshedKey)
                } else {
                    defaults.removeObject(forKey: Self.refreshedKey)
                }
                check = .opened
            }
        } catch {
            check = Self.isSignedOut(error) ? .signedOut : .failed
        }
        // Not ready, whatever the reason: the next probe asks again.
        if check != .opened { Self.forgetReady(in: defaults) }
        stop()
        if launchedLine {
            let deadline = Date().addingTimeInterval(ProcessTransport.stopGrace + 2)
            while !lineEnded, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        }
        if let opened, let folder, lineEnded { AntigravityAccount.removeProbeSession(opened, folder: folder, in: agyHomes) }
        return check
    }

    /// Asks this Mac's `agy` which models its account offers, and keeps them for the menu
    /// (`AssistantSettings.antigravityModelsKey`): it starts, opens a session in an empty
    /// folder of its own and ends, sending no prompt, within `setupTimeout` a request. True
    /// when a session opened, so Antigravity is installed and signed in.
    @discardableResult
    static func refreshModels(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> Bool {
        await checkSession(defaults: defaults, setupTimeout: setupTimeout) == .opened
    }

    /// `refreshModels`, saying why a session did not open. Tries sessionless CLI probes first
    /// (`agy usage --json` + `agy models`) before falling back to opening an ACP session.
    static func checkSession(defaults: UserDefaults = .standard, setupTimeout: TimeInterval = 20) async -> SessionCheck {
        guard let program = await ProcessTransport.findProgram("agy") else {
            forgetReady(in: defaults)
            return .missing
        }
        if let check = await AntigravityAccount.checkSessionless(program: program, defaults: defaults) {
            return check
        }
        let transport = AntigravityTransport(line: JSONLineProcess(), defaults: defaults, setupTimeout: setupTimeout)
        return await transport.checkSession()
    }
}
