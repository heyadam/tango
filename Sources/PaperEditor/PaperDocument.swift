import PaperModel
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

extension UTType {
    /// A tango prototype: a package directory with `document.json` and assets.
    public nonisolated static let tango = UTType(exportedAs: "com.tango.document", conformingTo: .package)
    /// A shared prototype as one file: a stored zip of the package (`DocumentPackage(archive:)`).
    public nonisolated static let tangoPrototype = UTType(exportedAs: "com.tango.prototype", conformingTo: .data)
}

/// Bridges a `DocumentStore` to SwiftUI's document system.
public nonisolated final class PaperDocument: ReferenceFileDocument {
    /// A shared `.tangoz` opens too, and only as a `.tango` is it saved (`writes(as:)`). Its
    /// window gives way to an untitled copy at once (`opensSharedPrototypeAsCopy`), so what
    /// follows is the guard under that, for a window that stayed.
    /// AppKit does not treat it as an import: it autosaves an edited one in place, and ⌘S
    /// saves it there, asking for the `.tangoz` type, which would put a package folder where
    /// the file was. Those writes are refused, so the `.tangoz` stays as it came and the
    /// person is told to use Save As, which asks for a `.tango` and writes one.
    public static let readableContentTypes: [UTType] = [.tango, .tangoPrototype]
    public static let writableContentTypes: [UTType] = [.tango]

    /// The latest contents, readable from any thread: SwiftUI takes save snapshots off the
    /// main thread.
    private let latest: Mutex<DocumentPackage>
    /// Created on first use, on the main actor.
    @MainActor public private(set) lazy var store: DocumentStore = {
        let package = latest.withLock { $0 }
        // What the document carries tells the registry about extensions that are not
        // installed here; it must be known before the store first settles the document.
        let store = DocumentStore(package: package, registry: ExtensionStore.shared.registry(carrying: package.carried))
        store.onPackageChange = { [weak self] package in
            self?.latest.withLock { $0 = package }
        }
        // Fonts and icons fetched from the web travel in the document.
        store.keepsWebAssets = true
        return store
    }()

    /// Captures the next `PaperDocument` decoded on load (used by MCP `new_document` to
    /// register the newly opened store synchronously before SwiftUI's `onAppear` runs).
    private static let captureSlot = Mutex<(active: Bool, document: PaperDocument?)>((false, nil))

    static func beginCaptureLoaded() {
        captureSlot.withLock { $0 = (true, nil) }
    }

    @discardableResult
    static func endCaptureLoaded() -> PaperDocument? {
        captureSlot.withLock { slot in
            let found = slot.document
            slot = (false, nil)
            return found
        }
    }

    public init(package: DocumentPackage = DocumentPackage()) {
        latest = Mutex(package)
    }

    public init(configuration: ReadConfiguration) throws {
        latest = Mutex(try Self.package(from: configuration.file, contentType: configuration.contentType))
        Self.captureSlot.withLock { slot in
            if slot.active {
                slot = (false, self)
            }
        }
    }

    /// What a file holds: a package folder, or a shared prototype's one file.
    static func package(from file: FileWrapper, contentType: UTType) throws -> DocumentPackage {
        if contentType.conforms(to: .tangoPrototype) || file.isRegularFile {
            // Refused by its size before it is read, as `DocumentPackage(archiveContentsOf:)` does.
            let limit = DocumentPackage.mostArchiveFileSize()
            if let size = (file.fileAttributes[FileAttributeKey.size.rawValue] as? NSNumber)?.intValue, size > limit {
                throw DocumentPackage.ArchiveError.tooLarge
            }
            guard let data = file.regularFileContents else { throw DocumentPackage.PackageError.missingDocument }
            guard data.count <= limit else { throw DocumentPackage.ArchiveError.tooLarge }
            return try DocumentPackage(archive: data)
        }
        return try DocumentPackage(fileWrapper: file)
    }

    public func snapshot(contentType: UTType) throws -> DocumentPackage {
        // A change from a control still waiting to end (the color picker) was registered
        // when it began. After this save, a further value must be a change of its own, or
        // the document would look saved with that value only in memory.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.endChangesSaved() }
        }
        return latest.withLock { $0 }
    }

    @MainActor private func endChangesSaved() {
        // Only a control's change waiting to end: a drag under way ends on mouse-up.
        store.finishPendingChange()
    }

    public func fileWrapper(snapshot: DocumentPackage, configuration: WriteConfiguration) throws -> FileWrapper {
        try Self.writes(as: configuration.contentType)
        return try snapshot.fileWrapper()
    }

    /// Refuses to write anything but a `.tango` package. A document opened from a `.tangoz`
    /// is autosaved and saved in place as a `.tangoz` (`contentType` is the type it was read
    /// as, and `existingFile` the one file, even for Save As, so only the type tells them
    /// apart): a package folder written there would destroy the file it came in.
    static func writes(as contentType: UTType) throws {
        if !contentType.conforms(to: .tango) {
            throw CocoaError(.fileWriteUnsupportedScheme, userInfo: [
                NSLocalizedDescriptionKey: "A shared prototype cannot be saved over the file it came in.",
                NSLocalizedRecoverySuggestionErrorKey: "Choose File > Save As to keep it as a tango document.",
            ])
        }
    }
}
