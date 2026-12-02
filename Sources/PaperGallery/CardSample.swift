import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct Card {
        public let document: Document
        public let card: LayerID
        public let dim: LayerID
        public let close: LayerID
        public let spring: NodeID
        public let expanded: NodeID

        public static let collapsedSize = Size2(width: 362, height: 350)
        public static let expandedSize = ExampleStyle.device
        public static let collapsedPosition = Point2(x: 20, y: 150)
        public static let expandedPosition = Point2.zero
    }

    /// Example A: a card that opens into a whole story and closes again. One tap flips a
    /// switch, a spring turns it into one progress value, and that value drives the card's
    /// place, size and corners, the dimming behind it and the close button, together.
    public static func card() -> Card {
        typealias S = ExampleStyle
        let header = Layer(name: "Header", kind: .view, properties: [
            .size: .size(Size2(width: S.device.width, height: 140)),
        ], children: S.header("Tuesday, November 21", "Discover"))
        let thumbnail = S.scene("Thumbnail", size: Size2(width: 72, height: 72), sky: S.sky,
                                hills: (ColorValue(hex: "#8FD0B0")!, S.sage), subject: "tram.fill", radius: 14)
        var thumb = thumbnail
        thumb.properties[.position] = .point(Point2(x: 12, y: 12))
        let row = Layer(name: "Row", kind: .view, properties: [
            .position: .point(Point2(x: 20, y: 520)), .size: .size(Size2(width: S.column, height: 96)),
            .fill: .color(S.surface), .cornerRadius: .number(22),
        ], children: [
            thumb,
            S.text("Next Title", "Lisbon by Tram", at: Point2(x: 100, y: 26), weight: 600),
            S.text("Next Detail", "Up next · 8 min read", at: Point2(x: 100, y: 50), size: 15, color: S.secondary),
        ])
        let dim = Layer(name: "Dim", kind: .view, properties: [
            .size: .size(S.device), .fill: .color(S.ink), .opacity: .number(0),
        ])
        // The card holds the whole story; while it is small it clips all but the top.
        var picture = S.scene("Picture", size: Size2(width: 440, height: 240), sky: ColorValue(hex: "#FFB27A")!,
                              hills: (ColorValue(hex: "#E0674A")!, ColorValue(hex: "#9E3B33")!),
                              sun: ColorValue(hex: "#FFF1C9")!, subject: "leaf.fill")
        picture.properties[.position] = .point(Point2(x: -20, y: 0))
        let body = """
        The maples turn first on the hills above the city. By the middle of November the \
        paths of the temples are red and gold, and the mornings are cold enough to see your breath.

        Go early. The light comes low through the trees, and for an hour the gardens belong \
        to the people who sweep them.
        """
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Card.collapsedPosition), .size: .size(Card.collapsedSize),
            .fill: .color(S.surface), .cornerRadius: .number(28), .clips: .bool(true),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(24), .shadowOffset: .point(Point2(x: 0, y: 12)),
        ], children: [
            picture,
            S.text("Place", "KYOTO, JAPAN", at: Point2(x: 20, y: 258), size: 13, weight: 600, color: S.coral),
            S.text("Headline", "Autumn in Kyoto", at: Point2(x: 20, y: 278), size: 26, weight: 700),
            S.text("Byline", "12 min read · Mika Ito", at: Point2(x: 20, y: 314), size: 15, color: S.secondary),
            S.text("Story", body, at: Point2(x: 20, y: 362), size: 17, color: ColorValue(hex: "#3A3940")!, width: S.column, height: 360),
        ])
        // Not pinned: it sits on the open card, whose size is fixed, so it counts from the
        // same corner the card does (pinned to the screen's edge, a wider screen would leave
        // it past the card, where no tap closes the story).
        let close = S.roundButton("Close", symbol: "xmark", at: Point2(x: S.device.width - 56, y: S.top + 10))
        var closed = close
        closed.properties[.opacity] = .number(0)
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: [header, row, S.hint("Tap the card to open it, and again to close it"), dim, card, closed])

        var b = Builder(screen: screen)
        let touch = b.interaction(on: card.id, at: Point2(x: 48, y: 96))
        let expanded = b.add("switch", at: Point2(x: 336, y: 96), name: "Open")
        let spring = b.add("spring", at: Point2(x: 624, y: 96), inputs: [
            "response": .number(0.5), "damping": .number(0.82),
        ])
        let position = b.add("transition", at: Point2(x: 912, y: 96), name: "Card Position", type: .point, inputs: [
            "start": .point(Card.collapsedPosition), "end": .point(Card.expandedPosition),
        ])
        let size = b.add("transition", at: Point2(x: 912, y: 264), name: "Card Size", type: .size, inputs: [
            "start": .size(Card.collapsedSize), "end": .size(Card.expandedSize),
        ])
        let corners = b.add("transition", at: Point2(x: 912, y: 432), name: "Corners", type: .number, inputs: [
            "start": .number(28), "end": .number(0),
        ])
        let dimming = b.add("transition", at: Point2(x: 912, y: 600), name: "Dimming", type: .number, inputs: [
            "start": .number(0), "end": .number(0.4),
        ])
        let cardPosition = b.property(.position, of: card.id, at: Point2(x: 1200, y: 96))
        let cardSize = b.property(.size, of: card.id, at: Point2(x: 1200, y: 96))
        let cardCorners = b.property(.cornerRadius, of: card.id, at: Point2(x: 1200, y: 96))
        let dimOpacity = b.property(.opacity, of: dim.id, at: Point2(x: 1200, y: 600))
        let closeOpacity = b.property(.opacity, of: close.id, at: Point2(x: 1200, y: 768))

        b.connect(touch, "tap", to: expanded, "flip")
        b.connect(expanded, "on", to: spring, "target")
        b.connect(spring, "value", to: position, "progress")
        b.connect(spring, "value", to: size, "progress")
        b.connect(spring, "value", to: corners, "progress")
        b.connect(spring, "value", to: dimming, "progress")
        b.connect(position, "value", to: cardPosition, "value")
        b.connect(size, "value", to: cardSize, "value")
        b.connect(corners, "value", to: cardCorners, "value")
        b.connect(dimming, "value", to: dimOpacity, "value")
        b.connect(spring, "value", to: closeOpacity, "value")

        b.note("Tap · Each tap flips Open on or off", around: [touch, expanded])
        b.note("Spring · Glides 0 to 1", around: [spring])
        b.note("Mapping · One value, four properties", around: [position, size, corners, dimming])

        // A design tool beside the Viewer, to tune how the card opens while it runs.
        b.tool("Card", [
            .init(PatchKind.springControl, "Opening Feel", at: Point2(x: 336, y: 432),
                  inputs: ["response": .number(0.5), "damping": .number(0.82)],
                  drives: [("response", spring, "response"), ("damping", spring, "damping")]),
            .init(PatchKind.slider, "Corners", at: Point2(x: 624, y: 432),
                  inputs: ["value": .number(28), "min": .number(0), "max": .number(60), "step": .number(1)],
                  drives: [("value", corners, "start")]),
            .init(PatchKind.slider, "Dimming", at: Point2(x: 624, y: 600),
                  inputs: ["value": .number(0.4), "min": .number(0), "max": .number(1), "step": .number(0.05)],
                  drives: [("value", dimming, "end")]),
        ])

        return Card(document: b.document, card: card.id, dim: dim.id, close: close.id, spring: spring, expanded: expanded)
    }
}
