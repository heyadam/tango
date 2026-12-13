import PaperGallery
import PaperModel

extension SampleDocuments {
    public struct FlightTracker {
        public let airliner: LayerID
        public let package: DocumentPackage
        public let earth, timeline, flight, countdown, speed, distance, transport: LayerID
        public let journey, controls, deck: LayerID
    }

    public static func flightTracker() -> FlightTracker {
        let file = ExampleFile("flight")
        return FlightTracker(
            airliner: file.layer("Airliner"),
            package: file.package, earth: file.layer("Earth"), timeline: file.layer("Timeline"),
            flight: file.layer("Flight number"), countdown: file.layer("Countdown"),
            speed: file.layer("Speed"), distance: file.layer("Distance"), transport: file.layer("Transport"),
            journey: file.layer("Journey"), controls: file.layer("Controls"), deck: file.layer("Flight deck")
        )
    }
}
