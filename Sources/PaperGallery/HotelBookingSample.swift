import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct HotelBooking {
        public let document: Document
        public let roomsScreen: LayerID
        public let summaryScreen: LayerID
        public let roomCards: [LayerID]
        public let reserveButton: LayerID
        public let backButton: LayerID
        public let nightStepper: LayerID
        public let totalText: LayerID
        public let barPriceText: LayerID
    }

    /// Boutique Kyoto ryokan room selector with a two-screen Push flow demonstrating clear
    /// comparison and transparent pricing: choose a suite, tap Reserve to push to the
    /// booking summary, and adjust nights to see the itemized total recalculate live.
    public static func hotelBooking() -> HotelBooking {
        typealias S = ExampleStyle
        let cedar = ColorValue(hex: "#2D4F43")!
        let cedarSoft = ColorValue(hex: "#E8F1ED")!

        struct Room {
            let name: String
            let detail: String
            let rate: Int
            let sky: ColorValue
            let hills: (far: ColorValue, near: ColorValue)
        }
        let rooms: [Room] = [
            Room(name: "Garden Suite", detail: "48 m² · Private moss courtyard", rate: 320,
                 sky: ColorValue(hex: "#CBE4D8")!, hills: (ColorValue(hex: "#5F947E")!, cedar)),
            Room(name: "Cedar Loft", detail: "56 m² · Hinoki soaking tub", rate: 410,
                 sky: ColorValue(hex: "#F2DEC8")!, hills: (ColorValue(hex: "#B87E52")!, ColorValue(hex: "#6E4427")!)),
            Room(name: "River Pavilion", detail: "72 m² · Kamo River terrace", rate: 540,
                 sky: ColorValue(hex: "#C7DAF2")!, hills: (ColorValue(hex: "#587EB0")!, ColorValue(hex: "#28416B")!)),
        ]

        var roomCards: [Layer] = []
        for (index, room) in rooms.enumerated() {
            let y = 152 + Double(index) * 144
            var art = S.scene("Art", size: Size2(width: 96, height: 100), sky: room.sky, hills: room.hills, radius: 18)
            art.properties[.position] = .point(Point2(x: 14, y: 14))
            let card = Layer(name: room.name, kind: .view, properties: [
                .position: .point(Point2(x: S.margin, y: y)), .size: .size(Size2(width: S.column, height: 128)),
                .fill: .color(S.surface), .cornerRadius: .number(24),
                .strokeColor: .color(index == 0 ? cedar : S.hairline), .strokeWidth: .number(index == 0 ? 2.5 : 1),
                .shadowColor: .color(S.shadow), .shadowRadius: .number(12), .shadowOffset: .point(Point2(x: 0, y: 4)),
            ], children: [
                art,
                S.text("Title", room.name, at: Point2(x: 126, y: 20), size: 18, weight: 700, color: S.ink),
                S.text("Detail", room.detail, at: Point2(x: 126, y: 46), size: 13, color: S.secondary, width: 218),
                S.text("Rate", "$\(room.rate)", at: Point2(x: 126, y: 84), size: 22, weight: 800, color: cedar),
                S.text("Per Night", "/ night", at: Point2(x: 186, y: 92), size: 13, color: S.tertiary),
            ])
            roomCards.append(card)
        }

        // Sticky booking bar at bottom of Screen 1.
        let barRoomText = S.text("Selected Room", "Garden Suite", at: Point2(x: 20, y: 18), size: 14, weight: 600, color: S.secondary)
        let barPriceText = S.text("Nightly Rate", "$320 / night", at: Point2(x: 20, y: 40), size: 20, weight: 800, color: S.ink)
        let reserveButton = S.button("Reserve", "Reserve", at: Point2(x: S.column - 140, y: 16), width: 124, height: 48, fill: cedar)
        let bookingBar = Layer(name: "Booking Bar", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 616)), .size: .size(Size2(width: S.column, height: 80)),
            .fill: .color(S.surface), .cornerRadius: .number(26),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(18), .shadowOffset: .point(Point2(x: 0, y: 8)),
        ], children: [barRoomText, barPriceText, reserveButton])

        var roomsScreen = Layer.newPage(name: "Rooms")
        roomsScreen.properties[.fill] = .color(S.paper)
        roomsScreen.children = S.header("Kamo River Inn · Kyoto", "Choose a Suite") + roomCards + [
            bookingBar,
            S.hint("Pick a room, then tap Reserve", y: 742),
        ]

        // Screen 2: Transparent itemized Booking Summary with night Stepper.
        let backButton = Layer(name: "Back", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 66)), .size: .size(Size2(width: 96, height: 36)),
            .fill: .color(S.surface), .cornerRadius: .number(18),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(4),
        ], children: [
            S.symbol("Chevron", "chevron.left", side: 14, color: cedar, weight: 700),
            S.text("Label", "Suites", size: 15, weight: 600, color: cedar),
        ])

        let summaryRoom = S.text("Summary Room", "Garden Suite", at: Point2(x: 22, y: 24), size: 22, weight: 700, color: S.ink)
        let summaryDetail = S.text("Summary Detail", "48 m² · Private moss courtyard", at: Point2(x: 22, y: 54), size: 14, color: S.secondary)
        let nightsText = S.text("Nights Label", "2 nights", at: Point2(x: 22, y: 112), size: 17, weight: 700, color: S.ink)
        let nightsSub = S.text("Dates", "Oct 14 – Oct 16 · Free cancellation", at: Point2(x: 22, y: 138), size: 13, color: S.secondary)

        let subtotalText = S.text("Subtotal", "$640", at: Point2(x: S.column - 122, y: 196), size: 15, weight: 600, color: S.ink, width: 100, align: "Right")
        let taxText = S.text("Tax", "$64", at: Point2(x: S.column - 122, y: 228), size: 15, weight: 600, color: S.ink, width: 100, align: "Right")
        let totalText = S.text("Total", "$704", at: Point2(x: S.column - 142, y: 276), size: 28, weight: 800, color: cedar, width: 120, align: "Right")

        let summaryCard = Layer(name: "Summary Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 184)), .size: .size(Size2(width: S.column, height: 344)),
            .fill: .color(S.surface), .cornerRadius: .number(28),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(16), .shadowOffset: .point(Point2(x: 0, y: 6)),
        ], children: [
            summaryRoom, summaryDetail,
            Layer(name: "Rule 1", kind: .view, properties: [
                .position: .point(Point2(x: 22, y: 90)), .size: .size(Size2(width: S.column - 44, height: 1)), .fill: .color(S.hairline),
            ]),
            nightsText, nightsSub,
            Layer(name: "Rule 2", kind: .view, properties: [
                .position: .point(Point2(x: 22, y: 174)), .size: .size(Size2(width: S.column - 44, height: 1)), .fill: .color(S.hairline),
            ]),
            S.text("Room Fee Label", "Suite subtotal", at: Point2(x: 22, y: 196), size: 15, color: S.secondary),
            subtotalText,
            S.text("Tax Label", "Kyoto accommodation tax (10%)", at: Point2(x: 22, y: 228), size: 15, color: S.secondary),
            taxText,
            Layer(name: "Rule 3", kind: .view, properties: [
                .position: .point(Point2(x: 22, y: 262)), .size: .size(Size2(width: S.column - 44, height: 1)), .fill: .color(S.hairline),
            ]),
            S.text("Total Label", "Total due at check-in", at: Point2(x: 22, y: 284), size: 16, weight: 700, color: S.ink),
            totalText,
        ])

        let perkPill = Layer(name: "Perk", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 552)), .size: .size(Size2(width: S.column, height: 56)),
            .fill: .color(cedarSoft), .cornerRadius: .number(18),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(8),
        ], children: [
            S.symbol("Cup", "cup.and.saucer.fill", side: 18, color: cedar),
            S.text("Perk Text", "Includes kaiseki breakfast for two", size: 14, weight: 600, color: cedar),
        ])

        var summaryScreen = Layer.newPage(name: "Summary")
        summaryScreen.properties[.fill] = .color(S.paper)
        summaryScreen.children = [
            backButton,
            S.text("Summary Heading", "Your Stay", at: Point2(x: S.margin, y: 120), size: 32, weight: 700, color: S.ink),
            summaryCard, perkPill,
            S.hint("Adjust nights or swipe back", y: 742),
        ]

        let device = Layer(name: "Device", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: [roomsScreen, summaryScreen])

        var b = Builder(screen: device)

        // Room selection & border highlight.
        let taps = roomCards.enumerated().map { index, card in
            b.attach(PatchKind.tap, to: card.id, at: Point2(x: 48, y: 96 + Double(index) * 168))
        }
        let chosen = b.add("optionSwitch", at: Point2(x: 336, y: 96), name: "Suite")
        for (index, tap) in taps.enumerated() { b.connect(tap, "tapped", to: chosen, "set\(index)") }

        let nightStepper = b.place(
            ComponentLibrary.iOS("Stepper"), name: "Nights", in: summaryCard.id,
            at: Point2(x: S.column - 116, y: 112),
            inputs: ["Value": .number(2), "Minimum": .number(1), "Maximum": .number(7), "Step": .number(1)],
            patchAt: Point2(x: 336, y: 360)
        )

        let pricing = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 624, y: 96)), name: "Pricing",
            script: """
            // Computes suite selection highlights, nightly bar readout, and itemized stay total.
            inputs = { suite: 0, nights: 2 };
            outputs = {
              room: "Garden Suite", detail: "", nightly: "$320 / night", nightsLabel: "2 nights",
              subtotal: "$640", tax: "$64", total: "$704",
              s0: color("#2D4F43"), s1: color("#E6E2DA"), s2: color("#E6E2DA"),
              w0: 2.5, w1: 1, w2: 1
            };

            const suites = [
              { name: "Garden Suite", detail: "48 m² · Private moss courtyard", rate: 320 },
              { name: "Cedar Loft", detail: "56 m² · Hinoki soaking tub", rate: 410 },
              { name: "River Pavilion", detail: "72 m² · Kamo River terrace", rate: 540 }
            ];
            function evaluate(inputs, outputs) {
              const i = Math.min(Math.max(Math.round(inputs.suite || 0), 0), 2);
              const n = Math.min(Math.max(Math.round(inputs.nights || 2), 1), 7);
              const s = suites[i];
              const sub = s.rate * n;
              const tax = Math.round(sub * 0.1);
              outputs.room = s.name;
              outputs.detail = s.detail;
              outputs.nightly = "$" + s.rate + " / night";
              outputs.nightsLabel = n + (n === 1 ? " night" : " nights");
              outputs.subtotal = "$" + sub;
              outputs.tax = "$" + tax;
              outputs.total = "$" + (sub + tax);
              for (let k = 0; k < 3; k++) {
                outputs["s" + k] = color(k === i ? "#2D4F43" : "#E6E2DA");
                outputs["w" + k] = k === i ? 2.5 : 1;
              }
            }
            """
        ))

        b.connect(chosen, "option", to: pricing, "suite")
        b.wire(nightStepper.node!, "Value", to: pricing, "nights")

        for index in 0..<3 {
            let cardView = b.view(roomCards[index].id, at: Point2(x: 1200, y: 96 + Double(index) * 192))
            b.connect(pricing, "s\(index)", to: cardView, "strokeColor")
            b.connect(pricing, "w\(index)", to: cardView, "strokeWidth")
        }
        b.connect(pricing, "room", to: b.property(.text, of: barRoomText.id, at: Point2(x: 1200, y: 696)), "value")
        b.connect(pricing, "nightly", to: b.property(.text, of: barPriceText.id, at: Point2(x: 1200, y: 840)), "value")
        b.connect(pricing, "room", to: b.property(.text, of: summaryRoom.id, at: Point2(x: 1200, y: 984)), "value")
        b.connect(pricing, "detail", to: b.property(.text, of: summaryDetail.id, at: Point2(x: 1200, y: 1128)), "value")
        b.connect(pricing, "nightsLabel", to: b.property(.text, of: nightsText.id, at: Point2(x: 1200, y: 1272)), "value")
        b.connect(pricing, "subtotal", to: b.property(.text, of: subtotalText.id, at: Point2(x: 1200, y: 1416)), "value")
        b.connect(pricing, "tax", to: b.property(.text, of: taxText.id, at: Point2(x: 1200, y: 1560)), "value")
        b.connect(pricing, "total", to: b.property(.text, of: totalText.id, at: Point2(x: 1200, y: 1704)), "value")

        // Navigation flow: Reserve pushes Summary; Back returns.
        let tapReserve = b.attach(PatchKind.tap, to: reserveButton.id, at: Point2(x: 48, y: 648))
        let pushSummary = b.attach(PatchKind.navigate, to: summaryScreen.id, at: Point2(x: 336, y: 648), inputs: ["style": .text("Push")])
        let tapBack = b.attach(PatchKind.tap, to: backButton.id, at: Point2(x: 48, y: 912))
        let popBack = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 912))
        b.connect(tapReserve, "tapped", to: pushSummary, "go")
        b.connect(tapBack, "tapped", to: popBack, "go")

        b.note("Select · Suites highlight and recalculate stay pricing", around: taps + [chosen, pricing])
        b.note("Flow · Reserve pushes summary, Back returns", around: [tapReserve, pushSummary, tapBack, popBack])

        return HotelBooking(
            document: b.document, roomsScreen: roomsScreen.id, summaryScreen: summaryScreen.id,
            roomCards: roomCards.map(\.id), reserveButton: reserveButton.id, backButton: backButton.id,
            nightStepper: nightStepper.layer, totalText: totalText.id, barPriceText: barPriceText.id
        )
    }
}
