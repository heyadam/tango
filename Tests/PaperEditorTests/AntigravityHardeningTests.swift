import Foundation
import Testing
@testable import PaperEditor

/// Hardening regression tests for `AntigravityTransport`, `ACPConfigOptions`, and `AntigravityAccount`.
@MainActor
struct AntigravityHardeningTests {
    private func decode(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func eagerMcpLazyCallUnwrappingAndImageFallback() async throws {
        let harness = AntigravityTransportTests.Harness()
        defer { harness.finish() }
        try await harness.start(images: false)
        harness.transport.send(["type": "start", "systemPrompt": "Be brief."])
        let new = try #require(await harness.line.answer("session/new", ["sessionId": "s1", "configOptions": []]))
        let agyMeta = (new["_meta"] as? [String: Any])?["antigravity"] as? [String: Any]
        #expect(agyMeta?["eagerMcpServers"] as? [String] == [ChatToolServer.name])
        #expect(await eventually(within: 30) { harness.transport.sessionID == "s1" })

        harness.transport.toolServer.tools = [["name": "edit_document", "description": "Edit", "inputSchema": ["type": "object"]]]
        harness.transport.send(["type": "user", "text": "Go"])
        #expect(await harness.line.request("session/prompt") != nil)

        // Foreign, wrong-kind, or missing-kind call_mcp_tool is never allowed or announced as Tango's.
        let permOptions: [[String: Any]] = [
            ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
            ["optionId": "deny", "name": "Deny", "kind": "reject_once"],
        ]
        func askPermission(_ id: Int, _ call: [String: Any]) -> String? {
            harness.line.onLine?([
                "jsonrpc": "2.0", "id": id, "method": "session/request_permission",
                "params": ["sessionId": "s1", "toolCall": call, "options": permOptions],
            ])
            let result = harness.line.reply(to: id)?["result"] as? [String: Any]
            return (result?["outcome"] as? [String: Any])?["optionId"] as? String
        }
        #expect(askPermission(101, [
            "toolCallId": "f1", "kind": "execute", "name": "call_mcp_tool",
            "rawInput": ["ServerName": "other", "ToolName": "edit_document", "Arguments": ["x": 1]],
        ]) == "deny")
        #expect(askPermission(102, [
            "toolCallId": "f2", "kind": "other", "name": "call_mcp_tool",
            "rawInput": ["ServerName": ChatToolServer.name, "ToolName": "edit_document", "Arguments": ["x": 1]],
        ]) == "deny")
        #expect(askPermission(103, [
            "toolCallId": "f3", "name": "call_mcp_tool",
            "rawInput": ["ServerName": ChatToolServer.name, "ToolName": "edit_document", "Arguments": ["x": 1]],
        ]) == "deny")
        // Tango lazy call_mcp_tool (kind: execute) is allowed once, unwraps Arguments, sheds carried output, and strips images when model takes none.
        #expect(askPermission(104, [
            "toolCallId": "t1", "kind": "execute", "name": "call_mcp_tool",
            "rawInput": ["ServerName": ChatToolServer.name, "ToolName": "edit_document", "Arguments": ["k": "v"]],
            "rawOutput": ["huge": "blob"], "content": [["type": "text", "text": "ignored"]],
        ]) == "allow")
        #expect(await eventually(within: 30) { harness.messages.contains { $0["type"] as? String == "tool_start" } })
        #expect(harness.messages.filter { $0["type"] as? String == "tool_start" }.compactMap { $0["useId"] as? String } == ["t1"])
        #expect(harness.transport.seen["t1"]?["rawOutput"] == nil)
        #expect(harness.transport.seen["t1"]?["content"] == nil)

        let callTask = Task {
            await harness.transport.toolServer.handle(try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": 9, "method": "tools/call",
                "params": ["name": "edit_document", "arguments": ["k": "v"]],
            ]))
        }
        #expect(await eventually(within: 30) { harness.types().contains("tool_call") })
        let callMessage = try #require(harness.messages.last { $0["type"] as? String == "tool_call" })
        #expect(callMessage["useId"] as? String == "t1")
        let callID = try #require(callMessage["id"] as? String)
        harness.transport.send(["type": "tool_result", "id": callID, "text": "Done", "images": ["aGk="]])
        let response = try decode(await callTask.value)
        let content = try #require((response["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect((content.first?["text"] as? String)?.contains("picture(s) could not be shown") == true)

        await harness.line.answer("session/prompt", ["stopReason": "end_turn"])
        #expect(await eventually(within: 30) { harness.types().contains("done") })
        #expect(harness.transport.seen.isEmpty)
    }

    @Test func configOptionUpdateAndEffortClamping() async throws {
        let withExtraLow: [(value: String, name: String)] = [("xl", "Extra-Low"), ("l", "Low"), ("m", "Medium"), ("h", "High")]
        #expect(ACPConfigOptions.match(effort: "xhigh", in: withExtraLow) == "h")
        #expect(ACPConfigOptions.match(effort: "max", in: withExtraLow) == "h")
        let onlyMed: [(value: String, name: String)] = [("l", "Low"), ("m", "Medium")]
        #expect(ACPConfigOptions.match(effort: "xhigh", in: onlyMed) == "m")
        #expect(ACPConfigOptions.match(effort: "high", in: onlyMed) == nil)

        let harness = AntigravityTransportTests.Harness()
        defer { harness.finish() }
        try await harness.open(options: AntigravityTransportTests.agyOptions)
        let updated: [[String: Any]] = [
            ["id": "model", "category": "model", "type": "select", "currentValue": "flash", "options": [["value": "flash", "name": "Flash"]]],
            ["id": "thought", "category": "thought_level", "type": "select", "currentValue": "low", "options": [["value": "low", "name": "Low"], ["value": "med", "name": "Medium"]]],
        ]
        harness.line.update(["sessionUpdate": "config_option_update", "configOptions": updated])
        #expect(await eventually(within: 30) {
            harness.messages.contains { ($0["type"] as? String == "model") && ($0["model"] as? String == "flash") }
        })
        harness.transport.send(["type": "effort", "effort": "xhigh"])
        harness.transport.send(["type": "user", "text": "Hi"])
        let set = try #require(await harness.line.answer("session/set_config_option", ["configOptions": updated]))
        #expect(set["configId"] as? String == "thought")
        #expect(set["value"] as? String == "med")
        await harness.line.answer("session/prompt", ["stopReason": "end_turn"])
        #expect(await eventually(within: 30) { harness.types().contains("done") })

        // Empty config_option_update clears stale options instead of retaining obsolete effort levels.
        harness.line.update(["sessionUpdate": "config_option_update", "configOptions": [[String: Any]]()])
        #expect(await eventually(within: 30) { harness.transport.configOptions.isEmpty })
        harness.transport.send(["type": "effort", "effort": "high"])
        harness.transport.send(["type": "user", "text": "After clear"])
        _ = try #require(await harness.line.request("session/prompt"))
        #expect(harness.line.sent.filter { $0["method"] as? String == "session/set_config_option" }.count == 1)
        await harness.line.answer("session/prompt", ["stopReason": "end_turn"])
        #expect(await eventually(within: 30) { harness.types().filter { $0 == "done" }.count == 2 })
    }

    @Test func accountIsolationErrorsAndSessionlessProbe() async throws {
        let cleaned = AntigravityAccount.environment(
            ["PATH": "/usr/bin", "TMPDIR": "/tmp/user-tmp", "GEMINI_API_KEY": "secret", "GOOGLE_CLOUD_PROJECT": "p", "ELECTRON_RUN_AS_NODE": "1"]
        )
        #expect(cleaned["GEMINI_API_KEY"] == nil && cleaned["GOOGLE_CLOUD_PROJECT"] == nil && cleaned["ELECTRON_RUN_AS_NODE"] == nil)
        #expect(cleaned["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
        #expect(cleaned["BROWSER"] == "/usr/bin/false")
        #expect(cleaned["PYTHONUNBUFFERED"] == "1")
        #expect(cleaned["TMPDIR"] == "/tmp/user-tmp")

        #expect(AntigravityAccount.problem(stopReason: "refusal") == "Antigravity declined to answer this.")
        #expect(AntigravityAccount.problem(stopReason: "refusal", details: [["message": "QUOTA_EXHAUSTED"]]) == AntigravityAccount.quota)
        #expect(AntigravityAccount.problem(stopReason: "end_turn", error: nil, meta: ["code": 500]) == nil)
        #expect(AntigravityAccount.problem(stopReason: "cancelled", error: "Error 503", meta: ["code": 500]) == nil)
        #expect(AntigravityAccount.problem(stopReason: "refusal", error: nil, meta: ["code": 500]) == "Antigravity's service failed (error 500). Try again in a moment.")
        #expect(AntigravityAccount.problem(stopReason: "end_turn", error: "Error 429", meta: nil) == AntigravityAccount.rateLimited)
        #expect(AntigravityAccount.words(for: #"{"status": 200} then Error 429"#) == AntigravityAccount.rateLimited)
        #expect(AntigravityAccount.words(for: "code 404 then Error 503") == "Antigravity's service failed (error 503). Try again in a moment.")
        #expect(AntigravityAccount.words(for: "Error 429, Status: QUOTA_EXHAUSTED") == AntigravityAccount.quota)
        #expect(AntigravityAccount.words(for: "Status: RESOURCE_EXHAUSTED") == AntigravityAccount.rateLimited)
        #expect(AntigravityAccount.words(for: "Status: MODEL_CAPACITY_EXHAUSTED") == AntigravityAccount.capacity)
        #expect(AntigravityAccount.words(for: "VALIDATION_REQUIRED") == AntigravityAccount.validation)
        #expect(AntigravityAccount.words(for: "SUBSCRIPTION_REQUIRED") == AntigravityAccount.subscription)
        #expect(AntigravityAccount.words(for: "HTTP code: 403") == AntigravityAccount.forbidden)
        #expect(AntigravityAccount.words(for: "Error 503") == "Antigravity's service failed (error 503). Try again in a moment.")

        let modelsText = "Fetching available models...\ngemini-4-neon-high\tGemini 4 Neon (High)\ngemini-4-neon-low\tGemini 4 Neon (Low)\nclaude-sonnet-5-5-medium\tClaude Sonnet 5.5\n"
        #expect(AntigravityAccount.parseModels(Data(modelsText.utf8)) == ["gemini-4-neon", "claude-sonnet-5-5"])

        let suite = "AntigravityHardeningTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let program = URL(fileURLWithPath: "/usr/local/bin/agy")
        let ok = await AntigravityAccount.checkSessionless(program: program, defaults: defaults) { _, args, _ in
            if args == ["usage", "--json"] { return (Data(#"{"status":"SUCCESS"}"#.utf8), 0) }
            return (Data(modelsText.utf8), 0)
        }
        #expect(ok == .opened)
        #expect(defaults.string(forKey: AssistantSettings.antigravityModelsKey) == "gemini-4-neon\nclaude-sonnet-5-5")
        let signedOut = await AntigravityAccount.checkSessionless(program: program, defaults: defaults) { _, _, _ in
            (Data("Authentication required".utf8), 1)
        }
        #expect(signedOut == .signedOut)
        #expect(defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)
        let fallback = await AntigravityAccount.checkSessionless(program: program, defaults: defaults) { _, _, _ in
            (Data("unknown command".utf8), 1)
        }
        #expect(fallback == nil)
        let modelsFailed = await AntigravityAccount.checkSessionless(program: program, defaults: defaults) { _, args, _ in
            args == ["usage", "--json"] ? (Data(#"{"status":"SUCCESS"}"#.utf8), 0) : (Data("".utf8), 1)
        }
        #expect(modelsFailed == nil)
        #expect(defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)
        defaults.set(Date().timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        let modelsSignedOut = await AntigravityAccount.checkSessionless(program: program, defaults: defaults) { _, args, _ in
            args == ["usage", "--json"] ? (Data(#"{"status":"SUCCESS"}"#.utf8), 0) : (Data("Authentication required".utf8), 1)
        }
        #expect(modelsSignedOut == .signedOut)
        #expect(defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)

        let home = FileManager.default.temporaryDirectory.appendingPathComponent("agy-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let conv = home.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: conv, withIntermediateDirectories: true)
        let matchID = UUID().uuidString.lowercased()
        let keepID = UUID().uuidString.lowercased()
        let folder = URL(fileURLWithPath: "/tmp/tango-\(UUID().uuidString)")
        try Data("marker \(folder.lastPathComponent)".utf8).write(to: conv.appendingPathComponent("\(matchID).db"))
        try Data("other-session".utf8).write(to: conv.appendingPathComponent("\(keepID).db"))
        AntigravityAccount.removeProbeSession(matchID, folder: folder, in: [home])
        AntigravityAccount.removeProbeSession(keepID, folder: folder, in: [home])
        #expect(!FileManager.default.fileExists(atPath: conv.appendingPathComponent("\(matchID).db").path))
        #expect(FileManager.default.fileExists(atPath: conv.appendingPathComponent("\(keepID).db").path))

        // Sessionless probe timeout escalates to SIGKILL and waits for child exit before returning nil.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-probe-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let hangScript = dir.appendingPathComponent("agy-hang")
        let hangPid = dir.appendingPathComponent("hang-pid.txt")
        try """
        #!/bin/sh
        trap '' TERM
        printf '%s' "$$" > "\(hangPid.path)"
        while :; do sleep 1; done
        """.write(to: hangScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hangScript.path)
        let timedOut = await AntigravityAccount.checkSessionless(program: hangScript, defaults: defaults, timeout: 0.5)
        #expect(timedOut == nil)
        let pidValue = try #require(Int32(try String(contentsOf: hangPid, encoding: .utf8)))
        #expect(kill(pidValue, 0) != 0)

        // ACP checkSession returning a session without model choices clears stale ready timestamp while staying .opened.
        let workDir = dir.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defaults.set(Date().timeIntervalSince1970, forKey: AntigravityTransport.refreshedKey)
        let line = AntigravityTransportTests.FakeLine()
        let emptyProbe = AntigravityTransport(
            line: line, findProgram: { hangScript }, makeFolder: { workDir }, defaults: defaults, agyHomes: []
        )
        let checkTask = Task { await emptyProbe.checkSession() }
        await line.answer("initialize", ["protocolVersion": 1])
        await line.answer("session/new", ["sessionId": "empty-models", "configOptions": [[String: Any]]()])
        #expect(await checkTask.value == .opened)
        #expect(defaults.object(forKey: AntigravityTransport.refreshedKey) == nil)

        // Normal exit with a grandchild still holding the pipe write end returns promptly without blocking for EOF.
        let gcScript = dir.appendingPathComponent("agy-grandchild")
        let gcPidFile = dir.appendingPathComponent("gc-pid.txt")
        defer {
            if let raw = try? String(contentsOf: gcPidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let gcPid = Int32(raw), gcPid > 0 {
                kill(gcPid, SIGKILL)
            }
        }
        try """
        #!/bin/sh
        sleep 30 &
        printf '%s' "$!" > "\(gcPidFile.path)"
        printf '%s\\n' '{"status":"SUCCESS"}'
        """.write(to: gcScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gcScript.path)
        let started = ContinuousClock.now
        let gcResult = try #require(await AntigravityAccount.runSubprocess(gcScript, [], environment: [:], timeout: 5))
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(gcResult.1 == 0)
        #expect(String(decoding: gcResult.0, as: UTF8.self).contains("SUCCESS"))
    }
}
