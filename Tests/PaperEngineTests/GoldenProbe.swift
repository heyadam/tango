import CoreText
import Foundation

/// What tells the machine the golden recordings were made on from one whose fonts are not
/// the same: which font file each of a few fonts comes from (its PostScript name and
/// version) and how a text set in it measures. `GoldenFrameTests` keeps it in
/// `Tests/Fixtures/golden/frames/probe.txt`, `GoldenPictureTests` (which builds this same
/// file: `Tests/PaperEditorTests/GoldenProbe.swift` is a link to it) in
/// `Tests/Fixtures/golden/pictures/probe.txt`, with the GPU's name after it.
///
/// It is made with Core Text alone and must stay so: this file imports nothing of Tango's
/// (`GoldenFrameTests.theProbeIsCoreTextsNotTangos` holds it to that). Were it measured by
/// `TextMeasurer`, a change to how Tango measures text would change the probe too, and
/// both golden suites would take the machine for another and skip, just where they ought
/// to fail.
enum GoldenProbe {
    /// The text measured: capitals, the letters most fonts are told apart by, digits and a
    /// dash.
    static let sample = "Hamburgefonstiv 0123456789 — The quick brown fox"

    /// The fonts looked at, `family` being either a family asked for by name or, written
    /// `system`, `system mono`, `system rounded` or `system serif`, the system font in one
    /// of its designs (as SF Mono, SF Pro Rounded and New York are reached): the system
    /// font in three weights (and once broken into lines), its other designs, and two
    /// families by name. A weight is Core Text's (0 regular, 0.3 semibold, 0.4 bold).
    static let fonts: [(family: String, size: Double, weight: Double, width: Double?)] = [
        ("system", 17, 0, nil), ("system", 12, 0.3, nil), ("system", 34, 0.4, nil), ("system", 15, 0, 120),
        ("system mono", 13, 0, nil), ("system rounded", 20, 0.3, nil), ("system serif", 17, 0, nil),
        ("Helvetica Neue", 15, 0, nil), ("Menlo", 13, 0, nil),
    ]

    /// The system font's designs, as Core Text's trait names them.
    static let designs = [
        "system mono": "NSCTFontUIFontDesignMonospaced", "system rounded": "NSCTFontUIFontDesignRounded",
        "system serif": "NSCTFontUIFontDesignSerif",
    ]

    static func font(family: String, size: Double, weight: Double) -> CTFont {
        var traits: [String: Any] = [kCTFontWeightTrait as String: weight]
        let descriptor: CTFontDescriptor
        if family.hasPrefix("system") {
            if let design = designs[family] { traits["NSCTFontUIFontDesignTrait"] = design }
            let system = CTFontCreateUIFontForLanguage(.system, size, nil)!
            descriptor = CTFontDescriptorCreateCopyWithAttributes(
                CTFontCopyFontDescriptor(system), [kCTFontTraitsAttribute: traits] as CFDictionary
            )
        } else {
            descriptor = CTFontDescriptorCreateWithAttributes(
                [kCTFontFamilyNameAttribute: family, kCTFontTraitsAttribute: traits] as CFDictionary
            )
        }
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    /// The size Core Text suggests for the sample in a font, as exact as it comes.
    static func measure(_ font: CTFont, width: Double?) -> CGSize {
        let attributed = NSAttributedString(
            string: sample, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
        )
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let limit = CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil, limit, nil)
    }

    /// One line for each font: what was asked for, the font file it came from, and the
    /// sample's size in it.
    static func text() -> String {
        var lines: [String] = []
        for (family, size, weight, width) in fonts {
            let font = font(family: family, size: size, weight: weight)
            let name = CTFontCopyPostScriptName(font) as String
            let version = (CTFontCopyName(font, kCTFontVersionNameKey) as String?) ?? "?"
            let measured = measure(font, width: width)
            let asked = "\(family) \(size) \(weight)" + (width.map { " in \($0)" } ?? "")
            lines.append("font \(asked): \(name) (\(version)) \(Double(measured.width))x\(Double(measured.height))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The first line two probes differ on, both ways, for saying why a suite did not
    /// compare.
    static func firstDifference(recorded: String, here: String) -> String {
        let (a, b) = (recorded.split(separator: "\n").map(String.init), here.split(separator: "\n").map(String.init))
        for index in 0..<max(a.count, b.count) {
            let (was, now) = (index < a.count ? a[index] : "(nothing)", index < b.count ? b[index] : "(nothing)")
            if was != now { return "recorded \"\(was)\", here \"\(now)\"" }
        }
        return "they are the same"
    }
}
