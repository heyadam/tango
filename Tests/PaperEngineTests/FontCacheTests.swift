import CoreFoundation
import CoreText
import Foundation
import Testing
@testable import PaperEngine

/// `FontBook.font` keeps the fonts it made: every text asks for its font on every frame.
@Suite struct FontCacheTests {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// A font as it was made before any was kept.
    static func made(family: String, size: Double, weight: Double, italic: Bool) -> CTFont {
        let family = family.trimmingCharacters(in: .whitespaces)
        if FontBook.isSystemDesign(family) {
            return FontBook.system(size: size, weight: weight, italic: italic, design: FontBook.designs[family])
        }
        if let face = FontBook.face(family: family, weight: weight, italic: italic) {
            return CTFontCreateWithFontDescriptor(face, size, nil)
        }
        return FontBook.system(size: size, weight: weight, italic: italic, design: nil)
    }

    @Test func aKeptFontIsTheFontThatWouldBeMade() {
        let families = ["", "SF Pro", " SF Pro Rounded ", "New York", "SF Mono", "Georgia", "Helvetica Neue", "No Such Family At All"]
        for family in families {
            for weight in [100.0, 400, 450, 700, 900, .nan] {
                for italic in [false, true] {
                    for size in [1.0, 12, 17, 17.5, 64] {
                        let first = FontBook.font(family: family, size: size, weight: weight, italic: italic)
                        let again = FontBook.font(family: family, size: size, weight: weight, italic: italic)
                        let fresh = Self.made(family: family, size: size, weight: weight, italic: italic)
                        #expect(CFEqual(first, fresh), "\(family) \(weight) \(italic) \(size)")
                        #expect(CFEqual(again, fresh), "\(family) \(weight) \(italic) \(size)")
                        #expect(CTFontGetSize(again) == CGFloat(size))
                        #expect(CTFontCopyPostScriptName(again) == CTFontCopyPostScriptName(fresh))
                    }
                }
            }
        }
        // A size that is no size is the size it always was.
        #expect(CTFontGetSize(FontBook.font(family: "", size: .nan, weight: 400)) == 17)
        #expect(CTFontGetSize(FontBook.font(family: "", size: 1e9, weight: 400)) == CGFloat(FontBook.sizes.upperBound))
    }

    @Test func textThatGrowsEveryFrameDoesNotFillTheCache() {
        for step in 0..<(FontBook.mostFonts * 3) {
            _ = FontBook.font(family: "", size: 10 + Double(step) * 0.01, weight: 400)
            #expect(FontBook.madeFontCount <= FontBook.mostFonts)
        }
    }

    /// A family set in the system font while its file is on its way is set in its own
    /// once the file is registered, though it was asked for (and answered) before.
    @Test func aFamilyRegisteredLaterReplacesTheSystemFontItWasSetIn() throws {
        let family = try #require(GoogleFonts.family("abeezee"))
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("fonts/ABeeZee-400.ttf"))
        // Registering is for the whole process, so another test may have done it already.
        let before = FontBook.font(family: "ABeeZee", size: 23, weight: 400)
        _ = FontBook.font(family: "ABeeZee", size: 23, weight: 400)
        if !FontBook.isAvailable("ABeeZee") { #expect(CTFontCopyFamilyName(before) as String != "ABeeZee") }
        #expect(FontBook.register(data, named: GoogleFonts.assetName(family: family, style: "400")))
        let after = FontBook.font(family: "ABeeZee", size: 23, weight: 400)
        #expect(CTFontCopyFamilyName(after) as String == "ABeeZee")
        #expect(CTFontGetSize(after) == 23)
        // And a system font kept before the registration is still the system's.
        let system = FontBook.font(family: "", size: 23, weight: 400)
        #expect(CFEqual(system, Self.made(family: "", size: 23, weight: 400, italic: false)))
    }
}
