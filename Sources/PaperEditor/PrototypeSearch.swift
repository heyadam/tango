import SwiftUI
import PaperEngine
import PaperModel

struct PrototypeMatch: Identifiable {
    let component: ComponentID?
    let node: NodeID
    let title: String
    let location: String
    struct Field {
        let text: String
        let port: String
        var output = false
    }
    let fields: [Field]
    var id: String { (component?.uuidString ?? "") + node.uuidString }

    func detail(for query: String) -> String? {
        if query.isEmpty || title.localizedCaseInsensitiveContains(query) { return location }
        guard let field = matchingField(query) else { return nil }
        return location + "  ·  " + field.text
    }

    func matchingField(_ query: String) -> Field? {
        guard !query.isEmpty, !title.localizedCaseInsensitiveContains(query) else { return nil }
        return fields.first { $0.text.localizedCaseInsensitiveContains(query) }
    }
}

extension DocumentStore {
    func prototypeIndex() -> [PrototypeMatch] {
        var matches: [PrototypeMatch] = []
        func index(_ doc: PaperModel.Document, component: ComponentID?, name: String) {
            let names = Dictionary(doc.graph.nodes.map { node in
                let view = node.kind == PatchKind.view ? node.layerID.flatMap { doc.layer($0)?.name } : nil
                return (node.id, view ?? node.name ?? registry.defaultTitle(for: node))
            }, uniquingKeysWith: { first, _ in first })
            let incoming = Dictionary(grouping: doc.graph.connections, by: { $0.to.node })
            for node in doc.graph.nodes {
                let view = node.kind == PatchKind.view ? node.layerID.flatMap { doc.layer($0) } : nil
                let level = node.layerID.flatMap { doc.screen.parent(of: $0)?.id } ?? node.home
                let path = level.map { doc.screen.path(to: $0).dropFirst().map(\.name) } ?? []
                typealias Field = PrototypeMatch.Field
                let cables = incoming[node.id] ?? []
                let wired = Set(cables.map { $0.to.port })
                var fields = cables.map { cable in
                    Field(text: (names[cable.from.node] ?? "") + "." + cable.from.port + " → " + cable.to.port,
                          port: cable.to.port)
                }
                if let view {
                    fields.append(Field(text: view.type.displayName, port: ""))
                    for input in view.inputs where !wired.contains(input.id) {
                        fields.append(Field(text: input.name + " = " + input.value(in: view).summary, port: input.id))
                    }
                    if let use = view.component, let definition = fullDocument.component(use.id) {
                        for port in definition.inputs where !wired.contains(port.id) {
                            let value = use.inputs[port.id] ?? port.defaultValue
                            fields.append(Field(text: port.name + " = " + value.summary, port: port.id))
                        }
                    }
                    for port in node.published ?? [] {
                        fields.append(Field(text: port.name, port: port.id, output: port.isOutput))
                    }
                } else {
                    let ports = registry.ports(for: node)
                    for port in ports.inputs {
                        let value = registry.literal(for: port, of: node)
                        let label = wired.contains(port.id) ? port.name : port.name + " = " + value.summary
                        fields.append(Field(text: label, port: port.id))
                    }
                    fields += ports.outputs.map { Field(text: $0.name, port: $0.id, output: true) }
                }
                fields.append(Field(text: registry.defaultTitle(for: node) + " " + node.kind, port: ""))
                matches.append(PrototypeMatch(component: component, node: node.id, title: names[node.id] ?? node.kind,
                    location: ([name] + path).joined(separator: " › "), fields: fields))
            }
        }
        index(fullDocument, component: nil, name: fullDocument.screen.name)
        for definition in fullDocument.components {
            if let doc = fullDocument.inside(of: definition.id) {
                index(doc, component: definition.id, name: definition.name)
            }
        }
        return matches
    }

    func revealMatch(_ match: PrototypeMatch, query: String = "") {
        showScope(match.component.map { [$0] } ?? [])
        if let field = match.matchingField(query), !field.port.isEmpty {
            foundPort = (PortRef(node: match.node, port: field.port), field.output)
        } else {
            foundPort = nil
        }
        revealInGraph(match.node)
    }
}

struct GraphSearchList<Item: Identifiable>: View {
    let prompt: String
    let items: [Item]
    let title: (Item) -> String
    let detail: (Item, String) -> String?
    let choose: (Item, String) -> Void
    @State private var query = ""
    @State private var selection: Item.ID?
    @FocusState private var focused: Bool

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = items.filter { detail($0, term) != nil }
        VStack(spacing: 8) {
            TextField(prompt, text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    if let item = results.first(where: { $0.id == selection }) ?? results.first { choose(item, term) }
                }
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    guard !results.isEmpty else { return .ignored }
                    let current = results.firstIndex { $0.id == selection } ?? -1
                    selection = results[min(results.count - 1, max(0, current + (press.key == .downArrow ? 1 : -1)))].id
                    return .handled
                }
                .onChange(of: query) { selection = nil }
            List(results, selection: $selection) { item in
                Button { choose(item, term) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(item)).lineLimit(1)
                        Text(detail(item, term) ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.overlay {
                if results.isEmpty { ContentUnavailableView.search(text: term) }
            }
        }.padding().onAppear { focused = true }
    }
}

struct FindInPrototype: View {
    let store: DocumentStore
    @State private var index: [PrototypeMatch]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            GraphSearchList(prompt: "Find views, patches, connections and values", items: index ?? [],
                            title: { $0.title }, detail: { $0.detail(for: $1) }) { match, term in
                dismiss()
                store.revealMatch(match, query: term)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding([.horizontal, .bottom])
        }
        .frame(width: 520, height: 440)
        .onAppear { if index == nil { index = store.prototypeIndex() } }
    }
}
