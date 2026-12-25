import Foundation
import PaperRender
import QuartzCore

/// A snapshot of live work. Completed render requests are distinct from
/// display-link callbacks and from the number of individual command buffers.
public struct SceneDiagnosticsReport {
    public let latest: GPUTiming
    public let stages: GPUTiming?
    public let scenes: [GPUTiming.Scene]
    public let displayCallbacks, requests, submitted, completed: Int
    public let cachedScenes, skippedScenes, failures, missingTimestamps: Int
    public let updateMS, submissionMS, renderRate, medianMS, p95MS: Double?
    public let gpuHistory: [Double]
    public let mode: SceneDebugMode
    public let unavailable: [String]

    public static func duration(_ value: Double?) -> String {
        value.map { String(format: "%.2f ms", $0) } ?? "—"
    }

    public var compactText: String {
        let rate = renderRate.map { String(format: "%.0f renders/s", $0) } ?? "— renders/s"
        let status: String
        if latest.failures > 0 { status = "Failed" }
        else if latest.skippedScenes > 0 { status = "Skipped" }
        else if latest.passes.isEmpty { status = latest.cachedScenes > 0 ? "Cached" : "Idle" }
        else { status = Self.duration(latest.total) }
        var lines = ["GPU \(status)   \(rate)",
                     "Tick \(Self.duration(updateMS))   Submit \(Self.duration(submissionMS))"]
        if let scene = scenes.first {
            lines.append("\(scene.width)×\(scene.height)  \(scene.draws) draws  \(scene.triangles) tris")
            let quality = scene.requestedQuality == scene.effectiveQuality
                ? scene.effectiveQuality : "\(scene.requestedQuality) → \(scene.effectiveQuality)"
            let memory = scene.targetBytes > 0
                ? String(format: "%.1f MiB", Double(scene.targetBytes) / 1_048_576) : "—"
            lines.append("Rays \(quality)  ·  \(memory) targets")
        }
        if skippedScenes + failures + missingTimestamps > 0 {
            lines.append("\(skippedScenes) skipped  \(failures) failed  \(missingTimestamps) untimed")
        }
        return lines.joined(separator: "\n")
    }
}

/// Lives only while a diagnostic consumer is attached. No timer drives rendering.
/// One deferred notification delivers the tail of a burst after playback rests.
final class SceneProfiler {
    private let update: (SceneDiagnosticsReport) -> Void
    private var callbacks = 0, requests = 0, submitted = 0, completed = 0
    private var cached = 0, skipped = 0, failures = 0, missing = 0
    private var nextPublish = 0.0
    private var pending: Task<Void, Never>?
    private var latest: GPUTiming?
    private var stages: GPUTiming?
    private var scenes: [GPUTiming.Scene] = []
    private var cpu: (Double?, Double)?
    private var pendingCPU: [UInt64: (tick: Double?, submit: Double, mode: SceneDebugMode, reasons: [String])] = [:]
    private var history: [(id: UInt64, ms: Double)] = []
    private var finishes: [Double] = []
    private var reasons: [String] = []
    private var mode: SceneDebugMode = .normal
    var tickMS: Double?

    init(update: @escaping (SceneDiagnosticsReport) -> Void) { self.update = update }

    func displayCallback() { callbacks += 1 }

    func encoded(id: UInt64, ms: Double, mode: SceneDebugMode, reasons: [String]) {
        requests += 1
        if pendingCPU.count >= 256, let oldest = pendingCPU.keys.min() { pendingCPU[oldest] = nil }
        pendingCPU[id] = (tickMS, ms, mode, reasons)
        tickMS = nil
    }

    func receive(_ result: GPUTiming, now: Double = CACurrentMediaTime()) {
        let costs = pendingCPU.removeValue(forKey: result.frameID)
        if !result.passes.isEmpty { submitted += 1 }
        cached += result.cachedScenes
        skipped += result.skippedScenes
        failures += result.failures
        missing += result.missingTimestamps
        if result.completed > 0 && result.failures == 0 && result.skippedScenes == 0 {
            completed += 1
            if let last = finishes.last, now - last > 1 { finishes.removeAll(keepingCapacity: true) }
            finishes.append(now)
            finishes.removeAll { $0 < now - 1 }
            if finishes.count > 512 { finishes.removeFirst() }
            if let ms = result.total {
                history.append((result.frameID, ms))
                if history.count > 120 { history.removeFirst() }
            }
        }
        if result.frameID >= (latest?.frameID ?? 0) {
            latest = result
            let nextMode = costs?.mode ?? .normal
            if mode != nextMode || (result.scenes.isEmpty && result.cachedScenes == 0 && result.skippedScenes == 0) {
                scenes = []
                stages = nil
            }
            mode = nextMode
            reasons = costs?.reasons ?? []
            cpu = costs.map { ($0.tick, $0.submit) }
            if !result.scenes.isEmpty { scenes = result.scenes }
        }
        if !result.scenes.isEmpty, result.counterStatus != "off", costs?.mode == mode,
           result.frameID >= (stages?.frameID ?? 0), !scenes.isEmpty {
            stages = result
        }
        if now >= nextPublish {
            pending?.cancel()
            publish(now: now)
        } else if pending == nil {
            let wait = nextPublish - now
            pending = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                self?.publish(now: CACurrentMediaTime())
            }
        }
    }

    func report() -> SceneDiagnosticsReport? {
        guard let latest else { return nil }
        let values = history.sorted { $0.id < $1.id }.map(\.ms)
        let sorted = values.sorted()
        var rate: Double?
        if let start = finishes.first, let end = finishes.last, end - start >= 0.2 {
            rate = Double(finishes.count - 1) / (end - start)
        }
        return SceneDiagnosticsReport(
            latest: latest, stages: stages, scenes: scenes, displayCallbacks: callbacks, requests: requests,
            submitted: submitted, completed: completed, cachedScenes: cached, skippedScenes: skipped,
            failures: failures, missingTimestamps: missing, updateMS: cpu?.0, submissionMS: cpu?.1,
            renderRate: rate, medianMS: sorted.isEmpty ? nil : sorted[(sorted.count - 1) / 2],
            p95MS: sorted.isEmpty ? nil : sorted[(sorted.count * 95 - 1) / 100],
            gpuHistory: values, mode: mode, unavailable: reasons)
    }

    private func publish(now: Double) {
        pending = nil
        nextPublish = now + 0.25
        if let report = report() { update(report) }
    }
}
