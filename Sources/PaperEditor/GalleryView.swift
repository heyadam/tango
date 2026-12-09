import AppKit
import PaperEngine
import PaperGallery
import PaperModel
import SwiftUI

/// The example gallery (spec 7.11): every prototype that ships with the app, as a picture
/// of its first frame. Choosing one opens a copy to take apart.
struct GalleryView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var pictures: [String: NSImage] = [:]

    static let windowID = "gallery"
    private let columns = [GridItem(.adaptive(minimum: 140, maximum: 170), spacing: 24, alignment: .top)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 32) {
                ForEach(GalleryItem.Section.allCases, id: \.self) { section in
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.rawValue).font(.title2.bold())
                            Text(section.blurb)
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                            ForEach(Gallery.items.filter { $0.section == section }) { item in
                                card(item)
                            }
                        }
                    }
                }
            }
            .padding(28)
        }
        .frame(minWidth: 480, minHeight: 420)
    }

    private func card(_ item: GalleryItem) -> some View {
        Button {
            Self.open(item)
            dismissWindow(id: Self.windowID)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if let picture = pictures[item.id] {
                        Image(nsImage: picture).resizable()
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .aspectRatio(390.0 / 844.0, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.separator))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.headline)
                    Text(item.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title). \(item.summary)")
        .help("Open a copy of \(item.title)")
        .contextMenu {
            Button("Open a Copy") {
                Self.open(item)
                dismissWindow(id: Self.windowID)
            }
            if item.section == .patterns {
                let target = OpenDocuments.shared.front
                Button("Insert into \(target?.entry.name ?? "Current Document")") {
                    guard let entryID = target?.entry.id,
                          let match = OpenDocuments.shared.all.first(where: { $0.entry.id == entryID })
                    else { return }
                    Self.insert(item, into: match.store)
                    dismissWindow(id: Self.windowID)
                }
                .disabled(target == nil)
            }
        }
        .task {
            guard pictures[item.id] == nil else { return }
            // Made once a run and kept, shared with the Welcome window: opening the gallery
            // again does not draw every example again.
            pictures[item.id] = await WelcomeThumbnails.shared.picture(for: .example(item))
        }
    }

    /// Inserts a pattern into `store` (the document in front when nil) as new screens
    /// (`insertPattern`).
    static func insert(_ item: GalleryItem, into store: DocumentStore? = nil) {
        guard let store = store ?? OpenDocuments.shared.front?.store else { return }
        do { try store.insertPattern(item) } catch { NSApp.presentError(error) }
    }

    /// Opens a fresh copy of a gallery prototype as its own untitled document, named after
    /// the example: saving it asks where to keep it, and it never shows in Open Recent.
    static func open(_ item: GalleryItem) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Gallery-\(UUID().uuidString.prefix(8))")
        let url = folder.appendingPathComponent("\(item.title).\(DocumentPackage.fileExtension)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try item.load().write(to: url)
            // Read in whole here, so the staged copy can go at once.
            _ = try NSDocumentController.shared.duplicateDocument(withContentsOf: url, copying: false, displayName: item.title)
        } catch {
            NSApp.presentError(error)
        }
    }
}

private extension GalleryItem.Section {
    var blurb: String {
        switch self {
        case .showcase: "Finished-looking prototypes: shaders, glass, 3D, AI and motion working together."
        case .patterns: "One reusable solution each. Open a copy, or Control-click one to insert it into the document you have open."
        }
    }
}
