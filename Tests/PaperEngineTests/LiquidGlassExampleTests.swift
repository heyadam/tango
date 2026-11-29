import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// The Liquid Glass showcase does what its hint and controls promise.
@Suite struct LiquidGlassExampleTests {
    let frame = 1.0 / 60.0

    func tap(_ runtime: Runtime, _ point: Point2) {
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(point))
    }

    func stage(_ runtime: Runtime, _ example: SampleDocuments.LiquidGlass) -> ResolvedShader {
        runtime.resolved.find(example.stage)!.shader!
    }

    @Test func draggingGlidesTheDropletTowardTheDockWithLiftAndSettlesAtRest() {
        typealias L = SampleDocuments.LiquidGlass
        let example = SampleDocuments.liquidGlass()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        #expect(!runtime.needsAnotherFrame)

        let initial = stage(runtime, example).values["drop"]!.pointValue
        #expect(abs(initial.x - L.restDrop.x) < 0.01)
        #expect(abs(initial.y - L.restDrop.y) < 0.01)

        // Drag from the hero resting spot down into the merge zone above the docked capsule.
        let start = Point2(x: L.stageOrigin.x + L.restDrop.x, y: L.stageOrigin.y + L.restDrop.y)
        let mergeScreen = Point2(x: L.stageOrigin.x + 181, y: L.stageOrigin.y + 340)
        runtime.send(.touchDown(start))
        runtime.tick(dt: frame)
        for step in 1...15 {
            let t = Double(step) / 15.0
            runtime.send(.touchMoved(Point2(x: start.x + (mergeScreen.x - start.x) * t,
                                            y: start.y + (mergeScreen.y - start.y) * t)))
            runtime.tick(dt: frame)
        }
        // While held and moving, lift rises and velocity is non-zero for hydrodynamic stretch.
        let moving = stage(runtime, example)
        #expect(moving.values["lift"]!.numberValue > 0.5)
        #expect(moving.values["velocity"]!.pointValue.y > 40)

        runtime.send(.touchUp(mergeScreen))
        runtime.settle(within: 4)
        let settled = stage(runtime, example)
        #expect(abs(settled.values["drop"]!.pointValue.y - 340) < 0.5)
        #expect(abs(settled.values["lift"]!.numberValue) < 0.01)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func doubleTappingReturnsTheDropletToItsHeroPosition() {
        typealias L = SampleDocuments.LiquidGlass
        let example = SampleDocuments.liquidGlass()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)

        let target = Point2(x: L.stageOrigin.x + 120, y: L.stageOrigin.y + 350)
        tap(runtime, target)
        runtime.settle(within: 3)
        #expect(abs(stage(runtime, example).values["drop"]!.pointValue.y - 350) < 0.5)

        // A quick double-tap returns the droplet smoothly to its rest spot.
        tap(runtime, target)
        runtime.advance(seconds: 0.1)
        tap(runtime, target)
        runtime.settle(within: 4)
        let home = stage(runtime, example).values["drop"]!.pointValue
        #expect(abs(home.x - L.restDrop.x) < 0.5)
        #expect(abs(home.y - L.restDrop.y) < 0.5)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func tappingTheFinishSwitcherSpringsBetweenClearFrostedAndPrism() {
        typealias L = SampleDocuments.LiquidGlass
        let example = SampleDocuments.liquidGlass()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)

        // Starts in Clear finish.
        #expect(abs(stage(runtime, example).values["blur"]!.numberValue - 1.2) < 0.05)
        #expect(abs(stage(runtime, example).values["refraction"]!.numberValue - 20) < 0.05)
        #expect(abs(stage(runtime, example).values["dispersion"]!.numberValue - 0.5) < 0.05)

        // Segmented Control sits at x = 40, y = 762, width = 322, height = 32 (three equal segments).
        let midY = 778.0
        let frostedPoint = Point2(x: 40 + 322 * 0.5, y: midY)
        let prismPoint = Point2(x: 40 + 322 * 0.85, y: midY)
        let clearPoint = Point2(x: 40 + 322 * 0.15, y: midY)

        tap(runtime, frostedPoint)
        runtime.settle(within: 4)
        #expect(abs(stage(runtime, example).values["blur"]!.numberValue - 20) < 0.1)
        #expect(abs(stage(runtime, example).values["refraction"]!.numberValue - 16) < 0.1)
        #expect(stage(runtime, example).values["tint"] == .color(L.finishTints[1]))

        tap(runtime, prismPoint)
        runtime.settle(within: 4)
        #expect(abs(stage(runtime, example).values["blur"]!.numberValue - 1.6) < 0.1)
        #expect(abs(stage(runtime, example).values["refraction"]!.numberValue - 30) < 0.1)
        #expect(abs(stage(runtime, example).values["dispersion"]!.numberValue - 3.0) < 0.1)
        #expect(stage(runtime, example).values["tint"] == .color(L.finishTints[2]))

        tap(runtime, clearPoint)
        runtime.settle(within: 4)
        #expect(abs(stage(runtime, example).values["blur"]!.numberValue - 1.2) < 0.1)
        #expect(!runtime.needsAnotherFrame)
    }
}
