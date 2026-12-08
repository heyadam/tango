import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperEditor

/// The layout cases PR review found: a block pushed past what stays, new patches dropped
/// inside a comment, nested comments, and a tidy that can move nothing.
@MainActor
@Suite struct PatchLayoutReviewTests {
    private func frames(_ store: DocumentStore, _ level: LayerID? = nil) -> [NodeID: CGRect] {
        var frames: [NodeID: CGRect] = [:]
        for node in store.document.levelGraph(of: level).nodes {
            frames[node.id] = PatchLayout(node: node, ports: store.visiblePorts(for: node)).frame
        }
        return frames
    }

    private func box(_ comment: GraphComment) -> CGRect {
        CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height)
    }

    private func comment(_ store: DocumentStore, _ text: String) -> GraphComment? {
        store.document.graph.comments.first { $0.text == text }
    }

    // MARK: Pushing the block down

    /// Six selected patches that tidy into one column, and a patch that stays right where
    /// the bottom one lands: pushing the column past it brings the one above onto it, and so
    /// on up the column, more rounds than there are obstacles (that patch and the screen's).
    @Test func aTidiedColumnEndsClearOfAPatchThatStays() {
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.Builder(
            screen: Layer(name: "Screen", kind: .screen)
        ).document))
        let origin = Point2(x: 1200, y: 1200)
        let first = store.addPatch("not", at: origin, home: nil)
        let step = Double(frames(store)[first]?.height ?? 0) + PatchGrid.gap
        #expect(step > PatchGrid.gap)
        let count = 6
        var chosen = [first]
        for row in 1..<(count - 1) { chosen.append(store.addPatch("not", at: Point2(x: origin.x, y: origin.y + Double(row) * step), home: nil)) }
        chosen.append(store.addPatch("not", at: Point2(x: origin.x + 600, y: origin.y), home: nil))
        // Where the last goes once they are stacked from the first's top left.
        let stays = store.addPatch("not", at: Point2(x: origin.x, y: origin.y + Double(count - 1) * step), home: nil)

        #expect(store.tidyPatches(inLevel: nil, only: Set(chosen), with: .builtin) == count)
        let after = frames(store)
        let moved = chosen.compactMap { after[$0] }
        let still = after[stays] ?? .null
        for frame in moved { #expect(!frame.insetBy(dx: 1, dy: 1).intersects(still)) }
        for (i, f) in moved.enumerated() {
            for g in moved[(i + 1)...] { #expect(!f.insetBy(dx: 1, dy: 1).intersects(g)) }
        }
    }

    // MARK: New patches and comments that were there

    @Test func aNewPatchIsNeverPlacedInsideAComment() {
        var builder = SampleDocuments.Builder(screen: Layer(name: "Screen", kind: .screen))
        let one = builder.add("value", at: Point2(x: 0, y: 240), type: .number)
        builder.note("Held", around: [one])
        var document = builder.document
        let held = document.graph.comments[0]
        document.graph.comments.append(GraphComment(
            text: "Notes", origin: Point2(x: held.origin.x, y: held.origin.y + held.size.height + 48), size: Size2(width: 320, height: 200)
        ))
        let store = DocumentStore(package: DocumentPackage(document: document))
        let spot = store.freePatchPosition()
        for comment in store.document.graph.comments {
            #expect(!box(comment).contains(CGPoint(x: spot.x, y: spot.y)), "\(comment.text)")
        }
    }

    /// An empty comment, with a new patch dropped inside it: the comment does not adopt the
    /// patch and go off with it, and the patch is laid out clear of it.
    @Test func anEmptyCommentDoesNotTakeANewPatch() {
        var document = SampleDocuments.Builder(screen: Layer(name: "Screen", kind: .screen)).document
        let notes = GraphComment(text: "Notes", origin: Point2(x: 0, y: 600), size: Size2(width: 320, height: 200))
        document.graph.comments.append(notes)
        let store = DocumentStore(package: DocumentPackage(document: document))
        let new = store.addPatch("not", at: Point2(x: 24, y: 648), home: nil)
        #expect(box(notes).contains(frames(store)[new] ?? .null))

        store.arrangeAdded([new], scope: .newPatches, with: .builtin)
        let after = comment(store, "Notes")
        #expect(after?.origin == notes.origin)
        #expect(after?.size == notes.size)
        #expect(!box(notes).intersects(frames(store)[new] ?? .null))
    }

    /// A comment that holds patches, with a new patch dropped on them: the new patch is laid
    /// out, not left where it fell on top of them.
    @Test func aNewPatchDroppedInAFullCommentIsStillLaidOut() {
        var builder = SampleDocuments.Builder(screen: Layer(name: "Screen", kind: .screen))
        let one = builder.add("value", at: Point2(x: 0, y: 240), type: .number)
        let two = builder.add("add", at: Point2(x: 240, y: 240))
        builder.connect(one, "value", to: two, "a")
        builder.note("Held", around: [one, two])
        let store = DocumentStore(package: DocumentPackage(document: builder.document))
        let held = comment(store, "Held")
        let new = store.addPatch("not", at: Point2(x: 0, y: 240), home: nil)

        store.arrangeAdded([new], scope: .newPatches, with: .builtin)
        let after = frames(store)
        #expect(comment(store, "Held")?.origin == held?.origin)
        #expect(comment(store, "Held")?.size == held?.size)
        for id in [one, two] { #expect(!(after[new] ?? .null).insetBy(dx: 1, dy: 1).intersects(after[id] ?? .null)) }
        #expect(!(held.map(box) ?? .null).intersects(after[new] ?? .null))
    }

    // MARK: Nested comments

    /// A and B, C in an inner comment, all three in an outer one, and D, cabled between A
    /// and B so a layout would like it between them.
    private func nested(outerHoldsA: Bool) -> (store: DocumentStore, a: NodeID, b: NodeID, c: NodeID, d: NodeID) {
        var builder = SampleDocuments.Builder(screen: Layer(name: "Screen", kind: .screen))
        let a = builder.add("value", at: Point2(x: 0, y: 240), type: .number)
        let d = builder.add("add", at: Point2(x: 0, y: 1200))
        let b = builder.add("add", at: Point2(x: 600, y: 240))
        let c = builder.add("delay", at: Point2(x: 840, y: 240))
        builder.connect(a, "value", to: d, "a")
        builder.connect(d, "result", to: b, "a")
        builder.connect(b, "result", to: c, "value")
        builder.note("Inner", around: [b, c])
        var document = builder.document
        let inner = document.graph.comments[0]
        var outer = CGRect(x: inner.origin.x - 24, y: inner.origin.y - 48, width: inner.size.width + 48, height: inner.size.height + 72)
        if outerHoldsA {
            let measure = DocumentStore(package: DocumentPackage(document: document))
            let frame = frames(measure)[a] ?? .null
            outer = outer.union(CGRect(x: frame.minX - 24, y: frame.minY - 48, width: frame.width + 48, height: frame.height + 72))
        }
        document.graph.comments.append(GraphComment(
            text: "Outer", origin: Point2(x: Double(outer.minX), y: Double(outer.minY)),
            size: Size2(width: Double(outer.width), height: Double(outer.height))
        ))
        return (DocumentStore(package: DocumentPackage(document: document)), a, b, c, d)
    }

    private func expectNested(_ store: DocumentStore, own: [NodeID], inner: [NodeID]) throws {
        let frames = frames(store)
        let outerBox = try #require(comment(store, "Outer").map(box))
        let innerBox = try #require(comment(store, "Inner").map(box))
        // The inner box sits inside the outer with a margin, its title clear of the outer's.
        #expect(outerBox.minX <= innerBox.minX - 24)
        #expect(outerBox.minY <= innerBox.minY - 48)
        #expect(outerBox.maxX >= innerBox.maxX + 24)
        #expect(outerBox.maxY >= innerBox.maxY + 24)
        for (id, frame) in frames {
            if inner.contains(id) { #expect(innerBox.contains(frame)) } else { #expect(!innerBox.intersects(frame)) }
            if own.contains(id) || inner.contains(id) { #expect(outerBox.contains(frame)) } else { #expect(!outerBox.intersects(frame)) }
        }
        #expect(store.patchLayoutMetrics(inLevel: nil).overlaps == 0)
    }

    @Test(arguments: PatchArranger.allCases)
    func anOuterCommentAroundAnotherKeepsItsOwnTitle(_ arranger: PatchArranger) throws {
        let (store, _, b, c, _) = nested(outerHoldsA: false)
        #expect(store.tidyPatches(inLevel: nil, with: arranger) != nil)
        try expectNested(store, own: [], inner: [b, c])
    }

    @Test(arguments: PatchArranger.allCases)
    func anOuterCommentKeepsItsPatchesTogetherAndNothingElse(_ arranger: PatchArranger) throws {
        let (store, a, b, c, _) = nested(outerHoldsA: true)
        #expect(store.tidyPatches(inLevel: nil, with: arranger) != nil)
        try expectNested(store, own: [a], inner: [b, c])
    }

    @Test func nestedGroupsAreATree() {
        let ids = (0..<5).map { _ in UUID() }
        let request = PatchLayoutRequest(
            nodes: ids.map { PatchLayoutRequest.Node(id: $0, width: 10, height: 10) }, cables: [],
            // Outer, inner, one beside them, and one that only overlaps the outer.
            groups: [[ids[0], ids[1], ids[2]], [ids[1], ids[2]], [ids[3]], [ids[2], ids[4]]]
        )
        let tree = request.groupTree()
        #expect(tree.source == [0, 1, 2])
        #expect(tree.parent == [nil, 0, nil])
        #expect(tree.depth(of: ids[0]) == 1)
        #expect(tree.depth(of: ids[1]) == 2)
        #expect(tree.depth(of: ids[4]) == 0)
    }

    // MARK: A whole example's comments

    /// What each comment of the screen's level holds, by its text.
    private func held(_ store: DocumentStore) -> [String: Set<NodeID>] {
        let level = store.document.levelGraph(of: nil)
        let frames = level.nodes.map { ($0.id, PatchLayout(node: $0, ports: store.visiblePorts(for: $0)).frame) }
        var held: [String: Set<NodeID>] = [:]
        for entry in store.commentContents(level.comments, frames: frames) { held[entry.comment.text] = Set(entry.nodes) }
        return held
    }

    /// The Chat example laid out afresh, as Tidy does and as papertool's `arrange` does
    /// (every patch counted as added): each comment moves with its patches and holds
    /// exactly what it held before.
    @Test(arguments: [false, true])
    func theChatExamplesCommentsKeepTheirPatches(_ asAdded: Bool) throws {
        let item = try #require(Gallery.items.first { $0.id == "chat" })
        let store = DocumentStore(package: try item.load())
        let before = held(store)
        #expect(before.values.contains { !$0.isEmpty })
        let origins = store.document.graph.comments.map(\.origin)
        if asAdded {
            store.arrangeAdded(Set(store.document.graph.nodes.map(\.id)), scope: .wholeLevel, with: .builtin, commentsHoldAdded: true)
        } else {
            store.tidyPatches(inLevel: nil, with: .builtin)
        }
        #expect(store.document.graph.comments.map(\.origin) != origins)
        #expect(held(store) == before)
        #expect(store.patchLayoutMetrics(inLevel: nil).overlaps == 0)
    }

    /// papertool's `arrange` of a whole level and Tidy lay a document out the same way, from
    /// the same top left, even when a patch in no comment is further up and left than any
    /// comment.
    @Test func arrangingEveryPatchAsAddedMatchesTidy() {
        var builder = SampleDocuments.Builder(screen: Layer(name: "Screen", kind: .screen))
        _ = builder.add("not", at: Point2(x: 1200, y: 1200))
        let one = builder.add("value", at: Point2(x: 2400, y: 2400), type: .number)
        let two = builder.add("add", at: Point2(x: 2640, y: 2400))
        builder.connect(one, "value", to: two, "a")
        builder.note("Held", around: [one, two])
        let document = builder.document
        let tidied = DocumentStore(package: DocumentPackage(document: document))
        tidied.tidyPatches(inLevel: nil, with: .builtin)
        let arranged = DocumentStore(package: DocumentPackage(document: document))
        arranged.arrangeAdded(Set(document.graph.nodes.map(\.id)), scope: .wholeLevel, with: .builtin, commentsHoldAdded: true)
        #expect(arranged.document.graph.nodes.map(\.position) == tidied.document.graph.nodes.map(\.position))
        #expect(arranged.document.graph.comments.map(\.origin) == tidied.document.graph.comments.map(\.origin))
    }

    // MARK: A tidy that can move nothing

    @Test func anAgentIsToldWhenATidyMovesNothing() {
        let store = DocumentStore()
        func edit(_ operations: [[String: Any]]) -> [String] {
            let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
            let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
            return (answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
        }
        #expect(edit([
            ["op": "add_patch", "kind": "value", "type": "number", "name": "P1", "position": ["x": 0, "y": 240]],
            ["op": "add_patch", "kind": "add", "name": "P2", "position": ["x": 240, "y": 240]],
            ["op": "add_patch", "kind": "value", "type": "number", "name": "Q1", "position": ["x": 0, "y": 720]],
            ["op": "add_patch", "kind": "add", "name": "Q2", "position": ["x": 240, "y": 720]],
            ["op": "add_comment", "text": "P", "patches": ["P1", "P2"]],
            ["op": "add_comment", "text": "Q", "patches": ["Q1", "Q2"]],
        ]) == [])
        let before = store.document
        let errors = edit([["op": "tidy_patches", "patches": ["P1", "Q1"]]])
        #expect(errors.count == 1)
        #expect(errors.first?.contains("could move") == true)
        #expect(store.document.graph.nodes == before.graph.nodes)
    }
}
