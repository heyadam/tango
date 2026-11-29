import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct BoardingPass {
        public let document: Document
        public let summaryScreen: LayerID
        public let scannerScreen: LayerID
        public let passCard: LayerID
        public let closeButton: LayerID
        public let openPass: NodeID
    }

    /// Two-screen airline boarding pass demonstrating contextual progressive disclosure
    /// with Morph continuity: tapping the pass morphs it cleanly into a high-contrast
    /// full-screen gate scanner with barcode and boarding callout.
    public static func boardingPass() -> BoardingPass {
        typealias S = ExampleStyle
        let w = S.device.width
        let navy = ColorValue(hex: "#0F1C3F")!
        let skyTint = ColorValue(hex: "#DCE8FF")!
        let gateGreen = ColorValue(hex: "#16A34A")!
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        func mono(_ name: String, _ text: String, at point: Point2, size: Double = 12, color: ColorValue, width: Double? = nil, align: String? = nil) -> Layer {
            var layer = S.text(name, text, at: point, size: size, weight: 700, color: color, width: width, align: align)
            layer.properties[.fontFamily] = .text("SF Mono")
            return layer
        }

        // Crisp barcode drawn with pure Tango views (no image asset needed).
        func barcode(width: Double, height: Double, at point: Point2, dark: Bool = true) -> Layer {
            let weights: [Double] = [3, 1, 2, 4, 1, 2, 1, 3, 2, 1, 4, 2, 1, 3, 1, 2, 3, 1, 2, 4, 1, 2, 3, 1, 2]
            let gaps: [Double] = [2, 3, 1, 2, 2, 1, 3, 2, 1, 3, 2, 1, 2, 2, 3, 1, 2, 2, 1, 2, 3, 1, 2, 2, 0]
            let total = weights.reduce(0, +) + gaps.reduce(0, +)
            let scale = width / total
            var x = 0.0
            let bars: [Layer] = zip(weights, gaps).enumerated().map { index, pair in
                let bar = Layer(name: "Bar \(index + 1)", kind: .view, properties: [
                    .position: .point(Point2(x: x, y: 0)),
                    .size: .size(Size2(width: max(1.5, pair.0 * scale), height: height)),
                    .fill: .color(dark ? S.ink : white), .cornerRadius: .number(1),
                ])
                x += (pair.0 + pair.1) * scale
                return bar
            }
            return Layer(name: "Barcode", kind: .view, properties: [
                .position: .point(point), .size: .size(Size2(width: width, height: height)),
            ], children: bars)
        }

        // Screen 1: Flight overview + compact tappable Boarding Pass card.
        let statusBadge = Layer(name: "Status Badge", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 152)), .size: .size(Size2(width: 152, height: 30)),
            .fill: .color(ColorValue(hex: "#E6F7EC")!), .cornerRadius: .number(15),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(6),
        ], children: [
            S.symbol("Dot", "checkmark.circle.fill", side: 14, color: gateGreen),
            S.text("Status", "On Time · Gate G92", size: 12, weight: 700, color: gateGreen),
        ])

        let passCard = Layer(name: "Pass Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 204)), .size: .size(Size2(width: S.column, height: 396)),
            .fill: .color(navy), .cornerRadius: .number(30), .clips: .bool(true),
            .shadowColor: .color(ColorValue(red: 0.05, green: 0.1, blue: 0.28, alpha: 0.26)),
            .shadowRadius: .number(24), .shadowOffset: .point(Point2(x: 0, y: 12)),
        ], children: [
            mono("Airline", "ANA · FLIGHT NH 7", at: Point2(x: 24, y: 24), color: faint(0.65)),
            mono("Cabin", "BUSINESS", at: Point2(x: S.column - 124, y: 24), color: skyTint, width: 100, align: "Right"),
            S.text("From", "SFO", at: Point2(x: 24, y: 66), size: 44, weight: 800, color: white),
            S.symbol("Plane", "airplane", at: Point2(x: S.column / 2 - 14, y: 78), side: 28, color: skyTint),
            S.text("To", "HND", at: Point2(x: S.column - 144, y: 66), size: 44, weight: 800, color: white, width: 120, align: "Right"),
            S.text("From City", "San Francisco", at: Point2(x: 24, y: 118), size: 13, color: faint(0.65)),
            S.text("To City", "Tokyo Haneda", at: Point2(x: S.column - 144, y: 118), size: 13, color: faint(0.65), width: 120, align: "Right"),
            Layer(name: "Divider", kind: .view, properties: [
                .position: .point(Point2(x: 24, y: 158)), .size: .size(Size2(width: S.column - 48, height: 1)),
                .fill: .color(faint(0.16)),
            ]),
            mono("Boarding Label", "BOARDING", at: Point2(x: 24, y: 180), size: 11, color: faint(0.55)),
            S.text("Boarding Value", "11:40", at: Point2(x: 24, y: 198), size: 22, weight: 700, color: white),
            mono("Gate Label", "GATE", at: Point2(x: 148, y: 180), size: 11, color: faint(0.55)),
            S.text("Gate Value", "G92", at: Point2(x: 148, y: 198), size: 22, weight: 700, color: white),
            mono("Seat Label", "SEAT", at: Point2(x: 264, y: 180), size: 11, color: faint(0.55)),
            S.text("Seat Value", "14A", at: Point2(x: 264, y: 198), size: 22, weight: 700, color: skyTint),
            Layer(name: "Ticket Footer", kind: .view, properties: [
                .position: .point(Point2(x: 16, y: 256)), .size: .size(Size2(width: S.column - 32, height: 124)),
                .fill: .color(white), .cornerRadius: .number(20),
            ], children: [
                S.text("Passenger", "KENJI SATO · GROUP 1", at: Point2(x: 16, y: 14), size: 11, weight: 700, color: S.secondary),
                barcode(width: S.column - 64, height: 56, at: Point2(x: 16, y: 40)),
                mono("Code", "NH007 · SFOHND · 14A", at: Point2(x: 16, y: 102), size: 10, color: S.tertiary),
            ]),
        ])

        let infoRow = Layer(name: "Departure Note", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 626)), .size: .size(Size2(width: S.column, height: 68)),
            .fill: .color(S.surface), .cornerRadius: .number(20),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(8), .shadowOffset: .point(Point2(x: 0, y: 2)),
        ], children: [
            S.symbol("Walk", "figure.walk", at: Point2(x: 18, y: 22), side: 24, color: S.accent),
            S.text("Walk Title", "8 min walk to Gate G92", at: Point2(x: 54, y: 15), size: 15, weight: 600, color: S.ink),
            S.text("Walk Sub", "International Terminal · Concourse G", at: Point2(x: 54, y: 37), size: 13, color: S.secondary),
        ])

        var summaryScreen = Layer.newPage(name: "Summary")
        summaryScreen.properties[.fill] = .color(S.paper)
        summaryScreen.children = S.header("Upcoming Flight", "Tokyo") + [
            statusBadge, passCard, infoRow,
            S.hint("Tap the pass to scan at gate", y: 744),
        ]

        // Screen 2: High-brightness full-screen Gate Scanner (shares "Pass Card" name for Morph!).
        let closeButton = Layer(name: "Done", kind: .view, properties: [
            .position: .point(Point2(x: w - S.margin - 76, y: 66)), .size: .size(Size2(width: 76, height: 36)),
            .fill: .color(faint(0.16)), .cornerRadius: .number(18),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], children: [S.text("Label", "Done", size: 15, weight: 600, color: white)])

        let expandedPass = Layer(name: "Pass Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 126)), .size: .size(Size2(width: S.column, height: 590)),
            .fill: .color(white), .cornerRadius: .number(32), .clips: .bool(true),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.3)), .shadowRadius: .number(24), .shadowOffset: .point(Point2(x: 0, y: 12)),
        ], children: [
            Layer(name: "Top Strip", kind: .view, properties: [
                .position: .point(.zero), .size: .size(Size2(width: S.column, height: 156)),
                .fill: .color(navy),
            ], children: [
                mono("Airline", "ANA · FLIGHT NH 7 · GROUP 1", at: Point2(x: 24, y: 24), color: faint(0.7)),
                S.text("Route", "SFO → HND", at: Point2(x: 24, y: 54), size: 36, weight: 800, color: white),
                S.text("Passenger", "Kenji Sato · Seat 14A · Gate G92", at: Point2(x: 24, y: 108), size: 15, weight: 600, color: skyTint),
            ]),
            S.text("Scan Prompt", "HOLD NEAR GATE READER", at: Point2(x: 0, y: 196), size: 12, weight: 700,
                   color: S.secondary, width: S.column, align: "Center"),
            barcode(width: S.column - 56, height: 186, at: Point2(x: 28, y: 236)),
            mono("Serial", "M1SATO/KENJI   E7K9P2 SFOHNDNH 0007 332C014A", at: Point2(x: 24, y: 442), size: 11,
                 color: S.secondary, width: S.column - 48, align: "Center"),
            Layer(name: "Brightness Note", kind: .view, properties: [
                .position: .point(Point2(x: 24, y: 492)), .size: .size(Size2(width: S.column - 48, height: 64)),
                .fill: .color(ColorValue(hex: "#F2F4F8")!), .cornerRadius: .number(16),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
                .spacing: .number(10),
            ], children: [
                S.symbol("Bright", "sun.max.fill", side: 20, color: S.accent),
                S.text("Note", "Maximum screen brightness active", size: 14, weight: 600, color: S.ink),
            ]),
        ])

        var scannerScreen = Layer.newPage(name: "Gate Scanner")
        scannerScreen.properties[.fill] = .color(navy)
        scannerScreen.children = [
            S.text("Scanner Title", "Gate Pass", at: Point2(x: S.margin, y: 70), size: 20, weight: 700, color: white),
            closeButton,
            expandedPass,
            S.hint("Tap Done to return", symbol: "arrow.uturn.backward", y: 756, dark: true),
        ]

        let device = Layer(name: "Device", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: [summaryScreen, scannerScreen])

        var b = Builder(screen: device)
        let tapPass = b.attach(PatchKind.tap, to: passCard.id, at: Point2(x: 48, y: 96))
        let openPass = b.attach(PatchKind.navigate, to: scannerScreen.id, at: Point2(x: 336, y: 96), inputs: [
            "style": .text("Morph"), "response": .number(0.42),
        ])
        let tapDone = b.attach(PatchKind.tap, to: closeButton.id, at: Point2(x: 48, y: 384))
        let goBack = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 384), inputs: ["response": .number(0.42)])

        b.connect(tapPass, "tapped", to: openPass, "go")
        b.connect(tapDone, "tapped", to: goBack, "go")
        b.note("Scan · Tapping the pass morphs it full-screen", around: [tapPass, openPass])
        b.note("Return · Done morphs back to flight summary", around: [tapDone, goBack])

        return BoardingPass(
            document: b.document, summaryScreen: summaryScreen.id, scannerScreen: scannerScreen.id,
            passCard: passCard.id, closeButton: closeButton.id, openPass: openPass
        )
    }
}
