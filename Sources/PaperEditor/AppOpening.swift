import AppKit
import PaperModel
import SwiftUI

/// What the app does with files opened from the Finder (double-click, Open With, a drop on
/// the Dock icon). A prototype opens as a document, as it would without this; an extension
/// opens the Extensions window, which asks before installing it.
public final class TangoAppDelegate: NSObject, NSApplicationDelegate {
    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if PaperExtension.isPackage(url) {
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
        didSet { if openWindow != nil, !ExtensionStore.shared.pendingOpens.isEmpty { showExtensions() } }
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
