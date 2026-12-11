import PaperGallery
import PaperModel

extension SampleDocuments {
    public struct TahoeSnow {
        public let document: Document
        public let mountain, temperature, total, conditions, source: LayerID
        public let basin, chart, snow: LayerID
    }

    public static func tahoeSnow() -> TahoeSnow {
        let file = ExampleFile("snow")
        return TahoeSnow(
            document: file.document, mountain: file.layer("Mountain"), temperature: file.layer("Temperature"),
            total: file.layer("Total"), conditions: file.layer("Conditions"), source: file.layer("As of"),
            basin: file.layer("Alpine basin"), chart: file.layer("Hourly snow"), snow: file.layer("Flurries")
        )
    }
}
