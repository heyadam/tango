import AppKit
import Foundation
import PaperEngine
import PaperModel
import PaperRender
import Testing
@testable import PaperEditor

/// Editing scene views: the store's commands, the ports a scene's patch shows, and what an
/// agent may send.
@Suite struct SceneStoreTests {
    private func edit(_ store: DocumentStore, _ operations: [[String: Any]]) -> (errors: [String], created: [String: String]) {
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        return ((answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }, answer["created"] as? [String: String] ?? [:])
    }

    /// What get_document says of the view called `name`, wherever in its answer that is.
    private func described(_ store: DocumentStore, _ name: String) throws -> [String: Any] {
        let text = AssistantToolbox(store: store).call("get_document", input: [:]).text
        let document = try JSONSerialization.jsonObject(with: Data(text.utf8))
        func find(_ any: Any) -> [String: Any]? {
            if let view = any as? [String: Any] {
                if view["name"] as? String == name, view["scene"] != nil { return view }
                for value in view.values { if let found = find(value) { return found } }
            }
            for item in any as? [Any] ?? [] { if let found = find(item) { return found } }
            return nil
        }
        return try #require(find(document), "\(text.prefix(600))")
    }

    @Test func duplicateAndScatterKeepIndependentPortsAndAssets() throws {
        let store = DocumentStore()
        let id = store.addView(.scene)
        let plane = try #require(store.addSceneObject(.plane, named: "Hill", to: id))
        func set(_ key: String, _ value: Value) {
            store.setSceneInput(SceneUse.Key(object: plane, input: key), of: id, to: value)
        }
        set("heightMap", .text("Peak.png"))
        set("scaleX", .number(22))
        set("scaleY", .number(3))
        set("relief", .number(2))
        set("texture", .text("Rock.jpg"))
        let clone = try #require(store.duplicateSceneObject(plane, in: id))
        let emitter = try #require(store.scatterSceneObject(on: plane, in: id))
        set("scaleX", .number(10))
        let layer = try #require(store.document.layer(id))
        let scene = try #require(layer.scene)
        #expect(scene.object(clone)?.name == "Hill 2")
        #expect(scene.object(clone)?.number("scaleX") == 22)
        let copies = try #require(scene.object(emitter))
        #expect(copies.value("placement") == .text("Surface"))
        #expect(copies.number("spreadX") == 22 && copies.number("relief") == 6)
        #expect(SceneSections.matching(scene.objects, filter: "PARTICLES") == [copies])
        let names: Set<String> = ["Peak.png", "Rock.jpg"]
        #expect(DocumentFragment.assetNames(in: [layer], among: names) == names)
        let pasted = DocumentFragment.renaming(layer, ["Peak.png": "Peak 2.png"])
        #expect(pasted.scene?.object(emitter)?.value("heightMap") == .text("Peak 2.png"))
        #expect(scene.object(emitter)?.value("heightMap") == .text("Peak.png"))
        let node = try #require(store.viewNode(for: id))
        #expect(store.registry.ports(for: node).input("scene.\(emitter).scatterMask")?.type == .text)
    }

    @Test func aSceneIsEditedThroughTheStoreAndEveryStepUndoes() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        func step(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }
        var id = LayerID()
        step { id = store.addView(.scene) }
        #expect(store.document.layer(id)?.type == .scene)
        let box = try #require(store.document.layer(id)?.scene?.objects.first)
        var ball: String?
        step { ball = store.addSceneObject(.sphere, to: id) }
        step { store.addSceneObject(.sphere, to: id) }
        #expect(store.document.layer(id)?.scene?.objects.map(\.name) == ["Box", "Sphere", "Sphere 2"])
        let sphere = try #require(ball)

        // The patch shows the camera's two angles to begin with, and the rest once chosen or cabled.
        func shown() throws -> [String] {
            store.visiblePorts(for: try #require(store.viewNode(for: id))).inputs.map(\.id).filter { $0.hasPrefix("scene.") }
        }
        #expect(try shown() == SceneUse.presetPorts)
        let turn = SceneUse.portID(object: sphere, "rotationY")
        step { store.setScenePort(turn, of: id, shown: true) }
        #expect(try shown().contains(turn))
        step { store.setScenePort(turn, of: id, shown: false) }
        #expect(try !shown().contains(turn))
        var source = NodeID()
        step { source = store.addPatch("value") }
        let patch = try #require(store.viewNode(for: id))
        step { #expect(store.connect(from: PortRef(node: source, port: "value"), to: PortRef(node: patch.id, port: turn))) }
        #expect(try shown().contains(turn))

        // A value set on the patch is the scene's, and reads back from it.
        let ports = store.registry.ports(for: patch)
        step { store.setLiteral(.number(2), node: patch.id, port: SceneUse.portID(object: sphere, "scale")) }
        step { store.setLiteral(.text("Sunset"), node: patch.id, port: SceneUse.portID("environment")) }
        #expect(store.document.layer(id)?.scene?.object(sphere)?.number("scale") == 2)
        #expect(store.literal(for: try #require(ports.input(SceneUse.portID("environment"))), of: patch) == .text("Sunset"))
        #expect(store.literal(for: try #require(ports.input(SceneUse.portID(object: box.id, "color"))), of: patch) == box.value("color"))

        // Renaming keeps the cable; removing the object takes it away, and undo brings both back.
        step { store.renameSceneObject(sphere, to: "Planet", in: id) }
        #expect(store.registry.ports(for: try #require(store.viewNode(for: id))).input(turn)?.name == "Planet Rotation Y")
        #expect(store.document.graph.connections.count == 1)
        step { store.removeSceneObject(sphere, from: id) }
        #expect(store.document.graph.connections.isEmpty)
        undo.undo()
        #expect(store.document.graph.connections.count == 1)
        #expect(store.document.layer(id)?.scene?.object(sphere)?.name == "Planet")
    }

    @Test func agentsNameAnHDRIOrAPolyHavenModelAndALaterFileWins() throws {
        let store = DocumentStore()
        store.assets["sky.hdr"] = Data([1])
        let made = edit(store, [["op": "add_view", "kind": "scene", "name": "Room", "ref": "room",
                                 "objects": [["name": "Chair", "model": "polyhaven:ArmChair_01@1k"], ["name": "Waiting", "shape": "model"]],
                                 "inputs": ["environment": "polyhaven:lilienstein@2k", "backdrop": true]]])
        #expect(made.errors == [], "\(made.errors)")
        let room = try #require(store.document.screen.flattened.first { $0.name == "Room" })
        #expect(room.scene?.value("environment") == .text("polyhaven:lilienstein@2k"))
        #expect(room.scene?.object(named: "Chair")?.modelName == "polyhaven:ArmChair_01@1k")
        // A model object may wait for a cable; get_document says it has none yet.
        #expect(room.scene?.object(named: "Waiting")?.shape == .model)
        let waiting = try #require((try described(store, "Room")["scene"] as? [String: Any])?["objects"] as? [[String: Any]])
        #expect(waiting.first { $0["name"] as? String == "Waiting" }?["shape_error"] != nil)
        #expect(edit(store, [["op": "set_scene", "view": room.id.uuidString, "inputs": ["environment": "sky.hdr"]]]).errors == [])
        #expect(store.document.layer(room.id)?.scene?.value("environment") == .text("sky.hdr"))
        #expect(edit(store, [["op": "set_scene", "view": room.id.uuidString, "inputs": ["environment": "Mars"]]]).errors.count == 1)
        #expect(edit(store, [["op": "set_scene", "view": room.id.uuidString, "inputs": ["environment": "sunset"]]]).errors == [])
        #expect(store.document.layer(room.id)?.scene?.value("environment") == .text("Sunset"))
    }

    @Test func aCabledModelIsWhatTheInspectorJudges() throws {
        var document = PaperModel.Document()
        var view = Layer.new(.scene, name: "Scene")
        view.scene = SceneUse(objects: [SceneObject(id: "m", name: "M", shape: .model)])
        document.screen.children = [view]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let object = try #require(store.document.layer(view.id)?.scene?.objects.first)
        #expect(SceneSections.problem(with: object, in: view.id, store: store)?.contains("Choose") == true)
        let patch = try #require(store.viewNode(for: view.id))
        store.apply("Cable") { document in
            let value = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text("polyhaven:chair@1k")], valueType: .text))
            document.graph.connect(from: PortRef(node: value, port: "value"), to: PortRef(node: patch.id, port: "scene.m.model"))
        }
        // Nothing runs it: nothing is said of what the cable will bring.
        #expect(SceneSections.problem(with: object, in: view.id, store: store) == nil)
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 1.0 / 60)
        store.runtime = runtime
        #expect(SceneSections.problem(with: object, in: view.id, store: store)?.contains("chair") == true)
    }

    @Test func aViewBecomesASceneAndBackWithWhatIsInIt() throws {
        let store = DocumentStore()
        let box = store.addView(.stack)
        store.open(box)
        let inner = store.addView(.text)
        store.closeView()
        store.convert(box, to: .scene)
        let scene = try #require(store.document.layer(box))
        #expect(scene.type == .scene && scene.children.map(\.id) == [inner])
        // It still arranges what is in it.
        #expect(scene.arrangement == .stack)
        store.convert(box, to: .shader)
        #expect(store.document.layer(box)?.scene == nil && store.document.layer(box)?.type == .shader)
        store.convert(box, to: .scene)
        store.convert(box, to: .stack)
        #expect(store.document.layer(box)?.scene == nil && store.document.layer(box)?.type == .stack)
        #expect(store.document.layer(box)?.children.map(\.id) == [inner])
        #expect(store.viewNode(for: box)?.scene == nil)
    }

    @Test func aDuplicatedSceneKeepsItsObjectsAndACopyIsItsOwn() throws {
        let store = DocumentStore()
        let id = store.addView(.scene)
        store.setSceneInput(SceneUse.Key(input: "cameraYaw"), of: id, to: .number(40))
        store.selectedLayers = [id]
        store.duplicateSelectedLayers()
        let scenes = store.document.screen.flattened.filter { $0.type == .scene }
        #expect(scenes.count == 2)
        #expect(scenes.allSatisfy { $0.scene?.number("cameraYaw") == 40 && $0.scene?.objects.count == 1 })
        let copy = try #require(scenes.first { $0.id != id })
        store.setSceneInput(SceneUse.Key(input: "cameraYaw"), of: copy.id, to: .number(-10))
        #expect(store.document.layer(id)?.scene?.number("cameraYaw") == 40)
    }

    @Test func sceneReferencesResolveAfterInsertionAndSurviveRenames() throws {
        let store = DocumentStore()
        let result = edit(store, [["op": "add_view", "kind": "scene", "name": "Room", "objects": [
            ["name": "Knob", "shape": "sphere", "material": "Brass", "parent": "Door"],
            ["name": "Brass", "shape": "material", "metalness": 0.91],
            ["name": "Door", "shape": "group"],
        ]]])
        #expect(result.errors.isEmpty)
        let layer = try #require(store.document.screen.children.first)
        let door = try #require(layer.scene?.object(named: "Door"))
        store.renameSceneObject(door.id, to: "Panel", in: layer.id)
        let scene = try #require(store.document.layer(layer.id)?.scene)
        #expect(scene.object(named: "Knob")?.parentID == door.id)
        #expect(scene.applyingMaterials().object(named: "Knob")?.number("metalness") == 0.91)
        let invalid = edit(store, [["op": "set_scene", "view": "Room", "objects": [["name": "Panel", "parent": "Panel"]]]])
        #expect(!invalid.errors.isEmpty)
    }

    @Test func anAgentBuildsAndChangesAScene() throws {
        let store = DocumentStore()
        let made = edit(store, [
            ["op": "add_view", "kind": "scene", "name": "Stage", "ref": "stage", "objects": [
                ["name": "Ball", "shape": "sphere", "color": "#FF0000", "metalness": 1, "Rotation Y": 20],
                ["name": "Ground", "shape": "Plane", "y": -0.5, "scale": 4],
            ], "inputs": ["Camera Pitch": 25, "environment": "Night"]],
            ["op": "add_patch", "kind": "value", "ref": "turn", "inputs": ["value": 30]],
            ["op": "connect", "from": "turn", "output": "value", "to": "stage", "input": "Ball Rotation Y"],
            ["op": "connect", "from": "turn", "output": "value", "to": "stage", "input": "cameraYaw"],
        ])
        #expect(made.errors == [], "\(made.errors)")
        let stage = try #require(store.document.screen.flattened.first { $0.name == "Stage" })
        let scene = try #require(stage.scene)
        // Given its objects, it has only those: not the box a new scene starts with.
        #expect(scene.objects.map(\.name) == ["Ball", "Ground"])
        #expect(scene.objects.map(\.shape) == [.sphere, .plane])
        #expect(scene.object(named: "Ball")?.value("color") == .color(ColorValue(hex: "#FF0000")!))
        #expect(scene.object(named: "Ball")?.number("rotationY") == 20)
        #expect(scene.number("cameraPitch") == 25 && scene.value("environment") == .text("Night"))
        #expect(store.document.graph.connections.count == 2)

        let changed = edit(store, [["op": "set_scene", "view": "Stage", "inputs": ["rayTracing": false], "remove": ["Ground"], "objects": [
            ["name": "Ball", "roughness": 0.1], ["name": "Ring", "shape": "torus"],
        ]]])
        #expect(changed.errors == [], "\(changed.errors)")
        let after = try #require(store.document.layer(stage.id)?.scene)
        #expect(after.objects.map(\.name) == ["Ball", "Ring"])
        #expect(after.object(named: "Ball")?.id == scene.object(named: "Ball")?.id)
        #expect(after.object(named: "Ball")?.number("roughness") == 0.1 && after.object(named: "Ball")?.number("metalness") == 1)
        #expect(after.value("rayTracing") == .bool(false))
        // The cable into the ball survived the change.
        #expect(store.document.graph.connections.count == 2)

        let read = try described(store, "Stage")
        let told = try #require(read["scene"] as? [String: Any])
        #expect((told["objects"] as? [[String: Any]])?.map { $0["name"] as? String } == ["Ball", "Ring"])
        #expect((told["inputs"] as? [String: Any])?["environment"] as? String == "Night")
        #expect((read["in"] as? [String])?.contains("Ball Rotation Y: number") == true)
    }

    @Test func anAgentRenamesASceneObjectByItsID() throws {
        let store = DocumentStore()
        let made = edit(store, [["op": "add_view", "kind": "scene", "name": "Stage", "ref": "stage", "objects": [
            ["name": "Ball", "shape": "sphere"], ["name": "Cube", "shape": "box"],
        ]]])
        #expect(made.errors == [], "\(made.errors)")
        let stage = try #require(store.document.screen.flattened.first { $0.name == "Stage" })
        let told = try #require((try described(store, "Stage")["scene"] as? [String: Any])?["objects"] as? [[String: Any]])
        let id = try #require(told.first { $0["name"] as? String == "Ball" }?["id"] as? String)

        let renamed = edit(store, [["op": "set_scene", "view": "Stage", "objects": [["id": id, "name": "Planet", "roughness": 0.2]]]])
        #expect(renamed.errors == [], "\(renamed.errors)")
        let scene = try #require(store.document.layer(stage.id)?.scene)
        #expect(scene.objects.map(\.name) == ["Planet", "Cube"])
        #expect(scene.object(id)?.number("roughness") == 0.2)

        #expect(edit(store, [["op": "set_scene", "view": "Stage", "objects": [["id": id, "name": "Cube"]]]]).errors.count == 1)
        #expect(edit(store, [["op": "set_scene", "view": "Stage", "objects": [["id": "nope", "name": "Ghost"]]]]).errors.count == 1)
        #expect(store.document.layer(stage.id)?.scene?.objects.map(\.name) == ["Planet", "Cube"])
    }

    @Test func anAgentReachesGlowSizeClearnessSoftnessAndEmitters() throws {
        let store = DocumentStore()
        let made = edit(store, [
            ["op": "add_view", "kind": "scene", "name": "Sky", "ref": "sky", "objects": [
                ["name": "Sun", "shape": "sphere", "emission": 3, "Emission Color": "#FFAA00"],
                ["name": "Cloud", "shape": "sphere", "softness": 0.8, "scaleY": 0.5],
                ["name": "Rain", "shape": "particles", "count": 500, "particle": "Capsule", "stretch": 6, "opacity": 0.5],
            ], "inputs": ["bloom": 1.2]],
            ["op": "add_patch", "kind": "time", "ref": "clock"],
            ["op": "connect", "from": "clock", "output": "time", "to": "sky", "input": "Rain Time"],
        ])
        #expect(made.errors == [], "\(made.errors)")
        let scene = try #require(store.document.screen.flattened.first { $0.name == "Sky" }?.scene)
        #expect(scene.object(named: "Sun")?.number("emission") == 3)
        #expect(scene.object(named: "Sun")?.value("emissionColor") == .color(ColorValue(hex: "#FFAA00")!))
        #expect(scene.object(named: "Cloud")?.number("scaleY") == 0.5 && scene.object(named: "Cloud")?.number("scaleX") == 1)
        #expect(scene.object(named: "Rain")?.shape == .particles && scene.object(named: "Rain")?.number("count") == 500)
        #expect(scene.number("bloom") == 1.2)
        #expect(store.document.graph.connections.count == 1)

        let read = try described(store, "Sky")
        let objects = try #require((read["scene"] as? [String: Any])?["objects"] as? [[String: Any]])
        // An emitter's own inputs are told for the emitter only.
        #expect(objects.first { $0["name"] as? String == "Rain" }?["count"] as? Double == 500)
        #expect(objects.first { $0["name"] as? String == "Cloud" }?["count"] == nil)
        #expect(objects.first { $0["name"] as? String == "Cloud" }?["softness"] as? Double == 0.8)
        #expect((read["in"] as? [String])?.contains("Rain Time: number") == true)
        // And the reference tells agents about them.
        let reference = AssistantPrompt.reference(registry: .standard, components: [])
        for word in ["`emission`", "`bloom`", "`scaleY`", "`transmission`", "`softness`", "`particles`"] {
            #expect(reference.contains(word), "\(word)")
        }
    }

    @Test func anAgentHearsWhatASceneCannotTake() throws {
        let store = DocumentStore()
        #expect(edit(store, [["op": "add_view", "kind": "scene", "name": "Stage"]]).errors == [])
        func problem(_ operation: [String: Any]) -> String {
            var operation = operation
            operation["op"] = "set_scene"
            operation["view"] = "Stage"
            return edit(store, [operation]).errors.first ?? ""
        }
        let before = store.document
        #expect(problem(["objects": [["name": "New", "shape": "teapot"]]]).contains("Unknown shape"))
        #expect(problem(["objects": [["name": "New"]]]).contains("needs a shape"))
        #expect(problem(["objects": [["name": "New", "model": "chair.usdz"]]]).contains("no model file"))
        #expect(problem(["objects": [["name": "Box", "wobble": 3]]]).contains("no input"))
        #expect(problem(["objects": [["name": "Box", "x": 1e300]]]).contains("too large"))
        #expect(problem(["inputs": ["environment": "Underwater"]]) != "")
        #expect(problem(["remove": ["Nobody"]]).contains("no object"))
        #expect(problem([:]).contains("Missing"))
        // A failed change leaves nothing behind.
        #expect(store.document == before)
        #expect(edit(store, [["op": "add_view", "kind": "text", "objects": [["name": "A", "shape": "box"]]]]).errors.first?.contains("Only a scene") == true)
        #expect(edit(store, [["op": "set_scene", "view": "Screen", "inputs": ["exposure": 2]]]).errors.first?.contains("not a scene view") == true)
        // A model the document has is taken.
        store.assets["chair.usdz"] = Data([1, 2, 3])
        #expect(problem(["objects": [["name": "Chair", "model": "chair.usdz"]]]) == "")
        #expect(store.document.screen.flattened.first { $0.name == "Stage" }?.scene?.object(named: "Chair")?.shape == .model)
        let read = try described(store, "Stage")
        let chair = ((read["scene"] as? [String: Any])?["objects"] as? [[String: Any]])?.first { $0["name"] as? String == "Chair" }
        #expect(chair?["shape_error"] != nil)
    }

    @Test func aViewWhosePortsWereChosenShowsTheCameraOnceItIsAScene() throws {
        let store = DocumentStore()
        let box = store.addView(.stack)
        store.setPort(ViewInput(.opacity), of: box, shown: true)
        store.convert(box, to: .scene)
        let shown = store.visiblePorts(for: try #require(store.viewNode(for: box))).inputs.map(\.id)
        #expect(SceneUse.presetPorts.allSatisfy(shown.contains))
        #expect(shown.contains("opacity"))
    }

    @Test func whatChangedInASceneIsCarriedBackToCode() throws {
        let store = DocumentStore()
        let id = store.addView(.scene)
        let box = try #require(store.document.layer(id)?.scene?.objects.first)
        store.markBaseline()
        store.setSceneInput(SceneUse.Key(input: "cameraPitch"), of: id, to: .number(30))
        store.setSceneInput(SceneUse.Key(object: box.id, input: "metalness"), of: id, to: .number(1))
        store.addSceneObject(.torus, to: id)
        let report = AssistantToolbox(store: store).call("get_changes", input: [:]).text
        #expect(report.contains("scene_inputs") && report.contains("cameraPitch"))
        #expect(report.contains("scene_objects") && report.contains("metalness") && report.contains("torus"))
        store.removeSceneObject(box.id, from: id)
        #expect(AssistantToolbox(store: store).call("get_changes", input: [:]).text.contains("scene_removed"))
    }
}
