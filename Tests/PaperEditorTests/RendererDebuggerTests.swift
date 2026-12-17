import AppKit
@testable import PaperEditor
@testable import PaperHost
import PaperModel
@testable import PaperRender
import Testing

@Suite struct RendererDebuggerTests {
    @Test func debuggerRequestWaitsForTheViewerWindow() {
        let store = DocumentStore()
        store.setViewerVisible(false)
        store.requestRendererDebugger()
        #expect(store.showsViewer)
        let viewer = ViewerView(store: store, sendsRequests: false, usesMicrophone: false)
        defer { viewer.stop() }
        #expect(viewer.debuggerPanel == nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = viewer
        #expect(viewer.debuggerPanel != nil)
        window.contentView = nil
    }

    @Test func liveHistorySeparatesCachedSkippedAndFailedRequests() throws {
        let profiler = SceneProfiler { _ in }
        let pass = GPUTiming.Pass(name: "Scene", start: 1, end: 1.005)
        for id in UInt64(1)...130 {
            profiler.displayCallback()
            profiler.tickMS = 0.25
            profiler.encoded(id: id, ms: 1, mode: .normal, reasons: [])
            profiler.receive(.init(frameID: id, passes: [pass]), now: Double(id) / 60)
        }
        let sample = try #require(profiler.report())
        #expect(sample.gpuHistory.count == 120)
        #expect(sample.displayCallbacks == 130 && sample.requests == 130)
        #expect(sample.updateMS == 0.25 && sample.submissionMS == 1)
        #expect(abs((sample.renderRate ?? 0) - 60) < 0.01)
        for id in UInt64(131)...134 {
            profiler.encoded(id: id, ms: 1, mode: .motion, reasons: ["No history"])
        }
        profiler.receive(.init(frameID: 131, passes: [], cachedScenes: 1))
        profiler.receive(.init(frameID: 132, passes: [], skippedScenes: 1))
        profiler.receive(.init(frameID: 134, passes: [.init(name: "Scene", start: 0, end: 0, failed: true)]))
        profiler.receive(.init(frameID: 133, passes: [.init(name: "Scene", start: 0, end: 0)]))
        let report = try #require(profiler.report())
        #expect(report.latest.frameID == 134 && report.mode == .motion)
        #expect(report.failures == 1 && report.missingTimestamps == 1)
        #expect(report.cachedScenes == 1 && report.skippedScenes == 1)
        #expect(report.submitted == 132 && report.completed == 131)
        #expect(report.compactText.contains("Failed"))
        #expect(report.gpuHistory == sample.gpuHistory)
    }

    @Test func freezeAndExportWithoutAdvancingTheViewer() throws {
        let ball = SceneViewTests.ball("Probe", SceneViewTests.red)
        let document = SceneViewTests.document([ball], values: ["cameraDistance": .number(2)])
        let store = DocumentStore(package: DocumentPackage(document: document))
        let viewer = ViewerView(store: store, sendsRequests: false, usesMicrophone: false)
        defer { viewer.stop() }
        viewer.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        viewer.layoutSubtreeIfNeeded()
        viewer.openRendererDebugger()
        let panel = try #require(viewer.debuggerPanel)
        panel.cycle(1)
        #expect(panel.mode == .depth)
        panel.select(.normals)
        let time = viewer.runtime.time
        panel.freeze()
        let capture = try #require(panel.capture)
        #expect(viewer.inspectionFrozen && viewer.runtime.time == time)
        #expect(capture.metadata.mode == "normals" && !capture.metadata.scenes.isEmpty)
        #expect(capture.original.width == capture.diagnostic.width)
        let output = try capture.write(to: FileManager.default.temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: output) }
        let normal = try Data(contentsOf: output.appending(path: "normal.png"))
        let debug = try Data(contentsOf: output.appending(path: "diagnostic.png"))
        #expect(normal != debug)
        let json = try Data(contentsOf: output.appending(path: "frame.json"))
        #expect(String(decoding: json, as: UTF8.self).contains("normals"))
        #expect(viewer.normalPicture(scale: 1) != nil)
        #expect(viewer.host.sceneDebugMode == .normals)
        panel.select(.normal)
        #expect(!viewer.inspectionFrozen && panel.capture == nil)
        // No display callback has run since the selection. A live snapshot
        // still needs to restore the normal surface immediately.
        viewer.host.renderer.finishGPUWork()
        #expect(!viewer.host.renderer.hasPresentedScenes(in: .normal))
        #expect(viewer.normalPicture(scale: 1) != nil)
        #expect(viewer.host.renderer.hasPresentedScenes(in: .normal))
        panel.close()
        #expect(viewer.debuggerPanel == nil && viewer.host.renderer.onGPUTiming == nil)
    }
}
