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

    @Test(.enabled(if: ScenePerformanceTests.measures), arguments: ["Afterlight", "Meridian"])
    func movingShot(_ name: String) throws {
        let package = try load(name)
        for quality in ["Off", "Interactive", "Full"] {
            var document = package.document
            document.screen.children[0].scene?.values["rayTracing"] = .bool(quality != "Off")
            document.screen.children[0].scene?.values["rayQuality"] = .text(quality == "Interactive" ? quality : "Full")
            let renderer = LayerRenderer()
            renderer.contentsScale = 2
            renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 720, height: 480)
            SceneAssetClient(assets: { package.assets }, fetches: false).attach(to: renderer)
            let runtime = Runtime(document: document)
            func frame() {
                runtime.tick(dt: 1 / 60)
                renderer.render(runtime.resolved)
            }
            frame()
            runtime.send(.touchDown(Point2(x: 360, y: 240)))
            frame()
            runtime.send(.touchUp(Point2(x: 360, y: 240)))
            for _ in 0..<5 { frame() }
            let start = CACurrentMediaTime()
            for _ in 0..<60 { frame() }
            let ms = (CACurrentMediaTime() - start) * 1000 / 60
            print("\(name) rays=\(LayerRenderer.tracesRays ? quality : "Off"), 1440×960, \(ms) ms/frame")
        }
    }
}
