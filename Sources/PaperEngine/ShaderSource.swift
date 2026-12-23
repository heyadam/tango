#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel
import Synchronization

/// Reads the Metal source of a shader view: which inputs it declares, whether it moves by
/// itself, and the text that is handed to the Metal compiler. Nothing here touches the GPU;
/// compiling and drawing are `PaperRender`'s.
///
///     struct Inputs { float speed = 1; float4 tint = float4(1, 0.5, 0, 1); };
///     float4 shader(Frame frame, Inputs in) { return in.tint; }
///
/// Each member of `Inputs` is a port on the view's patch: `float` and `int` a number,
/// `float2` a point, `float3` and `float4` a color, `bool` a switch, `texture` an asset name. The value after `=`
/// is where it starts.
public enum ShaderSource {
    /// How a declared input is laid out for the GPU.
    public enum Kind: String, Sendable, Hashable {
        case float, float2, float3, float4, int, bool, texture

        public var portType: PortType {
            switch self {
            case .float, .int: .number
            case .float2: .point
            case .float3, .float4: .color
            case .bool: .bool
            case .texture: .text
            }
        }
    }

    public struct Uniform: Sendable, Hashable {
        public let name: String
        public let kind: Kind
        public let defaultValue: Value

        public var port: Port {
            Port(id: ShaderUse.portID(name), name: Script.title(name), type: kind.portType, defaultValue: defaultValue)
        }
    }

    public static let maximumTextures = 8

    /// What a shader declares, or why it could not be read.
    public struct Interface: Sendable, Hashable {
        public var uniforms: [Uniform] = []
        /// Whether the source reads the time, and so wants a frame every tick.
        public var animates = false
        /// Whether the source reads what is behind the view (`behind`), which takes a
        /// picture of it on every frame that is drawn.
        public var readsBehind = false
        public var readsContent = false
        /// Whether the source has an `Inputs` struct of its own.
        public var declaresInputs = false
        public var error: String?
        /// The source as the compiler gets it: comments and starting values blanked out,
        /// every line where it was.
        public var compilable = ""

        public var ports: [Port] { uniforms.map(\.port) }
    }

    private static let cache = Mutex<[String: Interface]>([:])

    public static func interface(of source: String) -> Interface {
        if let known = cache.withLock({ $0[source] }) { return known }
        let found = read(source)
        cache.withLock { cache in
            if cache.count > 200 { cache.removeAll() }
            cache[source] = found
        }
        return found
    }

    /// The inputs of a shader view: those its own code declares, then any that only the
    /// code arriving by cable declares. Where both declare a name, the view's own counts.
    public static func uniforms(of source: String, arriving: String?) -> [Uniform] {
        var result = interface(of: source).uniforms
        guard let arriving else { return result }
        for uniform in interface(of: arriving).uniforms where !result.contains(where: { $0.name == uniform.name }) {
            result.append(uniform)
        }
        return result
    }

    public static func uniforms(of shader: ShaderUse) -> [Uniform] { uniforms(of: shader.source, arriving: shader.arriving) }

    /// The value a shader input has: the cabled one, else the stored one, else the source's.
    public static func value(of uniform: Uniform, stored: [String: Value], driven: [String: Value] = [:]) -> Value {
        let type = uniform.kind.portType
        return driven[uniform.name]?.coerced(to: type) ?? stored[uniform.name]?.coerced(to: type) ?? uniform.defaultValue
    }

    // MARK: Reading

    private static func read(_ source: String) -> Interface {
        var result = Interface()
        var text = blankingComments(Array(source))
        let plain = String(text)

        if let body = inputsBody(in: text) {
            result.declaresInputs = true
            var names: Set<String> = []
            var textureCount = 0
            var start = body.lowerBound
            for index in body where text[index] == ";" {
                let member = start..<index
                start = index + 1
                let declaration = String(text[member]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !declaration.isEmpty else { continue }
                guard let uniform = uniform(from: declaration) else {
                    let advice = declaration.hasPrefix("texture")
                        ? "Declare a texture without a starting value, like `texture atlas;`. Set textures in the Inspector."
                        : "Use float, float2, float3, float4, int or bool, one per line, with an optional starting value after =."
                    result.error = result.error ?? "Inputs cannot hold \"\(declaration.split(whereSeparator: endsLine).first ?? "")\". "
                        + advice
                    continue
                }
                if !names.insert(uniform.name).inserted {
                    result.error = result.error ?? "Inputs has two members named \(uniform.name)."
                    continue
                }
                if uniform.kind == .texture {
                    textureCount += 1
                    guard textureCount <= maximumTextures else {
                        result.error = "A shader can read up to \(maximumTextures) texture inputs."
                        break
                    }
                    // The constant buffer carries the slot, not a Metal texture handle.
                    // Keep the name and every source position intact.
                    if let first = member.first(where: { !text[$0].isWhitespace }) {
                        text.replaceSubrange(first..<(first + 7), with: "uint   ")
                    }
                }
                result.uniforms.append(uniform)
                // The compiler does not get the starting value.
                if let equals = member.first(where: { text[$0] == "=" }) {
                    for position in equals..<index where !endsLine(text[position]) { text[position] = " " }
                }
            }
            if result.error == nil, result.uniforms.isEmpty {
                result.error = "Inputs is empty. Give it a member, or leave the struct out."
            }
        }
        if result.error == nil, Portable.firstMatch([.boundary, .text("shader"), .spaces, .text("(")], in: plain) == nil {
            result.error = "The shader needs a function: float4 shader(Frame frame, Inputs in)."
        }
        result.animates = Portable.firstMatch([.boundary, .text("time"), .boundary], in: plain) != nil
        result.readsBehind = Portable.firstMatch([.boundary, .text("behind"), .spaces, .text("(")], in: plain) != nil
        result.readsContent = Portable.firstMatch([.boundary, .text("content"), .spaces, .text("(")], in: plain) != nil
        result.compilable = String(text)
        return result
    }

    /// Whether a character ends a line, as Metal's compiler reads it: a line feed, a
    /// carriage return, or the two together, which Swift reads as one character. Pasted
    /// code and text from the network may end lines the Windows or the old Mac way.
    private static func endsLine(_ character: Character) -> Bool {
        character == "\n" || character == "\r" || character == "\r\n"
    }

    /// The source with every comment turned into spaces, so positions and lines stay.
    private static func blankingComments(_ text: [Character]) -> [Character] {
        var result = text
        var index = 0
        while index < text.count {
            if text[index] == "/", index + 1 < text.count, text[index + 1] == "/" {
                while index < text.count, !endsLine(text[index]) {
                    result[index] = " "
                    index += 1
                }
            } else if text[index] == "/", index + 1 < text.count, text[index + 1] == "*" {
                while index < text.count, !(text[index] == "*" && index + 1 < text.count && text[index + 1] == "/") {
                    if !endsLine(text[index]) { result[index] = " " }
                    index += 1
                }
                for end in index..<min(index + 2, text.count) { result[end] = " " }
                index += 2
            } else {
                index += 1
            }
        }
        return result
    }

    /// Where the members of `struct Inputs { … }` are.
    private static func inputsBody(in text: [Character]) -> Range<Int>? {
        let plain = String(text)
        guard let match = Portable.firstMatch([.boundary, .text("struct"), .someSpaces, .text("Inputs"), .spaces, .text("{")], in: plain) else { return nil }
        let open = plain.distance(from: plain.startIndex, to: match.upperBound)
        guard let close = text[open...].firstIndex(of: "}") else { return nil }
        return open..<close
    }

    /// One member of `Inputs`: its type, its name and what follows `=`, as
    /// `^(float[234]?|int|bool|texture)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:=\s*([\s\S]+))?$` reads it.
    private static func uniform(from declaration: String) -> Uniform? {
        let scalars = Array(declaration.unicodeScalars)
        var at = 0
        func take(_ word: String) -> Bool {
            let word = Array(word.unicodeScalars)
            guard at + word.count <= scalars.count, scalars[at..<at + word.count].elementsEqual(word) else { return false }
            at += word.count
            return true
        }
        func spaces() -> Int {
            let start = at
            while at < scalars.count, Portable.isPatternSpace(scalars[at]) { at += 1 }
            return at - start
        }
        func isASCIILetter(_ s: Unicode.Scalar) -> Bool { (s >= "A" && s <= "Z") || (s >= "a" && s <= "z") }
        let typeName: String
        if take("float") {
            if at < scalars.count, ("2"..."4").contains(scalars[at]) {
                typeName = "float" + String(scalars[at])
                at += 1
            } else {
                typeName = "float"
            }
        } else if take("int") {
            typeName = "int"
        } else if take("bool") {
            typeName = "bool"
        } else if take("texture") {
            typeName = "texture"
        } else {
            return nil
        }
        guard let kind = Kind(rawValue: typeName), spaces() > 0,
              at < scalars.count, isASCIILetter(scalars[at]) || scalars[at] == "_" else { return nil }
        let nameStart = at
        while at < scalars.count, isASCIILetter(scalars[at]) || scalars[at] == "_" || ("0"..."9").contains(scalars[at]) { at += 1 }
        let name = String(String.UnicodeScalarView(scalars[nameStart..<at]))
        _ = spaces()
        var start: String?
        if at < scalars.count {
            guard scalars[at] == "=" else { return nil }
            at += 1
            _ = spaces()
            guard at < scalars.count else { return nil }
            start = String(String.UnicodeScalarView(scalars[at...]))
        }
        guard let value = startingValue(start, as: kind) else { return nil }
        return Uniform(name: name, kind: kind, defaultValue: value)
    }

    /// The value written after `=`: a number, true or false, or `floatN(…)`.
    private static func startingValue(_ text: String?, as kind: Kind) -> Value? {
        func number(_ text: String) -> Double? {
            var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasSuffix("f") || trimmed.hasSuffix("F") { trimmed.removeLast() }
            guard let value = Double(trimmed), value.isFinite else { return nil }
            return value
        }
        var parts: [Double] = []
        if let text {
            var inner = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let open = inner.firstIndex(of: "("), inner.hasSuffix(")") {
                guard Kind(rawValue: String(inner[..<open]).trimmingCharacters(in: .whitespaces)) != nil else { return nil }
                inner = String(inner[inner.index(after: open)..<inner.index(before: inner.endIndex)])
            }
            if kind == .bool, inner == "true" || inner == "false" { return .bool(inner == "true") }
            for piece in inner.split(separator: ",") {
                guard let value = number(String(piece)) else { return nil }
                parts.append(value)
            }
            guard !parts.isEmpty else { return nil }
        }
        func part(_ index: Int, or fallback: Double) -> Double {
            if parts.count == 1 { return parts[0] }
            return index < parts.count ? parts[index] : fallback
        }
        switch kind {
        case .texture: return text == nil ? .text("") : nil
        case .float: return .number(part(0, or: 0))
        case .int: return .number(part(0, or: 0).rounded())
        case .bool: return .bool(part(0, or: 0) != 0)
        case .float2: return .point(Point2(x: part(0, or: 0), y: part(1, or: 0)))
        case .float3, .float4:
            if parts.isEmpty { return .color(.white) }
            return .color(ColorValue(
                red: part(0, or: 0), green: part(1, or: 0), blue: part(2, or: 0),
                alpha: kind == .float3 || parts.count < 4 ? 1 : parts[3]
            ))
        }
    }
}
