import AppKit
import PaperGallery
import SwiftUI

/// Determines whether at least one AI model is configured and ready to build from the
/// Welcome window, without touching the Keychain or blocking the main thread.
struct WelcomeAIStatus: Equatable {
    var readyProviders: [AssistantProvider]
    var localModels: [String]
    var openRouterModels: [String] = []
    var preferredModel: AssistantSession.Model

    var isAvailable: Bool { !readyProviders.isEmpty }

    /// Every model currently available across ready providers, in provider order.
    var availableModels: [AssistantSession.Model] {
        readyProviders.flatMap { models(for: $0) }
    }

    func models(for provider: AssistantProvider) -> [AssistantSession.Model] {
        switch provider {
        case .claude: AssistantSession.Model.allCases
        // On an account, what its program listed once it has (`Model.models(for:)`).
        case .openAI, .gemini: AssistantSession.Model.models(for: provider)
        case .openRouter: openRouterModels.map { AssistantSession.Model(.openRouter, $0) }
        case .local: AssistantSession.Model.models(listed: localModels)
        }
    }

    /// Resolves which providers are ready from saved hints and settings. A provider that
    /// answers through a program signed in on this Mac (`usesAccount`) is ready when that
    /// program was found ready (`accountReady`, probed off the main thread); otherwise when it
    /// has a key.
    static func resolve(
        hasKey: (String) -> Bool,
        usesAccount: (AssistantProvider) -> Bool,
        accountReady: Set<AssistantProvider>,
        localModels: [String],
        openRouterModels: [String] = [],
        rememberedModel: AssistantSession.Model,
        defaults: UserDefaults = .standard
    ) -> WelcomeAIStatus {
        var ready: [AssistantProvider] = []
        for provider in [AssistantProvider.claude, .openAI, .gemini] {
            let isReady = provider.hasAccountSignIn && usesAccount(provider)
                ? accountReady.contains(provider)
                : hasKey(provider.keyAccount)
            if isReady { ready.append(provider) }
        }
        if hasKey(AssistantProvider.openRouter.keyAccount), !openRouterModels.isEmpty { ready.append(.openRouter) }
        if !localModels.isEmpty { ready.append(.local) }

        let chosen: AssistantSession.Model
        let stillOffered = switch rememberedModel.provider {
        case .local: localModels.contains(rememberedModel.rawValue)
        case .openRouter: openRouterModels.contains(rememberedModel.rawValue)
        default: true
        }
        if ready.contains(rememberedModel.provider), stillOffered {
            chosen = rememberedModel
        } else if let first = ready.first {
            switch first {
            case .claude: chosen = .opus
            case .openAI, .gemini: chosen = AssistantSession.Model.models(for: first, defaults: defaults).first ?? rememberedModel
            case .openRouter: chosen = openRouterModels.first.map { AssistantSession.Model(.openRouter, $0) } ?? rememberedModel
            case .local: chosen = localModels.first.map { AssistantSession.Model(.local, $0) } ?? rememberedModel
            }
        } else {
            chosen = rememberedModel
        }

        return WelcomeAIStatus(readyProviders: ready, localModels: localModels, openRouterModels: openRouterModels, preferredModel: chosen)
    }

    /// The model the dock should show in place of `selected`: itself while its provider is
    /// ready and its menu still offers it, else what the chat would move it to. OpenAI and
    /// Gemini follow `AssistantSettings.offered`, as the chat does (`followSettings`), so an id
    /// their program stopped listing moves to one it lists instead of being swapped unseen
    /// once the chat opens.
    func validated(_ selected: AssistantSession.Model, defaults: UserDefaults = .standard) -> AssistantSession.Model {
        guard isAvailable else { return selected }
        guard readyProviders.contains(selected.provider) else { return preferredModel }
        switch selected.provider {
        case .claude: return selected
        case .openAI, .gemini: return AssistantSettings.offered(selected, defaults)
        case .openRouter, .local: return models(for: selected.provider).contains(selected) ? selected : preferredModel
        }
    }

    /// Asks the program of each provider on an account whether it can answer, all at once,
    /// and hands each answer to `publish` as it comes: a slow program (agy's session can take
    /// many seconds) holds back only its own provider. Once the task is cancelled nothing
    /// more is published.
    static func probeAccounts(
        _ providers: Set<AssistantProvider>,
        probe: @escaping @Sendable @MainActor (AssistantProvider) async -> Bool = { await probeAccount($0) },
        publish: (AssistantProvider, Bool) -> Void
    ) async {
        await withTaskGroup(of: (AssistantProvider, Bool).self) { group in
            for provider in providers {
                group.addTask { (provider, await probe(provider)) }
            }
            while let answer = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                publish(answer.0, answer.1)
            }
        }
    }

    /// Whether a provider's program on this Mac can answer on its account.
    static func probeAccount(_ provider: AssistantProvider) async -> Bool {
        switch provider {
        case .claude: await probeClaudeAccount()
        case .openAI: await probeCodexAccount()
        case .gemini: await probeAntigravity()
        case .openRouter, .local: false
        }
    }

    /// Whether this Mac is signed in to a Claude account the agent can answer on, with a Node
    /// runtime for `ProcessTransport`. Asks Claude Code itself (`claude auth status`) off the
    /// main thread: files such as `~/.claude.json` stay behind after signing out, so they
    /// prove nothing. Never opens a Keychain prompt of Tango's own.
    static func probeClaudeAccount(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> Bool {
        let signedIn: Bool
        if let token = environment["CLAUDE_CODE_OAUTH_TOKEN"], !token.isEmpty {
            signedIn = true
        } else if let claude = claudeProgram(home: home) {
            signedIn = await authStatus(of: claude).map(isSignedIn(authStatus:)) ?? false
        } else {
            signedIn = false
        }
        guard signedIn else { return false }
        return (try? await ProcessTransport.findNode()) != nil
    }

    /// The Claude Code program to ask: the one the agent's own SDK installed, else one the
    /// person installed where its installers put it (an app's PATH does not reach them).
    static func claudeProgram(
        home: URL,
        bundled: URL? = ProcessTransport.claudeExecutable,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        if let bundled { return bundled }
        let candidates = [
            home.appendingPathComponent(".local/bin/claude").path,
            home.appendingPathComponent(".claude/local/claude").path,
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        return candidates.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// What `claude auth status` printed, or nil when it failed or took over five seconds.
    private static func authStatus(of claude: URL) async -> Data? {
        await statusOutput(of: claude, ["auth", "status"])?.output
    }

    /// Whether this Mac's Codex is signed in, for OpenAI on a ChatGPT account. Asks Codex
    /// itself (`codex login status`), with the same five seconds as Claude's.
    static func probeCodexAccount() async -> Bool {
        guard let codex = await ProcessTransport.findProgram("codex") else { return false }
        // Installed with npm, Codex is a script Node runs: Node's folder goes on its PATH.
        let environment = ProcessTransport.programEnvironment(codex, node: try? await ProcessTransport.findNode())
        guard let status = await statusOutput(of: codex, ["login", "status"], environment: environment, withErrors: true) else {
            return false
        }
        return isSignedIn(codexStatus: String(decoding: status.output, as: UTF8.self), exitCode: status.exitCode)
    }

    /// Reads `codex login status`: signed in only when it ended well and says it is on
    /// ChatGPT. Codex 0.172 prints "Logged in using ChatGPT" on its error stream; on an API key
    /// it prints "API key configured - sk-…" (older versions "Logged in using an API key"),
    /// and other logins "Logged in using" something else (an access token, Bedrock), none of
    /// them the ChatGPT account the chat answers on. Signed out it prints "Not logged in" and
    /// ends with 1.
    static func isSignedIn(codexStatus text: String, exitCode: Int32) -> Bool {
        guard exitCode == 0 else { return false }
        return text.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Logged in using ChatGPT") }
    }

    /// Whether Gemini can answer through Antigravity on this Mac: ready when its `agy` opened
    /// a session (installed and signed in; `agy` has no command that says so), which also
    /// keeps the models it offers for the menu (`AntigravityTransport.refreshModels`). agy
    /// saves every session it opens, even an empty one, so a session opened in the last hour
    /// counts without opening another, while `agy` can still be found (a line that finds it
    /// signed out or gone forgets that hour: `AntigravityTransport.forgetReady`). Settings and
    /// Welcome may ask at once: a second caller waits on the session the first opened.
    static func probeAntigravity(
        defaults: UserDefaults = .standard,
        now: Date = Date(),
        find: @MainActor () async -> URL? = { await ProcessTransport.findProgram("agy") },
        refresh: @escaping @MainActor (UserDefaults) async -> Bool = { await AntigravityTransport.refreshModels(defaults: $0) }
    ) async -> Bool {
        let key = ObjectIdentifier(defaults)
        if let running = antigravityProbes[key] { return await running.value }
        let refreshed = defaults.double(forKey: AntigravityTransport.refreshedKey)
        if refreshed > 0, now.timeIntervalSince1970 - refreshed < 3600, refreshed <= now.timeIntervalSince1970 {
            if await find() != nil { return true }
            AntigravityTransport.forgetReady(in: defaults)
            return false
        }
        // Nothing is awaited between the check above and this, so no second session starts;
        // only the caller that started the probe takes it away.
        let task = Task { @MainActor in await refresh(defaults) }
        antigravityProbes[key] = task
        let ready = await task.value
        antigravityProbes[key] = nil
        return ready
    }

    /// The Antigravity probes under way, by the defaults they keep the models in (Settings
    /// and Welcome share `.standard`), which later callers wait on.
    private static var antigravityProbes: [ObjectIdentifier: Task<Bool, Never>] = [:]

    /// What a program printed and how it ended, or nil when it could not start or took over
    /// five seconds. With `withErrors`, its error stream is read with its output.
    private static func statusOutput(
        of program: URL, _ arguments: [String], environment: [String: String]? = nil, withErrors: Bool = false
    ) async -> (output: Data, exitCode: Int32)? {
        await Task.detached(priority: .utility) { () -> (output: Data, exitCode: Int32)? in
            let process = Process()
            process.executableURL = program
            process.arguments = arguments
            if let environment { process.environment = environment }
            let output = Pipe()
            process.standardOutput = output
            process.standardError = withErrors ? output : FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let deadline = Date().addingTimeInterval(5)
            while process.isRunning, Date() < deadline { usleep(50_000) }
            if process.isRunning { process.terminate(); return nil }
            return (output.fileHandleForReading.readDataToEndOfFile(), process.terminationStatus)
        }.value
    }

    /// Reads `claude auth status`'s JSON: signed in only when it says `"loggedIn": true`.
    static func isSignedIn(authStatus data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["loggedIn"] as? Bool == true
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

    private struct Held { weak var window: AnyObject? }
    /// Every editor that has appeared (a window, or a tab brought forward again), so a request
    /// goes only to one opened after it was made: the window the Welcome window just opened,
    /// never a restored window or an older tab coming back to the front.
    private var appeared: [Held] = []
    /// The editors already open when the pending request was made.
    private var openBefore: [Held] = []

    func enqueue(
        prompt: String,
        model: AssistantSession.Model,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appeared.removeAll { $0.window == nil }
        openBefore = appeared
        pending = Request(prompt: trimmed, model: model, createdAt: now)
    }

    /// Called by every editor as it appears, with something that stands for it (its store).
    /// Returns the pending request only to an editor that was not open when it was made.
    func consume(for window: AnyObject, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Request? {
        defer {
            if !appeared.contains(where: { $0.window === window }) { appeared.append(Held(window: window)) }
        }
        guard let request = pending else { return nil }
        guard !openBefore.contains(where: { $0.window === window }) else { return nil }
        pending = nil
        openBefore = []
        guard now - request.createdAt <= Self.maxAge else { return nil }
        return request
    }

    func clear() {
        pending = nil
        openBefore = []
    }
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
