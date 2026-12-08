import AppKit
import PaperEngine
import PaperModel
import UniformTypeIdentifiers

/// Media supplied as Finder files or as encoded bytes by another app.
enum ImportedMedia {
    case picture(ImportedPicture)
    case video(String, Data)
    case sound(String, Data)

    private static let timedTypes: [UTType] = [.audio, .movie, .video]
    static let dragTypes = ImportedPicture.pasteboardTypes + timedTypes.map { .init($0.identifier) }

    private static func isTimed(_ type: UTType) -> Bool {
        timedTypes.contains { type.conforms(to: $0) }
    }

    static func mayBeOn(_ board: NSPasteboard) -> Bool {
        // Menu validation must only inspect advertised types.
        ImportedPicture.mayBeOn(board) || (board.types ?? []).contains {
            UTType($0.rawValue).map(isTimed) == true
        }
    }

    static func isOn(_ board: NSPasteboard) -> Bool {
        if board.availableType(from: [.fileURL]) != nil {
            return board.canReadObject(forClasses: [NSURL.self], options: [
                .urlReadingFileURLsOnly: true,
                .urlReadingContentsConformToTypes: (timedTypes + [.image, .pdf]).map(\.identifier),
            ])
        }
        return mayBeOn(board)
    }

    private static func timed(_ data: Data, name: String, type: UTType) -> ImportedMedia? {
        guard !data.isEmpty else { return nil }
        return type.conforms(to: .audio) ? .sound(name, data) : .video(name, data)
    }

    static func read(from board: NSPasteboard) -> [ImportedMedia] {
        let items = board.pasteboardItems ?? []
        let media: [ImportedMedia] = items.compactMap { item in
            if let file = item.string(forType: .fileURL) {
                guard let url = URL(string: file), url.isFileURL,
                      let type = UTType(filenameExtension: url.pathExtension),
                      isTimed(type) || ImportedPicture.isPicture(url),
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                if isTimed(type) { return timed(data, name: url.lastPathComponent, type: type) }
                return ImportedPicture.portable(data, name: url.lastPathComponent).map(Self.picture)
            }
            // A copied clip may also offer a still preview. Prefer the playable representation.
            for advertised in item.types {
                guard let type = UTType(advertised.rawValue), isTimed(type),
                      let ext = type.preferredFilenameExtension, let data = item.data(forType: advertised),
                      let clip = timed(data, name: (type.conforms(to: .audio) ? "Pasted Sound." : "Pasted Video.") + ext, type: type)
                else { continue }
                return clip
            }
            if let png = item.data(forType: .png), NSImage(data: png) != nil {
                return .picture(ImportedPicture(data: png, name: "Pasted Image.png"))
            }
            for advertised in item.types where NSImage.imageTypes.contains(advertised.rawValue) {
                if let data = item.data(forType: advertised), let png = ImportedPicture.pngData(of: NSImage(data: data)) {
                    return .picture(ImportedPicture(data: png, name: "Pasted Image.png"))
                }
            }
            return nil
        }
        if media.isEmpty, board.availableType(from: [.fileURL]) == nil,
           let png = ImportedPicture.pngData(of: NSImage(pasteboard: board)) {
            return [.picture(ImportedPicture(data: png, name: "Pasted Image.png"))]
        }
        return media
    }
}

extension DocumentStore {
    /// The choices an input offers: a Play Sound patch's Sound lists the document's audio
    /// files after the system sounds, so an imported sound can be chosen again once changed.
    func options(for port: PaperEngine.Port, of node: PatchNode) -> [String] {
        guard node.kind == "playSound", port.id == "sound" else { return port.options }
        let files = assets.keys.filter { name in
            UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .audio) == true
        }
        return port.options + files.sorted()
    }
}
