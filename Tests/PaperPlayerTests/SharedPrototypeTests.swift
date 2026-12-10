import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperPlayer

@Suite struct SharedPrototypeTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tango-shared-\(UUID().uuidString)", isDirectory: true)
    }

    /// A `.tangoz` from Files or AirDrop is kept as a `.tango` is, and its inbox copy goes.
    /// It is what someone else shared, so it may not reach this device's network.
    @Test func aSharedFileIsKeptAndItsInboxCopyDeleted() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appendingPathComponent("Documents/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let library = PlayerLibrary(folder: root.appendingPathComponent("Prototypes"), inbox: inbox) { _, _ in }
        let package = Gallery.item("video")!.package()
        let copy = inbox.appendingPathComponent("Sunset Scrubber.tangoz")
        try package.writeArchive(to: copy)
        let entry = try #require(await library.add(fileAt: copy))
        #expect(entry.name == "Sunset Scrubber")
        // A shared file: kept from the local network.
        #expect(!entry.reachesLocalNetwork)
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        let kept = try #require(library.package(for: entry))
        #expect(kept.document == package.document)
        #expect(kept.assets == package.assets)
        // The same prototype as a package is the same entry, and stays kept from the network.
        let folderCopy = root.appendingPathComponent("Card.tango")
        try package.write(to: folderCopy)
        let again = try #require(await library.add(fileAt: folderCopy))
        #expect(again.id == entry.id && !again.reachesLocalNetwork)

        // Known by its first bytes, whatever its name.
        let renamed = inbox.appendingPathComponent("download.bin")
        try Gallery.item("card")!.package().writeArchive(to: renamed)
        #expect(await library.add(fileAt: renamed) != nil)

        // A damaged one says why, and its inbox copy goes.
        let damaged = inbox.appendingPathComponent("Damaged.tangoz")
        try Data(try package.archived().prefix(1000)).write(to: damaged)
        #expect(await library.add(fileAt: damaged) == nil)
        #expect(library.problem?.contains("Damaged") == true)
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: damaged.path))

        // One from a newer tango is kept to open later.
        let newer = inbox.appendingPathComponent("Future.tangoz")
        var future = DocumentPackage()
        future.document.version = 99
        try future.writeArchive(to: newer)
        #expect(await library.add(fileAt: newer) == nil)
        #expect(library.problem?.contains("newer tango") == true)
        await library.written()
        #expect(FileManager.default.fileExists(atPath: newer.path))
    }

    /// Every gallery example survives the trip through one file whole.
    @Test func everyGalleryExampleRoundTripsThroughAnArchive() throws {
        for item in Gallery.items {
            let package = try item.load()
            let read = try DocumentPackage(archive: try package.archived())
            #expect(read.document == package.document, "\(item.id)")
            #expect(read.assets == package.assets, "\(item.id)")
            #expect(read.extensions == package.extensions, "\(item.id)")
        }
    }

    /// A library written before sharing reads every entry as the person's own, and one
    /// written now reads back as it was.
    @Test func whetherAPrototypeWasSharedIsKept() throws {
        let old = Data(#"[{"id":"abc","name":"Old","saved":0}]"#.utf8)
        let read = try JSONDecoder().decode([PlayerLibrary.Entry].self, from: old)
        #expect(read.first?.reachesLocalNetwork == true)
        let shared = PlayerLibrary.Entry(id: "ghi", name: "File", saved: Date(timeIntervalSince1970: 0), reachesLocalNetwork: false)
        let written = try JSONDecoder().decode(PlayerLibrary.Entry.self, from: JSONEncoder().encode(shared))
        #expect(written == shared && !written.reachesLocalNetwork)
    }

    /// The iPhone's own share flow: the `.tangoz` arrives in Files (a download, AirDrop, a
    /// message) and the person opens it from there. It plays kept from this device's network, after a relaunch
    /// too, and opening the same prototype again, as a `.tangoz` or a `.tango`, or a save from
    /// the library's own `save`, never gives it the network back.
    @Test func aSharedFileFromFilesStaysKeptFromTheNetwork() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let prototypes = root.appendingPathComponent("Prototypes")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let package = Gallery.item("card")!.package()
        let downloaded = downloads.appendingPathComponent("Card Deck.tangoz")
        try package.writeArchive(to: downloaded)

        let library = PlayerLibrary(folder: prototypes, inbox: nil) { _, _ in }
        let entry = try #require(await library.add(fileAt: downloaded))
        #expect(!entry.reachesLocalNetwork)
        await library.written()

        // After a relaunch, the saved library still says so.
        let relaunched = PlayerLibrary(folder: prototypes, inbox: nil) { _, _ in }
        let reopened = try #require(relaunched.entries.first { $0.id == entry.id })
        #expect(!reopened.reachesLocalNetwork)
        #expect(relaunched.package(for: reopened)?.document == package.document)

        // Opened again from Files, as a `.tangoz` or as a `.tango` package: still kept from it.
        #expect(await relaunched.add(fileAt: downloaded)?.reachesLocalNetwork == false)
        let folderCopy = downloads.appendingPathComponent("Card Deck.tango")
        try package.write(to: folderCopy)
        #expect(await relaunched.add(fileAt: folderCopy)?.reachesLocalNetwork == false)
        #expect(relaunched.save(package, id: entry.id, name: "Card Deck"))
        #expect(relaunched.entries.first?.reachesLocalNetwork == false)
        #expect(relaunched.entries.count == 1)
        await relaunched.written()
        #expect(PlayerLibrary(folder: prototypes, inbox: nil) { _, _ in }.entries.first?.reachesLocalNetwork == false)

        // Deleted and opened again as a `.tango` package (a zip in a message expands to one):
        // a file from Files is kept from the network whatever its form.
        relaunched.delete(reopened)
        let again = try #require(await relaunched.add(fileAt: folderCopy))
        #expect(again.id == entry.id && !again.reachesLocalNetwork)
        await relaunched.written()
        // What the paired Mac sends is the person's own.
        #expect(relaunched.save(package, id: "mac-1", name: "From the Mac"))
        #expect(relaunched.entries.first?.reachesLocalNetwork == true)
        await relaunched.written()
    }

    /// The phone reads a `.tangoz` with a limit of its own, under the Mac's: one whose files
    /// say they come to more is refused before anything is copied.
    @Test func aSharedFileIsReadWithThePhonesLimit() async throws {
        #expect(PlayerLibrary.mostArchiveBytes < DocumentPackage.archiveMostBytes)
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = PlayerLibrary(folder: root.appendingPathComponent("Prototypes"), inbox: nil) { _, _ in }
        var package = DocumentPackage()
        package.assets["a.bin"] = Data(count: 10)
        var data = try package.archived()
        // Declare the asset as larger than the phone takes, in the directory.
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        let end = data.count - 22
        var cursor = u16(end + 16) | u16(end + 18) << 16
        for _ in 0..<u16(end + 10) {
            let name = String(decoding: data[(cursor + 46)..<(cursor + 46 + u16(cursor + 28))], as: UTF8.self)
            if name == "assets/a.bin" {
                let size = PlayerLibrary.mostArchiveBytes + 1
                for offset in [20, 24] {
                    for byte in 0..<4 { data[cursor + offset + byte] = UInt8(size >> (8 * byte) & 0xFF) }
                }
            }
            cursor += 46 + u16(cursor + 28) + u16(cursor + 30) + u16(cursor + 32)
        }
        let file = root.appendingPathComponent("Big.tangoz")
        try data.write(to: file)
        #expect(await library.add(fileAt: file) == nil)
        #expect(library.problem?.contains("too large") == true)
        #expect(library.entries.isEmpty)
    }

    /// Two prototypes with the same document and other assets are two entries: the second
    /// does not quietly replace what the first kept.
    @Test func theSameDocumentWithOtherAssetsIsAnotherEntry() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appendingPathComponent("Files", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let library = PlayerLibrary(folder: root.appendingPathComponent("Prototypes"), inbox: nil) { _, _ in }
        var first = Gallery.item("card")!.package()
        first.assets["extra.png"] = Data([1, 2, 3])
        var second = first
        second.assets["extra.png"] = Data([4, 5, 6])
        try first.writeArchive(to: files.appendingPathComponent("One.tangoz"))
        try second.writeArchive(to: files.appendingPathComponent("Two.tangoz"))
        let one = try #require(await library.add(fileAt: files.appendingPathComponent("One.tangoz")))
        let two = try #require(await library.add(fileAt: files.appendingPathComponent("Two.tangoz")))
        #expect(one.id != two.id)
        #expect(library.entries.count == 2)
        // The same file again is the same entry.
        #expect(await library.add(fileAt: files.appendingPathComponent("One.tangoz"))?.id == one.id)
        #expect(library.entries.count == 2)
    }
}
