import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperModel
@testable import PaperEditor

/// What the person does to one prototype in the Viewer is done to the others shown
/// beside it, and drawn there as ghost fingers.
@Suite struct TouchMirrorTests {
    private func cardStore() -> DocumentStore {
        DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
    }

    private func viewer(_ store: DocumentStore) -> ViewerView {
        let screen = store.document.screen.value(.size).sizeValue
        let view = ViewerView(store: store, sendsRequests: false)
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: screen.width, height: screen.height)
        view.layoutSubtreeIfNeeded()
        view.advance(by: 1.0 / 60)
        return view
    }

    /// The deck's mirror, which a Viewer does not keep alive: its deck does.
    private let shared = TouchMirror()

    /// Two prototypes of the card example in one deck's mirror.
    private func pair(in mirror: TouchMirror? = nil) -> (ViewerView, ViewerView, TouchMirror) {
        let mirror = mirror ?? shared
        let first = viewer(cardStore()), second = viewer(cardStore())
        mirror.join(first)
        mirror.join(second)
        return (first, second, mirror)
    }

    private func cardHeight(_ view: ViewerView) -> Double {
        view.runtime.resolved.children.first { $0.name == "Card" }?.size.height ?? 0
    }

    /// The middle of the card, in screen points.
    private func middle(_ view: ViewerView) throws -> Point2 {
        let card = try #require(view.runtime.resolved.children.first { $0.name == "Card" })
        return Point2(x: card.position.x + card.size.width / 2, y: card.position.y + card.size.height / 2)
    }

    /// A mouse event at a screen point of a prototype that fills its view.
    private func event(_ type: NSEvent.EventType, _ point: Point2, in view: ViewerView, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: point.x, y: view.bounds.height - point.y), modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    private func run(_ views: [ViewerView], _ seconds: Double) {
        for _ in 0..<Int(seconds * 60) { for view in views { view.advance(by: 1.0 / 60) } }
    }

    @Test func aTouchOnOnePrototypeIsDoneToTheOthersAndDrawnThere() throws {
        let (first, second, _) = pair()
        let closed = cardHeight(second)
        let point = try middle(first)

        first.mouseDown(with: event(.leftMouseDown, point, in: first))
        // The other shows the finger where it is; the one being touched has the cursor.
        let ghost = try #require(second.ghostFingerPositions.first)
        #expect(abs(ghost.x - point.x) < 0.5 && abs(ghost.y - (second.bounds.height - point.y)) < 0.5)
        #expect(first.ghostFingerPositions.isEmpty)
        run([first, second], 0.05)
        first.mouseUp(with: event(.leftMouseUp, point, in: first))
        // Lifted, it fades where it was instead of vanishing, then is gone.
        #expect(second.ghostFingerPositions.count == 1)
        run([first, second], 1)
        #expect(second.ghostFingerPositions.isEmpty)
        // The tap opened the card in both.
        #expect(cardHeight(first) > closed + 100)
        #expect(cardHeight(second) > closed + 100)
        #expect(!second.runtime.needsAnotherFrame || cardHeight(second) > closed)
    }

    @Test func aTapThatIsNotTheMousesIsMirroredToo() throws {
        let (first, second, _) = pair()
        let closed = cardHeight(second)
        first.tap(at: try middle(first))
        run([first, second], 1)
        #expect(cardHeight(first) > closed + 100 && cardHeight(second) > closed + 100)
    }

    @Test func aDragMovesTheGhostAndTwoFingersAreTwo() throws {
        let (first, second, _) = pair()
        let from = Point2(x: 100, y: 300), to = Point2(x: 160, y: 340)
        first.mouseMoved(with: event(.mouseMoved, from, in: first, .option))
        first.mouseDown(with: event(.leftMouseDown, from, in: first, .option))
        // The pointer's finger and its twin through the middle of the screen.
        #expect(second.ghostFingerPositions.count == 2)
        first.mouseDragged(with: event(.leftMouseDragged, to, in: first, .option))
        let ghost = try #require(second.ghostFingerPositions.first)
        #expect(abs(ghost.x - to.x) < 0.5 && abs(ghost.y - (second.bounds.height - to.y)) < 0.5)
        first.mouseUp(with: event(.leftMouseUp, to, in: first, .option))
        run([first, second], 1)
        #expect(second.ghostFingerPositions.isEmpty)
    }

    @Test func aPointerThatIsNotTouchingIsShownAsARingOfItsOwn() throws {
        let (first, second, _) = pair()
        let closed = cardHeight(second)
        let over = Point2(x: 120, y: 640), on = try middle(first)
        func near(_ a: CGPoint?, _ point: Point2) -> Bool {
            guard let a else { return false }
            return abs(a.x - point.x) < 0.5 && abs(a.y - (second.bounds.height - point.y)) < 0.5
        }
        #expect(second.ghostPointerPosition == nil)
        // The card example has no Hover patch: the ring shows all the same, and costs no frames.
        first.mouseMoved(with: event(.mouseMoved, over, in: first))
        #expect(near(second.ghostPointerPosition, over))
        #expect(second.ghostFingerPositions.isEmpty && first.ghostPointerPosition == nil)
        run([first, second], 0.2)
        #expect(!second.runtime.needsAnotherFrame && cardHeight(second) == closed)

        // Pressing, the finger's ring stands for it; lifted, the pointer is where the finger was.
        first.mouseMoved(with: event(.mouseMoved, on, in: first))
        first.mouseDown(with: event(.leftMouseDown, on, in: first))
        #expect(second.ghostPointerPosition == nil && second.ghostFingerPositions.count == 1)
        first.mouseDragged(with: event(.leftMouseDragged, over, in: first))
        first.mouseUp(with: event(.leftMouseUp, over, in: first))
        #expect(near(second.ghostPointerPosition, over))

        // A pointer drifting past is not the person taking over what the assistant shows.
        second.replay([.wait(0.2), .tap(Point2(x: 5, y: 5)), .wait(5)])
        first.mouseMoved(with: event(.mouseMoved, on, in: first))
        #expect(second.isReplaying && near(second.ghostPointerPosition, on))
        second.cancelReplay()

        // Off the prototype, it is gone.
        first.mouseExited(with: event(.mouseMoved, over, in: first))
        #expect(second.ghostPointerPosition == nil)
        // And with mirroring switched off.
        first.mouseMoved(with: event(.mouseMoved, over, in: first))
        #expect(second.ghostPointerPosition != nil)
        UserDefaults.standard.set(false, forKey: ViewerView.mirrorsTouchesKey)
        defer { UserDefaults.standard.removeObject(forKey: ViewerView.mirrorsTouchesKey) }
        first.mouseMoved(with: event(.mouseMoved, on, in: first))
        #expect(second.ghostPointerPosition == nil)
    }

    @Test func aPointerLeavingDuringAReplayIsNotLeftRestingInTheOthers() throws {
        let (first, second, _) = pair()
        let over = Point2(x: 120, y: 640)
        first.mouseMoved(with: event(.mouseMoved, over, in: first))
        #expect(second.ghostPointerPosition != nil)
        // The assistant starts showing something in the one under the pointer, which then leaves.
        first.replay([.wait(0.2), .tap(Point2(x: 5, y: 5)), .wait(5)])
        #expect(first.isReplaying)
        first.mouseExited(with: event(.mouseMoved, over, in: first))
        #expect(second.ghostPointerPosition == nil)
        #expect(first.isReplaying)
        first.cancelReplay()
    }

    @Test func aReleaseArrivesEvenWhileThePrototypeIsBeingTouchedItself() throws {
        let (first, second, _) = pair()
        let point = Point2(x: 100, y: 700)
        first.mouseDown(with: event(.leftMouseDown, point, in: first))
        #expect(second.ghostFingerPositions.count == 1)
        // Busy with a touch of its own, it takes nothing new, but lets go of what it held.
        second.mouseDown(with: event(.leftMouseDown, Point2(x: 300, y: 700), in: second))
        first.mouseDragged(with: event(.leftMouseDragged, Point2(x: 140, y: 700), in: first))
        first.mouseUp(with: event(.leftMouseUp, point, in: first))
        second.mouseUp(with: event(.leftMouseUp, Point2(x: 300, y: 700), in: second))
        run([first, second], 1)
        #expect(second.ghostFingerPositions.isEmpty && first.ghostFingerPositions.isEmpty)
        // Nothing is left down: a replay, which waits for the person's fingers, plays again.
        second.replay([.tap(point)])
        #expect(second.isReplaying)
        second.cancelReplay()
    }

    @Test func aViewerThatLeavesHoldingNothingTakesNothingWithIt() throws {
        let (first, second, mirror) = pair()
        let third = viewer(cardStore())
        mirror.join(third)
        let point = Point2(x: 100, y: 700)
        first.mouseDown(with: event(.leftMouseDown, point, in: first))
        #expect(second.ghostFingerPositions.count == 1)
        // A slot is replaced while the person drags on another: the drag goes on everywhere.
        third.stop()
        #expect(second.ghostFingerPositions.count == 1)
        first.mouseDragged(with: event(.leftMouseDragged, Point2(x: 160, y: 700), in: first))
        let ghost = try #require(second.ghostFingerPositions.first)
        #expect(abs(ghost.x - 160) < 0.5)
        first.mouseUp(with: event(.leftMouseUp, Point2(x: 160, y: 700), in: first))
    }

    @Test func aPointKeepsItsPlaceAcrossScreensOfDifferentSizes() throws {
        func store(_ size: Size2) -> DocumentStore {
            let screen = Layer(name: "Screen", kind: .screen, properties: [.size: .size(size)])
            return DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
        }
        let mirror = TouchMirror()
        let large = viewer(store(Size2(width: 400, height: 800))), small = viewer(store(Size2(width: 200, height: 400)))
        mirror.join(large)
        mirror.join(small)
        large.mouseDown(with: event(.leftMouseDown, Point2(x: 100, y: 200), in: large))
        // A quarter of the way across and down, in both.
        let ghost = try #require(small.ghostFingerPositions.first)
        #expect(abs(ghost.x - 50) < 0.5 && abs(ghost.y - (400 - 100)) < 0.5)
        large.mouseUp(with: event(.leftMouseUp, Point2(x: 100, y: 200), in: large))
    }

    @Test func nothingIsMirroredWithTheSettingOffAndSwitchingItOffLetsGo() throws {
        let (first, second, _) = pair()
        let closed = cardHeight(second)
        let point = try middle(first)
        #expect(TouchMirror.isOn)
        UserDefaults.standard.set(false, forKey: ViewerView.mirrorsTouchesKey)
        defer { UserDefaults.standard.removeObject(forKey: ViewerView.mirrorsTouchesKey) }
        first.mouseDown(with: event(.leftMouseDown, point, in: first))
        #expect(second.ghostFingerPositions.isEmpty)
        run([first, second], 0.05)
        first.mouseUp(with: event(.leftMouseUp, point, in: first))
        run([first, second], 1)
        #expect(cardHeight(first) > closed + 100)
        #expect(cardHeight(second) == closed)

        // Switched off while a finger is down: the others let go of theirs, without a tap.
        let another = TouchMirror()
        let (third, fourth, _) = pair(in: another)
        UserDefaults.standard.removeObject(forKey: ViewerView.mirrorsTouchesKey)
        third.mouseDown(with: event(.leftMouseDown, point, in: third))
        #expect(fourth.ghostFingerPositions.count == 1)
        run([third, fourth], 0.05)
        UserDefaults.standard.set(false, forKey: ViewerView.mirrorsTouchesKey)
        third.mouseUp(with: event(.leftMouseUp, point, in: third))
        run([third, fourth], 1)
        #expect(fourth.ghostFingerPositions.isEmpty)
        #expect(cardHeight(third) > closed + 100)
        #expect(cardHeight(fourth) == closed)
    }

    @Test func whatTheAssistantShowsIsNotMirroredAndAMirroredTouchEndsIt() throws {
        let (first, second, _) = pair()
        let closed = cardHeight(second)
        let point = try middle(first)
        first.replay([.tap(point), .wait(0.3)])
        var frames = 0
        while first.isReplaying, frames < 600 {
            first.advance(by: 1.0 / 60)
            second.advance(by: 1.0 / 60)
            #expect(second.ghostFingerPositions.isEmpty)
            frames += 1
        }
        run([first, second], 1)
        #expect(cardHeight(first) > closed + 100)
        #expect(cardHeight(second) == closed)

        // The prototype is the person's first, in every Viewer of the row.
        second.replay([.wait(0.2), .tap(Point2(x: 5, y: 5)), .wait(5)])
        #expect(second.isReplaying)
        first.mouseDown(with: event(.leftMouseDown, Point2(x: 5, y: 700), in: first))
        #expect(!second.isReplaying)
        // And nothing is replayed over a finger held there through another.
        second.replay([.tap(point)])
        #expect(!second.isReplaying)
        first.mouseUp(with: event(.leftMouseUp, Point2(x: 5, y: 700), in: first))
    }

    @Test func aViewerThatLeavesLetsGoOfWhatItHeldInTheOthers() throws {
        let (first, second, mirror) = pair()
        let closed = cardHeight(second)
        let point = try middle(first)
        first.mouseDown(with: event(.leftMouseDown, point, in: first))
        #expect(second.ghostFingerPositions.count == 1)
        run([first, second], 0.05)
        mirror.leave(first)
        run([second], 1)
        // Cancelled, not lifted: no tap happened there.
        #expect(second.ghostFingerPositions.isEmpty)
        #expect(cardHeight(second) == closed)
        // Out of the row, what it does stays with it.
        first.mouseUp(with: event(.leftMouseUp, point, in: first))
        first.mouseDown(with: event(.leftMouseDown, point, in: first))
        #expect(second.ghostFingerPositions.isEmpty)
        first.mouseUp(with: event(.leftMouseUp, point, in: first))
        // A Viewer that stops leaves by itself.
        let (third, fourth, other) = pair(in: TouchMirror())
        third.stop()
        #expect(other.viewers.count == 1 && other.viewers.first === fourth)
    }

    @Test func focusAndKeysAreMirrored() throws {
        func store() -> (DocumentStore, NodeID) {
            let field = Layer(name: "Field", kind: .textField, properties: [.size: .size(Size2(width: 390, height: 60))])
            var screen = Layer(name: "Screen", kind: .screen)
            screen.children = [field]
            let key = PatchNode(kind: "keyboard", position: .zero, inputs: ["key": .text("a")])
            let input = PatchNode(kind: "textInput", position: .zero, layerID: field.id)
            let document = PaperModel.Document(screen: screen, graph: Graph(nodes: [key, input]))
            return (DocumentStore(package: DocumentPackage(document: document)), key.id)
        }
        func keyEvent(_ type: NSEvent.EventType, _ characters: String) -> NSEvent {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
            )!
        }
        let (a, _) = store(), (b, key) = store()
        let mirror = TouchMirror()
        let first = viewer(a), second = viewer(b)
        mirror.join(first)
        mirror.join(second)
        func held() -> Bool { second.runtime.outputValue(PortRef(node: key, port: "down"))?.boolValue == true }

        // A tap on the field gives it the focus in both.
        let inField = Point2(x: 50, y: 30)
        first.mouseDown(with: event(.leftMouseDown, inField, in: first))
        run([first, second], 0.05)
        first.mouseUp(with: event(.leftMouseUp, inField, in: first))
        run([first, second], 0.1)
        #expect(first.runtime.isEditingText && second.runtime.isEditingText)

        // Out of the field, a key held on one is held on the other.
        let outside = Point2(x: 50, y: 400)
        first.mouseDown(with: event(.leftMouseDown, outside, in: first))
        run([first, second], 0.05)
        first.mouseUp(with: event(.leftMouseUp, outside, in: first))
        run([first, second], 0.1)
        #expect(!second.runtime.isEditingText)
        first.keyDown(with: keyEvent(.keyDown, "a"))
        run([first, second], 0.1)
        #expect(held())
        first.keyUp(with: keyEvent(.keyUp, "a"))
        run([first, second], 0.1)
        #expect(!held())

        // A key still held when its Viewer leaves the row is let go in the others.
        first.keyDown(with: keyEvent(.keyDown, "a"))
        run([first, second], 0.1)
        #expect(held())
        // Even when the pointer has since moved over another prototype, which broadcasts too.
        second.mouseMoved(with: event(.mouseMoved, outside, in: second))
        mirror.leave(first)
        run([second], 0.1)
        #expect(!held())
    }

    @Test func aTranscribePatchAlreadyRecordingGetsNoMicrophoneBesideTheDocument() throws {
        let node = PatchNode(kind: "aiTranscribe", position: .zero, inputs: ["record": .bool(true)])
        let document = PaperModel.Document(screen: Layer(name: "Screen", kind: .screen), graph: Graph(nodes: [node]))
        let store = DocumentStore(package: DocumentPackage(document: document))
        // Refused in the first frame, which runs as the Viewer is made.
        let view = ViewerView(store: store, usesMicrophone: false)
        defer { view.stop() }
        for _ in 0..<4 { view.advance(by: 1.0 / 60) }
        #expect(view.runtime.outputValue(PortRef(node: node.id, port: "error"))?.textValue == ViewerView.noMicrophoneBeside)
        #expect(view.runtime.outputValue(PortRef(node: node.id, port: "recording"))?.boolValue == false)
    }

    @Test func aPictureOfTheRowTouchesNoViewerThatIsOpen() throws {
        let store = cardStore()
        let open = viewer(store)
        store.viewerDeck.mirror.join(open)
        let closed = cardHeight(open)
        store.viewerDeck.add(ViewerSlot(id: "a", title: "A", store: cardStore()))
        // A tap in the picture's own row, and a length of time that is not a number.
        let picture = ViewerDeckPicture.bitmap(of: store, height: 200, tap: try middle(open), seconds: .nan)
        #expect(picture != nil)
        #expect(ViewerDeckPicture.bitmap(of: store, height: 200, tap: .zero, seconds: .infinity) != nil)
        for _ in 0..<30 { open.advance(by: 1.0 / 60) }
        #expect(open.ghostFingerPositions.isEmpty && cardHeight(open) == closed)
        // The picture's Viewers are gone from the store's mirror, which they never joined.
        #expect(store.viewerDeck.mirror.viewers.count == 1)
    }

    @Test func mirroredFingersStayOnScreenWhileAMovieWithoutTouchesIsMade() throws {
        let (first, second, _) = pair()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-\(UUID().uuidString.prefix(8)).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try second.startRecording(to: url, wallClock: false, touches: false)
        first.mouseDown(with: event(.leftMouseDown, Point2(x: 100, y: 700), in: first))
        // Left out of each picture of the movie, and back for the person once it is taken.
        run([first, second], 0.1)
        #expect(second.ghostFingerPositions.count == 1)
        first.mouseUp(with: event(.leftMouseUp, Point2(x: 100, y: 700), in: first))
        second.stop()
    }
}
