#if os(iOS)
import PaperLink
import PhotosUI
import SwiftUI
import UIKit

/// Designing from the phone (experimental): the chat with the assistant in tango on the
/// Mac, over the prototype it is changing. Three detents let the person peek at the
/// whole prototype above the composer, watch changes side by side, or expand to read.
struct DesignSheet: View {
    let design: PlayerDesign
    /// The live prototype's id, as the Mac sends it.
    let prototype: String
    let title: String
    @Binding var detent: PresentationDetent
    var onRestart: () -> Void = {}
    var onClosePrototype: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Compact composer-focused peek, balanced live-preview split, and full-screen reading.
    static let peekDetent = PresentationDetent.height(160)
    static let splitDetent = PresentationDetent.fraction(0.46)
    static let detents: Set<PresentationDetent> = [peekDetent, splitDetent, .large]

    private var chat: DesignChat? { design.chat(for: prototype) }
    private var sending: [String] { design.sending(to: prototype) }
    private var isCompact: Bool { detent == Self.peekDetent }

    private var hasConversation: Bool {
        if let chat, !chat.entries.isEmpty || !chat.queued.isEmpty || chat.question != nil || chat.isWorking {
            return true
        }
        return !sending.isEmpty || design.problem != nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if design.availability != .ready {
                    let info = DesignModeHelpers.unavailableCopy(for: design.availability)
                    ContentUnavailableView(
                        info.title,
                        systemImage: info.symbol,
                        description: Text(info.message)
                    )
                } else if isCompact {
                    compactStatusBody
                } else if hasConversation {
                    DesignTranscript(
                        design: design,
                        prototype: prototype,
                        chat: chat,
                        sending: sending
                    )
                } else {
                    DesignEmptyState { prompt in
                        DesignHaptics.tap()
                        _ = design.send(prompt, to: prototype)
                    }
                }
            }
            .safeAreaBar(edge: .bottom) {
                VStack(spacing: 6) {
                    if let queued = chat?.queued, !queued.isEmpty, !isCompact {
                        DesignQueuedStrip(messages: queued)
                            .padding(.horizontal)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                    DesignComposer(
                        draft: Binding(
                            get: { design.draft(for: prototype) },
                            set: { design.setDraft($0, for: prototype) }
                        ),
                        photo: Binding(
                            get: { design.draftPhoto(for: prototype) },
                            set: { design.setDraftPhoto($0, for: prototype) }
                        ),
                        prompt: DesignModeHelpers.composerPrompt(
                            isWorking: chat?.isWorking == true,
                            hasQuestion: chat?.question != nil
                        ),
                        isWorking: chat?.isWorking == true,
                        hasQuestion: chat?.question != nil,
                        isEnabled: design.availability == .ready,
                        send: { text, photo in
                            let sent = design.send(text, picture: photo, to: prototype)
                            if sent, detent == Self.peekDetent {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                                    detent = Self.splitDetent
                                }
                            }
                            return sent
                        },
                        stop: { design.stop(prototype) }
                    )
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: chat?.queued)
            }
            .navigationTitle(title)
            .navigationSubtitle(modelTitle)
            .navigationBarTitleDisplayMode(.inline)
            // The Mac's models, under the title: the one chosen answers from then on.
            .toolbarTitleMenu {
                if let chat, let models = chat.models, models.count > 1 {
                    if chat.isWorking {
                        Text("Finish or stop the current answer to switch models")
                    }
                    Picker("Model", selection: Binding(
                        get: { chat.model ?? "" },
                        set: {
                            DesignHaptics.selection()
                            design.setModel($0, for: prototype)
                        }
                    )) {
                        ForEach(Self.groups(of: models), id: \.name) { group in
                            Section(group.name) {
                                ForEach(group.models) { Text($0.title).tag($0.id) }
                            }
                        }
                    }
                    .disabled(chat.isWorking)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Restart Prototype", systemImage: "arrow.counterclockwise") {
                            DesignHaptics.tap()
                            onRestart()
                        }
                        if chat?.undo != nil, chat?.isWorking == false {
                            Button("Undo Last Change", systemImage: "arrow.uturn.backward") {
                                DesignHaptics.tap()
                                design.undo(prototype)
                            }
                        }
                        Divider()
                        if detent != .large {
                            Button("Expand Chat", systemImage: "arrow.up.left.and.arrow.down.right") {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { detent = .large }
                            }
                        } else {
                            Button("Split View", systemImage: "rectangle.bottomhalf.inset.filled") {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { detent = Self.splitDetent }
                            }
                        }
                        if detent != Self.peekDetent {
                            Button("Minimize to Composer", systemImage: "chevron.down.circle") {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { detent = Self.peekDetent }
                            }
                        }
                        Divider()
                        Button("Close Prototype", systemImage: "xmark.circle", role: .destructive) {
                            dismiss()
                            onClosePrototype()
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Prototype Actions")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // Auto-expand when the assistant asks a question (or already has one open) so the
            // prompt and choices are immediately visible instead of clipped in the lower detent.
            .onChange(of: chat?.question?.id, initial: true) { _, new in
                guard new != nil, detent != .large else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
                    detent = .large
                }
            }
        }
    }

    /// Minimal content shown at the compact peek detent so the prototype above gets the screen.
    @ViewBuilder
    private var compactStatusBody: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if let chat, chat.question != nil {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { detent = .large }
                    } label: {
                        Label("Question waiting — tap to answer", systemImage: "questionmark.bubble.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.tint)
                    }
                    .buttonStyle(.plain)
                } else if let chat, chat.isWorking {
                    DesignWorkingRow(status: chat.status)
                        .padding(.horizontal)
                }
            }
    }

    /// The model answering, by name, under the prototype's.
    private var modelTitle: String {
        guard let chat, let id = chat.model else { return "" }
        return chat.models?.first { $0.id == id }?.title ?? ""
    }

    /// The models by whose they are, in the order the Mac lists them.
    static func groups(of models: [DesignChat.Model]) -> [(name: String, models: [DesignChat.Model])] {
        var groups: [(name: String, models: [DesignChat.Model])] = []
        for model in models {
            if let index = groups.firstIndex(where: { $0.name == model.group }) {
                groups[index].models.append(model)
            } else {
                groups.append((model.group, [model]))
            }
        }
        return groups
    }
}

// MARK: - Empty State

/// Compact, top-aligned empty state tailored for the split detent so attaching a photo
/// never pushes the prompt behind the navigation bar.
private struct DesignEmptyState: View {
    let send: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.tint.opacity(0.14))
                            .frame(width: 40, height: 40)
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(.tint.opacity(0.28), lineWidth: 1)
                            }
                        Image(systemName: "sparkles")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.tint)
                    }
                    Text("Ask for a Change")
                        .font(.headline)
                    Text("Edit this prototype live as you watch.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 8)

                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(DesignModeHelpers.editStarters) { starter in
                            Button {
                                send(starter.prompt)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: starter.symbol)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tint)
                                    Text(starter.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color(.tertiarySystemFill), in: .capsule)
                                .overlay {
                                    Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }
}

// MARK: - Transcript

/// The scrolling conversation transcript with smart bottom-following, grouped steps,
/// collapsible thoughts, tactile change cards, and a floating glass scroll-to-bottom button.
private struct DesignTranscript: View {
    let design: PlayerDesign
    let prototype: String
    let chat: DesignChat?
    let sending: [String]

    @State private var following = true
    @State private var isScrolledUp = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let end = "design-transcript-end"

    private static func distanceFromBottom(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.contentSize.height - (geometry.contentOffset.y + geometry.containerSize.height)
    }

    private var lastUserMessageID: String? {
        chat?.entries.last { $0.kind == .user }?.id
    }

    var body: some View {
        let blocks = DesignTranscriptBlock.blocks(of: chat?.entries ?? [], openQuestion: chat?.question)
        let isWorking = chat?.isWorking == true
        let isLiveThought = DesignTranscriptBlock.isLiveThought(blocks, isWorking: isWorking)

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 11) {
                    if let chat, chat.dropped > 0 {
                        Text("Earlier messages are in tango on your Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }

                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                        let isLast = index == blocks.count - 1
                        blockRow(block, isLast: isLast, isWorking: isWorking)
                    }

                    ForEach(Array(sending.enumerated()), id: \.offset) { _, text in
                        DesignBubble(text: text, note: "Sending…")
                    }

                    if let question = chat?.question {
                        DesignQuestionCard(question: question) { answers in
                            DesignHaptics.tap()
                            design.answer(prototype, answers)
                        }
                        .id(question.id)
                    }

                    if isWorking, chat?.question == nil, !isLiveThought {
                        DesignWorkingRow(status: chat?.status ?? "")
                    }

                    if let problem = design.problem {
                        DesignProblemBanner(text: problem) {
                            design.clearProblem()
                        }
                    }

                    Color.clear.frame(height: 1).id(Self.end)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.top, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase, context in
                switch phase {
                case .tracking, .interacting, .decelerating:
                    following = false
                case .idle:
                    following = Self.distanceFromBottom(context.geometry) <= 72
                case .animating:
                    break
                @unknown default:
                    break
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if following { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                Self.distanceFromBottom(geometry) > 84
            } action: { _, scrolledUp in
                if isScrolledUp != scrolledUp {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { isScrolledUp = scrolledUp }
                }
            }
            .onChange(of: lastUserMessageID) {
                following = true
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    proxy.scrollTo(Self.end, anchor: .bottom)
                }
            }
            .onChange(of: sending.count) { old, new in
                guard new > old else { return }
                following = true
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    proxy.scrollTo(Self.end, anchor: .bottom)
                }
            }
            .onChange(of: chat?.question?.id, initial: true) { _, newID in
                guard let newID else { return }
                following = false
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
                    proxy.scrollTo(newID, anchor: .top)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isScrolledUp {
                    Button {
                        following = true
                        DesignHaptics.selection()
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            proxy.scrollTo(Self.end, anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .padding(.trailing, 16)
                    .padding(.bottom, 10)
                    .accessibilityLabel("Scroll to Bottom")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
        }
    }

    @ViewBuilder
    private func blockRow(_ block: DesignTranscriptBlock, isLast: Bool, isWorking: Bool) -> some View {
        switch block {
        case let .entry(entry):
            DesignEntryRow(
                entry: entry,
                isLive: isLast && isWorking,
                canUndo: chat?.undo == entry.id && !isWorking,
                onUndo: {
                    DesignHaptics.tap()
                    design.undo(prototype)
                }
            )
        case let .steps(_, entries):
            DesignStepsRow(entries: entries, isActive: isLast && isWorking)
        }
    }
}

// MARK: - Transcript Rows

/// One entry in the chat transcript.
private struct DesignEntryRow: View {
    let entry: DesignChat.Entry
    let isLive: Bool
    let canUndo: Bool
    let onUndo: () -> Void

    var body: some View {
        switch entry.kind {
        case .user:
            DesignBubble(text: entry.text, note: nil)
        case .assistant:
            DesignMarkdownView(text: entry.text)
                .contextMenu {
                    Button("Copy Reply", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = entry.text
                        DesignHaptics.selection()
                    }
                }
        case .thought:
            DesignThoughtRow(text: entry.text, isLive: isLive)
        case .action:
            DesignStepsRow(entries: [entry], isActive: isLive)
        case .problem:
            DesignProblemBanner(text: entry.text, dismiss: nil)
        case .changes:
            DesignChangesCard(entry: entry, canUndo: canUndo, onUndo: onUndo)
        case .question:
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(entry.text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12, style: .continuous))
        default:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: entry.symbol ?? "info.circle")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 18)
                Text(entry.text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12, style: .continuous))
        }
    }
}

/// Collapsible reasoning block: animated while streaming, folded to one clean row once done.
private struct DesignThoughtRow: View {
    let text: String
    let isLive: Bool
    @State private var userExpanded: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool { userExpanded ?? isLive }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                    userExpanded = !isExpanded
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isLive ? "sparkles" : "brain")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isLive ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .symbolEffect(.variableColor.iterative, isActive: isLive && !reduceMotion)
                        .frame(width: 16)
                    if isLive {
                        DesignShimmerText(text: "Thinking…")
                            .font(.footnote.weight(.medium))
                    } else {
                        Text("Thought")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if isExpanded {
                HStack(alignment: .top, spacing: 8) {
                    Capsule()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 2)
                        .padding(.leading, 7)
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(isLive ? 3 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
    }
}

/// Grouped tool actions rendered as a collapsible timeline with a subtle vertical rail.
private struct DesignStepsRow: View {
    let entries: [DesignChat.Entry]
    let isActive: Bool
    @State private var userExpanded: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool {
        userExpanded ?? DesignTranscriptBlock.stepsDefaultExpanded(count: entries.count, isActive: isActive)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if entries.count > 1 {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                        userExpanded = !isExpanded
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 16)
                        Text(DesignTranscriptBlock.stepsSummary(of: entries))
                            .font(.footnote.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let isLast = index == entries.count - 1
                        HStack(alignment: .top, spacing: 8) {
                            VStack(spacing: 0) {
                                Image(systemName: entry.symbol ?? "wand.and.stars")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 18)
                                if !isLast {
                                    Rectangle()
                                        .fill(Color.primary.opacity(0.12))
                                        .frame(width: 1)
                                        .frame(maxHeight: .infinity)
                                        .padding(.vertical, 2)
                                }
                            }
                            Text(entry.text)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 1)
                                .padding(.bottom, isLast ? 0 : 7)
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }
}

/// Elevated checkpoint card shown when an answer modifies the prototype, with inline Undo.
private struct DesignChangesCard: View {
    let entry: DesignChat.Entry
    let canUndo: Bool
    let onUndo: () -> Void

    private var isUndone: Bool { entry.symbol == "arrow.uturn.backward" }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isUndone ? "arrow.uturn.backward" : "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(isUndone ? Color.secondary : Color.green)
                .frame(width: 24, height: 24)
                .background(
                    isUndone ? Color(.tertiarySystemFill) : Color.green.opacity(0.16),
                    in: .circle
                )

            Text(entry.text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isUndone ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if canUndo {
                Button("Undo", systemImage: "arrow.uturn.backward", action: onUndo)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill).opacity(0.85), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        }
    }
}

/// Tinted inline problem alert card, optionally dismissible.
private struct DesignProblemBanner: View {
    let text: String
    let dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
                .padding(.top, 2)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let dismiss {
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .frame(width: 22, height: 22)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
        }
    }
}

/// Animated live status row shown while the assistant is working.
private struct DesignWorkingRow: View {
    let status: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                .frame(width: 16)
            DesignShimmerText(text: status.isEmpty ? "Working…" : status)
                .font(.footnote.weight(.medium))
        }
        .padding(.vertical, 2)
    }
}

/// Subtle shimmer sweep across active status text; steady secondary text with Reduce Motion.
private struct DesignShimmerText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -0.7

    var body: some View {
        let base = Text(text)
            .lineLimit(1)
            .truncationMode(.tail)
            .contentTransition(.numericText())

        if reduceMotion {
            base.foregroundStyle(.secondary)
        } else {
            base
                .foregroundStyle(.secondary)
                .overlay {
                    GeometryReader { proxy in
                        let width = max(proxy.size.width, 1)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .primary.opacity(0.85), location: 0.5),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(width * 0.55, 48))
                        .offset(x: phase * width)
                    }
                    .mask(base)
                    .allowsHitTesting(false)
                }
                .onAppear {
                    withAnimation(.linear(duration: 1.7).repeatForever(autoreverses: false)) {
                        phase = 1.2
                    }
                }
        }
    }
}

/// Compact queued follow-up strip docked cleanly above the composer.
private struct DesignQueuedStrip: View {
    let messages: [String]

    var body: some View {
        let shown = Array(messages.prefix(2))
        let extra = max(messages.count - shown.count, 0)
        VStack(spacing: 4) {
            ForEach(Array(shown.enumerated()), id: \.offset) { index, text in
                HStack(spacing: 7) {
                    Image(systemName: "clock")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("Queued")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill), in: .capsule)
                    Text(text)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if index == shown.count - 1, extra > 0 {
                        Text("+\(extra) more")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemGroupedBackground).opacity(0.85), in: .rect(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                }
            }
        }
    }
}

/// What the person said, on the right as in Messages.
private struct DesignBubble: View {
    let text: String
    /// Why it is not in the chat yet.
    let note: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(text)
                .font(.body)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(.white)
                .background(.tint, in: .rect(cornerRadius: 18, style: .continuous))
                .opacity(note == nil ? 1 : 0.65)
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = text
                        DesignHaptics.selection()
                    }
                }
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 36)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

// MARK: - Block Markdown

/// Renders assistant replies with full Markdown blocks (headings, lists, blockquotes,
/// inline code pills, and horizontally scrollable copyable code blocks).
private struct DesignMarkdownView: View {
    let text: String

    var body: some View {
        let blocks = DesignMarkdownBlock.parse(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let previous = index > 0 ? blocks[index - 1] : nil
                blockView(block)
                    .padding(.top, Self.spacing(before: block, after: previous))
            }
        }
        .font(.body)
        .lineSpacing(2)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in DesignMarkdownBlock.opens(url) ? .systemAction : .discarded })
    }

    @ViewBuilder
    private func blockView(_ block: DesignMarkdownBlock) -> some View {
        switch block {
        case let .paragraph(text):
            Text(Self.inline(text))
                .fixedSize(horizontal: false, vertical: true)
        case let .heading(level, text):
            Text(Self.inline(text))
                .font(level == 1 ? .title3.weight(.semibold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        case let .item(marker, indent, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(minWidth: 16, alignment: marker == "•" ? .center : .trailing)
                Text(Self.inline(text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case let .quote(text):
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(.tint.opacity(0.45))
                    .frame(width: 2.5)
                Text(Self.inline(text))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        case .rule:
            Divider().padding(.vertical, 4)
        case let .code(code, language):
            DesignCodeBlock(code: code, language: language)
        }
    }

    private static func spacing(before block: DesignMarkdownBlock, after previous: DesignMarkdownBlock?) -> CGFloat {
        guard let previous else { return 0 }
        switch (previous, block) {
        case (.item, .item): return 4
        case (.heading, _): return 5
        case (_, .heading): return 14
        case (_, .code), (.code, _): return 10
        case (_, .rule), (.rule, _): return 10
        case (_, .item): return 8
        case (.item, _): return 9
        default: return 9
        }
    }

    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in styled.runs {
            if let link = run.link, !DesignMarkdownBlock.opens(link) { styled[run.range].link = nil }
        }
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = .callout.monospaced()
            styled[run.range].backgroundColor = Color(.tertiarySystemFill)
        }
        return styled
    }
}

private struct DesignCodeBlock: View {
    let code: String
    let language: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    DesignHaptics.selection()
                    withAnimation(.snappy(duration: 0.2)) { copied = true }
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        withAnimation(.snappy(duration: 0.2)) { copied = false }
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(copied ? Color.green : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill))

            ScrollView(.horizontal) {
                Text(code)
                    .font(.callout.monospaced())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .textSelection(.enabled)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(.secondarySystemGroupedBackground).opacity(0.9))
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
        }
    }
}

// MARK: - Question Card

/// What the assistant asks, with touch-friendly radio/checkbox option rows. One single-choice
/// question answers on tap; multi-item or multi-select questions validate all items and send
/// together. An answer in the person's own words can also be typed in the composer below.
private struct DesignQuestionCard: View {
    let question: DesignChat.Question
    let answer: ([String]) -> Void
    /// The choices taken, for each thing asked.
    @State private var picked: [Int: Set<String>] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var answersAtOnce: Bool { DesignQuestionLogic.answersAtOnce(question) }
    private var canSubmit: Bool { DesignQuestionLogic.canSubmit(question, picked: picked) }
    private var progressCaption: String? { DesignQuestionLogic.progressCaption(question, picked: picked) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(question.items.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Image(systemName: "questionmark.bubble.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tint)
                            Text(item.header.isEmpty ? "Question" : item.header)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                            Spacer()
                            if !answersAtOnce {
                                Text(item.multiSelect ? "Select any" : "Select one")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(item.question)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 7) {
                        ForEach(Array(item.options.enumerated()), id: \.offset) { _, option in
                            let isOn = picked[index]?.contains(option.label) == true
                            Button {
                                choose(option.label, of: index, in: item)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    if !answersAtOnce {
                                        Image(systemName: optionSymbol(isOn: isOn, multi: item.multiSelect))
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                                            .contentTransition(.symbolEffect(.replace))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.label)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .multilineTextAlignment(.leading)
                                        if !option.detail.isEmpty {
                                            Text(option.detail)
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    if answersAtOnce {
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .background(
                                    isOn ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(Color(.tertiarySystemFill)),
                                    in: .rect(cornerRadius: 12, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(
                                            isOn ? AnyShapeStyle(.tint.opacity(0.55)) : AnyShapeStyle(Color.primary.opacity(0.06)),
                                            lineWidth: isOn ? 1.25 : 0.75
                                        )
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isOn ? .isSelected : [])
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    if let progressCaption {
                        Text(progressCaption)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(canSubmit ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }
                    Text("Or type your own answer below")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if !answersAtOnce {
                    Button {
                        answer(DesignQuestionLogic.formattedAnswers(question, picked: picked))
                    } label: {
                        Text("Answer")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(canSubmit ? Color.white : Color.secondary)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(
                                canSubmit ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.tertiarySystemFill)),
                                in: .capsule
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground).opacity(0.92), in: .rect(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.tint.opacity(0.38), lineWidth: 1)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: picked)
    }

    private func optionSymbol(isOn: Bool, multi: Bool) -> String {
        if multi { return isOn ? "checkmark.square.fill" : "square" }
        return isOn ? "largecircle.fill.circle" : "circle"
    }

    private func choose(_ label: String, of index: Int, in item: DesignChat.Question.Item) {
        DesignHaptics.selection()
        if answersAtOnce { return answer([label]) }
        var taken = picked[index] ?? []
        if item.multiSelect {
            if taken.remove(label) == nil { taken.insert(label) }
        } else {
            taken = taken == [label] ? [] : [label]
        }
        picked[index] = taken
    }
}

// MARK: - Composer

/// Where a message is typed, a photo attached, and an answer stopped. Uses Liquid Glass
/// controls in a unified `GlassEffectContainer` and keeps Stop reachable while drafting.
struct DesignComposer: View {
    @Binding var draft: String
    /// The photo attached, as it is sent.
    @Binding var photo: Data?
    let prompt: String
    let isWorking: Bool
    var hasQuestion: Bool = false
    let isEnabled: Bool
    /// Sends the text with the photo; whether it went.
    let send: (String, Data?) -> Bool
    let stop: () -> Void

    @State private var picks = false
    @State private var picked: PhotosPickerItem?
    @State private var takes = false
    @State private var photoProblem = false
    /// Counts the photos chosen: one still being read is the last of them, and an earlier
    /// one that finishes late is not attached.
    @State private var photoLoads = 0
    @State private var isLoadingPhoto = false
    @State private var previewsPhoto = false
    @FocusState private var isTyping: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmedLength: Int { draft.trimmingCharacters(in: .whitespacesAndNewlines).count }
    private var hasText: Bool { trimmedLength > 0 }
    private var charWarning: (text: String, isOver: Bool)? {
        DesignModeHelpers.characterWarning(count: trimmedLength)
    }
    private var canSend: Bool { hasText && !isLoadingPhoto && charWarning?.isOver != true }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isLoadingPhoto || photo != nil || charWarning != nil {
                HStack(alignment: .bottom, spacing: 8) {
                    if isLoadingPhoto || photo != nil {
                        photoChip
                            .transition(.scale(scale: 0.9, anchor: .bottomLeading).combined(with: .opacity))
                    }
                    Spacer(minLength: 0)
                    if let charWarning {
                        Text(charWarning.text)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(charWarning.isOver ? Color.red : Color.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                (charWarning.isOver ? Color.red : Color.orange).opacity(0.14),
                                in: .capsule
                            )
                    }
                }
                .padding(.leading, 46)
            }

            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    Menu {
                        Button("Choose Photo", systemImage: "photo.on.rectangle") { picks = true }
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button("Take Photo", systemImage: "camera") { takes = true }
                        }
                    } label: {
                        Image(systemName: photo != nil ? "photo.fill" : "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(photo != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
                            .frame(width: 38, height: 38)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .accessibilityLabel("Attach a Photo")

                    TextField(prompt, text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .focused($isTyping)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .frame(minHeight: 38)
                        .background(
                            Color(.secondarySystemBackground).opacity(0.32),
                            in: .rect(cornerRadius: 19, style: .continuous)
                        )
                        .glassEffect(.regular, in: .rect(cornerRadius: 19, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 19, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
                        }

                    // Stop stays reachable while working even if the person starts drafting a follow-up.
                    if isWorking {
                        Button {
                            DesignHaptics.stop()
                            stop()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color(.systemBackground))
                                .frame(width: 38, height: 38)
                                .background(Color(.label), in: .circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Stop")
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }

                    if !isWorking || hasText {
                        Button {
                            DesignHaptics.tap()
                            if send(draft, photo) {
                                draft = ""
                                photo = nil
                                // Dismiss the keyboard so the sheet settles down and the
                                // live prototype stays visible while the assistant works.
                                isTyping = false
                            }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(canSend ? Color.white : Color(.secondaryLabel))
                                .frame(width: 38, height: 38)
                                .background(
                                    canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.secondarySystemFill)),
                                    in: .circle
                                )
                        }
                        .buttonStyle(.plain)
                        // Not until a photo chosen is read: it would be sent without it, and
                        // the photo would go with the next message.
                        .disabled(!canSend)
                        .accessibilityLabel(hasQuestion ? "Answer" : isWorking ? "Queue Message" : "Send")
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .disabled(!isEnabled)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: hasText)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isWorking)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: photo != nil)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isLoadingPhoto)
        .photosPicker(isPresented: $picks, selection: $picked, matching: .images)
        .sheet(isPresented: $previewsPhoto) {
            if let photo, let image = UIImage(data: photo) {
                let pxWidth = Int(image.size.width * image.scale)
                let pxHeight = Int(image.size.height * image.scale)
                NavigationStack {
                    VStack(spacing: 12) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(.rect(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                            }
                        Text(DesignModeHelpers.photoDetailCaption(width: pxWidth, height: pxHeight, bytes: photo.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .navigationTitle("Attached Photo")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Remove", role: .destructive) {
                                self.photo = nil
                                previewsPhoto = false
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { previewsPhoto = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            photoLoads += 1
            let load = photoLoads
            isLoadingPhoto = true
            Task {
                // Made small here: the Mac is sent what the model will be, not the original.
                let made = (try? await item.loadTransferable(type: Data.self)).flatMap { PlayerDesign.picture(from: $0) }
                guard load == photoLoads else { return }
                isLoadingPhoto = false
                if let made { photo = made } else { photoProblem = true }
            }
        }
        .fullScreenCover(isPresented: $takes) {
            CameraPicker { image in
                takes = false
                guard let image else { return }
                if let made = image.jpegData(compressionQuality: 0.9).flatMap({ PlayerDesign.picture(from: $0) }) {
                    photo = made
                } else {
                    photoProblem = true
                }
            }
            .ignoresSafeArea()
        }
        .alert("That photo could not be used.", isPresented: $photoProblem) { Button("OK") {} }
        // `-designpicture test` attaches a picture drawn here: `simctl` can choose none. Not
        // when the launch also sends something, which then takes the picture with it.
        .task {
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: "designpicture") == "test", defaults.string(forKey: "designsend") == nil,
                  defaults.string(forKey: "design") == nil, photo == nil else { return }
            photo = DesignTestCard.make()
        }
    }

    @ViewBuilder
    private var photoChip: some View {
        HStack(spacing: 8) {
            if isLoadingPhoto {
                ProgressView()
                    .frame(width: 44, height: 44)
                    .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("Reading the photo")
                Text("Preparing photo…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let photo, let image = UIImage(data: photo) {
                Button {
                    previewsPhoto = true
                } label: {
                    HStack(spacing: 8) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(.rect(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                            }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Photo attached")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.primary)
                            Text("Tap to preview")
                                .font(.caption2)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                Button("Remove Photo", systemImage: "xmark.circle.fill") {
                    DesignHaptics.selection()
                    self.photo = nil
                }
                .labelStyle(.iconOnly)
                .font(.body)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        }
    }
}

/// The system's camera, for one photo.
private struct CameraPicker: UIViewControllerRepresentable {
    let taken: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(taken: taken) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let taken: (UIImage?) -> Void

        init(taken: @escaping (UIImage?) -> Void) { self.taken = taken }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            taken(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            taken(nil)
        }
    }
}

// MARK: - New Prototype Sheet

/// Asks tango on the Mac for a new prototype, in words and perhaps with a photo. It
/// plays here as it is made.
struct NewPrototypeSheet: View {
    let design: PlayerDesign
    @Environment(\.dismiss) private var dismiss
    /// The model chosen here; nil until one is, and then the Mac's own choice answers.
    @State private var model: String?
    @State private var draft = ""
    @State private var photo: Data?

    /// The one that will answer: chosen here, or the one the Mac starts new chats with.
    private var answering: String? { model ?? design.model }
    private var answeringTitle: String {
        design.models.first { $0.id == answering }?.title ?? ""
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(.tint.opacity(0.14))
                                .frame(width: 48, height: 48)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(.tint.opacity(0.28), lineWidth: 1)
                                }
                            Image(systemName: "sparkles")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.tint)
                        }
                        Text("Build a Prototype")
                            .font(.title3.weight(.semibold))
                        Text("Describe an interface or interaction. tango builds it on your Mac and streams it live here.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                    .padding(.top, 12)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("TRY A STARTER")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)

                        ForEach(DesignModeHelpers.newPrototypeStarters) { starter in
                            Button {
                                DesignHaptics.tap()
                                if design.newPrototype(starter.prompt, model: answering) {
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: starter.symbol)
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(.tint)
                                        .frame(width: 34, height: 34)
                                        .background(.tint.opacity(0.12), in: .rect(cornerRadius: 9, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(starter.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(starter.prompt)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.75)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(design.availability != .ready)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                VStack(spacing: 8) {
                    if let problem = design.problem {
                        DesignProblemBanner(text: problem) {
                            design.clearProblem()
                        }
                        .padding(.horizontal, 14)
                    }
                    DesignComposer(
                        draft: $draft,
                        photo: $photo,
                        prompt: "Describe a prototype",
                        isWorking: false,
                        isEnabled: design.availability == .ready,
                        send: { text, photo in
                            // Gone before the prototype arrives: a cover asked for while a sheet
                            // is still up is dropped.
                            // The one shown, chosen or not: what the title says answers is what answers.
                            guard design.newPrototype(text, picture: photo, model: answering) else { return false }
                            dismiss()
                            return true
                        },
                        stop: {}
                    )
                }
            }
            .navigationTitle("New Prototype")
            .navigationSubtitle(answeringTitle)
            .navigationBarTitleDisplayMode(.inline)
            // The Mac's models, under the title, as in a prototype's chat.
            .toolbarTitleMenu {
                if design.models.count > 1 {
                    Picker("Model", selection: Binding(
                        get: { answering ?? "" },
                        set: {
                            DesignHaptics.selection()
                            model = $0
                        }
                    )) {
                        ForEach(DesignSheet.groups(of: design.models), id: \.name) { group in
                            Section(group.name) {
                                ForEach(group.models) { Text($0.title).tag($0.id) }
                            }
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

// MARK: - Active Agent Overlay Pill

/// Compact Liquid Glass live pill shown on a live prototype when the design sheet is closed
/// and the assistant is actively working or waiting on a question. Never shown when idle.
struct DesignActivePill: View {
    let chat: DesignChat
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasQuestion: Bool { chat.question != nil }

    var body: some View {
        Button {
            DesignHaptics.tap()
            open()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: hasQuestion ? "questionmark.bubble.fill" : "sparkles")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .symbolEffect(.variableColor.iterative, isActive: !hasQuestion && !reduceMotion)
                Text(hasQuestion ? "Question waiting" : (chat.status.isEmpty ? "Working…" : chat.status))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.up")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasQuestion ? "Open assistant question" : "Open assistant progress")
    }
}

/// Brief Liquid Glass confirmation pill when an assistant turn finishes editing the
/// prototype while the sheet is closed, with a one-tap Undo and tap-to-open-chat.
struct DesignUpdatedPill: View {
    let canUndo: Bool
    let open: () -> Void
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                DesignHaptics.tap()
                open()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                    Text("Prototype updated")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.primary)
                }
            }
            .buttonStyle(.plain)

            if canUndo {
                Divider().frame(height: 14)
                Button("Undo") {
                    DesignHaptics.tap()
                    undo()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

// MARK: - Haptics & Test Helpers

private enum DesignHaptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func stop() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

/// A picture to attach where none can be chosen: the simulator, driven by `simctl`.
enum DesignTestCard {
    static func make() -> Data? {
        let size = CGSize(width: 800, height: 600)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor.systemOrange.cgColor, UIColor.systemPink.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let text = NSAttributedString(string: "tango", attributes: [
                .font: UIFont.systemFont(ofSize: 160, weight: .bold), .foregroundColor: UIColor.white,
            ])
            let bounds = text.size()
            text.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2))
        }
        return image.jpegData(compressionQuality: 0.9).flatMap { PlayerDesign.picture(from: $0) }
    }
}
#endif
