import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Screens and Flows example (`flow`), with what its tests reach for.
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

    public static func screenFlow() -> ScreenFlow {
        let file = ExampleFile("flow")
        // Inbox and Story each have a Card (and a Title), since Morph pairs views by name, so
        // the screen names which one.
        return ScreenFlow(
            document: file.document, inbox: file.layer("Inbox"), message: file.layer("Message"),
            story: file.layer("Story"), compose: file.layer("Compose"), row: file.layer("Inbox/Row"),
            card: file.layer("Inbox/Card"), bigCard: file.layer("Story/Card"), write: file.layer("Inbox/Write"),
            messageBar: file.layer("Message/Message Bar"), storyBar: file.layer("Story/Story Bar"),
            composeBar: file.layer("Compose/Compose Bar")
        )
    }
}
