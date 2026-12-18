import AppKit
import Foundation
import PaperEngine
import PaperFixtures
import PaperGallery
import PaperModel
import Testing

@testable import PaperEditor

/// Unit tests covering the Phase 1-4 assistant harness, MCP protocol, native Anthropic
/// Messages transport, and ideation workflow upgrades.
@Suite(.serialized)
@MainActor
struct IdeationHarnessTests {
    // MARK: - Helpers

    private func ask(_ server: AgentServer, _ method: String, _ params: [String: Any]? = nil, id: Int = 1) throws -> [String: Any] {
        var req: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { req["params"] = params }
        let data = try JSONSerialization.data(withJSONObject: req)
        let raw = try #require(server.handle(data))
        return try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    }

    private func call(_ server: AgentServer, _ name: String, _ args: [String: Any] = [:]) throws -> (text: String, images: Int, mimeTypes: [String], isError: Bool) {
        let reply = try ask(server, "tools/call", ["name": name, "arguments": args])
        let result = try #require(reply["result"] as? [String: Any])
        let content = result["content"] as? [[String: Any]] ?? []
        let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        let imageItems = content.filter { $0["type"] as? String == "image" }
        let mimes = imageItems.compactMap { $0["mimeType"] as? String }
        return (text, imageItems.count, mimes, result["isError"] as? Bool ?? false)
    }

    private func anthropicSSE(_ events: [(String, [String: Any])]) -> [String] {
        var lines: [String] = []
        for (name, payload) in events {
            var enriched = payload
            enriched["type"] = name
            let json = String(data: try! JSONSerialization.data(withJSONObject: enriched, options: [.sortedKeys]), encoding: .utf8)!
            lines.append("event: \(name)")
            lines.append("data: \(json)")
            lines.append("")
        }
        return lines
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - Phase 1: Performance & Bug Fixes

    @Test func snapshotJpegAndDeferredPackageChange() throws {
        let store = DocumentStore()
        var packageChanges = 0
        store.onPackageChange = { _ in MainActor.assumeIsolated { packageChanges += 1 } }
        store.transaction("Batch") {
            _ = store.addView(.view, name: "A")
            _ = store.addView(.view, name: "B")
            _ = store.addView(.view, name: "C")
        }
        #expect(packageChanges == 1)

        let jpeg = try #require(ViewerSnapshot.jpeg(of: store.document))
        #expect(jpeg.starts(with: [0xFF, 0xD8, 0xFF]))
        let first = try #require(AssistantImageCache.image(for: jpeg))
        let second = try #require(AssistantImageCache.image(for: jpeg))
        #expect(first === second)
    }

    @Test func concurrentTransactionProtectsAgainstLiveAbandonRollback() async throws {
        let store = DocumentStore()
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }
        await session.send("Build")
        // Stream one op from the assistant (tool_start followed by tool_item).
        transport.onMessage?([
            "type": "tool_start", "useId": "call-live", "name": "edit_document",
        ])
        transport.onMessage?([
            "type": "tool_item", "useId": "call-live", "name": "edit_document",
            "item": ["op": "add_view", "kind": "view", "name": "Streamed"],
        ])
        #expect(store.document.screen.children.map(\.name) == ["Streamed"])

        // Meanwhile, an external MCP edit runs inside store.transaction(...).
        store.transaction("Agent Edit") {
            _ = store.addView(.view, name: "FromMCP")
        }
        #expect(store.document.screen.children.map(\.name) == ["Streamed", "FromMCP"])

        // If the assistant's streamed call is abandoned, it must NOT wipe out the concurrent MCP edit.
        transport.onMessage?(["type": "tool_abandoned", "useId": "call-live"])
        #expect(store.document.screen.children.contains { $0.name == "FromMCP" })
    }

    @Test func sketchChangesExcludesControlPatchesAndSupportsScreenInCompare() throws {
        let store = DocumentStore()
        let toolbox = AssistantToolbox(store: store)
        _ = toolbox.call("edit_document", input: ["operations": [
            ["op": "add_view", "ref": "box", "kind": "view", "name": "Box", "properties": ["width": 100, "height": 100]],
            ["op": "add_patch", "ref": "sw", "kind": "switch"],
            ["op": "add_patch", "ref": "sp", "kind": "spring", "inputs": ["response": 0.4, "damping": 0.8]],
            ["op": "connect", "from": "sw", "output": "on", "to": "sp", "input": "target"],
            ["op": "connect", "from": "sp", "output": "value", "to": "box", "input": "opacity"],
        ]])
        store.markBaseline()

        // Adding a Design Tool control slider driving the spring's response should NOT clutter
        // patches/cables diffs in get_changes.
        let toolRes = toolbox.call("edit_document", input: ["operations": [
            ["op": "add_design_tool", "name": "Tuning", "controls": [
                ["kind": "control.slider", "name": "Speed", "value": 0.65, "min": 0.1, "max": 1.0,
                 "drives": [["to": "sp", "input": "response"]]],
            ]],
        ]])
        #expect(!toolRes.isError, "\(toolRes.text)")
        let changes = toolbox.call("get_changes", input: [:])
        #expect(!changes.isError)
        #expect(!changes.text.contains("control.slider"))
        #expect(!changes.text.contains("\"patches\""))

        // Non-image files are rejected cleanly by compare_prototype.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("not-image-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let badCompare = toolbox.call("compare_prototype", input: ["path": tmp.path])
        #expect(badCompare.isError)
    }

    // MARK: - Phase 2: Harness Ergonomics & New Ops

    @Test func editDocumentPreviewAndStaticWarnings() throws {
        let store = DocumentStore()
        let toolbox = AssistantToolbox(store: store)
        let result = toolbox.call("edit_document", input: [
            "operations": [
                ["op": "add_view", "ref": "icon", "kind": "symbol", "name": "BadIcon",
                 "properties": ["symbol": "lucide:heartt", "x": 1000, "y": 1000, "width": 32, "height": 32]],
                ["op": "add_view", "ref": "lbl", "kind": "text", "name": "Label",
                 "properties": ["text": "Hi", "font": "TotallyFakeFontXYZ"]],
                ["op": "add_patch", "ref": "orphan", "kind": "add"],
            ],
            "preview": true,
        ])
        #expect(!result.isError)
        let preview = try #require(result.image)
        #expect(preview.starts(with: [0xFF, 0xD8, 0xFF]))
        #expect(result.text.contains("warnings"))
        #expect(result.text.contains("lucide:heart"))
        #expect(result.text.contains("TotallyFakeFontXYZ"))
        #expect(result.text.contains("outside the screen"))
        #expect(result.text.contains("no cables"))
    }

    @Test func semanticViewTargetingFramesAndLiveCapture() throws {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        let toolbox = AssistantToolbox(store: store)

        // view_prototype with view + frames
        let looked = toolbox.call("view_prototype", input: ["view": "Card", "seconds": 0.4, "frames": true])
        #expect(!looked.isError)
        #expect(looked.image?.starts(with: [0xFF, 0xD8, 0xFF]) == true)
        #expect(looked.text.contains("Card"))
        #expect(looked.text.contains("Frames:"))

        // interact_prototype with semantic tap + drag by offset
        let stepped = toolbox.call("interact_prototype", input: [
            "steps": [
                ["do": "tap", "view": "Card"],
                ["do": "wait", "seconds": 0.3],
                ["do": "drag", "from_view": "Card", "by": ["x": 0, "y": -40], "seconds": 0.2],
                ["do": "look"],
            ],
            "frames": true,
        ])
        #expect(!stepped.isError)
        #expect(stepped.image?.starts(with: [0xFF, 0xD8, 0xFF]) == true)
        #expect(stepped.text.contains("tapped"))
        #expect(stepped.text.contains("dragged"))

        // live: true falls back gracefully when no ViewerView is attached.
        let fallback = toolbox.call("view_prototype", input: ["live": true])
        #expect(!fallback.isError)
        #expect(fallback.image?.starts(with: [0xFF, 0xD8, 0xFF]) == true)
    }

    @Test func newOperationsDuplicateComponentDeviceAndPreviewScreen() throws {
        let store = DocumentStore()
        let toolbox = AssistantToolbox(store: store)

        let res = toolbox.call("edit_document", input: ["operations": [
            ["op": "set_device", "device": "Desktop"],
            ["op": "add_view", "ref": "pill", "kind": "view", "name": "Pill", "properties": ["width": 120, "height": 44]],
            ["op": "duplicate_view", "ref": "pill2", "view": "pill", "name": "Pill Copy"],
            ["op": "create_component", "ref": "comp", "views": ["pill"], "name": "PillButton"],
        ]])
        #expect(!res.isError, "\(res.text)")
        #expect(store.document.screen.value(.size).sizeValue == DeviceTemplate.macBookPro.size)
        #expect(store.document.screen.children.contains { $0.name == "Pill Copy" })
        #expect(store.fullDocument.components.contains { $0.name == "PillButton" })

        // enter_component & exit_component
        let enterRes = toolbox.call("edit_document", input: ["operations": [
            ["op": "enter_component", "component": "PillButton"],
        ]])
        #expect(!enterRes.isError, "\(enterRes.text)")
        #expect(store.scope != nil)

        let exitRes = toolbox.call("edit_document", input: ["operations": [
            ["op": "exit_component"],
        ]])
        #expect(!exitRes.isError)
        #expect(store.scope == nil)

        // set_preview_screen with two screens
        let screenRes = toolbox.call("edit_document", input: ["operations": [
            ["op": "add_view", "ref": "s1", "kind": "screen", "name": "Home"],
            ["op": "add_view", "ref": "s2", "kind": "screen", "name": "Settings"],
            ["op": "set_preview_screen", "screen": "Settings"],
        ]])
        #expect(!screenRes.isError, "\(screenRes.text)")
        let settingsID = store.document.screen.pages.first { $0.name == "Settings" }?.id
        #expect(store.previewScreen == settingsID)
    }

    @Test func turn1DocumentContextAndManualEditDelta() async throws {
        let store = DocumentStore()
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }

        // Turn 1 on a blank document sends the compact blank context.
        await session.send("Build a button")
        let firstSent = try #require(transport.sent("user").first?["text"] as? String)
        #expect(firstSent.contains("[Blank "))
        #expect(firstSent.hasSuffix("Build a button"))
        transport.onMessage?(["type": "done"])

        // Turn 2 with no manual edits sends the plain message without a delta.
        await session.send("Make it rounded")
        let secondSent = try #require(transport.sent("user").last?["text"] as? String)
        #expect(secondSent == "Make it rounded")
        transport.onMessage?(["type": "done"])

        // Manual edit by the designer between Turn 2 and Turn 3 triggers a compact delta.
        _ = store.addView(.text, name: "ManualTitle")
        await session.send("Style the title")
        let thirdSent = try #require(transport.sent("user").last?["text"] as? String)
        #expect(thirdSent.contains("edited the prototype"))
        #expect(thirdSent.contains("ManualTitle"))
        #expect(thirdSent.hasSuffix("Style the title"))
    }

    // MARK: - Phase 3: MCP Upgrades

    @Test func mcpModularReferenceResourcesPromptsNewDocumentAndVariations() throws {
        let documents = OpenDocuments()
        let primary = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        primary.undoManager = undo
        documents.open(primary, name: "Main")
        documents.bringToFront(primary)

        var openedDocs: [String] = []
        var activityLog: [String?] = []
        let server = AgentServer(documents: documents)
        server.openDocument = { name, device, template in
            var doc = template?.make() ?? .blank()
            if let device { doc.screen.set(.size, .size(device.size)) }
            let title = name ?? template?.title ?? "Untitled"
            let created = DocumentStore(package: DocumentPackage(document: doc))
            documents.open(created, name: title)
            documents.bringToFront(created)
            openedDocs.append(title)
            let found = documents.all.first { $0.store === created }!
            return (id: found.entry.id, name: found.entry.name, device: device?.name ?? DeviceTemplate.iPhone18Pro.name)
        }
        server.onActivity = { tool in activityLog.append(tool) }

        // Capabilities advertise tools, resources, and prompts.
        let initReply = try ask(server, "initialize", ["protocolVersion": "2025-06-18"])
        let caps = try #require((initReply["result"] as? [String: Any])?["capabilities"] as? [String: Any])
        #expect(caps["tools"] != nil && caps["resources"] != nil && caps["prompts"] != nil)

        // Modular get_reference
        let coreRef = try call(server, "get_reference").text
        let toolsRef = try call(server, "get_reference", ["topics": ["tools"]]).text
        let allRef = try call(server, "get_reference", ["topics": ["all"]]).text
        #expect(coreRef.count < allRef.count)
        #expect(toolsRef.contains("add_design_tool"))
        #expect(!toolsRef.contains("Metal Shading Language"))

        // Resources
        let resList = try ask(server, "resources/list")
        let resources = try #require((resList["result"] as? [String: Any])?["resources"] as? [[String: Any]])
        #expect(resources.contains { $0["uri"] as? String == "tango://documents" })
        #expect(resources.contains { $0["uri"] as? String == "tango://document/front" })
        let readDocs = try ask(server, "resources/read", ["uri": "tango://documents"])
        let readContents = try #require((readDocs["result"] as? [String: Any])?["contents"] as? [[String: Any]])
        let readText = readContents.first?["text"] as? String ?? ""
        #expect(readText.contains("Main"))

        // Prompts
        let promptList = try ask(server, "prompts/list")
        let prompts = try #require((promptList["result"] as? [String: Any])?["prompts"] as? [[String: Any]])
        #expect(prompts.contains { $0["name"] as? String == "ideate_variations" })
        let gotPrompt = try ask(server, "prompts/get", ["name": "ideate_variations", "arguments": ["goal": "Login", "count": "3"]])
        let promptMessages = try #require((gotPrompt["result"] as? [String: Any])?["messages"] as? [[String: Any]])
        let firstContent = promptMessages.first?["content"] as? [String: Any]
        let promptText = firstContent?["text"] as? String ?? ""
        #expect(promptText.contains("create_variation"))

        // Live ViewerDeck variations
        let createdVar = try call(server, "create_variation", ["title": "Warm Glass", "document": "Main"])
        #expect(!createdVar.isError && createdVar.text.contains("var-1"))
        #expect(primary.viewerDeck.slots.count == 1)
        #expect(primary.viewerDeck.slots.first?.title == "Warm Glass")

        let editedVar = try call(server, "edit_document", [
            "variation": "var-1",
            "operations": [["op": "add_view", "kind": "text", "name": "WarmTitle", "properties": ["text": "Warm"]]],
        ])
        #expect(!editedVar.isError)
        // Primary document is untouched until applied.
        #expect(primary.document.screen.children.isEmpty)
        #expect(!(try call(server, "create_variation", ["title": "Cool Glass", "document": "Main"])).isError)
        #expect(primary.viewerDeck.slots.count == 2)

        undo.beginUndoGrouping()
        let appliedVar = try call(server, "apply_variation", ["variation": "var-1"])
        undo.endUndoGrouping()
        #expect(!appliedVar.isError)
        #expect(primary.document.screen.children.first?.name == "WarmTitle")
        // Applying settles on it: the other variation is gone, from the Viewer and by its id.
        #expect(primary.viewerDeck.slots.isEmpty && appliedVar.text.contains("other variations were discarded"))
        #expect(try call(server, "get_document", ["variation": "var-2"]).isError)
        #expect(try call(server, "get_document", ["variation": "var-1"]).isError)

        // Single undo reverts apply_variation.
        undo.undo()
        #expect(primary.document.screen.children.isEmpty)

        let cleared = try call(server, "clear_variations", ["document": "Main"])
        #expect(!cleared.isError)
        #expect(primary.viewerDeck.slots.isEmpty)

        // new_document
        let newDoc = try call(server, "new_document", ["name": "Fresh Idea", "device": "Desktop"])
        #expect(!newDoc.isError && openedDocs == ["Fresh Idea"])
        #expect(activityLog.contains("new_document"))
        #expect(activityLog.last == .some(nil))
    }

    @Test func agentServiceDiscoveryFileAndDeleteRequest() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tango-mcp-test-\(UUID().uuidString)")
        let file = dir.appendingPathComponent("mcp.json")
        defer { try? FileManager.default.removeItem(at: dir) }

        let service = AgentService(firstPort: 48_951, retries: 5, discoveryFile: file)
        service.startIfEnabled()
        await eventually { service.port != nil }
        let port = try #require(service.port)
        let data = try Data(contentsOf: file)
        let parsed = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(parsed["port"] as? Int == Int(port))
        #expect(parsed["url"] as? String == "http://127.0.0.1:\(port)/mcp")

        // Activity tracking records tool state.
        service.noteActivity("edit_document")
        #expect(service.activeTool == "edit_document" && service.totalCalls == 1)

        // Stopping removes the discovery file.
        service.isEnabled = false
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // HTTP DELETE /mcp parses cleanly and passes loopback check.
        let req = HTTPRequest(method: "DELETE", path: "/mcp", headers: ["host": "127.0.0.1:47821"], body: Data())
        #expect(req.comesFromThisMac)
    }

    // MARK: - Phase 4: Native Anthropic Dialect, Retries, Pruning & Flow-State

    @Test func anthropicDialectRequestFormatCachingAndNativeToolImages() throws {
        let config = ChatTransport.Config(
            name: "Claude",
            base: URL(string: "https://api.anthropic.com/v1")!,
            key: "sk-ant-test",
            model: "claude-opus-5-5",
            dialect: .anthropic
        )
        let user = ChatRequest.user("Build a card", pictures: [], shown: true, dialect: .anthropic)
        let fakeCall = ChatStream.Call(id: "toolu_1", useId: "toolu_1", name: "view_prototype", arguments: "{}")
        let jpegB64 = Data([0xFF, 0xD8, 0xFF, 0xE0]).base64EncodedString()
        let toolImg = ChatRequest.anthropicToolResults(
            [(call: fakeCall, text: "Looked", isError: false, pictures: [(data: jpegB64, mediaType: "image/jpeg")])],
            shown: true
        )
        let messages: [[String: Any]] = [
            user,
            ["role": "assistant", "content": [["type": "tool_use", "id": "toolu_1", "name": "view_prototype", "input": [String: Any]()]]],
            toolImg,
        ]
        let req = ChatRequest.build(config, effort: "high", system: "System instructions.", messages: messages)
        #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(req.value(forHTTPHeaderField: "Authorization") == nil)

        let body = try #require(try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        #expect(body["max_tokens"] as? Int == 32_768)
        let systemBlocks = try #require(body["system"] as? [[String: Any]])
        let sysCache = systemBlocks.first?["cache_control"] as? [String: Any]
        #expect(sysCache?["type"] as? String == "ephemeral")
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools.count == 11)
        let lastToolCache = tools.last?["cache_control"] as? [String: Any]
        #expect(lastToolCache?["type"] as? String == "ephemeral")
        let outputConfig = body["output_config"] as? [String: Any]
        #expect(outputConfig?["effort"] as? String == "high")

        // Tool result carries image inline inside the tool_result content array (no trailing user message).
        let sentMessages = try #require(body["messages"] as? [[String: Any]])
        let lastContent = try #require(sentMessages.last?["content"] as? [[String: Any]])
        let resultBlock = try #require(lastContent.first)
        #expect(resultBlock["type"] as? String == "tool_result")
        let inner = try #require(resultBlock["content"] as? [[String: Any]])
        #expect(inner.count == 2)
        #expect(inner[1]["type"] as? String == "image")
        let imgSource = inner[1]["source"] as? [String: Any]
        #expect(imgSource?["media_type"] as? String == "image/jpeg")
    }

    @Test func anthropicStreamingThinkingSignatureLiveBuildAndRetry() async throws {
        var requests: [URLRequest] = []
        var attempt = 0
        let batchJSON = String(
            data: try JSONSerialization.data(withJSONObject: ["operations": AssistantToolboxTests.cardBatch]),
            encoding: .utf8
        )!
        let firstRound = anthropicSSE([
            ("message_start", ["type": "message_start", "message": ["model": "claude-opus-5-5"]]),
            ("content_block_start", ["index": 0, "content_block": ["type": "thinking", "thinking": ""]]),
            ("content_block_delta", ["index": 0, "delta": ["type": "thinking_delta", "thinking": "Planning the card"]]),
            ("content_block_delta", ["index": 0, "delta": ["type": "signature_delta", "signature": "sig-abc"]]),
            ("content_block_stop", ["index": 0]),
            ("content_block_start", ["index": 1, "content_block": ["type": "tool_use", "id": "toolu_card", "name": "edit_document"]]),
            ("content_block_delta", ["index": 1, "delta": ["type": "input_json_delta", "partial_json": batchJSON]]),
            ("content_block_stop", ["index": 1]),
            ("message_delta", ["delta": ["stop_reason": "tool_use"]]),
        ])
        let secondRound = anthropicSSE([
            ("content_block_start", ["index": 0, "content_block": ["type": "text", "text": ""]]),
            ("content_block_delta", ["index": 0, "delta": ["type": "text_delta", "text": "Card built!"]]),
            ("content_block_stop", ["index": 0]),
            ("message_delta", ["delta": ["stop_reason": "end_turn"]]),
        ])

        let config = ChatTransport.Config(
            name: "Claude",
            base: URL(string: "https://api.anthropic.com")!,
            key: "sk-ant-test",
            model: "claude-opus-5-5",
            dialect: .anthropic
        )
        let transport = ChatTransport(config)
        transport.lines = { request in
            requests.append(request)
            attempt += 1
            // First request hits a transient 529 overloaded error; retry succeeds!
            if attempt == 1 {
                return (529, AsyncThrowingStream { $0.yield("{\"error\":{\"message\":\"Overloaded\"}}"); $0.finish() })
            }
            let lines = attempt == 2 ? firstRound : secondRound
            return (200, AsyncThrowingStream { c in
                for line in lines { c.yield(line) }
                c.finish()
            })
        }
        transport.sleep = { _ in }

        let store = DocumentStore()
        let session = AssistantSession(store: store) { transport }
        await session.send("Make a card")
        await eventually { !session.isWorking }

        #expect(requests.count == 3)
        #expect(store.document.screen.children.map(\.name) == ["Card"])
        #expect(session.entries.contains { $0.kind == AssistantSession.Entry.Kind.thought && $0.text == "Planning the card" })
        #expect(session.entries.contains { $0.kind == AssistantSession.Entry.Kind.assistant && $0.text == "Card built!" })

        // Verify the thinking signature was echoed back in the follow-up request.
        let lastBody = try #require(try JSONSerialization.jsonObject(with: requests.last?.httpBody ?? Data()) as? [String: Any])
        let sentMessages = try #require(lastBody["messages"] as? [[String: Any]])
        let assistantContent = try #require(sentMessages[1]["content"] as? [[String: Any]])
        #expect(assistantContent.first?["signature"] as? String == "sig-abc")
    }

    @Test func prunedMessagesDropsOlderScreenshotsAcrossDialects() {
        var messages: [[String: Any]] = []
        let jpegB64 = Data([0xFF, 0xD8, 0xFF]).base64EncodedString()
        for i in 1...4 {
            let call = ChatStream.Call(id: "t\(i)", useId: "t\(i)", name: "view_prototype", arguments: "{}")
            messages.append(ChatRequest.anthropicToolResults(
                [(call: call, text: "Shot \(i)", isError: false, pictures: [(data: jpegB64, mediaType: "image/jpeg")])],
                shown: true
            ))
        }
        let pruned = ChatRequest.prunedMessages(messages, keepingToolPictures: 2, dialect: .anthropic)
        func hasImage(_ msg: [String: Any]) -> Bool {
            let blocks = msg["content"] as? [[String: Any]] ?? []
            for block in blocks {
                let inner = block["content"] as? [[String: Any]] ?? []
                if inner.contains(where: { $0["type"] as? String == "image" }) { return true }
            }
            return false
        }
        #expect(!hasImage(pruned[0]))
        #expect(!hasImage(pruned[1]))
        #expect(hasImage(pruned[2]))
        #expect(hasImage(pruned[3]))
    }

    @Test func steerInterruptsAndRedirectsImmediately() async throws {
        let store = DocumentStore()
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }

        await session.send("Build a blue card")
        #expect(session.isWorking)
        await session.steer("Actually make it warm coral")
        #expect(transport.sent.contains { $0["type"] as? String == "interrupt" })
        #expect(session.queued.count == 1)

        // When the interrupted turn completes, the steering turn starts automatically.
        transport.onMessage?(["type": "done"])
        await eventually { transport.sent("user").count == 2 }
        let steered = try #require(transport.sent("user").last?["text"] as? String)
        #expect(steered.contains("warm coral"))
    }

    @Test func chatBranchingPreservesSummaryAndDynamicToolsStayInPlace() async throws {
        let store = DocumentStore()
        let config = ChatTransport.Config(
            name: "Claude",
            base: URL(string: "https://api.anthropic.com")!,
            key: "sk-ant-test",
            model: "claude-opus-5-5",
            dialect: .anthropic
        )
        let chats = AssistantChats(store: store, agents: false) {
            let transport = ChatTransport(config)
            transport.lines = { _ in (200, AsyncThrowingStream { $0.finish() }) }
            return transport
        }
        let first = chats.current
        await first.send("Hello")
        await eventually { !first.isWorking }

        // On ChatTransport, toggling Multi-Agent updates in place without opening a new chat.
        chats.setAgents(true)
        #expect(chats.chats.count == 1 && first.agents)

        // Switching models opens a new chat with a compact carried context summary.
        chats.setModel(.sonnet)
        #expect(chats.chats.count == 2)
        #expect(chats.current.carriedContext?.contains("Hello") == true)
    }

    @Test func fastWorkersUsesFasterWorkerModel() {
        let store = DocumentStore()
        let session = AssistantSession(store: store, model: .opus) { FakeTransport() }
        session.effort = .high
        session.fastWorkers = true
        let child = session.child(store: store.privateCopy())
        #expect(child.model == .sonnet)
        #expect(child.effort == .medium)
    }

    // MARK: - PR #35 Review Regression Tests

    @Test func runDynamicCarriesFingerStateAcrossDownMoveUp() throws {
        // Bug #1: downView -> move -> up must carry held finger state and pending touchUp events.
        let store = DocumentStore()
        let toolbox = AssistantToolbox(store: store)
        let setup = toolbox.call("edit_document", input: ["operations": [
            ["op": "add_view", "ref": "box", "kind": "view", "name": "Box",
             "properties": ["x": 50, "y": 50, "width": 100, "height": 100, "fill": "#FF0000"]],
            ["op": "add_patch", "ref": "drag", "kind": "pan", "view": "box"],
            ["op": "add_patch", "ref": "touch", "kind": "interaction", "view": "box"],
            ["op": "connect", "from": "drag", "output": "translation", "to": "box", "input": "position"],
            // Also drive Box opacity from touch.down (1 while down, 0.25 after up) via a transition
            // so we verify `.up()` actually lifts the finger too.
            ["op": "add_patch", "ref": "fade", "kind": "transition", "type": "number", "inputs": ["start": 1.0, "end": 0.4]],
            ["op": "connect", "from": "touch", "output": "down", "to": "fade", "input": "progress"],
            ["op": "connect", "from": "fade", "output": "value", "to": "box", "input": "opacity"],
        ]])
        #expect(!setup.isError, "\(setup.text)")
        let boxID = try #require(store.document.screen.children.first { $0.name == "Box" }?.id)

        // Start finger on Box (center 100, 100), move to (220, 260), lift finger, then look.
        let result = ViewerSnapshot.runDynamic(
            of: store.document,
            assets: store.assets,
            registry: store.runtimeRegistry,
            steps: [
                .downView(boxID),
                .concrete(.move(to: Point2(x: 220, y: 260), seconds: 0.2)),
                .concrete(.look),
                .concrete(.up()),
                .concrete(.look),
            ]
        )
        #expect(result.bitmaps.count == 2)
        // Finger moved Box via `pan.translation` (+120, +160) and kept the moved position after `.up()`.
        let boxFrame = try #require(result.frames.first { $0["name"] as? String == "Box" })
        let movedX = try #require(boxFrame["x"] as? Int)
        let movedY = try #require(boxFrame["y"] as? Int)
        #expect(movedX >= 100, "Expected Box x >= 100 after downView+move+up, got \(movedX)")
        #expect(movedY >= 140, "Expected Box y >= 140 after downView+move+up, got \(movedY)")
        // And `.up()` actually fired: the second bitmap (after up, opacity 1.0) differs from the
        // first bitmap (while held down, opacity 0.4).
        #expect(result.bitmaps[0].tiffRepresentation != result.bitmaps[1].tiffRepresentation)
    }

    @Test func framesClampsHugeFiniteCoordinatesWithoutCrashing() throws {
        // Bug #3: finite but huge geometry (1e300) must use Double.whole instead of trapping Int(...).
        var doc = PaperModel.Document.blank()
        var huge = Layer.new(.view, name: "Huge")
        huge.set(.position, .point(Point2(x: 1e300, y: -1e300)))
        huge.set(.size, .size(Size2(width: 1e300, height: 1e300)))
        doc.screen.children = [huge]
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 0)
        let frames = ViewerSnapshot.frames(in: runtime.resolved)
        let entry = try #require(frames.first { $0["name"] as? String == "Huge" })
        #expect(entry["x"] as? Int != nil)
        #expect(entry["y"] as? Int != nil)
        #expect(entry["width"] as? Int != nil)
        #expect(entry["height"] as? Int != nil)
    }

    @Test func builtInUndoRedoPreservesRedoStackInSameTurn() async throws {
        // Bug #4: built-in undo/redo must run outside holdTransaction()/releaseTransaction()
        // so the redo stack is preserved instead of overwritten by a new "Assistant Edit".
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }

        await session.send("Add a box, then undo and redo it")
        undo.beginUndoGrouping()
        transport.onMessage?([
            "type": "tool_call", "id": "c1", "name": "edit_document",
            "input": ["operations": [["op": "add_view", "kind": "view", "name": "Box"]]],
        ])
        undo.endUndoGrouping()
        #expect(store.document.screen.children.map(\.name) == ["Box"])
        #expect(undo.canUndo)

        // Now undo inside the same assistant turn.
        transport.onMessage?(["type": "tool_call", "id": "c2", "name": "undo", "input": [:]])
        let undoResult = try #require(transport.sent("tool_result").first { $0["id"] as? String == "c2" })
        #expect(undoResult["isError"] as? Bool == false)
        #expect(store.document.screen.children.isEmpty)
        #expect(undo.canRedo)

        // Redo immediately in the same turn must succeed and restore Box!
        transport.onMessage?(["type": "tool_call", "id": "c3", "name": "redo", "input": [:]])
        let redoResult = try #require(transport.sent("tool_result").first { $0["id"] as? String == "c3" })
        #expect(redoResult["isError"] as? Bool == false, "\(redoResult)")
        #expect(store.document.screen.children.map(\.name) == ["Box"])
    }

    @Test func liveEditSettlesShaderCodeAfterSetScript() throws {
        // Bug #5: set_script driving a shader's code port must settle arriving shader inputs
        // immediately during live edits so a following connect succeeds.
        let store = DocumentStore()
        let toolbox = AssistantToolbox(store: store)
        let live = toolbox.beginEdit()
        let initialJS = """
        inputs = {};
        outputs = { code: "" };
        function evaluate(inputs, outputs) { outputs.code = ""; }
        """
        let metal = "struct Inputs { float gain = 1.5; }; float4 shader(Frame frame, Inputs in) { return float4(1, 0, 0, in.gain); }"
        let updatedJS = """
        inputs = {};
        outputs = { code: "" };
        function evaluate(inputs, outputs) { outputs.code = "\(metal)"; }
        """
        let ops: [[String: Any]] = [
            ["op": "add_view", "ref": "sh", "kind": "shader", "name": "Glow"],
            ["op": "add_patch", "ref": "src", "kind": "javascript", "script": initialJS],
            ["op": "connect", "from": "src", "output": "code", "to": "sh", "input": ShaderUse.codePort],
            ["op": "set_script", "patch": "src", "script": updatedJS],
            ["op": "add_patch", "ref": "val", "kind": "value", "type": "number", "inputs": ["value": 2.0]],
            ["op": "connect", "from": "val", "output": "value", "to": "sh", "input": "shader.gain"],
        ]
        for op in ops { toolbox.apply(op, to: live) }
        let result = toolbox.finishEdit(live)
        #expect(!result.isError, "\(result.text)")
        #expect(!result.text.contains("errors"), "\(result.text)")
    }

    @Test func sharedVariationsSurviveAgentServerRestarts() throws {
        // Bug #6: restarting AgentServer with a shared AgentVariationStore keeps existing
        // live variations editable and applicable.
        let documents = OpenDocuments()
        let primary = DocumentStore()
        documents.open(primary, name: "Shared")
        documents.bringToFront(primary)
        let sharedVariations = AgentVariationStore()

        let server1 = AgentServer(documents: documents, variations: sharedVariations)
        let created = try call(server1, "create_variation", ["title": "Bold", "document": "Shared"])
        #expect(!created.isError && created.text.contains("var-1"))
        _ = try call(server1, "edit_document", [
            "variation": "var-1",
            "operations": [["op": "add_view", "kind": "view", "name": "FromServer1"]],
        ])

        // Simulate listener restart creating a fresh AgentServer backed by the shared store.
        let server2 = AgentServer(documents: documents, variations: sharedVariations)
        let applied = try call(server2, "apply_variation", ["variation": "var-1"])
        #expect(!applied.isError, "\(applied.text)")
        #expect(primary.document.screen.children.map(\.name) == ["FromServer1"])
    }

    @Test func stoppedOrClosedPartialEditsAreNotReportedAsDesignerEdits() async throws {
        // Bug #7: partial edits before Stop / Close must not be reported as designer edits on
        // the next turn.
        let store = DocumentStore()
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }

        await session.send("Build a card")
        transport.onMessage?(["type": "tool_start", "useId": "u1", "name": "edit_document"])
        transport.onMessage?([
            "type": "tool_item", "useId": "u1", "name": "edit_document",
            "item": ["op": "add_view", "kind": "view", "name": "PartialCard"],
        ])
        #expect(store.document.screen.children.map(\.name) == ["PartialCard"])

        // Stop twice (forces close without a `done` event).
        session.stop()
        session.stop()
        #expect(!session.isWorking)

        // Next turn with no manual edits must NOT claim the designer edited the prototype.
        await session.send("Keep going")
        let nextSent = try #require(transport.sent("user").last?["text"] as? String)
        #expect(!nextSent.contains("edited the prototype"), "Unexpected manual-edit delta: \(nextSent)")
    }

    @Test func prunedMessagesPreservesUserAttachedPicturesInMergedTurns() throws {
        // Bug #8: pruning old tool screenshots in Completions/Responses must keep user-attached
        // reference images even when merged into the same user message.
        let toolB64 = Data([0xFF, 0xD8, 0xFF, 0x01]).base64EncodedString()
        let userB64 = Data([0xFF, 0xD8, 0xFF, 0x02]).base64EncodedString()

        let oldToolPic = ChatRequest.pictures([(tool: "view_prototype", data: toolB64, mediaType: "image/jpeg")], shown: true, dialect: .completions)
        let userMsg = ChatRequest.user(
            "Match this sketch",
            pictures: [["label": "Image 1: \"sketch.png\"", "data": userB64, "mediaType": "image/jpeg"]],
            shown: true,
            dialect: .completions
        )
        let merged = ChatRequest.mergingUser(oldToolPic, with: userMsg, dialect: .completions)
        let newer1 = ChatRequest.pictures([(tool: "view_prototype", data: toolB64, mediaType: "image/jpeg")], shown: true, dialect: .completions)
        let newer2 = ChatRequest.pictures([(tool: "view_prototype", data: toolB64, mediaType: "image/jpeg")], shown: true, dialect: .completions)

        let pruned = ChatRequest.prunedMessages([merged, newer1, newer2], keepingToolPictures: 2, dialect: .completions)
        let parts = try #require(pruned[0]["content"] as? [[String: Any]])
        // The old tool screenshot is replaced with the omission text...
        #expect(parts.contains { ($0["text"] as? String) == "[Earlier prototype screenshot omitted]" })
        // ...while the user-attached sketch image in the exact same merged message stays intact!
        let remainingImages = parts.filter { $0["type"] as? String == "image_url" }
        #expect(remainingImages.count == 1)
        let url = (remainingImages[0]["image_url"] as? [String: Any])?["url"] as? String ?? ""
        #expect(url.contains(userB64))
    }

    @Test func nodeCacheRespectsTTLAndCaptureSlotResetsCleanly() throws {
        // Bug #9: nodeCacheTTL is bounded (not infinite) and clearNodeCache resets it.
        #expect(ProcessTransport.nodeCacheTTL > 0 && ProcessTransport.nodeCacheTTL <= 120)
        ProcessTransport.clearNodeCache()

        // Bug #2: PaperDocument capture slot arms and resets cleanly.
        PaperDocument.beginCaptureLoaded()
        #expect(PaperDocument.endCaptureLoaded() == nil)
    }
}
