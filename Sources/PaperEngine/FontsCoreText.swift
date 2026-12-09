#if canImport(CoreText)
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import Synchronization

/// `FontBook` on Apple's platforms: a text's family, weight and slant as one `CTFont`, and
/// the fonts among a document's assets made known to Core Text. Where there is no Core Text
/// (the web player) the host sets type itself and answers `TextMeasurer` through `TextMeasuring`.
extension FontBook {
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

    /// The font text is set in. A family that is not here yet (a Google family whose files
    /// have not arrived) is set in the system font at the same weight until they do.
    public static func font(family: String, size: Double, weight: Double, italic: Bool = false) -> CTFont {
        let size = size.isFinite ? size.clampedFinite(sizes) : 17
        let family = family.trimmingCharacters(in: .whitespaces)
        if isSystemDesign(family) { return system(size: size, weight: weight, italic: italic, design: designs[family]) }
        if let face = face(family: family, weight: weight, italic: italic) {
            return CTFontCreateWithFontDescriptor(face, size, nil)
        }
        return system(size: size, weight: weight, italic: italic, design: nil)
    }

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
#endif
