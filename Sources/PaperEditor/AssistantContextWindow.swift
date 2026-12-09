import Foundation
import PaperModel

extension AssistantSession {
    /// Current context window occupancy for a chat: how full the prompt window is right now
    /// (from the latest request's input + output tokens, not cumulative billed tokens across tool loops).
    public struct ContextUsage: Equatable, Sendable {
        public enum Severity: Equatable, Sendable {
            case normal
            case caution
            case critical
        }

        /// Tokens currently occupying the model's context window.
        public var used: Int
        /// Context window capacity in tokens, if known for this model.
        public var limit: Int?
        /// Optional token breakdown from the latest request.
        public var inputTokens: Int?
        public var cachedTokens: Int?
        public var outputTokens: Int?
        /// True when computed by Tango's fallback estimator because the provider omitted usage.
        public var isEstimated: Bool

        public init(
            used: Int,
            limit: Int? = nil,
            inputTokens: Int? = nil,
            cachedTokens: Int? = nil,
            outputTokens: Int? = nil,
            isEstimated: Bool = false
        ) {
            self.used = max(0, used)
            self.limit = limit.flatMap { $0 > 0 ? $0 : nil }
            self.inputTokens = inputTokens.flatMap { $0 >= 0 ? $0 : nil }
            self.cachedTokens = cachedTokens.flatMap { $0 >= 0 ? $0 : nil }
            self.outputTokens = outputTokens.flatMap { $0 >= 0 ? $0 : nil }
            self.isEstimated = isEstimated
        }

        /// Clamped fill ratio (`0...1`), or nil when the model's context ceiling is unknown.
        public var fraction: Double? {
            guard let limit, limit > 0 else { return nil }
            return min(max(Double(used) / Double(limit), 0), 1)
        }

        /// Whole percentage (`0...100`), or nil when the ceiling is unknown.
        public var percent: Int? {
            fraction.map { ($0 * 100).rounded().whole }
        }

        public var severity: Severity {
            guard let fraction else { return .normal }
            if fraction >= 0.90 { return .critical }
            if fraction >= 0.70 { return .caution }
            return .normal
        }

        /// Whether the composer should surface a subtle warning banner suggesting a fresh chat.
        public var shouldWarn: Bool {
            (fraction ?? 0) >= AssistantContextWindow.warningThreshold
        }
    }
}

/// Resolves context window limits, parses transport usage payloads, estimates fallback usage,
/// and formats token counts cleanly for the composer's context indicator.
enum AssistantContextWindow {
    /// Fill fraction at which a dismissible warning banner suggests starting a fresh chat.
    static let warningThreshold: Double = 0.85

    /// Best known context window limit in tokens for `model`.
    /// Priority: transport-reported limit > OpenRouter catalog metadata > built-in provider table.
    static func limit(
        for model: AssistantSession.Model,
        answeringModel: String? = nil,
        reported: Int? = nil,
        openRouterModels: [CatalogModel] = []
    ) -> Int? {
        if let reported, reported > 0 { return reported }
        switch model.provider {
        case .claude:
            let name = (model.rawValue.isEmpty ? (answeringModel ?? "") : model.rawValue).lowercased()
            if name.contains("[1m]") || name.contains("-1m") { return 1_000_000 }
            return 200_000
        case .openAI:
            let id = model.rawValue.lowercased()
            if id.contains("gpt-4.1") { return 1_000_000 }
            if id.hasPrefix("o3") || id.hasPrefix("o4") || id.contains("gpt-4o") { return 200_000 }
            return 400_000
        case .gemini:
            return 1_000_000
        case .openRouter:
            return openRouterModels.first { $0.id == model.rawValue }?.contextLength
        case .openCode:
            // What Go's catalog says of the model; on the login `opencode` reports it too.
            return GoCatalog.model(model.rawValue)?.contextLength
        case .xai, .local:
            return nil
        }
    }

    /// Parses a `{type: "usage", ...}` message emitted by any transport.
    static func parse(
        _ message: [String: Any],
        model: AssistantSession.Model,
        answeringModel: String? = nil,
        previousLimit: Int? = nil,
        openRouterModels: [CatalogModel] = []
    ) -> AssistantSession.ContextUsage? {
        let input = nonNegativeInt(message["input"])
        let cached = nonNegativeInt(message["cached"])
        let output = nonNegativeInt(message["output"])
        let reportedUsed = nonNegativeInt(message["used"])
        let derivedUsed: Int? = if let reportedUsed {
            reportedUsed
        } else if input != nil || output != nil {
            (input ?? 0) + (output ?? 0)
        } else {
            nil
        }
        guard let used = derivedUsed, used > 0 else { return nil }
        let reportedLimit = nonNegativeInt(message["limit"]) ?? previousLimit
        let resolvedLimit = limit(
            for: model,
            answeringModel: answeringModel,
            reported: reportedLimit,
            openRouterModels: openRouterModels
        )
        return AssistantSession.ContextUsage(
            used: used,
            limit: resolvedLimit,
            inputTokens: input,
            cachedTokens: cached,
            outputTokens: output,
            isEstimated: false
        )
    }

    /// Fallback token estimate (~4 characters per token + ~1,000 tokens per image) used only
    /// when a transport or local server finishes a turn without reporting token usage.
    static func estimate(systemPromptLength: Int, entries: [AssistantSession.Entry]) -> Int {
        var characters = max(0, systemPromptLength)
        var images = 0
        for entry in entries {
            characters += entry.text.count
            if entry.picture != nil { images += 1 }
            for chip in entry.chips {
                if case let .media(media) = chip.target {
                    images += max(1, media.frames.count)
                }
            }
        }
        let textTokens = (Double(characters) / 4).rounded(.up).whole
        return max(1, textTokens + images * 1_000)
    }

    /// Compact human-readable token count (`840`, `12.4K`, `148K`, `1.2M`).
    static func format(_ tokens: Int) -> String {
        let count = max(0, tokens)
        if count >= 1_000_000 {
            let millions = count % 1_048_576 == 0 ? Double(count / 1_048_576) : Double(count) / 1_000_000
            return "\(millions.formatted(.number.precision(.fractionLength(0...1))))M"
        }
        if count >= 100_000 {
            let thousands = (Double(count) / 1_000).rounded()
            return "\(thousands.formatted(.number.precision(.fractionLength(0))))K"
        }
        if count >= 1_000 {
            let thousands = Double(count) / 1_000
            return "\(thousands.formatted(.number.precision(.fractionLength(0...1))))K"
        }
        return "\(count)"
    }

    /// Safely extracts a non-negative integer from JSON values without trapping on overflow/NaN.
    static func nonNegativeInt(_ value: Any?) -> Int? {
        if let int = value as? Int { return int >= 0 ? int : nil }
        if let number = value as? NSNumber {
            let double = number.doubleValue
            guard double.isFinite, double >= 0 else { return nil }
            return double.whole
        }
        return nil
    }
}
