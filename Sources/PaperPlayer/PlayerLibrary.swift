import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Observation
import PaperHost
import PaperLink
import PaperModel
import UniformTypeIdentifiers

/// The prototypes kept on the phone: what the Mac sent and what was opened from a file.
/// Each is a `.tango` package, as the Mac saves one, with a picture of its first screen
/// beside it, so it plays with no Mac around.
///
/// Files are written off the main thread, one after another on one queue, so a prototype
/// with a large video does not stop the phone while it is kept, and two saves of the same
/// prototype land in the order they were made. `entries` changes at once. A file or a
/// download is read and checked off the main thread too (`add(fileAt:)`, `add(archive:)`):
/// a `.tangoz`'s checksums over hundreds of megabytes would otherwise stop the phone.
@Observable
public final class PlayerLibrary {
    public struct Entry: Identifiable, Codable, Equatable, Sendable {
        /// The prototype's id on the link, or one made for a file.
        public let id: String
        public var name: String
        public var saved: Date
        /// The host of the web link it was opened from (`SharedPrototype`), or nil for one
        /// from the Mac, Files or AirDrop. Absent from older libraries.
        public var link: String?
        /// Whether what it plays may reach this device and others on its network
        /// (`PrototypeHost.reachesLocalNetwork`): off for a file opened from Files or AirDrop,
        /// a `.tangoz` or a `.tango`, and for one downloaded from a link, and once off for an
        /// id, off until the entry is deleted. On for what the paired Mac sends. Kept apart
        /// from `link`, which a file has none of. Absent from older libraries, which read as
        /// on for all but a link's.
        public var reachesLocalNetwork: Bool

        public init(id: String, name: String, saved: Date, link: String? = nil, reachesLocalNetwork: Bool? = nil) {
            self.id = id
            self.name = name
            self.saved = saved
            self.link = link
            self.reachesLocalNetwork = reachesLocalNetwork ?? (link == nil)
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            saved = try container.decode(Date.self, forKey: .saved)
            link = try container.decodeIfPresent(String.self, forKey: .link)
            reachesLocalNetwork = try container.decodeIfPresent(Bool.self, forKey: .reachesLocalNetwork) ?? (link == nil)
        }
    }

    public private(set) var entries: [Entry] = []
    /// A problem reading or writing, in words for the person.
    public private(set) var problem: String?
    /// The picture of each entry's first screen, decoded once: a row shows it without
    /// reading the disk.
    public private(set) var pictures: [String: CGImage] = [:]

    private let folder: URL
    /// Runs something later; replaced in tests so nothing waits.
    @ObservationIgnored private let later: (Double, @escaping @MainActor () -> Void) -> Void
    @ObservationIgnored private var waiting: [String: (name: String, package: DocumentPackage, turn: Int)] = [:]
    @ObservationIgnored private var turn = 0
    /// Where files are written and read, in order.
    @ObservationIgnored private let disk = DispatchQueue(label: "com.tango.player.library", qos: .utility)
    /// Work on `disk` whose answer has not come back to the main thread.
    @ObservationIgnored private var outstanding = 0
    /// The newest save of each entry: a picture is drawn only for that one, and never for
    /// an entry deleted since.
    @ObservationIgnored private var saves: [String: Int] = [:]
    /// Packages handed to the disk queue and not yet written: reading an entry gets these,
    /// so a file opened from Files plays at once instead of reading a half-written folder.
    @ObservationIgnored private var unwritten: [String: DocumentPackage] = [:]

    /// How long after the last change a prototype is written: a drag on the Mac sends
    /// many, and only where it ends is worth keeping.
    public static let pause = 0.8

    /// Where iOS leaves a copy of a file another app opened in this one (Documents/Inbox, as
    /// the player does not open documents in place). The copy is deleted once kept.
    @ObservationIgnored private let inbox: URL?

    public init(
        folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Prototypes", isDirectory: true),
        inbox: URL? = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true),
        later: @escaping (Double, @escaping @MainActor () -> Void) -> Void = { seconds, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { work() } }
        }
    ) {
        self.folder = folder
        self.inbox = inbox
        self.later = later
        if let data = try? Data(contentsOf: index), let read = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = read.filter { FileManager.default.fileExists(atPath: packageURL($0.id).path) }
        }
        let files = entries.map { ($0.id, pictureURL($0.id)) }
        onDisk({
            files.compactMap { id, url in Self.decode(url).map { (id, $0) } }
        }, then: { [weak self] loaded in
            guard let self else { return }
            // A picture drawn since, or an entry saved or deleted since, wins over the disk.
            for (id, picture) in loaded where self.pictures[id] == nil && self.saves[id] == nil
                && self.entries.contains(where: { $0.id == id }) {
                self.pictures[id] = picture
            }
        })
    }

    private var index: URL { folder.appendingPathComponent("library.json") }

    /// A name for a file made from an id, which comes from outside: only what cannot
    /// leave the folder. An id that lost characters on the way, or was cut short, gets a
    /// short hash of the whole id, so `a/b` and `ab` are two files. Empty for an id with
    /// nothing left, which is not kept.
    static func fileName(for id: String) -> String {
        let kept = String(String.UnicodeScalarView(id.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "-"
        }))
        guard !kept.isEmpty else { return "" }
        let name = String(kept.prefix(80))
        return name == id ? name : name + "-" + LinkCoding.hash(Data(id.utf8)).prefix(10)
    }

    private func safe(_ id: String) -> String { Self.fileName(for: id) }
    private func packageURL(_ id: String) -> URL { folder.appendingPathComponent("\(safe(id)).tango", isDirectory: true) }
    public func pictureURL(_ id: String) -> URL { folder.appendingPathComponent("\(safe(id)).png") }

    // MARK: The disk

    /// Runs `work` on the disk queue after everything handed to it before, then `then`
    /// with its result on the main thread.
    private func onDisk<T: Sendable>(_ work: @escaping @Sendable () -> T, then: @escaping @MainActor (T) -> Void) {
        outstanding += 1
        let done: @MainActor (T) -> Void = { [weak self] result in
            then(result)
            self?.outstanding -= 1
        }
        disk.async {
            let result = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
        }
    }

    /// Returns once every file this library was asked to write or delete has been, and its
    /// picture drawn and written: for tests, and for anything that reads the folder itself.
    public func written() async {
        while outstanding > 0 {
            await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
                disk.async { DispatchQueue.main.async { finished.resume() } }
            }
        }
    }

    private func writeIndex() {
        let entries = entries, folder = folder, index = index
        onDisk({
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(entries).write(to: index, options: .atomic)
        }, then: { _ in })
    }

    // MARK: Keeping

    /// A prototype arrived from the Mac. It is written once things have been quiet for a
    /// moment; one that is not to be kept (a component's preview) is not.
    public func received(_ update: LinkMessage.Update, _ package: DocumentPackage) {
        guard update.keeps else { return }
        let id = update.prototype
        turn += 1
        let turn = turn
        waiting[id] = (update.name, package, turn)
        later(Self.pause) { [weak self] in self?.settle(id, turn: turn) }
    }

    /// Writes what waits for `id`, unless something newer arrived since `turn`: then that
    /// one's own wait decides. Writing a prototype (its videos, its picture) is work, and
    /// through a drag on the Mac none of it would be kept.
    private func settle(_ id: String, turn: Int? = nil) {
        guard let pending = waiting[id], turn == nil || pending.turn == turn else { return }
        waiting[id] = nil
        save(pending.package, id: id, name: pending.name)
    }

    /// Writes what is waiting now, as when the app goes to the background.
    public func flush() {
        for id in Array(waiting.keys) { settle(id) }
    }

    /// Keeps a prototype, replacing the one with the same id. The entry is listed at once
    /// and the files follow (`written()`); false only for an id that names no file. A
    /// write that fails takes the entry out again and says so in `problem`.
    /// `reachesLocalNetwork` off for a shared prototype; an id kept with it off stays off,
    /// whatever arrives under that id later, until the entry is deleted.
    @discardableResult
    public func save(
        _ package: DocumentPackage, id: String, name: String, at date: Date = Date(), link: String? = nil,
        reachesLocalNetwork: Bool = true, afterWrite: (@MainActor (_ written: Bool) -> Void)? = nil
    ) -> Bool {
        guard !safe(id).isEmpty else { return false }
        let wasShared = entries.contains { $0.id == id && !$0.reachesLocalNetwork }
        entries.removeAll { $0.id == id }
        entries.insert(Entry(id: id, name: name, saved: date, link: link, reachesLocalNetwork: reachesLocalNetwork && !wasShared), at: 0)
        problem = nil
        let save = (saves[id] ?? 0) + 1
        saves[id] = save
        unwritten[id] = package
        let entries = entries, folder = folder, index = index, place = packageURL(id)
        onDisk({
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try package.write(to: place)
                try JSONEncoder().encode(entries).write(to: index, options: .atomic)
                return true
            } catch {
                return false
            }
        }, then: { [weak self] written in
            afterWrite?(written)
            // A newer save of it, or its deletion, decides what is shown now.
            guard let self, self.saves[id] == save else { return }
            self.unwritten[id] = nil
            guard written else {
                self.problem = "“\(name)” could not be kept on this iPhone."
                self.entries.removeAll { $0.id == id }
                self.pictures[id] = nil
                self.writeIndex()
                return
            }
            self.drawPicture(of: package, id: id)
        })
        return true
    }

    /// Draws the picture of a kept prototype on the main thread, where its renderer runs,
    /// and writes it on the disk queue. One that cannot be drawn takes the old file away,
    /// so a row never shows the picture of what the prototype used to be.
    private func drawPicture(of package: DocumentPackage, id: String) {
        let picture = Self.picture(of: package)
        pictures[id] = picture
        let url = pictureURL(id)
        onDisk({
            if let picture, let data = Self.png(picture) {
                try? data.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }, then: { _ in })
    }

    /// A `.tango` package or a shared `.tangoz` opened from Files or AirDrop: a copy is
    /// kept, as a package, under an id made from what is in it, so the same file opened again
    /// is the same entry. Either may be someone else's (a `.tango` package arrives zipped in
    /// a message as easily as a `.tangoz` does), so it plays kept from this device's network;
    /// only what the paired Mac sends is the person's own. It is read and checked off the main thread. A copy
    /// iOS left in the inbox is deleted after the kept one is written (the package reads its
    /// files lazily), or at once when it could not be read: either way nothing else will open it.
    public func add(fileAt url: URL) async -> Entry? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.deletingPathExtension().lastPathComponent
        let read = await Task.detached(priority: .userInitiated) {
            Result {
                try Self.identified(
                    Self.isArchive(url) ? DocumentPackage(archiveContentsOf: url, mostBytes: Self.mostArchiveBytes) : DocumentPackage(contentsOf: url)
                )
            }
        }.value
        switch read {
        case let .success((package, id)):
            problem = nil
            // The inbox copy goes only once the kept one is written: if keeping it fails (the
            // phone is full), the file that came in is still there to try again.
            return keep(package, id: id, name: name, reachesLocalNetwork: false) { [weak self] written in
                if written { self?.discardIfInboxCopy(url) }
            }
        case let .failure(error):
            // One made with a newer tango is kept, to open once the app is updated; one that
            // cannot be read at all is of no use to anyone.
            if !report(error, name: name) { discardIfInboxCopy(url) }
            return nil
        }
    }

    /// The most a `.tangoz` opened on the phone may hold (256 MB), well under the Mac's
    /// ceiling: reading one holds the file and a copy of each entry at once, and iOS ends
    /// an app that takes much more.
    public nonisolated static let mostArchiveBytes = 256 << 20

    /// Keeps a package that came from outside under the id made from what it holds.
    private func keep(
        _ package: DocumentPackage, id: String, name: String, link: String? = nil, reachesLocalNetwork: Bool,
        afterWrite: (@MainActor (_ written: Bool) -> Void)? = nil
    ) -> Entry? {
        guard save(package, id: id, name: name, link: link, reachesLocalNetwork: reachesLocalNetwork, afterWrite: afterWrite) else { return nil }
        return entries.first
    }

    /// A package with the id it is kept under: a hash of everything in it (the document,
    /// every asset and extension file, by name), so the same prototype from a folder or a
    /// `.tangoz` is one entry, and one with the same document but other assets is another,
    /// not a silent replacement. Off the main thread: it reads every byte.
    nonisolated static func identified(_ package: DocumentPackage) throws -> (DocumentPackage, String) {
        var hash = SHA256()
        func add(_ name: String, _ data: Data) {
            hash.update(data: Data(name.utf8))
            withUnsafeBytes(of: UInt64(data.count).littleEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: data)
        }
        add(DocumentPackage.documentFileName, try package.document.encoded())
        for name in package.assets.keys.sorted() { add("assets/" + name, package.assets[name]!) }
        for id in package.extensions.keys.sorted() {
            let files = package.extensions[id]!
            for path in files.keys.sorted() { add("extensions/" + id + "/" + path, files[path]!) }
        }
        let hex = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return (package, "file-" + hex.prefix(24))
    }

    /// A shared prototype's bytes (a `.tangoz`), as a page's link downloaded them: read and
    /// checked off the main thread, up to what a download may be (`SharedPrototype.mostBytes`),
    /// and kept as a `.tangoz` opened from Files is, kept from this device's network,
    /// remembering the `link` host it came from.
    /// Nil, with the reason in `problem`, when they are not one.
    public func add(archive data: Data, name: String, link: String? = nil) async -> Entry? {
        let read = await Task.detached(priority: .userInitiated) {
            Result { try Self.identified(DocumentPackage(archive: data, mostBytes: SharedPrototype.mostBytes)) }
        }.value
        switch read {
        case let .success((package, id)):
            problem = nil
            return keep(package, id: id, name: name, link: link, reachesLocalNetwork: false)
        case let .failure(error):
            report(error, name: name)
            return nil
        }
    }

    /// Downloads a shared prototype from an https link (`SharedPrototype.link(from:)`) and
    /// keeps it, as one from that link's host. Nil, with the reason in `problem`, when it
    /// could not be downloaded or read. `configuration` is replaced in tests.
    public func add(
        downloadingFrom url: URL, configuration: URLSessionConfiguration = SharedPrototype.configuration()
    ) async -> Entry? {
        let name = SharedPrototype.name(for: url)
        let data: Data
        do {
            data = try await SharedPrototype.download(url, configuration: configuration)
        } catch is CancellationError {
            return nil
        } catch {
            problem = "“\(name)” could not be opened. " + error.localizedDescription
            return nil
        }
        return await add(archive: data, name: name, link: url.host(percentEncoded: false) ?? "the web")
    }

    /// Whether `url` is inside the inbox; a file opened anywhere else is not this app's to delete.
    func isInInbox(_ url: URL) -> Bool {
        guard let inbox else { return false }
        let base = inbox.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    private func discardIfInboxCopy(_ url: URL) {
        guard isInInbox(url) else { return }
        onDisk({ try? FileManager.default.removeItem(at: url) }, then: { _ in })
    }

    // MARK: Reading

    /// The package an entry holds. One made with a newer tango cannot be read, and says so.
    public func package(for entry: Entry) -> DocumentPackage? {
        if let package = unwritten[entry.id] {
            problem = nil
            return package
        }
        return read(packageURL(entry.id), name: entry.name)
    }

    private func read(_ url: URL, name: String) -> DocumentPackage? {
        do {
            let package = try Self.isArchive(url) ? DocumentPackage(archiveContentsOf: url) : DocumentPackage(contentsOf: url)
            problem = nil
            return package
        } catch {
            report(error, name: name)
        }
        return nil
    }

    /// Says why `name` could not be read, in `problem`. True when it was made with a newer tango.
    @discardableResult
    private func report(_ error: Error, name: String) -> Bool {
        if case Document.LoadError.unsupportedVersion = error {
            problem = "“\(name)” was made with a newer tango. Update this app to play it."
            return true
        } else if let error = error as? DocumentPackage.ArchiveError, let reason = error.errorDescription {
            problem = "“\(name)” could not be read. " + reason
        } else {
            problem = "“\(name)” could not be read."
        }
        return false
    }

    /// Whether a file is a shared prototype's one file rather than a package folder: by its
    /// extension, or by starting as a zip does.
    nonisolated static func isArchive(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { return false }
        if url.pathExtension.lowercased() == DocumentPackage.archiveFileExtension { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return DocumentPackage.looksLikeArchive((try? handle.read(upToCount: 4)) ?? Data())
    }

    public func delete(_ entry: Entry) {
        let id = entry.id
        waiting[id] = nil
        saves[id] = nil
        unwritten[id] = nil
        pictures[id] = nil
        entries.removeAll { $0.id == id }
        let package = packageURL(id), picture = pictureURL(id)
        onDisk({
            try? FileManager.default.removeItem(at: package)
            try? FileManager.default.removeItem(at: picture)
        }, then: { _ in })
        writeIndex()
    }

    // MARK: Pictures

    /// A small picture of a prototype's first frame. It sends nothing.
    static func picture(of package: DocumentPackage) -> CGImage? {
        let host = PrototypeHost(package: package, sendsRequests: false)
        let size = host.screenSize
        guard size.width >= 1, size.height >= 1, size.width <= 4096, size.height <= 4096 else { return nil }
        host.layout(in: CGRect(origin: .zero, size: size), fills: true, backingScale: 1)
        host.step(dt: 1.0 / 60)
        return host.picture(scale: min(1, 360 / size.width))
    }

    nonisolated static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    nonisolated static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
