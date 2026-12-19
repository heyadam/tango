import AppKit
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct GraphEditingTests {
    @Test func insertReplaceAndReconnect() throws {
        let store = DocumentStore()
        let source = PortRef(node: store.addPatch("abs"), port: "result")
        let target = PortRef(node: store.addPatch("round"), port: "value")
        #expect(store.connect(from: source, to: target))
        let cable = Connection(from: source, to: target)
        let edit = DocumentStore.CableEdit.insert(cable, Point2(x: 100, y: 10))
        #expect(store.proposedEdit(edit, kind: "tap") == nil)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        store.commitEdit(edit, kind: "abs")
        undo.endUndoGrouping()
        let middle = try #require(store.selectedNodes.first)
        #expect(store.document.graph.connection(into: target)?.from.node == middle)
        undo.undo()
        #expect(store.document.graph.connection(into: target) == cable)
        undo.redo()
        undo.beginUndoGrouping()
        let extra = PortRef(node: store.addPatch("abs"), port: "value")
        #expect(store.connect(from: PortRef(node: middle, port: "result"), to: extra))
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        store.commitEdit(.replace(middle), kind: "round")
        undo.endUndoGrouping()
        #expect(store.document.graph.node(middle)?.kind == "round")
        #expect(store.document.graph.connection(into: extra)?.from.node == middle)
        undo.beginUndoGrouping()
        store.removeAndReconnect(middle)
        undo.endUndoGrouping()
        #expect(store.document.graph.connection(into: target) == cable)
        #expect(store.document.graph.connection(into: extra)?.from == source)
        undo.undo()
        #expect(store.document.graph.node(middle)?.kind == "round")
    }

    @Test func cableHitAndAmbiguousBypass() throws {
        let store = DocumentStore()
        let a = store.addPatch("abs", at: .zero)
        let b = store.addPatch("clamp", at: Point2(x: 500, y: 180))
        let c = store.addPatch("round", at: Point2(x: 1000, y: 0))
        let source = PortRef(node: a, port: "result")
        let input = PortRef(node: b, port: "value")
        #expect(store.connect(from: source, to: input))
        let editor = PatchEditorView(store: store)
        editor.update(graph: store.levelGraph, selection: [], reveal: nil)
        let from = try #require(editor.portPoint(source, output: true))
        let to = try #require(editor.portPoint(input, output: false))
        let point = PatchEditorView.Cable(from: from, to: to).point(at: 0.5)
        #expect(editor.cable(at: point) == Connection(from: source, to: input))
        #expect(editor.contextMenu(at: point)?.item(withTitle: "Insert Patch…") != nil)
        #expect(store.connect(from: source, to: PortRef(node: b, port: "max")))
        let out = try #require(store.registry.definition("clamp")?.outputs.first?.id)
        #expect(store.connect(from: PortRef(node: b, port: out), to: PortRef(node: c, port: "value")))
        #expect(store.bypassing(b) == nil)
        #expect(store.proposedEdit(.replace(b), kind: "round") == nil)
        #expect(store.document.graph.connections.count == 3)
    }

    @Test func replacementProtectsExternalConsumersAndKeepsMatchingValues() throws {
        let store = DocumentStore()
        for kind in [PatchKind.componentInput, PatchKind.componentOutput, "broadcast"] {
            let id = store.addPatch(kind)
            #expect(store.proposedEdit(.replace(id), kind: "abs") == nil)
        }
        let id = store.addPatch("round")
        store.setLiteral(.number(-7.25), node: id, port: "value")
        store.commitEdit(.replace(id), kind: "abs")
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        #expect(runtime.outputValue(PortRef(node: id, port: "result")) == .number(7.25))
    }

    @Test func findAcrossScopes() throws {
        let store = DocumentStore()
        let container = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 180, height: 100), name: "Badge")
        store.selectedNodes = [try #require(store.viewNode(for: container)).id]
        let component = try #require(store.createComponentFromSelection(named: "Label"))
        store.showScope([component])
        let measure = store.addPatch("textSize")
        store.setLiteral(.text("Mountain trail"), node: measure, port: "text")
        store.showScope([])
        let result = try #require(store.prototypeIndex().first { $0.detail(for: "TRAIL") != nil })
        store.revealMatch(result, query: "TRAIL")
        #expect(store.foundPort?.ref == PortRef(node: measure, port: "text"))
        #expect(store.scope == component)
        #expect(store.selectedNodes == [measure])
    }

    @Test func measureWrappedText() {
        let store = DocumentStore()
        let id = store.addPatch("textSize")
        store.setLiteral(.text("A long line of text for wrapping"), node: id, port: "text")
        store.setLiteral(.number(60), node: id, port: "width")
        let runtime = Runtime(document: store.document)
        runtime.tick(dt: 0)
        let size = TextMeasurer.measure("A long line of text for wrapping", fontSize: 17, weight: 400, maxWidth: 60)
        #expect(runtime.outputValue(PortRef(node: id, port: "height")) == .number(size.height))
        #expect(size.height > 25)
        #expect((runtime.outputValue(PortRef(node: id, port: "width"))?.numberValue ?? 100) <= 60)
    }

    @Test func snapshotAfterRender() throws {
        let store = DocumentStore()
        let view = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 80))
        store.setProperty(.fill, of: view, to: .color(.white))
        let stripe = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 40), into: view)
        store.setProperty(.fill, of: stripe, to: .color(.black))
        let tap = store.attachPatch("tap", to: view)
        let id = store.attachPatch("snapshot", to: view)
        #expect(store.connect(from: PortRef(node: tap, port: "tapped"), to: PortRef(node: id, port: "capture")))
        let host = PrototypeHost(package: store.package)
        host.layout(in: CGRect(x: 0, y: 0, width: 390, height: 844), fills: false, backingScale: 1)
        func read(_ port: String) -> Value? { host.runtime.outputValue(PortRef(node: id, port: port)) }
        host.send(.touchDown(Point2(x: 25, y: 25)))
        host.step(dt: 1 / 60)
        host.send(.touchUp(Point2(x: 25, y: 25)))
        host.step(dt: 1 / 60)
        #expect(read("image") == .text(""))
        host.step(dt: 1 / 60)
        #expect(read("captured") == .pulse(true))
        let key = try #require(read("image")?.textValue)
        let image = try #require(host.pictures.picture(named: key, assets: [:], registry: nil))
        let bitmap = NSBitmapImageRep(cgImage: image)
        let upper = try #require(bitmap.colorAt(x: image.width / 2, y: image.height / 4)?.usingColorSpace(.sRGB))
        let lower = try #require(bitmap.colorAt(x: image.width / 2, y: image.height * 3 / 4)?.usingColorSpace(.sRGB))
        #expect(upper.redComponent < 0.1)
        #expect(lower.redComponent > 0.9)
        #expect(abs(Double(image.width) / Double(image.height) - 1.25) < 0.03)
        host.step(dt: 1 / 60)
        #expect(read("captured") == .pulse(false))
        #expect(read("image") == .text(key))
    }
}
