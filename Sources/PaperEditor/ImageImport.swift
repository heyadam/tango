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

    static func pngData(of image: NSImage?) -> Data? {
        guard let image, let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    /// The pictures a pasteboard holds: its picture files first (copied in the Finder or
    /// dragged in), else the one picture it carries as data (a screenshot, a picture copied
    /// in a browser or in Photos). Text that comes with a picture is ignored: the graph has
    /// nothing to do with text, and a browser puts a picture's address beside it.
    static func read(from pasteboard: NSPasteboard) -> [ImportedPicture] {
        ImportedMedia.read(from: pasteboard).compactMap {
            if case let .picture(picture) = $0 { return picture }
            return nil
        }
    }

    /// Whether a pasteboard may hold a picture, from the kinds of data on it alone. It never
    /// reads them: reading another app's clipboard outside a paste is what macOS may show a
    /// privacy alert for, so this is what enables the Paste menu item. A file that turns out
    /// not to be a picture is found out when pasting.
    static func mayBeOn(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: pasteboardTypes) != nil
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
        guard let picture = ImportedPicture.portable(given.data, name: given.name),
              let image = NSImage(data: picture.data), image.size.width > 0, image.size.height > 0
        else { return nil }
        return makeMediaView(data: picture.data, name: picture.name, type: .image,
                             size: Size2(width: image.size.width, height: image.size.height), patchAt: patchAt, nudge: nudge)
    }

    private func makeMediaView(data: Data, name: String, type: ViewType, size: Size2,
                               patchAt: Point2?, nudge: Int) -> LayerID? {
        let container = containerForNewViews
        let room = container.value(.size).sizeValue
        let scale = min(1, room.width > 0 ? room.width / size.width : 1, room.height > 0 ? room.height / size.height : 1)
        let size = Size2(width: max((size.width * scale).rounded(), 1), height: max((size.height * scale).rounded(), 1))

        let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        var layer = Layer.new(type, name: uniqueLayerName(stem.isEmpty ? type.displayName : stem))
        layer.set(.size, .size(size))
        let before = Set(assets.keys)
        let file = addAsset(data, named: name)
        let brought = !before.contains(file)
        layer.set(type == .video ? .video : .image, .text(file))
        if container.arrangement == .view {
            let step = Double(nudge * 20)
            layer.set(.position, .point(Point2(
                x: max(((room.width - size.width) / 2).rounded() + step, 0),
                y: max(((room.height - size.height) / 2).rounded() + step, 0)
            )))
        }
        apply("Add " + type.displayName) { document in
            document.screen.insert(layer, into: container.id)
            if let patchAt { document.graph.add(.view(of: layer.id, position: PatchGrid.snap(patchAt))) }
        }
        guard document.layer(layer.id) != nil else {
            // Refused after all: the file brought for it goes again.
            if brought { assets[file] = nil }
            return nil
        }
        selectedLayers = [layer.id]
        if brought { registerUndoWithStep { self.registerUndoOfAsset(file, data: data) } }
        return layer.id
    }

    /// Undoing the step that brought a file in takes the file away too, and redoing it puts
    /// it back, so a picture dropped by mistake is not saved with the document once undone.
    func registerUndoOfAsset(_ name: String, data: Data) {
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
        var added: [LayerID] = []
        transaction(pictures.count == 1 ? "Add Image" : "Add Images") {
            for picture in pictures {
                let spot = patchAt.map { Point2(x: $0.x + Double(added.count) * 24, y: $0.y + Double(added.count) * 72) }
                guard let id = addImageView(picture, patchAt: spot, nudge: added.count) else { continue }
                added.append(id)
            }
        }
        if added.count > 1 { selectedLayers = Set(added) }
        return added
    }

    /// Paste and drop share placement, selection and one undo group, including for a mixed batch.
    func importMedia(from board: NSPasteboard, at point: Point2) -> Bool {
        let media = ImportedMedia.read(from: board)
        guard !media.isEmpty else { return false }
        var nodes: Set<NodeID> = []
        transaction("Import Media") {
            for item in media {
                let index = nodes.count
                let spot = Point2(x: point.x + Double(index) * 24, y: point.y + Double(index) * 72)
                switch item {
                case let .picture(picture):
                    if let id = addImageView(picture, patchAt: spot, nudge: index), let node = viewNode(for: id) {
                        nodes.insert(node.id)
                    }
                case let .video(name, data):
                    let size = Layer.new(.video).value(.size).sizeValue
                    if let id = makeMediaView(data: data, name: name, type: .video, size: size, patchAt: spot, nudge: index),
                       let node = viewNode(for: id) {
                        nodes.insert(node.id)
                    }
                case let .sound(name, data):
                    let before = Set(assets.keys)
                    let file = addAsset(data, named: name)
                    var node = PatchNode(kind: "playSound", position: PatchGrid.snap(spot), inputs: ["sound": .text(file)])
                    node.home = openView == document.screen.id ? nil : openView
                    apply("Add Sound") { $0.graph.add(node) }
                    if !before.contains(file) { registerUndoWithStep { self.registerUndoOfAsset(file, data: data) } }
                    nodes.insert(node.id)
                }
            }
        }
        if !nodes.isEmpty { selectedNodes = nodes }
        return !nodes.isEmpty
    }
}
