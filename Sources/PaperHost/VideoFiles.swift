import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Where a Video view's `video` is: a file of the document's assets, or a web address.
/// Players read files, and an asset is bytes in memory, so each one is written once to a
/// temporary folder under a name made from what is in it.
public enum VideoFiles {
    /// The kinds of file a Video view can play.
    public static let types: [UTType] = [.movie]

    /// The bytes an asset name last stood for and the file they were written to. A movie is
    /// asked for every frame it plays, and hashing the whole of it each time would cost more
    /// than drawing it, so bytes are known again by their storage: holding `data` shares the
    /// document's buffer (no copy while the asset is there), and because it is held, a
    /// change to the asset's bytes copies them to new storage instead of changing these in
    /// place, and this storage cannot be let go of and used again for other bytes.
    private struct Known {
        var data: Data
        var url: URL
    }

    private static var known: [String: Known] = [:]
    /// The last few files found, by the bytes' storage rather than the name: two documents
    /// open at once each ask with their own assets, and forgetting one's names for the other
    /// must not mean hashing a whole movie again every frame. Holding `data` keeps the storage
    /// from being used again for other bytes. Few, as each holds a movie in memory.
    private static var recent: [Known] = []
    static let mostRecent = 8
    /// How many times bytes were hashed, for tests.
    private(set) static var hashes = 0
    /// The names whose bytes are held, for tests.
    static var knownNames: Set<String> { Set(known.keys) }
    /// The files written in this run, by the digest of their bytes: the same bytes under
    /// two names are one file.
    private static var written: [String: URL] = [:]
    /// How many names are remembered at most; past it they are forgotten and found again.
    static let mostKnown = 64
    /// Files in the folder untouched for this long are deleted, once a run.
    static let keptFor: TimeInterval = 7 * 24 * 60 * 60
    private static var pruned = false

    public static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Tango Videos", isDirectory: true)
    }

    /// The file or address `source` names, or nil when it names neither.
    public static func url(for source: String, assets: [String: Data]) -> URL? {
        forgetGone(assets)
        if let data = assets[source] { return file(named: source, data: data) }
        guard let url = URL(string: source), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    /// The file of an asset, and never a web address: for what is only read from the document.
    public static func assetURL(for name: String, assets: [String: Data]) -> URL? {
        forgetGone(assets)
        return assets[name].flatMap { file(named: name, data: $0) }
    }

    /// Lets go of the bytes of names these assets no longer hold, so a movie taken out of the
    /// document is not kept in memory for its name.
    private static func forgetGone(_ assets: [String: Data]) {
        guard known.keys.contains(where: { assets[$0] == nil }) else { return }
        known = known.filter { assets[$0.key] != nil }
    }

    /// Whether two `Data` are the very same bytes in the same storage.
    private static func sameStorage(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return a.withUnsafeBytes { one in b.withUnsafeBytes { two in one.baseAddress == two.baseAddress } }
    }

    /// The name a file of these bytes is written under: their digest, and the asset's
    /// extension, which tells a player (or Model I/O) what it is.
    static func fileName(digest: String, for name: String) -> String {
        let suffix = (name as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }
        return suffix.isEmpty ? digest : "\(digest).\(suffix)"
    }

    private static func file(named name: String, data: Data) -> URL? {
        if let seen = known[name], sameStorage(seen.data, data), FileManager.default.fileExists(atPath: seen.url.path) {
            return seen.url
        }
        // The same bytes under a name of another kind (`a` and `a.obj`) are another file:
        // a reader goes by the file's extension.
        let suffix = fileName(digest: "", for: name)
        if let seen = recent.first(where: { sameStorage($0.data, data) && $0.url.lastPathComponent.hasSuffix(suffix) && ($0.url.pathExtension.isEmpty == suffix.isEmpty) }),
           FileManager.default.fileExists(atPath: seen.url.path) {
            if known.count >= mostKnown, known[name] == nil { known.removeAll() }
            known[name] = seen
            return seen.url
        }
        hashes += 1
        let digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        let key = fileName(digest: digest, for: name)
        let url: URL
        if let made = written[key], FileManager.default.fileExists(atPath: made.path) {
            url = made
        } else {
            prune()
            url = folder.appendingPathComponent(key)
            let files = FileManager.default
            if files.fileExists(atPath: url.path) {
                // Written by an earlier run: it is in use again, so it is not old.
                try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            } else {
                do {
                    try files.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                } catch {
                    return nil
                }
            }
            written[key] = url
        }
        if known.count >= mostKnown, known[name] == nil { known.removeAll() }
        known[name] = Known(data: data, url: url)
        recent.append(Known(data: data, url: url))
        if recent.count > mostRecent { recent.removeFirst(recent.count - mostRecent) }
        return url
    }

    /// Deletes files earlier runs wrote and nothing has used for `keptFor`, so the folder
    /// does not grow with every movie ever played.
    static func prune(now: Date = Date()) {
        guard !pruned else { return }
        pruned = true
        let files = FileManager.default
        guard let contents = try? files.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        for file in contents {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > keptFor { try? files.removeItem(at: file) }
        }
    }

    /// Forgets what this run wrote and pruned; for tests.
    static func forget() {
        known.removeAll()
        recent.removeAll()
        hashes = 0
        written.removeAll()
        pruned = false
    }
}
