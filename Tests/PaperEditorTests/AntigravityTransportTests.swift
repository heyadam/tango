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

        init() {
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
                toolServer: ChatToolServer(pretendPort: 4999)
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
        func open(_ start: [String: Any] = [:]) async throws {
            try await self.start()
            transport.send(["type": "start", "systemPrompt": "Be brief."].merging(start) { $1 })
            await line.answer("session/new", ["sessionId": "s1"])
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
        #expect(line.launched?.arguments == ["acp", "--process-per-session", "--disable-telemetry", "--sandbox"])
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
        // The system prompt is the workspace's AGENTS.md.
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
        harness.line.update(["sessionUpdate": "tool_call", "toolCallId": "tc1", "title": "tango__edit_document", "kind": "other", "status": "pending", "rawInput": operations])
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
        let options: [[String: Any]] = [
            ["optionId": "yes", "name": "Allow", "kind": "allow_once"],
            ["optionId": "always", "name": "Always", "kind": "allow_always"],
            ["optionId": "no", "name": "Deny", "kind": "reject_once"],
        ]
        func ask(_ id: Int, _ call: [String: Any], options: [[String: Any]] = options) -> [String: Any]? {
            line.onLine?(["jsonrpc": "2.0", "id": id, "method": "session/request_permission", "params": ["sessionId": "s1", "toolCall": call, "options": options]])
            return (line.reply(to: id)?["result"] as? [String: Any])?["outcome"] as? [String: Any]
        }
        // Announced first, then asked about by id alone.
        line.update(["sessionUpdate": "tool_call", "toolCallId": "tc1", "title": "view_prototype", "kind": "other"])
        #expect(ask(1, ["toolCallId": "tc1"])?["optionId"] as? String == "yes")
        #expect(ask(2, ["toolCallId": "tc2", "title": "mcp_tango_get_document (tango MCP Server)"])?["optionId"] as? String == "yes")
        // The program's own tools are refused, however they are named.
        #expect(ask(3, ["toolCallId": "tc3", "title": "Run ls -la", "kind": "execute"])?["optionId"] as? String == "no")
        #expect(ask(4, ["toolCallId": "tc4", "title": "get_document", "kind": "execute"])?["optionId"] as? String == "no")
        #expect(ask(5, ["toolCallId": "tc5", "title": "echo get_document", "kind": "other"])?["optionId"] as? String == "no")
        #expect(ask(6, ["toolCallId": "tc6", "title": "Write AGENTS.md", "kind": "edit"])?["optionId"] as? String == "no")
        #expect(ask(7, ["toolCallId": "tc7", "title": "otherserver__edit_document"])?["optionId"] as? String == "no")
        // With no way to refuse offered, the request is cancelled.
        #expect(ask(8, ["toolCallId": "tc8", "title": "Fetch", "kind": "fetch"], options: [options[0]])?["outcome"] as? String == "cancelled")
        // The chat's tool with only "always" on offer is not allowed for good.
        #expect(ask(9, ["toolCallId": "tc9", "title": "undo"], options: [options[1], options[2]])?["optionId"] as? String == "no")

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

        // Later, when the session is asked for: an error message, and the turn waiting ends.
        let later = Harness()
        defer { later.finish() }
        try await later.start()
        later.transport.send(["type": "start", "systemPrompt": "x"])
        later.transport.send(["type": "user", "text": "Hi"])
        await later.line.refuse("session/new", code: -32000, message: "Authentication required")
        #expect(await eventually(within: 60) { later.types() == ["error", "done"] })
        #expect(later.messages[0]["message"] as? String == "Antigravity is not signed in on this Mac.")

        // A missing program says where to get it.
        let missing = AntigravityTransport(line: FakeLine(), findProgram: { nil }, makeFolder: { URL(fileURLWithPath: "/nonexistent") }, defaults: later.defaults)
        await #expect(throws: AssistantSetupError.self) { try await missing.start { _ in } }
    }

    @Test func theProgramsNamesAreMatched() {
        let names = ["edit_document", "get_document", "undo", "redo"]
        #expect(AntigravityTransport.toolName(in: "edit_document", names: names) == "edit_document")
        #expect(AntigravityTransport.toolName(in: "tango/redo", names: names) == "redo")
        #expect(AntigravityTransport.toolName(in: "mcp__tango__undo", names: names) == "undo")
        #expect(AntigravityTransport.toolName(in: "Tango: undo", names: names) == nil)
        #expect(AntigravityTransport.toolName(in: "redo_everything", names: names) == nil)
        #expect(AntigravityTransport.match(model: "gemini-4-argon", in: ["gemini-4-argon-001", "gemini-4-argon"]) == "gemini-4-argon")
        #expect(AntigravityTransport.match(model: "gemini-4-argon", in: ["gemini-3.8-flash"]) == nil)
        let levels: [(value: String, name: String)] = [("t1", "Low"), ("t2", "Medium"), ("t3", "High"), ("t4", "Extra"), ("t5", "Max")]
        #expect(AntigravityTransport.match(effort: "xhigh", in: levels) == "t4")
        #expect(AntigravityTransport.match(effort: "medium", in: levels) == "t2")
        #expect(AntigravityTransport.match(effort: "", in: levels) == nil)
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
        #expect(arguments.split(separator: "\n") == ["acp", "--process-per-session", "--disable-telemetry", "--sandbox"])
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("AGENTS.md").path))

        transport.stop()
        #expect(await eventually(within: 30) { !closes.isEmpty })
        #expect(closes == [nil])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
