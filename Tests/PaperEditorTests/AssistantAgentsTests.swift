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
        #expect(tools.map { $0["name"] as? String } == ["get_document", "edit_document", "view_prototype", "interact_prototype", "run_agents", "message_agent", "adopt_agent"])

        let (plain, others) = make(agents: false)
        await plain.send("Hi")
        let plainStart = try #require(others()[0].sent("start").first)
        #expect(plainStart["agents"] == nil && (plainStart["systemPrompt"] as? String)?.contains("# Agents") == false)
        #expect((ProcessTransport.outgoing(plainStart, apiKey: nil)["tools"] as? [[String: Any]])?.count == 4)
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
        #expect(try names(false).count == 4)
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
        #expect(others()[0].sent("user").first?["text"] as? String == "A sign-in screen")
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
}
