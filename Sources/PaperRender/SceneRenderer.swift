import CoreVideo
import Foundation
import IOSurface
import Metal
import PaperEngine
import PaperModel
import QuartzCore
import Synchronization
import simd

/// What draws scene views: the pipeline, the shapes as the GPU holds them, and the looks
/// of the surroundings. One for the device, made the first time a scene is drawn.
///
/// A scene is drawn with depth and four samples a pixel into a picture of light (16-bit
/// floats, so what is brighter than white stays brighter): every object with one
/// physically based material (color, metalness, roughness, and light of its own), lit by
/// a directional light, by local lights, by its surroundings, which are a function of direction rather than a picture,
/// so nothing is shipped or loaded for them and a mirror shows them as sharp as the view
/// is large, and by up to four of its own glowing objects. A last pass spills the
/// brightest light round itself (bloom) and tones it into the picture shown.
final class SceneRendering {
    /// nil where there is no GPU, or the pipeline could not be made: scene views are then
    /// ordinary views.
    static let shared: SceneRendering? = ShaderCompiler.shared.flatMap { SceneRendering(compiler: $0) }

    // The iOS simulator cannot resolve multisampled Depth32Float. Render
    // directly to the postprocessing inputs there, including for lens blur.
    #if targetEnvironment(simulator)
    static let samples = 1
    #else
    static let samples = 4
    #endif
    /// What a scene is drawn into before it is toned: light, which can be brighter than white.
    static let lightFormat = MTLPixelFormat.rgba16Float
    /// The most glowing objects that light the others.
    static let mostGlows = 4

    let compiler: ShaderCompiler
    let pipeline: MTLRenderPipelineState
    let detailOpaque: MTLRenderPipelineState
    let detailTraced: MTLRenderPipelineState?
    /// The same for what is drawn over what is behind it: clear and soft things.
    let blended: MTLRenderPipelineState
    let tracedBlended: MTLRenderPipelineState?
    let reflections: MTLRenderPipelineState?
    /// Interactive with temporal sampling of local area shadows.
    let interactive, interactiveBlended: MTLRenderPipelineState?
    let finishTraced, finishBlended: MTLRenderPipelineState?
    /// Depth is tested but not written for what is drawn over what is behind it.
    let depthKept: MTLDepthStencilState
    /// Emitters: many copies in one draw, lit as other things are but without rays.
    let particles: MTLRenderPipelineState
    let particlesBlended: MTLRenderPipelineState
    /// Clouds: rays marched through their boxes, blended over what is behind.
    let clouds: MTLRenderPipelineState
    let ocean: MTLRenderPipelineState
    let spray: MTLRenderPipelineState
    let precipitation: MTLRenderPipelineState
    private(set) lazy var motion = try? compiler.device.makeComputePipelineState(function: Self.function("scene_motion", in: library))
    let cutout, cutoutCopies, cutoutBlended, cutoutCopiesBlended: MTLRenderPipelineState
    let shadow, shadowCopies, shadowSolid: MTLRenderPipelineState
    let emptyDepth: MTLTexture
    /// Only allocate and bake the ripple and foam tile for scenes with water.
    private(set) lazy var oceanDetail = try? SceneOcean.makeDetail(library: library, compiler: compiler)
    /// The noise clouds are worn by: 64 by 64 by 64, made once on the GPU, wrapping round.
    let cloudNoise: MTLTexture
    static let cloudNoiseSize = 64
    /// Reads the noise between its texels and round its edges.
    let noiseSampler: MTLSamplerState
    /// The passes after a scene is drawn: the brightest light picked out at a quarter of the
    /// size, blurred along one direction, and everything toned into the picture shown.
    let focus: MTLRenderPipelineState
    let bright: MTLRenderPipelineState
    let blur: MTLRenderPipelineState
    let average: MTLRenderPipelineState
    let tone: MTLRenderPipelineState
    // Keep pipeline creation and all diagnostic branches out of normal shaders.
    private enum Inspection { case mesh, copies, traced, display, coverage, coverageCopies }
    private let makeInspection: (Inspection) throws -> MTLRenderPipelineState
    private(set) lazy var debugMesh = try? makeInspection(.mesh)
    private(set) lazy var debugCopies = try? makeInspection(.copies)
    private(set) lazy var debugTraced = try? makeInspection(.traced)
    private(set) lazy var debugCoverage = try? makeInspection(.coverage)
    private(set) lazy var debugCoverageCopies = try? makeInspection(.coverageCopies)
    private(set) lazy var debugDisplay = try? makeInspection(.display)
    /// Reads a picture of light between its pixels, and nothing past its edges.
    let clampedSampler: MTLSamplerState
    /// The same with rays: shadows, what a shiny thing mirrors of the others, and the
    /// shade where things meet. nil on a GPU that traces no rays (the iOS Simulator's),
    /// where a scene is drawn without them.
    let traced: MTLRenderPipelineState?
    let depth: MTLDepthStencilState
    /// Depth is neither tested nor written for a cloud: its march stops at the solid things'
    /// depth itself, so it is drawn from its box's far faces, wherever the eye is.
    let depthIgnored: MTLDepthStencilState
    let sampler: MTLSamplerState
    /// What an object with no picture of its own is given to read: white.
    let white: MTLTexture
    /// One pixel of no light, read where there is no glow: one for every scene view.
    let dark: MTLTexture
    static let reliefCells = 192
    private(set) lazy var reliefGrid = SceneGeometry(SceneMesh.plane(divisions: SceneRendering.reliefCells), device: compiler.device)
    private(set) lazy var rock = SceneGeometry(SceneMesh.reliefSphere(), device: compiler.device)
    private var shapes: [SceneObject.Shape: SceneGeometry] = [:]
    /// What reads model files, for every renderer: a file is read once however many
    /// views, screens and windows show it.
    private(set) lazy var models = SceneModels(device: compiler.device)
    /// Materials' maps, read once for every renderer.
    var textures: SceneTextures { compiler.textures }
    /// HDRIs, read and blurred once for every renderer.
    private(set) lazy var environments = SceneEnvironments(compiler: compiler, library: library)
    /// The surroundings drawn behind everything (`backdrop`).
    let backdrop: MTLRenderPipelineState
    /// Reads an HDRI: round and round across, stopping at the poles.
    let aroundSampler: MTLSamplerState
    let library: MTLLibrary

    init?(compiler: ShaderCompiler) {
        self.compiler = compiler
        let device = compiler.device
        let library: MTLLibrary
        do {
            library = try SceneRendering.library(device: device)
        } catch {
            assertionFailure("The scene shaders are not in PaperRender's bundle: \(error)")
            return nil
        }
        func make(traced: Bool, blending: Bool = false, vertex: String = "scene_vertex", fragment: String? = "scene_fragment", depthOnly: Bool = false, detail: Bool = false, interactive: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try SceneRendering.function(vertex, in: library)
            // With rays only the fragment shader differs (Shaders/SceneTraced.metal).
            if let fragment {
                let name = traced ? fragment + "_traced" : fragment
                if name == "scene_fragment" || name == "scene_fragment_finish_traced" {
                    // Keep the common opaque path free of procedural material code.
                    let constants = MTLFunctionConstantValues()
                    var enabled = detail || blending || vertex == "particle_vertex"
                    constants.setConstantValue(&enabled, type: .bool, index: 0)
                    if name == "scene_fragment_finish_traced" {
                        var moving = interactive
                        constants.setConstantValue(&moving, type: .bool, index: 1)
                    }
                    descriptor.fragmentFunction = try library.makeFunction(name: name, constantValues: constants)
                } else {
                    descriptor.fragmentFunction = try SceneRendering.function(name, in: library)
                }
            }
            if !depthOnly { descriptor.colorAttachments[0].pixelFormat = SceneRendering.lightFormat }
            if blending {
                // Light times coverage over what is behind: premultiplied.
                let color = descriptor.colorAttachments[0]!
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.rasterSampleCount = depthOnly ? 1 : SceneRendering.samples
            // Weather, water and spray generate vertices from IDs. A mesh
            // descriptor would require an unbound vertex buffer on empty scenes.
            if vertex == "scene_vertex" || vertex == "particle_vertex" || vertex == "solid_shadow_vertex" {
                let layout = MTLVertexDescriptor()
                layout.attributes[0].format = .float3
                layout.attributes[0].offset = 0
                layout.attributes[1].format = .float3
                layout.attributes[1].offset = 12
                layout.attributes[2].format = .float2
                layout.attributes[2].offset = 24
                layout.layouts[0].stride = SceneGeometry.stride
                descriptor.vertexDescriptor = layout
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        func post(_ function: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try SceneRendering.function("post_vertex", in: library)
            descriptor.fragmentFunction = try SceneRendering.function(function, in: library)
            descriptor.colorAttachments[0].pixelFormat = format
            if function == "post_average", let color = descriptor.colorAttachments[0] {
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .blendAlpha
                color.sourceAlphaBlendFactor = .blendAlpha
                color.destinationRGBBlendFactor = .oneMinusBlendAlpha
                color.destinationAlphaBlendFactor = .oneMinusBlendAlpha
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        makeInspection = { pass in
            switch pass {
            case .mesh: try make(traced: false, fragment: "scene_debug")
            case .copies: try make(traced: false, vertex: "particle_vertex", fragment: "scene_debug")
            case .traced: try make(traced: true, fragment: "scene_debug")
            case .coverage: try make(traced: false, blending: true, fragment: "scene_debug")
            case .coverageCopies: try make(traced: false, blending: true, vertex: "particle_vertex", fragment: "scene_debug")
            case .display: try post("post_debug", .bgra8Unorm)
            }
        }
        do {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try SceneRendering.function("scene_backdrop_vertex", in: library)
            descriptor.fragmentFunction = try SceneRendering.function("scene_backdrop", in: library)
            descriptor.colorAttachments[0].pixelFormat = SceneRendering.lightFormat
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.rasterSampleCount = SceneRendering.samples
            backdrop = try device.makeRenderPipelineState(descriptor: descriptor)
            guard let fallback = SceneShadows.texture(device: device, size: 1) else { return nil }
            emptyDepth = fallback
            cutout = try make(traced: false, fragment: "scene_fragment_cutout")
            cutoutCopies = try make(traced: false, vertex: "particle_vertex", fragment: "scene_fragment_cutout")
            cutoutBlended = try make(traced: false, blending: true, fragment: "scene_fragment_cutout")
            cutoutCopiesBlended = try make(traced: false, blending: true, vertex: "particle_vertex", fragment: "scene_fragment_cutout")
            shadowSolid = try make(traced: false, vertex: "solid_shadow_vertex", fragment: nil, depthOnly: true)
            shadow = try make(traced: false, fragment: "shadow_fragment", depthOnly: true)
            shadowCopies = try make(traced: false, vertex: "particle_vertex", fragment: "shadow_fragment", depthOnly: true)
            pipeline = try make(traced: false)
            detailOpaque = try make(traced: false, detail: true)
            blended = try make(traced: false, blending: true)
            particles = try make(traced: false, vertex: "particle_vertex")
            particlesBlended = try make(traced: false, blending: true, vertex: "particle_vertex")
            ocean = try make(traced: false, vertex: "ocean_vertex", fragment: "ocean_fragment")
            spray = try make(traced: false, blending: true, vertex: "spray_vertex", fragment: "spray_fragment")
            precipitation = try make(traced: false, blending: true, vertex: "weather_vertex", fragment: "weather_fragment")
            clouds = try make(traced: false, blending: true, fragment: "cloud_fragment")
            guard let noise = try SceneRendering.makeCloudNoise(library: library, compiler: compiler) else { return nil }
            cloudNoise = noise
            focus = try post("post_focus", SceneRendering.lightFormat)
            bright = try post("post_bright", SceneRendering.lightFormat)
            blur = try post("post_blur", SceneRendering.lightFormat)
            average = try post("post_average", SceneRendering.lightFormat)
            tone = try post("post_tone", .bgra8Unorm)
        } catch {
            assertionFailure("The scene pipelines could not be made: \(error)")
            return nil
        }
        var withRays: (MTLRenderPipelineState, MTLRenderPipelineState)?
        var withFinish: (MTLRenderPipelineState, MTLRenderPipelineState)?
        do {
            // `TANGO_NO_RAY_TRACING=1` draws every scene without rays, as a GPU without them
            // does: what the web player draws, so its pictures can be compared (Web/SCENES.md).
            let raysOff = ProcessInfo.processInfo.environment["TANGO_NO_RAY_TRACING"] == "1"
            if device.supportsRaytracing, !raysOff {
                withRays = (try make(traced: true), try make(traced: true, blending: true))
                withFinish = (try make(traced: true, fragment: "scene_fragment_finish"),
                              try make(traced: true, blending: true, fragment: "scene_fragment_finish"))
            }
        } catch {
            assertionFailure("The scene pipelines with rays could not be made: \(error)")
        }
        detailTraced = withFinish == nil ? nil : try? make(traced: true, fragment: "scene_fragment_finish", detail: true)
        interactiveBlended = withFinish == nil ? nil : try? make(traced: true, blending: true, fragment: "scene_fragment_finish", interactive: true)
        interactive = withFinish == nil ? nil : try? make(traced: true, fragment: "scene_fragment_finish", interactive: true)
        reflections = withRays == nil ? nil : try? make(traced: true, fragment: "scene_fragment_reflections")
        traced = withRays?.0
        tracedBlended = withRays?.1
        finishTraced = withFinish?.0
        finishBlended = withFinish?.1
        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .less
        depthDescriptor.isDepthWriteEnabled = true
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.maxAnisotropy = 8
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.mipFilter = .linear
        samplerDescriptor.sAddressMode = .repeat
        samplerDescriptor.tAddressMode = .repeat
        let clampedDescriptor = MTLSamplerDescriptor()
        clampedDescriptor.minFilter = .linear
        clampedDescriptor.magFilter = .linear
        clampedDescriptor.sAddressMode = .clampToZero
        clampedDescriptor.tAddressMode = .clampToZero
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let noiseDescriptor = MTLSamplerDescriptor()
        noiseDescriptor.minFilter = .linear
        noiseDescriptor.magFilter = .linear
        noiseDescriptor.sAddressMode = .repeat
        noiseDescriptor.tAddressMode = .repeat
        noiseDescriptor.rAddressMode = .repeat
        let aroundDescriptor = MTLSamplerDescriptor()
        aroundDescriptor.minFilter = .linear
        aroundDescriptor.magFilter = .linear
        aroundDescriptor.mipFilter = .linear
        aroundDescriptor.sAddressMode = .repeat
        aroundDescriptor.tAddressMode = .clampToEdge
        let keptDescriptor = MTLDepthStencilDescriptor()
        keptDescriptor.depthCompareFunction = .less
        keptDescriptor.isDepthWriteEnabled = false
        let ignoredDescriptor = MTLDepthStencilDescriptor()
        ignoredDescriptor.depthCompareFunction = .always
        ignoredDescriptor.isDepthWriteEnabled = false
        guard let depth = device.makeDepthStencilState(descriptor: depthDescriptor),
              let depthKept = device.makeDepthStencilState(descriptor: keptDescriptor),
              let depthIgnored = device.makeDepthStencilState(descriptor: ignoredDescriptor),
              let sampler = device.makeSamplerState(descriptor: samplerDescriptor),
              let clampedSampler = device.makeSamplerState(descriptor: clampedDescriptor),
              let noiseSampler = device.makeSamplerState(descriptor: noiseDescriptor),
              let aroundSampler = device.makeSamplerState(descriptor: aroundDescriptor),
              let white = device.makeTexture(descriptor: textureDescriptor),
              let dark = SceneSurface.black(device: device) else { return nil }
        var pixel: [UInt8] = [255, 255, 255, 255]
        white.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 4)
        self.depth = depth
        self.depthKept = depthKept
        self.depthIgnored = depthIgnored
        self.sampler = sampler
        self.clampedSampler = clampedSampler
        self.noiseSampler = noiseSampler
        self.aroundSampler = aroundSampler
        self.library = library
        self.white = white
        self.dark = dark
    }

    /// Makes the noise clouds are worn by, on the GPU, once: the same texture every time.
    /// Nothing waits for it: every scene is drawn on the same queue after it and the
    /// texture's hazards are tracked, so the first cloud reads it finished, and a frame that
    /// waits for its own drawing (a snapshot) has waited for the noise too.
    private static func makeCloudNoise(library: MTLLibrary, compiler: ShaderCompiler) throws -> MTLTexture? {
        let device = compiler.device
        guard let function = library.makeFunction(name: "cloud_noise") else { return nil }
        let pipeline = try device.makeComputePipelineState(function: function)
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba8Unorm
        descriptor.width = cloudNoiseSize
        descriptor.height = cloudNoiseSize
        descriptor.depth = cloudNoiseSize
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        descriptor.hazardTrackingMode = .tracked
        guard let texture = device.makeTexture(descriptor: descriptor),
              let buffer = compiler.queue.makeCommandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        let group = MTLSize(width: 4, height: 4, depth: 4)
        let groups = MTLSize(width: cloudNoiseSize / 4, height: cloudNoiseSize / 4, depth: cloudNoiseSize / 4)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: group)
        encoder.endEncoding()
        buffer.label = "Cloud noise"
        buffer.commit()
        return texture
    }

    /// A shape made in code, as the GPU holds it; made once.
    func geometry(for shape: SceneObject.Shape) -> SceneGeometry? {
        if let known = shapes[shape] { return known }
        guard let mesh = SceneMesh.shape(shape), let made = SceneGeometry(mesh, device: compiler.device) else { return nil }
        shapes[shape] = made
        return made
    }

    // MARK: Surroundings

    /// What stands round a scene: a sky that runs from the horizon to overhead, a ground,
    /// and up to three lamps, each a soft glow round a direction.
    struct Surroundings {
        var zenith: SIMD3<Float>, horizon: SIMD3<Float>, ground: SIMD3<Float>
        /// Direction, color and how tight the glow is (larger is smaller and sharper).
        var lamps: [(direction: SIMD3<Float>, color: SIMD3<Float>, tightness: Float)]

        var profile: Float = 0

        static func named(_ name: String) -> Surroundings {
            switch name.lowercased() {
            case "softbox":
                return Surroundings(
                    zenith: SIMD3(0.48, 0.56, 0.74), horizon: SIMD3(0.11, 0.13, 0.22), ground: SIMD3(0.07, 0.055, 0.09),
                    lamps: [
                        (SIMD3(-0.58, 0.78, 0.52), SIMD3(5.8, 5.5, 5.2), 18),
                        (SIMD3(0.83, 0.26, 0.36), SIMD3(2.8, 3.6, 5.3), 34),
                        (SIMD3(-0.04, 0.52, -0.85), SIMD3(6.4, 4.8, 3.9), 24),
                    ], profile: 1)
            case "alpenglow":
                return Surroundings(
                    zenith: SIMD3(0.085, 0.25, 0.53), horizon: SIMD3(1.2, 0.62, 0.34), ground: SIMD3(0.20, 0.095, 0.06),
                    lamps: [], profile: 2)
            case "daylight":
                return Surroundings(
                    zenith: SIMD3(0.22, 0.42, 0.9), horizon: SIMD3(0.75, 0.85, 1), ground: SIMD3(0.3, 0.28, 0.25),
                    lamps: [(SIMD3(0.4, 0.8, 0.4), SIMD3(10, 9.5, 8.5), 200)]
                )
            case "sunset":
                return Surroundings(
                    zenith: SIMD3(0.15, 0.2, 0.45), horizon: SIMD3(1, 0.5, 0.25), ground: SIMD3(0.12, 0.08, 0.08),
                    lamps: [(SIMD3(0.7, 0.12, 0.5), SIMD3(12, 6, 2.5), 120), (SIMD3(-0.6, 0.5, -0.4), SIMD3(0.5, 0.6, 1.2), 10)]
                )
            case "night":
                return Surroundings(
                    zenith: SIMD3(0.01, 0.015, 0.04), horizon: SIMD3(0.04, 0.05, 0.09), ground: SIMD3(0.01, 0.01, 0.015),
                    lamps: [(SIMD3(-0.4, 0.6, 0.5), SIMD3(1.2, 1.4, 2), 150), (SIMD3(0.8, 0.1, -0.3), SIMD3(1.5, 0.8, 0.3), 25)]
                )
            default:
                // A studio: a large soft light above and to the left, a fill and a rim.
                return Surroundings(
                    zenith: SIMD3(0.5, 0.5, 0.53), horizon: SIMD3(0.34, 0.34, 0.36), ground: SIMD3(0.14, 0.14, 0.15),
                    lamps: [
                        (SIMD3(-0.5, 0.7, 0.6), SIMD3(5, 5, 5), 30), (SIMD3(0.8, 0.2, 0.5), SIMD3(1.2, 1.2, 1.3), 12),
                        (SIMD3(0, 0.5, -1), SIMD3(2.5, 2.5, 2.5), 20),
                    ]
                )
            }
        }
    }

    // MARK: What the shader is given

    /// Must match `SceneUniforms` in `Shaders/SceneLighting.h`.
    struct SceneUniforms {
        var viewProjection = matrix_identity_float4x4
        var camera = SIMD4<Float>(repeating: 0)
        var lightDirection = SIMD4<Float>(repeating: 0)
        var lightColor = SIMD4<Float>(repeating: 0)
        var zenith = SIMD4<Float>(repeating: 0)
        var horizon = SIMD4<Float>(repeating: 0)
        var ground = SIMD4<Float>(repeating: 0)
        var lampDirection = (SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0))
        var lampColor = (SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0))
        /// x: exposure, y: 1 when rays are traced, z: how many glows light the scene.
        var settings = SIMD4<Float>(repeating: 0)
        /// Glowing objects that light the others: where (xyz) and how large (w), and their
        /// light (rgb).
        var glowPlace = (SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0))
        var glowColor = (SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 0))
        /// From the view's corners back into the scene: where the backdrop looks.
        var inverseViewProjection = matrix_identity_float4x4
        /// x: 1 when the surroundings are an HDRI, y: its turn round the vertical in
        /// radians, z: how brightly the surroundings light.
        var environment = SIMD4<Float>(0, 0, 1, 0)

        var fog = SIMD4<Float>.zero // linear color and density
        var sunlight = matrix_identity_float4x4
        var shadow = SIMD4<Float>.zero // span, shaft strength, resolved depth for clouds
        var weather: SIMD4<Float>
        var surfaceWeather: SIMD4<Float>
        var wind: SIMD4<Float>

        var clearBounds = SIMD4<Float>.zero // world center and radius of mask 2

        /// Gives the scene its glows: the brightest first, as many as the shader takes.
        mutating func setGlows(_ glows: [(place: SIMD3<Float>, size: Float, light: SIMD3<Float>)]) {
            let kept = glows.sorted { simd_reduce_max($0.light) * $0.size > simd_reduce_max($1.light) * $1.size }
                .prefix(SceneRendering.mostGlows)
            func at(_ index: Int) -> (SIMD4<Float>, SIMD4<Float>) {
                guard index < kept.count else { return (SIMD4(repeating: 0), SIMD4(repeating: 0)) }
                let glow = kept[kept.startIndex + index]
                return (SIMD4(glow.place, glow.size), SIMD4(glow.light, 0))
            }
            (glowPlace.0, glowColor.0) = at(0)
            (glowPlace.1, glowColor.1) = at(1)
            (glowPlace.2, glowColor.2) = at(2)
            (glowPlace.3, glowColor.3) = at(3)
            settings.z = Float(kept.count)
        }

        init(_ scene: SceneUse, aspect: Float) {
            viewProjection = SceneMath.projection(of: scene, aspect: aspect) * SceneMath.view(of: scene)
            let inverse = viewProjection.inverse
            if (0..<4).allSatisfy({ column in (0..<4).allSatisfy { inverse[column][$0].isFinite } }) { inverseViewProjection = inverse }
            let turn = scene.number("environmentRotation")
            environment = SIMD4(
                0, Float(turn.isFinite ? turn.truncatingRemainder(dividingBy: 360) : 0) * .pi / 180,
                SceneRendering.clamp(scene.number("environmentIntensity"), 0, 1000), 0
            )
            environment.w = SceneRendering.clamp(scene.number("fogStart"), 0, 2000)
            fog = SIMD4(SceneRendering.linear(scene.value("fogColor").colorValue), SceneRendering.clamp(scene.number("fogDensity"), 0, 100))
            func amount(_ id: String) -> Float { SceneRendering.clamp(scene.number(id), 0, 1) }
            weather = SIMD4(amount("rain"), amount("snow"), SceneRendering.clamp(scene.number("weatherTime"), -1e6, 1e6), 0)
            surfaceWeather = SIMD4(amount("wetness"), amount("snowCover"), SceneRendering.clamp(scene.number("mistHeight"), -2000, 2000),
                                   SceneRendering.clamp(scene.number("mistDensity"), 0, 100))
            wind = SIMD4(SceneRendering.clamp(scene.number("windX"), -100, 100), SceneRendering.clamp(scene.number("windZ"), -100, 100), 0, 0)
            let eye = SceneMath.cameraPosition(of: scene)
            camera = SIMD4(eye.x, eye.y, eye.z, 0) // w counts local lights
            let toLight = SceneMath.direction(yaw: scene.number("lightYaw"), pitch: scene.number("lightPitch"))
            lightDirection = SIMD4(toLight, SceneRendering.clamp(scene.number("lightSoftness"), 0, 1))
            let strength = SceneRendering.clamp(scene.number("lightIntensity"), 0, 1000)
            let tint = SceneRendering.linear(scene.value("lightColor").colorValue)
            // Interactive casts one shadow ray. Reflections uses only glossy and transmission rays.
            let budget: Float = switch scene.value("rayQuality").textValue {
            case "Interactive": 1
            case "Reflections": 2
            default: 0
            }
            lightColor = SIMD4(tint * strength, budget)
            let around = Surroundings.named(scene.value("environment").textValue)
            zenith = SIMD4(around.zenith, around.profile)
            horizon = SIMD4(around.horizon, 0)
            ground = SIMD4(around.ground, 0)
            func lamp(_ index: Int) -> (SIMD4<Float>, SIMD4<Float>) {
                guard index < around.lamps.count else { return (SIMD4(0, 1, 0, 1), SIMD4(repeating: 0)) }
                let lamp = around.lamps[index]
                return (SIMD4(simd_normalize(lamp.direction), lamp.tightness), SIMD4(lamp.color, 0))
            }
            (lampDirection.0, lampColor.0) = lamp(0)
            (lampDirection.1, lampColor.1) = lamp(1)
            (lampDirection.2, lampColor.2) = lamp(2)
            settings = SIMD4(SceneRendering.clamp(scene.number("exposure"), 0, 1000), 0, 0, 0)
        }
    }

    /// Must match `ParticleUniforms` in `Shaders/Scene.metal`.
    struct ParticleUniforms {
        var spread: SIMD4<Float>
        var velocity: SIMD4<Float>
        /// Size, its range, stretch, sway.
        var look: SIMD4<Float>
        /// Time, seed, placement and whether to stand a plane upright.
        var timing: SIMD4<Float>
        /// From the particle's mesh to the particle (a model's fitting and its parts' own
        /// places; nothing for a shape), and the same for its normals: applied before a
        /// copy is sized, turned and placed, so the emitter's box is the object's alone.
        var part = matrix_identity_float4x4
        var partNormal = matrix_identity_float4x4

        init(_ object: SceneObject) {
            func number(_ input: String, _ low: Float, _ high: Float) -> Float { SceneRendering.clamp(object.number(input), low, high) }
            spread = SIMD4(number("spreadX", 0, 1e4), number("spreadY", 0, 1e4), number("spreadZ", 0, 1e4), 0)
            velocity = SIMD4(number("velocityX", -1e4, 1e4), number("velocityY", -1e4, 1e4), number("velocityZ", -1e4, 1e4), 0)
            look = SIMD4(number("size", 0, 1e3), number("sizeRange", 0, 1), number("stretch", 0, 1e3), number("sway", 0, 1e3))
            // Time is kept to a range a float wraps well within; the seed is a whole number.
            let time = object.number("time")
            let placement = object.value("placement").textValue.lowercased()
            let mode: Float = placement == "billboard" ? 2 : placement == "surface" ? 1 : 0
            timing = SIMD4(Float(time.isFinite ? time.truncatingRemainder(dividingBy: 100_000) : 0), Float(object.number("seed").whole & 0xFFFF), mode, object.modelName == nil && SceneObject.Shape(named: object.value("particle").textValue) == .plane ? 1 : 0)
        }

        /// How many copies an emitter draws.
        static func count(of object: SceneObject) -> Int {
            min(max(object.number("count").whole, 0), SceneObject.mostParticles)
        }
    }

    /// Must match `ObjectUniforms` in `Shaders/Scene.metal`.
    struct ObjectUniforms {
        var model: simd_float4x4
        /// Takes normals from the object's space to the scene's.
        var normal: simd_float4x4
        /// Linear red, green, blue.
        var color: SIMD4<Float>
        /// x: metalness, y: roughness.
        var material: SIMD4<Float>
        /// Its own light, linear red, green, blue, already times its strength.
        var emission = SIMD4<Float>(repeating: 0)
        /// x: index of refraction, y: softness, z: a cloud's seed.
        var surface = SIMD4<Float>(1.45, 0, 0, 0)
        /// A cloud's density, coverage, fluffiness and drift.
        var volume = SIMD4<Float>(repeating: 0)
        /// x: 1 with a normal map, y: 1 with an ARM map, z: normal strength, w: 1 when the ARM map gives the roughness, + 2 the metalness.
        var maps = SIMD4<Float>(0, 0, 1, 0)

        var finish = SIMD4<Float>.zero // clearcoat, coat roughness, sheen, anisotropy
        var detail = SIMD4<Float>.zero // alpha threshold, relief, grid spacing
        var uv = SIMD4<Float>(1, 1, 0, 0) // repeats, then offsets in tiles

        var grain = SIMD4<Float>.zero // finish, scale, box edges, scattering strength
        var wear = SIMD4<Float>.zero // scratches, fingerprints, edge wear, optical thickness
        var scatter = SIMD4<Float>.zero // linear color
        var frosted: Bool { grain.x == 2 && material.w > 0.001 }
        var detailed: Bool { grain.y > 0 || grain.w > 0 || detail.w == 1 }

        /// Match the glossy threshold in Scene.metal. A roughness from ARM varies per pixel.
        var mayReflect: Bool { material.y < 0.32 || material.w > 0 || maps.w == 1 || maps.w == 3 }

        /// Whether it hides what is behind it wholly: it is drawn first, and rays stop at it.
        var isSolid: Bool { material.z >= 0.999 && material.w <= 0.001 && surface.y <= 0.001 }
    }

    static func clamp(_ value: Double, _ low: Float, _ high: Float) -> Float {
        guard value.isFinite else { return low }
        return min(max(Float(value), low), high)
    }

    /// A stored color (sRGB) as the light it stands for.
    static func linear(_ color: ColorValue) -> SIMD3<Float> {
        func channel(_ value: Double) -> Float {
            let value = clamp(value, 0, 1)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return SIMD3(channel(color.red), channel(color.green), channel(color.blue))
    }

    // MARK: The shaders

    /// The scene's shaders, compiled when Tango is built: `Shaders/Scene.metal` (the scene
    /// pass), `SceneTraced.metal` (its fragment shader with rays) and `ScenePost.metal`
    /// (bloom and toning), which SwiftPM and Xcode both compile into this target's
    /// `default.metallib`. A mistake in one fails the build, not the first scene drawn, and
    /// nothing is compiled from source at run time. The structs there must match
    /// `SceneUniforms`, `ParticleUniforms`, `ObjectUniforms` and `TracedInstance` here.
    static func library(device: MTLDevice) throws -> MTLLibrary {
        try device.makeDefaultLibrary(bundle: Bundle.module)
    }

    /// Every function the pipelines are made from; each must be in the library.
    static let functions = [
        "scene_fragment_cutout", "shadow_fragment", "solid_shadow_vertex", "scene_vertex", "particle_vertex", "scene_fragment", "scene_fragment_traced", "scene_fragment_finish_traced", "scene_fragment_reflections_traced", "cloud_fragment", "cloud_noise",
        "scene_backdrop_vertex", "scene_backdrop", "environment_prefilter",
        "scene_debug", "scene_debug_traced", "post_debug",
        "ocean_detail", "ocean_vertex", "ocean_fragment", "spray_vertex", "spray_fragment",
        "weather_vertex", "weather_fragment", "scene_motion", "post_vertex", "post_focus", "post_bright", "post_blur", "post_average", "post_tone",
    ]

    struct MissingFunction: Error, CustomStringConvertible {
        let name: String
        var description: String { "The scene library has no function \(name)" }
    }

    static func function(_ name: String, in library: MTLLibrary) throws -> MTLFunction {
        guard let function = library.makeFunction(name: name) else { throw MissingFunction(name: name) }
        return function
    }
}

/// A mesh as the GPU holds it: points with their normals and picture coordinates, and the
/// triangles between them.
nonisolated final class SceneGeometry {
    /// Three numbers of position, three of normal, two of picture coordinates.
    nonisolated static let stride = 32

    let vertices: MTLBuffer
    let indices: MTLBuffer
    let indexCount: Int
    /// Which geometry this is, never given to another: an object's identity can be, once
    /// it is let go (a model read again), and the structure rays are sent through must not
    /// be kept for a new geometry that happens to sit where an old one did.
    let id: UInt64
    nonisolated private static let made = Atomic<UInt64>(0)
    @MainActor private var built: MTLAccelerationStructure?

    /// The triangles as rays find them, built the first time a scene with them is traced.
    @MainActor func structure(on queue: MTLCommandQueue) -> MTLAccelerationStructure? {
        if let built { return built }
        let triangles = MTLAccelerationStructureTriangleGeometryDescriptor()
        triangles.vertexBuffer = vertices
        triangles.vertexStride = SceneGeometry.stride
        triangles.vertexFormat = .float3
        triangles.indexBuffer = indices
        triangles.indexType = .uint32
        triangles.triangleCount = indexCount / 3
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.geometryDescriptors = [triangles]
        built = SceneGeometry.build(descriptor, on: queue)
        return built
    }

    static func build(_ descriptor: MTLAccelerationStructureDescriptor, on queue: MTLCommandQueue) -> MTLAccelerationStructure? {
        guard let buffer = queue.makeCommandBuffer() else { return nil }
        var scratch: MTLBuffer?
        let structure = build(descriptor, into: buffer, scratch: &scratch)
        buffer.commit()
        return structure
    }

    /// Encodes the building of a structure into `buffer`, ahead of whatever is encoded
    /// after it. `scratch` is kept by the caller and grown when too small: it is the GPU's
    /// alone, so Metal orders its use from one frame to the next.
    static func build(_ descriptor: MTLAccelerationStructureDescriptor, into buffer: MTLCommandBuffer, scratch: inout MTLBuffer?) -> MTLAccelerationStructure? {
        let device = buffer.device
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        let needed = max(sizes.buildScratchBufferSize, 16)
        if (scratch?.length ?? 0) < needed { scratch = device.makeBuffer(length: needed, options: .storageModePrivate) }
        guard sizes.accelerationStructureSize > 0, let scratch,
              let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
              let encoder = buffer.makeAccelerationStructureCommandEncoder() else { return nil }
        encoder.build(accelerationStructure: structure, descriptor: descriptor, scratchBuffer: scratch, scratchBufferOffset: 0)
        encoder.endEncoding()
        return structure
    }

    private let center: SIMD4<Float>
    private let extent: SIMD3<Float>

    /// Enclose the transformed mesh even with negative scale and shear.
    func worldBounds(_ model: simd_float4x4) -> (low: SIMD3<Float>, high: SIMD3<Float>) {
        let middle = model * center
        let radius = abs(model[0]) * extent.x + abs(model[1]) * extent.y + abs(model[2]) * extent.z
        let low = middle - radius, high = middle + radius
        return (SIMD3(low.x, low.y, low.z), SIMD3(high.x, high.y, high.z))
    }

    /// Project a conservative box into Metal clip space. Keep near-plane
    /// intersections, including boxes that contain the eye, without dividing by w.
    func outside(_ clip: simd_float4x4) -> Bool {
        let middle = clip * center
        let radius = abs(clip[0]) * extent.x + abs(clip[1]) * extent.y + abs(clip[2]) * extent.z
        let limit = middle.w + radius.w
        let margin = 1e-5 * max(1, abs(middle.w) + radius.w)
        return abs(middle.x) - radius.x > limit + margin || abs(middle.y) - radius.y > limit + margin
            || middle.z + radius.z < -margin || middle.z - radius.z > limit + margin
    }

    nonisolated init?(_ mesh: SceneMesh, device: MTLDevice) {
        guard mesh.isSound, !mesh.indices.isEmpty, let bounds = mesh.bounds else { return nil }
        center = SIMD4(bounds.low * 0.5 + bounds.high * 0.5, 1)
        extent = bounds.high * 0.5 - bounds.low * 0.5
        guard let vertices = device.makeBuffer(length: mesh.positions.count * Self.stride, options: .storageModeShared),
              let indices = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride)
        else { return nil }
        let packed = vertices.contents().bindMemory(to: Float.self, capacity: mesh.positions.count * 8)
        for index in mesh.positions.indices {
            let position = mesh.positions[index], normal = mesh.normals[index], uv = mesh.uvs[index]
            let start = index * 8
            packed[start] = position.x
            packed[start + 1] = position.y
            packed[start + 2] = position.z
            packed[start + 3] = normal.x
            packed[start + 4] = normal.y
            packed[start + 5] = normal.z
            packed[start + 6] = uv.x
            packed[start + 7] = uv.y
        }
        self.vertices = vertices
        self.indices = indices
        indexCount = mesh.indices.count
        id = SceneGeometry.made.add(1, ordering: .relaxed).newValue
    }
}

/// One thing to draw: a mesh, where it stands in its object, and what it is made of. A
/// shape is one part; a model file has one for each mesh in it.
nonisolated struct ScenePart {
    var geometry: SceneGeometry
    /// From the mesh's space to the object's.
    var transform = matrix_identity_float4x4
    var track: SceneTrack?
    /// What the file says the part is made of; nil for a shape, which has only the object's.
    var color: SIMD3<Float>?
    var metalness: Float?
    var roughness: Float?
    var picture: MTLTexture?
    /// Its normal map, and its ambient occlusion, roughness and metalness (red, green, blue).
    var normalMap: MTLTexture?
    var armMap: MTLTexture?
    var emissionMap: MTLTexture?
    var heightMap: MTLTexture?
    var scatterMask: MTLTexture?
    /// Whether it has one face only (a plane), so that its back is seen too.
    var isOpen = false

    /// Each supplied map overrides just that channel of the imported material.
    @MainActor mutating func apply(_ material: SceneMaterialMaps) {
        if let base = material.baseColor {
            picture = base
            color = SIMD3(1, 1, 1)
        }
        normalMap = material.normal ?? normalMap
        armMap = material.arm ?? armMap
        emissionMap = material.emission ?? emissionMap
        heightMap = material.height ?? heightMap
        scatterMask = material.mask ?? scatterMask
    }
}

/// The picture of one scene view: what the view's layer shows under the views inside it.
final class SceneSurface {
    /// Shows the scene. Its contents are the last picture drawn.
    let display = CALayer()
    var latest: Any? { ring.latest }

    private let rendering: SceneRendering
    /// The results, drawn into in turn and shown once finished, as a shader view's are.
    private lazy var ring: SurfaceRing = {
        let ring = SurfaceRing(showingIn: display)
        ring.onFailure = { [weak self] in self?.invalidateFrame() }
        return ring
    }()

    private func invalidateFrame() {
        shown = nil
        sampleCount = 0
        needsRefinement = false
        history = nil
        resetPreview()
        rayBindings = nil
        built = nil
        shadows.invalidate()
    }

    /// Check after draining the ring. A failed draw leaves the previous
    /// surface visible, so display.contents alone cannot validate a capture.
    func hasPresented(_ mode: SceneDebugMode) -> Bool {
        shown?.debug == mode && display.contents != nil
    }

    /// The scene's light, four samples a pixel, and resolved to one.
    private var samples: MTLTexture?
    private var light: MTLTexture?
    private var depth: MTLTexture?
    /// Resolved solid depth for clouds and the lens pass.
    private var solidDepth: MTLTexture?
    private var focused: MTLTexture?
    /// Resolved opaque light, with mips for the glass blur. Only present while needed.
    private var behindGlass: MTLTexture?
    private var history: MTLTexture?
    private var sampleCount = 0
    private static let offsets: [SIMD2<Float>] = [.zero, [-0.375, 0.125], [0.125, 0.375], [0.375, -0.125], [-0.125, -0.375]]
    private(set) var needsRefinement = false
    private let shadows = SceneShadows()
    /// The glow: the brightest light at a quarter of the size and at an eighth, each with a
    /// second texture to blur through, and a black one standing in when there is no bloom.
    private var near: (MTLTexture, MTLTexture)?
    private var wide: (MTLTexture, MTLTexture)?
    /// Where the structure over the scene is built: kept from one build to the next.
    private var scratch: MTLBuffer?
    private var pixels = (width: 0, height: 0)
    /// The most pixels a point a scene is drawn with while rays are traced.
    static let tracedScale: CGFloat = 2
    /// The most pixels a scene is drawn with in all on a phone: every pixel holds four
    /// samples of light and of depth (48 bytes), and a view filling a large phone at 3x
    /// with another frame in flight would be much of what iOS lets the app have.
    #if os(iOS)
    static let mostPixels: CGFloat = 2048 * 2048
    #else
    static let mostPixels: CGFloat = .infinity
    #endif
    /// What the picture on show was drawn from, so the same scene is not drawn twice.
    private var shown: (scene: SceneUse, size: CGSize, scale: CGFloat, models: Int, temporal: Bool, debug: SceneDebugMode)?
    private(set) var debugUnavailableReason: String?
    private var diagnosticFrameRequested = false

    /// Bypass the idle cache once, without discarding valid temporal history.
    func requestDiagnosticFrame() { diagnosticFrameRequested = true }
    // Keep a failed allocation until this live preview ends or its configuration changes.
    private var previewRequest: (size: SIMD2<Int>, mode: String)?
    private(set) var preview: SceneTemporal?

    func updatePreview(size: SIMD2<Int>, mode: String, make: () -> SceneTemporal?) {
        guard previewRequest?.size != size || previewRequest?.mode != mode else { return }
        previewRequest = (size, mode)
        preview = nil
        preview = make()
    }

    func resetPreview() {
        previewRequest = nil
        preview = nil
    }
    private var outputSize = SIMD2<Int>.zero

    init(rendering: SceneRendering) {
        self.rendering = rendering
        display.anchorPoint = .zero
        display.contentsGravity = .resize
        display.masksToBounds = true
    }

    /// Geometry, inherited transforms and material uniforms are independent of
    /// camera and lighting settings. Ocean tessellation also depends on height.
    private struct Prepared {
        func onlyLightsChanged(_ next: [SceneObject]) -> Bool {
            guard objects.count == next.count else { return false }
            for i in objects.indices where objects[i] != next[i] {
                let old = objects[i], new = next[i]
                guard old.shape == .light, new.shape == .light, old.id == new.id else { return false }
            }
            return true
        }

        var space: SceneSpace
        var objects: [SceneObject] { space.objects }
        let stamp: Int
        let height: Int
        var items: [SceneItem] = []
        var surfaceCount = 0
        // Index of a single surface with no light spill for each reusable object.
        var slots: [Int] = []
        var oceans: [SceneOcean] = []
        var lights: [SceneLight] = []
        var glows: [(place: SIMD3<Float>, size: Float, light: SIMD3<Float>)] = []
    }

    private var cached: Prepared?

    private func prepare(_ scene: SceneUse, models: Int, height: Int,
                         maps: (SceneObject) -> SceneMaterialMaps?, parts: (SceneObject) -> [ScenePart]) -> Prepared {
        if let cached, cached.stamp == models, cached.height == height, cached.objects == scene.objects {
            return cached
        }
        let space = SceneSpace(scene, reusing: cached?.space)
        // Local lights have no surface or children. Moving one changes neither
        // the directional depth map nor any geometry or ray material bindings.
        if var previous = cached, previous.stamp == models, previous.height == height,
           previous.onlyLightsChanged(scene.objects) {
            previous.space = space
            previous.lights.removeAll(keepingCapacity: true)
            for light in scene.objects where light.shape == .light {
                guard let entry = space[light.id], entry.visible else { continue }
                if let source = SceneLight(light, parent: entry.parent) { previous.lights.append(source) }
                if previous.lights.count == SceneLight.limit { break }
            }
            cached = previous
            return previous
        }
        var result = Prepared(space: space, stamp: models, height: height)
        var emitters: [SceneItem] = [], clouds: [SceneItem] = []
        result.items.reserveCapacity(scene.objects.count)
        result.slots = Array(repeating: -1, count: scene.objects.count)
        for (index, object) in scene.objects.enumerated() where object.shape != .group {
            guard let entry = space[object.id], entry.visible else { continue }
            let placement = entry.world
            if object.shape == .light {
                if result.lights.count < SceneLight.limit, let light = SceneLight(object, parent: entry.parent) { result.lights.append(light) }
                continue
            }
            if object.shape == .ocean {
                if let water = SceneOcean(object, pixelsHigh: height, parent: entry.parent), rendering.oceanDetail != nil { result.oceans.append(water) }
                continue
            }
            // A moving child must follow its parent even if none of its own
            // inputs changed. Compare the complete fitted transform as well.
            if let old = cached, old.stamp == models, index < old.slots.count,
               old.slots[index] >= 0, old.objects[index] == object {
                let item = old.items[old.slots[index]]
                if item.uniforms.model == placement * item.part.transform {
                    result.slots[index] = result.items.count
                    result.items.append(item)
                    continue
                }
            }
            let strength = SceneRendering.clamp(object.number("emission"), 0, 1000)
            let drawnBefore = result.items.count
            let material = object.shape == .cloud ? nil : maps(object)
            let made: [ScenePart]
            let count = object.shape == .particles ? SceneRendering.ParticleUniforms.count(of: object) : 0
            if object.shape == .model || (object.shape == .particles && object.modelName != nil) {
                made = parts(object)
            } else if object.shape == .sphere, material?.height != nil, object.number("relief") != 0 {
                made = rendering.rock.map { [ScenePart(geometry: $0)] } ?? []
            } else if object.shape == .plane, material?.height != nil {
                made = rendering.reliefGrid.map { [ScenePart(geometry: $0, isOpen: true)] } ?? []
            } else if object.shape == .cloud {
                made = rendering.geometry(for: .box).map { [ScenePart(geometry: $0)] } ?? []
            } else if object.shape == .particles {
                let shape = SceneObject.Shape(named: object.value("particle").textValue).flatMap { SceneObject.Shape.particleShapes.contains($0) ? $0 : nil } ?? .sphere
                made = rendering.geometry(for: shape).map { [ScenePart(geometry: $0, isOpen: shape == .plane)] } ?? []
            } else {
                made = rendering.geometry(for: object.shape).map { [ScenePart(geometry: $0, isOpen: object.shape == .plane)] } ?? []
            }
            // A texture of its own covers it whole: its color is tinted by a stored Color.
            let textured = material?.baseColor != nil
            let finish = object.finish
            for var part in made {
                if let track = part.track { part.transform = track.pose(object, rest: part.transform) }
                if let material { part.apply(material) }
                // An emitter's copies are placed in the object's own space: a model's fitting
                // and its parts' places belong to each copy, not to the box they are spread in.
                let model = object.shape == .particles ? placement : placement * part.transform
                // What is set on the object wins over what a file says; a shape has only the object's.
                let color = object.values["color"].map { SceneRendering.linear($0.colorValue) }
                    ?? part.color ?? SceneRendering.linear(object.value("color").colorValue)
                // A map gives the roughness and metalness unless they are set on the object.
                let fromMap: Float = part.armMap == nil ? 0
                    : (object.isSet("roughness") ? 0 : 1) + (object.isSet("metalness") ? 0 : 2)
                let metalness = object.values["metalness"].map { SceneRendering.clamp($0.numberValue, 0, 1) }
                    ?? (finish == .standard ? part.metalness : nil) ?? SceneRendering.clamp(object.number("metalness"), 0, 1)
                let roughness = object.values["roughness"].map { SceneRendering.clamp($0.numberValue, 0, 1) }
                    ?? (finish == .standard ? part.roughness : nil) ?? SceneRendering.clamp(object.number("roughness"), 0, 1)
                // Its own light is in the color it is given, or in the color it is.
                let glow = (object.values["emissionColor"].map { SceneRendering.linear($0.colorValue) } ?? color) * strength
                let opacity = SceneRendering.clamp(object.number("opacity"), 0, 1)
                let transmission = SceneRendering.clamp(object.number("transmission"), 0, 1)
                var own = SceneRendering.ObjectUniforms(
                    model: model, normal: model.inverse.transpose,
                    color: SIMD4(color, 1), material: SIMD4(metalness, roughness, opacity, transmission), emission: SIMD4(glow, 0),
                    surface: SIMD4(SceneRendering.clamp(object.number("ior"), 1, 3), SceneRendering.clamp(object.number("softness"), 0, 1), 0, 0)
                )
                own.finish = SIMD4(
                    SceneRendering.clamp(object.number("clearcoat"), 0, 1),
                    SceneRendering.clamp(object.number("coatRoughness"), 0.045, 1),
                    SceneRendering.clamp(object.number("sheen"), 0, 1),
                    SceneRendering.clamp(object.number("anisotropy"), -0.95, 0.95)
                )
                if finish != .standard || object.isSet("surfaceGrain") || object.isSet("scratches") || object.isSet("fingerprints") || object.isSet("edgeWear") || object.isSet("subsurface") {
                    let style: Float = switch finish {
                    case .standard: 0
                    case .aluminum: 1
                    case .glass: 2
                    case .carbon: 3
                    }
                    func amount(_ name: String) -> Float { SceneRendering.clamp(object.number(name), 0, 1) }
                    own.wear = SIMD4(amount("scratches"), amount("fingerprints"), amount("edgeWear"),
                                     SceneRendering.clamp(object.number("thickness"), 0, 32))
                    let grain = amount("surfaceGrain")
                    let hasGrain = style != 0 || grain > 0 || own.wear.x + own.wear.y + own.wear.z > 0
                    let box = object.shape == .box || object.shape == .roundedBox || object.shape == .plane
                    own.grain = SIMD4(style, hasGrain ? SceneRendering.clamp(object.number("detailScale"), 0.01, 100) : 0,
                                      box ? 1 : 0, amount("subsurface"))
                    own.scatter = SIMD4(SceneRendering.linear(object.value("scatterColor").colorValue), grain)
                }
                own.maps = SIMD4(
                    part.normalMap == nil ? 0 : 1, part.armMap == nil ? 0 : 1,
                    SceneRendering.clamp(object.number("normalStrength"), 0, 10), fromMap
                )
                own.detail.x = SceneRendering.clamp(object.number("alphaCutoff"), 0, 1)
                if part.heightMap != nil {
                    own.detail.y = SceneRendering.clamp(object.number("relief"), -1e4, 1e4)
                    own.detail.z = 1 / Float(SceneRendering.reliefCells)
                    if object.shape == .sphere { own.detail.w = 1 }
                    if object.shape == .model {
                        // Relief is in fitted object units. Undo the file's fitting scale.
                        own.detail.w = 2
                        own.detail.y /= max(1e-6, simd_length(part.transform.columns.0))
                    }
                }
                own.uv = SIMD4(
                    SceneRendering.clamp(object.number("textureScale"), 0.001, 1000),
                    SceneRendering.clamp(object.number("textureScaleY"), 0.001, 1000),
                    SceneRendering.clamp(object.number("textureOffsetX"), -10000, 10000),
                    SceneRendering.clamp(object.number("textureOffsetY"), -10000, 10000)
                )
                // Nothing of it shows: nothing to draw.
                guard opacity > 0 else { continue }
                // A size of nothing has no inverse: there is nothing to draw of it either.
                guard (0..<4).allSatisfy({ column in (0..<4).allSatisfy { own.normal[column][$0].isFinite && own.model[column][$0].isFinite } }) else { continue }
                // A color set on the object replaces the file's, its picture included; a
                // texture's it tints.
                if object.values["color"] != nil, !textured { part.picture = nil }
                if object.shape == .particles {
                    var copies = SceneRendering.ParticleUniforms(object)
                    copies.part = part.transform
                    copies.partNormal = part.transform.inverse.transpose
                    let sound = (0..<4).allSatisfy { column in (0..<4).allSatisfy { copies.part[column][$0].isFinite && copies.partNormal[column][$0].isFinite } }
                    if count > 0, sound { emitters.append((part, own, copies, count, false)) }
                } else if object.shape == .cloud {
                    var own = own
                    own.surface.z = Float(object.number("seed").whole & 0xFFFF)
                    own.volume = SIMD4(
                        SceneRendering.clamp(object.number("density"), 0, 100), SceneRendering.clamp(object.number("coverage"), 0, 1),
                        SceneRendering.clamp(object.number("fluffiness"), 0, 1),
                        Float(object.number("drift").isFinite ? object.number("drift").truncatingRemainder(dividingBy: 10_000) : 0)
                    )
                    guard own.volume.x > 0 else { continue }
                    // Drawn with the clear things, whatever its opacity.
                    own.surface.y = max(own.surface.y, 1)
                    clouds.append((part, own, nil, 1, true))
                } else {
                    result.items.append((part, own, nil, 1, false))
                }
            }
            // A glowing object lights the others, as a ball of light as large as it is.
            let spill = SceneRendering.clamp(object.number("lightSpill"), 0, 10)
            if strength > 0, spill > 0, result.items.count > drawnBefore, let any = result.items.last, any.uniforms.emission != .zero {
                let middle = placement.columns.3
                let size = simd_reduce_max(SceneMath.size(of: object)) * simd_length(entry.parent[0]) * 0.5
                result.glows.append((SIMD3(middle.x, middle.y, middle.z), max(size, 0.01), SIMD3(any.uniforms.emission.x, any.uniforms.emission.y, any.uniforms.emission.z) * spill))
            } else if result.items.count == drawnBefore + 1 {
                result.slots[index] = drawnBefore
            }
        }
        // Cache the complete ordered draw list with the geometry. Camera-only
        // edits should not allocate and copy every object's uniform block.
        result.surfaceCount = result.items.count
        result.items.append(contentsOf: emitters)
        result.items.append(contentsOf: clouds)
        rayBindings = nil
        shadows.invalidate()
        cached = result
        return result
    }

    /// Draws the scene for a view of `size` points. `parts` gives what a model is made of;
    /// `models` changes when what it would give does.
    /// `synchronous` waits for the GPU to finish (see `ShaderCompiler.submit`).
    func draw(
        _ scene: SceneUse, size: CGSize, scale: CGFloat, models: Int = 0, synchronous: Bool = true,
        timing: GPUTimingSample? = nil, environment: SceneEnvironment? = nil, refine: Bool = false, temporal: Bool = false, moving: Bool = false,
        debugMode: SceneDebugMode = .normal,
        maps: (SceneObject) -> SceneMaterialMaps? = { _ in nil },
        parts: (SceneObject) -> [ScenePart] = { _ in [] }
    ) {
        // With rays every pixel costs a few dozen of them, so a traced scene is drawn with at
        // most two pixels a point and shown larger where the screen has three, or the
        // Canvas is zoomed in; four samples a pixel keep its edges clean.
        let traces = rendering.traced != nil && scene.value("rayTracing").boolValue
        let scale = min(max(scale.isFinite ? scale : 1, 0.25), traces ? SceneSurface.tracedScale : 8)
        let meshInspection = debugMode.inspectsMesh
        let temporal = temporal && !meshInspection && debugMode != .depth
        let accumulate = debugMode == .normal && refine && scene.value("refineStill").boolValue
        // Only a moving display link promises another pose. Never skip the
        // final pose, a readback, or a refinement after motion stops.
        let overlap = moving && !synchronous && !accumulate
        needsRefinement = false
        if overlap {
            guard ring.reservePreview() else { timing?.skippedScenes += 1; return }
        } else {
            ring.settle()
        }
        // A diagnostic refresh needs a fresh center sample. Do not mistake
        // the final jittered radiance of an already refined still for its center.
        let same = !diagnosticFrameRequested && (shown.map {
            $0.scene == scene && $0.size == size && $0.scale == scale && $0.models == models
                && $0.temporal == temporal && $0.debug == debugMode
        } ?? false)
        if same && (accumulate ? sampleCount == Self.offsets.count : sampleCount == 0) {
            timing?.cachedScenes += 1
            return
        }
        if diagnosticFrameRequested { diagnosticFrameRequested = false; history = nil }
        // Any subsequent early exit failed to submit this frame. Count it
        // even if a command was committed solely to finish building meshes.
        timing?.failedScenes += 1
        debugUnavailableReason = nil
        if !same || !accumulate { sampleCount = 0 }
        if !accumulate { history = nil }
        var width = (size.width * scale).rounded(.up), height = (size.height * scale).rounded(.up)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1 else {
            // A frame still in flight must not come back on screen after this.
            ring.settle()
            display.contents = nil
            shown = nil
            resetPreview()
            return
        }
        width = min(width, ShaderSurface.limit)
        height = min(height, ShaderSurface.limit)
        if width * height > SceneSurface.mostPixels {
            let down = (SceneSurface.mostPixels / (width * height)).squareRoot()
            width = max((width * down).rounded(.down), 1)
            height = max((height * down).rounded(.down), 1)
        }
        let target = SIMD2(Int(width), Int(height))
        let mode = scene.value("temporal").textValue
        if temporal && !synchronous && scene.value("backdrop").boolValue {
            updatePreview(size: target, mode: mode) {
                SceneTemporal(rendering: rendering, size: target, mode: mode)
            }
        } else {
            resetPreview()
        }
        if let preview {
            width = CGFloat(preview.inputSize.x)
            height = CGFloat(preview.inputSize.y)
        }
        // A matching full-resolution preview already rendered the center sample.
        // Keep its linear radiance, before bloom and grading, and give the next
        // sample a fresh target. Automatic changes its ray sequence at rest.
        let aperture = meshInspection || debugMode == .depth || scene.value("cameraOrthographic").boolValue ? 0 : SceneRendering.clamp(scene.number("aperture"), 0, 10)
        if same, accumulate, sampleCount == 0, !temporal, scene.value("rayQuality").textValue != "Automatic",
           let center = aperture > 0 ? focused : light,
           let next = Self.plain(pixels.width, pixels.height, device: rendering.compiler.device) {
            history = center
            if aperture > 0 { focused = next } else { light = next }
            sampleCount = 1
        }
        let prepared = prepare(scene, models: models, height: Int(height), maps: maps, parts: parts)
        var uniforms = SceneRendering.SceneUniforms(scene, aspect: Float(size.width / max(size.height, 0.0001)))
        // Shift the clip plane by fractions of one pixel. Never carry radiance
        // between different poses, resolutions, or revisions of a model.
        uniforms.weather.w = Float(height)
        let camera = uniforms.viewProjection
        let jitter = preview?.jitter ?? (accumulate ? Self.offsets[sampleCount] : .zero)
        if jitter != .zero {
            let offset = jitter * 2 / SIMD2(Float(width), Float(height))
            var shift = matrix_identity_float4x4
            shift.columns.3.x = offset.x
            shift.columns.3.y = offset.y
            uniforms.viewProjection = shift * uniforms.viewProjection
            shift.columns.3.x = -offset.x
            shift.columns.3.y = -offset.y
            uniforms.inverseViewProjection = uniforms.inverseViewProjection * shift
        }
        let items = prepared.items
        let draws = items.prefix(prepared.surfaceCount)
        // Sort small indices instead of copying meshes and uniforms on every swap.
        // Instances and displaced terrain can extend beyond the source mesh.
        let view = SceneMath.view(of: scene)
        var solid: [(index: Int, depth: Float)] = [], clear: [(index: Int, depth: Float)] = []
        var hasCloud = false, hasGlass = false
        for (index, item) in items.enumerated() {
            let model = item.uniforms.model
            if item.particles == nil, item.uniforms.detail.y == 0,
               item.part.geometry.outside(uniforms.viewProjection * model) { continue }
            let depth = -(view * model.columns.3).z
            if meshInspection && item.cloud { continue }
            if item.uniforms.isSolid { solid.append((index, depth)) }
            else { clear.append((index, depth)) }
            if item.cloud { hasCloud = true }
            if item.uniforms.frosted { hasGlass = true }
        }
        solid.sort { $0.depth < $1.depth }
        clear.sort { $0.depth > $1.depth }
        let ordered = solid + clear
        // A cloud only needs resolved depth if something actually writes depth.
        let split = !meshInspection && (hasGlass || (hasCloud && (!prepared.oceans.isEmpty || !solid.isEmpty)))
        guard resize(width: Int(width), height: Int(height), outputSize: target, split: split), let depth, ring.isReady else { return }
        let output = ring.next(overlap: overlap)

        guard var light else { return }
        let dark = rendering.dark
        let pass = MTLRenderPassDescriptor()
        let multisampled = SceneRendering.samples > 1
        pass.colorAttachments[0].texture = multisampled ? samples : light
        pass.colorAttachments[0].resolveTexture = multisampled ? light : nil
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = multisampled ? .multisampleResolve : .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        uniforms.environment.x = environment == nil ? 0 : 1
        let lights = prepared.lights, oceans = meshInspection ? [] : prepared.oceans, glows = prepared.glows
        uniforms.setGlows(glows)
        uniforms.camera.w = Float(lights.count)

        guard let buffer = rendering.compiler.queue.makeCommandBuffer() else { return }
        // The structure rays go through, when it is built again, is built in this same
        // command buffer, ahead of the passes that read it. So the buffer is sent even when
        // drawing stops short (no encoder is open then): the structure kept for the next
        // frame must have been built.
        var submitted = false
        defer { if !submitted { buffer.commit() } }
        let inspectRays = debugMode == .reflections || debugMode == .shadows || debugMode == .rayDensity
        let rays = scene.value("rayTracing").boolValue && (!meshInspection || inspectRays) ? trace(draws, into: buffer) : nil
        uniforms.settings.y = rays == nil ? 0 : 1
        // Check the hit before following any indirect vertex or texture address.
        uniforms.settings.w = Float((rays?.instances.length ?? 0) / MemoryLayout<TracedInstance>.stride)
        uniforms.clearBounds = rays?.clearBounds ?? .zero
        // With clouds the solid things are drawn in a pass of their own, whose depth is kept
        // one sample a pixel for the clouds to stop at; the rest are drawn in a second.
        let contact = SceneRendering.clamp(scene.number("contactShade"), 0, 1)
        let bounce = SceneRendering.clamp(scene.number("bounceLight"), 0, 1)
        let needsDepth = debugMode == .depth || split || preview != nil || aperture > 0 || contact > 0 || bounce > 0
        if !needsDepth { self.solidDepth = nil }
        if aperture == 0 { focused = nil }
        let solidDepth = needsDepth ? (multisampled || split ? solidDepthTexture() : depth) : nil
        if !hasGlass { behindGlass = nil }
        if split, solidDepth == nil { return }
        if split {
            if hasGlass && behindGlass == nil {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: light.pixelFormat, width: light.width,
                                                                    height: light.height, mipmapped: true)
                desc.storageMode = .private
                desc.usage = [.renderTarget, .shaderRead]
                behindGlass = buffer.device.makeTexture(descriptor: desc)
            }
            pass.colorAttachments[0].resolveTexture = multisampled ? behindGlass : nil
            pass.colorAttachments[0].storeAction = multisampled && behindGlass != nil ? .storeAndMultisampleResolve : .store
        }
        if !multisampled, needsDepth {
            pass.depthAttachment.storeAction = .store
        } else if let solidDepth {
            pass.depthAttachment.storeAction = split ? .storeAndMultisampleResolve : .multisampleResolve
            pass.depthAttachment.resolveTexture = solidDepth
            pass.depthAttachment.depthResolveFilter = .sample0
        }
        // An object outside the camera can still cast shadows or appear in a reflection.
        let counters = timing?.counters(on: buffer.device)
        let shadowMap = shadows.render(scene, items: items, uniforms: &uniforms, rendering: rendering, buffer: buffer, counters: counters)
        uniforms.shadow.z = split ? 1 : 0
        uniforms.wind.w = debugMode.shaderID
        if debugMode == .depth && (solidDepth == nil || (solid.isEmpty && oceans.isEmpty)) {
            debugUnavailableReason = "Depth requires a visible opaque surface in this scene."
        } else if meshInspection && ordered.isEmpty {
            debugUnavailableReason = "This view requires a visible mesh or particle."
        } else if debugMode == .rayDensity && rays == nil {
            debugUnavailableReason = "Ray density requires enabled tracing, a supported GPU and traceable geometry."
        } else if debugMode == .shadows && shadowMap == nil && (rays == nil || uniforms.lightColor.w >= 1.5) {
            debugUnavailableReason = "Enable a directional shadow map or Interactive or Full ray tracing."
        }
        // Automatic spreads five soft shadow and occlusion rays across the
        // settled frames. Explicit Full and synchronous exports keep every ray.
        if accumulate && scene.value("rayQuality").textValue == "Automatic" {
            uniforms.lightColor.w = -1
        }
        uniforms.shadow.w = Float(sampleCount)
        uniforms.wind.z = Float(preview?.phase ?? 0)
        func open(_ descriptor: MTLRenderPassDescriptor) -> MTLRenderCommandEncoder? {
            counters?.attach(descriptor, name: descriptor === pass ? "Main color" : "Transparency & clouds")
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
            encoder.setRenderPipelineState(rays?.pipeline ?? rendering.pipeline)
            encoder.setDepthStencilState(rendering.depth)
            encoder.setCullMode(.none)
            encoder.setFrontFacing(.counterClockwise)
            SceneLight.bind(lights, to: encoder)
            encoder.setFragmentTexture(shadowMap ?? rendering.emptyDepth, index: 8)
            encoder.setFragmentTexture(rendering.dark, index: 9)
            encoder.setFragmentSamplerState(rendering.sampler, index: 0)
            encoder.setFragmentSamplerState(rendering.noiseSampler, index: 1)
            encoder.setFragmentSamplerState(rendering.aroundSampler, index: 2)
            encoder.setFragmentTexture(environment?.radiance ?? dark, index: 3)
            encoder.setFragmentTexture(environment?.blurred ?? dark, index: 4)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<SceneRendering.SceneUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SceneRendering.SceneUniforms>.stride, index: 1)
            if let rays {
                encoder.setFragmentAccelerationStructure(rays.structure, bufferIndex: 3)
                encoder.setFragmentBuffer(rays.instances, offset: 0, index: 4)
                encoder.useResources(rays.used, usage: .read, stages: .fragment)
            }
            return encoder
        }
        guard var encoder = open(pass) else { return }
        if !meshInspection && scene.value("backdrop").boolValue {
            // The surroundings fill the view first, at the far plane, behind everything.
            encoder.setRenderPipelineState(rendering.backdrop)
            encoder.setDepthStencilState(rendering.depthIgnored)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.setDepthStencilState(rendering.depth)
            encoder.setRenderPipelineState(rays?.pipeline ?? rendering.pipeline)
        }
        // Water writes real depth but has no static triangles in the ray structure.
        for water in oceans { water.draw(on: encoder, rendering: rendering, spray: false) }

        func drawSpray() {
            guard !oceans.isEmpty else { return }
            encoder.setDepthStencilState(rendering.depthKept)
            for water in oceans { water.draw(on: encoder, rendering: rendering, spray: true) }
        }
        let localShadows = uniforms.lightColor.w < 1.5 && lights.contains { $0.shadow.x > 0 }
        for (index, entry) in ordered.enumerated() {
            let item = items[entry.index]
            let over = index >= solid.count
            if index == solid.count {
                drawSpray()
                if split {
                    encoder.endEncoding()
                    if !multisampled || behindGlass != nil {
                        guard let blit = buffer.makeBlitCommandEncoder() else { return }
                        // The second pass still writes the attachments. Give its
                        // shaders independent snapshots of the opaque pass.
                        if !multisampled, let solidDepth {
                            blit.copy(from: depth, to: solidDepth)
                            if let behindGlass {
                                blit.copy(from: light, sourceSlice: 0, sourceLevel: 0, to: behindGlass,
                                          destinationSlice: 0, destinationLevel: 0, sliceCount: 1, levelCount: 1)
                            }
                        }
                        if let behindGlass, behindGlass.mipmapLevelCount > 1 { blit.generateMipmaps(for: behindGlass) }
                        blit.endEncoding()
                    }
                    let second = MTLRenderPassDescriptor()
                    second.colorAttachments[0].texture = multisampled ? samples : light
                    second.colorAttachments[0].resolveTexture = multisampled ? light : nil
                    second.colorAttachments[0].loadAction = .load
                    second.colorAttachments[0].storeAction = multisampled ? .multisampleResolve : .store
                    second.depthAttachment.texture = depth
                    second.depthAttachment.loadAction = .load
                    second.depthAttachment.storeAction = .dontCare
                    guard let next = open(second) else { return }
                    encoder = next
                    if let behindGlass { encoder.setFragmentTexture(behindGlass, index: 9) }
                }
                if hasCloud {
                    encoder.setFragmentTexture(split ? solidDepth : rendering.emptyDepth, index: 1)
                    encoder.setFragmentTexture(rendering.cloudNoise, index: 2)
                }
            }
            if over {
                // Of a clear or soft thing only the side toward the eye is drawn: its far side
                // would be shaded again for little, and blend over its near side out of order.
                // A plane has one side, seen from either. A cloud is marched from its box's
                // far side with no depth test, so it is there with the eye inside its box too.
                encoder.setDepthStencilState(item.cloud ? rendering.depthIgnored : rendering.depthKept)
                encoder.setCullMode(item.cloud ? .front : item.part.isOpen ? .none : .back)
            }
            if meshInspection {
                let pipeline: MTLRenderPipelineState?
                if debugMode == .overdraw {
                    // Count all surviving layers, including those hidden by closer geometry.
                    encoder.setDepthStencilState(rendering.depthIgnored)
                    pipeline = item.particles != nil ? rendering.debugCoverageCopies : rendering.debugCoverage
                } else {
                    // Draw the nearest material, even when the surface is glass.
                    encoder.setDepthStencilState(rendering.depth)
                    let traced = rays != nil && item.uniforms.detail.x == 0 && item.particles == nil
                    pipeline = item.particles != nil ? rendering.debugCopies : (traced ? rendering.debugTraced : rendering.debugMesh)
                }
                guard let pipeline else {
                    debugUnavailableReason = "The material inspection shader is unavailable."
                    continue
                }
                encoder.setRenderPipelineState(pipeline)
            } else if item.cloud {
                encoder.setRenderPipelineState(rendering.clouds)
            } else if item.uniforms.detail.x > 0 {
                let copied = item.particles != nil
                let pipeline = copied ? rendering.cutoutCopies : rendering.cutout
                let blended = copied ? rendering.cutoutCopiesBlended : rendering.cutoutBlended
                encoder.setRenderPipelineState(over ? blended : pipeline)
            } else if item.particles != nil {
                encoder.setRenderPipelineState(over ? rendering.particlesBlended : rendering.particles)
            } else if rays == nil || (uniforms.lightColor.w == 2 && uniforms.surfaceWeather.x == 0 && !item.uniforms.mayReflect && item.uniforms.wear.z == 0) {
                let opaque = item.uniforms.detailed ? rendering.detailOpaque : rendering.pipeline
                encoder.setRenderPipelineState(over ? rendering.blended : opaque)
            } else if !over && item.uniforms.detailed {
                encoder.setRenderPipelineState(rendering.detailTraced ?? rendering.detailOpaque)
            } else if uniforms.lightColor.w == 1, preview?.mode == "MetalFX Performance", localShadows,
                      let interactive = over ? rendering.interactiveBlended : rendering.interactive {
                encoder.setRenderPipelineState(interactive)
            } else if localShadows || item.uniforms.detailed || item.uniforms.finish.x > 0 || item.uniforms.finish.z > 0 || item.uniforms.finish.w != 0,
                      let finish = over ? rendering.finishBlended : rendering.finishTraced {
                encoder.setRenderPipelineState(finish)
            } else if !over, uniforms.lightColor.w == 2, item.uniforms.material.w == 0,
                      let reflections = rendering.reflections {
                // isSolid allows trace amounts of transmission. Only exactly zero
                // can use the shader compiled without the second hit query.
                encoder.setRenderPipelineState(reflections)
            } else if over {
                encoder.setRenderPipelineState(rendering.tracedBlended ?? rendering.blended)
            } else {
                encoder.setRenderPipelineState(rays?.pipeline ?? rendering.pipeline)
            }
            rendering.draw(item, on: encoder)
        }
        if clear.isEmpty { drawSpray() }
        let drops = meshInspection ? 0 : Double(uniforms.weather.x * 24000).whole
        let flakes = meshInspection ? 0 : Double(uniforms.weather.y * 16000).whole
        if drops + flakes > 0 {
            encoder.setRenderPipelineState(rendering.precipitation)
            encoder.setDepthStencilState(rendering.depthKept)
            encoder.setCullMode(.none)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: drops + flakes)
        }
        encoder.endEncoding()

        // The glow: the brightest light at a quarter of the size, blurred, then at an eighth,
        // blurred again; then everything toned into the picture shown.
        let bloom = SceneRendering.clamp(scene.number("bloom"), 0, 10)
        var postFailed = false
        func post(_ pipeline: MTLRenderPipelineState, into target: MTLTexture, reading textures: [MTLTexture], step: SIMD2<Float>, threshold: Float = 0, lens: SIMD4<Float>? = nil) {
            let into = MTLRenderPassDescriptor()
            into.colorAttachments[0].texture = target
            into.colorAttachments[0].loadAction = pipeline === rendering.average ? (sampleCount > 0 ? .load : .clear) : .dontCare
            into.colorAttachments[0].storeAction = .store
            if let counters {
                let name: String
                if pipeline === rendering.focus { name = "Focus" }
                else if pipeline === rendering.average { name = "Refinement" }
                else if pipeline === rendering.tone { name = "Tone map" }
                else if debugMode != .normal && pipeline === rendering.debugDisplay { name = "Debug view" }
                else { name = "Bloom" }
                counters.attach(into, name: name)
            }
            guard !postFailed, let encoder = buffer.makeRenderCommandEncoder(descriptor: into) else {
                postFailed = true
                return
            }
            var settings = lens ?? SIMD4<Float>(step.x, step.y, bloom, threshold)
            encoder.setRenderPipelineState(pipeline)
            for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
            encoder.setFragmentSamplerState(rendering.clampedSampler, index: 0)
            encoder.setFragmentBytes(&settings, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            if pipeline === rendering.average {
                encoder.setBlendColor(red: 0, green: 0, blue: 0, alpha: 1 / Float(sampleCount + 1))
            }
            if pipeline === rendering.tone {
                let mode: Float = switch scene.value("toneMap").textValue {
                case "Reinhard": 1
                case "Linear": 2
                default: 0
                }
                var grade = SIMD4(SceneRendering.clamp(scene.number("saturation"), 0, 4),
                                  SceneRendering.clamp(scene.number("contrast"), 0, 4),
                                  SceneRendering.clamp(scene.number("vignette"), 0, 1), mode)
                let projection = SceneMath.projection(of: scene, aspect: Float(width / height))
                let orthographic = scene.value("cameraOrthographic").boolValue
                var shade = SIMD4(solidDepth == nil ? 0 : contact, projection[2].z, projection[3].z,
                                  orthographic ? -projection[1].y : projection[1].y)
                var finish = SIMD4(SceneRendering.clamp(scene.number("edgeSmoothing"), 0, 1), bounce,
                                   accumulate && sampleCount == Self.offsets.count ? 1 : 0, 0)
                encoder.setFragmentBytes(&finish, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
                encoder.setFragmentBytes(&grade, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
                encoder.setFragmentBytes(&shade, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
                encoder.setFragmentTexture(solidDepth, index: 3)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        func pixel(_ texture: MTLTexture) -> SIMD2<Float> { SIMD2(1 / Float(texture.width), 1 / Float(texture.height)) }
        // Blur radiance before extracting highlights. The projection maps 1/z linearly
        // into hardware depth. Pass its coefficients so this tracks the camera's clip planes.
        if aperture > 0, let solidDepth {
            if focused == nil { focused = Self.plain(pixels.width, pixels.height, device: buffer.device) }
            if let focused {
                let projection = SceneMath.projection(of: scene, aspect: Float(width / height))
                let focus = scene.number("focusDistance")
                let distance = SceneRendering.clamp(focus > 0 ? focus : scene.number("cameraDistance"), 0.05, 2000)
                let radius = aperture * Float(height) * projection[1].y * 0.25
                let lens = SIMD4<Float>(1 / distance, radius, projection[2].z, projection[3].z)
                post(rendering.focus, into: focused, reading: [light, solidDepth], step: .zero, lens: lens)
                light = focused
            }
        }
        if let preview, let solidDepth {
            let spare = preview.previousDepth
            light = preview.resolve(buffer, color: light, depth: solidDepth, camera: camera,
                                    reset: shown?.models != models || shown?.scene.value("environment") != scene.value("environment")
                                        || shown?.scene.value("rayQuality") != scene.value("rayQuality")
                                        || shown?.scene.value("rayTracing") != scene.value("rayTracing"), counters: counters)
            if preview.previousDepth === solidDepth { self.solidDepth = spare }
        }
        if accumulate {
            if history == nil { history = Self.plain(pixels.width, pixels.height, device: buffer.device) }
            if let history {
                post(rendering.average, into: history, reading: [light], step: .zero)
                light = history
                sampleCount += 1
                needsRefinement = sampleCount < Self.offsets.count
                if !needsRefinement { self.history = nil }
            }
        }
        if bloom == 0 || debugMode != .normal { near = nil; wide = nil }
        if debugMode != .normal && rendering.debugDisplay == nil {
            debugUnavailableReason = "The diagnostic display shader is unavailable."
        }
        if debugMode != .normal, let display = rendering.debugDisplay {
            // Temporal views only inspect the scaler inputs. Debug colors are
            // never accumulated, sent through MetalFX or written to its history.
            var source = light
            if debugMode.inspectsTemporal {
                if let preview, preview.previousDepth === solidDepth {
                    source = debugMode == .motion ? preview.vectors : preview.mask
                } else {
                    debugUnavailableReason = "Requires a moving MetalFX preview with Backdrop on a supported device."
                }
            }
            let projection = SceneMath.projection(of: scene, aspect: Float(size.width / size.height))
            let distance = SceneRendering.clamp(scene.number("cameraDistance"), 0.05, 1000)
            let settings = SIMD4(debugUnavailableReason == nil ? debugMode.shaderID : -1, projection[2].z, projection[3].z,
                                 scene.value("cameraOrthographic").boolValue ? -distance : distance)
            post(display, into: output.texture, reading: [source, solidDepth ?? rendering.emptyDepth], step: .zero, lens: settings)
        } else if bloom > 0, let (near, wide) = bloomTextures() {
            post(rendering.bright, into: near.0, reading: [light], step: pixel(light), threshold: SceneRendering.clamp(scene.number("bloomThreshold"), 0, 1000))
            post(rendering.blur, into: near.1, reading: [near.0], step: SIMD2(pixel(near.0).x, 0))
            post(rendering.blur, into: near.0, reading: [near.1], step: SIMD2(0, pixel(near.1).y))
            post(rendering.bright, into: wide.0, reading: [near.0], step: pixel(near.0) * 0.5)
            post(rendering.blur, into: wide.1, reading: [wide.0], step: SIMD2(pixel(wide.0).x, 0))
            post(rendering.blur, into: wide.0, reading: [wide.1], step: SIMD2(0, pixel(wide.1).y))
            post(rendering.tone, into: output.texture, reading: [light, near.0, wide.0], step: .zero)
        } else {
            post(rendering.tone, into: output.texture, reading: [light, dark, dark], step: .zero)
        }
        // A partially encoded post chain has undefined output. Commit the
        // resource work above via defer, without publishing it to the ring.
        guard !postFailed else {
            invalidateFrame()
            return
        }
        // Pictures and recordings are taken right after a frame, so then the result has to be there.
        submitted = true
        if let timing {
            timing.failedScenes -= 1
            let meshes = ordered.reduce(0) { sum, entry in
                let item = items[entry.index]
                return sum + item.part.geometry.indexCount / 3 * item.count
            }
            let water = oceans.reduce(0) { sum, ocean in
                let cells = Double(ocean.uniforms.whitecaps.w).whole
                return sum + 2 * cells * cells
            }
            let sprays = oceans.filter { $0.uniforms.whitecaps.y > 0 && $0.uniforms.size.w > 0 }.count
            let targets: [MTLTexture?] = [preview?.output, preview?.previousDepth, preview?.vectors, preview?.mask, samples, depth, self.light, self.solidDepth, focused, behindGlass, history, near?.0, near?.1, wide?.0, wide?.1]
            let bytes = targets.compactMap { $0 }.reduce(0) { $0 + ($1.storageMode == .memoryless ? 0 : $1.allocatedSize) }
            let name = display.name ?? "Scene"
            let requested = scene.value("rayTracing").boolValue ? timing.requestedQuality ?? scene.value("rayQuality").textValue : "Off"
            let effective: String = switch rays == nil ? nil : uniforms.lightColor.w {
            case nil: "Off"
            case 2: "Reflections"
            case 1: "Interactive"
            case -1: "Progressive"
            default: "Full"
            }
            let activeTemporal = preview.flatMap { $0.previousDepth === solidDepth ? $0.mode : nil } ?? "Off"
            var reasons = [String]()
            if let debugUnavailableReason { reasons.append(debugUnavailableReason) }
            if requested != "Off" && rays == nil {
                if !buffer.device.supportsRaytracing { reasons.append("Device lacks ray tracing") }
                else if rendering.traced == nil { reasons.append("Ray pipeline unavailable") }
                else if meshInspection && !inspectRays { reasons.append("Raster inspection") }
                else { reasons.append("No traceable geometry or acceleration structure") }
            }
            if mode != "Off" && activeTemporal == "Off" {
                if !scene.value("backdrop").boolValue { reasons.append("Temporal preview requires Backdrop") }
                else if !temporal || synchronous { reasons.append("Temporal preview inactive") }
                else { reasons.append("Temporal preview unavailable at this size or on this device") }
            }
            timing.scenes.append(.init(draws: ordered.count + oceans.count + sprays + (drops + flakes > 0 ? 1 : 0), triangles: meshes + water + 2 * (drops + flakes),
                                       width: pixels.width, height: pixels.height, targetBytes: bytes, shadowDraws: shadows.drawCount, shadowCasters: shadows.casterCount,
                                       name: name, shadowStatus: shadows.reused ? "reused" : shadowMap == nil ? "skipped" : "rendered",
                                       outputWidth: target.x, outputHeight: target.y, sampleCount: SceneRendering.samples,
                                       requestedQuality: requested, effectiveQuality: effective, requestedTemporal: mode,
                                       effectiveTemporal: activeTemporal, fallbackReason: reasons.isEmpty ? nil : reasons.joined(separator: ", ")))
            timing.track(buffer, name: name, counters: counters)
        }
        shown = (scene, size, scale, models, temporal, debugMode)
        ring.submit(buffer, synchronous: synchronous, overlap: overlap)
    }

    /// Shows the frame still on the GPU, once it is finished: before a picture is taken.
    func settle() { ring.settle() }

    #if os(macOS)
    /// Only read after settle(), while the normal frame is frozen.
    var inspectionTargets: [(String, MTLTexture)] {
        guard shown?.debug == .normal, let light else { return [] }
        var targets = [("Scene radiance", light)]
        if let behindGlass { targets.append(("Before glass", behindGlass)) }
        if let focused { targets.append(("Depth of field", focused)) }
        if let near, let wide {
            targets.append(("Near bloom", near.0))
            targets.append(("Wide bloom", wide.0))
        }
        return targets
    }
    #endif

    // These immutable bindings belong to the prepared objects. A camera or light
    // change can reuse the material buffer and residency list with the structure.
    private typealias RayBindings = (
        pipeline: MTLRenderPipelineState, structure: MTLAccelerationStructure, instances: MTLBuffer, used: [MTLResource], clearBounds: SIMD4<Float>
    )
    private var rayBindings: RayBindings?

    /// What the shader needs to send rays through the scene: every part as an instance of
    /// its triangles, and beside it what each instance is made of. nil when rays are not
    /// traced here, or there is nothing to hit.
    private func trace(_ draws: ArraySlice<SceneItem>, into buffer: MTLCommandBuffer) -> RayBindings? {
        if let rayBindings { return rayBindings }
        // The static triangle structure cannot represent discarded texels or vertex displacement.
        let draws = draws.filter { $0.uniforms.detail.x == 0 && $0.uniforms.detail.y == 0 }
        guard let pipeline = rendering.traced, !draws.isEmpty else { return nil }
        let queue = rendering.compiler.queue
        var structures: [MTLAccelerationStructure] = []
        var places: [UInt64: Int] = [:]
        var instances: [MTLAccelerationStructureInstanceDescriptor] = []
        var materials: [SceneSurface.TracedInstance] = []
        // Texture handles in the argument buffer are indirect references. Declare
        // residency once per distinct resource, including the fallback pixel.
        var maps: [ObjectIdentifier: MTLTexture] = [:]
        func handle(_ texture: MTLTexture?) -> MTLResourceID {
            let map = texture ?? rendering.white
            maps[ObjectIdentifier(map)] = map
            return map.gpuResourceID
        }
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        var attributes: [MTLResource] = []
        for draw in draws {
            guard let structure = draw.part.geometry.structure(on: queue) else { return nil }
            let key = draw.part.geometry.id
            let place = places[key] ?? structures.count
            if places[key] == nil {
                places[key] = place
                structures.append(structure)
                attributes.append(draw.part.geometry.vertices)
                attributes.append(draw.part.geometry.indices)
            }
            var instance = MTLAccelerationStructureInstanceDescriptor()
            let model = draw.uniforms.model
            func column(_ value: SIMD4<Float>) -> MTLPackedFloat3 { MTLPackedFloat3Make(value.x, value.y, value.z) }
            instance.transformationMatrix = MTLPackedFloat4x3(columns: (
                column(model.columns.0), column(model.columns.1), column(model.columns.2), column(model.columns.3)
            ))
            // Solid things stop rays; clear and soft ones are found apart, to dim light.
            instance.mask = draw.uniforms.isSolid ? 1 : 2
            if instance.mask == 2 {
                let bounds = draw.part.geometry.worldBounds(model)
                low = simd_min(low, bounds.low)
                high = simd_max(high, bounds.high)
            }
            instance.options = .opaque
            instance.accelerationStructureIndex = UInt32(place)
            instances.append(instance)
            materials.append(TracedInstance(
                normal: draw.uniforms.normal, color: draw.uniforms.color, material: draw.uniforms.material,
                emission: draw.uniforms.emission, surface: draw.uniforms.surface,
                uv: draw.uniforms.uv, maps: draw.uniforms.maps,
                picture: handle(draw.part.picture), arm: handle(draw.part.armMap), emissionMap: handle(draw.part.emissionMap),
                vertices: draw.part.geometry.vertices.gpuAddress, indices: draw.part.geometry.indices.gpuAddress,
                triangles: UInt32(clamping: draw.part.geometry.indexCount / 3),
                points: UInt32(clamping: draw.part.geometry.vertices.length / SceneGeometry.stride)
            ))
        }
        let device = queue.device
        guard let made = device.makeBuffer(bytes: materials, length: materials.count * MemoryLayout<TracedInstance>.stride) else { return nil }
        // Where things stand changes less often than how they are seen: while only the
        // camera, the light or a color moves, the structure over them is the last one built.
        let standing = draws.map { Standing(geometry: $0.part.geometry.id, model: $0.uniforms.model, isSolid: $0.uniforms.isSolid) }
        let whole: MTLAccelerationStructure
        if let built, built.standing == standing {
            whole = built.structure
        } else {
            guard let described = device.makeBuffer(bytes: instances, length: instances.count * MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride) else { return nil }
            let descriptor = MTLInstanceAccelerationStructureDescriptor()
            descriptor.instancedAccelerationStructures = structures
            descriptor.instanceCount = instances.count
            descriptor.instanceDescriptorBuffer = described
            guard let fresh = SceneGeometry.build(descriptor, into: buffer, scratch: &scratch) else { return nil }
            built = (standing, fresh)
            whole = fresh
        }
        var resources: [MTLResource] = structures
        resources.append(contentsOf: attributes)
        resources.append(contentsOf: maps.values.map { $0 as MTLResource })
        var clearBounds = SIMD4<Float>.zero
        if low.x <= high.x {
            let center = 0.5 * low + 0.5 * high
            let radius = simd_length(high - low) * 0.5
            let padding = 1e-4 * max(1, radius, simd_length(center))
            clearBounds = SIMD4(center, radius + padding)
        }
        rayBindings = (pipeline, whole, made, resources, clearBounds)
        return rayBindings
    }

    /// One thing as rays find it: which triangles, and where.
    private struct Standing: Equatable {
        /// `SceneGeometry.id`: never another geometry's, as an `ObjectIdentifier` can be.
        var geometry: UInt64
        var model: simd_float4x4
        /// Which rays find it: baked into the structure as its mask.
        var isSolid: Bool
    }

    /// The structure rays were last sent through, and what stood in it.
    private var built: (standing: [Standing], structure: MTLAccelerationStructure)?

    /// Must match `TracedInstance` in `Shaders/Scene.metal`.
    struct TracedInstance {
        var normal: simd_float4x4
        var color: SIMD4<Float>
        var material: SIMD4<Float>
        var emission: SIMD4<Float>
        var surface: SIMD4<Float>
        var uv: SIMD4<Float>
        var maps: SIMD4<Float>
        var picture: MTLResourceID
        var arm: MTLResourceID
        var emissionMap: MTLResourceID
        var vertices: UInt64
        var indices: UInt64
        var triangles: UInt32
        var points: UInt32
    }

    private func resize(width: Int, height: Int, outputSize: SIMD2<Int>, split: Bool) -> Bool {
        let device = rendering.compiler.device
        // Only a second render pass needs the four samples to survive a tile.
        let multisampled = SceneRendering.samples > 1
        let storage: MTLStorageMode = multisampled && !split && device.supportsFamily(.apple1) ? .memoryless : .private
        let resized = pixels != (width, height) || self.outputSize != outputSize || !ring.isReady
        if !resized, depth?.storageMode == storage { return true }
        let color = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: SceneRendering.lightFormat, width: width, height: height, mipmapped: false)
        color.textureType = .type2DMultisample
        color.sampleCount = SceneRendering.samples
        color.usage = .renderTarget
        color.storageMode = storage
        let deep = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        deep.textureType = multisampled ? .type2DMultisample : .type2D
        deep.sampleCount = SceneRendering.samples
        deep.usage = multisampled ? .renderTarget : [.renderTarget, .shaderRead]
        deep.storageMode = storage
        let samples = multisampled ? device.makeTexture(descriptor: color) : nil
        guard !multisampled || samples != nil, let depth = device.makeTexture(descriptor: deep) else { return false }
        if resized {
            var outputs: [SurfaceRing.Output] = []
            for _ in 0..<SurfaceRing.count {
                guard let output = ShaderCompiler.makeOutput(width: outputSize.x, height: outputSize.y, device: device) else { return false }
                outputs.append(output)
            }
            guard let light = SceneSurface.plain(width, height, device: device) else { return false }
            ring.replace(with: outputs)
            self.outputSize = outputSize
            self.light = light
            solidDepth = nil
            focused = nil
            behindGlass = nil
            history = nil
            near = nil
            wide = nil
        }
        self.samples = samples
        self.depth = depth
        pixels = (width, height)
        return true
    }

    /// One pixel of no light, read where there is no glow.
    static func black(device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: SceneRendering.lightFormat, width: 1, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var nothing = [UInt16](repeating: 0, count: 4)
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &nothing, bytesPerRow: 8)
        return texture
    }

    /// A picture of light, read by the passes after the scene.
    static func plain(_ width: Int, _ height: Int, device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: SceneRendering.lightFormat, width: max(width, 1), height: max(height, 1), mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    /// The solid things' depth one sample a pixel, made the first time a scene at this
    /// size has clouds or depth of field.
    private func solidDepthTexture() -> MTLTexture? {
        if let solidDepth { return solidDepth }
        let single = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: pixels.width, height: pixels.height, mipmapped: false)
        single.usage = [.renderTarget, .shaderRead]
        single.storageMode = .private
        solidDepth = rendering.compiler.device.makeTexture(descriptor: single)
        return solidDepth
    }

    /// The glow's four pictures, made the first time a scene at this size blooms.
    private func bloomTextures() -> (near: (MTLTexture, MTLTexture), wide: (MTLTexture, MTLTexture))? {
        if let near, let wide { return (near, wide) }
        let device = rendering.compiler.device
        let (width, height) = pixels
        guard let near0 = SceneSurface.plain((width + 3) / 4, (height + 3) / 4, device: device),
              let near1 = SceneSurface.plain((width + 3) / 4, (height + 3) / 4, device: device),
              let wide0 = SceneSurface.plain((width + 7) / 8, (height + 7) / 8, device: device),
              let wide1 = SceneSurface.plain((width + 7) / 8, (height + 7) / 8, device: device) else { return nil }
        near = (near0, near1)
        wide = (wide0, wide1)
        return ((near0, near1), (wide0, wide1))
    }

    /// Which of the pictures made only when asked for are there now; for tests.
    var madeOnDemand: (solidDepth: Bool, bloom: Bool) { (solidDepth != nil, near != nil) }
}
