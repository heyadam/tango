import AppKit
import Foundation
import PaperEngine
import PaperGallery
import PaperHost
import PaperFixtures
import PaperModel
@testable import PaperRender
import QuartzCore
import Testing
@testable import PaperEditor

/// What a frame of a scene costs while it moves. The benchmarks (hundreds of ray-traced
/// frames, seconds of GPU time) run only with `SCENE_PERF=1`, which also prints the numbers,
/// as `ENGINE_PERF=1` does for the engine; they hold a generous ceiling, so a slow machine
/// does not fail them. Every run draws a few frames of each as a smoke test.
@Suite struct ScenePerformanceTests {
    nonisolated static let measures = ProcessInfo.processInfo.environment["SCENE_PERF"] != nil

    /// The Product example with its camera turned by the clock, so every frame is drawn anew.
    static func turning(rays: Bool, objects: Int = 0) throws -> PaperModel.Document {
        let example = SampleDocuments.productScene()
        var document = example.document
        document.screen.update(example.stage) { view in
            view.scene?.values["rayTracing"] = .bool(rays)
            for index in 0..<objects {
                view.scene?.objects.append(SceneObject(id: "extra\(index)", shape: .sphere, values: [
                    "scale": .number(0.2), "x": .number(Double(index % 8) * 0.25 - 0.9), "y": .number(0.9), "z": .number(Double(index / 8) * 0.25 - 0.5),
                    "metalness": .number(1), "roughness": .number(0.1),
                ]))
            }
        }
        document.normalize()
        let node = try #require(document.graph.viewNode(layer: example.stage))
        let port = PortRef(node: node.id, port: SceneUse.portID("cameraYaw"))
        document.graph.disconnect(input: port)
        let clock = document.graph.add(PatchNode(kind: "time"))
        let speed = document.graph.add(PatchNode(kind: "multiply", inputs: ["b": .number(40)]))
        document.graph.connect(from: PortRef(node: clock, port: "time"), to: PortRef(node: speed, port: "a"))
        document.graph.connect(from: PortRef(node: speed, port: "result"), to: port)
        return document
    }

    static func milliseconds(_ document: PaperModel.Document, frames: Int = 90, warmup: Int = 5) -> Double {
        let runtime = Runtime(document: document)
        let renderer = LayerRenderer()
        renderer.contentsScale = 2
        renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        // The first frames compile and build; they are not what a moving scene costs.
        for _ in 0..<warmup {
            runtime.tick(dt: 1.0 / 60)
            renderer.render(runtime.resolved)
        }
        let start = CACurrentMediaTime()
        for _ in 0..<frames {
            runtime.tick(dt: 1.0 / 60)
            renderer.render(runtime.resolved)
        }
        return (CACurrentMediaTime() - start) / Double(frames) * 1000
    }

    /// Use the same texture, globe and glass controls on both paths. Include
    /// completing the last frame so queued work counts against both.
    @Test(.enabled(if: measures, "SCENE_PERF=1 runs the scene benchmarks"))
    func flightTrackerGlass() {
        let flight = SampleDocuments.flightTracker()
        let package = flight.package
        func run(metal: Bool) -> Double {
            let runtime = Runtime(document: package.document)
            let renderer = LayerRenderer()
            SceneAssetClient(assets: { package.assets }, fetches: false).attach(to: renderer)
            renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
            renderer.contentsScale = 2
            renderer.waitsForGPU = false
            renderer.usesMetalBackdrop = metal
            func frames(_ count: Int) {
                for _ in 0..<count {
                    runtime.tick(dt: 1.0 / 60)
                    renderer.render(runtime.resolved)
                }
                renderer.finishGPUWork()
            }
            runtime.tick(dt: 1.0 / 60)
            let play = Point2(x: 338, y: 651)
            runtime.send(.touchDown(play))
            runtime.tick(dt: 1.0 / 60)
            runtime.send(.touchUp(play))
            frames(10)
            let initial = runtime.resolved.find(flight.earth)?.shader?.values["progress"]
            let start = CACurrentMediaTime()
            frames(90)
            let average = (CACurrentMediaTime() - start) * 1000 / 90
            #expect(runtime.resolved.find(flight.earth)?.shader?.values["progress"] != initial)
            return average
        }
        print("SCENE_PERF flight glass, bitmap \(run(metal: false)) ms, Metal \(run(metal: true)) ms")
    }

    /// A few frames of each scene the benchmarks time, so the paths they take stay sound
    /// in every run; the ceilings are far above what a frame costs, only to catch a stall.
    @Test func aMovingSceneAndAStormEachDrawAFewFrames() throws {
        try #require(LayerRenderer.drawsScenes)
        let traced = Self.milliseconds(try Self.turning(rays: true, objects: 32), frames: 3, warmup: 2)
        let storm = try Self.storm(settling: 6, frames: 3)
        #expect(traced < 1000 && storm < 1000)
    }

    /// What the first scene a process draws waits for on the main thread: the pipelines
    /// and the clouds' noise (`SceneRendering.init`), made anew here three times.
    @Test(.enabled(if: measures, "SCENE_PERF=1 runs the scene benchmarks"))
    func settingUpScenesIsQuick() throws {
        let compiler = try #require(ShaderCompiler.shared)
        var times: [Double] = []
        for _ in 0..<3 {
            let start = CACurrentMediaTime()
            _ = try #require(SceneRendering(compiler: compiler))
            times.append((CACurrentMediaTime() - start) * 1000)
        }
        print("SCENE_PERF setting up scenes \(times.map { String(format: "%.1f", $0) }.joined(separator: ", ")) ms")
        #expect(times.min()! < 5000)
    }

    @Test(.enabled(if: measures, "SCENE_PERF=1 runs the scene benchmarks"))
    func aMovingSceneIsDrawnWellInsideAFrame() throws {
        try #require(LayerRenderer.drawsScenes)
        let plain = Self.milliseconds(try Self.turning(rays: false))
        let traced = Self.milliseconds(try Self.turning(rays: true))
        let crowded = Self.milliseconds(try Self.turning(rays: true, objects: 32))
        print("SCENE_PERF plain \(plain) ms, traced \(traced) ms, traced with 32 more \(crowded) ms")
        #expect(plain < 50 && traced < 100 && crowded < 150)
    }

    /// The whole Weather in 3D screen in a storm, its heaviest state: soft clouds, rain,
    /// lightning, bloom, the sky shader and the glass cards.
    @Test(.enabled(if: measures, "SCENE_PERF=1 runs the scene benchmarks"))
    func theWeatherInAStormIsDrawnInsideAFrame() throws {
        try #require(LayerRenderer.drawsScenes)
        let milliseconds = try Self.storm()
        do {
            print("SCENE_PERF weather in a storm \(milliseconds) ms")
            if ProcessInfo.processInfo.environment["SCENE_PERF_PARTS"] != nil {
                let example = SampleDocuments.weatherScene()
                func without(_ change: (inout PaperModel.Document) -> Void) throws -> Double {
                    var document = example.document
                    change(&document)
                    return try Self.storm(document, example: example)
                }
                print("SCENE_PERF storm without rays", try without { $0.screen.update(example.stage) { $0.scene?.values["rayTracing"] = .bool(false) } })
                print("SCENE_PERF storm without rain", try without { $0.screen.update(example.stage) { $0.scene?.objects.removeAll { $0.id == SampleDocuments.WeatherScene.rain } } })
                print("SCENE_PERF storm without clouds", try without { $0.screen.update(example.stage) { $0.scene?.objects.removeAll { $0.shape == .cloud } } })
                print("SCENE_PERF storm without scene", try without { $0.screen.update(example.stage) { $0.scene?.objects.removeAll() } })
                print("SCENE_PERF storm without card", try without { doc in doc.screen.children.removeAll { $0.name.hasSuffix("Glass Card") || $0.name == "Bento Row" } })
                print("SCENE_PERF storm without sky", try without { doc in doc.screen.children.removeAll { $0.name == "Sky Shader" } })
            }
        }
        #expect(milliseconds < 150)
    }

    /// `settling` frames let the sky turn to the storm before `frames` are timed.
    static func storm(_ document: PaperModel.Document? = nil, example given: SampleDocuments.WeatherScene? = nil, settling: Int = 180, frames: Int = 90) throws -> Double {
        let example = given ?? SampleDocuments.weatherScene()
        let runtime = Runtime(document: document ?? example.document)
        let renderer = LayerRenderer()
        renderer.contentsScale = 2
        renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        let models = example.assets
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("weather-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, data) in models { try data.write(to: folder.appendingPathComponent(name)) }
        renderer.modelURL = { folder.appendingPathComponent($0) }
        runtime.tick(dt: 1.0 / 60)
        let storm = try #require(runtime.resolved.find(example.tabs[1]))
        let centre = CGPoint(x: storm.size.width / 2, y: storm.size.height / 2).applying(try #require(runtime.resolved.transform(toRootFrom: example.tabs[1])))
        let middle = Point2(x: centre.x, y: centre.y)
        runtime.send(.touchDown(middle))
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchUp(middle))
        for _ in 0..<settling {
            runtime.tick(dt: 1.0 / 60)
            renderer.render(runtime.resolved)
        }
        let start = CACurrentMediaTime()
        for _ in 0..<frames {
            runtime.tick(dt: 1.0 / 60)
            renderer.render(runtime.resolved)
        }
        return (CACurrentMediaTime() - start) / Double(frames) * 1000
    }
}
