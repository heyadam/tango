import AppKit
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
struct ClipboardJSONTests {
    private static func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("tango-clipboard-json-tests-\(UUID().uuidString)"))
    }

    @Test func copyingViewsAndPatchesWritesFullFragmentAndPrettySortedJSONWithoutAssets() throws {
        let store = DocumentStore()
        let pasteboard = Self.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard

        let imageData = Data([0x89, 0x50, 0x4E, 0x47])
        let assetName = store.addAsset(imageData, named: "photo.png")
        let view = store.addLayer(.image, frame: CGRect(x: 10, y: 20, width: 100, height: 80))
        store.setProperty(.image, of: view, to: .text(assetName))
        let viewPatch = try #require(store.document.graph.viewNode(layer: view)).id
        let addPatch = store.addPatch("add")

        store.selectedLayers = [view]
        CanvasView(store: store).copy(nil)
        let layerFragment = try JSONDecoder().decode(DocumentFragment.self, from: try #require(pasteboard.data(forType: DocumentStore.pasteboardType)))
        #expect(layerFragment.assets?[assetName] == imageData)
        #expect(layerFragment.layers.map(\.id) == [view])

        store.selectedNodes = [viewPatch, addPatch]
        PatchEditorView(store: store).copy(nil)
        let patchFragment = try JSONDecoder().decode(DocumentFragment.self, from: try #require(pasteboard.data(forType: DocumentStore.pasteboardType)))
        #expect(patchFragment.assets?[assetName] == imageData)
        #expect(Set(patchFragment.nodes.map(\.id)) == Set([viewPatch, addPatch]))

        let jsonString = try #require(pasteboard.string(forType: .string))
        #expect(jsonString.contains("\n  \""))
        let connectionsIndex = try #require(jsonString.range(of: "\"connections\" :")).lowerBound
        let layersIndex = try #require(jsonString.range(of: "\"layers\" :")).lowerBound
        let nodesIndex = try #require(jsonString.range(of: "\"nodes\" :")).lowerBound
        #expect(connectionsIndex < layersIndex && layersIndex < nodesIndex)

        let decodedJSON = try JSONDecoder().decode(DocumentFragment.self, from: try #require(jsonString.data(using: .utf8)))
        #expect(decodedJSON.assets == nil)
        #expect(decodedJSON.layers.map(\.id) == [view])
        #expect(Set(decodedJSON.nodes.map(\.id)) == Set([viewPatch, addPatch]))
    }

    @Test func pasteAndValidationIgnorePlainStringJSONWithoutFragmentType() throws {
        let source = DocumentStore()
        let pasteboard = Self.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        source.pasteboard = pasteboard

        let view = source.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        source.selectedLayers = [view]
        #expect(source.copyToPasteboard(source.fragmentOfSelectedLayers()))
        let jsonOnly = try #require(pasteboard.string(forType: .string))

        let target = DocumentStore()
        target.pasteboard = pasteboard
        pasteboard.clearContents()
        pasteboard.setString(jsonOnly, forType: .string)

        #expect(!target.pasteFromPasteboard())
        #expect(target.document.screen.children.isEmpty)
        #expect(!PatchEditorView(store: target).validateMenuItem(NSMenuItem(title: "Paste", action: #selector(PatchEditorView.paste(_:)), keyEquivalent: "")))
        #expect(!CanvasView(store: target).validateMenuItem(NSMenuItem(title: "Paste", action: #selector(CanvasView.paste(_:)), keyEquivalent: "")))
    }
}
