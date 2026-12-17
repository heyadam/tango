import AppKit
import PaperEngine
import PaperHost
import SwiftUI

/// The Settings window: three panes in its toolbar, as a Mac app's settings are. General
/// has the app's look, the mode documents open in, notifications of agents' replies and what
/// recordings show, AI has who answers and with which key, and Agents has the MCP server and
/// how to connect a coding agent to it.
struct AgentSettingsView: View {
    @Bindable var service: AgentService
    /// The pane last shown, which the window opens on again.
    @AppStorage("settingsPane") private var storedPane = SettingsPane.general
    /// Non-nil when opened to a specific pane for a dev preview, so previewing a pane never
    /// mutates the user's remembered `@AppStorage("settingsPane")`.
    @State private var previewPane: SettingsPane?
    @ObserveInjection private var inject

    init(service: AgentService, initialPane: SettingsPane? = nil) {
        self.service = service
        _previewPane = State(initialValue: initialPane)
    }

    private var pane: Binding<SettingsPane> {
        Binding(
            get: { previewPane ?? storedPane },
            set: { newValue in
                if previewPane != nil {
                    previewPane = newValue
                } else {
                    storedPane = newValue
                }
            }
        )
    }

    var body: some View {
        TabView(selection: pane) {
            Tab("General", systemImage: "gearshape", value: SettingsPane.general) {
                GeneralSettingsPane().settingsPane()
            }
            Tab("AI", systemImage: "sparkles", value: SettingsPane.ai) {
                // The longest pane: it scrolls where the others are as tall as what is in them,
                // so it fits a small display.
                AISettingsPane(keys: .shared)
                    .formStyle(.grouped)
                    .frame(width: 560, height: 620)
            }
            Tab("Agents", systemImage: "terminal", value: SettingsPane.agents) {
                AgentsSettingsPane(service: service).settingsPane()
            }
        }
        .enableInjection()
    }
}

enum SettingsPane: String {
    case general, ai, agents
}

private extension View {
    /// How every pane is laid out: one width, as tall as what is in it.
    func settingsPane() -> some View {
        formStyle(.grouped)
            .frame(width: 560)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

struct GeneralSettingsPane: View {
    @AppStorage(ViewerView.recordsTouchesKey) private var recordsTouches = true
    @AppStorage(ViewerView.showsAssistantTouchesKey) private var showsAssistantTouches = true
    @AppStorage(ViewerView.mirrorsTouchesKey) private var mirrorsTouches = true
    @AppStorage(ViewerFrameSettings.showsDeviceFrameKey) private var showsDeviceFrame = true
    @AppStorage(ViewerFrameSettings.showsDynamicIslandKey) private var showsDynamicIsland = true
    @AppStorage(ViewerFrameSettings.orbitTiltsPrototypeKey) private var orbitTiltsPrototype = true
    @AppStorage(PatchLayoutScope.preferenceKey, store: PatchLayoutScope.defaults)
    private var layoutScope: PatchLayoutScope = .cabledViews
    @AppStorage(EditorPreferences.openingModeKey) private var openingMode = EditorViewMode.design
    @AppStorage(EditorPreferences.appearanceKey) private var appearance = AppAppearance.system
    @AppStorage(AssistantNotifier.enabledKey) private var notifiesReplies = true
    /// Whether macOS lets Tango notify: off in System Settings, the toggle here does nothing.
    @State private var notificationsBlocked = false

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Open documents in", selection: $openingMode) {
                    ForEach(EditorViewMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Editor")
            } footer: {
                Text("A window that was open when tango quit comes back in the mode it had.")
            }
            .onChange(of: appearance) { _, look in look.apply() }
            Section {
                Toggle("Notify when an agent replies", isOn: $notifiesReplies)
                if notifiesReplies, notificationsBlocked {
                    LabeledContent {
                        Button("Open Notifications Settings…") { AssistantNotifier.openSystemSettings() }
                    } label: {
                        Label("Notifications for tango are off in System Settings.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("While a document's window is not in front, a notification says when an agent finishes, asks you something or stops on a problem. Click it to go back to that chat.")
            }
            .onChange(of: notifiesReplies) { _, on in if !on { AssistantNotifier.shared.clearAll() } }
            Section {
                Toggle("Show touches in recordings", isOn: $recordsTouches)
            } header: {
                Text("Recording")
            } footer: {
                Text("Each finger is drawn where it touched, so a recording shows what was tapped.")
            }
            Section {
                Toggle("Show 3D iPhone frame", isOn: $showsDeviceFrame)
                Toggle("Show Dynamic Island", isOn: $showsDynamicIsland)
                    .disabled(!showsDeviceFrame)
                Toggle("Turning the iPhone tilts the prototype", isOn: $orbitTiltsPrototype)
                    .disabled(!showsDeviceFrame)
            } header: {
                Text("Viewer")
            } footer: {
                Text("Shows iPhone 18 Pro prototypes inside a 3D titanium frame with the Dynamic Island cutout. Right-drag or use the 3D button in the Viewer to tilt. While the iPhone is turned, Device Motion patches report the tilt, as if you were holding the phone.")
            }
            Section {
                Toggle("Show the agent using the prototype", isOn: $showsAssistantTouches)
            } footer: {
                Text("When the agent tries what it built, the Viewer plays its taps and drags back for you.")
            }
            Section {
                Toggle("Mirror touches across prototypes", isOn: $mirrorsTouches)
            } footer: {
                Text("When the Viewer shows several prototypes, such as the variations agents made, what you do to one is done to the others, so you can compare them side by side.")
            }
            Section {
                Picker("When an agent adds patches, lay out", selection: $layoutScope) {
                    ForEach(PatchLayoutScope.menuOrder, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Patch Graph")
            } footer: {
                Text(layoutScope.detail + ". Patch > Tidy Patches lays out a level whenever you like.")
            }
            Section("iPhone") {
                DeviceLinkPanel(link: .shared)
            }
        }
        .task { notificationsBlocked = await AssistantNotifier.isBlocked() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { notificationsBlocked = await AssistantNotifier.isBlocked() }
        }
    }
}

// MARK: - AI

/// Who can answer, one section each: Claude, OpenAI, Gemini, OpenCode Go, OpenRouter, and a
/// server for local models. Each says what uses it and whether it is ready. Claude, OpenAI,
/// Gemini and OpenCode Go can also answer through an agent program signed in on this Mac,
/// which the pane warns is for development on one's own Mac only.
struct AISettingsPane: View {
    let keys: AIKeys
    @AppStorage(AIKeys.asksFirstKey) private var asksFirst = true
    @AppStorage(AssistantSettings.claudeUsesKeyKey) private var claudeUsesKey = false
    @AppStorage(AssistantSettings.openAIUsesAccountKey) private var openAIUsesAccount = false
    @AppStorage(AssistantSettings.geminiUsesAccountKey) private var geminiUsesAccount = false
    @AppStorage(AssistantSettings.openCodeUsesAccountKey) private var openCodeUsesAccount = false
    private var openCodeUsesKey: Bool { !openCodeUsesAccount }
    /// Read once when the pane opens: whether Apple's model can answer on this Mac.
    @State private var apple = AppleIntelligence.status
    /// What each provider on an account was found to be by its own program
    /// (`WelcomeAIStatus.probeAccount`); absent while it is being asked.
    @State private var accountChecks: [AssistantProvider: AccountCheck] = [:]
    /// The check under way, and which run it is: a new run cancels the last, and an answer
    /// from any run but the latest is dropped, so an older "signed out" cannot land on a
    /// newer "signed in".
    @State private var checking: Task<Void, Never>?
    @State private var checkRun = 0

    /// The providers on an account as the pickers are set now, in the order of their sections
    /// (what `AssistantSettings.accountProviders` reads, followed live).
    private var onAccounts: [AssistantProvider] {
        var providers: [AssistantProvider] = []
        if !claudeUsesKey { providers.append(.claude) }
        if openAIUsesAccount { providers.append(.openAI) }
        if geminiUsesAccount { providers.append(.gemini) }
        if !openCodeUsesKey { providers.append(.openCode) }
        return providers
    }

    var body: some View {
        Form {
            if let warning = Self.accountWarning(for: onAccounts) {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                Picker("Agent signs in with", selection: $claudeUsesKey) {
                    Text("Claude Account").tag(false)
                    Text("API Key").tag(true)
                }
                if !claudeUsesKey { problemRow(for: .claude) }
                APIKeyRow(keys: keys, account: AssistantProvider.claude.keyAccount)
            } header: {
                ProviderHeader("Claude", status: claudeUsesKey ? status(of: .claude) : accountStatus(of: .claude))
            } footer: {
                ProviderFooter(
                    claudeUsesKey
                        ? "Used by the agent and by Generate Text patches."
                        : "The agent uses the Claude account signed in on this Mac. For local development only. Generate Text patches use the API key.",
                    provider: .claude
                )
            }
            Section {
                Picker("Agent signs in with", selection: $openAIUsesAccount) {
                    Text("ChatGPT Account (Codex)").tag(true)
                    Text("API Key").tag(false)
                }
                if openAIUsesAccount { problemRow(for: .openAI) }
                // Kept on an account too: the AI patches answer on it.
                APIKeyRow(keys: keys, account: AssistantProvider.openAI.keyAccount)
            } header: {
                ProviderHeader("OpenAI", status: openAIUsesAccount ? accountStatus(of: .openAI) : status(of: .openAI))
            } footer: {
                ProviderFooter(
                    openAIUsesAccount
                        ? "The agent uses the ChatGPT account Codex is signed in to on this Mac. OpenAI allows this in local and open-source apps, not commercial or hosted ones. Generate Text, Generate Image, Speak and Transcribe patches use the API key."
                        : "Used by the agent and by Generate Text, Generate Image, Speak and Transcribe patches.",
                    provider: .openAI
                )
            }
            Section {
                Picker("Agent signs in with", selection: $geminiUsesAccount) {
                    Text("Google Account (Antigravity)").tag(true)
                    Text("API Key").tag(false)
                }
                if geminiUsesAccount { problemRow(for: .gemini) }
                APIKeyRow(keys: keys, account: AssistantProvider.gemini.keyAccount)
            } header: {
                ProviderHeader("Gemini", status: geminiUsesAccount ? accountStatus(of: .gemini) : status(of: .gemini))
            } footer: {
                ProviderFooter(
                    geminiUsesAccount
                        ? "The agent uses the Google account Antigravity is signed in to on this Mac. Google's terms allow its unmodified CLI in another app, over ACP."
                        : "Used by the agent.",
                    provider: .gemini
                )
            }
            Section {
                APIKeyRow(keys: keys, account: AIKeys.xai)
            } header: {
                ProviderHeader("xAI", status: status(of: .xai))
            } footer: {
                ProviderFooter("Used by the agent.", provider: .xai)
            }
            Section {
                Picker("Agent signs in with", selection: $openCodeUsesAccount) {
                    Text("OpenCode Account").tag(true)
                    Text("API Key").tag(false)
                }
                if openCodeUsesKey {
                    APIKeyRow(keys: keys, account: AssistantProvider.openCode.keyAccount)
                } else {
                    problemRow(for: .openCode)
                }
            } header: {
                ProviderHeader("OpenCode Go", status: openCodeUsesKey ? status(of: .openCode) : accountStatus(of: .openCode))
            } footer: {
                ProviderFooter(
                    (openCodeUsesKey
                        ? "Used by the agent. "
                        : "The agent uses the OpenCode account signed in on this Mac. ")
                        + "OpenCode Go is a monthly subscription: one allowance across models from many makers. With Extra Usage on in the OpenCode console, use past the allowance is billed to your balance there.",
                    provider: .openCode
                )
            }
            OpenRouterSection(keys: keys)
            LocalModelsSection(keys: keys)
            Section {
                APIKeyRow(keys: keys, account: AIKeys.unsplash, prompt: "Paste access key")
            } header: {
                ProviderHeader("Unsplash", status: keys.hasKey(account: AIKeys.unsplash) ? .ready("Ready") : .off("No access key"))
            } footer: {
                Text("Finds photos for Unsplash Photo patches. A free key from an Unsplash developer app allows 50 searches an hour. [Get an access key](https://unsplash.com/oauth/applications)")
            }
            Section {
                LabeledContent("Model", value: apple.available ? apple.detail : "Not available")
            } header: {
                ProviderHeader("Apple Intelligence", status: apple.available ? .ready("On this Mac") : .off("Not available"))
            } footer: {
                Text(apple.available
                    ? "Answers in Generate Text, Generate Object, Speak, Transcribe and Translate patches with the apple-on-device model, on this Mac and on the iPhone player. No key, no cost, and nothing leaves the device."
                    : "\(apple.detail) Generate Text, Generate Object, Speak, Transcribe and Translate patches use it with the apple-on-device model.")
            }
            Section {
                Toggle("Ask before a prototype uses a key", isOn: $asksFirst)
            } header: {
                Text("Privacy")
            } footer: {
                Text("API keys are kept in the keychain on this Mac and sent only to their own provider. Usage is billed to your account with that provider.")
            }
        }
        // Asked as soon as an account is chosen, and again when Tango comes back to the front
        // (the person may have signed in in Terminal meanwhile). Gemini's probe also keeps
        // the models agy lists for the menu, so they are there before the first chat.
        // Every time the pane appears, not only the first: Settings' tabs keep its state, and
        // leaving the tab cancels a check under way.
        .onAppear { checkAccounts() }
        // Go's catalog names its models and, on a key, is the menu; it needs no key to fetch.
        // Not in previews, which stand in for every outside program and service.
        .task { if AccountProbes.replacement == nil { await GoCatalog.refresh() } }
        .onChange(of: onAccounts) { checkAccounts() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkAccounts()
        }
        .onDisappear { checking?.cancel() }
    }

    private func status(of provider: AssistantProvider) -> ProviderStatus {
        keys.hasKey(account: provider.keyAccount) ? .ready("Ready") : .off("No API key")
    }

    /// A provider on an account: signed in when its program says so. Nothing while its
    /// problem row says what is wrong, so the header does not repeat it.
    private func accountStatus(of provider: AssistantProvider) -> ProviderStatus? {
        guard let check = accountChecks[provider] else { return .off("Checking…") }
        return check.status
    }

    /// What is wrong with a provider on an account and how to fix it, under its picker;
    /// nothing while it is signed in or still being asked.
    @ViewBuilder private func problemRow(for provider: AssistantProvider) -> some View {
        if let fix = accountChecks[provider]?.fix {
            AccountProblemRow(fix: fix) { checkAccounts() }
                .id(fix.title + (fix.command ?? ""))
        }
    }

    /// Asks each program in use whether it can answer, showing each answer as it comes (a
    /// slow agy holds back only Gemini). An answer already shown stays until the new one
    /// replaces it, so it does not flicker.
    private func checkAccounts() {
        checking?.cancel()
        checkRun += 1
        let run = checkRun
        let providers = Set(onAccounts)
        checking = Task {
            await WelcomeAIStatus.eachAnswer(providers, probe: { await AccountCheck.check($0) }) { provider, check in
                guard run == checkRun else { return }
                accountChecks[provider] = check
            }
        }
    }

    /// What the pane warns while any provider answers through a program signed in on this
    /// Mac, naming only the programs in use; nil while every one is on a key. (On an account a
    /// provider needs no key; its header says whether its program is signed in.) Antigravity is left out: Google's terms allow its unmodified CLI in
    /// another app's interface over ACP. So is Codex: OpenAI's app-server docs allow its own
    /// ChatGPT sign-in in a local or open-source app (docs/editor-and-assistant.md, "Account sign-in").
    static func accountWarning(for providers: [AssistantProvider]) -> String? {
        let programs = providers.filter { $0 != .gemini && $0 != .openAI }.compactMap(\.accountProgram)
        guard let last = programs.last else { return nil }
        let named = programs.count == 1
            ? "the \(last) program"
            : "the \(programs.dropLast().joined(separator: ", ")) and \(last) programs"
        return "Account sign-in uses \(named) signed in on this Mac. It is for development on your own Mac only: a build you distribute must use API keys."
    }
}

/// A provider on an account that cannot answer: what is wrong and the one step that fixes it,
/// under its picker. Tango asks again on its own when it comes back to the front (as after
/// signing in in Terminal); Check Again is for when it never left.
private struct AccountProblemRow: View {
    let fix: AccountFix
    let checkAgain: () -> Void
    @State private var copied = false
    /// What to run by hand when Sign In could not open Terminal.
    @State private var byHand: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(fix.title, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .fontWeight(.medium)
                Spacer()
                Button("Check Again", action: checkAgain)
                    .controlSize(.small)
            }
            Text(fix.detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let command = fix.command {
                HStack(spacing: 8) {
                    Text(command)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copied = true
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary, in: .rect(cornerRadius: 6))
            }
            if let link = fix.link {
                Link(link.title, destination: link.url)
            }
            if let provider = fix.signIn {
                Button("Sign In…") {
                    Task {
                        // Found when the row was shown, so this finds it too; if it is gone
                        // since, Check Again says so.
                        guard let launch = await AssistantSession.signInLaunch(for: provider) else {
                            checkAgain()
                            return
                        }
                        do {
                            try AssistantSession.openSignIn(launch)
                            byHand = nil
                        } catch {
                            byHand = AssistantSession.signInCommand(for: provider).byHand
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                if let byHand {
                    // The by-hand words mark commands with backticks: read as Markdown.
                    Label(LocalizedStringKey(byHand), systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Whether a provider can answer, in a few words beside its name.
enum ProviderStatus: Equatable {
    case ready(String)
    case off(String)
}

private struct ProviderHeader: View {
    let name: String
    let status: ProviderStatus?

    init(_ name: String, status: ProviderStatus?) {
        self.name = name
        self.status = status
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(name)
            Spacer()
            Group {
                switch status {
                case let .ready(text):
                    // A shape as well as a color, for those who cannot tell green from gray.
                    Label(text, systemImage: "checkmark.circle.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.green)
                case let .off(text):
                    Text(text).foregroundStyle(.secondary)
                case nil:
                    EmptyView()
                }
            }
            .font(.subheadline)
        }
    }
}

/// What a provider is used for, and where its keys are made.
private struct ProviderFooter: View {
    let text: String
    let provider: AssistantProvider

    init(_ text: String, provider: AssistantProvider) {
        self.text = text
        self.provider = provider
    }

    var body: some View {
        if let url = provider.consoleURL {
            Text("\(text) [Get an API key](\(url.absoluteString))")
        } else {
            Text(text)
        }
    }
}

/// One key: a field to paste it into, or the end of the one that is saved.
private struct APIKeyRow: View {
    let keys: AIKeys
    let account: String
    var prompt = "Paste API key"
    /// Called after the key is saved or removed here.
    var changed: (() -> Void)?
    @State private var entry = ""
    @State private var problem: String?

    var body: some View {
        LabeledContent("API key") {
            HStack {
                if let hint = keys.hints[account] {
                    Text("Ends in \(hint)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button("Remove", role: .destructive) {
                        do {
                            try keys.remove(account: account)
                            problem = nil
                            changed?()
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                } else {
                    // The words go inside the field: as a label they stand beside it and wrap.
                    SecureField("API key", text: $entry, prompt: Text(prompt))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                        .onSubmit(save)
                    Button("Save", action: save)
                        .disabled(entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        if let problem {
            Text(problem).font(.caption).foregroundStyle(.red)
        }
    }

    private func save() {
        do {
            try keys.set(entry, account: account)
            entry = ""
            problem = nil
            changed?()
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// A server on this Mac or network that runs models: which one, where, and what it has.
struct LocalModelsSection: View {
    let keys: AIKeys
    @AppStorage(AssistantSettings.localURLKey) private var address = AssistantSettings.localPresets[0].url
    @AppStorage(AssistantSettings.localSeesPicturesKey) private var seesPictures = false
    @AppStorage(AssistantSettings.localFullPromptKey) private var fullPrompt = false
    @AppStorage(AssistantSettings.localKeyServerKey) private var keyServer = ""
    @AppStorage(AssistantSettings.localModelsKey) private var listed = ""
    @AppStorage(AssistantSettings.localHiddenModelsKey) private var hidden = ""
    @State private var checking = false
    @State private var picking = false
    @State private var connecting: Task<Void, Never>?
    @State private var problem: String?

    private static let other = "Other"

    private var models: [String] { AssistantSettings.models(in: listed) }

    /// The app whose usual address is the one entered, or Other.
    private var server: Binding<String> {
        Binding(
            get: { AssistantSettings.preset(for: address) ?? Self.other },
            set: { name in
                guard let preset = AssistantSettings.localPresets.first(where: { $0.name == name }) else { return }
                address = preset.url
                connect()
            }
        )
    }

    var body: some View {
        Section {
            Picker("Server", selection: server) {
                ForEach(AssistantSettings.localPresets, id: \.name) { Text($0.name).tag($0.name) }
                Divider()
                Text(Self.other).tag(Self.other)
            }
            LabeledContent("Address") {
                TextField("Address", text: $address, prompt: Text(AssistantSettings.localPresets[0].url))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onSubmit(connect)
            }
            // A key typed here goes to whichever server is set.
            APIKeyRow(keys: keys, account: AIKeys.local, prompt: "Optional") { keyServer = "" }
            if !keyServer.isEmpty, keys.hints[AIKeys.local] != nil {
                Text("Taken from oMLX: sent only to \(keyServer).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if server.wrappedValue == "oMLX", keys.hints[AIKeys.local] == nil, let omlx = OMLXSettings.read(), let key = omlx.key {
                LabeledContent {
                    Button("Use oMLX's Key") {
                        do {
                            try keys.set(key, account: AIKeys.local)
                            // Tied to oMLX, so another server set later is not sent it.
                            keyServer = omlx.url
                            connect()
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                } label: {
                    Text("oMLX asks for a key")
                    Text("Read from oMLX's settings on this Mac")
                }
            }
            LabeledContent("Models") {
                HStack {
                    if checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Button(models.isEmpty ? "Connect" : "Refresh", action: connect)
                        .disabled(checking)
                    if !models.isEmpty {
                        Button("Choose…") { picking = true }
                            .help("Choose which of the server's models the agent's menu offers")
                    }
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            Toggle("Send pictures to local models", isOn: $seesPictures)
            Toggle(isOn: $fullPrompt) {
                Text("Send the full instructions")
                Text("For new chats. Off, local models get shorter instructions without shaders, scenes, design tools or the component shelf, and start answering much sooner.")
            }
        } header: {
            ProviderHeader("Local Models", status: models.isEmpty ? .off("Not connected") : .ready("Ready"))
        } footer: {
            Text("Used by the agent, from a server that speaks the OpenAI API. Send pictures only to a model that can see them. Small models may not manage the agent's tools.")
        }
        // The models listed are another server's once the address changes.
        .onChange(of: address) {
            listed = ""
            problem = nil
        }
        .sheet(isPresented: $picking) {
            ModelPickerView(
                title: "\(server.wrappedValue == Self.other ? "Local" : server.wrappedValue) Models",
                message: "Choose the models the agent's menu offers. Models the server adds later are offered until you take them out.",
                load: { _ in try await loadCatalog() },
                chosen: Set(AssistantSettings.shownLocalModels(listed: listed, hidden: hidden)),
                choose: { model, on in
                    var out = AssistantSettings.models(in: hidden).filter { $0 != model.id }
                    if !on { out.append(model.id) }
                    hidden = out.joined(separator: "\n")
                }
            )
        }
    }

    private var summary: String {
        let shown = AssistantSettings.shownLocalModels(listed: listed, hidden: hidden)
        return switch (models.count, shown.count) {
        case (0, _): "None found yet"
        case (1, 1): models[0]
        case let (all, shown) where shown < all: "\(shown) of \(all) in the menu"
        case let (all, _): "\(all) models"
        }
    }

    /// The server's models with what it says of them, for the picker; the list the menu
    /// follows is brought up to date with it.
    private func loadCatalog() async throws -> [CatalogModel] {
        guard let base = AssistantSettings.url(from: address) else {
            throw AssistantSetupError(message: "Enter an address such as \(AssistantSettings.localPresets[0].url).")
        }
        do {
            let found = try await ChatTransport.catalog(base: base, key: AssistantSettings.localKey(for: base, keys: keys))
            if AssistantSettings.url(from: address) == base { listed = found.map(\.id).sorted().joined(separator: "\n") }
            return found
        } catch let error as AssistantSetupError {
            throw error
        } catch {
            let config = ChatTransport.Config(name: "The server", base: base, key: nil, model: "")
            throw AssistantSetupError(message: ChatTransport.words(for: error, config: config))
        }
    }

    private func connect() {
        guard let base = AssistantSettings.url(from: address) else {
            problem = "Enter an address such as \(AssistantSettings.localPresets[0].url)."
            return
        }
        checking = true
        problem = nil
        // A new address or preset replaces the check of the one before.
        connecting?.cancel()
        connecting = Task {
            // The spinner stops when this check ends, unless a newer one replaced it.
            defer { if !Task.isCancelled { checking = false } }
            do {
                let found = try await ChatTransport.models(base: base, key: AssistantSettings.localKey(for: base, keys: keys))
                // Still the address that was asked: an answer for an earlier one is not this one's.
                guard AssistantSettings.url(from: address) == base else { return }
                listed = found.joined(separator: "\n")
                if found.isEmpty { problem = "The server answered, but it has no models loaded." }
            } catch {
                guard !Task.isCancelled, AssistantSettings.url(from: address) == base else { return }
                let config = ChatTransport.Config(name: "The server", base: base, key: nil, model: "")
                problem = ChatTransport.words(for: error, config: config)
            }
        }
    }
}

/// OpenRouter: one key, and the models from its catalog the agent's menu offers.
struct OpenRouterSection: View {
    let keys: AIKeys
    @AppStorage(AssistantSettings.openRouterModelsKey) private var chosenText = ""
    @State private var picking = false

    private var chosen: [CatalogModel] { AssistantSettings.catalog(in: chosenText) }

    var body: some View {
        Section {
            APIKeyRow(keys: keys, account: AIKeys.openRouter)
            LabeledContent {
                Button(chosen.isEmpty ? "Choose Models…" : "Edit…") { picking = true }
            } label: {
                Text("Models")
                Text(chosen.isEmpty ? "None in the agent's menu yet" : chosen.count == 1 ? "1 in the agent's menu" : "\(chosen.count) in the agent's menu")
            }
            ForEach(chosen) { model in
                LabeledContent {
                    HStack(spacing: 8) {
                        if let price = ModelCatalog.price(model) {
                            Text(price).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Button("Remove \(model.name)", systemImage: "minus.circle.fill") { set(model, false) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Take it out of the agent's menu")
                    }
                } label: {
                    Text(model.name)
                    Text(model.maker.map { "\($0) · \(model.id)" } ?? model.id)
                }
            }
        } header: {
            ProviderHeader("OpenRouter", status: status)
        } footer: {
            ProviderFooter("Used by the agent. One key reaches hundreds of models from many makers; choose the ones its menu offers. Prices are dollars per million tokens read / written.", provider: .openRouter)
        }
        .sheet(isPresented: $picking) {
            ModelPickerView(
                title: "OpenRouter Models",
                message: "Choose the models the agent's menu offers. The agent builds with tools, so the list starts with models that can call them.",
                load: { force in
                    let catalog = try await OpenRouterCatalog.load(force: force)
                    refresh(from: catalog)
                    return catalog
                },
                chosen: Set(chosen.map(\.id)),
                choose: set,
                kept: chosen,
                startsWithToolsOnly: true
            )
        }
    }

    private var status: ProviderStatus {
        if !keys.hasKey(account: AIKeys.openRouter) { return .off("No API key") }
        return chosen.isEmpty ? .off("No models chosen") : .ready("Ready")
    }

    /// Puts a model in the menu, after those already there, or takes it out.
    private func set(_ model: CatalogModel, _ on: Bool) {
        var models = chosen.filter { $0.id != model.id }
        if on { models.append(model) }
        chosenText = AssistantSettings.text(of: models)
    }

    /// What OpenRouter says now of the models chosen earlier: prices and abilities change.
    private func refresh(from catalog: [CatalogModel]) {
        let latest = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let updated = chosen.map { latest[$0.id] ?? $0 }
        if updated != chosen { chosenText = AssistantSettings.text(of: updated) }
    }
}

/// OpenRouter's catalog, fetched once an hour at most unless asked again: it lists every
/// model in one answer, with no key.
@MainActor enum OpenRouterCatalog {
    private static var cached: (at: Date, models: [CatalogModel])?

    static func load(force: Bool = false) async throws -> [CatalogModel] {
        if !force, let cached, Date().timeIntervalSince(cached.at) < 3600 { return cached.models }
        do {
            let models = chattable(try await ChatTransport.catalog(base: ModelCatalog.openRouterURL, key: nil))
            if !models.isEmpty { cached = (Date(), models) }
            return models
        } catch let error as AssistantSetupError {
            throw error
        } catch {
            let config = ChatTransport.Config(name: "OpenRouter", base: ModelCatalog.openRouterURL, key: nil, model: "")
            throw AssistantSetupError(message: ChatTransport.words(for: error, config: config))
        }
    }

    /// Leaves out OpenRouter's `:batch` variants, which answer batches, not a chat.
    static func chattable(_ models: [CatalogModel]) -> [CatalogModel] {
        models.filter { !$0.id.hasSuffix(":batch") }
    }
}

// MARK: - Agents

/// Coding agents outside the app: the switch for the MCP server, and what to tell them.
struct AgentsSettingsPane: View {
    @Bindable var service: AgentService

    var body: some View {
        Form {
            Section {
                Toggle("Let coding agents control tango", isOn: $service.isEnabled)
                LabeledContent("Status") { Text(status).foregroundStyle(.secondary) }
                if service.totalCalls > 0 {
                    LabeledContent("Activity") {
                        Text(activitySummary).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Agents such as Claude Code, Codex, and Cursor can read, edit, create documents, and push live variations into the Viewer Deck on this Mac only. Their edits can be undone like your own.")
            }
            if let address = service.address {
                Section {
                    command("Claude Code", "claude mcp add --transport http tango \(address)")
                    command("Codex", "codex mcp add tango --url \(address)")
                    command("Cursor / Claude Desktop / JSON", #"{"mcpServers":{"tango":{"url":"\#(address)"}}}"#)
                    command("MCP Endpoint URL", address)
                } header: {
                    Text("Connect")
                } footer: {
                    Text("Run a CLI command in Terminal once, or paste the JSON config into your MCP client. Native MCP Prompts (`sketch_from_code`, `apply_changes`, `ideate_variations`, `add_design_tools`) are included automatically.")
                }
                Section {
                    command("Bring a screen in", "Sketch <file or view> in tango: read get_reference, build it, and mark the baseline.")
                    command("Carry changes back", "Apply what I changed in tango: call get_changes and write it into the code.")
                } header: {
                    Text("Sketch from Code")
                } footer: {
                    Text("Ask a connected agent to build a screen here from your code. Play with it, then ask the agent to write your changes back. The code stays the source of truth.")
                }
            }
        }
    }

    private var activitySummary: String {
        let count = service.totalCalls == 1 ? "1 tool call" : "\(service.totalCalls) tool calls"
        if let active = service.activeTool { return "Running \(active) · \(count)" }
        if let last = service.lastToolAt {
            return "\(count) · last \(last.formatted(.relative(presentation: .named)))"
        }
        return count
    }

    private var status: String {
        switch service.state {
        case nil: "Off"
        case .starting: "Starting…"
        case let .listening(port): "Listening on port \(port)"
        case let .failed(problem): "Could not start: \(problem)"
        }
    }

    private func command(_ name: String, _ text: String) -> some View {
        // The command sits under its name: side by side, a long one wraps and a short one does not.
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
            HStack {
                Text(text)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Copy")
            }
        }
    }
}

#if DEBUG
#Preview("Settings — AI") {
    let _ = PreviewCatalog.installOfflineStubs()
    let service = AgentService(firstPort: DevLaunch.previewAgentPort, retries: 0)
    AgentSettingsView(service: service, initialPane: .ai)
}
#endif
