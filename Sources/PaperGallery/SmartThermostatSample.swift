import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct SmartThermostat {
        public let document: Document
        public let dial: LayerID
        public let tempText: LayerID
        public let modeText: LayerID
        public let plusButton: LayerID
        public let minusButton: LayerID
        public let tempSpring: NodeID
    }

    /// Circular smart thermostat dial shader: draws a metallic bevel ring, 48 precision
    /// tick marks, a glowing thermal gradient arc that shifts from cool cyan (60°) through
    /// eco sage (70°) to warm amber-coral (80°), and a crisp target needle. Zero `time`.
    static let thermostatDialShader = """
    struct Inputs {
        float temp = 70.0;
        float held = 0.0;
    };

    float3 thermal_color(float t) {
        float3 cool = float3(0.16, 0.68, 0.98);
        float3 eco  = float3(0.18, 0.76, 0.56);
        float3 warm = float3(1.00, 0.44, 0.24);
        if (t < 0.5) {
            return mix(cool, eco, t * 2.0);
        }
        return mix(eco, warm, (t - 0.5) * 2.0);
    }

    float4 shader(Frame frame, Inputs in) {
        float2 mid = frame.size * 0.5;
        float2 p = frame.position - mid;
        float dist = length(p);
        float outerR = min(mid.x, mid.y) - 8.0;

        float norm = saturate((in.temp - 60.0) / 20.0);
        float3 accent = thermal_color(norm);

        // Ambient thermal glow radiating softly behind the dial face.
        float halo = exp(-max(dist - outerR * 0.85, 0.0) / 26.0) * (0.28 + 0.14 * in.held);
        float3 bg = float3(0.07, 0.08, 0.12) + accent * halo * 0.55;

        // Outer brushed-metal bezel.
        float bodyMask = smoothstep(outerR + 1.2, outerR - 1.2, dist);
        float bezelRim = smoothstep(2.4, 0.0, abs(dist - outerR + 2.0));
        float lightFace = 0.45 + 0.55 * dot(normalize(p + 1e-4), normalize(float2(-0.6, -0.8)));

        // Dark obsidian interior face with subtle radial thermal warmth.
        float faceGlow = exp(-dist / (outerR * 0.95)) * (0.20 + 0.08 * in.held);
        float3 face = float3(0.09, 0.10, 0.14) + accent * faceGlow;
        face += float3(0.26, 0.28, 0.34) * bezelRim * lightFace;

        // Dial arc runs 270 degrees: from bottom-left (-135°) clockwise to bottom-right (+135°).
        float ang = atan2(p.x, -p.y); // 0 at top, -pi..pi
        float span = 2.3561945; // 135 degrees in radians
        float inArc = step(-span, ang) * step(ang, span);
        float arcPos = saturate((ang + span) / (2.0 * span));

        // 48 crisp radial calibration ticks along the ring.
        float tickR = outerR - 26.0;
        float tickBand = smoothstep(11.0, 9.5, abs(dist - tickR));
        float tickPhase = fract(arcPos * 48.0 + 0.5) - 0.5;
        float tickLine = smoothstep(0.18, 0.05, abs(tickPhase)) * tickBand * inArc;
        float active = smoothstep(norm + 0.012, norm - 0.012, arcPos);

        float3 tickCol = mix(float3(0.28, 0.30, 0.36), accent * 1.25, active);
        face = mix(face, tickCol, tickLine * (0.45 + 0.55 * active));

        // Luminous leading needle dot at the current target temperature angle.
        float targetAng = mix(-span, span, norm);
        float2 needlePos = float2(sin(targetAng), -cos(targetAng)) * tickR;
        float needleDist = length(p - needlePos);
        float needleDot = smoothstep(8.5 + 1.5 * in.held, 6.5 + 1.5 * in.held, needleDist);
        float needleGlow = exp(-needleDist / 16.0) * (0.55 + 0.25 * in.held);
        face += accent * needleGlow;
        face = mix(face, float3(1.0), needleDot);

        float3 col = mix(bg, face, bodyMask);
        float4 inside = content(frame, frame.position);
        col = mix(saturate(col), inside.rgb, inside.a);
        return float4(col, 1.0);
    }
    """

    /// Nest/Apple-Home-inspired smart thermostat demonstrating physical metaphor and
    /// thermal color feedback: drag vertically on the dial or tap − / + to adjust room
    /// temperature as the glowing shader ring shifts between Cooling, Eco, and Heating.
    public static func smartThermostat() -> SmartThermostat {
        typealias S = ExampleStyle
        let w = S.device.width
        let nightBg = ColorValue(hex: "#12141E")!
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        let modeText = S.text("Mode", "ECO · HOLD", at: Point2(x: 0, y: 102), size: 12, weight: 700,
                              color: ColorValue(hex: "#3AD29F")!, width: 324, align: "Center")
        var tempText = S.text("Temp", "70°", at: Point2(x: 0, y: 122), size: 74, weight: 700,
                              color: white, width: 324, align: "Center")
        tempText.properties[.fontFamily] = .text("SF Pro Rounded")
        let ambientText = S.text("Ambient", "Indoor 70° · Humidity 44%", at: Point2(x: 0, y: 214), size: 13, weight: 500,
                                 color: faint(0.55), width: 324, align: "Center")

        var dial = Layer.new(.shader, name: "Thermal Dial")
        dial.shader = ShaderUse(source: thermostatDialShader)
        dial.properties = [
            .position: .point(Point2(x: (w - 324) / 2, y: 186)),
            .size: .size(Size2(width: 324, height: 324)),
            .cornerRadius: .number(162), .clips: .bool(true),
        ]
        dial.children = [modeText, tempText, ambientText]

        func stepBtn(_ name: String, symbol: String, x: Double) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: x, y: 556)), .size: .size(Size2(width: 68, height: 68)),
                .fill: .color(faint(0.13)), .cornerRadius: .number(34),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            ], children: [S.symbol("Glyph", symbol, side: 24, color: white, weight: 700)])
        }
        let minusButton = stepBtn("Cooler", symbol: "minus", x: w / 2 - 104)
        let plusButton = stepBtn("Warmer", symbol: "plus", x: w / 2 + 36)

        let ecoCard = Layer(name: "Eco Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 650)), .size: .size(Size2(width: S.column, height: 68)),
            .fill: .color(faint(0.07)), .cornerRadius: .number(22),
            .strokeColor: .color(faint(0.1)), .strokeWidth: .number(1),
        ], children: [
            S.symbol("Leaf", "leaf.fill", at: Point2(x: 20, y: 22), side: 24, color: ColorValue(hex: "#3AD29F")!),
            S.text("Eco Title", "Energy Saver Active", at: Point2(x: 56, y: 16), size: 15, weight: 600, color: white),
            S.text("Eco Sub", "Optimal 68°–72° comfort band", at: Point2(x: 56, y: 37), size: 13, color: faint(0.55)),
        ])

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(nightBg)],
                           children: S.header("Living Room", "Climate", color: white) + [
                               dial, minusButton, plusButton, ecoCard,
                               S.hint("Drag the dial or tap + / −", symbol: "hand.draw.fill", y: 748, dark: true),
                           ])

        var b = Builder(screen: screen)

        // Row 1: Vertical drag on the dial or − / + buttons update the clamped temperature (60°..80°).
        let touch = b.interaction(on: dial.id, at: Point2(x: 48, y: 96))
        let tapMinus = b.attach(PatchKind.tap, to: minusButton.id, at: Point2(x: 48, y: 360))
        let tapPlus = b.attach(PatchKind.tap, to: plusButton.id, at: Point2(x: 48, y: 504))
        let control = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 96)), name: "Target Temp",
            script: """
            // Combines vertical drag on the dial and −/+ taps into a 60°–80° target temperature.
            inputs = { down: false, drag: point(0, 0), minus: pulse(), plus: pulse() };
            outputs = { target: 70, label: "70°", mode: "ECO · HOLD", modeColor: color("#3AD29F"), ecoTitle: "Energy Saver Active" };

            let base = 70, current = 70, wasDown = false;
            function evaluate(inputs, outputs) {
              if (inputs.minus) { current = Math.max(60, Math.round(current) - 1); base = current; }
              if (inputs.plus) { current = Math.min(80, Math.round(current) + 1); base = current; }
              if (inputs.down) {
                if (!wasDown) { base = current; }
                current = Math.min(80, Math.max(60, base - inputs.drag.y / 14));
              } else if (wasDown) {
                current = Math.round(current);
                base = current;
              }
              wasDown = inputs.down;
              const shown = Math.round(current);
              outputs.target = current;
              outputs.label = shown + "°";
              if (shown <= 67) {
                outputs.mode = "COOLING TO " + shown + "°";
                outputs.modeColor = color("#38BDF8");
                outputs.ecoTitle = "Active Cooling · Fan Auto";
              } else if (shown >= 73) {
                outputs.mode = "HEATING TO " + shown + "°";
                outputs.modeColor = color("#FF7043");
                outputs.ecoTitle = "Active Heating · Radiant";
              } else {
                outputs.mode = "ECO · HOLD";
                outputs.modeColor = color("#3AD29F");
                outputs.ecoTitle = "Energy Saver Active";
              }
            }
            """
        ))

        let tempSpring = b.add("spring", at: Point2(x: 624, y: 96), name: "Needle Spring", inputs: [
            "target": .number(70), "response": .number(0.32), "damping": .number(0.78),
        ])
        let holdSpring = b.add("spring", at: Point2(x: 624, y: 360), name: "Glow Spring", inputs: [
            "response": .number(0.28), "damping": .number(0.8),
        ])

        let dialView = b.view(dial.id, at: Point2(x: 1200, y: 96))
        let tempOut = b.property(.text, of: tempText.id, at: Point2(x: 1200, y: 312))
        let modeOut = b.property(.text, of: modeText.id, at: Point2(x: 1200, y: 456))
        let modeColorOut = b.property(.textColor, of: modeText.id, at: Point2(x: 1200, y: 600))
        let ecoTitleOut = b.property(.text, of: ecoCard.children[1].id, at: Point2(x: 1200, y: 744))
        let leafColorOut = b.property(.fill, of: ecoCard.children[0].id, at: Point2(x: 1200, y: 888))

        b.connect(touch, "down", to: control, "down")
        b.connect(touch, "drag", to: control, "drag")
        b.connect(tapMinus, "tapped", to: control, "minus")
        b.connect(tapPlus, "tapped", to: control, "plus")
        b.connect(control, "target", to: tempSpring, "target")
        b.connect(touch, "down", to: holdSpring, "target")
        b.connect(tempSpring, "value", to: dialView, ShaderUse.portID("temp"))
        b.connect(holdSpring, "value", to: dialView, ShaderUse.portID("held"))
        b.connect(control, "label", to: tempOut, "value")
        b.connect(control, "mode", to: modeOut, "value")
        b.connect(control, "modeColor", to: modeColorOut, "value")
        b.connect(control, "ecoTitle", to: ecoTitleOut, "value")
        b.connect(control, "modeColor", to: leafColorOut, "value")

        b.note("Climate · Drag or step the target temperature", around: [touch, tapMinus, tapPlus, control, tempSpring, holdSpring])

        return SmartThermostat(
            document: b.document, dial: dial.id, tempText: tempText.id, modeText: modeText.id,
            plusButton: plusButton.id, minusButton: minusButton.id, tempSpring: tempSpring
        )
    }
}
