import Foundation
import Testing
import UniformTypeIdentifiers
import PaperGallery
import PaperModel
@testable import PaperEditor

/// A shared `.tangoz` opens on the Mac as a document of its own, saved as a `.tango`.
@Suite struct SharedPrototypeDocumentTests {
    @Test func aSharedPrototypeOpensAndIsSavedAsAPackage() throws {
        #expect(PaperDocument.readableContentTypes.contains(.tangoPrototype))
        #expect(PaperDocument.writableContentTypes == [.tango])
        // What the type conforms to and its extension come from the app's Info.plist
        // (project.yml), which a test process does not have.
        #expect(UTType.tangoPrototype.identifier == "com.tango.prototype")

        let package = try Gallery.item("card")!.load()
        let file = FileWrapper(regularFileWithContents: try package.archived())
        let read = try PaperDocument.package(from: file, contentType: .tangoPrototype)
        #expect(read.document == package.document)
        #expect(read.assets == package.assets)
        // A package folder still reads as one.
        let folder = try PaperDocument.package(from: try package.fileWrapper(), contentType: .tango)
        #expect(folder.document == package.document)
        // A damaged one says why.
        #expect(throws: DocumentPackage.ArchiveError.notAnArchive) {
            try PaperDocument.package(from: FileWrapper(regularFileWithContents: Data("nope".utf8)), contentType: .tangoPrototype)
        }
    }
}
