import AVFoundation
import Foundation
import Testing
import PaperEngine
import PaperHost
@testable import PaperEditor

@Suite struct VoiceInputTests {
    /// Feed a synthetic stereo microphone. No device permission, system sound or model required.
    @Test func overlappingTakesOnlyWriteWhileHeld() throws {
        let sink = VoiceInput.Sink()
        let rate = 48_000.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let audio = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        audio.frameLength = 4800
        for i in 0..<4800 {
            audio.floatChannelData![0][i] = Float(0.5 * sin(Double(i) * 2 * .pi * 750 / rate))
            audio.floatChannelData![1][i] = 0
        }
        let buffer = AVReadOnlyAudioPCMBuffer(copying: audio)
        let a = UUID(), b = UUID()
        let first = try VoiceInput.Take(rate: rate)
        sink.add(a, first)
        #expect(sink.accept(buffer, time: AVAudioTime(hostTime: first.start - 1)).isEmpty)
        func push() -> Set<UUID> { Set(sink.accept(buffer, time: AVAudioTime(hostTime: mach_absolute_time()))) }
        #expect(push() == [a])
        let second = try VoiceInput.Take(rate: rate)
        sink.add(b, second)
        #expect(push() == [a, b])
        #expect(push() == [a, b])
        sink.finish(a)
        #expect(push() == [b])
        #expect(push() == [b])
        sink.finish(b)
        #expect(push().isEmpty)
        #expect(!first.failed && !second.failed)
        #expect(abs(first.duration - 0.3) < 0.001 && abs(second.duration - 0.4) < 0.001)
        let file = try AVAudioFile(forReading: first.url)
        let decoded = try file.read(frameCount: 4800)
        #expect(file.processingFormat.channelCount == 1)
        #expect(AudioAnalyzer().analyze(decoded).mid > 0.5)
        first.deleteRecording()
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
    }
}
