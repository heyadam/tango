import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct ScreenFlow {
        public let document: Document
        public let inbox: LayerID
        public let message: LayerID
        public let compose: LayerID
        public let row: LayerID
        public let back: LayerID
        public let write: LayerID
        public let close: LayerID
    }

    /// Three screens and the ways between them: a row pushes a message in from the side,
    /// its back button goes back, and a button brings a sheet up from the bottom. Each way
    /// is a Tap cabled into a Navigate patch on the screen it shows.
    public static func screenFlow() -> ScreenFlow {
        typealias S = ExampleStyle
        func page(_ name: String, fill: ColorValue, _ children: [Layer]) -> Layer {
            var layer = Layer.newPage(name: name)
            layer.properties[.fill] = .color(fill)
            layer.children = children
            return layer
        }
        func navButton(_ name: String, _ title: String, symbol: String?, at point: Point2) -> Layer {
            var children: [Layer] = []
            if let symbol { children.append(S.symbol("Chevron", symbol, side: 18, color: S.accent, weight: 700)) }
            children.append(S.text("Title", title, size: 17, weight: 500, color: S.accent))
            return Layer(name: name, kind: .view, properties: [
                .position: .point(point), .size: .size(Size2(width: 100, height: 44)), .widthMode: .text("Auto"),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .spacing: .number(4),
                .paddingHorizontal: .number(8), .paddingVertical: .number(0),
            ], children: children)
        }
        var avatar = S.avatar(initials: "MI", color: S.coral, side: 48)
        avatar.properties[.position] = .point(Point2(x: 16, y: 18))
        let row = Layer(name: "Row", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 150)), .size: .size(Size2(width: S.column, height: 84)),
            .fill: .color(S.surface), .cornerRadius: .number(22),
            .shadowRadius: .number(10), .shadowColor: .color(S.shadow), .shadowOffset: .point(Point2(x: 0, y: 2)),
        ], children: [
            avatar,
            S.text("Sender", "Mika Ito", at: Point2(x: 78, y: 20), weight: 600),
            S.text("Preview", "Photos from Kyoto", at: Point2(x: 78, y: 44), size: 15, color: S.secondary),
            S.symbol("Chevron", "chevron.right", at: Point2(x: S.column - 30, y: 35), side: 13, color: S.tertiary, weight: 700),
        ])
        let write = S.button("Write", "New Message", at: Point2(x: (S.device.width - 200) / 2, y: 720), width: 200)
        let inbox = page("Inbox", fill: S.paper, S.header("1 unread", "Inbox") + [
            row, S.hint("Tap the message, or New Message", y: 660), write,
        ])
        let back = navButton("Back", "Inbox", symbol: "chevron.left", at: Point2(x: 8, y: S.top + 4))
        var big = S.avatar(initials: "MI", color: S.coral, side: 56)
        big.properties[.position] = .point(Point2(x: S.margin, y: 128))
        let message = page("Message", fill: S.surface, [
            back, big,
            S.text("From", "Mika Ito · 9:41", at: Point2(x: 92, y: 146), size: 15, color: S.secondary),
            S.text("Subject", "Photos from Kyoto", at: Point2(x: S.margin, y: 206), size: 28, weight: 700),
            S.text("Body", "The maples were just turning. I've put the best ones in a shared album — the temple at dawn is my favorite.\n\nSwipe from the left edge, or tap Inbox, to go back.",
                   at: Point2(x: S.margin, y: 256), color: ColorValue(hex: "#3A3940")!, width: S.column, height: 200),
        ])
        let close = navButton("Close", "Cancel", symbol: nil, at: Point2(x: 8, y: S.top + 4))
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
        let compose = page("Compose", fill: S.surface, [
            close,
            S.text("Title", "New Message", at: Point2(x: S.margin, y: 128), size: 28, weight: 700),
            line("To", "To:", y: 176), line("Subject", "Subject:", y: 224),
            S.text("Note", "This screen came up from the bottom, as a sheet does. Cancel sends it back down.",
                   at: Point2(x: S.margin, y: 296), color: S.secondary, width: S.column, height: 50),
        ])
        let screen = Layer(name: "Device", kind: .screen, properties: [
            .fill: .color(.black),
        ], children: [inbox, message, compose])

        var b = Builder(screen: screen)
        // Each screen's taps are with its views; the Navigate patches are beside the screens.
        let tapRow = b.attach(PatchKind.tap, to: row.id, at: Point2(x: 48, y: 96))
        let tapWrite = b.attach(PatchKind.tap, to: write.id, at: Point2(x: 48, y: 336))
        let tapBack = b.attach(PatchKind.tap, to: back.id, at: Point2(x: 48, y: 96))
        let tapClose = b.attach(PatchKind.tap, to: close.id, at: Point2(x: 48, y: 96))
        let goBack = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 96), name: "Back to Inbox")
        let dismiss = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 96), name: "Dismiss")
        let push = b.attach(PatchKind.navigate, to: message.id, at: Point2(x: 48, y: 96))
        let present = b.attach(PatchKind.navigate, to: compose.id, at: Point2(x: 48, y: 288), inputs: ["style": .text(Navigation.Style.modal.rawValue)])
        // Each level in two columns: what starts a flow, then the views it is about.
        b.view(inbox.id, at: Point2(x: 336, y: 96))
        b.view(message.id, at: Point2(x: 336, y: 240))
        b.view(compose.id, at: Point2(x: 336, y: 384))
        for views in [inbox.children, message.children, compose.children] {
            for (index, view) in views.enumerated() {
                b.view(view.id, at: Point2(x: 624, y: 96 + Double(index) * 228))
            }
        }
        b.connect(tapRow, "tapped", to: push, "go")
        b.connect(tapWrite, "tapped", to: present, "go")
        b.connect(tapBack, "tapped", to: goBack, "go")
        b.connect(tapClose, "tapped", to: dismiss, "go")
        return ScreenFlow(
            document: b.document, inbox: inbox.id, message: message.id, compose: compose.id,
            row: row.id, back: back.id, write: write.id, close: close.id
        )
    }
}
