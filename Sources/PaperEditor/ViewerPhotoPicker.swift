import AppKit
import Photos
import SwiftUI

nonisolated struct PreviewPhoto: Identifiable, Sendable {
    enum Source: Sendable {
        case library(PHAsset)
        case reference(String, @MainActor @Sendable (Int) -> CGImage?)
    }
    private let label: String?
    var title: String {
        if let label { return label }
        if case let .library(asset) = source, let date = asset.creationDate {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return "Photo"
    }
    init(title: String?, album: String, source: Source) {
        label = title
        self.album = album
        self.source = source
    }
    let album: String
    let source: Source
    var id: String {
        switch source {
        case let .reference(name, _): name
        case let .library(asset): asset.localIdentifier
        }
    }
}

private struct PreviewThumbnail: View {
    let photo: PreviewPhoto
    let thumbnails: MacPickerThumbnails
    private struct ThumbnailRequest: Equatable {
        let id: String
        let cache: ObjectIdentifier
    }
    @State private var image: CGImage?

    var body: some View {
        Rectangle().fill(.quaternary).aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    GeometryReader { geometry in
                        Image(decorative: image, scale: 1)
                            .resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }
            }
            .clipped()
            .task(id: ThumbnailRequest(id: photo.id, cache: ObjectIdentifier(thumbnails))) {
                image = nil
                switch photo.source {
                case let .reference(_, lookup): image = lookup(320)
                case let .library(asset):
                    for await thumbnail in thumbnails.thumbnail(asset, pixels: 320) {
                        guard !Task.isCancelled else { return }
                        image = thumbnail
                    }
                }
            }
    }
}

/// Keeps the sheet mounted until its slide back below the phone has finished.
@Observable final class PhotoPickerPresentation {
    private(set) var shown = false
    private(set) var dismissing = false

    func present() {
        guard !dismissing else { return }
        withAnimation(animation) { shown = true }
    }

    func dismiss(completion: @escaping () -> Void) {
        guard !dismissing else { return }
        dismissing = true
        withAnimation(animation, completionCriteria: .removed) { shown = false } completion: { completion() }
    }

    private var animation: Animation? {
        // The iPhone Air page sheet traces a critically damped spring on entry and exit.
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil
            : .interpolatingSpring(mass: 1, stiffness: 333, damping: 36.5, initialVelocity: 0)
    }
}

struct ViewerPhotoPicker: View {
    let photos: [PreviewPhoto]
    let screenWidth: CGFloat
    let dark: Bool
    let multiple: Bool
    let close: () -> Void
    let choose: @MainActor ([PreviewPhoto], @MainActor (Int) -> Void) async throws -> Void
    var source = MacPickerSource.shared
    let importPhotos: (Bool, @escaping ([PreviewPhoto]) -> Void) -> Void

    @State private var imported: [PreviewPhoto] = []
    @State var collections = false
    @State private var moreOptions = false
    @State private var section: String?
    @State private var album: String?
    @State var selection: [PreviewPhoto] = []
    @State private var reviewingSelection = false
    @State private var visibleCount = 90
    private struct LoadRequest: Equatable {
        let collections: Bool
        let revision: Int
    }
    private var snapshot: MacPickerLibrary? { source.snapshots[.collections] }
    @State private var sheetID = UUID()
    @State private var total = 0
    @State private var completed = 0
    @State private var saving: Task<Void, Never>?
    @State private var failed = false
    @State private var search: String?
    @State private var showsPrivacy = true
    @State private var privacyDetail = false
    @State private var locationDetail = false
    @State private var dragOffset: CGFloat = 0
    @State private var controlsOverlap: CGFloat = 0
    var presentation = PhotoPickerPresentation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var library: MacPickerLibrary.Photos { source.snapshots[.photos]?.photos ?? source.snapshots[.firstPage]?.photos ?? .pictures([]) }
    private var prototype: [PreviewPhoto] { imported + photos }
    private var background: Color { dark ? Color(white: 0.10) : .white }
    private var ink: Color { dark ? .white : .black }
    private var controlGlass: PickerGlass { PickerGlass(dark: dark, overlap: controlsOverlap) }

    private struct Shelf: Identifiable {
        let id: String
        let name: String
        let album: MacPickerLibrary.Album?
    }
    private var sections: [(name: String, albums: [Shelf])] {
        func shelves(_ albums: [MacPickerLibrary.Album]) -> [Shelf] {
            albums.map { Shelf(id: $0.id, name: $0.name, album: $0) }
        }
        var albums = shelves(snapshot?.albums ?? [])
        if !prototype.isEmpty { albums.append(Shelf(id: "prototype", name: "Prototype", album: nil)) }
        return [("Pinned", shelves(source.snapshots[.pinned]?.pinned ?? [])), ("Albums", albums),
                ("Shared Albums", shelves(snapshot?.shared ?? [])), ("People & Pets", shelves(snapshot?.people ?? []))].filter { !$0.1.isEmpty }
    }
    private var currentAlbum: Shelf? {
        guard let album else { return nil }
        return sections.lazy.flatMap(\.albums).first { $0.id == album }
    }
    private func submit(_ selected: [PreviewPhoto]) {
        guard !selected.isEmpty, saving == nil else { return }
        total = selected.count
        completed = 0
        saving = Task {
            defer { saving = nil }
            do { try await choose(selected) { completed = $0 } } catch { if !Task.isCancelled { failed = true } }
        }
    }
    // The compact sheet is drawn in the same coordinate space as the reference iPhone Air,
    // independently of the prototype canvas (often 390 points) and Mac window zoom.
    private var sheetWidth: CGFloat { (320...440).contains(screenWidth) ? 420 : screenWidth }
    private var headerHeight: CGFloat { min(82, sheetWidth * 0.195) }
    private let grid = Array(repeating: GridItem(.flexible(), spacing: 1), count: 3)

    private var showsCollectionRows: Bool { collections && album == nil && search == nil && !reviewingSelection }

    var body: some View {
        GeometryReader { area in
            let scale = area.size.width / max(1, sheetWidth)
            let height = area.size.height / max(0.01, scale)
            ZStack(alignment: .bottom) {
                let topInset = min(68, height * 0.075)
                let travel = height - topInset
                Color.black.opacity(presentation.shown ? 0.23 * (1 - min(1, dragOffset / max(1, travel))) : 0)
                    .contentShape(Rectangle()).onTapGesture(perform: close)
                ScrollView {
                    VStack(spacing: 0) {
                        if showsCollectionRows { collectionList }
                        else { photoList }
                    }
                    .padding(.top, headerHeight)
                    .padding(.bottom, 80)
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    // The header's initial space scrolls away. Both rows of controls
                    // take on the same glass treatment as the content moves beneath them.
                    min(1, max(0, geometry.visibleRect.minY / headerHeight))
                } action: { _, overlap in controlsOverlap = overlap }
                .modifier(PickerScrolling(axis: .vertical, containsRows: showsCollectionRows))
                .overlay(alignment: .bottom) { controls }
                .overlay(alignment: .top) { header }
                .frame(height: max(0, travel))
                .background(background)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 38, topTrailingRadius: 38))
                .offset(y: presentation.shown ? dragOffset : travel)
                .allowsHitTesting(presentation.shown)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ink)
            .frame(width: sheetWidth, height: height)
            .scaleEffect(scale, anchor: .topLeading)
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        .task(id: LoadRequest(collections: collections, revision: source.revision)) {
            await source.open(collections: collections)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            source.checkPermission()
        }
        .onChange(of: album) { visibleCount = 90 }
        .onChange(of: search) { visibleCount = 90 }
        .task(id: source.revision) {
            let ids = Set(selection.compactMap { photo -> String? in
                if case .library = photo.source { return photo.id }
                return nil
            })
            guard !ids.isEmpty else { return }
            let missing = source.denied ? ids : await MacPickerImage.inaccessibleIDs(ids)
            guard !Task.isCancelled else { return }
            selection.removeAll { photo in
                if case .library = photo.source { return missing.contains(photo.id) }
                return false
            }
            if selection.isEmpty { reviewingSelection = false }
        }
        .onAppear { source.sheetOpened(sheetID) }
        .onDisappear {
            saving?.cancel()
            source.sheetClosed(sheetID)
        }
        .overlay {
            if saving != nil {
                ProgressView(value: Double(completed), total: Double(total)) {
                    Text("Loading photos · \(completed) of \(total)")
                }.frame(width: 180).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .alert("Couldn’t load the selected photos", isPresented: $failed) {
            Button("OK") {}
        } message: { Text("Check your connection if the photos are in iCloud, then try again.") }
        .onExitCommand(perform: close)
    }

    private var header: some View {
        ZStack {
            HStack {
                Button(action: close) { icon("xmark", label: "Close", diameter: 46) }
                Spacer()
                if multiple {
                    Button { submit(selection) } label: {
                        Image(systemName: "checkmark").font(.system(size: 21, weight: .medium))
                            .foregroundStyle(selection.isEmpty ? Color.secondary : .white)
                            .frame(width: 46, height: 46)
                            .background(selection.isEmpty ? Color.primary.opacity(0.16) : Color.blue, in: Circle())
                            .accessibilityLabel("Add selected photos")
                    }.disabled(selection.isEmpty)
                }
            }
            if reviewingSelection {
                Button { reviewingSelection = false } label: { backLabel("Selected Photos") }
            } else if album == nil && section == nil && search == nil {
                HStack(spacing: 0) {
                    tab("Photos", active: !collections) { collections = false }
                    tab("Collections", active: collections) { collections = true }
                }
                .padding(4).modifier(controlGlass)
            } else if let heading = currentAlbum?.name ?? section {
                Button { if album != nil { album = nil } else { section = nil } } label: { backLabel(heading) }
            } else {
                TextField("Search Photos", text: Binding(get: { search ?? "" }, set: { search = $0 }))
                    .textFieldStyle(.roundedBorder).padding(.horizontal, 52)
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 20).frame(height: headerHeight)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 12)
            .onChanged { dragOffset = max(0, $0.translation.height) }
            .onEnded { value in
                if dragOffset > 72 || (dragOffset > 12 && value.predictedEndTranslation.height > 120) { close() }
                else { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { dragOffset = 0 } }
            })
    }

    private func backLabel(_ title: String) -> some View {
        Label(title, systemImage: "chevron.left").font(.headline)
            .padding(.horizontal, 12).frame(height: 46)
            .modifier(controlGlass)
    }

    private func icon(_ name: String, label: String, diameter: CGFloat = 48) -> some View {
        Image(systemName: name).font(.system(size: 20, weight: .medium))
            .foregroundStyle(ink).frame(width: diameter, height: diameter)
            .modifier(controlGlass).accessibilityLabel(label)
    }

    private func tab(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        let highlight = dark
            ? Color(white: 1 - controlsOverlap).opacity(0.085 + 0.16 * controlsOverlap)
            : Color.black.opacity(0.085 + 0.075 * controlsOverlap)
        return Button(action: action) {
            Text(title).font(.system(size: 15, weight: .medium))
                .frame(width: max(64, min(192, sheetWidth * 0.455) / 2 - 4), height: 39)
                .background(active ? highlight : .clear, in: Capsule())
        }.accessibilityAddTraits(active ? .isSelected : [])
    }

    private var privacyBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: "/System/Applications/Photos.app"))
                .resizable().frame(width: 38, height: 38)
                .background(.white, in: RoundedRectangle(cornerRadius: 9)).shadow(color: .black.opacity(0.08), radius: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Text("Access to Mac Photos").font(.system(size: 17, weight: .semibold))
                    Spacer(minLength: 4)
                    Button { showsPrivacy = false } label: {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.tertiary)
                    }.accessibilityLabel("Dismiss Photos information")
                }.padding(.trailing, 11)
                Text("Your photo library is shown here, but your prototype can only access the items you select.")
                    .font(.system(size: 16)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3).padding(.top, 6).padding(.trailing, 14)
                Divider().padding(.top, 14)
                Button("Learn More…") { privacyDetail = true }
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(.blue).padding(.vertical, 9)
                    .popover(isPresented: $privacyDetail) {
                        Text("Change Tango’s Photos access in System Settings → Privacy & Security → Photos.")
                            .frame(width: 230).padding()
                    }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 12).padding(.top, 12)
        .frame(minHeight: 162, alignment: .top)
        .background(Color(nsColor: dark ? .darkGray : NSColor(white: 0.953, alpha: 1)), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 20).padding(.bottom, 12)
    }

    private var photoList: some View {
        let selectedAlbum = currentAlbum?.album
        let albumPhotos = selectedAlbum.flatMap { source.snapshots[.album($0)]?.photos }
        let available: MacPickerLibrary.Photos
        if reviewingSelection { available = .pictures(selection) }
        else if album == "prototype" { available = .pictures(prototype) }
        else if album != nil { available = albumPhotos ?? .pictures([]) }
        else { available = library }

        return VStack(spacing: 0) {
            if showsPrivacy && album == nil && search == nil && !reviewingSelection { privacyBanner }
            let list = search.flatMap { $0.isEmpty ? nil : $0 }.map { query in
                MacPickerLibrary.Photos.pictures(available.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.album.localizedCaseInsensitiveContains(query) })
            } ?? available
            if source.denied && album == nil && !reviewingSelection {
                accessNotice
            } else if !reviewingSelection && list.isEmpty && (
                (source.snapshots[.photos] == nil && album == nil) || (selectedAlbum != nil && albumPhotos == nil)
            ) {
                ProgressView("Loading Photos…").padding(32)
            } else if list.isEmpty { Text("No Photos").font(.headline).foregroundStyle(.secondary).padding(32) }
            LazyVGrid(columns: grid, spacing: 1) {
                ForEach(list.prefix(visibleCount)) { photo in
                    Button {
                        if !multiple { submit([photo]) }
                        else if let index = selection.firstIndex(where: { $0.id == photo.id }) { selection.remove(at: index); if selection.isEmpty { reviewingSelection = false } }
                        else { selection.append(photo) }
                    } label: {
                        PreviewThumbnail(photo: photo, thumbnails: source.thumbnails).overlay(alignment: .bottomTrailing) {
                            if let index = selection.firstIndex(where: { $0.id == photo.id }) {
                                Text(String(index + 1)).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 22, height: 22).background(.blue, in: Circle())
                                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.6)).padding(5)
                            }
                        }
                    }
                    .accessibilityLabel(photo.title)
                }
                if list.count > visibleCount {
                    Color.clear.frame(height: 1).onAppear { visibleCount += 90 }.id(visibleCount)
                }
            }
        }
        .task(id: AlbumRequest(id: selectedAlbum?.id, revision: source.revision)) { [revision = source.revision] in
            if let selectedAlbum { await source.loadAlbum(.album(selectedAlbum), revision: revision) }
        }
    }

    private struct AlbumRequest: Equatable {
        let id: String?
        let revision: Int
    }

    private var accessNotice: some View {
        VStack(spacing: 12) {
            Text("Allow Tango to access Photos in System Settings, or choose photos with the system picker.")
            Button("Choose from Mac Photos…") { importPhotos(multiple) { submit($0) } }
        }.multilineTextAlignment(.center).padding()
    }

    private var collectionList: some View {
        LazyVStack(alignment: .leading, spacing: 32) {
            if source.denied { accessNotice }
            else if sections.isEmpty {
                if source.collectionsComplete && source.snapshots[.pinned] != nil { Text("No Collections").foregroundStyle(.secondary).padding() }
                else { ProgressView("Loading Collections…").padding() }
            }
            ForEach(sections.filter { section == nil || $0.name == section }, id: \.name) { row in
                shelf(row.name, names: row.albums)
            }
        }.padding(.top, 11).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shelf(_ title: String, names: [Shelf]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { section = title } label: {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 22, weight: .bold))
                    if section == nil { Image(systemName: "chevron.right").font(.system(size: 15, weight: .bold)).foregroundStyle(.secondary) }
                }
            }.padding(.leading, 20)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(names) { shelf in
                        let name = shelf.name
                        let cover = shelf.album.flatMap { source.snapshots[.cover($0)]?.photos.first }
                            ?? (shelf.album == nil ? prototype.first : nil)
                        Button { album = shelf.id } label: {
                            ZStack(alignment: .bottomLeading) {
                                Color.secondary.opacity(0.15)
                                if let cover {
                                    GeometryReader { box in
                                        PreviewThumbnail(photo: cover, thumbnails: source.thumbnails).aspectRatio(contentMode: .fill)
                                            .frame(width: box.size.width, height: box.size.height).clipped()
                                    }
                                }
                                if cover == nil {
                                    Image(systemName: name == "Screenshots" ? "rectangle.dashed" : "photo").font(.title)
                                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                                LinearGradient(colors: [.clear, .black.opacity(0.58)], startPoint: .center, endPoint: .bottom)
                                Text(title == "Pinned" && name == "Screenshots" ? "Screen\u{00AD}shots" : name)
                                    .font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                                    .lineLimit(2).multilineTextAlignment(.leading)
                                    .frame(maxWidth: title == "Pinned" ? 66 : nil, alignment: .leading)
                                    .padding(.horizontal, 14).padding(.bottom, 12)
                            }
                            .frame(width: (sheetWidth - 60) / 3, height: (sheetWidth - 60) / 3)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(alignment: .topTrailing) {
                                if title == "Shared Albums" {
                                    Image(systemName: "person.crop.circle.fill").symbolRenderingMode(.hierarchical)
                                        .font(.system(size: 23)).foregroundStyle(.white).shadow(radius: 2).padding(6)
                                }
                            }
                            .shadow(color: .black.opacity(0.09), radius: 5, y: 2)
                        }
                        .task(id: source.revision) { [revision = source.revision] in
                            if let album = shelf.album { await source.loadAlbum(.cover(album), revision: revision) }
                        }
                    }
                }.padding(.horizontal, 20)
            }.modifier(PickerScrolling(axis: .horizontal)).scrollClipDisabled()
        }
    }

    private var controls: some View {
        ZStack {
            HStack {
                Button { moreOptions.toggle() } label: { icon("ellipsis", label: "More options") }
                    .popover(isPresented: $moreOptions) {
                        VStack(alignment: .leading, spacing: 12) {
                            Button("Add from Mac Photos…") {
                                moreOptions = false
                                importPhotos(true) { added in imported.insert(contentsOf: added, at: 0); album = "prototype"; collections = true }
                            }
                            Button("Choose from Mac Photos…") {
                                moreOptions = false
                                importPhotos(multiple) { items in if !items.isEmpty { submit(items) } }
                            }
                        }.padding()
                    }
                Spacer()
                if (!collections || search != nil) && !reviewingSelection {
                    Button { search = search == nil ? "" : nil; album = nil } label: {
                        icon(search == nil ? "magnifyingglass" : "xmark", label: "Search Photos")
                    }
                }
            }
            Button {
                if multiple && !selection.isEmpty { reviewingSelection.toggle() }
                else { locationDetail.toggle() }
            } label: {
                VStack(spacing: 0) {
                    if multiple {
                        Text(selection.isEmpty ? "Select Photos" : reviewingSelection ? "Show All Photos" : "Show Selected (\(selection.count))")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    Label("Location Included", systemImage: "location.fill")
                        .labelIconToTitleSpacing(multiple ? 3 : 4)
                        .font(.system(size: multiple ? 12 : 15, weight: multiple ? .medium : .semibold))
                        .foregroundStyle(ink.opacity(multiple ? 0.80 : 1))
                }
                .foregroundStyle(ink)
                .padding(.horizontal, 13).frame(height: 48)
                .modifier(controlGlass)
            }.popover(isPresented: $locationDetail) {
                Text("Original library photos can include location metadata. The patch returns an image reference.")
                    .frame(width: 210).padding()
            }
        }.padding(.horizontal, 28).padding(.bottom, 28)
    }
}

/// The Mac viewer accepts a mouse drag across a thumbnail as a swipe on the phone.
private struct PickerScrolling: ViewModifier {
    let axis: Axis
    var containsRows = false
    @State private var position = ScrollPosition()
    @State private var offset: CGFloat = 0
    @State private var start: CGFloat?
    @State private var direction: Axis?

    func body(content: Content) -> some View {
        let scroll = content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                axis == .vertical ? geometry.visibleRect.minY : geometry.visibleRect.minX
            } action: { _, value in offset = value }
        let drag = DragGesture(minimumDistance: 6)
            .onChanged { drag in
                let delta = drag.translation
                if direction == nil {
                    direction = abs(delta.height) >= abs(delta.width) ? .vertical : .horizontal
                    start = offset
                }
                guard direction == axis, let start else { return }
                if axis == .vertical { position.scrollTo(y: max(0, start - delta.height)) }
                else { position.scrollTo(x: max(0, start - delta.width)) }
            }
            .onEnded { _ in
                direction = nil
                start = nil
            }
        // A vertical pan over an album row belongs to the enclosing list. A
        // horizontal pan belongs to the row. Both must see the start of the drag.
        if containsRows { scroll.simultaneousGesture(drag) }
        else { scroll.highPriorityGesture(drag) }
    }
}

/// The light picker keeps a frosted surface behind its black symbols over photos.
private struct PickerGlass: ViewModifier {
    let dark: Bool
    let overlap: CGFloat

    func body(content: Content) -> some View {
        content
            .background {
                Capsule().fill(.ultraThinMaterial)
                    .opacity(dark ? 0.72 * (1 - overlap) : 0.72)
                    .glassEffect(.clear.tint(dark ? .black.opacity(0.28 * overlap) : .white.opacity(0.16 * overlap)), in: Capsule())
            }
            .overlay(Capsule().strokeBorder(.primary.opacity(0.09), lineWidth: 1))
            .shadow(color: .black.opacity(dark ? 0.10 : 0.06), radius: 3, y: 1)
    }
}
