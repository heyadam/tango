import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperModel
import SwiftUI
@testable import PaperEditor

/// Design tools in the store: a control takes over what it drives, removing one keeps
/// what it gave, and each is one undo step.
@MainActor
@Suite struct ToolStoreTests {
    func makeStore() -> (DocumentStore, UndoManager) {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    func spring(in store: DocumentStore, _ undo: UndoManager) -> NodeID {
        var id: NodeID!
        step(undo) {
            id = store.addPatch("spring", home: nil)
            store.setLiteral(.number(0.3), node: id, port: "response")
        }
        return id
    }

    @Test func aSliderTakesOverTheValueAndARangeForIt() throws {
        let (store, undo) = makeStore()
        let spring = spring(in: store, undo)
        var tool: UUID!
        var slider: NodeID?
        step(undo) {
            tool = store.addTool(named: "  Feel ")
            slider = store.addControl(PatchKind.slider, to: tool, label: "Bounce", drives: [PortRef(node: spring, port: "response")])
        }
        let id = try #require(slider)
        let node = try #require(store.document.graph.node(id))
        #expect(store.tools.map(\.name) == ["Feel"])
        #expect(store.tools[0].controls == [id])
        #expect(store.label(ofControl: node) == "Bounce")
        #expect(node.inputs["value"] == .number(0.3))
        #expect(node.inputs["min"] == .number(0.05))
        #expect(node.inputs["max"] == .number(2))
        #expect(store.document.graph.connections.contains {
            $0.from == PortRef(node: id, port: "value") && $0.to == PortRef(node: spring, port: "response")
        })
        // One step: undo takes away the control and its cable, not the tool.
        undo.undo()
        #expect(store.document.graph.node(id) == nil)
        #expect(store.tools.count == 0)
    }

    @Test func givenInputsWinOverTheSeededOnes() throws {
        let (store, undo) = makeStore()
        let spring = spring(in: store, undo)
        var slider: NodeID?
        step(undo) {
            slider = store.addControl(PatchKind.slider, to: nil, drives: [PortRef(node: spring, port: "response")],
                                      inputs: ["max": .number(5)])
        }
        let id = try #require(slider)
        let node = try #require(store.document.graph.node(id))
        #expect(node.inputs["max"] == .number(5))
        #expect(store.document.graph.looseControls == [node.id])
        #expect(store.addControl("spring", to: nil) == nil)
    }

    @Test func removingAControlKeepsWhatItGaveInOneStep() throws {
        let (store, undo) = makeStore()
        let spring = spring(in: store, undo)
        var tool: UUID!
        var slider: NodeID!
        step(undo) {
            tool = store.addTool(named: "Feel")
            slider = store.addControl(PatchKind.slider, to: tool, drives: [PortRef(node: spring, port: "response")])
        }
        // A drag is one step.
        step(undo) {
            for value in [0.4, 0.6, 0.9] { store.setLiteral(.number(value), node: slider, port: "value", interactive: true) }
            store.endInteractive("Change Slider")
        }
        #expect(store.document.graph.node(slider)?.inputs["value"] == .number(0.9))
        undo.undo()
        #expect(store.document.graph.node(slider)?.inputs["value"] == .number(0.3))
        undo.redo()

        step(undo) { store.removeControl(slider) }
        #expect(store.document.graph.node(slider) == nil)
        #expect(store.document.graph.node(spring)?.inputs["response"] == .number(0.9))
        #expect(!store.document.graph.connections.contains { $0.to.node == spring })
        #expect(store.tools[0].controls.isEmpty)
        undo.undo()
        #expect(store.document.graph.node(slider) != nil)
        #expect(store.document.graph.node(spring)?.inputs["response"] == .number(0.3))
        #expect(store.tools[0].controls == [slider])
    }

    @Test func removingAToolWithoutKeepingLeavesTheOldValue() {
        let (store, undo) = makeStore()
        let spring = spring(in: store, undo)
        var tool: UUID!
        step(undo) {
            tool = store.addTool(named: "Feel")
            let slider = store.addControl(PatchKind.slider, to: tool, drives: [PortRef(node: spring, port: "response")])!
            store.setLiteral(.number(1.5), node: slider, port: "value")
        }
        step(undo) { store.removeTool(tool, keepValues: false) }
        #expect(store.tools.isEmpty)
        #expect(store.document.graph.patches.filter { PatchKind.controls.contains($0.kind) }.isEmpty)
        #expect(store.document.graph.node(spring)?.inputs["response"] == .number(0.3))
    }

    @Test func aControlOnAViewPropertyBakesIntoTheView() throws {
        let (store, undo) = makeStore()
        var layer: LayerID!
        step(undo) {
            layer = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            store.setProperty(.opacity, of: layer, to: .number(0.8))
        }
        let view = try #require(store.viewNode(for: layer))
        var slider: NodeID!
        step(undo) {
            slider = store.addControl(PatchKind.slider, to: nil, label: "Fade", drives: [PortRef(node: view.id, port: "opacity")])
        }
        let node = try #require(store.document.graph.node(slider))
        #expect(node.inputs["value"] == .number(0.8))
        #expect(node.inputs["max"] == .number(1))
        let runtime = Runtime(document: store.runtimeDocument, registry: store.registry)
        runtime.tick(dt: 1.0 / 60)

        step(undo) { store.setLiteral(.number(0.25), node: slider, port: "value") }
        step(undo) { store.removeControl(slider) }
        #expect(store.document.layer(layer)?.value(.opacity) == .number(0.25))
    }

    @Test func aValueGraphIsTakenOutOfItsCable() throws {
        let (store, undo) = makeStore()
        let spring = spring(in: store, undo)
        var layer: LayerID!
        step(undo) { layer = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 100)) }
        let view = try #require(store.viewNode(for: layer))
        var graph: NodeID!
        step(undo) {
            graph = store.addControl(PatchKind.graph, to: nil, drives: [PortRef(node: view.id, port: "opacity")])
            store.connect(from: PortRef(node: spring, port: "value"), to: PortRef(node: graph, port: "value"))
        }
        step(undo) { store.removeControl(graph) }
        #expect(store.document.graph.connections.contains {
            $0.from == PortRef(node: spring, port: "value") && $0.to == PortRef(node: view.id, port: "opacity")
        })
    }

    @Test func aCurveEditorTakesOverACubicBezier() throws {
        let (store, undo) = makeStore()
        var easing: NodeID!
        step(undo) {
            easing = store.addPatch("easing", home: nil)
            store.setLiteral(.text("cubic-bezier(0.1, 0.2, 0.3, 0.4)"), node: easing, port: "curve")
        }
        var curve: NodeID!
        step(undo) { curve = store.addControl(PatchKind.curve, to: nil, drives: [PortRef(node: easing, port: "curve")]) }
        let node = try #require(store.document.graph.node(curve))
        #expect(node.inputs["x1"] == .number(0.1))
        #expect(node.inputs["y2"] == .number(0.4))
        step(undo) {
            store.setLiteral(.number(0.9), node: curve, port: "x1")
            store.removeControl(curve)
        }
        #expect(store.document.graph.node(easing)?.inputs["curve"] == .text("cubic-bezier(0.9, 0.2, 0.3, 0.4)"))
    }

    @Test func aSpringEditorDrivesBothHalvesOfASpring() throws {
        let (store, undo) = makeStore()
        let spring = spring(in: store, undo)
        var editor: NodeID!
        step(undo) {
            editor = store.addControl(PatchKind.springControl, to: nil, drives: [
                PortRef(node: spring, port: "response"), PortRef(node: spring, port: "damping"),
            ])
        }
        #expect(store.document.graph.node(editor)?.inputs["response"] == .number(0.3))
        let cables = store.document.graph.connections.filter { $0.from.node == editor }
        #expect(Set(cables.map { "\($0.from.port)>\($0.to.port)" }) == ["response>response", "damping>damping"])
    }

    @Test func toolsAreKeptInsideAComponent() throws {
        let (store, undo) = makeStore()
        var layer: LayerID!
        step(undo) { layer = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 100), name: "Card") }
        store.selectedLayers = [layer]
        var component: ComponentID!
        step(undo) { component = store.createComponentFromSelection(named: "Card") }
        store.enterComponent(component)
        var tool: UUID!
        step(undo) {
            tool = store.addTool(named: "Card")
            let root = store.document.screen.id
            let view = store.viewNode(for: root)!
            _ = store.addControl(PatchKind.slider, to: tool, drives: [PortRef(node: view.id, port: "cornerRadius")])
        }
        #expect(store.tools.count == 1)
        store.exitComponent()
        #expect(store.tools.isEmpty)
        #expect(store.document.component(component)?.graph.tools.map(\.name) == ["Card"])
        #expect(store.document.component(component)?.graph.tools.first?.controls.count == 1)
    }

    @Test func movingAndReorderingControls() throws {
        let (store, undo) = makeStore()
        let spring = spring(in: store, undo)
        var a: UUID!, b: UUID!
        var one: NodeID!, two: NodeID!
        step(undo) {
            a = store.addTool(named: "A")
            b = store.addTool(named: "B")
            one = store.addControl(PatchKind.slider, to: a, drives: [PortRef(node: spring, port: "response")])
            two = store.addControl(PatchKind.toggle, to: a)
        }
        step(undo) { store.setToolOrder(a, [two, one]) }
        #expect(store.tools[0].controls == [two, one])
        step(undo) { store.moveControl(one, to: b) }
        #expect(store.tools[0].controls == [two])
        #expect(store.tools[1].controls == [one])
        step(undo) { store.renameTool(b, to: "") }
        #expect(store.tools[1].name == "Tool")
    }

    @Test func suggestedRanges() {
        #expect(ControlRange.suggest(port: "opacity", value: 0.4) == ControlRange(min: 0, max: 1, step: 0.01))
        #expect(ControlRange.suggest(port: "cornerRadius", value: 12) == ControlRange(min: 0, max: 24, step: 0.2))
        #expect(ControlRange.suggest(port: "x", value: -50).min == -100)
        #expect(ControlRange.suggest(port: "x", value: .nan) == ControlRange(min: 0, max: 100, step: 1))
        let range = ControlRange(min: 0, max: 1, step: 0.1)
        #expect(range.fit(0.34) == 0.3)
        #expect(range.fit(7) == 1)
        #expect(range.fit(.nan) == 0)
    }
}

/// What a slider step costs the store, the other half of `ControlLatencyTests`: a value
/// changed `interactive`, which settles nothing when only values moved.
@MainActor
@Suite struct ControlStoreLatencyTests {
    /// Timed only when the numbers are wanted (`ENGINE_PERF=1`), as `ControlLatencyTests` is.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ENGINE_PERF"] != nil, "ENGINE_PERF is not set"))
    func aSliderStepIsCheapForTheStore() throws {
        let environment = ProcessInfo.processInfo.environment
        let steps = environment["ENGINE_PERF"] != nil ? 120 : 10
        var lines: [(String, Double)] = []
        for item in Gallery.items {
            let store = DocumentStore(package: DocumentPackage(document: item.make()))
            let view = store.document.screen.children.first.flatMap { store.viewNode(for: $0.id) }
            let slider = try #require(store.addControl(PatchKind.slider, to: nil, drives: view.map { [PortRef(node: $0.id, port: "opacity")] } ?? []))
            let clock = ContinuousClock()
            let elapsed = clock.measure {
                for step in 0..<steps {
                    store.setLiteral(.number(Double(step % 100) / 100), node: slider, port: "value", interactive: true)
                }
                store.endInteractive("Change Slider")
            }
            lines.append((item.id, (Double(elapsed.components.seconds) * 1e6 + Double(elapsed.components.attoseconds) / 1e12) / Double(steps)))
        }
        if environment["ENGINE_PERF"] != nil {
            let worst = lines.max { $0.1 < $1.1 }!
            print("CONTROL_STORE worst \(worst.0) \(Int(worst.1)) us: " + lines.map { "\($0.0) \(Int($0.1))" }.joined(separator: ", "))
        }
        #expect(lines.allSatisfy { $0.1 < 50_000 }, "\(lines.filter { $0.1 >= 50_000 })")
    }
}

/// The Tools column in the Viewer's window: it widens the window to the right and leaves the
/// prototype as large as it was.
@MainActor
@Suite struct ViewerToolsColumnTests {
    @Test func theColumnWidensTheWindowAndKeepsThePrototype() throws {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store)
        controller.viewerView.usesDevice = false
        defer { controller.close() }
        let panel = controller.viewerPanel
        func content() -> NSSize { panel.contentRect(forFrameRect: panel.frame).size }
        func update(_ tools: Bool) {
            controller.update(document: store.runtimeDocument, restartToken: store.restartToken, shown: false, tools: tools)
        }
        update(false)
        let alone = content()
        update(true)
        let with = content()
        #expect(abs(with.width - (alone.width + ViewerRowView.toolsWidth)) <= 1)
        #expect(abs(with.height - alone.height) <= 1)
        let row = controller.rowView
        row.layoutSubtreeIfNeeded()
        #expect(abs(row.deck.frame.width - alone.width) <= 1)
        #expect(!row.tools.isHidden && abs(row.tools.frame.width - ViewerRowView.toolsWidth) <= 1)
        // A resize by width gives the prototype what is left beside the column.
        #expect(abs(row.prototypeHeight(forContentWidth: with.width) - row.prototypeHeight(forContentHeight: with.height)) <= 2)
        update(false)
        #expect(abs(content().width - alone.width) <= 1)
        #expect(row.tools.isHidden)
    }

    @Test func thePanelShowsEveryKindOfControl() throws {
        let store = DocumentStore()
        var tool: UUID!
        store.transaction("Rig") {
            tool = store.addTool(named: "Everything")
            for kind in PatchKind.controls.sorted() { _ = store.addControl(kind, to: tool) }
        }
        #expect(ToolsPanelView.hasControls(store))
        let host = NSHostingView(rootView: ToolsPanelView(store: store))
        host.frame = NSRect(x: 0, y: 0, width: ViewerRowView.toolsWidth, height: 900)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > 100)
    }
}

/// What Codex's review of the branch found, held.
@MainActor
@Suite struct ToolReviewTests {
    func makeStore() -> (DocumentStore, UndoManager) {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    @Test func aControlThatCannotBeCabledIsNotAddedAtAll() throws {
        let (store, undo) = makeStore()
        var layer: LayerID!
        step(undo) { layer = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 50, height: 50)) }
        let view = try #require(store.viewNode(for: layer))
        let before = store.fullDocument
        var made: NodeID?
        step(undo) {
            made = store.addControl(PatchKind.slider, to: nil, drives: [
                PortRef(node: view.id, port: "opacity"), PortRef(node: view.id, port: "fill"),
            ])
        }
        #expect(made == nil)
        #expect(store.fullDocument == before)
    }

    @Test func aCurveEditorOnANamedCurveKeepsItsShape() throws {
        let (store, undo) = makeStore()
        var easing: NodeID!
        step(undo) {
            easing = store.addPatch("easing", home: nil)
            store.setLiteral(.text("Ease In"), node: easing, port: "curve")
        }
        var curve: NodeID!
        step(undo) { curve = store.addControl(PatchKind.curve, to: nil, drives: [PortRef(node: easing, port: "curve")]) }
        let node = try #require(store.document.graph.node(curve))
        #expect(node.inputs["x1"] == .number(0.55))
        #expect(node.inputs["y2"] == .number(0.19))
        // The same curve, to within what anyone could see.
        let given = CubicBezier(x1: 0.55, y1: 0.055, x2: 0.675, y2: 0.19)
        for t in stride(from: 0.0, through: 1.0, by: 0.1) {
            #expect(abs(given.apply(t) - EasingCurve.easeIn.apply(t)) < 0.05)
        }
        // An easing left at its default is In and Out.
        var other: NodeID!
        step(undo) {
            let plain = store.addPatch("easing", home: nil)
            other = store.addControl(PatchKind.curve, to: nil, drives: [PortRef(node: plain, port: "curve")])
        }
        #expect(store.document.graph.node(other)?.inputs["x1"] == .number(0.645))
    }

    @Test func anXYPadTakesEachAxisFromTheNumberItDrives() throws {
        let (store, undo) = makeStore()
        var layer: LayerID!
        step(undo) { layer = store.addLayer(.view, frame: CGRect(x: 120, y: 80, width: 50, height: 50)) }
        let view = try #require(store.viewNode(for: layer))
        var pad: NodeID!
        step(undo) {
            pad = store.addControl(PatchKind.pad, to: nil, drives: [PortRef(node: view.id, port: "x"), PortRef(node: view.id, port: "y")])
        }
        let node = try #require(store.document.graph.node(pad))
        #expect(node.inputs["value"] == .point(Point2(x: 120, y: 80)))
        #expect(node.inputs["max"] == .point(Point2(x: 240, y: 160)))
        #expect(store.document.layer(layer)?.value(.position) == .point(Point2(x: 120, y: 80)))
        let cables = store.document.graph.connections.filter { $0.from.node == pad }
        #expect(Set(cables.map { "\($0.from.port)>\($0.to.port)" }) == ["x>x", "y>y"])
    }

    @Test func removingACabledControlKeepsWhatArrives() throws {
        let (store, undo) = makeStore()
        var spring: NodeID!, feed: NodeID!, slider: NodeID!
        step(undo) {
            spring = store.addPatch("spring", home: nil)
            slider = store.addControl(PatchKind.slider, to: nil, drives: [PortRef(node: spring, port: "response")])
            store.setLiteral(.number(0.2), node: slider, port: "value")
            feed = store.addPatch("value", home: nil)
            store.setLiteral(.number(0.8), node: feed, port: "value")
            store.connect(from: PortRef(node: feed, port: "value"), to: PortRef(node: slider, port: "value"))
        }
        let runtime = Runtime(document: store.runtimeDocument, registry: store.registry)
        store.runtime = runtime
        runtime.tick(dt: 1.0 / 60)
        step(undo) { store.removeControl(slider) }
        #expect(store.document.graph.node(spring)?.inputs["response"] == .number(0.8))
    }

    @Test func makingAComponentTakesTheToolOfTheControlsThatGoInside() throws {
        let (store, undo) = makeStore()
        var card: LayerID!, other: LayerID!
        step(undo) {
            card = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 100), name: "Card")
            other = store.addLayer(.view, frame: CGRect(x: 0, y: 200, width: 100, height: 100), name: "Other")
        }
        var inside: UUID!, mixed: UUID!
        var corners: NodeID?, fade: NodeID?, stays: NodeID?
        step(undo) {
            let cardView = store.viewNode(for: card)!.id, otherView = store.viewNode(for: other)!.id
            inside = store.addTool(named: "Card")
            corners = store.addControl(PatchKind.slider, to: inside, label: "Corners", drives: [PortRef(node: cardView, port: "cornerRadius")])
            fade = store.addControl(PatchKind.slider, to: inside, label: "Fade", drives: [PortRef(node: cardView, port: "opacity")])
            mixed = store.addTool(named: "Both")
            stays = store.addControl(PatchKind.slider, to: mixed, label: "Other", drives: [PortRef(node: otherView, port: "opacity")])
            store.moveControl(fade!, to: mixed)
        }
        store.selectedLayers = [card]
        var component: ComponentID!
        step(undo) { component = store.createComponentFromSelection(named: "Card") }
        let definition = try #require(store.document.component(component))
        #expect(definition.graph.tools.map(\.name) == ["Card", "Both"])
        #expect(definition.graph.tools.map(\.controls) == [[corners!], [fade!]])
        // Outside: the tool all of whose controls went is gone; the other keeps what stayed.
        #expect(store.tools.map(\.name) == ["Both"])
        #expect(store.tools.first?.controls == [stays!])
        #expect(!store.tools.map(\.id).contains(inside))
    }

    @Test func aDragStartedWhileAColorChangeEndsIsItsOwnStep() throws {
        let (store, undo) = makeStore()
        var color: NodeID!, slider: NodeID!
        step(undo) {
            color = store.addControl(PatchKind.colorControl, to: nil)
            slider = store.addControl(PatchKind.slider, to: nil)
        }
        step(undo) {
            store.setLiteral(.color(.black), node: color, port: "value", interactive: true)
            store.endInteractiveSoon("Change Color")
        }
        step(undo) {
            store.beginGesture()
            store.setLiteral(.number(0.9), node: slider, port: "value", interactive: true)
            store.endInteractive("Change Slider")
        }
        undo.undo()
        #expect(store.document.graph.node(slider)?.inputs["value"] != .number(0.9))
        #expect(store.document.graph.node(color)?.inputs["value"] == .color(.black))
    }

    @Test func anXYPadDrivesYOnlyForInputsNamedForIt() {
        for port in ["y", "offset.y", "positionY", "shadowOffsetY", "height"] { #expect(DocumentStore.namesY(port), "\(port)") }
        for port in ["x", "opacity", "delay", "velocity", "intensity", "width", "Y1"] { #expect(!DocumentStore.namesY(port), "\(port)") }
    }

    @Test func aToolWrittenWithoutANameOrControlsStillOpens() throws {
        let json = #"{"nodes":[],"connections":[],"tools":[{"id":"3E3B5D5A-8B0B-4D6A-9C61-2F1D0B5B1A11"}]}"#
        let graph = try JSONDecoder().decode(Graph.self, from: Data(json.utf8))
        #expect(graph.tools.first?.name == "Tool")
        #expect(graph.tools.first?.controls.isEmpty == true)
    }
}

/// The panel's polish: units, typed values, changed markers and Reset, what a control reaches.
@MainActor
@Suite struct ToolPolishTests {
    func makeStore() -> (DocumentStore, UndoManager) {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    func control(_ label: String, in store: DocumentStore) throws -> NodeID {
        try #require(store.document.graph.nodes.first { PatchKind.controls.contains($0.kind) && $0.name == label }).id
    }

    @Test func unitsComeFromWhatAControlEndsUpChanging() throws {
        let (store, _) = makeStore()
        // Corners goes through a Transition into the card's corner radius; Dimming into the
        // dimming view's opacity.
        #expect(store.unit(ofControl: try control("Corners", in: store)) == .points)
        #expect(store.unit(ofControl: try control("Dimming", in: store)) == .percent)
        #expect(ControlUnit.percent.format(0.4) == "40%")
        #expect(ControlUnit.percent.parse("55%") == 0.55)
        #expect(ControlUnit.percent.parse("55") == 0.55)
        #expect(ControlUnit.points.parse("12 pt") == 12)
        #expect(ControlUnit.degrees.format(45) == "45°")
        #expect(ControlUnit.points.parse("twelve") == nil)
        #expect(ControlUnit.of(port: "rotationZ") == .degrees)
        #expect(ControlUnit.of(port: "damping") == nil)
    }

    @Test func aTypedValueOutsideTheRangeWidensItInOneStep() throws {
        let (store, undo) = makeStore()
        let corners = try control("Corners", in: store)
        step(undo) { store.type(90, into: corners) }
        let node = try #require(store.document.graph.node(corners))
        #expect(node.inputs["value"] == .number(90))
        #expect(node.inputs["max"] == .number(90))
        undo.undo()
        #expect(store.document.graph.node(corners)?.inputs["max"] == .number(60))
        #expect(store.document.graph.node(corners)?.inputs["value"] == .number(28))
    }

    @Test func aMovedControlIsMarkedAndResetPutsTheDesignBack() throws {
        let (store, undo) = makeStore()
        let corners = try control("Corners", in: store)
        let feel = try control("Opening Feel", in: store)
        #expect(!store.isChanged(control: corners))
        step(undo) {
            store.setLiteral(.number(40), node: corners, port: "value")
            store.setLiteral(.number(0.3), node: feel, port: "damping")
        }
        #expect(store.isChanged(control: corners) && store.isChanged(control: feel))
        step(undo) { store.reset(control: corners) }
        #expect(!store.isChanged(control: corners))
        #expect(store.document.graph.node(corners)?.inputs["value"] == .number(28))
        step(undo) { store.reset(tool: store.tools[0].id) }
        #expect(!store.isChanged(control: feel))
        // Reset All is one step.
        undo.undo()
        #expect(store.isChanged(control: feel))
    }

    @Test func aNewControlRemembersTheDesignsValueAndItSurvivesSaving() throws {
        let store = DocumentStore()
        var tool: UUID!, slider: NodeID!
        store.transaction("Rig") {
            let spring = store.addPatch("spring", home: nil)
            store.setLiteral(.number(0.3), node: spring, port: "response")
            tool = store.addTool(named: "Feel")
            slider = store.addControl(PatchKind.slider, to: tool, drives: [PortRef(node: spring, port: "response")])
            store.setLiteral(.number(0.9), node: slider, port: "value")
        }
        #expect(store.original(ofControl: slider) == ["value": .number(0.3)])
        #expect(store.isChanged(control: slider))
        let reopened = try Document.decode(from: store.fullDocument.encoded())
        #expect(reopened.graph.tools.first?.originals[slider] == ["value": .number(0.3)])
        // Moving a control to another tool takes what it remembers along.
        store.transaction("Move") {
            let other = store.addTool(named: "Other")
            store.moveControl(slider, to: other)
        }
        #expect(store.original(ofControl: slider) == ["value": .number(0.3)])
        #expect(store.tools[0].originals.isEmpty)
    }

    @Test func aControlReachesTheViewsItChanges() throws {
        let example = SampleDocuments.card()
        let store = DocumentStore(package: DocumentPackage(document: example.document))
        let dimming = try #require(store.document.graph.nodes.first { $0.name == "Dimming" && $0.kind == PatchKind.slider })
        let reach = store.reach(ofControl: dimming.id)
        #expect(reach.layers == [example.dim])
        #expect(reach.nodes.contains(dimming.id))
        #expect(reach.connections.count == 2)
        let feel = try #require(store.document.graph.nodes.first { $0.name == "Opening Feel" })
        // The spring moves the card, the dimming and the close button.
        #expect(store.reach(ofControl: feel.id).layers.isSuperset(of: [example.card, example.dim, example.close]))
    }
}

/// What Codex's second review found, held.
@MainActor
@Suite struct ToolSecondReviewTests {
    @Test func aMonitorTakesTheTypeOfWhatFeedsTheCable() throws {
        let store = DocumentStore()
        var monitor: NodeID!
        store.transaction("Rig") {
            let source = store.addPatch("value", home: nil)
            store.setLiteral(.number(2), node: source, port: "value")
            let flag = store.addPatch("switch", home: nil)
            store.connect(from: PortRef(node: source, port: "value"), to: PortRef(node: flag, port: "start"))
            monitor = store.addControl(PatchKind.monitor, to: nil, drives: [PortRef(node: flag, port: "start")])
        }
        let node = try #require(store.document.graph.node(monitor))
        #expect(store.registry.valueType(for: node) == .number)
    }

    @Test func samplesTakeAPromptOverSeveralLinesWhole() throws {
        let store = DocumentStore()
        var samples: NodeID!
        store.transaction("Rig") {
            let ask = store.addPatch("aiText", home: nil)
            store.setLiteral(.text("Write a haiku\nabout the sea"), node: ask, port: "prompt")
            samples = store.addControl(PatchKind.samples, to: nil, drives: [PortRef(node: ask, port: "prompt")])
        }
        let written = try #require(store.document.graph.node(samples)?.inputs["samples"]?.textValue)
        #expect(PatchKind.samples(written) == ["Write a haiku\nabout the sea"])
    }

    @Test func aTimingInputKeepsItsOwnUnit() throws {
        let store = DocumentStore()
        var slider: NodeID!
        store.transaction("Rig") {
            let layer = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
            let easing = store.addPatch("easing", home: nil)
            store.connect(from: PortRef(node: easing, port: "value"), to: PortRef(node: store.viewNode(for: layer)!.id, port: "opacity"))
            slider = store.addControl(PatchKind.slider, to: nil, drives: [PortRef(node: easing, port: "duration")])
        }
        #expect(store.unit(ofControl: slider) == .seconds)
    }

    @Test func aSizeReadsAsOneAndASpringThatNeverSettlesSaysSo() {
        #expect(ControlLiveValue.format(.size(Size2(width: 320, height: 180))) == "320 × 180")
        #expect(!SpringCurveView.path(response: 2, damping: 0.1).settles)
        #expect(SpringCurveView.path(response: 0.4, damping: 0.8).settles)
    }
}

/// Modular Viewer tools layout (right side solo, bottom per-cell in variations) and control UX upgrades.
@MainActor
@Suite struct ModularToolsUXTests {
    @Test func toolsMoveToTheBottomOfEachPrototypeInAVariationDeck() throws {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store)
        controller.viewerView.usesDevice = false
        defer { controller.close() }
        let panel = controller.viewerPanel
        let row = controller.rowView
        let deck = controller.deckView
        func content() -> NSSize { panel.contentRect(forFrameRect: panel.frame).size }
        func update(_ tools: Bool) {
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken,
                shown: false, slots: store.viewerDeck.slots, tools: tools
            )
        }

        // Solo without tools -> solo with tools on the right side.
        update(false)
        let alone = content()
        update(true)
        #expect(row.showsTools && !deck.showsBottomTools)
        #expect(abs(content().width - (alone.width + ViewerRowView.toolsWidth)) <= 1)
        #expect(abs(content().height - alone.height) <= 1)

        // Adding a variation slot moves tools to the bottom of every prototype cell.
        let variationStore = DocumentStore()
        store.viewerDeck.add(ViewerSlot(id: "v1", title: "Variation 1", store: variationStore))
        update(true)
        #expect(!row.showsTools && deck.showsBottomTools)
        let multi = content()
        #expect(abs(multi.width - (alone.width * 2 + ViewerDeckView.gap)) <= 2)
        // The trays start closed, each a bar under its prototype.
        #expect(!deck.toolsState.isOpen)
        #expect(abs(multi.height - (alone.height + ViewerDeckView.captionHeight + ViewerDeckView.collapsedToolsHeight)) <= 2)

        // Opening any tray opens them all, the window growing by the trays and each
        // prototype keeping its height; closing gives the height back.
        deck.toolsState.toggle()
        #expect(deck.toolsState.isOpen)
        #expect(abs(content().height - (alone.height + ViewerDeckView.captionHeight + ViewerDeckView.bottomToolsHeight)) <= 2)
        #expect(abs(content().width - multi.width) <= 1)
        deck.toolsState.toggle()
        #expect(abs(content().height - multi.height) <= 1)

        // Hiding tools collapses the bottom trays cleanly.
        update(false)
        #expect(!row.showsTools && !deck.showsBottomTools)
        #expect(abs(content().height - (alone.height + ViewerDeckView.captionHeight)) <= 2)

        // Removing variation slots returns tools to the right side when shown again.
        store.viewerDeck.close(id: "v1")
        update(true)
        #expect(row.showsTools && !deck.showsBottomTools)
        #expect(abs(content().width - (alone.width + ViewerRowView.toolsWidth)) <= 1)
    }

    @Test func hasAnyControlsDetectsToolsInsideVariationSlots() {
        let main = DocumentStore()
        let variation = DocumentStore()
        #expect(!ToolsPanelView.hasAnyControls(main))
        main.viewerDeck.add(ViewerSlot(id: "v1", title: "V1", store: variation))
        #expect(!ToolsPanelView.hasAnyControls(main))
        variation.transaction("Add Tool") {
            let tool = variation.addTool(named: "Feel")
            _ = variation.addControl(PatchKind.slider, to: tool, label: "Speed")
        }
        #expect(!ToolsPanelView.hasControls(main))
        #expect(ToolsPanelView.hasAnyControls(main))
    }

    @Test func resizingSideAndBottomToolsClampsToBounds() {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store)
        controller.viewerView.usesDevice = false
        defer { controller.close() }
        let row = controller.rowView
        let deck = controller.deckView
        row.currentToolsWidth = 999
        #expect(row.currentToolsWidth == ViewerRowView.maxToolsWidth)
        row.currentToolsWidth = 40
        #expect(row.currentToolsWidth == ViewerRowView.minToolsWidth)
        deck.currentBottomToolsHeight = 999
        #expect(deck.currentBottomToolsHeight == ViewerDeckView.maxBottomToolsHeight)
        deck.currentBottomToolsHeight = 10
        #expect(deck.currentBottomToolsHeight == ViewerDeckView.minBottomToolsHeight)
    }

    @Test func setRangeUpdatesBoundsInOneUndoStep() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        var slider: NodeID!
        undo.beginUndoGrouping()
        slider = store.addControl(PatchKind.slider, to: nil, label: "Blur")
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        store.setRange(min: 50, max: 10, step: -2, of: slider)
        undo.endUndoGrouping()
        let node = try #require(store.document.graph.node(slider))
        #expect(node.inputs["min"] == .number(10))
        #expect(node.inputs["max"] == .number(50))
        #expect(node.inputs["step"] == .number(0))
        // The value is brought inside the new range, in the same step.
        let value = store.registry.ports(for: node).input("value").map { store.registry.literal(for: $0, of: node).numberValue }
        #expect(value.map { (10...50).contains($0) } == true)
        undo.undo()
        #expect(store.document.graph.node(slider)?.inputs["max"] != .number(50))
    }

    @Test func springPresetsAndCurveBoundsKeepHandlesInsideWell() {
        #expect(SpringPreset.name(response: 0.3, damping: 0.85) == "Snappy")
        #expect(SpringPreset.name(response: 0.4, damping: 0.55) == "Bouncy")
        #expect(SpringPreset.name(response: 1.7, damping: 0.2) == nil)
        let frac = SpringCurveView.handleFraction(response: 0.5, damping: 0.8)
        let back = SpringCurveView.parameters(forFraction: frac)
        #expect(abs(back.response - 0.5) <= 0.01 && abs(back.damping - 0.8) <= 0.01)

        // Overshoot (y1 = 1.56) and Anticipate (y1 = -0.3) must always sit inside the well.
        let size = CGSize(width: 240, height: 112)
        for preset in CurvePreset.all {
            let range = BezierEditor.yRange(for: preset.bezier)
            let p1 = BezierEditor.place(preset.bezier.x1, preset.bezier.y1, in: size, yRange: range)
            let p2 = BezierEditor.place(preset.bezier.x2, preset.bezier.y2, in: size, yRange: range)
            #expect(p1.y >= 10 && p1.y <= size.height - 10, "\(preset.name) p1 out of well: \(p1)")
            #expect(p2.y >= 10 && p2.y <= size.height - 10, "\(preset.name) p2 out of well: \(p2)")
        }

        // Smart picker layout: short labels segment, long model names use a menu.
        #expect(ControlPickerLayout.usesSegmented(options: ["Compact", "Regular", "Cozy"]))
        #expect(!ControlPickerLayout.usesSegmented(options: ["claude-sonnet-4-5", "claude-opus-4-6", "gemini-2.5-pro"]))
        #expect(!ControlPickerLayout.usesSegmented(options: ["A", "B", "C", "D"]))
    }
}
