import Foundation
import Testing
import PaperModel
import PaperEngine
import PaperGallery
import PaperFixtures

@Suite struct TahoeDriveExampleTests {
    func tap(_ runtime: Runtime, x: Double = 201, y: Double) {
        let point = Point2(x: x, y: y)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1.0 / 60)
    }

    @Test func phoneTiltMovesTheCameraAndReturnsToRest() throws {
        let example = SampleDocuments.tahoeDrive()
        let runtime = Runtime(document: example.document)
        func camera() throws -> Point2 {
            let value = try #require(runtime.resolved.find(example.terrain)?.shader?.values["camera"])
            return value.pointValue
        }
        runtime.tick(dt: 0)
        #expect(runtime.capabilities.contains(.motion))
        #expect(try camera() == Point2(x: 0, y: 0))
        tap(runtime, x: 102, y: 196) // Stop snowfall so the camera can settle to idle.
        runtime.setDevice("motion.available", .bool(true))
        runtime.setDevice("motion.roll", .number(18))
        runtime.setDevice("motion.pitch", .number(-12))
        runtime.advance(seconds: 0.05)
        let moving = try camera()
        #expect(runtime.settle(within: 2))
        let tilted = try camera()
        #expect(moving.x > 0 && moving.x < tilted.x && tilted.x <= 60)
        #expect(moving.y < 0 && moving.y > tilted.y && tilted.y >= -57)
        runtime.setDevice("motion.roll", .number(0))
        runtime.setDevice("motion.pitch", .number(0))
        #expect(runtime.settle(within: 2))
        #expect(try camera() == Point2(x: 0, y: 0))
    }

    @Test func previewArrivesAndCanRestartImmediately() throws {
        let example = SampleDocuments.tahoeDrive()
        let runtime = Runtime(document: example.document)
        func progress() -> Value? { runtime.resolved.find(example.terrain)?.shader?.values["progress"] }
        func distance() -> Value? { runtime.resolved.find(example.distance)?.value(.text) }
        runtime.tick(dt: 0)
        let start = try #require(runtime.resolved.find(example.coupe)?.scene)
        #expect(start.object("Coachwork")?.materialID == "Pearl")
        #expect(distance() == .text("0.4 mi"))
        tap(runtime, y: 800)
        func light() -> Value? { runtime.resolved.find(example.terrain)?.shader?.values["night"] }
        #expect(light() == .number(0))
        runtime.advance(seconds: 7)
        #expect(distance() == .text("3.1 mi"))
        let bend = try #require(runtime.resolved.find(example.coupe)?.scene)
        #expect(bend.number("cameraYaw") != start.number("cameraYaw"))
        #expect(bend.number("lightIntensity") < start.number("lightIntensity"))
        let halfway = try #require(progress()?.numberValue)
        #expect(abs(halfway - 0.5) < 0.01)
        let dusk = try #require(light()?.numberValue)
        #expect(dusk > 0.25 && dusk < 0.75)
        runtime.advance(seconds: 6.8)
        #expect(distance() != .text("Arrived"))
        runtime.advance(seconds: 0.3)
        #expect(light() == .number(1))
        #expect(distance() == .text("Arrived"))
        #expect(progress() == .number(1))
        // At rest, the projected road ends at y ≈ 450. Leave room for the parked coupe.
        let flag = try #require(runtime.resolved.find(example.arrival))
        #expect((400...415).contains(flag.frame.maxY))
        #expect(runtime.resolved.find(example.duration)?.value(.text) == .text("0 min"))
        tap(runtime, y: 800)
        #expect(progress() == .number(0))
        #expect(distance() == .text("0.4 mi"))
        tap(runtime, y: 800)
        runtime.advance(seconds: 2)
        #expect(distance() == .text("5.3 mi"))
        #expect(light() == .number(0))
    }

    @Test func manualLightingHoldsThroughTheDriveUntilReset() {
        let example = SampleDocuments.tahoeDrive()
        let runtime = Runtime(document: example.document)
        func light() -> Value? { runtime.resolved.find(example.terrain)?.shader?.values["night"] }
        runtime.tick(dt: 0)
        tap(runtime, x: 360, y: 199)
        runtime.advance(seconds: 3)
        #expect(light() == .number(1))
        tap(runtime, y: 800)
        runtime.advance(seconds: 2)
        #expect(light() == .number(1))
        tap(runtime, x: 360, y: 199)
        runtime.advance(seconds: 11)
        #expect(light() == .number(0))
        tap(runtime, y: 800)
        tap(runtime, y: 800)
        runtime.advance(seconds: 12)
        #expect(light() == .number(1))
    }

    @Test func snowDriftsAndCanBeStoppedAndRestarted() throws {
        let example = SampleDocuments.tahoeDrive()
        let runtime = Runtime(document: example.document)
        func input(_ name: String) -> Value? {
            runtime.resolved.find(example.snowfall)?.shader?.values[name]
        }
        runtime.advance(seconds: 0.2)
        let first = try #require(input("elapsed"))
        runtime.advance(seconds: 0.2)
        #expect(input("elapsed") != first)
        #expect(input("amount") == .number(1))
        tap(runtime, x: 102, y: 196)
        #expect(runtime.settle(within: 1))
        #expect(input("amount") == .number(0))
        let stopped = input("elapsed")
        runtime.advance(seconds: 0.2)
        #expect(input("elapsed") == stopped)
        tap(runtime, x: 102, y: 196)
        runtime.advance(seconds: 0.6)
        #expect(input("amount") == .number(1))
        #expect(input("elapsed") != stopped)
    }

    @Test func galleryComparesRecordedReportsOffline() {
        let example = SampleDocuments.tahoeDrive()
        let runtime = Runtime(document: example.document)
        runtime.requestHandler = { _ in Issue.record("Gallery requested the network") }
        func cloud() -> Value? { runtime.resolved.find(example.terrain)?.shader?.values["cloud"] }
        func weather() -> Value? { runtime.resolved.find(example.conditions)?.value(.text) }
        runtime.tick(dt: 0)
        #expect(weather() == .text("43°F  ·  Clear  ·  S 13 mph"))
        tap(runtime, y: 730)
        #expect(weather() == .text("35°F  ·  Cloudy  ·  S 13 mph"))
        runtime.advance(seconds: 1)
        #expect(cloud() == .number(1))
        tap(runtime, y: 730)
        runtime.advance(seconds: 1)
        #expect(cloud() == .number(0))
        #expect(weather() == .text("43°F  ·  Clear  ·  S 13 mph"))
    }

    @Test func liveCopyRefreshesOnDemandAndRetainsLastReport() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let document = try DocumentPackage(contentsOf: root.appendingPathComponent("Examples/TahoeLive.tango")).document
        let runtime = Runtime(document: document)
        var requests: [NetworkRequest] = []
        runtime.requestHandler = { requests.append($0) }
        func text(_ name: String) -> String? {
            guard let id = document.screen.flattened.first(where: { $0.name == name })?.id else { return nil }
            return runtime.resolved.find(id)?.value(.text).textValue
        }
        let flakes = try #require(document.screen.flattened.first { $0.name == "Snowfall" })
        func snowfall() -> Value? { runtime.resolved.find(flakes.id)?.shader?.values["amount"] }
        runtime.tick(dt: 0)
        #expect(requests.isEmpty)
        tap(runtime, y: 730)
        let dry = #"[{"icaoId":"KTVL","temp":6,"obsTime":1797022380,"cover":"CLR"}]"#
        let first = try #require(requests.first)
        runtime.complete(first.id, with: NetworkResponse(status: 200, body: Data(dry.utf8)))
        runtime.advance(seconds: 1)
        #expect(snowfall() == .number(0))
        tap(runtime, y: 730)
        let request = try #require(requests.last)
        #expect(request.url == "https://aviationweather.gov/api/data/metar?ids=KTVL&format=json")
        #expect(text("Observation")?.hasPrefix("Updating") == true)
        let report = #"[{"icaoId":"KTVL","temp":0,"obsTime":1797022380,"wdir":90,"wspd":10,"wxString":"-SN"}]"#
        runtime.complete(request.id, with: NetworkResponse(status: 200, body: Data(report.utf8)))
        runtime.advance(seconds: 1)
        #expect(snowfall() == .number(1))
        #expect(text("Conditions") == "32°F  ·  Snow  ·  E 12 mph")
        for response in [NetworkResponse(status: 0, error: "Offline"), NetworkResponse(status: 200, body: Data("[]".utf8))] {
            tap(runtime, y: 730)
            runtime.complete(try #require(requests.last).id, with: response)
            runtime.advance(seconds: 1)
            #expect(snowfall() == .number(1))
            #expect(text("Conditions") == "32°F  ·  Snow  ·  E 12 mph")
            #expect(text("Observation") == "Failed · 2026-12-11 20:53 UTC")
        }
    }
}
