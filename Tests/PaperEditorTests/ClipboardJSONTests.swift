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

    private static func assertPrettySortedJSONWithoutAssets(
        _ jsonString: String,
        matching expectedFragment: DocumentFragment
    ) throws {
        #expect(jsonString.contains("\n"))
        let data = try #require(jsonString.data(using: .utf8))
        let decoded = try JSONDecoder().decode(DocumentFragment.self, from: data)
        #expect(decoded.assets == nil)
        #expect(decoded.layers.map(\.id) == expectedFragment.layers.map(\.id))
        #expect(decoded.nodes.map(\.id) == expectedFragment.nodes.map(\.id))
        #expect(decoded.connections.count == expectedFragment.connections.count)

        var stripped = expectedFragment
        stripped.assets = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let expectedString = try #require(String(data: encoder.encode(stripped), encoding: .utf8))
        #expect(jsonString == expectedString)
    }

    @Test func copyingSelectedLayersWritesFragmentAndPrettySortedJSONWithoutAssets() throws {
        let store = DocumentStore()
        let pasteboard = Self.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard

        let imageData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let assetName = store.addAsset(imageData, named: "photo.png")
        let view = store.addLayer(.image, frame: CGRect(x: 10, y: 20, width: 100, height: 80))
        store.setProperty(.image, of: view, to: .text(assetName))
        store.selectedLayers = [view]

        let expected = store.fragmentOfSelectedLayers()
        #expect(expected.assets?[assetName] == imageData)

        CanvasView(store: store).copy(nil)

        let fragmentData = try #require(pasteboard.data(forType: DocumentStore.pasteboardType))
        let copiedFragment = try JSONDecoder().decode(DocumentFragment.self, from: fragmentData)
        #expect(copiedFragment.assets?[assetName] == imageData)
        #expect(copiedFragment.layers.map(\.id) == [view])

        let jsonString = try #require(pasteboard.string(forType: .string))
        try Self.assertPrettySortedJSONWithoutAssets(jsonString, matching: expected)
    }

    @Test func copyingAndCuttingSelectedPatchesWritesFragmentAndPrettySortedJSONWithoutAssets() throws {
        let store = DocumentStore()
        let pasteboard = Self.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard

        let assetData = Data([1, 2, 3, 4])
        let assetName = store.addAsset(assetData, named: "hero.png")
        let view = store.addLayer(.image, frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        store.setProperty(.image, of: view, to: .text(assetName))
        let viewPatch = try #require(store.document.graph.viewNode(layer: view)).id
        let addPatch = store.addPatch("add")
        store.selectedNodes = [viewPatch, addPatch]

        let expected = store.fragmentOfSelectedPatches()
        #expect(expected.assets?[assetName] == assetData)

        PatchEditorView(store: store).copy(nil)

        let copiedData = try #require(pasteboard.data(forType: DocumentStore.pasteboardType))
        let copiedFragment = try JSONDecoder().decode(DocumentFragment.self, from: copiedData)
        #expect(copiedFragment.assets?[assetName] == assetData)
        #expect(Set(copiedFragment.nodes.map(\.id)) == Set(expected.nodes.map(\.id)))

        let copiedJSON = try #require(pasteboard.string(forType: .string))
        try Self.assertPrettySortedJSONWithoutAssets(copiedJSON, matching: expected)

        pasteboard.clearContents()
        #expect(store.cutSelectedPatches())

        let cutData = try #require(pasteboard.data(forType: DocumentStore.pasteboardType))
        let cutFragment = try JSONDecoder().decode(DocumentFragment.self, from: cutData)
        #expect(cutFragment.assets?[assetName] == assetData)
        #expect(store.document.layer(view) == nil)
        #expect(store.document.graph.node(addPatch) == nil)

        let cutJSON = try #require(pasteboard.string(forType: .string))
        try Self.assertPrettySortedJSONWithoutAssets(cutJSON, matching: expected)
    }

    @Test func pasteRestoresAssetsFromFragmentAndIgnoresPlainStringJSON() throws {
        let source = DocumentStore()
        let pasteboard = Self.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        source.pasteboard = pasteboard

        let assetData = Data([9, 8, 7, 6])
        let assetName = source.addAsset(assetData, named: "card.png")
        let view = source.addLayer(.image, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        source.setProperty(.image, of: view, to: .text(assetName))
        source.selectedLayers = [view]

        #expect(source.copyToPasteboard(source.fragmentOfSelectedLayers()))
        let jsonOnly = try #require(pasteboard.string(forType: .string))

        let destination = DocumentStore()
        destination.pasteboard = pasteboard
        #expect(destination.pasteFromPasteboard())
        let pastedLayer = try #require(destination.document.screen.children.first)
        #expect(pastedLayer.value(.image) == .text(assetName))
        #expect(destination.assets[assetName] == assetData)

        let plainTextTarget = DocumentStore()
        plainTextTarget.pasteboard = pasteboard
        pasteboard.clearContents()
        pasteboard.setString(jsonOnly, forType: .string)

        #expect(!plainTextTarget.pasteFromPasteboard())
        #expect(plainTextTarget.document.screen.children.isEmpty)
        #expect(plainTextTarget.document.graph.nodes.count == 1) // Only the screen's view patch.

        let pasteMenuItem = NSMenuItem(title: "Paste", action: #selector(PatchEditorView.paste(_:)), keyEquivalent: "")
        #expect(!PatchEditorView(store: plainTextTarget).validateMenuItem(pasteMenuItem))
        let canvasPasteItem = NSMenuItem(title: "Paste", action: #selector(CanvasView.paste(_:)), keyEquivalent: "")
        #expect(!CanvasView(store: plainTextTarget).validateMenuItem(canvasPasteItem))
    }

    @Test func emptySelectionReturnsFalseAndWritesNothingToPasteboard() {
        let store = DocumentStore()
        let pasteboard = Self.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard
        pasteboard.clearContents()

        store.selectedLayers = []
        #expect(!store.copyToPasteboard(store.fragmentOfSelectedLayers()))
        #expect(pasteboard.data(forType: DocumentStore.pasteboardType) == nil)
        #expect(pasteboard.string(forType: .string) == nil)

        store.selectedNodes = []
        #expect(!store.copyToPasteboard(store.fragmentOfSelectedPatches()))
        #expect(!store.cutSelectedPatches())
        #expect(pasteboard.data(forType: DocumentStore.pasteboardType) == nil)
        #expect(pasteboard.string(forType: .string) == nil)
    }
}
