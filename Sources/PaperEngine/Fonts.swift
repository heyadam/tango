import CoreGraphics
import CoreText
import CryptoKit
import Foundation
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

    private struct FaceEntry: @unchecked Sendable {
        let descriptor: CTFontDescriptor?
    }

    private struct State: Sendable {
        /// The faces found for a family, weight and slant; let go when fonts are registered.
        var faces: [String: FaceEntry] = [:]
        /// Fonts registered from assets and downloads, by their asset name and content hash.
        var registered: [String: String] = [:]
        /// The families the registered fonts belong to.
        var registeredFamilies: Set<String> = []
        /// The faces of each registered file, by family: a face is picked from these as
        /// well as from what Core Text matches by name, which can miss a font registered a
        /// moment before (it did, now and then, on CI).
        var ownFaces: [String: [FaceEntry]] = [:]
    }

    private static let state = Mutex(State())
    /// Serializes temporary file writes and Core Text font registration across threads.
    private static let registrationLock = Mutex(())

    /// Counts registrations. Layout reads it for every text it measures, so it is an atomic
    /// rather than behind the lock; it only changes inside `state`'s lock, with `faces`.
    private static let generationCount = Atomic<Int>(0)

    /// Counts registrations, so anything that kept a face can tell it may be stale.
    public static var generation: Int {
        generationCount.load(ordering: .acquiring)
    }

    /// The font text is set in. A family that is not here yet (a Google family whose files
    /// have not arrived) is set in the system font at the same weight until they do.
    public static func font(family: String, size: Double, weight: Double, italic: Bool = false) -> CTFont {
        let size = size.isFinite ? size.clampedFinite(sizes) : 17
        // Every text asks for its font on every frame it is drawn, and making one is dear:
        // the one made for the same question is given again, until fonts are registered.
        let asked = FontAsked(family: family, size: size.bitPattern, weight: weight.bitPattern, italic: italic)
        let fonts = generation
        if let known = made.withLock({ $0.generation == fonts ? $0.fonts[asked] : nil }) { return known.font }
        let family = family.trimmingCharacters(in: .whitespaces)
        let font: CTFont
        if isSystemDesign(family) {
            font = system(size: size, weight: weight, italic: italic, design: designs[family])
        } else if let face = face(family: family, weight: weight, italic: italic) {
            font = CTFontCreateWithFontDescriptor(face, size, nil)
        } else {
            // Not kept under the family's name: its files may arrive, or Core Text may find
            // it a moment later (`face`), with no registration in between to say so.
            return self.font(family: "", size: size, weight: weight, italic: italic)
        }
        made.withLock { made in
            // A registration since the question was asked: the answer may be the old one.
            guard made.generation <= fonts else { return }
            if made.generation < fonts || made.fonts.count >= mostFonts { made.fonts.removeAll(keepingCapacity: true) }
            made.generation = fonts
            made.fonts[asked] = MadeFont(font: font)
        }
        return font
    }

    /// What a font was asked for by: the family as it was written, and the size and weight bit for bit.
    private struct FontAsked: Hashable {
        var family: String
        var size: UInt64
        var weight: UInt64
        var italic: Bool
    }

    private struct MadeFont: @unchecked Sendable {
        let font: CTFont
    }

    private struct Made: Sendable {
        /// The registrations there had been when these were made.
        var generation = 0
        var fonts: [FontAsked: MadeFont] = [:]
    }

    private static let made = Mutex(Made())
    /// The most fonts kept; past it they are all let go, since a size that changes every
    /// frame (text that grows) would otherwise fill it for ever.
    static let mostFonts = 512
    /// How many fonts are kept now; for tests.
    static var madeFontCount: Int { made.withLock(\.fonts.count) }

    /// Whether `family` can be set as itself on this device now: the system's, an installed
    /// family, or a fetched one that has been registered.
    public static func isAvailable(_ family: String) -> Bool {
        let family = family.trimmingCharacters(in: .whitespaces)
        if isSystemDesign(family) { return true }
        let fetched = state.withLock { $0.registeredFamilies.contains(family) }
        return fetched || face(family: family, weight: 400, italic: false) != nil
    }

    static func system(size: Double, weight: Double, italic: Bool, design: String?) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        var traits: [String: Any] = [:]
        let weightTrait = TextMeasurer.weightTrait(weight)
        if weightTrait != 0 { traits[kCTFontWeightTrait as String] = weightTrait }
        if let design { traits["NSCTFontUIFontDesignTrait"] = design }
        if italic { traits[kCTFontSymbolicTrait as String] = CTFontSymbolicTraits.traitItalic.rawValue }
        guard !traits.isEmpty else { return base }
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base), [kCTFontTraitsAttribute: traits] as CFDictionary
        )
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    /// The face of `family` nearest the weight and slant asked for, or nil when this device
    /// has no such family.
    static func face(family: String, weight: Double, italic: Bool) -> CTFontDescriptor? {
        let target = GoogleFonts.weight(weight)
        let key = "\(family)|\(target)|\(italic)"
        let (cached, gen): (FaceEntry?, Int) = state.withLock { state in
            (state.faces[key], generationCount.load(ordering: .relaxed))
        }
        if let known = cached { return known.descriptor }
        let found = findFace(family: family, weight: target, italic: italic)
        let entry = FaceEntry(descriptor: found)
        state.withLock { state in
            guard generationCount.load(ordering: .relaxed) == gen else { return }
            // Nothing found for a family registered here is not kept: Core Text may not have
            // matched it yet when it was asked (it was being registered), and kept, that
            // answer would set it in the system font for good. A family never registered
            // keeps its answer, so layout does not search for it every frame.
            if found == nil, state.registeredFamilies.contains(family) { return }
            if state.faces.count > 2000 { state.faces.removeAll() }
            state.faces[key] = entry
        }
        return found
    }

    private static func findFace(family: String, weight: Int, italic: Bool) -> CTFontDescriptor? {
        let asked = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let mandatory: Set<String> = [kCTFontFamilyNameAttribute as String]
        let matched = CTFontDescriptorCreateMatchingFontDescriptors(asked, mandatory as CFSet) as? [CTFontDescriptor] ?? []
        let own = state.withLock { $0.ownFaces[family] ?? [] }.compactMap(\.descriptor)
        let matches = matched + own
        guard !matches.isEmpty else { return nil }
        func score(_ face: CTFontDescriptor) -> Double {
            let traits = CTFontDescriptorCopyAttribute(face, kCTFontTraitsAttribute) as? [String: Any] ?? [:]
            let symbolic = (traits[kCTFontSymbolicTrait as String] as? UInt32) ?? 0
            let slanted = symbolic & CTFontSymbolicTraits.traitItalic.rawValue != 0
            let faceWeight = GoogleFonts.weight(forTrait: (traits[kCTFontWeightTrait as String] as? Double) ?? 0)
            // Slant matters more than weight, as a browser picks; then the nearest weight,
            // a heavier one winning a tie above 400 and a lighter one below.
            var penalty = slanted == italic ? 0.0 : 10_000
            penalty += Double(abs(faceWeight - weight))
            if faceWeight != weight { penalty += (faceWeight > weight) == (weight >= 400) ? 0 : 0.5 }
            // A condensed or expanded cut of the family loses to its regular width.
            let width = (traits[kCTFontWidthTrait as String] as? Double) ?? 0
            penalty += abs(width) * 1000
            return penalty
        }
        return matches.min { score($0) < score($1) }
    }

    /// Makes the fonts among a document's assets known to Core Text, once each. Call it
    /// whenever the assets may have changed, before laying out or drawing.
    public static func register(assets: [String: Data]) {
        for (name, data) in assets where GoogleFonts.isFontAsset(name) {
            register(data, named: name)
        }
    }

    /// Makes one font file known to Core Text. Registering it again does nothing; a font
    /// already known by its PostScript name (another copy, a newer version) keeps the first.
    ///
    /// A document's files are not trusted: a font is registered only when its asset names a
    /// Google family and the font is that family, so no document can put its own face in
    /// place of Georgia, or of SF Pro, for every document open in the app.
    @discardableResult
    public static func register(_ data: Data, named name: String) -> Bool {
        guard data.count < 30_000_000, let expected = GoogleFonts.family(ofAsset: name) else { return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if state.withLock({ $0.registered[name] == hash }) { return true }
        guard let provider = CGDataProvider(data: data as CFData), let font = CGFont(provider) else { return false }
        let family = (CTFontCreateWithGraphicsFont(font, 12, nil, nil)).familyName
        guard family == expected.name, !systemFamilies.contains(family) else { return false }
        // Serialize temp file writes and Core Text registration so concurrent callers don't race.
        return registrationLock.withLock { _ in
            if state.withLock({ $0.registered[name] == hash }) { return true }
            // False when a font of that PostScript name is already known: the first is kept.
            guard let (fresh, file) = registerFile(data, named: name, hash: hash).map({ ($0.fresh, $0.file) }) else { return false }
            let faces = (CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] ?? [])
                .map { FaceEntry(descriptor: $0) }
            state.withLock { state in
                state.registered[name] = hash
                state.registeredFamilies.insert(family)
                state.ownFaces[family, default: []] += faces
                if fresh {
                    state.faces.removeAll()
                    generationCount.add(1, ordering: .releasing)
                }
            }
            return true
        }
    }
}

extension FontBook {
    /// Registers a font for this process from a file of its own, deduplicated by content
    /// hash, in the temporary folder: Core Text registers files, and the call that took
    /// bytes is deprecated. `fresh` when it is new, not when a font of its PostScript name
    /// was already known, with the file it is in; nil when it could not be written or read.
    static func registerFile(_ data: Data, named name: String, hash: String) -> (fresh: Bool, file: URL)? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TangoFonts", isDirectory: true)
        let safe = String(name.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" ? $0 : "_" })
        let file = folder.appendingPathComponent("\(hash.prefix(16))-\(safe)")
        var wrote = false
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? Data(contentsOf: file)) != data {
                try data.write(to: file, options: .atomic)
                wrote = true
            }
        } catch {
            return nil
        }
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) { return (true, file) }
        let code = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? 0
        if code == CTFontManagerError.alreadyRegistered.rawValue || code == CTFontManagerError.duplicatedName.rawValue {
            return (false, file)
        }
        if wrote { try? FileManager.default.removeItem(at: file) }
        return nil
    }
}

extension CTFont {
    var familyName: String { CTFontCopyFamilyName(self) as String }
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

    nonisolated(unsafe) private static let catalog = Catalogs.json("google-fonts")

    /// Every family, the most used first.
    public static let families: [Family] = (catalog["families"] as? [[String]] ?? []).compactMap { entry in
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
