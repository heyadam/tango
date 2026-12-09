import Foundation

/// Packs files into a USDZ: a zip that stores, never compresses, with the first file the
/// USD layer and every file's bytes starting on a 64-byte boundary, as the format asks, so
/// a reader can map them in place. Poly Haven gives a model as a USD layer with pictures
/// beside it; a document's assets are single files, so they travel packed as one.
public nonisolated enum USDZPacker {
    public struct Entry: Sendable {
        public var path: String
        public var data: Data

        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    /// The archive, or nil when a path could leave the archive or the whole is too large
    /// for a zip without its 64-bit extension (4 GB).
    public static func pack(_ entries: [Entry]) -> Data? {
        guard !entries.isEmpty, let count = UInt16(exactly: entries.count) else { return nil }
        let limit = UInt64(UInt32.max)
        var largestArchive: UInt64 = 22 // End of central directory.
        for entry in entries {
            guard isSafe(entry.path), let size = UInt32(exactly: entry.data.count) else { return nil }
            // The name appears in both headers. The local extra field adds at most 63 bytes of padding.
            let headers = 30 + 4 + 63 + 46 + 2 * entry.path.utf8.count
            largestArchive += UInt64(size) + UInt64(headers)
            guard largestArchive < limit else { return nil }
        }
        var archive = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            guard let size = UInt32(exactly: entry.data.count),
                  let offset = UInt32(exactly: archive.count) else { return nil }
            let crc = crc32(entry.data)
            // The local header is 30 bytes and the name; padding in an extra field brings
            // the file's bytes to a multiple of 64.
            let before = archive.count + 30 + name.count + 4
            let padding = (64 - before % 64) % 64
            archive.append(le32: 0x0403_4B50)
            archive.append(le16: 20) // version needed
            archive.append(le16: 0) // flags
            archive.append(le16: 0) // stored
            archive.append(le16: 0) // time
            archive.append(le16: 0x21) // date: 1980-01-01
            archive.append(le32: crc)
            archive.append(le32: size)
            archive.append(le32: size)
            archive.append(le16: UInt16(name.count))
            archive.append(le16: UInt16(4 + padding))
            archive.append(name)
            archive.append(le16: 0x1986) // an extra field of padding, as Pixar's tools write
            archive.append(le16: UInt16(padding))
            archive.append(Data(count: padding))
            archive.append(entry.data)

            central.append(le32: 0x0201_4B50)
            central.append(le16: 20) // made by
            central.append(le16: 20)
            central.append(le16: 0)
            central.append(le16: 0)
            central.append(le16: 0)
            central.append(le16: 0x21)
            central.append(le32: crc)
            central.append(le32: size)
            central.append(le32: size)
            central.append(le16: UInt16(name.count))
            central.append(le16: 0) // extra
            central.append(le16: 0) // comment
            central.append(le16: 0) // disk
            central.append(le16: 0) // internal attributes
            central.append(le32: 0) // external attributes
            central.append(le32: offset)
            central.append(name)
        }
        guard let centralOffset = UInt32(exactly: archive.count),
              let centralSize = UInt32(exactly: central.count) else { return nil }
        archive.append(central)
        archive.append(le32: 0x0605_4B50)
        archive.append(le16: 0)
        archive.append(le16: 0)
        archive.append(le16: count)
        archive.append(le16: count)
        archive.append(le32: centralSize)
        archive.append(le32: centralOffset)
        archive.append(le16: 0)
        return archive
    }

    /// A relative path that stays inside the archive.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count < 1024, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private nonisolated static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { bytes in
            for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private nonisolated extension Data {
    mutating func append(le16 value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func append(le32 value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
