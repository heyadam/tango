import Foundation
import Testing
@testable import PaperEditor

/// The line to the Codex signed in on this Mac, tested with a fake app server: never the
/// real Codex or the network.
@Suite struct CodexTransportTests {
    /// The app server's side of the line: answers each request from `answers` (by method),
    /// keeps what was written, and says what it is told to.
    final class FakeLine: CodexLine {
        var onLine: (([String: Any]) -> Void)?
        var onClose: ((Int32, String) -> Void)?
        var written: [[String: Any]] = []
        var answers: [String: [String: Any]]
        /// Methods left unanswered until `answer` is called.
        var held: Set<String> = []
        var stopped = false

        init(answers: [String: [String: Any]] = FakeLine.standard) {
            self.answers = answers
        }

        static let standard: [String: [String: Any]] = [
            "initialize": ["userAgent": "fake"],
            "account/read": ["account": ["type": "chatgpt", "email": "a@b.c", "planType": "plus"], "requiresOpenaiAuth": true],
            "model/list": ["data": [
                [
                    "id": "gpt-a", "model": "gpt-a",
                    "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "medium"], ["reasoningEffort": "high"], ["reasoningEffort": "xhigh"]],
                    "serviceTiers": [["id": "priority", "name": "Fast", "description": ""]],
                    "defaultReasoningEffort": "high",
                ],
                ["id": "gpt-b", "model": "gpt-b", "supportedReasoningEfforts": [["reasoningEffort": "medium"]]],
            ]],
            "thread/start": ["thread": ["id": "t1"], "model": "gpt-a", "reasoningEffort": "medium"],
            "turn/start": ["turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]],
            "turn/steer": ["turnId": "u1"],
            "turn/interrupt": [:],
        ]

        func open(in folder: URL) async throws {}

        func send(_ object: [String: Any]) {
            written.append(object)
            guard let method = object["method"] as? String, let id = object["id"], !held.contains(method),
                  let result = answers[method] else { return }
            reply(id, result)
        }

        func reply(_ id: Any, _ result: [String: Any]) {
            Task { @MainActor in self.onLine?(["id": id, "result": result]) }
        }

        /// Answers a held request.
        func answer(_ method: String) {
            held.remove(method)
            guard let request = requests(method).last, let id = request["id"], let result = answers[method] else { return }
            reply(id, result)
        }

        func say(_ method: String, _ params: [String: Any]) {
            onLine?(["method": method, "params": params])
        }

        func ask(_ id: Any, _ method: String, _ params: [String: Any]) {
            onLine?(["id": id, "method": method, "params": params])
        }

        func stop() { stopped = true }

        func requests(_ method: String) -> [[String: Any]] {
            written.filter { $0["method"] as? String == method && $0["id"] != nil }
        }

        func params(_ method: String) -> [String: Any] {
            requests(method).last?["params"] as? [String: Any] ?? [:]
        }

        /// What was written in answer to a request of the app server's.
        func reply(to id: Int) -> [String: Any]? {
            written.last { $0["method"] == nil && ($0["id"] as? NSNumber)?.intValue == id }
        }
    }

    final class Setup {
        let line: FakeLine
        let transport: CodexTransport
        let defaults: UserDefaults
        let folder: URL
        var messages: [[String: Any]] = []
        var closes: [String?] = []

        let suite = "CodexTransportTests-\(UUID().uuidString)"

        init(_ line: FakeLine = FakeLine()) {
            self.line = line
            defaults = UserDefaults(suiteName: suite)!
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-chat-\(UUID().uuidString)", isDirectory: true)
            let folder = self.folder
            transport = CodexTransport(line: line, defaults: defaults) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return folder
            }
            transport.onMessage = { [weak self] in self?.messages.append($0) }
            transport.onClose = { [weak self] in self?.closes.append($0) }
        }

        var types: [String] { messages.compactMap { $0["type"] as? String } }

        var text: String { messages.filter { $0["type"] as? String == "text" }.compactMap { $0["delta"] as? String }.joined() }

        /// Started, with a thread open.
        func opened(_ start: [String: Any] = ["type": "start", "systemPrompt": "Be brief."]) async throws {
            try await transport.start(progress: { _ in })
            transport.send(start)
            await eventually(within: 10) { self.types.contains("model") }
        }

        /// A turn under way, with id u1.
        func turning(_ text: String = "Hi") async {
            transport.send(["type": "user", "text": text])
            line.say("turn/started", ["threadId": "t1", "turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]])
            await eventually(within: 10) { !self.line.requests("turn/start").isEmpty }
        }

        isolated deinit {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @Test func menuRefreshUpdatesAccountModelsWithoutStartingChat() async throws {
        let setup = Setup()
        setup.defaults.set("gpt-6.2-astra", forKey: AssistantSettings.codexModelsKey)
        setup.line.answers["model/list"] = ["data": [["id": "gpt-6.3-astra"], ["id": "gpt-6.2-astra"]]]
        setup.line.held.insert("model/list")
        let refresh = Task { try await setup.transport.refreshModels() }
        await eventually(within: 10) { !setup.line.requests("model/list").isEmpty }
        #expect(AssistantSettings.accountModels(.openAI, setup.defaults) == ["gpt-6.2-astra"])
        setup.line.answer("model/list")
        #expect(try await refresh.value)
        #expect(AssistantSettings.accountModels(.openAI, setup.defaults) == ["gpt-6.3-astra", "gpt-6.2-astra"])
        #expect(setup.line.requests("thread/start").isEmpty)
        #expect(setup.line.stopped)
        #expect(!FileManager.default.fileExists(atPath: setup.folder.path))
    }

    @Test func menuOpensShareOneProbeAndWaitAMinuteAfterSuccess() async {
        let menu = CodexTransport.MenuRefresh()
        let first = Setup(), second = Setup()
        let start = ContinuousClock.now
        first.line.held.insert("model/list")
        let opening = Task { await menu.run(now: { start }) { first.transport } }
        await eventually(within: 10) { !first.line.requests("model/list").isEmpty }
        await menu.run(now: { start }) { second.transport }
        #expect(second.line.written.isEmpty)
        first.line.answer("model/list")
        await opening.value
        await menu.run(now: { start.advanced(by: .seconds(59)) }) { second.transport }
        #expect(second.line.written.isEmpty)
        await menu.run(now: { start.advanced(by: .seconds(60)) }) { second.transport }
        #expect(second.line.requests("model/list").count == 1)
    }

    @Test func signedOutMenuWaitsAMinuteBeforeLaunchingAgain() async {
        let menu = CodexTransport.MenuRefresh()
        let signedOut = Setup(), retry = Setup()
        signedOut.line.answers["account/read"] = ["account": NSNull(), "requiresOpenaiAuth": true]
        let start = ContinuousClock.now
        await menu.run(now: { start }) { signedOut.transport }
        #expect(signedOut.line.stopped && signedOut.line.requests("model/list").isEmpty)
        await menu.run(now: { start.advanced(by: .seconds(59)) }) { retry.transport }
        #expect(retry.line.written.isEmpty)
        await menu.run(now: { start.advanced(by: .seconds(60)) }) { retry.transport }
        #expect(retry.line.requests("model/list").count == 1)
    }

    @Test func incompleteMenuRefreshKeepsCachedModels() async {
        let setup = Setup()
        setup.defaults.set("cached", forKey: AssistantSettings.codexModelsKey)
        setup.line.answers["model/list"] = ["data": [["id": "partial"]], "nextCursor": "again"]
        let menu = CodexTransport.MenuRefresh()
        let start = ContinuousClock.now
        await menu.run(now: { start }) { setup.transport }
        #expect(setup.line.requests("model/list").count == 10)
        #expect(AssistantSettings.accountModels(.openAI, setup.defaults) == ["cached"])
        #expect(setup.line.stopped)
        let retry = Setup()
        await menu.run(now: { start.advanced(by: .seconds(4)) }) { retry.transport }
        #expect(retry.line.written.isEmpty)
        await menu.run(now: { start.advanced(by: .seconds(5)) }) { retry.transport }
        #expect(retry.line.requests("model/list").count == 1)
    }

    @Test func theHandshakeKeepsTheModelsAndOpensAThreadWithTangosToolsOnly() async throws {
        let setup = Setup()
        try await setup.opened([
            "type": "start", "systemPrompt": "You design.", "model": "gpt-a", "fast": true, "agents": false, "questions": true,
        ])
        let line = setup.line
        let initialize = line.params("initialize")
        #expect((initialize["clientInfo"] as? [String: Any])?["name"] as? String == "tango")
        #expect((initialize["capabilities"] as? [String: Any])?["experimentalApi"] as? Bool == true)
        #expect(line.written.contains { $0["method"] as? String == "initialized" && $0["id"] == nil })
        #expect(line.written.allSatisfy { $0["jsonrpc"] == nil })
        #expect(setup.defaults.string(forKey: AssistantSettings.codexModelsKey) == "gpt-a\ngpt-b")

        let thread = line.params("thread/start")
        #expect(thread["baseInstructions"] as? String == "You design.")
        #expect(thread["approvalPolicy"] as? String == "never")
        #expect(thread["sandbox"] as? String == "read-only")
        #expect(thread["ephemeral"] as? Bool == true)
        #expect(thread["model"] as? String == "gpt-a")
        #expect(thread["serviceTier"] as? String == "priority")
        #expect(thread["cwd"] as? String == setup.folder.path)
        let tools = thread["dynamicTools"] as? [[String: Any]] ?? []
        let names = tools.compactMap { $0["name"] as? String }
        #expect(names.contains("get_document") && names.contains("edit_document") && names.contains(QuestionTool.name))
        #expect(tools.allSatisfy { $0["type"] as? String == "function" && $0["inputSchema"] != nil && $0["description"] is String })
        #expect(setup.messages.first { $0["type"] as? String == "model" }?["model"] as? String == "gpt-a")
    }

    @Test func codexIsStartedWithItsOwnToolsAndThePersonsServersOff() throws {
        let list = #"""
        [{"name":"xcode","enabled":true,"transport":{"type":"stdio","command":"xcrun"}},{"name":"chrome-devtools","transport":{"type":"stdio"}},
         {"name":"vercel","transport":{"type":"streamable_http","url":"https://x"}},{"name":"odd.name"},{"name":"has \"quote\" and space"},
         {"name":"xcode"}]
        """#
        let servers = try CodexTransport.serverSettings(inList: list)
        // One inline table, every server off with a placeholder of its kind (so one a plugin
        // brings is still a valid entry), and quoted keys that spell any name; a name listed
        // twice is given once, since TOML refuses a key twice.
        #expect(servers == [
            #"mcp_servers={"xcode"={enabled=false,command="false"},"chrome-devtools"={enabled=false,command="false"},"#
                + #""vercel"={enabled=false,url="http://127.0.0.1:9/"},"odd.name"={enabled=false,command="false"},"#
                + #""has \"quote\" and space"={enabled=false,command="false"}}"#,
        ])
        let arguments = CodexTransport.arguments(turningOff: servers)
        #expect(arguments.suffix(3) == ["app-server", "--listen", "stdio://"])
        let settings = stride(from: 1, to: arguments.count - 3, by: 2).map { arguments[$0] }
        #expect(stride(from: 0, to: arguments.count - 3, by: 2).allSatisfy { arguments[$0] == "-c" })
        #expect(settings.contains(#"web_search="disabled""#))
        for feature in ["shell_tool", "unified_exec", "view_image", "apps", "plugins", "multi_agent", "computer_use"] {
            #expect(settings.contains("features.\(feature)=false"))
        }
        #expect(settings.last == servers.first)
        // A listing that names no server is one, and turns nothing off.
        #expect(try CodexTransport.serverSettings(inList: "[]").isEmpty)
        #expect(try CodexTransport.serverSettings(inList: " [ ]\n").isEmpty)
        #expect(CodexTransport.tomlString("a\\b\u{1}") == #""a\\b\u0001""#)
    }

    /// A listing that cannot be read never starts Codex with the person's servers on.
    @Test func anUnreadableListingRefusesToStart() {
        for text in ["", "not json", #"{"name":"xcode"}"#, #"[{"name":"xcode"},{"transport":{"type":"stdio"}}]"#, #"[{"name":3}]"#, #"["xcode"]"#] {
            let error = #expect(throws: AssistantSetupError.self) { try CodexTransport.serverSettings(inList: text) }
            #expect(error?.message.hasPrefix("Codex was not started: Tango could not turn off the MCP servers") == true)
            #expect(error.map { AssistantSession.isSignInProblem($0.message) } == false)
        }
    }

    /// The listing is asked of the program that is started: one that fails, or prints what
    /// cannot be read, starts nothing.
    @Test func codexIsNotStartedWhenItsServersCannotBeListed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-list-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func program(_ body: String) throws -> URL {
            let file = folder.appendingPathComponent("codex-\(UUID().uuidString)")
            try "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file
        }
        let failing = try program("echo '[]'; exit 1")
        let failed = await #expect(throws: AssistantSetupError.self) { try await CodexProcessLine.launching(failing, in: folder, environment: [:]) }
        #expect(failed?.message.contains("failed or did not answer") == true)
        let garbled = try program("echo 'Error: unknown flag --json'")
        await #expect(throws: AssistantSetupError.self) { try await CodexProcessLine.launching(garbled, in: folder, environment: [:]) }

        let listing = try program(#"[ "$1 $2 $3" = "mcp list --json" ] && echo '[{"name":"a.b","transport":{"type":"stdio"}}]'"#)
        let launched = try await CodexProcessLine.launching(listing, in: folder, environment: [:])
        #expect(launched.executable == listing)
        #expect(launched.arguments.contains(#"mcp_servers={"a.b"={enabled=false,command="false"}}"#))
        let empty = try program("echo '[]'")
        let none = try await CodexProcessLine.launching(empty, in: folder, environment: [:])
        #expect(!none.arguments.contains { $0.hasPrefix("mcp_servers") })
    }

    /// The whole of a long listing is read, not only its end.
    @Test func aProgramsWholeOutputIsRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-out-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = #"printf '['; i=0; while [ $i -lt 3000 ]; do printf '{"name":"s%d"},' $i; i=$((i+1)); done; printf '{"name":"last"}]'"#
        let text = try #require(await CodexProcessLine.output(of: URL(fileURLWithPath: "/bin/sh"), ["-c", script], in: folder, environment: [:]))
        #expect(text.count > 40_000 && text.hasPrefix("[") && text.hasSuffix("]"))
        let setting = try #require(try CodexTransport.serverSettings(inList: text).first)
        #expect(setting.contains(#""s0"={"#) && setting.contains(#""s2999"={"#) && setting.contains(#""last"={"#))
        let failed = await CodexProcessLine.output(of: URL(fileURLWithPath: "/bin/sh"), ["-c", "echo no; exit 2"], in: folder, environment: [:])
        #expect(failed == nil)
        let empty = await CodexProcessLine.output(of: URL(fileURLWithPath: "/bin/sh"), ["-c", "exit 0"], in: folder, environment: [:])
        #expect(empty == "")
    }

    @Test func noAccountIsTheSignedOutProblem() async throws {
        var answers = FakeLine.standard
        answers["account/read"] = ["account": NSNull(), "requiresOpenaiAuth": true]
        let setup = Setup(FakeLine(answers: answers))
        let error = await #expect(throws: AssistantSetupError.self) {
            try await setup.transport.start(progress: { _ in })
        }
        #expect(error?.message == "Codex is not signed in on this Mac.")
        #expect(setup.line.stopped)
        #expect(!FileManager.default.fileExists(atPath: setup.folder.path))
        #expect(setup.defaults.string(forKey: AssistantSettings.codexModelsKey) == nil)
    }

    /// An API key, or another provider, answers but not on the ChatGPT account chosen: a setup
    /// problem in words that are not read as signed out, whose sign-in would not change it.
    @Test func onlyAChatGPTAccountIsTaken() async throws {
        #expect(CodexTransport.accountProblem(["account": ["type": "chatgpt", "email": NSNull(), "planType": "pro"], "requiresOpenaiAuth": true]) == nil)
        let signedOut = try #require(CodexTransport.accountProblem(["account": NSNull(), "requiresOpenaiAuth": true]))
        #expect(AssistantSession.isSignInProblem(signedOut))
        for answer: [String: Any] in [
            ["account": ["type": "apiKey"], "requiresOpenaiAuth": true],
            ["account": ["type": "amazonBedrock"], "requiresOpenaiAuth": false],
            ["account": NSNull(), "requiresOpenaiAuth": false],
            ["account": ["email": "a@b.c"], "requiresOpenaiAuth": true],
        ] {
            let problem = try #require(CodexTransport.accountProblem(answer))
            #expect(!AssistantSession.isSignInProblem(problem))
            #expect(problem.contains("not a ChatGPT account"))
        }

        var answers = FakeLine.standard
        answers["account/read"] = ["account": ["type": "apiKey"], "requiresOpenaiAuth": true]
        let setup = Setup(FakeLine(answers: answers))
        let error = await #expect(throws: AssistantSetupError.self) { try await setup.transport.start(progress: { _ in }) }
        #expect(error?.message.hasPrefix("Codex on this Mac is signed in with an API key, not a ChatGPT account.") == true)
        #expect(error?.message.contains("codex logout") == true)
        #expect(setup.line.stopped && setup.line.requests("model/list").isEmpty)
    }

    @Test func aCodexThatNeverAnswersFailsToStart() async throws {
        let line = FakeLine()
        line.held = ["account/read"]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-silent-\(UUID().uuidString)", isDirectory: true)
        let transport = CodexTransport(line: line, defaults: UserDefaults(suiteName: "CodexTransportTests-silent")!, startTimeout: 0.05) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        let error = await #expect(throws: JSONRPCError.self) { try await transport.start(progress: { _ in }) }
        #expect(error?.message.hasPrefix("Codex did not answer.") == true)
        #expect(line.stopped && !FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func messagesSentBeforeTheThreadWaitForIt() async throws {
        let line = FakeLine()
        line.held = ["thread/start"]
        let setup = Setup(line)
        try await setup.transport.start(progress: { _ in })
        setup.transport.send(["type": "start", "systemPrompt": "S"])
        setup.transport.send(["type": "user", "text": "First"])
        await eventually(within: 10) { !line.requests("thread/start").isEmpty }
        #expect(line.requests("turn/start").isEmpty)
        line.answer("thread/start")
        await eventually(within: 10) { !line.requests("turn/start").isEmpty }
        let turn = line.params("turn/start")
        #expect(turn["threadId"] as? String == "t1")
        #expect((turn["input"] as? [[String: Any]])?.first?["text"] as? String == "First")
    }

    /// Starting the thread has a deadline too: the turn waiting for it ends in one error and
    /// done, and the line is ended (Codex stopped, `onClose(nil)`, so the session reports
    /// nothing more and the next message starts a fresh Codex). A late answer starts nothing.
    @Test func aThreadThatNeverStartsEndsTheLine() async throws {
        let line = FakeLine()
        line.held = ["thread/start"]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-stuck-\(UUID().uuidString)", isDirectory: true)
        let suite = "CodexTransportTests-\(UUID().uuidString)"
        let transport = CodexTransport(line: line, defaults: UserDefaults(suiteName: suite)!, threadTimeout: 0.2) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        defer {
            UserDefaults().removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        var messages: [[String: Any]] = []
        var closes: [String?] = []
        transport.onMessage = { messages.append($0) }
        transport.onClose = { closes.append($0) }
        try await transport.start(progress: { _ in })
        transport.send(["type": "start", "systemPrompt": "S"])
        transport.send(["type": "user", "text": "First"])
        await eventually(within: 10) { !closes.isEmpty }
        #expect(messages.compactMap { $0["type"] as? String } == ["error", "done"])
        #expect((messages.first?["message"] as? String)?.hasPrefix("Codex did not start a conversation.") == true)
        #expect(closes.count == 1 && closes.first! == nil)
        #expect(line.stopped && !FileManager.default.fileExists(atPath: folder.path))
        // The process saying it ended, a late answer and a later message all say nothing more.
        line.onClose?(1, "killed")
        line.answer("thread/start")
        transport.send(["type": "user", "text": "Again"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(messages.compactMap { $0["type"] as? String } == ["error", "done"])
        #expect(closes.count == 1)
        #expect(line.requests("turn/start").isEmpty)
    }

    /// `thread/start` answered with an error ends the line the same way.
    @Test func aThreadStartErrorEndsTheLine() async throws {
        let line = FakeLine()
        line.held = ["thread/start"]
        let setup = Setup(line)
        try await setup.transport.start(progress: { _ in })
        setup.transport.send(["type": "start", "systemPrompt": "S"])
        setup.transport.send(["type": "user", "text": "First"])
        await eventually(within: 10) { !line.requests("thread/start").isEmpty }
        let id = try #require(line.requests("thread/start").last?["id"])
        line.onLine?(["id": id, "error": ["code": -32600, "message": "No threads today."]])
        await eventually(within: 10) { !setup.closes.isEmpty }
        #expect(setup.types == ["error", "done"])
        #expect(setup.messages.first?["message"] as? String == "No threads today.")
        #expect(setup.closes.count == 1 && setup.closes.first! == nil)
        #expect(line.stopped && !FileManager.default.fileExists(atPath: setup.folder.path))
        setup.transport.send(["type": "user", "text": "Again"])
        #expect(setup.types == ["error", "done"])
    }

    /// With no turn waiting, the error is still said once, with no done, and the line ends.
    @Test func aThreadThatFailsWithNoTurnWaitingSaysSoOnce() async throws {
        let line = FakeLine()
        line.held = ["thread/start"]
        let setup = Setup(line)
        try await setup.transport.start(progress: { _ in })
        setup.transport.send(["type": "start", "systemPrompt": "S"])
        await eventually(within: 10) { !line.requests("thread/start").isEmpty }
        let id = try #require(line.requests("thread/start").last?["id"])
        line.onLine?(["id": id, "error": ["code": -32600, "message": "No threads today."]])
        await eventually(within: 10) { !setup.closes.isEmpty }
        #expect(setup.types == ["error"])
        #expect(setup.closes.count == 1 && line.stopped)
    }

    @Test func textAndThinkingBecomeTheSidecarsMessages() async throws {
        let setup = Setup()
        try await setup.opened()
        await setup.turning()
        let line = setup.line
        line.say("item/started", ["threadId": "t1", "turnId": "u1", "item": ["type": "reasoning", "id": "r1"]])
        line.say("item/reasoning/summaryTextDelta", ["threadId": "t1", "itemId": "r1", "delta": "Looking", "summaryIndex": 0])
        line.say("item/reasoning/summaryPartAdded", ["threadId": "t1", "itemId": "r1", "summaryIndex": 1])
        line.say("item/reasoning/summaryTextDelta", ["threadId": "t1", "itemId": "r1", "delta": "Done", "summaryIndex": 1])
        line.say("item/agentMessage/delta", ["threadId": "t1", "itemId": "m1", "delta": "Hello"])
        line.say("item/agentMessage/delta", ["threadId": "t1", "itemId": "m1", "delta": " there."])
        line.say("item/agentMessage/delta", ["threadId": "t1", "itemId": "m2", "delta": "Second."])
        // Another thread's words (an agent Codex started) are not this chat's.
        line.say("item/agentMessage/delta", ["threadId": "other", "itemId": "x", "delta": "Nope"])
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])
        let after = Array(setup.messages.drop { $0["type"] as? String != "thinking" })
        #expect(after.compactMap { $0["type"] as? String } == ["thinking", "thought", "thought", "thought", "text", "text", "text", "text", "done"])
        #expect(setup.text == "Hello there.\n\nSecond.")
        #expect(after.filter { $0["type"] as? String == "thought" }.compactMap { $0["delta"] as? String }.joined() == "Looking\n\nDone")
    }

    @Test func aToolCallGoesToTheAppAndItsAnswerBackWithItsPicture() async throws {
        let setup = Setup()
        try await setup.opened()
        await setup.turning()
        let line = setup.line
        line.say("item/started", ["threadId": "t1", "turnId": "u1", "item": [
            "type": "dynamicToolCall", "id": "call-1", "tool": "view_prototype", "arguments": [:] as [String: Any], "status": "inProgress",
        ]])
        line.ask(0, "item/tool/call", ["threadId": "t1", "turnId": "u1", "callId": "call-1", "tool": "view_prototype", "arguments": ["seconds": 1]])
        let start = try #require(setup.messages.first { $0["type"] as? String == "tool_start" })
        #expect(start["name"] as? String == "view_prototype" && start["useId"] as? String == "call-1")
        let call = try #require(setup.messages.first { $0["type"] as? String == "tool_call" })
        #expect(call["id"] as? String == "call-1" && call["useId"] as? String == "call-1" && call["name"] as? String == "view_prototype")
        #expect((call["input"] as? [String: Any])?["seconds"] as? Int == 1)

        setup.transport.send(["type": "tool_result", "id": "call-1", "text": "Drawn.", "images": ["QUJD"], "imageMediaTypes": ["image/png"]])
        let reply = try #require(line.reply(to: 0))
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["success"] as? Bool == true)
        let items = result["contentItems"] as? [[String: Any]] ?? []
        #expect(items.first?["type"] as? String == "inputText" && items.first?["text"] as? String == "Drawn.")
        #expect(items.last?["type"] as? String == "inputImage" && items.last?["imageUrl"] as? String == "data:image/png;base64,QUJD")

        // An error goes back as one.
        line.ask(1, "item/tool/call", ["threadId": "t1", "turnId": "u1", "callId": "call-2", "tool": "edit_document", "arguments": [:] as [String: Any]])
        setup.transport.send(["type": "tool_result", "id": "call-2", "text": "No such view.", "isError": true])
        #expect((line.reply(to: 1)?["result"] as? [String: Any])?["success"] as? Bool == false)
    }

    @Test func codexCanInspectFramesFromTheActualPrototypeRecorder() async throws {
        let setup = Setup()
        let session = AssistantSession(store: DocumentStore()) { setup.transport }
        defer { session.close() }
        await session.send("Watch the transition")
        let line = setup.line
        await eventually { !line.requests("turn/start").isEmpty }
        let tools = try #require(line.params("thread/start")["dynamicTools"] as? [[String: Any]])
        #expect(tools.contains { $0["name"] as? String == "record_prototype" })
        line.ask(7, "item/tool/call", [
            "threadId": "t1", "turnId": "u1", "callId": "capture", "tool": "record_prototype",
            "arguments": ["seconds": 0.4, "samples": 3],
        ])
        await eventually { line.reply(to: 7) != nil }
        let result = try #require(line.reply(to: 7)?["result"] as? [String: Any])
        let items = try #require(result["contentItems"] as? [[String: Any]])
        #expect(items.map { $0["type"] as? String } == ["inputText", "inputImage", "inputImage", "inputImage"])
        #expect((items.first?["text"] as? String)?.contains("0.000s, 0.200s, 0.400s") == true)
        #expect(items.dropFirst().allSatisfy { ($0["imageUrl"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true })
    }

    @Test func everyApprovalIsDeclinedAndUnknownRequestsRefused() async throws {
        let setup = Setup()
        try await setup.opened()
        let line = setup.line
        line.ask(10, "item/commandExecution/requestApproval", ["threadId": "t1", "command": "rm -rf /"])
        line.ask(11, "item/fileChange/requestApproval", ["threadId": "t1"])
        line.ask(12, "execCommandApproval", [:])
        line.ask(13, "applyPatchApproval", [:])
        line.ask(14, "item/permissions/requestApproval", ["threadId": "t1"])
        line.ask(15, "mcpServer/elicitation/request", ["threadId": "t1"])
        line.ask(16, "item/tool/requestUserInput", ["threadId": "t1"])
        line.ask(17, "account/chatgptAuthTokens/refresh", [:])
        func result(_ id: Int) -> [String: Any]? { line.reply(to: id)?["result"] as? [String: Any] }
        #expect(result(10)?["decision"] as? String == "decline")
        #expect(result(11)?["decision"] as? String == "decline")
        #expect((result(12)?["decision"] as? [String: Any])?["denied"] != nil)
        #expect((result(13)?["decision"] as? [String: Any])?["denied"] != nil)
        #expect((result(14)?["permissions"] as? [String: Any])?.isEmpty == true)
        #expect(result(15)?["action"] as? String == "decline")
        #expect((result(16)?["answers"] as? [String: Any])?.isEmpty == true)
        #expect(line.reply(to: 17)?["error"] != nil)
        #expect(!setup.types.contains("tool_call"))
    }

    @Test func interruptStopsTheTurnAndReleasesWaitingCalls() async throws {
        let setup = Setup()
        try await setup.opened()
        await setup.turning()
        let line = setup.line
        line.ask(3, "item/tool/call", ["threadId": "t1", "turnId": "u1", "callId": "c", "tool": "get_document", "arguments": [:] as [String: Any]])
        setup.transport.send(["type": "interrupt"])
        let released = try #require(line.reply(to: 3)?["result"] as? [String: Any])
        #expect(released["success"] as? Bool == false)
        #expect((released["contentItems"] as? [[String: Any]])?.first?["text"] as? String == "Stopped by the user.")
        await eventually(within: 10) { !line.requests("turn/interrupt").isEmpty }
        #expect(line.params("turn/interrupt")["turnId"] as? String == "u1")
        #expect(line.params("turn/interrupt")["threadId"] as? String == "t1")
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "interrupted", "items": [] as [Any]]])
        #expect(setup.types.last == "done" && !setup.types.contains("error"))
        // A late answer for the released call goes nowhere.
        let count = line.written.count
        setup.transport.send(["type": "tool_result", "id": "c", "text": "late"])
        #expect(line.written.count == count)
    }

    @Test func aFailedTurnIsAnErrorThenDone() async throws {
        let setup = Setup()
        try await setup.opened()
        await setup.turning()
        setup.line.say("turn/completed", ["threadId": "t1", "turn": [
            "id": "u1", "status": "failed", "items": [] as [Any], "error": ["message": "Usage limit reached."],
        ]])
        #expect(Array(setup.types.suffix(2)) == ["error", "done"])
        #expect(setup.messages.last { $0["type"] as? String == "error" }?["message"] as? String == "Usage limit reached.")
    }

    @Test func effortIsTheNearestTheModelTakesAndFastFollowsTheNextTurn() async throws {
        let setup = Setup()
        try await setup.opened(["type": "start", "systemPrompt": "S", "model": "gpt-a", "effort": "max"])
        let line = setup.line
        #expect(line.params("thread/start")["serviceTier"] == nil)
        setup.transport.send(["type": "fast", "on": true])
        await setup.turning()
        #expect(line.params("turn/start")["effort"] as? String == "xhigh")
        #expect(line.params("turn/start")["serviceTier"] as? String == "priority")
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])
        setup.transport.send(["type": "effort", "effort": NSNull()])
        setup.transport.send(["type": "fast", "on": false])
        setup.transport.send(["type": "user", "text": "Again", "images": [["label": "A picture:", "data": "QUJD", "mediaType": "image/png"]]])
        await eventually(within: 10) { line.requests("turn/start").count == 2 }
        let second = line.params("turn/start")
        // A turn's effort stays for the turns after it: Default asks for the thread's own again.
        #expect(second["effort"] as? String == "medium" && second["serviceTier"] as? String == "default")
        let input = second["input"] as? [[String: Any]] ?? []
        #expect(input.compactMap { $0["type"] as? String } == ["text", "text", "localImage"])
        let path = try #require(input.last?["path"] as? String)
        #expect(path.hasPrefix(setup.folder.path) && path.hasSuffix(".png"))
        #expect(FileManager.default.contents(atPath: path) == Data("ABC".utf8))
        setup.transport.stop()
        #expect(line.stopped && !FileManager.default.fileExists(atPath: setup.folder.path))
    }

    /// A thread that does not say its effort falls back on the model's default.
    @Test func defaultEffortIsTheModelsWhenTheThreadDoesNotSay() async throws {
        var answers = FakeLine.standard
        answers["thread/start"] = ["thread": ["id": "t1"], "model": "gpt-a"]
        let setup = Setup(FakeLine(answers: answers))
        try await setup.opened(["type": "start", "systemPrompt": "S", "model": "gpt-a"])
        await setup.turning()
        #expect(setup.line.params("turn/start")["effort"] as? String == "high")
    }

    @Test func aMessageWhileATurnRunsSteersIt() async throws {
        let setup = Setup()
        try await setup.opened()
        await setup.turning()
        setup.transport.send(["type": "user", "text": "Also blue"])
        await eventually(within: 10) { !setup.line.requests("turn/steer").isEmpty }
        let steer = setup.line.params("turn/steer")
        #expect(steer["expectedTurnId"] as? String == "u1")
        #expect((steer["input"] as? [[String: Any]])?.first?["text"] as? String == "Also blue")
        #expect(setup.line.requests("turn/start").count == 1)
    }

    /// The real pipes, with a shell script answering as the app server would.
    @Test func aConversationRunsOverAProgramsPipes() async throws {
        // JSONSerialization writes a slash as `\/`, so methods are matched by their first word.
        let script = #"""
        while IFS= read -r line; do
          case "$line" in
            *'"method":"initialize"'*) echo '{"id":1,"result":{"userAgent":"fake"}}' ;;
            *'"method":"account'*) echo '{"id":2,"result":{"account":{"type":"chatgpt","email":null,"planType":"plus"},"requiresOpenaiAuth":true}}' ;;
            *'"method":"model'*) echo '{"id":3,"result":{"data":[{"id":"gpt-z","model":"gpt-z","supportedReasoningEfforts":[]}]}}' ;;
            *'"method":"thread'*) echo '{"id":4,"result":{"thread":{"id":"t1"},"model":"gpt-z"}}' ;;
            *'"method":"turn'*)
              echo '{"id":5,"result":{"turn":{"id":"u1","status":"inProgress","items":[]}}}'
              echo '{"method":"item/agentMessage/delta","params":{"threadId":"t1","turnId":"u1","itemId":"m","delta":"Hi from the pipe."}}'
              echo '{"method":"turn/completed","params":{"threadId":"t1","turn":{"id":"u1","status":"completed","items":[]}}}'
              break ;;
          esac
        done
        echo "bye" >&2
        exit 4
        """#
        let line = CodexProcessLine { _ in (URL(fileURLWithPath: "/bin/sh"), ["-c", script], nil) }
        let suite = "CodexTransportTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-pipe-\(UUID().uuidString)", isDirectory: true)
        let transport = CodexTransport(line: line, defaults: defaults) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        var messages: [[String: Any]] = []
        var closes: [String?] = []
        transport.onMessage = { messages.append($0) }
        transport.onClose = { closes.append($0) }
        try await transport.start(progress: { _ in })
        #expect(defaults.string(forKey: AssistantSettings.codexModelsKey) == "gpt-z")
        transport.send(["type": "start", "systemPrompt": "S"])
        transport.send(["type": "user", "text": "Hello"])
        await eventually(within: 60) { messages.contains { $0["type"] as? String == "done" } }
        let types = messages.compactMap { $0["type"] as? String }
        #expect(types == ["model", "text", "done"])
        #expect(messages[1]["delta"] as? String == "Hi from the pipe.")
        // The program ending by itself, not stopped, is a problem with what it said.
        await eventually(within: 60) { !closes.isEmpty }
        #expect(closes == ["bye"])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        defaults.removePersistentDomain(forName: suite)
    }

    @Test func tokenUsageNotificationsEmitUsageMessages() async throws {
        let line = FakeLine()
        let suite = "CodexTransportTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-usage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = CodexTransport(line: line, defaults: defaults) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        var messages: [[String: Any]] = []
        transport.onMessage = { messages.append($0) }
        try await transport.start(progress: { _ in })
        transport.send(["type": "start", "systemPrompt": "S", "model": "gpt-a"])
        await eventually { messages.contains { $0["type"] as? String == "model" } }
        line.onLine?([
            "method": "thread/tokenUsage/updated",
            "params": [
                "threadId": "t1",
                "tokenUsage": [
                    "modelContextWindow": 400_000,
                    "last": [
                        "inputTokens": 45_000,
                        "cachedInputTokens": 20_000,
                        "outputTokens": 1_200,
                        "totalTokens": 46_200,
                    ],
                ],
            ],
        ])
        let usage = try #require(messages.last { $0["type"] as? String == "usage" })
        #expect(usage["used"] as? Int == 46_200)
        #expect(usage["input"] as? Int == 45_000)
        #expect(usage["cached"] as? Int == 20_000)
        #expect(usage["output"] as? Int == 1_200)
        #expect(usage["limit"] as? Int == 400_000)

        // Cumulative `total` without per-request `last` must not overwrite context occupancy.
        let countBefore = messages.count { $0["type"] as? String == "usage" }
        line.onLine?([
            "method": "thread/tokenUsage/updated",
            "params": [
                "threadId": "t1",
                "tokenUsage": [
                    "modelContextWindow": 400_000,
                    "total": ["inputTokens": 900_000, "outputTokens": 50_000, "totalTokens": 950_000],
                ],
            ],
        ])
        #expect(messages.count { $0["type"] as? String == "usage" } == countBefore)
        transport.stop()
    }
}
