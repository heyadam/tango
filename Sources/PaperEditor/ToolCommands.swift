import Foundation
import PaperEngine
import PaperModel

/// Design tools (`docs/tools.md`): panels of controls, each a patch cabled to what it tunes.
/// These work on what is being edited, the screen's graph or a component's.
extension DocumentStore {
    /// The tools of what is being edited, in panel order.
    public var tools: [DesignTool] { document.graph.tools }

    /// The name a control shows in the panel: its patch's own, or what it is.
    public func label(ofControl node: PatchNode) -> String {
        node.name ?? registry.defaultTitle(for: node)
    }

    @discardableResult
    public func addTool(named name: String) -> UUID {
        let tool = DesignTool(name: Self.toolName(name))
        apply("Add Tool") { $0.graph.tools.append(tool) }
        return tool.id
    }

    public func renameTool(_ id: UUID, to name: String) {
        apply("Rename Tool") { document in
            guard let index = document.graph.tools.firstIndex(where: { $0.id == id }) else { return }
            document.graph.tools[index].name = Self.toolName(name)
        }
    }

    /// Moves a control into `tool` (out of any other), at `index` or last.
    public func moveControl(_ control: NodeID, to tool: UUID, at index: Int? = nil) {
        apply("Move Control") { document in
            guard document.graph.node(control).map({ PatchKind.controls.contains($0.kind) }) == true,
                  let target = document.graph.tools.firstIndex(where: { $0.id == tool }) else { return }
            var original: [String: Value]?
            for i in document.graph.tools.indices {
                document.graph.tools[i].controls.removeAll { $0 == control }
                original = document.graph.tools[i].originals.removeValue(forKey: control) ?? original
            }
            if let original { document.graph.tools[target].originals[control] = original }
            var controls = document.graph.tools[target].controls
            controls.insert(control, at: min(max(index ?? controls.count, 0), controls.count))
            document.graph.tools[target].controls = controls
        }
    }

    /// Puts a tool's controls in this order. Controls it names that are not the tool's are
    /// moved into it; those it leaves out stay, after the ones named.
    public func setToolOrder(_ tool: UUID, _ order: [NodeID]) {
        apply("Reorder Controls") { document in
            guard let target = document.graph.tools.firstIndex(where: { $0.id == tool }) else { return }
            let named = order.filter { id in document.graph.node(id).map { PatchKind.controls.contains($0.kind) } == true }
            for i in document.graph.tools.indices where i != target {
                document.graph.tools[i].controls.removeAll { named.contains($0) }
                for id in named {
                    if let original = document.graph.tools[i].originals.removeValue(forKey: id) {
                        document.graph.tools[target].originals[id] = original
                    }
                }
            }
            let rest = document.graph.tools[target].controls.filter { !named.contains($0) }
            var seen = Set<NodeID>()
            document.graph.tools[target].controls = (named + rest).filter { seen.insert($0).inserted }
        }
    }

    /// Adds a control to `tool` (nil: in no tool), names it `label`, and cables it into each
    /// of `drives`. It takes over the value of the first input it drives, and a range made
    /// for that input (`ControlRange.suggest`); `inputs` set its own inputs over those. One
    /// undo step. Nil, changing nothing, when `kind` is not a control or a cable into one of
    /// `drives` cannot be made (a slider into a color).
    @discardableResult
    public func addControl(
        _ kind: String, to tool: UUID?, label: String? = nil, drives: [PortRef] = [], inputs: [String: Value] = [:]
    ) -> NodeID? {
        guard PatchKind.controls.contains(kind) else { return nil }
        var id: NodeID?
        let start = snapshot
        transaction("Add Control") {
            let node = addPatch(kind, home: nil)
            id = node
            if let label, !label.trimmingCharacters(in: .whitespaces).isEmpty { renamePatch(node, to: label) }
            // A monitor carries what the cable it goes into carries, so it changes nothing on the
            // way: the type of what feeds the inputs it drives, or with no feed, of the input.
            if kind == PatchKind.monitor, let first = drives.first {
                let graph = document.graph
                let fed = drives.lazy.compactMap { ref -> PortType? in
                    guard let cable = graph.connections.first(where: { $0.to == ref }), let source = graph.node(cable.from.node) else { return nil }
                    return self.registry.ports(for: source).output(cable.from.port)?.type
                }.first
                let input = graph.node(first.node).flatMap { self.registry.ports(for: $0).input(first.port)?.type }
                if let type = fed ?? input, registry.definition(kind)?.genericTypes.contains(type) == true {
                    setValueType(type, node: node)
                }
            }
            let seed = seeded(kind, from: drives)
            for (port, value) in seed.merging(inputs, uniquingKeysWith: { _, given in given }) {
                setLiteral(value, node: node, port: port)
            }
            // What the design had, for Reset: the values taken over, or with nothing driven,
            // what the control was given.
            let original = (drives.isEmpty ? seed.merging(inputs, uniquingKeysWith: { _, given in given }) : seed)
                .filter { !Self.rangePorts.contains($0.key) && $0.value.isFinite }
            for target in drives where !connect(from: PortRef(node: node, port: output(of: kind, into: target)), to: target) {
                // Half wired is not what was asked for: put everything back.
                restore(start)
                id = nil
                return
            }
            apply("Add Control") { document in
                // In the level of what it drives, under what is there.
                document.settleHomes(only: [node])
                if let tool, let index = document.graph.tools.firstIndex(where: { $0.id == tool }) {
                    document.graph.tools[index].controls.append(node)
                    if !original.isEmpty { document.graph.tools[index].originals[node] = original }
                }
            }
            let home = document.graph.node(node)?.home
            let spot = freeSpot(inLevel: home)
            apply("Add Control") { $0.graph.update(node) { $0.position = spot } }
        }
        return id
    }

    /// Takes the control off the panel and out of the graph. With `keepValue` what it gives
    /// now is written into each input it drives, so the design looks as it did. A Value
    /// Graph is taken out of its cable instead, joining what fed it to what it fed.
    public func removeControl(_ id: NodeID, keepValue: Bool = true) {
        guard let node = document.graph.node(id), PatchKind.controls.contains(node.kind) else { return }
        transaction(keepValue ? "Remove Control and Keep Value" : "Remove Control") {
            bake(node, keepValue: keepValue)
            apply("Remove Control") { $0.graph.remove(id) }
        }
    }

    /// Removes a tool and its controls, keeping or not what they give. One undo step.
    public func removeTool(_ id: UUID, keepValues: Bool = true) {
        guard let tool = tools.first(where: { $0.id == id }) else { return }
        transaction(keepValues ? "Remove Tool and Keep Values" : "Remove Tool") {
            for control in tool.controls {
                guard let node = document.graph.node(control) else { continue }
                bake(node, keepValue: keepValues)
                apply("Remove Control") { $0.graph.remove(control) }
            }
            apply("Remove Tool") { $0.graph.tools.removeAll { $0.id == id } }
        }
    }

    // MARK: Changes and Reset

    /// A control's inputs that are its range or choices, not its value.
    static let rangePorts: Set<String> = ["min", "max", "step", "options"]

    /// Makes a control's values now the ones Reset goes back to: for values given when it
    /// was made (an agent's starting prompt), which are where the tool starts, not changes.
    public func rememberStart(ofControl id: NodeID) {
        guard let node = document.graph.node(id) else { return }
        let ports = registry.ports(for: node)
        let values = Dictionary(uniqueKeysWithValues: ports.inputs
            .filter { !Self.rangePorts.contains($0.id) }
            .map { ($0.id, registry.literal(for: $0, of: node)) }
            .filter { $0.1.isFinite })
        apply("Add Control") { document in
            guard let index = document.graph.tools.firstIndex(where: { $0.controls.contains(id) }), !values.isEmpty else { return }
            document.graph.tools[index].originals[id] = values
        }
    }

    /// The design's values a control took over, when it is in a tool that knows them.
    public func original(ofControl id: NodeID) -> [String: Value]? {
        tools.lazy.compactMap { $0.originals[id] }.first
    }

    /// Whether a control gives something other than what the design had before it.
    public func isChanged(control id: NodeID) -> Bool {
        guard let original = original(ofControl: id), let node = document.graph.node(id) else { return false }
        let ports = registry.ports(for: node)
        return original.contains { key, value in
            guard let port = ports.input(key) else { return false }
            return registry.literal(for: port, of: node) != value.coerced(to: port.type)
        }
    }

    /// Puts a control back to the design's values. One undo step.
    public func reset(control id: NodeID) {
        guard let original = original(ofControl: id), let node = document.graph.node(id) else { return }
        transaction("Reset \(label(ofControl: node))") {
            for (port, value) in original.sorted(by: { $0.key < $1.key }) { setLiteral(value, node: id, port: port) }
        }
    }

    /// Puts every control of a tool back to the design's values. One undo step.
    public func reset(tool id: UUID) {
        guard let tool = tools.first(where: { $0.id == id }) else { return }
        transaction("Reset \(tool.name)") {
            for control in tool.controls { reset(control: control) }
        }
    }

    /// Writes a value typed for a control, widening its range when the value is outside it,
    /// so the slider can show it. One undo step.
    public func type(_ value: Double, into control: NodeID, port: String = "value") {
        guard value.isFinite, let node = document.graph.node(control) else { return }
        let ports = registry.ports(for: node)
        func number(_ id: String) -> Double? { ports.input(id).map { registry.literal(for: $0, of: node).numberValue } }
        transaction("Change \(label(ofControl: node))") {
            if port == "value", let low = number("min"), let high = number("max") {
                if value < min(low, high) { setLiteral(.number(value), node: control, port: low <= high ? "min" : "max") }
                if value > max(low, high) { setLiteral(.number(value), node: control, port: low <= high ? "max" : "min") }
            }
            setLiteral(.number(value), node: control, port: port)
        }
    }

    /// Updates a slider or stepper's min, max, and step bounds in one undo step.
    public func setRange(min low: Double, max high: Double, step: Double, of control: NodeID) {
        guard low.isFinite, high.isFinite, step.isFinite, let node = document.graph.node(control),
              node.kind == PatchKind.slider || node.kind == PatchKind.stepper else { return }
        let orderedLow = min(low, high)
        let orderedHigh = max(low, high)
        let cleanStep = max(step, 0)
        let current = registry.ports(for: node).input("value").map { registry.literal(for: $0, of: node).numberValue }
        transaction("Change \(label(ofControl: node)) Range") {
            setLiteral(.number(orderedLow), node: control, port: "min")
            setLiteral(.number(orderedHigh), node: control, port: "max")
            setLiteral(.number(cleanStep), node: control, port: "step")
            // The value stays inside the range it is now given, so what the slider shows is
            // what the prototype gets.
            if let current, current.isFinite, current < orderedLow || current > orderedHigh {
                setLiteral(.number(min(max(current, orderedLow), orderedHigh)), node: control, port: "value")
            }
        }
    }

    // MARK: What a control drives

    /// The patches, cables and views a control reaches, following cables downstream through
    /// patches that are not views: what the panel lights up while the pointer is on it.
    public func reach(ofControl id: NodeID) -> ToolHighlight {
        var nodes: Set<NodeID> = [id], connections: Set<Connection> = [], layers: Set<LayerID> = []
        var frontier = [id]
        let graph = document.graph
        while let current = frontier.popLast() {
            for connection in graph.connections where connection.from.node == current {
                connections.insert(connection)
                guard let next = graph.node(connection.to.node), nodes.insert(next.id).inserted else { continue }
                if next.kind == PatchKind.view {
                    if let layer = next.layerID { layers.insert(layer) }
                } else {
                    frontier.append(next.id)
                }
            }
        }
        return ToolHighlight(control: id, nodes: nodes, connections: connections, layers: layers)
    }

    /// The input a control's value ends up in: the first view property it reaches, or else
    /// the input it is cabled into. For its unit.
    func destination(ofControl id: NodeID) -> String? {
        let graph = document.graph
        var frontier = [id], seen: Set<NodeID> = [id]
        var first: String?
        while !frontier.isEmpty {
            var next: [NodeID] = []
            for current in frontier {
                for connection in graph.connections where connection.from.node == current {
                    first = first ?? connection.to.port
                    guard let target = graph.node(connection.to.node) else { continue }
                    if target.kind == PatchKind.view { return connection.to.port }
                    if seen.insert(target.id).inserted { next.append(target.id) }
                }
            }
            frontier = next
        }
        return first
    }

    /// How a control's number reads: points, degrees, a percentage, seconds.
    /// The input a control is cabled into says first (an Easing's Duration is seconds,
    /// whatever the animation moves); only when it has no unit of its own does the view
    /// property the value ends up in say.
    public func unit(ofControl id: NodeID) -> ControlUnit? {
        let direct = document.graph.connections.filter { $0.from.node == id }.map(\.to.port)
        if let own = direct.lazy.compactMap(ControlUnit.of(port:)).first { return own }
        guard let port = destination(ofControl: id) else { return nil }
        return ControlUnit.of(port: port)
    }

    // MARK: Helpers

    private static func toolName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Tool" : trimmed
    }

    /// Which output of a control goes into an input: a Spring Editor's Response into a
    /// Response, its Damping into a Damping; an XY Pad's point into a point, else its X, or
    /// its Y into an input named for height or y; every other control's first output.
    func output(of kind: String, into target: PortRef) -> String {
        let id = target.port.lowercased()
        switch kind {
        case PatchKind.springControl:
            return id.contains("damp") ? "damping" : "response"
        case PatchKind.curve:
            return "curve"
        case PatchKind.button:
            return "pressed"
        case PatchKind.pad:
            let type = document.graph.node(target.node).flatMap { registry.ports(for: $0).input(target.port)?.type }
            if type == .point { return "value" }
            return Self.namesY(target.port) ? "y" : "x"
        default:
            return "value"
        }
    }

    /// Whether an input is the Y of something: `y`, `offset.y`, `positionY`, `height`; not
    /// `opacity` or `delay`, which only end in the letter.
    static func namesY(_ port: String) -> Bool {
        let lower = port.lowercased()
        if lower == "y" || lower.hasSuffix(".y") || lower.hasSuffix("_y") || lower.contains("height") { return true }
        // A capital Y ending a name in camel case: positionY, shadowOffsetY.
        return port.count > 1 && port.hasSuffix("Y") && port.dropLast().last?.isLowercase == true
    }

    /// A new control's own values, from the input it drives first: that input's value, and a
    /// range made for it. An XY Pad takes each axis from the input it drives with it.
    private func seeded(_ kind: String, from drives: [PortRef]) -> [String: Value] {
        if kind == PatchKind.pad { return seededPad(drives) }
        guard let target = drives.first, let node = document.graph.node(target.node),
              let port = registry.ports(for: node).input(target.port) else { return [:] }
        let current = literal(for: port, of: node)
        switch kind {
        case PatchKind.slider, PatchKind.stepper:
            let value = current.numberValue
            var range = ControlRange.suggest(port: target.port, value: value)
            if kind == PatchKind.stepper { range.step = max(range.step.rounded(), 1) }
            // A value already outside the usual range widens it.
            range.min = min(range.min, value)
            range.max = max(range.max, value)
            return ["value": .number(value), "min": .number(range.min), "max": .number(range.max), "step": .number(range.step)]
        case PatchKind.graph:
            return ["value": .number(current.numberValue)]
        case PatchKind.monitor, PatchKind.prompt:
            return ["value": current]
        case PatchKind.samples:
            // What is there now is the first sample, whole, so taking it over changes nothing:
            // text over several lines is kept as one sample by a rule after it.
            let text = current.textValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let sample = text.contains(where: \.isNewline) ? text + "\n---" : text
            return ["samples": .text(text.isEmpty ? "First sample\nSecond sample" : sample), "index": .number(0)]
        case PatchKind.springControl:
            // The other of the pair comes from the same patch, when it has one.
            var out: [String: Value] = [:]
            for (mine, theirs) in [("response", "response"), ("damping", "damping")] {
                if let other = registry.ports(for: node).input(theirs) { out[mine] = .number(literal(for: other, of: node).numberValue) }
            }
            return out
        case PatchKind.curve:
            // A named curve becomes its Bézier, so taking it over changes nothing.
            let text = current.textValue
            let bezier = CubicBezier(text) ?? EasingCurve(rawValue: text)?.bezier ?? EasingCurve.easeInOut.bezier
            return ["x1": .number(bezier.x1), "y1": .number(bezier.y1), "x2": .number(bezier.x2), "y2": .number(bezier.y2)]
        case PatchKind.picker:
            let text = current.textValue
            let options = port.options.isEmpty ? (text.isEmpty ? [] : [text]) : port.options
            return ["value": .text(text), "options": .text(options.isEmpty ? "A, B" : options.joined(separator: ", "))]
        case PatchKind.toggle, PatchKind.colorControl, PatchKind.textControl:
            return ["value": current]
        default:
            return [:]
        }
    }

    /// An XY Pad's point and range: a point input it drives gives both axes, a number input
    /// the axis it drives with its X or Y. An axis nothing gives stays at the middle of 0…1.
    private func seededPad(_ drives: [PortRef]) -> [String: Value] {
        var value = Point2(x: 0.5, y: 0.5)
        var low = Point2(x: 0, y: 0), high = Point2(x: 1, y: 1)
        func take(_ axis: String, _ v: Double, port: String) {
            // An offset of nothing sits in the middle of the pad, free to go either way.
            let range = v == 0 && ControlRange.suggest(port: port, value: 0).min == 0
                ? ControlRange(min: -50, max: 50, step: 1)
                : ControlRange.suggest(port: port, value: v)
            if axis == "x" {
                (value.x, low.x, high.x) = (v, min(range.min, v), max(range.max, v))
            } else {
                (value.y, low.y, high.y) = (v, min(range.min, v), max(range.max, v))
            }
        }
        for target in drives.reversed() {
            guard let node = document.graph.node(target.node), let port = registry.ports(for: node).input(target.port) else { continue }
            let current = literal(for: port, of: node)
            if case let .point(point) = current {
                take("x", point.x, port: "x")
                take("y", point.y, port: "y")
            } else {
                take(output(of: PatchKind.pad, into: target), current.numberValue, port: target.port)
            }
        }
        return ["value": .point(value), "min": .point(low), "max": .point(high)]
    }

    /// Writes what a control gives into each input it drives (`keepValue`), or for a Value
    /// Graph joins what fed it to what it fed. A control fed by a cable gives what arrives,
    /// as the panel shows it, when the prototype is running.
    private func bake(_ node: PatchNode, keepValue: Bool) {
        let cables = document.graph.connections.filter { $0.from.node == node.id }
        if PatchKind.watchers.contains(node.kind),
           let feed = document.graph.connections.first(where: { $0.to.node == node.id && $0.to.port == "value" }) {
            for cable in cables { connect(from: feed.from, to: cable.to) }
            return
        }
        // A button gives nothing to keep: its pulse is a moment, not a value.
        guard keepValue, node.kind != PatchKind.button else { return }
        let outputs = registry.outputsAlone(of: node)
        let fed = document.graph.connections.contains { $0.to.node == node.id }
        for cable in cables {
            let live = fed ? runtime?.outputValue(cable.from).flatMap { $0.isFinite ? $0 : nil } : nil
            guard let value = live ?? outputs[cable.from.port], let target = document.graph.node(cable.to.node) else { continue }
            let type = registry.ports(for: target).input(cable.to.port)?.type
            disconnect(input: cable.to)
            setLiteral(type.flatMap { value.coerced(to: $0) } ?? value, node: cable.to.node, port: cable.to.port)
        }
    }
}

/// What the panel lights up while the pointer is on a control: the patches and cables it
/// reaches in the graph, and the views it changes in the Viewer.
public struct ToolHighlight: Equatable, Sendable {
    public var control: NodeID
    public var nodes: Set<NodeID>
    public var connections: Set<Connection>
    public var layers: Set<LayerID>
}

/// How a control's number is shown and typed: with a suffix, and scaled (opacity 0.4 reads
/// "40%").
public struct ControlUnit: Equatable, Sendable {
    public var suffix: String
    public var scale: Double

    public static let points = ControlUnit(suffix: " pt", scale: 1)
    public static let degrees = ControlUnit(suffix: "°", scale: 1)
    public static let percent = ControlUnit(suffix: "%", scale: 100)
    public static let seconds = ControlUnit(suffix: " s", scale: 1)

    /// The unit of an input, by its id; nil for a plain number.
    public static func of(port: String) -> ControlUnit? {
        let id = port.lowercased()
        if id.hasPrefix("rotation") || id == "angle" { return .degrees }
        if id == "opacity" || id == "alpha" { return .percent }
        if ["duration", "delay", "response"].contains(id) { return .seconds }
        let lengths = [
            "x", "y", "width", "height", "position", "size", "cornerradius", "fontsize", "spacing", "strokewidth",
            "shadowradius", "shadowoffset", "backgroundblur", "lineheight", "letterspacing",
        ]
        if lengths.contains(id) || id.hasPrefix("padding") || id.hasPrefix("frame") { return .points }
        return nil
    }

    /// A number as it reads with this unit.
    public func format(_ value: Double) -> String { Value.format(value * scale) + suffix }

    /// The number typed, in the control's own terms; the suffix may be left off.
    public func parse(_ text: String) -> Double? {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        let bare = suffix.trimmingCharacters(in: .whitespaces)
        if !bare.isEmpty, trimmed.hasSuffix(bare) { trimmed = String(trimmed.dropLast(bare.count)).trimmingCharacters(in: .whitespaces) }
        guard let number = Double(trimmed), number.isFinite else { return nil }
        return number / scale
    }
}
