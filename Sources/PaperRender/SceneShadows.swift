import Metal
import PaperEngine
import PaperModel
import simd

typealias SceneItem = (part: ScenePart, uniforms: SceneRendering.ObjectUniforms, particles: SceneRendering.ParticleUniforms?, count: Int, cloud: Bool)

extension SceneRendering {
    /// Both passes use the same geometry, displacement, wind and cutout inputs.
    func draw(_ item: SceneItem, on encoder: MTLRenderCommandEncoder, shadow: Bool = false) {
        if var particles = item.particles {
            encoder.setVertexBytes(&particles, length: MemoryLayout<ParticleUniforms>.stride, index: 3)
        }
        var own = item.uniforms
        encoder.setVertexBytes(&own, length: MemoryLayout<SceneRendering.ObjectUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&own, length: MemoryLayout<SceneRendering.ObjectUniforms>.stride, index: 2)
        encoder.setFragmentTexture(item.part.picture ?? white, index: 0)
        if !shadow {
            encoder.setFragmentTexture(item.part.normalMap ?? white, index: 5)
            encoder.setFragmentTexture(item.part.armMap ?? white, index: 6)
            encoder.setFragmentTexture(item.part.emissionMap ?? white, index: 7)
        }
        encoder.setVertexTexture(item.part.heightMap ?? white, index: 0)
        encoder.setVertexTexture(item.part.scatterMask ?? white, index: 1)
        encoder.setVertexBuffer(item.part.geometry.vertices, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: item.part.geometry.indexCount, indexType: .uint32,
            indexBuffer: item.part.geometry.indices, indexBufferOffset: 0, instanceCount: item.count
        )
    }
}

/// A target-centered directional depth map. Optional and independent of ray tracing.
final class SceneShadows {
    private(set) var reused = false
    private(set) var drawCount = 0
    private(set) var casterCount = 0
    private var map: MTLTexture?
    private var lastProjection: simd_float4x4?

    func invalidate() { lastProjection = nil }

    static func texture(device: MTLDevice, size: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: size, height: size, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget, .shaderRead]
        return device.makeTexture(descriptor: descriptor)
    }

    func render(_ scene: SceneUse, items: [SceneItem], uniforms: inout SceneRendering.SceneUniforms,
                rendering: SceneRendering, buffer: MTLCommandBuffer, counters: GPUStageCounters? = nil) -> MTLTexture? {
        reused = false
        drawCount = 0
        casterCount = 0
        let span = SceneRendering.clamp(scene.number("shadowSpan"), 0, 2000)
        guard span >= 0.01, items.contains(where: { $0.uniforms.isSolid }) else { map = nil; invalidate(); return nil }
        if map == nil { map = Self.texture(device: rendering.compiler.device, size: 1536) }
        guard let map else { return nil }
        let light = uniforms.lightDirection
        let z = SIMD3(light.x, light.y, light.z)
        let x = simd_normalize(simd_cross(SIMD3(0, 1, 0), z))
        let y = simd_cross(z, x)
        let target = SceneMath.cameraTarget(of: scene)
        // Snap sideways motion to texels so a slow pan doesn't crawl along the edges.
        func row(_ axis: SIMD3<Float>) -> SIMD4<Float> {
            let pixel = span / Float(map.width)
            let offset = (simd_dot(axis, target) / pixel).rounded() * pixel
            return SIMD4(axis, -offset) * (2 / span)
        }
        uniforms.sunlight = simd_float4x4(rows: [
            row(x), row(y), SIMD4(-z / (span * 4), 0.5 + simd_dot(z, target) / (span * 4)), SIMD4(0, 0, 0, 1),
        ])
        uniforms.shadow = SIMD4(span, SceneRendering.clamp(scene.number("sunShafts"), 0, 10), 0, 0)
        // The owner invalidates on edits to casters. Billboard orientation
        // also depends on the camera, so never reuse a map containing one.
        if lastProjection == uniforms.sunlight { reused = true; return map }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = map
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        counters?.attach(pass, name: "Directional shadows")
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var source = uniforms
        source.viewProjection = uniforms.sunlight
        encoder.label = "Directional shadows"
        encoder.setVertexBytes(&source, length: MemoryLayout<SceneRendering.SceneUniforms>.stride, index: 1)
        encoder.setDepthStencilState(rendering.depth)
        encoder.setDepthBias(1, slopeScale: 1.2, clamp: 0.002)
        encoder.setFragmentSamplerState(rendering.sampler, index: 0)
        // Cull against the light, never the camera. Displacement and particle
        // motion can move a caster beyond the bounds of its source mesh.
        // Depth-only writes commute. Group rigid casters by geometry even
        // across different materials and nonadjacent objects in the document.
        var groups: [UInt64: Int] = [:]
        var batches: [(geometry: SceneGeometry, models: [simd_float4x4])] = []
        for item in items where item.uniforms.isSolid {
            let geometry = item.part.geometry
            let rigid = item.particles == nil && item.uniforms.detail.y == 0
            if rigid && geometry.outside(source.viewProjection * item.uniforms.model) { continue }
            casterCount += 1
            if rigid && item.uniforms.detail.x == 0 {
                let index = groups[geometry.id] ?? batches.count
                if index == batches.count {
                    groups[geometry.id] = index
                    batches.append((geometry, []))
                }
                batches[index].models.append(item.uniforms.model)
            } else {
                encoder.setRenderPipelineState(item.particles == nil ? rendering.shadow : rendering.shadowCopies)
                rendering.draw(item, on: encoder, shadow: true)
                drawCount += 1
            }
        }
        encoder.setRenderPipelineState(rendering.shadowSolid)
        // Metal's inline argument limit is 4 KiB. Split larger batches without
        // allocating a persistent upload buffer or waiting on previous frames.
        let limit = 4096 / MemoryLayout<simd_float4x4>.stride
        for (geometry, models) in batches {
            encoder.setVertexBuffer(geometry.vertices, offset: 0, index: 0)
            models.withUnsafeBufferPointer { matrices in
                for start in stride(from: 0, to: matrices.count, by: limit) {
                    let count = min(limit, matrices.count - start)
                    encoder.setVertexBytes(matrices.baseAddress! + start, length: count * MemoryLayout<simd_float4x4>.stride, index: 2)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: geometry.indexCount, indexType: .uint32,
                                                  indexBuffer: geometry.indices, indexBufferOffset: 0, instanceCount: count)
                    drawCount += 1
                }
            }
        }
        encoder.endEncoding()
        lastProjection = items.contains { ($0.particles?.timing.z ?? 0) > 1.5 } ? nil : uniforms.sunlight
        return map
    }
}
