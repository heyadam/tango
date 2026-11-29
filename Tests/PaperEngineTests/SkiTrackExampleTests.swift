import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// The Ski Track 3D example fulfills its two-screen promise: orbit the mountain in the
/// card, tap a run to morph into the full-bleed 3D explorer, scrub the elevation curve or
/// play a live 3D descent with snow flurries, orbit freely, switch runs and camera views,
/// and rest at zero CPU when still.
@Suite struct SkiTrackExampleTests {
    typealias K = SampleDocuments.SkiTrack
    let frame = 1.0 / 60.0

    func start() -> (K, Runtime) {
        let example = SampleDocuments.skiTrack()
        let runtime = Runtime(document: example.document)
        runtime.settle(within: 2)
        return (example, runtime)
    }

    func tap(_ runtime: Runtime, _ point: Point2) {
        runtime.send(.touchDown(point))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(point))
        runtime.tick(dt: frame)
    }

    func drag(_ runtime: Runtime, from start: Point2, to end: Point2, frames: Int = 14) {
        runtime.send(.touchDown(start))
        runtime.tick(dt: frame)
        for step in 1...frames {
            let t = Double(step) / Double(frames)
            runtime.send(.touchMoved(Point2(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)))
            runtime.tick(dt: frame)
        }
        runtime.send(.touchUp(end))
        runtime.tick(dt: frame)
    }

    func center(_ runtime: Runtime, of id: LayerID) -> Point2 {
        let layer = runtime.resolved.find(id)!
        return Point2(x: layer.position.x + layer.size.width / 2, y: layer.position.y + layer.size.height / 2)
    }

    func scene(_ runtime: Runtime, _ id: LayerID) -> SceneUse {
        runtime.resolved.find(id)!.scene!
    }

    @Test func opensOnOverviewAtRestAndOrbitsInTheCard() {
        let (example, runtime) = start()
        #expect(runtime.resolved.find(example.overview) != nil)
        #expect(runtime.resolved.find(example.explorer) == nil)
        #expect(!runtime.needsAnotherFrame)

        let initial = scene(runtime, example.overviewStage)
        #expect(initial.object(K.runIDs[0])!.number("emission") > 1.0)
        #expect(initial.object(K.runIDs[1])!.number("emission") < 0.05)

        // Dragging the 3D mountain card orbits yaw and pitch, then springs back on release.
        let p0 = Point2(x: 150, y: 300)
        runtime.send(.touchDown(p0))
        runtime.tick(dt: frame)
        for step in 1...18 {
            runtime.send(.touchMoved(Point2(x: p0.x + Double(step) * 6, y: p0.y + Double(step) * 3)))
            runtime.tick(dt: frame)
        }
        runtime.advance(seconds: 0.3)
        let tilted = scene(runtime, example.overviewStage)
        #expect(abs(tilted.number("cameraYaw") - 22) > 15)
        #expect(tilted.number("cameraPitch") > 35)

        runtime.send(.touchUp(Point2(x: p0.x + 108, y: p0.y + 54)))
        runtime.settle(within: 4)
        let settled = scene(runtime, example.overviewStage)
        #expect(abs(settled.number("cameraYaw") - 22) < 0.1)
        #expect(abs(settled.number("cameraPitch") - 30) < 0.1)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func tappingARunMorphsToExplorerScrubsPlaysSwitchesAndReturns() {
        let (example, runtime) = start()

        // Tap Timberline (Run 1) on Overview: morphs full-bleed into Explorer with Run 1 active.
        tap(runtime, center(runtime, of: example.runRows[1]))
        runtime.advance(seconds: 0.14)
        let midStage = runtime.resolved.find(example.explorerStage)
        #expect(midStage != nil)
        #expect((midStage?.size.height ?? 0) > 320 && (midStage?.size.height ?? 900) < 874)

        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.overview) == nil)
        #expect(runtime.resolved.find(example.explorer) != nil)
        #expect(!runtime.needsAnotherFrame)

        let onTimber = scene(runtime, example.explorerStage)
        #expect(onTimber.object(K.runIDs[1])!.number("emission") > 1.0)
        #expect(onTimber.object(K.runIDs[0])!.number("emission") < 0.05)
        #expect(runtime.resolved.find(example.liveElevation)?.value(.text).textValue == "10,760 ft")

        // Scrub across the elevation profile: moves the 3D skier beacon down the trail and updates telemetry.
        let beforeSkierY = onTimber.object(K.beacon)!.number("y")
        let beforeSkierZ = onTimber.object(K.beacon)!.number("z")
        let scrub = runtime.resolved.find(example.scrubArea)!
        let scrubY = scrub.position.y + scrub.size.height / 2
        let scrubStart = Point2(x: scrub.position.x + 40, y: scrubY)
        let scrubMid = Point2(x: scrub.position.x + scrub.size.width * 0.65, y: scrubY)
        drag(runtime, from: scrubStart, to: scrubMid)
        runtime.settle(within: 3)

        let afterScrub = scene(runtime, example.explorerStage)
        #expect(afterScrub.object(K.beacon)!.number("y") < beforeSkierY - 0.15)
        #expect(afterScrub.object(K.beacon)!.number("z") > beforeSkierZ + 0.15)
        #expect(runtime.resolved.find(example.liveTime)?.value(.text).textValue != "0:00")
        #expect(!runtime.needsAnotherFrame)

        // Tap Play: skier advances down the mountain and alpine snow falls; tap Pause to rest at 0% CPU.
        let playPoint = center(runtime, of: example.playButton)
        let beforePlayZ = afterScrub.object(K.beacon)!.number("z")
        tap(runtime, playPoint)
        runtime.advance(seconds: 0.9)
        #expect(runtime.needsAnotherFrame)
        let playing = scene(runtime, example.explorerStage)
        #expect(playing.object(K.beacon)!.number("z") > beforePlayZ + 0.02)
        #expect(playing.object(K.snow)!.number("count") > 150)
        #expect(runtime.resolved.find(example.playLabel)?.value(.text).textValue == "Pause")

        tap(runtime, playPoint)
        runtime.settle(within: 4)
        #expect(!runtime.needsAnotherFrame)
        #expect(scene(runtime, example.explorerStage).object(K.snow)!.number("count") == 0)

        // Drag on the open 3D mountain to orbit freely.
        let yawBeforeDrag = scene(runtime, example.explorerStage).number("cameraYaw")
        drag(runtime, from: Point2(x: 120, y: 280), to: Point2(x: 280, y: 340))
        runtime.settle(within: 3)
        let yawAfterDrag = scene(runtime, example.explorerStage).number("cameraYaw")
        #expect(abs(yawAfterDrag - yawBeforeDrag) > 25)

        // Tap Camera button to cycle to Close view.
        tap(runtime, center(runtime, of: example.cameraButton))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.cameraLabel)?.value(.text).textValue == "Close")
        #expect(scene(runtime, example.explorerStage).number("cameraDistance") < 3.4)

        // Switch to Valley Cruiser (Run 2) directly on Explorer.
        let pillBefore = runtime.resolved.find(example.runPill)!.position.x
        tap(runtime, center(runtime, of: example.runTabs[2]))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.runPill)!.position.x > pillBefore + 50)
        let onValley = scene(runtime, example.explorerStage)
        #expect(onValley.object(K.runIDs[2])!.number("emission") > 1.0)
        #expect(onValley.object(K.runIDs[1])!.number("emission") < 0.05)

        // Tap Back to return cleanly to Overview.
        tap(runtime, center(runtime, of: example.back))
        runtime.settle(within: 3)
        #expect(runtime.resolved.find(example.overview) != nil)
        #expect(runtime.resolved.find(example.explorer) == nil)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func proceduralModelsAreSoundAndCarriedByGallery() throws {
        for part in SkiModels.mountainParts {
            let mesh = part.mesh
            #expect(!mesh.triangles.isEmpty, "\(part.name)")
            #expect(mesh.points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            #expect(mesh.triangles.allSatisfy { max($0.x, $0.y, $0.z) < mesh.points.count && min($0.x, $0.y, $0.z) >= 0 })
        }
        for (i, mesh) in SkiModels.runMeshes.enumerated() {
            #expect(mesh.triangles.count > 500, "run \(i)")
            #expect(mesh.points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            #expect(mesh.triangles.allSatisfy { max($0.x, $0.y, $0.z) < mesh.points.count && min($0.x, $0.y, $0.z) >= 0 })
            // Every triangle must be wound outward to agree with its vertex normals (for translucent back-face culling).
            for tri in mesh.triangles {
                let p0 = mesh.points[tri.x], p1 = mesh.points[tri.y], p2 = mesh.points[tri.z]
                let e1 = SIMD3<Double>(p1.x - p0.x, p1.y - p0.y, p1.z - p0.z)
                let e2 = SIMD3<Double>(p2.x - p0.x, p2.y - p0.y, p2.z - p0.z)
                let face = SIMD3<Double>(
                    e1.y * e2.z - e1.z * e2.y,
                    e1.z * e2.x - e1.x * e2.z,
                    e1.x * e2.y - e1.y * e2.x
                )
                let n0 = mesh.normals[tri.x], n1 = mesh.normals[tri.y], n2 = mesh.normals[tri.z]
                let avg = SIMD3<Double>(n0.x + n1.x + n2.x, n0.y + n1.y + n2.y, n0.z + n1.z + n2.z)
                let dot = face.x * avg.x + face.y * avg.y + face.z * avg.z
                #expect(dot > 0, "run \(i) triangle \(tri) is wound inward")
            }
        }
        let totalBytes = SkiModels.assets.values.reduce(0) { $0 + $1.count }
        #expect(totalBytes < 4_000_000, "\(totalBytes)")

        let item = try #require(Gallery.items.first { $0.id == "ski" })
        func scenes(_ layer: Layer) -> [SceneUse] { (layer.scene.map { [$0] } ?? []) + layer.children.flatMap(scenes) }
        let models = scenes(item.make().screen).flatMap(\.objects).compactMap(\.model)
        #expect(Set(models) == Set(item.assets().keys))
    }
}
