import Foundation
@testable import PaperModel
import Testing

/// What an extension's ids, hosts and paths may be. The checks were regular expressions
/// until the model had to build where there is no regular-expression engine (the web
/// player); they are spelled out by hand now and must refuse and take what the patterns did.
@Suite struct ExtensionNameTests {
    // The patterns as they were (fa3e841, `Sources/PaperModel/Extension.swift`).
    static let extensionIDPattern = #"^[a-z0-9]+([.-][a-z0-9]+)*\z"#
    static let itemIDPattern = #"^[A-Za-z][A-Za-z0-9_-]*\z"#
    static let portIDPattern = #"^[A-Za-z_][A-Za-z0-9_]*\z"#
    static let hostPattern = #"^(\*\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+\z"#
    static let pathPartPattern = #"^[A-Za-z0-9 ._@+-]+\z"#

    static func matches(_ text: String, _ pattern: String) -> Bool {
        let expression = try! NSRegularExpression(pattern: pattern)
        return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The old checks, whole, with their regular expressions.
    static func oldExtensionID(_ text: String) -> Bool { text.count <= 100 && matches(text, extensionIDPattern) }
    static func oldItemID(_ text: String) -> Bool { text.count <= 64 && matches(text, itemIDPattern) }
    static func oldPortID(_ text: String) -> Bool { text.count <= 64 && matches(text, portIDPattern) }
    static func oldPath(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 200, !text.hasPrefix("/") else { return false }
        return text.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && !part.hasPrefix(".") && matches(String(part), pathPartPattern)
        }
    }

    /// Strings the patterns refused, for every check.
    static let refusedEverywhere = [
        "", " ", "\n", "a\n", "a\r\n", "\na", "a\u{0}", "a\u{301}", "\u{301}", "é", "ａ", "a b\u{A0}", "٣", "a٣", "a３", "a１b",
        "日本", "a😀", "a\u{200B}", "a\u{FEFF}", "-", ".", "..", "*", "*.", ":", "a:b", "a/b\\c", "a\tb",
    ]

    @Test func refusesWhatThePatternsRefused() {
        for text in Self.refusedEverywhere {
            #expect(!ExtensionManifest.isExtensionID(text), "id \(text.debugDescription)")
            #expect(!ExtensionManifest.isItemID(text), "item \(text.debugDescription)")
            #expect(!ExtensionManifest.isPortID(text), "port \(text.debugDescription)")
            #expect(!ExtensionManifest.isHostPattern(text), "host \(text.debugDescription)")
        }
        let ids = ["..", "a..b", ".a", "a.", "-a", "a-", "a--b", "a.-b", "A", "Ab.c", "a_b", "com.Example", "a b",
                   "a٣b", "a３b", "e\u{301}", "a.b\n", String(repeating: "a", count: 101)]
        for id in ids { #expect(!ExtensionManifest.isExtensionID(id), "\(id.debugDescription)") }
        let items = ["1a", "_a", "-a", "a.b", "a b", "a\n", "a٣", "a３", "é", String(repeating: "a", count: 65)]
        for item in items { #expect(!ExtensionManifest.isItemID(item), "\(item.debugDescription)") }
        let ports = ["1a", "-a", "a-b", "a.b", "a\n", "a٣", "ａ", String(repeating: "a", count: 65)]
        for port in ports { #expect(!ExtensionManifest.isPortID(port), "\(port.debugDescription)") }
        let hosts = ["example", "*.com", "*.", "*.*.example.com", "a.*.com", "Example.com", "-a.com", "a-.com", "a..com",
                     ".a.com", "a.com.", "a.com:80", "a_b.com", "a.com\n", "é.com", "a٣.com", "a３.com", "xn--é.com",
                     "1.2.3.999", "127.0.0.2", "0.0.0.0", "169.254.169.254", "127.1", String(repeating: "a.", count: 127) + "aa"]
        for host in hosts { #expect(!ExtensionManifest.isHostPattern(host), "\(host.debugDescription)") }
        let paths = ["", "/a", "a//b", "a/", "./a", "../a", "a/../b", ".hidden", "a/.b", "a\\b", "a:b", "a\nb", "é.png", "a٣.png",
                     "a*.png", String(repeating: "a", count: 201)]
        for path in paths { #expect(!ExtensionManifest.isPath(path), "\(path.debugDescription)") }
    }

    @Test func takesWhatThePatternsTook() {
        for id in ["a", "0", "com.example.gauge", "my-extension", "a1.b2-c3", String(repeating: "a", count: 100)] {
            #expect(ExtensionManifest.isExtensionID(id), "\(id)")
        }
        for item in ["a", "Gauge", "my_patch-2", "A1", String(repeating: "a", count: 64)] {
            #expect(ExtensionManifest.isItemID(item), "\(item)")
        }
        for port in ["a", "_private", "Value2", "snake_case", String(repeating: "a", count: 64)] {
            #expect(ExtensionManifest.isPortID(port), "\(port)")
        }
        for host in ["example.com", "*.example.com", "api.example.co.uk", "a-b.c-d.io", "1a.com", "192.168.1.20",
                     "localhost", "127.0.0.1", "::1", "[::1]", "x.y"] {
            #expect(ExtensionManifest.isHostPattern(host), "\(host)")
        }
        for path in ["a", "icon.png", "scripts/main.js", "My Picture@2x+1.png", "a/b/c.d-e_f"] {
            #expect(ExtensionManifest.isPath(path), "\(path)")
        }
    }

    @Test func agreesWithThePatternsOnGeneratedText() {
        // Every byte class the patterns tell apart, and the characters a regular expression
        // might take for a letter or a digit that these refuse.
        let pieces: [String] = [
            "a", "z", "m", "A", "Z", "0", "9", "5", ".", ".", "-", "-", "_", "*", "*.", ":", " ", "@", "+", "/", "\\",
            "\n", "\r", "\t", "\u{0}", "\u{7F}", "é", "e\u{301}", "\u{301}", "٣", "３", "ａ", "Ａ", "\u{A0}", "日", "😀", "\u{200B}",
        ]
        var generator = SystemRandomNumberGenerator()
        var texts: [String] = []
        for _ in 0..<4000 {
            let count = Int.random(in: 0...10, using: &generator)
            texts.append((0..<count).map { _ in pieces.randomElement(using: &generator)! }.joined())
        }
        // And host-shaped and id-shaped ones, which are more often near the line.
        let lower = ["a", "b", "0", "1", "-", ".", "x"]
        for _ in 0..<4000 {
            let count = Int.random(in: 0...12, using: &generator)
            let body = (0..<count).map { _ in lower.randomElement(using: &generator)! }.joined()
            texts.append(Bool.random(using: &generator) ? "*." + body : body)
        }
        for text in texts {
            #expect(ExtensionManifest.isExtensionID(text) == Self.oldExtensionID(text), "id \(text.debugDescription)")
            #expect(ExtensionManifest.isItemID(text) == Self.oldItemID(text), "item \(text.debugDescription)")
            #expect(ExtensionManifest.isPortID(text) == Self.oldPortID(text), "port \(text.debugDescription)")
            #expect(ExtensionManifest.isLabelledHost(text) == Self.matches(text, Self.hostPattern), "host \(text.debugDescription)")
            #expect(ExtensionManifest.isPath(text) == Self.oldPath(text), "path \(text.debugDescription)")
        }
    }
}
