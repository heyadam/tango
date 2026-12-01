import Foundation
import PaperModel
import PaperEngine
import PaperGallery

extension Fixtures {
    private static func caption(
        _ name: String, _ string: String, at point: Point2 = .zero, size: Double = 17, weight: Double = 400,
        color: ColorValue = .black
    ) -> Layer {
        Layer(name: name, kind: .text, properties: [
            .position: .point(point), .text: .text(string), .fontSize: .number(size), .fontWeight: .number(weight),
            .textColor: .color(color), .widthMode: .text("Auto"), .heightMode: .text("Auto"),
        ])
    }

    private static func inset(_ name: String, _ child: Layer, spacing: Double = 0) -> Layer {
        Layer(name: name, kind: .view, properties: [
            .layout: .text("Stack"), .spacing: .number(spacing), .paddingHorizontal: .number(20),
            .widthMode: .text("Grow"), .heightMode: .text("Auto"),
        ], children: [child])
    }

    public struct NestedScroll {
        public let document: Document
        public let feed: LayerID
        public let carousels: [LayerID]
        public let cards: [LayerID]
        public let hearts: [LayerID]
        public let carouselPatches: [NodeID]
        public let feedPatch: NodeID

        public struct Shelf: Sendable {
            public let name: String
            public let kicker: String
            public let card: Size2
            public let page: Double
            public let titles: [String]
            public let colors: [String]
            public let symbols: [String]
        }

        public static let spacing: Double = 12
        public static let shelves: [Shelf] = [
            Shelf(name: "Featured", kicker: "MEMORY", card: Size2(width: 362, height: 260), page: 362 + spacing,
                  titles: ["Summer in Lisbon", "Weekend Hikes", "Ocean Days", "Night Lights"],
                  colors: ["#F28C38", "#3E8E5E", "#2F7FD8", "#5B4BC4"],
                  symbols: ["sun.max.fill", "mountain.2.fill", "water.waves", "moon.stars.fill"]),
            Shelf(name: "Memories", kicker: "", card: Size2(width: 150, height: 196), page: 0,
                  titles: ["Birthdays", "Pets", "Gardens", "Concerts", "Road Trips", "Snow Days"],
                  colors: ["#E0567A", "#E8A33D", "#3AA6A0", "#7A6FF0", "#D9644A", "#4F86C6"],
                  symbols: ["birthday.cake.fill", "pawprint.fill", "leaf.fill", "music.note", "car.fill", "snowflake"]),
            Shelf(name: "Shared Albums", kicker: "", card: Size2(width: 170, height: 150), page: 170 + spacing,
                  titles: ["Family", "Book Club", "Climbing", "Cooking", "Running", "Travel"],
                  colors: ["#8E6FD8", "#C9753D", "#4D8F6E", "#D4574E", "#3D7BF7", "#2E9AA8"],
                  symbols: ["house.fill", "book.fill", "figure.climbing", "fork.knife", "figure.run", "airplane"]),
        ]
    }

    public static func nestedScroll() -> NestedScroll {
        typealias Nested = NestedScroll
        let heading = Layer(name: "Heading", kind: .view, properties: [
            .layout: .text("Stack"), .spacing: .number(2), .paddingHorizontal: .number(20),
            .widthMode: .text("Grow"), .heightMode: .text("Auto"),
        ], children: [
            caption("Date", "TUESDAY, NOVEMBER 21", size: 13, weight: 600, color: ExampleStyle.secondary),
            caption("Title", "For You", size: 34, weight: 700),
        ])

        var carousels: [Layer] = []
        var cards: [Layer] = []
        var parts: [(title: LayerID, symbol: LayerID, heart: LayerID)] = []
        var sections: [Layer] = []
        for shelf in Nested.shelves {
            let big = shelf.card.width > 300
            let white = ColorValue(white: 1)
            let symbolSide = big ? 150.0 : 64.0
            let symbol = Layer(name: "Symbol", kind: .symbol, properties: [
                .position: .point(big ? Point2(x: shelf.card.width - symbolSide - 24, y: 28) : Point2(x: 18, y: 18)),
                .size: .size(Size2(width: symbolSide, height: symbolSide)),
                .symbol: .text(shelf.symbols[0]), .fill: .color(ColorValue(white: 1, alpha: big ? 0.35 : 0.9)),
            ])
            let title = caption("Card Title", shelf.titles[0],
                                at: Point2(x: big ? 20 : 16, y: shelf.card.height - (big ? 50 : 40)),
                                size: big ? 26 : 17, weight: 700, color: white)
            let heart = Layer(name: "Heart", kind: .symbol, properties: [
                .position: .point(Point2(x: shelf.card.width - (big ? 44 : 36), y: big ? 18 : 14)),
                .size: .size(Size2(width: big ? 26 : 22, height: big ? 26 : 22)),
                .symbol: .text("heart"), .fill: .color(white),
            ])
            var inside = [symbol, title, heart]
            if !shelf.kicker.isEmpty {
                inside.insert(caption("Kicker", shelf.kicker, at: Point2(x: 20, y: shelf.card.height - 72),
                                      size: 13, weight: 700, color: ColorValue(white: 1, alpha: 0.75)), at: 1)
            }
            let card = Layer(name: "\(shelf.name) Card", kind: .view, properties: [
                .size: .size(shelf.card), .fill: .color(ColorValue(hex: shelf.colors[0])!),
                .cornerRadius: .number(big ? 26 : 20), .clips: .bool(true),
            ], children: inside)
            var carousel = Layer.new(.scrollView, name: shelf.name)
            carousel.set(.axis, .text("Horizontal"))
            carousel.set(.size, .size(Size2(width: ExampleStyle.device.width, height: shelf.card.height)))
            carousel.set(.widthMode, .text("Grow"))
            carousel.set(.spacing, .number(Nested.spacing))
            carousel.set(.paddingHorizontal, .number(20))
            carousel.set(.paddingVertical, .number(0))
            if shelf.page > 0 { carousel.set(.pageSize, .number(shelf.page)) }
            carousel.children = [card]
            let section = Layer(name: "\(shelf.name) Section", kind: .view, properties: [
                .layout: .text("Stack"), .spacing: .number(12),
                .widthMode: .text("Grow"), .heightMode: .text("Auto"),
            ], children: [inset("\(shelf.name) Header", caption("\(shelf.name) Label", shelf.name, size: 22, weight: 700)), carousel])
            carousels.append(carousel)
            cards.append(card)
            parts.append((title.id, symbol.id, heart.id))
            sections.append(section)
        }

        var feed = Layer.new(.scrollView, name: "Feed")
        feed.set(.size, .size(ExampleStyle.device))
        feed.set(.spacing, .number(28))
        feed.set(.paddingTop, .number(ExampleStyle.top + 14))
        feed.set(.paddingBottom, .number(100))
        feed.children = [heading] + sections
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(ExampleStyle.paper),
        ], children: [feed, ExampleStyle.hint("Drag across a row, or down the page", symbol: "hand.draw.fill")])

        var b = Builder(screen: screen)
        let feedPatch = b.view(feed.id, at: Point2(x: 40, y: 60))
        var carouselPatches: [NodeID] = []
        for (index, shelf) in Nested.shelves.enumerated() {
            let card = cards[index].id
            let (title, symbol, heart) = parts[index]
            carouselPatches.append(b.view(carousels[index].id, at: Point2(x: 40, y: 240 + Double(index) * 180)))

            let titles = b.add("splitText", at: Point2(x: 40, y: 60), name: "\(shelf.name) Titles", inputs: [
                "text": .text(shelf.titles.joined(separator: ", ")),
            ])
            let eachTitle = b.add("loopOverArray", at: Point2(x: 300, y: 60), type: .text)
            let titleText = b.property(.text, of: title, at: Point2(x: 1080, y: 60))
            let symbols = b.add("splitText", at: Point2(x: 40, y: 240), name: "\(shelf.name) Symbols", inputs: [
                "text": .text(shelf.symbols.joined(separator: ", ")),
            ])
            let eachSymbol = b.add("loopOverArray", at: Point2(x: 300, y: 240), type: .text)
            let symbolName = b.property(.symbol, of: symbol, at: Point2(x: 1080, y: 240))
            let colors = b.add("splitText", at: Point2(x: 40, y: 600), name: "\(shelf.name) Colors", inputs: [
                "text": .text(shelf.colors.joined(separator: ", ")),
            ])
            let eachColor = b.add("loopOverArray", at: Point2(x: 300, y: 600), type: .color)
            let fill = b.property(.fill, of: card, at: Point2(x: 820, y: 600))
            let scale = b.property(.scale, of: card, at: Point2(x: 820, y: 600))

            let touch = b.interaction(on: card, at: Point2(x: 40, y: 420))
            let saved = b.add("switch", at: Point2(x: 300, y: 420), name: "Saved")
            let heartName = b.add("if", at: Point2(x: 560, y: 420), name: "Heart", type: .text, inputs: [
                "then": .text("heart.fill"), "else": .text("heart"),
            ])
            let heartSymbol = b.property(.symbol, of: heart, at: Point2(x: 1080, y: 420))
            let bump = b.add("impulse", at: Point2(x: 300, y: 780), name: "Bump", inputs: ["duration": .number(0.4)])
            let press = b.add("transition", at: Point2(x: 560, y: 780), name: "Press", type: .number, inputs: [
                "start": .number(1), "end": .number(0.95),
            ])

            b.connect(titles, "array", to: eachTitle, "array")
            b.connect(eachTitle, "value", to: titleText, "value")
            b.connect(symbols, "array", to: eachSymbol, "array")
            b.connect(eachSymbol, "value", to: symbolName, "value")
            b.connect(colors, "array", to: eachColor, "array")
            b.connect(eachColor, "value", to: fill, "value")
            b.connect(touch, "tap", to: saved, "flip")
            b.connect(saved, "on", to: heartName, "condition")
            b.connect(heartName, "value", to: heartSymbol, "value")
            b.connect(touch, "tap", to: bump, "trigger")
            b.connect(bump, "value", to: press, "progress")
            b.connect(press, "value", to: scale, "value")
        }
        return NestedScroll(
            document: b.document, feed: feed.id, carousels: carousels.map(\.id), cards: cards.map(\.id),
            hearts: parts.map(\.heart), carouselPatches: carouselPatches, feedPatch: feedPatch
        )
    }
}
