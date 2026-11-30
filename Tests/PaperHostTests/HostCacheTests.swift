import CoreGraphics
import Foundation
import ImageIO
import PaperEngine
import PaperModel
import Testing
import UniformTypeIdentifiers
@testable import PaperHost

/// A picture file of one color, `width` × `height`, as a document's asset would hold it.
private func picture(red: CGFloat = 1, width: Int, height: Int, type: UTType = .png, orientation: Int? = nil) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(srgbRed: red, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
    CGImageDestinationAddImage(destination, context.makeImage()!, properties)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// What the host keeps for a running prototype, held to what it may keep.
@Suite(.serialized) struct HostCacheTests {
    // MARK: Pictures

    @Test func aPhotoStoredTurnedIsDecodedUpright() throws {
        // Four wide and two high as stored, with EXIF saying it is turned a quarter: a
        // phone's portrait photo. Upright it is two wide and four high.
        let turned = PictureStore.decode(picture(width: 4, height: 2, type: .jpeg, orientation: 6))
        #expect(turned?.width == 2 && turned?.height == 4)
        let upright = PictureStore.decode(picture(width: 4, height: 2, type: .jpeg, orientation: 1))
        #expect(upright?.width == 4 && upright?.height == 2)
    }

    @Test func decodedAssetsPastTheirLimitAreLetGoOneAtATimeNotAllAtOnce() {
        let store = PictureStore()
        var assets: [String: Data] = [:]
        let one = picture(width: 2, height: 2)
        for index in 0..<(PictureStore.mostDecoded + 10) { assets["p\(index).png"] = one }
        for index in 0..<(PictureStore.mostDecoded + 10) { _ = store.asset(named: "p\(index).png", in: assets) }
        let decodes = store.decodes
        // The newest ones are all still there: nothing was cleared wholesale.
        for index in 10..<(PictureStore.mostDecoded + 10) { _ = store.asset(named: "p\(index).png", in: assets) }
        #expect(store.decodes == decodes)
        // The oldest went first.
        _ = store.asset(named: "p0.png", in: assets)
        #expect(store.decodes == decodes + 1)
    }

    @Test func decodedAssetsAreHeldToABudgetOfBytes() {
        let store = PictureStore()
        // Each is 4 MB decoded: more of them than the budget holds.
        let big = picture(width: 1024, height: 1024)
        let count = PictureStore.mostDecodedBytes / (1024 * 1024 * 4) + 8
        var assets: [String: Data] = [:]
        for index in 0..<count { assets["big\(index).png"] = big }
        for index in 0..<count { _ = store.asset(named: "big\(index).png", in: assets) }
        #expect(store.decodedCost <= PictureStore.mostDecodedBytes)
        #expect(store.decodedCost > PictureStore.mostDecodedBytes / 2)
        // A picture shown again is kept over one that was not.
        _ = store.asset(named: "big\(count - 1).png", in: assets)
        #expect(store.decodes == count)
    }

    @Test func keptPicturesAreHeldToABudgetOfBytes() throws {
        let store = PictureStore()
        let big = try #require(PictureStore.decode(picture(width: 2048, height: 2048)))
        for index in 0..<20 { store.keep(big, named: "fetched:\(index)") }
        #expect(store.keptCost <= PictureStore.mostKeptBytes)
        #expect(store.kept(named: "fetched:19") != nil)
        #expect(store.kept(named: "fetched:0") == nil)
    }

    @Test func anExtensionsPictureChangedInPlaceIsDrawnAnew() throws {
        // Two files of the same length under one name and version: told apart by what is in
        // them, not by their length.
        let red = Data(repeating: 1, count: 64), dark = Data(repeating: 2, count: 64)
        #expect(ExtensionImages.digest(of: red, at: "x/a.png") != ExtensionImages.digest(of: dark, at: "x/a.png"))
        #expect(ExtensionImages.digest(of: red, at: "x/a.png") == ExtensionImages.digest(of: Data(red), at: "x/a.png"))
    }

    // MARK: Videos

    @Test func aVideoFileIsNamedByWhatIsInItAndWrittenOnce() throws {
        VideoFiles.forget()
        let bytes = Data((0..<10_000).map { UInt8($0 % 251) })
        let first = try #require(VideoFiles.assetURL(for: "clip.mov", assets: ["clip.mov": bytes]))
        // The same bytes under another name are the same file.
        let other = try #require(VideoFiles.assetURL(for: "copy.mov", assets: ["copy.mov": bytes]))
        #expect(first == other)
        #expect(first.pathExtension == "mov")
        #expect(try Data(contentsOf: first) == bytes)
        // Other bytes of the same length under the first name are another file.
        var changed = bytes
        changed[5_000] ^= 0xFF
        let second = try #require(VideoFiles.assetURL(for: "clip.mov", assets: ["clip.mov": changed]))
        #expect(second != first)
        #expect(try Data(contentsOf: second) == changed)
        // A model keeps the extension Model I/O goes by.
        #expect(VideoFiles.fileName(digest: "abc", for: "cube.obj") == "abc.obj")
        #expect(VideoFiles.fileName(digest: "abc", for: "../../x") == "abc")
    }

    @Test func anAssetChangedInPlaceInItsMiddleIsWrittenAgain() throws {
        VideoFiles.forget()
        // Large enough that a change in the middle is far from either end, and changed in
        // place in the dictionary, as an edit to a document's assets can be.
        var assets = ["clip.mov": Data((0..<20_000).map { UInt8($0 % 251) })]
        let first = try #require(VideoFiles.assetURL(for: "clip.mov", assets: assets))
        assets["clip.mov"]![10_000] ^= 0xFF
        let second = try #require(VideoFiles.assetURL(for: "clip.mov", assets: assets))
        #expect(second != first)
        #expect(try Data(contentsOf: second) == assets["clip.mov"])
        // Asked again with nothing changed, the same file.
        #expect(VideoFiles.assetURL(for: "clip.mov", assets: assets) == second)
    }

    @Test func theBytesOfAnAssetTakenOutAreLetGo() throws {
        VideoFiles.forget()
        _ = try #require(VideoFiles.assetURL(for: "gone.mov", assets: ["gone.mov": Data((0..<20_000).map { UInt8($0 % 13) })]))
        #expect(VideoFiles.knownNames == ["gone.mov"])
        // Asked with assets that no longer hold it: its bytes are not kept for its name.
        _ = VideoFiles.assetURL(for: "other.mov", assets: ["other.mov": Data([1, 2, 3])])
        #expect(VideoFiles.knownNames == ["other.mov"])
    }

    /// Two documents playing movies at once each ask with their own assets. Each once
    /// made the other's movie be hashed again, every frame.
    @Test func twoDocumentsPlayingAtOnceHashEachMovieOnce() throws {
        VideoFiles.forget()
        let one = ["a.mov": Data((0..<20_000).map { UInt8($0 % 17) })]
        let two = ["b.mov": Data((0..<20_000).map { UInt8($0 % 19) })]
        for _ in 0..<20 {
            _ = try #require(VideoFiles.url(for: "a.mov", assets: one))
            _ = try #require(VideoFiles.url(for: "b.mov", assets: two))
        }
        #expect(VideoFiles.hashes == 2)
    }

    /// The same bytes under a name of another kind are a file of that kind.
    @Test func theSameBytesUnderAnotherExtensionKeepTheirOwn() throws {
        VideoFiles.forget()
        let bytes = Data((0..<20_000).map { UInt8($0 % 23) })
        let plain = try #require(VideoFiles.assetURL(for: "model", assets: ["model": bytes, "model.obj": bytes]))
        let obj = try #require(VideoFiles.assetURL(for: "model.obj", assets: ["model": bytes, "model.obj": bytes]))
        #expect(plain.pathExtension.isEmpty)
        #expect(obj.pathExtension == "obj")
    }

    @Test func videoFilesNothingHasUsedForAWeekAreDeleted() throws {
        VideoFiles.forget()
        let folder = VideoFiles.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent("w24-old-\(UUID().uuidString).mov")
        let fresh = folder.appendingPathComponent("w24-fresh-\(UUID().uuidString).mov")
        try Data([1]).write(to: old)
        try Data([2]).write(to: fresh)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 24 * 60 * 60)], ofItemAtPath: old.path)
        VideoFiles.prune()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        try? FileManager.default.removeItem(at: fresh)
    }

    // MARK: Fetched icons and fonts

    @Test func theCacheOnThisDeviceIsTrimmedToItsLimitOldestFirst() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("w24-web-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<5 {
            let file = folder.appendingPathComponent("web.font.F.\(index).ttf")
            try Data(repeating: 0, count: 1000).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(index - 10) * 60)], ofItemAtPath: file.path)
        }
        WebAssets.write(Data(repeating: 1, count: 1000), to: folder.appendingPathComponent("web.font.F.new.ttf"), in: folder, limit: 3500)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(left == ["web.font.F.3.ttf", "web.font.F.4.ttf", "web.font.F.new.ttf"])
    }

    @Test @MainActor func aGlyphInTheCacheReachesALiveRendererWithoutReadingTheDiskOnTheMainThread() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("w24-glyphs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let icon = try #require(IconName("material:home"))
        let name = try #require(MaterialSymbols.assetName(icon, weight: 400))
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 -960 960 960"><path d="M480-120 120-480l360-360 360 360-360 360Z"/></svg>"#
        try Data(svg.utf8).write(to: folder.appendingPathComponent(name))
        let web = WebAssets(folder: folder)
        let asked = Asked()
        web.transport = { _ in asked.add(); throw URLError(.notConnectedToInternet) }
        // A host that fetches is answered from memory only, now, and the file arrives.
        #expect(web.glyph(icon, weight: 400, assets: [:], fetches: true) == nil)
        for _ in 0..<200 where web.glyph(icon, weight: 400, assets: [:], fetches: true) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(web.glyph(icon, weight: 400, assets: [:], fetches: true) != nil)
        #expect(asked.count == 0, "the cache had it: nothing should be fetched")
        // A host that does not fetch (a picture) reads the cache at once, so it is the same every time.
        let still = WebAssets(folder: folder)
        #expect(still.glyph(icon, weight: 400, assets: [:], fetches: false) != nil)
    }

    nonisolated final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        func add() { lock.lock(); asked += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return asked }
    }

    @Test @MainActor func filesHeldInMemoryAreHeldToTheirLimit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("w24-memory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let chunk = 4 * 1024 * 1024
        let count = WebAssets.mostMemoryBytes / chunk + 4
        for index in 0..<count {
            try Data(repeating: UInt8(index % 255), count: chunk).write(to: folder.appendingPathComponent("web.font.F.\(index).ttf"))
        }
        let web = WebAssets(folder: folder)
        for index in 0..<count { #expect(web.data(named: "web.font.F.\(index).ttf") != nil) }
        #expect(web.memoryCost <= WebAssets.mostMemoryBytes)
        #expect(web.memoryCost > WebAssets.mostMemoryBytes / 2)
    }
}
