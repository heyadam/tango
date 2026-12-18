import AVFoundation
import Foundation
import PaperEngine
import PaperHost
import Synchronization

/// A single input tap per Viewer. A continuous Microphone patch and held
/// Transcribe patches share samples but only an authorized take writes a file.
final class VoiceInput {
    private var engine: AVAudioEngine?
    private var monitor: ((AudioReading) -> Void)?
    private var listeners: [UUID: (AudioReading) -> Void] = [:]
    private let sink = Sink()

    func monitor(_ report: @escaping (AudioReading) -> Void) throws {
        _ = try start()
        monitor = report
    }

    func stopMonitoring() {
        monitor = nil
        stopIfIdle()
    }

    func record(_ id: UUID, report: @escaping (AudioReading) -> Void) throws -> Take {
        let format = try start()
        do {
            let take = try Take(rate: format.sampleRate)
            listeners[id] = report
            sink.add(id, take)
            return take
        } catch {
            stopIfIdle()
            throw error
        }
    }

    func finish(_ id: UUID) {
        listeners[id] = nil
        sink.finish(id)
        stopIfIdle()
    }

    private func start() throws -> AVAudioFormat {
        if let engine { return engine.inputNode.outputFormat(forBus: 0) }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
            throw CocoaError(.featureUnsupported)
        }
        let analyzer = AudioAnalyzer()
        try input.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak engine, sink] buffer, time in
            let ids = sink.accept(buffer, time: time)
            let reading = analyzer.analyze(buffer)
            Task { @MainActor in
                guard let self, let engine, self.engine === engine else { return }
                self.monitor?(reading)
                for id in ids { self.listeners[id]?(reading) }
            }
        }
        do { try engine.start() }
        catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        return format
    }

    private func stopIfIdle() {
        guard monitor == nil, listeners.isEmpty else { return }
        stop()
    }

    private func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    isolated deinit { stop() }

    /// The lock orders registration, submitting a buffer and removal. Disk
    /// writes run on a serial queue, never on the tap or the main actor.
    nonisolated final class Sink: Sendable {
        private let takes = Mutex<[UUID: Take]>([:])
        private let writer = DispatchQueue(label: "tango.transcribe")
        func add(_ id: UUID, _ take: Take) { takes.withLock { $0[id] = take } }

        func accept(_ buffer: AVReadOnlyAudioPCMBuffer, time: AVAudioTime) -> [UUID] {
            takes.withLock { takes in
                guard !takes.isEmpty else { return [] }
                // A tap already listening for a meter can deliver a buffer that
                // started before Record. Never include those earlier samples.
                let active = takes.filter { time.isHostTimeValid && time.hostTime >= $0.value.start }
                guard !active.isEmpty else { return [] }
                writer.async {
                    for take in active.values { take.append(buffer) }
                }
                return Array(active.keys)
            }
        }

        func finish(_ id: UUID) {
            guard let take = takes.withLock({ $0.removeValue(forKey: id) }) else { return }
            writer.sync { take.close() }
        }
    }

    /// Only Sink's writer uses the encoder. Read the result after finish().
    nonisolated final class Take: Sendable {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("transcribe-\(UUID()).m4a")
        let start = mach_absolute_time()
        private let file: AVAudioFile
        private let failure = Mutex(false)
        var failed: Bool { failure.withLock { $0 } }
        // The AAC encoder can buffer frames before close. Count the input instead.
        private let frames = Mutex<Int64>(0)
        var duration: Double { Double(frames.withLock { $0 }) / file.processingFormat.sampleRate }

        init(rate: Double) throws {
            file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
        }

        fileprivate func append(_ buffer: AVReadOnlyAudioPCMBuffer) {
            guard !failed else { return }
            do {
                if buffer.format == file.processingFormat {
                    try file.write(from: buffer)
                } else {
                    let count = AVAudioFrameCount(buffer.frameLength)
                    guard buffer.format.sampleRate == file.processingFormat.sampleRate,
                          let mono = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
                          let channel = mono.floatChannelData?[0], case let .float(samples) = buffer.channelData(0)
                    else { throw CocoaError(.fileWriteUnknown) }
                    mono.frameLength = count
                    for i in 0..<buffer.frameLength { channel[i] = samples[i * buffer.stride] }
                    try file.write(from: mono)
                }
                frames.withLock { $0 += Int64(buffer.frameLength) }
            } catch { failure.withLock { $0 = true } }
        }

        fileprivate func close() { file.close() }
        func deleteRecording() { try? FileManager.default.removeItem(at: url) }
        deinit { deleteRecording() }
    }
}
