import Foundation
import Testing
@testable import PaperEngine
import PaperScriptQuickJS

@Suite struct InstallTests {
    /// The engine's own suites (`NativeSuites/`) run on QuickJS unless asked not to.
    @Test func quickJSIsInstalledAsTheProcessLoads() {
        guard ProcessInfo.processInfo.environment["TANGO_SCRIPT_ENGINE"] != "javascriptcore" else { return }
        #expect(ScriptEngines.current is QuickJSEngine)
    }
}
