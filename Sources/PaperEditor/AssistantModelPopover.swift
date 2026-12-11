import SwiftUI

/// Pure, testable index of available assistant models across all providers, powering
/// `AssistantModelPopover`'s search, provider filtering, recents, and setup hints.
enum AssistantModelIndex {
    struct Entry: Identifiable, Equatable {
        let model: AssistantSession.Model
        let title: String
        let subtitle: String?
        let contextBadge: String?
        let supportsVision: Bool?
        let supportsTools: Bool?

        var id: String { model.id }
    }

    struct ProviderGroup: Identifiable, Equatable {
        let provider: AssistantProvider
        let authLabel: String?
        let entries: [Entry]
        let setupAction: String?

        var id: AssistantProvider { provider }
        var isReady: Bool { setupAction == nil && !entries.isEmpty }
    }

    /// Builds the full list of provider groups for the current settings and saved keys.
    static func groups(
        localModels: String,
        hiddenLocalModels: String,
        openRouterModels: [CatalogModel],
        usesAccount: (AssistantProvider) -> Bool,
        hasKey: (String) -> Bool,
        defaults: UserDefaults = .standard
    ) -> [ProviderGroup] {
        let catalogByID = Dictionary(
            openRouterModels.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let goByID = Dictionary(
            GoCatalog.models(defaults).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        return AssistantProvider.allCases.map { provider in
            let auth: String? = switch provider {
            case .claude, .openAI, .gemini, .openCode:
                usesAccount(provider) ? (provider.accountProgram ?? "Account") : "API Key"
            case .openRouter:
                "API Key"
            case .local:
                "Local"
            }

            let models: [AssistantSession.Model] = switch provider {
            case .local:
                AssistantSession.Model.models(
                    listed: AssistantSettings.shownLocalModels(listed: localModels, hidden: hiddenLocalModels)
                )
            case .openRouter:
                openRouterModels.map { AssistantSession.Model(.openRouter, $0.id) }
            default:
                AssistantSession.Model.models(for: provider, defaults: defaults)
            }

            let setup: String?
            if provider == .local, models.isEmpty {
                setup = AssistantSettings.models(in: localModels).isEmpty
                    ? "Set Up a Local Server…"
                    : "Choose Local Models…"
            } else if AssistantComposer.needsKey(
                provider,
                usesAccount: usesAccount(provider),
                hasKey: hasKey(provider.keyAccount)
            ) {
                setup = "Add a Key in Settings…"
            } else if provider == .openRouter, models.isEmpty {
                setup = "Choose OpenRouter Models…"
            } else if provider == .openCode, models.isEmpty {
                // Neither `opencode` nor Go's catalog has listed any yet: Settings asks both.
                setup = "Set Up OpenCode Go…"
            } else {
                setup = nil
            }

            let entries: [Entry] = setup != nil ? [] : models.map { model in
                let catalog = provider == .openRouter ? catalogByID[model.rawValue]
                    : provider == .openCode ? goByID[model.rawValue] : nil
                let context = AssistantContextWindow.limit(
                    for: model,
                    openRouterModels: openRouterModels
                ).flatMap(ModelCatalog.context)
                let subtitle: String? = if model == .standard {
                    "Claude's default"
                } else if let maker = catalog?.maker {
                    maker
                } else {
                    nil
                }
                return Entry(
                    model: model,
                    title: model.title,
                    subtitle: subtitle,
                    contextBadge: context,
                    supportsVision: catalog?.vision,
                    supportsTools: catalog?.tools
                )
            }

            return ProviderGroup(
                provider: provider,
                authLabel: auth,
                entries: entries,
                setupAction: setup
            )
        }
    }

    /// Filters provider groups by optional provider tab and multi-word search query.
    static func filtered(
        groups: [ProviderGroup],
        selectedProvider: AssistantProvider?,
        query: String
    ) -> [ProviderGroup] {
        let words = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        let scoped = selectedProvider.map { wanted in groups.filter { $0.provider == wanted } } ?? groups
        guard !words.isEmpty else { return scoped }

        return scoped.compactMap { group in
            guard group.isReady else { return nil }
            let matching = group.entries.filter { entry in
                let haystack = [
                    entry.title,
                    entry.model.rawValue,
                    entry.subtitle ?? "",
                    group.provider.name,
                ].joined(separator: " ").lowercased()
                return words.allSatisfy(haystack.contains)
            }
            guard !matching.isEmpty else { return nil }
            return ProviderGroup(
                provider: group.provider,
                authLabel: group.authLabel,
                entries: matching,
                setupAction: nil
            )
        }
    }

    /// Resolves recently used models that are still offered in `groups`.
    static func recentEntries(
        from recent: [AssistantSession.Model],
        in groups: [ProviderGroup]
    ) -> [Entry] {
        let byID = Dictionary(
            groups.filter(\.isReady).flatMap(\.entries).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return recent.compactMap { byID[$0.id] }
    }
}

/// Unified Codex/Claude-style popover for choosing a model across providers, adjusting
/// Thinking Level, and toggling Fast Mode in one place.
struct AssistantModelPopover: View {
    @Bindable var session: AssistantSession
    let onSelectModel: (AssistantSession.Model) -> Void
    let fastBinding: Binding<Bool>
    let openSettings: () -> Void
    let dismiss: () -> Void

    @AppStorage(AssistantSettings.localModelsKey) private var localModels = ""
    @AppStorage(AssistantSettings.localHiddenModelsKey) private var hiddenLocalModels = ""
    @AppStorage(AssistantSettings.openRouterModelsKey) private var openRouterModels = ""
    @AppStorage(AssistantSettings.claudeUsesKeyKey) private var claudeUsesKey = false
    @AppStorage(AssistantSettings.openAIUsesAccountKey) private var openAIUsesAccount = false
    @AppStorage(AssistantSettings.geminiUsesAccountKey) private var geminiUsesAccount = false
    @AppStorage(AssistantSettings.codexModelsKey) private var codexModels = ""
    @AppStorage(AssistantSettings.antigravityModelsKey) private var antigravityModels = ""
    /// Whether OpenCode Go answers on a key, what `opencode` listed, and Go's catalog.
    @AppStorage(AssistantSettings.openCodeUsesAccountKey) private var openCodeUsesAccount = false
    private var openCodeUsesKey: Bool { !openCodeUsesAccount }
    @AppStorage(OpenCodeTransport.modelsKey) private var openCodeModels = ""
    @AppStorage(GoCatalog.catalogKey) private var goCatalog = ""
    @AppStorage(AssistantSettings.recentModelsKey) private var recentModelsText = ""

    @State private var query = ""
    @State private var selectedProvider: AssistantProvider?
    /// Highlighted row identifier (`rowID`, distinguishing `"recent:..."` from provider rows).
    @State private var highlightedRowID: String?
    /// Snapshot of recent models taken on popover open so clicking a model doesn't shift rows
    /// underneath the pointer while the popover remains open.
    @State private var snapshotRecents: [AssistantSession.Model] = []
    /// Incremented only on keyboard navigation (`↑`/`↓`) so hovering rows never auto-scrolls the list.
    @State private var keyboardScrollNonce = 0
    @FocusState private var searchFocused: Bool
    @Namespace private var providerPillNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Precomputed render snapshot so `body` decodes OpenRouter JSON and reads saved keys once
    /// per render instead of once per subview/computed property.
    private struct Snapshot {
        let catalog: [CatalogModel]
        let allGroups: [AssistantModelIndex.ProviderGroup]
        let readyGroups: [AssistantModelIndex.ProviderGroup]
        let unconfiguredGroups: [AssistantModelIndex.ProviderGroup]
        let recentEntries: [AssistantModelIndex.Entry]
        let navigableRows: [(rowID: String, entry: AssistantModelIndex.Entry)]
        let showsThinking: Bool
        let showsFast: Bool
    }

    private func makeSnapshot() -> Snapshot {
        // Touch account model lists so SwiftUI refreshes when Codex / Antigravity update them.
        _ = codexModels
        _ = antigravityModels
        _ = openCodeModels
        _ = goCatalog
        let catalog = AssistantSettings.catalog(in: openRouterModels)
        let allGroups = AssistantModelIndex.groups(
            localModels: localModels,
            hiddenLocalModels: hiddenLocalModels,
            openRouterModels: catalog,
            usesAccount: usesAccount,
            hasKey: { AIKeys.shared.hasKey(account: $0) }
        )
        let visibleGroups = AssistantModelIndex.filtered(groups: allGroups, selectedProvider: selectedProvider, query: query)
        let readyGroups = visibleGroups.filter(\.isReady)
        let unconfiguredGroups = visibleGroups.filter { !$0.isReady }
        let totalReadyCount = allGroups.filter(\.isReady).reduce(0) { $0 + $1.entries.count }
        let recentEntries: [AssistantModelIndex.Entry]
        if selectedProvider == nil,
           query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           totalReadyCount > 6 {
            let resolved = AssistantModelIndex.recentEntries(from: snapshotRecents, in: allGroups)
            recentEntries = resolved.count >= 2 ? resolved : []
        } else {
            recentEntries = []
        }
        var navigableRows: [(String, AssistantModelIndex.Entry)] = []
        for entry in recentEntries {
            navigableRows.append(("recent:\(entry.id)", entry))
        }
        for group in readyGroups {
            for entry in group.entries {
                navigableRows.append((entry.id, entry))
            }
        }
        return Snapshot(
            catalog: catalog,
            allGroups: allGroups,
            readyGroups: readyGroups,
            unconfiguredGroups: unconfiguredGroups,
            recentEntries: recentEntries,
            navigableRows: navigableRows,
            showsThinking: AssistantSettings.thinks(session.model, openRouterModels: catalog),
            showsFast: AssistantSettings.supportsFast(session.model.provider) || session.fast
        )
    }

    var body: some View {
        let snapshot = makeSnapshot()
        VStack(alignment: .leading, spacing: 0) {
            searchHeader(rows: snapshot.navigableRows)
            providerStrip(allGroups: snapshot.allGroups)
            Divider().opacity(0.6)
            modelList(snapshot)
            if snapshot.showsThinking || snapshot.showsFast {
                Divider().opacity(0.6)
                executionControls(showsThinking: snapshot.showsThinking, showsFast: snapshot.showsFast)
                    .transition(AssistantMotion.lift(reduceMotion: reduceMotion))
            }
            Divider().opacity(0.6)
            footer
        }
        .frame(width: 344)
        .assistantAnimation(AssistantMotion.reveal, value: snapshot.showsThinking)
        .assistantAnimation(AssistantMotion.reveal, value: snapshot.showsFast)
        .onAppear {
            snapshotRecents = AssistantSettings.recentModels(in: recentModelsText)
            highlightedRowID = session.model.id
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: query) {
            highlightedRowID = makeSnapshot().navigableRows.first?.rowID
        }
        .onChange(of: selectedProvider) {
            highlightedRowID = makeSnapshot().navigableRows.first?.rowID
        }
    }

    // MARK: Search & Provider Filter

    private func searchHeader(rows: [(rowID: String, entry: AssistantModelIndex.Entry)]) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(AssistantStyle.dim)
            TextField("Search models…", text: $query)
                .textFieldStyle(.plain)
                .font(AssistantStyle.small)
                .focused($searchFocused)
                .onSubmit { selectHighlighted(in: rows) }
                .onKeyPress(.downArrow) { moveHighlight(1, in: rows) }
                .onKeyPress(.upArrow) { moveHighlight(-1, in: rows) }
                .onKeyPress(.escape) {
                    if !query.isEmpty {
                        query = ""
                        return .handled
                    }
                    dismiss()
                    return .handled
                }
            if !query.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .foregroundStyle(AssistantStyle.faint)
                    .transition(AssistantMotion.pop(reduceMotion: reduceMotion, scale: 0.78))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(AssistantStyle.fill, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    searchFocused ? Color.accentColor.opacity(0.45) : AssistantStyle.subtleLine,
                    lineWidth: 1
                )
        }
        .assistantAnimation(AssistantMotion.focus, value: searchFocused)
        .assistantAnimation(AssistantMotion.control, value: query.isEmpty)
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func providerStrip(allGroups: [AssistantModelIndex.ProviderGroup]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ProviderFilterPill(
                    title: "All",
                    isSelected: selectedProvider == nil,
                    isReady: true,
                    namespace: providerPillNamespace
                ) {
                    AssistantMotion.animate(AssistantMotion.segment, reduceMotion: reduceMotion) {
                        selectedProvider = nil
                    }
                }
                ForEach(allGroups) { group in
                    ProviderFilterPill(
                        title: group.provider.name,
                        isSelected: selectedProvider == group.provider,
                        isReady: group.isReady,
                        namespace: providerPillNamespace
                    ) {
                        AssistantMotion.animate(AssistantMotion.segment, reduceMotion: reduceMotion) {
                            selectedProvider = selectedProvider == group.provider ? nil : group.provider
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
        .assistantAnimation(AssistantMotion.segment, value: selectedProvider)
    }

    // MARK: Model List

    private func modelList(_ snapshot: Snapshot) -> some View {
        let isSearching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let selectedProvider,
                       !isSearching,
                       let only = snapshot.unconfiguredGroups.first(where: { $0.provider == selectedProvider }),
                       snapshot.readyGroups.isEmpty {
                        unconfiguredCard(for: only)
                    } else if snapshot.readyGroups.isEmpty {
                        emptySearchState
                    } else {
                        if !snapshot.recentEntries.isEmpty {
                            sectionHeader("Recent", badge: nil, actionTitle: nil, action: nil)
                            ForEach(snapshot.recentEntries) { entry in
                                modelRow(entry, rowID: "recent:\(entry.id)")
                            }
                        }

                        ForEach(snapshot.readyGroups) { group in
                            let manageTitle: String? = (group.provider == .openRouter || group.provider == .local) ? "Manage…" : nil
                            sectionHeader(
                                group.provider.name,
                                badge: group.authLabel,
                                actionTitle: manageTitle,
                                action: manageTitle == nil ? nil : {
                                    dismiss()
                                    openSettings()
                                }
                            )
                            ForEach(group.entries) { entry in
                                modelRow(entry, rowID: entry.id)
                            }
                        }

                        if !isSearching, selectedProvider == nil, !snapshot.unconfiguredGroups.isEmpty {
                            sectionHeader("More Providers", badge: nil, actionTitle: nil, action: nil)
                            ForEach(snapshot.unconfiguredGroups) { group in
                                Button {
                                    dismiss()
                                    openSettings()
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(group.provider.name)
                                            .font(AssistantStyle.small)
                                            .foregroundStyle(AssistantStyle.dim)
                                        Spacer(minLength: 6)
                                        Text(group.setupAction ?? "Set up…")
                                            .font(AssistantStyle.tiny)
                                            .foregroundStyle(.tint)
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(height: 28)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(AssistantSubtlePillButtonStyle())
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 248)
            .onChange(of: keyboardScrollNonce) { _, _ in
                guard let id = highlightedRowID else { return }
                AssistantMotion.animate(AssistantMotion.scroll, reduceMotion: reduceMotion) {
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private func sectionHeader(
        _ title: String,
        badge: String?,
        actionTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(AssistantStyle.micro.weight(.semibold))
                .foregroundStyle(AssistantStyle.faint)
                .textCase(.uppercase)
            if let badge {
                Text(badge)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(AssistantStyle.faint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(AssistantStyle.fill, in: .capsule)
            }
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(AssistantStyle.micro.weight(.medium))
                    .foregroundStyle(.tint)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 3)
    }

    private func modelRow(_ entry: AssistantModelIndex.Entry, rowID: String) -> some View {
        let isSelected = session.model == entry.model
        let isHighlighted = highlightedRowID == rowID
        return Button {
            pick(entry.model, rowID: rowID)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.tint)
                    .opacity(isSelected ? 1 : 0)
                    .scaleEffect(isSelected || reduceMotion ? 1 : 0.6)
                    .frame(width: 13)
                    .assistantAnimation(AssistantMotion.control, value: isSelected)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(AssistantStyle.small.weight(isSelected ? .medium : .regular))
                        .foregroundStyle(AssistantStyle.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let subtitle = entry.subtitle {
                        Text(subtitle)
                            .font(AssistantStyle.micro)
                            .foregroundStyle(AssistantStyle.faint)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if entry.supportsVision == false {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 9.5))
                        .foregroundStyle(AssistantStyle.faint)
                        .help("This model does not accept pictures")
                }
                if let context = entry.contextBadge {
                    Text(context)
                        .font(AssistantStyle.micro.monospacedDigit())
                        .foregroundStyle(AssistantStyle.faint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, entry.subtitle == nil ? 5 : 4)
            .frame(minHeight: 28)
            .background(
                isHighlighted
                    ? AssistantStyle.raised
                    : isSelected ? AssistantStyle.accentSoft.opacity(0.6) : .clear,
                in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
            )
            .contentShape(.rect)
            .assistantAnimation(AssistantMotion.hover, value: isHighlighted)
            .assistantAnimation(AssistantMotion.control, value: isSelected)
        }
        .buttonStyle(.plain)
        .id(rowID)
        .onHover { hovering in
            if hovering { highlightedRowID = rowID }
        }
    }

    private func unconfiguredCard(for group: AssistantModelIndex.ProviderGroup) -> some View {
        VStack(spacing: 8) {
            Text("\(group.provider.name) isn't set up yet")
                .font(AssistantStyle.small.weight(.medium))
                .foregroundStyle(AssistantStyle.text)
            Text(group.setupAction ?? "Configure in Settings to see its models here.")
                .font(AssistantStyle.tiny)
                .foregroundStyle(AssistantStyle.dim)
                .multilineTextAlignment(.center)
            Button("Open AI Settings…") {
                dismiss()
                openSettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
    }

    private var emptySearchState: some View {
        VStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(AssistantStyle.faint)
            Text("No models matching “\(query)”")
                .font(AssistantStyle.small)
                .foregroundStyle(AssistantStyle.dim)
                .lineLimit(1)
            HStack(spacing: 8) {
                if selectedProvider != nil {
                    Button("Search All Providers") { selectedProvider = nil }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                Button("Clear") { query = "" }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
    }

    // MARK: Thinking & Fast Controls

    private func executionControls(showsThinking: Bool, showsFast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsThinking {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "brain")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(AssistantStyle.dim)
                        Text("Thinking")
                            .font(AssistantStyle.tiny.weight(.medium))
                            .foregroundStyle(AssistantStyle.text)
                        Spacer(minLength: 4)
                        Text(session.isEmpty ? session.effort.title : "Applies next turn")
                            .font(AssistantStyle.micro)
                            .foregroundStyle(AssistantStyle.faint)
                    }

                    AssistantSegmentedStrip(
                        options: Array(AssistantSession.Effort.allCases),
                        selection: session.effort,
                        title: \.shortTitle,
                        help: { "Thinking level: \($0.title)" },
                        onSelect: { session.effort = $0 }
                    )
                }
            }

            if showsFast {
                HStack(spacing: 8) {
                    Image(systemName: fastBinding.wrappedValue ? "bolt.fill" : "bolt")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(fastBinding.wrappedValue ? AnyShapeStyle(.orange) : AnyShapeStyle(AssistantStyle.dim))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .frame(width: 16)
                        .assistantAnimation(AssistantMotion.control, value: fastBinding.wrappedValue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Fast Mode")
                            .font(AssistantStyle.tiny.weight(.medium))
                            .foregroundStyle(AssistantStyle.text)
                        Text("Same model, quicker replies, higher cost")
                            .font(AssistantStyle.micro)
                            .foregroundStyle(AssistantStyle.faint)
                    }
                    Spacer(minLength: 6)
                    Toggle("Fast Mode", isOn: fastBinding)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button {
                dismiss()
                openSettings()
            } label: {
                Label("Provider Settings…", systemImage: "gearshape")
                    .font(AssistantStyle.tiny)
                    .foregroundStyle(AssistantStyle.dim)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
            .buttonStyle(AssistantSubtlePillButtonStyle())
            .padding(.leading, -6)
            Spacer(minLength: 8)
            Text("↑↓  ↵")
                .font(AssistantStyle.micro)
                .foregroundStyle(AssistantStyle.faint)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: Actions

    private func usesAccount(_ provider: AssistantProvider) -> Bool {
        switch provider {
        case .claude: !claudeUsesKey
        case .openAI: openAIUsesAccount
        case .gemini: geminiUsesAccount
        case .openCode: !openCodeUsesKey
        default: AssistantSettings.usesAccount(provider)
        }
    }

    private func moveHighlight(_ step: Int, in rows: [(rowID: String, entry: AssistantModelIndex.Entry)]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        if let current = highlightedRowID, let index = rows.firstIndex(where: { $0.rowID == current }) {
            highlightedRowID = rows[(index + step + rows.count) % rows.count].rowID
        } else {
            highlightedRowID = step > 0 ? rows.first?.rowID : rows.last?.rowID
        }
        keyboardScrollNonce &+= 1
        return .handled
    }

    private func selectHighlighted(in rows: [(rowID: String, entry: AssistantModelIndex.Entry)]) {
        guard let target = rows.first(where: { $0.rowID == highlightedRowID }) ?? rows.first else { return }
        pick(target.entry.model, rowID: target.rowID)
    }

    private func pick(_ model: AssistantSession.Model, rowID: String) {
        AssistantSettings.remember(model)
        highlightedRowID = rowID
        if session.model != model {
            onSelectModel(model)
        }
    }
}

/// Interactive provider filter pill with hover state and a gliding `matchedGeometryEffect` selection fill.
private struct ProviderFilterPill: View {
    let title: String
    let isSelected: Bool
    let isReady: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AssistantStyle.tiny.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(
                    isSelected
                        ? AnyShapeStyle(.tint)
                        : isHovered
                            ? AnyShapeStyle(AssistantStyle.text)
                            : isReady ? AnyShapeStyle(AssistantStyle.dim) : AnyShapeStyle(AssistantStyle.faint)
                )
                .padding(.horizontal, 7.5)
                .padding(.vertical, 4)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(AssistantStyle.accentSoft)
                            .overlay {
                                Capsule().strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75)
                            }
                            .matchedGeometryEffect(id: "provider-filter-pill", in: namespace)
                    } else {
                        Capsule()
                            .fill(isHovered ? AssistantStyle.raised : AssistantStyle.fill)
                            .overlay {
                                Capsule().strokeBorder(AssistantStyle.subtleLine, lineWidth: 0.75)
                            }
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .scaleEffect(isHovered && !isSelected && !reduceMotion ? 1.02 : 1)
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
    }
}
