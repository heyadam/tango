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

    /// Docked, the pane keeps its size and the screen has handles of its own: a drag of an
    /// edge resizes the screen, centred, as one undo step. Showing it edits nothing.
    @Test func theDockedScreenIsResizedByItsHandlesInsideThePane() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        store.setResizable()
        store.resizeScreen(to: Size2(width: 300, height: 500), live: false)
        undo.endUndoGrouping()
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 900),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 600, height: 900))
        window.contentView = stage
        controller.attachDock(stage)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true
        )
        controller.rowView.layoutSubtreeIfNeeded()

        // At its size in points, centred, with handles on its edges; nothing edited.
        let handles = controller.rowView.screenHandles
        #expect(controller.resizesDockedScreen)
        #expect(!handles.isHidden)
        #expect(controller.deckView.frame.size == NSSize(width: 300, height: 500))
        #expect(store.fullDocument.screen.value(.size).sizeValue == Size2(width: 300, height: 500))
        let screen = handles.screenFrame
        #expect(handles.convert(screen, to: controller.rowView) == controller.deckView.frame)

        // The right edge dragged 50 to the right: the screen grows by 100, both sides.
        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: handles.convert(point, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        let grip = NSPoint(x: screen.maxX + 2, y: screen.midY)
        #expect(handles.edges(at: grip) == .right)
        #expect(handles.hitTest(handles.convert(grip, to: controller.rowView)) === handles)
        #expect(handles.hitTest(handles.convert(NSPoint(x: screen.midX, y: screen.midY), to: controller.rowView)) == nil)
        undo.beginUndoGrouping()
        handles.mouseDown(with: event(.leftMouseDown, grip))
        handles.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: grip.x + 25, y: grip.y)))
        handles.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: grip.x + 50, y: grip.y)))
        handles.mouseUp(with: event(.leftMouseUp, NSPoint(x: grip.x + 50, y: grip.y)))
        undo.endUndoGrouping()
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(store.fullDocument.screen.value(.size).sizeValue == Size2(width: 400, height: 500))
        #expect(controller.deckView.frame.size == NSSize(width: 400, height: 500))
        #expect(stage.frame.size == NSSize(width: 600, height: 900))

        // One step back undoes the whole drag.
        undo.undo()
        #expect(store.fullDocument.screen.value(.size).sizeValue == Size2(width: 300, height: 500))

        // Hidden mid-drag (a recording began), the drag ends: its edit is ended and a later
        // drag of the mouse changes nothing.
        var ended = 0
        let end = handles.onEnd
        handles.onEnd = { ended += 1; end?() }
        undo.beginUndoGrouping()
        handles.mouseDown(with: event(.leftMouseDown, NSPoint(x: handles.screenFrame.maxX + 2, y: handles.screenFrame.midY)))
        #expect(handles.isDragging)
        handles.isHidden = true
        #expect(!handles.isDragging)
        #expect(ended == 1)
        let held = store.fullDocument.screen.value(.size).sizeValue
        handles.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: handles.screenFrame.maxX + 40, y: handles.screenFrame.midY)))
        #expect(store.fullDocument.screen.value(.size).sizeValue == held)
        undo.endUndoGrouping()
        handles.onEnd = end
        handles.isHidden = false


        // Never drawn larger than the stage (in whole points), nor smaller than 200 points.
        let view = NSSize(width: 300, height: 500), points = Size2(width: 300, height: 500)
        let limit = NSSize(width: 564.5, height: 868.5)
        #expect(DockedScreenHandles.size(for: [.right, .top], from: view, size: points, scale: 1,
                                         dx: 1000, dy: 1000, limit: limit) == Size2(width: 564, height: 868))
        #expect(DockedScreenHandles.size(for: .left, from: view, size: points, scale: 1,
                                         dx: 1000, dy: 0, limit: limit) == Size2(width: 200, height: 500))
        // A side the drag does not move keeps its size, even under the smallest.
        #expect(DockedScreenHandles.size(for: .bottom, from: NSSize(width: 184, height: 400),
                                         size: Size2(width: 184, height: 400), scale: 1,
                                         dx: 30, dy: -10, limit: limit) == Size2(width: 184, height: 420))
        // Drawn at half its size, the smallest is 200 of the screen's points (100 drawn).
        #expect(DockedScreenHandles.size(for: .right, from: NSSize(width: 756, height: 491),
                                         size: Size2(width: 1512, height: 982), scale: 0.5,
                                         dx: -1000, dy: 0, limit: NSSize(width: 800, height: 600)) == Size2(width: 200, height: 982))
        // Drawn at half its size, a drag of 10 points moves 40 of the screen's.
        #expect(DockedScreenHandles.size(for: .right, from: NSSize(width: 756, height: 491),
                                         size: Size2(width: 1512, height: 982), scale: 0.5,
                                         dx: 10, dy: 50, limit: NSSize(width: 800, height: 600)) == Size2(width: 1552, height: 982))

        // Not in Resizable mode: no handles.
        undo.beginUndoGrouping()
        store.setDevice(.iPhone18Pro)
        undo.endUndoGrouping()
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true, showsDeviceFrame: false
        )
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(!controller.resizesDockedScreen)
        #expect(handles.isHidden)
    }

    /// A screen larger than the pane is drawn smaller. Dragged, it keeps that scale, so every
    /// step moves the edge with the pointer; the side not dragged keeps its points; and nothing
    /// jumps when it is let go. A stack cabled from the screen's size follows in the same step.
    @Test func aScaledDownDockedScreenFollowsThePointerFromTheFirstStep() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        store.setResizable()
        store.resizeScreen(to: Size2(width: 402, height: 874), live: false)
        let layout = try #require(try JSONSerialization.jsonObject(with: Data(AssistantPrompt.layoutExample.utf8)) as? [[String: Any]])
        #expect(!AssistantToolbox(store: store).call("edit_document", input: ["operations": layout]).isError)
        let content = try #require(store.document.screen.flattened.first { $0.name == "Content" }).id
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
        window.contentView = stage
        controller.attachDock(stage)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true
        )
        controller.rowView.layoutSubtreeIfNeeded()
        let handles = controller.rowView.screenHandles
        let start = handles.screenFrame
        // 874 points tall in a stage 568 tall: drawn smaller.
        let scale = start.height / 874
        #expect(scale < 1)

        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: handles.convert(point, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        // The bottom edge dragged up, in steps: both edges move by the step, the width is as
        // drawn, and the screen keeps its 402 points across.
        let grip = NSPoint(x: start.midX, y: start.minY - 2)
        #expect(handles.edges(at: grip) == .bottom)
        handles.mouseDown(with: event(.leftMouseDown, grip))
        for step in 1...5 {
            let dy = CGFloat(step) * 10
            handles.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: grip.x, y: grip.y + dy)))
            controller.rowView.layoutSubtreeIfNeeded()
            let frame = handles.screenFrame
            #expect(abs(frame.height - (start.height - dy * 2)) <= 1)
            #expect(abs(frame.minY - (start.minY + dy)) <= 1)
            #expect(abs(frame.width - start.width) <= 1)
            #expect(store.fullDocument.screen.value(.size).sizeValue.width == 402)
            // Resolved at once, the stack cabled from the screen's size included.
            let points = store.fullDocument.screen.value(.size).sizeValue
            #expect(Double(controller.viewerView.host.screenSize.height) == points.height)
            #expect(controller.viewerView.host.runtime.resolved.find(content)?.frame.height == CGFloat(points.height))
        }
        let before = handles.screenFrame
        handles.mouseUp(with: event(.leftMouseUp, NSPoint(x: grip.x, y: grip.y + 50)))
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true
        )
        controller.rowView.layoutSubtreeIfNeeded()
        // Let go, it stays where it is, at the same scale.
        #expect(abs(handles.screenFrame.height - before.height) <= 1)
        #expect(abs(handles.screenFrame.width - before.width) <= 1)
        let size = store.fullDocument.screen.value(.size).sizeValue
        #expect(size.width == 402)
        #expect(abs(CGFloat(size.height) - (start.height - 100) / scale) <= 2)

        // The pane made larger: the scale is let go and the screen fitted again.
        stage.setFrameSize(NSSize(width: 900, height: 1200))
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(handles.pinnedScale == nil)
        #expect(abs(handles.screenFrame.width - 402) <= 1)
    }

    /// The handles come back when the last variation closes, and when a recording ends.
    @Test func theDockedHandlesComeBackWhenTheScreenIsAloneAgain() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        store.setResizable()
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 900),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 600, height: 900))
        window.contentView = stage
        controller.attachDock(stage)
        store.viewerDeck.add(ViewerSlot(id: "a", title: "A", store: DocumentStore()))
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, slots: store.viewerDeck.slots, docked: true, dockVisible: true
        )
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(controller.rowView.screenHandles.isHidden)

        // The variation closed: one update brings the handles back.
        store.viewerDeck.close(id: "a")
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, slots: store.viewerDeck.slots, docked: true, dockVisible: true
        )
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(controller.rowView.resizesScreen)
        #expect(!controller.rowView.screenHandles.isHidden)
    }
}
