import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Recipe from What You Have example (`recipe`), with what its tests reach for.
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

        /// What Generate Recipe is asked with (its instructions and fields).
        public static let instructions = "You are a helpful home cook. Suggest one quick, delicious recipe using the given ingredients. Keep each ingredient under 6 words and each step to one short sentence."
        public static let fields = """
        title: text
        minutes: whole
        difficulty: easy | medium | hard
        ingredients: list of 5 text
        steps: list of 3 text
        """
        /// The three chips' labels and the ingredients each asks with (Chip Ingredients).
        public static let suggestions: [(label: String, prompt: String)] = [
            ("Eggs & feta", "Eggs, spinach, feta, olive oil"),
            ("Lemon pasta", "Pasta, lemon, garlic, parmesan"),
            ("Salmon bowl", "Salmon, rice, avocado, soy sauce"),
        ]
        /// Where the text field and Send are, and the chips under them.
        public static let inputY = 148.0
        public static let chipsY = 200.0
    }

    public static func recipe() -> Recipe {
        let file = ExampleFile("recipe")
        return Recipe(
            document: file.document, pantry: file.layer("Pantry"), send: file.layer("Send"),
            chips: ["Chip 1", "Chip 2", "Chip 3"].map { file.layer($0) },
            card: file.layer("Recipe Card"), emptyState: file.layer("Empty State"),
            thinkingState: file.layer("Thinking State"), recipeContent: file.layer("Recipe Content"),
            errorState: file.layer("Error State"), errorBody: file.layer("Error Message"),
            recipeTitle: file.layer("Recipe Title"), minutesPill: file.layer("Minutes Pill"),
            minutesText: file.layer("Minutes"), difficultyPill: file.layer("Difficulty Pill"),
            difficultyText: file.layer("Difficulty"), ingredientRow: file.layer("Ingredient Row"),
            ingredientText: file.layer("Ingredient"), stepRow: file.layer("Step Row"),
            stepNumber: file.layer("Number"), stepText: file.layer("Step"), glow: file.layer("Glow"),
            generate: file.node("Generate Recipe"), thinking: file.node("Thinking")
        )
    }
}
