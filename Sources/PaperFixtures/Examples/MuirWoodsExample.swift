import PaperGallery
import PaperModel

extension SampleDocuments {
    public struct MuirWoods {
        public let package: DocumentPackage
        public let forest, temperature, conditions, hour, hint: LayerID
    }

    public static func muirWoods() -> MuirWoods {
        let file = ExampleFile("muir")
        return MuirWoods(
            package: file.package, forest: file.layer("Wildwood"),
            temperature: file.layer("Temperature"), conditions: file.layer("Conditions"),
            hour: file.layer("Hour"), hint: file.layer("Hint")
        )
    }
}
