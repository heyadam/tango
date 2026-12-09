import AVFoundation
import Foundation
import ImageIO
import JavaScriptCore
import Testing
import UniformTypeIdentifiers
import Vision
import PaperEngine
import PaperGallery
import PaperModel
import PaperRender
@testable import PaperEditor

/// File > Share…: the bundle of Web/BUNDLE.md (`ShareBundle`), the page around it
/// (`SharePage`), the assets made fit for browsers (`ShareMedia`) and the page's QR code.
@Suite struct ShareBundleTests {
    nonisolated static let examples = ["player", "kit", "card", "holo", "flow", "header", "pinch", "video", "forecast", "chat"]

    func example(_ id: String) throws -> DocumentPackage {
        try #require(Gallery.item(id)).load()
    }

    func bundle(_ package: DocumentPackage, title: String = "Test", note: String = "", prototype: Bool = true) async throws -> ShareBundle {
        try await ShareBundle.make(package: package, options: .init(title: title, note: note, includesPrototype: prototype))
    }

    /// A runtime with a stand-in engine, so the page can be made without `scripts/build-web.sh`.
    let runtime = WebRuntime(
        player: "var Tango = { boot: function () { return Promise.resolve(); } }; // </script> inside",
        engine: Data("\0asm-not-really".utf8) + Data(repeating: 7, count: 4096),
        qr: "/* qr */"
    )

    // MARK: Gallery examples

    @Test(arguments: examples)
    func everyShaderAssetAndSymbolIsAccountedFor(_ id: String) async throws {
        let package = try example(id)
        let bundle = try await bundle(package)
        var document = package.document
        document.normalize()
        let walk = DocumentWalk(DocumentStore.settled(package.document, registry: .standard), registry: PatchRegistry.standard.with(components: document.components))

        // Every distinct shader is in the bundle, translated or with its problem; and each
        // problem names a view.
        #expect(Set(bundle.shaders.map(\.source)) == Set(walk.shaderSources))
        #expect(bundle.shaders.count == Set(bundle.shaders.map(\.source)).count)
        for shader in bundle.shaders {
            if case let .failure(problem) = shader.translation {
                #expect(bundle.shaderProblems.contains { $0.message == problem.message }, "\(id): a problem with no view")
            }
        }
        // Every asset but those only scenes read, under its own name.
        let sceneOnly = walk.sceneOnlyAssets(among: Set(package.assets.keys))
        #expect(Set(bundle.assets.keys) == Set(package.assets.keys).subtracting(sceneOnly))
        // Every symbol the document shows is drawn or reported, and in the gallery all are drawn.
        for symbol in walk.symbols.keys {
            #expect(bundle.symbols[symbol] != nil || bundle.unavailableSymbols.contains(symbol))
        }
        #expect(bundle.unavailableSymbols.isEmpty, "\(id): \(bundle.unavailableSymbols)")
        for (name, symbol) in bundle.symbols {
            #expect(!symbol.stroked.isEmpty || !symbol.filled.isEmpty, "\(id): \(name) draws nothing")
            #expect(symbol.box.count == 4)
        }
        // The rest of the bundle.
        #expect(bundle.poster != nil)
        #expect(bundle.width > 0 && bundle.height > 0)
        #expect(Set(bundle.catalogs.keys) == Set(Catalogs.names))
        #expect(bundle.prototype != nil)
        let json = try #require(try JSONSerialization.jsonObject(with: bundle.json()) as? [String: Any])
        #expect(json["version"] as? Int == 1)
        let decoded = try PaperModel.Document.decode(from: Data(try #require(json["document"] as? String).utf8))
        #expect(decoded.screen.id == package.document.screen.id)
        // The prototype the button hands over opens as the same package.
        let opened = try DocumentPackage(archive: try #require(bundle.prototype))
        #expect(opened.assets.keys.sorted() == package.assets.keys.sorted())
    }

    /// What the page is actually asked to draw: every symbol name in the frames the engine
    /// writes (decoded as the page decodes them), over the first second and after taps about
    /// the screen, has an entry, keyed as the page looks it up.
    @Test(arguments: Gallery.items.map(\.id))
    func everySymbolTheFramesNameHasAnEntry(_ id: String) async throws {
        let package = try example(id)
        let bundle = try await bundle(package)
        let document = DocumentStore.settled(package.document, registry: .standard)
        let runtime = Runtime(document: document)
        let encoder = FrameEncoder(), decoder = FrameDecoder()
        var named: Set<String> = []
        func frame() throws {
            _ = runtime.tick(dt: 1.0 / 60.0)
            for layer in try decoder.decode(encoder.encode(runtime.resolved, wantsFrame: runtime.needsAnotherFrame)).layers {
                if let name = layer.symbol?.name, !name.trimmingCharacters(in: .whitespaces).isEmpty { named.insert(name) }
            }
        }
        for _ in 0..<60 { try frame() }
        let size = document.screen.value(.size).sizeValue
        for point in [(0.5, 0.94), (0.3, 0.94), (0.5, 0.45), (0.5, 0.25), (0.85, 0.1)] {
            let at = Point2(x: size.width * point.0, y: size.height * point.1)
            runtime.send(.touchDown(at))
            try frame()
            runtime.send(.touchUp(at))
            for _ in 0..<30 { try frame() }
        }
        for name in named {
            guard let icon = IconName(name) else { continue }
            let key = icon.set == .sf ? icon.name : name.trimmingCharacters(in: .whitespaces)
            #expect(bundle.symbols[key] != nil || bundle.unavailableSymbols.contains(key), "\(id): \(name) has no entry")
        }
    }

    @Test func aShaderTheWebCannotRunIsReportedWithItsViewAndLine() async throws {
        var document = PaperModel.Document()
        var view = Layer.new(.view, name: "Glow")
        // Templates: Metal takes it, the web translator does not. Interpolated, so
        // ShaderTranslatorTests' harvest of test shaders (which Metal takes, so must translate)
        // passes it by.
        let function = "shader"
        view.shader = ShaderUse(source: "template <typename T> T twice(T x) { return x * 2; }\nfloat4 \(function)(Frame frame, Inputs in) { return float4(1); }")
        document.screen.children.append(view)
        let bundle = try await bundle(DocumentPackage(document: document))
        let problem = try #require(bundle.shaderProblems.first)
        #expect(problem.layer == view.id)
        #expect(problem.viewName == "Glow")
        #expect(problem.line >= 1)
        #expect(bundle.unsupported.contains { $0.contains("cannot run on the web") })
        let entry = try #require((try JSONSerialization.jsonObject(with: bundle.json()) as? [String: Any])?["shaders"] as? [[String: Any]]).first
        #expect(entry?["problem"] is String)
        #expect(entry?["fragment"] == nil)
    }

    @Test func translatedShadersCarryTheirUniforms() async throws {
        let bundle = try await bundle(try example("holo"))
        let json = try #require(try JSONSerialization.jsonObject(with: bundle.json()) as? [String: Any])
        let shaders = try #require(json["shaders"] as? [[String: Any]])
        let translated = try #require(shaders.first { $0["fragment"] != nil })
        #expect((translated["fragment"] as? String)?.hasPrefix("#version 300 es") == true)
        for uniform in translated["uniforms"] as? [[String: Any]] ?? [] {
            #expect((uniform["name"] as? String)?.hasPrefix("u_in_") == true)
            let value = uniform["default"]
            #expect(value is NSNumber || ((value as? [NSNumber]).map { (2...4).contains($0.count) } ?? false))
        }
    }

    // MARK: Notes and catalogs

    @Test func notesSayWhatTheWebDoesNotDo() async throws {
        var document = PaperModel.Document()
        _ = document.graph.add(PatchNode(kind: "aiText", inputs: ["prompt": .text("Hi")]))
        _ = document.graph.add(PatchNode(kind: "networkRequest"))
        document.screen.children.append(Layer.new(.camera))
        let bundle = try await bundle(DocumentPackage(document: document))
        #expect(bundle.unsupported.contains("AI patches are unavailable in the web preview."))
        #expect(bundle.unsupported.contains { $0.contains("camera") })
        #expect(bundle.unsupported.contains { $0.contains("cross-origin") })
    }

    @Test func catalogsAreTrimmedOnlyWhenNoPatchCanLookNamesUp() async throws {
        // Fixed symbols: only the icons used.
        var fixed = PaperModel.Document()
        var heart = Layer.new(.symbol)
        heart.set(.symbol, .text("lucide:heart"))
        fixed.screen.children.append(heart)
        let trimmed = try await bundle(DocumentPackage(document: fixed))
        let lucide = try #require(trimmed.catalogs["lucide"].flatMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
        #expect((lucide["icons"] as? [String: Any])?.keys.sorted() == ["heart"])
        #expect(trimmed.catalogs["material-symbols"]!.count < 100)

        // An Icon patch can name any icon: the catalogs whole.
        var open = fixed
        _ = open.graph.add(PatchNode(kind: PatchKind.icon))
        _ = open.graph.add(PatchNode(kind: PatchKind.font))
        let whole = try await bundle(DocumentPackage(document: open))
        #expect(whole.catalogs["lucide"] == String(decoding: try #require(Catalogs.data("lucide")), as: UTF8.self))
        #expect(whole.catalogs["material-symbols"] == String(decoding: try #require(Catalogs.data("material-symbols")), as: UTF8.self))
        #expect(whole.catalogs["google-fonts"] == String(decoding: try #require(Catalogs.data("google-fonts")), as: UTF8.self))
    }

    @Test func aCableOfLiteralsKeepsSymbolsFixedAndAnyOtherCableDoesNot() async throws {
        // Now Playing swaps play.fill and pause.fill through an If patch of literals.
        let player = try await bundle(try example("player"))
        #expect(player.symbols["play.fill"] != nil && player.symbols["pause.fill"] != nil)
        #expect(player.catalogs["lucide"]!.count < 50_000)

        var document = PaperModel.Document()
        let symbol = Layer.new(.symbol)
        document.screen.children.append(symbol)
        document.normalize()
        let view = try #require(document.graph.nodes.first { $0.layerID == symbol.id })
        let text = document.graph.add(PatchNode(kind: "joinText"))
        document.graph.connect(from: PortRef(node: text, port: "text"), to: PortRef(node: view.id, port: "symbol"))
        let open = try await bundle(DocumentPackage(document: document))
        #expect(open.catalogs["lucide"]!.count > 500_000)
    }

    @Test func scenesComeFromTheSeam() async throws {
        let package = try example("forecast")
        // By default SceneBake bakes them.
        let byDefault = try await bundle(package)
        let defaultJSON = try #require(try JSONSerialization.jsonObject(with: byDefault.json()) as? [String: Any])
        #expect((defaultJSON["scenes"] as? [String: Any])?["version"] as? Int == SceneBake.version)
        #expect(!byDefault.unsupported.contains("3D scenes are not shown in the web preview."))
        let without = try await ShareBundle.make(package: package, options: .init(title: "Forecast"), sceneBaker: { _, _ in .init() })
        #expect(without.unsupported.contains("3D scenes are not shown in the web preview."))
        let baked = try await ShareBundle.make(
            package: package, options: .init(title: "Forecast"),
            sceneBaker: { _, _ in .init(json: Data(#"{"sky":{"meshes":[]}}"#.utf8), notes: ["Rain is drawn as a still."]) }
        )
        #expect(!baked.unsupported.contains("3D scenes are not shown in the web preview."))
        #expect(baked.unsupported.contains("Rain is drawn as a still."))
        let json = try #require(try JSONSerialization.jsonObject(with: baked.json()) as? [String: Any])
        #expect((json["scenes"] as? [String: Any])?["sky"] != nil)
    }

    // MARK: Assets

    @Test func sceneOnlyAssetsAreLeftOutAndOthersConverted() async throws {
        var document = PaperModel.Document()
        var image = Layer.new(.image)
        image.set(.image, .text("photo.heic"))
        document.screen.children.append(image)
        let heic = try #require(Self.picture(type: .heic, opaque: true))
        let png = try #require(Self.picture(type: .png, opaque: false))
        let package = DocumentPackage(document: document, assets: [
            "photo.heic": heic, "badge.png": png, "statue.usdz": Data([1, 2, 3]),
            "web.polyhaven.sky.1k.hdr": Data([4]), "web.font.Inter.400.ttf": Data([0, 1, 0, 0, 9]),
            "noext": png,
        ])
        let bundle = try await bundle(package)
        #expect(Set(bundle.assets.keys) == ["photo.heic", "badge.png", "web.font.Inter.400.ttf", "noext"])
        // HEIC is not shown everywhere: made a JPEG, under its own name.
        #expect(bundle.assets["photo.heic"]?.type == "image/jpeg")
        #expect(bundle.assets["photo.heic"]?.data.prefix(3) == Data([0xFF, 0xD8, 0xFF]))
        #expect(bundle.assets["badge.png"] == ShareBundle.Asset(type: "image/png", data: png))
        #expect(bundle.assets["web.font.Inter.400.ttf"]?.type == "font/ttf")
        #expect(bundle.assets["noext"]?.type == "image/png")
    }

    @Test func aVideoIsMadeAnMP4ThatAVFoundationReadsBack() async throws {
        let package = try example("video")
        let source = try #require(package.assets["Sunset.mov"])
        let converted = try await ShareMedia.converted(name: "Sunset.mov", data: source)
        #expect(converted.type == "video/mp4")
        // An ISO MP4, not a QuickTime movie.
        #expect(String(decoding: converted.data[4..<8], as: UTF8.self) == "ftyp")
        #expect(String(decoding: converted.data[8..<12], as: UTF8.self) != "qt  ")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString).mp4")
        try converted.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let original = AVURLAsset(url: try Self.write(source, extension: "mov"))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let formats = try await track.load(.formatDescriptions)
        #expect(formats.first.map { CMFormatDescriptionGetMediaSubType($0) } == kCMVideoCodecType_H264)
        let duration = try await asset.load(.duration).seconds
        let expected = try await original.load(.duration).seconds
        #expect(abs(duration - expected) < 0.2)
        // Kept for the session: the second time is the same bytes at once.
        let again = try await ShareMedia.converted(name: "Sunset.mov", data: source)
        #expect(again == converted)
    }

    // MARK: The page

    @Test func titleNoteAndTextAreSafeInThePage() async throws {
        let hostile = "A </script><script>alert(1)</script> \"quoted\" & 'single' \u{2028}line\u{2029}"
        var document = PaperModel.Document()
        var text = Layer.new(.text)
        text.set(.text, .text(hostile))
        document.screen.children.append(text)
        let bundle = try await bundle(DocumentPackage(document: document), title: hostile, note: hostile)
        let html = String(decoding: try SharePage.html(bundle, runtime: runtime), as: UTF8.self)

        // One </script> per script block: the bundle's, the engine's, the player's, the shell's.
        #expect(html.components(separatedBy: "</script>").count - 1 == 4)
        #expect(html.contains("<title>A &lt;/script&gt;&lt;script&gt;alert(1)&lt;/script&gt; &quot;quoted&quot; &amp; &#39;single&#39;"))
        // The bundle reads back as it was.
        let start = try #require(html.range(of: #"<script type="application/json" id="tango-bundle">"#))
        let end = try #require(html.range(of: "</script>", range: start.upperBound..<html.endIndex))
        let block = html[start.upperBound..<end.lowerBound]
        #expect(!block.contains("\u{2028}") && !block.contains("\u{2029}") && !block.contains("<"))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any])
        #expect(json["title"] as? String == hostile)
        #expect(json["note"] as? String == hostile)
        #expect((json["document"] as? String)?.contains("alert(1)") == true)
        // And the player's own `</script>` is broken where it cannot end the block.
        #expect(html.contains(#"// <\/script> inside"#))
        #expect(html.contains("Tango.boot(document.getElementById(\"tango\"))"))
        #expect(html.contains(#"data-filename="A -&lt;-script&gt;"#) == false)   // no raw markup in the attribute
    }

    @Test func withoutThePrototypeThePageHasNoButton() async throws {
        let package = try example("card")
        let with = try await bundle(package)
        let without = try await bundle(package, prototype: false)
        #expect(without.prototype == nil)
        let json = try #require(try JSONSerialization.jsonObject(with: without.json()) as? [String: Any])
        #expect(json["prototype"] == nil)
        let page = String(decoding: try SharePage.html(without, runtime: runtime), as: UTF8.self)
        #expect(!page.contains(#"id="open-in-tango""#))
        let full = String(decoding: try SharePage.html(with, runtime: runtime), as: UTF8.self)
        #expect(full.contains(#"id="open-in-tango" data-filename="Test.tangoz""#))
    }

    @Test func theEngineBlockIsARealGzipStream() throws {
        let original = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 * 31 % 251) })
        let compressed = Gzip.compress(original)
        #expect(compressed.prefix(2) == Data([0x1F, 0x8B]))
        #expect(try Self.gunzip(compressed) == original)
        let block = try #require(Data(base64Encoded: WebRuntime(player: "", engine: original, qr: "").engineBlock))
        #expect(try Self.gunzip(block) == original)
    }

    @Test func aMissingRuntimeSaysToRunTheBuildScript() throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(throws: WebRuntime.LoadError.missing(["player.js", "engine.wasm", "qr.js"])) { try WebRuntime.load(from: empty) }
        do {
            _ = try WebRuntime.load(from: empty)
        } catch let error as WebRuntime.LoadError {
            #expect(error.recoverySuggestion?.contains("scripts/build-web.sh") == true)
        }
    }

    @Test func fileNamesComeFromTheTitle() {
        #expect(SharePage.pageFileName(for: "Now Playing") == "Now Playing.html")
        #expect(SharePage.prototypeFileName(for: "a/b:c") == "a-b-c.tangoz")
        #expect(SharePage.pageFileName(for: "  ") == "Prototype.html")
    }

    // MARK: The QR code

    /// The page's encoder (Web/page/qr.js), run in JavaScriptCore, read by Vision.
    @Test func thePagesQRCodeReadsBackWithVision() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Web/page/qr.js")
        let context = try #require(JSContext())
        context.evaluateScript(try String(contentsOf: source, encoding: .utf8))
        for text in ["https://example.com/prototypes/Now%20Playing.html", "https://tango.example/p/" + String(repeating: "x", count: 150)] {
            let rows = try #require(context.evaluateScript("TangoQR.encode(\(Self.jsString(text))).modules.map(r => r.map(d => d ? 1 : 0))").toArray() as? [[Int]])
            let image = try #require(Self.image(rows))
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: image).perform([request])
            #expect(request.results?.first?.payloadStringValue == text)
        }
    }

    // MARK: Helpers

    static func jsString(_ text: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: [text]), as: UTF8.self).dropFirst().dropLast().description
    }

    /// The modules, eight pixels each, with a quiet zone of four.
    static func image(_ rows: [[Int]]) -> CGImage? {
        let scale = 8, quiet = 4, side = (rows.count + quiet * 2) * scale
        var pixels = [UInt8](repeating: 255, count: side * side)
        for (y, row) in rows.enumerated() {
            for (x, dark) in row.enumerated() where dark == 1 {
                for dy in 0..<scale {
                    for dx in 0..<scale { pixels[((y + quiet) * scale + dy) * side + (x + quiet) * scale + dx] = 0 }
                }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)
    }

    static func picture(type: UTType, opaque: Bool) -> Data? {
        let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: opaque ? 1 : 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func write(_ data: Data, extension ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString).\(ext)")
        try data.write(to: url)
        return url
    }

    /// `/usr/bin/gunzip`'s reading of a stream.
    static func gunzip(_ data: Data) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        process.arguments = ["-c"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let writer = Thread {
            input.fileHandleForWriting.write(data)
            try? input.fileHandleForWriting.close()
        }
        writer.start()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return result
    }
}
