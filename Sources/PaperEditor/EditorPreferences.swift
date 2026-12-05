import AppKit
import SwiftUI

/// The person's choices in Settings › General that shape the editor itself: the mode a
/// document opens in, and the app's light or dark look.
enum EditorPreferences {
    /// The mode a window opens a document in, unless it was open when the app last quit
    /// (then it comes back in the mode it had).
    static let openingModeKey = "openingViewMode"
    /// The app's look: `AppAppearance`.
    static let appearanceKey = "appAppearance"

    static func openingMode(_ defaults: UserDefaults = .standard) -> EditorViewMode {
        defaults.string(forKey: openingModeKey).flatMap(EditorViewMode.init(rawValue:)) ?? .design
    }

    static func appearance(_ defaults: UserDefaults = .standard) -> AppAppearance {
        defaults.string(forKey: appearanceKey).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }
}

/// Light, dark, or as the Mac is set.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// What `NSApp.appearance` is set to: nil follows the system.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// Gives every window, the custom-drawn surfaces among them, this look.
    func apply() {
        NSApplication.shared.appearance = nsAppearance
    }
}
