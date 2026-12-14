import AppKit
import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct ViewModeTests {
    private func makeStore() -> (DocumentStore, UndoManager) {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    @Test func workspaceTogglesFollowTheActiveMode() {
        let store = DocumentStore()
        store.setShowsCanvasForThisWindow(true)
        store.setShowsPatchesForThisWindow(true)
        #expect(store[surface: .canvas] && store[surface: .patches])

        store.setViewMode(.agent)
        #expect(!store[surface: .canvas] && !store[surface: .patches])
        store[surface: .canvas].toggle()
        #expect(store.agentPane?.surface == .canvas)
        store[surface: .patches].toggle()
        #expect(!store[surface: .canvas] && store[surface: .patches])
        store[surface: .canvas] = false
        #expect(store.agentPane?.surface == .patches)

        store.setViewMode(.design)
        #expect(store[surface: .canvas] && store[surface: .patches])
        store.setViewMode(.agent)
        store[surface: .patches].toggle()
        #expect(store.agentPane == nil)
    }

    @Test func defaultModeIsDesignAndSwitchingPreservesEverything() {
        let (store, undo) = makeStore()
        #expect(store.viewMode == .design)
        #expect(store.agentPane == nil)

        var containerID: LayerID!
        var childID: LayerID!
        step(undo) {
            containerID = store.addLayer(.view, frame: CGRect(x: 20, y: 20, width: 300, height: 240), name: "Card")
            childID = store.addLayer(.text, frame: CGRect(x: 12, y: 12, width: 120, height: 28), name: "Title", into: containerID)
        }
        store.open(containerID)
        store.selectedLayers = [childID]
        store.assistantReferences = [AssistantReference(.view(childID))]
        store.showsQuickPrompt = true
        let focusBefore = store.assistantFocusRequest
        let docSnapshot = store.fullDocument
        let selectionBefore = store.selectedNodes

        // Switch to Agent mode: preserves document, selection, level, Viewer, refs, undo stack.
        store.setViewMode(.agent)
        #expect(store.viewMode == .agent)
        #expect(!store.showsQuickPrompt)
        #expect(store.assistantFocusRequest == focusBefore + 1)
        #expect(store.fullDocument == docSnapshot)
        #expect(store.selectedNodes == selectionBefore)
        #expect(store.openView == containerID)
        #expect(store.showsViewer)
        #expect(store.assistantReferences.map(\.target) == [.view(childID)])
        #expect(undo.canUndo)

        // Switch back to Design mode: everything still intact and undoable.
        store.setViewMode(.design)
        #expect(store.viewMode == .design)
        #expect(store.selectedNodes == selectionBefore)
        #expect(store.openView == containerID)

        undo.undo()
        #expect(store.document.layer(containerID) == nil)
        #expect(store.openView == nil)
        undo.redo()
        #expect(store.document.layer(containerID) != nil)
    }

    @Test func viewModeAndAgentPaneAreNotSavedInDocument() throws {
        let store = DocumentStore()
        let id = store.addLayer(.view, frame: CGRect(x: 10, y: 10, width: 100, height: 100), name: "Box")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let baselineData = try encoder.encode(store.package.document)

        store.setViewMode(.agent)
        store.summonAgentPane(AgentPane(surface: .canvas, title: "Box", layerIDs: [id]))
        let inAgentModeData = try encoder.encode(store.package.document)
        #expect(inAgentModeData == baselineData)

        let decoded = try JSONDecoder().decode(PaperModel.Document.self, from: inAgentModeData)
        let reopened = DocumentStore(package: DocumentPackage(document: decoded))
        #expect(reopened.viewMode == .design)
        #expect(reopened.agentPane == nil)
    }

    @Test func switchingModesMidRunShowsLiveEditsAndProducesEditSummary() async throws {
        let (store, undo) = makeStore()
        store.setViewMode(.agent)
        let transport = FakeTransport()
        let session = AssistantSession(store: store) { transport }

        await session.send("Make a card that grows when tapped")
        #expect(session.isWorking)

        // Start live-streaming an edit batch in Agent mode.
        let batch = AssistantToolboxTests.cardBatch
        step(undo) {
            transport.onMessage?(["type": "tool_start", "useId": "u1", "name": "edit_document"])
            transport.onMessage?(["type": "tool_item", "useId": "u1", "name": "edit_document", "item": batch[0]])
        }
        #expect(store.document.screen.children.map(\.name) == ["Card"])

        // Switch to Design mode mid-run: session keeps streaming and edits continue landing live.
        store.setViewMode(.design)
        #expect(session.isWorking)

        step(undo) {
            for op in batch.dropFirst() {
                transport.onMessage?(["type": "tool_item", "useId": "u1", "name": "edit_document", "item": op])
            }
            transport.onMessage?([
                "type": "tool_call", "id": "call-1", "useId": "u1", "name": "edit_document",
                "input": ["operations": batch],
            ])
            transport.onMessage?(["type": "text", "delta": "Built an expandable card."])
            transport.onMessage?(["type": "done"])
        }

        #expect(!session.isWorking)
        #expect(store.document.graph.patches.count == 4)

        // Both the edit action chip and the final checkpoint card carry structured EditSummary.
        let actionEntry = try #require(session.entries.first(where: { $0.kind == .action }))
        let actionSummary = try #require(actionEntry.editSummary)
        #expect(actionSummary.addedViews.map(\.name) == ["Card"])
        #expect(actionSummary.addedPatches.count == 4)
        #expect(actionSummary.addedCables == 4)

        let changesEntry = try #require(session.entries.last(where: { $0.kind == .changes }))
        let summary = try #require(changesEntry.changes?.summary)
        #expect(summary.addedViews.map(\.name) == ["Card"])
        #expect(summary.addedPatches.count == 4)
        #expect(summary.addedCables == 4)
        #expect(summary.preferredSurface == .patches)
        #expect(summary.headline.contains("Card"))
        #expect(summary.detailMetrics.contains("+1 view"))
        #expect(summary.detailMetrics.contains("+4 patches"))
        #expect(summary.detailMetrics.contains("+4 cables"))

        // Switch back to Agent mode and expand the inline card into the real Patch Editor.
        store.setViewMode(.agent)
        store.summonAgentPane(for: summary, surface: .patches, entryID: changesEntry.id)
        #expect(store.agentPane?.surface == .patches)
        #expect(store.agentPane?.sourceEntryID == changesEntry.id)
        #expect(!store.selectedNodes.isEmpty)
        #expect(store.patchFocusRequest > 0)
    }

    @Test func editSummaryDiffCapturesPropertyEditsAndNestedContainerLevel() {
        let store = DocumentStore()
        let cardID = store.addLayer(.view, frame: CGRect(x: 20, y: 40, width: 320, height: 220), name: "Card")
        let titleID = store.addLayer(.text, frame: CGRect(x: 16, y: 16, width: 200, height: 28), name: "Title", into: cardID)
        let before = store.fullDocument

        // Modify only the nested Title view and add a sibling Subtitle inside Card.
        store.setProperty(.opacity, of: titleID, to: .number(0.8))
        let subtitleID = store.addLayer(.text, frame: CGRect(x: 16, y: 50, width: 200, height: 22), name: "Subtitle", into: cardID)
        let after = store.fullDocument

        let summary = AssistantSession.EditSummary.diff(from: before, to: after, registry: store.registry)
        #expect(summary.addedViews.map(\.name) == ["Subtitle"])
        #expect(summary.modifiedViews.map(\.name) == ["Title"])
        // Unchanged parent Card is not falsely flagged as modified.
        #expect(!summary.modifiedViews.contains(where: { $0.name == "Card" }))
        #expect(summary.targetLevel == cardID)
        #expect(summary.touchedLayerIDs == [titleID, subtitleID])
        #expect(summary.preferredSurface == .canvas)
        #expect(summary.hasVisualChanges)
        #expect(!summary.hasGraphChanges)
    }

    @Test func summonAgentPaneScopesLevelTogglesAndPrunesOnUndo() {
        let (store, undo) = makeStore()
        store.setViewMode(.agent)

        var cardID: LayerID!
        step(undo) {
            cardID = store.addLayer(.view, frame: CGRect(x: 20, y: 40, width: 320, height: 200), name: "Card")
        }
        let before = store.fullDocument
        var badgeID: LayerID!
        step(undo) {
            badgeID = store.addLayer(.view, frame: CGRect(x: 10, y: 10, width: 48, height: 24), name: "Badge", into: cardID)
        }
        let summary = AssistantSession.EditSummary.diff(from: before, to: store.fullDocument, registry: store.registry)
        let entryID = UUID()

        // Open on Patches: steps into Card's level and frames Badge's view patch.
        store.summonAgentPane(for: summary, surface: .patches, entryID: entryID)
        #expect(store.agentPane?.surface == .patches)
        #expect(store.openView == cardID)
        #expect(store.patchFocusRequest == 1)
        #expect(!store.patchFocusNodes.isEmpty)

        // Clicking Canvas on the same card switches surface in place and focuses Canvas.
        let canvasFocusBefore = store.canvasFocusRequest
        store.summonAgentPane(for: summary, surface: .canvas, entryID: entryID)
        #expect(store.agentPane?.surface == .canvas)
        #expect(store.canvasFocusRequest == canvasFocusBefore + 1)
        #expect(store.selectedLayers == [badgeID])

        // Undo removes Badge: pruneSelection drops Badge from agentPane without crashing.
        undo.undo()
        #expect(store.agentPane != nil)
        #expect(store.agentPane?.layerIDs.contains(badgeID) == false)

        // Clicking Canvas on the same card again toggles the summoned pane closed.
        store.summonAgentPane(for: summary, surface: .canvas, entryID: entryID)
        #expect(store.agentPane == nil)
    }

    @Test func anEditToARootPatchOpensTheRootFromInsideAContainer() {
        let (store, undo) = makeStore()
        store.setViewMode(.agent)
        var cardID: LayerID!
        var node: NodeID!
        step(undo) { node = store.addPatch("switch") }
        step(undo) {
            cardID = store.addLayer(.view, frame: CGRect(x: 20, y: 40, width: 320, height: 200), name: "Card")
            _ = store.addLayer(.view, frame: CGRect(x: 10, y: 10, width: 48, height: 24), name: "Badge", into: cardID)
        }
        #expect(store.document.graph.node(node)?.home == nil)

        // Inside Card, a card for the root patch alone goes back out to the root.
        store.open(cardID)
        #expect(store.openView == cardID)
        store.summonAgentPane(AgentPane(surface: .patches, title: "Switch", nodeIDs: [node]))
        #expect(store.openView == nil)
        #expect(store.agentPane?.level == nil)
        #expect(store.selectedNodes == [node])
    }

    @Test func pickingViewFromViewerReferencesItInComposer() {
        let store = DocumentStore()
        let heroID = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 300, height: 200), name: "Hero")

        // In Agent mode: picks view into assistantReferences, clears pick mode, focuses composer (no Quick Prompt).
        store.setViewMode(.agent)
        store.isPickingViewerView = true
        let focusBefore = store.assistantFocusRequest

        store.pickLayerFromViewer(heroID)
        #expect(store.selectedLayers == [heroID])
        #expect(store.assistantReferences.map(\.target) == [.view(heroID)])
        #expect(!store.isPickingViewerView)
        #expect(store.assistantFocusRequest == focusBefore + 1)
        #expect(!store.showsQuickPrompt)

        // Picking the same view again does not duplicate the chip.
        store.pickLayerFromViewer(heroID)
        #expect(store.assistantReferences.count == 1)

        // In Design mode: picking opens Quick Prompt as before.
        store.setViewMode(.design)
        store.pickLayerFromViewer(heroID)
        #expect(store.showsQuickPrompt)
    }

    @Test func addToAssistantInAgentModeLeavesDesignSidebarAlone() {
        let store = DocumentStore()
        let boxID = store.addLayer(.view, frame: CGRect(x: 10, y: 10, width: 80, height: 80), name: "Box")
        store.sidebarMode = .views
        store.showsSidebar = false
        store.setViewMode(.agent)
        store.selectedLayers = [boxID]
        let focusBefore = store.assistantFocusRequest

        store.addToAssistant()
        #expect(store.assistantReferences.map(\.target) == [.view(boxID)])
        #expect(store.assistantFocusRequest == focusBefore + 1)
        #expect(store.sidebarMode == .views)
        #expect(!store.showsSidebar)
    }

    @Test func viewerPlacementDefaultsPerModeAndIsNotSavedInDocument() throws {
        let store = DocumentStore()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let baseline = try encoder.encode(store.package.document)

        // Default: docked in both modes, with Design's Inspector beside the docked Viewer.
        #expect(store.viewMode == .design)
        #expect(store.designViewerPlacement == .docked)
        #expect(store.agentViewerPlacement == .docked)
        #expect(store.isViewerDocked)
        #expect(store.showsDockedViewerPane)

        store.setViewMode(.agent)
        #expect(store.isViewerDocked)
        #expect(!store.showsDockedViewerPane)
        #expect(store.showsAgentInspector)
        #expect(store.agentSidebarTab == .viewer)
        #expect(store.isViewerVisibleInDock)

        // Detach in Agent mode and Design mode: each mode keeps its own choice.
        store.setViewerPlacement(.floating)
        #expect(store.agentViewerPlacement == .floating)
        #expect(!store.isViewerDocked)
        // Detaching from Viewer with no Canvas/Patches pane collapses the right sidebar.
        #expect(!store.showsAgentInspector)

        store.setViewMode(.design)
        #expect(store.designViewerPlacement == .docked)
        store.setViewerPlacement(.floating)
        #expect(store.designViewerPlacement == .floating)
        #expect(!store.showsDockedViewerPane)
        store.setViewerPlacement(.docked)
        #expect(store.designViewerPlacement == .docked)
        #expect(store.isViewerDocked)
        #expect(store.isViewerVisibleInDock)

        // Switching back to Agent respects its detached state.
        store.setViewMode(.agent)
        #expect(store.agentViewerPlacement == .floating)
        #expect(!store.isViewerDocked)

        // Never persisted to Document JSON.
        #expect(try encoder.encode(store.package.document) == baseline)
    }

    @Test func agentRightSidebarCoordinatesViewerAttachDetachAndRecordingLock() {
        let store = DocumentStore()
        let boxID = store.addLayer(.view, frame: CGRect(x: 10, y: 10, width: 100, height: 100), name: "Card")
        store.setViewMode(.agent)
        #expect(store.isViewerDocked)
        #expect(store.showsAgentInspector)
        #expect(store.agentSidebarTab == .viewer)

        // Switching to Inspector hides the docked Viewer without hiding the Viewer preference.
        store.agentSidebarTab = .inspector
        #expect(store.showsViewer)
        #expect(!store.isViewerVisibleInDock)
        #expect(!store.isViewerVisible)

        // Explicitly showing Viewer brings the docked Viewer tab back forward.
        store.setViewerVisible(true)
        #expect(store.showsAgentInspector)
        #expect(store.agentSidebarTab == .viewer)
        #expect(store.isViewerVisibleInDock)

        // With Canvas open beside chat, detaching switches the right sidebar to Inspector.
        store.summonAgentPane(AgentPane(surface: .canvas, title: "Card", layerIDs: [boxID]))
        store.setViewerPlacement(.floating)
        #expect(store.showsAgentInspector)
        #expect(store.agentSidebarTab == .inspector)

        // Recording locks placement changes until finished.
        store.isRecording = true
        store.setViewerPlacement(.docked)
        #expect(store.agentViewerPlacement == .floating)
        store.isRecording = false
        store.setViewerPlacement(.docked)
        #expect(store.agentViewerPlacement == .docked)
        #expect(store.agentSidebarTab == .viewer)
    }

    @Test func viewerPanelControllerReparentsLiveRowBetweenFloatingAndDockedWithoutReset() async throws {
        let store = DocumentStore()
        let tool = store.addTool(named: "Feel")
        _ = store.addControl(PatchKind.slider, to: tool, label: "Speed")
        store.setResizable()

        weak var weakViewer: ViewerView?
        do {
            let controller = ViewerPanelController(store: store, live: false)
            let viewer = controller.viewerView
            let runtimeID = ObjectIdentifier(viewer.runtime)
            viewer.usesDevice = false
            weakViewer = viewer

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 820),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 420, height: 820))
            window.contentView = stage

            // Starts floating with solo tools on the trailing edge.
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken,
                shown: false, tools: true, docked: false, dockVisible: false
            )
            #expect(controller.viewerPanel.contentView === controller.rowView)
            #expect(!controller.rowView.isDocked)
            #expect(controller.rowView.toolsPlacement == .trailing)

            // Attach to docked stage: exact same ViewerView & Runtime move in, solo tools move below.
            controller.attachDock(stage)
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken,
                shown: true, tools: true, docked: true, dockVisible: true
            )
            stage.layoutSubtreeIfNeeded()
            controller.rowView.layoutSubtreeIfNeeded()

            #expect(controller.rowView.superview === stage)
            #expect(controller.viewerPanel.contentView == nil)
            #expect(!controller.viewerPanel.isVisible)
            #expect(controller.rowView.isDocked)
            #expect(controller.rowView.toolsPlacement == .bottom)
            #expect(controller.rowView.tools.frame.minY == 0)
            #expect(controller.deckView.frame.minY >= controller.rowView.tools.frame.maxY)
            #expect(controller.viewerView === viewer)
            #expect(ObjectIdentifier(controller.viewerView.runtime) == runtimeID)

            // Detach back to floating: exact same ViewerView & Runtime return, solo tools back to trailing.
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken,
                shown: false, tools: true, docked: false, dockVisible: false
            )
            #expect(controller.viewerPanel.contentView === controller.rowView)
            #expect(!controller.rowView.isDocked)
            #expect(controller.rowView.toolsPlacement == .trailing)
            #expect(controller.viewerView === viewer)
            #expect(ObjectIdentifier(controller.viewerView.runtime) == runtimeID)

            controller.detachDock(stage)
            controller.close()
            window.contentView = nil
        }

        await eventually { weakViewer == nil }
        #expect(weakViewer == nil)
    }

    @Test func dockedIPhone18ProUsesScaledContinuousRoundedCorners() {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 820),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 390, height: 820))
        window.contentView = stage

        controller.attachDock(stage)
        // Default: iPhone 18 Pro renders inside the 3D titanium frame, with scaled continuous corners on the screen layer.
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true, showsDeviceFrame: true
        )
        stage.layoutSubtreeIfNeeded()
        controller.rowView.layoutSubtreeIfNeeded()

        let framedScale = controller.viewerView.frame.height / CGFloat(DeviceTemplate.iPhone18Pro.size.height)
        let expectedFramed = CGFloat(DeviceTemplate.iPhone18Pro.cornerRadius) * framedScale
        #expect(controller.deckView.hasFramedCell)
        #expect(controller.viewerView.layer?.cornerCurve == .continuous)
        #expect(controller.viewerView.layer?.masksToBounds == true)
        #expect(abs((controller.viewerView.layer?.cornerRadius ?? 0) - expectedFramed) < 0.5)

        // With the 3D frame turned off, docked iPhone 18 Pro falls back to rounded corners on deckView.
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true, showsDeviceFrame: false
        )
        controller.rowView.layoutSubtreeIfNeeded()
        let scale = controller.deckView.frame.height / CGFloat(DeviceTemplate.iPhone18Pro.size.height)
        let expected = CGFloat(DeviceTemplate.iPhone18Pro.cornerRadius) * scale
        #expect(!controller.deckView.hasFramedCell)
        #expect(controller.deckView.layer?.cornerCurve == .continuous)
        #expect(controller.deckView.layer?.masksToBounds == true)
        #expect(abs((controller.deckView.layer?.cornerRadius ?? 0) - expected) < 0.5)

        // Switching to MacBook Pro clears the phone corner radius.
        store.setDevice(.macBookPro)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true, showsDeviceFrame: true
        )
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(controller.deckView.layer?.cornerRadius == 0)
        #expect(controller.viewerView.layer?.cornerRadius == 0)

        // Switching back to iPhone 18 Pro and detaching resets deck corners when unframed.
        store.setDevice(.iPhone18Pro)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false, showsDeviceFrame: false
        )
        #expect(controller.deckView.layer?.cornerRadius == 0)
        #expect(controller.deckView.layer?.masksToBounds == false)

        // Floating with the frame on, as people get it by default: the phone draws its own
        // corners, so the row is square and the screen keeps its rounded ones.
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false, showsDeviceFrame: true
        )
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(controller.deckView.hasFramedCell)
        #expect(controller.deckView.layer?.cornerRadius == 0)
        #expect(controller.viewerView.screenCornerRadius > 0)
        #expect(controller.viewerView.layer?.masksToBounds == true)

        controller.detachDock(stage)
        window.contentView = nil
    }

    // MARK: Variations in a grid

    @Test func variationsTakeWhicheverGridDrawsThemLargest() {
        let phone: CGFloat = 402.0 / 874.0
        let four = Array(repeating: phone, count: 4)
        // A tall, narrow pane: two by two beats a strip of four by half again.
        let tall = ViewerDeckView.bestGrid(shapes: four, in: NSSize(width: 554, height: 938), chrome: 28)
        let strip = ViewerDeckView.prototypeHeight(shapes: four, columns: 4, in: NSSize(width: 554, height: 938), chrome: 28)
        #expect(tall.columns == 2)
        #expect(tall.prototypeHeight > strip * 1.4)
        // A wide one keeps one row.
        #expect(ViewerDeckView.bestGrid(shapes: four, in: NSSize(width: 1600, height: 700), chrome: 28).columns == 4)
        // Three in a tall pane: two above, one centred below.
        let three = ViewerDeckView.bestGrid(shapes: Array(four.prefix(3)), in: NSSize(width: 554, height: 938), chrome: 28)
        #expect(three.columns == 2)
        #expect(ViewerDeckView.rows([1, 2, 3], columns: 2) == [[1, 2], [3]])
        // What the grid is said to need fits where it was asked for.
        let size = ViewerDeckView.contentSize(shapes: four, columns: tall.columns, prototypeHeight: tall.prototypeHeight, chrome: 28)
        #expect(size.width <= 554 && size.height <= 938)
        // Nothing to arrange is still a size, not a crash.
        #expect(ViewerDeckView.bestGrid(shapes: [], in: NSSize(width: 10, height: 10), chrome: 0).columns == 1)
    }

    @Test func aDockedViewerShowsVariationsTwoByTwoInANarrowPaneAndOneRowFloating() {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        for id in ["a", "b", "c"] {
            store.viewerDeck.add(ViewerSlot(id: id, title: id, store: DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))))
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 1000),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 600, height: 1000))
        window.contentView = stage
        controller.attachDock(stage)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, slots: store.viewerDeck.slots, docked: true, dockVisible: true
        )
        stage.layoutSubtreeIfNeeded()
        controller.rowView.layoutSubtreeIfNeeded()
        controller.deckView.layoutSubtreeIfNeeded()

        #expect(controller.deckView.columns == 2)
        let frames = controller.deckView.allCells.map(\.frame)
        #expect(frames.count == 4)
        // Two rows of two, and every phone the same size.
        #expect(Set(frames.map { $0.minY.rounded() }).count == 2)
        #expect(Set(frames.map { $0.height.rounded() }).count == 1)
        #expect(frames.allSatisfy { controller.deckView.bounds.contains($0) })
        // The rows fill the deck: no strip of backdrop lost to rounding.
        let union = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
        #expect(abs(union.height - controller.deckView.bounds.height) < 1)
        #expect(abs(union.width - controller.deckView.bounds.width) < 1)

        // Floating, the row is one strip again.
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, slots: store.viewerDeck.slots, docked: false, dockVisible: false
        )
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(controller.deckView.columns == nil)

        controller.detachDock(stage)
        window.contentView = nil
    }

    // MARK: Recording with an attached Viewer

    @Test func theModeStaysPutWhileRecordingWhenEitherModeAttachesTheViewer() {
        let store = DocumentStore()
        #expect(store.agentViewerPlacement == .docked)
        store.isRecording = true
        #expect(!store.canSwitchViewMode)
        // Agent mode would move the floating Viewer into the sidebar mid-movie.
        store.setViewMode(.agent)
        #expect(store.viewMode == .design)

        // With both modes floating, nothing moves, so the mode may change.
        store.isRecording = false
        store.setViewerPlacement(.floating)
        store.setViewMode(.agent)
        store.setViewerPlacement(.floating)
        store.isRecording = true
        #expect(store.canSwitchViewMode)
        store.setViewMode(.design)
        #expect(store.viewMode == .design)
        store.isRecording = false
    }

    @Test func anAttachedViewerHoldsItsSizeWhileRecordingAndStopsWhenPutAway() async throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        var offered: URL?
        controller.offerRecording = { offered = $0 }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 820),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 390, height: 820))
        window.contentView = stage
        func update(visible: Bool) {
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken,
                shown: true, docked: true, dockVisible: visible
            )
            stage.layoutSubtreeIfNeeded()
            controller.rowView.layoutSubtreeIfNeeded()
        }
        controller.attachDock(stage)
        update(visible: true)
        let started = controller.deckView.frame.size
        #expect(started.width > 1 && started.height > 1)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dock-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.viewerView.startRecording(to: url, wallClock: false, touches: false)
        store.isRecording = true

        // The pane narrows: the movie keeps the size it began with.
        window.setContentSize(NSSize(width: 300, height: 600))
        stage.frame = NSRect(x: 0, y: 0, width: 300, height: 600)
        update(visible: true)
        #expect(controller.deckView.frame.size == started)

        // Another tab in front: the recording ends and is offered, not left filming a pause.
        update(visible: false)
        #expect(!store.isRecording)
        #expect(await eventually { offered != nil })
        #expect(!controller.viewerView.isRecording)

        // Over, the prototype fits its narrower pane again.
        update(visible: true)
        #expect(controller.deckView.frame.size != started)
        #expect(controller.deckView.frame.width <= 300)

        controller.detachDock(stage)
        window.contentView = nil
    }

    @Test func showAllPatchesOpensTheGraphInAgentMode() {
        let (store, _) = makeStore()
        // In Design mode the graph is always there: only the fit is asked for.
        let fit = store.fitRequest
        store.showAllPatches()
        #expect(store.agentPane == nil)
        #expect(store.fitRequest == fit + 1)

        // In Agent mode the summoned pane opens on Patches, from closed or from the Canvas.
        store.setViewMode(.agent)
        var before = store.fitRequest
        store.showAllPatches()
        #expect(store.agentPane?.surface == .patches)
        #expect(store.fitRequest > before)
        store.setAgentPaneSurface(.canvas)
        before = store.fitRequest
        store.showAllPatches()
        #expect(store.agentPane?.surface == .patches)
        #expect(store.fitRequest > before)
    }

    @Test func aGraphOpenedByShowAllPatchesFitsAllOfIt() {
        let (store, _) = makeStore()
        // In Design mode the graph is already there: none is made for it.
        store.showAllPatches()
        #expect(!store.takeGraphOpensFitted())

        // In Agent mode the pane it opens makes a graph, which takes the request once.
        store.setViewMode(.agent)
        store.showAllPatches()
        _ = PatchEditorView(store: store)
        #expect(!store.takeGraphOpensFitted())

        // The pane already on Patches: its graph fits itself as asked; none is made.
        store.showAllPatches()
        #expect(!store.takeGraphOpensFitted())
    }

    // MARK: Edit summaries and components

    private func storeWithComponent() throws -> (DocumentStore, UndoManager, ComponentID) {
        let (store, undo) = makeStore()
        var component: ComponentID?
        step(undo) {
            let box = store.addLayer(.view, frame: CGRect(x: 20, y: 20, width: 200, height: 120), name: "Box")
            store.selectedLayers = [box]
            component = store.createComponentFromSelection(named: "Badge")
        }
        return (store, undo, try #require(component))
    }

    @Test func aChangeToAComponentAloneIsSummarizedByName() throws {
        let (store, undo, component) = try storeWithComponent()
        let before = store.fullDocument
        store.enterComponent(component)
        step(undo) {
            _ = store.addLayer(.text, frame: CGRect(x: 8, y: 8, width: 120, height: 24), name: "Count")
        }
        store.exitComponent()

        // Seen from the document, only the component's definition changed.
        let summary = AssistantSession.EditSummary.diff(from: before, to: store.fullDocument, registry: store.registry)
        #expect(!summary.isEmpty)
        #expect(summary.addedViews.isEmpty && summary.modifiedViews.isEmpty)
        #expect(summary.modifiedComponents == ["Badge"])
        #expect(summary.headline == "Updated component Badge")
        #expect(summary.detailMetrics.contains("1 component edited"))
        #expect(summary.preferredSurface == .canvas)
    }

    @Test func editsInsideAnOpenComponentAreItemizedThereAndThePaneGoesBackIn() throws {
        let (store, undo, component) = try storeWithComponent()
        store.enterComponent(component)
        let before = store.fullDocument
        var added: LayerID?
        step(undo) {
            added = store.addLayer(.text, frame: CGRect(x: 8, y: 8, width: 120, height: 24), name: "Count")
        }
        let count = try #require(added)

        // Step and turn summaries come from one place, itemized inside the open component.
        let session = AssistantSession(store: store) { FakeTransport() }
        let summary = session.editSummary(from: before)
        #expect(summary.scopePath == [component])
        #expect(summary.addedViews.map(\.name) == ["Count"])
        #expect(summary.touchedLayerIDs == [count])
        // The open component's own definition is not counted a second time.
        #expect(!summary.hasComponentChanges)

        // Out of the component, the card's Canvas button goes back in and selects what changed.
        store.exitComponent()
        store.setViewMode(.agent)
        store.summonAgentPane(for: summary, surface: .canvas, entryID: UUID())
        #expect(store.scope == component)
        #expect(store.agentPane?.layerIDs == [count])
        #expect(store.selectedLayers == [count])
    }

    // MARK: Review fixes

    @Test func anAttachedViewerWakesWhenItsPaneJoinsTheWindowAfterBeingAttached() {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        // SwiftUI makes the pane's view, and attaches it, before the view is in a window.
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 390, height: 820))
        stage.onWindowChange = { [weak controller, weak stage] in
            guard let controller, let stage else { return }
            controller.dockWindowChanged(stage)
        }
        controller.attachDock(stage)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true
        )
        #expect(!controller.viewerView.hasDisplayLink)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 820),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = stage
        // In the window now: the prototype runs without waiting for another update.
        #expect(controller.viewerView.hasDisplayLink)

        controller.detachDock(stage)
        window.contentView = nil
    }

    @Test func theToolsTrayHoldsStillWhileAnAttachedRowIsRecorded() throws {
        let store = DocumentStore()
        let tool = store.addTool(named: "Feel")
        _ = store.addControl(PatchKind.slider, to: tool, label: "Speed")
        store.viewerDeck.add(ViewerSlot(id: "a", title: "A", store: DocumentStore()))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 820),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 600, height: 820))
        window.contentView = stage
        controller.attachDock(stage)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, slots: store.viewerDeck.slots, tools: true, docked: true, dockVisible: true
        )
        stage.layoutSubtreeIfNeeded()
        let deck = controller.deckView
        #expect(deck.showsBottomTools)
        let height = deck.currentBottomToolsHeight

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tray-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try controller.viewerView.startRecording(to: url, wallClock: false, touches: false)
        deck.onBottomToolsResize?(height + 60)
        #expect(deck.currentBottomToolsHeight == height)

        controller.detachDock(stage)
        window.contentView = nil
    }

    @Test func pickingStopsWhenTheViewerGoesOutOfSight() {
        let store = DocumentStore()
        store.setViewMode(.agent)
        store.isPickingViewerView = true
        store.agentSidebarTab = .inspector
        #expect(!store.isPickingViewerView)

        store.setViewerVisible(true)
        store.isPickingViewerView = true
        store.setViewerVisible(false)
        #expect(!store.isPickingViewerView)

        // Floating, the Viewer is still in sight: picking goes on.
        store.setViewerVisible(true)
        store.isPickingViewerView = true
        store.setViewerPlacement(.floating)
        #expect(store.isPickingViewerView)
    }

    @Test func aViewInsideAnOpenComponentIsPickedAsTheDefinitionWritesIt() throws {
        let (store, undo, component) = try storeWithComponent()
        store.enterComponent(component)
        var added: LayerID?
        step(undo) {
            added = store.addLayer(.view, frame: CGRect(x: 20, y: 20, width: 80, height: 60), name: "Dot")
        }
        let dot = try #require(added)
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        let viewer = controller.viewerView
        viewer.usesDevice = false
        controller.update(document: store.runtimeDocument, restartToken: store.restartToken, shown: false)
        viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)

        let map = try #require(viewer.runtime.inspectionMap)
        let shown = map(dot)
        #expect(shown != dot)
        let tree = viewer.runtime.resolved
        let found = try #require(tree.find(shown))
        let transform = try #require(tree.transform(toRootFrom: shown))
        let center = CGPoint(x: found.size.width / 2, y: found.size.height / 2).applying(transform)
        #expect(viewer.pickCandidate(at: Point2(x: center.x, y: center.y)) == dot)
    }

    @Test func aPatchFocusAndALevelFitInOneUpdateKeepTheFocus() {
        let coordinator = PatchEditorRepresentable.Coordinator()
        // Opening the level and framing what changed there arrive together: the focus wins.
        var asked = coordinator.take(fit: 1, focus: 1)
        #expect(!asked.fit && asked.focus)
        asked = coordinator.take(fit: 1, focus: 1)
        #expect(!asked.fit && !asked.focus)
        asked = coordinator.take(fit: 2, focus: 1)
        #expect(asked.fit && !asked.focus)
    }

    @Test func aCardDoesNotMoveWhereTheAgentIsBuildingWhileABatchIsOpen() throws {
        let (store, undo) = makeStore()
        var card: LayerID!
        var title: LayerID!
        step(undo) {
            card = store.addLayer(.view, frame: CGRect(x: 20, y: 20, width: 300, height: 240), name: "Card")
            title = store.addLayer(.text, frame: CGRect(x: 12, y: 12, width: 120, height: 28), name: "Title", into: card)
        }
        store.setViewMode(.agent)
        let pane = AgentPane(surface: .patches, title: "Title", layerIDs: [title], level: card)
        store.open(nil)

        // The agent's batch is open: its next patches go where the editor is, so nothing moves.
        #expect(store.beginTransaction())
        store.summonAgentPane(pane)
        #expect(store.openView == nil)
        #expect(store.agentPane != nil)
        store.endTransaction("Assistant Edit")

        // Between batches the pane goes to the edit.
        store.summonAgentPane(pane)
        #expect(store.openView == card)
    }

    @Test func aCanvasCardDoesNotOpenALevelWhileABatchIsOpen() throws {
        let (store, undo) = makeStore()
        var card: LayerID!
        var title: LayerID!
        step(undo) {
            card = store.addLayer(.view, frame: CGRect(x: 20, y: 20, width: 300, height: 240), name: "Card")
            title = store.addLayer(.text, frame: CGRect(x: 12, y: 12, width: 120, height: 28), name: "Title", into: card)
        }
        store.setViewMode(.agent)
        store.open(nil)
        let pane = AgentPane(surface: .canvas, title: "Title", layerIDs: [title], level: card)

        // Selecting the title would open the card: while the batch is open nothing moves.
        #expect(store.beginTransaction())
        store.summonAgentPane(pane)
        #expect(store.openView == nil)
        #expect(!store.selectedLayers.contains(title))
        #expect(store.agentPane?.surface == .canvas)
        store.endTransaction("Assistant Edit")

        store.summonAgentPane(pane)
        #expect(store.selectedLayers == [title])
        #expect(store.openView == card)
    }

    @Test func aPaneLeavingItsWindowDoesNotTakeTheViewerFromTheNewOne() {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        func stageInWindow() -> (DockedViewerStageView, NSWindow) {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 390, height: 820),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 390, height: 820))
            stage.onWindowChange = { [weak controller, weak stage] in
                guard let controller, let stage else { return }
                controller.dockWindowChanged(stage)
            }
            window.contentView = stage
            return (stage, window)
        }
        let (old, oldWindow) = stageInWindow()
        controller.attachDock(old)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true
        )
        // SwiftUI makes the new pane before it takes the old one down.
        let (new, newWindow) = stageInWindow()
        controller.attachDock(new)
        #expect(controller.viewerView.isDescendant(of: new))

        oldWindow.contentView = nil
        #expect(controller.viewerView.isDescendant(of: new))
        #expect(controller.viewerView.hasDisplayLink)

        controller.detachDock(new)
        newWindow.contentView = nil
    }

    @Test func whatAsksForTheGraphOpensThePatchesPaneInAgentMode() async throws {
        let (store, undo) = makeStore()
        var node: NodeID!
        var layer: LayerID!
        step(undo) {
            node = store.addPatch("switch")
            layer = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 80, height: 80), name: "Glow")
        }
        store.setViewMode(.agent)

        // Show in Graph, a cable's other end, what drives a value.
        store.summonAgentPane(AgentPane(surface: .canvas, title: "Glow", layerIDs: [layer]))
        store.revealInGraph(node)
        #expect(store.agentPane?.surface == .patches)
        #expect(store.agentPane?.nodeIDs == Set([node!]))

        // Edit Shader: its code opens under the graph.
        store.summonAgentPane(AgentPane(surface: .canvas, title: "Glow", layerIDs: [layer]))
        store.editingShader = layer
        #expect(store.agentPane?.surface == .patches)

        // The Library is asked for once the Patches pane is there.
        store.setAgentPaneSurface(.canvas)
        let asked = store.libraryRequest
        store.requestPatchLibrary()
        #expect(store.agentPane?.surface == .patches)
        #expect(store.libraryRequest == asked)
        for _ in 0..<50 where store.libraryRequest == asked {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.libraryRequest == asked + 1)

        // Already on Patches, the pane stays and the patch is picked in it.
        let pane = store.agentPane
        store.revealInGraph(node)
        #expect(store.agentPane == pane)
        #expect(store.selectedNodes == [node])
        #expect(!store.bringGraphIntoView())

        // In Design mode nothing is summoned.
        store.setViewMode(.design)
        store.agentPane = nil
        store.revealInGraph(node)
        #expect(store.agentPane == nil)
        #expect(!store.bringGraphIntoView(title: "Glow", layerIDs: [layer]))
        #expect(store.agentPane == nil)
    }

    @Test func aRestoredWindowComesBackInItsModeWithItsPlacements() {
        let store = DocumentStore()
        store.restoreWindowState(viewMode: .agent, designPlacement: .docked, agentPlacement: .floating)
        #expect(store.viewMode == .agent)
        #expect(store.viewerPlacement == .floating)
        store.setViewMode(.design)
        #expect(store.viewerPlacement == .docked)

        // A window with nothing to restore opens as a new one does.
        let fresh = DocumentStore()
        fresh.restoreWindowState(viewMode: .design, designPlacement: .docked, agentPlacement: .docked)
        #expect(fresh.viewMode == .design && fresh.viewerPlacement == .docked)
    }

    @Test func theFloatingViewerCanJoinAFullScreenWindow() {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        #expect(controller.viewerPanel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(controller.viewerPanel.collectionBehavior.contains(.moveToActiveSpace))
    }

    @Test func showingViewsOnTheCanvasSelectsThemOrOpensThePane() throws {
        let (store, undo) = makeStore()
        var added: LayerID?
        step(undo) { added = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 80, height: 80), name: "Glow") }
        let layer = try #require(added)
        store.selectedLayers = []

        store.showOnCanvas([layer], title: "Glow")
        #expect(store.selectedLayers == [layer])
        #expect(store.agentPane == nil)

        store.setViewMode(.agent)
        store.showOnCanvas([layer], title: "Glow")
        #expect(store.agentPane?.surface == .canvas)
        #expect(store.agentPane?.layerIDs == [layer])
    }

    @Test func summariesCoverReordersRemovedCablesAndTheDocumentOutsideAComponent() throws {
        // A reorder alone is a change to the views that moved.
        let (store, undo, component) = try storeWithComponent()
        var first: LayerID!
        var second: LayerID!
        step(undo) {
            first = store.addLayer(.view, frame: CGRect(x: 0, y: 300, width: 40, height: 40), name: "First")
            second = store.addLayer(.view, frame: CGRect(x: 0, y: 360, width: 40, height: 40), name: "Second")
        }
        var before = store.fullDocument
        step(undo) { store.reorderLayer(first, by: 1) }
        var summary = AssistantSession.EditSummary.diff(from: before, to: store.fullDocument, registry: store.registry)
        #expect(Set(summary.modifiedViews.map(\.name)) == ["First", "Second"])
        _ = second

        // A cable taken away frames the patches it joined.
        var a: NodeID!
        var b: NodeID!
        step(undo) {
            a = store.addPatch("switch")
            b = store.addPatch("spring")
            _ = store.connect(from: PortRef(node: a, port: "on"), to: PortRef(node: b, port: "target"))
        }
        before = store.fullDocument
        step(undo) { store.disconnect(input: PortRef(node: b, port: "target")) }
        summary = AssistantSession.EditSummary.diff(from: before, to: store.fullDocument, registry: store.registry)
        #expect(summary.removedCables == 1)
        #expect(summary.touchedNodeIDs.isSuperset(of: [a, b]))

        // Inside a component, a change to the document itself is still on the card.
        before = store.fullDocument
        step(undo) { _ = store.addLayer(.view, frame: CGRect(x: 0, y: 420, width: 40, height: 40), name: "Outside") }
        store.enterComponent(component)
        summary = AssistantSession.EditSummary.diff(
            from: before, to: store.fullDocument, scopePath: store.scopePath, registry: store.registry
        )
        #expect(summary.documentChanged && !summary.isEmpty)
        #expect(summary.headline == "Updated the document")
        #expect(summary.detailMetrics.contains("document edited"))
    }

    @Test func aComponentMadeOrDeletedThisStepIsSummarizedWhereItsViewsCanBeFound() throws {
        let (store, undo) = makeStore()
        let before = store.fullDocument
        var made: ComponentID?
        step(undo) {
            let box = store.addLayer(.view, frame: CGRect(x: 20, y: 20, width: 200, height: 120), name: "Box")
            store.selectedLayers = [box]
            made = store.createComponentFromSelection(named: "Badge")
        }
        let component = try #require(made)
        store.enterComponent(component)
        // The component is not in the document before: itemized from the document instead.
        var summary = AssistantSession.EditSummary.diff(
            from: before, to: store.fullDocument, scopePath: store.scopePath, registry: store.registry
        )
        #expect(summary.scopePath.isEmpty)
        #expect(summary.addedComponents == ["Badge"])

        // Deleting the open one is counted (built by hand: the store keeps one in use).
        let withComponent = store.fullDocument
        var without = withComponent
        without.components.removeAll { $0.id == component }
        summary = AssistantSession.EditSummary.diff(
            from: withComponent, to: without, scopePath: store.scopePath, registry: store.registry
        )
        #expect(summary.scopePath.isEmpty)
        #expect(summary.removedComponentCount == 1)
    }

    @Test func previewingAScreenBringsAnAttachedViewerForward() {
        let store = DocumentStore()
        store.setViewMode(.agent)
        store.agentSidebarTab = .inspector
        #expect(!store.isViewerVisible)
        store.preview(from: nil)
        #expect(store.agentSidebarTab == .viewer && store.isViewerVisible)
    }

    // MARK: Second review fixes

    @Test func takingAWiredPatchAwayIsARemovalNotACableChange() {
        let (store, undo) = makeStore()
        var a: NodeID!
        var b: NodeID!
        step(undo) {
            a = store.addPatch("switch")
            b = store.addPatch("spring")
            _ = store.connect(from: PortRef(node: a, port: "on"), to: PortRef(node: b, port: "target"))
        }
        let before = store.fullDocument
        step(undo) { store.deletePatches([b]) }
        let summary = AssistantSession.EditSummary.diff(from: before, to: store.fullDocument, registry: store.registry)
        #expect(summary.removedPatchCount == 1)
        #expect(summary.removedCables == 0)
        #expect(summary.headline == "Removed 1 patch")
    }

    @Test func aPaneKeepsWhatItShowsWhileThePersonEditsOutsideItsComponent() throws {
        let (store, undo, component) = try storeWithComponent()
        store.enterComponent(component)
        var added: LayerID?
        step(undo) {
            added = store.addLayer(.text, frame: CGRect(x: 8, y: 8, width: 120, height: 24), name: "Count")
        }
        let count = try #require(added)
        store.setViewMode(.agent)
        store.summonAgentPane(AgentPane(surface: .canvas, title: "Count", layerIDs: [count]))
        #expect(store.agentPane?.scopePath == [component])

        // Out of the component, an edit to the document does not empty the pane.
        store.exitComponent()
        step(undo) { _ = store.addLayer(.view, frame: CGRect(x: 0, y: 500, width: 40, height: 40), name: "Elsewhere") }
        #expect(store.agentPane?.layerIDs == [count])

        // Switching its surface goes back in to what it shows.
        store.setAgentPaneSurface(.patches)
        #expect(store.scope == component)
    }

    @Test func aFreshPaneCarriesOutOnlyTheLatestOfAFocusAndAFit() {
        let store = DocumentStore()
        #expect(!store.patchFocusIsLatest && !store.canvasFocusIsLatest)
        store.requestFocusPatches([NodeID()])
        store.requestFocusCanvas()
        #expect(store.patchFocusIsLatest && store.canvasFocusIsLatest)
        // A fit since (a card with only removals, Fit, opening a level) is what a new pane does.
        store.requestFitPatches()
        store.requestFitCanvas()
        #expect(!store.patchFocusIsLatest && !store.canvasFocusIsLatest)

        // A Canvas made afresh after that fit does not zoom to the old focus.
        let canvas = CanvasView(store: store)
        canvas.focusRequestIsDone(store.canvasFocusRequest)
        canvas.update(
            document: store.document, selection: [], tool: .select,
            fitRequest: store.canvasFitRequest, focusRequest: store.canvasFocusRequest
        )
        #expect(!canvas.isFocusPending)
    }

    @Test func anAttachedPaneLeavingItsWindowIsAMoveForItsViewers() async {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 820),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 390, height: 820))
        window.contentView = stage
        controller.attachDock(stage)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, docked: true, dockVisible: true
        )
        #expect(!controller.viewerView.isReparenting)

        // SwiftUI takes the pane out of the window before dismantling it.
        window.contentView = nil
        #expect(controller.viewerView.isReparenting)
        #expect(await eventually { !controller.viewerView.isReparenting })
        controller.detachDock(stage)
    }
}
