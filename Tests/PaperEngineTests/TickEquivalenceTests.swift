import CoreGraphics
import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// Holds a change to the runtime to "nothing a frame gives is different": every gallery
/// example is played through one scripted session (rest, taps, typing, drags, two fingers,
/// a trackpad's pinch, an edit while running, a restart) and every frame is written down
/// exactly: the resolved tree, every patch's outputs, and whether another frame is wanted.
///
/// `TICK_DUMP_RECORD=<file>` writes one line a frame (a digest); `TICK_DUMP_COMPARE=<file>`
/// requires the same lines. Record on the code before a change, compare after it.
/// `TICK_DUMP_VERBOSE=<id>` writes that example's frames out in full instead, to find what
/// differs. `TICK_DUMP_ONLY=list,kit` plays only those. Without any of them the test plays
/// a few examples twice and requires the two runs to agree, which is what a recording
/// relies on.
///
/// Nothing written depends on `Hasher` or on the order a dictionary gives: numbers are
/// written by their bits, dictionaries by sorted key, and ids by when they first appeared.
@Suite struct TickEquivalenceTests {
    /// Writes values down the same way in every process.
    struct Scribe {
        var text = ""
        private var names: [UUID: Int] = [:]

        mutating func name(_ id: UUID) -> String {
            if let known = names[id] { return "#\(known)" }
            names[id] = names.count
            return "#\(names.count - 1)"
        }

        static func bits(_ number: Double) -> String { String(number.bitPattern, radix: 16) }

        mutating func write(_ value: Value) {
            switch value {
            case let .number(number): text += "n" + Scribe.bits(number)
            case let .bool(flag): text += flag ? "T" : "F"
            case let .pulse(flag): text += flag ? "P1" : "P0"
            case let .text(words):
                // A fetched picture is named by its request, which is new in every run.
                text += "t\(words.utf8.count):" + (words.hasPrefix("fetched:") ? "fetched" : words)
            case let .color(color):
                text += "c" + [color.red, color.green, color.blue, color.alpha].map(Scribe.bits).joined(separator: ",")
            case let .point(point): text += "p" + Scribe.bits(point.x) + "," + Scribe.bits(point.y)
            case let .size(size): text += "s" + Scribe.bits(size.width) + "," + Scribe.bits(size.height)
            case let .array(values):
                text += "["
                for value in values { write(value); text += ";" }
                text += "]"
            case let .object(entries):
                text += "{"
                for key in entries.keys.sorted() { text += key + "="; write(entries[key]!); text += ";" }
                text += "}"
            }
        }

        mutating func write(named values: [String: Value]) {
            text += "{"
            for key in values.keys.sorted() { text += key + "="; write(values[key]!); text += ";" }
            text += "}"
        }

        /// Anything else (a scene, an effect), by what it is made of.
        mutating func write(any subject: Any) {
            if let value = subject as? Value { return write(value) }
            if let number = subject as? Double { text += "d" + Scribe.bits(number); return }
            if let id = subject as? UUID { text += name(id); return }
            if let words = subject as? String { text += "\"\(words)\""; return }
            if let named = subject as? [String: Value] { return write(named: named) }
            let mirror = Mirror(reflecting: subject)
            guard !mirror.children.isEmpty else {
                text += String(describing: subject)
                return
            }
            if mirror.displayStyle == .dictionary || mirror.displayStyle == .set {
                var parts: [String] = []
                for child in mirror.children {
                    var inner = Scribe()
                    inner.names = names
                    inner.write(any: child.value)
                    parts.append(inner.text)
                }
                text += "<" + parts.sorted().joined(separator: "|") + ">"
                return
            }
            text += "("
            for child in mirror.children {
                text += (child.label ?? "") + ":"
                write(any: child.value)
                text += ","
            }
            text += ")"
        }

        /// A resolved view and everything in it. `everything` also asks for every
        /// property's value, which is how what a view has stored is seen.
        mutating func write(_ layer: ResolvedLayer, everything: Bool) {
            text += "\n" + name(layer.id) + "/\(layer.instance) \(layer.kind) '\(layer.name)'"
            if layer.isPage { text += " page" }
            if layer.isEditing { text += " editing" }
            text += " L" + Scribe.bits(layer.contentLength)
            text += " o{"
            for property in layer.overrides.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                text += property.rawValue + "="
                write(layer.overrides[property]!)
                text += ";"
            }
            text += "}"
            if everything {
                text += " v{"
                for property in LayerProperty.allCases {
                    write(layer.value(property))
                    text += ";"
                }
                text += "}"
            }
            if let shader = layer.shader {
                text += " shader(\(shader.source.utf8.count):\(Scribe.digest(shader.source)) " + Scribe.bits(shader.time)
                write(named: shader.values)
                text += ")"
            }
            if let custom = layer.custom {
                text += " custom(" + custom.kind
                write(named: custom.values)
                text += ")"
            }
            if let scene = layer.scene {
                text += " scene"
                write(any: scene)
            }
            if let drawing = layer.drawing { text += " drawn\(drawing.commands.count)" }
            if let playhead = layer.playhead { text += " at" + Scribe.bits(playhead.time) + (playhead.isPlaying ? "+" : "-") }
            text += " ["
            for child in layer.children { write(child, everything: everything) }
            text += "]"
        }

        /// FNV-1a: the same in every process, unlike `Hasher`.
        static func digest(_ text: String) -> String {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100_0000_01b3
            }
            return String(hash, radix: 16)
        }
    }

    /// One example played through the session: a line for every frame.
    @MainActor static func play(_ item: GalleryItem, verbose: Bool = false, frames limit: Int = .max) -> [String] {
        let document = item.make()
        let runtime = Runtime(document: document)
        let size = document.screen.value(.size).sizeValue
        func at(_ x: Double, _ y: Double) -> Point2 { Point2(x: size.width * x, y: size.height * y) }

        // What happens in each frame, laid end to end.
        var script: [[() -> Void]] = []
        func frame(_ events: InputEvent...) {
            script.append([{ for event in events { runtime.send(event) } }])
        }
        func rest(_ count: Int) { for _ in 0..<count { script.append([]) } }
        func drag(id: Int? = nil, from: Point2, to: Point2, steps: Int, lift: Bool = true) {
            frame(id.map { .touchBegan(id: $0, from) } ?? .touchDown(from))
            for step in 1...steps {
                let t = Double(step) / Double(steps)
                let point = Point2(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                frame(id.map { .touchChanged(id: $0, point) } ?? .touchMoved(point))
            }
            if lift { frame(id.map { .touchEnded(id: $0, to) } ?? .touchUp(to)) }
        }

        rest(20)
        // A tap on some of the views there are, wherever they are, typing after each in case
        // it was a field, and a short drag from a few, as a slider wants.
        runtime.tick(dt: 1.0 / 60)
        var leaves: [Point2] = []
        func gather(_ layer: ResolvedLayer, _ outer: CGAffineTransform) {
            let own = layer.transformToParent.concatenating(outer)
            if layer.children.isEmpty {
                let middle = CGPoint(x: layer.size.width / 2, y: layer.size.height / 2).applying(own)
                if middle.x.isFinite, middle.y.isFinite, middle.x >= 0, middle.y >= 0,
                   middle.x <= size.width, middle.y <= size.height {
                    leaves.append(Point2(x: Double(middle.x), y: Double(middle.y)))
                }
            }
            for child in layer.children { gather(child, own) }
        }
        gather(runtime.resolved, .identity)
        let picked = leaves.isEmpty ? [] : (0..<12).map { leaves[$0 * leaves.count / 12] }
        for (index, point) in picked.enumerated() {
            frame(.touchDown(point))
            rest(1)
            frame(.touchUp(point))
            rest(1)
            frame(.text("ab"))
            frame(.deleteBackward)
            rest(3)
            if index % 4 == 1 {
                drag(from: point, to: Point2(x: point.x + 70, y: point.y + 3), steps: 6)
                rest(4)
            }
        }
        frame(.submit)
        rest(6)
        // Taps all over, each followed by typing in case it landed on a field.
        for row in 0..<4 {
            for column in 0..<3 {
                let point = at(0.18 + 0.32 * Double(column), 0.14 + 0.24 * Double(row))
                frame(.touchDown(point))
                rest(2)
                frame(.touchUp(point))
                rest(1)
                frame(.text("hi"))
                frame(.text("!"), .deleteBackward)
                rest(1)
                frame(.submit)
                rest(2)
            }
        }
        // Drags along both axes, then left to coast.
        drag(from: at(0.5, 0.72), to: at(0.5, 0.3), steps: 14)
        rest(26)
        drag(from: at(0.5, 0.3), to: at(0.52, 0.8), steps: 10)
        rest(16)
        drag(from: at(0.8, 0.45), to: at(0.2, 0.47), steps: 12)
        rest(20)
        drag(from: at(0.2, 0.6), to: at(0.85, 0.6), steps: 8)
        rest(12)
        // From the left edge, as a swipe back.
        drag(from: Point2(x: 4, y: size.height * 0.5), to: at(0.7, 0.5), steps: 10)
        rest(20)
        // A double tap and a long press.
        frame(.touchDown(at(0.5, 0.5)))
        frame(.touchUp(at(0.5, 0.5)))
        rest(3)
        frame(.touchDown(at(0.5, 0.5)))
        frame(.touchUp(at(0.5, 0.5)))
        rest(8)
        frame(.touchDown(at(0.5, 0.38)))
        rest(45)
        frame(.touchUp(at(0.5, 0.38)))
        rest(6)
        // Two fingers that spread and turn.
        frame(.touchBegan(id: 1, at(0.42, 0.5)), .touchBegan(id: 2, at(0.58, 0.5)))
        for step in 1...18 {
            let spread = 0.08 + 0.012 * Double(step)
            let turn = Double(step) * 0.05
            frame(
                .touchChanged(id: 1, at(0.5 - spread * cos(turn), 0.5 - spread * sin(turn))),
                .touchChanged(id: 2, at(0.5 + spread * cos(turn), 0.5 + spread * sin(turn)))
            )
        }
        frame(.touchEnded(id: 1, at(0.3, 0.4)))
        rest(2)
        frame(.touchEnded(id: 2, at(0.7, 0.6)))
        rest(10)
        // A trackpad's pinch, a pointer, a key.
        frame(.pinchBegan(at(0.5, 0.4)))
        for step in 1...8 { frame(.pinchChanged(scale: 1 + 0.1 * Double(step), rotation: 3 * Double(step))) }
        frame(.pinchEnded)
        rest(4)
        for step in 0..<10 { frame(.hover(at(0.2 + 0.06 * Double(step), 0.3 + 0.04 * Double(step)))) }
        frame(.hover(nil))
        frame(.keyDown("a"))
        rest(2)
        frame(.keyUp("a"))
        rest(4)
        // The document is edited while it runs: patches keep their state.
        script.append([{
            var edited = runtime.document
            edited.screen.name += " edited"
            runtime.update(document: edited)
        }])
        rest(4)
        // A finger that wanders, as the performance test's does, and is then taken away.
        frame(.touchBegan(id: 0, at(0.5, 0.5)))
        for step in 1...70 {
            let t = Double(step) / 60
            frame(.touchChanged(id: 0, at(0.5 + 0.3 * sin(t * 2.1 * 4), 0.5 + 0.3 * sin(t * 1.3 * 4))))
        }
        frame(.touchCancelled(id: 0))
        rest(20)
        // A down and its up in one frame, and events that mean nothing.
        frame(.touchDown(at(0.5, 0.2)), .touchUp(at(0.5, 0.2)))
        frame(.touchUp(at(0.1, 0.1)), .touchMoved(at(0.3, 0.3)), .pinchEnded, .submit, .deleteBackward)
        rest(10)
        // Started over.
        script.append([{ runtime.restart() }])
        rest(10)
        frame(.touchDown(at(0.5, 0.5)))
        rest(1)
        frame(.touchUp(at(0.5, 0.5)))
        drag(from: at(0.5, 0.7), to: at(0.5, 0.4), steps: 8)
        rest(50)

        var scribe = Scribe()
        var lines: [String] = []
        for (number, actions) in script.enumerated() where number < limit {
            for action in actions { action() }
            runtime.tick(dt: number % 7 == 3 ? 1.0 / 120 : 1.0 / 60)
            scribe.text = ""
            scribe.write(runtime.resolved, everything: number % 40 == 0)
            scribe.text += "\nouts"
            for node in runtime.document.graph.nodes {
                scribe.text += "\n" + scribe.name(node.id) + " " + node.kind
                for port in runtime.registry.ports(for: node).outputs {
                    scribe.text += " " + port.id + "["
                    for value in runtime.outputValues(PortRef(node: node.id, port: port.id)) {
                        scribe.write(value)
                        scribe.text += ";"
                    }
                    scribe.text += "]"
                }
            }
            let effects = runtime.takeEffects()
            if !effects.isEmpty {
                scribe.text += "\neffects"
                scribe.write(any: effects)
            }
            scribe.text += "\nneeds \(runtime.needsAnotherFrame) editing \(runtime.isEditingText)"
            if verbose {
                lines.append("== \(item.id) \(number)" + scribe.text)
            } else {
                lines.append("\(item.id) \(number) \(Scribe.digest(scribe.text)) \(runtime.needsAnotherFrame ? 1 : 0)")
            }
        }
        return lines
    }

    @Test @MainActor func everyFrameOfEveryExampleIsWhatItWas() throws {
        let environment = ProcessInfo.processInfo.environment
        let only = environment["TICK_DUMP_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        let verbose = environment["TICK_DUMP_VERBOSE"]
        let record = environment["TICK_DUMP_RECORD"]
        let compare = environment["TICK_DUMP_COMPARE"]

        guard record != nil || compare != nil else {
            // Two runs in one process agree: what a recording relies on.
            for item in Gallery.items where only?.contains(item.id) ?? ["card", "list", "controls", "flow"].contains(item.id) {
                let first = Self.play(item, frames: 150)
                let second = Self.play(item, frames: 150)
                #expect(first == second, "\(item.id) is not the same played twice")
            }
            return
        }

        var lines: [String] = []
        for item in Gallery.items where (only?.contains(item.id) ?? true) && (verbose == nil || verbose == item.id) {
            lines += Self.play(item, verbose: verbose != nil)
        }
        let text = lines.joined(separator: "\n") + "\n"
        if let record {
            try text.write(toFile: record, atomically: true, encoding: .utf8)
        }
        if let compare {
            let before = try String(contentsOfFile: compare, encoding: .utf8).split(separator: "\n").map(String.init)
            var different: [String] = []
            for (index, line) in lines.enumerated() where index >= before.count || before[index] != line {
                different.append(line)
            }
            #expect(before.count == lines.count)
            #expect(different.isEmpty, "\(different.count) frames differ, the first: \(different.prefix(5))")
        }
    }
}
