import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// The design tool operations an agent edits with, and what `get_document` tells of them.
@MainActor
@Suite struct ToolboxDesignToolTests {
    func edit(_ store: DocumentStore, _ operations: [[String: Any]]) -> (errors: [String], created: [String: String]) {
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        return ((answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }, answer["created"] as? [String: String] ?? [:])
    }

    func card() -> DocumentStore {
        let store = DocumentStore()
        let built = edit(store, [
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card", "properties": ["width": 200, "height": 120, "cornerRadius": 16]],
            ["op": "add_patch", "kind": "spring", "ref": "spring", "name": "Lift", "inputs": ["response": 0.5]],
            ["op": "connect", "from": "spring", "output": "value", "to": "card", "input": "opacity"],
        ])
        #expect(built.errors == [])
        return store
    }

    @Test func aToolIsMadeListedAndShown() throws {
        let store = card()
        store.showsTools = false
        store.showsViewer = false
        let made = edit(store, [["op": "add_design_tool", "name": "Card", "ref": "tool", "controls": [
            ["kind": "slider", "label": "Corners", "ref": "corners", "drives": [["to": "card", "input": "cornerRadius"]]],
            ["kind": "spring", "label": "Feel", "drives": [["to": "Lift", "input": "response"], ["to": "Lift", "input": "damping"]]],
            ["kind": "graph", "label": "Lift", "drives": [["to": "card", "input": "opacity"]]],
        ]]])
        #expect(made.errors == [])
        #expect(made.created["tool"] != nil && made.created["corners"] != nil)
        #expect(store.showsTools && store.showsViewer)
        #expect(store.tools.first?.controls.count == 3)

        let read = AssistantToolbox(store: store).call("get_document", input: [:]).text
        let answer = try #require(try JSONSerialization.jsonObject(with: Data(read.utf8)) as? [String: Any])
        let tools = try #require(answer["design_tools"] as? [[String: Any]])
        let controls = try #require(tools.first?["controls"] as? [[String: Any]])
        #expect(controls.map { $0["label"] as? String } == ["Corners", "Feel", "Lift"])
        #expect(controls[0]["value"] as? Int == 16)
        #expect(controls[0]["max"] as? Int == 32)
        #expect((controls[0]["drives"] as? [String])?.first?.hasSuffix(".cornerRadius") == true)
        // The graph went into the spring's cable.
        #expect(controls[2]["from"] as? String != nil)

        // A later batch tunes it by the ref and the tool's name, then reorders and renames.
        let tuned = edit(store, [
            ["op": "set_inputs", "patch": "corners", "inputs": ["value": 24]],
            ["op": "update_design_tool", "tool": "card", "name": "Card feel", "order": ["Feel", "corners"]],
        ])
        #expect(tuned.errors == [])
        #expect(store.tools.first?.name == "Card feel")
        #expect(store.tools.first.map { $0.controls.prefix(2).map { store.document.graph.node($0)!.name } } == ["Feel", "Corners"])

        // Removing it keeps the tuned values, and the graph leaves its cable whole.
        #expect(edit(store, [["op": "remove_design_tool", "tool": "tool"]]).errors == [])
        #expect(store.tools.isEmpty)
        #expect(store.document.screen.flattened.first { $0.name == "Card" }?.value(.cornerRadius) == .number(24))
        let lift = try #require(store.document.graph.patches.first { $0.kind == "spring" })
        #expect(store.document.graph.connections.contains { $0.from == PortRef(node: lift.id, port: "value") })
        #expect(store.document.graph.patches.allSatisfy { !PatchKind.controls.contains($0.kind) })
    }

    @Test func badControlsAreRefusedAndLeaveNothing() {
        let store = card()
        let before = store.document
        let refused = edit(store, [
            ["op": "add_design_tool", "name": "A", "controls": [["kind": "knob"]]],
            ["op": "add_design_tool", "name": "B", "controls": [["label": "No kind"]]],
            ["op": "add_design_tool", "name": "C", "controls": [["kind": "slider", "drives": [["to": "card", "input": "nope"]]]]],
            ["op": "add_design_tool", "name": "D", "controls": [["kind": "slider", "inputs": ["min": 5, "max": 1]]]],
            ["op": "add_design_tool", "name": "E", "controls": [["kind": "slider", "inputs": ["min": "nan"]]]],
            ["op": "add_design_tool", "name": "F", "controls": [["kind": "picker", "inputs": ["options": " , "]]]],
            ["op": "add_design_tool", "name": "G", "controls": [["kind": "slider", "drives": [["to": "card", "input": "opacity"]]]]],
            ["op": "update_design_tool", "tool": "nope"],
            ["op": "add_design_tool", "name": "H", "controls": "slider"],
        ])
        #expect(refused.errors.count == 9, "\(refused.errors)")
        #expect(refused.errors[0].contains("slider"))
        #expect(refused.errors[6].contains("cable"))
        #expect(store.document == before)
    }

    @Test func removingWithoutKeepingPutsTheOldValueBack() {
        let store = card()
        #expect(edit(store, [
            ["op": "add_design_tool", "name": "T", "controls": [["kind": "slider", "ref": "s", "drives": [["to": "card", "input": "cornerRadius"]]]]],
            ["op": "set_inputs", "patch": "s", "inputs": ["value": 30]],
            ["op": "update_design_tool", "tool": "T", "remove": ["s"], "keep_values": false],
        ]).errors == [])
        #expect(store.tools.first?.controls.isEmpty == true)
        #expect(store.document.screen.flattened.first { $0.name == "Card" }?.value(.cornerRadius) == .number(16))
    }
}

@MainActor
@Suite struct ToolboxDesignToolReviewTests {
    func edit(_ store: DocumentStore, _ operations: [[String: Any]]) -> [String] {
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        return (answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
    }

    @Test func aControlThatCannotGoInIsRefusedAndAGraphNeverRewires() {
        let store = DocumentStore()
        #expect(edit(store, [
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card"],
            ["op": "add_patch", "kind": "spring", "ref": "a", "name": "A"],
            ["op": "add_patch", "kind": "spring", "ref": "b", "name": "B"],
            ["op": "connect", "from": "a", "output": "value", "to": "card", "input": "opacity"],
            ["op": "connect", "from": "b", "output": "value", "to": "card", "input": "scale"],
        ]) == [])
        let before = store.document
        let errors = edit(store, [
            ["op": "add_design_tool", "name": "T", "controls": [["kind": "slider", "drives": [["to": "card", "input": "fill"]]]]],
            ["op": "add_design_tool", "name": "T", "controls": [["kind": "graph", "drives": [["to": "card", "input": "opacity"], ["to": "card", "input": "scale"]]]]],
            ["op": "add_design_tool", "name": "T", "controls": [["kind": "graph", "from": ["from": "b", "output": "value"], "drives": [["to": "card", "input": "opacity"]]]]],
            ["op": "add_design_tool", "name": "T", "controls": [["kind": "graph", "from": ["from": "b", "output": "value"], "drives": [["to": "card", "input": "cornerRadius"]]]]],
        ])
        #expect(errors.count == 4, "\(errors)")
        #expect(errors.first?.contains("gives a number") == true)
        #expect(store.document == before)
        // A graph in a cable that carries no number would change what arrives.
        #expect(edit(store, [
            ["op": "add_view", "kind": "text", "name": "Label", "ref": "label"],
            ["op": "add_patch", "kind": "switch", "ref": "on", "name": "On"],
            ["op": "connect", "from": "on", "output": "on", "to": "label", "input": "text"],
        ]) == [])
        let wired = store.document
        let refused = edit(store, [["op": "add_design_tool", "name": "T", "controls": [["kind": "graph", "drives": [["to": "label", "input": "text"]]]]]])
        #expect(refused.first?.contains("carries a bool") == true, "\(refused)")
        #expect(store.document == wired)
        // Watching what is there is fine.
        #expect(edit(store, [["op": "add_design_tool", "name": "T", "controls": [
            ["kind": "graph", "from": ["from": "a", "output": "value"], "drives": [["to": "card", "input": "opacity"]]],
        ]]]) == [])
    }
}
