import PaperEditor
import SwiftUI

@main
@MainActor
enum TangoEntrypoint {
    static func main() {
        #if DEBUG
        HotReload.loadIfAvailable()
        let devResult = DevLaunch.fromCommandLineResult()
        if devResult != .none {
            TangoDevApp.resolvedResult = devResult
            TangoDevApp.main()
            return
        }
        #endif
        TangoApp.main()
    }
}

struct TangoApp: App {
    @NSApplicationDelegateAdaptor(TangoAppDelegate.self) private var delegate
    @StateObject private var updates = Updates()

    var body: some Scene {
        EditorScene()
            .commands { UpdateCommands(updates: updates) }
    }
}

#if DEBUG
private struct TangoDevApp: App {
    static var resolvedResult: DevLaunch.ParseResult = .none

    var body: some Scene {
        DevScene(result: Self.resolvedResult)
    }
}
#endif
