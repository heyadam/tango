import AppKit
import SwiftUI

/// A team of agents in the chat: a card for each, with what its copy of the prototype
/// looks like now, what it is doing, and what to do with its work.
struct AgentTeamView: View {
    let team: AgentTeam
    @ObserveInjection private var inject

    private var rows: [[AgentRun]] {
        stride(from: 0, to: team.runs.count, by: 2).map { index in
            Array(team.runs[index..<min(index + 2, team.runs.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: AssistantStyle.iconGap) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(team.isWorking ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                    .frame(width: AssistantStyle.iconColumn)
                Text(title)
                    .font(AssistantStyle.small.weight(.medium))
                    .foregroundStyle(AssistantStyle.dim)
                Spacer(minLength: 4)
                if team.isWorking {
                    Button("Stop All") { team.stopAll() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Stop every agent. What each has built so far stays on its card.")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(row) { run in
                            AgentCard(team: team, run: run)
                                .frame(maxWidth: .infinity)
                        }
                        if row.count == 1, team.runs.count > 1 {
                            Color.clear
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            if team.chosen != nil, team.discardedCount > 0 {
                Text(team.discardedCount == 1 ? "The other variation was discarded." : "The other \(team.discardedCount) variations were discarded.")
                    .font(AssistantStyle.tiny)
                    .foregroundStyle(AssistantStyle.dim)
                    .padding(.leading, AssistantStyle.iconColumn + AssistantStyle.iconGap)
            }
            if team.mode == .variations, !team.isSettled, team.documentMoved, !team.isWorking {
                HStack(alignment: .top, spacing: AssistantStyle.iconGap) {
                    Image(systemName: "info.circle")
                        .font(AssistantStyle.rowIcon)
                        .foregroundStyle(AssistantStyle.dim)
                        .frame(width: AssistantStyle.iconColumn, height: 15)
                    Text("The document has changed since these began. Applying one replaces it; Undo brings it back.")
                        .font(AssistantStyle.tiny)
                        .foregroundStyle(AssistantStyle.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
        .enableInjection()
    }

    private var title: String {
        // Applied, it is the document only while the document is exactly what applying made:
        // undone or edited since, the team stays settled on it, but says it was earlier.
        if let chosen = team.chosenRun {
            return team.isApplied(chosen) ? "Applied \(chosen.name)" : "Applied \(chosen.name) earlier"
        }
        if team.isSettled {
            return team.discardedCount == 1 ? "1 variation discarded" : "\(team.discardedCount) variations discarded"
        }
        let count = team.runs.count
        let working = team.runs.count { $0.state == .working }
        if working > 0 {
            let what = team.mode == .parts ? "building parts" : "working"
            return count == 1 ? "1 agent \(what)" : "\(working) of \(count) agents \(what)"
        }
        if team.mode == .parts {
            return count == 1 ? "1 part ready" : "\(count) parts ready"
        }
        return count == 1 ? "1 variation ready" : "\(count) variations ready"
    }
}

private struct AgentCard: View {
    let team: AgentTeam
    let run: AgentRun
    @State private var isEnlarged = false
    @State private var isRefining = false
    @State private var refineText = ""
    @State private var isHovered = false

    private var applied: Bool { team.isApplied(run) }
    /// Whether its prototype has a place in the Viewer's row.
    private var inViewer: Bool { team.canShowInViewer(run) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // A variation runs in the Viewer, beside the others: its picture brings it back
            // there. A part has no slot, so its picture is only made larger.
            Button {
                if inViewer { team.showInViewer(run) } else { isEnlarged = true }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(AssistantStyle.previewWell)
                    picture
                        .padding(7)
                }
                .frame(height: 152)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) {
                    if isHovered, run.picture != nil {
                        Image(systemName: inViewer ? "play.rectangle.on.rectangle" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(4.5)
                            .background(.black.opacity(0.6), in: .circle)
                            .padding(6)
                            .transition(.opacity)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if applied {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 17, height: 17)
                            .background(.tint, in: .circle)
                            .padding(6)
                            .help("Applied to the document")
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(inViewer ? "Show this prototype in the Viewer, to try beside the others" : "Click to enlarge preview")
            .popover(isPresented: $isEnlarged, arrowEdge: .trailing) {
                popoverContent
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(run.name)
                    .font(AssistantStyle.small.weight(.semibold))
                    .foregroundStyle(AssistantStyle.text)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if run.state == .working {
                        ProgressView().controlSize(.mini)
                    } else if run.state == .failed {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    Text(status)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(AssistantStyle.micro)
                .foregroundStyle(run.state == .failed ? AnyShapeStyle(.orange) : AnyShapeStyle(AssistantStyle.dim))
                .help(run.state == .failed ? run.problem ?? "" : run.brief)
            }
            .padding(.horizontal, 2)

            actionBar
                .padding(.horizontal, 2)
        }
        .padding(7)
        .background(AssistantStyle.cardFill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                .strokeBorder(
                    applied
                        ? AnyShapeStyle(Color.accentColor.opacity(0.65))
                        : isHovered ? AnyShapeStyle(AssistantStyle.line) : AnyShapeStyle(AssistantStyle.subtleLine),
                    lineWidth: applied ? 1.5 : 1
                )
        }
        .shadow(color: AssistantStyle.shadow.opacity(isHovered ? 0.8 : 0.35), radius: isHovered ? 6 : 2, y: isHovered ? 2 : 1)
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
    }

    @ViewBuilder private var actionBar: some View {
        HStack(spacing: 5) {
            if run.state == .working {
                Button("Stop") { run.stop() }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Spacer(minLength: 0)
            } else if team.mode == .parts {
                if let part = team.parts[run.id] {
                    Label(part, systemImage: "square.on.square.dashed")
                        .font(AssistantStyle.micro)
                        .foregroundStyle(AssistantStyle.dim)
                        .lineLimit(1)
                        .help("Its part is the component “\(part)” in this document.")
                }
                Spacer(minLength: 0)
                Button("Open as New Document", systemImage: "arrow.up.forward.square") { team.open(run) }
                    .buttonStyle(AssistantIconButtonStyle(size: 20, iconSize: 11))
                    .help("Open this agent's prototype as a new document")
            } else {
                if team.isSettled {
                    // Settled, there is nothing left to apply: it is the document, or was.
                    if applied {
                        Label("Applied", systemImage: "checkmark")
                            .font(AssistantStyle.micro.weight(.semibold))
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 7)
                            .frame(height: 20)
                            .background(AssistantStyle.accentSoft, in: .capsule)
                    }
                } else if applied {
                    Label("Applied", systemImage: "checkmark")
                        .font(AssistantStyle.micro.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(AssistantStyle.accentSoft, in: .capsule)
                } else {
                    Button("Apply") { team.apply(run) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .disabled(!run.hasChanges)
                        .help("Put this agent's prototype in place of the document and discard the other variations. One Undo takes it back.")
                }
                Spacer(minLength: 0)
                // Applied, it is the document: there is no copy left to refine or open.
                if !team.isSettled {
                    Button("Refine", systemImage: "sparkles") { isRefining = true }
                        .buttonStyle(AssistantIconButtonStyle(size: 20, iconSize: 11))
                        .help("Send a quick refinement directly to this variation")
                        .popover(isPresented: $isRefining, arrowEdge: .trailing) {
                            refinePopover
                        }
                    Button("Open as New Document", systemImage: "arrow.up.forward.square") { team.open(run) }
                        .buttonStyle(AssistantIconButtonStyle(size: 20, iconSize: 11))
                        .help("Open this agent's prototype as a new document")
                }
            }
        }
    }

    private var refinePopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Refine “\(run.name)”")
                .font(AssistantStyle.small.weight(.semibold))
            HStack(spacing: 6) {
                TextField("Make the spacing tighter, warmer tint…", text: $refineText)
                    .textFieldStyle(.roundedBorder)
                    .font(AssistantStyle.small)
                    .frame(width: 240)
                    .onSubmit(sendRefine)
                Button("Send", action: sendRefine)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(refineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    private func sendRefine() {
        let prompt = refineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        refineText = ""
        isRefining = false
        Task { _ = await team.message(run, prompt) }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(run.name)
                    .font(.headline)
                Spacer(minLength: 8)
                if team.mode == .variations, run.state != .working, !team.isSettled || applied {
                    Button(applied ? "Applied" : "Apply") {
                        team.apply(run)
                        isEnlarged = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!run.hasChanges || applied)
                }
                if run.state != .working, !team.isSettled {
                    Button("Open") {
                        team.open(run)
                        isEnlarged = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            picture
                .frame(maxHeight: 500)
            if !run.summary.isEmpty {
                Text(run.summary)
                    .font(AssistantStyle.small)
                    .foregroundStyle(AssistantStyle.dim)
                    .frame(maxWidth: 320, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
    }

    @ViewBuilder private var picture: some View {
        if let data = run.picture, let image = AssistantImageCache.image(for: data) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(.rect(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(AssistantStyle.line, lineWidth: 0.75)
                }
                .shadow(color: AssistantStyle.shadow, radius: 4, y: 2)
        } else {
            VStack(spacing: 6) {
                if run.state == .working {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: 16))
                        .foregroundStyle(AssistantStyle.faint)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var status: String {
        if team.chosen == run.id { return applied ? "Now the document" : "No longer the document" }
        return switch run.state {
        case .working: run.session.status.isEmpty ? "Working…" : run.session.status
        case .done: run.hasChanges ? "Ready" : "No changes"
        case .failed: "Could not finish"
        case .stopped: "Stopped"
        }
    }
}
