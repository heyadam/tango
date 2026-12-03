import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Product in 3D example (`product`), with what its tests reach for.
    public struct ProductScene {
        public let document: Document
        /// The scene view the speaker stands in.
        public let stage: LayerID
        /// The finish swatches, in the order of `finishes`.
        public let swatches: [LayerID]
        /// The spring that turns the camera.
        public let turn: NodeID

        /// The colors the swatches give the speaker, in their order.
        public static let finishes: [ColorValue] = [
            ColorValue(hex: "#2E3A8C")!, ColorValue(hex: "#D9614C")!, ColorValue(hex: "#E9E4D8")!,
        ]
        /// The swatches' names, in the same order.
        public static let finishNames = ["Midnight", "Terracotta", "Bone"]
        /// The ids of the things in the scene, which name their ports.
        public static let body = "body", band = "band", dome = "dome", stand = "stand"
    }

    public static func productScene() -> ProductScene {
        let file = ExampleFile("product")
        return ProductScene(
            document: file.document, stage: file.layer("Stage"),
            swatches: ProductScene.finishNames.map { file.layer($0) },
            turn: file.node("Turn", kind: "spring")
        )
    }
}
