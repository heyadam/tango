// The second half of `ShaderTranslator`: the tree, with every expression's type worked out,
// written as GLSL. Metal converts between number types where C++ would; GLSL ES 3.00
// converts nothing, so each place Metal converts gets a constructor (`float(i)`) or, for a
// number written in the source, the other kind of number (`1` becomes `1.0`).

extension ShaderTranslator {
    enum Scalar: Hashable, Sendable { case bool, int, uint, float }

    indirect enum GType: Hashable, Sendable {
        case void
        case scalar(Scalar)
        case vector(Scalar, Int)
        /// Columns, then rows, as both Metal (`float3x2`) and GLSL (`mat3x2`) count them.
        case matrix(Int, Int)
        case structure(String)
        /// An element type and the size as GLSL writes it.
        case array(GType, String)

        static let float = GType.scalar(.float)
        static let int = GType.scalar(.int)
        static let bool = GType.scalar(.bool)

        var scalar: Scalar? {
            switch self {
            case .scalar(let s), .vector(let s, _): s
            case .matrix: .float
            default: nil
            }
        }

        /// How many components: 1 for a scalar.
        var width: Int? {
            switch self {
            case .scalar: 1
            case .vector(_, let n): n
            default: nil
            }
        }

        var isNumeric: Bool { width != nil }
    }

    /// A type Metal names, as the translation has it.
    static func builtinType(_ name: String) -> GType? {
        switch name {
        case "void": return .void
        case "bool": return .bool
        case "int", "short", "int32_t", "int16_t": return .int
        case "uint", "ushort", "uint32_t", "uint16_t": return .scalar(.uint)
        case "float", "half": return .float
        default: break
        }
        var base = Substring(name)
        if base.hasPrefix("packed_") { base = base.dropFirst("packed_".count) }
        for (prefix, scalar) in [("float", Scalar.float), ("half", .float), ("int", .int), ("uint", .uint),
                                 ("short", .int), ("ushort", .uint), ("bool", .bool)] where base.hasPrefix(prefix) {
            let rest = base.dropFirst(prefix.count)
            if rest.count == 1, let n = Int(rest), (2...4).contains(n) { return .vector(scalar, n) }
            if scalar == .float, rest.count == 3, rest.dropFirst().first == "x",
               let columns = Int(rest.prefix(1)), let rows = Int(rest.suffix(1)),
               (2...4).contains(columns), (2...4).contains(rows) {
                return .matrix(columns, rows)
            }
        }
        return nil
    }

    struct StructInfo {
        var name: String
        var glsl: String
        var members: [(name: String, glsl: String, type: GType)]
    }

    struct Helper: Hashable {
        var name: String
        var width: Int
    }

    struct Symbol {
        var glsl: String
        var type: GType
        var isConstant: Bool
    }

    struct FunctionInfo {
        var name: String
        var glsl: String
        var parameters: [GType]
        var returnType: GType
        var line: Int
        var defined: Bool
        var key: String
    }

    /// An expression as GLSL, and what it is.
    struct Typed {
        var code: String
        var type: GType
        /// The number, when it was written as one.
        var literal: Number?
        /// Whether it can stand as an operand without parentheses.
        var atomic: Bool
        /// Whether GLSL counts it as a constant expression.
        var constant: Bool

        var wrapped: String { atomic ? code : "(\(code))" }
    }

    /// Metal's constants, as GLSL numbers.
    static let constants: [String: String] = {
        var table: [String: String] = [
            "M_PI": "3.14159265358979", "M_E": "2.71828182845905", "FLT_MAX": "3.402823466e+38",
            "FLT_MIN": "1.175494351e-38", "FLT_EPSILON": "1.192092896e-07", "MAXFLOAT": "3.402823466e+38",
            "HALF_MAX": "65504.0", "HALF_MIN": "6.103515625e-05", "HALF_EPSILON": "0.0009765625",
        ]
        let named: [(String, String)] = [
            ("E", "2.71828182845905"), ("LOG2E", "1.44269504088896"), ("LOG10E", "0.434294481903252"),
            ("LN2", "0.693147180559945"), ("LN10", "2.30258509299405"), ("PI", "3.14159265358979"),
            ("PI_2", "1.5707963267949"), ("PI_4", "0.785398163397448"), ("1_PI", "0.318309886183791"),
            ("2_PI", "0.636619772367581"), ("2_SQRTPI", "1.12837916709551"), ("SQRT2", "1.4142135623731"),
            ("SQRT1_2", "0.707106781186548"),
        ]
        for (name, value) in named {
            table["M_\(name)_F"] = value
            table["M_\(name)_H"] = value
        }
        return table
    }()

    // MARK: Emitting

    struct Emitter {
        let interface: ShaderSource.Interface
        private(set) var readsContent = false
        private var structs: [String: StructInfo] = [:]
        private var functions: [String: [FunctionInfo]] = [:]
        private var scopes: [[String: Symbol]] = [[:]]
        private var calls: [String: Set<String>] = [:]
        private var currentFunction: FunctionInfo?
        /// The helpers that stand in for Metal's functions, by name and width.
        private var helpers: Set<Helper> = []
        private var hoisted: [String] = []

        init(interface: ShaderSource.Interface) {
            self.interface = interface
            structs["Frame"] = StructInfo(name: "Frame", glsl: "Frame", members: [
                ("position", "position", .vector(.float, 2)), ("size", "size", .vector(.float, 2)),
                ("uv", "uv", .vector(.float, 2)), ("time", "time", .float), ("scale", "scale", .float),
            ])
        }

        // MARK: The program

        mutating func emit(_ items: [TopLevel]) throws(Problem) -> String {
            var declarations: [String] = []
            var bodies: [String] = []
            let declaredInputs = items.contains { if case .structure(let s) = $0 { s.name == "Inputs" } else { false } }
            if !declaredInputs {
                structs["Inputs"] = StructInfo(name: "Inputs", glsl: "Inputs", members: [("tango_unused", "tango_unused", .float)])
                declarations.append("struct Inputs {\n    float tango_unused;\n};\n")
            }

            // Every function's signature first, so a call can reach one defined below it.
            // Types named in signatures are only known once the structs before them are.
            for item in items {
                switch item {
                case .structure(let declaration):
                    if declaration.name == "Frame" { throw fail(declaration.line, "Frame is Tango's own; give your struct another name.") }
                    if structs[declaration.name] != nil { throw fail(declaration.line, "There are two structs named \(declaration.name).") }
                    var members: [(name: String, glsl: String, type: GType)] = []
                    for member in declaration.members {
                        var type = try resolve(member.type)
                        if type == .void { throw fail(member.line, "A member cannot be void.") }
                        if let size = member.arraySize { type = .array(type, try arraySize(size)) }
                        members.append((member.name, glslName(member.name), type))
                    }
                    if declaration.name == "Inputs" {
                        for member in members {
                            guard case .scalar = member.type, true else {
                                if case .vector(.float, _) = member.type { continue }
                                throw fail(declaration.line, "Inputs can hold float, float2, float3, float4, int or bool.")
                            }
                        }
                    }
                    structs[declaration.name] = StructInfo(name: declaration.name, glsl: glslName(declaration.name), members: members)
                case .function(let function):
                    try declare(function)
                case .global:
                    break
                }
            }
            guard let entry = functions["shader"]?.first(where: {
                $0.parameters == [.structure("Frame"), .structure("Inputs")] && $0.defined
            }) else {
                let line = functions["shader"]?.first?.line ?? 1
                throw fail(line, "The shader needs a function: float4 shader(Frame frame, Inputs in).")
            }
            guard entry.returnType == .vector(.float, 4) else {
                throw fail(entry.line, "The shader function returns a float4: float4 shader(Frame frame, Inputs in).")
            }

            for item in items {
                switch item {
                case .structure(let declaration):
                    let info = structs[declaration.name]!
                    var text = "struct \(info.glsl) {\n"
                    for member in info.members { text += "    \(declarator(member.type, member.glsl));\n" }
                    text += "};\n"
                    declarations.append(text)
                case .global(let declaration):
                    declarations.append(try global(declaration))
                case .function(let function):
                    if let body = try define(function) { bodies.append(body) }
                }
            }
            try checkRecursion()

            var prototypes = ""
            for info in functions.values.flatMap({ $0 }).sorted(by: { $0.line < $1.line || ($0.line == $1.line && $0.key < $1.key) }) where info.defined {
                prototypes += "\(glslType(info.returnType)) \(info.glsl)(\(info.parameters.enumerated().map { declarator($0.element, "p\($0.offset)") }.joined(separator: ", ")));\n"
            }

            var text = ShaderTranslator.prelude
            for helper in helpers.sorted(by: { ($0.name, $0.width) < ($1.name, $1.width) }) {
                text += ShaderTranslator.helper(helper.name, type: glslType(helper.width == 1 ? .float : .vector(.float, helper.width)))
            }
            text += "\n"
            let inputs = structs["Inputs"]!
            for uniform in interface.uniforms {
                text += "uniform \(glslType(Self.type(of: uniform.kind))) \(Names.inputPrefix)\(uniform.name);\n"
            }
            text += "\n" + declarations.joined(separator: "\n") + "\n" + prototypes + "\n" + bodies.joined(separator: "\n") + "\n"

            // Inputs as the uniforms, member for member, as Metal's buffer 1 is laid out.
            var arguments: [String] = []
            for member in inputs.members {
                if declaredInputs {
                    arguments.append(Names.inputPrefix + member.name)
                } else {
                    arguments.append("0.0")
                }
            }
            text += """
            void main() {
                Frame tango_frame = Frame(\(Names.uv) * \(Names.size), \(Names.size), \(Names.uv), \(Names.time), \(Names.scale));

            """
            for line in hoisted { text += "    \(line)\n" }
            text += """
                vec4 tango_color = \(entry.glsl)(tango_frame, \(inputs.glsl)(\(arguments.joined(separator: ", "))));
                float tango_alpha = clamp(tango_color.a, 0.0, 1.0);
                \(Names.output) = vec4(clamp(tango_color.rgb, 0.0, 1.0) * tango_alpha, tango_alpha);
            }

            """
            return text
        }

        static func type(of kind: ShaderSource.Kind) -> GType {
            switch kind {
            case .float: .float
            case .int: .int
            case .bool: .bool
            case .float2: .vector(.float, 2)
            case .float3: .vector(.float, 3)
            case .float4: .vector(.float, 4)
            // `translate` refuses a shader with a texture input before anything is emitted.
            case .texture: .float
            }
        }

        private mutating func declare(_ function: Function) throws(Problem) {
            if function.name == "content" || function.name == "behind" {
                throw fail(function.line, "\(function.name) is Tango's own; give your function another name.")
            }
            let returnType = try resolve(function.returnType)
            if case .array = returnType { throw fail(function.line, "A function cannot return an array.") }
            var parameters: [GType] = []
            for parameter in function.parameters {
                var type = try resolve(parameter.type)
                if type == .void { throw fail(parameter.line, "A parameter cannot be void.") }
                if let size = parameter.arraySize { type = .array(type, try arraySize(size)) }
                parameters.append(type)
            }
            var list = functions[function.name] ?? []
            if let index = list.firstIndex(where: { $0.parameters == parameters }) {
                if list[index].returnType != returnType {
                    throw fail(function.line, "\(function.name) is declared twice with different types.")
                }
                if function.body != nil {
                    if list[index].defined { throw fail(function.line, "\(function.name) is defined twice.") }
                    list[index].defined = true
                    list[index].line = function.line
                }
            } else {
                let key = "\(function.name)#\(list.count)"
                list.append(FunctionInfo(name: function.name, glsl: glslName(function.name), parameters: parameters,
                                         returnType: returnType, line: function.line, defined: function.body != nil, key: key))
            }
            functions[function.name] = list
        }

        private mutating func define(_ function: Function) throws(Problem) -> String? {
            guard let body = function.body else { return nil }
            var parameterTypes: [GType] = []
            for parameter in function.parameters {
                var type = try resolve(parameter.type)
                if let size = parameter.arraySize { type = .array(type, try arraySize(size)) }
                parameterTypes.append(type)
            }
            guard let info = functions[function.name]?.first(where: { $0.parameters == parameterTypes }) else { return nil }
            currentFunction = info
            defer { currentFunction = nil }
            scopes.append([:])
            defer { scopes.removeLast() }
            var parameters: [String] = []
            for (parameter, type) in zip(function.parameters, parameterTypes) {
                let name = glslName(parameter.name)
                scopes[scopes.count - 1][parameter.name] = Symbol(glsl: name, type: type, isConstant: false)
                parameters.append(declarator(type, name))
            }
            var text = "\(glslType(info.returnType)) \(info.glsl)(\(parameters.joined(separator: ", "))) {\n"
            for statement in body { text += try self.statement(statement, depth: 1) }
            text += "}\n"
            return text
        }

        private func checkRecursion() throws(Problem) {
            let all = functions.values.flatMap { $0 }
            let byKey = Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0) })
            var state: [String: Int] = [:]
            func visit(_ key: String) throws(Problem) {
                if state[key] == 2 { return }
                if state[key] == 1 {
                    let info = byKey[key]!
                    throw fail(info.line, "\(info.name) calls itself, and the web preview cannot run a function that does (GLSL has no recursion). Use a loop.")
                }
                state[key] = 1
                for callee in (calls[key] ?? []).sorted() { try visit(callee) }
                state[key] = 2
            }
            for info in all.sorted(by: { $0.line < $1.line }) { try visit(info.key) }
        }

        private mutating func global(_ declaration: Declaration) throws(Problem) -> String {
            var text = ""
            for declarator in declaration.declarators {
                let (type, value) = try declare(declaration, declarator)
                let name = glslName(declarator.name)
                let isConstant = value?.constant ?? false
                if let value, isConstant {
                    text += "const \(self.declarator(type, name)) = \(value.code);\n"
                } else {
                    text += "\(self.declarator(type, name));\n"
                    if let value { hoisted.append("\(name) = \(value.code);") }
                }
                scopes[0][declarator.name] = Symbol(glsl: name, type: type, isConstant: isConstant)
            }
            return text
        }

        /// The type a declarator has, and its starting value, converted to it.
        private mutating func declare(_ declaration: Declaration, _ declarator: Declarator) throws(Problem) -> (GType, Typed?) {
            var type: GType
            if declaration.type.name == "auto" {
                guard let initializer = declarator.initializer else {
                    throw fail(declarator.line, "auto needs a starting value to know the type.")
                }
                let value = try expression(initializer)
                if case .list = initializer.kind { throw fail(declarator.line, "auto cannot take its type from { … }.") }
                return (value.type, value)
            }
            type = try resolve(declaration.type)
            if type == .void { throw fail(declarator.line, "A variable cannot be void.") }
            if let size = declarator.arraySize {
                if let size {
                    type = .array(type, try arraySize(size))
                } else {
                    guard let initializer = declarator.initializer, case .list(let items) = initializer.kind else {
                        throw fail(declarator.line, "An array needs its size, or a { … } list to count.")
                    }
                    type = .array(type, "\(items.count)")
                }
            }
            guard let initializer = declarator.initializer else { return (type, nil) }
            let value = try expression(initializer, expected: type)
            return (type, Typed(code: try convert(value, to: type, line: declarator.line), type: type, literal: nil,
                                atomic: value.atomic, constant: value.constant))
        }

        private mutating func arraySize(_ size: Expr) throws(Problem) -> String {
            let value = try expression(size)
            guard case .scalar(let scalar) = value.type, scalar == .int || scalar == .uint else {
                throw fail(size.line, "An array's size is a whole number.")
            }
            return value.code
        }

        private func resolve(_ name: TypeName) throws(Problem) -> GType {
            if let type = ShaderTranslator.builtinType(name.name) { return type }
            if structs[name.name] != nil { return .structure(name.name) }
            if name.name == "auto" { throw fail(name.line, "auto is only for variables with a starting value.") }
            throw fail(name.line, "\(name.name) is not a type the web preview knows.")
        }

        // MARK: Types as GLSL

        func glslType(_ type: GType) -> String {
            switch type {
            case .void: return "void"
            case .scalar(let s): return Self.scalarName(s)
            case .vector(let s, let n):
                switch s {
                case .float: return "vec\(n)"
                case .int: return "ivec\(n)"
                case .uint: return "uvec\(n)"
                case .bool: return "bvec\(n)"
                }
            case .matrix(let c, let r): return c == r ? "mat\(c)" : "mat\(c)x\(r)"
            case .structure(let name): return structs[name]?.glsl ?? name
            case .array(let element, let size): return "\(glslType(element))[\(size)]"
            }
        }

        static func scalarName(_ s: Scalar) -> String {
            switch s {
            case .float: "float"
            case .int: "int"
            case .uint: "uint"
            case .bool: "bool"
            }
        }

        /// `float x` or `float x[3]`.
        func declarator(_ type: GType, _ name: String) -> String {
            if case .array(let element, let size) = type { return "\(glslType(element)) \(name)[\(size)]" }
            return "\(glslType(type)) \(name)"
        }

        /// A type as Metal names it, for messages.
        static func display(_ type: GType) -> String {
            switch type {
            case .void: return "void"
            case .scalar(let s): return scalarName(s)
            case .vector(let s, let n): return "\(scalarName(s))\(n)"
            case .matrix(let c, let r): return "float\(c)x\(r)"
            case .structure(let name): return name
            case .array(let element, let size): return "\(display(element))[\(size)]"
            }
        }

        // MARK: Conversions

        static func floatLiteral(_ number: Number) -> String {
            if number.kind == .float { return number.digits }
            let digits = number.digits
            if !digits.hasPrefix("0") || digits == "0", digits.allSatisfy({ $0.isASCII && $0.isNumber }) { return digits + ".0" }
            let value = number.value
            if value == value.rounded(), abs(value) < 1e15 { return "\(Int64(value)).0" }
            return "\(value)"
        }

        /// A value as another type, where Metal converts without being asked.
        func convert(_ value: Typed, to type: GType, line: Int) throws(Problem) -> String {
            if value.type == type { return value.code }
            switch (value.type, type) {
            case (.scalar(let from), .scalar(let to)):
                if let number = value.literal {
                    switch to {
                    case .float: return Self.floatLiteral(number)
                    case .uint where from == .int && number.value >= 0: return number.digits + "u"
                    case .int where from == .uint && number.value <= 2_147_483_647: return number.digits
                    case .bool: return number.value != 0 ? "true" : "false"
                    default: break
                    }
                }
                return "\(Self.scalarName(to))(\(value.code))"
            case (.scalar(let from), .vector(let to, _)):
                let element = from == to ? value.code : try convert(value, to: .scalar(to), line: line)
                return "\(glslType(type))(\(element))"
            case (.vector(_, let n), .vector(_, let m)) where n == m:
                return "\(glslType(type))(\(value.code))"
            case (.array(let a, _), .array(let b, _)) where a == b:
                return value.code
            default:
                throw fail(line, "A \(Self.display(value.type)) cannot be used where a \(Self.display(type)) is expected.")
            }
        }

        func converted(_ value: Typed, to type: GType, line: Int) throws(Problem) -> Typed {
            if value.type == type { return value }
            let code = try convert(value, to: type, line: line)
            return Typed(code: code, type: type, literal: nil, atomic: true, constant: value.constant)
        }

        /// Metal's usual arithmetic conversions: float over uint over int; bool counts as int.
        static func promote(_ a: Scalar, _ b: Scalar) -> Scalar {
            if a == .float || b == .float { return .float }
            if a == .uint || b == .uint { return .uint }
            return .int
        }

        /// One type both values can be: for `?:` and for comparing.
        func common(_ a: GType, _ b: GType, line: Int) throws(Problem) -> GType {
            if a == b { return a }
            guard let sa = a.scalar, let sb = b.scalar, let wa = a.width, let wb = b.width else {
                throw fail(line, "A \(Self.display(a)) and a \(Self.display(b)) cannot be used together here.")
            }
            let s = sa == sb ? sa : Self.promote(sa, sb)
            if wa == 1, wb == 1 { return .scalar(s) }
            if wa != 1, wb != 1, wa != wb {
                throw fail(line, "A \(Self.display(a)) and a \(Self.display(b)) cannot be used together here.")
            }
            return .vector(s, max(wa, wb))
        }

        // MARK: Statements

        private mutating func statement(_ statement: Stmt, depth: Int) throws(Problem) -> String {
            let pad = String(repeating: "    ", count: depth)
            switch statement.kind {
            case .block(let statements):
                scopes.append([:])
                defer { scopes.removeLast() }
                var text = "\(pad){\n"
                for inner in statements { text += try self.statement(inner, depth: depth + 1) }
                return text + "\(pad)}\n"
            case .declaration(let declaration):
                return pad + (try local(declaration)).joined(separator: "\n" + pad) + "\n"
            case .expression(let value):
                return "\(pad)\(try expression(value).code);\n"
            case .ifElse(let condition, let then, let otherwise):
                let test = try self.condition(condition)
                var text = "\(pad)if (\(test)) \(try body(then, depth: depth))"
                if let otherwise {
                    if case .ifElse = otherwise.kind {
                        text += "\(pad)else\n" + (try self.statement(otherwise, depth: depth))
                    } else {
                        text += "\(pad)else \(try body(otherwise, depth: depth))"
                    }
                }
                return text
            case .forLoop(let initial, let condition, let step, let loopBody):
                scopes.append([:])
                defer { scopes.removeLast() }
                var start = ""
                if let initial {
                    switch initial.kind {
                    case .declaration(let declaration):
                        let parts = try local(declaration, joined: true)
                        start = parts.joined().dropLast().description
                    case .expression(let value):
                        start = try expression(value).code
                    default: break
                    }
                }
                let test = try condition.map { (c) throws(Problem) in try self.condition(c) } ?? ""
                let next = try step.map { (s) throws(Problem) in try expression(s).code } ?? ""
                return "\(pad)for (\(start); \(test); \(next)) \(try body(loopBody, depth: depth))"
            case .whileLoop(let condition, let loopBody):
                let test = try self.condition(condition)
                return "\(pad)while (\(test)) \(try body(loopBody, depth: depth))"
            case .doWhile(let loopBody, let condition):
                let inner = try body(loopBody, depth: depth)
                let test = try self.condition(condition)
                return "\(pad)do \(inner.dropLast())\n\(pad)while (\(test));\n"
            case .returns(let value):
                guard let function = currentFunction else { return "\(pad)return;\n" }
                guard let value else {
                    if function.returnType != .void { throw fail(statement.line, "\(function.name) has to return a \(Self.display(function.returnType)).") }
                    return "\(pad)return;\n"
                }
                if function.returnType == .void { throw fail(statement.line, "\(function.name) returns nothing (void).") }
                let typed = try expression(value, expected: function.returnType)
                return "\(pad)return \(try convert(typed, to: function.returnType, line: statement.line));\n"
            case .breaks:
                return "\(pad)break;\n"
            case .continues:
                return "\(pad)continue;\n"
            case .discard:
                return "\(pad)discard;\n"
            case .empty:
                return ""
            case .label(let value):
                guard let value else { return "\(pad)default:\n" }
                let typed = try expression(value)
                guard case .scalar(let s) = typed.type, s == .int || s == .uint else {
                    throw fail(statement.line, "A case is a whole number.")
                }
                return "\(pad)case \(typed.code):\n"
            case .switchCase(let subject, let statements):
                var typed = try expression(subject)
                if case .scalar(.bool) = typed.type { typed = try converted(typed, to: .int, line: statement.line) }
                guard case .scalar(let s) = typed.type, s == .int || s == .uint else {
                    throw fail(statement.line, "switch works on a whole number.")
                }
                scopes.append([:])
                defer { scopes.removeLast() }
                var text = "\(pad)switch (\(typed.code)) {\n"
                var endsWithLabel = false
                for inner in statements {
                    let isLabel: Bool
                    if case .label = inner.kind { isLabel = true } else { isLabel = false }
                    text += try self.statement(inner, depth: isLabel ? depth : depth + 1)
                    endsWithLabel = isLabel
                }
                // GLSL wants a statement after the last label.
                if endsWithLabel { text += "\(pad)    break;\n" }
                return text + "\(pad)}\n"
            }
        }

        /// A statement under `if`, `for` or `while`, always in braces.
        private mutating func body(_ statement: Stmt, depth: Int) throws(Problem) -> String {
            if case .block = statement.kind {
                return String(try self.statement(statement, depth: depth).drop(while: { $0 == " " }))
            }
            scopes.append([:])
            defer { scopes.removeLast() }
            let pad = String(repeating: "    ", count: depth)
            return "{\n" + (try self.statement(statement, depth: depth + 1)) + "\(pad)}\n"
        }

        private mutating func condition(_ value: Expr) throws(Problem) -> String {
            let typed = try expression(value)
            if case .vector = typed.type {
                throw fail(value.line, "A condition is one true or false; use all(…) or any(…) on a \(Self.display(typed.type)).")
            }
            return try convert(typed, to: .bool, line: value.line)
        }

        /// A declaration inside a function. Each name on its own line, or, in a `for`, joined.
        private mutating func local(_ declaration: Declaration, joined: Bool = false) throws(Problem) -> [String] {
            var parts: [String] = []
            var shared: GType?
            for declarator in declaration.declarators {
                let (type, value) = try declare(declaration, declarator)
                let name = glslName(declarator.name)
                let assigned = value.map { " = \($0.code)" } ?? ""
                if joined {
                    if let shared, shared != type {
                        throw fail(declarator.line, "Declare variables of different types in a for loop apart.")
                    }
                    if shared == nil {
                        parts.append("\(self.declarator(type, name))\(assigned)")
                    } else {
                        let size: String
                        if case .array(_, let count) = type { size = "[\(count)]" } else { size = "" }
                        parts.append(", \(name)\(size)\(assigned)")
                    }
                    shared = type
                } else {
                    parts.append("\(self.declarator(type, name))\(assigned);")
                }
                scopes[scopes.count - 1][declarator.name] = Symbol(glsl: name, type: type, isConstant: false)
            }
            if joined { return [parts.joined() + ";"] }
            return parts
        }

        // MARK: Expressions

        private func lookup(_ name: String) -> Symbol? {
            for scope in scopes.reversed() {
                if let symbol = scope[name] { return symbol }
            }
            return nil
        }

        mutating func expression(_ value: Expr, expected: GType? = nil) throws(Problem) -> Typed {
            let line = value.line
            switch value.kind {
            case .number(let number):
                switch number.kind {
                case .int: return Typed(code: number.digits, type: .int, literal: number, atomic: true, constant: true)
                case .uint: return Typed(code: number.digits + "u", type: .scalar(.uint), literal: number, atomic: true, constant: true)
                case .float: return Typed(code: number.digits, type: .float, literal: number, atomic: true, constant: true)
                }
            case .boolean(let flag):
                return Typed(code: flag ? "true" : "false", type: .bool, literal: nil, atomic: true, constant: true)
            case .name(let name):
                if let symbol = lookup(name) {
                    return Typed(code: symbol.glsl, type: symbol.type, literal: nil, atomic: true, constant: symbol.isConstant)
                }
                if let number = ShaderTranslator.constants[name] {
                    return Typed(code: number, type: .float, literal: nil, atomic: true, constant: true)
                }
                switch name {
                case "INFINITY", "HUGE_VALF", "HUGE_VALH":
                    return Typed(code: "uintBitsToFloat(0x7F800000u)", type: .float, literal: nil, atomic: true, constant: false)
                case "NAN":
                    return Typed(code: "uintBitsToFloat(0x7FC00000u)", type: .float, literal: nil, atomic: true, constant: false)
                default: break
                }
                if functions[name] != nil { throw fail(line, "\(name) is a function; call it with (…).") }
                throw fail(line, "\(name) is not declared.")
            case .call(let name, let arguments):
                return try call(name, arguments, line: line)
            case .member(let base, let member):
                let typed = try expression(base)
                switch typed.type {
                case .vector(let s, let n):
                    let letters = Array(member)
                    let sets: [[Character]] = [["x", "y", "z", "w"], ["r", "g", "b", "a"]]
                    guard letters.count <= 4, let set = sets.first(where: { set in letters.allSatisfy { set.contains($0) } }),
                          letters.allSatisfy({ (set.firstIndex(of: $0) ?? 4) < n }) else {
                        throw fail(line, "A \(Self.display(typed.type)) has no .\(member).")
                    }
                    let type: GType = letters.count == 1 ? .scalar(s) : .vector(s, letters.count)
                    return Typed(code: "\(typed.wrapped).\(member)", type: type, literal: nil, atomic: true, constant: typed.constant)
                case .scalar(let s) where ["x", "r"].contains(member):
                    return Typed(code: typed.wrapped, type: .scalar(s), literal: nil, atomic: typed.atomic, constant: typed.constant)
                case .structure(let name):
                    guard let info = structs[name], let found = info.members.first(where: { $0.name == member }) else {
                        throw fail(line, "\(name) has no member named \(member).")
                    }
                    return Typed(code: "\(typed.wrapped).\(found.glsl)", type: found.type, literal: nil, atomic: true, constant: typed.constant)
                default:
                    throw fail(line, "A \(Self.display(typed.type)) has no .\(member).")
                }
            case .index(let base, let index):
                let typed = try expression(base)
                var position = try expression(index)
                switch position.type {
                case .scalar(.int), .scalar(.uint): break
                case .scalar: position = try converted(position, to: .int, line: line)
                default: throw fail(line, "An index is a whole number.")
                }
                let type: GType
                switch typed.type {
                case .array(let element, _): type = element
                case .vector(let s, _): type = .scalar(s)
                case .matrix(_, let rows): type = .vector(.float, rows)
                default: throw fail(line, "A \(Self.display(typed.type)) cannot be indexed with [ ].")
                }
                return Typed(code: "\(typed.wrapped)[\(position.code)]", type: type, literal: nil, atomic: true,
                             constant: typed.constant && position.constant)
            case .unary(let op, let operand):
                let typed = try expression(operand)
                switch op {
                case "!":
                    if case .vector(.bool, _) = typed.type {
                        return Typed(code: "not(\(typed.code))", type: typed.type, literal: nil, atomic: true, constant: typed.constant)
                    }
                    let flag = try converted(typed, to: .bool, line: line)
                    return Typed(code: "!\(flag.wrapped)", type: .bool, literal: nil, atomic: false, constant: typed.constant)
                case "~":
                    guard let s = typed.type.scalar, s == .int || s == .uint else { throw fail(line, "~ works on whole numbers.") }
                    return Typed(code: "~\(typed.wrapped)", type: typed.type, literal: nil, atomic: false, constant: typed.constant)
                case "-", "+":
                    var operand = typed
                    if typed.type.scalar == .bool { operand = try converted(typed, to: typed.type.width == 1 ? .int : .vector(.int, typed.type.width ?? 1), line: line) }
                    guard operand.type.isNumeric || { if case .matrix = operand.type { return true } else { return false } }() else {
                        throw fail(line, "\(op) works on numbers.")
                    }
                    if op == "+" { return operand }
                    var literal: Number?
                    if let number = operand.literal {
                        literal = Number(kind: number.kind, digits: "-" + number.digits, value: -number.value)
                    }
                    // A literal stays one, so `-1` can still become `-1.0`.
                    return Typed(code: "-\(operand.wrapped)", type: operand.type, literal: literal, atomic: false, constant: operand.constant)
                default:
                    try requireNumber(typed, op, line)
                    return Typed(code: "\(op)\(typed.wrapped)", type: typed.type, literal: nil, atomic: false, constant: false)
                }
            case .postfix(let op, let operand):
                let typed = try expression(operand)
                try requireNumber(typed, op, line)
                return Typed(code: "\(typed.wrapped)\(op)", type: typed.type, literal: nil, atomic: false, constant: false)
            case .binary(let op, let left, let right):
                return try binary(op, try expression(left), try expression(right), line: line)
            case .assign(let op, let target, let source):
                return try assign(op, target, source, line: line)
            case .ternary(let test, let then, let otherwise):
                let condition = try expression(test)
                let a = try expression(then, expected: expected)
                let b = try expression(otherwise, expected: expected)
                if case .vector(.bool, let n) = condition.type {
                    let type = try common(a.type, b.type, line: line)
                    guard case .vector(.float, n) = (type.width == 1 ? GType.vector(.float, n) : type) else {
                        throw fail(line, "?: with a \(Self.display(condition.type)) works on float vectors of the same size.")
                    }
                    let vector = GType.vector(.float, n)
                    return Typed(code: "mix(\(try convert(b, to: vector, line: line)), \(try convert(a, to: vector, line: line)), \(condition.code))",
                                 type: vector, literal: nil, atomic: true, constant: false)
                }
                let flag = try converted(condition, to: .bool, line: line)
                let type = try common(a.type, b.type, line: line)
                let left = try converted(a, to: type, line: line), right = try converted(b, to: type, line: line)
                return Typed(code: "\(flag.wrapped) ? \(left.wrapped) : \(right.wrapped)", type: type, literal: nil, atomic: false,
                             constant: flag.constant && left.constant && right.constant)
            case .cast(let name, let operand):
                let type = try resolve(name)
                let typed = try expression(operand, expected: type)
                if typed.type == type { return typed }
                switch type {
                case .scalar, .vector, .matrix:
                    guard typed.type.isNumeric || { if case .matrix = typed.type { return true } else { return false } }() else {
                        throw fail(line, "A \(Self.display(typed.type)) cannot be made a \(Self.display(type)).")
                    }
                    if case .scalar = type, typed.literal != nil { return try converted(typed, to: type, line: line) }
                    return Typed(code: "\(glslType(type))(\(typed.code))", type: type, literal: nil, atomic: true, constant: typed.constant)
                default:
                    throw fail(line, "A \(Self.display(typed.type)) cannot be made a \(Self.display(type)).")
                }
            case .list(let items):
                guard let expected else {
                    throw fail(line, "A { … } list needs to say its type here, as in float2{ … }.")
                }
                return try construct(expected, items, line: line)
            case .comma(let first, let second):
                let a = try expression(first)
                let b = try expression(second, expected: expected)
                return Typed(code: "(\(a.code), \(b.code))", type: b.type, literal: nil, atomic: true, constant: false)
            }
        }

        private func requireNumber(_ value: Typed, _ op: String, _ line: Int) throws(Problem) {
            guard value.type.isNumeric || { if case .matrix = value.type { return true } else { return false } }(),
                  value.type.scalar != .bool else {
                throw fail(line, "\(op) works on numbers.")
            }
        }

        private mutating func binary(_ op: String, _ a: Typed, _ b: Typed, line: Int) throws(Problem) -> Typed {
            let constant = a.constant && b.constant
            func result(_ code: String, _ type: GType) -> Typed {
                Typed(code: code, type: type, literal: nil, atomic: false, constant: constant)
            }
            switch op {
            case "&&", "||":
                if a.type.width ?? 1 > 1 || b.type.width ?? 1 > 1 {
                    throw fail(line, "\(op) works on one true or false at a time; use all(…) or any(…).")
                }
                let left = try converted(a, to: .bool, line: line), right = try converted(b, to: .bool, line: line)
                return result("\(left.wrapped) \(op) \(right.wrapped)", .bool)
            case "<", ">", "<=", ">=", "==", "!=":
                if case .structure = a.type, a.type == b.type, op == "==" || op == "!=" {
                    return result("\(a.wrapped) \(op) \(b.wrapped)", .bool)
                }
                let type = try common(a.type, b.type, line: line)
                let left = try converted(a, to: type, line: line), right = try converted(b, to: type, line: line)
                if case .vector(_, let n) = type {
                    let name = ["<": "lessThan", ">": "greaterThan", "<=": "lessThanEqual", ">=": "greaterThanEqual",
                                "==": "equal", "!=": "notEqual"][op]!
                    return Typed(code: "\(name)(\(left.code), \(right.code))", type: .vector(.bool, n), literal: nil, atomic: true, constant: constant)
                }
                return result("\(left.wrapped) \(op) \(right.wrapped)", .bool)
            case "&", "|", "^", "<<", ">>":
                guard let sa = a.type.scalar, let sb = b.type.scalar, a.type.isNumeric, b.type.isNumeric,
                      sa != .float, sb != .float else {
                    throw fail(line, "\(op) works on whole numbers.")
                }
                if op == "<<" || op == ">>" {
                    let left = sa == .bool ? try converted(a, to: .int, line: line) : a
                    let right = sb == .bool ? try converted(b, to: .int, line: line) : b
                    return result("\(left.wrapped) \(op) \(right.wrapped)", left.type)
                }
                let type = try common(a.type, b.type, line: line)
                let scalar = type.scalar == .bool ? Scalar.int : type.scalar!
                let target: GType = type.width == 1 ? .scalar(scalar) : .vector(scalar, type.width!)
                let left = try operand(a, scalar, target, line), right = try operand(b, scalar, target, line)
                return result("\(left.wrapped) \(op) \(right.wrapped)", target)
            default:
                return try arithmetic(op, a, b, line: line)
            }
        }

        /// One side of an operator whose other side may be a vector: a scalar stays a scalar
        /// (GLSL has `vec * float`), of the kind of number the operator works in.
        private func operand(_ value: Typed, _ scalar: Scalar, _ target: GType, _ line: Int) throws(Problem) -> Typed {
            if value.type.width == 1 { return try converted(value, to: .scalar(scalar), line: line) }
            return try converted(value, to: target, line: line)
        }

        private func arithmetic(_ op: String, _ a: Typed, _ b: Typed, line: Int) throws(Problem) -> Typed {
            let constant = a.constant && b.constant
            func result(_ left: Typed, _ right: Typed, _ type: GType) -> Typed {
                Typed(code: "\(left.wrapped) \(op) \(right.wrapped)", type: type, literal: nil, atomic: false, constant: constant)
            }
            switch (a.type, b.type) {
            case (.matrix(let c, let r), .matrix(let c2, let r2)):
                if op == "*" {
                    guard c == r2 else { throw fail(line, "These matrices cannot be multiplied.") }
                    return result(a, b, .matrix(c2, r))
                }
                guard c == c2, r == r2 else { throw fail(line, "These matrices are different sizes.") }
                return result(a, b, a.type)
            case (.matrix(let c, let r), .vector(_, let n)):
                guard op == "*", n == c else { throw fail(line, "A float\(c)x\(r) and a float\(n) cannot be used together here.") }
                return result(a, try converted(b, to: .vector(.float, n), line: line), .vector(.float, r))
            case (.vector(_, let n), .matrix(let c, let r)):
                guard op == "*", n == r else { throw fail(line, "A float\(n) and a float\(c)x\(r) cannot be used together here.") }
                return result(try converted(a, to: .vector(.float, n), line: line), b, .vector(.float, c))
            case (.matrix, .scalar):
                return result(a, try converted(b, to: .float, line: line), a.type)
            case (.scalar, .matrix):
                return result(try converted(a, to: .float, line: line), b, b.type)
            default:
                break
            }
            guard let sa = a.type.scalar, let sb = b.type.scalar, let wa = a.type.width, let wb = b.type.width else {
                throw fail(line, "\(op) cannot be used with a \(Self.display(a.type)) and a \(Self.display(b.type)).")
            }
            if wa > 1, wb > 1, wa != wb {
                throw fail(line, "A \(Self.display(a.type)) and a \(Self.display(b.type)) are different sizes.")
            }
            let scalar = Self.promote(sa, sb)
            if op == "%", scalar == .float {
                throw fail(line, "% works on whole numbers; for other numbers use fmod(a, b).")
            }
            let target: GType = max(wa, wb) == 1 ? .scalar(scalar) : .vector(scalar, max(wa, wb))
            let left = try operand(a, scalar, target, line), right = try operand(b, scalar, target, line)
            return result(left, right, target)
        }

        private mutating func assign(_ op: String, _ targetExpr: Expr, _ sourceExpr: Expr, line: Int) throws(Problem) -> Typed {
            let target = try expression(targetExpr)
            let source = try expression(sourceExpr, expected: target.type)
            func result(_ code: String) -> Typed {
                Typed(code: code, type: target.type, literal: nil, atomic: false, constant: false)
            }
            if op == "=" {
                return result("\(target.code) = \(try convert(source, to: target.type, line: line))")
            }
            let arithmeticOp = String(op.dropLast())
            if ["%", "&", "|", "^", "<<", ">>"].contains(arithmeticOp) {
                guard let s = target.type.scalar, s == .int || s == .uint, let w = source.type.width, source.type.scalar != .float else {
                    throw fail(line, "\(op) works on whole numbers.")
                }
                if arithmeticOp == "<<" || arithmeticOp == ">>" { return result("\(target.code) \(op) \(source.wrapped)") }
                let right = w == 1 ? try converted(source, to: .scalar(s), line: line) : try converted(source, to: target.type, line: line)
                return result("\(target.code) \(op) \(right.wrapped)")
            }
            // `+= -= *= /=`: a whole number variable that a float is added to is worked out in
            // floats and truncated back, as Metal does.
            if let s = target.type.scalar, s != .float, source.type.scalar == .float, let w = target.type.width {
                let floats: GType = w == 1 ? .float : .vector(.float, w)
                let widened = Typed(code: try convert(target, to: floats, line: line), type: floats, literal: nil, atomic: true, constant: false)
                let combined = try arithmetic(arithmeticOp, widened, source, line: line)
                return result("\(target.code) = \(glslType(target.type))(\(combined.code))")
            }
            let combined = try arithmetic(arithmeticOp, target, source, line: line)
            guard combined.type == target.type else {
                throw fail(line, "The result of \(op) is a \(Self.display(combined.type)), not the \(Self.display(target.type)) it is stored in.")
            }
            // The right side, converted as the operator converted it.
            let right: Typed
            switch (target.type, source.type) {
            case (.matrix, _), (.vector, .matrix): right = source
            case (.vector(let s, _), .scalar), (.scalar(let s), .scalar): right = try converted(source, to: .scalar(s), line: line)
            default: right = try converted(source, to: target.type, line: line)
            }
            return result("\(target.code) \(op) \(right.wrapped)")
        }

        // MARK: Calls

        private mutating func call(_ name: String, _ arguments: [Expr], line: Int) throws(Problem) -> Typed {
            if name == "discard_fragment" { throw fail(line, "discard_fragment() is a statement of its own.") }
            if let candidates = functions[name], let found = try userCall(name, candidates, arguments, line: line) {
                return found
            }
            if let type = ShaderTranslator.builtinType(name) {
                if type == .void { throw fail(line, "void is not a value.") }
                return try construct(type, arguments, line: line)
            }
            if structs[name] != nil { return try construct(.structure(name), arguments, line: line) }
            var typed: [Typed] = []
            for argument in arguments { typed.append(try expression(argument)) }
            return try builtin(name, typed, line: line)
        }

        /// The function of the shader's own that a call means, by how well the values fit.
        private mutating func userCall(_ name: String, _ candidates: [FunctionInfo], _ arguments: [Expr], line: Int) throws(Problem) -> Typed? {
            let fitting = candidates.filter { $0.parameters.count == arguments.count }
            guard !fitting.isEmpty else {
                if ShaderTranslator.builtinType(name) == nil, !Self.builtinNames.contains(name) {
                    throw fail(line, "\(name) takes \(candidates[0].parameters.count) values, not \(arguments.count).")
                }
                return nil
            }
            var typed: [Typed?] = []
            for (index, argument) in arguments.enumerated() {
                if case .list = argument.kind {
                    // A { … } argument takes the type of the parameter, when only one function fits.
                    typed.append(fitting.count == 1 ? try expression(argument, expected: fitting[0].parameters[index]) : nil)
                } else {
                    typed.append(try expression(argument))
                }
            }
            var best: (FunctionInfo, Int)?
            for candidate in fitting {
                var cost = 0
                var fits = true
                for (value, parameter) in zip(typed, candidate.parameters) {
                    guard let value else { cost += 1; continue }
                    if value.type == parameter { continue }
                    if (try? convert(value, to: parameter, line: line)) != nil { cost += 1 } else { fits = false }
                }
                if fits, best == nil || cost < best!.1 { best = (candidate, cost) }
            }
            guard let (function, _) = best else {
                if Self.builtinNames.contains(name) { return nil }
                throw fail(line, "\(name) is not made for \(typed.map { $0.map { Self.display($0.type) } ?? "{ … }" }.joined(separator: ", ")).")
            }
            if !function.defined { throw fail(line, "\(name) is declared but never written.") }
            if let current = currentFunction { calls[current.key, default: []].insert(function.key) }
            var codes: [String] = []
            for (index, parameter) in function.parameters.enumerated() {
                let value: Typed
                if let known = typed[index] { value = known } else { value = try expression(arguments[index], expected: parameter) }
                codes.append(try convert(value, to: parameter, line: line))
            }
            return Typed(code: "\(function.glsl)(\(codes.joined(separator: ", ")))", type: function.returnType,
                         literal: nil, atomic: true, constant: false)
        }

        /// A type made from values: `float2(1, 2)`, `float2{1, 2}`, `Light{…}`, or `{ … }`
        /// where the type is known.
        private mutating func construct(_ type: GType, _ arguments: [Expr], line: Int) throws(Problem) -> Typed {
            switch type {
            case .scalar, .vector, .matrix:
                if arguments.isEmpty { return Typed(code: zero(type), type: type, literal: nil, atomic: true, constant: true) }
                var typed: [Typed] = []
                for argument in arguments {
                    let value = try expression(argument)
                    if !value.type.isNumeric, !{ if case .matrix = value.type { return true } else { return false } }() {
                        throw fail(line, "A \(Self.display(value.type)) cannot go into a \(Self.display(type)).")
                    }
                    typed.append(value)
                }
                let constant = typed.allSatisfy { $0.constant }
                if typed.count == 1, typed[0].type == type { return typed[0] }
                if case .scalar = type, typed.count == 1 {
                    if typed[0].literal != nil { return try converted(typed[0], to: type, line: line) }
                    return Typed(code: "\(glslType(type))(\(typed[0].code))", type: type, literal: nil, atomic: true, constant: constant)
                }
                // GLSL's constructors convert numbers themselves.
                return Typed(code: "\(glslType(type))(\(typed.map(\.code).joined(separator: ", ")))", type: type,
                             literal: nil, atomic: true, constant: constant)
            case .structure(let name):
                guard let info = structs[name] else { throw fail(line, "\(name) is not a type the web preview knows.") }
                if arguments.isEmpty { return Typed(code: zero(type), type: type, literal: nil, atomic: true, constant: true) }
                if arguments.count == 1, case .list = arguments[0].kind {} else if arguments.count == 1 {
                    let value = try expression(arguments[0])
                    if value.type == type { return value }
                }
                guard arguments.count == info.members.count else {
                    throw fail(line, "\(name) has \(info.members.count) members; give a value for each (\(arguments.count) given).")
                }
                var codes: [String] = []
                var constant = true
                for (argument, member) in zip(arguments, info.members) {
                    let value = try expression(argument, expected: member.type)
                    constant = constant && value.constant
                    codes.append(try convert(value, to: member.type, line: argument.line))
                }
                return Typed(code: "\(info.glsl)(\(codes.joined(separator: ", ")))", type: type, literal: nil, atomic: true, constant: constant)
            case .array(let element, let size):
                var codes: [String] = []
                var constant = true
                for argument in arguments {
                    let value = try expression(argument, expected: element)
                    constant = constant && value.constant
                    codes.append(try convert(value, to: element, line: argument.line))
                }
                if Int(size).map({ $0 != codes.count }) == true {
                    if codes.count > Int(size)! { throw fail(line, "The array holds \(size), not \(codes.count).") }
                    while codes.count < Int(size)! { codes.append(zero(element)) }
                }
                return Typed(code: "\(glslType(element))[\(size)](\(codes.joined(separator: ", ")))", type: type, literal: nil,
                             atomic: true, constant: constant)
            case .void:
                throw fail(line, "void is not a value.")
            }
        }

        /// The value of a type with nothing in it, as `T x = {};` makes it.
        func zero(_ type: GType) -> String {
            switch type {
            case .void: return ""
            case .scalar(.float): return "0.0"
            case .scalar(.int): return "0"
            case .scalar(.uint): return "0u"
            case .scalar(.bool): return "false"
            case .vector(.bool, _): return "\(glslType(type))(false)"
            case .vector, .matrix: return "\(glslType(type))(0.0)"
            case .structure(let name):
                let info = structs[name]!
                return "\(info.glsl)(\(info.members.map { zero($0.type) }.joined(separator: ", ")))"
            case .array(let element, let size):
                let count = Int(size) ?? 1
                return "\(glslType(element))[\(size)](\(Array(repeating: zero(element), count: count).joined(separator: ", ")))"
            }
        }

        // MARK: Metal's functions

        /// How a function of Metal's maps to GLSL's.
        struct Builtin {
            enum Result { case same, float, bool, sameBool, vector3, matrixTranspose, matrixDeterminant }
            var glsl: String
            var arity: ClosedRange<Int>
            /// Whether it only works on floats (whole numbers become floats).
            var floats: Bool
            /// Arguments that GLSL lets stay scalar when the others are vectors.
            var scalars: Set<Int> = []
            var result: Result = .same
        }

        static let builtins: [String: Builtin] = {
            var table: [String: Builtin] = [:]
            for name in ["sin", "cos", "tan", "asin", "acos", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh", "exp", "exp2",
                         "log", "log2", "sqrt", "floor", "ceil", "fract", "trunc", "radians", "degrees", "normalize", "fwidth"] {
                table[name] = Builtin(glsl: name, arity: 1...1, floats: true)
            }
            // Metal rounds halves away from zero; GLSL lets the driver choose.
            table["round"] = Builtin(glsl: "tango_round", arity: 1...1, floats: true)
            table["rsqrt"] = Builtin(glsl: "inversesqrt", arity: 1...1, floats: true)
            table["rint"] = Builtin(glsl: "roundEven", arity: 1...1, floats: true)
            table["dfdx"] = Builtin(glsl: "dFdx", arity: 1...1, floats: true)
            table["dfdy"] = Builtin(glsl: "dFdy", arity: 1...1, floats: true)
            table["atan"] = Builtin(glsl: "atan", arity: 1...2, floats: true)
            table["atan2"] = Builtin(glsl: "atan", arity: 2...2, floats: true)
            table["pow"] = Builtin(glsl: "pow", arity: 2...2, floats: true)
            table["powr"] = Builtin(glsl: "pow", arity: 2...2, floats: true)
            table["fmod"] = Builtin(glsl: "tango_fmod", arity: 2...2, floats: true)
            table["step"] = Builtin(glsl: "step", arity: 2...2, floats: true, scalars: [0])
            table["reflect"] = Builtin(glsl: "reflect", arity: 2...2, floats: true)
            table["refract"] = Builtin(glsl: "refract", arity: 3...3, floats: true, scalars: [2])
            table["faceforward"] = Builtin(glsl: "faceforward", arity: 3...3, floats: true)
            // GLSL leaves smoothstep undefined when the edges are the wrong way round, which
            // shaders use to fade out (`smoothstep(1.5, 0.0, d)`); the helper is the formula.
            table["smoothstep"] = Builtin(glsl: "tango_smoothstep", arity: 3...3, floats: true)
            table["mix"] = Builtin(glsl: "mix", arity: 3...3, floats: true, scalars: [2])
            table["min"] = Builtin(glsl: "min", arity: 2...2, floats: false, scalars: [1])
            table["max"] = Builtin(glsl: "max", arity: 2...2, floats: false, scalars: [1])
            table["fmin"] = Builtin(glsl: "min", arity: 2...2, floats: true, scalars: [1])
            table["fmax"] = Builtin(glsl: "max", arity: 2...2, floats: true, scalars: [1])
            table["clamp"] = Builtin(glsl: "clamp", arity: 3...3, floats: false, scalars: [1, 2])
            table["abs"] = Builtin(glsl: "abs", arity: 1...1, floats: false)
            table["fabs"] = Builtin(glsl: "abs", arity: 1...1, floats: true)
            table["sign"] = Builtin(glsl: "sign", arity: 1...1, floats: false)
            table["length"] = Builtin(glsl: "length", arity: 1...1, floats: true, result: .float)
            table["distance"] = Builtin(glsl: "distance", arity: 2...2, floats: true, result: .float)
            table["dot"] = Builtin(glsl: "dot", arity: 2...2, floats: true, result: .float)
            table["cross"] = Builtin(glsl: "cross", arity: 2...2, floats: true, result: .vector3)
            table["all"] = Builtin(glsl: "all", arity: 1...1, floats: false, result: .bool)
            table["any"] = Builtin(glsl: "any", arity: 1...1, floats: false, result: .bool)
            table["isnan"] = Builtin(glsl: "isnan", arity: 1...1, floats: true, result: .sameBool)
            table["isinf"] = Builtin(glsl: "isinf", arity: 1...1, floats: true, result: .sameBool)
            table["transpose"] = Builtin(glsl: "transpose", arity: 1...1, floats: true, result: .matrixTranspose)
            table["determinant"] = Builtin(glsl: "determinant", arity: 1...1, floats: true, result: .matrixDeterminant)
            return table
        }()

        static let builtinNames: Set<String> = Set(builtins.keys).union([
            "saturate", "fma", "mad", "select", "content", "behind", "length_squared", "distance_squared", "log10", "exp10",
        ])

        private mutating func builtin(_ name: String, _ arguments: [Typed], line: Int) throws(Problem) -> Typed {
            func call(_ code: String, _ type: GType, constant: Bool = arguments.allSatisfy { $0.constant }) -> Typed {
                Typed(code: code, type: type, literal: nil, atomic: true, constant: constant)
            }
            func count(_ n: Int) throws(Problem) {
                if arguments.count != n { throw fail(line, "\(name) takes \(n) value\(n == 1 ? "" : "s"), not \(arguments.count).") }
            }
            switch name {
            case "content", "behind":
                try count(2)
                guard arguments[0].type == .structure("Frame") else {
                    throw fail(line, "\(name) takes the frame first: \(name)(frame, point).")
                }
                let point = try convert(arguments[1], to: .vector(.float, 2), line: line)
                if name == "content" { readsContent = true }
                return call("tango_\(name)(\(arguments[0].code), \(point))", .vector(.float, 4), constant: false)
            case "saturate":
                try count(1)
                let value = try floats(arguments[0], line: line)
                return call("clamp(\(value.code), 0.0, 1.0)", value.type)
            case "fma", "mad":
                try count(3)
                let product = try arithmetic("*", arguments[0], arguments[1], line: line)
                let sum = try arithmetic("+", Typed(code: product.code, type: product.type, literal: nil, atomic: false, constant: product.constant),
                                         arguments[2], line: line)
                return Typed(code: "(\(sum.code))", type: sum.type, literal: nil, atomic: true, constant: sum.constant)
            case "length_squared":
                try count(1)
                let value = try floats(arguments[0], line: line)
                return call("dot(\(value.code), \(value.code))", .float)
            case "distance_squared":
                try count(2)
                let difference = try arithmetic("-", try floats(arguments[0], line: line), try floats(arguments[1], line: line), line: line)
                return call("dot(\(difference.wrapped), \(difference.wrapped))", .float)
            case "log10":
                try count(1)
                let value = try floats(arguments[0], line: line)
                return call("(log(\(value.code)) * 0.434294481903252)", value.type)
            case "exp10":
                try count(1)
                let value = try floats(arguments[0], line: line)
                let ten = value.type == .float ? "10.0" : "\(glslType(value.type))(10.0)"
                return call("pow(\(ten), \(value.code))", value.type)
            case "select":
                try count(3)
                let type = try common(arguments[0].type, arguments[1].type, line: line)
                let a = try converted(arguments[0], to: type, line: line), b = try converted(arguments[1], to: type, line: line)
                if case .vector(.bool, let n) = arguments[2].type {
                    let vector = GType.vector(.float, n)
                    return call("mix(\(try convert(a, to: vector, line: line)), \(try convert(b, to: vector, line: line)), \(arguments[2].code))", vector)
                }
                let flag = try converted(arguments[2], to: .bool, line: line)
                return Typed(code: "(\(flag.wrapped) ? \(b.wrapped) : \(a.wrapped))", type: type, literal: nil, atomic: true,
                             constant: arguments.allSatisfy { $0.constant })
            default:
                break
            }
            guard let builtin = Self.builtins[name] else {
                if ShaderTranslator.textureTypeNames.contains(name) || name == "sample" || name == "read" {
                    throw fail(line, "Read pictures with content(frame, point) and behind(frame, point).")
                }
                throw fail(line, "The web preview does not know the function \(name).")
            }
            guard builtin.arity.contains(arguments.count) else {
                throw fail(line, "\(name) takes \(builtin.arity.lowerBound == builtin.arity.upperBound ? "\(builtin.arity.lowerBound)" : "\(builtin.arity.lowerBound) or \(builtin.arity.upperBound)") values, not \(arguments.count).")
            }
            switch builtin.result {
            case .matrixTranspose, .matrixDeterminant:
                guard case .matrix(let c, let r) = arguments[0].type else { throw fail(line, "\(name) works on a matrix.") }
                if builtin.result == .matrixDeterminant {
                    guard c == r else { throw fail(line, "determinant works on a square matrix.") }
                    return call("determinant(\(arguments[0].code))", .float)
                }
                return call("transpose(\(arguments[0].code))", .matrix(r, c))
            case .bool:
                if arguments[0].type == .bool { return arguments[0] }
                guard case .vector(.bool, _) = arguments[0].type else {
                    throw fail(line, "\(name) works on a bool vector, like the one comparing two vectors makes.")
                }
                return call("\(builtin.glsl)(\(arguments[0].code))", .bool)
            default:
                break
            }
            // The arguments as one kind of number, and as wide as the widest, except those GLSL
            // lets stay scalar.
            var scalar: Scalar = builtin.floats ? .float : .int
            var width = 1
            for argument in arguments {
                guard let s = argument.type.scalar, let w = argument.type.width else {
                    throw fail(line, "\(name) does not work on a \(Self.display(argument.type)).")
                }
                if s == .float { scalar = .float }
                if s == .uint, scalar == .int { scalar = .uint }
                if w > 1 {
                    if width > 1, width != w { throw fail(line, "The values given to \(name) are vectors of different sizes.") }
                    width = w
                }
            }
            if builtin.glsl.hasPrefix("tango_") { helpers.insert(Helper(name: builtin.glsl, width: width)) }
            let wide: GType = width == 1 ? .scalar(scalar) : .vector(scalar, width)
            var codes: [String] = []
            for (index, argument) in arguments.enumerated() {
                if argument.type.width == 1, width > 1, builtin.scalars.contains(index) {
                    codes.append(try convert(argument, to: .scalar(scalar), line: line))
                } else {
                    codes.append(try convert(argument, to: wide, line: line))
                }
            }
            let type: GType
            switch builtin.result {
            case .float: type = .float
            case .vector3:
                guard width == 3 else { throw fail(line, "cross works on two float3s.") }
                type = .vector(.float, 3)
            case .sameBool: type = width == 1 ? .bool : .vector(.bool, width)
            default: type = wide
            }
            return Typed(code: "\(builtin.glsl)(\(codes.joined(separator: ", ")))", type: type, literal: nil, atomic: true,
                         constant: !builtin.glsl.hasPrefix("tango_") && arguments.allSatisfy { $0.constant })
        }

        /// A value as floats, for a function that only takes them.
        private func floats(_ value: Typed, line: Int) throws(Problem) -> Typed {
            guard let width = value.type.width else {
                throw fail(line, "A \(Self.display(value.type)) is not a number.")
            }
            return try converted(value, to: width == 1 ? .float : .vector(.float, width), line: line)
        }
    }
}
