import Foundation
import Testing
@testable import PaperEngine
#if canImport(AppKit)
import AppKit
#endif

/// The web preview draws a Lucide icon where a prototype names an SF Symbol: every symbol
/// the gallery ships has one, and every one it gives is in the catalog.
@Suite struct SymbolSubstitutionTests {
    /// The repository, from this file's place in it.
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Lucide's icon names, read from the source tree rather than the bundle.
    private static func lucideNames() throws -> Set<String> {
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/PaperEngine/Catalogs/lucide.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let icons = try #require(object["icons"] as? [String: Any])
        return Set(icons.keys)
    }

    @Test func everyTargetIsInTheLucideCatalog() throws {
        let names = try Self.lucideNames()
        #expect(names.count > 1000)
        let missing = Set(SymbolSubstitution.table.values).subtracting(names).sorted()
        #expect(missing.isEmpty, "Not in lucide.json: \(missing)")
    }

    @Test func variantsComeOffTheEndOneAtATime() {
        #expect(SymbolSubstitution.substitute(forSF: "heart") == .init(name: "heart", filled: false))
        #expect(SymbolSubstitution.substitute(forSF: "heart.fill") == .init(name: "heart", filled: true))
        // No entry for these: the circle and the fill come off, the fill is remembered.
        #expect(SymbolSubstitution.substitute(forSF: "heart.circle.fill") == .init(name: "heart", filled: true))
        #expect(SymbolSubstitution.substitute(forSF: "star.square.fill") == .init(name: "star", filled: true))
        #expect(SymbolSubstitution.substitute(forSF: "trash.square") == .init(name: "trash", filled: false))
        // An entry of its own wins over the rule.
        #expect(SymbolSubstitution.substitute(forSF: "xmark.circle.fill") == .init(name: "circle-x", filled: true))
        #expect(SymbolSubstitution.substitute(forSF: "checkmark.circle") == .init(name: "circle-check", filled: false))
        // `.fill` in the middle still means filled.
        #expect(SymbolSubstitution.substitute(forSF: "cloud.sun.fill") == .init(name: "cloud-sun", filled: true))
        #expect(SymbolSubstitution.lucide(forSF: " house.fill ") == "house")
        // Nothing to strip down to.
        #expect(SymbolSubstitution.lucide(forSF: "not.a.symbol") == nil)
        #expect(SymbolSubstitution.lucide(forSF: ".fill") == nil)
        #expect(SymbolSubstitution.lucide(forSF: "") == nil)
        // Status bar glyphs with no exact match get the nearest.
        #expect(SymbolSubstitution.lucide(forSF: "cellularbars") == "signal")
        #expect(SymbolSubstitution.lucide(forSF: "battery.100percent") == "battery-full")
        #expect(SymbolSubstitution.lucide(forSF: "wifi") == "wifi")
    }

    #if canImport(AppKit)
    /// Every SF Symbol the gallery's examples and the iOS shelf name: each string in an
    /// example's document and each string literal in the shelf's code (split at commas, as
    /// a Tab Bar's list of symbols is), kept when macOS knows it as a symbol.
    private static func symbolsTheGalleryUses() throws -> Set<String> {
        var candidates = Set<String>()
        func add(_ text: String) {
            for part in text.split(separator: ",") {
                let name = part.trimmingCharacters(in: .whitespaces)
                if name.range(of: #"^[a-z0-9]+(\.[a-z0-9]+)*$"#, options: .regularExpression) != nil { candidates.insert(name) }
            }
        }
        func walk(_ value: Any) {
            if let text = value as? String { add(text) }
            else if let array = value as? [Any] { array.forEach(walk) }
            else if let object = value as? [String: Any] { object.values.forEach(walk) }
        }
        let files = FileManager.default
        let examples = root.appendingPathComponent("Sources/PaperGallery/Examples")
        for name in try files.contentsOfDirectory(atPath: examples.path) where name.hasSuffix(".tango") {
            let data = try Data(contentsOf: examples.appendingPathComponent(name).appendingPathComponent("document.json"))
            walk(try JSONSerialization.jsonObject(with: data))
        }
        let library = root.appendingPathComponent("Sources/PaperGallery/Library")
        let literal = try NSRegularExpression(pattern: #""([^"\\]*)""#)
        for name in try files.contentsOfDirectory(atPath: library.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: library.appendingPathComponent(name), encoding: .utf8)
            for match in literal.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { add(String(text[range])) }
            }
        }
        return candidates.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
    }

    @Test func everySymbolTheGalleryUsesHasAStandIn() throws {
        let used = try Self.symbolsTheGalleryUses()
        // The shelf's own: if these are not found, the search is broken, not the table.
        #expect(used.isSuperset(of: ["chevron.left", "house.fill", "cellularbars", "battery.100percent", "xmark.circle.fill"]))
        let missing = used.filter { SymbolSubstitution.substitute(forSF: $0) == nil }.sorted()
        #expect(missing.isEmpty, "No Lucide stand-in for: \(missing)")
    }

    /// The table's keys are SF Symbols: a misspelt one would never be looked up.
    @Test func everyKeyIsAnSFSymbol() {
        let unknown = SymbolSubstitution.table.keys.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }.sorted()
        #expect(unknown.isEmpty, "Not SF Symbols: \(unknown)")
    }
    #endif
}
