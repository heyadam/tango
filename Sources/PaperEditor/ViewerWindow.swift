import AppKit
import PaperHost
import PaperEngine
import PaperModel
import PaperRender
import SwiftUI

/// The Viewer as a window of its own: a small resizable panel that floats above the
/// editor and shows nothing but the running prototype.
///
/// It is deliberately not a child window of the document window. A child window is moved
/// by the app, in step with its parent, which makes dragging it stutter whenever the app
/// is busy drawing; an independent floating panel is moved by the system.
final class ViewerPanelController: NSObject, NSWindowDelegate {
    private let store: DocumentStore
    private let isLive: Bool
    var photoSelectionHost: PrototypeHost { viewer.host }
    func receivePhotoSheet(_ event: PhotoSheetEvent) { viewer.runtime.receivePhotoSheet(event) }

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
    /// Whether the title bar last measured with its 3D Tilt button.
    private var titleShowsTilt: Bool?
    /// Shared observable 3D tilt state for the floating title bar and docked controls.
    let tiltState: ViewerTiltState
    /// Whether the design tools are asked for; a movie keeps its size, so a change waits
    /// for the recording to end.
    private var wantsTools = false
    /// Whether the Viewer is currently attached inside the editor window rather than floating.
    private var isDocked = false
    /// Whether the docked Viewer's pane is currently visible on screen (not hidden behind
    /// another tab or collapsed sidebar).
    private var dockVisible = false
    /// The docked stage view hosting `row` while attached to the editor window.
    private weak var dockStage: DockedViewerStageView?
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

    /// A paired phone's tilt, as the 3D iPhone's angle; nil when it stops. Orbit mode
    /// comes on while it lasts, so the 3D button shows the phone is turning it, and goes
    /// off after if it was the phone that turned it on.
    func followPhone(_ orientation: DeviceOrientation3D?) {
        if orientation != nil, !followingPhone {
            followingPhone = true
            if !tiltState.isTiltMode, deck.hasFramedCell {
                setTiltMode(true)
                tiltOnForPhone = tiltState.isTiltMode
            }
        } else if orientation == nil, followingPhone {
            followingPhone = false
            if tiltOnForPhone {
                tiltOnForPhone = false
                setTiltMode(false)
            }
        }
        if tiltState.followsPhone != (orientation != nil) { tiltState.followsPhone = orientation != nil }
        deck.followPhone(orientation)
    }

    /// A touch or key on a paired phone's prototype, played here with its finger shown.
    func playPhoneInput(_ event: InputEvent, onScreenOf screen: CGSize) {
        deck.playPhoneInput(event, onScreenOf: screen)
    }
    var rowView: ViewerRowView { row }
    /// The floating window's frame (for tests).
    var panelFrame: NSRect { panel.frame }
    var isDockedInWindow: Bool { isDocked }

    private static let autosaveName = "TangoViewer"
    /// Marks the Viewer's window, so the menus know it stands for its document.
    static let panelIdentifier = NSUserInterfaceItemIdentifier("TangoViewerPanel")

    /// `live` off makes a row for a picture (`ViewerDeckPicture`): its prototypes send no
    /// requests, use no hardware, and mirror among themselves only, so nothing done to
    /// them reaches the network or a Viewer that is open.
    init(store: DocumentStore, keys: ExtensionKeys? = nil, live: Bool = true, tiltState: ViewerTiltState = ViewerTiltState()) {
        self.store = store
        self.isLive = live
        self.tiltState = tiltState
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
        deck.showsWorkingOverlay = live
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
        // It shows beside its document's window, so it goes into that window's Space, a
        // full-screen one included.
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.isMovableByWindowBackground = false
        panel.contentView = row
        panel.delegate = self
        deck.onShapeChange = { [weak self] in self?.fit() }
        deck.onFrameStateChange = { [weak self] in self?.syncTiltState() }
        deck.onClose = { [weak store] id in store?.viewerDeck.close(id: id) }
        deck.onBottomToolsResize = { [weak self] height in self?.resizeBottomTools(to: height) }
        row.onToolsWidthChange = { [weak self] width in self?.resizeSideTools(to: width) }
        row.screenHandles.onBegin = { [weak self] in
            self?.store.beginGesture()
            self?.viewer.holdsDensity = true
        }
        row.screenHandles.onResize = { [weak self] size in self?.resizeDockedScreen(to: size) }
        row.screenHandles.onEnd = { [weak self] in
            self?.viewer.holdsDensity = false
            self?.store.endScreenResize()
        }

        // Restart sits in the title bar, as a standard accessory.
        let restart = NSHostingView(rootView: ViewerTitleControls(
            store: store,
            tiltState: tiltState,
            toggleTilt: { [weak self] in self?.toggleTiltMode() },
            toggleRecording: { [weak self] in self?.toggleRecording() }
        ))
        restart.frame.size = titleControlsSize(restart)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = restart
        accessory.layoutAttribute = .trailing
        panel.addTitlebarAccessoryViewController(accessory)
        titleControls = restart
        applyAspect(resize: true)
    }

    func toggleTiltMode() {
        tiltOnForPhone = false
        setTiltMode(!tiltState.isTiltMode)
    }

    /// Whether orbit mode is on because a paired phone's tilt turned it on: it goes off
    /// again when the phone stops, unless the person toggled it meanwhile.
    private(set) var tiltOnForPhone = false
    /// Whether a paired phone's tilt is being followed: orbit mode comes on only when it
    /// starts, so the person can turn it off while the phone goes on moving.
    private var followingPhone = false

    func setTiltMode(_ enabled: Bool) {
        let next = enabled && deck.hasFramedCell
        guard next != tiltState.isTiltMode || next != deck.isTiltMode else { return }
        tiltState.isTiltMode = next
        deck.isTiltMode = next
    }

    private func syncTiltState() {
        let hasFramed = deck.hasFramedCell
        if tiltState.hasFramedPhone != hasFramed {
            tiltState.hasFramedPhone = hasFramed
        }
        if !hasFramed, tiltState.isTiltMode || deck.isTiltMode {
            tiltState.isTiltMode = false
            deck.isTiltMode = false
        }
        if hasFramed != titleShowsTilt {
            titleShowsTilt = hasFramed
            refreshTitleControls()
        }
    }

    func update(
        document: PaperModel.Document, restartToken: Int, shown: Bool, slots: [ViewerSlot] = [], tools: Bool = false,
        highlight: Set<LayerID> = [], docked: Bool = false, dockVisible: Bool = false, isWorking: Bool = false,
        showsDeviceFrame: Bool = ViewerFrameSettings.showsDeviceFrame,
        showsDynamicIsland: Bool = ViewerFrameSettings.showsDynamicIsland, showsGPUTiming: Bool = false
    ) {
        let dockChanged = isDocked != docked
        isDocked = docked
        self.dockVisible = dockVisible
        syncHostContainer()
        // Resizable: the window writes the screen's size as it is dragged, and an update
        // can arrive after the next step with a size already passed. The store's document is
        // the latest, so the window never snaps back to an older size mid-drag.
        let document = (isResizable || resizesDockedScreen) ? store.runtimeDocument : document
        viewer.isAgentWorking = isLive && isWorking
        viewer.update(document: document, restartToken: restartToken)
        viewer.highlightedLayers = highlight
        wantsTools = tools
        // The width before the frame turns on or off: the window keeps it, and its height
        // follows the new shape (turning the setting re-frames the cells before this looks).
        let keptWidth = deck.documentCellWidth
        let shapeBefore = deck.documentShape
        deck.showsDeviceFrame = showsDeviceFrame
        deck.showsDynamicIsland = showsDynamicIsland
        deck.updateDocumentFrame(document: store.fullDocument, scope: store.scope)
        let frameChanged = deck.documentShape != shapeBefore
        let size = document.screen.value(.size).sizeValue
        if (size != artboardSize && size.width > 0 && size.height > 0) || frameChanged {
            if size.width > 0, size.height > 0 { artboardSize = size }
            applyAspect(resize: true, width: keptWidth)
        }
        let templateCorner = (!store.fullDocument.resizable && store.scope == nil)
            ? CGFloat(DeviceTemplate.matching(artboardSize)?.cornerRadius ?? 0)
            : 0
        row.screenCornerRadius = templateCorner
        syncResizable()
        // A movie keeps the size it began with, so the row holds still until it is over.
        if viewer.isRecording {
            waitingSlots = slots
        } else {
            waitingSlots = nil
            setSlots(slots)
            applyTools()
        }
        for view in deck.viewers { view.showsGPUTiming = isLive && showsGPUTiming }
        // After the slots: the last variation closing makes the screen resizable again.
        syncScreenHandles()
        syncTiltState()
        if dockChanged, !isDocked {
            fit()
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

    /// Connects a docked stage container inside the document window so `row` can mount into it
    /// without restarting the live prototype.
    func attachDock(_ stage: DockedViewerStageView) {
        // The same stage again: it may just have joined (or left) its window, which decides
        // whether the prototype runs, so the row and its activity are settled again.
        guard dockStage !== stage else {
            syncHostContainer()
            syncVisibility()
            return
        }
        dockStage = stage
        syncHostContainer()
        applyTools()
        syncVisibility()
    }

    /// A stage joined or left its window. Only the stage that holds the row settles it again:
    /// an outgoing stage leaving its window as the next one is installed must not take the
    /// row back from it.
    func dockWindowChanged(_ stage: DockedViewerStageView) {
        guard dockStage === stage else { return }
        syncHostContainer()
        syncVisibility()
    }

    /// Disconnects a docked stage container when its SwiftUI view dismantles or hides.
    func detachDock(_ stage: DockedViewerStageView) {
        guard dockStage === stage else { return }
        dockStage = nil
        if isDocked {
            withReparenting {
                if row.superview === stage { row.removeFromSuperview() }
            }
        }
        syncVisibility()
    }

    private func withReparenting(_ body: () -> Void) {
        for v in deck.viewers { v.isReparenting = true }
        defer { for v in deck.viewers { v.isReparenting = false } }
        body()
    }

    /// Moves the single live `row` between the floating `NSPanel` and the docked stage view.
    private func syncHostContainer() {
        if isDocked {
            if panel.isVisible { panel.orderOut(nil) }
            if let stage = dockStage {
                if row.superview !== stage {
                    withReparenting {
                        if panel.contentView === row { panel.contentView = nil }
                        row.removeFromSuperview()
                        row.isDocked = true
                        stage.mount(row)
                    }
                } else if !row.isDocked {
                    row.isDocked = true
                }
            }
        } else {
            if panel.contentView !== row {
                withReparenting {
                    row.removeFromSuperview()
                    row.isDocked = false
                    panel.contentView = row
                }
            } else if row.isDocked {
                row.isDocked = false
            }
        }
    }

    /// Shows or hides the design tools modularly: on the right side for a single floating
    /// prototype, along the bottom for a docked solo prototype, or along the bottom of each
    /// prototype when comparing variations. Every prototype keeps its proportions.
    private func applyTools() {
        let multi = !deck.slotIDs.isEmpty
        if isDocked {
            let placement: ViewerRowView.ToolsPlacement = (wantsTools && !multi) ? .bottom : .hidden
            let cellBottom = wantsTools && multi
            guard placement != row.toolsPlacement || cellBottom != deck.showsBottomTools else { return }
            row.toolsPlacement = placement
            deck.showsBottomTools = cellBottom
            row.needsLayout = true
            return
        }
        let placement: ViewerRowView.ToolsPlacement = (wantsTools && !multi) ? .trailing : .hidden
        let bottom = wantsTools && multi
        guard placement != row.toolsPlacement || bottom != deck.showsBottomTools else { return }
        row.toolsPlacement = placement
        deck.showsBottomTools = bottom
        fit()
        keepFrame()
    }

    /// Resizes the right-side tools column while keeping the right edge anchored so the
    /// divider tracks the pointer directly and the prototype keeps its exact size.
    private func resizeSideTools(to width: CGFloat) {
        guard !isDocked else { return }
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
        // A movie keeps the size it began with: each prototype's height would follow the tray.
        guard !viewer.isRecording else { return }
        let maxHeight = isDocked
            ? max(ViewerDeckView.minBottomToolsHeight, (row.bounds.height * 0.55).rounded())
            : ViewerDeckView.maxBottomToolsHeight
        let clamped = min(max(height.rounded(), ViewerDeckView.minBottomToolsHeight), maxHeight)
        guard clamped != deck.currentBottomToolsHeight else { return }
        deck.currentBottomToolsHeight = clamped
        guard !isDocked else {
            row.needsLayout = true
            return
        }
        let origin = panel.frame.origin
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
        if isDocked {
            row.toolsPlacement = (wantsTools && !multi) ? .bottom : .hidden
            deck.showsBottomTools = wantsTools && multi
            row.needsLayout = true
            refreshTitleControls()
            return
        }
        row.toolsPlacement = (wantsTools && !multi) ? .trailing : .hidden
        deck.showsBottomTools = wantsTools && multi
        fit()
        keepFrame()
        refreshTitleControls()
    }

    /// What happens to a finished movie: by default the person is asked where to keep it.
    /// Tests replace it so no save panel opens.
    var offerRecording: @MainActor (URL) -> Void = ViewerPanelController.saveRecording

    /// Asks where to keep a finished movie, in a window of its own (the Viewer is too narrow
    /// to hold a save sheet, and an attached one sits in the editor's sidebar).
    static func saveRecording(_ movie: URL) {
        let save = NSSavePanel()
        save.allowedContentTypes = [.quickTimeMovie]
        save.nameFieldStringValue = "Prototype.mov"
        save.begin { response in
            if response == .OK, let destination = save.url {
                do {
                    try exportRecording(from: movie, to: destination)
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

    /// Starts a recording, or stops the one in progress and asks where to keep it.
    func toggleRecording() {
        if viewer.isRecording {
            store.isRecording = false
            Task { @MainActor [viewer] in
                let movie = await viewer.stopRecording()
                self.syncResizable()
                // The row may change again: what waited on the recording is shown now.
                if let waiting = self.waitingSlots {
                    self.waitingSlots = nil
                    self.setSlots(waiting)
                }
                self.applyTools()
                self.syncScreenHandles()
                // Attached, the prototype held its size for the movie; it fits its pane again.
                self.row.needsLayout = true
                guard let movie else {
                    Self.alert("Could not finish the recording", "The movie could not be written.")
                    return
                }
                self.offerRecording(movie)
            }
        } else {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("Recording-\(UUID().uuidString.prefix(8)).mov")
            do {
                try viewer.startRecording(to: url)
                store.isRecording = true
                syncResizable()
                syncScreenHandles()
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
        dockStage = nil
        row.removeFromSuperview()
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
    /// the Viewer's Resizable mode, floating and alone (a row of variations or a docked sidebar
    /// keeps its proportions without editing the screen), and no component is open (its preview
    /// is not the screen). A recording keeps the size it began with.
    private var isResizable: Bool {
        store.fullDocument.resizable && !isDocked && store.scope == nil && deck.slotIDs.isEmpty && !viewer.isRecording
    }

    /// Whether the docked screen has handles to resize it inside its pane: the document is in
    /// the Viewer's Resizable mode, attached and alone, no component is open and nothing is
    /// being recorded. The pane keeps its size; only the screen changes.
    var resizesDockedScreen: Bool {
        store.fullDocument.resizable && isDocked && store.scope == nil && deck.slotIDs.isEmpty && !viewer.isRecording
    }

    /// Shows or hides the docked screen's handles. Settled after anything that decides
    /// `resizesDockedScreen` changes: the deck's slots, a recording starting or ending, an update.
    private func syncScreenHandles() {
        row.resizesScreen = resizesDockedScreen
    }

    /// A drag of the docked screen's handles: the screen takes the size, live, and the drag
    /// is one undo step (`endScreenResize` when it ends).
    func resizeDockedScreen(to size: Size2) {
        guard resizesDockedScreen else { return }
        store.resizeScreen(to: size, live: true)
        let whole = store.fullDocument.screen.value(.size).sizeValue
        guard whole != artboardSize else { return }
        // Resolved and laid out at its new size in this step: waiting for the next frame would
        // show the old screen stretched to the new frame first, and the drag would wobble.
        viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
        viewer.resolveNow()
        artboardSize = whole
        applyAspect(resize: false)
        row.layoutSubtreeIfNeeded()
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
    private func applyAspect(resize: Bool, width keptWidth: CGFloat? = nil) {
        // The cell's width, not its Viewer's: framed, the Viewer is only the screen inside the
        // phone, and taking its width would shrink the window each time the frame turns on or off.
        let current = keptWidth ?? deck.documentCellWidth
        let width = current > 0 ? current : 300
        deck.documentShape = artboardSize.width / artboardSize.height
        if isDocked {
            row.needsLayout = true
            return
        }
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
        guard !isDocked else {
            row.needsLayout = true
            return
        }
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
        // `store.isRecording` goes false at once, so a second pass before the movie is closed
        // (the dock's own detach callback) stops nothing more.
        if !store.showsViewer, viewer.isRecording, store.isRecording { toggleRecording() }
        if isDocked {
            if panel.isVisible { panel.orderOut(nil) }
            let hostReady: Bool
            if let host {
                hostReady = host.isVisible && !host.isMiniaturized && !NSApp.isHidden
            } else {
                hostReady = dockStage?.window != nil
            }
            let mounted = row.superview === dockStage && dockStage?.window != nil
            // Put out of sight by the person (another tab, the sidebar closed, the pane gone):
            // the recording ends rather than filming a paused prototype. `store.isRecording`
            // goes false at once, so a second pass before the movie is closed stops nothing.
            if viewer.isRecording, store.isRecording, !(dockVisible && mounted) { toggleRecording() }
            let active = wantsShown && dockVisible && mounted && hostReady
            deck.setActive(active)
            return
        }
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

/// What the Viewer holds: the row of prototypes, and the design tools (`ToolsPanelView`).
/// In a floating window, solo tools sit to the right of the prototype (and multi-slot tools
/// sit along the bottom of each cell). When docked inside the editor window's right pane,
/// solo tools sit in a full-width resizable tray below the aspect-ratio-fitted prototype.
final class ViewerRowView: NSView {
    enum ToolsPlacement: Equatable {
        case hidden
        case trailing
        case bottom
    }

    let deck: ViewerDeckView
    let tools: NSView
    /// Subtle hairline border + soft shadow behind the centered prototype when docked.
    private let deckBackdrop = NSView()
    /// An interactive hairline between the prototype and the right-side tools column (floating).
    private let divider = ToolsResizeDivider(axis: .vertical)
    /// An interactive hairline between the prototype stage and the bottom tools tray (docked).
    private let bottomDivider = ToolsResizeDivider(axis: .horizontal)
    static let toolsWidth: CGFloat = 280
    static let minToolsWidth: CGFloat = 240
    static let maxToolsWidth: CGFloat = 420
    static let dockedToolsHeight: CGFloat = 286
    static let minDockedToolsHeight: CGFloat = 160

    var onToolsWidthChange: ((CGFloat) -> Void)?
    /// The docked screen's edges and corners in Resizable mode (`resizesScreen`).
    let screenHandles = DockedScreenHandles()

    /// Whether the docked screen shows handles to resize it inside the pane.
    var resizesScreen = false {
        didSet {
            guard resizesScreen != oldValue else { return }
            place()
        }
    }

    /// Display corner radius of the active device template in screen points (e.g. 62 pt for
    /// iPhone 18 Pro), scaled proportionally to the docked prototype frame.
    var screenCornerRadius: CGFloat = 0 {
        didSet {
            guard screenCornerRadius != oldValue else { return }
            place()
        }
    }

    /// Whether this row is currently hosted inside a docked sidebar stage rather than the
    /// floating Viewer panel.
    var isDocked = false {
        didSet {
            guard isDocked != oldValue else { return }
            deckBackdrop.isHidden = !isDocked
            updateBackdropAppearance()
            place()
        }
    }

    /// Current width of the right-side tools column when `toolsPlacement == .trailing`.
    var currentToolsWidth: CGFloat = ViewerRowView.toolsWidth {
        didSet {
            let clamped = min(max(currentToolsWidth.rounded(), Self.minToolsWidth), Self.maxToolsWidth)
            if currentToolsWidth != clamped { currentToolsWidth = clamped }
            guard currentToolsWidth != oldValue else { return }
            place()
        }
    }

    /// Current height of the full-width bottom tools tray when `toolsPlacement == .bottom`.
    var currentDockedToolsHeight: CGFloat = ViewerRowView.dockedToolsHeight {
        didSet {
            let maxAllowed = max(Self.minDockedToolsHeight, (bounds.height * 0.55).rounded())
            let clamped = min(max(currentDockedToolsHeight.rounded(), Self.minDockedToolsHeight), maxAllowed)
            if currentDockedToolsHeight != clamped { currentDockedToolsHeight = clamped }
            guard currentDockedToolsHeight != oldValue else { return }
            place()
        }
    }

    var toolsPlacement: ToolsPlacement = .hidden {
        didSet {
            guard toolsPlacement != oldValue else { return }
            tools.isHidden = toolsPlacement == .hidden
            divider.isHidden = toolsPlacement != .trailing
            bottomDivider.isHidden = toolsPlacement != .bottom
            place()
        }
    }

    /// Legacy convenience accessor for the floating right-side tools column.
    var showsTools: Bool {
        get { toolsPlacement == .trailing }
        set { toolsPlacement = newValue ? .trailing : .hidden }
    }

    private var activeToolsWidth: CGFloat { toolsPlacement == .trailing ? currentToolsWidth : 0 }

    init(deck: ViewerDeckView, tools: NSView) {
        self.deck = deck
        self.tools = tools
        super.init(frame: .zero)
        deckBackdrop.wantsLayer = true
        deckBackdrop.isHidden = true
        tools.isHidden = true
        divider.isHidden = true
        bottomDivider.isHidden = true
        divider.onDrag = { [weak self] delta in
            guard let self else { return }
            // Dragging the divider left widens the right-side tools column.
            let next = min(max((self.currentToolsWidth - delta).rounded(), Self.minToolsWidth), Self.maxToolsWidth)
            guard next != self.currentToolsWidth else { return }
            self.onToolsWidthChange?(next)
        }
        bottomDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            // Dragging the horizontal divider upward grows the bottom tools tray.
            let maxAllowed = max(Self.minDockedToolsHeight, (self.bounds.height * 0.55).rounded())
            let next = min(max((self.currentDockedToolsHeight + delta).rounded(), Self.minDockedToolsHeight), maxAllowed)
            guard next != self.currentDockedToolsHeight else { return }
            self.currentDockedToolsHeight = next
        }
        addSubview(deckBackdrop)
        addSubview(deck)
        addSubview(screenHandles)
        addSubview(tools)
        addSubview(divider)
        addSubview(bottomDivider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func contentSize(prototypeHeight height: CGFloat) -> NSSize {
        let size = deck.contentSize(prototypeHeight: height)
        return NSSize(width: size.width + activeToolsWidth, height: size.height)
    }

    func prototypeHeight(forContentHeight height: CGFloat) -> CGFloat { deck.prototypeHeight(forContentHeight: height) }

    func prototypeHeight(forContentWidth width: CGFloat) -> CGFloat { deck.prototypeHeight(forContentWidth: width - activeToolsWidth) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackdropAppearance()
    }

    private func updateBackdropAppearance() {
        guard isDocked, let layer = deckBackdrop.layer else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.black.withAlphaComponent(isDark ? 0.25 : 0.05).cgColor
            layer.borderWidth = 1
            layer.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.11)
                : NSColor.black.withAlphaComponent(0.11)).cgColor
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = isDark ? 0.42 : 0.14
            layer.shadowRadius = isDark ? 20 : 14
            layer.shadowOffset = CGSize(width: 0, height: -5)
        }
    }

    // Placed as soon as the window resizes, as the deck was when it filled the window.
    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        let hit = ToolsResizeDivider.hitThickness
        let hasFramed = deck.hasFramedCell
        if isDocked {
            let maxTools = max(Self.minDockedToolsHeight, (bounds.height * 0.55).rounded())
            let bottomHeight: CGFloat = toolsPlacement == .bottom
                ? min(max(currentDockedToolsHeight, Self.minDockedToolsHeight), maxTools)
                : 0
            let stageRect = NSRect(x: 0, y: bottomHeight, width: bounds.width, height: max(bounds.height - bottomHeight, 1))
            let padX: CGFloat = hasFramed ? 8 : 18
            let padY: CGFloat = hasFramed ? 8 : 16
            let available = NSRect(
                x: stageRect.minX + padX,
                y: stageRect.minY + padY,
                width: max(stageRect.width - padX * 2, 1),
                height: max(stageRect.height - padY * 2, 1)
            )
            var fittedSize: NSSize
            // The scale a drag of the screen's handles keeps, while the stage stays the size it
            // was taken on and the screen still fits it; otherwise the screen is fitted again.
            let screenPoints = deck.documentViewer.host.screenSize
            var pinned: NSSize?
            if resizesScreen, deck.slotIDs.isEmpty, !hasFramed, let scale = screenHandles.pinnedScale {
                let size = NSSize(width: screenPoints.width * scale, height: screenPoints.height * scale)
                if screenHandles.pinnedLimit == available.size,
                   size.width <= available.width + 0.5, size.height <= available.height + 0.5 {
                    pinned = size
                } else if !screenHandles.isDragging {
                    screenHandles.pinnedScale = nil
                }
            } else if !screenHandles.isDragging {
                screenHandles.pinnedScale = nil
            }
            if let pinned {
                fittedSize = pinned
            } else if deck.slotIDs.isEmpty {
                let shape = max(deck.documentShape, 0.01)
                let screenHeight = deck.documentViewer.host.screenSize.height
                let maxScaleHeight: CGFloat = hasFramed
                    ? CGFloat(PhoneFrameMetrics.stageHeight)
                    : (screenHeight > 0 ? screenHeight : available.height)
                let height = max(min(available.height, available.width / shape, maxScaleHeight), 1)
                fittedSize = NSSize(width: max((height * shape).rounded(), 1), height: max(height.rounded(), 1))
            } else {
                // Variations take whichever grid draws them largest in the pane: two by two
                // in a tall, narrow one, one row in a wide one.
                let grid = deck.bestGrid(in: available.size)
                if !deck.documentViewer.isRecording { deck.grid = grid }
                fittedSize = deck.contentSize(prototypeHeight: grid.prototypeHeight, columns: grid.columns)
            }
            // A movie keeps the size it began with: while recording, the prototype holds its
            // size and only re-centres as the window, the pane or the tools tray changes.
            if deck.documentViewer.isRecording, deck.frame.width > 1, deck.frame.height > 1 {
                fittedSize = deck.frame.size
            }
            // Centred to the pixel, not the point: a screen resized by its handles grows by one
            // point at a time, and rounding its half to whole points would shake it sideways.
            let deckFrame = backingAlignedRect(NSRect(
                x: stageRect.minX + (stageRect.width - fittedSize.width) / 2,
                y: stageRect.minY + (stageRect.height - fittedSize.height) / 2,
                width: fittedSize.width, height: fittedSize.height
            ), options: .alignAllEdgesNearest)
            deck.frame = deckFrame
            if hasFramed {
                // Each framed cell renders its own 3D titanium hardware chassis and dynamic shadow.
                deck.layer?.cornerRadius = 0
                deck.layer?.masksToBounds = false
                deckBackdrop.isHidden = true
            } else {
                let displayCorner: CGFloat
                // Variations with their tools trays: the row is rounded as the trays are, so the
                // hairline around it follows their corners instead of boxing them in square.
                let rowCorner: CGFloat = deck.showsBottomTools ? DeckCellToolsTray.corner : 0
                if deck.slotIDs.isEmpty, screenCornerRadius > 0 {
                    let screenHeight = deck.documentViewer.host.screenSize.height
                    let scale = screenHeight > 0 ? (fittedSize.height / screenHeight) : 1
                    displayCorner = screenCornerRadius * scale
                } else {
                    displayCorner = 0
                }
                let corner = max(displayCorner, rowCorner)
                deck.layer?.cornerCurve = .continuous
                deck.layer?.cornerRadius = corner
                deck.layer?.masksToBounds = corner > 0
                deck.documentViewer.screenCornerRadius = displayCorner
                deckBackdrop.frame = deckFrame.insetBy(dx: -1, dy: -1)
                deckBackdrop.layer?.cornerCurve = .continuous
                deckBackdrop.layer?.cornerRadius = corner > 0 ? corner + 1 : 0
                deckBackdrop.isHidden = false
                updateBackdropAppearance()
            }
            let handles = resizesScreen && deck.slotIDs.isEmpty && !hasFramed && !deck.documentViewer.isRecording
            screenHandles.isHidden = !handles
            if handles {
                screenHandles.frame = stageRect
                screenHandles.limit = available.size
                let screen = deck.documentViewer.host.screenSize
                screenHandles.screenSize = Size2(width: Double(screen.width), height: Double(screen.height))
                screenHandles.screenFrame = deckFrame.offsetBy(dx: -stageRect.minX, dy: -stageRect.minY)
            }
            tools.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bottomHeight)
            bottomDivider.frame = NSRect(x: 0, y: bottomHeight - hit / 2, width: bounds.width, height: hit)
            return
        }
        deck.grid = nil
        screenHandles.isHidden = true
        deck.layer?.cornerRadius = 0
        deck.layer?.masksToBounds = false
        if !hasFramed { deck.documentViewer.screenCornerRadius = 0 }
        deckBackdrop.layer?.cornerRadius = 0
        deckBackdrop.isHidden = true
        let width = max(bounds.width - activeToolsWidth, 1)
        deck.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        tools.frame = NSRect(x: width, y: 0, width: activeToolsWidth, height: bounds.height)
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
            // Subtle center grip pill so the resizable boundary above the bottom tools tray
            // is immediately discoverable without adding visual clutter.
            let gripWidth: CGFloat = min(30, max(bounds.width * 0.12, 18))
            let gripHeight: CGFloat = 3
            let gripRect = NSRect(
                x: ((bounds.width - gripWidth) / 2).rounded(),
                y: ((bounds.height - gripHeight) / 2).rounded(),
                width: gripWidth,
                height: gripHeight
            )
            let gripColor: NSColor = dragging
                ? NSColor.controlAccentColor.withAlphaComponent(0.85)
                : hovered
                    ? NSColor.controlAccentColor.withAlphaComponent(0.6)
                    : NSColor.tertiaryLabelColor.withAlphaComponent(0.55)
            gripColor.setFill()
            NSBezierPath(roundedRect: gripRect, xRadius: gripHeight / 2, yRadius: gripHeight / 2).fill()
        }
    }
}

/// The controls in the Viewer's floating title bar: mirror touches, 3D tilt, tools toggle,
/// record, restart, and attach to sidebar.
struct ViewerTitleControls: View {
    let store: DocumentStore
    let tiltState: ViewerTiltState
    let toggleTilt: () -> Void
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
            if tiltState.hasFramedPhone {
                Button { toggleTilt() } label: { icon("Rotate in 3D", "rotate.3d") }
                    .foregroundStyle(tiltState.isTiltMode ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .help(tiltState.isTiltMode
                        ? "Drag to orbit the 3D iPhone, double-click to center, or click here to return straight-on"
                        : "Inspect the iPhone in 3D (or right-drag / Control-drag anytime to peek)")
            }
            if tiltState.followsPhone {
                Button { DeviceLink.shared.recenterMotion() } label: { icon("Recenter iPhone Tilt", "scope") }
                    .foregroundStyle(.secondary)
                    .help("Count the iPhone's tilt from how you hold it now")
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
            Button { store.setViewerPlacement(.docked) } label: { icon("Attach to Sidebar", "sidebar.trailing") }
                .disabled(store.isRecording)
                .foregroundStyle(.secondary)
                .help(store.isRecording
                    ? "Finish recording to attach the Viewer to the sidebar"
                    : "Attach the Viewer to the editor sidebar (Shift-Option-Command-V)")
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

/// Lazily owns the single `ViewerPanelController` shared between the floating Viewer panel
/// and docked Viewer panes inside `EditorView`, so reparenting preserves the live prototype.
@MainActor
@Observable
final class ViewerSession {
    @ObservationIgnored private(set) var controller: ViewerPanelController?
    let tiltState = ViewerTiltState()

    func ensureController(store: DocumentStore, keys: ExtensionKeys?) -> ViewerPanelController {
        if let controller { return controller }
        let created = ViewerPanelController(store: store, keys: keys, tiltState: tiltState)
        controller = created
        return created
    }

    func close() {
        controller?.close()
        controller = nil
    }
}

/// Adaptive stage container inside the editor window that hosts the live `ViewerRowView`
/// when the Viewer is attached.
final class DockedViewerStageView: NSView {
    private weak var mountedRow: ViewerRowView?
    var onWindowChange: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func mount(_ row: ViewerRowView) {
        mountedRow = row
        if row.superview !== self {
            addSubview(row)
        }
        row.frame = bounds
        row.autoresizingMask = [.width, .height]
        row.needsLayout = true
    }

    override func layout() {
        super.layout()
        if let row = mountedRow, row.superview === self {
            row.frame = bounds
        }
    }

    /// SwiftUI may take this stage out of the window before it dismantles it (a sidebar tab
    /// switched, the sidebar closed, the mode changed). The row's Viewers must take that as a
    /// move, not as the Viewer going away for good: what is out of sight is quieted by the
    /// controller (`setActive(false)`), but answers in flight, recordings by AI patches and
    /// the hardware are not torn down. The mark lasts until the move is over.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow == nil, window != nil, let row = mountedRow, row.superview === self else { return }
        let viewers = row.deck.viewers
        for viewer in viewers { viewer.isReparenting = true }
        DispatchQueue.main.async {
            for viewer in viewers { viewer.isReparenting = false }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateAppearance()
        onWindowChange?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        guard let layer else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = isDark
                ? NSColor(white: 0.11, alpha: 1).cgColor
                : NSColor.underPageBackgroundColor.cgColor
        }
    }
}

/// Mounts the shared `ViewerPanelController`'s live `ViewerRowView` inside SwiftUI when docked.
struct DockedViewerHost: NSViewRepresentable {
    let store: DocumentStore
    let session: ViewerSession
    let extensions: ExtensionStore

    final class Coordinator {
        weak var controller: ViewerPanelController?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DockedViewerStageView {
        let stage = DockedViewerStageView()
        let controller = session.ensureController(store: store, keys: extensions.keys)
        context.coordinator.controller = controller
        stage.onWindowChange = { [weak controller, weak stage] in
            guard let controller, let stage else { return }
            controller.dockWindowChanged(stage)
        }
        controller.attachDock(stage)
        return stage
    }

    func updateNSView(_ stage: DockedViewerStageView, context: Context) {
        let controller = session.ensureController(store: store, keys: extensions.keys)
        context.coordinator.controller = controller
        controller.attachDock(stage)
    }

    static func dismantleNSView(_ stage: DockedViewerStageView, coordinator: Coordinator) {
        coordinator.controller?.detachDock(stage)
    }
}

/// Compact Viewer action controls shared between Design mode's docked Viewer header and
/// Agent mode's right sidebar header.
struct DockedViewerControls: View {
    let store: DocumentStore
    let session: ViewerSession
    var showsClose = false
    @AppStorage(ViewerView.mirrorsTouchesKey) private var mirrorsTouches = true

    var body: some View {
        HStack(spacing: 2) {
            if !store.viewerDeck.slots.isEmpty {
                DockedControlButton(
                    label: "Mirror Touches",
                    symbol: mirrorsTouches ? "hand.tap.fill" : "hand.tap",
                    isActive: mirrorsTouches
                ) {
                    mirrorsTouches.toggle()
                    if !mirrorsTouches { store.viewerDeck.mirror.letGo() }
                }
                .help(mirrorsTouches
                    ? "Touches are mirrored across prototypes. Click to touch one at a time."
                    : "Mirror touches across prototypes")
            }
            if session.tiltState.hasFramedPhone {
                DockedControlButton(
                    label: session.tiltState.isTiltMode ? "Exit 3D Inspect" : "Rotate in 3D",
                    symbol: "rotate.3d",
                    isActive: session.tiltState.isTiltMode
                ) {
                    session.controller?.toggleTiltMode()
                }
                .help(session.tiltState.isTiltMode
                    ? "Drag to orbit the 3D iPhone, double-click to center, or click here to return straight-on"
                    : "Inspect the iPhone in 3D (or right-drag / Control-drag anytime to peek)")
            }
            if session.tiltState.followsPhone {
                DockedControlButton(label: "Recenter iPhone Tilt", symbol: "scope", isActive: false) {
                    DeviceLink.shared.recenterMotion()
                }
                .help("Count the iPhone's tilt from how you hold it now")
            }
            if ToolsPanelView.hasAnyControls(store) {
                DockedControlButton(
                    label: store.showsTools ? "Hide Tools" : "Show Tools",
                    symbol: "slider.horizontal.3",
                    isActive: store.showsTools
                ) {
                    store.showsTools.toggle()
                }
                .help(store.showsTools ? "Hide design tools" : "Show design tools below the Viewer")
            }
            DockedControlButton(
                label: store.isRecording ? "Stop Recording" : "Record",
                symbol: store.isRecording ? "stop.circle.fill" : "record.circle",
                tint: store.isRecording ? .red : nil
            ) {
                session.controller?.toggleRecording()
            }
            .help(store.isRecording ? "Stop and save the recording" : "Record the prototype as a movie")
            DockedControlButton(
                label: "Restart",
                symbol: "arrow.counterclockwise"
            ) {
                store.restartPrototype()
            }
            .help("Restart the prototype (Command-R)")

            Rectangle()
                .fill(AssistantStyle.subtleLine)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 4)

            DockedControlButton(
                label: "Detach Viewer",
                symbol: "pip.exit",
                isDisabled: store.isRecording
            ) {
                store.setViewerPlacement(.floating)
            }
            .help(store.isRecording
                ? "Finish recording to detach the Viewer"
                : "Detach Viewer into a floating window (Shift-Option-Command-V)")

            if showsClose {
                DockedControlButton(
                    label: "Hide Viewer",
                    symbol: "xmark",
                    iconSize: 10.5,
                    weight: .semibold
                ) {
                    store.setViewerVisible(false)
                }
                .help("Hide Viewer (Option-Command-V)")
            }
        }
    }
}

/// Subtle hover-plated icon button used in docked Viewer and Agent right sidebar headers.
struct DockedControlButton: View {
    let label: String
    let symbol: String
    var iconSize: CGFloat = 11.5
    var weight: Font.Weight = .medium
    var isActive = false
    var tint: Color?
    var isDisabled = false
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: weight))
                .foregroundStyle(foreground)
                .frame(width: 25, height: 25)
                .background(
                    backgroundFill,
                    in: .rect(cornerRadius: 6, style: .continuous)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(label)
    }

    private var foreground: AnyShapeStyle {
        if let tint { return AnyShapeStyle(tint) }
        if isActive { return AnyShapeStyle(.tint) }
        return AnyShapeStyle(isHovered ? AssistantStyle.text : AssistantStyle.dim)
    }

    private var backgroundFill: Color {
        if isActive { return AssistantStyle.accentSoft }
        if isHovered, !isDisabled { return AssistantStyle.raised }
        return .clear
    }
}

/// Docked Viewer pane mounted alongside the patch graph/canvas and Inspector in Design mode.
struct DockedViewerPane: View {
    let store: DocumentStore
    let session: ViewerSession
    let extensions: ExtensionStore

    private var deviceBadge: String {
        switch ViewerMode(store.fullDocument) {
        case .device(let template): return template.name
        case .resizable: return "Resizable"
        case .custom:
            let size = store.document.screen.value(.size).sizeValue
            return "\(size.width.whole)×\(size.height.whole)"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text("Viewer")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(AssistantStyle.text)
                    .lineLimit(1)
                if store.scope == nil {
                    Text(deviceBadge)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AssistantStyle.faint)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                DockedViewerControls(store: store, session: session, showsClose: true)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(Color(nsColor: .windowBackgroundColor))
            Rectangle()
                .fill(AssistantStyle.subtleLine)
                .frame(height: 1)
            DockedViewerHost(store: store, session: session, extensions: extensions)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Ties a Viewer controller to the document window this view sits in, coordinating floating
/// panel visibility and docked stage attachment.
struct ViewerWindowBridge: NSViewRepresentable {
    let store: DocumentStore
    let session: ViewerSession
    let document: PaperModel.Document
    let restartToken: Int
    let shown: Bool
    var slots: [ViewerSlot] = []
    var keys: ExtensionKeys?
    /// Whether the design tools show beside or below the prototype.
    var tools = false
    /// The views the control under the pointer changes.
    var highlight: Set<LayerID> = []
    /// Whether the Viewer is attached inside the editor window.
    var docked = false
    /// Whether the docked Viewer container is currently visible (not behind another tab).
    var dockVisible = false
    /// Whether an agent is actively building or modifying the document itself.
    var isWorking = false
    /// Whether iPhone 18 Pro prototypes render inside the 3D hardware chassis.
    var showsDeviceFrame = ViewerFrameSettings.showsDeviceFrame
    /// Whether the 3D iPhone 18 Pro chassis overlays the Dynamic Island hardware cutout.
    var showsDynamicIsland = ViewerFrameSettings.showsDynamicIsland
    var showsGPUTiming = false

    final class Anchor: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    func makeCoordinator() -> ViewerSession { session }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        let controller = session.ensureController(store: store, keys: keys)
        anchor.onWindow = { [weak controller] window in controller?.hostChanged(window) }
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        let controller = session.ensureController(store: store, keys: keys)
        controller.update(
            document: document, restartToken: restartToken, shown: shown, slots: slots,
            tools: tools, highlight: highlight, docked: docked, dockVisible: dockVisible,
            isWorking: isWorking, showsDeviceFrame: showsDeviceFrame, showsDynamicIsland: showsDynamicIsland,
            showsGPUTiming: showsGPUTiming
        )
    }

    static func dismantleNSView(_ anchor: Anchor, coordinator: ViewerSession) {
        coordinator.close()
    }
}
