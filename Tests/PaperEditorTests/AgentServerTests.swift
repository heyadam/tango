import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperModel
@testable import PaperEditor

@Suite struct AgentServerTests {
    @Test func inspectionThroughMCPIsReadOnly() throws {
        let store = DocumentStore()
        let server = server(("Studio", store))
        let id = store.addPatch("loop")
        let original = store.snapshot.wholeDocument
        let result = try call(server, "inspect_prototype", ["mode": "runtime_values", "patch": AssistantToolbox.short(id), "port": "index"])
        #expect(!result.isError && result.text.contains("isolated") && result.text.contains("[0,1,2]"))
        let invalid = try call(server, "inspect_prototype", ["mode": "performance", "frames": true])
        #expect(invalid.isError)
        #expect(store.fullDocument == original)
    }

    @Test func sceneShotsAndInspectionThroughMCP() throws {
        let store = DocumentStore()
        let server = server(("Studio", store))
        let stage: [String: Any] = ["op":"add_view","kind":"scene","name":"Stage","lighting":"studio","frame":"Rig",
            "objects":[["shape":"group","name":"Rig","x":4,"rotationY":35],
                       ["shape":"roundedBox","name":"Case","parent":"Rig","x":2,"scaleX":3]] as [[String: Any]]]
        let shots: [[String: Any]] = [[:], ["yaw":85]]
        let preview: [String: Any] = ["scene":"Stage","shots":shots]
        let edit = try call(server, "edit_document", ["operations":[stage],"preview":preview])
        #expect(!edit.isError && edit.images == 2)
        let original = store.document
        let scene = try #require(original.screen.children.first?.scene)
        #expect(scene.number("cameraTargetX") > 5)
        let detail = try call(server, "get_document", ["scene":"Stage","object":"Case"])
        #expect(detail.text.contains("pivot") && !detail.text.contains("patches"))
        #expect(try call(server, "view_prototype", preview).images == 2)
        #expect(try call(server, "view_prototype", ["scene":"Stage","shots":[["seconds":1e300]]]).isError)
        #expect(store.document == original)
    }

    private func ask(_ server: AgentServer, _ method: String, _ params: [String: Any] = [:], id: Any? = 1) throws -> [String: Any] {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        let answer = try #require(server.handle(try JSONSerialization.data(withJSONObject: message)))
        return try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
    }

    /// The text and images a tool call came back with.
    private func call(_ server: AgentServer, _ name: String, _ arguments: [String: Any] = [:]) throws -> (text: String, images: Int, isError: Bool) {
        let answer = try ask(server, "tools/call", ["name": name, "arguments": arguments])
        let result = try #require(answer["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return (
            content.first { $0["type"] as? String == "text" }?["text"] as? String ?? "",
            content.count { $0["type"] as? String == "image" },
            result["isError"] as? Bool ?? false
        )
    }

    private func server(_ stores: (String, DocumentStore)...) -> AgentServer {
        let documents = OpenDocuments()
        for (name, store) in stores { documents.open(store, name: name) }
        return AgentServer(documents: documents)
    }

    @Test func sceneEditorAndMCPReadAndWriteTheSameObject() throws {
        let store = DocumentStore()
        let view = store.addView(.scene, name: "Stage")
        let ball = try #require(store.addSceneObject(.sphere, named: "Ball", to: view))
        let server = server(("Studio", store))
        let operations: [[String: Any]] = [
            ["op": "set_scene", "view": "Stage", "inputs": ["cameraDistance": 4], "objects": [
                ["name": "Rig", "shape": "group"],
                ["name": "Gold", "shape": "material", "metalness": 0.95],
                ["id": ball, "name": "Orb", "parent": "Rig", "material": "Gold", "x": 0.3, "visible": false],
            ]],
            ["op": "add_patch", "kind": "drag3D", "view": "Stage", "ref": "drag", "inputs": ["target": ball]],
            ["op": "connect", "from": "drag", "output": "y", "to": "Stage", "input": "Orb Y"],
        ]
        let result = try call(server, "edit_document", ["operations": operations])
        #expect(!result.isError, "\(result.text)")
        let scene = try #require(store.document.layer(view)?.scene)
        let orb = try #require(scene.applyingMaterials().object(ball))
        #expect(scene.number("cameraDistance") == 4)
        #expect(orb.name == "Orb" && orb.number("x") == 0.3 && !orb.value("visible").boolValue)
        #expect(orb.number("metalness") == 0.95)
        #expect(orb.parentID == scene.object(named: "Rig")?.id)
        #expect(store.document.graph.connections.contains { $0.to.port == SceneUse.portID(object: ball, "y") })
        store.renameSceneObject(ball, to: "Studio Orb", in: view)
        let read = try call(server, "get_document")
        #expect(read.text.contains("Studio Orb") && read.text.contains(ball))
    }

    @Test func aClientCanShakeHandsAndListTheTools() throws {
        let server = server()
        let hello = try ask(server, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:]], id: "a")
        #expect(hello["id"] as? String == "a")
        let result = try #require(hello["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        #expect((result["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect((result["instructions"] as? String)?.contains("get_reference") == true)

        // A version we do not know is answered with one we do.
        let future = try ask(server, "initialize", ["protocolVersion": "2099-01-01"])
        #expect((future["result"] as? [String: Any])?["protocolVersion"] as? String == AgentServer.protocolVersions[0])

        let list = try ask(server, "tools/list")
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == [
            "get_reference", "list_documents", "new_document", "get_document", "edit_document",
            "view_prototype", "interact_prototype",
            "inspect_prototype", "profile_scene", "capture_debug_view", "inspect_material", "compare_render_quality",
            "create_variation", "apply_variation", "clear_variations",
            "set_window", "undo", "redo",
            "mark_baseline", "get_changes", "compare_prototype",
        ])
        for tool in tools { #expect((tool["inputSchema"] as? [String: Any])?["type"] as? String == "object") }
    }

    @Test func setWindowSwitchesModesOpensThePaneAndMovesTheViewer() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        // The Canvas is shown in this window only: what new windows open with stays as it was.
        let defaults = UserDefaults.standard
        let savedCanvas = defaults.object(forKey: DocumentStore.showsCanvasKey)
        defer {
            if let savedCanvas { defaults.set(savedCanvas, forKey: DocumentStore.showsCanvasKey) }
            else { defaults.removeObject(forKey: DocumentStore.showsCanvasKey) }
        }
        store.setShowsCanvasForThisWindow(false)

        // With no arguments it only reports.
        var answer = try call(server, "set_window")
        #expect(!answer.isError)
        #expect(answer.text.contains("\"mode\" : \"ide\"") || answer.text.contains("\"mode\":\"ide\""))
        #expect(store.viewMode == .design)

        // Into Agents mode with the Patches pane open beside the chat.
        answer = try call(server, "set_window", ["mode": "agents", "pane": "patches"])
        #expect(!answer.isError)
        #expect(store.viewMode == .agent)
        #expect(store.agentPane?.surface == .patches)

        answer = try call(server, "set_window", ["pane": "closed", "viewer_placement": "floating", "viewer": false])
        #expect(!answer.isError)
        #expect(store.agentPane == nil)
        #expect(store.agentViewerPlacement == .floating)
        #expect(!store.showsViewer)

        // Back to IDE mode with the Canvas above the graph; Agents mode kept its own placement.
        answer = try call(server, "set_window", ["mode": "ide", "canvas": true, "viewer": true])
        #expect(!answer.isError)
        #expect(store.viewMode == .design)
        #expect(store.showsCanvas)
        #expect(store.showsViewer)
        #expect(store.agentViewerPlacement == .floating)
        #expect(defaults.object(forKey: DocumentStore.showsCanvasKey) as? Bool == savedCanvas as? Bool)

        // The graph can be hidden in IDE mode too, for this window only, and is reported.
        let savedPatches = defaults.object(forKey: DocumentStore.showsPatchesKey)
        answer = try call(server, "set_window", ["patches": false])
        #expect(!answer.isError)
        #expect(!store.showsPatches && store.showsCanvas)
        #expect(answer.text.contains("\"patches\" : false") || answer.text.contains("\"patches\":false"))
        #expect(defaults.object(forKey: DocumentStore.showsPatchesKey) as? Bool == savedPatches as? Bool)
        answer = try call(server, "set_window", ["patches": true])
        #expect(store.showsPatches)

        // What does not apply to the mode, or is not known, is refused and said.
        answer = try call(server, "set_window", ["pane": "patches"])
        #expect(answer.isError)
        #expect(store.agentPane == nil)
        answer = try call(server, "set_window", ["mode": "fullscreen"])
        #expect(answer.isError)
        #expect(store.viewMode == .design)
    }

    @Test func setWindowSaysWhenARecordingHoldsTheModeStill() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        store.isRecording = true
        defer { store.isRecording = false }
        // Only the refusal is said: the pane is not blamed on a mode that was asked for.
        let answer = try call(server, "set_window", ["mode": "agents", "pane": "patches"])
        #expect(answer.isError)
        #expect(answer.text.contains("records"))
        #expect(!answer.text.contains("pass mode"))
        #expect(store.viewMode == .design)
    }

    @Test func setWindowMovesAHiddenViewerWithoutShowingIt() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        _ = try call(server, "set_window", ["mode": "agents", "pane": "patches"])
        store.showAgentInspector()
        store.setViewerVisible(false)
        let sidebar = (store.showsAgentInspector, store.agentSidebarTab)

        let answer = try call(server, "set_window", ["viewer_placement": "floating"])
        #expect(!answer.isError)
        #expect(store.agentViewerPlacement == .floating)
        #expect(!store.showsViewer)
        #expect(store.showsAgentInspector == sidebar.0)
        #expect(store.agentSidebarTab == sidebar.1)

        // Asked to show it as well, it shows.
        _ = try call(server, "set_window", ["viewer_placement": "docked", "viewer": true])
        #expect(store.isViewerVisible)
    }

    @Test func setWindowReportsWhetherTheViewerIsOnScreen() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        _ = try call(server, "set_window", ["mode": "agents", "viewer_placement": "docked", "viewer": true])
        // Docked behind the Inspector tab, it is open but not on screen, as the toolbar shows.
        store.showAgentInspector()
        #expect(store.showsViewer)
        let answer = try call(server, "set_window")
        #expect(answer.text.contains("\"viewer\":false") || answer.text.contains("\"viewer\" : false"))
    }

    @Test func setWindowRefusesWhatItCannotRead() throws {
        let store = DocumentStore()
        let server = server(("Card", store))
        // Quoted, as a number, or misspelled: said, not read as left out.
        var answer = try call(server, "set_window", ["viewer": "false"])
        #expect(answer.isError)
        #expect(store.showsViewer)
        answer = try call(server, "set_window", ["tools": 0])
        #expect(answer.isError)
        #expect(store.showsTools)
        answer = try call(server, "set_window", ["mode": 1])
        #expect(answer.isError)
        answer = try call(server, "set_window", ["placement": "floating", "mode": "agents"])
        #expect(answer.isError)
        #expect(answer.text.contains("placement"))
        #expect(store.viewMode == .design)
        #expect(store.viewerPlacement == .docked)

        // A variation has no window: it is refused, and the front document is left alone.
        answer = try call(server, "set_window", ["variation": "v1", "mode": "agents"])
        #expect(answer.isError)
        #expect(store.viewMode == .design)
    }

    @Test func notificationsAreNotAnsweredAndUnknownMethodsAreRefused() throws {
        let server = server()
        let note = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(server.handle(note) == nil)
        let unknown = try ask(server, "bogus/method")
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)
        let garbage = try #require(server.handle(Data("not json".utf8)))
        #expect(String(decoding: garbage, as: UTF8.self).contains("-32700"))
        let noTool = try ask(server, "tools/call", ["name": "format_disk"])
        #expect((noTool["error"] as? [String: Any])?["code"] as? Int == -32602)
        #expect(try ask(server, "ping")["result"] != nil)
    }

    @Test func anEditLandsInTheOpenDocumentAsOneUndoStep() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let server = server(("Untitled", store))
        let empty = store.document

        undo.beginUndoGrouping()
        let edit = try call(server, "edit_document", ["operations": AssistantToolboxTests.cardBatch])
        undo.endUndoGrouping()
        #expect(!edit.isError)
        #expect(store.document.screen.children.first?.name == "Card")
        #expect(undo.undoActionName == "Agent Edit")

        let read = try call(server, "get_document")
        #expect(read.text.contains("Card"))

        let undone = try call(server, "undo")
        #expect(undone.text == "Undid Agent Edit.")
        #expect(store.document == empty)
        let redone = try call(server, "redo")
        #expect(!redone.isError)
        #expect(store.document.screen.children.count == 1)
        #expect(try call(server, "redo").isError)
    }

    @Test func aCallNamesItsDocumentOrGetsTheFrontOne() throws {
        let first = DocumentStore()
        let second = DocumentStore()
        let documents = OpenDocuments()
        documents.open(first, name: "Checkout")
        documents.open(second, name: "Onboarding")
        documents.bringToFront(first)
        let server = AgentServer(documents: documents)
        let layer: [[String: Any]] = [["op": "add_view", "kind": "view", "name": "Box"]]

        _ = try call(server, "edit_document", ["operations": layer])
        #expect(first.document.screen.children.count == 1)
        #expect(second.document.screen.children.isEmpty)

        _ = try call(server, "edit_document", ["operations": layer, "document": "onboarding"])
        #expect(second.document.screen.children.count == 1)
        _ = try call(server, "edit_document", ["operations": layer, "document": "doc2"])
        #expect(second.document.screen.children.count == 2)

        let list = try call(server, "list_documents").text
        #expect(list.contains("Checkout") && list.contains("Onboarding") && list.contains("doc1"))

        let missing = try call(server, "get_document", ["document": "Nope"])
        #expect(missing.isError && missing.text.contains("Checkout"))

        documents.close(first)
        documents.close(second)
        let none = try call(server, "get_document")
        #expect(none.isError && none.text.contains("No document is open"))
    }

    @Test func aWindowThatWentAwayIsForgotten() throws {
        let documents = OpenDocuments()
        do {
            let store = DocumentStore()
            documents.open(store, name: "Gone")
            #expect(documents.all.count == 1)
        }
        #expect(documents.all.isEmpty)
    }

    @Test func theReferenceTeachesTheOperationsAndPatches() throws {
        // Default get_reference returns the pacing guide, core reference, and topic index.
        let core = try call(server(), "get_reference").text
        #expect(core.contains("# edit_document operations"))
        #expect(core.hasPrefix(AgentServer.pacingGuide + "\n\n"))
        #expect(core.contains("# More Reference Topics"))
        #expect(!core.contains("You are the assistant"))

        // Requesting ["all"] returns the full reference plus the sketch guide.
        let reference = try call(server(), "get_reference", ["topics": ["all"]]).text
        #expect(reference.contains("# edit_document operations"))
        #expect(reference.contains("`spring`"))
        #expect(!reference.contains("You are the assistant"))
        #expect(reference.hasPrefix(AgentServer.pacingGuide + "\n\n"))
        #expect(reference.hasSuffix("\n\n" + AgentServer.sketchGuide))
        let shared = String(reference
            .dropFirst((AgentServer.pacingGuide + "\n\n").count)
            .dropLast(("\n\n" + AgentServer.sketchGuide).count))
        // The same reference, but for the advice on `record_prototype`, a tool only the chat has.
        let chat = AssistantPrompt.system(registry: .standard, components: [])
        #expect(chat.contains(AssistantPrompt.recordingAdvice + "\n"))
        #expect(chat.replacingOccurrences(of: AssistantPrompt.recordingAdvice + "\n", with: "").hasSuffix(shared))
    }

    @Test func touchesInARowGiveAPictureAtEachLook() throws {
        let store = DocumentStore(package: DocumentPackage(document: Fixtures.scrollingList().document))
        let server = server(("List", store))
        let result = try call(server, "interact_prototype", ["steps": [
            ["do": "look"],
            ["do": "drag", "from": ["x": 195, "y": 600], "to": ["x": 195, "y": 300], "seconds": 0.3],
            ["do": "wait", "seconds": 1],
        ]])
        #expect(!result.isError)
        #expect(result.images == 2)
        #expect(result.text.contains("dragged from 195, 600 to 195, 300"))
        #expect(store.runtime == nil)

        let bad = try call(server, "interact_prototype", ["steps": [["do": "pinch"]]])
        #expect(bad.isError)
    }

    @Test func anAgentUsesTwoFingers() throws {
        let example = SampleDocuments.pinchZoom()
        let store = DocumentStore(package: DocumentPackage(document: example.document))
        let server = server(("Pinch", store))
        // Two fingers of its own, looked at while both are down, and a pinch that also travels.
        let result = try call(server, "interact_prototype", ["steps": [
            ["do": "down", "at": ["x": 150, "y": 400]],
            ["do": "down", "finger": 2, "at": ["x": 250, "y": 400]],
            ["do": "move", "finger": 2, "to": ["x": 330, "y": 400], "seconds": 0.3],
            ["do": "look"],
            ["do": "up", "finger": 2], ["do": "up"], ["do": "wait", "seconds": 1],
            ["do": "pinch", "at": ["x": 195, "y": 400], "scale": 1.6, "rotation": 30, "pan": ["x": 30, "y": 40]],
        ]])
        #expect(!result.isError)
        #expect(result.images == 2)
        #expect(result.text.contains("second finger down at 250, 400"))
        #expect(result.text.contains("moved the second finger to 330, 400"))
        #expect(result.text.contains("spread to 1.6 times as far apart, turned 30°, carried 30, 40"))

        // What the first picture shows: the photo pinched larger with both fingers down.
        let held = ViewerSnapshot.bitmaps(of: example.document, steps: [
            .look, .down(Point2(x: 150, y: 400)), .down(Point2(x: 250, y: 400), finger: 2),
            .move(to: Point2(x: 330, y: 400), seconds: 0.3, finger: 2), .look,
        ]).compactMap { $0.representation(using: .png, properties: [:]) }
        #expect(held.count == 2 && held[0] != held[1])

        for steps in [
            [["do": "down", "finger": 3, "at": ["x": 1, "y": 1]]],
            [["do": "down", "at": ["x": 1, "y": 1]], ["do": "move", "finger": 2, "to": ["x": 9, "y": 9]]],
            [["do": "pinch", "at": ["x": 1, "y": 1], "pan": "left"]],
        ] as [[[String: Any]]] {
            #expect(try call(server, "interact_prototype", ["steps": steps]).isError)
        }
        // The tool says what a step may hold.
        let tools = try #require(try ask(server, "tools/list")["result"] as? [String: Any])
        #expect(String(describing: tools).contains("finger"))
    }

    @Test func aDragMovesWhatItTouches() throws {
        let document = Fixtures.scrollingList().document
        // A wait longer than what is left of the limit is cut to it, not refused. A small
        // limit says so as well as the default 30 seconds, which takes ten to run.
        let pictures = ViewerSnapshot.bitmaps(of: document, steps: [
            .look,
            .drag(from: Point2(x: 195, y: 600), to: Point2(x: 195, y: 300), seconds: 0.3),
            .wait(1), .look,
            .wait(100), .look,
        ], limit: 3)
        #expect(pictures.count == 3)
        let data = pictures.compactMap { $0.representation(using: .png, properties: [:]) }
        #expect(data[0] != data[1])
        // The one-tap picture is the same code path.
        #expect(ViewerSnapshot.bitmap(of: document)?.representation(using: .png, properties: [:]) == data[0])
    }

    /// An outside agent builds screens, a tab bar over all of them, and every kind of flow,
    /// reads them back, and looks at a screen in the middle of the flow.
    @Test func anAgentBuildsScreensAndFlowsOverMCP() throws {
        let store = DocumentStore()
        let server = server(("Flows", store))
        let reference = try call(server, "get_reference").text
        for word in ["add_flow", "kind `screen`", "Morph", "parent: \"device\"", "`screen`: the run starts there"] {
            #expect(reference.contains(word), "\(word)")
        }
        let tools = try ask(server, "tools/list")
        let list = try #require((tools["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        for name in ["view_prototype", "interact_prototype"] {
            let schema = try #require(list.first { $0["name"] as? String == name }?["inputSchema"] as? [String: Any])
            #expect((schema["properties"] as? [String: Any])?["screen"] != nil, "\(name)")
        }

        let batch: [[String: Any]] = [
            ["op": "add_view", "kind": "screen", "name": "Feed", "ref": "feed"],
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card", "parent": "feed",
             "properties": ["x": 16, "y": 120, "width": 358, "height": 200, "fill": "#5E5CE6"]],
            ["op": "add_view", "kind": "screen", "name": "Detail", "ref": "detail"],
            ["op": "add_view", "kind": "view", "name": "Card", "parent": "detail",
             "properties": ["x": 0, "y": 0, "width": 390, "height": 400, "fill": "#5E5CE6"]],
            ["op": "add_view", "kind": "view", "name": "Close", "ref": "close", "parent": "detail",
             "properties": ["x": 16, "y": 500, "width": 100, "height": 44]],
            ["op": "add_view", "kind": "view", "name": "Tab Bar", "parent": "device",
             "properties": ["x": 0, "y": 760, "width": 390, "height": 84, "fill": "#FFFFFF"]],
            ["op": "add_view", "kind": "view", "name": "Loose"],
            ["op": "add_flow", "from": "card", "to": "detail", "style": "Morph"],
            ["op": "add_flow", "from": "close", "back": true],
        ]
        let edit = try call(server, "edit_document", ["operations": batch])
        #expect(!edit.isError, "\(edit.text)")
        #expect(!edit.text.contains("\"error\""), "\(edit.text)")
        #expect(store.screens.map(\.name) == ["Feed", "Detail"])
        // A view with no parent goes on a screen; the tab bar floats over both.
        #expect(store.screen(holding: try #require(store.document.screen.flattened.first { $0.name == "Loose" }).id) != nil)
        #expect(store.document.screen.children.map(\.name) == ["Feed", "Detail", "Tab Bar"])
        #expect(store.flows.map(\.style) == [.morph, .push])

        let document = try call(server, "get_document").text
        let read = try #require(try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any])
        #expect((read["flows"] as? [[String: Any]])?.first?["style"] as? String == "Morph")
        let tree = try #require((read["views"] as? [String: Any])?["children"] as? [[String: Any]])
        #expect(tree.filter { $0["screen"] as? Bool == true }.count == 2)

        // A look that starts on the detail, and a run from there that goes back.
        let look = try call(server, "view_prototype", ["screen": "Detail"])
        #expect(!look.isError && look.images == 1 && look.text.contains("on the screen Detail"))
        let run = try call(server, "interact_prototype", ["screen": "Detail", "steps": [["do": "tap", "at": ["x": 60, "y": 520]], ["do": "wait", "seconds": 1]]])
        #expect(!run.isError && run.images == 1)
        #expect(try call(server, "view_prototype", ["screen": "Card"]).isError)
    }

    @Test func addFlowNotesSourceOnNavigateWithoutOverwritingTap() throws {
        let store = DocumentStore()
        let server = server(("Flows", store))
        let batch: [[String: Any]] = [
            ["op": "add_view", "kind": "screen", "name": "Feed", "ref": "feed"],
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card", "parent": "feed"],
            ["op": "add_view", "kind": "screen", "name": "Detail", "ref": "detail"],
            ["op": "add_view", "kind": "view", "name": "Close", "ref": "close", "parent": "detail"],
            ["op": "add_patch", "kind": "tap", "view": "card", "ref": "cardTap", "source": "Feed.swift:18 onTapGesture"],
            ["op": "add_flow", "from": "card", "to": "detail", "style": "Push", "source": "Feed.swift:24 NavigationLink"],
            ["op": "add_flow", "from": "close", "back": true, "source": "Detail.swift:12 dismiss"],
        ]
        let edit = try call(server, "edit_document", ["operations": batch])
        #expect(!edit.isError && !edit.text.contains("\"error\""), "\(edit.text)")

        let cardID = try #require(store.document.screen.flattened.first { $0.name == "Card" }?.id)
        let closeID = try #require(store.document.screen.flattened.first { $0.name == "Close" }?.id)
        let tapsOnCard = store.document.graph.nodes.filter { $0.kind == PatchKind.tap && $0.layerID == cardID }
        #expect(tapsOnCard.count == 1)
        #expect(tapsOnCard.first?.source == "Feed.swift:18 onTapGesture")
        let tapOnClose = try #require(store.document.graph.nodes.first { $0.kind == PatchKind.tap && $0.layerID == closeID })
        #expect(tapOnClose.source == nil)

        let navigate = try #require(store.document.graph.nodes.first { $0.kind == PatchKind.navigate })
        #expect(navigate.source == "Feed.swift:24 NavigationLink")
        let navigateBack = try #require(store.document.graph.nodes.first { $0.kind == PatchKind.navigateBack })
        #expect(navigateBack.source == "Detail.swift:12 dismiss")
    }

    @Test func toolsRefuseUnknownArgumentsAndBadReferenceRequests() throws {
        let store = DocumentStore()
        let openServer = server(("Sketch", store))

        let misspelled = try call(server(), "get_reference", ["topic": "sketch"])
        #expect(misspelled.isError && misspelled.text.contains("topic") && misspelled.text.contains("topics"))

        let scalarTopics = try call(server(), "get_reference", ["topics": "sketch"])
        #expect(scalarTopics.isError && scalarTopics.text.contains("\"topics\""))

        let mixedTopics = try call(server(), "get_reference", ["topics": ["sketch", "nope"]])
        #expect(mixedTopics.isError && mixedTopics.text.contains("nope") && mixedTopics.text.contains("sketch"))

        let allWithUnknown = try call(server(), "get_reference", ["topics": ["all", "nope"]])
        #expect(allWithUnknown.isError && allWithUnknown.text.contains("nope"))

        let sketchRef = try call(server(), "get_reference", ["topics": ["sketch"]])
        #expect(!sketchRef.isError && sketchRef.text.contains("CSS"))
        #expect(try call(server(), "get_reference", ["document": "Sketch"]).isError)
        #expect(try call(openServer, "get_reference", ["document": "Nope"]).isError)
        #expect(try call(openServer, "get_reference", ["document": 42]).isError)
        #expect(!(try call(openServer, "get_reference", ["document": "Sketch", "topics": ["sketch"]])).isError)

        let badChanges = try call(openServer, "get_changes", ["images": true])
        #expect(badChanges.isError && badChanges.text.contains("images") && badChanges.text.contains("pictures"))

        let badBaseline = try call(openServer, "mark_baseline", ["file": "Foo.swift"])
        #expect(badBaseline.isError && badBaseline.text.contains("file") && badBaseline.text.contains("source"))

        let badList = try call(openServer, "list_documents", ["front": true])
        #expect(badList.isError && badList.text.contains("no arguments"))

        let badUndo = try call(openServer, "undo", ["steps": 2])
        #expect(badUndo.isError && badUndo.text.contains("steps"))
    }

    @Test func variationTargetingWorksAcrossBaselineChangesUndoAndRedo() throws {
        let store = DocumentStore()
        let openServer = server(("Sketch", store))
        let created = try call(openServer, "create_variation", ["title": "Var"])
        let createdJSON = try #require(JSONSerialization.jsonObject(with: Data(created.text.utf8)) as? [String: Any])
        let varID = try #require(createdJSON["variation"] as? String)
        let undo = UndoManager()
        undo.groupsByEvent = false
        let variation = try openServer.variations.find(varID).store
        variation.undoManager = undo

        undo.beginUndoGrouping()
        let baselined = try call(openServer, "mark_baseline", ["variation": varID, "source": "Card.swift"])
        undo.endUndoGrouping()
        #expect(!baselined.isError)
        undo.beginUndoGrouping()
        let edited = try call(openServer, "edit_document", [
            "variation": varID,
            "operations": [["op": "add_view", "kind": "view", "name": "Chip"]],
        ])
        undo.endUndoGrouping()
        #expect(!edited.isError)

        let changes = try call(openServer, "get_changes", ["variation": varID])
        #expect(!changes.isError && changes.text.contains("Chip"))
        #expect(!(try call(openServer, "undo", ["variation": varID])).isError)
        #expect(!variation.document.screen.children.contains { $0.name == "Chip" })
        #expect(!(try call(openServer, "redo", ["variation": varID])).isError)
        #expect(variation.document.screen.children.contains { $0.name == "Chip" })
        #expect(store.document.screen.children.isEmpty)
    }

    @Test func mcpToolsListDeclaresStrictAdditionalPropertiesAndVariationSupport() throws {
        let tools = try #require((try ask(server(), "tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let withVariation: Set<String> = [
            "get_document", "edit_document", "view_prototype", "interact_prototype",
            "inspect_prototype", "profile_scene", "capture_debug_view", "inspect_material", "compare_render_quality",
            "apply_variation", "undo", "redo", "mark_baseline", "get_changes", "compare_prototype",
        ]
        for tool in tools {
            let name = try #require(tool["name"] as? String)
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            let props = try #require(schema["properties"] as? [String: Any])
            #expect(schema["additionalProperties"] as? Bool == false, "\(name)")
            #expect((props["variation"] != nil) == withVariation.contains(name), "\(name)")
        }
    }
}
