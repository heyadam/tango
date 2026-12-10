import AppKit
import CoreTransferable
import Foundation
import PaperModel
import SwiftUI
import UniformTypeIdentifiers

/// What Share sends (spec 7.9): the prototype as one `.tangoz` file, which travels where a
/// `.tango` package, a folder, does not (Mail, Messages, AirDrop, a download). The file is
/// written only once the person has chosen where it goes, from the document as it is then.
nonisolated struct SharedPrototypeFile: Transferable {
    /// The document's name, as its window shows it.
    let name: String
    /// The document as it would be saved (`DocumentStore.package`).
    let package: @MainActor @Sendable () -> DocumentPackage

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .tangoPrototype) { file in
            SentTransferredFile(try await file.write(), allowAccessingOriginalFile: true)
        }
        .suggestedFileName { $0.fileName }
    }

    /// `<name>.tangoz`, with what a file name cannot hold replaced.
    var fileName: String {
        let safe = name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }
        let trimmed = String(safe).trimmingCharacters(in: .whitespaces)
        let base = trimmed.isEmpty || trimmed.hasPrefix(".") ? "Untitled" : String(trimmed.prefix(120))
        return base + "." + DocumentPackage.archiveFileExtension
    }

    /// Where shared files are written: a folder of their own in the temporary folder.
    static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Tango Share", isDirectory: true)
    }

    /// Writes the file, in a folder of its own so its name is the document's, and returns
    /// where. Off the main actor: a prototype with video is hundreds of megabytes.
    @concurrent func write(in folder: URL = SharedPrototypeFile.folder) async throws -> URL {
        let package = await package()
        Self.removeOld(in: folder)
        let own = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let url = own.appendingPathComponent(fileName)
        try package.writeArchive(to: url)
        return url
    }

    /// Removes files shared more than a day ago: whatever was sent them has read them.
    /// Called before each share and when the app starts (`TangoAppDelegate`).
    static func removeOld(in folder: URL, before date: Date = Date().addingTimeInterval(-86_400)) {
        let files = FileManager.default
        guard let kept = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in kept {
            if let made = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, made < date {
                try? files.removeItem(at: url)
            }
        }
    }
}

/// File > Share…: the same file through AppKit's picker, shown over the document's window.
/// A `ShareLink` is not dependable inside a menu, so the menu writes the file and asks
/// AppKit. The name is the one the window gave `OpenDocuments`, which is the toolbar's.
enum SharePrototypeMenu {
    static func share(_ store: DocumentStore) {
        let name = OpenDocuments.shared.all.first { $0.store === store }?.entry.name ?? "Untitled"
        let file = SharedPrototypeFile(name: name) { [store] in store.package }
        Task {
            do {
                let url = try await file.write()
                guard let view = (NSApp.mainWindow ?? NSApp.keyWindow)?.contentView else { return }
                let top = view.isFlipped ? view.bounds.minY : view.bounds.maxY - 1
                NSSharingServicePicker(items: [url])
                    .show(relativeTo: NSRect(x: view.bounds.midX, y: top, width: 1, height: 1), of: view, preferredEdge: .minY)
            } catch {
                NSApp.presentError(error)
            }
        }
    }
}

/// Share in the toolbar: the system's share sheet for the prototype's `.tangoz`.
struct SharePrototypeLink: View {
    let store: DocumentStore
    let name: String

    var body: some View {
        ShareLink(
            item: SharedPrototypeFile(name: name) { [store] in store.package },
            preview: SharePreview(name)
        ) {
            Label("Share…", systemImage: "square.and.arrow.up")
        }
        .help("Share the prototype as one file that opens in tango on a Mac or in tango Player on an iPhone")
    }
}
