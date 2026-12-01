import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct StickyHeader {
        public let document: Document
        public let header: LayerID
        public let title: LayerID
        public let list: LayerID
        public static let tall: Double = 200
        public static let short: Double = 106
        public static let rowCount = 12
    }

    /// A tall header that shrinks to a bar as the list scrolls under it, then stays put.
    public static func stickyHeader() -> StickyHeader {
        typealias Header = StickyHeader
        typealias S = ExampleStyle
        let trips: [(String, String, String, ColorValue)] = [
            ("Kyoto", "Nov 21 – 28", "leaf.fill", S.coral), ("Lisbon", "Dec 3 – 9", "tram.fill", S.amber),
            ("Reykjavík", "Jan 12 – 16", "snowflake", S.sky), ("Marrakech", "Feb 2 – 8", "sun.max.fill", S.rose),
            ("Patagonia", "Mar 1 – 14", "mountain.2.fill", S.teal), ("Oaxaca", "Apr 5 – 11", "fork.knife", S.plum),
            ("Hokkaido", "May 2 – 9", "fish.fill", S.sage), ("Lofoten", "Jun 14 – 21", "sailboat.fill", S.sky),
            ("Tuscany", "Jul 7 – 13", "wineglass.fill", S.coral), ("Bali", "Aug 3 – 12", "water.waves", S.teal),
            ("Cappadocia", "Sep 9 – 14", "balloon.fill", S.amber), ("Seoul", "Oct 18 – 25", "building.2.fill", S.plum),
        ]
        let rows: [Layer] = (0..<Header.rowCount).map { index in
            let trip = trips[index % trips.count]
            return Layer(name: "Row \(index + 1)", kind: .view, properties: [
                .size: .size(Size2(width: 100, height: 72)), .fill: .color(S.surface), .cornerRadius: .number(20),
                .widthMode: .text("Grow"), .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
                .spacing: .number(14), .paddingHorizontal: .number(14), .paddingVertical: .number(14),
            ], children: [
                Layer(name: "Icon", kind: .view, properties: [
                    .size: .size(Size2(width: 44, height: 44)), .cornerRadius: .number(14), .fill: .color(trip.3),
                    .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
                ], children: [S.symbol("Glyph", trip.2, side: 21, color: .white)]),
                Layer(name: "Title", kind: .text, properties: [
                    .text: .text(trip.0), .fontWeight: .number(600), .textColor: .color(S.ink),
                    .widthMode: .text("Grow"), .heightMode: .text("Auto"),
                ]),
                S.text("Dates", trip.1, size: 15, color: S.secondary),
            ])
        }
        // The list is a scroll view the size of the screen. An empty first row holds the
        // place of the tall header, so the rows start below it and can scroll up under it.
        let space = Layer(name: "Header Space", kind: .view, properties: [
            .size: .size(Size2(width: 100, height: Header.tall - 10)), .widthMode: .text("Grow"),
        ])
        var list = Layer.new(.scrollView, name: "List")
        list.set(.size, .size(S.device))
        list.set(.spacing, .number(10))
        list.set(.paddingHorizontal, .number(16))
        list.set(.paddingVertical, .number(16))
        list.children = [space] + rows
        let header = Layer(name: "Header", kind: .view, properties: [
            .size: .size(Size2(width: S.device.width, height: Header.tall)), .fill: .color(S.night), .clips: .bool(true),
        ], children: [
            Layer(name: "Glow", kind: .ellipse, properties: [
                .position: .point(Point2(x: 230, y: -150)), .size: .size(Size2(width: 300, height: 300)),
                .fill: .color(S.plum.withAlpha(0.22)),
            ]),
        ])
        let titleStart = Point2(x: S.margin, y: 140), titleEnd = Point2(x: S.margin, y: 72)
        let title = S.text("Title", "Journeys", at: titleStart, size: 36, weight: 700, color: .white)
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: [list, header, title, S.hint(S.pointing(mac: "Drag the list up", touch: "Swipe the list up"), symbol: "hand.draw.fill")])

        var b = Builder(screen: screen)
        let scroll = b.view(list.id, at: Point2(x: 48, y: 96))
        let collapse = b.add("progress", at: Point2(x: 336, y: 96), name: "Collapse", inputs: [
            "start": .number(0), "end": .number(Header.short - Header.tall),
        ])
        let clamp = b.add("clamp", at: Point2(x: 624, y: 96))
        let height = b.add("transition", at: Point2(x: 912, y: 96), name: "Header Height", type: .size, inputs: [
            "start": .size(Size2(width: S.device.width, height: Header.tall)), "end": .size(Size2(width: S.device.width, height: Header.short)),
        ])
        let fontSize = b.add("transition", at: Point2(x: 912, y: 264), name: "Title Size", type: .number, inputs: [
            "start": .number(36), "end": .number(20),
        ])
        let place = b.add("transition", at: Point2(x: 912, y: 432), name: "Title Position", type: .point, inputs: [
            "start": .point(titleStart), "end": .point(titleEnd),
        ])
        let headerSize = b.property(.size, of: header.id, at: Point2(x: 1200, y: 96))
        let titleSize = b.property(.fontSize, of: title.id, at: Point2(x: 1200, y: 264))
        let titlePosition = b.property(.position, of: title.id, at: Point2(x: 1200, y: 264))
        b.connect(scroll, "offset", to: collapse, "value")
        b.connect(collapse, "progress", to: clamp, "value")
        b.connect(clamp, "result", to: height, "progress")
        b.connect(clamp, "result", to: fontSize, "progress")
        b.connect(clamp, "result", to: place, "progress")
        b.connect(height, "value", to: headerSize, "value")
        b.connect(fontSize, "value", to: titleSize, "value")
        b.connect(place, "value", to: titlePosition, "value")
        b.note("Collapse · Scrolled 0 to 94 points is 0 to 1", around: [scroll, collapse, clamp])
        b.note("Shrink · Header follows", around: [height, fontSize, place])
        return StickyHeader(document: b.document, header: header.id, title: title.id, list: list.id)
    }
}
