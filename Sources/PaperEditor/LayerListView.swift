import PaperModel
import SwiftUI

extension ViewType {
    var symbolName: String {
        switch self {
        case .screen: "iphone"
        case .view: "rectangle"
        case .stack: "rectangle.split.3x1"
        case .grid: "square.grid.2x2"
        case .scrollView: "scroll"
        case .ellipse: "circle"
        case .text: "textformat"
        case .image: "photo"
        case .symbol: "star"
        case .camera: "camera"
        case .video: "play.rectangle"
        case .textField: "character.cursor.ibeam"
        case .component: "puzzlepiece.extension"
        case .shader: "sparkles.rectangle.stack"
        case .custom: "paintbrush.pointed"
        case .scene: "cube"
        }
    }
}

/// The outline of views: a standard sidebar list with disclosure groups. It is where views
/// are nested and ordered; each row's Touch menu adds an interaction for that view.
struct LayerSidebar: View {
    @Bindable var store: DocumentStore
    @Environment(\.isStillCapture) private var isStillCapture
    @State private var renaming: LayerID?
    @State private var rebuilds = 0

    var body: some View {
        // Offscreen `cacheDisplay` skips window-server vibrancy blending on sidebar lists, which
        // turns unselected labels black in dark mode and turns selected rows solid black. Still
        // captures are non-interactive, so under `isStillCapture` render without `selection:`
        // and paint explicit tokens instead.
        Group {
            if isStillCapture {
                List { sidebarSections }
            } else {
                List(selection: $store.selectedLayers) { sidebarSections }
            }
        }
        .listStyle(.sidebar)
        // Several layers arriving at once at different depths (an agent's batch, a paste,
        // an undo) leaves the outline drawn wrong: rows on top of each other and out of
        // order. A fresh list is right, and what is open or selected is kept outside it.
        .id("\(rebuilds) \(store.openView?.uuidString ?? "")")
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let scope = store.scope, let component = store.fullDocument.component(scope) {
                    ComponentScopeBar(componentName: component.name) {
                        store.exitComponent()
                    }
                }
                if store.openView != nil {
                    OpenViewBar(store: store)
                }
            }
        }
        .onChange(of: store.document.screen.flattened.map(\.id)) { old, new in
            if Set(old).symmetricDifference(new).count > 1 { rebuilds += 1 }
        }
        .onDeleteCommand { store.deleteSelectedLayers() }
    }

    @ViewBuilder private var sidebarSections: some View {
        // The outline follows the graph, one level at a time: the views directly in the
        // open view. What is nested in one of them is seen by stepping into it; the
        // header above goes back out.
        let viewsTitle = store.openView == nil ? "Views" : ""
        sidebarSection(viewsTitle) {
            let open = store.openContainer
            if store.openView == nil {
                LayerRow(store: store, layer: open, renaming: $renaming).tag(open.id)
            }
            // With screens, what is beside them in the device floats over all of them.
            let floating = open.children.filter { !$0.isPage }
            if store.openView != nil, open.children.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "square.dashed")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text("No views inside \(open.name)")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Insert a view or draw on the Canvas while it is open.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .padding(.horizontal, 12)
                .selectionDisabled()
            }
            ForEach(floating.reversed()) { child in
                LayerRow(store: store, layer: child, renaming: $renaming).tag(child.id)
            }
            // Dragging a row reorders it among its siblings. The list shows the top
            // view first, so list positions run opposite to the stacking order.
            .onMove { source, destination in
                guard let from = source.first else { return }
                let count = floating.count
                let moved = floating[count - 1 - from].id
                // Before the view that ends up above it, or on top of everything.
                let above = count - destination < count ? floating[count - destination].id : nil
                let index = above.flatMap { id in open.children.firstIndex { $0.id == id } } ?? open.children.count
                store.moveLayer(moved, in: open.id, to: index)
            }
        }
        // The screens, in the order they have on the Canvas: the first is where the
        // prototype starts. Dragging one changes that order.
        if store.openView == nil, store.scope == nil, !store.screens.isEmpty {
            let screens = store.screens
            sidebarSection("Screens") {
                ForEach(screens) { screen in
                    LayerRow(store: store, layer: screen, renaming: $renaming).tag(screen.id)
                }
                .onMove { source, destination in
                    guard let from = source.first else { return }
                    store.moveScreen(screens[from].id, to: destination > from ? destination - 1 : destination)
                }
            }
        }
        if !store.fullDocument.components.isEmpty {
            sidebarSection("Components") {
                ForEach(store.fullDocument.components) { component in
                    ComponentRow(store: store, component: component)
                        .selectionDisabled()
                }
            }
        }
    }

    @ViewBuilder
    private func sidebarSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        if isStillCapture {
            Section {
                content()
            } header: {
                Text(title).foregroundStyle(EditorColors.Text.secondary.swiftUI)
            }
        } else {
            Section(title, content: content)
        }
    }
}

/// Pinned bar shown at the top of the Views sidebar while editing inside a component.
private struct ComponentScopeBar: View {
    let componentName: String
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(EditorColors.Palette.teal.swiftUI)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Editing Component")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(componentName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button("Done", action: done)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Go back to where this component is used (Command-Escape)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
        }
    }
}

/// Pinned breadcrumb header when stepped into a container view in the Views sidebar.
private struct OpenViewBar: View {
    let store: DocumentStore

    var body: some View {
        let path = store.openPath
        let open = store.openContainer
        let ancestors = path.dropLast()
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                if ancestors.count > 1 {
                    HStack(spacing: 3) {
                        ForEach(Array(ancestors.enumerated()), id: \.element.id) { index, ancestor in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.quaternary)
                            }
                            Button(ancestor.name) { store.open(ancestor.id) }
                                .buttonStyle(.plain)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 22)
                }
                HStack(spacing: 6) {
                    Button("Back", systemImage: "chevron.backward") { store.closeView() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(EditorColors.Text.secondary.swiftUI)
                        .help("Go back out to \(ancestors.last?.name ?? "the screen") (Command-Up Arrow)")
                    Image(systemName: LayerRow.symbol(for: open))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LayerRow.iconColor(for: open, holdsViews: !open.children.isEmpty, isSelected: false))
                    Text(open.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !open.children.isEmpty {
                        Text("\(open.children.count)")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
            Divider()
        }
    }
}

/// A component the document has. The buttons place another use of it or open it for editing.
struct ComponentRow: View {
    let store: DocumentStore
    let component: ComponentDefinition
    @Environment(\.isStillCapture) private var isStillCapture
    @State private var renaming = false
    @State private var draftName = ""
    @State private var isHovered = false

    var body: some View {
        let uses = store.componentUseCounts[component.id] ?? 0
        let isEditing = store.scope == component.id
        HStack(spacing: 6) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isEditing ? AnyShapeStyle(.tint) : AnyShapeStyle(EditorColors.Palette.teal.swiftUI))
                .frame(width: 16)
            Text(component.name)
                .lineLimit(1)
                .foregroundStyle(
                    isEditing
                        ? AnyShapeStyle(.tint)
                        : isStillCapture ? AnyShapeStyle(EditorColors.Text.primary.swiftUI) : AnyShapeStyle(.primary)
                )
            Spacer(minLength: 4)
            if uses > 0 {
                Text("\(uses)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(EditorColors.Text.tertiary.swiftUI)
            }
            HStack(spacing: 5) {
                Button("Add", systemImage: "plus") { store.insertComponent(component) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isHovered ? EditorColors.Text.primary.swiftUI : EditorColors.Text.secondary.swiftUI)
                    .disabled(!store.canInsert(component))
                    .help("Add \(component.name) to the screen")
                Button("Edit", systemImage: "square.and.pencil") { store.enterComponent(component.id) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isHovered ? EditorColors.Text.primary.swiftUI : EditorColors.Text.secondary.swiftUI)
                    .disabled(store.scopePath.contains(component.id))
                    .help("Edit the inside of \(component.name)")
            }
        }
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .contextMenu {
            Button("Add to Screen") { store.insertComponent(component) }.disabled(!store.canInsert(component))
            Button("Edit Component") { store.enterComponent(component.id) }
            Button("Rename…") {
                draftName = component.name
                renaming = true
            }
            Divider()
            Button("Delete", role: .destructive) { store.deleteComponent(component.id) }
                .disabled(uses > 0 || store.scopePath.contains(component.id))
        }
        .alert("Rename Component", isPresented: $renaming) {
            TextField("Name", text: $draftName)
            Button("Rename") { store.renameComponent(component.id, to: draftName) }
            Button("Cancel", role: .cancel) {}
        }
        .help(component.summary ?? (uses == 1 ? "Used once" : "Used \(uses) times"))
    }
}

struct LayerRow: View {
    let store: DocumentStore
    let layer: Layer
    @Binding var renaming: LayerID?
    @Environment(\.isStillCapture) private var isStillCapture
    @Environment(\.colorScheme) private var colorScheme
    @State private var draftName = ""
    @State private var isHovered = false
    @FocusState private var nameFocused: Bool

    /// Whether this row is a view with views in it, which one steps into to see.
    private var holdsViews: Bool { !layer.children.isEmpty && layer.id != store.openContainer.id }

    /// A view with views in it is shown as a folder, whatever kind of container it is.
    private var symbolName: String { LayerRow.symbol(for: layer, holdsViews: holdsViews) }

    private var isSelected: Bool { store.selectedLayers.contains(layer.id) }

    /// Whether the view is explicitly hidden via its `visible` property.
    private var isHidden: Bool { layer.kind != .screen && !layer.value(.visible).boolValue }

    /// A screen is a page; the device that holds screens a phone; a view with views in it a
    /// folder, whatever kind of container it is.
    static func symbol(for layer: Layer, holdsViews: Bool = false) -> String {
        if layer.isPage { return screenSymbol }
        if layer.kind == .screen { return "iphone" }
        return holdsViews ? "folder" : layer.type.symbolName
    }

    private static func selectedPrimary(isStillCapture: Bool) -> AnyShapeStyle {
        isStillCapture ? AnyShapeStyle(EditorColors.Text.primary.swiftUI) : AnyShapeStyle(.primary)
    }

    private var selectedPrimaryForeground: AnyShapeStyle {
        Self.selectedPrimary(isStillCapture: isStillCapture)
    }

    private var secondaryMetadataForeground: AnyShapeStyle {
        isSelected && !isStillCapture ? AnyShapeStyle(.secondary) : AnyShapeStyle(EditorColors.Text.tertiary.swiftUI)
    }

    /// Subtle semantic system tint for a view's sidebar icon. Adapts to primary when selected
    /// so icons always keep crisp contrast against the system selection highlight.
    static func iconColor(for layer: Layer, holdsViews: Bool, isSelected: Bool, isStillCapture: Bool = false) -> AnyShapeStyle {
        if isSelected {
            return selectedPrimary(isStillCapture: isStillCapture)
        }
        if layer.isPage || layer.kind == .screen { return AnyShapeStyle(.tint) }
        if layer.component != nil { return AnyShapeStyle(EditorColors.Palette.teal.swiftUI) }
        if layer.type == .shader || layer.type == .scene { return AnyShapeStyle(EditorColors.Palette.indigo.swiftUI) }
        return AnyShapeStyle(EditorColors.Text.secondary.swiftUI)
    }

    private var hasInteraction: Bool {
        store.layersWithTouchPatches.contains(layer.id)
    }

    var body: some View {
        HStack(spacing: 6) {
            if renaming == layer.id {
                HStack(spacing: 6) {
                    Image(systemName: symbolName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Self.iconColor(for: layer, holdsViews: holdsViews, isSelected: isSelected))
                        .frame(width: 16)
                    TextField("Name", text: $draftName)
                        .focused($nameFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { renaming = nil }
                        .onAppear {
                            draftName = layer.name
                            nameFocused = true
                        }
                        .onChange(of: nameFocused) { _, focused in
                            if !focused { commitRename() }
                        }
                }
            } else {
                let starts = layer.isPage && layer.id == store.startScreen
                let previews = layer.isPage && layer.id == store.previewScreen
                HStack(spacing: 6) {
                    Image(systemName: symbolName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Self.iconColor(for: layer, holdsViews: holdsViews, isSelected: isSelected, isStillCapture: isStillCapture))
                        .frame(width: 16)
                    Text(layer.name)
                        .lineLimit(1)
                        .capturePrimaryText(isStillCapture)
                    if starts {
                        SidebarPill(text: "Start", tint: .accentColor, isSelected: isSelected)
                    } else if previews {
                        SidebarPill(text: "Preview", tint: EditorColors.Palette.green.swiftUI, isSelected: isSelected)
                    }
                    if isHidden {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 10))
                            .foregroundStyle(secondaryMetadataForeground)
                            .help("This view is hidden")
                    }
                }
                .opacity(isHidden ? 0.5 : 1)
                .help(starts ? "Screen: the Viewer starts here" : layer.isPage ? "Screen: fills the device" : holdsViews ? "\(layer.type.displayName) with \(layer.children.count == 1 ? "1 view" : "\(layer.children.count) views") in it" : layer.type.displayName)
            }
            Spacer(minLength: 4)
            if holdsViews, layer.component == nil {
                HStack(spacing: 3) {
                    Text("\(layer.children.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(secondaryMetadataForeground)
                    Button("Step Into \(layer.name)", systemImage: "chevron.forward") { store.open(layer.id) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(
                            isSelected
                                ? selectedPrimaryForeground
                                : isHovered ? AnyShapeStyle(EditorColors.Text.primary.swiftUI) : AnyShapeStyle(EditorColors.Text.secondary.swiftUI)
                        )
                        .help("Show the views in \(layer.name)")
                }
            }
            if layer.kind != .screen {
                Menu {
                    if layer.kind == .textField {
                        Button("Text Input", systemImage: "character.cursor.ibeam") { store.addTouchPatch("textInput", for: layer.id) }
                        Divider()
                    }
                    if layer.kind == .video {
                        Button("Video Time", systemImage: "play.rectangle") { store.addTouchPatch(PatchKind.videoTime, for: layer.id) }
                        Divider()
                    }
                    Button("Interaction", systemImage: "hand.tap") { store.addInteraction(for: layer.id) }
                    Divider()
                    Button("Tap", systemImage: "hand.point.up.left") { store.addTouchPatch(PatchKind.tap, for: layer.id) }
                    Button("Long Press", systemImage: "hand.raised") { store.addTouchPatch(PatchKind.longPress, for: layer.id) }
                    Button("Pan", systemImage: "arrow.up.and.down.and.arrow.left.and.right") { store.addTouchPatch(PatchKind.pan, for: layer.id) }
                    Button("Swipe", systemImage: "hand.draw") { store.addTouchPatch(PatchKind.swipe, for: layer.id) }
                    Button("Pinch", systemImage: "arrow.up.left.and.arrow.down.right") { store.addTouchPatch(PatchKind.pinch, for: layer.id) }
                    Button("Rotation", systemImage: "rotate.right") { store.addTouchPatch(PatchKind.rotation, for: layer.id) }
                    Divider()
                    Button("Hover", systemImage: "cursorarrow.rays") { store.addTouchPatch("hover", for: layer.id) }
                } label: {
                    Image(systemName: hasInteraction ? "hand.tap.fill" : "hand.tap")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(
                            isSelected
                                ? selectedPrimaryForeground
                                : hasInteraction
                                    ? AnyShapeStyle(.tint)
                                    : AnyShapeStyle(EditorColors.Text.secondary.swiftUI)
                        )
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .opacity(hasInteraction || isHovered || isSelected ? 1 : 0)
                .help(hasInteraction ? "Touch: has an interaction — click to add another" : "Touch: add an interaction for this view")
            }
        }
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .listRowBackground(
            isStillCapture && isSelected
                ? RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    .padding(.horizontal, 8)
                : nil
        )
        .contextMenu {
            if layer.kind != .screen {
                Button("Rename") { renaming = layer.id }
                if let use = layer.component {
                    Button("Edit Component") { store.enterComponent(use.id) }
                    Button("Show Component Patch") { store.revealComponentPatch(for: layer.id) }
                }
                Button("Add to Agent") {
                    if !store.selectedLayers.contains(layer.id) { store.selectedLayers = [layer.id] }
                    store.addToAssistant()
                }
                Button("Duplicate") {
                    if !store.selectedLayers.contains(layer.id) { store.selectedLayers = [layer.id] }
                    store.duplicateSelectedLayers()
                }
                Button("Create Component") {
                    if !store.selectedLayers.contains(layer.id) { store.selectedLayers = [layer.id] }
                    store.createComponentFromSelection()
                }
                if layer.isPage {
                    if store.previewScreen == layer.id {
                        Button("Preview from the Start") { store.preview(from: nil) }
                    } else {
                        Button("Preview from Here") { store.preview(from: layer.id) }
                    }
                }
                let moves = store.screenMoves(for: layer.id)
                if !moves.screens.isEmpty || moves.everyScreen {
                    Menu("Move To") {
                        if moves.everyScreen { Button("Every Screen") { store.move(layer.id, toScreen: nil) } }
                        if moves.everyScreen, !moves.screens.isEmpty { Divider() }
                        ForEach(moves.screens) { screen in
                            Button(screen.name) { store.move(layer.id, toScreen: screen.id) }
                        }
                    }
                }
                // A plain view directly in the root can be one of the prototype's screens.
                if store.scope == nil, layer.kind == .view, store.document.screen.children.contains(where: { $0.id == layer.id }) {
                    Button(layer.isPage ? "Make Plain View" : "Make Screen") { store.setScreen(layer.id, !layer.isPage) }
                }
                Menu("Touch") {
                    if layer.kind == .textField {
                        Button("Text Input") { store.addTouchPatch("textInput", for: layer.id) }
                        Divider()
                    }
                    if layer.kind == .video {
                        Button("Video Time") { store.addTouchPatch(PatchKind.videoTime, for: layer.id) }
                        Divider()
                    }
                    Button("Interaction") { store.addInteraction(for: layer.id) }
                    Divider()
                    Button("Tap") { store.addTouchPatch(PatchKind.tap, for: layer.id) }
                    Button("Long Press") { store.addTouchPatch(PatchKind.longPress, for: layer.id) }
                    Button("Pan") { store.addTouchPatch(PatchKind.pan, for: layer.id) }
                    Button("Swipe") { store.addTouchPatch(PatchKind.swipe, for: layer.id) }
                    Button("Pinch") { store.addTouchPatch(PatchKind.pinch, for: layer.id) }
                    Button("Rotation") { store.addTouchPatch(PatchKind.rotation, for: layer.id) }
                    Divider()
                    Button("Hover") { store.addTouchPatch("hover", for: layer.id) }
                }
                Divider()
                Button("Bring Forward") { store.reorderLayer(layer.id, by: 1) }
                Button("Send Backward") { store.reorderLayer(layer.id, by: -1) }
                Divider()
                Button("Group Selection") {
                    let members = store.selectedLayers.contains(layer.id) ? store.selectedLayers : [layer.id]
                    if let group = store.groupViews(members) { store.selectedLayers = [group] }
                }
                .disabled(layer.isPage)
                if layer.kind.canHaveChildren, layer.component == nil {
                    Button("Step Into in Graph") { store.open(layer.id) }
                        .disabled(store.openContainer.id == layer.id)
                }
                if layer.kind == .view, !layer.isPage {
                    Menu("Change To") {
                        ForEach(DocumentStore.convertibleTypes, id: \.self) { type in
                            Button(type.displayName) { store.convert(layer.id, to: type) }
                                .disabled(layer.type == type)
                        }
                    }
                    if !layer.children.isEmpty {
                        Button("Ungroup") { store.ungroup(layer.id) }
                    }
                }
                Divider()
                Button("Delete", role: .destructive) {
                    // The row clicked, or every selected row when it is one of them.
                    let doomed = store.selectedLayers.contains(layer.id) ? store.selectedLayers : [layer.id]
                    if !store.selectedLayers.contains(layer.id) { store.selectedLayers = [] }
                    store.deleteViews(doomed)
                }
            }
        }
    }

    private func commitRename() {
        guard renaming == layer.id else { return }
        store.renameLayer(layer.id, to: draftName)
        renaming = nil
    }
}

/// Compact semantic capsule badge for sidebar status tags (e.g. Start screen, Preview).
private struct SidebarPill: View {
    let text: String
    let tint: Color
    let isSelected: Bool

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(tint))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                isSelected ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(tint.opacity(0.14)),
                in: .capsule
            )
    }
}
