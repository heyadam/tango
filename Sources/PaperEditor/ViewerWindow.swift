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
    /// The row the window shows: the document's Viewer, and one for each slot of its deck.
    private let deck: ViewerDeckView
    /// The deck, and the design tools beside it when there are any to show.
    private let row: ViewerRowView
    private let panel: NSPanel
    private var titleControls: NSView?
    /// How tall each prototype is drawn. The window's size follows from it.
    private var prototypeHeight: CGFloat = 650
    /// How tall the prototype was before slots made the window grow, to go back to when
    /// they are gone. Its size only: the window stays where the person has moved it.
    private var soloHeight: CGFloat?
    /// The mirror of a row that is not live, which nothing else keeps.
    private let ownMirror: TouchMirror?
    /// Slots that came or went during a recording, to show once it is over.
    private var waitingSlots: [ViewerSlot]?
    /// Whether the title bar last measured with its Tools button.
    private var titleShowsTools: Bool?
    /// Whether the design tools are asked for; a movie keeps its size, so a change waits
    /// for the recording to end.
    private var wantsTools = false
    private weak var host: NSWindow?
    private var wantsShown = true
    private var artboardSize = Size2(width: 390, height: 844)
    /// Whether the window was last resizable (`isResizable`).
    private var wasResizable = false
    /// How many of the window's own size changes are under way (fitting, placing, keeping
    /// it on screen), which are not the person resizing it.
    private var arranging = 0
    private var hasPlaced = false
    /// How many times in a row the Viewer has waited for its document window to appear.
    private(set) var visibilityRetries = 0
    /// A window just attached may not be on screen yet: look again a few times, and after
    /// that wait for it to say it is (occlusion, main window, unhide), never spinning.
    static let visibilityRetryLimit = 10

    var viewerView: ViewerView { viewer }
    var viewerPanel: NSPanel { panel }
    var deckView: ViewerDeckView { deck }
    var rowView: ViewerRowView { row }

    private static let autosaveName = "TangoViewer"
    /// Marks the Viewer's window, so the menus know it stands for its document.
    static let panelIdentifier = NSUserInterfaceItemIdentifier("TangoViewerPanel")

    /// `live` off makes a row for a picture (`ViewerDeckPicture`): its prototypes send no
    /// requests, use no hardware, and mirror among themselves only, so nothing done to
    /// them reaches the network or a Viewer that is open.
    init(store: DocumentStore, keys: ExtensionKeys? = nil, live: Bool = true) {
        self.store = store
        viewer = ViewerView(store: store, sendsRequests: live)
        // The Viewer the person watches is the one whose requests may carry their keys.
        viewer.keyLookup = keys?.lookup
        viewer.fillsWindow = true
        viewer.setActive(false)
        viewer.usesDevice = live
        let mirror = live ? store.viewerDeck.mirror : TouchMirror()
        ownMirror = live ? nil : mirror
        deck = ViewerDeckView(documentViewer: viewer, documentStore: store, mirror: mirror)
        deck.sendsRequests = live
        deck.keyLookup = keys?.lookup
        row = ViewerRowView(deck: deck, tools: NSHostingView(rootView: ToolsPanelView(store: store)))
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
        panel.contentView = row
        panel.delegate = self
        deck.onShapeChange = { [weak self] in self?.fit() }
        deck.onClose = { [weak store] id in store?.viewerDeck.close(id: id) }
        deck.onBottomToolsResize = { [weak self] height in self?.resizeBottomTools(to: height) }
        row.onToolsWidthChange = { [weak self] width in self?.resizeSideTools(to: width) }

        // Restart sits in the title bar, as a standard accessory.
        let restart = NSHostingView(rootView: ViewerTitleControls(store: store) { [weak self] in
            self?.toggleRecording()
        })
        restart.frame.size = titleControlsSize(restart)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = restart
        accessory.layoutAttribute = .trailing
        panel.addTitlebarAccessoryViewController(accessory)
        titleControls = restart
        applyAspect(resize: true)
    }

    func update(
        document: PaperModel.Document, restartToken: Int, shown: Bool, slots: [ViewerSlot] = [], tools: Bool = false,
        highlight: Set<LayerID> = []
    ) {
        // Resizable: the window writes the screen's size as it is dragged, and an update
        // can arrive after the next step with a size already passed. The store's document is
        // the latest, so the window never snaps back to an older size mid-drag.
        let document = isResizable ? store.runtimeDocument : document
        viewer.update(document: document, restartToken: restartToken)
        viewer.highlightedLayers = highlight
        wantsTools = tools
        let size = document.screen.value(.size).sizeValue
        if size != artboardSize, size.width > 0, size.height > 0 {
            artboardSize = size
            applyAspect(resize: true)
        }
        syncResizable()
        // A movie keeps the size it began with, so the row holds still until it is over.
        if viewer.isRecording {
            waitingSlots = slots
        } else {
            waitingSlots = nil
            setSlots(slots)
            applyTools()
        }
        // The title bar's Tools button comes and goes with the controls; re-measure only then
        // (the slots re-measure it themselves), not on every edit.
        let hasTools = ToolsPanelView.hasAnyControls(store)
        if hasTools != titleShowsTools {
            titleShowsTools = hasTools
            refreshTitleControls()
        }
        wantsShown = shown
        syncVisibility()
    }

    /// Shows or hides the design tools modularly: on the right side for a single prototype,
    /// or along the bottom of each prototype when comparing variations. Every prototype keeps
    /// its size.
    private func applyTools() {
        let multi = !deck.slotIDs.isEmpty
        let side = wantsTools && !multi
        let bottom = wantsTools && multi
        guard side != row.showsTools || bottom != deck.showsBottomTools else { return }
        row.showsTools = side
        deck.showsBottomTools = bottom
        fit()
        keepFrame()
    }

    /// Resizes the right-side tools column while keeping the right edge anchored so the
    /// divider tracks the pointer directly and the prototype keeps its exact size.
    private func resizeSideTools(to width: CGFloat) {
        let clamped = min(max(width.rounded(), ViewerRowView.minToolsWidth), ViewerRowView.maxToolsWidth)
        guard clamped != row.currentToolsWidth else { return }
        let rightEdge = panel.frame.maxX
        let topEdge = panel.frame.maxY
        row.currentToolsWidth = clamped
        applyLimits()
        let content = row.contentSize(prototypeHeight: prototypeHeight)
        var frame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = NSPoint(x: rightEdge - frame.width, y: topEdge - frame.height)
        arrange { panel.setFrame(frame, display: true) }
        if let host { keepOnScreen(near: host) }
        keepFrame()
    }

    /// Resizes the bottom tools trays across all variation cells while keeping the bottom
    /// edge anchored so the divider tracks the pointer directly.
    private func resizeBottomTools(to height: CGFloat) {
        let clamped = min(max(height.rounded(), ViewerDeckView.minBottomToolsHeight), ViewerDeckView.maxBottomToolsHeight)
        guard clamped != deck.currentBottomToolsHeight else { return }
        let origin = panel.frame.origin
        deck.currentBottomToolsHeight = clamped
        applyLimits()
        let content = row.contentSize(prototypeHeight: prototypeHeight)
        var frame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = origin
        arrange { panel.setFrame(frame, display: true) }
        if let host { keepOnScreen(near: host) }
    }

    private func refreshTitleControls() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let controls = self.titleControls else { return }
            let size = self.titleControlsSize(controls)
            if controls.frame.size != size { controls.frame.size = size }
        }
    }

    /// As wide as the controls need and as tall as the title bar, so they sit on its middle
    /// line with the window buttons and the title (a shorter view is pinned to its bottom).
    private func titleControlsSize(_ controls: NSView) -> NSSize {
        let fitting = controls.fittingSize
        let bar = panel.frame.height - panel.contentLayoutRect.height
        return NSSize(width: fitting.width, height: max(bar, fitting.height))
    }

    /// Grows or shrinks the window to the deck's slots. Every prototype keeps its height,
    /// and the document's stays where it is: the row grows to its right, as far as the
    /// screen lets it.
    private func setSlots(_ slots: [ViewerSlot]) {
        let wasAlone = deck.slotIDs.isEmpty
        guard deck.setSlots(slots) else { return }
        if wasAlone, hasPlaced { soloHeight = prototypeHeight }
        if slots.isEmpty, let soloHeight {
            // Alone again: as large as it was, where the row is now.
            self.soloHeight = nil
            prototypeHeight = soloHeight
        }
        // Keep tools placement modular as slots join or leave before fitting.
        let multi = !deck.slotIDs.isEmpty
        row.showsTools = wantsTools && !multi
        deck.showsBottomTools = wantsTools && multi
        fit()
        keepFrame()
        refreshTitleControls()
    }

    /// Starts a recording, or stops the one in progress and asks where to keep it.
    func toggleRecording() {
        if viewer.isRecording {
            store.isRecording = false
            Task { @MainActor [viewer, panel] in
                let movie = await viewer.stopRecording()
                self.syncResizable()
                // The row may change again: what waited on the recording is shown now.
                if let waiting = self.waitingSlots {
                    self.waitingSlots = nil
                    self.setSlots(waiting)
                }
                self.applyTools()
                guard let movie else {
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
                syncResizable()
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
        deck.setActive(false)
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        panel.delegate = nil
        panel.orderOut(nil)
        deck.stop()
        panel.contentView = nil
    }

    /// The narrowest the document's prototype is drawn.
    private static let narrowest: CGFloat = 140

    /// The smallest the window may be made: the document's prototype at its narrowest, or
    /// in Resizable mode a small square of any shape.
    private func applyLimits() {
        if isResizable {
            let tools = row.contentSize(prototypeHeight: 0).width
            panel.contentMinSize = NSSize(width: Self.smallestResizable + tools, height: Self.smallestResizable)
        } else {
            panel.contentMinSize = row.contentSize(prototypeHeight: Self.narrowest / max(deck.documentShape, 0.01))
        }
    }

    /// The smallest side of a Resizable screen.
    private static let smallestResizable: CGFloat = 200

    /// Whether the window can take any shape, its screen following it: the document is in
    /// the Viewer's Resizable mode and alone (a row of variations keeps its proportions),
    /// and no component is open (its preview is not the screen).
    /// A recording keeps the size it began with.
    private var isResizable: Bool {
        store.fullDocument.resizable && store.scope == nil && deck.slotIDs.isEmpty && !viewer.isRecording
    }

    /// The window just became resizable or stopped being: its limits change, and a
    /// resizable one shows the screen at its size in points.
    private func syncResizable() {
        guard isResizable != wasResizable else { return }
        wasResizable = isResizable
        if wasResizable, hasPlaced { applyAspect(resize: true) } else { applyLimits() }
    }

    /// Runs a size change the window makes itself, so `windowDidResize` leaves the
    /// document alone.
    private func arrange(_ change: () -> Void) {
        arranging += 1
        defer { arranging -= 1 }
        change()
    }

    /// Whether the drag under way has resized the screen, so its edit is ended when the
    /// drag is, even if the window stopped being resizable meanwhile (a variation came).
    private var resizesScreen = false

    /// The size the document's prototype has in a window whose content is `content` large.
    private func prototypeSize(inContent content: NSSize) -> Size2 {
        let tools = row.contentSize(prototypeHeight: 0).width
        return Size2(width: Double(max(content.width - tools, 1)), height: Double(max(content.height, 1)))
    }

    /// The document's screen changed shape. The window keeps the screen's proportions, so
    /// the prototype always fills it: alone it keeps its width, in a row its height.
    private func applyAspect(resize: Bool) {
        let width = deck.documentViewer.frame.width > 0 ? deck.documentViewer.frame.width : 300
        deck.documentShape = artboardSize.width / artboardSize.height
        applyLimits()
        guard resize else { return }
        // Resizable: the window is the screen, at its size in points (as far as it fits).
        if isResizable {
            prototypeHeight = CGFloat(artboardSize.height)
        } else if deck.slotIDs.isEmpty {
            prototypeHeight = (width / deck.documentShape).rounded()
        }
        fit()
    }

    /// Sizes the window to its row at the height the prototypes have, keeping its top left
    /// corner where it is, and on the screen.
    private func fit() {
        applyLimits()
        let top = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        arrange {
            panel.setContentSize(row.contentSize(prototypeHeight: prototypeHeight))
            if hasPlaced {
                panel.setFrameTopLeftPoint(top)
                if let host { keepOnScreen(near: host) }
            }
        }
    }

    /// Moves the panel back onto a screen when it is partly off one (a display unplugged,
    /// a smaller one since it was saved, a row that grew past the edge), drawing the
    /// prototypes smaller if the row is taller or wider than the screen.
    private func keepOnScreen(near host: NSWindow) {
        guard let visible = (panel.screen ?? host.screen ?? NSScreen.main)?.visibleFrame else { return }
        let chrome = panel.frame.height - panel.contentRect(forFrameRect: panel.frame).height
        var height = prototypeHeight
        if row.contentSize(prototypeHeight: height).height + chrome > visible.height {
            height = row.prototypeHeight(forContentHeight: visible.height - chrome)
        }
        if row.contentSize(prototypeHeight: height).width > visible.width {
            height = min(height, row.prototypeHeight(forContentWidth: visible.width))
        }
        var frame = panel.frame
        if height != prototypeHeight {
            prototypeHeight = height
            let top = frame.maxY
            frame.size = panel.frameRect(forContentRect: NSRect(origin: .zero, size: row.contentSize(prototypeHeight: height))).size
            frame.origin.y = top - frame.height
        }
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        if frame != panel.frame { arrange { panel.setFrame(frame, display: false) } }
    }

    private func place(over host: NSWindow) {
        guard !hasPlaced else { return }
        hasPlaced = true
        arrange {
            if panel.setFrameUsingName(Self.autosaveName) {
                // Its height is what counts: the width follows from the screen's shape now.
                // Resizable, the window is the screen at its size in points.
                prototypeHeight = isResizable
                    ? CGFloat(artboardSize.height)
                    : row.prototypeHeight(forContentHeight: panel.contentRect(forFrameRect: panel.frame).height)
                fit()
            } else {
                // First time: as tall as fits, toward the right of the document window.
                prototypeHeight = isResizable ? CGFloat(artboardSize.height) : min(650, host.frame.height - 140)
                panel.setContentSize(row.contentSize(prototypeHeight: prototypeHeight))
                panel.setFrameOrigin(NSPoint(
                    x: host.frame.maxX - panel.frame.width - 330,
                    y: host.frame.midY - panel.frame.height / 2 - 20
                ))
            }
            keepOnScreen(near: host)
        }
        wasResizable = isResizable
        keepFrame()
    }

    /// Remembers where the window is for next time, while it is the document's prototype
    /// alone: a row's frame, with its captions and its width, is not what to come back to.
    /// (So not `setFrameAutosaveName`, which keeps every frame.)
    private func keepFrame() {
        guard hasPlaced, deck.slotIDs.isEmpty else { return }
        panel.saveFrame(usingName: Self.autosaveName)
    }

    func windowDidMove(_ notification: Notification) { keepFrame() }

    /// The row's width follows from its height, so a drag of either edge resizes both.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        // Resizable: any shape, and the screen follows (`windowDidResize`).
        if isResizable { return frameSize }
        let current = sender.frame.size
        let proposed = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize)).size
        // Which edges this drag moves, kept for the whole drag: deciding afresh on every
        // event by which moved more flips between the two on a corner, and the window
        // jitters between the two sizes they give.
        if frameSize.width != current.width { resizeAxes.insert(.width) }
        if frameSize.height != current.height { resizeAxes.insert(.height) }
        let byWidth = row.prototypeHeight(forContentWidth: proposed.width)
        let byHeight = row.prototypeHeight(forContentHeight: proposed.height)
        let asked = Self.prototypeHeight(byWidth: byWidth, byHeight: byHeight, axes: resizeAxes)
        let height = max(asked, Self.narrowest / max(deck.documentShape, 0.01))
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: row.contentSize(prototypeHeight: height))).size
    }

    /// The edges a resize drag moves.
    struct ResizeAxes: OptionSet {
        let rawValue: Int
        static let width = ResizeAxes(rawValue: 1)
        static let height = ResizeAxes(rawValue: 2)
    }

    private var resizeAxes: ResizeAxes = []

    /// The prototype height a resize asks for. A side edge follows the width, a top or
    /// bottom edge the height, and a corner whichever reaches the pointer: the larger, so
    /// the size changes smoothly as the pointer crosses the screen's diagonal.
    static func prototypeHeight(byWidth: CGFloat, byHeight: CGFloat, axes: ResizeAxes) -> CGFloat {
        switch axes {
        case .width: byWidth
        case .height: byHeight
        case []: byHeight
        default: max(byWidth, byHeight)
        }
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        resizeAxes = []
        // A control's change still waiting to end (a color picker) is its own undo step.
        if isResizable { store.beginGesture() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        resizeAxes = []
        if resizesScreen { store.endScreenResize() }
        resizesScreen = false
    }

    func windowDidResize(_ notification: Notification) {
        let content = panel.contentRect(forFrameRect: panel.frame).size
        prototypeHeight = row.prototypeHeight(forContentHeight: content.height)
        // Resized by the person in Resizable mode (a drag, zoom, tiling): the screen takes
        // the window's size. Never when the window sized itself, so placing or fitting it
        // never edits the document.
        if isResizable, hasPlaced, arranging == 0 {
            let size = prototypeSize(inContent: content)
            let whole = Size2(width: size.width.rounded(), height: size.height.rounded())
            deck.documentShape = CGFloat(whole.width / whole.height)
            artboardSize = whole
            if panel.inLiveResize {
                resizesScreen = true
                store.resizeScreen(to: whole, live: true)
            } else {
                // Zoom and tiling may move in several steps: one undo step for them all.
                store.resizeScreen(to: whole, live: true)
                store.endInteractiveSoon("Resize Screen")
            }
            // Laid out at its new size in this step, not scaled until the next update.
            viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
        }
        keepFrame()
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
        deck.setActive(true)
    }

    func windowWillClose(_ notification: Notification) {
        if viewer.isRecording { toggleRecording() }
        deck.setActive(false)
        store.showsViewer = false
    }
}

/// What the Viewer window holds: the row of prototypes, and to its right the design tools
/// (`ToolsPanelView`) while viewing a single prototype with tools shown. When viewing
/// multiple prototypes in a variation deck, each cell hosts its own tools at the bottom
/// instead. All size math goes through here so every prototype keeps its size.
final class ViewerRowView: NSView {
    let deck: ViewerDeckView
    let tools: NSView
    /// An interactive hairline between the prototype and the right-side tools column.
    private let divider = ToolsResizeDivider(axis: .vertical)
    static let toolsWidth: CGFloat = 280
    static let minToolsWidth: CGFloat = 240
    static let maxToolsWidth: CGFloat = 420

    var onToolsWidthChange: ((CGFloat) -> Void)?

    /// Current width of the right-side tools column when `showsTools` is on.
    var currentToolsWidth: CGFloat = ViewerRowView.toolsWidth {
        didSet {
            let clamped = min(max(currentToolsWidth.rounded(), Self.minToolsWidth), Self.maxToolsWidth)
            if currentToolsWidth != clamped { currentToolsWidth = clamped }
            guard currentToolsWidth != oldValue else { return }
            place()
        }
    }

    var showsTools = false {
        didSet {
            tools.isHidden = !showsTools
            divider.isHidden = !showsTools
            place()
        }
    }

    private var activeToolsWidth: CGFloat { showsTools ? currentToolsWidth : 0 }

    init(deck: ViewerDeckView, tools: NSView) {
        self.deck = deck
        self.tools = tools
        super.init(frame: .zero)
        tools.isHidden = true
        divider.isHidden = true
        divider.onDrag = { [weak self] delta in
            guard let self else { return }
            // Dragging the divider left widens the right-side tools column.
            let next = min(max((self.currentToolsWidth - delta).rounded(), Self.minToolsWidth), Self.maxToolsWidth)
            guard next != self.currentToolsWidth else { return }
            self.onToolsWidthChange?(next)
        }
        addSubview(deck)
        addSubview(tools)
        addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func contentSize(prototypeHeight height: CGFloat) -> NSSize {
        let size = deck.contentSize(prototypeHeight: height)
        return NSSize(width: size.width + activeToolsWidth, height: size.height)
    }

    func prototypeHeight(forContentHeight height: CGFloat) -> CGFloat { deck.prototypeHeight(forContentHeight: height) }

    func prototypeHeight(forContentWidth width: CGFloat) -> CGFloat { deck.prototypeHeight(forContentWidth: width - activeToolsWidth) }

    // Placed as soon as the window resizes, as the deck was when it filled the window.
    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        let width = max(bounds.width - activeToolsWidth, 1)
        deck.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        tools.frame = NSRect(x: width, y: 0, width: activeToolsWidth, height: bounds.height)
        let hit = ToolsResizeDivider.hitThickness
        divider.frame = NSRect(x: width - hit / 2, y: 0, width: hit, height: bounds.height)
    }
}

/// Interactive split hairline for resizing the Viewer's side tools column or bottom tools tray.
/// Renders a crisp 1 pt separator inside a wider pointer hit strip and highlights subtly on hover/drag.
final class ToolsResizeDivider: NSView {
    enum Axis { case vertical, horizontal }

    static let hitThickness: CGFloat = 7
    let axis: Axis
    var onDrag: ((CGFloat) -> Void)?

    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var dragging = false { didSet { if dragging != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init(axis: Axis) {
        self.axis = axis
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        (axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        (axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if !dragging { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragging = true
        var last = NSEvent.mouseLocation
        let cursor = axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown
        cursor.push()
        defer {
            NSCursor.pop()
            dragging = false
        }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { break }
            let now = NSEvent.mouseLocation
            let delta = axis == .vertical ? (now.x - last.x) : (now.y - last.y)
            last = now
            if delta != 0 { onDrag?(delta) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = dragging
            ? NSColor.controlAccentColor.withAlphaComponent(0.75)
            : hovered
                ? NSColor.controlAccentColor.withAlphaComponent(0.45)
                : NSColor.separatorColor
        let thickness: CGFloat = (hovered || dragging) ? 2 : 1
        color.setFill()
        if axis == .vertical {
            NSRect(x: (bounds.width - thickness) / 2, y: 0, width: thickness, height: bounds.height).fill()
        } else {
            NSRect(x: 0, y: (bounds.height - thickness) / 2, width: bounds.width, height: thickness).fill()
        }
    }
}

/// The controls in the Viewer's title bar: mirror touches, tools toggle, record, and restart.
struct ViewerTitleControls: View {
    let store: DocumentStore
    let toggleRecording: () -> Void
    @AppStorage(ViewerView.mirrorsTouchesKey) private var mirrorsTouches = true

    var body: some View {
        HStack(spacing: 10) {
            if !store.viewerDeck.slots.isEmpty {
                Button {
                    mirrorsTouches.toggle()
                    if !mirrorsTouches { store.viewerDeck.mirror.letGo() }
                } label: { icon("Mirror Touches", mirrorsTouches ? "hand.tap.fill" : "hand.tap") }
                .foregroundStyle(mirrorsTouches ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .help(mirrorsTouches
                    ? "Your touches on one prototype are mirrored to the others. Click to touch one at a time."
                    : "Mirror your touches on one prototype to the others")
            }
            if ToolsPanelView.hasAnyControls(store) {
                Button { store.showsTools.toggle() } label: {
                    icon(store.showsTools ? "Hide Tools" : "Show Tools", "slider.horizontal.3")
                }
                .foregroundStyle(store.showsTools ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .help(store.showsTools ? "Hide design tools" : "Show design tools")
            }
            Button { toggleRecording() } label: {
                icon(store.isRecording ? "Stop Recording" : "Record", store.isRecording ? "stop.circle.fill" : "record.circle")
            }
            .foregroundStyle(store.isRecording ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .help(store.isRecording ? "Stop and save the recording" : "Record the prototype as a movie")
            Button { store.restartPrototype() } label: { icon("Restart", "arrow.counterclockwise") }
                .help("Restart the prototype")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
    }

    /// A title bar icon in a square of its own, so symbols drawn at different heights
    /// (the sliders, the circles) line up on their centres.
    private func icon(_ title: String, _ symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .frame(width: 20, height: 20)
        }
    }
}

/// Ties a Viewer window to the document window this view sits in.
struct ViewerWindowBridge: NSViewRepresentable {
    let store: DocumentStore
    let document: PaperModel.Document
    let restartToken: Int
    let shown: Bool
    var slots: [ViewerSlot] = []
    var keys: ExtensionKeys?
    /// Whether the design tools show beside the prototype.
    var tools = false
    /// The views the control under the pointer changes.
    var highlight: Set<LayerID> = []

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
        context.coordinator.update(document: document, restartToken: restartToken, shown: shown, slots: slots, tools: tools, highlight: highlight)
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ViewerPanelController) {
        coordinator.close()
    }
}
