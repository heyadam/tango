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
    /// Starts a fresh chat (used by the high-context warning banner and context window popover).
    var onNewChat: (() -> Void)? = nil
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

    /// The OpenRouter models chosen in Settings, followed here so the trigger pill knows
    /// whether the current model supports thinking levels.
    @AppStorage(AssistantSettings.openRouterModelsKey) private var openRouterModels = ""
    /// How much of the graph an agent's new patches may move (`PatchLayoutScope.preferred`),
    /// read from the same defaults so the checkmark follows a change made anywhere.
    @AppStorage(PatchLayoutScope.preferenceKey, store: PatchLayoutScope.defaults)
    private var layoutScope: PatchLayoutScope = .cabledViews
    @State private var highlighted = 0
    /// Shown the first time something that costs more is switched on.
    @State private var saysCost = false
    /// The draft for which the person closed the list of suggestions with Escape.
    @State private var dismissedFor: String?
    /// Whether the unified "+" Add Context & Modes popover is open.
    @State private var showsAddPopover = false
    /// Whether the unified Model, Thinking & Fast popover is open.
    @State private var showsModelPicker = false
    /// Whether the Context Window detail popover is open.
    @State private var showsContextPopover = false
    @Namespace private var mentionHighlightNamespace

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
        let showsContextWarning = session.contextUsage?.shouldWarn == true && !session.dismissedContextWarning
        VStack(alignment: .leading, spacing: AssistantStyle.lineSpacing) {
            if mentionQuery != nil {
                suggestions(candidates)
                    .transition(AssistantMotion.lift(reduceMotion: reduceMotion))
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
                .transition(AssistantMotion.lift(reduceMotion: reduceMotion))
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
                .transition(AssistantMotion.lift(reduceMotion: reduceMotion))
            }
            if let usage = session.contextUsage, showsContextWarning {
                contextWarningBanner(usage)
                    .transition(AssistantMotion.lift(reduceMotion: reduceMotion))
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
                    .onKeyPress(keys: [.return]) { _ in
                        pickHighlighted(candidates)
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
        .assistantAnimation(AssistantMotion.control, value: store.assistantReferences.map(\.id))
        .assistantAnimation(AssistantMotion.reveal, value: mentionQuery != nil)
        .assistantAnimation(AssistantMotion.reveal, value: session.composerNotice)
        .assistantAnimation(AssistantMotion.reveal, value: session.fastNotice)
        .assistantAnimation(AssistantMotion.reveal, value: showsContextWarning)
        .assistantAnimation(AssistantMotion.control, value: selectionTitle)
        .assistantAnimation(AssistantMotion.control, value: session.attaching > 0)
        .assistantAnimation(AssistantMotion.control, value: canSend)
        .assistantAnimation(AssistantMotion.control, value: session.isWorking)
        .assistantAnimation(AssistantMotion.control, value: session.agents)
        .assistantAnimation(AssistantMotion.control, value: session.fastWorkers)
        .assistantAnimation(AssistantMotion.control, value: session.variations)
        .assistantAnimation(AssistantMotion.control, value: store.isPickingViewerView)
        .assistantAnimation(AssistantMotion.control, value: session.waitingQuestion != nil)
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

    private var hasActiveModePills: Bool {
        store.isPickingViewerView || session.variations > 1 || session.agents
    }

    @ViewBuilder private var chips: some View {
        let held = store.assistantReferences.compactMap { $0.chip(in: store) }
        let chipTransition = AssistantMotion.pop(reduceMotion: reduceMotion, scale: 0.90)
        if !held.isEmpty || selectionTitle != nil || session.attaching > 0 || hasActiveModePills {
            FlowLayout(spacing: 5) {
                if store.isPickingViewerView {
                    ComposerModePill(
                        symbol: "scope",
                        title: "Click in Viewer…",
                        tint: .accentColor,
                        pulsesIcon: true,
                        help: "Click any view in the Viewer to reference it here, or press Escape to cancel"
                    ) {
                        store.isPickingViewerView = false
                    }
                    .transition(chipTransition)
                }
                if session.variations > 1 {
                    VariationsModePill(
                        count: session.variations,
                        onChoose: { chooseVariations($0) },
                        onClear: { session.variations = 0 }
                    )
                    .transition(chipTransition)
                } else if session.agents {
                    ComposerModePill(
                        symbol: "person.2",
                        title: session.fastWorkers ? "Multi-Agent · Fast" : "Multi-Agent",
                        tint: .accentColor,
                        help: "Multi-Agent is on: the assistant can delegate work to parallel subagents. Click × to turn off."
                    ) {
                        agentsBinding.wrappedValue = false
                    }
                    .transition(chipTransition)
                }
                if let title = selectionTitle {
                    SelectionChip(title: title) { store.addToAssistant() }
                        .transition(chipTransition)
                }
                ForEach(held) { chip in
                    AssistantChip(chip: chip, store: store) {
                        store.assistantReferences.removeAll { $0.id == chip.id }
                    }
                    .transition(chipTransition)
                }
                if session.attaching > 0 {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Attaching…").font(AssistantStyle.tiny).foregroundStyle(AssistantStyle.dim)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: AssistantStyle.chipHeight)
                    .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous))
                    .transition(chipTransition)
                }
            }
            .transition(AssistantMotion.pop(reduceMotion: reduceMotion, scale: 0.96))
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: prominent ? 5 : 3) {
            addMenu
            modelSelectorButton

            Spacer(minLength: 4)

            if !session.entries.isEmpty || session.contextUsage != nil {
                ContextWindowRing(
                    usage: session.contextUsage,
                    isPresented: $showsContextPopover,
                    canStartNewChat: !session.isEmpty,
                    onNewChat: startNewChat
                )
            }

            HStack(spacing: 5) {
                let actionTransition = AssistantMotion.pop(reduceMotion: reduceMotion, scale: 0.82)
                // Stop stays in reach while a follow-up is typed; Send queues it beside it.
                if session.isWorking {
                    ComposerActionButton(
                        title: "Stop", symbol: "stop.fill", iconSize: 9, isOn: true,
                        fill: AnyShapeStyle(AssistantStyle.text),
                        iconColor: Color(nsColor: .windowBackgroundColor),
                        action: { session.stop() }
                    )
                    .help(session.status == AssistantSession.stopping ? "Stop now, ending the conversation's line" : "Stop the answer in progress")
                    .transition(actionTransition)
                }
                if !session.isWorking || canSend {
                    ComposerActionButton(
                        title: sendTitle, symbol: "arrow.up", iconSize: 12,
                        isOn: canSend, fill: AnyShapeStyle(.tint), iconColor: .white, action: send
                    )
                    .disabled(!canSend)
                    .help(sendHelp)
                    .transition(actionTransition)
                }
            }
            .padding(.leading, 2)
        }
        // Align the leading "+" glyph visually with the text input above.
        .padding(.leading, -4)
    }

    /// Unified "+" button opening the Add Context & Modes popover with SF Symbol icons
    /// aligned cleanly to the left of every item.
    private var addMenu: some View {
        Button {
            showsAddPopover.toggle()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13.5, weight: .medium))
                .rotationEffect(.degrees(showsAddPopover && !reduceMotion ? 45 : 0))
                .foregroundStyle(showsAddPopover ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                .frame(width: AssistantStyle.control, height: AssistantStyle.control)
                .background(
                    showsAddPopover ? AssistantStyle.accentSoft : .clear,
                    in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                )
                .contentShape(.rect)
                .assistantAnimation(AssistantMotion.control, value: showsAddPopover)
        }
        .buttonStyle(AssistantSubtlePillButtonStyle(compact: true))
        .fixedSize()
        .accessibilityLabel("Add Context & Modes")
        .help("Add images, mention views or patches, explore variations, or change patch layout")
        .popover(isPresented: $showsAddPopover, arrowEdge: .top) {
            AssistantAddPopover(
                showsPickFromViewer: store.isViewerVisible,
                isPickingViewerView: store.isPickingViewerView,
                variations: session.variations,
                agents: agentsBinding,
                fastWorkers: $session.fastWorkers,
                layoutScope: $layoutScope,
                onAttachMedia: {
                    showsAddPopover = false
                    chooseFiles()
                },
                onMention: {
                    showsAddPopover = false
                    if !draft.isEmpty, draft.last?.isWhitespace == false { draft += " " }
                    draft += "@"
                    dismissedFor = nil
                    typing.wrappedValue = true
                },
                onTogglePickViewer: {
                    showsAddPopover = false
                    store.isPickingViewerView.toggle()
                },
                onChooseVariations: { chooseVariations($0) }
            )
        }
    }

    /// Unified Model, Thinking & Fast selector trigger pill. Uses `ViewThatFits` so narrow
    /// sidebars gracefully drop the thinking suffix before truncating the model name.
    private var modelSelectorButton: some View {
        let openRouterCatalog = AssistantSettings.catalog(in: openRouterModels)
        let thinks = AssistantSettings.thinks(session.model, openRouterModels: openRouterCatalog)
        let showsBolt = session.fast
        let boltUnavailable = session.fastNotice != nil

        return Button {
            showsModelPicker.toggle()
        } label: {
            AssistantMenuPill(active: showsModelPicker) {
                HStack(spacing: 4) {
                    if showsBolt {
                        Image(systemName: boltUnavailable ? "bolt.slash" : "bolt.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(boltUnavailable ? AnyShapeStyle(AssistantStyle.faint) : AnyShapeStyle(.orange))
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            .transition(AssistantMotion.pop(reduceMotion: reduceMotion, scale: 0.78))
                    }
                    ViewThatFits(in: .horizontal) {
                        if thinks {
                            HStack(spacing: 4) {
                                Text(modelTitle)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text("·")
                                    .foregroundStyle(AssistantStyle.faint)
                                Text(session.effort.shortTitle)
                                    .foregroundStyle(AssistantStyle.faint)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        Text(modelTitle)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(modelTitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(showsModelPicker && !reduceMotion ? 180 : 0))
                        .opacity(0.75)
                }
                .assistantAnimation(AssistantMotion.control, value: showsBolt)
                .assistantAnimation(AssistantMotion.control, value: boltUnavailable)
                .assistantAnimation(AssistantMotion.control, value: showsModelPicker)
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(-1)
        .help(modelSelectorHelp(thinks: thinks))
        // Anchor to a fixed-width leading rect so changing Thinking level (`High` ↔ `XHigh`)
        // or toggling Fast Mode (`⚡`) never shifts the open popover's X position.
        .background(alignment: .leading) {
            Color.clear
                .frame(width: 56, height: AssistantStyle.control)
                .allowsHitTesting(false)
                .popover(isPresented: $showsModelPicker, arrowEdge: .top) {
                    AssistantModelPopover(
                        session: session,
                        onSelectModel: { model in
                            if let changeModel { changeModel(model) } else { session.model = model }
                        },
                        fastBinding: boost(AssistantSettings.fastKey, get: { session.fast }) { session.fast = $0 },
                        openSettings: showAISettings,
                        dismiss: { showsModelPicker = false }
                    )
                }
        }
    }

    private func modelSelectorHelp(thinks: Bool) -> String {
        var parts = ["Model: \(modelTitle)"]
        if thinks { parts.append("Thinking: \(session.effort.title)") }
        if session.fast { parts.append("Fast Mode on") }
        return parts.joined(separator: " · ") + ". Click to switch model, thinking level, or Fast Mode."
    }

    /// Single source of truth for toggling Multi-Agent (persists `agentsKey`, shows the one-time
    /// cost alert when turning on, clears pending variations when turning off).
    private var agentsBinding: Binding<Bool> {
        boost(AssistantSettings.agentsKey, get: { session.agents }) { on in
            if !on { session.variations = 0 }
            if let changeAgents { changeAgents(on) } else { session.agents = on }
        }
    }

    /// Selecting a variation count automatically enables Multi-Agent so designers don't need
    /// to toggle two settings before requesting side-by-side variations. Set `variations` first
    /// so if `changeAgents` branches a new chat (`AssistantChats.setAgents`), the new chat
    /// inherits the requested variation count cleanly.
    private func chooseVariations(_ count: Int) {
        session.variations = count
        if count > 1, !session.agents {
            agentsBinding.wrappedValue = true
        }
    }

    private func startNewChat() {
        if let onNewChat { onNewChat() } else { session.newChat() }
    }

    private func contextWarningBanner(_ usage: AssistantSession.ContextUsage) -> some View {
        let isCritical = usage.severity == .critical
        let accent: Color = isCritical ? .red : .orange
        let percent = usage.percent ?? 85
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(AssistantStyle.rowIcon)
                .foregroundStyle(accent)
            Text("Context window is \(percent)% full — start a new chat to keep replies sharp.")
                .font(AssistantStyle.tiny)
                .foregroundStyle(AssistantStyle.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("New Chat") {
                startNewChat()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            Button("Dismiss", systemImage: "xmark") {
                session.dismissedContextWarning = true
            }
            .buttonStyle(AssistantIconButtonStyle(size: 18, iconSize: 9))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isCritical ? Color.red.opacity(0.11) : AssistantStyle.warningSoft,
            in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                .strokeBorder(accent.opacity(0.28), lineWidth: 1)
        }
    }

    /// While a question waits, what is sent answers it at once rather than waiting its turn.
    private var sendTitle: String {
        session.waitingQuestion != nil ? "Answer" : session.isWorking ? "Queue" : "Send"
    }

    private var sendHelp: String {
        if session.waitingQuestion != nil { return "Answer the question with this, and the answer goes on (Return)" }
        return session.isWorking ? "Queue this follow-up (Return). Click Send Now under it to send immediately." : "Send (Return)"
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

    /// Whether the menu offers a way to add a key in place of a provider's models: only for
    /// those that answer on a key, when they have none. On an account (Codex, Antigravity) its
    /// models are listed as usual, as are OpenCode Go's on its login.
    static func needsKey(_ provider: AssistantProvider, usesAccount: Bool, hasKey: Bool) -> Bool {
        guard [.openAI, .gemini, .openRouter, .openCode].contains(provider) else { return false }
        if provider.hasAccountSignIn, usesAccount { return false }
        return !hasKey
    }

    /// The model that answers, by name once Claude has said which one Default is.
    private var modelTitle: String {
        session.model == .standard ? (session.answeringModel ?? "Default") : session.model.title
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
                        .background {
                            if isOn {
                                RoundedRectangle(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                                    .fill(.tint)
                                    .matchedGeometryEffect(id: "mention-highlight", in: mentionHighlightNamespace)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .onHover { if $0 { highlighted = index } }
                }
            }
            .padding(4)
            .assistantAnimation(AssistantMotion.segment, value: highlighted)
            .assistantAnimation(AssistantMotion.reveal, value: candidates.map(\.id))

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

/// Liquid Glass popover opened from the composer's "+" button: Add Context actions with
/// leading SF Symbols, inline Variations / Multi-Agent controls, and Patch Layout options.
private struct AssistantAddPopover: View {
    let showsPickFromViewer: Bool
    let isPickingViewerView: Bool
    let variations: Int
    let agents: Binding<Bool>
    let fastWorkers: Binding<Bool>
    let layoutScope: Binding<PatchLayoutScope>
    let onAttachMedia: () -> Void
    let onMention: () -> Void
    let onTogglePickViewer: () -> Void
    let onChooseVariations: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Add Context
            VStack(alignment: .leading, spacing: 2) {
                sectionTitle("Add Context")
                actionRow(symbol: "photo.badge.plus", title: "Attach Picture or Video…", action: onAttachMedia)
                actionRow(symbol: "at", title: "Mention View or Patch", trailingHint: "@", action: onMention)
                if showsPickFromViewer {
                    actionRow(
                        symbol: "scope",
                        title: isPickingViewerView ? "Cancel Picking in Viewer" : "Pick View from Viewer",
                        active: isPickingViewerView,
                        action: onTogglePickViewer
                    )
                }
            }
            .padding(6)

            Divider().opacity(0.6)

            // Explore & Agents
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Explore & Agents")

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(variations > 1 ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                            .frame(width: 18)
                        Text("Variations")
                            .font(AssistantStyle.small)
                            .foregroundStyle(AssistantStyle.text)
                        Spacer(minLength: 4)
                        Text(variations > 1 ? "\(variations) side by side" : "Off")
                            .font(AssistantStyle.micro)
                            .foregroundStyle(AssistantStyle.faint)
                            .contentTransition(.numericText())
                    }

                    AssistantSegmentedStrip(
                        options: [0, 2, 3, 4, 6],
                        selection: variations,
                        title: { $0 == 0 ? "Off" : "\($0)" },
                        monospacedDigits: true,
                        help: { $0 == 0 ? "Turn off variations" : "Generate \($0) side-by-side variations" },
                        onSelect: onChooseVariations
                    )
                }
                .padding(.horizontal, 8)

                toggleRow(
                    symbol: "person.2",
                    title: "Multi-Agent",
                    subtitle: "Delegate work to parallel subagents",
                    isOn: agents
                )
                .padding(.horizontal, 8)

                if agents.wrappedValue {
                    toggleRow(
                        symbol: "hare",
                        title: "Fast Workers",
                        subtitle: "Lighter model for quicker drafts",
                        isOn: fastWorkers
                    )
                    .padding(.horizontal, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(6)
            .clipped()
            .assistantAnimation(AssistantMotion.reveal, value: agents.wrappedValue)
            .assistantAnimation(AssistantMotion.control, value: variations)

            Divider().opacity(0.6)

            // Patch Layout
            VStack(alignment: .leading, spacing: 2) {
                sectionTitle("Patch Layout")
                ForEach(PatchLayoutScope.menuOrder, id: \.self) { scope in
                    let selected = layoutScope.wrappedValue == scope
                    Button {
                        AssistantMotion.animate(AssistantMotion.control, reduceMotion: reduceMotion) {
                            layoutScope.wrappedValue = scope
                        }
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: symbol(for: scope))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                                .frame(width: 18, height: 17)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(scope.title)
                                    .font(AssistantStyle.small.weight(selected ? .medium : .regular))
                                    .foregroundStyle(AssistantStyle.text)
                                    .lineLimit(1)
                                Text(scope.detail)
                                    .font(AssistantStyle.micro)
                                    .foregroundStyle(AssistantStyle.faint)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 6)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.tint)
                                    .padding(.top, 3)
                                    .transition(AssistantMotion.pop(reduceMotion: reduceMotion, scale: 0.7))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .contentShape(.rect)
                    }
                    .buttonStyle(AssistantSubtlePillButtonStyle())
                }
            }
            .padding(6)
            .assistantAnimation(AssistantMotion.control, value: layoutScope.wrappedValue)
        }
        .frame(width: 292)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(AssistantStyle.micro.weight(.semibold))
            .foregroundStyle(AssistantStyle.faint)
            .textCase(.uppercase)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }

    private func actionRow(
        symbol: String,
        title: String,
        trailingHint: String? = nil,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                    .frame(width: 18)
                Text(title)
                    .font(AssistantStyle.small.weight(active ? .medium : .regular))
                    .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.text))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let trailingHint {
                    Text(trailingHint)
                        .font(AssistantStyle.micro.weight(.medium))
                        .foregroundStyle(AssistantStyle.faint)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                active ? AssistantStyle.accentSoft.opacity(0.7) : .clear,
                in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(AssistantSubtlePillButtonStyle())
    }

    private func toggleRow(symbol: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isOn.wrappedValue ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(AssistantStyle.small)
                    .foregroundStyle(AssistantStyle.text)
                Text(subtitle)
                    .font(AssistantStyle.micro)
                    .foregroundStyle(AssistantStyle.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }

    private func symbol(for scope: PatchLayoutScope) -> String {
        switch scope {
        case .cabledViews: "point.3.connected.trianglepath.dotted"
        case .wholeLevel: "rectangle.3.group"
        case .newPatches: "plus.square.on.square"
        }
    }
}

/// Dismissible active-mode pill in the composer's chip strip (Viewer pick, Multi-Agent).
private struct ComposerModePill: View {
    let symbol: String
    let title: String
    let tint: Color
    var pulsesIcon: Bool = false
    let help: String
    let onClear: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, isActive: pulsesIcon && !reduceMotion)
            Text(title)
                .font(AssistantStyle.tiny.weight(.medium))
                .foregroundStyle(tint)
                .lineLimit(1)
            Button("Clear", systemImage: "xmark", action: onClear)
                .buttonStyle(AssistantIconButtonStyle(size: 15, iconSize: 7.5))
                .padding(.trailing, -3)
        }
        .padding(.horizontal, 8)
        .frame(height: AssistantStyle.chipHeight)
        .background(
            tint.opacity(isHovered ? 0.17 : 0.12),
            in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                .strokeBorder(tint.opacity(isHovered ? 0.42 : 0.28), lineWidth: 1)
        }
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
        .help(help)
    }
}

/// Interactive pill for active Variations count: click to change 2/3/4/6, click × to clear.
private struct VariationsModePill: View {
    let count: Int
    let onChoose: (Int) -> Void
    let onClear: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 3) {
            Menu {
                ForEach([2, 3, 4, 6], id: \.self) { option in
                    Toggle("\(option) Variations", isOn: Binding(
                        get: { count == option },
                        set: { if $0 { onChoose(option) } }
                    ))
                }
                Divider()
                Button("Turn Off Variations", role: .destructive, action: onClear)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 10, weight: .semibold))
                    Text("\(count) Variations")
                        .font(AssistantStyle.tiny.weight(.medium))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .semibold))
                        .opacity(0.75)
                }
                .foregroundStyle(.tint)
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)

            Button("Clear Variations", systemImage: "xmark", action: onClear)
                .buttonStyle(AssistantIconButtonStyle(size: 15, iconSize: 7.5))
                .padding(.trailing, -3)
        }
        .padding(.horizontal, 8)
        .frame(height: AssistantStyle.chipHeight)
        .background(
            Color.accentColor.opacity(isHovered ? 0.17 : 0.12),
            in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(isHovered ? 0.44 : 0.3), lineWidth: 1)
        }
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
        .assistantAnimation(AssistantMotion.control, value: count)
        .help("Your next message will generate \(count) side-by-side variations. Click to change count or × to clear.")
    }
}

/// Circular stroke gauge displaying current context window fill, with a breakdown popover
/// and one-click Fresh Chat action.
private struct ContextWindowRing: View {
    let usage: AssistantSession.ContextUsage?
    @Binding var isPresented: Bool
    let canStartNewChat: Bool
    let onNewChat: () -> Void

    @State private var isHovered = false

    private var ringColor: Color {
        guard let usage else { return AssistantStyle.dim }
        switch usage.severity {
        case .normal: return AssistantStyle.dim
        case .caution: return .orange
        case .critical: return .red
        }
    }

    private var fillFraction: CGFloat {
        guard let usage else { return 0 }
        if let fraction = usage.fraction {
            return usage.used > 0 ? max(0.05, CGFloat(fraction)) : 0
        }
        return usage.used > 0 ? 0.2 : 0
    }

    private var tooltip: String {
        guard let usage else { return "Context window" }
        let prefix = usage.isEstimated ? "~" : ""
        let used = AssistantContextWindow.format(usage.used)
        if let limit = usage.limit, let percent = usage.percent {
            let cap = AssistantContextWindow.format(limit)
            let est = usage.isEstimated ? " (estimated)" : ""
            return "Context window: \(percent)% used (\(prefix)\(used) of \(cap) tokens\(est))"
        }
        return "Context window: \(prefix)\(used) tokens used"
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            ZStack {
                Circle()
                    .stroke(AssistantStyle.line, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: fillFraction)
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .assistantAnimation(AssistantMotion.gauge, value: fillFraction)
                    .assistantAnimation(AssistantMotion.control, value: ringColor)
            }
            .frame(width: 14, height: 14)
            .frame(width: AssistantStyle.control, height: AssistantStyle.control)
            .background(
                (isHovered || isPresented) ? AssistantStyle.raised : .clear,
                in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered || isPresented)
        .accessibilityLabel(tooltip)
        .help(tooltip)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            popoverContent
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Context Window")
                    .font(AssistantStyle.small.weight(.semibold))
                    .foregroundStyle(AssistantStyle.text)
                Spacer(minLength: 8)
                if let percent = usage?.percent {
                    Text("\(percent)%")
                        .font(AssistantStyle.small.weight(.semibold).monospacedDigit())
                        .foregroundStyle(usage?.severity == .normal ? AssistantStyle.text : ringColor)
                        .contentTransition(.numericText())
                } else if let used = usage?.used {
                    Text(AssistantContextWindow.format(used))
                        .font(AssistantStyle.small.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AssistantStyle.text)
                        .contentTransition(.numericText())
                }
            }

            if let usage {
                if let fraction = usage.fraction {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(AssistantStyle.line)
                            Capsule()
                                .fill(usage.severity == .normal ? AnyShapeStyle(.tint) : AnyShapeStyle(ringColor))
                                .frame(width: usage.used > 0 ? max(4, proxy.size.width * CGFloat(fraction)) : 0)
                                .assistantAnimation(AssistantMotion.gauge, value: fraction)
                        }
                    }
                    .frame(height: 5)
                }

                let prefix = usage.isEstimated ? "~" : ""
                let usedText = AssistantContextWindow.format(usage.used)
                Text(usage.limit.map { "\(prefix)\(usedText) / \(AssistantContextWindow.format($0)) tokens" } ?? "\(prefix)\(usedText) tokens")
                    .font(AssistantStyle.tiny.monospacedDigit())
                    .foregroundStyle(AssistantStyle.dim)

                if !usage.isEstimated, (usage.inputTokens != nil || usage.outputTokens != nil) {
                    VStack(spacing: 4) {
                        if let input = usage.inputTokens {
                            statRow("Input", value: AssistantContextWindow.format(input))
                        }
                        if let cached = usage.cachedTokens, cached > 0 {
                            statRow("Cached", value: AssistantContextWindow.format(cached))
                        }
                        if let output = usage.outputTokens {
                            statRow("Output", value: AssistantContextWindow.format(output))
                        }
                    }
                    .padding(8)
                    .background(AssistantStyle.fill, in: .rect(cornerRadius: 8, style: .continuous))
                } else if usage.isEstimated {
                    Text("Estimated from transcript length because this provider does not report token counts.")
                        .font(AssistantStyle.micro)
                        .foregroundStyle(AssistantStyle.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if usage.shouldWarn {
                    Text("Long chats slow down and lose earlier detail. Starting a fresh chat keeps your prototype intact.")
                        .font(AssistantStyle.micro)
                        .foregroundStyle(ringColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Waiting for token usage from this turn…")
                    .font(AssistantStyle.tiny)
                    .foregroundStyle(AssistantStyle.dim)
            }

            if canStartNewChat {
                Divider().opacity(0.6)
                Button {
                    isPresented = false
                    onNewChat()
                } label: {
                    Label("Start New Chat", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 244)
    }

    private func statRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(AssistantStyle.micro)
                .foregroundStyle(AssistantStyle.dim)
            Spacer()
            Text(value)
                .font(AssistantStyle.micro.monospacedDigit().weight(.medium))
                .foregroundStyle(AssistantStyle.text)
        }
    }
}

/// The dashed selection chip in the composer: shows what is currently selected and pins it on click.
private struct SelectionChip: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isHovered ? "plus.circle" : "scope")
                    .font(AssistantStyle.rowIcon)
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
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
        .buttonStyle(AssistantTactilePressStyle(pressedScale: 0.96))
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
        .help("What is selected goes with your message. Click to keep it attached while you select something else (Command-L).")
    }
}

/// The circular Send, Queue, or Stop button in the composer with spring press and hover feedback.
private struct ComposerActionButton: View {
    let title: String
    let symbol: String
    let iconSize: CGFloat
    let isOn: Bool
    let fill: AnyShapeStyle
    let iconColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .bold))
        }
        .buttonStyle(ComposerActionButtonStyle(
            isOn: isOn,
            fill: fill,
            iconColor: iconColor
        ))
        .accessibilityLabel(title)
    }
}

private struct ComposerActionButtonStyle: ButtonStyle {
    let isOn: Bool
    let fill: AnyShapeStyle
    let iconColor: Color

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isOn: isOn, fill: fill, iconColor: iconColor)
    }

    private struct Face: View {
        let configuration: Configuration
        let isOn: Bool
        let fill: AnyShapeStyle
        let iconColor: Color

        @State private var isHovered = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var scale: CGFloat {
            guard isOn, !reduceMotion else { return 1 }
            if configuration.isPressed { return 0.91 }
            if isHovered { return 1.04 }
            return 1
        }

        var body: some View {
            configuration.label
                .foregroundStyle(isOn ? iconColor : AssistantStyle.faint)
                .frame(width: AssistantStyle.control, height: AssistantStyle.control)
                .background(
                    isOn ? fill : AnyShapeStyle(AssistantStyle.raised),
                    in: .circle
                )
                .brightness(isOn && isHovered && !configuration.isPressed ? 0.06 : 0)
                .scaleEffect(scale)
                .contentShape(.circle)
                .onHover { isHovered = $0 }
                .assistantAnimation(AssistantMotion.hover, value: isHovered)
                .assistantAnimation(AssistantMotion.press, value: configuration.isPressed)
                .assistantAnimation(AssistantMotion.control, value: isOn)
        }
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
            .buttonStyle(AssistantTactilePressStyle(pressedScale: 0.96))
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
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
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
