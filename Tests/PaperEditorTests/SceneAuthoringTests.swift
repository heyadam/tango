import Foundation
import PaperModel
import PaperEngine
import PaperHost
import Testing
import simd
@testable import PaperEditor

@Suite struct SceneAuthoringTests {
    @Test func previewCentersOnANestedSelectionAndConstrainsZoom() throws {
        let doc = SceneViewTests.document([
            SceneObject(id: "A", shape: .group, values: ["x": .number(3), "scale": .number(2)]),
            SceneObject(id: "B", shape: .group, parentID: "A"),
            SceneObject(id: "C", shape: .box, parentID: "B", values: ["x": .number(1)]),
        ])
        let store = DocumentStore(package: DocumentPackage(document: doc))
        let scene = try #require(store.document.screen.children.first?.scene)
        #expect(scene.ancestors(of: "C") == ["A", "B"])
        #expect(SceneViewport.center(scene, on: "C")["cameraTargetX"] == .number(5))
        #expect(SceneViewport.center(scene, on: "missing").isEmpty)
        #expect(SceneViewport.zoom(scene, by: 1.25) == 2.4)
        #expect(SceneViewport.zoom(scene, by: 1000) == 0.05)
        #expect(store.document.screen.children.first?.scene == scene)
    }

    @Test func handlesNearTheEdgeStayReachable() {
        let origin = CGPoint(x: 50, y: 98)
        let end = SceneViewport.handle(from: origin, direction: .init(dx: 0, dy: 1), size: SceneViewTests.size)
        #expect(end.y == 131)
        #expect(SceneDrag.axis(at: end, handles: [origin, end]) == 0)
    }

    @Test func resettingAxesKeepsCablesAndRestoresInheritedScaleInOneUndoStep() throws {
        let store = DocumentStore()
        let view = store.addView(.scene)
        let box = try #require(store.document.layer(view)?.scene?.objects.first?.id)
        let node = try #require(store.viewNode(for: view))
        for (key, number) in ["scale": 2.0, "scaleX": 3, "scaleY": 4] {
            store.setSceneInput(.init(object: box, input: key), of: view, to: .number(number))
        }
        let source = store.addPatch("value")
        let y = PortRef(node: node.id, port: SceneUse.portID(object: box, "scaleY"))
        #expect(store.connect(from: .init(node: source, port: "value"), to: y))
        let before = store.document
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        store.resetSceneInputs(["scaleX", "scaleY", "scaleZ"], of: box, in: view)
        undo.endUndoGrouping()
        let changed = try #require(store.document.layer(view)?.scene?.object(box))
        #expect(changed.number("scaleX") == 2 && !changed.isSet("scaleX"))
        #expect(changed.number("scaleY") == 4 && store.document.graph.connection(into: y) != nil)
        undo.undo()
        #expect(store.document == before)
    }

    @Test func groupingAndCopyingSubtreesDoesNotStealChildrenOrCables() throws {
        let scene = SceneViewTests.document([
            SceneObject(id: "A", shape: .box, values: ["x": .number(0.2)]),
            SceneObject(id: "B", shape: .sphere),
        ])
        let view = scene.screen.children[0].id
        let store = DocumentStore(package: DocumentPackage(document: scene))
        let group = try #require(store.groupSceneObjects(["A","B"], in: view))
        func current() throws -> SceneUse { try #require(store.document.layer(view)?.scene) }
        #expect(try current().descendants(of: group) == ["A","B"])
        store.alignSceneObjects(["A","B"], along: "x", in: view)
        #expect(try current().object("B")?.number("x") == 0.2)
        let copy = try #require(store.duplicateSceneObjects(["A",group], in: view).first)
        #expect(try current().descendants(of: copy).count == 2)
        #expect(try current().objects.count == 6)
        store.reparentSceneObjects([copy], to: group, in: view)
        store.reparentSceneObjects([group], to: copy, in: view)
        #expect(try current().object(group)?.parentID == nil)
        #expect(try current().object(copy)?.parentID == group)
        let shot = SceneUse.Shot(name: "Studio", scene: try current())
        store.setScene(of: view) { $0.shots = [shot] }
        let restored = try JSONDecoder().decode(SceneUse.self, from: JSONEncoder().encode(current()))
        #expect(restored.shots == [shot])
        #expect(shot.values["cameraDistance"] == .number(3))
        #expect(shot.values["exposure"] == nil)
    }

    @Test(arguments: [SceneDrag.Frame.world, .local])
    func snappingStaysOnTheHandleInsideARotatedGroup(_ frame: SceneDrag.Frame) throws {
        let group = SceneObject(id: "Rig", shape: .group, values: ["rotationY": .number(30)])
        let item = SceneObject(id: "Ball", shape: .box, parentID: "Rig", values: ["rotationY": .number(15)])
        let scene = SceneUse(objects: [group, item], values: ["cameraOrthographic": .bool(true), "cameraPitch": .number(0)])
        let size = Size2(width: 200, height: 200)
        let drag = SceneDrag(scene: scene, object: item, mode: .move, size: size, axis: 0, frame: frame, snap: true)
        let parent = SceneMath.placement(of: group)
        let direction = frame == .world ? SIMD4<Float>(1,0,0,0) : (parent * SceneMath.placement(of: item))[0]
        let end = try #require(SceneMath.screenPoint(.init(direction.x, 0, direction.z) * 0.47, in: scene, size: size))
        var moved = item
        for (key, value) in drag.changes(.init(width: end.x - 100, height: 0)) { moved.values[key] = .number(value) }
        let displacement = (parent * SceneMath.placement(of: moved))[3] - parent[3]
        #expect(simd_length(displacement - direction * 0.5) < 0.0001)
        for (key, value) in drag.changes(.zero) { moved.values[key] = .number(value) }
        #expect(moved.number("x") == 0 && moved.number("z") == 0)
    }

    @Test func parallelProjectionPickingAndWorldAxisDragsAgree() throws {
        let parent = SceneObject(id: "Rig", shape: .group, values: ["rotationY": .number(90), "scale": .number(2)])
        let ball = SceneObject(id: "Ball", shape: .sphere, parentID: "Rig", values: ["scale": .number(0.1), "z": .number(0.2)])
        let scene = SceneUse(objects: [parent, ball], values: ["cameraOrthographic": .bool(true), "cameraPitch": .number(0)])
        let size = SceneViewTests.size
        let p = try #require(SceneMath.screenPoint(.init(0.4,0,0), in: scene, size: size))
        #expect(p == SceneMath.screenPoint(.init(0.4,0,-10), in: scene, size: size))
        #expect(SceneSpace(scene).pick(p, size: size)?.id == "Ball")
        #expect(SceneSpace(scene).pick(.init(x: 50,y: 60), size: size) == nil)
        let drag = SceneDrag(scene: scene, object: ball, mode: .move, size: size, axis: 0, frame: .world, snap: true)
        let edits = drag.changes(.init(width: p.x - 50, height: 0))
        #expect(abs((edits["z"] ?? 0) - 0.4) < 0.001)
        let turn = SceneDrag(scene: scene, object: ball, mode: .rotate, size: size, axis: 2, snap: true)
        #expect(turn.changes(.init(width: 38, height: 0)) == ["rotationZ": 15])
        let stretch = SceneDrag(scene: scene, object: ball, mode: .scale, size: size, axis: 1)
        #expect(stretch.changes(.init(width: 50, height: 0)).keys.sorted() == ["scaleY"])
    }

    @Test func importedRigidMotionChangesPickingOutsideTheRestBounds() throws {
        let usd = """
        #usda 1.0
        (
            startTimeCode = 0
            endTimeCode = 24
            timeCodesPerSecond = 24
            upAxis = "Y"
        )
        def Xform "Slide" {
            double3 xformOp:translate.timeSamples = {
                0: (0, 0, 0),
                24: (1.4, 0, 0),
            }
            uniform token[] xformOpOrder = ["xformOp:translate"]
            def Mesh "Triangle" {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(-1,-1,0), (1,-1,0), (0,1,0)]
                uniform token subdivisionScheme = "none"
            }
        }
        """
        let name = "slide.usda"
        let document = SceneModelTests.document(model: name)
        let host = PrototypeHost(package: DocumentPackage(document: document, assets: [name: Data(usd.utf8)]), sendsRequests: false)
        var scene = try #require(document.screen.children[0].scene)
        let size = SceneViewTests.size
        func picked(_ x: Float) throws -> Bool {
            let p = try #require(SceneMath.screenPoint(.init(x,0,0), in: scene, size: size))
            return SceneSpace(scene).pick(p, size: size, models: host.runtime.sceneModels) != nil
        }
        #expect(try picked(0))
        #expect(try !picked(0.7))
        scene.objects[0].values["animationProgress"] = .number(1)
        #expect(try picked(0.7))
        #expect(try !picked(0))
        scene.objects[0].values["animationBlend"] = .number(0.5)
        #expect(try picked(0.35))
    }

    @Test func surfaceSampleReadsTheHostFieldAndRespectsObjectScale() throws {
        let plane = SceneObject(id: "Hill", shape: .plane, values: [
            "heightMap": .text("height.png"), "scaleY": .number(2), "relief": .number(0.75), "y": .number(0.25)
        ])
        let document = SceneViewTests.document([plane])
        let store = DocumentStore(package: DocumentPackage(document: document))
        let sample = try #require(store.addScenePatch("surfaceSample", targeting: plane.id, in: document.screen.children[0].id))
        let runtime = Runtime(document: store.document)
        runtime.sceneHeightField = { _ in SceneHeightField(width: 2, height: 2, samples: [0,255,0,255]) }
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(.init(node: sample, port: "y")) == .number(1))
        let normal = try #require(runtime.outputValue(.init(node: sample, port: "normal"))?.arrayValue)
        #expect(normal[0].numberValue < -0.9 && normal[1].numberValue > 0)
    }
}

extension SceneAuthoringTests {
    @Test func inspectorCanEditA3DPositionWithoutAnotherPatch() throws {
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document()))
        let path = store.addPatch("path3D")
        let node = try #require(store.document.graph.node(path))
        let port = try #require(store.registry.ports(for: node).input("end"))
        let initial = store.literal(for: port, of: node)
        #expect(ValueEditor.coordinates(initial) == [.number(1), .number(0), .number(0)])
        #expect(ValueEditor.coordinates(.array([.text("X"), .number(2), .number(3)])) == nil)
        #expect(ValueEditor.coordinates(.array([])) == nil)
        let end = Value.array([.number(1), .number(2), .number(3)])
        store.setLiteral(end, node: path, port: "end")
        store.setLiteral(.number(1), node: path, port: "progress")
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(.init(node: path, port: "position")) == end)
    }
}
