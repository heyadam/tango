import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Card That Opens example (`card`), with what its tests reach for.
    public struct Card {
        public let document: Document
        public let card: LayerID
        public let dim: LayerID
        public let close: LayerID
        public let spring: NodeID
        public let expanded: NodeID

        public static let collapsedSize = Size2(width: 362, height: 350)
        public static let expandedSize = ExampleStyle.device
        public static let collapsedPosition = Point2(x: 20, y: 150)
        public static let expandedPosition = Point2.zero
    }

    public static func card() -> Card {
        let file = ExampleFile("card")
        // The spring has no name: it is the example's one spring patch (the one Open drives).
        let springs = file.nodes(kind: "spring")
        precondition(springs.count == 1, "\(springs.count) spring patches are in the Card example")
        return Card(
            document: file.document, card: file.layer("Card"), dim: file.layer("Dim"), close: file.layer("Close"),
            spring: springs[0], expanded: file.node("Open", kind: "switch")
        )
    }
}
