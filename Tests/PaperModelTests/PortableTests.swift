import Foundation
@testable import PaperModel
import Testing

/// The web player's engine links FoundationEssentials only, so what it needs of full
/// Foundation is written by hand (`Portable`, `JSONValue`). Each is held here against
/// Foundation's own answer, on the Mac where both exist.
@Suite struct PortableTests {
    /// Texts with the awkward cases: every kind of space and line end, letters of other
    /// scripts, marks, emoji, a carriage return before a line feed.
    static let texts: [String] = [
        "", " ", "\t", "\n", "\r\n", " \r\n\t x \u{A0}", "plain", "  padded  ", "\u{2028}line\u{2029}",
        "\u{85}next\u{85}", "\u{3000}wide\u{3000}", "\u{200B}zero width\u{200B}", "e\u{301}", "\u{301}mark",
        "Ελληνικά", "日本語のテキスト", "😀 emoji 👍🏽", "'quoted\"", "abc123", "123abc", "a-b_c.d~e", "50%",
        "\u{1F}control\u{7F}", "x\u{000B}y\u{000C}z", "ß", "İstanbul", "Ǆ", "٣٤٥ digits", "a+b c&d=e/f?g#h",
    ]

    @Test func trimmingMatchesFoundation() {
        let sets: [(CharacterSet, (Unicode.Scalar) -> Bool)] = [
            (.whitespaces, Portable.isWhitespace),
            (.newlines, Portable.isNewline),
            (.whitespacesAndNewlines, Portable.isWhitespaceOrNewline),
            (.letters, Portable.isLetter),
            (.alphanumerics, Portable.isAlphanumeric),
            (.decimalDigits, Portable.isDecimalDigit),
        ]
        for text in Self.texts {
            for (set, test) in sets {
                #expect(Portable.trim(text, test) == text.trimmingCharacters(in: set), "\(text.debugDescription)")
            }
            let quotes = CharacterSet(charactersIn: "'\" ")
            #expect(Portable.trim(text, quotes.contains) == text.trimmingCharacters(in: quotes))
        }
    }

    @Test func characterClassesMatchFoundationOverTheBasicPlane() {
        let sets: [(String, CharacterSet, (Unicode.Scalar) -> Bool)] = [
            ("whitespaces", .whitespaces, Portable.isWhitespace),
            ("newlines", .newlines, Portable.isNewline),
            ("letters", .letters, Portable.isLetter),
            ("alphanumerics", .alphanumerics, Portable.isAlphanumeric),
            ("decimalDigits", .decimalDigits, Portable.isDecimalDigit),
        ]
        for (name, set, test) in sets {
            var differing: [UInt32] = []
            for value in UInt32(0)...0xFFFF {
                guard let scalar = Unicode.Scalar(value) else { continue }
                if set.contains(scalar) != test(scalar) { differing.append(value) }
            }
            // The two read different editions of Unicode, so a few new letters may differ;
            // everything a person types in a prototype must agree.
            #expect(differing.count < 64, "\(name): \(differing.prefix(20).map { String($0, radix: 16) })")
            #expect(differing.allSatisfy { $0 > 0x7F }, "\(name)")
        }
    }

    @Test func searchingAndReplacingMatchFoundation() {
        let needles = ["", " ", "a", "\r\n", "\r", "\n", "-", "_", "url(", "<path", "e", "日本", "👍", "abc", "x y"]
        for text in Self.texts + ["a\r\nb\rc\nd", "url(https://x) url(y)", "aaa", "<path d=\"\"/><path/>"] {
            for needle in needles {
                let mine = Portable.range(of: needle, in: text)
                let theirs = text.range(of: needle)
                #expect(mine?.lowerBound.utf16Offset(in: text) == theirs?.lowerBound.utf16Offset(in: text), "\(text.debugDescription) \(needle.debugDescription)")
                #expect(mine?.upperBound.utf16Offset(in: text) == theirs?.upperBound.utf16Offset(in: text))
                for replacement in ["", "-", "\n", "longer"] {
                    #expect(
                        Portable.replacing(needle, with: replacement, in: text) == text.replacingOccurrences(of: needle, with: replacement),
                        "\(text.debugDescription) \(needle.debugDescription)"
                    )
                }
            }
        }
        // In a substring, positions are the string's.
        let whole = "one url(two) three"
        let part = whole[whole.index(whole.startIndex, offsetBy: 4)...]
        #expect(Portable.range(of: "url(", in: part) == part.range(of: "url("))
    }

    @Test func percentEncodingMatchesFoundation() {
        var query = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(127)))
        query.insert(charactersIn: "-._~")
        let unsplash = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        for text in Self.texts {
            for set in [query, unsplash, .urlQueryAllowed] {
                #expect(Portable.percentEncoded(text, keeping: set.contains) == text.addingPercentEncoding(withAllowedCharacters: set), "\(text.debugDescription)")
            }
        }
    }

    @Test func hexBytesMatchFormat() {
        for byte in 0...255 {
            #expect(Portable.hexByte(byte) == String(format: "%02X", byte))
        }
    }

    @Test func twoDecimalsMatchFormat() {
        var values: [Double] = [
            0, -0.0, 0.005, 0.015, 0.025, 0.125, 0.375, -0.125, 0.5, 1.005, 2.675, 1e-300, -1e-300, 5e-324,
            0.994999, 0.995, 0.9950000000000001, 99.995, -99.995, 1234.5678, 1e9, 1e15 + 0.5, 4503599627370495.5,
            9007199254740993, 1e16, 1e20, 1.7976931348623157e308, -1.7976931348623157e308, 123456789.125,
            Double.leastNormalMagnitude, Double.ulpOfOne, 1.0 / 3, -2.0 / 3,
        ]
        // Every eighth between -20 and 20: exact ties, which round to even.
        values += (-160...160).map { Double($0) / 8 }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            let magnitude = Double.random(in: -12...12, using: &generator)
            values.append(Double.random(in: -1...1, using: &generator) * pow(10, magnitude))
        }
        for _ in 0..<2000 {
            values.append(Double(bitPattern: UInt64.random(in: 0...UInt64.max, using: &generator)))
        }
        for value in values where value.isFinite {
            #expect(Portable.twoDecimals(value) == String(format: "%.2f", value), "\(value)")
        }
    }

    @Test func formattedNumbersAndColorsAreUnchanged() {
        #expect(Value.format(0.125) == "0.12")
        #expect(Value.format(-0.001) == "0")
        #expect(Value.format(2.5) == "2.5")
        #expect(Value.format(1e20) == "100000000000000000000")
        #expect(ColorValue(red: 1, green: 0.5, blue: 0, alpha: 0.25).hex == "#FF8000" + "40")
        #expect(ColorValue(red: 0, green: 1, blue: 0.2).hex == "#00FF33")
    }

    // MARK: Shader comments and patterns

    @Test func commentStrippingMatchesTheRegularExpressions() {
        let sources = [
            "", "a // b\nc", "a /* b */ c", "/* open", "a // /* b\n*/ c", "a /* // */ b", "x/*/y*/z", "//\r\n/**/",
            "struct Inputs { float a; // note\n float b; /* c; */ };", "url://x", "a/b/c", "/*a*//*b*/", "// end",
            "a /* one\n two */ b /* three", "日本 // 語\n/* é */e",
        ]
        for source in sources {
            let expected = source
                .replacingOccurrences(of: #"//[^\r\n]*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
            #expect(ShaderUse.withoutBlockComments(ShaderUse.withoutLineComments(source)) == expected, "\(source.debugDescription)")
        }
    }

    @Test func patternsMatchTheRegularExpressions() {
        let cases: [([Portable.Piece], String)] = [
            ([.boundary, .text("shader"), .spaces, .text("(")], #"\bshader\s*\("#),
            ([.boundary, .text("time"), .boundary], #"\btime\b"#),
            ([.boundary, .text("behind"), .spaces, .text("(")], #"\bbehind\s*\("#),
            ([.boundary, .text("struct"), .someSpaces, .text("Inputs"), .spaces, .text("{")], #"\bstruct\s+Inputs\s*\{"#),
        ]
        let texts = [
            "", "shader(", "float4 shader (Frame f)", "myshader(", "shader_(", "shader\n\t(", "time", "frame.time;", "times",
            "_time", "time2", "éтime", "time\u{301}", "behind(", "x.behind  (", "struct Inputs{", "struct  \n Inputs {",
            "mystruct Inputs {", "struct Inputs2 {", "struct\u{A0}Inputs\u{3000}{", "struct\u{85}Inputs {", "struct\u{B}Inputs {",
            "a time b", "1time", "time1", "日本time", "time日本", "  struct Inputs { float a; };",
        ]
        for (pieces, pattern) in cases {
            for text in texts {
                let mine = Portable.firstMatch(pieces, in: text)
                let theirs = text.range(of: pattern, options: .regularExpression)
                #expect(mine == theirs, "\(pattern) in \(text.debugDescription)")
            }
        }
    }

    // MARK: JSON

    /// What `JSONSerialization` reads, as a `JSONValue`, to compare with.
    static func foundation(_ data: Data) -> JSONValue? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        func convert(_ any: Any) -> JSONValue {
            switch any {
            case let dictionary as [String: Any]: return .object(dictionary.mapValues(convert))
            case let list as [Any]: return .array(list.map(convert))
            case let string as String: return .string(string)
            case let number as NSNumber:
                if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
                return .number(number.doubleValue)
            default: return .null
            }
        }
        return convert(object)
    }

    static let documents: [String] = [
        "{\"a\":1,\"a\":2}", "-1e309", "-0", "-0.0", "-0e5", "0e0", "01", "1.", ".5", "1e", "[1,]", "{\"a\":1,}", "[,]", "[1,,]",
        "{,}", "\"\\ud800\"", "\"\\ud800x\"", "\"\\udc00\"", "\"\\uDE00\\uD83D\"", "\"\\uD83D\\uDE00\"", "\"a\u{01}b\"", "\"\\u0000\"",
        " 1 ", "1 x", "\u{FEFF}1", "\u{FEFF}\u{FEFF}1", "[1]\u{0}", "NaN", "Infinity", "true", "false", "null", "tru", "nul",
        "\"\\/\"", "\"\\x\"", "\"\t\"", "\"\u{7F}\"", "  ", "", "[1 2]", "{1:2}", "{\"a\" 1}", "{\"a\":}", "[]", "{}", "[[]]",
        "123456789012345678901234567890", "18446744073709551615", "9223372036854775807", "9223372036854775808",
        "-9223372036854775809", "1E2", "1e-400", "4.9e-324", "1.7976931348623157e308", "2.2250738585072014e-308", "0.1",
        "0.30000000000000004", "1.0", "2.5e-3", "-", "+1", "1.5E+3", "123456789012345.6", "1234567890123456.7",
        "3.141592653589793238462643383279", "[1,\n]", "\"\u{2028}\"", "[\u{A0}1]", "[\u{0B}1]", "[\u{0C}1]",
        "{\"a\" : [ true , false , null ] , \"b\" : { \"c\" : \"d\\n\\\"e\" } }", "\"é日本😀\"", "\"\\u00e9\"",
        "{\"items\":[{\"name\":\"Ada\",\"age\":36,\"admin\":true},{\"name\":\"Grace\"}],\"count\":2}", "[1]   ", "[1]x",
        "{\"\":\"\"}", "[\"a\",]", "{\"a\":{\"b\":[1,2,{\"c\":null}]}}", "[-1.5e-7, 6.02e23, 1e22, 1e23, 9007199254740993]",
    ]

    @Test func readsWhatJSONSerializationReads() {
        for text in Self.documents {
            let data = Data(text.utf8)
            #expect(JSONValue.parse(data) == Self.foundation(data), "\(text.debugDescription)")
        }
        // Bytes that are not UTF-8, and other encodings.
        for data in [Data([0x22, 0xFF, 0x22]), Data([0x22, 0xC3, 0x22]), Data([0x22, 0xED, 0xA0, 0x80, 0x22]),
                     "[1,\"é\"]".data(using: .utf16LittleEndian)!, "[1,\"é\"]".data(using: .utf16BigEndian)!,
                     "[1]".data(using: .utf16)!, "{\"a\":1}".data(using: .utf32LittleEndian)!, "[2]".data(using: .utf32BigEndian)!] {
            #expect(JSONValue.parse(data) == Self.foundation(data), "\(Array(data))")
        }
    }

    /// A number as JSON may write one, with up to 40 digits of mantissa and an exponent far
    /// past what a `Double` holds either way.
    static func randomNumberText(using generator: inout some RandomNumberGenerator) -> String {
        func digits(_ count: Int) -> String {
            String((0..<count).map { _ in Character(Unicode.Scalar(UInt8.random(in: 0x30...0x39, using: &generator))) })
        }
        var text = Bool.random(using: &generator) ? "-" : ""
        let wholeDigits = Int.random(in: 1...40, using: &generator)
        text += wholeDigits == 1 || Int.random(in: 0..<8, using: &generator) == 0
            ? digits(1)
            : String(Character(Unicode.Scalar(UInt8.random(in: 0x31...0x39, using: &generator)))) + digits(wholeDigits - 1)
        if Bool.random(using: &generator) {
            // Leading zeros after the point too: `0.000…1`.
            text += "." + String(repeating: "0", count: Int.random(in: 0...30, using: &generator)) + digits(Int.random(in: 1...40, using: &generator))
        }
        if Bool.random(using: &generator) {
            text += ["e", "E"].randomElement(using: &generator)! + ["", "+", "-"].randomElement(using: &generator)!
            text += String(repeating: "0", count: Int.random(in: 0...3, using: &generator)) + String(Int.random(in: 0...420, using: &generator))
        }
        return text
    }

    @Test func numbersAreTheDoubleNearestTheirText() {
        let texts = [
            "0.000000000000000000000000000001", "-635447532.70221566219633537591E177", "1e00000000000000000000001",
            "123456789012345678901234567890", "3.141592653589793238462643383279", "9007199254740993", "9007199254740993.0",
            "2.4703282292062327e-324", "2.4703282292062328e-324", "1.7976931348623158e308", "1.7976931348623159e308",
            "1e-400", "-1e-400", "1e400", "-1e400", "0e999999", "1e-99999999999999999999", "1e99999999999999999999",
            "0.1000000000000000055511151231257827021181583404541015625", "1.00000000000000011102230246251565404236316680908203125",
            "4.9406564584124654e-324", "2.2250738585072011e-308", "123456789012345.6e7", "12345678901234567890e-20",
        ]
        for text in texts {
            #expect(JSONValue.parse(text) == .number(Double(text)!), "\(text)")
            #expect(JSONValue.parse("[\(text)]") == .array([.number(Double(text)!)]), "\(text)")
        }
        // JSONSerialization gets this one wrong, by three in the last place.
        #expect(JSONValue.parse("0.000000000000000000000000000001") == .number(1e-30))
        // Out of range: infinity of its sign, or zero; `Value` makes infinity the largest finite number.
        #expect(JSONValue.parse("1e400") == .number(.infinity))
        #expect(JSONValue.parse("-1e400") == .number(-.infinity))
        #expect(Value.parseJSON("1e400") == .number(.greatestFiniteMagnitude))
        #expect(Value.parseJSON("-1e400") == .number(-.greatestFiniteMagnitude))
        #expect(JSONValue.parse("[1e-400]") == .array([.number(0)]))

        var generator = SystemRandomNumberGenerator()
        for _ in 0..<5000 {
            let text = Self.randomNumberText(using: &generator)
            #expect(JSONValue.parse(text) == .number(Double(text)!), "\(text)")
        }
    }

    @Test func documentsJSONSerializationRefusedAreRead() {
        let documents: [(String, JSONValue)] = [
            ("[1e00000000000000000000001]", .array([.number(10)])),
            ("-635447532.70221566219633537591E177", .number(-635447532.70221566219633537591E177)),
            ("{\"a\":[1e309, 12345678901234567890123.5e-2]}", .object(["a": .array([.number(.infinity), .number(12345678901234567890123.5e-2)])])),
        ]
        for (text, value) in documents {
            #expect(Self.foundation(Data(text.utf8)) == nil, "JSONSerialization reads \(text) now: update the comment on JSONValue")
            #expect(JSONValue.parse(text) == value, "\(text)")
        }
    }

    @Test func shortDataIsUTF8AsJSONSerializationTakesIt() {
        // Zeros only say UTF-16 or UTF-32 in more than four bytes: "5\0" is no JSON, not 5.
        #expect(JSONValue.parse(Data([0x35, 0])) == nil)
        #expect(JSONValue.parse(Data([0x31, 0, 0x32, 0])) == nil)
        #expect(JSONValue.parse(Data([0x31, 0, 0x32, 0, 0x33, 0])) == .number(123))
        // Every short run of these bytes reads as JSONSerialization reads it.
        let alphabet: [UInt8] = [0, 0x20, 0x22, 0x31, 0x32, 0x5B, 0x5D, 0xFE, 0xFF, 0xEF]
        var runs: [[UInt8]] = alphabet.map { [$0] }
        var all = runs
        for _ in 2...4 {
            runs = runs.flatMap { run in alphabet.map { run + [$0] } }
            all += runs
        }
        // A sample of five-byte runs, where the guessing starts and a last unit is cut short.
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            all.append((0..<5).map { _ in alphabet.randomElement(using: &generator)! })
        }
        var differing: [[UInt8]] = []
        for run in all {
            let data = Data(run)
            if JSONValue.parse(data) != Self.foundation(data) { differing.append(run) }
        }
        #expect(differing.isEmpty, "\(differing.prefix(10))")
    }

    @Test func positiveOverflowIsInfinityRatherThanAnError() {
        // JSONSerialization refuses "1e309" but reads "-1e309" as -infinity; this reads both.
        #expect(JSONValue.parse("1e309") == .number(.infinity))
        #expect(JSONValue.parse("[1e309]") == .array([.number(.infinity)]))
        #expect(Value.parseJSON("1e309") == .number(.greatestFiniteMagnitude))
    }

    /// Runs `body` on a thread with the main thread's stack: a 512-deep value is taken
    /// apart recursively, deeper than a test thread's small stack allows in a debug build.
    static func onLargeStack<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
        nonisolated(unsafe) var result: T?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = body()
            done.signal()
        }
        thread.stackSize = 16 << 20
        thread.start()
        done.wait()
        return result!
    }

    @Test func nestingStopsAt512() {
        let answers = Self.onLargeStack { () -> [Bool] in
            func reads(_ text: String) -> Bool { JSONValue.parse(text) != nil }
            func foundation(_ text: String) -> Bool { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil }
            func arrays(_ depth: Int) -> String { String(repeating: "[", count: depth) + String(repeating: "]", count: depth) }
            func objects(_ depth: Int) -> String { String(repeating: "{\"a\":", count: depth) + "1" + String(repeating: "}", count: depth) }
            var answers: [Bool] = []
            // As JSONSerialization: 513 arrays (the innermost empty) but not 514; 512 objects but not 513.
            for text in [arrays(512), arrays(513), arrays(514), objects(512), objects(513)] {
                answers.append(reads(text))
                answers.append(reads(text) == foundation(text))
            }
            answers.append(reads(arrays(100_000)))
            return answers
        }
        #expect(answers == [true, true, true, true, false, true, true, true, false, true, false])
    }

    @Test func randomDocumentsReadAsJSONSerializationReadsThem() {
        var generator = SystemRandomNumberGenerator()
        func random(_ depth: Int) -> Any {
            switch Int.random(in: 0..<(depth > 3 ? 4 : 6), using: &generator) {
            case 0: return Bool.random(using: &generator)
            case 1: return Double.random(in: -1e6...1e6, using: &generator)
            case 2: return Int.random(in: -1_000_000_000_000...1_000_000_000_000, using: &generator)
            case 3: return String((0..<Int.random(in: 0..<12, using: &generator)).map { _ in
                Character(Unicode.Scalar(UInt32.random(in: 1...0x2FF, using: &generator))!)
            })
            case 4: return (0..<Int.random(in: 0..<5, using: &generator)).map { _ in random(depth + 1) }
            default:
                var object: [String: Any] = [:]
                for index in 0..<Int.random(in: 0..<5, using: &generator) { object["k\(index)\(Int.random(in: 0..<3, using: &generator))"] = random(depth + 1) }
                return object
            }
        }
        for _ in 0..<300 {
            let data = try! JSONSerialization.data(withJSONObject: random(0), options: [.fragmentsAllowed])
            let read = JSONValue.parse(data)
            #expect(read == Self.foundation(data))
            // And what this writes reads back the same.
            #expect(read.flatMap { $0.serialized() }.flatMap(JSONValue.parse) == read)
        }
        // Documents with long mantissas and exponents, which JSONSerialization rounds wrongly
        // or refuses: every number is what `Double(text)` makes of it.
        func randomText(_ depth: Int) -> (String, JSONValue) {
            switch Int.random(in: 0..<(depth > 3 ? 2 : 4), using: &generator) {
            case 0, 1:
                let text = Self.randomNumberText(using: &generator)
                return (text, .number(Double(text)!))
            case 2:
                let items = (0..<Int.random(in: 0..<5, using: &generator)).map { _ in randomText(depth + 1) }
                return ("[" + items.map(\.0).joined(separator: " ,\n") + "]", .array(items.map(\.1)))
            default:
                let items = (0..<Int.random(in: 0..<5, using: &generator)).map { index in ("k\(index)", randomText(depth + 1)) }
                let text = "{" + items.map { "\"\($0.0)\" : \($0.1.0)" }.joined(separator: ",") + "}"
                return (text, .object(Dictionary(uniqueKeysWithValues: items.map { ($0.0, $0.1.1) })))
            }
        }
        for _ in 0..<300 {
            let (text, value) = randomText(0)
            #expect(JSONValue.parse(text) == value, "\(text)")
        }
    }

    @Test func writesSortedCompactJSON() throws {
        let value = JSONValue.object(["b": .number(1), "a": .string("x/y\n\"\u{1}"), "c": .array([.number(1.5), .null, .bool(true)]), "d": .number(1e20)])
        let text = String(decoding: try #require(value.serialized()), as: UTF8.self)
        #expect(text == #"{"a":"x/y\n\"\u0001","b":1,"c":[1.5,null,true],"d":1e+20}"#)
        #expect(JSONValue.number(.nan).serialized() == nil)
        let reread = try JSONSerialization.jsonObject(with: try #require(value.serialized())) as? [String: Any]
        #expect(reread?["a"] as? String == "x/y\n\"\u{1}")
    }

    @Test func readingTimeIsCloseToJSONSerialization() {
        // About 2 MB of the shapes a network answer has.
        var items: [String] = []
        for index in 0..<12_000 {
            items.append(#"{"id":\#(index),"name":"Item \#(index) — ünïcödé","price":\#(Double(index) * 1.25),"tags":["a","b","c"],"ok":true,"note":null,"text":"line\nbreak \"quoted\""}"#)
        }
        let data = Data(("[" + items.joined(separator: ",") + "]").utf8)
        func time(_ body: () -> Void) -> Double {
            let start = ContinuousClock.now
            for _ in 0..<3 { body() }
            let elapsed = ContinuousClock.now - start
            return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        }
        let theirs = time { _ = try? JSONSerialization.jsonObject(with: data) }
        let mine = time { _ = JSONValue.parse(data) }
        let values = time { _ = Value.parseJSON(data) }
        print("JSON read of \(data.count) bytes: JSONSerialization \(theirs / 3)s, JSONValue \(mine / 3)s, Value \(values / 3)s")
        // Debug builds are slow; this only guards against a reader that is not linear.
        #expect(mine < theirs * 40 + 1)
    }
}
