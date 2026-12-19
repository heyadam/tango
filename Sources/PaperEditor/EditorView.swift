import PaperEngine
import PaperGallery
import PaperModel
import SwiftUI

/// The app's scenes. The app target is only an `@main` wrapper around this.
public struct EditorScene: Scene {
    public init() {
        // Only the app listens for agents; papertool and tests never get here.
        DesignSystems.shared.start()
        AgentService.shared.startIfEnabled()
        DeviceLink.shared.makesPrototype = PhoneDesignRelay.openNewPrototype
        DeviceLink.shared.offersModels = { PhoneDesignRelay.offered() }
        DeviceLink.shared.startIfEnabled()
        EditorPreferences.appearance().apply()
    }

    public var body: some Scene {
        DocumentGroup(newDocument: { PaperDocument(package: DocumentPackage(document: .blank())) }) { file in
            EditorView(store: file.document.store, fileURL: file.fileURL)
                // Revert To gives the document a new store: everything bound to the old one
                // (canvas, graph, Viewer, assistant) is made again for it.
                .id(ObjectIdentifier(file.document.store))
                .keepsWindowOpener()
                .opensSharedPrototypeAsCopy(file.fileURL)
                .task { await DesignSystems.shared.refreshLocalSources() }
        }
        .defaultSize(width: 1440, height: 900)
        .commands { EditorCommands() }

        // Presented at launch in place of the Open panel a document app would show.
        Window("Welcome to tango", id: WelcomeView.windowID) {
            WelcomeView()
                .keepsWindowOpener()
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .containerBackground(.thickMaterial, for: .window)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .defaultPosition(.center)
        .keyboardShortcut("1", modifiers: [.command, .shift])

        Window("Example Gallery", id: GalleryView.windowID) {
            GalleryView()
        }
        .defaultSize(width: 980, height: 760)

        Window("Design Systems", id: DesignSystemsView.windowID) {
            DesignSystemsView(systems: .shared)
                .keepsWindowOpener()
                .onOpenURL { url in DesignSystems.shared.pendingLink = url }
        }
        .handlesExternalEvents(matching: ["install"])
        .defaultSize(width: 850, height: 620)

        Window("Extensions", id: ExtensionManagerView.windowID) {
            ExtensionManagerView()
        }
        .defaultSize(width: 900, height: 640)

        Settings {
            AgentSettingsView(service: AgentService.shared)
        }
    }
}

/// The document window, assembled from standard containers: a sidebar with the outline of
/// views or the assistant, then the workspace split (`WorkspaceSplitView`): in IDE mode the
/// patch graph, the Inspector and the docked Viewer at the window's edge.
/// The graph is the main workspace: every view is a patch in it. The canvas is an optional
/// pane above it. Drawing tools sit on the Canvas. Only the surfaces themselves (patch
/// graph, canvas, viewer) are custom-drawn.
public struct EditorView: View {
    @Bindable var store: DocumentStore
    @Environment(\.undoManager) private var undoManager
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var assistant: AssistantChats
    /// The window this sits in, for `AssistantNotifier` to bring forward.
    @State private var window = WindowFinder.Found()
    /// What this window's prototype is called on the link while it has no file.
    @State private var untitledPrototype = UUID().uuidString
    /// Lazily owns the single live Viewer controller shared between floating and docked surfaces.
    @State private var viewerSession = ViewerSession()
    private let fileURL: URL?
    /// Whether the window takes back its saved mode and Viewer placements when it appears.
    /// papertool sets them itself before showing the window, so it turns this off.
    private let restoresWindowState: Bool
    /// What is installed on this Mac; a change there changes what this document's patches do.
    private let extensions: ExtensionStore
    @State private var extensionReview: ExtensionReview?
    @State private var dismissedOffers: Set<ExtensionStore.Offer> = []
    /// Only fade workspace switches after the first mode change so initial window open is instant.
    @State private var hasSwitchedMode = false
    /// The window's mode and where each mode puts the Viewer, restored with the window
    /// when the app opens again (window state, never saved in the document).
    /// Nil in a window the app did not restore, which opens in the mode Settings chooses.
    @SceneStorage("viewMode") private var savedViewMode: EditorViewMode?
    @SceneStorage("designViewerPlacement") private var savedDesignPlacement: ViewerPlacement = .docked
    @SceneStorage("agentViewerPlacement") private var savedAgentPlacement: ViewerPlacement = .docked

    /// What an outside agent sees this document called.
    private var documentName: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }

    /// Matches the Viewer toggle icon to the active screen's device form factor.
    private var viewerSymbol: String {
        switch ViewerMode(store.fullDocument) {
        case .device(.macBookPro), .resizable: "macwindow"
        default: "iphone"
        }
    }

    // A fixed ToolbarSpacer can collapse inside NavigationSplitView. Let the
    // dividers disappear first when macOS needs room for the controls.
    private func toolbarDivider(placement: ToolbarItemPlacement) -> some ToolbarContent {
        ToolbarItem(placement: placement) {
            HStack { Divider() }
                .frame(width: 1, height: 16)
                .accessibilityHidden(true)
        }
        .sharedBackgroundVisibility(.hidden)
        .visibilityPriority(.init(lowerThan: .low))
    }

    /// `assistant` is given by `papertool`, to show conversations it has prepared.
    public init(
        store: DocumentStore, fileURL: URL? = nil, assistant: AssistantChats? = nil, extensions: ExtensionStore = .shared,
        restoresWindowState: Bool = true
    ) {
        self.store = store
        self.fileURL = fileURL
        self.restoresWindowState = restoresWindowState
        self.extensions = extensions
        // Opus while the assistant is being tested; `.standard` leaves the choice to the account.
        _assistant = State(initialValue: assistant ?? AssistantChats(store: store, model: AssistantSettings.model(), fast: AssistantSettings.fast(), agents: AssistantSettings.agents()))
    }

    private func useInstalledExtensions() {
        store.setRegistry(extensions.registry(carrying: store.carriedExtensions))
    }

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: {
                let shown = store.viewMode == .design ? store.showsSidebar : store.showsAgentSidebar
                return shown ? .all : .detailOnly
            },
            set: { visibility in
                let shown = visibility != .detailOnly
                if store.viewMode == .design {
                    store.showsSidebar = shown
                } else {
                    store.showsAgentSidebar = shown
                }
            }
        )
    }

    /// IDE mode's workspace: the graph, the Inspector, and the docked Viewer at the window's
    /// edge, in one native split (`WorkspaceSplitView`). The graph takes a window resize.
    private var designPanes: [WorkspacePane] {
        [
            WorkspacePane(
                id: "graph", minWidth: 360, idealWidth: 600, holdingPriority: .init(250),
                content: AnyView(DesignGraphArea(store: store))
            ),
            WorkspacePane(
                id: "inspector", minWidth: 260, maxWidth: 440, idealWidth: 300, holdingPriority: .init(270),
                isShown: store.showsInspector,
                setShown: { [store] in store.showsInspector = $0 },
                content: AnyView(store.showsInspector ? AnyView(InspectorView(store: store)) : AnyView(Color.clear))
            ),
            WorkspacePane(
                id: "viewer", minWidth: 200, idealWidth: 340, holdingPriority: .init(265),
                isShown: store.showsDockedViewerPane,
                setShown: { [store] in store.setViewerVisible($0) },
                // Only while it is shown: the Viewer moves into the pane's stage when it appears.
                content: store.showsDockedViewerPane
                    ? AnyView(DockedViewerPane(store: store, session: viewerSession, extensions: extensions))
                    : AnyView(Color.clear)
            ),
        ]
    }

    /// Agents mode's workspace: the chat, the Canvas or Patches pane it summons, and the right
    /// sidebar (Viewer | Inspector | Views). The chat takes a window resize.
    private var agentPanes: [WorkspacePane] {
        [
            WorkspacePane(
                id: "chat", minWidth: 360, idealWidth: 600, holdingPriority: .init(250),
                content: AnyView(AgentChatSurface(store: store, chats: assistant))
            ),
            WorkspacePane(
                id: "pane", minWidth: 340, idealWidth: 480, holdingPriority: .init(255),
                isShown: store.agentPane != nil,
                setShown: { [store] shown in if !shown { store.dismissAgentPane() } },
                content: store.agentPane != nil ? AnyView(AgentWorkspacePane(store: store)) : AnyView(Color.clear)
            ),
            WorkspacePane(
                id: "sidebar", minWidth: 300, maxWidth: 620, idealWidth: 390, holdingPriority: .init(270),
                isShown: store.showsAgentInspector,
                setShown: { [store] in store.showsAgentInspector = $0 },
                content: store.showsAgentInspector
                    ? AnyView(AgentRightSidebar(store: store, session: viewerSession, extensions: extensions, viewerSymbol: viewerSymbol))
                    : AnyView(Color.clear)
            ),
        ]
    }

    public var body: some View {
        // One root NavigationSplitView for both Design and Agent modes so macOS preserves the
        // full-height sidebar safe-area inset under the traffic lights and the unified toolbar
        // tracking separator cleanly across every mode switch.
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            // A ZStack, not a Group: a Group hands its modifiers to each branch, so the column
            // width would be set twice and each side would keep its own width.
            ZStack {
                switch store.viewMode {
                case .design:
                    switch store.sidebarMode {
                    case .views: LayerSidebar(store: store)
                    case .assistant: AssistantView(chats: assistant)
                    }
                case .agent:
                    AgentChatSidebar(chats: assistant)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 520)
            .toolbar {
                if store.viewMode == .design {
                    ToolbarItem {
                        Picker("Sidebar", selection: $store.sidebarSwitch) {
                            Label("Views", systemImage: "square.3.layers.3d").tag(SidebarMode?.some(.views))
                            Label("Agent", systemImage: "sparkles").tag(SidebarMode?.some(.assistant))
                        }
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                        .overlay(alignment: .topTrailing) {
                            if store.sidebarMode == .views, assistant.working > 0 || assistant.hasAnyUnseenAnswer {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: 6, height: 6)
                                    .offset(x: -2, y: 2)
                                    .allowsHitTesting(false)
                            }
                        }
                        .help("Show the views or the agent (Option-Command-A)")
                    }
                    // One contextual button after the switch in either mode so the segmented control
                    // stays anchored in place when switching between Views and Assistant.
                    ToolbarItem {
                        switch store.sidebarMode {
                        case .views:
                            Button("Group", systemImage: "folder.badge.plus") {
                                store.groupSelectedLayers()
                            }
                            .disabled(store.selectedLayers.subtracting([store.document.screen.id]).isEmpty || store.selectionHasScreen)
                            .help("Put the selected views in a new view (Command-G)")
                        case .assistant:
                            Button("New Chat", systemImage: "square.and.pencil") { assistant.newChat() }
                                .disabled(assistant.current.isEmpty)
                                .help("Start another chat (Option-Command-N). The others keep going, and the document keeps every change.")
                        }
                    }
                }
            }
        } detail: {
            VStack(spacing: 0) {
                // What the document needs that this Mac lacks, said once above the workspace.
                ExtensionOffers(
                    store: store, extensions: extensions, dismissed: $dismissedOffers, review: $extensionReview
                )
                ZStack {
                    switch store.viewMode {
                    case .design:
                        WorkspaceSplitView(
                            name: "IDE", panes: designPanes, animates: !reduceMotion, store: store, chats: assistant
                        )
                        .modifier(ModeFadeIn(enabled: hasSwitchedMode && !reduceMotion))
                    case .agent:
                        WorkspaceSplitView(
                            name: "Agents", panes: agentPanes, animates: !reduceMotion, store: store, chats: assistant
                        )
                        .modifier(ModeFadeIn(enabled: !reduceMotion))
                    }
                }
            }
            // The single live Viewer controller sits outside the mode switch so moving between
            // Design and Agent — or attaching and detaching — never restarts the prototype.
            .background(ViewerPane(
                store: store, session: viewerSession, extensions: extensions,
                coveredBySheet: extensionReview != nil,
                isWorking: assistant.isBuildingDocument || store.isExternallyActive
            ))
            // A paired iPhone gets what the Viewer gets in both modes.
            .background(DeviceLinkBridge(
                store: store, name: documentName, fileURL: fileURL, link: .shared, session: viewerSession, chats: assistant,
                untitled: untitledPrototype
            ))
            .overlay(alignment: .topTrailing) {
                AgentActivityBadge(service: AgentService.shared)
            }
            .overlay(alignment: .bottom) {
                if store.viewMode == .design, store.showsQuickPrompt {
                    QuickPromptHUD(store: store, chats: assistant)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: store.showsQuickPrompt)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: AgentService.shared.activeTool != nil)
        }
        .sheet(isPresented: $store.managingAssets) {
            AssetManager(store: store)
        }
        .sheet(isPresented: $store.findingInPrototype) {
            FindInPrototype(store: store)
        }
        .sheet(item: $extensionReview) { review in
            ExtensionReviewSheet(review: review, extensions: extensions)
        }
        // Installing, updating or switching off an extension reaches every open document.
        .onAppear { useInstalledExtensions() }
        .onChange(of: extensions.revision) { useInstalledExtensions() }
        // Where one is: the component being edited, then the views stepped into.
        .navigationSubtitle((
            (store.scope.flatMap { store.fullDocument.component($0) }.map { ["Editing \($0.name)"] } ?? [])
                + (store.openView != nil ? [store.openPath.map(\.name).joined(separator: " › ")] : [])
        ).joined(separator: ": "))
        // Keep the workspace picker independent of the changing tools on either side.
        .toolbar {
            // Going back out of a component is always available in both modes.
            if store.scope != nil, store.openView == nil {
                ToolbarItem(placement: .navigation) {
                    Button("Done", systemImage: "chevron.backward") { store.exitComponent() }
                        .labelStyle(.titleAndIcon)
                        .tint(.accentColor)
                        .help("Finish editing this component (Command-Escape)")
                }
            }
            if store.viewMode == .design {
                ToolbarItem(placement: .navigation) {
                    InsertMenu(store: store)
                }
            } else {
                ToolbarItem(placement: .navigation) {
                    Button("New Chat", systemImage: "square.and.pencil") {
                        assistant.newChat()
                        store.requestAssistantFocus()
                    }
                    .disabled(assistant.current.isEmpty)
                    .help("Start another chat (Option-Command-N). The document keeps every change.")
                }
            }
            toolbarDivider(placement: .navigation)
            ToolbarItemGroup(placement: .navigation) {
                Toggle("Canvas", systemImage: "rectangle.dashed", isOn: $store[surface: .canvas])
                    .help(store.viewMode == .design
                        ? "Show or hide the Canvas (Option-Command-C)"
                        : "Show or hide the Canvas beside the chat (Option-Command-C)")
                Toggle("Patches", systemImage: "point.3.connected.trianglepath.dotted", isOn: $store[surface: .patches])
                    .help(store.viewMode == .design
                        ? "Show or hide the patch graph (Option-Command-P)"
                        : "Show or hide the patch graph beside the chat (Option-Command-P)")
                if store.viewMode == .design {
                    Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") {
                        store.requestFitPatches()
                        store.requestFitCanvas()
                    }
                    .help("Fit the patch graph and Canvas in view")
                }
            }
            ToolbarItem(placement: .principal) {
                Picker("Workspace", selection: Binding(
                    get: { store.viewMode },
                    set: { store.setViewMode($0) }
                )) {
                    Text("IDE").tag(EditorViewMode.design)
                    Text("Agents").tag(EditorViewMode.agent)
                }
                .pickerStyle(.segmented)
                .overlay(alignment: .topTrailing) {
                    if store.viewMode == .design, assistant.working > 0 || assistant.hasAnyUnseenAnswer {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .offset(x: -3, y: 3)
                            .allowsHitTesting(false)
                    }
                }
                .disabled(!store.canSwitchViewMode)
                .help(store.canSwitchViewMode
                    ? "Switch between IDE (Option-Command-1) and Agents (Option-Command-2)"
                    : "Finish recording to switch modes: the movie keeps the Viewer where it began")
            }
            .visibilityPriority(.high)
            // The screen is sized for a device; a component's root is not a screen.
            if store.scope == nil {
                ToolbarItem {
                    DevicePicker(store: store)
                }
                .visibilityPriority(.low)
            }
            ToolbarItemGroup {
                if ToolsPanelView.hasAnyControls(store) {
                    Toggle("Tools", systemImage: "slider.horizontal.3", isOn: $store.showsTools)
                        .help("Show or hide the design tools in the Viewer")
                }
                Button {
                    store.restartPrototype()
                } label: {
                    Label("Restart", systemImage: "arrow.counterclockwise")
                        .symbolEffect(.rotate.counterClockwise, value: store.restartToken)
                }
                .help("Restart the prototype in the Viewer (Command-R)")
            }
            toolbarDivider(placement: .automatic)
            ToolbarItemGroup {
                DeviceLinkButton(link: .shared)
                SharePrototypeLink(store: store, name: documentName)
            }
            .visibilityPriority(.low)
            toolbarDivider(placement: .automatic)
            if store.viewMode == .design {
                ToolbarItem {
                    Toggle("Inspector", systemImage: "sidebar.trailing", isOn: $store.showsInspector)
                        .help("Show or hide the Inspector")
                }
            } else {
                ToolbarItem {
                    Toggle("Sidebar", systemImage: "sidebar.trailing", isOn: $store.showsAgentInspector)
                        .help("Show or hide the right sidebar (Viewer, Inspector, and Views)")
                }
            }
            // Last in the toolbar, right of the sidebar toggle: the Viewer sits at the window's edge.
            ToolbarItem {
                Toggle("Viewer", systemImage: viewerSymbol, isOn: Binding(
                    get: { store.isViewerVisible },
                    set: { store.setViewerVisible($0) }
                ))
                .help("Show or hide the Viewer (Option-Command-V)")
            }
            .visibilityPriority(.high)
        }
        .sheet(item: $store.reviewingLibrary) { library in
            LibraryReview(store: store, library: library)
        }
        .sheet(isPresented: Binding(
            get: { store.editingScript != nil },
            set: { if !$0 { store.editingScript = nil } }
        )) {
            if let id = store.editingScript, let node = store.document.graph.node(id) {
                ScriptEditor(store: store, node: node)
            } else {
                // The patch went (undo, the assistant) while its script was open.
                Color.clear.frame(width: 1, height: 1).onAppear { store.editingScript = nil }
            }
        }
        .onAppear {
            store.undoManager = undoManager
            if restoresWindowState {
                store.restoreWindowState(
                    viewMode: savedViewMode ?? EditorPreferences.openingMode(), designPlacement: savedDesignPlacement, agentPlacement: savedAgentPlacement
                )
                // Kept now, so the window comes back in this mode even if it never switches.
                if savedViewMode == nil { savedViewMode = store.viewMode }
            }
            OpenDocuments.shared.open(store, name: documentName)
            AssistantNotifier.shared.watch(assistant, store: store, window: window, name: documentName)
            if appearsActive { OpenDocuments.shared.bringToFront(store) }
            // A prototype of several screens is opened where they can be seen side by side,
            // without changing what other windows open with.
            if !store.screens.isEmpty { store.showCanvasForThisDocument() }
            if assistant.chats.count > 1 { store.showsAgentSidebar = true }
            if let launch = WelcomePromptLaunch.shared.consume(for: store, hasFile: fileURL != nil) {
                assistant.setModel(launch.model)
                store.sidebarMode = .assistant
                store.showsSidebar = true
                store.showsViewer = true
                // Asked for from a paired phone, with tango perhaps behind another app: this
                // is still the window to send, so the phone plays what it asked for.
                if launch.fromPhone {
                    OpenDocuments.shared.bringToFront(store)
                    // The phone that asked is told which prototype is its new one. A new
                    // document has no file, so this is the id it is sent under.
                    PhoneDesignRelay.newPrototypes.opened(prototype: untitledPrototype)
                }
                assistant.current.force3D = launch.force3D
                Task { await assistant.current.send(launch.prompt, references: launch.fromPhone ? launch.references : nil) }
            }
        }
        // No chat goes on answering, or keeps its Node program, and no agent edits a document,
        // once its window is gone. Only when it closes: a window tab put behind another
        // disappears too, and stays open for both.
        .background(WindowCloseWatcher { [assistant, store] in
            OpenDocuments.shared.close(store)
            AssistantNotifier.shared.forget(assistant)
            assistant.closeAll()
        })
        // Which window a notification about this document's chats brings forward.
        .background(WindowFinder(found: window))
        .onChange(of: store.viewMode) { _, mode in
            // Restoring the window's mode as it opens is not a switch to fade.
            if let saved = savedViewMode, mode != saved { hasSwitchedMode = true }
            savedViewMode = mode
        }
        .onChange(of: store.designViewerPlacement) { _, placement in savedDesignPlacement = placement }
        .onChange(of: store.agentViewerPlacement) { _, placement in savedAgentPlacement = placement }
        .onChange(of: documentName) { _, name in
            OpenDocuments.shared.open(store, name: name)
            AssistantNotifier.shared.watch(assistant, store: store, window: window, name: name)
        }
        .onChange(of: appearsActive) { _, active in
            if active { OpenDocuments.shared.bringToFront(store) }
        }
        .onChange(of: undoManager) { _, manager in store.undoManager = manager }
        .focusedSceneValue(\.documentStore, store)
        .focusedSceneValue(\.assistantChats, assistant)
    }
}

extension DocumentStore {
    /// The toolbar and View menu address the same surfaces. IDE can show both,
    /// while Agents shares one optional pane between them.
    subscript(surface surface: AgentSurface) -> Bool {
        get {
            if viewMode == .agent { return agentPane?.surface == surface }
            return surface == .canvas ? showsCanvas : showsPatches
        }
        set {
            if viewMode == .agent {
                guard newValue != self[surface: surface] else { return }
                if newValue { setAgentPaneSurface(surface) } else { dismissAgentPane() }
            } else if surface == .canvas {
                showsCanvas = newValue
            } else {
                showsPatches = newValue
            }
        }
    }
}

/// Pure opacity fade on appear so AppKit split views and `NSViewRepresentable`s mount at
/// their full bounds immediately instead of animating frames out from the top-left corner.
private struct ModeFadeIn: ViewModifier {
    let enabled: Bool
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .opacity(!enabled || visible ? 1 : 0)
            .onAppear {
                guard enabled else {
                    visible = true
                    return
                }
                withAnimation(.easeOut(duration: 0.16)) {
                    visible = true
                }
            }
    }
}

/// The Canvas, reading what it shows itself so that the window around it is not built again
/// for it.
struct CanvasPane: View {
    let store: DocumentStore
    var focusRequest: Int = 0
    var focusIsLatest = true

    var body: some View {
        CanvasRepresentable(
            store: store, document: store.document, selection: store.selectedLayers,
            selectedNodes: store.selectedNodes, tool: store.tool, openView: store.openView,
            viewerScreen: store.showsViewer ? store.viewerScreen : nil, startScreen: store.previewScreen,
            registryRevision: store.registryRevision, assetRevision: store.assetRevision, fitRequest: store.canvasFitRequest,
            focusRequest: focusRequest, focusIsLatest: focusIsLatest
        )
    }
}

/// The patch graph, reading what it shows itself.
struct PatchPane: View {
    let store: DocumentStore
    var focusRequest: Int = 0
    var focusNodes: Set<NodeID> = []
    var focusIsLatest = true

    var body: some View {
        PatchEditorRepresentable(
            store: store, location: store.patchLocation,
            graph: store.levelGraph,
            selection: store.selectedNodes,
            reveal: store.revealNode,
            layers: store.document.screen,
            components: store.document.components,
            libraryRequest: store.libraryRequest,
            fitRequest: store.fitRequest,
            focusRequest: focusRequest,
            focusNodes: focusNodes,
            focusIsLatest: focusIsLatest,
            registryRevision: store.registryRevision,
            highlight: store.toolHighlight
        )
    }
}

/// The Viewer controller bridge, fed what the prototype runs and whether it is docked or floating.
private struct ViewerPane: View {
    let store: DocumentStore
    let session: ViewerSession
    let extensions: ExtensionStore
    /// A sheet is up that a floating Viewer would cover.
    var coveredBySheet = false
    /// Whether an agent is actively modifying this document.
    var isWorking = false
    @AppStorage("showsGPUTiming") private var showsGPUTiming = false
    @AppStorage(ViewerFrameSettings.showsDeviceFrameKey) private var showsDeviceFrame = true
    @AppStorage(ViewerFrameSettings.showsDynamicIslandKey) private var showsDynamicIsland = true

    var body: some View {
        let docked = store.isViewerDocked
        // A floating Viewer steps aside for sheets so it never covers them; a docked Viewer
        // sits naturally inside the document window underneath any presented sheet.
        let covered = !docked && (store.editingScript != nil || coveredBySheet)
        ViewerWindowBridge(
            store: store,
            session: session,
            document: store.runtimeDocument,
            restartToken: store.restartToken,
            shown: store.showsViewer && !covered,
            slots: store.viewerDeck.slots,
            keys: extensions.keys,
            tools: store.showsTools && ToolsPanelView.hasAnyControls(store),
            highlight: store.toolHighlight?.layers ?? [],
            docked: docked,
            dockVisible: store.isViewerVisibleInDock,
            isWorking: isWorking,
            showsDeviceFrame: showsDeviceFrame,
            showsDynamicIsland: showsDynamicIsland, showsGPUTiming: showsGPUTiming
        )
    }
}

/// What the document needs that this Mac lacks, said once above the graph.
struct ExtensionOffers: View {
    let store: DocumentStore
    let extensions: ExtensionStore
    @Binding var dismissed: Set<ExtensionStore.Offer>
    @Binding var review: ExtensionReview?

    var body: some View {
        let offers = extensions.offers(used: store.usedExtensionIDs, carried: store.carriedExtensions)
            .filter { !dismissed.contains($0) }
        if !offers.isEmpty {
            ExtensionOfferBar(offers: offers, extensions: extensions) { review = $0 } dismiss: {
                dismissed.insert($0)
            }
        }
    }
}

/// Edits the script of a JavaScript patch. Problems show as you type; Save applies it.
struct ScriptEditor: View {
    let store: DocumentStore
    let node: PatchNode
    @State private var source = ""

    var body: some View {
        let interface = Script.interface(of: source)
        VStack(alignment: .leading, spacing: 12) {
            Text(store.title(for: node)).font(.headline)
            // The code editor the shader editor uses: no smart quotes or dashes, which
            // would turn code into something JavaScript cannot read.
            CodeTextView(text: $source)
                .frame(minWidth: 560, minHeight: 340)
                .border(.separator)
            if let error = interface.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            } else {
                let inputs = interface.ports.inputs.map(\.name).joined(separator: ", ")
                let outputs = interface.ports.outputs.map(\.name).joined(separator: ", ")
                Label("In: \(inputs.isEmpty ? "none" : inputs)   Out: \(outputs.isEmpty ? "none" : outputs)", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { store.editingScript = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    store.setScript(source, node: node.id)
                    store.editingScript = nil
                }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .onAppear { source = node.script ?? Script.template }
    }
}

/// The toolbar's Insert menu: opens the Patch Library or inserts views, components, a
/// screen, or a comment directly.
struct InsertMenu: View {
    let store: DocumentStore

    var body: some View {
        Menu {
            Button("Patch Library…", systemImage: "plus.square.on.square") { store.requestPatchLibrary() }
            Divider()
            AddViewMenu(store: store)
            ComponentMenu(store: store)
            Button("Screen", systemImage: screenSymbol) {
                store.addScreen()
                store.requestFitCanvas()
            }
            .disabled(store.scope != nil)
            Divider()
            Button("Comment", systemImage: "text.bubble") { store.addComment(at: store.freePatchPosition()) }
        } label: {
            Label("Insert", systemImage: "plus")
        }
        .menuIndicator(.hidden)
        .help("Insert a view, component, screen, or patch (Option-Space for Patch Library)")
    }
}

/// Adds a view inside the selected container: the same list the Patch Library starts with.
struct AddViewMenu: View {
    let store: DocumentStore

    var body: some View {
        Menu("Add View", systemImage: "plus.rectangle.on.rectangle") {
            ForEach(LibraryItem.views) { item in
                if case let .view(type) = item {
                    Button(type.displayName, systemImage: type.symbolName) { store.addView(type) }
                }
            }
            // The views extensions add, under the name of each.
            ForEach(store.registry.extensions.available) { package in
                let views = store.registry.viewLibrary.filter { $0.origin.id == package.id }
                if !views.isEmpty {
                    Section(package.name) {
                        ForEach(views) { view in
                            Button(view.name, systemImage: view.symbolName) { store.addExtensionView(view) }
                        }
                    }
                }
            }
        }
        .help("Add a view inside \(store.containerForNewViews.name)")
    }
}

/// Shared by the toolbar and the Component menu.
struct DesignSystemMenus: View {
    let store: DocumentStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Manage Design Systems…", systemImage: "square.stack.3d.up") { openWindow(id: DesignSystemsView.windowID) }
        ForEach(store.designLibraries) { library in
            Menu(library.name) {
                if !library.changed(in: store).isEmpty {
                    Button("Update Available…") { store.reviewingLibrary = library }
                    Divider()
                }
                ForEach(library.groups.indices, id: \.self) { index in
                    let group = library.groups[index]
                    Menu(group.name) {
                        ForEach(group.components) { component in
                            Button(component.name) { store.insertComponent(component) }
                                .disabled(!store.canInsert(component))
                        }
                        if !group.templates.isEmpty {
                            Divider()
                            ForEach(group.templates) { template in
                                Button(template.name) { store.insertTemplate(template) }
                            }
                        }
                    }
                }
            }
        }
        ForEach(store.registry.shelves) { shelf in
            Menu(shelf.name) {
                ForEach(shelf.components) { component in
                    Button(component.name) { store.insertComponent(component) }.disabled(!store.canInsert(component))
                }
            }
        }
    }
}

struct ComponentMenu: View {
    let store: DocumentStore

    var body: some View {
        Menu("Components", systemImage: "puzzlepiece.extension") {
            DesignSystemMenus(store: store)
            let own = store.fullDocument.components.filter { $0.library == nil }
            if !own.isEmpty {
                Section("This Document") {
                    ForEach(own) { component in
                        Button(component.name) { store.insertComponent(component) }
                            .disabled(!store.canInsert(component))
                    }
                }
            }
            Divider()
            Button("Create Component from Selection") { store.createComponentFromSelection() }
                .disabled(store.selectedLayers.subtracting([store.document.screen.id]).isEmpty || store.selectionHasScreen)
        }
        .help("Add a component: iOS controls, those of extensions, or your own")
    }
}

private struct SurfaceLabel: ViewModifier {
    let title: String
    let symbol: String

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if !title.isEmpty {
                HStack(spacing: 5) {
                    if !symbol.isEmpty {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(EditorColors.Text.secondary.swiftUI)
                    }
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .padding(10)
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// A small Liquid Glass caption naming a working surface.
    func surfaceLabel(_ title: String, symbol: String = "") -> some View {
        modifier(SurfaceLabel(title: title, symbol: symbol))
    }
}

// MARK: - Menu commands

struct DocumentStoreKey: FocusedValueKey {
    typealias Value = DocumentStore
}

extension FocusedValues {
    var documentStore: DocumentStore? {
        get { self[DocumentStoreKey.self] }
        set { self[DocumentStoreKey.self] = newValue }
    }
}

struct AssistantChatsKey: FocusedValueKey {
    typealias Value = AssistantChats
}

extension FocusedValues {
    var assistantChats: AssistantChats? {
        get { self[AssistantChatsKey.self] }
        set { self[AssistantChatsKey.self] = newValue }
    }
}

struct EditorCommands: Commands {
    @FocusedValue(\.documentStore) private var focusedStore
    @FocusedValue(\.assistantChats) private var chats
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ViewerView.recordsTouchesKey) private var recordsTouches = true
    @AppStorage(ViewerView.showsAssistantTouchesKey) private var showsAssistantTouches = true
    @AppStorage(ViewerView.mirrorsTouchesKey) private var mirrorsTouches = true
    @AppStorage("showsGPUTiming") private var showsGPUTiming = false
    @AppStorage(ViewerFrameSettings.showsDeviceFrameKey) private var showsDeviceFrame = true
    @AppStorage(ViewerFrameSettings.showsDynamicIslandKey) private var showsDynamicIsland = true

    /// The document the commands act on: the focused one, or while the Viewer has focus,
    /// the one it belongs to.
    /// Nothing but the screen (or nothing) is selected: there is nothing to group.
    private var hasNoViewsSelected: Bool {
        guard let store else { return true }
        return store.selectedLayers.subtracting([store.document.screen.id]).isEmpty
    }

    private var store: DocumentStore? {
        if let focusedStore { return focusedStore }
        // Only the Viewer stands in for its document. With the Welcome, Gallery or
        // Extensions window (or Settings) in front, the commands act on no document.
        guard NSApp.keyWindow?.identifier == ViewerPanelController.panelIdentifier else { return nil }
        return OpenDocuments.shared.front?.store
    }

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Button("Design Systems…") { openWindow(id: DesignSystemsView.windowID) }
            Button("Extensions…") { openWindow(id: ExtensionManagerView.windowID) }
                .keyboardShortcut("e", modifiers: [.command, .option])
        }
        CommandGroup(after: .newItem) {
            Button("New from Gallery…") { openWindow(id: GalleryView.windowID) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button("Share…") { store.map(SharePrototypeMenu.share) }
                .disabled(store == nil)
                .help("Share the prototype as one file that opens in tango on a Mac or in tango Player on an iPhone")
            Divider()
            Button("Mark as Starting Point") { store?.markBaseline() }
                .disabled(store == nil)
                .help("Remember the document as it is now, to see later what changed")
            Button("Copy Changes for an Agent") { store.map(SketchChanges.copy) }
                .disabled(store?.fullDocument.sketch == nil)
                .help("Copy what changed since the starting point, to paste into a coding agent")
        }
        CommandGroup(after: .sidebar) {
            Toggle("IDE", isOn: Binding(
                get: { store?.viewMode == .design },
                set: { if $0 { store?.setViewMode(.design) } }
            ))
            .keyboardShortcut("1", modifiers: [.command, .option])
            .disabled(store?.canSwitchViewMode != true)
            Toggle("Agents", isOn: Binding(
                get: { store?.viewMode == .agent },
                set: { if $0 { store?.setViewMode(.agent) } }
            ))
            .keyboardShortcut("2", modifiers: [.command, .option])
            .disabled(store?.canSwitchViewMode != true)
            Divider()
            Button(surfaceCommandTitle(.canvas)) {
                store?[surface: .canvas].toggle()
            }
            .keyboardShortcut("c", modifiers: [.command, .option])
            .disabled(store == nil)
            Button(surfaceCommandTitle(.patches)) {
                store?[surface: .patches].toggle()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(store == nil)
            Button(store?.showsSidebar == true && store?.sidebarMode == .assistant ? "Show Views" : "Show Agent") {
                store?.toggleAssistant()
            }
            .keyboardShortcut("a", modifiers: [.command, .option])
            .disabled(store == nil || store?.viewMode == .agent)
            Button("Quick Prompt…") {
                guard let store else { return }
                if store.viewMode == .agent {
                    store.requestAssistantFocus()
                } else {
                    store.showsQuickPrompt.toggle()
                }
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(store == nil)
            Button("Add Selection to Agent") { store?.addToAssistant() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(store?.selectedNodes.isEmpty != false)
            Button("Stop Agent") { chats?.current.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(chats?.current.isWorking != true)
            Divider()
            Button("New Chat") {
                chats?.newChat()
                if store?.viewMode == .design {
                    store?.sidebarMode = .assistant
                    store?.showsSidebar = true
                }
                store?.requestAssistantFocus()
            }
            .keyboardShortcut("n", modifiers: [.command, .option])
            .disabled(chats == nil)
            // The list of chats is in the sidebar's menu: the menu bar is not drawn again
            // when chats come and go, so it has only what needs no list.
            Button("Show Next Chat") { chats?.step(by: 1) }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(chats == nil)
            Button("Show Previous Chat") { chats?.step(by: -1) }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(chats == nil)
            Button("Delete Chat") { chats.map { $0.delete($0.currentID) } }
                .disabled(chats == nil)
        }
        CommandMenu("Insert") {
            ForEach(LibraryItem.views) { item in
                if case let .view(type) = item {
                    Button("Add \(type.displayName)") { store?.addView(type) }
                }
            }
            .disabled(store == nil)
            if let store, !store.registry.viewLibrary.isEmpty {
                Menu("Add from an Extension") {
                    ForEach(store.registry.viewLibrary) { view in
                        Button(view.name) { store.addExtensionView(view) }
                    }
                }
            }
            Divider()
            Menu("Change To") {
                ForEach(DocumentStore.convertibleTypes, id: \.self) { type in
                    Button(type.displayName) {
                        if let store, let layer = store.selectedLayer { store.convert(layer.id, to: type) }
                    }
                }
            }
            .disabled(store?.selectedLayer?.kind != .view || store?.selectedLayer?.id == store?.document.screen.id || store?.selectedLayer?.isPage == true)
            Button("Group Selection") { store?.groupSelectedLayers() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(store == nil || store?.selectionHasScreen == true || hasNoViewsSelected)
            Divider()
            Button("Step Into View") {
                if let store, let layer = store.selectedLayer { store.open(layer.id) }
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(store?.selectedLayer.map { $0.kind.canHaveChildren && $0.component == nil && $0.id != store?.openContainer.id } != true)
            Button("Step Out") { store?.closeView() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(store?.openView == nil)
        }
        CommandMenu("Component") {
            if let store {
                DesignSystemMenus(store: store)
            } else {
                Button("Manage Design Systems…") { openWindow(id: DesignSystemsView.windowID) }
            }
            Divider()
            Button("Create Component from Selection") { store?.createComponentFromSelection() }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(store == nil || store?.selectionHasScreen == true || hasNoViewsSelected)
            Divider()
            Button("Edit Selected Component") {
                if let use = store?.selectedLayer?.component { store?.enterComponent(use.id) }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(store?.selectedLayer?.component == nil)
            Button("Done Editing Component") { store?.exitComponent() }
                .keyboardShortcut(.escape, modifiers: .command)
                .disabled(store?.scope == nil)
        }
        CommandMenu("Patch") {
            Button("Asset Manager…") { store?.managingAssets = true }.disabled(store == nil)
            Toggle("Show Patch Performance", isOn: Binding(
                get: { store?.showPatchPerformance ?? false },
                set: { store?.showPatchPerformance = $0 }
            )).disabled(store == nil)
            Button("Find in Prototype…") { store?.findingInPrototype = true }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(store == nil)
            Button("Library…") { store?.requestPatchLibrary() }
                .keyboardShortcut(.space, modifiers: .option)
                .disabled(store == nil)
            Button("Add Comment") {
                if let store { store.addComment(at: store.freePatchPosition()) }
            }
            .disabled(store == nil)
            Button("Edit Script…") { store?.editingScript = selectedScript }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(selectedScript == nil)
            Button("Edit Shader…") { store?.editingShader = selectedShader }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(selectedShader == nil)
            Divider()
            // Control-Option-T is Figma's Tidy Up; nothing else here has Control.
            Button(tidyCommandTitle) { if store?.tidyOpenLevel() == false { NSSound.beep() } }
                .keyboardShortcut("t", modifiers: [.control, .option])
                .disabled(store?.canTidyOpenLevel != true)
                .help("Lay out the selected patches, or every patch in the level the graph shows")
            Button("Show All Patches") { store?.showAllPatches() }
                .disabled(store == nil)
        }
        CommandMenu("Prototype") {
            Button("Restart") { store?.restartPrototype() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store == nil)
            Button(store?.isViewerVisible == false ? "Show Viewer" : "Hide Viewer") {
                store?.setViewerVisible(!(store?.isViewerVisible ?? false))
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .disabled(store == nil)
            Button(store?.isViewerDocked == true ? "Detach Viewer to Window" : "Attach Viewer to Sidebar") {
                store?.toggleViewerPlacement()
            }
            .keyboardShortcut("v", modifiers: [.command, .option, .shift])
            .disabled(store == nil || store?.isRecording == true)
            Button(store?.showsTools == false ? "Show Tools" : "Hide Tools") {
                store?.showsTools.toggle()
                if store?.showsTools == true { store?.setViewerVisible(true) }
            }
            .disabled(store.map { !ToolsPanelView.hasAnyControls($0) } ?? true)
            Divider()
            Toggle("Show GPU Timing", isOn: $showsGPUTiming)
            Button("3D Renderer Debugger…") {
                store?.requestRendererDebugger()
            }
            .keyboardShortcut("g", modifiers: [.command, .option])
            .disabled(store == nil || store?.isRecording == true)
            Toggle("Show 3D iPhone Frame", isOn: $showsDeviceFrame)
            Toggle("Show Dynamic Island", isOn: $showsDynamicIsland)
                .disabled(!showsDeviceFrame)
            Divider()
            Toggle("Show Touches in Recordings", isOn: $recordsTouches)
            Toggle("Show Agent Using the Prototype", isOn: $showsAssistantTouches)
            Toggle("Mirror Touches Across Prototypes", isOn: $mirrorsTouches)
        }
    }

    /// Tidy Patches, or Tidy Selected Patches when that is what it will lay out.
    private var tidyCommandTitle: String {
        guard let store, store.canTidyOpenLevel, store.patchesToTidy.count < store.levelGraph.nodes.count else { return "Tidy Patches" }
        return "Tidy Selected Patches"
    }

    /// The selected view, when it is a single shader view.
    private var selectedShader: LayerID? {
        guard let store, let layer = store.selectedLayer, layer.shader != nil else { return nil }
        return layer.id
    }

    private func surfaceCommandTitle(_ surface: AgentSurface) -> String {
        let action = store?[surface: surface] == true ? "Hide" : "Show"
        let suffix = store?.viewMode == .agent ? " Pane" : ""
        return "\(action) \(surface.title)\(suffix)"
    }

    /// The selected patch, when it is a single JavaScript patch.
    private var selectedScript: NodeID? {
        guard let store, store.selectedNodes.count == 1, let id = store.selectedNodes.first,
              store.document.graph.node(id)?.kind == PatchKind.javascript
        else { return nil }
        return id
    }

}

/// What the Viewer is: a device, whose screen size it keeps (iPhone 18 Pro, MacBook Pro),
/// or Resizable, where dragging the Viewer window sizes the screen. A stored size that
/// matches no device shows as Custom.
enum ViewerMode: Hashable {
    case device(DeviceTemplate)
    case resizable
    case custom

    init(_ document: PaperModel.Document) {
        if document.resizable {
            self = .resizable
        } else if let template = DeviceTemplate.matching(document.screen.value(.size).sizeValue) {
            self = .device(template)
        } else {
            self = .custom
        }
    }

    var symbol: String {
        switch self {
        case .device(let template): template == .macBookPro ? "laptopcomputer" : "iphone"
        case .resizable: "arrow.up.left.and.arrow.down.right"
        case .custom: "aspectratio"
        }
    }
}

/// Chooses the Viewer's mode: a device, or Resizable.
struct DevicePicker: View {
    let store: DocumentStore

    var body: some View {
        let size = store.document.screen.value(.size).sizeValue
        let current = ViewerMode(store.fullDocument)
        let dimensions = "\(size.width.whole) × \(size.height.whole)"
        let title = switch current {
        case .device(let template): template.name
        case .resizable: "Resizable"
        case .custom: "Custom \(dimensions)"
        }
        Menu {
            Picker("Viewer", selection: Binding(
                get: { current },
                set: { mode in
                    switch mode {
                    case .device(let template): store.setDevice(template)
                    case .resizable: store.setResizable()
                    case .custom: break
                    }
                }
            )) {
                ForEach(DeviceTemplate.all) { template in
                    Label {
                        Text(template.name)
                        Text(template.dimensions)
                    } icon: {
                        Image(systemName: ViewerMode.device(template).symbol)
                    }
                    .tag(ViewerMode.device(template))
                }
                Label {
                    Text("Resizable")
                    Text("Drag the Viewer to any size")
                } icon: {
                    Image(systemName: ViewerMode.resizable.symbol)
                }
                .tag(ViewerMode.resizable)
                if current == .custom {
                    Divider()
                    Label("Custom \(dimensions)", systemImage: ViewerMode.custom.symbol)
                        .tag(ViewerMode.custom)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
            .padding(.horizontal, 6)
        }
        .menuIndicator(.hidden)
        .help(current == .resizable
            ? "The screen takes the size of the Viewer window (\(dimensions)). Drag its edges to resize it."
            : "The device the screen is sized for (\(dimensions))")
    }
}

/// Calls `closed` when the window this sits in closes, and at no other time.
struct WindowCloseWatcher: NSViewRepresentable {
    let closed: () -> Void

    final class Watcher: NSView {
        var closed: (() -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, observer == nil else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.closed?() }
            }
        }

        isolated deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    func makeNSView(context: Context) -> Watcher {
        let watcher = Watcher()
        watcher.closed = closed
        return watcher
    }

    func updateNSView(_ watcher: Watcher, context: Context) { watcher.closed = closed }
}

/// IDE mode's first pane: the patch graph, with the Canvas above it when it is shown and a
/// shader's code below while it is open.
private struct DesignGraphArea: View {
    @Bindable var store: DocumentStore

    var body: some View {
        VSplitView {
            if store.showsCanvas {
                CanvasPane(store: store)
                    .surfaceLabel("Canvas", symbol: "rectangle.dashed")
                    .overlay(alignment: .topTrailing) {
                        Picker("Tool", selection: $store.tool) {
                            Label("Select", systemImage: "cursorarrow").tag(CanvasTool.select)
                            Label("View", systemImage: "rectangle").tag(CanvasTool.view)
                            Label("Ellipse", systemImage: "circle").tag(CanvasTool.ellipse)
                            Label("Text", systemImage: "textformat").tag(CanvasTool.text)
                        }
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                        .help("Canvas tool: Select (V), View (R), Ellipse (O), Text (T)")
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        .glassEffect(.regular, in: .capsule)
                        .padding(10)
                    }
                    .frame(minWidth: 320, maxWidth: .infinity, minHeight: 160, idealHeight: 380, maxHeight: .infinity)
            }

            if store.showsPatches {
                PatchPane(store: store)
                    .surfaceLabel(store.showsCanvas ? "Patches" : "", symbol: "point.3.connected.trianglepath.dotted")
                    .frame(minWidth: 320, maxWidth: .infinity, minHeight: 160, idealHeight: 420, maxHeight: .infinity)
            }

            // A shader's code stays open here while the Viewer runs it.
            if let id = store.editingShader, store.document.layer(id)?.shader != nil {
                ShaderEditorPane(store: store, layerID: id)
                    .frame(minWidth: 320, maxWidth: .infinity, minHeight: 160, idealHeight: 320, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
