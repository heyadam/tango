import PaperGallery
import PaperModel

extension SampleDocuments {
    public struct TahoeDrive {
        public let coupe: LayerID
        public let document: Document
        public let distance: LayerID
        public let duration: LayerID
        public let terrain: LayerID
        public let arrival: LayerID
        public let snowfall: LayerID
        public let conditions: LayerID
    }

    public static func tahoeDrive() -> TahoeDrive {
        let file = ExampleFile("tahoe")
        return TahoeDrive(
            coupe: file.layer("Coupe"),
            document: file.document, distance: file.layer("Distance"),
            duration: file.layer("Duration"), terrain: file.layer("West shore"),
            arrival: file.layer("Arrival"), snowfall: file.layer("Snowfall"), conditions: file.layer("Conditions")
        )
    }
}
