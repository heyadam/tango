import AppKit
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// A trackpad pinch or twist over the Viewer: AppKit's two gestures are one pinch to the
/// prototype. Either one stopped the app, since the handler read a flag it had lent out.
@Suite struct ViewerPinchTests {
    nonisolated final class Gesture: NSEvent {
        nonisolated(unsafe) var step: NSEvent.Phase = []
        nonisolated(unsafe) var spread: CGFloat = 0
        nonisolated(unsafe) var turn: Float = 0
        override var phase: NSEvent.Phase { step }
        override var magnification: CGFloat { spread }
        override var rotation: Float { turn }
        override var locationInWindow: NSPoint { NSPoint(x: 40, y: 40) }
        override var modifierFlags: NSEvent.ModifierFlags { [] }
    }

    func gesture(_ phase: NSEvent.Phase, spread: CGFloat = 0, turn: Float = 0) -> Gesture {
        let event = Gesture()
        event.step = phase
        event.spread = spread
        event.turn = turn
        return event
    }

    @Test func spreadingAndTurningAreOnePinch() {
        let store = DocumentStore()
        let viewer = ViewerView(store: store)
        viewer.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        viewer.magnify(with: gesture(.began, spread: 0.2))
        viewer.rotate(with: gesture(.began, turn: 10))
        viewer.magnify(with: gesture(.changed, spread: 0.1))
        viewer.rotate(with: gesture(.ended))
        viewer.magnify(with: gesture(.ended))
        // And again, from the start: the first pinch was let go of.
        viewer.rotate(with: gesture(.began, turn: -5))
        viewer.rotate(with: gesture(.cancelled))
    }
}
