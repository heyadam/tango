import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct ScreenFlow {
        public let document: Document
        public let inbox: LayerID
        public let message: LayerID
        public let story: LayerID
        public let compose: LayerID
        public let row: LayerID
        public let card: LayerID
        public let bigCard: LayerID
        public let write: LayerID
        public let messageBar: LayerID
        public let storyBar: LayerID
        public let composeBar: LayerID
    }

    /// Four screens and the three flows between them: a row pushes a message in from the side,
    /// a card morphs into a full story (views named the same move between screens), and a
    /// button brings a sheet up from the bottom. Each screen returns through the shelf
    /// Navigation Bar.
    public static func screenFlow() -> ScreenFlow {
        typealias S = ExampleStyle
        typealias Library = ComponentLibrary
        let size = S.device
        func page(_ name: String, fill: ColorValue, _ children: [Layer]) -> Layer {
            var layer = Layer.newPage(name: name)
            layer.properties[.fill] = .color(fill)
            layer.children = children
            return layer
        }
        func picture() -> Layer {
            var scene = S.scene("Picture", size: Size2(width: 442, height: 420), sky: S.night,
                                hills: (ColorValue(hex: "#24315E")!, ColorValue(hex: "#111830")!),
                                sun: ColorValue(hex: "#E9F4FF")!, subject: "sparkles")
            scene.properties[.position] = .point(Point2(x: -20, y: 0))
            return scene
        }

        // Inbox: Push row, Morph card, and Modal button.
        var avatar = S.avatar(initials: "MI", color: S.coral, side: 48)
        avatar.properties[.position] = .point(Point2(x: 16, y: 18))
        let row = Layer(name: "Row", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 148)), .size: .size(Size2(width: S.column, height: 84)),
            .fill: .color(S.surface), .cornerRadius: .number(22),
            .shadowRadius: .number(10), .shadowColor: .color(S.shadow), .shadowOffset: .point(Point2(x: 0, y: 2)),
        ], children: [
            avatar,
            S.text("Sender", "Mika Ito", at: Point2(x: 78, y: 20), weight: 600),
            S.text("Preview", "Photos from Kyoto · Push", at: Point2(x: 78, y: 44), size: 15, color: S.secondary),
            S.symbol("Chevron", "chevron.right", at: Point2(x: S.column - 30, y: 35), side: 13, color: S.tertiary, weight: 700),
        ])
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 252)), .size: .size(Size2(width: S.column, height: 256)),
            .fill: .color(S.night), .cornerRadius: .number(28), .clips: .bool(true),
            .shadowRadius: .number(20), .shadowColor: .color(S.shadow), .shadowOffset: .point(Point2(x: 0, y: 10)),
        ], children: [picture()])
        let inbox = page("Inbox", fill: S.paper, S.header("Three transitions", "Flows") + [
            row, card,
            S.text("Title", "Northern Lights", at: Point2(x: S.margin, y: 524), size: 24, weight: 700),
            S.text("Teaser", "Morphs into its own screen", at: Point2(x: S.margin, y: 556), size: 15, color: S.secondary),
            S.hint(S.pointing(mac: "Click the row, the card, or New Message", touch: "Tap the row, the card, or New Message"), y: 660),
        ])

        // Message: pushed in from the side.
        var big = S.avatar(initials: "MI", color: S.coral, side: 56)
        big.properties[.position] = .point(Point2(x: S.margin, y: 132))
        let message = page("Message", fill: S.surface, [
            big,
            S.text("From", "Mika Ito · 9:41", at: Point2(x: 92, y: 150), size: 15, color: S.secondary),
            S.text("Subject", "Photos from Kyoto", at: Point2(x: S.margin, y: 210), size: 28, weight: 700),
            S.text("Body", "The maples were just turning. I've put the best ones in a shared album — the temple at dawn is my favorite.\n\nSwipe from the left edge, or tap Back, to return.",
                   at: Point2(x: S.margin, y: 260), color: ColorValue(hex: "#3A3940")!, width: S.column, height: 200),
        ])

        // Story: morphed from the card (Card and Title share their names with Inbox).
        let bigCard = Layer(name: "Card", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: size.width, height: 420)),
            .fill: .color(S.night), .cornerRadius: .number(0), .clips: .bool(true),
        ], children: [picture()])
        let story = page("Story", fill: S.paper, [
            bigCard,
            S.text("Title", "Northern Lights", at: Point2(x: S.margin, y: 444), size: 34, weight: 700),
            S.text("Body", "The card grew into this screen. Both screens call it Card and call this heading Title, so Morph moves each from one place to the other while the rest fades.",
                   at: Point2(x: S.margin, y: 496), color: ColorValue(hex: "#3A3940")!, width: S.column, height: 160),
        ])

        // Compose: modal sheet from the bottom.
        func line(_ name: String, _ label: String, y: Double) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: S.margin, y: y)), .size: .size(Size2(width: S.column, height: 48)),
                .strokeColor: .color(S.hairline), .strokeWidth: .number(0),
            ], children: [
                S.text("Label", label, at: Point2(x: 0, y: 14), color: S.secondary),
                Layer(name: "Rule", kind: .view, properties: [
                    .position: .point(Point2(x: 0, y: 47)), .size: .size(Size2(width: S.column, height: 1)), .fill: .color(S.hairline),
                ]),
            ])
        }
        let compose = page("Compose", fill: S.surface, [])

        let screen = Layer(name: "Device", kind: .screen, properties: [
            .fill: .color(.black),
        ], children: [inbox, message, story, compose])

        var b = Builder(screen: screen)
        // Shelf button on Inbox, and shelf Navigation Bar on each destination screen.
        // Centered near the bottom of the screen, its bottom edge where it always was.
        let button = Library.iOS("Button")
        let lift = size.height - 720 - button.root.value(.size).sizeValue.height
        let write = b.place(button, name: "Write", in: inbox.id, at: Point2(x: 0, y: -lift), width: 200, inputs: [
            "Title": .text("New Message"), "Tint": .color(S.accent), "Corner Radius": .number(25),
        ], properties: [.anchor: .point(S.Pin.bottom)], patchAt: Point2(x: 48, y: 576))
        let messageBar = b.place(Library.iOS("Navigation Bar"), name: "Message Bar", in: message.id, at: Point2(x: 0, y: S.top), width: size.width, inputs: [
            "Title": .text("Message"), "Shows Back": .bool(true),
        ], patchAt: Point2(x: 48, y: 96))
        let storyBar = b.place(Library.iOS("Navigation Bar"), name: "Story Bar", in: story.id, at: Point2(x: 0, y: S.top), width: size.width, inputs: [
            "Title": .text(""), "Shows Back": .bool(true), "Dark": .bool(true),
        ], patchAt: Point2(x: 48, y: 96))
        let composeBar = b.place(Library.iOS("Navigation Bar"), name: "Compose Bar", in: compose.id, at: Point2(x: 0, y: S.top), width: size.width, inputs: [
            "Title": .text("New Message"), "Shows Back": .bool(false), "Action": .text("Cancel"),
        ], patchAt: Point2(x: 48, y: 96))
        for child in [
            S.text("Heading", "New Message", at: Point2(x: S.margin, y: 132), size: 28, weight: 700),
            line("To", "To:", y: 180), line("Subject", "Subject:", y: 228),
            S.text("Note", "This screen came up from the bottom, as a sheet does. Cancel sends it back down.",
                   at: Point2(x: S.margin, y: 300), color: S.secondary, width: S.column, height: 50),
        ] {
            b.document.screen.insert(child, into: compose.id)
        }

        // Triggers on Inbox, Navigate Back on each destination, and Navigate patches at Device level.
        let tapRow = b.attach(PatchKind.tap, to: row.id, at: Point2(x: 48, y: 96))
        let tapCard = b.attach(PatchKind.tap, to: card.id, at: Point2(x: 48, y: 336))
        let goBack = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 96), name: "Back to Flows")
        let closeStory = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 96), name: "Close Story")
        let dismiss = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 96), name: "Dismiss")
        let push = b.attach(PatchKind.navigate, to: message.id, at: Point2(x: 48, y: 96), inputs: [
            "style": .text(Navigation.Style.push.rawValue),
        ])
        let morph = b.attach(PatchKind.navigate, to: story.id, at: Point2(x: 48, y: 336), inputs: [
            "style": .text(Navigation.Style.morph.rawValue), "response": .number(0.5),
        ])
        let present = b.attach(PatchKind.navigate, to: compose.id, at: Point2(x: 48, y: 576), inputs: [
            "style": .text(Navigation.Style.modal.rawValue),
        ])

        b.view(inbox.id, at: Point2(x: 336, y: 96))
        b.view(message.id, at: Point2(x: 336, y: 240))
        b.view(story.id, at: Point2(x: 336, y: 384))
        b.view(compose.id, at: Point2(x: 336, y: 528))

        b.connect(tapRow, "tapped", to: push, "go")
        b.connect(tapCard, "tapped", to: morph, "go")
        b.wire(write.node!, "Tap", to: present, "go")
        b.wire(messageBar.node!, "Back", to: goBack, "go")
        b.wire(storyBar.node!, "Back", to: closeStory, "go")
        b.wire(composeBar.node!, "Action", to: dismiss, "go")

        b.note("Flows · Push, Morph and Modal", around: [push, morph, present])
        var document = b.document
        let measure = PatchRegistry.standard.with(components: document.components).height
        func screenNote(_ text: String, in home: LayerID, around ids: [NodeID]) {
            let nodes = ids.compactMap { document.graph.node($0) }
            guard !nodes.isEmpty else { return }
            let left = nodes.map(\.position.x).min()!, top = nodes.map(\.position.y).min()!
            let right = nodes.map { $0.position.x + PatchGrid.nodeWidth }.max()!
            let bottom = nodes.map { $0.position.y + measure($0) }.max()!
            var comment = GraphComment(
                text: text, origin: Point2(x: left - 24, y: top - 48),
                size: Size2(width: right - left + 48, height: bottom - top + 72)
            )
            comment.home = home
            document.graph.comments.append(comment)
        }
        screenNote("Triggers · Row, Card and Button", in: inbox.id, around: [tapRow, tapCard])
        screenNote("Back · Navigation Bar returns", in: message.id, around: [goBack])
        screenNote("Back · Morphs back to Flows", in: story.id, around: [closeStory])
        screenNote("Dismiss · Cancel closes the sheet", in: compose.id, around: [dismiss])

        return ScreenFlow(
            document: document, inbox: inbox.id, message: message.id, story: story.id, compose: compose.id,
            row: row.id, card: card.id, bigCard: bigCard.id, write: write.layer,
            messageBar: messageBar.layer, storyBar: storyBar.layer, composeBar: composeBar.layer
        )
    }
}
