#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// JSON as it is read and written by hand: what network answers, catalogs and scripts send,
/// read the same way on every platform with no `JSONSerialization` (which the web player's
/// engine does not link). Its structure follows `JSONSerialization`, quirks included: a comma
/// may end an array or an object, a key given twice keeps its first value, a byte-order mark
/// may lead, UTF-16 and UTF-32 are read as well as UTF-8 (told apart as it tells them, so
/// short data is UTF-8), and nesting stops at 512.
///
/// Numbers are where the two part, and this is the better reader:
/// - Every number is the `Double` nearest its text, as `Double(String)` gives it. Apple's
///   `JSONSerialization` rounds a mantissa of more than about 17 digits wrongly
///   (`0.000000000000000000000000000001` is `1.0000000000000003e-30` there).
/// - A number too large for a `Double` is infinity whatever its sign (it rejects `1e309`
///   and takes `-1e309`), one too small is zero, as there, and an exponent with many digits
///   or a long mantissa with an exponent is read (it rejects the whole of
///   `[1e00000000000000000000001]` and of `-635447532.70221566219633537591E177`). `Value.parseJSON` then makes an infinity the
///   largest finite number of its sign, so `1e400` is `Double.greatestFiniteMagnitude`.
/// - A UTF-32 little-endian document with its byte-order mark is read; it reads none.
public enum JSONValue: Sendable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// Reads JSON: an object, an array, or a single plain value. Nil when it is not JSON.
    public static func parse(_ data: Data) -> JSONValue? { JSONReader.read(data) }

    public static func parse(_ text: String) -> JSONValue? {
        var text = text
        return text.withUTF8 { JSONReader<JSONValue>.read($0) }
    }

    public subscript(key: String) -> JSONValue? {
        if case let .object(fields) = self { return fields[key] }
        return nil
    }

    public var string: String? { if case let .string(s) = self { s } else { nil } }
    public var bool: Bool? { if case let .bool(b) = self { b } else { nil } }
    public var array: [JSONValue]? { if case let .array(a) = self { a } else { nil } }
    public var object: [String: JSONValue]? { if case let .object(o) = self { o } else { nil } }

    /// A number, or a boolean as 1 or 0, as `NSNumber` gives both.
    public var double: Double? {
        switch self {
        case let .number(n): n
        case let .bool(b): b ? 1 : 0
        default: nil
        }
    }

    /// A whole number that fits in an `Int` (or a boolean as 1 or 0), as `as? Int` takes an `NSNumber`.
    public var int: Int? {
        guard let n = double, n == n.rounded(), n >= -9.2e18, n <= 9.2e18 else { return nil }
        return Int(exactly: n)
    }

    /// An array of nothing but text.
    public var strings: [String]? {
        guard case let .array(items) = self else { return nil }
        var out: [String] = []
        out.reserveCapacity(items.count)
        for item in items {
            guard case let .string(s) = item else { return nil }
            out.append(s)
        }
        return out
    }

    /// An object whose every value is text.
    public var stringFields: [String: String]? {
        guard case let .object(fields) = self else { return nil }
        var out: [String: String] = [:]
        out.reserveCapacity(fields.count)
        for (key, value) in fields {
            guard case let .string(s) = value else { return nil }
            out[key] = s
        }
        return out
    }

    /// Written as compact JSON, each object's keys in order. Nil when a number in it is not
    /// finite, which JSON cannot write.
    public func serialized() -> Data? {
        var out: [UInt8] = []
        guard JSONWriter.write(self, into: &out) else { return nil }
        return Data(out)
    }
}

// MARK: - Reading

/// What a JSON reader builds: `JSONValue`, or `Value` directly so a large answer is not
/// built twice.
protocol JSONBuildable {
    static var jsonNull: Self { get }
    static func jsonBool(_ value: Bool) -> Self
    static func jsonNumber(_ value: Double) -> Self
    static func jsonString(_ value: String) -> Self
    static func jsonArray(_ items: [Self]) -> Self
    static func jsonObject(_ fields: [String: Self]) -> Self
}

extension JSONValue: JSONBuildable {
    static var jsonNull: JSONValue { .null }
    static func jsonBool(_ value: Bool) -> JSONValue { .bool(value) }
    static func jsonNumber(_ value: Double) -> JSONValue { .number(value) }
    static func jsonString(_ value: String) -> JSONValue { .string(value) }
    static func jsonArray(_ items: [JSONValue]) -> JSONValue { .array(items) }
    static func jsonObject(_ fields: [String: JSONValue]) -> JSONValue { .object(fields) }
}

/// A reader with its own stack, so deep nesting is refused rather than running out of the
/// thread's stack (the web player's is small).
struct JSONReader<Output: JSONBuildable> {
    static var deepest: Int { 512 }

    static func read(_ data: Data) -> Output? {
        if let text = utf8(transcoding: data) {
            var text = text
            return text.withUTF8 { read($0) }
        }
        return data.withUnsafeBytes { raw in read(raw.bindMemory(to: UInt8.self)) }
    }

    /// The text of data in UTF-16 or UTF-32 (which JSON may be in, told by a byte-order mark
    /// or by where its zero bytes are, RFC 4627), or nil for UTF-8.
    ///
    /// Without a mark the zeros are only trusted in more than four bytes, as `JSONSerialization`
    /// trusts them: `"5\0"` or `"1\02\0"` is UTF-8 with a zero in it, which is no JSON, not
    /// UTF-16 for `5` or `12`. A last code unit cut short is dropped, as it drops one.
    private static func utf8(transcoding data: Data) -> String? {
        guard data.count >= 2 else { return nil }
        let b = Array(data.prefix(4))
        let guesses = data.count > 4
        let encoding: String.Encoding?
        let unit: Int
        if guesses, b[0] == 0, b[1] == 0, b[2] == 0, b[3] != 0 {
            (encoding, unit) = (.utf32BigEndian, 4)
        } else if guesses, b[0] != 0, b[1] == 0, b[2] == 0, b[3] == 0 {
            (encoding, unit) = (.utf32LittleEndian, 4)
        } else if b[0] == 0xFE, b[1] == 0xFF {
            (encoding, unit) = (.utf16, 2)
        } else if b[0] == 0xFF, b[1] == 0xFE {
            (encoding, unit) = b.count >= 4 && b[2] == 0 && b[3] == 0 ? (.utf32, 4) : (.utf16, 2)
        } else if guesses, b[0] == 0, b[1] != 0 {
            (encoding, unit) = (.utf16BigEndian, 2)
        } else if guesses, b[0] != 0, b[1] == 0 {
            (encoding, unit) = (.utf16LittleEndian, 2)
        } else {
            (encoding, unit) = (nil, 1)
        }
        guard let encoding else { return nil }
        let whole = data.prefix(data.count - data.count % unit)
        // Text that is not what its zeros say is no JSON: an empty string reads as nothing.
        return String(data: whole, encoding: encoding) ?? ""
    }

    static func read(_ bytes: UnsafeBufferPointer<UInt8>) -> Output? {
        var reader = JSONReader(bytes)
        return reader.document()
    }

    private let bytes: UnsafeBufferPointer<UInt8>
    private var at = 0

    private init(_ bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    private static var quote: UInt8 { 0x22 }
    private static var backslash: UInt8 { 0x5C }

    private mutating func skipSpace() {
        while at < bytes.count {
            switch bytes[at] {
            case 0x20, 0x09, 0x0A, 0x0D: at += 1
            default: return
            }
        }
    }

    private mutating func document() -> Output? {
        // One byte-order mark may lead.
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { at = 3 }
        // The open containers, innermost last: `isObject` says which list each one's
        // contents are in, and an object's key waits in `keys` for its value.
        var isObject: [Bool] = []
        var arrays: [[Output]] = []
        var objects: [[String: Output]] = []
        var keys: [String] = []

        // After `{` or `,` in an object: a key and its colon.
        func key(_ reader: inout JSONReader) -> Bool {
            reader.skipSpace()
            guard reader.at < reader.bytes.count, reader.bytes[reader.at] == Self.quote,
                  let name = reader.string() else { return false }
            reader.skipSpace()
            guard reader.at < reader.bytes.count, reader.bytes[reader.at] == 0x3A else { return false }
            reader.at += 1
            keys.append(name)
            return true
        }

        while true {
            // A value starts here.
            skipSpace()
            guard at < bytes.count else { return nil }
            var value: Output
            switch bytes[at] {
            case 0x7B: // {
                at += 1
                skipSpace()
                if at < bytes.count, bytes[at] == 0x7D {
                    at += 1
                    value = .jsonObject([:])
                } else {
                    guard isObject.count < Self.deepest else { return nil }
                    isObject.append(true)
                    objects.append([:])
                    guard key(&self) else { return nil }
                    continue
                }
            case 0x5B: // [
                at += 1
                skipSpace()
                if at < bytes.count, bytes[at] == 0x5D {
                    at += 1
                    value = .jsonArray([])
                } else {
                    guard isObject.count < Self.deepest else { return nil }
                    isObject.append(false)
                    arrays.append([])
                    continue
                }
            case Self.quote:
                guard let text = string() else { return nil }
                value = .jsonString(text)
            case 0x74: // t
                guard literal("true") else { return nil }
                value = .jsonBool(true)
            case 0x66: // f
                guard literal("false") else { return nil }
                value = .jsonBool(false)
            case 0x6E: // n
                guard literal("null") else { return nil }
                value = .jsonNull
            default:
                guard let n = number() else { return nil }
                value = .jsonNumber(n)
            }

            // The value goes into the container it is in; then a comma, or the container
            // closes and is itself a value in the one around it.
            while true {
                guard let inObject = isObject.last else {
                    skipSpace()
                    return at == bytes.count ? value : nil
                }
                if inObject {
                    let name = keys.removeLast()
                    let last = objects.count - 1
                    if objects[last].index(forKey: name) == nil { objects[last][name] = value }
                } else {
                    arrays[arrays.count - 1].append(value)
                }
                skipSpace()
                guard at < bytes.count else { return nil }
                let close: UInt8 = inObject ? 0x7D : 0x5D
                var closes = bytes[at] == close
                if bytes[at] == 0x2C { // ,
                    at += 1
                    skipSpace()
                    // A comma may end the container.
                    closes = at < bytes.count && bytes[at] == close
                    if !closes {
                        if inObject, !key(&self) { return nil }
                        break
                    }
                } else if !closes {
                    return nil
                }
                at += 1
                isObject.removeLast()
                value = inObject ? .jsonObject(objects.removeLast()) : .jsonArray(arrays.removeLast())
            }
        }
    }

    private mutating func literal(_ word: StaticString) -> Bool {
        let count = word.utf8CodeUnitCount
        guard at + count <= bytes.count else { return false }
        let expected = UnsafeBufferPointer(start: word.utf8Start, count: count)
        for offset in 0..<count where bytes[at + offset] != expected[offset] { return false }
        at += count
        return true
    }

    /// A string, `at` on its opening quote.
    private mutating func string() -> String? {
        at += 1
        let start = at
        // Most strings have no escapes: their bytes are the text.
        while at < bytes.count {
            let byte = bytes[at]
            if byte == Self.quote {
                let text = String(validating: UnsafeBufferPointer(rebasing: bytes[start..<at]), as: UTF8.self)
                at += 1
                return text
            }
            if byte == Self.backslash { break }
            if byte < 0x20 { return nil }
            at += 1
        }
        guard at < bytes.count else { return nil }
        var out = Array(UnsafeBufferPointer(rebasing: bytes[start..<at]))
        while at < bytes.count {
            let byte = bytes[at]
            if byte == Self.quote {
                at += 1
                return String(validating: out, as: UTF8.self)
            }
            if byte < 0x20 { return nil }
            guard byte == Self.backslash else {
                out.append(byte)
                at += 1
                continue
            }
            at += 1
            guard at < bytes.count else { return nil }
            let escaped = bytes[at]
            at += 1
            switch escaped {
            case 0x22, 0x5C, 0x2F: out.append(escaped)
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            case 0x6E: out.append(0x0A)
            case 0x72: out.append(0x0D)
            case 0x74: out.append(0x09)
            case 0x75: // u
                guard var code = hex4() else { return nil }
                if code >= 0xD800, code < 0xDC00 {
                    // A high surrogate needs its low one next.
                    guard at + 1 < bytes.count, bytes[at] == Self.backslash, bytes[at + 1] == 0x75 else { return nil }
                    at += 2
                    guard let low = hex4(), low >= 0xDC00, low < 0xE000 else { return nil }
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                } else if code >= 0xDC00, code < 0xE000 {
                    return nil
                }
                guard let scalar = Unicode.Scalar(code) else { return nil }
                out.append(contentsOf: String(scalar).utf8)
            default:
                return nil
            }
        }
        return nil
    }

    private mutating func hex4() -> UInt32? {
        guard at + 4 <= bytes.count else { return nil }
        var code: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[at]
            let digit: UInt8
            switch byte {
            case 0x30...0x39: digit = byte - 0x30
            case 0x41...0x46: digit = byte - 0x41 + 10
            case 0x61...0x66: digit = byte - 0x61 + 10
            default: return nil
            }
            code = code << 4 | UInt32(digit)
            at += 1
        }
        return code
    }

    /// Powers of ten a `Double` holds exactly.
    private static var exactPowers: [Double] {
        [1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
         1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22]
    }

    /// A number as JSON writes one: `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`.
    private mutating func number() -> Double? {
        let start = at
        func isDigit(_ index: Int) -> Bool { index < bytes.count && bytes[index] >= 0x30 && bytes[index] <= 0x39 }
        let negative = bytes[at] == 0x2D
        if negative { at += 1 }
        guard isDigit(at) else { return nil }
        // Up to 15 significant digits are a whole number a Double holds exactly.
        var mantissa: Int64 = 0
        var digits = 0
        if bytes[at] == 0x30 {
            at += 1
        } else {
            while isDigit(at) {
                if digits < 18 { mantissa = mantissa * 10 + Int64(bytes[at] - 0x30) }
                digits += 1
                at += 1
            }
        }
        var whole = true
        var fractionDigits = 0
        if at < bytes.count, bytes[at] == 0x2E {
            whole = false
            at += 1
            guard isDigit(at) else { return nil }
            while isDigit(at) {
                if digits + fractionDigits < 18 { mantissa = mantissa * 10 + Int64(bytes[at] - 0x30) }
                fractionDigits += 1
                at += 1
            }
        }
        var exponent = 0
        if at < bytes.count, bytes[at] == 0x65 || bytes[at] == 0x45 {
            whole = false
            at += 1
            var exponentNegative = false
            if at < bytes.count, bytes[at] == 0x2B || bytes[at] == 0x2D {
                exponentNegative = bytes[at] == 0x2D
                at += 1
            }
            guard isDigit(at) else { return nil }
            while isDigit(at) {
                if exponent < 100_000 { exponent = exponent * 10 + Int(bytes[at] - 0x30) }
                at += 1
            }
            if exponentNegative { exponent = -exponent }
        }
        // A whole number written without a point is an integer: -0 is 0, as JSONSerialization reads it.
        if whole, digits <= 15 {
            return Double(negative ? -mantissa : mantissa)
        }
        // Few enough digits and a small power of ten: one exact operation, correctly rounded.
        if digits + fractionDigits <= 15 {
            let power = exponent - fractionDigits
            let magnitude = Double(mantissa)
            var result: Double?
            if power >= 0, power <= 22 {
                result = magnitude * Self.exactPowers[power]
            } else if power < 0, power >= -22 {
                result = magnitude / Self.exactPowers[-power]
            }
            if let result { return negative ? -result : result }
        }
        let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<at]), as: UTF8.self)
        guard let value = Double(text) else { return nil }
        return whole && value == 0 ? 0 : value
    }
}

// MARK: - Writing

enum JSONWriter {
    static func write(_ value: JSONValue, into out: inout [UInt8]) -> Bool {
        switch value {
        case .null: out.append(contentsOf: "null".utf8)
        case let .bool(b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case let .number(n):
            guard n.isFinite else { return false }
            out.append(contentsOf: number(n).utf8)
        case let .string(s): string(s, into: &out)
        case let .array(items):
            out.append(0x5B)
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(0x2C) }
                guard write(item, into: &out) else { return false }
            }
            out.append(0x5D)
        case let .object(fields):
            out.append(0x7B)
            for (index, key) in fields.keys.sorted().enumerated() {
                if index > 0 { out.append(0x2C) }
                string(key, into: &out)
                out.append(0x3A)
                guard write(fields[key]!, into: &out) else { return false }
            }
            out.append(0x7D)
        }
        return true
    }

    /// A whole number as one (`3`, not `3.0`); any other as the shortest text that reads back
    /// as the same number.
    static func number(_ n: Double) -> String {
        if n == n.rounded(), abs(n) < 9e15 { return String(Int64(n)) }
        return "\(n)"
    }

    static func string(_ text: String, into out: inout [UInt8]) {
        let hex = Array("0123456789abcdef".utf8)
        out.append(0x22)
        for byte in text.utf8 {
            switch byte {
            case 0x22: out.append(contentsOf: [0x5C, 0x22])
            case 0x5C: out.append(contentsOf: [0x5C, 0x5C])
            case 0x0A: out.append(contentsOf: [0x5C, 0x6E])
            case 0x0D: out.append(contentsOf: [0x5C, 0x72])
            case 0x09: out.append(contentsOf: [0x5C, 0x74])
            case 0x08: out.append(contentsOf: [0x5C, 0x62])
            case 0x0C: out.append(contentsOf: [0x5C, 0x66])
            case 0..<0x20:
                out.append(contentsOf: [0x5C, 0x75, 0x30, 0x30, hex[Int(byte >> 4)], hex[Int(byte & 0xF)]])
            default: out.append(byte)
            }
        }
        out.append(0x22)
    }
}
