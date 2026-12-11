// Installs QuickJS as the engine every script runs in, as the test process loads and
// before any suite runs: the engine's own script suites (`NativeSuites/`) then run on it.
// `TANGO_SCRIPT_ENGINE=javascriptcore` leaves JavaScriptCore, to run them as the Mac does.
#include <stdlib.h>
#include <string.h>

// In ScriptConformanceTests (`Support.swift`).
extern void tango_tests_install_quickjs(void);

__attribute__((constructor)) static void install(void) {
    const char *engine = getenv("TANGO_SCRIPT_ENGINE");
    if (engine && strcmp(engine, "javascriptcore") == 0) return;
    tango_tests_install_quickjs();
}
