import Foundation
import PaperEngine
import PaperModel
import PaperRender
import Testing
@testable import PaperEditor

@Suite struct SceneFinishTests {
    @Test func finishDefaultsFollowSharedValuesUntilOverridden() throws {
        let shared = SceneObject(id: "metal", shape: .material, values: [
            "surfaceFinish": .text("Brushed Aluminum"), "scratches": .number(0.75)
        ])
        let part = SceneObject(id: "part", shape: .box, materialID: shared.id, values: ["roughness": .number(0.16)])
        let doc = SceneViewTests.document([shared, part])
        let store = DocumentStore(package: DocumentPackage(document: doc))
        let view = try #require(doc.screen.children.first)
        func resolved() throws -> SceneObject {
            try #require(store.document.layer(view.id)?.scene?.applyingMaterials().object(part.id))
        }
        #expect(try resolved().number("metalness") > 0.9)
        #expect(try resolved().number("roughness") == 0.16)
        #expect(try resolved().number("scratches") == 0.75)
        store.setSceneInput(.init(object: shared.id, input: "surfaceFinish"), of: view.id, to: .text("Frosted Glass"))
        #expect(try resolved().number("transmission") > 0.8)
        #expect(try resolved().number("metalness") == 0)
        store.resetSceneInputs(["roughness"], of: part.id, in: view.id)
        #expect(try resolved().number("roughness") == 0.46)
        #expect(!SceneObject.inputs(for: .cloud).contains { $0.id == "scratches" })
    }

    @Test func eachSurfaceTreatmentChangesTheFrameAndIsRepeatable() throws {
        for rays in [false, true] {
            var card = SceneObject(shape: .roundedBox, values: ["scale": .number(1.15), "color": .color(.init(white: 0.3))])
            func render() throws -> Data {
                let doc = SceneViewTests.document([card], values: [
                    "environment": .text("Softbox"), "rayTracing": .bool(rays), "rayQuality": .text("Reflections"),
                ])
                return try #require(GPUFrameTests.render(doc, waits: true))
            }
            let plain = try render()
            for key in ["fingerprints", "scratches", "edgeWear", "subsurface", "Brushed Aluminum", "Carbon Fiber"] {
                let preset = SceneObject.Finish(rawValue: key) != nil
                let id = preset ? "surfaceFinish" : key
                card.values[id] = preset ? .text(key) : .number(1)
                let detailed = try render()
                #expect(detailed != plain, "No change for \(key)")
                #expect(try render() == detailed)
                card.values[id] = nil
            }
        }
    }

    @Test func aFrostedPaneBlursTheSceneBehindItWithoutRays() throws {
        let bars = (-6...6).map { i in
            SceneObject(shape: .box, values: [
                "x": .number(Double(i) * 0.11), "scaleX": .number(0.11), "scaleZ": .number(0.04),
                "color": .color(i.isMultiple(of: 2) ? .white : .black),
            ])
        }
        func contrast(_ roughness: Double) throws -> Int {
            let glass = SceneObject(shape: .box, values: [
                "surfaceFinish": .text("Frosted Glass"), "transmission": .number(1),
                "roughness": .number(roughness), "scaleZ": .number(0.04), "z": .number(0.2),
            ])
            let doc = SceneViewTests.document(bars + [glass], values: ["rayTracing": .bool(false)])
            let image = ViewerSnapshot.bitmap(of: doc)
            let a = try SceneViewTests.color(image, at: .zero, in: doc)
            let b = try SceneViewTests.color(image, at: SIMD3(0.11, 0, 0), in: doc)
            return abs(a[0] - b[0])
        }
        #expect(try contrast(0.08) > contrast(1) + 20)
    }

    @Test func opticalThicknessAttenuatesBacklight() throws {
        func red(_ thickness: Double, span: Double) throws -> Int {
            let ball = SceneObject(shape: .sphere, values: [
                "subsurface": .number(1), "scatterColor": .color(.init(red: 1, green: 0.3, blue: 0.1)),
                "thickness": .number(thickness),
            ])
            let doc = SceneViewTests.document([ball], values: [
                "lightPitch": .number(0), "lightYaw": .number(180), "shadowSpan": .number(span),
                "environmentIntensity": .number(0), "rayTracing": .bool(false),
            ])
            return try SceneViewTests.color(ViewerSnapshot.bitmap(of: doc), at: .zero, in: doc)[0]
        }
        for span in [0.0, 4.0] {
            #expect(try red(0.25, span: span) > red(8, span: span) + 30)
        }
    }

    @Test func cachedSurfacesAndShadowsMatchFreshFramesAfterEdits() throws {
        let parent = SceneObject(id: "group", shape: .group)
        let child = SceneObject(shape: .roundedBox, parentID: parent.id, values: [
            "surfaceFinish": .text("Carbon Fiber"), "scale": .number(0.65),
        ])
        let floor = SceneObject(shape: .plane, values: ["scale": .number(4), "y": .number(-0.35)])
        var doc = SceneViewTests.document([parent, child, floor], values: [
            "rayTracing": .bool(false), "shadowSpan": .number(4), "cameraPitch": .number(22),
        ])
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        let size = CGSize(width: 200, height: 200)
        renderer.rootLayer.bounds = CGRect(origin: .zero, size: size)
        renderer.waitsForGPU = true
        func compare() throws {
            let runtime = Runtime(document: doc)
            runtime.tick(dt: 0)
            renderer.render(runtime.resolved)
            let frame = try #require(GPUFrameTests.picture(renderer, size: size))
            #expect(frame == GPUFrameTests.render(doc, waits: true))
        }
        try compare()
        doc.screen.children[0].scene?.values["cameraYaw"] = .number(16)
        try compare()
        doc.screen.children[0].scene?.objects[0].values["x"] = .number(0.35)
        try compare()
        doc.screen.children[0].scene?.values["lightYaw"] = .number(-80)
        try compare()
        doc.screen.children[0].scene?.objects[1].values["surfaceFinish"] = .text("Frosted Glass")
        try compare()
        doc.screen.children[0].scene?.objects[1].values["surfaceFinish"] = .text("Standard")
        try compare()
    }

    @Test func rockDisplacementChangesTheSilhouette() throws {
        let rock = SceneObject(shape: .sphere, values: [
            "heightMap": .text("height.png"), "relief": .number(0.2), "color": .color(SceneViewTests.red),
        ])
        let doc = SceneViewTests.document([rock], values: ["rayTracing": .bool(false)])
        func sample(_ value: UInt8) throws -> [Int] {
            let field = SceneTextureTests.png(8, 8) { _, _ in [value, value, value] }
            let image = ViewerSnapshot.bitmap(of: doc, assets: ["height.png": field])
            return try SceneViewTests.color(image, at: SIMD3(0.6, 0, 0), in: doc)
        }
        #expect(try sample(0) == SceneViewTests.white)
        #expect(try SceneViewTests.isMostly(0, sample(255)))
    }
}
