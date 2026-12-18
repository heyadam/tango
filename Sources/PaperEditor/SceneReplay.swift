import AppKit
import Metal
import PaperEngine
import PaperHost
import PaperModel
import PaperRender

/// Replays resolved inputs in a fresh host for each arm. Rendering waits for completion
/// so that dropping a pose or building a submission backlog cannot improve the result.
package struct SceneReplay {
    package enum Comparison: String, Encodable {
        case shadows, rays, clouds, hud, counters, quality
    }

    let document, name: String
    let comparison: Comparison?
    let runs, warmup, frames, scale, frame: Int
    let revision: String
    let view: SceneDebugMode
    var quality: String?
    var maxSide: Double?

    var targetID: LayerID?
    var registry: PatchRegistry?

    /// Measurements and metadata describe exactly one scene. A second
    /// nested scene would contribute GPU time but disappear from the report.
    func sceneIndex(in root: ResolvedLayer) throws -> Int {
        func hasScene(_ node: ResolvedLayer) -> Bool {
            node.scene != nil || node.children.contains(where: hasScene)
        }
        var found: Int?
        for (index, child) in root.children.enumerated() {
            guard !child.children.contains(where: hasScene), child.scene == nil || found == nil else {
                throw Failure("Profile requires exactly one 3D scene at the top level.")
            }
            if child.scene != nil { found = index }
        }
        guard let found, targetID == nil || targetID == root.children[found].id else {
            throw Failure("The requested top-level 3D scene is missing.")
        }
        if let maxSide {
            for size in [root.size, root.children[found].size] {
                guard (1...maxSide).contains(size.width), (1...maxSide).contains(size.height) else {
                    throw Failure("Diagnostic screen and scene sizes must be within 1…\(maxSide) points.")
                }
            }
        }
        return found
    }

    package init(document: String, name: String, comparison: Comparison?, runs: Int, warmup: Int,
                 frames: Int, scale: Int, frame: Int, revision: String, view: SceneDebugMode) {
        self.document = document
        self.name = name
        self.comparison = comparison
        self.runs = runs
        self.warmup = warmup
        self.frames = frames
        self.scale = scale
        self.frame = frame
        self.revision = revision
        self.view = view
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Stats: Encodable {
        let count: Int
        let p50, p95: Double
        init?(_ samples: [Double]) {
            guard !samples.isEmpty else { return nil }
            let sorted = samples.sorted()
            count = sorted.count
            p50 = (sorted[(count - 1) / 2] + sorted[count / 2]) / 2
            p95 = sorted[(count * 95 - 1) / 100]
        }
    }

    private struct Series {
        var frame = [Double](), tick = [Double](), submit = [Double](), gpu = [Double]()
        var stages: [String: [Double]] = [:]
    }

    private struct Run: Encodable {
        let round: Int
        let variant: String
        var completed = 0, cached = 0, skipped = 0, failed = 0, unchanged = 0, missingTimestamps = 0
        var hudUpdates = 0
        var counters: [String: Int] = [:]
        var frameMS, tickMS, submissionMS, gpuMS: Stats?
        var stageMS: [String: Stats] = [:]
        var lastScene: GPUTiming.Scene?
        var refinementMS: Double?
        var refinementPasses = 0
    }

    private struct Capture: Encodable {
        let image: String?
        let view, legend: String
        let index: Int
        let frameID: UInt64
        let instrumented: Bool
        let unavailable: [String]
        let scene: GPUTiming.Scene
    }

    private struct Report: Encodable {
        let schemaVersion = 1
        let document, device, os, revision, configuration, replay: String
        let frames, warmup, scale: Int
        let comparison: Comparison?
        var requestedVariant: String?
        var runs: [Run] = []
        var captures: [Capture] = []
        var pairedFrameDeltaMS: [Double] = []
        var pairedFrameDeltaPercent: [Double] = []
        var medianDeltaPercent: Double?
    }

    private var replay: String {
        switch name {
        case "RayRoom": "Interactive, pan and reverse, cut at frame 24 of each 32-frame cycle"
        case "Midnight": "Tap center, replay rain easing for five seconds"
        case "Cloudline": "Advance the forecast from dawn to 19 seconds"
        default: "Pan and reverse, cut at frame 24 of each 32-frame cycle"
        }
    }

    package func run(_ package: DocumentPackage, captures: URL? = nil, captureOnly: Bool = false) async throws -> (data: Data, complete: Bool, images: [Data]) {
        try Task.checkCancellation()
        guard (1...20).contains(runs), (1...3600).contains(frames), (1...600).contains(warmup),
              (1...2).contains(scale), (0..<frames).contains(frame) else {
            throw Failure("Invalid scene replay settings.")
        }
        guard let device = MTLCreateSystemDefaultDevice(), LayerRenderer.drawsScenes else { throw Failure("A working Metal scene renderer is required") }
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        var report = Report(document: document, device: device.name, os: ProcessInfo.processInfo.operatingSystemVersionString,
                            revision: revision, configuration: configuration, replay: replay, frames: frames,
                            warmup: warmup, scale: scale, comparison: comparison)
        report.requestedVariant = quality
        for round in 1..<(captureOnly ? 1 : runs + 1) {
            let order = comparison == nil ? [false] : (round.isMultiple(of: 2) ? [true, false] : [false, true])
            var pair: [Bool: Double] = [:]
            for changed in order {
                let result = try await measure(package, round: round, changed: changed)
                report.runs.append(result)
                if result.completed == frames { pair[changed] = result.frameMS?.p50 }
            }
            if let base = pair[false], let other = pair[true], base > 0 {
                report.pairedFrameDeltaMS.append(other - base)
                report.pairedFrameDeltaPercent.append(100 * (other - base) / base)
            }
        }
        report.medianDeltaPercent = Stats(report.pairedFrameDeltaPercent)?.p50
        var images = [Data]()
        if captureOnly || captures != nil {
            if let captures { try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true) }
            for mode in view == .normal ? [.normal] : [.normal, view] {
                let (metadata, image) = try await capture(package, mode: mode)
                report.captures.append(metadata)
                if let image, let file = metadata.image {
                    if let captures { try image.write(to: captures.appending(path: file), options: .atomic) }
                    else { images.append(image) }
                }
            }
        }
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try json.encode(report)
        data.append(10)
        if let captures { try data.write(to: captures.appending(path: "profile.json"), options: .atomic) }
        return (data, !report.runs.contains { $0.completed != frames }, images)
    }

    private func makeHost(_ package: DocumentPackage) throws -> PrototypeHost {
        try Task.checkCancellation()
        let host = PrototypeHost(package: package, registry: registry, sendsRequests: false, reachesLocalNetwork: false)
        var ready = false
        defer { if !ready { host.stop() } }
        _ = try sceneIndex(in: host.runtime.resolved)
        host.layout(in: CGRect(origin: .zero, size: host.screenSize), fills: true, backingScale: CGFloat(scale))
        if name == "RayRoom" {
            let button = Point2(x: 767, y: 38)
            host.send(.touchDown(button))
            host.tick(of: 1 / 60)
            host.send(.touchUp(button))
            host.tick(of: 1 / 60)
            guard host.runtime.settle(within: 0.25) else { throw Failure("Ray Room mode switch did not settle.") }
        }
        host.renderer.movingPreview = true
        host.renderer.waitsForGPU = false
        ready = true
        return host
    }

    /// Start the forward motion at the end of warmup. Advance the forecast in
    /// fixed steps, independent of GPU speed. Rendering never advances its clock.
    private func pose(_ index: Int, host: PrototypeHost, changed: Bool) throws -> (ResolvedLayer, Double, Bool) {
        try Task.checkCancellation()
        let start = CACurrentMediaTime()
        switch name {
        case "Midnight" where index >= 0:
            if index == 0 {
                let center = Point2(x: 450, y: 300)
                host.send(.touchDown(center))
                host.tick(of: 1 / 60)
                host.send(.touchUp(center))
            }
            host.runtime.advance(seconds: 5 / Double(frames), step: 1 / 30)
        case "Cloudline" where index >= 0:
            host.runtime.advance(seconds: 19 / Double(frames), step: 0.1)
        default:
            host.tick(of: 1 / 60)
        }
        let tick = CACurrentMediaTime() - start
        var tree = host.runtime.resolved
        let i = try sceneIndex(in: tree)
        guard var scene = tree.children[i].scene else {
            throw Failure("The scene disappeared during replay.")
        }
        if name != "Midnight" && name != "Cloudline" {
            let phase = (index % 32 + 32) % 32
            let yaw = phase < 24 ? Double(12 - abs(phase - 12)) * 0.5 : -10 + Double(phase - 24) * 0.5
            scene.values["cameraYaw"] = .number(scene.number("cameraYaw") + yaw)
        }
        var applied = false
        if changed {
            if let quality {
                scene.values["rayTracing"] = .bool(quality != "Off")
                if quality != "Off" { scene.values["rayQuality"] = .text(quality) }
            }
            switch comparison {
            case .shadows:
                for j in scene.objects.indices where scene.objects[j].shape == .light {
                    if scene.objects[j].value("castsShadow").boolValue {
                        scene.objects[j].values["castsShadow"] = .bool(false)
                        applied = true
                    }
                }
            case .rays:
                applied = scene.value("rayTracing").boolValue
                scene.values["rayTracing"] = .bool(false)
            case .clouds:
                let count = scene.objects.count
                scene.objects.removeAll { $0.shape == .cloud }
                applied = scene.objects.count != count
            default: applied = true
            }
        }
        tree.children[i].scene = scene
        return (tree, tick, applied)
    }

    /// Each timed frame has a single outstanding submission. The GPU wait
    /// finishes the hardware work, then its callbacks get the main actor.
    private final class Meter {
        var timing: GPUTiming?
        var hudUpdates = 0

        func enable(_ renderer: LayerRenderer, stages: Bool) {
            renderer.measureGPUStages = stages
            renderer.gpuTimingInterval = 0
            renderer.onGPUTiming = { [weak self] timing in self?.timing = timing }
        }

        func wait(for id: UInt64, instrumented: Bool) async throws {
            let deadline = CACurrentMediaTime() + 2
            repeat { try Task.checkCancellation(); await Task.yield() }
            while instrumented && timing?.frameID != id && CACurrentMediaTime() < deadline
            if instrumented && timing?.frameID != id { throw Failure("GPU sample \(id) never completed.") }
        }
    }

    private func measure(_ package: DocumentPackage, round: Int, changed: Bool) async throws -> Run {
        let host = try makeHost(package)
        defer { host.stop() }
        let renderer = host.renderer
        let meter = Meter()
        let instrumented = comparison != .hud || changed
        var result = Run(round: round, variant: changed ? "changed" : "baseline")
        if comparison != .hud {
            meter.enable(renderer, stages: comparison != .counters || changed)
        } else if changed {
            host.showSceneDiagnostics { report in
                if !report.compactText.isEmpty { meter.hudUpdates += 1 }
            }
            // Include the same main-actor reporting work as the live HUD.
            let collect = renderer.onGPUTiming
            renderer.onGPUTiming = { timing in
                collect?(timing)
                meter.timing = timing
            }
        }

        var samples = Series()
        var finalPose: ResolvedLayer?
        var appliedChange = false
        for i in -warmup..<frames {
            let before = renderer.scenePresentationIDs
            let (tree, tick, applied) = try pose(i, host: host, changed: changed)
            if i >= 0 && applied { appliedChange = true }
            let start = CACurrentMediaTime()
            autoreleasepool { renderer.render(tree) }
            let submitted = CACurrentMediaTime()
            renderer.finishGPUWork()
            try await meter.wait(for: renderer.measuredFrameID, instrumented: instrumented)
            let elapsed = CACurrentMediaTime() - start + tick

            if i == frames - 1 { finalPose = tree }
            if let timing = meter.timing, timing.failures > 0 {
                if i < 0 { throw Failure("GPU failed during warmup.") }
                result.failed += 1
                continue
            }
            if i < 0 { continue }
            if let timing = meter.timing {
                if timing.skippedScenes > 0 { result.skipped += 1; continue }
                if timing.cachedScenes > 0 { result.cached += 1; continue }
                if timing.completed == 0 || timing.scenes.isEmpty { result.failed += 1; continue }
            }
            // Passive check for an empty or retained surface, including when
            // diagnostics are entirely disabled for an overhead control.
            let after = renderer.scenePresentationIDs
            guard !after.isEmpty, before != after else { result.unchanged += 1; continue }
            result.completed += 1
            samples.tick.append(tick * 1000)
            samples.submit.append((submitted - start) * 1000)
            samples.frame.append(elapsed * 1000)
            if let timing = meter.timing {
                result.lastScene = timing.scenes.first
                result.counters[timing.counterStatus, default: 0] += 1
                result.missingTimestamps += timing.missingTimestamps
                if let gpu = timing.total { samples.gpu.append(gpu) }
                for stage in timing.stages {
                    if let ms = stage.milliseconds { samples.stages[stage.name, default: []].append(ms) }
                }
            }
        }
        if changed, !appliedChange, let comparison {
            throw Failure("No active \(comparison.rawValue) input to disable during this replay.")
        }
        result.hudUpdates = meter.hudUpdates
        result.frameMS = Stats(samples.frame)
        result.tickMS = Stats(samples.tick)
        result.submissionMS = Stats(samples.submit)
        result.gpuMS = Stats(samples.gpu)
        result.stageMS = samples.stages.compactMapValues(Stats.init)

        // Never fold a settled full-size draw or refinement into motion times.
        // All variants use the same uninstrumented path at rest.
        if let finalPose, finalPose.children.contains(where: { $0.scene?.value("refineStill") == .bool(true) }) {
            host.showSceneDiagnostics(nil)
            renderer.movingPreview = false
            renderer.refineSnapshots = true
            renderer.waitsForGPU = true
            let begin = CACurrentMediaTime()
            repeat {
                try Task.checkCancellation()
                let before = renderer.scenePresentationIDs
                renderer.render(finalPose)
                result.refinementPasses += 1
                guard renderer.scenePresentationIDs != before, result.refinementPasses <= 5 else { throw Failure("Still refinement failed.") }
            } while renderer.needsRefinement
            result.refinementMS = (CACurrentMediaTime() - begin) * 1000
        }
        return result
    }

    /// Replay each requested visualization in its own host. Neither image
    /// readback nor diagnostic shading can affect the timing series above.
    private func capture(_ package: DocumentPackage, mode: SceneDebugMode) async throws -> (Capture, Data?) {
        let host = try makeHost(package)
        defer { host.stop() }
        let renderer = host.renderer
        let meter = Meter()
        renderer.sceneDebugMode = mode
        meter.enable(renderer, stages: false)
        for i in -warmup...frame {
            let (tree, _, _) = try pose(i, host: host, changed: false)
            autoreleasepool { renderer.render(tree) }
            renderer.finishGPUWork()
            try await meter.wait(for: renderer.measuredFrameID, instrumented: true)
            guard let timing = meter.timing, timing.failures == 0, !timing.scenes.isEmpty else { throw Failure("Capture failed at frame \(i).") }
        }
        guard let timing = meter.timing, let scene = timing.scenes.first else { throw Failure("Missing capture metadata.") }
        guard renderer.hasPresentedScenes(in: mode) else { throw Failure("Capture was not presented.") }
        let unavailable = renderer.sceneDebugUnavailableReasons
        var image: Data?
        if unavailable.isEmpty {
            guard let cg = host.picture(scale: CGFloat(scale)),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                throw Failure("Could not capture frame \(frame).")
            }
            image = png
        }
        let file = image == nil ? nil : "\(name)-\(frame)-\(mode.rawValue).png"
        return (Capture(image: file, view: mode.rawValue, legend: mode.legend, index: frame, frameID: timing.frameID,
                       instrumented: true, unavailable: unavailable, scene: scene), image)
    }
}
