import AppKit
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct EditorPolishTests {
    @Test func suggestionsConnectBothWaysAndUndo() throws {
        let store = DocumentStore()
        let spring = store.addPatch("spring")
        let ref = PortRef(node: spring, port: "value")
        let suggestion = try #require(store.suggestions(at: ref, output: true).first)
        #expect(suggestion.kind == "transition")
        #expect(suggestion.port == "progress")
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let added = store.addSuggestion(suggestion, at: .zero, ref: ref, output: true)
        undo.endUndoGrouping()
        let id = try #require(added)
        let target = PortRef(node: id, port: "progress")
        #expect(store.document.graph.connection(into: target)?.from == ref)
        undo.undo()
        #expect(store.document.graph.node(id) == nil)
        undo.redo()
        let reverse = try #require(store.suggestions(at: target, output: false).first)
        #expect(reverse.kind == "spring")
        #expect(store.addSuggestion(reverse, at: .zero, ref: target, output: false) == nil)
        store.undoManager = nil
        store.disconnect(input: target)
        let source = try #require(store.addSuggestion(reverse, at: .zero, ref: target, output: false))
        #expect(store.document.graph.connection(into: target)?.from.node == source)
    }

    @Test func distancesUseDocumentUnits() {
        let box = CGRect(x: 10, y: 10, width: 50, height: 30)
        let outer = CGRect(x: 0, y: 0, width: 100, height: 100)
        let lines = CanvasView.distances(from: box, to: outer)
        #expect(lines.map { hypot($0.0.x - $0.1.x, $0.0.y - $0.1.y) } == [10, 40, 10, 60])
        let adjacent = CanvasView.distances(from: box, to: box.offsetBy(dx: 65, dy: 0))
        #expect(adjacent.count == 1)
        #expect(adjacent.first?.1.x == 75)
    }

    @Test func fileChangesKeepReferencesAndUndo() throws {
        let store = DocumentStore()
        let image = store.addLayer(.image, frame: .zero)
        store.assets = ["a.png": Data([1]), "b.png": Data([1]), "font.ttf": Data([0])]
        store.setProperty(.image, of: image, to: .text("a.png"))
        let entry = try #require(store.assetInventory().first)
        #expect(entry.duplicates == ["b.png"])
        #expect(entry.uses.count == 1)
        #expect(!store.changeAsset("a.png", data: nil))
        #expect(!store.changeAsset("font.ttf", data: nil))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        #expect(store.changeAsset("a.png", data: Data([2])))
        #expect(store.changeAsset("b.png", data: nil))
        undo.endUndoGrouping()
        #expect(store.assets["b.png"] == nil)
        undo.undo()
        #expect(store.assets["a.png"] == Data([1]))
        #expect(store.assets["b.png"] == Data([1]))
        undo.redo()
        #expect(store.assets["a.png"] == Data([2]))
        #expect(store.document.layer(image)?.value(.image) == .text("a.png"))
    }

    @Test func profilerObservesSkippedPatchesWithoutKeepingFramesAlive() throws {
        let store = DocumentStore()
        let id = store.addPatch("transition")
        let runtime = Runtime(document: store.document)
        store.runtime = runtime
        store.showPatchPerformance = true
        #expect(runtime.patchProfiler != nil)
        var clock = 0.0
        let profiler = PatchProfiler { clock += 0.0005; return clock }
        runtime.patchProfiler = profiler
        for _ in 0..<4 { _ = runtime.tick(dt: 1 / 60) }
        let sample = try #require(profiler.samples[id])
        #expect(sample.frames == 4)
        #expect(sample.evaluations < sample.frames)
        #expect(abs(sample.averageMilliseconds - 0.5) < 0.001)
        #expect(!runtime.needsAnotherFrame)
        store.showPatchPerformance = false
        #expect(runtime.patchProfiler == nil)
    }
}
