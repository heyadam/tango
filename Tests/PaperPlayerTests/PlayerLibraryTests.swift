import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperLink
import PaperModel
@testable import PaperPlayer

@Suite struct PlayerLibraryTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tango-library-\(UUID().uuidString)", isDirectory: true)
    }

    /// The waits a library asked for, which the test lets run out when it likes.
    final class Waits {
        var work: [@MainActor () -> Void] = []

        /// Every wait runs out.
        func run() {
            let all = work
            work = []
            for item in all { item() }
        }

        /// Every wait but the newest runs out, as when something arrives mid-wait.
        func runEarlier() {
            let earlier = work.dropLast()
            work = Array(work.suffix(1))
            for item in earlier { item() }
        }
    }

    private func library(at folder: URL) -> (PlayerLibrary, run: () -> Void) {
        let (library, waits) = waiting(at: folder)
        return (library, { waits.run() })
    }

    private func waiting(at folder: URL) -> (PlayerLibrary, Waits) {
        let waits = Waits()
        return (PlayerLibrary(folder: folder) { _, work in waits.work.append(work) }, waits)
    }

    /// A file opened from Files is played the moment it is kept, before its folder is
    /// written: reading it then must not find a half-written package.
    @Test func aPrototypeJustKeptReadsBeforeItsFilesAreWritten() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = Gallery.item("card")!.package()
        let (library, _) = library(at: folder)
        #expect(library.save(package, id: "doc", name: "Card"))
        let entry = try #require(library.entries.first)
        // Nothing has come back from the disk queue yet: this runs on the main thread.
        let read = try #require(library.package(for: entry))
        #expect(read.document == package.document)
        #expect(library.problem == nil)
        await library.written()
        #expect(try #require(library.package(for: entry)).document == package.document)
    }

    @Test func aKeptPrototypeOpensLaterUnchangedWithNoMac() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = Gallery.item("video")!.package()
        let (library, run) = library(at: folder)
        library.received(.init(prototype: "doc", name: "Video", revision: 1), package)
        // Not yet: it waits for things to be quiet.
        #expect(library.entries.isEmpty)
        run()
        #expect(library.entries.map(\.name) == ["Video"])
        await library.written()
        #expect(library.pictures["doc"] != nil)

        // Another launch: its picture is decoded once, off the main thread.
        let (again, _) = self.library(at: folder)
        await again.written()
        #expect(again.pictures["doc"] != nil)
        let entry = try #require(again.entries.first)
        let read = try #require(again.package(for: entry))
        #expect(read.document == package.document)
        #expect(read.assets == package.assets)
        #expect(FileManager.default.fileExists(atPath: again.pictureURL(entry.id).path))
    }

    @Test func aDragWritesNothingUntilItEndsAndThenWhereItEnded() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, waits) = waiting(at: folder)
        let run = { waits.run() }
        var document = Gallery.item("card")!.make()
        for step in 1...40 {
            document.screen.name = "Step \(step)"
            library.received(.init(prototype: "doc", name: "Card", revision: step), DocumentPackage(document: document))
            // The waits of earlier steps run out while the drag goes on: nothing is written.
            if step % 10 == 0 {
                waits.runEarlier()
                #expect(library.entries.isEmpty)
            }
        }
        run()
        #expect(library.entries.count == 1)
        await library.written()
        #expect(library.package(for: library.entries[0])?.document.screen.name == "Step 40")
        // Leaving the app writes what is waiting at once.
        document.screen.name = "Last"
        library.received(.init(prototype: "doc", name: "Card", revision: 41), DocumentPackage(document: document))
        library.flush()
        await library.written()
        #expect(library.package(for: library.entries[0])?.document.screen.name == "Last")
    }

    @Test func aPreviewIsNeverKeptAndTheSameIdReplaces() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, run) = library(at: folder)
        let package = Gallery.item("card")!.package()
        library.received(.init(prototype: "doc", name: "Component", revision: 1, keeps: false), package)
        run()
        #expect(library.entries.isEmpty)
        library.save(package, id: "doc", name: "First")
        library.save(package, id: "other", name: "Other")
        library.save(package, id: "doc", name: "Renamed")
        #expect(library.entries.map(\.name) == ["Renamed", "Other"])
        library.delete(library.entries[0])
        #expect(library.entries.map(\.name) == ["Other"])
        await library.written()
        #expect(self.library(at: folder).0.entries.map(\.name) == ["Other"])
    }

    @Test func anIdFromOutsideCannotLeaveTheFolder() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent().appendingPathComponent("escaped.tango")) }
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = library(at: folder)
        #expect(library.save(Gallery.item("card")!.package(), id: "../escaped", name: "Sneaky"))
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().appendingPathComponent("escaped.tango").path))
        #expect(!library.save(Gallery.item("card")!.package(), id: "../..", name: "Nothing left"))
    }

    @Test func aFileIsCopiedInAndOneFromANewerTangoIsRefusedWithAReason() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = library(at: folder)
        let file = folder.appendingPathComponent("Incoming/Sunset Scrubber.tango")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Gallery.item("video")!.package().write(to: file)
        let entry = try #require(await library.add(fileAt: file))
        #expect(entry.name == "Sunset Scrubber")
        // A `.tango` package is the person's own: it reaches the local network, as on the Mac.
        #expect(entry.reachesLocalNetwork)
        // Opened again, the same file is the same entry.
        #expect(await library.add(fileAt: file)?.id == entry.id)
        #expect(library.entries.count == 1)
        await library.written()
        #expect(library.package(for: entry)?.assets.isEmpty == false)

        let newer = folder.appendingPathComponent("Incoming/Future.tango")
        try FileManager.default.createDirectory(at: newer, withIntermediateDirectories: true)
        try Data(#"{"version": 99}"#.utf8).write(to: newer.appendingPathComponent("document.json"))
        #expect(await library.add(fileAt: newer) == nil)
        #expect(library.problem?.contains("newer tango") == true)
        #expect(library.entries.count == 1)
    }

    /// iOS copies a file opened from another app into Documents/Inbox: once kept, the copy
    /// goes, so the phone does not hold every prototype twice. One opened elsewhere stays.
    @Test func theInboxCopyOfAnOpenedFileIsDeletedOnceKept() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appendingPathComponent("Documents/Inbox", isDirectory: true)
        let library = PlayerLibrary(folder: root.appendingPathComponent("Prototypes"), inbox: inbox) { _, _ in }
        let copy = inbox.appendingPathComponent("Sunset Scrubber.tango")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let package = Gallery.item("video")!.package()
        try package.write(to: copy)
        let entry = try #require(await library.add(fileAt: copy))
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        let kept = try #require(library.package(for: entry))
        #expect(kept.document == package.document)
        #expect(kept.assets == package.assets)

        // One made with a newer tango is kept, to open after the app is updated.
        let future = inbox.appendingPathComponent("Future.tango")
        try FileManager.default.createDirectory(at: future, withIntermediateDirectories: true)
        try Data(#"{"version": 99}"#.utf8).write(to: future.appendingPathComponent("document.json"))
        #expect(await library.add(fileAt: future) == nil)
        await library.written()
        #expect(FileManager.default.fileExists(atPath: future.path))

        // One that cannot be read at all is no use to anyone.
        let broken = inbox.appendingPathComponent("Broken.tango")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appendingPathComponent("document.json"))
        #expect(await library.add(fileAt: broken) == nil)
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: broken.path))

        // Not the inbox: not the library's to delete.
        let elsewhere = root.appendingPathComponent("Documents/Inbox Elsewhere/Card.tango")
        try FileManager.default.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Gallery.item("card")!.package().write(to: elsewhere)
        #expect(await library.add(fileAt: elsewhere) != nil)
        await library.written()
        #expect(FileManager.default.fileExists(atPath: elsewhere.path))
    }

    @Test func idsThatLoseCharactersAreNotOneFile() {
        #expect(PlayerLibrary.fileName(for: "ab") == "ab")
        #expect(PlayerLibrary.fileName(for: "4F0C-uuid") == "4F0C-uuid")
        let names = ["a/b", "ab", "a.b", "a b", "../ab"].map(PlayerLibrary.fileName(for:))
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.hasPrefix("ab") && !$0.contains("/") && !$0.contains(".") })
        // Cut short at 80 characters, two long ids that differ at the end stay apart.
        let long = String(repeating: "x", count: 100)
        #expect(PlayerLibrary.fileName(for: long + "1") != PlayerLibrary.fileName(for: long + "2"))
        #expect(PlayerLibrary.fileName(for: "../..").isEmpty)
    }

    @Test func twoIdsThatOnceSharedAFileKeepTheirOwn() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = library(at: folder)
        var first = Gallery.item("card")!.make()
        first.screen.name = "Slash"
        var second = first
        second.screen.name = "Plain"
        library.save(DocumentPackage(document: first), id: "a/b", name: "Slash")
        library.save(DocumentPackage(document: second), id: "ab", name: "Plain")
        await library.written()
        let (again, _) = self.library(at: folder)
        let names = Dictionary(uniqueKeysWithValues: again.entries.map { ($0.id, again.package(for: $0)?.document.screen.name) })
        #expect(names == ["a/b": "Slash", "ab": "Plain"])
    }

    @Test func aPictureThatCannotBeDrawnTakesTheOldOneAway() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = library(at: folder)
        var document = Gallery.item("card")!.make()
        library.save(DocumentPackage(document: document), id: "doc", name: "Card")
        await library.written()
        #expect(FileManager.default.fileExists(atPath: library.pictureURL("doc").path))
        // A screen too large to draw a picture of.
        document.screen.set(.size, .size(Size2(width: 9000, height: 9000)))
        library.save(DocumentPackage(document: document), id: "doc", name: "Card")
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: library.pictureURL("doc").path))
        #expect(library.pictures["doc"] == nil)
    }

    @Test func savesMadeQuicklyLandInOrderOnceEach() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _) = library(at: folder)
        var document = Gallery.item("card")!.make()
        for step in 1...5 {
            document.screen.name = "Step \(step)"
            library.save(DocumentPackage(document: document), id: "doc", name: "Card \(step)")
            library.save(DocumentPackage(document: document), id: "other-\(step % 2)", name: "Other \(step)")
        }
        // Listed at once, before anything is on disk.
        #expect(library.entries.map(\.name) == ["Other 5", "Card 5", "Other 4"])
        await library.written()
        let (again, _) = self.library(at: folder)
        #expect(again.entries.map(\.name) == ["Other 5", "Card 5", "Other 4"])
        let doc = try #require(again.entries.first { $0.id == "doc" })
        #expect(again.package(for: doc)?.document.screen.name == "Step 5")
        #expect(library.pictures.keys.sorted() == ["doc", "other-0", "other-1"])

        // Deleted straight after a save: nothing of it is left once the writes are done.
        library.save(DocumentPackage(document: document), id: "gone", name: "Gone")
        library.delete(library.entries[0])
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("gone.tango").path))
        #expect(!FileManager.default.fileExists(atPath: library.pictureURL("gone").path))
        #expect(library.pictures["gone"] == nil)
        #expect(self.library(at: folder).0.entries.count == 3)
    }
}
