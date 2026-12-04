import AppKit
import Foundation
import PaperModel
import Observation
import QuartzCore
import Testing
@testable import PaperEditor

/// A working state an agent's slot could report, which observers follow.
@Observable final class WorkingFlag {
    var on = false
}

/// Tests for the working overlay shown on Viewer screens while an agent is
/// building variations or modifying the open document.
@Suite struct ViewerWorkingOverlayTests {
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

    private func finish(_ transport: FakeTransport, view name: String) {
        let operations: [[String: Any]] = [["op": "add_view", "kind": "view", "name": name]]
        transport.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document", "input": ["operations": operations]])
        transport.onMessage?(["type": "text", "delta": "Done."])
        transport.onMessage?(["type": "done"])
    }

    @Test func overlayLifecycleRespectsActivityAndReduceMotion() {
        let overlay = ViewerWorkingOverlay()
        var reduceMotion = false
        overlay.reduceMotionProvider = { reduceMotion }
        overlay.layout(in: CGRect(x: 0, y: 0, width: 320, height: 696), cornerRadius: 48, backingScale: 2)

        // Idle by default: hidden and zero animation cost.
        #expect(!overlay.isWorking)
        #expect(!overlay.isVisible)
        #expect(!overlay.isAnimating)

        // Turning working on while active starts the GPU render loop.
        overlay.setActive(true)
        overlay.setWorking(true, animated: false)
        #expect(overlay.isWorking)
        #expect(overlay.isVisible)
        #expect(overlay.isAnimating)

        // Going off-screen / occluded pauses rendering while retaining working state.
        overlay.setActive(false)
        #expect(overlay.isWorking)
        #expect(!overlay.isAnimating)

        // Returning on screen resumes rendering.
        overlay.setActive(true)
        #expect(overlay.isAnimating)

        // Recording capture temporarily hides the layer without dropping working state.
        overlay.setHiddenForCapture(true)
        #expect(!overlay.isVisible)
        overlay.setHiddenForCapture(false)
        #expect(overlay.isVisible)

        // Under Reduce Motion one still frame shows, and no frames are drawn after it.
        reduceMotion = true
        overlay.refreshAccessibilityState()
        #expect(overlay.isVisible)
        #expect(!overlay.isAnimating)

        // Finishing cleans up completely.
        overlay.setWorking(false, animated: false)
        #expect(!overlay.isWorking)
        #expect(!overlay.isVisible)
        #expect(!overlay.isAnimating)
    }

    @Test func aHostedOverlayIsPacedByItsViewsDisplayLink() {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 696))
        let overlay = ViewerWorkingOverlay()
        // Not the system's setting: CI's runner may have Reduce Motion on, which draws one still frame.
        overlay.reduceMotionProvider = { false }
        overlay.hostView = view
        overlay.layout(in: view.bounds, cornerRadius: 48, backingScale: 2)
        overlay.setActive(true)
        overlay.setWorking(true, animated: false)
        #expect(overlay.isAnimating && overlay.isPacedByDisplay)

        overlay.setActive(false)
        #expect(!overlay.isAnimating && !overlay.isPacedByDisplay)
        overlay.stop()
    }

    @Test func streamingEditsAccelerateSweepFromThreeSecondsToOneAndAHalfSeconds() {
        let overlay = ViewerWorkingOverlay()
        overlay.setWorking(true, animated: false)

        // Starts at the 3.0 s sweep.
        #expect(abs(overlay.effectiveSweepDuration - 3.0) < 0.01)

        // Streaming edits arrive: sweep smoothly ramps toward 1.5 s.
        let now = CACurrentMediaTime()
        overlay.noteEdit()
        for step in 1...40 {
            overlay.advanceSweep(dt: 0.02, at: now + Double(step) * 0.02)
        }
        #expect(abs(overlay.effectiveSweepDuration - 1.5) < 0.12)

        // Once edits stop arriving, sweep smoothly eases back toward 3.0 s.
        let quietStart = now + 2.0
        for step in 1...180 {
            overlay.advanceSweep(dt: 0.02, at: quietStart + Double(step) * 0.02)
        }
        #expect(abs(overlay.effectiveSweepDuration - 3.0) < 0.12)
        overlay.stop()
    }

    @Test func variationSlotsShowOverlayWhileWorkingAndClearIndependentlyOnFinish() async throws {
        let store = DocumentStore()
        let (lead, transports) = make(store)
        let controller = ViewerPanelController(store: store)
        controller.viewerView.usesDevice = false
        defer {
            lead.close()
            controller.close()
        }
        func update() {
            controller.update(
                document: store.runtimeDocument,
                restartToken: store.restartToken,
                shown: false,
                slots: store.viewerDeck.slots,
                isWorking: lead.isBuildingDocument
            )
        }

        let team = await lead.startTeam(briefs(2))
        update()

        let first = try #require(controller.deckView.viewer(of: team.slotID(of: team.runs[0])))
        let second = try #require(controller.deckView.viewer(of: team.slotID(of: team.runs[1])))

        // Both variation slots glow immediately while building; the untouched Document cell does not.
        #expect(!controller.viewerView.isAgentWorking)
        #expect(first.isAgentWorking && first.isShowingWorkingOverlay)
        #expect(second.isAgentWorking && second.isShowingWorkingOverlay)

        // First variation finishes: its overlay turns off while the second keeps glowing.
        finish(transports()[0], view: "Alpha")
        #expect(await eventually { !first.isAgentWorking })
        #expect(!first.isShowingWorkingOverlay)
        #expect(second.isAgentWorking && second.isShowingWorkingOverlay)

        // Second finishes too.
        finish(transports()[1], view: "Beta")
        #expect(await eventually { !second.isAgentWorking })
        #expect(!second.isShowingWorkingOverlay)
    }

    @Test func aStaleWorkingObserverDoesNotClearTheNewOnes() async {
        let store = DocumentStore()
        let cell = ViewerDeckCell(id: "slot", viewer: ViewerView(store: store, sendsRequests: false))
        cell.follow(store) {}
        defer { cell.viewer.isAgentWorking = false }

        let old = WorkingFlag()
        cell.followWorking { old.on }
        #expect(!cell.viewer.isAgentWorking)

        // The old source changes, queueing its observer's update; before that runs, the slots
        // are set again with a source that is working.
        old.on = true
        cell.followWorking { true }
        #expect(cell.viewer.isAgentWorking)

        // The old observer's queued update runs and must leave the new state alone.
        for _ in 0..<20 { await Task.yield() }
        #expect(cell.viewer.isAgentWorking)
    }

    @Test func pictureControllerNeverShowsWorkingOverlay() async throws {
        let store = DocumentStore()
        let (lead, _) = make(store)
        let controller = ViewerPanelController(store: store, live: false)
        defer {
            lead.close()
            controller.close()
        }

        let team = await lead.startTeam(briefs(1))
        controller.update(
            document: store.runtimeDocument,
            restartToken: store.restartToken,
            shown: false,
            slots: store.viewerDeck.slots,
            isWorking: true
        )

        let slotViewer = try #require(controller.deckView.viewer(of: team.slotID(of: team.runs[0])))
        #expect(!controller.viewerView.isAgentWorking && !controller.viewerView.isShowingWorkingOverlay)
        #expect(!slotViewer.isAgentWorking && !slotViewer.isShowingWorkingOverlay)
    }

    @Test func sessionIsBuildingDocumentDistinguishesDirectEditsQuestionsAndVariations() async throws {
        let store = DocumentStore()
        let (session, transports) = make(store)
        defer { session.close() }

        #expect(!session.isBuildingDocument)

        // Direct work on the main document shows the overlay on the document's Viewer.
        await session.send("Make a hero card")
        #expect(session.isWorking)
        #expect(session.isBuildingDocument)

        // Pausing on a question for the user pauses the overlay.
        let transport = try #require(transports().first)
        transport.onMessage?([
            "type": "tool_call", "id": "q-1", "name": "ask_user",
            "input": ["questions": [["question": "Dark or light?", "header": "Theme", "options": [["label": "Dark"], ["label": "Light"]]]]],
        ])
        let questionID = try #require(session.waitingQuestion)
        #expect(session.isWorking)
        #expect(!session.isBuildingDocument)

        // Answering resumes building.
        session.answer(questionID, ["Dark"])
        #expect(session.isBuildingDocument)

        // Starting a parts team still builds toward the main document.
        let partsTeam = await session.startTeam(briefs(1), mode: .parts)
        #expect(partsTeam.isWorking)
        #expect(session.isBuildingDocument)
        partsTeam.stopAll()

        // Starting a variations team moves the overlay to the variation slots instead.
        let variationsTeam = await session.startTeam(briefs(2), mode: .variations)
        #expect(variationsTeam.isWorking)
        #expect(!session.isBuildingDocument)
        variationsTeam.stopAll()

        transport.onMessage?(["type": "done"])
        #expect(!session.isWorking && !session.isBuildingDocument)
    }

    @Test func externalAgentActivityDecaysAutomaticallyAndDrivesMCPVariationSlot() async throws {
        let store = DocumentStore()
        let variations = AgentVariationStore()
        let entry = try variations.create(title: "Clean", in: store)
        let slot = try #require(store.viewerDeck.slots.first)

        #expect(entry.store.isExternallyActive)
        #expect(slot.isWorking())

        // Short activity window clears cleanly without lingering.
        entry.store.noteExternalAgentActivity(duration: 0.08)
        #expect(entry.store.isExternallyActive)
        #expect(await eventually { !entry.store.isExternallyActive && !slot.isWorking() })
    }

    @Test func prismaticGridMetalShaderRendersVisiblePixels() throws {
        let overlay = ViewerWorkingOverlay()
        for (size, cornerRadius) in [
            (CGSize(width: 260, height: 560), CGFloat(42)),
            (CGSize(width: 180, height: 360), CGFloat(0)),
        ] {
            let image = try #require(overlay.renderSnapshotImage(size: size, cornerRadius: cornerRadius, scale: 2, sweepPhase: 0.40))
            guard let data = image.dataProvider?.data as Data? else {
                Issue.record("Missing image data")
                return
            }
            var maxAlpha: UInt8 = 0
            for idx in stride(from: 3, to: data.count, by: 16) {
                if data[idx] > maxAlpha { maxAlpha = data[idx] }
            }
            #expect(maxAlpha > 150)
        }
    }
}
