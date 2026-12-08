import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperEditor

/// Patch > Tidy Patches (`DocumentStore.tidyOpenLevel`) and the composer's choice of how
/// much an agent's new patches may move. The builtin layout keeps these quick.
@MainActor
@Suite struct TidyPatchesCommandTests {
    /// A screen with two views and a box holding two more, and patches scattered on both
    /// levels: three at the screen's, two kept in the box.
    private struct Scene {
        var store: DocumentStore
        var box: LayerID
        var screenPatches: [NodeID]
        var boxPatches: [NodeID]
    }

    private func scene() -> Scene {
        var box = Layer(name: "Box", kind: .view)
        box.children = [Layer(name: "Inner A", kind: .view), Layer(name: "Inner B", kind: .view)]
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [Layer(name: "A", kind: .view), box]
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.Builder(screen: screen).document))
        let screenPatches = [
            store.addPatch("value", at: Point2(x: 913, y: 47), home: nil),
            store.addPatch("add", at: Point2(x: 13, y: 701), home: nil),
            store.addPatch("not", at: Point2(x: 455, y: 1337), home: nil),
        ]
        #expect(store.connect(from: PortRef(node: screenPatches[0], port: "value"), to: PortRef(node: screenPatches[1], port: "a")))
        let boxPatches = [
            store.addPatch("value", at: Point2(x: 777, y: 3), home: box.id),
            store.addPatch("add", at: Point2(x: 5, y: 999), home: box.id),
        ]
        return Scene(store: store, box: box.id, screenPatches: screenPatches, boxPatches: boxPatches)
    }

    private func positions(_ store: DocumentStore) -> [NodeID: Point2] {
        Dictionary(uniqueKeysWithValues: store.document.graph.nodes.map { ($0.id, $0.position) })
    }

    private func levelIDs(_ store: DocumentStore, _ container: LayerID?) -> Set<NodeID> {
        Set(store.document.levelGraph(of: container).nodes.map(\.id))
    }

    @Test func tidyingTheOpenLevelMovesOnlyThatLevel() {
        let scene = scene(), store = scene.store
        let before = positions(store)
        let screenLevel = levelIDs(store, nil)
        #expect(store.canTidyOpenLevel)
        #expect(store.patchesToTidy == screenLevel)
        store.tidyOpenLevel(with: .builtin)
        for (id, position) in before where !screenLevel.contains(id) { #expect(positions(store)[id] == position) }
        #expect(scene.screenPatches.contains { positions(store)[$0] != before[$0] })
        #expect(store.patchLayoutMetrics(inLevel: nil).overlaps == 0)
    }

    @Test func aContainersOpenLevelIsTidiedAndTheScreensStays() {
        let scene = scene(), store = scene.store
        store.open(scene.box)
        #expect(store.openView == scene.box)
        let before = positions(store)
        let boxLevel = levelIDs(store, scene.box)
        #expect(boxLevel.isSuperset(of: scene.boxPatches))
        store.tidyOpenLevel(with: .builtin)
        for (id, position) in before where !boxLevel.contains(id) { #expect(positions(store)[id] == position) }
        #expect(scene.boxPatches.contains { positions(store)[$0] != before[$0] })
        #expect(store.patchLayoutMetrics(inLevel: scene.box).overlaps == 0)
    }

    @Test func withTwoOrMoreSelectedOnlyTheSelectionMoves() {
        let scene = scene(), store = scene.store
        let chosen: Set<NodeID> = [scene.screenPatches[0], scene.screenPatches[2]]
        store.selectedNodes = chosen
        #expect(store.patchesToTidy == chosen)
        let before = positions(store)
        store.tidyOpenLevel(with: .builtin)
        for (id, position) in before where !chosen.contains(id) { #expect(positions(store)[id] == position) }
        #expect(chosen.contains { positions(store)[$0] != before[$0] })
    }

    @Test func oneSelectedPatchTidiesTheWholeLevel() {
        let scene = scene(), store = scene.store
        store.selectedNodes = [scene.screenPatches[0]]
        #expect(store.patchesToTidy == levelIDs(store, nil))
        // A selection in another level does not count either.
        store.selectedNodes = Set(scene.boxPatches)
        #expect(store.patchesToTidy == levelIDs(store, nil))
    }

    @Test func tidyIsOneUndoStep() {
        let scene = scene(), store = scene.store
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let original = store.document
        undo.beginUndoGrouping()
        store.tidyOpenLevel(with: .builtin)
        undo.endUndoGrouping()
        #expect(store.document != original)
        #expect(undo.undoActionName == "Tidy Patches")
        undo.undo()
        #expect(store.document == original)
        #expect(!undo.canUndo)
    }

    @Test func withFewerThanTwoPatchesThereIsNothingToTidy() {
        let screen = Layer(name: "Screen", kind: .screen)
        let store = DocumentStore(package: DocumentPackage(document: SampleDocuments.Builder(screen: screen).document))
        // The screen's own patch only.
        #expect(store.levelGraph.nodes.count < 2)
        #expect(!store.canTidyOpenLevel)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let original = store.document
        // No group is open: anything registered here would stop the test, so it is a no-op.
        store.tidyOpenLevel(with: .builtin)
        #expect(store.document == original)
        #expect(!undo.canUndo)
    }

    @Test func tidyingInAgentModeBringsThePatchGraphIntoView() {
        let scene = scene(), store = scene.store
        store.setViewMode(.agent)
        #expect(store.agentPane?.surface != .patches)
        store.tidyOpenLevel(with: .builtin)
        #expect(store.agentPane?.surface == .patches)
    }

    // MARK: The composer's layout choice

    @Test func everyLayoutChoiceIsOfferedWithItsOwnWords() {
        #expect(Set(PatchLayoutScope.menuOrder) == Set(PatchLayoutScope.allCases))
        #expect(PatchLayoutScope.menuOrder.count == PatchLayoutScope.allCases.count)
        #expect(PatchLayoutScope.menuOrder.first == .cabledViews)
        #expect(Set(PatchLayoutScope.allCases.map(\.title)).count == PatchLayoutScope.allCases.count)
        for scope in PatchLayoutScope.allCases {
            #expect(!scope.title.isEmpty && !scope.detail.isEmpty)
            // The interface says view and patch.
            for words in [scope.title, scope.detail] {
                #expect(!words.lowercased().contains("layer") && !words.lowercased().contains("node"))
            }
        }
    }

    @Test func choosingALayoutChangesThePreferredOne() throws {
        let suite = "TidyPatchesCommandTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let before = PatchLayoutScope.defaults
        PatchLayoutScope.defaults = defaults
        defer {
            PatchLayoutScope.defaults = before
            defaults.removePersistentDomain(forName: suite)
        }
        #expect(PatchLayoutScope.preferred == .cabledViews)
        for scope in PatchLayoutScope.menuOrder.reversed() {
            // What the composer's @AppStorage writes.
            defaults.set(scope.rawValue, forKey: PatchLayoutScope.preferenceKey)
            #expect(PatchLayoutScope.preferred == scope)
            PatchLayoutScope.preferred = .cabledViews
            #expect(defaults.string(forKey: PatchLayoutScope.preferenceKey) == PatchLayoutScope.cabledViews.rawValue)
        }
    }
}
