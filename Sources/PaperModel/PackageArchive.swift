#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// A document as one file, for sharing: a `.tangoz` is a zip of the `.tango` package
/// (`document.json`, `assets/<name>`, `extensions/<id>/<path>`), its entries stored, not
/// compressed, so any unzip tool reads it and reading it needs no inflate. A package is a
/// folder, which does not travel well as a download or over AirDrop; this does.
///
/// The file is untrusted: it comes from another person. Reading it refuses
/// anything but a plain stored zip (compressed, encrypted or zip64 entries), names that
/// could leave a folder, the same name twice, sizes that do not fit the file, more files
/// than the link takes (`mostFiles`), files whose bytes overlap, and more bytes than the
/// caller allows (`mostBytes`: at most the ceiling, `archiveMostBytes`),
/// added up from the directory before anything is copied; it checks every entry's CRC-32.
/// The document is decoded as a package's is.
extension DocumentPackage {
    public static let archiveFileExtension = "tangoz"
    /// The most files an archive's prototype holds besides its document, as the link's
    /// `Update.mostFiles`.
    public static let archiveMostFiles = 4000
    /// The most an archive's files may come to, as the link's `LinkInbox.mostBytes`: the
    /// ceiling. A reader may pass less (`init(archive:mostBytes:)`).
    public static let archiveMostBytes = 1 << 30

    /// The largest a `.tangoz` file holding at most `mostBytes` of files can be: the files,
    /// plus room for the zip's headers.
    public static func mostArchiveFileSize(holding mostBytes: Int = archiveMostBytes) -> Int {
        mostBytes + (archiveMostFiles + 1) * 2200
    }

    public enum ArchiveError: Error, Equatable, LocalizedError {
        /// Not a zip, or one cut short.
        case notAnArchive
        /// An entry is compressed (deflated, say): only stored entries are read.
        case compressed(String)
        case encrypted(String)
        /// The zip uses its 64-bit extension, which nothing this size needs.
        case zip64
        /// A name that could leave the folder it is written to, or that no file could have.
        case unsafeName(String)
        case duplicateName(String)
        /// Two of a package's own files have names that differ only in their capitals, which
        /// one folder on a Mac holds as one file: said when writing, so the person can rename one.
        case namesDifferOnlyByCase(String, String)
        /// An entry's bytes are not where, or not as long as, the zip says.
        case damaged(String)
        /// An entry's bytes are not what its checksum says.
        case checksumMismatch(String)
        case tooManyFiles
        case tooLarge

        public var errorDescription: String? {
            switch self {
            case .notAnArchive: "This file is not a tango prototype, or it was cut short."
            case let .compressed(name): "This prototype was compressed by another app (“\(name)”), so tango cannot read it."
            case let .encrypted(name): "This prototype is encrypted (“\(name)”)."
            case .zip64: "This prototype uses a zip format tango does not read."
            case let .unsafeName(name): "This prototype holds a file with a name tango will not open (“\(name)”)."
            case let .duplicateName(name): "This prototype holds “\(name)” twice."
            case let .namesDifferOnlyByCase(one, other): "This prototype has two files whose names differ only in their capitals: “\(one)” and “\(other)”."
            case let .damaged(name): "This prototype is damaged (“\(name)”)."
            case let .checksumMismatch(name): "This prototype is damaged: “\(name)” is not what it should be."
            case .tooManyFiles: "This prototype holds more than \(DocumentPackage.archiveMostFiles) files."
            case .tooLarge: "This prototype is too large for tango to open here."
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case .compressed: "Share it again from tango, which writes prototypes it can open."
            case .namesDifferOnlyByCase: "Rename one of them, then share again."
            default: "Ask for the prototype again, or download it again."
            }
        }
    }

    /// The package as one stored zip: the document first, then its assets and extensions
    /// in order of name, so the same package is the same bytes.
    public func archived() throws -> Data {
        var entries = [StoredZip.Entry(name: DocumentPackage.documentFileName, data: try document.encoded())]
        for name in assets.keys.sorted() {
            // An asset is a plain file name: one with a folder in it would not read back.
            guard !name.contains("/") else { throw ArchiveError.unsafeName(name) }
            entries.append(.init(name: DocumentPackage.assetsDirectoryName + "/" + name, data: assets[name]!))
        }
        for id in extensions.keys.sorted() {
            let files = extensions[id]!
            for path in files.keys.sorted() {
                entries.append(.init(name: DocumentPackage.extensionsDirectoryName + "/" + id + "/" + path, data: files[path]!))
            }
        }
        guard entries.count - 1 <= DocumentPackage.archiveMostFiles else { throw ArchiveError.tooManyFiles }
        guard entries.reduce(0, { $0 + $1.data.count }) <= DocumentPackage.archiveMostBytes else { throw ArchiveError.tooLarge }
        // Reading refuses two names that differ only in their capitals. Say which here, where
        // the person can still rename one.
        var seen: [String: String] = [:]
        for entry in entries {
            if let other = seen.updateValue(entry.name, forKey: entry.name.lowercased()) {
                throw ArchiveError.namesDifferOnlyByCase(other, entry.name)
            }
        }
        return try StoredZip.write(entries)
    }

    /// Reads a package from a `.tangoz`'s bytes. Entries other than the document, plain
    /// asset names and extension files are passed over (`__MACOSX/`, folders); an
    /// extension copy that is not whole or too large is left out, as from a package.
    /// `mostBytes` is the most its files may come to; never more than `archiveMostBytes`.
    public init(archive: Data, mostBytes: Int = DocumentPackage.archiveMostBytes) throws {
        let entries = try StoredZip.read(
            archive, mostFiles: DocumentPackage.archiveMostFiles + 1, mostBytes: min(mostBytes, DocumentPackage.archiveMostBytes)
        )
        var documentData: Data?
        var assets: [String: Data] = [:]
        var extensions: [String: [String: Data]] = [:]
        for entry in entries {
            let parts = entry.name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts == [DocumentPackage.documentFileName] {
                documentData = entry.data
            } else if parts.count == 2, parts[0] == DocumentPackage.assetsDirectoryName {
                assets[parts[1]] = entry.data
            } else if parts.count >= 3, parts[0] == DocumentPackage.extensionsDirectoryName,
                      ExtensionManifest.isExtensionID(parts[1]), !parts.dropFirst(2).contains(where: { $0.hasPrefix(".") }) {
                extensions[parts[1], default: [:]][parts.dropFirst(2).joined(separator: "/")] = entry.data
            }
        }
        guard let documentData else { throw PackageError.missingDocument }
        self.init(
            document: try Document.decode(from: documentData),
            assets: assets,
            extensions: extensions.filter { _, files in
                files.count <= PaperExtension.mostFiles && files.values.reduce(0, { $0 + $1.count }) <= PaperExtension.largestSize
            }
        )
    }

    /// Whether these bytes start as a zip does, which a `.tangoz` is.
    public static func looksLikeArchive(_ data: Data) -> Bool {
        data.count >= 4 && data.prefix(4).elementsEqual([0x50, 0x4B, 0x03, 0x04])
    }
}

#if !os(WASI)
extension DocumentPackage {
    /// Reads a `.tangoz` file, refusing one larger than an archive may be before reading it.
    public init(archiveContentsOf url: URL, mostBytes: Int = DocumentPackage.archiveMostBytes) throws {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let limit = DocumentPackage.mostArchiveFileSize(holding: min(mostBytes, DocumentPackage.archiveMostBytes))
        guard size <= limit else { throw ArchiveError.tooLarge }
        // Mapped, not read; and counted, for a file whose size could not be asked.
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= limit else { throw ArchiveError.tooLarge }
        try self.init(archive: data, mostBytes: mostBytes)
    }

    /// Writes the package as a `.tangoz` file.
    public func writeArchive(to url: URL) throws {
        try archived().write(to: url, options: .atomic)
    }
}
#endif

/// A zip whose entries are stored, never compressed: written, and read defensively.
enum StoredZip {
    struct Entry: Equatable {
        var name: String
        var data: Data
    }

    typealias Problem = DocumentPackage.ArchiveError

    /// A relative path of plain names that stays inside the folder it is written to: no
    /// `..`, `.` or empty part, no leading `/`, no backslash, no control character or NUL,
    /// each part a name a file can have.
    static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 1024, !name.hasPrefix("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255
        }
    }

    // MARK: Writing

    static func write(_ entries: [Entry]) throws -> Data {
        guard entries.count < Int(UInt16.max) else { throw Problem.tooManyFiles }
        var seen = Set<String>()
        var archive = Data()
        var central = Data()
        for entry in entries {
            // A folder is its name with a `/` after it, and holds nothing.
            let isFolder = entry.name.hasSuffix("/") && entry.data.isEmpty
            guard isSafe(isFolder ? String(entry.name.dropLast()) : entry.name) else { throw Problem.unsafeName(entry.name) }
            guard seen.insert(entry.name.lowercased()).inserted else { throw Problem.duplicateName(entry.name) }
            let name = Data(entry.name.utf8)
            guard let size = UInt32(exactly: entry.data.count), size < UInt32.max,
                  let offset = UInt32(exactly: archive.count), offset < UInt32.max else { throw Problem.tooLarge }
            let crc = crc32(entry.data)
            archive.appendLE32(0x0403_4B50)
            archive.appendLE16(20) // version needed: 2.0
            archive.appendLE16(0x0800) // names are UTF-8
            archive.appendLE16(0) // stored
            archive.appendLE16(0) // time
            archive.appendLE16(0x21) // date: 1980-01-01, so the same package is the same bytes
            archive.appendLE32(crc)
            archive.appendLE32(size)
            archive.appendLE32(size)
            archive.appendLE16(UInt16(name.count))
            archive.appendLE16(0) // extra
            archive.append(name)
            archive.append(entry.data)

            central.appendLE32(0x0201_4B50)
            central.appendLE16(0x0314) // made by: Unix, 2.0, so the mode below is read
            central.appendLE16(20)
            central.appendLE16(0x0800)
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE16(0x21)
            central.appendLE32(crc)
            central.appendLE32(size)
            central.appendLE32(size)
            central.appendLE16(UInt16(name.count))
            central.appendLE16(0) // extra
            central.appendLE16(0) // comment
            central.appendLE16(0) // disk
            central.appendLE16(0) // internal attributes
            central.appendLE32(0o100644 << 16) // a regular file, rw-r--r--
            central.appendLE32(offset)
            central.append(name)
        }
        guard let centralOffset = UInt32(exactly: archive.count), centralOffset < UInt32.max,
              let centralSize = UInt32(exactly: central.count) else { throw Problem.tooLarge }
        archive.append(central)
        archive.appendLE32(0x0605_4B50)
        archive.appendLE16(0)
        archive.appendLE16(0)
        archive.appendLE16(UInt16(entries.count))
        archive.appendLE16(UInt16(entries.count))
        archive.appendLE32(centralSize)
        archive.appendLE32(centralOffset)
        archive.appendLE16(0)
        return archive
    }

    // MARK: Reading

    /// Bytes read little-endian at offsets from the start, never past the end.
    private struct Reader {
        let data: Data

        func has(_ offset: Int, _ count: Int) -> Bool {
            offset >= 0 && count >= 0 && offset <= data.count && count <= data.count - offset
        }

        func u16(_ offset: Int) -> UInt16? {
            guard has(offset, 2) else { return nil }
            let at = data.startIndex + offset
            return UInt16(data[at]) | UInt16(data[at + 1]) << 8
        }

        func u32(_ offset: Int) -> UInt32? {
            guard has(offset, 4) else { return nil }
            let at = data.startIndex + offset
            return UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
        }

        func bytes(_ offset: Int, _ count: Int) -> Data? {
            guard has(offset, count) else { return nil }
            return Data(data[(data.startIndex + offset)..<(data.startIndex + offset + count)])
        }
    }

    /// The entries of a stored zip, in the order its central directory lists them, without
    /// folders (names ending `/`). Throws on anything but a plain, whole, stored zip.
    static func read(_ data: Data, mostFiles: Int, mostBytes: Int) throws -> [Entry] {
        let reader = Reader(data: data)
        // The end of the central directory: the last 22 bytes, or before a comment.
        let endSize = 22
        guard data.count >= endSize else { throw Problem.notAnArchive }
        var end: Int?
        var at = data.count - endSize
        let earliest = max(0, data.count - endSize - Int(UInt16.max))
        while at >= earliest {
            if reader.u32(at) == 0x0605_4B50, let comment = reader.u16(at + 20), at + endSize + Int(comment) == data.count {
                end = at
                break
            }
            at -= 1
        }
        guard let end else { throw Problem.notAnArchive }
        // A zip64 locator sits just before the end record.
        if end >= 20, reader.u32(end - 20) == 0x0706_4B50 { throw Problem.zip64 }
        guard let disk = reader.u16(end + 4), let centralDisk = reader.u16(end + 6),
              let here = reader.u16(end + 8), let total = reader.u16(end + 10),
              let centralSize = reader.u32(end + 12), let centralOffset = reader.u32(end + 16)
        else { throw Problem.notAnArchive }
        if total == UInt16.max || here == UInt16.max || centralSize == UInt32.max || centralOffset == UInt32.max {
            throw Problem.zip64
        }
        guard disk == 0, centralDisk == 0, here == total else { throw Problem.notAnArchive }
        // Directories are entries too, so allow some beyond the files.
        guard Int(total) <= mostFiles * 2 else { throw Problem.tooManyFiles }
        // `Int(exactly:)` and no sums that could overflow: where `Int` has 32 bits
        // (WebAssembly) a field near 4 GB would otherwise stop the program.
        guard let centralStart = Int(exactly: centralOffset), let centralLength = Int(exactly: centralSize),
              centralStart <= end, centralLength <= end - centralStart
        else { throw Problem.notAnArchive }

        // First the directory alone: every name, size and place, and the total, before a
        // byte of any file is read or copied.
        struct Record {
            var name: String
            var nameData: Data
            var crc: UInt32
            var length: Int
            var local: Int
            /// Where the file's bytes start, once its local header is read.
            var start = 0
        }
        var records: [Record] = []
        var seen = Set<String>()
        var bytes = 0
        var cursor = centralStart
        for _ in 0..<Int(total) {
            guard reader.u32(cursor) == 0x0201_4B50,
                  let madeBy = reader.u16(cursor + 4), let flags = reader.u16(cursor + 8),
                  let method = reader.u16(cursor + 10), let crc = reader.u32(cursor + 16),
                  let packedSize = reader.u32(cursor + 20), let size = reader.u32(cursor + 24),
                  let nameLength = reader.u16(cursor + 28), let extraLength = reader.u16(cursor + 30),
                  let commentLength = reader.u16(cursor + 32), let startDisk = reader.u16(cursor + 34),
                  let external = reader.u32(cursor + 38), let offset = reader.u32(cursor + 42),
                  let nameData = reader.bytes(cursor + 46, Int(nameLength))
            else { throw Problem.notAnArchive }
            let next = cursor + 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
            guard next <= centralStart + centralLength else { throw Problem.notAnArchive }
            cursor = next

            guard let name = String(data: nameData, encoding: .utf8) else { throw Problem.unsafeName("?") }
            if packedSize == UInt32.max || size == UInt32.max || offset == UInt32.max || startDisk == UInt16.max {
                throw Problem.zip64
            }
            if flags & 0x0001 != 0 || flags & 0x0040 != 0 { throw Problem.encrypted(name) }
            guard method == 0 else { throw Problem.compressed(name) }
            guard packedSize == size else { throw Problem.damaged(name) }
            let isFolder = name.hasSuffix("/")
            guard isSafe(isFolder ? String(name.dropLast()) : name) else { throw Problem.unsafeName(name) }
            // A link written by a Unix zip: its bytes are a path, never a file's.
            if madeBy >> 8 == 3, (external >> 16) & 0o170000 == 0o120000 { throw Problem.unsafeName(name) }
            guard startDisk == 0 else { throw Problem.notAnArchive }
            // The same name twice, or two that one folder on a Mac would hold as one.
            guard seen.insert(name.lowercased()).inserted else { throw Problem.duplicateName(name) }
            if isFolder {
                guard size == 0 else { throw Problem.damaged(name) }
                continue
            }
            guard records.count < mostFiles else { throw Problem.tooManyFiles }
            // The sizes the directory declares, added up: what reading would copy.
            guard let length = Int(exactly: size), length <= mostBytes - bytes else { throw Problem.tooLarge }
            bytes += length
            guard let local = Int(exactly: offset) else { throw Problem.damaged(name) }
            records.append(Record(name: name, nameData: nameData, crc: crc, length: length, local: local))
        }

        // Each local header says the same, and its bytes follow it, before the directory.
        for index in records.indices {
            let record = records[index], local = record.local
            guard reader.u32(local) == 0x0403_4B50, let localMethod = reader.u16(local + 8),
                  let localFlags = reader.u16(local + 6),
                  let localNameLength = reader.u16(local + 26), let localExtra = reader.u16(local + 28),
                  reader.bytes(local + 30, Int(localNameLength)) == record.nameData
            else { throw Problem.damaged(record.name) }
            if localFlags & 0x0001 != 0 { throw Problem.encrypted(record.name) }
            guard localMethod == 0 else { throw Problem.compressed(record.name) }
            let start = local + 30 + Int(localNameLength) + Int(localExtra)
            guard start <= centralStart, record.length <= centralStart - start else { throw Problem.damaged(record.name) }
            records[index].start = start
        }

        // No two files share a byte: each local header starts at or after the end of the
        // file before it. Entries that overlap would let a small file read as many times its
        // size (each running from its own header to one shared blob's end).
        var free = 0
        for record in records.sorted(by: { $0.local < $1.local }) {
            guard record.local >= free else { throw Problem.damaged(record.name) }
            free = record.start + record.length
        }

        // Only now are bytes read: each file checked against its CRC where it lies, then
        // copied once.
        var entries: [Entry] = []
        entries.reserveCapacity(records.count)
        for record in records {
            let range = (data.startIndex + record.start)..<(data.startIndex + record.start + record.length)
            guard crc32(data[range]) == record.crc else { throw Problem.checksumMismatch(record.name) }
            entries.append(Entry(name: record.name, data: Data(data[range])))
        }
        return entries
    }

    // MARK: CRC-32

    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { bytes in
                for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendLE32(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
