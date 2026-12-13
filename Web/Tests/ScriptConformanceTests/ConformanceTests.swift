import Foundation
import PaperModel
@testable import PaperEngine
import PaperScriptQuickJS
import Testing

/// One thing done to a context through the seam, done in JavaScriptCore and in QuickJS and
/// written down (`Transcript`) in each.
struct ConformanceCase: Sendable, CustomTestStringConvertible {
    enum Match: Sendable {
        /// Line for line the same.
        case exactly
        /// The same, but an exception's words may differ: its kind (the text before the
        /// first colon) and its line must not.
        case sameErrors
        /// A difference a script can see, written down in `docs`: shown, not failed.
        case differs(String)
    }

    let name: String
    let match: Match
    let run: @Sendable (Transcript) -> Void

    init(_ name: String, _ match: Match = .exactly, _ run: @escaping @Sendable (Transcript) -> Void) {
        self.name = name
        self.match = match
        self.run = run
    }

    /// Evaluates `source` and reads back what it gives.
    static func value(_ source: String, _ match: Match = .exactly) -> ConformanceCase {
        ConformanceCase(source, match) { $0.evaluate(source) }
    }

    var testDescription: String { name }
}

/// Removes an exception's words, keeping its kind and line.
private func withoutWords(_ line: String) -> String {
    guard line.hasPrefix("throws ") else { return line }
    let rest = line.dropFirst("throws ".count)
    let at = rest.range(of: " @", options: .backwards).map { String(rest[$0.lowerBound...]) } ?? ""
    let kind = rest.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
    return "throws \(kind)\(at)"
}

@Suite(.serialized) struct ConformanceTests {
    static let cases: [ConformanceCase] = values + conversions + exceptions + calls + jobs + limits + language

    // MARK: Values

    static let values: [ConformanceCase] = [
        "1 + 1", "0 / 0", "1 / 0", "-1 / 0", "-0", "0.1 + 0.2", "2 ** 53 + 2", "1e308 * 10", "Number.MIN_VALUE",
        "-Number.MAX_VALUE", "'héllo'", "'😀'", "'\\uD800'", "'a\\uDC00b'", "'\\uDBFF\\uDFFF'", "'a\\u0000b'", "''",
        "'a'.repeat(100000).length", "true", "false", "null", "undefined", "void 0",
        "[1, 'a', null, undefined, [2, [3]]]", "[, 1]", "new Array(3)", "({ b: 1, a: 2, 1: 3, 0: 4, [-1]: 5 })",
        "({ __type: 'point', x: 1, y: 2 })", "Object.create(null)", "Object.create({ inherited: 1 })",
        "(function named() {})", "(() => 1)", "class A {}", "new Proxy({}, { get: (t, k) => String(k) })",
        "new Proxy([1, 2], {})", "new Proxy({}, { ownKeys: () => ['b', 'a'], getOwnPropertyDescriptor: () => ({ value: 1, enumerable: true, configurable: true }) })",
        "new Date(0).getTime()", "/a+/g", "new Map([[1, 2]])", "new Set([1])", "new Uint8Array([1, 2, 3])",
        "new Error('e')", "Object.assign(new Error('e'), { extra: 1 })", "[1, 2, 3].map(String)", "({ length: 2, 0: 'a', 1: 'b' })",
        "Object.defineProperty({}, 'hidden', { value: 1, enumerable: false })", "({ get computed() { return 7; } })",
        "new Number(5)", "new String('ab')", "new Boolean(false)", "(function () { return arguments; })(1, 2)",
        "10n", "2n ** 70n", "globalThis === this",
    ].map { ConformanceCase.value($0) } + ["Symbol('s')", "Symbol.iterator"].map { ConformanceCase.value($0, .sameErrors) }

    // MARK: Conversions

    static let conversions: [ConformanceCase] = [
        ConformanceCase("toDouble of many values") { t in
            for source in ["'12'", "' 12 '", "'0x1f'", "'1e3'", "'abc'", "''", "[]", "[5]", "[1, 2]", "({})", "null", "undefined", "true",
                           "({ valueOf() { return 3; } })", "({ valueOf() { throw new Error('v'); } })", "new Date(5)"] {
                t.note("\(source) → \(Transcript.exactly(t.context.evaluate("(\(source))")?.toDouble() ?? -1))")
            }
        },
        ConformanceCase("toDouble of a symbol and a big integer", .sameErrors) { t in
            for source in ["Symbol('s')", "10n"] {
                t.note("\(source) → \(Transcript.exactly(t.context.evaluate("(\(source))")?.toDouble() ?? -1))")
            }
        },
        ConformanceCase("toBool of many values") { t in
            for source in ["''", "'0'", "'false'", "0", "-0", "NaN", "[]", "({})", "null", "undefined", "0n", "1n", "Symbol()", "new Boolean(false)"] {
                t.note("\(source) → \(t.context.evaluate("(\(source))")?.toBool() ?? false)")
            }
        },
        ConformanceCase("toString of many values") { t in
            for source in ["1.5", "-0", "1e21", "1e-7", "123456789012345680000", "[1, [2, 3]]", "({})", "null", "undefined",
                           "(function f(a) { return a; })", "({ toString() { return 'custom'; } })", "[null, undefined]", "new Date(NaN)"] {
                t.note("\(source) → \(Transcript.escaped(t.context.evaluate("(\(source))")?.toString()))")
            }
        },
        ConformanceCase("toString that throws", .sameErrors) { t in
            for source in ["({ toString() { throw new Error('ts'); } })", "Symbol('s')", "Object.create(null)"] {
                t.note("\(source) → \(Transcript.escaped(t.context.evaluate("(\(source))")?.toString()))")
            }
        },
        ConformanceCase("text made from Swift") { t in
            let object = t.context.makeObject()
            for (key, text) in [("plain", "abc"), ("accents", "héllo"), ("astral", "😀𝄞"), ("nul", "a\u{0}b"), ("combining", "e\u{301}"), ("empty", "")] {
                t.context.set(key, of: object, to: .text(text))
            }
            t.context.setGlobal("o", to: object)
            t.evaluate("[o.plain.length, o.accents.length, o.astral.length, o.nul.length, o.combining.length, o.empty.length, o.astral.codePointAt(0)]")
            t.note(t.describe(object))
        },
        ConformanceCase("every kind of Value made into JavaScript") { t in
            let values: [Value] = [
                .number(1.5), .number(-0.0), .number(.nan), .number(.infinity), .number(-.infinity), .number(1e300), .bool(true), .bool(false),
                .pulse(true), .pulse(false), .text("hi"), .color(ColorValue(hex: "#336699")!), .point(Point2(x: 1, y: -2)),
                .size(Size2(width: 3, height: 4)), .array([.number(1), .text("a"), .array([])]), .object(["only": .number(1)]),
                .array([]), .object([:]),
            ]
            let object = t.context.makeObject()
            for (index, value) in values.enumerated() { t.context.set("v\(index)", of: object, to: value) }
            t.context.setGlobal("values", to: object)
            for index in values.indices {
                // The keys sorted: JavaScriptCore's order is a Swift dictionary's, which changes from run to run.
                t.evaluate("(function (v) { return [typeof v, Array.isArray(v), Object.is(v, -0), String(v), JSON.stringify(v, v && typeof v === 'object' && !Array.isArray(v) ? Object.keys(v).sort() : undefined)]; })(values.v\(index))")
            }
        },
        ConformanceCase("an object made from Swift has its keys in one order") { t in
            let object = t.context.makeObject()
            t.context.set("o", of: object, to: .object(["zeta": .number(1), "alpha": .number(2), "mid": .number(3)]))
            t.context.setGlobal("holder", to: object)
            t.evaluate("Object.keys(holder.o).sort().join()")
            t.evaluate("JSON.stringify(holder.o, Object.keys(holder.o).sort())")
        },
        ConformanceCase("a Value object's own order", .differs("a Swift dictionary has no order: JavaScriptCore takes the dictionary's (which changes from run to run), QuickJS sorts the keys")) { t in
            let object = t.context.makeObject()
            t.context.set("o", of: object, to: .object(["zeta": .number(1), "alpha": .number(2), "mid": .number(3)]))
            t.context.setGlobal("holder", to: object)
            t.evaluate("Object.keys(holder.o).join()")
        },
        ConformanceCase("identity") { t in
            let object = t.evaluate("var shared = { a: {} }; shared")!
            let first = object.property("a")?.scriptIdentity
            let second = t.context.global("shared")?.property("a")?.scriptIdentity
            t.note("same object, same identity: \(first != nil && first == second)")
            t.note("another object, another identity: \(first != object.scriptIdentity)")
            t.note("a number has none: \(t.context.evaluate("5")?.scriptIdentity == nil)")
            t.note("a string has none: \(t.context.evaluate("'s'")?.scriptIdentity == nil)")
            t.note("a function has one: \(t.context.evaluate("(function () {})")?.scriptIdentity != nil)")
        },
        ConformanceCase("properties and elements") { t in
            let array = t.evaluate("['a', 'b']")!
            t.note(t.describe(array.element(1)))
            t.note(t.describe(array.element(5)))
            t.note(t.describe(array.property("1")))
            t.note(t.describe(array.property("length")))
            let text = t.evaluate("'xyz'")!
            t.note(t.describe(text.property("length")))
            t.note(t.describe(text.element(1)))
            t.note(t.describe(t.context.evaluate("5")?.property("toFixed")?.isObject == true ? nil : t.context.evaluate("0")))
        },
        ConformanceCase("properties of undefined and null", .sameErrors) { t in
            t.note(t.describe(t.context.evaluate("undefined")?.property("x")))
            t.note(t.describe(t.context.evaluate("null")?.element(0)))
        },
        ConformanceCase("a getter that throws", .sameErrors) { t in
            let object = t.evaluate("({\n  get x() {\n    throw new RangeError('g');\n  }\n})")!
            t.note(t.describe(object.property("x")))
        },
        ConformanceCase("globals") { t in
            t.evaluate("var declared = 1; let scoped = 2; implicit = 3;")
            for name in ["declared", "scoped", "implicit", "missing", "Math", "undefined"] {
                t.note("\(name): \(t.describe(t.context.global(name)))")
            }
            t.context.setGlobal("given", to: t.context.makeObject())
            t.evaluate("typeof given")
        },
        ConformanceCase("set on objects that refuse") { t in
            let frozen = t.evaluate("var frozen = Object.freeze({ a: 1 }); frozen")!
            t.context.set("a", of: frozen, to: .number(2))
            t.context.set("b", of: frozen, to: .number(2))
            t.evaluate("JSON.stringify(frozen)")
            let readOnly = t.evaluate("var ro = Object.defineProperty({}, 'a', { value: 1, writable: false }); ro")!
            t.context.set("a", of: readOnly, to: .number(5))
            t.evaluate("ro.a")
            let setter = t.evaluate("var log = []; var withSetter = { set a(v) { log.push(v); } }; withSetter")!
            t.context.set("a", of: setter, to: .text("x"))
            t.evaluate("log.join()")
            let proxy = t.evaluate("var seen = []; var p = new Proxy({}, { set(t, k, v) { seen.push(k + '=' + v); return true; } }); p")!
            t.context.set("k", of: proxy, to: .number(1))
            t.evaluate("seen.join()")
        },
        ConformanceCase("a setter that throws", .sameErrors) { t in
            let object = t.evaluate("({ set a(v) { throw new TypeError('no ' + v); } })")!
            t.context.set("a", of: object, to: .number(1))
            t.note("still running")
        },
        ConformanceCase("keys") { t in
            for source in ["({ b: 1, a: 2, 2: 0, 1: 0 })", "[5, 6]", "Object.create({ inherited: 1 })", "Object.defineProperty({ v: 1 }, 'h', { value: 1 })",
                           "new Proxy({}, { ownKeys: () => ['z', 'y'], getOwnPropertyDescriptor: () => ({ value: 1, enumerable: true, configurable: true }) })",
                           "(function () {})", "({ [Symbol('s')]: 1, s: 2 })"] {
                t.note("\(source) → \(t.context.keys(of: t.context.evaluate("(\(source))")!))")
            }
        },
        ConformanceCase("keys after Object.keys is replaced") { t in
            t.context.evaluate("Object.keys = function () { return ['replaced']; };")
            t.note("\(t.context.keys(of: t.context.evaluate("({ a: 1 })")!))")
        },
        ConformanceCase("keys of a proxy that throws", .sameErrors) { t in
            t.note("\(t.context.keys(of: t.context.evaluate("new Proxy({}, { ownKeys() { throw new Error('k'); } })")!))")
        },
    ]

    // MARK: Exceptions

    static let exceptions: [ConformanceCase] = [
        .value("throw new Error('x')"),
        .value("\n\nthrow new TypeError('t')"),
        .value("throw 5"),
        .value("throw 'text'"),
        .value("throw null"),
        .value("throw { line: 42, toString() { return 'custom'; } }"),
        .value("throw { toString() { throw new Error('inner'); } }", .sameErrors),
        .value("var e = new Error('made');\n\nthrow e"),
        .value("function f() {\n  return g();\n}\nfunction g() {\n  throw new Error('deep');\n}\nf()"),
        .value("try { throw new Error('caught'); } catch (e) { 'handled ' + e.message }"),
        .value("null.x", .sameErrors),
        .value("\nundefinedFunction()", .sameErrors),
        .value("var a = ;", .sameErrors),
        .value("var ok = 1;\nvar fine = 2;\nvar broken = {;", .sameErrors),
        .value("JSON.parse('{')", .sameErrors),
        .value("\nJSON.parse('{\"a\":}')", .sameErrors),
        .value("new Array(-1)", .sameErrors),
        .value("(1).toFixed(200)", .sameErrors),
        .value("'use strict';\nundeclared = 1", .sameErrors),
        .value("const c = 1;\nc = 2", .sameErrors),
        .value("x.y.z", .sameErrors),
        .value("function deep(n) { return deep(n + 1) + 1; }\ndeep(0)", .sameErrors),
        .value("Promise.reject(new Error('unhandled')); 'after'"),
        .value("var o = { get v() { return this.w; }, get w() { return this.v; } };\ntry { o.v; 'no error' } catch (e) { e.name }", .differs("recursion through getters")),
        .value("var t = { toString() { return String(this) + 'x'; } };\ntry { String(t) } catch (e) { e.name }", .differs("recursion through toString")),
        .value("var p = new Proxy({}, { get: function (t, k, r) { return r[k]; } });\ntry { p.x; 'no error' } catch (e) { e.name }", .differs("recursion through a Proxy")),
        .value("class B { constructor() { throw new EvalError('ctor'); } }\nnew B()"),
        .value("Error.prototype.toString = function () { return 'replaced'; };\nthrow new Error('x')"),
        ConformanceCase("an exception in a function the context calls", .sameErrors) { t in
            let function = t.evaluate("(function (a) {\n  if (a > 1) {\n    return a.missing.deeper;\n  }\n  return a;\n})")!
            t.note(t.describe(t.context.call(function, [.plain(.number(1))])))
            t.note(t.describe(t.context.call(function, [.plain(.number(2))])))
        },
        ConformanceCase("the handler is only told once per exception") { t in
            t.evaluate("throw new Error('once')")
            t.evaluate("1")
        },
    ]

    // MARK: Calls

    static let calls: [ConformanceCase] = [
        ConformanceCase("call with every kind of argument") { t in
            let function = t.evaluate("(function () { return Array.prototype.map.call(arguments, function (a) { return typeof a + ':' + JSON.stringify(a, a && typeof a === 'object' && !Array.isArray(a) ? Object.keys(a).sort() : undefined); }); })")!
            let object = t.context.makeObject()
            t.context.set("k", of: object, to: .number(1))
            t.note(t.describe(t.context.call(function, [
                .value(object), .plain(.number(-0.0)), .plain(.text("t")), .plain(.bool(true)), .plain(.pulse(false)),
                .plain(.point(Point2(x: 1, y: 2))), .plain(.array([.number(1)])), .null,
            ])))
            t.note(t.describe(t.context.call(function, [])))
        },
        ConformanceCase("this in a called function") { t in
            t.note(t.describe(t.context.call(t.context.evaluate("(function () { return this === globalThis; })")!, [])))
            t.note(t.describe(t.context.call(t.context.evaluate("(function () { 'use strict'; return this === undefined ? 'undefined' : this === globalThis ? 'global' : typeof this; })")!, [])))
            t.note(t.describe(t.context.call(t.context.evaluate("(() => typeof this)")!, [])))
        },
        ConformanceCase("call something that is not a function", .sameErrors) { t in
            t.note(t.describe(t.context.call(t.context.evaluate("({})")!, [])))
            t.note(t.describe(t.context.call(t.context.evaluate("5")!, [])))
        },
        ConformanceCase("call a function that returns a value of each kind") { t in
            for source in ["undefined", "null", "1", "'s'", "[1]", "({ a: 1 })", "new Error('returned')"] {
                t.note(t.describe(t.context.call(t.context.evaluate("(function () { return \(source); })")!, [])))
            }
        },
        ConformanceCase("installed functions") { t in
            t.context.installFunction("swift") { arguments in
                .array(arguments.map { argument in
                    if argument.isString { return .text("string " + (argument.toString() ?? "")) }
                    if argument.isNumber { return .number(argument.toDouble() * 2) }
                    if argument.isBoolean { return .bool(!argument.toBool()) }
                    if argument.isArray { return .text("array \(argument.property("length")?.toDouble() ?? -1)") }
                    if argument.isNull { return .text("null") }
                    if argument.isUndefined { return .text("undefined") }
                    if argument.isObject { return .object(["keys": .text(argument.property("k")?.toString() ?? "")]) }
                    return .text("other")
                })
            }
            t.evaluate("swift('a', 2, true, [1, 2], null, undefined, { k: 'v' }, -0)")
            t.evaluate("swift()")
            t.evaluate("[typeof swift, swift.length, swift.call({}, 1)[0]]")
            t.context.installFunction("color") { _ in .color(ColorValue(hex: "#FF0000")!) }
            t.evaluate("JSON.stringify(color(), ['__type', 'hex'])")
        },
        ConformanceCase("an installed function that reads a throwing argument", .sameErrors) { t in
            t.context.installFunction("read") { arguments in .text(arguments.first?.toString() ?? "none") }
            t.evaluate("[read({ toString() { throw new Error('arg'); } }), 'continued']")
        },
        ConformanceCase("an installed function called from a promise job") { t in
            t.context.installFunction("count") { arguments in .number((arguments.first?.toDouble() ?? 0) + 1) }
            t.evaluate("var counted = 0; Promise.resolve(1).then(function (v) { counted = count(v); }); counted")
            t.evaluate("counted")
        },
    ]

    // MARK: Promise jobs

    static let jobs: [ConformanceCase] = [
        ConformanceCase("jobs run as evaluate returns") { t in
            t.evaluate("var r = 0; Promise.resolve().then(function () { r = 1; }); r")
            t.evaluate("r")
        },
        ConformanceCase("an async function finishes as the call returns") { t in
            let function = t.evaluate("var done = []; (async function (n) { await null; done.push(n); await null; done.push(n * 2); })")!
            t.context.call(function, [.plain(.number(3))])
            t.note(t.describe(t.context.global("done")))
            t.context.drainJobs()
            t.note(t.describe(t.context.global("done")))
        },
        ConformanceCase("jobs run as a property is read") { t in
            let object = t.evaluate("var later = []; ({ get v() { Promise.resolve().then(function () { later.push('job'); }); return 1; } })")!
            t.note(t.describe(object.property("v")))
            t.evaluate("later.join()")
        },
        ConformanceCase("a job that throws") { t in
            t.evaluate("var after = 0; Promise.resolve().then(function () { throw new Error('in job'); }).catch(function (e) { after = e.message; }); 1")
            t.evaluate("after")
        },
        ConformanceCase("an endless chain of jobs is stopped") { t in
            let stopped = t.context.runWithTimeLimit {
                t.context.evaluate("var spins = 0; (function spin() { spins++; Promise.resolve().then(spin); })();")
            }
            t.note("stopped \(stopped)")
        },
    ]

    // MARK: The time limit

    static let limits: [ConformanceCase] = [
        ConformanceCase("a loop that never ends") { t in
            let stopped = t.context.runWithTimeLimit { t.context.evaluate("while (true) {}") }
            t.note("stopped \(stopped)")
            t.evaluate("1 + 1")
        },
        ConformanceCase("a loop inside try is stopped all the same") { t in
            let stopped = t.context.runWithTimeLimit { t.context.evaluate("var caught = false; try { while (true) {} } catch (e) { caught = true; } finally { caught = 'finally'; }") }
            t.note("stopped \(stopped)")
            t.evaluate("caught")
        },
        ConformanceCase("a loop in a called function") { t in
            let function = t.evaluate("(function () { for (;;) {} })")!
            let stopped = t.context.runWithTimeLimit { t.context.call(function, []) }
            t.note("stopped \(stopped)")
            t.note(t.describe(t.context.call(t.context.evaluate("(function () { return 'again'; })")!, [])))
        },
        ConformanceCase("a loop in a getter") { t in
            let object = t.evaluate("({ get slow() { while (true) {} } })")!
            let stopped = t.context.runWithTimeLimit { t.note(t.describe(object.property("slow"))) }
            t.note("stopped \(stopped)")
        },
        ConformanceCase("a quick script is not stopped") { t in
            let stopped = t.context.runWithTimeLimit { t.context.evaluate("var s = 0; for (var i = 0; i < 100000; i++) s += i; s") }
            t.note("stopped \(stopped)")
            t.evaluate("s")
        },
        ConformanceCase("a loop outside runWithTimeLimit is stopped too") { t in
            t.evaluate("while (true) {}")
            t.evaluate("'after'")
        },
        ConformanceCase("a script's own deadline: the limit is per call") { t in
            let stopped = t.context.runWithTimeLimit {
                t.context.evaluate("var until = Date.now() + 150; while (Date.now() < until) {}")
                t.context.evaluate("'second'")
            }
            t.note("stopped \(stopped)")
        },
    ]

    // MARK: The language

    static let language: [ConformanceCase] = [
        "/(?<=a)b/.test('ab')", "/(?<year>\\d{4})/.exec('in 2024').groups.year", "/\\p{L}+/u.exec('héllo!')[0]",
        "'ß'.toUpperCase()", "'İ'.toLowerCase().length", "'a-b-c'.replaceAll('-', '+')", "'abc'.at(-1)",
        "[3, 1, 2].toSorted().join()", "[1, 2, 3].findLast(function (n) { return n < 3; })", "Object.entries({ a: 1, b: 2 }).flat().join()",
        "Array.from({ length: 3 }, function (_, i) { return i * i; }).join()", "[[1, [2]], [3]].flat(Infinity).join()",
        "JSON.stringify({ a: [1, { b: 2 }], c: 'é\\u2028' }, null, 2)", "JSON.stringify(-0)", "JSON.stringify({ d: new Date(0) })",
        "JSON.stringify('\\uD800')", "JSON.parse('[1, 2.5e3, \"x\"]')[1]",
        "(0.1).toFixed(20)", "(123.456).toPrecision(10)", "(1e21).toString()", "(255).toString(16)", "(0.5).toString(2)",
        "(-1.5e-7).toString()", "Number('0x1f')", "parseFloat('1e-7')", "parseInt('08')", "(25).toString(36)",
        "Math.max()", "Math.hypot(3, 4)", "Math.sin(1)", "Math.exp(1)", "Math.pow(2, 0.5)", "Math.atan2(1, 2)", "Math.cbrt(27)",
        "Math.round(-0.5)", "Math.fround(5.5)", "Math.clz32(1)", "Math.log10(1000)", "Math.expm1(1e-10)", "Math.tanh(0.5)",
        "typeof Math.random()", "Math.random() >= 0 && Math.random() < 1",
        "[10, 9, 1].sort().join()", "[5, 1, 4].sort(function (a, b) { return a - b; }).join()",
        "Array.prototype.concat.call(1, 2).length", "String.raw`a\\nb`", "`${1 + 1}`", "'abc'.padStart(6, '-')",
        "escape('ä ')", "encodeURIComponent('a b&é')", "decodeURIComponent('%F0%9F%98%80').length",
        "Object.getOwnPropertyNames(Object.getPrototypeOf([])).length > 30", "typeof globalThis", "typeof eval", "eval('1 + 2')",
        "new Function('a', 'return a * 2')(4)", "typeof Proxy", "typeof Reflect", "typeof WeakRef", "typeof FinalizationRegistry",
        "typeof Symbol.asyncIterator", "typeof BigInt", "typeof atob", "typeof btoa", "typeof Atomics", "typeof SharedArrayBuffer",
        "Date.UTC(2020, 0, 1)", "new Date(Date.UTC(2020, 0, 1)).toISOString()", "new Date('2020-01-01T00:00:00Z').getTime()",
        "Date.parse('2020-01-01')", "typeof Date.now()",
        "Object.groupBy ? Object.keys(Object.groupBy([1, 2, 3], function (n) { return n % 2 ? 'odd' : 'even'; })).join() : 'none'",
        "(function () { return typeof this; })()", "(function () { 'use strict'; return typeof this; })()",
        "Function.prototype.toString.call(function f(a) { return a; })", "(function (a, b) {}).length", "(function named() {}).name",
        "[1, 2, 3].includes(NaN)", "[NaN].includes(NaN)", "[NaN].indexOf(NaN)", "Object.is(-0, 0)", "1 / Math.min(0, -0)",
        "new Set([1, 1, 2]).size", "[...new Map([[1, 'a']]).values()].join()", "Array.isArray(new Proxy([], {}))",
        "typeof structuredClone", "typeof console", "typeof console.log",
        "(async function () {})() instanceof Promise", "typeof Promise.withResolvers", "typeof Array.fromAsync",
        "typeof Iterator", "typeof Set.prototype.union", "'x'.isWellFormed ? '\\uD800'.isWellFormed() : 'none'",
    ].map { ConformanceCase.value($0) } + [
        // What a script can see differ: each written down in the docs.
        .value("Object.getOwnPropertyNames(console).sort().join()", .differs("console")),
        .value("console.log('x', 1)", .differs("console")),
        .value("typeof WebAssembly", .differs("JavaScriptCore has WebAssembly; QuickJS does not")),
        .value("typeof Intl", .differs("JavaScriptCore has Intl; QuickJS does not")),
        .value("(1234567.891).toLocaleString()", .differs("no locales in QuickJS: toLocaleString is toString")),
        .value("new Date(2020, 0, 1).getTimezoneOffset()", .differs("the web module has no time zone: local time is UTC there (QuickJS on the Mac follows the Mac's)")),
        .value("new Date(0).toString()", .differs("Date's text differs (and the time zone, on the web)")),
        .value("new Date(0).toLocaleDateString()", .differs("no locales in QuickJS")),
        .value("'a'.localeCompare('B')", .differs("no locales in QuickJS: localeCompare compares code units")),
        .value("new Error('e').stack", .differs("stacks are written differently")),
        .value("typeof new Error('e').line", .differs("JavaScriptCore gives errors line, column and sourceURL; QuickJS gives lineNumber and columnNumber")),
        .value("function deep(n) { try { return deep(n + 1); } catch (e) { return n; } }\ndeep(0) > 1000", .differs("how deep a script may recurse")),
        .value("Object.getOwnPropertyNames(globalThis).sort().join()", .differs("the globals each engine has")),
        .value("String(Error.captureStackTrace)", .differs("function text of built-ins")),
        .value("String(Math.max)", .differs("function text of built-ins")),
        .value("(function () { try { null.f(); } catch (e) { return e.message; } })()", .differs("error messages are worded differently")),
    ]

    // MARK: Running them

    @Test(arguments: cases)
    func bothEnginesAgree(_ testCase: ConformanceCase) {
        let jsc = Transcript(Engines.javaScriptCore)
        testCase.run(jsc)
        let quick = Transcript(Engines.quickJS)
        testCase.run(quick)
        if ProcessInfo.processInfo.environment["TANGO_CONFORMANCE_PRINT"] != nil {
            print("CASE \(testCase.name)\n  JavaScriptCore: \(jsc.lines)\n  QuickJS:        \(quick.lines)")
        }
        switch testCase.match {
        case .exactly:
            #expect(quick.lines == jsc.lines, "\(testCase.name)\nJavaScriptCore: \(jsc.lines)\nQuickJS:        \(quick.lines)")
        case .sameErrors:
            #expect(quick.lines.map(withoutWords) == jsc.lines.map(withoutWords),
                    "\(testCase.name)\nJavaScriptCore: \(jsc.lines)\nQuickJS:        \(quick.lines)")
            if quick.lines != jsc.lines {
                print("words differ: \(testCase.name)\n  JavaScriptCore: \(jsc.lines)\n  QuickJS:        \(quick.lines)")
            }
        case let .differs(why):
            print("\(quick.lines == jsc.lines ? "same" : "differs") (\(why)): \(testCase.name)\n  JavaScriptCore: \(jsc.lines)\n  QuickJS:        \(quick.lines)")
        }
    }
}
