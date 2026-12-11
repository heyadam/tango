#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel
import Synchronization

/// The sets of icons a Symbol view can show. Its `symbol` names one: a plain name is an
/// SF Symbol (`heart.fill`), as it always was; any other set is named before a colon
/// (`lucide:heart`, `material-rounded:favorite.fill`).
///
/// What is shipped and what is fetched:
/// - SF Symbols are the system's, drawn by AppKit and UIKit on each device.
/// - Lucide (ISC) ships whole in `Catalogs/lucide.json`: every icon is drawn here, the same
///   on every device, with nothing to fetch.
/// - Material Symbols (Apache 2.0) ship only as a list of names: a glyph is fetched from
///   Google when a document first uses it and kept in the document's assets (`assetName`),
///   so it then draws offline, on the phone and on any other Mac.
public enum IconSet: String, CaseIterable, Sendable, Hashable {
    case sf
    case lucide
    case material
    case materialRounded = "material-rounded"
    case materialSharp = "material-sharp"

    public var displayName: String {
        switch self {
        case .sf: "SF Symbols"
        case .lucide: "Lucide"
        case .material: "Material Symbols"
        case .materialRounded: "Material Symbols Rounded"
        case .materialSharp: "Material Symbols Sharp"
        }
    }

    /// The set a name for the Icon patch's Set input means: its display name, its prefix,
    /// or a short form ("Material", "Rounded", "SF").
    public static func named(_ text: String) -> IconSet? {
        let key = text.lowercased().trimmingCharacters(in: .whitespaces)
        if let set = IconSet(rawValue: key) { return set }
        if let set = allCases.first(where: { $0.displayName.lowercased() == key }) { return set }
        switch key {
        case "sf symbol", "sf symbols", "system", "": return .sf
        case "material outlined", "material symbols outlined", "outlined": return .material
        case "rounded", "material rounded": return .materialRounded
        case "sharp", "material sharp": return .materialSharp
        default: return nil
        }
    }

    public var isMaterial: Bool { self == .material || self == .materialRounded || self == .materialSharp }
}

/// A `symbol` value taken apart: which set, which icon, and whether it is filled.
public struct IconName: Hashable, Sendable {
    public var set: IconSet
    public var name: String
    public var filled: Bool

    public init(set: IconSet, name: String, filled: Bool = false) {
        self.set = set
        self.name = name
        self.filled = filled
    }

    /// Reads a `symbol` value. A Material name ending `.fill` is the filled glyph, as an SF
    /// Symbol's is; an SF Symbol's `.fill` stays in its name, where the system reads it.
    public init?(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        guard let colon = value.firstIndex(of: ":") else {
            self.init(set: .sf, name: value, filled: value.hasSuffix(".fill"))
            return
        }
        guard let set = IconSet(rawValue: value[..<colon].lowercased()), set != .sf else { return nil }
        var name = value[value.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        var filled = false
        if name.hasSuffix(".fill") {
            filled = true
            name.removeLast(5)
        }
        guard !name.isEmpty else { return nil }
        self.init(set: set, name: name, filled: filled && set.isMaterial)
    }

    /// The `symbol` value: what a Symbol view stores and the Icon patch gives.
    public var value: String {
        switch set {
        case .sf:
            if filled, !name.hasSuffix(".fill") { return name + ".fill" }
            return name
        case .lucide: return "lucide:" + name
        default: return set.rawValue + ":" + name + (filled ? ".fill" : "")
        }
    }

    /// Whether the set this names knows it. SF Symbols are the system's to know.
    public var isKnown: Bool {
        switch set {
        case .sf: true
        case .lucide: LucideIcons.shapes[name] != nil
        default: MaterialSymbols.known.contains(name)
        }
    }
}

/// An icon as SVG path data, for drawing it with anything that reads SVG paths (a browser's
/// canvas, an SVG element) rather than CoreGraphics: the box it is drawn in, the lines to
/// stroke `lineWidth` wide with round ends and joins, and the shapes to fill whole. Every
/// string is the `d` of an SVG path in the box's units, y down.
public struct GlyphPaths: Hashable, Sendable {
    /// The box the shapes are drawn in, as an SVG `viewBox`: Lucide's `0 0 24 24`,
    /// Material's `0 -960 960 960`.
    public var minX: Double
    public var minY: Double
    public var width: Double
    public var height: Double
    public var stroked: [String]
    public var lineWidth: Double
    public var filled: [String]

    public init(minX: Double, minY: Double, width: Double, height: Double, stroked: [String] = [], lineWidth: Double = 0, filled: [String] = []) {
        self.minX = minX
        self.minY = minY
        self.width = width
        self.height = height
        self.stroked = stroked
        self.lineWidth = lineWidth
        self.filled = filled
    }

    /// The box as an SVG `viewBox` attribute's value.
    public var viewBox: String {
        [minX, minY, width, height].map(GlyphPaths.number).joined(separator: " ")
    }

    /// A number as path data writes it: whole numbers without a decimal point.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }
}

/// The catalogs in `Catalogs/`, read once when first asked for. A host that has no bundle
/// to read them from (a browser) hands them over with `provide` before anything asks for
/// icons or fonts; what is provided is read before the bundle is.
public enum Catalogs {
    /// The catalogs the engine reads: `lucide`, `material-symbols` and `google-fonts`, each
    /// `Catalogs/<name>.json`.
    public static let names = ["lucide", "material-symbols", "google-fonts"]

    private static let provided = Mutex<[String: Data]>([:])

    /// Gives the engine the JSON of the catalog `name` (one of `names`). It takes effect
    /// for what has not yet read that catalog: call it before the first use of icons or fonts.
    public static func provide(_ name: String, data: Data) {
        provided.withLock { $0[name] = data }
    }

    /// The JSON of the catalog `name` as the engine reads it: what was provided, else what
    /// ships. For a host that hands the catalogs on (a shared page, `ShareBundle`).
    public static func data(_ name: String) -> Data? {
        if let data = provided.withLock({ $0[name] }) { return data }
        #if os(WASI)
        return nil
        #else
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Catalogs") else { return nil }
        return try? Data(contentsOf: url)
        #endif
    }

    static func json(_ name: String) -> JSONValue {
        if let data = provided.withLock({ $0[name] }) { return object(data) }
        #if os(WASI)
        // No resource bundle here, and SwiftPM's `Bundle.module` stops the program when its
        // bundle is missing: without a provided catalog there is none.
        return .object([:])
        #else
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Catalogs"),
              let data = try? Data(contentsOf: url)
        else { return .object([:]) }
        return object(data)
        #endif
    }

    private static func object(_ data: Data) -> JSONValue {
        guard let read = JSONValue.parse(data), read.object != nil else { return .object([:]) }
        return read
    }

    /// A list of lists of text, or nil if it is anything else.
    static func rows(_ value: JSONValue?) -> [[String]]? {
        guard let items = value?.array else { return nil }
        var rows: [[String]] = []
        rows.reserveCapacity(items.count)
        for item in items {
            guard let row = item.strings else { return nil }
            rows.append(row)
        }
        return rows
    }
}

/// Every Lucide icon, shipped with the app (`scripts/update-catalogs.py`).
public enum LucideIcons {
    private static let catalog = Catalogs.json("lucide")

    /// Each icon's shapes, as the catalog writes them.
    static let shapes: [String: [String]] = {
        guard let icons = catalog["icons"]?.object else { return [:] }
        var shapes: [String: [String]] = [:]
        shapes.reserveCapacity(icons.count)
        for (name, value) in icons {
            guard let list = value.strings else { return [:] }
            shapes[name] = list
        }
        return shapes
    }()
    /// Words each icon is also found by.
    public static let tags: [String: String] = catalog["tags"]?.stringFields ?? [:]
    /// Every icon's name, in order.
    public static let names: [String] = shapes.keys.sorted()
    /// The version of `lucide-static` the catalog was made from.
    public static var version: String { catalog["version"]?.string ?? "" }
    /// The side of the square box every Lucide icon is drawn in.
    public static let boxSize: Double = 24

    /// Lucide draws its lines 2 wide in a 24-point box at a regular weight. A Symbol view's
    /// weight thickens or thins them: 100 is half a point, 900 four and a half.
    public static func lineWidth(forWeight weight: Double) -> Double {
        guard weight.isFinite else { return 2 }
        return min(max(weight / 200, 0.5), 4.5)
    }

    /// The icon `name` as SVG path data at a weight, or nil when Lucide has no such icon:
    /// the same lines and fills `glyph` draws, for a renderer without CoreGraphics.
    public static func pathData(_ name: String, weight: Double = 400) -> GlyphPaths? {
        guard let shapes = shapes[name] else { return nil }
        var stroked: [String] = [], filled: [String] = []
        let f = GlyphPaths.number
        func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> String? {
            guard rx > 0, ry > 0, [cx, cy, rx, ry].allSatisfy(\.isFinite) else { return nil }
            let arc = "A\(f(rx)) \(f(ry)) 0 1 0 "
            return "M\(f(cx - rx)) \(f(cy))" + arc + "\(f(cx + rx)) \(f(cy))" + arc + "\(f(cx - rx)) \(f(cy))Z"
        }
        for shape in shapes {
            guard let kind = shape.first else { continue }
            let rest = shape.dropFirst(2)
            let n = SVGPath.numbers(rest)
            switch kind {
            case "p":
                stroked.append(String(rest))
            case "c", "C":
                guard n.count >= 3, let circle = ellipse(n[0], n[1], n[2], n[2]) else { continue }
                stroked.append(circle)
                if kind == "C" { filled.append(circle) }
            case "r":
                guard n.count >= 4 else { continue }
                let x = n[0], y = n[1], w = n[2], h = n[3]
                let rx = min(max(n.count > 4 ? n[4] : 0, 0), w / 2)
                let ry = min(max(n.count > 5 ? n[5] : rx, 0), h / 2)
                if rx > 0, ry > 0 {
                    let arc = "A\(f(rx)) \(f(ry)) 0 0 1 "
                    stroked.append(
                        "M\(f(x + rx)) \(f(y))H\(f(x + w - rx))" + arc + "\(f(x + w)) \(f(y + ry))"
                            + "V\(f(y + h - ry))" + arc + "\(f(x + w - rx)) \(f(y + h))"
                            + "H\(f(x + rx))" + arc + "\(f(x)) \(f(y + h - ry))"
                            + "V\(f(y + ry))" + arc + "\(f(x + rx)) \(f(y))Z"
                    )
                } else {
                    stroked.append("M\(f(x)) \(f(y))H\(f(x + w))V\(f(y + h))H\(f(x))Z")
                }
            case "l":
                guard n.count >= 4 else { continue }
                stroked.append("M\(f(n[0])) \(f(n[1]))L\(f(n[2])) \(f(n[3]))")
            case "e":
                guard n.count >= 4, let oval = ellipse(n[0], n[1], n[2], n[3]) else { continue }
                stroked.append(oval)
            case "o", "g":
                guard n.count >= 4 else { continue }
                var d = "M\(f(n[0])) \(f(n[1]))"
                for index in stride(from: 2, to: n.count - 1, by: 2) {
                    d += "L\(f(n[index])) \(f(n[index + 1]))"
                }
                if kind == "g" { d += "Z" }
                stroked.append(d)
            default: continue
            }
        }
        return GlyphPaths(
            minX: 0, minY: 0, width: boxSize, height: boxSize,
            stroked: stroked, lineWidth: lineWidth(forWeight: weight), filled: filled
        )
    }
}

/// Google's Material Symbols. The list of names ships with the app; each glyph is fetched
/// from Google's servers when first used (`url`) and kept in the document (`assetName`).
public enum MaterialSymbols {
    private static let catalog = Catalogs.json("material-symbols")

    /// Every icon: its name, its categories and a few words it is also found by, most used first.
    public static let icons: [(name: String, categories: String, tags: String)] =
        (Catalogs.rows(catalog["icons"]) ?? []).compactMap { $0.count >= 3 ? ($0[0], $0[1], $0[2]) : nil }
    public static let known: Set<String> = Set(icons.map(\.name))

    /// The weights a glyph is drawn at: Material's from 100 to 700.
    public static func weight(_ weight: Double) -> Int {
        guard weight.isFinite else { return 400 }
        return Int((min(max(weight, 100), 700) / 100).rounded()) * 100
    }

    /// How Google names a glyph's style: `default`, `fill1`, `wght700`, `wght700fill1`.
    public static func variant(filled: Bool, weight: Double) -> String {
        let weight = Self.weight(weight)
        let parts = (weight == 400 ? "" : "wght\(weight)") + (filled ? "fill1" : "")
        return parts.isEmpty ? "default" : parts
    }

    /// A name Google could have: lowercase letters, digits and underscores.
    public static func isWellFormed(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.utf8.allSatisfy {
            ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x5F
        }
    }

    /// The asset a glyph is kept as in a document:
    /// `web.material-rounded.favorite.wght700fill1.svg`. Nil for a name Material does not have.
    public static func assetName(_ icon: IconName, weight: Double) -> String? {
        guard icon.set.isMaterial, isWellFormed(icon.name) else { return nil }
        return "\(WebAssetNames.prefix)\(icon.set.rawValue).\(icon.name).\(variant(filled: icon.filled, weight: weight)).svg"
    }

    /// Where Google serves a glyph, as SVG.
    public static func url(_ icon: IconName, weight: Double) -> URL? {
        guard icon.set.isMaterial, isWellFormed(icon.name) else { return nil }
        let family = switch icon.set {
        case .materialRounded: "materialsymbolsrounded"
        case .materialSharp: "materialsymbolssharp"
        default: "materialsymbolsoutlined"
        }
        return URL(string: "https://fonts.gstatic.com/s/i/short-term/release/\(family)/\(icon.name)/\(variant(filled: icon.filled, weight: weight))/24px.svg")
    }

    /// A glyph read from the SVG Google serves, as path data: the `viewBox` and every
    /// path's `d`, all filled. Nil when it is not such an SVG or has no path.
    public static func pathData(svg data: Data) -> GlyphPaths? {
        guard data.count < 200_000, let text = String(data: data, encoding: .utf8), text.contains("<svg") else { return nil }
        var box = (x: 0.0, y: -960.0, width: 960.0, height: 960.0)
        if let viewBox = attribute("viewBox", in: Substring(text)) {
            let n = SVGPath.numbers(Substring(viewBox))
            if n.count == 4, n[2] > 0, n[3] > 0 { box = (n[0], n[1], n[2], n[3]) }
        }
        var paths: [String] = []
        var rest = Substring(text)
        while let range = rest.range(of: "<path") {
            rest = rest[range.upperBound...]
            guard let end = rest.firstIndex(of: ">") else { break }
            if let d = attribute("d", in: rest[..<end]) { paths.append(d) }
            rest = rest[end...]
        }
        guard !paths.isEmpty else { return nil }
        return GlyphPaths(minX: box.x, minY: box.y, width: box.width, height: box.height, filled: paths)
    }

    private static func attribute(_ name: String, in text: Substring) -> String? {
        guard let range = text.range(of: " \(name)=\"") ?? text.range(of: "\n\(name)=\"") else { return nil }
        let after = text[range.upperBound...]
        guard let close = after.firstIndex(of: "\"") else { return nil }
        return String(after[..<close])
    }
}

/// What a document keeps of what was fetched from the web: assets whose names start with
/// `web.`, which the editor adds and removes as the document uses them.
public enum WebAssetNames {
    public static let prefix = "web."

    public static func isWebAsset(_ name: String) -> Bool { name.hasPrefix(prefix) }
}
