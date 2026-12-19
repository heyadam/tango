import AppKit
import Foundation
import PaperFixtures
import PaperGallery
import PaperEngine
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

/// The lead of a chat handing work to agents through its tools.
@Suite struct AssistantLeadTests {
    /// A chat that may lead agents; lines in the order they were made, the lead's first.
    private func make(_ store: DocumentStore = DocumentStore(), agents: Bool = true) -> (AssistantSession, () -> [FakeTransport]) {
        var made: [FakeTransport] = []
        let session = AssistantSession(store: store) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        session.agents = agents
        return (session, { made })
    }

    private func build(_ transport: FakeTransport, view name: String, says words: String) {
        let operations: [[String: Any]] = [["op": "add_view", "kind": "view", "name": name]]
        transport.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document", "input": ["operations": operations]])
        transport.onMessage?(["type": "text", "delta": words])
        transport.onMessage?(["type": "done"])
    }

    private func runAgents(_ lead: FakeTransport, _ names: [String], call: String = "call-1") {
        let agents = names.map { ["name": $0, "brief": "Make it \($0.lowercased())."] }
        lead.onMessage?(["type": "tool_call", "id": call, "name": "run_agents", "input": ["agents": agents]])
    }

    @Test func aLeadIsToldItsToolsOnlyWhenItMayLead() async throws {
        let (lead, transports) = make()
        await lead.send("Hi")
        let start = try #require(transports()[0].sent("start").first)
        #expect(start["agents"] as? Bool == true)
        #expect((start["systemPrompt"] as? String)?.contains("# Agents") == true)
        let tools = ProcessTransport.outgoing(start, apiKey: nil)["tools"] as? [[String: Any]] ?? []
        #expect(tools.map { $0["name"] as? String } == ["get_document", "edit_document", "view_prototype", "interact_prototype", "inspect_prototype", "profile_scene", "capture_debug_view", "inspect_material", "compare_render_quality", "undo", "redo", "record_prototype", "ask_user", "run_agents", "message_agent", "adopt_agent"])

        let (plain, others) = make(agents: false)
        await plain.send("Hi")
        let plainStart = try #require(others()[0].sent("start").first)
        #expect(plainStart["agents"] == nil && (plainStart["systemPrompt"] as? String)?.contains("# Agents") == false)
        #expect((ProcessTransport.outgoing(plainStart, apiKey: nil)["tools"] as? [[String: Any]])?.count == 13)
        // Asked for by a model that was never given it, the call is refused like any unknown tool.
        others()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": [["name": "A", "brief": "B"]]]])
        #expect(plain.teams.isEmpty)
        #expect(others()[0].sent("tool_result").first?["isError"] as? Bool == true)

        // The other line's requests carry them too, and nobody else's.
        let config = ChatTransport.Config(name: "OpenAI", base: URL(string: "https://api.openai.com/v1")!, key: "k", model: "m")
        func names(_ agents: Bool) throws -> [String] {
            let request = ChatRequest.build(config, effort: nil, agents: agents, system: "", messages: [])
            let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            return (body["tools"] as? [[String: Any]] ?? []).compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        }
        #expect(try names(true).suffix(3) == ["run_agents", "message_agent", "adopt_agent"])
        #expect(try names(false).count == 12)
    }

    @Test func runAgentsAnswersOnlyWhenEveryAgentHasFinished() async throws {
        let store = DocumentStore()
        let before = store.fullDocument
        let (lead, transports) = make(store)
        await lead.send("Give me two takes")
        runAgents(transports()[0], ["Bold", "Calm"])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        #expect(lead.isWorking && lead.status == "2 agents are working…")
        #expect(transports()[0].sent("tool_result").isEmpty)

        build(transports()[1], view: "Bold", says: "A bold take.")
        #expect(transports()[0].sent("tool_result").isEmpty)
        build(transports()[2], view: "Calm", says: "A calm take.")
        let result = try #require(transports()[0].sent("tool_result").first)
        #expect(result["id"] as? String == "call-1" && result["isError"] as? Bool == false)
        let text = try #require(result["text"] as? String)
        #expect(text.contains("agent-1 \"Bold\": done. Picture 1.") && text.contains("A bold take."))
        #expect(text.contains("agent-2 \"Calm\": done. Picture 2.") && text.contains("A calm take."))
        #expect((result["images"] as? [String])?.count == 2)
        // The document is the person's until one is adopted or applied.
        #expect(store.fullDocument == before)
        #expect(lead.entries.map(\.kind) == [.user, .agents, .action])
        #expect(lead.entries.last?.text == "2 of 2 agents finished")
    }

    @Test func aFollowUpGoesToOneAgentAndAdoptingJoinsTheAnswersUndoStep() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        let before = store.fullDocument
        let (lead, transports) = make(store)
        await lead.send("Pick the best of two")
        undo.beginUndoGrouping()
        runAgents(transports()[0], ["Bold", "Calm"])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        build(transports()[1], view: "Bold", says: "Bold.")
        build(transports()[2], view: "Calm", says: "Calm.")

        // Still working, an agent takes no follow-up; one that has finished does.
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "message_agent", "input": ["id": "agent-2", "message": "Add a header"]])
        await eventually { transports()[2].sent("user").count == 2 }
        #expect(transports()[2].sent("user").last?["text"] as? String == "Add a header")
        #expect(transports()[0].sent("tool_result").count == 1)
        transports()[0].onMessage?(["type": "tool_call", "id": "call-3", "name": "adopt_agent", "input": ["id": "agent-2"]])
        #expect(transports()[0].sent("tool_result").last?["isError"] as? Bool == true)
        build(transports()[2], view: "Header", says: "Added a header.")
        let followed = try #require(transports()[0].sent("tool_result").first { $0["id"] as? String == "call-2" })
        #expect((followed["text"] as? String)?.contains("Added a header.") == true)
        #expect((followed["text"] as? String)?.contains("agent-1") == false)

        transports()[0].onMessage?(["type": "tool_call", "id": "call-4", "name": "adopt_agent", "input": ["id": "agent-2"]])
        #expect(store.document.screen.children.map(\.name) == ["Calm", "Header"])
        #expect(transports()[0].sent("tool_result").last?["isError"] as? Bool == false)
        transports()[0].onMessage?(["type": "tool_call", "id": "call-5", "name": "adopt_agent", "input": ["id": "agent-9"]])
        #expect(transports()[0].sent("tool_result").last?["isError"] as? Bool == true)
        transports()[0].onMessage?(["type": "done"])
        undo.endUndoGrouping()

        #expect(lead.entries.last?.kind == .changes)
        undo.undo()
        #expect(store.fullDocument == before && !undo.canUndo)
    }

    @Test func stoppingTheLeadAnswersTheCallAndStopsTheAgents() async throws {
        let (lead, transports) = make()
        await lead.send("Two takes")
        runAgents(transports()[0], ["Bold", "Calm"])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        build(transports()[1], view: "Bold", says: "Bold.")
        lead.stop()
        let result = try #require(transports()[0].sent("tool_result").first)
        #expect((result["text"] as? String)?.contains("agent-2 \"Calm\": stopped") == true)
        #expect(transports()[0].sent.last?["type"] as? String == "interrupt")
        #expect(lead.teams[0].runs.map(\.state) == [.done, .stopped])
    }

    @Test func askingForVariationsTellsTheLeadToFanOutOnce() async throws {
        let (lead, transports) = make()
        lead.variations = 4
        await lead.send("A sign-in screen")
        let first = try #require(transports()[0].sent("user").first?["text"] as? String)
        #expect(first.hasPrefix("[The person asked for 4 variations of this: call run_agents with 4 agents"))
        #expect(first.hasSuffix("A sign-in screen"))
        // The chat shows what the person typed, and the next message asks for none.
        #expect(lead.entries.first?.text == "A sign-in screen" && lead.variations == 0)
        transports()[0].onMessage?(["type": "done"])
        await lead.send("Thanks")
        #expect(transports()[0].sent("user").last?["text"] as? String == "Thanks")

        let (plain, others) = make(agents: false)
        plain.variations = 4
        await plain.send("A sign-in screen")
        let plainFirst = try #require(others()[0].sent("user").first?["text"] as? String)
        #expect(!plainFirst.contains("run_agents"))
        #expect(plainFirst.hasSuffix("A sign-in screen"))
    }

    @Test func multiAgentIsSettledWhenAChatStarts() async {
        let chats = AssistantChats(store: DocumentStore(), agents: true) { FakeTransport() }
        let first = chats.current
        #expect(first.agents)
        chats.setAgents(false)
        #expect(chats.chats.count == 1 && !first.agents)
        await first.send("Hi")
        chats.setAgents(true)
        #expect(chats.chats.count == 2 && !first.agents && chats.current.agents)
        #expect(chats.newChat() === chats.current)
    }

    // MARK: Settling on a variation

    /// A lead whose two agents have each built a take, its own answer still open.
    private func twoTakes(_ store: DocumentStore) async throws -> (AssistantSession, () -> [FakeTransport], AgentTeam) {
        let (lead, transports) = make(store)
        await lead.send("Give me two takes")
        runAgents(transports()[0], ["Bold", "Calm"])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        build(transports()[1], view: "Bold", says: "Bold.")
        build(transports()[2], view: "Calm", says: "Calm.")
        return (lead, transports, try #require(lead.teams.first))
    }

    @Test func applyingAVariationSettlesOnItAndTheLeadIsToldWithTheNextMessage() async throws {
        let store = DocumentStore()
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "text", "delta": "Two takes."])
        transports()[0].onMessage?(["type": "done"])
        #expect(store.viewerDeck.slots.count == 2)

        team.apply(team.runs[1])
        #expect(store.document.screen.children.map(\.name) == ["Calm"])
        // It is the document now. The other is gone, and so are both agents and their
        // places in the Viewer.
        #expect(team.isSettled && team.chosen == "agent-2" && team.runs.map(\.id) == ["agent-2"] && team.discardedCount == 1)
        #expect(team.isApplied(team.runs[0]))
        #expect(lead.teams.isEmpty && store.viewerDeck.slots.isEmpty)
        #expect(transports()[1].stopped && transports()[2].stopped)
        // Applying again, or the other, does nothing.
        let applied = store.fullDocument
        team.apply(team.runs[0])
        #expect(store.fullDocument == applied)

        // The next message says which was applied, not that the designer edited by hand.
        await lead.send("Make the title bigger")
        let text = try #require(transports()[0].sent("user").last?["text"] as? String)
        #expect(text.contains("The person applied Calm (agent-2)") && text.contains("discarded"))
        #expect(text.contains("Calm") && !text.contains("the designer"))
        #expect(text.hasSuffix("Make the title bigger"))

        // What the lead asks of an agent that is gone is refused, with why.
        for (call, tool, input) in [
            ("call-2", "message_agent", ["id": "agent-1", "message": "More"]), ("call-3", "adopt_agent", ["id": "agent-1"]),
            ("call-4", "message_agent", ["id": "agent-2", "message": "More"]),
        ] {
            transports()[0].onMessage?(["type": "tool_call", "id": call, "name": tool, "input": input])
            let refused = try #require(transports()[0].sent("tool_result").last)
            #expect(refused["id"] as? String == call && refused["isError"] as? Bool == true)
            #expect((refused["text"] as? String)?.contains("Calm (agent-2) was applied") == true)
        }
        #expect(store.fullDocument == applied && transports().count == 3)
        transports()[0].onMessage?(["type": "done"])

        // Said once.
        await lead.send("And rounder")
        #expect((transports()[0].sent("user").last?["text"] as? String)?.contains("The person applied") == false)
    }

    @Test func undoingAnAppliedVariationBringsBackTheDocumentAndNotTheVariations() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        let before = store.fullDocument
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "done"])
        undo.beginUndoGrouping()
        team.apply(team.runs[0])
        undo.endUndoGrouping()
        #expect(store.document.screen.children.map(\.name) == ["Bold"])
        undo.undo()
        #expect(store.fullDocument == before)
        #expect(team.isSettled && lead.teams.isEmpty && store.viewerDeck.slots.isEmpty)
        await lead.send("Start over, simpler")
        let text = try #require(transports()[0].sent("user").last?["text"] as? String)
        #expect(text.contains("took it back with Undo") && !text.contains("the designer"))
    }

    @Test func applyingWhileOthersStillWorkAnswersTheLeadsCall() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        await lead.send("Give me two takes")
        runAgents(transports()[0], ["Bold", "Calm"])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        build(transports()[1], view: "Bold", says: "Bold.")
        #expect(transports()[0].sent("tool_result").isEmpty)
        let team = try #require(lead.teams.first)
        team.apply(team.runs[0])
        // The one still working is stopped, and the call the lead was waiting on says what happened.
        let result = try #require(transports()[0].sent("tool_result").first)
        #expect(result["id"] as? String == "call-1" && result["isError"] as? Bool == false)
        #expect((result["text"] as? String)?.contains("The person applied Bold (agent-1) without waiting") == true)
        #expect(transports()[0].sent("tool_result").count == 1 && lead.isWorking && lead.teams.isEmpty)
        #expect(store.document.screen.children.map(\.name) == ["Bold"] && team.discardedCount == 1)
        transports()[0].onMessage?(["type": "done"])
        // Told already, it is not told again.
        await lead.send("Next")
        #expect((transports()[0].sent("user").last?["text"] as? String)?.contains("The person applied") == false)
    }

    @Test func adoptingAVariationDiscardsTheRest() async throws {
        let store = DocumentStore()
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "adopt_agent", "input": ["id": "agent-1"]])
        let adopted = try #require(transports()[0].sent("tool_result").last)
        #expect(adopted["isError"] as? Bool == false && (adopted["text"] as? String)?.contains("other variations are discarded") == true)
        #expect(store.document.screen.children.map(\.name) == ["Bold"])
        #expect(team.chosen == "agent-1" && lead.teams.isEmpty && store.viewerDeck.slots.isEmpty)
        transports()[0].onMessage?(["type": "tool_call", "id": "call-3", "name": "message_agent", "input": ["id": "agent-2", "message": "More"]])
        #expect(transports()[0].sent("tool_result").last?["isError"] as? Bool == true)
        transports()[0].onMessage?(["type": "done"])
        // The lead did it itself: there is nothing to tell it.
        await lead.send("Next")
        #expect((transports()[0].sent("user").last?["text"] as? String)?.contains("The person applied") == false)
    }

    @Test func applyingOneDiscardsEarlierTeamsOfVariationsToo() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        let first = await lead.startTeam([AgentTeam.Brief(name: "Old", brief: "x"), AgentTeam.Brief(name: "Older", brief: "y")])
        let second = await lead.startTeam([AgentTeam.Brief(name: "New", brief: "z")])
        build(transports()[2], view: "New", says: "New.")
        second.apply(second.runs[0])
        #expect(first.isSettled && first.chosen == nil && first.runs.isEmpty && first.discardedCount == 2)
        #expect(lead.teams.isEmpty && transports().allSatisfy(\.stopped))
        #expect(lead.agent("agent-1") == nil && lead.agent("agent-3") == nil)
    }

    /// The person adds a view by hand, as one undo step when there is undo.
    private func designerAdds(_ name: String, to store: DocumentStore) {
        store.undoManager?.beginUndoGrouping()
        _ = AssistantToolbox(store: store).call("edit_document", input: ["operations": [["op": "add_view", "kind": "view", "name": name]]])
        store.undoManager?.endUndoGrouping()
    }

    private func undoable() -> (DocumentStore, UndoManager) {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        return (store, undo)
    }

    @Test func applyingWhileTheLeadIsMidAnswerTellsItWithItsNextResult() async throws {
        let store = DocumentStore()
        let (lead, transports, team) = try await twoTakes(store)
        // The lead's call was answered; it goes on with its answer, and the person applies one.
        #expect(transports()[0].sent("tool_result").count == 1 && lead.isWorking)
        team.apply(team.runs[1])
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "get_document", "input": [:]])
        let told = try #require(transports()[0].sent("tool_result").last)
        #expect(told["id"] as? String == "call-2")
        #expect((told["text"] as? String)?.contains("The person applied Calm (agent-2): its prototype is the document now") == true)
        // Said once: neither the next result nor the next message says it again.
        transports()[0].onMessage?(["type": "tool_call", "id": "call-3", "name": "get_document", "input": [:]])
        #expect((transports()[0].sent("tool_result").last?["text"] as? String)?.contains("The person applied") == false)
        transports()[0].onMessage?(["type": "done"])
        await lead.send("Next")
        #expect((transports()[0].sent("user").last?["text"] as? String)?.contains("The person applied") == false)
    }

    @Test func undoneAndThenEditedTheNoteSaysOnlyThatTheDocumentHasChanged() async throws {
        let (store, undo) = undoable()
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "done"])
        undo.beginUndoGrouping()
        team.apply(team.runs[0])
        undo.endUndoGrouping()
        undo.undo()
        designerAdds("Mine", to: store)
        await lead.send("Go on")
        let text = try #require(transports()[0].sent("user").last?["text"] as? String)
        #expect(text.contains("The person applied Bold (agent-1) earlier, and the document has changed since"))
        #expect(text.contains("Call get_document before editing"))
        #expect(!text.contains("its prototype is the document now") && !text.contains("the designer"))
    }

    @Test func appliedAndThenEditedTheCardAndTheNoteNoLongerSayItIsTheDocument() async throws {
        let store = DocumentStore()
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "done"])
        team.apply(team.runs[0])
        let chosen = try #require(team.chosenRun)
        #expect(team.isApplied(chosen) && team.applied == "agent-1")
        designerAdds("Mine", to: store)
        // Still settled on it, with nothing left to apply, but no longer the document.
        #expect(team.isSettled && team.chosen == "agent-1" && team.applied == nil && !team.isApplied(chosen))
        await lead.send("Go on")
        let text = try #require(transports()[0].sent("user").last?["text"] as? String)
        #expect(text.contains("The person applied Bold (agent-1) earlier, and the document has changed since"))
        #expect(!text.contains("the designer"))
    }

    @Test func undoingTheApplyStillTellsWhatTheDesignerEditedBeforeIt() async throws {
        let (store, undo) = undoable()
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "done"])
        designerAdds("Mine", to: store)
        undo.beginUndoGrouping()
        team.apply(team.runs[0])
        undo.endUndoGrouping()
        undo.undo()
        #expect(store.document.screen.children.map(\.name) == ["Mine"])
        await lead.send("Go on")
        let text = try #require(transports()[0].sent("user").last?["text"] as? String)
        #expect(text.contains("took it back with Undo"))
        #expect(text.contains("the designer edited the prototype") && text.contains("Mine"))
    }

    @Test func applyingFromOneTeamAnswersTheCallANewerTeamIsWaitingOn() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        await lead.send("Takes")
        runAgents(transports()[0], ["Old"])
        await eventually { transports().count == 2 && transports()[1].sent("user").count == 1 }
        build(transports()[1], view: "Old", says: "Old.")
        #expect(transports()[0].sent("tool_result").count == 1)
        runAgents(transports()[0], ["New"], call: "call-2")
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        let old = try #require(lead.teams.first)
        let newer = try #require(lead.teams.last)
        old.apply(old.runs[0])
        // The newer team's call is told what was applied, not merely that its agent stopped.
        let result = try #require(transports()[0].sent("tool_result").last)
        #expect(result["id"] as? String == "call-2" && result["isError"] as? Bool == false)
        let text = try #require(result["text"] as? String)
        #expect(text.contains("Old (agent-1), a variation of another set, was applied") && !text.contains("stopped"))
        #expect(newer.isSettled && newer.discardedCount == 1 && lead.teams.isEmpty)
        transports()[0].onMessage?(["type": "done"])
        // Told already, it is not told again.
        await lead.send("Next")
        #expect((transports()[0].sent("user").last?["text"] as? String)?.contains("was applied") == false)
    }

    @Test func applyingOneOfTheChatsVariationsClearsAnOutsideAgentsVariations() async throws {
        let store = DocumentStore()
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "done"])
        let outside = AgentVariationStore()
        _ = try outside.create(title: "Warm", in: store)
        #expect(store.viewerDeck.slots.count == 3)
        team.apply(team.runs[0])
        #expect(outside.list(for: store).isEmpty && store.viewerDeck.slots.isEmpty && lead.teams.isEmpty)
        #expect(throws: AgentVariationStore.Problem.self) { try outside.apply("var-1") }
    }

    @Test func applyingAnOutsideAgentsVariationDiscardsTheChatsVariations() async throws {
        let store = DocumentStore()
        let (lead, transports, team) = try await twoTakes(store)
        transports()[0].onMessage?(["type": "done"])
        let outside = AgentVariationStore()
        let warm = try outside.create(title: "Warm", in: store)
        _ = AssistantToolbox(store: warm.store).call("edit_document", input: ["operations": [["op": "add_view", "kind": "view", "name": "Warm"]]])
        try outside.apply(warm.id)
        #expect(store.document.screen.children.map(\.name) == ["Warm"])
        #expect(team.isSettled && team.chosen == nil && team.runs.isEmpty && team.discardedCount == 2)
        #expect(lead.teams.isEmpty && store.viewerDeck.slots.isEmpty && transports()[1...].allSatisfy(\.stopped))
        await lead.send("Next")
        let text = try #require(transports()[0].sent("user").last?["text"] as? String)
        #expect(text.contains("\"Warm\", a variation an outside agent made, was applied in place of your variations"))
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "message_agent", "input": ["id": "agent-1", "message": "More"]])
        let refused = try #require(transports()[0].sent("tool_result").last)
        #expect(refused["isError"] as? Bool == true && (refused["text"] as? String)?.contains("was discarded when \"Warm\"") == true)
    }

    @Test func aTeamOfPartsIsNotSettledByApplyOrAdopt() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        await lead.send("Build it in parts")
        let team = await lead.startTeam([AgentTeam.Brief(name: "Bar", brief: "x"), AgentTeam.Brief(name: "Chart", brief: "y")], mode: .parts)
        build(transports()[1], view: "Bar", says: "Bar.")
        build(transports()[2], view: "Chart", says: "Chart.")
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "adopt_agent", "input": ["id": "agent-1"]])
        let adopted = try #require(transports()[0].sent("tool_result").last)
        #expect(adopted["isError"] as? Bool == false && (adopted["text"] as? String)?.contains("discarded") == false)
        #expect(!team.isSettled && team.chosen == nil && team.runs.count == 2 && lead.teams == [team])
        team.apply(team.runs[1])
        #expect(!team.isSettled && team.runs.count == 2 && lead.teams == [team])
        #expect(lead.agent("agent-1") != nil && lead.agent("agent-2") != nil)
    }

    @Test func applyingAVariationInTheViewerLeavesATeamOfPartsAlone() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        let parts = await lead.startTeam([AgentTeam.Brief(name: "Bar", brief: "x"), AgentTeam.Brief(name: "Chart", brief: "y")], mode: .parts)
        let takes = await lead.startTeam([AgentTeam.Brief(name: "Bold", brief: "z"), AgentTeam.Brief(name: "Calm", brief: "w")])
        for (index, name) in ["Bar", "Chart", "Bold", "Calm"].enumerated() { build(transports()[index], view: name, says: "\(name).") }
        let slot = try #require(store.viewerDeck.slots.first)
        #expect(store.viewerDeck.slots.count == 2 && slot.action?.isEnabled() == true)
        slot.action?.run()
        #expect(takes.isSettled && takes.chosen == "agent-3")
        #expect(!parts.isSettled && parts.runs.count == 2 && lead.teams == [parts])
        #expect(!transports()[0].stopped && !transports()[1].stopped)
    }
}

/// A build split into parts: each agent's piece comes back as a component.
@Suite struct AssistantPartsTests {
    private func make(_ store: DocumentStore) -> (AssistantSession, () -> [FakeTransport]) {
        var made: [FakeTransport] = []
        let session = AssistantSession(store: store) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        session.agents = true
        return (session, { made })
    }

    /// Plays an agent that builds a part: a view with a child, and a tap on the child that
    /// counts, so the part has patches and a cable of its own.
    private func buildPart(_ transport: FakeTransport, named name: String, done: Bool = true) {
        let operations: [[String: Any]] = [
            ["op": "add_view", "kind": "view", "name": name, "ref": "part", "properties": ["size": ["width": 200, "height": 80]]],
            ["op": "add_view", "kind": "view", "name": "Knob", "ref": "knob", "parent": "part"],
            ["op": "add_patch", "kind": "interaction", "ref": "touch", "view": "knob"],
            ["op": "add_patch", "kind": "counter", "ref": "count"],
            ["op": "connect", "from": "touch", "output": "tap", "to": "count", "input": "increase"],
        ]
        transport.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document", "input": ["operations": operations]])
        if done {
            transport.onMessage?(["type": "text", "delta": "Built \(name)."])
            transport.onMessage?(["type": "done"])
        }
    }

    @Test func eachPartComesBackAsAComponentTheLeadCanPlace() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        let before = store.fullDocument
        let (lead, transports) = make(store)
        await lead.send("Build a player")
        undo.beginUndoGrouping()
        let agents = [["name": "Player Bar", "brief": "The bar."], ["name": "Volume", "brief": "The slider."], ["name": "Idle", "brief": "Nothing."]]
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": agents, "mode": "parts"]])
        await eventually { transports().count == 4 && transports()[3].sent("user").count == 1 }
        let team = try #require(lead.teams.first)
        #expect(team.mode == .parts)
        let told = try #require(transports()[1].sent("user").first?["text"] as? String)
        #expect(told.contains("one view named \"Player Bar\"") && told.contains("The bar."))

        buildPart(transports()[1], named: "Player Bar")
        buildPart(transports()[2], named: "Volume")
        // Nothing arrives until all have finished, and one that built nothing hands nothing over.
        #expect(store.fullDocument == before)
        transports()[3].onMessage?(["type": "text", "delta": "Nothing to do."])
        transports()[3].onMessage?(["type": "done"])

        #expect(store.fullDocument.components.map(\.name) == ["Player Bar", "Volume"])
        // The person's views are as they were: the lead places the parts.
        #expect(store.fullDocument.screen == before.screen)
        let bar = try #require(store.fullDocument.components.first)
        #expect(bar.root.flattened.contains { $0.name == "Knob" })
        #expect(bar.graph.patches.map(\.kind).sorted() == ["counter", "interaction"] && bar.graph.connections.count == 1)
        #expect(team.parts == ["agent-1": "Player Bar", "agent-2": "Volume"])

        let result = try #require(transports()[0].sent("tool_result").first)
        let text = try #require(result["text"] as? String)
        #expect(text.contains("Its part is now the component \"Player Bar\" in the document: place it with insert_component."))
        #expect(text.contains("agent-3 \"Idle\": done, changed nothing") && text.contains("Its part was not added to the document: it added no view."))

        // The lead places one, and the whole answer is undone together from the chat.
        let place: [[String: Any]] = [["op": "insert_component", "component": "Player Bar"]]
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "edit_document", "input": ["operations": place]])
        #expect(transports()[0].sent("tool_result").last?["isError"] as? Bool == false)
        #expect(store.document.screen.children.map(\.name) == ["Player Bar"])
        transports()[0].onMessage?(["type": "done"])
        undo.endUndoGrouping()
        let changes = try #require(lead.entries.last)
        #expect(changes.kind == .changes && changes.changes?.before == before)
        undo.undo()
        #expect(store.fullDocument == before)

        // What it placed runs: the part's patches came along.
        undo.redo()
        #expect(ViewerSnapshot.png(of: store.runtimeDocument, assets: store.assets, registry: store.registry) != nil)
    }

    @Test func aPartNamedLikeAComponentThatIsThereIsRenamedAndAFailedAgentHandsNothingOver() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        let first = await lead.startTeam([AgentTeam.Brief(name: "Card", brief: "A card.")], mode: .parts)
        buildPart(transports()[0], named: "Card")
        #expect(try first.merge(first.runs[0]) == "Card")
        // Asked again, it is the same component, not a second copy.
        #expect(try first.merge(first.runs[0]) == "Card")
        #expect(store.fullDocument.components.count == 1)

        let second = await lead.startTeam([
            AgentTeam.Brief(name: "Card", brief: "Another card."), AgentTeam.Brief(name: "Chart", brief: "A chart."),
        ], mode: .parts)
        buildPart(transports()[1], named: "Card")
        buildPart(transports()[2], named: "Chart", done: false)
        transports()[2].onMessage?(["type": "error", "message": "Overloaded."])
        transports()[2].onMessage?(["type": "done"])
        #expect(second.runs.map(\.state) == [.done, .failed])
        #expect(try second.merge(second.runs[0]) == "Card 2")
        #expect(store.fullDocument.components.map(\.name) == ["Card", "Card 2"])
        #expect(throws: AgentTeam.MergeProblem.self) {
            try AgentTeam(parent: store, lead: lead, briefs: [AgentTeam.Brief(name: "Empty", brief: "x")], mode: .parts)
                .merge(AgentTeam(parent: store, lead: lead, briefs: [AgentTeam.Brief(name: "Empty", brief: "x")]).runs[0])
        }
    }
}

/// What a review of the agents found, pinned.
@Suite struct AssistantAgentsHardeningTests {
    private func make(_ store: DocumentStore = DocumentStore()) -> (AssistantSession, () -> [FakeTransport]) {
        var made: [FakeTransport] = []
        let session = AssistantSession(store: store) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        session.agents = true
        return (session, { made })
    }

    private func edit(_ transport: FakeTransport, _ operations: [[String: Any]], call: String = "call-1", done: Bool = true) {
        transport.onMessage?(["type": "tool_call", "id": call, "name": "edit_document", "input": ["operations": operations]])
        if done {
            transport.onMessage?(["type": "text", "delta": "Done."])
            transport.onMessage?(["type": "done"])
        }
    }

    private func add(_ name: String) -> [[String: Any]] { [["op": "add_view", "kind": "view", "name": name]] }

    @Test func applyingKeepsFilesTheDocumentGainedSinceAndUndoStillFindsThem() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        let (lead, transports) = make(store)
        let team = await lead.startTeam([AgentTeam.Brief(name: "Take", brief: "x")])
        // The agent brings a file of its own; meanwhile the person imports one, and another
        // under the very name the agent used.
        team.runs[0].store.addAsset(Data("agent".utf8), named: "logo.png")
        team.runs[0].store.addAsset(Data("texture".utf8), named: "texture.png")
        edit(transports()[0], add("Card"))
        let card = try #require(team.runs[0].store.document.screen.children.first?.id)
        team.runs[0].store.apply("Picture") { $0.screen.update(card) { $0.properties[.image] = .text("logo.png") } }
        // A use of a component names the same file through one of its inputs.
        team.runs[0].store.selectedLayers = [card]
        let made = try #require(team.runs[0].store.createComponentFromSelection(named: "Card"))
        let use = try #require(team.runs[0].store.document.screen.children.first { $0.component?.id == made }?.id)
        team.runs[0].store.apply("Input") { $0.screen.update(use) { $0.component?.inputs["picture"] = .text("logo.png") } }
        store.addAsset(Data("photo".utf8), named: "photo.png")
        store.addAsset(Data("person".utf8), named: "logo.png")
        let before = store.fullDocument

        undo.beginUndoGrouping()
        team.apply(team.runs[0])
        undo.endUndoGrouping()
        // Nothing the document had is gone, and the agent's file is kept under a name of its
        // own, which its view now shows.
        #expect(store.assets["photo.png"] == Data("photo".utf8) && store.assets["logo.png"] == Data("person".utf8))
        #expect(store.assets["logo 2.png"] == Data("agent".utf8) && store.assets["texture.png"] == Data("texture".utf8))
        #expect(store.fullDocument.components.first?.root.flattened.contains { $0.properties[.image] == .text("logo 2.png") } == true)
        #expect(store.document.screen.children.first?.component?.inputs["picture"] == .text("logo 2.png"))
        #expect(team.applied == "agent-1" && team.isApplied(team.runs[0]))

        undo.undo()
        #expect(store.fullDocument == before && store.assets["photo.png"] != nil)
        // Undone, the document is back, but the variation stays settled on: its agent is
        // gone, and nothing more is sent to it. It is no longer the document, and does not say it is.
        #expect(team.isSettled && team.chosen == "agent-1")
        #expect(team.applied == nil && !team.isApplied(team.runs[0]))
        undo.redo()
        #expect(team.isApplied(team.runs[0]))
        let sent = transports()[0].sent("user").count
        await team.message(team.runs[0], "More")
        #expect(transports()[0].sent("user").count == sent && transports()[0].stopped)
    }

    @Test func anAgentThatPutsBackWhatItChangedHasChangedNothing() async throws {
        let (lead, transports) = make()
        let team = await lead.startTeam([AgentTeam.Brief(name: "Take", brief: "x")])
        edit(transports()[0], add("Card"), done: false)
        #expect(team.runs[0].hasChanges)
        edit(transports()[0], [["op": "delete_view", "view": "Card"]], call: "call-2")
        #expect(team.runs[0].store.document.screen.children.isEmpty)
        #expect(!team.runs[0].hasChanges)
        #expect(AssistantSession.report(team.runs).text.contains("changed nothing"))
    }

    @Test func stopRightAfterTheCallStartsNoAgentAndHandsNothingOver() async throws {
        let store = DocumentStore()
        let before = store.fullDocument
        let (lead, transports) = make(store)
        await lead.send("Build parts")
        let agents = [["name": "Bar", "brief": "A bar."], ["name": "Chart", "brief": "A chart."]]
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": agents, "mode": "parts"]])
        // Before the agents have been sent anything.
        lead.stop()
        let result = try #require(transports()[0].sent("tool_result").first)
        #expect((result["text"] as? String)?.contains("agent-1 \"Bar\": stopped") == true)
        #expect(lead.teams.first?.runs.map(\.state) == [.stopped, .stopped])
        // Given every chance to start late, they do not.
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(transports().dropFirst().allSatisfy { $0.sent("user").isEmpty })
        #expect(store.fullDocument == before)
    }

    @Test func aPartFinishedBeforeStopIsNotHandedOverAfterIt() async throws {
        let store = DocumentStore()
        let before = store.fullDocument
        let (lead, transports) = make(store)
        await lead.send("Build parts")
        let agents = [["name": "Bar", "brief": "A bar."], ["name": "Chart", "brief": "A chart."]]
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": agents, "mode": "parts"]])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        edit(transports()[1], add("Bar"))
        lead.stop()
        #expect(lead.teams[0].runs.map(\.state) == [.done, .stopped])
        #expect(transports()[0].sent("tool_result").count == 1)
        #expect(store.fullDocument == before && lead.teams[0].parts.isEmpty)
    }

    @Test func twoFollowUpsToOneAgentAtOnceTheSecondIsRefused() async throws {
        let (lead, transports) = make()
        await lead.send("Two takes")
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": [["name": "A", "brief": "a"]]]])
        await eventually { transports().count == 2 && transports()[1].sent("user").count == 1 }
        edit(transports()[1], add("A"))
        // Both arrive in the same turn, before either message has gone out.
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "message_agent", "input": ["id": "agent-1", "message": "Rounder"]])
        transports()[0].onMessage?(["type": "tool_call", "id": "call-3", "name": "message_agent", "input": ["id": "agent-1", "message": "Bigger"]])
        let refused = try #require(transports()[0].sent("tool_result").first { $0["id"] as? String == "call-3" })
        #expect(refused["isError"] as? Bool == true && (refused["text"] as? String)?.contains("still working") == true)
        await eventually { transports()[1].sent("user").count == 2 }
        #expect(transports()[1].sent("user").last?["text"] as? String == "Rounder")
        edit(transports()[1], add("Round"), call: "call-2")
        // The first gets its own answer, once.
        let answers = transports()[0].sent("tool_result").filter { $0["id"] as? String == "call-2" }
        #expect(answers.count == 1 && answers.first?["isError"] as? Bool == false)
        #expect(transports()[1].sent("user").count == 2)
    }

    @Test func aFollowUpStoppedOrClosedBeforeItGoesOutNeverGoesOut() async throws {
        let (lead, transports) = make()
        await lead.send("A take")
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": [["name": "A", "brief": "a"]]]])
        await eventually { transports().count == 2 && transports()[1].sent("user").count == 1 }
        edit(transports()[1], add("A"))
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "message_agent", "input": ["id": "agent-1", "message": "Rounder"]])
        // Stop before the follow-up has been sent.
        lead.stop()
        let answered = try #require(transports()[0].sent("tool_result").first { $0["id"] as? String == "call-2" })
        #expect((answered["text"] as? String)?.contains("stopped") == true)
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(transports()[1].sent("user").count == 1 && lead.teams[0].runs[0].state == .stopped)

        // And a chat that was closed sends its agents nothing more.
        lead.close()
        await lead.teams[0].message(lead.teams[0].runs[0], "Again")
        #expect(transports()[1].sent("user").count == 1 && transports().count == 2)
    }

    @Test func theLeadDoesNotAdoptOverChangesMadeSinceTheAgentsBegan() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        let (lead, transports) = make(store)
        await lead.send("Pick one")
        undo.beginUndoGrouping()
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": [["name": "A", "brief": "a"], ["name": "B", "brief": "b"]]]])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        edit(transports()[1], add("A"))
        edit(transports()[2], add("B"))
        // The person goes on working while the agents do.
        let mine = try #require(store.addView(.view, name: "Mine"))
        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "adopt_agent", "input": ["id": "agent-1"]])
        let refused = try #require(transports()[0].sent("tool_result").last)
        #expect(refused["isError"] as? Bool == true && (refused["text"] as? String)?.contains("has changed since") == true)
        #expect(store.document.screen.children.map(\.id) == [mine])
        // The person can still take it from the card. That settles it: the lead cannot
        // swap to another, which is gone.
        lead.teams[0].apply(lead.teams[0].runs[0])
        #expect(store.document.screen.children.map(\.name) == ["A"] && lead.teams.isEmpty)
        transports()[0].onMessage?(["type": "tool_call", "id": "call-3", "name": "adopt_agent", "input": ["id": "agent-2"]])
        let gone = try #require(transports()[0].sent("tool_result").last)
        #expect(gone["isError"] as? Bool == true && (gone["text"] as? String)?.contains("was discarded when A (agent-1) was applied") == true)
        #expect(store.document.screen.children.map(\.name) == ["A"])
        transports()[0].onMessage?(["type": "done"])
        undo.endUndoGrouping()
    }

    @Test func aPartHandedOverTakesNoFollowUpAndOneThatWasNotIsHandedOverAfterIt() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        await lead.send("Build parts")
        let agents = [["name": "Bar", "brief": "A bar."], ["name": "Chart", "brief": "A chart."]]
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": agents, "mode": "parts"]])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        edit(transports()[1], add("Bar"))
        transports()[2].onMessage?(["type": "text", "delta": "Nothing yet."])
        transports()[2].onMessage?(["type": "done"])
        #expect(store.fullDocument.components.map(\.name) == ["Bar"])

        transports()[0].onMessage?(["type": "tool_call", "id": "call-2", "name": "message_agent", "input": ["id": "agent-1", "message": "Taller"]])
        let refused = try #require(transports()[0].sent("tool_result").last)
        #expect(refused["isError"] as? Bool == true && (refused["text"] as? String)?.contains("already the component \"Bar\"") == true)
        #expect(transports()[1].sent("user").count == 1)

        transports()[0].onMessage?(["type": "tool_call", "id": "call-3", "name": "message_agent", "input": ["id": "agent-2", "message": "Build it"]])
        await eventually { transports()[2].sent("user").count == 2 }
        edit(transports()[2], add("Chart"))
        #expect(store.fullDocument.components.map(\.name) == ["Bar", "Chart"])
        let handed = try #require(transports()[0].sent("tool_result").first { $0["id"] as? String == "call-3" })
        #expect((handed["text"] as? String)?.contains("Its part is now the component \"Chart\"") == true)
    }

    @Test func partsThatNameDifferentFilesAlikeEachKeepTheirOwn() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        let team = await lead.startTeam([AgentTeam.Brief(name: "One", brief: "x"), AgentTeam.Brief(name: "Two", brief: "y")], mode: .parts)
        for (index, run) in team.runs.enumerated() {
            run.store.addAsset(Data("file \(index)".utf8), named: "logo.png")
            edit(transports()[index], add(run.name))
            let view = try #require(run.store.document.screen.children.first?.id)
            run.store.apply("Picture") { $0.screen.update(view) { $0.properties[.image] = .text("logo.png") } }
        }
        #expect(try team.merge(team.runs[0]) == "One")
        #expect(try team.merge(team.runs[1]) == "Two")
        #expect(store.assets["logo.png"] == Data("file 0".utf8) && store.assets["logo 2.png"] == Data("file 1".utf8))
        func picture(_ component: ComponentDefinition) -> Value? {
            component.root.flattened.compactMap { $0.properties[.image] }.first
        }
        #expect(picture(store.fullDocument.components[0]) == .text("logo.png"))
        #expect(picture(store.fullDocument.components[1]) == .text("logo 2.png"))
    }
}

/// What our own review of the agents found, pinned.
@Suite struct AssistantAgentsReviewTests {
    private func make(_ store: DocumentStore = DocumentStore()) -> (AssistantSession, () -> [FakeTransport]) {
        var made: [FakeTransport] = []
        let session = AssistantSession(store: store) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        session.agents = true
        return (session, { made })
    }

    private func edit(_ transport: FakeTransport, _ operations: [[String: Any]], call: String = "call-1", says words: String? = "Done.") {
        transport.onMessage?(["type": "tool_call", "id": call, "name": "edit_document", "input": ["operations": operations]])
        if let words {
            transport.onMessage?(["type": "text", "delta": words])
            transport.onMessage?(["type": "done"])
        }
    }

    private func add(_ name: String) -> [[String: Any]] { [["op": "add_view", "kind": "view", "name": name]] }

    @Test func applyingWhileInsideAComponentReplacesTheDocumentNotTheComponent() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        undo.beginUndoGrouping()
        let box = try #require(store.addView(.view, name: "Box"))
        store.selectedLayers = [box]
        let component = try #require(store.createComponentFromSelection(named: "Box"))
        undo.endUndoGrouping()
        let (lead, transports) = make(store)
        let team = await lead.startTeam([AgentTeam.Brief(name: "Take", brief: "x")])
        edit(transports()[0], add("Banner"))

        // The person has stepped into the component when they press Apply.
        store.enterComponent(component)
        let inside = try #require(store.fullDocument.component(component))
        undo.beginUndoGrouping()
        team.apply(team.runs[0])
        undo.endUndoGrouping()
        #expect(store.scope == nil)
        #expect(store.fullDocument.screen.children.map(\.name) == ["Box", "Banner"])
        #expect(store.fullDocument.component(component) == inside)
        #expect(team.isApplied(team.runs[0]))
    }

    @Test func agentsStopWhenTheLeadsLineEndsAndNothingOfTheirsArrivesAfter() async throws {
        let store = DocumentStore()
        let before = store.fullDocument
        let (lead, transports) = make(store)
        await lead.send("Build parts")
        let agents = [["name": "Bar", "brief": "A bar."], ["name": "Chart", "brief": "A chart."]]
        transports()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": agents, "mode": "parts"]])
        await eventually { transports().count == 3 && transports()[2].sent("user").count == 1 }
        edit(transports()[1], add("Bar"))

        // The lead's program dies while the second agent is still working.
        transports()[0].onClose?("The agent stopped (code 1).")
        #expect(!lead.isWorking)
        #expect(lead.teams[0].runs.map(\.state) == [.done, .stopped])
        #expect(transports()[2].sent("interrupt").count == 1)
        // Nothing is handed over outside an answer, and no report goes to a line that never asked.
        #expect(store.fullDocument == before && lead.teams[0].parts.isEmpty)
        #expect(transports()[0].sent("tool_result").isEmpty)

        // The same when the lead's answer ends on an error with the call still open.
        let (other, lines) = make()
        await other.send("Takes")
        lines()[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": [["name": "A", "brief": "a"]]]])
        await eventually { lines().count == 2 && lines()[1].sent("user").count == 1 }
        lines()[0].onMessage?(["type": "error", "message": "Reached the turn limit."])
        lines()[0].onMessage?(["type": "done"])
        #expect(other.teams[0].runs[0].state == .stopped)
        // A new message's conversation numbers its calls from the start again: an old report must not answer one.
        await other.send("Go on")
        #expect(lines()[0].sent("tool_result").isEmpty)
    }

    @Test func aFollowUpThatEndsWithoutAWordDoesNotRepeatTheLastAnswer() async throws {
        let (lead, transports) = make()
        let team = await lead.startTeam([AgentTeam.Brief(name: "Take", brief: "x")])
        edit(transports()[0], add("Card"), says: "A card.")
        #expect(team.runs[0].summary == "A card.")
        await team.message(team.runs[0], "Rounder")
        #expect(team.runs[0].summary.isEmpty)
        transports()[0].onMessage?(["type": "error", "message": "Overloaded."])
        transports()[0].onMessage?(["type": "done"])
        #expect(team.runs[0].state == .failed && team.runs[0].summary.isEmpty)
        #expect(!AssistantSession.report(team.runs).text.contains("A card."))
    }

    @Test func aPartIsWhatWasAddedToTheScreenEvenWhenMoreWasAddedElsewhere() async throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let store = DocumentStore()
        store.undoManager = undo
        undo.beginUndoGrouping()
        _ = store.addView(.view, name: "Shelf")
        undo.endUndoGrouping()
        let (lead, transports) = make(store)
        let team = await lead.startTeam([AgentTeam.Brief(name: "Player", brief: "x")], mode: .parts)
        // It tidied an existing view with two new children, and built its part on the screen.
        edit(transports()[0], [
            ["op": "add_view", "kind": "view", "name": "One", "parent": "Shelf"],
            ["op": "add_view", "kind": "view", "name": "Two", "parent": "Shelf"],
            ["op": "add_view", "kind": "view", "name": "Player"],
        ])
        #expect(team.runs[0].store.document.screen.children.map(\.name) == ["Shelf", "Player"])
        undo.beginUndoGrouping()
        #expect(try team.merge(team.runs[0]) == "Player")
        undo.endUndoGrouping()
        let names = try #require(store.fullDocument.components.first).root.flattened.map(\.name)
        #expect(names.contains("Player") && !names.contains("One"))
    }

    @Test func writingBriefsIsNotSaidAsChangesToTheDocument() {
        #expect(AssistantProgress.starting("run_agents") == "Briefing agents…")
        #expect(AssistantProgress.line(tool: "run_agents", item: ["name": "Bold", "brief": "x"], count: 2) == "2 agents briefed · Briefing “Bold”…")
        #expect(AssistantProgress.line(tool: "edit_document", item: ["op": "add_view", "kind": "text", "name": "Hi"], count: 1).hasPrefix("1 change planned"))
    }
}

/// A fan-out the person did not ask for is offered first, against polishing the one they have.
@Suite struct AssistantAskBeforeVariationsTests {
    private func system(agents: Bool, questions: Bool) -> String {
        AssistantPrompt.system(registry: PatchRegistry.standard, components: [], agents: agents, questions: questions)
    }

    @Test func aLeadThatCanAskOffersVariationsOrPolishFirst() {
        let prompt = system(agents: true, questions: true)
        #expect(prompt.contains("Ask before you fan out on your own judgment"))
        #expect(prompt.contains("\"Polish this one\""))
        #expect(prompt.contains("`ask_user`"))
    }

    @Test func withNobodyToAskOrNoAgentsItIsNotTold() {
        #expect(!system(agents: true, questions: false).contains("Ask before you fan out"))
        #expect(!system(agents: false, questions: true).contains("Ask before you fan out"))
    }

    @Test func aCountThePersonSetSkipsTheQuestion() {
        #expect(AgentTools.directive(variations: 3).contains("Do not ask first"))
    }
}

/// Every agent gets the person's own message, what they attached and selected, and the
/// app's guidance on craft, beside the lead's brief.
@Suite struct AssistantAgentBriefTests {
    private func picture() -> NSImage {
        let image = NSImage(size: NSSize(width: 40, height: 20))
        image.lockFocus()
        NSColor.systemRed.setFill()
        NSRect(x: 0, y: 0, width: 40, height: 20).fill()
        image.unlockFocus()
        return image
    }

    @Test func anAgentGetsThePersonsWordsPicturesAndSelection() async throws {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        let card = try #require(store.document.screen.flattened.first { $0.name == "Card" })
        store.selectedLayers = [card.id]
        var made: [FakeTransport] = []
        let lead = AssistantSession(store: store) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        lead.agents = true
        lead.attach(picture(), name: "mock.png")
        await lead.send("Make this card world class")
        let agents: [[String: Any]] = [["name": "Calm", "brief": "Quiet and spacious."], ["name": "Bold", "brief": "Loud."]]
        made[0].onMessage?(["type": "tool_call", "id": "call-1", "name": "run_agents", "input": ["agents": agents]])
        await eventually { made.count == 3 && made[1].sent("user").count == 1 && made[2].sent("user").count == 1 }

        for agent in made.dropFirst() {
            let sent = try #require(agent.sent("user").first)
            let text = try #require(sent["text"] as? String)
            #expect(text.contains("\"Make this card world class\""))
            #expect(text.contains("their words win"))
            #expect(text.contains("Card"), "the selection note names what was selected")
            #expect(text.contains("Picture \"mock.png\": image 1."))
            #expect((sent["images"] as? [[String: String]])?.count == 1)
            #expect(text.contains("move things with springs") && text.contains("Do not build a status bar") && text.contains("Check once"))
        }
        #expect((made[1].sent("user").first?["text"] as? String)?.contains("Quiet and spacious.") == true)
        #expect((made[2].sent("user").first?["text"] as? String)?.contains("Loud.") == true)
    }

    @Test func withNoRequestTheMessageStillCarriesTheCraft() {
        let message = AgentTeam.message(for: "Make it calm.", among: 2)
        #expect(!message.contains("in their own words"))
        #expect(message.contains("Do not build a status bar") && message.hasSuffix("Make it calm."))
        let part = AgentTeam.message(for: "A player bar.", among: 3, part: "Player")
        #expect(part.contains("one view named \"Player\"") && part.contains("the ports it publishes") && part.contains("move things with springs"))
    }

    @Test func theLeadIsToldBriefsCanBeShort() {
        #expect(AgentTools.body.contains("keep a brief short"))
    }
}
