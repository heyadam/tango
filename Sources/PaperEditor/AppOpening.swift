import AppKit
import PaperModel
import SwiftUI

/// What the app does with files opened from the Finder (double-click, Open With, a drop on
/// the Dock icon). A prototype opens as a document, as it would without this; an extension
/// opens the Extensions window, which asks before installing it.
public final class TangoAppDelegate: NSObject, NSApplicationDelegate {
    /// Files shared in an earlier session are removed once a day old: a prototype with video
    /// is hundreds of megabytes, and the next share may be a long way off.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .utility) { SharedPrototypeFile.removeOld(in: SharedPrototypeFile.folder) }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "tango" {
                AppWindows.openLibrary(url)
            } else if PaperExtension.isPackage(url) {
                AppWindows.openExtension(url)
            } else {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { NSApp.presentError(error) }
                }
            }
        }
    }
}

/// Opens the app's own windows from outside a view, such as the app delegate. The action
/// is SwiftUI's, kept by the first window that appears.
@MainActor
enum AppWindows {
    static var openWindow: OpenWindowAction? {
        didSet {
            if !ExtensionStore.shared.pendingOpens.isEmpty { showExtensions() }
            if DesignSystems.shared.pendingLink != nil { openWindow?(id: DesignSystemsView.windowID) }
        }
    }

    static func openLibrary(_ url: URL) {
        DesignSystems.shared.pendingLink = url
        NSApp.activate()
        openWindow?(id: DesignSystemsView.windowID)
    }

    static func openExtension(_ url: URL) {
        ExtensionStore.shared.pendingOpens.append(url)
        showExtensions()
    }

    private static func showExtensions() {
        guard let openWindow else { return }
        NSApp.activate()
        openWindow(id: ExtensionManagerView.windowID)
    }
}

/// Keeps the window-opening action for `AppWindows`. Put on every kind of window.
struct KeepsWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { if AppWindows.openWindow == nil { AppWindows.openWindow = openWindow } }
    }
}

extension View {
    func keepsWindowOpener() -> some View { modifier(KeepsWindowOpener()) }
}

/// A shared prototype (`.tangoz`) opens as a gallery example does: a fresh untitled document
/// named after the file, so editing it never tries to save over the `.tangoz` (which
/// `PaperDocument.writes(as:)` would refuse) and Save asks where to keep it.
///
/// The document scene opens the file itself, in place, whichever way it came (the Finder,
/// File > Open, a window restored): the app delegate never hears of a document type. So the
/// window it opened makes the copy and closes (`opensSharedPrototypeAsCopy`).
@MainActor
enum SharedPrototypeOpening {
    static func isSharedPrototype(_ url: URL?) -> Bool {
        url?.pathExtension.lowercased() == DocumentPackage.archiveFileExtension
    }

    /// Opens an untitled copy of the prototype in `url`. False, with the error shown, when
    /// it cannot be read. The file is read, checked and staged off the main actor: one with
    /// video is hundreds of megabytes.
    @discardableResult
    static func openCopy(of url: URL) async -> Bool {
        let name = url.deletingPathExtension().lastPathComponent
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Shared-\(UUID().uuidString.prefix(8))")
        let staged = folder.appendingPathComponent("\(name).\(DocumentPackage.fileExtension)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try await stage(url, at: staged)
            // The window was closed while the file was read: the person no longer wants it.
            guard !Task.isCancelled else { return false }
            // Read in whole here, so the staged copy can go at once.
            _ = try NSDocumentController.shared.duplicateDocument(withContentsOf: staged, copying: false, displayName: name)
            return true
        } catch {
            NSApp.presentError(error)
            return false
        }
    }

    /// Reads the `.tangoz` at `url` and writes it as a package at `staged`.
    @concurrent nonisolated static func stage(_ url: URL, at staged: URL) async throws {
        let package = try DocumentPackage(archiveContentsOf: url)
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        try package.write(to: staged)
    }
}

/// On a document window: one opened from a `.tangoz` gives way to an untitled copy. The
/// window holds an empty stand-in (`PaperDocument.package(from:contentType:)`), so it
/// closes whether or not the copy could be made; why it could not is shown first.
struct OpensSharedPrototypeAsCopy: ViewModifier {
    let fileURL: URL?
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.task(id: fileURL) {
            guard let fileURL, SharedPrototypeOpening.isSharedPrototype(fileURL) else { return }
            await SharedPrototypeOpening.openCopy(of: fileURL)
            if !Task.isCancelled { dismiss() }
        }
    }
}

extension View {
    func opensSharedPrototypeAsCopy(_ fileURL: URL?) -> some View { modifier(OpensSharedPrototypeAsCopy(fileURL: fileURL)) }
}
