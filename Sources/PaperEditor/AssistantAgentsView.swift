import AppKit
import SwiftUI

/// A team of agents in the chat: a card for each, with what its copy of the prototype
/// looks like now, what it is doing, and what to do with its work.
struct AgentTeamView: View {
    let team: AgentTeam

    private let columns = [GridItem(.adaptive(minimum: 120), spacing: AssistantStyle.iconGap, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantStyle.iconGap) {
            AssistantRow(symbol: "person.2") {
                Text(title)
                Spacer(minLength: 4)
                if team.isWorking {
                    Button("Stop All") { team.stopAll() }
                        .buttonStyle(.link)
                        .help("Stop every agent. What each has built so far stays on its card.")
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: AssistantStyle.iconGap) {
                ForEach(team.runs) { run in
                    AgentCard(team: team, run: run)
                }
            }
            if team.mode == .variations, team.documentMoved, !team.isWorking {
                AssistantRow(symbol: "info.circle") {
                    Text("The document has changed since these began. Applying one replaces it; Undo brings it back.")
                }
            }
        }
    }

    private var title: String {
        let count = team.runs.count
        let working = team.runs.count { $0.state == .working }
        let agents = count == 1 ? "1 agent" : "\(count) agents"
        let what = team.mode == .parts ? "building parts" : "working on private copies"
        return working > 0 ? "\(agents), \(working) \(what)" : "\(agents) finished"
    }
}

private struct AgentCard: View {
    let team: AgentTeam
    let run: AgentRun
    @State private var isEnlarged = false

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantStyle.lineSpacing) {
            Button { isEnlarged = true } label: { picture.frame(height: 150).frame(maxWidth: .infinity) }
                .buttonStyle(.plain)
                .help("Click to enlarge")
                .popover(isPresented: $isEnlarged, arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: AssistantStyle.inset) {
                        picture.frame(maxHeight: 520)
                        if !run.summary.isEmpty {
                            Text(run.summary).font(AssistantStyle.small).frame(maxWidth: 320, alignment: .leading)
                        }
                    }
                    .padding(AssistantStyle.inset)
                }
            HStack(spacing: 4) {
                Text(run.name).font(AssistantStyle.small).lineLimit(1)
                if team.applied == run.id {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).help("Applied to the document")
                }
            }
            HStack(spacing: 4) {
                if run.state == .working { ProgressView().controlSize(.mini) }
                Text(status).lineLimit(2).truncationMode(.middle)
            }
            .font(AssistantStyle.tiny)
            .foregroundStyle(run.state == .failed ? AnyShapeStyle(.orange) : AnyShapeStyle(AssistantStyle.dim))
            .help(run.state == .failed ? run.problem ?? "" : run.brief)
            HStack(spacing: AssistantStyle.iconGap) {
                if run.state == .working {
                    Button("Stop") { run.stop() }
                } else if team.mode == .parts {
                    if let part = team.parts[run.id] {
                        Label(part, systemImage: "square.on.square.dashed")
                            .foregroundStyle(AssistantStyle.dim)
                            .lineLimit(1)
                            .help("Its part is the component “\(part)” in this document.")
                    }
                } else {
                    Button("Apply") { team.apply(run) }
                        .disabled(!run.hasChanges || team.applied == run.id)
                        .help("Put this agent's prototype in place of the document. One Undo takes it back.")
                }
                if run.state != .working {
                    Button("Open") { team.open(run) }
                        .help("Open this agent's prototype as a new document")
                }
            }
            .buttonStyle(.link)
            .font(AssistantStyle.tiny)
        }
        .padding(AssistantStyle.lineSpacing)
        .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.radius))
    }

    @ViewBuilder private var picture: some View {
        if let data = run.picture, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(.rect(cornerRadius: AssistantStyle.smallRadius))
        } else {
            RoundedRectangle(cornerRadius: AssistantStyle.smallRadius).fill(AssistantStyle.raised)
        }
    }

    private var status: String {
        switch run.state {
        case .working: run.session.status.isEmpty ? "Working…" : run.session.status
        case .done: run.hasChanges ? "Done" : "Done, changed nothing"
        case .failed: "Could not finish"
        case .stopped: "Stopped"
        }
    }
}
