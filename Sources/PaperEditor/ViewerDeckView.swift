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
    /// Default height of each prototype's bottom tools tray when comparing variations.
    static let bottomToolsHeight: CGFloat = 220
    static let minBottomToolsHeight: CGFloat = 150
    /// Height of a closed tray: the gap above it and its one-line bar.
    static let collapsedToolsHeight: CGFloat = DeckCellToolsTray.gap + DeckCellToolsTray.barHeight
    static let maxBottomToolsHeight: CGFloat = 380

    /// The document's own Viewer: the first cell, always there.
    let documentViewer: ViewerView
    private let documentCell: ViewerDeckCell
    private var slotCells: [ViewerDeckCell] = []
    private let mirror: TouchMirror
    private var isActive = false
    /// Off for a row that is only drawn as a picture: its prototypes send nothing.
    var sendsRequests = true
    /// Off for a row that is only drawn as a picture: no working overlay appears in it.
    var showsWorkingOverlay = true
    /// Called when a prototype's screen changed shape, so the window is fitted again.
    var onShapeChange: (() -> Void)?
    /// Called when the person closes a slot from its caption.
    var onClose: ((String) -> Void)?
    /// Called as the person drags the horizontal divider above the bottom tools trays.
    var onBottomToolsResize: ((CGFloat) -> Void)?
    /// Given to each slot's Viewer, as the document's has it.
    var keyLookup: (@Sendable (_ extensionID: String, _ secret: ExtensionManifest.Secret) -> String?)?

    /// Whether each prototype cell shows its own design tools tray at the bottom.
    var showsBottomTools = false {
        didSet {
            guard showsBottomTools != oldValue else { return }
            syncCellTools()
            needsLayout = true
        }
    }

    /// Current height of the bottom tools trays when `showsBottomTools` is on.
    var currentBottomToolsHeight: CGFloat = ViewerDeckView.bottomToolsHeight {
        didSet {
            let clamped = min(max(currentBottomToolsHeight.rounded(), Self.minBottomToolsHeight), Self.maxBottomToolsHeight)
            if currentBottomToolsHeight != clamped { currentBottomToolsHeight = clamped }
            guard currentBottomToolsHeight != oldValue else { return }
            syncCellTools()
            needsLayout = true
        }
    }

    /// Whether every prototype's tray is open, shared by the row so the trays stay level.
    /// Closed to start: each shows only its bar, and a click on any one opens them all.
    let toolsState = DeckToolsState()

    /// What the trays take up: their full height when open, their bars when closed.
    private var trayHeight: CGFloat {
        guard showsBottomTools else { return 0 }
        return toolsState.isOpen ? currentBottomToolsHeight : Self.collapsedToolsHeight
    }

    /// Drag handle spanning the top edge of the bottom tools trays.
    private let bottomDivider = ToolsResizeDivider(axis: .horizontal)

    init(documentViewer: ViewerView, documentStore: DocumentStore, mirror: TouchMirror) {
        self.documentViewer = documentViewer
        self.mirror = mirror
        documentCell = ViewerDeckCell(id: nil, viewer: documentViewer, documentStore: documentStore)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = ViewerView.backdrop
        toolsState.onChange = { [weak self] in
            guard let self else { return }
            self.syncCellTools()
            self.needsLayout = true
            // The row grows or shrinks by the trays' height: the window is fitted again.
            self.onShapeChange?()
        }
        addSubview(documentCell)
        bottomDivider.isHidden = true
        bottomDivider.onDrag = { [weak self] delta in
            guard let self else { return }
            let next = min(max((self.currentBottomToolsHeight + delta).rounded(), Self.minBottomToolsHeight), Self.maxBottomToolsHeight)
            guard next != self.currentBottomToolsHeight else { return }
            self.onBottomToolsResize?(next)
        }
        addSubview(bottomDivider)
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
                let cell = ViewerDeckCell(id: slot.id, viewer: viewer, documentStore: slot.store)
                cell.follow(slot.store) { [weak self] in
                    self?.needsLayout = true
                    self?.onShapeChange?()
                }
                addSubview(cell, positioned: .below, relativeTo: bottomDivider)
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
            cell.followWorking(showsWorkingOverlay ? slot.isWorking : nil)
        }
        syncCellTools()
        needsLayout = true
        return before != slotCells.map { ObjectIdentifier($0) }
    }

    private func syncCellTools() {
        let height = trayHeight
        for cell in cells {
            cell.toolsState = toolsState
            cell.bottomToolsHeight = height
        }
        // Only an open tray is resized.
        bottomDivider.isHidden = !showsBottomTools || !toolsState.isOpen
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
    private var bottomTools: CGFloat { trayHeight }

    /// How large the row is when every prototype is `height` tall.
    func contentSize(prototypeHeight height: CGFloat) -> NSSize {
        NSSize(width: (height * shapes + gaps).rounded(), height: (height + caption + bottomTools).rounded())
    }

    func prototypeHeight(forContentHeight height: CGFloat) -> CGFloat { max(height - caption - bottomTools, 1) }

    func prototypeHeight(forContentWidth width: CGFloat) -> CGFloat { max((width - gaps) / max(shapes, 0.01), 1) }

    // MARK: Grid

    /// How many prototypes go in each row; nil puts them all in one. The docked stage sets it
    /// from `bestGrid(in:)`, so a tall, narrow pane shows four variations two by two rather
    /// than as a strip of small phones. The floating window keeps one row: it is sized by it.
    var grid: Grid? {
        didSet { if grid != oldValue { needsLayout = true } }
    }

    /// How many prototypes `grid` puts in a row; nil is one row of all of them.
    var columns: Int? { grid?.columns }

    /// A way to arrange the prototypes: so many to a row, each this tall.
    struct Grid: Equatable {
        var columns: Int
        var prototypeHeight: CGFloat
    }

    /// `items` in rows of `columns`, the last row holding what is left.
    static func rows<T>(_ items: [T], columns: Int) -> [[T]] {
        let columns = max(min(columns, items.count), 1)
        return stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
    }

    /// The tallest every prototype can be when `shapes` sit in rows of `columns` inside
    /// `size`, each row adding `chrome` (its captions and tools) to the prototype's height.
    static func prototypeHeight(shapes: [CGFloat], columns: Int, in size: NSSize, chrome: CGFloat) -> CGFloat {
        let rows = rows(shapes, columns: columns)
        guard !rows.isEmpty else { return 1 }
        let byWidth = rows.map { row in
            (size.width - gap * CGFloat(row.count - 1)) / max(row.reduce(0, +), 0.01)
        }.min() ?? 1
        let byHeight = (size.height - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count) - chrome
        return max(min(byWidth, byHeight).rounded(.down), 1)
    }

    /// The column count that draws the prototypes largest in `size`. A tie keeps more to a
    /// row, so a wide space still shows one row.
    static func bestGrid(shapes: [CGFloat], in size: NSSize, chrome: CGFloat) -> Grid {
        var best = Grid(columns: max(shapes.count, 1), prototypeHeight: 0)
        for columns in stride(from: shapes.count, through: 1, by: -1) {
            let height = prototypeHeight(shapes: shapes, columns: columns, in: size, chrome: chrome)
            if height > best.prototypeHeight + 0.5 { best = Grid(columns: columns, prototypeHeight: height) }
        }
        return best
    }

    /// How large the prototypes are in rows of `columns`, each `height` tall.
    static func contentSize(shapes: [CGFloat], columns: Int, prototypeHeight height: CGFloat, chrome: CGFloat) -> NSSize {
        let rows = rows(shapes, columns: columns)
        let width = rows.map { height * $0.reduce(0, +) + gap * CGFloat($0.count - 1) }.max() ?? 0
        let tall = CGFloat(rows.count) * (height + chrome) + gap * CGFloat(max(rows.count - 1, 0))
        // Up, not to the nearest: the grid is then laid out in this size at the very height
        // it was chosen for, with no point lost to rounding.
        return NSSize(width: width.rounded(.up), height: tall.rounded(.up))
    }

    func bestGrid(in size: NSSize) -> Grid {
        Self.bestGrid(shapes: cells.map(\.shape), in: size, chrome: caption + bottomTools)
    }

    func contentSize(prototypeHeight height: CGFloat, columns: Int) -> NSSize {
        Self.contentSize(shapes: cells.map(\.shape), columns: columns, prototypeHeight: height, chrome: caption + bottomTools)
    }

    /// The cells in rows of `columns`, each row centred, the whole centred in the bounds.
    private func layoutGrid(_ grid: Grid) {
        let chrome = caption + bottomTools
        let columns = grid.columns
        // The height the grid was chosen at, unless these bounds are smaller (a movie's frame
        // held while the pane changed).
        let height = min(
            grid.prototypeHeight,
            Self.prototypeHeight(shapes: cells.map(\.shape), columns: columns, in: bounds.size, chrome: chrome)
        )
        let rows = Self.rows(cells, columns: columns)
        let rowHeight = height + chrome
        let total = CGFloat(rows.count) * rowHeight + Self.gap * CGFloat(rows.count - 1)
        var top = ((bounds.height + total) / 2).rounded()
        var bottom = top
        for row in rows {
            let width = height * row.reduce(0) { $0 + $1.shape } + Self.gap * CGFloat(row.count - 1)
            var x = (bounds.width - width) / 2
            let y = (top - rowHeight).rounded()
            for cell in row {
                let left = x.rounded(), right = (x + height * cell.shape).rounded()
                cell.frame = NSRect(x: left, y: y, width: max(right - left, 0), height: top - y)
                x += height * cell.shape + Self.gap
            }
            bottom = y
            top = y - Self.gap
        }
        if showsBottomTools, toolsState.isOpen {
            // The handle sits on the bottom row's trays; every row's trays follow it.
            let hit = ToolsResizeDivider.hitThickness
            bottomDivider.frame = NSRect(x: 0, y: bottom + currentBottomToolsHeight - hit / 2, width: bounds.width, height: hit)
        }
    }

    override func layout() {
        super.layout()
        if let grid, grid.columns < cells.count {
            layoutGrid(grid)
            return
        }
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
        if showsBottomTools, toolsState.isOpen {
            let hit = ToolsResizeDivider.hitThickness
            bottomDivider.frame = NSRect(x: 0, y: currentBottomToolsHeight - hit / 2, width: bounds.width, height: hit)
        }
    }
}

/// One prototype of the row: its Viewer, under a caption when the row has several, and
/// optionally a compact design tools tray along its bottom edge.
final class ViewerDeckCell: NSView {
    /// The slot it shows; nil is the document's own.
    let id: String?
    let viewer: ViewerView
    private(set) weak var store: DocumentStore?
    /// Width over height of its screen.
    var shape: CGFloat = 390.0 / 844.0
    private var captionView: NSHostingView<ViewerSlotCaption>?
    private var toolsView: NSHostingView<DeckCellToolsTray>?
    /// The row's open or closed trays, which this cell's tray shows and toggles.
    var toolsState: DeckToolsState?
    private var isFollowing = false
    private var onShapeChange: (() -> Void)?
    private var workingSource: (() -> Bool)?
    private var workingGeneration = 0
    /// Throttles live viewer rebuilds when a background agent is streaming JSON operations rapidly.
    private var lastUpdateAt: TimeInterval = 0
    private var pendingTrack: Task<Void, Never>?

    /// Height of this cell's bottom tools tray (0 when hidden or solo).
    var bottomToolsHeight: CGFloat = 0 {
        didSet {
            // Hidden rather than removed, so the tray keeps what it remembers (which sections
            // are collapsed) when the tools are turned off and on.
            if bottomToolsHeight > 0, toolsView == nil, let store {
                let host = NSHostingView(rootView: DeckCellToolsTray(store: store, state: toolsState ?? DeckToolsState()))
                // The cell sets its frame: the tray fills that and scrolls inside it, rather
                // than growing to what its controls would like and running past the cell.
                host.sizingOptions = []
                addSubview(host)
                toolsView = host
            }
            toolsView?.isHidden = bottomToolsHeight <= 0
            needsLayout = true
        }
    }

    init(id: String?, viewer: ViewerView, documentStore: DocumentStore? = nil) {
        self.id = id
        self.viewer = viewer
        self.store = documentStore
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
        lastUpdateAt = ProcessInfo.processInfo.systemUptime
        withObservationTracking {
            viewer.update(document: store.runtimeDocument, restartToken: store.restartToken)
            viewer.highlightedLayers = store.toolHighlight?.layers ?? []
            let shape = Self.shape(of: store.runtimeDocument)
            if shape != self.shape {
                self.shape = shape
                onShapeChange?()
            }
        } onChange: { [weak self] in
            // Told before the change is made: look once it has been, coalescing rapid bursts
            // while a transaction (live agent streaming) is held open.
            Task { @MainActor in self?.scheduleTrack() }
        }
    }

    private func scheduleTrack() {
        guard isFollowing, let store else { return }
        if !store.inTransaction {
            pendingTrack?.cancel()
            pendingTrack = nil
            track()
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - lastUpdateAt
        if elapsed >= 0.08 {
            pendingTrack?.cancel()
            pendingTrack = nil
            track()
            return
        }
        guard pendingTrack == nil else { return }
        let wait = max(0.016, 0.08 - elapsed)
        pendingTrack = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.pendingTrack = nil
            self.track()
        }
    }

    /// Follows whether the slot's agent is working, unthrottled, so the working overlay starts
    /// and ends with the agent.
    func followWorking(_ source: (() -> Bool)?) {
        workingGeneration &+= 1
        workingSource = source
        guard source != nil else {
            viewer.isAgentWorking = false
            return
        }
        trackWorking(generation: workingGeneration)
    }

    private func trackWorking(generation: Int) {
        // A newer `followWorking` owns the viewer now: an older observer's queued change must
        // not turn its overlay off.
        guard generation == workingGeneration else { return }
        guard isFollowing, let workingSource else {
            viewer.isAgentWorking = false
            return
        }
        withObservationTracking {
            viewer.isAgentWorking = workingSource()
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackWorking(generation: generation) }
        }
    }

    /// Stops following: the cell has left the row.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            isFollowing = false
            workingGeneration &+= 1
            workingSource = nil
            viewer.isAgentWorking = false
            pendingTrack?.cancel()
            pendingTrack = nil
        }
    }

    override func layout() {
        super.layout()
        let caption = captionView == nil ? 0 : ViewerDeckView.captionHeight
        let tools = toolsView == nil ? 0 : max(bottomToolsHeight, 0)
        captionView?.frame = NSRect(x: 0, y: bounds.height - caption, width: bounds.width, height: caption)
        toolsView?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: tools)
        viewer.frame = NSRect(x: 0, y: tools, width: bounds.width, height: max(bounds.height - caption - tools, 0))
    }
}

/// Whether a row's tools trays are open: one for the whole row, so a click on any tray's
/// bar opens or closes them all and they stay level.
@Observable
final class DeckToolsState {
    var isOpen = false
    @ObservationIgnored var onChange: (() -> Void)?

    func toggle() {
        isOpen.toggle()
        onChange?()
    }
}

/// The bottom tools tray inside a single variation cell: a card under the prototype with a
/// bar that opens and closes it, showing that prototype's own controls when open, or a quiet
/// placeholder so all prototypes stay aligned across the row.
struct DeckCellToolsTray: View {
    let store: DocumentStore
    let state: DeckToolsState

    private var count: Int {
        store.tools.reduce(0) { $0 + $1.controls.count } + store.document.graph.looseControls.count
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            if state.isOpen {
                Divider()
                if ToolsPanelView.hasControls(store) {
                    ToolsPanelView(store: store, compact: true)
                } else {
                    Text("No design tools")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.regularMaterial)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
        // Attached to the bottom of its prototype: square where they meet, rounded below,
        // with a hairline edge, so the tray reads as contained however far its controls scroll.
        .clipShape(Self.shape)
        .overlay { Self.shape.strokeBorder(.separator, lineWidth: 1) }
    }

    private static let shape = UnevenRoundedRectangle(
        bottomLeadingRadius: corner, bottomTrailingRadius: corner, style: .continuous
    )

    /// The tray's one line: what it holds, and a chevron that opens or closes every tray.
    private var bar: some View {
        Button {
            state.toggle()
        } label: {
            // The chevron leads and turns from right to down, as each tool's disclosure
            // inside does, at the same inset: one column of chevrons down the card.
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .rotationEffect(.degrees(state.isOpen ? 90 : 0))
                    .frame(width: 12, alignment: .leading)
                Text("Design Tools")
                    .font(PanelStyle.header)
                if count > 0 {
                    Text("\(count)")
                        .font(PanelStyle.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: Self.barHeight, maxHeight: Self.barHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(state.isOpen ? "Close every prototype's design tools" : "Open every prototype's design tools")
    }

    static let corner: CGFloat = 10
    /// The space between the prototype and its tray: none, the tray hangs from it.
    static let gap: CGFloat = 0
    /// The height of the bar a closed tray shows.
    static let barHeight: CGFloat = 32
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
            // The title gives way before the buttons: a narrow cell (a grid's) shows all of
            // Apply and truncates the name, which the pointer still shows in full.
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .help(title)
            if let status = slot?.status(), !status.isEmpty {
                // Whole or not at all: squeezed beside the title in a narrow cell, a status
                // was cut to a sliver of its first letter.
                ViewThatFits(in: .horizontal) {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
                .help(status)
            }
            Spacer(minLength: 0)
            if let action = slot?.action {
                Button(action.title) { action.run() }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!action.isEnabled())
                    .help(action.help)
                    .fixedSize()
            }
            if let close {
                Button("Close", systemImage: "xmark") { close() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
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
        of store: DocumentStore, height: CGFloat = 560, tap: Point2? = nil, seconds: Double = 0.15, tools: Bool = false,
        toolsOpen: Bool = false
    ) -> NSBitmapImageRep? {
        // A row of its own that sends nothing and mirrors with nothing else: the picture
        // must not reach the network, nor touch a Viewer that is open.
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken, shown: false,
            slots: store.viewerDeck.slots, tools: tools
        )
        if toolsOpen { controller.deckView.toolsState.toggle() }
        let surface: NSView = tools ? controller.rowView : controller.deckView
        let size = tools ? controller.rowView.contentSize(prototypeHeight: height) : controller.deckView.contentSize(prototypeHeight: height)
        surface.frame = NSRect(origin: .zero, size: size)
        surface.layoutSubtreeIfNeeded()
        let deck = controller.deckView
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
        // The captions and tools are drawn as views are; each prototype is its Viewer's own layers,
        // which a window that was never shown has not put under the row's.
        guard let bitmap = surface.bitmapImageRepForCachingDisplay(in: surface.bounds) else { return nil }
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        for viewer in deck.viewers {
            guard let layer = viewer.layer else { continue }
            let frame = viewer.convert(viewer.bounds, to: surface)
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.minY)
            context.clip(to: CGRect(origin: .zero, size: frame.size))
            layer.render(in: context)
            context.restoreGState()
        }
        return bitmap
    }
}
