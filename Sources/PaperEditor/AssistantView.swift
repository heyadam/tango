import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// The chats with the assistant, in the leading sidebar: the one shown, and above it a
/// glass header once a chat has begun.
struct AssistantView: View {
    @Bindable var chats: AssistantChats
    private var session: AssistantSession { chats.current }
    @State private var isDropTarget = false
    @State private var pasteMonitor: Any?
    @State private var home = WindowFinder.Found()
    @State private var suppressFocusOnChatSwitch = false
    @FocusState private var typing: Bool
    @ObserveInjection private var inject

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if session.entries.isEmpty && session.queued.isEmpty {
                    AssistantEmptyState(hasContent: !session.store.document.screen.children.isEmpty) { starter in
                        Task { await session.send(starter) }
                    }
                } else {
                    AssistantTranscript(session: session)
                        // Each chat keeps its own scroll position, starting at its end.
                        .id(session.id)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if chats.chats.count > 1 || !chats.current.isEmpty {
                    AssistantChatHeader(chats: chats)
                }
            }

            AssistantComposer(
                session: session, draft: Binding(get: { session.draft }, set: { session.draft = $0 }),
                typing: $typing, isDropTarget: isDropTarget,
                changeModel: {
                    let previous = chats.currentID
                    chats.setModel($0)
                    if chats.currentID != previous { suppressFocusOnChatSwitch = true }
                },
                changeAgents: {
                    let previous = chats.currentID
                    chats.setAgents($0)
                    if chats.currentID != previous { suppressFocusOnChatSwitch = true }
                }, onNewChat: { chats.newChat() }
            )
            .padding(.horizontal, AssistantStyle.margin)
            .padding(.bottom, AssistantStyle.margin)
            .padding(.top, 6)
        }
        .foregroundStyle(AssistantStyle.text)
        .background(WindowFinder(found: home))
        .overlay {
            if isDropTarget {
                AssistantDropOverlay()
                    .transition(.opacity)
            }
        }
        .assistantAnimation(AssistantMotion.hover, value: isDropTarget)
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
        .onChange(of: session.store.assistantFocusRequest) { typing = true }
        .onChange(of: chats.currentID) {
            if suppressFocusOnChatSwitch {
                suppressFocusOnChatSwitch = false
            } else {
                typing = true
            }
        }
        .enableInjection()
    }

    /// Command-V with a picture on the clipboard attaches it while the prompt has focus; a
    /// text field would ignore it. Elsewhere the paste goes on to what has focus (the patch
    /// graph makes an image view of it). Only in this window: another window's prompt keeps
    /// its focus while it is behind.
    private func watchForPastedPictures() {
        guard pasteMonitor == nil else { return }
        let home = self.home
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard typing, let window = home.window, event.window === window, AssistantPaste.isPasteKey(event)
            else { return event }
            return AssistantPaste.attach(from: .general, to: session) ? nil : event
        }
    }
}

/// Pictures and videos pasted into a chat.
enum AssistantPaste {
    static func isPasteKey(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command && event.charactersIgnoringModifiers == "v"
    }

    /// Attaches the picture and video files on the pasteboard, else the picture it holds
    /// when it holds no text (text pastes into the prompt as text). Whether it took any.
    @discardableResult
    static func attach(from pasteboard: NSPasteboard, to session: AssistantSession) -> Bool {
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter(AssistantMediaLoader.canLoad)
        if !files.isEmpty {
            Task { await session.attach(files) }
            return true
        }
        if pasteboard.string(forType: .string) == nil, let image = NSImage(pasteboard: pasteboard) {
            session.attach(image)
            return true
        }
        return false
    }
}

/// Welcoming empty state with a subtle AI emblem and interactive starter cards.
private struct AssistantEmptyState: View {
    var hasContent = false
    let send: (String) -> Void

    private static let blankStarters: [(prompt: String, symbol: String)] = [
        ("A card that expands when tapped", "rectangle.expand.diagonal"),
        ("A settings screen with toggles", "switch.2"),
        ("A bottom sheet I can drag", "rectangle.bottomhalf.inset.filled"),
    ]

    private static let iterateStarters: [(prompt: String, symbol: String)] = [
        ("Add tuning controls (Design Tool)", "slider.horizontal.3"),
        ("Polish spacing, typography, and motion", "wand.and.stars"),
        ("Explore 3 visual variations", "square.grid.2x2"),
    ]

    private var starters: [(prompt: String, symbol: String)] {
        hasContent ? Self.iterateStarters : Self.blankStarters
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(AssistantStyle.aiGradient.opacity(0.14))
                            .frame(width: 46, height: 46)
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(AssistantStyle.aiGradient.opacity(0.32), lineWidth: 1)
                            }
                        Image(systemName: "sparkles")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(AssistantStyle.aiGradient)
                    }
                    .shadow(color: Color.accentColor.opacity(0.16), radius: 10, y: 3)

                    VStack(spacing: 5) {
                        Text("Agent")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(AssistantStyle.text)
                        Text("Describe an interface, interaction, or motion to build in your prototype.")
                            .font(AssistantStyle.small)
                            .foregroundStyle(AssistantStyle.dim)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 230)
                    }
                }

                VStack(spacing: 7) {
                    ForEach(starters, id: \.prompt) { starter in
                        Button(starter.prompt) { send(starter.prompt) }
                            .buttonStyle(AssistantStarterButtonStyle(symbol: starter.symbol))
                    }
                }

                HStack(spacing: 12) {
                    Label("Mention", systemImage: "at")
                    Label("Media", systemImage: "photo")
                    Label("Selection", systemImage: "scope")
                }
                .labelStyle(EmptyHintLabelStyle())
                .font(AssistantStyle.micro)
                .foregroundStyle(AssistantStyle.faint)
                .padding(.top, 2)
            }
            .padding(.horizontal, AssistantStyle.margin)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, minHeight: 360)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.center)
    }
}

private struct EmptyHintLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

/// Full-panel visual target shown while dragging images or videos over the assistant.
struct AssistantDropOverlay: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency {
                Rectangle()
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(0.85)
            }
            VStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.tint)
                Text("Drop to attach")
                    .font(.headline)
                    .foregroundStyle(AssistantStyle.text)
                Text("Images and videos are sent with your next message")
                    .font(AssistantStyle.tiny)
                    .foregroundStyle(AssistantStyle.dim)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .background(AssistantStyle.popoverFill, in: .rect(cornerRadius: AssistantStyle.composerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.composerRadius, style: .continuous)
                    .strokeBorder(.tint.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }
            .shadow(color: AssistantStyle.shadow, radius: 14, y: 4)
            .padding(20)
        }
        .allowsHitTesting(false)
    }
}

/// The scrolling conversation transcript with a floating glass scroll-to-bottom button.
private struct AssistantTranscript: View {
    let session: AssistantSession
    @State private var isScrolledUp = false
    /// Whether the chat keeps to its end as an answer is written.
    @State private var following = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let bottomAnchor = "assistant-transcript-bottom"

    static func isThinking(_ blocks: [AssistantBlock]) -> Bool {
        guard case let .entry(entry)? = blocks.last else { return false }
        return entry.kind == .thought && entry.seconds == nil
    }

    /// The person's latest message, whose arrival takes the chat to its end.
    static func lastMessage(_ entries: [AssistantSession.Entry]) -> UUID? {
        entries.last { $0.kind == .user }?.id
    }

    static func distanceFromBottom(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.contentSize.height - (geometry.contentOffset.y + geometry.containerSize.height)
    }

    var body: some View {
        let blocks = AssistantBlock.blocks(of: session.entries)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: AssistantStyle.blockSpacing) {
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                        row(block, isLast: index == blocks.count - 1)
                    }
                    // A thought being written says it is thinking itself.
                    if session.isWorking, !Self.isThinking(blocks) {
                        AssistantWorkingRow(status: session.status)
                    }
                    ForEach(session.queued) { message in
                        QueuedMessageBubble(message: message, session: session, alignedTrailing: false)
                            .transition(AssistantMotion.lift(reduceMotion: reduceMotion))
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchor)
                }
                .assistantAnimation(AssistantMotion.reveal, value: session.queued.map(\.id))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AssistantStyle.margin)
                .padding(.top, 6)
                .padding(.bottom, 26)
            }
            // A chat opens at its end. After that it follows what is written only while the
            // person is at the end: scrolling up stops it, coming back down or sending starts it
            // again, so an answer never drags away what they are reading.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .sizeChanges)
            .onScrollPhaseChange { _, phase, context in
                switch phase {
                // The person's own scroll lets go of the end at once, so an answer still being
                // written does not pull them back mid-gesture; where it comes to rest decides.
                case .tracking, .interacting, .decelerating: following = false
                case .idle: following = Self.distanceFromBottom(context.geometry) <= 72
                case .animating: break
                @unknown default: break
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if following { proxy.scrollTo(Self.bottomAnchor, anchor: .bottom) }
            }
            .onChange(of: Self.lastMessage(session.entries)) {
                following = true
                AssistantMotion.animate(AssistantMotion.scroll, reduceMotion: reduceMotion) {
                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                }
            }
            .onChange(of: session.queued.map(\.id)) { oldIDs, newIDs in
                guard newIDs.count > oldIDs.count else { return }
                following = true
                AssistantMotion.animate(AssistantMotion.scroll, reduceMotion: reduceMotion) {
                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                Self.distanceFromBottom(geometry) > 72
            } action: { _, scrolledUp in
                if isScrolledUp != scrolledUp {
                    AssistantMotion.animate(AssistantMotion.control, reduceMotion: reduceMotion) {
                        isScrolledUp = scrolledUp
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isScrolledUp {
                    Button {
                        following = true
                        AssistantMotion.animate(AssistantMotion.scroll, reduceMotion: reduceMotion) {
                            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AssistantStyle.text)
                            .frame(width: 28, height: 28)
                            .background(AssistantStyle.popoverFill, in: .circle)
                            .overlay { Circle().strokeBorder(AssistantStyle.composerBorder, lineWidth: 1) }
                            .shadow(color: AssistantStyle.shadow, radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .padding(.trailing, AssistantStyle.margin)
                    .padding(.bottom, 8)
                    .accessibilityLabel("Scroll to Bottom")
                    .help("Jump to the latest message")
                    .transition(AssistantMotion.pop(reduceMotion: reduceMotion, scale: 0.85))
                }
            }
        }
    }
}

extension AssistantTranscript {
    @ViewBuilder
    fileprivate func row(_ block: AssistantBlock, isLast: Bool) -> some View {
        switch block {
        case let .entry(entry):
            AssistantEntryRow(
                entry: entry,
                session: session,
                isStreaming: isLast && session.isWorking
                    && (entry.kind == .assistant || entry.kind == .thought && entry.seconds == nil)
            )
        case let .steps(_, entries):
            AssistantSteps(entries: entries, isActive: isLast && session.isWorking)
        }
    }
}

/// Which chat is shown, once one has begun: a glass menu naming it, whose icon says when
/// any chat is answering (it moves) or another has an answer not yet seen (it fills), and
/// whose menu lists every chat with the same icons; then a glass button that deletes it.
private struct AssistantChatHeader: View {
    let chats: AssistantChats
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = chats.current
        let others = chats.chats.filter { $0.id != shown.id }
        let answering = chats.chats.count { $0.isWorking }
        let unseen = others.count { chats.hasUnseenAnswer($0) }
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    AssistantChatList(chats: chats)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: answering > 0 ? "ellipsis.bubble" : unseen > 0 ? "bubble.left.fill" : "bubble.left")
                            .font(.system(size: 11, weight: .medium))
                            .symbolEffect(.variableColor.iterative, isActive: answering > 0 && !reduceMotion)
                            .foregroundStyle(unseen > 0 && answering == 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        Text(shown.title)
                            .lineLimit(1)
                            .font(AssistantStyle.small.weight(.medium))
                        if chats.chats.count > 1 {
                            Text("\(chats.chats.count)")
                                .font(AssistantStyle.micro.weight(.semibold).monospacedDigit())
                                .foregroundStyle(unseen > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    unseen > 0 ? AssistantStyle.accentSoft : AssistantStyle.raised,
                                    in: .capsule
                                )
                        }
                    }
                }
                .buttonStyle(.glass)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(-1)
                .help(Self.help(answering: answering, unseen: unseen))

                Spacer(minLength: 0)

                Button { chats.delete(shown.id) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(chats.canDeleteCurrent ? AssistantStyle.dim : AssistantStyle.faint)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(!chats.canDeleteCurrent)
                .accessibilityLabel("Delete Chat")
                .help(shown.isWorking ? "Stop this chat and delete it. The document keeps its changes." : "Delete this chat. The document keeps its changes.")
            }
        }
        .padding(.horizontal, AssistantStyle.margin)
        .padding(.vertical, 8)
    }

    static func help(answering: Int, unseen: Int) -> String {
        var parts = ["Every chat about this document"]
        if answering > 0 { parts.append(answering == 1 ? "1 is answering" : "\(answering) are answering") }
        if unseen > 0 { parts.append(unseen == 1 ? "1 has a new answer" : "\(unseen) have new answers") }
        return parts.joined(separator: " · ")
    }
}

/// The chats, newest first, for a menu: picking one shows it.
struct AssistantChatList: View {
    let chats: AssistantChats

    var body: some View {
        Picker("Chats", selection: Binding(get: { chats.currentID }, set: { chats.select($0) })) {
            ForEach(chats.chats) { chat in
                Label {
                    Text(chat.title)
                    Text(chat.waitingQuestion != nil ? "Needs your answer" : chat.isWorking ? "Answering…" : chats.hasUnseenAnswer(chat) ? "New answer" : chat.started.formatted(.relative(presentation: .named)))
                } icon: {
                    Image(systemName: chat.waitingQuestion != nil ? "questionmark.bubble" : chat.isWorking ? "ellipsis.bubble" : chats.hasUnseenAnswer(chat) ? "bubble.left.fill" : "bubble.left")
                }
                .tag(chat.id)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Button("Delete Chat", systemImage: "trash", role: .destructive) { chats.delete(chats.currentID) }
            .disabled(!chats.canDeleteCurrent)
    }
}

/// The transcript in the pieces it is drawn as: what the assistant did, one thing after
/// another, is one list.
enum AssistantBlock: Identifiable, Equatable {
    case entry(AssistantSession.Entry)
    case steps(UUID, [AssistantSession.Entry])

    var id: UUID {
        switch self {
        case let .entry(entry): entry.id
        case let .steps(id, _): id
        }
    }

    static func blocks(of entries: [AssistantSession.Entry]) -> [AssistantBlock] {
        var blocks: [AssistantBlock] = []
        for entry in entries {
            guard entry.kind == .action || entry.kind == .problem else {
                blocks.append(.entry(entry))
                continue
            }
            if case let .steps(id, steps) = blocks.last {
                blocks[blocks.count - 1] = .steps(id, steps + [entry])
            } else {
                blocks.append(.steps(entry.id, [entry]))
            }
        }
        return blocks
    }
}

/// Live thinking / planning status row with animated sparkles and shimmer sweep.
struct AssistantWorkingRow: View {
    let status: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: AssistantStyle.iconGap) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AssistantStyle.aiGradient)
                .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                .frame(width: AssistantStyle.iconColumn)
            AssistantShimmerText(text: status.isEmpty ? "Working…" : status)
                .font(AssistantStyle.small)
        }
        .padding(.vertical, 2)
    }
}

/// A message waiting for the answer in progress: shown as a queued user bubble in the
/// transcript with a "Send Now" affordance directly underneath.
struct QueuedMessageBubble: View {
    let message: AssistantSession.Queued
    let session: AssistantSession
    var alignedTrailing: Bool = false

    @State private var sendNowHovered = false

    private var isSendingNow: Bool {
        session.isWorking
            && session.status == AssistantSession.redirecting
            && session.queued.first?.id == message.id
    }

    var body: some View {
        if alignedTrailing {
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 72)
                VStack(alignment: .trailing, spacing: 5) {
                    bubble(cornerRadius: 16, horizontalPadding: 14, fullWidth: false)
                    footer
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                bubble(cornerRadius: AssistantStyle.bubbleRadius, horizontalPadding: 12, fullWidth: true)
                footer
            }
        }
    }

    private func bubble(cornerRadius: CGFloat, horizontalPadding: CGFloat, fullWidth: Bool) -> some View {
        VStack(alignment: .leading, spacing: AssistantStyle.iconGap) {
            if !message.chips.isEmpty {
                FlowLayout(spacing: 5) {
                    ForEach(message.chips) { chip in
                        AssistantChip(chip: chip, store: session.store)
                    }
                }
            }
            Text(message.text)
                .font(AssistantStyle.body)
                .foregroundStyle(AssistantStyle.text.opacity(0.86))
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
        .background(
            AssistantStyle.bubbleFill.opacity(0.68),
            in: .rect(cornerRadius: cornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    AssistantStyle.bubbleBorder,
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if isSendingNow {
                ProgressView()
                    .controlSize(.mini)
                Text("Sending now…")
                    .font(AssistantStyle.tiny)
                    .foregroundStyle(AssistantStyle.dim)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 9.5, weight: .medium))
                    Text("Queued")
                        .font(AssistantStyle.tiny)
                }
                .foregroundStyle(AssistantStyle.faint)

                Text("·")
                    .font(AssistantStyle.tiny)
                    .foregroundStyle(AssistantStyle.faint)

                Button {
                    Task { await session.sendNow(message.id) }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 9, weight: .bold))
                        Text("Send Now")
                            .font(AssistantStyle.tiny.weight(.medium))
                    }
                    .foregroundStyle(sendNowHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        sendNowHovered ? AssistantStyle.accentSoft : AssistantStyle.fill,
                        in: .capsule
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            sendNowHovered ? Color.accentColor.opacity(0.32) : AssistantStyle.subtleLine,
                            lineWidth: 0.75
                        )
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(AssistantTactilePressStyle(pressedScale: 0.95))
                .onHover { sendNowHovered = $0 }
                .assistantAnimation(AssistantMotion.hover, value: sendNowHovered)
                .help(session.isWorking
                    ? "Stop the current turn and send this message right away"
                    : "Send this message now")

                Button("Remove", systemImage: "xmark") { session.unqueue(message.id) }
                    .buttonStyle(AssistantIconButtonStyle(size: 18, iconSize: 8.5))
                    .help("Remove this queued message")
            }
        }
        .padding(.horizontal, 2)
        .assistantAnimation(AssistantMotion.control, value: isSendingNow)
    }
}

/// What the assistant did, as a collapsible timeline with a delicate vertical rail.
struct AssistantSteps: View {
    let entries: [AssistantSession.Entry]
    var isActive: Bool = false

    @State private var userExpanded: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool {
        if let userExpanded { return userExpanded }
        return Self.defaultsExpanded(entries: entries, isActive: isActive)
    }

    static func defaultsExpanded(entries: [AssistantSession.Entry], isActive: Bool) -> Bool {
        if isActive || entries.count <= 4 { return true }
        return entries.contains { $0.kind == .problem || $0.picture != nil }
    }

    static func summary(of entries: [AssistantSession.Entry]) -> String {
        if entries.count == 1, let only = entries.first { return only.text }
        let issues = entries.count { $0.kind == .problem }
        let base = "\(entries.count) steps"
        if issues > 0 {
            return "\(base) · \(issues == 1 ? "1 issue" : "\(issues) issues")"
        }
        return base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if entries.count > 1 {
                Button {
                    AssistantMotion.animate(AssistantMotion.reveal, reduceMotion: reduceMotion) {
                        userExpanded = !isExpanded
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 12)
                        Text(Self.summary(of: entries))
                            .font(AssistantStyle.tiny.weight(.medium))
                    }
                    .foregroundStyle(AssistantStyle.dim)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .contentShape(.rect)
                }
                .buttonStyle(AssistantSubtlePillButtonStyle())
                .padding(.leading, -6)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let isLast = index == entries.count - 1
                        let failed = entry.kind == .problem
                        HStack(alignment: .top, spacing: AssistantStyle.iconGap) {
                            VStack(spacing: 0) {
                                Image(systemName: failed ? "exclamationmark.triangle.fill" : entry.symbol)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(AssistantStyle.dim))
                                    .frame(width: AssistantStyle.iconColumn, height: 18)
                                if !isLast {
                                    Rectangle()
                                        .fill(AssistantStyle.subtleLine)
                                        .frame(width: 1)
                                        .frame(maxHeight: .infinity)
                                        .padding(.vertical, 2)
                                }
                            }
                            VStack(alignment: .leading, spacing: 7) {
                                Text(entry.text)
                                    .font(AssistantStyle.small)
                                    .foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(AssistantStyle.dim))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.top, 1)
                                if let clip = entry.clip {
                                    AssistantClipPlayer(clip: clip)
                                } else if let data = entry.picture, let image = AssistantImageCache.image(for: data) {
                                    AssistantLook(image: image)
                                }
                            }
                            .padding(.bottom, isLast ? 0 : 7)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }
}

private struct AssistantEntryRow: View {
    let entry: AssistantSession.Entry
    let session: AssistantSession
    var isStreaming = false

    var body: some View {
        switch entry.kind {
        case .user:
            AssistantUserMessage(entry: entry, store: session.store)
        case .assistant:
            AssistantResponseView(entry: entry, isStreaming: isStreaming)
        case .thought:
            AssistantThought(entry: entry, isLive: isStreaming)
        case .action, .problem:
            AssistantSteps(entries: [entry])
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                    .strokeBorder(AssistantStyle.subtleLine, lineWidth: 1)
            }
        case .changes:
            AssistantChangesCard(entry: entry, session: session)
        case .agents:
            if let team = entry.team { AgentTeamView(team: team) }
        case .question:
            if let question = entry.question { AssistantQuestionCard(question: question, session: session) }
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
                Button(session.signInTitle) { session.signIn() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AssistantStyle.warningSoft, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.25), lineWidth: 1)
            }
        }
    }
}

/// What the model thought, as it thinks: open and following the words while it is live,
/// then folded to "Thought for 12 s", to open again.
struct AssistantThought: View {
    let entry: AssistantSession.Entry
    let isLive: Bool
    @State private var userExpanded: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool { userExpanded ?? isLive }

    static func title(seconds: TimeInterval?) -> String {
        guard let seconds else { return "Thinking…" }
        return seconds < 1 ? "Thought briefly" : "Thought for \(AssistantTiming.duration(seconds))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                AssistantMotion.animate(AssistantMotion.reveal, reduceMotion: reduceMotion) {
                    userExpanded = !isExpanded
                }
            } label: {
                HStack(spacing: AssistantStyle.iconGap) {
                    Image(systemName: isLive ? "sparkles" : "brain")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isLive ? AnyShapeStyle(AssistantStyle.aiGradient) : AnyShapeStyle(AssistantStyle.dim))
                        .symbolEffect(.variableColor.iterative, isActive: isLive && !reduceMotion)
                        .frame(width: AssistantStyle.iconColumn)
                    if isLive {
                        AssistantShimmerText(text: Self.title(seconds: nil))
                    } else {
                        Text(Self.title(seconds: entry.seconds)).foregroundStyle(AssistantStyle.dim)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(AssistantStyle.faint)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(AssistantStyle.small)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide what the model thought" : "Show what the model thought")

            if isExpanded {
                HStack(alignment: .top, spacing: AssistantStyle.iconGap) {
                    Rectangle()
                        .fill(AssistantStyle.subtleLine)
                        .frame(width: 1)
                        .frame(width: AssistantStyle.iconColumn)
                    ScrollView {
                        Text(entry.text)
                            .font(AssistantStyle.small)
                            .foregroundStyle(AssistantStyle.dim)
                            .lineSpacing(2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // While it is written the newest words stay in sight, in a short window.
                    .defaultScrollAnchor(.bottom)
                    .scrollIndicators(.automatic)
                    .frame(maxHeight: isLive ? 120 : 320)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
    }
}

/// Elevated user message card with attached reference chips and a hover-only bottom tray.
struct AssistantUserMessage: View {
    let entry: AssistantSession.Entry
    let store: DocumentStore

    var body: some View {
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
        .assistantUserBubble()
        .modifier(UserMessageHoverTrayModifier(text: entry.text, timestamp: entry.timestamp))
    }
}

/// Attaches a hover-only bottom tray (relative timestamp + Copy) directly below a user chat
/// bubble without shifting layout height. Bridges hover seamlessly between the bubble and tray.
struct UserMessageHoverTrayModifier: ViewModifier {
    let text: String
    let timestamp: Date
    var trailingInset: CGFloat = 2

    @State private var bubbleHovered = false
    @State private var trayHovered = false
    @State private var showsTray = false
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .onHover { hovering in
                bubbleHovered = hovering
                syncVisibility()
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 6) {
                    Text(Self.relativeTime(from: timestamp))
                        .font(AssistantStyle.tiny)
                        .foregroundStyle(AssistantStyle.dim)
                        .monospacedDigit()
                    AssistantCopyButton(text: text, iconSize: 10.5)
                }
                .fixedSize()
                // Overlap the bubble's bottom padding by 2pt so the pointer crosses into the tray
                // without leaving a dead hover zone, while keeping a crisp 4pt visual gap.
                .padding(.top, 6)
                .padding(.trailing, trailingInset)
                .contentShape(.rect)
                .onHover { hovering in
                    trayHovered = hovering
                    syncVisibility()
                }
                .opacity(showsTray ? 1 : 0)
                .offset(y: showsTray || reduceMotion ? 0 : -3)
                .allowsHitTesting(showsTray)
                .assistantAnimation(AssistantMotion.hover, value: showsTray)
                .alignmentGuide(.bottom) { $0[.top] + 2 }
            }
            .zIndex(showsTray ? 1 : 0)
            .onDisappear { hideTask?.cancel() }
    }

    private func syncVisibility() {
        hideTask?.cancel()
        if bubbleHovered || trayHovered {
            if !showsTray { showsTray = true }
        } else {
            hideTask = Task {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, !bubbleHovered, !trayHovered else { return }
                showsTray = false
            }
        }
    }

    static func relativeTime(from date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "Just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}

/// Assistant markdown response with an always-visible, fixed-height utility bar so the Copy
/// action is never hidden and hovering never shifts transcript height or scroll position.
struct AssistantResponseView: View {
    let entry: AssistantSession.Entry
    let isStreaming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AssistantMarkdown(text: entry.text)
            if !isStreaming {
                HStack(spacing: 8) {
                    AssistantCopyButton(text: entry.text, iconSize: 11, quiet: true)
                        .padding(.leading, -4)
                    if let timing = entry.timing {
                        HStack(spacing: 4) {
                            Image(systemName: "clock")
                                .font(.system(size: 9.5, weight: .medium))
                            Text(timing)
                                .lineLimit(2)
                        }
                        .font(AssistantStyle.micro)
                        .foregroundStyle(AssistantStyle.faint)
                        .help("Where the time of this answer went")
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 20)
                .padding(.top, 1)
            }
        }
    }
}

/// Checkpoint banner after the assistant edits the prototype, with tactile Undo/Redo controls.
private struct AssistantChangesCard: View {
    let entry: AssistantSession.Entry
    let session: AssistantSession

    var body: some View {
        let undone = session.canRedo(entry)
        let canUndo = !undone && session.canUndo(entry)
        HStack(spacing: 9) {
            Image(systemName: undone ? "arrow.uturn.backward" : "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(undone ? AnyShapeStyle(AssistantStyle.dim) : AnyShapeStyle(.green))
                .frame(width: 22, height: 22)
                .background(
                    undone ? AssistantStyle.raised : AssistantStyle.successSoft,
                    in: .circle
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(undone ? "Changes undone" : entry.text)
                    .font(AssistantStyle.small.weight(.medium))
                    .foregroundStyle(undone ? AssistantStyle.dim : AssistantStyle.text)
                if let timing = entry.timing {
                    Text(timing)
                        .font(AssistantStyle.micro)
                        .foregroundStyle(AssistantStyle.faint)
                        .lineLimit(2)
                        .help("Where the time of this answer went")
                }
            }

            Spacer(minLength: 4)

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
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AssistantStyle.cardFill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                .strokeBorder(AssistantStyle.subtleLine, lineWidth: 1)
        }
    }
}

/// What the assistant saw when it looked at the prototype: device-framed thumbnail, larger on click.
struct AssistantLook: View {
    let image: NSImage
    @State private var isEnlarged = false
    @State private var isHovered = false

    var body: some View {
        Button { isEnlarged = true } label: {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 96)
                .clipShape(.rect(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isHovered ? Color.accentColor.opacity(0.55) : AssistantStyle.line, lineWidth: 1)
                }
                .overlay(alignment: .topTrailing) {
                    if isHovered {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.black.opacity(0.6), in: .circle)
                            .padding(4)
                            .transition(.opacity)
                    }
                }
                .shadow(color: AssistantStyle.shadow, radius: isHovered ? 6 : 3, y: 2)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
        .help("What the agent saw. Click to enlarge.")
        .popover(isPresented: $isEnlarged, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Prototype Snapshot", systemImage: "eye")
                        .font(AssistantStyle.small.weight(.medium))
                    Spacer(minLength: 12)
                    Text("Seen by Agent")
                        .font(AssistantStyle.tiny)
                        .foregroundStyle(AssistantStyle.dim)
                }
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 520)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(AssistantStyle.line, lineWidth: 1)
                    }
            }
            .padding(12)
        }
    }
}

#if DEBUG
#Preview("Assistant Sidebar") {
    let _ = PreviewCatalog.installOfflineStubs()
    let store = DocumentStore()
    let chats = AssistantChats(store: store) { RehearsedTransport() }
    AssistantView(chats: chats)
        .frame(width: 320, height: 680)
        .task {
            if chats.current.isEmpty {
                await chats.current.send("Make the card open a little slower.")
            }
        }
}
#endif

/// Loads only while the recording is on screen. Playback is always user initiated.
struct AssistantClipPlayer: View {
    let clip: AssistantClip
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .frame(height: 240)
            .clipShape(.rect(cornerRadius: 10))
            .onAppear { player = AVPlayer(url: clip.url) }
            .onDisappear {
                player?.pause()
                player = nil
            }
    }
}
