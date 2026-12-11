import PaperGallery
import PaperModel

extension SampleDocuments {
    public struct PhotoWall {
        public let document: Document
        public let grid: LayerID
    }

    public static func photoWall() -> PhotoWall {
        let file = ExampleFile("photos")
        return PhotoWall(document: file.document, grid: file.layer("Photo Grid"))
    }
}
