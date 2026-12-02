import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct HoloCard {
        public let document: Document
        public let card: LayerID
        public let pan: NodeID
        public let tiltX: NodeID
        public let tiltY: NodeID

        public static let cardSize = Size2(width: 362, height: 228)
        public static let cardPosition = Point2(x: 20, y: 152)
        /// Points of drag for a full tilt.
        public static let reach: Double = 140
    }

    static let foilSource = """
    // Holographic foil over the views inside this one. Tilt (from -1 to 1 each way)
    // slides the rainbow and moves the glare the other way; Shine is how strong it is.
    struct Inputs {
        float2 tilt = float2(0, 0);
        float shine = 0.7;
    };

    float3 foil_spectrum(float x) {
        return 0.5 + 0.5 * cos(6.2831853 * (x + float3(0.0, 0.33, 0.67)));
    }

    float foil_hash(float2 p) {
        return fract(sin(dot(p, float2(41.3, 289.1))) * 43758.5453);
    }

    float4 shader(Frame frame, Inputs in) {
        float4 base = content(frame, frame.position);
        float2 uv = frame.uv;
        float2 tilt = clamp(in.tilt, float2(-1.0), float2(1.0));

        // Diagonal bands of color that slide as the card turns.
        float band = dot(uv, float2(0.75, 0.45)) * 1.5 + tilt.x * 0.7 + tilt.y * 0.45;
        float3 rainbow = foil_spectrum(band);
        // A fine diamond pattern pressed into the foil.
        float2 g = frame.position / 7.0;
        float pattern = 0.85 + 0.15 * sin(g.x + g.y) * sin(g.x - g.y);
        // The glare: a soft light that moves against the tilt.
        float2 light = float2(0.5 - tilt.x * 0.65, 0.3 - tilt.y * 0.65);
        float glare = exp(-length((uv - light) * float2(1.4, 1.0)) * 3.0);
        // Specks that catch the light as the bands pass over them.
        float speck = foil_hash(floor(frame.position / 2.0));
        float sparkle = step(0.988, speck) * (0.5 + 0.5 * sin(band * 40.0 + speck * 60.0));

        float strength = in.shine * (0.3 + 0.7 * glare);
        float3 color = base.rgb + rainbow * 0.5 * pattern * strength;
        color += glare * glare * 0.35 * in.shine + sparkle * strength;
        return float4(color * base.a, base.a);
    }
    """

    static let spotlightSource = """
    // A dark room with a soft light where the card is, which drifts with the tilt.
    struct Inputs {
        float2 tilt = float2(0, 0);
    };

    float4 shader(Frame frame, Inputs in) {
        float2 center = float2(0.5 - in.tilt.x * 0.08, 0.3 - in.tilt.y * 0.05) * frame.size;
        float2 d = (frame.position - center) / frame.size.x;
        float glow = exp(-dot(d, d) * 3.5);
        float3 color = float3(0.035, 0.03, 0.06) + float3(0.22, 0.16, 0.36) * glow;
        return float4(color, 1);
    }
    """

    /// A membership card in holographic foil. Drag it and it tilts: the rainbow slides, the
    /// glare moves the other way, the card turns and lifts. Let go and it settles back.
    public static func holoCard() -> HoloCard {
        typealias S = ExampleStyle
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        var room = Layer.new(.shader, name: "Room")
        room.shader = ShaderUse(source: spotlightSource)
        room.properties[.size] = .size(S.device)

        let size = HoloCard.cardSize
        let chip = Layer(name: "Chip", kind: .view, properties: [
            .position: .point(Point2(x: 24, y: 78)), .size: .size(Size2(width: 44, height: 34)),
            .fill: .color(ColorValue(hex: "#C9B27A")!), .cornerRadius: .number(7),
            .strokeColor: .color(ColorValue(hex: "#8E7A48")!), .strokeWidth: .number(1),
        ], children: [
            Layer(name: "Line", kind: .view, properties: [
                .position: .point(Point2(x: 0, y: 16)), .size: .size(Size2(width: 44, height: 1)), .fill: .color(ColorValue(hex: "#8E7A48")!),
            ]),
            Layer(name: "Seam", kind: .view, properties: [
                .position: .point(Point2(x: 21, y: 0)), .size: .size(Size2(width: 1, height: 34)), .fill: .color(ColorValue(hex: "#8E7A48")!),
            ]),
        ])
        var card = Layer.new(.shader, name: "Card")
        card.shader = ShaderUse(source: foilSource)
        card.properties[.position] = .point(HoloCard.cardPosition)
        card.properties[.size] = .size(size)
        card.properties[.fill] = .color(ColorValue(hex: "#17161F")!)
        card.properties[.cornerRadius] = .number(22)
        card.properties[.strokeColor] = .color(faint(0.18))
        card.properties[.strokeWidth] = .number(1)
        card.properties[.shadowColor] = .color(ColorValue(white: 0, alpha: 0.6))
        card.properties[.shadowRadius] = .number(24)
        card.properties[.shadowOffset] = .point(Point2(x: 0, y: 16))
        card.children = [
            S.text("Brand", "AURORA", at: Point2(x: 24, y: 22), size: 20, weight: 800, color: white),
            S.text("Tier", "OBSIDIAN", size: 12, weight: 700, color: faint(0.7), width: 100, align: "Right")
                .pinned(S.Pin.topRight, at: Point2(x: -24, y: 27)),
            chip,
            S.symbol("Contactless", "wave.3.right", at: Point2(x: 82, y: 84), side: 22, color: faint(0.7)),
            S.text("Number", "••••  ••••  ••••  4821", at: Point2(x: 24, y: 140), size: 19, weight: 600, color: white),
            S.text("Holder", "MIKA ITO", at: Point2(x: 24, y: 190), size: 13, weight: 700, color: faint(0.85)),
            S.text("Since", "MEMBER SINCE 2024", size: 11, weight: 700,
                   color: faint(0.55), width: 140, align: "Right").pinned(S.Pin.topRight, at: Point2(x: -24, y: 191)),
        ]

        func stat(_ name: String, _ value: String, _ label: String) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .size: .size(Size2(width: 100, height: 76)), .widthMode: .text("Grow"),
                .fill: .color(faint(0.07)), .cornerRadius: .number(18),
                .strokeColor: .color(faint(0.1)), .strokeWidth: .number(1),
                .layout: .text("Stack"), .spacing: .number(4), .paddingHorizontal: .number(14), .paddingVertical: .number(16),
            ], children: [
                S.text("Value", value, size: 20, weight: 700, color: white),
                S.text("Label", label, size: 12, weight: 600, color: faint(0.5)),
            ])
        }
        let stats = Layer(name: "Stats", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 516)), .size: .size(Size2(width: S.column, height: 76)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .spacing: .number(10),
        ], children: [stat("Points", "12,480", "POINTS"), stat("Visits", "38", "VISITS"), stat("Perks", "4", "PERKS")])
        let wallet = Layer(name: "Add to Wallet", kind: .view, properties: [
            .anchor: .point(S.Pin.bottom), .position: .point(Point2(x: 0, y: -50)), .size: .size(Size2(width: S.column, height: 56)),
            .fill: .color(white), .cornerRadius: .number(28),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(10),
        ], children: [
            S.symbol("Glyph", "wallet.pass.fill", side: 20, color: S.ink),
            S.text("Label", "Add to Wallet", weight: 600, color: S.ink),
        ])
        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(.black)], children: [room] + S.header("Membership", "Your Card", color: white) + [
            card,
            S.text("Name", "Obsidian", at: Point2(x: S.margin, y: 410), size: 30, weight: 700, color: white),
            S.text("Blurb", "Our rarest tier. Free shipping, early access and a lounge at every flagship store.",
                   at: Point2(x: S.margin, y: 452), size: 15, color: faint(0.6), width: S.column, height: 44),
            stats,
            S.hint(S.pointing(mac: "Click and drag the card to tilt", touch: "Drag the card to tilt it"), symbol: "hand.draw.fill", y: 716, dark: true),
            wallet,
        ])

        var b = Builder(screen: screen)
        // A drag tilts the card: each way, a spring held by the finger follows it and
        // settles back to flat when it lets go.
        let pan = b.attach(PatchKind.pan, to: card.id, at: Point2(x: 48, y: 96))
        let split = b.add("splitPoint", at: Point2(x: 336, y: 96))
        func tilt(_ name: String, at y: Double) -> NodeID {
            b.add("spring", at: Point2(x: 624, y: y), name: name, inputs: [
                "target": .number(0), "response": .number(0.45), "damping": .number(0.6),
            ])
        }
        let reach = b.add("multiply", at: Point2(x: 336, y: 288), name: "Per Point", inputs: ["b": .number(1 / HoloCard.reach)])
        let reachY = b.add("multiply", at: Point2(x: 336, y: 456), name: "Per Point", inputs: ["b": .number(1 / HoloCard.reach)])
        let tiltX = tilt("Tilt X", at: 96)
        let tiltY = tilt("Tilt Y", at: 360)
        b.connect(pan, "translation", to: split, "point")
        b.connect(split, "x", to: reach, "a")
        b.connect(split, "y", to: reachY, "a")
        b.connect(reach, "result", to: tiltX, "held")
        b.connect(reachY, "result", to: tiltY, "held")
        b.connect(pan, "panning", to: tiltX, "hold")
        b.connect(pan, "panning", to: tiltY, "hold")

        // The tilt as one point, for the foil and the light in the room.
        let both = b.add("makePoint", at: Point2(x: 912, y: 96), name: "Tilt")
        let cardView = b.view(card.id, at: Point2(x: 1488, y: 96))
        let roomView = b.view(room.id, at: Point2(x: 1488, y: 528))
        b.connect(tiltX, "value", to: both, "x")
        b.connect(tiltY, "value", to: both, "y")
        b.connect(both, "point", to: cardView, ShaderUse.portID("tilt"))
        b.connect(both, "point", to: roomView, ShaderUse.portID("tilt"))

        // The card itself turns a little and lifts while it is held.
        let turn = b.add("transition", at: Point2(x: 912, y: 264), name: "Turn", type: .number, inputs: [
            "start": .number(0), "end": .number(6),
        ])
        let held = b.add("spring", at: Point2(x: 48, y: 696), name: "Held", inputs: ["response": .number(0.35), "damping": .number(0.7)])
        let grow = b.add("transition", at: Point2(x: 336, y: 696), name: "Lift", type: .number, inputs: [
            "start": .number(1), "end": .number(1.05),
        ])
        let shine = b.add("transition", at: Point2(x: 336, y: 864), name: "Shine", type: .number, inputs: [
            "start": .number(0.55), "end": .number(1),
        ])
        b.connect(tiltX, "value", to: turn, "progress")
        b.connect(turn, "value", to: cardView, LayerProperty.rotation.rawValue)
        b.connect(pan, "panning", to: held, "target")
        b.connect(held, "value", to: grow, "progress")
        b.connect(held, "value", to: shine, "progress")
        b.connect(grow, "value", to: cardView, LayerProperty.scale.rawValue)
        b.connect(shine, "value", to: cardView, ShaderUse.portID("shine"))

        b.note("Tilt · Held, each spring follows the drag", around: [pan, split, reach, reachY, tiltX, tiltY])
        b.note("Foil · Tilt and turn", around: [both, turn])
        b.note("Lift · Held, the card grows and shines", around: [held, grow, shine])

        return HoloCard(document: b.document, card: card.id, pan: pan, tiltX: tiltX, tiltY: tiltY)
    }
}
