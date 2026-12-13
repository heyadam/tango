import Foundation
import PaperModel
@testable import PaperEngine
import PaperScriptQuickJS
import Synchronization

/// Called by `InstallQuickJS` as the test process loads.
@_cdecl("tango_tests_install_quickjs")
public func installQuickJSForTests() {
    QuickJSEngine.install()
}

/// The two engines, by name.
enum Engines {
    static let javaScriptCore: any ScriptEngine = JavaScriptCoreEngine()
    static let quickJS: any ScriptEngine = QuickJSEngine()

    /// Only one test at a time changes which engine `ScriptEngines.current` is.
    private static let lock = Mutex<Void>(())

    /// Runs `body` with `engine` installed for every script made in it, and puts back the
    /// engine that was there. Tests that do this run one at a time.
    static func with<T>(_ engine: any ScriptEngine, _ body: () throws -> T) rethrows -> T {
        try lock.withLock { _ in
            let previous = ScriptEngines.current
            ScriptEngines.current = engine
            defer { ScriptEngines.current = previous }
            return try body()
        }
    }

    /// The engine installed while no test has another in its place: read under the same
    /// lock, since tests run side by side and one may be inside `with` right now.
    static var installed: (any ScriptEngine)? {
        lock.withLock { _ in ScriptEngines.current }
    }
}
