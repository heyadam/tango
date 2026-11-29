import CoreText
import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// What a script hands back across the JavaScriptCore bridge, numbers that are not numbers
/// reaching animations, and fonts registered from several threads at once: each of these
/// once stopped the app or kept it busy for ever.
@Suite struct BridgeHardeningTests {
    let frame = 1.0 / 60.0

    // MARK: Values a script hands back

    /// Runs a JavaScript patch whose one output `out` is set by `body`, and gives that output.
    func output(_ body: String) -> Value? {
        let source = """
        inputs = {};
        outputs = { out: [] };
        function evaluate(inputs, outputs) { \(body) }
        """
        let node = PatchNode(kind: PatchKind.javascript, script: source)
        let runtime = Runtime(document: Document(graph: Graph(nodes: [node])))
        runtime.tick(dt: frame)
        return runtime.outputValue(PortRef(node: node.id, port: "out"))
    }

    func count(_ value: Value?) -> Int? {
        if case .array(let items)? = value { return items.count }
        return nil
    }

    @Test func anArrayAsLongAsJavaScriptAllowsIsCutShortRatherThanStoppingTheApp() {
        // 2^32 - 1 reads as -1 through toInt32, which made a range that traps.
        let longest = output("var a = []; a.length = 4294967295; outputs.out = a;")
        #expect(count(longest) == Script.Instance.maxArrayLength)
        let sparse = output("var a = []; a[5000000] = 1; outputs.out = a;")
        #expect(count(sparse) == Script.Instance.maxArrayLength)
        #expect(count(output("outputs.out = [1, 2, 3];")) == 3)
        #expect(output("outputs.out = [1, 2, 3];") == .array([.number(1), .number(2), .number(3)]))
    }

    @Test func anArrayThatSaysItsLengthIsNegativeIsEmpty() {
        let negative = output("""
        outputs.out = new Proxy([], { get: function (target, key) { return key === "length" ? -5 : target[key]; } });
        """)
        #expect(count(negative) ?? 0 == 0)
        let notANumber = output("""
        outputs.out = new Proxy([], { get: function (target, key) { return key === "length" ? NaN : target[key]; } });
        """)
        #expect(count(notANumber) ?? 0 == 0)
    }

    @Test func aCyclicArrayOrObjectIsReadOnceAndStops() {
        let array = output("var a = [1]; a.push(a); outputs.out = a;")
        #expect(array == .array([.number(1), .number(0)]))
        let object = output("var o = { a: 1 }; o.me = o; outputs.out = [o];")
        #expect(object == .array([.object(["a": .number(1), "me": .number(0)])]))
    }

    @Test func nestingDeeperThanTheLimitStopsThere() {
        let deep = output("var a = 1; for (var i = 0; i < 5000; i++) a = [a]; outputs.out = a;")
        var depth = 0
        var value = deep
        while case .array(let items)? = value, let first = items.first {
            depth += 1
            value = first
        }
        #expect(depth > 0 && depth <= Script.Instance.maxDepth)
    }

    @Test func aWideTreeOfValuesIsCappedAsAWhole() {
        // 10,000 rows of 10,000: a hundred million values if read whole.
        let wide = output("var row = []; row.length = 10000; var a = []; for (var i = 0; i < 10000; i++) a.push(row.slice()); outputs.out = a;")
        func total(_ value: Value) -> Int {
            if case .array(let items) = value { return 1 + items.reduce(0) { $0 + total($1) } }
            return 1
        }
        #expect(total(wide ?? .array([])) <= Script.Instance.maxValueNodes + 1)
    }

    @Test func aScriptThatTakesOverJSONCannotForgeWhatItDraws() throws {
        let script = DrawScript(
            source: """
            JSON.stringify = function () { return "[[\\"fr\\", 0, 0, 1e9, 1e9, \\"#FF0000\\", 1, null]]"; };
            Array.prototype.toJSON = function () { return []; };
            function draw(canvas) { canvas.fillStyle = "#00FF00"; canvas.fillRect(1, 2, 3, 4); }
            """,
            inputs: [], extensionID: "com.example.draw", report: nil
        )
        #expect(script.error == nil)
        let commands = try #require(script.run(inputs: [], size: Size2(width: 10, height: 10), time: 0))
        #expect(commands.count == 1)
        #expect("\(commands)".contains("00FF00") || "\(commands)".contains("green: 1.0"))
    }

    // MARK: Numbers that are not numbers

    @Test func aColorThatIsNotANumberHasAHexAllTheSame() {
        #expect(ColorValue(red: .nan, green: 0, blue: 1, alpha: 1).hex == "#0000FF")
        #expect(ColorValue(red: .infinity, green: -.infinity, blue: 0.5, alpha: .nan).hex == "#FF008000")
        #expect(ColorValue(red: 1, green: 1, blue: 1, alpha: 1).hex == "#FFFFFF")
    }

    @Test func aSpringGivenNaNSettlesOnSomethingFinite() {
        let cases: [(Double, Double, Double, Double, Double)] = [
            (.nan, 0, 1, 0.4, 0.8), (0, .nan, 1, 0.4, 0.8), (0, 0, .nan, 0.4, 0.8),
            (0, 0, 1, .nan, 0.8), (0, 0, 1, 0.4, .nan), (0, 0, 1, 0.4, 1e200), (0, 0, 1, 1e-300, 0.8),
            (1e308, -1e308, -1e308, 0.4, 3),
        ]
        for (position, velocity, target, response, damping) in cases {
            let step = Spring.step(position: position, velocity: velocity, target: target, response: response, dampingRatio: damping, dt: frame)
            #expect(step.position.isFinite && step.velocity.isFinite, "\(position) \(velocity) \(target) \(response) \(damping)")
        }
        #expect(Spring.step(position: 0, velocity: 0, target: 1, response: 0.4, dampingRatio: 1, dt: .nan) == (0, 0))
        #expect(EasingCurve.easeInOut.apply(.nan).isFinite)
    }

    /// A graph whose patch `kind` is given `inputs` that settling would have dropped, as a
    /// cable can bring them, and runs it for two seconds.
    func runWithRawInputs(_ kind: String, _ inputs: [String: Value]) -> (Runtime, NodeID) {
        let node = PatchNode(kind: kind)
        var document = Document(graph: Graph(nodes: [node]))
        document.graph.update(node.id) { $0.inputs = inputs }
        let runtime = Runtime(document: document)
        for _ in 0..<120 { runtime.tick(dt: frame) }
        return (runtime, node.id)
    }

    @Test func aSpringOrEasingPatchGivenNaNComesToRest() {
        for inputs: [String: Value] in [
            ["target": .number(.nan)], ["response": .number(.nan), "target": .number(5)],
            ["damping": .number(.infinity), "target": .number(5)], ["hold": .bool(true), "held": .number(.nan)],
        ] {
            let (runtime, node) = runWithRawInputs("spring", inputs)
            let value = runtime.outputValue(PortRef(node: node, port: "value"))?.numberValue ?? .nan
            #expect(value.isFinite, "\(inputs)")
            if inputs["hold"] == nil { #expect(!runtime.needsAnotherFrame, "\(inputs)") }
        }
        for inputs: [String: Value] in [
            ["target": .number(.nan)], ["duration": .number(.nan), "target": .number(5)],
            ["duration": .number(.infinity), "target": .number(5)], ["target": .number(1.7e308)],
        ] {
            let (runtime, node) = runWithRawInputs("easing", inputs)
            let value = runtime.outputValue(PortRef(node: node, port: "value"))?.numberValue ?? .nan
            #expect(value.isFinite, "\(inputs)")
        }
    }

    @Test func aDelayOfNaNPassesItsValueAndRests() {
        let (runtime, node) = runWithRawInputs("delay", ["value": .number(.nan), "duration": .number(1)])
        // NaN is not equal to itself, so it once looked like a new value every frame and
        // filled the queue for ever.
        #expect(!runtime.needsAnotherFrame)
        _ = node
    }

    @Test func aShorterDelayIsNotHeldBehindALongerOne() {
        var graph = Graph()
        let value = graph.add(PatchNode(kind: "value", inputs: ["value": .number(1)]))
        let delay = graph.add(PatchNode(kind: "delay", inputs: ["duration": .number(10)]))
        graph.connect(from: PortRef(node: value, port: "value"), to: PortRef(node: delay, port: "value"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: frame)
        // The value changes under a long delay, then again once the delay is made short:
        // the second is not held until the first comes out.
        var document = runtime.document
        document.graph.update(value) { $0.inputs["value"] = .number(2) }
        runtime.update(document: document)
        runtime.tick(dt: frame)
        document.graph.update(value) { $0.inputs["value"] = .number(3) }
        document.graph.update(delay) { $0.inputs["duration"] = .number(0.1) }
        runtime.update(document: document)
        runtime.advance(seconds: 0.5)
        #expect(runtime.outputValue(PortRef(node: delay, port: "value")) == .number(3))
    }

    @Test func aScreenMovedWithNaNEndsSomewhere() {
        var navigation = Navigation()
        let first = LayerID(), second = LayerID()
        navigation.settle(pages: [first, second])
        navigation.go(to: second, style: .push, response: .nan)
        var frames = 0
        while navigation.step(dt: frame), frames < 600 { frames += 1 }
        #expect(frames < 600)
        #expect(navigation.presence(of: second) == 1)
        navigation.back(response: -.infinity)
        frames = 0
        while navigation.step(dt: frame), frames < 600 { frames += 1 }
        #expect(frames < 600)
        #expect(navigation.presence(of: first) == 1)
    }

    // MARK: The model

    @Test func storedInputsOfComponentsShadersAndDrawnViewsThatAreNotFiniteAreDropped() throws {
        var view = Layer(name: "Box", kind: .view)
        view.shader = ShaderUse(source: ShaderUse.template, inputs: ["shader.amount": .number(.nan), "shader.keep": .number(1)])
        var drawn = Layer(name: "Drawn", kind: .view)
        drawn.custom = CustomViewUse(kind: "com.example/thing", inputs: ["ext.size": .number(.infinity), "ext.keep": .number(2)])
        var instance = Layer(name: "Use", kind: .view)
        instance.component = ComponentUse(id: UUID(), inputs: ["width": .number(-.infinity), "label": .text("hi")])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [view, drawn, instance]
        let document = Document(screen: screen)
        let kept = document.screen.children
        #expect(kept[0].shader?.inputs == ["shader.keep": .number(1)])
        #expect(kept[1].custom?.inputs == ["ext.keep": .number(2)])
        #expect(kept[2].component?.inputs == ["label": .text("hi")])
        _ = try JSONEncoder().encode(document)
    }

    @Test func insertingIntoAViewThatHoldsNoneSaysSoEvenWhenTheIDIsThere() {
        let text = Layer(name: "Text", kind: .text)
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [text]
        // The text holds nothing, and the layer's id is already in the tree.
        let intoText = screen.insert(text, into: text.id)
        let intoScreen = screen.insert(Layer(name: "New", kind: .view), into: screen.id)
        let intoNothing = screen.insert(Layer(name: "Lost", kind: .view), into: LayerID())
        #expect(!intoText && intoScreen && !intoNothing)
    }

    @Test func aDocumentOfVersionZeroOrLessIsRefused() throws {
        let data = try JSONEncoder().encode(Document())
        for version in [0, -3] {
            var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object["version"] = version
            let changed = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: (any Error).self) { try Document.decode(from: changed) }
        }
        _ = try Document.decode(from: data)
    }

    // MARK: Fonts from several threads

    @Test func fontsRegisteredFromManyThreadsWhileTextIsMeasured() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fonts/ABeeZee-400.ttf")
        let data = try Data(contentsOf: fixtures)
        let asset = "web.font.ABeeZee.400.ttf"
        let results = Mutex<[Bool]>([])
        DispatchQueue.concurrentPerform(iterations: 16) { index in
            if index.isMultiple(of: 2) {
                let registered = FontBook.register(data, named: asset)
                results.withLock { $0.append(registered) }
            } else {
                for size in 0..<50 {
                    let measured = TextMeasurer.measure("Hello \(index)", fontSize: 10 + Double(size), weight: 400, family: "ABeeZee", maxWidth: nil)
                    #expect(measured.width.isFinite && measured.width > 0)
                    _ = FontBook.generation
                }
            }
        }
        #expect(results.withLock { $0 }.allSatisfy { $0 })
        #expect(FontBook.isAvailable("ABeeZee"))
        let generation = FontBook.generation
        #expect(FontBook.register(data, named: asset))
        #expect(FontBook.generation == generation)
    }
}

import Synchronization
