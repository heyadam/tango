import Foundation
import PaperModel
import Testing
@testable import PaperEditor

/// Agents working at once, each on a private copy of the document, driven with a fake line each.
@Suite struct AssistantAgentsTests {
    /// A chat whose agents (and itself) each get a fake line, in the order they were made.
    private func make(_ store: DocumentStore = DocumentStore()) -> (AssistantSession, () -> [FakeTransport]) {
        var made: [FakeTransport] = []
        let session = AssistantSession(store: store) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        return (session, { made })
    }

    private func briefs(_ count: Int) -> [AgentTeam.Brief] {
        (1...count).map { AgentTeam.Brief(name: "Take \($0)", brief: "Direction \($0)") }
    }

    /// Plays an agent's model: one batch that adds a view, then its last words.
    private func build(_ transport: FakeTransport, view name: String, says words: String = "Built it.") {
        let operations: [[String: Any]] = [["op": "add_view", "kind": "view", "name": name]]
        transport.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document", "input": ["operations": operations]])
        transport.onMessage?(["type": "text", "delta": words])
        transport.onMessage?(["type": "done"])
    }

    @Test func eachAgentBuildsOnItsOwnCopyAndTheDocumentIsUntouched() async throws {
        let store = DocumentStore()
        let before = store.fullDocument
        let (lead, transports) = make(store)
        lead.effort = .high
        lead.fast = true
        let team = await lead.startTeam(briefs(2))
        #expect(team.runs.map(\.id) == ["agent-1", "agent-2"])
        #expect(team.runs.map(\.name) == ["Take 1", "Take 2"])
        #expect(lead.entries.last?.kind == .agents && lead.entries.last?.team === team)
        #expect(team.isWorking)

        // Each has a line of its own, set as the lead is, and was sent its brief.
        #expect(transports().count == 2)
        for (index, transport) in transports().enumerated() {
            #expect(transport.sent("start").first?["effort"] as? String == "high")
            #expect(transport.sent("start").first?["fast"] as? Bool == true)
            let text = try #require(transport.sent("user").first?["text"] as? String)
            #expect(text.contains("Direction \(index + 1)") && text.contains("one of 2 agents"))
        }

        build(transports()[0], view: "Red", says: "A red take.")
        #expect(team.runs[0].state == .done && team.runs[1].state == .working)
        #expect(team.runs[0].summary == "A red take." && team.runs[0].hasChanges)
        #expect(team.runs[0].store.document.screen.children.map(\.name) == ["Red"])
        #expect(team.runs[1].store.document.screen.children.isEmpty)
        #expect(store.fullDocument == before)
        #expect(team.runs[0].picture != nil)

        var finished = 0
        team.onIdle = { finished += 1 }
        build(transports()[1], view: "Blue")
        #expect(!team.isWorking && finished == 1)
        #expect(store.fullDocument == before)
    }

    @Test func applyingAnAgentsWorkIsOneUndoStep() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        let before = store.fullDocument
        let (lead, transports) = make(store)
        let team = await lead.startTeam(briefs(2))
        build(transports()[0], view: "Red")
        build(transports()[1], view: "Blue")

        undo.beginUndoGrouping()
        team.apply(team.runs[1])
        undo.endUndoGrouping()
        #expect(store.document.screen.children.map(\.name) == ["Blue"])
        #expect(team.applied == "agent-2" && !team.documentMoved)
        undo.undo()
        #expect(store.fullDocument == before)
        #expect(!undo.canUndo)
        undo.redo()
        #expect(store.document.screen.children.map(\.name) == ["Blue"])
    }

    @Test func stoppingTheLeadStopsItsAgentsAndClosingEndsTheirLines() async throws {
        let (lead, transports) = make()
        let team = await lead.startTeam(briefs(3))
        build(transports()[0], view: "Red")
        lead.stop()
        #expect(team.runs.map(\.state) == [.done, .stopped, .stopped])
        #expect(!team.isWorking)
        // What a stopped agent had built stays on its card; the finished one is not disturbed.
        #expect(!transports()[0].stopped)
        #expect(transports()[1].sent("interrupt").count == 1)

        lead.close()
        #expect(transports().allSatisfy { $0.stopped })
    }

    @Test func anAgentThatFailsSaysSoAndAFollowUpGoesOnFromItsCopy() async throws {
        let (lead, transports) = make()
        let team = await lead.startTeam(briefs(1))
        let run = team.runs[0]
        transports()[0].onMessage?(["type": "error", "message": "Overloaded."])
        transports()[0].onMessage?(["type": "done"])
        #expect(run.state == .failed && run.problem == "Overloaded.")

        await team.message(run, "Try again, in green")
        #expect(run.state == .working)
        #expect(transports()[0].sent("user").last?["text"] as? String == "Try again, in green")
        build(transports()[0], view: "Green")
        #expect(run.state == .done)
        #expect(run.store.document.screen.children.map(\.name) == ["Green"])
    }

    @Test func aTeamHasAtMostSixAgentsAndTheirNumbersGoOnThroughTheChat() async throws {
        let (lead, transports) = make()
        let first = await lead.startTeam(briefs(9))
        #expect(first.runs.count == AgentTeam.most && transports().count == 6)
        let second = await lead.startTeam([AgentTeam.Brief(name: "", brief: "One more")])
        #expect(second.runs.map(\.id) == ["agent-7"] && second.runs[0].name == "Agent 7")
        #expect(lead.agent("agent-7")?.team === second && lead.agent("agent-2")?.team === first)
        #expect(lead.agent("agent-99") == nil)
        lead.newChat()
        #expect(lead.teams.isEmpty && transports().allSatisfy { $0.stopped })
    }
}
