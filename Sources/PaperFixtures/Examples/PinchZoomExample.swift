import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Pinch to Zoom example (`pinch`), with what its tests reach for.
    public struct PinchZoom {
        public let document: Document
        public let photo: LayerID
        public let pan: NodeID
        public let pinch: NodeID
        public let rotation: NodeID
    }

    public static func pinchZoom() -> PinchZoom {
        let file = ExampleFile("pinch")
        return PinchZoom(
            document: file.document, photo: file.layer("Photo"),
            pan: file.node(kind: "pan", on: "Photo"), pinch: file.node(kind: "pinch", on: "Photo"),
            rotation: file.node(kind: "rotation", on: "Photo")
        )
    }
}
