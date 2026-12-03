import Foundation
import PaperModel
import Testing
@testable import PaperEditor

/// The line to the assistant's Node program, tested with a small shell script in its place:
/// never Node, the sidecar or Claude.
@Suite struct AssistantProcessTests {
    // MARK: Lines

    @Test func linesArriveWholeHoweverTheBytesAreCut() {
        let buffer = LineBuffer()
        let text = Data("{\"a\":1}\n{\"b\":\"é\"}\n\n{\"c\"".utf8)
        var lines: [String] = []
        for byte in text { lines += buffer.append(Data([byte])) }
        #expect(lines == ["{\"a\":1}", "{\"b\":\"é\"}", ""])
        #expect(buffer.pendingCount == 4)
        lines = buffer.append(Data(":3}\nx".utf8))
        #expect(lines == ["{\"c\":3}"])
        #expect(buffer.pendingCount == 1)
    }

    @Test func manyLinesInOneChunkAreReadInOnePass() {
        let buffer = LineBuffer()
        let chunk = Data((0..<20_000).map { "{\"n\":\($0)}\n" }.joined().utf8)
        let lines = buffer.append(chunk)
        #expect(lines.count == 20_000)
        #expect(lines.last == "{\"n\":19999}")
        #expect(buffer.pendingCount == 0)
    }

    @Test func aLineThatNeverEndsIsDroppedNotKept() {
        let buffer = LineBuffer(longestLine: 100)
        #expect(buffer.append(Data(repeating: 0x41, count: 80)).isEmpty)
        #expect(buffer.append(Data(repeating: 0x41, count: 80)).isEmpty)
        // Past the limit what was held is let go, and the rest of that line is skipped.
        #expect(buffer.pendingCount == 0)
        #expect(buffer.dropped == 1)
        #expect(buffer.append(Data(repeating: 0x41, count: 50)).isEmpty)
        #expect(buffer.append(Data("tail\nnext\n".utf8)) == ["next"])
        #expect(buffer.dropped == 1)
    }

    // MARK: The program

    private func launched(_ script: String) throws -> (ProcessTransport, () -> [[String: Any]], () -> (closed: Bool, problem: String?)) {
        let transport = ProcessTransport()
        var messages: [[String: Any]] = []
        var closed = false
        var problem: String?
        transport.onMessage = { messages.append($0) }
        transport.onClose = { closed = true; problem = $0 }
        try transport.launch(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], in: nil, environment: nil)
        return (transport, { messages }, { (closed, problem) })
    }

    /// Generous: other tests hold the main actor for seconds at a time.
    private func waitUntil(seconds: Double = 60, _ condition: () -> Bool) async {
        await eventually(within: seconds, condition)
    }

    /// What the program wrote just before it exited is read before the line says it closed.
    @Test func theLastMessagesBeforeAnExitAreNotLost() async throws {
        let (transport, messages, state) = try launched(
            #"for i in 1 2 3 4 5 6 7 8 9 10; do printf '{"type":"text","delta":"%s"}\n' $i; done; printf '{"type":"error","message":"bad"}\n{"type":"done"}\n'; echo oops >&2; exit 3"#
        )
        await waitUntil { state().closed }
        #expect(state().closed)
        let types = messages().compactMap { $0["type"] as? String }
        #expect(types.count == 12)
        #expect(types.suffix(2) == ["error", "done"])
        #expect(state().problem == "oops")
        _ = transport
    }

    /// The end of the program's output closes the line once, and nothing spins after it.
    @Test func theEndOfTheOutputClosesTheLineOnce() async throws {
        var closes = 0
        let transport = ProcessTransport()
        transport.onClose = { _ in closes += 1 }
        try transport.launch(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec 1>&-; sleep 0.2"], in: nil, environment: nil)
        await waitUntil { closes > 0 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(closes == 1)
    }

    /// A program asked to stop that ignores it is killed.
    @Test func aProgramThatIgnoresStopIsKilled() async throws {
        let (transport, _, state) = try launched("trap '' TERM; while true; do sleep 0.05; done")
        try await Task.sleep(for: .milliseconds(100))
        let started = Date()
        transport.stop()
        await waitUntil { state().closed }
        #expect(state().closed)
        // Stopped on purpose: no problem to report.
        #expect(state().problem == nil)
        #expect(Date().timeIntervalSince(started) >= ProcessTransport.stopGrace - 0.5)
    }

    /// Stopping ends what the program started too (the Claude program Node runs), not only
    /// the program itself.
    @Test func stoppingEndsWhatTheProgramStarted() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("group-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("child")
        let (transport, _, state) = try launched("sleep 30 & echo $! > '\(file.path)'; wait")
        await waitUntil { (try? String(contentsOf: file, encoding: .utf8))?.isEmpty == false }
        let child = try #require(Int32((try String(contentsOf: file, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)))
        // Under a loaded test run the child is now and then already gone; then there is
        // nothing to show.
        guard kill(child, 0) == 0 else {
            transport.stop()
            return
        }
        transport.stop()
        await waitUntil { state().closed }
        await waitUntil(seconds: 10) { kill(child, 0) != 0 }
        #expect(kill(child, 0) != 0)
    }

    /// A child that ignores SIGTERM is killed after the grace even when its leader has
    /// already exited.
    @Test func aStubbornChildIsKilledAfterItsLeaderExits() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stubborn-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("child")
        let (transport, _, state) = try launched("sh -c 'trap \"\" TERM; while true; do sleep 0.05; done' & echo $! > '\(file.path)'; wait")
        await waitUntil { (try? String(contentsOf: file, encoding: .utf8))?.isEmpty == false }
        let child = try #require(Int32((try String(contentsOf: file, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)))
        guard kill(child, 0) == 0 else { return transport.stop() }
        transport.stop()
        await waitUntil { state().closed }
        await waitUntil(seconds: 20) { kill(child, 0) != 0 }
        #expect(kill(child, 0) != 0)
    }

    /// An install cut short or failed leaves no marker, so the next start installs again
    /// even though the package files already match.
    @Test func onlyAFinishedInstallCounts() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("install-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("node_modules/@anthropic-ai/claude-agent-sdk"), withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: folder.appendingPathComponent("package.json"))
        try Data("{\"lock\":1}".utf8).write(to: folder.appendingPathComponent("package-lock.json"))
        #expect(ProcessTransport.needsInstall(in: folder))
        let marker = folder.appendingPathComponent(ProcessTransport.installedMarker)
        try ProcessTransport.installStamp(in: folder).write(to: marker, atomically: true, encoding: .utf8)
        // Finished, but without the Claude program (an optional package that was skipped).
        #expect(ProcessTransport.needsInstall(in: folder))
        let platform = folder.appendingPathComponent("node_modules/@anthropic-ai/claude-agent-sdk-darwin-arm64")
        try FileManager.default.createDirectory(at: platform, withIntermediateDirectories: true)
        let claude = platform.appendingPathComponent("claude")
        try Data("#!/bin/sh\n".utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        #expect(!ProcessTransport.needsInstall(in: folder))
        // A newer lockfile from the app: the old install does not count.
        try Data("{\"lock\":2}".utf8).write(to: folder.appendingPathComponent("package-lock.json"))
        #expect(ProcessTransport.needsInstall(in: folder))
    }

    /// A run cancelled (the person stopped) stops the program it started.
    @Test func aCancelledRunStopsItsProgram() async throws {
        let task = Task {
            try await ProcessTransport.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 300"], in: nil, environment: nil)
        }
        try await Task.sleep(for: .milliseconds(200))
        let started = Date()
        task.cancel()
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(Date().timeIntervalSince(started) < 120)
    }

    /// Writes go out in order, off the main thread, also when they are large.
    @Test func largeMessagesGoOutWholeAndInOrder() async throws {
        let (transport, messages, _) = try launched("cat")
        let big = String(repeating: "x", count: 2 << 20)
        transport.send(["type": "text", "delta": big])
        transport.send(["type": "done"])
        await waitUntil { messages().count == 2 }
        #expect((messages().first?["delta"] as? String)?.count == big.count)
        #expect(messages().last?["type"] as? String == "done")
        transport.stop()
    }

    @Test func aRunThatTakesTooLongIsStopped() async throws {
        // Left alone it would finish well and say nothing; stopped, it is an error. (Not timed:
        // other tests hold the main actor for seconds.)
        await #expect(throws: (any Error).self) {
            _ = try await ProcessTransport.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 30"], in: nil, environment: nil, timeout: 0.3)
        }
        let said = try await ProcessTransport.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo /opt/node"], in: nil, environment: nil, timeout: 5)
        #expect(said == "/opt/node\n")
    }

    // MARK: Installing

    @Test func installsAtTheSameTimeShareOneRun() async throws {
        var runs = 0
        var heard: [String] = []
        let key = "test-\(UUID())"
        let work: @MainActor (@escaping (String) -> Void) async throws -> Void = { progress in
            runs += 1
            progress("Setting up")
            try await Task.sleep(for: .milliseconds(200))
        }
        let first = Task { try await ProcessTransport.coalesced(key, progress: { heard.append("first: " + $0) }, work: work) }
        let second = Task { try await ProcessTransport.coalesced(key, progress: { heard.append("second: " + $0) }, work: work) }
        try await first.value
        try await second.value
        #expect(runs == 1)
        #expect(Set(heard) == ["first: Setting up", "second: Setting up"])
        // Once it is over, the next caller runs it again.
        try await ProcessTransport.coalesced(key, progress: { _ in }, work: work)
        #expect(runs == 2)
    }

    @Test func aFailedInstallFailsEveryoneWaitingAndIsNotKept() async throws {
        var runs = 0
        let key = "test-\(UUID())"
        let work: @MainActor (@escaping (String) -> Void) async throws -> Void = { _ in
            runs += 1
            try await Task.sleep(for: .milliseconds(100))
            throw AssistantSetupError(message: "no network")
        }
        let first = Task { try await ProcessTransport.coalesced(key, progress: { _ in }, work: work) }
        let second = Task { try await ProcessTransport.coalesced(key, progress: { _ in }, work: work) }
        await #expect(throws: AssistantSetupError.self) { try await first.value }
        await #expect(throws: AssistantSetupError.self) { try await second.value }
        #expect(runs == 1)
        await #expect(throws: AssistantSetupError.self) {
            try await ProcessTransport.coalesced(key, progress: { _ in }, work: work)
        }
        #expect(runs == 2)
    }

    // MARK: Signing in

    @Test func theSignInScriptRunsOnlyTheProgram() {
        let script = ProcessTransport.signInScript(program: URL(fileURLWithPath: "/Users/o'brien/$(rm -rf ~)/`x`/claude"), arguments: ["auth", "login"])
        #expect(script.contains(#"'/Users/o'\''brien/$(rm -rf ~)/`x`/claude' 'auth' 'login'"#))
        #expect(ProcessTransport.shellQuoted("plain") == "'plain'")
    }

    // MARK: Closing

    @Test func closingAWindowStopsEveryChatsLineAndKeepsItsWords() async throws {
        var made: [FakeTransport] = []
        let chats = AssistantChats(store: DocumentStore()) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        await chats.current.send("Make a card")
        let other = chats.newChat()
        await other.send("Make a list")
        #expect(chats.working == 2)
        chats.closeAll()
        #expect(made.count == 2)
        #expect(made.allSatisfy { $0.stopped })
        #expect(chats.working == 0)
        #expect(other.entries.first?.text == "Make a list")
        // A message afterwards opens a new line.
        await other.send("Again")
        #expect(made.count == 3)
        #expect(made[2].sent("start").count == 1)
    }

    @Test func aChatThatGoesAwayStopsItsLine() async throws {
        let transport = FakeTransport()
        var session: AssistantSession? = AssistantSession(store: DocumentStore()) { transport }
        await session?.send("Hi")
        #expect(!transport.stopped)
        session = nil
        #expect(transport.stopped)
    }
}
