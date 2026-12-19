#if DEBUG
import AppKit
import Foundation
import PaperEngine
import PaperGallery
import PaperLink
import PaperModel
import SwiftUI

/// Plays Claude's side of a conversation for `papertool editor --assistant`, `papertool preview`,
/// `DevLaunch`, and SwiftUI `#Preview`s: reads the document, nudges a view, adds a design tool,
/// inspects the prototype, and replies. Nothing leaves the Mac.
public final class RehearsedTransport: AssistantTransport {
    /// Per-session configuration shared by transports created for one rehearsed chat, avoiding
    /// global mutable state across concurrent or sequential previews.
    public final class Config {
        /// When true, the very next incoming user turn replies with an `ask_user` question card
        /// (and resets this flag to false).
        public var asksOnNextTurn: Bool
        /// When true, every turn is answered, with a change that shows: a line of text added
        /// to the prototype saying what was asked. For a conversation that goes on, as one
        /// from a paired phone does (`papertool link --design --rehearse`), where the
        /// picture-taking default answers once and then leaves the model thinking.
        public var answersEveryTurn: Bool

        public init(asksOnNextTurn: Bool = false, answersEveryTurn: Bool = false) {
            self.asksOnNextTurn = asksOnNextTurn
            self.answersEveryTurn = answersEveryTurn
        }
    }

    public var onMessage: (([String: Any]) -> Void)?
    public var onClose: ((String?) -> Void)?
    private var turns = 0
    private let config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    public func start(progress: @escaping (String) -> Void) async throws {}
    public func stop() {}

    public func send(_ message: [String: Any]) {
        // The question it asked was answered: it goes on from the answer, and ends.
        if config.answersEveryTurn, message["type"] as? String == "tool_result", message["id"] as? String == "ask" {
            let said = (message["text"] as? String ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            DispatchQueue.main.async { [self] in
                onMessage?(["type": "text", "delta": "Going with that: \(said)"])
                onMessage?(["type": "done"])
            }
            return
        }
        guard message["type"] as? String == "user" else { return }
        turns += 1
        if config.asksOnNextTurn {
            config.asksOnNextTurn = false
            let questions: [[String: Any]] = [
                [
                    "question": "How many tabs should the bar have?", "header": "Tabs",
                    "options": [
                        ["label": "Three", "description": "Home, Search and Profile: room for labels under the icons."],
                        ["label": "Five", "description": "Adds Saved and Inbox, with icons only."],
                    ],
                ],
                [
                    "question": "Which of these should it do?", "header": "Behavior", "multiSelect": true,
                    "options": [
                        ["label": "Hide on scroll", "description": "Slides away as the list scrolls down."],
                        ["label": "Badge on Inbox", "description": "A count on the tab that has something new."],
                    ],
                ],
            ]
            DispatchQueue.main.async { [self] in
                onMessage?(["type": "tool_call", "id": "ask", "name": "ask_user", "input": ["questions": questions]])
            }
            return
        }
        if config.answersEveryTurn {
            // What was asked is the message's last line: the document's note comes before it.
            let asked = (message["text"] as? String ?? "").split(whereSeparator: \.isNewline).last.map(String.init) ?? "Hello"
            let turn = turns
            let steps: [(Double, [String: Any])] = [
                (0.2, ["type": "thinking"]),
                (0.5, ["type": "thought", "delta": "They asked: \(asked). I'll add it to the screen as a line of text so it shows."]),
                (1.0, ["type": "tool_call", "id": "edit-\(turn)", "name": "edit_document", "input": ["operations": [
                    ["op": "add_view", "kind": "text", "name": "Note \(turn)", "properties": [
                        "text": asked, "x": 24, "y": 80 + 36 * turn, "fontSize": 22, "textColor": "#FF375F",
                    ]],
                ]]]),
                (1.4, ["type": "text", "delta": "Added **“\(asked)”** "]),
                (1.6, ["type": "text", "delta": "to the screen as a line of text."]),
                (1.8, ["type": "done"]),
            ]
            for (after, step) in steps {
                DispatchQueue.main.asyncAfter(deadline: .now() + after) { [self] in onMessage?(step) }
            }
            return
        }
        // Any turn after the first (when not asking) is left unanswered, so the picture shows an
        // answer in progress: the model still thinking.
        guard turns == 1 else {
            DispatchQueue.main.async { [self] in
                onMessage?(["type": "thinking"])
                onMessage?(["type": "thought", "delta": "The person wants another look. I'll view the prototype at rest, then after a tap, and compare the caption's size with the card's title."])
            }
            return
        }
        let answer = """
        ## What I changed
        The card now opens **a little slower** and settles without a bounce.

        - Lowered the spring's `tension`
        1. Tap the card to try it
        2. Undo below if it is too slow

        ```
        spring.tension = 120
        ```
        """
        DispatchQueue.main.async { [self] in
            onMessage?(["type": "model", "model": "claude-opus-5-5"])
            onMessage?(["type": "thinking"])
            onMessage?(["type": "thought", "delta": "The card feels too bouncy. Lowering the spring's tension slows it, and a caption with a design tool lets the person tune its size."])
            onMessage?(["type": "tool_call", "id": "1", "name": "get_document", "input": [:]])
            onMessage?(["type": "tool_call", "id": "2", "name": "edit_document", "input": ["operations": [
                ["op": "add_view", "kind": "text", "name": "Caption", "properties": ["text": "Hello", "x": 40, "y": 80]],
            ]]])
            onMessage?(["type": "tool_call", "id": "3", "name": "edit_document", "input": ["operations": [
                ["op": "add_design_tool", "name": "Caption", "controls": [
                    ["kind": "slider", "label": "Size", "drives": [["to": "Caption", "input": "fontSize"]]],
                    ["kind": "toggle", "label": "Shown", "drives": [["to": "Caption", "input": "visible"]]],
                ]],
            ]]])
            onMessage?(["type": "tool_call", "id": "4", "name": "view_prototype", "input": [:]])
            onMessage?(["type": "text", "delta": answer])
            onMessage?(["type": "usage", "used": 42_800, "input": 41_200, "cached": 28_000, "output": 1_600, "limit": 200_000])
            onMessage?(["type": "done"])
        }
    }
}

/// One named preview scenario shared across `DevLaunch --scene`, `papertool preview`,
/// `scripts/dev.sh`, and automated UI tests.
public struct PreviewScene: Identifiable, Equatable, Sendable {
    public let id: String
    public let group: String
    public let title: String
    public let launch: DevLaunch
    public let defaultWidth: Double
    public let defaultHeight: Double

    public init(
        id: String,
        group: String,
        title: String,
        launch: DevLaunch,
        defaultWidth: Double? = nil,
        defaultHeight: Double? = nil
    ) {
        self.id = id
        self.group = group
        self.title = title
        var normalized = launch
        normalized.sceneID = id
        if normalized.width == nil { normalized.width = defaultWidth }
        if normalized.height == nil { normalized.height = defaultHeight }
        self.launch = normalized
        let resolved = normalized.resolvedSize
        self.defaultWidth = resolved.width
        self.defaultHeight = resolved.height
    }
}

/// Resolve the same initial cable snapshot as the sheet gets from a running Viewer.
struct SceneEditorPreview: View {
    let store: DocumentStore
    @State private var selection: String?
    @State private var runtime: Runtime?

    var body: some View {
        Group {
            if let layer = store.document.screen.flattened.first(where: { $0.scene != nil }) {
                if runtime != nil { SceneViewport(store: store, id: layer.id, selection: $selection) }
                else { ProgressView("Preparing Scene…") }
            } else {
                ContentUnavailableView("No Scene", systemImage: "cube")
            }
        }
        .onAppear {
            let engine = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
            engine.tick(dt: 0)
            store.runtime = engine
            runtime = engine
        }
    }
}

/// Central catalog of UI preview scenes, offline stubs, and file-to-scene mappings.
public enum PreviewCatalog {
    /// Core scenes covering Tango's highest-churn Editor UI and AI Assistant surfaces.
    public static let scenes: [PreviewScene] = [
        PreviewScene(
            id: "welcome",
            group: "welcome",
            title: "Welcome Window",
            launch: DevLaunch(surface: .welcome),
            defaultWidth: 1000,
            defaultHeight: 700
        ),
        PreviewScene(
            id: "ide",
            group: "ide",
            title: "IDE Workspace",
            launch: DevLaunch(surface: .editor, doc: "player", viewerPlacement: .docked),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "ide-canvas",
            group: "ide",
            title: "IDE + Canvas",
            launch: DevLaunch(surface: .editor, doc: "flow", canvas: true, viewerPlacement: .docked),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "scene-editor",
            group: "ide",
            title: "3D Scene Editor",
            launch: DevLaunch(surface: .sceneEditor, doc: "product")
        ),
        PreviewScene(
            id: "ide-assistant",
            group: "ide",
            title: "IDE + Assistant Sidebar",
            launch: DevLaunch(
                surface: .editor,
                doc: "card",
                viewerPlacement: .docked,
                assistant: "Make the card open a little slower and add a Caption label."
            ),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "agent-empty",
            group: "agents",
            title: "Agents Empty State",
            launch: DevLaunch(surface: .editor, doc: "empty", agentMode: true, viewerPlacement: .docked),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "agent-chat",
            group: "agents",
            title: "Agents Chat + Docked Viewer",
            launch: DevLaunch(
                surface: .editor,
                doc: "card",
                agentMode: true,
                viewerPlacement: .docked,
                assistant: "Make the card open a little slower and add a Caption label."
            ),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "agent-pane",
            group: "agents",
            title: "Agents + Summoned Pane",
            launch: DevLaunch(
                surface: .editor,
                doc: "card",
                agentMode: true,
                agentPane: "patches",
                agentSidebar: .inspector,
                viewerPlacement: .docked,
                assistant: "Make the card open a little slower and add a Caption label."
            ),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "agent-variations",
            group: "agents",
            title: "Agents Team Variations",
            launch: DevLaunch(
                surface: .editor,
                doc: "card",
                agentMode: true,
                viewerPlacement: .docked,
                assistant: "Explore three visual directions for this card.",
                agents: true
            ),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "agent-question",
            group: "agents",
            title: "Agents Question Card",
            launch: DevLaunch(
                surface: .editor,
                doc: "card",
                agentMode: true,
                viewerPlacement: .docked,
                assistant: "Make the card open a little slower and add a Caption label.",
                question: true
            ),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "quick-prompt",
            group: "ide",
            title: "Cmd-K Quick Prompt HUD",
            launch: DevLaunch(
                surface: .editor,
                doc: "card",
                viewerPlacement: .docked,
                quickPrompt: true
            ),
            defaultWidth: 1440,
            defaultHeight: 900
        ),
        PreviewScene(
            id: "share",
            group: "ide",
            title: "File > Share as HTML… sheet",
            launch: DevLaunch(surface: .share, doc: "player"),
            defaultWidth: 860,
            defaultHeight: 620
        ),
        PreviewScene(
            id: "settings-ai",
            group: "settings",
            title: "Settings — AI",
            launch: DevLaunch(surface: .settingsAI),
            defaultWidth: 600,
            defaultHeight: 700
        ),
    ]

    public static func scene(_ id: String) -> PreviewScene? {
        scenes.first { $0.id == id }
    }

    /// Maps `Sources/PaperEditor/*.swift` filenames to the catalog scenes that render them.
    /// Shared by `papertool preview`, `scripts/dev.sh --preview`, and `AGENTS.md`.
    public static let fileToScenes: [String: [String]] = [
        "WelcomeView.swift": ["welcome"],
        "WelcomeAI.swift": ["welcome"],
        "EditorView.swift": ["ide", "agent-chat"],
        "WorkspaceSplitView.swift": ["ide", "agent-pane"],
        "CanvasView.swift": ["ide-canvas"],
        "SceneViewport.swift": ["scene-editor"],
        "SceneBrowser.swift": ["scene-editor"],
        "SceneObjectInspector.swift": ["scene-editor"],
        "SceneInspector.swift": ["scene-editor"],
        "SceneGuides.swift": ["scene-editor"],
        "PatchEditorView.swift": ["ide", "agent-pane"],
        "PatchStyle.swift": ["ide"],
        "InspectorView.swift": ["ide", "agent-pane"],
        "LayerListView.swift": ["ide"],
        "ViewerView.swift": ["ide", "agent-chat"],
        "ViewerDeckView.swift": ["agent-variations"],
        "ToolsPanel.swift": ["ide-assistant", "agent-chat"],
        "AgentModeView.swift": ["agent-empty", "agent-chat", "agent-pane"],
        "AssistantView.swift": ["ide-assistant", "agent-chat"],
        "AssistantComposer.swift": ["agent-empty", "agent-chat"],
        "AssistantAgentsView.swift": ["agent-variations"],
        "AssistantQuestionCard.swift": ["agent-question"],
        "QuickPromptHUD.swift": ["quick-prompt"],
        "AgentSettingsView.swift": ["settings-ai"],
        "AccountCheck.swift": ["welcome", "settings-ai"],
        "ModelPickerView.swift": ["agent-empty", "welcome"],
        "ShareSheetView.swift": ["share"],
    ]

    /// Resolves changed file paths to deduplicated scene IDs in catalog order.
    public static func scenes(forChangedFiles paths: [String]) -> [String] {
        var matched: Set<String> = []
        for path in paths {
            let name = URL(fileURLWithPath: path).lastPathComponent
            if let mapped = fileToScenes[name] {
                matched.formUnion(mapped)
            }
        }
        guard !matched.isEmpty else { return ["ide", "agent-chat"] }
        return scenes.map(\.id).filter { matched.contains($0) }
    }

    // MARK: Offline Stubs

    private static let previewKeysDefaultsSuite = "com.tango.preview.keys"

    /// Token returned by `installOfflineStubs()` that restores live probes and stores on `restore()`.
    public struct OfflineStubScope {
        private let previousDeviceLink: DeviceLink?
        private let previousAccountProbes: AccountProbes?
        private let previousAIKeys: AIKeys?

        fileprivate init(
            deviceLink: DeviceLink?,
            accountProbes: AccountProbes?,
            aiKeys: AIKeys?
        ) {
            previousDeviceLink = deviceLink
            previousAccountProbes = accountProbes
            previousAIKeys = aiKeys
        }

        public func restore() {
            DeviceLink.replacement = previousDeviceLink
            AccountProbes.replacement = previousAccountProbes
            AIKeys.replacement = previousAIKeys
            UserDefaults.standard.removePersistentDomain(forName: PreviewCatalog.previewKeysDefaultsSuite)
        }
    }

    /// Deterministic offline account probes that report every account-backed provider as signed
    /// in without spawning `claude`, `codex`, or `agy` subprocesses.
    static var offlineAccountProbes: AccountProbes {
        AccountProbes(
            environment: [:],
            findNode: { URL(fileURLWithPath: "/usr/local/bin/node") },
            claudeProgram: { URL(fileURLWithPath: "/usr/local/bin/claude") },
            claudeAuthStatus: { _ in Data("{\"loggedIn\":true}".utf8) },
            findProgram: { URL(fileURLWithPath: "/usr/local/bin/\($0)") },
            codexStatus: { _ in (Data("Logged in using ChatGPT\n".utf8), 0) },
            antigravity: { .signedIn },
            openCode: { .signedIn }
        )
    }

    /// Installs in-memory replacements for `DeviceLink`, `AccountProbes`, and `AIKeys` so
    /// headless previews and SwiftUI `#Preview`s never touch macOS Keychain, mutate user
    /// defaults, or spawn CLI subprocesses.
    @discardableResult
    public static func installOfflineStubs() -> OfflineStubScope {
        let scope = OfflineStubScope(
            deviceLink: DeviceLink.replacement,
            accountProbes: AccountProbes.replacement,
            aiKeys: AIKeys.replacement
        )
        DeviceLink.replacement = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false)
        AccountProbes.replacement = offlineAccountProbes
        let defaults = UserDefaults(suiteName: previewKeysDefaultsSuite) ?? .standard
        defaults.removePersistentDomain(forName: previewKeysDefaultsSuite)
        AIKeys.replacement = AIKeys(vault: MemoryVault(), defaults: defaults)
        return scope
    }

    /// Runs `body` with offline stubs installed, always restoring the previous state.
    public static func withOfflineStubs<T>(_ body: () async throws -> T) async rethrows -> T {
        let scope = installOfflineStubs()
        defer { scope.restore() }
        return try await body()
    }
}

// MARK: - Offscreen Batch Renderer

/// Renders any `DevLaunch` or batch of `PreviewScene`s offscreen in a single process,
/// rotating previous PNGs to `.prev/` and writing `manifest.json` + static `index.html`.
public enum PreviewRenderer {
    public struct RenderEntry: Codable, Equatable, Sendable {
        public let scene: String
        public let title: String
        public let group: String
        public let appearance: String
        public let width: Int
        public let height: Int
        public let scale: Double
        public let path: String
        public let previousPath: String?
        public let durationMs: Int
        public let timestamp: String
    }

    public struct Manifest: Codable, Equatable, Sendable {
        public let generatedAt: String
        public let entries: [RenderEntry]
    }

    public enum RenderError: Error, LocalizedError {
        case failedToCreateBitmap(String)
        case failedToEncodePNG(String)

        public var errorDescription: String? {
            switch self {
            case .failedToCreateBitmap(let id): "Could not create bitmap for \(id)"
            case .failedToEncodePNG(let id): "Could not encode PNG for \(id)"
            }
        }
    }

    /// Boots `NSApplication.shared` in accessory mode once so batch renders share one app instance.
    public static func ensureApplication() {
        let app = NSApplication.shared
        if app.activationPolicy() != .accessory && app.activationPolicy() != .regular {
            app.setActivationPolicy(.accessory)
        }
    }

    /// Captures a single `DevLaunch` offscreen with offline stubs installed.
    public static func render(
        _ launch: DevLaunch,
        appearance: DevLaunch.Appearance? = nil,
        scale: Double? = nil,
        settleSeconds: TimeInterval = 0.8,
        extensions: ExtensionStore = .shared
    ) async throws -> NSBitmapImageRep {
        ensureApplication()
        return try await PreviewCatalog.withOfflineStubs {
            try await renderWithoutScoping(
                launch,
                appearance: appearance,
                scale: scale,
                settleSeconds: settleSeconds,
                extensions: extensions
            )
        }
    }

    private static func renderWithoutScoping(
        _ launch: DevLaunch,
        appearance: DevLaunch.Appearance? = nil,
        scale: Double? = nil,
        settleSeconds: TimeInterval = 0.8,
        extensions: ExtensionStore = .shared
    ) async throws -> NSBitmapImageRep {
        let resolvedAppearance = appearance ?? launch.appearance ?? .dark
        let nsAppearance = resolvedAppearance.nsAppearance
        let previousAppAppearance = NSApplication.shared.appearance
        NSApplication.shared.appearance = nsAppearance
        defer { NSApplication.shared.appearance = previousAppAppearance }

        let size = launch.resolvedSize
        let rootView: AnyView
        switch launch.surface {
        case .sceneEditor:
            let prepared = try await launch.prepareEditor(extensions: extensions)
            rootView = AnyView(SceneEditorPreview(store: prepared.store)
                .frame(width: size.width, height: size.height)
                .background(.windowBackground)
                .preferredColorScheme(resolvedAppearance.colorScheme))
        case .editor:
            let prepared = try await launch.prepareEditor(extensions: extensions)
            rootView = AnyView(
                EditorView(
                    store: prepared.store,
                    assistant: prepared.chats,
                    extensions: extensions,
                    restoresWindowState: false
                )
                .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        case .welcome:
            await WelcomeThumbnails.shared.prewarmWelcomeCarousel()
            rootView = AnyView(
                WelcomeView()
                    .background(.windowBackground)
                    .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        case .gallery:
            rootView = AnyView(
                GalleryView()
                    .background(.windowBackground)
                    .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        case .settingsGeneral:
            let service = AgentService(firstPort: DevLaunch.previewAgentPort, retries: 0)
            rootView = AnyView(
                AgentSettingsView(service: service, initialPane: .general)
                    .background(.windowBackground)
                    .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        case .settingsAI:
            let service = AgentService(firstPort: DevLaunch.previewAgentPort, retries: 0)
            rootView = AnyView(
                AgentSettingsView(service: service, initialPane: .ai)
                    .background(.windowBackground)
                    .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        case .settingsAgents:
            let service = AgentService(firstPort: DevLaunch.previewAgentPort, retries: 0)
            rootView = AnyView(
                AgentSettingsView(service: service, initialPane: .agents)
                    .background(.windowBackground)
                    .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        case .share:
            // The page made before the picture is taken, so it shows the sheet ready. The web
            // view draws out of process, so the picture has the page only if it drew in time.
            // The note set before `generate` is in the page it makes (typing before the bundle
            // exists writes nothing).
            let prepared = try await launch.prepareEditor(extensions: extensions)
            let model = ShareModel(store: prepared.store, name: Gallery.item(launch.doc)?.title ?? launch.doc)
            model.note = "Tap the cover to pause. The glow follows the music's spring, so it eases out instead of stopping."
            await model.generate()
            rootView = AnyView(
                ShareSheetView(model: model)
                    .background(.windowBackground)
                    .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        case .extensions:
            rootView = AnyView(
                ExtensionManagerView(extensions: extensions)
                    .background(.windowBackground)
                    .preferredColorScheme(resolvedAppearance.colorScheme)
            )
        }

        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = nsAppearance
        let host = NSHostingView(rootView: rootView)
        host.frame = CGRect(origin: .zero, size: size)
        window.contentView = host
        window.setFrameOrigin(CGPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        await pumpMainRunLoop(seconds: settleSeconds * 0.55)
        host.layoutSubtreeIfNeeded()
        await pumpMainRunLoop(seconds: settleSeconds * 0.45)

        let bitmap: NSBitmapImageRep
        if let scale, scale.isFinite, scale > 0 {
            let clampedScale = min(max(scale, 0.25), 4.0)
            let pixelsWide = max(1, min(16384, (Double(size.width) * clampedScale).rounded().whole))
            let pixelsHigh = max(1, min(16384, (Double(size.height) * clampedScale).rounded().whole))
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelsWide,
                pixelsHigh: pixelsHigh,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                throw RenderError.failedToCreateBitmap(launch.sceneID ?? launch.surface.rawValue)
            }
            rep.size = host.bounds.size
            bitmap = rep
        } else {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw RenderError.failedToCreateBitmap(launch.sceneID ?? launch.surface.rawValue)
            }
            bitmap = rep
        }

        nsAppearance.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        return bitmap
    }

    /// Renders a list of scenes in one process, rotating prior PNGs into `<outputDirectory>/.prev/`,
    /// and writes `manifest.json` and a static dark `index.html` contact sheet.
    /// When `mergeExistingManifest` is true (e.g. incremental `--files` renders), unchanged scenes
    /// already present in `manifest.json` whose PNGs still exist on disk are preserved alongside
    /// the newly rendered entries.
    @discardableResult
    public static func renderBatch(
        scenes: [PreviewScene],
        appearances: [DevLaunch.Appearance] = [.dark],
        scale: Double? = nil,
        settleSeconds: TimeInterval = 0.8,
        outputDirectory: URL,
        extensions: ExtensionStore = .shared,
        mergeExistingManifest: Bool = false,
        onRendered: ((RenderEntry) -> Void)? = nil
    ) async throws -> Manifest {
        ensureApplication()
        let fm = FileManager.default
        let prevDirectory = outputDirectory.appendingPathComponent(".prev", isDirectory: true)
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: prevDirectory, withIntermediateDirectories: true)

        // Deduplicate scenes while preserving order so repeated scene IDs don't self-rotate `.prev/`.
        var seenScenes: Set<String> = []
        let uniqueScenes = scenes.filter { seenScenes.insert($0.id).inserted }
        var seenAppearances: Set<DevLaunch.Appearance> = []
        let uniqueAppearances = appearances.filter { seenAppearances.insert($0).inserted }

        let manifestURL = outputDirectory.appendingPathComponent("manifest.json")
        let priorEntries: [RenderEntry]
        if mergeExistingManifest,
           let data = try? Data(contentsOf: manifestURL),
           let existing = try? JSONDecoder().decode(Manifest.self, from: data) {
            priorEntries = existing.entries.filter { fm.fileExists(atPath: outputDirectory.appendingPathComponent($0.path).path) }
        } else {
            priorEntries = []
        }

        let iso = ISO8601DateFormatter()
        let renderedEntries: [RenderEntry] = try await PreviewCatalog.withOfflineStubs {
            var results: [RenderEntry] = []
            for scene in uniqueScenes {
                for appearance in uniqueAppearances {
                    let started = ContinuousClock.now
                    let bitmap = try await renderWithoutScoping(
                        scene.launch,
                        appearance: appearance,
                        scale: scale,
                        settleSeconds: settleSeconds,
                        extensions: extensions
                    )
                    guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
                        throw RenderError.failedToEncodePNG(scene.id)
                    }

                    let filename = "\(scene.id)-\(appearance.rawValue).png"
                    let destination = outputDirectory.appendingPathComponent(filename)
                    let prevDestination = prevDirectory.appendingPathComponent(filename)
                    var previousRelPath: String?
                    if fm.fileExists(atPath: destination.path) {
                        if fm.fileExists(atPath: prevDestination.path) {
                            try? fm.removeItem(at: prevDestination)
                        }
                        try fm.moveItem(at: destination, to: prevDestination)
                        previousRelPath = ".prev/\(filename)"
                    }

                    try pngData.write(to: destination, options: .atomic)
                    let elapsed = ContinuousClock.now - started
                    let durationMs = max(0, (Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000).rounded().whole)
                    let resolvedSize = scene.launch.resolvedSize
                    let effectiveScale = scale.map { min(max($0, 0.25), 4.0) }
                        ?? (bitmap.size.width > 0 ? Double(bitmap.pixelsWide) / Double(bitmap.size.width) : 1.0)
                    let entry = RenderEntry(
                        scene: scene.id,
                        title: scene.title,
                        group: scene.group,
                        appearance: appearance.rawValue,
                        width: Double(resolvedSize.width).rounded().whole,
                        height: Double(resolvedSize.height).rounded().whole,
                        scale: (effectiveScale * 100).rounded() / 100,
                        path: filename,
                        previousPath: previousRelPath,
                        durationMs: durationMs,
                        timestamp: iso.string(from: Date())
                    )
                    results.append(entry)
                    onRendered?(entry)
                }
            }
            return results
        }

        let finalEntries: [RenderEntry]
        if mergeExistingManifest, !priorEntries.isEmpty {
            let updatedKeys = Set(renderedEntries.map { "\($0.scene)|\($0.appearance)" })
            let kept = priorEntries.filter { !updatedKeys.contains("\($0.scene)|\($0.appearance)") }
            let catalogOrder = Dictionary(uniqueKeysWithValues: PreviewCatalog.scenes.enumerated().map { ($1.id, $0) })
            finalEntries = (kept + renderedEntries).sorted { lhs, rhs in
                let lo = catalogOrder[lhs.scene] ?? Int.max
                let ro = catalogOrder[rhs.scene] ?? Int.max
                if lo != ro { return lo < ro }
                if lhs.scene != rhs.scene { return lhs.scene < rhs.scene }
                return lhs.appearance < rhs.appearance
            }
        } else {
            finalEntries = renderedEntries
        }

        let manifest = Manifest(generatedAt: iso.string(from: Date()), entries: finalEntries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: manifestURL, options: .atomic)

        let html = buildContactSheetHTML(manifest: manifest)
        try Data(html.utf8).write(to: outputDirectory.appendingPathComponent("index.html"), options: .atomic)
        return manifest
    }

    private static func pumpMainRunLoop(seconds: TimeInterval) async {
        let clamped = min(max(seconds, 0.02), 30.0)
        let totalMs = max(20, (clamped * 1000).rounded().whole)
        let steps = max(1, totalMs / 40)
        let stepMs = max(10, totalMs / steps)
        for _ in 0..<steps {
            try? await Task.sleep(for: .milliseconds(stepMs))
        }
    }

    /// Generates a zero-dependency static HTML contact sheet showing Dark/Light cards,
    /// optional previous captures side-by-side, and click-to-zoom lightbox.
    static func buildContactSheetHTML(manifest: Manifest) -> String {
        let groupedOrder = manifest.entries.reduce(into: [String]()) { order, entry in
            if !order.contains(entry.scene) { order.append(entry.scene) }
        }
        let cacheBust = Int(Date().timeIntervalSince1970)
        var cards = ""
        for sceneID in groupedOrder {
            let matching = manifest.entries.filter { $0.scene == sceneID }
            guard let first = matching.first else { continue }
            var figures = ""
            for entry in matching {
                let meta = "\(entry.appearance) · \(entry.width)×\(entry.height) @\(entry.scale)x · \(entry.durationMs) ms"
                figures += """
                <figure class="shot">
                  <figcaption><span>\(HTMLText.escaped(meta))</span></figcaption>
                  <img src="\(HTMLText.escaped(entry.path))?t=\(cacheBust)" alt="\(HTMLText.escaped(entry.scene)) (\(HTMLText.escaped(entry.appearance)))" loading="lazy" onclick="openLightbox(this.src, this.alt)">
                </figure>
                """
                if let prev = entry.previousPath {
                    figures += """
                    <figure class="shot prev" data-prev="1">
                      <figcaption><span>\(HTMLText.escaped(entry.appearance)) · previous</span></figcaption>
                      <img src="\(HTMLText.escaped(prev))?t=\(cacheBust)" alt="\(HTMLText.escaped(entry.scene)) (\(HTMLText.escaped(entry.appearance)) previous)" loading="lazy" onclick="openLightbox(this.src, this.alt)">
                    </figure>
                    """
                }
            }
            cards += """
            <section class="scene" data-group="\(HTMLText.escaped(first.group))">
              <header>
                <div>
                  <h2>\(HTMLText.escaped(first.title))</h2>
                  <code>\(HTMLText.escaped(first.scene))</code>
                </div>
                <span class="badge">\(HTMLText.escaped(first.group))</span>
              </header>
              <div class="grid">\(figures)</div>
            </section>
            """
        }

        let hasPrev = manifest.entries.contains { $0.previousPath != nil }
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>Tango Previews</title>
        <style>
          :root { color-scheme: dark; --bg: #0e0f12; --card: #16181e; --border: #282c36; --text: #eef0f5; --muted: #8b93a7; --accent: #5e8bff; }
          * { box-sizing: border-box; }
          body { margin: 0; font: 13px/1.45 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background: var(--bg); color: var(--text); }
          .topbar { position: sticky; top: 0; z-index: 10; display: flex; align-items: center; justify-content: space-between; gap: 16px; padding: 14px 24px; background: rgba(14,15,18,.88); backdrop-filter: blur(12px); border-bottom: 1px solid var(--border); }
          .topbar h1 { margin: 0; font-size: 15px; font-weight: 600; }
          .topbar .meta { color: var(--muted); font-size: 12px; }
          .controls { display: flex; align-items: center; gap: 12px; }
          .controls label { display: inline-flex; align-items: center; gap: 6px; color: var(--muted); cursor: pointer; user-select: none; }
          main { padding: 20px 24px 48px; display: flex; flex-direction: column; gap: 22px; max-width: 1920px; margin: 0 auto; }
          .scene { background: var(--card); border: 1px solid var(--border); border-radius: 12px; overflow: hidden; }
          .scene header { display: flex; align-items: center; justify-content: space-between; padding: 12px 16px; border-bottom: 1px solid var(--border); }
          .scene h2 { margin: 0; font-size: 14px; font-weight: 600; display: inline; margin-right: 10px; }
          .scene code { color: var(--accent); font: 12px ui-monospace, SFMono-Regular, Menlo, monospace; }
          .badge { font-size: 11px; text-transform: uppercase; letter-spacing: .04em; color: var(--muted); border: 1px solid var(--border); border-radius: 999px; padding: 2px 8px; }
          .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(460px, 1fr)); gap: 16px; padding: 16px; }
          .shot { margin: 0; display: flex; flex-direction: column; gap: 8px; }
          .shot figcaption { color: var(--muted); font-size: 11px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
          .shot img { width: 100%; height: auto; border-radius: 8px; border: 1px solid var(--border); cursor: zoom-in; background: #000; display: block; }
          .shot.prev img { opacity: .88; border-style: dashed; }
          body.hide-prev .shot.prev { display: none; }
          #lightbox { position: fixed; inset: 0; z-index: 100; display: none; align-items: center; justify-content: center; flex-direction: column; gap: 12px; background: rgba(0,0,0,.9); padding: 24px; cursor: zoom-out; }
          #lightbox.open { display: flex; }
          #lightbox img { max-width: 96vw; max-height: 90vh; border-radius: 8px; box-shadow: 0 24px 80px rgba(0,0,0,.7); }
          #lightbox span { color: var(--muted); font: 12px ui-monospace, SFMono-Regular, Menlo, monospace; }
        </style>
        </head>
        <body>
        <div class="topbar">
          <div>
            <h1>Tango Previews</h1>
            <div class="meta">\(manifest.entries.count) captures · generated \(HTMLText.escaped(manifest.generatedAt))</div>
          </div>
          <div class="controls">
            \(hasPrev ? "<label><input type=\"checkbox\" checked onchange=\"document.body.classList.toggle('hide-prev', !this.checked)\"> Show previous (.prev)</label>" : "")
          </div>
        </div>
        <main>\(cards)</main>
        <div id="lightbox" onclick="closeLightbox()"><img id="lb-img" alt=""><span id="lb-caption"></span></div>
        <script>
          function openLightbox(src, alt) {
            document.getElementById('lb-img').src = src;
            document.getElementById('lb-caption').textContent = alt;
            document.getElementById('lightbox').classList.add('open');
          }
          function closeLightbox() { document.getElementById('lightbox').classList.remove('open'); }
          window.addEventListener('keydown', e => { if (e.key === 'Escape') closeLightbox(); });
        </script>
        </body>
        </html>
        """
    }
}
#endif
