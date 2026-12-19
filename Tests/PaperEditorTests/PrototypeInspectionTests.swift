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

    @Test func repeatedFrameReadsPreserveTheDocumentCursor() throws {
        let store = DocumentStore()
        let cursor = try #require(try inspect(store, "changes")["cursor"] as? String)
        for _ in 0..<10 { _ = try inspect(store, "render_tree") }
        _ = store.addPatch("spring")
        let report = try inspect(store, "changes", ["since": cursor])
        #expect((report["changed"] as? [Row])?.first?["kind"] as? String == "spring")
    }

    @Test func treeDetectsChangesBeyondThePreviewLimit() throws {
        let store = DocumentStore()
        let text = store.addLayer(.text, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        let prefix = String(repeating: "a", count: 256)
        store.setProperty(.text, of: text, to: .text(prefix + "before"))
        let baseline = try inspect(store, "render_tree", ["baseline_only": true])
        let cursor = try #require(baseline["cursor"] as? String)
        store.setProperty(.text, of: text, to: .text(prefix + "after"))
        let delta = try inspect(store, "render_tree", ["since": cursor])
        let rows = try #require(delta["changed"] as? [Row])
        #expect(rows.count == 1)
        #expect(rows.first?["text"] as? String == prefix)
        #expect(rows.first?["content_truncated"] as? Bool == true)
    }

    @Test func treeDetectsStyleOnlyChanges() throws {
        let store = DocumentStore()
        let view = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        let baseline = try inspect(store, "render_tree", ["baseline_only": true])
        let cursor = try #require(baseline["cursor"] as? String)
        store.setProperty(.cornerRadius, of: view, to: .number(8))
        let delta = try inspect(store, "render_tree", ["since": cursor])
        let rows = try #require(delta["changed"] as? [Row])
        #expect(rows.compactMap { $0["id"] as? String } == [view.uuidString])
    }

    @Test func exhaustedProfileBudgetSkipsAllTicks() {
        let store = DocumentStore()
        let report = AssistantToolbox(store: store).profilePrototype(12, budget: 0)
        #expect(report["time_limited"] as? Bool == true)
        #expect(report["frames"] as? Int == 0)
        #expect((report["patches"] as? [Row])?.isEmpty == true)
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

    @Test func partialRepliesNeverAdvanceACursorOrInventRemovals() throws {
        let store = DocumentStore()
        let baseline = try #require(try inspect(store, "changes")["cursor"] as? String)
        for comments in [(0...500).map { GraphComment(text: String($0), origin: .zero, size: .zero) },
                         [GraphComment(text: String(repeating: "x", count: 100_000), origin: .zero, size: .zero)]] {
            store.apply("Add comments") { $0.graph.comments = comments }
            let report = try inspect(store, "changes", ["since": baseline])
            #expect(report["truncated"] as? Bool == true)
            #expect(report["resync_required"] as? Bool == true)
            #expect(report["cursor"] == nil)
            #expect(report["removed"] as? [String] == [])
        }
        store.apply("Remove comments") { $0.graph.comments = [] }
        let report = try inspect(store, "changes", ["since": baseline])
        #expect((report["changed"] as? [Row])?.isEmpty == true)
    }

    @Test func aLargeDocumentCanSaveABaselineAndReadASmallDelta() throws {
        let store = DocumentStore()
        store.apply("Comments") { $0.graph.comments = (0...500).map {
            GraphComment(text: String($0), origin: .zero, size: .zero)
        } }
        let large = Data(repeating: 3, count: 4 * 1024 * 1024)
        store.assets["large.mov"] = large
        let version = store.assetStamps["large.mov"]
        let baseline = try inspect(store, "changes", ["baseline_only": true])
        let cursor = try #require(baseline["cursor"] as? String)
        #expect((baseline["entry_count"] as? Int ?? 0) > 500)
        #expect((baseline["changed"] as? [Row])?.isEmpty == true)
        store.assets["small"] = Data([2])
        #expect(store.assetStamps["large.mov"] == version)
        let delta = try inspect(store, "changes", ["since": cursor])
        #expect((delta["changed"] as? [Row])?.compactMap { $0["key"] as? String } == ["asset/small"])
        #expect(delta["truncated"] as? Bool == false)
    }

    @Test func liveTreeComposesOpacityAndGeometry() throws {
        let store = DocumentStore()
        let parent = store.addLayer(.view, frame: CGRect(x: 20, y: 30, width: 200, height: 200))
        let child = store.addLayer(.text, frame: CGRect(x: 10, y: 15, width: 100, height: 40), into: parent)
        store.setProperty(.opacity, of: parent, to: .number(0.5))
        store.setProperty(.opacity, of: child, to: .number(0.5))
        store.setProperty(.clips, of: parent, to: .bool(true))
        store.setProperty(.text, of: child, to: .text(String(repeating: "a", count: 300)))
        let offline = try inspect(store, "render_tree")
        let offlineCursor = try #require(offline["cursor"] as? String)
        let live = Runtime(document: store.document)
        live.tick(dt: 0)
        store.runtime = live
        let crossed = try inspect(store, "render_tree", ["since": offlineCursor])
        #expect(crossed["resync_required"] as? Bool == true)
        let width = try inspect(store, "runtime_values", ["patch": child.uuidString, "port": "frameWidth"])
        let frame = try #require((width["outputs"] as? Row)?["frameWidth"] as? Row)
        #expect(frame["values"] as? [Double] == [100])
        let result = try inspect(store, "render_tree")
        #expect(result["source"] as? String == "viewer")
        let rows = try #require(result["changed"] as? [Row])
        let text = try #require(rows.first { $0["id"] as? String == child.uuidString })
        #expect(text["opacity"] as? Double == 0.25)
        #expect(text["bounds"] as? [Double] == [30, 45, 100, 40])
        #expect((text["text"] as? String)?.count == 256)
        #expect(rows.first { $0["id"] as? String == parent.uuidString }?["clips"] as? Bool == true)
    }

    @Test func oversizedEscapedValuesKeepPortMetadata() throws {
        let store = DocumentStore()
        let id = store.addPatch("momentum")
        let text = Value.text(String(repeating: "\u{1}", count: 512))
        let row = Value.array(Array(repeating: text, count: 8))
        store.setLiteral(.array(Array(repeating: row, count: 8)), node: id, port: "snap")
        let result = try inspect(store, "runtime_values", ["patch": id.uuidString, "port": "snap"])
        #expect(result["truncated"] as? Bool == true)
        let inputs = try #require(result["inputs"] as? Row)
        let snap = try #require(inputs["snap"] as? Row)
        #expect(snap["count"] as? Int == 1)
        #expect((snap["values"] as? [Any])?.isEmpty == true)
    }

    @Test func valuesRejectAmbiguityAndClipLongInputs() throws {
        let store = DocumentStore()
        let id = store.addPatch("textSize")
        store.setLiteral(.text(String(repeating: "x", count: 600)), node: id, port: "text")
        _ = store.addPatch("textSize")
        let tool = AssistantToolbox(store: store)
        let result = try inspect(store, "runtime_values", ["patch": id.uuidString, "port": "text"])
        #expect(result["truncated"] as? Bool == true)
        let invalid: [Row] = [
            ["mode": "changes", "frames": 1], ["mode": "changes", "baseline_only": 1], ["mode": "render_tree", "since": ""],
            ["mode": "runtime_values", "patch": "Text Size"],
            ["mode": "runtime_values", "patch": "missing"],
            ["mode": "runtime_values", "patch": id.uuidString, "port": "unknown"],
            ["mode": "runtime_values", "patch": id.uuidString, "row": 20],
        ]
        for args in invalid { #expect(tool.call("inspect_prototype", input: args).isError) }
    }

    @Test func assetsSettingsAndScopeAreTracked() throws {
        let store = DocumentStore()
        store.assets["test"] = Data([1])
        let base = try #require(try inspect(store, "changes")["cursor"] as? String)
        let original = store.assetStamps["test"]
        store.assets["test"] = Data([1])
        #expect(store.assetStamps["test"] == original)
        store.assets["test"] = Data([2])
        #expect(store.assetStamps["test"] != original)
        store.addTool(named: "Adjustments")
        store.apply("Resize") { $0.resizable = true }
        let delta = try inspect(store, "changes", ["since": base])
        let keys = try #require(delta["changed"] as? [Row]).compactMap { $0["key"] as? String }
        #expect(keys.contains("asset/test") && keys.contains("settings") && keys.contains("tools"))
        store.assets.removeValue(forKey: "test")
        #expect(store.assetStamps["test"] == nil)
        let removed = try inspect(store, "changes", ["since": base])
        #expect(removed["removed"] as? [String] == ["asset/test"])
        let view = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        store.selectedLayers = [view]
        let component = try #require(store.createComponentFromSelection(named: "Card"))
        store.showScope([component])
        let mismatch = try inspect(store, "changes", ["since": base])
        #expect(mismatch["resync_required"] as? Bool == true)
        let loop = store.addPatch("loop")
        let report = try inspect(store, "performance", ["frames": 2])
        let patches = try #require(report["patches"] as? [Row])
        #expect(patches.contains { $0["id"] as? String == loop.uuidString })
        let live = Runtime(document: store.runtimeDocument)
        store.runtime = live
        live.tick(dt: 0)
        let values = try inspect(store, "runtime_values", ["patch": loop.uuidString])
        #expect(values["source"] as? String == "viewer")
        let tree = try inspect(store, "render_tree")
        #expect(tree["source"] as? String == "viewer")
        let index = try #require((values["outputs"] as? Row)?["index"] as? Row)
        #expect(index["values"] as? [Int] == [0, 1, 2])
    }
}
