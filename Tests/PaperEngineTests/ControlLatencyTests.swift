import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// What one step of a slider in the Tools panel costs the runtime: the document with a new
/// value on a control, handed over (`update(document:)`) and run for a frame, for every
/// gallery example. `ENGINE_PERF=1` prints microseconds a step for each; the test only
/// holds a generous ceiling. In release (`swift test -c release`) is what a person feels.
@Suite struct ControlLatencyTests {
    /// The example with a slider cabled into its first view's opacity, and the slider.
    static func rigged(_ document: Document) -> (Document, NodeID) {
        var document = document
        var slider = PatchNode(kind: PatchKind.slider, position: Point2(x: 0, y: 0))
        slider.inputs["value"] = .number(1)
        let id = document.graph.add(slider)
        if let first = document.screen.children.first, let view = document.graph.viewNode(layer: first.id) {
            document.graph.connect(from: PortRef(node: id, port: "value"), to: PortRef(node: view.id, port: "opacity"))
        }
        return (document, id)
    }

    static func microseconds(_ document: Document, steps: Int) -> Double {
        let (start, slider) = rigged(document)
        let runtime = Runtime(document: start)
        runtime.advance(seconds: 0.2)
        var document = start
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for step in 0..<steps {
                let value = 0.5 + 0.5 * sin(Double(step) / 10)
                document.graph.update(slider) { $0.inputs["value"] = .number(value) }
                runtime.update(document: document)
                runtime.tick(dt: 1.0 / 60)
            }
        }
        return (Double(elapsed.components.seconds) * 1e6 + Double(elapsed.components.attoseconds) / 1e12) / Double(steps)
    }

    @Test(.enabled(if: EnginePerformanceTests.timing, "ENGINE_PERF is not set"))
    func aSliderStepIsCheapInEveryExample() {
        let environment = ProcessInfo.processInfo.environment
        let steps = environment["ENGINE_PERF"] != nil ? 120 : 10
        var lines: [(String, Double)] = []
        for item in Gallery.items {
            lines.append((item.id, Self.microseconds(item.make(), steps: steps)))
        }
        if environment["ENGINE_PERF"] != nil {
            let worst = lines.max { $0.1 < $1.1 }!
            print("CONTROL_LATENCY worst \(worst.0) \(Int(worst.1)) us: " + lines.map { "\($0.0) \(Int($0.1))" }.joined(separator: ", "))
        }
        // A frame at 60 a second is 16 ms; a debug build is several times slower than release.
        #expect(lines.allSatisfy { $0.1 < 50_000 }, "\(lines.filter { $0.1 >= 50_000 })")
    }
}

/// Changing only stored values takes a quicker way through `update(document:)`; what runs
/// afterwards is what compiling the whole document gives.
@Suite struct LiteralUpdateTests {
    @Test func aChangedValueRunsAsAWholeCompileWouldInEveryExample() {
        for item in Gallery.items {
            let (start, slider) = ControlLatencyTests.rigged(item.make())
            let quick = Runtime(document: start)
            let whole = Runtime(document: start)
            whole.compilesWhole = true
            for runtime in [quick, whole] { runtime.advance(seconds: 0.3) }
            var document = start
            // Every number stored on a patch that is not a view moves a little, and the slider.
            for node in document.graph.patches {
                document.graph.update(node.id) { node in
                    for (key, value) in node.inputs { if case let .number(n) = value { node.inputs[key] = .number(n * 0.9 + 0.05) } }
                }
            }
            document.graph.update(slider) { $0.inputs["value"] = .number(0.4) }
            for runtime in [quick, whole] {
                runtime.update(document: document)
                runtime.advance(seconds: 0.5)
            }
            for node in document.graph.nodes {
                for port in PatchRegistry.standard.ports(for: node).outputs {
                    let ref = PortRef(node: node.id, port: port.id)
                    #expect(quick.outputValue(ref) == whole.outputValue(ref), "\(item.id): \(node.kind).\(port.id)")
                }
            }
        }
    }

    @Test func aSliderMovesWhatItDrives() throws {
        let box = Layer(name: "Box", kind: .view, properties: [.size: .size(Size2(width: 10, height: 10))])
        var document = Document(screen: Layer(kind: .screen, children: [box]))
        let (rigged, slider) = ControlLatencyTests.rigged(document)
        document = rigged
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1.0 / 60)
        document.graph.update(slider) { $0.inputs["value"] = .number(0.3) }
        runtime.update(document: document)
        runtime.tick(dt: 1.0 / 60)
        let resolved = try #require(runtime.resolved.children.first)
        #expect(resolved.opacity == 0.3)
    }
}
