import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct HoldToSend {
        public let document: Document
        public let holdButton: LayerID
        public let fillBar: LayerID
        public let buttonLabel: LayerID
        public let resetButton: LayerID
        public let confirmed: NodeID
        public let chargeSpring: NodeID
    }

    /// Peer-to-peer payment transfer demonstrating intentional friction for irreversible
    /// actions: pressing and holding smoothly fills the button bar; releasing early cancels
    /// safely; holding for 0.7s confirms the transfer with an emerald receipt and reset.
    public static func holdToSend() -> HoldToSend {
        typealias S = ExampleStyle
        let w = S.device.width
        let confirmGreen = ColorValue(hex: "#10B981")!
        let darkButton = ColorValue(hex: "#181B29")!

        // Recipient & transfer summary card.
        var avatar = S.avatar("Recipient Avatar", initials: "MC", color: S.coral, side: 56)
        avatar.properties[.position] = .point(Point2(x: (S.column - 56) / 2, y: 28))

        let statusLine = S.text("Status", "READY TO SEND", at: Point2(x: 0, y: 100), size: 11, weight: 700,
                                color: S.tertiary, width: S.column, align: "Center")
        let recipient = S.text("Recipient", "Maya Chen", at: Point2(x: 0, y: 120), size: 22, weight: 700,
                               color: S.ink, width: S.column, align: "Center")
        let handle = S.text("Handle", "@mayachen · Dinner at Nopa", at: Point2(x: 0, y: 150), size: 14,
                            color: S.secondary, width: S.column, align: "Center")
        var amount = S.text("Amount", "$64.00", at: Point2(x: 0, y: 194), size: 54, weight: 800,
                            color: S.ink, width: S.column, align: "Center")
        amount.properties[.fontFamily] = .text("SF Pro Rounded")

        let receiptNote = S.text("Receipt", "Instant transfer · No fee", at: Point2(x: 0, y: 274), size: 13, weight: 500,
                                 color: S.secondary, width: S.column, align: "Center")

        let card = Layer(name: "Transfer Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 162)), .size: .size(Size2(width: S.column, height: 320)),
            .fill: .color(S.surface), .cornerRadius: .number(30),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(20), .shadowOffset: .point(Point2(x: 0, y: 8)),
        ], children: [avatar, statusLine, recipient, handle, amount, receiptNote])

        // Hold-to-confirm button with inner progress fill bar and centered icon + label stack.
        let fillBar = Layer(name: "Charge Fill", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: 0, height: 64)),
            .fill: .color(S.accent),
        ])
        let buttonGlyph = S.symbol("Glyph", "lock.fill", side: 18, color: .white)
        let buttonLabel = S.text("Label", "Hold to Send $64", size: 17, weight: 700, color: .white)
        let buttonContent = Layer(name: "Button Content", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: S.column, height: 64)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(10),
        ], children: [buttonGlyph, buttonLabel])

        let holdButton = Layer(name: "Hold Button", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 526)), .size: .size(Size2(width: S.column, height: 64)),
            .fill: .color(darkButton), .cornerRadius: .number(32), .clips: .bool(true),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(16), .shadowOffset: .point(Point2(x: 0, y: 8)),
        ], children: [fillBar, buttonContent])

        let resetButton = Layer(name: "Reset", kind: .view, properties: [
            .position: .point(Point2(x: (w - 140) / 2, y: 616)), .size: .size(Size2(width: 140, height: 40)),
            .fill: .color(S.surface), .cornerRadius: .number(20), .opacity: .number(0),
            .strokeColor: .color(S.hairline), .strokeWidth: .number(1),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], children: [S.text("Label", "Send Again", size: 14, weight: 600, color: S.ink)])

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: S.header("Transfer", "Hold to Send") + [
                               card, holdButton, resetButton,
                               S.hint("Press and hold to send", y: 742),
                           ])

        var b = Builder(screen: screen)

        // Row 1: Interaction charges the bar while held; Long Press (0.7s) commits the transfer.
        let touch = b.interaction(on: holdButton.id, at: Point2(x: 48, y: 96))
        let hold = b.attach(PatchKind.longPress, to: holdButton.id, at: Point2(x: 48, y: 360), inputs: [
            "duration": .number(0.7),
        ])
        let tapReset = b.attach(PatchKind.tap, to: resetButton.id, at: Point2(x: 48, y: 552))

        let confirmed = b.add("switch", at: Point2(x: 336, y: 360), name: "Confirmed")
        let shouldFill = b.add("or", at: Point2(x: 336, y: 96), name: "Holding or Sent")
        let chargeSpring = b.add("easing", at: Point2(x: 624, y: 96), name: "Charge Bar", inputs: [
            "duration": .number(0.7), "curve": .text("Ease Out"),
        ])
        let chargeWidth = b.add("transition", at: Point2(x: 912, y: 96), name: "Fill Width", type: .number, inputs: [
            "start": .number(0), "end": .number(S.column),
        ])
        let pressSpring = b.add("spring", at: Point2(x: 624, y: 312), name: "Press Scale", inputs: [
            "response": .number(0.25), "damping": .number(0.72),
        ])
        let buttonScale = b.add("transition", at: Point2(x: 912, y: 312), name: "Scale", type: .number, inputs: [
            "start": .number(1), "end": .number(0.96),
        ])

        let sentSpring = b.add("spring", at: Point2(x: 624, y: 576), name: "Sent State", inputs: [
            "response": .number(0.35), "damping": .number(0.75),
        ])
        let fillColor = b.add("transition", at: Point2(x: 912, y: 576), name: "Bar Color", type: .color, inputs: [
            "start": .color(S.accent), "end": .color(confirmGreen),
        ])
        let labelText = b.add("if", at: Point2(x: 912, y: 744), name: "Button Copy", type: .text, inputs: [
            "then": .text("Sent $64.00"), "else": .text("Hold to Send $64"),
        ])
        let statusCopy = b.add("if", at: Point2(x: 912, y: 912), name: "Status Copy", type: .text, inputs: [
            "then": .text("TRANSFER COMPLETE"), "else": .text("READY TO SEND"),
        ])
        let glyphName = b.add("if", at: Point2(x: 912, y: 1080), name: "Glyph", type: .text, inputs: [
            "then": .text("checkmark.circle.fill"), "else": .text("lock.fill"),
        ])

        let holdView = b.view(holdButton.id, at: Point2(x: 1200, y: 96))
        let fillView = b.view(fillBar.id, at: Point2(x: 1200, y: 288))
        let resetView = b.view(resetButton.id, at: Point2(x: 1200, y: 480))
        let labelOut = b.property(.text, of: buttonLabel.id, at: Point2(x: 1200, y: 672))
        let statusOut = b.property(.text, of: statusLine.id, at: Point2(x: 1200, y: 816))
        let glyphOut = b.property(.symbol, of: buttonGlyph.id, at: Point2(x: 1200, y: 960))

        b.connect(hold, "began", to: confirmed, "turnOn")
        b.connect(tapReset, "tapped", to: confirmed, "turnOff")

        b.connect(touch, "down", to: shouldFill, "a")
        b.connect(confirmed, "on", to: shouldFill, "b")
        b.connect(shouldFill, "result", to: chargeSpring, "target")
        b.connect(chargeSpring, "value", to: chargeWidth, "progress")
        b.connect(chargeWidth, "value", to: fillView, "width")

        b.connect(touch, "down", to: pressSpring, "target")
        b.connect(pressSpring, "value", to: buttonScale, "progress")
        b.connect(buttonScale, "value", to: holdView, "scale")

        b.connect(confirmed, "on", to: sentSpring, "target")
        b.connect(sentSpring, "value", to: fillColor, "progress")
        b.connect(fillColor, "value", to: fillView, "fill")
        b.connect(sentSpring, "value", to: resetView, "opacity")
        b.connect(confirmed, "on", to: labelText, "condition")
        b.connect(confirmed, "on", to: statusCopy, "condition")
        b.connect(confirmed, "on", to: glyphName, "condition")
        b.connect(labelText, "value", to: labelOut, "value")
        b.connect(statusCopy, "value", to: statusOut, "value")
        b.connect(glyphName, "value", to: glyphOut, "value")

        b.note("Hold · Pressing fills the bar, letting go cancels", around: [touch, shouldFill, chargeSpring, chargeWidth, pressSpring, buttonScale])
        b.note("Confirm · Holding 0.7s commits the payment", around: [hold, tapReset, confirmed, sentSpring, fillColor, labelText, statusCopy, glyphName])

        return HoldToSend(
            document: b.document, holdButton: holdButton.id, fillBar: fillBar.id,
            buttonLabel: buttonLabel.id, resetButton: resetButton.id,
            confirmed: confirmed, chargeSpring: chargeSpring
        )
    }
}
