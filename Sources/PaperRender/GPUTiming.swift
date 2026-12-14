import Foundation
import Metal

/// Command buffer execution times for one sampled frame, excluding CPU work,
/// Core Animation's own buffers and the Viewer hardware frame.
public struct GPUTiming: Sendable {
    public struct Pass: Sendable {
        public let name: String
        let start: Double
        let end: Double
        public var milliseconds: Double? { end > start && start > 0 ? (end - start) * 1000 : nil }
    }

    /// Geometry in the main color pass, plus the size of its render targets.
    public struct Scene: Sendable {
        public let draws, triangles, width, height, targetBytes: Int
        /// Directional depth pass only. Both are zero when the map was reused.
        public let shadowDraws, shadowCasters: Int
    }

    public let scenes: [Scene]
    public let passes: [Pass]

    init(scenes: [Scene] = [], passes: [Pass]) {
        self.scenes = scenes
        self.passes = passes
    }
    public var total: Double? {
        guard !passes.isEmpty, passes.allSatisfy({ $0.milliseconds != nil }) else { return nil }
        // Command buffers may overlap. Count each interval only once.
        var end = 0.0, seconds = 0.0
        for pass in passes.sorted(by: { $0.start < $1.start }) {
            seconds += max(0, pass.end - max(end, pass.start))
            end = max(end, pass.end)
        }
        return seconds * 1000
    }
}

/// No wait or extra command buffer. Completions return to the main actor only
/// after the render call has registered every pass in this sample.
final class GPUTimingSample {
    var scenes: [GPUTiming.Scene] = []
    private var passes: [GPUTiming.Pass] = []
    private var pending = 0
    private let report: (GPUTiming) -> Void

    init(report: @escaping (GPUTiming) -> Void) { self.report = report }

    func track(_ buffer: MTLCommandBuffer, name: String) {
        pending += 1
        buffer.addCompletedHandler { [self] finished in
            let start = finished.gpuStartTime, end = finished.gpuEndTime
            let completed = finished.status == .completed
            Task { @MainActor in
                passes.append(.init(name: name, start: start, end: completed ? end : 0))
                pending -= 1
                finishIfReady()
            }
        }
    }

    func finishIfReady() {
        if pending == 0 { report(GPUTiming(scenes: scenes, passes: passes)) }
    }
}
