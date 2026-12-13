import Metal
import PaperEngine
import PaperModel
import simd

/// A water surface is evaluated at the graph's time. No simulation state or readback:
/// a seek, a live frame and a recording all give the same crests and airborne drops.
struct SceneOcean {
    /// Matches Ocean in Ocean.metal. The model carries only rotation and translation.
    struct Uniforms {
        var model: simd_float4x4
        var size: SIMD4<Float> // extent X, Z, wavelength and wave height
        var wind: SIMD4<Float> // direction X, Z, choppiness and time
        var surface: SIMD4<Float> // linear body color, roughness
        var whitecaps: SIMD4<Float> // foam, spray, viewport height and grid resolution
    }

    let uniforms: Uniforms
    /// xy is the wave vector, z the amplitude, w the phase at this time.
    let waves: [SIMD4<Float>]

    init?(_ object: SceneObject, pixelsHigh: Int, parent: simd_float4x4 = matrix_identity_float4x4) {
        let size = SceneMath.size(of: object)
        guard simd_reduce_min(size) >= 1e-6 else { return nil }
        var model = SceneMath.placement(of: object)
        for axis in 0..<3 { model[axis] /= size[axis] }
        func number(_ id: String, _ low: Float, _ high: Float) -> Float {
            SceneRendering.clamp(object.number(id), low, high)
        }
        let ocean = OceanWaves(
            time: object.number("time"), height: object.number("waveHeight"), scaleY: size.y,
            wavelength: object.number("wavelength"), direction: object.number("windDirection"),
            choppiness: object.number("choppiness"), seed: object.number("seed")
        )
        let color = SceneRendering.linear(object.value("color").colorValue)
        let resolution: Float = pixelsHigh > 600 ? 384 : 224
        uniforms = Uniforms(
            model: parent * model, size: SIMD4(size.x, size.z, ocean.length, ocean.height),
            wind: SIMD4(ocean.direction.x, ocean.direction.y, ocean.chop, ocean.time),
            surface: SIMD4(color, number("roughness", 0, 1)),
            whitecaps: SIMD4(number("foam", 0, 2), number("spray", 0, 2), Float(pixelsHigh), resolution)
        )
        waves = ocean.waves
    }

    func draw(on encoder: MTLRenderCommandEncoder, rendering: SceneRendering, spray: Bool) {
        if spray && (uniforms.whitecaps.y == 0 || uniforms.size.w == 0) { return }
        var data = uniforms
        encoder.setRenderPipelineState(spray ? rendering.spray : rendering.ocean)
        encoder.setVertexBytes(&data, length: MemoryLayout<Uniforms>.stride, index: 2)
        encoder.setFragmentBytes(&data, length: MemoryLayout<Uniforms>.stride, index: 2)
        waves.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
        if spray {
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 65536)
        } else {
            encoder.setFragmentTexture(rendering.oceanDetail, index: 2)
            let cells = Int(data.whitecaps.w)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (cells + 1), instanceCount: cells)
        }
    }

    /// The slopes and cellular foam in a periodic tile, shared by every ocean.
    static func makeDetail(library: MTLLibrary, compiler: ShaderCompiler) throws -> MTLTexture? {
        let device = compiler.device
        let function = try SceneRendering.function("ocean_detail", in: library)
        let pipeline = try device.makeComputePipelineState(function: function)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 512, height: 512, mipmapped: true)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor),
              let buffer = compiler.queue.makeCommandBuffer(),
              let compute = buffer.makeComputeCommandEncoder() else { return nil }
        compute.setComputePipelineState(pipeline)
        compute.setTexture(texture, index: 0)
        compute.dispatchThreadgroups(MTLSize(width: 64, height: 64, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        compute.endEncoding()
        guard let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        buffer.label = "Ocean detail"
        buffer.commit()
        return texture
    }
}
