import Foundation
import PaperModel
import PaperEngine

// Smaller prototypes that each show one reusable solution (spec 7.11): typing, swipe
// menus, pinching, hovering and a collapsing header. Built in code like the examples.

extension SampleDocuments {
    public struct SignIn {
        public let document: Document
        public let field: LayerID
        public let greeting: LayerID
        public let button: LayerID
        public let input: NodeID
    }

    /// Typing drives the interface: the greeting follows the name as it is typed, and the
    /// button wakes up once there is something to send.
    public static func signIn() -> SignIn {
        typealias S = ExampleStyle
        let badge = Layer(name: "Badge", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 112)), .size: .size(Size2(width: 64, height: 64)),
            .cornerRadius: .number(20), .fill: .color(S.accent),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], children: [S.symbol("Wave", "hand.wave.fill", side: 30, color: .white)])
        let title = S.text("Title", "What should\nwe call you?", at: Point2(x: S.margin, y: 200), size: 32, weight: 700,
                           width: S.column, height: 84)
        let subtitle = S.text("Subtitle", "We'll only use it to say hello.", at: Point2(x: S.margin, y: 292), color: S.secondary)
        let field = Layer(name: "Name", kind: .textField, properties: [
            .position: .point(Point2(x: S.margin, y: 344)), .size: .size(Size2(width: S.column, height: 56)),
            .placeholder: .text("Your name"), .fill: .color(S.surface), .cornerRadius: .number(16), .padding: .number(18),
            .strokeColor: .color(S.hairline), .strokeWidth: .number(1), .fontSize: .number(18),
        ])
        let greeting = S.text("Greeting", "Hello", at: Point2(x: S.margin, y: 432), size: 26, weight: 600, color: S.accent)
        var button = S.button("Continue", "Continue", at: Point2(x: S.margin, y: S.device.height - S.bottom - 70))
        button.properties[.opacity] = .number(0.35)
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: [badge, title, subtitle, field, greeting, S.hint(S.pointing(mac: "Click the field and type a name", touch: "Tap the field and type a name"), symbol: "keyboard", y: 704), button])

        var b = Builder(screen: screen)
        let input = b.attach("textInput", to: field.id, at: Point2(x: 48, y: 96))
        let join = b.add("joinText", at: Point2(x: 336, y: 96), name: "Greeting", inputs: ["a": .text("Hello, ")])
        let text = b.property(.text, of: greeting.id, at: Point2(x: 624, y: 96))
        let length = b.add("textLength", at: Point2(x: 336, y: 312))
        let dimmed = b.add("if", at: Point2(x: 624, y: 312), name: "Ready", type: .number, inputs: [
            "then": .number(0.35), "else": .number(1),
        ])
        let spring = b.add("spring", at: Point2(x: 912, y: 312), inputs: ["target": .number(0.35)])
        let opacity = b.property(.opacity, of: button.id, at: Point2(x: 1200, y: 312))
        b.connect(input, "text", to: join, "b")
        b.connect(join, "text", to: text, "value")
        b.connect(input, "text", to: length, "text")
        b.connect(length, "empty", to: dimmed, "condition")
        b.connect(dimmed, "value", to: spring, "target")
        b.connect(spring, "value", to: opacity, "value")
        b.note("Text · As it is typed", around: [input])
        b.note("Greet · Hello and the name", around: [join, text])
        b.note("Wake · Empty keeps the button dim", around: [length, dimmed, spring])
        return SignIn(document: b.document, field: field.id, greeting: greeting.id, button: button.id, input: input)
    }

    public struct SearchList {
        public let document: Document
        public let field: LayerID
        public let row: LayerID
        public let filter: NodeID
        public static let names = [
            "Ada Lovelace", "Alan Turing", "Barbara Liskov", "Grace Hopper", "Katherine Johnson",
            "Linus Torvalds", "Margaret Hamilton", "Tim Berners-Lee",
        ]
    }

    /// A search field that narrows a list as you type: the typed text filters an array, and
    /// one row is repeated for whatever is left.
    public static func searchList() -> SearchList {
        typealias S = ExampleStyle
        let field = Layer(name: "Search", kind: .textField, properties: [
            .position: .point(Point2(x: S.margin, y: 144)), .size: .size(Size2(width: S.column, height: 44)),
            .placeholder: .text("Search"), .fill: .color(ColorValue(hex: "#E8E5DE")!), .cornerRadius: .number(12),
            .padding: .number(40),
        ])
        let glass = S.symbol("Glass", "magnifyingglass", at: Point2(x: S.margin + 14, y: 157), side: 17, color: S.secondary, weight: 600)
        let name = Layer(name: "Name", kind: .text, properties: [
            .fontWeight: .number(600), .textColor: .color(S.ink), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
        ])
        let avatar = Layer(name: "Avatar", kind: .view, properties: [
            .size: .size(Size2(width: 36, height: 36)), .cornerRadius: .number(18), .fill: .color(ColorValue(hex: "#E4E7FD")!),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], children: [S.symbol("Person", "person.fill", side: 17, color: S.accent)])
        let row = Layer(name: "Row", kind: .view, properties: [
            .size: .size(Size2(width: S.column, height: 60)), .fill: .color(S.surface), .cornerRadius: .number(18),
            .widthMode: .text("Grow"), .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .spacing: .number(12), .paddingHorizontal: .number(12), .paddingVertical: .number(12), .paddingRight: .number(18),
        ], children: [avatar, name, S.symbol("Chevron", "chevron.right", side: 13, color: S.tertiary, weight: 700)])
        let list = Layer(name: "List", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 204)), .size: .size(Size2(width: S.column, height: 100)),
            .layout: .text("Stack"), .spacing: .number(8), .heightMode: .text("Auto"),
        ], children: [row])
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: S.header("8 people", "Contacts") + [field, glass, list, S.hint(S.pointing(mac: "Click Search and type, say, “ra”", touch: "Tap Search and type, say, “ra”"), symbol: "keyboard")])

        var b = Builder(screen: screen)
        let names = b.add("splitText", at: Point2(x: 48, y: 96), name: "Names", inputs: [
            "text": .text(SearchList.names.joined(separator: ", ")),
        ])
        let input = b.attach("textInput", to: field.id, at: Point2(x: 48, y: 312))
        let filter = b.add("filterArray", at: Point2(x: 336, y: 96))
        let each = b.add("loopOverArray", at: Point2(x: 624, y: 96), type: .text)
        let text = b.property(.text, of: name.id, at: Point2(x: 912, y: 96))
        // The loop has to reach the row itself for the whole row to repeat.
        let always = b.add("greaterEqual", at: Point2(x: 912, y: 264), name: "Every Row")
        let shown = b.property(.opacity, of: row.id, at: Point2(x: 1200, y: 264))
        b.connect(names, "array", to: filter, "array")
        b.connect(input, "text", to: filter, "search")
        b.connect(filter, "array", to: each, "array")
        b.connect(each, "value", to: text, "value")
        b.connect(each, "index", to: always, "a")
        b.connect(always, "result", to: shown, "value")
        b.note("Filter · Keep the names that match", around: [names, input, filter])
        b.note("Repeat · One row per match", around: [each, always])
        return SearchList(document: b.document, field: field.id, row: row.id, filter: filter)
    }

    public struct SwipeMenu {
        public let document: Document
        public let row: LayerID
        public let revealed: NodeID
        public static let restX: Double = 20
        public static let openX: Double = -76
    }

    /// A row that slides aside on a swipe to show an action behind it, and back again.
    public static func swipeMenu() -> SwipeMenu {
        typealias S = ExampleStyle
        let rowY = 150.0, height = 84.0
        func message(_ name: String, _ sender: String, _ preview: String, _ time: String, _ color: ColorValue, initials: String) -> [Layer] {
            [
                { var a = S.avatar(initials: initials, color: color, side: 44); a.properties[.position] = .point(Point2(x: 16, y: 20)); return a }(),
                S.text("Sender", sender, at: Point2(x: 74, y: 20), weight: 600),
                S.text("Preview", preview, at: Point2(x: 74, y: 44), size: 15, color: S.secondary),
                S.text("Time", time, at: Point2(x: S.column - 56, y: 22), size: 13, color: S.tertiary, width: 40, align: "Right"),
            ]
        }
        let action = Layer(name: "Delete", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: rowY)), .size: .size(Size2(width: S.column, height: height)),
            .fill: .color(ColorValue(hex: "#FF4D3D")!), .cornerRadius: .number(22),
        ], children: [
            S.symbol("Trash", "trash.fill", at: Point2(x: S.column - 58, y: 18), side: 24, color: .white),
            S.text("Label", "Delete", at: Point2(x: S.column - 78, y: 48), size: 13, weight: 600, color: .white, width: 64, align: "Center"),
        ])
        let row = Layer(name: "Row", kind: .view, properties: [
            .position: .point(Point2(x: SwipeMenu.restX, y: rowY)), .size: .size(Size2(width: S.column, height: height)),
            .fill: .color(S.surface), .cornerRadius: .number(22),
            .shadowRadius: .number(10), .shadowColor: .color(S.shadow), .shadowOffset: .point(Point2(x: 0, y: 2)),
        ], children: message("Row", "Mika Ito", "Photos from Kyoto", "9:41", S.coral, initials: "MI"))
        let others: [Layer] = [
            ("Sam Okafor", "Re: Friday's plan", "9:12", S.sky, "SO"), ("Lena Park", "The deck, with your notes", "8:55", S.sage, "LP"),
            ("Theo Grant", "Lunch?", "8:30", S.plum, "TG"),
        ].enumerated().map { index, m in
            Layer(name: "Message \(index + 2)", kind: .view, properties: [
                .position: .point(Point2(x: S.margin, y: rowY + Double(index + 1) * (height + 10))),
                .size: .size(Size2(width: S.column, height: height)), .fill: .color(S.surface), .cornerRadius: .number(22),
                .opacity: .number(0.55),
            ], children: message("Message", m.0, m.1, m.2, m.3, initials: m.4))
        }
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: S.header("4 unread", "Inbox") + others + [action, row, S.hint("Swipe the top message left, then right", symbol: "hand.draw.fill")])

        var b = Builder(screen: screen)
        let swipe = b.attach("swipe", to: row.id, at: Point2(x: 48, y: 96))
        let revealed = b.add("switch", at: Point2(x: 336, y: 96), name: "Revealed")
        let spring = b.add("spring", at: Point2(x: 624, y: 96), inputs: ["response": .number(0.35), "damping": .number(0.85)])
        let slide = b.add("transition", at: Point2(x: 912, y: 96), name: "Slide", type: .point, inputs: [
            "start": .point(Point2(x: SwipeMenu.restX, y: rowY)), "end": .point(Point2(x: SwipeMenu.openX, y: rowY)),
        ])
        let position = b.property(.position, of: row.id, at: Point2(x: 1200, y: 96))
        b.connect(swipe, "left", to: revealed, "turnOn")
        b.connect(swipe, "right", to: revealed, "turnOff")
        b.connect(revealed, "on", to: spring, "target")
        b.connect(spring, "value", to: slide, "progress")
        b.connect(slide, "value", to: position, "value")
        b.note("Swipe · Left opens, right closes", around: [swipe, revealed])
        b.note("Slide · The row springs aside", around: [spring, slide])
        return SwipeMenu(document: b.document, row: row.id, revealed: revealed)
    }

    public struct MorphingCard {
        public let document: Document
        public let feed: LayerID
        public let detail: LayerID
        public let card: LayerID
        public let bigCard: LayerID
        public let close: LayerID
    }

    /// A card that opens into its own screen: the card and its title have the same names
    /// on both screens, so the Morph style moves them from one place to the other while
    /// the rest crossfades. Close goes back the same way.
    public static func morphingCard() -> MorphingCard {
        typealias S = ExampleStyle
        let size = S.device
        func page(_ name: String, _ children: [Layer]) -> Layer {
            var layer = Layer.newPage(name: name)
            layer.properties[.fill] = .color(S.paper)
            layer.children = children
            return layer
        }
        func picture() -> Layer {
            var scene = S.scene("Picture", size: Size2(width: 442, height: 460), sky: S.night,
                                hills: (ColorValue(hex: "#24315E")!, ColorValue(hex: "#111830")!),
                                sun: ColorValue(hex: "#E9F4FF")!, subject: "sparkles")
            scene.properties[.position] = .point(Point2(x: -20, y: 0))
            return scene
        }
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 150)), .size: .size(Size2(width: S.column, height: 280)),
            .fill: .color(S.night), .cornerRadius: .number(28), .clips: .bool(true),
            .shadowRadius: .number(20), .shadowColor: .color(S.shadow), .shadowOffset: .point(Point2(x: 0, y: 10)),
        ], children: [picture()])
        let feed = page("Feed", [
            S.text("Date", "TONIGHT", at: Point2(x: S.margin, y: S.top + 14), size: 13, weight: 600, color: S.secondary),
            S.text("Heading", "Discover", at: Point2(x: S.margin, y: S.top + 34), size: 34, weight: 700),
            card,
            S.text("Title", "Northern Lights", at: Point2(x: S.margin, y: 446), size: 24, weight: 700),
            S.text("Teaser", "Where to see them this winter", at: Point2(x: S.margin, y: 480), size: 15, color: S.secondary),
            S.hint("Tap the card; Close goes back"),
        ])
        let bigCard = Layer(name: "Card", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: size.width, height: 440)),
            .fill: .color(S.night), .cornerRadius: .number(0), .clips: .bool(true),
        ], children: [picture()])
        let close = S.roundButton("Close", symbol: "xmark", at: Point2(x: size.width - 56, y: S.top + 10))
        let detail = page("Detail", [
            bigCard, close,
            S.text("Title", "Northern Lights", at: Point2(x: S.margin, y: 464), size: 34, weight: 700),
            S.text("Body", "The card grew into this screen. It is called Card on both screens, and so is the title, so the flow's Morph style moves each from its place on one to its place on the other while the rest fades.",
                   at: Point2(x: S.margin, y: 516), color: ColorValue(hex: "#3A3940")!, width: S.column, height: 160),
        ])
        let screen = Layer(name: "Device", kind: .screen, properties: [.fill: .color(.black)], children: [feed, detail])

        var b = Builder(screen: screen)
        let tapCard = b.attach(PatchKind.tap, to: card.id, at: Point2(x: 48, y: 96))
        let tapClose = b.attach(PatchKind.tap, to: close.id, at: Point2(x: 48, y: 96))
        let back = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 96), name: "Close")
        let open = b.attach(PatchKind.navigate, to: detail.id, at: Point2(x: 48, y: 96),
                            inputs: ["style": .text(Navigation.Style.morph.rawValue), "response": .number(0.5)])
        b.view(feed.id, at: Point2(x: 336, y: 96))
        b.view(detail.id, at: Point2(x: 336, y: 240))
        for views in [feed.children, detail.children] {
            for (index, view) in views.enumerated() {
                b.view(view.id, at: Point2(x: 624, y: 96 + Double(index) * 228))
            }
        }
        b.connect(tapCard, "tapped", to: open, "go")
        b.connect(tapClose, "tapped", to: back, "go")
        return MorphingCard(document: b.document, feed: feed.id, detail: detail.id, card: card.id, bigCard: bigCard.id, close: close.id)
    }

    public struct HoverButton {
        public let document: Document
        public let button: LayerID
        public let hover: NodeID
    }

    /// A button that lifts when a pointer rests on it, as on iPad or the web.
    public static func hoverButton() -> HoverButton {
        typealias S = ExampleStyle
        func feature(_ words: String) -> Layer {
            Layer(name: "Feature", kind: .view, properties: [
                .size: .size(Size2(width: 100, height: 24)), .widthMode: .text("Grow"),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .spacing: .number(10),
            ], children: [
                S.symbol("Check", "checkmark", side: 16, color: S.sage, weight: 700),
                S.text("Words", words, color: ColorValue(hex: "#3A3940")!),
            ])
        }
        let plan = Layer(name: "Plan", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 150)), .size: .size(Size2(width: S.column, height: 330)), .heightMode: .text("Auto"),
            .fill: .color(S.surface), .cornerRadius: .number(28),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(20), .shadowOffset: .point(Point2(x: 0, y: 8)),
            .layout: .text("Stack"), .spacing: .number(14), .paddingHorizontal: .number(24), .paddingVertical: .number(26),
        ], children: [
            S.text("Tier", "STUDIO", size: 13, weight: 700, color: S.accent),
            S.text("Price", "$12 a month", size: 34, weight: 700),
            S.text("Pitch", "Everything you need to share prototypes with your team.", size: 15, color: S.secondary,
                   width: S.column - 48, height: 40),
            feature("Unlimited prototypes"), feature("Shared libraries"), feature("Recordings with touches"),
        ])
        let buttonLabel = Layer(name: "Label", kind: .text, properties: [
            .size: .size(Size2(width: 240, height: 22)), .position: .point(Point2(x: 0, y: 19)),
            .text: .text("Start Free Trial"), .fontWeight: .number(600), .textColor: .color(.white),
            .textAlignment: .text("Center"),
        ])
        let button = Layer(name: "Button", kind: .view, properties: [
            .position: .point(Point2(x: (S.device.width - 240) / 2, y: 488)), .size: .size(Size2(width: 240, height: 60)),
            .fill: .color(S.accent), .cornerRadius: .number(30),
            .shadowColor: .color(S.accent.withAlpha(0.45)), .shadowOffset: .point(Point2(x: 0, y: 8)),
        ], children: [buttonLabel])
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .fill: .color(S.paper),
        ], children: S.header("Pricing", "Go Further") + [plan, button, S.hint(S.pointing(mac: "Point at the button without clicking", touch: "Point at the button with a pointer"), symbol: "cursorarrow")])

        var b = Builder(screen: screen)
        let hover = b.attach("hover", to: button.id, at: Point2(x: 48, y: 96))
        let spring = b.add("spring", at: Point2(x: 336, y: 96), inputs: ["response": .number(0.3), "damping": .number(0.65)])
        let grow = b.add("transition", at: Point2(x: 624, y: 96), name: "Lift", type: .number, inputs: [
            "start": .number(1), "end": .number(1.08),
        ])
        let glow = b.add("transition", at: Point2(x: 624, y: 264), name: "Glow", type: .number, inputs: [
            "start": .number(0), "end": .number(18),
        ])
        let scale = b.property(.scale, of: button.id, at: Point2(x: 912, y: 96))
        let shadow = b.property(.shadowRadius, of: button.id, at: Point2(x: 912, y: 96))
        b.connect(hover, "hovering", to: spring, "target")
        b.connect(spring, "value", to: grow, "progress")
        b.connect(spring, "value", to: glow, "progress")
        b.connect(grow, "value", to: scale, "value")
        b.connect(glow, "value", to: shadow, "value")
        b.note("Hover · On while the pointer rests", around: [hover, spring])
        b.note("Lift · Bigger, with a glow", around: [grow, glow])
        return HoverButton(document: b.document, button: button.id, hover: hover)
    }
}
