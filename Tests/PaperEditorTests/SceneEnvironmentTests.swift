import AppKit
import Foundation
import PaperEngine
import PaperHost
import PaperModel
@testable import PaperRender
import Testing
@testable import PaperEditor

/// HDRIs as a scene's surroundings: read from a Radiance `.hdr`, mirrored sharp, gathered
/// blurred, turned, and drawn behind everything when asked.
@Suite struct SceneEnvironmentTests {
    /// A Radiance picture whose every pixel `color(x, y)` gives, in light (1 is white).
    static func hdr(width: Int, height: Int, runLength: Bool = false, _ color: (Int, Int) -> SIMD3<Float>) -> Data {
        var data = Data("#?RADIANCE\n# made by a test\nFORMAT=32-bit_rle_rgbe\n\n-Y \(height) +X \(width)\n".utf8)
        for y in 0..<height {
            var pixels: [[UInt8]] = []
            for x in 0..<width {
                let c = color(x, y)
                let most = max(c.x, max(c.y, c.z))
                if most < 1e-32 { pixels.append([0, 0, 0, 0]); continue }
                var exponent: Int32 = 0
                let mantissa = frexpf(most, &exponent)
                let scale = mantissa * 256 / most
                pixels.append([UInt8(c.x * scale), UInt8(c.y * scale), UInt8(c.z * scale), UInt8(exponent + 128)])
            }
            if runLength {
                data.append(contentsOf: [2, 2, UInt8(width >> 8), UInt8(width & 0xFF)])
                // Each channel as one run of literals at most 128 long.
                for channel in 0..<4 {
                    var x = 0
                    while x < width {
                        let count = min(128, width - x)
                        data.append(UInt8(count))
                        for index in x..<(x + count) { data.append(pixels[index][channel]) }
                        x += count
                    }
                }
            } else {
                for pixel in pixels { data.append(contentsOf: pixel) }
            }
        }
        return data
    }

    @Test func aRadiancePictureIsReadFlatOrRunLengthAndWhatIsNotOneIsRefused() throws {
        for runLength in [false, true] {
            let data = Self.hdr(width: 16, height: 8, runLength: runLength) { _, y in y < 4 ? SIMD3<Float>(4, 0, 0) : SIMD3<Float>(0, 0, 0.5) }
            let picture = try #require(RadianceHDR.decode(data))
            #expect(picture.width == 16 && picture.height == 8)
            #expect(picture.pixels[0] == 4 && picture.pixels[2] == 0)
            #expect(picture.pixels[(7 * 16) * 3 + 2] == 0.5)
        }
        // The old run-length: a red pixel, then "the one before, three more times".
        let old = try #require(RadianceHDR.decode(Data("#?RADIANCE\n\n-Y 1 +X 4\n".utf8) + Data([128, 0, 0, 129, 1, 1, 1, 3])))
        #expect(old.pixels == [1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0])
        // A run with nothing before it, or past the row, is refused.
        #expect(RadianceHDR.decode(Data("#?RADIANCE\n\n-Y 1 +X 4\n".utf8) + Data([1, 1, 1, 3, 128, 0, 0, 129])) == nil)
        #expect(RadianceHDR.decode(Data("#?RADIANCE\n\n-Y 1 +X 4\n".utf8) + Data([128, 0, 0, 129, 1, 1, 1, 9])) == nil)
        #expect(RadianceHDR.decode(Data("not a picture".utf8)) == nil)
        #expect(RadianceHDR.decode(Data("#?RADIANCE\nFORMAT=32-bit_rle_xyze\n\n-Y 1 +X 1\n".utf8) + Data([1, 1, 1, 128])) == nil)
        #expect(RadianceHDR.decode(Data("#?RADIANCE\n\n-Y 99999 +X 99999\n".utf8)) == nil)
        // A height so large that times the width it would not fit a number: refused, not a crash.
        #expect(RadianceHDR.decode(Data("#?RADIANCE\n\n-Y 9223372036854775807 +X 8\n".utf8)) == nil)
        // Cut short: refused, not read past its end.
        let whole = Self.hdr(width: 16, height: 8, runLength: true) { _, _ in SIMD3<Float>(1, 1, 1) }
        #expect(RadianceHDR.decode(whole.prefix(whole.count - 10)) == nil)
    }

    static func scene(_ objects: [SceneObject], _ values: [String: Value]) -> PaperModel.Document {
        var all = values
        all["lightIntensity"] = all["lightIntensity"] ?? .number(0)
        if all["environment"] == nil { all["environment"] = .text("sky.hdr") }
        return SceneViewTests.document(objects, values: all)
    }

    static let mirror = SceneObject(id: "m", name: "Mirror", shape: .sphere, values: [
        "metalness": .number(1), "roughness": .number(0), "color": .color(.white), "scale": .number(1.4),
    ])

    /// Red above the horizon, blue below.
    static let redOverBlue = hdr(width: 64, height: 32) { _, y in y < 16 ? SIMD3<Float>(2, 0, 0) : SIMD3<Float>(0, 0, 2) }
    /// Green round the left (-x), red round the right (+x).
    static let greenLeftRedRight = hdr(width: 64, height: 32) { x, _ in x < 32 ? SIMD3<Float>(0, 2, 0) : SIMD3<Float>(2, 0, 0) }

    @Test func anOversizedHDRIIsRejectedBeforeDecoding() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tango-sky-\(UUID().uuidString).hdr")
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.redOverBlue.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        do {
            try handle.truncate(atOffset: UInt64(SceneEnvironments.mostBytes + 1))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        switch SceneEnvironments.prepare(file) {
        case .success: Issue.record("The oversized HDRI was decoded.")
        case .failure(let problem): #expect(problem.message == "The HDRI file is too large.")
        }
    }

    @Test func anOversizedHDRILinkAndADirectoryAreRejected() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("tango-sky-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }

        let file = directory.appendingPathComponent("sky.hdr")
        try Self.redOverBlue.write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        do {
            try handle.truncate(atOffset: UInt64(SceneEnvironments.mostBytes + 1))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        let link = directory.appendingPathComponent("link.hdr")
        try files.createSymbolicLink(at: link, withDestinationURL: file)

        for (url, message) in [(link, "The HDRI file is too large."), (directory, "The file could not be read.")] {
            switch SceneEnvironments.prepare(url) {
            case .success: Issue.record("Unexpectedly decoded \(url.lastPathComponent).")
            case .failure(let problem): #expect(problem.message == message)
            }
        }
    }

    @Test func aMirrorShowsTheHDRIAndTurningItTurnsWhatItShows() throws {
        try #require(LayerRenderer.drawsScenes)
        let document = Self.scene([Self.mirror], ["rayTracing": .bool(false)])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["sky.hdr": Self.redOverBlue])
        SceneViewTests.keep(picture, "hdri-mirror")
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3<Float>(0, 0.45, 0.4), in: document)))
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(picture, at: SIMD3<Float>(0, -0.45, 0.4), in: document)))

        let sides = ViewerSnapshot.bitmap(of: document, assets: ["sky.hdr": Self.greenLeftRedRight])
        let left = try SceneViewTests.color(sides, at: SIMD3(-0.55, 0, 0.3), in: document)
        let right = try SceneViewTests.color(sides, at: SIMD3<Float>(0.55, 0, 0.3), in: document)
        #expect(SceneViewTests.isMostly(1, left), "\(left)")
        #expect(SceneViewTests.isMostly(0, right), "\(right)")
        let turned = Self.scene([Self.mirror], ["rayTracing": .bool(false), "environmentRotation": .number(180)])
        let swapped = ViewerSnapshot.bitmap(of: turned, assets: ["sky.hdr": Self.greenLeftRedRight])
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(swapped, at: SIMD3(-0.55, 0, 0.3), in: turned)))
        #expect(SceneViewTests.isMostly(1, try SceneViewTests.color(swapped, at: SIMD3<Float>(0.55, 0, 0.3), in: turned)))
    }

    @Test func aMatteThingGathersTheHDRIBlurredAndIntensityScalesIt() throws {
        try #require(LayerRenderer.drawsScenes)
        let chalk = SceneObject(id: "c", shape: .sphere, values: ["roughness": .number(1), "color": .color(.white), "scale": .number(1.4)])
        let even = Self.hdr(width: 64, height: 32) { _, _ in SIMD3<Float>(0.6, 0.6, 0.6) }
        let lit = Self.scene([chalk], ["rayTracing": .bool(false)])
        let picture = ViewerSnapshot.bitmap(of: lit, assets: ["sky.hdr": even])
        let middle = try SceneViewTests.color(picture, at: SIMD3<Float>(0, 0, 0.7), in: lit)
        // Even light from everywhere: grey, lit, and the same all round.
        #expect(middle[0] > 60 && abs(middle[0] - middle[2]) < 12, "\(middle)")
        let top = try SceneViewTests.color(picture, at: SIMD3<Float>(0, 0.5, 0.45), in: lit)
        #expect(abs(top[0] - middle[0]) < 30, "\(top) against \(middle)")
        let dim = Self.scene([chalk], ["rayTracing": .bool(false), "environmentIntensity": .number(0.2)])
        let darker = try SceneViewTests.color(ViewerSnapshot.bitmap(of: dim, assets: ["sky.hdr": even]), at: SIMD3<Float>(0, 0, 0.7), in: dim)
        #expect(darker[0] + 25 < middle[0], "\(darker) against \(middle)")
    }

    @Test func aFrameThatDoesNotWaitGetsTheHDRIOnceItIsReadInTheBackground() async throws {
        let environments = try #require(SceneRendering.shared?.environments)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tango-sky-\(UUID().uuidString).hdr")
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.redOverBlue.write(to: file)
        var loaded = false
        let observer = NotificationCenter.default.addObserver(forName: LayerRenderer.sceneEnvironmentDidLoad, object: nil, queue: nil) { note in
            if note.object as? URL == file { MainActor.assumeIsolated { loaded = true } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        #expect(environments.environment(at: file, waits: false) == nil)
        await eventually { loaded }
        #expect(loaded)
        #expect(environments.environment(at: file, waits: false) != nil)
    }

    @Test func theBackdropFillsTheViewOnlyWhenAsked() throws {
        try #require(LayerRenderer.drawsScenes)
        let small = SceneObject(id: "s", shape: .sphere, values: ["scale": .number(0.2), "color": .color(.white)])
        let red = Self.hdr(width: 32, height: 16) { _, _ in SIMD3<Float>(3, 0, 0) }
        let behind = Self.scene([small], ["backdrop": .bool(true)])
        let picture = ViewerSnapshot.bitmap(of: behind, assets: ["sky.hdr": red])
        SceneViewTests.keep(picture, "hdri-backdrop")
        // The view's corner: the HDRI fills it. Without a backdrop the screen's white shows.
        #expect(SceneViewTests.isMostly(0, ShaderViewTests.color(picture, 24, 34)))
        let clear = Self.scene([small], [:])
        #expect(ShaderViewTests.near(ShaderViewTests.color(ViewerSnapshot.bitmap(of: clear, assets: ["sky.hdr": red]), 24, 34), SceneViewTests.white))
        // A preset can stand behind too.
        let studio = Self.scene([small], ["backdrop": .bool(true), "environment": .text("Sunset")])
        #expect(!ShaderViewTests.near(ShaderViewTests.color(ViewerSnapshot.bitmap(of: studio), 24, 34), SceneViewTests.white))
    }

    @Test func anHDRIThatIsNotThereOrNotOneIsTheStudio() throws {
        try #require(LayerRenderer.drawsScenes)
        let studio = Self.scene([Self.mirror], ["environment": .text("Studio"), "rayTracing": .bool(false)])
        let expected = try SceneViewTests.color(ViewerSnapshot.bitmap(of: studio), at: SIMD3<Float>(0, 0.3, 0.6), in: studio)
        for (name, assets) in [("missing.hdr", [String: Data]()), ("sky.hdr", ["sky.hdr": Data("nope".utf8)]), ("polyhaven:nowhere@1k", [:])] {
            let document = Self.scene([Self.mirror], ["environment": .text(name), "rayTracing": .bool(false)])
            let color = try SceneViewTests.color(ViewerSnapshot.bitmap(of: document, assets: assets), at: SIMD3<Float>(0, 0.3, 0.6), in: document)
            #expect(color == expected, "\(name)")
        }
        let renderer = LayerRenderer()
        SceneAssetClient(assets: { ["sky.hdr": Data("nope".utf8)] }, fetches: false).attach(to: renderer)
        #expect(renderer.environmentProblem("sky.hdr")?.contains("Radiance") == true)
    }

    @Test func aCabledPolyHavenHDRIDrawsFromTheDocumentWithNothingFetched() throws {
        try #require(LayerRenderer.drawsScenes)
        // The listing the patch chose from and the HDRI it chose, as a saved document carries them.
        let listing = try #require(PolyHaven.slimmed(Data(#"{"dusk": {"name": "Dusk", "download_count": 5, "categories": ["outdoor"], "tags": [], "authors": {"A": "All"}, "files_hash": "x"}}"#.utf8)))
        var document = Self.scene([Self.mirror], ["rayTracing": .bool(false), "environment": .text("Studio")])
        let view = try #require(document.screen.children.first)
        let scenePatch = try #require(document.graph.viewNode(layer: view.id))
        let patch = document.graph.add(PatchNode(kind: PatchKind.polyHavenHDRI))
        document.graph.connect(from: PortRef(node: patch, port: "environment"), to: PortRef(node: scenePatch.id, port: "scene.environment"))
        let assets = [PolyHaven.listingAsset(.hdri): listing, "web.polyhaven.dusk.1k.hdr": Self.redOverBlue]
        let picture = ViewerSnapshot.bitmap(of: document, assets: assets, seconds: 0.1)
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3<Float>(0, 0.45, 0.4), in: document)))
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(picture, at: SIMD3<Float>(0, -0.45, 0.4), in: document)))
        #expect(String(decoding: listing, as: UTF8.self).contains("files_hash") == false)
        // Its thumbnail is not fetched in a picture, so Loading settles off.
        let host = ViewerSnapshot.host(of: document, assets: assets, registry: .standard, margin: 0, startScreen: nil)
        for _ in 0..<4 { host.step(dt: 1.0 / 60) }
        #expect(host.runtime.outputValue(PortRef(node: patch, port: "loading")) == .bool(false))
        #expect(host.runtime.outputValue(PortRef(node: patch, port: "environment")) == .text("polyhaven:dusk@1k"))
    }

    @Test(.enabled("this GPU traces no rays") { await LayerRenderer.tracesRays }) func raysReadTheHDRIToo() throws {
        let document = Self.scene([Self.mirror], ["rayTracing": .bool(true)])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["sky.hdr": Self.redOverBlue])
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3<Float>(0, 0.45, 0.4), in: document)))
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(picture, at: SIMD3<Float>(0, -0.45, 0.4), in: document)))
        // The same picture every time.
        let again = ViewerSnapshot.bitmap(of: document, assets: ["sky.hdr": Self.redOverBlue])
        #expect(picture?.tiffRepresentation == again?.tiffRepresentation)
    }

    @Test func eightKHeaderHeadroomPassesSizeCheck() throws {
        // Past raw 128 MiB pixels and up to the exact 64 KiB header headroom: prepare must
        // reach decoding rather than failing the pre-read size cap.
        #expect(SceneEnvironments.mostBytes >= RadianceHDR.mostPixels * 4 + 64 * 1024)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tango-sky-8k-\(UUID().uuidString).hdr")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(FileManager.default.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        do {
            try handle.truncate(atOffset: UInt64(SceneEnvironments.mostBytes))
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        switch SceneEnvironments.prepare(file) {
        case .success: Issue.record("An empty 8K-headroom file should fail magic header decoding.")
        case .failure(let problem): #expect(problem.message == "The file is not a Radiance HDR picture.")
        }
    }
}
