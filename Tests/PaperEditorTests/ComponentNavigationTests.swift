import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperEditor

/// Going into a component and back out (spec 7.3): its graph is centered the first time, and
/// each graph is found again as the person left it, for as long as the document is open.
@MainActor @Suite struct ComponentNavigationTests {
    private func wheel(_ dx: Int32, _ dy: Int32, command: Bool = false) throws -> NSEvent {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: dy, wheel2: dx, wheel3: 0))
        if command { event.flags = .maskCommand }
        return try #require(NSEvent(cgEvent: event))
    }

    private func update(_ editor: PatchEditorView, _ store: DocumentStore) {
        editor.update(graph: store.levelGraph, selection: store.selectedNodes, reveal: store.revealNode)
    }

    @Test func goToBroadcastFindsTheNearestMatchingSourceAlongTheOpenPath() throws {
        let receiver = PatchNode(kind: "receive", inputs: ["name": .text("Accent")], valueType: .text)
        let wrongType = PatchNode(kind: "broadcast", position: Point2(x: 400, y: 0),
                                  inputs: ["name": .text("Accent")], valueType: .number)
        let nearest = PatchNode(kind: "broadcast", inputs: ["name": .text("Accent")], valueType: .text)
        let root = PatchNode(kind: "broadcast", inputs: ["name": .text("Accent")], valueType: .text)
        let inner = ComponentDefinition(name: "Inner", root: Layer(kind: .view),
                                        graph: Graph(nodes: [receiver, wrongType]))
        let outer = ComponentDefinition(name: "Outer", root: Layer(kind: .view, children: [inner.instance()]),
                                        graph: Graph(nodes: [nearest]))
        var document = PaperModel.Document(screen: Layer(kind: .screen, children: [outer.instance()]),
                                           graph: Graph(nodes: [root]))
        document.components = [inner, outer]
        let store = DocumentStore(package: DocumentPackage(document: document))
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        let path = [outer.id, inner.id]

        func goToBroadcast() throws {
            update(editor, store)
            let frame = try #require(editor.layoutFrame(of: receiver.id))
            let menu = try #require(editor.contextMenu(at: CGPoint(x: frame.midX, y: frame.minY + 10)))
            let action = try #require(menu.items.first { $0.title == "Go to Broadcast" })
            _ = action.target?.perform(action.action)
        }

        store.showScope(path)
        try goToBroadcast()
        #expect(store.scopePath == [outer.id])
        #expect(store.selectedNodes == [nearest.id])
        store.deleteSelectedPatches()

        store.showScope(path)
        #expect(store.selectedNodes == [receiver.id])
        try goToBroadcast()
        #expect(store.scopePath.isEmpty)
        #expect(store.selectedNodes == [root.id])
    }

    @Test func centersOnceAndRestoresBothGraphs() throws {
        let store = DocumentStore()
        let parent = store.addView(.view)
        store.open(parent)
        let button = ComponentLibrary.iOS("Button")
        store.insertComponent(button)
        let rootSelection = store.selectedNodes
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        // The person pans the parent's graph, so it is where they left it.
        editor.scrollWheel(with: try wheel(-40, 25))
        let parentPan = editor.panOffset

        store.enterComponent(button.id)
        update(editor, store)
        // The first visit centers the component's patches.
        let frames = store.levelGraph.nodes.compactMap { editor.layoutFrame(of: $0.id) }
        let content = frames.reduce(CGRect.null) { $0.union($1) }
        let zoom = editor.zoomScale
        #expect(abs(editor.panOffset.x + content.midX * zoom - editor.bounds.midX) < 1)
        #expect(abs(editor.panOffset.y + content.midY * zoom - editor.bounds.midY) < 1)

        let node = try #require(store.levelGraph.nodes.first)
        store.selectedNodes = [node.id]
        editor.scrollWheel(with: try wheel(0, 30, command: true))
        editor.scrollWheel(with: try wheel(25, -15))
        let componentPan = editor.panOffset
        let componentZoom = editor.zoomScale
        #expect(componentZoom != zoom)

        store.exitComponent()
        update(editor, store)
        #expect(store.openView == parent)
        #expect(store.selectedNodes == rootSelection)
        #expect(abs(editor.panOffset.x - parentPan.x) < 0.001)
        #expect(abs(editor.panOffset.y - parentPan.y) < 0.001)

        store.enterComponent(button.id)
        update(editor, store)
        editor.layout()
        #expect(store.selectedNodes == [node.id])
        #expect(abs(editor.panOffset.x - componentPan.x) < 0.001)
        #expect(abs(editor.panOffset.y - componentPan.y) < 0.001)
        #expect(editor.zoomScale == componentZoom)

        // A pane made afresh (another mode, the Agent pane) finds the same place.
        editor.rememberViewport()
        let reopened = PatchEditorView(store: store)
        reopened.frame = editor.frame
        #expect(reopened.panOffset == editor.panOffset)
    }

    @Test func aGraphNobodyMovedIsFramedAgainNotFrozen() throws {
        let store = DocumentStore()
        let button = ComponentLibrary.iOS("Button")
        store.insertComponent(button)
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        store.enterComponent(button.id)
        update(editor, store)
        store.exitComponent()
        update(editor, store)
        // Neither graph was panned or zoomed: nothing is kept for them.
        #expect(store.patchViewports.isEmpty)
    }

    @Test func fitWinsOverAPlaceWaitingForThePanesSize() throws {
        let store = DocumentStore()
        let button = ComponentLibrary.iOS("Button")
        store.insertComponent(button)
        store.enterComponent(button.id)
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        editor.scrollWheel(with: try wheel(300, 200))
        let moved = editor.panOffset
        editor.rememberViewport()

        // The pane comes back too small to frame anything, and the person asks for a fit.
        let reopened = PatchEditorView(store: store)
        reopened.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        store.requestFitPatches()
        reopened.frameContent()
        reopened.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        reopened.layout()
        #expect(reopened.panOffset != moved)
    }

    @Test func resizingKeepsTheRootGraphsCornerAndAComponentsMiddle() throws {
        let store = DocumentStore()
        store.addView(.view)
        let button = ComponentLibrary.iOS("Button")
        store.insertComponent(button)
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        editor.scrollWheel(with: try wheel(-20, 10))
        let rootPan = editor.panOffset
        editor.setFrameSize(NSSize(width: 840, height: 580))
        #expect(editor.panOffset == rootPan)

        store.enterComponent(button.id)
        update(editor, store)
        editor.scrollWheel(with: try wheel(-20, 10))
        let componentPan = editor.panOffset
        editor.setFrameSize(NSSize(width: 640, height: 480))
        #expect(abs(editor.panOffset.x - (componentPan.x - 100)) < 0.001)
        #expect(abs(editor.panOffset.y - (componentPan.y - 50)) < 0.001)
    }

    @Test func theAssistantEntersAtTheComponentsTopNotWhereThePersonLeftIt() throws {
        let store = DocumentStore()
        let body = store.addView(.view, name: "Body")
        store.selectedLayers = [body]
        _ = store.createComponentFromSelection(named: "Card")
        let card = try #require(store.fullDocument.components.first)

        store.enterComponent(card.id)
        let inner = store.addView(.view, name: "Inner")
        store.open(inner)
        #expect(store.openView == inner)
        store.exitComponent()

        let toolbox = AssistantToolbox(store: store)
        _ = toolbox.call("edit_document", input: ["operations": [["op": "enter_component", "component": "Card"]]])
        #expect(store.scope == card.id)
        #expect(store.openView == nil)
        #expect(store.selectedNodes.isEmpty)
        _ = toolbox.call("edit_document", input: ["operations": [["op": "exit_component"]]])
        #expect(store.scope == nil)
        #expect(store.openView == nil)

        // The person still goes back to where they were.
        store.enterComponent(card.id)
        #expect(store.openView == inner)
    }
}
