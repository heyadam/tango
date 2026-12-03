import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
@testable import PaperHost
import PaperModel
@testable import PaperEditor

/// The Viewer and the pictures of a prototype run on `PrototypeHost`, as the phone does.
@Suite struct ViewerHostTests {
    private let frame = ViewerSnapshot.frameLength

    private func viewer(_ store: DocumentStore) -> ViewerView {
        let screen = store.document.screen.value(.size).sizeValue
        let view = ViewerView(store: store, sendsRequests: false)
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: screen.width, height: screen.height)
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// A button with an Interaction patch counting its taps.
    private func buttonStore() -> DocumentStore {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_view", "kind": "view", "name": "Button", "ref": "button", "properties": [
                "x": 100, "y": 100, "width": 200, "height": 200,
            ]],
            ["op": "add_patch", "kind": "interaction", "view": "button", "ref": "touch"],
            ["op": "add_patch", "kind": "counter", "ref": "count"],
            ["op": "connect", "from": "touch", "output": "tap", "to": "count", "input": "increase"],
        ]])
        #expect(!result.isError, "\(result.text)")
        return store
    }

    private func output(_ kind: String, _ port: String, in view: ViewerView, _ store: DocumentStore) -> Value {
        let node = store.document.graph.patches.first { $0.kind == kind }
        return node.flatMap { view.runtime.outputValue(PortRef(node: $0.id, port: port)) } ?? .number(-1)
    }

    // MARK: Pictures

    @Test func aPictureIsSRGBWithTheDocumentsOwnValues() throws {
        var square = Layer.new(.view, name: "Square")
        square.properties[.fill] = .color(ColorValue(red: 0.2, green: 0.6, blue: 0.9))
        square.properties[.size] = .size(Size2(width: 200, height: 200))
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(Size2(width: 200, height: 200))
        screen.children = [square]
        let bitmap = try #require(ViewerSnapshot.bitmap(of: PaperModel.Document(screen: screen), margin: 10))
        // Called what it is, not the device's space: the same as the phone's pictures.
        let image = try #require(bitmap.cgImage)
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        #expect(bitmap.colorSpace.cgColorSpace?.name == CGColorSpace.sRGB)
        // The values are the document's, as they were in the device's space.
        let data = try #require(image.dataProvider?.data as Data?)
        func pixel(_ x: Int, _ y: Int) -> [Int] {
            let at = y * image.bytesPerRow + x * image.bitsPerPixel / 8
            return (0..<3).map { Int(data[at + $0]) }
        }
        #expect(pixel(110, 110) == [51, 153, 230])
        let read = try #require(bitmap.sRGBColorAt(x: 110, y: 110))
        #expect(abs(read.redComponent - 0.2) < 0.01 && abs(read.greenComponent - 0.6) < 0.01 && abs(read.blueComponent - 0.9) < 0.01)
        // Around the screen is the Viewer's backdrop.
        #expect(pixel(3, 3) == pixel(206, 206))
        #expect(pixel(3, 3)[0] < 60)
    }

    @Test func aRunFromAScreenOfAFlowStartsAsARunFromTheFirstDoes() throws {
        let store = DocumentStore(package: DocumentPackage(document: try #require(Gallery.item("flow")).make()))
        let second = try #require(store.screens.dropFirst().first)
        let fromStart = ViewerSnapshot.host(of: store.document, assets: [:], registry: .standard, margin: 0, startScreen: nil)
        let fromSecond = ViewerSnapshot.host(of: store.document, assets: [:], registry: .standard, margin: 0, startScreen: second.id)
        // Both had a first frame of no time and one of a sixtieth, as a replay does.
        #expect(fromSecond.runtime.navigation.current == second.id)
        #expect(fromSecond.runtime.frameCount == fromStart.runtime.frameCount)
        #expect(abs(fromSecond.runtime.time - fromStart.runtime.time) < 1e-9)
        #expect(abs(fromStart.runtime.time - frame) < 1e-9)
    }

    // MARK: The Viewer

    @Test func aTapHoldsTheFingerDownForAFrameAsTheHiddenRunDoes() {
        let store = buttonStore()
        let view = viewer(store)
        view.advance(by: frame)
        view.tap(at: Point2(x: 200, y: 200))
        view.advance(by: frame)
        // The prototype saw the finger down before it lifted.
        #expect(output("interaction", "down", in: view, store).boolValue)
        view.advance(by: frame)
        #expect(!output("interaction", "down", in: view, store).boolValue)
        #expect(output("counter", "value", in: view, store).numberValue == 1)
        // Two taps before a frame are still two, each with its own frame down.
        view.tap(at: Point2(x: 200, y: 200))
        view.tap(at: Point2(x: 200, y: 200))
        for _ in 0..<6 { view.advance(by: frame) }
        #expect(output("counter", "value", in: view, store).numberValue == 3)
        // And the hidden run agrees on what a tap does.
        let hidden = ViewerSnapshot.host(of: store.runtimeDocument, assets: [:], registry: .standard, margin: 0, startScreen: nil)
        for beat in ViewerSnapshot.beats(for: [.tap(Point2(x: 200, y: 200)), .wait(frame * 2)]) {
            guard case let .frame(beat) = beat else { continue }
            for event in beat.events { hidden.runtime.send(event) }
            hidden.step(dt: frame)
        }
        let counter = store.document.graph.patches.first { $0.kind == "counter" }!
        #expect(hidden.runtime.outputValue(PortRef(node: counter.id, port: "value"))?.numberValue == 1)
    }

    @Test func aScreenThatChangesSizeIsFittedAgainOnTheNextFrame() {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        let view = viewer(store)
        #expect(view.host.scale == 1)
        let size = store.document.screen.value(.size).sizeValue
        var document = store.runtimeDocument
        document.screen.set(.size, .size(Size2(width: size.width * 2, height: size.height * 2)))
        // No layout pass comes (no window): the frame itself fits the bigger screen.
        view.update(document: document, restartToken: store.restartToken)
        view.advance(by: frame)
        #expect(view.host.scale == 0.5)
    }

    @Test func startingOverStopsWhatAIPatchesWereDoing() async {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        let view = viewer(store)
        // The Viewer's AI service and its host share Apple's models.
        #expect(view.ai.apple === view.host.apple)
        var cancelled = false
        view.host.apple.run(UUID()) {
            try? await Task.sleep(for: .seconds(60))
            cancelled = Task.isCancelled
        }
        #expect(view.host.apple.isBusy)
        // An edit keeps it going.
        view.update(document: store.runtimeDocument, restartToken: store.restartToken)
        #expect(view.host.apple.isBusy)
        store.restartPrototype()
        view.update(document: store.runtimeDocument, restartToken: store.restartToken)
        #expect(!view.host.apple.isBusy)
        await eventually { cancelled }
        #expect(cancelled)
    }

    @Test func twoViewersOfADocumentDoNotCutEachOtherOff() throws {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.card().document))
        UserDefaults.standard.removeObject(forKey: ViewerView.showsAssistantTouchesKey)
        let first = viewer(store)
        let second = viewer(store)
        // The newest feeds the patch graph and plays the assistant's replays.
        #expect(store.runtime === second.runtime)
        store.replayInViewer([.tap(Point2(x: 200, y: 400))])
        #expect(second.isReplaying && !first.isReplaying)
        second.cancelReplay()
        // New patch definitions reach both.
        let registry = Fixture.registry(try Fixture.package())
        store.setRegistry(registry)
        #expect(first.host.registry.extensions == registry.extensions)
        #expect(second.host.registry.extensions == registry.extensions)
        // Closing the newest hands everything back to the one before, not to nothing.
        second.stop()
        #expect(store.runtime === first.runtime)
        store.replayInViewer([.tap(Point2(x: 200, y: 400))])
        #expect(first.isReplaying)
        first.cancelReplay()
        // Only the Viewer the store shows moves its live values on.
        let before = store.liveTick
        for _ in 0..<8 { second.advance(by: frame) }
        #expect(store.liveTick == before)
        for _ in 0..<8 { first.advance(by: frame) }
        #expect(store.liveTick != before)
        first.stop()
        #expect(store.runtime == nil)
    }
}
