import Foundation
import Testing
import PaperEngine
@testable import PaperHost

@Suite struct AudioAnalyzerTests {
    @Test func measuredBandsFollowTheSourceRateAndFrequency() {
        let analyzer = AudioAnalyzer()
        for rate in [22_050.0, 48_000.0] {
            for (band, hz) in [140.0, 1050, 5100].enumerated() {
                let samples = (0..<1024).map { Float(0.5 * sin(2 * Double.pi * hz * Double($0) / rate)) }
                let reading = analyzer.analyze(samples, sampleRate: rate)
                let bands = [reading.low, reading.mid, reading.high]
                #expect(bands[band] > 0.76 && bands[band] == bands.max())
                #expect(abs(reading.frequency - hz) < rate / 1024)
                #expect(abs(reading.level - 0.82) < 0.01)
                #expect(abs(reading.peak - 0.88) < 0.01)
                #expect(reading.waveform.count == 32)
            }
        }
    }

    @Test func waveformPreservesTransientSignAndRejectsBadValues() {
        let analyzer = AudioAnalyzer()
        var samples = [Float](repeating: 0, count: 4096)
        let quiet = analyzer.analyze(samples, sampleRate: 48_000)
        #expect(quiet.frequency == 0 && quiet.level == 0 && quiet.peak == 0)
        samples[12] = -0.8
        samples[13] = 0.5
        samples[4095] = 0.7
        let reading = analyzer.analyze(samples, sampleRate: 48_000)
        #expect((reading.waveform.first ?? 0) < -0.79 && (reading.waveform.last ?? 0) > 0.69)
        #expect(reading.peak > reading.level)
        #expect(analyzer.analyze([], sampleRate: 0) == AudioReading())
        #expect(analyzer.analyze([.nan, .infinity], sampleRate: .nan) == AudioReading())
    }
}
