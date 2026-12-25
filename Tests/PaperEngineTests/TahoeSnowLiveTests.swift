import Foundation
import Testing
import PaperEngine
import PaperModel

@Suite struct TahoeSnowLiveTests {
    private func tap(_ runtime: Runtime, _ x: Double, _ y: Double) {
        let point = Point2(x: x, y: y)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1.0 / 60)
    }

    @Test func liveTotalsUseCompletedHoursAndRetainTheLastCompleteComparison() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("Examples/TahoeSnowLive.tango")
        let document = try DocumentPackage(contentsOf: file).document
        let runtime = Runtime(document: document)
        var requests: [NetworkRequest] = []
        runtime.requestHandler = { requests.append($0) }
        func text(_ name: String) -> String? {
            guard let layer = document.screen.flattened.first(where: { $0.name == name }) else { return nil }
            return runtime.resolved.find(layer.id)?.value(.text).textValue
        }
        runtime.tick(dt: 0)
        let request = try #require(requests.first)
        #expect(request.url.hasPrefix("https://api.open-meteo.com/v1/forecast?"))
        #expect(text("As of")?.contains("Updating") == true)
        // 15 minutes into the current hour. Include its preceding snow and exclude the next hour.
        let hour = 1_771_340_400
        let times = (-23...24).map { hour + $0 * 3600 }
        let points = [(39.19, -120.27), (38.935, -119.9), (39.254, -120.128)]
        let rows: [[String: Any]] = points.enumerated().map { index, point in
            var snow = Array(repeating: 0, count: 48)
            snow[23] = 1 + index
            snow[24] = 6 + index
            return [
                "latitude": point.0, "longitude": point.1, "utc_offset_seconds": -28800,
                "current_units": ["temperature_2m": "°F"], "hourly_units": ["snowfall": "inch"],
                "current": ["time": hour + 900, "temperature_2m": 24 + index, "apparent_temperature": 20,
                            "wind_speed_10m": 8, "weather_code": 0, "cloud_cover": 0, "is_day": 1],
                "hourly": ["time": times, "snowfall": snow]
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: rows)
        runtime.complete(request.id, with: NetworkResponse(status: 200, body: data))
        runtime.advance(seconds: 0.6)
        #expect(text("As of")?.contains("7:15 AM PT") == true)
        #expect(text("Conditions") == "Clear")
        #expect(text("Total") == "1.0 in")
        tap(runtime, 125, 707)
        #expect(text("Total") == "2.0 in")
        tap(runtime, 323, 480)
        #expect(text("Total") == "7.0 in")
        for failure in [NetworkResponse(status: 0, error: "Offline"),
                        NetworkResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [rows[0]]))] {
            tap(runtime, 360, 81)
            #expect(text("As of")?.contains("Updating") == true)
            runtime.complete(try #require(requests.last).id, with: failure)
            runtime.tick(dt: 0)
            #expect(text("As of")?.hasPrefix("Refresh failed") == true)
            #expect(text("Total") == "7.0 in")
        }
        tap(runtime, 320, 758)
        #expect(text("Total") == "8.0 in")
        #expect(text("Temperature") == "26°")
        #expect(requests.count == 3)
    }
}
