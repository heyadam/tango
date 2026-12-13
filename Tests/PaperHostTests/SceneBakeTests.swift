import CoreGraphics
import Foundation
import ImageIO
import PaperEngine
import PaperGallery
import PaperModel
import Testing
import simd
@testable import PaperHost
@testable import PaperRender

/// What a shared page is given to draw scene views (`SceneBake`, `Web/SCENES.md`): every
/// gallery scene bakes, and each format reads back as what the Mac draws.
///
/// `TANGO_DUMP_SCENES=<folder> swift test --filter SceneBakeTests` also writes, for the web
/// player's checks (`Web/player/README.md`): `<folder>/<id>/scenes.json` for each gallery
/// scene and the hand-made ones, `<folder>/docs/<id>.tango` (each scene view alone, its
/// scene frozen as it is after `seconds`) and `<folder>/matrices.json` (cameras and
/// placements the TS tests compare with).
@MainActor
@Suite struct SceneBakeTests {
    static let dump = ProcessInfo.processInfo.environment["TANGO_DUMP_SCENES"].map { URL(fileURLWithPath: $0) }

    /// The gallery's examples with scene views, and how far into each the picture is taken.
    static let gallery: [(id: String, seconds: Double)] = [("product", 1), ("forecast", 2)]

    // MARK: Formats

    @Test func sharedExponentKeepsLightToItsPrecision() {
        for value in [SIMD3<Float>(0, 0, 0), SIMD3(1, 0.5, 0.25), SIMD3(0.001, 0.02, 0.3), SIMD3(4000, 12, 0.5), SIMD3(70000, 1, 0)] {
            let back = SceneBake.light(rgb9e5: SceneBake.rgb9e5(value.x, value.y, value.z))
            let largest = min(max(value.x, value.y, value.z), 65408)
            for channel in 0..<3 {
                // Nine bits under the largest channel's exponent.
                #expect(abs(back[channel] - min(value[channel], 65408)) <= largest / 256 + 1e-6, "\(value) → \(back)")
            }
        }
        #expect(SceneBake.rgb9e5(-1, .nan, .infinity) == 0)
    }

    @Test func bytesDealtIntoPlanesComeBack() throws {
        let bytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 13) })
        for planes in [1, 3, 4] {
            let blob = SceneBake.blob(bytes, planes: planes)
            #expect(SceneBake.bytes(of: blob) == bytes, "\(planes) planes")
        }
        #expect(SceneBake.blob(Data([1, 2, 3]), planes: 4).planes == nil)
    }

    @Test func aMeshReadsBackWithinItsQuantization() throws {
        let mesh = try #require(SceneMesh.shape(.torus))
        let baked = SceneBake.mesh(mesh)
        #expect(baked.vertices == mesh.positions.count && baked.indices == mesh.indices.count && !baked.index32)
        let bytes = try #require(SceneBake.bytes(of: baked.data))
        #expect(bytes.count == baked.data.bytes && bytes.count == baked.vertices * 20 + baked.indices * 2)
        let low = SIMD3(baked.low[0], baked.low[1], baked.low[2]), high = SIMD3(baked.high[0], baked.high[1], baked.high[2])
        bytes.withUnsafeBytes { raw in
            for index in stride(from: 0, to: mesh.positions.count, by: 37) {
                let at = index * 20
                let p = SIMD3(Float(raw.load(fromByteOffset: at, as: UInt16.self)), Float(raw.load(fromByteOffset: at + 2, as: UInt16.self)),
                              Float(raw.load(fromByteOffset: at + 4, as: UInt16.self))) / 65535 * (high - low) + low
                let n = SIMD3(Float(raw.load(fromByteOffset: at + 8, as: Int16.self)), Float(raw.load(fromByteOffset: at + 10, as: Int16.self)),
                              Float(raw.load(fromByteOffset: at + 12, as: Int16.self))) / 32767
                #expect(simd_distance(p, mesh.positions[index]) < 1e-4)
                #expect(simd_distance(n, mesh.normals[index]) < 1e-4)
            }
            for (place, index) in mesh.indices.enumerated() where place % 11 == 0 {
                #expect(UInt32(raw.load(fromByteOffset: baked.vertices * 20 + place * 2, as: UInt16.self)) == index)
            }
        }
    }

    @Test func aSectionRoundTripsThroughJSON() async throws {
        let (section, _) = await SceneBake.bundleSection(for: Self.shapesPackage(.studio))
        let data = try section.jsonData()
        #expect(try JSONDecoder().decode(SceneBake.Section.self, from: data) == section)
        let object = try section.jsonObject()
        #expect(object["version"] as? Int == SceneBake.version)
        #expect(Set(section.shapes.keys) == Set(SceneObject.Shape.builtIn.filter { $0 == .cloud || SceneMesh.shape($0) != nil }.map(\.rawValue)))
    }

    @Test func aDocumentWithoutScenesBakesNothing() async throws {
        let (section, notes) = await SceneBake.bundleSection(for: DocumentPackage(document: PaperModel.Document()))
        #expect(section.meshes.isEmpty && section.environments.isEmpty && section.cloudNoise == nil && notes.isEmpty)
    }

    // MARK: What the gallery bakes

    @Test func everyGalleryScenesBakes() async throws {
        try #require(SceneRendering.shared != nil)
        var report: [String] = []
        for (id, seconds) in Self.gallery {
            let package = try #require(Gallery.items.first { $0.id == id }).package()
            let client = SceneAssetClient(assets: { package.assets }, fetches: false)
            let files = SceneBake.Files(model: client.model, environment: client.environment, texture: client.texture, modelMaps: client.modelMaps)
            let start = ContinuousClock.now
            let (section, notes) = await SceneBake.bundleSection(for: package, files: files)
            let took = (ContinuousClock.now - start) / .milliseconds(1)
            let json = try section.jsonData()
            let sizes = section.sizes
            report.append("\(id): \(json.count) bytes of JSON (meshes \(sizes.meshes), textures \(sizes.textures), environments \(sizes.environments), noise \(sizes.noise)) in \(Int(took)) ms; notes: \(notes)")
            #expect(json.count < 8_000_000, "\(id) bakes too much")
            switch id {
            case "product":
                let horse = try #require(section.models["polyhaven:horse_statue_01@1k"])
                #expect(horse.problem == nil && !horse.parts.isEmpty)
                #expect(horse.parts.allSatisfy { section.meshes[$0.mesh] != nil })
                #expect(section.modelMaps["polyhaven:horse_statue_01@1k"]?.normal != nil)
                #expect(section.modelMaps["polyhaven:horse_statue_01@1k"]?.arm != nil)
                #expect(section.cloudNoise == nil)
            case "forecast":
                let noise = try #require(section.cloudNoise)
                #expect(noise.size == 64 && noise.data.bytes == 64 * 64 * 64 * 4)
            default: break
            }
            if let dump = Self.dump {
                try Self.write(section, notes: notes, to: dump.appendingPathComponent(id))
                try Self.writeAlone(package, seconds: seconds, as: id, to: dump.appendingPathComponent("docs"))
            }
        }
        print(report.joined(separator: "\n"))
    }

    @Test func anHDRIBakesAsTheMacPrefiltersIt() async throws {
        try #require(SceneRendering.shared != nil)
        // A small HDRI: a bright band round the horizon, darker above and below.
        let width = 64, height = 32
        let text = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(height) +X \(width)\n"
        var bytes = Data(text.utf8)
        for y in 0..<height {
            for _ in 0..<width {
                let bright: Float = abs(Float(y) - 15.5) < 3 ? 8 : 0.25
                let word = Self.rgbe(bright, bright * 0.8, bright * 0.6)
                bytes.append(contentsOf: word)
            }
        }

        var package = Self.shapesPackage(.studio)
        package.assets["band.hdr"] = bytes
        package.document.screen.children[0].scene?.values["environment"] = .text("band.hdr")
        let (section, notes) = await SceneBake.bundleSection(for: package)
        #expect(notes.isEmpty, "\(notes)")
        let environment = try #require(section.environments["band.hdr"])
        #expect(environment.width == width && environment.height == height && environment.levels == 5)
        #expect(environment.blurredWidth == SceneEnvironment.blurredWidth)
        let sharp = try #require(SceneBake.bytes(of: environment.radiance))
        #expect(sharp.count == width * height * 4)
        let blurred = try #require(SceneBake.bytes(of: environment.blurred))
        let levelBytes = (0..<5).reduce(0) { $0 + max(256 >> $1, 1) * max(128 >> $1, 1) * 4 }
        #expect(blurred.count == levelBytes)
        let middle = sharp.withUnsafeBytes { SceneBake.light(rgb9e5: $0.load(fromByteOffset: (16 * width + 5) * 4, as: UInt32.self)) }
        #expect(abs(middle.x - 8) < 0.1)
        // The roughest level is a blur: the band has spread, so the pole is brighter than its 0.25.
        let pole = blurred.withUnsafeBytes { SceneBake.light(rgb9e5: $0.load(fromByteOffset: levelBytes - 16 * 8 * 4 + 4, as: UInt32.self)) }
        #expect(pole.x > 0.3)
    }

    /// Writes the hand-made scenes, which cover every shape and kind of material.
    @Test func handMadeScenesBake() async throws {
        try #require(SceneRendering.shared != nil)
        for look in Look.allCases {
            let package = Self.shapesPackage(look)
            let (section, notes) = await SceneBake.bundleSection(for: package)
            #expect(notes.isEmpty, "\(notes)")
            #expect(section.models["label.usdz"]?.parts.isEmpty == false)
            #expect(section.materials["checker.png"]?.baseColor == "checker.png")
            #expect(section.cloudNoise != nil)
            if let dump = Self.dump {
                try Self.write(section, notes: notes, to: dump.appendingPathComponent("shapes-\(look.rawValue)"))
                try Self.writeAlone(package, seconds: 0, as: "shapes-\(look.rawValue)", to: dump.appendingPathComponent("docs"))
            }
        }
        if let dump = Self.dump { try Self.writeMatrices(to: dump) }
    }

    /// With `TANGO_DUMP_SCENES`, bakes every document in `<folder>/bake/` too, each into
    /// `<folder>/<name>/scenes.json`: variants made by hand while comparing.
    @Test func documentsLeftToBakeBake() async throws {
        guard let dump = Self.dump else { return }
        let folder = dump.appendingPathComponent("bake")
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "tango" {
            let package = try DocumentPackage(fileWrapper: FileWrapper(url: url))
            let (section, notes) = await SceneBake.bundleSection(for: package)
            try Self.write(section, notes: notes, to: dump.appendingPathComponent(url.deletingPathExtension().lastPathComponent))
        }
    }

    // MARK: Hand-made scenes

    enum Look: String, CaseIterable {
        case studio, sunset, daylight
    }

    static func shapesPackage(_ look: Look) -> DocumentPackage {
        func object(_ id: String, _ shape: SceneObject.Shape, _ x: Double, _ y: Double, _ z: Double, _ values: [String: Value] = [:]) -> SceneObject {
            var all = values
            all["x"] = .number(x)
            all["y"] = .number(y)
            all["z"] = .number(z)
            return SceneObject(id: id, name: id, shape: shape, values: all)
        }
        func color(_ r: Double, _ g: Double, _ b: Double) -> Value { .color(ColorValue(red: r, green: g, blue: b)) }
        let objects: [SceneObject] = [
            object("floor", .plane, 0, -0.75, 0, ["scale": .number(6), "color": color(0.55, 0.56, 0.6), "roughness": .number(0.7)]),
            object("box", .box, -1.4, -0.35, -0.6, ["scale": .number(0.7), "rotationY": .number(25), "color": color(0.85, 0.2, 0.15)]),
            object("rounded", .roundedBox, -0.5, -0.35, -0.9, ["scale": .number(0.7), "rotationY": .number(-15), "texture": .text("checker.png"), "textureScale": .number(2)]),
            object("gold", .sphere, 0.45, -0.35, -0.8, ["scale": .number(0.75), "color": color(1, 0.78, 0.34), "metalness": .number(1), "roughness": .number(0.18)]),
            object("cylinder", .cylinder, 1.35, -0.35, -0.6, ["scale": .number(0.65), "color": color(0.2, 0.55, 0.3), "roughness": .number(0.9)]),
            object("cone", .cone, -1.25, -0.4, 0.55, ["scale": .number(0.6), "color": color(1, 0.55, 0.1), "emission": .number(2.5)]),
            object("glass", .capsule, -0.35, -0.3, 0.7, [
                "scale": .number(0.9), "rotationZ": .number(70), "color": color(0.8, 0.95, 1), "transmission": .number(0.9),
                "roughness": .number(0.05), "ior": .number(1.5),
            ]),
            object("soft", .torus, 0.6, -0.4, 0.55, ["scale": .number(0.8), "rotationX": .number(-30), "color": color(0.95, 0.95, 1), "softness": .number(0.8)]),
            object("label", .model, 1.45, -0.35, 0.6, ["scale": .number(0.6), "rotationY": .number(-30)]),
            object("snow", .particles, 0, 0.6, 0, [
                "particle": .text("Sphere"), "count": .number(600), "time": .number(1.3), "spreadX": .number(4), "spreadY": .number(1.6),
                "spreadZ": .number(2.5), "velocityY": .number(-0.4), "size": .number(0.04), "sway": .number(0.1), "color": color(1, 1, 1),
                "emission": .number(0.4),
            ]),
            object("puff", .cloud, 0.2, 1.05, -1.6, ["scaleX": .number(2.2), "scaleY": .number(0.9), "scaleZ": .number(1.2), "seed": .number(2), "density": .number(1.1)]),
        ]
        var scene = SceneUse(objects: objects, values: [
            "cameraYaw": .number(18), "cameraPitch": .number(16), "cameraDistance": .number(5.2), "fieldOfView": .number(40),
            "lightYaw": .number(-40), "lightPitch": .number(45), "bloom": .number(0.5),
        ])
        scene.objects[8].model = "label.usdz"
        switch look {
        case .studio:
            break
        case .sunset:
            scene.values["environment"] = .text("Sunset")
            scene.values["backdrop"] = .bool(true)
            scene.values["exposure"] = .number(1.2)
        case .daylight:
            scene.values["environment"] = .text("Daylight")
            scene.values["backdrop"] = .bool(true)
            scene.values["cameraYaw"] = .number(-35)
            scene.values["cameraPitch"] = .number(30)
            scene.values["lightIntensity"] = .number(4)
        }
        var view = Layer.new(.scene, name: "Scene")
        view.scene = scene
        view.properties[.position] = .point(Point2(x: 0, y: 0))
        view.properties[.size] = .size(Size2(width: 360, height: 480))
        view.properties[.cornerRadius] = .number(28)
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(Size2(width: 360, height: 480))
        screen.children = [view]
        let label = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/models/label.usdz")
        return DocumentPackage(
            document: PaperModel.Document(screen: screen),
            assets: ["label.usdz": (try? Data(contentsOf: label)) ?? Data(), "checker.png": checker()]
        )
    }

    /// A small checkerboard, two colors, as PNG.
    static func checker() -> Data {
        let side = 64
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for y in 0..<8 {
            for x in 0..<8 {
                context.setFillColor((x + y) % 2 == 0 ? CGColor(red: 0.95, green: 0.9, blue: 0.75, alpha: 1) : CGColor(red: 0.2, green: 0.3, blue: 0.7, alpha: 1))
                context.fill(CGRect(x: x * 8, y: y * 8, width: 8, height: 8))
            }
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func rgbe(_ r: Float, _ g: Float, _ b: Float) -> [UInt8] {
        let largest = max(r, g, b)
        guard largest > 1e-32 else { return [0, 0, 0, 0] }
        let exponent = Int(ceil(log2(largest)))
        let scale = 256 / pow(2, Float(exponent))
        return [UInt8(min(r * scale, 255)), UInt8(min(g * scale, 255)), UInt8(min(b * scale, 255)), UInt8(exponent + 128)]
    }

    // MARK: Writing for the web player's checks

    static func write(_ section: SceneBake.Section, notes: [String], to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try section.jsonData().write(to: folder.appendingPathComponent("scenes.json"))
        try JSONSerialization.data(withJSONObject: notes).write(to: folder.appendingPathComponent("scene-notes.json"))
    }

    /// Each scene view of the document alone on a screen of its size, its scene frozen as
    /// running the document `seconds` makes it (cables and scripts included): a picture of
    /// it from the Mac and from the page then shows only the scene.
    static func writeAlone(_ package: DocumentPackage, seconds: Double, as id: String, to folder: URL) throws {
        let runtime = Runtime(document: package.document)
        var asked: [NetworkRequest] = []
        runtime.requestHandler = { asked.append($0) }
        for _ in 0...Int(seconds * 60) {
            _ = runtime.tick(dt: 1.0 / 60)
            for request in asked {
                if let kind = PolyHaven.listingKind(of: request.url), let kept = package.assets[PolyHaven.listingAsset(kind)] {
                    runtime.complete(request.id, with: NetworkResponse(status: 200, body: kept))
                } else {
                    runtime.complete(request.id, with: NetworkResponse(status: 0, error: "offline"))
                }
            }
            asked = []
        }
        var found: [ResolvedLayer] = []
        func walk(_ layer: ResolvedLayer) {
            if layer.scene != nil { found.append(layer) }
            layer.children.forEach(walk)
        }
        walk(runtime.resolved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, layer) in found.enumerated() {
            let size = layer.size
            var view = Layer.new(.scene, name: "Scene")
            view.scene = layer.scene
            view.properties[.position] = .point(Point2(x: 0, y: 0))
            view.properties[.size] = .size(size)
            view.properties[.cornerRadius] = layer.value(.cornerRadius)
            var screen = Layer.new(.screen)
            screen.properties[.size] = .size(size)
            // Dark, so what is see-through in the scene shows as much as what is not.
            screen.properties[.fill] = .color(ColorValue(red: 0.08, green: 0.09, blue: 0.12))
            screen.children = [view]
            var alone = package
            alone.document = PaperModel.Document(screen: screen)
            let name = index == 0 ? id : "\(id)-\(index)"
            let url = folder.appendingPathComponent(name + ".tango")
            try? FileManager.default.removeItem(at: url)
            try alone.write(to: url)
        }
    }

    /// Cameras and placements, for the TS tests to hold the page's matrices to.
    static func writeMatrices(to folder: URL) throws {
        var cases: [[String: Any]] = []
        let scenes: [(String, [String: Value])] = [
            ("default", [:]),
            ("turned", ["cameraYaw": .number(-35), "cameraPitch": .number(30), "cameraDistance": .number(5.2), "fieldOfView": .number(40)]),
            ("steep", ["cameraYaw": .number(200), "cameraPitch": .number(95), "cameraDistance": .number(0.01), "fieldOfView": .number(170)]),
        ]
        for (name, values) in scenes {
            let scene = SceneUse(values: values)
            for aspect: Float in [0.75, 1.6] {
                cases.append([
                    "name": name, "values": try JSONSerialization.jsonObject(with: JSONEncoder().encode(values)), "aspect": aspect,
                    "view": SceneBake.numbers(SceneMath.view(of: scene)),
                    "projection": SceneBake.numbers(SceneMath.projection(of: scene, aspect: aspect)),
                    "eye": { let e = SceneMath.cameraPosition(of: scene); return [e.x, e.y, e.z] }(),
                ])
            }
        }
        let object = SceneObject(id: "a", shape: .box, values: [
            "x": .number(0.3), "y": .number(-1), "z": .number(2), "rotationX": .number(20), "rotationY": .number(-30),
            "rotationZ": .number(45), "scale": .number(1.5), "scaleY": .number(0.5),
        ])
        let placement: [String: Any] = [
            "values": try JSONSerialization.jsonObject(with: JSONEncoder().encode(object.values)),
            "matrix": SceneBake.numbers(SceneMath.placement(of: object)),
        ]
        let data = try JSONSerialization.data(withJSONObject: ["cameras": cases, "placement": placement], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("matrices.json"))
    }
}
