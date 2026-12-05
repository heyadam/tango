import AppKit
import PaperModel
import UniformTypeIdentifiers

/// A picture brought in from outside: a file dropped on the patch graph, or one pasted.
public struct ImportedPicture: Equatable {
    public var data: Data
    /// The file name it is kept under among the document's assets.
    public var name: String

    public init(data: Data, name: String) {
        self.data = data
        self.name = name
    }

    /// The formats both the Mac and the iPhone player decode. Any other picture (SVG,
    /// PDF, PSD, a camera's raw file) is kept as a PNG of itself, so the phone shows it too.
    static let portableTypes: [UTType] = [.png, .jpeg, .gif, .heic, .heif, .tiff, .bmp, .webP]

    /// The pasteboard types a picture can arrive as: files, or data of any format the
    /// Mac reads. What the patch graph registers for drags.
    static let pasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL] + NSImage.imageTypes.map { .init($0) }

    /// Whether a file is a picture a view can show: an image, or a PDF, which is kept as a
    /// picture of its first page.
    static func isPicture(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .pdf)
    }

    /// A picture's bytes as they are when the player reads them, else as a PNG (the name's
    /// extension changed to match). nil when the Mac cannot read them as a picture.
    static func portable(_ data: Data, name: String) -> ImportedPicture? {
        let type = UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension)
        if let type, portableTypes.contains(where: { type.conforms(to: $0) }), NSImage(data: data) != nil {
            return ImportedPicture(data: data, name: name)
        }
        guard let png = pngData(of: NSImage(data: data)) else { return nil }
        let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        return ImportedPicture(data: png, name: (stem.isEmpty ? "Image" : stem) + ".png")
    }

    private static func pngData(of image: NSImage?) -> Data? {
        guard let image, let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    /// The pictures a pasteboard holds: its picture files first (copied in the Finder or
    /// dragged in), else the one picture it carries as data (a screenshot, a picture copied
    /// in a browser or in Photos). Text that comes with a picture is ignored: the graph has
    /// nothing to do with text, and a browser puts a picture's address beside it.
    static func read(from pasteboard: NSPasteboard) -> [ImportedPicture] {
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter(isPicture)
        if !files.isEmpty {
            return files.compactMap { url in
                (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { portable($0, name: url.lastPathComponent) }
            }
        }
        if let png = pasteboard.data(forType: .png), NSImage(data: png) != nil {
            return [ImportedPicture(data: png, name: "Pasted Image.png")]
        }
        return pngData(of: NSImage(pasteboard: pasteboard)).map { [ImportedPicture(data: $0, name: "Pasted Image.png")] } ?? []
    }

    /// Whether a pasteboard may hold a picture, from the kinds of data on it alone. It never
    /// reads them: reading another app's clipboard outside a paste is what macOS may show a
    /// privacy alert for, so this is what enables the Paste menu item. A file that turns out
    /// not to be a picture is found out when pasting.
    static func mayBeOn(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: pasteboardTypes) != nil
    }

    /// Whether a pasteboard holds a picture, reading it. For a drag's pasteboard, which the
    /// person handed over, so its pointer says at once whether it may be dropped.
    static func isOn(_ pasteboard: NSPasteboard) -> Bool {
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier, UTType.pdf.identifier],
        ]) { return true }
        return NSImage.canInit(with: pasteboard)
    }
}

extension DocumentStore {
    /// Adds an image view showing a picture inside the open view and selects it, in one
    /// undo step that takes the picture's file away with the view. The view takes the
    /// picture's size in points, scaled down to fit what it goes in, and sits `nudge` steps
    /// down and right of the middle (so several added at once do not hide one another).
    /// Its patch goes at `patchAt`. nil when the data is not a picture.
    @discardableResult
    public func addImageView(_ given: ImportedPicture, patchAt: Point2? = nil, nudge: Int = 0) -> LayerID? {
        guard let (id, brought) = makeImageView(given, patchAt: patchAt, nudge: nudge) else { return nil }
        if let brought { registerUndoWithStep { self.registerUndoOfAsset(brought.name, data: brought.data) } }
        return id
    }

    /// The view `addImageView` adds, and the file it brought in, whose undo the caller
    /// registers once the document's own step is registered: an undo registered before it
    /// could fall in the group before, should finishing a change under way split the groups.
    private func makeImageView(
        _ given: ImportedPicture, patchAt: Point2?, nudge: Int
    ) -> (LayerID, brought: ImportedPicture?)? {
        guard let picture = ImportedPicture.portable(given.data, name: given.name),
              let image = NSImage(data: picture.data), image.size.width > 0, image.size.height > 0
        else { return nil }
        let container = containerForNewViews
        let room = container.value(.size).sizeValue
        var size = Size2(width: image.size.width, height: image.size.height)
        let scale = min(1, room.width > 0 ? room.width / size.width : 1, room.height > 0 ? room.height / size.height : 1)
        size = Size2(width: max((size.width * scale).rounded(), 1), height: max((size.height * scale).rounded(), 1))

        let stem = URL(fileURLWithPath: picture.name).deletingPathExtension().lastPathComponent
        var layer = Layer.new(.image, name: uniqueLayerName(stem.isEmpty ? ViewType.image.displayName : stem))
        layer.set(.size, .size(size))
        let before = Set(assets.keys)
        let file = addAsset(picture.data, named: picture.name)
        let brought = !before.contains(file)
        layer.set(.image, .text(file))
        if container.arrangement == .view {
            let step = Double(nudge * 20)
            layer.set(.position, .point(Point2(
                x: max(((room.width - size.width) / 2).rounded() + step, 0),
                y: max(((room.height - size.height) / 2).rounded() + step, 0)
            )))
        }
        apply("Add Image") { document in
            document.screen.insert(layer, into: container.id)
            if let patchAt { document.graph.add(.view(of: layer.id, position: PatchGrid.snap(patchAt))) }
        }
        guard document.layer(layer.id) != nil else {
            // Refused after all: the file brought for it goes again.
            if brought { assets[file] = nil }
            return nil
        }
        selectedLayers = [layer.id]
        return (layer.id, brought ? ImportedPicture(data: picture.data, name: file) : nil)
    }

    /// Undoing the step that brought a file in takes the file away too, and redoing it puts
    /// it back, so a picture dropped by mistake is not saved with the document once undone.
    private func registerUndoOfAsset(_ name: String, data: Data) {
        undoManager?.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                let kept = store.assets[name]
                store.assets[name] = nil
                store.undoManager?.registerUndo(withTarget: store) { store in
                    MainActor.assumeIsolated {
                        store.assets[name] = kept ?? data
                        store.registerUndoOfAsset(name, data: data)
                    }
                }
            }
        }
    }

    /// Adds an image view for each picture as one undo step, their patches in a column from
    /// `patchAt`. Returns the views added.
    @discardableResult
    public func addImageViews(_ pictures: [ImportedPicture], patchAt: Point2?) -> [LayerID] {
        var added: [LayerID] = [], brought: [ImportedPicture] = []
        transaction(pictures.count == 1 ? "Add Image" : "Add Images") {
            for picture in pictures {
                let spot = patchAt.map { Point2(x: $0.x + Double(added.count) * 24, y: $0.y + Double(added.count) * 72) }
                guard let (id, file) = makeImageView(picture, patchAt: spot, nudge: added.count) else { continue }
                added.append(id)
                if let file { brought.append(file) }
            }
        }
        // After the step that adds the views is registered (this transaction's, or one
        // already open around it, such as an assistant's edit), so both are undone together.
        for file in brought { registerUndoWithStep { self.registerUndoOfAsset(file.name, data: file.data) } }
        if added.count > 1 { selectedLayers = Set(added) }
        return added
    }

    /// Pastes the pictures on the pasteboard as image views. False when it holds none.
    @discardableResult
    func pastePicturesFromPasteboard(patchAt: Point2?) -> Bool {
        !addImageViews(ImportedPicture.read(from: pasteboard), patchAt: patchAt).isEmpty
    }
}
