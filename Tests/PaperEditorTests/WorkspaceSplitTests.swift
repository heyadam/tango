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

    struct Rig {
        let controller: WorkspaceSplitController
        let window: NSWindow
        let defaults: UserDefaults
        let shown: Shown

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

    private func makeRig(width: CGFloat = 1200, stored: [String: Double]? = nil, defaults given: UserDefaults? = nil) -> Rig {
        let defaults = given ?? UserDefaults(suiteName: "WorkspaceSplitTests.\(UUID().uuidString)")!
        if let stored { defaults.set(stored, forKey: "WorkspaceSplit.Test") }
        let shown = Shown()
        let controller = WorkspaceSplitController(name: "Test", defaults: defaults)
        controller.update(panes(shown: shown), animated: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: width, height: 600))
        let rig = Rig(controller: controller, window: window, defaults: defaults, shown: shown)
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
}
