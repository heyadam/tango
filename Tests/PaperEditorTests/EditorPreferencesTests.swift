import Foundation
import Testing
@testable import PaperEditor

/// Settings › General's Editor section: the mode a document opens in and the app's look.
@MainActor @Suite struct EditorPreferencesTests {
    private func defaults(_ test: String = #function) throws -> UserDefaults {
        let name = "EditorPreferencesTests.\(test).\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func documentsOpenInIDEUnlessAgentsIsChosen() throws {
        let defaults = try defaults()
        #expect(EditorPreferences.openingMode(defaults) == .design)
        defaults.set(EditorViewMode.agent.rawValue, forKey: EditorPreferences.openingModeKey)
        #expect(EditorPreferences.openingMode(defaults) == .agent)
        defaults.set("something else", forKey: EditorPreferences.openingModeKey)
        #expect(EditorPreferences.openingMode(defaults) == .design)
    }

    @Test func theLookFollowsTheSystemUnlessChosen() throws {
        let defaults = try defaults()
        #expect(EditorPreferences.appearance(defaults) == .system)
        #expect(AppAppearance.system.nsAppearance == nil)
        defaults.set(AppAppearance.dark.rawValue, forKey: EditorPreferences.appearanceKey)
        #expect(EditorPreferences.appearance(defaults) == .dark)
        #expect(AppAppearance.dark.nsAppearance?.name == .darkAqua)
        #expect(AppAppearance.light.nsAppearance?.name == .aqua)
    }

    @Test func aWindowCanOpenInAgentsMode() {
        let store = DocumentStore()
        store.restoreWindowState(viewMode: .agent, designPlacement: .docked, agentPlacement: .docked)
        #expect(store.viewMode == .agent)
    }
}
