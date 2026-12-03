import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The On-Device Chat example (`chat`), with what its tests reach for.
    public struct OnDeviceChat {
        public let document: Document
        public let field: LayerID
        public let circle: LayerID
        public let mic: LayerID
        public let newChat: LayerID
        public let suggestion: LayerID
        public let welcome: LayerID
        public let glow: LayerID
        public let like: LayerID
        public let speaker: LayerID
        public let chat: NodeID
        public let thread: NodeID
        public let feedback: NodeID
        public let thinking: NodeID
        public let speech: NodeID
        public let listen: NodeID

        /// What Chat is asked with.
        public static let instructions = "You are a friendly assistant inside a phone app. Answer in two to four short sentences of plain text, with no Markdown."
        /// The suggestion cards, in order (Titles, Details and Prompts).
        public static let suggestions: [(title: String, detail: String, prompt: String)] = [
            ("Plan a trip", "to Kyoto in spring", "Plan a three-day trip to Kyoto in spring."),
            ("Explain", "black holes simply", "Explain black holes like I'm five."),
            ("Write a haiku", "about Mondays", "Write a haiku about Monday mornings."),
            ("Help me name", "my grey kitten", "Help me name my grey kitten."),
        ]
        public static let composerY = 774.0
        public static let suggestionsY = 604.0
        /// Where the messages are: under the bar, over the composer.
        public static let messagesTop = 112.0
        public static var messagesHeight: Double { composerY - 12 - messagesTop }
        /// The round button at the end of the composer, and the microphone before it.
        public static let circleCenter = Point2(x: 360, y: composerY + 27)
        public static let micCenter = Point2(x: 314, y: composerY + 27)
    }

    public static func onDeviceChat() -> OnDeviceChat {
        let file = ExampleFile("chat")
        return OnDeviceChat(
            document: file.document, field: file.layer("Ask"), circle: file.layer("Talk Send Stop"),
            mic: file.layer("Mic"), newChat: file.layer("New Chat"), suggestion: file.layer("Suggestion"),
            welcome: file.layer("Welcome"), glow: file.layer("Glow"), like: file.layer("Like"),
            speaker: file.layer("Read Aloud"),
            chat: file.node("Chat"), thread: file.node("Thread"), feedback: file.node("Feedback"),
            thinking: file.node("Thinking"),
            // "Read Aloud" also names the Loop Option Switch that the speaker's taps set.
            speech: file.node("Read Aloud", kind: "aiSpeech"),
            listen: file.node("Listen")
        )
    }
}
