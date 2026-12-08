import CoreGraphics
import Foundation
import IOSurface
import Metal
import QuartzCore
import simd

/// Shared GPU pipelines and static iPhone 18 Pro mesh buffers for `PhoneFrameSurface`.
/// Built once per Metal device on first use and shared by every Viewer cell and variation.
final class PhoneFrameRendering {
    static let shared: PhoneFrameRendering? = ShaderCompiler.shared.flatMap { PhoneFrameRendering(compiler: $0) }

    static let samples = 4

    /// Shader entry points expected in `PaperRender`'s compiled `default.metallib` (checked by tests).
    static let functions = [
        "phone_vertex",
        "phone_fragment",
        "phone_glass_sheen_fragment",
    ]

    /// Must match `PhoneUniforms` in `Shaders/PhoneFrame.metal`.
    struct Uniforms {
        var model = matrix_identity_float4x4
        var normalMatrix = matrix_identity_float4x4
        var viewProjection = matrix_identity_float4x4
        var camera = SIMD4<Float>(repeating: 0)
        var finish = SIMD4<Float>(repeating: 0)
    }

    struct MeshBuffers {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int

        init?(_ subMesh: PhoneSubMesh, device: MTLDevice) {
            guard subMesh.isSound else { return nil }
            let vStride = MemoryLayout<PhoneVertex>.stride
            let iStride = MemoryLayout<UInt32>.stride
            guard let vb = device.makeBuffer(bytes: subMesh.vertices, length: subMesh.vertices.count * vStride),
                  let ib = device.makeBuffer(bytes: subMesh.indices, length: subMesh.indices.count * iStride) else {
                return nil
            }
            self.vertices = vb
            self.indices = ib
            self.indexCount = subMesh.indices.count
        }
    }

    let compiler: ShaderCompiler
    let chassisPipeline: MTLRenderPipelineState
    let glassSheenPipeline: MTLRenderPipelineState

    let depthWrite: MTLDepthStencilState
    let depthTestOnly: MTLDepthStencilState

    let chassis: MeshBuffers
    let dynamicIsland: MeshBuffers
    let glassSheen: MeshBuffers

    init?(compiler: ShaderCompiler) {
        self.compiler = compiler
        let device = compiler.device
        let library: MTLLibrary
        do {
            library = try SceneRendering.library(device: device)
        } catch {
            assertionFailure("The phone frame shaders are not in PaperRender's bundle: \(error)")
            return nil
        }

        let vertexDesc = MTLVertexDescriptor()
        // PhoneVertex: position (float3, 0), normal (float3, 16), uv (float2, 32), material (uint, 40), stride 48
        vertexDesc.attributes[0].format = .float3
        vertexDesc.attributes[0].offset = MemoryLayout<PhoneVertex>.offset(of: \.position) ?? 0
        vertexDesc.attributes[1].format = .float3
        vertexDesc.attributes[1].offset = MemoryLayout<PhoneVertex>.offset(of: \.normal) ?? 16
        vertexDesc.attributes[2].format = .float2
        vertexDesc.attributes[2].offset = MemoryLayout<PhoneVertex>.offset(of: \.uv) ?? 32
        vertexDesc.attributes[3].format = .uint
        vertexDesc.attributes[3].offset = MemoryLayout<PhoneVertex>.offset(of: \.material) ?? 40
        vertexDesc.layouts[0].stride = MemoryLayout<PhoneVertex>.stride

        func makePipeline(vertex: String, fragment: String, blending: Bool) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = try SceneRendering.function(vertex, in: library)
            desc.fragmentFunction = try SceneRendering.function(fragment, in: library)
            let att = desc.colorAttachments[0]!
            att.pixelFormat = .bgra8Unorm
            if blending {
                att.isBlendingEnabled = true
                att.sourceRGBBlendFactor = .one
                att.sourceAlphaBlendFactor = .one
                att.destinationRGBBlendFactor = .oneMinusSourceAlpha
                att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            desc.depthAttachmentPixelFormat = .depth32Float
            desc.rasterSampleCount = Self.samples
            desc.vertexDescriptor = vertexDesc
            return try device.makeRenderPipelineState(descriptor: desc)
        }

        do {
            chassisPipeline = try makePipeline(vertex: "phone_vertex", fragment: "phone_fragment", blending: false)
            glassSheenPipeline = try makePipeline(vertex: "phone_vertex", fragment: "phone_glass_sheen_fragment", blending: true)
        } catch {
            assertionFailure("The phone frame pipelines could not be made: \(error)")
            return nil
        }

        let writeDesc = MTLDepthStencilDescriptor()
        writeDesc.depthCompareFunction = .less
        writeDesc.isDepthWriteEnabled = true

        let testDesc = MTLDepthStencilDescriptor()
        testDesc.depthCompareFunction = .lessEqual
        testDesc.isDepthWriteEnabled = false

        let mesh = PhoneFrameMesh.iPhone18Pro
        guard let depthWrite = device.makeDepthStencilState(descriptor: writeDesc),
              let depthTestOnly = device.makeDepthStencilState(descriptor: testDesc),
              let chassis = MeshBuffers(mesh.chassis, device: device),
              let dynamicIsland = MeshBuffers(mesh.dynamicIsland, device: device),
              let glassSheen = MeshBuffers(mesh.glassSheen, device: device) else {
            return nil
        }

        self.depthWrite = depthWrite
        self.depthTestOnly = depthTestOnly
        self.chassis = chassis
        self.dynamicIsland = dynamicIsland
        self.glassSheen = glassSheen
    }
}

/// Depth-split 3D Metal surface for one iPhone 18 Pro Viewer cell.
///
/// Renders into two `IOSurface`-backed `CALayer`s:
/// - `backLayer` (mounted behind `ViewerView`): the full 3D PBR chassis (including
///   brushed titanium rails, side buttons, black bezel, bottom ports, and rear Pro camera plateau).
/// - `frontLayer` (mounted above `ViewerView`, non-interactive): the Dynamic Island pill with the
///   front TrueDepth optics, and the tilt-reactive cover-glass Fresnel sheen.
///
/// Every draw is synchronous, so it lands in the same `CATransaction` as the screen's
/// `CATransform3D`, and two surfaces a layer are enough: one shown, one drawn into. The front
/// surfaces are made only once something is drawn in front. The 4× MSAA targets are memoryless on
/// Apple GPUs: they are resolved into the surfaces and never stored. Core Animation composites
/// the surfaces at no idle GPU cost; a picture of the cell (`ViewerDeckPicture`) draws the two
/// layers itself, since `cacheDisplay` leaves IOSurface contents out.
public final class PhoneFrameSurface {
    /// Mounted behind `ViewerView`.
    public let backLayer = CALayer()
    /// Mounted above `ViewerView` (mouse pass-through).
    public let frontLayer = CALayer()

    /// Surfaces a layer: the one shown and the one drawn into.
    static let surfaceCount = 2

    private let rendering: PhoneFrameRendering
    private var backOutputs: [SurfaceRing.Output] = []
    private var frontOutputs: [SurfaceRing.Output] = []
    private var ringTurn = 0
    private var msaaColor: MTLTexture?
    private var msaaDepth: MTLTexture?
    private var pixels = (width: 0, height: 0)

    private struct Stamp: Equatable {
        var width: Int
        var height: Int
        var stageSize: CGSize
        var orientation: DeviceOrientation3D
        var finish: PhoneFrameFinish
        var showsDynamicIsland: Bool
    }
    private var lastDrawn: Stamp?

    public static var isAvailable: Bool { PhoneFrameRendering.shared != nil }

    /// How many IOSurfaces it holds now (for tests: the front ones come only when needed).
    public var surfaceCount: Int { backOutputs.count + frontOutputs.count }

    public init?() {
        guard let rendering = PhoneFrameRendering.shared else { return nil }
        self.rendering = rendering
        for layer in [backLayer, frontLayer] {
            layer.anchorPoint = .zero
            layer.contentsGravity = .resize
            layer.masksToBounds = false
        }
    }

    /// Draws the 3D iPhone 18 Pro chassis into `backLayer` and `frontLayer` when anything changed,
    /// waiting for the GPU so the new pictures show in the caller's `CATransaction`, with the
    /// screen's transform.
    public func draw(
        size: CGSize,
        scale: CGFloat,
        orientation: DeviceOrientation3D,
        finish: PhoneFrameFinish,
        showsDynamicIsland: Bool
    ) {
        let clampedScale = min(max(scale.isFinite ? scale : 2, 0.5), 4)
        let rawW = size.width.isFinite ? min(max((size.width * clampedScale).rounded(.up), 0), 4096) : 0
        let rawH = size.height.isFinite ? min(max((size.height * clampedScale).rounded(.up), 0), 4096) : 0
        let w = Int(rawW), h = Int(rawH)  // finite and clamped above
        guard w >= 2, h >= 2 else {
            release()
            return
        }

        let stamp = Stamp(
            width: w,
            height: h,
            stageSize: size,
            orientation: orientation,
            finish: finish,
            showsDynamicIsland: showsDynamicIsland
        )
        if stamp == lastDrawn { return }

        let projection = PhoneFrameProjection(stageSize: size, orientation: orientation)
        // Pass 2 only when front-facing AND the Dynamic Island or the tilt sheen shows.
        let showsFront = projection.isFrontFacing && (showsDynamicIsland || orientation.tiltAmount > 0.001)

        guard resize(width: w, height: h, front: showsFront),
              let msaaColor, let msaaDepth,
              backOutputs.count == Self.surfaceCount,
              !showsFront || frontOutputs.count == Self.surfaceCount,
              let buffer = rendering.compiler.queue.makeCommandBuffer() else {
            return
        }

        ringTurn = (ringTurn + 1) % Self.surfaceCount
        let slotIndex = ringTurn
        let backOut = backOutputs[slotIndex]
        var uniforms = makeUniforms(projection: projection, finish: finish)

        func pass(into output: MTLTexture) -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = msaaColor
            pass.colorAttachments[0].resolveTexture = output
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.depthAttachment.texture = msaaDepth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            pass.depthAttachment.clearDepth = 1.0
            return pass
        }

        // Pass 1: Back layer (full 3D PBR phone chassis).
        if let enc = buffer.makeRenderCommandEncoder(descriptor: pass(into: backOut.texture)) {
            enc.setFrontFacing(.counterClockwise)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)
            enc.setRenderPipelineState(rendering.chassisPipeline)
            enc.setDepthStencilState(rendering.depthWrite)
            enc.setCullMode(.back)
            draw(rendering.chassis, with: enc)
            enc.endEncoding()
        }

        // Pass 2: Front overlay. It never redraws the chassis silhouette, so there is no MSAA
        // double-coverage halo; both parts lie in front of the screen (z ≥ 1.05), so nothing
        // there needs the screen's depth.
        if showsFront, let enc = buffer.makeRenderCommandEncoder(descriptor: pass(into: frontOutputs[slotIndex].texture)) {
            enc.setFrontFacing(.counterClockwise)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)

            // 2a. Dynamic Island pill + front TrueDepth lens at z = +1.05.
            if showsDynamicIsland {
                enc.setRenderPipelineState(rendering.chassisPipeline)
                enc.setDepthStencilState(rendering.depthWrite)
                enc.setCullMode(.back)
                draw(rendering.dynamicIsland, with: enc)
            }

            // 2b. Subtle tilt-reactive cover-glass Fresnel sheen (0 at straight-on 0°).
            if orientation.tiltAmount > 0.001 {
                enc.setRenderPipelineState(rendering.glassSheenPipeline)
                enc.setDepthStencilState(rendering.depthTestOnly)
                enc.setCullMode(.back)
                draw(rendering.glassSheen, with: enc)
            }
            enc.endEncoding()
        }

        ShaderCompiler.submit(buffer, synchronous: true)
        present(index: slotIndex, showsFront: showsFront)
        lastDrawn = stamp
    }

    /// Lets go of every surface and texture, and shows nothing: the frame is off.
    public func release() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backLayer.contents = nil
        frontLayer.contents = nil
        frontLayer.isHidden = true
        CATransaction.commit()
        backOutputs = []
        frontOutputs = []
        msaaColor = nil
        msaaDepth = nil
        pixels = (0, 0)
        ringTurn = 0
        lastDrawn = nil
    }

    private func present(index: Int, showsFront: Bool) {
        guard backOutputs.indices.contains(index) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backLayer.contents = backOutputs[index].surface
        if showsFront, frontOutputs.indices.contains(index) {
            frontLayer.contents = frontOutputs[index].surface
            frontLayer.isHidden = false
        } else {
            frontLayer.isHidden = true
        }
        CATransaction.commit()
    }

    /// Deterministic offscreen composite snapshot (back pass + front pass) for unit tests.
    public func snapshotImage(
        size: CGSize,
        scale: CGFloat = 2,
        orientation: DeviceOrientation3D = .identity,
        finish: PhoneFrameFinish = .blackTitanium,
        showsDynamicIsland: Bool = true
    ) -> CGImage? {
        draw(size: size, scale: scale, orientation: orientation, finish: finish, showsDynamicIsland: showsDynamicIsland)
        let w = pixels.width, h = pixels.height
        guard w >= 2, h >= 2,
              let ctx = CGContext(
                  data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: ShaderSurface.colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        let ptScale = CGFloat(w) / max(size.width, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backLayer.frame = CGRect(origin: .zero, size: size)
        frontLayer.frame = CGRect(origin: .zero, size: size)
        CATransaction.commit()
        ctx.scaleBy(x: ptScale, y: ptScale)
        backLayer.render(in: ctx)
        if !frontLayer.isHidden {
            frontLayer.render(in: ctx)
        }
        return ctx.makeImage()
    }

    private func draw(_ mesh: PhoneFrameRendering.MeshBuffers, with encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(
            type: .triangle,
            indexCount: mesh.indexCount,
            indexType: .uint32,
            indexBuffer: mesh.indices,
            indexBufferOffset: 0
        )
    }

    private func makeUniforms(projection: PhoneFrameProjection, finish: PhoneFrameFinish) -> PhoneFrameRendering.Uniforms {
        let s = Float(projection.scale)
        let isDark = finish == .blackTitanium

        return PhoneFrameRendering.Uniforms(
            model: projection.metalModelMatrix,
            normalMatrix: projection.metalNormalMatrix,
            viewProjection: projection.metalViewProjection,
            camera: SIMD4(projection.metalCameraPosition, s),
            finish: SIMD4(isDark ? 1.0 : 0.0, projection.orientation.tiltAmount, 0.0, 0.0)
        )
    }

    /// Makes the surfaces and targets for `width` × `height` pixels when they are not that size,
    /// and the front surfaces the first time `front` asks for them.
    private func resize(width: Int, height: Int, front: Bool) -> Bool {
        let device = rendering.compiler.device
        func outputs() -> [SurfaceRing.Output]? {
            var made: [SurfaceRing.Output] = []
            for _ in 0..<Self.surfaceCount {
                guard let output = ShaderCompiler.makeOutput(width: width, height: height, device: device) else { return nil }
                made.append(output)
            }
            return made
        }
        if pixels != (width, height) || backOutputs.count != Self.surfaceCount || msaaColor == nil {
            // Apple GPUs keep a memoryless target on chip: the samples are resolved into the
            // surface and never stored, so the 4× targets cost no memory.
            let storage: MTLStorageMode = device.supportsFamily(.apple1) ? .memoryless : .private
            let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            colorDesc.textureType = .type2DMultisample
            colorDesc.sampleCount = PhoneFrameRendering.samples
            colorDesc.usage = .renderTarget
            colorDesc.storageMode = storage

            let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
            depthDesc.textureType = .type2DMultisample
            depthDesc.sampleCount = PhoneFrameRendering.samples
            depthDesc.usage = .renderTarget
            depthDesc.storageMode = storage

            guard let back = outputs(),
                  let colorTex = device.makeTexture(descriptor: colorDesc),
                  let depthTex = device.makeTexture(descriptor: depthDesc) else {
                return false
            }
            backOutputs = back
            // The front surfaces were the old size: made again when next needed.
            frontOutputs = []
            ringTurn = 0
            msaaColor = colorTex
            msaaDepth = depthTex
            pixels = (width, height)
            lastDrawn = nil
        }
        if front, frontOutputs.count != Self.surfaceCount {
            guard let made = outputs() else { return false }
            frontOutputs = made
        }
        return true
    }
}
