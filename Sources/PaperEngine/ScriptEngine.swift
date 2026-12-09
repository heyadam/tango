import PaperModel
import Synchronization

// The seam between the engine and whatever runs JavaScript. JavaScript patches
// (`Script.Instance`) and extensions' drawn views (`DrawScript`) are written against these
// protocols only; JavaScriptCore is one implementation (`ScriptEngineJSC.swift`), the
// default on Apple platforms. A host with no JavaScriptCore (the web) installs its own in
// `ScriptEngines.current` before any document is compiled: `PatchRegistry` reads a
// script's ports, by running it, as it compiles.
//
// What an implementation must do as JavaScriptCore does:
//
// - Pending promise jobs (microtasks) run before an outermost call into the context
//   returns: `evaluate`, `call`, reading or writing a property. The engine also calls
//   `drainJobs()` where it relies on that (after settling a script's requests, and after
//   its function ran), so an engine that only runs jobs when asked works too.
// - `runWithTimeLimit` ends whatever the body entered into the context once it has run
//   for `Script.timeLimit` seconds in all, jobs included, and says so. An ended script is
//   never entered again by the engine, so the context need not be left usable.
// - A value thrown and not caught reaches `exceptionHandler` and the call gives nil.
// - Every context is its own world: nothing one script sets is seen by another.

/// A JavaScript value held by a context. It is only ever handed back to the context that
/// made it.
public protocol ScriptValue: AnyObject {
    var isUndefined: Bool { get }
    var isNull: Bool { get }
    var isBoolean: Bool { get }
    var isNumber: Bool { get }
    var isString: Bool { get }
    var isArray: Bool { get }
    /// True for arrays and functions too.
    var isObject: Bool { get }
    /// JavaScript's truthiness.
    func toBool() -> Bool
    /// JavaScript's `Number(value)`.
    func toDouble() -> Double
    /// JavaScript's `String(value)`.
    func toString() -> String!
    /// `value[key]`, which can run a getter or a Proxy's trap.
    func property(_ key: String) -> (any ScriptValue)?
    /// `value[index]`.
    func element(_ index: Int) -> (any ScriptValue)?
    /// The same for the same object every time it is read, while it lives; nil for a value
    /// that is not an object. Reading a value back uses it to stop at a cycle.
    var scriptIdentity: Int? { get }
}

/// What is handed to a function called in a script.
public enum ScriptArgument {
    /// A value the context made.
    case value(any ScriptValue)
    /// A value made into JavaScript the way `Value` is: a number, a boolean (a pulse is
    /// one too), text, an object with `__type` for a point, size or color, an array or
    /// a plain object.
    case plain(Value)
    case null
}

/// A value a script threw and did not catch.
public struct ScriptException: Sendable, Hashable {
    /// `String(thrown)`, as "TypeError: x is not a function".
    public var message: String
    /// The line it was thrown at, when known.
    public var line: Int?

    public init(message: String, line: Int? = nil) {
        self.message = message
        self.line = line
    }
}

/// One JavaScript world: its globals, and the scripts run in it. Used from one thread at a
/// time.
public protocol ScriptContext: AnyObject {
    /// Runs `source` at the top level and gives its completion value.
    @discardableResult
    func evaluate(_ source: String) -> (any ScriptValue)?
    /// `globalThis[name]`.
    func global(_ name: String) -> (any ScriptValue)?
    /// `globalThis[name] = value`.
    func setGlobal(_ name: String, to value: any ScriptValue)
    /// `{}`.
    func makeObject() -> any ScriptValue
    /// `object[key] = value`, with the value made as `ScriptArgument.plain` makes it.
    /// It can run a setter or a Proxy's trap.
    func set(_ key: String, of object: any ScriptValue, to value: Value)
    /// `function(...arguments)`, with `this` undefined.
    @discardableResult
    func call(_ function: any ScriptValue, _ arguments: [ScriptArgument]) -> (any ScriptValue)?
    /// `Object.keys(object)`, as `Object.keys` was when the context was made: a script
    /// that replaces it does not change what is read.
    func keys(of object: any ScriptValue) -> [String]
    /// A global function that calls back into Swift.
    func installFunction(_ name: String, _ body: @escaping ([any ScriptValue]) -> Value)
    /// Told of every exception a script throws and does not catch.
    var exceptionHandler: ((ScriptException) -> Void)? { get set }
    /// Runs `body`, ending what it runs in the context after `Script.timeLimit` seconds.
    /// Returns true when it had to.
    func runWithTimeLimit(_ body: () -> Void) -> Bool
    /// Runs the promise jobs that are waiting. JavaScriptCore has already run them.
    func drainJobs()
}

/// What makes contexts.
public protocol ScriptEngine: Sendable {
    /// A new context, or nil when none can be made.
    func makeContext() -> (any ScriptContext)?
}

/// The engine scripts run in.
public enum ScriptEngines {
    private static let installed = Mutex<(any ScriptEngine)?>(builtIn)

    /// The engine every script made from now on runs in. JavaScriptCore where there is
    /// one; elsewhere nil until a host installs one, and scripts say JavaScript is not
    /// available. Install it before any document is compiled.
    public static var current: (any ScriptEngine)? {
        get { installed.withLock { $0 } }
        set { installed.withLock { $0 = newValue } }
    }

    #if canImport(JavaScriptCore)
    static let builtIn: (any ScriptEngine)? = JavaScriptCoreEngine()
    #else
    static let builtIn: (any ScriptEngine)? = nil
    #endif

    /// A new context in the current engine.
    static func makeContext() -> (any ScriptContext)? {
        current?.makeContext()
    }
}
