import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct TipSplit {
        public let document: Document
        public let tipPicker: LayerID
        public let dinerStepper: LayerID
        public let perPersonText: LayerID
        public let tipBar: LayerID
        public let perPersonSpring: NodeID
    }

    /// Restaurant bill splitter demonstrating zero-friction computation and immediate
    /// visual affordance: pick a tip percentage and adjust the diner count to watch the
    /// per-person total and meal-vs-tip share bar spring cleanly into place.
    public static func tipSplit() -> TipSplit {
        typealias S = ExampleStyle
        let emerald = ColorValue(hex: "#0F9D7A")!
        let darkCard = ColorValue(hex: "#151926")!
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        // Hero per-person total card with visual meal/tip split bar.
        let perPersonText = S.text("Per Person", "$44.40", at: Point2(x: 24, y: 50), size: 48, weight: 800, color: white)
        let summaryText = S.text("Summary", "4 diners · $177.60 total", at: Point2(x: 24, y: 112), size: 15, weight: 500, color: faint(0.7))

        let barWidth = S.column - 48
        let tipBar = Layer(name: "Tip Share", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 52, height: 10)),
            .fill: .color(emerald), .cornerRadius: .number(5),
        ])
        let barTrack = Layer(name: "Breakdown Bar", kind: .view, properties: [
            .position: .point(Point2(x: 24, y: 152)), .size: .size(Size2(width: barWidth, height: 10)),
            .fill: .color(faint(0.18)), .cornerRadius: .number(5), .clips: .bool(true),
        ], children: [tipBar])

        let mealLegend = S.text("Meal Legend", "Meal $148.00", at: Point2(x: 24, y: 172), size: 12, weight: 600, color: faint(0.6))
        let tipLegend = S.text("Tip Legend", "Tip $29.60 (20%)", at: Point2(x: S.column - 174, y: 172), size: 12, weight: 600,
                               color: ColorValue(hex: "#5CE6C0")!, width: 150, align: "Right")

        let totalCard = Layer(name: "Total Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 152)), .size: .size(Size2(width: S.column, height: 210)),
            .fill: .color(darkCard), .cornerRadius: .number(28),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(20), .shadowOffset: .point(Point2(x: 0, y: 10)),
        ], children: [
            S.text("Each Label", "EACH PERSON PAYS", at: Point2(x: 24, y: 24), size: 11, weight: 700, color: faint(0.55)),
            perPersonText, summaryText, barTrack, mealLegend, tipLegend,
        ])

        // Receipt & controls card.
        let dinersValue = S.text("Diners Value", "4 people", at: Point2(x: 20, y: 162), size: 17, weight: 700, color: S.ink)
        let tipValue = S.text("Tip Rate", "20%", at: Point2(x: S.column - 90, y: 66), size: 15, weight: 700,
                              color: emerald, width: 70, align: "Right")

        let controlsCard = Layer(name: "Split Controls", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 386)), .size: .size(Size2(width: S.column, height: 266)),
            .fill: .color(S.surface), .cornerRadius: .number(28),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(14), .shadowOffset: .point(Point2(x: 0, y: 4)),
        ], children: [
            S.text("Venue", "Nopa · Dinner Check", at: Point2(x: 20, y: 22), size: 15, weight: 600, color: S.secondary),
            S.text("Subtotal", "$148.00", at: Point2(x: S.column - 110, y: 22), size: 15, weight: 700, color: S.ink, width: 90, align: "Right"),
            Layer(name: "Rule 1", kind: .view, properties: [
                .position: .point(Point2(x: 20, y: 50)), .size: .size(Size2(width: S.column - 40, height: 1)), .fill: .color(S.hairline),
            ]),
            S.text("Tip Heading", "Tip Percentage", at: Point2(x: 20, y: 66), size: 15, weight: 700, color: S.ink),
            tipValue,
            Layer(name: "Rule 2", kind: .view, properties: [
                .position: .point(Point2(x: 20, y: 146)), .size: .size(Size2(width: S.column - 40, height: 1)), .fill: .color(S.hairline),
            ]),
            dinersValue,
            S.text("Diners Sub", "Split evenly between friends", at: Point2(x: 20, y: 186), size: 13, color: S.secondary),
            Layer(name: "Rule 3", kind: .view, properties: [
                .position: .point(Point2(x: 20, y: 218)), .size: .size(Size2(width: S.column - 40, height: 1)), .fill: .color(S.hairline),
            ]),
            S.text("Tip Note", "Includes 8.6% SF sales tax", at: Point2(x: 20, y: 232), size: 12, weight: 500, color: S.tertiary),
        ])

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: S.header("Table Check", "Tip & Split") + [
                               totalCard, controlsCard,
                               S.hint("Pick a tip or adjust diners", y: 742),
                           ])

        var b = Builder(screen: screen)

        let tipPicker = b.place(
            ComponentLibrary.iOS("Segmented Control"), name: "Tip Picker", in: controlsCard.id,
            at: Point2(x: 20, y: 98), width: S.column - 40,
            inputs: ["Segments": .text("15%, 18%, 20%, 25%"), "Selected": .number(2)],
            patchAt: Point2(x: 48, y: 96)
        )
        let dinerStepper = b.place(
            ComponentLibrary.iOS("Stepper"), name: "Diners", in: controlsCard.id,
            at: Point2(x: S.column - 114, y: 164),
            inputs: ["Value": .number(4), "Minimum": .number(1), "Maximum": .number(8), "Step": .number(1)],
            patchAt: Point2(x: 48, y: 360)
        )

        let calc = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 96)), name: "Calculate",
            script: """
            // Splits a $148 check by tip preset and diner count into formatted labels and bar share.
            inputs = { tipIndex: 2, diners: 4 };
            outputs = { each: 44.4, eachText: "$44.40", summary: "", tipText: "", rate: "20%", dinersText: "4 people", share: 0.167 };

            const rates = [0.15, 0.18, 0.20, 0.25];
            function evaluate(inputs, outputs) {
              const subtotal = 148.0;
              const idx = Math.min(Math.max(Math.round(inputs.tipIndex || 0), 0), 3);
              const pct = rates[idx];
              const count = Math.min(Math.max(Math.round(inputs.diners || 4), 1), 8);
              const tip = subtotal * pct;
              const total = subtotal + tip;
              const each = total / count;
              outputs.each = each;
              outputs.eachText = "$" + each.toFixed(2);
              outputs.summary = count + (count === 1 ? " diner" : " diners") + " · $" + total.toFixed(2) + " total";
              outputs.tipText = "Tip $" + tip.toFixed(2) + " (" + Math.round(pct * 100) + "%)";
              outputs.rate = Math.round(pct * 100) + "%";
              outputs.dinersText = count + (count === 1 ? " person" : " people");
              outputs.share = tip / total;
            }
            """
        ))

        let shareSpring = b.add("spring", at: Point2(x: 624, y: 96), name: "Share Spring", inputs: [
            "target": .number(0.167), "response": .number(0.4), "damping": .number(0.8),
        ])
        let barWidthTransition = b.add("transition", at: Point2(x: 912, y: 96), name: "Tip Width", type: .number, inputs: [
            "start": .number(0), "end": .number(barWidth),
        ])
        let perPersonSpring = b.add("spring", at: Point2(x: 624, y: 360), name: "Amount Spring", inputs: [
            "target": .number(44.4), "response": .number(0.35), "damping": .number(0.85),
        ])

        let tipBarView = b.view(tipBar.id, at: Point2(x: 1200, y: 96))
        let eachOut = b.property(.text, of: perPersonText.id, at: Point2(x: 1200, y: 312))
        let summaryOut = b.property(.text, of: summaryText.id, at: Point2(x: 1200, y: 456))
        let tipLegendOut = b.property(.text, of: tipLegend.id, at: Point2(x: 1200, y: 600))
        let rateOut = b.property(.text, of: tipValue.id, at: Point2(x: 1200, y: 744))
        let dinersOut = b.property(.text, of: dinersValue.id, at: Point2(x: 1200, y: 888))

        b.wire(tipPicker.node!, "Selected", to: calc, "tipIndex")
        b.wire(dinerStepper.node!, "Value", to: calc, "diners")
        b.connect(calc, "share", to: shareSpring, "target")
        b.connect(shareSpring, "value", to: barWidthTransition, "progress")
        b.connect(barWidthTransition, "value", to: tipBarView, "width")
        b.connect(calc, "each", to: perPersonSpring, "target")
        b.connect(calc, "eachText", to: eachOut, "value")
        b.connect(calc, "summary", to: summaryOut, "value")
        b.connect(calc, "tipText", to: tipLegendOut, "value")
        b.connect(calc, "rate", to: rateOut, "value")
        b.connect(calc, "dinersText", to: dinersOut, "value")

        b.note("Split · Tip rate and diners compute every share", around: [calc, shareSpring, barWidthTransition, perPersonSpring])

        return TipSplit(
            document: b.document, tipPicker: tipPicker.layer, dinerStepper: dinerStepper.layer,
            perPersonText: perPersonText.id, tipBar: tipBar.id, perPersonSpring: perPersonSpring
        )
    }
}
