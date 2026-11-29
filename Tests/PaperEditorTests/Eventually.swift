import Foundation

/// Waits on the main actor until `condition` holds or `seconds` have passed, and says which.
///
/// For work that finishes on its own schedule (a socket, a process, a task the code under test
/// starts): it returns the moment the condition holds, so it costs only what the work does.
/// The deadline is in time, not in a count of sleeps, and long: in a full run other tests hold
/// the main actor for seconds at a time, so work that needs it can wait behind most of the run
/// (30 seconds was found too short). It costs that much only when something is wrong; the
/// caller's `#expect`s then say what. A check that something does *not* happen cannot be
/// written this way; those still wait a fixed time.
@discardableResult
func eventually(within seconds: Double = 120, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}
