#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel
import Synchronization

/// The typefaces text is set in, for layout to measure and the renderer to draw alike: a
/// text's `fontFamily` (empty for SF Pro), `fontWeight` and `italic` become one `CTFont` here.
///
/// What is shipped and what is fetched:
/// - The system's families (SF Pro and its Rounded, Serif and Mono designs, and the Apple
///   families every Mac and iPhone has, `systemFamilies`) are on every device and are never
///   copied: Apple's licence does not allow it, and nothing needs to.
/// - Google Fonts (open licences: OFL, Apache, UFL, all of which allow carrying a font with
///   a document) ship only as a list of families (`GoogleFonts`). A family's files are
///   fetched from Google when a document first uses it and kept in the document's assets
///   (`GoogleFonts.assetName`); `register(assets:)` makes them known to Core Text, and from
///   then on the family is set like any installed font, offline and on the phone.
public enum FontBook {
    /// The sizes text is set in: a far larger one asks Core Text for glyphs miles wide.
    public static let sizes: ClosedRange<Double> = 1...2000

    /// The system's typeface. An empty family is this one too.
    public static let systemFamily = "SF Pro"

    /// Apple families on every Mac and every iPhone, so a prototype set in one looks the same
    /// in the Viewer and on the phone. The first four are designs of the system font.
    public static let systemFamilies: [String] = [
        "SF Pro", "SF Pro Rounded", "New York", "SF Mono",
        "Helvetica Neue", "Helvetica", "Avenir Next", "Avenir", "Futura", "Gill Sans", "Optima", "Verdana",
        "Trebuchet MS", "Arial", "Arial Rounded MT Bold", "DIN Alternate", "DIN Condensed",
        "Georgia", "Charter", "Baskerville", "Didot", "Bodoni 72", "Hoefler Text", "Palatino", "Times New Roman",
        "Cochin", "Rockwell", "American Typewriter", "Copperplate",
        "Menlo", "Courier New",
        "Marker Felt", "Noteworthy", "Chalkboard SE", "Bradley Hand", "Snell Roundhand", "Savoye LET", "Zapfino", "Papyrus",
    ]

    /// The designs of the system font, by the family name they are offered under.
    static let designs: [String: String] = [
        "SF Pro Rounded": "NSCTFontUIFontDesignRounded",
        "New York": "NSCTFontUIFontDesignSerif",
        "SF Mono": "NSCTFontUIFontDesignMonospaced",
    ]

    /// Whether a family is the system font or one of its designs.
    public static func isSystemDesign(_ family: String) -> Bool {
        let family = family.trimmingCharacters(in: .whitespaces)
        return family.isEmpty || family == systemFamily || family == "System" || designs[family] != nil
    }

    /// Counts registrations. Layout reads it for every text it measures, so it is an atomic
    /// rather than behind the lock; it only changes inside `state`'s lock, with `faces`.
    static let generationCount = Atomic<Int>(0)

    /// Counts registrations, so anything that kept a face can tell it may be stale.
    public static var generation: Int {
        generationCount.load(ordering: .acquiring)
    }

    /// Says the fonts text is set in have changed, where Core Text is not what sets it (the
    /// web player, when a font file has loaded): what was measured before is measured again.
    public static func fontsChanged() {
        generationCount.add(1, ordering: .releasing)
    }
}

/// Every family on Google Fonts, shipped as a list (`Catalogs/google-fonts.json`). A
/// family's files are fetched when first used: `cssURL` says where, and the files are kept
/// in a document as `assetName`.
public enum GoogleFonts {
    public struct Family: Sendable, Hashable {
        public var name: String
        /// Sans Serif, Serif, Display, Handwriting or Monospace.
        public var category: String
        /// The styles it has, as Google names them: `400`, `700`, `400i`.
        public var styles: [String]
    }

    private static let catalog = Catalogs.json("google-fonts")

    /// Every family, the most used first.
    public static let families: [Family] = (Catalogs.rows(catalog["families"]) ?? []).compactMap { entry in
        guard entry.count >= 3 else { return nil }
        return Family(name: entry[0], category: entry[1], styles: entry[2].split(separator: " ").map(String.init))
    }
    private static let byName: [String: Family] = Dictionary(families.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })

    /// The family a name means, whatever its case.
    public static func family(_ name: String) -> Family? {
        byName[name.trimmingCharacters(in: .whitespaces).lowercased()]
    }

    /// A weight from 100 to 900 in hundreds, as CSS and Google name them.
    public static func weight(_ weight: Double) -> Int {
        guard weight.isFinite else { return 400 }
        return Int((min(max(weight, 100), 900) / 100).rounded()) * 100
    }

    /// The CSS weight a Core Text weight trait stands for, by the steps `TextMeasurer` uses.
    static func weight(forTrait trait: Double) -> Int {
        let steps: [(Double, Int)] = [(-0.8, 100), (-0.6, 200), (-0.4, 300), (0, 400), (0.23, 500), (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900)]
        return steps.min { abs($0.0 - trait) < abs($1.0 - trait) }!.1
    }

    /// The style of `family` a text with this weight and slant is set in: the one asked for
    /// if it has it, else the nearest of the right slant (as a browser falls back).
    public static func style(of family: Family, weight: Double, italic: Bool) -> String? {
        let target = Self.weight(weight)
        let slanted = family.styles.filter { $0.hasSuffix("i") == italic }
        let candidates = slanted.isEmpty ? family.styles : slanted
        return candidates.min { a, b in
            let wa = Int(a.trimmingCharacters(in: .letters)) ?? 400, wb = Int(b.trimmingCharacters(in: .letters)) ?? 400
            return abs(wa - target) != abs(wb - target) ? abs(wa - target) < abs(wb - target) : wa > wb
        }
    }

    /// What a document keeps a style of a family as: `web.font.Open_Sans.700i.ttf`.
    public static func assetName(family: Family, style: String) -> String {
        let name = family.name.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return "\(WebAssetNames.prefix)font.\(String(name)).\(style).ttf"
    }

    /// The family a font asset's name stands for, or nil when it names no Google family.
    public static func family(ofAsset name: String) -> Family? {
        guard isFontAsset(name) else { return nil }
        let middle = name.dropFirst(WebAssetNames.prefix.count + "font.".count).dropLast(".ttf".count)
        guard let dot = middle.lastIndex(of: ".") else { return nil }
        return byAssetName[String(middle[..<dot])]
    }
    private static let byAssetName: [String: Family] = Dictionary(
        families.map { (String($0.name.map { $0.isLetter || $0.isNumber ? $0 : "_" }), $0) }, uniquingKeysWith: { a, _ in a }
    )

    public static func isFontAsset(_ name: String) -> Bool {
        name.hasPrefix(WebAssetNames.prefix + "font.") && name.hasSuffix(".ttf")
    }

    /// The stylesheet that names the file of one style. Asked for without a browser's name,
    /// Google answers with TrueType, which Core Text reads on every device.
    public static func cssURL(family: Family, style: String) -> URL? {
        let italic = style.hasSuffix("i") ? 1 : 0
        let weight = style.trimmingCharacters(in: .letters)
        var components = URLComponents(string: "https://fonts.googleapis.com/css2")
        components?.queryItems = [URLQueryItem(name: "family", value: "\(family.name):ital,wght@\(italic),\(weight)")]
        return components?.url
    }

    /// The font file a stylesheet from `cssURL` names, on Google's own servers only.
    public static func fontURL(inCSS css: String) -> URL? {
        guard let start = css.range(of: "url(") else { return nil }
        let rest = css[start.upperBound...]
        guard let end = rest.firstIndex(of: ")") else { return nil }
        let address = rest[..<end].trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
        guard let url = URL(string: address), url.scheme == "https", url.host == "fonts.gstatic.com" else { return nil }
        return url
    }
}
