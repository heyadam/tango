import CoreGraphics
import Foundation
import PaperEngine
import PaperModel

/// The one session the golden tests play every gallery example through, a frame at a time:
/// `GoldenFrameTests` writes down every frame of it, `GoldenPictureTests` (which builds
/// this same file: `Tests/PaperEditorTests/GoldenSession.swift` is a link to it) draws a
/// few. Changing anything here changes what every example is sent, so every recording of
/// both is made again.
///
/// It has two halves. The first is the same touches for every example: a tap, a drag
/// across the middle, a drag up the screen, two fingers pinching. The second looks at the
/// tree as it is by then and touches views that are really there, first of all the ones
/// a patch reads touches of (taps, a resting
/// pointer, drags from them in each direction, a long press, typing into a text field), so an example whose
/// one control is somewhere a fixed touch misses is still played with. What it finds
/// depends only on the tree, so on the same engine it is the same every run.
struct GoldenSession {
    /// What one frame is sent before it runs, and whether a picture is worth taking after it.
    struct Frame {
        var events: [InputEvent] = []
        var look: String?
    }

    static let frameLength = 1.0 / 60.0

    let size: Size2
    /// The views a patch that reads touches is bound to (an Interaction, a Drag, a Swipe):
    /// where touching does something.
    let touched: Set<LayerID>
    private var waiting: [Frame] = []
    private var stage = 0

    /// Whether it ends after the views patches read touches of have been touched: the
    /// first half and a little more, for `GoldenPictureTests`, where a frame costs more.
    let isBrief: Bool

    init(_ document: Document, brief: Bool = false) {
        isBrief = brief
        size = document.screen.value(.size).sizeValue
        // As it runs: with every component's views and patches copied into each use of it.
        let graph = ComponentExpansion.expand(document).graph
        touched = Set(graph.nodes.filter { $0.kind != PatchKind.view }.compactMap(\.layerID))
    }

    /// The next frame, or nil once the session is over. `root` is the tree as it is now.
    mutating func next(_ root: ResolvedLayer) -> Frame? {
        while waiting.isEmpty {
            guard let frames = frames(ofStage: stage, root) else { return nil }
            waiting = frames
            stage += 1
        }
        return waiting.removeFirst()
    }

    // MARK: The stages

    private func frames(ofStage stage: Int, _ root: ResolvedLayer) -> [Frame]? {
        let (w, h) = (size.width, size.height)
        func at(_ x: Double, _ y: Double) -> Point2 { Point2(x: w * x, y: h * y) }
        if isBrief, stage >= 10 { return stage == 10 ? Self.rest(12, look: "end") : nil }
        switch stage {
        case 0: return Self.rest(6, look: "start")
        case 1: return Self.tap(at(0.5, 0.45), rest: 8)
        case 2: return Self.drag(from: at(0.8, 0.5), to: at(0.2, 0.5), look: "drag across", rest: 10)
        case 3: return Self.drag(from: at(0.5, 0.7), to: at(0.5, 0.3), rest: 10)
        case 4: return pinch()
        case 5...9:
            // Five views a patch reads touches of, each given a resting pointer, a short
            // drag (left, then up for the next) and a tap: whatever its patch is, one of
            // those is likely what it waits for.
            let targets = Self.touchedTargets(in: root, size: size, touched: touched)
            guard stage - 5 < targets.count else { return [] }
            let point = Self.pick(targets, targets.count <= 5 ? Double(stage - 5) / Double(max(targets.count - 1, 1)) : Double(stage - 5) / 4)!
            let to = stage % 2 == 1 ? Point2(x: point.x - 70, y: point.y) : Point2(x: point.x, y: point.y - 70)
            return [Frame(events: [.hover(point)])] + Self.rest(2) + [Frame(events: [.hover(nil)])]
                + Self.drag(from: point, to: to, hold: 2, moves: 5, rest: 5)
                + Self.tap(point, rest: 5)
        case 10...14:
            // Five taps on views that are there, spread through the tree.
            let targets = Self.targets(in: root, size: size)
            return Self.tap(Self.pick(targets, Double(stage - 10) / 4) ?? at(0.5, 0.5), rest: 5)
        case 15...17:
            // A pointer resting over three of them, then gone.
            let targets = Self.targets(in: root, size: size)
            let point = Self.pick(targets, Double(stage - 14) / 4) ?? at(0.5, 0.5)
            return [Frame(events: [.hover(point)])] + Self.rest(2) + (stage == 17 ? [Frame(events: [.hover(nil)])] + Self.rest(1) : [])
        case 18...22:
            // Four drags that start on a view (left, up, right, down), and a tap low down.
            guard stage < 22 else { return Self.tap(at(0.5, 0.85), rest: 6) }
            let targets = Self.targets(in: root, size: size)
            let from = Self.pick(targets, [0.2, 0.4, 0.6, 0.8][stage - 18]) ?? at(0.5, 0.5)
            let by = [Point2(x: -110, y: 0), Point2(x: 0, y: -110), Point2(x: 110, y: 0), Point2(x: 0, y: 110)][stage - 18]
            return Self.drag(
                from: from, to: Point2(x: from.x + by.x, y: from.y + by.y), hold: 2, moves: 8,
                look: stage == 19 ? "drag from a view" : nil, rest: 6
            )
        case 23:
            // A long press on the last view in the lower part of the screen, where a
            // button to hold usually is.
            let targets = Self.targets(in: root, size: size)
            let point = targets.last { $0.y > h * 0.6 } ?? targets.last ?? at(0.5, 0.8)
            var frames = [Frame(events: [.touchDown(point)])] + Self.rest(40)
            frames[frames.count - 1].look = "held"
            return frames + [Frame(events: [.touchUp(point)])] + Self.rest(8)
        case 24:
            // A tap on the first text field (or the top of the screen), then typing.
            let point = Self.firstField(in: root) ?? at(0.5, 0.2)
            var frames = Self.tap(point, rest: 4)
            frames += [Frame(events: [.text("Hi")])] + Self.rest(2)
            frames += [Frame(events: [.text(" 4u")])] + Self.rest(2)
            frames += [Frame(events: [.deleteBackward])] + Self.rest(2)
            frames += [Frame(events: [.keyDown("a")]), Frame(), Frame(events: [.keyUp("a")])] + Self.rest(2)
            frames += [Frame(events: [.submit])] + Self.rest(6)
            return frames
        case 25: return Self.rest(24, look: "end")
        default: return nil
        }
    }

    static func rest(_ count: Int, look: String? = nil) -> [Frame] {
        var frames = [Frame](repeating: Frame(), count: count)
        if count > 0 { frames[count - 1].look = look }
        return frames
    }

    static func tap(_ point: Point2, rest count: Int) -> [Frame] {
        [Frame(events: [.touchDown(point)]), Frame(events: [.touchUp(point)])] + rest(count)
    }

    /// A finger down, held still for `hold` frames, moved in `moves` steps and lifted. The
    /// picture, if one is asked for, is taken two thirds of the way along.
    static func drag(from: Point2, to: Point2, hold: Int = 0, moves: Int = 12, look: String? = nil, rest count: Int) -> [Frame] {
        var frames = [Frame(events: [.touchDown(from)])] + rest(hold)
        for step in 1...moves {
            let t = Double(step) / Double(moves)
            let point = Point2(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            frames.append(Frame(events: [.touchMoved(point)], look: step == moves * 2 / 3 ? look : nil))
        }
        return frames + [Frame(events: [.touchUp(to)])] + rest(count)
    }

    /// Two fingers either side of the middle that spread to 1.8 times as far apart and
    /// turn 25 degrees, sent as the touches a phone's screen reports.
    private func pinch() -> [Frame] {
        func fingers(_ progress: Double) -> (Point2, Point2) {
            let reach = 44 * (1 + 0.8 * progress), angle = 25 * progress * Double.pi / 180
            let offset = Point2(x: cos(angle) * reach, y: sin(angle) * reach)
            let middle = Point2(x: size.width / 2, y: size.height / 2)
            return (Point2(x: middle.x - offset.x, y: middle.y - offset.y), Point2(x: middle.x + offset.x, y: middle.y + offset.y))
        }
        var (a, b) = fingers(0)
        var frames = [Frame(events: [.touchBegan(id: 0, a), .touchBegan(id: 1, b)])]
        for step in 1...12 {
            (a, b) = fingers(Double(step) / 12)
            frames.append(Frame(events: [.touchChanged(id: 0, a), .touchChanged(id: 1, b)], look: step == 9 ? "pinch" : nil))
        }
        return frames + [Frame(events: [.touchEnded(id: 0, a), .touchEnded(id: 1, b)])] + Self.rest(10)
    }

    // MARK: Views to touch

    static func pick(_ targets: [Point2], _ fraction: Double) -> Point2? {
        guard !targets.isEmpty else { return nil }
        return targets[min(Int((Double(targets.count - 1) * fraction).rounded()), targets.count - 1)]
    }

    /// The middle of every view that is the one a touch at its middle reaches first, in
    /// the screen's coordinates and in the order of the tree.
    static func targets(in root: ResolvedLayer, size: Size2) -> [Point2] {
        var found: [Point2] = []
        func walk(_ layer: ResolvedLayer, _ toRoot: CGAffineTransform) {
            for child in layer.children {
                let transform = child.transformToParent.concatenating(toRoot)
                let own = child.size
                let middle = CGPoint(x: own.width / 2, y: own.height / 2).applying(transform)
                let point = Point2(x: Double(middle.x), y: Double(middle.y))
                if point.x.isFinite, point.y.isFinite, point.x > 1, point.y > 1, point.x < size.width - 1, point.y < size.height - 1,
                   let first = root.hits(at: point).first, first.layer == child.id, first.instance == child.instance,
                   !found.contains(point) {
                    found.append(point)
                }
                walk(child, transform)
            }
        }
        walk(root, .identity)
        return found
    }

    /// The middle of each view a patch reads touches of, where a touch there reaches it:
    /// in the order of the tree, every repetition of a repeated one.
    static func touchedTargets(in root: ResolvedLayer, size: Size2, touched: Set<LayerID>) -> [Point2] {
        var found: [Point2] = []
        func walk(_ layer: ResolvedLayer, _ toRoot: CGAffineTransform) {
            for child in layer.children {
                let transform = child.transformToParent.concatenating(toRoot)
                if touched.contains(child.id) {
                    let own = child.size
                    let middle = CGPoint(x: own.width / 2, y: own.height / 2).applying(transform)
                    let point = Point2(x: Double(middle.x), y: Double(middle.y))
                    if point.x.isFinite, point.y.isFinite, point.x > 1, point.y > 1, point.x < size.width - 1, point.y < size.height - 1,
                       root.hits(at: point).contains(where: { $0.layer == child.id && $0.instance == child.instance }),
                       !found.contains(point) {
                        found.append(point)
                    }
                }
                walk(child, transform)
            }
        }
        walk(root, .identity)
        return found
    }

    /// The middle of the first text field in the tree, in the screen's coordinates.
    static func firstField(in root: ResolvedLayer) -> Point2? {
        func find(_ layer: ResolvedLayer, _ toRoot: CGAffineTransform) -> Point2? {
            for child in layer.children {
                let transform = child.transformToParent.concatenating(toRoot)
                if child.kind == .textField {
                    let own = child.size
                    let middle = CGPoint(x: own.width / 2, y: own.height / 2).applying(transform)
                    return Point2(x: Double(middle.x), y: Double(middle.y))
                }
                if let found = find(child, transform) { return found }
            }
            return nil
        }
        return find(root, .identity)
    }
}
