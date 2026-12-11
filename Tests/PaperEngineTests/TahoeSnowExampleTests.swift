import Foundation
import Testing
import PaperEngine
import PaperFixtures
import PaperGallery
import PaperModel

@Suite struct TahoeSnowExampleTests {
    private func tap(_ runtime: Runtime, _ x: Double, _ y: Double) {
        let point = Point2(x: x, y: y)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1.0 / 60)
    }

    @Test func comparesThreeResortsAndBothWindowsOffline() throws {
        let example = SampleDocuments.tahoeSnow()
        let runtime = Runtime(document: example.document)
        runtime.requestHandler = { _ in Issue.record("The gallery must work offline") }
        func text(_ id: LayerID) -> String? { runtime.resolved.find(id)?.value(.text).textValue }
        func bars() -> [String: Value]? { runtime.resolved.find(example.chart)?.shader?.values }
        runtime.tick(dt: 0)
        #expect(text(example.mountain) == "Palisades Tahoe")
        #expect(text(example.conditions) == "Heavy snow")
        #expect(text(example.total) == "10.6 in")
        #expect(text(example.source)?.contains("Archive") == true)
        let first = try #require(bars())
        #expect(first.count == 12) // Two hours per point.
        tap(runtime, 100, 708)
        runtime.advance(seconds: 2)
        #expect(runtime.resolved.find(example.basin)?.shader?.values["eye"] == .point(Point2(x: 352, y: 777)))
        #expect(text(example.mountain) == "Heavenly")
        #expect(text(example.temperature) == "10°")
        #expect(text(example.total) == "2.7 in")
        #expect(bars() != first)
        tap(runtime, 333, 757)
        #expect(text(example.mountain) == "Northstar")
        #expect(text(example.total) == "5.0 in")
        let past = bars()
        tap(runtime, 319, 483)
        #expect(text(example.total) == "9.3 in")
        #expect(bars() != past)
        tap(runtime, 102, 655)
        #expect(text(example.total) == "13.3 in")
        tap(runtime, 224, 485)
        tap(runtime, 307, 82)
        #expect(text(example.temperature) == "-9°")
        #expect(text(example.total) == "26.9 cm")
        tap(runtime, 360, 84)
        runtime.advance(seconds: 1)
        #expect(runtime.resolved.find(example.basin)?.shader?.values["night"] == .number(1))
        #expect(runtime.resolved.find(example.snow)?.shader?.values["amount"] == .number(0.92))
    }

    @Test func fastTravelClimbsAboveTheLakeAndDivesAtTheDestination() throws {
        let example = SampleDocuments.tahoeSnow()
        let runtime = Runtime(document: example.document)
        let blur = try #require(example.document.screen.flattened.first { $0.name == "Zoom blur" })
        func input(_ key: String) -> Value? {
            runtime.resolved.find(example.basin)?.shader?.values[key]
        }
        func zoom() throws -> Double {
            try #require(runtime.resolved.find(blur.id)?.shader?.values["zoom"]).numberValue
        }
        runtime.tick(dt: 0)
        tap(runtime, 98, 759)
        runtime.advance(seconds: 0.28)
        #expect(try #require(input("eye")).pointValue.x == 201)
        #expect(try #require(input("altitude")).numberValue > 245)
        #expect(try #require(input("lens")).numberValue < 375)
        #expect(try zoom() > 0.7)

        runtime.advance(seconds: 0.58)
        #expect(input("center") == .point(Point2(x: 0, y: 0)))
        #expect(input("departure") != input("beacon"))
        #expect(try zoom() < 0.001)
        runtime.advance(seconds: 0.69)
        #expect(try #require(input("eye")).pointValue.x == 505)
        #expect(try zoom() > 0.7)
        runtime.advance(seconds: 0.4)
        #expect(input("eye") == .point(Point2(x: 505, y: 850)))
        #expect(input("lens") == .number(410))
        #expect(input("flight") == .number(0))
        #expect(try zoom() == 0)
    }

    @Test func changingDestinationDuringDescentReversesTheZoom() throws {
        let example = SampleDocuments.tahoeSnow()
        let runtime = Runtime(document: example.document)
        func flight() throws -> Double {
            try #require(runtime.resolved.find(example.basin)?.shader?.values["flight"]).numberValue
        }
        runtime.tick(dt: 0)
        tap(runtime, 98, 759)
        runtime.advance(seconds: 1.6)
        let descending = try flight()
        tap(runtime, 98, 708)
        #expect(try abs(flight() - descending) < 0.05)
        runtime.advance(seconds: 0.2)
        #expect(try flight() > descending)
        runtime.advance(seconds: 1.8)
        #expect(try flight() == 0)
        #expect(runtime.resolved.find(example.basin)?.shader?.values["eye"] == .point(Point2(x: 352, y: 777)))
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
