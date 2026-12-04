import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Product in 3D example (`product`), with what its tests reach for.
    public struct ProductScene {
        public let document: Document
        /// The scene view the statue stands in.
        public let stage: LayerID
        /// The swatch a loop repeats, one copy per finish (`instance` counts them).
        public let swatch: LayerID
        /// The spring that turns the camera.
        public let turn: NodeID

        /// The finishes' names, in the order of their swatches.
        public static let finishNames = ["Porcelain", "Bronze", "Gold", "Onyx"]
        /// The metalness each finish gives the statue, in the same order.
        public static let metalness: [Double] = [0, 1, 1, 0]
        /// The id of the statue in the scene.
        public static let horse = "622f21c6"
    }

    public static func productScene() -> ProductScene {
        let file = ExampleFile("product")
        return ProductScene(
            document: file.document, stage: file.layer("Stage"),
            swatch: file.layer("Swatch"),
            turn: file.node("Turn", kind: "spring")
        )
    }
}
