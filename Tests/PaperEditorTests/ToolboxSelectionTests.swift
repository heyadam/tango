import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// An agent's batch builds with commands told what to work on. The person's selection and the
/// view they have open are theirs: no step of a batch moves them, and only the end of the
/// batch selects what it made in the level they are looking at.
@MainActor
@Suite struct ToolboxSelectionTests {
    private func errors(of result: AssistantToolResult) -> [String] {
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        return (answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
    }

    /// Two screens; the second holds a card with two views in it. The person is inside the
    /// card with one of them selected.
    private func personInsideACard() throws -> (store: DocumentStore, card: LayerID, picked: LayerID) {
        let store = DocumentStore()
        _ = store.addScreen(name: "Home")
        let detail = try #require(store.addScreen(name: "Detail"))
        let card = try #require(store.addView(.view, name: "Card", into: detail))
        let first = try #require(store.addView(.view, name: "First", into: card))
        let picked = try #require(store.addView(.view, name: "Second", into: card))
        store.open(card)
        store.selectedLayers = [picked]
        return (store, card, picked)
    }

    @Test func noStepOfABatchMovesThePersonsSelectionOrOpenView() throws {
        let (store, card, picked) = try personInsideACard()
        let selection = store.selectedNodes
        #expect(store.openView == card && store.selectedLayers == [picked])

        let operations: [[String: Any]] = [
            ["op": "add_view", "kind": "screen", "name": "Third", "ref": "third"],
            ["op": "insert_component", "component": "Toggle", "ref": "toggle"],
            ["op": "insert_template", "template": "list section", "ref": "section"],
            ["op": "group_views", "views": ["First"], "name": "Wrapped", "ref": "wrapped"],
            ["op": "add_patch", "kind": "tap", "view": "Card", "ref": "tap"],
            ["op": "add_patch", "kind": "value", "ref": "spare"],
            ["op": "delete_patch", "patch": "spare"],
            ["op": "add_view", "kind": "view", "name": "Loose", "ref": "loose"],
            ["op": "move_view", "view": "loose", "parent": "Card"],
            ["op": "delete_view", "view": "loose"],
            ["op": "add_flow", "from": "Card", "to": "third"],
            ["op": "add_flow", "from": "Wrapped", "back": true],
            ["op": "add_comment", "text": "Taps", "patches": ["tap"]],
        ]
        let toolbox = AssistantToolbox(store: store)
        store.beginTransaction()
        let live = toolbox.beginEdit()
        for operation in operations {
            toolbox.apply(operation, to: live)
            #expect(store.selectedNodes == selection, "\(operation["op"]!)")
            #expect(store.openView == card, "\(operation["op"]!)")
        }
        let result = toolbox.finishEdit(live)
        store.endTransaction("Agent Edit")
        #expect(errors(of: result).isEmpty, "\(result.text)")
        #expect(store.openView == card)
        // Only what is in the open level is selected afterwards.
        #expect(store.selectedNodes.isSubset(of: Set(store.levelGraph.nodes.map(\.id))))

        // A view given no parent goes on the screen the batch added last, as it did when
        // adding a screen selected it; the person's selection did not move to say so.
        let third = try #require(store.screens.first { $0.name == "Third" })
        let toggle = try #require(store.document.screen.flattened.first { $0.component != nil && $0.name.hasPrefix("Toggle") })
        #expect(store.screen(holding: toggle.id)?.id == third.id)
        let section = try #require(store.document.screen.flattened.first { $0.name.hasPrefix("List Section") })
        #expect(store.screen(holding: section.id)?.id == third.id)
        #expect(store.document.layer(card)?.children.map(\.name) == ["Wrapped", "Second"])
        #expect(store.flows.count == 2)
        #expect(store.document.graph.comments.contains { $0.text == "Taps" })
    }

    @Test func eachToolboxStepLeavesThePersonsSelectionWhereItWasOnItsOwn() throws {
        // As separate calls, as an outside agent sends them, each one its own batch.
        let cases: [[String: Any]] = [
            ["op": "insert_component", "component": "Toggle"],
            ["op": "group_views", "views": ["First"]],
            ["op": "add_view", "kind": "screen", "name": "Another"],
            ["op": "add_patch", "kind": "tap", "view": "First"],
            ["op": "insert_template", "template": "list section"],
        ]
        for operation in cases {
            let (store, card, _) = try personInsideACard()
            let toolbox = AssistantToolbox(store: store)
            store.beginTransaction()
            let live = toolbox.beginEdit()
            let selection = store.selectedNodes
            toolbox.apply(operation, to: live)
            #expect(store.selectedNodes == selection, "\(operation["op"]!)")
            #expect(store.openView == card, "\(operation["op"]!)")
            _ = toolbox.finishEdit(live)
            store.endTransaction("Agent Edit")
            #expect(store.openView == card, "\(operation["op"]!)")
        }
    }

    @Test func aFailedInsertTakesTheLibraryComponentsItAdoptedBackOut() throws {
        let store = DocumentStore()
        let before = store.fullDocument.components
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "insert_component", "component": "Toggle", "properties": ["nonsense": 1]],
        ]])
        #expect(errors(of: result).count == 1)
        #expect(store.fullDocument.components == before)
        #expect(store.document.screen.children.isEmpty)
    }

    @Test func aFailedInsertInsideAComponentTakesWhatItAdoptedBackOut() throws {
        let store = DocumentStore()
        let body = store.addView(.view, name: "Body")
        store.selectedLayers = [body]
        _ = store.createComponentFromSelection(named: "Card")
        let card = try #require(store.fullDocument.components.first)
        store.enterComponent(card.id)
        let before = store.fullDocument
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "insert_component", "component": "Toggle", "properties": ["nonsense": 1]],
        ]])
        #expect(errors(of: result).count == 1)
        #expect(store.fullDocument == before)
        #expect(store.fullDocument.components.map(\.id) == [card.id])
    }
}
