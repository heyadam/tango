import AVFoundation
import Foundation
import Testing
import PaperEngine
import PaperHost
@testable import PaperEditor

@Suite struct VoiceInputTests {
    private final class Input: VoiceInput.Source {
        var isRunning = false
        var starts = 0
        var interrupted: (@MainActor () -> Void)?
        func start(sink: VoiceInput.Sink, report: @escaping @MainActor (AudioReading, [UUID]) -> Void,
                   interrupted: @escaping @MainActor () -> Void) throws -> Double {
            self.interrupted = interrupted
            starts += 1
            isRunning = true
            return 48_000
        }
        func stop() {
            interrupted = nil
            isRunning = false
        }
    }

    @Test func routeChangeEndsEveryTakeAndTheNextRecordingStartsFresh() throws {
        let source = Input()
        let input = VoiceInput(source: source)
        var cancelled = Set<UUID>()
        var monitorStopped = false
        input.onInterrupted = { cancelled.insert($0) }
        input.onMonitorInterrupted = { monitorStopped = true }
        try input.monitor { _ in }
        let a = UUID(), b = UUID()
        let first = try input.record(a) { _ in }
        let second = try input.record(b) { _ in }
        #expect(source.starts == 1)
        source.interrupted?()
        #expect(monitorStopped && !source.isRunning)
        #expect(cancelled == [a, b])
        #expect(first.duration == 0 && second.duration == 0)

        let c = UUID()
        let third = try input.record(c) { _ in }
        #expect(source.starts == 2)
        source.isRunning = false
        try input.monitor { _ in }
        #expect(source.starts == 3 && cancelled.contains(c))
        #expect(!third.failed)
        input.stopMonitoring()
        #expect(!source.isRunning)
    }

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
