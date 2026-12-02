import AppKit
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
@testable import PaperModel
@testable import PaperEditor

/// Inputs and outputs share rows, so a patch is as tall as its longer side. What the
/// document and the registry take a patch's height to be (to find room for new patches)
/// must be what the Patch Editor draws, or patches placed automatically overlap.
@Suite struct PatchHeightTests {
    /// Views with published ports, scroll views, components and shaders, among others.
    nonisolated static let examples = ["card", "list", "kit", "lens", "aurora", "flow", "people", "carousels", "recipe"]

    private static func document(for id: String) throws -> DocumentPackage {
        switch id {
        case "list": return DocumentPackage(document: Fixtures.scrollingList().document)
        case "lens": return DocumentPackage(document: Fixtures.shaderLens().document)
        case "aurora": return DocumentPackage(document: Fixtures.shaderBackground().document)
        case "people": return DocumentPackage(document: Fixtures.people().document)
        case "carousels": return DocumentPackage(document: Fixtures.nestedScroll().document)
        default: return try #require(Gallery.item(id)).package()
        }
    }

    @Test(arguments: examples)
    func theModelsHeightIsTheDrawnHeight(_ id: String) throws {
        let store = DocumentStore(package: try Self.document(for: id))
        let editor = PatchEditorView(store: store)
        var checked = 0
        for node in store.levelGraph.nodes {
            let drawn = try #require(editor.layoutFrame(of: node.id)).height
            if node.kind == PatchKind.view {
                #expect(store.document.placedHeight(of: node) == Double(drawn), "\(id): view patch \(store.title(for: node))")
            } else {
                #expect(store.registry.height(of: node) == Double(drawn), "\(id): patch \(store.title(for: node))")
            }
            checked += 1
        }
        #expect(checked > 0)
    }

    /// A patch with more outputs than inputs is as tall as its outputs, not both together.
    @Test func sharedRowsMakeAPatchAsTallAsItsLongerSide() {
        let store = DocumentStore()
        let editor = PatchEditorView(store: store)
        for node in store.levelGraph.nodes {
            let ports = store.visiblePorts(for: node)
            let rows = max(ports.inputs.count, ports.outputs.count)
            #expect(editor.layoutFrame(of: node.id).map { Double($0.height) } == PatchGrid.nodeHeight(rows: rows, subtitle: node.layerID != nil))
        }
    }
}
