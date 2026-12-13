import CoreGraphics
import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// The engine's own geometry and its text seam: what lets it run where Core Graphics and
/// Core Text are not (the web player), and must answer as they do where they are.
@Suite struct PortabilityTests {
    @Test func affineAnswersAsCoreGraphicsDoes() {
        let parts: [(Affine2, CGAffineTransform)] = [
            (.translation(x: -12, y: 7.5), CGAffineTransform(translationX: -12, y: 7.5)),
            (.scale(x: 1.5, y: 0.25), CGAffineTransform(scaleX: 1.5, y: 0.25)),
            (.rotation(0.7), CGAffineTransform(rotationAngle: 0.7)),
            (.translation(x: 300, y: -40), CGAffineTransform(translationX: 300, y: -40)),
        ]
        var ours = Affine2.identity
        var theirs = CGAffineTransform.identity
        for (mine, cg) in parts {
            ours = ours.concatenating(mine)
            theirs = theirs.concatenating(cg)
            #expect(near(ours.cgAffineTransform, theirs))
        }
        #expect(near(ours.inverted().cgAffineTransform, theirs.inverted()))
        let point = ours.applying(to: Point2(x: 3, y: -8))
        let cgPoint = CGPoint(x: 3, y: -8).applying(theirs)
        #expect(abs(point.x - cgPoint.x) < 1e-9 && abs(point.y - cgPoint.y) < 1e-9)

        let rect = Rect2(x: 10, y: 20, width: 80, height: 30).applying(ours).cgRect
        let cgRect = CGRect(x: 10, y: 20, width: 80, height: 30).applying(theirs)
        #expect(abs(rect.minX - cgRect.minX) < 1e-9 && abs(rect.minY - cgRect.minY) < 1e-9)
        #expect(abs(rect.width - cgRect.width) < 1e-9 && abs(rect.height - cgRect.height) < 1e-9)
    }

    /// Core Graphics takes its sines and cosines its own way, so the last digits differ.
    func near(_ a: CGAffineTransform, _ b: CGAffineTransform) -> Bool {
        zip([a.a, a.b, a.c, a.d, a.tx, a.ty], [b.a, b.b, b.c, b.d, b.tx, b.ty]).allSatisfy { abs($0 - $1) < 1e-9 }
    }

    @Test func aTransformThatFlattensIsLeftAlone() {
        // As Core Graphics answers: a transform onto a line or a point is not undone.
        let flat: [CGAffineTransform] = [
            CGAffineTransform(scaleX: 0, y: 1), CGAffineTransform(scaleX: 1, y: 0), CGAffineTransform(scaleX: 0, y: 0),
            CGAffineTransform(a: 1, b: 2, c: 2, d: 4, tx: 5, ty: -3), CGAffineTransform(a: 0, b: 0, c: 0, d: 0, tx: 7, ty: 8),
            CGAffineTransform(a: 3, b: 0, c: 6, d: 0, tx: 1, ty: 1),
            CGAffineTransform(scaleX: 0, y: 2).concatenating(CGAffineTransform(rotationAngle: 0.5)),
        ]
        for cg in flat {
            let ours = Affine2(a: cg.a, b: cg.b, c: cg.c, d: cg.d, tx: cg.tx, ty: cg.ty)
            #expect(ours.inverted().cgAffineTransform == cg.inverted(), "\(cg)")
            #expect(cg.inverted() == cg, "Core Graphics leaves it alone too")
        }
    }

    @Test func inversionAgreesWithCoreGraphicsWhereItHasAnAnswer() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            func number(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &generator) }
            let cg = CGAffineTransform(translationX: number(-500...500), y: number(-500...500))
                .concatenating(CGAffineTransform(scaleX: number(0.01...50), y: number(0.01...50)))
                .concatenating(CGAffineTransform(rotationAngle: number(-7...7)))
                .concatenating(CGAffineTransform(translationX: number(-500...500), y: number(-500...500)))
            let ours = Affine2(a: cg.a, b: cg.b, c: cg.c, d: cg.d, tx: cg.tx, ty: cg.ty).inverted().cgAffineTransform
            let theirs = cg.inverted()
            let parts = zip([ours.a, ours.b, ours.c, ours.d, ours.tx, ours.ty], [theirs.a, theirs.b, theirs.c, theirs.d, theirs.tx, theirs.ty])
            #expect(parts.allSatisfy { abs($0 - $1) <= 1e-9 * max(1, abs($1)) }, "\(cg)")
        }
    }

    @Test func aDeterminantPastADoubleIsStillUndone() {
        // Core Graphics turns a scale of 1e200 into zeros (its determinant, 1e400, is
        // infinite), which sends every point to the corner; the answer is a scale of 1e-200.
        let huge = Affine2.translation(x: -50, y: -50).concatenating(.scale(x: 1e200, y: 1e200)).concatenating(.translation(x: 50, y: 50))
        let back = huge.inverted()
        #expect(abs(back.a - 1e-200) < 1e-210 && abs(back.d - 1e-200) < 1e-210 && back.b == 0 && back.c == 0)
        let point = back.applying(to: Point2(x: 10, y: 300))
        #expect(abs(point.x - 50) < 1e-9 && abs(point.y - 50) < 1e-9, "every point is the centre's")
        let tiny = Affine2.scale(x: 1e-200, y: 1e-200).inverted()
        #expect(abs(tiny.a - 1e200) < 1e190 && abs(tiny.d - 1e200) < 1e190)
        // A part that is not finite undoes to nowhere: no point is inside anything.
        for broken in [Affine2.scale(x: .infinity, y: 1), Affine2(a: .nan, b: 0, c: 0, d: 1, tx: 0, ty: 0), .translation(x: .infinity, y: 0)] {
            let undone = broken.inverted().applying(to: Point2(x: 1, y: 2))
            #expect(undone.x.isNaN && undone.y.isNaN)
        }
    }

    // MARK: Placement and hit testing, against the transforms Core Graphics composed

    /// The transform the engine composed with Core Graphics before it had its own
    /// (`ResolvedLayer.transformToParent` at fa3e841), from the layer's stored geometry.
    static func composedByCoreGraphics(_ layer: ResolvedLayer) -> CGAffineTransform {
        let screen = layer.kind == .screen
        let size = layer.value(.size).sizeValue
        let position = screen ? .zero : layer.value(.position).pointValue
        let anchor = layer.value(.anchor).pointValue
        let scale = screen ? 1 : layer.value(.scale).numberValue
        let rotation = screen ? 0 : layer.value(.rotation).numberValue
        let origin = CGPoint(
            x: layer.anchorOffset.x + position.x - anchor.x * size.width,
            y: layer.anchorOffset.y + position.y - anchor.y * size.height
        )
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(rotationAngle: rotation * .pi / 180))
            .concatenating(CGAffineTransform(translationX: center.x + origin.x, y: center.y + origin.y))
    }

    /// A screen of views nested three deep, with every anchor, rotations, scales (none
    /// zero), zero sizes and clipping, laid out.
    static func randomScreen(using generator: inout some RandomNumberGenerator) -> ResolvedLayer {
        func number(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &generator) }
        func view(_ depth: Int) -> Layer {
            var layer = Layer.new(Bool.random(using: &generator) ? .view : .ellipse)
            let zero = Int.random(in: 0..<8, using: &generator) == 0
            layer.set(.size, .size(Size2(width: zero ? 0 : number(1...300), height: zero ? number(0...1) : number(1...300))))
            let anchors: [Double] = [0, 0.5, 1, number(0...1)]
            layer.set(.anchor, .point(Point2(x: anchors.randomElement(using: &generator)!, y: anchors.randomElement(using: &generator)!)))
            layer.set(.position, .point(Point2(x: number(-150...150), y: number(-150...150))))
            if Bool.random(using: &generator) { layer.set(.scale, .number(number(0.2...3))) }
            if Bool.random(using: &generator) { layer.set(.rotation, .number(number(-360...360))) }
            if Int.random(in: 0..<3, using: &generator) == 0 { layer.set(.clips, .bool(true)) }
            if depth < 3 {
                layer.children = (0..<Int.random(in: 0...3, using: &generator)).map { _ in view(depth + 1) }
            }
            return layer
        }
        var screen = Layer(kind: .screen, children: (0..<Int.random(in: 1...4, using: &generator)).map { _ in view(1) })
        screen.set(.size, .size(Size2(width: 390, height: 844)))
        return ResolvedLayer(screen).laidOut()
    }

    static func everyLayer(_ layer: ResolvedLayer) -> [ResolvedLayer] { [layer] + layer.children.flatMap(everyLayer) }

    @Test func aLayerPlacesItselfAsCoreGraphicsComposedIt() {
        var generator = SystemRandomNumberGenerator()
        var layers: [ResolvedLayer] = []
        for _ in 0..<60 { layers += Self.everyLayer(Self.randomScreen(using: &generator)) }
        // And one by hand, with each part on its own.
        var single = Layer.new(.view)
        single.set(.size, .size(Size2(width: 120, height: 60)))
        single.set(.position, .point(Point2(x: 40, y: 25)))
        single.set(.anchor, .point(Point2(x: 1, y: 0.5)))
        single.set(.scale, .number(1.4))
        single.set(.rotation, .number(33))
        layers.append(ResolvedLayer(single))
        #expect(layers.count > 200)
        for layer in layers {
            let expected = Self.composedByCoreGraphics(layer)
            #expect(near(layer.placement.cgAffineTransform, expected), "\(layer.name) \(layer.placement) \(expected)")
            #expect(near(layer.transformToParent, expected))
            #expect(layer.bounds.cgRect == layer.frame)
        }
    }

    /// Hit testing as the engine did it with Core Graphics: the layers under a point, front
    /// to back, and whether the point was within `edge` of a side of any layer it was tested
    /// against (where rounding may go either way).
    static func hitsByCoreGraphics(_ layer: ResolvedLayer, at point: CGPoint, edge: Double, into hits: inout [LayerID], nearEdge: inout Bool) {
        let transform = composedByCoreGraphics(layer)
        guard abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { return }
        let local = point.applying(transform.inverted())
        let size = layer.size
        let inside = local.x >= 0 && local.y >= 0 && local.x <= size.width && local.y <= size.height
        if min(abs(local.x), abs(local.y), abs(local.x - size.width), abs(local.y - size.height)) < edge { nearEdge = true }
        if layer.clips, !inside { return }
        for child in layer.children.reversed() {
            hitsByCoreGraphics(child, at: local, edge: edge, into: &hits, nearEdge: &nearEdge)
        }
        if inside { hits.append(layer.id) }
    }

    @Test func hitTestingFindsWhatCoreGraphicsFound() {
        var generator = SystemRandomNumberGenerator()
        var compared = 0
        for _ in 0..<80 {
            let screen = Self.randomScreen(using: &generator)
            for _ in 0..<150 {
                let point = CGPoint(x: Double.random(in: -20...410, using: &generator), y: Double.random(in: -20...864, using: &generator))
                var expected: [LayerID] = []
                var nearEdge = false
                Self.hitsByCoreGraphics(screen, at: point, edge: 1e-6, into: &expected, nearEdge: &nearEdge)
                let found = screen.hitTest(Point2(x: point.x, y: point.y), options: .editing)
                if nearEdge { continue }
                compared += 1
                if found != expected {
                    Issue.record("at \(point): \(found) but Core Graphics found \(expected)")
                    return
                }
            }
        }
        #expect(compared > 10_000)
    }

    @Test func aViewScaledPastADoubleIsHitWhereItIs() {
        // Scaled by 1e200 about its centre, a view covers the screen: every point is in it
        // (Core Graphics said so too, by sending every point to its corner). A small child
        // at its corner is scaled far off the screen, so no point is in that.
        var child = Layer.new(.view)
        child.set(.size, .size(Size2(width: 10, height: 10)))
        var big = Layer.new(.view)
        big.set(.size, .size(Size2(width: 100, height: 100)))
        big.set(.position, .point(Point2(x: 100, y: 100)))
        big.set(.scale, .number(1e200))
        big.children = [child]
        var screen = Layer(kind: .screen, children: [big])
        screen.set(.size, .size(Size2(width: 390, height: 844)))
        let tree = ResolvedLayer(screen).laidOut()
        let bigID = tree.children[0].id, childID = tree.children[0].children[0].id
        for point in [Point2(x: 0, y: 0), Point2(x: 150, y: 150), Point2(x: 389, y: 843)] {
            let hits = tree.hitTest(point, options: .editing)
            #expect(hits.contains(bigID) && !hits.contains(childID), "\(point)")
        }
        // A scale that is not finite places it nowhere: nothing in it is hit.
        var broken = tree
        broken.children[0].overrides[.scale] = .number(.infinity)
        #expect(broken.hitTest(Point2(x: 150, y: 150), options: .editing) == [broken.id])
    }

    /// A host that sets type itself answers for it; what it leaves is measured as before.
    @Test func aHostCanMeasureText() {
        struct Fixed: TextMeasuring {
            func size(of text: String, fontSize: Double, weight: Double, family: String, italic: Bool, maxWidth: Double?) -> Size2? {
                family == "Portability Test Family" ? Size2(width: Double(text.count) * 10, height: 20) : nil
            }
        }
        let before = TextMeasurer.measure("Hello", fontSize: 17, weight: 400, maxWidth: nil)
        TextMeasurer.use(Fixed())
        defer { TextMeasurer.use(nil) }
        #expect(TextMeasurer.measure("Hello", fontSize: 17, weight: 400, family: "Portability Test Family", maxWidth: nil) == Size2(width: 50, height: 20))
        #expect(TextMeasurer.measure("Hello", fontSize: 17, weight: 400, maxWidth: nil) == before)
    }
}
