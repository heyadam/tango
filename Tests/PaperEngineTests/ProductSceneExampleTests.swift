import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery
import PaperFixtures

/// The Product in 3D example does what its hint says.
@Suite struct ProductSceneExampleTests {
    let frame = 1.0 / 60.0

    func scene(_ runtime: Runtime, _ example: SampleDocuments.ProductScene) -> SceneUse {
        runtime.resolved.find(example.stage)!.scene!
    }

    @Test func aDragCirclesTheStatueAndLettingGoBringsItHome() {
        let example = SampleDocuments.productScene()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(scene(runtime, example).number("cameraYaw") == 0)
        #expect(scene(runtime, example).number("shadowSpan") > 0)
        #expect(!runtime.needsAnotherFrame)

        // A drag of 120 points to the right across the stage.
        let start = Point2(x: 140, y: 360)
        runtime.send(.touchDown(start))
        runtime.tick(dt: frame)
        for step in 1...24 {
            runtime.send(.touchMoved(Point2(x: start.x + Double(step) * 5, y: start.y)))
            runtime.tick(dt: frame)
        }
        runtime.advance(seconds: 0.3)
        // The camera goes the other way round, so the statue turns with the finger; the
        // first ten points are the slop a pan leaves before it begins.
        let turned = scene(runtime, example).number("cameraYaw")
        #expect(turned < -45 && turned > -62, "\(turned)")

        runtime.send(.touchUp(Point2(x: start.x + 120, y: start.y)))
        runtime.advance(seconds: 0.2)
        #expect(scene(runtime, example).number("cameraYaw") > turned)
        runtime.settle(within: 5)
        #expect(abs(scene(runtime, example).number("cameraYaw")) < 0.05)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func aSwatchGivesTheStatueItsFinish() {
        let example = SampleDocuments.productScene()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        typealias P = SampleDocuments.ProductScene
        func metalness() -> Double? { scene(runtime, example).object(P.horse)?.number("metalness") }
        /// The swatches' middles on the screen, in the order of the finishes (a swatch's
        /// frame counts from the row that holds it, which sits straight on the screen).
        func swatches() -> [Point2] {
            var found: [(Int, Point2)] = []
            func walk(_ layer: ResolvedLayer, from origin: Point2) {
                if layer.id == example.swatch {
                    found.append((layer.instance, Point2(x: origin.x + layer.frame.midX, y: origin.y + layer.frame.midY)))
                }
                let inner = Point2(x: origin.x + layer.frame.minX, y: origin.y + layer.frame.minY)
                layer.children.forEach { walk($0, from: inner) }
            }
            walk(runtime.resolved, from: .zero)
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        #expect(swatches().count == P.finishNames.count)
        #expect(metalness() == P.metalness[0])
        for index in [1, 2, 3, 0] {
            let middle = swatches()[index]
            runtime.send(.touchDown(middle))
            runtime.tick(dt: frame)
            runtime.send(.touchUp(middle))
            runtime.settle(within: 2)
            #expect(metalness() == P.metalness[index], "\(index)")
        }
    }

    @Test func theLightingToolTunesTheKeyLight() {
        let example = SampleDocuments.productScene()
        #expect(example.document.graph.tools.count == 1)
        let tool = example.document.graph.tools[0]
        #expect(tool.name == "Lighting")
        #expect(tool.controls.count == 6)

        var edited = example.document
        edited.graph.update(tool.controls[0]) { $0.inputs["value"] = .number(1.5) }
        edited.graph.update(tool.controls[1]) { $0.inputs["value"] = .number(40) }
        let runtime = Runtime(document: edited)
        runtime.settle(within: 2)
        let stage = scene(runtime, example)
        #expect(abs(stage.number("lightIntensity") - 1.5) < 0.01)
        #expect(abs(stage.number("lightYaw") - 40) < 0.01)
    }
}
