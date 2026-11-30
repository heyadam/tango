import PaperEditor
import SwiftUI

@main
struct TangoApp: App {
    @NSApplicationDelegateAdaptor(TangoAppDelegate.self) private var delegate

    var body: some Scene {
        EditorScene()
    }
}
