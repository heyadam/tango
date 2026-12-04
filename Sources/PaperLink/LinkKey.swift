import Foundation
import os
import Security

/// The secret a Mac and the phones paired with it share. The Mac makes it once and shows
/// it as a QR code; a phone scans it once. It keys the link's TLS session, so nothing is
/// sent to, or taken from, a device that does not have it.
///
/// It is 32 random bytes and never a code short enough to type: a short code used as a TLS
/// pre-shared key can be guessed from one recorded handshake.
public struct LinkKey: Equatable, Sendable {
    public let bytes: Data

    public static let length = 32
    static let prefix = "tango-link:"

    public init?(bytes: Data) {
        guard bytes.count == Self.length else { return nil }
        self.bytes = bytes
    }

    /// A new key from the system's random numbers.
    public static func random() -> LinkKey {
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        precondition(status == errSecSuccess, "No random numbers")
        return LinkKey(bytes: Data(bytes))!
    }

    /// The key as text: what the QR code holds.
    public var text: String {
        Self.prefix + bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.prefix) else { return nil }
        var base = text.dropFirst(Self.prefix.count)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard base.count <= 64 else { return nil }
        while base.count % 4 != 0 { base += "=" }
        guard let bytes = Data(base64Encoded: base) else { return nil }
        self.init(bytes: bytes)
    }
}

/// Where a link key is kept between launches.
public protocol LinkKeyStore: Sendable {
    func load() -> LinkKey?
    func save(_ key: LinkKey?)
    /// Whether there may be a key that could not be read just now (the keychain said no).
    /// Making a new one then would unpair every phone for nothing.
    var isUnreadable: Bool { get }
}

extension LinkKeyStore {
    public var isUnreadable: Bool { false }
}

/// The keychain, on this device only.
public struct KeychainLinkKeyStore: LinkKeyStore {
    private static let logger = Logger(subsystem: "com.heyadam.tango", category: "PaperLink")

    /// Security framework calls, injectable in tests without touching the real keychain.
    struct Operations: Sendable {
        var copyMatching: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
        var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus
        var add: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
        var delete: @Sendable (CFDictionary) -> OSStatus

        static let system = Operations(
            copyMatching: { SecItemCopyMatching($0, $1) },
            update: { SecItemUpdate($0, $1) },
            add: { SecItemAdd($0, $1) },
            delete: { SecItemDelete($0) }
        )
    }

    public let service: String
    private let operations: Operations

    public init(service: String = "com.tango.device-link") {
        self.service = service
        self.operations = .system
    }

    init(service: String = "com.tango.device-link", operations: Operations) {
        self.service = service
        self.operations = operations
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "key"]
    }

    public var isUnreadable: Bool {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = operations.copyMatching(query as CFDictionary, &item)
        return status != errSecSuccess && status != errSecItemNotFound
    }

    public func load() -> LinkKey? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard operations.copyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return LinkKey(bytes: data)
    }

    /// Updates the keychain item in place when present, adding it only if absent, so a failed
    /// write never destroys an existing key. Returns the resulting `OSStatus`.
    @discardableResult
    public func saveStatus(_ key: LinkKey?) -> OSStatus {
        guard let key else {
            let status = operations.delete(query as CFDictionary)
            return status == errSecItemNotFound ? errSecSuccess : status
        }
        let attributes: [String: Any] = [
            kSecValueData as String: key.bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrLabel as String: "tango device link",
        ]
        let updated = operations.update(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return errSecSuccess }
        guard updated == errSecItemNotFound else { return updated }
        var item = query
        for (name, value) in attributes { item[name] = value }
        return operations.add(item as CFDictionary, nil)
    }

    public func save(_ key: LinkKey?) {
        let status = saveStatus(key)
        if status != errSecSuccess {
            Self.logger.error("Could not save link key to keychain (OSStatus \(status))")
        }
    }
}

/// A file only this user can read: the Mac's place for its key. The keychain guards nothing
/// more here (whatever runs as the person and could read the file can read their documents,
/// which is all the key lets a phone have), and on the Mac it asks the person about every
/// build signed differently from the one that saved the key.
///
/// `migratingFrom` is where an older build kept the key: read once when the file has none,
/// and copied into the file, so phones already paired stay paired.
public struct FileLinkKeyStore: LinkKeyStore {
    private static let logger = Logger(subsystem: "com.heyadam.tango", category: "PaperLink")

    public let url: URL
    private let previous: (any LinkKeyStore)?

    public init(url: URL, migratingFrom previous: (any LinkKeyStore)? = nil) {
        self.url = url
        self.previous = previous
    }

    /// `~/Library/Application Support/Tango/device-link-key`.
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tango", isDirectory: true)
            .appendingPathComponent("device-link-key")
    }

    private var hasFile: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A file that is there but will not open (its owner or mode changed in a restore), or,
    /// with no file, an older store that may hold the key and would not hand it over. A file
    /// that opens and holds no key is not: a new key loses nothing a phone could still use.
    public var isUnreadable: Bool {
        if hasFile { return (try? Data(contentsOf: url)) == nil }
        return previous?.isUnreadable ?? false
    }

    public func load() -> LinkKey? {
        if hasFile {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return LinkKey(text: text)
        }
        guard let key = previous?.load() else { return nil }
        save(key)
        return key
    }

    public func save(_ key: LinkKey?) {
        do {
            try writeFile(key)
        } catch {
            Self.logger.error("Could not save the link key to \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func writeFile(_ key: LinkKey?) throws {
        let files = FileManager.default
        guard let key else {
            if hasFile { try files.removeItem(at: url) }
            return
        }
        let folder = url.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Made readable by this user alone before the key is in it, then moved over the old
        // one in one step, so neither a reader nor a crash ever sees half a key.
        let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        func failure(_ code: Int32) -> POSIXError { POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw failure(errno) }
        let bytes = Array(key.text.utf8)
        // errno is taken right after the call that failed, before close can change it.
        var problem: Int32 = 0
        let written = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        if written != bytes.count { problem = written < 0 ? errno : EIO }
        if problem == 0, fsync(descriptor) != 0 { problem = errno }
        close(descriptor)
        if problem == 0, rename(temporary.path, url.path) != 0 { problem = errno }
        guard problem == 0 else {
            try? files.removeItem(at: temporary)
            throw failure(problem)
        }
    }
}

/// A key kept only while the app runs; for tests.
public final class MemoryLinkKeyStore: LinkKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: LinkKey?
    public init(_ key: LinkKey? = nil) { self.key = key }
    public func load() -> LinkKey? { lock.withLock { key } }
    public func save(_ key: LinkKey?) { lock.withLock { self.key = key } }
}
