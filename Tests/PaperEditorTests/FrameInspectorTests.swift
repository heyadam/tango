import AppKit
import Metal
@testable import PaperEditor
@testable import PaperHost
import PaperModel
@testable import PaperRender
import Testing

@Suite struct FrameInspectorTests {
    @Test func frozenHitIdentifiesBadInheritedMapAtOriginalViewport() throws {
        let document = SceneViewTests.document([
            SceneObject(id: "Back", shape: .box),
            SceneObject(id: "Front", shape: .box, materialID: "Finish", values: [
                "z": .number(1), "pickable": .bool(false),
            ]),
            SceneObject(id: "Finish", name: "Paint", shape: .material, values: [
                "texture": .text("red.png"), "normalMap": .text("missing.png"), "roughness": .number(0.23),
            ]),
        ])
        let image = SceneTextureTests.png(13, 7) { _, _ in [255, 0, 0] }
        let host = PrototypeHost(package: DocumentPackage(document: document, assets: ["red.png": image]), sendsRequests: false)
        defer { host.stop() }
        host.layout(in: CGRect(x: 0, y: 0, width: 600, height: 400), fills: true, backingScale: 1)
        let frame = FrameInspector(host: host, images: [])
        host.layout(in: CGRect(x: 0, y: 0, width: 120, height: 400), fills: true, backingScale: 1)
        // Prototype (70, 90) with a 100-point gutter on the left and a 2x fit.
        frame.pick(CGPoint(x: 0.4, y: 0.45))
        let item = try #require(frame.picked)
        #expect(item.id == "Front")
        #expect(item.material == "Paint")
        #expect(item.inputs["roughness"] == "0.23")
        #expect(item.textures["texture"]?.contains("13×7") == true)
        #expect(item.warnings.contains { $0.contains("normalMap") })
        frame.pick(.zero)
        #expect(frame.picked == nil)
    }

    @Test func warningRequiresRepeatedRecentEvidence() {
        let history = [18.0, 8, 18, 16, 17]
        #expect(FrameInspector.warnings(scenes: [], history: history).first?.contains("3 of the last 5") == true)
        #expect(FrameInspector.warnings(scenes: [], history: history + Array(repeating: 10, count: 6)).isEmpty)
        func scene(_ reason: String) -> GPUTiming.Scene {
            .init(draws: 1, triangles: 3, width: 120, height: 80, targetBytes: 10, shadowDraws: 0,
                  shadowCasters: 0, name: "Scene", shadowStatus: "skipped", outputWidth: 120, outputHeight: 80,
                  sampleCount: 1, requestedQuality: "Full", effectiveQuality: "Off", requestedTemporal: "Off",
                  effectiveTemporal: "Off", fallbackReason: reason)
        }
        #expect(FrameInspector.warnings(scenes: [scene("Raster inspection")], history: []).isEmpty)
        let warnings = FrameInspector.warnings(scenes: [scene("Device lacks ray tracing")], history: [])
        #expect(warnings.first?.contains("Device lacks ray tracing") == true)

        let profiler = SceneProfiler { _ in }
        profiler.encoded(id: 1, ms: 1, mode: .normal, reasons: [])
        profiler.receive(.init(frameID: 1, scenes: [scene("Device lacks ray tracing")], passes: [], counterStatus: "measured"))
        profiler.encoded(id: 2, ms: 1, mode: .normal, reasons: [])
        profiler.receive(.init(frameID: 2, passes: [], cachedScenes: 1))
        #expect(profiler.report()?.scenes.count == 1)
        profiler.encoded(id: 3, ms: 1, mode: .normal, reasons: [])
        profiler.receive(.init(frameID: 3, passes: []))
        #expect(profiler.report()?.scenes.isEmpty == true)
        #expect(profiler.report()?.stages == nil)
    }

    @Test func comparisonKeepsBoundedNormalThumbnailsUntilResumeOrClose() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { return }
        let document = SceneViewTests.document([SceneViewTests.ball("Ball", SceneViewTests.red)], values: ["bloom": .number(1)])
        let viewer = ViewerView(store: DocumentStore(package: .init(document: document)), sendsRequests: false, usesMicrophone: false)
        defer { viewer.stop() }
        viewer.frame = NSRect(x: 0, y: 0, width: 410, height: 410)
        viewer.layoutSubtreeIfNeeded()
        viewer.openRendererDebugger()
        let panel = try #require(viewer.debuggerPanel)
        panel.select(.normals)
        panel.freeze()
        let images = try #require(panel.inspector?.images)
        #expect(images.first?.name == "Scene radiance")
        #expect(images.contains { $0.name == "Near bloom" })
        #expect(images.allSatisfy { max($0.image.width, $0.image.height) <= 512 })
        panel.resume()
        #expect(panel.inspector == nil && panel.capture == nil)
        panel.freeze()
        #expect(panel.inspector != nil)
        panel.close()
        #expect(panel.inspector == nil && panel.capture == nil)
    }
}
