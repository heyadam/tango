import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct PrototypeInspectionTests {
    typealias Row = [String: Any]

    func inspect(_ store: DocumentStore, _ mode: String, _ arguments: Row = [:]) throws -> Row {
        let reply = AssistantToolbox(store: store).call("inspect_prototype", input: arguments.merging(["mode": mode]) { _, b in b })
        try #require(!reply.isError, "\(reply.text)")
        return try #require(JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? Row)
    }

    @Test func editCursorSurvivesCallsButNotOtherDocuments() throws {
        let store = DocumentStore()
        let cursor = try #require(try inspect(store, "changes")["cursor"] as? String)
        let same = try inspect(store, "changes", ["since": cursor])
        #expect((same["changed"] as? [Row])?.isEmpty == true)
        let id = store.addPatch("spring")
        let edit = try inspect(store, "changes", ["since": cursor])
        #expect((edit["changed"] as? [Row])?.first?["kind"] as? String == "spring")
        let second = try #require(edit["cursor"] as? String)
        store.deletePatches([id])
        let removed = try inspect(store, "changes", ["since": second])
        #expect(removed["removed"] as? [String] == ["patch/" + id.uuidString])
        for other in [DocumentStore(), store] {
            let invalid = try inspect(other, other === store ? "render_tree" : "changes", ["since": cursor])
            #expect(invalid["resync_required"] as? Bool == true)
        }
        for _ in 0..<8 { _ = try inspect(store, "changes") }
        let expired = try inspect(store, "changes", ["since": cursor])
        #expect(expired["resync_required"] as? Bool == true)
    }

    @Test func treeTracksRowsAndPosition() throws {
        let store = DocumentStore()
        let view = store.addLayer(.view, frame: CGRect(x: 30, y: 40, width: 50, height: 60))
        let loop = store.addPatch("loop")
        #expect(store.connect(from: PortRef(node: loop, port: "index"), to: ViewInput(.x), of: view))
        let tree = try inspect(store, "render_tree")
        let rows = try #require(tree["changed"] as? [Row]).filter { $0["id"] as? String == view.uuidString }
        #expect(rows.count == 3)
        #expect(rows.last?["bounds"] as? [Double] == [2, 40, 50, 60])
        let cursor = try #require(tree["cursor"] as? String)
        store.setLiteral(.number(2), node: loop, port: "count")
        let next = try inspect(store, "render_tree", ["since": cursor])
        #expect(next["removed"] as? [String] == [view.uuidString + "#2"])
        #expect((next["changed"] as? [Row])?.isEmpty == true)
    }

    @Test func readsLiveWithoutSteppingAndProfilesACopy() throws {
        let store = DocumentStore()
        let loop = store.addPatch("loop")
        store.setLiteral(.number(100), node: loop, port: "count")
        let runtime = Runtime(document: store.runtimeDocument)
        runtime.tick(dt: 0)
        store.runtime = runtime
        let frame = runtime.frameCount
        let row = try inspect(store, "runtime_values", ["patch": loop.uuidString, "port": "index", "row": 99])
        #expect(row["source"] as? String == "viewer")
        let values = try #require((row["outputs"] as? Row)?["index"] as? Row)
        #expect(values["values"] as? [Int] == [99])
        let report = try inspect(store, "performance", ["frames": 4])
        #expect(report["frames"] as? Int == 4)
        #expect((report["findings"] as? [String])?.contains { $0.contains("100 rows") } == true)
        #expect(runtime.frameCount == frame && runtime.patchProfiler == nil)
        let tools = AssistantToolbox(store: store)
        for frames: Any in [1e300, -1, 0, true, 1.5, "2", 100] {
            #expect(tools.call("inspect_prototype", input: ["mode": "performance", "frames": frames]).isError)
        }
    }
}
