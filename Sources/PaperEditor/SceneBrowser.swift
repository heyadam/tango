import PaperModel
import SwiftUI

/// Search flat results by shape or name. With the filter cleared, reveal
/// the selected object in its original group, including picks in the viewport.
struct SceneBrowser: View {
    let store: DocumentStore
    let id: LayerID
    let scene: SceneUse
    let locked: Set<String>
    @Binding var selected: Set<String>
    @Binding var filter: String
    @State private var expanded: Set<String> = []

    var body: some View {
        let objects = scene.objects.filter { $0.shape != .material }
        let matches = SceneSections.matching(objects, filter: filter)
        let tree = Dictionary(grouping: objects, by: \.parentID)
        VStack(spacing: 0) {
            TextField("Filter by name or shape", text: $filter)
                .textFieldStyle(.roundedBorder)
                .overlay(alignment: .trailing) {
                    if !filter.isEmpty {
                        Button("Clear Filter", systemImage: "xmark.circle.fill") { filter = "" }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).padding(.trailing, 4)
                    }
                }
                .padding(12)
            ScrollViewReader { proxy in
                List(selection: $selected) {
                    Section("Objects (\(matches.count))") {
                        if filter.isEmpty {
                            ForEach(tree[nil] ?? []) { item in
                                branch(item, tree: tree)
                            }
                        } else {
                            ForEach(matches) { item in row(item).tag(item.id) }
                        }
                    }
                }
                .listStyle(.inset)
                .overlay {
                    if matches.isEmpty {
                        ContentUnavailableView(objects.isEmpty ? "No Objects" : "No Matches",
                                               systemImage: objects.isEmpty ? "cube" : "magnifyingglass")
                    }
                }
                .contextMenu(forSelectionType: String.self) { targets in
                    if !targets.isEmpty { actions(targets) }
                }
                .onChange(of: selected, initial: true) { _, ids in
                    guard let first = objects.first(where: { ids.contains($0.id) }) else { return }
                    reveal(first.id, proxy: proxy)
                }
                .onChange(of: filter) {
                    if filter.isEmpty, let first = objects.first(where: { selected.contains($0.id) }) {
                        reveal(first.id, proxy: proxy)
                    } else if !filter.isEmpty {
                        // Selection actions must never remove objects hidden by the filter.
                        selected.formIntersection(matches.map(\.id))
                    }
                }
            }
            Divider()
            HStack {
                Menu("Add Object", systemImage: "plus") {
                    ForEach(SceneObject.Shape.builtIn.filter { $0 != .material }, id: \.self) { shape in
                        Button(shape.displayName, systemImage: SceneSections.symbol(shape)) {
                            selectNew(store.addSceneObject(shape, to: id))
                        }
                    }
                    Divider()
                    Button("Model from File…", systemImage: "shippingbox") {
                        selectNew(SceneSections.chooseModel(store: store, layer: id, replacing: nil))
                    }
                }
                .fixedSize()
                Spacer()
                Menu("Selection", systemImage: "ellipsis.circle") { actions(selected) }
                    .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                    .help("Selection actions").disabled(selected.isEmpty)
            }.padding(12)
        }
    }

    private func selectNew(_ object: String?) {
        guard let object else { return }
        filter = ""
        selected = [object]
    }

    private func reveal(_ object: String, proxy: ScrollViewProxy) {
        expanded.formUnion(scene.ancestors(of: object))
        Task { @MainActor in proxy.scrollTo(object) }
    }

    private func branch(_ item: SceneObject, tree: [String?: [SceneObject]]) -> some View {
        let open = Binding(get: { expanded.contains(item.id) }, set: { value in
            if value { expanded.insert(item.id) } else { expanded.remove(item.id) }
        })
        return Group {
            if let children = tree[item.id] {
                DisclosureGroup(isExpanded: open) {
                    ForEach(children) { child in AnyView(branch(child, tree: tree)) }
                } label: { row(item) }
            } else {
                row(item)
            }
        }.tag(item.id)
    }

    private func row(_ item: SceneObject) -> some View {
        let visible = item.value("visible").boolValue
        let key = SceneUse.Key(object: item.id, input: "visible")
        let driven = locked.contains(key.port)
        return HStack {
            Label(item.name, systemImage: SceneSections.symbol(item.shape))
                .labelStyle(.titleAndIcon)
                .lineLimit(1).opacity(visible ? 1 : 0.5)
            Spacer(minLength: 2)
            Button(visible ? "Hide \(item.name)" : "Show \(item.name)", systemImage: visible ? "eye" : "eye.slash") {
                store.setSceneInput(key, of: id, to: .bool(!visible))
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            .disabled(driven).help(driven ? "A cable controls visibility" : visible ? "Hide object" : "Show object")
        }
        .help("\(item.name) · \(item.shape.displayName)")
    }

    @ViewBuilder private func actions(_ targets: Set<String>) -> some View {
        let roots = scene.roots(of: targets)
        let siblings = roots.allSatisfy { $0.parentID == roots.first?.parentID }
        let excluded = roots.reduce(into: targets) { $0.formUnion(scene.descendants(of: $1.id)) }
        Button("Duplicate", systemImage: "plus.square.on.square") {
            filter = ""
            selected = store.duplicateSceneObjects(targets, in: id)
        }
        Button("Group", systemImage: "square.stack.3d.up") {
            selectNew(store.groupSceneObjects(targets, in: id))
        }.disabled(!siblings)
        Menu("Move to Parent") {
            Button("Scene Root") { store.reparentSceneObjects(targets, to: nil, in: id) }
            ForEach(scene.objects.filter { $0.shape == .group && !excluded.contains($0.id) }) { group in
                Button(group.name) {
                    expanded.insert(group.id)
                    store.reparentSceneObjects(targets, to: group.id, in: id)
                }
            }
        }
        Menu("Align to First") {
            ForEach(["x", "y", "z"], id: \.self) { axis in
                Button(axis.uppercased()) { store.alignSceneObjects(targets, along: axis, in: id) }
                    .disabled(roots.contains { locked.contains(SceneUse.portID(object: $0.id, axis)) })
            }
        }.disabled(!siblings || roots.count < 2)
        Divider()
        Button(targets.count == 1 ? "Remove Object" : "Remove Selected Objects", systemImage: "trash", role: .destructive) {
            store.setScene(of: id, named: "Remove Objects") { $0.objects.removeAll { targets.contains($0.id) } }
        }
    }
}
