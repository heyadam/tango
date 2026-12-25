import Foundation
import Metal
import Testing
@testable import PaperRender

/// The scene's shaders are compiled when the package is built (`Shaders/*.metal`), so a
/// mistake in one fails the build; these check that what was built is what the pipelines
/// are made from, and that every pipeline is made.
@Suite struct SceneShaderTests {
    @Test func theBuiltLibraryHasEveryFunctionThePipelinesUse() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try SceneRendering.library(device: device)
        let missing = SceneRendering.functions.filter { !library.functionNames.contains($0) }
        #expect(missing.isEmpty, "not in default.metallib: \(missing)")
    }

    @Test func everyScenePipelineIsMade() throws {
        let compiler = try #require(ShaderCompiler.shared)
        let rendering = try #require(SceneRendering(compiler: compiler))
        #expect((rendering.traced != nil) == compiler.device.supportsRaytracing)
        #expect((rendering.tracedBlended != nil) == compiler.device.supportsRaytracing)
        #expect((rendering.detailTraced != nil) == compiler.device.supportsRaytracing)
        #expect((rendering.interactive != nil) == compiler.device.supportsRaytracing)
        #expect((rendering.interactiveBlended != nil) == compiler.device.supportsRaytracing)
        #expect((rendering.reflections != nil) == compiler.device.supportsRaytracing)
        #expect(rendering.debugDisplay != nil)
        #expect(rendering.debugMesh != nil)
        #expect(rendering.debugCopies != nil)
        if compiler.device.supportsRaytracing { #expect(rendering.debugTraced != nil) }
        #expect(rendering.cloudNoise.depth == SceneRendering.cloudNoiseSize)
    }
}
