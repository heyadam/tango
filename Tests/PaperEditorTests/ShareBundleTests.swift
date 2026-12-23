import AVFoundation
import Foundation
import ImageIO
import JavaScriptCore
import Testing
import UniformTypeIdentifiers
import VideoToolbox
import Vision
import PaperEngine
import PaperGallery
import PaperModel
import PaperRender
@testable import PaperEditor
import AppKit

/// File > Share as HTML…: the bundle of Web/BUNDLE.md (`ShareBundle`), the page around it
/// (`SharePage`), the assets made fit for browsers (`ShareMedia`) and the page's QR code.
///
/// One at a time: several of these convert a video, and conversions running beside each
/// other only slow each other down.
@Suite(.serialized) struct ShareBundleTests {
    nonisolated static let examples = ["player", "kit", "card", "holo", "flow", "header", "pinch", "video", "forecast", "chat"]

    func example(_ id: String) throws -> DocumentPackage {
        try #require(Gallery.item(id)).load()
    }

    /// A bundle with no 3D baked and, unless asked for, no poster drawn. Each holds the main
    /// actor (a poster of a 3D scene for most of a second), and `ChatToolServerTests` counts a
    /// quarter of a second of real time on it. The bake is `SceneBakeTests`' to check, and
    /// `scenesComeFromTheSeam` runs it once here.
    func bundle(
        _ package: DocumentPackage, title: String = "Test", note: String = "", prototype: Bool = true, poster: Bool = false
    ) async throws -> ShareBundle {
        try await ShareBundle.make(
            package: package, options: .init(title: title, note: note, includesPrototype: prototype),
            sceneBaker: { _, _ in .init() }, drawsPoster: poster
        )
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
        // The rest of the bundle (its poster: `thePageHasAFallbackForNoScriptAndADescription`).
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
        // Giving way after every frame: two hundred in a row would hold the main actor.
        func frame() async throws {
            await Task.yield()
            _ = runtime.tick(dt: 1.0 / 60.0)
            for layer in try decoder.decode(encoder.encode(runtime.resolved, wantsFrame: runtime.needsAnotherFrame)).layers {
                if let name = layer.symbol?.name, !name.trimmingCharacters(in: .whitespaces).isEmpty { named.insert(name) }
            }
        }
        for _ in 0..<60 { try await frame() }
        let size = document.screen.value(.size).sizeValue
        for point in [(0.5, 0.94), (0.3, 0.94), (0.5, 0.45), (0.5, 0.25), (0.85, 0.1)] {
            let at = Point2(x: size.width * point.0, y: size.height * point.1)
            runtime.send(.touchDown(at))
            try await frame()
            runtime.send(.touchUp(at))
            for _ in 0..<30 { try await frame() }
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
        let byDefault = try await ShareBundle.make(package: package, options: .init(title: "Forecast"), drawsPoster: false)
        let defaultJSON = try #require(try JSONSerialization.jsonObject(with: byDefault.json()) as? [String: Any])
        #expect((defaultJSON["scenes"] as? [String: Any])?["version"] as? Int == SceneBake.version)
        #expect(!byDefault.unsupported.contains("3D scenes are not shown in the web preview."))
        let without = try await bundle(package, title: "Forecast")
        #expect(without.unsupported.contains("3D scenes are not shown in the web preview."))
        let baked = try await ShareBundle.make(
            package: package, options: .init(title: "Forecast"),
            sceneBaker: { _, _ in .init(json: Data(#"{"sky":{"meshes":[]}}"#.utf8), notes: ["Rain is drawn as a still."]) },
            drawsPoster: false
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

    /// A scene's texture that a cable can also give an Image view is kept: by name when the
    /// cable carries only literals, and every one when it may carry anything.
    @Test func aSceneTextureACableCanShowInAnImageViewIsKept() async throws {
        var document = PaperModel.Document()
        var scene = Layer.new(.scene, name: "Scene")
        scene.scene = SceneUse(objects: [
            SceneObject(shape: .box, values: ["texture": .text("swatch.jpg")]),
            SceneObject(shape: .sphere, values: ["texture": .text("bark.jpg")]),
        ])
        let first = Layer.new(.image, name: "First"), second = Layer.new(.image, name: "Second")
        document.screen.children += [scene, first, second]
        document.normalize()
        let picture = try #require(Self.picture(type: .jpeg, opaque: true))
        let assets = ["swatch.jpg": picture, "bark.jpg": picture]
        func view(_ layer: Layer, in document: PaperModel.Document) throws -> NodeID {
            try #require(document.graph.nodes.first { $0.layerID == layer.id }).id
        }

        // No cable: both only the scene's.
        let alone = try await bundle(DocumentPackage(document: document, assets: assets))
        #expect(alone.assets.isEmpty)

        // A Value patch of the name, to both Image views: that one kept, the other not.
        var literal = document
        let value = literal.graph.add(PatchNode(kind: "value", inputs: ["value": .text("swatch.jpg")]))
        for layer in [first, second] {
            literal.graph.connect(from: PortRef(node: value, port: "value"), to: PortRef(node: try view(layer, in: literal), port: "image"))
        }
        let named = try await bundle(DocumentPackage(document: literal, assets: assets))
        #expect(Set(named.assets.keys) == ["swatch.jpg"])

        // A cable that may carry any name: every picture kept.
        var open = document
        let text = open.graph.add(PatchNode(kind: "joinText"))
        open.graph.connect(from: PortRef(node: text, port: "text"), to: PortRef(node: try view(first, in: open), port: "image"))
        let any = try await bundle(DocumentPackage(document: open, assets: assets))
        #expect(Set(any.assets.keys) == ["swatch.jpg", "bark.jpg"])
    }

    /// The page plays only the videos it carries: a Video view playing a web address, or one
    /// whose source a cable chooses, is named in the notes.
    @Test func aVideoFromAWebAddressIsNamedInTheNotes() async throws {
        var document = PaperModel.Document()
        var trailer = Layer.new(.video, name: "Trailer")
        trailer.set(.video, .text("https://example.com/trailer.mp4"))
        var local = Layer.new(.video, name: "Local")
        local.set(.video, .text("clip.mov"))
        let picked = Layer.new(.video, name: "Picked"), chosen = Layer.new(.video, name: "Chosen")
        document.screen.children += [trailer, local, picked, chosen]
        document.normalize()
        func view(_ layer: Layer) throws -> NodeID { try #require(document.graph.nodes.first { $0.layerID == layer.id }).id }
        let value = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text("http://example.com/picked.mov")]))
        document.graph.connect(from: PortRef(node: value, port: "value"), to: PortRef(node: try view(picked), port: "video"))
        let text = document.graph.add(PatchNode(kind: "joinText"))
        document.graph.connect(from: PortRef(node: text, port: "text"), to: PortRef(node: try view(chosen), port: "video"))
        let clip = try #require(try example("video").assets["Sunset.mov"])
        let bundle = try await bundle(DocumentPackage(document: document, assets: ["clip.mov": clip]))
        #expect(bundle.unsupported.contains(
            "The videos in “Trailer” and “Picked” play from web addresses and are not in the page. Import the clips into the document to share them."
        ))
        #expect(bundle.unsupported.contains("The video in “Chosen” is chosen by a cable; one from a web address does not play in the page."))
        #expect(!bundle.unsupported.contains { $0.contains("“Local”") })
        // One alone, and none for the gallery's video, which plays its own clip.
        var single = PaperModel.Document()
        single.screen.children.append(trailer)
        let one = try await self.bundle(DocumentPackage(document: single))
        #expect(one.unsupported.contains(
            "The video in “Trailer” plays from a web address and is not in the page. Import the clip into the document to share it."
        ))
        let gallery = try await self.bundle(try example("video"))
        #expect(!gallery.unsupported.contains { $0.hasPrefix("The video") })
    }

    @Test func convertedMediaIsKeptWithinABudget() async throws {
        let first = try #require(Self.picture(type: .heic, opaque: true))
        let second = try #require(Self.picture(type: .heic, opaque: false))
        let roomy = ConversionCache(budget: 1 << 20)
        let a = try await ShareMedia.converted(name: "a.heic", data: first, cache: roomy)
        let b = try await ShareMedia.converted(name: "b.heic", data: second, cache: roomy)
        #expect(roomy.count == 2 && roomy.byteCount == a.data.count + b.data.count)

        // Room for one: the newest stays, and a kept one is used again rather than made again.
        let tight = ConversionCache(budget: max(a.data.count, b.data.count))
        _ = try await ShareMedia.converted(name: "a.heic", data: first, cache: tight)
        #expect(try await ShareMedia.converted(name: "a.heic", data: first, cache: tight) == a)
        #expect(tight.hits == 1)
        _ = try await ShareMedia.converted(name: "b.heic", data: second, cache: tight)
        #expect(tight.count == 1 && tight.byteCount == b.data.count)
        #expect(try await ShareMedia.converted(name: "b.heic", data: second, cache: tight) == b)
        #expect(tight.hits == 2)

        // The least recently used goes first; one larger than the budget is never kept.
        let order = ConversionCache(budget: 30)
        func entry(_ size: Int) -> ShareMedia.Converted { .init(type: "image/png", data: Data(count: size)) }
        order.insert(entry(10), for: "one")
        order.insert(entry(10), for: "two")
        #expect(order.value(for: "one") != nil)
        order.insert(entry(15), for: "three")
        #expect(order.value(for: "two") == nil)
        #expect(order.value(for: "one") != nil && order.value(for: "three") != nil)
        order.insert(entry(31), for: "huge")
        #expect(order.value(for: "huge") == nil && order.byteCount == 25)
        #expect(ShareMedia.made.budget == ShareMedia.cacheBudget)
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

    /// What changes with every run is taken out of a converted video: its times, and the
    /// note the encoder writes about itself. The frames are the encoder's, and it does not
    /// promise the same bits twice (GitHub's runner and a Mac with another conversion running
    /// give different ones), so two conversions are not compared byte for byte: the session's
    /// cache is what gives the same page again (`aVideoIsMadeAnMP4ThatAVFoundationReadsBack`).
    @Test func whatChangesWithEveryRunIsTakenOutOfAConvertedVideo() async throws {
        let source = try #require(try example("video").assets["Sunset.mov"])
        // Not through the session's cache: two real conversions.
        let first = try await ShareMedia.transcode(source, name: "Sunset.mov", video: true)
        let second = try await ShareMedia.transcode(source, name: "Sunset.mov", video: true)
        // The same clip both times, whatever the encoder made of its frames.
        #expect(abs(first.data.count - second.data.count) < first.data.count / 4)
        #expect(second.data.range(of: Data(repeating: 0xFF, count: 29)) != nil)
        #expect(first.notes.isEmpty)
        // The headers' times are zero, and the file still plays.
        let mvhd = try #require(first.data.range(of: Data("mvhd".utf8)))
        let times = first.data[(mvhd.upperBound + 4)..<(mvhd.upperBound + 12)]
        #expect(times.allSatisfy { $0 == 0 })
        let url = try Self.write(first.data, extension: "mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        #expect(try await asset.load(.isPlayable))
        #expect(try await asset.load(.duration).seconds > 1)
        // The first frame, whose encoder note was blanked, still decodes.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (frame, _) = try await generator.image(at: .zero)
        #expect(frame.width > 0)
        #expect(first.data.range(of: Data(repeating: 0xFF, count: 29)) != nil)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        // Tagged as standard-range BT.709.
        #expect(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
    }

    @Test func zeroingTimesLeavesEverythingElse() {
        // A made-up movie: ftyp, then moov holding mvhd (version 0) and a trak with tkhd
        // (version 1) and mdia/mdhd (version 0).
        func box(_ type: String, _ body: Data) -> Data {
            var size = UInt32(body.count + 8).bigEndian
            return Data(bytes: &size, count: 4) + Data(type.utf8) + body
        }
        let v0 = Data([0, 0, 0, 0]) + Data(repeating: 0xAA, count: 8) + Data(repeating: 0x11, count: 8)
        let v1 = Data([1, 0, 0, 0]) + Data(repeating: 0xBB, count: 16) + Data(repeating: 0x22, count: 8)
        let movie = box("ftyp", Data("isom".utf8)) + box("moov", box("mvhd", v0) + box("trak", box("tkhd", v1) + box("mdia", box("mdhd", v0)))) + box("mdat", Data([0xAA, 0xBB]))
        var zeroed = movie
        ShareMedia.zeroTimes(in: &zeroed)
        #expect(zeroed.count == movie.count)
        #expect(zeroed.filter { $0 == 0xAA }.count == 1)   // only mdat's
        #expect(zeroed.filter { $0 == 0xBB }.count == 1)
        #expect(zeroed.filter { $0 == 0x11 }.count == 16)  // what follows the times is kept
        #expect(zeroed.filter { $0 == 0x22 }.count == 8)
        // Nonsense is left alone.
        var junk = Data(repeating: 0xFF, count: 40)
        ShareMedia.zeroTimes(in: &junk)
        #expect(junk == Data(repeating: 0xFF, count: 40))
    }

    @Test func anHDRVideoIsMadeStandardRangeWithANote() async throws {
        let clip = try await Self.clip(hdr: true, alpha: false)
        let made = try await ShareMedia.transcode(clip, name: "hlg.mov", video: true)
        #expect(made.notes == [ShareMedia.hdrNote])
        let url = try Self.write(made.data, extension: "mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
        #expect(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
            == kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
        #expect(!(try await track.load(.mediaCharacteristics)).contains(.containsHDRVideo))
        // And the page says so.
        var document = PaperModel.Document()
        var video = Layer.new(.video)
        video.set(.video, .text("hlg.mov"))
        document.screen.children.append(video)
        let bundle = try await bundle(DocumentPackage(document: document, assets: ["hlg.mov": clip]))
        #expect(bundle.unsupported.contains(ShareMedia.hdrNote))
    }

    @Test func aVideoWithTransparencyIsConvertedWithANote() async throws {
        let clip = try await Self.clip(hdr: false, alpha: true)
        let made = try await ShareMedia.transcode(clip, name: "alpha.mov", video: true)
        #expect(made.notes == [ShareMedia.alphaNote])
        #expect(String(decoding: made.data[4..<8], as: UTF8.self) == "ftyp")
    }

    @Test func cancellingAConversionStopsIt() async throws {
        let source = try #require(try example("video").assets["Sunset.mov"])
        let task = Task { try await ShareMedia.transcode(source, name: "Sunset.mov", video: true) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        // Cancelled while samples are moving: the reader is stopped and nothing is returned
        // (a conversion that finished first is no failure of this test).
        let running = Task { try await ShareMedia.transcode(source, name: "Sunset.mov", video: true) }
        try await Task.sleep(for: .milliseconds(80))
        running.cancel()
        do {
            _ = try await running.value
        } catch {
            #expect(error is CancellationError, "\(error)")
        }
    }

    // MARK: What is shared

    /// With a component open, the Viewer plays that component alone on a stand-in screen;
    /// the page plays the whole document from its first screen.
    @Test func sharingInsideAComponentSharesTheWholeDocument() async throws {
        let store = DocumentStore()
        let body = store.addView(.view, name: "Body")
        store.selectedLayers = [body]
        _ = store.createComponentFromSelection(named: "Card")
        let card = try #require(store.fullDocument.components.first)
        store.enterComponent(card.id)
        #expect(store.runtimeDocument.screen.id != store.fullDocument.screen.id)

        let bundle = try await ShareModel.bundle(for: store, title: "Whole")
        let shared = try PaperModel.Document.decode(from: Data(bundle.document.utf8))
        #expect(shared.screen.id == store.fullDocument.screen.id)
        #expect(shared.screen.name != "Preview")
        #expect(shared.screen.flattened.contains { $0.component?.id == card.id })
        let opened = try DocumentPackage(archive: try #require(bundle.prototype))
        #expect(opened.document.screen.id == store.fullDocument.screen.id)
    }

    /// An edit after the page is ready (an agent at work) makes the file stale at once, and
    /// Save and Share get the page for the document as it is now.
    @Test func anEditAfterThePageIsReadyMakesItAgain() async throws {
        let store = DocumentStore()
        _ = store.addView(.text, name: "First")
        let model = ShareModel(store: store, name: "Edited", runtime: runtime, drawsPoster: false)
        defer { model.cancel() }
        await model.generate()
        #expect(model.phase == .ready)
        #expect(model.fileIsCurrent)
        func page(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }
        #expect(!(try page(try #require(model.fileURL))).contains("Added by an agent"))

        // The title and note unchanged.
        _ = store.addView(.text, name: "Added by an agent")
        #expect(!model.fileIsCurrent)
        let url = try #require(await model.currentFile())
        #expect(model.fileIsCurrent)
        #expect(try page(url).contains("Added by an agent"))

        // Left alone, the sheet makes it again by itself once edits pause.
        _ = store.addView(.text, name: "Second edit")
        #expect(!model.fileIsCurrent)
        for _ in 0..<150 where !(model.fileIsCurrent && model.phase == .ready) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.fileIsCurrent && model.phase == .ready)
        #expect(try page(try #require(model.fileURL)).contains("Second edit"))
    }

    /// More files than an archive holds: the page cannot carry the prototype file, and the
    /// sheet says so, but writes the page without it once the option is cleared, as
    /// `papertool share --no-prototype` does.
    @Test func aPrototypeAnArchiveCannotHoldIsLeftOut() async throws {
        var assets: [String: Data] = [:]
        for index in 0...DocumentPackage.archiveMostFiles { assets["note-\(index).txt"] = Data("\(index)".utf8) }
        let store = DocumentStore(package: DocumentPackage(document: PaperModel.Document(), assets: assets))
        let model = ShareModel(store: store, name: "Many", runtime: runtime, drawsPoster: false)
        defer { model.cancel() }
        await model.generate()
        guard case let .failed(message) = model.phase else {
            Issue.record("the page was written with a prototype file it cannot have: \(model.phase)")
            return
        }
        #expect(message.contains("Turn off Include the prototype file"))
        #expect(model.prototypeProblem == DocumentPackage.ArchiveError.tooManyFiles.localizedDescription)
        #expect(await model.currentFile() == nil)

        model.includesPrototype = false
        let url = try #require(await model.currentFile())
        #expect(model.phase == .ready)
        let json = try Self.bundleBlock(String(decoding: try Data(contentsOf: url), as: UTF8.self))
        #expect(json["prototype"] == nil)
        #expect((json["assets"] as? [String: Any])?.count == assets.count)
        // And on again: refused again, with the same words.
        model.includesPrototype = true
        #expect(await model.currentFile() == nil)
        let made = try await bundle(store.package, prototype: false)
        #expect(made.assets.count == assets.count)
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

    @Test func thePageHasAFallbackForNoScriptAndADescription() async throws {
        let package = try example("card")
        let bundle = try await bundle(package, title: "Card", note: "First line <b>\nSecond & last", poster: true)
        #expect(bundle.poster != nil)
        let html = String(decoding: try SharePage.html(bundle, runtime: runtime), as: UTF8.self)
        // The poster in the markup, inside the player's box, and not again in the bundle.
        #expect(html.contains(#"<img id="tango-poster" alt="Card" src="data:image/"#))
        #expect(html.contains("<noscript>"))
        #expect(html.contains(#"<link rel="icon" href="data:image/svg+xml,"#))
        #expect(html.contains(#"<meta name="description" content="First line &lt;b&gt; Second &amp; last">"#))
        #expect(html.contains(#"<p class="note" id="tango-note">First line &lt;b&gt;<br>Second &amp; last</p>"#))
        let json = try Self.bundleBlock(html)
        #expect(json["poster"] == nil)
        #expect(json["note"] as? String == "First line <b>\nSecond & last")
        // No note: the paragraph is there for the sheet to fill, hidden.
        let plain = String(decoding: try SharePage.html(try await self.bundle(package), runtime: runtime), as: UTF8.self)
        #expect(plain.contains(#"<p class="note" id="tango-note" hidden></p>"#))
        #expect(!plain.contains(#"name="description""#))
        // The player's touch handling is its own: the page does not take every touch in its box.
        #expect(!html.contains("touch-action"))
    }

    @Test func aWrittenPageIsTheSameAsOneMadeInMemory() async throws {
        // An asset longer than one base64 piece (three quarters of a megabyte).
        var document = PaperModel.Document()
        var image = Layer.new(.image)
        image.set(.image, .text("big.bin"))
        document.screen.children.append(image)
        let big = Data((0..<2_000_003).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let bundle = try await bundle(DocumentPackage(document: document, assets: ["big.bin": big]), poster: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Test.html")
        let written = try SharePage.write(bundle, runtime: runtime, to: url)
        let inMemory = try SharePage.html(bundle, runtime: runtime)
        #expect(try Data(contentsOf: url) == inMemory)
        #expect(written == inMemory.count)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Test.html"])
        let json = try Self.bundleBlock(String(decoding: inMemory, as: UTF8.self))
        let asset = try #require((json["assets"] as? [String: Any])?["big.bin"] as? [String: Any])
        #expect(Data(base64Encoded: try #require(asset["data"] as? String)) == big)
        // The bundle's own JSON reads back the same way, poster and all.
        let whole = try #require(try JSONSerialization.jsonObject(with: bundle.json()) as? [String: Any])
        #expect((whole["poster"] as? String)?.hasPrefix("data:image/") == true)
        // The estimate is not under the truth.
        #expect(SharePage.estimatedSize(of: bundle, runtime: runtime) >= inMemory.count)
    }

    @Test func aPageTooLargeForABrowserIsRefused() async throws {
        let package = try example("card")
        let bundle = try await bundle(package)
        let size = SharePage.estimatedSize(of: bundle, runtime: runtime)
        #expect(throws: SharePage.SizeError.tooLarge(bytes: size, limit: 1000, prototypeBytes: SharePage.prototypeBytes(of: bundle))) {
            try SharePage.html(bundle, runtime: runtime, limit: 1000)
        }
        do {
            _ = try SharePage.html(bundle, runtime: runtime, limit: 1000)
        } catch let error as SharePage.SizeError {
            #expect(error.errorDescription?.contains("more than a browser can open") == true)
            #expect(error.recoverySuggestion?.contains("Turning off Include the prototype file saves") == true)
        }
        // Nothing is written either.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString).html")
        #expect(throws: SharePage.SizeError.self) { try SharePage.write(bundle, runtime: runtime, to: url, limit: 1000) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // The warning past 50 MB, which names what leaving the prototype out saves.
        #expect(SharePage.sizeWarning(bytes: 10_000_000, prototypeBytes: 1) == nil)
        let warning = try #require(SharePage.sizeWarning(bytes: 60_000_000, prototypeBytes: 20_000_000))
        #expect(warning == "Large pages are slow to open on a phone. Turning off Include the prototype file saves \(SharePage.megabytes(20_000_000)).")
        #expect(SharePage.sizeWarning(bytes: 60_000_000, prototypeBytes: 0) == "Large pages are slow to open on a phone.")
    }

    /// Text full of markup escapes to six bytes a character in the page, more than the
    /// estimate allows: the limit is counted on what is written, and a page past it leaves
    /// what was at the destination as it was.
    @Test func theLimitIsCountedOnTheBytesWritten() async throws {
        var document = PaperModel.Document()
        var text = Layer.new(.text)
        text.set(.text, .text(String(repeating: "<b>&</b>", count: 20_000)))
        document.screen.children.append(text)
        let bundle = try await bundle(DocumentPackage(document: document), prototype: false)
        let estimate = SharePage.estimatedSize(of: bundle, runtime: runtime)
        let actual = try SharePage.html(bundle, runtime: runtime).count
        #expect(estimate < actual)
        let limit = (estimate + actual) / 2
        #expect(throws: SharePage.SizeError.tooLarge(bytes: actual, limit: limit, prototypeBytes: 0)) {
            try SharePage.html(bundle, runtime: runtime, limit: limit)
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Test.html")
        try Data("the page before".utf8).write(to: url)
        #expect(throws: SharePage.SizeError.tooLarge(bytes: actual, limit: limit, prototypeBytes: 0)) {
            try SharePage.write(bundle, runtime: runtime, to: url, limit: limit)
        }
        #expect(try Data(contentsOf: url) == Data("the page before".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Test.html"])
        // At the limit exactly, it is written.
        #expect(try SharePage.write(bundle, runtime: runtime, to: url, limit: actual) == actual)

        // The sink never passes on more than the limit.
        var sink = LimitedSink(Data(), limit: 10)
        try sink.append(Data(count: 6))
        try sink.append(Data(count: 6))
        try sink.append(Data(count: 1))
        #expect(sink.base.count == 6 && sink.count == 13 && sink.isOver)
    }

    @Test func anAbsurdScreenSizeStillMakesAPage() async throws {
        var document = PaperModel.Document()
        document.screen.set(.size, .size(Size2(width: 1e300, height: 1e300)))
        let bundle = try await bundle(DocumentPackage(document: document))
        let html = String(decoding: try SharePage.html(bundle, runtime: runtime), as: UTF8.self)
        #expect(html.contains("aspect-ratio: 10056 / 10056"))
        var odd = bundle
        odd.width = .infinity
        odd.height = -.greatestFiniteMagnitude
        #expect(SharePage.aspect(odd) == "9 / 19")
    }

    @Test func problemIdsAreUnique() {
        let layer = LayerID()
        let problems = [
            ShareBundle.ShaderProblem(layer: layer, viewName: "A", component: nil, line: 1, message: "one"),
            ShareBundle.ShaderProblem(layer: layer, viewName: "A", component: nil, line: 1, message: "two"),
            ShareBundle.ShaderProblem(layer: layer, viewName: "A", component: ComponentID(), line: 1, message: "one"),
        ]
        #expect(Set(problems.map(\.id)).count == problems.count)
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
        // At most 200 bytes of UTF-8, cut between characters.
        let long = SharePage.fileStem(String(repeating: "é", count: 150) + String(repeating: "👩‍👩‍👧", count: 20))
        #expect(long.utf8.count <= 200)
        #expect(long.hasPrefix(String(repeating: "é", count: 100)))
        // A zero-width joiner is kept, so an emoji family stays one.
        let families = SharePage.fileStem(String(repeating: "👩‍👩‍👧", count: 40))
        #expect(families.count == 11 && Set(families) == ["👩‍👩‍👧"])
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

    /// The bundle as the page carries it, read back.
    static func bundleBlock(_ html: String) throws -> [String: Any] {
        let start = try #require(html.range(of: #"<script type="application/json" id="tango-bundle">"#))
        let end = try #require(html.range(of: "</script>", range: start.upperBound..<html.endIndex))
        return try #require(try JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any])
    }

    /// A second of 64 by 64 video: HEVC in HLG, or HEVC with transparency.
    static func clip(hdr: Bool, alpha: Bool) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var settings: [String: Any] = [
            AVVideoCodecKey: alpha ? AVVideoCodecType.hevcWithAlpha : AVVideoCodecType.hevc,
            AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ]
        if hdr {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
            settings[AVVideoCompressionPropertiesKey] = [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let format = hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let pool = try #require(adaptor.pixelBufferPool)
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            if hdr {
                for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
                    memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), Int32(0x60 + frame), CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
                }
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            } else {
                // Half see-through blue, premultiplied.
                let pixels = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt32.self)
                for index in 0..<(CVPixelBufferGetBytesPerRow(buffer) / 4 * 64) { pixels[index] = UInt32(0x80_00_00_80).littleEndian }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return try Data(contentsOf: url)
    }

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
