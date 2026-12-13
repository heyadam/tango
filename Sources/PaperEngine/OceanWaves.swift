// Built with simd, which WebAssembly has not: on a shared page Ocean Sample leaves its
// point where it is (`StandardPatches`), and Share says so.
#if canImport(simd)
import Foundation
import PaperModel
import simd

/// Shared by the Ocean Sample patch and the water renderer. One unit is a meter.
public struct OceanWaves: Sendable {
    // Wavelength and amplitude relative to the dominant swell, angular spread in
    // degrees, initial phase. Shorter cross seas break up the long ridges.
    private static let spectrum: [SIMD4<Float>] = [
        [1, 0.31, 0, 0], [0.77, 0.17, 26, 0.4], [1.47, 0.15, -32, 1.2],
        [0.53, 0.09, -13, 1.5], [0.396, 0.051, 52, -1.2], [0.31, 0.042, -54, 3.4],
        [0.23, 0.025, 11, -0.6], [0.168, 0.018, 38, 2.4], [0.132, 0.014, -31, 0.8],
        [0.099, 0.009, -8, 2.9], [0.076, 0.007, 62, 4.2], [0.065, 0.006, -64, 1.8],
        [0.052, 0.004, 16, 0.3], [0.039, 0.003, -17, 3.1], [0.031, 0.002, 74, 5.5],
    ]

    public let length, height, chop, time: Float
    public let direction: SIMD2<Float>
    /// XY is the wave vector, Z the amplitude, W the phase at this time.
    public let waves: [SIMD4<Float>]

    public init(time seconds: Double, height amplitude: Double, scaleY: Float = 1,
                wavelength: Double, direction degrees: Double, choppiness: Double, seed index: Double) {
        let length = Float(wavelength.clampedFinite(0.01...1000))
        let height = min(Float(amplitude.clampedFinite(0...1000)) * scaleY, length * 0.24)
        let yaw = SceneMath.finite(degrees) * .pi / 180
        let time = seconds.clampedFinite(-1e6...1e6)
        let seed = index.whole & 0xffff
        self.length = length
        self.height = height
        self.time = Float(time)
        direction = SIMD2(sin(yaw), cos(yaw))
        chop = Float(choppiness.clampedFinite(0...1.5))
        waves = Self.spectrum.map { band in
            let angle = yaw + band.z * .pi / 180
            let k = 2 * Float.pi / (length * band.x)
            // Deep-water dispersion: omega squared = g k. Evaluate long clocks
            // in double precision before passing a small angle to the shader.
            let phase = Double(band.w) + Double(seed) * Double(band.x) - time * sqrt(9.81 * Double(k))
            return SIMD4(sin(angle) * k, cos(angle) * k, height * band.y, Float(phase.truncatingRemainder(dividingBy: 2 * .pi)))
        }
    }

    /// A material point moves horizontally too. Match ocean_swell in Ocean.metal.
    public func position(x: Double, z: Double) -> SIMD3<Float> {
        let p = SIMD2(SceneMath.finite(x), SceneMath.finite(z))
        var place = SIMD3(p.x, 0, p.y)
        for (i, wave) in waves.enumerated() {
            let k = SIMD2(wave.x, wave.y)
            let angle = simd_dot(k, p) + wave.w
            let offset = simd_normalize(k) * (chop * (i < 6 ? 1 : 0.42) * wave.z * sin(angle))
            place += SIMD3(-offset.x, wave.z * cos(angle), -offset.y)
        }
        return place
    }
}
#endif
