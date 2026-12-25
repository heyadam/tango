import AppKit
import PaperHost
import PaperModel

/// A local movie for the chat. Only the sampled images go to the model.
final class AssistantClip: Equatable {
    nonisolated let url = FileManager.default.temporaryDirectory.appendingPathComponent("Tango-\(UUID()).mov")
    nonisolated static func == (lhs: AssistantClip, rhs: AssistantClip) -> Bool { lhs === rhs }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// Keep observations with the exact encoded frame so later reviews never
    /// read the state of a Viewer that has moved on since the recording.
    struct Frame {
        let time: Double
        let runtimeFrame: Int
        let scriptedFingers: [Point2]
    }

    fileprivate(set) var frames: [Frame] = []

    /// Inspect a transient moment again without touching the prototype, even if it has changed.
    func review(_ input: [String: Any]) async throws -> AssistantToolResult {
        guard input.count == 1, let requested = input["review"] as? [Any], (1...12).contains(requested.count),
              let last = frames.last?.time else {
            throw AssistantToolbox.Problem("Send only review, an array of 1–12 timestamps in seconds.")
        }
        var selected: Set<Int> = []
        for item in requested {
            guard let time = AssistantToolbox.number(item), time >= 0, time <= last + 0.034,
                  let nearest = frames.indices.min(by: { abs(frames[$0].time - time) < abs(frames[$1].time - time) }) else {
                throw AssistantToolbox.Problem("Use times between 0 and \(String(format: "%.3f", last)) seconds.")
            }
            selected.insert(nearest)
        }
        return try await sample(selected.sorted().map { frames[$0] }, text: "Latest recording, nearest available frames.",
                                summary: "Reviewed recording · \(selected.count) frames")
    }

    fileprivate func sample(_ requested: [Frame], text: String, summary: String) async throws -> AssistantToolResult {
        let media = try await AssistantMediaLoader.video(url, name: "Prototype", sampleTimes: requested.map(\.time))
        guard media.frames.count == requested.count else {
            throw AssistantToolbox.Problem("Could not read the recording's sample frames.")
        }
        let stamps = media.frames.map { String(format: "%.3fs", $0.time) }.joined(separator: ", ")
        let ticks = requested.map { String($0.runtimeFrame) }.joined(separator: ", ")
        var report = "\(text) Images in order at \(stamps). Runtime frame numbers in the same order: \(ticks)."
        for frame in requested where !frame.scriptedFingers.isEmpty {
            let points = frame.scriptedFingers.map { "(\(Value.format($0.x)), \(Value.format($0.y)))" }
            report += String(format: " Scripted touches at %.3fs: ", frame.time) + points.joined(separator: ", ") + "."
        }
        return AssistantToolResult(text: report, images: media.frames.map(\.data), summary: summary)
    }
}

/// An observer of an existing Viewer, or an isolated replay with its own simulation clock.
/// Resolve refs and take the document snapshot before giving control back to the chat.
struct AssistantRecording {
    private typealias Problem = AssistantToolbox.Problem
    private let host: PrototypeHost
    private let store: DocumentStore
    private let live: Bool
    private let seconds: Double
    private let samples: Int
    private let steps: [ViewerSnapshot.DynamicStep]

    init(store: DocumentStore, input: [String: Any]) throws {
        guard let seconds = AssistantToolbox.number(input["seconds"] ?? 3), (0.25...8).contains(seconds),
              let samples = AssistantToolbox.number(input["samples"] ?? 8), (2...12).contains(samples),
              samples.rounded() == samples else {
            throw Problem("Use 0.25–8 seconds and a whole number of samples from 2 to 12.")
        }
        guard let list = (input["steps"] ?? []) as? [[String: Any]], list.count <= 60 else {
            throw Problem("Use an array of at most 60 interaction steps.")
        }
        let viewer = store.runningViewers.last(where: { $0.isPlaying })
        let scripted = !list.isEmpty || input["screen"] != nil
        guard let live = (input["live"] ?? (!scripted && viewer != nil)) as? Bool, !live || !scripted else {
            throw Problem("Use a boolean for live. Omit steps and screen when observing the live Viewer.")
        }
        self.store = store
        self.seconds = seconds
        self.samples = samples.whole
        self.live = live
        if live {
            guard let viewer else { throw Problem("No Viewer is playing. Open or resume the Viewer, or use live:false for a fresh run.") }
            host = viewer.host
            steps = []
        } else {
            let toolbox = AssistantToolbox(store: store)
            steps = try toolbox.interactionSteps(list).steps
            let document = store.runtimeDocument
            let size = document.screen.value(.size).sizeValue
            guard (1...3000).contains(size.width), (1...3000).contains(size.height) else {
                throw Problem("For a fresh recording use a screen from 1 to 3000 points per side.")
            }
            host = ViewerSnapshot.host(of: document, assets: store.assets, registry: store.runtimeRegistry,
                                       margin: 0, startScreen: try toolbox.startScreen(input))
        }
    }

    func run() async throws -> (AssistantToolResult, AssistantClip) {
        try Task.checkCancellation()
        let size = host.layer.bounds.size
        guard size.width >= 1, size.height >= 1, size.width.isFinite, size.height.isFinite else {
            throw Problem("The Viewer has no drawable area yet.")
        }
        let clip = AssistantClip()
        let recorder = try PrototypeRecorder(size: size, url: clip.url, scale: min(2, 960 / max(size.width, size.height)))
        defer { recorder.cancel() }
        var playback = ViewerSnapshot.Playback(steps: steps, limit: seconds)
        var motion = FrameChanges()
        var fingers: [Point2] = []
        let start = CACurrentMediaTime()
        var frame = 0
        while Double(frame) / 30 <= seconds {
            let next = Double(frame) / 30
            try Task.checkCancellation()
            if live {
                let delay = start + next - CACurrentMediaTime()
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            } else if !clip.frames.isEmpty {
                // Two ticks per movie frame. A look is a marker, never an extra tick.
                for _ in 0..<2 {
                    while let beat = playback.next(in: host.runtime.resolved) {
                        guard case let .frame(frame) = beat else { continue }
                        fingers = frame.fingers
                        for event in frame.events { host.runtime.send(event) }
                        break
                    }
                    if let id = playback.missing.first {
                        throw Problem("Could not find a visible view for \(store.document.layer(id)?.name ?? id.uuidString).")
                    }
                    host.tick(of: ViewerSnapshot.frameLength)
                }
                host.renderCurrent()
            }
            try await recorder.waitForEncoder()
            try Task.checkCancellation()
            if live {
                guard store.runningViewers.contains(where: { $0.host === host && $0.isPlaying }) else {
                    throw Problem("The Viewer paused or closed. Resume it and retry the recording.")
                }
                guard host.layer.bounds.size == size else {
                    throw Problem("The Viewer was resized. Retry with a stable Viewer.")
                }
            }
            host.renderer.finishGPUWork()
            let time = live && !clip.frames.isEmpty ? CACurrentMediaTime() - start : next
            guard recorder.append(host.layer, at: time, inspect: { motion.read($0, at: time) }) else {
                throw Problem("Could not encode the prototype frame.")
            }
            clip.frames.append(.init(time: recorder.lastTime, runtimeFrame: host.runtime.frameCount, scriptedFingers: fingers))
            // A slow live frame skips a deadline. Never fill in the gap with duplicates.
            frame = max(frame + 1, (time * 30).rounded(.down).whole + 1)
            await Task.yield()
        }
        let times = clip.frames.map(\.time)
        guard await recorder.finish(), times.count > 1 else { throw Problem("Could not finish the recording.") }
        try Task.checkCancellation()
        let count = min(samples, times.count)
        let requested = (0..<count).map { clip.frames[$0 * (times.count - 1) / (count - 1)] }
        let source = live ? "Live Viewer" : "Fresh simulation at 60 Hz, without network requests or AI calls"
        let duration = String(format: "%.2f", times.last ?? 0)
        var text = "\(source). Recorded \(times.count) video frames over \(duration)s. \(motion.report)"
        if live, let gap = zip(times, times.dropFirst()).map({ $1 - $0 }).max(), gap > 0.07 {
            text += String(format: " Largest gap between captures %.3fs. Capture timing is not a playback benchmark.", gap)
        }
        if !live && playback.hasUnfinishedSteps {
            text += " The clip ended before the script finished. Increase seconds or shorten the steps."
        }
        let summary = "Recorded \(live ? "live Viewer" : "prototype") · \(duration)s · \(count) samples"
        return (try await clip.sample(requested, text: text, summary: summary), clip)
    }
}

/// Compare a sparse grid in every frame before compression, including the ones between
/// the pictures sent to the model. No extra full-size raster or movie decode.
private struct FrameChanges {
    private var previous: [UInt32] = []
    private var peak = 0
    private var peakTime = 0.0

    mutating func read(_ context: CGContext, at time: Double) {
        guard let data = context.data else { return }
        let spacing = max(1, max(context.width, context.height) / 64)
        var index = 0, changed = 0
        for y in stride(from: min(spacing / 2, context.height - 1), to: context.height, by: spacing) {
            let row = data.advanced(by: y * context.bytesPerRow).assumingMemoryBound(to: UInt32.self)
            for x in stride(from: min(spacing / 2, context.width - 1), to: context.width, by: spacing) {
                let pixel = row[x]
                if index == previous.count {
                    previous.append(pixel)
                } else if previous[index] != pixel {
                    changed += 1
                    previous[index] = pixel
                }
                index += 1
            }
        }
        if changed > peak {
            peak = changed
            peakTime = time
        }
    }

    var report: String {
        guard peak > 0 else { return "No change detected on the sampled pixel grid." }
        return String(format: "Largest frame-to-frame change at %.3fs (%.1f%% of sampled pixels).",
                      peakTime, 100 * Double(peak) / Double(previous.count))
    }
}
