#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel

/// A 2D affine transform: `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`. The engine's own, so
/// hit testing and the Morph transition run where Core Graphics does not (the web player).
/// It reads as `CGAffineTransform` does, and `ResolvedLayer` hands it out as one on Apple's
/// platforms.
public struct Affine2: Sendable, Hashable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var tx: Double
    public var ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public static let identity = Affine2(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public static func translation(x: Double, y: Double) -> Affine2 {
        Affine2(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y)
    }

    public static func scale(x: Double, y: Double) -> Affine2 {
        Affine2(a: x, b: 0, c: 0, d: y, tx: 0, ty: 0)
    }

    /// A turn by `radians`, clockwise where y runs down.
    public static func rotation(_ radians: Double) -> Affine2 {
        let cosine = cos(radians), sine = sin(radians)
        return Affine2(a: cosine, b: sine, c: -sine, d: cosine, tx: 0, ty: 0)
    }

    /// This transform, then `next`.
    public func concatenating(_ next: Affine2) -> Affine2 {
        Affine2(
            a: a * next.a + b * next.c,
            b: a * next.b + b * next.d,
            c: c * next.a + d * next.c,
            d: c * next.b + d * next.d,
            tx: tx * next.a + ty * next.c + next.tx,
            ty: tx * next.b + ty * next.d + next.ty
        )
    }

    public var determinant: Double { a * d - b * c }

    /// A transform that sends every point nowhere: what undoing one with a part that is not
    /// finite gives. Nothing is inside anything under it, so hit testing finds nothing.
    public static let nowhere = Affine2(a: .nan, b: .nan, c: .nan, d: .nan, tx: .nan, ty: .nan)

    /// The transform that undoes this one; this one unchanged when it flattens everything
    /// onto a line or a point, as Core Graphics answers.
    ///
    /// Unlike Core Graphics it does not lose the answer when the determinant leaves the range
    /// of a `Double`: the scale is taken out before dividing, so a view scaled by 1e200 (a
    /// determinant of 1e400) undoes to a scale of 1e-200, not to zeros that send every point
    /// to its corner, and one scaled by 1e-200 is undone rather than left alone. A transform
    /// with a part that is not finite undoes to `nowhere` (Core Graphics gives a mix of zeros
    /// and NaN): no point is in a view placed that way, as none was before.
    public func inverted() -> Affine2 {
        guard a.isFinite, b.isFinite, c.isFinite, d.isFinite, tx.isFinite, ty.isFinite else { return .nowhere }
        let largest = Swift.max(abs(a), abs(b), abs(c), abs(d))
        guard largest > 0 else { return self }
        let a1 = a / largest, b1 = b / largest, c1 = c / largest, d1 = d / largest
        let determinant = a1 * d1 - b1 * c1
        guard determinant != 0 else { return self }
        // Divided twice rather than by their product, which could overflow.
        let ia = d1 / determinant / largest, ib = -b1 / determinant / largest
        let ic = -c1 / determinant / largest, id = a1 / determinant / largest
        return Affine2(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }

    public func applying(to point: Point2) -> Point2 {
        Point2(x: a * point.x + c * point.y + tx, y: b * point.x + d * point.y + ty)
    }
}

/// A rectangle with its origin at the top left.
public struct Rect2: Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// The smallest upright rectangle around this one after `transform`.
    public func applying(_ transform: Affine2) -> Rect2 {
        let corners = [
            transform.applying(to: Point2(x: minX, y: minY)), transform.applying(to: Point2(x: maxX, y: minY)),
            transform.applying(to: Point2(x: minX, y: maxY)), transform.applying(to: Point2(x: maxX, y: maxY)),
        ]
        let left = corners.map(\.x).min() ?? x, right = corners.map(\.x).max() ?? x
        let top = corners.map(\.y).min() ?? y, bottom = corners.map(\.y).max() ?? y
        return Rect2(x: left, y: top, width: right - left, height: bottom - top)
    }
}

#if canImport(CoreGraphics)
import CoreGraphics

extension Affine2 {
    public var cgAffineTransform: CGAffineTransform {
        CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }
}

extension Rect2 {
    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}
#endif
