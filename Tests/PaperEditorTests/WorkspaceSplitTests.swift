import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PaperEditor

/// The workspace's native split (`WorkspaceSplitView.swift`): kept widths, divider drags,
/// collapsing, and the widths kept between launches.
@MainActor
@Suite struct WorkspaceSplitTests {
    final class Shown {
        var calls: [(String, Bool)] = []
    }

    final class Rig {
        let controller: WorkspaceSplitController
        let window: NSWindow
        let defaults: UserDefaults
        let suite: String
        let shown: Shown

        init(controller: WorkspaceSplitController, window: NSWindow, defaults: UserDefaults, suite: String, shown: Shown) {
            self.controller = controller
            self.window = window
            self.defaults = defaults
            self.suite = suite
            self.shown = shown
        }

        /// Each test's own preferences go when it ends, so runs leave no files behind.
        isolated deinit { defaults.removePersistentDomain(forName: suite) }

        /// A press, drag or release at `x` (window coordinates), halfway up the split.
        func mouse(_ type: NSEvent.EventType, at x: CGFloat, clickCount: Int = 1) -> Bool {
            let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 300), modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: clickCount, pressure: 1)!
            return controller.mouse(event)
        }

        /// Where the divider after pane `index` is, in window coordinates.
        func divider(after index: Int) -> CGFloat {
            controller.splitView.convert(NSPoint(x: controller.splitView.arrangedSubviews[index].frame.maxX, y: 0), to: nil).x
        }

        func width(_ index: Int) -> CGFloat {
            controller.splitView.arrangedSubviews[index].frame.width
        }

        func layout() {
            window.layoutIfNeeded()
            controller.splitView.layoutSubtreeIfNeeded()
        }

        func stored() -> [String: Double] {
            defaults.dictionary(forKey: "WorkspaceSplit.Test") as? [String: Double] ?? [:]
        }
    }

    /// The IDE's arrangement: the graph takes what is left, the Inspector and Viewer can close.
    private func panes(inspector: Bool = true, viewer: Bool = true, shown: Shown) -> [WorkspacePane] {
        [
            WorkspacePane(id: "graph", minWidth: 360, idealWidth: 600, holdingPriority: .init(250),
                          content: AnyView(Color.clear)),
            WorkspacePane(id: "inspector", minWidth: 260, maxWidth: 440, idealWidth: 300, holdingPriority: .init(270),
                          isShown: inspector, setShown: { shown.calls.append(("inspector", $0)) },
                          content: AnyView(Color.clear)),
            WorkspacePane(id: "viewer", minWidth: 200, idealWidth: 340, holdingPriority: .init(265),
                          isShown: viewer, setShown: { shown.calls.append(("viewer", $0)) },
                          content: AnyView(Color.clear)),
        ]
    }

    private func makeRig(width: CGFloat = 1200, stored: [String: Double]? = nil) -> Rig {
        // One suite for every test, cleared at each one's start and end: macOS leaves an empty
        // file for each suite it has removed, so a suite per test left one per test.
        let suite = "WorkspaceSplitTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        if let stored { defaults.set(stored, forKey: "WorkspaceSplit.Test") }
        let shown = Shown()
        let controller = WorkspaceSplitController(name: "Test", defaults: defaults)
        controller.update(panes(shown: shown), animated: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: 600))
        let rig = Rig(controller: controller, window: window, defaults: defaults, suite: suite, shown: shown)
        rig.layout()
        return rig
    }

    @Test func sidePanesOpenAtTheirWidthsAndTheFirstTakesTheRest() {
        let rig = makeRig()
        #expect(rig.width(1) == 300)
        #expect(rig.width(2) == 340)
        let dividers = rig.controller.splitView.dividerThickness * 2
        #expect(rig.width(0) == 1200 - 300 - 340 - dividers)
    }

    @Test func aDragMovesOnlyThePanesBesideTheDividerWithinTheirLimits() {
        let rig = makeRig()
        let graph = rig.width(0)
        rig.controller.beginDrag(1, 2)
        rig.controller.dragged(by: -100)
        rig.layout()
        // The Inspector stops at its minimum; the Viewer takes what it gave up; the graph stays.
        #expect(rig.width(1) == 260)
        #expect(rig.width(2) == 380)
        #expect(rig.width(0) == graph)

        rig.controller.beginDrag(0, 1)
        rig.controller.dragged(by: -50)
        rig.layout()
        #expect(rig.width(0) == graph - 50)
        #expect(rig.width(1) == 310)
        #expect(rig.width(2) == 380)
    }

    @Test func aDragKeepsOnlyTheWidthsItChangedMergedWithWhatIsStored() {
        let rig = makeRig(stored: ["other": 123])
        rig.controller.beginDrag(1, 2)
        rig.controller.dragged(by: 20)
        rig.controller.endDrag()
        #expect(rig.stored() == ["other": 123, "inspector": 320, "viewer": 320])

        // Another window's drag since this one opened is kept when this one saves again.
        rig.defaults.set(["other": 123, "inspector": 320, "viewer": 320, "elsewhere": 7], forKey: "WorkspaceSplit.Test")
        rig.controller.beginDrag(1, 2)
        rig.controller.dragged(by: -10)
        rig.controller.endDrag()
        #expect(rig.stored() == ["other": 123, "inspector": 310, "viewer": 330, "elsewhere": 7])
    }

    @Test func aPressOnADividerThatDoesNotMoveKeepsNothing() {
        let rig = makeRig()
        rig.controller.beginDrag(1, 2)
        rig.controller.dragged(by: 0)
        rig.controller.endDrag()
        #expect(rig.stored().isEmpty)
    }

    @Test func aClosedPaneOpensAgainAtItsKeptWidth() {
        let rig = makeRig(stored: ["inspector": 400])
        #expect(rig.width(1) == 400)
        rig.controller.update(panes(inspector: false, shown: rig.shown), animated: false)
        rig.layout()
        #expect(rig.controller.splitViewItems[1].isCollapsed)
        #expect(rig.width(2) == 340)
        rig.controller.update(panes(inspector: true, shown: rig.shown), animated: false)
        rig.layout()
        #expect(!rig.controller.splitViewItems[1].isCollapsed)
        #expect(rig.width(1) == 400)
        #expect(rig.width(2) == 340)
        #expect(rig.shown.calls.isEmpty)
    }

    @Test func draggingAPaneUnderHalfItsMinimumClosesIt() {
        let rig = makeRig()
        rig.controller.beginDrag(1, 2)
        rig.controller.dragged(by: 100)
        rig.layout()
        #expect(rig.width(1) == 400)
        rig.controller.dragged(by: 260)
        rig.layout()
        // The Inspector goes back to the width it had when the drag began.
        #expect(rig.width(1) == 300)
        #expect(rig.shown.calls.count == 1)
        #expect(rig.shown.calls.first?.0 == "viewer" && rig.shown.calls.first?.1 == false)
        // The rest of that drag changes nothing and keeps nothing.
        rig.controller.dragged(by: 280)
        rig.controller.endDrag()
        #expect(rig.shown.calls.count == 1)
        #expect(rig.stored().isEmpty)
    }

    @Test func inANarrowWindowADragStillMovesOnlyThePanesBesideIt() {
        // Too narrow for the graph's minimum and both kept widths: one of them is squeezed.
        let rig = makeRig(width: 1100, stored: ["inspector": 440, "viewer": 340])
        let viewer = rig.width(2), inspector = rig.width(1), graph = rig.width(0)
        #expect(graph == 360)
        #expect(inspector + viewer < 780)
        rig.controller.beginDrag(0, 1)
        rig.controller.dragged(by: 30)
        rig.layout()
        #expect(rig.width(0) == 390)
        #expect(rig.width(1) == inspector - 30)
        #expect(rig.width(2) == viewer)
    }

    @Test func aPressThatSqueezedPanesHeldGivesThemTheirWidthsBack() {
        let rig = makeRig(width: 1100, stored: ["inspector": 440, "viewer": 340])
        // A press that does not move holds nothing: a wider window gives both panes their room.
        rig.controller.beginDrag(1, 2)
        rig.controller.endDrag()
        rig.window.setContentSize(NSSize(width: 1600, height: 600))
        rig.layout()
        #expect(rig.width(1) == 440)
        #expect(rig.width(2) == 340)

        // Squeezed again, a drag keeps the widths it gave the two panes beside it, and the
        // pane it held gets its own back.
        rig.window.setContentSize(NSSize(width: 1100, height: 600))
        rig.layout()
        let inspector = rig.width(1)
        rig.controller.beginDrag(0, 1)
        rig.controller.dragged(by: 30)
        rig.controller.endDrag()
        rig.window.setContentSize(NSSize(width: 1600, height: 600))
        rig.layout()
        #expect(rig.width(1) == inspector - 30)
        #expect(rig.width(2) == 340)
    }

    @Test func aPressOnADividerDragsItAndKeepsTheWidths() {
        let rig = makeRig()
        let edge = rig.divider(after: 0), graph = rig.width(0)
        #expect(rig.mouse(.leftMouseDown, at: edge))
        #expect(rig.mouse(.leftMouseDragged, at: edge - 40))
        #expect(rig.mouse(.leftMouseUp, at: edge - 40))
        rig.layout()
        #expect(rig.width(0) == graph - 40)
        #expect(rig.width(1) == 340)
        #expect(rig.stored() == ["inspector": 340])
        // With the drag over, the next drag is the pane's.
        #expect(!rig.mouse(.leftMouseDragged, at: edge))
    }

    @Test func pressesOffTheDividerOrUnderSomethingOverItAreLeftAlone() {
        let rig = makeRig()
        let edge = rig.divider(after: 0)
        // Into a pane past the divider's few points: the pane's.
        #expect(!rig.mouse(.leftMouseDown, at: edge - 10))
        #expect(!rig.mouse(.leftMouseDown, at: edge + 10))
        // Under a view drawn over the split (a HUD, the toolbar): that view's.
        let frame = rig.window.contentView!.superview!
        let cover = NSView(frame: NSRect(x: edge - 50, y: 0, width: 100, height: 600))
        frame.addSubview(cover)
        #expect(!rig.mouse(.leftMouseDown, at: edge))
        cover.removeFromSuperview()
        #expect(rig.mouse(.leftMouseDown, at: edge))
        _ = rig.mouse(.leftMouseUp, at: edge)
    }

    @Test func aDoubleClickOnADividerIsUsedUpWithoutADrag() {
        let rig = makeRig()
        let edge = rig.divider(after: 1), inspector = rig.width(1)
        #expect(rig.mouse(.leftMouseDown, at: edge, clickCount: 2))
        #expect(!rig.mouse(.leftMouseDragged, at: edge + 30))
        rig.layout()
        #expect(rig.width(1) == inspector)
    }

    @Test func aDragTheWorkspaceLeavesEnds() {
        let rig = makeRig()
        let edge = rig.divider(after: 1)
        #expect(rig.mouse(.leftMouseDown, at: edge))
        #expect(rig.mouse(.leftMouseDragged, at: edge + 20))
        rig.controller.viewDidDisappear()
        // Its release was never seen; the next drag in the workspace is not taken for it.
        #expect(!rig.mouse(.leftMouseDragged, at: edge + 60))
        #expect(rig.stored() == ["inspector": 320, "viewer": 320])
    }

    @Test func widthsThatAreNotFiniteAreDropped() {
        let rig = makeRig(stored: ["inspector": .infinity, "viewer": .nan])
        #expect(rig.width(1) == 300)
        #expect(rig.width(2) == 340)
    }
}
