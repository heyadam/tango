#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// A document as it is stored on disk: a `.tango` package directory holding
/// `document.json`, an `assets` folder, and under `extensions` a copy of each extension
/// the document uses. The copies are for whoever opens the document without them: they
/// are offered for installing, and nothing is ever run from here.
public struct DocumentPackage: Sendable {
    public static let documentFileName = "document.json"
    public static let assetsDirectoryName = "assets"
    public static let fileExtension = "tango"
    public static let extensionsDirectoryName = "extensions"

    public var document: Document
    /// Imported files (images), keyed by file name.
    public var assets: [String: Data]
    /// The files of each extension the document carries a copy of, by extension id and
    /// then by path. Kept as they were read: a copy that cannot be made sense of is still
    /// written back unchanged.
    public var extensions: [String: [String: Data]]

    public init(document: Document = Document(), assets: [String: Data] = [:], extensions: [String: [String: Data]] = [:]) {
        self.document = document
        self.assets = assets
        self.extensions = extensions
    }

    /// The carried copies that are whole extensions, in order of id.
    public var carried: [PaperExtension] {
        extensions.keys.sorted().compactMap { id in
            guard let package = try? PaperExtension(files: extensions[id] ?? [:]), package.id == id else { return nil }
            return package
        }
    }

    public enum PackageError: Error, LocalizedError {
        case missingDocument

        public var errorDescription: String? {
            switch self {
            case .missingDocument: "This tango file is damaged: the prototype inside it is missing."
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case .missingDocument: "Open a copy saved earlier, or the original if this one was copied or synced."
            }
        }
    }

}

#if !os(WASI)
/// Reading and writing a package as files: what has a file system and `FileWrapper`.
extension DocumentPackage {
    public init(fileWrapper: FileWrapper) throws {
        guard fileWrapper.isDirectory, let files = fileWrapper.fileWrappers,
              let json = files[DocumentPackage.documentFileName], json.isRegularFile,
              let data = json.regularFileContents
        else { throw PackageError.missingDocument }
        document = try Document.decode(from: data)
        assets = [:]
        if let directory = files[DocumentPackage.assetsDirectoryName], directory.isDirectory,
           let folder = directory.fileWrappers {
            for (name, wrapper) in folder where wrapper.isRegularFile {
                if let contents = wrapper.regularFileContents { assets[name] = contents }
            }
        }
        extensions = [:]
        guard let directory = files[DocumentPackage.extensionsDirectoryName], directory.isDirectory else { return }
        for (id, wrapper) in directory.fileWrappers ?? [:]
        where wrapper.isDirectory && !wrapper.isSymbolicLink && ExtensionManifest.isExtensionID(id) {
            var found: [String: Data] = [:]
            var total = 0
            var oversized = false
            func read(_ folder: FileWrapper, prefix: String) {
                for (name, child) in folder.fileWrappers ?? [:] where !name.hasPrefix(".") {
                    guard !oversized else { return }
                    if child.isSymbolicLink { continue }
                    if child.isDirectory {
                        read(child, prefix: prefix + name + "/")
                    } else if child.isRegularFile {
                        guard found.count < PaperExtension.mostFiles else {
                            oversized = true
                            return
                        }
                        let remaining = PaperExtension.largestSize - total
                        // Check file size metadata before calling `regularFileContents` so
                        // an oversized extension file is rejected without loading it into RAM.
                        if let reported = (child.fileAttributes[FileAttributeKey.size.rawValue] as? NSNumber)?.intValue,
                           reported > remaining {
                            oversized = true
                            return
                        }
                        guard let contents = child.regularFileContents else { continue }
                        guard contents.count <= remaining else {
                            oversized = true
                            return
                        }
                        total += contents.count
                        found[prefix + name] = contents
                    }
                }
            }
            read(wrapper, prefix: "")
            if !oversized, !found.isEmpty { extensions[id] = found }
        }
    }

    public func fileWrapper() throws -> FileWrapper {
        let assetWrappers = assets.mapValues { FileWrapper(regularFileWithContents: $0) }
        var entries = [
            DocumentPackage.documentFileName: FileWrapper(regularFileWithContents: try document.encoded()),
            DocumentPackage.assetsDirectoryName: FileWrapper(directoryWithFileWrappers: assetWrappers),
        ]
        if !extensions.isEmpty {
            /// A folder from paths: `a/b.js` becomes a file `b.js` in a folder `a`.
            func folder(_ files: [String: Data]) -> FileWrapper {
                var here: [String: FileWrapper] = [:]
                var deeper: [String: [String: Data]] = [:]
                for (path, data) in files {
                    if let slash = path.firstIndex(of: "/") {
                        deeper[String(path[..<slash]), default: [:]][String(path[path.index(after: slash)...])] = data
                    } else {
                        here[path] = FileWrapper(regularFileWithContents: data)
                    }
                }
                for (name, inside) in deeper { here[name] = folder(inside) }
                return FileWrapper(directoryWithFileWrappers: here)
            }
            entries[DocumentPackage.extensionsDirectoryName] = FileWrapper(directoryWithFileWrappers: extensions.mapValues(folder))
        }
        return FileWrapper(directoryWithFileWrappers: entries)
    }

    public init(contentsOf url: URL) throws {
        // Avoid `.immediate` so extension file sizes can be verified before reading contents into RAM.
        try self.init(fileWrapper: FileWrapper(url: url, options: []))
    }

    public func write(to url: URL) throws {
        try fileWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
    }
}
#endif
