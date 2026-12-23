#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel
#if canImport(simd)
import simd
#endif

/// A mesh's global rigid motion sampled by the file loader. Both the renderer
/// and hit testing evaluate the same pose. Progress runs from 0 to 1.
public struct SceneTrack: Sendable {
    private let frames: [simd_float4x4]

    public init(_ frames: [simd_float4x4]) {
        self.frames = frames
    }

    public func pose(_ object: SceneObject, rest: simd_float4x4) -> simd_float4x4 {
        guard frames.count > 1 else { return rest }
        func sample(_ key: String) -> simd_float4x4 {
            let position = object.number(key).clampedFinite(0...1) * Double(frames.count - 1)
            let index = min(position.rounded(.down).whole, frames.count - 2)
            return Self.mix(frames[index], frames[index+1], Float(position - Double(index)))
        }
        let first = sample("animationProgress")
        let blend = Float(object.number("animationBlend").clampedFinite(0...1))
        let pose = blend == 0 ? first : Self.mix(first, sample("animationSecond"), blend)
        let determinant = pose.determinant
        return determinant.isFinite && determinant != 0 && simd_reduce_max(abs(pose[3])) < 1e15 ? pose : rest
    }

    private static func mix(_ a: simd_float4x4, _ b: simd_float4x4, _ t: Float) -> simd_float4x4 {
        if t == 0 { return a }
        if t == 1 { return b }
        func split(_ m: simd_float4x4) -> (simd_quatf, SIMD3<Float>)? {
            let scale = SIMD3(simd_length(m[0]), simd_length(m[1]), simd_length(m[2]))
            guard simd_reduce_min(scale) > 0, m.determinant > 0 else { return nil }
            var rotation = matrix_identity_float4x4
            for i in 0..<3 { rotation[i] = m[i] / scale[i] }
            return (simd_quatf(rotation), scale)
        }
        guard let (r0,s0) = split(a), let (r1,s1) = split(b) else { return t < 0.5 ? a : b }
        let scale = s0 + (s1 - s0) * t
        var result = simd_float4x4(simd_slerp(r0, r1, t))
        for i in 0..<3 { result[i] *= scale[i] }
        result[3] = a[3] + (b[3] - a[3]) * t
        return result
    }
}
