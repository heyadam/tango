import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperEditor

/// How much of what was there an agent's edit moves (`PatchLayoutScope`), Tidy, and the
/// comments that go with their patches. Graphs are kept small: inside tests ELK runs with
/// no JIT.
@MainActor
@Suite struct PatchLayoutScopeTests {
    /// Three views, and a patch already cabled to the first.
    private struct Scene {
        var store: DocumentStore
        var a: LayerID, b: LayerID, c: LayerID
        var old: NodeID
    }

    private func scene() -> Scene {
        let a = Layer(name: "A", kind: .view), b = Layer(name: "B", kind: .view), c = Layer(name: "C", kind: .view)
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [a, b, c]
        var builder = SampleDocuments.Builder(screen: screen)
        let old = builder.add("value", at: Point2(x: 0, y: 0), type: .number)
        builder.connect(old, "value", to: builder.property(.opacity, of: a.id, at: Point2(x: 480, y: 0)), "value")
        builder.view(b.id, at: Point2(x: 480, y: 144))
        builder.view(c.id, at: Point2(x: 480, y: 288))
        return Scene(store: DocumentStore(package: DocumentPackage(document: builder.document)), a: a.id, b: b.id, c: c.id, old: old)
    }

    /// Two new patches, as an agent would add them, the second cabled into view B.
    private func addPatches(to scene: Scene) -> Set<NodeID> {
        let store = scene.store
        let start = store.addPatch("value", at: Point2(x: 0, y: 600), home: nil)
        let sum = store.addPatch("add", at: Point2(x: 0, y: 720), home: nil)
        #expect(store.connect(from: PortRef(node: start, port: "value"), to: PortRef(node: sum, port: "a")))
        #expect(store.connect(from: PortRef(node: sum, port: "result"), toProperty: .opacity, of: scene.b))
        return [start, sum]
    }

    private func frames(_ store: DocumentStore) -> [NodeID: CGRect] {
        var frames: [NodeID: CGRect] = [:]
        for node in store.document.levelGraph(of: nil).nodes {
            frames[node.id] = PatchLayout(node: node, ports: store.visiblePorts(for: node)).frame
        }
        return frames
    }

    private func positions(_ store: DocumentStore) -> [NodeID: Point2] {
        Dictionary(uniqueKeysWithValues: store.document.graph.nodes.map { ($0.id, $0.position) })
    }

    private func expectTidy(_ store: DocumentStore) {
        let metrics = store.patchLayoutMetrics(inLevel: nil)
        #expect(metrics.overlaps == 0)
        #expect(metrics.offGrid == 0)
    }

    @Test func newPatchesMoveAloneBelowWhatWasThere() throws {
        let scene = scene(), store = scene.store
        let before = positions(store)
        let bottom = frames(store).values.map(\.maxY).max() ?? 0
        let added = addPatches(to: scene)
        store.arrangeAdded(added, scope: .newPatches)
        for (id, position) in before { #expect(positions(store)[id] == position) }
        for id in added { #expect((frames(store)[id]?.minY ?? 0) > bottom) }
        expectTidy(store)
    }

    @Test func cabledViewsComeWithTheirNewPatchesAndTheRestStays() throws {
        let scene = scene(), store = scene.store
        let before = positions(store)
        let bottom = frames(store).values.map(\.maxY).max() ?? 0
        let added = addPatches(to: scene)
        store.arrangeAdded(added, scope: .cabledViews)
        let b = try #require(store.viewNode(for: scene.b)), a = try #require(store.viewNode(for: scene.a))
        let c = try #require(store.viewNode(for: scene.c))
        // B is cabled to a new patch, so it moves beside it; A (cabled only to an old patch),
        // C (cabled to nothing) and the old patch stay.
        #expect(b.position != before[b.id])
        for id in [a.id, c.id, scene.old] { #expect(positions(store)[id] == before[id]) }
        // The block is below what stayed, left to right as the values flow.
        let after = frames(store)
        for id in added.union([b.id]) { #expect((after[id]?.minY ?? 0) > bottom) }
        let sum = try #require(store.document.graph.nodes.first { $0.kind == "add" })
        #expect(sum.position.x < b.position.x)
        expectTidy(store)
    }

    @Test func aWholeLevelIsLaidOutWhereItWasButWhatTheAgentPlacedStays() throws {
        let scene = scene(), store = scene.store
        let added = addPatches(to: scene)
        let placed = store.addPatch("not", at: Point2(x: 1200, y: 1200), home: nil)
        let corner = frames(store).filter { $0.key != placed && !added.contains($0.key) }.values
        let left = corner.map(\.minX).min(), top = corner.map(\.minY).min()
        store.arrangeAdded(added, keeping: [placed], scope: .wholeLevel)
        #expect(positions(store)[placed] == Point2(x: 1200, y: 1200))
        let moved = frames(store).filter { $0.key != placed }.values
        #expect(moved.map(\.minX).min() == left)
        #expect(moved.map(\.minY).min() == top)
        expectTidy(store)
    }

    @Test func theScopeIsRememberedInTheDefaultsItIsGiven() throws {
        let suite = "PatchLayoutScopeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let before = PatchLayoutScope.defaults
        PatchLayoutScope.defaults = defaults
        defer {
            PatchLayoutScope.defaults = before
            defaults.removePersistentDomain(forName: suite)
        }
        #expect(PatchLayoutScope.preferred == .cabledViews)
        PatchLayoutScope.preferred = .wholeLevel
        #expect(PatchLayoutScope.preferred == .wholeLevel)
        #expect(defaults.string(forKey: PatchLayoutScope.preferenceKey) == "wholeLevel")
    }

    // MARK: Tidy and comments

    /// Two groups of patches, each in a comment, drawn right to left, a patch in neither,
    /// and a comment that holds nothing.
    private func commented() -> (store: DocumentStore, first: [NodeID], second: [NodeID], loose: NodeID, empty: UUID) {
        var builder = SampleDocuments.Builder(screen: Layer(name: "Screen", kind: .screen))
        let one = builder.add("value", at: Point2(x: 600, y: 0), type: .number)
        let two = builder.add("add", at: Point2(x: 300, y: 60))
        let three = builder.add("value", at: Point2(x: 0, y: 360), type: .number)
        let four = builder.add("delay", at: Point2(x: 240, y: 420))
        let loose = builder.add("not", at: Point2(x: 120, y: 840))
        builder.connect(one, "value", to: two, "a")
        builder.connect(three, "value", to: four, "value")
        builder.connect(two, "result", to: four, "duration")
        builder.note("First", around: [one, two])
        builder.note("Second", around: [three, four])
        var document = builder.document
        let empty = GraphComment(text: "Empty", origin: Point2(x: 2000, y: 2000), size: Size2(width: 240, height: 120))
        document.graph.comments.append(empty)
        return (DocumentStore(package: DocumentPackage(document: document)), [one, two], [three, four], loose, empty.id)
    }

    private func box(_ comment: GraphComment) -> CGRect {
        CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height)
    }

    /// Each comment's box holds exactly its own patches, with addComment's margins, and the
    /// boxes do not overlap.
    private func expectCommentsHoldTheirPatches(_ store: DocumentStore, _ groups: [String: [NodeID]]) throws {
        let frames = frames(store)
        let comments = store.document.graph.comments.filter { groups[$0.text] != nil }
        #expect(comments.count == groups.count)
        for comment in comments {
            let own = try #require(groups[comment.text])
            for (id, frame) in frames {
                if own.contains(id) { #expect(box(comment).contains(frame)) } else { #expect(!box(comment).intersects(frame)) }
            }
            let bounds = own.compactMap { frames[$0] }.reduce(CGRect.null) { $0.union($1) }
            #expect(comment.origin == Point2(x: Double(bounds.minX) - 24, y: Double(bounds.minY) - 48))
            #expect(comment.size == Size2(width: Double(bounds.width) + 48, height: Double(bounds.height) + 72))
        }
        for (index, a) in comments.enumerated() {
            for b in comments[(index + 1)...] { #expect(!box(a).intersects(box(b))) }
        }
    }

    @Test func tidyIsOneUndoStepAndCommentsGoWithTheirPatches() throws {
        let (store, first, second, _, empty) = commented()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let original = store.document
        let corner = frames(store).values.reduce(CGRect.null) { $0.union($1) }
            .union(store.document.graph.comments.filter { $0.id != empty }.map(box).reduce(CGRect.null) { $0.union($1) })

        undo.beginUndoGrouping()
        store.tidyPatches(inLevel: nil, with: .elk)
        undo.endUndoGrouping()
        #expect(PatchArranger.elkReport.error == nil)
        #expect(store.document != original)
        #expect(undo.undoActionName == "Tidy Patches")
        expectTidy(store)
        try expectCommentsHoldTheirPatches(store, ["First": first, "Second": second])
        // The empty comment stays, and the level's top left with it.
        #expect(store.document.graph.comments.first { $0.id == empty }?.origin == Point2(x: 2000, y: 2000))
        let after = frames(store).values.reduce(CGRect.null) { $0.union($1) }
            .union(store.document.graph.comments.filter { $0.id != empty }.map(box).reduce(CGRect.null) { $0.union($1) })
        #expect(Double(after.minX) == PatchGrid.snap(Double(corner.minX)))
        #expect(Double(after.minY) == PatchGrid.snap(Double(corner.minY)))

        undo.undo()
        #expect(store.document == original)
        #expect(!undo.canUndo)
    }

    @Test func tidyingASelectionMovesOnlyThatSelection() throws {
        let (store, first, second, loose, _) = commented()
        let before = positions(store)
        let comments = store.document.graph.comments
        store.tidyPatches(inLevel: nil, only: Set(second + [loose]))
        for id in first { #expect(positions(store)[id] == before[id]) }
        #expect(store.document.graph.comments.first { $0.text == "First" } == comments.first { $0.text == "First" })
        #expect(second.contains { positions(store)[$0] != before[$0] } || positions(store)[loose] != before[loose])
        expectTidy(store)
        try expectCommentsHoldTheirPatches(store, ["First": first, "Second": second])
    }

    @Test func theBuiltinLayoutKeepsCommentsTogetherToo() throws {
        let (store, first, second, _, _) = commented()
        store.tidyPatches(inLevel: nil, with: .builtin)
        expectTidy(store)
        try expectCommentsHoldTheirPatches(store, ["First": first, "Second": second])
    }

    @Test func whenElkFailsTidyStillTidiesWithTheBuiltinLayout() throws {
        let options = PatchArranger.elkOptions
        defer { PatchArranger.elkOptions = options }
        PatchArranger.elkOptions["elk.algorithm"] = "no.such.algorithm"
        let (store, first, second, _, _) = commented()
        let before = store.document
        store.tidyPatches(inLevel: nil, with: .elk)
        #expect(PatchArranger.elkReport.error != nil)
        #expect(store.document != before)
        expectTidy(store)
        try expectCommentsHoldTheirPatches(store, ["First": first, "Second": second])
    }

    /// The builtin layout's own columns: a loop of two patches is two columns, the patches
    /// with no cables stacked in the first.
    @Test func theBuiltinLayoutPutsALoopInTwoColumns() {
        let store = DocumentStore()
        let sum = store.addPatch("add", home: nil), wait = store.addPatch("delay", home: nil)
        #expect(store.connect(from: PortRef(node: sum, port: "result"), to: PortRef(node: wait, port: "value")))
        #expect(store.connect(from: PortRef(node: wait, port: "value"), to: PortRef(node: sum, port: "a")))
        var added: Set<NodeID> = [sum, wait]
        for _ in 0..<4 { added.insert(store.addPatch("not", home: nil)) }
        store.arrangeAdded(added, scope: .newPatches, with: .builtin)
        let columns = Set(store.document.graph.nodes.map(\.position.x))
        #expect(columns.count == 2)
        #expect(columns.max()! - columns.min()! == PatchGrid.nodeWidth + 72)
    }
}
