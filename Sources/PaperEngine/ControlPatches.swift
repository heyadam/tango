import Foundation
import PaperModel

/// The controls a design tool is made of (`docs/tools.md`): patches whose output is cabled
/// to the inputs they tune, and whose range and choices are their own inputs. Each passes
/// its value through as it is: the Tools panel clamps and snaps what it writes, so the
/// engine never changes a value because a range did, and removing a control can keep
/// exactly what it gave.
extension StandardPatches {
    static let controls: [PatchDefinition] = [
        slider, stepper, toggle, colorControl, picker, textControl, pad, springControl, curve, graph,
    ]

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
