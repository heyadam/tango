#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

// What the scene code (`SceneMath`, `SceneSpace`, `SceneDrag`, `SpatialPatches`…) uses of
// Apple's simd module, for WebAssembly, which has the standard library's SIMD vectors but
// not that module. The matrix and the quaternion are compiled everywhere, so the tests hold
// them to simd's answers; only where there is no simd do they and the functions take its names.

/// A 4x4 matrix by its columns, as `simd_float4x4`.
public struct PortableMatrix: Sendable, Equatable {
    public var columns: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)

    public init(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>, _ d: SIMD4<Float>) {
        columns = (a, b, c, d)
    }

    public init(diagonal d: SIMD4<Float>) {
        self.init(SIMD4(d.x, 0, 0, 0), SIMD4(0, d.y, 0, 0), SIMD4(0, 0, d.z, 0), SIMD4(0, 0, 0, d.w))
    }

    public init(rows: [SIMD4<Float>]) {
        func column(_ i: Int) -> SIMD4<Float> { SIMD4(rows[0][i], rows[1][i], rows[2][i], rows[3][i]) }
        self.init(column(0), column(1), column(2), column(3))
    }

    /// The turn a unit quaternion makes.
    public init(_ q: PortableQuaternion<Float>) {
        func column(_ axis: SIMD3<Float>) -> SIMD4<Float> { SIMD4(q.act(axis), 0) }
        self.init(column(SIMD3(1, 0, 0)), column(SIMD3(0, 1, 0)), column(SIMD3(0, 0, 1)), SIMD4(0, 0, 0, 1))
    }

    public subscript(_ i: Int) -> SIMD4<Float> {
        get {
            switch i {
            case 0: columns.0
            case 1: columns.1
            case 2: columns.2
            default: columns.3
            }
        }
        set {
            switch i {
            case 0: columns.0 = newValue
            case 1: columns.1 = newValue
            case 2: columns.2 = newValue
            default: columns.3 = newValue
            }
        }
    }

    public static func == (a: Self, b: Self) -> Bool { a.columns == b.columns }

    public static func * (m: Self, v: SIMD4<Float>) -> SIMD4<Float> {
        let xy = m.columns.0 * v.x + m.columns.1 * v.y
        return xy + m.columns.2 * v.z + m.columns.3 * v.w
    }

    public static func * (a: Self, b: Self) -> Self {
        Self(a * b.columns.0, a * b.columns.1, a * b.columns.2, a * b.columns.3)
    }

    public var transpose: Self { Self(rows: [columns.0, columns.1, columns.2, columns.3]) }

    /// The 2x2 determinants of the first two columns and of the last two.
    private var minors: (s: [Float], c: [Float]) {
        let (a, b, c, d) = columns
        func pairs(_ p: SIMD4<Float>, _ q: SIMD4<Float>) -> [Float] {
            [p.x * q.y - q.x * p.y, p.x * q.z - q.x * p.z, p.x * q.w - q.x * p.w,
             p.y * q.z - q.y * p.z, p.y * q.w - q.y * p.w, p.z * q.w - q.z * p.w]
        }
        return (pairs(a, b), pairs(c, d))
    }

    public var determinant: Float {
        let (s, c) = minors
        let outer = s[0] * c[5] - s[1] * c[4] + s[2] * c[3]
        return outer + s[3] * c[2] - s[4] * c[1] + s[5] * c[0]
    }

    /// Not finite for a matrix that cannot be undone, as simd's.
    public var inverse: Self {
        let (s, c) = minors
        let (a0, a1, a2, a3) = columns
        let by = 1 / determinant
        func row(_ p: SIMD4<Float>, _ m: [Float]) -> SIMD4<Float> {
            let x = p.y * m[5] - p.z * m[4] + p.w * m[3]
            let y = -p.x * m[5] + p.z * m[2] - p.w * m[1]
            let z = p.x * m[4] - p.y * m[2] + p.w * m[0]
            let w = -p.x * m[3] + p.y * m[1] - p.z * m[0]
            return SIMD4(x, y, z, w) * by
        }
        return Self(rows: [row(a1, c), -row(a0, c), row(a3, s), -row(a2, s)])
    }
}

/// A turn in space, as `simd_quatf` and `simd_quatd`.
public struct PortableQuaternion<Scalar: BinaryFloatingPoint & SIMDScalar & Sendable>: Sendable where Scalar.SIMD4Storage: Sendable {
    /// x, y and z, then the real part.
    public var vector: SIMD4<Scalar>

    public init(vector: SIMD4<Scalar>) { self.vector = vector }

    public init(angle: Scalar, axis: SIMD3<Scalar>) {
        let half = Double(angle) / 2
        vector = SIMD4(axis * Scalar(sin(half)), Scalar(cos(half)))
    }

    private var imaginary: SIMD3<Scalar> { SIMD3(vector.x, vector.y, vector.z) }

    private static func cross(_ a: SIMD3<Scalar>, _ b: SIMD3<Scalar>) -> SIMD3<Scalar> {
        let x = a.y * b.z - a.z * b.y
        let y = a.z * b.x - a.x * b.z
        let z = a.x * b.y - a.y * b.x
        return SIMD3(x, y, z)
    }

    public static func * (p: Self, q: Self) -> Self {
        let a = p.imaginary, b = q.imaginary
        let turned = b * p.vector.w + a * q.vector.w + cross(a, b)
        return Self(vector: SIMD4(turned, p.vector.w * q.vector.w - (a * b).sum()))
    }

    public func act(_ v: SIMD3<Scalar>) -> SIMD3<Scalar> {
        let t = Self.cross(imaginary, v) * 2
        return v + t * vector.w + Self.cross(imaginary, t)
    }
}

extension PortableQuaternion where Scalar == Float {
    /// The turn a rotation matrix makes.
    public init(_ m: PortableMatrix) {
        let (a, b, c, _) = m.columns
        let trace = a.x + b.y + c.z
        let v: SIMD4<Float>
        if trace >= 0 {
            v = SIMD4(b.z - c.y, c.x - a.z, a.y - b.x, 1 + trace)
        } else if a.x >= b.y, a.x >= c.z {
            v = SIMD4(1 + a.x - b.y - c.z, a.y + b.x, c.x + a.z, b.z - c.y)
        } else if b.y >= c.z {
            v = SIMD4(a.y + b.x, 1 - a.x + b.y - c.z, b.z + c.y, c.x - a.z)
        } else {
            v = SIMD4(c.x + a.z, b.z + c.y, 1 - a.x - b.y + c.z, a.y - b.x)
        }
        vector = v / (v * v).sum().squareRoot()
    }

    /// Between two turns, the short way round.
    static func slerp(_ a: Self, _ b: Self, _ t: Float) -> Self {
        var cosine = (a.vector * b.vector).sum()
        let end = cosine < 0 ? -b.vector : b.vector
        cosine = abs(cosine)
        var from = 1 - t, to = t
        if cosine < 0.9999 {
            let angle = acos(Double(cosine)), sine = sin(angle)
            from = Float(sin(angle * Double(1 - t)) / sine)
            to = Float(sin(angle * Double(t)) / sine)
        }
        let v = a.vector * from + end * to
        return Self(vector: v / (v * v).sum().squareRoot())
    }
}

#if !canImport(simd)
public typealias simd_float4x4 = PortableMatrix
public typealias simd_quatf = PortableQuaternion<Float>
public typealias simd_quatd = PortableQuaternion<Double>

let matrix_identity_float4x4 = PortableMatrix(diagonal: SIMD4(repeating: 1))

func simd_slerp(_ a: simd_quatf, _ b: simd_quatf, _ t: Float) -> simd_quatf { .slerp(a, b, t) }

func simd_dot<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { (a * b).sum() }
func simd_length_squared<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { (a * a).sum() }
func simd_length<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { (a * a).sum().squareRoot() }
func simd_normalize<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { a / simd_length(a) }
func simd_reduce_min<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { a.min() }
func simd_reduce_max<V: SIMD>(_ a: V) -> V.Scalar where V.Scalar: FloatingPoint { a.max() }
func simd_min<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: FloatingPoint { pointwiseMin(a, b) }
func simd_max<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: FloatingPoint { pointwiseMax(a, b) }
func simd_clamp<V: SIMD>(_ a: V, _ low: V, _ high: V) -> V where V.Scalar: FloatingPoint { a.clamped(lowerBound: low, upperBound: high) }
func abs<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { a.replacing(with: -a, where: a .< 0) }
func floor<V: SIMD>(_ a: V) -> V where V.Scalar: FloatingPoint { a.rounded(.down) }

func simd_cross<S: FloatingPoint>(_ a: SIMD3<S>, _ b: SIMD3<S>) -> SIMD3<S> {
    let x = a.y * b.z - a.z * b.y
    let y = a.z * b.x - a.x * b.z
    let z = a.x * b.y - a.y * b.x
    return SIMD3(x, y, z)
}

/// The two Core Graphics values `SceneDrag` takes, which FoundationEssentials has not.
public struct CGPoint: Sendable, Equatable {
    public var x, y: Double
    public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }
}

public struct CGSize: Sendable, Equatable {
    public var width, height: Double
    public init(width: Double, height: Double) { (self.width, self.height) = (width, height) }
}
#endif
