import PaperEngine
import PaperGallery
import PaperModel
import SwiftUI

/// The app's scenes. The app target is only an `@main` wrapper around this.
public struct EditorScene: Scene {
    public init() {
        // Only the app listens for agents; papertool and tests never get here.
        AgentService.shared.startIfEnabled()
        DeviceLink.shared.startIfEnabled()
    }

    public var body: some Scene {
        DocumentGroup(newDocument: { PaperDocument(package: DocumentPackage(document: .blank())) }) { file in
            EditorView(store: file.document.store, fileURL: file.fileURL)
                // Revert To gives the document a new store: everything bound to the old one
                // (canvas, graph, Viewer, assistant) is made again for it.
                .id(ObjectIdentifier(file.document.store))
                .keepsWindowOpener()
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
/// views or the assistant, the patch graph in the middle, and the system inspector on the
/// trailing edge.
/// The graph is the main workspace: every view is a patch in it. The canvas is an optional
/// pane above it. Tools live in the window toolbar. Only the surfaces themselves (patch
/// graph, canvas, viewer) are custom-drawn.
public struct EditorView: View {
    @Bindable var store: DocumentStore
    @Environment(\.undoManager) private var undoManager
    @Environment(\.appearsActive) private var appearsActive
    @State private var assistant: AssistantChats
    private let fileURL: URL?
    /// What is installed on this Mac; a change there changes what this document's patches do.
    private let extensions: ExtensionStore
    @State private var extensionReview: ExtensionReview?
    @State private var dismissedOffers: Set<ExtensionStore.Offer> = []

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

    /// `assistant` is given by `papertool`, to show conversations it has prepared.
    public init(
        store: DocumentStore, fileURL: URL? = nil, assistant: AssistantChats? = nil, extensions: ExtensionStore = .shared
    ) {
        self.store = store
        self.fileURL = fileURL
        self.extensions = extensions
        // Opus while the assistant is being tested; `.standard` leaves the choice to the account.
        _assistant = State(initialValue: assistant ?? AssistantChats(store: store, model: AssistantSettings.model(), fast: AssistantSettings.fast(), agents: AssistantSettings.agents()))
    }

    private func useInstalledExtensions() {
        store.setRegistry(extensions.registry(carrying: store.carriedExtensions))
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { store.showsSidebar ? .all : .detailOnly },
            set: { store.showsSidebar = $0 != .detailOnly }
        )) {
            // The views or the assistant, switched from the sidebar's part of the toolbar as
            // Xcode switches its navigators. A ZStack, not a Group: a Group hands its modifiers
            // to each branch, so the column width would be set twice and each side would keep
            // its own width, snapping between the two on every switch. One container, one width.
            ZStack {
                switch store.sidebarMode {
                case .views: LayerSidebar(store: store)
                case .assistant: AssistantView(chats: assistant)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 520)
            .toolbar {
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
        } detail: {
            VStack(spacing: 0) {
            // What the document needs that this Mac lacks, said once above the graph.
            ExtensionOffers(
                store: store, extensions: extensions, dismissed: $dismissedOffers, review: $extensionReview
            )
            // The patch graph, with the canvas above it when it is shown. Each surface reads
            // what it shows in a view of its own, so a change one of them does not show (a
            // drag on the Canvas, a selection) does not build this whole window again.
            VSplitView {
                if store.showsCanvas {
                    CanvasPane(store: store)
                        .surfaceLabel("Canvas", symbol: "rectangle.dashed")
                        .frame(minWidth: 320, maxWidth: .infinity, minHeight: 160, idealHeight: 380, maxHeight: .infinity)
                }

                PatchPane(store: store)
                    .surfaceLabel(store.showsCanvas ? "Patches" : "", symbol: "point.3.connected.trianglepath.dotted")
                    .frame(minWidth: 320, maxWidth: .infinity, minHeight: 160, idealHeight: 420, maxHeight: .infinity)

                // A shader's code stays open here while the Viewer runs it.
                if let id = store.editingShader, store.document.layer(id)?.shader != nil {
                    ShaderEditorPane(store: store, layerID: id)
                        .frame(minWidth: 320, maxWidth: .infinity, minHeight: 160, idealHeight: 320, maxHeight: .infinity)
                }
            }
            // The Viewer is a window of its own, floating over this one.
            .background(ViewerPane(store: store, extensions: extensions, coveredBySheet: extensionReview != nil))
            // A paired iPhone gets what the Viewer gets.
            .background(DeviceLinkBridge(
                store: store, name: documentName, fileURL: fileURL, link: .shared
            ))
            }
            .overlay(alignment: .topTrailing) {
                AgentActivityBadge(service: AgentService.shared)
            }
            .overlay(alignment: .bottom) {
                if store.showsQuickPrompt {
                    QuickPromptHUD(store: store, chats: assistant)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: store.showsQuickPrompt)
            .animation(.snappy(duration: 0.2), value: AgentService.shared.activeTool != nil)
        }
        .inspector(isPresented: $store.showsInspector) {
            InspectorView(store: store)
                .inspectorColumnWidth(min: 260, ideal: 300, max: 440)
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
        // Laid out with clear functional groups: insert beside the title, workspace controls
        // and prototype playback separated in the middle, and the Inspector on the trailing edge.
        // The sidebar's switch stays in the sidebar's own toolbar.
        .toolbar {
            // Going back out of a view is in the sidebar, above the outline.
            if store.scope != nil, store.openView == nil {
                ToolbarItem(placement: .navigation) {
                    Button("Done", systemImage: "chevron.backward") { store.exitComponent() }
                        .labelStyle(.titleAndIcon)
                        .tint(.accentColor)
                        .help("Finish editing this component (Command-Escape)")
                }
            }
            ToolbarItem(placement: .navigation) {
                InsertMenu(store: store)
            }
            if store.showsCanvas {
                ToolbarItem(placement: .principal) {
                    Picker("Tool", selection: $store.tool) {
                        Label("Select", systemImage: "cursorarrow").tag(CanvasTool.select)
                        Label("View", systemImage: "rectangle").tag(CanvasTool.view)
                        Label("Ellipse", systemImage: "circle").tag(CanvasTool.ellipse)
                        Label("Text", systemImage: "textformat").tag(CanvasTool.text)
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.iconOnly)
                    .help("Canvas tool: Select (V), View (R), Ellipse (O), Text (T)")
                }
                ToolbarSpacer(.fixed, placement: .principal)
            }
            ToolbarItemGroup(placement: .principal) {
                Toggle("Canvas", systemImage: "rectangle.dashed", isOn: $store.showsCanvas)
                    .help("Show or hide the canvas: every screen side by side, to arrange views and draw flows between screens (Option-Command-C)")
                Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") {
                    store.requestFitPatches()
                    store.requestFitCanvas()
                }
                .help("Fit the whole graph, and every screen on the canvas, in view")
            }
            ToolbarSpacer(.fixed, placement: .principal)
            // The screen is sized for a device; a component's root is not a screen.
            if store.scope == nil {
                ToolbarItem(placement: .principal) {
                    DevicePicker(store: store)
                }
            }
            ToolbarItemGroup(placement: .principal) {
                Toggle("Viewer", systemImage: viewerSymbol, isOn: $store.showsViewer)
                    .help("Show or hide the Viewer window (Option-Command-V)")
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
                DeviceLinkButton(link: .shared)
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle("Inspector", systemImage: "sidebar.trailing", isOn: $store.showsInspector)
                    .help("Show or hide the Inspector")
            }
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
            OpenDocuments.shared.open(store, name: documentName)
            if appearsActive { OpenDocuments.shared.bringToFront(store) }
            // A prototype of several screens is opened where they can be seen side by side,
            // without changing what other windows open with.
            if !store.screens.isEmpty { store.showCanvasForThisDocument() }
            if let launch = WelcomePromptLaunch.shared.consume(for: store) {
                assistant.setModel(launch.model)
                store.sidebarMode = .assistant
                store.showsSidebar = true
                store.showsViewer = true
                Task { await assistant.current.send(launch.prompt) }
            }
        }
        // No chat goes on answering, or keeps its Node program, and no agent edits a document,
        // once its window is gone. Only when it closes: a window tab put behind another
        // disappears too, and stays open for both.
        .background(WindowCloseWatcher { [assistant, store] in
            OpenDocuments.shared.close(store)
            assistant.closeAll()
        })
        .onChange(of: documentName) { _, name in OpenDocuments.shared.open(store, name: name) }
        .onChange(of: appearsActive) { _, active in
            if active { OpenDocuments.shared.bringToFront(store) }
        }
        .onChange(of: undoManager) { _, manager in store.undoManager = manager }
        .focusedSceneValue(\.documentStore, store)
        .focusedSceneValue(\.assistantChats, assistant)
    }
}

/// The Canvas, reading what it shows itself so that the window around it is not built again
/// for it.
private struct CanvasPane: View {
    let store: DocumentStore

    var body: some View {
        CanvasRepresentable(
            store: store, document: store.document, selection: store.selectedLayers,
            selectedNodes: store.selectedNodes, tool: store.tool, openView: store.openView,
            viewerScreen: store.showsViewer ? store.viewerScreen : nil, startScreen: store.previewScreen,
            registryRevision: store.registryRevision, fitRequest: store.canvasFitRequest
        )
    }
}

/// The patch graph, reading what it shows itself.
private struct PatchPane: View {
    let store: DocumentStore

    var body: some View {
        PatchEditorRepresentable(
            store: store,
            graph: store.levelGraph,
            selection: store.selectedNodes,
            reveal: store.revealNode,
            layers: store.document.screen,
            components: store.document.components,
            libraryRequest: store.libraryRequest,
            fitRequest: store.fitRequest,
            registryRevision: store.registryRevision,
            highlight: store.toolHighlight
        )
    }
}

/// The Viewer's window, fed what it runs.
private struct ViewerPane: View {
    let store: DocumentStore
    let extensions: ExtensionStore
    /// A sheet is up that the floating Viewer would cover.
    var coveredBySheet = false

    var body: some View {
        ViewerWindowBridge(
            store: store, document: store.runtimeDocument,
            restartToken: store.restartToken,
            // The Viewer floats above everything, so it steps aside for the script editor.
            // and for an extension's review sheet.
            shown: store.showsViewer && store.editingScript == nil && !coveredBySheet,
            slots: store.viewerDeck.slots,
            keys: extensions.keys,
            tools: store.showsTools && ToolsPanelView.hasAnyControls(store),
            highlight: store.toolHighlight?.layers ?? []
        )
    }
}

/// What the document needs that this Mac lacks, said once above the graph.
private struct ExtensionOffers: View {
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

/// The toolbar's component picker: the prebuilt iOS controls, the document's own
/// components, and making a new one from the selection.
struct ComponentMenu: View {
    let store: DocumentStore

    var body: some View {
        Menu("Components", systemImage: "puzzlepiece.extension") {
            // The iOS controls, then what each extension ships.
            // The iOS shelf in its groups, each with the templates that belong to it.
            Section("iOS") {
                ForEach(ComponentLibrary.groups) { group in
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
            // What each extension ships.
            ForEach(store.registry.shelves) { shelf in
                Section(shelf.name) {
                    ForEach(shelf.components) { component in
                        Button(component.name) { store.insertComponent(component) }
                            .disabled(!store.canInsert(component))
                    }
                }
            }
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
            Button("Extensions…") { openWindow(id: ExtensionManagerView.windowID) }
                .keyboardShortcut("e", modifiers: [.command, .option])
        }
        CommandGroup(after: .newItem) {
            Button("New from Gallery…") { openWindow(id: GalleryView.windowID) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button("Mark as Starting Point") { store?.markBaseline() }
                .disabled(store == nil)
                .help("Remember the document as it is now, to see later what changed")
            Button("Copy Changes for an Agent") { store.map(SketchChanges.copy) }
                .disabled(store?.fullDocument.sketch == nil)
                .help("Copy what changed since the starting point, to paste into a coding agent")
        }
        CommandGroup(after: .sidebar) {
            Button(store?.showsCanvas == true ? "Hide Canvas" : "Show Canvas") { store?.showsCanvas.toggle() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(store == nil)
            Button(store?.showsSidebar == true && store?.sidebarMode == .assistant ? "Show Views" : "Show Agent") {
                store?.toggleAssistant()
            }
            .keyboardShortcut("a", modifiers: [.command, .option])
            .disabled(store == nil)
            Button("Quick Prompt…") { store?.showsQuickPrompt.toggle() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(store == nil)
            Button("Add Selection to Agent") { store?.addToAssistant() }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(store?.selectedNodes.isEmpty != false)
            Divider()
            Button("New Chat") {
                chats?.newChat()
                store?.sidebarMode = .assistant
                store?.showsSidebar = true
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
            ForEach(ComponentLibrary.groups) { group in
                Menu("Add iOS \(group.name)") {
                    ForEach(group.components) { component in
                        Button(component.name) { store?.insertComponent(component) }
                    }
                    if !group.templates.isEmpty {
                        Divider()
                        ForEach(group.templates) { template in
                            Button(template.name) { store?.insertTemplate(template) }
                        }
                    }
                }
                .disabled(store == nil)
            }
            if let store {
                ForEach(store.registry.shelves) { shelf in
                    Menu("Add \(shelf.name) Component") {
                        ForEach(shelf.components) { component in
                            Button(component.name) { store.insertComponent(component) }
                        }
                    }
                }
            }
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
            Button("Show All Patches") { store?.requestFitPatches() }
                .disabled(store == nil)
        }
        CommandMenu("Prototype") {
            Button("Restart") { store?.restartPrototype() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store == nil)
            Button(store?.showsViewer == false ? "Show Viewer" : "Hide Viewer") { store?.showsViewer.toggle() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(store == nil)
            Button(store?.showsTools == false ? "Show Tools" : "Hide Tools") {
                store?.showsTools.toggle()
                if store?.showsTools == true { store?.showsViewer = true }
            }
            .disabled(store.map { !ToolsPanelView.hasAnyControls($0) } ?? true)
            Divider()
            Toggle("Show Touches in Recordings", isOn: $recordsTouches)
            Toggle("Show Agent Using the Prototype", isOn: $showsAssistantTouches)
            Toggle("Mirror Touches Across Prototypes", isOn: $mirrorsTouches)
        }
    }

    /// The selected view, when it is a single shader view.
    private var selectedShader: LayerID? {
        guard let store, let layer = store.selectedLayer, layer.shader != nil else { return nil }
        return layer.id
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
