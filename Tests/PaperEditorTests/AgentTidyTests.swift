import AppKit
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// The `tidy_patches` operation: an agent's Tidy. Graphs are kept small: inside tests ELK
/// runs with no JIT.
@MainActor
@Suite struct AgentTidyTests {
    private func edit(_ store: DocumentStore, _ operations: [[String: Any]]) -> (result: AssistantToolResult, answer: [String: Any], errors: [String]) {
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        let errors = (answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
        return (result, answer, errors)
    }

    /// A screen with a card holding a dot, and a label; three patches piled on one spot in
    /// the screen's level and two in the card's, all given that spot, so nothing lays them out.
    private func piled() -> DocumentStore {
        let store = DocumentStore()
        let made = edit(store, [
            ["op": "add_view", "kind": "view", "name": "Card", "ref": "card"],
            ["op": "add_view", "kind": "ellipse", "name": "Dot", "parent": "card"],
            ["op": "add_view", "kind": "text", "name": "Label"],
            ["op": "add_patch", "kind": "value", "type": "number", "name": "One", "position": ["x": 0, "y": 0]],
            ["op": "add_patch", "kind": "add", "name": "Two", "position": ["x": 0, "y": 0]],
            ["op": "add_patch", "kind": "add", "name": "Three", "position": ["x": 0, "y": 0]],
            ["op": "connect", "from": "One", "output": "value", "to": "Two", "input": "a"],
            ["op": "connect", "from": "Two", "output": "result", "to": "Three", "input": "a"],
            ["op": "add_patch", "kind": "value", "type": "number", "name": "Inner", "inside": "card", "position": ["x": 0, "y": 0]],
            ["op": "add_patch", "kind": "add", "name": "Sum", "inside": "card", "position": ["x": 0, "y": 0]],
            ["op": "connect", "from": "Inner", "output": "value", "to": "Sum", "input": "a"],
        ])
        #expect(made.errors == [])
        return store
    }

    private func node(_ store: DocumentStore, _ name: String) -> PatchNode? {
        store.document.graph.nodes.first { store.title(for: $0) == name }
    }

    private func card(_ store: DocumentStore) -> LayerID? {
        store.document.screen.flattened.first { $0.name == "Card" }?.id
    }

    private func positions(_ store: DocumentStore) -> [NodeID: Point2] {
        Dictionary(uniqueKeysWithValues: store.document.graph.nodes.map { ($0.id, $0.position) })
    }

    private func frames(_ store: DocumentStore, _ level: LayerID? = nil) -> [NodeID: CGRect] {
        var frames: [NodeID: CGRect] = [:]
        for node in store.document.levelGraph(of: level).nodes {
            frames[node.id] = PatchLayout(node: node, ports: store.visiblePorts(for: node)).frame
        }
        return frames
    }

    private func expectTidy(_ store: DocumentStore, _ level: LayerID? = nil) {
        let metrics = store.patchLayoutMetrics(inLevel: level)
        #expect(metrics.overlaps == 0)
        #expect(metrics.offGrid == 0)
    }

    @Test func theScreensLevelIsTidiedPatchesGivenAPlaceIncluded() throws {
        let store = piled()
        #expect(store.patchLayoutMetrics(inLevel: nil).overlaps > 0)
        let inside = Dictionary(uniqueKeysWithValues: store.document.levelGraph(of: card(store)).nodes.map { ($0.id, $0.position) })
        let done = edit(store, [["op": "tidy_patches"]])
        #expect(done.errors == [])
        #expect(done.answer["applied"] as? Int == 1)
        #expect(done.answer["tidied"] as? [String] == ["the patches in the screen's level"])
        #expect(done.result.summary == "Tidied the patches in the screen's level")
        expectTidy(store)
        // The card's level is another level: it stays as it was.
        for (id, position) in inside { #expect(positions(store)[id] == position) }
    }

    @Test func aContainersLevelIsTidiedWithInside() throws {
        let store = piled()
        let level = try #require(card(store))
        #expect(store.patchLayoutMetrics(inLevel: level).overlaps > 0)
        let outside = Dictionary(uniqueKeysWithValues: store.document.levelGraph(of: nil).nodes.map { ($0.id, $0.position) })
        let done = edit(store, [["op": "tidy_patches", "inside": "Card"]])
        #expect(done.errors == [])
        #expect(done.answer["tidied"] as? [String] == ["the patches inside Card"])
        expectTidy(store, level)
        for (id, position) in outside { #expect(positions(store)[id] == position) }
    }

    @Test func onlyTheNamedPatchesMove() throws {
        let store = piled()
        let three = try #require(node(store, "Three"))
        let before = positions(store)
        let done = edit(store, [["op": "tidy_patches", "patches": ["One", "Two"]]])
        #expect(done.errors == [])
        #expect(done.answer["tidied"] as? [String] == ["2 patches in the screen's level"])
        let moved = Set([try #require(node(store, "One")).id, try #require(node(store, "Two")).id])
        for (id, position) in before where !moved.contains(id) { #expect(positions(store)[id] == position, "\(id)") }
        #expect(positions(store)[three.id] == three.position)
        // The two are clear of each other and of what stayed.
        let frames = frames(store)
        for id in moved {
            for (other, frame) in frames where other != id {
                #expect(!(frames[id] ?? .zero).insetBy(dx: 1, dy: 1).intersects(frame))
            }
        }
    }

    @Test func aBatchThatAddsPatchesAndTidiesEndsTidyWithTheNewOnesIn() throws {
        let store = piled()
        let done = edit(store, [
            ["op": "tidy_patches"],
            ["op": "add_patch", "kind": "value", "type": "number", "ref": "four"],
            ["op": "add_patch", "kind": "add", "ref": "five"],
            ["op": "connect", "from": "four", "output": "value", "to": "five", "input": "a"],
            ["op": "connect", "from": "five", "output": "result", "to": "Label", "input": "opacity"],
        ])
        #expect(done.errors == [])
        #expect(done.result.summary.hasSuffix("and tidied the patches in the screen's level"))
        let created = try #require(done.answer["created"] as? [String: String])
        let level = Set(store.document.levelGraph(of: nil).nodes.map(\.id))
        for ref in ["four", "five"] {
            let id = try #require(store.agentRefs.nodes[ref])
            #expect(created[ref] != nil)
            #expect(level.contains(id))
        }
        expectTidy(store)
    }

    @Test func aNewCommentAndAnOldOneEachHoldExactlyTheirPatches() throws {
        let store = DocumentStore()
        #expect(edit(store, [
            // Clear of the screen's own patch, which is at the top left.
            ["op": "add_patch", "kind": "value", "type": "number", "ref": "one", "position": ["x": 0, "y": 240]],
            ["op": "add_patch", "kind": "add", "ref": "two", "position": ["x": 240, "y": 240]],
            ["op": "add_patch", "kind": "add", "ref": "loose", "position": ["x": 0, "y": 600]],
            ["op": "connect", "from": "one", "output": "value", "to": "two", "input": "a"],
            ["op": "add_comment", "text": "Old", "patches": ["one", "two"]],
        ]).errors == [])
        let done = edit(store, [
            ["op": "add_patch", "kind": "value", "type": "number", "ref": "three"],
            ["op": "add_patch", "kind": "add", "ref": "four"],
            ["op": "connect", "from": "three", "output": "value", "to": "four", "input": "a"],
            ["op": "connect", "from": "four", "output": "result", "to": "loose", "input": "b"],
            ["op": "connect", "from": "two", "output": "result", "to": "loose", "input": "a"],
            ["op": "add_comment", "text": "New", "patches": ["three", "four"]],
            ["op": "tidy_patches"],
        ])
        #expect(done.errors == [])
        expectTidy(store)
        let refs = store.agentRefs.nodes
        let groups: [String: Set<NodeID>] = [
            "Old": Set(["one", "two"].compactMap { refs[$0] }),
            "New": Set(["three", "four"].compactMap { refs[$0] }),
        ]
        let frames = frames(store)
        let comments = store.document.graph.comments
        #expect(comments.count == 2)
        for comment in comments {
            let own = try #require(groups[comment.text])
            #expect(own.count == 2)
            let box = CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height)
            for (id, frame) in frames {
                if own.contains(id) { #expect(box.contains(frame), "\(comment.text)") } else { #expect(!box.intersects(frame), "\(comment.text)") }
            }
        }
        let boxes = comments.map { CGRect(x: $0.origin.x, y: $0.origin.y, width: $0.size.width, height: $0.size.height) }
        #expect(!boxes[0].intersects(boxes[1]))
    }

    @Test func whatCannotBeTidiedSaysWhy() throws {
        let store = piled()
        let before = store.document
        func error(_ operation: [String: Any]) -> String {
            let done = edit(store, [operation])
            #expect(done.errors.count == 1)
            #expect(done.result.isError)
            return done.errors.first ?? ""
        }
        #expect(error(["op": "tidy_patches", "inside": "Nope"]).contains("No view \"Nope\""))
        #expect(error(["op": "tidy_patches", "inside": "Label"]).contains("has a level of patches"))
        #expect(error(["op": "tidy_patches", "patches": ["One"]]).contains("two or more"))
        #expect(error(["op": "tidy_patches", "patches": ["One", "One"]]).contains("two or more"))
        #expect(error(["op": "tidy_patches", "patches": ["One", "Nope"]]).contains("No patch or view \"Nope\""))
        #expect(error(["op": "tidy_patches", "patches": ["One", "Inner"]]).contains("different levels"))
        #expect(error(["op": "tidy_patches", "inside": "Card", "patches": ["One", "Two"]]).contains("not inside Card"))
        #expect(store.document == before)

        // A failed tidy is reported at its own step; the rest of the batch still runs.
        let done = edit(store, [
            ["op": "tidy_patches", "patches": ["One", "Inner"]],
            ["op": "rename_patch", "patch": "Three", "name": "Third"],
        ])
        let errors = try #require(done.answer["errors"] as? [[String: Any]])
        #expect(errors.map { $0["index"] as? Int } == [0])
        #expect(errors.first?["op"] as? String == "tidy_patches")
        #expect(done.answer["applied"] as? Int == 1)
        #expect(node(store, "Third") != nil)
    }

    @Test func aBatchThatTidiesIsOneUndoStep() throws {
        let store = piled()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let before = store.document
        undo.beginUndoGrouping()
        let done = edit(store, [
            ["op": "add_patch", "kind": "add", "ref": "more"],
            ["op": "connect", "from": "Three", "output": "result", "to": "more", "input": "a"],
            ["op": "tidy_patches"],
            ["op": "tidy_patches", "inside": "Card"],
        ])
        undo.endUndoGrouping()
        #expect(done.errors == [])
        #expect(done.answer["tidied"] as? [String] == ["the patches in the screen's level", "the patches inside Card"])
        #expect(store.document != before)
        undo.undo()
        #expect(store.document == before)
        #expect(!undo.canUndo)
    }

    @Test func agentsAreToldAboutIt() {
        let core = AssistantPrompt.reference(topics: [.core], registry: .standard, components: [])
        let whole = AssistantPrompt.reference(registry: .standard, components: [])
        for text in [core, whole] { #expect(text.contains("`tidy_patches` {inside?, patches?: [..]}")) }
        #expect(AssistantProgress.operation(["op": "tidy_patches"]) == "Tidying patches")
    }

    @Test func onlyTheBuiltInChatIsToldToRecord() {
        // Outside agents reading get_reference have no record_prototype tool.
        let core = AssistantPrompt.reference(topics: [.core], registry: .standard, components: [])
        let whole = AssistantPrompt.reference(registry: .standard, components: [])
        for text in [core, whole] { #expect(!text.contains("record_prototype")) }
        let chat = AssistantPrompt.system(registry: .standard, components: [])
        #expect(chat.contains("To debug motion, use `record_prototype`"))
        #expect(!core.contains("\n\n- For something that is held"))
    }
}
