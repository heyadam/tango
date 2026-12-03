import AppKit
import PaperModel
import SwiftUI

/// Floating Cmd-K quick-prompt HUD over the workspace so designers can prompt, steer, or
/// undo the assistant without opening or switching the sidebar.
struct QuickPromptHUD: View {
    @Bindable var store: DocumentStore
    @Bindable var chats: AssistantChats
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private var session: AssistantSession { chats.current }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectionTitle: String? {
        let selected = store.selectedNodes
        guard !selected.isEmpty else { return nil }
        if selected.count == 1, let node = store.document.graph.node(selected.first!) {
            return store.title(for: node)
        }
        return "\(selected.count) selected"
    }

    /// Most recent checkpoint entry that can be undone directly from the HUD.
    private var undoableChanges: AssistantSession.Entry? {
        guard !session.isWorking else { return nil }
        guard let entry = session.entries.last(where: { $0.kind == .changes }),
              session.canUndo(entry)
        else { return nil }
        return entry
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Live status or quick undo bar when relevant.
            if session.isWorking {
                HStack(spacing: AssistantStyle.iconGap) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AssistantStyle.aiGradient)
                    AssistantShimmerText(text: session.status.isEmpty ? "Working…" : session.status)
                        .font(AssistantStyle.tiny)
                    Spacer(minLength: 6)
                    Button("Stop") { session.stop() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 4)
            } else if let entry = undoableChanges {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                    Text(entry.text)
                        .font(AssistantStyle.tiny)
                        .foregroundStyle(AssistantStyle.dim)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Button("Undo") { session.undoChanges(entry) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Undo the agent's last change")
                }
                .padding(.horizontal, 4)
            }

            // Pinned references and live selection context.
            let held = store.assistantReferences.compactMap { $0.chip(in: store) }
            if !held.isEmpty || selectionTitle != nil {
                FlowLayout(spacing: 5) {
                    if let title = selectionTitle {
                        HStack(spacing: 4) {
                            Image(systemName: "scope")
                                .font(AssistantStyle.rowIcon)
                                .foregroundStyle(AssistantStyle.dim)
                            Text(title)
                                .font(AssistantStyle.tiny)
                                .foregroundStyle(AssistantStyle.dim)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous))
                    }
                    ForEach(held) { chip in
                        AssistantChip(chip: chip, store: store) {
                            store.assistantReferences.removeAll { $0.id == chip.id }
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AssistantStyle.aiGradient)

                TextField(
                    session.waitingQuestion != nil ? "Type your answer…"
                        : session.isWorking ? "Steer or queue a follow-up…" : "Ask Tango to tweak or build…",
                    text: $draft
                )
                .textFieldStyle(.plain)
                .font(AssistantStyle.body)
                .focused($isFocused)
                .onSubmit(submit)
                .onKeyPress(.escape) {
                    dismiss()
                    return .handled
                }

                Toggle(isOn: Binding(
                    get: { session.fast },
                    set: { on in
                        session.fast = on
                        UserDefaults.standard.set(on, forKey: AssistantSettings.fastKey)
                    }
                )) {
                    Image(systemName: session.fast ? "bolt.fill" : "bolt")
                        .font(.system(size: 11, weight: .semibold))
                }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .foregroundStyle(session.fast ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                .help("Fast mode: quicker answers at a higher price")

                Button("Open in Sidebar", systemImage: "sidebar.left") {
                    if !draft.isEmpty {
                        session.draft = draft
                        draft = ""
                    }
                    store.sidebarMode = .assistant
                    store.showsSidebar = true
                    store.showsQuickPrompt = false
                    store.requestAssistantFocus()
                }
                .buttonStyle(AssistantIconButtonStyle(size: 24, iconSize: 12))
                .help("Open in the Agent sidebar")

                if session.isWorking, canSend {
                    Button(action: steer) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(.orange, in: .circle)
                    }
                    .buttonStyle(.plain)
                    .help(session.waitingQuestion != nil
                        ? "Steer: set the question aside, interrupt and redirect the current turn"
                        : "Steer: interrupt and redirect the current turn")
                }

                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(canSend ? .white : AssistantStyle.faint)
                        .frame(width: 24, height: 24)
                        .background(canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.raised), in: .circle)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(session.waitingQuestion != nil ? "Answer the question (Return)"
                    : session.isWorking ? "Queue follow-up (Return)" : "Send (Return)")

                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .buttonStyle(AssistantIconButtonStyle(size: 22, iconSize: 10))
                    .help("Close Quick Prompt (Esc)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 540)
        .glassEffect(.regular, in: .rect(cornerRadius: AssistantStyle.composerRadius, style: .continuous))
        .shadow(color: AssistantStyle.shadow, radius: 14, y: 6)
        .onAppear {
            isFocused = true
            session.warmUp()
        }
        .onChange(of: store.showsQuickPrompt) { _, shown in
            if shown { isFocused = true }
        }
    }

    private func submit() {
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

    private func dismiss() {
        store.showsQuickPrompt = false
    }
}

/// Subtle floating pill shown in the top-trailing corner of the workspace while an external
/// MCP agent is actively running a tool against the document.
struct AgentActivityBadge: View {
    let service: AgentService

    var body: some View {
        if let tool = service.activeTool {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(label(for: tool))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
            .padding(10)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
    }

    private func label(for tool: String) -> String {
        switch tool {
        case "edit_document": "Agent editing…"
        case "view_prototype", "interact_prototype", "compare_prototype": "Agent previewing…"
        case "create_variation", "apply_variation": "Agent exploring variation…"
        case "new_document": "Agent creating document…"
        default: "Agent running \(tool)…"
        }
    }
}
