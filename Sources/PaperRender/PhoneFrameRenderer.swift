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
        "phone_depth_vertex",
        "phone_glass_sheen_fragment",
        "phone_shadow_vertex",
        "phone_shadow_fragment",
    ]

    /// Must match `PhoneUniforms` in `Shaders/PhoneFrame.metal`.
    struct Uniforms {
        var model = matrix_identity_float4x4
        var normalMatrix = matrix_identity_float4x4
        var viewProjection = matrix_identity_float4x4
        var camera = SIMD4<Float>(repeating: 0)
        var finish = SIMD4<Float>(repeating: 0)
        var stage = SIMD4<Float>(repeating: 0)
        var shadowParams = SIMD4<Float>(repeating: 0)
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
    let depthOnlyPipeline: MTLRenderPipelineState
    let glassSheenPipeline: MTLRenderPipelineState
    let shadowPipeline: MTLRenderPipelineState

    let depthWrite: MTLDepthStencilState
    let depthTestOnly: MTLDepthStencilState
    let depthIgnored: MTLDepthStencilState

    let chassis: MeshBuffers
    let screenDepthMask: MeshBuffers
    let dynamicIsland: MeshBuffers
    let glassSheen: MeshBuffers
    let shadowQuad: MeshBuffers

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

        func makePipeline(vertex: String, fragment: String?, blending: Bool, writeColor: Bool = true) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = try SceneRendering.function(vertex, in: library)
            if let fragment {
                desc.fragmentFunction = try SceneRendering.function(fragment, in: library)
            }
            let att = desc.colorAttachments[0]!
            att.pixelFormat = .bgra8Unorm
            att.writeMask = writeColor ? .all : []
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
            depthOnlyPipeline = try makePipeline(vertex: "phone_depth_vertex", fragment: nil, blending: false, writeColor: false)
            glassSheenPipeline = try makePipeline(vertex: "phone_vertex", fragment: "phone_glass_sheen_fragment", blending: true)
            shadowPipeline = try makePipeline(vertex: "phone_shadow_vertex", fragment: "phone_shadow_fragment", blending: true)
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

        let ignoreDesc = MTLDepthStencilDescriptor()
        ignoreDesc.depthCompareFunction = .always
        ignoreDesc.isDepthWriteEnabled = false

        let mesh = PhoneFrameMesh.iPhone18Pro
        guard let depthWrite = device.makeDepthStencilState(descriptor: writeDesc),
              let depthTestOnly = device.makeDepthStencilState(descriptor: testDesc),
              let depthIgnored = device.makeDepthStencilState(descriptor: ignoreDesc),
              let chassis = MeshBuffers(mesh.chassis, device: device),
              let screenDepthMask = MeshBuffers(mesh.screenDepthMask, device: device),
              let dynamicIsland = MeshBuffers(mesh.dynamicIsland, device: device),
              let glassSheen = MeshBuffers(mesh.glassSheen, device: device),
              let shadowQuad = MeshBuffers(mesh.shadowQuad, device: device) else {
            return nil
        }

        self.depthWrite = depthWrite
        self.depthTestOnly = depthTestOnly
        self.depthIgnored = depthIgnored
        self.chassis = chassis
        self.screenDepthMask = screenDepthMask
        self.dynamicIsland = dynamicIsland
        self.glassSheen = glassSheen
        self.shadowQuad = shadowQuad
    }
}

/// Depth-split 3D Metal surface for one iPhone 18 Pro Viewer cell.
///
/// Renders into two `IOSurface`-backed `CALayer`s:
/// - `backLayer` (mounted behind `ViewerView`): soft dynamic shadow + full 3D PBR chassis (including
///   brushed titanium rails, side buttons, black bezel, bottom ports, and rear Pro camera plateau).
/// - `frontLayer` (mounted above `ViewerView`, non-interactive): depth-tested front rim overhangs +
///   Dynamic Island pill + front TrueDepth optics + tilt-reactive cover-glass Fresnel sheen.
///
/// Because both layers display `IOSurface`s, Core Animation composites them at 0% idle GPU cost and
/// `CALayer.render(in:)` / `NSView.cacheDisplay` capture them automatically without special cases.
public final class PhoneFrameSurface {
    /// Mounted behind `ViewerView`.
    public let backLayer = CALayer()
    /// Mounted above `ViewerView` (mouse pass-through).
    public let frontLayer = CALayer()

    private let rendering: PhoneFrameRendering
    private var backOutputs: [SurfaceRing.Output] = []
    private var frontOutputs: [SurfaceRing.Output] = []
    private var ringTurn = 0
    private var inFlight: (buffer: MTLCommandBuffer, index: Int, showsFront: Bool)?
    private var submissions = 0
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

    public init?() {
        guard let rendering = PhoneFrameRendering.shared else { return nil }
        self.rendering = rendering
        for layer in [backLayer, frontLayer] {
            layer.anchorPoint = .zero
            layer.contentsGravity = .resize
            layer.masksToBounds = false
        }
    }

    /// Draws the 3D iPhone 18 Pro chassis into `backLayer` and `frontLayer` when anything changed.
    /// Pass `synchronous: true` during interactive 3D rotation or snapshots so the IOSurface updates
    /// atomically in the same `CATransaction` as `ViewerView`'s `CATransform3D` (zero frame slip).
    public func draw(
        size: CGSize,
        scale: CGFloat,
        orientation: DeviceOrientation3D,
        finish: PhoneFrameFinish,
        showsDynamicIsland: Bool,
        synchronous: Bool = true
    ) {
        let clampedScale = min(max(scale.isFinite ? scale : 2, 0.5), 4)
        let rawW = size.width.isFinite ? min(max((size.width * clampedScale).rounded(.up), 0), 4096) : 0
        let rawH = size.height.isFinite ? min(max((size.height * clampedScale).rounded(.up), 0), 4096) : 0
        let w = Int(rawW), h = Int(rawH)
        guard w >= 2, h >= 2 else {
            settle()
            backLayer.contents = nil
            frontLayer.contents = nil
            frontLayer.isHidden = true
            lastDrawn = nil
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
        if stamp == lastDrawn {
            if synchronous { settle() }
            return
        }

        guard resize(width: w, height: h),
              let msaaColor, let msaaDepth,
              backOutputs.count == SurfaceRing.count, frontOutputs.count == SurfaceRing.count,
              let buffer = rendering.compiler.queue.makeCommandBuffer() else {
            return
        }

        settle()
        ringTurn = (ringTurn + 1) % SurfaceRing.count
        let slotIndex = ringTurn
        let backOut = backOutputs[slotIndex]

        let projection = PhoneFrameProjection(stageSize: size, orientation: orientation)
        var uniforms = makeUniforms(projection: projection, finish: finish)

        // Pass 1: Back layer (dynamic grounded shadow + full 3D PBR phone chassis).
        let backPass = MTLRenderPassDescriptor()
        backPass.colorAttachments[0].texture = msaaColor
        backPass.colorAttachments[0].resolveTexture = backOut.texture
        backPass.colorAttachments[0].loadAction = .clear
        backPass.colorAttachments[0].storeAction = .multisampleResolve
        backPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        backPass.depthAttachment.texture = msaaDepth
        backPass.depthAttachment.loadAction = .clear
        backPass.depthAttachment.storeAction = .dontCare
        backPass.depthAttachment.clearDepth = 1.0

        if let enc = buffer.makeRenderCommandEncoder(descriptor: backPass) {
            enc.setFrontFacing(.counterClockwise)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)

            // 1a. Soft grounded drop shadow behind the phone.
            enc.setRenderPipelineState(rendering.shadowPipeline)
            enc.setDepthStencilState(rendering.depthIgnored)
            enc.setCullMode(.none)
            draw(rendering.shadowQuad, with: enc)

            // 1b. Complete watertight 3D iPhone 18 Pro chassis.
            enc.setRenderPipelineState(rendering.chassisPipeline)
            enc.setDepthStencilState(rendering.depthWrite)
            enc.setCullMode(.back)
            draw(rendering.chassis, with: enc)
            enc.endEncoding()
        }

        // Pass 2: Front overlay (only when front-facing AND Dynamic Island or tilt sheen is active).
        // Never redraws the outer chassis silhouette so there is zero MSAA double-coverage halo.
        let showsFront = projection.isFrontFacing && (showsDynamicIsland || orientation.tiltAmount > 0.001)
        if showsFront {
            let frontOut = frontOutputs[slotIndex]
            let frontPass = MTLRenderPassDescriptor()
            frontPass.colorAttachments[0].texture = msaaColor
            frontPass.colorAttachments[0].resolveTexture = frontOut.texture
            frontPass.colorAttachments[0].loadAction = .clear
            frontPass.colorAttachments[0].storeAction = .multisampleResolve
            frontPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            frontPass.depthAttachment.texture = msaaDepth
            frontPass.depthAttachment.loadAction = .clear
            frontPass.depthAttachment.storeAction = .dontCare
            frontPass.depthAttachment.clearDepth = 1.0

            if let enc = buffer.makeRenderCommandEncoder(descriptor: frontPass) {
                enc.setFrontFacing(.counterClockwise)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)
                enc.setFragmentBytes(&uniforms, length: MemoryLayout<PhoneFrameRendering.Uniforms>.stride, index: 1)

                // 2a. Seed depth buffer with the active OLED screen plane at z = 0 (color write off).
                enc.setRenderPipelineState(rendering.depthOnlyPipeline)
                enc.setDepthStencilState(rendering.depthWrite)
                enc.setCullMode(.none)
                draw(rendering.screenDepthMask, with: enc)

                // 2b. Dynamic Island pill + front TrueDepth lens at z = +1.05.
                if showsDynamicIsland {
                    enc.setRenderPipelineState(rendering.chassisPipeline)
                    enc.setDepthStencilState(rendering.depthWrite)
                    enc.setCullMode(.back)
                    draw(rendering.dynamicIsland, with: enc)
                }

                // 2c. Subtle tilt-reactive cover-glass Fresnel sheen (0 at straight-on 0°).
                if orientation.tiltAmount > 0.001 {
                    enc.setRenderPipelineState(rendering.glassSheenPipeline)
                    enc.setDepthStencilState(rendering.depthTestOnly)
                    enc.setCullMode(.back)
                    draw(rendering.glassSheen, with: enc)
                }
                enc.endEncoding()
            }
        }

        submissions &+= 1
        let submission = submissions
        if synchronous {
            ShaderCompiler.submit(buffer, synchronous: true)
            present(index: slotIndex, showsFront: showsFront)
        } else {
            inFlight = (buffer, slotIndex, showsFront)
            buffer.addCompletedHandler { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.submissions == submission, let pending = self.inFlight,
                              pending.index == slotIndex else { return }
                        self.inFlight = nil
                        self.present(index: slotIndex, showsFront: pending.showsFront)
                    }
                }
            }
            ShaderCompiler.submit(buffer, synchronous: false)
        }
        lastDrawn = stamp
    }

    /// Waits for any in-flight GPU work to finish before a snapshot or `cacheDisplay`.
    public func settle() {
        guard let pending = inFlight else { return }
        inFlight = nil
        pending.buffer.waitUntilCompleted()
        present(index: pending.index, showsFront: pending.showsFront)
    }

    private func present(index: Int, showsFront: Bool) {
        guard backOutputs.indices.contains(index), frontOutputs.indices.contains(index) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backLayer.contents = backOutputs[index].surface
        if showsFront {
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
        draw(size: size, scale: scale, orientation: orientation, finish: finish, showsDynamicIsland: showsDynamicIsland, synchronous: true)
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
        let yawRad = Float(projection.orientation.yaw * .pi / 180.0)
        let pitchRad = Float(projection.orientation.pitch * .pi / 180.0)

        // Subtle shadow shift & spread responding to 3D tilt angle.
        let bodyHalfW = Float(PhoneFrameMetrics.bodyWidth * 0.5) * s * max(abs(cos(yawRad)), 0.28)
        let bodyHalfH = Float(PhoneFrameMetrics.bodyHeight * 0.5) * s * max(abs(cos(pitchRad)), 0.28)
        let shadowOffsetX = -sin(yawRad) * 14.0 * s
        let shadowOffsetY = (-6.5 + sin(pitchRad) * 10.0) * s
        let shadowBlur = (isDark ? 24.0 : 18.0) * s + Float(projection.orientation.tiltAmount) * 8.0 * s
        let shadowOpacity: Float = isDark ? 0.44 : 0.19

        return PhoneFrameRendering.Uniforms(
            model: projection.metalModelMatrix,
            normalMatrix: projection.metalNormalMatrix,
            viewProjection: projection.metalViewProjection,
            camera: SIMD4(projection.metalCameraPosition, s),
            finish: SIMD4(isDark ? 1.0 : 0.0, projection.orientation.tiltAmount, shadowOpacity, 0.0),
            stage: SIMD4(Float(projection.stageSize.width), Float(projection.stageSize.height), bodyHalfW, bodyHalfH),
            shadowParams: SIMD4(shadowOffsetX, shadowOffsetY, Float(PhoneFrameMetrics.bodyCornerRadius) * s, shadowBlur)
        )
    }

    private func resize(width: Int, height: Int) -> Bool {
        if pixels == (width, height), backOutputs.count == SurfaceRing.count, frontOutputs.count == SurfaceRing.count { return true }
        let device = rendering.compiler.device
        var newBack: [SurfaceRing.Output] = []
        var newFront: [SurfaceRing.Output] = []
        for _ in 0..<SurfaceRing.count {
            guard let b = ShaderCompiler.makeOutput(width: width, height: height, device: device),
                  let f = ShaderCompiler.makeOutput(width: width, height: height, device: device) else {
                return false
            }
            newBack.append(b)
            newFront.append(f)
        }
        let colorDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        colorDesc.textureType = .type2DMultisample
        colorDesc.sampleCount = PhoneFrameRendering.samples
        colorDesc.usage = .renderTarget
        colorDesc.storageMode = .private

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        depthDesc.textureType = .type2DMultisample
        depthDesc.sampleCount = PhoneFrameRendering.samples
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .private

        guard let colorTex = device.makeTexture(descriptor: colorDesc),
              let depthTex = device.makeTexture(descriptor: depthDesc) else {
            return false
        }
        settle()
        backOutputs = newBack
        frontOutputs = newFront
        ringTurn = 0
        msaaColor = colorTex
        msaaDepth = depthTex
        pixels = (width, height)
        lastDrawn = nil
        return true
    }
}
