import Foundation
import Metal
import PaperModel
import Testing
@testable import PaperRender

@Suite struct StageTimingTests {
    @Test func failedAndUntimedSubmissionsCannotReportFastFrames() {
        let failed = GPUTiming(passes: [
            .init(name: "Render", start: 1, end: 1.001),
            .init(name: "Lost", start: 1, end: 1.002, failed: true),
            .init(name: "Untimed", start: 0, end: 0),
        ])
        #expect(failed.completed == 2)
        #expect(failed.failures == 1)
        #expect(failed.missingTimestamps == 1)
        #expect(failed.total == nil)
        #expect(failed.passes.last?.milliseconds == nil)
        let skipped = GPUTiming(passes: [], skippedScenes: 1)
        #expect(skipped.skippedScenes == 1)
        #expect(skipped.completed == 0)
        #expect(skipped.total == nil)
        let partial = GPUTiming(passes: [.init(name: "Shader", start: 1, end: 1.002)], skippedScenes: 1)
        #expect(partial.total == nil)
        let aborted = GPUTiming(passes: [.init(name: "Shader", start: 1, end: 1.001)], failedScenes: 1)
        #expect(aborted.failures == 1)
        #expect(aborted.total == nil)
    }

    @Test func sceneCountersRespectCachingAndReportTheActualPipeline() async throws {
        let rendering = try #require(SceneRendering.shared)
        let surface = SceneSurface(rendering: rendering)
        let scene = SceneUse(objects: [SceneObject(shape: .box)], values: [
            "shadowSpan": .number(4), "bloom": .number(0.2), "rayTracing": .bool(false),
            "temporal": .text("MetalFX Performance"), "backdrop": .bool(false),
        ])
        func frame(_ id: UInt64, size: CGSize = CGSize(width: 96, height: 64), counters: Bool = false) async -> GPUTiming {
            await withCheckedContinuation { continuation in
                let timing = GPUTimingSample(frameID: id, measureStages: counters) { continuation.resume(returning: $0) }
                surface.draw(scene, size: size, scale: 2, synchronous: false, timing: timing)
                timing.finishIfReady()
            }
        }
        let first = await frame(1)
        #expect(first.completed == 1)
        surface.settle()
        #expect(surface.hasPresented(.normal))
        #expect(!surface.hasPresented(.depth))
        #expect(first.counterStatus == "off")
        #expect(first.stages.isEmpty)
        #expect(first.scenes.first?.shadowStatus == "rendered")
        let idle = await frame(2)
        #expect(idle.cachedScenes == 1)
        #expect(idle.passes.isEmpty)
        #expect(idle.total == nil)
        surface.requestDiagnosticFrame()
        let measured = await frame(3, counters: true)
        #expect(measured.frameID == 3)
        #expect(measured.completed == 1)
        #expect(measured.failures == 0)
        let info = try #require(measured.scenes.first)
        #expect(info.shadowStatus == "reused")
        #expect(info.shadowDraws == 0)
        #expect(info.effectiveQuality == "Off")
        #expect(info.requestedTemporal == "MetalFX Performance")
        #expect(info.effectiveTemporal == "Off")
        #expect(info.fallbackReason?.contains("Backdrop") == true)
        #expect(info.width == 192 && info.outputWidth == 192)
        #expect(info.height == 128 && info.outputHeight == 128)
        #expect(info.sampleCount == SceneRendering.samples)
        if GPUStageCounters(device: rendering.compiler.device) != nil {
            #expect(measured.counterStatus == "measured")
            #expect(measured.stages.map(\.name) == ["Main color", "Bloom", "Tone map"])
            #expect(measured.stages.allSatisfy { $0.milliseconds != nil })
        } else {
            #expect(measured.counterStatus == "unavailable")
            #expect(measured.stages.isEmpty)
        }
        let again = await frame(4)
        #expect(again.cachedScenes == 1)
        let invalid = await frame(5, size: .zero)
        #expect(!surface.hasPresented(.normal))
        #expect(invalid.failedScenes == 1)
        #expect(invalid.total == nil)
    }
}
