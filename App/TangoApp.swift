import PaperEditor
import SwiftUI

@main
struct TangoApp: App {
    @NSApplicationDelegateAdaptor(TangoAppDelegate.self) private var delegate
    @StateObject private var updates = Updates()

    var body: some Scene {
        EditorScene()
            .commands { UpdateCommands(updates: updates) }
    }
}
