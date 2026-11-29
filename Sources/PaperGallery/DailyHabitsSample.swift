import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct DailyHabits {
        public let document: Document
        public let cards: [LayerID]
        public let checks: [LayerID]
        public let progressBar: LayerID
        public let badgeText: LayerID
        public let progressSpring: NodeID
    }

    /// Morning ritual habit tracker demonstrating micro-reward feedback and progress
    /// momentum: tap each habit to check it off with springy icon scale, tinted surface
    /// confirmation, live progress bar, and an emerald completion celebration.
    public static func dailyHabits() -> DailyHabits {
        typealias S = ExampleStyle
        let doneGreen = ColorValue(hex: "#10B981")!
        let doneTint = ColorValue(hex: "#EAFBF4")!

        // Top progress card.
        let summaryTitle = S.text("Summary", "1 of 4 completed", at: Point2(x: 20, y: 20), size: 20, weight: 700, color: S.ink)
        let badgeLabel = S.text("Badge Text", "25%", size: 12, weight: 700, color: S.accent)
        let badge = Layer(name: "Badge", kind: .view, properties: [
            .position: .point(Point2(x: S.column - 118, y: 18)), .size: .size(Size2(width: 98, height: 28)),
            .fill: .color(ColorValue(hex: "#ECEFFE")!), .cornerRadius: .number(14),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], children: [badgeLabel])

        let barMax = S.column - 40
        let progressBar = Layer(name: "Progress Fill", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: barMax * 0.25, height: 10)),
            .fill: .color(S.accent), .cornerRadius: .number(5),
        ])
        let barTrack = Layer(name: "Progress Track", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 60)), .size: .size(Size2(width: barMax, height: 10)),
            .fill: .color(S.hairline), .cornerRadius: .number(5), .clips: .bool(true),
        ], children: [progressBar])

        let summaryCard = Layer(name: "Today Progress", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 150)), .size: .size(Size2(width: S.column, height: 92)),
            .fill: .color(S.surface), .cornerRadius: .number(24),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(14), .shadowOffset: .point(Point2(x: 0, y: 4)),
        ], children: [summaryTitle, badge, barTrack])

        struct HabitSpec {
            let name: String
            let subtitle: String
            let icon: String
            let color: ColorValue
            let startsDone: Bool
        }
        let specs: [HabitSpec] = [
            HabitSpec(name: "Hydrate 500 ml", subtitle: "Before morning coffee", icon: "drop.fill", color: S.sky, startsDone: true),
            HabitSpec(name: "Read 20 minutes", subtitle: "Design of Everyday Things", icon: "book.fill", color: S.amber, startsDone: false),
            HabitSpec(name: "Walk 5,000 steps", subtitle: "Outside before noon", icon: "figure.walk", color: S.sage, startsDone: false),
            HabitSpec(name: "Evening journal", subtitle: "Three lines of reflection", icon: "pencil.line", color: S.plum, startsDone: false),
        ]

        var cards: [Layer] = []
        var checkGlyphs: [Layer] = []
        var checkCircles: [Layer] = []

        for (index, spec) in specs.enumerated() {
            let y = 264 + Double(index) * 98
            let iconTile = Layer(name: "Icon Tile", kind: .view, properties: [
                .position: .point(Point2(x: 16, y: 19)), .size: .size(Size2(width: 46, height: 46)),
                .fill: .color(spec.color.withAlpha(0.14)), .cornerRadius: .number(15),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            ], children: [S.symbol("Glyph", spec.icon, side: 20, color: spec.color)])

            let glyph = S.symbol("Mark", "checkmark", side: 14, color: .white, weight: 800)
            let circle = Layer(name: "Check", kind: .view, properties: [
                .position: .point(Point2(x: S.column - 48, y: 27)), .size: .size(Size2(width: 30, height: 30)),
                .fill: .color(spec.startsDone ? doneGreen : S.hairline), .cornerRadius: .number(15),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            ], children: [glyph])

            let card = Layer(name: spec.name, kind: .view, properties: [
                .position: .point(Point2(x: S.margin, y: y)), .size: .size(Size2(width: S.column, height: 84)),
                .fill: .color(spec.startsDone ? doneTint : S.surface), .cornerRadius: .number(22),
                .shadowColor: .color(S.shadow), .shadowRadius: .number(10), .shadowOffset: .point(Point2(x: 0, y: 3)),
            ], children: [
                iconTile,
                S.text("Title", spec.name, at: Point2(x: 76, y: 21), size: 17, weight: 600, color: S.ink),
                S.text("Subtitle", spec.subtitle, at: Point2(x: 76, y: 45), size: 13, color: S.secondary),
                circle,
            ])
            cards.append(card)
            checkCircles.append(circle)
            checkGlyphs.append(glyph)
        }

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: S.header("Morning Ritual", "Daily Habits") + [summaryCard] + cards + [
                               S.hint("Tap habits to complete today", y: 742),
                           ])

        var b = Builder(screen: screen)

        var taps: [NodeID] = []
        var switches: [NodeID] = []
        var springs: [NodeID] = []

        for (index, spec) in specs.enumerated() {
            let rowY = 96 + Double(index) * 264
            let tap = b.attach(PatchKind.tap, to: cards[index].id, at: Point2(x: 48, y: rowY))
            let toggle = b.add("switch", at: Point2(x: 336, y: rowY), name: "Habit \(index + 1)",
                               inputs: ["start": .bool(spec.startsDone)])
            let spring = b.add("spring", at: Point2(x: 624, y: rowY), name: "Check \(index + 1)", inputs: [
                "target": .number(spec.startsDone ? 1 : 0), "response": .number(0.32), "damping": .number(0.62),
            ])
            let cardTint = b.add("transition", at: Point2(x: 912, y: rowY), name: "Tint \(index + 1)", type: .color, inputs: [
                "start": .color(S.surface), "end": .color(doneTint),
            ])
            let circleFill = b.add("transition", at: Point2(x: 912, y: rowY + 132), name: "Badge \(index + 1)", type: .color, inputs: [
                "start": .color(S.hairline), "end": .color(doneGreen),
            ])

            let cardView = b.view(cards[index].id, at: Point2(x: 1200, y: rowY))
            let circleView = b.view(checkCircles[index].id, at: Point2(x: 1200, y: rowY + 132))
            let glyphView = b.view(checkGlyphs[index].id, at: Point2(x: 1488, y: rowY))

            b.connect(tap, "tapped", to: toggle, "flip")
            b.connect(toggle, "on", to: spring, "target")
            b.connect(spring, "value", to: cardTint, "progress")
            b.connect(spring, "value", to: circleFill, "progress")
            b.connect(cardTint, "value", to: cardView, "fill")
            b.connect(circleFill, "value", to: circleView, "fill")
            b.connect(spring, "value", to: glyphView, "opacity")
            b.connect(spring, "value", to: glyphView, "scale")

            taps.append(tap)
            switches.append(toggle)
            springs.append(spring)
        }

        // Aggregate completion count into the top summary card & celebration state.
        let tally = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 1200)), name: "Tally",
            script: """
            // Counts completed habits and flips the header badge to emerald when all 4 are done.
            inputs = { h0: true, h1: false, h2: false, h3: false };
            outputs = { progress: 0.25, summary: "1 of 4 completed", badge: "25%", barColor: color("#4B5CF0"), badgeBg: color("#ECEFFE"), badgeInk: color("#4B5CF0") };

            function evaluate(inputs, outputs) {
              const count = (inputs.h0 ? 1 : 0) + (inputs.h1 ? 1 : 0) + (inputs.h2 ? 1 : 0) + (inputs.h3 ? 1 : 0);
              outputs.progress = count / 4;
              outputs.summary = count === 4 ? "All 4 completed" : (count + " of 4 completed");
              if (count === 4) {
                outputs.badge = "Day Complete";
                outputs.barColor = color("#10B981");
                outputs.badgeBg = color("#E6F9F0");
                outputs.badgeInk = color("#059669");
              } else {
                outputs.badge = Math.round((count / 4) * 100) + "%";
                outputs.barColor = color("#4B5CF0");
                outputs.badgeBg = color("#ECEFFE");
                outputs.badgeInk = color("#4B5CF0");
              }
            }
            """
        ))
        let progressSpring = b.add("spring", at: Point2(x: 624, y: 1200), name: "Daily Progress", inputs: [
            "target": .number(0.25), "response": .number(0.42), "damping": .number(0.78),
        ])
        let progressWidth = b.add("transition", at: Point2(x: 912, y: 1200), name: "Bar Width", type: .number, inputs: [
            "start": .number(0), "end": .number(barMax),
        ])

        let barView = b.view(progressBar.id, at: Point2(x: 1200, y: 1200))
        let summaryOut = b.property(.text, of: summaryTitle.id, at: Point2(x: 1200, y: 1368))
        let badgeOut = b.property(.text, of: badgeLabel.id, at: Point2(x: 1200, y: 1512))
        let badgeFill = b.property(.fill, of: badge.id, at: Point2(x: 1200, y: 1656))
        let badgeInk = b.property(.textColor, of: badgeLabel.id, at: Point2(x: 1200, y: 1800))

        for index in 0..<4 {
            b.connect(switches[index], "on", to: tally, "h\(index)")
        }
        b.connect(tally, "progress", to: progressSpring, "target")
        b.connect(progressSpring, "value", to: progressWidth, "progress")
        b.connect(progressWidth, "value", to: barView, "width")
        b.connect(tally, "barColor", to: barView, "fill")
        b.connect(tally, "summary", to: summaryOut, "value")
        b.connect(tally, "badge", to: badgeOut, "value")
        b.connect(tally, "badgeBg", to: badgeFill, "value")
        b.connect(tally, "badgeInk", to: badgeInk, "value")

        b.note("Toggle · Each habit springs its checkmark and tint", around: taps + switches + springs)
        b.note("Momentum · Progress fills and celebrates at 4 of 4", around: [tally, progressSpring, progressWidth])

        return DailyHabits(
            document: b.document, cards: cards.map(\.id), checks: checkCircles.map(\.id),
            progressBar: progressBar.id, badgeText: badgeLabel.id, progressSpring: progressSpring
        )
    }
}
