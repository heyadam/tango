import AppKit
import Foundation
import Observation
import PaperHost
import PaperEngine
import PaperModel

public enum CanvasTool: String, CaseIterable, Sendable {
    case select
    case view
    case ellipse
    case text

    var layerKind: LayerKind? {
        switch self {
        case .select: nil
        case .view: .view
        case .ellipse: .ellipse
        case .text: .text
        }
    }
}

/// What the leading sidebar of the document window shows: the outline of views or the
/// assistant's chat, switched like Xcode's navigators.
public enum SidebarMode: Sendable, Hashable {
    case views
    case assistant
}

/// The editor window's primary layout: Design (outline, graph/canvas, inspector, sidebar agent)
/// or Agent (chat-first workspace with inline edit cards and a summoned canvas/patch pane).
/// Per-window UI state only — never saved in the document.
public enum EditorViewMode: String, CaseIterable, Identifiable, Sendable, Hashable {
    case design
    case agent

    public var id: Self { self }

    public var title: String {
        switch self {
        case .design: "IDE"
        case .agent: "Agents"
        }
    }

    public var symbol: String {
        switch self {
        case .design: "square.3.layers.3d"
        case .agent: "sparkles"
        }
    }
}

/// Where the Viewer is presented: attached inside the editor window, or detached as an
/// independent floating panel. Per-window UI state only — never saved in the document.
public enum ViewerPlacement: String, CaseIterable, Identifiable, Sendable, Hashable {
    case floating
    case docked

    public var id: Self { self }
}

/// Which utility panel is shown in Agent mode's right sidebar.
public enum AgentSidebarTab: String, CaseIterable, Identifiable, Sendable, Hashable {
    case viewer
    case inspector
    case views

    public var id: Self { self }

    public var title: String {
        switch self {
        case .viewer: "Viewer"
        case .inspector: "Inspector"
        case .views: "Views"
        }
    }

    public var symbol: String {
        switch self {
        case .viewer: "iphone"
        case .inspector: "slider.horizontal.3"
        case .views: "square.3.layers.3d"
        }
    }
}

/// Which real editor surface is summoned beside the chat in Agent mode.
public enum AgentSurface: String, CaseIterable, Identifiable, Sendable, Hashable {
    case canvas
    case patches

    public var id: Self { self }

    public var title: String {
        switch self {
        case .canvas: "Canvas"
        case .patches: "Patches"
        }
    }

    public var symbol: String {
        switch self {
        case .canvas: "rectangle.dashed"
        case .patches: "point.3.connected.trianglepath.dotted"
        }
    }
}

/// The summoned editor pane shown beside the chat in Agent mode, scoped to a specific
/// agent edit or selection.
public struct AgentPane: Equatable, Sendable {
    public var surface: AgentSurface
    /// Concise caption describing what the pane is scoped to.
    public var title: String
    /// The transcript entry that summoned this pane, so its inline card can highlight as active
    /// and toggle-dismiss on a second click.
    public var sourceEntryID: UUID?
    /// Views touched by the edit, used to frame and select in Canvas.
    public var layerIDs: Set<LayerID>
    /// Patches (and view patches) touched by the edit, used to frame and select in Patch Editor.
    public var nodeIDs: Set<NodeID>
    /// Container level (`openView`) where the edit landed, if nested inside a view.
    public var level: LayerID?
    /// The components the ids live inside (`DocumentStore.scopePath`), entered or left when the
    /// pane is summoned; nil keeps whatever is being edited.
    public var scopePath: [ComponentID]?

    public init(
        surface: AgentSurface,
        title: String,
        sourceEntryID: UUID? = nil,
        layerIDs: Set<LayerID> = [],
        nodeIDs: Set<NodeID> = [],
        level: LayerID? = nil,
        scopePath: [ComponentID]? = nil
    ) {
        self.surface = surface
        self.title = title
        self.sourceEntryID = sourceEntryID
        self.layerIDs = layerIDs
        self.nodeIDs = nodeIDs
        self.level = level
        self.scopePath = scopePath
    }
}

/// The single owner of an open document. Every edit goes through `apply` (or the
/// interactive variants for drags), which is what makes undo and live preview uniform.
@Observable
public final class DocumentStore {
    var designSystems = DesignSystems.shared
    var reviewingLibrary: LibrarySnapshot?
    /// The whole document, as saved.
    public private(set) var fullDocument: Document {
        didSet {
            if oldValue.components != fullDocument.components { registryCache = nil }
            documentRevision &+= 1
            // A step of a drag or an open transaction (such as live-streamed assistant edits)
            // defers saving/web-asset sync until the drag or transaction finishes.
            if changesQuietly || transactionBase != nil {
                packageChangeDeferred = true
            } else {
                packageChangeDeferred = false
                onPackageChange?(package)
                scheduleWebAssets()
            }
        }
    }

    @ObservationIgnored let inspectionHistory = InspectionHistory()

    /// Counts changes of `fullDocument`, so what is worked out from it (and SwiftUI views
    /// checking whether a snapshot still matches) is kept without comparing whole documents.
    public private(set) var documentRevision = 0
    /// Set while a step of a drag that only changed values is stored: saving and keeping web
    /// assets wait for the end of the drag (`finishSkippedSettling`).
    @ObservationIgnored private var changesQuietly = false
    @ObservationIgnored private var packageChangeDeferred = false
    /// Whether some step of the drag under way was not settled, so its end settles once.
    @ObservationIgnored private var interactiveSkippedSettling = false
    /// Settles every step of a drag as every other edit is. Off, a step that only changes
    /// values settling never touches (`changesOnlyValues`) is stored as it is. For tests
    /// that compare the two.
    @ObservationIgnored var settlesEveryInteractiveStep = false

    /// The components being edited, outermost first. Empty when editing the document itself.
    public private(set) var scopePath: [ComponentID] = [] {
        didSet { syncRuntimeScope() }
    }

    struct PatchLocation: Hashable {
        let component: ComponentID?
        let level: LayerID?
    }

    struct PatchViewport {
        let center: CGPoint
        let zoom: CGFloat
    }

    var patchLocation: PatchLocation { PatchLocation(component: scope, level: openView) }
    @ObservationIgnored var patchViewports: [PatchLocation: PatchViewport] = [:]
    @ObservationIgnored private var componentNavigation: [ComponentID?: (level: LayerID?, selection: Set<NodeID>)] = [:]

    /// The component whose inside is being edited, if any.
    public var scope: ComponentID? { scopePath.last }

    /// What the editor is showing and changing: the document, or the inside of the component
    /// being edited presented as a document of its own (its root layer as the screen, its
    /// patches as the graph). All editing code works on this, so it works inside components.
    public var document: Document {
        scope.flatMap { fullDocument.inside(of: $0) } ?? fullDocument
    }

    @ObservationIgnored private(set) var assetStamps: [String: Int] = [:]
    private(set) var assetRevision = 0
    public var assets: [String: Data] {
        didSet {
            // The byte content of two different files can have the same Data hash.
            // Compare changed storage at write time. Reimporting an equal-sized file may
            // require a byte comparison. Inspection itself only reads the resulting stamps.
            assetRevision &+= 1
            for name in oldValue.keys where assets[name] == nil { assetStamps[name] = nil }
            for (name, data) in assets {
                if let old = oldValue[name], Self.sameAsset(old, data) { continue }
                assetStamps[name] = assetRevision
            }
            // Fonts the document carries are set as themselves before anything is laid out.
            FontBook.register(assets: assets)
            modelProblems = [:]
            onPackageChange?(package)
        }
    }

    /// Dictionary copies share the backing store of unchanged large files.
    static func sameAsset(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        let shared = a.withUnsafeBytes { lhs in b.withUnsafeBytes { rhs in lhs.baseAddress == rhs.baseAddress } }
        return shared || a == b
    }

    /// The fetched fonts and icons each Viewer or Canvas renderer drew in its last render,
    /// which the document keeps though nothing it stores names them (a cable chose them).
    /// Each report replaces that renderer's last, so what is no longer drawn can go.
    @ObservationIgnored var drawnWebAssets: [ObjectIdentifier: Set<String>] = [:]
    /// Every web asset seen in use this session. Only these are ever let go: a file the
    /// document came with that nothing here has asked for yet (one a script picks) stays.
    @ObservationIgnored var usedWebAssets: Set<String> = []
    @ObservationIgnored var webAssetsScheduled = false
    @ObservationIgnored var webAssetObserver: NSObjectProtocol?

    isolated deinit {
        if let webAssetObserver { NotificationCenter.default.removeObserver(webAssetObserver) }
        pendingEnd?.cancel()
    }

    /// Whether this store fetches what its document uses and keeps it. Off for stores that
    /// only make pictures, and in tests.
    @ObservationIgnored public var keepsWebAssets = false {
        didSet { if keepsWebAssets { startKeepingWebAssets() } }
    }

    /// Called with the new contents after every change, for saving.
    @ObservationIgnored public var onPackageChange: (@Sendable (DocumentPackage) -> Void)?
    /// The selected patches. A view is a patch, so this is the one selection there is: the
    /// outline, the canvas and the graph all show it.
    public var selectedNodes: Set<NodeID> = []
    /// The selected views: those whose patch is selected. Setting it selects those views'
    /// patches (and nothing else), and brings a single one into view in the graph.
    public var selectedLayers: Set<LayerID> {
        get {
            guard !selectedNodes.isEmpty else { return [] }
            return Set(document.graph.nodes.lazy
                .filter { $0.kind == PatchKind.view && self.selectedNodes.contains($0.id) }
                .compactMap(\.layerID))
        }
        set {
            guard newValue != selectedLayers else { return }
            let document = self.document
            let views = document.graph.nodes.filter { $0.kind == PatchKind.view && $0.layerID.map(newValue.contains) == true }
            // The graph goes to where these views' patches are, if they are not in sight.
            if !views.isEmpty, !views.allSatisfy({ document.shows($0, in: openContainer) }) {
                open(document.level(showing: Set(views.compactMap(\.layerID))))
            }
            selectedNodes = Set(views.map(\.id))
            if views.count == 1 { revealNode = views[0].id }
        }
    }
    /// The view whose level of the graph is open: the patches of the views directly in it
    /// and the patches kept there, not its own patch. nil is the screen. Stepping into a view
    /// (a double-click on its patch) opens it; new views and patches then go inside it.
    public private(set) var openView: LayerID?

    /// The container whose level is open: the open view, or the screen.
    public var openContainer: Layer { document.container(openView) }

    /// What the Patch Editor shows: the open level of the graph.
    public var levelGraph: Graph { document.levelGraph(of: openView) }

    /// From the screen down to the open view, for showing where one is.
    public var openPath: [Layer] { document.screen.path(to: openContainer.id) }

    /// Opens a view's level of the graph. Only a view that can hold others has one.
    public func open(_ id: LayerID?) {
        let target = document.container(id).id
        let next: LayerID? = target == document.screen.id ? nil : target
        guard next != openView else { return }
        openView = next
        // What is selected stays selected if it is still in sight.
        let shown = Set(levelGraph.nodes.map(\.id))
        if !selectedNodes.isSubset(of: shown) { selectedNodes.formIntersection(shown) }
        patchFocusIsLatest = false
    }

    /// Goes back out to the view the open one is in.
    public func closeView() {
        guard openView != nil else { return }
        open(document.screen.parent(of: openContainer.id)?.id)
    }

    /// Selects a patch wherever it is, opening its level, and scrolls to it.
    public func show(_ id: NodeID) {
        guard let node = document.graph.node(id) else { return }
        if !document.shows(node, in: openContainer) {
            open(node.layerID.map { document.level(showing: [$0]) } ?? node.home)
        }
        selectedNodes = [id]
        revealNode = id
    }

    /// `show`, for what asks to see a patch in the graph (Show in Graph, a cable's other end,
    /// what drives a value): in Agent mode, where the graph is in the summoned pane, the pane
    /// opens on Patches framing it. A click that only picks a patch (a flow's arrow on the
    /// Canvas) uses `show` and leaves the pane as it is.
    public func revealInGraph(_ id: NodeID) {
        show(id)
        guard let node = document.graph.node(id) else { return }
        bringGraphIntoView(title: title(for: node), nodeIDs: [id])
    }

    // MARK: Where the graph and the Canvas are

    /// For anything that needs the patch graph on screen: in Design mode it always is; in
    /// Agent mode it is in the summoned pane, which this opens on Patches, framing the ids
    /// given (with no title, the pane keeps what it frames and only changes surface).
    /// Returns whether the pane was opened just now: its graph is made and put in the window
    /// a moment later, so a request that needs it there (a popover) waits a turn.
    /// Go through this rather than checking `viewMode`, so a new feature works in both modes.
    @discardableResult
    public func bringGraphIntoView(title: String? = nil, layerIDs: Set<LayerID> = [], nodeIDs: Set<NodeID> = []) -> Bool {
        guard viewMode == .agent else {
            // In Design mode the graph is below the canvas unless it was hidden.
            guard !showsPatches else { return false }
            showsPatches = true
            return true
        }
        guard agentPane?.surface != .patches else { return false }
        if let title {
            summonAgentPane(AgentPane(surface: .patches, title: title, layerIDs: layerIDs, nodeIDs: nodeIDs))
        } else {
            setAgentPaneSurface(.patches)
        }
        return true
    }

    /// For anything that shows views on the Canvas: in Design mode they are selected where
    /// they are; in Agent mode the pane opens on the Canvas framing them.
    public func showOnCanvas(_ layers: Set<LayerID>, title: String) {
        if viewMode == .agent {
            summonAgentPane(AgentPane(surface: .canvas, title: title, layerIDs: layers))
        } else {
            selectedLayers = layers
        }
    }

    /// Whether the canvas is shown above the patch graph.
    public var showsCanvas = UserDefaults.standard.bool(forKey: DocumentStore.showsCanvasKey) {
        didSet {
            if !windowOnly { UserDefaults.standard.set(showsCanvas, forKey: DocumentStore.showsCanvasKey) }
            // Design mode always shows one of the two: hiding the canvas brings the graph back.
            if !showsCanvas, !showsPatches { showsPatches = true }
        }
    }

    /// Whether the patch graph is shown in Design mode (below the canvas when both are).
    public var showsPatches = DocumentStore.savedShowsPatches {
        didSet {
            if !windowOnly { UserDefaults.standard.set(showsPatches, forKey: DocumentStore.showsPatchesKey) }
            // Hiding the graph with the canvas hidden too shows the canvas instead.
            if !showsPatches, !showsCanvas { showsCanvas = true }
        }
    }
    public static let showsPatchesKey = "showsPatches"
    public static let showsCanvasKey = "showsCanvas"
    /// Set while a change is for this window only, so neither choice is saved for new windows.
    @ObservationIgnored private var windowOnly = false

    /// What a new window starts with for the graph. The canvas can be hidden as saved while
    /// the graph was hidden beside a canvas shown for one window only (a document of
    /// several screens): a window never opens with neither, so then the graph shows.
    static var savedShowsPatches: Bool {
        let defaults = UserDefaults.standard
        let patches = defaults.object(forKey: showsPatchesKey) as? Bool ?? true
        return patches || !defaults.bool(forKey: showsCanvasKey)
    }

    /// Shows the canvas in this window without making it what every new window starts with:
    /// for a document of several screens, which opens with them in sight.
    public func showCanvasForThisDocument() {
        setShowsCanvasForThisWindow(true)
    }

    /// Shows or hides the canvas in this window only, leaving what new windows start with
    /// alone (an outside agent's `set_window`). Hiding it with the graph hidden shows the graph.
    public func setShowsCanvasForThisWindow(_ shown: Bool) {
        guard showsCanvas != shown else { return }
        windowOnly = true
        showsCanvas = shown
        windowOnly = false
    }

    /// Shows or hides the patch graph in this window only (an outside agent's `set_window`).
    /// Hiding it with the canvas hidden shows the canvas.
    public func setShowsPatchesForThisWindow(_ shown: Bool) {
        guard showsPatches != shown else { return }
        windowOnly = true
        showsPatches = shown
        windowOnly = false
    }
    public var tool: CanvasTool = .select
    /// Whether the Viewer is open (floating or docked).
    public var showsViewer = true {
        didSet {
            guard showsViewer != oldValue else { return }
            if !showsViewer { wantsRendererDebugger = false }
            defer { endPickingIfViewerHidden() }
            guard viewMode == .agent, agentViewerPlacement == .docked else { return }
            if showsViewer {
                showsAgentInspector = true
                agentSidebarTab = .viewer
            } else if agentSidebarTab == .viewer {
                if agentPane != nil {
                    agentSidebarTab = .inspector
                } else {
                    showsAgentInspector = false
                }
            }
        }
    }
    /// Per-mode Viewer attachment: docked by default in both modes. Freely attachable or
    /// detachable in either mode (per-window UI state only).
    public var designViewerPlacement: ViewerPlacement = .docked
    public var agentViewerPlacement: ViewerPlacement = .docked
    /// Active Viewer placement for the current view mode.
    public var viewerPlacement: ViewerPlacement {
        get { viewMode == .design ? designViewerPlacement : agentViewerPlacement }
        set {
            if viewMode == .design {
                designViewerPlacement = newValue
            } else {
                agentViewerPlacement = newValue
            }
        }
    }
    /// Whether the Viewer is currently attached inside the editor window.
    public var isViewerDocked: Bool { viewerPlacement == .docked }
    /// Whether Design mode shows the docked Viewer's pane, at the window's edge right of the
    /// Inspector.
    public var showsDockedViewerPane: Bool {
        viewMode == .design && showsViewer && designViewerPlacement == .docked
    }
    /// Whether the docked Viewer slot is currently visible on screen in the editor window.
    public var isViewerVisibleInDock: Bool {
        guard showsViewer, isViewerDocked else { return false }
        if viewMode == .design { return true }
        return showsAgentInspector && agentSidebarTab == .viewer
    }
    /// Whether the Viewer is currently visible to the user (either floating or shown in its dock).
    public var isViewerVisible: Bool {
        guard showsViewer else { return false }
        return isViewerDocked ? isViewerVisibleInDock : true
    }
    /// Whether the Viewer shows the design tools beside or below the prototype (`docs/tools.md`).
    public var showsTools = true
    /// What the control under the pointer in the Tools panel reaches, lit up in the graph
    /// and the Viewer.
    public var toolHighlight: ToolHighlight?
    var managingAssets = false

    @discardableResult
    func changeAsset(_ name: String, data: Data?) -> Bool {
        guard transactionBase == nil, let original = assets[name], original != data,
              !AssetEntry.managed(name), data != nil || assetInventory(duplicates: [:]).contains(where: { $0.name == name && $0.uses.isEmpty })
        else { return false }
        finishInteractive()
        registerUndo(restoring: fullDocument, actionName: data == nil ? "Remove Asset" : "Replace Asset", files: assets)
        assets[name] = data
        documentRevision &+= 1
        return true
    }

    public var findingInPrototype = false
    /// Whether the Viewer is being recorded.
    public var isRecording = false
    /// The other prototypes shown beside this document's in its Viewer window, such as
    /// the variations agents are building. Empty for a store with no window.
    @ObservationIgnored public let viewerDeck = ViewerDeck()
    /// The JavaScript patch whose script is open for editing.
    public var editingScript: NodeID?
    /// The shader view whose code is open under the patch graph.
    public var editingShader: LayerID? {
        didSet {
            // The shader's code opens under the graph; in Agent mode that is the Patches pane.
            guard let id = editingShader, id != oldValue, let layer = document.layer(id) else { return }
            bringGraphIntoView(title: layer.name, layerIDs: [id])
        }
    }
    /// The editor window's primary layout mode (per-window UI state, never saved in the document).
    public var viewMode: EditorViewMode = .design
    /// The summoned Canvas or Patch Editor pane beside the chat in Agent mode.
    public var agentPane: AgentPane?
    /// Whether Agent mode's right sidebar (Viewer | Inspector | Views), at the window's edge in
    /// the workspace split, is open.
    public var showsAgentInspector = true {
        didSet { endPickingIfViewerHidden() }
    }
    /// Active segment of Agent mode's right sidebar.
    public var agentSidebarTab: AgentSidebarTab = .viewer {
        didSet { endPickingIfViewerHidden() }
    }
    /// Picking a view needs a Viewer to click in: once it is out of sight the next click
    /// there, perhaps much later, is a touch again.
    private func endPickingIfViewerHidden() {
        if isPickingViewerView, !isViewerVisible { isPickingViewerView = false }
    }
    /// One-shot Viewer picking mode toggled from the Agent composer: the next click in the Viewer
    /// references the clicked view in the composer instead of sending a touch.
    public var isPickingViewerView = false
    /// Whether the leading sidebar is open, and whether it shows the views or the assistant.
    public var showsSidebar = true
    public var sidebarMode: SidebarMode = .views
    /// Whether the chat history sidebar is open in Agent mode (collapsed by default so the
    /// conversation owns the window).
    public var showsAgentSidebar = false
    /// Whether the floating Cmd-K Quick-Prompt HUD is visible over the workspace.
    public var showsQuickPrompt = false
    /// Whether the Inspector, on the trailing edge, is open.
    public var showsInspector = true
    /// What the person has pointed the assistant at for their next message: views, patches,
    /// pictures and videos. The assistant's composer shows them and sends them.
    public var assistantReferences: [AssistantReference] = []
    /// The refs agents gave what they made, kept while the document is open so a later batch
    /// can name what an earlier one made. Ids only; a ref whose thing is gone is ignored.
    @ObservationIgnored public var agentRefs = AgentRefs()
    /// Everyone with variations of this document live, by who they are: the chats with teams
    /// of variations, and the store of outside agents' variations. When one variation is
    /// applied the others are told (`variationApplied(_:by:)`), so only one set is ever live.
    /// Each answers whether it is still there to be told.
    @ObservationIgnored var variationHolders: [ObjectIdentifier: (AppliedVariation) -> Bool] = [:]
    @ObservationIgnored private var transactionHolds = 0
    @ObservationIgnored private var holdsOwnTransaction = false
    /// Bumped to ask the assistant's composer to take the keyboard.
    public private(set) var assistantFocusRequest = 0
    public func requestAssistantFocus() { assistantFocusRequest += 1 }

    /// Whether an outside agent (through the MCP server) changed this document, or this
    /// variation, a moment ago: the Viewer shows it working until a while after its last call.
    public private(set) var isExternallyActive = false
    @ObservationIgnored private var externalActivityTask: Task<Void, Never>?

    /// Marks the store as worked on by an outside agent for `duration` after this call. The
    /// window is long enough to span the thinking between one call and the next, so the
    /// Viewer's working overlay stays on through a run instead of blinking off between calls.
    public func noteExternalAgentActivity(duration: TimeInterval = 6) {
        externalActivityTask?.cancel()
        isExternallyActive = true
        let seconds = max(duration, 0.05)
        externalActivityTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.isExternallyActive = false
            self?.externalActivityTask = nil
        }
    }

    /// Plays steps on the prototype for the person to watch, in place of the newest Viewer:
    /// for tests that only count what was handed over.
    @ObservationIgnored var onReplay: (([ViewerSnapshot.Step], LayerID?) -> Void)?

    /// The Viewers running this document, oldest first. The newest is the one whose runtime
    /// feeds the patch graph its live values (`runtime`) and plays the assistant's replays;
    /// when it closes, the one before takes over, so a second Viewer never leaves the first
    /// cut off. Every one hears of new patch definitions.
    @ObservationIgnored private var viewers: [(id: ObjectIdentifier, view: WeakViewer)] = []
    @ObservationIgnored var sendPhotoSelection: ((UUID, [String], PrototypeHost) -> Void)?
    @ObservationIgnored var sendPhotoSheet: ((PhotoSheetEvent) -> Void)?
    struct WeakViewer { weak var view: ViewerView? }

    @ObservationIgnored private var wantsRendererDebugger = false

    func requestRendererDebugger() {
        guard !isRecording else { return }
        wantsRendererDebugger = true
        setViewerVisible(true)
        if let viewer = runningViewers.last(where: { $0.window != nil }) {
            openPendingDebugger(in: viewer)
        }
    }

    func openPendingDebugger(in viewer: ViewerView) {
        guard wantsRendererDebugger, showsViewer else { return }
        wantsRendererDebugger = false
        if !isRecording { viewer.openRendererDebugger() }
    }

    /// A Viewer started running this document.
    func attach(_ viewer: ViewerView) {
        let id = ObjectIdentifier(viewer)
        viewers.removeAll { $0.id == id || $0.view.view == nil }
        viewers.append((id, WeakViewer(view: viewer)))
        runtime = viewer.runtime
    }

    /// A Viewer closed. Takes its runtime, which outlives it a moment in `deinit`, and the
    /// renderer whose drawn fonts and icons it reported.
    func detach(_ id: ObjectIdentifier, runtime closed: Runtime, renderer: ObjectIdentifier) {
        viewers.removeAll { $0.id == id || $0.view.view == nil }
        if runtime === closed { runtime = viewers.last?.view.view?.runtime }
        setDrawnWebAssets([], by: renderer)
    }

    /// The Viewers that run this document now, oldest first.
    var runningViewers: [ViewerView] { viewers.compactMap(\.view.view) }

    /// Shows in the Viewer what an agent just did to its own copy of the prototype. Only
    /// when there is something to watch: the Viewer is open, the setting is on, and the
    /// steps touch the prototype (a look alone would only start it over under the person).
    /// `from` is the screen the agent's run started on; nil is the first.
    public func replayInViewer(_ steps: [ViewerSnapshot.Step], from start: LayerID? = nil) {
        let touches = steps.contains { step in
            switch step {
            case .wait, .look: false
            default: true
            }
        }
        guard touches, showsViewer, ViewerView.showsAssistantTouches else { return }
        if let onReplay { return onReplay(steps, start) }
        runningViewers.last?.replay(steps, from: start)
    }

    /// Bumped a few times a second while the prototype runs, so views showing live values refresh.
    public private(set) var liveTick = 0
    /// Bumped to ask the Viewer to start the prototype over.
    public private(set) var restartToken = 0
    /// Bumped to ask the Patch Editor to open the Patch Library.
    public private(set) var libraryRequest = 0
    /// Bumped to ask the Patch Editor to fit the whole graph in view.
    public private(set) var fitRequest = 0 {
        didSet { patchFocusIsLatest = false }
    }
    @ObservationIgnored var foundPort: (ref: PortRef, output: Bool)?
    /// Set to ask the Patch Editor to scroll a patch into view.
    public var revealNode: NodeID?
    /// The Inspector property a dragged cable is hovering over.
    public var cableDropProperty: ViewInput?

    @ObservationIgnored private var baseRegistry: PatchRegistry
    @ObservationIgnored private var registryCache: PatchRegistry?
    /// Counts changes of the patch definitions themselves, as when an extension is
    /// installed or switched off, so what shows them is drawn again.
    public private(set) var registryRevision = 0
    /// The patch definitions, plus the ports of this document's components.
    public var registry: PatchRegistry {
        _ = registryRevision
        if let registryCache { return registryCache }
        let built = baseRegistry.with(components: fullDocument.components)
        registryCache = built
        return built
    }

    @ObservationIgnored public var undoManager: UndoManager?
    /// Profile the currently inspected Viewer. Re-enabling starts a fresh sample.
    public var showPatchPerformance = false {
        didSet {
            configureProfiler()
            for observer in frameObservers.values { observer() }
            for viewer in viewers { viewer.view.view?.requestProfileFrame() }
        }
    }

    private func configureProfiler() {
        runtime?.patchProfiler = showPatchPerformance ? PatchProfiler(now: { CACurrentMediaTime() }) : nil
    }

    /// The running prototype, owned by the Viewer.
    @ObservationIgnored public weak var runtime: Runtime? {
        didSet {
            if oldValue !== runtime {
                oldValue?.patchProfiler = nil
                configureProfiler()
            }
            syncRuntimeScope()
        }
    }
    @ObservationIgnored private var frameObservers: [ObjectIdentifier: () -> Void] = [:]
    @ObservationIgnored private var framesSinceLiveTick = 0
    /// Where Copy, Cut and Paste go: the system's, or a private one in tests, so running
    /// them never replaces what the person copied.
    @ObservationIgnored public var pasteboard: NSPasteboard = .general
    /// Set while Agents mode's chat is in this window: attaches the pictures on the
    /// pasteboard to the chat and says whether there were any. In Agents mode a picture
    /// pasted anywhere in the window goes to the chat, Edit > Paste in the graph included.
    @ObservationIgnored public var pastesPicturesIntoChat: (() -> Bool)?
    /// Undos waiting for the open transaction to register its step (`registerUndoWithStep`).
    @ObservationIgnored private var afterTransactionUndo: [() -> Void] = []
    @ObservationIgnored private var interactiveBase: Document?
    /// Whether the change under way already has its undo step: one that ends "soon" registers
    /// it at its first step, so the document is edited at once (closing it asks to save) and
    /// whatever comes after it is undone after it.
    @ObservationIgnored private var interactiveRegistered = false
    @ObservationIgnored private var transactionBase: Document?
    @ObservationIgnored private var pendingEnd: Task<Void, Never>?
    @ObservationIgnored private var splitsNextUndo = false
    @ObservationIgnored var propertyDropTargets: [ViewInput: () -> CGRect?] = [:]
    /// Which marker registered each drop target, so a marker that leaves takes only its own.
    @ObservationIgnored var propertyDropOwners: [ViewInput: ObjectIdentifier] = [:]

    public init(package: DocumentPackage = DocumentPackage(), registry: PatchRegistry = .standard) {
        self.fullDocument = Self.settled(package.document, registry: registry)
        self.assets = package.assets
        self.baseRegistry = registry
        self.copies = package.extensions
        FontBook.register(assets: package.assets)
        remember(registry.extensions)
    }

    /// A store of its own holding this document as it is now, with the same patches and
    /// extensions and no window or undo: what an agent builds on without touching this one.
    public func privateCopy() -> DocumentStore {
        let copy = DocumentStore(package: DocumentPackage(document: fullDocument, assets: assets, extensions: copies), registry: baseRegistry)
        copy.designSystems = designSystems
        return copy
    }

    /// A document as a store holds it, normalized and with its published ports settled:
    /// what a prototype of it runs, for one run without a store (`ViewerSnapshot`).
    static func settled(_ document: Document, registry: PatchRegistry) -> Document {
        var document = document
        document.normalize(measure: registry.with(components: document.components).height)
        registry.settlePublished(in: &document)
        return document
    }

    /// The best copy known of each extension, by id: the one the document came with, or
    /// the installed one, which takes its place. Kept when an extension is removed from
    /// this Mac, so a document that uses it goes on carrying it.
    @ObservationIgnored private var copies: [String: [String: Data]]

    private func remember(_ set: ExtensionSet) {
        for member in set.members where member.isAvailable {
            let id = member.package.id
            // A document made with a newer version than is installed here goes on
            // carrying that one, so saving it on this Mac does not take it back a version.
            if let files = copies[id], let carried = try? PaperExtension(files: files), carried.id == id,
               carried.version > member.package.version { continue }
            copies[id] = member.package.files
        }
        copiesRevision += 1
    }

    /// The document as it is saved, with a copy of each extension it uses.
    public var package: DocumentPackage {
        let used = usedExtensionIDs
        return DocumentPackage(document: fullDocument, assets: assets, extensions: copies.filter { used.contains($0.key) })
    }

    /// The ids of the extensions the document uses. Worked out again only when the
    /// document changed, since the window asks every time it is drawn.
    public var usedExtensionIDs: Set<String> {
        let document = fullDocument
        if let known = usedCache, known.revision == documentRevision { return known.ids }
        let ids = document.usedExtensionIDs
        usedCache = (documentRevision, ids)
        return ids
    }
    @ObservationIgnored private var usedCache: (revision: Int, ids: Set<String>)?

    /// The views that have a touch patch attached (Tap, Interaction and the rest) in what is
    /// being edited: for the outline's hand on each row, without a scan of the graph per row.
    public var layersWithTouchPatches: Set<LayerID> {
        // Read so what shows this is drawn again when the document changes; what is being
        // edited is worked out only when the answer is not known.
        _ = fullDocument
        if let known = touchCache, known.revision == documentRevision, known.scope == scope { return known.layers }
        let layers = Set(document.graph.nodes.lazy.filter { DocumentStore.touchPatchKinds.contains($0.kind) }.compactMap(\.layerID))
        touchCache = (documentRevision, scope, layers)
        return layers
    }
    @ObservationIgnored private var touchCache: (revision: Int, scope: ComponentID?, layers: Set<LayerID>)?

    /// How many views anywhere in the document use each component (`useCount(of:)` for every
    /// one at once), worked out again only when the document changed.
    public var componentUseCounts: [ComponentID: Int] {
        let document = fullDocument
        if let known = useCountCache, known.revision == documentRevision { return known.counts }
        var counts: [ComponentID: Int] = [:]
        func count(_ layer: Layer) {
            if let id = layer.component?.id { counts[id, default: 0] += 1 }
            for child in layer.children { count(child) }
        }
        count(document.screen)
        for component in document.components { count(component.root) }
        useCountCache = (documentRevision, counts)
        return counts
    }
    @ObservationIgnored private var useCountCache: (revision: Int, counts: [ComponentID: Int])?

    /// Why a model file a scene names shows nothing, by asset name, for the Inspector: asked
    /// of a renderer once per file rather than every time the Inspector is drawn. Forgotten
    /// whenever the assets change.
    @ObservationIgnored var modelProblems: [String: String?] = [:]

    /// Forgets what a renderer that is gone drew, so its web assets are not kept for it.
    func forgetDrawnWebAssets(by renderer: ObjectIdentifier) {
        guard drawnWebAssets.removeValue(forKey: renderer) != nil else { return }
        scheduleWebAssets()
    }

    /// The copies this document carries of the extensions it uses, to tell the registry
    /// what the patches of one that is not installed look like, and to offer it.
    public var carriedExtensions: [PaperExtension] {
        let used = usedExtensionIDs
        if let known = carriedCache, known.used == used, known.revision == copiesRevision { return known.value }
        let value = used.sorted().compactMap { id -> PaperExtension? in
            guard let files = copies[id], let package = try? PaperExtension(files: files), package.id == id else { return nil }
            return package
        }
        carriedCache = (used, copiesRevision, value)
        return value
    }
    @ObservationIgnored private var carriedCache: (used: Set<String>, revision: Int, value: [PaperExtension])?
    @ObservationIgnored private var copiesRevision = 0

    /// The definitions a prototype of this document runs with: the built-in patches and
    /// those of the extensions. The ports of components are not among them; a running
    /// prototype has its components expanded.
    public var runtimeRegistry: PatchRegistry { baseRegistry }

    /// Replaces the patch definitions. The document is left as it is: a patch whose
    /// extension has gone keeps its place, its values and its cables.
    public func setRegistry(_ registry: PatchRegistry) {
        guard registry.extensions != baseRegistry.extensions else { return }
        remember(registry.extensions)
        baseRegistry = registry
        registryCache = nil
        registryRevision += 1
        for viewer in runningViewers { viewer.registryChanged() }
    }

    // MARK: Editing inside a component

    /// The id of the stand-in instance that runs in the Viewer while a component is edited.
    private func previewInstance(of component: ComponentID) -> LayerID { component }

    /// What the Viewer runs: the document, or while a component is being edited, that
    /// component on its own in the middle of an empty screen.
    public var runtimeDocument: Document {
        guard let scope, let definition = fullDocument.component(scope) else { return fullDocument }
        let screen = DeviceTemplate.iPhone18Pro.size
        let size = definition.root.value(.size).sizeValue
        var instance = definition.instance(at: Point2(
            x: ((screen.width - size.width) / 2).rounded(), y: ((screen.height - size.height) / 2).rounded()
        ))
        instance.id = previewInstance(of: scope)
        var preview = Document(screen: Layer(
            id: ComponentExpansion.derive(scope, scope), name: "Preview", kind: .screen,
            properties: [.fill: .color(ColorValue(hex: "#F2F2F7")!)], children: [instance]
        ))
        preview.components = fullDocument.components
        return preview
    }

    private func syncRuntimeScope() {
        if let runtime { configureInspection(runtime) }
    }

    func configureInspection(_ runtime: Runtime) {
        guard let scope, let definition = fullDocument.component(scope) else {
            runtime.inspectionMap = nil
            return
        }
        let instance = previewInstance(of: scope)
        let root = definition.root.id
        runtime.inspectionMap = { $0 == root ? instance : ComponentExpansion.derive(instance, $0) }
    }

    /// Starts editing the inside of a component. `restoring` returns to the level and
    /// selection it was last left with in this document session; without it (the assistant,
    /// which adds where the editor is) it opens at the component's top with nothing selected.
    public func enterComponent(_ id: ComponentID, restoring: Bool = true) {
        guard !scopePath.contains(id) else { return }
        showScope(scopePath + [id], restoring: restoring)
    }

    /// Edits inside exactly these components, outermost first (empty: the document itself), as
    /// entering and leaving them one at a time would. Ignored when one of them is gone.
    ///
    /// Remembers the level and selection of the definition being left. Different instances
    /// edit the same definition, so they share its last place in this document session.
    /// `restoring` goes back to the one being shown's; without it, its top level, unselected,
    /// and nothing is remembered either, so the assistant's visits leave the person's places.
    public func showScope(_ path: [ComponentID], restoring: Bool = true) {
        guard path != scopePath, Set(path).count == path.count,
              path.allSatisfy({ fullDocument.component($0) != nil })
        else { return }
        if restoring { componentNavigation[scope] = (openView, selectedNodes) }
        scopePath = path
        let saved = restoring ? componentNavigation[scope] : nil
        let container = document.container(saved?.level)
        openView = container.id == document.screen.id ? nil : container.id
        selectedNodes = saved?.selection.intersection(levelGraph.nodes.map(\.id)) ?? []
        revealNode = nil
        patchFocusIsLatest = false
    }

    /// Goes back out one level. `restoring` as for `enterComponent`.
    public func exitComponent(restoring: Bool = true) {
        guard !scopePath.isEmpty else { return }
        showScope(Array(scopePath.dropLast()), restoring: restoring)
    }

    /// Runs `change` on what is being edited and returns the whole document that results.
    ///
    /// Every edit ends by making the graph agree with the layers again (one view patch per
    /// layer), so a new layer gets its patch, and a deleted one loses it, in the same undo step.
    private func changing(_ full: Document, _ change: (inout Document) -> Void) -> Document {
        edited(full, change).document
    }

    /// The same, saying whether the result was settled. With `lightly`, a change that only
    /// moved values settling never touches (`changesOnlyValues`: a drag's positions, sizes and
    /// slider values) is left as it is, since settling would change nothing; anything else is
    /// settled as always.
    private func edited(
        _ full: Document, lightly: Bool = false, _ change: (inout Document) -> Void
    ) -> (document: Document, settled: Bool, changed: Bool) {
        var result: Document
        if let scope {
            // The component being edited is gone (undone away, say): change nothing rather
            // than apply an edit meant for the component to the screen.
            guard var view = full.inside(of: scope) else { return (full, true, false) }
            change(&view)
            result = full.merging(inside: view, of: scope)
        } else {
            result = full
            change(&result)
        }
        guard result != full else { return (result, true, false) }
        if lightly, !settlesEveryInteractiveStep, Self.changesOnlyValues(from: full, to: result) { return (result, false, true) }
        settle(&result)
        return (result, true, true)
    }

    /// Makes the graph agree with the layers again and keeps published ports and cables true.
    private func settle(_ document: inout Document) {
        document.forgetUncabledShaderCode()
        // One registry for both: normalizing adds and removes view patches, never a
        // component's Input or Output patches, so the components' ports stay as they were.
        let registry = baseRegistry.with(components: document.components)
        document.normalize(measure: registry.height)
        registry.settlePublishedKnowingComponents(in: &document)
    }

    // MARK: Editing

    /// Makes one undoable change.
    public func apply(_ actionName: String, _ change: (inout Document) -> Void) {
        if pendingEnd != nil { finishInteractive() }
        let before = fullDocument
        let after = changing(before, change)
        guard after != before else { return }
        fullDocument = after
        pruneSelection()
        if transactionBase == nil { registerUndo(restoring: before, actionName: actionName) }
    }

    /// What an edit can be put back to: the whole document, also while a component is open,
    /// and its files (a component from an extension brings pictures among the assets).
    public struct Snapshot {
        fileprivate let document: Document
        fileprivate let assets: [String: Data]
        /// The whole document as it was, components included, whatever was being edited.
        public var wholeDocument: Document { document }
    }

    public var snapshot: Snapshot { Snapshot(document: fullDocument, assets: assets) }

    /// Puts the document and its files back as they were in `snapshot`: the library
    /// components a failed step adopted and the pictures it copied in go too. One undo step,
    /// or part of the transaction that is open. The selection keeps what is still there.
    public func restore(_ snapshot: Snapshot, actionName: String = "Revert") {
        if pendingEnd != nil { finishInteractive() }
        if assets.count != snapshot.assets.count || assets != snapshot.assets { assets = snapshot.assets }
        guard fullDocument != snapshot.document else { return }
        let before = fullDocument
        fullDocument = snapshot.document
        pruneSelection()
        if transactionBase == nil { registerUndo(restoring: before, actionName: actionName) }
    }

    /// Makes the document as it is now the starting point of a sketch: what `SketchChanges`
    /// later compares against. It is about the whole document, also while a component is open.
    public func markBaseline(source: String? = nil) {
        finishInteractive()
        let before = fullDocument
        var after = before
        after.sketch = Sketch(source: source ?? before.sketch?.source, baseline: Sketch.Baseline(before))
        guard after != before else { return }
        fullDocument = after
        if transactionBase == nil { registerUndo(restoring: before, actionName: "Mark Starting Point") }
    }

    /// Runs several edits as one undo step. Used when one request makes many changes,
    /// such as a batch from the assistant or an outside agent. Uses the shared hold counter
    /// so concurrent live builders know another writer touched the document.
    public func transaction(_ actionName: String, _ body: () -> Void) {
        holdTransaction()
        defer { releaseTransaction(actionName) }
        body()
    }

    /// Opens a transaction that stays open across turns of the event loop, for edits that
    /// arrive over time but are one step to the person (an assistant's batch applied as the
    /// model writes it). False when one is already open, which then takes these edits too.
    @discardableResult
    public func beginTransaction() -> Bool {
        guard transactionBase == nil else { return false }
        if pendingEnd != nil { finishInteractive() }
        transactionBase = fullDocument
        return true
    }

    /// A transaction several holders share, such as chats building the document at once:
    /// the first hold opens it (unless one is open already, which then takes these edits)
    /// and the last release closes it, so overlapping batches are one undo step and none
    /// is left applying its edits a step at a time when another finishes first.
    public func holdTransaction() {
        if transactionHolds == 0 { holdsOwnTransaction = beginTransaction() }
        transactionHolds += 1
        holdsBegun += 1
    }

    /// How many holds have begun, ever: a holder that sees it move knows another began after it.
    public private(set) var holdsBegun = 0

    public func releaseTransaction(_ actionName: String) {
        guard transactionHolds > 0 else { return }
        transactionHolds -= 1
        guard transactionHolds == 0, holdsOwnTransaction else { return }
        holdsOwnTransaction = false
        endTransaction(actionName)
    }

    /// How many hold the shared transaction: more than one means another is building too.
    public var transactionHolders: Int { transactionHolds }

    public func endTransaction(_ actionName: String) {
        guard let before = transactionBase else { return }
        transactionBase = nil
        if packageChangeDeferred {
            packageChangeDeferred = false
            onPackageChange?(package)
            scheduleWebAssets()
        }
        let waiting = afterTransactionUndo
        afterTransactionUndo = []
        guard before != fullDocument else { return }
        registerUndo(restoring: before, actionName: actionName)
        for register in waiting { register() }
    }

    /// Registers an undo that belongs to the step being made, after that step's own: now
    /// when no transaction is open, else once the open one has registered its step, so the
    /// two are undone together. Dropped if the transaction changes nothing in the end.
    func registerUndoWithStep(_ register: @escaping () -> Void) {
        if transactionBase == nil { register() } else { afterTransactionUndo.append(register) }
    }

    /// Whether a transaction is open.
    public var inTransaction: Bool { transactionBase != nil }

    /// Starts a continuous change such as a drag. Changes made with `interactive` until
    /// `endInteractive` collapse into one undo step.
    public func beginInteractive() {
        if interactiveBase == nil { interactiveBase = fullDocument }
    }

    /// A gesture (a drag on the canvas or in the graph) starts: a change from a control
    /// still waiting to end is ended now, so the two are undone apart.
    public func beginGesture() { finishPendingChange() }

    /// Ends a change from a control with no "finished" event (`endInteractiveSoon`) now,
    /// if one is waiting to end. A drag under way is left alone.
    public func finishPendingChange() {
        if pendingEnd != nil { finishInteractive() }
    }

    public func interactive(_ change: (inout Document) -> Void) {
        beginInteractive()
        let (after, settled, changed) = edited(fullDocument, lightly: true, change)
        guard changed else { return }
        guard !settled else {
            // Settling can undo the change: nothing to store then.
            if after != fullDocument { fullDocument = after }
            return
        }
        // Only values moved, so which extensions are used did not.
        let used = usedCache?.revision == documentRevision ? usedCache : nil
        interactiveSkippedSettling = true
        changesQuietly = true
        fullDocument = after
        changesQuietly = false
        if let used { usedCache = (documentRevision, used.ids) }
    }

    /// Settles what the drag's steps left unsettled (by then a change of nothing, kept as a
    /// guard), and tells of the change they kept quiet: once, at the end.
    private func finishSkippedSettling() {
        if interactiveSkippedSettling {
            interactiveSkippedSettling = false
            var settled = fullDocument
            settle(&settled)
            if settled != fullDocument { fullDocument = settled }
        }
        if packageChangeDeferred {
            packageChangeDeferred = false
            onPackageChange?(package)
            scheduleWebAssets()
        }
    }

    public func endInteractive(_ actionName: String) {
        pendingEnd?.cancel()
        pendingEnd = nil
        finishSkippedSettling()
        guard let before = interactiveBase else { return }
        interactiveBase = nil
        let registered = interactiveRegistered
        interactiveRegistered = false
        guard before != fullDocument else { return }
        pruneSelection()
        // A transaction open meanwhile (an assistant's batch) takes this change into its own
        // step; registering it here as well would undo to a document from inside the batch.
        if !registered, transactionBase == nil { registerUndo(restoring: before, actionName: actionName) }
    }

    /// Closes any change still in progress as its own undo step, now. For something that
    /// arrives from outside (an agent's edit) in the middle of the person's.
    public func finishInteractive(_ actionName: String = "Change") {
        pendingEnd?.cancel()
        pendingEnd = nil
        finishSkippedSettling()
        guard let before = interactiveBase, before != fullDocument else {
            interactiveBase = nil
            interactiveRegistered = false
            return
        }
        // A change whose step was registered when it began needs no step now, nor a split.
        let registered = interactiveRegistered
        endInteractive(actionName)
        guard !registered else { return }
        // Undo steps registered in one pass of the event loop are one step. Whatever is
        // registered next in this pass starts a group of its own, so it is undone separately
        // from the change just closed. Nothing is opened until then: an empty group would
        // be an undo that does nothing.
        splitsNextUndo = true
        DispatchQueue.main.async { [weak self] in self?.splitsNextUndo = false }
    }

    /// Ends an interactive change shortly after the last update. For controls that report a
    /// stream of values with no "finished" event, such as the color picker.
    public func endInteractiveSoon(_ actionName: String) {
        // Saving reads what the document is now, not what it was when the stream began.
        if packageChangeDeferred {
            packageChangeDeferred = false
            onPackageChange?(package)
        }
        if let before = interactiveBase, !interactiveRegistered, before != fullDocument {
            interactiveRegistered = true
            pruneSelection()
            if transactionBase == nil { registerUndo(restoring: before, actionName: actionName) }
        }
        pendingEnd?.cancel()
        pendingEnd = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.endInteractive(actionName)
        }
    }

    func applyLibrary(_ document: PaperModel.Document, files: [String: Data], name: String) {
        finishInteractive()
        let before = snapshot
        var next = document
        settle(&next)
        if files != assets { assets = files }
        fullDocument = next
        pruneSelection()
        registerUndo(restoring: before.document, actionName: "Update " + name, files: before.assets)
    }

    private func registerUndo(restoring previous: Document, actionName: String, files: [String: Data]? = nil) {
        guard let undoManager else { return }
        if splitsNextUndo {
            splitsNextUndo = false
            if undoManager.groupingLevel == 1 {
                undoManager.endUndoGrouping()
                undoManager.beginUndoGrouping()
            }
        }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                // A change still under way is part of what is undone: its end must not come
                // later and register a step on top of the undo.
                store.pendingEnd?.cancel()
                store.pendingEnd = nil
                store.interactiveBase = nil
                store.interactiveRegistered = false
                store.finishSkippedSettling()
                let current = store.fullDocument
                let currentFiles = files == nil ? nil : store.assets
                if let files { store.assets = files }
                store.fullDocument = previous
                store.pruneSelection()
                store.registerUndo(restoring: current, actionName: actionName, files: currentFiles)
            }
        }
        undoManager.setActionName(actionName)
    }

    private func pruneSelection() {
        // Undo can remove the component being edited.
        while let last = scopePath.last, fullDocument.component(last) == nil { scopePath.removeLast() }
        // The open view can be deleted, or stop being something that holds views.
        if let openView, document.container(openView).id != openView { self.openView = nil }
        let nodeIDs = Set(document.graph.nodes.map(\.id))
        if !selectedNodes.isSubset(of: nodeIDs) { selectedNodes.formIntersection(nodeIDs) }
        // An editor open on something that is gone closes.
        if let script = editingScript, !nodeIDs.contains(script) { editingScript = nil }
        if let shader = editingShader, document.layer(shader) == nil { editingShader = nil }
        // Keep the summoned Agent pane's scoped ids pruned to what still exists in the document,
        // when it is the component (or document) they belong to that is being edited.
        if var pane = agentPane, pane.scopePath.map({ $0 == scopePath }) ?? true {
            let layerIDs = Set(document.screen.flattened.map(\.id))
            pane.layerIDs.formIntersection(layerIDs)
            pane.nodeIDs.formIntersection(nodeIDs)
            if let level = pane.level, document.container(level).id != level { pane.level = nil }
            if pane != agentPane { agentPane = pane }
        }
    }

    // MARK: Live preview plumbing

    /// Starts the prototype over, and with it the others shown beside it in the Viewer.
    public func restartPrototype() {
        restartToken += 1
        for slot in viewerDeck.slots where slot.store !== self {
            // On the screen this one starts on, where the other still has it: a touch
            // mirrored across them should land on the same screen in each.
            slot.store.previewScreen = previewScreen.flatMap { slot.store.isScreen($0) ? $0 : nil }
            slot.store.restartPrototype()
        }
    }

    /// The screen the Viewer is showing, when the prototype has screens.
    public private(set) var viewerScreen: LayerID?

    /// The screen the Viewer starts on, when the person asked to preview from one
    /// (`preview(from:)`); nil is the first screen. For this window only.
    public var previewScreen: LayerID?
    public func requestPatchLibrary() {
        // In Agent mode the graph is in the summoned pane: open it on Patches first, and ask
        // once it is made and in its window (a new graph takes a request made before it as
        // done, and the Library is a popover that needs a window to show from).
        if bringGraphIntoView() {
            DispatchQueue.main.async { [weak self] in self?.libraryRequest += 1 }
        } else {
            libraryRequest += 1
        }
    }
    public func requestFitPatches() {
        patchViewports[patchLocation] = nil
        fitRequest += 1
    }

    /// Patch > Show All Patches: the whole graph in view. In Agent mode the graph is in the
    /// summoned pane, which this opens on Patches first. A graph made afresh takes a fit asked
    /// before it as done and frames itself at a readable size, so the one this opens is told
    /// to fit all of it instead (`takeGraphOpensFitted`).
    public func showAllPatches() {
        if bringGraphIntoView() { graphOpensFitted = true }
        requestFitPatches()
    }

    @ObservationIgnored private var graphOpensFitted = false

    /// For the next patch graph made: whether it opens fitted whole. Answered once.
    func takeGraphOpensFitted() -> Bool {
        defer { graphOpensFitted = false }
        return graphOpensFitted
    }

    /// Bumped to make the Canvas show every screen again.
    public private(set) var canvasFitRequest = 0 {
        didSet { canvasFocusIsLatest = false }
    }
    public func requestFitCanvas() { canvasFitRequest += 1 }

    /// Bumped to make the Canvas zoom smoothly onto the current selection (used when summoning
    /// Canvas from an inline edit card in Agent mode).
    public private(set) var canvasFocusRequest = 0
    public func requestFocusCanvas() {
        canvasFocusRequest += 1
        canvasFocusIsLatest = true
    }
    /// Whether the Canvas was last asked to focus rather than to fit. A pane made afresh
    /// (the Agent pane is made each time it is summoned) carries out only the latest of the
    /// two, or it would frame an earlier card's views over a fit asked for since.
    public private(set) var canvasFocusIsLatest = false

    /// Bumped to make the Patch Editor frame a specific subset of nodes (used when summoning
    /// Patches from an inline edit card in Agent mode).
    public private(set) var patchFocusRequest = 0
    public var patchFocusNodes: Set<NodeID> = []
    public func requestFocusPatches(_ nodes: Set<NodeID>) {
        patchFocusNodes = nodes
        patchFocusRequest += 1
        patchFocusIsLatest = true
    }
    /// The same for the Patch Editor: any fit since (opening a level, Fit) wins over a focus.
    public private(set) var patchFocusIsLatest = false

    func addFrameObserver(_ owner: AnyObject, _ callback: @escaping () -> Void) {
        frameObservers[ObjectIdentifier(owner)] = callback
    }

    func removeFrameObserver(_ owner: AnyObject) {
        frameObservers[ObjectIdentifier(owner)] = nil
    }

    /// Code that a cable brings to a shader view's Code input is known only while the
    /// prototype runs. When code arrives that is not the view's own, it is remembered on
    /// the view, so its inputs become ports of the patch. This is the document catching up
    /// with what is running, not an edit: it is not an undo step.
    func noteArrivingShaderCode() {
        guard let runtime else { return }
        noteArrivingShaderCode(from: runtime)
    }

    /// The same without a Viewer: runs the prototype for a moment by itself to see what
    /// code its cables bring. For an agent, whose next step may cable to an input that
    /// only the arriving code declares.
    public func settleArrivingShaderCode() {
        guard document.graph.connections.contains(where: { $0.to.port == ShaderUse.codePort }) else { return }
        let trial = Runtime(document: runtimeDocument, registry: runtimeRegistry)
        for _ in 0..<3 { trial.tick(dt: 1.0 / 60) }
        noteArrivingShaderCode(from: trial)
    }

    private func noteArrivingShaderCode(from runtime: Runtime) {
        guard scope == nil, interactiveBase == nil else { return }
        var found: [LayerID: String] = [:]
        for connection in document.graph.connections where connection.to.port == ShaderUse.codePort {
            guard let layer = document.graph.node(connection.to.node)?.layerID, let stored = document.layer(layer)?.shader,
                  let running = runtime.resolved.find(layer)?.shader?.source,
                  running != stored.source, running != stored.arriving,
                  ShaderSource.interface(of: running).error == nil else { continue }
            found[layer] = running
        }
        guard !found.isEmpty else { return }
        let after = changing(fullDocument) { document in
            for (layer, code) in found { document.screen.update(layer) { $0.shader?.arriving = code } }
        }
        if after != fullDocument { fullDocument = after }
    }

    /// Called by the Viewer after each frame of the running prototype.
    func frameDidTick() {
        noteArrivingShaderCode()
        // The Canvas marks the screen the Viewer is on; it changes only when a screen does.
        let showing = runtime.flatMap { $0.navigation.hasPages ? $0.navigation.current : nil }
        if showing != viewerScreen { viewerScreen = showing }
        for observer in frameObservers.values { observer() }
        framesSinceLiveTick += 1
        if framesSinceLiveTick >= 4 {
            framesSinceLiveTick = 0
            liveTick &+= 1
        }
    }

    /// The live value of a layer property in the running prototype.
    public func liveValue(_ property: LayerProperty, of layer: LayerID) -> Value? {
        runtime?.resolvedLayer(layer)?.value(property)
    }
}


// MARK: Changes settling leaves alone

extension DocumentStore {
    /// Whether `after` differs from `before`, a settled document, only in stored values that
    /// settling (`Document.normalize`, `PatchRegistry.settlePublished`) neither reads nor
    /// changes: so `after` is settled too. That is a view's properties (but for padding,
    /// which settling splits, and the layout and scrolling that make its type), the inputs of
    /// its component, shader, scene or drawn view, a patch's place and literals (but for a
    /// component's Input and Output patches, which make its ports), and a comment's place and
    /// size; each new value finite. The tree, the patches, the cables and everything else
    /// stay as they were. Asked for every step of a drag, so it stops at the first difference
    /// it does not allow.
    static func changesOnlyValues(from before: Document, to after: Document) -> Bool {
        guard before.version == after.version, before.sketch == after.sketch,
              before.components.count == after.components.count,
              sameShape(before.screen, after.screen), sameShape(before.graph, after.graph) else { return false }
        for (old, new) in zip(before.components, after.components) {
            guard old.id == new.id, old.name == new.name, old.library == new.library, old.summary == new.summary,
                  old.placement == new.placement, sameShape(old.root, new.root), sameShape(old.graph, new.graph) else { return false }
        }
        return true
    }

    /// Properties whose change settling has to see: padding is split into its sides, and
    /// layout and scrolling make a view another type.
    private static let settledProperties: Set<LayerProperty> = [.padding, .layout, .scrolls]

    /// Whether only values changed between two dictionaries of them: none went, and each that
    /// came or changed is finite.
    private static func onlyValuesChanged<Key: Hashable>(_ old: [Key: Value], _ new: [Key: Value], except: (Key) -> Bool = { _ in false }) -> Bool {
        guard old != new else { return true }
        for key in old.keys where new[key] == nil { return false }
        for (key, value) in new where old[key] != value {
            guard value.isFinite, !except(key) else { return false }
        }
        return true
    }

    private static func sameShape(_ old: Layer, _ new: Layer) -> Bool {
        guard old.id == new.id, old.kind == new.kind, old.name == new.name, old.page == new.page, old.source == new.source,
              old.children.count == new.children.count,
              onlyValuesChanged(old.properties, new.properties, except: settledProperties.contains) else { return false }
        if old.component != new.component {
            guard let a = old.component, let b = new.component, a.id == b.id, onlyValuesChanged(a.inputs, b.inputs) else { return false }
        }
        if old.shader != new.shader {
            guard let a = old.shader, let b = new.shader, a.source == b.source, a.arriving == b.arriving,
                  onlyValuesChanged(a.inputs, b.inputs) else { return false }
        }
        if old.custom != new.custom {
            guard let a = old.custom, let b = new.custom, a.kind == b.kind, a.inputCount == b.inputCount,
                  onlyValuesChanged(a.inputs, b.inputs) else { return false }
        }
        if old.scene != new.scene {
            guard let a = old.scene, let b = new.scene, a.objects.count == b.objects.count,
                  onlyValuesChanged(a.values, b.values) else { return false }
            for (x, y) in zip(a.objects, b.objects) {
                guard x.id == y.id, x.name == y.name, x.shape == y.shape, x.model == y.model,
                      onlyValuesChanged(x.values, y.values) else { return false }
                // Anything else an object holds is compared whole.
                var plain = x
                plain.values = y.values
                guard plain == y else { return false }
            }
        }
        // Anything else a view holds is compared whole, but for what was allowed above.
        var plain = old
        plain.properties = new.properties
        plain.component = new.component
        plain.shader = new.shader
        plain.custom = new.custom
        plain.scene = new.scene
        plain.children = new.children
        guard plain == new else { return false }
        for (a, b) in zip(old.children, new.children) where !sameShape(a, b) { return false }
        return true
    }

    private static func sameShape(_ old: Graph, _ new: Graph) -> Bool {
        guard old.nodes.count == new.nodes.count, old.comments.count == new.comments.count,
              old.connections == new.connections, old.tools == new.tools else { return false }
        for (a, b) in zip(old.nodes, new.nodes) where a != b {
            // A picker's Options are its value port's choices: a change of ports.
            guard a.id == b.id, a.kind != PatchKind.componentInput, a.kind != PatchKind.componentOutput,
                  a.kind != PatchKind.picker || a.inputs["options"] == b.inputs["options"],
                  b.position.x.isFinite, b.position.y.isFinite, onlyValuesChanged(a.inputs, b.inputs) else { return false }
            var plain = a
            plain.position = b.position
            plain.inputs = b.inputs
            guard plain == b else { return false }
        }
        for (a, b) in zip(old.comments, new.comments) where a != b {
            guard b.origin.x.isFinite, b.origin.y.isFinite, b.size.width.isFinite, b.size.height.isFinite else { return false }
            var plain = a
            plain.origin = b.origin
            plain.size = b.size
            guard plain == b else { return false }
        }
        return true
    }
}

/// What `AssistantToolbox` batches named with `ref`, by kind of thing.
public struct AgentRefs: Equatable {
    public var layers: [String: LayerID] = [:]
    public var nodes: [String: NodeID] = [:]
    /// Design tools, by the ref an `add_design_tool` gave.
    public var tools: [String: UUID] = [:]
    public init() {}
}
