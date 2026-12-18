import Foundation
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperRender
import QuartzCore
import Testing
@testable import PaperEditor

/// The larger experimental scenes are available via scripts/scene-studies.sh.
/// A partial installation should fail its tests instead of hiding missing assets.
nonisolated enum SceneStudies {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let folder = root.appending(path: ".build/scene-studies/Examples")
    static let installed = FileManager.default.fileExists(atPath: folder.path)
}

/// Exercise real document assets and the authored cables, including the path back
/// to the opening shot. These examples live outside the bundled gallery.
@Suite struct SceneVignetteTests {
    private func load(_ name: String) throws -> DocumentPackage {
        let bundled = SceneStudies.root.appending(path: "Examples/\(name).tango")
        let url = FileManager.default.fileExists(atPath: bundled.appending(path: "document.json").path)
            ? bundled : SceneStudies.folder.appending(path: "\(name).tango")
        return try DocumentPackage(contentsOf: url)
    }

    @Test(.enabled(if: SceneStudies.installed)) func rayRoomComparesTheSamePoseAndRestoresTheLastQuality() throws {
        let package = try load("RayRoom")
        let doc = package.document
        #expect(try PaperModel.Document.decode(from: doc.encoded()) == doc)
        let store = DocumentStore(package: package)
        for level in store.patchLevels { #expect(store.patchLayoutMetrics(inLevel: level).overlaps == 0) }
        for link in doc.graph.connections {
            #expect(PatchRegistry.standard.canConnect(from: link.from, to: link.to, in: doc.graph))
        }
        let runtime = Runtime(document: doc)
        let stage = try #require(doc.screen.children.first)
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(stage.id)?.scene) }
        func tap(_ x: Double, _ y: Double = 38) {
            let point = Point2(x: x, y: y)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1 / 60)
            #expect(runtime.settle(within: 0.25))
        }
        runtime.tick(dt: 0)
        var expected = try scene()
        #expect(expected.value("rayTracing") == .bool(true))
        #expect(expected.value("rayQuality") == .text("Full"))
        #expect(expected.number("shadowSpan") == 0)
        #expect(expected.value("backdrop") == .bool(true))
        #expect(expected.value("temporal") == .text("MetalFX Performance"))
        for (x, quality) in [(657.0, "Reflections"), (767.0, "Interactive"), (878.0, "Full")] {
            tap(x)
            expected.values["rayQuality"] = .text(quality)
            #expect(try scene() == expected)
            tap(480, 360)
            expected.values["rayTracing"] = .bool(false)
            #expect(try scene() == expected)
            tap(480, 360)
            expected.values["rayTracing"] = .bool(true)
            #expect(try scene() == expected)
        }
        tap(546)
        #expect(try scene().value("rayTracing") == .bool(false))
    }

    @Test(.enabled(if: SceneStudies.installed), .enabled("this GPU traces no rays") { await LayerRenderer.tracesRays })
    func rayRoomChangesBothProbesAndTheFloor() throws {
        let doc = try load("RayRoom").document
        let full = try #require(ViewerSnapshot.bitmap(of: doc))
        let off = try #require(ViewerSnapshot.bitmap(of: doc, tap: Point2(x: 480, y: 360), seconds: 0.1))
        // Sparse samples inside chrome, glass and the reflected light strips.
        // Keep the changing selector outside every comparison.
        for (x, y) in [(255, 476), (701, 476), (208, 632)] {
            var changed = 0
            for row in stride(from: y-42, through: y+42, by: 7) {
                for col in stride(from: x-42, through: x+42, by: 7) {
                    let a = ShaderViewTests.color(full, col, row)
                    let b = ShaderViewTests.color(off, col, row)
                    if zip(a, b).contains(where: { abs($0 - $1) > 18 }) { changed += 1 }
                }
            }
            #expect(changed > 20, "Expected visible ray effects near (\(x), \(y)), got \(changed) changed samples")
        }
    }

    /// Replay ten rapid input events with and without motion coalescing.
    /// Count actual submissions so dropped poses can never inflate GPU FPS.
    @Test(.enabled(if: ScenePerformanceTests.measures))
    func rayRoomInputCost() async throws {
        let runtime = Runtime(document: try load("RayRoom").document)
        runtime.tick(dt: 0)
        var scene = try #require(runtime.resolved.children.first?.scene)
        let rendering = try #require(SceneRendering.shared)
        let surface = SceneSurface(rendering: rendering)
        let size = CGSize(width: 960, height: 640)
        for moving in [false, true] {
            scene.values["cameraYaw"] = .number(-5)
            surface.draw(scene, size: size, scale: 2)
            var submitted = 0
            var times: [Double] = []
            let start = CACurrentMediaTime()
            for i in 0..<10 {
                scene.values["cameraYaw"] = .number(Double(i) * 0.5)
                let timing = GPUTimingSample { _ in }
                let input = CACurrentMediaTime()
                surface.draw(scene, size: size, scale: 2, synchronous: false, timing: timing, moving: moving)
                times.append((CACurrentMediaTime() - input) * 1000)
                submitted += timing.scenes.count
                try await Task.sleep(for: .milliseconds(16))
            }
            let end = CACurrentMediaTime()
            surface.draw(scene, size: size, scale: 2)
            let settled = CACurrentMediaTime()
            let mode = moving ? "overlap" : "serial"
            print(String(format: "BURST %@ %d/10 submitted p50 %.2f ms final wait %.2f ms total %.2f ms",
                         mode, submitted, times.sorted()[5], (settled - end) * 1000, (settled - start) * 1000))
            #expect(submitted >= 1)
            if !moving { #expect(submitted == 10) }
        }
    }

    /// Exercise the moving camera, not the cached idle frame. Include the
    /// final five samples separately so changes to refinement are visible.
    @Test(.enabled(if: ScenePerformanceTests.measures))
    func rayRoomCost() async throws {
        let package = try load("RayRoom")
        let runtime = Runtime(document: package.document)
        runtime.tick(dt: 0)
        let size = CGSize(width: 960, height: 716)
        let renderer = LayerRenderer()
        renderer.rootLayer.bounds = CGRect(origin: .zero, size: size)
        renderer.contentsScale = 2
        let folder = ProcessInfo.processInfo.environment["SCENE_TEST_PICTURES"]
        let reference = ProcessInfo.processInfo.environment["SCENE_REFERENCE_PICTURES"]
        func capture(_ name: String) throws {
            guard folder != nil || reference != nil else { return }
            let image = try #require(GPUFrameTests.picture(renderer, size: size, scale: 2))
            if let reference {
                let baseline = try Data(contentsOf: URL(filePath: reference).appending(path: name + ".png"))
                #expect(image == baseline, "Ray Room capture changed: \(name)")
            }
            if let folder { try image.write(to: URL(filePath: folder).appending(path: name + ".png")) }
        }
        for (mode, x) in [("Off", 546.0), ("Reflections", 657.0), ("Interactive", 767.0), ("Full", 878.0)] {
            guard mode == "Off" || LayerRenderer.tracesRays else { continue }
            let button = Point2(x: x, y: 38)
            runtime.send(.touchDown(button))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(button))
            runtime.tick(dt: 1 / 60)
            try #require(runtime.settle(within: 0.25))
            var tree = runtime.resolved
            var scene = try #require(tree.children.first?.scene)
            try #require(scene.value("rayTracing") == .bool(mode != "Off"))
            if mode != "Off" { try #require(scene.value("rayQuality") == .text(mode)) }
            var samples = [Double]()
            renderer.refineSnapshots = false
            for i in -5..<30 {
                scene.values["cameraYaw"] = .number(Double(i-15) * 0.32)
                tree.children[0].scene = scene
                // Check the warm-up command completed before accepting timings.
                var timing: GPUTiming?
                if i == -1 { renderer.onGPUTiming = { timing = $0 } }
                let start = CACurrentMediaTime()
                renderer.render(tree)
                if i == -1 {
                    await eventually(within: 2) { timing != nil }
                    renderer.onGPUTiming = nil
                    try #require(timing?.total != nil)
                    #expect(timing?.scenes.first?.width == 1920)
                    #expect(timing?.scenes.first?.height == 1280)
                }
                if i >= 0 { samples.append((CACurrentMediaTime() - start) * 1000) }
                if i == 0 || i == 15 || i == 29 { try capture("RayRoom-\(mode)-\(i)") }
            }
            renderer.refineSnapshots = true
            let start = CACurrentMediaTime()
            var passes = 0
            repeat {
                renderer.render(tree)
                passes += 1
            } while renderer.needsRefinement && passes < 5
            let still = (CACurrentMediaTime() - start) * 1000
            #expect(!renderer.needsRefinement)
            #expect(passes == 4)
            try capture("RayRoom-\(mode)-still")
            samples.sort()
            print(String(format: "ROOM %@ p50 %.2f ms p95 %.2f ms still %.2f ms", mode, samples[15], samples[28], still))
        }
    }

    /// Measure moving frames separately from the full-resolution snapshot benchmark.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SCENE_PERF_MOTION"] != nil))
    func rayRoomMotionCost() async throws {
        guard LayerRenderer.tracesRays else { return }
        let runtime = Runtime(document: try load("RayRoom").document)
        runtime.tick(dt: 0)
        let size = CGSize(width: 960, height: 716)
        let folder = ProcessInfo.processInfo.environment["SCENE_TEST_PICTURES"]
        for quality in ["Reflections", "Interactive"] {
            let button = Point2(x: quality == "Reflections" ? 657 : 767, y: 38)
            runtime.send(.touchDown(button))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(button))
            runtime.tick(dt: 1 / 60)
            try #require(runtime.settle(within: 0.25))
            for mode in ["Off", "MetalFX Upscale", "MetalFX Performance"] {
                let renderer = LayerRenderer()
                renderer.rootLayer.bounds = CGRect(origin: .zero, size: size)
                renderer.contentsScale = 2
                renderer.waitsForGPU = false
                renderer.movingPreview = true
                var tree = runtime.resolved
                var scene = try #require(tree.children.first?.scene)
                try #require(scene.value("rayQuality") == .text(quality))
                scene.values["temporal"] = .text(mode)
                try #require(scene.value("backdrop") == .bool(true))
                var times: [Double] = []
                for i in -6..<32 {
                    // Pan past the probes, reverse, then cut to the opposite side.
                    let yaw = i < 24 ? Double(12 - abs(i - 12)) * 0.5 : -10 + Double(i - 24) * 0.5
                    scene.values["cameraYaw"] = .number(yaw)
                    tree.children[0].scene = scene
                    let start = CACurrentMediaTime()
                    var timing: GPUTiming?
                    renderer.onGPUTiming = { timing = $0 }
                    autoreleasepool {
                        renderer.render(tree)
                        renderer.finishGPUWork()
                    }
                    if i >= 0 { times.append((CACurrentMediaTime() - start) * 1000) }
                    await eventually(within: 2) { timing != nil }
                    try #require(timing?.total != nil, "GPU failed at \(quality) \(mode) \(i)")
                    renderer.onGPUTiming = nil
                    let width = try #require(timing?.scenes.first?.width)
                    let expected = mode == "Off" ? 1920 : mode == "MetalFX Upscale" ? 1280 : 960
                    try #require(width == expected, "Expected the selected temporal mode to run")
                    if let folder, [0, 11, 12, 13, 23, 24, 25, 31].contains(i) {
                        let data = try #require(GPUFrameTests.picture(renderer, size: size, scale: 2))
                        try data.write(to: URL(filePath: folder).appending(path: "\(quality)-\(mode)-\(i).png"))
                    }
                }
                times.sort()
                print(String(format: "MOTION %@ %@ p50 %.2f ms p95 %.2f ms", quality, mode, times[16], times[30]))
            }
        }
    }

    @Test(.enabled(if: SceneStudies.installed)) func materialStudyOpensAndClosesUnderMovingLight() throws {
        let package = try load("MaterialStudy")
        let doc = package.document
        #expect(try PaperModel.Document.decode(from: doc.encoded()) == doc)
        let store = DocumentStore(package: package)
        for level in store.patchLevels { #expect(store.patchLayoutMetrics(inLevel: level).overlaps == 0) }
        for link in doc.graph.connections {
            #expect(PatchRegistry.standard.canConnect(from: link.from, to: link.to, in: doc.graph))
        }
        let runtime = Runtime(document: doc)
        let stage = try #require(doc.screen.children.first)
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(stage.id)?.scene) }
        func tap() {
            let point = Point2(x: 450, y: 300)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.settle(within: 4)
        }
        runtime.tick(dt: 0)
        let first = try scene()
        let rock = try #require(first.object("Basalt"))
        #expect(package.assets[rock.value("heightMap").textValue] != nil)
        #expect(package.assets[rock.value("texture").textValue] != nil)
        #expect(first.object("Metal")?.finish == .aluminum)
        #expect(first.object("Weave")?.finish == .carbon)
        #expect(first.object("Frost")?.finish == .glass)
        tap()
        let open = try scene()
        #expect(open.number("lightYaw") > 100)
        for id in ["Metal", "Weave", "Core", "Resin"] {
            let item = try #require(open.object(id))
            let closed = try #require(first.object(id))
            #expect(item.number("y") > closed.number("y"))
        }
        tap()
        #expect(try scene() == first)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test(.enabled(if: SceneStudies.installed), arguments: ["Midnight", "Alpine"])
    func weatherStudiesMoveAndReverse(_ name: String) throws {
        let package = try load(name)
        let doc = package.document
        #expect(try PaperModel.Document.decode(from: doc.encoded()) == doc)
        let store = DocumentStore(package: package)
        for level in store.patchLevels { #expect(store.patchLayoutMetrics(inLevel: level).overlaps == 0) }
        for cable in doc.graph.connections {
            #expect(PatchRegistry.standard.canConnect(from: cable.from, to: cable.to, in: doc.graph))
        }
        let runtime = Runtime(document: doc)
        let stage = try #require(doc.screen.children.first)
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(stage.id)?.scene) }
        let port = name == "Alpine" ? "snow" : "rain"
        func tap() {
            let center = Point2(x: 400, y: 270)
            runtime.send(.touchDown(center))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(center))
            runtime.advance(seconds: 5, step: 1 / 15)
        }
        runtime.tick(dt: 0)
        let initial = try scene()
        for object in initial.objects {
            for asset in [object.modelName, object.textureName].compactMap({ $0 }) {
                #expect(package.assets[asset] != nil)
            }
        }
        runtime.advance(seconds: 1, step: 1 / 15)
        #expect(try scene().number("weatherTime") > initial.number("weatherTime"))
        if name == "Alpine" {
            let car = try #require(initial.object("Car0"))
            #expect(try scene().object("Car0")?.number("x") != car.number("x"))
        }
        tap()
        #expect(try scene().number(port) < initial.number(port) * 0.4)
        #expect(try scene().number("mistDensity") < initial.number("mistDensity"))
        tap()
        #expect(try abs(scene().number(port) - initial.number(port)) < 0.001)
    }

    @Test(.enabled(if: SceneStudies.installed)) func cloudlineBurnsOffTheMorningInversionAndReplays() throws {
        let doc = try load("Cloudline").document
        let runtime = Runtime(document: doc)
        let stage = try #require(doc.screen.children.first { $0.scene != nil })
        let readout = try #require(doc.screen.children.first { $0.name == "Valley forecast" })
        let condition = try #require(readout.children.first { $0.name == "Condition" })
        let temperature = try #require(readout.children.first { $0.name == "Temperature" })
        let now = try #require(doc.screen.children.first { $0.name == "Now" })
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(stage.id)?.scene) }
        func density(_ id: String) throws -> Double { try #require(scene().object(id)).number("density") }
        runtime.tick(dt: 0)
        let dawn = try scene()
        let upper = try density("Cloud2")
        let lower = try density("Cloud5")
        // Use coarse steps to sample a compressed morning without rendering every frame.
        runtime.advance(seconds: 10, step: 0.2)
        #expect(runtime.resolved.find(condition.id)?.value(.text) == .text("Clearing"))
        #expect(try density("Cloud2") / upper < density("Cloud5") / lower)
        runtime.advance(seconds: 9, step: 0.2)
        #expect(runtime.resolved.find(temperature.id)?.value(.text) == .text("11°"))
        #expect(runtime.resolved.find(condition.id)?.value(.text) == .text("Mostly sunny"))
        #expect(try scene().number("lightPitch") > dawn.number("lightPitch") + 15)
        #expect(try scene().number("fogDensity") < dawn.number("fogDensity") / 2)
        #expect(try density("Cloud5") < lower * 0.2)
        let tab = try #require(runtime.resolved.find(now.id))
        let point = Point2(x: tab.position.x + tab.size.width / 2, y: tab.position.y + tab.size.height / 2)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(point))
        runtime.advance(seconds: 1.5, step: 1 / 15)
        #expect(try density("Cloud2") > upper * 0.9)
        #expect(runtime.resolved.find(temperature.id)?.value(.text) == .text("8°"))
    }

    @Test(.enabled(if: SceneStudies.installed)) func cloudlineChangesTheValleyWithTheForecast() throws {
        let package = try load("Cloudline")
        let doc = package.document
        #expect(try PaperModel.Document.decode(from: doc.encoded()) == doc)
        let store = DocumentStore(package: package)
        for level in store.patchLevels { #expect(store.patchLayoutMetrics(inLevel: level).overlaps == 0) }
        for cable in doc.graph.connections {
            #expect(PatchRegistry.standard.canConnect(from: cable.from, to: cable.to, in: doc.graph))
        }
        let runtime = Runtime(document: doc)
        let stage = try #require(doc.screen.children.first { $0.scene != nil })
        let readout = try #require(doc.screen.children.first { $0.name == "Valley forecast" })
        let temperature = try #require(readout.children.first { $0.name == "Temperature" })
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(stage.id)?.scene) }
        runtime.tick(dt: 0)
        let dawn = try scene()
        #expect(dawn.objects.filter { $0.shape == .cloud }.count == 8)
        let sky = try #require(doc.screen.children.first { $0.name == "Sky" }?.shader)
        for input in ["massif", "inversion"] {
            let texture = try #require(sky.inputs[input]?.textValue)
            #expect(package.assets[texture] != nil)
        }
        // With no input, the clouds travel as well as changing shape.
        runtime.advance(seconds: 1, step: 1 / 30)
        let moving = try scene()
        for id in ["Cloud2", "Cloud3", "Cloud5", "Cloud6"] {
            let start = try #require(dawn.object(id))
            let end = try #require(moving.object(id))
            #expect(end.number("x") < start.number("x") - 0.1)
            #expect(end.number("y") != start.number("y"))
            #expect(end.number("drift") > start.number("drift"))
        }
        let forecast = try #require(doc.graph.nodes.first { $0.name == "Alpine forecast" })
        func windOffset() -> Double {
            runtime.outputValue(.init(node: forecast.id, port: "windOffset"))?.numberValue ?? 0
        }
        let morningTravel = windOffset()
        #expect(morningTravel > 0)
        let hours = ["Now", "9 AM", "Noon", "4 PM", "8 PM"]
        for index in [1, 2, 3, 4, 0] {
            let hour = try #require(doc.screen.children.first { $0.name == hours[index] })
            let tab = try #require(runtime.resolved.find(hour.id))
            let point = Point2(x: tab.position.x + tab.size.width / 2, y: tab.position.y + tab.size.height / 2)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.advance(seconds: 1.5, step: 1 / 15)
            let current = try scene()
            let expected = ["8°", "12°", "16°", "11°", "6°"][index]
            #expect(runtime.resolved.find(temperature.id)?.value(.text) == .text(expected))
            #expect(current.object("Showers")?.value("visible") == .bool(index == 3))
            if index == 3 {
                let bank = try #require(current.object("Cloud2"))
                #expect(bank.number("coverage") > 0.7)
                let before = windOffset()
                runtime.advance(seconds: 1, step: 1 / 30)
                #expect(windOffset() - before > morningTravel * 1.5)
            }
            if index == 4 { #expect(current.number("lightIntensity") < dawn.number("lightIntensity") / 4) }
        }
    }

    @Test(arguments: ["Afterlight", "Meridian"])
    func tapChangesShotAndReturns(_ name: String) throws {
        let package = try load(name)
        let runtime = Runtime(document: package.document)
        let view = try #require(package.document.screen.children.first)
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(view.id)?.scene) }
        func tap() {
            runtime.send(.touchDown(Point2(x: 360, y: 240)))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(Point2(x: 360, y: 240)))
            runtime.tick(dt: 1 / 60)
        }
        runtime.tick(dt: 0)
        let start = try scene()
        for object in start.objects {
            for key in ["texture", "normalMap", "armMap", "emissionMap", "model"] {
                if let file = object.values[key]?.textValue { #expect(package.assets[file] != nil, "Missing \(file)") }
            }
        }
        tap()
        // Large steps suffice for the easing curve. The emitter runs on absolute time.
        for _ in 0..<30 { runtime.tick(dt: 0.1) }
        let end = try scene()
        #expect(end.number("cameraDistance") < start.number("cameraDistance") - 1)
        if name == "Meridian" {
            #expect(end.number("focusDistance") < start.number("focusDistance"))
            #expect(end.object("Needle")?.number("rotationY") == -16)
            #expect(!runtime.needsAnotherFrame)
        } else {
            #expect(end.number("cameraTargetY") > start.number("cameraTargetY"))
            #expect(end.object("Tide")?.number("textureOffsetY") == 0.09)
            #expect(try #require(end.object("Dust")).number("time") > 2)
        }
        tap()
        for _ in 0..<30 { runtime.tick(dt: 0.1) }
        #expect(try scene().number("cameraDistance") == start.number("cameraDistance"))
    }

    @Test func breakwaterFollowsTheWavesAsTheWeatherChanges() throws {
        let package = try load("Breakwater")
        let runtime = Runtime(document: package.document)
        let view = try #require(package.document.screen.children.first)
        func checkCamera() throws -> SceneObject {
            let scene = try #require(runtime.resolved.find(view.id)?.scene)
            let sea = try #require(scene.object("Swell"))
            #expect(sea.shape == .ocean)
            let waves = OceanWaves(
                time: sea.number("time"), height: sea.number("waveHeight"), wavelength: sea.number("wavelength"),
                direction: sea.number("windDirection"), choppiness: sea.number("choppiness"), seed: sea.number("seed")
            )
            let point = waves.position(x: 2.03, z: 5.35)
            let target = SceneMath.cameraTarget(of: scene)
            #expect(abs(target.x - point.x) < 0.001)
            #expect(abs(target.y - point.y - 0.17) < 0.001)
            #expect(abs(target.z - point.z + 5.35) < 0.001)
            return sea
        }
        func tap() throws {
            runtime.send(.touchDown(Point2(x: 320, y: 320)))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(Point2(x: 320, y: 320)))
            for _ in 0..<30 {
                runtime.tick(dt: 0.1)
                _ = try checkCamera()
            }
        }
        runtime.tick(dt: 0)
        let start = try checkCamera()
        try tap()
        let calm = try checkCamera()
        #expect(calm.number("time") > 0.85)
        #expect(abs(calm.number("waveHeight") - 0.6) < 0.001)
        #expect(calm.number("spray") == 0)
        try tap()
        let storm = try checkCamera()
        #expect(storm.number("waveHeight") == start.number("waveHeight"))
        #expect(storm.number("spray") == start.number("spray"))
        #expect(storm.number("time") > calm.number("time"))
    }

    @Test(arguments: ["Rainfall", "Wildwood"])
    func environmentsAreEditableOffline(_ name: String) throws {
        let package = try load(name)
        var document = package.document
        let view = try #require(document.screen.children.first)
        let objects = try #require(view.scene?.objects)
        let clock = name == "Rainfall" ? "Rain" : "Firs"
        for object in objects {
            for key in DocumentFragment.sceneFiles {
                if let file = object.values[key]?.textValue { #expect(package.assets[file] != nil, "Missing \(file)") }
            }
        }
        if let file = view.scene?.environmentFile { #expect(package.assets[file] != nil) }
        let tool = try #require(document.graph.tools.first)
        #expect(tool.controls.count == 4)
        let runtime = Runtime(document: document)
        runtime.tick(dt: 0)
        let initial = try #require(runtime.resolved.find(view.id)?.scene)
        func move() {
            runtime.send(.touchDown(Point2(x: 400, y: 250)))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(Point2(x: 400, y: 250)))
            for _ in 0..<37 { runtime.tick(dt: 0.1) }
        }
        move()
        let end = try #require(runtime.resolved.find(view.id)?.scene)
        #expect(end.number("cameraDistance") < initial.number("cameraDistance") - 1)
        #expect(try #require(end.object(clock)).number("time") > 3)
        move()
        #expect(runtime.resolved.find(view.id)?.scene?.number("cameraDistance") == initial.number("cameraDistance"))
        for index in document.graph.nodes.indices where tool.controls.contains(document.graph.nodes[index].id) {
            document.graph.nodes[index].inputs["value"] = .number(0)
        }
        let quiet = Runtime(document: document)
        quiet.tick(dt: 0)
        let controlled = try #require(quiet.resolved.find(view.id)?.scene)
        if name == "Rainfall" {
            #expect(controlled.object("Rain")?.number("count") == 0)
            #expect(controlled.object("Blueneon")?.number("intensity") == 0)
            #expect(controlled.object("Noodlesneon")?.number("intensity") == 0)
        } else {
            #expect(controlled.number("sunShafts") == 0)
            #expect(controlled.object("Firs")?.number("sway") == 0)
            #expect(controlled.object("Spruces")?.number("sway") == 0)
        }
    }

    @Test(arguments: ["Greenhouse", "Velocity", "Sanctum"])
    func tapAnAssembly(_ name: String) throws {
        let package = try load(name)
        let doc = package.document
        let view = try #require(doc.screen.children.first)
        let pick = try #require(doc.graph.nodes.first { $0.kind == "scenePick" })
        let runtime = Runtime(document: doc)
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(view.id)?.scene) }
        func tap(_ point: Point2) -> Bool {
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1 / 60)
            return runtime.outputValue(.init(node: pick.id, port: "tap")) == .pulse(true)
        }
        runtime.tick(dt: 0)
        let initial = try scene()
        for object in initial.objects {
            for key in DocumentFragment.sceneFiles {
                if let file = object.values[key]?.textValue { #expect(package.assets[file] != nil, "Missing \(file)") }
            }
        }
        if let file = initial.environmentFile { #expect(package.assets[file] != nil) }
        #expect(!tap(Point2(x: 27, y: 20)))
        #expect(tap(Point2(x: 400, y: 278)))
        for _ in 0..<40 { runtime.tick(dt: 0.1) }
        let active = try scene()
        #expect(active.number("cameraDistance") < initial.number("cameraDistance") - 0.5)
        let target = name == "Greenhouse" ? "Lock2" : name == "Velocity" ? "Brake" : "Heart"
        let p = try #require(SceneSpace(active)[target]?.world.columns.3)
        let spot = try #require(SceneMath.screenPoint(SIMD3(p.x, p.y, p.z), in: active, size: view.value(.size).sizeValue))
        #expect(tap(spot), "Return by tapping \(target) at \(spot)")
        for _ in 0..<40 { runtime.tick(dt: 0.1) }
        #expect(try scene().number("cameraDistance") == initial.number("cameraDistance"))
    }

    @Test(.enabled(if: ScenePerformanceTests.measures), arguments: ["Afterlight", "Meridian", "Breakwater", "Rainfall", "Wildwood"])
    func movingShot(_ name: String) throws {
        let package = try load(name)
        let ocean = name == "Breakwater"
        let size = try #require(package.document.screen.children.first?.properties[.size]?.sizeValue)
        let qualities = ocean || name == "Wildwood" ? ["Off"] :
            (name == "Rainfall" ? ["Off", "Reflections", "Interactive"] : ["Off", "Automatic", "Interactive", "Full"])
        for quality in qualities {
            var document = package.document
            document.screen.children[0].scene?.values["rayTracing"] = .bool(quality != "Off")
            document.screen.children[0].scene?.values["rayQuality"] = .text(quality == "Off" ? "Full" : quality)
            let renderer = LayerRenderer()
            renderer.movingPreview = quality == "Automatic"
            renderer.contentsScale = 2
            renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            SceneAssetClient(assets: { package.assets }, fetches: false).attach(to: renderer)
            let runtime = Runtime(document: document)
            func frame() {
                runtime.tick(dt: 1 / 60)
                renderer.render(runtime.resolved)
            }
            frame()
            if !ocean {
                runtime.send(.touchDown(Point2(x: 360, y: 240)))
                frame()
                runtime.send(.touchUp(Point2(x: 360, y: 240)))
            }
            for _ in 0..<5 { frame() }
            let start = CACurrentMediaTime()
            for _ in 0..<60 { frame() }
            let ms = (CACurrentMediaTime() - start) * 1000 / 60
            let scale = quality == "Automatic" ? 1.5 : 2.0
            print("\(name) rays=\(LayerRenderer.tracesRays ? quality : "Off"), \((size.width * scale).whole)×\((size.height * scale).whole), \(ms) ms/frame")
        }
    }
}

extension SceneVignetteTests {
    /// Measure each of the five frames after a stop. A moving benchmark can
    /// otherwise miss a long pause when the host switches out of preview quality.
    @Test(.enabled(if: ScenePerformanceTests.measures), arguments: ["ProductStudio", "MechanicalKeyboard", "MountainDrive"])
    func stillPreviewCost(_ name: String) throws {
        let host = PrototypeHost(package: try load(name), sendsRequests: false)
        let size = host.screenSize
        host.layout(in: CGRect(origin: .zero, size: size), fills: false, backingScale: 2)
        #expect(host.runtime.settle(within: 2))
        var frames: [Double] = []
        for run in 0...10 {
            host.renderCurrent() // Resolve assets and discard any previous accumulation.
            for sample in 1...5 {
                let start = CACurrentMediaTime()
                host.renderCurrent(waits: false)
                host.renderer.finishGPUWork()
                if run > 0 { frames.append((CACurrentMediaTime() - start) * 1000) }
                #expect(host.needsAnotherFrame == (sample < 5))
            }
        }
        frames.sort()
        print(String(format: "SCENE_PERF %@ still p50 %.2f ms p95 %.2f ms", name, frames[25], frames[47]))
        if let folder = ProcessInfo.processInfo.environment["SCENE_TEST_PICTURES"] {
            let data = try #require(GPUFrameTests.picture(host.renderer, size: size, scale: 2))
            try data.write(to: URL(filePath: folder).appending(path: name + "-refined.png"))
        }
    }

    /// Replay the same moving camera with one feature disabled at a time.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SCENE_PERF_PARTS"] != nil))
    func midnightCost() throws {
        guard LayerRenderer.tracesRays else { return }
        let folder = ProcessInfo.processInfo.environment["SCENE_TEST_PICTURES"]
        let reference = ProcessInfo.processInfo.environment["SCENE_REFERENCE_PICTURES"]
        let package = try load("Midnight")
        let size = CGSize(width: 900, height: 600)
        for omit in ["none", "rays", "lights", "haze", "wetness", "rain", "post", "repeat"] {
            let host = PrototypeHost(package: package, sendsRequests: false)
            host.layout(in: CGRect(origin: .zero, size: size), fills: false, backingScale: 2)
            host.renderer.movingPreview = true
            host.renderer.waitsForGPU = false
            host.send(.touchDown(.init(x: 450, y: 300)))
            host.tick(of: 1 / 60)
            host.send(.touchUp(.init(x: 450, y: 300)))
            var times: [Double] = []
            for i in 0..<60 {
                host.tick(of: 1 / 60)
                var tree = host.runtime.resolved
                var scene = try #require(tree.children.first?.scene)
                switch omit {
                case "rays": scene.values["rayTracing"] = .bool(false)
                case "lights": scene.objects.removeAll { $0.shape == .light }
                case "haze":
                    for index in scene.objects.indices where scene.objects[index].shape == .light {
                        scene.objects[index].values["haze"] = .number(0)
                    }
                case "rain", "wetness": scene.values[omit] = .number(0)
                case "post":
                    scene.values["bloom"] = .number(0)
                    scene.values["contactShade"] = .number(0)
                default: break
                }
                tree.children[0].scene = scene
                let start = CACurrentMediaTime()
                host.renderer.render(tree)
                host.renderer.finishGPUWork()
                if i >= 10 { times.append((CACurrentMediaTime() - start) * 1000) }
                if omit == "none", [10, 30, 59].contains(i), folder != nil || reference != nil {
                    let image = try #require(GPUFrameTests.picture(host.renderer, size: size, scale: 2))
                    let file = "Midnight-\(i).png"
                    if let reference {
                        let baseline = try Data(contentsOf: URL(filePath: reference).appending(path: file))
                        #expect(image == baseline, "Midnight capture changed: \(file)")
                    }
                    if let folder { try image.write(to: URL(filePath: folder).appending(path: file)) }
                }
            }
            times.sort()
            print(String(format: "Midnight omit %@ p50 %.2f ms p95 %.2f ms", omit, times[25], times[47]))
        }
    }

    /// Use the live preview quality, but finish each frame so a GPU backlog cannot
    /// hide its cost. Warm up asset loading and pipeline compilation before timing.
    @Test(.enabled(if: ScenePerformanceTests.measures), arguments: [
        "MaterialStudy", "Alpine", "Midnight", "Cloudline", "ProductStudio", "InteractiveGlobe", "MechanicalKeyboard",
        "MarblePlayground", "MountainDrive", "ExplodedView",
    ])
    func spatialPreviewCost(_ name: String) async throws {
        let host = PrototypeHost(package: try load(name), sendsRequests: false)
        host.layout(in: CGRect(origin: .zero, size: host.screenSize), fills: false, backingScale: 2)
        let center = Point2(x: host.screenSize.width / 2, y: host.screenSize.height / 2)
        let rotates = name == "ProductStudio" || name == "InteractiveGlobe"
        if name != "Cloudline" {
            host.send(.touchDown(center))
            host.step(dt: 1 / 60, waits: false)
            if !rotates { host.send(.touchUp(center)) }
        }
        for second in name == "Cloudline" ? [0, 10, 19] : [0] {
            if second > 0 { host.runtime.advance(seconds: Double(second) - host.runtime.time, step: 0.1) }
            var frames: [Double] = [], ticks: [Double] = []
            var report: GPUTiming?
            for i in 0..<100 {
                if i == 99 { host.renderer.onGPUTiming = { report = $0 } }
                let start = CACurrentMediaTime()
                if rotates {
                    host.send(.touchMoved(.init(x: center.x + Double(i) * 2, y: center.y)))
                } else if (name == "ExplodedView" || name == "MechanicalKeyboard") && i.isMultiple(of: 30) && i > 0 {
                    host.send(.touchDown(center))
                } else if i % 30 == 5 && (name == "ExplodedView" || name == "MechanicalKeyboard") {
                    host.send(.touchUp(center))
                }
                host.tick(of: 1 / 60)
                let tick = CACurrentMediaTime()
                host.renderCurrent(waits: false)
                host.renderer.finishGPUWork()
                if i >= 10 {
                    frames.append((CACurrentMediaTime() - start) * 1000)
                    ticks.append((tick - start) * 1000)
                }
            }
            await eventually(within: 2) { report != nil }
            host.renderer.onGPUTiming = nil
            let scene = try #require(report?.scenes.first)
            print("DRAWS \(name) +\(second)s \(scene.draws) calls \(scene.triangles) triangles \(scene.shadowDraws) shadow draws \(scene.shadowCasters) casters")
            let folder = ProcessInfo.processInfo.environment["SCENE_TEST_PICTURES"]
            let reference = ProcessInfo.processInfo.environment["SCENE_REFERENCE_PICTURES"]
            if folder != nil || reference != nil {
                let data = try #require(GPUFrameTests.picture(host.renderer, size: host.screenSize, scale: 2))
                let suffix = second == 0 ? "" : "-\(second)"
                let file = name + suffix + "-moving.png"
                if let reference {
                    let baseline = try Data(contentsOf: URL(filePath: reference).appending(path: file))
                    #expect(data == baseline, "Spatial preview changed: \(file)")
                }
                if let folder { try data.write(to: URL(filePath: folder).appending(path: file)) }
            }
            frames.sort()
            print(String(format: "SCENE_PERF %@ +%ds tick %.2f ms, frame p50 %.2f ms p95 %.2f ms",
                         name, second, ticks.sorted()[45], frames[45], frames[85]))
        }
    }

    @Test(.enabled(if: SceneStudies.installed), arguments: ["ProductStudio", "InteractiveGlobe", "MechanicalKeyboard", "MarblePlayground", "MountainDrive", "ExplodedView"])
    func spatialStudiesAreEditableAndRespondToInput(_ name: String) throws {
        let package = try load(name)
        let doc = package.document
        #expect(try PaperModel.Document.decode(from: doc.encoded()) == doc)
        let store = DocumentStore(package: package)
        for level in store.patchLevels { #expect(store.patchLayoutMetrics(inLevel: level).overlaps == 0) }
        #expect(!doc.graph.comments.isEmpty)
        let registry = PatchRegistry.standard
        for cable in doc.graph.connections {
            #expect(registry.canConnect(from: cable.from, to: cable.to, in: doc.graph))
        }
        let stage = try #require(doc.screen.children.first)
        let runtime = Runtime(document: doc)
        runtime.tick(dt: 0)
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(stage.id)?.scene) }
        let initial = try scene()
        for object in initial.objects where object.shape == .model {
            let file = try #require(object.modelName)
            #expect(package.assets[file] != nil, "Missing \(file) in \(name)")
        }
        let size = stage.value(.size).sizeValue
        func center(_ id: String) throws -> Point2 {
            let p = try #require(SceneSpace(initial)[id]?.world[3])
            return try #require(SceneMath.screenPoint(.init(p.x, p.y, p.z), in: initial, size: size))
        }
        func send(_ input: InputEvent) {
            runtime.send(input)
            runtime.tick(dt: 1 / 60)
        }
        func tap(_ point: Point2 = .init(x: 400, y: 270)) {
            send(.touchDown(point))
            send(.touchUp(point))
        }
        switch name {
        case "ProductStudio":
            tap()
            runtime.advance(seconds: 0.75)
            #expect(try scene().object("Shell")?.value("color") != initial.object("Shell")?.value("color"))
            send(.touchDown(.init(x: 400,y: 270)))
            send(.touchMoved(.init(x: 455,y: 270)))
            send(.touchMoved(.init(x: 520,y: 270)))
            #expect(try scene().number("cameraYaw") != initial.number("cameraYaw"))
        case "InteractiveGlobe":
            #expect(package.assets["Atlas.png"] != nil)
            tap(try center("Lisbon"))
            let selected = try #require(doc.graph.nodes.first { $0.kind == "sampleHold" })
            #expect(runtime.outputValue(.init(node: selected.id, port: "value")) == .text("Lisbon"))
        case "MechanicalKeyboard":
            let point = try center("Key8")
            send(.touchDown(point))
            runtime.advance(seconds: 0.1)
            #expect(try #require(scene().object("Key8")).number("y") < 0.25)
            #expect(try scene().object("Key9")?.number("y") == 0.31)
            send(.touchUp(point))
            #expect(runtime.takeEffects().contains { if case .sound = $0 { true } else { false } })
            #expect(runtime.settle(within: 2))
        case "MarblePlayground":
            runtime.advance(seconds: 1)
            #expect(try #require(scene().object("Ball")).number("y") < 0.6)
            #expect(!runtime.takeEffects().isEmpty)
            tap()
            #expect(try #require(scene().object("Ball")).number("y") > 1)
        case "MountainDrive":
            tap()
            runtime.advance(seconds: 6.5, step: 1/15)
            #expect(try scene().object("Van")?.number("z") == -13)
            #expect(try scene().number("cameraTargetZ") < -12.9)
        default:
            tap()
            #expect(runtime.settle(within: 2))
            #expect(try #require(scene().object("Cap")).number("y") > 1)
            tap()
            #expect(runtime.settle(within: 2))
            #expect(try scene().object("Cap")?.number("y") == initial.object("Cap")?.number("y"))
        }
    }
}

extension SceneVignetteTests {
    /// Measure the document update alone. Timing includes comparison with the
    /// previous document, but excludes evaluation, undo and rendering.
    @Test(.enabled(if: ScenePerformanceTests.measures), arguments: ["Greenhouse", "Velocity"])
    func editingExposureInADenseScene(_ name: String) throws {
        let original = try load(name).document
        let runtime = Runtime(document: original)
        var changed = original
        changed.screen.children[0].scene?.values["exposure"] = .number(1.37)
        var times: [Double] = []
        for _ in 0..<15 {
            let start = CACurrentMediaTime()
            runtime.update(document: runtime.document == original ? changed : original)
            times.append((CACurrentMediaTime() - start) * 1000)
        }
        runtime.tick(dt: 0)
        let stage = original.screen.children[0].id
        #expect(runtime.resolved.find(stage)?.scene?.number("exposure") == 1.37)
        print("\(name) median exposure edit \(times.sorted()[7]) ms")
    }
}
