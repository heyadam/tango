import AppKit
import PaperGallery
import SwiftUI

/// Determines whether at least one AI model is configured and ready to build from the
/// Welcome window, without touching the Keychain or blocking the main thread.
struct WelcomeAIStatus: Equatable {
    var readyProviders: [AssistantProvider]
    var localModels: [String]
    var preferredModel: AssistantSession.Model

    var isAvailable: Bool { !readyProviders.isEmpty }

    /// Every model currently available across ready providers, in provider order.
    var availableModels: [AssistantSession.Model] {
        readyProviders.flatMap { models(for: $0) }
    }

    func models(for provider: AssistantProvider) -> [AssistantSession.Model] {
        switch provider {
        case .claude: AssistantSession.Model.allCases
        case .openAI: AssistantSession.Model.openAI
        case .gemini: AssistantSession.Model.gemini
        case .local: AssistantSession.Model.models(listed: localModels)
        }
    }

    /// Resolves which providers are ready from saved hints, settings, and an optional
    /// Claude Account readiness flag (probed off the main thread).
    static func resolve(
        hasKey: (String) -> Bool,
        claudeUsesKey: Bool,
        claudeAccountReady: Bool,
        localModels: [String],
        rememberedModel: AssistantSession.Model
    ) -> WelcomeAIStatus {
        var ready: [AssistantProvider] = []
        let claudeReady = claudeUsesKey
            ? hasKey(AssistantProvider.claude.keyAccount)
            : claudeAccountReady
        if claudeReady { ready.append(.claude) }
        if hasKey(AssistantProvider.openAI.keyAccount) { ready.append(.openAI) }
        if hasKey(AssistantProvider.gemini.keyAccount) { ready.append(.gemini) }
        if !localModels.isEmpty { ready.append(.local) }

        let chosen: AssistantSession.Model
        if ready.contains(rememberedModel.provider),
           rememberedModel.provider != .local || localModels.contains(rememberedModel.rawValue) {
            chosen = rememberedModel
        } else if let first = ready.first {
            switch first {
            case .claude: chosen = .opus
            case .openAI: chosen = AssistantSession.Model.openAI.first ?? rememberedModel
            case .gemini: chosen = AssistantSession.Model.gemini.first ?? rememberedModel
            case .local: chosen = localModels.first.map { AssistantSession.Model(.local, $0) } ?? rememberedModel
            }
        } else {
            chosen = rememberedModel
        }

        return WelcomeAIStatus(readyProviders: ready, localModels: localModels, preferredModel: chosen)
    }

    /// Non-blocking check for whether this Mac looks signed in to a Claude account with a
    /// supported Node runtime for `ProcessTransport`. Never opens Keychain prompts.
    static func probeClaudeAccount(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> Bool {
        let hasAccountFiles = hasClaudeAccountArtifacts(home: home, environment: environment)
        guard hasAccountFiles else { return false }
        return (try? await ProcessTransport.findNode()) != nil
    }

    static func hasClaudeAccountArtifacts(
        home: URL,
        environment: [String: String],
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Bool {
        if let token = environment["CLAUDE_CODE_OAUTH_TOKEN"], !token.isEmpty { return true }
        if let key = environment["ANTHROPIC_API_KEY"], !key.isEmpty { return true }
        let paths = [
            home.appendingPathComponent(".claude.json").path,
            home.appendingPathComponent(".claude/.credentials.json").path,
            home.appendingPathComponent(".claude/settings.json").path,
        ]
        return paths.contains(where: exists)
    }
}

/// Hands a prompt submitted in the Welcome window to the newly opened `EditorView`.
@MainActor
final class WelcomePromptLaunch {
    static let shared = WelcomePromptLaunch()

    struct Request: Equatable {
        let prompt: String
        let model: AssistantSession.Model
        let createdAt: TimeInterval
    }

    static let maxAge: TimeInterval = 15
    private var pending: Request?

    func enqueue(
        prompt: String,
        model: AssistantSession.Model,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pending = Request(prompt: trimmed, model: model, createdAt: now)
    }

    func consume(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Request? {
        guard let request = pending else { return nil }
        pending = nil
        guard now - request.createdAt <= Self.maxAge else { return nil }
        return request
    }

    func clear() { pending = nil }
}

/// Floating Liquid Glass AI prompt dock shown at the bottom of the Welcome window when
/// at least one AI model is configured.
struct WelcomePromptDock: View {
    let status: WelcomeAIStatus
    @Binding var prompt: String
    @Binding var selectedModel: AssistantSession.Model
    @Binding var remixItem: GalleryItem?
    var isFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void

    private static let starterPrompts: [(label: String, prompt: String)] = [
        ("Breathing timer", "Build a calm meditation timer with a glowing shader breathing ring, spring start/pause button, and session length pills."),
        ("Habit streak card", "Create a tactile daily habit tracker with swipeable cards, spring checkboxes, and a progress ring."),
        ("3D sneaker showcase", "Design a sleek product showcase screen with color finish swatches, glass spec pills, and an interactive expand card."),
    ]

    private var canSubmit: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 8) {
                if let item = remixItem {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AssistantStyle.aiGradient)
                        Text("Remixing \(item.title)")
                            .font(.caption.weight(.medium))
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { remixItem = nil }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Start from a blank prototype instead")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.14), in: .capsule)
                    .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.75))
                    .padding(.leading, 4)
                    .padding(.top, 2)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }

                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AssistantStyle.aiGradient)

                    TextField(
                        remixItem.map { "How should Tango remix \($0.title)…" }
                            ?? "Or describe a new prototype to build with AI…",
                        text: $prompt
                    )
                    .textFieldStyle(.plain)
                    .focusEffectDisabled()
                    .font(.body)
                    .focused(isFocused)
                    .onSubmit {
                        if canSubmit { onSubmit() }
                    }

                    modelMenu

                    Button(action: onSubmit) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(canSubmit ? .white : .secondary.opacity(0.55))
                            .frame(width: 30, height: 30)
                            .background(
                                canSubmit ? AnyShapeStyle(AssistantStyle.aiGradient) : AnyShapeStyle(.primary.opacity(0.08)),
                                in: .circle
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                    .help(remixItem == nil ? "Create a new prototype from this prompt (Return)" : "Open a copy and remix with AI (Return)")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, remixItem == nil ? 8 : 10)
            .frame(maxWidth: 680)
            .glassEffect(.regular, in: .rect(cornerRadius: remixItem == nil ? 23 : 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: remixItem == nil ? 23 : 20, style: .continuous)
                    .strokeBorder(
                        isFocused.wrappedValue ? Color.accentColor.opacity(0.55) : .primary.opacity(0.12),
                        lineWidth: isFocused.wrappedValue ? 1.25 : 0.75
                    )
            )
            .shadow(color: .black.opacity(0.16), radius: 14, y: 5)

            // Whisper-quiet starter suggestions placed cleanly beneath the prompt bar.
            if remixItem == nil, prompt.isEmpty {
                HStack(spacing: 8) {
                    Text("Try")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    ForEach(Self.starterPrompts, id: \.label) { starter in
                        Button {
                            prompt = starter.prompt
                            isFocused.wrappedValue = true
                        } label: {
                            Text(starter.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3.5)
                                .background(.primary.opacity(0.05), in: .capsule)
                                .overlay(Capsule().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: remixItem?.id)
        .animation(.snappy(duration: 0.2), value: prompt.isEmpty)
    }

    private var modelMenu: some View {
        Menu {
            ForEach(status.readyProviders) { provider in
                Section(provider.name) {
                    ForEach(status.models(for: provider)) { model in
                        Toggle(model.title, isOn: Binding(
                            get: { selectedModel == model },
                            set: { chosen in
                                guard chosen else { return }
                                selectedModel = model
                                AssistantSettings.remember(model)
                            }
                        ))
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(selectedModel.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 164, alignment: .trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.primary.opacity(0.06), in: .capsule)
            .overlay(Capsule().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Model: \(selectedModel.title)")
    }
}
