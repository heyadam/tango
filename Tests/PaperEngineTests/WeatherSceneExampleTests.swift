import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery
import PaperFixtures

/// The Weather in 3D example does what it says: a tab in the dock brings its weather and its
/// city, a drag on the sky orbits the scene, and a tap on the hourly card brings up the
/// five-day sheet.
@Suite struct WeatherSceneExampleTests {
    typealias W = SampleDocuments.WeatherScene
    let frame = 1.0 / 60.0

    func start() -> (W, Runtime) {
        let example = SampleDocuments.weatherScene()
        let runtime = Runtime(document: example.document)
        runtime.advance(seconds: 1)
        return (example, runtime)
    }

    func scene(_ runtime: Runtime, _ example: W) -> SceneUse { runtime.resolved.find(example.stage)!.scene! }
    func object(_ id: String, _ runtime: Runtime, _ example: W) -> SceneObject { scene(runtime, example).object(id)! }
    func text(_ runtime: Runtime, _ id: LayerID) -> Value? { runtime.resolved.find(id)?.value(.text) }

    /// The middle of a view on the screen.
    func middle(of id: LayerID, _ runtime: Runtime) -> Point2 {
        let view = runtime.resolved.find(id)!
        let point = CGPoint(x: view.size.width / 2, y: view.size.height / 2).applying(runtime.resolved.transform(toRootFrom: id)!)
        return Point2(x: point.x, y: point.y)
    }

    func tap(_ runtime: Runtime, _ point: Point2) {
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
    }

    @Test func itOpensOnTheSun() {
        let (example, runtime) = start()
        #expect(text(runtime, example.city) == .text("San Francisco"))
        #expect(text(runtime, example.temperature) == .text("72°"))
        #expect(text(runtime, example.condition) == .text("Golden Sun"))
        #expect(object(W.orb, runtime, example).number("emission") > 4)
        #expect([W.heroCloud, W.backCloud, W.wisp].allSatisfy { object($0, runtime, example).shape == .cloud })
        #expect(runtime.resolved.find(example.sky)?.shader != nil)
    }

    @Test func stormLightsTheAirAroundTheFlash() {
        let (example, runtime) = start()
        func spill() -> Double { object("Flash", runtime, example).number("intensity") }
        #expect(spill() == 0)
        tap(runtime, middle(of: example.tabs[1], runtime))
        var peak = spill()
        for _ in 0..<30 {
            runtime.tick(dt: frame)
            peak = max(peak, spill())
        }
        #expect(peak > 0)
        runtime.advance(seconds: 1)
        #expect(spill() == 0)
    }

    @Test func eachTabBringsItsWeather() {
        for (index, mode) in W.modes.enumerated().reversed() {
            let (example, runtime) = start()
            tap(runtime, middle(of: example.tabs[index], runtime))
            runtime.advance(seconds: 2)
            #expect(text(runtime, example.city) == .text(mode.city))
            #expect(text(runtime, example.temperature) == .text(mode.temperature))
            #expect(text(runtime, example.condition) == .text(mode.condition))
            // The pill slides behind the chosen tab.
            let pill = runtime.resolved.find(example.pill)!, tab = runtime.resolved.find(example.tabs[index])!
            #expect(abs(pill.position.x - tab.position.x) < 2, "\(mode.tab): pill at \(pill.position.x), tab at \(tab.position.x)")
            let orb = object(W.orb, runtime, example).number("emission")
            switch index {
            case 1: #expect(orb < 1)
            default: #expect(orb > 3)
            }
        }
    }

    @Test func aDragOnTheSkyOrbitsTheScene() {
        let (example, runtime) = start()
        let before = scene(runtime, example).number("cameraYaw")
        let from = Point2(x: 200, y: 260)
        runtime.send(.touchDown(from))
        runtime.tick(dt: frame)
        for step in 1...20 {
            runtime.send(.touchMoved(Point2(x: from.x - 6 * Double(step), y: from.y)))
            runtime.tick(dt: frame)
        }
        runtime.advance(seconds: 0.6)
        #expect(scene(runtime, example).number("cameraYaw") > before + 8)
        runtime.send(.touchUp(Point2(x: from.x - 120, y: from.y)))
        runtime.advance(seconds: 3)
        #expect(abs(scene(runtime, example).number("cameraYaw")) < 4)
    }

    @Test func aTapOnTheHourlyCardBringsUpTheSheet() {
        let (example, runtime) = start()
        func sheetY() -> Double { runtime.resolved.find(example.sheet)!.position.y }
        #expect(sheetY() >= 874)
        tap(runtime, middle(of: example.hourly, runtime))
        runtime.advance(seconds: 1.5)
        #expect(sheetY() < 874 - 300)
        #expect(runtime.resolved.find(example.scrim)!.opacity > 0.5)
        // A tap on the dimmed scrim, above the sheet, puts it away.
        tap(runtime, Point2(x: 201, y: 120))
        runtime.advance(seconds: 1.5)
        #expect(sheetY() >= 874)
    }

    @Test func itNeedsNoAssets() throws {
        let item = try #require(Gallery.items.first { $0.id == "forecast" })
        #expect(item.package().assets.isEmpty)
        func scenes(_ layer: Layer) -> [SceneUse] { (layer.scene.map { [$0] } ?? []) + layer.children.flatMap(scenes) }
        #expect(scenes(item.make().screen).flatMap(\.objects).compactMap(\.model).isEmpty)
    }
}
