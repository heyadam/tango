import AppKit
import PaperModel
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Chat History Sidebar

/// Native macOS sidebar list of conversations about the open document, hosted inside the
/// window's root `NavigationSplitView` while in Agent mode so the title bar and traffic lights
/// keep their native safe-area insets.
struct AgentChatSidebar: View {
    @Bindable var chats: AssistantChats
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List(selection: Binding<AssistantSession.ID?>(
            get: { chats.currentID },
            set: { if let id = $0 { chats.select(id) } }
        )) {
            Section("Conversations") {
                ForEach(chats.chats) { chat in
                    AgentChatSidebarRow(
                        chat: chat,
                        isCurrent: chat.id == chats.currentID,
                        hasUnseen: chats.hasUnseenAnswer(chat),
                        canDelete: chats.chats.count > 1 || !chat.isEmpty,
                        reduceMotion: reduceMotion
                    ) {
                        chats.delete(chat.id)
                    }
                    .tag(chat.id)
                    .contextMenu {
                        Button("Delete Chat", systemImage: "trash", role: .destructive) {
                            chats.delete(chat.id)
                        }
                        .disabled(chats.chats.count == 1 && chat.isEmpty)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct AgentChatSidebarRow: View {
    let chat: AssistantSession
    let isCurrent: Bool
    let hasUnseen: Bool
    let canDelete: Bool
    let reduceMotion: Bool
    let onDelete: () -> Void

    @State private var isHovered = false

    private var subtitle: String {
        if chat.isWorking { return chat.status.isEmpty ? "Working…" : chat.status }
        if hasUnseen { return "New answer" }
        return chat.started.formatted(.relative(presentation: .named))
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: chat.isWorking
                ? "ellipsis.bubble"
                : hasUnseen ? "bubble.left.fill" : "bubble.left")
                .font(.system(size: 12, weight: .medium))
                .symbolEffect(.variableColor.iterative, isActive: chat.isWorking && !reduceMotion)
                .foregroundStyle(
                    chat.isWorking || hasUnseen
                        ? AnyShapeStyle(.tint)
                        : AnyShapeStyle(.secondary)
                )
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title)
                    .font(.callout.weight(isCurrent ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(hasUnseen && !chat.isWorking ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isHovered, canDelete {
                Button("Delete Chat", systemImage: "trash", action: onDelete)
                    .buttonStyle(AssistantIconButtonStyle(size: 20, iconSize: 10))
                    .help("Delete this chat. The document keeps its changes.")
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 3)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Main Chat Surface

/// The centered conversation transcript (or welcoming empty state) and prominent composer.
struct AgentChatSurface: View {
    @Bindable var store: DocumentStore
    @Bindable var chats: AssistantChats

    private var session: AssistantSession { chats.current }
    @State private var isDropTarget = false
    @State private var pasteMonitor: Any?
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if session.entries.isEmpty {
                    let viewCount = max(store.document.screen.flattened.count - 1, 0)
                    let patchCount = store.document.graph.patches.count
                    AgentEmptyState(
                        viewCount: viewCount,
                        patchCount: patchCount,
                        showsViewer: store.isViewerVisible,
                        hasTools: ToolsPanelView.hasAnyControls(store)
                    ) { starter in
                        Task { await session.send(starter) }
                    }
                } else {
                    AgentTranscript(store: store, session: session)
                        .id(session.id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Prominent, centered composer docked cleanly at the bottom.
            VStack(alignment: .leading, spacing: AssistantStyle.lineSpacing) {
                if !session.queued.isEmpty {
                    VStack(spacing: 4) {
                        ForEach(session.queued) { message in
                            QueuedRow(message: message, session: session)
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                AssistantComposer(
                    session: session,
                    draft: Binding(get: { session.draft }, set: { session.draft = $0 }),
                    typing: $typing,
                    isDropTarget: isDropTarget,
                    changeModel: { chats.setModel($0) },
                    changeAgents: { chats.setAgents($0) },
                    prominent: true,
                    onEscape: {
                        if store.agentPane != nil {
                            store.dismissAgentPane()
                            return true
                        }
                        return false
                    }
                )
            }
            .frame(maxWidth: AssistantStyle.agentColumnMaxWidth)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: session.queued.map(\.id))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .foregroundStyle(AssistantStyle.text)
        .overlay {
            if isDropTarget {
                AssistantDropOverlay()
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isDropTarget)
        .dropDestination(for: URL.self) { urls, _ in
            Task { await session.attach(urls) }
            return true
        } isTargeted: { isDropTarget = $0 }
        .onAppear {
            typing = true
            watchForPastedPictures()
            ProcessTransport.prewarmSetup()
        }
        .onDisappear {
            if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
            pasteMonitor = nil
        }
        .onChange(of: store.assistantFocusRequest) { typing = true }
        .onChange(of: chats.currentID) { typing = true }
    }

    private func watchForPastedPictures() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard typing, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v"
            else { return event }
            let pasteboard = NSPasteboard.general
            let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
                .filter(AssistantMediaLoader.canLoad)
            if !files.isEmpty {
                Task { await session.attach(files) }
                return nil
            }
            if pasteboard.string(forType: .string) == nil, let image = NSImage(pasteboard: pasteboard) {
                session.attach(image)
                return nil
            }
            return event
        }
    }
}

// MARK: - Empty State

/// Spacious, centered welcome surface for Agent mode with context-aware starter prompts.
private struct AgentEmptyState: View {
    let viewCount: Int
    let patchCount: Int
    let showsViewer: Bool
    var hasTools = false
    let send: (String) -> Void

    private var hasContent: Bool { viewCount > 0 || patchCount > 0 }

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private struct Starter: Identifiable {
        let title: String
        let detail: String
        let prompt: String
        let symbol: String
        var id: String { prompt }
    }

    private static let blankStarters: [Starter] = [
        Starter(
            title: "Expandable Card",
            detail: "Tap to morph with spring motion",
            prompt: "Build a photo card that smoothly expands into a detail view with spring animation when tapped",
            symbol: "rectangle.expand.diagonal"
        ),
        Starter(
            title: "Draggable Sheet",
            detail: "Interactive detents & backdrop dim",
            prompt: "Build a bottom sheet I can drag up and down with spring snapping detents and background dimming",
            symbol: "rectangle.bottomhalf.inset.filled"
        ),
        Starter(
            title: "Settings Screen",
            detail: "iOS toggles, sections & live state",
            prompt: "Create a polished iOS settings screen with grouped rows, switches, and interactive toggles",
            symbol: "switch.2"
        ),
        Starter(
            title: "Interactive Music Player",
            detail: "Play state, scrubber & album art",
            prompt: "Build a mini music player that expands on tap with play/pause spring physics and a scrubbable progress bar",
            symbol: "music.note"
        ),
    ]

    private static let iterateStarters: [Starter] = [
        Starter(
            title: "Add Design Tools",
            detail: "Live sliders for motion & style",
            prompt: "Add tuning controls (Design Tool) for the key spring, spacing, and visual parameters",
            symbol: "slider.horizontal.3"
        ),
        Starter(
            title: "Polish Visual Craft",
            detail: "Refine spacing, type & springs",
            prompt: "Polish the spacing, typography, visual hierarchy, and spring feel of this prototype",
            symbol: "wand.and.stars"
        ),
        Starter(
            title: "Explore 3 Variations",
            detail: "Compare live side by side",
            prompt: "Explore 3 distinct visual and interaction variations of this prototype",
            symbol: "square.grid.2x2"
        ),
        Starter(
            title: "Add a Second Screen",
            detail: "Wire a transition & swipe back",
            prompt: "Add a detail screen and wire an interactive transition between the screens",
            symbol: "rectangle.on.rectangle"
        ),
    ]

    private var starters: [Starter] {
        guard hasContent else { return Self.blankStarters }
        var list = Self.iterateStarters
        if hasTools, !list.isEmpty {
            list[0] = Starter(
                title: "Refine Motion & Spring",
                detail: "Tune timing, curves & feel",
                prompt: "Refine the spring physics, easing curves, and interactive feel of this prototype",
                symbol: "waveform.path"
            )
        }
        return list
    }

    private var prototypeSummary: String {
        var parts: [String] = []
        if viewCount > 0 { parts.append("\(viewCount) \(viewCount == 1 ? "view" : "views")") }
        if patchCount > 0 { parts.append("\(patchCount) \(patchCount == 1 ? "patch" : "patches")") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 13) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(AssistantStyle.aiGradient.opacity(reduceTransparency ? 0.22 : 0.14))
                            .frame(width: 58, height: 58)
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(AssistantStyle.aiGradient.opacity(0.34), lineWidth: 1)
                            }
                        Image(systemName: "sparkles")
                            .font(.system(size: 25, weight: .medium))
                            .foregroundStyle(AssistantStyle.aiGradient)
                    }
                    .shadow(color: Color.accentColor.opacity(0.16), radius: 14, y: 4)

                    VStack(spacing: 7) {
                        Text(hasContent ? "What would you like to refine?" : "What would you like to build?")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(AssistantStyle.text)

                        if hasContent, !prototypeSummary.isEmpty {
                            HStack(spacing: 5) {
                                Image(systemName: "square.3.layers.3d")
                                    .font(.system(size: 10, weight: .medium))
                                Text(prototypeSummary)
                            }
                            .font(AssistantStyle.tiny.weight(.medium))
                            .foregroundStyle(AssistantStyle.dim)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(AssistantStyle.fill, in: .capsule)
                            .overlay {
                                Capsule().strokeBorder(AssistantStyle.subtleLine, lineWidth: 1)
                            }
                        }

                        Text("Describe an interface, interaction, or motion. Canvas and patches stay out of the way until you expand an edit.")
                            .font(AssistantStyle.small)
                            .foregroundStyle(AssistantStyle.dim)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 440)
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 240), spacing: 11)],
                    spacing: 11
                ) {
                    ForEach(starters) { starter in
                        AgentStarterCard(
                            title: starter.title,
                            detail: starter.detail,
                            symbol: starter.symbol
                        ) {
                            send(starter.prompt)
                        }
                    }
                }
                .frame(maxWidth: 600)

                HStack(spacing: 16) {
                    if showsViewer {
                        Label("⌘-Click Viewer to reference", systemImage: "scope")
                    }
                    Label("Mention view or patch", systemImage: "at")
                    Label("Drop images or video", systemImage: "photo")
                }
                .labelStyle(AgentHintLabelStyle())
                .font(AssistantStyle.tiny)
                .foregroundStyle(AssistantStyle.faint)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 36)
            .frame(maxWidth: AssistantStyle.agentColumnMaxWidth)
            .frame(maxWidth: .infinity, minHeight: 440)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.center)
    }
}

private struct AgentStarterCard: View {
    let title: String
    let detail: String
    let symbol: String
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                    .frame(width: 28, height: 28)
                    .background(
                        isHovered ? AssistantStyle.accentSoft : AssistantStyle.raised,
                        in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AssistantStyle.small.weight(.medium))
                        .foregroundStyle(AssistantStyle.text)
                    Text(detail)
                        .font(AssistantStyle.tiny)
                        .foregroundStyle(AssistantStyle.dim)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.faint))
                    .opacity(isHovered ? 1 : 0.45)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                isHovered ? AssistantStyle.cardFill : AssistantStyle.fill,
                in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                    .strokeBorder(isHovered ? AssistantStyle.bubbleBorder : AssistantStyle.subtleLine, lineWidth: 1)
            }
            .shadow(color: AssistantStyle.shadow.opacity(isHovered ? 0.55 : 0), radius: 6, y: 2)
            .scaleEffect(isHovered && !reduceMotion ? 1.008 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
    }
}

private struct AgentHintLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

// MARK: - Conversation Transcript

/// Centered, readable conversation transcript with tool-call chips and inline edit cards.
private struct AgentTranscript: View {
    let store: DocumentStore
    let session: AssistantSession

    @State private var isScrolledUp = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let bottomAnchor = "agent-transcript-bottom"

    private static func isThinking(_ blocks: [AssistantBlock]) -> Bool {
        guard case let .entry(entry)? = blocks.last else { return false }
        return entry.kind == .thought && entry.seconds == nil
    }

    var body: some View {
        let blocks = AssistantBlock.blocks(of: session.entries)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                        let isLastBlock = index == blocks.count - 1
                        switch block {
                        case let .entry(entry):
                            AgentEntryRow(
                                entry: entry,
                                store: store,
                                session: session,
                                isStreaming: isLastBlock && session.isWorking
                                    && (entry.kind == .assistant || entry.kind == .thought && entry.seconds == nil)
                            )
                        case let .steps(_, entries):
                            AgentToolChipRow(
                                entries: entries,
                                store: store,
                                isActive: isLastBlock && session.isWorking
                            )
                        }
                    }

                    if session.isWorking, !Self.isThinking(blocks) {
                        HStack(spacing: 10) {
                            AssistantWorkingRow(status: session.status)
                            Spacer(minLength: 8)
                            if session.isBuilding {
                                Button {
                                    store.summonAgentPane(AgentPane(
                                        surface: .canvas,
                                        title: "Live Build",
                                        layerIDs: store.selectedLayers,
                                        nodeIDs: store.selectedNodes,
                                        level: store.openView
                                    ))
                                } label: {
                                    Label("Inspect Live", systemImage: "rectangle.dashed")
                                        .font(AssistantStyle.tiny.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("Open the Canvas beside the chat to watch edits land live")
                            }
                        }
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchor)
                }
                .frame(maxWidth: AssistantStyle.agentColumnMaxWidth, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
            }
            // A conversation opens at its latest message; one shorter than the view sits at the
            // top. New messages and streaming tokens are followed while at the bottom.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .alignment)
            .onChange(of: session.entries.count) {
                guard !isScrolledUp else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                }
            }
            .onChange(of: session.entries.last?.text.count ?? 0) {
                guard !isScrolledUp, session.isWorking else { return }
                proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let distanceFromBottom = geometry.contentSize.height - (geometry.contentOffset.y + geometry.containerSize.height)
                return distanceFromBottom > 72
            } action: { _, scrolledUp in
                if isScrolledUp != scrolledUp {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { isScrolledUp = scrolledUp }
                }
            }
            .overlay(alignment: .bottom) {
                if isScrolledUp {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AssistantStyle.text)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .assistantGlassSurface(in: .circle, reduceTransparency: reduceTransparency)
                    .shadow(color: AssistantStyle.shadow, radius: 8, y: 3)
                    .padding(.bottom, 10)
                    .accessibilityLabel("Scroll to Bottom")
                    .help("Jump to the latest message")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
        }
    }
}

private struct AgentEntryRow: View {
    let entry: AssistantSession.Entry
    let store: DocumentStore
    let session: AssistantSession
    var isStreaming = false

    var body: some View {
        switch entry.kind {
        case .user:
            AgentUserMessage(entry: entry, store: store)
        case .assistant:
            AssistantResponseView(entry: entry, isStreaming: isStreaming)
        case .thought:
            AssistantThought(entry: entry, isLive: isStreaming)
        case .action, .problem:
            AgentToolChipRow(entries: [entry], store: store, isActive: false)
        case .changes:
            AgentEditSummaryCard(entry: entry, store: store, session: session)
        case .agents:
            if let team = entry.team { AgentTeamView(team: team) }
        case .notice:
            HStack(alignment: .top, spacing: AssistantStyle.iconGap) {
                Image(systemName: "info.circle.fill")
                    .font(AssistantStyle.rowIcon)
                    .foregroundStyle(AssistantStyle.dim)
                    .frame(width: AssistantStyle.iconColumn, height: 17)
                Text(entry.text)
                    .font(AssistantStyle.small)
                    .foregroundStyle(AssistantStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                    .strokeBorder(AssistantStyle.subtleLine, lineWidth: 1)
            }
        case .signIn:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: AssistantStyle.iconGap) {
                    Image(systemName: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.orange)
                    Text(entry.text)
                        .font(AssistantStyle.small)
                        .foregroundStyle(AssistantStyle.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Sign In to Claude…") { session.signIn() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AssistantStyle.warningSoft, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.25), lineWidth: 1)
            }
        }
    }
}

/// Right-aligned, snug user message bubble for wide chat-first reading hierarchy.
private struct AgentUserMessage: View {
    let entry: AssistantSession.Entry
    let store: DocumentStore
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: 72)
            VStack(alignment: .leading, spacing: AssistantStyle.iconGap) {
                if !entry.chips.isEmpty {
                    FlowLayout(spacing: 5) {
                        ForEach(entry.chips) { chip in
                            AssistantChip(chip: chip, store: store)
                        }
                    }
                }
                Text(entry.text)
                    .font(AssistantStyle.body)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                AssistantStyle.bubbleFill,
                in: .rect(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(AssistantStyle.bubbleBorder, lineWidth: 1)
            }
            .shadow(color: AssistantStyle.shadow.opacity(0.45), radius: 3, y: 1)
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    AssistantCopyButton(text: entry.text, iconSize: 10)
                        .padding(6)
                        .transition(.opacity)
                }
            }
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        }
    }
}

// MARK: - Tool-Call Chips

/// Compact interactive chips summarizing the agent's tool calls (reads, edits, prototype looks,
/// interactions, and issues).
private struct AgentToolChipRow: View {
    let entries: [AssistantSession.Entry]
    let store: DocumentStore
    let isActive: Bool

    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(entries) { entry in
                AgentToolChip(entry: entry, store: store)
            }
        }
    }
}

private struct AgentToolChip: View {
    let entry: AssistantSession.Entry
    let store: DocumentStore

    @State private var isHovered = false
    @State private var showsPopover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isProblem: Bool { entry.kind == .problem }
    private var isEditSummonable: Bool { entry.editSummary != nil && entry.editSummary?.isEmpty == false }
    private var hasPicture: Bool { entry.picture != nil }
    private var isActivePane: Bool { store.agentPane?.sourceEntryID == entry.id }
    private var isInteractive: Bool { isEditSummonable || hasPicture || isProblem }

    var body: some View {
        Button(action: handleTap) {
            HStack(spacing: 6) {
                Image(systemName: isProblem ? "exclamationmark.triangle.fill" : entry.symbol)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(
                        isProblem
                            ? AnyShapeStyle(.orange)
                            : isActivePane ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim)
                    )

                Text(entry.text)
                    .font(AssistantStyle.tiny.weight(.medium))
                    .foregroundStyle(
                        isProblem
                            ? AnyShapeStyle(.orange)
                            : isActivePane ? AnyShapeStyle(AssistantStyle.text) : AnyShapeStyle(AssistantStyle.dim)
                    )
                    .lineLimit(1)

                if let data = entry.picture, let image = AssistantImageCache.image(for: data) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 14, height: 14)
                        .clipShape(.rect(cornerRadius: 3, style: .continuous))
                } else if isEditSummonable {
                    Image(systemName: isActivePane ? "sidebar.trailing" : "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(isActivePane ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.faint))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isProblem
                    ? AssistantStyle.warningSoft
                    : isActivePane
                        ? AssistantStyle.accentSoft
                        : isHovered && isInteractive ? AssistantStyle.raised : AssistantStyle.fill,
                in: .capsule
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        isProblem
                            ? Color.orange.opacity(0.28)
                            : isActivePane
                                ? Color.accentColor.opacity(0.45)
                                : AssistantStyle.subtleLine,
                        lineWidth: 1
                    )
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(!isInteractive)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .help(helpText)
        .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
            if let data = entry.picture, let image = AssistantImageCache.image(for: data) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Prototype Snapshot", systemImage: "eye")
                            .font(AssistantStyle.small.weight(.medium))
                        Spacer(minLength: 12)
                        Text(entry.text)
                            .font(AssistantStyle.tiny)
                            .foregroundStyle(AssistantStyle.dim)
                    }
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 460)
                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(AssistantStyle.line, lineWidth: 1)
                        }
                    // A step that edited and took a picture of the result: what it changed
                    // can still be opened, as on a chip without a picture.
                    if let summary = entry.editSummary, !summary.isEmpty {
                        Button("Inspect in \(summary.preferredSurface.title)", systemImage: "arrow.up.right") {
                            showsPopover = false
                            store.summonAgentPane(for: summary, surface: summary.preferredSurface, entryID: entry.id)
                        }
                        .controlSize(.small)
                    }
                }
                .padding(12)
            } else if isProblem {
                Text(entry.text)
                    .font(AssistantStyle.small)
                    .foregroundStyle(AssistantStyle.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: 320, alignment: .leading)
                    .padding(12)
            }
        }
    }

    private var helpText: String {
        if isProblem { return "Click to read the full issue" }
        if hasPicture {
            return isEditSummonable
                ? "Click to inspect what the agent saw and what it changed"
                : "Click to inspect what the agent saw"
        }
        if let summary = entry.editSummary, !summary.isEmpty {
            return "Click to inspect in \(summary.preferredSurface.title)"
        }
        return entry.text
    }

    private func handleTap() {
        if hasPicture || isProblem {
            showsPopover = true
            return
        }
        if let summary = entry.editSummary, !summary.isEmpty {
            store.summonAgentPane(for: summary, surface: summary.preferredSurface, entryID: entry.id)
        }
    }
}

// MARK: - Inline Edit Summary Card

/// Rich inline card summarizing what an agent turn changed in the document, with one-click
/// expansion into the real Canvas or Patch Editor scoped to what changed, plus Undo/Redo.
struct AgentEditSummaryCard: View {
    let entry: AssistantSession.Entry
    let store: DocumentStore
    let session: AssistantSession

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var summary: AssistantSession.EditSummary? { entry.changes?.summary }
    private var isCanvasActive: Bool {
        store.agentPane?.sourceEntryID == entry.id && store.agentPane?.surface == .canvas
    }
    private var isPatchesActive: Bool {
        store.agentPane?.sourceEntryID == entry.id && store.agentPane?.surface == .patches
    }
    private var isAnyActive: Bool { store.agentPane?.sourceEntryID == entry.id }

    var body: some View {
        let undone = session.canRedo(entry)
        let canUndo = !undone && session.canUndo(entry)
        let headline = undone ? "Changes undone" : (summary?.headline ?? entry.text)
        let metrics = undone ? nil : summary?.detailMetrics
        let highlights = undone ? [] : (summary?.highlights ?? [])

        VStack(alignment: .leading, spacing: 0) {
            // Tier 1: Status badge, headline, metrics/timing, and trailing Undo/Redo.
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: undone ? "arrow.uturn.backward" : "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(undone ? AnyShapeStyle(AssistantStyle.dim) : AnyShapeStyle(.green))
                    .frame(width: 26, height: 26)
                    .background(
                        undone ? AssistantStyle.raised : AssistantStyle.successSoft,
                        in: .circle
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(AssistantStyle.small.weight(.semibold))
                        .foregroundStyle(undone ? AssistantStyle.dim : AssistantStyle.text)
                    HStack(spacing: 6) {
                        if let metrics, !metrics.isEmpty {
                            Text(metrics)
                                .font(AssistantStyle.tiny)
                                .foregroundStyle(AssistantStyle.dim)
                        }
                        if let timing = entry.timing {
                            if let metrics, !metrics.isEmpty {
                                Text("·")
                                    .font(AssistantStyle.tiny)
                                    .foregroundStyle(AssistantStyle.faint)
                            }
                            Text(timing)
                                .font(AssistantStyle.micro)
                                .foregroundStyle(AssistantStyle.faint)
                                .lineLimit(1)
                                .help("Where the time of this answer went")
                        }
                    }
                }

                Spacer(minLength: 8)

                if undone {
                    Button("Redo", systemImage: "arrow.uturn.forward") { session.redoChanges(entry) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Put back what this answer changed")
                } else if canUndo {
                    Button("Undo", systemImage: "arrow.uturn.backward") { session.undoChanges(entry) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Take back everything this answer changed")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, highlights.isEmpty ? 12 : 10)

            // Tier 2: Compact, soft-tinted clickable entity tags for touched views & patches.
            if !highlights.isEmpty {
                FlowLayout(spacing: 5) {
                    ForEach(highlights) { item in
                        AgentEntityPill(item: item) {
                            summonItem(item)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }

            // Tier 3: Dedicated footer bar for expanding into the real Canvas or Patch Editor.
            if !undone, let summary {
                Rectangle()
                    .fill(AssistantStyle.subtleLine)
                    .frame(height: 1)

                HStack(spacing: 8) {
                    SurfaceToggleButton(
                        title: "Canvas",
                        symbol: "rectangle.dashed",
                        isActive: isCanvasActive
                    ) {
                        store.summonAgentPane(for: summary, surface: .canvas, entryID: entry.id)
                    }
                    .help(isCanvasActive ? "Close the Canvas pane" : "Inspect what changed on the real Canvas")

                    SurfaceToggleButton(
                        title: "Patches",
                        symbol: "point.3.connected.trianglepath.dotted",
                        isActive: isPatchesActive
                    ) {
                        store.summonAgentPane(for: summary, surface: .patches, entryID: entry.id)
                    }
                    .help(isPatchesActive ? "Close the Patch Editor pane" : "Inspect what changed in the real Patch Editor")

                    Spacer(minLength: 4)

                    HStack(spacing: 4) {
                        Image(systemName: "sidebar.trailing")
                            .font(.system(size: 10, weight: .medium))
                        Text(isAnyActive ? "Inspecting" : "Open beside chat")
                            .font(AssistantStyle.micro)
                    }
                    .foregroundStyle(isAnyActive ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.faint))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(AssistantStyle.fill.opacity(0.55))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AssistantStyle.cardFill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
        .clipShape(.rect(cornerRadius: AssistantStyle.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                .strokeBorder(
                    isAnyActive
                        ? Color.accentColor.opacity(0.42)
                        : isHovered ? AssistantStyle.bubbleBorder : AssistantStyle.line,
                    lineWidth: 1
                )
        }
        .shadow(color: AssistantStyle.shadow.opacity(isAnyActive ? 0.5 : 0.25), radius: isAnyActive ? 8 : 3, y: 2)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
    }

    private func summonItem(_ item: AssistantSession.EditSummary.Item) {
        switch item.kind {
        case let .view(id):
            store.summonAgentPane(AgentPane(
                surface: .canvas, title: item.name, sourceEntryID: entry.id, layerIDs: [id],
                scopePath: summary?.scopePath
            ))
        case let .patch(id):
            store.summonAgentPane(AgentPane(
                surface: .patches, title: item.name, sourceEntryID: entry.id, nodeIDs: [id],
                scopePath: summary?.scopePath
            ))
        }
    }
}

private struct AgentEntityPill: View {
    let item: AssistantSession.EditSummary.Item
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: item.symbol)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(item.isView ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                Text(item.name)
                    .font(AssistantStyle.tiny.weight(.medium))
                    .foregroundStyle(isHovered ? AssistantStyle.text : AssistantStyle.dim)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                isHovered ? AssistantStyle.raised : AssistantStyle.fill,
                in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        .help(item.isView ? "Inspect \(item.name) on the Canvas" : "Inspect \(item.name) in Patches")
    }
}

private extension AssistantSession.EditSummary.Item {
    var isView: Bool {
        if case .view = kind { return true }
        return false
    }
}

private struct SurfaceToggleButton: View {
    let title: String
    let symbol: String
    let isActive: Bool
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(AssistantStyle.tiny.weight(.medium))
            }
            .foregroundStyle(isActive ? AnyShapeStyle(.white) : AnyShapeStyle(AssistantStyle.text))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isActive
                    ? AnyShapeStyle(.tint)
                    : isHovered ? AnyShapeStyle(AssistantStyle.raised) : AnyShapeStyle(AssistantStyle.popoverFill),
                in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                    .strokeBorder(isActive ? Color.clear : AssistantStyle.line, lineWidth: 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Summoned Workspace Pane (Middle Split: Canvas | Patches)

/// Real Canvas or Patch Editor summoned beside the chat in Agent mode.
/// Sits in the middle split between the conversation and the trailing right sidebar,
/// with a floating Liquid Glass control bar (adapting cleanly to Reduce Transparency).
struct AgentWorkspacePane: View {
    @Bindable var store: DocumentStore
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var surface: AgentSurface { store.agentPane?.surface ?? .canvas }
    private var title: String { store.agentPane?.title ?? store.document.screen.name }

    var body: some View {
        VStack(spacing: 0) {
            switch surface {
            case .canvas:
                CanvasPane(
                    store: store, focusRequest: store.canvasFocusRequest,
                    focusIsLatest: store.canvasFocusIsLatest
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .patches:
                VSplitView {
                    PatchPane(
                        store: store,
                        focusRequest: store.patchFocusRequest,
                        focusNodes: store.patchFocusNodes,
                        focusIsLatest: store.patchFocusIsLatest
                    )
                    .frame(minHeight: 200, maxHeight: .infinity)

                    if let id = store.editingShader, store.document.layer(id)?.shader != nil {
                        ShaderEditorPane(store: store, layerID: id)
                            .frame(minHeight: 160, idealHeight: 280, maxHeight: .infinity)
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            headerBar
                .padding(.horizontal, 12)
                .padding(.top, 10)
        }
        .onKeyPress(.escape) {
            store.dismissAgentPane()
            return .handled
        }
    }

    private var headerBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Picker("Surface", selection: Binding(
                    get: { surface },
                    set: { store.setAgentPaneSurface($0) }
                )) {
                    ForEach(AgentSurface.allCases) { item in
                        Label(item.title, systemImage: item.symbol).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .labelsHidden()
                .fixedSize()
                .help("Switch between Canvas and Patches")

                if store.openView != nil {
                    Button {
                        store.closeView()
                    } label: {
                        Label("Step Out", systemImage: "chevron.backward")
                            .font(AssistantStyle.tiny.weight(.medium))
                            .foregroundStyle(AssistantStyle.text)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                    }
                    .buttonStyle(.plain)
                    .assistantGlassSurface(in: .capsule, reduceTransparency: reduceTransparency)
                    .help("Step out to the containing view (Command-Up)")
                }

                Text(title)
                    .font(AssistantStyle.tiny.weight(.medium))
                    .foregroundStyle(AssistantStyle.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .assistantGlassSurface(in: .capsule, reduceTransparency: reduceTransparency)

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    PaneHeaderIconButton(
                        label: "Fit",
                        symbol: "arrow.up.left.and.arrow.down.right",
                        reduceTransparency: reduceTransparency
                    ) {
                        if surface == .canvas { store.requestFitCanvas() } else { store.requestFitPatches() }
                    }
                    .help("Fit everything in view")

                    PaneHeaderIconButton(
                        label: "Open in IDE",
                        symbol: "arrow.up.right.square",
                        reduceTransparency: reduceTransparency
                    ) {
                        store.setViewMode(.design)
                    }
                    .help("Switch to the IDE with this selection (Option-Command-1)")

                    PaneHeaderIconButton(
                        label: "Close Pane",
                        symbol: "xmark",
                        weight: .semibold,
                        reduceTransparency: reduceTransparency
                    ) {
                        store.dismissAgentPane()
                    }
                    .help("Dismiss this pane (Escape)")
                }
            }
        }
    }
}

// MARK: - Agent Mode Right Sidebar (.inspector)

/// Native trailing sidebar in Agent mode with a segmented controller for the docked Viewer
/// (with generated Design Tools below it), Inspector, and Views outline.
struct AgentRightSidebar: View {
    @Bindable var store: DocumentStore
    let session: ViewerSession
    let extensions: ExtensionStore
    let viewerSymbol: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Right Sidebar", selection: $store.agentSidebarTab) {
                    Label("Viewer", systemImage: viewerSymbol).tag(AgentSidebarTab.viewer)
                    Label("Inspector", systemImage: AgentSidebarTab.inspector.symbol).tag(AgentSidebarTab.inspector)
                    Label("Views", systemImage: AgentSidebarTab.views.symbol).tag(AgentSidebarTab.views)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .labelsHidden()
                .fixedSize()
                .help("Switch between Viewer, Inspector, and Views")

                Spacer(minLength: 4)

                switch store.agentSidebarTab {
                case .viewer:
                    if store.showsViewer, store.agentViewerPlacement == .docked {
                        DockedViewerControls(store: store, session: session)
                    }
                case .inspector:
                    EmptyView()
                case .views:
                    DockedControlButton(
                        label: "Group Selected Views",
                        symbol: "folder.badge.plus",
                        isDisabled: store.selectedLayers.subtracting([store.document.screen.id]).isEmpty || store.selectionHasScreen
                    ) {
                        store.groupSelectedLayers()
                    }
                    .help("Put the selected views in a new view (Command-G)")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Color(nsColor: .windowBackgroundColor))

            Rectangle()
                .fill(AssistantStyle.subtleLine)
                .frame(height: 1)

            ZStack {
                switch store.agentSidebarTab {
                case .viewer:
                    if store.showsViewer, store.agentViewerPlacement == .docked {
                        DockedViewerHost(store: store, session: session, extensions: extensions)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        viewerPlaceholder
                    }
                case .inspector:
                    InspectorView(store: store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .views:
                    LayerSidebar(store: store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var viewerPlaceholder: some View {
        let isFloating = store.showsViewer && store.agentViewerPlacement == .floating
        return VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AssistantStyle.fill)
                    .frame(width: 48, height: 48)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(AssistantStyle.subtleLine, lineWidth: 1)
                    }
                Image(systemName: isFloating ? "macwindow" : viewerSymbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(AssistantStyle.dim)
            }
            VStack(spacing: 4) {
                Text(isFloating ? "Viewer is floating" : "Viewer is hidden")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(AssistantStyle.text)
                Text(isFloating
                    ? "Attach it back here to keep your prototype right beside the conversation."
                    : "Show the live prototype right here beside the conversation.")
                    .font(AssistantStyle.tiny)
                    .foregroundStyle(AssistantStyle.dim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 220)
            }
            if isFloating {
                Button {
                    store.setViewerPlacement(.docked)
                } label: {
                    Label("Attach to Sidebar", systemImage: "sidebar.trailing")
                        .font(AssistantStyle.tiny.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isRecording)
            } else {
                Button {
                    store.setViewerPlacement(.docked)
                } label: {
                    Label("Show Viewer", systemImage: viewerSymbol)
                        .font(AssistantStyle.tiny.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PaneHeaderIconButton: View {
    let label: String
    let symbol: String
    var weight: Font.Weight = .medium
    let reduceTransparency: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        if reduceTransparency {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: weight))
                    .foregroundStyle(isHovered ? AssistantStyle.text : AssistantStyle.dim)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .assistantGlassSurface(in: .circle, reduceTransparency: true)
            .onHover { isHovered = $0 }
            .accessibilityLabel(label)
        } else {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: weight))
                    .foregroundStyle(AssistantStyle.text)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .overlay {
                Circle().strokeBorder(AssistantStyle.subtleLine, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(label)
        }
    }
}
