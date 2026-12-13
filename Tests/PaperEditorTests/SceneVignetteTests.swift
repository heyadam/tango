import Foundation
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import QuartzCore
import Testing
@testable import PaperEditor

/// Exercise real document assets and the authored cables, including the path back
/// to the opening shot. These examples live outside the bundled gallery.
@Suite struct SceneVignetteTests {
    private func load(_ name: String) throws -> DocumentPackage {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try DocumentPackage(fileWrapper: FileWrapper(url: root.appending(path: "Examples/\(name).tango")))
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
            (name == "Rainfall" ? ["Off", "Reflections", "Interactive"] : ["Off", "Interactive", "Full"])
        for quality in qualities {
            var document = package.document
            document.screen.children[0].scene?.values["rayTracing"] = .bool(quality != "Off")
            document.screen.children[0].scene?.values["rayQuality"] = .text(quality == "Off" ? "Full" : quality)
            let renderer = LayerRenderer()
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
            print("\(name) rays=\(LayerRenderer.tracesRays ? quality : "Off"), \((size.width * 2).whole)×\((size.height * 2).whole), \(ms) ms/frame")
        }
    }
}
