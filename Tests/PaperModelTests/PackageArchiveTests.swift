import Foundation
import Testing
@testable import PaperModel

/// A `.tangoz` is a package as one stored zip, read from untrusted bytes.
@Suite struct PackageArchiveTests {
    private func package() -> DocumentPackage {
        var document = Document()
        document.resizable = true
        return DocumentPackage(
            document: document,
            assets: ["photo.png": Data((0..<5000).map { UInt8($0 % 251) }), "Clip – été.mov": Data("movie".utf8), "empty.txt": Data()],
            extensions: ["com.example.weather": [
                "extension.json": Data(#"{"id":"com.example.weather"}"#.utf8),
                "scripts/main.js": Data("export default {}".utf8),
            ]]
        )
    }

    @Test func packageSkipsNonDirectoryAssetContainers() throws {
        let link = FileWrapper(symbolicLinkWithDestinationURL: URL(fileURLWithPath: "/missing"))
        let file = FileWrapper(regularFileWithContents: try Document().encoded())
        let folder = FileWrapper(directoryWithFileWrappers: ["document.json": file, "assets": link])
        #expect(try DocumentPackage(fileWrapper: folder).assets.isEmpty)
        #expect(throws: DocumentPackage.PackageError.self) { try DocumentPackage(fileWrapper: file) }
    }

    // MARK: Byte surgery on a written archive

    private func u16(_ data: Data, _ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
    private func u32(_ data: Data, _ at: Int) -> Int { u16(data, at) | u16(data, at + 2) << 16 }

    private func put16(_ data: inout Data, _ at: Int, _ value: Int) {
        data[at] = UInt8(value & 0xFF)
        data[at + 1] = UInt8(value >> 8 & 0xFF)
    }

    private func put32(_ data: inout Data, _ at: Int, _ value: Int) {
        put16(&data, at, value & 0xFFFF)
        put16(&data, at + 2, value >> 16 & 0xFFFF)
    }

    private func end(_ data: Data) -> Int { data.count - 22 }

    /// Where each entry's central record and local header are.
    private func records(_ data: Data) -> [(central: Int, local: Int)] {
        let end = data.count - 22
        var cursor = u32(data, end + 16)
        var found: [(Int, Int)] = []
        for _ in 0..<u16(data, end + 10) {
            found.append((cursor, u32(data, cursor + 42)))
            cursor += 46 + u16(data, cursor + 28) + u16(data, cursor + 30) + u16(data, cursor + 32)
        }
        return found
    }

    /// Every occurrence of `old` (a name, in both headers) becomes `new`, of the same length.
    private func rename(_ data: Data, _ old: String, _ new: String) -> Data {
        let old = Array(old.utf8), new = Array(new.utf8)
        precondition(old.count == new.count)
        var bytes = Array(data)
        var index = 0
        while index + old.count <= bytes.count {
            if Array(bytes[index..<index + old.count]) == old {
                bytes.replaceSubrange(index..<index + old.count, with: new)
                index += old.count
            } else {
                index += 1
            }
        }
        return Data(bytes)
    }

    private func archive(_ entries: [(String, String)]) throws -> Data {
        try StoredZip.write(entries.map { .init(name: $0.0, data: Data($0.1.utf8)) })
    }

    private func documentJSON() throws -> String {
        String(decoding: try Document().encoded(), as: UTF8.self)
    }

    private func refuses(_ data: Data, _ expected: DocumentPackage.ArchiveError, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: expected, sourceLocation: sourceLocation) { try DocumentPackage(archive: data) }
    }

    // MARK: Round trips

    @Test func aPackageRoundTripsWithItsAssetsAndExtensions() throws {
        let package = package()
        let data = try package.archived()
        #expect(DocumentPackage.looksLikeArchive(data))
        let read = try DocumentPackage(archive: data)
        #expect(read.document == package.document)
        #expect(read.assets == package.assets)
        #expect(read.extensions == package.extensions)
        // The same package is the same bytes.
        #expect(try package.archived() == data)
        // The document comes first, as a reader streaming it would want.
        #expect(records(data).first.map { String(decoding: data[($0.local + 30)..<($0.local + 30 + 13)], as: UTF8.self) } == "document.json")
    }

    @Test func anEmptyPackageRoundTrips() throws {
        let empty = DocumentPackage()
        let read = try DocumentPackage(archive: empty.archived())
        #expect(read.assets.isEmpty && read.extensions.isEmpty)
        #expect(read.document == empty.document)
    }

    @Test func aFileOnDiskRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("archive-\(UUID().uuidString).tangoz")
        defer { try? FileManager.default.removeItem(at: url) }
        try package().writeArchive(to: url)
        #expect(try DocumentPackage(archiveContentsOf: url).assets == package().assets)
    }

    #if os(macOS)
    /// Any unzip reads one: the format is a plain zip, not tango's own.
    @Test func unzipAcceptsAWrittenArchive() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("archive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Shared.tangoz")
        try package().writeArchive(to: url)
        for arguments in [["-t", url.path], ["-q", url.path, "-d", folder.appendingPathComponent("out").path]] {
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = arguments
            unzip.standardOutput = FileHandle.nullDevice
            try unzip.run()
            unzip.waitUntilExit()
            #expect(unzip.terminationStatus == 0)
        }
        // What unzip makes is a package tango opens.
        let unpacked = try DocumentPackage(contentsOf: folder.appendingPathComponent("out"))
        #expect(unpacked.assets == package().assets)
        #expect(unpacked.extensions == package().extensions)
    }
    #endif

    @Test func foldersAndStrayEntriesArePassedOver() throws {
        let data = try archive([
            ("assets/", ""), ("document.json", try documentJSON()), ("assets/a.png", "a"),
            ("__MACOSX/._a.png", "junk"), ("assets/deeper/b.png", "b"), ("extensions/Not An ID/x.js", "x"),
            ("extensions/com.example.ok/.hidden", "h"), ("extensions/com.example.ok/main.js", "m"),
        ])
        let read = try DocumentPackage(archive: data)
        #expect(read.assets == ["a.png": Data("a".utf8)])
        #expect(read.extensions == ["com.example.ok": ["main.js": Data("m".utf8)]])
    }

    // MARK: Refusals

    @Test func aDocumentIsRequiredAndANewerOneSaysSo() throws {
        #expect(throws: DocumentPackage.PackageError.self) { try DocumentPackage(archive: try archive([("assets/a.png", "a")])) }
        #expect(throws: Document.LoadError.unsupportedVersion(99)) {
            try DocumentPackage(archive: try archive([("document.json", #"{"version": 99}"#)]))
        }
    }

    @Test func compressedEntriesAreRefused() throws {
        var data = try package().archived()
        let second = records(data)[1]
        put16(&data, second.central + 10, 8) // deflate
        put16(&data, second.local + 8, 8)
        refuses(data, .compressed("assets/Clip – été.mov"))
    }

    private func catchArchiveError(_ data: Data) -> DocumentPackage.ArchiveError? {
        do {
            _ = try DocumentPackage(archive: data)
            return nil
        } catch {
            return error as? DocumentPackage.ArchiveError
        }
    }

    @Test func encryptedEntriesAreRefused() throws {
        var data = try package().archived()
        let first = records(data)[0]
        put16(&data, first.central + 8, 0x0801)
        refuses(data, .encrypted("document.json"))
    }

    @Test func zip64IsRefused() throws {
        var data = try package().archived()
        put16(&data, end(data) + 8, 0xFFFF)
        put16(&data, end(data) + 10, 0xFFFF)
        refuses(data, .zip64)

        var offset = try package().archived()
        put32(&offset, end(offset) + 16, 0xFFFF_FFFF)
        refuses(offset, .zip64)

        var entry = try package().archived()
        put32(&entry, records(entry)[1].central + 24, 0xFFFF_FFFF)
        refuses(entry, .zip64)
    }

    @Test func namesThatEscapeAreRefused() throws {
        let json = try documentJSON()
        let base = try archive([("document.json", json), ("assets/xx/evil", "e")])
        for unsafe in ["assets/../evil", "/ssets/xx/evil", "assets\\xx\\evil", "assets/x\0/evil", "assets//x/evil", "assets/./ evil"] {
            let data = rename(base, "assets/xx/evil", unsafe)
            #expect(catchArchiveError(data) == .unsafeName(unsafe), "\(unsafe.debugDescription)")
        }
        // A name that is not UTF-8.
        var bytes = base
        let name = records(base)[1]
        bytes[name.central + 46] = 0xFF
        bytes[name.local + 30] = 0xFF
        #expect(catchArchiveError(bytes) == .unsafeName("?"))
        // A symbolic link, as a Unix zip writes one.
        var link = base
        put32(&link, records(base)[1].central + 38, 0o120777 << 16)
        refuses(link, .unsafeName("assets/xx/evil"))
        // The writer will not make one either.
        #expect(throws: DocumentPackage.ArchiveError.unsafeName("../x")) {
            try StoredZip.write([.init(name: "../x", data: Data())])
        }
        #expect(throws: DocumentPackage.ArchiveError.unsafeName("a/b")) {
            try DocumentPackage(assets: ["a/b": Data()]).archived()
        }
    }

    @Test func duplicateNamesAreRefused() throws {
        let base = try archive([("document.json", try documentJSON()), ("assets/a.png", "1"), ("assets/b.png", "2")])
        refuses(rename(base, "assets/b.png", "assets/a.png"), .duplicateName("assets/a.png"))
        // Two names one folder on a Mac would hold as one file.
        refuses(rename(base, "assets/b.png", "assets/A.png"), .duplicateName("assets/A.png"))
    }

    @Test func sizesThatDoNotFitAreRefused() throws {
        let base = try archive([("document.json", try documentJSON()), ("assets/a.png", "abc")])
        let second = records(base)[1]
        // Longer than the file.
        var longer = base
        put32(&longer, second.central + 20, 1_000_000)
        put32(&longer, second.central + 24, 1_000_000)
        refuses(longer, .damaged("assets/a.png"))
        // So large the total is over the limit.
        var huge = base
        put32(&huge, second.central + 20, 0x7FFF_FFFF)
        put32(&huge, second.central + 24, 0x7FFF_FFFF)
        refuses(huge, .tooLarge)
        // Stored, yet the two sizes disagree.
        var unequal = base
        put32(&unequal, second.central + 20, 2)
        refuses(unequal, .damaged("assets/a.png"))
        // A local header that is somewhere else.
        var moved = base
        put32(&moved, second.central + 42, 5)
        refuses(moved, .damaged("assets/a.png"))
        // The limit on the total, made small.
        #expect(throws: DocumentPackage.ArchiveError.tooLarge) {
            try StoredZip.read(base, mostFiles: 10, mostBytes: 10)
        }
    }

    @Test func tooManyFilesAreRefused() throws {
        var entries = [StoredZip.Entry(name: "document.json", data: try Document().encoded())]
        for index in 0...DocumentPackage.archiveMostFiles {
            entries.append(.init(name: "assets/\(index)", data: Data()))
        }
        let data = try StoredZip.write(entries)
        refuses(data, .tooManyFiles)
        // Nor is one written.
        var package = DocumentPackage()
        for index in 0...DocumentPackage.archiveMostFiles { package.assets["\(index)"] = Data() }
        #expect(throws: DocumentPackage.ArchiveError.tooManyFiles) { try package.archived() }
    }

    @Test func aChangedByteIsCaughtByItsChecksum() throws {
        var data = try archive([("document.json", try documentJSON()), ("assets/a.png", "abc")])
        let second = records(data)[1]
        data[second.local + 30 + 12] ^= 0x01
        refuses(data, .checksumMismatch("assets/a.png"))
    }

    @Test func aTruncatedOrForeignFileIsNotAnArchive() throws {
        let data = try package().archived()
        for cut in [0, 3, 21, data.count / 2, data.count - 1] {
            refuses(data.prefix(cut), .notAnArchive)
        }
        refuses(Data("{\"version\": 5}".utf8), .notAnArchive)
        refuses(Data(count: 4096), .notAnArchive)
        // Cut before the directory, with an end record that points past it.
        var short = data
        put32(&short, end(short) + 16, data.count)
        refuses(short, .notAnArchive)
        // A slice whose bytes do not start at zero reads the same.
        let padded = Data([0, 0, 0]) + data
        #expect(try DocumentPackage(archive: padded[3...]).assets == package().assets)
    }

    /// A zip bomb without compression: `count` local headers back to back, then one blob,
    /// each entry's bytes running from after its own header to the blob's end, every CRC
    /// right. Read naively it decodes to about `count` times the blob.
    private func overlapping(count: Int, blob: Int) -> Data {
        func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
        func le32(_ value: Int) -> [UInt8] { le16(value & 0xFFFF) + le16(value >> 16 & 0xFFFF) }
        let names = ["document.json"] + (0..<count).map { "assets/\($0)" }
        var locals: [Int] = []
        var body: [UInt8] = []
        for name in names {
            locals.append(body.count)
            body += le32(0x0403_4B50) + le16(20) + le16(0x800) + le16(0) + le16(0) + le16(0x21)
                + le32(0) + le32(0) + le32(0) + le16(name.utf8.count) + le16(0) + Array(name.utf8)
        }
        body += [UInt8](repeating: 0x41, count: blob)
        let centralStart = body.count
        var central: [UInt8] = []
        for (index, name) in names.enumerated() {
            let start = locals[index] + 30 + name.utf8.count
            let length = centralStart - start
            let crc = Int(StoredZip.crc32(Data(body[start..<centralStart])))
            central += le32(0x0201_4B50) + le16(0x0314) + le16(20) + le16(0x800) + le16(0) + le16(0) + le16(0x21)
                + le32(crc) + le32(length) + le32(length) + le16(name.utf8.count) + le16(0) + le16(0) + le16(0) + le16(0)
                + le32(0o100644 << 16) + le32(locals[index]) + Array(name.utf8)
        }
        return Data(body + central + le32(0x0605_4B50) + le16(0) + le16(0) + le16(names.count) + le16(names.count)
            + le32(central.count) + le32(centralStart) + le16(0))
    }

    @Test func filesWhoseBytesOverlapAreRefused() throws {
        // 300 entries over one 20 KB blob: a 50 KB file that would read as about 6 MB.
        let bomb = overlapping(count: 300, blob: 20_000)
        #expect(bomb.count < 60_000)
        #expect(throws: DocumentPackage.ArchiveError.damaged("assets/0")) {
            try StoredZip.read(bomb, mostFiles: 4001, mostBytes: 1 << 30)
        }
    }

    @Test func theTotalIsCheckedBeforeAnythingIsCopiedAndTheLimitIsTheCallers() throws {
        let package = package()
        let data = try package.archived()
        let total = package.assets.values.reduce(0) { $0 + $1.count } + package.extensions.values.flatMap(\.values).reduce(0) { $0 + $1.count }
        // Under the caller's limit it reads; with less than its files come to (the document
        // counts too), it is refused.
        #expect(try DocumentPackage(archive: data, mostBytes: 1 << 20).assets == package.assets)
        #expect(throws: DocumentPackage.ArchiveError.tooLarge) { try DocumentPackage(archive: data, mostBytes: total) }
        // The bomb's declared sizes add up past a phone's limit before any byte is read.
        let bomb = overlapping(count: 300, blob: 20_000)
        #expect(throws: DocumentPackage.ArchiveError.tooLarge) { try StoredZip.read(bomb, mostFiles: 4001, mostBytes: 1_000_000) }
        // A caller cannot raise the ceiling.
        #expect(DocumentPackage.mostArchiveFileSize(holding: 100) < DocumentPackage.mostArchiveFileSize())
    }

    /// A package may hold two assets whose names differ only in their capitals (made on a
    /// case-sensitive volume). Reading would refuse them as one name twice, so writing says
    /// which two, while the person can still rename one.
    @Test func namesThatDifferOnlyInCapitalsAreNamedWhenWriting() throws {
        var package = DocumentPackage()
        package.assets["Photo.png"] = Data([1])
        package.assets["photo.png"] = Data([2])
        #expect(throws: DocumentPackage.ArchiveError.namesDifferOnlyByCase("assets/Photo.png", "assets/photo.png")) {
            try package.archived()
        }
        #expect(DocumentPackage.ArchiveError.namesDifferOnlyByCase("a", "A").recoverySuggestion?.contains("Rename") == true)
    }

    @Test func crcMatchesTheStandard() {
        #expect(StoredZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(StoredZip.crc32(Data()) == 0)
    }
}
