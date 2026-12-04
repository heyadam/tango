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
        // A view that covers the screen and listens for a pinch, wherever the pointer is.
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: -2000, y: -2000)), .size: .size(Size2(width: 6000, height: 6000)),
        ])
        let pinch = PatchNode(kind: "pinch", position: .zero, layerID: card.id)
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [pinch]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let viewer = ViewerView(store: store)
        viewer.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let runtime = viewer.runtime
        func out(_ port: String) -> Value {
            runtime.tick(dt: 1.0 / 60)
            return runtime.outputValue(PortRef(node: pinch.id, port: port)) ?? .text("missing")
        }
        #expect(!out("pinching").boolValue)

        viewer.magnify(with: gesture(.began, spread: 0.2))
        #expect(out("pinching").boolValue)
        #expect(abs(out("scale").numberValue - 1.2) < 0.0001)
        // Turning joins the pinch under way: the scale is kept, not begun again.
        viewer.rotate(with: gesture(.began, turn: 10))
        #expect(abs(out("scale").numberValue - 1.2) < 0.0001)
        #expect(abs(out("rotation").numberValue + 10) < 0.0001)
        viewer.magnify(with: gesture(.changed, spread: 0.1))
        #expect(abs(out("scale").numberValue - 1.32) < 0.0001)
        // It lasts until both are over.
        viewer.rotate(with: gesture(.ended))
        #expect(out("pinching").boolValue)
        viewer.magnify(with: gesture(.ended))
        #expect(!out("pinching").boolValue)

        // The next one starts from nothing.
        viewer.rotate(with: gesture(.began, turn: -5))
        #expect(out("pinching").boolValue)
        #expect(abs(out("rotation").numberValue - 5) < 0.0001)
        viewer.rotate(with: gesture(.cancelled))
        #expect(!out("pinching").boolValue)
    }
}
