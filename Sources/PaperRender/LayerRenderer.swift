import CoreImage
import CoreText
import Foundation
import PaperEngine
import PaperModel
import QuartzCore
import Synchronization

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
    private var pendingScenes: [(surface: SceneSurface, scene: SceneUse, size: CGSize, key: Key, order: Int)] = []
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

    // What a frame leaves as it was. A shader view, glass and a blurred backdrop are drawn
    // again only when something they are drawn from is not what it was the last time they
    // were drawn: their own inputs (kept beside each as what it was `drawn` from) or a
    // view they show. Which views those are is known by place: a view shows the views in
    // it, which `sync` visits right after it, and what is behind a view is everything
    // visited before it.

    /// For each view of the tree being rendered, by its place in `visits`: whether what it
    /// shows may be another picture than the frame before. Its layer was given something
    /// else, or the layers in it are others or in another order, or it shows what changes
    /// with no word from the tree (a camera, a video, a caret, text fading to a new string).
    private var changed: [Bool] = []
    /// How many of `changed` are set before each place.
    private var changedBefore: [Int] = [0]
    /// The places of what was drawn again after `sync`: scenes, shader views, backdrops.
    private var redrawn: [Int] = []
    /// Glass inside a shader view that was drawn again last frame, after the shader view
    /// around it was: that one shows it a frame late, so it is drawn again this frame.
    private var redrawnLate: Set<Key> = []
    private var redrawnBefore: Set<Key> = []
    /// The views that read what is behind them in the tree being rendered, by their place.
    private var readerKeys: [Int: Key] = [:]
    /// How many shader views `sync` is inside of: what is in one is drawn off screen.
    private var insideShader = 0
    /// Text in shader views that was changing when it was last drawn (`fades`).
    private var fadingTexts: Set<Key> = []
    /// What each scene view showed after it was last drawn.
    private var sceneShown: [Key: AnyObject] = [:]
    /// What each backdrop was last drawn from, and the layer it was drawn for.
    private var backdropDrawn: [Key: (layer: CALayer, from: Backing)] = [:]
    /// How often shader views and backdrops were drawn, and left as they were; for tests.
    private(set) var shaderDraws = 0
    private(set) var shaderSkips = 0
    private(set) var backdropDraws = 0
    private(set) var backdropSkips = 0

    /// What a blurred backdrop is drawn from, beside the views behind it.
    private struct Backing: Equatable {
        var area: CGRect
        var radius: CGFloat
        var scale: CGFloat
        var surroundings: Surroundings
    }

    /// Where the tree is in the root: a picture of what is behind a view is taken there.
    struct Surroundings: Equatable {
        var root: CGRect
        var origin: CGPoint
        var zoom: CGAffineTransform
    }

    private var surroundings: Surroundings {
        Surroundings(root: rootLayer.bounds, origin: contentLayer.position, zoom: contentLayer.affineTransform())
    }

    /// Marks the view at a place as changed. A place past the end (only if something
    /// called from `sync` rendered another tree meanwhile) is left out.
    private func mark(_ place: Int) {
        if changed.indices.contains(place) { changed[place] = true }
    }

    /// Whether any view at these places is marked in `changed`, or was drawn again since.
    private func isChanged(in places: Range<Int>) -> Bool {
        let most = min(changed.count, changedBefore.count - 1)
        let lower = min(max(places.lowerBound, 0), most), upper = min(max(places.upperBound, lower), most)
        if changedBefore[upper] > changedBefore[lower] { return true }
        return redrawn.contains { $0 >= lower && $0 < upper }
    }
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
    /// It is drawn on the CPU on every frame, for each such view, and its cost grows with
    /// its pixels: at the screen's two it was most of a frame for a screen with four panes
    /// of glass, which blur what they show by 24 points anyway.
    static let behindScale: CGFloat = 1

    /// Pixels per point for text and shapes; set to backing scale × zoom.
    public var contentsScale: CGFloat = 2
    /// Looks up image data for image layers by asset name.
    public var imageProvider: ((String) -> CGImage?)?
    /// Supplies the live picture for Camera views. Without one they show a placeholder.
    public var cameraLayerProvider: (() -> CALayer?)?
    /// Finds the file or web address a Video view's `video` names. Without one, or for a
    /// name it does not know, the view shows a placeholder.
    public var videoURL: ((String) -> URL?)?
    /// Finds the file of a model a scene shows, by the name of its asset. Without one a
    /// model draws nothing.
    public var modelURL: ((String) -> URL?)?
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

    public func render(_ tree: ResolvedLayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawing = []
        visits = 0
        changed.removeAll(keepingCapacity: true)
        redrawn.removeAll(keepingCapacity: true)
        readerKeys.removeAll(keepingCapacity: true)
        redrawnBefore = redrawnLate
        redrawnLate.removeAll(keepingCapacity: true)
        insideShader = 0
        var seen: Set<Key> = []
        let screen = sync(tree, seen: &seen)
        if drawing != drawn {
            drawn = drawing
            onDrawnWebAssets?(drawn)
        }
        if contentLayer.sublayers?.first !== screen || contentLayer.sublayers?.count != 1 {
            contentLayer.sublayers = [screen]
            mark(0)
        }
        for key in layers.keys where !seen.contains(key) {
            layers[key] = nil
            kinds[key] = nil
            applied[key] = nil
            sceneShown[key] = nil
            fadingTexts.remove(key)
            clippers[key] = nil
            surfaces[key] = nil
            drawings[key] = nil
            scenes[key] = nil
            dropBackdrop(key)
            videos.removeValue(forKey: key)?.player?.stop()
        }
        CATransaction.commit()
        changedBefore.removeAll(keepingCapacity: true)
        changedBefore.append(0)
        var count = 0
        for flag in changed {
            if flag { count += 1 }
            changedBefore.append(count)
        }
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
        // A picture of what is behind a view is taken on the CPU, so what the GPU drew
        // before it has to be finished first, whether or not this renderer waits.
        let waits = waitsForGPU || !behind.isEmpty
        // A blurring view in a shader view is not on screen and blurs nothing. What it
        // showed before is taken away before any shader view is drawn, since the one around
        // it shows it, and is drawn after anything in it.
        behind.removeAll { reader in
            guard case let .blur(view, backdrop, _, order) = reader, !isOnScreen(view) else { return false }
            clearBackdrop(backdrop, key: readerKeys[order], order: order)
            return true
        }
        for item in staged {
            draw(item.scene, on: item.surface, size: item.size, synchronous: waits)
            // A scene the same as the one on show is not drawn again (`SceneSurface`), and
            // one that is drawn shows another surface once it is finished.
            let shown = item.surface.display.contents as AnyObject?
            if shown !== sceneShown[item.key] { redrawn.append(item.order) }
            sceneShown[item.key] = shown
        }
        for item in plain {
            let surface = item.surface
            let from = ShaderSurface.Drawn(shader: item.shader, size: item.size, scale: contentsScale, fill: surface.fill, margin: 0, behind: nil)
            var drew = false
            if !surface.contentChanged, surface.drawn == from, !isChanged(in: item.order + 1..<surface.end) {
                // Nothing it is drawn from is new: what it shows stays. The frame before
                // may still be on its way to the screen, and is waited for as it would be.
                surface.settle()
                shaderSkips += 1
            } else {
                drew = surface.draw(item.shader, size: item.size, scale: contentsScale, synchronous: waits)
                surface.drawn = drew ? from : nil
                shaderDraws += 1
            }
            if surface.showsAnother() || drew { redrawn.append(item.order) }
        }
        for (index, reader) in behind.enumerated() {
            switch reader {
            case let .blur(view, backdrop, radius, order):
                drawBackdrop(backdrop, behind: view, radius: radius, key: readerKeys[order], order: order)
            case let .glass(surface, shader, size, view, order):
                let scale = min(max(contentsScale.isFinite ? contentsScale : 1, 0.25), LayerRenderer.behindScale)
                // What is behind it where it stands and a margin of its own points around
                // it, off the screen included. A view in a shader view is not on screen: it
                // is drawn into a picture of its own, with nothing behind it to read.
                let onScreen = isOnScreen(view)
                let reach = LayerRenderer.behindMargin * zoom(of: view)
                let place = onScreen ? view.convert(view.bounds, to: rootLayer).insetBy(dx: -reach, dy: -reach) : nil
                let from = ShaderSurface.Drawn(
                    shader: shader, size: size, scale: contentsScale, fill: surface.fill, margin: LayerRenderer.behindMargin,
                    behind: place.map { ShaderSurface.Behind(place: $0, scale: scale, surroundings: surroundings) }
                )
                // Only the last one drawn is read by no picture after it.
                let last = index == behind.count - 1
                var drew = false
                // On screen it shows everything painted before it, and itself where it
                // stands; off screen only the views in it.
                if !surface.contentChanged, surface.drawn == from, !isChanged(in: (onScreen ? 0 : order + 1)..<surface.end) {
                    surface.settle()
                    shaderSkips += 1
                } else {
                    let taken = place.flatMap { picture(of: $0, without: view, scale: scale) }
                    let texture = taken.flatMap { ShaderCompiler.shared?.texture(from: $0.context) }
                    drew = surface.draw(
                        shader, size: size, scale: contentsScale, behind: texture, margin: LayerRenderer.behindMargin,
                        synchronous: waitsForGPU || !last
                    )
                    // A picture that could not be handed to the GPU is tried again.
                    surface.drawn = drew && (taken == nil) == (texture == nil) ? from : nil
                    shaderDraws += 1
                }
                if surface.showsAnother() || drew {
                    redrawn.append(order)
                    if !onScreen, let key = readerKeys[order] { redrawnLate.insert(key) }
                }
            }
        }
    }

    /// A view that reads what is drawn behind it: one that blurs it, or a shader that asks for it.
    enum BehindReader {
        case blur(view: CALayer, backdrop: CALayer, radius: CGFloat, order: Int)
        case glass(surface: ShaderSurface, shader: ResolvedShader, size: CGSize, view: CALayer, order: Int)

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
    /// its frames (a live Viewer's display link, the player) turns it off, and its frames
    /// wait only until the GPU has them scheduled, which is enough for Core Animation to
    /// show them; whatever reads what is behind a view (glass, a blur) still waits for what
    /// it reads. Call `finishGPUWork` before reading pixels after a frame that did not wait.
    public var waitsForGPU = true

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

    private func draw(_ scene: SceneUse, on surface: SceneSurface, size: CGSize, synchronous: Bool) {
        // Where each model's file is now: another file under the same name is another picture.
        var files: [String: URL] = [:]
        var stamp = Hasher()
        for object in scene.objects where object.shape == .model || (object.shape == .particles && object.model != nil) {
            guard let name = object.model, let url = modelURL?(name) else { continue }
            files[object.id] = url
            stamp.combine(object.id)
            stamp.combine(url)
        }
        surface.draw(scene, size: size, scale: contentsScale, models: stamp.finalize(), synchronous: synchronous) { [models] object in
            files[object.id].flatMap { models?.model(at: $0).parts } ?? []
        }
    }

    /// Why a model's file shows nothing in a scene, in words for the person, or nil when
    /// it can be drawn. `name` is the asset's name.
    public func modelProblem(_ name: String) -> String? {
        guard let url = modelURL?(name) else { return "There is no file called “\(name)” in the document." }
        guard let models else { return nil }
        return models.model(at: url).problem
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
            var reach = child.borderWidth
            // A shape's stroke is centered on its outline, so half of it lies outside.
            if let shape = child as? CAShapeLayer, shape.strokeColor != nil { reach += shape.lineWidth / 2 }
            if child.shadowOpacity > 0 {
                reach += child.shadowRadius * 2 + max(abs(child.shadowOffset.width), abs(child.shadowOffset.height))
            }
            reach *= zoom(of: child)
            guard reach.isFinite else { continue }
            let box = child.convert(child.bounds, to: rootLayer).insetBy(dx: -reach, dy: -reach)
            guard box.origin.x.isFinite, box.origin.y.isFinite, box.width.isFinite, box.height.isFinite else { continue }
            let leaf = child.sublayers?.isEmpty ?? true
            if !box.intersects(place), leaf || child.masksToBounds {
                child.isHidden = true
                hidden.append(child)
            } else if !leaf {
                cull(child, outside: place, into: &hidden)
            }
        }
    }

    /// How large one of a view's points is in the root: the Viewer's or the Canvas's zoom.
    private func zoom(of view: CALayer) -> CGFloat {
        let width = view.bounds.width
        guard width > 0 else { return 1 }
        let shown = view.convert(view.bounds, to: rootLayer).width / width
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
        readerKeys[order] = key
        return back
    }

    /// Takes a picture of what is drawn before `view` where it stands, blurs it, lays the
    /// view's fill over it and gives it to `back`. The picture is made the way snapshots
    /// are, so it is the same in a window, in a recording and with no window at all.
    /// Left as it is when it was last drawn from the same, with nothing changed before it.
    private func drawBackdrop(_ back: CALayer, behind view: CALayer, radius: CGFloat, key: Key?, order: Int) {
        // The radius is in the prototype's points; on screen it is as much larger as the view is.
        let radius = finite(radius) * zoom(of: view)
        let area = isOnScreen(view) ? view.convert(view.bounds, to: rootLayer).intersection(rootLayer.bounds) : .zero
        // Half the pixels are plenty for something blurred, and a quarter of the work.
        let scale = min(max(contentsScale.isFinite ? contentsScale : 1, 0.25), 1) * (radius >= 4 ? 0.5 : 1)
        let margin = (radius * 2).rounded(.up)
        let from = Backing(area: area, radius: radius, scale: scale, surroundings: surroundings)
        if let key, let last = backdropDrawn[key], last.layer === back, last.from == from, !isChanged(in: 0..<order + 1) {
            backdropSkips += 1
            return
        }
        if let key { backdropDrawn[key] = nil }
        guard radius.isFinite, radius > 0, area.origin.x.isFinite, area.origin.y.isFinite,
              area.width >= 1, area.height >= 1,
              let taken = picture(of: area.insetBy(dx: -margin, dy: -margin), without: view, scale: scale) else {
            clearBackdrop(back, key: key, order: order)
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
        redrawn.append(order)
        backdropDraws += 1
        if let key { backdropDrawn[key] = (back, from) }
    }

    /// Lets go of a view's backdrop, and of what it was last drawn from, which holds it too.
    private func dropBackdrop(_ key: Key) {
        backdrops[key] = nil
        backdropDrawn[key] = nil
    }

    /// Takes the picture off a backdrop that has nothing to show, which counts as drawing
    /// it again if it had one.
    private func clearBackdrop(_ back: CALayer, key: Key?, order: Int) {
        if let key { backdropDrawn[key] = nil }
        guard back.sublayers?.first?.contents != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        back.sublayers?.first?.contents = nil
        CATransaction.commit()
        redrawn.append(order)
    }

    /// The Core Animation layer currently showing a document layer.
    public func layer(for id: LayerID, instance: Int = 0) -> CALayer? { layers[Key(id: id, instance: instance)] }

    // Internal inspection helpers for tests.
    func videoPlayer(for id: LayerID, instance: Int = 0) -> VideoPlayer? { videos[Key(id: id, instance: instance)]?.player }
    func hasVideoEntry(for id: LayerID, instance: Int = 0) -> Bool { videos[Key(id: id, instance: instance)] != nil }
    func hasDrawingEntry(for id: LayerID, instance: Int = 0) -> Bool { drawings[Key(id: id, instance: instance)] != nil }
    func hasBackdropEntry(for id: LayerID, instance: Int = 0) -> Bool { backdrops[Key(id: id, instance: instance)] != nil }
    func hasBackdropRecord(for id: LayerID, instance: Int = 0) -> Bool { backdropDrawn[Key(id: id, instance: instance)] != nil }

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
        changed.append(!redrawnBefore.isEmpty && redrawnBefore.contains(key))
        let layer: CALayer
        let surface = node.kind == .view && node.shader != nil ? surfaces[key] ?? ShaderCompiler.shared.map(ShaderSurface.init) : nil
        if let existing = layers[key], kinds[key] == node.kind, (surfaces[key] == nil) == (surface == nil) {
            layer = existing
        } else {
            if kinds[key] != node.kind {
                clippers[key] = nil
                drawings[key] = nil
                scenes[key] = nil
                dropBackdrop(key)
                videos.removeValue(forKey: key)?.player?.stop()
            }
            layer = makeLayer(for: node.kind)
            layers[key] = layer
            kinds[key] = node.kind
        }

        surfaces[key] = surface
        // What is behind the view, blurred, when it asks for it.
        let blur = node.kind == .view ? CGFloat(finite(node.value(.backgroundBlur).numberValue)) : 0
        let last = applied[key]
        let given = given(to: node, fillElsewhere: (surface != nil && node.shader != nil) || blur > 0, last: last?.given)
        // A layer that was given all of this the last time is left as it is.
        let same = last.map { $0.layer === layer && $0.given == given } ?? false
        if same, given.isKept {
            skipped += 1
        } else {
            apply(given, of: node, to: layer)
            applied[key] = (layer, given)
        }
        if !same || changesByItself(node) { mark(order) }
        if insideShader > 0, node.kind == .text || node.kind == .textField, fades(layer, key: key, given: !same) { mark(order) }

        if let surface, let shader = node.shader {
            // The view's fill and the views in it go into a picture; the layer on screen
            // shows what the shader makes of it, and keeps the corners, border and shadow.
            clippers[key] = nil
            drawings[key] = nil
            scenes[key] = nil
            dropBackdrop(key)
            videos.removeValue(forKey: key)?.player?.stop()
            insideShader += 1
            let children = node.children.map { sync($0, seen: &seen) }
            insideShader -= 1
            surface.end = visits
            let current = surface.content.sublayers ?? []
            surface.contentChanged = current.count != children.count || !zip(current, children).allSatisfy({ $0 === $1 })
            if surface.contentChanged {
                surface.content.sublayers = children
                mark(order)
            }
            surface.fill = node.value(.fill).colorValue
            surface.content.backgroundColor = surface.fill.cgColor
            surface.display.bounds = layer.bounds
            surface.display.position = .zero
            surface.display.cornerRadius = layer.cornerRadius
            if layer.sublayers?.first !== surface.display || layer.sublayers?.count != 1 {
                layer.sublayers = [surface.display]
                mark(order)
            }
            layer.backgroundColor = nil
            layer.masksToBounds = false
            pendingShaders.append((surface, shader, layer.bounds.size, layer, order))
            readerKeys[order] = key
            return layer
        }

        // A Camera view's only sublayer is the live camera picture, managed in `apply`.
        // A text field's sublayers are its text and caret, managed there too.
        if node.kind != .view {
            scenes[key] = nil
            dropBackdrop(key)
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
            children.insert(drawn(drawing, for: key, in: layer, order: order), at: 0)
        } else {
            drawings[key] = nil
        }
        // A scene is drawn there too, over the view's fill.
        if node.kind == .view, let scene = node.scene, let surface = scenes[key] ?? SceneRendering.shared.map(SceneSurface.init) {
            scenes[key] = surface
            surface.display.frame = CGRect(origin: .zero, size: layer.bounds.size)
            surface.display.cornerRadius = layer.cornerRadius
            surface.display.cornerCurve = layer.cornerCurve
            children.insert(surface.display, at: 0)
            pendingScenes.append((surface, scene, layer.bounds.size, key, order))
        } else {
            scenes[key] = nil
        }
        // And under that, what is behind the view, blurred, when it asks for it.
        if blur > 0 {
            children.insert(backdrop(for: key, in: layer, node: node, radius: min(blur, 100), order: order), at: 0)
        } else {
            dropBackdrop(key)
        }
        let host = contentHost(of: node, key: key, in: layer)
        let current = host.sublayers ?? []
        if current.count != children.count || !zip(current, children).allSatisfy({ $0 === $1 }) {
            host.sublayers = children
            mark(order)
        }
        return layer
    }

    /// Whether a view may show another picture this frame though its layer was given the
    /// same: a camera's and a video's pictures come from outside, and a text field being
    /// typed in has a caret that blinks.
    private func changesByItself(_ node: ResolvedLayer) -> Bool {
        switch node.kind {
        case .camera, .video: true
        case .textField: node.isEditing
        default: false
        }
    }

    /// Whether text in a shader view may show another picture this frame. Core Animation
    /// fades text drawn off screen from the picture it had to its new one, over a quarter
    /// of a second of the clock, so it goes on changing after the frame that changed it.
    /// It counts as changed in the frame after it was given something else, for as long
    /// as it has an animation, and for one frame more: Core Animation may let a finished
    /// animation go before it is seen here to be over.
    private func fades(_ layer: CALayer, key: Key, given: Bool) -> Bool {
        let text = layer is CATextLayer ? layer : layer.sublayers?.first?.sublayers?.first
        let fading = !(text?.animationKeys() ?? []).isEmpty
        if given || fading {
            fadingTexts.insert(key)
            return true
        }
        return fadingTexts.remove(key) != nil
    }

    /// The layer that shows a drawing, with its picture made again if the drawing, the
    /// view's size or the scale changed.
    private func drawn(_ drawing: Drawing, for key: Key, in layer: CALayer, order: Int) -> CALayer {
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
            mark(order)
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

    // MARK: What a view's layer is given

    /// A picture, the same as another only when it is that very picture.
    private struct Picture: Equatable {
        let image: CGImage

        static func == (a: Picture, b: Picture) -> Bool { a.image === b.image }
    }

    /// A font, the same as another when Core Text says so.
    private struct Face: Equatable {
        let font: CTFont

        static func == (a: Face, b: Face) -> Bool { a.font === b.font || CFEqual(a.font, b.font) }
    }

    private struct Shadow: Equatable {
        var radius: Double
        var color = ColorValue(white: 0)
        var offset = Point2(x: 0, y: 0)
    }

    /// What a Symbol view shows, and how its picture was found: the name it is kept under
    /// in `symbolCache`, and the fetched file it is drawn from, if it is.
    private struct Glyph: Equatable {
        var value: String
        var weight: Double
        var fill: ColorValue
        var picture: Picture?
        var key: String?
        var asset: String?
    }

    /// What a text field is given. `applyField` reads the view itself and is run every
    /// frame; this is everything it reads, to know whether the field shows another picture.
    private struct Field: Equatable {
        var fill: ColorValue
        var strokeWidth: Double
        var strokeColor: ColorValue
        var text: String
        var placeholder: String
        var face: Face
        var fontSize: Double
        var textColor: ColorValue
        var padding: Double
        var alignment: String
        var isEditing: Bool
    }

    /// What the kinds of view are given beyond what every view is.
    private enum Content: Equatable {
        case screen(fill: ColorValue)
        case camera
        case video(fill: ColorValue)
        case component
        case symbol(Glyph)
        case view(fill: ColorValue, strokeWidth: Double, strokeColor: ColorValue, shadow: Shadow, clips: Bool)
        case ellipse(fill: ColorValue, strokeWidth: Double, strokeColor: ColorValue?, shadow: Shadow)
        case text(string: String, face: Face, fontSize: Double, color: ColorValue, singleLine: Bool, sizesItself: Bool, alignment: String)
        case textField(Field)
        case image(picture: Picture?, pending: Bool)
    }

    /// Everything `apply` gives a view's layer: read from the view (`given(to:)`) apart
    /// from being written to the layer, so that a layer given the same again can be left
    /// alone. Whatever `apply` writes it reads from here, with two exceptions, which are
    /// therefore written every frame (`isKept`): a camera's live picture and a text field's
    /// text and caret.
    private struct Applied: Equatable {
        var origin: Point2
        var size: Size2
        var scale: Double
        var rotation: Double
        var opacity: Double
        /// Pixels per point.
        var density: CGFloat
        var cornerRadius: Double
        var content: Content
        /// Whether `sync` takes the fill off the layer again after `apply` put it there:
        /// a shader view's goes into its picture, a blurring view's over its backdrop.
        var fillElsewhere: Bool

        /// Whether a layer given this can be left alone while it is given the same.
        var isKept: Bool {
            switch content {
            case .camera, .textField: false
            default: true
            }
        }
    }

    /// What each view's layer was last given, and the layer it was given to.
    private var applied: [Key: (layer: CALayer, given: Applied)] = [:]
    /// How many layers have been left alone because they were given the same again; for tests.
    private(set) var skipped = 0

    /// Reads what `apply` gives a view's layer. Whatever comes from outside the tree is
    /// asked for here on every frame, as it always was, so that what arrives late (a
    /// picture, an icon, a font) is another thing given and is written: the picture an
    /// image view names, the font a text is set in, the glyph of an icon.
    /// `last` is what the view was given before.
    private func given(to node: ResolvedLayer, fillElsewhere: Bool, last: Applied?) -> Applied {
        let size = node.size
        let density = safeContentsScale
        let content: Content
        switch node.kind {
        case .screen:
            content = .screen(fill: node.value(.fill).colorValue)
        case .camera:
            content = .camera
        case .video:
            content = .video(fill: node.value(.fill).colorValue)
        case .component:
            content = .component
        case .symbol:
            let value = node.value(.symbol).textValue
            let weight = finite(node.value(.fontWeight).numberValue, or: 400)
            let fill = node.value(.fill).colorValue
            // The same icon at the same size is under the name it was kept under: looked
            // up there as it would be, without writing the name out again.
            if let last, case let .symbol(glyph) = last.content, glyph.value == value, glyph.weight == weight, glyph.fill == fill,
               last.size == size, last.density == density, let key = glyph.key, let image = symbolCache.image(for: key) {
                if let asset = glyph.asset, onDrawnWebAssets != nil { drawing.insert(asset) }
                content = .symbol(Glyph(value: value, weight: weight, fill: fill, picture: Picture(image: image), key: key, asset: glyph.asset))
            } else {
                let found = iconImage(
                    value, weight: weight, color: fill, width: max(finite(size.width), 0), height: max(finite(size.height), 0)
                )
                content = .symbol(Glyph(
                    value: value, weight: weight, fill: fill, picture: found.image.map(Picture.init), key: found.key, asset: found.asset
                ))
            }
        case .view:
            content = .view(
                fill: node.value(.fill).colorValue, strokeWidth: node.value(.strokeWidth).numberValue,
                strokeColor: node.value(.strokeColor).colorValue, shadow: shadow(of: node), clips: node.clips
            )
        case .ellipse:
            let strokeWidth = node.value(.strokeWidth).numberValue
            content = .ellipse(
                fill: node.value(.fill).colorValue, strokeWidth: strokeWidth,
                strokeColor: max(finite(strokeWidth), 0) > 0 ? node.value(.strokeColor).colorValue : nil, shadow: shadow(of: node)
            )
        case .text:
            let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
            content = .text(
                string: node.value(.text).textValue, face: Face(font: font(of: node, size: fontSize)), fontSize: fontSize,
                color: node.value(.textColor).colorValue, singleLine: node.value(.singleLine).boolValue,
                sizesItself: node.value(.widthMode).textValue == "Auto", alignment: node.value(.textAlignment).textValue
            )
        case .textField:
            let fontSize = finite(node.value(.fontSize).numberValue, or: 1).clampedFinite(FontBook.sizes)
            content = .textField(Field(
                fill: node.value(.fill).colorValue, strokeWidth: node.value(.strokeWidth).numberValue,
                strokeColor: node.value(.strokeColor).colorValue, text: node.value(.text).textValue,
                placeholder: node.value(.placeholder).textValue, face: Face(font: font(of: node, size: fontSize)), fontSize: fontSize,
                textColor: node.value(.textColor).colorValue, padding: node.value(.padding).numberValue,
                alignment: node.value(.textAlignment).textValue, isEditing: node.isEditing
            ))
        case .image:
            let name = node.value(.image).textValue
            content = .image(
                picture: name.isEmpty ? nil : imageProvider?(name).map(Picture.init),
                pending: name.hasPrefix("fetched:") || name.hasPrefix("ai:") || name.hasPrefix("capture:")
            )
        }
        return Applied(
            origin: node.origin, size: size, scale: node.scale, rotation: node.rotation, opacity: node.opacity,
            density: density, cornerRadius: node.value(.cornerRadius).numberValue, content: content, fillElsewhere: fillElsewhere
        )
    }

    /// A view's shadow as it is stored. Its color and offset are read only when there is one.
    private func shadow(of node: ResolvedLayer) -> Shadow {
        let radius = node.value(.shadowRadius).numberValue
        guard finite(radius).clampedFinite(0...LayerRenderer.maxShadowRadius) > 0 else { return Shadow(radius: radius) }
        return Shadow(radius: radius, color: node.value(.shadowColor).colorValue, offset: node.value(.shadowOffset).pointValue)
    }

    /// Writes what a view is given to its layer. `node` is read only for a text field.
    private func apply(_ given: Applied, of node: ResolvedLayer, to layer: CALayer) {
        let width = max(finite(given.size.width), 0)
        let height = max(finite(given.size.height), 0)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let scaleFactor = given.density

        layer.bounds = bounds
        layer.position = CGPoint(x: finite(finite(given.origin.x) + width / 2), y: finite(finite(given.origin.y) + height / 2))
        let scale = finite(given.scale, or: 1)
        let rotation = finite(given.rotation)
        let transform = CGAffineTransform(rotationAngle: rotation * .pi / 180).scaledBy(x: scale, y: scale)
        if transform.a.isFinite, transform.b.isFinite, transform.c.isFinite,
           transform.d.isFinite, transform.tx.isFinite, transform.ty.isFinite {
            layer.setAffineTransform(transform)
        } else {
            layer.setAffineTransform(.identity)
        }
        layer.opacity = Float(min(max(finite(given.opacity, or: 1), 0), 1))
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

        let cornerRadius = max(min(finite(given.cornerRadius), min(width, height) / 2), 0)

        switch given.content {
        case let .screen(fill):
            layer.backgroundColor = fill.cgColor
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

        case let .video(fill):
            // The picture is a sublayer, managed in `showVideo`; around it, the fill.
            layer.backgroundColor = fill.cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.masksToBounds = true

        case .component:
            // Only seen when the component's definition is missing.
            layer.backgroundColor = ColorValue(white: 0.5, alpha: 0.2).cgColor

        case let .symbol(glyph):
            layer.contentsGravity = .resizeAspect
            layer.contents = glyph.picture?.image

        case let .view(fill, strokeWidth, strokeColor, shadow, clips):
            layer.backgroundColor = fill.cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.borderWidth = max(finite(strokeWidth), 0)
            layer.borderColor = strokeColor.cgColor
            applyShadow(shadow, to: layer, path: CGPath(
                roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil
            ))
            // A shadow lies outside the bounds, so a view with one clips in `contentHost`.
            layer.masksToBounds = clips && layer.shadowOpacity == 0

        case let .ellipse(fill, strokeWidth, strokeColor, shadow):
            guard let shape = layer as? CAShapeLayer else { break }
            let path = CGPath(ellipseIn: bounds, transform: nil)
            shape.path = path
            shape.fillColor = fill.cgColor
            shape.lineWidth = max(finite(strokeWidth), 0)
            shape.strokeColor = strokeColor?.cgColor
            applyShadow(shadow, to: layer, path: path)

        case let .text(string, face, fontSize, color, singleLine, sizesItself, alignment):
            guard let text = layer as? CATextLayer else { break }
            text.string = string
            text.font = face.font
            text.fontSize = fontSize
            text.foregroundColor = color.cgColor
            text.isWrapped = !singleLine
            // Text that sizes itself to its content always fits, so it is never cut short.
            text.truncationMode = singleLine && !sizesItself ? .end : .none
            switch alignment {
            case "Center": text.alignmentMode = .center
            case "Right": text.alignmentMode = .right
            default: text.alignmentMode = .left
            }

        case let .textField(field):
            layer.backgroundColor = field.fill.cgColor
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.borderWidth = max(finite(field.strokeWidth), 0)
            layer.borderColor = field.strokeColor.cgColor
            applyField(node, to: layer, width: width, height: height)

        case let .image(picture, pending):
            layer.contents = picture?.image
            // Gray says there is no picture. One that is on its way (a fetched photo, a
            // picture an AI patch makes) leaves what is behind it showing, such as the
            // photo's color; a missing asset is still gray.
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
    /// With the picture, the name it is kept under in `symbolCache` and the fetched file
    /// it is drawn from (a `web.…` asset), for `given(to:)` to find it by the next time.
    private func iconImage(
        _ value: String, weight: Double, color: ColorValue, width: Double, height: Double
    ) -> (image: CGImage?, key: String?, asset: String?) {
        guard let icon = IconName(value) else { return (nil, nil, nil) }
        let weight = finite(weight, or: 400)
        let color = finiteColor(color)
        let asset = icon.set.isMaterial ? MaterialSymbols.assetName(icon, weight: weight) : nil
        if let asset, onDrawnWebAssets != nil { drawing.insert(asset) }
        if icon.set == .sf {
            let found = symbolPicture(icon.name, weight: weight, color: color, height: height)
            return (found.image, found.key, asset)
        }
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return (nil, nil, asset) }
        let limit = Double(Self.maxIconPixels)
        let scale = Double(safeContentsScale)
        let effectiveScale = min(scale, limit / max(width, height))
        let pixelWidth = max(min(Int((width * effectiveScale).rounded(.up)), Self.maxIconPixels), 1)
        let pixelHeight = max(min(Int((height * effectiveScale).rounded(.up)), Self.maxIconPixels), 1)
        let key = "\(icon.value)|\(weight.whole)|\(color.hex)|\(pixelWidth)x\(pixelHeight)"
        if let cached = symbolCache.image(for: key) { return (cached, key, asset) }
        let glyph = icon.set == .lucide ? LucideIcons.glyph(icon.name, weight: weight) : iconProvider?(icon, weight)
        guard let glyph, let rendered = glyph.image(width: pixelWidth, height: pixelHeight, color: color.cgColor) else { return (nil, key, asset) }
        symbolCache.insert(rendered, for: key)
        return (rendered, key, asset)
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
        symbolPicture(name, weight: weight, color: color, height: height).image
    }

    /// The symbol, and the name it is kept under in `symbolCache`.
    private func symbolPicture(_ name: String, weight: Double, color: ColorValue, height: Double) -> (image: CGImage?, key: String?) {
        guard height.isFinite, height > 0, !name.isEmpty else { return (nil, nil) }
        let weight = finite(weight, or: 400)
        let color = finiteColor(color)
        let limit = Double(Self.maxIconPixels)
        let rawPixels = (height * Double(safeContentsScale)).rounded(.up)
        let pixels = rawPixels.isFinite ? max(min(Int(min(rawPixels, limit)), Self.maxIconPixels), 1) : Self.maxIconPixels
        let key = "\(name)|\(weight.whole)|\(color.hex)|\(pixels)"
        if let cached = symbolCache.image(for: key) { return (cached, key) }
        let pointSize = min(height, limit) * 0.8
        guard pointSize > 0 else { return (nil, key) }
        #if canImport(AppKit)
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: fontWeight(weight))
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(cgColor: color.cgColor) ?? .black]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration), image.size.width > 0, image.size.height > 0
        else { return (nil, key) }
        let scale = Double(pixels) / max(image.size.height, 1)
        let rawWidth = (image.size.width * scale).rounded(.up)
        guard rawWidth.isFinite, rawWidth >= 1 else { return (nil, key) }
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
        ) else { return (nil, key) }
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
        else { return (nil, key) }
        let scale = Double(pixels) / max(image.size.height, 1)
        let rawWidth = (image.size.width * scale).rounded(.up)
        guard rawWidth.isFinite, rawWidth >= 1 else { return (nil, key) }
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
        return (rendered, key)
    }

    private func applyShadow(_ shadow: Shadow, to layer: CALayer, path: @autoclosure () -> CGPath) {
        let radius = finite(shadow.radius).clampedFinite(0...LayerRenderer.maxShadowRadius)
        guard radius > 0 else {
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            return
        }
        let color = finiteColor(shadow.color)
        let offset = shadow.offset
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
        // Every view's colors are asked for on every frame it is drawn: the color made
        // for the same four numbers is given again.
        let asked = MadeColors.Asked(red: component(red), green: component(green), blue: component(blue), alpha: component(alpha, fallback: 1))
        if let known = MadeColors.kept.withLock({ $0[asked] }) { return known.color }
        let color = CGColor(srgbRed: asked.red, green: asked.green, blue: asked.blue, alpha: asked.alpha)
        MadeColors.kept.withLock { kept in
            if kept.count >= MadeColors.most { kept.removeAll(keepingCapacity: true) }
            kept[asked] = MadeColors.Made(color: color)
        }
        return color
    }
}

/// The colors `ColorValue.cgColor` made, by their components as Core Graphics is given them.
nonisolated enum MadeColors {
    struct Asked: Hashable, Sendable {
        var red: CGFloat
        var green: CGFloat
        var blue: CGFloat
        var alpha: CGFloat
    }

    struct Made: @unchecked Sendable {
        let color: CGColor
    }

    static let kept = Mutex<[Asked: Made]>([:])
    /// The most colors kept; past it they are all let go, since a color that changes
    /// every frame would otherwise fill it for ever.
    static let most = 1024
    /// How many colors are kept now; for tests.
    static var count: Int { kept.withLock(\.count) }
}

/// Pictures kept by a name, the one used longest ago let go first, held to a number of
/// entries and of bytes. A picture larger than the bytes allowed is still kept, alone.
struct ImageCache {
    let mostBytes: Int
    let mostEntries: Int
    /// Each picture with what it weighs and when it was last used, as a count of uses.
    private var images: [String: (image: CGImage, cost: Int, used: Int)] = [:]
    private var uses = 0
    private(set) var bytes = 0

    init(mostBytes: Int, mostEntries: Int) {
        self.mostBytes = mostBytes
        self.mostEntries = mostEntries
    }

    var count: Int { images.count }

    /// The picture, which now counts as just used.
    mutating func image(for key: String) -> CGImage? {
        guard let index = images.index(forKey: key) else { return nil }
        uses += 1
        images.values[index].used = uses
        return images.values[index].image
    }

    mutating func insert(_ image: CGImage, for key: String) {
        if let old = images.removeValue(forKey: key) { bytes -= old.cost }
        let cost = max(image.bytesPerRow * image.height, image.width * image.height * 4)
        uses += 1
        images[key] = (image, cost, uses)
        bytes += cost
        // The one just put in was used last, so it is never the one let go.
        while images.count > 1, images.count > mostEntries || bytes > mostBytes {
            guard let first = images.min(by: { $0.value.used < $1.value.used })?.key,
                  let gone = images.removeValue(forKey: first) else { break }
            bytes -= gone.cost
        }
    }
}
