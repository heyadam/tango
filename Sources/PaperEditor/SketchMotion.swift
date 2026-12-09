import Foundation
import PaperEngine
import PaperModel

extension SketchChanges {
    // MARK: Motion

    /// A spring's numbers in SwiftUI's terms, Reanimated's and CSS's. The patch's Response is
    /// the period of the undamped spring and Damping its damping ratio (`Spring.step`), which
    /// are SwiftUI's `response` and `dampingFraction`; with a mass of 1 that is a stiffness of
    /// (2π / response)² and a damping of 4π · ratio / response.
    static func springCode(response: Double, damping: Double) -> [String: String] {
        let r = max(response, 0.01)
        let stiffness = pow(2 * Double.pi / r, 2)
        let friction = 4 * Double.pi * damping / r
        var code = [
            "swiftui": ".spring(response: \(Value.format(response)), dampingFraction: \(Value.format(damping)))",
            "reanimated": "withSpring(value, { mass: 1, stiffness: \(format(stiffness)), damping: \(format(friction)) })",
        ]
        if let css = cssSpring(response: response, damping: damping) {
            code["css"] = css
        } else {
            code["css_note"] = "CSS omitted: the spring exceeds 10 seconds or needs more than 240 sample intervals."
        }
        return code
    }

    /// CSS has no spring, so the patch's own spring from 0 to 1 is sampled into a `linear(…)`
    /// easing with enough stops for each wobble. Omit CSS if the spring cannot settle within
    /// the duration and sample limits. `Spring.step` from rest lands directly on each stop.
    private static func cssSpring(response: Double, damping: Double) -> String? {
        func at(_ t: Double) -> Double {
            Spring.step(position: 0, velocity: 0, target: 1, response: response, dampingRatio: damping, dt: t).position
        }
        // The same limits `Spring.step` puts on the numbers.
        let r = response.isFinite ? min(max(response, 0.01), 1000) : 0.4
        let zeta = damping.isFinite ? min(max(damping, 0.01), 1000) : 1
        let omega = 2 * Double.pi / r
        // How fast the distance left shrinks: the envelope, or the slower of the two decays.
        let rate = zeta < 1 ? zeta * omega : omega / (zeta + (zeta * zeta - 1).squareRoot())
        var duration = log(1000) / rate
        for _ in 0..<4 {
            if abs(1 - at(duration)) <= 0.002 { break }
            duration += 1 / rate
        }
        guard duration <= 10, abs(1 - at(duration)) <= 0.002 else { return nil }
        let cycles = zeta < 1 ? duration * omega * (1 - zeta * zeta).squareRoot() / (2 * Double.pi) : 0
        let steps = max((12 * cycles).rounded(.up).whole, 40)
        guard steps <= 240 else { return nil }
        let stops = (1..<steps).map { i -> String in
            let x = (at(duration * Double(i) / Double(steps)) * 1000).rounded() / 1000
            return x == x.rounded() ? Value.format(x) : "\(x)"
        }
        return "\(Value.format((duration * 1000).rounded()))ms linear(\((["0"] + stops + ["1"]).joined(separator: ", ")))"
    }

    /// An easing's numbers. The patch's curves are cubic, so SwiftUI gets the matching
    /// timing curve and not its own, slightly different, ease, and CSS the same handles.
    /// A custom curve keeps the same handle precision as the patch.
    static func easingCode(duration: Double, curve: String) -> [String: String] {
        let duration = duration.isFinite ? max(duration, 0) : 0
        let seconds = Value.format(duration)
        let milliseconds = Value.format((duration * 1000).rounded())
        let handles: String?
        let reanimated: String
        if EasingCurve(rawValue: curve) == nil, let bezier = CubicBezier(curve) {
            let custom = [bezier.x1, bezier.y1, bezier.x2, bezier.y2].map { handle in
                let text = String(handle)
                return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
            }.joined(separator: ", ")
            (handles, reanimated) = (custom, "Easing.bezier(\(custom))")
        } else {
            // Written out, as `Value.format` would cut them to two places.
            let named: (String?, String) = switch EasingCurve(rawValue: curve) ?? .easeInOut {
            case .linear: (nil, "Easing.linear")
            case .easeIn: ("0.55, 0.055, 0.675, 0.19", "Easing.in(Easing.cubic)")
            case .easeOut: ("0.215, 0.61, 0.355, 1", "Easing.out(Easing.cubic)")
            case .easeInOut: ("0.645, 0.045, 0.355, 1", "Easing.inOut(Easing.cubic)")
            }
            (handles, reanimated) = named
        }
        return [
            "swiftui": handles.map { ".timingCurve(\($0), duration: \(seconds))" } ?? ".linear(duration: \(seconds))",
            "reanimated": "withTiming(value, { duration: \(milliseconds), easing: \(reanimated) })",
            "css": "\(milliseconds)ms " + (handles.map { "cubic-bezier(\($0))" } ?? "linear"),
        ]
    }

    static func easingCode(duration: Double, curve: EasingCurve) -> [String: String] {
        easingCode(duration: duration, curve: curve.rawValue)
    }

    private static func format(_ number: Double) -> String { Value.format((number * 10).rounded() / 10) }

    /// Every animation whose feel changed: its own numbers, or the values it moves between.
    func motion(_ old: Side, _ new: Side, _ registry: PatchRegistry) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for node in new.graph.patches where node.kind == "spring" || node.kind == "easing" {
            let before = old.nodes[node.id]
            let drives = self.drives(node, in: new, registry)
            let drove = before.map { self.drives($0, in: old, registry) }

            /// An input's value: its own, or what a control or a Value patch cabled into it
            /// gives (a Spring Editor's Response, a Curve Editor's curve), so tuning a design
            /// tool is a change.
            func input(_ port: String, of node: PatchNode, in side: Side) -> Value? {
                carried(port, of: node, in: side, registry) ?? node.inputs[port]
            }
            func numbers(of node: PatchNode, in side: Side) -> [String: String] {
                func number(_ port: String, _ fallback: Double) -> Double { input(port, of: node, in: side)?.numberValue ?? fallback }
                if node.kind == "spring" {
                    return Self.springCode(response: number("response", 0.4), damping: number("damping", 0.8))
                }
                return Self.easingCode(duration: number("duration", 0.3), curve: input("curve", of: node, in: side)?.textValue ?? "")
            }
            let code = numbers(of: node, in: new)
            let codeBefore = before.map { numbers(of: $0, in: old) }
            guard before == nil || before?.inputs != node.inputs || codeBefore != code || drove != drives else { continue }

            var entry: [String: Any] = ["animation": title(node, in: new, registry), "kind": node.kind]
            entry["status"] = before == nil ? "new" : "changed"
            if let source = node.source { entry["source"] = source }
            entry["code"] = code
            if let before, let codeBefore, before.inputs != node.inputs || codeBefore != code { entry["code_before"] = codeBefore }
            if !drives.isEmpty { entry["drives"] = drives }
            if let drove, drove != drives, !drove.isEmpty { entry["drove_before"] = drove }
            if let start = started(node, in: new, registry) { entry["started_by"] = start }
            out.append(entry)
        }
        return out
    }

    /// What an animation moves: each view property it reaches, straight or through a
    /// Transition, with the two values it goes between.
    private func drives(_ node: PatchNode, in side: Side, _ registry: PatchRegistry) -> [String] {
        var out: [String] = []
        for connection in side.graph.connections where connection.from.node == node.id && connection.from.port == "value" {
            guard let target = side.nodes[connection.to.node] else { continue }
            if target.kind == "transition", connection.to.port == "progress" {
                // An end that a cable sets as the prototype runs is named by where it comes from.
                func value(_ port: String, _ fallback: Double) -> String {
                    let held = carried(port, of: target, in: side, registry)
                    if held == nil, let cable = side.graph.connection(into: PortRef(node: target.id, port: port)) {
                        return end(cable.from, in: side, registry)
                    }
                    switch held ?? .number(fallback) {
                    case let .number(number): return Value.format(number)
                    case let .point(point): return "(\(Value.format(point.x)), \(Value.format(point.y)))"
                    case let .size(size): return "\(Value.format(size.width)) × \(Value.format(size.height))"
                    case let other: return "\(AssistantToolbox.plain(other))"
                    }
                }
                let range = "\(value("start", 0)) → \(value("end", 1))"
                let ends = side.graph.connections.filter { $0.from.node == target.id }
                out += ends.map { "\(end($0.to, in: side, registry)) \(range)" }
                if ends.isEmpty { out.append("\(title(target, in: side, registry)) \(range)") }
            } else {
                out.append("\(end(connection.to, in: side, registry)) 0 → 1")
            }
        }
        return out.sorted()
    }

    /// The value an input holds while nothing in the prototype changes it: its own when no
    /// cable comes in, else what a control gives or what a chain of Value patches carries
    /// from a control or their own literal. nil when a cable brings anything else (a Spring,
    /// a Scroll, a Receive), whose value changes as the prototype runs.
    private func carried(_ port: String, of node: PatchNode, in side: Side, _ registry: PatchRegistry) -> Value? {
        var input = PortRef(node: node.id, port: port)
        var seen: Set<NodeID> = [node.id]
        while let cable = side.graph.connection(into: input) {
            guard let source = side.nodes[cable.from.node], seen.insert(source.id).inserted else { return nil }
            if PatchKind.controls.contains(source.kind) { return controlValue(cable.from, in: side, registry) }
            guard source.kind == "value" else { return nil }
            input = PortRef(node: source.id, port: "value")
        }
        if input.node == node.id { return node.inputs[port] }
        guard let holder = side.nodes[input.node] else { return nil }
        guard let spec = registry.ports(for: holder).input(input.port) else { return holder.inputs[input.port] }
        return registry.literal(for: spec, of: holder)
    }

    /// What a control's output gives. A control that passes on what its own input is fed (a
    /// Value Graph in the cable, a slider fed from another) is followed back to the control
    /// that sets the value.
    private func controlValue(_ start: PortRef, in side: Side, _ registry: PatchRegistry) -> Value? {
        var output = start
        var seen: Set<NodeID> = []
        while seen.insert(output.node).inserted, let control = side.nodes[output.node] {
            // The output passes on the input of the same name, when that is fed by another
            // control of the same type: a Toggle fed a number turns it into on or off, so it
            // is the Toggle's value that counts there.
            let ports = registry.ports(for: control)
            if let feed = side.graph.connection(into: PortRef(node: control.id, port: output.port)),
               let source = side.nodes[feed.from.node], PatchKind.controls.contains(source.kind),
               let given = registry.ports(for: source).output(feed.from.port)?.type,
               given == ports.input(output.port)?.type, given == ports.output(output.port)?.type {
                output = feed.from
                continue
            }
            return registry.outputsAlone(of: control)[output.port]
        }
        return side.nodes[output.node].flatMap { registry.outputsAlone(of: $0)[output.port] }
    }

    /// What sets an animation off: what feeds its target, and what feeds that.
    private func started(_ node: PatchNode, in side: Side, _ registry: PatchRegistry) -> String? {
        guard let cable = side.graph.connections.first(where: { $0.to.node == node.id && $0.to.port == "target" }),
              let source = side.nodes[cable.from.node] else { return nil }
        var text = end(cable.from, in: side, registry)
        let causes = side.graph.connections.filter { $0.to.node == source.id }.compactMap { feed -> String? in
            guard let origin = side.nodes[feed.from.node] else { return nil }
            let view = origin.kind == PatchKind.view ? nil : origin.layerID.flatMap { side.layers[$0] }?.name
            return "\(feed.to.port) from \(end(feed.from, in: side, registry))" + (view.map { " on \($0)" } ?? "")
        }
        if !causes.isEmpty { text += " (" + causes.sorted().joined(separator: "; ") + ")" }
        return text
    }
}
