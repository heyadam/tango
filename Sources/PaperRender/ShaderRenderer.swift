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

    /// One compiled shader: the pipeline and where each input goes in its buffer.
    final class Program {
        let pipeline: MTLRenderPipelineState
        let uniforms: [(uniform: ShaderSource.Uniform, offset: Int)]
        let inputsLength: Int

        init(pipeline: MTLRenderPipelineState, uniforms: [(uniform: ShaderSource.Uniform, offset: Int)], inputsLength: Int) {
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
        let text = ShaderCompiler.prelude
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
            return .program(Program(pipeline: pipeline, uniforms: placed, inputsLength: length))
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
    };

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
                                   texture2d<float> paper_behind [[texture(1)]]) {
        Frame frame;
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

/// The pictures of one shader view: what is in it, drawn by Core Animation into a texture,
/// and the shader's result, which the view's layer on screen shows.
/// The results a shader or scene view draws into in turn, and which of them its layer shows.
/// A layer shows a new picture only when given another surface, and a frame that does not
/// wait for the GPU (`LayerRenderer.waitsForGPU` off) is still being drawn when it is
/// submitted. So a surface is shown only once the GPU has finished it, and there are three:
/// the next frame first waits for the one before it (rarely long: it was submitted a frame
/// ago) and shows it, so the surface drawn into next was replaced on screen a whole frame
/// earlier and is no longer what Core Animation is showing.
final class SurfaceRing {
    typealias Output = (surface: IOSurface, texture: MTLTexture)
    static let count = 3

    /// The layer that shows the results.
    private let display: CALayer
    private(set) var outputs: [Output] = []
    private var turn = 0
    /// The frame submitted without waiting and not yet shown.
    private var inFlight: (buffer: MTLCommandBuffer, index: Int)?
    /// Counts submissions, so a finished frame that a later one has overtaken is not shown.
    private var submissions = 0

    init(showingIn display: CALayer) { self.display = display }

    var isReady: Bool { outputs.count == Self.count }

    func replace(with outputs: [Output]) {
        settle()
        self.outputs = outputs
        turn = 0
    }

    /// Shows the frame still in flight, waiting for it if the GPU has not finished it.
    func settle() {
        guard let pending = inFlight else { return }
        inFlight = nil
        pending.buffer.waitUntilCompleted()
        show(pending.index)
    }

    /// The surface to draw the next frame into.
    func next() -> Output {
        settle()
        turn = (turn + 1) % outputs.count
        return outputs[turn]
    }

    /// Hands the frame drawn into the last `next` surface to the GPU. Waiting, it is shown at
    /// once; otherwise when the GPU has finished it, or by the next frame, whichever is first.
    func submit(_ buffer: MTLCommandBuffer, synchronous: Bool) {
        let index = turn
        submissions &+= 1
        let submission = submissions
        if synchronous {
            ShaderCompiler.submit(buffer, synchronous: true)
            show(index)
            return
        }
        inFlight = (buffer, index)
        buffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.submissions == submission, let pending = self.inFlight,
                          pending.index == index else { return }
                    self.inFlight = nil
                    self.show(index)
                }
            }
        }
        ShaderCompiler.submit(buffer, synchronous: false)
    }

    private func show(_ index: Int) {
        guard outputs.indices.contains(index) else { return }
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
    private var pixels = (width: 0, height: 0)
    /// The last shader that compiled, kept drawing while the source is being changed.
    private var working: ShaderCompiler.Program?

    /// Everything the result is drawn from beside the views in `content`: the renderer
    /// draws again only when this or one of those views is not what it was.
    struct Drawn: Equatable {
        var shader: ResolvedShader
        var size: CGSize
        var scale: CGFloat
        var fill: ColorValue
        var margin: CGFloat
        var behind: Behind?

        /// The shader's values and time are compared bit for bit, not as numbers: 0 and -0
        /// are equal numbers that reach the GPU as other bytes (a shader can tell them apart),
        /// and a number that is not a number is equal to nothing, itself included.
        static func == (lhs: Drawn, rhs: Drawn) -> Bool {
            lhs.size == rhs.size && lhs.scale == rhs.scale && lhs.margin == rhs.margin && lhs.behind == rhs.behind
                && lhs.fill.isBitwise(rhs.fill) && lhs.shader.source == rhs.shader.source
                && lhs.shader.time.bitPattern == rhs.shader.time.bitPattern
                && lhs.shader.values.count == rhs.shader.values.count
                && lhs.shader.values.allSatisfy { name, value in rhs.shader.values[name].map(value.isBitwise) ?? false }
        }
    }

    /// Where the picture of what is behind a view was taken, for a shader that reads it.
    struct Behind: Equatable {
        var place: CGRect
        var scale: CGFloat
        var surroundings: LayerRenderer.Surroundings
    }

    /// What the result on show was drawn from; nil when there is none, or it could not be drawn.
    var drawn: Drawn?
    /// The view's fill, which is under the views in `content`.
    var fill = ColorValue(white: 0, alpha: 0)
    /// Whether the views in `content` are others, or in another order, than last frame.
    var contentChanged = true
    /// The place in the tree, as the renderer counts its visits, after the last view in `content`.
    var end = 0
    private var noted: AnyObject?

    /// Whether `display` shows another result than when this was last asked: a frame was
    /// drawn and has been shown since, at once or once the GPU had finished it.
    func showsAnother() -> Bool {
        let shown = display.contents as AnyObject?
        defer { noted = shown }
        return shown !== noted
    }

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
    /// Returns whether it was drawn (or, having no size, shows nothing): not when there
    /// was nothing to draw into or with, which may be otherwise the next time.
    @discardableResult
    func draw(
        _ shader: ResolvedShader, size: CGSize, scale: CGFloat, behind: MTLTexture? = nil, margin: CGFloat = 0, synchronous: Bool = true
    ) -> Bool {
        let scale = min(max(scale.isFinite ? scale : 1, 0.25), 8)
        var width = (size.width * scale).rounded(.up), height = (size.height * scale).rounded(.up)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1 else {
            // A frame still in flight must not come back on screen after this.
            ring.settle()
            display.contents = nil
            return true
        }
        width = min(width, ShaderSurface.limit)
        height = min(height, ShaderSurface.limit)
        guard resize(width: Int(width), height: Int(height)), let renderer, let contentTexture, ring.isReady else { return false }
        let output = ring.next()

        if let program = compiler.program(for: shader.source) { working = program }
        guard let program = working ?? compiler.program(for: ShaderCompiler.passThrough) else { return false }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        content.bounds = CGRect(origin: .zero, size: size)
        content.setAffineTransform(CGAffineTransform(scaleX: width / max(size.width, 0.0001), y: height / max(size.height, 0.0001)))
        CATransaction.commit()
        CATransaction.flush()

        // Core Animation draws on the same queue, so its picture is ready when ours reads it.
        clear(contentTexture)
        renderer.bounds = root.bounds
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(root.bounds)
        renderer.render()
        renderer.endFrame()

        var frame: [Float] = [Float(size.width), Float(size.height), Float(shader.time), Float(width / max(size.width, 0.0001)), Float(margin), 0]
        var inputs = [UInt8](repeating: 0, count: program.inputsLength)
        for (uniform, offset) in program.uniforms {
            ShaderSurface.write(ShaderSource.value(of: uniform, stored: shader.values), as: uniform.kind, into: &inputs, at: offset)
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = compiler.queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(program.pipeline)
        encoder.setFragmentBytes(&frame, length: frame.count * MemoryLayout<Float>.stride, index: 0)
        encoder.setFragmentBytes(&inputs, length: inputs.count, index: 1)
        encoder.setFragmentTexture(contentTexture, index: 0)
        // A shader that reads nothing behind it is still given a texture to name; one that
        // reads it with no picture of it (inside another shader view) reads nothing there,
        // never its own content, which bent through glass showed the view inside itself.
        encoder.setFragmentTexture(behind ?? compiler.clear ?? contentTexture, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        // Pictures and recordings are taken right after a frame, so then the result has to be there.
        ring.submit(buffer, synchronous: synchronous)
        return true
    }

    /// Shows the frame still on the GPU, once it is finished: before a picture is taken.
    func settle() { ring.settle() }

    private func clear(_ texture: MTLTexture) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = compiler.queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        buffer.commit()
    }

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
        case .int:
            var whole = Int32(clamping: value.numberValue.whole)
            guard offset + 4 <= bytes.count else { return }
            withUnsafeBytes(of: &whole) { bytes.replaceSubrange(offset..<offset + 4, with: $0) }
        case .bool:
            guard offset < bytes.count else { return }
            bytes[offset] = value.boolValue ? 1 : 0
        }
    }
}

// Bit for bit: what makes a shader's inputs the same bytes, where `==` takes 0 and -0 for
// one number and a number that is not a number for none.
extension Value {
    func isBitwise(_ other: Value) -> Bool {
        switch (self, other) {
        case let (.number(a), .number(b)): a.bitPattern == b.bitPattern
        case let (.bool(a), .bool(b)), let (.pulse(a), .pulse(b)): a == b
        case let (.text(a), .text(b)): a == b
        case let (.color(a), .color(b)): a.isBitwise(b)
        case let (.point(a), .point(b)): a.x.bitPattern == b.x.bitPattern && a.y.bitPattern == b.y.bitPattern
        case let (.size(a), .size(b)): a.width.bitPattern == b.width.bitPattern && a.height.bitPattern == b.height.bitPattern
        case let (.array(a), .array(b)): a.count == b.count && zip(a, b).allSatisfy { $0.isBitwise($1) }
        case let (.object(a), .object(b)):
            a.count == b.count && a.allSatisfy { name, value in b[name].map(value.isBitwise) ?? false }
        default: false
        }
    }
}

extension ColorValue {
    func isBitwise(_ other: ColorValue) -> Bool {
        red.bitPattern == other.red.bitPattern && green.bitPattern == other.green.bitPattern
            && blue.bitPattern == other.blue.bitPattern && alpha.bitPattern == other.alpha.bitPattern
    }
}
