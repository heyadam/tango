#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import PaperModel

// JavaScriptCore behind `ScriptEngine`: the engine scripts run in on Apple platforms.
// Everything of JavaScriptCore the engine uses is in this file.

// JavaScriptCore's own limit on how long a script may run. It is part of the framework's
// C interface but not of the headers Swift sees.
@_silgen_name("JSContextGroupSetExecutionTimeLimit")
private func JSContextGroupSetExecutionTimeLimit(
    _ group: JSContextGroupRef, _ limit: Double,
    _ callback: (@convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool)?, _ context: UnsafeMutableRawPointer?
)

struct JavaScriptCoreEngine: ScriptEngine {
    func makeContext() -> (any ScriptContext)? {
        JavaScriptCoreContext()
    }
}

extension JSValue: ScriptValue {
    public func property(_ key: String) -> (any ScriptValue)? {
        objectForKeyedSubscript(key)
    }

    public func element(_ index: Int) -> (any ScriptValue)? {
        objectAtIndexedSubscript(index)
    }

    public var scriptIdentity: Int? {
        isObject ? jsValueRef.map { Int(bitPattern: $0) } : nil
    }
}

final class JavaScriptCoreContext: ScriptContext {
    private let context: JSContext
    private let watchdog: JavaScriptCoreWatchdog
    private let objectKeys: JSValue?

    init?() {
        guard let context = JSContext() else { return nil }
        self.context = context
        self.watchdog = JavaScriptCoreWatchdog(context)
        self.objectKeys = context.objectForKeyedSubscript("Object")?.objectForKeyedSubscript("keys")
    }

    var exceptionHandler: ((ScriptException) -> Void)? {
        didSet {
            guard let handler = exceptionHandler else {
                context.exceptionHandler = nil
                return
            }
            context.exceptionHandler = { _, exception in
                let line = exception?.objectForKeyedSubscript("line")
                handler(ScriptException(
                    message: exception?.toString() ?? "The script failed.",
                    line: line?.isNumber == true ? Int(line!.toInt32()) : nil
                ))
            }
        }
    }

    @discardableResult
    func evaluate(_ source: String) -> (any ScriptValue)? {
        context.evaluateScript(source)
    }

    func global(_ name: String) -> (any ScriptValue)? {
        context.objectForKeyedSubscript(name)
    }

    func setGlobal(_ name: String, to value: any ScriptValue) {
        context.setObject(Self.js(value), forKeyedSubscript: name as NSString)
    }

    func makeObject() -> any ScriptValue {
        JSValue(newObjectIn: context)!
    }

    func set(_ key: String, of object: any ScriptValue, to value: Value) {
        Self.js(object).setObject(Self.object(from: value), forKeyedSubscript: key as NSString)
    }

    @discardableResult
    func call(_ function: any ScriptValue, _ arguments: [ScriptArgument]) -> (any ScriptValue)? {
        Self.js(function).call(withArguments: arguments.map { argument -> Any in
            switch argument {
            case let .value(value): Self.js(value)
            case let .plain(value): Self.object(from: value)
            case .null: NSNull()
            }
        })
    }

    func keys(of object: any ScriptValue) -> [String] {
        objectKeys?.call(withArguments: [Self.js(object)])?.toArray() as? [String] ?? []
    }

    func installFunction(_ name: String, _ body: @escaping ([any ScriptValue]) -> Value) {
        let block: @convention(block) () -> Any = {
            let arguments = JSContext.currentArguments() as? [JSValue] ?? []
            return Self.object(from: body(arguments))
        }
        context.setObject(block, forKeyedSubscript: name as NSString)
    }

    func runWithTimeLimit(_ body: () -> Void) -> Bool {
        watchdog.run(body)
    }

    /// JavaScriptCore runs promise jobs as the outermost call into it returns.
    func drainJobs() {}

    private static func js(_ value: any ScriptValue) -> JSValue {
        // Every value this context hands out is a JSValue.
        unsafeDowncast(value, to: JSValue.self)
    }

    /// A value as JavaScriptCore makes it into JavaScript: Foundation values, which it
    /// bridges.
    static func object(from value: Value) -> Any {
        switch value {
        case let .number(number): return number
        case let .bool(flag): return flag
        case let .pulse(on): return on
        case let .text(text): return text
        case let .color(color): return ["hex": color.hex, "__type": "color"]
        case let .point(point): return ["x": point.x, "y": point.y, "__type": "point"]
        case let .size(size): return ["width": size.width, "height": size.height, "__type": "size"]
        case let .array(items): return items.map { object(from: $0) }
        case let .object(fields): return fields.mapValues { object(from: $0) }
        }
    }
}

/// Attaches JavaScriptCore's execution time limit to a context and records when JSC
/// actually terminates a runaway script, avoiding wall-clock `Date()` false positives.
package final class JavaScriptCoreWatchdog {
    private let context: JSContext
    private let timedOut: UnsafeMutablePointer<Bool>

    package init(_ context: JSContext, seconds: Double? = nil) {
        self.context = context
        self.timedOut = .allocate(capacity: 1)
        self.timedOut.initialize(to: false)
        JSContextGroupSetExecutionTimeLimit(
            JSContextGetGroup(context.jsGlobalContextRef),
            seconds ?? Script.timeLimit,
            { _, pointer in
                pointer?.assumingMemoryBound(to: Bool.self).pointee = true
                return true
            },
            timedOut
        )
    }

    /// Runs `body` and returns true if JavaScriptCore terminated execution for exceeding `timeLimit`.
    @discardableResult
    package func run(_ body: () -> Void) -> Bool {
        timedOut.pointee = false
        body()
        return timedOut.pointee
    }

    deinit {
        JSContextGroupSetExecutionTimeLimit(JSContextGetGroup(context.jsGlobalContextRef), Script.timeLimit, nil, nil)
        timedOut.deinitialize(count: 1)
        timedOut.deallocate()
    }
}

extension Script {
    /// JavaScriptCore's time limit for a context of the caller's own (the editor's mesh
    /// programs): the one the engine's JavaScriptCore contexts run under.
    package typealias Watchdog = JavaScriptCoreWatchdog
}
#endif
