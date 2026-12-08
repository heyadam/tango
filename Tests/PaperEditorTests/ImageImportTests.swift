import AppKit
import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// A picture dropped on or pasted into the patch graph becomes an image view showing it.
@MainActor
@Suite struct ImageImportTests {
    /// A PNG of a size in points (72 dpi).
    static func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }

    /// A pasteboard of its own: the test never replaces what the person copied.
    static func pasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("tango-tests-\(UUID().uuidString)"))
    }

    @Test func aPictureBecomesAnImageViewWithItsPatchAndItsAsset() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let data = Self.png(width: 120, height: 80)
        undo.beginUndoGrouping()
        let id = try #require(store.addImageView(ImportedPicture(data: data, name: "Photo.png"), patchAt: Point2(x: 300, y: 200)))
        undo.endUndoGrouping()

        let layer = try #require(store.document.layer(id))
        #expect(layer.kind == .image)
        #expect(layer.name == "Photo")
        #expect(layer.value(.size).sizeValue == Size2(width: 120, height: 80))
        let asset = layer.value(.image).textValue
        #expect(store.assets[asset] == data)
        let patch = try #require(store.document.graph.viewNode(layer: id))
        #expect(patch.position == PatchGrid.snap(Point2(x: 300, y: 200)))
        #expect(store.selectedLayers == [id])

        // One undo step takes the view, its patch and its file away; redo brings them back.
        undo.undo()
        #expect(store.document.layer(id) == nil)
        #expect(store.document.graph.viewNode(layer: id) == nil)
        #expect(store.assets[asset] == nil)
        undo.redo()
        #expect(store.document.layer(id) != nil)
        #expect(store.assets[asset] == data)
        undo.undo()
        #expect(store.assets[asset] == nil)
    }

    /// A file the document already had stays when the view that reused it is undone.
    @Test func undoKeepsAFileTheDocumentAlreadyHad() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let data = Self.png(width: 10, height: 10)
        let kept = store.addAsset(data, named: "Photo.png")
        undo.beginUndoGrouping()
        let id = try #require(store.addImageView(ImportedPicture(data: data, name: "Photo.png")))
        undo.endUndoGrouping()
        #expect(store.document.layer(id)?.value(.image).textValue == kept)
        undo.undo()
        #expect(store.assets[kept] == data)
    }

    /// Several pictures are one undo step and do not sit on top of one another.
    @Test func severalPicturesAreOneStepAndSpreadOut() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let added = store.addImageViews([
            ImportedPicture(data: Self.png(width: 10, height: 10), name: "a.png"),
            ImportedPicture(data: Self.png(width: 12, height: 12), name: "b.png"),
        ], patchAt: Point2(x: 0, y: 0))
        undo.endUndoGrouping()
        #expect(added.count == 2)
        let positions = added.compactMap { store.document.layer($0)?.value(.position).pointValue }
        #expect(positions.count == 2 && positions[0] != positions[1])
        undo.undo()
        #expect(added.allSatisfy { store.document.layer($0) == nil })
        #expect(store.assets.isEmpty)
    }

    /// A picture the iPhone player cannot decode is kept as a PNG of itself.
    @Test func aPictureThePhoneCannotReadIsKeptAsAPNG() throws {
        let pdf = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 30, height: 20)
        let consumer = try #require(CGDataConsumer(data: pdf as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(.black)
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        let picture = try #require(ImportedPicture.portable(pdf as Data, name: "Logo.pdf"))
        #expect(picture.name == "Logo.png")
        #expect(NSBitmapImageRep(data: picture.data) != nil)
        let png = Self.png(width: 4, height: 4)
        #expect(ImportedPicture.portable(png, name: "x.png") == ImportedPicture(data: png, name: "x.png"))
    }

    @Test func aLargePictureIsScaledToFitTheScreen() throws {
        let store = DocumentStore()
        let room = store.containerForNewViews.value(.size).sizeValue
        let data = Self.png(width: Int(room.width) * 4, height: Int(room.width) * 2)
        let id = try #require(store.addImageView(ImportedPicture(data: data, name: "Wide.png")))
        let size = try #require(store.document.layer(id)).value(.size).sizeValue
        #expect(size.width == room.width)
        #expect(size.height == (room.width / 2).rounded())
    }

    @Test func dataThatIsNotAPictureAddsNothing() {
        let store = DocumentStore()
        let before = store.document.screen.flattened.count
        #expect(store.addImageView(ImportedPicture(data: Data("hello".utf8), name: "note.png")) == nil)
        #expect(store.document.screen.flattened.count == before)
        #expect(store.assets.isEmpty)
    }

    @Test func pastingAPictureInTheGraphAddsAnImageView() throws {
        let store = DocumentStore()
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard
        pasteboard.clearContents()
        pasteboard.setData(Self.png(width: 40, height: 30), forType: .png)
        #expect(ImportedPicture.mayBeOn(pasteboard))

        let editor = PatchEditorView(store: store)
        #expect(editor.validateMenuItem(NSMenuItem(title: "Paste", action: #selector(PatchEditorView.paste(_:)), keyEquivalent: "")))
        editor.paste(nil)
        let added = store.document.screen.flattened.filter { $0.kind == .image }
        #expect(added.count == 1)
        let layer = try #require(added.first)
        #expect(layer.name == "Pasted Image")
        #expect(store.document.graph.viewNode(layer: layer.id) != nil)
    }

    @Test func textAloneIsNotTakenForAPictureAndDisablesPaste() {
        let store = DocumentStore()
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard
        pasteboard.clearContents()
        pasteboard.setString("caption", forType: .string)
        #expect(!ImportedPicture.mayBeOn(pasteboard))
        #expect(ImportedPicture.read(from: pasteboard).isEmpty)
        let editor = PatchEditorView(store: store)
        #expect(!editor.validateMenuItem(NSMenuItem(title: "Paste", action: #selector(PatchEditorView.paste(_:)), keyEquivalent: "")))
    }

    /// A browser puts a picture's address beside it as text: the picture still pastes.
    @Test func aPictureWithTextBesideItStillPastes() {
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .string], owner: nil)
        pasteboard.setData(Self.png(width: 8, height: 8), forType: .png)
        pasteboard.setString("https://example.com/a.png", forType: .string)
        #expect(ImportedPicture.read(from: pasteboard).count == 1)
    }

    /// Patches copied in Tango paste as patches, not as a picture also on the pasteboard.
    @Test func copiedPatchesWinOverAPicture() throws {
        let store = DocumentStore()
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard
        let patch = store.addPatch("add")
        store.selectedNodes = [patch]
        #expect(store.copyToPasteboard(store.fragmentOfSelectedPatches()))
        pasteboard.addTypes([.png], owner: nil)
        pasteboard.setData(Self.png(width: 8, height: 8), forType: .png)
        let patches = store.document.graph.nodes.count
        PatchEditorView(store: store).paste(nil)
        #expect(store.document.graph.nodes.count == patches + 1)
        #expect(!store.document.screen.flattened.contains { $0.kind == .image })
    }

    /// In Agents mode a picture pasted in the graph goes to the chat; in Design mode it
    /// becomes an image view even when a chat could take it.
    @Test func inAgentsModeTheGraphHandsAPastedPictureToTheChat() {
        let store = DocumentStore()
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        store.pasteboard = pasteboard
        pasteboard.clearContents()
        pasteboard.setData(Self.png(width: 8, height: 8), forType: .png)
        var handed = 0
        store.pastesPicturesIntoChat = { handed += 1; return true }
        let editor = PatchEditorView(store: store)

        store.viewMode = .agent
        editor.paste(nil)
        #expect(handed == 1)
        #expect(!store.document.screen.flattened.contains { $0.kind == .image })

        store.viewMode = .design
        editor.paste(nil)
        #expect(handed == 1)
        #expect(store.document.screen.flattened.contains { $0.kind == .image })
    }

    /// With the pointer away from the graph, a paste goes in the middle of what it shows.
    @Test func aPasteAwayFromThePointerGoesInTheMiddleOfTheGraph() {
        let store = DocumentStore()
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        editor.pointerIsOver = false
        let point = editor.pastePoint
        #expect(point.x > 0 && point.x < 600 && point.y > 0 && point.y < 400)
    }

    @Test func pictureFilesOnThePasteboardEachBecomeAView() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("a.png"), second = folder.appendingPathComponent("b.png")
        let notes = folder.appendingPathComponent("notes.txt")
        try Self.png(width: 10, height: 10).write(to: first)
        try Self.png(width: 20, height: 20).write(to: second)
        try Data("x".utf8).write(to: notes)

        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([first as NSURL, notes as NSURL, second as NSURL])
        let pictures = ImportedPicture.read(from: pasteboard)
        #expect(pictures.map(\.name) == ["a.png", "b.png"])

        let store = DocumentStore()
        let added = store.addImageViews(pictures, patchAt: Point2(x: 100, y: 100))
        #expect(added.count == 2)
        #expect(store.selectedLayers == Set(added))
        let positions = added.compactMap { store.document.graph.viewNode(layer: $0)?.position }
        #expect(positions.count == 2 && positions[0] != positions[1])
    }

    /// A PDF file beside a picture is taken too, kept as a PNG.
    @Test func aPDFFileBesideAPictureIsTaken() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appendingPathComponent("a.png"), pdf = folder.appendingPathComponent("Logo.pdf")
        try Self.png(width: 10, height: 10).write(to: png)
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 30, height: 20)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        try (data as Data).write(to: pdf)

        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([png as NSURL, pdf as NSURL])
        #expect(ImportedPicture.read(from: pasteboard).map(\.name) == ["a.png", "Logo.png"])
    }

    /// Dropped while another edit holds a transaction (an assistant's, streaming), the
    /// picture's file is undone in the same step as its view.
    @Test func insideAnOpenTransactionTheFileIsUndoneWithItsView() throws {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        // The transaction spans turns of the event loop, each its own undo group, as an
        // assistant's streamed edit does.
        undo.beginUndoGrouping()
        store.holdTransaction()
        let added = store.addImageViews([ImportedPicture(data: Self.png(width: 10, height: 10), name: "a.png")], patchAt: nil)
        let single = try #require(store.addImageView(ImportedPicture(data: Self.png(width: 11, height: 11), name: "b.png")))
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        store.releaseTransaction("Assistant Edit")
        undo.endUndoGrouping()
        #expect(added.count == 1 && store.assets.count == 2)
        undo.undo()
        #expect(store.document.layer(single) == nil && store.document.layer(added[0]) == nil)
        #expect(store.assets.isEmpty)
        undo.redo()
        #expect(store.document.layer(single) != nil && store.assets.count == 2)
    }
}
