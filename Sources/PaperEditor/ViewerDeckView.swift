import AppKit
import PaperEngine
import PaperModel
import SwiftUI

/// What the Viewer's window shows: the document's prototype, and beside it one cell for
/// each slot of the document's `ViewerDeck`, every one a running Viewer of its own. With
/// no slots it is the document's Viewer and nothing else.
///
/// Every prototype is drawn at the same height, so the row's width follows from its
/// height: `contentSize(prototypeHeight:)` is what the window is sized by.
final class ViewerDeckView: NSView {
    /// The space between two prototypes.
    static let gap: CGFloat = 8
    /// The bar above each prototype that says which it is, once there is more than one.
    static let captionHeight: CGFloat = 28

    /// The document's own Viewer: the first cell, always there.
    let documentViewer: ViewerView
    private let documentCell: ViewerDeckCell
    private var slotCells: [ViewerDeckCell] = []
    private let mirror: TouchMirror
    private var isActive = false
    /// Off for a row that is only drawn as a picture: its prototypes send nothing.
    var sendsRequests = true
    /// Called when a prototype's screen changed shape, so the window is fitted again.
    var onShapeChange: (() -> Void)?
    /// Called when the person closes a slot from its caption.
    var onClose: ((String) -> Void)?
    /// Given to each slot's Viewer, as the document's has it.
    var keyLookup: (@Sendable (_ extensionID: String, _ secret: ExtensionManifest.Secret) -> String?)?

    init(documentViewer: ViewerView, mirror: TouchMirror) {
        self.documentViewer = documentViewer
        self.mirror = mirror
        documentCell = ViewerDeckCell(id: nil, viewer: documentViewer)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = ViewerView.backdrop
        addSubview(documentCell)
        mirror.join(documentViewer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var cells: [ViewerDeckCell] { [documentCell] + slotCells }

    /// Every Viewer in the row, the document's first.
    var viewers: [ViewerView] { cells.map(\.viewer) }

    /// The ids of the slots shown, in order.
    var slotIDs: [String] { slotCells.compactMap(\.id) }

    /// The Viewer running a slot.
    func viewer(of id: String) -> ViewerView? { slotCells.first { $0.id == id }?.viewer }

    private var showsCaptions: Bool { !slotCells.isEmpty }

    /// The shape of the document's screen: width over height.
    var documentShape: CGFloat {
        get { documentCell.shape }
        set {
            documentCell.shape = newValue
            needsLayout = true
        }
    }

    /// Makes the cells match `slots`: a Viewer starts for each new one, one that is gone
    /// stops, and those that stay keep running. Returns whether the row changed.
    @discardableResult
    func setSlots(_ slots: [ViewerSlot]) -> Bool {
        let before = slotCells.map { ObjectIdentifier($0) }
        var kept: [ViewerDeckCell] = []
        for slot in slots {
            if let cell = slotCells.first(where: { $0.id == slot.id && $0.store === slot.store }) {
                kept.append(cell)
            } else {
                // One camera and one microphone: they are the document's prototype's. The
                // microphone is refused from the first frame, which runs as the Viewer is made.
                let viewer = ViewerView(store: slot.store, sendsRequests: sendsRequests, usesMicrophone: false)
                viewer.fillsWindow = true
                viewer.keyLookup = keyLookup
                viewer.usesDevice = false
                viewer.setActive(isActive)
                let cell = ViewerDeckCell(id: slot.id, viewer: viewer)
                cell.follow(slot.store) { [weak self] in
                    self?.needsLayout = true
                    self?.onShapeChange?()
                }
                addSubview(cell)
                mirror.join(viewer)
                kept.append(cell)
            }
        }
        for cell in slotCells where !kept.contains(where: { $0 === cell }) {
            mirror.leave(cell.viewer)
            cell.viewer.stop()
            cell.removeFromSuperview()
        }
        slotCells = kept
        documentCell.caption = showsCaptions ? ViewerSlotCaption(title: "Document") : nil
        for (cell, slot) in zip(slotCells, slots) {
            let id = slot.id
            cell.caption = ViewerSlotCaption(title: slot.title, slot: slot) { [weak self] in self?.onClose?(id) }
        }
        needsLayout = true
        return before != slotCells.map { ObjectIdentifier($0) }
    }

    /// Runs or pauses every prototype, as the window is shown or hidden.
    func setActive(_ active: Bool) {
        isActive = active
        for viewer in viewers { viewer.setActive(active) }
    }

    /// Stops every Viewer for good: the window is closing.
    func stop() {
        for cell in cells {
            mirror.leave(cell.viewer)
            cell.viewer.stop()
        }
    }

    // MARK: Size

    private var shapes: CGFloat { cells.reduce(0) { $0 + $1.shape } }
    private var gaps: CGFloat { Self.gap * CGFloat(cells.count - 1) }
    private var caption: CGFloat { showsCaptions ? Self.captionHeight : 0 }

    /// How large the row is when every prototype is `height` tall.
    func contentSize(prototypeHeight height: CGFloat) -> NSSize {
        NSSize(width: (height * shapes + gaps).rounded(), height: (height + caption).rounded())
    }

    func prototypeHeight(forContentHeight height: CGFloat) -> CGFloat { max(height - caption, 1) }

    func prototypeHeight(forContentWidth width: CGFloat) -> CGFloat { max((width - gaps) / max(shapes, 0.01), 1) }

    override func layout() {
        super.layout()
        // Whatever size the row is given, each prototype gets its share of the width.
        let width = max(bounds.width - gaps, 0)
        let total = max(shapes, 0.01)
        // Edges are rounded, not widths, so no cell collects the others' fractions.
        var x: CGFloat = 0
        for cell in cells {
            let share = width * cell.shape / total
            let left = x.rounded(), right = (x + share).rounded()
            cell.frame = NSRect(x: left, y: 0, width: max(right - left, 0), height: bounds.height)
            x += share + Self.gap
        }
    }
}

/// One prototype of the row: its Viewer, under a caption when the row has several.
final class ViewerDeckCell: NSView {
    /// The slot it shows; nil is the document's own.
    let id: String?
    let viewer: ViewerView
    private(set) weak var store: DocumentStore?
    /// Width over height of its screen.
    var shape: CGFloat = 390.0 / 844.0
    private var captionView: NSHostingView<ViewerSlotCaption>?
    private var isFollowing = false
    private var onShapeChange: (() -> Void)?

    init(id: String?, viewer: ViewerView) {
        self.id = id
        self.viewer = viewer
        super.init(frame: .zero)
        addSubview(viewer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var caption: ViewerSlotCaption? {
        didSet {
            if let caption {
                if let captionView {
                    captionView.rootView = caption
                } else {
                    let view = NSHostingView(rootView: caption)
                    addSubview(view)
                    captionView = view
                }
            } else {
                captionView?.removeFromSuperview()
                captionView = nil
            }
            needsLayout = true
        }
    }

    /// Keeps the Viewer on what `store` holds: its edits reach the prototype as the
    /// document's reach its own through the editor's window.
    func follow(_ store: DocumentStore, onShapeChange: @escaping () -> Void) {
        self.store = store
        self.onShapeChange = onShapeChange
        isFollowing = true
        shape = Self.shape(of: store.runtimeDocument)
        track()
    }

    static func shape(of document: PaperModel.Document) -> CGFloat {
        let size = document.screen.value(.size).sizeValue
        guard size.width > 0, size.height > 0 else { return 390.0 / 844.0 }
        return size.width / size.height
    }

    private func track() {
        guard isFollowing, let store else { return }
        withObservationTracking {
            viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
            let shape = Self.shape(of: store.runtimeDocument)
            if shape != self.shape {
                self.shape = shape
                onShapeChange?()
            }
        } onChange: { [weak self] in
            // Told before the change is made: look once it has been.
            Task { @MainActor in self?.track() }
        }
    }

    /// Stops following: the cell has left the row.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { isFollowing = false }
    }

    override func layout() {
        super.layout()
        let caption = captionView == nil ? 0 : ViewerDeckView.captionHeight
        captionView?.frame = NSRect(x: 0, y: bounds.height - caption, width: bounds.width, height: caption)
        viewer.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - caption, 0))
    }
}

/// The bar above a prototype in the row: which it is, what is happening to it, and what
/// can be done with it.
struct ViewerSlotCaption: View {
    let title: String
    var slot: ViewerSlot?
    var close: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            if slot?.isWorking() == true {
                ProgressView().controlSize(.mini)
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .layoutPriority(1)
            if let status = slot?.status(), !status.isEmpty {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if let action = slot?.action {
                Button(action.title) { action.run() }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!action.isEnabled())
                    .help(action.help)
            }
            if let close {
                Button("Close", systemImage: "xmark") { close() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Take this prototype out of the Viewer. Its card in the chat shows it again.")
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: ViewerDeckView.captionHeight, maxHeight: ViewerDeckView.captionHeight)
        .background(.bar)
    }
}

/// The Viewer's row as a picture, without showing a window: for `papertool` and for
/// looking at what a team's variations look like side by side.
public enum ViewerDeckPicture {
    /// Draws the row of `store`'s Viewer with every prototype `height` points tall. A
    /// `tap` is made on the document's own prototype, as the person would, so with
    /// mirroring on the others show it too; `seconds` is how long they run after it.
    public static func bitmap(
        of store: DocumentStore, height: CGFloat = 560, tap: Point2? = nil, seconds: Double = 0.15
    ) -> NSBitmapImageRep? {
        // A row of its own that sends nothing and mirrors with nothing else: the picture
        // must not reach the network, nor touch a Viewer that is open.
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken, shown: false, slots: store.viewerDeck.slots
        )
        let deck = controller.deckView
        deck.frame = NSRect(origin: .zero, size: deck.contentSize(prototypeHeight: height))
        deck.layoutSubtreeIfNeeded()
        func run(_ time: Double) {
            // Never `Int(aDouble)` on a number from outside; and a picture is not a long wait.
            let frames = (min(max(time.isFinite ? time : 0, 0), 30) * 60).whole
            for _ in 0..<max(frames, 1) {
                for viewer in deck.viewers { viewer.advance(by: 1.0 / 60) }
            }
        }
        run(0.1)
        if let tap {
            deck.documentViewer.tap(at: tap)
            run(seconds)
        }
        // The captions are drawn as views are; each prototype is its Viewer's own layers,
        // which a window that was never shown has not put under the row's.
        guard let bitmap = deck.bitmapImageRepForCachingDisplay(in: deck.bounds) else { return nil }
        deck.cacheDisplay(in: deck.bounds, to: bitmap)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        for viewer in deck.viewers {
            guard let layer = viewer.layer else { continue }
            let frame = viewer.convert(viewer.bounds, to: deck)
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.minY)
            context.clip(to: CGRect(origin: .zero, size: frame.size))
            layer.render(in: context)
            context.restoreGState()
        }
        return bitmap
    }
}
