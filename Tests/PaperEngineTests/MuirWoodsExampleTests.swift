import PaperEngine
import PaperFixtures
import PaperGallery
import PaperModel
import Testing

@Suite struct MuirWoodsExampleTests {
    @Test func tappingTheForecastClearsTheTrailAndBackAgain() throws {
        let example = SampleDocuments.muirWoods()
        let runtime = Runtime(document: example.package.document)
        runtime.requestHandler = { _ in Issue.record("The sample forecast must stay offline") }
        func scene() throws -> SceneUse { try #require(runtime.resolved.find(example.forest)?.scene) }
        func text(_ id: LayerID) -> Value? { runtime.resolved.find(id)?.value(.text) }
        func tap(_ point: Point2) {
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1.0 / 60)
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1.0 / 60)
        }

        runtime.tick(dt: 0)
        let morning = try scene()
        #expect(text(example.temperature) == .text("52°"))
        #expect(text(example.conditions) == .text("Morning fog"))
        #expect(example.package.assets[morning.value("environment").textValue]?.isEmpty == false)
        tap(Point2(x: 201, y: 808))
        #expect(text(example.hour) == .text("2 PM"))
        #expect(text(example.temperature) == .text("67°"))
        #expect(text(example.conditions) == .text("Sunny"))
        #expect(text(example.hint) == .text("Tap for morning"))
        runtime.advance(seconds: 0.8)
        let midway = try scene()
        runtime.advance(seconds: 1)
        let afternoon = try scene()
        #expect(morning.number("fogDensity") > midway.number("fogDensity"))
        #expect(midway.number("fogDensity") > afternoon.number("fogDensity"))
        #expect(afternoon.number("sunShafts") > morning.number("sunShafts"))
        #expect(afternoon.number("cameraDistance") < morning.number("cameraDistance"))
        #expect(try #require(afternoon.object("Firs")).number("sway") > #require(morning.object("Firs")).number("sway"))

        tap(Point2(x: 201, y: 420))
        runtime.advance(seconds: 1.8)
        #expect(text(example.hour) == .text("8 AM"))
        #expect(try scene().number("fogDensity") == morning.number("fogDensity"))
    }

    @Test func lookingAroundPreservesTheForecast() throws {
        let example = SampleDocuments.muirWoods()
        let runtime = Runtime(document: example.package.document)
        func camera() throws -> SceneUse { try #require(runtime.resolved.find(example.forest)?.scene) }
        runtime.tick(dt: 0)
        let start = try camera()
        runtime.send(.touchDown(Point2(x: 120, y: 400)))
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchMoved(Point2(x: 240, y: 460)))
        runtime.advance(seconds: 0.2)
        #expect(try camera().number("cameraYaw") > start.number("cameraYaw") + 5)
        runtime.send(.touchUp(Point2(x: 240, y: 460)))
        runtime.setDevice("motion.available", .bool(true))
        runtime.setDevice("motion.pitch", .number(15))
        runtime.advance(seconds: 0.8)
        #expect(try abs(camera().number("cameraYaw") - start.number("cameraYaw")) < 0.01)
        #expect(try camera().number("cameraPitch") > start.number("cameraPitch") + 2)
        #expect(runtime.resolved.find(example.hour)?.value(.text) == .text("8 AM"))

        runtime.send(.touchBegan(id: 0, Point2(x: 150, y: 400)))
        runtime.send(.touchBegan(id: 1, Point2(x: 250, y: 400)))
        runtime.tick(dt: 1.0 / 60)
        runtime.send(.touchChanged(id: 1, Point2(x: 310, y: 400)))
        runtime.advance(seconds: 0.2)
        #expect(try camera().number("cameraDistance") < start.number("cameraDistance") - 1)
    }
}
