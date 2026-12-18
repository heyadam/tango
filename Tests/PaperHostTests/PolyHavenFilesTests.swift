import CryptoKit
import Foundation
import ModelIO
import PaperEngine
import PaperModel
import PaperRender
import Synchronization
import Testing
@testable import PaperHost

/// Poly Haven's files on this device: listed, downloaded from Poly Haven only, checked,
/// kept under the asset names a document copies them as, and packed into a USDZ for a model.
/// A fake transport stands for the web.
@Suite struct PolyHavenFilesTests {
    static func md5(_ data: Data) -> String { Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func entry(_ path: String, _ data: Data) -> [String: Any] {
        ["url": "https://dl.polyhaven.org/file/ph-assets/\(path)", "size": data.count, "md5": md5(data)]
    }

    /// A web of Poly Haven's addresses, and what was asked of it.
    final class FakeWeb: Sendable {
        let pages: [String: Data]
        let asked = Mutex<[String]>([])

        init(_ pages: [String: Data]) { self.pages = pages }

        var transport: PolyHavenFiles.Transport {
            { [self] url, maxBytes in
                asked.withLock { $0.append(url.absoluteString) }
                guard let page = pages[url.absoluteString] else { throw URLError(.fileDoesNotExist) }
                guard page.count <= maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
                return page
            }
        }
    }

    static func listing(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    func files(_ web: FakeWeb) -> (PolyHavenFiles, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-polyhaven-\(UUID().uuidString)", isDirectory: true)
        let files = PolyHavenFiles(folder: folder)
        files.transport = web.transport
        return (files, folder)
    }

    /// Waits for the downloads started to finish.
    func settle(_ files: PolyHavenFiles, _ name: PolyHaven.Name, as kind: PolyHaven.Kind) async {
        for _ in 0..<400 where files.isFetching(name, as: kind) { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func anHDRIIsDownloadedOnceCheckedAndKeptUnderItsAssetName() async throws {
        let hdr = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 1\n".utf8) + Data([128, 64, 32, 129])
        let web = FakeWeb([
            "https://api.polyhaven.com/files/dusk": Self.listing(["hdri": ["1k": ["hdr": Self.entry("dusk_1k.hdr", hdr)]]]),
            "https://dl.polyhaven.org/file/ph-assets/dusk_1k.hdr": hdr,
        ])
        let (files, folder) = files(web)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = try #require(PolyHaven.Name("polyhaven:dusk@1k"))
        var arrived: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: WebAssets.didArrive, object: nil, queue: nil) { note in
            if let name = note.object as? String { MainActor.assumeIsolated { arrived.append(name) } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // A host that does not fetch finds nothing and asks nothing.
        #expect(files.hdri(name, assets: [:], fetches: false) == nil)
        #expect(web.asked.withLock { $0 }.isEmpty)
        #expect(files.hdri(name, assets: [:], fetches: true) == nil)
        _ = files.hdri(name, assets: [:], fetches: true)
        await settle(files, name, as: .hdri)
        let url = try #require(files.hdri(name, assets: [:], fetches: false))
        #expect(url.lastPathComponent == "web.polyhaven.dusk.1k.hdr")
        #expect(try Data(contentsOf: url) == hdr)
        #expect(files.data(named: "web.polyhaven.dusk.1k.hdr") == hdr)
        #expect(arrived.filter { $0.contains(".dusk.") } == ["web.polyhaven.dusk.1k.hdr"])
        // Asked once, however many times it was wanted.
        #expect(web.asked.withLock { $0 }.count == 2)
        // The document's copy comes first.
        let other = Data("other".utf8)
        let fromDocument = try #require(files.hdri(name, assets: [name.hdriAsset: other], fetches: true))
        #expect(try Data(contentsOf: fromDocument) == other)
    }

    @Test func aFileThatIsNotWhatPolyHavenSaidIsRefused() async throws {
        let good = Data("rgbe".utf8)
        var listed = Self.entry("bad.hdr", good)
        listed["md5"] = String(repeating: "0", count: 32)
        let web = FakeWeb([
            "https://api.polyhaven.com/files/bad": Self.listing(["hdri": ["1k": ["hdr": listed]]]),
            "https://dl.polyhaven.org/file/ph-assets/bad.hdr": good,
        ])
        let (files, folder) = files(web)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = try #require(PolyHaven.Name("polyhaven:bad@1k"))
        _ = files.hdri(name, assets: [:], fetches: true)
        await settle(files, name, as: .hdri)
        #expect(files.hdri(name, assets: [:], fetches: false) == nil)
        #expect(files.problem(name, as: .hdri)?.contains("whole") == true)
        // Not asked again at once.
        _ = files.hdri(name, assets: [:], fetches: true)
        #expect(!files.isFetching(name, as: .hdri))
    }

    @Test func aListingCannotSendADownloadAnywhereElse() async throws {
        let web = FakeWeb([
            "https://api.polyhaven.com/files/away": Self.listing(["hdri": ["1k": ["hdr": ["url": "https://evil.example/x.hdr", "size": 4, "md5": Self.md5(Data("evil".utf8))]]]]),
            "https://evil.example/x.hdr": Data("evil".utf8),
        ])
        let (files, folder) = files(web)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = try #require(PolyHaven.Name("polyhaven:away@1k"))
        _ = files.hdri(name, assets: [:], fetches: true)
        await settle(files, name, as: .hdri)
        #expect(!web.asked.withLock { $0 }.contains("https://evil.example/x.hdr"))
        #expect(files.hdri(name, assets: [:], fetches: false) == nil)
        #expect(!PolyHaven.isAllowed(URL(string: "https://evil.example/x.hdr")))
    }

    @Test func aTexturesMapsAreKeptEachAsItsOwnAsset() async throws {
        let color = Data("color".utf8), normal = Data("normal".utf8), arm = Data("arm".utf8)
        let web = FakeWeb([
            "https://api.polyhaven.com/files/brick": Self.listing([
                "Diffuse": ["2k": ["jpg": Self.entry("brick_diff_2k.jpg", color)]],
                "nor_gl": ["2k": ["jpg": Self.entry("brick_nor_gl_2k.jpg", normal)]],
                "arm": ["2k": ["jpg": Self.entry("brick_arm_2k.jpg", arm)]],
            ]),
            "https://dl.polyhaven.org/file/ph-assets/brick_diff_2k.jpg": color,
            "https://dl.polyhaven.org/file/ph-assets/brick_nor_gl_2k.jpg": normal,
            "https://dl.polyhaven.org/file/ph-assets/brick_arm_2k.jpg": arm,
        ])
        let (files, folder) = files(web)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = try #require(PolyHaven.Name("polyhaven:brick@2k"))
        #expect(files.texture(name, assets: [:], fetches: true).all.isEmpty)
        await settle(files, name, as: .texture)
        let maps = files.texture(name, assets: [:], fetches: false)
        #expect(try maps.baseColor.map { try Data(contentsOf: $0) } == color)
        #expect(try maps.normal.map { try Data(contentsOf: $0) } == normal)
        #expect(try maps.arm.map { try Data(contentsOf: $0) } == arm)

        // The cache lets go of one map: it is asked for again.
        try FileManager.default.removeItem(at: try #require(maps.normal))
        let before = web.asked.withLock { $0.count }
        #expect(files.texture(name, assets: [:], fetches: true).normal == nil)
        await settle(files, name, as: .texture)
        #expect(files.texture(name, assets: [:], fetches: false).normal != nil)
        #expect(web.asked.withLock { $0.count } > before)
    }

    @Test func aMapPolyHavenDoesNotHaveIsNotAskedForAgain() async throws {
        let color = Data("color".utf8)
        let web = FakeWeb([
            "https://api.polyhaven.com/files/cloth": Self.listing(["Diffuse": ["1k": ["jpg": Self.entry("cloth_diff_1k.jpg", color)]]]),
            "https://dl.polyhaven.org/file/ph-assets/cloth_diff_1k.jpg": color,
        ])
        let (files, folder) = files(web)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = try #require(PolyHaven.Name("polyhaven:cloth@1k"))
        _ = files.texture(name, assets: [:], fetches: true)
        await settle(files, name, as: .texture)
        let asked = web.asked.withLock { $0.count }
        #expect(files.texture(name, assets: [:], fetches: true).baseColor != nil)
        #expect(!files.isFetching(name, as: .texture))
        #expect(web.asked.withLock { $0.count } == asked)
    }

    @Test func aModelIsPackedWithThePicturesItNamesThatCanBeRead() async throws {
        let kind = try #require(["usdc", "usda"].first { MDLAsset.canExportFileExtension($0) }, "Model I/O writes no USD here")
        let mesh = MDLMesh(boxWithExtent: SIMD3(1, 1, 1), segments: SIMD3(1, 1, 1), inwardNormals: false, geometryType: .triangles, allocator: nil)
        let asset = MDLAsset()
        asset.add(mesh)
        let written = FileManager.default.temporaryDirectory.appendingPathComponent("tango-ph-\(UUID().uuidString).\(kind)")
        defer { try? FileManager.default.removeItem(at: written) }
        try asset.export(to: written)
        let layer = try Data(contentsOf: written)
        let picture = Data("jpeg".utf8), exr = Data("exr".utf8)
        var usd = Self.entry("box_1k.\(kind)", layer)
        usd["include"] = [
            "textures/box_diff_1k.jpg": Self.entry("box_diff_1k.jpg", picture),
            "textures/box_nor_gl_1k.exr": Self.entry("box_nor_gl_1k.exr", exr),
            "../escape.jpg": Self.entry("escape.jpg", picture),
        ]
        let web = FakeWeb([
            "https://api.polyhaven.com/files/box": Self.listing([
                "usd": ["1k": ["usd": usd]],
                "Diffuse": ["1k": ["jpg": Self.entry("box_top_diff_1k.jpg", picture)]],
                "nor_gl": ["1k": ["jpg": Self.entry("box_top_nor_1k.jpg", picture)]],
            ]),
            "https://dl.polyhaven.org/file/ph-assets/box_top_diff_1k.jpg": picture,
            "https://dl.polyhaven.org/file/ph-assets/box_top_nor_1k.jpg": picture,
            "https://dl.polyhaven.org/file/ph-assets/box_1k.\(kind)": layer,
            "https://dl.polyhaven.org/file/ph-assets/box_diff_1k.jpg": picture,
            "https://dl.polyhaven.org/file/ph-assets/box_nor_gl_1k.exr": exr,
            "https://dl.polyhaven.org/file/ph-assets/escape.jpg": picture,
        ])
        let (files, folder) = files(web)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = try #require(PolyHaven.Name("polyhaven:box@1k"))
        #expect(files.model(name, assets: [:], fetches: true) == nil)
        await settle(files, name, as: .model)
        let url = try #require(files.model(name, assets: [:], fetches: false))
        // The EXR and the path that would leave the archive are not asked for.
        let asked = web.asked.withLock { $0 }
        #expect(!asked.contains { $0.hasSuffix(".exr") || $0.hasSuffix("escape.jpg") })
        // Its own normal map is taken; a color map is not (its color is in the USDZ).
        #expect(asked.contains { $0.hasSuffix("box_top_nor_1k.jpg") })
        #expect(!asked.contains { $0.hasSuffix("box_top_diff_1k.jpg") })
        #expect(files.texture(name, as: .model, assets: [:], fetches: false).normal != nil)
        #expect(!files.isFetching(name, as: .texture))
        // Model I/O reads the packed file whole.
        let read = MDLAsset(url: url)
        #expect(read.count > 0)
        let entries = try Self.entries(of: try Data(contentsOf: url))
        #expect(entries.map(\.path) == ["box_1k.\(kind)", "textures/box_diff_1k.jpg"])
        #expect(entries.allSatisfy { $0.offset % 64 == 0 })
    }

    @Test func thePackerRejectsMoreEntriesThanZIP32CanCount() {
        let entry = USDZPacker.Entry(path: "a.usdc", data: Data())
        #expect(USDZPacker.pack(Array(repeating: entry, count: 65_536)) == nil)
    }

    @Test func thePackerWritesAZipEveryReaderCanList() throws {
        let one = Data((0..<1000).map { UInt8($0 % 251) }), two = Data("hello".utf8)
        let packed = try #require(USDZPacker.pack([.init(path: "a.usdc", data: one), .init(path: "t/b.jpg", data: two)]))
        let entries = try Self.entries(of: packed)
        #expect(entries.map(\.path) == ["a.usdc", "t/b.jpg"])
        #expect(entries.allSatisfy { $0.offset % 64 == 0 })
        #expect(packed.subdata(in: entries[0].offset..<entries[0].offset + one.count) == one)
        #expect(USDZPacker.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(USDZPacker.pack([.init(path: "../a", data: two)]) == nil)
        #expect(USDZPacker.pack([.init(path: "/a", data: two)]) == nil)
        #expect(USDZPacker.pack([]) == nil)
        // The system's own unzip agrees.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tango-pack-\(UUID().uuidString).usdz")
        defer { try? FileManager.default.removeItem(at: file) }
        try packed.write(to: file)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-tq", file.path]
        unzip.standardOutput = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
    }

    /// The files of a stored zip, by the local headers, and where each one's bytes begin.
    static func entries(of zip: Data) throws -> [(path: String, offset: Int)] {
        var found: [(String, Int)] = []
        var at = 0
        func u16(_ i: Int) -> Int { Int(zip[i]) | Int(zip[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        while at + 30 <= zip.count, u32(at) == 0x0403_4B50 {
            let size = u32(at + 18), nameLength = u16(at + 26), extra = u16(at + 28)
            let name = String(decoding: zip[(at + 30)..<(at + 30 + nameLength)], as: UTF8.self)
            let start = at + 30 + nameLength + extra
            found.append((name, start))
            at = start + size
        }
        return found
    }
}

/// A host's renderer finds a Poly Haven model, HDRI and texture through `SceneAssetClient`:
/// nothing until the files arrive, then the files; and only a host that fetches asks.
@Suite(.serialized) struct SceneAssetClientTests {
    @Test func aRendererFindsPolyHavenFilesOnceTheyArrive() async throws {
        let shared = PolyHavenFiles.shared
        let before = (shared.folder, shared.transport)
        defer { (shared.folder, shared.transport) = before }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-polyhaven-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hdr = Data("#?RADIANCE\n\n-Y 1 +X 1\n".utf8) + Data([128, 128, 128, 129])
        let color = Data("color".utf8)
        let web = PolyHavenFilesTests.FakeWeb([
            "https://api.polyhaven.com/files/glow": PolyHavenFilesTests.listing([
                "hdri": ["1k": ["hdr": PolyHavenFilesTests.entry("glow.hdr", hdr)]],
                "Diffuse": ["1k": ["jpg": PolyHavenFilesTests.entry("glow_diff.jpg", color)]],
            ]),
            "https://dl.polyhaven.org/file/ph-assets/glow.hdr": hdr,
            "https://dl.polyhaven.org/file/ph-assets/glow_diff.jpg": color,
        ])
        shared.folder = folder
        shared.transport = web.transport

        let quiet = LayerRenderer()
        SceneAssetClient(assets: { [:] }, fetches: false).attach(to: quiet)
        #expect(quiet.environmentURL?("polyhaven:glow@1k") == nil)
        #expect(web.asked.withLock { $0 }.isEmpty)

        let renderer = LayerRenderer()
        SceneAssetClient(assets: { [:] }, fetches: true).attach(to: renderer)
        #expect(renderer.environmentURL?("polyhaven:glow@1k") == nil)
        #expect(renderer.textureFiles?("polyhaven:glow@1k")?.all.isEmpty == true)
        let name = try #require(PolyHaven.Name("polyhaven:glow@1k"))
        for _ in 0..<400 where shared.isFetching(name, as: .hdri) || shared.isFetching(name, as: .texture) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(renderer.environmentURL?("polyhaven:glow@1k")?.lastPathComponent == "web.polyhaven.glow.1k.hdr")
        #expect(renderer.textureFiles?("polyhaven:glow@1k")?.baseColor?.lastPathComponent == "web.polyhaven.glow.1k.diff.jpg")
        // A document's own asset by its name, as before.
        let own = LayerRenderer()
        SceneAssetClient(assets: { ["paint.png": color] }, fetches: false).attach(to: own)
        #expect(own.textureFiles?("paint.png")?.baseColor != nil)
        #expect(own.modelURL?("nothing.usdz") == nil)
    }
}

/// Trimming lets go of what was used longest ago, not only what was fetched longest ago.
@Suite struct PolyHavenCacheTests {
    @Test func aFileInUseIsMarkedUsedSoTrimmingKeepsIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-polyhaven-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = PolyHavenFiles(folder: folder)
        let old = "web.polyhaven.old.1k.hdr", new = "web.polyhaven.new.1k.hdr"
        _ = PolyHavenFiles.write([old: Data(count: 100), new: Data(count: 100)], in: folder)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: folder.appendingPathComponent(old).path)
        // The old file is drawn now; then the cache is held to one file.
        #expect(files.file(old, assets: [:]) != nil)
        WebAssets.trim(folder, to: 150)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(old).path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(new).path))
    }
}
