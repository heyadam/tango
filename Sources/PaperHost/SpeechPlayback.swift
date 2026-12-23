import AVFoundation
import Foundation
import PaperEngine

/// One playback per Speak request. Both downloaded speech and system voices
/// pass through the same tap. Synthesis can run well ahead of the playhead.
public final class SpeechPlayback {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var synthesizer: AVSpeechSynthesizer?
    private var source: AVAudioFile?
    private var stopped = false
    private var tapped = false
    private var queued = 0
    private var ended = false
    private var observation: (any NSObjectProtocol)?
    private let report: (AIUpdate) -> Void

    public init(report: @escaping (AIUpdate) -> Void) { self.report = report }

    isolated deinit { stop() }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        if let observation { NotificationCenter.default.removeObserver(observation) }
        synthesizer?.stopSpeaking(at: .immediate)
        if tapped { player.removeTap(onBus: 0) }
        if player.engine != nil { player.stop() }
        engine.stop()
        source = nil
    }

    private func finish(_ update: AIUpdate) {
        guard !stopped else { return }
        stop()
        report(update)
    }

    /// Use the player's output so a second voice or music on the device never
    /// contributes to this request. Suppress late reads after stop or replacement.
    private func prepare(_ format: AVAudioFormat) throws {
        guard format.channelCount > 0, format.sampleRate > 0,
              let output = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: format.channelCount)
        else { throw CocoaError(.fileReadCorruptFile) }
        engine.attach(player)
        try engine.connectNode(player, to: engine.mainMixerNode, format: output)
        let analyzer = AudioAnalyzer()
        try player.installAudioTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            let reading = analyzer.analyze(buffer)
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.report(.audio(reading))
            }
        }
        tapped = true
        try engine.start()
        observation = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                              object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finish(.failed("The audio output changed. Try speaking again.")) }
        }
    }

    public func play(_ data: Data) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try data.write(to: url)
            let file = try AVAudioFile(forReading: url)
            guard file.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
            source = file
            try prepare(file.processingFormat)
            player.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.finish(.playing(false)) }
            }
            try player.playAudio()
            report(.playing(true))
        } catch {
            finish(.failed("The speech that came back could not be played."))
        }
    }

    func speak(_ utterance: AVSpeechUtterance) {
        let voice = AVSpeechSynthesizer()
        synthesizer = voice
        voice.write(utterance, toBufferCallback: Self.receiver { [weak self] buffer in
            self?.enqueue(buffer)
        })
    }

    /// The synthesizer owns its buffers. Copy before returning and preserve
    /// callback order, including the empty buffer that marks the end of speech.
    private nonisolated static func receiver(
        _ accept: @escaping @MainActor @Sendable (AVReadOnlyAudioPCMBuffer?) -> Void
    ) -> AVSpeechSynthesizer.BufferCallback {
        { audio in
            let copy = (audio as? AVAudioPCMBuffer).flatMap { $0.frameLength > 0 ? AVReadOnlyAudioPCMBuffer(copying: $0) : nil }
            DispatchQueue.main.async { accept(copy) }
        }
    }

    private func enqueue(_ buffer: AVReadOnlyAudioPCMBuffer?) {
        guard !stopped, !ended else { return }
        guard let buffer else {
            ended = true
            if queued == 0 { finish(tapped ? .playing(false) : .failed("The system voice produced no audio.")) }
            return
        }
        let first = !tapped
        if first {
            do { try prepare(buffer.format) }
            catch { return finish(.failed("The system voice could not start playback.")) }
        }
        guard buffer.format.channelCount == player.outputFormat(forBus: 0).channelCount,
              buffer.format.sampleRate == player.outputFormat(forBus: 0).sampleRate else {
            return finish(.failed("The system voice changed audio format."))
        }
        queued += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.queued -= 1
                if self.ended && self.queued == 0 { self.finish(.playing(false)) }
            }
        }
        if first {
            do { try player.playAudio() }
            catch { return finish(.failed("The system voice could not start playback.")) }
            report(.playing(true))
        }
    }
}
