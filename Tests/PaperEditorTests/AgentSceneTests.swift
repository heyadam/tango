import CryptoKit
import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct AgentSceneTests {
    @Test func terrainPreparationBoundsSpeculativeWorkAcrossOperations() throws {
        let operations: [[String: Any]] = (0..<40).map { seed in
            ["op": "set_scene", "generate": [["kind": "terrain", "seed": seed]]]
        }
        let plan = try #require(ScenePreparation.Plan(operations))
        #expect(plan.seeds == Array(0..<32))
    }

    @Test func documentedRecipeMakesEditableMotion() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let tools = AssistantToolbox(store: store)
        let op = try JSONSerialization.jsonObject(with: Data(AssistantPrompt.sceneRecipe.utf8))
        undo.beginUndoGrouping()
        let result = tools.call("edit_document", input: ["operations":[op]])
        undo.endUndoGrouping()
        try #require(!result.isError, "\(result.text)")
        let doc = store.document
        let scene = try #require(doc.screen.children.first?.scene)
        #expect(scene.objects.count == 3)
        #expect(store.assets.count == 2)
        let forest = try #require(scene.object(named: "Pines"))
        #expect(forest.shape == .particles && forest.modelName == "Spruce.obj")
        #expect(scene.object(named: "Ridge")?.value("heightMap") == forest.value("heightMap"))
        #expect(scene.value("environment") == .text("Alpenglow"))
        for cable in doc.graph.connections {
            #expect(PatchRegistry.standard.canConnect(from: cable.from, to: cable.to, in: doc.graph))
        }
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 0)
        func snow() throws -> Double { try #require(runtime.resolved.children.first?.scene?.number("snow")) }
        func tap() {
            let point = Point2(x: 100, y: 100)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1/60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 4, step: 0.1)
        }
        #expect(try snow() > 0.8)
        tap()
        #expect(try snow() < 0.01)
        #expect((runtime.resolved.children.first?.scene?.number("weatherTime") ?? 0) > 3)
        tap()
        #expect(try snow() > 0.8)
        undo.undo()
        #expect(store.document.screen.children.isEmpty)
        #expect(store.document.graph.patches.isEmpty)
        undo.redo()
        #expect(store.document == doc)
    }

    @Test func cityAndWaterHaveBoundedReadsStableTargetsAndSharedMaterials() throws {
        let store = DocumentStore()
        let tools = AssistantToolbox(store: store)
        let op: [String: Any] = [
            "op":"add_view","kind":"scene","name":"Port","lighting":"neon","weather":"rain",
            "inputs":["rain":0.4], "generate":[
                ["kind":"city","name":"District","count":90,"fields":["material":"Cladding"]],
                ["kind":"water","name":"Bay"],
            ] as [[String: Any]],
            "materials":["Cladding":"aluminum"],
            "animate":[["object":"Bay","input":"time","mode":"clock"],
                       ["object":"District","input":"rotationY","mode":"loop","seconds":4,"to":360]] as [[String: Any]],
            "frame":"District",
        ]
        let made = tools.call("edit_document", input: ["operations":[op]])
        try #require(!made.isError, "\(made.text)")
        let before = store.document
        let runtime = Runtime(document: before)
        runtime.advance(seconds: 1, step: 0.1)
        let resolved = try #require(runtime.resolved.children.first?.scene?.applyingMaterials())
        #expect(resolved.number("rain") == 0.4)
        #expect(resolved.object(named: "District 90")?.finish == .aluminum)
        #expect(resolved.object(named: "District 90")?.number("roughness") == 0.31)
        #expect((resolved.object(named: "District")?.number("rotationY") ?? 0) > 70)
        #expect((resolved.object(named: "Bay")?.number("time") ?? 0) > 0.8)
        let compact = tools.call("get_document", input: [:]).text
        let full = tools.call("get_document", input: ["full_scenes":true]).text
        #expect(compact.utf8.count * 10 < full.utf8.count)
        #expect(!compact.contains("District 90"))
        let page = tools.call("get_document", input: ["scene":"Port","offset":64]).text
        #expect(page.contains("District 90"))
        let item = try #require(resolved.object(named: "District 90"))
        let edit: [String: Any] = ["op":"set_scene","view":"Port","objects":[["id":item.id,"name":"Tower","x":12] as [String: Any]]]
        #expect(!tools.call("edit_document", input: ["operations":[edit]]).isError)
        let read = tools.call("get_document", input: ["scene":"Port","object":item.id]).text
        #expect(read.contains("Tower") && read.contains("Brushed Aluminum"))
        #expect(tools.call("get_document", input: ["scene":"Port","object":"District"]).text.contains("rotationY"))
    }

    @Test func invalidRecipesLeaveNoAssetsOrGraphChanges() throws {
        let store = DocumentStore()
        let tools = AssistantToolbox(store: store)
        let before = store.document
        let bad: [[String: Any]] = [
            ["generate":[["kind":"city","name":"Town","count":1e300]]],
            ["generate":[["kind":"terrain","name":"Hill"]],"frame":"Absent"],
            ["imports":["../secret.obj":String(repeating:"0",count:64)]],
            ["geometry":"../secret"],
            ["weather":"dust"],
            ["materials":["Surface":"missing"]],
            ["generate":[["kind":"water","name":"Bay"],["kind":"water","name":"bay"]]],
            ["animate":[["input":"weatherTime","mode":"clock"],["input":"weatherTime","mode":"clock"]]],
            ["animate":[["input":"rain","to":1,"seconds":-1]]],
        ]
        for var op in bad {
            op.merge(["op":"add_view","kind":"scene","name":"Stage","ref":"s"]) { _, new in new }
            let result = tools.call("edit_document", input: ["operations":[op]])
            #expect(result.isError, "\(result.text)")
            #expect(store.document == before)
            #expect(store.assets.isEmpty)
            #expect(store.agentRefs.layers["s"] == nil)
        }
    }

    @Test func stagedAssetsRequireDigestAndStandaloneGeometry() throws {
        let store = DocumentStore()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var tools = AssistantToolbox(store: store)
        tools.sceneImportFolder = directory
        let triangle = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
        let hash = try stage(triangle, in: directory)
        let geometry = try stage(Data(#"[{"name":"Sail","model":"Sail.obj"}]"#.utf8), in: directory)
        func add(_ digest: String) -> AssistantToolResult {
            let op: [String: Any] = ["op":"add_view","kind":"scene","imports":["Sail.obj":digest],"geometry":geometry]
            return tools.call("edit_document", input: ["operations":[op]])
        }
        let unsafe = try stage(Data("mtllib outside.mtl\n".utf8) + triangle, in: directory)
        #expect(add(unsafe).isError)
        try triangle.write(to: directory.appending(path: unsafe))
        #expect(add(unsafe).isError)
        #expect(!add(hash).isError)
        #expect(store.assets["Sail.obj"] == triangle)
        #expect(store.document.screen.children.first?.scene?.objects.first?.modelName == "Sail.obj")
    }

    func stage(_ data: Data, in directory: URL) throws -> String {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try data.write(to: directory.appending(path: digest))
        return digest
    }
}

extension AgentSceneTests {
    @Test func presetRejectsDrivenInputsWithoutPartialChanges() throws {
        let store = DocumentStore()
        let tools = AssistantToolbox(store: store)
        let add: Fields = ["op":"add_view","kind":"scene","name":"Weather","weather":"rain",
                           "animate":[["input":"rain","to":0]]]
        #expect(!tools.call("edit_document", input: ["operations":[add]]).isError)
        let before = store.document
        let edit = ["op":"set_scene","view":"Weather","weather":"clear","lighting":"studio"]
        let result = tools.call("edit_document", input: ["operations":[edit]])
        #expect(result.isError && result.text.contains("rain from"))
        #expect(store.document == before)
        let disconnect = ["op":"disconnect","to":"Weather","input":"rain"]
        #expect(!tools.call("edit_document", input: ["operations":[disconnect,edit]]).isError)
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.children.first?.scene?.number("rain") == 0)
    }

    @Test func componentShotsUseTheEditedDefinition() throws {
        let store = DocumentStore()
        let tools = AssistantToolbox(store: store)
        let add: Fields = ["op":"add_view","kind":"scene","name":"Stage","lighting":"studio",
                           "objects":[["name":"Case","shape":"box","scaleX":1.4,"scaleZ":0.2]],
                           "animate":[["input":"cameraYaw","to":40]]]
        #expect(!tools.call("edit_document", input: ["operations":[add]]).isError)
        store.selectedLayers = [try #require(store.document.screen.children.first?.id)]
        let component = try #require(store.createComponentFromSelection(named: "Study"))
        store.enterComponent(component)
        let before = store.fullDocument
        let result = tools.call("view_prototype", input: ["scene":"Stage","shots":[["yaw":0],["yaw":80]]])
        try #require(result.images.count == 2, "\(result.text)")
        #expect(result.images.first != result.images.last)
        #expect(store.fullDocument == before)
        #expect(store.scope == component)
    }

    @Test(arguments: [true,false])
    func variationsRemapSceneFilesAfterConflicts(external: Bool) throws {
        let parent = DocumentStore()
        let variations = AgentVariationStore()
        let lead = AssistantSession(store: parent) { FakeTransport() }
        let team = AgentTeam(parent: parent, lead: lead, briefs: [.init(name:"A",brief:"Test")])
        let entry = try variations.create(title:"B", in:parent)
        let copy = external ? entry.store : team.runs[0].store
        let files = ["Body.obj","Tint.png","Hill.png","Sky.hdr"]
        for file in files {
            parent.addAsset(Data([0]), named:file)
            copy.addAsset(Data([1]), named:file)
        }
        let view = copy.addView(.scene, name:"Stage")
        copy.setScene(of: view) {
            $0.values["environment"] = .text("Sky.hdr")
            $0.objects = [SceneObject(shape:.model, model:"Body.obj", values:["texture":.text("Tint.png"),"heightMap":.text("Hill.png")])]
        }
        if external { _ = try variations.apply(entry.id) }
        else { team.apply(team.runs[0]) }
        let scene = try #require(parent.document.layer(view)?.scene)
        let item = try #require(scene.objects.first)
        for name in [scene.environmentFile,item.modelName,item.textureName,item.value("heightMap").textValue] {
            let file = try #require(name)
            #expect(parent.assets[file] == Data([1]))
        }
        for file in files { #expect(parent.assets[file] == Data([0])) }
    }

    @Test func liveMCPPreparesOneTerrainAndReturnsBothPictures() async throws {
        let documents = OpenDocuments()
        let store = DocumentStore()
        documents.open(store, name:"Terrain")
        let server = AgentServer(documents:documents)
        let op = try JSONSerialization.jsonObject(with: Data(AssistantPrompt.sceneRecipe.utf8))
        let args: Fields = ["operations":[op],"preview":["scene":"Peak","shots":[["yaw":0],["yaw":25]]] as Fields]
        let call: Fields = ["jsonrpc":"2.0","id":1,"method":"tools/call","params":["name":"edit_document","arguments":args] as Fields]
        let data = try JSONSerialization.data(withJSONObject:call)
        let answer = await server.handleLive(data)
        let response = try #require(answer)
        let reply = try #require(try JSONSerialization.jsonObject(with: response) as? Fields)
        let result = try #require(reply["result"] as? Fields)
        let content = try #require(result["content"] as? [Fields])
        #expect(content.count { $0["type"] as? String == "image" } == 2)
        #expect(store.assets.count == 2)
    }
}

extension AgentSceneTests {
    @Test func aConcurrentEditInvalidatesPreparedWorkAndKeepsActivityVisible() async throws {
        let documents = OpenDocuments()
        let store = DocumentStore()
        documents.open(store, name: "Scene")
        let server = AgentServer(documents: documents)
        let op = try JSONSerialization.jsonObject(with: Data(AssistantPrompt.sceneRecipe.utf8))
        func request(_ operation: Any) throws -> Data {
            let args: Fields = ["operations": [operation]]
            let params: Fields = ["name": "edit_document", "arguments": args]
            return try JSONSerialization.data(withJSONObject: ["id": 1, "method": "tools/call", "params": params] as Fields)
        }
        let second = try request(["op": "add_view", "name": "Newer", "kind": "view"])
        var events = [String]()
        server.onActivity = { name in
            events.append(name ?? "idle")
            if events.count == 1 { _ = server.handle(second) }
        }
        let answer = await server.handleLive(try request(op))
        let data = try #require(answer)
        #expect(String(decoding: data, as: UTF8.self).contains("Document changed"))
        #expect(events == ["edit_document", "edit_document", "idle"])
        #expect(store.document.screen.children.map(\.name) == ["Newer"])
        #expect(store.assets.isEmpty)
    }

    @Test func switchingWindowsDuringPreparationCannotRetargetTheEdit() async throws {
        let documents = OpenDocuments()
        let first = DocumentStore(), second = DocumentStore()
        documents.open(first, name:"First")
        documents.open(second, name:"Second")
        documents.bringToFront(first)
        let server = AgentServer(documents:documents)
        server.onActivity = { if $0 != nil { documents.bringToFront(second) } }
        let op = try JSONSerialization.jsonObject(with: Data(AssistantPrompt.sceneRecipe.utf8))
        let args: Fields = ["operations":[op]]
        let call: Fields = ["jsonrpc":"2.0","id":1,"method":"tools/call","params":["name":"edit_document","arguments":args] as Fields]
        let response = await server.handleLive(try JSONSerialization.data(withJSONObject:call))
        let data = try #require(response)
        #expect(String(decoding:data, as:UTF8.self).contains("target changed"))
        #expect(first.document.screen.children.isEmpty && second.document.screen.children.isEmpty)
    }

    @Test func renamedGroupCanBeReusedAndCyclesStillFail() throws {
        let store = DocumentStore()
        let tools = AssistantToolbox(store: store)
        let initial: Fields = ["op":"add_view","kind":"scene","name":"Room","objects":[["name":"One","shape":"group"]]]
        #expect(!tools.call("edit_document", input:["operations":[initial]]).isError)
        let id = try #require(store.document.screen.children.first?.scene?.objects.first?.id)
        let edit: Fields = ["op":"set_scene","view":"Room","objects":[
            ["id":id,"name":"Two"], ["name":"One","shape":"group","parent":"TWO"],
            ["name":"Lamp","shape":"light","parent":"one"]]]
        #expect(!tools.call("edit_document", input:["operations":[edit]]).isError)
        let before = store.document
        let scene = try #require(before.screen.children.first?.scene)
        #expect(scene.descendants(of:id).count == 2)
        let cycle: Fields = ["op":"set_scene","view":"Room","objects":[["name":"Two","parent":"One"]]]
        #expect(tools.call("edit_document", input:["operations":[cycle]]).isError)
        #expect(store.document == before)
    }
}
