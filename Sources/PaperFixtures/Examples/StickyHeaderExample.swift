import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Sticky Header example (`header`), with what its tests reach for.
    public struct StickyHeader {
        public let document: Document
        public let header: LayerID
        public let title: LayerID
        public let list: LayerID
        public static let tall: Double = 200
        public static let short: Double = 106
        public static let rowCount = 12
    }

    public static func stickyHeader() -> StickyHeader {
        let file = ExampleFile("header")
        // Every row has a Title too; the header's title sits on the screen itself.
        return StickyHeader(
            document: file.document, header: file.layer("Header"), title: file.layer("Screen/Title"),
            list: file.layer("List")
        )
    }
}
