import CoreVideo
import Foundation
import IOSurface
import Metal
import PaperEngine
import PaperModel
import QuartzCore

/// Compiles the Metal source of shader views and keeps what it compiled.
///
/// A person writes one function, `float4 shader(Frame frame, Inputs in)`, and optionally a
/// struct `Inputs`. Everything around it (the vertex stage, `Frame`, `content`) is added
/// here, with a `#line` so the compiler's messages name lines of what the person wrote.
public final class ShaderCompiler {
    /// nil on a Mac with no GPU to ask, where shader views draw what is in them unchanged.
    public static let shared: ShaderCompiler? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        return ShaderCompiler(device: device)
    }()

    let device: MTLDevice
    let queue: MTLCommandQueue

    lazy var textures = SceneTextures(device: device)

    /// One compiled shader: the pipeline and where each input goes in its buffer.
    final class Program {
        let pipeline: MTLRenderPipelineState
        let uniforms: [(uniform: ShaderSource.Uniform, offset: Int)]
        let inputsLength: Int
        let readsContent: Bool

        init(pipeline: MTLRenderPipelineState, uniforms: [(uniform: ShaderSource.Uniform, offset: Int)], inputsLength: Int, readsContent: Bool) {
            self.readsContent = readsContent
            self.pipeline = pipeline
            self.uniforms = uniforms
            self.inputsLength = inputsLength
        }
    }

    private enum Outcome {
        case program(Program)
        case failure(String)
    }

    /// Shaders that compiled, the one used longest ago let go first. Kept apart from the
    /// failures: a person typing makes a new failure with nearly every key, and those must
    /// never push out the pipelines that draw.
    private var programs: [String: Program] = [:]
    private var programOrder: [String] = []
    /// Why sources did not compile, so a broken one is not compiled again every frame.
    private var failures: [String: String] = [:]
    /// How many compiled shaders are kept at most.
    static let mostPrograms = 100
    /// The limit in force; lowered by tests, which would otherwise compile a hundred shaders.
    var programLimit = ShaderCompiler.mostPrograms
    /// How many failures are remembered at most; past it they are all forgotten.
    static let mostFailures = 64
    /// How many times a source was handed to the Metal compiler; for tests.
    private(set) var compiles = 0
    /// How many compiled shaders are kept now; for tests.
    var programCount: Int { programs.count }

    /// One pixel of nothing: what a shader that reads what is behind it reads when there is
    /// no picture of it (a view inside another shader view), rather than its own content.
    private(set) lazy var clear: MTLTexture? = {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var nothing = [UInt8](repeating: 0, count: 4)
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &nothing, bytesPerRow: 4)
        return texture
    }()

    private init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
    }

    /// Why a shader cannot be drawn, in words for the person who wrote it, or nil when it
    /// can. Also nil where there is no GPU to compile with.
    public static func error(in source: String) -> String? {
        if let problem = ShaderSource.interface(of: source).error { return problem }
        guard let shared else { return nil }
        if case let .failure(message) = shared.outcome(for: source) { return message }
        return nil
    }

    /// A texture holding a picture drawn into a bitmap of 32-bit BGRA, as `LayerRenderer` makes them.
    func texture(from context: CGContext) -> MTLTexture? {
        guard let data = context.data, context.width >= 1, context.height >= 1 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: context.width, height: context.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, context.width, context.height), mipmapLevel: 0,
            withBytes: data, bytesPerRow: context.bytesPerRow
        )
        return texture
    }

    func program(for source: String) -> Program? {
        if case let .program(program) = outcome(for: source) { return program }
        return nil
    }

    private func outcome(for source: String) -> Outcome {
        if let program = programs[source] {
            if programOrder.last != source, let index = programOrder.firstIndex(of: source) {
                programOrder.remove(at: index)
                programOrder.append(source)
            }
            return .program(program)
        }
        if let failure = failures[source] { return .failure(failure) }
        compiles += 1
        let result = compile(source)
        switch result {
        case let .program(program):
            programs[source] = program
            programOrder.append(source)
            while programOrder.count > programLimit { programs[programOrder.removeFirst()] = nil }
        case let .failure(message):
            if failures.count >= Self.mostFailures { failures.removeAll() }
            failures[source] = message
        }
        return result
    }

    func clear(_ texture: MTLTexture) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        buffer.commit()
    }

    /// Waits until everything sent to the GPU so far has been drawn: for a picture taken
    /// on the CPU after frames that did not wait (`LayerRenderer.waitsForGPU` off).
    func finishWork() {
        guard let buffer = queue.makeCommandBuffer() else { return }
        buffer.commit()
        buffer.waitUntilCompleted()
    }

    /// Hands a finished command buffer to the GPU. `synchronous` waits until it has been
    /// drawn, which pictures, recordings and what reads pixels back on the CPU need;
    /// otherwise it waits only until it is scheduled, which is enough for Core Animation
    /// to show the IOSurface it draws into, and leaves the main thread free meanwhile.
    static func submit(_ buffer: MTLCommandBuffer, synchronous: Bool) {
        buffer.commit()
        if synchronous { buffer.waitUntilCompleted() } else { buffer.waitUntilScheduled() }
    }

    /// A texture backed by an IOSurface, which a layer can show: what shader and scene
    /// views draw their result into.
    static func makeOutput(width: Int, height: Int, device: MTLDevice) -> (surface: IOSurface, texture: MTLTexture)? {
        guard let surface = IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) else { return nil }
        if let space = ShaderSurface.colorSpace.copyPropertyList() {
            IOSurfaceSetValue(unsafeBitCast(surface, to: IOSurfaceRef.self), kIOSurfaceColorSpace, space)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let texture = device.makeTexture(
            descriptor: descriptor, iosurface: unsafeBitCast(surface, to: IOSurfaceRef.self), plane: 0
        ) else { return nil }
        return (surface, texture)
    }

    private func compile(_ source: String) -> Outcome {
        let interface = ShaderSource.interface(of: source)
        if let problem = interface.error { return .failure(problem) }
        let count = interface.uniforms.filter { $0.kind == .texture }.count
        let text = "#define PAPER_MAPS \(count)\n" + ShaderCompiler.prelude
            + (interface.declaresInputs ? "" : "struct Inputs { float paper_unused; };\n")
            + "#line 1\n" + interface.compilable + "\n" + ShaderCompiler.wrapper
        do {
            let library = try device.makeLibrary(source: text, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "paper_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: "paper_fragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            var reflection: MTLRenderPipelineReflection?
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor, options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
            var offsets: [String: Int] = [:]
            var length = 16
            for binding in reflection?.fragmentBindings ?? [] where binding.index == 1 {
                guard let buffer = binding as? MTLBufferBinding else { continue }
                length = max(buffer.bufferDataSize, 16)
                for member in buffer.bufferStructType?.members ?? [] { offsets[member.name] = member.offset }
            }
            let placed = interface.uniforms.compactMap { uniform in offsets[uniform.name].map { (uniform: uniform, offset: $0) } }
            return .program(Program(pipeline: pipeline, uniforms: placed, inputsLength: length, readsContent: interface.readsContent))
        } catch {
            return .failure(ShaderCompiler.message(from: error, lines: source.split(separator: "\n", omittingEmptySubsequences: false).count))
        }
    }

    /// The first thing the Metal compiler objected to, as "Line 12: …".
    static func message(from error: Error, lines: Int) -> String {
        let text = (error as NSError).localizedDescription
        let pattern = #"program_source:(\d+):\d+: error: ([^\n]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let lineRange = Range(match.range(at: 1), in: text), let messageRange = Range(match.range(at: 2), in: text),
              let line = Int(text[lineRange])
        else { return text.split(separator: "\n").first.map(String.init) ?? "The shader does not compile." }
        // Past the end of what was written: the call into it did not fit.
        if line > lines { return "The shader needs this function: float4 shader(Frame frame, Inputs in). (\(text[messageRange]))" }
        return "Line \(line): \(text[messageRange])"
    }

    static let prelude = """
    #include <metal_stdlib>
    using namespace metal;

    struct Frame {
        float2 position;
        float2 size;
        float2 uv;
        float time;
        float scale;
        texture2d<float> paper_content;
        texture2d<float> paper_behind;
        float paper_margin;
    #if PAPER_MAPS
        array<texture2d<float>, PAPER_MAPS> paper_maps;
    #endif
    };

    #if PAPER_MAPS
    static inline float4 sampleTexture(Frame frame, uint slot, float2 uv) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        return frame.paper_maps[min(slot, uint(PAPER_MAPS-1))].sample(s, uv);
    }

    static inline float4 sampleTexture(Frame frame, uint slot, float2 uv, float lod) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        return frame.paper_maps[min(slot, uint(PAPER_MAPS-1))].sample(s, uv, level(lod));
    }
    #endif

    static inline float4 content(Frame frame, float2 point) {
        constexpr sampler paper_sampler(filter::linear, address::clamp_to_zero);
        float2 uv = point / max(frame.size, float2(0.0001));
        float4 color = frame.paper_content.sample(paper_sampler, float2(uv.x, 1 - uv.y));
        return color.a > 0 ? float4(color.rgb / color.a, color.a) : float4(0);
    }

    // What is drawn behind the view, at a point in the view's own coordinates. A point a
    // little outside the view still has an answer, so glass can bend what is beside it.
    static inline float4 behind(Frame frame, float2 point) {
        constexpr sampler paper_sampler(filter::linear, address::clamp_to_edge);
        float2 whole = frame.size + float2(frame.paper_margin * 2);
        float2 uv = (point + float2(frame.paper_margin)) / max(whole, float2(0.0001));
        // The picture is the other way up from the view, row for row.
        float4 color = frame.paper_behind.sample(paper_sampler, float2(uv.x, 1 - uv.y));
        return color.a > 0 ? float4(color.rgb / color.a, color.a) : float4(0);
    }

    """

    static let wrapper = """
    struct PaperVertex { float4 position [[position]]; float2 uv; };
    struct PaperFrame { float2 size; float time; float scale; float margin; float unused; };

    vertex PaperVertex paper_vertex(uint id [[vertex_id]]) {
        float2 corner = float2((id << 1) & 2, id & 2);
        PaperVertex out;
        out.position = float4(corner.x * 2 - 1, 1 - corner.y * 2, 0, 1);
        out.uv = corner;
        return out;
    }

    fragment float4 paper_fragment(PaperVertex vertex_in [[stage_in]],
                                   constant PaperFrame &paper_frame [[buffer(0)]],
                                   constant Inputs &paper_inputs [[buffer(1)]],
                                   texture2d<float> paper_texture [[texture(0)]],
                                   texture2d<float> paper_behind [[texture(1)]]
    #if PAPER_MAPS
                                   , array<texture2d<float>, PAPER_MAPS> paper_maps [[texture(2)]]
    #endif
                                   ) {
        Frame frame;
    #if PAPER_MAPS
        frame.paper_maps = paper_maps;
    #endif
        frame.uv = vertex_in.uv;
        frame.size = paper_frame.size;
        frame.position = vertex_in.uv * paper_frame.size;
        frame.time = paper_frame.time;
        frame.scale = paper_frame.scale;
        frame.paper_content = paper_texture;
        frame.paper_behind = paper_behind;
        frame.paper_margin = paper_frame.margin;
        float4 color = shader(frame, paper_inputs);
        float alpha = saturate(color.a);
        return float4(saturate(color.rgb) * alpha, alpha);
    }
    """

    /// What a shader view draws with while its own source does not compile and it has
    /// nothing earlier to fall back on: the views in it, unchanged.
    static let passThrough = "float4 shader(Frame frame, Inputs in) { return content(frame, frame.position); }"
}

/// Keep the last two presentations alive while Core Animation consumes the transaction.
/// All presentation and queue bookkeeping runs on the main actor in submit order.
final class SurfaceRing {
    typealias Output = (surface: IOSurface, texture: MTLTexture)
    static let count = 3
    private let display: CALayer
    private(set) var outputs: [Output] = []
    private var turn = 0
    private var displayed: Int?
    private var previous: Int?
    private var pending: [(buffer: MTLCommandBuffer, index: Int)] = []
    var onFailure: (() -> Void)?

    private let status: (MTLCommandBuffer) -> MTLCommandBufferStatus

    init(showingIn display: CALayer, status: @escaping (MTLCommandBuffer) -> MTLCommandBufferStatus = { $0.status }) {
        self.display = display
        self.status = status
    }

    /// Same-queue glass passes can read a submitted surface before presentation.
    var latest: Any? {
        if let last = pending.last, status(last.buffer) != .error { return outputs[last.index].surface }
        return display.contents
    }

    var isReady: Bool { outputs.count >= Self.count }
    // If a draw already spans two 60 Hz refreshes, queuing another stale
    // pose would add the entire draw time to the latency on release.
    private var lastDuration: Double = 0
    func reservePreview() -> Bool {
        if pending.isEmpty { return true }
        guard pending.count == 1, lastDuration <= 2.0 / 60 else { return false }
        // Only overlapping live scenes need two GPU targets in addition to the
        // two presented surfaces. Skip this preview if the extra allocation fails.
        if previous != nil, outputs.count == Self.count {
            let texture = outputs[0].texture
            guard let spare = ShaderCompiler.makeOutput(width: texture.width, height: texture.height,
                                                        device: texture.device) else { return false }
            outputs.append(spare)
        }
        return true
    }

    func replace(with outputs: [Output]) {
        settle()
        self.outputs = outputs
        displayed = nil
        previous = nil
        lastDuration = 0
        turn = 0
    }

    /// A callback may arrive after a synchronous drain or resize. Inspect only
    /// the current queue, and never let a late callback present an old surface.
    private func presentFinished() {
        while let first = pending.first {
            switch status(first.buffer) {
            case .completed:
                pending.removeFirst()
                let start = first.buffer.gpuStartTime, end = first.buffer.gpuEndTime
                lastDuration = start > 0 && end > start ? end - start : 0
                show(first.index)
            case .error:
                // Later work may read this frame's history. Drain without
                // displaying it, leaving the last good IOSurface untouched.
                pending.last?.buffer.waitUntilCompleted()
                pending.removeAll(keepingCapacity: true)
                onFailure?()
                return
            default: return
            }
        }
    }

    func settle() {
        for frame in pending { frame.buffer.waitUntilCompleted() }
        presentFinished()
    }

    func next(overlap: Bool = false) -> Output {
        if !overlap { settle() }
        precondition(pending.count < Self.count - 1 && isReady)
        for _ in outputs.indices {
            turn = (turn + 1) % outputs.count
            if displayed != turn, previous != turn, !pending.contains(where: { $0.index == turn }) {
                return outputs[turn]
            }
        }
        preconditionFailure("Reserve a preview before queuing overlapping work")
    }

    func submit(_ buffer: MTLCommandBuffer, synchronous: Bool, overlap: Bool = false) {
        pending.append((buffer, turn))
        if synchronous {
            buffer.commit()
            settle()
            return
        }
        buffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async { self?.presentFinished() }
        }
        buffer.commit()
        if !overlap { buffer.waitUntilScheduled() }
    }

    private func show(_ index: Int) {
        guard outputs.indices.contains(index) else { return }
        previous = displayed
        displayed = index
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.contents = outputs[index].surface
        CATransaction.commit()
    }
}

final class ShaderSurface {
    /// Shown by the view's own layer. Its contents are the shader's result.
    let display = CALayer()
    /// Where the views inside go. It is not on screen: it is drawn into `contentTexture`.
    let content = CALayer()
    private let root = CALayer()

    private let compiler: ShaderCompiler
    private var renderer: CARenderer?
    private var contentTexture: MTLTexture?
    /// The results, drawn into in turn and shown once finished (`SurfaceRing`).
    private lazy var ring = SurfaceRing(showingIn: display)
    var latest: Any? { ring.latest }
    var backdrop: GlassBackdrop?
    private var pixels = (width: 0, height: 0)
    /// The last shader that compiled, kept drawing while the source is being changed.
    private var working: ShaderCompiler.Program?

    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    /// Whether the root drawn off screen is flipped, so the views inside a shader view
    /// reach the shader the right way up. Its own constant: what draws it is a
    /// `CARenderer`, not a view.
    static let flipsRoot = true
    /// The most pixels a shader view is drawn with along one side.
    static let limit = 4096.0

    init(compiler: ShaderCompiler) {
        self.compiler = compiler
        root.isGeometryFlipped = Self.flipsRoot
        root.anchorPoint = .zero
        content.anchorPoint = .zero
        root.addSublayer(content)
        display.anchorPoint = .zero
        display.contentsGravity = .resize
        display.masksToBounds = true
        display.cornerCurve = .continuous
    }

    /// Draws what is in `content` and runs the shader over it. `size` is in points.
    /// `behind` is a picture of what is behind the view, reaching `margin` points past it
    /// on every side, for a shader that reads it.
    /// `synchronous` waits for the GPU to finish (see `ShaderCompiler.submit`).
    func draw(_ shader: ResolvedShader, size: CGSize, scale: CGFloat, behind: MTLTexture? = nil, margin: CGFloat = 0,
              textureURL: ((String) -> URL?)? = nil, timing: GPUTimingSample? = nil, synchronous: Bool = true) {
        let scale = min(max(scale.isFinite ? scale : 1, 0.25), 8)
        var width = (size.width * scale).rounded(.up), height = (size.height * scale).rounded(.up)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1 else {
            // A frame still in flight must not come back on screen after this.
            ring.settle()
            display.contents = nil
            return
        }
        width = min(width, ShaderSurface.limit)
        height = min(height, ShaderSurface.limit)
        guard resize(width: Int(width), height: Int(height)), let renderer, let contentTexture, ring.isReady else { return }
        let output = ring.next()

        if let program = compiler.program(for: shader.source) { working = program }
        guard let program = working ?? compiler.program(for: ShaderCompiler.passThrough) else { return }

        let drawsContent = program.readsContent && (content.sublayers?.isEmpty == false || (content.backgroundColor?.alpha ?? 0) > 0)
        if drawsContent {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            content.bounds = CGRect(origin: .zero, size: size)
            content.setAffineTransform(CGAffineTransform(scaleX: width / max(size.width, 0.0001), y: height / max(size.height, 0.0001)))
            CATransaction.commit()
            CATransaction.flush()

            // Core Animation draws on the same queue, so its picture is ready when ours reads it.
            compiler.clear(contentTexture)
            renderer.bounds = root.bounds
            renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            renderer.addUpdate(root.bounds)
            renderer.render()
            renderer.endFrame()
        }

        var frame: [Float] = [Float(size.width), Float(size.height), Float(shader.time), Float(width / max(size.width, 0.0001)), Float(margin), 0]
        var inputs = [UInt8](repeating: 0, count: program.inputsLength)
        var maps: [MTLTexture] = []
        for (uniform, offset) in program.uniforms {
            let value = ShaderSource.value(of: uniform, stored: shader.values)
            if uniform.kind == .texture {
                let name = value.textValue
                let url = name.isEmpty ? nil : textureURL?(name)
                let map = url.flatMap { compiler.textures.texture(at: $0, isColor: false) }
                    .flatMap { $0.textureType == .type2D ? $0 : nil }
                guard let texture = map ?? compiler.clear else { return }
                ShaderSurface.write(.number(Double(maps.count)), as: .texture, into: &inputs, at: offset)
                maps.append(texture)
            } else {
                ShaderSurface.write(value, as: uniform.kind, into: &inputs, at: offset)
            }
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = compiler.queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(program.pipeline)
        encoder.setFragmentBytes(&frame, length: frame.count * MemoryLayout<Float>.stride, index: 0)
        encoder.setFragmentBytes(&inputs, length: inputs.count, index: 1)
        encoder.setFragmentTexture(drawsContent ? contentTexture : compiler.clear, index: 0)
        // A shader that reads nothing behind it is still given a texture to name; one that
        // reads it with no picture of it (inside another shader view) reads nothing there,
        // never its own content, which bent through glass showed the view inside itself.
        encoder.setFragmentTexture(behind ?? compiler.clear ?? contentTexture, index: 1)
        for (index, texture) in maps.enumerated() { encoder.setFragmentTexture(texture, index: index + 2) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        // Pictures and recordings are taken right after a frame, so then the result has to be there.
        timing?.track(buffer, name: display.name ?? "Shader")
        ring.submit(buffer, synchronous: synchronous)
    }

    /// Shows the frame still on the GPU, once it is finished: before a picture is taken.
    func settle() { ring.settle() }

    private func resize(width: Int, height: Int) -> Bool {
        if pixels == (width, height), renderer != nil { return true }
        let device = compiler.device
        guard let made = ShaderCompiler.makeOutput(width: width, height: height, device: device) else { return false }
        var outputs: [SurfaceRing.Output] = []
        for _ in 0..<SurfaceRing.count {
            guard let output = ShaderCompiler.makeOutput(width: width, height: height, device: device) else { return false }
            outputs.append(output)
        }
        contentTexture = made.texture
        ring.replace(with: outputs)
        pixels = (width, height)
        let renderer = CARenderer(mtlTexture: made.texture, options: [
            kCARendererColorSpace: ShaderSurface.colorSpace,
            kCARendererMetalCommandQueue: compiler.queue,
        ])
        renderer.layer = root
        self.renderer = renderer
        return true
    }

    static func write(_ value: Value, as kind: ShaderSource.Kind, into bytes: inout [UInt8], at offset: Int) {
        func put(_ numbers: [Double]) {
            for (index, number) in numbers.enumerated() {
                var float = Float(number.isFinite ? number : 0)
                let start = offset + index * 4
                guard start + 4 <= bytes.count else { return }
                withUnsafeBytes(of: &float) { bytes.replaceSubrange(start..<start + 4, with: $0) }
            }
        }
        switch kind {
        case .float: put([value.numberValue])
        case .float2: put([value.pointValue.x, value.pointValue.y])
        case .float3:
            let color = value.colorValue
            put([color.red, color.green, color.blue])
        case .float4:
            let color = value.colorValue
            put([color.red, color.green, color.blue, color.alpha])
        case .int, .texture:
            var whole = Int32(clamping: value.numberValue.whole)
            guard offset + 4 <= bytes.count else { return }
            withUnsafeBytes(of: &whole) { bytes.replaceSubrange(offset..<offset + 4, with: $0) }
        case .bool:
            guard offset < bytes.count else { return }
            bytes[offset] = value.boolValue ? 1 : 0
        }
    }
}
