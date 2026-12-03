import Foundation
import PaperModel
import PaperGallery

extension SampleDocuments {
    /// The Weather in 3D example (`forecast`), with what its tests reach for.
    public struct WeatherScene {
        public let document: Document
        /// The files the document uses by asset name: the lightning's model, `bolt.obj`.
        public let assets: [String: Data]
        /// The scene view the weather is drawn in.
        public let stage: LayerID
        /// The sky behind everything: a shader view.
        public let sky: LayerID
        /// The five days of the forecast, in order.
        public let days: [LayerID]
        /// The pill that slides behind the chosen day.
        public let pill: LayerID
        public let temperature: LayerID
        public let condition: LayerID
        public let range: LayerID
        /// The script that runs the weather.
        public let weather: NodeID

        /// The ids of the things in the scene, which name their ports.
        public static let sun = "sun", corona = "corona", cloud = "cloud", backCloud = "back", frontCloud = "front"
        public static let bolt = "bolt", rain = "rain", snow = "snow"
        /// The lightning's model in the example's assets.
        public static let boltModel = "bolt.obj"

        public struct Day: Sendable {
            public let name: String, symbol: String, condition: String, temperature: Int, high: Int, low: Int
        }
        /// The forecast, today first, as the example's Weather script and day columns have it.
        public static let forecast: [Day] = [
            Day(name: "Today", symbol: "cloud.sun.fill", condition: "Partly Cloudy", temperature: 72, high: 76, low: 54),
            Day(name: "Fri", symbol: "sun.max.fill", condition: "Sunny", temperature: 78, high: 81, low: 55),
            Day(name: "Sat", symbol: "cloud.rain.fill", condition: "Rain", temperature: 59, high: 62, low: 47),
            Day(name: "Sun", symbol: "cloud.bolt.rain.fill", condition: "Thunderstorms", temperature: 63, high: 66, low: 49),
            Day(name: "Mon", symbol: "cloud.snow.fill", condition: "Snow", temperature: 31, high: 34, low: 22),
        ]
    }

    public static func weatherScene() -> WeatherScene {
        let file = ExampleFile("forecast")
        return WeatherScene(
            document: file.document, assets: file.package.assets, stage: file.layer("Weather"), sky: file.layer("Sky"),
            // Each day's column is named for the day.
            days: WeatherScene.forecast.map { file.layer($0.name) }, pill: file.layer("Chosen"),
            temperature: file.layer("Temperature"), condition: file.layer("Condition"), range: file.layer("Range"),
            weather: file.node("Weather", kind: "javascript")
        )
    }
}
