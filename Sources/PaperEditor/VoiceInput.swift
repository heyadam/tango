import AVFoundation
import Foundation
import PaperEngine
import PaperHost
import PaperModel
import Synchronization

/// A single input tap per Viewer. A continuous Microphone patch and held
/// Transcribe patches share samples but only an authorized take writes a file.
final class VoiceInput {
    private let source: Source
    private var rate: Double?
    var onInterrupted: ((UUID) -> Void)?
    var onMonitorInterrupted: (() -> Void)?

    init(source: Source = Microphone()) { self.source = source }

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
        let rate = try start()
        do {
            let take = try Take(rate: rate)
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

    private func start() throws -> Double {
        if let rate {
            if source.isRunning { return rate }
            interrupted()
        }
        let rate = try source.start(sink: sink, report: { [weak self] reading, ids in
            guard let self else { return }
            self.monitor?(reading)
            for id in ids { self.listeners[id]?(reading) }
        }, interrupted: { [weak self] in self?.interrupted() })
        self.rate = rate
        return rate
    }

    private func interrupted() {
        let monitoring = monitor != nil
        monitor = nil
        let ids = Array(listeners.keys)
        listeners.removeAll()
        stop()
        for id in ids {
            sink.finish(id)
            onInterrupted?(id)
        }
        if monitoring { onMonitorInterrupted?() }
    }

    protocol Source: AnyObject {
        var isRunning: Bool { get }
        func start(sink: Sink, report: @escaping @MainActor (AudioReading, [UUID]) -> Void,
                   interrupted: @escaping @MainActor () -> Void) throws -> Double
        func stop()
    }

    private final class Microphone: Source {
        private var engine: AVAudioEngine?
        private var observation: (any NSObjectProtocol)?
        var isRunning: Bool { engine?.isRunning == true }

        func start(sink: Sink, report: @escaping @MainActor (AudioReading, [UUID]) -> Void,
                   interrupted: @escaping @MainActor () -> Void) throws -> Double {
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
                throw CocoaError(.featureUnsupported)
            }
            let analyzer = AudioAnalyzer()
            try input.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak engine] buffer, time in
                let ids = sink.accept(buffer, time: time)
                let reading = analyzer.analyze(buffer)
                Task { @MainActor in
                    guard let self, let engine, self.engine === engine else { return }
                    report(reading, ids)
                }
            }
            self.engine = engine
            observation = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                                  object: engine, queue: nil) { [weak self, weak engine] _ in
                Task { @MainActor in
                    guard let self, let engine, self.engine === engine else { return }
                    interrupted()
                }
            }
            do { try engine.start() }
            catch {
                stop()
                throw error
            }
            return format.sampleRate
        }

        func stop() {
            if let observation { NotificationCenter.default.removeObserver(observation) }
            observation = nil
            engine?.inputNode.removeTap(onBus: 0)
            engine?.stop()
            engine = nil
        }
    }

    private func stopIfIdle() {
        guard monitor == nil, listeners.isEmpty else { return }
        stop()
    }

    private func stop() {
        rate = nil
        source.stop()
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
                let pending = takes
                let hostTime = time.isHostTimeValid ? time.hostTime : nil
                writer.async {
                    for take in pending.values { take.append(buffer, hostTime: hostTime) }
                }
                // The shared reading covers the whole buffer. Only send it to takes
                // that were already recording when the first sample arrived.
                guard let hostTime else { return [] }
                return pending.compactMap { hostTime >= $0.value.start ? $0.key : nil }
            }
        }

        func finish(_ id: UUID) {
            guard let take = takes.withLock({ $0.removeValue(forKey: id) }) else { return }
            // The caller reads or deletes the file immediately on return. Wait for
            // queued writes and the AAC encoder’s final frames before handing it back.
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

        fileprivate func append(_ buffer: AVReadOnlyAudioPCMBuffer, hostTime: UInt64?) {
            guard !failed else { return }
            do {
                // Without a timestamp we cannot safely distinguish pre-Record audio.
                guard let hostTime else { throw CocoaError(.fileWriteUnknown) }
                let delay = start > hostTime ? AVAudioTime.seconds(forHostTime: start - hostTime) : 0
                let offset = (delay * buffer.format.sampleRate).rounded(.up).whole
                guard offset < buffer.frameLength else { return }
                let remaining = buffer.frameLength - offset
                if offset == 0, buffer.format == file.processingFormat {
                    try file.write(from: buffer)
                } else {
                    let count = AVAudioFrameCount(remaining)
                    guard buffer.format.sampleRate == file.processingFormat.sampleRate,
                          let mono = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
                          let channel = mono.floatChannelData?[0], case let .float(samples) = buffer.channelData(0)
                    else { throw CocoaError(.fileWriteUnknown) }
                    mono.frameLength = count
                    for i in 0..<remaining { channel[i] = samples[(offset + i) * buffer.stride] }
                    try file.write(from: mono)
                }
                frames.withLock { $0 += Int64(remaining) }
            } catch { failure.withLock { $0 = true } }
        }

        fileprivate func close() { file.close() }
        func deleteRecording() { try? FileManager.default.removeItem(at: url) }
        deinit { deleteRecording() }
    }
}
