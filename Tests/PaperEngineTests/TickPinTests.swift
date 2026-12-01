import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// What making a frame cheaper must not change, where no gallery example would show it
/// (`TickEquivalenceTests` holds the examples).
@Suite struct TickPinTests {
    /// A patch that counts how often it was run, and one that gives a number it was told.
    static func counting(_ number: Double) -> (registry: PatchRegistry, document: Document, counter: NodeID) {
        var registry = PatchRegistry.standard
        registry.register(PatchDefinition(
            kind: "pinSource", name: "Source", category: .math, summary: "Gives a number.",
            outputs: [PortSpec("value", "Value", .number)]
        ) { context in context.outputs[0] = .number(number) })
        registry.register(PatchDefinition(
            kind: "pinCounter", name: "Counter", category: .math, summary: "Counts its runs.",
            inputs: [PortSpec("in", "In", .number)], outputs: [PortSpec("count", "Count", .number)]
        ) { context in
            let runs = (context.state as? Int ?? 0) + 1
            context.state = runs
            context.outputs[0] = .number(Double(runs))
        })
        var graph = Graph()
        let source = graph.add(PatchNode(kind: "pinSource"))
        let counter = graph.add(PatchNode(kind: "pinCounter"))
        graph.connect(from: PortRef(node: source, port: "value"), to: PortRef(node: counter, port: "in"))
        return (registry, Document(graph: graph), counter)
    }

    @Test @MainActor func aPatchRunsOnceForInputsThatStayAndEveryFrameForOneThatIsNotANumber() {
        // Inputs equal to last frame's do not run a patch again.
        let steady = Self.counting(3)
        let runtime = Runtime(document: steady.document, registry: steady.registry)
        for _ in 0..<5 { runtime.tick(dt: 1.0 / 60) }
        #expect(runtime.outputValue(PortRef(node: steady.counter, port: "count")) == .number(1))
        #expect(runtime.inputValue(PortRef(node: steady.counter, port: "in")) == .number(3))

        // Not a number is not equal to itself, so a patch a cable brings one to runs in
        // every frame: comparing inputs has always said so.
        let wild = Self.counting(.nan)
        let other = Runtime(document: wild.document, registry: wild.registry)
        for _ in 0..<5 { other.tick(dt: 1.0 / 60) }
        #expect(other.outputValue(PortRef(node: wild.counter, port: "count")) == .number(5))
    }

    @Test @MainActor func aPatchWithNoCableRunsOnceThenAgainAfterAnEdit() {
        var registry = PatchRegistry.standard
        registry.register(PatchDefinition(
            kind: "pinCounter", name: "Counter", category: .math, summary: "Counts its runs.",
            inputs: [PortSpec("in", "In", .number)], outputs: [PortSpec("count", "Count", .number)]
        ) { context in
            let runs = (context.state as? Int ?? 0) + 1
            context.state = runs
            context.outputs[0] = .number(Double(runs) + context.number(0) * 100)
        })
        var graph = Graph()
        let counter = graph.add(PatchNode(kind: "pinCounter", inputs: ["in": .number(2)]))
        var document = Document(graph: graph)
        let runtime = Runtime(document: document, registry: registry)
        for _ in 0..<4 { runtime.tick(dt: 1.0 / 60) }
        #expect(runtime.outputValue(PortRef(node: counter, port: "count")) == .number(201))
        // Every patch runs once after an edit, with what it holds now.
        let index = document.graph.nodes.firstIndex { $0.id == counter }!
        document.graph.nodes[index].inputs["in"] = .number(5)
        runtime.update(document: document)
        for _ in 0..<4 { runtime.tick(dt: 1.0 / 60) }
        #expect(runtime.outputValue(PortRef(node: counter, port: "count")) == .number(502))
    }

    @Test func aResolvedViewGivesEveryPropertyItsLayerDoes() {
        // What a view has stored is kept packed, found by counting bits: every property
        // of every view of every example reads as the layer says.
        for item in Gallery.items {
            let screen = ComponentExpansion.expand(item.make()).screen
            func check(_ layer: Layer, _ resolved: ResolvedLayer?) {
                guard let resolved else {
                    #expect(!layer.value(.visible).boolValue, "\(item.id): \(layer.name) is missing")
                    return
                }
                for property in LayerProperty.allCases where resolved.value(property) != layer.value(property) {
                    Issue.record("\(item.id): \(layer.name) \(property.rawValue)")
                }
                var next = 0
                for child in layer.children {
                    if child.value(.visible).boolValue {
                        check(child, next < resolved.children.count ? resolved.children[next] : nil)
                        next += 1
                    }
                }
            }
            check(screen, ResolvedLayer(screen))
        }
    }

    @Test func theTwoWaysOfResolvingATreeGiveTheSameTree() {
        for item in Gallery.items {
            let screen = ComponentExpansion.expand(item.make()).screen
            let plain = ResolvedLayer(screen)
            let looped = ResolvedLayer(screen, loops: [:])
            #expect(plain == looped, "\(item.id)")
            #expect(plain.hashValue == looped.hashValue, "\(item.id)")
            #expect(plain.laidOut() == looped.laidOut(), "\(item.id) laid out")
            #expect(plain.instanceCounts() == looped.instanceCounts(), "\(item.id)")
        }
    }

    @Test func aViewDrivenInItsSizingIsLaidOutByWhatDrivesIt() {
        // The facts layout keeps of a view come from its stored values only while nothing
        // that they are read from is driven.
        var grower = Layer(name: "Grower", kind: .view)
        grower.set(.size, .size(Size2(width: 20, height: 20)))
        var fixed = Layer(name: "Fixed", kind: .view)
        fixed.set(.size, .size(Size2(width: 30, height: 20)))
        var stack = Layer(name: "Stack", kind: .view, children: [grower, fixed])
        stack.set(.layout, .text("Stack"))
        stack.set(.axis, .text("Horizontal"))
        stack.set(.size, .size(Size2(width: 200, height: 40)))
        let screen = Layer(name: "Screen", kind: .screen, children: [stack])
        let still = ResolvedLayer(screen).laidOut()
        #expect(still.find(grower.id)?.size.width == 20)
        let driven = ResolvedLayer(screen, overrides: [grower.id: [.widthMode: .text("Grow")]]).laidOut()
        #expect(driven.find(grower.id)?.size.width == 170)
        let looped = ResolvedLayer(screen, loops: [grower.id: [.widthMode: [.text("Grow")], .opacity: [.number(0.5)]]]).laidOut()
        #expect(looped.find(grower.id)?.size.width == 170)
        // Set from outside on a tree already made, as the Canvas does.
        var tree = ResolvedLayer(screen)
        tree.children[0].overrides[.layout] = .text("None")
        tree.children[0].children[0].overrides[.absolute] = .bool(true)
        let loose = tree.laidOut()
        #expect(loose.find(fixed.id)?.overrides[.position] == nil)
    }
}
