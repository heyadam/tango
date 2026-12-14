import Metal

/// One optional shared timestamp buffer per instrumented scene. No counter
/// buffer is allocated by ordinary draws or command-buffer-only profiling.
final class GPUStageCounters {
    private let buffer: MTLCounterSampleBuffer
    private var labels: [String] = []
    private let origin: (cpu: UInt64, gpu: UInt64)

    init?(device: MTLDevice) {
        guard device.supportsCounterSampling(.atStageBoundary),
              let timestamps = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue })
        else { return nil }
        let descriptor = MTLCounterSampleBufferDescriptor()
        descriptor.counterSet = timestamps
        descriptor.storageMode = .shared
        descriptor.sampleCount = 32
        guard let buffer = try? device.makeCounterSampleBuffer(descriptor: descriptor) else { return nil }
        self.buffer = buffer
        origin = device.sampleTimestamps()
    }

    /// Keep pass boundaries intact. On tile GPUs vertex work can start
    /// before the preceding fragment pass has completed.
    func attach(_ pass: MTLRenderPassDescriptor, name: String) {
        let start = 2 * labels.count
        guard start + 2 <= buffer.sampleCount, let attachment = pass.sampleBufferAttachments[0] else { return }
        attachment.sampleBuffer = buffer
        attachment.startOfVertexSampleIndex = start
        attachment.endOfFragmentSampleIndex = start + 1
        labels.append(name)
    }

    func makeReprojectionEncoder(_ command: MTLCommandBuffer) -> MTLComputeCommandEncoder? {
        let pass = MTLComputePassDescriptor()
        let start = 2 * labels.count
        if start + 2 <= buffer.sampleCount, let attachment = pass.sampleBufferAttachments[0] {
            attachment.sampleBuffer = buffer
            attachment.startOfEncoderSampleIndex = start
            attachment.endOfEncoderSampleIndex = start + 1
            labels.append("Reprojection")
        }
        return command.makeComputeCommandEncoder(descriptor: pass)
    }

    /// Resolve only after command completion. Counter timestamps are in
    /// the GPU clock domain. Calibrate to the CPU nanosecond clock using
    /// paired samples instead of assuming a raw hardware tick frequency.
    func resolve() -> [GPUTiming.Pass] {
        let finish = buffer.device.sampleTimestamps()
        let count = labels.count * 2
        guard count > 0, finish.cpu > origin.cpu, finish.gpu > origin.gpu,
              let data = try? buffer.resolveCounterRange(0..<count),
              data.count == count * MemoryLayout<MTLCounterResultTimestamp>.stride else { return [] }
        let secondsPerTick = Double(finish.cpu - origin.cpu) / Double(finish.gpu - origin.gpu) * 1e-9
        return data.withUnsafeBytes { bytes in
            let times = bytes.bindMemory(to: MTLCounterResultTimestamp.self)
            // Group consecutive bloom passes as one elapsed interval from
            // first vertex to final fragment, including dependencies and gaps.
            var result = [GPUTiming.Pass]()
            var first = 0
            while first < labels.count {
                var last = first
                while last + 1 < labels.count, labels[last + 1] == labels[first] { last += 1 }
                let begin = times[first * 2].timestamp, end = times[last * 2 + 1].timestamp
                let valid = begin > 0 && end > begin && end != MTLCounterErrorValue
                result.append(.init(name: labels[first], start: Double(begin) * secondsPerTick,
                                    end: valid ? Double(end) * secondsPerTick : 0))
                first = last + 1
            }
            return result
        }
    }
}
