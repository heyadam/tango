import Metal
import PaperEngine
import PaperModel
import simd

/// A separate source from any visible bulb. Matches LocalLight in SceneLights.h.
struct SceneLight {
    static let limit = 12
    var position: SIMD4<Float> = .zero  // xyz, inverse squared range
    var radiance: SIMD4<Float> = .zero  // linear RGB, scattering
    var axis: SIMD4<Float> = .zero      // direction, cosine of half angle

    var shadow: SIMD4<Float> = .zero

    private init() {}

    init?(_ object: SceneObject, parent: simd_float4x4 = matrix_identity_float4x4) {
        shadow.x = object.value("castsShadow").boolValue ? 1 : 0
        shadow.y = SceneRendering.clamp(object.number("lightRadius"), 0, 100)
        let power = SceneRendering.clamp(object.number("intensity"), 0, 10000)
        let range = SceneRendering.clamp(object.number("range"), 0, 1000)
        guard power > 0, range > 0.001 else { return nil }
        func coordinate(_ key: String) -> Float { SceneRendering.clamp(object.number(key), -1e6, 1e6) }
        position = parent * SIMD4(coordinate("x"), coordinate("y"), coordinate("z"), 1)
        position.w = 1 / (range * range)
        let rgb = SceneRendering.linear(object.value("color").colorValue)
        radiance = SIMD4(rgb * power, SceneRendering.clamp(object.number("haze"), 0, 10))
        let direction = SceneMath.direction(yaw: object.number("aimYaw"), pitch: object.number("aimPitch"))
        let angle = SceneRendering.clamp(object.number("beamAngle"), 1, 360)
        axis = simd_normalize(parent * SIMD4(direction, 0))
        axis.w = angle == 360 ? -2 : cos(angle * .pi / 360)
    }

    static func bind(_ lights: [SceneLight], to encoder: MTLRenderCommandEncoder) {
        // Metal requires a binding even for an empty loop.
        if lights.isEmpty {
            var empty = SceneLight()
            encoder.setFragmentBytes(&empty, length: MemoryLayout.size(ofValue: empty), index: 6)
        } else {
            lights.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 6) }
        }
    }
}
