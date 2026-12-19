#if DEBUG
import AppKit
import PaperEngine
import PaperGallery
import PaperModel
import SwiftUI

/// Deep-link launch configuration for fast Debug iteration (`./build-debug.sh --run -- …`,
/// `./scripts/dev.sh --watch …`, and `papertool preview`). Reuses `papertool editor`'s exact
/// flag vocabulary so scripts, agents, and humans share one set of flags.
public struct DevLaunch: Equatable, Sendable {
    public enum Surface: String, Equatable, Sendable, CaseIterable {
        case editor
        case sceneEditor = "scene-editor"
        case welcome
        case gallery
        case settingsGeneral = "settings-general"
        case settingsAI = "settings-ai"
        case settingsAgents = "settings-agents"
        case extensions
        /// File > Share as HTML…'s sheet over the document (`ShareSheetView`).
        case share
    }

    public enum Appearance: String, Equatable, Sendable, CaseIterable {
        case dark
        case light

        public var nsAppearance: NSAppearance {
            NSAppearance(named: self == .light ? .aqua : .darkAqua)!
        }

        public var colorScheme: ColorScheme {
            self == .light ? .light : .dark
        }
    }

    public var surface: Surface
    public var doc: String
    public var agentMode: Bool
    public var canvas: Bool
    public var agentPane: String?
    public var agentSidebar: AgentSidebarTab?
    public var viewerPlacement: ViewerPlacement?
    public var selectLayer: String?
    public var selectPatch: String?
    public var shaderCode: Bool
    public var quickPrompt: Bool
    public var assistant: String?
    public var chat: String?
    public var attach: [String]
    public var agents: Bool
    public var apply: Bool
    public var question: Bool
    public var queue: String?
    public var appearance: Appearance?
    public var width: Double?
    public var height: Double?
    public var sceneID: String?

    public init(
        surface: Surface = .editor,
        doc: String = "card",
        agentMode: Bool = false,
        canvas: Bool = false,
        agentPane: String? = nil,
        agentSidebar: AgentSidebarTab? = nil,
        viewerPlacement: ViewerPlacement? = nil,
        selectLayer: String? = nil,
        selectPatch: String? = nil,
        shaderCode: Bool = false,
        quickPrompt: Bool = false,
        assistant: String? = nil,
        chat: String? = nil,
        attach: [String] = [],
        agents: Bool = false,
        apply: Bool = false,
        question: Bool = false,
        queue: String? = nil,
        appearance: Appearance? = nil,
        width: Double? = nil,
        height: Double? = nil,
        sceneID: String? = nil
    ) {
        self.surface = surface
        self.doc = doc
        self.agentMode = agentMode
        self.canvas = canvas
        self.agentPane = agentPane
        self.agentSidebar = agentSidebar
        self.viewerPlacement = viewerPlacement
        self.selectLayer = selectLayer
        self.selectPatch = selectPatch
        self.shaderCode = shaderCode
        self.quickPrompt = quickPrompt
        self.assistant = assistant
        self.chat = chat
        self.attach = attach
        self.agents = agents
        self.apply = apply
        self.question = question
        self.queue = queue
        self.appearance = appearance
        self.width = width
        self.height = height
        self.sceneID = sceneID
    }

    /// Default window size for this surface when `--width` / `--height` are not overridden.
    public var resolvedSize: CGSize {
        let defaults: CGSize = switch surface {
        case .editor: CGSize(width: 1440, height: 900)
        case .sceneEditor: CGSize(width: 1140, height: 700)
        case .welcome: CGSize(width: 1000, height: 700)
        case .gallery: CGSize(width: 980, height: 760)
        case .settingsGeneral, .settingsAI, .settingsAgents: CGSize(width: 600, height: 700)
        case .extensions: CGSize(width: 900, height: 640)
        case .share: CGSize(width: 860, height: 620)
        }
        let w = min(max(width ?? defaults.width, Self.minDimension), Self.maxDimension)
        let h = min(max(height ?? defaults.height, Self.minDimension), Self.maxDimension)
        return CGSize(width: w, height: h)
    }

    public static let minDimension: Double = 1
    public static let maxDimension: Double = 8192
    /// Non-production MCP port used by preview/dev `AgentService` instances so toggling the
    /// server in dev Settings never conflicts with a running Tango instance.
    public static let previewAgentPort: UInt16 = AgentService.firstPort + 1000

    /// Outcome of parsing command-line or `TANGO_DEV_ARGS` dev-launch flags, distinguishing
    /// normal launches (`.none`) from malformed dev invocations (`.invalid`).
    public enum ParseResult: Equatable, Sendable {
        case none
        case launch(DevLaunch)
        case invalid(String)
    }

    /// Title shown on the single dev window.
    public var windowTitle: String {
        if let sceneID { return "tango dev — \(sceneID)" }
        return "tango dev — \(surface.rawValue)"
    }

    // MARK: Parsing

    private static let booleanFlags: Set<String> = [
        "--agent-mode", "--canvas",
        "--viewer-docked", "--viewer-floating",
        "--shader-code", "--quick-prompt",
        "--agents", "--apply", "--question",
    ]

    private static let valuedFlags: Set<String> = [
        "--scene", "--surface", "--doc",
        "--agent-pane", "--agent-sidebar",
        "--select-layer", "--select-patch",
        "--assistant", "--chat", "--attach", "--queue",
        "--appearance", "--width", "--height",
    ]

    /// Parses dev-launch arguments from `CommandLine.arguments`, falling back to `TANGO_DEV_ARGS`.
    /// Distinguishes normal launches (`.none`) from invalid dev flags (`.invalid`).
    public static func fromCommandLineResult(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ParseResult {
        let cliResult = parseResult(arguments)
        if cliResult != .none {
            return cliResult
        }
        if let envArgs = environment["TANGO_DEV_ARGS"], !envArgs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return parseResult(splitShellWords(envArgs))
        }
        return .none
    }

    /// Convenience wrapper returning the parsed `DevLaunch`, or `nil` for `.none`/`.invalid`.
    public static func fromCommandLine(
        arguments: [String] = Array(CommandLine.arguments.dropFirst()),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DevLaunch? {
        if case .launch(let launch) = fromCommandLineResult(arguments: arguments, environment: environment) {
            return launch
        }
        return nil
    }

    /// Parses an argument array into a `ParseResult`. Unknown system arguments (such as Xcode's
    /// `-NSDocumentRevisionsDebugMode`) are ignored.
    public static func parseResult(_ arguments: [String]) -> ParseResult {
        var tokens: [(flag: String, value: String?)] = []
        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            if booleanFlags.contains(arg) {
                tokens.append((arg, nil))
                i += 1
            } else if valuedFlags.contains(arg) {
                let value = (i + 1 < arguments.count) ? arguments[i + 1] : nil
                tokens.append((arg, value))
                i += (value == nil ? 1 : 2)
            } else {
                i += 1
            }
        }
        guard !tokens.isEmpty else { return .none }

        // Start from a catalog scene if `--scene <id>` is present so any additional flags
        // override fields cleanly (e.g. `--scene agent-chat --appearance light`).
        var launch = DevLaunch()
        if let sceneToken = tokens.last(where: { $0.flag == "--scene" }) {
            let validList = PreviewCatalog.scenes.map(\.id).joined(separator: ", ")
            guard let sceneName = sceneToken.value, !sceneName.isEmpty else {
                let message = "--scene requires a scene ID. Available scenes: \(validList)"
                fputs("tango dev: \(message)\n", stderr)
                return .invalid(message)
            }
            guard let scene = PreviewCatalog.scene(sceneName) else {
                let message = "Unknown scene '\(sceneName)'. Available scenes: \(validList)"
                fputs("tango dev: \(message)\n", stderr)
                return .invalid(message)
            }
            launch = scene.launch
            launch.sceneID = scene.id
            if launch.width == nil { launch.width = scene.defaultWidth }
            if launch.height == nil { launch.height = scene.defaultHeight }
        }

        for (flag, value) in tokens {
            switch flag {
            case "--scene":
                break
            case "--surface":
                if let raw = value, let parsed = Surface(rawValue: raw) {
                    launch.surface = parsed
                }
            case "--doc":
                if let value { launch.doc = value }
            case "--agent-mode":
                launch.agentMode = true
            case "--canvas":
                launch.canvas = true
            case "--agent-pane":
                launch.agentPane = value
            case "--agent-sidebar":
                if let raw = value, let tab = AgentSidebarTab(rawValue: raw) {
                    launch.agentSidebar = tab
                }
            case "--viewer-docked":
                launch.viewerPlacement = .docked
            case "--viewer-floating":
                launch.viewerPlacement = .floating
            case "--select-layer":
                launch.selectLayer = value
            case "--select-patch":
                launch.selectPatch = value
            case "--shader-code":
                launch.shaderCode = true
            case "--quick-prompt":
                launch.quickPrompt = true
            case "--assistant":
                launch.assistant = value
            case "--chat":
                launch.chat = value
            case "--attach":
                if let raw = value {
                    launch.attach = raw.split(separator: ",").map(String.init)
                }
            case "--agents":
                launch.agents = true
            case "--apply":
                launch.apply = true
            case "--question":
                launch.question = true
            case "--queue":
                launch.queue = value
            case "--appearance":
                if let raw = value, let parsed = Appearance(rawValue: raw) {
                    launch.appearance = parsed
                }
            case "--width":
                if let raw = value, let parsed = Double(raw), parsed.isFinite, parsed >= minDimension {
                    launch.width = min(parsed, maxDimension)
                }
            case "--height":
                if let raw = value, let parsed = Double(raw), parsed.isFinite, parsed >= minDimension {
                    launch.height = min(parsed, maxDimension)
                }
            default:
                break
            }
        }
        return .launch(launch)
    }

    /// Convenience wrapper returning the parsed `DevLaunch`, or `nil` for `.none`/`.invalid`.
    public static func parse(_ arguments: [String]) -> DevLaunch? {
        if case .launch(let launch) = parseResult(arguments) {
            return launch
        }
        return nil
    }

    /// Minimal whitespace + quote splitter for `TANGO_DEV_ARGS`.
    static func splitShellWords(_ input: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false

        for ch in input {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }
            if ch == "\\", quote != "'" {
                escaping = true
                continue
            }
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                if !current.isEmpty {
                    words.append(current)
                    current = ""
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    // MARK: Preparation

    public func loadPackage() throws -> DocumentPackage {
        if let item = Gallery.item(doc) {
            return try item.load()
        }
        if doc == "empty" {
            return DocumentPackage(document: .blank())
        }
        return try DocumentPackage(contentsOf: URL(fileURLWithPath: doc))
    }

    public enum PrepareError: Error, LocalizedError {
        case timedOut(String)

        public var errorDescription: String? {
            switch self {
            case .timedOut(let stage): "DevLaunch timed out while waiting for \(stage)"
            }
        }
    }

    private static func waitUntil(
        _ stage: String,
        timeout: Duration = .seconds(10),
        condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                throw PrepareError.timedOut(stage)
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Builds a `DocumentStore` and optional rehearsed `AssistantChats` matching every flag in
    /// this launch specification. Shared by `DevSurfaceHost`, `papertool editor`, and `papertool preview`.
    public func prepareEditor(extensions: ExtensionStore = .shared) async throws -> (store: DocumentStore, chats: AssistantChats?) {
        let package = try loadPackage()
        let store = DocumentStore(package: package, registry: extensions.registry(carrying: package.carried))

        if let name = selectLayer,
           let layer = store.document.screen.flattened.first(where: { $0.name == name }) {
            store.selectedLayers = [layer.id]
        }
        if let name = selectPatch,
           let node = store.document.graph.nodes.first(where: { store.title(for: $0) == name }) {
            store.selectedNodes = [node.id]
        }
        store.setShowsCanvasForThisWindow(canvas)
        if agentMode {
            store.setViewMode(.agent)
        }
        if let placement = viewerPlacement {
            store.setViewerPlacement(placement)
        }
        if let tab = agentSidebar {
            store.showsAgentInspector = true
            store.agentSidebarTab = tab
        }
        if shaderCode, let layer = store.selectedLayer, layer.shader != nil {
            store.editingShader = layer.id
        }
        if quickPrompt {
            // Select the first non-screen layer if nothing is selected so the HUD shows live context.
            if store.selectedNodes.isEmpty,
               let firstChild = store.document.screen.children.first,
               let node = store.document.graph.nodes.first(where: { $0.layerID == firstChild.id }) {
                store.selectedLayers = [firstChild.id]
                store.selectedNodes = [node.id]
            }
            store.showsQuickPrompt = true
        }

        var chats: AssistantChats?
        if let request = assistant {
            let rehearsedConfig = RehearsedTransport.Config()
            let all = AssistantChats(store: store) { RehearsedTransport(config: rehearsedConfig) }
            chats = all
            store.sidebarMode = .assistant

            if let other = chat, !other.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await all.current.send(other)
                try await Self.waitUntil("earlier chat reply") { !all.current.isWorking }
                all.newChat()
            }
            let made = all.current
            if !store.selectedNodes.isEmpty { store.addToAssistant() }
            if !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await made.send(request)
                try await Self.waitUntil("assistant reply") { !made.isWorking }
            }
            if !store.selectedNodes.isEmpty { store.addToAssistant() }
            if !attach.isEmpty {
                await made.attach(attach.map { URL(fileURLWithPath: $0) })
            }
            if agents {
                made.agents = true
                made.fast = true
                let team = await made.startTeam([
                    AgentTeam.Brief(name: "Bold Editorial", brief: "Set it like a magazine page."),
                    AgentTeam.Brief(name: "Soft Glass", brief: "A drifting gradient behind glass."),
                    AgentTeam.Brief(name: "Playful Avatar", brief: "An avatar that reacts to the name."),
                ])
                try await Self.waitUntil("agent team variations") { !team.isWorking }
                if apply, team.runs.count > 1 {
                    team.apply(team.runs[1])
                }
            }
            if question {
                rehearsedConfig.asksOnNextTurn = true
                await made.send("Add a tab bar")
                try await Self.waitUntil("assistant question card") { made.waitingQuestion != nil }
            }
            if let queued = queue, !queued.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await made.send("Now check it once more")
                await made.send(queued)
            }
        }

        if let surfaceName = agentPane {
            store.setViewMode(.agent)
            if surfaceName == "inspector" {
                store.showAgentInspector()
            } else if let paneSurface = AgentSurface(rawValue: surfaceName) {
                if let entry = chats?.current.entries.last(where: { $0.changes?.summary != nil }),
                   let summary = entry.changes?.summary {
                    store.summonAgentPane(for: summary, surface: paneSurface, entryID: entry.id)
                } else {
                    store.setAgentPaneSurface(paneSurface)
                }
            }
        }

        return (store, chats)
    }
}

/// Debug-only `Scene` mirroring `EditorScene` for single-window dev launches. Attaches
/// `EditorCommands()` so shortcuts (Cmd-K, Inspector, mode toggles) work identically to the
/// real app without starting `AgentService`, `DeviceLink`, or document restoration.
public struct DevScene: Scene {
    public let result: DevLaunch.ParseResult

    public init(result: DevLaunch.ParseResult) {
        self.result = result
    }

    public init(launch: DevLaunch) {
        self.result = .launch(launch)
    }

    private var windowTitle: String {
        switch result {
        case .launch(let launch): launch.windowTitle
        case .invalid: "tango dev — invalid launch"
        case .none: "tango dev"
        }
    }

    private var windowSize: CGSize {
        switch result {
        case .launch(let launch): launch.resolvedSize
        case .invalid, .none: CGSize(width: 640, height: 320)
        }
    }

    public var body: some Scene {
        Window(windowTitle, id: "dev-surface") {
            switch result {
            case .launch(let launch):
                if launch.surface == .welcome {
                    DevSurfaceHost(launch: launch)
                        .keepsWindowOpener()
                        .toolbar(removing: .title)
                        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                        .containerBackground(.thickMaterial, for: .window)
                } else {
                    DevSurfaceHost(launch: launch)
                        .keepsWindowOpener()
                }
            case .invalid(let message):
                ContentUnavailableView(
                    "Invalid Dev Launch",
                    systemImage: "exclamationmark.triangle",
                    description: Text(message)
                )
                .padding(24)
            case .none:
                DevSurfaceHost(launch: DevLaunch())
                    .keepsWindowOpener()
            }
        }
        .defaultSize(width: windowSize.width, height: windowSize.height)
        .restorationBehavior(.disabled)
        .commands { EditorCommands() }
    }
}

/// Hosts a single requested surface inside a Debug-only `Window("tango dev", id: "dev-surface")`
/// scene without constructing `EditorScene` (so isolated UI revving never starts `AgentService`
/// or `DeviceLink` listeners, and relaunches never spawn duplicate windows).
public struct DevSurfaceHost: View {
    public let launch: DevLaunch
    @ObserveInjection private var inject
    @State private var store: DocumentStore?
    @State private var chats: AssistantChats?
    @State private var loadError: String?
    @State private var previewService = AgentService(firstPort: DevLaunch.previewAgentPort, retries: 0)

    public init(launch: DevLaunch) {
        self.launch = launch
    }

    public var body: some View {
        Group {
            switch launch.surface {
            case .editor, .sceneEditor:
                if let store {
                    if launch.surface == .sceneEditor {
                        SceneEditorPreview(store: store)
                    } else {
                        EditorView(store: store, assistant: chats, restoresWindowState: false)
                    }
                } else if let loadError {
                    ContentUnavailableView("Dev Launch Failed", systemImage: "exclamationmark.triangle", description: Text(loadError))
                } else {
                    ProgressView("Preparing \(launch.sceneID ?? launch.doc)…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .welcome:
                WelcomeView()
                    .containerBackground(.thickMaterial, for: .window)
            case .gallery:
                GalleryView()
            case .settingsGeneral:
                AgentSettingsView(service: previewService, initialPane: .general)
            case .settingsAI:
                AgentSettingsView(service: previewService, initialPane: .ai)
            case .settingsAgents:
                AgentSettingsView(service: previewService, initialPane: .agents)
            case .extensions:
                ExtensionManagerView()
            case .share:
                if let store {
                    ShareSheetView(store: store, name: Gallery.item(launch.doc)?.title ?? launch.doc)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .preferredColorScheme(launch.appearance?.colorScheme)
        .task {
            if let appearance = launch.appearance {
                NSApp?.appearance = appearance.nsAppearance
            }
            guard [.editor, .share, .sceneEditor].contains(launch.surface), store == nil else { return }
            do {
                let prepared = try await launch.prepareEditor()
                store = prepared.store
                chats = prepared.chats
            } catch {
                loadError = error.localizedDescription
            }
        }
        .enableInjection()
    }
}
#endif
