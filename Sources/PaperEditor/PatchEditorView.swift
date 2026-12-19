import AppKit
import PaperEngine
import PaperModel
import SwiftUI

/// Where the graph is built: patches, cables, and the values flowing through them.
public final class PatchEditorView: NSView, NSTextFieldDelegate {
    private let store: DocumentStore
    private var graph: Graph
    private var selection: Set<NodeID> = []
    private var layouts: [NodeID: PatchLayout] = [:]
    /// Everything upstream of the single selected patch, emphasized so its causes are visible.
    private var trace: (nodes: Set<NodeID>, connections: Set<Connection>)?
    private var highlight: ToolHighlight?

    private var location: DocumentStore.PatchLocation
    private var viewportToRestore: DocumentStore.PatchViewport?
    private var pan = CGPoint(x: 24, y: 24)
    private var zoom: CGFloat = 1
    private var hasFramedContent = false
    private var scopedFocusNodes: Set<NodeID>?
    /// Whether this graph was made to show all of it (Show All Patches opening the Agent
    /// pane): its first framing fits the whole graph, as the command does, instead of
    /// stopping at a readable size.
    private let opensFitted: Bool

    private enum Drag {
        case none
        case moveNodes(start: CGPoint, originals: [NodeID: Point2])
        case marquee(start: CGPoint, current: CGPoint, base: Set<NodeID>)
        /// Dragging a cable out of an output. `rerouting` is the input it was pulled off.
        case cable(source: PortRef, point: CGPoint, rerouting: PortRef?)
        /// Dragging backwards from an empty input toward an output.
        case cableFromInput(input: PortRef, point: CGPoint)
        case scrub(node: NodeID, port: PaperEngine.Port, start: Double, startX: CGFloat, step: Double, moved: Bool)
        case pendingEdit(node: NodeID, port: PaperEngine.Port)
        /// Dragging a comment by its title carries the patches inside it along.
        case moveComment(id: UUID, start: CGPoint, origin: Point2, originals: [NodeID: Point2])
        case resizeComment(id: UUID, start: CGPoint, size: Size2)
        /// The space bar held: a drag moves the graph. In the view's coordinates, since the
        /// graph's own move under the pointer.
        case pan(start: CGPoint, origin: CGPoint)
    }

    static let commentTitleHeight: CGFloat = 28

    private enum Hit {
        case output(PortRef)
        case input(PortRef)
        case value(NodeID, PaperEngine.Port)
        case header(NodeID)
        case body(NodeID)
        case commentTitle(UUID)
        case commentCorner(UUID)
        case empty
    }

    private func frame(of comment: GraphComment) -> CGRect {
        CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height)
    }

    private var searchPort: (ref: PortRef, output: Bool)?
    private var spliceTarget: Connection?
    private var lastSpliceProbe: Connection?
    private var drag: Drag = .none
    private var spaceDown = false
    private var windowObserver: NSObjectProtocol?
    private var lastMouseUp: TimeInterval = 0
    private var pulseTimes: [PortRef: CFTimeInterval] = [:]
    private var fadeScheduled = false
    /// Outputs whose cables were still flashing, moving or fading when last drawn.
    private var fadingSources: Set<PortRef> = []
    /// What each connected output last carried and when that last changed, so a cable can
    /// show its value moving while it is.
    private var lastValues: [PortRef: [Value]] = [:]
    private var changeTimes: [PortRef: CFTimeInterval] = [:]
    /// When each output sent a streak of light down its cables, oldest first.
    private var launches: [PortRef: [CFTimeInterval]] = [:]
    /// How long a cable keeps moving after its value settles, and how long its label stays.
    private static let flowTime: CFTimeInterval = 0.7
    private static let labelTime: CFTimeInterval = 2.4

    /// How live values are drawn without taking the prototype's frames: see `LivePace`.
    private var livePace = LivePace()
    /// What live values have changed on screen since the graph last drew them.
    private var liveDirty = CGRect.null
    private var liveDrawScheduled = false

    private var fieldEditor: NSTextField?
    private var commitEdit: ((String) -> Void)?
    private var colorTarget: (node: NodeID, port: String)?
    private var popover: NSPopover?
    private var lastMouseGraphPoint = CGPoint(x: 60, y: 60)
    /// Whether the pointer is over the graph, for where a paste goes.
    var pointerIsOver = false
    private var gridPicture: (key: GridKey, image: NSImage)?
    private var gridPictureCount = 0
    private var shadowPictures: [String: (image: NSImage, pad: CGFloat)] = [:]
    /// Each view patch's icon, found when the patches are laid out.
    private var viewSymbols: [NodeID: String] = [:]

    public init(store: DocumentStore) {
        self.store = store
        location = store.patchLocation
        graph = store.levelGraph
        opensFitted = store.takeGraphOpensFitted()
        viewportToRestore = opensFitted ? nil : store.patchViewports[location]
        super.init(frame: .zero)
        rebuildLayouts()
        registerForDraggedTypes(ImportedMedia.dragTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        releaseColorPanel()
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver = nil
        if let window {
            store.addFrameObserver(self) { [weak self] in self?.frameDidTick() }
            // A space bar let go of in another window never says so here.
            windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.letGoOfSpace() }
            }
            // ELK loads once the graph is up, so the first agent edit or Tidy does not wait.
            PatchArranger.warmUp()
        } else {
            store.removeFrameObserver(self)
            releaseColorPanel()
            letGoOfSpace()
        }
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { letGoOfSpace() }
        return resigned
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    public override func cursorUpdate(with event: NSEvent) {
        handCursor.set()
    }

    public override func mouseMoved(with event: NSEvent) {
        if spaceDown { handCursor.set() }
        lastMouseGraphPoint = graphPoint(event)
        pointerIsOver = true
    }

    public override func mouseEntered(with event: NSEvent) { pointerIsOver = true }
    public override func mouseExited(with event: NSEvent) { pointerIsOver = false }

    /// The open hand while the space bar is held, the closed one while it drags.
    private var handCursor: NSCursor {
        if case .pan = drag { return .closedHand }
        return spaceDown ? .openHand : .arrow
    }

    /// Forgets that the space bar is held, as when the keyboard goes elsewhere with it down.
    func letGoOfSpace() {
        guard spaceDown else { return }
        spaceDown = false
        if case .pan = drag { return }
        handCursor.set()
    }

    /// Whether the space bar is taken as held: for tests.
    var holdsSpace: Bool { spaceDown }

    // MARK: Updates

    /// What the patches were last laid out from, so an update that changes none of it (a
    /// selection, a drag on the Canvas) does not lay them all out again.
    private var laidOutFrom: (graph: Graph, layers: Layer?, components: [ComponentDefinition], registry: Int)?

    /// `layers` and `components` are what the patches are drawn from besides the graph: view
    /// names and ports, and the ports of components. Without them the patches are laid out
    /// again on every update.
    func update(
        graph: Graph, selection: Set<NodeID>, reveal: NodeID?,
        layers: Layer? = nil, components: [ComponentDefinition] = [], registryRevision: Int = 0,
        highlight: ToolHighlight? = nil, location requested: DocumentStore.PatchLocation? = nil
    ) {
        let destination = requested ?? store.patchLocation
        let navigating = location != destination
        if navigating {
            rememberViewport()
            location = destination
            viewportToRestore = store.patchViewports[location]
            scopedFocusNodes = nil
            hasFramedContent = false
            pan = CGPoint(x: 24, y: 24)
            zoom = 1
        }
        let graphChanged = graph != self.graph
        let selectionChanged = selection != self.selection
        let highlightChanged = highlight != self.highlight
        self.highlight = highlight
        let source = (graph: graph, layers: layers, components: components, registry: registryRevision)
        let relayout = navigating || layers == nil || laidOutFrom.map {
            $0.graph != source.graph || $0.layers != source.layers || $0.components != source.components || $0.registry != source.registry
        } ?? true
        // A color being picked for a patch that was let go of, or that is gone, is let go of too.
        if let target = colorTarget, graph.node(target.node) == nil || (selectionChanged && !selection.contains(target.node)) {
            releaseColorPanel()
        }
        self.graph = graph
        self.selection = selection
        if relayout {
            rebuildLayouts()
            laidOutFrom = layers == nil ? nil : source
        }
        if navigating { frameOnLayout() }
        if graphChanged { forgetValuesOfGoneOutputs() }
        if relayout || selectionChanged || highlightChanged {
            // A control under the pointer in the Tools panel shows what it reaches, as a
            // selected patch shows what drives it.
            if let highlight {
                trace = (highlight.nodes, highlight.connections)
            } else {
                trace = selection.count == 1 ? store.upstream(of: selection.first!) : nil
            }
        }
        if selectionChanged || navigating { searchPort = nil }
        if let reveal, let layout = layouts[reveal] {
            if let found = store.foundPort, found.ref.node == reveal {
                searchPort = found
                store.foundPort = nil
            } else {
                searchPort = nil
            }
            scrollToShow(layout.frame)
            DispatchQueue.main.async { [store] in
                if store.revealNode == reveal { store.revealNode = nil }
            }
        }
        needsDisplay = true
    }

    /// Lets go of what was remembered of outputs whose patch is no longer shown.
    private func forgetValuesOfGoneOutputs() {
        let shown = Set(graph.nodes.map(\.id))
        pulseTimes = pulseTimes.filter { shown.contains($0.key.node) }
        lastValues = lastValues.filter { shown.contains($0.key.node) }
        changeTimes = changeTimes.filter { shown.contains($0.key.node) }
        launches = launches.filter { shown.contains($0.key.node) }
        fadingSources = fadingSources.filter { shown.contains($0.node) }
    }

    /// Where a patch is laid out, and how many inputs it shows: for tests.
    func layoutFrame(of node: NodeID) -> CGRect? { layouts[node]?.frame }
    func shownInputCount(of node: NodeID) -> Int? { layouts[node]?.ports.inputs.count }
    func shownOutputCount(of node: NodeID) -> Int? { layouts[node]?.ports.outputs.count }
    /// Where the graph's origin is in the view: for tests.
    var panOffset: CGPoint {
        get { pan }
        set {
            pan = newValue
            needsDisplay = true
        }
    }

    /// How far the graph is zoomed: for tests.
    var zoomScale: CGFloat { zoom }

    /// The middle of an input's value on its patch, in the view's coordinates: for tests.
    func valuePoint(_ ref: PortRef) -> CGPoint? {
        guard let layout = layouts[ref.node], let index = layout.ports.inputs.firstIndex(where: { $0.id == ref.port }) else { return nil }
        let rect = viewRect(layout.inputValueRect(index))
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    /// How many outputs' values are remembered: for tests.
    var rememberedOutputs: Int { Set(pulseTimes.keys).union(lastValues.keys).union(changeTimes.keys).union(launches.keys).count }

    private func rebuildLayouts() {
        layouts = [:]
        viewSymbols = [:]
        // Looked up once per layout, not on every frame: a view's icon follows its layer.
        var layers: [LayerID: Layer]?
        for node in graph.nodes {
            layouts[node.id] = PatchLayout(node: node, ports: store.visiblePorts(for: node))
            if node.kind == PatchKind.view, node.componentID == nil, let layerID = node.layerID {
                if layers == nil {
                    layers = Dictionary(store.document.screen.flattened.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                }
                if let layer = layers?[layerID] {
                    let holdsViews = !layer.children.isEmpty && layer.id != store.openContainer.id
                    viewSymbols[node.id] = LayerRow.symbol(for: layer, holdsViews: holdsViews)
                }
            }
        }
    }

    public override func layout() {
        super.layout()
        frameOnLayout()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let previous = bounds.size
        super.setFrameSize(newSize)
        // A component or an opened level is framed about its middle, so it keeps its middle
        // as the pane resizes; the document's own graph is framed from its top-left corner.
        if isCentered, hasFramedContent, previous.width > 40, previous.height > 40, newSize.width > 40, newSize.height > 40 {
            pan.x += (newSize.width - previous.width) / 2
            pan.y += (newSize.height - previous.height) / 2
        }
        frameOnLayout()
    }

    /// Whether this level is framed about its middle: inside a component or an opened view.
    private var isCentered: Bool { location.component != nil || location.level != nil }

    /// Keeps where the person left this level, to come back to it. A framing nobody moved
    /// (the graph fitted itself, or an Agent pane focused on what changed) is not kept, so
    /// coming back frames the level as it is then, not as it was.
    func rememberViewport() {
        guard bounds.width > 40, bounds.height > 40, viewportToRestore == nil else { return }
        guard hasFramedContent else {
            store.patchViewports[location] = nil
            return
        }
        let center = CGPoint(x: (bounds.midX - pan.x) / zoom, y: (bounds.midY - pan.y) / zoom)
        store.patchViewports[location] = .init(center: center, zoom: zoom)
    }

    private func frameOnLayout() {
        guard !hasFramedContent, bounds.width > 40, bounds.height > 40 else { return }
        if let saved = viewportToRestore {
            viewportToRestore = nil
            zoom = saved.zoom
            pan = CGPoint(x: bounds.midX - saved.center.x * zoom, y: bounds.midY - saved.center.y * zoom)
            hasFramedContent = true
            needsDisplay = true
        } else if let nodes = scopedFocusNodes {
            frameNodes(nodes)
        } else {
            frameContent(readable: !opensFitted && !isCentered)
        }
    }

    /// Positions the view to frame a specific subset of nodes (used when summoning Patches
    /// from an inline edit card in Agent mode). Falls back to `frameContent(readable: true)`.
    public func frameNodes(_ ids: Set<NodeID>, keepReframingOnResize: Bool = true) {
        viewportToRestore = nil
        scopedFocusNodes = ids
        if keepReframingOnResize { hasFramedContent = false }
        guard bounds.width > 40, bounds.height > 40 else { return }
        let frames = ids.compactMap { layouts[$0]?.frame }
        guard let first = frames.first else {
            frameContent(readable: true)
            return
        }
        let content = frames.dropFirst().reduce(first) { $0.union($1) }
        let topClearance: CGFloat = 64
        let sidePad: CGFloat = 36
        let bottomPad: CGFloat = 36
        let availableWidth = bounds.width - sidePad * 2
        let availableHeight = bounds.height - topClearance - bottomPad
        guard availableWidth > 0, availableHeight > 0 else { return }
        zoom = min(1, max(0.25, min(availableWidth / max(content.width, 1), availableHeight / max(content.height, 1))))
        let centerY = topClearance + availableHeight / 2
        pan = CGPoint(
            x: bounds.midX - content.midX * zoom,
            y: centerY - content.midY * zoom
        )
        needsDisplay = true
    }

    public func clearScopedFocus() {
        scopedFocusNodes = nil
    }

    /// Positions the view so the whole graph is visible, zooming out if it has to.
    ///
    /// `readable` is for framing nobody asked for, such as when a document opens: it never
    /// shrinks patches until their labels are too small to read. A graph too big for that
    /// starts at its top-left corner instead.
    public func frameContent(readable: Bool = false) {
        // A framing asked for now wins over a saved place still waiting for the pane's size.
        viewportToRestore = nil
        let frames = layouts.values.map(\.frame) + graph.comments.map { frame(of: $0) }
        guard let first = frames.first else { return }
        var content = frames.dropFirst().reduce(first) { $0.union($1) }
        // Room for the tails that name what is outside this level: they hang off the
        // left of inputs and the right of outputs.
        let full = store.document.graph
        var tails = (left: false, right: false)
        for holder in full.nodes {
            for port in holder.published ?? [] where layouts[port.inner.node] != nil {
                if port.isOutput { tails.right = true } else { tails.left = true }
            }
        }
        for cable in full.connections {
            let from = layouts[cable.from.node] != nil, to = layouts[cable.to.node] != nil
            if from, !to { tails.right = true }
            if to, !from { tails.left = true }
        }
        let room: CGFloat = 180
        let centered = isCentered
        // A tail on just one side needs room without pulling the patches off center.
        if centered && (tails.left || tails.right) {
            content = content.insetBy(dx: -room, dy: 0)
        } else {
            if tails.left { content.origin.x -= room; content.size.width += room }
            if tails.right { content.size.width += room }
        }
        let available = bounds.insetBy(dx: 28, dy: 28)
        guard available.width > 0, available.height > 0 else { return }
        zoom = min(1, max(readable ? 0.8 : 0.25, min(available.width / content.width, available.height / content.height)))
        if centered {
            pan = CGPoint(x: bounds.midX - content.midX * zoom, y: bounds.midY - content.midY * zoom)
        } else {
            pan = CGPoint(x: 28 - content.minX * zoom, y: 28 - content.minY * zoom)
        }
        needsDisplay = true
    }

    private func scrollToShow(_ frame: CGRect) {
        let visible = CGRect(
            x: -pan.x / zoom, y: -pan.y / zoom, width: bounds.width / zoom, height: bounds.height / zoom
        ).insetBy(dx: 20, dy: 20)
        guard !visible.contains(frame) else { return }
        hasFramedContent = true
        pan = CGPoint(
            x: bounds.width / 2 - frame.midX * zoom,
            y: bounds.height / 2 - frame.midY * zoom
        )
    }

    private var lastProfileDraw: CFTimeInterval?
    private struct TimingLabel: Equatable {
        let text: String
        let level: Int
        init(_ ms: Double) {
            text = ms < 1 ? String(format: "%.0f µs", ms * 1000) : String(format: "%.1f ms", ms)
            level = ms >= 1 ? 2 : ms >= 0.25 ? 1 : 0
        }
    }
    private var timingLabels: [NodeID: TimingLabel] = [:]

    private func refreshTimings(_ runtime: Runtime) {
        var next: [NodeID: TimingLabel] = [:]
        for (id, layout) in layouts {
            let rect = viewRect(layout.headerRect).insetBy(dx: -2, dy: -2)
            guard rect.intersects(visibleRect) else { continue }
            if let sample = runtime.patchProfiler?.samples[runtime.inspectionMap?(id) ?? id] {
                next[id] = TimingLabel(sample.averageMilliseconds)
            }
            if next[id] != timingLabels[id] { setNeedsDisplay(rect) }
        }
        timingLabels = next
    }

    private func frameDidTick() {
        guard let runtime = store.runtime else { return }
        if store.showPatchPerformance {
            let time = CACurrentMediaTime()
            if !runtime.needsAnotherFrame || time - (lastProfileDraw ?? 0) > 0.2 {
                lastProfileDraw = time
                refreshTimings(runtime)
            }
        } else if lastProfileDraw != nil {
            lastProfileDraw = nil
            for layout in layouts.values { setNeedsDisplay(viewRect(layout.headerRect)) }
            timingLabels.removeAll()
        }
        // Remember when each output last fired or changed, so its cables can flash and move,
        // and draw again only where that shows: the patch, its cables and labels, and the
        // patches they lead to. Drawing the whole graph on each frame of a running prototype
        // cost more than the prototype.
        let now = CACurrentMediaTime()
        var sources = Set(graph.connections.map(\.from))
        for node in graph.nodes {
            for port in layouts[node.id]?.ports.outputs ?? [] { sources.insert(PortRef(node: node.id, port: port.id)) }
        }
        var dirty = CGRect.null
        for source in sources {
            let values = runtime.outputValues(source)
            if values.contains(.pulse(true)) { pulseTimes[source] = now }
            // The first value an output has is a change too: the graph may have been drawn
            // before it arrived, and a value that never changes again would never show.
            if lastValues[source] != values {
                if lastValues[source] != nil {
                    changeTimes[source] = now
                    // Each value sent is a streak down the cable; one that keeps changing
                    // sends them at a steady pace rather than one a frame.
                    if now - (launches[source]?.last ?? -.infinity) >= Streak.interval {
                        launches[source, default: []].append(now)
                    }
                }
                dirty = dirty.union(area(showing: source))
            }
            lastValues[source] = values
        }
        for source in fadingSources { dirty = dirty.union(area(showing: source)) }
        redrawLive(dirty)
        for (source, times) in launches {
            let alive = times.filter { now - $0 < Streak.lifetime }
            launches[source] = alive.isEmpty ? nil : alive
        }
    }

    /// Draws live values again in `area`, now or as soon as the graph's share of the main
    /// thread allows. The graph draws on the thread the prototype runs on, so a graph that is
    /// slow to draw shows its values less often rather than slowing the Viewer.
    private func redrawLive(_ area: CGRect) {
        liveDirty = liveDirty.union(area)
        guard !liveDirty.isNull else { return }
        let wait = livePace.wait(at: CACurrentMediaTime())
        if wait <= 0 {
            setNeedsDisplay(liveDirty)
            liveDirty = .null
        } else if !liveDrawScheduled {
            // The prototype may stop before then, and what it last sent still has to show.
            liveDrawScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self else { return }
                self.liveDrawScheduled = false
                self.redrawLive(.null)
            }
        }
    }

    /// What is waiting to be drawn of live values: for tests.
    var waitingLiveArea: CGRect { liveDirty }
    /// Takes the graph as having just taken this long to draw: for tests.
    func noteDraw(took cost: CFTimeInterval, endingAt end: CFTimeInterval) { livePace.drew(for: cost, endingAt: end) }

    /// Where an output's live value shows, in view coordinates: its patch, its cables with
    /// their labels, and the patches the cables lead to.
    private func area(showing source: PortRef) -> CGRect {
        let around: CGFloat = 16
        var area = layouts[source.node].map { $0.frame.insetBy(dx: -around, dy: -around) } ?? .null
        for connection in graph.connections(from: source) {
            if let target = layouts[connection.to.node] { area = area.union(target.frame.insetBy(dx: -around, dy: -around)) }
            guard let from = layouts[source.node]?.outputPortCenter(id: source.port),
                  let to = layouts[connection.to.node]?.inputPortCenter(id: connection.to.port) else { continue }
            let cable = Cable(from: from, to: to)
            area = area.union(cable.path.bounds.insetBy(dx: -12, dy: -12))
            let middle = cable.point(at: 0.5)
            area = area.union(CGRect(x: middle.x - 90, y: middle.y - 14, width: 180, height: 28))
        }
        return area.isNull ? area : viewRect(area)
    }

    // MARK: Coordinates

    private func graphPoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: (point.x - pan.x) / zoom, y: (point.y - pan.y) / zoom)
    }

    private func viewRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * zoom + pan.x, y: rect.minY * zoom + pan.y, width: rect.width * zoom, height: rect.height * zoom)
    }

    // MARK: Graph queries

    private func port(_ ref: PortRef, output: Bool) -> PaperEngine.Port? {
        guard let layout = layouts[ref.node] else { return nil }
        return output ? layout.ports.output(ref.port) : layout.ports.input(ref.port)
    }

    private func isConnected(input ref: PortRef) -> Bool {
        graph.connection(into: ref) != nil
    }

    /// Whether a literal on this input can be edited in the Patch Editor.
    private func isEditable(_ node: PatchNode, _ port: PaperEngine.Port) -> Bool {
        guard port.type != .pulse else { return false }
        // A view in a stack or grid is placed by it: its x and y show, but are not to edit.
        if node.kind == PatchKind.view, port.id == "x" || port.id == "y", let layer = node.layerID {
            return !store.isPlacedByParent(layer)
        }
        return true
    }

    private func hit(at point: CGPoint) -> Hit {
        for node in graph.nodes.reversed() {
            guard let layout = layouts[node.id] else { continue }
            let reach = PatchLayout.portRadius + 6
            guard layout.frame.insetBy(dx: -reach, dy: 0).contains(point) else { continue }

            for (index, port) in layout.ports.outputs.enumerated() {
                let center = layout.outputPort(index)
                if abs(center.x - point.x) <= reach, abs(center.y - point.y) <= PatchLayout.rowHeight / 2 {
                    return .output(PortRef(node: node.id, port: port.id))
                }
            }
            for (index, port) in layout.ports.inputs.enumerated() {
                let center = layout.inputPort(index)
                if abs(center.x - point.x) <= reach, abs(center.y - point.y) <= PatchLayout.rowHeight / 2 {
                    return .input(PortRef(node: node.id, port: port.id))
                }
            }
            guard layout.frame.contains(point) else { continue }
            for (index, port) in layout.ports.inputs.enumerated()
            where isEditable(node, port) && !isConnected(input: PortRef(node: node.id, port: port.id)) {
                if layout.inputValueRect(index).contains(point) { return .value(node.id, port) }
            }
            return layout.headerRect.contains(point) ? .header(node.id) : .body(node.id)
        }
        for comment in graph.comments.reversed() {
            let frame = frame(of: comment)
            if CGRect(x: frame.maxX - 16, y: frame.maxY - 16, width: 16, height: 16).contains(point) {
                return .commentCorner(comment.id)
            }
            if CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.commentTitleHeight).contains(point) {
                return .commentTitle(comment.id)
            }
        }
        return .empty
    }

    // MARK: Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let began = CACurrentMediaTime()
        defer {
            let ended = CACurrentMediaTime()
            livePace.drew(for: ended - began, endingAt: ended)
        }
        PatchStyle.canvasBackground.setFill()
        bounds.fill()
        drawGrid()

        context.saveGState()
        context.translateBy(x: pan.x, y: pan.y)
        context.scaleBy(x: zoom, y: zoom)
        // The part being drawn again, in graph coordinates.
        let drawn = CGRect(
            x: (dirtyRect.minX - pan.x) / zoom, y: (dirtyRect.minY - pan.y) / zoom,
            width: dirtyRect.width / zoom, height: dirtyRect.height / zoom
        )

        for comment in graph.comments { drawComment(comment) }

        let now = CACurrentMediaTime()
        var hidden: PortRef?
        if case let .cable(_, _, rerouting) = drag { hidden = rerouting }
        var stillFading = false
        var fading: Set<PortRef> = []
        var labels: [(point: CGPoint, values: [Value], color: NSColor, alpha: CGFloat)] = []

        // Cables that leave this level: the end that is here, and what is at the other end.
        var leaving: [PortRef: (point: CGPoint, others: [NodeID], isInput: Bool)] = [:]

        for connection in graph.connections where connection.to != hidden {
            let fromPoint = layouts[connection.from.node]?.outputPortCenter(id: connection.from.port)
            let toPoint = layouts[connection.to.node]?.inputPortCenter(id: connection.to.port)
            if let toPoint, fromPoint == nil {
                leaving[connection.to] = (toPoint, [connection.from.node], true)
            } else if let fromPoint, toPoint == nil {
                leaving[connection.from, default: (fromPoint, [], false)].others.append(connection.to.node)
            }
            guard let from = fromPoint, let to = toPoint,
                  let type = port(connection.from, output: true)?.type
            else { continue }
            let inserting = spliceTarget == connection
            let dimmed = !inserting && (trace.map { !$0.connections.contains(connection) } ?? false)
            var flash: CGFloat = 0
            if let fired = pulseTimes[connection.from] {
                flash = max(0, 1 - CGFloat(now - fired) / 0.35)
                if flash > 0 { stillFading = true; fading.insert(connection.from) }
            }
            // Live values: the cable moves while its value changes, and names the value
            // for a moment afterwards. A traced cable keeps its label.
            let values = store.runtime?.outputValues(connection.from) ?? []
            let sinceChange = changeTimes[connection.from].map { now - $0 } ?? .infinity
            let flow = CGFloat(max(0, 1 - sinceChange / Self.flowTime))
            let traced = inserting || (trace != nil && !dimmed)
            var label = traced ? 1 : CGFloat(min(1, max(0, (Self.labelTime - sinceChange) / 0.5)))
            // A pulse says all it has to with its flash, and a short cable has no room: the
            // ports at either end already show the value.
            if type == .pulse || values.isEmpty || hypot(to.x - from.x, to.y - from.y) < 84 { label = 0 }
            let sent = launches[connection.from] ?? []
            let streaming = sent.last.map { now - $0 < Streak.lifetime } ?? false
            if flow > 0 || streaming || (label > 0 && label < 1) { stillFading = true; fading.insert(connection.from) }
            let cable = Cable(from: from, to: to)
            let resting = values.count == 1 && (values[0] == .bool(false) || values[0] == .pulse(false))
            // Only what is in the part being drawn again is drawn; what fades is still noted.
            if !cable.path.bounds.insetBy(dx: -110, dy: -20).intersects(drawn) { continue }
            let wire = traced ? EditorColors.Patch.activeWire : PatchStyle.wireColor(for: type, looped: values.count > 1)
            drawCable(
                cable, color: wire, dimmed: dimmed, emphasized: traced,
                flash: flash, flow: flow, resting: resting, sent: streaming ? sent : [], time: now
            )
            if inserting {
                NSColor.controlAccentColor.setStroke()
                let path = cable.path
                path.lineWidth = 5 / zoom
                path.stroke()
            }
            if label > 0 { labels.append((cable.point(at: 0.5), values, wire, label)) }
        }
        for label in labels { drawFlowLabel(label.values, at: label.point, color: label.color, alpha: label.alpha) }

        for node in graph.nodes {
            if let layout = layouts[node.id], layout.frame.insetBy(dx: -24, dy: -24).intersects(drawn) { drawNode(node, layout) }
        }
        if let found = searchPort, let point = portPoint(found.ref, output: found.output) {
            let ring = NSBezierPath(ovalIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 2.5
            ring.stroke()
        }
        for (ref, end) in leaving { drawLeavingCable(from: ref, end.point, to: end.others, isInput: end.isInput) }

        // A port published on the view this level is inside: a tail naming it there.
        for holder in store.document.graph.nodes {
            for published in holder.published ?? [] where leaving[published.inner] == nil {
                guard let layout = layouts[published.inner.node] else { continue }
                let point = published.isOutput
                    ? layout.outputPortCenter(id: published.inner.port) : layout.inputPortCenter(id: published.inner.port)
                guard let point else { continue }
                drawTail(published.name, at: point, color: PatchStyle.color(for: published.type), isInput: !published.isOutput)
            }
        }

        switch drag {
        case let .cable(source, point, _):
            if let from = layouts[source.node]?.outputPortCenter(id: source.port),
               port(source, output: true) != nil {
                drawCable(Cable(from: from, to: point), color: EditorColors.Patch.activeWire, dimmed: false, emphasized: true)
            }
        case let .cableFromInput(input, point):
            if let to = layouts[input.node]?.inputPortCenter(id: input.port),
               port(input, output: false) != nil {
                drawCable(Cable(from: point, to: to), color: EditorColors.Patch.activeWire, dimmed: false, emphasized: true)
            }
        case let .marquee(start, current, _):
            let rect = CGRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(start.x - current.x), height: abs(start.y - current.y))
            let radius = 4 / zoom
            let box = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
            box.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.65).setStroke()
            box.lineWidth = 1 / zoom
            box.stroke()
        default:
            break
        }

        context.restoreGState()

        if graph.nodes.isEmpty {
            PatchStyle.draw(
                "Double-click to add a patch, or click a property in the Inspector.",
                in: bounds.insetBy(dx: 20, dy: 0), font: .systemFont(ofSize: 12), color: .tertiaryLabelColor, alignment: .center
            )
        }

        // A redraw of part of the graph only adds to what is fading.
        if dirtyRect.contains(bounds) { fadingSources = fading } else { fadingSources.formUnion(fading) }
        // Everything was just drawn, so nothing of the live values is still waiting.
        if dirtyRect.contains(bounds) { liveDirty = .null }
        if stillFading, !fadeScheduled {
            fadeScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak self] in
                guard let self else { return }
                self.fadeScheduled = false
                let sources = self.fadingSources
                self.fadingSources = []
                self.redrawLive(sources.reduce(CGRect.null) { $0.union(self.area(showing: $1)) })
            }
        }
    }

    /// A patch's drop shadow around a body of any size: a rounded rectangle with its shadow,
    /// drawn once per look, whose middle stretches.
    private func shadowPicture(selected: Bool) -> (image: NSImage, pad: CGFloat) {
        let key = "\(selected) \(effectiveAppearance.name.rawValue)"
        if let kept = shadowPictures[key] { return kept }
        let isDark = PatchStyle.isDarkAppearance(effectiveAppearance)
        let ambientBlur: CGFloat = selected ? 20 : 12
        let ambientDrop: CGFloat = selected ? 7 : 3.5
        let contactBlur: CGFloat = selected ? 4 : 2.5
        let contactDrop: CGFloat = selected ? 1.5 : 1
        let pad = ambientBlur + ambientDrop + 2
        let radius = PatchLayout.cornerRadius
        let side = (pad + radius) * 2 + 2
        let appearance = effectiveAppearance
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            appearance.performAsCurrentDrawingAppearance {
                let shape = NSBezierPath(
                    roundedRect: CGRect(x: pad, y: pad, width: side - pad * 2, height: side - pad * 2),
                    xRadius: radius, yRadius: radius
                )
                NSGraphicsContext.saveGraphicsState()
                let ambient = NSShadow()
                ambient.shadowColor = NSColor.black.withAlphaComponent(isDark ? (selected ? 0.50 : 0.34) : (selected ? 0.18 : 0.10))
                ambient.shadowBlurRadius = ambientBlur
                ambient.shadowOffset = NSSize(width: 0, height: -ambientDrop)
                ambient.set()
                PatchStyle.neutralBodyBottom.setFill()
                shape.fill()
                NSGraphicsContext.restoreGraphicsState()

                NSGraphicsContext.saveGraphicsState()
                let contact = NSShadow()
                contact.shadowColor = NSColor.black.withAlphaComponent(isDark ? (selected ? 0.55 : 0.40) : (selected ? 0.14 : 0.08))
                contact.shadowBlurRadius = contactBlur
                contact.shadowOffset = NSSize(width: 0, height: -contactDrop)
                contact.set()
                PatchStyle.neutralBodyBottom.setFill()
                shape.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
        let cap = pad + radius
        image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        image.resizingMode = .stretch
        shadowPictures[key] = (image, pad)
        return (image, pad)
    }

    private func drawComment(_ comment: GraphComment) {
        let frame = frame(of: comment)
        let radius: CGFloat = 11
        let body = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        PatchStyle.commentBody.setFill()
        body.fill()

        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        let header = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.commentTitleHeight)
        PatchStyle.commentHeader.setFill()
        header.fill()
        PatchStyle.commentTopHighlight.setFill()
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1).fill()
        PatchStyle.nodeDivider.setFill()
        CGRect(x: frame.minX, y: header.maxY - 0.5, width: frame.width, height: 0.5).fill()
        NSGraphicsContext.restoreGraphicsState()

        PatchStyle.commentBorder.setStroke()
        body.lineWidth = 1
        body.stroke()

        PatchStyle.draw(
            comment.text,
            in: CGRect(x: frame.minX + 12, y: frame.minY, width: max(0, frame.width - 24), height: Self.commentTitleHeight),
            font: PatchStyle.commentTitleFont, color: NSColor.labelColor.withAlphaComponent(0.90)
        )
        // Resize grip.
        let grip = NSBezierPath()
        grip.lineCapStyle = .round
        grip.lineWidth = 1.25
        for inset in [5.5, 9.5] {
            grip.move(to: CGPoint(x: frame.maxX - inset, y: frame.maxY - 3.5))
            grip.line(to: CGPoint(x: frame.maxX - 3.5, y: frame.maxY - inset))
        }
        PatchStyle.commentGrip.setStroke()
        grip.stroke()
    }

    /// The dot grid, drawn in view space so dots stay crisp at any zoom. Dots sit every two
    /// grid units; zoomed far out, only every fourth dot is kept so the field never gets busy.
    /// Its picture is kept until the pan, zoom, size or appearance changes: the graph is
    /// drawn again on every frame a value moves, and thousands of dots cost more than the
    /// rest of it.
    private func drawGrid() {
        var spacing = CGFloat(PatchGrid.unit) * 2 * zoom
        while spacing < 14 { spacing *= 4 }
        // The pattern repeats every fourth dot, where the larger ones are. The picture is one
        // such repeat larger than the view, with a larger dot in its corner, and is drawn moved
        // back by however far the pan is into a repeat: panning draws it in another place
        // rather than making it again.
        let period = spacing * 4
        let phase = CGPoint(x: pan.x - (pan.x / period).rounded(.down) * period, y: pan.y - (pan.y / period).rounded(.down) * period)
        let key = GridKey(size: bounds.size, spacing: spacing, appearance: effectiveAppearance.name)
        if gridPicture?.key != key {
            let size = CGSize(width: bounds.width + period, height: bounds.height + period)
            let appearance = effectiveAppearance
            let image = NSImage(size: size, flipped: true) { _ in
                appearance.performAsCurrentDrawingAppearance {
                    guard let context = NSGraphicsContext.current?.cgContext else { return }
                    let minorColor = PatchStyle.gridDotMinor.cgColor
                    let majorColor = PatchStyle.gridDotMajor.cgColor
                    var row = 0
                    while CGFloat(row) * spacing < size.height + spacing {
                        var column = 0
                        while CGFloat(column) * spacing < size.width + spacing {
                            let isMajor = column % 4 == 0 && row % 4 == 0
                            let radius: CGFloat = isMajor ? 1.15 : 0.8
                            context.setFillColor(isMajor ? majorColor : minorColor)
                            context.fillEllipse(in: CGRect(
                                x: CGFloat(column) * spacing - radius, y: CGFloat(row) * spacing - radius,
                                width: radius * 2, height: radius * 2
                            ))
                            column += 1
                        }
                        row += 1
                    }
                }
                return true
            }
            gridPicture = (key, image)
            gridPictureCount += 1
        }
        guard let image = gridPicture?.image else { return }
        image.draw(in: CGRect(origin: CGPoint(x: phase.x - period, y: phase.y - period), size: image.size))
    }

    /// How many times the grid's picture has been made: for tests.
    var gridPicturesMade: Int { gridPictureCount }

    private struct GridKey: Equatable {
        var size: CGSize
        var spacing: CGFloat
        var appearance: NSAppearance.Name
    }

    /// The curve of one cable, with the means to place things along it.
    struct Cable {
        let from: CGPoint
        let to: CGPoint
        let control1: CGPoint
        let control2: CGPoint

        init(from: CGPoint, to: CGPoint) {
            self.from = from
            self.to = to
            let reach = max(36, abs(to.x - from.x) / 2)
            control1 = CGPoint(x: from.x + reach, y: from.y)
            control2 = CGPoint(x: to.x - reach, y: to.y)
        }

        var path: NSBezierPath {
            let path = NSBezierPath()
            path.move(to: from)
            path.curve(to: to, controlPoint1: control1, controlPoint2: control2)
            path.lineCapStyle = .round
            return path
        }

        func point(at t: CGFloat) -> CGPoint {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(
                x: a * from.x + b * control1.x + c * control2.x + d * to.x,
                y: a * from.y + b * control1.y + c * control2.y + d * to.y
            )
        }

        /// The curve as short straight pieces, about `step` long each, with the distance
        /// along it to each point: what streaks of light are measured and drawn on.
        func polyline(step: CGFloat = 4) -> Polyline {
            let steps = 32
            var samples = [from]
            var lengths: [CGFloat] = [0]
            for index in 1...steps {
                let next = point(at: CGFloat(index) / CGFloat(steps))
                lengths.append(lengths[index - 1] + hypot(next.x - samples[index - 1].x, next.y - samples[index - 1].y))
                samples.append(next)
            }
            let length = lengths[steps]
            let count = max(2, min(400, Int((length / max(step, 0.5)).rounded(.up))))
            var points = [from]
            var distances: [CGFloat] = [0]
            points.reserveCapacity(count + 1)
            distances.reserveCapacity(count + 1)
            // The even distances only grow, so one walk along the samples finds them all.
            var piece = 1
            for index in 1...count {
                let distance = length * CGFloat(index) / CGFloat(count)
                while piece < steps, lengths[piece] < distance { piece += 1 }
                let span = max(lengths[piece] - lengths[piece - 1], 0.0001)
                let part = min(max((distance - lengths[piece - 1]) / span, 0), 1)
                let a = samples[piece - 1], b = samples[piece]
                points.append(CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part))
                distances.append(distance)
            }
            return Polyline(points: points, lengths: distances)
        }

        /// A streak's stretches are drawn many times a frame on every cable that streams, so
        /// finding a distance on the line is a binary search, never a walk along all of it.
        struct Polyline {
            let points: [CGPoint]
            /// How far along the line each point is.
            let lengths: [CGFloat]
            var length: CGFloat { lengths.last ?? 0 }

            /// The first point at least `distance` along the line, never the first point.
            private func index(reaching distance: CGFloat) -> Int {
                var low = 1, high = lengths.count - 1
                while low < high {
                    let middle = (low + high) / 2
                    if lengths[middle] < distance { low = middle + 1 } else { high = middle }
                }
                return low
            }

            func point(atDistance distance: CGFloat) -> CGPoint {
                guard points.count > 1 else { return points.first ?? .zero }
                let distance = min(max(distance, 0), length)
                let index = index(reaching: distance)
                let span = max(lengths[index] - lengths[index - 1], 0.0001)
                let part = (distance - lengths[index - 1]) / span
                let a = points[index - 1], b = points[index]
                return CGPoint(x: a.x + (b.x - a.x) * part, y: a.y + (b.y - a.y) * part)
            }

            /// The stretch between two distances along the line, clipped to its ends; nil
            /// when nothing of it is on the line.
            func path(from start: CGFloat, to end: CGFloat) -> CGPath? {
                let start = max(0, start), end = min(length, end)
                guard end - start > 0.5, points.count > 1 else { return nil }
                let path = CGMutablePath()
                path.move(to: point(atDistance: start))
                var index = index(reaching: start)
                while index < points.count, lengths[index] < end {
                    if lengths[index] > start { path.addLine(to: points[index]) }
                    index += 1
                }
                path.addLine(to: point(atDistance: end))
                return path
            }
        }
    }

    /// How often the graph draws live values. Drawing it happens on the main thread, where
    /// the prototype runs, and a large graph whose values all move takes longer to draw than
    /// a frame lasts: drawn on every frame it left the Viewer a fraction of its frames. So
    /// after each drawing the graph waits long enough that drawing takes no more than
    /// `share` of the time, and a small graph still draws on every frame.
    struct LivePace {
        /// The most of the main thread that drawing live values may take.
        static let share = 0.25
        /// Drawing that takes longer than this is too slow for streaks to read as movement:
        /// at the pace it leaves they jump. They come back once drawing is well under it.
        static let slow: CFTimeInterval = 0.010
        static let quick: CFTimeInterval = 0.005
        /// How long streaks stay out once drawing was slow.
        static let stillness: CFTimeInterval = 3
        static let longestWait: CFTimeInterval = 1

        /// How long drawing has been taking, smoothed so one slow frame changes little.
        private(set) var cost: CFTimeInterval = 0
        private(set) var notBefore: CFTimeInterval = 0
        private(set) var showsMotion = true
        private var motionNotBefore: CFTimeInterval = 0

        mutating func drew(for duration: CFTimeInterval, endingAt end: CFTimeInterval) {
            let duration = max(0, duration)
            cost = cost == 0 ? duration : cost * 0.8 + duration * 0.2
            // The wait follows this drawing, not the average: a slow one is paid for at once.
            // However slow, what changed is shown within `longestWait`.
            notBefore = end + min(max(cost, duration) * (1 / Self.share - 1), Self.longestWait)
            // Streaks are part of what drawing costs, so leaving them out can itself make it
            // quick: they stay out for a while, or they would come and go.
            if cost > Self.slow {
                showsMotion = false
                motionNotBefore = end + Self.stillness
            } else if cost < Self.quick, end >= motionNotBefore {
                showsMotion = true
            }
        }

        /// How long until live values may be drawn again; none when they may be now.
        func wait(at now: CFTimeInterval) -> CFTimeInterval {
            // A frame's worth of waiting is no wait: the next frame is that far off anyway.
            let wait = notBefore - now
            return wait < 1.0 / 120 ? 0 : wait
        }
    }

    /// Light running down a cable from its output to its input: one streak each time the
    /// output sends a value, brightest at its front and trailing off behind.
    enum Streak {
        /// A value that keeps changing sends a streak this often, so it reads as a steady train.
        static let interval: CFTimeInterval = 0.42
        /// Longer than any streak takes to cross its cable and drain into the input.
        static let lifetime: CFTimeInterval = 1.3

        /// How long a streak takes to cross a cable: long cables are crossed faster, so none drags.
        static func travelTime(length: CGFloat) -> CFTimeInterval { min(0.85, max(0.35, Double(length) / 300)) }

        static func tail(length: CGFloat) -> CGFloat { min(110, max(24, length * 0.45)) }

        /// Where the front of each streak sent at `launches` is, as a distance from the output.
        /// A front past the input is a streak still draining into it.
        static func heads(launches: [CFTimeInterval], now: CFTimeInterval, length: CGFloat) -> [CGFloat] {
            guard length > 0 else { return [] }
            let travel = travelTime(length: length), tail = tail(length: length)
            return launches.compactMap { launch in
                let head = CGFloat((now - launch) / travel) * length
                return head >= 0 && head - tail < length ? head : nil
            }
        }
    }

    /// `flow` is how recently the value changed (1 just now, 0 settled): the cable glows while
    /// it is. `sent` is when its output sent the values whose streaks may still be on it.
    /// `resting` is an Off or idle cable, drawn quieter.
    private func drawCable(
        _ cable: Cable, color: NSColor, dimmed: Bool, emphasized: Bool,
        flash: CGFloat = 0, flow: CGFloat = 0, resting: Bool = false,
        sent: [CFTimeInterval] = [], time: CFTimeInterval = 0
    ) {
        let path = cable.path
        let active = emphasized || flash > 0 || flow > 0
        // Idle cables blend refined system gray with port type color so data types stay readable
        // without overpowering the cards; active, traced, or flowing cables illuminate fully.
        let strokeColor = active
            ? color
            : EditorColors.blend(PatchStyle.cableNeutral, toward: color, fraction: 0.58)

        // A translucent contrast halo separates crossing cables without carving opaque trenches over comments.
        let haloAlpha: CGFloat = dimmed ? 0.18 : (resting && !active ? 0.45 : 0.80)
        PatchStyle.cableHalo.withAlphaComponent(haloAlpha).setStroke()
        path.lineWidth = emphasized ? 5.2 : 4.2
        path.stroke()

        if flash > 0 {
            color.withAlphaComponent(0.32 * flash).setStroke()
            path.lineWidth = 3 + 8 * flash
            path.stroke()
        } else if !dimmed, active {
            let glow = max(flow, emphasized ? 0.85 : 0)
            color.withAlphaComponent(0.20 * glow).setStroke()
            path.lineWidth = 5 + flow * 2
            path.stroke()
        }

        let strength: CGFloat = dimmed ? 0.18 : (resting && !active ? 0.55 : (active ? 0.96 : 0.88))
        strokeColor.withAlphaComponent(strength).setStroke()
        path.lineWidth = (emphasized ? 2.3 : 1.8) + flow * 0.65
        path.stroke()

        // Delicate specular core sheen on active cables.
        if !dimmed, !resting || active {
            NSColor.white.withAlphaComponent((active ? 0.26 : 0.14) + flow * 0.16).setStroke()
            path.lineWidth = 0.65
            path.stroke()
        }

        // A graph too slow to show streaks moving smoothly shows the glow alone.
        guard !sent.isEmpty, !dimmed, livePace.showsMotion, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let line = cable.polyline()
        let heads = Streak.heads(launches: sent, now: time, length: line.length)
        if !heads.isEmpty { drawStreaks(heads, on: line, color: color) }
    }

    /// Streaks of light on a cable: a colored bloom, a white-hot core near each front, and a
    /// flare where one runs into the input. Each is stacked strokes that all end at its front
    /// and reach back further the fainter they are, so it is a smooth comet with no seams.
    private func drawStreaks(_ heads: [CGFloat], on line: Cable.Polyline, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tail = Streak.tail(length: line.length)
        let hot = color.blended(withFraction: dark ? 0.45 : 0.25, of: .white) ?? color
        func comet(_ head: CGFloat, tail: CGFloat, color: NSColor, alpha: CGFloat, width: CGFloat, layers: Int) {
            // A streak grows out of the output rather than appearing whole.
            let alpha = alpha * smoothstep(head / 40)
            context.setStrokeColor(color.withAlphaComponent(alpha).cgColor)
            context.setLineWidth(width)
            for layer in 1...layers {
                let reach = CGFloat(layer) / CGFloat(layers)
                guard let path = line.path(from: head - tail * reach * reach, to: head) else { continue }
                context.addPath(path)
                context.strokePath()
            }
        }

        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // The bloom is one blurred layer for all of a cable's streaks, kept to the cable
        // so the layer stays small. Shadows ignore the zoom, so the blur is scaled by it.
        let blur: CGFloat = dark ? 10 : 7
        let bounds = line.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        context.clip(to: bounds.insetBy(dx: -blur * 2, dy: -blur * 2))
        context.setShadow(offset: .zero, blur: blur * zoom, color: color.withAlphaComponent(dark ? 1 : 0.8).cgColor)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for head in heads { comet(head, tail: tail, color: hot, alpha: 0.11, width: 2.6, layers: 16) }
        context.endTransparencyLayer()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        for head in heads { comet(head, tail: tail * 0.45, color: .white, alpha: 0.15, width: 1.1, layers: 12) }

        // The input lights up as a streak arrives.
        let arrival = heads.map { $0 >= line.length ? max(0, 1 - ($0 - line.length) / (tail * 0.5)) : 0 }.max() ?? 0
        if arrival > 0.02, let end = line.points.last {
            context.setShadow(offset: .zero, blur: 8 * zoom, color: color.withAlphaComponent(arrival).cgColor)
            context.setFillColor(hot.withAlphaComponent(arrival).cgColor)
            context.fillEllipse(in: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7))
        }
        context.restoreGState()
    }

    private func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    /// A cable whose other end is in another view's level: a short tail and the name of
    /// what is there, so nothing looks unconnected and the way to it is known.
    private func drawLeavingCable(from ref: PortRef, _ point: CGPoint, to others: [NodeID], isInput: Bool) {
        let full = store.document.graph
        guard let first = others.first.flatMap({ full.node($0) }) else { return }
        var text = store.title(for: first)
        if text.count > 16 { text = String(text.prefix(15)) + "…" }
        if others.count > 1 { text += " +\(others.count - 1)" }
        let color = port(ref, output: !isInput).map { PatchStyle.color(for: $0.type) } ?? .secondaryLabelColor
        drawTail(text, at: point, color: color, isInput: isInput)
    }

    /// A short dashed line out of a port, ending in a capsule that names what is at the
    /// other end, somewhere outside this level.
    private func drawTail(_ name: String, at point: CGPoint, color: NSColor, isInput: Bool) {
        var text = name
        if text.count > 20 { text = String(text.prefix(19)) + "…" }
        let direction: CGFloat = isInput ? -1 : 1
        let tail = CGPoint(x: point.x + direction * 14, y: point.y)
        let wireColor = EditorColors.blend(PatchStyle.cableNeutral, toward: color, fraction: 0.45)
        let line = NSBezierPath()
        line.move(to: point)
        line.line(to: tail)
        line.lineWidth = 1.5
        line.lineCapStyle = .round
        line.setLineDash([3, 2.5], count: 2, phase: 0)
        wireColor.withAlphaComponent(0.8).setStroke()
        line.stroke()

        let attributes: [NSAttributedString.Key: Any] = [.font: PatchStyle.compactValueFont]
        let textWidth = ceil((text as NSString).size(withAttributes: attributes).width)
        let dotSpace: CGFloat = 7
        let width = textWidth + 11 + dotSpace
        let height: CGFloat = 16.5
        let rect = CGRect(x: isInput ? tail.x - width : tail.x, y: point.y - height / 2, width: width, height: height)
        let capsule = NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2)
        PatchStyle.capsuleFill.setFill()
        capsule.fill()
        NSColor.labelColor.withAlphaComponent(0.14).setStroke()
        capsule.lineWidth = 0.75
        capsule.stroke()

        let dotDiameter: CGFloat = 4
        let dotX = isInput ? rect.maxX - 6 - dotDiameter : rect.minX + 6
        let dotRect = CGRect(x: dotX, y: rect.midY - dotDiameter / 2, width: dotDiameter, height: dotDiameter)
        color.withAlphaComponent(0.92).setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        let textRect = CGRect(
            x: isInput ? rect.minX + 5.5 : rect.minX + 5.5 + dotSpace,
            y: rect.minY,
            width: textWidth + 1,
            height: rect.height
        )
        PatchStyle.draw(
            text, in: textRect, font: PatchStyle.compactValueFont,
            color: NSColor.labelColor.withAlphaComponent(0.88), alignment: .center
        )
    }

    /// A small capsule on a cable naming what it carries right now.
    private func drawFlowLabel(_ values: [Value], at point: CGPoint, color: NSColor, alpha: CGFloat) {
        guard let first = values.first else { return }
        var text = values.count == 1 ? first.summary : "×\(values.count)"
        if text.count > 18 { text = String(text.prefix(17)) + "…" }
        var swatch: ColorValue?
        if values.count == 1, case let .color(value) = first { swatch = value }
        let attributes: [NSAttributedString.Key: Any] = [.font: PatchStyle.valueFont]
        let textWidth = swatch == nil ? ceil((text as NSString).size(withAttributes: attributes).width) : 18
        let height: CGFloat = 18
        let rect = CGRect(x: point.x - textWidth / 2 - 7, y: point.y - height / 2, width: textWidth + 14, height: height)
        let capsule = NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2)
        NSGraphicsContext.current?.cgContext.setAlpha(alpha)
        let shadowRect = rect.offsetBy(dx: 0, dy: 1)
        NSColor.black.withAlphaComponent(0.20).setFill()
        NSBezierPath(roundedRect: shadowRect, xRadius: height / 2, yRadius: height / 2).fill()
        PatchStyle.capsuleFill.setFill()
        capsule.fill()
        color.withAlphaComponent(0.10).setFill()
        capsule.fill()
        color.withAlphaComponent(0.55).setStroke()
        capsule.lineWidth = 0.85
        capsule.stroke()
        if let swatch {
            drawSwatch(swatch, in: rect.insetBy(dx: 5, dy: 4))
        } else {
            PatchStyle.draw(text, in: rect.insetBy(dx: 7, dy: 0), font: PatchStyle.valueFont, color: .labelColor, alignment: .center)
        }
        NSGraphicsContext.current?.cgContext.setAlpha(1)
    }

    private func nodeSymbol(for node: PatchNode, category: PatchCategory, missing: String?) -> String {
        if missing != nil { return "puzzlepiece.extension" }
        if node.kind == PatchKind.view {
            if node.componentID != nil { return PatchCategory.component.symbolName }
            return viewSymbols[node.id] ?? PatchCategory.layer.symbolName
        }
        return patchSymbol(node.kind, category: category)
    }

    private func drawNode(_ node: PatchNode, _ layout: PatchLayout) {
        let frame = layout.frame
        let isSelected = selection.contains(node.id)
        let inTrace = trace?.nodes.contains(node.id) ?? false
        let category = PatchStyle.category(of: node, in: store.registry)
        let isDark = PatchStyle.isDarkAppearance(effectiveAppearance)
        let radius = PatchLayout.cornerRadius
        let body = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        // A patch whose extension is missing or off keeps its place, ports and cables,
        // and is drawn as the placeholder it is.
        let missing = store.missingExtension(for: node)
        let tone: PatchStyle.NodeTone = missing == nil ? PatchStyle.tone(for: node, category: category) : .neutral
        let onColored = tone != .neutral

        // Shadow and body. A selected patch lifts a little.
        // The shadow is one picture made once and stretched, since blurring each patch's
        // shape again on every frame a value moves is most of what drawing the graph costs.
        let shade = shadowPicture(selected: isSelected)
        shade.image.draw(in: frame.insetBy(dx: -shade.pad, dy: -shade.pad))

        // Surface fill, header band, specular inner rim, and hairline divider clipped to body.
        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        // Processing patches are plain gray: a card's color says its role, the icon its kind.
        PatchStyle.drawNodeSurface(tone: tone, in: frame, header: layout.headerRect)

        let innerRim = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        (onColored ? PatchStyle.coloredInnerRim : PatchStyle.nodeInnerRim).setStroke()
        innerRim.lineWidth = 1
        innerRim.stroke()

        (onColored ? PatchStyle.coloredTopSpecular : PatchStyle.nodeTopSpecular).setFill()
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 1).fill()

        (onColored ? PatchStyle.coloredDivider : PatchStyle.nodeDivider).setFill()
        CGRect(x: frame.minX, y: layout.headerRect.maxY - 0.5, width: frame.width, height: 0.5).fill()
        NSGraphicsContext.restoreGraphicsState()

        // Outer border, selection focus ring, or upstream trace ring.
        if isSelected {
            let glow = NSBezierPath(roundedRect: frame.insetBy(dx: -1.5, dy: -1.5), xRadius: radius + 1.5, yRadius: radius + 1.5)
            let ringColor: NSColor = onColored ? .white : .controlAccentColor
            ringColor.withAlphaComponent(0.28).setStroke()
            glow.lineWidth = 3.5
            glow.stroke()
            ringColor.setStroke()
            body.lineWidth = 1.75
            body.stroke()
        } else if inTrace {
            let halo = NSBezierPath(roundedRect: frame.insetBy(dx: -0.75, dy: -0.75), xRadius: radius + 0.75, yRadius: radius + 0.75)
            NSColor.controlAccentColor.withAlphaComponent(0.18).setStroke()
            halo.lineWidth = 2.5
            halo.stroke()
            NSColor.controlAccentColor.withAlphaComponent(0.65).setStroke()
            body.lineWidth = 1.25
            body.stroke()
        } else if missing != nil {
            NSColor.secondaryLabelColor.withAlphaComponent(0.65).setStroke()
            body.lineWidth = 1
            body.lineCapStyle = .round
            body.setLineDash([4, 3], count: 2, phase: 0)
            body.stroke()
        } else {
            (onColored ? PatchStyle.coloredOuterBorder : PatchStyle.nodeOuterBorder).setStroke()
            body.lineWidth = 1
            body.stroke()
        }

        // Centered Origami-inspired header with role icon tucked cleanly at the edge.
        let header = layout.headerRect
        let symbol = nodeSymbol(for: node, category: category, missing: missing)
        let titleColor: NSColor = onColored ? .white : (missing == nil ? .labelColor : .secondaryLabelColor)
        let subtitleColor: NSColor = onColored ? NSColor.white.withAlphaComponent(0.76) : .secondaryLabelColor
        let iconColor: NSColor = onColored
            ? NSColor.white.withAlphaComponent(0.84)
            : .secondaryLabelColor

        let iconOnRight = tone == .consumer
        let iconSize: CGFloat = layout.hasSubtitle ? 13 : 11
        let iconX = iconOnRight ? frame.maxX - 9 - iconSize : frame.minX + 9
        let iconRect = CGRect(x: iconX, y: header.midY - iconSize / 2, width: iconSize, height: iconSize)
        PatchStyle.drawSymbol(symbol, in: iconRect, pointSize: layout.hasSubtitle ? 11 : 9.5, weight: .semibold, color: iconColor)

        if let missing {
            let titleArea = CGRect(x: frame.minX + 26, y: header.minY, width: frame.width - 36, height: header.height)
            let need = "Needs \(missing)"
            let needWidth = min((need as NSString).size(withAttributes: [.font: PatchStyle.subtitleFont]).width + 8, titleArea.width * 0.56)
            PatchStyle.draw(
                store.title(for: node),
                in: CGRect(x: titleArea.minX, y: titleArea.minY, width: max(0, titleArea.width - needWidth - 6), height: titleArea.height),
                font: PatchStyle.titleFont, color: .secondaryLabelColor
            )
            let badgeRect = CGRect(x: titleArea.maxX - needWidth, y: header.midY - 7.5, width: needWidth, height: 15)
            let badge = NSBezierPath(roundedRect: badgeRect, xRadius: 7.5, yRadius: 7.5)
            NSColor.secondaryLabelColor.withAlphaComponent(0.14).setFill()
            badge.fill()
            PatchStyle.draw(
                need, in: badgeRect.insetBy(dx: 4, dy: 0),
                font: PatchStyle.subtitleFont, color: .secondaryLabelColor, alignment: .center
            )
        } else {
            let textInset: CGFloat = 24
            var textWidth = max(0, frame.width - textInset * 2)
            if store.showPatchPerformance, let runtime = store.runtime,
               let sample = runtime.patchProfiler?.samples[runtime.inspectionMap?(node.id) ?? node.id] {
                let label = TimingLabel(sample.averageMilliseconds)
                timingLabels[node.id] = label
                let trailing = iconOnRight ? iconRect.minX - 2 : frame.maxX - 6
                let width = ceil((label.text as NSString).size(withAttributes: [.font: PatchStyle.subtitleFont]).width) + 8
                let rect = CGRect(x: trailing - width, y: header.midY - 7, width: width, height: 14)
                textWidth = max(0, rect.minX - frame.minX - textInset - 2)
                (label.level == 2 ? NSColor.systemRed : label.level == 1 ? .systemOrange : .systemIndigo).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
                PatchStyle.draw(label.text, in: rect, font: PatchStyle.subtitleFont, color: .white, alignment: .center)
            }
            if let subtitle = store.subtitle(for: node), layout.hasSubtitle {
                PatchStyle.draw(
                    store.title(for: node),
                    in: CGRect(x: frame.minX + textInset, y: header.minY + 4, width: textWidth, height: 15),
                    font: PatchStyle.titleFont, color: titleColor, alignment: .center
                )
                PatchStyle.draw(
                    subtitle,
                    in: CGRect(x: frame.minX + textInset, y: header.minY + 19, width: textWidth, height: 13),
                    font: PatchStyle.subtitleFont, color: subtitleColor, alignment: .center
                )
            } else {
                PatchStyle.draw(
                    store.title(for: node),
                    in: CGRect(x: frame.minX + textInset, y: header.minY, width: textWidth, height: header.height),
                    font: PatchStyle.titleFont, color: titleColor, alignment: .center
                )
            }
        }

        let runtime = store.runtime

        for (index, port) in layout.ports.inputs.enumerated() {
            let ref = PortRef(node: node.id, port: port.id)
            let row = layout.inputRow(index)
            let connected = isConnected(input: ref)
            let dualSided = layout.hasOutputs
            let shared = layout.isSharedRow(index)
            let valueRect = layout.inputValueRect(index)
            let loopedIn = connected && (runtime?.inputValues(ref).count ?? 1) > 1
            drawPort(at: layout.inputPort(index), type: port.type, filled: connected, onColoredCard: onColored, looped: loopedIn)
            let labelColor: NSColor = onColored
                ? NSColor.white.withAlphaComponent(connected ? 0.92 : 0.76)
                : NSColor.labelColor.withAlphaComponent(connected ? 0.90 : 0.66)
            let labelFont = dualSided ? PatchStyle.compactLabelFont : PatchStyle.labelFont
            let labelStart = row.minX + (dualSided ? 8.5 : 10)
            let hasValue = connected || port.type != .pulse
            let labelEnd = hasValue ? (valueRect.minX - (dualSided ? 2 : 6)) : (shared ? row.midX - 4 : row.maxX - 10)
            PatchStyle.draw(
                port.name,
                in: CGRect(x: labelStart, y: row.minY, width: max(0, labelEnd - labelStart), height: row.height),
                font: labelFont, color: labelColor
            )
            if connected {
                if let values = runtime?.inputValues(ref), values.count != 1 {
                    // A loop arrives here: show how long it is rather than one of its values.
                    PatchStyle.draw(
                        "×\(values.count)", in: valueRect.insetBy(dx: 2, dy: 2),
                        font: dualSided ? PatchStyle.compactValueReadoutFont : PatchStyle.valueReadoutFont,
                        color: onColored ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor,
                        alignment: dualSided ? .left : .right
                    )
                } else if let value = runtime?.inputValue(ref) {
                    drawValue(value, in: valueRect, editable: false, type: port.type, onColoredCard: onColored, leading: dualSided)
                }
            } else if port.type != .pulse {
                // On a view's patch this is the view's own value: editing it here is the
                // same as editing it in the Inspector.
                drawValue(
                    node.kind == PatchKind.view && port.id == ShaderUse.codePort ? .text("Edit…") : store.literal(for: port, of: node),
                    in: valueRect, editable: isEditable(node, port), type: port.type, onColoredCard: onColored, leading: dualSided
                )
            }
        }

        for (index, port) in layout.ports.outputs.enumerated() {
            let ref = PortRef(node: node.id, port: port.id)
            let row = layout.outputRow(index)
            let connected = !graph.connections(from: ref).isEmpty
            let shared = index < layout.ports.inputs.count
            drawPort(
                at: layout.outputPort(index), type: port.type, filled: connected, onColoredCard: onColored,
                looped: (runtime?.outputValues(ref).count ?? 1) > 1
            )
            let labelColor: NSColor = onColored
                ? NSColor.white.withAlphaComponent(connected ? 0.92 : 0.76)
                : NSColor.labelColor.withAlphaComponent(connected ? 0.90 : 0.66)
            let labelFont = shared ? PatchStyle.compactLabelFont : PatchStyle.labelFont
            let valFont = shared ? PatchStyle.compactValueFont : PatchStyle.valueFont
            let maxLabelWidth: CGFloat = shared ? 52 : (row.width / 2 - 4)
            let measured = ceil((port.name as NSString).size(withAttributes: [.font: labelFont]).width) + 1
            let labelWidth = min(measured, maxLabelWidth)
            let labelRect = CGRect(x: row.maxX - 9 - labelWidth, y: row.minY, width: labelWidth, height: row.height)
            PatchStyle.draw(port.name, in: labelRect, font: labelFont, color: labelColor, alignment: .right)

            let valueLeft = shared ? (row.midX - PatchLayout.sharedValueOffset + PatchLayout.sharedValueWidth + 3) : (row.minX + 10)
            let valueRight = labelRect.minX - (shared ? 4 : 8)
            let rect = CGRect(x: valueLeft, y: row.minY + 2, width: max(0, valueRight - valueLeft), height: row.height - 4)
            let valueAlignment: NSTextAlignment = shared ? .right : .left
            let loop = runtime?.outputValues(ref) ?? []
            if loop.count != 1, runtime != nil {
                let active = loop.contains { $0 == .pulse(true) || $0 == .bool(true) }
                let color: NSColor = onColored
                    ? NSColor.white.withAlphaComponent(active ? 1 : 0.80)
                    : (active ? PatchStyle.color(for: port.type) : NSColor.labelColor.withAlphaComponent(0.75))
                PatchStyle.draw("×\(loop.count)", in: rect, font: valFont, color: color, alignment: valueAlignment)
            } else if let value = runtime?.outputValue(ref), rect.width > 8 {
                // A pulse is there for one frame; the rest of the time there is nothing to say.
                if value == .pulse(false) { continue }
                if case let .color(color) = value {
                    let swatchW = min(22, rect.width)
                    let swatchX = shared ? rect.maxX - swatchW : rect.minX
                    drawSwatch(color, in: CGRect(x: swatchX, y: rect.minY + 2.5, width: swatchW, height: rect.height - 5))
                } else if case let .bool(flag) = value {
                    PatchStyle.drawCheckbox(checked: flag, in: rect, onColoredCard: onColored, editable: false, leading: !shared)
                } else {
                    let active = value == .pulse(true)
                    let color: NSColor = onColored
                        ? NSColor.white.withAlphaComponent(active ? 1 : 0.90)
                        : (active ? PatchStyle.color(for: port.type) : NSColor.labelColor.withAlphaComponent(0.84))
                    PatchStyle.draw(value.summary, in: rect, font: valFont, color: color, alignment: valueAlignment)
                }
            }
        }
    }

    private func drawPort(at center: CGPoint, type: PortType, filled: Bool, onColoredCard: Bool, looped: Bool = false) {
        let radius = PatchLayout.portRadius
        let circle = NSBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        if onColoredCard {
            // A white collar keeps the port's type color readable on a colored card.
            let collar = radius + 1.35
            NSColor.white.withAlphaComponent(filled ? 0.98 : 0.85).setFill()
            NSBezierPath(ovalIn: CGRect(x: center.x - collar, y: center.y - collar, width: collar * 2, height: collar * 2)).fill()
            let dotColor = PatchStyle.wireColor(for: type, looped: looped)
            if filled {
                dotColor.setFill()
                circle.fill()
            } else {
                NSColor.white.setFill()
                circle.fill()
                dotColor.setStroke()
                circle.lineWidth = 1.35
                circle.stroke()
            }
        } else {
            let collar = radius + 1.35
            PatchStyle.neutralBodyTop.setFill()
            NSBezierPath(ovalIn: CGRect(x: center.x - collar, y: center.y - collar, width: collar * 2, height: collar * 2)).fill()
            let dotColor = PatchStyle.wireColor(for: type, looped: looped)
            if filled {
                let halo = radius + 0.65
                dotColor.withAlphaComponent(0.24).setFill()
                NSBezierPath(ovalIn: CGRect(x: center.x - halo, y: center.y - halo, width: halo * 2, height: halo * 2)).fill()
                dotColor.setFill()
                circle.fill()
                let core = radius * 0.40
                NSColor.white.withAlphaComponent(0.78).setFill()
                NSBezierPath(ovalIn: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2)).fill()
            } else {
                PatchStyle.canvasBackground.setFill()
                circle.fill()
                dotColor.withAlphaComponent(0.85).setStroke()
                circle.lineWidth = 1.35
                circle.stroke()
            }
        }
    }

    private func drawSwatch(_ color: ColorValue, in rect: CGRect) {
        let swatch = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        NSGraphicsContext.saveGraphicsState()
        swatch.addClip()
        if color.alpha < 0.99 {
            NSColor.white.withAlphaComponent(0.85).setFill()
            rect.fill()
            NSColor.black.withAlphaComponent(0.14).setFill()
            let tile: CGFloat = 4
            var y = rect.minY
            var row = 0
            while y < rect.maxY {
                var x = rect.minX + (row.isMultiple(of: 2) ? 0 : tile)
                while x < rect.maxX {
                    CGRect(x: x, y: y, width: tile, height: tile).fill()
                    x += tile * 2
                }
                y += tile
                row += 1
            }
        }
        NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha).setFill()
        rect.fill()
        NSGraphicsContext.restoreGraphicsState()

        let inner = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
        NSColor.white.withAlphaComponent(0.28).setStroke()
        inner.lineWidth = 0.5
        inner.stroke()

        NSColor.black.withAlphaComponent(0.30).setStroke()
        swatch.lineWidth = 0.75
        swatch.stroke()
    }

    private func drawValue(
        _ value: Value, in rect: CGRect, editable: Bool,
        type: PortType? = nil, onColoredCard: Bool = false, leading: Bool = false
    ) {
        // A pulse that is not firing has no value to show.
        if value == .pulse(false) { return }
        if case let .bool(flag) = value {
            PatchStyle.drawCheckbox(checked: flag, in: rect, onColoredCard: onColoredCard, editable: editable, leading: leading)
            return
        }
        let pillRect = rect.insetBy(dx: 0, dy: 1.5)
        if case let .color(color) = value {
            let swatchRect = leading
                ? CGRect(x: pillRect.minX, y: pillRect.minY + 2, width: min(30, pillRect.width), height: pillRect.height - 4)
                : pillRect.insetBy(dx: 2, dy: 2)
            drawSwatch(color, in: swatchRect)
            return
        }
        let font = editable
            ? (leading ? PatchStyle.compactValueFont : PatchStyle.valueFont)
            : (leading ? PatchStyle.compactValueReadoutFont : PatchStyle.valueReadoutFont)
        let summary = value.summary
        let targetRect: CGRect
        if leading {
            // Fit the subtle editable pill cleanly around the text, left-aligned on the column.
            let textW = ceil((summary as NSString).size(withAttributes: [.font: font]).width)
            let pillW = min(pillRect.width, max(22, textW + 10))
            targetRect = CGRect(x: pillRect.minX, y: pillRect.minY, width: pillW, height: pillRect.height)
        } else {
            targetRect = pillRect
        }
        if editable {
            let field = NSBezierPath(roundedRect: targetRect, xRadius: 4.5, yRadius: 4.5)
            (onColoredCard ? PatchStyle.coloredValueFieldFill : PatchStyle.valueFieldFill).setFill()
            field.fill()
        }
        let color: NSColor
        if onColoredCard {
            color = NSColor.white.withAlphaComponent(editable ? 0.98 : 0.84)
        } else if !editable, value == .pulse(true), let type {
            color = PatchStyle.color(for: type)
        } else {
            color = editable ? NSColor.labelColor.withAlphaComponent(0.95) : NSColor.labelColor.withAlphaComponent(0.74)
        }
        let textInset: CGFloat = leading ? (editable ? 5 : 1) : 5
        PatchStyle.draw(
            summary,
            in: targetRect.insetBy(dx: textInset, dy: 0),
            font: font,
            color: color,
            alignment: leading ? .left : .right
        )
    }

    // MARK: Mouse

    public override func mouseDown(with event: NSEvent) {
        // A change still ending (the color picker's) is its own step, not part of this drag.
        store.beginGesture()
        // AppKit can re-deliver a press late, after its release was already handled.
        // Acting on it would start a second, phantom interaction.
        guard event.timestamp > lastMouseUp else { return }
        endEditing(commit: true)
        window?.makeFirstResponder(self)
        hasFramedContent = true
        let point = graphPoint(event)
        lastMouseGraphPoint = point

        if spaceDown {
            drag = .pan(start: convert(event.locationInWindow, from: nil), origin: pan)
            NSCursor.closedHand.set()
            return
        }

        switch hit(at: point) {
        case let .output(ref):
            drag = .cable(source: ref, point: point, rerouting: nil)

        case let .input(ref):
            if let existing = graph.connection(into: ref) {
                // Pull the cable off the input; it can be dropped elsewhere or let go.
                drag = .cable(source: existing.from, point: point, rerouting: ref)
            } else {
                drag = .cableFromInput(input: ref, point: point)
            }

        case let .value(nodeID, port):
            guard let node = graph.node(nodeID) else { return }
            // A shader view's code is edited in its own pane, not in the row.
            if node.kind == PatchKind.view, port.id == ShaderUse.codePort, let layer = node.layerID {
                store.editingShader = layer
                return
            }
            let literal = store.literal(for: port, of: node)
            switch port.type {
            case .number:
                let start = literal.numberValue
                let step = start == start.rounded() ? 1.0 : 0.01
                drag = .scrub(node: nodeID, port: port, start: start, startX: event.locationInWindow.x, step: step, moved: false)
            case .bool:
                store.setLiteral(.bool(!literal.boolValue), node: nodeID, port: port.id)
            case .color:
                pickColor(node: nodeID, port: port, current: literal.colorValue)
            case .text where !port.options.isEmpty:
                showOptions(node: nodeID, port: port, current: literal.textValue, event: event)
            default:
                drag = .pendingEdit(node: nodeID, port: port)
            }

        case let .header(nodeID), let .body(nodeID):
            // A double-click on a view that holds others steps into it; on a component, into
            // the component.
            if event.clickCount == 2, let node = graph.node(nodeID), node.kind == PatchKind.view,
               let layer = node.layerID.flatMap({ store.document.layer($0) }) {
                if let use = layer.component {
                    store.enterComponent(use.id)
                    return
                }
                if layer.kind.canHaveChildren, layer.id != store.openContainer.id {
                    store.open(layer.id)
                    return
                }
            }
            if event.clickCount == 2, case .header = hit(at: point) {
                beginRename(nodeID)
                return
            }
            if event.clickCount == 2, graph.node(nodeID)?.kind == PatchKind.javascript {
                store.editingScript = nodeID
                return
            }
            if event.modifierFlags.contains(.shift) {
                if store.selectedNodes.contains(nodeID) {
                    store.selectedNodes.remove(nodeID)
                } else {
                    store.selectedNodes.insert(nodeID)
                }
            } else if !store.selectedNodes.contains(nodeID) {
                store.selectedNodes = [nodeID]
            }
            var originals: [NodeID: Point2] = [:]
            for id in store.selectedNodes {
                if let node = graph.node(id) { originals[id] = node.position }
            }
            drag = .moveNodes(start: point, originals: originals)

        case let .commentTitle(id):
            guard let comment = graph.comments.first(where: { $0.id == id }) else { return }
            if event.clickCount == 2 {
                beginEditing(
                    in: CGRect(x: comment.origin.x + 6, y: comment.origin.y + 3, width: comment.size.width - 12, height: 22),
                    text: comment.text, alignment: .left
                ) { [store] text in store.renameComment(id, to: text) }
                return
            }
            let area = frame(of: comment)
            var originals: [NodeID: Point2] = [:]
            for node in graph.nodes {
                if let layout = layouts[node.id], area.contains(layout.frame) { originals[node.id] = node.position }
            }
            drag = .moveComment(id: id, start: point, origin: comment.origin, originals: originals)

        case let .commentCorner(id):
            guard let comment = graph.comments.first(where: { $0.id == id }) else { return }
            drag = .resizeComment(id: id, start: point, size: comment.size)

        case .empty:
            if event.clickCount == 2 {
                if let cable = cable(at: point) { insertOnCable(cable, at: point) }
                else { showLibrary(at: point) }
                return
            }
            let base = event.modifierFlags.contains(.shift) ? store.selectedNodes : []
            if base.isEmpty { store.selectedNodes = [] }
            drag = .marquee(start: point, current: point, base: base)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = graphPoint(event)
        lastMouseGraphPoint = point
        switch drag {
        case .none, .pendingEdit:
            break

        case let .pan(start, origin):
            let cursor = convert(event.locationInWindow, from: nil)
            pan = CGPoint(x: origin.x + cursor.x - start.x, y: origin.y + cursor.y - start.y)
            needsDisplay = true

        case let .moveNodes(start, originals):
            let dx = point.x - start.x
            let dy = point.y - start.y
            // Patches land on the grid. Holding Command places them freely.
            let free = event.modifierFlags.contains(.command)
            store.interactive { document in
                for (id, original) in originals {
                    let moved = Point2(x: (original.x + dx).rounded(), y: (original.y + dy).rounded())
                    document.graph.update(id) { $0.position = free ? moved : PatchGrid.snap(moved) }
                }
            }
            if originals.count == 1, let id = originals.keys.first, hypot(dx, dy) * zoom > 4,
               let candidate = cable(at: point, excluding: id) {
                // Moving a card changes geometry only. Recheck wiring on entering a new cable and on drop.
                if candidate != lastSpliceProbe {
                    lastSpliceProbe = candidate
                    spliceTarget = store.document.graph.node(id).flatMap {
                        store.spliced(candidate, through: $0) == nil ? nil : candidate
                    }
                }
            } else {
                lastSpliceProbe = nil
                spliceTarget = nil
            }
            needsDisplay = true

        case let .moveComment(id, start, origin, originals):
            let free = event.modifierFlags.contains(.command)
            let dx = free ? (point.x - start.x).rounded() : PatchGrid.snap(point.x - start.x)
            let dy = free ? (point.y - start.y).rounded() : PatchGrid.snap(point.y - start.y)
            store.interactive { document in
                if let index = document.graph.comments.firstIndex(where: { $0.id == id }) {
                    document.graph.comments[index].origin = Point2(x: origin.x + dx, y: origin.y + dy)
                }
                for (node, original) in originals {
                    document.graph.update(node) { $0.position = Point2(x: original.x + dx, y: original.y + dy) }
                }
            }

        case let .resizeComment(id, start, size):
            store.interactive { document in
                if let index = document.graph.comments.firstIndex(where: { $0.id == id }) {
                    document.graph.comments[index].size = Size2(
                        width: max(PatchGrid.snap(size.width + point.x - start.x), 120),
                        height: max(PatchGrid.snap(size.height + point.y - start.y), 60)
                    )
                }
            }

        case let .marquee(start, _, base):
            drag = .marquee(start: start, current: point, base: base)
            let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(start.x - point.x), height: abs(start.y - point.y))
            let inside = layouts.filter { $0.value.frame.intersects(rect) }.map(\.key)
            store.selectedNodes = base.union(inside)
            needsDisplay = true

        case let .cable(source, _, rerouting):
            drag = .cable(source: source, point: point, rerouting: rerouting)
            store.cableDropProperty = propertyDropTarget(for: event, source: source)
            needsDisplay = true

        case let .cableFromInput(input, _):
            drag = .cableFromInput(input: input, point: point)
            needsDisplay = true

        case let .scrub(node, port, start, startX, step, _):
            let distance = event.locationInWindow.x - startX
            guard abs(distance) >= 2 else { return }
            let fine = event.modifierFlags.contains(.option) ? 0.1 : 1.0
            let unit = step * fine
            let value = ((start + Double(distance) * unit) / unit).rounded() * unit
            drag = .scrub(node: node, port: port, start: start, startX: startX, step: step, moved: true)
            store.setLiteral(.number(value), node: node, port: port.id, interactive: true)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        lastMouseUp = event.timestamp
        let point = graphPoint(event)
        spliceTarget = nil
        lastSpliceProbe = nil
        let finished = drag
        drag = .none
        needsDisplay = true
        // The space bar still held after another drag: the next one would move the graph.
        if spaceDown { handCursor.set() }

        switch finished {
        case .none, .marquee:
            break

        case .pan:
            handCursor.set()

        case let .moveNodes(start, originals):
            if originals.count == 1, let id = originals.keys.first, let node = store.document.graph.node(id),
               hypot(point.x - start.x, point.y - start.y) * zoom > 4,
               let cable = cable(at: point, excluding: id), let graph = store.spliced(cable, through: node) {
                store.interactive { $0.graph = graph }
                store.endInteractive("Insert Patch")
            } else {
                store.endInteractive("Move Patch")
            }

        case .moveComment:
            store.endInteractive("Move Comment")

        case .resizeComment:
            store.endInteractive("Resize Comment")

        case let .cable(source, _, rerouting):
            store.cableDropProperty = nil
            if case let .input(target) = hit(at: point) {
                if target == rerouting { return }
                if !store.connect(from: source, to: target, replacing: rerouting) { NSSound.beep() }
            } else if let input = propertyDropTarget(for: event, source: source), let layer = store.selectedLayer {
                // Moving a cable onto an Inspector row is one step, and the cable stays where
                // it was when it cannot go there.
                let target = store.viewNode(for: layer.id).map { PortRef(node: $0.id, port: input.id) }
                if target == rerouting { return }
                if target.map({ !store.connect(from: source, to: $0, replacing: rerouting) }) ?? true { NSSound.beep() }
            } else if let rerouting {
                store.disconnect(input: rerouting)
            } else if case .empty = hit(at: point) {
                suggest(at: point, ref: source, output: true)
            }

        case let .cableFromInput(input, _):
            if case let .output(source) = hit(at: point) {
                if !store.connect(from: source, to: input) { NSSound.beep() }
            } else if case .empty = hit(at: point) {
                suggest(at: point, ref: input, output: false)
            }

        case let .scrub(node, port, _, _, _, moved):
            if moved {
                store.endInteractive("Change Value")
            } else {
                beginValueEdit(node: node, port: port)
            }

        case let .pendingEdit(node, port):
            beginValueEdit(node: node, port: port)
        }
    }

    /// The Inspector property under the cursor that could accept this cable, if any.
    private func propertyDropTarget(for event: NSEvent, source: PortRef) -> ViewInput? {
        guard let layer = store.selectedLayer, let type = port(source, output: true)?.type else { return nil }
        let location = event.locationInWindow
        let shown = Set(layer.inputs)
        for (input, frame) in store.propertyDropTargets where shown.contains(input) {
            if let rect = frame(), rect.contains(location), Value.canConnect(from: type, to: input.type) {
                return input
            }
        }
        return nil
    }

    public override func rightMouseDown(with event: NSEvent) {
        // The menu takes the keyboard, so the space bar's release would never arrive here.
        letGoOfSpace()
        endEditing(commit: true)
        let point = graphPoint(event)
        lastMouseGraphPoint = point
        guard let menu = contextMenu(at: point) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    func cable(at point: CGPoint, excluding id: NodeID? = nil) -> Connection? {
        graph.connections.reversed().first { cable in
            guard cable.from.node != id, cable.to.node != id,
                  let from = portPoint(cable.from, output: true), let to = portPoint(cable.to, output: false) else { return false }
            // Reject distant cables before allocating a path. The control points bound the curve.
            let curve = Cable(from: from, to: to)
            let pad = 6 / zoom
            guard point.y >= min(from.y, to.y) - pad, point.y <= max(from.y, to.y) + pad,
                  point.x >= min(from.x, curve.control2.x) - pad, point.x <= max(to.x, curve.control1.x) + pad
            else { return false }
            return curve.path.cgPath.copy(
                strokingWithWidth: 12 / zoom, lineCap: .round, lineJoin: .round, miterLimit: 1
            ).contains(point)
        }
    }

    private func suggest(at point: CGPoint, ref: PortRef, output: Bool) {
        let anchor = viewRect(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
        guard window != nil, bounds.intersects(anchor) else { return }
        let location = store.patchLocation
        let choices = store.suggestions(at: ref, output: output)
        guard !choices.isEmpty else { NSSound.beep(); return }
        popover?.close()
        let picker = NSPopover()
        picker.behavior = .transient
        picker.contentViewController = NSHostingController(rootView: GraphSearchList(
            prompt: output ? "Connect to an input" : "Connect from an output", items: choices, title: { $0.name },
            detail: { item, query in
                guard query.isEmpty || (item.name + " " + item.label).localizedCaseInsensitiveContains(query) else { return nil }
                return (item.recommended ? "Suggested  ·  " : "") + item.label
            }
        ) { [weak picker, store] item, _ in
            picker?.close()
            guard store.patchLocation == location else { return }
            let position = Point2(x: point.x - (output ? 0 : PatchLayout.width), y: point.y - 48)
            if store.addSuggestion(item, at: position, ref: ref, output: output) == nil { NSSound.beep() }
        }.frame(width: 360, height: 380))
        picker.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
        popover = picker
    }

    private func choosePatch(_ edit: DocumentStore.CableEdit, at point: CGPoint) {
        popover?.close()
        guard window != nil else { return }
        let location = store.patchLocation
        let choices = store.compatiblePatches(for: edit)
            .map { LibraryItem.patch($0) }.sorted { $0.name < $1.name }
        let picker = NSPopover()
        picker.behavior = .transient
        picker.contentViewController = NSHostingController(rootView: GraphSearchList(
            prompt: "Search compatible patches", items: choices, title: { $0.name },
            detail: { item, query in
                guard case let .patch(definition) = item,
                      query.isEmpty || item.name.localizedCaseInsensitiveContains(query) else { return nil }
                return definition.summary
            }
        ) { [weak picker, store] item, _ in
            picker?.close()
            guard store.patchLocation == location else { return }
            if case let .patch(definition) = item { store.commitEdit(edit, kind: definition.kind) }
        }.frame(width: 360, height: 380))
        picker.show(relativeTo: viewRect(CGRect(origin: point, size: CGSize(width: 1, height: 1))), of: self, preferredEdge: .maxY)
        popover = picker
    }

    private func insertOnCable(_ cable: Connection, at point: CGPoint) {
        choosePatch(.insert(cable, Point2(x: point.x - PatchLayout.width / 2, y: point.y - 48)), at: point)
    }

    /// Where a port is drawn, in the graph's own coordinates.
    func portPoint(_ ref: PortRef, output: Bool) -> CGPoint? {
        output ? layouts[ref.node]?.outputPortCenter(id: ref.port) : layouts[ref.node]?.inputPortCenter(id: ref.port)
    }

    /// The menu a right-click at a place in the graph opens; nil when there is nothing to offer.
    func contextMenu(at point: CGPoint) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false

        switch hit(at: point) {
        case let .input(ref):
            if isConnected(input: ref) {
                menu.addAction("Disconnect") { [store] in store.disconnect(input: ref) }
                // A cable from another view's level: the way to where it comes from.
                if let source = graph.connection(into: ref)?.from.node, layouts[source] == nil,
                   let other = store.document.graph.node(source) {
                    menu.addAction("Go to \(store.title(for: other))") { [store] in store.show(source) }
                }
            }
            addPublishing(to: menu, for: ref, output: false)
            if menu.items.isEmpty { return nil }

        case let .output(ref):
            addPublishing(to: menu, for: ref, output: true)
            if menu.items.isEmpty { return nil }

        case let .header(nodeID), let .body(nodeID), let .value(nodeID, _):
            if !store.selectedNodes.contains(nodeID) { store.selectedNodes = [nodeID] }
            guard let node = graph.node(nodeID) else { return nil }
            if node.kind == PatchKind.view, let layer = node.layerID.flatMap({ store.document.layer($0) }),
               layer.kind.canHaveChildren, layer.component == nil, layer.id != store.openContainer.id {
                menu.addAction("Step Into \(layer.name)") { [store] in store.open(layer.id) }
            }
            menu.addAction("Rename…") { [weak self] in self?.beginRename(nodeID) }
            if store.canReplacePatch(node) {
                menu.addAction("Replace Patch…") { [weak self] in self?.choosePatch(.replace(nodeID), at: point) }
                if store.bypassing(nodeID) != nil {
                    menu.addAction("Remove and Reconnect") { [store] in store.removeAndReconnect(nodeID) }
                }
            }
            if let source = store.broadcastSource(for: node) {
                menu.addAction("Go to Broadcast") { [store] in
                    store.showScope(source.path)
                    store.revealInGraph(source.node.id)
                }
            }
            if let definition = store.registry.definition(node.kind), definition.isGeneric {
                let types = NSMenu()
                let current = store.registry.valueType(for: node)
                for type in definition.genericTypes {
                    types.addAction(type.displayName, checked: type == current) { [store] in
                        store.setValueType(type, node: nodeID)
                    }
                }
                let item = NSMenuItem(title: "Type", action: nil, keyEquivalent: "")
                item.submenu = types
                menu.addItem(item)
            }
            if node.kind == PatchKind.javascript {
                menu.addAction("Edit Script…") { [store] in store.editingScript = nodeID }
            }
            if node.kind == PatchKind.view, let layer = node.layerID, store.document.layer(layer)?.shader != nil {
                menu.addAction("Edit Shader…") { [store] in store.editingShader = layer }
            }
            if node.isInstance, let id = node.componentID {
                menu.addAction("Edit Component") { [store] in store.enterComponent(id) }
            }
            // Where layout put the view, as outputs: shown like inputs, when chosen or cabled.
            // Not the screen's: it fills the device, as the Inspector says by leaving it out.
            if node.kind == PatchKind.view, let layer = node.layerID, layer != store.document.screen.id {
                let outputs = NSMenu()
                let shown = store.shownOutputs(on: node)
                for output in ViewOutput.allCases {
                    outputs.addAction(output.name, checked: shown.contains(output)) { [store] in
                        store.setOutputPort(output, of: layer, shown: !shown.contains(output))
                    }
                }
                let item = NSMenuItem(title: "Frame Outputs", action: nil, keyEquivalent: "")
                item.submenu = outputs
                menu.addItem(item)
            }
            if let inputs = store.registry.variableInputCount(for: node) {
                if inputs.count < inputs.range.upperBound {
                    menu.addAction("Add Input") { [store] in store.changeInputCount(of: nodeID, by: 1) }
                }
                if inputs.count > inputs.range.lowerBound {
                    menu.addAction("Remove Input") { [store] in store.changeInputCount(of: nodeID, by: -1) }
                }
            }
            menu.addItem(.separator())
            if store.patchesToTidy.count >= 2, store.patchesToTidy.count < store.levelGraph.nodes.count {
                menu.addAction("Tidy Selected Patches") { [store] in if !store.tidyOpenLevel() { NSSound.beep() } }
            }
            menu.addAction(store.selectedNodes.count > 1 ? "Add \(store.selectedNodes.count) to Agent" : "Add to Agent") { [store] in
                store.addToAssistant()
            }
            // The screen's own patch is the document's root: it cannot be deleted.
            let rootPatch = store.document.graph.viewNode(layer: store.document.screen.id)?.id
            if !(store.selectedNodes.count == 1 && store.selectedNodes.first == rootPatch) {
                menu.addItem(.separator())
                menu.addAction("Delete") { [store] in store.deleteSelectedPatches() }
            }

        case let .commentTitle(id), let .commentCorner(id):
            menu.addAction("Rename Comment") { [weak self] in
                guard let self, let comment = self.graph.comments.first(where: { $0.id == id }) else { return }
                self.beginEditing(
                    in: CGRect(x: comment.origin.x + 6, y: comment.origin.y + 3, width: comment.size.width - 12, height: 22),
                    text: comment.text, alignment: .left
                ) { [store = self.store] text in store.renameComment(id, to: text) }
            }
            menu.addAction("Delete Comment") { [store] in store.deleteComment(id) }

        default:
            if let cable = cable(at: point) {
                menu.addAction("Insert Patch…") { [weak self] in self?.insertOnCable(cable, at: point) }
                menu.addAction("Disconnect") { [store] in store.disconnect(input: cable.to) }
                return menu
            }
            if store.openView != nil {
                let outer = store.openPath.dropLast().last?.name ?? "Screen"
                menu.addAction("Step Out to \(outer)") { [store] in store.closeView() }
            }
            menu.addAction("Add View or Patch…") { [weak self] in self?.showLibrary(at: point) }
            menu.addAction(store.selectedNodes.isEmpty ? "Add Comment" : "Add Comment Around Selection") { [store] in
                store.addComment(at: Point2(x: point.x, y: point.y))
            }
            if store.canTidyOpenLevel {
                let some = store.patchesToTidy.count < store.levelGraph.nodes.count
                menu.addAction(some ? "Tidy Selected Patches" : "Tidy Patches") { [store] in if !store.tidyOpenLevel() { NSSound.beep() } }
            }
            menu.addAction("Show All Patches") { [weak self] in self?.frameContent() }
        }
        return menu
    }

    /// The menu items that publish a port on the view it is in, or take it back. They are
    /// offered on the port inside and on the published port outside.
    private func addPublishing(to menu: NSMenu, for ref: PortRef, output: Bool) {
        let full = store.document.graph
        var found: (node: NodeID, port: PublishedPort)?
        if let outside = full.published(ref, output: output) {
            found = (ref.node, outside)
            if let inner = full.node(outside.inner.node) {
                menu.addAction("Go to \(store.title(for: inner))") { [store] in store.show(inner.id) }
            }
        } else if let inside = store.publication(of: ref, output: output) {
            found = inside
        } else if store.canPublish(ref, output: output), let target = store.publishTarget(for: ref) {
            menu.addAction("Publish to \(store.title(for: target))") { [store] in store.publish(ref, output: output) }
        }
        guard let found else { return }
        menu.addAction("Rename Port…") { [weak self] in self?.renamePublished(found.port, on: found.node) }
        menu.addAction("Unpublish “\(found.port.name)”") { [store] in store.unpublish(found.port.id, on: found.node) }
    }

    private func renamePublished(_ port: PublishedPort, on node: NodeID) {
        let alert = NSAlert()
        alert.messageText = "Rename Port"
        alert.informativeText = "The name this port has on the view's patch."
        let field = NSTextField(string: port.name)
        field.frame = CGRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard let window else { return }
        alert.beginSheetModal(for: window) { [store] response in
            if response == .alertFirstButtonReturn { store.renamePublished(port.id, on: node, to: field.stringValue) }
        }
    }

    // MARK: Scrolling, zooming, keys

    public override func scrollWheel(with event: NSEvent) {
        endEditing(commit: true)
        if event.modifierFlags.contains(.command) {
            zoom(by: CanvasView.wheelZoomFactor(event), around: event)
        } else {
            hasFramedContent = true
            let step = CanvasView.wheelPanScale(event)
            pan.x += event.scrollingDeltaX * step
            pan.y += event.scrollingDeltaY * step
            needsDisplay = true
        }
    }

    public override func magnify(with event: NSEvent) {
        endEditing(commit: true)
        zoom(by: 1 + event.magnification, around: event)
    }

    private func zoom(by factor: CGFloat, around event: NSEvent) {
        hasFramedContent = true
        let anchor = graphPoint(event)
        let cursor = convert(event.locationInWindow, from: nil)
        zoom = min(max(zoom * factor, 0.25), 2)
        pan = CGPoint(x: cursor.x - anchor.x * zoom, y: cursor.y - anchor.y * zoom)
        needsDisplay = true
    }

    public override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            if event.charactersIgnoringModifiers == "a" {
                store.selectedNodes = Set(graph.nodes.map(\.id))
            } else if event.charactersIgnoringModifiers == "d" {
                store.duplicateSelectedPatches()
            } else {
                super.keyDown(with: event)
            }
            return
        }
        switch event.keyCode {
        case 51, 117: store.deleteSelectedPatches()
        case 36, 76: showLibrary(at: lastMouseGraphPoint)
        case 53: store.selectedNodes = []
        case 49:
            // The space bar held: a drag moves the graph.
            if !spaceDown {
                spaceDown = true
                // A drag already going (a patch, a cable) keeps its cursor until it ends.
                if case .none = drag { NSCursor.openHand.set() }
            }
        default: super.keyDown(with: event)
        }
    }

    public override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49 else { return super.keyUp(with: event) }
        spaceDown = false
        if case .pan = drag { return }
        handCursor.set()
    }

    // MARK: Copy and paste (the Edit menu's standard actions)

    @objc func copy(_ sender: Any?) {
        store.copyToPasteboard(store.fragmentOfSelectedPatches())
    }

    @objc func cut(_ sender: Any?) {
        if !store.cutSelectedPatches() { NSSound.beep() }
    }

    /// Patches copied in Tango paste as patches. A picture goes to the chat in Agents mode
    /// (as Command-V there does), else it pastes as an image view whose patch goes under
    /// the pointer for Command-V, or in the middle of what is shown when the pointer is
    /// elsewhere (in the menu bar, for Edit > Paste).
    @objc func paste(_ sender: Any?) {
        if store.pasteFromPasteboard() { return }
        if store.viewMode == .agent, store.pastesPicturesIntoChat?() == true { return }
        if !store.importMedia(from: store.pasteboard, at: pastePoint) { NSSound.beep() }
    }

    /// Where pasted patches go: under the pointer while it is over the graph, else the
    /// middle of what the graph shows, so what is pasted is never out of sight.
    var pastePoint: Point2 {
        let shown = CGRect(x: -pan.x / zoom, y: -pan.y / zoom, width: bounds.width / zoom, height: bounds.height / zoom)
        if pointerIsOver, shown.contains(lastMouseGraphPoint) { return Point2(x: lastMouseGraphPoint.x, y: lastMouseGraphPoint.y) }
        return Point2(x: shown.midX - 60, y: shown.midY - 30)
    }

    @objc public override func selectAll(_ sender: Any?) {
        store.selectedNodes = Set(store.levelGraph.nodes.map(\.id))
    }

    @objc func delete(_ sender: Any?) {
        store.deleteSelectedPatches()
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)):
            return !store.selectedNodes.isEmpty
        case #selector(paste(_:)):
            return store.pasteboard.availableType(from: [DocumentStore.pasteboardType]) != nil
                || ImportedMedia.mayBeOn(store.pasteboard)
        case #selector(selectAll(_:)):
            return !store.levelGraph.nodes.isEmpty
        default:
            return true
        }
    }

    // MARK: Dropping media

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ImportedMedia.isOn(sender.draggingPasteboard) ? .copy : []
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        ImportedMedia.isOn(sender.draggingPasteboard) ? .copy : []
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        let at = Point2(x: (point.x - pan.x) / zoom, y: (point.y - pan.y) / zoom)
        guard store.importMedia(from: sender.draggingPasteboard, at: at) else { return false }
        window?.makeFirstResponder(self)
        return true
    }

    // MARK: Editing values and names

    private func beginValueEdit(node nodeID: NodeID, port: PaperEngine.Port) {
        guard let node = graph.node(nodeID), let layout = layouts[nodeID],
              let index = layout.ports.inputs.firstIndex(of: port)
        else { return }
        let literal = store.literal(for: port, of: node)
        let initial: String
        switch literal {
        case let .point(point): initial = "\(Value.format(point.x)), \(Value.format(point.y))"
        case let .size(size): initial = "\(Value.format(size.width)), \(Value.format(size.height))"
        default: initial = literal.summary
        }
        // A patch with outputs draws its values from the left of their column.
        beginEditing(in: layout.inputValueRect(index), text: initial, alignment: layout.hasOutputs ? .left : .right) { [store] text in
            guard let value = PatchEditorView.parse(text, as: port.type) else {
                NSSound.beep()
                return
            }
            store.setLiteral(value, node: nodeID, port: port.id)
        }
    }

    private func beginRename(_ nodeID: NodeID) {
        guard let node = graph.node(nodeID), let layout = layouts[nodeID] else { return }
        // Over the centered title, as it is drawn.
        let rect = CGRect(x: layout.frame.minX + 24, y: layout.frame.minY + 3, width: layout.frame.width - 48, height: 20)
        beginEditing(in: rect, text: store.title(for: node), alignment: .center) { [store] text in
            store.renamePatch(nodeID, to: text)
        }
    }

    static func parse(_ text: String, as type: PortType) -> Value? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        func numbers() -> [Double] {
            trimmed
                .replacingOccurrences(of: "×", with: ",")
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "x" })
                .compactMap { Double($0) }
        }
        // "nan", "inf" and "1e400" all read as numbers that a layer cannot be drawn or saved
        // with. One of them spoils the whole value; dropping it would change what was meant.
        if type == .point || type == .size, numbers().contains(where: { !$0.isFinite }) { return nil }
        switch type {
        case .number:
            return Double(trimmed).flatMap { $0.isFinite ? Value.number($0) : nil }
        case .text:
            return .text(text)
        case .point:
            let parts = numbers()
            if parts.count == 2 { return .point(Point2(x: parts[0], y: parts[1])) }
            if parts.count == 1 { return .point(Point2(x: parts[0], y: parts[0])) }
            return nil
        case .size:
            let parts = numbers()
            if parts.count == 2 { return .size(Size2(width: parts[0], height: parts[1])) }
            if parts.count == 1 { return .size(Size2(width: parts[0], height: parts[0])) }
            return nil
        case .color:
            return ColorValue(hex: trimmed).map(Value.color)
        case .bool:
            switch trimmed.lowercased() {
            case "on", "true", "1", "yes": return .bool(true)
            case "off", "false", "0", "no": return .bool(false)
            default: return nil
            }
        case .pulse, .array, .json:
            return nil
        }
    }

    private func beginEditing(in graphRect: CGRect, text: String, alignment: NSTextAlignment, commit: @escaping (String) -> Void) {
        endEditing(commit: true)
        let field = NSTextField(frame: viewRect(graphRect).insetBy(dx: -2, dy: -2))
        field.stringValue = text
        field.font = .systemFont(ofSize: max(11 * zoom, 9))
        field.alignment = alignment
        field.isBordered = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        addSubview(field)
        fieldEditor = field
        commitEdit = commit
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func endEditing(commit: Bool) {
        guard let field = fieldEditor else { return }
        let text = field.stringValue
        let action = commitEdit
        fieldEditor = nil
        commitEdit = nil
        field.delegate = nil
        field.removeFromSuperview()
        if commit { action?(text) }
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === fieldEditor else { return }
        endEditing(commit: true)
        if CanvasView.endedByKey(notification) { window?.makeFirstResponder(self) }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            endEditing(commit: false)
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    private func showOptions(node: NodeID, port: PaperEngine.Port, current: String, event: NSEvent) {
        let menu = NSMenu()
        let options = graph.node(node).map { store.options(for: port, of: $0) } ?? port.options
        for option in options {
            menu.addAction(option, checked: option == current) { [store] in
                store.setLiteral(.text(option), node: node, port: port.id)
            }
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func pickColor(node: NodeID, port: PaperEngine.Port, current: ColorValue) {
        colorTarget = (node, port.id)
        let panel = NSColorPanel.shared
        panel.showsAlpha = true
        panel.color = NSColor(srgbRed: current.red, green: current.green, blue: current.blue, alpha: current.alpha)
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        PatchEditorView.colorPanelHolder = ObjectIdentifier(self)
        panel.orderFront(nil)
    }

    /// Stops the shared color panel from sending its colors here, if it does. It outlives
    /// this view and every window, and would otherwise go on setting a patch that was let go
    /// of, or call a view that is gone.
    func releaseColorPanel() {
        let picking = colorTarget != nil
        colorTarget = nil
        // The panel cannot be asked whom it sends to; this view knows it was the last to
        // set it, and while it is picking nobody else has since (they would have to go
        // through a panel this view's picking keeps showing).
        guard picking, PatchEditorView.colorPanelHolder == ObjectIdentifier(self) else { return }
        PatchEditorView.colorPanelHolder = nil
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.setAction(nil)
    }

    /// The Patch Editor that last made the shared color panel send to it. Not a weak
    /// reference, which is already empty while the view is let go of (`deinit`).
    private static var colorPanelHolder: ObjectIdentifier?

    /// The patch and input the color panel is setting, if any: for tests.
    var colorPanelTarget: (node: NodeID, port: String)? { colorTarget }

    @objc private func colorPanelChanged(_ panel: NSColorPanel) {
        guard let target = colorTarget, graph.node(target.node) != nil,
              let color = panel.color.usingColorSpace(.sRGB)
        else { return }
        let value = ColorValue(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent)
        store.setLiteral(.color(value), node: target.node, port: target.port, interactive: true)
        store.endInteractiveSoon("Change Value")
    }

    // MARK: Patch Library

    /// Opens the Patch Library at a point in the graph; the chosen patch is placed there.
    public func showLibrary(at graphLocation: CGPoint? = nil) {
        popover?.close()
        // A popover needs a window to show from.
        guard window != nil else { return }
        // Asked for from the menu or Option-Space with the pointer over the graph: open
        // where the pointer is, as Return does. Otherwise in the middle of what is shown.
        var pointer: CGPoint?
        if graphLocation == nil, let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) { pointer = CGPoint(x: (point.x - pan.x) / zoom, y: (point.y - pan.y) / zoom) }
        }
        let location = graphLocation ?? pointer ?? CGPoint(
            x: (bounds.midX - pan.x) / zoom - PatchLayout.width / 2,
            y: (bounds.midY - pan.y) / zoom - 60
        )
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: PatchLibraryView(
            registry: store.registry,
            shelves: store.componentShelves, store: store,
            selectedLayerName: store.selectedLayer.flatMap { $0.kind == .screen ? nil : $0.name },
            selectedLayerKind: store.selectedLayer?.kind,
            selectedLayerIsScreen: store.selectedLayer?.isPage ?? false,
            containerName: store.containerForNewViews.name
        ) { [weak self, weak popover] item in
            popover?.close()
            self?.insert(item, at: location)
        })
        let anchor = viewRect(CGRect(x: location.x, y: location.y, width: 1, height: 1))
        popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
        self.popover = popover
    }

    private func insert(_ item: LibraryItem, at location: CGPoint) {
        // Step aside until the new patch does not sit exactly on top of another one.
        var spot = CGPoint(x: PatchGrid.snap(location.x), y: PatchGrid.snap(location.y))
        while layouts.values.contains(where: { abs($0.frame.minX - spot.x) < 12 && abs($0.frame.minY - spot.y) < 12 }) {
            spot.x += 24
            spot.y += 24
        }
        let position = Point2(x: spot.x, y: spot.y)
        let definition: PatchDefinition
        switch item {
        case let .view(type):
            // A view is a patch: it appears here in the graph, and in the outline inside
            // the selected container.
            store.addView(type, patchAt: position)
            window?.makeFirstResponder(self)
            return
        case let .custom(view):
            store.addExtensionView(view, patchAt: position)
            window?.makeFirstResponder(self)
            return
        case let .component(component, _):
            store.insertComponent(component)
            window?.makeFirstResponder(self)
            return
        case let .template(template):
            store.insertTemplate(template)
            window?.makeFirstResponder(self)
            return
        case let .patch(chosen):
            definition = chosen
        }
        if DocumentStore.touchPatchKinds.contains(definition.kind) {
            guard let layer = store.selectedLayer, layer.kind != .screen,
                  DocumentStore.fits(definition.kind, layer) else { return }
            store.addTouchPatch(definition.kind, for: layer.id, at: position)
        } else {
            store.addPatch(definition.kind, at: position)
        }
        window?.makeFirstResponder(self)
    }

    #if DEBUG
    @objc func injected() {
        PatchStyle.clearTextCache()
        needsLayout = true
        needsDisplay = true
    }
    #endif
}

struct PatchEditorRepresentable: NSViewRepresentable {
    let store: DocumentStore
    let location: DocumentStore.PatchLocation
    let graph: Graph
    let selection: Set<NodeID>
    let reveal: NodeID?
    /// Layer names appear on patches, so layer edits must redraw the graph too.
    let layers: Layer
    /// And the ports of component uses come from their definitions.
    var components: [ComponentDefinition] = []
    let libraryRequest: Int
    let fitRequest: Int
    var focusRequest: Int = 0
    var focusNodes: Set<NodeID> = []
    /// Whether `focusRequest` is newer than the last fit (`DocumentStore.patchFocusIsLatest`).
    var focusIsLatest = true
    /// Patches are drawn from their definitions, so a change of those redraws the graph too.
    var registryRevision = 0
    /// What the control under the pointer in the Tools panel reaches.
    var highlight: ToolHighlight?

    final class Coordinator {
        var libraryRequest = 0
        var fitRequest = 0
        var focusRequest = 0

        /// Records both requests and says which to carry out. A fit asked for in the same step
        /// as an Agent pane asks to frame what changed there loses to the focus, or the fit
        /// would throw it away. (Opening another level frames it by itself, in `update`.)
        func take(fit: Int, focus: Int) -> (fit: Bool, focus: Bool) {
            let fitChanged = fit != fitRequest
            let focusChanged = focus != focusRequest
            fitRequest = fit
            focusRequest = focus
            return (fitChanged && !focusChanged, focusChanged)
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.libraryRequest = libraryRequest
        // A fit asked for before the graph was shown is not done again when it first is: the
        // graph frames itself then.
        coordinator.fitRequest = fitRequest
        // Likewise a focus asked for before a fit that came after it is spent: a graph made
        // afresh does not frame an earlier card's patches over that fit.
        if !focusIsLatest { coordinator.focusRequest = focusRequest }
        return coordinator
    }

    func makeNSView(context: Context) -> PatchEditorView {
        PatchEditorView(store: store)
    }

    static func dismantleNSView(_ view: PatchEditorView, coordinator: Coordinator) {
        view.rememberViewport()
    }

    func updateNSView(_ view: PatchEditorView, context: Context) {
        view.update(
            graph: graph, selection: selection, reveal: reveal,
            layers: layers, components: components, registryRevision: registryRevision, highlight: highlight, location: location
        )
        if context.coordinator.libraryRequest != libraryRequest {
            context.coordinator.libraryRequest = libraryRequest
            view.showLibrary()
        }
        let asked = context.coordinator.take(fit: fitRequest, focus: focusRequest)
        if asked.fit {
            view.clearScopedFocus()
            view.frameContent()
        }
        if asked.focus {
            if !focusNodes.isEmpty {
                view.frameNodes(focusNodes)
            } else {
                view.frameContent(readable: true)
            }
        }
    }
}
