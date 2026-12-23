#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel

/// Writes the resolved view tree as the bytes the web player's renderer reads, one buffer a
/// frame, as `Web/FRAME_FORMAT.md` lays them out. One encoder serves one prototype for its
/// whole life: it keeps the strings already sent, so each frame carries only new ones.
///
/// Every frame it makes must reach the decoder, in order: encoding moves its state on (the
/// strings it counts as sent, the drawings it leaves out as unchanged) whether or not the
/// bytes are delivered. The web bridge decodes every tick's frame, so it never drops one; a
/// caller that might must start a new encoder and a new decoder together.
///
/// Neither the table nor what it remembers of views grows for ever. A prototype that polls
/// adds a string (`fetched:<id>`) with every answer, so once the table holds more than
/// `mostStrings` strings (or `mostStringBytes` bytes) and more than twice what the last frame
/// used, the next frame starts it again: it is flagged as a reset, and sends every string it
/// uses as new from index 1. What is remembered of a view that was not in a frame is let go.
public final class FrameEncoder {
    public static let magic: UInt32 = 0x464E_4754
    public static let version: UInt16 = 2

    /// Frame flags: the prototype wants another frame; the string table starts again.
    public static let wantsFrameFlag: UInt16 = 1 << 0
    public static let resetFlag: UInt16 = 1 << 1

    /// How many strings, and how many of their bytes, the table may hold beyond twice what
    /// one frame uses before it is started again.
    public static let mostStrings = 4096
    public static let mostStringBytes = 1 << 20

    /// Strings sent so far, by their index. 0, the empty string, is never sent.
    private var table: [String: UInt32] = [:]
    /// The UTF-8 bytes of every string in `table`.
    private var tableBytes = 0
    /// The frame each string was last used in, and its UTF-8 length, by index (0 unused).
    private var usedIn: [Int] = [-1]
    private var lengths: [Int] = [0]
    /// How many distinct strings, and their bytes, the frame being written uses; then the
    /// last frame's.
    private var liveStrings = 0, liveBytes = 0
    private var lastLiveStrings = 0, lastLiveBytes = 0
    /// Strings first used in the frame being written: sent before its layers.
    private var added: [String] = []
    /// The layers, written first so the strings they add can go before them.
    private var body: [UInt8] = []
    /// What is remembered of each view (by id and repetition) from frame to frame.
    private var slots: [SlotKey: Slot] = [:]
    private var frameNumber = 0
    private var layerCount: UInt32 = 0

    private struct SlotKey: Hashable {
        let id: LayerID
        let instance: Int
    }

    private struct Slot {
        var key: UInt32
        var name: String = ""
        var nameIndex: UInt32 = 0
        var shaderSource: String = ""
        var shaderIndex: UInt32 = 0
        var scene: SceneUse?
        var sceneJSON: String = ""
        var stamp: UInt32 = 0
        /// The frame this view was last written in with a drawing.
        var drewIn = -2
        /// The frame this view was last written in.
        var seenIn = -2
    }

    public init() {}

    /// How many strings have been sent since the table last started, the empty one not counted.
    public var stringCount: Int { table.count }
    /// How many views are remembered.
    public var slotCount: Int { slots.count }
    /// How many times the table has started again.
    public private(set) var resets = 0

    /// The frame for `root`, ready to hand to the renderer. `wantsFrame` is whether the
    /// prototype wants another (`Runtime.needsAnotherFrame`).
    public func encode(_ root: ResolvedLayer, wantsFrame: Bool) -> [UInt8] {
        body.removeAll(keepingCapacity: true)
        added.removeAll(keepingCapacity: true)
        layerCount = 0
        let resetting = table.count > Self.mostStrings && table.count > 2 * lastLiveStrings
            || tableBytes > Self.mostStringBytes && tableBytes > 2 * lastLiveBytes
        if resetting {
            table.removeAll(keepingCapacity: true)
            tableBytes = 0
            usedIn = [-1]
            lengths = [0]
            // Their indices are the old table's: the views start again too.
            slots.removeAll(keepingCapacity: true)
            resets += 1
        }
        liveStrings = 0
        liveBytes = 0
        write(root)
        lastLiveStrings = liveStrings
        lastLiveBytes = liveBytes
        // Views that were not in this frame are let go, when there are enough of them to matter.
        if slots.count > 2 * Int(layerCount) + 64 {
            slots = slots.filter { $0.value.seenIn == frameNumber }
        }
        frameNumber += 1

        var out: [UInt8] = []
        var stringBytes = 0
        for string in added { stringBytes += 4 + string.utf8.count }
        out.reserveCapacity(24 + stringBytes + body.count)
        out.u32(Self.magic)
        out.u16(Self.version)
        out.u16((wantsFrame ? Self.wantsFrameFlag : 0) | (resetting ? Self.resetFlag : 0))
        let size = root.size
        out.f32(size.width)
        out.f32(size.height)
        out.u32(UInt32(added.count))
        for string in added { out.string(string) }
        out.u32(layerCount)
        out.append(contentsOf: body)
        return out
    }

    // MARK: Strings

    private func intern(_ string: String) -> UInt32 {
        if string.isEmpty { return 0 }
        if let index = table[string] { return use(index) }
        let index = UInt32(table.count + 1)
        table[string] = index
        let length = string.utf8.count
        tableBytes += length
        usedIn.append(-1)
        lengths.append(length)
        added.append(string)
        return use(index)
    }

    /// Counts a string sent before as used in this frame, by its index.
    @discardableResult
    private func use(_ index: UInt32) -> UInt32 {
        guard index != 0, let position = Int(exactly: index), position < usedIn.count,
              usedIn[position] != frameNumber else { return index }
        usedIn[position] = frameNumber
        liveStrings += 1
        liveBytes += lengths[position]
        return index
    }

    // MARK: Layers

    private func write(_ layer: ResolvedLayer) {
        layerCount += 1
        let slotKey = SlotKey(id: layer.id, instance: layer.instance)
        var slot = slots[slotKey] ?? Slot(key: intern("\(layer.id.uuidString)#\(layer.instance)"))
        if slot.name != layer.name || (slot.nameIndex == 0 && !layer.name.isEmpty) {
            slot.name = layer.name
            slot.nameIndex = intern(layer.name)
        }
        // Indices kept from an earlier frame are this frame's use of those strings too.
        use(slot.key)
        use(slot.nameIndex)
        slot.seenIn = frameNumber

        let kind = layer.kind
        let hasText = kind == .text || kind == .textField
        var parts: UInt16 = 0
        if hasText { parts |= 1 << 0 }
        if kind == .image { parts |= 1 << 1 }
        if kind == .symbol { parts |= 1 << 2 }
        if kind == .video { parts |= 1 << 3 }
        if layer.shader != nil { parts |= 1 << 4 }
        if layer.scene != nil { parts |= 1 << 5 }
        if layer.drawing != nil { parts |= 1 << 6 }
        if layer.custom != nil { parts |= 1 << 7 }

        var flags: UInt8 = 0
        if layer.isPage { flags |= 1 << 0 }
        if layer.isEditing { flags |= 1 << 1 }
        if layer.clips { flags |= 1 << 2 }
        if layer.isEnabled { flags |= 1 << 3 }

        body.u32(slot.key)
        body.u32(slot.nameIndex)
        body.append(Self.kindCode(kind))
        body.append(flags)
        body.u16(parts)
        body.u32(UInt32(truncatingIfNeeded: layer.children.count))

        let origin = layer.origin, size = layer.size
        body.f32(origin.x)
        body.f32(origin.y)
        body.f32(size.width)
        body.f32(size.height)
        body.f32(layer.scale)
        body.f32(layer.rotation)
        body.f32(layer.opacity)
        body.f32(layer.value(.cornerRadius).numberValue)
        body.color(layer.value(.fill).colorValue)
        body.color(layer.value(.strokeColor).colorValue)
        body.f32(layer.value(.strokeWidth).numberValue)
        body.color(layer.value(.shadowColor).colorValue)
        body.f32(layer.value(.shadowRadius).numberValue)
        let offset = layer.value(.shadowOffset).pointValue
        body.f32(offset.x)
        body.f32(offset.y)
        body.f32(layer.value(.backgroundBlur).numberValue)

        if hasText {
            body.string(layer.value(.text).textValue)
            body.string(kind == .textField ? layer.value(.placeholder).textValue : "")
            body.u32(intern(layer.value(.fontFamily).textValue))
            body.f32(layer.value(.fontSize).numberValue)
            body.f32(layer.value(.fontWeight).numberValue)
            body.color(layer.value(.textColor).colorValue)
            body.append(Self.alignmentCode(layer.value(.textAlignment).textValue))
            var textFlags: UInt8 = 0
            if layer.value(.italic).boolValue { textFlags |= 1 << 0 }
            if layer.value(.singleLine).boolValue { textFlags |= 1 << 1 }
            if layer.value(.widthMode).textValue == "Auto" { textFlags |= 1 << 2 }
            if layer.value(.heightMode).textValue == "Auto" { textFlags |= 1 << 3 }
            body.append(textFlags)
            // A text field's inner padding, as `LayerRenderer.applyField` resolves it: at
            // most half the width, never below 0. 0 for a text view.
            var padding = 0.0
            if kind == .textField {
                let stored = layer.value(.padding).numberValue
                padding = max(min(stored.isFinite ? stored : 0, size.width / 2), 0)
            }
            body.f32(padding)
        }
        if kind == .image {
            body.u32(intern(layer.value(.image).textValue))
        }
        if kind == .symbol {
            body.u32(intern(layer.value(.symbol).textValue))
            body.f32(layer.value(.fontWeight).numberValue)
        }
        if kind == .video {
            body.u32(intern(layer.value(.video).textValue))
            var videoFlags: UInt8 = 0
            if layer.value(.contentMode).textValue == "Fit" { videoFlags |= 1 << 0 }
            if layer.value(.muted).boolValue { videoFlags |= 1 << 1 }
            if layer.playhead?.isPlaying ?? false { videoFlags |= 1 << 2 }
            if layer.value(.loops).boolValue { videoFlags |= 1 << 3 }
            body.append(videoFlags)
            body.f32(layer.value(.volume).numberValue)
            body.f32(layer.value(.playbackRate).numberValue)
            body.f64(layer.playhead?.time ?? layer.value(.time).numberValue)
        }
        if let shader = layer.shader {
            if slot.shaderSource != shader.source || slot.shaderIndex == 0 {
                slot.shaderSource = shader.source
                slot.shaderIndex = intern(shader.source)
            }
            use(slot.shaderIndex)
            body.u32(slot.shaderIndex)
            body.f64(shader.time)
            let names = shader.values.keys.sorted()
            body.u16(UInt16(truncatingIfNeeded: min(names.count, Int(UInt16.max))))
            for name in names.prefix(Int(UInt16.max)) {
                body.u32(intern(name))
                writeValue(shader.values[name] ?? .number(0))
            }
        }
        if let scene = layer.scene {
            if slot.scene != scene {
                slot.scene = scene
                slot.sceneJSON = Self.json(of: Self.forThePage(scene))
            }
            body.string(slot.sceneJSON)
        }
        if let drawing = layer.drawing {
            let stamp = UInt32(truncatingIfNeeded: drawing.stamp)
            body.u32(stamp)
            if slot.drewIn == frameNumber - 1, slot.stamp == stamp {
                body.u32(0)
            } else {
                body.lengthPrefixed { FrameJSON.write(drawing.commands, into: &$0) }
            }
            slot.stamp = stamp
            slot.drewIn = frameNumber
        }
        if let custom = layer.custom {
            body.u32(intern(custom.kind))
        }
        slots[slotKey] = slot

        for child in layer.children { write(child) }
    }

    private func writeValue(_ value: Value) {
        switch value {
        case let .number(n):
            body.append(0)
            body.f32(n)
        case let .bool(b), let .pulse(b):
            body.append(1)
            body.append(b ? 1 : 0)
        case let .text(t):
            body.append(2)
            body.string(t)
        case let .color(c):
            body.append(3)
            body.color(c)
        case let .point(p):
            body.append(4)
            body.f32(p.x)
            body.f32(p.y)
        case let .size(s):
            body.append(5)
            body.f32(s.width)
            body.f32(s.height)
        case .array, .object:
            body.append(6)
            body.lengthPrefixed { FrameJSON.write(value, into: &$0) }
        }
    }

    static func kindCode(_ kind: LayerKind) -> UInt8 {
        switch kind {
        case .screen: 0
        case .view: 1
        case .ellipse: 2
        case .text: 3
        case .image: 4
        case .symbol: 5
        case .camera: 6
        case .video: 7
        case .textField: 8
        case .component: 9
        }
    }

    static func alignmentCode(_ alignment: String) -> UInt8 {
        switch alignment {
        case "Center": 1
        case "Right": 2
        default: 0
        }
    }

    /// The scene as the page reads it, which knows nothing of shared Materials or Finishes:
    /// each Material's values given to the objects that use it, as the Mac's renderer reads
    /// them, and what a Finish sets of the values the page draws stored on its object.
    static func forThePage(_ scene: SceneUse) -> SceneUse {
        var scene = scene.applyingMaterials()
        for index in scene.objects.indices where scene.objects[index].values["surfaceFinish"] != nil {
            for key in ["metalness", "roughness", "transmission"] where scene.objects[index].values[key] == nil {
                scene.objects[index].values[key] = scene.objects[index].value(key)
            }
        }
        return scene
    }

    /// The scene as JSON, as the document writes it, with any number that is not finite as 0.
    static func json(of scene: SceneUse) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(scene) { return String(decoding: data, as: UTF8.self) }
        // JSON has no infinity: a stand-in that cannot be in the text otherwise, then 0.
        let marker = "\u{1}nonfinite\u{1}"
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: marker, negativeInfinity: marker, nan: marker)
        guard let data = try? encoder.encode(scene) else { return "{}" }
        // The marker is written escaped, inside quotes.
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"\\u0001nonfinite\\u0001\"", with: "0")
    }
}

// MARK: - JSON written by hand

/// JSON for draw commands and for values with no type of their own in a frame, written
/// straight into the frame's bytes. Every number that is not finite is written as 0.
enum FrameJSON {
    static func write(_ commands: [DrawCommand], into out: inout [UInt8]) {
        out.append(UInt8(ascii: "["))
        for (index, command) in commands.enumerated() {
            if index > 0 { out.append(UInt8(ascii: ",")) }
            write(command, into: &out)
        }
        out.append(UInt8(ascii: "]"))
    }

    /// One step as a script's canvas writes it, which `DrawCommand.read` reads back.
    static func write(_ command: DrawCommand, into out: inout [UInt8]) {
        var step = Step()
        out.append(UInt8(ascii: "["))
        switch command {
        case .save: step.name("sv", &out)
        case .restore: step.name("rs", &out)
        case let .translate(x, y): step.name("tr", &out); step.numbers([x, y], &out)
        case let .scale(x, y): step.name("sc", &out); step.numbers([x, y], &out)
        case let .rotate(a): step.name("ro", &out); step.numbers([a], &out)
        case .beginPath: step.name("b", &out)
        case let .move(x, y): step.name("m", &out); step.numbers([x, y], &out)
        case let .line(x, y): step.name("l", &out); step.numbers([x, y], &out)
        case let .quad(a, b, c, d): step.name("q", &out); step.numbers([a, b, c, d], &out)
        case let .curve(a, b, c, d, e, f): step.name("c", &out); step.numbers([a, b, c, d, e, f], &out)
        case let .arc(x, y, radius, start, end, counterclockwise):
            step.name("a", &out); step.numbers([x, y, radius, start, end, counterclockwise ? 1 : 0], &out)
        case let .rect(x, y, w, h): step.name("r", &out); step.numbers([x, y, w, h], &out)
        case let .roundRect(x, y, w, h, radius): step.name("rr", &out); step.numbers([x, y, w, h, radius], &out)
        case let .ellipse(x, y, rx, ry): step.name("e", &out); step.numbers([x, y, rx, ry], &out)
        case .close: step.name("z", &out)
        case let .fill(style): step.name("F", &out); step.style(style, &out)
        case let .stroke(style, line): step.name("S", &out); step.style(style, &out); step.line(line, &out)
        case .clip: step.name("C", &out)
        case let .fillRect(x, y, w, h, style): step.name("fr", &out); step.numbers([x, y, w, h], &out); step.style(style, &out)
        case let .strokeRect(x, y, w, h, style, line):
            step.name("sr", &out); step.numbers([x, y, w, h], &out); step.style(style, &out); step.line(line, &out)
        case let .clearRect(x, y, w, h): step.name("cr", &out); step.numbers([x, y, w, h], &out)
        case let .text(text, x, y, style, font):
            step.name("t", &out); step.text(text, &out); step.numbers([x, y], &out); step.style(style, &out)
            step.numbers([font.size, font.weight], &out); step.text(font.align, &out); step.text(font.baseline, &out)
        case let .image(name, x, y, w, h, alpha):
            step.name("i", &out); step.text(name, &out); step.numbers([x, y, w, h, alpha], &out)
        }
        out.append(UInt8(ascii: "]"))
    }

    /// Commas between the items of one step's array.
    private struct Step {
        var first = true

        mutating func separate(_ out: inout [UInt8]) {
            if first { first = false } else { out.append(UInt8(ascii: ",")) }
        }

        mutating func name(_ name: String, _ out: inout [UInt8]) { text(name, &out) }

        mutating func text(_ text: String, _ out: inout [UInt8]) {
            separate(&out)
            FrameJSON.string(text, into: &out)
        }

        mutating func numbers(_ numbers: [Double], _ out: inout [UInt8]) {
            for number in numbers {
                separate(&out)
                FrameJSON.number(number, into: &out)
            }
        }

        mutating func style(_ style: DrawCommand.Style, _ out: inout [UInt8]) {
            separate(&out)
            FrameJSON.paint(style.paint, into: &out)
            numbers([style.alpha], &out)
            separate(&out)
            if let shadow = style.shadow {
                out.append(UInt8(ascii: "["))
                FrameJSON.hex(shadow.color, into: &out)
                for number in [shadow.blur, shadow.offset.x, shadow.offset.y] {
                    out.append(UInt8(ascii: ","))
                    FrameJSON.number(number, into: &out)
                }
                out.append(UInt8(ascii: "]"))
            } else {
                out.append(contentsOf: "null".utf8)
            }
        }

        mutating func line(_ line: DrawCommand.Line, _ out: inout [UInt8]) {
            numbers([line.width], &out)
            text(line.cap, &out)
            text(line.join, &out)
            separate(&out)
            out.append(UInt8(ascii: "["))
            for (index, dash) in line.dash.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                FrameJSON.number(dash, into: &out)
            }
            out.append(UInt8(ascii: "]"))
        }
    }

    static func paint(_ paint: DrawCommand.Paint, into out: inout [UInt8]) {
        func field(_ name: String, _ number: Double) {
            out.append(UInt8(ascii: ","))
            string(name, into: &out)
            out.append(UInt8(ascii: ":"))
            self.number(number, into: &out)
        }
        func stops(_ stops: [DrawCommand.Stop]) {
            out.append(contentsOf: ",\"stops\":[".utf8)
            for (index, stop) in stops.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                out.append(UInt8(ascii: "["))
                number(stop.at, into: &out)
                out.append(UInt8(ascii: ","))
                hex(stop.color, into: &out)
                out.append(UInt8(ascii: "]"))
            }
            out.append(contentsOf: "]}".utf8)
        }
        switch paint {
        case let .color(color):
            hex(color, into: &out)
        case let .linear(from, to, given):
            out.append(contentsOf: "{\"kind\":\"linear\"".utf8)
            field("x0", from.x); field("y0", from.y); field("x1", to.x); field("y1", to.y)
            stops(given)
        case let .radial(from, radius, to, toRadius, given):
            out.append(contentsOf: "{\"kind\":\"radial\"".utf8)
            field("x0", from.x); field("y0", from.y); field("r0", radius)
            field("x1", to.x); field("y1", to.y); field("r1", toRadius)
            stops(given)
        }
    }

    /// A value as plain JSON: numbers, booleans (a pulse too), text, arrays and objects
    /// (keys sorted) as themselves; a color as "#RRGGBBAA", a point as {"x","y"} and a
    /// size as {"width","height"}.
    static func write(_ value: Value, into out: inout [UInt8]) {
        switch value {
        case let .number(n): number(n, into: &out)
        case let .bool(b), let .pulse(b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case let .text(t): string(t, into: &out)
        case let .color(c): hex(c, into: &out)
        case let .point(p):
            out.append(contentsOf: "{\"x\":".utf8)
            number(p.x, into: &out)
            out.append(contentsOf: ",\"y\":".utf8)
            number(p.y, into: &out)
            out.append(UInt8(ascii: "}"))
        case let .size(s):
            out.append(contentsOf: "{\"width\":".utf8)
            number(s.width, into: &out)
            out.append(contentsOf: ",\"height\":".utf8)
            number(s.height, into: &out)
            out.append(UInt8(ascii: "}"))
        case let .array(items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                write(item, into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case let .object(fields):
            out.append(UInt8(ascii: "{"))
            for (index, key) in fields.keys.sorted().enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                string(key, into: &out)
                out.append(UInt8(ascii: ":"))
                write(fields[key] ?? .number(0), into: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    static func number(_ number: Double, into out: inout [UInt8]) {
        guard number.isFinite else {
            out.append(UInt8(ascii: "0"))
            return
        }
        if number == number.rounded(), abs(number) < 1e15 {
            // Whole numbers, most of what is drawn, without a fraction or an exponent.
            let whole = Int64(number)
            if whole == 0 {
                out.append(UInt8(ascii: "0"))
                return
            }
            var digits = whole.magnitude
            if whole < 0 { out.append(UInt8(ascii: "-")) }
            let start = out.count
            while digits > 0 {
                out.append(UInt8(ascii: "0") + UInt8(digits % 10))
                digits /= 10
            }
            out[start...].reverse()
            return
        }
        // Swift's shortest form that reads back the same: "0.25", "1e-05", "1.5e+20", all JSON.
        out.append(contentsOf: number.description.utf8)
    }

    static func string(_ text: String, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
            case UInt8(ascii: "\\"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
            case UInt8(ascii: "\n"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "n")])
            case UInt8(ascii: "\r"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "r")])
            case UInt8(ascii: "\t"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "t")])
            case 0..<0x20:
                out.append(contentsOf: "\\u00".utf8)
                out.append(hexDigit(byte >> 4))
                out.append(hexDigit(byte & 0xF))
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    /// "#RRGGBBAA", the channels clamped to 0...1 (one that is not a number is 0).
    static func hex(_ color: ColorValue, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        out.append(UInt8(ascii: "#"))
        for channel in [color.red, color.green, color.blue, color.alpha] {
            let byte = UInt8((channel.clampedFinite(0...1) * 255).rounded())
            out.append(hexDigit(byte >> 4))
            out.append(hexDigit(byte & 0xF))
        }
        out.append(UInt8(ascii: "\""))
    }

    private static func hexDigit(_ nibble: UInt8) -> UInt8 {
        nibble < 10 ? UInt8(ascii: "0") + nibble : UInt8(ascii: "A") + nibble - 10
    }
}

// MARK: - Bytes

extension [UInt8] {
    @inline(__always) mutating func u16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    @inline(__always) mutating func u32(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }

    /// A number as an f32: one that is not finite as 0, one too large for an f32 as the
    /// largest of its sign.
    @inline(__always) mutating func f32(_ value: Double) {
        let finite = value.isFinite ? Swift.min(Swift.max(value, -Double(Float.greatestFiniteMagnitude)), Double(Float.greatestFiniteMagnitude)) : 0
        u32(Float(finite).bitPattern)
    }

    @inline(__always) mutating func f64(_ value: Double) {
        let bits = (value.isFinite ? value : 0).bitPattern
        u32(UInt32(truncatingIfNeeded: bits))
        u32(UInt32(truncatingIfNeeded: bits >> 32))
    }

    @inline(__always) mutating func color(_ color: ColorValue) {
        f32(color.red)
        f32(color.green)
        f32(color.blue)
        f32(color.alpha)
    }

    mutating func string(_ string: String) {
        u32(UInt32(truncatingIfNeeded: string.utf8.count))
        append(contentsOf: string.utf8)
    }

    /// A string written by `body` straight into the buffer, its length put before it after.
    mutating func lengthPrefixed(_ body: (inout [UInt8]) -> Void) {
        let at = count
        u32(0)
        body(&self)
        let length = UInt32(truncatingIfNeeded: count - at - 4)
        self[at] = UInt8(truncatingIfNeeded: length)
        self[at + 1] = UInt8(truncatingIfNeeded: length >> 8)
        self[at + 2] = UInt8(truncatingIfNeeded: length >> 16)
        self[at + 3] = UInt8(truncatingIfNeeded: length >> 24)
    }
}
