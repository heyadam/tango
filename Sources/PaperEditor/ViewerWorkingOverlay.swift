import AppKit
import Metal
import QuartzCore

/// The uniforms of the working overlay's fragment shader.
private struct WorkingOverlayUniforms {
    var size: SIMD2<Float>
    var cornerRadius: Float
    var time: Float

    var opacity: Float
    var sweepPhase: Float      // 0...1 integrated phase (never jumps when speed changes)
    var activeFraction: Float  // portion of cycle spent sweeping vs resting
    var finishAge: Float       // 0...1 during completion sweep, < 0 when not finishing

    var bloomOpacity: Float
    var bloomSpread: Float
    var rimOpacity: Float
    var rimWidth: Float

    var veilOpacity: Float
    var sheenOpacity: Float
    var sheenWidth: Float
    var sheenAngle: Float      // radians

    var orbitDuration: Float
    var detailScale: Float
    var dispersion: Float
    var breatheAmount: Float

    var reduceMotion: Float    // 1 under Reduce Motion: one still frame
    var _pad0: Float = 0
    var _pad1: Float = 0
    var _pad2: Float = 0
}

/// The working overlay's Metal pipeline, compiled once per process on first use.
@MainActor
private final class WorkingOverlayShader {
    static let shared: WorkingOverlayShader? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        return WorkingOverlayShader(device: device, queue: queue)
    }()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    private init?(device: MTLDevice, queue: MTLCommandQueue) {
        guard let library = try? device.makeLibrary(source: Self.source, options: nil),
              let vertex = library.makeFunction(name: "workingOverlayVertex"),
              let fragment = library.makeFunction(name: "workingOverlayFragment") else {
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    private static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 size;
        float cornerRadius;
        float time;

        float opacity;
        float sweepPhase;
        float activeFraction;
        float finishAge;

        float bloomOpacity;
        float bloomSpread;
        float rimOpacity;
        float rimWidth;

        float veilOpacity;
        float sheenOpacity;
        float sheenWidth;
        float sheenAngle;

        float orbitDuration;
        float detailScale;
        float dispersion;
        float breatheAmount;

        float reduceMotion;
        float _pad0;
        float _pad1;
        float _pad2;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut workingOverlayVertex(uint vid [[vertex_id]]) {
        float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        out.uv = pos[vid] * 0.5 + 0.5;
        return out;
    }

    // Signed distance to a rounded rectangle (negative inside, 0 on perimeter).
    static float sdRoundedBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + r;
        return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    }

    // A cyclic palette: azure, cyan, indigo, orchid.
    static float3 liquidGlassColor(float t) {
        float x = fract(t) * 4.0;
        float3 c0 = float3(0.20, 0.52, 0.99);
        float3 c1 = float3(0.22, 0.80, 0.99);
        float3 c2 = float3(0.42, 0.44, 0.99);
        float3 c3 = float3(0.70, 0.54, 1.00);
        if (x < 1.0) return mix(c0, c1, smoothstep(0.0, 1.0, x));
        if (x < 2.0) return mix(c1, c2, smoothstep(0.0, 1.0, x - 1.0));
        if (x < 3.0) return mix(c2, c3, smoothstep(0.0, 1.0, x - 2.0));
        return mix(c3, c0, smoothstep(0.0, 1.0, x - 3.0));
    }

    // Subtle thin-film iridescence.
    static float3 thinFilm(float phase) {
        return 0.55 + 0.45 * cos(6.28318 * (phase + float3(0.0, 0.33, 0.67)));
    }

    // Smoothly traveling light band driven by integrated `sweepPhase` (or `finishAge` on finish).
    static float sweepBand(float2 uv, float phase, float activeFrac, float angle, float bandWidth, float finishAge) {
        float2 c = uv - 0.5;
        float ca = cos(angle);
        float sa = sin(angle);
        float proj = c.x * ca - c.y * sa;

        float pos;
        if (finishAge >= 0.0) {
            float ft = clamp(finishAge * 1.35, 0.0, 1.0);
            float eased = ft * ft * (3.0 - 2.0 * ft);
            pos = mix(-1.05, 1.05, eased);
        } else {
            float frac = clamp(activeFrac, 0.25, 0.95);
            float glide = clamp(phase / frac, 0.0, 1.0);
            float eased = glide * glide * (3.0 - 2.0 * glide);
            pos = mix(-1.15, 1.15, eased);
        }
        float halfW = max(bandWidth * 0.36, 0.08);
        float d = abs(proj - pos) / halfW;
        return exp(-d * d * 2.4);
    }

    fragment float4 workingOverlayFragment(VertexOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
        float2 size = max(u.size, float2(2.0));
        float minSide = min(size.x, size.y);
        float2 pt = in.uv * size;
        float2 centered = pt - size * 0.5;
        float r = clamp(u.cornerRadius, 0.0, minSide * 0.5);

        float sd = sdRoundedBox(centered, size * 0.5, r);
        if (sd > 0.5) return float4(0.0);
        float edgeIn = max(-sd, 0.0);
        float edgeNorm = edgeIn / max(minSide, 1.0);

        float t = u.reduceMotion > 0.5 ? 0.0 : u.time;
        float orbitT = t / max(u.orbitDuration, 0.5);
        float angle = atan2(centered.y, centered.x);
        float angleNorm = (angle + 3.14159265) / 6.2831853;

        float breathe = u.reduceMotion > 0.5
            ? 1.0
            : (1.0 - u.breatheAmount * 0.55 + u.breatheAmount * 0.55 * sin(t * 2.4));

        float band = u.reduceMotion > 0.5
            ? 0.0
            : sweepBand(in.uv, u.sweepPhase, u.activeFraction, u.sheenAngle, u.sheenWidth, u.finishAge);

        // A fine dot grid, lit only inside the sweeping band and near the edges.
        float gridStep = clamp(12.0 / max(u.detailScale, 0.45), 6.0, 26.0);
        float2 cell = fract(pt / gridStep) - 0.5;
        float dotDist = length(cell) * gridStep;
        float microDot = smoothstep(1.35, 0.35, dotDist);

        float filmPhase = (in.uv.x * 0.65 + in.uv.y * 0.55) * (1.2 + u.dispersion * 0.9) - t * 0.42;
        float3 irid = thinFilm(filmPhase);
        float3 palCol = liquidGlassColor(angleNorm - orbitT);
        float3 prismCol = mix(palCol, irid, clamp(u.dispersion * 0.65, 0.0, 0.95));

        // Orbiting specular comets along the rounded bezel.
        float comet1 = pow(0.5 + 0.5 * cos(angle + orbitT * 6.28318), 5.0);
        float comet2 = pow(0.5 + 0.5 * cos(angle + orbitT * 6.28318 + 3.14159), 4.0);
        float comets = comet1 + comet2 * 0.65;

        float spread = clamp(u.bloomSpread, 0.03, 0.30);
        float rimPx = clamp(u.rimWidth, 1.0, 8.0) * clamp(minSide / 300.0, 0.68, 1.15);
        float bloomFalloff = exp(-pow(edgeNorm / max(spread, 0.02), 1.65));
        float rimMask = smoothstep(rimPx * 1.45, 0.0, edgeIn);

        float dotVisibility = clamp(band * 0.92 + bloomFalloff * 0.45, 0.0, 1.0);
        float dotGlow = microDot * dotVisibility * clamp(u.sheenOpacity * 1.35 + 0.12, 0.0, 0.85);
        float waveWash = band * u.sheenOpacity * 0.82;

        float3 waveCol = mix(prismCol, float3(1.0), 0.48);
        float3 rimCol = mix(prismCol, float3(1.0), 0.32 + 0.60 * clamp(comets, 0.0, 1.0));

        float bloomA = clamp(bloomFalloff * u.bloomOpacity * breathe * (0.72 + 0.45 * comets), 0.0, 1.0);
        float rimA = clamp(rimMask * (u.rimOpacity * (0.75 + 0.40 * comets)), 0.0, 1.0);
        float veilA = u.veilOpacity;

        float3 rgb = mix(palCol, float3(0.95, 0.98, 1.0), 0.4) * veilA
            + prismCol * bloomA
            + waveCol * waveWash
            + mix(prismCol, float3(1.0), 0.65) * dotGlow
            + rimCol * rimA;
        float alpha = clamp(max(max(bloomA, rimA), max(waveWash + dotGlow * 0.8, veilA)), 0.0, 1.0);
        rgb = rgb / max(alpha, 0.001);

        float finalAlpha = clamp(alpha * u.opacity, 0.0, 1.0);
        return float4(clamp(rgb, 0.0, 1.0) * finalAlpha, finalAlpha);
    }
    """#
}

/// What shows over a Viewer's screen while an agent changes that prototype: a glowing rim
/// following the screen's corners, a soft bloom inside it, and a band of light that sweeps
/// across a fine dot grid. The sweep takes 3.0 s (then rests 0.75 s) while the agent thinks,
/// and speeds up to 1.5 s while its edits land (`noteEdit`). Nothing is drawn while it is
/// off, hidden or covered.
@MainActor
final class ViewerWorkingOverlay {
    /// The look, tuned by eye.
    private enum Style {
        static let bloomOpacity: Float = 0.63
        static let breatheAmount: Float = 0.196
        static let bloomSpread: Float = 0.183
        static let rimOpacity: Float = 1.0
        static let rimWidth: Float = 3.89
        static let veilOpacity: Float = 0.0749
        static let sheenOpacity: Float = 0.241
        static let sheenWidth: Float = 1.4
        static let sheenAngleRad: Float = Float(-0.0721 * Double.pi / 180.0)
        static let orbitDuration: Float = 5.73
        static let detailScale: Float = 0.994
        static let dispersion: Float = 0.3

        /// Sweep duration at rest (planning/thinking) vs while streaming edits arrive.
        static let idleSweepDuration: Double = 3.0
        static let activeSweepDuration: Double = 1.5
        static let idlePauseDuration: Double = 0.75
        /// Fraction of the sweep cycle spent actively gliding (3.0 / 3.75 = 0.80).
        static let activeFraction: Float = Float(idleSweepDuration / (idleSweepDuration + idlePauseDuration))
        /// How long after the latest edit the faster 1.5 s sweep holds before easing back.
        static let editBoostHold: TimeInterval = 0.9
    }

    /// Root layer mounted above `PrototypeHost.layer` in `ViewerView`.
    let layer = CAMetalLayer()

    /// Read only once an agent works: the pipeline is compiled from source on first use, so
    /// a Viewer that never shows the overlay never pays for it (or blocks launch on it).
    private var shader: WorkingOverlayShader? { WorkingOverlayShader.shared }
    /// The view whose screen paces the frames: a display link from it runs at that display's
    /// rate (120 Hz on ProMotion) and stops when the view leaves its window. Without one (an
    /// overlay made alone, as tests do) a 60 Hz timer stands in.
    weak var hostView: NSView?
    private var link: CADisplayLink?
    private var timer: Timer?

    /// Current logical working state requested by the Viewer's owner.
    private(set) var isWorking = false
    /// Whether the hosting Viewer is visible and active on screen.
    private(set) var isActive = false
    /// Whether frames are being drawn, by the display link or the timer.
    private(set) var isAnimating = false
    /// Whether the frames come from the host view's display link (false: the fallback timer).
    var isPacedByDisplay: Bool { link != nil }

    /// Overridable in tests so Reduce Motion behaviour can be verified deterministically.
    var reduceMotionProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var reduceMotion: Bool { reduceMotionProvider() }

    private var currentBounds: CGRect = .zero
    private var currentCornerRadius: CGFloat = 0
    private var hiddenForCapture = false

    private var startTime: CFTimeInterval = CACurrentMediaTime()
    private var lastFrameTime: CFTimeInterval = CACurrentMediaTime()
    private var lastEditAt: CFTimeInterval = -100
    /// Integrated 0...1 sweep phase so accelerating between 3.0 s and 1.5 s never jumps.
    private var sweepPhase: Double = 0
    /// Current sweep cadence in cycles per second.
    private(set) var currentSweepRate: Double = 1.0 / (Style.idleSweepDuration + Style.idlePauseDuration)

    private var finishStartTime: CFTimeInterval?
    private var currentOpacity: Float = 0
    private var fadeStartOpacity: Float = 0
    private var fadeTargetOpacity: Float = 0
    private var fadeStartTime: CFTimeInterval = 0
    private var fadeDuration: CFTimeInterval = 0

    private var accessibilityObserver: NSObjectProtocol?

    /// Whether the overlay layer is currently visible (working or finishing its dissolve).
    var isVisible: Bool { !layer.isHidden && (isWorking || finishStartTime != nil) }

    /// Current effective sweep duration in seconds (approaches 1.5 s during streaming edits, 3.0 s otherwise).
    var effectiveSweepDuration: Double {
        Double(Style.activeFraction) / max(currentSweepRate, 0.01)
    }

    init() {
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = false
        layer.framebufferOnly = true
        layer.presentsWithTransaction = false
        layer.allowsNextDrawableTimeout = true
        layer.zPosition = 8.5
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.isHidden = true

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncActivity() }
        }
    }

    isolated deinit {
        stopTimer()
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    /// Re-evaluates Reduce Motion state immediately.
    func refreshAccessibilityState() {
        syncActivity()
    }

    /// Updates the overlay frame and corner radius to match the rendered prototype screen.
    func layout(in frame: CGRect, cornerRadius: CGFloat, backingScale: CGFloat) {
        let clampedCorner = max(0, min(cornerRadius, min(frame.width, frame.height) * 0.5))
        let scale = backingScale.isFinite && backingScale > 0 ? backingScale : 2
        currentBounds = CGRect(origin: .zero, size: frame.size)
        currentCornerRadius = clampedCorner

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = frame
        layer.contentsScale = scale
        layer.cornerRadius = clampedCorner
        let rawW = frame.width.isFinite ? min(max(frame.width * scale, 1), 4096) : 1
        let rawH = frame.height.isFinite ? min(max(frame.height * scale, 1), 4096) : 1
        let w = max(Int(rawW.rounded()), 1)
        let h = max(Int(rawH.rounded()), 1)
        if Int(layer.drawableSize.width) != w || Int(layer.drawableSize.height) != h {
            layer.drawableSize = CGSize(width: w, height: h)
        }
        CATransaction.commit()

        if isActive, !layer.isHidden, isWorking || finishStartTime != nil {
            renderFrame()
        }
    }

    /// Turns working on or off. Off ends with one last sweep and a fade, when animated.
    func setWorking(_ working: Bool, animated: Bool = true) {
        guard working != isWorking else { return }
        isWorking = working

        if working {
            let now = CACurrentMediaTime()
            finishStartTime = nil
            lastFrameTime = now
            if currentOpacity <= 0.001 {
                startTime = now
                sweepPhase = 0
                currentSweepRate = Self.idleRate
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if !hiddenForCapture { layer.isHidden = false }
            CATransaction.commit()

            if animated && isActive && !reduceMotion {
                fadeStartOpacity = currentOpacity
                fadeTargetOpacity = 1
                fadeStartTime = now
                fadeDuration = 0.28
            } else {
                currentOpacity = 1
                fadeTargetOpacity = 1
                fadeDuration = 0
            }
            syncActivity()
        } else if animated && isActive && !reduceMotion && currentBounds.width > 1 {
            let now = CACurrentMediaTime()
            finishStartTime = now
            fadeStartOpacity = currentOpacity
            fadeTargetOpacity = 0
            fadeStartTime = now + 0.08
            fadeDuration = 0.48
            startTimerIfNeeded()
        } else {
            finishImmediately()
        }
    }

    /// Starts or pauses GPU rendering as the Viewer appears, hides, or occludes.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if !active && !isWorking {
            finishImmediately()
            return
        }
        syncActivity()
    }

    /// Temporarily hides the overlay during movie frame capture without disturbing state.
    func setHiddenForCapture(_ hidden: Bool) {
        guard hiddenForCapture != hidden else { return }
        hiddenForCapture = hidden
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hidden {
            layer.isHidden = true
        } else if isWorking || finishStartTime != nil {
            layer.isHidden = false
        }
        CATransaction.commit()
    }

    /// Notes that a streaming edit landed on the prototype, smoothly accelerating the
    /// sweep from 3.0 s to 1.5 s while edits continue arriving.
    func noteEdit() {
        guard isWorking else { return }
        lastEditAt = CACurrentMediaTime()
    }

    /// Advances the integrated sweep phase by `dt` seconds (exposed for deterministic tests).
    func advanceSweep(dt: Double, at now: CFTimeInterval = CACurrentMediaTime()) {
        let clampedDT = min(max(dt, 0), 0.1)
        let boosted = (now - lastEditAt) < Style.editBoostHold
        let targetRate = boosted ? Self.activeRate : Self.idleRate
        // Ramp up briskly (~0.18 s) as edits land; settle smoothly back (~0.85 s) when idle.
        let tau = targetRate > currentSweepRate ? 0.18 : 0.85
        let blend = 1.0 - exp(-clampedDT / tau)
        currentSweepRate += (targetRate - currentSweepRate) * blend
        sweepPhase = (sweepPhase + clampedDT * currentSweepRate).truncatingRemainder(dividingBy: 1.0)
    }

    /// Stops all rendering immediately (called on Viewer stop).
    func stop() {
        isWorking = false
        isActive = false
        finishImmediately()
    }

    /// Renders a single offscreen frame with the real Metal shader pipeline for tests.
    func renderSnapshotImage(size: CGSize, cornerRadius: CGFloat, scale: CGFloat = 2, sweepPhase: Double = 0.42) -> CGImage? {
        guard let shader, size.width.isFinite, size.height.isFinite, scale.isFinite, scale > 0 else { return nil }
        let w = max(Int(min(max(size.width * scale, 2), 4096).rounded()), 2)
        let h = max(Int(min(max(size.height * scale, 2), 4096).rounded()), 2)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        guard let texture = shader.device.makeTexture(descriptor: desc),
              let cmd = shader.queue.makeCommandBuffer() else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        var uniforms = makeUniforms(
            size: size, cornerRadius: cornerRadius, time: 1.2, opacity: 1.0,
            sweepPhase: Float(sweepPhase), finishAge: -1
        )
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        enc.setRenderPipelineState(shader.pipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<WorkingOverlayUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()

        let bytesPerRow = w * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * h)
        texture.getBytes(&bytes, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)

        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    // MARK: Render loop

    private static var idleRate: Double {
        1.0 / (Style.idleSweepDuration + Style.idlePauseDuration)
    }

    private static var activeRate: Double {
        // Keeps the same 80% active / 20% pause proportion at 1.5 s sweep (1.875 s cycle).
        Double(Style.activeFraction) / Style.activeSweepDuration
    }

    private func syncActivity() {
        guard isWorking || finishStartTime != nil else {
            finishImmediately()
            return
        }
        if !isActive {
            stopTimer()
            return
        }
        if reduceMotion {
            if !isWorking {
                finishImmediately()
                return
            }
            stopTimer()
            renderFrame()
            return
        }
        lastFrameTime = CACurrentMediaTime()
        startTimerIfNeeded()
        renderFrame()
    }

    /// Holds the overlay weakly, so the display link (which keeps its target) does not keep it.
    private final class LinkTarget: NSObject {
        weak var overlay: ViewerWorkingOverlay?
        init(_ overlay: ViewerWorkingOverlay) { self.overlay = overlay }
        @objc func step(_ link: CADisplayLink) {
            guard let overlay else {
                link.invalidate()
                return
            }
            overlay.renderFrame()
        }
    }

    private func startTimerIfNeeded() {
        guard shader != nil, !isAnimating else { return }
        isAnimating = true
        if let hostView {
            let created = hostView.displayLink(target: LinkTarget(self), selector: #selector(LinkTarget.step(_:)))
            created.add(to: .main, forMode: .common)
            link = created
            return
        }
        let created = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderFrame() }
        }
        RunLoop.main.add(created, forMode: .common)
        timer = created
    }

    private func stopTimer() {
        isAnimating = false
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
    }

    private func finishImmediately() {
        stopTimer()
        finishStartTime = nil
        currentOpacity = 0
        fadeTargetOpacity = 0
        fadeDuration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = true
        CATransaction.commit()
    }

    private func renderFrame() {
        guard !layer.isHidden, layer.drawableSize.width >= 2, layer.drawableSize.height >= 2,
              let shader else { return }
        if layer.device == nil { layer.device = shader.device }

        let now = CACurrentMediaTime()
        let dt = now - lastFrameTime
        lastFrameTime = now

        if !reduceMotion {
            advanceSweep(dt: dt, at: now)
        }

        if fadeDuration > 0 {
            let progress = min(max((now - fadeStartTime) / fadeDuration, 0), 1)
            let eased = progress * progress * (3 - 2 * progress)
            currentOpacity = fadeStartOpacity + (fadeTargetOpacity - fadeStartOpacity) * Float(eased)
            if progress >= 1 {
                fadeDuration = 0
                currentOpacity = fadeTargetOpacity
            }
        }

        let finishAge: Float
        if let finishStart = finishStartTime {
            let age = Float((now - finishStart) / 0.58)
            finishAge = min(max(age, 0), 1)
            if age >= 1.02 {
                finishImmediately()
                return
            }
        } else {
            finishAge = -1
        }

        var uniforms = makeUniforms(
            size: currentBounds.size,
            cornerRadius: currentCornerRadius,
            time: Float(now - startTime),
            opacity: currentOpacity,
            sweepPhase: Float(sweepPhase),
            finishAge: finishAge
        )

        guard let drawable = layer.nextDrawable(),
              let cmd = shader.queue.makeCommandBuffer() else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(shader.pipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<WorkingOverlayUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()

        cmd.present(drawable)
        cmd.commit()
    }

    private func makeUniforms(
        size: CGSize, cornerRadius: CGFloat, time: Float, opacity: Float, sweepPhase: Float, finishAge: Float
    ) -> WorkingOverlayUniforms {
        WorkingOverlayUniforms(
            size: SIMD2(Float(max(size.width, 1)), Float(max(size.height, 1))),
            cornerRadius: Float(cornerRadius),
            time: time,
            opacity: opacity,
            sweepPhase: sweepPhase,
            activeFraction: Style.activeFraction,
            finishAge: finishAge,
            bloomOpacity: Style.bloomOpacity,
            bloomSpread: Style.bloomSpread,
            rimOpacity: Style.rimOpacity,
            rimWidth: Style.rimWidth,
            veilOpacity: Style.veilOpacity,
            sheenOpacity: Style.sheenOpacity,
            sheenWidth: Style.sheenWidth,
            sheenAngle: Style.sheenAngleRad,
            orbitDuration: Style.orbitDuration,
            detailScale: Style.detailScale,
            dispersion: Style.dispersion,
            breatheAmount: Style.breatheAmount,
            reduceMotion: reduceMotion ? 1.0 : 0.0
        )
    }
}
