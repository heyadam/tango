#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel

/// Closed-form damped spring. Each step starts from the current position and velocity, so
/// changing the target mid-flight is continuous and the result does not depend on frame rate.
public enum Spring {
    /// - Parameters:
    ///   - response: Seconds for one undamped oscillation; smaller is stiffer.
    ///   - dampingRatio: 1 is critically damped, below 1 overshoots.
    public static func step(
        position: Double,
        velocity: Double,
        target: Double,
        response: Double,
        dampingRatio: Double,
        dt: Double
    ) -> (position: Double, velocity: Double) {
        let safeTarget = target.isFinite ? target : 0
        guard position.isFinite, velocity.isFinite, target.isFinite else {
            return (safeTarget, 0)
        }
        guard dt.isFinite, dt > 0 else { return (position, velocity) }
        let safeResponse = response.isFinite ? min(max(response, 0.01), 1000) : 0.4
        let omega = 2 * Double.pi / safeResponse
        let zeta = dampingRatio.isFinite ? min(max(dampingRatio, 0.01), 1000) : 1.0
        let x0 = position - target
        let v0 = velocity
        let t = dt

        let nextPosition: Double
        let nextVelocity: Double

        if abs(zeta - 1) < 1e-6 {
            let b = v0 + omega * x0
            let e = exp(-omega * t)
            let x = (x0 + b * t) * e
            nextPosition = target + x
            nextVelocity = (b - omega * (x0 + b * t)) * e
        } else if zeta < 1 {
            let wd = omega * (1 - zeta * zeta).squareRoot()
            let a = x0
            let b = (v0 + zeta * omega * x0) / wd
            let e = exp(-zeta * omega * t)
            let c = cos(wd * t)
            let s = sin(wd * t)
            let x = e * (a * c + b * s)
            nextPosition = target + x
            nextVelocity = e * ((b * wd - zeta * omega * a) * c - (a * wd + zeta * omega * b) * s)
        } else {
            let s = omega * (zeta * zeta - 1).squareRoot()
            let r1 = -zeta * omega + s
            let r2 = -zeta * omega - s
            let c2 = (v0 - r1 * x0) / (r2 - r1)
            let c1 = x0 - c2
            let e1 = exp(r1 * t)
            let e2 = exp(r2 * t)
            nextPosition = target + c1 * e1 + c2 * e2
            nextVelocity = c1 * r1 * e1 + c2 * r2 * e2
        }

        guard nextPosition.isFinite, nextVelocity.isFinite else { return (safeTarget, 0) }
        return (nextPosition, nextVelocity)
    }

    /// Whether the spring is close enough to its target to stop.
    public static func isAtRest(position: Double, velocity: Double, target: Double) -> Bool {
        abs(position - target) < 0.0005 && abs(velocity) < 0.005
    }
}

public enum EasingCurve: String, Sendable, CaseIterable {
    case linear = "Linear"
    case easeIn = "Ease In"
    case easeOut = "Ease Out"
    case easeInOut = "Ease In Out"

    public func apply(_ t: Double) -> Double {
        let x = t.clampedFinite(0...1)
        switch self {
        case .linear:
            return x
        case .easeIn:
            return x * x * x
        case .easeOut:
            let inv = 1 - x
            return 1 - inv * inv * inv
        case .easeInOut:
            if x < 0.5 { return 4 * x * x * x }
            let inv = -2 * x + 2
            return 1 - inv * inv * inv / 2
        }
    }
}

/// A CSS-style timing curve from (0, 0) to (1, 1) through two handles, written
/// `cubic-bezier(x1, y1, x2, y2)`. The Curve Editor control makes one; an Easing Animation's
/// Curve takes the text as it takes the name of one of its own curves.
public struct CubicBezier: Sendable, Hashable {
    public var x1, y1, x2, y2: Double

    /// The handles' x are kept between 0 and 1, as CSS requires, so the curve is a function
    /// of time; y may go past the ends, for an overshoot.
    public init(x1: Double, y1: Double, x2: Double, y2: Double) {
        self.x1 = x1.clampedFinite(0...1)
        self.y1 = y1.isFinite ? min(max(y1, -10), 10) : 0
        self.x2 = x2.clampedFinite(0...1)
        self.y2 = y2.isFinite ? min(max(y2, -10), 10) : 1
    }

    /// Reads `cubic-bezier(x1, y1, x2, y2)`; nil for anything else.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.hasPrefix("cubic-bezier("), trimmed.hasSuffix(")") else { return nil }
        let numbers = trimmed.dropFirst("cubic-bezier(".count).dropLast()
            .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count == 4, numbers.allSatisfy(\.isFinite) else { return nil }
        self.init(x1: numbers[0], y1: numbers[1], x2: numbers[2], y2: numbers[3])
    }

    public var text: String {
        "cubic-bezier(\(Value.format(x1)), \(Value.format(y1)), \(Value.format(x2)), \(Value.format(y2)))"
    }

    private static func coordinate(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }

    /// The curve's value at time `x`, from 0 to 1.
    public func apply(_ x: Double) -> Double {
        let x = x.clampedFinite(0...1)
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        // x(t) never falls, since both handles' x are in 0…1: halve the interval.
        var low = 0.0, high = 1.0, t = x
        for _ in 0..<40 {
            let found = Self.coordinate(t, x1, x2)
            if abs(found - x) < 1e-7 { break }
            if found < x { low = t } else { high = t }
            t = (low + high) / 2
        }
        return Self.coordinate(t, y1, y2)
    }
}

extension EasingCurve {
    /// The cubic Bézier that draws this curve, as CSS and SwiftUI's `timingCurve` take it.
    /// The patch's own curves are cubic polynomials; these are their usual Bézier forms.
    public var bezier: CubicBezier {
        switch self {
        case .linear: CubicBezier(x1: 0, y1: 0, x2: 1, y2: 1)
        case .easeIn: CubicBezier(x1: 0.55, y1: 0.055, x2: 0.675, y2: 0.19)
        case .easeOut: CubicBezier(x1: 0.215, y1: 0.61, x2: 0.355, y2: 1)
        case .easeInOut: CubicBezier(x1: 0.645, y1: 0.045, x2: 0.355, y2: 1)
        }
    }

    /// The curve a Curve input names: one of the patch's own, or a `cubic-bezier(…)`.
    /// Anything else eases in and out.
    public static func function(for text: String) -> @Sendable (Double) -> Double {
        if let named = EasingCurve(rawValue: text) { return { named.apply($0) } }
        if let bezier = CubicBezier(text) { return { bezier.apply($0) } }
        return { EasingCurve.easeInOut.apply($0) }
    }
}
