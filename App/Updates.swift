import Combine
import Sparkle
import SwiftUI

/// Sparkle's updater: checks the appcast on the newest GitHub release once a day, and on
/// "Check for Updates…" (RELEASING.md). It stays off in Debug builds, whose build number is
/// always 1 and would be offered every release, and in a build with no `SUPublicEDKey`, which
/// could not verify an update.
@MainActor
final class Updates: ObservableObject {
    private let controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false

    var isAvailable: Bool { controller != nil }

    init() {
        #if DEBUG
        controller = nil
        #else
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        if key.isEmpty {
            controller = nil
        } else {
            controller = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        }
        #endif
        controller?.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
    }

    func check() {
        controller?.checkForUpdates(nil)
    }
}

/// "Check for Updates…" in the app menu, after "About Tango".
struct UpdateCommands: Commands {
    @ObservedObject var updates: Updates

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updates.isAvailable {
                Button("Check for Updates…") { updates.check() }
                    .disabled(!updates.canCheck)
            }
        }
    }
}
