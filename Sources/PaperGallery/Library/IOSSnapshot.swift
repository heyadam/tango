import CryptoKit
import Foundation
import PaperModel

/// Only for the app's bundled resource. User libraries still use DocumentPackage(libraryAt:).
package struct IOSSnapshot: Codable {
    package let commit: String
    let sha256: String

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func unpack(_ data: Data) throws -> DocumentPackage {
        guard Self.digest(data) == sha256 else {
            throw DesignSystem.Problem.invalid("The iOS snapshot checksum does not match its manifest.")
        }
        let archive = try (data as NSData).decompressed(using: .zlib) as Data
        let package = try DocumentPackage(archive: archive, mostBytes: DesignSystem.maximumBytes)
        guard package.document.designSystem?.name == "iOS" else {
            throw DesignSystem.Problem.invalid("Expected the iOS design system.")
        }
        try package.document.validateLibrary()
        return package
    }

    static let bundled: (manifest: IOSSnapshot, library: DocumentPackage) = {
        do {
            let root = Bundle.module.resourceURL!.appending(path: "DesignSystems")
            let manifest = try JSONDecoder().decode(Self.self, from: Data(contentsOf: root.appending(path: "iOS.json")))
            return (manifest, try manifest.unpack(Data(contentsOf: root.appending(path: "iOS.snapshot"))))
        } catch {
            preconditionFailure("Could not load the bundled iOS library: \(error)")
        }
    }()

    package static func write(_ library: DocumentPackage, commit: String, to folder: URL) throws {
        let bytes = try (library.archived() as NSData).compressed(using: .zlib) as Data
        let manifest = Self(commit: commit, sha256: digest(bytes))
        let copy = try manifest.unpack(bytes)
        guard copy.document == library.document, copy.assets == library.assets else {
            throw DesignSystem.Problem.invalid("The snapshot changed the library during encoding.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let metadata = try encoder.encode(manifest) + Data([10])
        try bytes.write(to: folder.appending(path: "iOS.snapshot"), options: .atomic)
        try metadata.write(to: folder.appending(path: "iOS.json"), options: .atomic)
    }
}
