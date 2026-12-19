import AppKit
import Testing
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperEditor

@MainActor
@Suite struct GraphEditingTests {
    @Test func spliceDoesNotRetypePublishedPortsAndDropOuterCables() throws {
        let store = DocumentStore()
        let outer = PortRef(node: store.addPatch("abs"), port: "value")
        let group = store.addView(.view, name: "Panel")
        store.open(group)
        let middle = store.addPatch("value")
        let output = PortRef(node: middle, port: "value")
        let published = try #require(store.publish(output, output: true))
        let holder = try #require(store.viewNode(for: group))
        let source = PortRef(node: store.addPatch("joinText"), port: "text")
        let target = PortRef(node: store.addPatch("textSize"), port: "text")
        #expect(store.connect(from: source, to: target))
        let outside = PortRef(node: holder.id, port: published)
        #expect(store.connect(from: outside, to: outer))
        let node = try #require(store.document.graph.node(middle))
        #expect(store.spliced(Connection(from: source, to: target), through: node) == nil)
        #expect(!store.connect(from: source, to: output))
        #expect(store.document.graph.connection(into: outer)?.from == outside)
        let child = try #require(store.addView(.view, into: group))
        let tap = store.attachPatch("tap", to: child)
        #expect(store.prototypeIndex().first { $0.node == tap }?.location.hasSuffix("Panel") == true)
    }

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

    @Test func attachedReplacementStaysInsideItsContainer() throws {
        let store = DocumentStore()
        let group = store.addView(.view)
        let child = try #require(store.addView(.view, into: group))
        store.open(group)
        let tap = store.attachPatch("tap", to: child)
        let snapshot = store.attachPatch("snapshot", to: child)
        let capture = PortRef(node: snapshot, port: "capture")
        #expect(store.connect(from: PortRef(node: tap, port: "tapped"), to: capture))
        store.commitEdit(.replace(tap), kind: PatchKind.button)
        #expect(store.openView == group)
        #expect(store.levelGraph.node(tap)?.kind == PatchKind.button)
        #expect(store.levelGraph.connection(into: capture)?.from == PortRef(node: tap, port: "pressed"))
        #expect(store.document.levelGraph(of: nil).node(tap) == nil)
    }

    @Test func replacementMapsBothEndsOfFeedback() {
        let store = DocumentStore()
        let id = store.addPatch("abs")
        let source = PortRef(node: id, port: "result")
        store.apply("Feedback") { $0.graph.connect(from: source, to: PortRef(node: id, port: "value")) }
        let edit = DocumentStore.CableEdit.replace(id)
        #expect(store.compatiblePatches(for: edit).contains { $0.kind == "add" })
        store.commitEdit(edit, kind: "add")
        #expect(store.document.graph.connections == [Connection(from: source, to: PortRef(node: id, port: "a"))])
    }

    @Test func publishedPatchCannotBeBypassed() throws {
        let store = DocumentStore()
        let group = store.addView(.view)
        store.open(group)
        let left = store.addPatch("round")
        let middle = store.addPatch("abs")
        let right = store.addPatch("round")
        let result = PortRef(node: middle, port: "result")
        #expect(store.connect(from: PortRef(node: left, port: "result"), to: PortRef(node: middle, port: "value")))
        #expect(store.connect(from: result, to: PortRef(node: right, port: "value")))
        #expect(store.bypassing(middle) != nil)
        _ = try #require(store.publish(result, output: true))
        #expect(store.bypassing(middle) == nil)
        #expect(!store.compatiblePatches(for: .replace(middle)).contains { $0.kind == "spring" })
    }

    @Test func dropOnCableSplicesAndUndoesTheWholeGesture() throws {
        let store = DocumentStore()
        let source = PortRef(node: store.addPatch("abs", at: Point2(x: 48, y: 160)), port: "result")
        let target = PortRef(node: store.addPatch("round", at: Point2(x: 620, y: 160)), port: "value")
        let id = store.addPatch("abs", at: Point2(x: 324, y: 360))
        #expect(store.connect(from: source, to: target))
        let before = store.document.graph
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let editor = PatchEditorView(store: store)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 650),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = editor
        editor.update(graph: store.levelGraph, selection: [id], reveal: nil, layers: store.document.screen)
        let frame = try #require(editor.layoutFrame(of: id))
        let from = try #require(editor.portPoint(source, output: true))
        let to = try #require(editor.portPoint(target, output: false))
        let drop = PatchEditorView.Cable(from: from, to: to).point(at: 0.5)
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ time: TimeInterval) -> NSEvent {
            let p = CGPoint(x: editor.panOffset.x + point.x * editor.zoomScale,
                            y: editor.panOffset.y + point.y * editor.zoomScale)
            return NSEvent.mouseEvent(with: type, location: editor.convert(p, to: nil), modifierFlags: [],
                timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        undo.beginUndoGrouping()
        editor.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: frame.midX, y: frame.minY + 8), 1))
        editor.mouseDragged(with: mouse(.leftMouseDragged, drop, 1.1))
        editor.mouseUp(with: mouse(.leftMouseUp, drop, 1.2))
        undo.endUndoGrouping()
        #expect(store.document.graph.connection(into: target)?.from.node == id)
        #expect(store.document.graph.connection(into: PortRef(node: id, port: "value"))?.from == source)
        undo.undo()
        #expect(store.document.graph == before)
    }

    @Test func snapshotFailureAndRemovalDiscardPendingWork() throws {
        let store = DocumentStore()
        let view = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 80))
        let tap = store.attachPatch("tap", to: view)
        let id = store.attachPatch("snapshot", to: view)
        #expect(store.connect(from: PortRef(node: tap, port: "tapped"), to: PortRef(node: id, port: "capture")))
        let runtime = Runtime(document: store.document)
        func request() throws -> Runtime.SnapshotRequest {
            runtime.send(.touchDown(Point2(x: 25, y: 25)))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(Point2(x: 25, y: 25)))
            runtime.tick(dt: 1 / 60)
            return try #require(runtime.snapshotRequests.first)
        }
        func read(_ port: String) -> Value? { runtime.outputValue(PortRef(node: id, port: port)) }
        runtime.tick(dt: 0)
        runtime.completeSnapshot(try request(), image: "snapshot:previous")
        runtime.tick(dt: 1 / 60)
        runtime.completeSnapshot(try request(), image: nil)
        runtime.tick(dt: 1 / 60)
        #expect(read("failed") == .pulse(true))
        #expect(read("captured") == .pulse(false))
        #expect(read("image") == .text("snapshot:previous"))
        runtime.tick(dt: 1 / 60)
        #expect(read("failed") == .pulse(false))
        let pending = try request()
        let original = store.document
        store.deletePatches([id])
        runtime.update(document: store.document)
        #expect(runtime.snapshotRequests.isEmpty)
        runtime.completeSnapshot(pending, image: "snapshot:late")
        runtime.update(document: original)
        runtime.tick(dt: 1 / 60)
        #expect(read("image") == .text(""))
        #expect(read("captured") == .pulse(false))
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
