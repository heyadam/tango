import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery
import PaperFixtures

/// Recipe from What You Have: pick a suggestion chip or type ingredients, tap Send, and
/// Generate Object streams a structured recipe card on the device while the card glows,
/// or shows a clear message when the model is unavailable.
extension ShowcaseTests {
    typealias Recipe = SampleDocuments.Recipe

    final class Cooking {
        let example = SampleDocuments.recipe()
        let runtime: Runtime
        var sent: [AIRequest] = []
        let frame = 1.0 / 60.0

        init() {
            runtime = Runtime(document: example.document)
            runtime.aiHandler = { [unowned self] in sent.append($0) }
            runtime.advance(seconds: 0.2)
        }

        func tap(_ point: Point2) {
            runtime.send(.touchDown(point))
            runtime.tick(dt: frame)
            runtime.send(.touchUp(point))
            runtime.tick(dt: frame)
            runtime.tick(dt: frame)
        }

        func type(_ words: String) {
            tap(Point2(x: ExampleStyle.margin + 80, y: Recipe.inputY + 20))
            runtime.send(.text(words))
            runtime.tick(dt: frame)
        }

        var lastAsk: AIRequest { sent.last { $0.task == .object && $0.phase == .send }! }

        func visible(_ id: LayerID) -> Bool {
            runtime.resolved.find(id) != nil
        }

        func allLayers(named id: LayerID) -> [ResolvedLayer] {
            var matches: [ResolvedLayer] = []
            func walk(_ layer: ResolvedLayer) {
                if layer.id == id { matches.append(layer) }
                for child in layer.children { walk(child) }
            }
            walk(runtime.resolved)
            return matches
        }
    }

    @Test func aChipStreamsAStructuredRecipeStepByStepAndGlows() {
        let c = Cooking()
        #expect(c.visible(c.example.emptyState))
        #expect(!c.visible(c.example.thinkingState))
        #expect(!c.visible(c.example.recipeContent))
        #expect(!c.visible(c.example.errorState))
        #expect(!c.runtime.needsAnotherFrame)

        // Tap the first suggestion chip ("Eggs & feta").
        c.tap(Point2(x: ExampleStyle.margin + 40, y: Recipe.chipsY + 17))
        let ask = c.lastAsk
        #expect(ask.provider == .apple && ask.model == AIRequest.onDevice)
        #expect(ask.prompt == Recipe.suggestions[0].prompt)
        #expect(ask.instructions == Recipe.instructions)
        #expect(ask.fields == Recipe.fields)

        // Before the first field arrives, the thinking state shows and the glow rises.
        #expect(!c.visible(c.example.emptyState))
        #expect(c.visible(c.example.thinkingState))
        #expect(!c.visible(c.example.recipeContent))
        c.runtime.advance(seconds: 0.5)
        #expect(c.runtime.number(c.example.thinking, "value") > 0.5)

        // Partial 1: title and cook time arrive first.
        c.runtime.update(ai: ask.id, .partial(#"{"title":"Spinach Feta Skillet","minutes":12}"#))
        c.runtime.tick(dt: c.frame)
        #expect(c.visible(c.example.recipeContent))
        #expect(!c.visible(c.example.thinkingState))
        #expect(c.runtime.resolved.find(c.example.recipeTitle)?.value(.text).textValue == "Spinach Feta Skillet")
        #expect(c.visible(c.example.minutesPill))
        #expect(c.runtime.resolved.find(c.example.minutesText)?.value(.text).textValue == "12 min")
        #expect(!c.visible(c.example.difficultyPill))
        #expect(c.allLayers(named: c.example.ingredientRow).isEmpty)

        // Partial 2: difficulty and first two ingredients stream in.
        c.runtime.update(ai: ask.id, .partial(
            #"{"title":"Spinach Feta Skillet","minutes":12,"difficulty":"easy","ingredients":["3 large eggs","2 cups baby spinach"]}"#
        ))
        c.runtime.tick(dt: c.frame)
        #expect(c.visible(c.example.difficultyPill))
        #expect(c.runtime.resolved.find(c.example.difficultyText)?.value(.text).textValue == "easy")
        let partialIngredients = c.allLayers(named: c.example.ingredientText).map { $0.value(.text).textValue }
        #expect(partialIngredients == ["3 large eggs", "2 cups baby spinach"])

        // Finished: all 5 ingredients and 3 numbered steps appear; glow settles to rest.
        c.runtime.update(ai: ask.id, .finished(text: """
        {
          "title": "Spinach Feta Skillet",
          "minutes": 12,
          "difficulty": "easy",
          "ingredients": ["3 large eggs", "2 cups baby spinach", "1/3 cup crumbled feta", "1 tbsp olive oil", "Pinch of black pepper"],
          "steps": ["Warm olive oil in a skillet and wilt the spinach.", "Pour in beaten eggs and cook gently until just set.", "Scatter feta and pepper on top and serve warm."]
        }
        """, picture: ""))
        c.runtime.tick(dt: c.frame)
        #expect(c.allLayers(named: c.example.ingredientText).map { $0.value(.text).textValue }.count == 5)
        #expect(c.allLayers(named: c.example.stepNumber).map { $0.value(.text).textValue } == ["1", "2", "3"])
        #expect(c.allLayers(named: c.example.stepText).map { $0.value(.text).textValue }.count == 3)
        c.runtime.settle(within: 3)
        #expect(c.runtime.number(c.example.thinking, "value") < 0.01)
        #expect(!c.runtime.needsAnotherFrame)
    }

    @Test func askingAgainShowsThinkingInsteadOfTheLastRecipe() {
        let c = Cooking()
        c.tap(Point2(x: ExampleStyle.margin + 40, y: Recipe.chipsY + 17))
        c.runtime.update(ai: c.lastAsk.id, .finished(text: #"{"title":"Spinach Feta Skillet","minutes":12}"#, picture: ""))
        c.runtime.tick(dt: c.frame)
        #expect(c.visible(c.example.recipeContent))

        // A second chip: the old recipe goes and the thinking state comes back.
        let chipWidth = ((ExampleStyle.column - 14) / 3).rounded(.down)
        c.tap(Point2(x: ExampleStyle.margin + chipWidth + 7 + 40, y: Recipe.chipsY + 17))
        #expect(c.lastAsk.prompt == Recipe.suggestions[1].prompt)
        #expect(c.visible(c.example.thinkingState))
        #expect(!c.visible(c.example.recipeContent))
        c.runtime.update(ai: c.lastAsk.id, .partial(#"{"title":"Lemon Pasta"}"#))
        c.runtime.tick(dt: c.frame)
        #expect(c.runtime.resolved.find(c.example.recipeTitle)?.value(.text).textValue == "Lemon Pasta")
    }

    @Test func sendWithNothingTypedAsksNothing() {
        let c = Cooking()
        c.tap(Point2(x: ExampleStyle.margin + 318, y: Recipe.inputY + 20))
        #expect(!c.sent.contains { $0.task == .object && $0.phase == .send })
        #expect(c.visible(c.example.emptyState))
    }

    @Test func typingIngredientsAndFailureShowTypedPromptAndErrorState() {
        let c = Cooking()
        // Type ingredients into the shelf Text Field and tap the Send button.
        c.type("Tomatoes, basil, mozzarella")
        c.tap(Point2(x: ExampleStyle.margin + 318, y: Recipe.inputY + 20))
        #expect(c.lastAsk.prompt == "Tomatoes, basil, mozzarella")

        // When the on-device model is unavailable, a clear error state takes the card.
        let message = "Turn on Apple Intelligence in System Settings to use apple-on-device."
        c.runtime.update(ai: c.lastAsk.id, .failed(message))
        c.runtime.tick(dt: c.frame)
        #expect(c.visible(c.example.errorState))
        #expect(!c.visible(c.example.recipeContent))
        #expect(!c.visible(c.example.emptyState))
        #expect(c.runtime.resolved.find(c.example.errorBody)?.value(.text).textValue == message)
        c.runtime.settle(within: 3)
        #expect(!c.runtime.needsAnotherFrame)
    }
}
