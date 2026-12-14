import AppKit
import Charts
import Metal
import PaperHost
import PaperRender
import SwiftUI

/// A panel belongs to the running Viewer. Neither diagnostic state nor the
/// captured images travel with the document or an assistant snapshot.
@Observable final class RendererDebugger: NSObject, NSWindowDelegate {
    @ObservationIgnored weak var viewer: ViewerView?
    @ObservationIgnored private var panel: NSPanel?
    private(set) var mode: SceneDebugMode = .normal
    private(set) var report: SceneDiagnosticsReport?
    private(set) var capture: RendererCapture?
    private(set) var inspector: FrameInspector?
    private(set) var problem: String?
    private(set) var frozen = false

    init(viewer: ViewerView) { self.viewer = viewer }

    func show() {
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 445, height: 640),
                             styleMask: [.titled, .closable, .resizable, .utilityWindow],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.title = "3D Renderer Debugger"
        window.contentView = NSHostingView(rootView: RendererDebuggerView(debugger: self))
        window.contentMinSize = NSSize(width: 365, height: 400)
        window.delegate = self
        window.center()
        if let frame = viewer?.window?.frame, let screen = viewer?.window?.screen?.visibleFrame {
            let x = frame.maxX + 12 + window.frame.width < screen.maxX ? frame.maxX + 12 : frame.minX - window.frame.width - 12
            window.setFrameTopLeftPoint(CGPoint(x: max(screen.minX, x), y: min(frame.maxY, screen.maxY)))
        }
        panel = window
        window.makeKeyAndOrderFront(nil)
    }

    func close() { panel?.close() }
    func windowWillClose(_ notification: Notification) {
        inspector = nil
        capture = nil
        frozen = false
        panel?.contentView = nil
        panel = nil
        viewer?.endInspection()
    }

    func receive(_ sample: SceneDiagnosticsReport) {
        if !frozen && sample.mode == mode { report = sample }
    }

    func select(_ newMode: SceneDebugMode) {
        guard let viewer else { return }
        if frozen { resume() }
        if mode != newMode { report = nil }
        mode = newMode
        viewer.host.sceneDebugMode = newMode
        problem = nil
    }

    func cycle(_ step: Int) {
        let modes = SceneDebugMode.allCases
        let index = modes.firstIndex(of: mode) ?? 0
        select(modes[(index + step + modes.count) % modes.count])
    }

    func resume() {
        inspector = nil
        capture = nil
        problem = nil
        frozen = false
        viewer?.freezeInspection(false)
    }

    func freeze() {
        guard let viewer, !viewer.isRecording else { return }
        viewer.freezeInspection(true)
        frozen = true
        let host = viewer.host
        let renderer = host.renderer
        let scale = viewer.window?.backingScaleFactor ?? 2
        // Reuse the actual motion vectors and reactive mask. Drawing the same
        // pose twice before readback would erase evidence of disocclusion.
        renderer.finishGPUWork()
        if renderer.lastMeasuredMode != mode || renderer.lastMeasuredScenes.isEmpty || !renderer.hasPresentedScenes(in: mode) {
            renderer.requestDiagnosticFrame()
            host.renderCurrent(waits: false)
        }
        let frameID = renderer.measuredFrameID
        let scenes = renderer.lastMeasuredScenes
        let reasons = renderer.sceneDebugUnavailableReasons
        guard !scenes.isEmpty, let diagnostic = host.picture(scale: scale), renderer.hasPresentedScenes(in: mode) else {
            resume()
            problem = "No scene frame available. Show a 3D scene in the Viewer and try again."
            return
        }
        var images: [SceneIntermediateImage]
        var original = diagnostic
        var originalScenes = scenes
        if mode != .normal {
            host.sceneDebugMode = .normal
            host.renderCurrent(waits: false)
            originalScenes = renderer.lastMeasuredScenes
            guard !originalScenes.isEmpty, let picture = host.picture(scale: scale), renderer.hasPresentedScenes(in: .normal) else {
                host.sceneDebugMode = mode
                resume()
                problem = "The normal picture could not be captured."
                return
            }
            original = picture
            images = renderer.frozenSceneImages()
            host.sceneDebugMode = mode
            host.renderCurrent(waits: false)
        } else {
            images = renderer.frozenSceneImages()
        }
        inspector = FrameInspector(host: host, images: images)
        capture = RendererCapture(original: original, diagnostic: diagnostic, metadata: .init(
            frameID: frameID, time: host.runtime.time, mode: mode.rawValue, scenes: scenes, normalScenes: originalScenes,
            unavailable: reasons, width: diagnostic.width, height: diagnostic.height))
    }

    func save() {
        guard let capture, let panel else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.prompt = "Save Capture Here"
        picker.beginSheetModal(for: panel) { [weak self] result in
            guard result == .OK, let folder = picker.url else { return }
            do { NSWorkspace.shared.activateFileViewerSelecting([try capture.write(to: folder)]) }
            catch { self?.problem = error.localizedDescription }
        }
    }
}

struct RendererCapture {
    struct Metadata: Encodable {
        let schemaVersion = 1
        let instrumented = true
        let device = MTLCreateSystemDefaultDevice()?.name ?? "Unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let revision = ProcessInfo.processInfo.environment["TANGO_REVISION"] ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Development"
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        let frameID: UInt64
        let time: Double
        let mode: String
        let scenes, normalScenes: [GPUTiming.Scene]
        let unavailable: [String]
        let width, height: Int
    }
    let original, diagnostic: CGImage
    let metadata: Metadata

    func write(to folder: URL) throws -> URL {
        let url = folder.appending(path: "Frame \(metadata.frameID) - \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let json = JSONEncoder()
        json.outputFormatting = [.prettyPrinted, .sortedKeys]
        var files: [String: FileWrapper] = ["frame.json": FileWrapper(regularFileWithContents: try json.encode(metadata))]
        for (name, image) in [("normal.png", original), ("diagnostic.png", diagnostic)] {
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            files[name] = FileWrapper(regularFileWithContents: data)
        }
        try FileWrapper(directoryWithFileWrappers: files).write(to: url, options: .atomic, originalContentsURL: nil)
        return url
    }
}

struct RendererDebuggerView: View {
    let debugger: RendererDebugger
    @State private var expanded = true

    var body: some View {
        Form {
            Section("Viewer") {
                Picker("Display", selection: Binding(get: { debugger.mode }, set: debugger.select)) {
                    ForEach(SceneDebugMode.allCases) { Text($0.title).tag($0) }
                }
                HStack {
                    Button { debugger.cycle(-1) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut("[", modifiers: .command).help("Previous display")
                    Button { debugger.cycle(1) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut("]", modifiers: .command).help("Next display")
                    Button("Normal") { debugger.select(.normal) }.keyboardShortcut("0", modifiers: .command)
                    Spacer()
                    Button(debugger.frozen ? "Resume" : "Freeze Frame",
                           systemImage: debugger.frozen ? "play.fill" : "pause.fill") {
                        if debugger.frozen { debugger.resume() } else { debugger.freeze() }
                    }.keyboardShortcut("f", modifiers: [.command, .shift])
                }
                if debugger.mode != .normal { Text(debugger.mode.legend).font(.callout) }
                if let problem = debugger.problem { Text(problem).foregroundStyle(.orange) }
                let reasons = debugger.capture?.metadata.unavailable ?? debugger.report?.unavailable ?? []
                if !reasons.isEmpty { Text(reasons.joined(separator: "\n")).foregroundStyle(.orange) }
            }
            let warnings = FrameInspector.warnings(
                scenes: debugger.capture?.metadata.normalScenes ?? debugger.report?.scenes ?? [],
                history: debugger.report?.gpuHistory ?? [])
            if !warnings.isEmpty {
                Section("Warnings") {
                    ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
            if let capture = debugger.capture, let inspector = debugger.inspector {
                Section("Frame \(capture.metadata.frameID)") {
                    FrameComparison(capture: capture, inspector: inspector)
                    Text(inspector.selection != nil && inspector.picked == nil
                         ? "No solid geometry here. Try another point."
                         : "Click the picture to inspect a solid object.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Save Images and Metadata…", systemImage: "square.and.arrow.down") { debugger.save() }
                }
                FrameInspectorSections(inspector: inspector)
            }
            if !debugger.frozen, let report = debugger.report {
                RendererMetrics(report: report, expanded: $expanded)
            } else if !debugger.frozen {
                Text("Waiting for a Viewer frame…").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 365, minHeight: 400)
    }
}

private struct FrameComparison: View {
    let capture: RendererCapture
    let inspector: FrameInspector
    @State private var fraction = 0.5

    var body: some View {
        let aspect = CGFloat(capture.original.width) / CGFloat(capture.original.height)
        GeometryReader { proxy in
            let x = proxy.size.width * fraction
            ZStack(alignment: .leading) {
                Image(decorative: capture.diagnostic, scale: 1).resizable()
                Image(decorative: capture.original, scale: 1).resizable()
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                if capture.metadata.mode != "normal" {
                    Rectangle().fill(.white).frame(width: 2).shadow(radius: 2).offset(x: x - 1)
                }
                if let point = inspector.selection {
                    Image(systemName: "scope").foregroundStyle(.white).shadow(radius: 2)
                        .position(x: point.x * proxy.size.width, y: point.y * proxy.size.height)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                inspector.pick(CGPoint(x: point.x / max(1, proxy.size.width), y: point.y / max(1, proxy.size.height)))
            }
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { event in
                fraction = min(1, max(0, event.location.x / max(1, proxy.size.width)))
            })
        }
        .aspectRatio(aspect, contentMode: .fit)
        .frame(maxHeight: 330)
        .clipped()
        if capture.metadata.mode != "normal" {
            Slider(value: $fraction, in: 0...1) {
                Text("Comparison divider")
            } minimumValueLabel: { Text("Normal") } maximumValueLabel: { Text("Diagnostic") }
            .labelsHidden()
        }
    }
}

private struct RendererMetrics: View {
    let report: SceneDiagnosticsReport
    @Binding var expanded: Bool
    private func duration(_ ms: Double?) -> String { SceneDiagnosticsReport.duration(ms) }

    var body: some View {
        Section("Live samples") {
            LabeledContent("GPU", value: duration(report.latest.total))
            LabeledContent("Update / submission", value: "\(duration(report.updateMS)) / \(duration(report.submissionMS))")
            LabeledContent("Completed renders/s", value: report.renderRate.map { String(format: "%.1f", $0) } ?? "—")
            DisclosureGroup("GPU timeline · \(report.gpuHistory.count) frames", isExpanded: $expanded) {
                Chart {
                    ForEach([60, 30], id: \.self) { hz in
                        RuleMark(y: .value("Budget", 1000.0 / Double(hz)))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .annotation(position: .top, alignment: .leading) { Text("\(hz) Hz").font(.caption2) }
                    }
                    ForEach(Array(report.gpuHistory.enumerated()), id: \.offset) { index, value in
                        LineMark(x: .value("Frame", index), y: .value("GPU ms", value))
                    }
                }
                .chartXAxis(.hidden)
                .chartYScale(domain: 0...max(40, report.gpuHistory.max() ?? 0))
                .frame(height: 110)
                LabeledContent("Median / p95", value: "\(duration(report.medianMS)) / \(duration(report.p95MS))")
            }
            ForEach(Array(report.latest.passes.enumerated()), id: \.offset) { _, pass in
                LabeledContent(pass.name, value: pass.failed ? "Failed" : duration(pass.milliseconds))
            }
            LabeledContent("Display callbacks / requests", value: "\(report.displayCallbacks) / \(report.requests)")
            LabeledContent("Submitted / completed", value: "\(report.submitted) / \(report.completed)")
            LabeledContent("Cached / skipped scenes", value: "\(report.cachedScenes) / \(report.skippedScenes)")
            LabeledContent("Errors / missing timestamps", value: "\(report.failures) / \(report.missingTimestamps)")
                .foregroundStyle(report.failures > 0 ? Color.red : Color.primary)
        }
        if let sample = report.stages {
            Section("GPU stages · frame \(sample.frameID)") {
                if sample.stages.isEmpty { Text("Stage timing \(sample.counterStatus)").foregroundStyle(.secondary) }
                ForEach(Array(sample.stages.enumerated()), id: \.offset) { _, stage in
                    LabeledContent(stage.name, value: duration(stage.milliseconds))
                }
                Text("Stage intervals can overlap. GPU totals include work outside these stages.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        ForEach(Array(report.scenes.enumerated()), id: \.offset) { _, scene in
            Section(scene.name) {
                LabeledContent("Input → output", value: "\(scene.width)×\(scene.height) → \(scene.outputWidth)×\(scene.outputHeight)")
                LabeledContent("Rays", value: "\(scene.requestedQuality) → \(scene.effectiveQuality)")
                LabeledContent("Temporal preview", value: scene.effectiveTemporal)
                LabeledContent("Draws / triangles", value: "\(scene.draws) / \(scene.triangles)")
                LabeledContent("Shadows", value: "\(scene.shadowStatus) · \(scene.shadowDraws) draws")
                LabeledContent("Tracked targets", value: scene.targetBytes > 0 ? String(format: "%.1f MiB", Double(scene.targetBytes) / 1_048_576) : "Unavailable")
                if let reason = scene.fallbackReason { Text(reason).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
