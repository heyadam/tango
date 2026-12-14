import Metal
#if canImport(MetalFX)
import MetalFX
#endif
import simd

/// One live, opaque view owns one MetalFX history. A missing scaler leaves
/// the renderer on its regular full-size, four-sample path.
final class SceneTemporal {
    let mode: String
    let inputSize, outputSize: SIMD2<Int>
    let output, vectors, mask: MTLTexture
    private let pipeline: MTLComputePipelineState
    #if canImport(MetalFX)
    private let scaler: MTLFXTemporalScaler
    #endif
    private var previous: simd_float4x4?
    // Exchange resolved depth with the surface after encoding. The next frame
    // can compare depths without a full-frame copy or CPU synchronization.
    private(set) var previousDepth: MTLTexture
    private var previousOffset = SIMD2<Float>.zero
    private var index = 0
    private(set) var phase = 0

    // A centered eight-point sequence in input pixels. Clip Y points up.
    private static let offsets: [SIMD2<Float>] = [
        [-7, -1], [1, 5], [5, -5], [-3, 3], [7, 1], [-1, -7], [-5, 7], [3, -3],
    ]
    var jitter: SIMD2<Float> { Self.offsets[index] / 16 }

    init?(rendering: SceneRendering, size: SIMD2<Int>, mode: String) {
        #if canImport(MetalFX)
        let device = rendering.compiler.device
        guard mode == "MetalFX AA" || mode == "MetalFX Upscale" || mode == "MetalFX Performance",
              size.min() >= 64, size.max() <= 4096,
              MTLFXTemporalScalerDescriptor.supportsDevice(device), let pipeline = rendering.motion else { return nil }
        self.mode = mode
        self.pipeline = pipeline
        outputSize = size
        switch mode {
        case "MetalFX Performance": inputSize = SIMD2((size.x + 1) / 2, (size.y + 1) / 2)
        case "MetalFX Upscale": inputSize = SIMD2((size.x * 2 + 2) / 3, (size.y * 2 + 2) / 3)
        default: inputSize = size
        }
        let descriptor = MTLFXTemporalScalerDescriptor()
        descriptor.inputWidth = inputSize.x
        descriptor.inputHeight = inputSize.y
        descriptor.outputWidth = size.x
        descriptor.outputHeight = size.y
        descriptor.depthTextureFormat = .depth32Float
        descriptor.motionTextureFormat = .rg16Float
        descriptor.colorTextureFormat = SceneRendering.lightFormat
        descriptor.outputTextureFormat = SceneRendering.lightFormat
        descriptor.isReactiveMaskTextureEnabled = true
        descriptor.reactiveMaskTextureFormat = .r8Unorm
        guard let scaler = descriptor.makeTemporalScaler(device: device),
              MTLTextureUsage([.renderTarget, .shaderRead]).isSuperset(of: scaler.colorTextureUsage.union(scaler.depthTextureUsage)) else { return nil }
        self.scaler = scaler

        func texture(_ format: MTLPixelFormat, _ size: SIMD2<Int>, _ usage: MTLTextureUsage) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.x, height: size.y, mipmapped: false)
            desc.usage = usage
            desc.storageMode = .private
            return device.makeTexture(descriptor: desc)
        }
        guard let output = texture(descriptor.outputTextureFormat, size, scaler.outputTextureUsage.union(.shaderRead)),
              let previousDepth = texture(.depth32Float, inputSize, [.renderTarget, .shaderRead]),
              let vectors = texture(.rg16Float, inputSize, scaler.motionTextureUsage.union([.shaderWrite, .shaderRead])),
              let mask = texture(.r8Unorm, inputSize, scaler.reactiveMaskTextureUsage.union([.shaderWrite, .shaderRead])) else { return nil }
        self.previousDepth = previousDepth
        self.output = output
        self.vectors = vectors
        self.mask = mask
        scaler.motionTexture = vectors
        scaler.reactiveMaskTexture = mask
        scaler.outputTexture = output
        scaler.motionVectorScaleX = Float(inputSize.x)
        scaler.motionVectorScaleY = Float(inputSize.y)
        scaler.isDepthReversed = false
        #else
        return nil
        #endif
    }

    func resolve(_ buffer: MTLCommandBuffer, color: MTLTexture, depth: MTLTexture,
                 camera: simd_float4x4, reset: Bool, counters: GPUStageCounters? = nil) -> MTLTexture {
        #if canImport(MetalFX)
        guard let encoder = counters?.makeReprojectionEncoder(buffer) ?? buffer.makeComputeCommandEncoder() else { previous = nil; return color }
        let restart = reset || previous == nil
        var transform = matrix_identity_float4x4
        if let previous, !restart { transform = previous * camera.inverse }
        encoder.label = "Reproject scene depth"
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&transform, length: MemoryLayout<simd_float4x4>.stride, index: 0)
        let offset = jitter * SIMD2(1, -1) / SIMD2<Float>(Float(inputSize.x), Float(inputSize.y))
        var offsets = SIMD4(offset.x, offset.y, previousOffset.x, previousOffset.y)
        encoder.setBytes(&offsets, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        encoder.setTexture(depth, index: 0)
        encoder.setTexture(color, index: 1)
        // On reset there is no previous image to sample.
        encoder.setTexture(restart ? color : output, index: 2)
        encoder.setTexture(vectors, index: 3)
        encoder.setTexture(mask, index: 4)
        encoder.setTexture(restart ? depth : previousDepth, index: 5)
        encoder.dispatchThreads(MTLSize(width: inputSize.x, height: inputSize.y, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        scaler.depthTexture = depth
        scaler.colorTexture = color
        scaler.jitterOffsetX = -jitter.x
        scaler.jitterOffsetY = jitter.y
        scaler.reset = restart
        scaler.encode(commandBuffer: buffer)
        previousDepth = depth
        previousOffset = offset
        previous = camera
        phase = (phase + 1) % 3
        index = (index + 1) % Self.offsets.count
        return output
        #else
        return color
        #endif
    }
}
