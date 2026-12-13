import CryptoKit
import Foundation
import ImageIO

extension AssistantToolbox {
    /// Only the local exporter chooses paths. The tool receives a leaf name and
    /// a content digest. Never enumerate the inbox or follow a link to a file.
    static var sceneInbox: URL {
        URL.applicationSupportDirectory.appending(path: "Tango/Scene Imports", directoryHint: .isDirectory)
    }

    nonisolated static func stagedData(_ digest: String, remaining: Int, folder: URL) throws -> Data {
        guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw Problem("Use a SHA-256 digest from scene-import.py.")
        }
        let url = folder.appendingPathComponent(digest)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Problem("Stage the file with scene-import.py on this Mac first.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0, info.st_size <= remaining,
              let data = try handle.read(upToCount: remaining+1), data.count == info.st_size,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw Problem("Invalid or changed export. Check the digest and size limit.")
        }
        return data
    }

    /// Geometry is only a flat object list, parsed again by set_scene. A staged
    /// file cannot invoke operations, run scripts, remove objects or edit by id.
    func geometry(_ raw: Any) throws -> [[String: Any]] {
        guard let digest = raw as? String else { throw Problem("Use the staged geometry digest.") }
        let data = try preparation?.geometry[digest]?.get() ?? Self.stagedData(digest, remaining: 1024 * 1024, folder: sceneImportFolder)
        guard let objects = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              (1...Self.mostSceneObjects).contains(objects.count), objects.allSatisfy({ $0["id"] == nil }) else {
            throw Problem("Stage a JSON list of up to 512 named objects without ids, at most 1 MiB.")
        }
        return objects
    }

    func importSceneFiles(_ raw: Any) throws {
        guard let files = raw as? [String: String] else { throw Problem("imports maps names to digests.") }
        let loaded = try preparation?.imports[files]?.get() ?? Self.loadSceneFiles(files, folder: sceneImportFolder)
        var assets = store.assets
        for (name, data) in loaded.sorted(by: { $0.key < $1.key }) {
            if let old = assets.keys.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }),
               old != name || assets[old] != data { throw Problem("Asset name \(name) is taken. Use a different file name.") }
            assets[name] = data
        }
        store.assets = assets
    }

    nonisolated static func loadSceneFiles(_ files: [String: String], folder: URL) throws -> [String: Data] {
        guard (1...32).contains(files.count) else {
            throw Problem("imports takes 1–32 file names mapped to exporter digests.")
        }
        var remaining = 32 * 1024 * 1024
        var assets = [String: Data]()
        for (name, digest) in files.sorted(by: { $0.key < $1.key }) {
            let ext = (name as NSString).pathExtension.lowercased()
            guard name.utf8.count <= 160, !name.hasPrefix("."), !name.contains(where: { "/\\:".contains($0) || $0.isNewline }),
                  !name.utf8.contains(0), ["obj","jpg","jpeg","png"].contains(ext) else {
                throw Problem("Use the exporter’s file name and SHA-256 for an OBJ, PNG or JPEG.")
            }
            let data = try stagedData(digest, remaining: remaining, folder: folder)
            remaining -= data.count
            if ext == "obj" {
                // Only standalone geometry. Model I/O must never be given a material
                // library or other external reference from an agent.
                guard Self.standaloneOBJ(data) else { throw Problem("Export mesh geometry without OBJ material libraries.") }
            } else {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetType(source) as String? == (ext == "png" ? "public.png" : "public.jpeg"),
                      let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let w = size[kCGImagePropertyPixelWidth] as? Int, let h = size[kCGImagePropertyPixelHeight] as? Int,
                      (1...8192).contains(w), (1...8192).contains(h) else { throw Problem("Invalid or oversized scene image \(name).") }
            }
            assets[name] = data
        }
        return assets
    }

    nonisolated private static func standaloneOBJ(_ data: Data) -> Bool {
        // Skip long coordinate rows with memchr. Splitting a multi-megabyte mesh
        // into Swift Characters would stall the main actor during import.
        data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress, memchr(start, 0, buffer.count) == nil,
                  memchr(start, 13, buffer.count) == nil else { return false }
            var face = false, vertex = false
            var row = start
            let end = start + buffer.count
            while row < end {
                let newline = memchr(row, 10, end - row).map { UnsafeRawPointer($0) } ?? end
                let line = UnsafeRawBufferPointer(start: row, count: newline - row)
                row = newline == end ? end : newline + 1
                var i = 0
                while i < line.count, line[i] == 32 || line[i] == 9 { i += 1 }
                guard i < line.count, line[i] != 35 else { continue } // comment
                let first = line[i]
                i += 1
                switch first {
                case UInt8(ascii: "f"): face = true // f
                case UInt8(ascii: "v"): // v, vn, vt
                    if i < line.count, line[i] == UInt8(ascii: "n") || line[i] == UInt8(ascii: "t") { i += 1 }
                    else { vertex = true }
                case UInt8(ascii: "o"), UInt8(ascii: "s"), UInt8(ascii: "g"): break
                default: return false
                }
                guard i < line.count, line[i] == 32 || line[i] == 9 else { return false }
            }
            return face && vertex
        }
    }
}
