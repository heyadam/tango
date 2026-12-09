import AppKit
import PaperEngine
import PaperModel
import SwiftUI
import UniformTypeIdentifiers

/// Finding a view or patch by typing "@" and part of its name.
enum AssistantMention {
    struct Candidate: Identifiable, Equatable {
        var target: AssistantReference.Target
        var title: String
        /// What kind of thing it is, and for a patch on a view, which view.
        var detail: String
        var symbol: String

        var id: String {
            switch target {
            case let .view(id): "view-\(id)"
            case let .patch(id): "patch-\(id)"
            case .media: "media"
            }
        }
    }

    /// What is being typed after an "@" at the end of the draft; nil when there is none.
    /// The "@" must start a word, so an address like me@example.com is left alone.
    static func query(in draft: String) -> String? {
        guard let match = draft.firstMatch(of: /(?:^|\s)@([^\s@]*)$/) else { return nil }
        return String(match.1)
    }

    /// The draft with the "@…" being typed taken off its end.
    static func removingQuery(from draft: String) -> String {
        guard let at = draft.lastIndex(of: "@") else { return draft }
        return String(draft[..<at])
    }

    /// Views and patches whose name has `query` in it: names that start with it first, then
    /// views before patches, in document order.
    static func candidates(for query: String, in store: DocumentStore, limit: Int = 7) -> [Candidate] {
        let document = store.document
        var all: [Candidate] = document.screen.flattened.filter { $0.id != document.screen.id }.map {
            Candidate(target: .view($0.id), title: $0.name, detail: $0.type.displayName, symbol: $0.type.symbolName)
        }
        all += document.graph.patches.map { node in
            let kind = store.registry.defaultTitle(for: node)
            let view = node.layerID.flatMap { document.layer($0) }?.name
            return Candidate(
                target: .patch(node.id), title: store.title(for: node),
                detail: view.map { "\(kind) on \($0)" } ?? kind,
                symbol: "point.3.connected.trianglepath.dotted"
            )
        }
        let wanted = query.lowercased()
        guard !wanted.isEmpty else { return Array(all.prefix(limit)) }
        let matching = all.filter { $0.title.lowercased().contains(wanted) || $0.detail.lowercased().contains(wanted) }
        let leading = matching.filter { $0.title.lowercased().hasPrefix(wanted) }
        return Array((leading + matching.filter { !leading.contains($0) }).prefix(limit))
    }
}

/// Where a message is written: what it points at as chips, the text, and the controls.
struct AssistantComposer: View {
    @Bindable var session: AssistantSession
    @Binding var draft: String
    var typing: FocusState<Bool>.Binding
    /// True while files are dragged over the panel.
    var isDropTarget: Bool
    /// What choosing a model does; the list of chats starts a new chat for it when this one has begun.
    var changeModel: ((AssistantSession.Model) -> Void)?
    /// What switching Multi-Agent does; the list of chats starts a new chat for it when this one has begun.
    var changeAgents: ((Bool) -> Void)?
    /// Spacious, elevated styling for chat-first Agent mode.
    var prominent: Bool = false
    /// Optional Escape hook when no mention popup is open (e.g. dismissing the summoned pane).
    var onEscape: (() -> Bool)? = nil

    @Environment(\.openSettings) private var openSettings
    /// The scene's, when the composer is in a workspace pane (Agents mode's chat).
    @Environment(\.sceneOpenSettings) private var sceneOpenSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObserveInjection private var inject

    /// Opens Settings on the pane that has the keys and the local server.
    private func showAISettings() {
        UserDefaults.standard.set(SettingsPane.ai.rawValue, forKey: "settingsPane")
        (sceneOpenSettings ?? openSettings)()
    }

    /// The local server's models, followed here so the menu has them as soon as Settings lists them.
    @AppStorage(AssistantSettings.localModelsKey) private var localModels = ""
    @AppStorage(AssistantSettings.localHiddenModelsKey) private var hiddenLocalModels = ""
    /// The OpenRouter models chosen in Settings, followed the same way.
    @AppStorage(AssistantSettings.openRouterModelsKey) private var openRouterModels = ""
    /// Whether OpenAI and Gemini answer through Codex and Antigravity, and what those listed:
    /// on an account the menu offers the account's models, with no key needed.
    @AppStorage(AssistantSettings.openAIUsesAccountKey) private var openAIUsesAccount = false
    @AppStorage(AssistantSettings.geminiUsesAccountKey) private var geminiUsesAccount = false
    @AppStorage(AssistantSettings.codexModelsKey) private var codexModels = ""
    @AppStorage(AssistantSettings.antigravityModelsKey) private var antigravityModels = ""
    /// Whether OpenCode Go answers on a key, what `opencode` listed, and Go's catalog (the
    /// menu on a key, and the models' names and thinking either way).
    @AppStorage(AssistantSettings.openCodeUsesKeyKey) private var openCodeUsesKey = false
    @AppStorage(OpenCodeTransport.modelsKey) private var openCodeModels = ""
    @AppStorage(GoCatalog.catalogKey) private var goCatalog = ""
    /// How much of the graph an agent's new patches may move (`PatchLayoutScope.preferred`),
    /// read from the same defaults so the checkmark follows a change made anywhere.
    @AppStorage(PatchLayoutScope.preferenceKey, store: PatchLayoutScope.defaults)
    private var layoutScope: PatchLayoutScope = .cabledViews
    @State private var highlighted = 0
    /// Shown the first time something that costs more is switched on.
    @State private var saysCost = false
    /// The draft for which the person closed the list of suggestions with Escape.
    @State private var dismissedFor: String?

    private var store: DocumentStore { session.store }

    private var mentionQuery: String? {
        dismissedFor == draft ? nil : AssistantMention.query(in: draft)
    }

    private var candidates: [AssistantMention.Candidate] {
        mentionQuery.map { AssistantMention.candidates(for: $0, in: store) } ?? []
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let candidates = self.candidates
        VStack(alignment: .leading, spacing: AssistantStyle.lineSpacing) {
            if mentionQuery != nil {
                suggestions(candidates)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let notice = session.composerNotice {
                HStack(spacing: 8) {
                    AssistantRow(symbol: "exclamationmark.triangle.fill", color: .orange) {
                        Text(notice).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button("Dismiss", systemImage: "xmark") { session.composerNotice = nil }
                        .buttonStyle(AssistantIconButtonStyle(size: 18, iconSize: 9))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(AssistantStyle.warningSoft, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.25), lineWidth: 1)
                }
            }
            if let notice = session.fastNotice {
                AssistantRow(symbol: "bolt.slash", color: AssistantStyle.dim) {
                    Text(notice).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                        .strokeBorder(AssistantStyle.subtleLine, lineWidth: 1)
                }
            }
            VStack(alignment: .leading, spacing: prominent ? 12 : 9) {
                chips
                TextField(session.waitingQuestion != nil ? "Type your answer…" : session.isWorking ? "Add a follow-up…" : "Ask Tango to build or change…", text: $draft, axis: .vertical)
                    .lineLimit(prominent ? 2...10 : 1...8)
                    .textFieldStyle(.plain)
                    .font(AssistantStyle.body)
                    .focused(typing)
                    .onSubmit(send)
                    .onKeyPress(.downArrow) { move(1, among: candidates) }
                    .onKeyPress(.upArrow) { move(-1, among: candidates) }
                    .onKeyPress(.tab) { pickHighlighted(candidates) }
                    .onKeyPress(keys: [.return]) { event in
                        if pickHighlighted(candidates) == .handled { return .handled }
                        if session.isWorking, canSend, event.modifiers.contains(.option) {
                            steer()
                            return .handled
                        }
                        return .ignored
                    }
                    .onKeyPress(.escape) {
                        if mentionQuery != nil {
                            dismissedFor = draft
                            return .handled
                        }
                        if store.isPickingViewerView {
                            store.isPickingViewerView = false
                            return .handled
                        }
                        if let onEscape, onEscape() {
                            return .handled
                        }
                        return .ignored
                    }
                controls
            }
            .modifier(ComposerSurfaceModifier(
                prominent: prominent, focused: typing.wrappedValue,
                dropTargeted: isDropTarget, reduceTransparency: reduceTransparency
            ))
        }
        .onChange(of: draft) {
            highlighted = 0
            // A local model reads its instructions while the person is still typing.
            if !draft.isEmpty { session.warmUp() }
        }
        .alert("This costs more", isPresented: $saysCost) {
            Button("OK") {}
        } message: {
            Text("Fast answers are billed at a premium, about twice the usual price where a model has them. Multi-Agent runs several agents at once, each using as much as a chat of its own.")
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: store.assistantReferences.map(\.id))
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: mentionQuery != nil)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: canSend)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: session.isWorking)
        .enableInjection()
    }

    // MARK: Chips

    private var selectionTitle: String? {
        let selected = store.selectedNodes
        guard !selected.isEmpty else { return nil }
        // Avoid duplicating the dashed selection chip when every selected node is already pinned.
        let pinnedTargets = Set(store.assistantReferences.compactMap { ref -> NodeID? in
            switch ref.target {
            case let .patch(id): id
            case let .view(layerID): store.viewNode(for: layerID)?.id
            case .media: nil
            }
        })
        if selected.isSubset(of: pinnedTargets) { return nil }
        if selected.count == 1, let node = store.document.graph.node(selected.first!) { return store.title(for: node) }
        return "\(selected.count) selected"
    }

    @ViewBuilder private var chips: some View {
        let held = store.assistantReferences.compactMap { $0.chip(in: store) }
        if !held.isEmpty || selectionTitle != nil || session.attaching > 0 {
            FlowLayout(spacing: 5) {
                if let title = selectionTitle {
                    SelectionChip(title: title) { store.addToAssistant() }
                }
                ForEach(held) { chip in
                    AssistantChip(chip: chip, store: store) {
                        store.assistantReferences.removeAll { $0.id == chip.id }
                    }
                }
                if session.attaching > 0 {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Attaching…").font(AssistantStyle.tiny).foregroundStyle(AssistantStyle.dim)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: AssistantStyle.chipHeight)
                    .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous))
                }
            }
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: prominent ? 4 : 2) {
            Button("Attach Picture or Video", systemImage: "paperclip", action: chooseFiles)
                .buttonStyle(AssistantIconButtonStyle())
                .help("Attach a picture or a video of what you want. You can also drop or paste one.")
            Button("Point at a View or Patch", systemImage: "at") {
                if !draft.isEmpty, draft.last?.isWhitespace == false { draft += " " }
                draft += "@"
                dismissedFor = nil
                typing.wrappedValue = true
            }
            .buttonStyle(AssistantIconButtonStyle())
            .help("Point at a view or a patch by name")
            layoutMenu
            if prominent, store.isViewerVisible {
                Rectangle()
                    .fill(AssistantStyle.subtleLine)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)
                Button {
                    store.isPickingViewerView.toggle()
                } label: {
                    AssistantMenuPill(active: store.isPickingViewerView) {
                        HStack(spacing: 4) {
                            Image(systemName: "scope")
                                .font(.system(size: 11.5, weight: .medium))
                            if store.isPickingViewerView {
                                Text("Click in Viewer…")
                                    .font(AssistantStyle.tiny.weight(.medium))
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Pick a View from the Viewer")
                .help(store.isPickingViewerView
                    ? "Click any view in the Viewer to reference it here, or press Escape to cancel"
                    : "Pick a view from the Viewer to reference it here (or Command-Click any view in the Viewer)")
            }

            Spacer(minLength: 4)

            Menu {
                ForEach(AssistantProvider.allCases) { provider in
                    Section(provider.name) { models(of: provider) }
                }
            } label: {
                menuLabel(modelTitle)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            // The one control that gives way: a long model name ends in "…" so the sidebar
            // narrows to the same minimum with the agent as with the views.
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(-1)
            .help("Who answers. Changing the model starts a new chat.")

            if AssistantSettings.thinks(
                session.model, openRouterModels: AssistantSettings.catalog(in: openRouterModels),
                goModels: goCatalog.isEmpty ? [] : GoCatalog.models()
            ) {
                Menu {
                    Picker("Thinking", selection: $session.effort) {
                        ForEach(AssistantSession.Effort.allCases) { effort in
                            Text(effort.title).tag(effort)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    menuLabel(session.effort.title)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("How hard it thinks before answering: \(session.effort.title). Applies from your next message.")
            }

            Menu {
                // Each item's second line is the subtitle macOS draws under it: what it does, in a few words.
                Toggle(isOn: boost(AssistantSettings.fastKey, get: { session.fast }) { session.fast = $0 }) {
                    Text("Fast")
                    Text("Same model, quicker replies, higher cost")
                }
                Toggle(isOn: boost(AssistantSettings.agentsKey, get: { session.agents }) { on in
                    if let changeAgents { changeAgents(on) } else { session.agents = on }
                }) {
                    Text("Multi-Agent")
                    Text("Hands work to several agents at once")
                }
                if session.agents {
                    Picker(selection: $session.variations) {
                        Text("Let the Agent Decide").tag(0)
                        ForEach([2, 3, 4, 6], id: \.self) { Text("\($0)").tag($0) }
                    } label: {
                        Text("Variations")
                        Text("How many versions your next message makes")
                    }
                    .pickerStyle(.menu)
                    Toggle(isOn: $session.fastWorkers) {
                        Text("Fast Workers")
                        Text("Agents use a lighter model for quicker drafts")
                    }
                }
            } label: {
                let isActive = session.fast || session.agents
                AssistantMenuPill(active: isActive) {
                    HStack(spacing: 3) {
                        Image(systemName: isActive ? "bolt.fill" : "bolt")
                            .font(.system(size: 11, weight: .semibold))
                        if session.variations > 1 {
                            Text("×\(session.variations)")
                                .font(AssistantStyle.tiny.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Fast and Multi-Agent")
            .help(boostHelp)

            HStack(spacing: 5) {
                // Stop stays in reach while a follow-up is typed; Queue sits beside it then.
                if session.isWorking {
                    ComposerActionButton(
                        title: "Stop", symbol: "stop.fill", iconSize: 9, isOn: true,
                        fill: AnyShapeStyle(AssistantStyle.text),
                        iconColor: Color(nsColor: .windowBackgroundColor),
                        action: { session.stop() }
                    )
                    .help(session.status == AssistantSession.stopping ? "Stop now, ending the conversation's line" : "Stop the answer in progress")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
                if session.isWorking, canSend {
                    ComposerActionButton(
                        title: "Steer", symbol: "arrow.turn.down.right", iconSize: 11,
                        isOn: true, fill: AnyShapeStyle(Color.orange), iconColor: .white, action: steer
                    )
                    .help(session.waitingQuestion != nil
                        ? "Set the question aside, interrupt the current turn and redirect it with this message (Option-Return)"
                        : "Interrupt the current turn and redirect it with this message (Option-Return)")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
                if !session.isWorking || canSend {
                    ComposerActionButton(
                        title: sendTitle, symbol: "arrow.up", iconSize: 12,
                        isOn: canSend, fill: AnyShapeStyle(.tint), iconColor: .white, action: send
                    )
                    .disabled(!canSend)
                    .help(sendHelp)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .padding(.leading, 3)
        }
        // Align the leading icon visually with the text input above.
        .padding(.leading, -5)
    }

    /// While a question waits, what is sent answers it at once rather than waiting its turn.
    private var sendTitle: String {
        session.waitingQuestion != nil ? "Answer" : session.isWorking ? "Queue" : "Send"
    }

    private var sendHelp: String {
        if session.waitingQuestion != nil { return "Answer the question with this, and the answer goes on (Return)" }
        return session.isWorking ? "Send when the answer in progress is finished (Return)" : "Send (Return)"
    }

    /// A switch for something that costs more: remembered for new chats and windows, and
    /// explained once, the first time any of them is switched on.
    private func boost(_ key: String, get: @escaping @MainActor @Sendable () -> Bool, set: @escaping @MainActor @Sendable (Bool) -> Void) -> Binding<Bool> {
        Binding(
            get: { MainActor.assumeIsolated { get() } },
            set: { on in
                MainActor.assumeIsolated {
                    set(on)
                    UserDefaults.standard.set(on, forKey: key)
                    if on, !UserDefaults.standard.bool(forKey: AssistantSettings.costSaidKey) {
                        UserDefaults.standard.set(true, forKey: AssistantSettings.costSaidKey)
                        saysCost = true
                    }
                }
            }
        )
    }

    private var boostHelp: String {
        var parts = ["Fast: the same model answers quicker, at a higher price."]
        parts.append("Multi-Agent: the agent can hand work to several agents at once, each on a private copy, for variations to choose from.")
        if session.agents {
            parts.append(session.variations > 1 ? "Your next message asks for \(session.variations) variations." : "Switching Multi-Agent in a chat that has begun starts a new chat.")
        }
        return parts.joined(separator: " ")
    }

    /// What the menu offers of one provider: its models, or the way to set it up.
    @ViewBuilder private func models(of provider: AssistantProvider) -> some View {
        let models: [AssistantSession.Model] = switch provider {
        case .local:
            AssistantSession.Model.models(listed: AssistantSettings.shownLocalModels(listed: localModels, hidden: hiddenLocalModels))
        case .openRouter:
            AssistantSettings.catalog(in: openRouterModels).map { AssistantSession.Model(.openRouter, $0.id) }
        default:
            // OpenAI's, Gemini's and OpenCode Go's follow the account settings and lists
            // above, kept in `AppStorage` so the menu is drawn again when they change.
            AssistantSession.Model.models(for: provider)
        }
        if provider == .local, models.isEmpty {
            Button(AssistantSettings.models(in: localModels).isEmpty ? "Set Up a Local Server…" : "Choose Local Models…", action: showAISettings)
        } else if Self.needsKey(provider, usesAccount: usesAccount(provider), hasKey: AIKeys.shared.hasKey(account: provider.keyAccount)) {
            Button("Add a Key in Settings…", action: showAISettings)
        } else if provider == .openRouter, models.isEmpty {
            Button("Choose OpenRouter Models…", action: showAISettings)
        } else if provider == .openCode, models.isEmpty {
            // Neither `opencode` nor Go's catalog has listed any yet: Settings asks both.
            Button("Set Up OpenCode Go…", action: showAISettings)
        } else {
            ForEach(models) { model in
                Toggle(model.title, isOn: Binding(
                    get: { session.model == model },
                    set: { chosen in
                        guard chosen, session.model != model else { return }
                        AssistantSettings.remember(model)
                        if let changeModel { changeModel(model) } else { session.model = model }
                    }
                ))
            }
        }
    }

    /// Whether the menu offers a way to add a key in place of a provider's models: only for
    /// those that answer on a key, when they have none. On an account (Codex, Antigravity,
    /// OpenCode) its models are listed as usual.
    static func needsKey(_ provider: AssistantProvider, usesAccount: Bool, hasKey: Bool) -> Bool {
        guard [.openAI, .gemini, .openRouter, .openCode].contains(provider) else { return false }
        if provider.hasAccountSignIn, usesAccount { return false }
        return !hasKey
    }

    private func usesAccount(_ provider: AssistantProvider) -> Bool {
        switch provider {
        case .openAI: openAIUsesAccount
        case .gemini: geminiUsesAccount
        case .openCode: !openCodeUsesKey
        default: AssistantSettings.usesAccount(provider)
        }
    }

    /// The model that answers, by name once Claude has said which one Default is.
    private var modelTitle: String {
        session.model == .standard ? (session.answeringModel ?? "Default") : session.model.title
    }

    /// Where an agent's new patches go: a choice kept for every chat and window.
    private var layoutMenu: some View {
        Menu {
            Section("When an agent adds patches, lay out") {
                // Toggles rather than a Picker, so each choice can carry the subtitle macOS
                // draws under a menu item, as the bolt's menu does.
                ForEach(PatchLayoutScope.menuOrder, id: \.self) { scope in
                    Toggle(isOn: Binding(get: { layoutScope == scope }, set: { if $0 { layoutScope = scope } })) {
                        Text(scope.title)
                        Text(scope.detail)
                    }
                }
            }
        } label: {
            Label("Patch Layout", systemImage: "point.3.connected.trianglepath.dotted")
        }
        .menuStyle(.button)
        .buttonStyle(AssistantIconButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Where an agent puts the patches it adds: \(layoutScope.title.lowercased())")
    }

    /// A menu's label in the composer: interactive pill with dim words and a crisp chevron.
    private func menuLabel(_ title: String) -> some View {
        AssistantMenuPill {
            HStack(spacing: 3) {
                Text(title).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .opacity(0.75)
            }
        }
    }

    // MARK: Suggestions

    private func suggestions(_ candidates: [AssistantMention.Candidate]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                if candidates.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(AssistantStyle.rowIcon)
                        Text("No view or patch by that name")
                    }
                    .foregroundStyle(AssistantStyle.dim)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                }
                ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                    let isOn = index == highlighted
                    Button { pick(candidate) } label: {
                        HStack(spacing: AssistantStyle.iconGap) {
                            Image(systemName: candidate.symbol)
                                .font(AssistantStyle.rowIcon)
                                .frame(width: AssistantStyle.iconColumn)
                                .foregroundStyle(
                                    isOn
                                        ? AnyShapeStyle(.white)
                                        : candidate.isView ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim)
                                )
                            Text(candidate.title)
                                .lineLimit(1)
                                .fontWeight(isOn ? .medium : .regular)
                            Spacer(minLength: 6)
                            Text(candidate.detail)
                                .font(AssistantStyle.tiny)
                                .lineLimit(1)
                                .foregroundStyle(isOn ? AnyShapeStyle(.white.opacity(0.82)) : AnyShapeStyle(AssistantStyle.dim))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 27)
                        .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(AssistantStyle.text))
                        .background(
                            isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                        )
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .onHover { if $0 { highlighted = index } }
                }
            }
            .padding(4)

            if !candidates.isEmpty {
                HStack(spacing: 10) {
                    Label("Navigate", systemImage: "arrow.up.arrow.down")
                    Label("Attach", systemImage: "return")
                    Spacer(minLength: 0)
                    Text("esc")
                }
                .labelStyle(CompactHintLabelStyle())
                .font(AssistantStyle.micro)
                .foregroundStyle(AssistantStyle.faint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(AssistantStyle.fill)
                .overlay(alignment: .top) {
                    Rectangle().fill(AssistantStyle.subtleLine).frame(height: 1)
                }
            }
        }
        .font(AssistantStyle.small)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AssistantStyle.popoverFill)
        .clipShape(.rect(cornerRadius: AssistantStyle.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                .strokeBorder(AssistantStyle.composerBorder, lineWidth: 1)
        }
        .shadow(color: AssistantStyle.shadow, radius: 10, y: 4)
    }

    private func move(_ step: Int, among candidates: [AssistantMention.Candidate]) -> KeyPress.Result {
        guard !candidates.isEmpty else { return .ignored }
        highlighted = (highlighted + step + candidates.count) % candidates.count
        return .handled
    }

    private func pickHighlighted(_ candidates: [AssistantMention.Candidate]) -> KeyPress.Result {
        guard candidates.indices.contains(highlighted) else { return .ignored }
        pick(candidates[highlighted])
        return .handled
    }

    private func pick(_ candidate: AssistantMention.Candidate) {
        draft = AssistantMention.removingQuery(from: draft)
        if !store.assistantReferences.contains(where: { $0.target == candidate.target }) {
            store.assistantReferences.append(AssistantReference(candidate.target))
        }
        typing.wrappedValue = true
    }

    // MARK: Sending

    private func send() {
        guard canSend else { return }
        let text = draft
        draft = ""
        Task { await session.send(text) }
    }

    private func steer() {
        guard canSend else { return }
        let text = draft
        draft = ""
        Task { await session.steer(text) }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AssistantMediaLoader.fileTypes
        panel.allowsMultipleSelection = true
        panel.message = "Choose pictures or videos of what you want built"
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await session.attach(urls) }
    }
}

private extension AssistantMention.Candidate {
    var isView: Bool {
        if case .view = target { return true }
        return false
    }
}

private struct CompactHintLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

/// The dashed selection chip in the composer: shows what is currently selected and pins it on click.
private struct SelectionChip: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isHovered ? "plus.circle" : "scope")
                    .font(AssistantStyle.rowIcon)
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(AssistantStyle.small)
            .foregroundStyle(isHovered ? AssistantStyle.text : AssistantStyle.dim)
            .padding(.horizontal, 8)
            .frame(height: AssistantStyle.chipHeight)
            .background(
                isHovered ? AssistantStyle.fill : .clear,
                in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                    .strokeBorder(
                        isHovered ? Color.accentColor.opacity(0.45) : AssistantStyle.line,
                        style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])
                    )
            }
            .frame(maxWidth: 175)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help("What is selected goes with your message. Click to keep it attached while you select something else (Command-L).")
    }
}

/// The circular Send, Queue, or Stop button in the composer with crisp tactile feedback.
private struct ComposerActionButton: View {
    let title: String
    let symbol: String
    let iconSize: CGFloat
    let isOn: Bool
    let fill: AnyShapeStyle
    let iconColor: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(isOn ? iconColor : AssistantStyle.faint)
                .frame(width: AssistantStyle.control, height: AssistantStyle.control)
                .background(isOn ? fill : AnyShapeStyle(AssistantStyle.raised), in: .circle)
                .brightness(isOn && isHovered ? 0.06 : 0)
                .scaleEffect(isOn && isHovered ? 1.04 : 1)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(title)
    }
}

/// A reference as a small labelled pill. A view or patch chip shows it in the graph when
/// clicked; a picture or video chip shows what will be sent.
struct AssistantChip: View {
    let chip: AssistantReference.Chip
    let store: DocumentStore
    /// Given in the composer, where a chip can be taken off again.
    var remove: (() -> Void)?

    @State private var showsPreview = false
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 3) {
            Button(action: open) {
                HStack(spacing: 5) {
                    if let data = chip.thumbnail, let image = AssistantImageCache.image(for: data) {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 15, height: 15)
                            .clipShape(.rect(cornerRadius: 3.5, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                    .strokeBorder(AssistantStyle.line, lineWidth: 0.5)
                            }
                    } else {
                        Image(systemName: chip.symbol)
                            .font(AssistantStyle.rowIcon)
                            .foregroundStyle(.tint)
                    }
                    Text(chip.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if case let .media(media) = chip.target, media.isVideo {
                        Text("\(media.frames.count) stills")
                            .font(AssistantStyle.micro)
                            .foregroundStyle(AssistantStyle.dim)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let remove {
                Button("Remove", systemImage: "xmark", action: remove)
                    .buttonStyle(AssistantIconButtonStyle(size: 16, iconSize: 8))
                    .padding(.trailing, -4)
            }
        }
        .font(AssistantStyle.small)
        .foregroundStyle(AssistantStyle.text)
        .padding(.horizontal, 8)
        .frame(height: AssistantStyle.chipHeight)
        .background(
            isHovered ? AssistantStyle.raised : AssistantStyle.fill,
            in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                .strokeBorder(isHovered ? AssistantStyle.line : AssistantStyle.subtleLine, lineWidth: 1)
        }
        .frame(maxWidth: 196)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(help)
        .popover(isPresented: $showsPreview, arrowEdge: .leading) {
            if case let .media(media) = chip.target { AssistantMediaPreview(media: media) }
        }
    }

    private var help: String {
        switch chip.target {
        case .view:
            store.viewMode == .agent ? "Inspect \(chip.title) on the Canvas" : "Show \(chip.title) in the patch graph"
        case .patch:
            store.viewMode == .agent ? "Inspect \(chip.title) in Patches" : "Show \(chip.title) in the patch graph"
        case let .media(media):
            media.duration.map { String(format: "%@: %.1f seconds, sent as %d stills", media.name, $0, media.frames.count) } ?? media.name
        }
    }

    private func open() {
        switch chip.target {
        case let .view(id):
            guard store.document.layer(id) != nil else { return }
            store.showOnCanvas([id], title: chip.title)
        case let .patch(id):
            guard store.document.graph.node(id) != nil else { return }
            store.revealInGraph(id)
        case .media:
            showsPreview = true
        }
    }
}

private struct ComposerSurfaceModifier: ViewModifier {
    let prominent: Bool
    let focused: Bool
    let dropTargeted: Bool
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        if prominent {
            content.assistantProminentComposerSurface(
                focused: focused, dropTargeted: dropTargeted, reduceTransparency: reduceTransparency
            )
        } else {
            content.assistantComposerSurface(focused: focused, dropTargeted: dropTargeted)
        }
    }
}

/// What a picture or video chip stands for: the picture, or the stills taken from the video.
struct AssistantMediaPreview: View {
    let media: AssistantMedia

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(media.name, systemImage: media.isVideo ? "film" : "photo")
                    .font(AssistantStyle.small.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let duration = media.duration {
                    Text(String(format: "%.1f s · %d stills", duration, media.frames.count))
                        .font(AssistantStyle.tiny.monospacedDigit())
                        .foregroundStyle(AssistantStyle.dim)
                }
            }
            if media.isVideo {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(Array(media.frames.enumerated()), id: \.offset) { _, frame in
                            VStack(spacing: 4) {
                                picture(frame.data).frame(height: 220)
                                Text(String(format: "%.1f s", frame.time))
                                    .font(AssistantStyle.tiny.monospacedDigit())
                                    .foregroundStyle(AssistantStyle.dim)
                            }
                        }
                    }
                }
                .frame(maxWidth: 520)
                Text("The agent sees these \(media.frames.count) stills, in order, with their times.")
                    .font(.caption)
                    .foregroundStyle(AssistantStyle.dim)
            } else if let frame = media.frames.first {
                picture(frame.data).frame(maxWidth: 420, maxHeight: 420)
            }
        }
        .padding(12)
    }

    @ViewBuilder private func picture(_ data: Data) -> some View {
        if let image = AssistantImageCache.image(for: data) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(.rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                        .strokeBorder(AssistantStyle.line, lineWidth: 1)
                }
        }
    }
}

/// Lays views out left to right, starting a new row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = arrange(subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, placed.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), frames)
    }
}

#if DEBUG
#Preview("Assistant Composer") {
    struct PreviewHost: View {
        @State private var draft = "Make the hero card springier"
        @FocusState private var typing: Bool
        let session: AssistantSession

        init() {
            _ = PreviewCatalog.installOfflineStubs()
            let store = DocumentStore()
            session = AssistantSession(store: store) { RehearsedTransport() }
        }

        var body: some View {
            AssistantComposer(
                session: session,
                draft: $draft,
                typing: $typing,
                isDropTarget: false,
                prominent: true
            )
            .padding(20)
            .frame(width: 540)
        }
    }
    return PreviewHost()
}
#endif
