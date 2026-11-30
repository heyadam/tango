import AppKit
import Foundation
import PaperGallery
import PaperModel
import Testing
@testable import PaperEditor

@MainActor struct WelcomeThumbnailsTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Thumbnails-\(UUID().uuidString)")

    private func example(_ id: String = "card") -> WelcomeEntry {
        .example(Gallery.items.first { $0.id == id }!)
    }

    private func recent(at url: URL, modified: Date) -> WelcomeEntry {
        .recent(WelcomeRecent(url: url, name: "Doc", folder: "~", modified: modified))
    }

    private func pngs(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
    }

    @Test func aPictureIsDrawnOnceAndThenReadFromDisk() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = WelcomeThumbnails(directory: folder, stamp: "1")
        #expect(await first.picture(for: example()) != nil)
        #expect(first.draws == 1)
        #expect(FileManager.default.fileExists(atPath: first.place(for: example()).path))

        // Another run of the same build: nothing is drawn.
        let second = WelcomeThumbnails(directory: folder, stamp: "1")
        let read = await second.picture(for: example())
        #expect(read != nil)
        #expect(second.draws == 0)
    }

    @Test func anotherBuildDrawsExamplesAgainAndKeepsOnlyTheLastFewOtherBuilds() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // Five older builds, oldest first.
        for build in 1...5 {
            let older = folder.appendingPathComponent("examples-\(build)")
            try FileManager.default.createDirectory(at: older, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(build - 10) * 60)], ofItemAtPath: older.path)
        }
        let new = WelcomeThumbnails(directory: folder, stamp: "6")
        _ = await new.picture(for: example())
        await new.tidied()
        #expect(new.draws == 1)
        let builds = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("examples-") }.sorted()
        #expect(builds == ["examples-3", "examples-4", "examples-5", "examples-6"])
    }

    @Test func aStoppedPrewarmCanStartAgain() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = Gallery.items.filter { ["card", "controls"].contains($0.id) }
        let thumbnails = WelcomeThumbnails(directory: folder, stamp: "1")
        thumbnails.prewarm(items)
        thumbnails.stopPrewarm()
        thumbnails.prewarm(items)
        await thumbnails.prewarmed()
        #expect(pngs(in: folder.appendingPathComponent("examples-1")) == ["card.png", "controls.png"])
    }

    @Test func askingTwiceAtOnceDrawsOnce() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let thumbnails = WelcomeThumbnails(directory: folder, stamp: "1")
        async let a = thumbnails.picture(for: example())
        async let b = thumbnails.picture(for: example())
        let (one, two) = await (a, b)
        #expect(one != nil && two != nil)
        #expect(thumbnails.draws == 1)
    }

    @Test func aRecentFileSavedAgainIsDrawnAgainAndItsOldPictureGoes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Doc.tango")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try DocumentPackage(document: .blank()).write(to: file)

        let thumbnails = WelcomeThumbnails(directory: folder, stamp: "1")
        _ = await thumbnails.picture(for: recent(at: file, modified: Date(timeIntervalSince1970: 100)))
        _ = await thumbnails.picture(for: recent(at: file, modified: Date(timeIntervalSince1970: 100)))
        #expect(thumbnails.draws == 1)
        _ = await thumbnails.picture(for: recent(at: file, modified: Date(timeIntervalSince1970: 200)))
        #expect(thumbnails.draws == 2)
        let kept = pngs(in: folder.appendingPathComponent("recent"))
        #expect(kept == [thumbnails.place(for: recent(at: file, modified: Date(timeIntervalSince1970: 200))).lastPathComponent])
    }

    @Test func prewarmKeepsWhatIsMissingOnDisk() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = Gallery.items.filter { ["card", "controls"].contains($0.id) }
        let thumbnails = WelcomeThumbnails(directory: folder, stamp: "1")
        _ = await thumbnails.picture(for: .example(items[0]))
        thumbnails.prewarm(items)
        await thumbnails.prewarmed()
        #expect(thumbnails.draws == 2)
        #expect(pngs(in: folder.appendingPathComponent("examples-1")) == ["card.png", "controls.png"])
    }
}
