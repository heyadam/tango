import AppKit
import Foundation
import PaperModel
import Testing
@testable import PaperEditor

/// The Viewer's window as a row that grows: the document's prototype, and a slot for each
/// variation a team of agents is building.
@Suite struct ViewerDeckTests {
    private func make(_ store: DocumentStore) -> (AssistantSession, () -> [FakeTransport]) {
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

    private func build(_ transport: FakeTransport, view name: String) {
        let operations: [[String: Any]] = [["op": "add_view", "kind": "view", "name": name]]
        transport.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document", "input": ["operations": operations]])
        transport.onMessage?(["type": "text", "delta": "Built it."])
        transport.onMessage?(["type": "done"])
    }

    @Test func aSlotCanBeClosedShownAgainAndTakenAwayByItsOwner() {
        let deck = ViewerDeck()
        deck.add(ViewerSlot(id: "a", title: "A", store: DocumentStore(), owner: "one"))
        deck.add(ViewerSlot(id: "b", title: "B", store: DocumentStore(), owner: "one"))
        deck.add(ViewerSlot(id: "c", title: "C", store: DocumentStore()))
        #expect(deck.slots.map(\.id) == ["a", "b", "c"])
        // The same id again takes its place, not a second one.
        deck.add(ViewerSlot(id: "b", title: "B again", store: DocumentStore(), owner: "one"))
        #expect(deck.slots.map(\.title) == ["A", "B again", "C"])

        deck.close(id: "a")
        #expect(deck.slots.map(\.id) == ["b", "c"] && deck.has(id: "a") && !deck.isShowing(id: "a"))
        #expect(deck.show(id: "a") && deck.isShowing(id: "a"))
        #expect(!deck.show(id: "nobody"))

        deck.close(id: "b")
        deck.removeAll(owner: "one")
        #expect(deck.slots.map(\.id) == ["c"] && !deck.has(id: "a") && !deck.has(id: "b"))
        // What nobody owns stays when the owned are replaced.
        deck.add(ViewerSlot(id: "d", title: "D", store: DocumentStore(), owner: "two"))
        deck.removeOwned()
        #expect(deck.slots.map(\.id) == ["c"])
    }

    @Test func aTeamOfVariationsPutsEachInTheViewerAndTakesThemAwayWithItsChat() async throws {
        let store = DocumentStore()
        store.showsViewer = false
        let (lead, transports) = make(store)
        let team = await lead.startTeam(briefs(2))
        // There as soon as the agents start, and the Viewer with them.
        #expect(store.viewerDeck.slots.map(\.title) == ["Take 1", "Take 2"])
        #expect(store.viewerDeck.slots.map { $0.store === team.runs[0].store } == [true, false])
        #expect(store.showsViewer)
        let slot = store.viewerDeck.slots[0]
        #expect(slot.isWorking() && slot.status() != nil)
        #expect(slot.action?.isEnabled() == false)

        build(transports()[0], view: "Red")
        #expect(!slot.isWorking() && slot.status() == nil)
        #expect(slot.action?.isEnabled() == true)

        // Closed by the person, its card brings it back.
        store.viewerDeck.close(id: slot.id)
        #expect(store.viewerDeck.slots.count == 1 && team.canShowInViewer(team.runs[0]))
        store.showsViewer = false
        team.showInViewer(team.runs[0])
        #expect(store.viewerDeck.slots.count == 2 && store.showsViewer)

        // A second team's variations take the place of the first's.
        let next = await lead.startTeam(briefs(3))
        #expect(store.viewerDeck.slots.count == 3)
        #expect(store.viewerDeck.slots.allSatisfy { slot in next.runs.contains { $0.store === slot.store } })
        #expect(!team.canShowInViewer(team.runs[0]))

        // Apply in the Viewer is Apply on the card, and settles on that one: every
        // variation leaves the Viewer, which shows the document alone again.
        build(transports()[3], view: "Blue")
        let chosen = try #require(store.viewerDeck.slots.dropFirst().first)
        #expect(chosen.action?.isEnabled() == true)
        chosen.action?.run()
        #expect(store.document.screen.children.map(\.name) == ["Blue"])
        #expect(next.chosen == "agent-4" && store.viewerDeck.slots.isEmpty && lead.teams.isEmpty)
        #expect(team.isSettled && team.runs.isEmpty)

        lead.close()
        #expect(store.viewerDeck.slots.isEmpty)
    }

    @Test func agentsBuildingPartsOfOneThingGetNoSlots() async throws {
        let store = DocumentStore()
        let (lead, _) = make(store)
        let team = await lead.startTeam(briefs(2), mode: .parts)
        #expect(store.viewerDeck.slots.isEmpty)
        #expect(!team.canShowInViewer(team.runs[0]))
        lead.close()
    }

    @Test func restartingThePrototypeRestartsTheOnesBesideIt() {
        let store = DocumentStore(), beside = DocumentStore()
        store.viewerDeck.add(ViewerSlot(id: "a", title: "A", store: beside))
        let before = beside.restartToken
        store.restartPrototype()
        #expect(beside.restartToken == before + 1)
    }

    @Test func previewingFromAScreenStartsTheOnesBesideItThereToo() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        _ = store.addScreen(name: "One")
        let second = try #require(store.addScreen(name: "Two"))
        undo.endUndoGrouping()
        let same = store.privateCopy(), other = DocumentStore()
        store.viewerDeck.add(ViewerSlot(id: "same", title: "Same", store: same))
        store.viewerDeck.add(ViewerSlot(id: "other", title: "Other", store: other))
        store.preview(from: second)
        #expect(store.previewScreen == second)
        // Where the copy still has the screen it starts there; one without it, on its first.
        #expect(same.previewScreen == second && other.previewScreen == nil)
        store.preview(from: nil)
        #expect(same.previewScreen == nil)
    }

    @Test func theRowHoldsStillWhileAMovieIsMadeAndASlotUsesNoMicrophone() async throws {
        let store = DocumentStore()
        let controller = ViewerPanelController(store: store)
        controller.viewerView.usesDevice = false
        defer { controller.close() }
        let deck = controller.deckView, viewer = controller.viewerView
        func update() {
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken, shown: false, slots: store.viewerDeck.slots
            )
        }
        update()
        deck.layoutSubtreeIfNeeded()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("row-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try viewer.startRecording(to: url, wallClock: false, touches: false)
        let size = viewer.frame.size
        store.viewerDeck.add(ViewerSlot(id: "a", title: "A", store: DocumentStore()))
        update()
        deck.layoutSubtreeIfNeeded()
        // The movie keeps its size: nothing joins the row until it is over.
        #expect(deck.slotIDs.isEmpty && viewer.frame.size == size)
        _ = await viewer.stopRecording()
        update()
        #expect(deck.slotIDs == ["a"])
        // The microphone is the document's prototype's alone.
        #expect(viewer.usesMicrophone && deck.viewer(of: "a")?.usesMicrophone == false)
    }

    @Test func theWindowGrowsWithTheSlotsAndEachRunsItsOwnDocument() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        let controller = ViewerPanelController(store: store)
        controller.viewerView.usesDevice = false
        defer { controller.close() }
        let deck = controller.deckView, panel = controller.viewerPanel
        func update() {
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken, shown: false, slots: store.viewerDeck.slots
            )
        }
        func content() -> NSSize { panel.contentRect(forFrameRect: panel.frame).size }
        update()
        let alone = content()
        #expect(deck.viewers.count == 1 && deck.superview === panel.contentView)

        let team = await lead.startTeam(briefs(2))
        update()
        #expect(deck.slotIDs == team.runs.map { team.slotID(of: $0) })
        #expect(deck.viewers.count == 3)
        // Three prototypes of the same shape at the height the one had, with a caption each.
        let row = content()
        #expect(abs(row.height - (alone.height + ViewerDeckView.captionHeight)) <= 1)
        #expect(abs(row.width - (alone.width * 3 + ViewerDeckView.gap * 2)) <= 3)
        deck.layoutSubtreeIfNeeded()
        #expect(deck.viewers.allSatisfy { abs($0.frame.height - alone.height) <= 1 })
        // Every one of them mirrors with the others.
        #expect(store.viewerDeck.mirror.viewers.count == 3)

        // An agent's edit reaches its own slot, and no other.
        build(transports()[0], view: "Red")
        let first = try #require(deck.viewer(of: team.slotID(of: team.runs[0])))
        let second = try #require(deck.viewer(of: team.slotID(of: team.runs[1])))
        // (Out of a window nothing draws frames by itself.)
        #expect(await eventually(within: 10) {
            first.advance(by: 1.0 / 60)
            return first.runtime.resolved.children.map(\.name) == ["Red"]
        })
        second.advance(by: 1.0 / 60)
        #expect(second.runtime.resolved.children.isEmpty)
        #expect(controller.viewerView.runtime.resolved.children.isEmpty)

        // A slot that stays keeps its Viewer; one closed stops, and the window narrows.
        store.viewerDeck.close(id: team.slotID(of: team.runs[0]))
        update()
        #expect(deck.viewers.count == 2 && deck.viewer(of: team.slotID(of: team.runs[1])) === second)
        #expect(abs(content().width - (alone.width * 2 + ViewerDeckView.gap)) <= 2)
        #expect(store.viewerDeck.mirror.viewers.count == 2)

        // With the chat gone the Viewer is the document's alone again, as large as it was.
        lead.close()
        update()
        #expect(deck.viewers.count == 1)
        #expect(abs(content().width - alone.width) <= 1 && abs(content().height - alone.height) <= 1)
    }

    /// A corner drag decides its size the same way on every event, and changes smoothly as
    /// the pointer crosses the screen's diagonal, so the window does not jitter between the
    /// size the width gives and the size the height gives.
    @Test func aCornerDragDoesNotFlipBetweenWidthAndHeight() {
        typealias Panel = ViewerPanelController
        #expect(Panel.prototypeHeight(byWidth: 500, byHeight: 600, axes: .width) == 500)
        #expect(Panel.prototypeHeight(byWidth: 500, byHeight: 600, axes: .height) == 600)
        #expect(Panel.prototypeHeight(byWidth: 500, byHeight: 600, axes: [.width, .height]) == 600)
        #expect(Panel.prototypeHeight(byWidth: 640, byHeight: 600, axes: [.width, .height]) == 640)
        // Crossing the diagonal: the answer moves by as little as the pointer did.
        let below = Panel.prototypeHeight(byWidth: 599.5, byHeight: 600, axes: [.width, .height])
        let above = Panel.prototypeHeight(byWidth: 600.5, byHeight: 600, axes: [.width, .height])
        #expect(abs(above - below) <= 0.5)
    }
}
