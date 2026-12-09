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
        let flat = Affine2.scale(x: 0, y: 1)
        #expect(flat.inverted() == flat)
    }

    @Test func aLayerPlacesItselfTheSameEitherWay() {
        var layer = Layer.new(.view)
        layer.set(.size, .size(Size2(width: 120, height: 60)))
        layer.set(.position, .point(Point2(x: 40, y: 25)))
        layer.set(.scale, .number(1.4))
        layer.set(.rotation, .number(33))
        let resolved = ResolvedLayer(layer)
        #expect(resolved.placement.cgAffineTransform == resolved.transformToParent)
        #expect(resolved.bounds.cgRect == resolved.frame)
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
