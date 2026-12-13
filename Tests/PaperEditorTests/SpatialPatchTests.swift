import Foundation
import PaperEngine
import PaperHost
import PaperRender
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

    @Test func emptyModelDoesNotBlockPicking() throws {
        let store = make([SceneObject(id: "Empty", shape: .model, values: ["z": .number(1)]),
                          SceneObject(id: "Ball", shape: .sphere)])
        let layer = store.document.screen.children[0].id
        let pick = try #require(store.addScenePick("Ball", in: layer))
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        runtime.send(.hover(.init(x: 70, y: 90)))
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(.init(node: pick, port: "hover")) == .bool(true))
    }

    @Test func surfaceNormalsSurviveLargeTranslations() throws {
        let store = make([SceneObject(id: "Ground", shape: .plane, values: ["x": .number(100_000)])])
        let layer = store.document.screen.children[0].id
        let sample = try #require(store.addScenePatch("surfaceSample", targeting: "Ground", in: layer))
        let runtime = Runtime(document: store.document)
        #expect(runtime.settle(within: 0.2))
        #expect(runtime.outputValue(.init(node: sample, port: "valid")) == .bool(true))
        let normal = try #require(runtime.outputValue(.init(node: sample, port: "normal"))?.arrayValue)
        try #require(normal.count == 3)
        #expect(abs(normal[0].numberValue) < 1e-6)
        #expect(abs(normal[1].numberValue - 1) < 1e-6)
        #expect(abs(normal[2].numberValue) < 1e-6)
        #expect(runtime.outputValue(.init(node: sample, port: "x")) == .number(100_000))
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

    @Test(arguments: ["Shard", "Rig"])
    func dragCanStartWhenThePressedModelFinishesLoading(_ target: String) throws {
        let store = make([SceneObject(id: "Shard", shape: .model, model: "shard.obj", parentID: "Rig"),
                          SceneObject(id: "Rig", shape: .group)])
        let layer = store.document.screen.children[0].id
        let drag = try #require(store.addScenePatch("drag3D", targeting: target, in: layer))
        let runtime = Runtime(document: store.document)
        let box = try #require(SceneMesh.shape(.box))
        let loaded = SceneSpace.Model(parts: [(box, SceneMath.scale(1))])
        func output(_ id: String) -> Value? { runtime.outputValue(.init(node: drag, port: id)) }
        func send(_ event: InputEvent) { runtime.send(event); runtime.tick(dt: 1/60) }
        runtime.sceneModels["shard.obj"] = .empty
        runtime.tick(dt: 0)
        send(.touchDown(.init(x: 70, y: 90)))
        send(.touchMoved(.init(x: 111, y: 90)))
        #expect(output("down") == .bool(false))
        runtime.advance(seconds: 0.2)
        #expect(output("down") == .bool(false))
        runtime.sceneModels["shard.obj"] = loaded
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1/60)
        #expect(output("down") == .bool(true))
        #expect((output("x")?.numberValue ?? 0) > 0.5)
        send(.touchUp(.init(x: 111, y: 90)))
        #expect(output("released") == .pulse(true))
        runtime.sceneModels["shard.obj"] = .empty
        send(.touchDown(.init(x: 70, y: 90)))
        send(.touchUp(.init(x: 70, y: 90)))
        runtime.sceneModels["shard.obj"] = loaded
        runtime.tick(dt: 1/60)
        #expect(output("down") == .bool(false))
        #expect(output("released") == .pulse(false))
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

    @Test func gradingAndContactPassPreserveCoverage() throws {
        let ball = SceneViewTests.ball("Red", SceneViewTests.red)
        var doc = SceneViewTests.document([ball], values: ["rayTracing": .bool(false)])
        let plain = try #require(ViewerSnapshot.bitmap(of: doc))
        let red = try SceneViewTests.color(plain, at: .zero, in: doc)
        #expect(SceneViewTests.isMostly(0, red))
        doc.screen.children[0].scene?.values = [
            "cameraPitch": .number(0), "saturation": .number(0), "contrast": .number(0.8),
            "toneMap": .text("Reinhard"), "contactShade": .number(1), "vignette": .number(0.6), "edgeSmoothing": .number(1)
        ]
        let graded = try #require(ViewerSnapshot.bitmap(of: doc))
        let gray = try SceneViewTests.color(graded, at: .zero, in: doc)
        #expect(gray[0] > 10 && gray[0] < 240 && abs(gray[0] - gray[2]) < 3)
        let outside = try SceneViewTests.color(graded, at: .init(0.8,0.8,0), in: doc)
        #expect(outside == SceneViewTests.white)
    }
}

extension SpatialPatchTests {
    @Test(.enabled("requires tracing") { await LayerRenderer.tracesRays })
    func localShadowStopsAtTheSource() throws {
        let wall = SceneObject(name: "Wall", shape: .box, values: ["scaleX": .number(4), "scaleY": .number(4)])
        func brightness(_ enabled: Bool, _ t: Double) throws -> Int {
            let blocker = SceneViewTests.ball("Blocker", .black, at: SIMD3(t,0,0.5 + t * 1.5), scale: 0.28)
            let source = SceneObject(name: "Key", shape: .light, values: [
                "x": .number(1), "z": .number(2), "castsShadow": .bool(enabled)
            ])
            let document = SceneViewTests.document([wall, blocker, source], values: [
                "rayQuality": .text("Interactive"), "lightIntensity": .number(0), "environmentIntensity": .number(0)
            ])
            let pixel = try SceneViewTests.color(ViewerSnapshot.bitmap(of: document), at: SIMD3(0,0,0.5), in: document)
            return SceneViewTests.brightness(pixel)
        }
        #expect(try brightness(false, 0.5) > 150)
        #expect(try brightness(true, 0.5) < 30)
        #expect(try brightness(true, 1.35) > 150)
    }

    @Test func asynchronousModelArrivalUpdatesAnIdleHostAndItsPickGeometry() async throws {
        let filename = "triangle-\(UUID().uuidString).obj"
        let source = "v -1 -1 0\nv 1 -1 0\nv 0 1 0\nf 1 2 3\n"
        let store = DocumentStore(package: DocumentPackage(document: SceneModelTests.document(model: filename)))
        let pick = try #require(store.addScenePick("thing", in: store.document.screen.children[0].id))
        let document = store.document
        let package = DocumentPackage(document: document, assets: [filename: Data(source.utf8)])
        let host = PrototypeHost(package: package, sendsRequests: false, loadsModelsInBackground: true)
        let point = Point2(x: 50, y: 60)
        let scene = try #require(document.screen.children[0].scene)
        let space = SceneSpace(scene)
        #expect(space.pick(point, size: SceneViewTests.size, models: host.runtime.sceneModels) == nil)
        host.send(.hover(.init(x: 70, y: 90)))
        host.step(dt: 1/60, waits: false)
        #expect(host.runtime.outputValue(.init(node: pick, port: "hover")) == .bool(false))
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(10))
            if !host.runtime.needsAnotherFrame { continue }
            host.step(dt: 1/60, waits: false)
            if let hit = space.pick(point, size: SceneViewTests.size, models: host.runtime.sceneModels) {
                #expect(abs(hit.position.z) < 1e-5)
                #expect(space.pick(.init(x: 69, y: 42), size: SceneViewTests.size, models: host.runtime.sceneModels) == nil)
                if host.runtime.needsAnotherFrame { host.step(dt: 1/60, waits: false) }
                #expect(host.runtime.outputValue(.init(node: pick, port: "hover")) == .bool(true))
                #expect(!host.runtime.needsAnotherFrame)
                return
            }
        }
        Issue.record("The loaded triangle did not reach the runtime")
    }

    @Test func automaticQualityReturnsToFullAndReportsTheMainPass() async throws {
        let document = SceneViewTests.document([SceneObject(shape: .box)], values: ["rayQuality": .text("Automatic")])
        let runtime = Runtime(document: document)
        let renderer = LayerRenderer()
        renderer.contentsScale = 2
        renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        runtime.tick(dt: 0)
        for moving in [true, false] {
            var sample: GPUTiming.Scene?
            renderer.onGPUTiming = { sample = $0.scenes.first }
            renderer.movingPreview = moving
            renderer.render(runtime.resolved)
            for _ in 0..<100 where sample == nil { try await Task.sleep(for: .milliseconds(5)) }
            let stats = try #require(sample)
            #expect(stats.width == (moving ? 150 : 200))
            #expect(stats.draws == 1 && stats.triangles == 12 && stats.targetBytes > 0)
            renderer.onGPUTiming = nil
        }
    }
}
