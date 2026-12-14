import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct SpatialPatchTests {
    private func xyz(_ x: Double, _ y: Double, _ z: Double) -> Value {
        .array([.number(x), .number(y), .number(z)])
    }

    private func make(_ objects: [SceneObject] = [SceneObject(id: "Ball", shape: .box)]) -> DocumentStore {
        DocumentStore(package: DocumentPackage(document: SceneViewTests.document(objects)))
    }

    @Test func sparsePortsPreserveOrderAndEditingChangesOnlyThePose() throws {
        let store = make([SceneObject(id: "Ball", shape: .sphere), SceneObject(id: "Rig", shape: .group)])
        let layer = store.document.screen.children[0].id
        let node = try #require(store.viewNode(for: layer))
        let wanted: Set<String> = ["scene.Rig.color", "scene.Ball.x", "scene.cameraYaw", "scene.Ball.waveHeight", "scene.Rig.y"]
        let ports = store.registry.ports(for: node, sceneInputs: wanted)
        #expect(ports.inputs.filter { $0.id.hasPrefix("scene.") }.map(\.id) == ["scene.cameraYaw", "scene.Ball.x", "scene.Rig.y"])
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        store.setSceneInput(.init(object: "Ball", input: "x"), of: layer, to: .number(2))
        runtime.update(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.find(layer)?.scene?.object("Ball")?.number("x") == 2)
        store.renameSceneObject("Ball", to: "Renamed", in: layer)
        runtime.update(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.find(layer)?.scene?.object("Ball")?.name == "Renamed")
    }

    @Test func projectingAnAnimatedGroupAndUnprojectingToItsPlane() throws {
        var child = SceneObject(id: "Ball", shape: .box, values: ["x": .number(0.1)])
        child.parentID = "Rig"
        let store = make([child, SceneObject(id: "Rig", shape: .group, values: ["scale": .number(2)])])
        let layer = store.document.screen.children[0].id
        let object = try #require(store.addScenePatch("sceneObject", targeting: "Ball", in: layer))
        let project = try #require(store.addScenePatch("project3D", targeting: "Ball", in: layer))
        let unproject = store.addTouchPatch("unproject3D", for: layer)
        store.renameSceneObject("Ball", to: "Cube", in: layer)
        var document = store.document
        document.graph.connect(from: .init(node: project, port: "point"), to: .init(node: unproject, port: "point"))
        let runtime = Runtime(document: document)
        func output(_ node: NodeID, _ id: String) -> Value? { runtime.outputValue(.init(node: node, port: id)) }
        #expect(runtime.settle(within: 0.2))
        #expect(output(project, "inside") == .bool(true))
        #expect((output(project, "x")?.numberValue ?? 0) > 50)
        #expect(abs((output(unproject, "x")?.numberValue ?? 0) - 0.2) < 0.0001)
        #expect(abs((output(object, "x")?.numberValue ?? 0) - 0.2) < 0.0001)
        document.screen.children[0].scene?.objects[1].values["x"] = .number(-0.5)
        runtime.update(document: document)
        #expect(runtime.settle(within: 0.2))
        #expect(abs((output(unproject, "x")?.numberValue ?? 0) + 0.3) < 0.0001)
        document.screen.children[0].scene?.objects[1].values["visible"] = .bool(false)
        runtime.update(document: document)
        #expect(runtime.settle(within: 0.2))
        #expect(output(project, "valid") == .bool(false))
        #expect(output(object, "visible") == .bool(false))
    }

    @Test func aStationaryPointerTracksTheFinalPoseAndThenSleeps() throws {
        let store = make()
        let layer = store.document.screen.children[0].id
        let pick = try #require(store.addScenePick("Ball", in: layer))
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        runtime.send(.hover(.init(x: 70, y: 90)))
        func check(_ expected: Bool) {
            #expect(runtime.settle(within: 0.2))
            #expect(runtime.outputValue(.init(node: pick, port: "hover")) == .bool(expected))
        }
        check(true)
        for x in [1.5, 0.0] {
            store.setSceneInput(.init(object: "Ball", input: "x"), of: layer, to: .number(x))
            runtime.update(document: store.document)
            check(x == 0)
        }
        var document = store.document
        document.screen.children[0].properties[.position] = .point(.init(x: 200, y: 30))
        runtime.update(document: document)
        check(false)
        runtime.update(document: store.document)
        check(true)
    }

    @Test func anIdleDragFollowsEditsBeforeItsOutputIsConnected() throws {
        let store = make()
        let layer = store.document.screen.children[0].id
        let drag = try #require(store.addScenePatch("drag3D", targeting: "Ball", in: layer))
        let view = try #require(store.viewNode(for: layer))
        let runtime = Runtime(document: store.document)
        #expect(runtime.settle(within: 0.2))
        store.setSceneInput(.init(object: "Ball", input: "x"), of: layer, to: .number(0.55))
        runtime.update(document: store.document)
        #expect(runtime.settle(within: 0.2))
        let x = PortRef(node: drag, port: "x")
        #expect(runtime.outputValue(x) == .number(0.55))
        var document = store.document
        document.graph.connect(from: x, to: .init(node: view.id, port: "scene.Ball.x"))
        runtime.update(document: document)
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.resolved.find(layer)?.scene?.object("Ball")?.number("x") == 0.55)
    }

    @Test func draggingFollowsThePointerBeyondTheHitAndReleasesOnce() throws {
        let store = make()
        let layer = store.document.screen.children[0].id
        let drag = try #require(store.addScenePatch("drag3D", targeting: "Ball", in: layer))
        let view = try #require(store.viewNode(for: layer))
        var document = store.document
        document.graph.connect(from: .init(node: drag, port: "x"), to: .init(node: view.id, port: "scene.Ball.x"))
        let runtime = Runtime(document: document)
        func output(_ id: String) -> Value? { runtime.outputValue(.init(node: drag, port: id)) }
        func send(_ event: InputEvent) { runtime.send(event); runtime.tick(dt: 1/60) }
        runtime.tick(dt: 0)
        send(.touchDown(.init(x: 70, y: 90)))
        #expect(output("down") == .bool(true))
        send(.touchMoved(.init(x: 111, y: 90)))
        let scene = try #require(runtime.resolved.find(layer)?.scene)
        let x = try #require(scene.object("Ball")?.number("x"))
        let point = try #require(SceneMath.screenPoint(.init(Float(x), 0, 0), in: scene, size: SceneViewTests.size))
        #expect(abs(point.x - 91) < 0.001)
        send(.touchUp(.init(x: 111, y: 90)))
        #expect(output("released") == .pulse(true))
        #expect(output("down") == .bool(false))
        runtime.tick(dt: 1/60)
        #expect(output("released") == .pulse(false))
        #expect(output("x") == .number(x))
        document.screen.children[0].scene?.objects[0].values["z"] = .number(0.2)
        runtime.update(document: document)
        #expect(runtime.settle(within: 0.2))
        #expect(output("x") == .number(x))
        #expect(output("z") == .number(0.2))
        send(.touchDown(.init(x: 26, y: 90)))
        send(.touchMoved(.init(x: 111, y: 90)))
        #expect(output("down") == .bool(false))
    }

    @Test func vectorPathTransformAimAndSpringCompose() throws {
        var document = make().document
        func patch(_ kind: String, _ inputs: [String: Value] = [:]) -> NodeID {
            document.graph.add(PatchNode(kind: kind, inputs: inputs))
        }
        let path = patch("path3D", ["progress": .number(0.5)])
        let turn = patch("transform3D", ["rotation": xyz(0, 90, 0)])
        let split = patch("split3D")
        let vector = patch("vector3D", ["z": .number(2)])
        let distance = patch("distance3D")
        let aim = patch("lookAt", ["target": xyz(1,0,0)])
        let spring = patch("spring3D")
        let follow = patch("cameraFollow", ["offset": xyz(1,0,0)])
        func wire(_ a: NodeID, _ output: String, _ b: NodeID, _ input: String) {
            document.graph.connect(from: .init(node: a, port: output), to: .init(node: b, port: input))
        }
        wire(path, "position", turn, "point")
        wire(turn, "position", split, "vector")
        wire(vector, "vector", distance, "b")
        wire(vector, "vector", spring, "target")
        wire(spring, "position", follow, "target")
        let runtime = Runtime(document: document)
        func read(_ id: NodeID, _ port: String) -> Double {
            runtime.outputValue(.init(node: id, port: port))?.numberValue ?? .nan
        }
        runtime.tick(dt: 0)
        #expect(read(split, "y") == 0.75)
        #expect(abs(read(split, "z") + 0.5) < 1e-9)
        #expect(read(distance, "distance") == 2)
        #expect(read(aim, "rotationY") == 90 && read(aim, "yaw") == -90)
        #expect(read(follow, "x") == 1)
        document.graph.update(vector) { $0.inputs["z"] = .number(4) }
        runtime.update(document: document)
        runtime.tick(dt: 1/60)
        #expect(read(spring, "z") > 2 && read(spring, "z") < 4)
        #expect(runtime.settle(within: 4))
        #expect(read(follow, "z") == 4)
    }

    @Test func orbitCoastsAndSamplesFollowMovingWater() throws {
        let store = make([SceneObject(id: "Sea", shape: .ocean)])
        let layer = store.document.screen.children[0].id
        let sample = try #require(store.addScenePatch("surfaceSample", targeting: "Sea", in: layer))
        var doc = store.document
        let orbit = doc.graph.add(PatchNode(kind: "orbitCamera", inputs: [
            "drag": .point(.init(x: 10, y: 0)), "down": .bool(true), "velocity": .point(.init(x: 100, y: 0)),
            "scale": .number(2), "pinching": .bool(true),
        ]))
        let runtime = Runtime(document: doc)
        func yaw() -> Double { runtime.outputValue(.init(node: orbit, port: "yaw"))?.numberValue ?? .nan }
        runtime.tick(dt: 1/60)
        #expect(yaw() == -3.5)
        #expect(runtime.outputValue(.init(node: orbit, port: "distance")) == .number(1.5))
        let before = runtime.outputValue(.init(node: sample, port: "y"))
        doc.graph.update(orbit) { $0.inputs["down"] = .bool(false); $0.inputs["pinching"] = .bool(false) }
        doc.screen.children[0].scene?.objects[0].values["time"] = .number(2)
        runtime.update(document: doc)
        #expect(runtime.settle(within: 4))
        #expect(yaw() < -9)
        #expect(runtime.outputValue(.init(node: sample, port: "valid")) == .bool(true))
        #expect(runtime.outputValue(.init(node: sample, port: "y")) != before)
    }
}

extension SpatialPatchTests {
    @Test func modelPickingUsesTheLoadedTriangleAndHoverNormal() throws {
        let store = make([SceneObject(id: "Shard", shape: .model, model: "shard.obj")])
        let layer = store.document.screen.children[0].id
        let pick = try #require(store.addScenePick("Shard", in: layer))
        let runtime = Runtime(document: store.document)
        var mesh = SceneMesh()
        let n = SIMD3<Float>(0, 0, 1)
        mesh.add(.init(-0.5,-0.5,0), n, .zero)
        mesh.add(.init(0.5,-0.5,0), n, .zero)
        mesh.add(.init(0,0.5,0), n, .zero)
        mesh.indices = [0,1,2]
        runtime.sceneModels["shard.obj"] = SceneSpace.Model(parts: [(mesh, SceneMath.scale(1))])
        func output(_ name: String) -> Value? { runtime.outputValue(.init(node: pick, port: name)) }
        runtime.tick(dt: 0)
        runtime.send(.hover(Point2(x: 70, y: 90)))
        runtime.tick(dt: 1/60)
        #expect(output("hover") == .bool(true))
        #expect(output("normal") == xyz(0,0,1))
        #expect(output("down") == .bool(false))
        #expect(abs(output("z")?.numberValue ?? 1) < 0.0001)
        runtime.send(.hover(Point2(x: 89, y: 72)))
        runtime.tick(dt: 1/60)
        #expect(output("hover") == .bool(false))
        #expect(output("id") == .text(""))
    }
}
