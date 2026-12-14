import PaperGallery
import Testing
import PaperModel
import PaperFixtures
import PaperEngine

@Suite struct FlightTrackerExampleTests {
    private let example = SampleDocuments.flightTracker()
    private let frame = 1.0 / 60

    private func tap(_ runtime: Runtime, _ x: Double, _ y: Double) {
        let point = Point2(x: x, y: y)
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
    }

    @Test func scrubThroughTheConnectionAndReplayOffline() throws {
        let runtime = Runtime(document: example.package.document)
        runtime.requestHandler = { _ in Issue.record("The replay must stay offline") }
        func value(_ id: LayerID, _ property: LayerProperty = .text) -> String? {
            runtime.resolved.find(id)?.value(property).textValue
        }
        func progress(_ id: LayerID) -> Value? { runtime.resolved.find(id)?.shader?.values["progress"] }
        runtime.tick(dt: frame)
        let texture = try #require(runtime.resolved.find(example.earth)?.shader?.values["geography"])
        #expect(example.package.assets[texture.textValue]?.isEmpty == false)
        #expect(value(example.flight)?.contains("TP 236") == true)
        runtime.send(.touchDown(Point2(x: 156, y: 701)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 250, y: 701)))
        runtime.tick(dt: frame)
        #expect(value(example.countdown) == "2h in Lisbon")
        #expect(runtime.resolved.find(example.airliner)?.opacity == 0)
        #expect(value(example.speed) == "0 km/h")
        #expect(progress(example.earth) == .number(1))
        runtime.send(.touchUp(Point2(x: 250, y: 701)))
        runtime.tick(dt: frame)
        tap(runtime, 299, 701)
        #expect(value(example.flight)?.contains("TP 942") == true)
        #expect(progress(example.earth) == .number(1.5))
        #expect(progress(example.timeline) == progress(example.earth))
        tap(runtime, 348, 701)
        #expect(value(example.countdown) == "Arrived in Geneva")
        #expect(value(example.distance) == "0 km")
        #expect(value(example.transport, .symbol) == "arrow.counterclockwise")
        tap(runtime, 338, 651)
        runtime.advance(seconds: 0.5)
        let started = try #require(progress(example.earth)).numberValue
        #expect(started > 0 && started < 0.05)
        tap(runtime, 338, 651)
        let paused = progress(example.earth)
        runtime.advance(seconds: 0.3)
        #expect(progress(example.earth) == paused)
    }

    @Test func orbitAndFollowTheAircraft() throws {
        let runtime = Runtime(document: example.package.document)
        func input(_ name: String) -> Value? { runtime.resolved.find(example.earth)?.shader?.values[name] }
        runtime.tick(dt: frame)
        let start = try #require(input("center")).pointValue
        runtime.send(.touchDown(Point2(x: 140, y: 370)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 240, y: 370)))
        runtime.tick(dt: frame)
        #expect(try #require(input("center")).pointValue.x < start.x - 25)
        runtime.send(.touchUp(Point2(x: 240, y: 370)))
        runtime.advance(seconds: 1.6)
        #expect(abs((try #require(input("center"))).pointValue.x - start.x) < 0.1)
        tap(runtime, 323, 573)
        runtime.advance(seconds: 1.5)
        #expect(try #require(input("radius")).numberValue > 730)
        let chase = try #require(runtime.resolved.find(example.airliner)?.scene)
        #expect(chase.object("Cabin")?.parentID == "Airliner")
        #expect(chase.number("cameraPitch") < 45)
        let west = try #require(input("center")).pointValue
        runtime.send(.touchDown(Point2(x: 140, y: 370)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 240, y: 404)))
        runtime.tick(dt: frame)
        let orbit = try #require(input("orbit")).pointValue
        #expect(orbit.x > 1 && orbit.y > 0)
        let turned = try #require(runtime.resolved.find(example.airliner)?.scene)
        #expect(abs(turned.number("cameraYaw") - chase.number("cameraYaw")) > 45)
        #expect(abs((try #require(input("center"))).pointValue.x - west.x) < 0.1)
        runtime.send(.touchUp(Point2(x: 240, y: 404)))
        runtime.advance(seconds: 1.5)
        #expect(abs((try #require(input("orbit"))).pointValue.x) < 0.01)
        tap(runtime, 300, 701)
        runtime.advance(seconds: 0.1)
        #expect(try #require(input("center")).pointValue.x > west.x + 40)
    }

    @Test func tapForFullViewKeepsPlayingAndReleasesHiddenControls() throws {
        let runtime = Runtime(document: example.package.document)
        func input(_ key: String) throws -> Double {
            try #require(runtime.resolved.find(example.earth)?.shader?.values[key]).numberValue
        }
        let panels = [example.journey, example.controls, example.deck]
        runtime.tick(dt: frame)
        tap(runtime, 338, 651)
        runtime.advance(seconds: 1.8)
        #expect(try input("cinema") == 0)
        let start = try input("progress")
        tap(runtime, 185, 365)
        runtime.advance(seconds: 0.12)
        let opening = try input("cinema")
        #expect(opening > 0 && opening < 1)
        runtime.advance(seconds: 1)
        #expect(try input("cinema") > 0.99)
        #expect(try input("progress") > start)
        for panel in panels { #expect(runtime.resolved.find(panel)?.opacity == 0) }

        // Drag over the hidden timeline. A pan must neither seek nor exit.
        runtime.send(.touchDown(Point2(x: 150, y: 701)))
        runtime.tick(dt: frame)
        runtime.send(.touchMoved(Point2(x: 300, y: 701)))
        runtime.tick(dt: frame)
        let orbit = try #require(runtime.resolved.find(example.earth)?.shader?.values["orbit"])
        #expect(orbit.pointValue.x > 1)
        runtime.send(.touchUp(Point2(x: 300, y: 701)))
        runtime.advance(seconds: 0.3)
        #expect(try input("cinema") > 0.99)
        #expect(try input("progress") < 1)
        // Tapping where Pause used to be restores the instruments.
        let progress = try input("progress")
        tap(runtime, 338, 651)
        runtime.advance(seconds: 1.3)
        for panel in panels { #expect(try #require(runtime.resolved.find(panel)).opacity > 0.99) }
        #expect(try input("progress") > progress)
        #expect(try input("closeup") > 0.97)
    }

    @Test func phoneTiltTurnsTheGlobeAndOrbitsTheJet() throws {
        let runtime = Runtime(document: example.package.document)
        func point(_ name: String) throws -> Point2 {
            try #require(runtime.resolved.find(example.earth)?.shader?.values[name]).pointValue
        }
        func tilt(_ roll: Double, _ pitch: Double) {
            runtime.setDevice("motion.roll", .number(roll))
            runtime.setDevice("motion.pitch", .number(pitch))
            runtime.tick(dt: frame)
        }
        runtime.tick(dt: frame)
        #expect(runtime.capabilities.contains(.motion))
        runtime.setDevice("motion.available", .bool(true))
        let start = try point("center")
        tilt(0.3, -0.3)
        #expect(try point("center") == start)
        tilt(15, 12)
        let first = try point("center")
        runtime.advance(seconds: 0.5)
        let held = try point("center")
        #expect(first.x > start.x && first.x < start.x + 3)
        #expect(held.x > start.x + 7 && held.y > start.y + 3)

        // Keep holding the phone at an angle through the camera change.
        tap(runtime, 323, 573)
        runtime.advance(seconds: 2)
        let target = try point("center")
        let right = try point("orbit")
        #expect(right.x > 0.5)
        tilt(-15, -12)
        runtime.advance(seconds: 0.5)
        let left = try point("orbit")
        #expect(left.x < -0.5 && left.y > right.y + 0.1)
        #expect(abs(try point("center").x - target.x) < 0.01)
        tilt(0, 0)
        runtime.advance(seconds: 0.6)
        #expect(abs(try point("orbit").x) < 0.005)
    }

    @Test func zoomChangesScaleGraduallyEvenWhenReversed() throws {
        let runtime = Runtime(document: example.package.document)
        func radius() throws -> Double {
            try #require(runtime.resolved.find(example.earth)?.shader?.values["radius"]).numberValue
        }
        runtime.tick(dt: frame)
        let start = try radius()
        var previous = start, largestRatio = 1.0
        let focus = Point2(x: 323, y: 573)
        // Reverse partway in, then go all the way in and back out.
        for index in 0..<315 {
            switch index {
            case 0, 34, 66, 186: runtime.send(.touchDown(focus))
            case 1, 35, 67, 187: runtime.send(.touchUp(focus))
            default: break
            }
            runtime.tick(dt: frame)
            let current = try radius()
            largestRatio = max(largestRatio, current / previous, previous / current)
            if index == 34 { #expect(current > 2 * start) }
            if index == 66 { #expect(current < 3 * start) }
            if index == 186 { #expect(current > 9 * start) }
            previous = current
        }
        // A 60 Hz frame should change magnification by less than five percent.
        #expect(largestRatio < 1.05)
        #expect(abs(previous - start) < 0.1)
    }

    @Test func playFollowsBothLegsAndPullsBackAtTheGates() throws {
        let runtime = Runtime(document: example.package.document)
        func shot() throws -> Double {
            try #require(runtime.resolved.find(example.earth)?.shader?.values["closeup"]).numberValue
        }
        runtime.tick(dt: frame)
        #expect(try shot() == 0)
        tap(runtime, 338, 651)
        runtime.advance(seconds: 0.35)
        let moving = try shot()
        #expect(moving > 0 && moving < 1)
        runtime.advance(seconds: 1.5)
        #expect(try shot() > 0.97)
        tap(runtime, 250, 701)
        #expect(try shot() == 0)
        tap(runtime, 299, 701)
        #expect(try shot() > 0.97)
        tap(runtime, 348, 701)
        #expect(try shot() == 0)
    }

    @Test func manualGlobeSelectionSurvivesPauseAndResume() throws {
        let runtime = Runtime(document: example.package.document)
        runtime.tick(dt: frame)
        tap(runtime, 338, 651)
        runtime.advance(seconds: 1.6)
        tap(runtime, 323, 573)
        tap(runtime, 338, 651)
        tap(runtime, 338, 651)
        runtime.advance(seconds: 1.8)
        let shot = try #require(runtime.resolved.find(example.earth)?.shader?.values["closeup"])
        #expect(shot.numberValue < 0.02)
    }
}
