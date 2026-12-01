import Foundation
import PaperModel
import PaperEngine

// A showcase for structured generation with Apple's on-device model (Generate Object):
// pick ingredients or type what you have, tap Send, and a recipe card fills in live as
// the model streams its title, cook time, difficulty, five ingredients and three steps.
// No key, no network, no microphone — runs whole on both the Mac and the iPhone player.

extension SampleDocuments {
    public struct Recipe {
        public let document: Document
        public let pantry: LayerID
        public let send: LayerID
        public let chips: [LayerID]
        public let card: LayerID
        public let emptyState: LayerID
        public let thinkingState: LayerID
        public let recipeContent: LayerID
        public let errorState: LayerID
        public let errorBody: LayerID
        public let recipeTitle: LayerID
        public let minutesPill: LayerID
        public let minutesText: LayerID
        public let difficultyPill: LayerID
        public let difficultyText: LayerID
        public let ingredientRow: LayerID
        public let ingredientText: LayerID
        public let stepRow: LayerID
        public let stepNumber: LayerID
        public let stepText: LayerID
        public let glow: LayerID
        public let generate: NodeID
        public let thinking: NodeID

        public static let instructions = "You are a helpful home cook. Suggest one quick, delicious recipe using the given ingredients. Keep each ingredient under 6 words and each step to one short sentence."
        public static let fields = """
        title: text
        minutes: whole
        difficulty: easy | medium | hard
        ingredients: list of 5 text
        steps: list of 3 text
        """
        public static let suggestions: [(label: String, prompt: String)] = [
            ("Eggs & feta", "Eggs, spinach, feta, olive oil"),
            ("Lemon pasta", "Pasta, lemon, garlic, parmesan"),
            ("Salmon bowl", "Salmon, rice, avocado, soy sauce"),
        ]
        public static let inputY = 148.0
        public static let chipsY = 200.0
        public static let cardY = 250.0
        public static let cardHeight = 528.0
    }

    /// Structured generation on the device: `aiObject` streams JSON into `jsonValue`
    /// patches and two `loopOverArray` lists, while `loading` drives an Apple Intelligence
    /// glow around the recipe card and `error` shows a readable fallback when no model is on.
    public static func recipe() -> Recipe {
        typealias S = ExampleStyle
        typealias Library = ComponentLibrary
        typealias R = Recipe

        // Three suggestion chips directly on the screen so their tap patches live on the top level.
        let chipGap = 7.0
        let chipWidth = ((S.column - chipGap * 2) / 3).rounded(.down)
        let chips: [Layer] = R.suggestions.enumerated().map { index, item in
            let x = S.margin + Double(index) * (chipWidth + chipGap)
            return Layer(name: "Chip \(index + 1)", kind: .view, properties: [
                .position: .point(Point2(x: x, y: R.chipsY)),
                .size: .size(Size2(width: chipWidth, height: 34)),
                .fill: .color(S.surface), .cornerRadius: .number(17),
                .strokeColor: .color(S.hairline), .strokeWidth: .number(1),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
                .paddingHorizontal: .number(8), .paddingVertical: .number(0),
            ], children: [
                S.text("Label", item.label, size: 13, weight: 600, color: S.ink),
            ])
        }

        // Empty state shown inside the card before the first recipe is requested.
        let emptyState = Layer(name: "Empty State", kind: .view, properties: [
            .size: .size(Size2(width: S.column - 40, height: R.cardHeight - 44)),
            .layout: .text("Stack"), .axis: .text("Vertical"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(12), .paddingHorizontal: .number(16), .paddingVertical: .number(0),
        ], children: [
            Layer(name: "Emblem", kind: .view, properties: [
                .size: .size(Size2(width: 56, height: 56)), .cornerRadius: .number(28),
                .fill: .color(S.paper),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            ], children: [
                S.symbol("Fork", "fork.knife", side: 24, color: S.accent, weight: 600),
            ]),
            S.text("Prompt Title", "Cook with what you have", size: 20, weight: 700, color: S.ink, width: 280, align: "Center"),
            S.text("Prompt Copy", "Pick a combo or type ingredients above. Title, cook time, ingredients and steps stream in on this device.",
                   size: 14, color: S.secondary, width: 280, align: "Center"),
        ])

        // Shown while the model is loading before the first field arrives.
        let thinkingState = Layer(name: "Thinking State", kind: .view, properties: [
            .size: .size(Size2(width: S.column - 40, height: R.cardHeight - 44)),
            .visible: .bool(false),
            .layout: .text("Stack"), .axis: .text("Vertical"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(10),
        ], children: [
            S.symbol("Spark", "apple.intelligence", side: 30, color: S.accent, weight: 500),
            S.text("Thinking Label", "Writing a recipe…", size: 17, weight: 600, color: S.ink),
            S.text("Thinking Note", "Structured fields fill in as they arrive.", size: 14, color: S.secondary),
        ])

        // Shown when the on-device model fails or is unavailable.
        let errorBody = S.text("Error Message", "", size: 14, color: S.secondary, width: 280, align: "Center")
        let errorState = Layer(name: "Error State", kind: .view, properties: [
            .size: .size(Size2(width: S.column - 40, height: R.cardHeight - 44)),
            .visible: .bool(false),
            .layout: .text("Stack"), .axis: .text("Vertical"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(10), .paddingHorizontal: .number(12), .paddingVertical: .number(0),
        ], children: [
            S.symbol("Warning", "exclamationmark.triangle.fill", side: 28, color: S.coral),
            S.text("Error Heading", "On-device model unavailable", size: 18, weight: 700, color: S.ink, width: 280, align: "Center"),
            errorBody,
        ])

        // Recipe content: fills in live as fields arrive from Generate Object.
        let innerWidth = S.column - 40
        let recipeTitle = Layer(name: "Recipe Title", kind: .text, properties: [
            .text: .text(""), .fontSize: .number(22), .fontWeight: .number(700), .textColor: .color(S.ink),
            .size: .size(Size2(width: innerWidth, height: 28)), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
        ])
        let minutesText = S.text("Minutes", "", size: 13, weight: 600, color: S.accent)
        let minutesPill = Layer(name: "Minutes Pill", kind: .view, properties: [
            .size: .size(Size2(width: 72, height: 26)), .widthMode: .text("Auto"),
            .fill: .color(ColorValue(red: S.accent.red, green: S.accent.green, blue: S.accent.blue, alpha: 0.12)),
            .cornerRadius: .number(13), .visible: .bool(false),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .spacing: .number(5), .paddingHorizontal: .number(10), .paddingVertical: .number(0),
        ], children: [
            S.symbol("Clock", "clock.fill", side: 12, color: S.accent),
            minutesText,
        ])
        let difficultyText = S.text("Difficulty", "", size: 13, weight: 600, color: S.teal)
        let difficultyPill = Layer(name: "Difficulty Pill", kind: .view, properties: [
            .size: .size(Size2(width: 72, height: 26)), .widthMode: .text("Auto"),
            .fill: .color(ColorValue(red: S.teal.red, green: S.teal.green, blue: S.teal.blue, alpha: 0.14)),
            .cornerRadius: .number(13), .visible: .bool(false),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .spacing: .number(5), .paddingHorizontal: .number(10), .paddingVertical: .number(0),
        ], children: [
            S.symbol("Flame", "flame.fill", side: 12, color: S.teal),
            difficultyText,
        ])
        let metaRow = Layer(name: "Meta", kind: .view, properties: [
            .size: .size(Size2(width: innerWidth, height: 26)), .widthMode: .text("Grow"),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .spacing: .number(8),
        ], children: [minutesPill, difficultyPill])

        // Ingredients list (repeated by Loop Over Array).
        let ingredientsHeading = Layer(name: "Ingredients Heading", kind: .text, properties: [
            .text: .text("INGREDIENTS"), .fontSize: .number(11), .fontWeight: .number(700), .textColor: .color(S.secondary),
            .widthMode: .text("Grow"), .heightMode: .text("Auto"), .visible: .bool(false),
        ])
        let ingredientDot = Layer(name: "Dot", kind: .ellipse, properties: [
            .size: .size(Size2(width: 6, height: 6)), .fill: .color(S.accent),
        ])
        let ingredientText = Layer(name: "Ingredient", kind: .text, properties: [
            .text: .text(""), .fontSize: .number(14), .fontWeight: .number(500), .textColor: .color(S.ink),
            .size: .size(Size2(width: innerWidth - 18, height: 18)), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
        ])
        let ingredientRow = Layer(name: "Ingredient Row", kind: .view, properties: [
            .size: .size(Size2(width: innerWidth, height: 20)), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .spacing: .number(10),
        ], children: [ingredientDot, ingredientText])
        let ingredientsList = Layer(name: "Ingredients", kind: .view, properties: [
            .size: .size(Size2(width: innerWidth, height: 20)), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
            .layout: .text("Stack"), .axis: .text("Vertical"), .spacing: .number(6),
        ], children: [ingredientRow])

        // Steps list (repeated by Loop Over Array, numbered 1..3).
        let stepsHeading = Layer(name: "Steps Heading", kind: .text, properties: [
            .text: .text("STEPS"), .fontSize: .number(11), .fontWeight: .number(700), .textColor: .color(S.secondary),
            .widthMode: .text("Grow"), .heightMode: .text("Auto"), .visible: .bool(false),
        ])
        let stepNumber = S.text("Number", "1", size: 12, weight: 700, color: .white)
        let stepBadge = Layer(name: "Badge", kind: .view, properties: [
            .size: .size(Size2(width: 22, height: 22)), .cornerRadius: .number(11), .fill: .color(S.accent),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], children: [stepNumber])
        let stepText = Layer(name: "Step", kind: .text, properties: [
            .text: .text(""), .fontSize: .number(14), .fontWeight: .number(400), .textColor: .color(S.ink),
            .size: .size(Size2(width: innerWidth - 34, height: 20)), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
        ])
        let stepRow = Layer(name: "Step Row", kind: .view, properties: [
            .size: .size(Size2(width: innerWidth, height: 24)), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Start"), .spacing: .number(10),
        ], children: [stepBadge, stepText])
        let stepsList = Layer(name: "Steps", kind: .view, properties: [
            .size: .size(Size2(width: innerWidth, height: 24)), .widthMode: .text("Grow"), .heightMode: .text("Auto"),
            .layout: .text("Stack"), .axis: .text("Vertical"), .spacing: .number(10),
        ], children: [stepRow])

        var recipeContent = Layer.new(.scrollView, name: "Recipe Content")
        recipeContent.properties[.size] = .size(Size2(width: innerWidth, height: R.cardHeight - 44))
        recipeContent.properties[.widthMode] = .text("Grow")
        recipeContent.properties[.heightMode] = .text("Fixed")
        recipeContent.properties[.visible] = .bool(false)
        recipeContent.properties[.spacing] = .number(12)
        recipeContent.children = [
            recipeTitle, metaRow, ingredientsHeading, ingredientsList, stepsHeading, stepsList,
        ]

        // The card itself and the Apple Intelligence glow behind it.
        let card = Layer(name: "Recipe Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: R.cardY)),
            .size: .size(Size2(width: S.column, height: R.cardHeight)),
            .fill: .color(S.surface), .cornerRadius: .number(24),
            .strokeColor: .color(S.hairline), .strokeWidth: .number(1),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(20), .shadowOffset: .point(Point2(x: 0, y: 10)),
            .clips: .bool(true),
            .layout: .text("Stack"), .axis: .text("Vertical"),
            .paddingHorizontal: .number(20), .paddingVertical: .number(22),
        ], children: [emptyState, thinkingState, errorState, recipeContent])

        let reach = 22.0
        var glow = Layer.new(.shader, name: "Glow")
        glow.shader = ShaderUse(source: SampleDocuments.glowSource, inputs: ["inset": .number(reach), "radius": .number(24)])
        glow.properties[.position] = .point(Point2(x: S.margin - reach, y: R.cardY - reach))
        glow.properties[.size] = .size(Size2(width: S.column + reach * 2, height: R.cardHeight + reach * 2))
        glow.properties[.fill] = .color(.clear)

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)], children:
            S.header("On-Device Model", "Quick Recipe")
            + chips
            + [
                glow,
                card,
                S.hint(S.pointing(mac: "Click a chip or type ingredients, then Send", touch: "Tap a chip or type ingredients, then Send"), y: S.device.height - S.bottom - 44),
            ]
        )

        var b = Builder(screen: screen)

        // Shelf Text Field and Button along the input row.
        let pantry = b.place(
            Library.iOS("Text Field"), name: "Pantry",
            at: Point2(x: S.margin, y: R.inputY),
            inputs: ["Placeholder": .text("What do you have?")],
            properties: [.size: .size(Size2(width: 268, height: 40)), .cornerRadius: .number(12)],
            patchAt: Point2(x: 48, y: 552)
        )
        // 1. Ask: tapping any chip or submitting/tapping Send pulses Generate Object.
        let sendBtn = b.place(
            Library.iOS("Button"), name: "Send",
            at: Point2(x: S.margin + 276, y: R.inputY),
            inputs: ["Title": .text("Send"), "Tint": .color(S.accent), "Corner Radius": .number(12), "Weight": .number(600)],
            properties: [.size: .size(Size2(width: 86, height: 40))],
            patchAt: Point2(x: 48, y: 720)
        )
        let tap1 = b.attach(PatchKind.tap, to: chips[0].id, at: Point2(x: 48, y: 96))
        let tap2 = b.attach(PatchKind.tap, to: chips[1].id, at: Point2(x: 48, y: 240))
        let tap3 = b.attach(PatchKind.tap, to: chips[2].id, at: Point2(x: 48, y: 384))
        let chipSwitch = b.add("optionSwitch", at: Point2(x: 336, y: 96), name: "Picked Chip")
        let chip12 = b.add("eitherPulse", at: Point2(x: 336, y: 264), name: "Chip 1 or 2")
        let anyChip = b.add("eitherPulse", at: Point2(x: 336, y: 408), name: "Any Chip")
        let typedSend = b.add("eitherPulse", at: Point2(x: 336, y: 552), name: "Typed Send")
        let typedLength = b.add("textLength", at: Point2(x: 336, y: 696), name: "Typed Length")
        let chipPrompt = b.add("optionPicker", at: Point2(x: 624, y: 96), name: "Chip Ingredients", type: .text, inputs: [
            "value0": .text(R.suggestions[0].prompt),
            "value1": .text(R.suggestions[1].prompt),
            "value2": .text(R.suggestions[2].prompt),
        ])
        let hasTyped = b.add("not", at: Point2(x: 624, y: 312), name: "Has Typed")
        let typedOrChip = b.add("if", at: Point2(x: 624, y: 456), name: "Typed or Chip", type: .text)
        let trigger = b.add("eitherPulse", at: Point2(x: 624, y: 648), name: "Send")
        let prompt = b.add("if", at: Point2(x: 912, y: 96), name: "Prompt", type: .text)
        let generate = b.add("aiObject", at: Point2(x: 912, y: 312), name: "Generate Recipe", inputs: [
            "model": .text(AIRequest.onDevice),
            "instructions": .text(R.instructions),
            "fields": .text(R.fields),
        ])

        b.connect(tap1, "tapped", to: chipSwitch, "set0")
        b.connect(tap2, "tapped", to: chipSwitch, "set1")
        b.connect(tap3, "tapped", to: chipSwitch, "set2")
        b.connect(tap1, "tapped", to: chip12, "a")
        b.connect(tap2, "tapped", to: chip12, "b")
        b.connect(chip12, "pulse", to: anyChip, "a")
        b.connect(tap3, "tapped", to: anyChip, "b")
        b.wire(pantry.node!, "Submitted", to: typedSend, "a")
        b.wire(sendBtn.node!, "Tap", to: typedSend, "b")
        b.wire(pantry.node!, "Text", to: typedLength, "text")
        b.connect(chipSwitch, "option", to: chipPrompt, "option")
        b.connect(typedLength, "empty", to: hasTyped, "value")
        b.connect(hasTyped, "result", to: typedOrChip, "condition")
        b.wire(pantry.node!, "Text", to: typedOrChip, "then")
        b.connect(chipPrompt, "value", to: typedOrChip, "else")
        b.connect(anyChip, "pulse", to: trigger, "a")
        b.connect(typedSend, "pulse", to: trigger, "b")
        b.connect(anyChip, "pulse", to: prompt, "condition")
        b.connect(chipPrompt, "value", to: prompt, "then")
        b.connect(typedOrChip, "value", to: prompt, "else")
        b.connect(prompt, "value", to: generate, "prompt")
        b.connect(trigger, "pulse", to: generate, "send")

        // 2. Read: pick each field from the streaming JSON object and repeat ingredient & step rows.
        let titleField = b.add("jsonValue", at: Point2(x: 48, y: 936), name: "Title Field", type: .text, inputs: ["path": .text("title")])
        let minutesField = b.add("jsonValue", at: Point2(x: 48, y: 1104), name: "Minutes Field", type: .text, inputs: ["path": .text("minutes")])
        let diffField = b.add("jsonValue", at: Point2(x: 48, y: 1272), name: "Difficulty Field", type: .text, inputs: ["path": .text("difficulty")])
        let ingField = b.add("jsonValue", at: Point2(x: 48, y: 1440), name: "Ingredients Field", type: .array, inputs: ["path": .text("ingredients")])
        let stepsField = b.add("jsonValue", at: Point2(x: 48, y: 1608), name: "Steps Field", type: .array, inputs: ["path": .text("steps")])
        let minutesLabel = b.add("joinText", at: Point2(x: 336, y: 1104), name: "Minutes Text", inputs: ["b": .text(" min")])
        let eachIng = b.add("loopOverArray", at: Point2(x: 336, y: 1440), name: "Each Ingredient", type: .text)
        let eachStep = b.add("loopOverArray", at: Point2(x: 336, y: 1608), name: "Each Step", type: .text)
        let showIngRow = b.add("greaterEqual", at: Point2(x: 624, y: 1440), name: "Repeat Ingredient", inputs: ["b": .number(0)])
        let showStepRow = b.add("greaterEqual", at: Point2(x: 624, y: 1608), name: "Repeat Step", inputs: ["b": .number(0)])
        let stepNum = b.add("add", at: Point2(x: 624, y: 1776), name: "Step Number", inputs: ["b": .number(1)])

        for field in [titleField, minutesField, diffField, ingField, stepsField] {
            b.connect(generate, "object", to: field, "json")
        }
        b.connect(minutesField, "value", to: minutesLabel, "a")
        b.connect(ingField, "value", to: eachIng, "array")
        b.connect(stepsField, "value", to: eachStep, "array")
        b.connect(eachIng, "index", to: showIngRow, "a")
        b.connect(eachStep, "index", to: showStepRow, "a")
        b.connect(eachStep, "index", to: stepNum, "a")

        // 3. State: show empty prompt, thinking state, live recipe, or a readable error.
        let errorLen = b.add("textLength", at: Point2(x: 912, y: 936), name: "Error Length")
        let hasError = b.add("not", at: Point2(x: 1200, y: 936), name: "Has Error")
        let notLoading = b.add("not", at: Point2(x: 912, y: 1104), name: "Not Loading")
        let showError = b.add("and", at: Point2(x: 1200, y: 1080), name: "Show Error")
        let noError = b.add("not", at: Point2(x: 1200, y: 1224), name: "No Error")
        let noTitle = b.add("not", at: Point2(x: 912, y: 1248), name: "No Title")
        let showRecipe = b.add("and", at: Point2(x: 1200, y: 1344), name: "Show Recipe")
        let showThinking = b.add("and", at: Point2(x: 1200, y: 1488), name: "Show Thinking")
        let activeOrTitle = b.add("or", at: Point2(x: 912, y: 1392), name: "Loading or Title")
        let anyContent = b.add("or", at: Point2(x: 912, y: 1536), name: "Any Content")
        let showEmpty = b.add("not", at: Point2(x: 1200, y: 1632), name: "Show Empty")

        b.connect(generate, "error", to: errorLen, "text")
        b.connect(errorLen, "empty", to: hasError, "value")
        b.connect(generate, "loading", to: notLoading, "value")
        b.connect(hasError, "result", to: showError, "a")
        b.connect(notLoading, "result", to: showError, "b")
        b.connect(showError, "result", to: noError, "value")
        b.connect(titleField, "found", to: noTitle, "value")
        b.connect(titleField, "found", to: showRecipe, "a")
        b.connect(noError, "result", to: showRecipe, "b")
        b.connect(generate, "loading", to: showThinking, "a")
        b.connect(noTitle, "result", to: showThinking, "b")
        b.connect(generate, "loading", to: activeOrTitle, "a")
        b.connect(titleField, "found", to: activeOrTitle, "b")
        b.connect(activeOrTitle, "result", to: anyContent, "a")
        b.connect(showError, "result", to: anyContent, "b")
        b.connect(anyContent, "result", to: showEmpty, "value")

        // 4. Glow: Apple Intelligence halo round the card while the model writes.
        let thinking = b.add("spring", at: Point2(x: 912, y: 1824), name: "Thinking", inputs: ["response": .number(0.5), "damping": .number(1)])
        let phase = b.add("time", at: Point2(x: 1200, y: 1824), name: "Phase")
        b.connect(generate, "loading", to: thinking, "target")
        b.connect(generate, "loading", to: phase, "running")

        // Connect to the card's views and the glow shader.
        let titleView = b.view(recipeTitle.id, at: Point2(x: 1536, y: 96))
        let minutesPillView = b.view(minutesPill.id, at: Point2(x: 1536, y: 264))
        let minutesTextView = b.view(minutesText.id, at: Point2(x: 1536, y: 408))
        let diffPillView = b.view(difficultyPill.id, at: Point2(x: 1536, y: 552))
        let diffTextView = b.view(difficultyText.id, at: Point2(x: 1536, y: 696))
        let ingHeadView = b.view(ingredientsHeading.id, at: Point2(x: 1536, y: 840))
        let ingRowView = b.view(ingredientRow.id, at: Point2(x: 1536, y: 984))
        let ingTextView = b.view(ingredientText.id, at: Point2(x: 1536, y: 1128))
        let stepsHeadView = b.view(stepsHeading.id, at: Point2(x: 1536, y: 1272))
        let stepRowView = b.view(stepRow.id, at: Point2(x: 1536, y: 1416))
        let stepNumView = b.view(stepNumber.id, at: Point2(x: 1536, y: 1560))
        let stepTextView = b.view(stepText.id, at: Point2(x: 1536, y: 1704))
        let emptyView = b.view(emptyState.id, at: Point2(x: 1824, y: 96))
        let thinkingView = b.view(thinkingState.id, at: Point2(x: 1824, y: 240))
        let recipeView = b.view(recipeContent.id, at: Point2(x: 1824, y: 384))
        let errorView = b.view(errorState.id, at: Point2(x: 1824, y: 528))
        let errorBodyView = b.view(errorBody.id, at: Point2(x: 1824, y: 672))
        let glowView = b.view(glow.id, at: Point2(x: 1824, y: 1824))

        b.connect(titleField, "value", to: titleView, LayerProperty.text.rawValue)
        b.connect(minutesField, "found", to: minutesPillView, LayerProperty.visible.rawValue)
        b.connect(minutesLabel, "text", to: minutesTextView, LayerProperty.text.rawValue)
        b.connect(diffField, "found", to: diffPillView, LayerProperty.visible.rawValue)
        b.connect(diffField, "value", to: diffTextView, LayerProperty.text.rawValue)
        b.connect(ingField, "found", to: ingHeadView, LayerProperty.visible.rawValue)
        b.connect(showIngRow, "result", to: ingRowView, LayerProperty.visible.rawValue)
        b.connect(eachIng, "value", to: ingTextView, LayerProperty.text.rawValue)
        b.connect(stepsField, "found", to: stepsHeadView, LayerProperty.visible.rawValue)
        b.connect(showStepRow, "result", to: stepRowView, LayerProperty.visible.rawValue)
        b.connect(stepNum, "result", to: stepNumView, LayerProperty.text.rawValue)
        b.connect(eachStep, "value", to: stepTextView, LayerProperty.text.rawValue)
        b.connect(showEmpty, "result", to: emptyView, LayerProperty.visible.rawValue)
        b.connect(showThinking, "result", to: thinkingView, LayerProperty.visible.rawValue)
        b.connect(showRecipe, "result", to: recipeView, LayerProperty.visible.rawValue)
        b.connect(showError, "result", to: errorView, LayerProperty.visible.rawValue)
        b.connect(generate, "error", to: errorBodyView, LayerProperty.text.rawValue)
        b.connect(thinking, "value", to: glowView, ShaderUse.portID("strength"))
        b.connect(phase, "time", to: glowView, ShaderUse.portID("phase"))

        b.note("Ask · Chip or typed ingredients into Generate Object", around: [
            tap1, tap2, tap3, chipSwitch, chip12, anyChip, typedSend, typedLength,
            chipPrompt, hasTyped, typedOrChip, trigger, prompt, generate,
        ])
        b.note("Read · Stream fields and repeat rows", around: [
            titleField, minutesField, diffField, ingField, stepsField,
            minutesLabel, eachIng, eachStep, showIngRow, showStepRow, stepNum,
        ])
        b.note("State · Empty, thinking, recipe or error", around: [
            errorLen, hasError, notLoading, showError, noError, noTitle,
            showRecipe, showThinking, activeOrTitle, anyContent, showEmpty,
        ])
        b.note("Glow · While it writes", around: [thinking, phase])

        return Recipe(
            document: b.document, pantry: pantry.layer, send: sendBtn.layer, chips: chips.map(\.id),
            card: card.id, emptyState: emptyState.id, thinkingState: thinkingState.id,
            recipeContent: recipeContent.id, errorState: errorState.id, errorBody: errorBody.id,
            recipeTitle: recipeTitle.id, minutesPill: minutesPill.id, minutesText: minutesText.id,
            difficultyPill: difficultyPill.id, difficultyText: difficultyText.id,
            ingredientRow: ingredientRow.id, ingredientText: ingredientText.id,
            stepRow: stepRow.id, stepNumber: stepNumber.id, stepText: stepText.id,
            glow: glow.id, generate: generate, thinking: thinking
        )
    }
}
