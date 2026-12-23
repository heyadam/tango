#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel

/// The controls a design tool is made of (`docs/tools.md`): patches whose output is cabled
/// to the inputs they tune, and whose range and choices are their own inputs. Each passes
/// its value through as it is: the Tools panel clamps and snaps what it writes, so the
/// engine never changes a value because a range did, and removing a control can keep
/// exactly what it gave.
extension StandardPatches {
    static let controls: [PatchDefinition] = [
        slider, stepper, toggle, colorControl, picker, textControl, pad, springControl, curve, graph,
        prompt, button, samples, monitor,
    ]

    static let prompt = PatchDefinition(
        kind: PatchKind.prompt, name: "Prompt Editor", category: .control,
        summary: "A prompt in the Tools panel, written over several lines: a system prompt or instructions for an AI patch, edited while the prototype runs.",
        inputs: [PortSpec("value", "Value", .text)],
        outputs: [PortSpec("value", "Value", .text)]
    ) { ctx in ctx.outputs[0] = .text(ctx.text(0)) }

    /// Its Pressed pulse is fired by the runtime when the person presses it in the panel
    /// (`Runtime.press(control:)`); nothing that arrives makes it fire.
    static let button = PatchDefinition(
        kind: PatchKind.button, name: "Button", category: .control,
        summary: "A button in the Tools panel that pulses when pressed: Send to an AI patch again, regenerate, reset.",
        outputs: [PortSpec("pressed", "Pressed", .pulse)]
    )

    static let samples = PatchDefinition(
        kind: PatchKind.samples, name: "Sample Inputs", category: .control,
        summary: "Inputs to try one after another from the Tools panel, such as prompts to send an AI patch. One a line, or separated by lines of ---.",
        inputs: [
            PortSpec("samples", "Samples", .text, .text("First sample\nSecond sample")),
            PortSpec("index", "Index", .number, .number(0)),
        ],
        outputs: [
            PortSpec("value", "Value", .text, .text("First sample")),
            PortSpec("index", "Index", .number),
            PortSpec("count", "Count", .number, .number(2)),
        ]
    ) { ctx in
        let samples = PatchKind.samples(ctx.text(0))
        // Past either end it goes round, so Next on the last is the first again.
        let index = samples.isEmpty ? 0 : ((ctx.number(1).whole % samples.count) + samples.count) % samples.count
        ctx.outputs[0] = .text(samples.isEmpty ? "" : samples[index])
        ctx.outputs[1] = .number(Double(index))
        ctx.outputs[2] = .number(Double(samples.count))
    }

    static let monitor = PatchDefinition(
        kind: PatchKind.monitor, name: "Value Monitor", category: .control,
        summary: "Shows in the Tools panel what passes through it as the prototype runs, such as a model's answer as it streams or the JSON it makes, and passes it on.",
        inputs: [.generic("value", "Value")],
        outputs: [.generic("value", "Value")],
        genericTypes: [.text] + loopValue.filter { $0 != .text } + [.array, .pulse]
    ) { ctx in
        let value = ctx.inputs[0]
        ctx.outputs[0] = value.isFinite ? value : Value.defaultValue(for: ctx.valueType)
    }

    static let slider = PatchDefinition(
        kind: PatchKind.slider, name: "Slider", category: .control,
        summary: "A slider in the Tools panel: a number between Min and Max, in steps of Step (0 slides freely).",
        inputs: [
            PortSpec("value", "Value", .number, .number(0.5)),
            PortSpec("min", "Min", .number, .number(0)),
            PortSpec("max", "Max", .number, .number(1)),
            PortSpec("step", "Step", .number, .number(0)),
        ],
        outputs: [PortSpec("value", "Value", .number, .number(0.5))]
    ) { ctx in ctx.outputs[0] = .number(ctx.number(0).clampedFinite) }

    static let stepper = PatchDefinition(
        kind: PatchKind.stepper, name: "Stepper", category: .control,
        summary: "A stepper in the Tools panel: a number between Min and Max that goes up and down by Step.",
        inputs: [
            PortSpec("value", "Value", .number, .number(0)),
            PortSpec("min", "Min", .number, .number(0)),
            PortSpec("max", "Max", .number, .number(10)),
            PortSpec("step", "Step", .number, .number(1)),
        ],
        outputs: [PortSpec("value", "Value", .number)]
    ) { ctx in ctx.outputs[0] = .number(ctx.number(0).clampedFinite) }

    static let toggle = PatchDefinition(
        kind: PatchKind.toggle, name: "Toggle", category: .control,
        summary: "A switch in the Tools panel: on or off.",
        inputs: [PortSpec("value", "Value", .bool, .bool(false))],
        outputs: [PortSpec("value", "Value", .bool)]
    ) { ctx in ctx.outputs[0] = .bool(ctx.bool(0)) }

    static let colorControl = PatchDefinition(
        kind: PatchKind.colorControl, name: "Color Well", category: .control,
        summary: "A color well in the Tools panel.",
        inputs: [PortSpec("value", "Value", .color, .color(.white))],
        outputs: [PortSpec("value", "Value", .color, .color(.white))]
    ) { ctx in
        let color = ctx.inputs[0]
        ctx.outputs[0] = color.isFinite ? color : .color(.white)
    }

    static let picker = PatchDefinition(
        kind: PatchKind.picker, name: "Picker", category: .control,
        summary: "A picker in the Tools panel: one of its Options, given as text separated by commas. Index is where the choice is in the list, from 0.",
        inputs: [
            PortSpec("value", "Value", .text, .text("A")),
            PortSpec("options", "Options", .text, .text("A, B")),
        ],
        outputs: [
            PortSpec("value", "Value", .text, .text("A")),
            PortSpec("index", "Index", .number),
        ]
    ) { ctx in
        let value = ctx.text(0)
        ctx.outputs[0] = .text(value)
        ctx.outputs[1] = .number(Double(PatchKind.choices(ctx.text(1)).firstIndex(of: value) ?? -1))
    }

    static let textControl = PatchDefinition(
        kind: PatchKind.textControl, name: "Text Field", category: .control,
        summary: "A text field in the Tools panel.",
        inputs: [PortSpec("value", "Value", .text)],
        outputs: [PortSpec("value", "Value", .text)]
    ) { ctx in ctx.outputs[0] = .text(ctx.text(0)) }

    static let pad = PatchDefinition(
        kind: PatchKind.pad, name: "XY Pad", category: .control,
        summary: "A pad in the Tools panel: a point dragged between Min and Max, as a whole and as X and Y.",
        inputs: [
            PortSpec("value", "Value", .point, .point(Point2(x: 0.5, y: 0.5))),
            PortSpec("min", "Min", .point, .point(.zero)),
            PortSpec("max", "Max", .point, .point(Point2(x: 1, y: 1))),
        ],
        outputs: [
            PortSpec("value", "Value", .point, .point(Point2(x: 0.5, y: 0.5))),
            PortSpec("x", "X", .number, .number(0.5)),
            PortSpec("y", "Y", .number, .number(0.5)),
        ]
    ) { ctx in
        let point = ctx.point(0)
        let x = point.x.clampedFinite, y = point.y.clampedFinite
        ctx.outputs[0] = .point(Point2(x: x, y: y))
        ctx.outputs[1] = .number(x)
        ctx.outputs[2] = .number(y)
    }

    static let springControl = PatchDefinition(
        kind: PatchKind.springControl, name: "Spring Editor", category: .control,
        summary: "A spring's Response and Damping in the Tools panel, drawn as the curve they make. Cable them into a Spring Animation.",
        inputs: [
            PortSpec("response", "Response", .number, .number(0.4)),
            PortSpec("damping", "Damping", .number, .number(0.8)),
        ],
        outputs: [
            PortSpec("response", "Response", .number, .number(0.4)),
            PortSpec("damping", "Damping", .number, .number(0.8)),
        ]
    ) { ctx in
        ctx.outputs[0] = .number(ctx.number(0).clampedFinite)
        ctx.outputs[1] = .number(ctx.number(1).clampedFinite)
    }

    static let curve = PatchDefinition(
        kind: PatchKind.curve, name: "Curve Editor", category: .control,
        summary: "A cubic Bézier timing curve in the Tools panel, from its two handles. Cable Curve into an Easing Animation's Curve.",
        inputs: [
            PortSpec("x1", "X1", .number, .number(0.42)),
            PortSpec("y1", "Y1", .number, .number(0)),
            PortSpec("x2", "X2", .number, .number(0.58)),
            PortSpec("y2", "Y2", .number, .number(1)),
        ],
        outputs: [PortSpec("curve", "Curve", .text, .text(CubicBezier(x1: 0.42, y1: 0, x2: 0.58, y2: 1).text))]
    ) { ctx in
        let bezier = CubicBezier(x1: ctx.number(0), y1: ctx.number(1), x2: ctx.number(2), y2: ctx.number(3))
        ctx.outputs[0] = .text(bezier.text)
    }

    static let graph = PatchDefinition(
        kind: PatchKind.graph, name: "Value Graph", category: .control,
        summary: "Plots a number over time in the Tools panel and passes it on. Min and Max fix the scale; both 0 fits it to what it has seen.",
        inputs: [
            PortSpec("value", "Value", .number),
            PortSpec("min", "Min", .number, .number(0)),
            PortSpec("max", "Max", .number, .number(0)),
        ],
        outputs: [PortSpec("value", "Value", .number)]
    ) { ctx in ctx.outputs[0] = .number(ctx.number(0).clampedFinite) }
}

/// The range a new control starts with, from the port it tunes and the value there now.
public struct ControlRange: Sendable, Equatable {
    public var min: Double
    public var max: Double
    public var step: Double

    public init(min: Double, max: Double, step: Double) {
        self.min = min
        self.max = max
        self.step = step
    }

    /// Ports whose range is known: opacity and the like 0 to 1, scale to 2, rotation a half
    /// turn each way, a spring's response and damping, a duration. Anything else runs from 0
    /// to twice its value (a negative one from twice it to 0), in steps of 1, 2 or 5 times a
    /// power of ten, a hundred or so across.
    public static func suggest(port: String, value: Double) -> ControlRange {
        let id = port.lowercased()
        switch id {
        case "opacity", "progress", "alpha", "blur.amount", "y1", "y2", "x1", "x2":
            return ControlRange(min: 0, max: 1, step: 0.01)
        case "scale", "scalex", "scaley":
            return ControlRange(min: 0, max: 2, step: 0.01)
        case "rotation", "rotationx", "rotationy", "rotationz", "angle":
            return ControlRange(min: -180, max: 180, step: 1)
        case "response":
            return ControlRange(min: 0.05, max: 2, step: 0.01)
        case "damping":
            return ControlRange(min: 0.1, max: 1.5, step: 0.01)
        case "duration", "delay":
            return ControlRange(min: 0, max: 2, step: 0.05)
        default:
            break
        }
        let v = value.isFinite ? value : 0
        guard v != 0 else { return ControlRange(min: 0, max: 100, step: 1) }
        let bound = (2 * v).clampedFinite
        let low = v < 0 ? bound : 0
        let high = v < 0 ? 0 : bound
        return ControlRange(min: low, max: high, step: niceStep((high - low).clampedFinite / 100))
    }

    /// The nearest of 1, 2 or 5 times a power of ten at or under `span`.
    public static func niceStep(_ span: Double) -> Double {
        guard span.isFinite, span > 0 else { return 1 }
        let power = pow(10, (log10(span)).rounded(.down))
        let fraction = span / power
        let nice: Double = fraction >= 5 ? 5 : fraction >= 2 ? 2 : 1
        return nice * power
    }

    /// `value` kept in the range and on its steps, as the panel writes it.
    public func fit(_ value: Double) -> Double {
        let a = min.clampedFinite, b = max.clampedFinite
        let low = Swift.min(a, b), high = Swift.max(a, b)
        var v = value.clampedFinite(low...high)
        if step > 0, step.isFinite {
            let stepped = low + ((v - low) / step).rounded() * step
            if stepped.isFinite { v = stepped }
            // Steps from a number such as 0.1 land a hair off; keep the digits a person typed.
            let cleaned = (v * 1e9).rounded() / 1e9
            if cleaned.isFinite { v = cleaned }
            v = v.clampedFinite(low...high)
        }
        return v
    }
}

extension PatchRegistry {
    /// What a patch gives when it runs alone on its own values, with nothing cabled in:
    /// a control's value, read by the store when it bakes one and by the sketch's changes.
    public func outputsAlone(of node: PatchNode) -> [String: Value] {
        guard let definition = definition(node.kind), definition.evaluateLoop == nil else { return [:] }
        let ports = ports(for: node)
        var context = EvalContext(
            inputs: ports.inputs.map { literal(for: $0, of: node) },
            outputs: ports.outputs.map(\.defaultValue), state: nil, dt: 0, time: 0, valueType: valueType(for: node)
        )
        definition.evaluate(&context)
        return Dictionary(zip(ports.outputs.map(\.id), context.outputs), uniquingKeysWith: { first, _ in first })
    }
}
