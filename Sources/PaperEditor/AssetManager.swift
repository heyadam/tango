import AppKit
import PaperEngine
import PaperModel
import SwiftUI
import UniformTypeIdentifiers

struct AssetEntry: Identifiable {
    struct Use: Identifiable {
        let component: ComponentID?
        let id: NodeID
        let label: String
    }

    let name: String
    let bytes: Int
    let uses: [Use]
    let duplicates: [String]
    var id: String { name }
    var removable: Bool { uses.isEmpty && !Self.managed(name) }

    static func managed(_ name: String) -> Bool {
        WebAssetNames.isWebAsset(name) || ["otf", "ttf", "ttc", "woff", "woff2"].contains((name as NSString).pathExtension.lowercased())
    }
}

extension DocumentStore {
    func duplicateAssets() -> [String: [String]] {
        var duplicates: [String: [String]] = [:]
        for group in Dictionary(grouping: assets.keys, by: { assets[$0]?.count }).values where group.count > 1 {
            for equal in Dictionary(grouping: group, by: { assets[$0] }).values where equal.count > 1 {
                let sorted = equal.sorted()
                for name in sorted { duplicates[name] = sorted.filter { $0 != name } }
            }
        }
        return duplicates
    }

    func assetInventory(duplicates cached: [String: [String]]? = nil) -> [AssetEntry] {
        let names = Set(assets.keys)
        var uses: [String: [AssetEntry.Use]] = [:]
        func collect(_ value: Value, into found: inout Set<String>) {
            switch value {
            case let .text(name) where names.contains(name): found.insert(name)
            case let .array(values): for v in values { collect(v, into: &found) }
            case let .object(values): for v in values.values { collect(v, into: &found) }
            default: break
            }
        }
        func scan(_ root: Layer, _ graph: Graph, _ component: ComponentDefinition?) {
            let layers = Dictionary(root.flattened.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var resets: [NodeID: Set<String>] = [:]
            for tool in graph.tools {
                for (control, values) in tool.originals {
                    for value in values.values { collect(value, into: &resets[control, default: []]) }
                }
            }
            for node in graph.nodes {
                var found = resets[node.id] ?? []
                var label = node.name ?? node.kind
                if node.kind == PatchKind.view, let id = node.layerID, var layer = layers[id] {
                    layer.children = []
                    label = layer.name
                    found.formUnion(DocumentFragment.assetNames(in: [layer], among: names))
                    if let custom = layer.custom {
                        for value in custom.inputs.values { collect(value, into: &found) }
                    }
                    if let use = layer.component {
                        for value in use.inputs.values { collect(value, into: &found) }
                    }
                    for value in layer.properties.values { collect(value, into: &found) }
                }
                for value in node.inputs.values { collect(value, into: &found) }
                if let script = node.script {
                    // Match filenames in strings and comments without counting a suffix
                    // like "a.png" inside "data.png" as a separate reference.
                    func filenamePart(_ c: Character) -> Bool {
                        c.isLetter || c.isNumber || "._-".contains(c)
                    }
                    for name in names where !name.isEmpty {
                        var rest = script[...]
                        while let range = rest.range(of: name) {
                            if script[..<range.lowerBound].last.map(filenamePart) != true,
                               script[range.upperBound...].first.map(filenamePart) != true {
                                found.insert(name)
                                break
                            }
                            rest = script[range.upperBound...]
                        }
                    }
                }
                for name in found {
                    uses[name, default: []].append(.init(component: component?.id, id: node.id,
                        label: (component.map { $0.name + " › " } ?? "") + label))
                }
            }
        }
        scan(fullDocument.screen, fullDocument.graph, nil)
        for component in fullDocument.components { scan(component.root, component.graph, component) }
        let duplicates = cached ?? duplicateAssets()
        return names.sorted().map { name in
            AssetEntry(name: name, bytes: assets[name]?.count ?? 0, uses: uses[name] ?? [],
                       duplicates: duplicates[name] ?? [])
        }
    }
}

struct AssetManager: View {
    let store: DocumentStore
    @State private var duplicateRevision: Int?
    @State private var duplicates: [String: [String]] = [:]
    @State private var all: [AssetEntry] = []
    @State private var selection: String?
    @State private var search = ""
    @State private var unused = false
    @State private var removal: String?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private func size(_ count: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file) }

    var body: some View {
        let visible = all.filter { (!unused || $0.removable) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Asset Manager").font(.title2.bold())
                Spacer()
                Text(size(all.reduce(0) { $0 + $1.bytes })).foregroundStyle(.secondary)
            }
            HStack {
                TextField("Filter by filename", text: $search)
                Toggle("No references", isOn: $unused)
            }
            HSplitView {
                List(visible, selection: $selection) { item in
                    VStack(alignment: .leading) {
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Text(size(item.bytes) + (item.duplicates.isEmpty ? "" : " · Duplicate"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(minWidth: 230)
                if let item = visible.first(where: { $0.name == selection }) {
                    details(item).frame(minWidth: 330)
                } else {
                    ContentUnavailableView(visible.isEmpty ? "No matching assets" : "Select an asset", systemImage: "photo.stack").frame(minWidth: 330)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .onChange(of: [store.assetRevision, store.documentRevision], initial: true) {
            if duplicateRevision != store.assetRevision {
                duplicates = store.duplicateAssets()
                duplicateRevision = store.assetRevision
            }
            all = store.assetInventory(duplicates: duplicates)
        }
        .padding().frame(width: 700, height: 460)
        .alert("Remove this asset?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { name in
            Button("Remove", role: .destructive) { if !store.changeAsset(name, data: nil) { error = "Could not remove the file. Check its references and wait for any edit in progress to finish." } }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text("No stored references to \(name) were found. A script or cable may still construct this filename at runtime.")
        }
        .alert("Asset Manager", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func details(_ item: AssetEntry) -> some View {
        VStack(alignment: .leading) {
            Text(item.name).font(.headline).textSelection(.enabled)
            if !item.duplicates.isEmpty {
                Text("Identical to " + item.duplicates.joined(separator: ", ")).lineLimit(3)
            }
            Text("Stored references (\(item.uses.count))").foregroundStyle(.secondary)
            List(item.uses) { use in
                Button(use.label) {
                    dismiss()
                    store.showScope(use.component.map { [$0] } ?? [])
                    store.revealInGraph(use.id)
                }.buttonStyle(.link)
            }
            HStack {
                Button("Export…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = (item.name as NSString).lastPathComponent
                    guard panel.runModal() == .OK, let url = panel.url, let data = store.assets[item.name] else { return }
                    do { try data.write(to: url, options: .atomic) } catch { self.error = error.localizedDescription }
                }
                Button("Replace…") {
                    let panel = NSOpenPanel()
                    let ext = (item.name as NSString).pathExtension
                    if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
                    guard panel.runModal() == .OK, let url = panel.url, let data = AssetImport.read(url) else { return }
                    if data != store.assets[item.name], !store.changeAsset(item.name, data: data) { error = "Could not replace this asset. Wait for any edit in progress to finish and check that the file still exists." }
                }.disabled(AssetEntry.managed(item.name))
                Button("Remove…", role: .destructive) { removal = item.name }.disabled(!item.removable)
            }
        }.padding(.leading, 12)
    }
}
