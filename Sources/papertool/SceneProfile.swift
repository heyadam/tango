import AppKit
import Metal
import PaperEngine
import PaperHost
import PaperModel
import PaperRender

/// Replays resolved inputs in a fresh host for each arm. Rendering waits for completion
/// so that dropping a pose or building a submission backlog cannot improve the result.
struct SceneProfile {
    static let usage = """
    papertool profile <RayRoom|Midnight|Cloudline|document.tango>
      [--compare shadows|rays|clouds|hud|counters] [--runs 3] [--warmup 10] [--frames 90]
      [--scale 1|2] [--out report.json] [--revision string]
      [--capture folder [--frame zero-based-index] [--view \(SceneDebugMode.allCases.map(\.rawValue).joined(separator: "|"))]]
    See docs/scene-profile.md for scenarios, overhead comparisons and limitations.
    """

    enum Comparison: String, Encodable {
        case shadows, rays, clouds, hud, counters
    }

    private let document: String
    private let name: String
    private let comparison: Comparison?
    private let runs, warmup, frames, scale, frame: Int
    private let revision: String
    private let output, captures: URL?
    private let view: SceneDebugMode

    init(_ arguments: [String]) {
        guard let source = arguments.first, !source.hasPrefix("--") else { fail(Self.usage) }
        let aliases = ["RayRoom", "Midnight", "Cloudline"]
        document = aliases.contains(source) ? ".build/scene-studies/Examples/\(source).tango" : source
        if aliases.contains(source), !FileManager.default.fileExists(atPath: document) {
            fail("Run scripts/scene-studies.sh to install the optional profiles, or pass a document path.")
        }
        name = URL(fileURLWithPath: document).deletingPathExtension().lastPathComponent
        var options: [String: String] = [:]
        var args = arguments.dropFirst()
        while let key = args.popFirst() {
            guard let value = args.popFirst(), !value.hasPrefix("--"), options[key] == nil else { fail(Self.usage) }
            options[key] = value
        }
        func number(_ key: String, _ standard: Int, _ range: ClosedRange<Int>) -> Int {
            guard let text = options.removeValue(forKey: key) else { return standard }
            guard let value = Int(text), range.contains(value) else { fail("\(key) must be in \(range)") }
            return value
        }
        runs = number("--runs", 3, 1...20)
        frames = number("--frames", 90, 1...3600)
        warmup = number("--warmup", 10, 1...600)
        scale = number("--scale", 2, 1...2)
        revision = options.removeValue(forKey: "--revision") ?? "unspecified"
        output = options.removeValue(forKey: "--out").map { URL(fileURLWithPath: $0) }
        captures = options.removeValue(forKey: "--capture").map { URL(fileURLWithPath: $0) }
        if captures == nil, options["--frame"] != nil || options["--view"] != nil { fail("Use --capture with --frame or --view") }
        frame = number("--frame", name == "RayRoom" ? min(24, frames - 1) : frames / 2, 0...(frames - 1))
        let mode = options.removeValue(forKey: "--view") ?? "normal"
        guard let view = SceneDebugMode(rawValue: mode) else { fail(Self.usage) }
        self.view = view
        if let key = options.removeValue(forKey: "--compare") {
            guard let comparison = Comparison(rawValue: key) else { fail(Self.usage) }
            self.comparison = comparison
        } else {
            comparison = nil
        }
        guard options.isEmpty else { fail(Self.usage) }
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

    func run() async throws {
        guard let device = MTLCreateSystemDefaultDevice(), LayerRenderer.drawsScenes else { fail("A working Metal scene renderer is required") }
        let package = loadDocument(document)
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        var report = Report(document: document, device: device.name, os: ProcessInfo.processInfo.operatingSystemVersionString,
                            revision: revision, configuration: configuration, replay: replay, frames: frames,
                            warmup: warmup, scale: scale, comparison: comparison)
        for round in 1...runs {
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
        if let captures {
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
            for mode in view == .normal ? [.normal] : [.normal, view] {
                report.captures.append(try await capture(package, mode: mode, directory: captures))
            }
        }
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try json.encode(report)
        data.append(10)
        if let captures { try data.write(to: captures.appending(path: "profile.json"), options: .atomic) }
        if let output {
            try data.write(to: output, options: .atomic)
            print("Wrote \(output.path)")
        } else {
            FileHandle.standardOutput.write(data)
        }
        if report.runs.contains(where: { $0.completed != frames }) { fail("Incomplete profile. Check the rejected frame counts in the report.") }
    }

    private func makeHost(_ package: DocumentPackage) -> PrototypeHost {
        let host = PrototypeHost(package: package, sendsRequests: false, reachesLocalNetwork: false)
        guard host.runtime.resolved.children.count(where: { $0.scene != nil }) == 1 else {
            fail("Profile requires one top-level 3D scene.")
        }
        host.layout(in: CGRect(origin: .zero, size: host.screenSize), fills: true, backingScale: CGFloat(scale))
        if name == "RayRoom" {
            let button = Point2(x: 767, y: 38)
            host.send(.touchDown(button))
            host.tick(of: 1 / 60)
            host.send(.touchUp(button))
            host.tick(of: 1 / 60)
            guard host.runtime.settle(within: 0.25) else { fail("Ray Room mode switch did not settle.") }
        }
        host.renderer.movingPreview = true
        host.renderer.waitsForGPU = false
        return host
    }

    /// Start the forward motion at the end of warmup. Advance the forecast in
    /// fixed steps, independent of GPU speed. Rendering never advances its clock.
    private func pose(_ index: Int, host: PrototypeHost, changed: Bool) -> (ResolvedLayer, Double) {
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
        guard let i = tree.children.firstIndex(where: { $0.scene != nil }), var scene = tree.children[i].scene else {
            fail("The scene disappeared during replay.")
        }
        if name != "Midnight" && name != "Cloudline" {
            let phase = (index % 32 + 32) % 32
            let yaw = phase < 24 ? Double(12 - abs(phase - 12)) * 0.5 : -10 + Double(phase - 24) * 0.5
            scene.values["cameraYaw"] = .number(scene.number("cameraYaw") + yaw)
        }
        if changed {
            switch comparison {
            case .shadows:
                for j in scene.objects.indices where scene.objects[j].shape == .light {
                    scene.objects[j].values["castsShadow"] = .bool(false)
                }
            case .rays: scene.values["rayTracing"] = .bool(false)
            case .clouds: scene.objects.removeAll { $0.shape == .cloud }
            default: break
            }
        }
        tree.children[i].scene = scene
        return (tree, tick)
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

        func wait(for id: UInt64, instrumented: Bool) async {
            let deadline = CACurrentMediaTime() + 2
            repeat { await Task.yield() }
            while instrumented && timing?.frameID != id && CACurrentMediaTime() < deadline
            if instrumented && timing?.frameID != id { fail("GPU sample \(id) never completed.") }
        }
    }

    private func measure(_ package: DocumentPackage, round: Int, changed: Bool) async throws -> Run {
        let host = makeHost(package)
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
        for i in -warmup..<frames {
            let before = renderer.scenePresentationIDs
            let (tree, tick) = pose(i, host: host, changed: changed)
            let start = CACurrentMediaTime()
            autoreleasepool { renderer.render(tree) }
            let submitted = CACurrentMediaTime()
            renderer.finishGPUWork()
            await meter.wait(for: renderer.measuredFrameID, instrumented: instrumented)
            let elapsed = CACurrentMediaTime() - start + tick

            if i == frames - 1 { finalPose = tree }
            if let timing = meter.timing, timing.failures > 0 {
                if i < 0 { fail("GPU failed during warmup.") }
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
                let before = renderer.scenePresentationIDs
                renderer.render(finalPose)
                result.refinementPasses += 1
                guard renderer.scenePresentationIDs != before, result.refinementPasses <= 5 else { fail("Still refinement failed.") }
            } while renderer.needsRefinement
            result.refinementMS = (CACurrentMediaTime() - begin) * 1000
        }
        return result
    }

    /// Replay each requested visualization in its own host. Neither image
    /// readback nor diagnostic shading can affect the timing series above.
    private func capture(_ package: DocumentPackage, mode: SceneDebugMode, directory: URL) async throws -> Capture {
        let host = makeHost(package)
        defer { host.stop() }
        let renderer = host.renderer
        let meter = Meter()
        renderer.sceneDebugMode = mode
        meter.enable(renderer, stages: false)
        for i in -warmup...frame {
            let (tree, _) = pose(i, host: host, changed: false)
            autoreleasepool { renderer.render(tree) }
            renderer.finishGPUWork()
            await meter.wait(for: renderer.measuredFrameID, instrumented: true)
            guard let timing = meter.timing, timing.failures == 0, !timing.scenes.isEmpty else { fail("Capture failed at frame \(i).") }
        }
        guard let timing = meter.timing, let scene = timing.scenes.first else { fail("Missing capture metadata.") }
        let unavailable = renderer.sceneDebugUnavailableReasons
        var image: String?
        if unavailable.isEmpty {
            guard let cg = host.picture(scale: CGFloat(scale)),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                fail("Could not capture frame \(frame).")
            }
            let filename = "\(name)-\(frame)-\(mode.rawValue).png"
            try png.write(to: directory.appending(path: filename), options: .atomic)
            image = filename
        }
        return Capture(image: image, view: mode.rawValue, legend: mode.legend, index: frame, frameID: timing.frameID,
                       instrumented: true, unavailable: unavailable, scene: scene)
    }
}
