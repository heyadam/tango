import AppKit
import Photos
import Observation

/// A snapshot of the Photos library visible to Tango when the viewer sheet opens.
nonisolated struct MacPickerLibrary {
    struct Album: Identifiable, Hashable {
        let id: String
        let name: String
        let collection: PHAssetCollection?
        let pictures: [PreviewPhoto]

        init(_ collection: PHAssetCollection) {
            self.collection = collection
            id = collection.localIdentifier
            name = collection.assetCollectionSubtype == .smartAlbumRecentlyAdded ? "Recently Saved" : collection.localizedTitle ?? "Album"
            pictures = []
        }

        init(id: String, name: String, pictures: [PreviewPhoto]) {
            self.id = id
            self.name = name
            self.pictures = pictures
            collection = nil
        }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    enum Photos: RandomAccessCollection {
        case assets(PHFetchResult<PHAsset>)
        case recentlySaved(PHFetchResult<PHAsset>, indices: [Int])
        case pictures([PreviewPhoto])

        var startIndex: Int { 0 }
        var endIndex: Int {
            switch self {
            case let .assets(assets): assets.count
            case let .recentlySaved(_, indices): indices.count
            case let .pictures(photos): photos.count
            }
        }
        subscript(index: Int) -> PreviewPhoto {
            switch self {
            case let .assets(assets): PreviewPhoto(asset: assets.object(at: index))
            case let .recentlySaved(assets, indices): PreviewPhoto(asset: assets.object(at: indices[index]))
            case let .pictures(photos): photos[index]
            }
        }
    }

    let photos: Photos
    var recentAlbumID: String?
    var pinned: [Album] = []
    var albums: [Album] = []
    var shared: [Album] = []
    var people: [Album] = []
    enum Part: Hashable {
        case firstPage, photos, pinned, collections
        case cover(Album), album(Album)
    }

    typealias Publish = @MainActor @Sendable (Self) -> Void

    @concurrent static func fetch(_ part: Part, publish: Publish) async -> Self {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        // PhotoKit exposes addedDate on each asset, but not as a supported fetch sort key.
        // Sort lightweight indices off the main actor and keep thumbnail loading lazy.
        func recentFirst(_ assets: PHFetchResult<PHAsset>) -> Photos {
            let dates = (0..<assets.count).map { index in
                let asset = assets.object(at: index)
                return asset.addedDate ?? asset.creationDate ?? .distantPast
            }
            return .recentlySaved(assets, indices: dates.indices.sorted { dates[$0] > dates[$1] })
        }
        func collections(_ type: PHAssetCollectionType, _ subtype: PHAssetCollectionSubtype) -> [PHAssetCollection] {
            let result = PHAssetCollection.fetchAssetCollections(with: type, subtype: subtype, options: nil)
            return (0..<result.count).map { result.object(at: $0) }
        }
        switch part {
        case .firstPage:
            // Bound the first fetch independently of the size of the user's library.
            options.fetchLimit = 60
            let recent = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRecentlyAdded, options: nil)
            if let album = recent.firstObject {
                let batch = PHAsset.fetchAssets(in: album, options: options)
                if batch.count > 0 { return Self(photos: recentFirst(batch), recentAlbumID: album.localIdentifier) }
            }
            return Self(photos: recentFirst(PHAsset.fetchAssets(with: .image, options: options)))
        case .photos:
            return Self(photos: recentFirst(PHAsset.fetchAssets(with: .image, options: options)))
        case .pinned:
            let types: [PHAssetCollectionSubtype] = [.smartAlbumFavorites, .smartAlbumRecentlyAdded, .smartAlbumScreenshots]
            return Self(photos: .pictures([]), pinned: types.flatMap { collections(.smartAlbum, $0) }.map(Album.init))
        case let .album(album):
            guard let collection = album.collection else { return Self(photos: .pictures(album.pictures)) }
            let assets = PHAsset.fetchAssets(in: collection, options: options)
            return Self(photos: collection.assetCollectionSubtype == .smartAlbumRecentlyAdded ? recentFirst(assets) : .assets(assets))
        case let .cover(album):
            guard let collection = album.collection else { return Self(photos: .pictures(Array(album.pictures.prefix(1)))) }
            if collection.assetCollectionSubtype == .smartAlbumRecentlyAdded {
                // This cover is the most recently saved image, even if it was taken years ago.
                let assets = PHAsset.fetchAssets(in: collection, options: options)
                var newest: PHAsset?
                var newestDate = Date.distantPast
                for index in 0..<assets.count {
                    if Task.isCancelled { break }
                    let asset = assets.object(at: index)
                    let date = asset.addedDate ?? asset.creationDate ?? .distantPast
                    if newest == nil || date > newestDate { newest = asset; newestDate = date }
                }
                return Self(photos: .pictures(newest.map { [PreviewPhoto(asset: $0)] } ?? []))
            }
            if let key = PHAsset.fetchKeyAssets(in: collection, options: nil)?.firstObject, key.mediaType == .image {
                return Self(photos: .pictures([PreviewPhoto(asset: key)]))
            }
            options.fetchLimit = 1
            return Self(photos: .assets(PHAsset.fetchAssets(in: collection, options: options)))
        case .collections:
            break
        }
        let regular = collections(.album, .any)
        var listing = Self(photos: .pictures([]), shared: regular.filter { $0.assetCollectionSubtype == .albumCloudShared }.map(Album.init))
        let topLevel = PHCollectionList.fetchTopLevelUserCollections(with: nil)
        let topAlbums = (0..<topLevel.count).compactMap { topLevel.object(at: $0) as? PHAssetCollection }
        var faces = regular.filter { $0.assetCollectionSubtype == .albumSyncedFaces }
        let folders = PHCollectionList.fetchCollectionLists(with: .smartFolder, subtype: .smartFolderFaces, options: nil)
        for index in 0..<folders.count {
            let children = PHCollection.fetchCollections(in: folders.object(at: index), options: nil)
            faces += (0..<children.count).compactMap { children.object(at: $0) as? PHAssetCollection }
        }
        var seen = Set<String>()
        let people = faces.filter { seen.insert($0.localIdentifier).inserted }
        listing.people = people.map(Album.init)
        await publish(listing)

        // Preserve Photos' ordering and omit video-only and empty albums. A single
        // unsorted image proves membership; full image lists load when an album opens.
        options.fetchLimit = 1
        options.sortDescriptors = nil
        var albumIDs = Set<String>()
        for collection in topAlbums + regular {
            guard !Task.isCancelled else { break }
            guard collection.assetCollectionSubtype != .albumCloudShared,
                  !seen.contains(collection.localIdentifier), albumIDs.insert(collection.localIdentifier).inserted,
                  PHAsset.fetchAssets(in: collection, options: options).firstObject != nil else { continue }
            listing.albums.append(Album(collection))
            if listing.albums.count == 1 || listing.albums.count == 4 || listing.albums.count.isMultiple(of: 16) {
                await publish(listing)
            }
        }
        return listing
    }
}

/// Shared by the editor's viewer windows. A change to Photos retires both the index and
/// its thumbnail cache; an older fetch finishing later cannot repopulate either one.
@Observable final class MacPickerSource: NSObject, PHPhotoLibraryChangeObserver {
    static let shared = MacPickerSource(fetch: MacPickerLibrary.fetch, systemLibrary: PHPhotoLibrary.shared)
    private let fetch: (MacPickerLibrary.Part, MacPickerLibrary.Publish) async -> MacPickerLibrary
    private let systemLibrary: (() -> PHPhotoLibrary)?
    @ObservationIgnored private var loads: [MacPickerLibrary.Part: Task<Void, Never>] = [:]
    @ObservationIgnored private var observing = false
    private var status: PHAuthorizationStatus?
    private(set) var revision = 0
    private(set) var collectionsComplete = false
    private(set) var thumbnails = MacPickerThumbnails()
    private(set) var snapshots: [MacPickerLibrary.Part: MacPickerLibrary] = [:]
    var denied: Bool { status == .denied || status == .restricted }

    init(fetch: @escaping (MacPickerLibrary.Part, MacPickerLibrary.Publish) async -> MacPickerLibrary, systemLibrary: (() -> PHPhotoLibrary)? = nil) {
        self.fetch = fetch
        self.systemLibrary = systemLibrary
    }

    func checkPermission() {
        guard systemLibrary != nil else { return }
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if let status, status != current { invalidate() }
        status = current
    }

    func open(collections: Bool) async {
        if let systemLibrary {
            checkPermission()
            if status == .notDetermined {
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            }
            guard status == .authorized || status == .limited else { return }
            if !observing { systemLibrary().register(self); observing = true }
        }
        if collections {
            async let pinned: Void = load(.pinned)
            await load(.collections)
            await pinned
        } else if snapshots[.photos] == nil {
            let version = revision
            await load(.firstPage)
            guard revision == version else { return }
            async let pinned: Void = load(.pinned)
            await load(.photos)
            await pinned
        }
    }

    func loadAlbum(_ part: MacPickerLibrary.Part, revision expected: Int) async {
        guard revision == expected, !denied, !Task.isCancelled else { return }
        if case let .cover(album) = part, snapshots[part] == nil,
           snapshots[.firstPage]?.recentAlbumID == album.id,
           let latest = snapshots[.photos]?.photos.first, latest.id == snapshots[.firstPage]?.photos.first?.id {
            // The newest image in the entire library is known to be in Recently Saved.
            snapshots[part] = MacPickerLibrary(photos: .pictures([latest]))
            return
        }
        await load(part)
    }

    private func load(_ part: MacPickerLibrary.Part) async {
        if let task = loads[part] { await task.value; return }
        if snapshots[part] != nil { return }
        let version = revision
        let task = Task {
            let result = await fetch(part) { [weak self] partial in
                guard let self, revision == version else { return }
                snapshots[part] = partial
            }
            guard !Task.isCancelled else { return }
            snapshots[part] = result
            if part == .collections { collectionsComplete = true }
            loads[part] = nil
        }
        loads[part] = task
        await task.value
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in invalidate() }
    }

    func invalidate() {
        for task in loads.values { task.cancel() }
        loads.removeAll()
        snapshots.removeAll()
        collectionsComplete = false
        thumbnails = MacPickerThumbnails()
        revision += 1
    }
}

extension PreviewPhoto {
    nonisolated init(asset: PHAsset) {
        self.init(title: nil,
                  album: "Photos", source: .library(asset))
    }
}

/// PhotoKit owns the iCloud download. Cancelling a tile or dismissing the sheet cancels its request.
nonisolated final class MacPickerThumbnails: @unchecked Sendable {
    // NSCache is thread safe, including calls made from PhotoKit's delivery queue.
    private let images = NSCache<NSString, CGImage>()
    init() { images.totalCostLimit = 48 * 1024 * 1024 }

    func thumbnail(_ asset: PHAsset, pixels: Int) -> AsyncStream<CGImage> {
        let key = asset.localIdentifier + "/thumbnail/" + String(pixels)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            if let image = images.object(forKey: key as NSString) {
                stream.yield(image)
                stream.finish()
                return
            }
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .opportunistic
            let id = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                contentMode: .aspectFill, options: options) { @Sendable image, info in
                    let final = info?[PHImageResultIsDegradedKey] as? Bool != true
                    if let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        if final { self.images.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height) }
                        stream.yield(image)
                    }
                    if final { stream.finish() }
                }
            stream.onTermination = { @Sendable _ in PHImageManager.default().cancelImageRequest(id) }
        }
    }

}

nonisolated enum MacPickerImage {
    static func data(_ asset: PHAsset) async -> Data? {
        let results = AsyncStream<Data> { stream in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            let id = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { @Sendable data, _, _, _ in
                if let data { stream.yield(data) }
                stream.finish()
            }
            stream.onTermination = { @Sendable _ in PHImageManager.default().cancelImageRequest(id) }
        }
        for await data in results { return data }
        return nil
    }
}
