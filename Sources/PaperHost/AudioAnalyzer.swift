import Accelerate
import AVFAudio
import Foundation
import PaperEngine
import Synchronization

/// One analyzer per tap. A fixed transform bounds cost regardless of the device's
/// buffer size. The graph only sees a small summary, never the sample buffer.
nonisolated public final class AudioAnalyzer: Sendable {
    private static let count = 1024
    private let transform = Mutex(try? vDSP.DiscreteFourierTransform(
        count: count, direction: .forward, transformType: .complexComplex, ofType: Float.self))
    private let zeros = [Float](repeating: 0, count: count)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                     count: count, isHalfWindow: false)

    public init() {}

    public func analyze(_ buffer: AVReadOnlyAudioPCMBuffer) -> AudioReading {
        guard buffer.frameLength > 0, buffer.format.channelCount > 0 else { return AudioReading() }
        let count = buffer.frameLength, stride = buffer.stride
        var samples = [Float](repeating: 0, count: count)
        switch buffer.channelData(0) {
        case let .float(data):
            for i in samples.indices { samples[i] = data[i * stride] }
        case let .int16(data):
            for i in samples.indices { samples[i] = Float(data[i * stride]) / 32768 }
        case let .int32(data):
            for i in samples.indices { samples[i] = Float(data[i * stride]) / 2147483648 }
        @unknown default: return AudioReading()
        }
        return analyze(samples, sampleRate: buffer.format.sampleRate)
    }

    /// RMS and peak span the full interval. Each waveform bucket keeps the signed
    /// sample of greatest magnitude so even a short click is visible.
    func analyze(_ samples: [Float], sampleRate: Double) -> AudioReading {
        guard !samples.isEmpty, sampleRate.isFinite, sampleRate > 0 else { return AudioReading() }
        var wave = [Double](repeating: 0, count: AudioReading.points)
        var sum = 0.0, peak = 0.0
        var input = zeros
        let n = Self.count, offset = max(0, samples.count - n)
        for i in samples.indices {
            let sample = Double(samples[i]).clampedFinite(-1...1)
            let bucket = i * wave.count / samples.count
            if abs(sample) > abs(wave[bucket]) { wave[bucket] = sample }
            sum += sample * sample
            peak = max(peak, abs(sample))
            if i >= offset { input[i - offset] = Float(sample) }
        }
        func level(_ amplitude: Double) -> Double { (1 + 0.4 * log10(max(amplitude, 0.00001))).clampedFinite(0...1) }
        let rms = level(sqrt(sum / Double(samples.count)))
        var low = 0.0, mid = 0.0, high = 0.0, strongest = 0.0, frequency = 0.0
        // Hann window and one-sided power, corrected for the window's 3/8 mean square.
        if rms > 0, let (real, imag) = transform.withLock({ $0?.transform(real: vDSP.multiply(input, window), imaginary: zeros) }) {
            for bin in 1..<(n / 2) {
                let hz = Double(bin) * sampleRate / Double(n)
                guard hz >= 40, hz <= 20_000 else { continue }
                let power = Double(real[bin] * real[bin] + imag[bin] * imag[bin])
                if power > strongest { frequency = hz; strongest = power }
                if hz < 250 { low += power }
                else if hz < 2_000 { mid += power }
                else { high += power }
            }
        }
        let scale = 16.0 / (3 * Double(n * n))
        return AudioReading(level: rms, peak: level(peak), low: level(sqrt(low * scale)),
                            mid: level(sqrt(mid * scale)), high: level(sqrt(high * scale)),
                            frequency: frequency, waveform: wave)
    }
}
