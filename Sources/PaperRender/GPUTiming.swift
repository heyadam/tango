import Foundation
import Metal

/// Command buffer execution times for one sampled frame, excluding CPU work,
/// Core Animation's own buffers and the Viewer hardware frame.
public struct GPUTiming: Sendable {
    public struct Pass: Sendable {
        public let name: String
        let start: Double
        let end: Double
        public let failed: Bool

        init(name: String, start: Double, end: Double, failed: Bool = false) {
            self.name = name
            self.start = start
            self.end = end
            self.failed = failed
        }

        public var milliseconds: Double? {
            !failed && end.isFinite && end > start && start > 0 ? (end - start) * 1000 : nil
        }
    }

    /// Geometry in the main color pass, plus the size of its render targets.
    public struct Scene: Sendable, Codable {
        public let draws, triangles, width, height, targetBytes: Int
        /// Directional depth pass only. Both are zero when the map was reused.
        public let shadowDraws, shadowCasters: Int
        public let name, shadowStatus: String
        public let outputWidth, outputHeight, sampleCount: Int
        public let requestedQuality, effectiveQuality, requestedTemporal, effectiveTemporal: String
        public let fallbackReason: String?
    }

    public let frameID: UInt64
    public let scenes: [Scene]
    public let passes: [Pass]
    /// Measured subintervals of the scene command buffers. They can overlap
    /// and exclude private encoders such as the internals of MetalFX.
    public let stages: [Pass]
    public let counterStatus: String
    public let cachedScenes, skippedScenes, failedScenes: Int
    public var completed: Int { passes.count { !$0.failed } }
    public var missingTimestamps: Int { passes.count { !$0.failed && $0.milliseconds == nil } }
    public var failures: Int { failedScenes + passes.count { $0.failed } }

    init(frameID: UInt64 = 0, scenes: [Scene] = [], passes: [Pass], stages: [Pass] = [],
         counterStatus: String = "off", cachedScenes: Int = 0, skippedScenes: Int = 0, failedScenes: Int = 0) {
        self.frameID = frameID
        self.scenes = scenes
        self.passes = passes
        self.stages = stages
        self.counterStatus = counterStatus
        self.cachedScenes = cachedScenes
        self.skippedScenes = skippedScenes
        self.failedScenes = failedScenes
    }
    public var total: Double? {
        guard failedScenes == 0, skippedScenes == 0, !passes.isEmpty, passes.allSatisfy({ $0.milliseconds != nil }) else { return nil }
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
    var cachedScenes = 0
    var skippedScenes = 0
    var failedScenes = 0
    var requestedQuality: String?
    private let frameID: UInt64
    private let measureStages: Bool
    private var stages: [GPUTiming.Pass] = []
    private var incomplete = false
    private var passes: [GPUTiming.Pass] = []
    private var pending = 0
    private let report: (GPUTiming) -> Void

    init(frameID: UInt64 = 0, measureStages: Bool = false, report: @escaping (GPUTiming) -> Void) {
        self.frameID = frameID
        self.measureStages = measureStages
        self.report = report
    }

    func counters(on device: MTLDevice) -> GPUStageCounters? {
        guard measureStages else { return nil }
        guard let counters = GPUStageCounters(device: device) else { incomplete = true; return nil }
        return counters
    }

    func track(_ buffer: MTLCommandBuffer, name: String, counters: GPUStageCounters? = nil) {
        pending += 1
        buffer.addCompletedHandler { [self] finished in
            let start = finished.gpuStartTime, end = finished.gpuEndTime
            let completed = finished.status == .completed
            Task { @MainActor in
                passes.append(.init(name: name, start: start, end: end, failed: !completed))
                if let counters {
                    let times = completed ? counters.resolve() : []
                    if times.isEmpty || times.contains(where: { $0.milliseconds == nil }) { incomplete = true }
                    stages.append(contentsOf: times)
                }
                pending -= 1
                finishIfReady()
            }
        }
    }

    private var counterStatus: String {
        if !measureStages { return "off" }
        if scenes.isEmpty { return "no scene pass" }
        if !stages.contains(where: { $0.milliseconds != nil }) { return "unavailable" }
        return incomplete ? "partial" : "measured"
    }

    func finishIfReady() {
        if pending == 0 {
            report(GPUTiming(frameID: frameID, scenes: scenes, passes: passes, stages: stages,
                             counterStatus: counterStatus, cachedScenes: cachedScenes,
                             skippedScenes: skippedScenes, failedScenes: failedScenes))
        }
    }
}
