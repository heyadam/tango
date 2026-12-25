import PaperModel

/// Top row first. Match the shader's linear, clamp-to-edge sampler, including
/// its half-texel offset. The host supplies only the red channel.
public struct SceneHeightField: Sendable {
    let width: Int
    let height: Int
    let samples: [UInt8]

    public init?(width: Int, height: Int, samples: [UInt8]) {
        guard width > 0, height > 0, width <= Int.max / height, samples.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.samples = samples
    }

    func sample(_ u: Double, _ v: Double) -> Float {
        let x = (u * Double(width) - 0.5).clampedFinite(0...Double(width - 1))
        let y = (v * Double(height) - 0.5).clampedFinite(0...Double(height - 1))
        let i = x.rounded(.down).whole, j = y.rounded(.down).whole
        func row(_ r: Int) -> Double {
            let a = Double(samples[r * width + i]), b = Double(samples[r * width + min(i+1, width-1)])
            return a + (b-a) * (x - Double(i))
        }
        let a = row(j), b = row(min(j+1, height-1))
        return Float((a + (b-a) * (y - Double(j))) / 255)
    }
}
