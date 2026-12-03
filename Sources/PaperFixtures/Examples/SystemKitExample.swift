import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Settings from the Shelf example (`kit`), with what its tests reach for.
    public struct SystemKit {
        public let document: Document
        public let form: LayerID
        public let bar: LayerID
        public let alert: LayerID
        public let signOut: LayerID
        public let airplane: LayerID
        public let tabs: LayerID
    }

    public static func systemKit() -> SystemKit {
        let file = ExampleFile("kit")
        return SystemKit(
            document: file.document, form: file.layer("Form"), bar: file.layer("Large Title Bar"),
            alert: file.layer("Alert"), signOut: file.layer("Sign Out Row"),
            airplane: file.layer("Airplane Mode Row"), tabs: file.layer("Tab Bar")
        )
    }
}
