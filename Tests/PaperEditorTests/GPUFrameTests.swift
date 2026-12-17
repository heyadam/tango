import AppKit
import Foundation
import Metal
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperRender
import QuartzCore
import Testing
@testable import PaperEditor

/// How scene and shader views reach the GPU: what is kept from one frame to the next, what
/// is made only when asked for, and frames that do not wait for the GPU.
@Suite struct GPUFrameTests {
    static func picture(_ renderer: LayerRenderer, size: CGSize, scale: CGFloat = 1) -> Data? {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Double(size.width * scale).whole, pixelsHigh: Double(size.height * scale).whole, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        guard let rep, let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        // Match the Viewer’s top-left origin, including in saved benchmark pictures.
        context.cgContext.translateBy(x: 0, y: size.height * scale)
        context.cgContext.scaleBy(x: scale, y: -scale)
        renderer.rootLayer.render(in: context.cgContext)
        return rep.representation(using: .png, properties: [:])
    }

    static func render(_ document: PaperModel.Document, waits: Bool, frames: Int = 1) -> Data? {
        let runtime = Runtime(document: document)
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        renderer.waitsForGPU = waits
        for _ in 0..<frames {
            runtime.tick(dt: 1.0 / 60)
            renderer.render(runtime.resolved)
        }
        if !waits { renderer.finishGPUWork() }
        return picture(renderer, size: CGSize(width: 200, height: 200))
    }

    // MARK: Frames that do not wait

    @Test func stillRefinementRestartsOnEditAndSleepsWithoutTicking() throws {
        var doc = SceneViewTests.document([SceneObject(shape: .box)], values: [
            "refineStill": .bool(true), "rayTracing": .bool(false), "environment": .text("Softbox"),
        ])
        let host = PrototypeHost(package: DocumentPackage(document: doc), sendsRequests: false)
        host.layout(in: CGRect(x: 0, y: 0, width: 200, height: 200), fills: false, backingScale: 1)
        let dt = 1.0 / 60
        #expect(host.runtime.settle(within: 0.2))
        #expect(host.step(dt: dt, waits: false))
        let start = host.runtime.time
        #expect(host.step(frames: 2, of: dt, waits: false))
        #expect(abs(host.runtime.time - start - 2 * dt) < 1e-8)

        doc.screen.children[0].scene?.values["cameraYaw"] = .number(25)
        host.update(document: doc)
        #expect(host.step(dt: dt, waits: false))
        let time = host.runtime.time
        for _ in 0..<4 {
            #expect(host.needsAnotherFrame)
            host.step(dt: dt, waits: false)
        }
        #expect(host.runtime.time == time)
        #expect(!host.needsAnotherFrame)
        #expect(!host.step(dt: dt, waits: true))
        #expect(host.runtime.time > time)
    }

    @Test func stillRefinementReusesOnlyMatchingCenterSamples() throws {
        let size = CGSize(width: 200, height: 200)
        let ball = SceneViewTests.ball("ball", SceneViewTests.red, at: [0.4, 0, 0])
        func refine(quality: String, aperture: Double, previewYaw: Double?) throws -> (Int, Data) {
            let doc = SceneViewTests.document([ball], values: [
                "rayQuality": .text(quality), "refineStill": .bool(true),
                "aperture": .number(aperture), "focusDistance": .number(1.5),
            ])
            let runtime = Runtime(document: doc)
            runtime.tick(dt: 0)
            let renderer = LayerRenderer()
            renderer.rootLayer.bounds = CGRect(origin: .zero, size: size)
            renderer.contentsScale = 1
            if let previewYaw {
                var preview = runtime.resolved
                if previewYaw != 0 { preview.children[0].scene?.values["cameraYaw"] = .number(previewYaw) }
                renderer.render(preview)
            }
            renderer.refineSnapshots = true
            var count = 0
            repeat {
                renderer.render(runtime.resolved)
                count += 1
            } while renderer.needsRefinement && count < 6
            return (count, try #require(Self.picture(renderer, size: size)))
        }
        for aperture in [0.0, 0.1] {
            let cold = try refine(quality: "Full", aperture: aperture, previewYaw: nil)
            let warm = try refine(quality: "Full", aperture: aperture, previewYaw: 0)
            #expect(cold.0 == 5)
            #expect(warm.0 == 4)
            #expect(cold.1 == warm.1)
            let changed = try refine(quality: "Full", aperture: aperture, previewYaw: 45)
            #expect(changed.0 == 5)
            #expect(changed.1 == cold.1)
        }
        #expect(try refine(quality: "Automatic", aperture: 0, previewYaw: 0).0 == 5)
    }

    @Test func bounceLightChangesOnlyTheReceivingSideOfAStep() throws {
        let panel = SceneObject(id: "panel", shape: .box, values: [
            "scaleX": .number(2), "scaleY": .number(2), "scaleZ": .number(0.1),
        ])
        let trim = SceneObject(id: "trim", shape: .box, values: [
            "scaleZ": .number(0.1), "z": .number(0.06), "color": .color(SceneViewTests.red), "emission": .number(2),
        ])
        var doc = SceneViewTests.document([panel, trim], values: [
            "environment": .text("Alpenglow"), "rayTracing": .bool(false), "exposure": .number(0.45),
        ])
        let before = try #require(ViewerSnapshot.bitmap(of: doc))
        doc.screen.children[0].scene?.values["bounceLight"] = .number(1)
        let after = try #require(ViewerSnapshot.bitmap(of: doc))
        let edge = SIMD3<Float>(0.55, 0, 0.05)
        let plain = try SceneViewTests.color(before, at: edge, in: doc)
        let lit = try SceneViewTests.color(after, at: edge, in: doc)
        #expect(lit[0] > plain[0])
        #expect(try SceneViewTests.color(before, at: .zero, in: doc) == SceneViewTests.color(after, at: .zero, in: doc))
    }

    /// A frame that did not wait is shown only once the GPU has finished it, and the surface
    /// handed out to draw into is never the one on screen, nor the one shown just before it
    /// (which Core Animation may still be showing until its transaction is committed).
    @Test func previewBackpressureAndFailedFramesPreserveTheLastGoodSurface() throws {
        let compiler = try #require(ShaderCompiler.shared)
        let display = CALayer()
        // Simulate a failed completion without sending invalid work to Metal.
        var failed: MTLCommandBuffer?
        let ring = SurfaceRing(showingIn: display) { buffer in
            buffer === failed ? .error : buffer.status
        }
        var failures = 0
        ring.onFailure = { failures += 1 }
        ring.replace(with: try (0..<SurfaceRing.count).map { _ in
            try #require(ShaderCompiler.makeOutput(width: 4, height: 4, device: compiler.device))
        })
        func send(live: Bool, fails: Bool = false) throws -> IOSurface {
            let buffer = try #require(compiler.queue.makeCommandBuffer())
            if fails { failed = buffer }
            let next = ring.next(overlap: live)
            ring.submit(buffer, synchronous: !live, overlap: live)
            return next.surface
        }
        let good = try send(live: false)
        let first = try send(live: true, fails: true)
        let second = try send(live: true)
        #expect(first !== good && second !== good && first !== second)
        #expect(!ring.reservePreview())
        ring.settle()
        #expect(ring.reservePreview())
        #expect(failures == 1)
        #expect(display.contents as? IOSurface === good)
        _ = try send(live: false, fails: true)
        #expect(failures == 2)
        #expect(display.contents as? IOSurface === good)
        let recovered = try send(live: false)
        #expect(display.contents as? IOSurface === recovered)
        #expect(recovered !== good)
    }

    @Test func saturatedPreviewStillDeliversTheFinalPose() throws {
        let runtime = Runtime(document: SceneViewTests.document([SceneViewTests.ball("ball", SceneViewTests.red, at: [0.5, 0, 0])]))
        runtime.tick(dt: 0)
        var tree = runtime.resolved
        let size = CGSize(width: 200, height: 200)
        let renderer = LayerRenderer()
        renderer.rootLayer.bounds = CGRect(origin: .zero, size: size)
        renderer.contentsScale = 1
        renderer.waitsForGPU = false
        renderer.movingPreview = true
        for angle in [5.0, 15, 30, 50, 90] {
            tree.children[0].scene?.values["cameraYaw"] = .number(angle)
            renderer.render(tree)
        }
        renderer.movingPreview = false
        renderer.waitsForGPU = true
        renderer.render(tree)
        let fresh = LayerRenderer()
        fresh.rootLayer.bounds = renderer.rootLayer.bounds
        fresh.contentsScale = 1
        fresh.render(tree)
        let final = try #require(Self.picture(renderer, size: size))
        #expect(final == Self.picture(fresh, size: size))
    }

    @Test func overlappingPreviewsKeepBothRecentPresentationsAlive() throws {
        let compiler = try #require(ShaderCompiler.shared)
        let display = CALayer()
        let ring = SurfaceRing(showingIn: display)
        ring.replace(with: try (0..<SurfaceRing.count).map { _ in
            try #require(ShaderCompiler.makeOutput(width: 4, height: 4, device: compiler.device))
        })
        func submit(live: Bool) throws -> IOSurface {
            if live { try #require(ring.reservePreview()) }
            let output = ring.next(overlap: live)
            ring.submit(try #require(compiler.queue.makeCommandBuffer()), synchronous: !live, overlap: live)
            return output.surface
        }
        let first = try submit(live: false)
        let second = try submit(live: false)
        let third = try submit(live: true)
        #expect(ring.outputs.count == 3)
        let fourth = try submit(live: true)
        #expect(fourth !== first && fourth !== second && fourth !== third)
        #expect(!ring.reservePreview())
        ring.settle()
        #expect(display.contents as? IOSurface === fourth)
    }

    @Test func aSurfaceIsNeverDrawnIntoWhileItIsShownOrUnfinished() throws {
        let compiler = try #require(ShaderCompiler.shared)
        let display = CALayer()
        let ring = SurfaceRing(showingIn: display)
        var outputs: [SurfaceRing.Output] = []
        for _ in 0..<SurfaceRing.count {
            outputs.append(try #require(ShaderCompiler.makeOutput(width: 4, height: 4, device: compiler.device)))
        }
        ring.replace(with: outputs)
        func shown() -> IOSurface? { display.contents.map { $0 as! IOSurface } }
        var previous: IOSurface?
        for frame in 0..<12 {
            let before = shown()
            let output = ring.next()
            // Next settled the frame before: it is on show now, and finished.
            #expect(output.surface !== shown(), "frame \(frame)")
            #expect(output.surface !== before, "frame \(frame)")
            if let previous { #expect(output.surface !== previous, "frame \(frame)") }
            previous = shown()
            let buffer = try #require(compiler.queue.makeCommandBuffer())
            ring.submit(buffer, synchronous: frame % 4 == 3)
            if frame % 4 == 3 {
                // Waiting, it is shown at once.
                #expect(shown() === output.surface)
            }
        }
        ring.settle()
        #expect(shown() != nil)
    }

    @Test func aFrameThatDidNotWaitIsTheSamePictureOnceTheGPUHasFinished() throws {
        try #require(LayerRenderer.drawsScenes)
        let ball = SceneViewTests.ball("ball", SceneViewTests.red)
        let scene = SceneViewTests.document([ball])
        #expect(Self.render(scene, waits: false) == Self.render(scene, waits: true))
        let shader = ShaderViewTests.document("float4 shader(Frame frame, Inputs in) { return float4(frame.uv, 0.5, 1); }")
        #expect(Self.render(shader, waits: false, frames: 3) == Self.render(shader, waits: true, frames: 3))
    }

    @Test func glassOverAShaderStillReadsTheShadersPictureWhenFramesDoNotWait() throws {
        try #require(ShaderCompiler.shared != nil)
        // A red shader view under a view that shows what is behind it: the glass reads the
        // surface submitted this frame, even before it is displayed.
        var under = Layer.new(.shader, name: "Under")
        under.shader = ShaderUse(source: "float4 shader(Frame frame, Inputs in) { return float4(1, 0, 0, 1); }")
        under.properties[.position] = .point(Point2(x: 20, y: 20))
        under.properties[.size] = .size(Size2(width: 100, height: 100))
        var glass = Layer.new(.shader, name: "Glass")
        glass.shader = ShaderUse(source: "float4 shader(Frame frame, Inputs in) { return behind(frame, frame.position); }")
        glass.properties[.position] = .point(Point2(x: 40, y: 40))
        glass.properties[.size] = .size(Size2(width: 40, height: 40))
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(Size2(width: 200, height: 200))
        screen.children = [under, glass]
        let document = PaperModel.Document(screen: screen)
        #expect(Self.render(document, waits: false) == Self.render(document, waits: true))
    }

    @Test func timingReportsSubmittedSceneAndShaderPassesWithoutWaiting() async throws {
        try #require(LayerRenderer.drawsScenes)
        var document = SceneViewTests.document([SceneViewTests.ball("ball", SceneViewTests.red)])
        let glass = ShaderViewTests.document("float4 shader(Frame f, Inputs i) { return behind(f, f.position); }")
        document.screen.children.append(glass.screen.children[0])
        document.normalize()
        let runtime = Runtime(document: document)
        let renderer = LayerRenderer()
        renderer.waitsForGPU = false
        renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        var sample: GPUTiming?
        renderer.onGPUTiming = { sample = $0 }
        runtime.tick(dt: 0)
        renderer.render(runtime.resolved)
        await eventually { sample != nil }
        let report = try #require(sample)
        #expect(report.passes.count == 2)
        #expect(report.passes.contains { $0.name == "Effect" })
        #expect(report.passes.allSatisfy { $0.milliseconds == nil || ($0.milliseconds ?? 0) > 0 })
        renderer.onGPUTiming = nil
        renderer.finishGPUWork()
    }

    @Test func overlappingCommandBuffersCountOnlyOnce() throws {
        let timing = GPUTiming(passes: [
            .init(name: "Second", start: 1.002, end: 1.004),
            .init(name: "First", start: 1, end: 1.003),
            .init(name: "Last", start: 1.008, end: 1.011),
        ])
        #expect(abs((try #require(timing.total)) - 7) < 0.0001)
    }

    @Test func twoGlassPassesReadTheCurrentFrameAsynchronously() throws {
        try #require(ShaderCompiler.shared != nil)
        var document = ShaderViewTests.document("""
        float4 shader(Frame f, Inputs i) { return float4(fract(f.time * 7.), 0., 0., 1.); }
        """)
        for name in ["Lower", "Upper"] {
            var glass = Layer.new(.shader, name: name)
            glass.properties[.size] = .size(Size2(width: 180, height: 180))
            glass.shader = ShaderUse(source: """
            float4 shader(Frame f, Inputs i) { return float4(behind(f, f.position).brg, 1.); }
            """)
            document.screen.children.append(glass)
        }
        document.normalize()
        let sync = try #require(Self.render(document, waits: true, frames: 5))
        let asyncImage = try #require(Self.render(document, waits: false, frames: 5))
        #expect(asyncImage == sync)
        let pixel = ShaderViewTests.color(NSBitmapImageRep(data: asyncImage), 60, 100)
        #expect(pixel.count == 3 && pixel[2] > 110 && pixel[2] < 180)
    }

    // MARK: What a shader reads behind it with nothing there

    @Test func aShaderReadingBehindItWithNoPictureOfItReadsNothingNotItsOwnContent() throws {
        try #require(ShaderCompiler.shared != nil)
        // Inside another shader view there is no picture of what is behind: the inner view
        // reads nothing there, where it used to read its own red square back through itself.
        var square = Layer.new(.view, name: "Square")
        square.properties[.fill] = .color(SceneViewTests.red)
        square.properties[.size] = .size(Size2(width: 60, height: 60))
        var inner = Layer.new(.shader, name: "Inner")
        inner.shader = ShaderUse(source: "float4 shader(Frame frame, Inputs in) { return behind(frame, frame.position); }")
        inner.properties[.size] = .size(Size2(width: 60, height: 60))
        inner.children = [square]
        let passThrough = "float4 shader(Frame frame, Inputs in) { return content(frame, frame.position); }"
        let document = ShaderViewTests.document(passThrough, fill: ColorValue(red: 0, green: 0, blue: 1), children: [inner])
        let picture = ViewerSnapshot.bitmap(of: document)
        let middle = ShaderViewTests.color(picture, 50, 50)
        #expect(ShaderViewTests.near(middle, [0, 0, 255]), "\(middle)")
    }

    // MARK: Compiling

    @Test func shadersThatDoNotCompileNeverPushOutOnesThatDo() throws {
        let compiler = try #require(ShaderCompiler.shared)
        compiler.programLimit = 4
        defer { compiler.programLimit = ShaderCompiler.mostPrograms }
        let good = "float4 shader(Frame frame, Inputs in) { return float4(0.25, 0.5, 0.75, 1); } // kept"
        #expect(compiler.program(for: good) != nil)
        let compiles = compiler.compiles
        // Someone typing: a source that does not compile with nearly every key, more of
        // them than compiled shaders are kept.
        for index in 0..<(compiler.programLimit + 6) {
            #expect(ShaderCompiler.error(in: "float4 shader(Frame frame, Inputs in) { return \(index) }") != nil)
        }
        let afterTyping = compiler.compiles
        #expect(compiler.program(for: good) != nil)
        #expect(compiler.compiles == afterTyping, "the one that compiled was compiled again")
        #expect(afterTyping > compiles)
        // A failure is remembered too, so a broken source is not compiled every frame.
        let broken = "float4 shader(Frame frame, Inputs in) { return nothing; }"
        #expect(ShaderCompiler.error(in: broken) != nil)
        let once = compiler.compiles
        #expect(ShaderCompiler.error(in: broken) != nil)
        #expect(compiler.compiles == once)
    }

    @Test func compiledShadersAreHeldToTheirLimitOneAtATime() throws {
        let compiler = try #require(ShaderCompiler.shared)
        compiler.programLimit = 4
        defer { compiler.programLimit = ShaderCompiler.mostPrograms }
        for index in 0..<(compiler.programLimit + 5) {
            #expect(compiler.program(for: "float4 shader(Frame frame, Inputs in) { return float4(\(index) * 0.001, 0, 0, 1); }") != nil)
        }
        #expect(compiler.programCount == compiler.programLimit)
        // The newest is still there.
        let compiles = compiler.compiles
        let newest = compiler.programLimit + 4
        #expect(compiler.program(for: "float4 shader(Frame frame, Inputs in) { return float4(\(newest) * 0.001, 0, 0, 1); }") != nil)
        #expect(compiler.compiles == compiles)
    }

    // MARK: Scenes

    @Test func everyGeometryHasAnIdOfItsOwnThatIsNeverGivenAgain() throws {
        let device = try #require(ShaderCompiler.shared?.device)
        let mesh = try #require(SceneMesh.shape(.box))
        var seen: Set<UInt64> = []
        // Made and let go in turn, as a model read again is: the memory of one is often the
        // next one's, and with it its ObjectIdentifier, which the structure was kept by.
        for _ in 0..<20 {
            let geometry = try #require(SceneGeometry(mesh, device: device))
            #expect(seen.insert(geometry.id).inserted)
        }
    }

    @Test func aPartialMaterialOverridePreservesTheModelsEmissionMap() throws {
        let rendering = try #require(SceneRendering.shared)
        let geometry = try #require(rendering.geometry(for: .box))
        var part = ScenePart(geometry: geometry, emissionMap: rendering.white)
        part.apply(SceneMaterialMaps(normal: rendering.dark))
        #expect(part.normalMap === rendering.dark)
        #expect(part.emissionMap === rendering.white)
        part.apply(SceneMaterialMaps(emission: rendering.dark))
        #expect(part.emissionMap === rendering.dark)
    }

    @Test(.enabled(if: ScenePerformanceTests.measures))
    func meshUploadCost() throws {
        let device = try #require(ShaderCompiler.shared?.device)
        let mesh = SceneMesh.plane(divisions: 256)
        var samples = [Double]()
        for i in -3..<15 {
            let start = CACurrentMediaTime()
            let geometry = SceneGeometry(mesh, device: device)
            let cost = (CACurrentMediaTime() - start) * 1000
            #expect(geometry?.indexCount == mesh.indices.count)
            if i >= 0 { samples.append(cost) }
        }
        print("UPLOAD", mesh.triangleCount, "triangles", samples.sorted()[7], "ms")
    }

    @Test func meshUploadPacksIndexedNormalsAndTextureCoordinatesInTriangleOrder() throws {
        let device = try #require(ShaderCompiler.shared?.device)
        let mesh = SceneMesh.plane(divisions: 2)
        let geometry = try #require(SceneGeometry(mesh, device: device))
        let vertices = geometry.vertices.contents().assumingMemoryBound(to: Float.self)
        let indices = geometry.indices.contents().assumingMemoryBound(to: UInt32.self)
        for (corner, index) in mesh.indices.enumerated() {
            let i = Int(index)
            let p = mesh.positions[i], n = mesh.normals[i], uv = mesh.uvs[i]
            let vertex = UnsafeBufferPointer(start: vertices + i * 8, count: 8)
            #expect(indices[corner] == index)
            #expect(Array(vertex) == [p.x, p.y, p.z, n.x, n.y, n.z, uv.x, uv.y])
        }
    }

    @Test(.enabled("this GPU traces no rays") { await LayerRenderer.tracesRays })
    func aMirrorKeepsOffscreenGeometryAndRefreshesItsMaterial() throws {
        let mirror = SceneObject(id: "Mirror", shape: .box, values: [
            "metalness": .number(1), "roughness": .number(0.05), "color": .color(.white)
        ])
        var ball = SceneViewTests.ball("Behind camera", SceneViewTests.red, at: SIMD3(0, 0, 5))
        ball.values["emission"] = .number(1)
        ball.values["lightSpill"] = .number(0)
        var document = SceneViewTests.document([mirror, ball])
        let renderer = LayerRenderer()
        let size = CGSize(width: 200, height: 200)
        renderer.rootLayer.bounds = CGRect(origin: .zero, size: size)
        let runtime = Runtime(document: document)
        func reflected() throws -> [Int] {
            runtime.update(document: document)
            runtime.tick(dt: 0)
            renderer.render(runtime.resolved)
            let data = try #require(Self.picture(renderer, size: size))
            let rep = NSBitmapImageRep(data: data)
            return try SceneViewTests.color(rep, at: .zero, in: document)
        }
        #expect(SceneViewTests.isMostly(0, try reflected()))
        document.screen.children[0].scene?.values["cameraDistance"] = .number(2.5)
        #expect(SceneViewTests.isMostly(0, try reflected()))
        document.screen.children[0].scene?.objects[1].values["color"] = .color(SceneViewTests.blue)
        #expect(SceneViewTests.isMostly(2, try reflected()))
    }

    @Test func changingOnlyLocalLightsMatchesAFreshRender() throws {
        let ball = SceneViewTests.ball("ball", .white)
        let lamp = SceneObject(id: "key", shape: .light, values: [
            "z": .number(1.5), "intensity": .number(5), "range": .number(5),
        ])
        var doc = SceneViewTests.document([ball, lamp], values: [
            "lightIntensity": .number(0), "environmentIntensity": .number(0.05),
        ])
        let runtime = Runtime(document: doc)
        let renderer = LayerRenderer()
        let size = CGSize(width: 200, height: 200)
        renderer.rootLayer.bounds = CGRect(origin: .zero, size: size)
        renderer.contentsScale = 1
        var previous: Data?
        for x in [-1.0, 1.0, 10.0] {
            doc.screen.children[0].scene?.objects[1].values["x"] = .number(x)
            runtime.update(document: doc)
            runtime.tick(dt: 0)
            renderer.render(runtime.resolved)
            let image = try #require(Self.picture(renderer, size: size))
            #expect(image != previous)
            #expect(image == Self.render(doc, waits: true))
            previous = image
        }
    }

    @Test func sceneTargetsFollowVisibleDepthWriters() throws {
        let rendering = try #require(SceneRendering.shared)
        let size = CGSize(width: 64, height: 48)
        let plain = SceneSurface(rendering: rendering)
        plain.draw(SceneUse(objects: [SceneViewTests.ball("ball", SceneViewTests.red)]), size: size, scale: 1)
        #expect(plain.madeOnDemand == (false, false))
        let cloudy = SceneSurface(rendering: rendering)
        let puff = SceneObject(id: "puff", shape: .cloud)
        var scene = SceneUse(objects: [puff, SceneObject(id: "box", shape: .box, values: ["x": .number(20)])])
        func frame() throws -> GPUTiming.Scene {
            let sample = GPUTimingSample { _ in }
            cloudy.draw(scene, size: size, scale: 1, timing: sample)
            return try #require(sample.scenes.first)
        }
        let sky = try frame()
        #expect(sky.draws == 1)
        #expect(cloudy.madeOnDemand == (false, false))
        scene.objects[1].values["x"] = .number(0)
        let mixed = try frame()
        #expect(mixed.draws == 2)
        #expect(cloudy.madeOnDemand == (true, false))
        scene.objects[0].values["density"] = .number(0)
        let cleared = try frame()
        #expect(cleared.draws == 1)
        #expect(cloudy.madeOnDemand == (false, false))
        if rendering.compiler.device.supportsFamily(.apple1) {
            #expect(mixed.targetBytes >= cleared.targetBytes + 64 * 48 * 48)
        }
        let glowing = SceneSurface(rendering: rendering)
        glowing.draw(SceneUse(objects: [SceneViewTests.ball("ball", SceneViewTests.red)], values: ["bloom": .number(1)]), size: size, scale: 1)
        #expect(glowing.madeOnDemand == (false, true))
        glowing.draw(SceneUse(objects: [SceneViewTests.ball("ball", SceneViewTests.red)]), size: size, scale: 1)
        #expect(glowing.madeOnDemand == (false, false))
    }

    @Test func shadowInstancesRespectLightBoundsAndCutouts() throws {
        let surface = SceneSurface(rendering: try #require(SceneRendering.shared))
        var boxes: [SceneObject] = []
        for i in 0..<65 {
            boxes.append(SceneObject(id: "Box\(i)", shape: .box, values: [
                "scale": .number(0.05), "x": .number(Double(i % 9 - 4) * 0.08),
                "y": .number(Double(i / 9 - 3) * 0.08), "roughness": .number(Double(i) / 65),
            ]))
        }
        // A different mesh between two boxes must not split their depth batch.
        boxes.insert(SceneObject(shape: .sphere), at: 32)
        boxes.append(SceneObject(shape: .box, values: ["alphaCutoff": .number(0.5)]))
        boxes.append(SceneObject(shape: .box, values: ["x": .number(3)]))
        boxes.append(SceneObject(shape: .box, values: ["x": .number(1000)]))
        var scene = SceneUse(objects: boxes, values: [
            "shadowSpan": .number(8), "lightYaw": .number(0), "lightPitch": .number(0),
            "cameraYaw": .number(0), "cameraPitch": .number(0), "cameraDistance": .number(2),
            "fieldOfView": .number(30), "rayTracing": .bool(false),
        ])
        func frame() throws -> GPUTiming.Scene {
            let sample = GPUTimingSample { _ in }
            surface.draw(scene, size: CGSize(width: 96, height: 96), scale: 1, timing: sample)
            return try #require(sample.scenes.first)
        }
        let first = try frame()
        #expect(first.draws == 67)
        #expect(first.shadowCasters == 68)
        // Two matrix batches, a sphere, and the dedicated cutout draw.
        #expect(first.shadowDraws == 4)
        scene.values["cameraYaw"] = .number(10)
        #expect(try frame().shadowDraws == 0)
        scene.objects[0].values["x"] = .number(-1000)
        #expect(try frame().shadowCasters == 67)
    }

    @Test func reusedPlacementsFollowVisibilityParentEditsAndReordering() throws {
        var scene = SceneUse(objects: [
            SceneObject(id: "root", shape: .box),
            SceneObject(id: "parent", shape: .group),
            SceneObject(id: "child", shape: .sphere, parentID: "parent"),
        ])
        var previous = SceneSpace(scene)
        func compare() throws {
            let reused = SceneSpace(scene, reusing: previous)
            let fresh = SceneSpace(scene)
            for object in scene.objects {
                let a = try #require(reused[object.id])
                let b = try #require(fresh[object.id])
                #expect(a.world == b.world)
                #expect(a.visible == b.visible)
            }
            previous = reused
        }
        scene.objects[1].values["x"] = .number(1)
        try compare()
        scene.objects[1].values["visible"] = .bool(false)
        try compare()
        scene.objects.swapAt(0, 2)
        try compare()
        scene.objects[0].parentID = nil
        try compare()
    }

    @Test func cameraCullingKeepsPartialMeshesAndTracksCameraChanges() throws {
        let surface = SceneSurface(rendering: try #require(SceneRendering.shared))
        var scene = SceneUse(objects: [
            SceneObject(shape: .box, values: ["x": .number(1.2), "rotationY": .number(45)]),
            SceneObject(shape: .sphere, values: ["z": .number(5)]),
            SceneObject(shape: .box, values: ["x": .number(10)]),
        ], values: ["cameraPitch": .number(0), "rayTracing": .bool(false)])
        func frame() throws -> GPUTiming.Scene {
            let sample = GPUTimingSample { _ in }
            surface.draw(scene, size: CGSize(width: 96, height: 96), scale: 1, timing: sample)
            return try #require(sample.scenes.first)
        }
        for orthographic in [false, true] {
            scene.values["cameraOrthographic"] = .bool(orthographic)
            scene.values["cameraTargetX"] = .number(0)
            #expect(try frame().draws == 1)
            scene.values["cameraTargetX"] = .number(10)
            #expect(try frame().draws == 1)
            scene.values["cameraTargetX"] = .number(20)
            #expect(try frame().draws == 0)
        }
    }

    @Test func aCloudSeenStraightAlongAnAxisHasNoSeamWhereTheWayIsZero() throws {
        try #require(LayerRenderer.drawsScenes)
        // Camera square on to the cloud, and an odd number of pixels, so the middle column
        // and row look exactly along the axes: there a part of the way is zero, and the
        // march into its box divided by it.
        let puff = SceneObject(id: "puff", name: "Puff", shape: .cloud, values: [
            "scaleX": .number(1.6), "scaleY": .number(1.1), "scaleZ": .number(1), "color": .color(.white), "coverage": .number(0.65),
        ])
        var view = Layer.new(.scene, name: "Scene")
        view.scene = SceneUse(objects: [puff], values: ["cameraPitch": .number(0), "cameraYaw": .number(0), "rayTracing": .bool(false)])
        view.properties[.fill] = .color(ColorValue(red: 0.1, green: 0.2, blue: 0.6))
        view.properties[.size] = .size(Size2(width: 101, height: 101))
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(Size2(width: 101, height: 101))
        screen.children = [view]
        let picture = try #require(ViewerSnapshot.bitmap(of: PaperModel.Document(screen: screen)))
        func brightness(_ x: Int, _ y: Int) -> Int { ShaderViewTests.color(picture, x, y).reduce(0, +) }
        // The middle column and row are as bright as the vapor on either side of them.
        for along in 30...70 {
            let column = brightness(50, along), beside = (brightness(49, along) + brightness(51, along)) / 2
            #expect(abs(column - beside) < 90, "column at \(along): \(column) against \(beside)")
            let row = brightness(along, 50), around = (brightness(along, 49) + brightness(along, 51)) / 2
            #expect(abs(row - around) < 90, "row at \(along): \(row) against \(around)")
        }
    }

    // MARK: Icons

    @Test func drawnIconsAreHeldToTheirLimitWithoutLettingGoOfEveryOne() throws {
        let renderer = LayerRenderer()
        renderer.contentsScale = 1
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(Size2(width: 400, height: 400))
        // More sizes of one icon than are kept, a frame each, as a cable that grows it does.
        for size in 1...450 {
            var icon = Layer.new(.symbol, name: "Icon")
            icon.properties[.symbol] = .text("lucide:heart")
            icon.properties[.size] = .size(Size2(width: Double(size % 300 + 8), height: Double(size % 300 + 8)))
            screen.children = [icon]
            renderer.render(ResolvedLayer(screen))
        }
        let use = renderer.symbolCacheUse
        #expect(use.entries > 100 && use.entries <= 400, "\(use)")
        #expect(use.bytes <= LayerRenderer.mostSymbolBytes)
    }

    @Test func theFacesARendererHasHeardOfAreHeldToALimit() {
        let renderer = LayerRenderer()
        var heard = 0
        renderer.onFont = { _, _, _ in heard += 1 }
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(Size2(width: 200, height: 200))
        for index in 0..<(LayerRenderer.mostReportedFonts + 50) {
            var text = Layer.new(.text)
            text.properties[.text] = .text("Hi")
            text.properties[.fontFamily] = .text("Family \(index)")
            screen.children = [text]
            renderer.render(ResolvedLayer(screen))
        }
        #expect(heard == LayerRenderer.mostReportedFonts + 50)
        #expect(renderer.reportedFontCount <= LayerRenderer.mostReportedFonts)
    }
}
