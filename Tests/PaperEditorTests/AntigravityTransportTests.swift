import Foundation
import Testing
@testable import PaperEditor

/// The line to Antigravity's `agy acp`, played with canned Agent Client Protocol messages:
/// never the real program, which these tests do not need.
@MainActor
struct AntigravityTransportTests {
    /// Stands in for the program: keeps what is written to it, and answers as a test says.
    final class FakeLine: AntigravityLine {
        var onLine: (([String: Any]) -> Void)?
        var onClose: ((Int32, String) -> Void)?
        var sent: [[String: Any]] = []
        var launched: (program: URL, arguments: [String], directory: URL?)?
        var stopped = false
        private var answered: Set<Int> = []

        func launch(_ executable: URL, arguments: [String], in directory: URL?, environment: [String: String]?) throws {
            launched = (executable, arguments, directory)
        }

        func send(_ object: [String: Any]) { sent.append(object) }
        /// Stopping ends the program at once: whatever waits on it is let go.
        func stop() {
            guard !stopped else { return }
            stopped = true
            onClose?(0, "")
        }

        /// The first request of `method` not yet answered, once it has been written. One that
        /// never comes ends the program, so nothing in the test waits on it for ever.
        func request(_ method: String) async -> [String: Any]? {
            var found: [String: Any]?
            let came = await eventually(within: 60) {
                found = self.sent.first { $0["method"] as? String == method && ($0["id"] as? Int).map { !self.answered.contains($0) } == true }
                return found != nil
            }
            if !came { stop() }
            return found
        }

        /// Answers the first waiting request of `method`, returning what it asked.
        @discardableResult
        func answer(_ method: String, _ result: [String: Any]) async -> [String: Any]? {
            guard let request = await request(method), let id = request["id"] as? Int else {
                Issue.record("no \(method) was sent")
                return nil
            }
            answered.insert(id)
            onLine?(["jsonrpc": "2.0", "id": id, "result": result])
            return request["params"] as? [String: Any]
        }

        func refuse(_ method: String, code: Int, message: String) async {
            guard let request = await request(method), let id = request["id"] as? Int else {
                Issue.record("no \(method) was sent")
                return
            }
            answered.insert(id)
            onLine?(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
        }

        func update(_ update: [String: Any]) {
            onLine?(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": "s1", "update": update]])
        }

        /// The answer written to a request the program made.
        func reply(to id: Int) -> [String: Any]? {
            sent.last { $0["id"] as? Int == id && $0["method"] == nil }
        }
    }

    final class Harness {
        let line = FakeLine()
        let transport: AntigravityTransport
        let folder: URL
        let defaults: UserDefaults
        let suite = "AntigravityTransportTests.\(UUID().uuidString)"
        var messages: [[String: Any]] = []
        var closed: [String?] = []

        init(setupTimeout: TimeInterval = 45) {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("agy-\(UUID().uuidString)", isDirectory: true)
            defaults = UserDefaults(suiteName: suite)!
            let folder = folder
            transport = AntigravityTransport(
                line: line,
                findProgram: { URL(fileURLWithPath: "/usr/local/bin/agy") },
                makeFolder: {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    return folder
                },
                defaults: defaults,
                toolServer: ChatToolServer(pretendPort: 4999),
                setupTimeout: setupTimeout
            )
            transport.onMessage = { [weak self] in self?.messages.append($0) }
            transport.onClose = { [weak self] in self?.closed.append($0) }
        }

        func types() -> [String] { messages.compactMap { $0["type"] as? String } }

        /// Started, the program having said hello.
        func start(images: Bool = true) async throws {
            let starting = Task { try await transport.start { _ in } }
            await line.answer("initialize", ["protocolVersion": 1, "agentCapabilities": ["promptCapabilities": ["image": images], "mcpCapabilities": ["http": true]]])
            try await starting.value
        }

        /// Started, with a session.
        func open(_ start: [String: Any] = [:], options: [[String: Any]] = []) async throws {
            try await self.start()
            transport.send(["type": "start", "systemPrompt": "Be brief."].merging(start) { $1 })
            await line.answer("session/new", ["sessionId": "s1", "configOptions": options])
            #expect(await eventually(within: 60) { self.types().contains("model") || self.transport.sessionID != nil })
        }

        func finish() {
            transport.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func decode(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func theSessionGetsThePromptAndTheChatsToolServer() async throws {
        let harness = Harness()
        defer { harness.finish() }
        let line = harness.line
        // Sent before the program has even said hello: kept, in order.
        let starting = Task { try await harness.transport.start { _ in } }
        let initialize = await line.request("initialize")
        let params = try #require(initialize?["params"] as? [String: Any])
        #expect(params["protocolVersion"] as? Int == 1)
        let capabilities = try #require(params["clientCapabilities"] as? [String: Any])
        #expect(capabilities["terminal"] as? Bool == false)
        #expect((capabilities["fs"] as? [String: Any])?["readTextFile"] as? Bool == false)
        #expect(initialize?["jsonrpc"] as? String == "2.0")
        #expect(line.launched?.arguments == ["acp", "--process-per-session", "--disable-telemetry", "--sandbox", "--agent", "tango-chat"])
        #expect(line.launched?.directory == harness.folder)

        harness.transport.send(["type": "start", "systemPrompt": "You design.", "model": "gemini-4-argon", "effort": "xhigh", "questions": true])
        harness.transport.send(["type": "user", "text": "Make a button", "images": [["label": "Sketch", "data": "aGk=", "mediaType": "image/png"]]])
        await line.answer("initialize", ["protocolVersion": 1, "agentCapabilities": ["promptCapabilities": ["image": true]]])
        try await starting.value

        let new = try #require(await line.answer("session/new", [
            "sessionId": "s1",
            "configOptions": [
                ["id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "gemini-3.8-flash",
                 "options": [["group": "Gemini", "name": "Gemini", "options": [
                    ["value": "gemini-3.8-flash", "name": "Flash"], ["value": "gemini-4-argon-preview", "name": "Argon"],
                 ]]]],
                ["id": "thinking", "name": "Thinking level", "category": "thought_level", "type": "select", "currentValue": "low",
                 "options": [["value": "low", "name": "Low"], ["value": "high", "name": "High"], ["value": "extra", "name": "Extra"], ["value": "max", "name": "Max"]]],
            ],
        ]))
        // The system prompt is the body of the chat's own agent, which has no built-in tools
        // and none of the program's own prompt; AGENTS.md has it too, should the agent not be found.
        let agent = try String(contentsOf: harness.folder.appendingPathComponent(".agents/agents/tango-chat.md"), encoding: .utf8)
        #expect(agent.hasPrefix("---\nname: tango-chat\n"))
        #expect(agent.contains("\nexcludeDefaultComponents: true\ntools: []\n---\n"))
        #expect(agent.hasSuffix("\nYou design.\n"))
        #expect(try String(contentsOf: harness.folder.appendingPathComponent("AGENTS.md"), encoding: .utf8) == "You design.")
        #expect(new["cwd"] as? String == harness.folder.path)
        let server = try #require((new["mcpServers"] as? [[String: Any]])?.first)
        #expect(server["type"] as? String == "http" && server["name"] as? String == "tango")
        #expect(server["url"] as? String == "http://127.0.0.1:\(try #require(harness.transport.toolServer.port))/mcp")
        let header = try #require((server["headers"] as? [[String: Any]])?.first)
        #expect(header["name"] as? String == "Authorization")
        #expect(header["value"] as? String == "Bearer \(harness.transport.toolServer.token)")
        // The chat's tools, with ask_user since the chat asks questions.
        #expect(harness.transport.toolServer.tools.contains { $0["name"] as? String == "ask_user" })

        // The models are kept for the menu; the one asked for is chosen by its prefix.
        let model = try #require(await line.answer("session/set_config_option", ["configOptions": [
            ["id": "model", "category": "model", "currentValue": "gemini-4-argon-preview", "options": [["value": "gemini-4-argon-preview"]]],
            ["id": "thinking", "category": "thought_level", "currentValue": "low", "options": [["value": "low", "name": "Low"], ["value": "extra", "name": "Extra"]]],
        ]]))
        #expect(harness.defaults.string(forKey: AssistantSettings.antigravityModelsKey) == "gemini-3.8-flash\ngemini-4-argon-preview")
        #expect(model["configId"] as? String == "model" && model["value"] as? String == "gemini-4-argon-preview" && model["sessionId"] as? String == "s1")
        let thinking = try #require(await line.answer("session/set_config_option", ["configOptions": [
            ["id": "model", "category": "model", "currentValue": "gemini-4-argon-preview", "options": [["value": "gemini-4-argon-preview"]]],
            ["id": "thinking", "category": "thought_level", "currentValue": "extra", "options": [["value": "low", "name": "Low"], ["value": "extra", "name": "Extra"]]],
        ]]))
        #expect(thinking["configId"] as? String == "thinking" && thinking["value"] as? String == "extra")
        #expect(await eventually(within: 60) { harness.types() == ["model"] })
        #expect(harness.messages.first?["model"] as? String == "gemini-4-argon-preview")

        // The message sent early is the first prompt.
        let prompt = try #require(await line.request("session/prompt")?["params"] as? [String: Any])
        let blocks = try #require(prompt["prompt"] as? [[String: Any]])
        #expect(blocks.first?["text"] as? String == "Make a button")
        #expect(blocks.last?["type"] as? String == "image" && blocks.last?["data"] as? String == "aGk=" && blocks.last?["mimeType"] as? String == "image/png")
    }

    @Test func textAndThoughtsAreTheAssistantsMessages() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.open()
        harness.transport.send(["type": "user", "text": "Hi"])
        _ = await harness.line.request("session/prompt")
        harness.line.update(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "Hmm"]])
        harness.line.update(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": " yes"]])
        harness.line.update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hello"]])
        harness.line.update(["sessionUpdate": "plan", "entries": []])
        await harness.line.answer("session/prompt", ["stopReason": "end_turn"])
        #expect(await eventually(within: 60) { harness.types().last == "done" })
        #expect(harness.types().filter { $0 != "model" } == ["thinking", "thought", "thought", "text", "done"])
        #expect(harness.messages.first { $0["type"] as? String == "text" }?["delta"] as? String == "Hello")

        // A refusal is said before the turn ends; the next turn thinks afresh.
        harness.messages = []
        harness.transport.send(["type": "user", "text": "Again"])
        _ = await harness.line.request("session/prompt")
        harness.line.update(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "No"]])
        await harness.line.answer("session/prompt", ["stopReason": "refusal"])
        #expect(await eventually(within: 60) { harness.types().last == "done" })
        #expect(harness.types() == ["thinking", "thought", "error", "done"])
    }

    @Test func aToolCallGoesToTheAppAndBack() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.open()
        harness.transport.send(["type": "user", "text": "Add a dot"])
        _ = await harness.line.request("session/prompt")
        let operations: [String: Any] = ["operations": [["op": "add_view", "kind": "ellipse"]]]
        // As agy 1.5.23 says it: its own name for the MCP tool, and a summary of its own as the input.
        harness.line.update([
            "sessionUpdate": "tool_call", "toolCallId": "tc1", "name": "mcp_tango_edit_document", "title": "Run mcp_tango_edit_document",
            "kind": "other", "status": "in_progress", "args": ["toolSummary": "Add a dot"], "rawInput": ["toolSummary": "Add a dot"],
        ])
        #expect(await eventually(within: 60) { harness.types().contains("tool_start") })
        let start = try #require(harness.messages.first { $0["type"] as? String == "tool_start" })
        #expect(start["name"] as? String == "edit_document" && start["useId"] as? String == "tc1")

        // The program asks for the call through the chat's MCP server.
        let server = harness.transport.toolServer
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": ["name": "edit_document", "arguments": operations]])
        let answered = Task { await server.handle(body) }
        #expect(await eventually(within: 60) { harness.types().contains("tool_call") })
        let call = try #require(harness.messages.first { $0["type"] as? String == "tool_call" })
        #expect(call["name"] as? String == "edit_document" && call["useId"] as? String == "tc1")
        #expect(((call["input"] as? [String: Any])?["operations"] as? [Any])?.count == 1)
        let id = try #require(call["id"] as? String)
        harness.transport.send(["type": "tool_result", "id": id, "text": "Added Dot.", "images": ["aGk="], "imageMediaTypes": ["image/png"], "isError": false])
        let reply = try decode(await answered.value)
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "Added Dot.")
        #expect(content.last?["data"] as? String == "aGk=" && content.last?["mimeType"] as? String == "image/png")
        #expect(result["isError"] as? Bool == false)
    }

    @Test func onlyTheChatsOwnToolsAreAllowed() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.open()
        let line = harness.line
        // What agy 1.5.23 offers for an MCP tool.
        let options: [[String: Any]] = [
            ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
            ["optionId": "deny", "name": "Deny", "kind": "reject_once"],
        ]
        func ask(_ id: Int, _ call: [String: Any], options: [[String: Any]] = options) -> [String: Any]? {
            line.onLine?(["jsonrpc": "2.0", "id": id, "method": "session/request_permission", "params": ["sessionId": "s1", "toolCall": call, "options": options]])
            return (line.reply(to: id)?["result"] as? [String: Any])?["outcome"] as? [String: Any]
        }
        func agy(_ id: String, _ name: String, kind: String = "other") -> [String: Any] {
            ["sessionUpdate": "tool_call", "toolCallId": id, "name": name, "title": "Run \(name)", "kind": kind, "status": "pending", "rawInput": ["toolSummary": "x"]]
        }
        // Announced first, then asked about by id alone. agy's own request ids are strings.
        line.update(agy("tc1", "mcp_tango_view_prototype"))
        line.onLine?(["jsonrpc": "2.0", "id": "jetski-acp-front:2", "method": "session/request_permission", "params": ["sessionId": "s1", "toolCall": ["toolCallId": "tc1"], "options": options]])
        let first = try #require(line.sent.last { $0["id"] as? String == "jetski-acp-front:2" })
        #expect(((first["result"] as? [String: Any])?["outcome"] as? [String: Any])?["optionId"] as? String == "allow")
        #expect(ask(2, agy("tc2", "mcp_tango_get_document"))?["optionId"] as? String == "allow")
        // The program's own tools are refused, however they are named or titled.
        #expect(ask(3, agy("tc3", "run_command", kind: "execute"))?["optionId"] as? String == "deny")
        #expect(ask(4, agy("tc4", "mcp_tango_get_document", kind: "execute"))?["optionId"] as? String == "deny")
        #expect(ask(5, agy("tc5", "read_file", kind: "read"))?["optionId"] as? String == "deny")
        #expect(ask(6, agy("tc6", "mcp_other_edit_document"))?["optionId"] as? String == "deny")
        #expect(ask(7, agy("tc7", "mcp_tango_delete_everything"))?["optionId"] as? String == "deny")
        // A title is the model's to influence: it is never what makes a call ours.
        #expect(ask(8, ["toolCallId": "tc8", "title": "mcp_tango_edit_document", "kind": "other"])?["optionId"] as? String == "deny")
        #expect(ask(9, ["toolCallId": "tc9", "name": "write_file", "title": "Run mcp_tango_edit_document", "kind": "other"])?["optionId"] as? String == "deny")
        #expect(ask(10, ["toolCallId": "tc10", "name": "edit_document", "kind": "other"])?["optionId"] as? String == "deny")
        // With no way to refuse offered, the request is cancelled.
        #expect(ask(11, agy("tc11", "search_web", kind: "fetch"), options: [options[0]])?["outcome"] as? String == "cancelled")
        // The chat's tool with only "always" on offer is not allowed for good.
        let always: [String: Any] = ["optionId": "always", "name": "Always", "kind": "allow_always"]
        #expect(ask(12, agy("tc12", "mcp_tango_undo"), options: [always, options[1]])?["optionId"] as? String == "deny")
        // Nothing but the chat's own calls was announced.
        #expect(harness.messages.filter { $0["type"] as? String == "tool_start" }.compactMap { $0["name"] as? String }
            == ["view_prototype", "get_document", "undo"])

        // Files and terminals are not this client's to give.
        line.onLine?(["jsonrpc": "2.0", "id": 20, "method": "fs/read_text_file", "params": ["path": "/etc/hosts"]])
        line.onLine?(["jsonrpc": "2.0", "id": 21, "method": "terminal/create", "params": ["command": "ls"]])
        #expect((line.reply(to: 20)?["error"] as? [String: Any])?["code"] as? Int == -32601)
        #expect((line.reply(to: 21)?["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test func stoppingCancelsAndReleasesWaitingCalls() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.open()
        harness.transport.send(["type": "user", "text": "Look"])
        _ = await harness.line.request("session/prompt")
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "view_prototype", "arguments": [:]]])
        let answered = Task { await harness.transport.toolServer.handle(body) }
        #expect(await eventually(within: 60) { harness.types().contains("tool_call") })
        // A call with nothing announced before it carries no useId.
        #expect(harness.messages.first { $0["type"] as? String == "tool_call" }?["useId"] == nil)
        harness.transport.send(["type": "interrupt"])
        let cancel = try #require(harness.line.sent.last { $0["method"] as? String == "session/cancel" })
        #expect(cancel["id"] == nil && (cancel["params"] as? [String: Any])?["sessionId"] as? String == "s1")
        let reply = try decode(await answered.value)
        let result = try #require(reply["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
        #expect((result["content"] as? [[String: Any]])?.first?["text"] as? String == "Stopped by the user.")
        await harness.line.answer("session/prompt", ["stopReason": "cancelled"])
        #expect(await eventually(within: 60) { harness.types().last == "done" })
        #expect(!harness.types().contains("error"))

        // Stopping ends the program and the server, and takes the chat's folder away.
        #expect(FileManager.default.fileExists(atPath: harness.folder.path))
        harness.transport.stop()
        #expect(harness.line.stopped)
        #expect(harness.transport.toolServer.port == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.folder.path))
        #expect(harness.closed.count == 1 && harness.closed[0] == nil)
    }

    @Test func notSignedInIsSaidPlainly() async throws {
        let refused = Harness()
        defer { refused.finish() }
        let starting = Task { try await refused.transport.start { _ in } }
        await refused.line.refuse("initialize", code: -32000, message: "Authentication required")
        do {
            try await starting.value
            Issue.record("started")
        } catch {
            #expect(error.localizedDescription == "Antigravity is not signed in on this Mac.")
        }
        #expect(refused.line.stopped)
        #expect(!FileManager.default.fileExists(atPath: refused.folder.path))

        // As agy 1.5.23 says it, when the session is asked for: an error message, the turn
        // waiting ends, and the line closes with nothing more said, so the next message
        // starts again (and finds a sign-in made meanwhile).
        let later = Harness()
        defer { later.finish() }
        try await later.start()
        later.transport.send(["type": "start", "systemPrompt": "x"])
        later.transport.send(["type": "user", "text": "Hi"])
        await later.line.refuse("session/new", code: -32000, message: "Authentication required")
        #expect(await eventually(within: 60) { later.types() == ["error", "done"] })
        #expect(later.messages[0]["message"] as? String == "Antigravity is not signed in on this Mac.")
        #expect(later.closed.count == 1 && later.closed[0] == nil)
        #expect(later.line.stopped)
        #expect(!FileManager.default.fileExists(atPath: later.folder.path))
        // Nothing more is answered on the line that closed.
        later.transport.send(["type": "user", "text": "Again"])
        #expect(later.types() == ["error", "done"])
        #expect(!later.line.sent.contains { $0["method"] as? String == "session/prompt" })

        // Another -32000 keeps its own words; with no turn waiting it is said alone.
        let other = Harness()
        defer { other.finish() }
        try await other.start()
        other.transport.send(["type": "start", "systemPrompt": "x"])
        await other.line.refuse("session/new", code: -32000, message: "Quota exhausted for this project")
        #expect(await eventually(within: 60) { other.types() == ["error"] && !other.closed.isEmpty })
        #expect(other.messages[0]["message"] as? String == "Quota exhausted for this project")
        #expect(other.closed == [nil])
        #expect(!AntigravityTransport.isSignedOut(JSONRPCError(code: -32000, message: "Internal error")))
        #expect(AntigravityTransport.isSignedOut(JSONRPCError(code: -32000, message: "Authentication required")))

        // A missing program says where to get it.
        let missing = AntigravityTransport(line: FakeLine(), findProgram: { nil }, makeFolder: { URL(fileURLWithPath: "/nonexistent") }, defaults: later.defaults)
        await #expect(throws: AssistantSetupError.self) { try await missing.start { _ in } }
    }

    @Test func stopBeforeThePromptIsSentSendsNothing() async throws {
        // Stop pressed while the session is being made: the message and the stop wait in turn.
        let early = Harness()
        defer { early.finish() }
        try await early.start()
        early.transport.send(["type": "start", "systemPrompt": "x"])
        early.transport.send(["type": "user", "text": "Delete everything"])
        early.transport.send(["type": "interrupt"])
        await early.line.answer("session/new", ["sessionId": "s1"])
        #expect(await eventually(within: 60) { early.types().contains("done") })
        #expect(early.types() == ["done"])
        #expect(!early.line.sent.contains { $0["method"] as? String == "session/prompt" })
        #expect(early.line.sent.contains { $0["method"] as? String == "session/cancel" })

        // Stop pressed while the thinking level is being set before the prompt.
        let during = Harness()
        defer { during.finish() }
        try await during.open(["effort": "low"], options: Self.agyOptions)
        await during.line.answer("session/set_config_option", ["configOptions": Self.agyOptions(thinking: "low")])
        during.transport.send(["type": "effort", "effort": "high"])
        during.transport.send(["type": "user", "text": "Delete everything"])
        _ = await during.line.request("session/set_config_option")
        during.transport.send(["type": "interrupt"])
        await during.line.answer("session/set_config_option", ["configOptions": Self.agyOptions(thinking: "high")])
        #expect(await eventually(within: 60) { during.types().contains("done") })
        #expect(during.types().filter { $0 != "model" } == ["done"])
        #expect(!during.line.sent.contains { $0["method"] as? String == "session/prompt" })

        // The next message is a turn of its own, sent as usual.
        during.transport.send(["type": "user", "text": "Hello"])
        let prompt = try #require(await during.line.request("session/prompt")?["params"] as? [String: Any])
        #expect((prompt["prompt"] as? [[String: Any]])?.first?["text"] as? String == "Hello")
    }

    @Test func aStoppedTurnWhoseSettingTimedOutEndsTheLine() async throws {
        // Stop pressed while the thinking level is being set, and agy never answers that.
        let harness = Harness(setupTimeout: 0.2)
        defer { harness.finish() }
        try await harness.open(options: Self.agyOptions)
        harness.transport.send(["type": "effort", "effort": "low"])
        harness.transport.send(["type": "user", "text": "Hi"])
        _ = await harness.line.request("session/set_config_option")
        harness.transport.send(["type": "interrupt"])
        // One done, no error for a turn the person stopped, and the line ends, so the next
        // message opens a new one instead of failing on the old.
        #expect(await eventually(within: 30) { !harness.closed.isEmpty })
        #expect(harness.types().filter { $0 != "model" } == ["done"])
        #expect(harness.closed == [nil])
        #expect(harness.line.stopped)
        #expect(!harness.line.sent.contains { $0["method"] as? String == "session/prompt" })
    }

    @Test func aSilentProgramIsGivenUp() async throws {
        // No answer to initialize.
        let hello = Harness(setupTimeout: 0.2)
        defer { hello.finish() }
        do {
            try await hello.transport.start { _ in }
            Issue.record("started")
        } catch {
            #expect(error.localizedDescription == AntigravityTransport.silent)
        }
        #expect(hello.line.stopped)

        // No answer to session/new: the turn waiting is told, and the line ends.
        let session = Harness(setupTimeout: 0.2)
        defer { session.finish() }
        let starting = Task { try await session.transport.start { _ in } }
        await session.line.answer("initialize", ["protocolVersion": 1])
        try await starting.value
        session.transport.send(["type": "start", "systemPrompt": "x"])
        session.transport.send(["type": "user", "text": "Hi"])
        #expect(await eventually(within: 30) { session.types() == ["error", "done"] })
        #expect(session.messages[0]["message"] as? String == AntigravityTransport.silent)
        #expect(session.closed == [nil])

        // A prompt waits as long as the person and the model take: no deadline on it.
        let turn = Harness(setupTimeout: 0.2)
        defer { turn.finish() }
        try await turn.open()
        turn.transport.send(["type": "user", "text": "Hi"])
        _ = await turn.line.request("session/prompt")
        try await Task.sleep(for: .seconds(0.6))
        #expect(turn.types().filter { $0 != "model" }.isEmpty && turn.closed.isEmpty)
        await turn.line.answer("session/prompt", ["stopReason": "end_turn"])
        #expect(await eventually(within: 30) { turn.types().last == "done" })
        #expect(!turn.types().contains("error"))

        // With nowhere to serve its tools from, the chat says so rather than waiting.
        let unserved = Harness()
        defer { unserved.finish() }
        try await unserved.start()
        unserved.transport.toolServer.stop()
        unserved.transport.send(["type": "start", "systemPrompt": "x"])
        unserved.transport.send(["type": "user", "text": "Hi"])
        #expect(await eventually(within: 30) { unserved.types() == ["error", "done"] })
        #expect(unserved.closed == [nil])
        #expect(!unserved.line.sent.contains { $0["method"] as? String == "session/new" })
    }

    /// The options agy 1.5.23 gives a session (its model list, less some).
    static func agyOptions(model: String = "gemini-4-neon", thinking: String = "high") -> [[String: Any]] {
        [
            ["id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": model, "options": [
                ["value": "gemini-4-neon", "name": "Gemini 4 Neon"], ["value": "gemini-4-carbon", "name": "Gemini 4 Carbon"],
                ["value": "gemini-pro-orchestrator-argon", "name": "Orchestrator (Argon)"], ["value": "claude-sonnet-5-5", "name": "Claude Sonnet 5.5"],
            ]],
            ["id": "thought_level", "name": "Thinking Level", "category": "thought_level", "type": "select", "currentValue": thinking, "options": [
                ["value": "low", "name": "Low"], ["value": "medium", "name": "Medium"], ["value": "high", "name": "High"], ["value": "xhigh", "name": "Extra"],
            ]],
            ["id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": "default", "options": [["value": "default", "name": "Default"]]],
        ]
    }

    static var agyOptions: [[String: Any]] { agyOptions() }

    @Test func thinkingSetBackToDefaultIsTheSessionsOwn() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.open(["effort": "low"], options: Self.agyOptions)
        let low = try #require(await harness.line.answer("session/set_config_option", ["configOptions": Self.agyOptions(thinking: "low")]))
        #expect(low["configId"] as? String == "thought_level" && low["value"] as? String == "low")

        // Default: the level the session started at.
        harness.transport.send(["type": "effort"])
        harness.transport.send(["type": "user", "text": "Hi"])
        let back = try #require(await harness.line.answer("session/set_config_option", ["configOptions": Self.agyOptions(thinking: "high")]))
        #expect(back["configId"] as? String == "thought_level" && back["value"] as? String == "high")
        await harness.line.answer("session/prompt", ["stopReason": "end_turn"])
        #expect(await eventually(within: 30) { harness.types().last == "done" })

        // Already there: nothing to set.
        harness.transport.send(["type": "user", "text": "Again"])
        _ = await harness.line.request("session/prompt")
        #expect(harness.line.sent.filter { $0["method"] as? String == "session/set_config_option" }.count == 2)
    }

    @Test func theModelSaidIsTheOneThatAnswers() async throws {
        // One the account does not offer: the program's own answers, and that is said once.
        let missing = Harness()
        defer { missing.finish() }
        try await missing.open(["model": "gemini-4-argon"], options: Self.agyOptions)
        #expect(await eventually(within: 30) { missing.types() == ["model", "error"] })
        #expect(missing.messages[0]["model"] as? String == "gemini-4-neon")
        #expect(missing.messages[1]["message"] as? String == "Antigravity does not offer gemini-4-argon on this account. It answers with gemini-4-neon.")
        #expect(!missing.line.sent.contains { $0["method"] as? String == "session/set_config_option" })
        #expect(missing.defaults.string(forKey: AssistantSettings.antigravityModelsKey)
            == "gemini-4-neon\ngemini-4-carbon\ngemini-pro-orchestrator-argon\nclaude-sonnet-5-5")

        // One the program refuses to choose: the same.
        let refused = Harness()
        defer { refused.finish() }
        try await refused.open(["model": "gemini-4-carbon"], options: Self.agyOptions)
        await refused.line.refuse("session/set_config_option", code: -32602, message: "Unknown model ID: gemini-4-carbon")
        #expect(await eventually(within: 30) { refused.types() == ["model", "error"] })
        #expect(refused.messages[0]["model"] as? String == "gemini-4-neon")

        // A level as `agy models` lists it is its model.
        let chosen = Harness()
        defer { chosen.finish() }
        try await chosen.open(["model": "gemini-4-carbon-high"], options: Self.agyOptions)
        let set = try #require(await chosen.line.answer("session/set_config_option", ["configOptions": Self.agyOptions(model: "gemini-4-carbon")]))
        #expect(set["value"] as? String == "gemini-4-carbon")
        #expect(await eventually(within: 30) { chosen.types() == ["model"] })
        #expect(chosen.messages[0]["model"] as? String == "gemini-4-carbon")
    }

    @Test func theModelsAreListedBeforeAnyChat() async throws {
        let harness = Harness()
        defer { harness.finish() }
        let listing = Task { await harness.transport.listModels() }
        await harness.line.answer("initialize", ["protocolVersion": 1, "agentCapabilities": [String: Any]()])
        let new = try #require(await harness.line.answer("session/new", ["sessionId": "s1", "configOptions": Self.agyOptions]))
        #expect(await listing.value)
        // No tools, and nothing sent to a model.
        #expect((new["mcpServers"] as? [Any])?.isEmpty == true)
        #expect(!harness.line.sent.contains { $0["method"] as? String == "session/prompt" })
        #expect(harness.defaults.string(forKey: AssistantSettings.antigravityModelsKey)?.hasPrefix("gemini-4-neon\ngemini-4-carbon") == true)
        #expect(harness.defaults.double(forKey: AntigravityTransport.refreshedKey) > 0)
        #expect(harness.line.stopped)
        #expect(!FileManager.default.fileExists(atPath: harness.folder.path))

        // Signed out: not ready, and nothing kept.
        let signedOut = Harness()
        defer { signedOut.finish() }
        let refusing = Task { await signedOut.transport.listModels() }
        await signedOut.line.answer("initialize", ["protocolVersion": 1])
        await signedOut.line.refuse("session/new", code: -32000, message: "Authentication required")
        #expect(await refusing.value == false)
        #expect(signedOut.defaults.string(forKey: AssistantSettings.antigravityModelsKey) == nil)
        #expect(signedOut.defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)

        // Silent: given up.
        let silent = Harness(setupTimeout: 0.2)
        defer { silent.finish() }
        #expect(await silent.transport.listModels() == false)
        #expect(silent.line.stopped)
    }

    @Test func theWelcomeProbeOpensASessionAtMostHourly() async {
        let suite = "AntigravityTransportTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var asked = 0
        let now = Date(timeIntervalSince1970: 1_000_000)
        let agy: @MainActor () async -> URL? = { URL(fileURLWithPath: "/usr/local/bin/agy") }
        #expect(await WelcomeAIStatus.probeAntigravity(defaults: defaults, now: now, find: agy) { _ in asked += 1; return false } == false)
        #expect(asked == 1)
        defaults.set(now.timeIntervalSince1970 - 600, forKey: AntigravityTransport.refreshedKey)
        #expect(await WelcomeAIStatus.probeAntigravity(defaults: defaults, now: now, find: agy) { _ in asked += 1; return false })
        #expect(asked == 1)
        defaults.set(now.timeIntervalSince1970 - 4000, forKey: AntigravityTransport.refreshedKey)
        #expect(await WelcomeAIStatus.probeAntigravity(defaults: defaults, now: now, find: agy) { _ in asked += 1; return true })
        #expect(asked == 2)

        // The hour counts only while agy can still be found: gone, it is forgotten.
        defaults.set(now.timeIntervalSince1970 - 600, forKey: AntigravityTransport.refreshedKey)
        #expect(await WelcomeAIStatus.probeAntigravity(defaults: defaults, now: now, find: { nil }) { _ in asked += 1; return true } == false)
        #expect(asked == 2)
        #expect(defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)
    }

    @Test func settingsAndWelcomeShareOneProbe() async {
        let suite = "AntigravityTransportTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        final class Gate { var asked = 0; var open = false }
        let gate = Gate()
        let refresh: @MainActor (UserDefaults) async -> Bool = { _ in
            gate.asked += 1
            while !gate.open { try? await Task.sleep(for: .milliseconds(2)) }
            return true
        }
        let agy: @MainActor () async -> URL? = { URL(fileURLWithPath: "/usr/local/bin/agy") }
        let first = Task { await WelcomeAIStatus.probeAntigravity(defaults: defaults, find: agy, refresh: refresh) }
        #expect(await eventually(within: 30) { gate.asked == 1 })
        // Asked while the first is still opening its session: it waits on that one.
        let second = Task { await WelcomeAIStatus.probeAntigravity(defaults: defaults, find: agy, refresh: refresh) }
        try? await Task.sleep(for: .milliseconds(50))
        gate.open = true
        #expect(await first.value)
        #expect(await second.value)
        #expect(gate.asked == 1)
        // Once it has ended, the next probe opens its own.
        #expect(await WelcomeAIStatus.probeAntigravity(defaults: defaults, find: agy, refresh: refresh))
        #expect(gate.asked == 2)
    }

    @Test func signedOutOrGoneForgetsTheReadyHour() async throws {
        // A chat whose session agy refuses for want of a sign-in.
        let chat = Harness()
        defer { chat.finish() }
        chat.defaults.set(Date().timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        try await chat.start()
        chat.transport.send(["type": "start", "systemPrompt": "x"])
        await chat.line.refuse("session/new", code: -32000, message: "Authentication required")
        #expect(await eventually(within: 30) { !chat.closed.isEmpty })
        #expect(chat.defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)

        // Another refusal leaves it.
        let other = Harness()
        defer { other.finish() }
        other.defaults.set(Date().timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        try await other.start()
        other.transport.send(["type": "start", "systemPrompt": "x"])
        await other.line.refuse("session/new", code: -32000, message: "Quota exhausted for this project")
        #expect(await eventually(within: 30) { !other.closed.isEmpty })
        #expect(other.defaults.object(forKey: AntigravityTransport.refreshedKey) != nil)

        // A listing signed out.
        let listing = Harness()
        defer { listing.finish() }
        listing.defaults.set(Date().timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        let refusing = Task { await listing.transport.listModels() }
        await listing.line.answer("initialize", ["protocolVersion": 1])
        await listing.line.refuse("session/new", code: -32000, message: "Authentication required")
        #expect(await refusing.value == false)
        #expect(listing.defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)

        // agy gone, for a chat and for a listing.
        let suite = "AntigravityTransportTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let missing = AntigravityTransport(line: FakeLine(), findProgram: { nil }, makeFolder: { URL(fileURLWithPath: "/nonexistent") }, defaults: defaults)
        defaults.set(Date().timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        await #expect(throws: AssistantSetupError.self) { try await missing.start { _ in } }
        #expect(defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)
        defaults.set(Date().timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        #expect(await missing.listModels() == false)
        #expect(defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)
    }

    @Test func theProgramsNamesAreMatched() {
        let names = ["edit_document", "get_document", "undo", "redo"]
        #expect(AntigravityTransport.toolName(in: "mcp_tango_edit_document", names: names) == "edit_document")
        #expect(AntigravityTransport.toolName(in: "mcp_tango_redo", names: names) == "redo")
        #expect(AntigravityTransport.toolName(in: "edit_document", names: names) == nil)
        #expect(AntigravityTransport.toolName(in: "tango/redo", names: names) == nil)
        #expect(AntigravityTransport.toolName(in: "mcp_tango_undo (tango)", names: names) == nil)
        #expect(AntigravityTransport.toolName(in: "Run mcp_tango_undo", names: names) == nil)
        #expect(AntigravityTransport.toolName(in: "mcp_tango_redo_everything", names: names) == nil)
        #expect(AntigravityTransport.match(model: "gemini-4-argon", in: ["gemini-4-argon-001", "gemini-4-argon"]) == "gemini-4-argon")
        #expect(AntigravityTransport.match(model: "gemini-4-argon", in: ["gemini-3.8-flash"]) == nil)
        #expect(AntigravityTransport.match(model: "gemini-4-argon", in: ["gemini-4-neon", "gemini-pro-orchestrator-argon"]) == nil)
        #expect(AntigravityTransport.match(model: "gemini-4-neon-xhigh", in: ["gemini-4", "gemini-4-neon"]) == "gemini-4-neon")
        #expect(AntigravityTransport.match(model: "gemini-pro-orchestrator-neon", in: ["gemini-pro-orchestrator", "gemini-pro-orchestrator-neon"]) == "gemini-pro-orchestrator-neon")
        let levels: [(value: String, name: String)] = [("t1", "Low"), ("t2", "Medium"), ("t3", "High"), ("t4", "Extra"), ("t5", "Max")]
        #expect(AntigravityTransport.match(effort: "xhigh", in: levels) == "t4")
        #expect(AntigravityTransport.match(effort: "medium", in: levels) == "t2")
        #expect(AntigravityTransport.match(effort: "", in: levels) == nil)
        // agy 1.5.23's own levels: max clamps downward to the highest level below it (xhigh).
        let agy = AntigravityTransport.values(of: Self.agyOptions[1])
        #expect(AntigravityTransport.match(effort: "xhigh", in: agy) == "xhigh")
        #expect(AntigravityTransport.match(effort: "max", in: agy) == "xhigh")
    }

    /// The whole line, through a real process: a shell script that answers as `agy acp` would.
    @Test func aFakeAgyAnswersThroughThePipes() async throws {
        let scripts = FileManager.default.temporaryDirectory.appendingPathComponent("agy-script-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scripts) }
        let program = scripts.appendingPathComponent("agy")
        try #"""
        #!/bin/sh
        printf '%s\n' "$@" > args.txt
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
          case "$line" in
            *'"method":"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":true}}}}\n' "$id" ;;
            *'"method":"session'*'new"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"sessionId":"s1"}}\n' "$id" ;;
            *'"method":"session'*'prompt"'*)
              printf '{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hello there"}}}}\n'
              printf '{"jsonrpc":"2.0","id":%s,"result":{"stopReason":"end_turn"}}\n' "$id" ;;
          esac
        done
        """#.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agy-chat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "AntigravityTransportTests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let transport = AntigravityTransport(
            line: JSONLineProcess(),
            findProgram: { program },
            makeFolder: {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return folder
            },
            defaults: try #require(UserDefaults(suiteName: suite)),
            toolServer: ChatToolServer(pretendPort: 4999)
        )
        var messages: [[String: Any]] = []
        var closes: [String?] = []
        transport.onMessage = { messages.append($0) }
        transport.onClose = { closes.append($0) }
        try await transport.start { _ in }
        transport.send(["type": "start", "systemPrompt": "Be brief."])
        transport.send(["type": "user", "text": "Hi"])
        #expect(await eventually(within: 30) { messages.last?["type"] as? String == "done" })
        #expect(messages.compactMap { $0["type"] as? String } == ["text", "done"])
        #expect(messages.first?["delta"] as? String == "Hello there")
        // Run in the chat's folder with the documented flags.
        let arguments = try String(contentsOf: folder.appendingPathComponent("args.txt"), encoding: .utf8)
        #expect(arguments.split(separator: "\n") == ["acp", "--process-per-session", "--disable-telemetry", "--sandbox", "--agent", "tango-chat"])
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("AGENTS.md").path))

        transport.stop()
        #expect(await eventually(within: 30) { !closes.isEmpty })
        #expect(closes == [nil])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func usageUpdateNotificationEmitsUsageMessage() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.open()
        harness.line.onLine?([
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": [
                "sessionId": "s1",
                "update": [
                    "sessionUpdate": "usage_update",
                    "used": 62_000,
                    "size": 1_000_000,
                ],
            ],
        ])
        let usage = try #require(harness.messages.last { $0["type"] as? String == "usage" })
        #expect(usage["used"] as? Int == 62_000)
        #expect(usage["limit"] as? Int == 1_000_000)
    }

    @Test func usageUpdateIsNotOverwrittenByCumulativePromptUsage() async throws {
        let harness = Harness()
        defer { harness.finish() }
        try await harness.open()
        harness.transport.send(["type": "user", "text": "Build a card"])
        _ = await harness.line.request("session/prompt")
        harness.line.onLine?([
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": [
                "sessionId": "s1",
                "update": [
                    "sessionUpdate": "usage_update",
                    "used": 62_000,
                    "size": 1_000_000,
                ],
            ],
        ])
        await harness.line.answer("session/prompt", [
            "stopReason": "end_turn",
            "usage": ["inputTokens": 420_000, "outputTokens": 12_000, "totalTokens": 432_000],
        ])
        #expect(await eventually(within: 30) { harness.types().contains("done") })
        let usages = harness.messages.filter { $0["type"] as? String == "usage" }
        #expect(usages.count == 1)
        #expect(usages.last?["used"] as? Int == 62_000)
        #expect(usages.last?["limit"] as? Int == 1_000_000)
    }
}
