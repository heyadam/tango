import Foundation
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperEditor

/// Ways the agent tools and the store's undo went wrong, each held by a test.
@MainActor
@Suite struct ToolboxHardeningTests {
    private func edit(_ store: DocumentStore, _ operations: [[String: Any]]) -> (errors: [String], created: [String: String]) {
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        return ((answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }, answer["created"] as? [String: String] ?? [:])
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    // MARK: The store

    /// A drag that ends (the color picker's late `endInteractiveSoon`) while an assistant's
    /// batch is open belongs to the batch's undo step, not to a step of its own inside it.
    @Test func anInteractiveChangeEndingInsideATransactionIsPartOfIt() {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let start = store.fullDocument

        step(undo) { #expect(store.beginTransaction()) }
        step(undo) {
            store.beginInteractive()
            store.interactive { $0.screen.name = "Dragged" }
            store.endInteractive("Drag")
        }
        // Nothing of its own: an undo now would go back to before the drag, from inside the batch.
        #expect(undo.undoActionName != "Drag")
        step(undo) {
            store.apply("Add") { $0.screen.children.append(Layer.new(.view)) }
            store.endTransaction("Batch")
        }
        #expect(undo.undoActionName == "Batch")
        undo.undo()
        #expect(store.fullDocument == start)
    }

    /// The Inspector's dot for x and y together shows both ports in one undo step.
    @Test func showingSeveralPortsInATransactionIsOneUndoStep() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        step(undo) { _ = store.addLayer(.view, frame: CGRect(x: 10, y: 10, width: 80, height: 80)) }
        let layer = try #require(store.document.screen.children.first)
        let before = store.fullDocument
        step(undo) {
            store.transaction("Show Position Ports") {
                for input in [ViewInput(.x), ViewInput(.y)] { store.setPort(input, of: layer.id, shown: false) }
                for input in [ViewInput(.x), ViewInput(.y)] { store.setPort(input, of: layer.id, shown: true) }
            }
        }
        #expect(store.fullDocument != before)
        undo.undo()
        #expect(store.fullDocument == before)
    }

    /// A store let go stops listening for arriving web assets.
    @Test func aStoreThatGoesAwayIsNotKeptByItsObserver() {
        weak var gone: DocumentStore?
        do {
            let store = DocumentStore()
            store.keepsWebAssets = true
            gone = store
        }
        #expect(gone == nil)
        NotificationCenter.default.post(name: WebAssets.didArrive, object: nil)
    }

    // MARK: get_document

    /// A position or size that is not a number cannot make the answer unwritable.
    @Test func coordinatesThatAreNotNumbersStillDescribe() {
        let store = DocumentStore()
        var layer = Layer.new(.view)
        layer.properties[.position] = .point(Point2(x: .nan, y: 12))
        layer.properties[.size] = .size(Size2(width: .infinity, height: 40))
        let described = AssistantToolbox(store: store).describe(layer, in: store.document)
        #expect(JSONSerialization.isValidJSONObject(described))
        let properties = described["properties"] as? [String: Any]
        #expect(properties?["x"] is NSNull)
        #expect(properties?["y"] as? Double == 12)
        #expect(properties?["width"] is NSNull)
    }

    // MARK: edit_document

    @Test func aPatchKeptInsideTheScreenIsAtTheTopLevel() throws {
        let store = DocumentStore()
        let result = edit(store, [["op": "add_patch", "kind": "switch", "ref": "s", "inside": "screen"]])
        #expect(result.errors == [])
        let patch = try #require(store.document.graph.nodes.first { $0.kind == "switch" })
        #expect(patch.home == nil)
    }

    @Test func aRefToAPatchDeletedInTheSameBatchIsAnError() {
        let store = DocumentStore()
        let result = edit(store, [
            ["op": "add_patch", "kind": "switch", "ref": "s"],
            ["op": "add_patch", "kind": "spring", "ref": "spring"],
            ["op": "delete_patch", "patch": "s"],
            ["op": "connect", "from": "s", "output": "on", "to": "spring", "input": "target"],
        ])
        #expect(result.errors.count == 1)
        #expect(result.errors.first?.contains("was deleted") == true)
        #expect(store.document.graph.connections.isEmpty)
    }

    @Test func blankNamesAndMalformedNumbersAreRefused() throws {
        let store = DocumentStore()
        let result = edit(store, [
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card"],
            ["op": "rename_view", "view": "card", "name": "   "],
            ["op": "add_patch", "kind": "switch", "ref": "s"],
            ["op": "rename_patch", "patch": "s", "name": "\n"],
            ["op": "move_view", "view": "card", "index": "first"],
            ["op": "add_patch", "kind": "add", "input_count": "three"],
            ["op": "add_patch", "kind": "switch", "position": ["x": "left", "y": 0]],
        ])
        #expect(result.errors.count == 5)
        #expect(store.document.screen.children.first?.name == "Card")
        #expect(store.document.graph.nodes.filter { $0.kind == "add" }.isEmpty)
    }

    @Test func connectSaysWhyACableIsRefused() {
        let store = DocumentStore()
        let result = edit(store, [
            ["op": "add_patch", "kind": "switch", "ref": "s"],
            ["op": "connect", "from": "s", "output": "on", "to": "s", "input": "flip"],
        ])
        #expect(result.errors.count == 1)
        #expect(result.errors.first?.contains("its own input") == true)
    }

    /// A scene already at the limit can still have its objects changed; only adding one fails.
    @Test func aFullSceneCanStillBeChanged() throws {
        let store = DocumentStore()
        let objects: [[String: Any]] = (1...AssistantToolbox.mostSceneObjects).map { ["name": "o\($0)", "shape": "box"] }
        #expect(edit(store, [["op": "add_view", "kind": "scene", "name": "Stage", "objects": objects]]).errors == [])
        #expect(store.document.screen.children.first?.scene?.objects.count == AssistantToolbox.mostSceneObjects)

        #expect(edit(store, [["op": "set_scene", "view": "Stage", "objects": [["name": "o1", "x": 1]]]]).errors == [])
        let first = try #require(store.document.screen.children.first?.scene?.object(named: "o1"))
        #expect(first.values["x"] == .number(1))

        let more = edit(store, [["op": "set_scene", "view": "Stage", "objects": [["name": "extra", "shape": "sphere"]]]])
        #expect(more.errors.first?.contains("at most") == true)
        #expect(store.document.screen.children.first?.scene?.objects.count == AssistantToolbox.mostSceneObjects)
    }

    // MARK: Progress

    @Test func settingComponentInputsNamesTheView() {
        let line = AssistantProgress.operation(["op": "set_component_inputs", "view": "Toggle"])
        #expect(line.contains("Toggle"))
    }
}
