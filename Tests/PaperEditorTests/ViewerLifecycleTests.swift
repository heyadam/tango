import AppKit
import CoreGraphics
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct ViewerLifecycleTests {
    private func makeTestImage() -> CGImage {
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    @Test func deviceServicesEvictsPhotosFIFO() {
        let runtime = Runtime(document: PaperModel.Document())
        let services = DeviceServices(runtime: runtime)
        let image = makeTestImage()

        var names: [String] = []
        for _ in 0..<7 {
            names.append(services.storePhoto(image))
        }
        // Only the oldest 2 are evicted; the latest 5 remain.
        #expect(services.photo(named: names[0]) == nil)
        #expect(services.photo(named: names[1]) == nil)
        for index in 2..<7 {
            #expect(services.photo(named: names[index]) != nil)
        }
    }

    @Test func deviceServicesStopsClockOnStopAndDeinit() {
        let runtime = Runtime(document: PaperModel.Document())
        weak var weakServices: DeviceServices?
        do {
            let services = DeviceServices(runtime: runtime)
            weakServices = services
            services.sync([.clock])
            #expect(services.isClockRunning)
            #expect(services.activeCapabilities == [.clock])

            services.stop()
            #expect(!services.isClockRunning)
            #expect(services.activeCapabilities.isEmpty)

            // Restart and let isolated deinit clean it up without leaking.
            services.sync([.clock])
            #expect(services.isClockRunning)
        }
        #expect(weakServices == nil)
    }

    /// A Viewer out of sight (covered, or its panel hidden while another app is in front)
    /// goes on running the prototype, so the patch graph's live values move, but uses no
    /// hardware. A window that is never shown is out of sight in just that way.
    @Test func aViewerOutOfSightKeepsRunningButUsesNoHardware() throws {
        let store = DocumentStore()
        let viewer = ViewerView(store: store)
        viewer.usesDevice = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = viewer
        #expect(!window.occlusionState.contains(.visible))
        #expect(viewer.hasDisplayLink)
        #expect(viewer.activeDeviceCapabilities.isEmpty)
        #expect(!viewer.hasModifierMonitor)
        // Hidden on purpose, it stops; shown again, it runs.
        viewer.setActive(false)
        #expect(!viewer.hasDisplayLink)
        viewer.setActive(true)
        #expect(viewer.hasDisplayLink)
        viewer.stop()
        #expect(!viewer.hasDisplayLink)
        window.contentView = nil
    }

    /// A document window that is not on screen (the app hidden, or a tab behind another)
    /// once had the Viewer look again on every turn of the main queue, forever.
    @Test func aHostThatIsNotOnScreenDoesNotSpin() async throws {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store)
        controller.viewerView.usesDevice = false
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        #expect(!host.isVisible)
        controller.hostChanged(host)
        // It looks again a few times at most, then waits to be told. (Not timed: other
        // tests hold the main actor for seconds.)
        await eventually { controller.visibilityRetries == ViewerPanelController.visibilityRetryLimit }
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.visibilityRetries == ViewerPanelController.visibilityRetryLimit)
        #expect(!controller.viewerPanel.isVisible)
        #expect(!controller.viewerView.hasDisplayLink)
        controller.close()
    }

    @Test func viewerViewStopAndPanelControllerCloseCleanUpAndDeallocate() async throws {
        let store = DocumentStore()
        weak var weakViewer: ViewerView?
        let recordingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("viewer-stop-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: recordingURL) }

        do {
            let controller = ViewerPanelController(store: store)
            let viewer = controller.viewerView
            // The panel's Viewer uses the Mac's hardware; a test's must never ask for it.
            viewer.usesDevice = false
            weakViewer = viewer
            viewer.frame = NSRect(x: 0, y: 0, width: 200, height: 400)
            viewer.layoutSubtreeIfNeeded()

            #expect(controller.viewerPanel.contentView === controller.rowView && controller.deckView.superview === controller.rowView)
            #expect(controller.deckView.documentViewer === viewer)
            #expect(viewer.hasOcclusionObserver)
            #expect(viewer.hasArrivalObserver)

            try viewer.startRecording(to: recordingURL, wallClock: false, touches: false)
            store.isRecording = true
            #expect(viewer.isRecording)

            controller.hide()
            #expect(!viewer.hasDisplayLink)
            #expect(!viewer.hasModifierMonitor)
            #expect(viewer.activeDeviceCapabilities.isEmpty)

            controller.close()
            #expect(controller.viewerPanel.contentView == nil)
            #expect(!viewer.hasOcclusionObserver)
            #expect(!viewer.hasArrivalObserver)
            #expect(!viewer.hasDisplayLink)
            #expect(!viewer.hasModifierMonitor)
            #expect(!viewer.isRecording)
            #expect(!store.isRecording)
        }

        // Any async recorder cleanup task finishes without holding the ViewerView.
        await eventually { weakViewer == nil }
        #expect(weakViewer == nil)
    }

    private func keyEvent(_ type: NSEvent.EventType, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: 0
        )!
    }

    @Test func keyUpDoesNotEmitOrphanWhenTextFieldConsumedKeyDown() throws {
        let field = Layer(name: "Field", kind: .textField, properties: [.size: .size(Size2(width: 390, height: 60))])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [field]
        let keyboardA = PatchNode(kind: "keyboard", position: .zero, inputs: ["key": .text("a")])
        let input = PatchNode(kind: "textInput", position: .zero, layerID: field.id)
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [keyboardA, input]))
        let view = ViewerView(store: DocumentStore(package: DocumentPackage(document: document)))
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutSubtreeIfNeeded()
        func run() { for _ in 0..<4 { view.advance(by: 1.0 / 60.0) } }
        func held() -> Bool { view.runtime.outputValue(PortRef(node: keyboardA.id, port: "down"))?.boolValue == true }
        run()

        // Tap the field to start editing.
        view.runtime.send(.touchDown(Point2(x: 50, y: 30)))
        run()
        view.runtime.send(.touchUp(Point2(x: 50, y: 30)))
        run()
        #expect(view.runtime.isEditingText)

        // Typing 'a' is consumed by the text field; releasing 'a' must NOT send an orphan .keyUp
        // to the runtime (verified by both runtime state and needsAnotherFrame staying false).
        view.keyDown(with: keyEvent(.keyDown, "a"))
        run()
        #expect(!held())
        #expect(!view.runtime.needsAnotherFrame)
        view.keyUp(with: keyEvent(.keyUp, "a"))
        #expect(!view.runtime.needsAnotherFrame)

        // Outside text editing, normal keyDown + keyUp toggles the Keyboard patch cleanly.
        view.runtime.send(.touchDown(Point2(x: 50, y: 400)))
        run()
        view.runtime.send(.touchUp(Point2(x: 50, y: 400)))
        run()
        #expect(!view.runtime.isEditingText)
        view.keyDown(with: keyEvent(.keyDown, "a"))
        run()
        #expect(held())
        view.keyUp(with: keyEvent(.keyUp, "a"))
        run()
        #expect(!held())
    }

    @Test func exportRecordingReplacesAtomicallyAndPreservesExistingOnFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export-rec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appendingPathComponent("Prototype.mov")
        try Data("existing-movie".utf8).write(to: destination)

        // Failure with missing source must throw and preserve existing destination untouched.
        let missing = dir.appendingPathComponent("missing.mov")
        #expect(throws: (any Error).self) {
            try ViewerPanelController.exportRecording(from: missing, to: destination)
        }
        #expect(try Data(contentsOf: destination) == Data("existing-movie".utf8))

        // Valid source atomically replaces destination and removes source.
        let source = dir.appendingPathComponent("temp-recording.mov")
        try Data("new-movie".utf8).write(to: source)
        try ViewerPanelController.exportRecording(from: source, to: destination)
        #expect(try Data(contentsOf: destination) == Data("new-movie".utf8))
        #expect(!FileManager.default.fileExists(atPath: source.path))
    }
}

/// The Viewer's Resizable mode: the window is the screen at its size in points, and takes
/// any shape, except while a recording keeps the size it began with.
@MainActor @Suite struct ResizableViewerWindowTests {
    private func content(_ controller: ViewerPanelController) -> NSSize {
        controller.viewerPanel.contentRect(forFrameRect: controller.viewerPanel.frame).size
    }

    @Test func theWindowIsTheScreenAtItsPointsAndFollowsUndo() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        store.setResizable()
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        store.resizeScreen(to: Size2(width: 700, height: 500), live: false)
        undo.endUndoGrouping()

        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.update(document: store.runtimeDocument, restartToken: store.restartToken, shown: false)
        #expect(content(controller) == NSSize(width: 700, height: 500))

        // Undone, the window comes back to the old screen's points, not a scaled copy.
        undo.undo()
        controller.update(document: store.runtimeDocument, restartToken: store.restartToken, shown: false)
        #expect(content(controller) == NSSize(width: 402, height: 874))
    }

    @Test func aRecordingKeepsTheWindowsShape() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        store.setResizable()
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        controller.update(document: store.runtimeDocument, restartToken: store.restartToken, shown: false)
        let panel = controller.viewerPanel
        let asked = NSSize(width: 900, height: 300)
        #expect(controller.windowWillResize(panel, to: asked) == asked)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("resizable-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.viewerView.startRecording(to: url, wallClock: false, touches: false)
        let kept = controller.windowWillResize(panel, to: asked)
        #expect(kept != asked)
        let size = panel.contentRect(forFrameRect: NSRect(origin: .zero, size: kept)).size
        // The screen's proportions, 402 × 874.
        #expect(abs(size.width / size.height - 402.0 / 874.0) < 0.01)
    }
}
