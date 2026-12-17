import CoreGraphics
import Foundation
import Metal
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

    @Test func depthRejectsHistoryEvenWhenTheRevealedColorMatches() throws {
        let rendering = try #require(SceneRendering.shared)
        let device = rendering.compiler.device
        guard MTLFXTemporalScalerDescriptor.supportsDevice(device) else { return }
        let surface = SceneSurface(rendering: rendering)
        // Both the box and the backdrop are black, so the color test alone
        // cannot detect the change. Read one texel of the actual reactive mask.
        var scene = SceneUse(objects: [SceneObject(shape: .box)], values: [
            "backdrop": .bool(true), "temporal": .text("MetalFX Performance"),
            "rayTracing": .bool(false), "exposure": .number(0),
        ])
        func draw() throws -> UInt8 {
            surface.draw(scene, size: CGSize(width: 192, height: 160), scale: 1, synchronous: false, temporal: true)
            surface.settle()
            let mask = try #require(surface.preview?.mask)
            let result = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
            let buffer = try #require(rendering.compiler.queue.makeCommandBuffer())
            let blit = try #require(buffer.makeBlitCommandEncoder())
            blit.copy(from: mask, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: mask.width / 2, y: mask.height / 2, z: 0),
                      sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: result,
                      destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 256)
            blit.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
            try #require(buffer.status == .completed)
            return result.contents().load(as: UInt8.self)
        }
        _ = try draw()
        scene.values["cameraYaw"] = .number(0.1)
        #expect(try draw() == 0)
        scene.objects = []
        #expect(try draw() == 255)
        scene.values["cameraYaw"] = .number(0.2)
        #expect(try draw() == 0)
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
