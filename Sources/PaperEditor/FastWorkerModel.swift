import Foundation
import PaperEngine

/// Chooses lighter worker models and thinking levels when Multi-Agent `fastWorkers` is on,
/// and formats fast-mode notices and provider capabilities.
enum FastWorkerModel {
    private static let openAIPreferred = ["gpt-6-luna", "gpt-5.4-mini", "gpt-5-mini", "gpt-4.1-mini", "o4-mini"]
    private static let geminiPreferred = ["gemini-4-hydrogen", "claude-sonnet-5-5", "gemini-3.8-flash", "gemini-3.1-flash-lite"]
    private static let claudeOnAntigravityPreferred = ["claude-sonnet-5-5", "gemini-4-hydrogen", "gemini-3.8-flash", "gemini-3.1-flash-lite"]
    private static let geminiAPIPreferred = ["gemini-3.8-flash", "gemini-3.1-flash-lite"]

    /// Thinking level for a Multi-Agent worker when `fastWorkers` is on: caps `Auto` (`standard`)
    /// and `high`/`xhigh`/`max` at `.medium`, while preserving `.low` and `.medium`.
    static func workerEffort(from effort: AssistantSession.Effort) -> AssistantSession.Effort {
        [.standard, .high, .xhigh, .max].contains(effort) ? .medium : effort
    }

    /// Lighter sibling model for a Multi-Agent worker when `fastWorkers` is on, staying within
    /// the models currently offered for `model.provider` in `defaults`.
    static func downshifted(from model: AssistantSession.Model, defaults: UserDefaults = .standard) -> AssistantSession.Model {
        switch model.provider {
        case .claude:
            return (model == .opus || model == .fable) ? .sonnet : model
        case .openAI:
            if isLighterOpenAI(model.rawValue) { return model }
            let available = AssistantSession.Model.models(for: .openAI, defaults: defaults).map(\.rawValue)
            let picked = openAIPreferred.first { available.contains($0) }
                ?? available.first { isLighterOpenAI($0) }
            return picked.map { AssistantSession.Model(.openAI, $0) } ?? model
        case .gemini:
            if isLighterGemini(model.rawValue) { return model }
            let available = AssistantSession.Model.models(for: .gemini, defaults: defaults).map(\.rawValue)
            let preferred = AssistantSettings.usesAccount(.gemini, defaults)
                ? (model.rawValue.lowercased().hasPrefix("claude-opus") ? claudeOnAntigravityPreferred : geminiPreferred)
                : geminiAPIPreferred
            let picked = preferred.first { available.contains($0) }
                ?? available.first { isLighterGemini($0) }
            return picked.map { AssistantSession.Model(.gemini, $0) } ?? model
        case .openRouter, .local:
            return model
        }
    }

    /// Thinking levels accepted by OpenAI flagship API models (`gpt-6*`, `gpt-5.4*`).
    static func openAIEfforts(for modelID: String) -> [String]? {
        let lower = modelID.lowercased()
        return (lower.hasPrefix("gpt-6") || lower.hasPrefix("gpt-5.4")) ? ["low", "medium", "high", "xhigh"] : nil
    }

    /// Notice explaining why fast answers are not served when `AssistantSession.fast` is on.
    static func fastNotice(
        for model: AssistantSession.Model, fastState: AssistantSession.FastState?, defaults: UserDefaults = .standard
    ) -> String? {
        switch model.provider {
        case .gemini:
            let subject = AssistantSettings.usesAccount(.gemini, defaults) && !model.title.isEmpty ? model.title : "Gemini"
            return "\(subject) has no fast mode here, so it answers at its usual speed."
        case .openRouter:
            return "OpenRouter has no fast mode here, so it answers at its usual speed."
        case .local:
            return nil
        case .claude, .openAI:
            break
        }
        guard let state = fastState, !state.isOn else { return nil }
        switch state.reason {
        case "pending": return nil
        case "model_not_allowed": return "This model has no fast mode, so it answers at its usual speed. Opus and Fable have one."
        case "extra_usage_disabled": return "Fast mode is billed as extra usage, which is off for this Claude account."
        case "free": return "Fast mode is not part of this Claude plan."
        case "cooldown": return "Fast mode is resting after a rate limit. Answers come at the usual speed for now."
        case "network_error": return "Claude could not check fast mode, so it answers at its usual speed."
        case let reason? where reason.hasPrefix("tier:"):
            return "OpenAI answered at its usual speed, not fast."
        case let reason?:
            return "Fast mode is not available (\(reason.replacingOccurrences(of: "_", with: " "))), so answers come at the usual speed."
        case nil:
            return "Fast mode is not available, so answers come at the usual speed."
        }
    }

    private static func isLighterOpenAI(_ id: String) -> Bool {
        let lower = id.lowercased()
        return openAIPreferred.contains(lower) || lower.contains("-mini") || lower.contains("-luna") || lower.contains("-nano")
    }

    private static func isLighterGemini(_ id: String) -> Bool {
        let lower = id.lowercased()
        return lower.contains("hydrogen") || lower.contains("flash") || lower.contains("-lite")
            || lower.contains("sonnet") || lower.contains("haiku")
    }
}
