import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Where a Video view's `video` is: a file of the document's assets, or a web address.
/// Players read files, and an asset is bytes in memory, so each one is written once to a
/// temporary folder under a name made from what is in it.
public enum VideoFiles {
    /// The kinds of file a Video view can play.
    public static let types: [UTType] = [.movie]

    /// What is known of the bytes an asset name last stood for, without keeping them: where
    /// they are in memory, how many there are, a fingerprint of their ends (so memory let go
    /// of and used again for other bytes of the same length is not mistaken for them), and
    /// the file they were written to. A movie is asked for every frame it plays, and hashing
    /// the whole of it each time would cost more than drawing it.
    private struct Known {
        var address: UnsafeRawPointer?
        var count: Int
        var fingerprint: Int
        var url: URL
    }

    private static var known: [String: Known] = [:]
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
        if let data = assets[source] { return file(named: source, data: data) }
        guard let url = URL(string: source), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    /// The file of an asset, and never a web address: for what is only read from the document.
    public static func assetURL(for name: String, assets: [String: Data]) -> URL? {
        assets[name].flatMap { file(named: name, data: $0) }
    }

    private static func address(of data: Data) -> UnsafeRawPointer? {
        data.withUnsafeBytes { UnsafeRawPointer($0.baseAddress) }
    }

    /// A hash of the first and last few thousand bytes and the length: cheap, and what
    /// differs between two files that happen to be the same length.
    static func fingerprint(of data: Data) -> Int {
        var hasher = Hasher()
        hasher.combine(data.count)
        let edge = 4096
        data.withUnsafeBytes { bytes in
            hasher.combine(bytes: UnsafeRawBufferPointer(rebasing: bytes.prefix(edge)))
            if bytes.count > edge { hasher.combine(bytes: UnsafeRawBufferPointer(rebasing: bytes.suffix(edge))) }
        }
        return hasher.finalize()
    }

    /// The name a file of these bytes is written under: their digest, and the asset's
    /// extension, which tells a player (or Model I/O) what it is.
    static func fileName(digest: String, for name: String) -> String {
        let suffix = (name as NSString).pathExtension.filter { $0.isLetter || $0.isNumber }
        return suffix.isEmpty ? digest : "\(digest).\(suffix)"
    }

    private static func file(named name: String, data: Data) -> URL? {
        let print = fingerprint(of: data)
        if let seen = known[name], seen.count == data.count, seen.address == address(of: data), seen.fingerprint == print,
           FileManager.default.fileExists(atPath: seen.url.path) {
            return seen.url
        }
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
        known[name] = Known(address: address(of: data), count: data.count, fingerprint: print, url: url)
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
        written.removeAll()
        pruned = false
    }
}
