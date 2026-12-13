import Foundation
import PaperEngine
import PaperModel
import Testing
import simd
@testable import PaperEditor

@Suite struct SceneSpaceTests {
    private var assembly: [SceneObject] {
        [
            SceneObject(id: "Door", shape: .box, parentID: "Hinge", materialID: "Paint", values: ["x": .number(0.25)]),
            SceneObject(id: "Hinge", shape: .group, parentID: "Rig", values: ["rotationY": .number(90)]),
            SceneObject(id: "Rig", shape: .group, values: ["scale": .number(2)]),
            SceneObject(id: "Paint", shape: .material, values: ["color": .color(SceneViewTests.red), "roughness": .number(0.1)]),
        ]
    }

    @Test func nestedPlacementsAndSharedSurface() throws {
        let document = SceneViewTests.document(assembly)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        var scene = try #require(runtime.resolved.children.first?.scene)
        let space = SceneSpace(scene)
        let center = try #require(space["Door"]?.world.columns.3)
        #expect(abs(center.z + 0.5) < 0.001)
        let hit = try #require(space.pick(Point2(x: 50, y: 60), size: SceneViewTests.size))
        #expect(hit.id == "Door" && abs(hit.position.z - 0.5) < 0.001)
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(ViewerSnapshot.bitmap(of: document), at: .zero, in: document)))
        scene.objects[0].values["roughness"] = .number(0.7)
        #expect(scene.applyingMaterials().object("Door")?.number("roughness") == 0.7)
        scene.objects[0].values["pickable"] = .bool(false)
        #expect(SceneSpace(scene).pick(Point2(x: 50, y: 60), size: SceneViewTests.size) == nil)
        #expect(SceneSpace(scene).pick(Point2(x: 50, y: 60), size: SceneViewTests.size, editing: true)?.id == "Door")
        scene.objects[0].values["pickable"] = nil
        scene.objects[2].values["visible"] = .bool(false)
        #expect(SceneSpace(scene).pick(Point2(x: 50, y: 60), size: SceneViewTests.size) == nil)
        scene.objects[2].parentID = "Hinge"
        scene.settleStoredValues()
        let once = scene
        scene.settleStoredValues()
        #expect(once == scene && scene.object("Rig")?.parentID == nil)
    }

    @Test func pickingUsesLocalCoordinatesAndOcclusion() throws {
        var objects = assembly
        objects[2].values["scale"] = .number(0.4)
        for blocked in [false, true] {
            if blocked { objects.append(SceneObject(id: "Wall", shape: .box, values: ["z": .number(1)])) }
            let doc = SceneViewTests.document(objects)
            let store = DocumentStore(package: DocumentPackage(document: doc))
            let pick = store.addTouchPatch("scenePick", for: doc.screen.children[0].id)
            store.setLiteral(.text("Rig"), node: pick, port: "target")
            let runtime = Runtime(document: store.document)
            func read(_ port: String) -> Value? { runtime.outputValue(PortRef(node: pick, port: port)) }
            runtime.tick(dt: 0)
            let point = Point2(x: 70, y: 90)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            #expect(read("down") == .bool(!blocked))
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1 / 60)
            #expect(read("tap") == .pulse(!blocked))
            #expect(read("id") == .text(blocked ? "" : "Door"))
            runtime.tick(dt: 1 / 60)
            #expect(read("tap") == .pulse(false))
        }
    }

    @Test func zHandleTracksPerspectiveAwayFromTheCenter() throws {
        let object = SceneObject(id: "A", shape: .sphere, values: ["x": .number(0.5)])
        let doc = SceneViewTests.document([object])
        let store = DocumentStore(package: DocumentPackage(document: doc))
        let scene = try #require(store.document.screen.children.first?.scene)
        let drag = SceneDrag(scene: scene, object: object, mode: .move, size: SceneViewTests.size, axis: 2)
        let z = try #require(drag.changes(CGSize(width: 10, height: 0))["z"])
        let a = try #require(SceneMath.screenPoint(SIMD3(0.5, 0, 0), in: scene, size: SceneViewTests.size))
        let b = try #require(SceneMath.screenPoint(SIMD3(0.5, 0, Float(z)), in: scene, size: SceneViewTests.size))
        #expect(abs(b.x - a.x - 10) < 0.001)
    }

    @Test func zHandleFollowsHorizontalDragsAfterAQuarterOrbit() throws {
        let object = SceneObject(id: "A", shape: .sphere)
        let doc = SceneViewTests.document([object], values: ["cameraYaw": .number(90)])
        let scene = try #require(doc.screen.children.first?.scene)
        let size = SceneViewTests.size
        let drag = SceneDrag(scene: scene, object: object, mode: .move, size: size, axis: 2)
        let z = try #require(drag.changes(CGSize(width: 10, height: 0))["z"])
        let start = try #require(SceneMath.screenPoint(.zero, in: scene, size: size))
        let end = try #require(SceneMath.screenPoint(SIMD3(0, 0, Float(z)), in: scene, size: size))
        #expect(abs(end.x - start.x - 10) < 0.001)
    }

    @Test func anAxisPointingAtTheCameraIsNeitherGrabbedNorDragged() throws {
        // Pitched 3° above the horizon, Z points almost straight at the eye.
        let object = SceneObject(id: "A", shape: .sphere)
        let doc = SceneViewTests.document([object], values: ["cameraYaw": .number(0), "cameraPitch": .number(3)])
        let scene = try #require(doc.screen.children.first?.scene)
        let drag = SceneDrag(scene: scene, object: object, mode: .move, size: SceneViewTests.size, axis: 2)
        #expect(drag.changes(CGSize(width: 10, height: 10)).isEmpty)
        let free = SceneDrag(scene: scene, object: object, mode: .move, size: SceneViewTests.size, axis: nil)
        #expect(!free.changes(CGSize(width: 10, height: 0)).isEmpty)

        // A collapsed handle is drawn on the origin: a press there drags freely.
        let origin = CGPoint(x: 50, y: 60)
        let handles = [origin, CGPoint(x: 108, y: 60), CGPoint(x: 50, y: 2), origin]
        #expect(SceneDrag.axis(at: origin, handles: handles) == nil)
        #expect(SceneDrag.axis(at: CGPoint(x: 106, y: 61), handles: handles) == 0)
        #expect(SceneDrag.axis(at: CGPoint(x: 50, y: 4), handles: handles) == 1)
    }

    @Test func extractedMaterialRespondsToCablesAndLocalOverrides() throws {
        let store = DocumentStore()
        let layer = store.addView(.scene)
        let box = try #require(store.document.layer(layer)?.scene?.objects.first?.id)
        let key = SceneUse.Key(object: box, input: "roughness")
        store.setSceneInput(key, of: layer, to: .number(0.2))
        let shared = try #require(store.extractMaterial(from: box, in: layer))
        let copy = try #require(store.duplicateSceneObject(box, in: layer))
        let node = try #require(store.viewNode(for: layer))
        let slider = store.addPatch("control.slider")
        store.setLiteral(.number(0.8), node: slider, port: "value")
        #expect(store.connect(from: PortRef(node: slider, port: "value"),
                              to: PortRef(node: node.id, port: SceneUse.portID(object: shared, "roughness"))))
        store.setSceneInput(key, of: layer, to: .number(0.4))
        let pick = try #require(store.addScenePick(copy, in: layer))
        store.renameSceneObject(copy, to: "New name", in: layer)
        #expect(store.document.graph.node(pick)?.inputs["target"] == .text(copy))
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        let scene = try #require(runtime.resolved.find(layer)?.scene?.applyingMaterials())
        #expect(scene.object(box)?.number("roughness") == 0.4)
        #expect(scene.object(copy)?.number("roughness") == 0.8)
    }

    @Test func viewportDragFollowsPointerAndGroupCopiesKeepSharedReferences() throws {
        let doc = SceneViewTests.document(assembly)
        let store = DocumentStore(package: DocumentPackage(document: doc))
        let layer = doc.screen.children[0].id
        let scene = try #require(store.document.layer(layer)?.scene)
        let drag = SceneDrag(scene: scene, object: scene.object("Door"), mode: .move, size: SceneViewTests.size, axis: nil)
        let changes = drag.changes(CGSize(width: 13, height: -3))
        store.setScene(of: layer, interactive: true) { next in
            for (key, value) in changes { next.set(.number(value), for: .init(object: "Door", input: key)) }
        }
        store.endInteractive("Move")
        let moved = try #require(store.document.layer(layer)?.scene)
        let c = try #require(SceneSpace(moved)["Door"]?.world.columns.3)
        let point = try #require(SceneMath.screenPoint(SIMD3(c.x, c.y, c.z), in: moved, size: SceneViewTests.size))
        #expect(abs(point.x - 63) < 0.001 && abs(point.y - 57) < 0.001)
        let copy = try #require(store.duplicateSceneObject("Rig", in: layer))
        let result = try #require(store.document.layer(layer)?.scene)
        let children = result.descendants(of: copy)
        #expect(children.count == 2 && !children.contains("Door"))
        #expect(result.objects.contains { children.contains($0.id) && $0.materialID == "Paint" })
        store.removeSceneObject("Paint", from: layer)
        #expect(store.document.layer(layer)?.scene?.object("Door")?.materialID == nil)
    }
}
