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
                ],
                ["id": "gpt-b", "model": "gpt-b", "supportedReasoningEfforts": [["reasoningEffort": "medium"]]],
            ]],
            "thread/start": ["thread": ["id": "t1"], "model": "gpt-a"],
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

    @Test func codexIsStartedWithItsOwnToolsAndThePersonsServersOff() {
        let list = #"""
        [{"name":"xcode","transport":{"type":"stdio","command":"xcrun"}},{"name":"chrome-devtools","transport":{"type":"stdio"}},
         {"name":"vercel","transport":{"type":"streamable_http","url":"https://x"}},{"name":"odd.name"},{"name":"has space"}]
        """#
        let servers = CodexTransport.serverSettings(inList: list)
        // Each server off, with a placeholder of its kind, so one a plugin brings is still a valid entry.
        #expect(servers == [
            "mcp_servers.xcode.enabled=false", #"mcp_servers.xcode.command="false""#,
            "mcp_servers.chrome-devtools.enabled=false", #"mcp_servers.chrome-devtools.command="false""#,
            "mcp_servers.vercel.enabled=false", #"mcp_servers.vercel.url="http://127.0.0.1:9/""#,
        ])
        let arguments = CodexTransport.arguments(turningOff: servers)
        #expect(arguments.suffix(3) == ["app-server", "--listen", "stdio://"])
        let settings = stride(from: 1, to: arguments.count - 3, by: 2).map { arguments[$0] }
        #expect(stride(from: 0, to: arguments.count - 3, by: 2).allSatisfy { arguments[$0] == "-c" })
        #expect(settings.contains(#"web_search="disabled""#))
        for feature in ["shell_tool", "unified_exec", "view_image", "apps", "plugins", "multi_agent", "computer_use"] {
            #expect(settings.contains("features.\(feature)=false"))
        }
        #expect(settings.contains("mcp_servers.xcode.enabled=false") && settings.contains("mcp_servers.chrome-devtools.enabled=false"))
        #expect(CodexTransport.serverSettings(inList: "not json").isEmpty)
    }

    /// The whole of a long listing is read, not only its end.
    @Test func aProgramsWholeOutputIsRead() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-out-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = #"printf '['; i=0; while [ $i -lt 3000 ]; do printf '{"name":"s%d"},' $i; i=$((i+1)); done; printf '{"name":"last"}]'"#
        let text = await CodexProcessLine.output(of: URL(fileURLWithPath: "/bin/sh"), ["-c", script], in: folder, environment: [:])
        #expect(text.count > 40_000 && text.hasPrefix("[") && text.hasSuffix("]"))
        #expect(CodexTransport.serverSettings(inList: text).count == 3001 * 2)
        let failed = await CodexProcessLine.output(of: URL(fileURLWithPath: "/bin/sh"), ["-c", "echo no; exit 2"], in: folder, environment: [:])
        #expect(failed.isEmpty)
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
        #expect(second["effort"] == nil && second["serviceTier"] as? String == "default")
        let input = second["input"] as? [[String: Any]] ?? []
        #expect(input.compactMap { $0["type"] as? String } == ["text", "text", "localImage"])
        let path = try #require(input.last?["path"] as? String)
        #expect(path.hasPrefix(setup.folder.path) && path.hasSuffix(".png"))
        #expect(FileManager.default.contents(atPath: path) == Data("ABC".utf8))
        setup.transport.stop()
        #expect(line.stopped && !FileManager.default.fileExists(atPath: setup.folder.path))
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
}
