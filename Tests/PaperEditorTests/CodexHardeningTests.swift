import Foundation
import Testing
@testable import PaperEditor

/// Hardening regression tests for `CodexTransport` and `CodexConfinement`.
@Suite struct CodexHardeningTests {
    @Test func codex0174ConfinementKeepsSkillSearchAndLeavesCodeModeHostOn() {
        #expect(CodexTransport.featuresOff.contains("skill_search"))
        let required0174 = [
            "daemon_auto_start", "daemon_updates", "skill_mcp_dependency_install",
            "plugin_sharing", "guardian_approval", "unified_exec_tty", "browser_use_full_cdp_access",
            "browser_annotation_api", "in_app_local_automation",
        ]
        for feature in required0174 {
            #expect(CodexTransport.featuresOff.contains(feature))
        }
        let arguments = CodexTransport.arguments()
        let settings = stride(from: 1, to: arguments.count - 3, by: 2).map { arguments[$0] }
        #expect(!CodexTransport.featuresOff.contains("code_mode_host"))
        #expect(!settings.contains("features.code_mode_host=false"))
    }

    @Test func aLateTurnStartReplyAfterEarlyCompletionLeavesTheNextTurnIntact() async throws {
        let line = CodexTransportTests.FakeLine()
        line.held = ["turn/start"]
        let setup = CodexTransportTests.Setup(line)
        try await setup.opened()

        setup.transport.send(["type": "user", "text": "First"])
        await eventually(within: 10) { line.requests("turn/start").count == 1 }
        let firstID = try #require(line.requests("turn/start").first?["id"])

        // Turn 1 starts and completes via notifications before its turn/start RPC returns.
        line.say("turn/started", ["threadId": "t1", "turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]])
        line.say("item/agentMessage/delta", ["threadId": "t1", "itemId": "m1", "delta": "First answer."])
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])
        #expect(setup.types.filter { $0 == "done" }.count == 1)

        // Turn 2 enters .starting(UUID) while Turn 1's turn/start reply is still in flight.
        setup.transport.send(["type": "user", "text": "Second"])
        await eventually(within: 10) { line.requests("turn/start").count == 2 }
        let secondID = try #require(line.requests("turn/start").last?["id"])

        // Deliver Turn 1's stale turn/start reply; it must not overwrite Turn 2 with "u1".
        line.onLine?(["id": firstID, "result": ["turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]]])
        try await Task.sleep(for: .milliseconds(30))
        setup.transport.send(["type": "user", "text": "Steer second"])
        try await Task.sleep(for: .milliseconds(30))
        #expect(line.requests("turn/steer").isEmpty)

        // Turn 2's real reply arrives and flushes the queued steer against "u2", not "u1".
        line.onLine?(["id": secondID, "result": ["turn": ["id": "u2", "status": "inProgress", "items": [] as [Any]]]])
        await eventually(within: 10) { !line.requests("turn/steer").isEmpty }
        #expect(line.params("turn/steer")["expectedTurnId"] as? String == "u2")
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u2", "status": "completed", "items": [] as [Any]]])
        #expect(setup.types.filter { $0 == "done" }.count == 2)
    }

    @Test func serviceTierAlwaysSendsDefaultWhenFastIsOff() async throws {
        let setup = CodexTransportTests.Setup()
        try await setup.opened(["type": "start", "systemPrompt": "S", "model": "gpt-a"])
        let line = setup.line
        #expect(line.params("thread/start")["serviceTier"] == nil)

        // Fresh turn with Fast off sends serviceTier="default" so ~/.codex/config.toml never applies.
        await setup.turning("Turn 1")
        #expect(line.params("turn/start")["serviceTier"] as? String == "default")
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])

        // Turning Fast on sends the model's fast tier.
        setup.transport.send(["type": "fast", "on": true])
        setup.transport.send(["type": "user", "text": "Turn 2"])
        await eventually(within: 10) { line.requests("turn/start").count == 2 }
        #expect(line.params("turn/start")["serviceTier"] as? String == "priority")
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])

        // Turning Fast back off sends "default" on every subsequent turn.
        setup.transport.send(["type": "fast", "on": false])
        setup.transport.send(["type": "user", "text": "Turn 3"])
        await eventually(within: 10) { line.requests("turn/start").count == 3 }
        #expect(line.params("turn/start")["serviceTier"] as? String == "default")
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])

        setup.transport.send(["type": "user", "text": "Turn 4"])
        await eventually(within: 10) { line.requests("turn/start").count == 4 }
        #expect(line.params("turn/start")["serviceTier"] as? String == "default")
    }

    @Test func steerFallbackUsesCurrentFastSettingOnTurnRotation() async throws {
        let lineR = CodexTransportTests.FakeLine()
        let sR = CodexTransportTests.Setup(lineR)
        try await sR.opened(["type": "start", "systemPrompt": "S", "fast": false])
        await sR.turning("T1")
        lineR.held.insert("turn/steer")
        sR.transport.send(["type": "fast", "on": true])
        sR.transport.send(["type": "user", "text": "Rotate with Fast later turned off"])
        await eventually(within: 10) { lineR.requests("turn/steer").count == 1 }
        let blockedSteer = try #require(lineR.requests("turn/steer").last)
        // Turning Fast off before the queued fallback turn starts must send "default", not captured "priority".
        sR.transport.send(["type": "fast", "on": false])
        lineR.held.insert("turn/start")
        lineR.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])
        lineR.onLine?(["id": blockedSteer["id"]!, "error": ["code": -32000, "message": "turn finished"]])
        await eventually(within: 10) { lineR.requests("turn/start").count == 2 }
        let rotated = lineR.params("turn/start")
        #expect(rotated["serviceTier"] as? String == "default")
        #expect((rotated["input"] as? [[String: Any]])?.first?["text"] as? String == "Rotate with Fast later turned off")
        lineR.say("turn/started", ["threadId": "t1", "turn": ["id": "u2", "status": "inProgress", "items": [] as [Any]]])

        // Cover the afterTurn queue drain inside completed() when turn is .starting on steer failure.
        sR.transport.send(["type": "fast", "on": false])
        sR.transport.send(["type": "user", "text": "Rotate via afterTurn"])
        await eventually(within: 10) { lineR.requests("turn/steer").count == 2 }
        let blockedSteer2 = try #require(lineR.requests("turn/steer").last)
        lineR.held.remove("turn/steer")
        sR.transport.send(["type": "fast", "on": true])
        lineR.say("turn/completed", ["threadId": "t1", "turn": ["id": "u2", "status": "completed", "items": [] as [Any]]])
        sR.transport.send(["type": "user", "text": "Next turn u3"])
        await eventually(within: 10) { lineR.requests("turn/start").count == 3 }
        lineR.onLine?(["id": blockedSteer2["id"]!, "error": ["code": -32000, "message": "turn finished"]])
        try await Task.sleep(for: .milliseconds(30))
        lineR.held.remove("turn/start")
        lineR.say("turn/started", ["threadId": "t1", "turn": ["id": "u3", "status": "inProgress", "items": [] as [Any]]])
        lineR.say("turn/completed", ["threadId": "t1", "turn": ["id": "u3", "status": "completed", "items": [] as [Any]]])
        await eventually(within: 10) { lineR.requests("turn/start").count == 4 }
        let drained = lineR.params("turn/start")
        #expect(drained["serviceTier"] as? String == "priority")
        #expect((drained["input"] as? [[String: Any]])?.first?["text"] as? String == "Rotate via afterTurn")
    }

    @Test func stopDropsPendingQueuedSteers() async throws {
        let setup = CodexTransportTests.Setup()
        try await setup.opened(["type": "start", "systemPrompt": "S", "model": "gpt-a"])
        let line = setup.line
        line.held.insert("turn/steer")
        await setup.turning("Turn 1")
        setup.transport.send(["type": "fast", "on": true])
        setup.transport.send(["type": "user", "text": "A"])
        setup.transport.send(["type": "user", "text": "B"])
        await eventually(within: 10) { line.requests("turn/steer").count == 1 }
        let heldSteer = try #require(line.requests("turn/steer").first)

        setup.transport.send(["type": "interrupt"])
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "interrupted", "items": [] as [Any]]])
        await eventually(within: 10) { setup.types.contains("done") }

        line.held.remove("turn/steer")
        line.onLine?(["id": heldSteer["id"]!, "error": ["code": -32000, "message": "interrupted"]])
        try await Task.sleep(for: .milliseconds(30))
        #expect(line.requests("turn/start").count == 1)
        #expect(line.requests("turn/steer").count == 1)
    }

    @Test func toolCallsRequireMatchingThreadAndActiveTurn() async throws {
        let setup = CodexTransportTests.Setup()
        try await setup.opened()
        let line = setup.line

        // Idle: refused without emitting tool_call.
        line.ask(10, "item/tool/call", ["threadId": "t1", "turnId": "u1", "callId": "c-idle", "tool": "get_document", "arguments": [:] as [String: Any]])
        #expect((line.reply(to: 10)?["result"] as? [String: Any])?["success"] as? Bool == false)

        // While .starting: deferred until turn/started reveals the turn ID; stale call refused, matching dispatched.
        line.held.insert("turn/start")
        setup.transport.send(["type": "user", "text": "Go"])
        await eventually(within: 10) { line.requests("turn/start").count == 1 }
        line.ask(11, "item/tool/call", ["threadId": "t1", "turnId": "stale-prior", "callId": "c-stale-starting", "tool": "get_document", "arguments": [:] as [String: Any]])
        line.ask(12, "item/tool/call", ["threadId": "t1", "turnId": "u2", "callId": "c-live-starting", "tool": "get_document", "arguments": [:] as [String: Any]])
        #expect(!setup.messages.contains { $0["type"] as? String == "tool_call" })
        line.say("turn/started", ["threadId": "t1", "turn": ["id": "u2", "status": "inProgress", "items": [] as [Any]]])
        #expect((line.reply(to: 11)?["result"] as? [String: Any])?["success"] as? Bool == false)
        #expect(setup.messages.filter { $0["type"] as? String == "tool_call" }.compactMap { $0["id"] as? String } == ["c-live-starting"])

        // Missing threadId and wrong turnId while running: refused.
        line.ask(13, "item/tool/call", ["turnId": "u2", "callId": "c-missing", "tool": "get_document", "arguments": [:] as [String: Any]])
        #expect((line.reply(to: 13)?["result"] as? [String: Any])?["success"] as? Bool == false)
        line.ask(14, "item/tool/call", ["threadId": "t1", "turnId": "stale-turn", "callId": "c-stale", "tool": "get_document", "arguments": [:] as [String: Any]])
        #expect((line.reply(to: 14)?["result"] as? [String: Any])?["success"] as? Bool == false)
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u2", "status": "completed", "items": [] as [Any]]])

        // Tool calls arriving after interrupt during .starting are refused before AND after turn/started until completion.
        setup.transport.send(["type": "user", "text": "Interrupt me"])
        await eventually(within: 10) { line.requests("turn/start").count == 2 }
        setup.transport.send(["type": "interrupt"])
        line.ask(15, "item/tool/call", ["threadId": "t1", "turnId": "u3", "callId": "c-after-interrupt", "tool": "get_document", "arguments": [:] as [String: Any]])
        #expect((line.reply(to: 15)?["result"] as? [String: Any])?["success"] as? Bool == false)
        line.say("turn/started", ["threadId": "t1", "turn": ["id": "u3", "status": "inProgress", "items": [] as [Any]]])
        line.ask(16, "item/tool/call", ["threadId": "t1", "turnId": "u3", "callId": "c-after-turn-started", "tool": "get_document", "arguments": [:] as [String: Any]])
        #expect((line.reply(to: 16)?["result"] as? [String: Any])?["success"] as? Bool == false)
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u3", "status": "interrupted", "items": [] as [Any]]])
        #expect(!setup.messages.contains { ($0["id"] as? String) == "c-after-interrupt" })
        #expect(!setup.messages.contains { ($0["id"] as? String) == "c-after-turn-started" })
    }

    @Test func errorAdditionalDetailsRecoveryHintsAndRateLimitResetAreFormatted() async throws {
        let setup = CodexTransportTests.Setup()
        try await setup.opened()
        await setup.turning()
        let line = setup.line

        // Non-empty trimmed additionalDetails wins over generic message.
        line.say("error", ["threadId": "t1", "turnId": "u1", "willRetry": false, "error": [
            "message": "Request failed.", "additionalDetails": "  Workspace quota exhausted.  ",
        ]])
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "failed", "items": [] as [Any]]])
        #expect(setup.messages.last { $0["type"] as? String == "error" }?["message"] as? String == "Workspace quota exhausted.")

        // Rate-limit snapshots append a reset time to usage-limit errors.
        line.say("account/rateLimits/updated", ["rateLimits": [
            "limitId": "codex",
            "primary": ["usedPercent": 100, "resetsAt": 1_800_000_000],
        ]])
        setup.transport.send(["type": "user", "text": "Again"])
        await eventually(within: 10) { line.requests("turn/start").count == 2 }
        line.say("turn/started", ["threadId": "t1", "turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]])
        line.say("turn/completed", ["threadId": "t1", "turn": [
            "id": "u1", "status": "failed", "items": [] as [Any],
            "error": ["message": "Usage limit reached.", "additionalDetails": "   "],
        ]])
        let limited = try #require(setup.messages.last { $0["type"] as? String == "error" }?["message"] as? String)
        #expect(limited.hasPrefix("Usage limit reached. Resets at "))

        let encrypted = CodexConfinement.errorMessage(["code": "invalid_encrypted_content", "message": "bad blob"])
        #expect(encrypted?.contains("encrypted conversation history") == true)
        let activeWriter = CodexConfinement.rpcErrorMessage(JSONRPCError(code: -32600, message: "thread t1 already has an active writer"))
        #expect(activeWriter.contains("open in another Codex client"))

        // Partial windows missing usedPercent/remainingPercent never count as exhausted.
        var partialPrimary: [String: Date] = [:]
        CodexConfinement.updateRateLimitResets(&partialPrimary, from: [
            "rateLimits": ["limitId": "codex", "primary": ["resetsAt": 1_800_000_000]],
        ])
        #expect(partialPrimary.values.max() == nil)
        var partialIndividual: [String: Date] = [:]
        CodexConfinement.updateRateLimitResets(&partialIndividual, from: [
            "rateLimits": ["limitId": "codex", "individualLimit": ["resetsAt": 1_800_000_000]],
        ])
        #expect(partialIndividual.values.max() == nil)
        // Healthy window with stray top-level resetsAt clears/returns nil.
        var healthyWindow: [String: Date] = [:]
        CodexConfinement.updateRateLimitResets(&healthyWindow, from: [
            "rateLimits": ["limitId": "codex", "primary": ["usedPercent": 25], "resetsAt": 1_800_000_000],
        ])
        #expect(healthyWindow.values.max() == nil)
        // Explicit individualLimit remainingPercent=0 or top-level allowed=false without windows records reset.
        var exhaustedIndividual: [String: Date] = [:]
        CodexConfinement.updateRateLimitResets(&exhaustedIndividual, from: [
            "rateLimits": ["limitId": "codex", "individualLimit": ["remainingPercent": 0, "resetsAt": 1_800_000_000]],
        ])
        #expect(exhaustedIndividual.values.max() == Date(timeIntervalSince1970: 1_800_000_000))
        var exhaustedDirect: [String: Date] = [:]
        CodexConfinement.updateRateLimitResets(&exhaustedDirect, from: [
            "rateLimits": ["limitId": "codex", "allowed": false, "resetsAt": 1_800_000_000],
        ])
        #expect(exhaustedDirect.values.max() == Date(timeIntervalSince1970: 1_800_000_000))

        // ISO-8601 strings parse both without and with fractional seconds.
        var isoWhole: [String: Date] = [:]
        CodexConfinement.updateRateLimitResets(&isoWhole, from: [
            "rateLimits": ["limitId": "codex", "primary": ["usedPercent": 100, "resetsAt": "2026-12-09T10:00:00Z"]],
        ])
        #expect(isoWhole.values.max() == Date(timeIntervalSince1970: 1_796_810_400))
        var isoFrac: [String: Date] = [:]
        CodexConfinement.updateRateLimitResets(&isoFrac, from: [
            "rateLimits": ["limitId": "codex", "primary": ["usedPercent": 100, "resetsAt": "2026-12-09T10:00:00.123Z"]],
        ])
        #expect(abs((isoFrac.values.max()?.timeIntervalSince1970 ?? 0) - 1_796_810_400.123) < 0.01)

        // Sparse rolling updates only update windows present and keep secondary when primary-only recovers.
        var sparse: [String: Date] = [:]
        let t2 = Date(timeIntervalSince1970: 1_800_000_500)
        CodexConfinement.updateRateLimitResets(&sparse, from: [
            "rateLimits": ["limitId": "codex", "secondary": ["usedPercent": 100, "resetsAt": 1_800_000_500]],
        ])
        #expect(sparse.values.max() == t2)
        CodexConfinement.updateRateLimitResets(&sparse, from: [
            "rateLimits": ["limitId": "codex", "primary": ["usedPercent": 25]],
        ])
        #expect(sparse.values.max() == t2)
        CodexConfinement.updateRateLimitResets(&sparse, from: [
            "rateLimits": ["limitId": "other", "secondary": ["usedPercent": 0]],
        ])
        #expect(sparse.values.max() == t2)
        CodexConfinement.updateRateLimitResets(&sparse, from: [
            "rateLimits": ["limitId": "codex", "secondary": ["usedPercent": 40]],
        ])
        #expect(sparse.values.max() == nil)
    }

    @Test func willRetryWatchdogExpiresStalledRetriesAndCancelsOnRecovery() async throws {
        let line = CodexTransportTests.FakeLine()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-retry-\(UUID().uuidString)", isDirectory: true)
        let suite = "CodexHardeningTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let transport = CodexTransport(line: line, defaults: defaults, retryTimeout: 0.05) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        var messages: [[String: Any]] = []
        transport.onMessage = { messages.append($0) }
        try await transport.start(progress: { _ in })
        transport.send(["type": "start", "systemPrompt": "S"])
        await eventually(within: 10) { messages.contains { $0["type"] as? String == "model" } }

        // Stalled willRetry sequence fails the turn without ending the line so a subsequent turn works,
        // and ignores a late turn/completed from the timed-out turn even while Turn 2 is still starting.
        transport.send(["type": "user", "text": "First"])
        await eventually(within: 10) { line.requests("turn/start").count == 1 }
        line.say("turn/started", ["threadId": "t1", "turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]])
        line.say("error", ["threadId": "t1", "turnId": "u1", "willRetry": true, "error": [
            "message": "Reconnecting 1/5", "additionalDetails": "  Connection reset by peer.  ",
        ]])
        await eventually(within: 10) { messages.contains { $0["type"] as? String == "done" } }
        #expect(messages.suffix(2).compactMap { $0["type"] as? String } == ["error", "done"])
        #expect(messages.last { $0["type"] as? String == "error" }?["message"] as? String == "Connection reset by peer.")
        #expect(!line.stopped)
        await eventually(within: 10) { !line.requests("turn/interrupt").isEmpty }

        messages.removeAll()
        line.held.insert("turn/start")
        transport.send(["type": "user", "text": "Second on same line"])
        await eventually(within: 10) { line.requests("turn/start").count == 2 }
        let secondReqID = try #require(line.requests("turn/start").last?["id"])
        // Late completion for timed-out u1 must not clobber starting Turn 2.
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "interrupted", "items": [] as [Any]]])
        #expect(messages.isEmpty)
        line.onLine?(["id": secondReqID, "result": ["turn": ["id": "u2", "status": "inProgress", "items": [] as [Any]]]])
        line.say("turn/started", ["threadId": "t1", "turn": ["id": "u2", "status": "inProgress", "items": [] as [Any]]])
        line.say("item/agentMessage/delta", ["threadId": "t1", "turnId": "u2", "itemId": "m2", "delta": "Recovered on same thread."])
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u2", "status": "completed", "items": [] as [Any]]])
        #expect(messages.compactMap { $0["type"] as? String } == ["text", "done"])

        // On a fresh transport, emitting a delta after willRetry cancels the watchdog and finishes normally.
        let line2 = CodexTransportTests.FakeLine()
        let transport2 = CodexTransport(line: line2, defaults: defaults, retryTimeout: 0.05) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        var messages2: [[String: Any]] = []
        transport2.onMessage = { messages2.append($0) }
        try await transport2.start(progress: { _ in })
        transport2.send(["type": "start", "systemPrompt": "S"])
        await eventually(within: 10) { messages2.contains { $0["type"] as? String == "model" } }
        messages2.removeAll()
        transport2.send(["type": "user", "text": "Second"])
        await eventually(within: 10) { line2.requests("turn/start").count == 1 }
        line2.say("turn/started", ["threadId": "t1", "turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]])
        line2.say("error", ["threadId": "t1", "turnId": "u1", "willRetry": true, "error": ["message": "Reconnecting..."]])
        line2.say("item/agentMessage/delta", ["threadId": "t1", "itemId": "m1", "delta": "Recovered."])
        try await Task.sleep(for: .milliseconds(90))
        #expect(!messages2.contains { $0["type"] as? String == "error" })
        #expect(!messages2.contains { $0["type"] as? String == "done" })
        line2.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])
        #expect(messages2.compactMap { $0["type"] as? String } == ["text", "done"])

        // Watchdog expiry while turn/start RPC is still pending records the attempt and turnId,
        // ignores late turn/started and late turn/start RPC reply for u-stale, and runs Turn 2 cleanly.
        let line3 = CodexTransportTests.FakeLine()
        let transport3 = CodexTransport(line: line3, defaults: defaults, retryTimeout: 0.05) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        var messages3: [[String: Any]] = []
        transport3.onMessage = { messages3.append($0) }
        try await transport3.start(progress: { _ in })
        transport3.send(["type": "start", "systemPrompt": "S"])
        await eventually(within: 10) { messages3.contains { $0["type"] as? String == "model" } }
        messages3.removeAll()
        line3.held.insert("turn/start")
        transport3.send(["type": "user", "text": "Stalled start"])
        await eventually(within: 10) { line3.requests("turn/start").count == 1 }
        let stalledReqID = try #require(line3.requests("turn/start").last?["id"])
        line3.say("error", ["threadId": "t1", "turnId": "u-stale", "willRetry": true, "error": ["message": "Reconnecting 1/5"]])
        await eventually(within: 10) { messages3.contains { $0["type"] as? String == "done" } }
        #expect(messages3.compactMap { $0["type"] as? String } == ["error", "done"])
        await eventually(within: 10) {
            line3.requests("turn/interrupt").contains {
                ($0["params"] as? [String: Any])?["turnId"] as? String == "u-stale"
            }
        }
        messages3.removeAll()
        transport3.send(["type": "user", "text": "Next after starting timeout"])
        await eventually(within: 10) { line3.requests("turn/start").count == 2 }
        let nextReqID = try #require(line3.requests("turn/start").last?["id"])
        // Both a late turn/started notification and a late turn/start RPC reply for u-stale are ignored.
        line3.say("turn/started", ["threadId": "t1", "turn": ["id": "u-stale", "status": "inProgress", "items": [] as [Any]]])
        line3.onLine?(["id": stalledReqID, "result": ["turn": ["id": "u-stale", "status": "inProgress", "items": [] as [Any]]]])
        try await Task.sleep(for: .milliseconds(30))
        line3.say("item/agentMessage/delta", ["threadId": "t1", "turnId": "u-stale", "itemId": "m-stale", "delta": "Stale delta"])
        line3.say("turn/completed", ["threadId": "t1", "turn": ["id": "u-stale", "status": "interrupted", "items": [] as [Any]]])
        #expect(messages3.isEmpty)
        line3.onLine?(["id": nextReqID, "result": ["turn": ["id": "u-fresh", "status": "inProgress", "items": [] as [Any]]]])
        line3.say("turn/started", ["threadId": "t1", "turn": ["id": "u-fresh", "status": "inProgress", "items": [] as [Any]]])
        line3.say("item/agentMessage/delta", ["threadId": "t1", "turnId": "u-fresh", "itemId": "m-fresh", "delta": "Fresh answer."])
        line3.say("turn/completed", ["threadId": "t1", "turn": ["id": "u-fresh", "status": "completed", "items": [] as [Any]]])
        #expect(messages3.compactMap { $0["type"] as? String } == ["text", "done"])
    }

    @Test func hiddenModelsAreFilteredFromMenuWhileKeepingCapabilities() async throws {
        var answers = CodexTransportTests.FakeLine.standard
        answers["model/list"] = ["data": [
            ["id": "gpt-vis", "model": "gpt-vis", "hidden": false, "inputModalities": ["text", "image"], "supportedReasoningEfforts": [] as [Any]],
            [
                "id": "gpt-secret", "model": "gpt-secret", "hidden": true,
                "inputModalities": ["text"],
                "supportedReasoningEfforts": [["reasoningEffort": "medium"]],
            ],
            ["id": "gpt-text", "model": "gpt-text", "inputModalities": ["text"], "supportedReasoningEfforts": [] as [Any]],
        ]]
        answers["thread/start"] = ["thread": ["id": "t1"], "model": "gpt-secret"]
        let setup = CodexTransportTests.Setup(CodexTransportTests.FakeLine(answers: answers))
        try await setup.opened(["type": "start", "systemPrompt": "S", "model": "gpt-secret", "effort": "high", "fast": true])
        let line = setup.line
        #expect(setup.defaults.string(forKey: AssistantSettings.codexModelsKey) == "gpt-vis\ngpt-text")
        // Hidden active model has no fast tier, so thread/start does not send "priority".
        #expect(line.params("thread/start")["serviceTier"] == nil)

        setup.transport.send([
            "type": "user", "text": "Check this",
            "images": [["label": "Sketch", "data": "QUJD", "mediaType": "image/png"]],
        ])
        await eventually(within: 10) { !line.requests("turn/start").isEmpty }
        line.say("turn/started", ["threadId": "t1", "turn": ["id": "u1", "status": "inProgress", "items": [] as [Any]]])
        let turnStart = line.params("turn/start")
        #expect(turnStart["effort"] as? String == "medium")
        #expect(turnStart["serviceTier"] as? String == "default")
        let input = turnStart["input"] as? [[String: Any]] ?? []
        #expect(input.compactMap { $0["type"] as? String } == ["text", "text"])
        #expect(input.last?["text"] as? String == "(A picture, Sketch, could not be shown to this model.)")

        line.ask(7, "item/tool/call", ["threadId": "t1", "turnId": "u1", "callId": "c1", "tool": "view_prototype", "arguments": [:] as [String: Any]])
        await eventually(within: 10) { setup.messages.contains { $0["type"] as? String == "tool_call" } }
        setup.transport.send(["type": "tool_result", "id": "c1", "text": "Rendered.", "images": ["QUJD"], "imageMediaTypes": ["image/png"]])
        let contentItems = (line.reply(to: 7)?["result"] as? [String: Any])?["contentItems"] as? [[String: Any]] ?? []
        #expect(contentItems.compactMap { $0["type"] as? String } == ["inputText", "inputText"])
        #expect(contentItems.last?["text"] as? String == "(A picture, attached, could not be shown to this model.)")
    }

    @Test func reasoningPrefersSummaryOverDuplicateTextDeltaAndFallsBackToTextDelta() async throws {
        let setup = CodexTransportTests.Setup()
        try await setup.opened()
        await setup.turning()
        let line = setup.line

        // Item r1 sends summary first, then raw textDelta: only summary is emitted.
        line.say("item/reasoning/summaryTextDelta", ["threadId": "t1", "itemId": "r1", "delta": "Summary one.", "summaryIndex": 0])
        line.say("item/reasoning/textDelta", ["threadId": "t1", "itemId": "r1", "delta": "Duplicate full text one."])

        // Item r2 sends raw textDelta first, then summary: buffered raw text is dropped.
        line.say("item/reasoning/textDelta", ["threadId": "t1", "itemId": "r2", "delta": "Duplicate full text two."])
        line.say("item/reasoning/summaryTextDelta", ["threadId": "t1", "itemId": "r2", "delta": " Summary two.", "summaryIndex": 0])

        // Item r3 sends only textDelta: flushed as fallback thought before agent text.
        line.say("item/reasoning/textDelta", ["threadId": "t1", "itemId": "r3", "delta": " Fallback three."])
        line.say("item/agentMessage/delta", ["threadId": "t1", "itemId": "m1", "delta": "Answer."])
        line.say("turn/completed", ["threadId": "t1", "turn": ["id": "u1", "status": "completed", "items": [] as [Any]]])

        let thoughts = setup.messages.filter { $0["type"] as? String == "thought" }.compactMap { $0["delta"] as? String }.joined()
        #expect(thoughts == "Summary one. Summary two. Fallback three.")
        #expect(setup.text == "Answer.")
    }

    @Test func imageExtensionsAreAllowListedAndWriteFailuresWarn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-img-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var count = 0
        let blocks = CodexConfinement.userBlocks(for: [
            "text": "Check",
            "images": [
                ["data": "QUJD", "mediaType": "image/png"],
                ["data": "QUJD", "mediaType": "image/gif"],
                ["data": "QUJD", "mediaType": "image/webp"],
                ["data": "QUJD", "mediaType": "image/svg+xml"],
            ],
        ], takesImages: true, folder: folder, pictureCount: &count)
        let paths = blocks.filter { $0["type"] as? String == "localImage" }.compactMap { $0["path"] as? String }
        #expect(paths.map { URL(fileURLWithPath: $0).lastPathComponent } == [
            "picture-1.png", "picture-2.gif", "picture-3.webp", "picture-4.jpg",
        ])

        let missing = folder.appendingPathComponent("missing-subdir", isDirectory: true)
        var failedCount = 0
        let failed = CodexConfinement.userBlocks(for: [
            "text": "Check",
            "images": [["label": "Sketch", "data": "QUJD", "mediaType": "image/png"]],
        ], takesImages: true, folder: missing, pictureCount: &failedCount)
        #expect(failed.compactMap { $0["type"] as? String } == ["text", "text"])
        #expect(failed.last?["text"] as? String == "(A picture, Sketch, could not be attached.)")
    }
}
