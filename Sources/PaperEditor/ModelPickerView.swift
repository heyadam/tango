import SwiftUI

/// Choosing which of a server's models the agent's menu offers: OpenRouter's hundreds, or
/// what a local server such as oMLX has. A sheet over Settings with a search field, filters
/// for what the agent needs (tools, pictures), and one checkbox a model.
struct ModelPickerView: View {
    let title: String
    let message: String
    /// Fetches the models: when the sheet opens, and again, fresh (`true`), on Try Again.
    let load: (_ force: Bool) async throws -> [CatalogModel]
    /// The ids of the models in the menu, and putting one in or taking it out.
    let chosen: Set<String>
    let choose: (CatalogModel, Bool) -> Void
    /// Chosen models to list even when the server no longer does, so they can be taken out.
    var kept: [CatalogModel] = []
    /// Whether the list starts showing only models that call tools: right for OpenRouter,
    /// where most can and the rest cannot work as the agent; wrong for a local server, which
    /// seldom says.
    var startsWithToolsOnly = false

    @Environment(\.dismiss) private var dismiss
    @State private var models: [CatalogModel] = []
    @State private var loading = true
    @State private var problem: String?
    @State private var filter = ModelCatalog.Filter()
    @State private var order = ModelCatalog.Order.newest
    /// Models taken out while only the chosen ones are shown: they stay in the list until the
    /// filter changes, so a slip of the mouse can be put right.
    @State private var unchosen: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 540, height: 560)
        .task {
            filter.toolsOnly = startsWithToolsOnly
            await reload(force: false)
        }
        .onChange(of: filter.chosenOnly) { unchosen = [] }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            // The search field and the menus share a row, so the filters below have a row of
            // their own: side by side, the chips were squeezed until their words were cut.
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $filter.text, prompt: Text(listed.isEmpty ? "Search" : "Search \(listed.count) models"))
                        .textFieldStyle(.plain)
                    if !filter.text.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { filter.text = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 7))
                let makers = ModelCatalog.makers(in: listed)
                if makers.count > 1 {
                    Picker("Maker", selection: $filter.maker) {
                        Text("All Makers").tag(String?.none)
                        Divider()
                        ForEach(makers, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("Only one maker's models")
                }
                Picker("Sort", selection: $order) {
                    ForEach(ModelCatalog.Order.allCases) { order in
                        Text(order.title).tag(order)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("How the list is ordered")
            }
            HStack(spacing: 6) {
                Text("Show only").foregroundStyle(.secondary)
                chip("Tools", systemImage: "hammer", isOn: $filter.toolsOnly, help: "Only models that can call tools. The agent builds with tools, so a model without them can only talk.")
                chip("Pictures", systemImage: "eye", isOn: $filter.visionOnly, help: "Only models that can see pictures: your attachments and the Viewer's snapshots.")
                if listed.contains(where: { $0.inputPrice != nil }) {
                    chip("Free", systemImage: "gift", isOn: $filter.freeOnly, help: "Only models that cost nothing. Free models have low rate limits.")
                }
                chip("Chosen", systemImage: "checkmark.circle", isOn: $filter.chosenOnly, help: "Only the models in the agent's menu.")
            }
            .controlSize(.small)
        }
        .padding(16)
    }

    @ViewBuilder private var content: some View {
        if loading, models.isEmpty {
            ProgressView("Loading models…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let problem, models.isEmpty {
            ContentUnavailableView {
                Label("Could Not List Models", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { Task { await reload(force: true) } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let found = ModelCatalog.find(in: listed, filter: filter, order: order, chosen: chosen.union(unchosen))
            if found.isEmpty {
                if filter.text.isEmpty {
                    // Nothing typed: the chips hid everything, which "No Results" would not say.
                    ContentUnavailableView {
                        Label("No Models Match These Filters", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text(filter.chosenOnly ? "None is in the menu yet." : "Turn a filter off to see more.")
                    } actions: {
                        Button("Clear Filters") { filter = ModelCatalog.Filter() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView.search(text: filter.text)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                List(found) { model in
                    ModelPickerRow(model: model, isOn: Binding(
                        get: { chosen.contains(model.id) },
                        set: { on in
                            if filter.chosenOnly, !on { unchosen.insert(model.id) }
                            choose(model, on)
                        }
                    ))
                }
                .listStyle(.inset)
                .alternatingRowBackgrounds()
            }
        }
    }

    private var footer: some View {
        HStack {
            let count = chosen.count
            Text(count == 0 ? "None chosen" : count == 1 ? "1 in the menu" : "\(count) in the menu")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if loading, !models.isEmpty { ProgressView().controlSize(.small) }
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }

    private func chip(_ title: String, systemImage: String, isOn: Binding<Bool>, help: String) -> some View {
        Toggle(isOn: isOn) {
            Label(title, systemImage: systemImage)
        }
        .toggleStyle(.button)
        .fixedSize()
        .help(help)
    }

    /// What the server lists, and after it the chosen models it no longer does.
    private var listed: [CatalogModel] {
        let ids = Set(models.map(\.id))
        return models + kept.filter { !ids.contains($0.id) }
    }

    private func reload(force: Bool) async {
        loading = true
        problem = nil
        defer { loading = false }
        do {
            models = try await load(force)
            if models.isEmpty { problem = "The server answered, but it lists no models." }
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// One model: a checkbox, its name and maker, and what it can do and costs.
private struct ModelPickerRow: View {
    let model: CatalogModel
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).lineLimit(1)
                    Text(model.maker.map { "\($0) · \(model.id)" } ?? model.id)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    let details = [ModelCatalog.context(model.contextLength), ModelCatalog.price(model)].compactMap(\.self)
                    if !details.isEmpty {
                        Text(details.joined(separator: " · "))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(model.isFree ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    }
                    HStack(spacing: 6) {
                        capability(model.tools, "hammer", "Calls tools")
                        capability(model.vision, "eye", "Sees pictures")
                        capability(model.reasoning, "brain", "Thinks before answering")
                    }
                    .font(.caption)
                }
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .toggleStyle(.checkbox)
        .help(help)
    }

    private var help: String {
        var lines = [model.summary ?? model.name]
        if model.inputPrice != nil { lines.append("Prices are dollars per million tokens read / written.") }
        if model.tools == false { lines.append("It cannot call tools, so as the agent it can only talk, not build.") }
        return lines.joined(separator: "\n\n")
    }

    /// An icon for something the model can do; nothing for what it cannot or did not say.
    @ViewBuilder private func capability(_ can: Bool?, _ symbol: String, _ words: String) -> some View {
        if can == true {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .help(words)
                .accessibilityLabel(words)
        }
    }
}
