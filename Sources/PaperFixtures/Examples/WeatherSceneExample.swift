import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Weather in 3D example (`forecast`), with what its tests reach for.
    public struct WeatherScene {
        public let document: Document
        /// The files the document uses by asset name (none: everything is drawn).
        public let assets: [String: Data]
        /// The scene view the weather is drawn in.
        public let stage: LayerID
        /// The sky behind everything: a shader view.
        public let sky: LayerID
        /// The dock's three tabs, Sun, Storm and Snow, in order.
        public let tabs: [LayerID]
        /// The pill that slides behind the chosen tab.
        public let pill: LayerID
        public let city: LayerID
        public let temperature: LayerID
        public let condition: LayerID
        /// The hourly card; a tap on it brings up the forecast sheet.
        public let hourly: LayerID
        public let sheet: LayerID
        public let scrim: LayerID
        /// The script that runs the weather.
        public let brain: NodeID

        /// The ids of the things in the scene, which name their ports.
        public static let orb = "fba4991e", heroCloud = "9292e5ae", backCloud = "f051896c", wisp = "24645c8f"
        public static let lightning = "20adbe59", rain = "33601d14", snow = "6471564a", motes = "5c74dba4"

        public struct Mode: Sendable {
            public let tab: String, city: String, temperature: String, condition: String
        }
        /// The three weathers, as the dock and the Weather Brain script have them.
        public static let modes: [Mode] = [
            Mode(tab: "Tab Sun", city: "San Francisco", temperature: "72°", condition: "Golden Sun"),
            Mode(tab: "Tab Storm", city: "Tokyo", temperature: "58°", condition: "Thunderstorm"),
            Mode(tab: "Tab Snow", city: "Reykjavik", temperature: "26°", condition: "Arctic Snow · Aurora"),
        ]
    }

    public static func weatherScene() -> WeatherScene {
        let file = ExampleFile("forecast")
        return WeatherScene(
            document: file.document, assets: file.package.assets,
            stage: file.layer("Weather 3D Scene"), sky: file.layer("Sky Shader"),
            tabs: WeatherScene.modes.map { file.layer($0.tab) }, pill: file.layer("Active Pill"),
            city: file.layer("City Name"), temperature: file.layer("Hero Temp"), condition: file.layer("Condition Label"),
            hourly: file.layer("Hourly Glass Card"), sheet: file.layer("Forecast Sheet"), scrim: file.layer("Sheet Scrim"),
            brain: file.node("Weather Brain", kind: "javascript")
        )
    }
}
