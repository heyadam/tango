import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// The position anchor (spec 13, "Coordinate conventions"; after Origami's): a view's
/// anchor names a point of the view and the same point of what it is in, and its position
/// is how far the first is from the second.
@Suite struct PositionAnchorTests {
    func view(_ width: Double, _ height: Double, anchor: Point2, at position: Point2, _ extra: [LayerProperty: Value] = [:]) -> Layer {
        Layer(kind: .view, properties: [
            .size: .size(Size2(width: width, height: height)),
            .anchor: .point(anchor),
            .position: .point(position),
        ].merging(extra) { _, new in new })
    }

    func container(_ width: Double, _ height: Double, _ children: [Layer]) -> Layer {
        var parent = Layer.new(.view)
        parent.set(.size, .size(Size2(width: width, height: height)))
        parent.children = children
        return parent
    }

    /// The child of the one container in a screen, laid out.
    func placed(_ parent: Layer) -> ResolvedLayer {
        ResolvedLayer(Layer(kind: .screen, children: [parent])).laidOut().children[0].children[0]
    }

    @Test func theAnchorCountsTheSamePointOnTheParent() {
        // Origami's table: each anchor with the position it pairs with.
        let cases: [(anchor: Point2, position: Point2, origin: CGPoint)] = [
            (Point2(x: 0.5, y: 0.5), .zero, CGPoint(x: 175, y: 375)),  // centered modal
            (.zero, Point2(x: 16, y: 16), CGPoint(x: 16, y: 16)),  // top-left button
            (Point2(x: 1, y: 1), Point2(x: -16, y: -16), CGPoint(x: 334, y: 734)),  // bottom-right button
            (Point2(x: 0.5, y: 1), .zero, CGPoint(x: 175, y: 750)),  // bottom bar
            (Point2(x: 0.5, y: 0), .zero, CGPoint(x: 175, y: 0)),  // top header
        ]
        for item in cases {
            let child = placed(container(400, 800, [view(50, 50, anchor: item.anchor, at: item.position)]))
            #expect(child.frame.origin == item.origin, "anchor \(item.anchor)")
        }
    }

    @Test func anAnchoredViewFollowsItsParentsSize() {
        let button = view(50, 50, anchor: Point2(x: 1, y: 1), at: Point2(x: -16, y: -16))
        #expect(placed(container(400, 800, [button])).frame.origin == CGPoint(x: 334, y: 734))
        #expect(placed(container(200, 300, [button])).frame.origin == CGPoint(x: 134, y: 234))
    }

    @Test func aViewOnTheScreenCountsOnTheScreen() {
        var screen = Layer(kind: .screen, children: [view(100, 40, anchor: Point2(x: 0.5, y: 1), at: Point2(x: 0, y: -20))])
        screen.set(.size, .size(Size2(width: 390, height: 844)))
        let tree = ResolvedLayer(screen).laidOut()
        #expect(tree.children[0].frame.origin == CGPoint(x: 145, y: 784))
        // Hit testing goes by where it is drawn.
        #expect(tree.children[0].hitTest(Point2(x: 195, y: 800)) == [tree.children[0].id])
    }

    @Test func aStacksChildCountsFromTheCornerItIsGiven() {
        var stack = Layer.new(.stack)
        stack.set(.size, .size(Size2(width: 300, height: 300)))
        stack.children = [view(40, 20, anchor: Point2(x: 0.5, y: 0.5), at: .zero), view(40, 20, anchor: .zero, at: .zero)]
        let tree = ResolvedLayer(Layer(kind: .screen, children: [stack])).laidOut().children[0]
        #expect(tree.children[0].frame.origin == CGPoint(x: 0, y: 0))
        #expect(tree.children[1].frame.origin == CGPoint(x: 0, y: 20))
        #expect(tree.children[0].anchorOffset == .zero)
    }

    @Test func anAbsoluteChildOfAStackCountsOnTheStack() {
        var stack = Layer.new(.stack)
        stack.set(.size, .size(Size2(width: 300, height: 200)))
        stack.children = [view(40, 20, anchor: Point2(x: 1, y: 0), at: Point2(x: -10, y: 10), [.absolute: .bool(true)])]
        let tree = ResolvedLayer(Layer(kind: .screen, children: [stack])).laidOut().children[0]
        #expect(tree.children[0].frame.origin == CGPoint(x: 250, y: 10))
    }

    @Test func rotationStillTurnsOnTheMiddle() {
        let child = placed(container(400, 800, [view(50, 50, anchor: Point2(x: 1, y: 1), at: .zero, [.rotation: .number(90)])]))
        let middle = CGPoint(x: 25, y: 25).applying(child.transformToParent)
        #expect(abs(middle.x - 375) < 1e-9 && abs(middle.y - 775) < 1e-9)
    }

    @Test func positionUndoesOrigin() {
        let size = Size2(width: 50, height: 30), parent = Size2(width: 400, height: 800)
        let anchor = Point2(x: 0.25, y: 1)
        let position = ResolvedLayer.position(placing: Point2(x: 120, y: 300), size: size, anchor: anchor, in: parent)
        let child = placed(container(400, 800, [view(50, 30, anchor: anchor, at: position)]))
        #expect(child.frame.origin == CGPoint(x: 120, y: 300))
        #expect(ResolvedLayer(view(50, 30, anchor: anchor, at: position)).frame(in: parent).origin == CGPoint(x: 120, y: 300))
    }

    @Test func aDocumentFromBeforeStaysWhereItWas() throws {
        // Saved with version 4, when the anchor named a point of the view only.
        var screen = Layer(kind: .screen, children: [
            view(100, 100, anchor: Point2(x: 0.5, y: 0.5), at: Point2(x: 200, y: 400)),
            container(200, 200, [view(20, 20, anchor: Point2(x: 1, y: 1), at: Point2(x: 190, y: 190))]),
        ])
        screen.set(.size, .size(Size2(width: 400, height: 800)))
        let old = try JSONSerialization.jsonObject(with: Document(screen: screen).encoded()) as! [String: Any]
        var file = old
        file["version"] = 4
        let reopened = try Document.decode(from: JSONSerialization.data(withJSONObject: file))
        #expect(reopened.version == Document.currentVersion)
        #expect(reopened.screen.children[0].value(.position).pointValue == .zero)
        #expect(reopened.screen.children[1].children[0].value(.position).pointValue == Point2(x: -10, y: -10))
        let after = ResolvedLayer(reopened.screen).laidOut()
        #expect(after.children[0].frame == CGRect(x: 150, y: 350, width: 100, height: 100))
        #expect(after.children[1].children[0].frame.origin == CGPoint(x: 170, y: 170))
        // Opened again at the current version, nothing moves a second time.
        let again = try Document.decode(from: reopened.encoded())
        #expect(again.screen.children[0].value(.position).pointValue == .zero)
    }

    /// A document written as version 4, read back now.
    func reopenedAsVersion4(_ document: Document) throws -> Document {
        var file = try JSONSerialization.jsonObject(with: document.encoded()) as! [String: Any]
        file["version"] = 4
        return try Document.decode(from: JSONSerialization.data(withJSONObject: file))
    }

    @Test func aViewAtTheDefaultPositionIsTurnedOverToo() throws {
        // No position of its own: it stood at (0, 0), its middle on the corner.
        var centered = Layer(kind: .view, properties: [
            .size: .size(Size2(width: 100, height: 100)), .anchor: .point(Point2(x: 0.5, y: 0.5)),
        ])
        centered.properties[.position] = nil
        var screen = Layer(kind: .screen, children: [centered])
        screen.set(.size, .size(Size2(width: 400, height: 800)))
        let reopened = try reopenedAsVersion4(Document(screen: screen))
        #expect(reopened.screen.children[0].value(.position).pointValue == Point2(x: -200, y: -400))
        #expect(ResolvedLayer(reopened.screen).laidOut().children[0].frame.origin == CGPoint(x: -50, y: -50))
    }

    @Test func theUpgradeStaysFinite() throws {
        var screen = Layer(kind: .screen, children: [
            container(1.7e308, 100, [view(10, 10, anchor: Point2(x: 1, y: 0), at: Point2(x: -1.7e308, y: 0))]),
        ])
        screen.set(.size, .size(Size2(width: 400, height: 800)))
        let reopened = try reopenedAsVersion4(Document(screen: screen))
        #expect(reopened.screen.children[0].children[0].value(.position).pointValue.x.isFinite)
        _ = try reopened.encoded()
    }

    @Test func aSketchsBaselineIsTurnedOverWithIt() throws {
        var screen = Layer(kind: .screen, children: [view(100, 100, anchor: Point2(x: 1, y: 1), at: Point2(x: 390, y: 790))])
        screen.set(.size, .size(Size2(width: 400, height: 800)))
        var document = Document(screen: screen)
        document.sketch = Sketch(baseline: Sketch.Baseline(document))
        let reopened = try reopenedAsVersion4(document)
        let moved = reopened.screen.children[0].value(.position).pointValue
        #expect(moved == Point2(x: -10, y: -10))
        // Nothing was changed since the baseline, so the two still agree.
        #expect(reopened.sketch?.baseline.screen.children[0].value(.position).pointValue == moved)
    }

    @Test func aMorphKeepsWhatIsPinnedInsideTheGrowingViewOnItsEdge() {
        func screen(card width: Double) -> Layer {
            var card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: width, height: 100))])
            card.children = [Layer(name: "Close", kind: .view, properties: [
                .size: .size(Size2(width: 20, height: 20)),
                .anchor: .point(Point2(x: 1, y: 0)), .position: .point(Point2(x: -10, y: 10)),
            ])]
            var page = Layer(name: "Screen", kind: .view, children: [card])
            page.page = true
            return page
        }
        let under = screen(card: 100), over = screen(card: 300)
        var root = Layer(kind: .screen, children: [under, over])
        root.set(.size, .size(Size2(width: 400, height: 800)))
        var tree = ResolvedLayer(root).laidOut()
        // Just begun: the card is drawn as it was, 100 wide, and the button rides its edge.
        tree.morph(over: over.id, under: under.id, shown: 0)
        let card = tree.children[1].children[0]
        #expect(card.size.width == 100)
        #expect(card.children[0].frame.origin == CGPoint(x: 70, y: 10))
    }

    @Test func anAbsoluteChildCountsOnTheWholeStackWhateverItsPaddingAndScroll() {
        var stack = Layer.new(.scrollView)
        stack.set(.size, .size(Size2(width: 300, height: 200)))
        stack.set(.paddingHorizontal, .number(20))
        stack.set(.paddingVertical, .number(20))
        stack.set(.contentOffset, .number(-50))
        stack.children = [
            view(40, 20, anchor: Point2(x: 1, y: 1), at: Point2(x: -10, y: -10), [.absolute: .bool(true)]),
            view(40, 400, anchor: .zero, at: .zero),
        ]
        let tree = ResolvedLayer(Layer(kind: .screen, children: [stack])).laidOut().children[0]
        // Its bottom-right corner, not the padded or scrolled content's.
        #expect(tree.children[0].frame.origin == CGPoint(x: 250, y: 170))
    }

    @Test func theUpgradeCountsANestedViewOnTheViewItIsIn() throws {
        let inner = container(200, 100, [view(20, 20, anchor: Point2(x: 0.5, y: 1), at: Point2(x: 100, y: 90))])
        var screen = Layer(kind: .screen, children: [container(300, 300, [inner])])
        screen.set(.size, .size(Size2(width: 400, height: 800)))
        let reopened = try reopenedAsVersion4(Document(screen: screen))
        let moved = reopened.screen.children[0].children[0].children[0]
        // Its middle-bottom was 100 across and 90 down in the 200 × 100 view it is in.
        #expect(moved.value(.position).pointValue == Point2(x: 0, y: -10))
        let tree = ResolvedLayer(reopened.screen).laidOut()
        #expect(tree.children[0].children[0].children[0].frame.origin == CGPoint(x: 90, y: 70))
    }
}
