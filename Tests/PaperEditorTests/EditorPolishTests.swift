import AppKit
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct EditorPolishTests {
    @Test func suggestionExamplesMatchCurrentPorts() throws {
        for (source, target) in PatchSuggestion.pairs {
            func port(_ key: String, output: Bool) throws -> PaperEngine.Port {
                let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
                try #require(parts.count == 2)
                let ports = PatchRegistry.standard.ports(for: PatchNode(kind: parts[0]))
                return try #require(output ? ports.output(parts[1]) : ports.input(parts[1]), "\(key)")
            }
            let from = try port(source, output: true)
            let to = try port(target, output: false)
            #expect(Value.canConnect(from: from.type, to: to.type))
        }
    }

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
        #expect(store.suggestions(at: target, output: false).isEmpty)
        store.undoManager = nil
        store.disconnect(input: target)
        let reverse = try #require(store.suggestions(at: target, output: false).first)
        #expect(reverse.kind == "easing")
        // A cable added while the picker was open must survive a stale choice.
        #expect(store.connect(from: ref, to: target))
        #expect(store.addSuggestion(reverse, at: .zero, ref: target, output: false) == nil)
        store.disconnect(input: target)
        let source = try #require(store.addSuggestion(reverse, at: .zero, ref: target, output: false))
        #expect(store.document.graph.connection(into: target)?.from.node == source)
    }

    @Test func colorsSpecializeGenericPortsAndPulsesSuggestAPair() throws {
        let store = DocumentStore()
        let button = store.addPatch(PatchKind.button)
        let pulse = PortRef(node: button, port: "pressed")
        #expect(store.suggestions(at: pulse, output: true).contains { $0.kind == "eitherPulse" })
        let color = store.addPatch("makeColor")
        let source = PortRef(node: color, port: "color")
        let transition = try #require(store.suggestions(at: source, output: true).first { $0.kind == "transition" })
        #expect(transition.valueType == .color)
        let id = try #require(store.addSuggestion(transition, at: .zero, ref: source, output: true))
        #expect(store.document.graph.node(id)?.valueType == .color)
    }

    @Test func measuringAppearsAndClearsOnMouseAndWindowChanges() {
        let store = DocumentStore()
        let id = store.addLayer(.view, frame: CGRect(x: 25, y: 25, width: 100, height: 100))
        let bench = CanvasInteractionTests.Bench(store.document)
        bench.store.selectedLayers = [id]
        bench.sync()
        let point = bench.at(220, 300)
        bench.canvas.modifiersChanged(.option, atWindow: point)
        #expect(bench.canvas.visibleMeasurementCount == 5)
        let cover = NSView(frame: bench.canvas.bounds)
        bench.canvas.addSubview(cover)
        bench.canvas.modifiersChanged(.option, atWindow: point)
        #expect(bench.canvas.visibleMeasurementCount == 0)
        cover.removeFromSuperview()
        bench.canvas.mouseMoved(with: bench.event(.mouseMoved, at: point, flags: .option))
        #expect(bench.canvas.visibleMeasurementCount == 5)
        bench.canvas.mouseMoved(with: bench.event(.mouseMoved, at: point))
        #expect(bench.canvas.visibleMeasurementCount == 0)
        bench.canvas.mouseMoved(with: bench.event(.mouseMoved, at: point, flags: .option))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: bench.window)
        #expect(bench.canvas.visibleMeasurementCount == 0)
        bench.canvas.modifiersChanged(.option, atWindow: point)
        #expect(bench.canvas.visibleMeasurementCount == 5)
        bench.window.contentView = nil
        #expect(bench.canvas.visibleMeasurementCount == 0)
    }

    @Test func componentAndScriptReferencesPreventRemoval() throws {
        let store = DocumentStore()
        store.assets = ["card.png": Data([1]), "icon.png": Data([2])]
        let image = store.addLayer(.image, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        store.setProperty(.image, of: image, to: .text("card.png"))
        store.selectedLayers = [image]
        let component = try #require(store.createComponentFromSelection(named: "Card"))
        let script = store.addPatch(PatchKind.javascript)
        store.setScript(Script.template + "\n// icon.png", node: script)
        #expect(store.assetInventory().first?.uses.contains { $0.component == component } == true)
        #expect(!store.changeAsset("card.png", data: nil))
        #expect(!store.changeAsset("icon.png", data: nil))
        #expect(store.changeAsset("card.png", data: Data([3])))
    }

    @Test func scriptsMatchWholeFilenames() {
        let store = DocumentStore()
        store.assets = ["a.png": Data([1]), "data.png": Data([1]), "data.png.bak": Data([2])]
        let script = store.addPatch(PatchKind.javascript)
        store.setScript(Script.template + "\n// data.png.bak and 'data.png'", node: script)
        let inventory = store.assetInventory()
        #expect(inventory.filter(\.removable).map(\.name) == ["a.png"])
        #expect(inventory.first?.duplicates == ["data.png"])
    }

    @Test func distancesUseDocumentUnits() {
        let box = CGRect(x: 10, y: 10, width: 50, height: 30)
        let outer = CGRect(x: 0, y: 0, width: 100, height: 100)
        let lines = CanvasView.distances(from: box, to: outer)
        #expect(lines.map { hypot($0.0.x - $0.1.x, $0.0.y - $0.1.y) } == [10, 40, 10, 60])
        // Overlap shows offsets between corresponding edges for alignment.
        let overlap = CanvasView.distances(from: box, to: box.offsetBy(dx: 20, dy: 0))
        #expect(overlap.map { $0.1.x - $0.0.x } == [20, 20])
        let adjacent = CanvasView.distances(from: box, to: box.offsetBy(dx: 65, dy: 0))
        #expect(adjacent.count == 1)
        #expect(adjacent.first?.1.x == 75)
    }

    @Test func replacingBytesInvalidatesCanvasWithoutAViewEdit() {
        let store = DocumentStore()
        let image = store.addLayer(.image, frame: CGRect(x: 20, y: 20, width: 80, height: 80))
        store.setProperty(.image, of: image, to: .text("test.png"))
        store.assets = ["test.png": Data([1])]
        let original = store.document
        let canvas = CanvasView(store: store)
        func refresh() {
            canvas.update(document: store.document, selection: [], tool: .select, assetRevision: store.assetRevision)
        }
        refresh()
        let generation = canvas.pictureGeneration
        #expect(store.changeAsset("test.png", data: Data([2])))
        refresh()
        #expect(store.document == original)
        #expect(canvas.pictureGeneration > generation)
    }

    @Test func extensionViewInputsKeepNestedAssetReferences() throws {
        let store = DocumentStore()
        let view = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        store.assets["icon.png"] = Data([1])
        store.apply("Use extension view") { document in
            document.screen.update(view) { layer in
                layer.custom = CustomViewUse(kind: "example/card", inputs: [
                    "icons": .array([.object(["name": .text("icon.png")])])
                ])
            }
        }
        let node = try #require(store.viewNode(for: view))
        #expect(store.assetInventory().first?.uses.first?.id == node.id)
        #expect(!store.changeAsset("icon.png", data: nil))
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
