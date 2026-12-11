import CQuickJS
import PaperEngine
import PaperModel

// QuickJS behind `ScriptEngine`: the engine scripts run in where there is no JavaScriptCore
// (the web player, built into its WebAssembly module). It runs as `ScriptEngineJSC.swift`
// runs JavaScriptCore, point by point, so a prototype's scripts do the same on the web as
// on the Mac; `Web/Tests/ScriptConformanceTests` holds the two side by side.
//
// - Every context has a runtime of its own, as every JSContext has a virtual machine of
//   its own: its own heap, garbage, promise jobs and time limit.
// - Nothing is in a context but the language: no `std` or `os` module, no host objects but
//   what `Script.swift` and `Drawing.swift` install. Running inside the module's memory, a
//   script cannot reach the page.
// - Memory: `contextMemory` bytes a context, `totalMemory` for all of them together. A
//   script past either gets an out-of-memory error, not the page's memory.
// - The stack: `stackSize` bytes at most, measured from where the engine enters.

/// The engine. Install it before any document is compiled.
public struct QuickJSEngine: ScriptEngine {
    /// What one context may hold.
    public static let contextMemory = 64 << 20
    /// What all contexts together may hold.
    public static let totalMemory = 256 << 20
    /// The most of the stack JavaScript may use, from where the engine was entered. In a
    /// browser the engine's own stack must not run out first: a script that recursed past
    /// it would stop the whole module, not just the script.
    public static let stackSize = 384 << 10

    public init() {
        tqjs_set_total_limit(Self.totalMemory)
    }

    /// Makes QuickJS the engine every script made from now on runs in.
    public static func install() {
        ScriptEngines.current = QuickJSEngine()
    }

    public func makeContext() -> (any ScriptContext)? {
        QuickJSContext()
    }

    /// What all contexts hold now, in bytes.
    public static var allocatedMemory: Int { tqjs_total_allocated() }
}

/// A value held by a `QuickJSContext`: one reference, given back when it goes.
final class QuickJSValue: ScriptValue {
    let context: QuickJSContext
    let raw: JSValue

    /// Takes over `raw`'s reference.
    init(_ context: QuickJSContext, owning raw: JSValue) {
        self.context = context
        self.raw = raw
    }

    deinit {
        JS_FreeValue(context.ctx, raw)
    }

    var isUndefined: Bool { JS_IsUndefined(raw) }
    var isNull: Bool { JS_IsNull(raw) }
    var isBoolean: Bool { JS_IsBool(raw) }
    var isNumber: Bool { JS_IsNumber(raw) }
    var isString: Bool { JS_IsString(raw) }
    var isArray: Bool { JS_IsArray(raw) }
    var isObject: Bool { JS_IsObject(raw) }

    func toBool() -> Bool {
        context.enter { JS_ToBool(context.ctx, raw) > 0 }
    }

    func toDouble() -> Double {
        context.enter { context.number(raw) }
    }

    func toString() -> String! {
        context.enter { context.string(raw) }
    }

    func property(_ key: String) -> (any ScriptValue)? {
        context.enter { context.get(key, of: raw) }
    }

    func element(_ index: Int) -> (any ScriptValue)? {
        context.enter {
            context.read(JS_GetPropertyInt64(context.ctx, raw, Int64(index)), of: raw)
        }
    }

    var scriptIdentity: Int? {
        let identity = tqjs_object_identity(raw)
        return identity == 0 ? nil : Int(bitPattern: identity)
    }
}

/// The C function every installed function calls: it finds its context and the Swift
/// function by number.
private let installedFunction: tqjs_callback = { ctx, id, argc, argv in
    guard let ctx, let opaque = JS_GetContextOpaque(ctx) else { return tqjs_undefined() }
    let context = Unmanaged<QuickJSContext>.fromOpaque(opaque).takeUnretainedValue()
    return context.callInstalled(Int(id), Int(argc), argv)
}

final class QuickJSContext: ScriptContext {
    let rt: OpaquePointer
    let ctx: OpaquePointer
    /// `Object.keys`, `Number`, and `(o, k, v) => { o[k] = v }` in sloppy mode (an
    /// assignment that fails is not an error, as with JavaScriptCore's own), kept as the
    /// context was made.
    private var objectKeys = tqjs_undefined()
    private var toNumber = tqjs_undefined()
    private var assign = tqjs_undefined()
    /// How deep reports are nested: reading what was thrown can throw again.
    private var reporting = 0
    private var functions: [([any ScriptValue]) -> Value] = []
    /// How deep calls into the context are nested: work done as the outermost one returns
    /// (promise jobs) and the stack measured as it starts happen at 0 only.
    private var depth = 0
    /// True inside `runWithTimeLimit`, whose deadline covers everything in it.
    private var limited = false

    var exceptionHandler: ((ScriptException) -> Void)?

    /// The name scripts have in errors' stacks, where a line is read from.
    static let fileName = "script"

    init?() {
        guard let rt = tqjs_new_runtime(QuickJSEngine.contextMemory) else { return nil }
        guard let ctx = JS_NewContext(rt) else {
            tqjs_free_runtime(rt)
            return nil
        }
        self.rt = rt
        self.ctx = ctx
        JS_SetContextOpaque(ctx, Unmanaged.passUnretained(self).toOpaque())
        enter {
            JS_FreeValue(ctx, evaluateQuietly(Self.setup))
            objectKeys = evaluateQuietly("Object.keys")
            toNumber = evaluateQuietly("Number")
            assign = evaluateQuietly("(function (o, k, v) { o[k] = v; })")
        }
    }

    /// The globals made like JavaScriptCore's: what a browser adds and JavaScriptCore's
    /// contexts do not have goes, and `console` comes, with every method doing nothing, as
    /// JavaScriptCore's prints nowhere a person sees.
    static let setup = """
    (function () {
      delete globalThis.performance;
      delete globalThis.atob;
      delete globalThis.btoa;
      delete globalThis.DOMException;
      delete globalThis.SharedArrayBuffer;
      var console = {};
      ["assert", "clear", "count", "countReset", "debug", "dir", "dirxml", "error", "group", "groupCollapsed",
       "groupEnd", "info", "log", "profile", "profileEnd", "record", "recordEnd", "screenshot", "table",
       "takeHeapSnapshot", "time", "timeEnd", "timeLog", "timeStamp", "trace", "warn"].forEach(function (name) {
        console[name] = { [name]: function () {} }[name];
      });
      Object.defineProperty(globalThis, "console", { value: console, writable: true, configurable: true, enumerable: false });
    })();
    """

    deinit {
        JS_FreeValue(ctx, objectKeys)
        JS_FreeValue(ctx, toNumber)
        JS_FreeValue(ctx, assign)
        JS_FreeContext(ctx)
        tqjs_free_runtime(rt)
    }

    // MARK: ScriptContext

    @discardableResult
    func evaluate(_ source: String) -> (any ScriptValue)? {
        enter {
            let result = source.withCString { text in
                JS_Eval(ctx, text, source.utf8.count, Self.fileName, Int32(JS_EVAL_TYPE_GLOBAL))
            }
            return wrap(result)
        }
    }

    func global(_ name: String) -> (any ScriptValue)? {
        enter {
            let global = JS_GetGlobalObject(ctx)
            defer { JS_FreeValue(ctx, global) }
            return get(name, of: global)
        }
    }

    func setGlobal(_ name: String, to value: any ScriptValue) {
        enter {
            let global = JS_GetGlobalObject(ctx)
            defer { JS_FreeValue(ctx, global) }
            store(name, of: global, JS_DupValue(ctx, own(value).raw))
        }
    }

    func makeObject() -> any ScriptValue {
        QuickJSValue(self, owning: JS_NewObject(ctx))
    }

    func set(_ key: String, of object: any ScriptValue, to value: Value) {
        enter {
            store(key, of: own(object).raw, make(value))
        }
    }

    @discardableResult
    func call(_ function: any ScriptValue, _ arguments: [ScriptArgument]) -> (any ScriptValue)? {
        enter {
            var values = arguments.map { argument -> JSValue in
                switch argument {
                case let .value(value): JS_DupValue(ctx, own(value).raw)
                case let .plain(value): make(value)
                case .null: tqjs_null()
                }
            }
            defer { for value in values { JS_FreeValue(ctx, value) } }
            // JavaScriptCore gives nil for what is not a function, and says nothing.
            guard JS_IsFunction(ctx, own(function).raw) else { return nil }
            // JavaScriptCore calls with the global object for `this` when none is given.
            let global = JS_GetGlobalObject(ctx)
            defer { JS_FreeValue(ctx, global) }
            let result = values.withUnsafeMutableBufferPointer { buffer in
                JS_Call(ctx, own(function).raw, global, Int32(buffer.count), buffer.baseAddress)
            }
            return wrap(result)
        }
    }

    func keys(of object: any ScriptValue) -> [String] {
        enter {
            var argument = JS_DupValue(ctx, own(object).raw)
            defer { JS_FreeValue(ctx, argument) }
            let result = JS_Call(ctx, objectKeys, tqjs_undefined(), 1, &argument)
            guard !caught(result) else { return [] }
            defer { JS_FreeValue(ctx, result) }
            // As JavaScriptCore's `toArray() as? [String]`: every one a string, or none.
            let length = JS_GetPropertyStr(ctx, result, "length")
            let count = number(length)
            JS_FreeValue(ctx, length)
            guard count.isFinite, count >= 1 else { return [] }
            var keys: [String] = []
            for index in 0..<Int64(count) {
                let key = JS_GetPropertyInt64(ctx, result, index)
                defer { JS_FreeValue(ctx, key) }
                guard JS_IsString(key), let text = string(key) else { return [] }
                keys.append(text)
            }
            return keys
        }
    }

    func installFunction(_ name: String, _ body: @escaping ([any ScriptValue]) -> Value) {
        enter {
            functions.append(body)
            let function = tqjs_new_function(ctx, name, Int32(functions.count - 1), installedFunction)
            guard !caught(function) else { return }
            let global = JS_GetGlobalObject(ctx)
            defer { JS_FreeValue(ctx, global) }
            store(name, of: global, function)
        }
    }

    func runWithTimeLimit(_ body: () -> Void) -> Bool {
        guard !limited else {
            body()
            return false
        }
        limited = true
        tqjs_clear_interrupted(rt)
        tqjs_arm(rt, Script.timeLimit)
        body()
        tqjs_set_deadline(rt, 0)
        limited = false
        let stopped = tqjs_was_interrupted(rt) != 0
        tqjs_clear_interrupted(rt)
        return stopped
    }

    /// Jobs have run already, as the outermost call into the context returned.
    func drainJobs() {
        enter {}
    }

    // MARK: Entering

    /// Runs `body`, which calls into QuickJS. The outermost call measures the stack from
    /// here, has the time limit (its own, outside `runWithTimeLimit`: JavaScriptCore's
    /// watchdog stops every call), and runs the promise jobs waiting as it returns.
    func enter<T>(_ body: () -> T) -> T {
        let outermost = depth == 0
        var ownDeadline = false
        if outermost {
            tqjs_enter(rt, QuickJSEngine.stackSize)
            if !limited {
                tqjs_arm(rt, Script.timeLimit)
                ownDeadline = true
            }
        }
        depth += 1
        let result = body()
        if outermost { runJobs() }
        depth -= 1
        if ownDeadline { tqjs_set_deadline(rt, 0) }
        return result
    }

    private func runJobs() {
        while JS_IsJobPending(rt) {
            var jobContext: OpaquePointer?
            let ran = JS_ExecutePendingJob(rt, &jobContext)
            if ran < 0 {
                // Not reported, as JavaScriptCore does not report what its jobs throw (a
                // promise's own job never does: what it throws rejects the promise).
                JS_FreeValue(ctx, JS_GetException(ctx))
                // Stopped: what is left waits, and runs under a time limit too if it ever does.
                if tqjs_was_interrupted(rt) != 0 { return }
            }
            if ran == 0 { return }
        }
    }

    // MARK: Installed functions

    func callInstalled(_ id: Int, _ count: Int, _ argv: UnsafeMutablePointer<JSValue>?) -> JSValue {
        guard id >= 0, id < functions.count else { return tqjs_undefined() }
        var arguments: [any ScriptValue] = []
        if let argv {
            for index in 0..<count {
                arguments.append(QuickJSValue(self, owning: JS_DupValue(ctx, argv[index])))
            }
        }
        let body = functions[id]
        let result = enter { body(arguments) }
        return make(result)
    }

    // MARK: Values

    func own(_ value: any ScriptValue) -> QuickJSValue {
        // Every value this context hands out is one of these.
        unsafeDowncast(value, to: QuickJSValue.self)
    }

    /// A value QuickJS answered with: an exception is reported and undefined given in its
    /// place, as JavaScriptCore's Objective-C interface does.
    func wrap(_ value: JSValue) -> QuickJSValue {
        if caught(value) { return QuickJSValue(self, owning: tqjs_undefined()) }
        return QuickJSValue(self, owning: value)
    }

    /// True, after reporting it, when `value` says an exception was thrown.
    private func caught(_ value: JSValue) -> Bool {
        guard tqjs_is_exception(value) != 0 else { return false }
        report()
        return true
    }

    func get(_ key: String, of object: JSValue) -> QuickJSValue? {
        let atom = atom(key)
        defer { JS_FreeAtom(ctx, atom) }
        return read(JS_GetProperty(ctx, object, atom), of: object)
    }

    /// What reading a property of `object` gave, as JavaScriptCore gives it: reading one of
    /// undefined or null is reported, and gives undefined; a getter (or a Proxy) that
    /// throws, or is stopped, gives nil, and nothing is reported.
    func read(_ value: JSValue, of object: JSValue) -> QuickJSValue? {
        guard tqjs_is_exception(value) != 0 else { return QuickJSValue(self, owning: value) }
        if JS_IsUndefined(object) || JS_IsNull(object) { return wrap(value) }
        JS_FreeValue(ctx, JS_GetException(ctx))
        return nil
    }

    /// `object[key] = value`, taking over `value`'s reference. What a setter (or a Proxy)
    /// throws is not reported, as with JavaScriptCore.
    private func store(_ key: String, of object: JSValue, _ value: JSValue) {
        var arguments = [JS_DupValue(ctx, object), makeString(key), value]
        defer { for argument in arguments { JS_FreeValue(ctx, argument) } }
        let result = arguments.withUnsafeMutableBufferPointer { buffer in
            JS_Call(ctx, assign, tqjs_undefined(), 3, buffer.baseAddress)
        }
        if tqjs_is_exception(result) != 0 {
            JS_FreeValue(ctx, JS_GetException(ctx))
        } else {
            JS_FreeValue(ctx, result)
        }
    }

    private func atom(_ key: String) -> JSAtom {
        var key = key
        return key.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) { JS_NewAtomLen(ctx, $0.baseAddress, $0.count) }
        }
    }

    /// `Number(value)`; NaN, after reporting it, when that throws.
    func number(_ value: JSValue) -> Double {
        var result = 0.0
        if JS_IsBigInt(value) {
            // ToNumber throws for a big integer; JavaScriptCore's conversion, like Number(),
            // does not.
            var argument = value
            let converted = JS_Call(ctx, toNumber, tqjs_undefined(), 1, &argument)
            guard !caught(converted) else { return .nan }
            defer { JS_FreeValue(ctx, converted) }
            return JS_ToFloat64(ctx, &result, converted) < 0 ? .nan : result
        }
        if JS_ToFloat64(ctx, &result, value) < 0 {
            report()
            return .nan
        }
        return result
    }

    /// `String(value)`; nil, after reporting it, when that throws.
    func string(_ value: JSValue) -> String? {
        let text = JS_ToString(ctx, value)
        if caught(text) { return nil }
        defer { JS_FreeValue(ctx, text) }
        return Self.read(text, in: ctx)
    }

    /// A string's text. A lone surrogate, which a Swift string cannot hold, becomes U+FFFD,
    /// as it does when JavaScriptCore's string is bridged.
    static func read(_ string: JSValue, in ctx: OpaquePointer) -> String? {
        var length = 0
        guard let bytes = JS_ToCStringLen2(ctx, &length, string, false) else { return nil }
        defer { JS_FreeCString(ctx, bytes) }
        let buffer = UnsafeRawBufferPointer(start: bytes, count: length)
        if let text = String(validating: buffer, as: UTF8.self) { return text }
        var units = 0
        guard let utf16 = JS_ToCStringLenUTF16(ctx, &units, string) else { return nil }
        defer { JS_FreeCStringUTF16(ctx, utf16) }
        return String(decoding: UnsafeBufferPointer(start: utf16, count: units), as: UTF16.self)
    }

    private func makeString(_ text: String) -> JSValue {
        var text = text
        return text.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) { JS_NewStringLen(ctx, $0.baseAddress, $0.count) }
        }
    }

    /// A value made into JavaScript as JavaScriptCore makes the Foundation values
    /// `JavaScriptCoreContext.object(from:)` gives it.
    func make(_ value: Value) -> JSValue {
        switch value {
        case let .number(number): return tqjs_number(number)
        case let .bool(flag), let .pulse(flag): return tqjs_bool(flag ? 1 : 0)
        case let .text(text): return makeString(text)
        case let .color(color): return makeObject([("hex", .text(color.hex)), ("__type", .text("color"))])
        case let .point(point):
            return makeObject([("x", .number(point.x)), ("y", .number(point.y)), ("__type", .text("point"))])
        case let .size(size):
            return makeObject([("width", .number(size.width)), ("height", .number(size.height)), ("__type", .text("size"))])
        case let .array(items):
            let array = JS_NewArray(ctx)
            guard tqjs_is_exception(array) == 0 else { return clearAndUndefined() }
            for (index, item) in items.enumerated() {
                JS_DefinePropertyValueUint32(ctx, array, UInt32(truncatingIfNeeded: index), make(item), propertyFlags)
            }
            return array
        case let .object(fields):
            // A dictionary has no order; JavaScriptCore takes the one it is enumerated in.
            // Here it is the keys' own, so a script sees the same order every time.
            return makeObject(fields.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        }
    }

    /// Configurable, writable and enumerable: an ordinary property.
    private let propertyFlags = Int32(JS_PROP_CONFIGURABLE | JS_PROP_WRITABLE | JS_PROP_ENUMERABLE)

    private func makeObject(_ fields: [(String, Value)]) -> JSValue {
        let object = JS_NewObject(ctx)
        guard tqjs_is_exception(object) == 0 else { return clearAndUndefined() }
        for (key, value) in fields {
            let atom = atom(key)
            JS_DefinePropertyValue(ctx, object, atom, make(value), propertyFlags)
            JS_FreeAtom(ctx, atom)
        }
        return object
    }

    /// Out of memory while making a value: what JavaScriptCore would not have run into.
    private func clearAndUndefined() -> JSValue {
        report()
        return tqjs_undefined()
    }

    // MARK: Exceptions

    /// Hands the exception thrown to `exceptionHandler`, as `JavaScriptCoreContext` does:
    /// `String(exception)` and `exception.line`. Reading those can go wrong as it does
    /// there: the line of null or undefined is an error of its own, reported first, and so
    /// is what a throwing `toString` throws.
    private func report() {
        let exception = JS_GetException(ctx)
        defer { JS_FreeValue(ctx, exception) }
        guard let handler = exceptionHandler, reporting < 4 else { return }
        reporting += 1
        defer { reporting -= 1 }
        if JS_IsUncatchableError(exception) && tqjs_was_interrupted(rt) != 0 {
            handler(ScriptException(message: Self.terminated))
            return
        }
        if JS_IsNull(exception) || JS_IsUndefined(exception) {
            handler(ScriptException(message: "TypeError: \(JS_IsNull(exception) ? "null" : "undefined") is not an object"))
        }
        let line = line(of: exception)
        var message: String?
        let text = JS_ToString(ctx, exception)
        if tqjs_is_exception(text) != 0 {
            report()
        } else {
            message = Self.read(text, in: ctx)
            JS_FreeValue(ctx, text)
        }
        handler(ScriptException(message: message ?? "The script failed.", line: line))
    }

    /// What JavaScriptCore reports when its watchdog stops a script.
    static let terminated = "JavaScript execution terminated."

    /// `exception.line`, which JavaScriptCore gives every error; for QuickJS's own errors,
    /// the first line of the script its stack names.
    private func line(of exception: JSValue) -> Int? {
        guard !JS_IsNull(exception), !JS_IsUndefined(exception) else { return nil }
        let line = JS_GetPropertyStr(ctx, exception, "line")
        defer { JS_FreeValue(ctx, line) }
        if tqjs_is_exception(line) != 0 {
            JS_FreeValue(ctx, JS_GetException(ctx))
            return nil
        }
        if JS_IsNumber(line) {
            var value = 0.0
            JS_ToFloat64(ctx, &value, line)
            return Int(Self.toInt32(value))
        }
        guard JS_IsError(exception) else { return nil }
        let stack = JS_GetPropertyStr(ctx, exception, "stack")
        defer { JS_FreeValue(ctx, stack) }
        if tqjs_is_exception(stack) != 0 {
            JS_FreeValue(ctx, JS_GetException(ctx))
            return nil
        }
        guard JS_IsString(stack) else { return nil }
        var length = 0
        guard let bytes = JS_ToCStringLen2(ctx, &length, stack, false) else { return nil }
        defer { JS_FreeCString(ctx, bytes) }
        let found = tqjs_line_in_stack(bytes, length, Self.fileName)
        return found >= 0 ? Int(found) : nil
    }

    /// JavaScript's ToInt32, as JavaScriptCore's `toInt32` reads a number.
    static func toInt32(_ value: Double) -> Int32 {
        guard value.isFinite else { return 0 }
        let wrapped = value.rounded(.towardZero).truncatingRemainder(dividingBy: 4_294_967_296)
        let positive = wrapped < 0 ? wrapped + 4_294_967_296 : wrapped
        return Int32(bitPattern: UInt32(positive))
    }

    /// Runs `source` and gives its value; anything thrown is dropped. For the context's own
    /// set-up only.
    private func evaluateQuietly(_ source: String) -> JSValue {
        let result = source.withCString { JS_Eval(ctx, $0, source.utf8.count, "setup", Int32(JS_EVAL_TYPE_GLOBAL)) }
        if tqjs_is_exception(result) != 0 {
            JS_FreeValue(ctx, JS_GetException(ctx))
            return tqjs_undefined()
        }
        return result
    }
}
