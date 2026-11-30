import AppKit
import CryptoKit
import ImageIO
import PaperEngine
import PaperGallery
import PaperHost
import PaperModel
import UniformTypeIdentifiers

/// Pictures of first screens for the Welcome window and the gallery, drawn once and kept.
///
/// A picture is looked for in memory, then on disk (the user's Caches folder), and only then
/// drawn, on the main actor since a prototype runs there. An example's picture is kept under a
/// stamp of the app's build, so it is drawn again only after the app changes; a recent file's
/// under its path and modification date, so saving it again draws it again. Callers asking for
/// the same picture at once share one drawing. `prewarm` draws what is missing in idle time, so
/// the gallery is usually ready before it opens, and stops when the window asking goes.
///
/// A picture drawn while a font or Material glyph it names was not on this Mac yet
/// (`WebAssets.misses`: pictures never fetch) is shown but not kept, so it is drawn again,
/// right, once a Viewer has fetched what it lacked.
@MainActor final class WelcomeThumbnails {
    static let shared = WelcomeThumbnails(directory: defaultDirectory, stamp: buildStamp)
    /// The most pictures kept in memory, and of recent files on disk.
    static let mostPictures = 200
    /// How many other builds' example folders are kept: a Debug build and the installed app
    /// share this folder, and taking turns should not make each draw everything again.
    static let otherBuildsKept = 3

    /// Where the pictures are kept: a folder per build stamp for examples, and `recent`.
    let directory: URL
    /// What the app's build is, so examples drawn by another build are drawn again.
    let stamp: String
    /// How many pictures have been drawn (rather than read), for tests.
    private(set) var draws = 0

    private var memory: [String: NSImage] = [:]
    private var drawing: [String: Task<NSImage?, Never>] = [:]
    private var prewarming: Task<Void, Never>?
    private var prewarmRun = UUID()
    private var tidying: Task<Void, Never>?

    init(directory: URL, stamp: String) {
        self.directory = directory
        self.stamp = Self.fileSafe(stamp)
    }

    // MARK: Asking

    func picture(for entry: WelcomeEntry) async -> NSImage? {
        let place = place(for: entry)
        if let image = memory[place.path] { return image }
        guard let image = await made(entry, at: place) else { return nil }
        if case .recent(let recent) = entry {
            // A file saved again has a new picture; the old ones for it go.
            let prefix = place.deletingLastPathComponent().appendingPathComponent(Self.recentPrefix(recent.url, extensions: extensionStamp)).path
            memory = memory.filter { !$0.key.hasPrefix(prefix) }
        }
        if memory.count >= Self.mostPictures { memory.removeAll() }
        memory[place.path] = image
        return image
    }

    /// Draws every example's picture not already kept, one at a time with a pause between,
    /// so the windows stay responsive. Kept on disk only: nothing is held in memory for it.
    /// The window that starts it stops it when it goes (`stopPrewarm`), so a document opened
    /// at once is not slowed by drawing behind it.
    func prewarm(_ items: [GalleryItem]) {
        if let running = prewarming, !running.isCancelled { return }
        let run = UUID()
        prewarmRun = run
        prewarming = Task {
            defer { if prewarmRun == run { prewarming = nil } }
            for item in items {
                if Task.isCancelled { break }
                let entry = WelcomeEntry.example(item)
                let place = place(for: entry)
                if memory[place.path] != nil { continue }
                let kept = await Task.detached(priority: .utility) { FileManager.default.fileExists(atPath: place.path) }.value
                if kept { continue }
                _ = await made(entry, at: place)
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
    }

    func stopPrewarm() { prewarming?.cancel() }

    /// Waits for a prewarm to finish, for tests.
    func prewarmed() async { await prewarming?.value }

    /// Waits for the once-a-run tidying to finish, for tests.
    func tidied() async { await tidying?.value }

    // MARK: Making

    /// The picture from disk, or drawn and written there; one drawing for everyone asking.
    private func made(_ entry: WelcomeEntry, at place: URL) async -> NSImage? {
        if let running = drawing[place.path] { return await running.value }
        let task = Task { () -> NSImage? in
            defer { drawing[place.path] = nil }
            tidyOnce()
            if let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: place) }).value,
               let image = NSImage(data: data) {
                return image
            }
            return await draw(entry, to: place)
        }
        drawing[place.path] = task
        return await task.value
    }

    private func draw(_ entry: WelcomeEntry, to place: URL) async -> NSImage? {
        let package: DocumentPackage
        switch entry {
        case .recent(let recent):
            // Read off the main thread: a package with movies in it is large.
            let url = recent.url
            guard let read = await Task.detached(priority: .utility, operation: { try? DocumentPackage(contentsOf: url) }).value
            else { return nil }
            package = read
        case .example(let item):
            package = item.package()
        }
        await Task.yield()
        let misses = WebAssets.shared.misses
        guard let bitmap = ViewerSnapshot.bitmap(
            of: package.document, assets: package.assets,
            registry: ExtensionStore.shared.registry(carrying: package.carried)
        ), let picture = bitmap.cgImage else { return nil }
        draws += 1
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        // Drawn without a font or glyph this Mac has not fetched yet: shown, not kept.
        guard WebAssets.shared.misses == misses else { return image }
        let older: String? = if case .recent(let recent) = entry { Self.recentPrefix(recent.url, extensions: extensionStamp) } else { nil }
        await Task.detached(priority: .utility) { Self.write(picture, to: place, replacing: older) }.value
        return image
    }

    // MARK: Disk

    /// Where an entry's picture is kept.
    func place(for entry: WelcomeEntry) -> URL {
        switch entry {
        case .example(let item):
            return directory.appendingPathComponent("examples-\(stamp)", isDirectory: true)
                .appendingPathComponent(Self.fileSafe(item.id) + ".png")
        case .recent(let recent):
            let when = String(recent.modified?.timeIntervalSince1970 ?? 0)
            return directory.appendingPathComponent("recent", isDirectory: true)
                .appendingPathComponent(Self.recentPrefix(recent.url, extensions: extensionStamp) + Self.hash(when).prefix(12) + ".png")
        }
    }

    /// The start of every picture's name kept for one file: its path and the extensions
    /// installed, hashed, so installing one the file uses draws it again.
    nonisolated static func recentPrefix(_ url: URL, extensions: String) -> String {
        String(hash(url.standardizedFileURL.path + "|" + extensions).prefix(24)) + "-"
    }

    /// The extensions turned on, by id and version.
    private var extensionStamp: String {
        ExtensionStore.shared.installed.filter(\.isEnabled)
            .map { "\($0.package.id)@\($0.package.version)" }.sorted().joined(separator: ",")
    }

    nonisolated private static func write(_ picture: CGImage, to place: URL, replacing prefix: String?) {
        let folder = place.deletingLastPathComponent()
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        if let prefix, let names = try? files.contentsOfDirectory(atPath: folder.path) {
            // A file saved again has a new picture; the old ones for it go.
            for name in names where name.hasPrefix(prefix) { try? files.removeItem(at: folder.appendingPathComponent(name)) }
        }
        let staging = folder.appendingPathComponent(".\(UUID().uuidString).png")
        guard let destination = CGImageDestinationCreateWithURL(staging as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, picture, nil)
        guard CGImageDestinationFinalize(destination) else { try? files.removeItem(at: staging); return }
        if files.fileExists(atPath: place.path) {
            _ = try? files.replaceItemAt(place, withItemAt: staging)
        } else {
            try? files.moveItem(at: staging, to: place)
        }
        if files.fileExists(atPath: staging.path) { try? files.removeItem(at: staging) }
    }

    /// Once a run: examples drawn by all but the last few other builds go, and recent
    /// files' pictures are trimmed to the newest `mostPictures`.
    private func tidyOnce() {
        guard tidying == nil else { return }
        let directory = directory, current = "examples-\(stamp)", most = Self.mostPictures, others = Self.otherBuildsKept
        tidying = Task.detached(priority: .utility) {
            let files = FileManager.default
            // This build's folder counts as the newest from now on.
            try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: directory.appendingPathComponent(current).path)
            let builds = Self.newestFirst((try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("examples-") && $0.lastPathComponent != current }
            for url in builds.dropFirst(others) { try? files.removeItem(at: url) }
            let recent = directory.appendingPathComponent("recent", isDirectory: true)
            let kept = (try? files.contentsOfDirectory(at: recent, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for url in Self.newestFirst(kept).dropFirst(most) { try? files.removeItem(at: url) }
        }
    }

    nonisolated private static func newestFirst(_ urls: [URL]) -> [URL] {
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return urls.sorted { date($0) > date($1) }
    }

    // MARK: Defaults

    static var defaultDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Tango", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
    }

    /// The app's version and its executable's date and size: changes with every build, so a
    /// rebuilt app (whose examples or drawing may differ) draws its examples again, once.
    static var buildStamp: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        var stamp = version
        if let executable = Bundle.main.executableURL,
           let values = try? executable.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) {
            stamp += "-\(Int(values.contentModificationDate?.timeIntervalSince1970 ?? 0))-\(values.fileSize ?? 0)"
        }
        return stamp
    }

    nonisolated private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func fileSafe(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "_" })
    }
}
