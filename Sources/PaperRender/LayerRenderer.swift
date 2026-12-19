import CoreImage
import CoreText
import Foundation
import Metal
import OSLog
import PaperEngine
import PaperModel
import QuartzCore

#if canImport(AppKit)
import AppKit
typealias PlatformFont = NSFont
#else
import UIKit
typealias PlatformFont = UIFont
#endif

/// Draws a resolved layer tree with Core Animation.
///
/// The renderer keeps one `CALayer` per document layer and updates it in place each frame.
/// It is used both by the Canvas (static document values) and the Viewer (live values).
public final class LayerRenderer {
    /// Add this to a host layer and give it the host's bounds. Its coordinate space is
    /// y-down, matching the document.
    public let rootLayer = CALayer()
    /// Holds the screen. Moved and scaled by `setViewport`.
    private let contentLayer = CALayer()
    /// A loop can show one document layer several times; each repetition has its own CALayer.
    private struct Key: Hashable {
        let id: LayerID
        let instance: Int
    }

    private static func mirrorKey(_ name: String) -> Key? {
        let pieces = name.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard pieces.count == 3, let id = UUID(uuidString: String(pieces[1])),
              let row = Int(pieces[2]), row >= 0 else { return nil }
        return Key(id: id, instance: row)
    }

    private var mirrorOrder: [Key] = []
    private var mirrors: [Key: [CALayer]] = [:]
    private var layers: [Key: CALayer] = [:]
    private var kinds: [Key: LayerKind] = [:]
    /// For a view that clips its content and also casts a shadow: the layer inside it that
    /// does the clipping. Clipping the view's own layer would cut the shadow off too.
    private var clippers: [Key: CALayer] = [:]
    /// For a shader view: the pictures it is drawn through. The views inside it are not on
    /// screen themselves; they are drawn into a picture the shader reads.
    private var surfaces: [Key: ShaderSurface] = [:]
    /// For views that extensions draw: the layer showing the drawing, and which drawing
    /// at what size it shows, so a picture is made again only when one of them changed.
    private var drawings: [Key: (layer: CALayer, stamp: Int, size: CGSize, scale: CGFloat)] = [:]
    /// For scene views: what draws the scene, whose picture lies under the views inside.
    private var scenes: [Key: SceneSurface] = [:]
    /// The scene views of the tree being rendered. They are drawn before anything that
    /// reads the picture of the tree: a shader view they are in, a blur over them.
    private var pendingScenes: [(surface: SceneSurface, scene: SceneUse, size: CGSize)] = []
    /// For video views: the layer showing the picture, a glyph for when there is none,
    /// what the view plays and, in a Viewer that plays video, its player.
    private final class VideoEntry {
        let picture = CALayer()
        let glyph = CALayer()
        var source = ""
        var player: VideoPlayer?

        init() {
            picture.masksToBounds = true
            glyph.contentsGravity = .center
            picture.addSublayer(glyph)
        }
    }

    private var videos: [Key: VideoEntry] = [:]
    /// For views that blur what is behind them: the layer under the view's children that
    /// shows the blurred picture with the view's fill over it.
    private var backdrops: [Key: CALayer] = [:]
    /// The blurring views of the tree being rendered, each with its place in `visits`.
    private var pendingBackdrops: [(view: CALayer, backdrop: CALayer, radius: CGFloat, order: Int)] = []
    /// How many views `sync` has visited in the tree being rendered: a view is visited
    /// before the views in it and after the views before it, so a lower count is further back.
    private var visits = 0
    private static let blurContext = CIContext(options: [.cacheIntermediates: false])
    /// The shader views of the tree being rendered, innermost first, so that one inside
    /// another is drawn before the outer one reads it; each with its place in `visits`.
    private var pendingShaders: [(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)] = []
    /// How far past a shader view the picture of what is behind it reaches, so glass can
    /// bend what is beside it into view.
    static let behindMargin: CGFloat = 32
    /// The widest shadow drawn: Core Animation blurs a far wider one over the whole layer
    /// tree, every frame.
    public static let maxShadowRadius = 200.0
    /// The most pixels per point the picture of what is behind a shader view is taken at.
    /// One pixel per point is enough for the broad blur under glass. The
    /// foreground and the shader itself still use the full display scale.
    static let behindScale: CGFloat = 1
    /// Allows benchmarks to run the same frame through the bitmap fallback.
    var usesMetalBackdrop = true

    /// Pixels per point for text and shapes; set to backing scale × zoom.
    public var contentsScale: CGFloat = 2
    /// Looks up image data for image layers by asset name.
    public var imageProvider: ((String) -> CGImage?)?
    /// Supplies the live picture for Camera views. Without one they show a placeholder.
    public var cameraLayerProvider: (() -> CALayer?)?
    /// Finds the file or web address a Video view's `video` names. Without one, or for a
    /// name it does not know, the view shows a placeholder.
    public var videoURL: ((String) -> URL?)?
    /// Only live playback can choose a cheaper moving frame for Automatic.
    public var movingPreview = false
    public private(set) var needsRefinement = false
    /// A live Viewer may defer file models. Snapshots keep the synchronous default.
    public var loadsModelsInBackground = false
    public private(set) var sceneModels: [String: SceneSpace.Model] = [:]
    private var currentModels: [URL: SceneModels.Model] = [:]
    private var usedModels: Set<URL> = []
    /// Looks up a file model by asset name.
    public var modelURL: ((String) -> URL?)?
    /// Finds the HDRI a scene's Environment names when it is not a preset: a Poly Haven
    /// HDRI or a `.hdr` asset. Without one, or until its file is here, the scene stands in
    /// the Studio.
    public var environmentURL: ((String) -> URL?)?
    /// Shader textures and individual scene maps are local document assets only.
    public var shaderTextureURL: ((String) -> URL?)?
    /// Finds the maps a scene object's Texture names (a Poly Haven texture's three, or a
    /// picture asset as its color), and those of a Poly Haven model. Without one, or until
    /// its files are here, the object has its own color.
    public var textureFiles: ((String) -> PolyHaven.TextureSet<URL>?)?
    /// Finds a Poly Haven model's own normal and ARM maps, by the model's name.
    public var modelMaps: ((String) -> PolyHaven.TextureSet<URL>?)?
    /// Whether videos are played, with sound, as in the Viewer. Otherwise each frame shows
    /// the picture at the playhead, made at once from the file, and a video from the web
    /// shows a placeholder: pictures made this way are the same every time and never
    /// reach the network.
    public var playsVideo = false {
        didSet {
            guard playsVideo != oldValue else { return }
            for entry in videos.values {
                entry.player?.stop()
                entry.player = nil
            }
        }
    }
    /// Told how long a video is once that is known, by its `video` value: the runtime
    /// needs it to loop or stop at the end.
    public var onVideoDuration: ((String, Double) -> Void)?
    /// Called when the video a `video` value names cannot be played.
    public var onVideoFailure: ((String) -> Void)?

    /// Whether the root is flipped to make its coordinates y-down. A view's layer is y-up
    /// on the Mac and already y-down on iOS.
    #if canImport(AppKit)
    static let flipsRoot = true
    #else
    static let flipsRoot = false
    #endif

    public init() {
        rootLayer.isGeometryFlipped = Self.flipsRoot
        rootLayer.masksToBounds = true
        contentLayer.anchorPoint = .zero
        rootLayer.addSublayer(contentLayer)
    }

    isolated deinit {
        for entry in videos.values {
            entry.player?.stop()
        }
    }

    /// Core Animation stops the app when handed a non-finite number. A patch or script can
    /// produce `NaN` or `±Infinity`, so every numeric value bound to a `CALayer` passes here
    /// before any `min`/`max` clamp (which in Swift preserves `NaN` on the first argument).
    private func finite<T: FloatingPoint>(_ value: T, or fallback: T = 0) -> T {
        value.isFinite ? value : fallback
    }

    private func finiteColor(_ color: ColorValue) -> ColorValue {
        ColorValue(
            red: min(max(finite(color.red), 0), 1),
            green: min(max(finite(color.green), 0), 1),
            blue: min(max(finite(color.blue), 0), 1),
            alpha: min(max(finite(color.alpha, or: 1), 0), 1)
        )
    }

    private var safeContentsScale: CGFloat {
        let scale = finite(contentsScale, or: 1)
        return scale > 0 ? scale : 1
    }

    /// Places the screen's top-left at `offset` (in root coordinates, y-down) at `scale`.
    public func setViewport(scale: CGFloat, offset: CGPoint) {
        let safeScale = max(finite(scale, or: 1), 0)
        let safeOffset = CGPoint(x: finite(offset.x), y: finite(offset.y))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.position = safeOffset
        contentLayer.setAffineTransform(CGAffineTransform(scaleX: safeScale, y: safeScale))
        CATransaction.commit()
    }

    #if os(macOS)
    /// Explicit, bounded readback. No additional render targets on the live path.
    package func frozenSceneImages() -> [SceneIntermediateImage] {
        finishGPUWork()
        let ordered = scenes.sorted {
            ($0.key.id.uuidString, $0.key.instance) < ($1.key.id.uuidString, $1.key.instance)
        }
        return SceneIntermediateImage.capture(ordered.map(\.value))
    }
    #endif

    /// Display only. Each Viewer and snapshot has a distinct renderer.
    public var sceneDebugMode: SceneDebugMode = .normal
    public var sceneDebugUnavailableReasons: [String] {
        if sceneDebugMode != .normal, scenes.isEmpty { return ["No 3D scene in this frame."] }
        return scenes.values.compactMap(\.debugUnavailableReason).sorted()
    }

    /// Call after finishGPUWork, before attaching metadata to a readback.
    package func hasPresentedScenes(in mode: SceneDebugMode) -> Bool {
        scenes.values.allSatisfy { $0.hasPresented(mode) }
    }

    public func requestDiagnosticFrame() {
        for surface in scenes.values { surface.requestDiagnosticFrame() }
    }

    /// Passive readback after finishGPUWork for benchmark runs without instruments.
    public var scenePresentationIDs: Set<ObjectIdentifier> {
        Set(scenes.values.compactMap { surface in
            surface.display.contents.map { ObjectIdentifier($0 as AnyObject) }
        })
    }

    /// Use a session token so a slow completion cannot enter another recording.
    /// Multiple submissions within one session can finish out of order.
    public var onGPUTiming: ((GPUTiming) -> Void)? {
        didSet {
            nextSample = 0
            nextStageSample = 0
            timingSession &+= 1
            lastMeasuredScenes = []
        }
    }
    public var gpuTimingInterval: Double = 0.25
    public var measureGPUStages = false
    public var stageTimingInterval: Double = 0
    public var onFrameEncoded: ((UInt64, Double) -> Void)?
    public private(set) var lastMeasuredScenes: [GPUTiming.Scene] = []
    public private(set) var lastMeasuredMode = SceneDebugMode.normal
    public private(set) var measuredFrameID: UInt64 = 0
    private var nextSample = 0.0
    private var nextStageSample = 0.0
    private var timingSession: UInt64 = 0

    private func beginSample(at now: Double) -> GPUTimingSample? {
        guard onGPUTiming != nil, now >= nextSample else { return nil }
        nextSample = now + gpuTimingInterval
        measuredFrameID &+= 1
        let stages = measureGPUStages && now >= nextStageSample
        if stages { nextStageSample = now + stageTimingInterval }
        return GPUTimingSample(frameID: measuredFrameID, measureStages: stages) { [weak self, timingSession] result in
            guard let self, self.timingSession == timingSession else { return }
            self.onGPUTiming?(result)
        }
    }

    /// A transparent still of a subtree, shared by Snapshot and Clone View.
    public func picture(of layer: CALayer, scale: CGFloat, includesRoot: Bool = false) -> CGImage? {
        finishGPUWork()
        return capture(layer, scale: scale, includesRoot: includesRoot)
    }

    private func capture(_ layer: CALayer, scale: CGFloat, includesRoot: Bool = false) -> CGImage? {
        let width = (layer.bounds.width * scale).rounded(.down), height = (layer.bounds.height * scale).rounded(.down)
        guard width >= 1, height >= 1, width <= 8192, height <= 8192,
              let context = CGContext(
                  data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        // Subtrees omit the Mac renderer's flipped root. On iOS the whole tree is y-down.
        #if canImport(AppKit)
        let flip = !includesRoot
        #else
        let flip = true
        #endif
        if flip {
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
        }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        return context.makeImage()
    }

    private typealias CachedMirror = (stamp: Int, scale: CGFloat, image: CGImage)
    private var mirrorCache: [Key: CachedMirror] = [:]
    private var skippedMirrors = 0

    // One postorder walk. Each plain subtree contributes a fingerprint to its parent,
    // so overlapping sources do not retain or repeatedly compare entire resolved trees.
    private func updateMirrors(_ tree: ResolvedLayer, drawEffects: (Set<ObjectIdentifier>?) -> Void) {
        guard !mirrors.isEmpty else { mirrorCache.removeAll(); skippedMirrors = 0; return }
        var stamps: [Key: Int] = [:]
        var effects = Set<ObjectIdentifier>()
        func collect(_ node: ResolvedLayer, inside: Bool) -> Int? {
            let key = Key(id: node.id, instance: node.instance)
            let source = mirrors[key] != nil
            let included = source || inside
            let effect = node.shader != nil || node.value(.backgroundBlur).numberValue > 0
            if included, effect, let layer = layers[key] { effects.insert(ObjectIdentifier(layer)) }
            var cacheable = included && !effect && (node.kind == .view || node.kind == .ellipse)
                && node.scene == nil && node.drawing == nil
            var hash = Hasher()
            for child in node.children {
                if let stamp = collect(child, inside: included) { hash.combine(stamp) }
                else { cacheable = false }
            }
            guard cacheable else { return nil }
            var leaf = node
            leaf.children = []
            hash.combine(leaf)
            let stamp = hash.finalize()
            if source { stamps[key] = stamp }
            return stamp
        }
        _ = collect(tree, inside: false)
        var next: [Key: CachedMirror] = [:]
        if !effects.isEmpty { drawEffects(effects) }
        var waited = false
        defer {
            mirrors.removeAll(keepingCapacity: true)
            mirrorOrder.removeAll(keepingCapacity: true)
        }
        var captures: [Key: CGImage] = [:]
        var pixels = 16_777_216.0
        for key in mirrorOrder {
            guard let source = layers[key] else { continue }
            let side = max(source.bounds.width, source.bounds.height)
            guard side.isFinite, side > 0 else { continue }
            let scale = min(contentsScale, 2048 / side)
            let cost = source.bounds.width * scale * source.bounds.height * scale
            guard cost.isFinite, cost > 0, cost <= pixels else { continue }
            pixels -= cost
            let cache = stamps[key] != nil
            if cache, let previous = mirrorCache[key], previous.scale == scale, previous.stamp == stamps[key] {
                captures[key] = previous.image
                next[key] = previous
                continue
            }
            if !cache && !waited {
                finishGPUWork()
                waited = true
            }
            if let image = capture(source, scale: scale) {
                captures[key] = image
                if let stamp = stamps[key] { next[key] = (stamp, scale, image) }
            }
        }
        let skipped = mirrors.count - captures.count
        if skipped > 0, skipped != skippedMirrors {
            Logger(subsystem: "Tango", category: "Clone View").warning("Skipped \(skipped) missing, empty or over-budget mirror sources")
        }
        skippedMirrors = skipped
        mirrorCache = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (key, targets) in mirrors {
            for target in targets { target.contents = captures[key] }
        }
        CATransaction.commit()
    }

    public func render(_ tree: ResolvedLayer) {
        needsRefinement = false
        sceneModels.removeAll(keepingCapacity: true)
        usedModels.removeAll(keepingCapacity: true)
        defer { currentModels = currentModels.filter { usedModels.contains($0.key) } }
        let start = onGPUTiming == nil ? 0 : CACurrentMediaTime()
        let timing = beginSample(at: start)
        defer {
            if let timing {
                lastMeasuredMode = sceneDebugMode
                // A partial set of measurements cannot describe a frozen image.
                lastMeasuredScenes = timing.skippedScenes == 0 && timing.failedScenes == 0
                    && timing.cachedScenes == 0 ? timing.scenes : []
                onFrameEncoded?(measuredFrameID, (CACurrentMediaTime() - start) * 1000)
                timing.finishIfReady()
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawing = []
        visits = 0
        var seen: Set<Key> = []
        let screen = sync(tree, seen: &seen)
        if drawing != drawn {
            drawn = drawing
            onDrawnWebAssets?(drawn)
        }
        if contentLayer.sublayers?.first !== screen || contentLayer.sublayers?.count != 1 {
            contentLayer.sublayers = [screen]
        }
        for key in layers.keys where !seen.contains(key) {
            layers[key] = nil
            kinds[key] = nil
            clippers[key] = nil
            surfaces[key] = nil
            drawings[key] = nil
            scenes[key] = nil
            backdrops[key] = nil
            videos.removeValue(forKey: key)?.player?.stop()
        }
        CATransaction.commit()
        let staged = pendingScenes
        pendingScenes = []
        let shaders = pendingShaders
        pendingShaders = []
        let blurred = pendingBackdrops
        pendingBackdrops = []
        // What only reads the views inside it is drawn first, innermost first. Then, back to
        // front in one pass, whatever reads what is behind it: blurring views and shaders
        // that ask, mixed as the tree has them, so each sees this frame's of those behind it.
        var plain: [(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)] = []
        var behind: [BehindReader] = blurred.map { .blur(view: $0.view, backdrop: $0.backdrop, radius: $0.radius, order: $0.order) }
        for item in shaders {
            if ShaderSource.interface(of: item.shader.source).readsBehind {
                behind.append(.glass(surface: item.surface, shader: item.shader, size: item.size, view: item.view, order: item.order))
            } else {
                plain.append(item)
            }
        }
        behind = LayerRenderer.backToFront(behind)
        // Only Background Blur still reads back on the CPU. For glass, the
        // backdrop and effect follow earlier scene and shader passes on the
        // same queue. Give the compositor the surfaces submitted this frame.
        let waits = waitsForGPU || !blurred.isEmpty || (!usesMetalBackdrop && !behind.isEmpty)
        var latest: [ObjectIdentifier: Any] = [:]
        // A host lookup may check the filesystem. Share it across instances and
        // views for this frame only, including a missing file that might arrive later.
        var modelFiles: [String: URL?] = [:]
        func resolveModel(_ name: String) -> URL? {
            if let known = modelFiles[name] { return known }
            let url = modelURL?(name)
            modelFiles.updateValue(url, forKey: name)
            return url
        }
        for item in staged {
            draw(item.scene, on: item.surface, size: item.size, timing: timing, synchronous: waits, canSkip: behind.isEmpty, resolveModel: resolveModel)
            if !waits, !behind.isEmpty { latest[ObjectIdentifier(item.surface.display)] = item.surface.latest }
        }
        func drawEffects(_ sources: Set<ObjectIdentifier>?) {
            // Backdrop readers depend on earlier panes. Restrict the prepass to that
            // prefix and source effects. Ordinary shaders elsewhere need only the final pass.
            let lastReader = sources.flatMap { ids in behind.lastIndex { ids.contains(ObjectIdentifier($0.view)) } }
            let lastOrder = lastReader.map { behind[$0].order } ?? -1
            for item in plain {
                if let sources, item.order > lastOrder, !sources.contains(ObjectIdentifier(item.view)) { continue }
                item.surface.draw(item.shader, size: item.size, scale: contentsScale, textureURL: shaderTextureURL, timing: timing, synchronous: waits)
                if !waits, !behind.isEmpty { latest[ObjectIdentifier(item.surface.display)] = item.surface.latest }
            }
            for (index, reader) in behind.enumerated() {
                if sources != nil, index > (lastReader ?? -1) { break }
                switch reader {
                case let .blur(view, backdrop, radius, _):
                    drawBackdrop(backdrop, behind: view, radius: radius)
                case let .glass(surface, shader, size, view, _):
                    let scale = min(max(contentsScale.isFinite ? contentsScale : 1, 0.25), LayerRenderer.behindScale)
                    let reach = LayerRenderer.behindMargin * zoom(of: view)
                    let area = view.convert(view.bounds, to: rootLayer).insetBy(dx: -reach, dy: -reach)
                    var texture: MTLTexture?
                    if isOnScreen(view), let compiler = ShaderCompiler.shared {
                        if usesMetalBackdrop {
                            let backdrop = surface.backdrop ?? GlassBackdrop()
                            surface.backdrop = backdrop
                            texture = backdrop.draw(below: view, in: rootLayer, area: area, scale: scale, latest: latest, compiler: compiler)
                        }
                        if texture == nil {
                            if !waits { finishGPUWork() }
                            texture = picture(of: area, without: view, scale: scale).flatMap { compiler.texture(from: $0.context) }
                        }
                    }
                    // Even with a bitmap reader, the final pane has no CPU reader after it.
                    let waitForPane = waitsForGPU || (waits && index + 1 < behind.count)
                    surface.draw(
                        shader, size: size, scale: contentsScale, behind: texture, margin: LayerRenderer.behindMargin,
                        textureURL: shaderTextureURL, timing: timing, synchronous: waitForPane
                    )
                    if !waits { latest[ObjectIdentifier(surface.display)] = surface.latest }
                }
            }
        }
        // First solve dependencies with blank mirrors, then let shaders and backdrop
        // readers consume the captured images. Never capture a second generation.
        updateMirrors(tree, drawEffects: drawEffects)
        drawEffects(nil)
    }

    /// A view that reads what is drawn behind it: one that blurs it, or a shader that asks for it.
    enum BehindReader {
        case blur(view: CALayer, backdrop: CALayer, radius: CGFloat, order: Int)
        case glass(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)

        var view: CALayer {
            switch self {
            case let .blur(view, _, _, _), let .glass(_, _, _, view, _): view
            }
        }

        var order: Int {
            switch self {
            case let .blur(_, _, _, order), let .glass(_, _, _, _, order): order
            }
        }
    }

    /// The views that read what is behind them, back to front: the order the tree paints
    /// them in, so each is drawn after everything it can see.
    static func backToFront(_ readers: [BehindReader]) -> [BehindReader] {
        readers.sorted { $0.order < $1.order }
    }

    /// Whether drawing scene and shader views waits until the GPU has finished each frame.
    /// On (the default) for everything that reads a picture back right after a frame:
    /// `ViewerSnapshot`, papertool, recordings, thumbnails and tests. A host that only shows
    /// its frames (a live Viewer's display link, the player) turns it off. Live scenes
    /// can skip superseded poses while the GPU is busy. Background Blur still
    /// needs completed pixels. Call `finishGPUWork`
    /// before reading pixels after a frame that did not wait.
    public var waitsForGPU = true
    public var refineSnapshots = false

    /// Waits until everything drawn so far is finished on the GPU.
    public func finishGPUWork() {
        ShaderCompiler.shared?.finishWork()
        // What a frame that did not wait drew is shown once finished: show it now, so the
        // picture taken next has it.
        for surface in scenes.values { surface.settle() }
        for surface in surfaces.values { surface.settle() }
    }

    // MARK: Scenes

    /// Whether scenes are drawn at all here, and whether with rays (shadows, mirrors): a
    /// GPU that traces none, such as the iOS Simulator's, draws them without.
    public static var drawsScenes: Bool { SceneRendering.shared != nil }
    public static var tracesRays: Bool { SceneRendering.shared?.traced != nil }

    /// What reads model files: one for the device, so a file is read once.
    private var models: SceneModels? { SceneRendering.shared?.models }

    private func draw(_ scene: SceneUse, on surface: SceneSurface, size: CGSize, timing: GPUTimingSample?,
                      synchronous: Bool, canSkip: Bool, resolveModel: (String) -> URL?) {
        var scene = scene.applyingMaterials()
        timing?.requestedQuality = scene.value("rayQuality").textValue
        let automatic = movingPreview && scene.value("rayQuality").textValue == "Automatic"
        if automatic { scene.values["rayQuality"] = .text("Reflections") }
        let temporal = movingPreview && !synchronous && scene.value("backdrop").boolValue && scene.value("temporal").textValue != "Off"
        let scale = automatic && !temporal ? min(contentsScale, 1.5) : contentsScale
        // The Poly Haven files it shows are web assets the document keeps, as fonts are.
        if let name = scene.environmentFile.flatMap(PolyHaven.Name.init) { drawing.formUnion(name.assets(as: .hdri)) }
        for object in scene.objects {
            if object.shape == .model || object.shape == .particles, let name = object.modelName.flatMap(PolyHaven.Name.init) {
                drawing.formUnion(name.assets(as: .model))
            }
            if let name = object.textureName.flatMap(PolyHaven.Name.init) { drawing.formUnion(name.assets(as: .texture)) }
        }
        // Where each model's file is now: another file under the same name is another picture.
        var files: [String: URL] = [:]
        var stamp = Hasher()
        for object in scene.objects where object.shape == .model || (object.shape == .particles && object.modelName != nil) {
            guard let name = object.modelName else { continue }
            guard let url = resolveModel(name) else {
                if object.shape == .model { sceneModels[name] = .empty }
                continue
            }
            usedModels.insert(url)
            if currentModels[url] == nil {
                currentModels[url] = models?.model(at: url, waits: !loadsModelsInBackground)
            }
            guard let loaded = currentModels[url] else {
                sceneModels[name] = .empty
                continue
            }
            if object.shape == .model { sceneModels[name] = loaded.surface ?? .empty }
            files[object.id] = url
            stamp.combine(object.id)
            stamp.combine(url)
        }
        // Each object's maps: its own texture's, or a Poly Haven model's bumps and finish
        // (its color is in its file).
        var materials: [String: (maps: PolyHaven.TextureSet<URL>, emission: URL?, height: URL?, mask: URL?)] = [:]
        for object in scene.objects where object.takesMaterial {
            var files: PolyHaven.TextureSet<URL>?
            if let name = object.textureName {
                files = textureFiles?(name)
            } else if object.shape == .model || object.shape == .particles, let name = object.modelName, PolyHaven.Name(name) != nil {
                files = modelMaps?(name)
            }
            // Individual maps are local document assets, like shader texture inputs.
            func local(_ key: String) -> URL? {
                guard let name = object.values[key]?.textValue.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
                return shaderTextureURL?(name)
            }
            var maps = files ?? PolyHaven.TextureSet()
            maps.normal = local("normalMap") ?? maps.normal
            maps.arm = local("armMap") ?? maps.arm
            let emission = local("emissionMap")
            let height = [SceneObject.Shape.plane, .sphere, .model, .particles].contains(object.shape) ? local("heightMap") : nil
            let mask = object.shape == .particles ? local("scatterMask") : nil
            guard !maps.all.isEmpty || emission != nil || height != nil || mask != nil else { continue }
            materials[object.id] = (maps, emission, height, mask)
            stamp.combine(height)
            stamp.combine(mask)
            stamp.combine(object.id)
            stamp.combine(maps)
            stamp.combine(emission)
        }
        var environment: SceneEnvironment?
        if let name = scene.environmentFile, let url = environmentURL?(name) {
            environment = SceneRendering.shared?.environments.environment(at: url, waits: waitsForGPU)
            stamp.combine(url)
            // Drawn again once it has been read in the background.
            stamp.combine(environment != nil)
        }
        surface.draw(scene, size: size, scale: scale, models: stamp.finalize(), synchronous: synchronous, timing: timing, environment: environment,
            refine: refineSnapshots || (!waitsForGPU && !movingPreview), temporal: temporal, moving: movingPreview && canSkip, debugMode: sceneDebugMode,
            maps: { object in materials[object.id].flatMap { SceneRendering.shared?.textures.maps($0.maps, emission: $0.emission, height: $0.height, mask: $0.mask) } }
        ) { [currentModels] object in
            files[object.id].flatMap { currentModels[$0]?.parts } ?? []
        }
        if surface.needsRefinement { needsRefinement = true }
    }

    /// Why a model's file shows nothing in a scene, in words for the person, or nil when
    /// it can be drawn. `name` is the asset's name.
    public func modelProblem(_ name: String, waits: Bool = true) -> String? {
        guard let url = modelURL?(name) else { return "There is no file called “\(name)” in the document." }
        guard let models else { return nil }
        return models.model(at: url, waits: waits)?.problem
    }

    /// Posted when a model or HDRI loaded in the background is ready: whatever shows scenes draws
    /// again (the Viewer and the player do).
    public static let sceneEnvironmentDidLoad = SceneEnvironments.didLoad

    /// Why a scene's HDRI shows nothing, in words for the person, or nil when it can be
    /// drawn (or is a preset).
    public func environmentProblem(_ name: String) -> String? {
        guard let url = environmentURL?(name) else { return nil }
        return SceneRendering.shared?.environments.problem(at: url)
    }

    /// The extensions of the model files a scene can show.
    public static var modelExtensions: Set<String> { SceneModels.extensions }

    // MARK: What is behind a view

    /// A picture of what is drawn before `view` in a place of the root, with the view and
    /// everything painted after it left out: the views after it, and the views after each
    /// of the views it is in. Made the way snapshots are, so it is the same with no window.
    /// The picture is the other way up from the tree, row for row.
    private func picture(of place: CGRect, without view: CALayer, scale: CGFloat) -> (context: CGContext, place: CGRect)? {
        guard place.origin.x.isFinite, place.origin.y.isFinite,
              place.width.isFinite, place.height.isFinite,
              scale.isFinite, scale > 0 else { return nil }
        let width = (place.width * scale).rounded(.up), height = (place.height * scale).rounded(.up)
        guard width.isFinite, height.isFinite, width >= 1, height >= 1, width <= 4096, height <= 4096,
              let context = CGContext(
                  data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: Int(width) * 4,
                  space: ShaderSurface.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var hidden: [CALayer] = []
        var current = view
        var includesItself = true
        while current !== rootLayer, let parent = current.superlayer {
            let siblings = parent.sublayers ?? []
            if let index = siblings.firstIndex(where: { $0 === current }) {
                for sibling in siblings[(includesItself ? index : index + 1)...] where !sibling.isHidden {
                    sibling.isHidden = true
                    hidden.append(sibling)
                }
            }
            includesItself = false
            current = parent
        }
        // Drawing a tree on the CPU costs every layer in it, wherever it is, so what lies
        // wholly outside the picture is left out too.
        cull(rootLayer, outside: place, into: &hidden)
        // The root is drawn top down into the bitmap, so its own coordinates place the picture.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -place.minX, y: -place.minY)
        rootLayer.render(in: context)
        for layer in hidden { layer.isHidden = false }
        return (context, place)
    }

    /// Hides the layers in `layer` that draw nothing inside `place` (in the root's
    /// coordinates), adding them to `hidden`. A layer that clips is left out whole when it
    /// is outside; one that does not is looked into, since what is in it may reach further.
    private func cull(_ layer: CALayer, outside place: CGRect, into hidden: inout [CALayer]) {
        for child in layer.sublayers ?? [] where !child.isHidden {
            let leaf = child.sublayers?.isEmpty ?? true
            if Self.outside(child, area: place, root: rootLayer) {
                child.isHidden = true
                hidden.append(child)
            } else if !leaf {
                cull(child, outside: place, into: &hidden)
            }
        }
    }

    static func outside(_ child: CALayer, area: CGRect, root: CALayer) -> Bool {
        var reach = child.borderWidth
        // A shape's stroke is centered on its outline, so half of it lies outside.
        if let shape = child as? CAShapeLayer, shape.strokeColor != nil { reach += shape.lineWidth / 2 }
        if child.shadowOpacity > 0 {
            reach += child.shadowRadius * 2 + max(abs(child.shadowOffset.width), abs(child.shadowOffset.height))
        }
        reach *= zoom(of: child, root: root)
        guard reach.isFinite else { return false }
        let box = child.convert(child.bounds, to: root).insetBy(dx: -reach, dy: -reach)
        guard box.origin.x.isFinite, box.origin.y.isFinite, box.width.isFinite, box.height.isFinite else { return false }
        let leaf = child.sublayers?.isEmpty ?? true
        return !box.intersects(area) && (leaf || child.masksToBounds)
    }

    /// How large one of a view's points is in the root: the Viewer's or the Canvas's zoom.
    private func zoom(of view: CALayer) -> CGFloat { Self.zoom(of: view, root: rootLayer) }

    private static func zoom(of view: CALayer, root: CALayer) -> CGFloat {
        let width = view.bounds.width
        guard width > 0 else { return 1 }
        let shown = view.convert(view.bounds, to: root).width / width
        return shown.isFinite && shown > 0 ? shown : 1
    }

    /// Whether a layer is in the tree that is on screen. The views in a shader view are
    /// not: they are drawn into a picture of their own, with nothing behind them to read.
    private func isOnScreen(_ view: CALayer) -> Bool {
        var current: CALayer? = view
        while let layer = current {
            if layer === rootLayer { return true }
            current = layer.superlayer
        }
        return false
    }

    // MARK: Background blur

    /// The layer that shows what is behind a view, blurred. It is filled in `drawBackdrop`,
    /// once the whole tree is where it belongs.
    private func backdrop(for key: Key, in layer: CALayer, node: ResolvedLayer, radius: CGFloat, order: Int) -> CALayer {
        let back = backdrops[key] ?? CALayer()
        if backdrops[key] == nil {
            back.masksToBounds = true
            // The blurred picture, and over it the view's fill.
            let picture = CALayer(), tint = CALayer()
            picture.contentsGravity = .resize
            // The tree is drawn top down, and a picture taken of it is the other way up.
            picture.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
            back.sublayers = [picture, tint]
            backdrops[key] = back
        }
        back.frame = layer.bounds
        back.cornerRadius = layer.cornerRadius
        back.cornerCurve = layer.cornerCurve
        // The fill goes over the picture, so the view's own layer has none.
        let fill = node.value(.fill).colorValue.cgColor
        back.sublayers?.last?.frame = back.bounds
        back.sublayers?.last?.backgroundColor = fill
        layer.backgroundColor = nil
        pendingBackdrops.append((layer, back, radius, order))
        return back
    }

    /// Takes a picture of what is drawn before `view` where it stands, blurs it, lays the
    /// view's fill over it and gives it to `back`. The picture is made the way snapshots
    /// are, so it is the same in a window, in a recording and with no window at all.
    private func drawBackdrop(_ back: CALayer, behind view: CALayer, radius: CGFloat) {
        // The radius is in the prototype's points; on screen it is as much larger as the view is.
        let radius = finite(radius) * zoom(of: view)
        let area = isOnScreen(view) ? view.convert(view.bounds, to: rootLayer).intersection(rootLayer.bounds) : .zero
        // Half the pixels are plenty for something blurred, and a quarter of the work.
        let scale = min(max(contentsScale.isFinite ? contentsScale : 1, 0.25), 1) * (radius >= 4 ? 0.5 : 1)
        let margin = (radius * 2).rounded(.up)
        guard radius.isFinite, radius > 0, area.origin.x.isFinite, area.origin.y.isFinite,
              area.width >= 1, area.height >= 1,
              let taken = picture(of: area.insetBy(dx: -margin, dy: -margin), without: view, scale: scale) else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            back.sublayers?.first?.contents = nil
            CATransaction.commit()
            return
        }
        let context = taken.context
        let width = CGFloat(context.width), height = CGFloat(context.height)

        guard let picture = context.makeImage() else { return }
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let inner = CGRect(x: margin * scale, y: margin * scale, width: area.width * scale, height: area.height * scale)
        let soft = CIImage(cgImage: picture).clampedToExtent()
            .applyingGaussianBlur(sigma: Double(radius * scale) / 2)
            .cropped(to: extent)
        let image = LayerRenderer.blurContext.createCGImage(soft, from: inner, format: .RGBA8, colorSpace: ShaderSurface.colorSpace)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The view may reach past the screen: the picture covers the part that is on it.
        let frame = rootLayer.convert(area, to: view)
        if frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width.isFinite, frame.height.isFinite {
            back.sublayers?.first?.frame = frame
        }
        back.sublayers?.first?.contents = image
        CATransaction.commit()
    }

    /// The Core Animation layer currently showing a document layer.
    public func layer(for id: LayerID, instance: Int = 0) -> CALayer? { layers[Key(id: id, instance: instance)] }

    // Internal inspection helpers for tests.
    func videoPlayer(for id: LayerID, instance: Int = 0) -> VideoPlayer? { videos[Key(id: id, instance: instance)]?.player }
    func hasVideoEntry(for id: LayerID, instance: Int = 0) -> Bool { videos[Key(id: id, instance: instance)] != nil }
    func hasDrawingEntry(for id: LayerID, instance: Int = 0) -> Bool { drawings[Key(id: id, instance: instance)] != nil }
    func hasBackdropEntry(for id: LayerID, instance: Int = 0) -> Bool { backdrops[Key(id: id, instance: instance)] != nil }

    // MARK: Reconciliation

    private func makeLayer(for kind: LayerKind) -> CALayer {
        switch kind {
        case .ellipse:
            return CAShapeLayer()
        case .text:
            let text = CATextLayer()
            text.isWrapped = true
            text.alignmentMode = .left
            text.truncationMode = .none
            return text
        default:
            return CALayer()
        }
    }

    private func sync(_ node: ResolvedLayer, seen: inout Set<Key>) -> CALayer {
        let key = Key(id: node.id, instance: node.instance)
        seen.insert(key)
        let order = visits
        visits += 1
        let layer: CALayer
        let surface = node.kind == .view && node.shader != nil ? surfaces[key] ?? ShaderCompiler.shared.map(ShaderSurface.init) : nil
        if let existing = layers[key], kinds[key] == node.kind, (surfaces[key] == nil) == (surface == nil) {
            layer = existing
        } else {
            if kinds[key] != node.kind {
                clippers[key] = nil
                drawings[key] = nil
                scenes[key] = nil
                backdrops[key] = nil
                videos.removeValue(forKey: key)?.player?.stop()
            }
            layer = makeLayer(for: node.kind)
            layers[key] = layer
            kinds[key] = node.kind
        }

        surfaces[key] = surface
        apply(node, to: layer)

        if let surface, let shader = node.shader {
            // The view's fill and the views in it go into a picture; the layer on screen
            // shows what the shader makes of it, and keeps the corners, border and shadow.
            clippers[key] = nil
            drawings[key] = nil
            scenes[key] = nil
            backdrops[key] = nil
            videos.removeValue(forKey: key)?.player?.stop()
            let children = node.children.map { sync($0, seen: &seen) }
            let current = surface.content.sublayers ?? []
            if current.count != children.count || !zip(current, children).allSatisfy({ $0 === $1 }) {
                surface.content.sublayers = children
            }
            surface.content.backgroundColor = node.value(.fill).colorValue.cgColor
            surface.display.name = node.name
            surface.display.bounds = layer.bounds
            surface.display.position = .zero
            surface.display.cornerRadius = layer.cornerRadius
            if layer.sublayers?.first !== surface.display || layer.sublayers?.count != 1 { layer.sublayers = [surface.display] }
            layer.backgroundColor = nil
            layer.masksToBounds = false
            pendingShaders.append((surface, shader, layer.bounds.size, layer, order))
            return layer
        }

        // A Camera view's only sublayer is the live camera picture, managed in `apply`.
        // A text field's sublayers are its text and caret, managed there too.
        if node.kind != .view {
            scenes[key] = nil
            backdrops[key] = nil
        }
        if node.kind != .video {
            videos.removeValue(forKey: key)?.player?.stop()
        }
        if node.kind == .camera || node.kind == .textField {
            clippers[key] = nil
            drawings[key] = nil
            return layer
        }
        if node.kind == .video {
            clippers[key] = nil
            drawings[key] = nil
            showVideo(node, key: key, in: layer)
            return layer
        }
        var children = node.children.map { sync($0, seen: &seen) }
        // What an extension drew goes under the views inside the view.
        if let drawing = node.drawing {
            children.insert(drawn(drawing, for: key, in: layer), at: 0)
        } else {
            drawings[key] = nil
        }
        // A scene is drawn there too, over the view's fill.
        if node.kind == .view, let scene = node.scene, let surface = scenes[key] ?? SceneRendering.shared.map(SceneSurface.init) {
            scenes[key] = surface
            surface.display.name = node.name
            surface.display.frame = CGRect(origin: .zero, size: layer.bounds.size)
            surface.display.cornerRadius = layer.cornerRadius
            surface.display.cornerCurve = layer.cornerCurve
            children.insert(surface.display, at: 0)
            pendingScenes.append((surface, scene, layer.bounds.size))
        } else {
            scenes[key] = nil
        }
        // And under that, what is behind the view, blurred, when it asks for it.
        let blur = node.kind == .view ? CGFloat(finite(node.value(.backgroundBlur).numberValue)) : 0
        if blur > 0 {
            children.insert(backdrop(for: key, in: layer, node: node, radius: min(blur, 100), order: order), at: 0)
        } else {
            backdrops[key] = nil
        }
        let host = contentHost(of: node, key: key, in: layer)
        let current = host.sublayers ?? []
        if current.count != children.count || !zip(current, children).allSatisfy({ $0 === $1 }) {
            host.sublayers = children
        }
        return layer
    }

    /// The layer that shows a drawing, with its picture made again if the drawing, the
    /// view's size or the scale changed.
    private func drawn(_ drawing: Drawing, for key: Key, in layer: CALayer) -> CALayer {
        let size = layer.bounds.size
        let scale = safeContentsScale
        var entry = drawings[key] ?? (CALayer(), -1, .zero, 0)
        if entry.stamp != drawing.stamp || entry.size != size || entry.scale != scale {
            let provider = imageProvider
            entry.layer.contents = DrawingRasterizer.image(drawing, size: size, scale: scale) { provider?($0) }
            entry.layer.contentsScale = scale
            entry.layer.contentsGravity = .resize
            entry.layer.masksToBounds = true
            entry.stamp = drawing.stamp
            entry.size = size
            entry.scale = scale
        }
        entry.layer.frame = CGRect(origin: .zero, size: size)
        entry.layer.cornerRadius = layer.cornerRadius
        entry.layer.cornerCurve = layer.cornerCurve
        drawings[key] = entry
        return entry.layer
    }

    /// The layer a view's children go in: the view's own, or the clipping layer inside it
    /// when the view both clips and casts a shadow.
    private func contentHost(of node: ResolvedLayer, key: Key, in layer: CALayer) -> CALayer {
        let shadowRadius = finite(node.value(.shadowRadius).numberValue).clampedFinite(0...LayerRenderer.maxShadowRadius)
        guard node.kind == .view, node.clips, shadowRadius > 0 else {
            if let clipper = clippers.removeValue(forKey: key) {
                clipper.sublayers = nil
                clipper.removeFromSuperlayer()
            }
            return layer
        }
        let clipper = clippers[key] ?? CALayer()
        if clippers[key] == nil {
            clipper.masksToBounds = true
            clipper.cornerCurve = .continuous
            clippers[key] = clipper
            layer.sublayers = [clipper]
        }
        clipper.frame = layer.bounds
        clipper.cornerRadius = layer.cornerRadius
        return clipper
    }

    private func apply(_ node: ResolvedLayer, to layer: CALayer) {
        let size = node.size
        let origin = node.origin
        let width = max(finite(size.width), 0)
        let height = max(finite(size.height), 0)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let scaleFactor = safeContentsScale

        layer.bounds = bounds
        layer.position = CGPoint(x: finite(finite(origin.x) + width / 2), y: finite(finite(origin.y) + height / 2))
        let scale = finite(node.scale, or: 1)
        let rotation = finite(node.rotation)
        let transform = CGAffineTransform(rotationAngle: rotation * .pi / 180).scaledBy(x: scale, y: scale)
        if transform.a.isFinite, transform.b.isFinite, transform.c.isFinite,
           transform.d.isFinite, transform.tx.isFinite, transform.ty.isFinite {
            layer.setAffineTransform(transform)
        } else {
            layer.setAffineTransform(.identity)
        }
        layer.opacity = Float(min(max(finite(node.opacity, or: 1), 0), 1))
        if layer.contentsScale != scaleFactor {
            layer.contentsScale = scaleFactor
            // Text keeps the picture it made at the old density, and inside a shader view,
            // which is drawn off screen, nothing makes it draw another: on iOS it then
            // shows twice, at two sizes. So it is drawn again here, at once.
            if layer is CATextLayer {
                layer.contents = nil
                layer.setNeedsDisplay()
                layer.displayIfNeeded()
            }
        }

        let cornerRadius = max(min(finite(node.value(.cornerRadius).numberValue), min(width, height) / 2), 0)

        switch node.kind {
        case .screen:
            layer.backgroundColor = node.value(.fill).colorValue.cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true

        case .camera:
            layer.backgroundColor = ColorValue(white: 0.12).cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            if let live = cameraLayerProvider?() {
                // The glyph shown until the camera came would stay under the picture.
                if layer.contents != nil { layer.contents = nil }
                if live.superlayer !== layer {
                    live.removeFromSuperlayer()
                    layer.sublayers = [live]
                }
                live.frame = bounds
            } else {
                // No camera here (the Canvas, or a player without one): a camera glyph.
                layer.sublayers = nil
                layer.contentsGravity = .center
                layer.contents = symbolImage("camera.fill", weight: 400, color: ColorValue(white: 0.45), height: min(height * 0.25, 44))
                layer.contentsScale = scaleFactor
            }

        case .video:
            // The picture is a sublayer, managed in `showVideo`; around it, the fill.
            layer.backgroundColor = node.value(.fill).colorValue.cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true

        case .component:
            // Only seen when the component's definition is missing.
            layer.backgroundColor = ColorValue(white: 0.5, alpha: 0.2).cgColor

        case .symbol:
            layer.contentsGravity = .resizeAspect
            layer.contents = iconImage(
                node.value(.symbol).textValue,
                weight: finite(node.value(.fontWeight).numberValue, or: 400),
                color: node.value(.fill).colorValue,
                width: width,
                height: height
            )

        case .view:
            layer.backgroundColor = node.value(.fill).colorValue.cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.borderWidth = max(finite(node.value(.strokeWidth).numberValue), 0)
            layer.borderColor = node.value(.strokeColor).colorValue.cgColor
            applyShadow(node, to: layer, path: CGPath(
                roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil
            ))
            // A shadow lies outside the bounds, so a view with one clips in `contentHost`.
            layer.masksToBounds = node.clips && layer.shadowOpacity == 0

        case .ellipse:
            guard let shape = layer as? CAShapeLayer else { break }
            let path = CGPath(ellipseIn: bounds, transform: nil)
            shape.path = path
            shape.fillColor = node.value(.fill).colorValue.cgColor
            let stroke = max(finite(node.value(.strokeWidth).numberValue), 0)
            shape.lineWidth = stroke
            shape.strokeColor = stroke > 0 ? node.value(.strokeColor).colorValue.cgColor : nil
            applyShadow(node, to: layer, path: path)

        case .text:
            guard let text = layer as? CATextLayer else { break }
            let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
            text.string = node.value(.text).textValue
            text.font = font(of: node, size: fontSize)
            text.fontSize = fontSize
            text.foregroundColor = node.value(.textColor).colorValue.cgColor
            let singleLine = node.value(.singleLine).boolValue
            text.isWrapped = !singleLine
            // Text that sizes itself to its content always fits, so it is never cut short.
            text.truncationMode = singleLine && node.value(.widthMode).textValue != "Auto" ? .end : .none
            switch node.value(.textAlignment).textValue {
            case "Center": text.alignmentMode = .center
            case "Right": text.alignmentMode = .right
            default: text.alignmentMode = .left
            }

        case .textField:
            layer.backgroundColor = node.value(.fill).colorValue.cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.borderWidth = max(finite(node.value(.strokeWidth).numberValue), 0)
            layer.borderColor = node.value(.strokeColor).colorValue.cgColor
            applyField(node, to: layer, width: width, height: height)

        case .image:
            let name = node.value(.image).textValue
            let mirror = name.hasPrefix("clone:") ? Self.mirrorKey(name) : nil
            if let key = mirror {
                if mirrors[key] == nil { mirrorOrder.append(key) }
                mirrors[key, default: []].append(layer)
                layer.contents = nil
            } else {
                layer.contents = name.isEmpty ? nil : imageProvider?(name)
            }
            // Gray says there is no picture. One that is on its way (a fetched photo, a
            // picture an AI patch makes) leaves what is behind it showing, such as the
            // photo's color; a missing asset is still gray.
            let pending = mirror != nil || name.hasPrefix("fetched:") || name.hasPrefix("ai:") || name.hasPrefix("capture:")
            layer.backgroundColor = layer.contents == nil && !pending ? ColorValue(white: 0.9).cgColor : nil
            layer.contentsGravity = .resizeAspectFill
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        }
    }

    /// A Video view shows the frame at its playhead: from its player while one plays it,
    /// and otherwise a picture made from the file at that very time.
    private func showVideo(_ node: ResolvedLayer, key: Key, in layer: CALayer) {
        let entry = videos[key] ?? VideoEntry()
        videos[key] = entry
        if layer.sublayers?.first !== entry.picture || layer.sublayers?.count != 1 { layer.sublayers = [entry.picture] }
        let bounds = layer.bounds
        let scaleFactor = safeContentsScale
        entry.picture.frame = bounds
        entry.picture.cornerRadius = layer.cornerRadius
        entry.picture.cornerCurve = .continuous
        entry.picture.contentsGravity = node.value(.contentMode).textValue == "Fit" ? .resizeAspect : .resizeAspectFill
        if entry.glyph.contents == nil || entry.glyph.bounds.size != bounds.size || entry.glyph.contentsScale != scaleFactor {
            entry.glyph.contentsScale = scaleFactor
            entry.glyph.contents = symbolImage("play.rectangle.fill", weight: 400, color: ColorValue(white: 0.5), height: min(bounds.height * 0.25, 44))
        }
        entry.glyph.frame = bounds

        let source = node.value(.video).textValue
        let stored = node.value(.time).numberValue
        let rawTime = node.playhead?.time ?? stored
        let time = rawTime.isFinite ? max(rawTime, 0) : 0
        let moving = node.playhead?.isPlaying ?? false
        if source != entry.source {
            entry.player?.stop()
            entry.player = nil
            entry.source = source
            entry.picture.contents = nil
        }
        guard !source.isEmpty, let url = videoURL?(source) else {
            if !source.isEmpty { onVideoFailure?(source) }
            entry.picture.contents = nil
            entry.glyph.isHidden = false
            return
        }
        // The same name can come to mean another file (a movie chosen again in the Inspector).
        if let player = entry.player, player.url != url {
            player.stop()
            entry.player = nil
        }

        if playsVideo {
            let player = entry.player ?? {
                let made = VideoPlayer(url: url)
                made.picture = entry.picture
                made.glyph = entry.glyph
                made.onDuration = { [weak self] in self?.onVideoDuration?(source, $0) }
                made.onFailure = { [weak self] in self?.onVideoFailure?(source) }
                entry.player = made
                return made
            }()
            player.follow(
                time: time, playing: moving, rate: node.value(.playbackRate).numberValue,
                muted: node.value(.muted).boolValue, volume: node.value(.volume).numberValue
            )
            // Show an already-cached still while the player loads its first frame, without
            // blocking MainActor on synchronous AVAssetImageGenerator decoding.
            if !moving, url.isFileURL, entry.picture.contents == nil,
               let still = VideoStills.shared.cachedPicture(of: url, at: time) {
                entry.picture.contents = still
                entry.glyph.isHidden = true
            }
            return
        }

        if url.isFileURL, VideoStills.shared.duration(of: url) == nil {
            onVideoFailure?(source)
        }
        if url.isFileURL, let still = VideoStills.shared.picture(of: url, at: time) {
            if let seconds = VideoStills.shared.duration(of: url) { onVideoDuration?(source, seconds) }
            entry.picture.contents = still
            entry.glyph.isHidden = true
        } else {
            entry.picture.contents = nil
            entry.glyph.isHidden = false
        }
    }

    /// The tint of the caret in a text field being typed in.
    public static let caretColor = ColorValue(red: 0, green: 0.478, blue: 1)

    /// A text field is a clipped line of text (or its placeholder) and, while it is being
    /// typed in, a blinking caret after the text. The blink is a Core Animation animation,
    /// so it costs the prototype no frames.
    private func applyField(_ node: ResolvedLayer, to layer: CALayer, width: Double, height: Double) {
        let clip: CALayer
        let text: CATextLayer
        let caret: CALayer
        if let parts = layer.sublayers, parts.count == 2, let existing = parts[0].sublayers?.first as? CATextLayer {
            clip = parts[0]
            text = existing
            caret = parts[1]
        } else {
            clip = CALayer()
            clip.masksToBounds = true
            clip.anchorPoint = .zero
            text = CATextLayer()
            text.anchorPoint = .zero
            text.isWrapped = false
            text.truncationMode = .none
            text.alignmentMode = .left
            clip.addSublayer(text)
            caret = CALayer()
            caret.anchorPoint = .zero
            caret.cornerRadius = 1
            layer.sublayers = [clip, caret]
        }

        let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
        let font = font(of: node, size: fontSize) as PlatformFont
        let typed = node.value(.text).textValue
        let shown = typed.isEmpty ? node.value(.placeholder).textValue : typed
        let color = finiteColor(node.value(.textColor).colorValue)
        let lineHeight = max(finite((font.ascender - font.descender + font.leading).rounded(.up)), 0)
        let textWidth = max(finite((shown as NSString).size(withAttributes: [.font: font]).width.rounded(.up)), 0)
        let typedWidth = typed.isEmpty ? 0 : textWidth

        let padding = max(min(finite(node.value(.padding).numberValue), width / 2), 0)
        let available = max(finite(width - padding * 2), 0)
        // Where the text starts inside the padding. Text longer than the field keeps its end,
        // where the typing happens, in view.
        var start = 0.0
        switch node.value(.textAlignment).textValue {
        case "Center": start = finite((available - textWidth) / 2)
        case "Right": start = finite(available - textWidth)
        default: break
        }
        if node.isEditing, typedWidth > available - 2 { start = finite(available - typedWidth - 2) }
        if !node.isEditing { start = max(start, 0) }
        let lineY = finite(((height - lineHeight) / 2).rounded())

        clip.bounds = CGRect(x: 0, y: 0, width: available, height: height)
        clip.position = CGPoint(x: padding, y: 0)
        text.contentsScale = safeContentsScale
        text.string = shown
        text.font = font
        text.fontSize = fontSize
        text.foregroundColor = (typed.isEmpty
            ? ColorValue(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha * 0.3)
            : color).cgColor
        text.truncationMode = node.isEditing ? .none : .end
        let textBoundsWidth = node.isEditing
            ? finite(textWidth + 2)
            : max(min(finite(textWidth + 2), finite(available - start)), 0)
        text.bounds = CGRect(x: 0, y: 0, width: max(textBoundsWidth, 0), height: lineHeight)
        text.position = CGPoint(x: start, y: lineY)

        caret.isHidden = !node.isEditing
        caret.backgroundColor = Self.caretColor.cgColor
        caret.bounds = CGRect(x: 0, y: 0, width: 2, height: lineHeight)
        let caretStart = typed.isEmpty
            ? max(start, 0) + (node.value(.textAlignment).textValue == "Center" ? textWidth / 2 : 0)
            : finite(start + typedWidth)
        caret.position = CGPoint(x: finite(padding + min(max(finite(caretStart), 0), available)), y: lineY)
        if node.isEditing {
            if caret.animation(forKey: "blink") == nil {
                let blink = CAKeyframeAnimation(keyPath: "opacity")
                blink.values = [1, 1, 0, 0]
                blink.keyTimes = [0, 0.55, 0.55, 1]
                blink.calculationMode = .discrete
                blink.duration = 1.1
                blink.repeatCount = .infinity
                caret.add(blink, forKey: "blink")
            }
        } else {
            caret.removeAnimation(forKey: "blink")
        }
    }

    /// The font a text or a text field is set in: the same `FontBook` face layout measured.
    private func font(of node: ResolvedLayer, size: Double) -> CTFont {
        let family = node.value(.fontFamily).textValue
        let weight = finite(node.value(.fontWeight).numberValue, or: 400), italic = node.value(.italic).boolValue
        if !FontBook.isSystemDesign(family), onDrawnWebAssets != nil, let asset = fontAsset(family, weight, italic) {
            drawing.insert(asset)
        }
        if !FontBook.isSystemDesign(family), onFont != nil {
            // Once per face, and again after fonts are registered (one may have failed).
            if reportedGeneration != FontBook.generation {
                reportedFonts.removeAll()
                reportedGeneration = FontBook.generation
            }
            // A cable can name a new family every frame: what was heard is forgotten past a
            // few hundred faces, and only means some are heard again.
            if reportedFonts.count >= Self.mostReportedFonts { reportedFonts.removeAll() }
            if reportedFonts.insert("\(family)|\(GoogleFonts.weight(weight))|\(italic)").inserted { onFont?(family, weight, italic) }
        }
        return FontBook.font(family: family, size: size, weight: weight, italic: italic)
    }

    /// Hears every family other than the system's that text is set in, with its weight and
    /// slant, before it is set: the host makes sure a Google family is registered (or on its
    /// way) and the editor keeps its file in the document.
    /// Hears the fetched fonts and icons (`web.…` assets) the last render drew, whenever
    /// that set changes: the whole set, which replaces what it said before, so what a
    /// document stops drawing can be let go.
    public var onDrawnWebAssets: ((Set<String>) -> Void)?
    private var drawing: Set<String> = []
    private var drawn: Set<String> = []
    private var fontAssets: [String: String?] = [:]

    private func fontAsset(_ family: String, _ weight: Double, _ italic: Bool) -> String? {
        let key = "\(family)|\(GoogleFonts.weight(weight))|\(italic)"
        if let known = fontAssets[key] { return known }
        let name = GoogleFonts.family(family).flatMap { found in
            GoogleFonts.style(of: found, weight: weight, italic: italic).map { GoogleFonts.assetName(family: found, style: $0) }
        }
        if fontAssets.count > 500 { fontAssets.removeAll() }
        fontAssets[key] = name
        return name
    }

    public var onFont: ((String, Double, Bool) -> Void)? {
        didSet { reportedFonts.removeAll() }
    }
    private var reportedFonts: Set<String> = []
    private var reportedGeneration = -1
    /// How many faces a renderer remembers having reported.
    static let mostReportedFonts = 512
    /// How many faces it remembers now; for tests.
    var reportedFontCount: Int { reportedFonts.count }

    /// Hears every face again on the next render: after a fetch failed, say, or when the
    /// document's assets changed.
    public func reportFontsAgain() { reportedFonts.removeAll() }

    /// Finds the glyphs of icon sets that are not shipped (Material Symbols): from the
    /// document's assets, or fetched. Nil, or nil for an icon, draws nothing until it is
    /// there; the host draws again when it arrives.
    public var iconProvider: ((IconName, Double) -> VectorGlyph?)?

    /// The most pixels an icon or system symbol rasterization may have on either side.
    static let maxIconPixels = 4096

    /// What a Symbol view shows: an SF Symbol sized to its height, or an icon of another set
    /// fitted into its frame.
    private func iconImage(_ value: String, weight: Double, color: ColorValue, width: Double, height: Double) -> CGImage? {
        guard let icon = IconName(value) else { return nil }
        let weight = finite(weight, or: 400)
        let color = finiteColor(color)
        if icon.set.isMaterial, onDrawnWebAssets != nil, let asset = MaterialSymbols.assetName(icon, weight: weight) {
            drawing.insert(asset)
        }
        if icon.set == .sf { return symbolImage(icon.name, weight: weight, color: color, height: height) }
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let limit = Double(Self.maxIconPixels)
        let scale = Double(safeContentsScale)
        let effectiveScale = min(scale, limit / max(width, height))
        let pixelWidth = max(min(Int((width * effectiveScale).rounded(.up)), Self.maxIconPixels), 1)
        let pixelHeight = max(min(Int((height * effectiveScale).rounded(.up)), Self.maxIconPixels), 1)
        let key = "\(icon.value)|\(weight.whole)|\(color.hex)|\(pixelWidth)x\(pixelHeight)"
        if let cached = symbolCache.image(for: key) { return cached }
        let glyph = icon.set == .lucide ? LucideIcons.glyph(icon.name, weight: weight) : iconProvider?(icon, weight)
        guard let glyph, let rendered = glyph.image(width: pixelWidth, height: pixelHeight, color: color.cgColor) else { return nil }
        symbolCache.insert(rendered, for: key)
        return rendered
    }

    /// Drawn icons and symbols, the one used longest ago let go first: one at a time, not
    /// all at once, which drew every icon of a busy screen again on the next frame.
    private var symbolCache = ImageCache(mostBytes: LayerRenderer.mostSymbolBytes, mostEntries: 400)
    /// How many bytes of drawn icons and symbols a renderer keeps.
    static let mostSymbolBytes = 32 * 1024 * 1024
    /// What the drawn icons and symbols hold now; for tests.
    var symbolCacheUse: (entries: Int, bytes: Int) { (symbolCache.count, symbolCache.bytes) }

    /// A system symbol drawn in one color, sized to the layer's height.
    private func symbolImage(_ name: String, weight: Double, color: ColorValue, height: Double) -> CGImage? {
        guard height.isFinite, height > 0, !name.isEmpty else { return nil }
        let weight = finite(weight, or: 400)
        let color = finiteColor(color)
        let limit = Double(Self.maxIconPixels)
        let rawPixels = (height * Double(safeContentsScale)).rounded(.up)
        let pixels = rawPixels.isFinite ? max(min(Int(min(rawPixels, limit)), Self.maxIconPixels), 1) : Self.maxIconPixels
        let key = "\(name)|\(weight.whole)|\(color.hex)|\(pixels)"
        if let cached = symbolCache.image(for: key) { return cached }
        let pointSize = min(height, limit) * 0.8
        guard pointSize > 0 else { return nil }
        #if canImport(AppKit)
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: fontWeight(weight))
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(cgColor: color.cgColor) ?? .black]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration), image.size.width > 0, image.size.height > 0
        else { return nil }
        let scale = Double(pixels) / max(image.size.height, 1)
        let rawWidth = (image.size.width * scale).rounded(.up)
        guard rawWidth.isFinite, rawWidth >= 1 else { return nil }
        let width: Int
        let drawHeight: Int
        if rawWidth > limit {
            let down = limit / rawWidth
            width = Self.maxIconPixels
            drawHeight = max(min(Int((Double(pixels) * down).rounded(.up)), Self.maxIconPixels), 1)
        } else {
            width = max(Int(rawWidth), 1)
            drawHeight = pixels
        }
        guard let context = CGContext(
            data: nil, width: width, height: drawHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: drawHeight))
        NSGraphicsContext.restoreGraphicsState()
        let rendered = context.makeImage()
        #else
        let configuration = UIImage.SymbolConfiguration(font: .systemFont(ofSize: pointSize, weight: fontWeight(weight)))
            .applying(UIImage.SymbolConfiguration(paletteColors: [UIColor(cgColor: color.cgColor)]))
        guard let image = UIImage(systemName: name, withConfiguration: configuration),
              image.size.width > 0, image.size.height > 0
        else { return nil }
        let scale = Double(pixels) / max(image.size.height, 1)
        let rawWidth = (image.size.width * scale).rounded(.up)
        guard rawWidth.isFinite, rawWidth >= 1 else { return nil }
        let width: Int
        let drawHeight: Int
        if rawWidth > limit {
            let down = limit / rawWidth
            width = Self.maxIconPixels
            drawHeight = max(min(Int((Double(pixels) * down).rounded(.up)), Self.maxIconPixels), 1)
        } else {
            width = max(Int(rawWidth), 1)
            drawHeight = pixels
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: width, height: drawHeight)
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
        #endif
        if let rendered { symbolCache.insert(rendered, for: key) }
        return rendered
    }

    private func applyShadow(_ node: ResolvedLayer, to layer: CALayer, path: @autoclosure () -> CGPath) {
        let radius = finite(node.value(.shadowRadius).numberValue).clampedFinite(0...LayerRenderer.maxShadowRadius)
        guard radius > 0 else {
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            return
        }
        let color = finiteColor(node.value(.shadowColor).colorValue)
        let offset = node.value(.shadowOffset).pointValue
        layer.shadowColor = ColorValue(red: color.red, green: color.green, blue: color.blue).cgColor
        layer.shadowOpacity = Float(min(max(finite(color.alpha, or: 1), 0), 1))
        layer.shadowRadius = radius
        layer.shadowOffset = CGSize(width: finite(offset.x), height: finite(offset.y))
        layer.shadowPath = path()
    }

    private func fontWeight(_ value: Double) -> PlatformFont.Weight {
        switch finite(value, or: 400) {
        case ..<150: .ultraLight
        case ..<250: .thin
        case ..<350: .light
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        case ..<750: .bold
        case ..<850: .heavy
        default: .black
        }
    }
}

extension ColorValue {
    public nonisolated var cgColor: CGColor {
        func component(_ value: Double, fallback: Double = 0) -> CGFloat {
            value.isFinite ? min(max(value, 0), 1) : fallback
        }
        return CGColor(
            srgbRed: component(red),
            green: component(green),
            blue: component(blue),
            alpha: component(alpha, fallback: 1)
        )
    }
}

/// Pictures kept by a name, the one used longest ago let go first, held to a number of
/// entries and of bytes. A picture larger than the bytes allowed is still kept, alone.
struct ImageCache {
    let mostBytes: Int
    let mostEntries: Int
    private var images: [String: (image: CGImage, cost: Int)] = [:]
    private var order: [String] = []
    private(set) var bytes = 0

    init(mostBytes: Int, mostEntries: Int) {
        self.mostBytes = mostBytes
        self.mostEntries = mostEntries
    }

    var count: Int { images.count }

    /// The picture, which now counts as just used.
    mutating func image(for key: String) -> CGImage? {
        guard let entry = images[key] else { return nil }
        if order.last != key, let index = order.firstIndex(of: key) {
            order.remove(at: index)
            order.append(key)
        }
        return entry.image
    }

    mutating func insert(_ image: CGImage, for key: String) {
        if let old = images.removeValue(forKey: key) {
            bytes -= old.cost
            order.removeAll { $0 == key }
        }
        let cost = max(image.bytesPerRow * image.height, image.width * image.height * 4)
        images[key] = (image, cost)
        order.append(key)
        bytes += cost
        while order.count > 1, order.count > mostEntries || bytes > mostBytes {
            let first = order.removeFirst()
            if let gone = images.removeValue(forKey: first) { bytes -= gone.cost }
        }
    }
}
