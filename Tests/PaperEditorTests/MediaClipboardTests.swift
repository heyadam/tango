import AppKit
import PaperEngine
import PaperGallery
import PaperModel
import Testing
import UniformTypeIdentifiers
@testable import PaperEditor

@MainActor
struct MediaClipboardTests {
    private static var tone: Data {
        // PCM WAV, mono, 8-bit, 8 kHz, with two silent samples.
        Data(Array("RIFF".utf8) + [38, 0, 0, 0] + Array("WAVEfmt ".utf8)
                         + [16, 0, 0, 0, 1, 0, 1, 0, 64, 31, 0, 0, 64, 31, 0, 0, 1, 0, 8, 0]
                         + Array("data".utf8) + [2, 0, 0, 0, 128, 128])
    }

    @Test func finderMediaPastesTogetherAndCopiesAcrossDocuments() throws {
        let movie = try #require(Gallery.item("video")?.package().assets["Sunset.mov"])
        let sound = Self.tone
        let files = [("photo.png", ImageImportTests.png(width: 10, height: 10)), ("clip.mov", movie), ("tone.wav", sound)]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try files.map { name, data in
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return url as NSURL
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.writeObjects(urls))
        let source = DocumentStore()
        source.pasteboard = board
        let container = source.addView(.view)
        source.open(container)
        let undo = UndoManager()
        undo.groupsByEvent = false
        source.undoManager = undo
        let editor = PatchEditorView(store: source)
        undo.beginUndoGrouping()
        editor.paste(nil)
        undo.endUndoGrouping()
        let pasted = source.levelGraph.nodes.filter { source.selectedNodes.contains($0.id) }
        #expect(pasted.count == 3)
        #expect(Set(pasted.map(\.position)).count == 3)
        let video = try #require(source.document.layer(container)?.children.first { $0.kind == .video })
        #expect(video.value(.video) == .text("clip.mov"))
        let patch = try #require(pasted.first { $0.kind == "playSound" })
        #expect(patch.home == container)
        #expect(patch.inputs["sound"] == .text("tone.wav"))
        undo.undo()
        #expect(source.assets.isEmpty)
        #expect(source.document.graph.node(patch.id) == nil)
        undo.redo()
        source.selectedNodes = Set(pasted.map(\.id))
        editor.copy(nil)

        let destination = DocumentStore()
        destination.pasteboard = board
        destination.addAsset(Data([1]), named: "tone.wav")
        destination.addAsset(Data([2]), named: "clip.mov")
        let pasteUndo = UndoManager()
        pasteUndo.groupsByEvent = false
        destination.undoManager = pasteUndo
        pasteUndo.beginUndoGrouping()
        PatchEditorView(store: destination).paste(nil)
        pasteUndo.endUndoGrouping()
        let saved = try DocumentPackage(fileWrapper: destination.package.fileWrapper())
        let copiedVideo = try #require(saved.document.screen.children.first { $0.kind == .video })
        let copiedSound = try #require(saved.document.graph.nodes.first { $0.kind == "playSound" })
        #expect(copiedVideo.value(.video) == .text("clip 2.mov"))
        #expect(copiedSound.inputs["sound"] == .text("tone 2.wav"))
        #expect(saved.assets["clip 2.mov"] == movie)
        #expect(saved.assets["tone 2.wav"] == sound)
        #expect(saved.assets["tone.wav"] == Data([1]))
        #expect(saved.assets["clip.mov"] == Data([2]))
        pasteUndo.undo()
        #expect(destination.assets == ["tone.wav": Data([1]), "clip.mov": Data([2])])
        pasteUndo.redo()
        destination.undoManager = nil
        let button = destination.addPatch(PatchKind.button)
        #expect(destination.connect(from: PortRef(node: button, port: "pressed"),
                                    to: PortRef(node: copiedSound.id, port: "trigger")))
        let runtime = Runtime(document: destination.document)
        runtime.press(control: button)
        runtime.tick(dt: 1.0 / 60)
        #expect(runtime.takeEffects().contains(.sound(name: "tone 2.wav", volume: 1)))
    }

    @Test func encodedClipsPasteInPreferenceToTheirPreview() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = DocumentStore()
        store.pasteboard = board
        let movie = try #require(Gallery.item("video")?.package().assets["Sunset.mov"])
        let video = NSPasteboardItem()
        video.setData(ImageImportTests.png(width: 1, height: 1), forType: .png)
        video.setData(movie, forType: .init(UTType.quickTimeMovie.identifier))
        let sound = NSPasteboardItem()
        sound.setData(Self.tone, forType: .init(UTType.wav.identifier))
        #expect(board.writeObjects([sound]))
        let editor = PatchEditorView(store: store)
        let paste = NSMenuItem(title: "Paste", action: #selector(PatchEditorView.paste(_:)), keyEquivalent: "")
        #expect(editor.validateMenuItem(paste))
        editor.paste(nil)
        #expect(store.assets["Pasted Sound.wav"] == Self.tone)
        board.clearContents()
        #expect(board.writeObjects([video]))
        editor.paste(nil)
        #expect(store.assets["Pasted Video.mov"] == movie)
        #expect(store.document.screen.children.allSatisfy { $0.kind != .image })
    }

    @Test func pastedSoundAtTheTopLevelIsAChoiceInItsMenu() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = DocumentStore()
        store.pasteboard = board
        store.addAsset(ImageImportTests.png(width: 1, height: 1), named: "photo.png")
        let item = NSPasteboardItem()
        item.setData(Self.tone, forType: .init(UTType.wav.identifier))
        #expect(board.writeObjects([item]))
        PatchEditorView(store: store).paste(nil)
        let patch = try #require(store.document.graph.nodes.first { $0.kind == "playSound" })
        #expect(patch.home == nil)
        #expect(store.levelGraph.nodes.contains { $0.id == patch.id })
        let port = try #require(store.registry.ports(for: patch).input("sound"))
        let options = store.options(for: port, of: patch)
        #expect(options.last == "Pasted Sound.wav")
        #expect(!options.contains("photo.png"))
        #expect(options.dropLast() == port.options[...])
    }
}
