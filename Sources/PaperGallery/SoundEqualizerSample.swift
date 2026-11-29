import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct SoundEqualizer {
        public let document: Document
        public let curveView: LayerID
        public let presetControl: LayerID
        public let profileLabel: LayerID
        public let bandSprings: [NodeID]
    }

    /// 5-band audio frequency-response spline curve shader with glowing translucent area
    /// fill, studio grid hairlines, and luminous band control nodes. Zero `time`.
    static let eqCurveShader = """
    struct Inputs {
        float b0 = 0.0;
        float b1 = 0.0;
        float b2 = 0.0;
        float b3 = 0.0;
        float b4 = 0.0;
        float4 accent = float4(0.32, 0.54, 1.0, 1.0);
    };

    // Smooth Catmull-Rom-like spline evaluation across 5 normalized band gains (-1..1).
    float eval_band(float x, float b0, float b1, float b2, float b3, float b4) {
        float vals[5] = { b0, b1, b2, b3, b4 };
        float pos = saturate(x) * 4.0;
        int i = min(int(floor(pos)), 3);
        float t = pos - float(i);
        // Smooth cosine-cubic blend between adjacent bands.
        float s = t * t * (3.0 - 2.0 * t);
        float p0 = vals[max(i - 1, 0)];
        float p1 = vals[i];
        float p2 = vals[min(i + 1, 4)];
        float p3 = vals[min(i + 2, 4)];
        float c0 = mix(p1, p2, s);
        float cat = 0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t * t + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t * t * t);
        return mix(c0, cat, 0.65);
    }

    float4 shader(Frame frame, Inputs in) {
        float2 p = frame.position;
        float2 size = frame.size;
        float padL = 52.0;
        float padR = 26.0;
        float padY = 26.0;
        float innerW = max(size.x - padL - padR, 1.0);
        float innerH = max(size.y - padY * 2.0, 1.0);
        float midY = size.y * 0.5;

        // Deep obsidian studio backdrop with subtle horizontal dB grid lines.
        float3 col = float3(0.075, 0.085, 0.125);
        float grid0 = smoothstep(1.0, 0.0, abs(p.y - midY)) * 0.18;
        float gridTop = smoothstep(1.0, 0.0, abs(p.y - (midY - innerH * 0.34))) * 0.08;
        float gridBot = smoothstep(1.0, 0.0, abs(p.y - (midY + innerH * 0.34))) * 0.08;
        col += float3(1.0) * (grid0 + gridTop + gridBot);

        // Vertical frequency band hairlines at the 5 acoustic centers.
        float bands[5] = { in.b0, in.b1, in.b2, in.b3, in.b4 };
        for (int i = 0; i < 5; i++) {
            float bx = padL + innerW * (float(i) / 4.0);
            float vline = smoothstep(1.0, 0.0, abs(p.x - bx)) * 0.08;
            col += float3(1.0) * vline;
        }

        // Evaluate frequency-response curve height at this pixel's X.
        float nx = saturate((p.x - padL) / innerW);
        float gain = eval_band(nx, in.b0, in.b1, in.b2, in.b3, in.b4);
        float curveY = midY - gain * (innerH * 0.38);

        // Translucent luminous gradient fill under the curve toward the 0 dB center line.
        float distCurve = abs(p.y - curveY);
        float below = step(curveY, p.y);
        float underFade = exp(-max(p.y - curveY, 0.0) / 72.0) * below;
        float inRange = step(padL - 4.0, p.x) * step(p.x, size.x - padR + 4.0);
        col += in.accent.rgb * underFade * 0.28 * inRange;

        // Crisp glowing frequency spline stroke.
        float glow = exp(-distCurve / 10.0) * 0.50 * inRange;
        float stroke = smoothstep(2.6, 1.1, distCurve) * inRange;
        col += in.accent.rgb * glow;
        col = mix(col, mix(in.accent.rgb, float3(1.0), 0.45), stroke);

        // Luminous control node dots on each of the 5 frequency bands.
        for (int i = 0; i < 5; i++) {
            float bx = padL + innerW * (float(i) / 4.0);
            float by = midY - bands[i] * (innerH * 0.38);
            float nd = length(p - float2(bx, by));
            float nodeHalo = exp(-nd / 12.0) * 0.45;
            float nodeRing = smoothstep(6.2, 4.8, nd);
            float nodeCore = smoothstep(3.2, 2.0, nd);
            col += in.accent.rgb * nodeHalo;
            col = mix(col, in.accent.rgb, nodeRing);
            col = mix(col, float3(1.0), nodeCore);
        }

        float4 inside = content(frame, p);
        col = mix(saturate(col), inside.rgb, inside.a);
        return float4(col, 1.0);
    }
    """

    /// Studio headphone 5-band audio equalizer demonstrating how to visualize invisible
    /// acoustic state: pick a sound profile to watch all five frequency bands and the
    /// live Metal spline curve spring smoothly into shape together.
    public static func soundEqualizer() -> SoundEqualizer {
        typealias S = ExampleStyle
        let night = ColorValue(hex: "#11131C")!
        let cardBg = ColorValue(hex: "#1A1D2B")!
        let electricBlue = ColorValue(hex: "#528BFF")!
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        func mono(_ name: String, _ text: String, at point: Point2, size: Double = 11, color: ColorValue, width: Double? = nil, align: String? = nil) -> Layer {
            var layer = S.text(name, text, at: point, size: size, weight: 600, color: color, width: width, align: align)
            layer.properties[.fontFamily] = .text("SF Mono")
            return layer
        }

        var curveView = Layer.new(.shader, name: "EQ Curve")
        curveView.shader = ShaderUse(source: eqCurveShader, inputs: [
            "b0": .number(0.75), "b1": .number(0.45), "b2": .number(-0.1), "b3": .number(0.25), "b4": .number(0.5),
            "accent": .color(electricBlue),
        ])
        curveView.properties = [
            .position: .point(Point2(x: S.margin, y: 152)), .size: .size(Size2(width: S.column, height: 224)),
            .cornerRadius: .number(26), .clips: .bool(true),
            .strokeColor: .color(faint(0.12)), .strokeWidth: .number(1),
        ]
        curveView.children = [
            mono("Plus 6", "+6 dB", at: Point2(x: 12, y: 18), size: 10, color: faint(0.45)),
            mono("Zero", "0 dB", at: Point2(x: 12, y: 106), size: 10, color: faint(0.4)),
            mono("Minus 6", "−6 dB", at: Point2(x: 12, y: 194), size: 10, color: faint(0.45)),
        ]

        // Five visual band columns below the curve.
        let bandLabels = ["60Hz", "230Hz", "910Hz", "3.6k", "14k"]
        let initialGains = [0.75, 0.45, -0.1, 0.25, 0.5]
        let colW = (S.column - 32) / 5.0
        var barFills: [Layer] = []
        var gainTexts: [Layer] = []
        var bandColumns: [Layer] = []

        for index in 0..<5 {
            let cx = 16 + Double(index) * colW
            let norm = (initialGains[index] + 1.0) / 2.0
            let h = 16 + norm * 114
            let fill = Layer(name: "Level \(index + 1)", kind: .view, properties: [
                .position: .point(Point2(x: 0, y: 130 - h)), .size: .size(Size2(width: 10, height: h)),
                .fill: .color(electricBlue), .cornerRadius: .number(5),
            ])
            let rail = Layer(name: "Rail \(index + 1)", kind: .view, properties: [
                .position: .point(Point2(x: (colW - 10) / 2, y: 34)), .size: .size(Size2(width: 10, height: 130)),
                .fill: .color(faint(0.1)), .cornerRadius: .number(5), .clips: .bool(true),
            ], children: [fill])
            let gainLabel = mono("dB \(index + 1)", "+4.5", at: Point2(x: 0, y: 10), color: faint(0.75), width: colW, align: "Center")
            let freqLabel = mono("Freq \(index + 1)", bandLabels[index], at: Point2(x: 0, y: 176), color: faint(0.45), width: colW, align: "Center")
            let col = Layer(name: "Band \(bandLabels[index])", kind: .view, properties: [
                .position: .point(Point2(x: cx, y: 14)), .size: .size(Size2(width: colW, height: 198)),
            ], children: [gainLabel, rail, freqLabel])
            barFills.append(fill)
            gainTexts.append(gainLabel)
            bandColumns.append(col)
        }

        let bandsCard = Layer(name: "Bands Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 396)), .size: .size(Size2(width: S.column, height: 220)),
            .fill: .color(cardBg), .cornerRadius: .number(26),
            .strokeColor: .color(faint(0.08)), .strokeWidth: .number(1),
        ], children: bandColumns)

        let profileLabel = S.text("Profile Note", "Bass Boost · Deep sub punch & crisp air", at: Point2(x: S.margin, y: 636),
                                  size: 14, weight: 500, color: faint(0.68), width: S.column, align: "Center")

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(night)],
                           children: S.header("Studio Headphones", "Equalizer", color: white) + [
                               curveView, bandsCard, profileLabel,
                               S.hint("Pick a sound profile", y: 744, dark: true),
                           ])

        var b = Builder(screen: screen)

        let presetControl = b.place(
            ComponentLibrary.iOS("Segmented Control"), name: "Sound Profile",
            at: Point2(x: S.margin, y: 676), width: S.column,
            inputs: ["Segments": .text("Bass, Flat, Vocal, Night"), "Selected": .number(0), "Dark": .bool(true)],
            patchAt: Point2(x: 48, y: 96)
        )

        let presets = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 96)), name: "EQ Presets",
            script: """
            // Maps 4 acoustic presets to 5 band gains (-1..1), accent tint, and dB readouts.
            inputs = { preset: 0 };
            outputs = { b0: 0.75, b1: 0.45, b2: -0.1, b3: 0.25, b4: 0.5, g0: "+4.5", g1: "+2.7", g2: "-0.6", g3: "+1.5", g4: "+3.0", note: "", accent: color("#528BFF") };

            const profiles = [
              { b: [0.75, 0.45, -0.10, 0.25, 0.50], note: "Bass Boost · Deep sub punch & crisp air", color: "#528BFF" },
              { b: [0.00, 0.00,  0.00, 0.00, 0.00], note: "Studio Flat · Neutral reference response", color: "#94A3B8" },
              { b: [-0.25, 0.15, 0.72, 0.58, 0.10], note: "Vocal Clarity · Forward midrange presence", color: "#34D399" },
              { b: [-0.55, 0.10, 0.35, -0.20, -0.65], note: "Late Night · Soft sub-bass & gentle highs", color: "#A78BFA" }
            ];
            function fmt(v) {
              const db = v * 6.0;
              return (db > 0.05 ? "+" : "") + db.toFixed(1);
            }
            function evaluate(inputs, outputs) {
              const idx = Math.min(Math.max(Math.round(inputs.preset || 0), 0), 3);
              const p = profiles[idx];
              for (let i = 0; i < 5; i++) {
                outputs["b" + i] = p.b[i];
                outputs["g" + i] = fmt(p.b[i]);
              }
              outputs.note = p.note;
              outputs.accent = color(p.color);
            }
            """
        ))

        let curveNode = b.view(curveView.id, at: Point2(x: 1200, y: 96))
        let noteOut = b.property(.text, of: profileLabel.id, at: Point2(x: 1200, y: 360))
        b.wire(presetControl.node!, "Selected", to: presets, "preset")
        b.connect(presets, "accent", to: curveNode, ShaderUse.portID("accent"))
        b.connect(presets, "note", to: noteOut, "value")

        var bandSprings: [NodeID] = []
        var barTransitions: [NodeID] = []
        for index in 0..<5 {
            let y = 96 + Double(index) * 264
            let spring = b.add("spring", at: Point2(x: 624, y: y), name: "Band \(index + 1)", inputs: [
                "target": .number(initialGains[index]), "response": .number(0.42), "damping": .number(0.74),
            ])
            let barH = b.add("transition", at: Point2(x: 912, y: y), name: "Height \(index + 1)", type: .number, inputs: [
                "start": .number(73), "end": .number(130),
            ])
            let barY = b.add("transition", at: Point2(x: 912, y: y + 132), name: "Top \(index + 1)", type: .number, inputs: [
                "start": .number(57), "end": .number(0),
            ])
            let fillView = b.view(barFills[index].id, at: Point2(x: 1200, y: 528 + Double(index) * 192))
            let dbOut = b.property(.text, of: gainTexts[index].id, at: Point2(x: 1488, y: 528 + Double(index) * 144))

            b.connect(presets, "b\(index)", to: spring, "target")
            b.connect(spring, "value", to: curveNode, ShaderUse.portID("b\(index)"))
            b.connect(spring, "value", to: barH, "progress")
            b.connect(spring, "value", to: barY, "progress")
            b.connect(barH, "value", to: fillView, "height")
            b.connect(barY, "value", to: fillView, "y")
            b.connect(presets, "accent", to: fillView, "fill")
            b.connect(presets, "g\(index)", to: dbOut, "value")

            bandSprings.append(spring)
            barTransitions.append(contentsOf: [barH, barY])
        }

        b.note("Profile · Presets set 5 frequency gains", around: [presets])
        b.note("Curve · Five springs morph bars and spline together", around: bandSprings + barTransitions)

        return SoundEqualizer(
            document: b.document, curveView: curveView.id, presetControl: presetControl.layer,
            profileLabel: profileLabel.id, bandSprings: bandSprings
        )
    }
}
