import PaperModel

/// The host supplies a monotonic clock in seconds. Measurements never feed back into evaluation.
public final class PatchProfiler {
    public struct Sample {
        public let kind: String
        public fileprivate(set) var frames = 0
        public fileprivate(set) var evaluations = 0
        public fileprivate(set) var totalMilliseconds = 0.0
        public fileprivate(set) var peakMilliseconds = 0.0
        public fileprivate(set) var maxRows = 0
        public fileprivate(set) var activeFrames = 0
        public var averageMilliseconds: Double { totalMilliseconds / Double(max(1, frames)) }
    }

    public private(set) var samples: [NodeID: Sample] = [:]
    let now: () -> Double

    public init(now: @escaping () -> Double) { self.now = now }

    public func reset() { samples.removeAll(keepingCapacity: true) }

    func record(_ id: NodeID, kind: String, since start: Double, evaluated: Bool, rows: Int, active: Bool) {
        let elapsed = max(0, (now() - start) * 1000)
        var sample = samples[id] ?? Sample(kind: kind)
        sample.frames += 1
        if evaluated { sample.evaluations += 1 }
        if active { sample.activeFrames += 1 }
        sample.totalMilliseconds += elapsed
        sample.peakMilliseconds = max(elapsed, sample.peakMilliseconds)
        sample.maxRows = max(rows, sample.maxRows)
        samples[id] = sample
    }
}
