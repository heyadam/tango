#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// The few pieces of text handling the model and the engine need that full Foundation has
/// and FoundationEssentials (all the web player's engine links, to stay small) does not.
/// Written once here, with no Foundation, and compiled everywhere so tests on the Mac can
/// hold each one against Foundation's own. On the Mac and the phone the code keeps calling
/// Foundation; under WASI the extensions at the end give the same spellings these bodies.
public enum Portable {
    // MARK: Character classes, as Foundation's `CharacterSet` defines them

    /// `CharacterSet.whitespaces`: General Category Zs, tab, and the zero-width space
    /// (U+200B, which Foundation still counts from when Unicode called it a space).
    public static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\t" || scalar == "\u{200B}" || scalar.properties.generalCategory == .spaceSeparator
    }

    /// `CharacterSet.newlines`: U+000A to U+000D, U+0085, U+2028 and U+2029.
    public static func isNewline(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    /// `CharacterSet.whitespacesAndNewlines`.
    public static func isWhitespaceOrNewline(_ scalar: Unicode.Scalar) -> Bool {
        isWhitespace(scalar) || isNewline(scalar)
    }

    /// `CharacterSet.letters`: General Categories L* and M*.
    public static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    /// `CharacterSet.decimalDigits`: General Category Nd.
    public static func isDecimalDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .decimalNumber
    }

    /// `CharacterSet.alphanumerics`: General Categories L*, M* and N*.
    public static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: true
        default: isLetter(scalar)
        }
    }

    // MARK: Text

    /// `trimmingCharacters(in:)`: the text without the scalars `trims` at either end.
    public static func trim<S: StringProtocol>(_ text: S, _ trims: (Unicode.Scalar) -> Bool) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !trims($0) }) else { return "" }
        let last = scalars.lastIndex(where: { !trims($0) })!
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: scalars[first...last])
        return String(kept)
    }

    /// `range(of:)` with no options: where `target` first appears, comparing UTF-8, starting
    /// and ending between characters as Foundation's does (a `\r` is not found in `\r\n`,
    /// which is one character). Nil for an empty target.
    public static func range<S: StringProtocol, T: StringProtocol>(of target: T, in text: S) -> Range<S.Index>? {
        let needle = Array(target.utf8)
        guard !needle.isEmpty else { return nil }
        let view = text.utf8
        var start = text.startIndex
        while start != text.endIndex {
            if view[start] == needle[0] {
                var at = start, matched = 0
                while matched < needle.count, at != view.endIndex, view[at] == needle[matched] {
                    matched += 1
                    view.formIndex(after: &at)
                }
                if matched == needle.count {
                    // The end must fall between characters too.
                    var boundary = start
                    while boundary < at { text.formIndex(after: &boundary) }
                    if boundary == at { return start..<at }
                } else if at == view.endIndex {
                    return nil
                }
            }
            text.formIndex(after: &start)
        }
        return nil
    }

    /// `replacingOccurrences(of:with:)` with no options: every appearance of `target`,
    /// left to right and not overlapping, replaced. Text unchanged for an empty target.
    public static func replacing<S: StringProtocol, T: StringProtocol, R: StringProtocol>(
        _ target: T, with replacement: R, in text: S
    ) -> String {
        let needle = Array(target.utf8)
        let bytes = Array(text.utf8)
        guard !needle.isEmpty, needle.count <= bytes.count else { return String(text) }
        let with = Array(replacement.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0, copied = 0, found = false
        let last = bytes.count - needle.count
        while index <= last {
            if bytes[index] == needle[0], bytes[index..<index + needle.count].elementsEqual(needle),
               !continuesCharacter(bytes, at: index + needle.count) {
                out.append(contentsOf: bytes[copied..<index])
                out.append(contentsOf: with)
                index += needle.count
                copied = index
                found = true
            } else {
                index += 1
            }
        }
        guard found else { return String(text) }
        out.append(contentsOf: bytes[copied...])
        return String(decoding: out, as: UTF8.self)
    }

    /// Whether the scalar whose UTF-8 starts at `index` joins the one before it into one
    /// character as Foundation's composed character sequences do: a combining mark. Text
    /// is not replaced up to the middle of one.
    private static func continuesCharacter(_ bytes: [UInt8], at index: Int) -> Bool {
        guard index < bytes.count, bytes[index] >= 0xC0 else { return false }
        var iterator = bytes[index...].makeIterator()
        var decoder = UTF8()
        guard case let .scalarValue(scalar) = decoder.decode(&iterator) else { return false }
        return scalar.properties.isGraphemeExtend || scalar.properties.isEmojiModifier
    }

    /// `addingPercentEncoding(withAllowedCharacters:)`: every scalar `keeps` does not keep,
    /// written as `%XX` for each of its UTF-8 bytes, in capitals.
    public static func percentEncoded<S: StringProtocol>(_ text: S, keeping keeps: (Unicode.Scalar) -> Bool) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            if keeps(scalar) {
                out.append(contentsOf: String(scalar).utf8)
            } else {
                for byte in String(scalar).utf8 {
                    out.append(UInt8(ascii: "%"))
                    out.append(digits[Int(byte >> 4)])
                    out.append(digits[Int(byte & 0xF)])
                }
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Two hexadecimal digits in capitals, as `String(format: "%02X", byte)` writes 0 to 255.
    public static func hexByte(_ byte: Int) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        let clamped = min(max(byte, 0), 255)
        return String(decoding: [digits[clamped >> 4], digits[clamped & 0xF]], as: UTF8.self)
    }

    /// `String(format: "%.2f", n)` for a finite number: rounded from its exact binary value
    /// to two decimals, a tie to even, as C's `printf` does.
    public static func twoDecimals(_ n: Double) -> String {
        guard n.isFinite else { return n.isNaN ? "nan" : (n < 0 ? "-inf" : "inf") }
        let negative = n.sign == .minus
        let magnitude = abs(n)
        // The number is `significand × 2^exponent`, the significand a whole number.
        let significand: UInt64, exponent: Int
        if magnitude == 0 {
            return negative ? "-0.00" : "0.00"
        } else if magnitude.isNormal {
            significand = magnitude.significandBitPattern | (1 << 52)
            exponent = Int(magnitude.exponent) - 52
        } else {
            significand = magnitude.significandBitPattern
            exponent = -1074
        }
        let digits: String
        if exponent >= 0 {
            // A whole number, perhaps a large one: its exact decimal digits, then ".00".
            digits = decimalDigits(significand, shiftedLeft: exponent) + "00"
        } else {
            // Hundredths: significand × 100 / 2^-exponent, rounded half to even. The product
            // is below 2^60, so a shift of 61 or more leaves under a half: nothing.
            let scaled = significand * 100
            let shift = -exponent
            var hundredths: UInt64 = 0
            if shift < 61 {
                hundredths = scaled >> UInt64(shift)
                let rest = scaled & ((1 << UInt64(shift)) - 1)
                let half: UInt64 = 1 << UInt64(shift - 1)
                if rest > half || (rest == half && hundredths & 1 == 1) { hundredths += 1 }
            }
            digits = String(hundredths)
        }
        let padded = digits.count < 3 ? String(repeating: "0", count: 3 - digits.count) + digits : digits
        let point = padded.index(padded.endIndex, offsetBy: -2)
        return (negative ? "-" : "") + padded[..<point] + "." + padded[point...]
    }

    /// The decimal digits of `value × 2^shift`, exactly, however large.
    private static func decimalDigits(_ value: UInt64, shiftedLeft shift: Int) -> String {
        // Little-endian limbs of nine decimal digits each.
        var limbs: [UInt64] = []
        var rest = value
        while rest > 0 {
            limbs.append(rest % 1_000_000_000)
            rest /= 1_000_000_000
        }
        var remaining = shift
        while remaining > 0 {
            let step = min(remaining, 30)
            remaining -= step
            var carry: UInt64 = 0
            for index in limbs.indices {
                let product = (limbs[index] << UInt64(step)) + carry
                limbs[index] = product % 1_000_000_000
                carry = product / 1_000_000_000
            }
            while carry > 0 {
                limbs.append(carry % 1_000_000_000)
                carry /= 1_000_000_000
            }
        }
        guard let top = limbs.last else { return "0" }
        var text = String(top)
        for limb in limbs.dropLast().reversed() {
            let part = String(limb)
            text += String(repeating: "0", count: 9 - part.count) + part
        }
        return text
    }

    // MARK: Finding words in source code

    /// A piece of a pattern for `firstMatch`: the regular-expression pieces shader code is
    /// searched with, with no regular-expression engine.
    public enum Piece: Sendable {
        /// `\b`: between a word scalar and one that is not (or the start or end).
        case boundary
        /// Exactly this text.
        case text(String)
        /// `\s*`: any run of whitespace, perhaps none.
        case spaces
        /// `\s+`: a run of whitespace, at least one.
        case someSpaces
    }

    /// Whether a scalar is a space as `\s` reads one in the regular expressions Foundation
    /// runs (ICU's): Unicode's White_Space, which takes in vertical tab and U+0085 too.
    public static func isPatternSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace
    }

    /// Whether a scalar is a word scalar, as `\w` reads one: a letter (alphabetic), a mark,
    /// a decimal digit, a connector such as `_`, or a zero-width joiner or non-joiner.
    public static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value < 0x80 {
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || v == 0x5F
        }
        let properties = scalar.properties
        if properties.isAlphabetic { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation: return true
        default: return scalar.value == 0x200C || scalar.value == 0x200D
        }
    }

    /// Where `pieces` first match in `text`, as a regular expression made of them would find.
    /// Each piece after a run of spaces starts with something that is not a space, so taking
    /// the longest run every time is what backtracking would settle on.
    public static func firstMatch(_ pieces: [Piece], in text: String) -> Range<String.Index>? {
        let scalars = Array(text.unicodeScalars)
        let words = pieces.map { piece -> [Unicode.Scalar] in
            if case let .text(word) = piece { return Array(word.unicodeScalars) }
            return []
        }
        func isWord(_ at: Int) -> Bool { at >= 0 && at < scalars.count && isWordScalar(scalars[at]) }
        func match(from start: Int) -> Int? {
            var at = start
            for (index, piece) in pieces.enumerated() {
                switch piece {
                case .boundary:
                    if isWord(at - 1) == isWord(at) { return nil }
                case .text:
                    let word = words[index]
                    guard at + word.count <= scalars.count, scalars[at..<at + word.count].elementsEqual(word) else { return nil }
                    at += word.count
                case .spaces, .someSpaces:
                    let before = at
                    while at < scalars.count, isPatternSpace(scalars[at]) { at += 1 }
                    if case .someSpaces = piece, at == before { return nil }
                }
            }
            return at
        }
        for start in 0...scalars.count {
            guard let end = match(from: start) else { continue }
            let view = text.unicodeScalars
            let lower = view.index(view.startIndex, offsetBy: start)
            return lower..<view.index(lower, offsetBy: end - start)
        }
        return nil
    }
}

#if os(WASI)
// MARK: - Foundation's spellings, where only FoundationEssentials is linked

/// The part of Foundation's `CharacterSet` the engine uses: a test for a scalar.
public struct CharacterSet: Sendable {
    private let test: @Sendable (Unicode.Scalar) -> Bool

    private init(_ test: @escaping @Sendable (Unicode.Scalar) -> Bool) { self.test = test }

    public init(charactersIn string: String) {
        let scalars = Set(string.unicodeScalars)
        test = { scalars.contains($0) }
    }

    public init(charactersIn range: ClosedRange<Unicode.Scalar>) {
        test = { range.contains($0) }
    }

    public func contains(_ scalar: Unicode.Scalar) -> Bool { test(scalar) }

    public func intersection(_ other: CharacterSet) -> CharacterSet {
        let a = test, b = other.test
        return CharacterSet { a($0) && b($0) }
    }

    public func union(_ other: CharacterSet) -> CharacterSet {
        let a = test, b = other.test
        return CharacterSet { a($0) || b($0) }
    }

    public var inverted: CharacterSet {
        let a = test
        return CharacterSet { !a($0) }
    }

    public mutating func insert(charactersIn string: String) {
        self = union(CharacterSet(charactersIn: string))
    }

    public static let whitespaces = CharacterSet(Portable.isWhitespace)
    public static let newlines = CharacterSet(Portable.isNewline)
    public static let whitespacesAndNewlines = CharacterSet(Portable.isWhitespaceOrNewline)
    public static let letters = CharacterSet(Portable.isLetter)
    public static let decimalDigits = CharacterSet(Portable.isDecimalDigit)
    public static let alphanumerics = CharacterSet(Portable.isAlphanumeric)
}

extension StringProtocol {
    public func trimmingCharacters(in set: CharacterSet) -> String {
        Portable.trim(self, set.contains)
    }

    public func range<T: StringProtocol>(of target: T) -> Range<Index>? {
        Portable.range(of: target, in: self)
    }

    public func replacingOccurrences<T: StringProtocol, R: StringProtocol>(of target: T, with replacement: R) -> String {
        Portable.replacing(target, with: replacement, in: self)
    }

    public func addingPercentEncoding(withAllowedCharacters allowed: CharacterSet) -> String? {
        Portable.percentEncoded(self, keeping: allowed.contains)
    }

    /// Compared ignoring case. Foundation folds case; lowercasing gives the same answer for
    /// the names this compares (font families, languages).
    public func caseInsensitiveCompare<T: StringProtocol>(_ other: T) -> ComparisonResult {
        let a = lowercased(), b = other.lowercased()
        return a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
    }

    /// Contains ignoring case. Foundation's also follows the person's language; the web
    /// has no language data linked, so this lowercases both.
    public func localizedCaseInsensitiveContains<T: StringProtocol>(_ other: T) -> Bool {
        guard !other.isEmpty else { return false }
        return Portable.range(of: other.lowercased(), in: lowercased()) != nil
    }
}
#endif
