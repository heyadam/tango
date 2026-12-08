import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperEditor

/// elkjs as the engine that places patches (`PatchArranger.elk`, the default): it loads in
/// JavaScriptCore, keeps the rules the builtin layout keeps, and gives way to the builtin
/// one when it cannot answer.
@MainActor
@Suite struct ElkLayoutTests {
    /// Runs with ELK placing patches (whatever TANGO_PATCH_LAYOUT says), and puts the
    /// setting back.
    private func withElk(_ body: () throws -> Void) rethrows {
        let before = PatchArranger.current, options = PatchArranger.elkOptions
        PatchArranger.current = .elk
        defer {
            PatchArranger.current = before
            PatchArranger.elkOptions = options
        }
        try body()
    }

    private func edit(_ store: DocumentStore, _ operations: [[String: Any]]) -> [String] {
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": operations])
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        return (answer["errors"] as? [[String: Any]] ?? []).compactMap { $0["error"] as? String }
    }

    @Test func anAgentsPatchesAreLaidOutLeftToRightOnTheGrid() {
        withElk {
            let store = DocumentStore()
            let errors = edit(store, [
                ["op": "add_patch", "kind": "value", "type": "number", "ref": "start"],
                ["op": "add_patch", "kind": "add", "ref": "sum"],
                ["op": "add_patch", "kind": "delay", "ref": "wait"],
                ["op": "add_patch", "kind": "not", "ref": "alone"],
                ["op": "connect", "from": "start", "output": "value", "to": "sum", "input": "a"],
                ["op": "connect", "from": "sum", "output": "result", "to": "wait", "input": "value"],
            ])
            #expect(errors.isEmpty)
            #expect(PatchArranger.elkReport.error == nil)
            #expect(PatchArranger.elkReport.load > 0)
            let nodes = store.document.graph.nodes
            func x(_ kind: String) -> Double { nodes.first { $0.kind == kind }?.position.x ?? -1 }
            #expect(x("value") < x("add"))
            #expect(x("add") < x("delay"))
            for node in nodes { #expect(node.position == PatchGrid.snap(node.position)) }
            let metrics = store.patchLayoutMetrics(inLevel: nil)
            #expect(metrics.overlaps == 0)
            #expect(metrics.crossings == 0)
            #expect(metrics.backward == 0)
        }
    }

    @Test func aLoopOfCablesDoesNotScatterThePatches() {
        withElk {
            let store = DocumentStore()
            var operations: [[String: Any]] = [
                ["op": "add_patch", "kind": "add", "ref": "sum"],
                ["op": "add_patch", "kind": "delay", "ref": "wait"],
                ["op": "connect", "from": "sum", "output": "result", "to": "wait", "input": "value"],
                ["op": "connect", "from": "wait", "output": "value", "to": "sum", "input": "a"],
            ]
            for index in 0..<8 { operations.append(["op": "add_patch", "kind": "not", "ref": "n\(index)"]) }
            #expect(edit(store, operations).isEmpty)
            #expect(PatchArranger.elkReport.error == nil)
            let metrics = store.patchLayoutMetrics(inLevel: nil)
            #expect(metrics.overlaps == 0)
            #expect(metrics.offGrid == 0)
            // The loop is two columns; the patches with no cables are packed beside it, not
            // strung out in a row of ten.
            #expect(metrics.width < 10 * PatchGrid.nodeWidth)
            #expect(metrics.backward == 1)
        }
    }

    @Test func aWholeLevelComesOutWithFewerCrossingsThanTheBuiltinLayout() throws {
        func crossings(_ arranger: PatchArranger) throws -> PatchLayoutMetrics {
            let store = DocumentStore(package: try #require(Gallery.item("product")).load())
            store.tidyPatches(inLevel: nil, with: arranger)
            return store.patchLayoutMetrics(inLevel: nil)
        }
        let builtin = try crossings(.builtin), elk = try crossings(.elk)
        #expect(PatchArranger.elkReport.error == nil)
        #expect(elk.overlaps == 0)
        #expect(elk.offGrid == 0)
        #expect(elk.crossings < builtin.crossings)
        #expect(elk.throughPatches <= builtin.throughPatches)
    }

    @Test func whenElkCannotAnswerTheBuiltinLayoutStands() {
        withElk {
            PatchArranger.elkOptions["elk.algorithm"] = "no.such.algorithm"
            let store = DocumentStore()
            let errors = edit(store, [
                ["op": "add_patch", "kind": "value", "type": "number", "ref": "start"],
                ["op": "add_patch", "kind": "add", "ref": "sum"],
                ["op": "connect", "from": "start", "output": "value", "to": "sum", "input": "a"],
            ])
            #expect(errors.isEmpty)
            #expect(PatchArranger.elkReport.error != nil)
            let nodes = store.document.graph.nodes
            let value = nodes.first { $0.kind == "value" }, sum = nodes.first { $0.kind == "add" }
            // The builtin layout's columns: 192 wide and 72 apart.
            #expect((sum?.position.x ?? 0) - (value?.position.x ?? 0) == 264)
        }
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func elkDeclinesNonFiniteGeometry(value: Double) {
        let layout = ElkLayout()
        let node = PatchLayoutRequest.Node(
            id: UUID(), width: 192, height: 72,
            inputs: [.init(id: "in", y: 24)], outputs: [.init(id: "out", y: 24)]
        )
        let request = PatchLayoutRequest(nodes: [node], cables: [], groups: [[node.id]])
        let fields: [WritableKeyPath<PatchLayoutRequest, Double>] = [
            \.nodes[0].width, \.nodes[0].height, \.nodes[0].inputs[0].y, \.nodes[0].outputs[0].y,
            \.groupPadding.top, \.groupPadding.left, \.groupPadding.bottom, \.groupPadding.right,
        ]
        for field in fields {
            var invalid = request
            invalid[keyPath: field] = value
            #expect(layout.layout(invalid) == nil, "\(field) must be finite")
            #expect(layout.lastError != nil)
        }
    }

    /// Found in review: a patch far enough out made the picture's size a whole number
    /// that could not hold it, which stops the app.
    @Test func aPatchImpossiblyFarAwayIsMeasuredAndNotDrawn() throws {
        let store = DocumentStore()
        _ = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "add_patch", "kind": "add"], ["op": "add_patch", "kind": "not"],
        ]])
        let far = try #require(store.document.graph.nodes.first { $0.kind == "not" }).id
        store.apply("Move") { $0.graph.update(far) { $0.position = Point2(x: 1e20, y: -1e20) } }
        let metrics = store.patchLayoutMetrics(inLevel: nil)
        #expect(metrics.width >= 1e20)
        #expect(metrics.width.whole > 0)
        #expect(store.patchLayoutPicture(inLevel: nil) == nil)
        store.tidyPatches(inLevel: nil)
        #expect(store.patchLayoutMetrics(inLevel: nil).overlaps == 0)
    }
}
