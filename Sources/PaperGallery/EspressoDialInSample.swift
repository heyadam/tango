import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct EspressoDialIn {
        public let document: Document
        public let ratio: LayerID
        public let yieldSlider: LayerID
        public let espressoFill: LayerID
        public let ratioReadout: LayerID
        public let tastingNote: LayerID
        public let fillSpring: NodeID
    }

    /// Specialty espresso dial-in calculator demonstrating direct manipulation and live
    /// consequence: pick a brew style or drag the yield slider to see the shot ratio,
    /// extraction time, tasting profile, and espresso glass fill animate together.
    public static func espressoDialIn() -> EspressoDialIn {
        typealias S = ExampleStyle
        let espressoDark = ColorValue(hex: "#3B1F14")!
        let cremaGold = ColorValue(hex: "#D48C46")!
        let roastWarm = ColorValue(hex: "#8A4F2B")!

        // Glass visualization card on top: a tactile cross-section of the pulled shot.
        let crema = Layer(name: "Crema", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 96, height: 14)),
            .fill: .color(cremaGold),
        ])
        let espressoFill = Layer(name: "Shot", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 66)), .size: .size(Size2(width: 96, height: 64)),
            .fill: .color(espressoDark), .clips: .bool(true),
        ], children: [crema])
        let glass = Layer(name: "Glass", kind: .view, properties: [
            .position: .point(Point2(x: 24, y: 24)), .size: .size(Size2(width: 96, height: 130)),
            .fill: .color(ColorValue(hex: "#EFEAE2")!), .cornerRadius: .number(20), .clips: .bool(true),
            .strokeColor: .color(ColorValue(hex: "#DCD4C7")!), .strokeWidth: .number(2),
        ], children: [espressoFill])

        let ratioReadout = S.text("Ratio Value", "1 : 2.0", at: Point2(x: 142, y: 30), size: 36, weight: 800, color: S.ink)
        let ratioLabel = S.text("Ratio Label", "NORMALE · 18g IN", at: Point2(x: 142, y: 74), size: 12, weight: 700, color: roastWarm)
        let tastingNote = S.text("Tasting Note", "Balanced · Jasmine & Bergamot", at: Point2(x: 142, y: 100),
                                 size: 14, weight: 500, color: S.secondary, width: 196, height: 38)
        let shotTime = S.text("Shot Time", "9 bar · 93°C · Fine grind", at: Point2(x: 142, y: 140), size: 12, weight: 600, color: S.tertiary)

        let heroCard = Layer(name: "Shot Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 152)), .size: .size(Size2(width: S.column, height: 178)),
            .fill: .color(S.surface), .cornerRadius: .number(28),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(16), .shadowOffset: .point(Point2(x: 0, y: 6)),
        ], children: [glass, ratioReadout, ratioLabel, tastingNote, shotTime])

        // Three metric tiles: Dose, Yield, Extraction.
        func metric(_ name: String, title: String, value: String, x: Double) -> (tile: Layer, readout: Layer) {
            let readout = S.text("Value", value, size: 22, weight: 700, color: S.ink)
            let tile = Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: x, y: 350)), .size: .size(Size2(width: 112, height: 82)),
                .fill: .color(S.surface), .cornerRadius: .number(20),
                .shadowColor: .color(S.shadow), .shadowRadius: .number(8), .shadowOffset: .point(Point2(x: 0, y: 2)),
                .layout: .text("Stack"), .spacing: .number(4), .paddingHorizontal: .number(14), .paddingVertical: .number(16),
            ], children: [
                S.text("Label", title, size: 11, weight: 700, color: S.tertiary),
                readout,
            ])
            return (tile, readout)
        }
        let doseTile = metric("Dose", title: "DOSE", value: "18.0 g", x: S.margin)
        let yieldTile = metric("Yield", title: "YIELD", value: "36.0 g", x: S.margin + 125)
        let timeTile = metric("Time", title: "TIME", value: "28 s", x: S.margin + 250)

        let controlsCard = Layer(name: "Controls Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 454)), .size: .size(Size2(width: S.column, height: 226)),
            .fill: .color(S.surface), .cornerRadius: .number(28),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(14), .shadowOffset: .point(Point2(x: 0, y: 4)),
        ], children: [
            S.text("Preset Title", "Brew Style", at: Point2(x: 20, y: 22), size: 15, weight: 700, color: S.ink),
            S.text("Yield Title", "Target Yield", at: Point2(x: 20, y: 114), size: 15, weight: 700, color: S.ink),
            S.text("Yield Range", "24 g — 54 g", at: Point2(x: S.column - 120, y: 116), size: 13, weight: 600,
                   color: S.secondary, width: 100, align: "Right"),
            S.text("Origin", "Ethiopia Guji · Washed · Light Roast", at: Point2(x: 20, y: 192), size: 13, weight: 500, color: S.tertiary),
        ])

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: S.header("Dial-In Studio", "Espresso") + [
                               heroCard, doseTile.tile, yieldTile.tile, timeTile.tile, controlsCard,
                               S.hint("Drag the yield or pick a ratio", symbol: "slider.horizontal.3", y: 744),
                           ])

        var b = Builder(screen: screen)

        let ratio = b.place(
            ComponentLibrary.iOS("Segmented Control"), name: "Brew Style", in: controlsCard.id,
            at: Point2(x: 20, y: 54), width: S.column - 40,
            inputs: ["Segments": .text("Ristretto, Normale, Lungo"), "Selected": .number(1)],
            patchAt: Point2(x: 48, y: 96)
        )
        let presetYield = b.add("optionPicker", at: Point2(x: 336, y: 96), name: "Preset Yield", type: .number, inputs: [
            "value0": .number(27), "value1": .number(36), "value2": .number(45),
        ])
        let yieldSlider = b.place(
            ComponentLibrary.iOS("Slider"), name: "Yield Slider", in: controlsCard.id,
            at: Point2(x: 20, y: 146), width: S.column - 40,
            inputs: ["Value": .number(36), "Minimum": .number(24), "Maximum": .number(54), "Tint": .color(roastWarm)],
            patchAt: Point2(x: 624, y: 96)
        )

        // Compute live brew metrics and target glass fill from the current yield in grams.
        let recipe = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 408)), name: "Recipe",
            script: """
            // Converts target yield (grams for an 18g dose) into ratio, timing, fill and tasting notes.
            inputs = { grams: 36 };
            outputs = { ratio: "1 : 2.0", style: "NORMALE · 18g IN", notes: "", yieldText: "36.0 g", timeText: "28 s", fill: 0.45 };

            function evaluate(inputs, outputs) {
              const g = Math.min(Math.max(inputs.grams || 36, 24), 54);
              const r = g / 18;
              outputs.ratio = "1 : " + r.toFixed(1);
              outputs.yieldText = g.toFixed(1) + " g";
              const sec = Math.round(22 + (g - 24) * 0.5);
              outputs.timeText = sec + " s";
              outputs.fill = (g - 20) / 38;
              if (r < 1.75) {
                outputs.style = "RISTRETTO · 18g IN";
                outputs.notes = "Syrupy · Dark Cocoa & Fig";
              } else if (r <= 2.25) {
                outputs.style = "NORMALE · 18g IN";
                outputs.notes = "Balanced · Jasmine & Bergamot";
              } else {
                outputs.style = "LUNGO · 18g IN";
                outputs.notes = "Bright · Peach Tea & Citrus";
              }
            }
            """
        ))

        let fillSpring = b.add("spring", at: Point2(x: 624, y: 408), name: "Glass Fill", inputs: [
            "target": .number(0.42), "response": .number(0.45), "damping": .number(0.75),
        ])
        let fillHeight = b.add("transition", at: Point2(x: 912, y: 408), name: "Shot Height", type: .number, inputs: [
            "start": .number(30), "end": .number(116),
        ])
        let fillY = b.add("transition", at: Point2(x: 912, y: 600), name: "Shot Top", type: .number, inputs: [
            "start": .number(100), "end": .number(14),
        ])

        let shotView = b.view(espressoFill.id, at: Point2(x: 1200, y: 408))
        let ratioText = b.property(.text, of: ratioReadout.id, at: Point2(x: 1200, y: 696))
        let styleText = b.property(.text, of: ratioLabel.id, at: Point2(x: 1200, y: 840))
        let noteText = b.property(.text, of: tastingNote.id, at: Point2(x: 1200, y: 984))
        let yieldText = b.property(.text, of: yieldTile.readout.id, at: Point2(x: 1200, y: 1128))
        let timeText = b.property(.text, of: timeTile.readout.id, at: Point2(x: 1200, y: 1272))

        b.wire(ratio.node!, "Selected", to: presetYield, "option")
        b.wire(presetYield, "value", to: yieldSlider.node!, "Value")
        b.wire(yieldSlider.node!, "Value", to: recipe, "grams")
        b.connect(recipe, "fill", to: fillSpring, "target")
        b.connect(fillSpring, "value", to: fillHeight, "progress")
        b.connect(fillSpring, "value", to: fillY, "progress")
        b.connect(fillHeight, "value", to: shotView, "height")
        b.connect(fillY, "value", to: shotView, "y")
        b.connect(recipe, "ratio", to: ratioText, "value")
        b.connect(recipe, "style", to: styleText, "value")
        b.connect(recipe, "notes", to: noteText, "value")
        b.connect(recipe, "yieldText", to: yieldText, "value")
        b.connect(recipe, "timeText", to: timeText, "value")

        b.note("Style · Presets set the yield slider", around: [presetYield])
        b.note("Dial-In · Yield updates recipe and glass level", around: [recipe, fillSpring, fillHeight, fillY])

        return EspressoDialIn(
            document: b.document, ratio: ratio.layer, yieldSlider: yieldSlider.layer,
            espressoFill: espressoFill.id, ratioReadout: ratioReadout.id, tastingNote: tastingNote.id,
            fillSpring: fillSpring
        )
    }
}
