import Foundation

/// Text put into an HTML page the app writes: the preview catalog's index and a shared
/// prototype's page (`SharePage`).
nonisolated enum HTMLText {
    /// `text` safe as an element's text or a quoted attribute's value.
    static func escaped(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text.unicodeScalars {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.unicodeScalars.append(character)
            }
        }
        return out
    }

    /// JSON text made safe inside `<script type="application/json">`: no `<` (so no
    /// `</script>` and no `<!--`), no `>` or `&`, and no U+2028 or U+2029, each written as a
    /// JSON `\u` escape. Only valid where the characters are inside JSON strings, which is
    /// the only place JSON has them.
    static func scriptSafeJSON(_ json: Data) -> Data {
        guard json.contains(where: { $0 == 0x3C || $0 == 0x3E || $0 == 0x26 || $0 == 0xE2 }) else { return json }
        var out = Data()
        out.reserveCapacity(json.count + 64)
        let bytes = [UInt8](json)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x3C: out.append(contentsOf: Array(#"\u003c"#.utf8))
            case 0x3E: out.append(contentsOf: Array(#"\u003e"#.utf8))
            case 0x26: out.append(contentsOf: Array(#"\u0026"#.utf8))
            // U+2028 and U+2029 are E2 80 A8 and E2 80 A9 in UTF-8.
            case 0xE2 where index + 2 < bytes.count && bytes[index + 1] == 0x80 && (bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9):
                out.append(contentsOf: Array((bytes[index + 2] == 0xA8 ? #"\u2028"# : #"\u2029"#).utf8))
                index += 2
            default: out.append(byte)
            }
            index += 1
        }
        return out
    }

    /// JavaScript source made safe inside an inline `<script>`: `</script` and `<!--` cannot
    /// appear. Both are rewritten with a backslash, which leaves a string, a template or a
    /// regular expression meaning the same (`<\/script`, `<\!--`); in code outside those
    /// neither sequence is valid JavaScript to begin with.
    static func scriptSafeJavaScript(_ source: String) -> String {
        guard source.contains("</") || source.contains("<!--") else { return source }
        var result = ""
        var rest = Substring(source.replacingOccurrences(of: "<!--", with: "<\\!--"))
        while let range = rest.range(of: "</script", options: .caseInsensitive) {
            result += rest[..<range.lowerBound]
            result += "<\\/" + rest[rest.index(range.lowerBound, offsetBy: 2)..<range.upperBound]
            rest = rest[range.upperBound...]
        }
        return result + rest
    }
}
