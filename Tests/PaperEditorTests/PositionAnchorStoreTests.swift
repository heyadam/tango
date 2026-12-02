import CoreGraphics
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// Commands that move views between containers keep a view whose anchor counts on its
/// parent (the position anchor) where it appears.
@Suite struct PositionAnchorStoreTests {
    func makeStore() -> (DocumentStore, UndoManager) {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    /// Where a view is drawn on the root, unrotated.
    func shown(_ id: LayerID, in store: DocumentStore) -> CGRect {
        let tree = ResolvedLayer(store.document.screen).laidOut()
        let size = tree.find(id)!.size
        return CGRect(x: 0, y: 0, width: size.width, height: size.height).applying(tree.transform(toRootFrom: id)!)
    }

    @Test func groupingAndUngroupingKeepAnchoredViewsInPlace() {
        let (store, undo) = makeStore()
        var a: LayerID!
        var b: LayerID!
        let container = store.containerForNewViews.id
        step(undo) {
            a = store.addLayer(.view, frame: CGRect(x: 20, y: 30, width: 50, height: 40), into: container)
            b = store.addLayer(.ellipse, frame: CGRect(x: 100, y: 200, width: 30, height: 30), into: container)
        }
        // Pinned to the bottom-right and the middle of what they are in.
        step(undo) {
            store.apply("Anchor") { document in
                document.screen.update(a) { $0.set(.anchor, .point(Point2(x: 1, y: 1))) }
                document.screen.update(b) { $0.set(.anchor, .point(Point2(x: 0.5, y: 0.5))) }
            }
        }
        let before = (shown(a, in: store), shown(b, in: store))

        var group: LayerID!
        step(undo) { group = store.groupViews([a, b]) }
        #expect(group != nil)
        #expect(store.document.screen.parent(of: a)?.id == group)
        #expect(shown(a, in: store) == before.0)
        #expect(shown(b, in: store) == before.1)

        step(undo) { store.ungroup(group) }
        #expect(store.document.screen.parent(of: a)?.id == container)
        #expect(shown(a, in: store) == before.0)
        #expect(shown(b, in: store) == before.1)
    }

    @Test func ungroupingAStackKeepsItsAnchoredChildrenWhereTheStackPutThem() {
        let (store, undo) = makeStore()
        let container = store.containerForNewViews.id
        var stack = Layer.new(.stack)
        stack.set(.position, .point(Point2(x: 40, y: 60)))
        stack.set(.size, .size(Size2(width: 200, height: 300)))
        for _ in 0..<2 {
            var box = Layer.new(.view)
            box.set(.size, .size(Size2(width: 50, height: 40)))
            box.set(.anchor, .point(Point2(x: 0.5, y: 0.5)))
            stack.children.append(box)
        }
        let ids = stack.children.map(\.id)
        step(undo) { store.apply("Stack") { $0.screen.insert(stack, into: container) } }
        let before = ids.map { shown($0, in: store) }

        // Grouping arranged siblings covers where the stack put them.
        var group: LayerID!
        step(undo) { group = store.groupViews(Set(ids)) }
        #expect(ids.map { shown($0, in: store) } == before)
        step(undo) { store.ungroup(group) }
        #expect(ids.map { shown($0, in: store) } == before)

        // Ungrouping the stack itself leaves them free, where they were.
        step(undo) { store.ungroup(stack.id) }
        #expect(store.document.screen.parent(of: ids[0])?.id == container)
        #expect(ids.map { shown($0, in: store) } == before)
    }

    @Test func groupingAnchoredTextThatFitsItsWordsKeepsItInPlace() {
        let (store, undo) = makeStore()
        let container = store.containerForNewViews.id
        // Stored far wider than its words, so layout measures it narrower.
        var label = Layer.new(.text)
        label.set(.text, .text("Hi"))
        label.set(.widthMode, .text("Auto"))
        label.set(.size, .size(Size2(width: 300, height: 30)))
        label.set(.anchor, .point(Point2(x: 0.5, y: 0.5)))
        label.set(.position, .point(Point2(x: 10, y: 20)))
        var box = Layer.new(.view)
        box.set(.size, .size(Size2(width: 40, height: 40)))
        step(undo) { store.apply("Views") { $0.screen.insert(label, into: container); $0.screen.insert(box, into: container) } }
        let before = shown(label.id, in: store)
        #expect(before.width < 300)

        var group: LayerID!
        step(undo) { group = store.groupViews([label.id, box.id]) }
        #expect(shown(label.id, in: store) == before)
        step(undo) { store.ungroup(group) }
        #expect(shown(label.id, in: store) == before)
    }

    @Test func theAgentIsWarnedByWhereAViewIsDrawnNotByItsNumbers() {
        func warns(_ x: Double, _ y: Double) -> Bool {
            let store = DocumentStore()
            let toolbox = AssistantToolbox(store: store)
            let result = toolbox.call("edit_document", input: ["operations": [
                ["op": "add_view", "ref": "pinned", "kind": "view", "name": "Pinned",
                 "properties": ["anchor": ["x": 1, "y": 1], "x": x, "y": y, "width": 120, "height": 40]],
            ]])
            return result.text.contains("outside the screen")
        }
        // Pinned 16 points in from the bottom-right: on screen though its numbers are negative.
        #expect(!warns(-16, -16))
        #expect(!warns(-200, -40))
        // Pushed past the right edge: off screen though its numbers are small.
        #expect(warns(130, 0))
    }

    @Test func groupingInsideAStackAndUngroupingAnAnchoredGroupKeepViewsInPlace() {
        let (store, undo) = makeStore()
        let container = store.containerForNewViews.id
        var stack = Layer.new(.stack)
        stack.set(.position, .point(Point2(x: 20, y: 40)))
        stack.set(.size, .size(Size2(width: 200, height: 300)))
        for _ in 0..<3 {
            var box = Layer.new(.view)
            box.set(.size, .size(Size2(width: 60, height: 40)))
            stack.children.append(box)
        }
        let stacked = stack.children.map(\.id)
        // A group pinned to the bottom-right, holding views pinned to its middle and corner.
        var group = Layer.new(.view)
        group.set(.size, .size(Size2(width: 120, height: 80)))
        group.set(.anchor, .point(Point2(x: 1, y: 1)))
        group.set(.position, .point(Point2(x: -30, y: -60)))
        for anchor in [Point2(x: 0.5, y: 0.5), Point2(x: 1, y: 0)] {
            var inside = Layer.new(.view)
            inside.set(.size, .size(Size2(width: 30, height: 20)))
            inside.set(.anchor, .point(anchor))
            group.children.append(inside)
        }
        let grouped = group.children.map(\.id)
        step(undo) {
            store.apply("Views") { document in
                document.screen.insert(stack, into: container)
                document.screen.insert(group, into: container)
            }
        }
        let all = stacked + grouped
        let before = all.map { shown($0, in: store) }

        // Two of the stack's children grouped: the group takes their place in the stack.
        var made: LayerID!
        step(undo) { made = store.groupViews(Set(stacked.prefix(2))) }
        #expect(store.document.screen.parent(of: made)?.id == stack.id)
        #expect(all.map { shown($0, in: store) } == before)
        step(undo) { store.ungroup(made) }
        #expect(all.map { shown($0, in: store) } == before)

        // The anchored group let go: its views stay where they were drawn.
        step(undo) { store.ungroup(group.id) }
        #expect(store.document.screen.parent(of: grouped[0])?.id == container)
        #expect(all.map { shown($0, in: store) } == before)
    }
}
