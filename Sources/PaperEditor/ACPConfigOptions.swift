import Foundation

/// Reading an Agent Client Protocol session's `configOptions` (agy's model and thinking level):
/// which option is which, its choices, and which choice answers for one of the app's.
enum ACPConfigOptions {
    enum OptionKind {
        case model, thinking
    }

    /// The option of a kind: by its category (agy says `model` and `thought_level`), else by
    /// its id.
    static func option(_ kind: OptionKind, in configOptions: [[String: Any]]) -> [String: Any]? {
        let category = kind == .model ? "model" : "thought_level"
        if let found = configOptions.first(where: { $0["category"] as? String == category }) { return found }
        return configOptions.first { option in
            let id = (option["id"] as? String ?? "").lowercased()
            switch kind {
            case .model: return id == "model"
            case .thinking: return id.contains("thought") || id.contains("thinking") || id.contains("effort")
            }
        }
    }

    /// Keeps the models a session offers, for the menu.
    @discardableResult
    static func keepModels(of configOptions: [[String: Any]], in defaults: UserDefaults) -> Bool {
        guard let models = option(.model, in: configOptions) else { return false }
        let values = values(of: models).map(\.value)
        guard !values.isEmpty else { return false }
        defaults.set(values.joined(separator: "\n"), forKey: AssistantSettings.antigravityModelsKey)
        return true
    }

    /// An option's choices, flattened out of any groups.
    static func values(of option: [String: Any]) -> [(value: String, name: String)] {
        var found: [(String, String)] = []
        for item in option["options"] as? [[String: Any]] ?? [] {
            if let group = item["options"] as? [[String: Any]] {
                for inner in group { if let value = inner["value"] as? String { found.append((value, inner["name"] as? String ?? value)) } }
            } else if let value = item["value"] as? String {
                found.append((value, item["name"] as? String ?? value))
            }
        }
        return found
    }

    /// The program's model for an id: the same; else the first that begins with it (a suffix
    /// added); else the longest that it begins with followed by a dash (an id with a level, as
    /// `agy models` lists them: `gemini-4-neon-high` is `gemini-4-neon`).
    static func match(model: String, in values: [String]) -> String? {
        let wanted = model.lowercased()
        if let same = values.first(where: { $0.lowercased() == wanted }) { return same }
        if let longer = values.first(where: { $0.lowercased().hasPrefix(wanted) }) { return longer }
        return values.filter { wanted.hasPrefix($0.lowercased() + "-") }.max { $0.count < $1.count }
    }

    /// The app's thinking levels (`AssistantSession.Effort`), lowest first.
    private static let order = ["low", "medium", "high", "xhigh", "max"]

    /// What each level may be called: whole, and as the start of a longer name. Bare "extra"
    /// counts only whole, since flash models offer "extra-low".
    private static let whole: [String: [String]] = [
        "low": ["low"], "medium": ["medium", "med"], "high": ["high"],
        "xhigh": ["xhigh", "x-high", "extra", "extra high", "extra_high", "extra-high"], "max": ["max", "maximum"],
    ]
    private static let starts: [String: [String]] = [
        "low": ["low"], "medium": ["medium", "med"], "high": ["high"],
        "xhigh": ["xhigh", "x-high", "extra high", "extra_high", "extra-high"], "max": ["max", "maximum"],
    ]

    /// The program's thinking level for one of the app's: its own name, said whole, else as the
    /// start of a longer one. Extra high or max on a model that offers neither is the highest
    /// level below it that the model has (high on most), not the level left from before.
    static func match(effort: String, in choices: [(value: String, name: String)]) -> String? {
        let wanted = effort.lowercased()
        guard let rank = order.firstIndex(of: wanted) else { return nil }
        let ranked = choices.map { (value: $0.value, rank: level(of: $0)) }
        if let same = ranked.first(where: { $0.rank?.whole == rank }) ?? ranked.first(where: { $0.rank?.start == rank }) {
            return same.value
        }
        guard wanted == "xhigh" || wanted == "max" else { return nil }
        let below = ranked.compactMap { choice in choice.rank.map { (choice.value, $0.whole ?? $0.start ?? -1) } }
            .filter { $0.1 >= 0 && $0.1 < rank }
        return below.max { $0.1 < $1.1 }?.0
    }

    /// The level a choice is called by, said whole or as the start of its value or name.
    private static func level(of choice: (value: String, name: String)) -> (whole: Int?, start: Int?)? {
        let names = [choice.value.lowercased(), choice.name.lowercased()]
        let said = order.firstIndex { names.contains(where: (whole[$0] ?? []).contains) }
        let begun = order.firstIndex { level in names.contains { name in (starts[level] ?? []).contains { name.hasPrefix($0) } } }
        return said == nil && begun == nil ? nil : (said, begun)
    }
}
