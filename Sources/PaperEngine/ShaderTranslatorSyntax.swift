// The first half of `ShaderTranslator`: the Metal source as tokens, and the tokens as a tree.
// Only the dialect shader views are written in: no templates, pointers, references or
// textures of their own. What is not understood is a `ShaderTranslator.Problem` naming the
// line, phrased for the person who wrote the shader.
//
// Standard library only, so it builds for WebAssembly with the rest of the engine.

extension ShaderTranslator {
    // MARK: Tokens

    struct Token: Equatable {
        enum Kind: Equatable { case identifier, number, punctuation, end }
        var kind: Kind
        var text: String
        var line: Int
    }

    /// A number as written, and what it is.
    struct Number: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case int, uint, float }
        var kind: Kind
        /// The digits, without a suffix (`1.5f` is `1.5`, `3u` is `3`).
        var digits: String
        var value: Double
    }

    static func fail(_ line: Int, _ message: String) -> Problem { Problem(line: line, message: message) }

    struct Lexer {
        private let characters: [Character]
        private var index = 0
        private var line = 1
        private var atLineStart = true
        private(set) var tokens: [Token] = []
        /// Object-like macros: `#define NAME tokens`.
        private var macros: [String: [Token]] = [:]

        init(_ source: String) { characters = Array(source) }

        private static let punctuation: [String] = [
            "<<=", ">>=", "...", "::", "->", "++", "--", "<<", ">>", "<=", ">=", "==", "!=", "&&", "||",
            "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=",
            "{", "}", "(", ")", "[", "]", ";", ",", ".", "?", ":", "=", "+", "-", "*", "/", "%",
            "<", ">", "!", "~", "&", "|", "^", "#",
        ]

        static func endsLine(_ character: Character) -> Bool {
            character == "\n" || character == "\r" || character == "\r\n"
        }

        private func peek(_ offset: Int = 0) -> Character? {
            index + offset < characters.count ? characters[index + offset] : nil
        }

        static func isIdentifierStart(_ c: Character) -> Bool { c == "_" || (c.isASCII && c.isLetter) }
        static func isIdentifierPart(_ c: Character) -> Bool { c == "_" || (c.isASCII && (c.isLetter || c.isNumber)) }
        static func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }
        static func isHexDigit(_ c: Character) -> Bool { c.isHexDigit && c.isASCII }

        mutating func run() throws(Problem) -> [Token] {
            var raw: [Token] = []
            while index < characters.count {
                let c = characters[index]
                if Self.endsLine(c) {
                    line += 1
                    index += 1
                    atLineStart = true
                    continue
                }
                if c == " " || c == "\t" || c == "\u{0B}" || c == "\u{0C}" {
                    index += 1
                    continue
                }
                if c == "/", peek(1) == "/" {
                    while let next = peek(), !Self.endsLine(next) { index += 1 }
                    continue
                }
                if c == "/", peek(1) == "*" {
                    index += 2
                    while index < characters.count, !(characters[index] == "*" && peek(1) == "/") {
                        if Self.endsLine(characters[index]) { line += 1 }
                        index += 1
                    }
                    index += 2
                    continue
                }
                if c == "#", atLineStart {
                    try directive(into: &raw)
                    continue
                }
                atLineStart = false
                if c == "\"" || c == "'" {
                    throw fail(line, "Text in quotes is not part of a shader.")
                }
                if Self.isIdentifierStart(c) {
                    var text = ""
                    while let next = peek(), Self.isIdentifierPart(next) {
                        text.append(next)
                        index += 1
                    }
                    raw.append(Token(kind: .identifier, text: text, line: line))
                    continue
                }
                if Self.isDigit(c) || (c == "." && peek(1).map(Self.isDigit) == true) {
                    raw.append(Token(kind: .number, text: number(), line: line))
                    continue
                }
                var matched = false
                for symbol in Self.punctuation where matches(symbol) {
                    raw.append(Token(kind: .punctuation, text: symbol, line: line))
                    index += symbol.count
                    matched = true
                    break
                }
                if !matched { throw fail(line, "The character \(c) is not understood here.") }
            }
            tokens = try expand(raw)
            tokens.append(Token(kind: .end, text: "", line: line))
            return tokens
        }

        private func matches(_ symbol: String) -> Bool {
            var offset = 0
            for character in symbol {
                guard peek(offset) == character else { return false }
                offset += 1
            }
            return true
        }

        private mutating func number() -> String {
            var text = ""
            func take() {
                text.append(characters[index])
                index += 1
            }
            if peek() == "0", peek(1) == "x" || peek(1) == "X" {
                take(); take()
                while let next = peek(), Self.isHexDigit(next) || next == "." || next == "p" || next == "P" { take() }
            } else {
                while let next = peek(), Self.isDigit(next) || next == "." { take() }
                if let e = peek(), e == "e" || e == "E" {
                    if let after = peek(1), Self.isDigit(after) { take() } else if let sign = peek(1), sign == "+" || sign == "-", peek(2).map(Self.isDigit) == true {
                        take(); take()
                    }
                    while let next = peek(), Self.isDigit(next) { take() }
                }
            }
            while let next = peek(), "fFhHuUlL".contains(next) { take() }
            return text
        }

        /// A line starting with `#`: `#include` and `#pragma` are passed over, `#define NAME …`
        /// is remembered, anything else is refused.
        private mutating func directive(into raw: inout [Token]) throws(Problem) {
            let start = line
            var text = ""
            index += 1
            while index < characters.count {
                let c = characters[index]
                if c == "\\", index + 1 < characters.count, Self.endsLine(characters[index + 1]) {
                    index += 2
                    line += 1
                    text.append(" ")
                    continue
                }
                if Self.endsLine(c) { break }
                text.append(c)
                index += 1
            }
            let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = words.first else { return }
            switch first {
            case "include", "pragma":
                return
            case "define":
                guard words.count >= 2 else { throw fail(start, "#define needs a name.") }
                let rest = text.drop(while: { $0 == " " || $0 == "\t" }).dropFirst("define".count)
                    .drop(while: { $0 == " " || $0 == "\t" })
                let name = String(rest.prefix(while: Self.isIdentifierPart))
                let body = rest.dropFirst(name.count)
                if body.first == "(" { throw fail(start, "#define with arguments is not supported in the web preview. Write a function instead.") }
                var lexer = Lexer(String(body))
                var tokens = try lexer.run()
                tokens.removeLast()
                macros[name] = tokens.map { Token(kind: $0.kind, text: $0.text, line: start) }
                raw.append(Token(kind: .punctuation, text: "#define", line: start))
                raw.append(Token(kind: .identifier, text: name, line: start))
            case "undef":
                if words.count >= 2 {
                    raw.append(Token(kind: .punctuation, text: "#undef", line: start))
                    raw.append(Token(kind: .identifier, text: String(words[1]), line: start))
                }
            default:
                throw fail(start, "#\(first) is not supported in the web preview.")
            }
        }

        /// Puts each macro's tokens where its name is used, after its `#define`.
        private func expand(_ raw: [Token]) throws(Problem) -> [Token] {
            var defined: [String: [Token]] = [:]
            var result: [Token] = []
            var position = 0
            func substitute(_ token: Token, depth: Int, into result: inout [Token]) throws(Problem) {
                guard token.kind == .identifier, let body = defined[token.text] else {
                    result.append(token)
                    return
                }
                if depth > 32 { throw fail(token.line, "\(token.text) is defined in terms of itself.") }
                for part in body {
                    try substitute(Token(kind: part.kind, text: part.text, line: token.line), depth: depth + 1, into: &result)
                }
            }
            while position < raw.count {
                let token = raw[position]
                if token.kind == .punctuation, token.text == "#define", position + 1 < raw.count {
                    let name = raw[position + 1].text
                    defined[name] = macros[name] ?? []
                    position += 2
                    continue
                }
                if token.kind == .punctuation, token.text == "#undef", position + 1 < raw.count {
                    defined[raw[position + 1].text] = nil
                    position += 2
                    continue
                }
                try substitute(token, depth: 0, into: &result)
                position += 1
            }
            return result
        }
    }

    static func parseNumber(_ text: String, line: Int) throws(Problem) -> Number {
        var digits = Substring(text)
        var unsigned = false
        var floatSuffix = false
        while let last = digits.last, "fFhHuUlL".contains(last) {
            if last == "u" || last == "U" { unsigned = true }
            if "fFhH".contains(last), !digits.hasPrefix("0x"), !digits.hasPrefix("0X") { floatSuffix = true }
            if "fFhH".contains(last), digits.hasPrefix("0x") || digits.hasPrefix("0X") { break }
            digits = digits.dropLast()
        }
        let plain = String(digits)
        if plain.hasPrefix("0x") || plain.hasPrefix("0X") {
            let hex = plain.dropFirst(2)
            if hex.contains(".") || hex.contains("p") || hex.contains("P") {
                throw fail(line, "Hexadecimal fractions like \(text) are not supported in the web preview.")
            }
            guard let value = UInt64(hex, radix: 16) else { throw fail(line, "\(text) is not a number.") }
            return Number(kind: unsigned ? .uint : .int, digits: plain, value: Double(value))
        }
        let isFloat = floatSuffix || plain.contains(".") || plain.contains("e") || plain.contains("E")
        guard let value = Double(plain.hasSuffix(".") ? plain + "0" : (plain.hasPrefix(".") ? "0" + plain : plain)) else {
            throw fail(line, "\(text) is not a number.")
        }
        if isFloat { return Number(kind: .float, digits: plain, value: value) }
        // A whole number written with a leading 0 is octal in C, and in GLSL.
        if plain.count > 1, plain.hasPrefix("0") {
            guard let octal = UInt64(plain.dropFirst(), radix: 8) else { throw fail(line, "\(text) is not a number.") }
            return Number(kind: unsigned ? .uint : .int, digits: plain, value: Double(octal))
        }
        return Number(kind: unsigned ? .uint : .int, digits: plain, value: value)
    }

    // MARK: The tree

    struct TypeName: Equatable {
        var name: String
        var line: Int
    }

    final class Expr {
        indirect enum Kind {
            case number(Number)
            case boolean(Bool)
            case name(String)
            /// A function, or a type made from values (`float2(1, 2)`, `float2{1, 2}`).
            case call(String, [Expr])
            case member(Expr, String)
            case index(Expr, Expr)
            case unary(String, Expr)
            case postfix(String, Expr)
            case binary(String, Expr, Expr)
            case assign(String, Expr, Expr)
            case ternary(Expr, Expr, Expr)
            case cast(TypeName, Expr)
            /// `{ a, b }`, whose type is the one it initializes.
            case list([Expr])
            case comma(Expr, Expr)
        }

        let kind: Kind
        let line: Int
        init(_ kind: Kind, _ line: Int) {
            self.kind = kind
            self.line = line
        }
    }

    struct Declarator {
        var name: String
        var arraySize: Expr??
        var initializer: Expr?
        var line: Int
    }

    struct Declaration {
        var type: TypeName
        var declarators: [Declarator]
        var isConstant: Bool
        var line: Int
    }

    final class Stmt {
        indirect enum Kind {
            case block([Stmt])
            case declaration(Declaration)
            case expression(Expr)
            case ifElse(Expr, Stmt, Stmt?)
            case forLoop(Stmt?, Expr?, Expr?, Stmt)
            case whileLoop(Expr, Stmt)
            case doWhile(Stmt, Expr)
            case returns(Expr?)
            case breaks
            case continues
            case discard
            case switchCase(Expr, [Stmt])
            /// `case value:`, or `default:` when nil.
            case label(Expr?)
            case empty
        }

        let kind: Kind
        let line: Int
        init(_ kind: Kind, _ line: Int) {
            self.kind = kind
            self.line = line
        }
    }

    struct Parameter {
        var type: TypeName
        var name: String
        var arraySize: Expr?
        var line: Int
    }

    struct Function {
        var returnType: TypeName
        var name: String
        var parameters: [Parameter]
        var body: [Stmt]?
        var line: Int
    }

    struct Structure {
        var name: String
        var members: [(type: TypeName, name: String, arraySize: Expr?, line: Int)]
        var line: Int
    }

    enum TopLevel {
        case structure(Structure)
        case function(Function)
        case global(Declaration)
    }

    // MARK: Parsing

    /// Every type a shader can name, Metal's spelling.
    static func isBuiltinType(_ name: String) -> Bool { builtinType(name) != nil }

    struct Parser {
        private var tokens: [Token]
        private var position = 0
        /// Names that are types: built in, and every `struct` the source declares.
        private var structNames: Set<String>

        init(_ tokens: [Token]) {
            self.tokens = tokens
            var names: Set<String> = ["Frame", "Inputs"]
            for index in tokens.indices.dropLast() where tokens[index].text == "struct" && tokens[index + 1].kind == .identifier {
                names.insert(tokens[index + 1].text)
            }
            structNames = names
            // `metal::max` and `precise::sin` are `max` and `sin`.
            var stripped: [Token] = []
            var index = 0
            while index < tokens.count {
                if tokens[index].kind == .identifier, ["metal", "precise", "fast"].contains(tokens[index].text),
                   index + 1 < tokens.count, tokens[index + 1].text == "::" {
                    index += 2
                    continue
                }
                stripped.append(tokens[index])
                index += 1
            }
            self.tokens = stripped
        }

        private var current: Token { tokens[position] }
        private func peek(_ offset: Int = 1) -> Token { tokens[min(position + offset, tokens.count - 1)] }

        @discardableResult
        private mutating func advance() -> Token {
            let token = tokens[position]
            if position < tokens.count - 1 { position += 1 }
            return token
        }

        private func at(_ text: String) -> Bool { current.kind != .end && current.text == text && current.kind != .number }

        private mutating func accept(_ text: String) -> Bool {
            if at(text) {
                advance()
                return true
            }
            return false
        }

        private mutating func expect(_ text: String, _ what: String? = nil) throws(Problem) {
            guard accept(text) else {
                let found = current.kind == .end ? "the end" : "\"\(current.text)\""
                throw fail(current.kind == .end ? lastLine : current.line, "Expected \(what ?? "\"\(text)\"") but found \(found).")
            }
        }

        private var lastLine: Int { tokens[max(0, min(position, tokens.count - 1) - (current.kind == .end ? 1 : 0))].line }

        private mutating func identifier(_ what: String) throws(Problem) -> String {
            guard current.kind == .identifier else {
                throw fail(current.line, "Expected \(what) but found \(current.kind == .end ? "the end" : "\"\(current.text)\"").")
            }
            return advance().text
        }

        static let qualifiers: Set<String> = ["static", "inline", "constexpr", "const", "constant", "thread", "volatile", "restrict", "signed"]
        static let refused: [String: String] = [
            "template": "templates are not supported in the web preview",
            "typename": "templates are not supported in the web preview",
            "class": "classes are not supported in the web preview",
            "union": "unions are not supported in the web preview",
            "enum": "enums are not supported in the web preview; use int constants",
            "namespace": "namespaces are not supported in the web preview",
            "typedef": "typedef is not supported in the web preview; write the type out",
            "goto": "goto is not supported in the web preview",
            "sizeof": "sizeof is not supported in the web preview",
            "operator": "operators of your own are not supported in the web preview",
            "device": "device memory (pointers and buffers) is not part of a shader view",
            "threadgroup": "threadgroup memory is not part of a shader view",
            "kernel": "the shader is one function, float4 shader(Frame frame, Inputs in)",
            "vertex": "the shader is one function, float4 shader(Frame frame, Inputs in)",
            "fragment": "the shader is one function, float4 shader(Frame frame, Inputs in)",
            "new": "new and delete are not part of a shader",
            "delete": "new and delete are not part of a shader",
            "this": "this is not part of a shader",
            "virtual": "classes are not supported in the web preview",
            "auto&": "references are not supported in the web preview",
        ]

        private func refuse(_ token: Token) throws(Problem) {
            if token.kind == .identifier, let reason = Self.refused[token.text] {
                throw fail(token.line, capitalized(reason) + ".")
            }
            if token.kind == .identifier, ShaderTranslator.textureTypeNames.contains(token.text) {
                throw fail(token.line, "\(token.text) is not supported in the web preview: read pictures with content(frame, point) and behind(frame, point).")
            }
        }

        private func isTypeName(_ text: String) -> Bool {
            text == "auto" || text == "unsigned" || structNames.contains(text) || ShaderTranslator.isBuiltinType(text)
        }

        /// Whether a declaration starts here: qualifiers, then a type, then a name.
        private func startsDeclaration() -> Bool {
            var offset = 0
            while Self.qualifiers.contains(peek(offset).text), peek(offset).kind == .identifier { offset += 1 }
            let type = peek(offset)
            guard type.kind == .identifier else { return false }
            if ShaderTranslator.textureTypeNames.contains(type.text) { return true }
            guard isTypeName(type.text) else { return offset > 0 }
            if type.text == "unsigned" {
                if peek(offset + 1).text == "int" { offset += 1 }
            }
            let next = peek(offset + 1)
            return next.kind == .identifier || next.text == "*" || next.text == "&" || next.text == "<" || offset > 0
        }

        mutating func program() throws(Problem) -> [TopLevel] {
            var items: [TopLevel] = []
            while current.kind != .end {
                if accept(";") { continue }
                try refuse(current)
                if at("[") && peek().text == "[" { throw fail(current.line, "Attributes ([[ … ]]) are not supported in the web preview.") }
                if at("using") {
                    let line = advance().line
                    if accept("namespace"), current.text == "metal" {
                        advance()
                        try expect(";")
                        continue
                    }
                    throw fail(line, "using is not supported in the web preview, except using namespace metal.")
                }
                if at("struct") {
                    items.append(.structure(try structure()))
                    continue
                }
                guard startsDeclaration() else {
                    throw fail(current.line, "Expected a function, a struct or a constant but found \"\(current.text)\".")
                }
                let start = position
                let (type, constant) = try typeName()
                let nameToken = current
                _ = try identifier("a name")
                if at("(") {
                    items.append(.function(try function(returning: type, name: nameToken.text, line: nameToken.line)))
                } else {
                    position = start
                    let declaration = try declaration()
                    try expect(";")
                    items.append(.global(Declaration(type: declaration.type, declarators: declaration.declarators,
                                                     isConstant: constant || declaration.isConstant, line: declaration.line)))
                }
            }
            return items
        }

        private mutating func structure() throws(Problem) -> Structure {
            let line = advance().line
            let name = try identifier("the struct's name")
            if at("<") { throw fail(current.line, "Templates are not supported in the web preview.") }
            if at(":") { throw fail(current.line, "A struct cannot inherit from another in the web preview.") }
            try expect("{")
            var members: [(type: TypeName, name: String, arraySize: Expr?, line: Int)] = []
            while !at("}") {
                if current.kind == .end { throw fail(line, "The struct \(name) is not closed with }.") }
                if accept(";") { continue }
                try refuse(current)
                let (type, _) = try typeName()
                repeat {
                    let memberLine = current.line
                    let member = try identifier("a member name")
                    if at("(") { throw fail(memberLine, "Functions inside a struct are not supported in the web preview.") }
                    var size: Expr?
                    if accept("[") {
                        size = try expression()
                        try expect("]")
                    }
                    if at("=") || at("{") {
                        throw fail(memberLine, "A struct member cannot have a starting value in the web preview (only Inputs can).")
                    }
                    members.append((type, member, size, memberLine))
                } while accept(",")
                try expect(";")
            }
            try expect("}")
            if current.kind == .identifier { throw fail(current.line, "Declare a variable of struct \(name) on a line of its own.") }
            try expect(";")
            return Structure(name: name, members: members, line: line)
        }

        /// Qualifiers and a type. Returns whether it was marked constant.
        private mutating func typeName() throws(Problem) -> (TypeName, Bool) {
            var constant = false
            while current.kind == .identifier, Self.qualifiers.contains(current.text) {
                if ["const", "constant", "constexpr"].contains(current.text) { constant = true }
                advance()
            }
            try refuse(current)
            let token = current
            guard token.kind == .identifier else { throw fail(token.line, "Expected a type but found \"\(token.text)\".") }
            advance()
            var name = token.text
            if name == "unsigned" {
                name = "uint"
                if at("int") { advance() }
            }
            if !isTypeName(name) { throw fail(token.line, "\(token.text) is not a type the web preview knows.") }
            if at("<") { throw fail(current.line, "Templates are not supported in the web preview.") }
            if at("*") { throw fail(current.line, "Pointers are not supported in the web preview.") }
            if at("&") || at("&&") { throw fail(current.line, "References (&) are not supported in the web preview. Return the value instead.") }
            while current.kind == .identifier, Self.qualifiers.contains(current.text) {
                if current.text == "const" { constant = true }
                advance()
            }
            if at("*") { throw fail(current.line, "Pointers are not supported in the web preview.") }
            if at("&") || at("&&") { throw fail(current.line, "References (&) are not supported in the web preview. Return the value instead.") }
            return (TypeName(name: name, line: token.line), constant)
        }

        private mutating func function(returning type: TypeName, name: String, line: Int) throws(Problem) -> Function {
            try expect("(")
            var parameters: [Parameter] = []
            if at("void"), peek().text == ")" { advance() }
            if !at(")") {
                repeat {
                    if at("...") { throw fail(current.line, "A function cannot take any number of values in the web preview.") }
                    let (parameterType, _) = try typeName()
                    let parameterLine = current.line
                    var parameterName = "tango_unnamed\(parameters.count)"
                    if current.kind == .identifier { parameterName = advance().text }
                    var size: Expr?
                    if accept("[") {
                        size = try expression()
                        try expect("]")
                    }
                    if at("[") { throw fail(current.line, "Attributes ([[ … ]]) are not supported in the web preview.") }
                    if at("=") { throw fail(current.line, "Default values for a function's parameters are not supported in the web preview.") }
                    parameters.append(Parameter(type: parameterType, name: parameterName, arraySize: size, line: parameterLine))
                } while accept(",")
            }
            try expect(")")
            if at("[") { throw fail(current.line, "Attributes ([[ … ]]) are not supported in the web preview.") }
            while at("const") || at("noexcept") { advance() }
            if accept(";") { return Function(returnType: type, name: name, parameters: parameters, body: nil, line: line) }
            guard at("{") else { throw fail(current.line, "Expected the function's body, in { }.") }
            let body = try block()
            return Function(returnType: type, name: name, parameters: parameters, body: body, line: line)
        }

        private mutating func block() throws(Problem) -> [Stmt] {
            let line = current.line
            try expect("{")
            var statements: [Stmt] = []
            while !at("}") {
                if current.kind == .end { throw fail(line, "This { is never closed.") }
                statements.append(try statement())
            }
            advance()
            return statements
        }

        private mutating func declaration() throws(Problem) -> Declaration {
            let line = current.line
            let (type, constant) = try typeName()
            var declarators: [Declarator] = []
            repeat {
                let nameLine = current.line
                let name = try identifier("a name")
                var size: Expr??
                if accept("[") {
                    if accept("]") {
                        size = .some(nil)
                    } else {
                        size = .some(try expression())
                        try expect("]")
                    }
                    if at("[") { throw fail(current.line, "Arrays of arrays are not supported in the web preview.") }
                }
                var initializer: Expr?
                if accept("=") {
                    initializer = try initializerExpression()
                } else if at("{") {
                    initializer = try initializerExpression()
                } else if at("(") {
                    // `float x(1.0);` is `float x = float(1.0);`.
                    let open = advance().line
                    var arguments: [Expr] = []
                    if !at(")") {
                        repeat { arguments.append(try assignment()) } while accept(",")
                    }
                    try expect(")")
                    initializer = Expr(.call(type.name, arguments), open)
                }
                declarators.append(Declarator(name: name, arraySize: size, initializer: initializer, line: nameLine))
            } while accept(",")
            return Declaration(type: type, declarators: declarators, isConstant: constant, line: line)
        }

        private mutating func initializerExpression() throws(Problem) -> Expr {
            if at("{") {
                let line = advance().line
                var items: [Expr] = []
                while !at("}") {
                    items.append(try initializerExpression())
                    if !accept(",") { break }
                }
                try expect("}")
                return Expr(.list(items), line)
            }
            return try assignment()
        }

        private mutating func statement() throws(Problem) -> Stmt {
            let token = current
            let line = token.line
            try refuse(token)
            if at("{") { return Stmt(.block(try block()), line) }
            if accept(";") { return Stmt(.empty, line) }
            if token.kind == .identifier {
                switch token.text {
                case "if":
                    advance()
                    try expect("(")
                    let condition = try expression()
                    try expect(")")
                    let then = try statement()
                    let otherwise = accept("else") ? try statement() : nil
                    return Stmt(.ifElse(condition, then, otherwise), line)
                case "for":
                    advance()
                    try expect("(")
                    var initial: Stmt?
                    if !at(";") {
                        if startsDeclaration() {
                            initial = Stmt(.declaration(try declaration()), current.line)
                        } else {
                            initial = Stmt(.expression(try expression()), current.line)
                        }
                    }
                    try expect(";")
                    let condition = at(";") ? nil : try expression()
                    try expect(";")
                    let step = at(")") ? nil : try expression()
                    try expect(")")
                    return Stmt(.forLoop(initial, condition, step, try statement()), line)
                case "while":
                    advance()
                    try expect("(")
                    let condition = try expression()
                    try expect(")")
                    return Stmt(.whileLoop(condition, try statement()), line)
                case "do":
                    advance()
                    let body = try statement()
                    try expect("while")
                    try expect("(")
                    let condition = try expression()
                    try expect(")")
                    try expect(";")
                    return Stmt(.doWhile(body, condition), line)
                case "return":
                    advance()
                    if accept(";") { return Stmt(.returns(nil), line) }
                    let value = at("{") ? try initializerExpression() : try expression()
                    try expect(";")
                    return Stmt(.returns(value), line)
                case "break":
                    advance()
                    try expect(";")
                    return Stmt(.breaks, line)
                case "continue":
                    advance()
                    try expect(";")
                    return Stmt(.continues, line)
                case "discard_fragment":
                    advance()
                    try expect("(")
                    try expect(")")
                    try expect(";")
                    return Stmt(.discard, line)
                case "switch":
                    advance()
                    try expect("(")
                    let subject = try expression()
                    try expect(")")
                    let open = current.line
                    try expect("{")
                    var body: [Stmt] = []
                    while !at("}") {
                        if current.kind == .end { throw fail(open, "This { is never closed.") }
                        if at("case") {
                            let caseLine = advance().line
                            let value = try conditional()
                            try expect(":")
                            body.append(Stmt(.label(value), caseLine))
                        } else if at("default") {
                            let caseLine = advance().line
                            try expect(":")
                            body.append(Stmt(.label(nil), caseLine))
                        } else {
                            body.append(try statement())
                        }
                    }
                    advance()
                    return Stmt(.switchCase(subject, body), line)
                case "struct":
                    throw fail(line, "Declare structs outside functions in the web preview.")
                case "using":
                    throw fail(line, "using is not supported in the web preview, except using namespace metal at the top.")
                default:
                    break
                }
                if peek().text == ":", peek().kind == .punctuation, !isTypeName(token.text) {
                    throw fail(line, "Labels and goto are not supported in the web preview.")
                }
            }
            if startsDeclaration() {
                let declaration = try declaration()
                try expect(";")
                return Stmt(.declaration(declaration), line)
            }
            let value = try expression()
            try expect(";")
            return Stmt(.expression(value), line)
        }

        // Expressions, from the loosest binding to the tightest.

        mutating func expression() throws(Problem) -> Expr {
            var value = try assignment()
            while at(",") {
                let line = advance().line
                value = Expr(.comma(value, try assignment()), line)
            }
            return value
        }

        private static let assignments: Set<String> = ["=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]

        private mutating func assignment() throws(Problem) -> Expr {
            let target = try conditional()
            if current.kind == .punctuation, Self.assignments.contains(current.text) {
                let token = advance()
                let value = at("{") ? try initializerExpression() : try assignment()
                return Expr(.assign(token.text, target, value), token.line)
            }
            return target
        }

        private mutating func conditional() throws(Problem) -> Expr {
            let condition = try binary(0)
            if at("?") {
                let line = advance().line
                let then = try expression()
                try expect(":")
                let otherwise = try assignment()
                return Expr(.ternary(condition, then, otherwise), line)
            }
            return condition
        }

        private static let levels: [Set<String>] = [
            ["||"], ["&&"], ["|"], ["^"], ["&"], ["==", "!="], ["<", ">", "<=", ">="], ["<<", ">>"], ["+", "-"], ["*", "/", "%"],
        ]

        private mutating func binary(_ level: Int) throws(Problem) -> Expr {
            guard level < Self.levels.count else { return try unary() }
            var left = try binary(level + 1)
            while current.kind == .punctuation, Self.levels[level].contains(current.text) {
                let token = advance()
                let right = try binary(level + 1)
                left = Expr(.binary(token.text, left, right), token.line)
            }
            return left
        }

        private mutating func unary() throws(Problem) -> Expr {
            let token = current
            if token.kind == .punctuation, ["-", "+", "!", "~", "++", "--"].contains(token.text) {
                advance()
                return Expr(.unary(token.text, try unary()), token.line)
            }
            if token.kind == .punctuation, token.text == "&" || token.text == "*" {
                throw fail(token.line, "Pointers are not supported in the web preview.")
            }
            // `(float)x` and `(float2){ … }`.
            if at("("), peek().kind == .identifier, isTypeName(peek().text), peek(2).text == ")" {
                advance()
                let (type, _) = try typeName()
                try expect(")")
                if at("{") {
                    let list = try initializerExpression()
                    guard case .list(let items) = list.kind else { return list }
                    return try postfix(Expr(.call(type.name, items), token.line))
                }
                return Expr(.cast(type, try unary()), token.line)
            }
            return try postfix(try primary())
        }

        private mutating func postfix(_ start: Expr) throws(Problem) -> Expr {
            var value = start
            while true {
                if at("[") {
                    let line = advance().line
                    if at("[") { throw fail(line, "Attributes ([[ … ]]) are not supported in the web preview.") }
                    let index = try expression()
                    try expect("]")
                    value = Expr(.index(value, index), line)
                } else if at(".") {
                    let line = advance().line
                    let member = try identifier("a member name")
                    if at("(") { throw fail(line, "Methods (\(member)(…)) are not supported in the web preview.") }
                    value = Expr(.member(value, member), line)
                } else if at("->") {
                    throw fail(current.line, "Pointers are not supported in the web preview.")
                } else if at("++") || at("--") {
                    let token = advance()
                    value = Expr(.postfix(token.text, value), token.line)
                } else if at("(") {
                    throw fail(current.line, "Only a function can be called by its name.")
                } else {
                    return value
                }
            }
        }

        private mutating func arguments() throws(Problem) -> [Expr] {
            var items: [Expr] = []
            if !at(")") {
                repeat { items.append(at("{") ? try initializerExpression() : try assignment()) } while accept(",")
            }
            try expect(")")
            return items
        }

        private mutating func primary() throws(Problem) -> Expr {
            let token = current
            switch token.kind {
            case .end:
                throw fail(lastLine, "The shader ends in the middle of an expression.")
            case .number:
                advance()
                return Expr(.number(try ShaderTranslator.parseNumber(token.text, line: token.line)), token.line)
            case .punctuation:
                if accept("(") {
                    let inner = try expression()
                    try expect(")")
                    return inner
                }
                if at("{") { return try initializerExpression() }
                if at("[") { throw fail(token.line, "Lambdas and attributes are not supported in the web preview.") }
                throw fail(token.line, "Expected a value but found \"\(token.text)\".")
            case .identifier:
                try refuse(token)
                advance()
                if token.text == "true" || token.text == "false" { return Expr(.boolean(token.text == "true"), token.line) }
                if ["static_cast", "reinterpret_cast", "const_cast", "as_type", "bit_cast"].contains(token.text) {
                    guard token.text == "static_cast" else {
                        throw fail(token.line, "\(token.text) is not supported in the web preview.")
                    }
                    try expect("<")
                    let (type, _) = try typeName()
                    try expect(">")
                    try expect("(")
                    let value = try expression()
                    try expect(")")
                    return Expr(.cast(type, value), token.line)
                }
                if at("<"), ["array", "vec", "matrix", "packed_vec", "atomic", "simd"].contains(token.text) || token.text.hasSuffix("_cast") {
                    throw fail(token.line, "Templates are not supported in the web preview.")
                }
                if at("(") {
                    advance()
                    return Expr(.call(token.text == "unsigned" ? "uint" : token.text, try arguments()), token.line)
                }
                if at("{"), isTypeName(token.text) {
                    let list = try initializerExpression()
                    guard case .list(let items) = list.kind else { return list }
                    return Expr(.call(token.text, items), token.line)
                }
                if isTypeName(token.text) {
                    throw fail(token.line, "\(token.text) is a type; give it values, as in \(token.text)(…).")
                }
                return Expr(.name(token.text), token.line)
            }
        }
    }
}

private func capitalized(_ text: String) -> String {
    guard let first = text.first else { return text }
    return first.uppercased() + text.dropFirst()
}
