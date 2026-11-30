import AppKit
import PaperEngine
import PaperModel
import SwiftUI

/// The Viewer as a window of its own: a small resizable panel that floats above the
/// editor and shows nothing but the running prototype.
///
/// It is deliberately not a child window of the document window. A child window is moved
/// by the app, in step with its parent, which makes dragging it stutter whenever the app
/// is busy drawing; an independent floating panel is moved by the system.
final class ViewerPanelController: NSObject, NSWindowDelegate {
    private let store: DocumentStore
    private let viewer: ViewerView
    private let panel: NSPanel
    private weak var host: NSWindow?
    private var wantsShown = true
    private var artboardSize = Size2(width: 390, height: 844)
    private var hasPlaced = false
    /// How many times in a row the Viewer has waited for its document window to appear.
    private(set) var visibilityRetries = 0
    /// A window just attached may not be on screen yet: look again a few times, and after
    /// that wait for it to say it is (occlusion, main window, unhide), never spinning.
    static let visibilityRetryLimit = 10

    var viewerView: ViewerView { viewer }
    var viewerPanel: NSPanel { panel }

    private static let autosaveName = "TangoViewer"
    /// Marks the Viewer's window, so the menus know it stands for its document.
    static let panelIdentifier = NSUserInterfaceItemIdentifier("TangoViewerPanel")

    init(store: DocumentStore, keys: ExtensionKeys? = nil) {
        self.store = store
        viewer = ViewerView(store: store)
        // The Viewer the person watches is the one whose requests may carry their keys.
        viewer.keyLookup = keys?.lookup
        viewer.fillsWindow = true
        viewer.setActive(false)
        viewer.usesDevice = true
        panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 650),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: true
        )
        super.init()
        panel.title = "Viewer"
        panel.identifier = Self.panelIdentifier
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = false
        panel.contentView = viewer
        panel.delegate = self

        // Restart sits in the title bar, as a standard accessory.
        let restart = NSHostingView(rootView: ViewerTitleControls(store: store) { [weak self] in
            self?.toggleRecording()
        })
        restart.frame.size = restart.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = restart
        accessory.layoutAttribute = .trailing
        panel.addTitlebarAccessoryViewController(accessory)
        applyAspect(resize: true)
    }

    func update(document: PaperModel.Document, restartToken: Int, shown: Bool) {
        viewer.update(document: document, restartToken: restartToken)
        let size = document.screen.value(.size).sizeValue
        if size != artboardSize, size.width > 0, size.height > 0 {
            artboardSize = size
            applyAspect(resize: true)
        }
        wantsShown = shown
        syncVisibility()
    }

    /// Starts a recording, or stops the one in progress and asks where to keep it.
    func toggleRecording() {
        if viewer.isRecording {
            store.isRecording = false
            Task { @MainActor [viewer, panel] in
                guard let movie = await viewer.stopRecording() else {
                    Self.alert("Could not finish the recording", "The movie could not be written.")
                    return
                }
                let save = NSSavePanel()
                save.allowedContentTypes = [.quickTimeMovie]
                save.nameFieldStringValue = "Prototype.mov"
                // A window of its own: the Viewer is too narrow to hold a save sheet.
                _ = panel
                save.begin { response in
                    if response == .OK, let destination = save.url {
                        do {
                            try Self.exportRecording(from: movie, to: destination)
                        } catch {
                            try? FileManager.default.removeItem(at: movie)
                            let alert = NSAlert()
                            alert.alertStyle = .warning
                            alert.messageText = "Could not save recording"
                            alert.informativeText = error.localizedDescription
                            alert.addButton(withTitle: "OK")
                            alert.runModal()
                        }
                    } else {
                        try? FileManager.default.removeItem(at: movie)
                    }
                }
            }
        } else {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("Recording-\(UUID().uuidString.prefix(8)).mov")
            do {
                try viewer.startRecording(to: url)
                store.isRecording = true
            } catch {
                Self.alert("Could not start recording", error.localizedDescription)
            }
        }
    }

    private static func alert(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Moves a recorded movie into `destination` atomically, preserving any existing file at
    /// `destination` if replacement fails and falling back to staging+copy across volumes.
    static func exportRecording(from source: URL, to destination: URL, fileManager: FileManager = .default) throws {
        guard source.standardizedFileURL != destination.standardizedFileURL else { return }
        let parent = destination.deletingLastPathComponent()
        if fileManager.fileExists(atPath: destination.path) {
            do {
                _ = try fileManager.replaceItemAt(destination, withItemAt: source)
                return
            } catch {
                let staging = parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString)")
                do {
                    try fileManager.copyItem(at: source, to: staging)
                    _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
                    try? fileManager.removeItem(at: source)
                    return
                } catch {
                    try? fileManager.removeItem(at: staging)
                    throw error
                }
            }
        } else {
            do {
                try fileManager.moveItem(at: source, to: destination)
            } catch {
                let staging = parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString)")
                do {
                    try fileManager.copyItem(at: source, to: staging)
                    try fileManager.moveItem(at: staging, to: destination)
                    try? fileManager.removeItem(at: source)
                } catch {
                    try? fileManager.removeItem(at: staging)
                    throw error
                }
            }
        }
    }

    /// Called when the document window appears, changes or goes away.
    func hostChanged(_ window: NSWindow?) {
        let center = NotificationCenter.default
        if let old = host { center.removeObserver(self, name: nil, object: old) }
        host = window
        if let window {
            // The Viewer belongs to one document: it shows while that document's window
            // is the one being worked in.
            for name in [
                NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification,
            ] {
                center.addObserver(self, selector: #selector(hostStateChanged), name: name, object: window)
            }
            for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                center.removeObserver(self, name: name, object: nil)
                center.addObserver(self, selector: #selector(hostStateChanged), name: name, object: nil)
            }
        }
        visibilityRetries = 0
        syncVisibility()
    }

    @objc private func hostStateChanged(_ notification: Notification) {
        if notification.name == NSWindow.didBecomeMainNotification { OpenDocuments.shared.bringToFront(store) }
        if notification.name == NSWindow.willCloseNotification {
            hide()
            return
        }
        // Let the change of main window finish before looking at it.
        DispatchQueue.main.async { [weak self] in self?.syncVisibility() }
    }

    func hide() {
        if panel.isVisible { panel.orderOut(nil) }
        viewer.setActive(false)
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        panel.delegate = nil
        panel.orderOut(nil)
        viewer.stop()
        panel.contentView = nil
    }

    /// The window keeps the screen's proportions, so the prototype always fills it.
    private func applyAspect(resize: Bool) {
        let ratio = artboardSize.height / artboardSize.width
        panel.contentAspectRatio = NSSize(width: artboardSize.width, height: artboardSize.height)
        panel.contentMinSize = NSSize(width: 140, height: 140 * ratio)
        guard resize else { return }
        let width = panel.contentLayoutRect.width > 0 ? panel.contentLayoutRect.width : 300
        let top = panel.frame.maxY
        panel.setContentSize(NSSize(width: width, height: (width * ratio).rounded()))
        if hasPlaced { panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: top)) }
    }

    /// Moves the panel back onto a screen when it is partly off one (a display unplugged,
    /// a smaller one since it was saved), shrinking it if it is taller than the screen.
    private func keepOnScreen(near host: NSWindow) {
        guard let visible = (panel.screen ?? host.screen ?? NSScreen.main)?.visibleFrame else { return }
        var frame = panel.frame
        if frame.height > visible.height {
            let ratio = frame.width / max(frame.height, 1)
            frame.size = NSSize(width: (visible.height * ratio).rounded(), height: visible.height)
        }
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        if frame != panel.frame { panel.setFrame(frame, display: false) }
    }

    private func place(over host: NSWindow) {
        guard !hasPlaced else { return }
        hasPlaced = true
        if panel.setFrameUsingName(Self.autosaveName) {
            applyAspect(resize: true)
        } else {
            // First time: as tall as fits, toward the right of the document window.
            let ratio = artboardSize.height / artboardSize.width
            let height = min(650, host.frame.height - 140)
            panel.setContentSize(NSSize(width: (height / ratio).rounded(), height: height))
            panel.setFrameOrigin(NSPoint(
                x: host.frame.maxX - panel.frame.width - 330,
                y: host.frame.midY - panel.frame.height / 2 - 20
            ))
        }
        panel.setFrameAutosaveName(Self.autosaveName)
        keepOnScreen(near: host)
    }

    private func syncVisibility() {
        // Put away by the person: a recording under way ends, and is offered to be saved.
        if !store.showsViewer, viewer.isRecording { toggleRecording() }
        guard let host, wantsShown, !host.isMiniaturized else {
            hide()
            return
        }
        // Hidden with the app, or in a tab behind another: nothing shows until the window
        // says it is back.
        guard host.isVisible, !NSApp.isHidden else {
            hide()
            if !hasPlaced, visibilityRetries < Self.visibilityRetryLimit {
                visibilityRetries += 1
                DispatchQueue.main.async { [weak self] in self?.syncVisibility() }
            }
            return
        }
        visibilityRetries = 0
        // Another document in front has its own Viewer.
        let mainWindow = NSApp.mainWindow
        if let mainWindow, mainWindow !== host {
            hide()
            return
        }
        place(over: host)
        if !panel.isVisible { panel.orderFront(nil) }
        viewer.setActive(true)
    }

    func windowWillClose(_ notification: Notification) {
        if viewer.isRecording { toggleRecording() }
        viewer.setActive(false)
        store.showsViewer = false
    }
}

/// The controls in the Viewer's title bar: record and restart.
struct ViewerTitleControls: View {
    let store: DocumentStore
    let toggleRecording: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(store.isRecording ? "Stop Recording" : "Record", systemImage: store.isRecording ? "stop.circle.fill" : "record.circle") {
                toggleRecording()
            }
            .foregroundStyle(store.isRecording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .help(store.isRecording ? "Stop and save the recording" : "Record the prototype as a movie")
            Button("Restart", systemImage: "arrow.counterclockwise") { store.restartPrototype() }
                .help("Restart the prototype")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
    }
}

/// Ties a Viewer window to the document window this view sits in.
struct ViewerWindowBridge: NSViewRepresentable {
    let store: DocumentStore
    let document: PaperModel.Document
    let restartToken: Int
    let shown: Bool
    var keys: ExtensionKeys?

    final class Anchor: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeCoordinator() -> ViewerPanelController { ViewerPanelController(store: store, keys: keys) }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        let controller = context.coordinator
        anchor.onWindow = { [weak controller] window in controller?.hostChanged(window) }
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        context.coordinator.update(document: document, restartToken: restartToken, shown: shown)
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ViewerPanelController) {
        coordinator.close()
    }
}
