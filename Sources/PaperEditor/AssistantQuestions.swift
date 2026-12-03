import Foundation

/// What the assistant asks the person in the middle of an answer: up to four questions, each
/// with a few choices and room for an answer of their own. The answer in progress waits on
/// it, and goes on once the person has answered.
public struct AssistantQuestion: Identifiable, Equatable {
    public struct Option: Equatable {
        public var label: String
        public var detail: String
    }

    public struct Item: Identifiable, Equatable {
        /// Its place among the questions asked together.
        public let id: Int
        public var question: String
        /// A word or two that says what it is about.
        public var header: String
        public var options: [Option]
        /// Whether several choices can be taken at once.
        public var multiSelect: Bool

        /// What the person said to it: the choices taken, in the order they were offered,
        /// then what they typed. Several are joined with "; ", since a label may itself hold
        /// a comma and the model must still tell where one choice ends.
        func answer(picked: Set<String>, typed: String) -> String {
            let chosen = options.map(\.label).filter(picked.contains)
            let own = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            return (chosen + (own.isEmpty ? [] : [own])).joined(separator: "; ")
        }
    }

    public enum State: Equatable {
        case waiting
        /// What the person said to each question, in order.
        case answered([String])
        /// What the person typed in reply to several questions at once, in their own words.
        case replied(String)
        /// The answer it was part of ended before the person said anything.
        case dismissed
    }

    public let id = UUID()
    public var items: [Item]
    public var state = State.waiting

    /// Why what the model sent is not a question.
    struct Problem: Error, Equatable {
        var text: String
    }

    static let mostQuestions = 4
    static let mostOptions = 4

    /// Reads the model's call. Questions and choices past the most that fit are left out, and
    /// so is a choice whose label repeats an earlier one; a question with no words, or nothing
    /// to choose between, is refused.
    static func parse(_ input: [String: Any]) throws(Problem) -> AssistantQuestion {
        // One question may come on its own, without the list around it.
        let raw = input["questions"] as? [[String: Any]] ?? (input["question"] is String ? [input] : [])
        guard !raw.isEmpty else { throw Problem(text: "ask_user needs `questions`: at least one, each with a `question` and two to four `options`.") }
        var items: [Item] = []
        for (index, entry) in raw.prefix(mostQuestions).enumerated() {
            let question = (entry["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { throw Problem(text: "Question \(index + 1) has no `question`.") }
            // The label is what the person picks and what the model is told, so two choices
            // with one label could not be told apart: the later one is left out.
            var seen: Set<String> = []
            let options = (entry["options"] as? [Any] ?? []).compactMap { option -> Option? in
                // A choice may be only its label.
                let label = ((option as? [String: Any])?["label"] as? String ?? option as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty, seen.insert(label.lowercased()).inserted else { return nil }
                let detail = ((option as? [String: Any])?["description"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return Option(label: label, detail: detail)
            }
            guard options.count >= 2 else {
                throw Problem(text: "Question \(index + 1) needs at least two `options` to choose between. The person can always type an answer of their own.")
            }
            items.append(Item(
                id: index, question: question,
                header: (entry["header"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                options: Array(options.prefix(mostOptions)), multiSelect: entry["multiSelect"] as? Bool ?? false
            ))
        }
        return AssistantQuestion(items: items)
    }

    /// What the model is told the person answered.
    func result(_ answers: [String]) -> String {
        let lines = zip(items, answers).map { item, answer in "\"\(item.question)\" = \"\(answer)\"" }
        return "The person answered: " + lines.joined(separator: "; ") + ". Go on with these answers."
    }

    /// What the model is told when the person typed one reply to several questions: it goes
    /// once, not as the answer to each, so the model reads what it says to each.
    static func reply(_ text: String) -> String {
        "The person replied to these questions in their own words: \"\(text)\". Take from it what answers each; decide the rest yourself."
    }
}

/// The tool the assistant asks with. Only the built-in assistant has it, and only where
/// someone is there to answer: not an agent on its copy, and not outside agents (the MCP
/// server), which have their own ways to ask.
enum QuestionTool {
    static let name = "ask_user"

    static let tool: (name: String, description: String, parameters: Any) = (
        name,
        "Ask the person to choose before you go on, when a choice changes what you build and neither the request nor the document settles it. They see each question with its options as buttons, can type an answer of their own instead, and you get what they said. Ask everything you need in one call (up to \(AssistantQuestion.mostQuestions) questions), with concrete options, the one you would pick first.",
        [
            "type": "object",
            "properties": [
                "questions": [
                    "type": "array",
                    "description": "One to \(AssistantQuestion.mostQuestions) questions, asked together.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "question": ["type": "string", "description": "The whole question, ending in a question mark."],
                            "header": ["type": "string", "description": "One or two words for what it is about, such as \"Layout\" or \"Tab count\"."],
                            "options": [
                                "type": "array",
                                "description": "Two to \(AssistantQuestion.mostOptions) choices that differ. Do not add \"Other\": the person can always type their own.",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "label": ["type": "string", "description": "A few words."],
                                        "description": ["type": "string", "description": "What choosing it means, in a sentence."],
                                    ],
                                    "required": ["label"],
                                ] as [String: Any],
                            ] as [String: Any],
                            "multiSelect": ["type": "boolean", "description": "True when several options can be chosen together."],
                        ],
                        "required": ["question", "options"],
                    ] as [String: Any],
                ] as [String: Any],
            ],
            "required": ["questions"],
        ] as [String: Any]
    )

    /// What a call is answered when nobody is there to answer it.
    static let nobody = "Nobody can answer questions here. Decide for yourself and go on."

    /// What the assistant is told about asking, as a line of its instructions.
    static let prompt = """
        - When a choice changes what you build and neither the request nor the document settles \
        it (which of two layouts, how many of something, whose content), call `ask_user` with \
        concrete options before you build, once, with everything you need to know. The answer \
        comes back and you go on in the same reply. Do not ask what you can decide well \
        yourself, what is easy to change afterwards, or for permission to do what was asked.
        """
}
