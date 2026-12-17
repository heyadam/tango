import CoreGraphics
import Foundation
import MetalFX
import PaperEngine
import PaperModel
@testable import PaperRender
import Testing

@Suite struct WeatherPreviewTests {
    @Test func precipitationTracksTheGraphClockAndFreezesWhenItStops() throws {
        for kind in ["rain", "snow"] {
            var doc = SceneViewTests.document([], values: [
                "backdrop": .bool(true), "environment": .text("Night"), "windX": .number(0.6),
                "rayTracing": .bool(false), kind: .number(1),
            ])
            let initial = try #require(GPUFrameTests.render(doc, waits: true))
            doc.screen.children[0].scene?.values["weatherTime"] = .number(1)
            let later = try #require(GPUFrameTests.render(doc, waits: true))
            #expect(initial != later)
            #expect(later == GPUFrameTests.render(doc, waits: true))
            doc.screen.children[0].scene?.values[kind] = .number(0)
            let clear = try #require(GPUFrameTests.render(doc, waits: true))
            doc.screen.children[0].scene?.values["weatherTime"] = .number(2)
            #expect(clear == GPUFrameTests.render(doc, waits: true))
        }
    }

    @Test func surfaceAndMistInputsAffectTheRenderedScene() throws {
        let doc = SceneViewTests.ballOverFloor(rays: false)
        let initial = try #require(GPUFrameTests.render(doc, waits: true))
        for port in ["mistDensity", "snowCover", "wetness"] {
            var changed = doc
            changed.screen.children[0].scene?.values[port] = .number(1)
            let result = try #require(GPUFrameTests.render(changed, waits: true))
            #expect(result != initial, "Expected a change for \(port)")
        }
    }

    @Test func failedPreviewCreationWaitsForAConfigurationChange() throws {
        let surface = SceneSurface(rendering: try #require(SceneRendering.shared))
        var attempts = 0
        func request(_ width: Int, _ mode: String) {
            surface.updatePreview(size: [width, 150], mode: mode) {
                attempts += 1
                return nil
            }
        }
        request(240, "MetalFX AA")
        request(240, "MetalFX AA")
        #expect(attempts == 1)
        #expect(surface.preview == nil)
        request(241, "MetalFX AA")
        request(241, "MetalFX Upscale")
        #expect(attempts == 3)
        surface.resetPreview()
        request(241, "MetalFX Upscale")
        #expect(attempts == 4)
    }

    @Test func temporalHistoryIsLocalToMovingOpaqueViews() throws {
        let rendering = try #require(SceneRendering.shared)
        let surface = SceneSurface(rendering: rendering)
        let size = CGSize(width: 240, height: 150)
        var scene = SceneUse(objects: [SceneObject(shape: .box)], values: [
            "temporal": .text("MetalFX Upscale"), "rayTracing": .bool(false),
        ])
        func draw(_ size: CGSize, waits: Bool = false) {
            surface.draw(scene, size: size, scale: 1, synchronous: waits, temporal: true)
            surface.settle()
        }
        draw(size)
        #expect(surface.preview == nil)
        scene.values["backdrop"] = .bool(true)
        draw(size)
        if MTLFXTemporalScalerDescriptor.supportsDevice(rendering.compiler.device) {
            let preview = try #require(surface.preview)
            #expect(preview.inputSize == SIMD2(160, 100))
            #expect(preview.outputSize == SIMD2(240, 150))
            let jitter = preview.jitter
            scene.values["cameraYaw"] = .number(5)
            draw(size)
            #expect(surface.preview === preview)
            #expect(preview.jitter != jitter)
            scene.values["temporal"] = .text("MetalFX AA")
            draw(size)
            #expect(surface.preview !== preview)
            #expect(surface.preview?.inputSize == preview.outputSize)
            scene.values["temporal"] = .text("MetalFX Performance")
            draw(size)
            #expect(surface.preview?.inputSize == SIMD2(120, 75))
            draw(CGSize(width: 96, height: 96))
            #expect(surface.preview?.outputSize == SIMD2(96, 96))
        }
        draw(size, waits: true)
        #expect(surface.preview == nil)
        draw(CGSize(width: 32, height: 32))
        #expect(surface.preview == nil)
        #expect(surface.display.contents != nil)
    }
}
