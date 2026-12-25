import Foundation
import Testing
import UniformTypeIdentifiers
import PaperGallery
import PaperModel
@testable import PaperEditor

/// A shared `.tangoz` opens on the Mac as a document of its own, saved as a `.tango`.
@Suite struct SharedPrototypeDocumentTests {
    @Test func aSharedPrototypeOpensAndIsSavedAsAPackage() async throws {
        #expect(PaperDocument.readableContentTypes.contains(.tangoPrototype))
        #expect(PaperDocument.writableContentTypes == [.tango, .tangoLibrary])
        // What the type conforms to and its extension come from the app's Info.plist
        // (project.yml), which a test process does not have.
        #expect(UTType.tangoPrototype.identifier == "com.tango.prototype")

        // The document the scene makes for a `.tangoz` is an empty stand-in: nothing of the
        // file is read on the main thread, whatever it holds.
        let package = try Gallery.item("card")!.load()
        let file = FileWrapper(regularFileWithContents: try package.archived())
        #expect(try PaperDocument.package(from: file, contentType: .tangoPrototype).assets.isEmpty)
        #expect(try PaperDocument.package(from: FileWrapper(regularFileWithContents: Data("nope".utf8)), contentType: .tangoPrototype).assets.isEmpty)
        // A package folder still reads as one.
        let folder = try PaperDocument.package(from: try package.fileWrapper(), contentType: .tango)
        #expect(folder.document == package.document)

        // The copy is what reads the file, off the main actor, and says what is wrong with one.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tango-open-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let shared = root.appendingPathComponent("Card.tangoz")
        try package.writeArchive(to: shared)
        let staged = root.appendingPathComponent("staged/Card.tango")
        try await SharedPrototypeOpening.stage(shared, at: staged)
        let read = try DocumentPackage(contentsOf: staged)
        #expect(read.document == package.document)
        #expect(read.assets == package.assets)
        let damaged = root.appendingPathComponent("Damaged.tangoz")
        try Data("nope".utf8).write(to: damaged)
        await #expect(throws: DocumentPackage.ArchiveError.notAnArchive) {
            try await SharedPrototypeOpening.stage(damaged, at: root.appendingPathComponent("staged2/Damaged.tango"))
        }
    }

    /// AppKit autosaves and saves a document opened from a `.tangoz` in place, asking for
    /// the `.tangoz` type: refused, so no package folder replaces the file. Save As asks
    /// for a `.tango` and is written.
    @Test func aSharedPrototypeIsNeverWrittenOverItsOwnFile() throws {
        #expect(throws: CocoaError.self) { try PaperDocument.writes(as: .tangoPrototype) }
        try PaperDocument.writes(as: .tango)
    }

    /// Opening a `.tangoz` stages it as a package in a temporary folder that is removed as
    /// soon as the copy's document is made: the document holds every byte by then, a large
    /// asset's too, so nothing is read from the folder afterwards.
    @Test func aStagedCopyKeepsItsAssetsOnceItsFolderIsGone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tango-staged-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var package = try Gallery.item("card")!.load()
        let large = Data((0..<8_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        package.assets["large.bin"] = large
        let shared = root.appendingPathComponent("Card.tangoz")
        try package.writeArchive(to: shared)

        let staged = root.appendingPathComponent("staged/Card.tango")
        try await SharedPrototypeOpening.stage(shared, at: staged)
        let read = try PaperDocument.package(from: FileWrapper(url: staged, options: []), contentType: .tango)
        try FileManager.default.removeItem(at: staged.deletingLastPathComponent())
        #expect(read.assets["large.bin"] == large)
        #expect(read.document == package.document)
    }

    /// Share writes the document as it is, as `<name>.tangoz`, which reads back whole.
    @Test func shareWritesThePrototypeAsOneFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-share-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DocumentStore(package: try Gallery.item("video")!.load())
        let url = try await SharedPrototypeFile(name: "Sunset Scrubber") { store.package }.write(in: folder)
        #expect(url.lastPathComponent == "Sunset Scrubber.tangoz")
        let read = try DocumentPackage(archiveContentsOf: url)
        #expect(read.document == store.package.document)
        #expect(read.assets == store.package.assets)
        #expect(!read.assets.isEmpty)

        // A name a file cannot have is made one.
        #expect(SharedPrototypeFile(name: "a/b: c") { DocumentPackage() }.fileName == "a-b- c.tangoz")
        #expect(SharedPrototypeFile(name: "  ") { DocumentPackage() }.fileName == "Untitled.tangoz")
        #expect(SharedPrototypeFile(name: "..") { DocumentPackage() }.fileName == "Untitled.tangoz")

        // Files shared more than a day ago go; this one stays.
        let old = folder.appendingPathComponent("old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-200_000)], ofItemAtPath: old.path)
        SharedPrototypeFile.removeOld(in: folder)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
