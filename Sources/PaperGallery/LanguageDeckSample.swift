import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct LanguageDeck {
        public let document: Document
        public let card: LayerID
        public let kanjiText: LayerID
        public let meaningText: LayerID
        public let answerGroup: LayerID
        public let gotItButton: LayerID
        public let progressBar: LayerID
        public let revealSpring: NodeID
    }

    /// Japanese vocabulary flashcard deck demonstrating reveal-on-intent and mastery
    /// feedback: tap the card to reveal pronunciation and meaning, then swipe or tap
    /// "Got it" to advance through the deck and fill the mastery bar.
    public static func languageDeck() -> LanguageDeck {
        typealias S = ExampleStyle
        let indigo = ColorValue(hex: "#313E9E")!
        let softIndigo = ColorValue(hex: "#EEF0FF")!

        // Top mastery progress header.
        let countText = S.text("Count", "Card 1 of 4", at: Point2(x: S.margin, y: 152), size: 13, weight: 600, color: S.secondary)
        let masteredText = S.text("Mastered", "0 mastered", at: Point2(x: S.device.width - S.margin - 120, y: 152),
                                  size: 13, weight: 700, color: S.sage, width: 120, align: "Right")
        let progressBar = Layer(name: "Mastery Fill", kind: .view, properties: [
            .position: .point(.zero), .size: .size(Size2(width: 24, height: 8)),
            .fill: .color(S.accent), .cornerRadius: .number(4),
        ])
        let track = Layer(name: "Mastery Track", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 176)), .size: .size(Size2(width: S.column, height: 8)),
            .fill: .color(S.hairline), .cornerRadius: .number(4), .clips: .bool(true),
        ], children: [progressBar])

        // Main study card: Kanji on top, revealed romaji + meaning + example below.
        let partTag = Layer(name: "Tag", kind: .view, properties: [
            .position: .point(Point2(x: (S.column - 88) / 2, y: 28)), .size: .size(Size2(width: 88, height: 26)),
            .fill: .color(softIndigo), .cornerRadius: .number(13),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], children: [S.text("Tag Words", "NOUN", size: 11, weight: 700, color: indigo)])

        let kanjiText = S.text("Kanji", "木漏れ日", at: Point2(x: 0, y: 92), size: 54, weight: 700,
                               color: S.ink, width: S.column, align: "Center")
        let promptText = S.text("Prompt", "Tap card to reveal meaning", at: Point2(x: 0, y: 178), size: 14, weight: 500,
                                color: S.tertiary, width: S.column, align: "Center")

        let romajiText = S.text("Romaji", "ko · mo · re · bi", at: Point2(x: 0, y: 12), size: 16, weight: 700,
                                color: indigo, width: S.column - 48, align: "Center")
        let meaningText = S.text("Meaning", "Sunlight filtering through leaves", at: Point2(x: 0, y: 42), size: 20, weight: 700,
                                 color: S.ink, width: S.column - 48, align: "Center")
        let exampleText = S.text("Example", "森の中で木漏れ日を見た — Saw sunlight through the trees.",
                                 at: Point2(x: 0, y: 84), size: 14, weight: 400, color: S.secondary,
                                 width: S.column - 48, height: 42, align: "Center")

        let answerGroup = Layer(name: "Answer", kind: .view, properties: [
            .position: .point(Point2(x: 24, y: 212)), .size: .size(Size2(width: S.column - 48, height: 140)),
            .fill: .color(ColorValue(hex: "#F8F7F4")!), .cornerRadius: .number(20), .opacity: .number(0),
        ], children: [romajiText, meaningText, exampleText])

        let card = Layer(name: "Flashcard", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 212)), .size: .size(Size2(width: S.column, height: 378)),
            .fill: .color(S.surface), .cornerRadius: .number(30),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(20), .shadowOffset: .point(Point2(x: 0, y: 8)),
        ], children: [partTag, kanjiText, promptText, answerGroup])

        // Bottom review actions: Again (left) and Got it (right).
        let againButton = Layer(name: "Again", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 622)), .size: .size(Size2(width: 173, height: 54)),
            .fill: .color(S.surface), .cornerRadius: .number(27),
            .strokeColor: .color(S.hairline), .strokeWidth: .number(1.5),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(8),
        ], children: [
            S.symbol("Glyph", "arrow.counterclockwise", side: 16, color: S.secondary, weight: 700),
            S.text("Label", "Again", size: 16, weight: 600, color: S.ink),
        ])

        let gotItButton = Layer(name: "Got It", kind: .view, properties: [
            .position: .point(Point2(x: S.margin + 189, y: 622)), .size: .size(Size2(width: 173, height: 54)),
            .fill: .color(S.accent), .cornerRadius: .number(27),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(12), .shadowOffset: .point(Point2(x: 0, y: 4)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(8),
        ], children: [
            S.symbol("Glyph", "checkmark", side: 16, color: .white, weight: 700),
            S.text("Label", "Got it", size: 16, weight: 600, color: .white),
        ])

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: S.header("Japanese · N3", "Daily Deck") + [
                               countText, masteredText, track, card, againButton, gotItButton,
                               S.hint("Tap to reveal, swipe for next", y: 742),
                           ])

        var b = Builder(screen: screen)

        let tapCard = b.attach(PatchKind.tap, to: card.id, at: Point2(x: 48, y: 96))
        let swipeCard = b.attach(PatchKind.swipe, to: card.id, at: Point2(x: 48, y: 264))
        let tapAgain = b.attach(PatchKind.tap, to: againButton.id, at: Point2(x: 48, y: 504))
        let tapGotIt = b.attach(PatchKind.tap, to: gotItButton.id, at: Point2(x: 48, y: 648))

        let deck = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 96)), name: "Deck State",
            script: """
            // Manages card reveal, deck progression across 4 Japanese terms, and mastery score.
            inputs = { flip: pulse(), next: pulse(), again: pulse(), swipeRight: pulse(), swipeLeft: pulse() };
            outputs = { revealed: false, kanji: "", romaji: "", meaning: "", example: "", tag: "", count: "", mastered: "", progress: 0.08 };

            const cards = [
              { k: "木漏れ日", r: "ko · mo · re · bi", m: "Sunlight filtering through leaves", e: "森の中で木漏れ日を見た — Sunlight danced through the canopy.", t: "NOUN" },
              { k: "侘寂", r: "wa · bi · sa · bi", m: "Beauty in imperfection", e: "古い茶碗に侘寂を感じる — Quiet beauty in an aged tea bowl.", t: "AESTHETIC" },
              { k: "改善", r: "ka · i · ze · n", m: "Continuous improvement", e: "毎日の小さな改善が大事 — Small daily refinements compound.", t: "NOUN" },
              { k: "森林浴", r: "shin · rin · yo · ku", m: "Forest bathing", e: "週末は山で森林浴をする — Recharging among the cedars.", t: "NOUN" }
            ];
            let index = 0, revealed = false, score = 0;

            function evaluate(inputs, outputs) {
              if (inputs.flip) { revealed = !revealed; }
              if (inputs.next || inputs.swipeRight) {
                score = Math.min(cards.length, score + 1);
                index = (index + 1) % cards.length;
                revealed = false;
              } else if (inputs.again || inputs.swipeLeft) {
                index = (index + 1) % cards.length;
                revealed = false;
              }
              const c = cards[index];
              outputs.revealed = revealed;
              outputs.kanji = c.k;
              outputs.romaji = c.r;
              outputs.meaning = c.m;
              outputs.example = c.e;
              outputs.tag = c.t;
              outputs.count = "Card " + (index + 1) + " of " + cards.length;
              outputs.mastered = score + " mastered";
              outputs.progress = Math.max(0.08, score / cards.length);
            }
            """
        ))

        let revealSpring = b.add("spring", at: Point2(x: 624, y: 96), name: "Reveal", inputs: [
            "response": .number(0.35), "damping": .number(0.75),
        ])
        let answerY = b.add("transition", at: Point2(x: 912, y: 96), name: "Answer Lift", type: .number, inputs: [
            "start": .number(232), "end": .number(212),
        ])
        let promptOpacity = b.add("transition", at: Point2(x: 912, y: 288), name: "Prompt Fade", type: .number, inputs: [
            "start": .number(1), "end": .number(0),
        ])
        let progressSpring = b.add("spring", at: Point2(x: 624, y: 384), name: "Mastery", inputs: [
            "target": .number(0.08), "response": .number(0.45), "damping": .number(0.82),
        ])
        let barWidth = b.add("transition", at: Point2(x: 912, y: 480), name: "Bar Width", type: .number, inputs: [
            "start": .number(0), "end": .number(S.column),
        ])

        let answerView = b.view(answerGroup.id, at: Point2(x: 1200, y: 96))
        let promptView = b.view(promptText.id, at: Point2(x: 1200, y: 288))
        let barView = b.view(progressBar.id, at: Point2(x: 1200, y: 456))
        let kanjiOut = b.property(.text, of: kanjiText.id, at: Point2(x: 1200, y: 624))
        let romajiOut = b.property(.text, of: romajiText.id, at: Point2(x: 1200, y: 768))
        let meaningOut = b.property(.text, of: meaningText.id, at: Point2(x: 1200, y: 912))
        let exampleOut = b.property(.text, of: exampleText.id, at: Point2(x: 1200, y: 1056))
        let tagOut = b.property(.text, of: partTag.children[0].id, at: Point2(x: 1200, y: 1200))
        let countOut = b.property(.text, of: countText.id, at: Point2(x: 1200, y: 1344))
        let masteredOut = b.property(.text, of: masteredText.id, at: Point2(x: 1200, y: 1488))

        b.connect(tapCard, "tapped", to: deck, "flip")
        b.connect(tapGotIt, "tapped", to: deck, "next")
        b.connect(tapAgain, "tapped", to: deck, "again")
        b.connect(swipeCard, "right", to: deck, "swipeRight")
        b.connect(swipeCard, "left", to: deck, "swipeLeft")

        b.connect(deck, "revealed", to: revealSpring, "target")
        b.connect(revealSpring, "value", to: answerView, "opacity")
        b.connect(revealSpring, "value", to: answerY, "progress")
        b.connect(answerY, "value", to: answerView, "y")
        b.connect(revealSpring, "value", to: promptOpacity, "progress")
        b.connect(promptOpacity, "value", to: promptView, "opacity")

        b.connect(deck, "progress", to: progressSpring, "target")
        b.connect(progressSpring, "value", to: barWidth, "progress")
        b.connect(barWidth, "value", to: barView, "width")

        b.connect(deck, "kanji", to: kanjiOut, "value")
        b.connect(deck, "romaji", to: romajiOut, "value")
        b.connect(deck, "meaning", to: meaningOut, "value")
        b.connect(deck, "example", to: exampleOut, "value")
        b.connect(deck, "tag", to: tagOut, "value")
        b.connect(deck, "count", to: countOut, "value")
        b.connect(deck, "mastered", to: masteredOut, "value")

        b.note("Study · Tap reveals meaning, swipe advances deck", around: [tapCard, swipeCard, tapAgain, tapGotIt, deck])
        b.note("Motion · Springs lift the answer and fill mastery", around: [revealSpring, answerY, promptOpacity, progressSpring, barWidth])

        return LanguageDeck(
            document: b.document, card: card.id, kanjiText: kanjiText.id, meaningText: meaningText.id,
            answerGroup: answerGroup.id, gotItButton: gotItButton.id, progressBar: progressBar.id,
            revealSpring: revealSpring
        )
    }
}
