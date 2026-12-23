import Foundation
import PaperModel
@testable import PaperEngine

/// What a context did, written down line by line, so that two engines can be compared:
/// every value read back in full, and every exception as it was reported.
final class Transcript {
    let context: any ScriptContext
    private(set) var lines: [String] = []

    init(_ engine: any ScriptEngine) {
        context = engine.makeContext()!
        context.exceptionHandler = { [unowned self] exception in
            lines.append("throws \(exception.message) @\(exception.line.map(String.init) ?? "-")")
        }
    }

    func note(_ line: String) { lines.append(line) }

    @discardableResult
    func evaluate(_ source: String) -> (any ScriptValue)? {
        let value = context.evaluate(source)
        note("evaluate → \(describe(value))")
        return value
    }

    /// A value as far as the seam can see it: its kind, its text or number exactly, and
    /// its elements or properties in the order the context gives them.
    func describe(_ value: (any ScriptValue)?, depth: Int = 0) -> String {
        guard let value else { return "nil" }
        var kinds: [String] = []
        if value.isUndefined { kinds.append("undefined") }
        if value.isNull { kinds.append("null") }
        if value.isBoolean { kinds.append("boolean") }
        if value.isNumber { kinds.append("number") }
        if value.isString { kinds.append("string") }
        if value.isArray { kinds.append("array") }
        if value.isObject { kinds.append("object") }
        let kind = kinds.joined(separator: "+")
        if value.isUndefined || value.isNull { return kind }
        if value.isBoolean { return "\(kind) \(value.toBool())" }
        if value.isNumber { return "\(kind) \(Self.exactly(value.toDouble()))" }
        if value.isString { return "\(kind) \(Self.escaped(value.toString()))" }
        guard depth < 4 else { return kind }
        if value.isArray {
            let length = value.property("length")?.toDouble() ?? 0
            let items = (0..<min(Int(length), 20)).map { describe(value.element($0), depth: depth + 1) }
            return "\(kind)[\(Self.exactly(length))] [\(items.joined(separator: ", "))]"
        }
        if value.isObject {
            let keys = context.keys(of: value)
            let fields = keys.prefix(20).map { "\($0): \(describe(value.property($0), depth: depth + 1))" }
            return "\(kind) {\(fields.joined(separator: ", "))} bool=\(value.toBool())"
        }
        // A symbol or a big integer: what the seam reads of it.
        return "other \(Self.escaped(value.toString())) \(Self.exactly(value.toDouble())) \(value.toBool())"
    }

    /// A number with its sign and bits, so -0 and NaN show.
    static func exactly(_ number: Double) -> String {
        if number.isNaN { return "NaN" }
        if number == 0 { return number.sign == .minus ? "-0" : "0" }
        return "\(number)"
    }

    /// Text with everything outside printable ASCII as its scalar.
    static func escaped(_ text: String?) -> String {
        guard let text else { return "<nil>" }
        var out = "\""
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x20, scalar.value < 0x7F, scalar != "\\" { out.unicodeScalars.append(scalar) }
            else { out += "\\u{\(String(scalar.value, radix: 16))}" }
        }
        return out + "\""
    }
}
