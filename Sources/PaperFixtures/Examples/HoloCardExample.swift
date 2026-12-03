import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Holographic Card example (`holo`), with what its tests reach for.
    public struct HoloCard {
        public let document: Document
        public let card: LayerID
        public let pan: NodeID
        public let tiltX: NodeID
        public let tiltY: NodeID

        public static let cardSize = Size2(width: 362, height: 228)
        public static let cardPosition = Point2(x: 20, y: 152)
        /// Points of drag for a full tilt.
        public static let reach: Double = 140
    }

    public static func holoCard() -> HoloCard {
        let file = ExampleFile("holo")
        return HoloCard(
            document: file.document, card: file.layer("Card"), pan: file.node(kind: "pan", on: "Card"),
            tiltX: file.node("Tilt X", kind: "spring"), tiltY: file.node("Tilt Y", kind: "spring")
        )
    }
}
