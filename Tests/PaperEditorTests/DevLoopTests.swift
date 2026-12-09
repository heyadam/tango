#if DEBUG
import AppKit
import Foundation
import Testing
@testable import PaperEditor

/// Tests for the fast dev loop: `DevLaunch` flag parsing, `PreviewCatalog` integrity and
/// offscreen rendering in light/dark modes, batch manifest/HTML/`.prev/` rotation, offline
/// stubs (no Keychain or CLI subprocesses), and opt-in `HotReload`.
@MainActor @Suite(.serialized) struct DevLoopTests {

    // MARK: - DevLaunch parsing

    @Test func devLaunchReturnsNilWithoutRecognizedFlags() {
        #expect(DevLaunch.parse([]) == nil)
        #expect(DevLaunch.parse(["-NSDocumentRevisionsDebugMode", "YES"]) == nil)
        #expect(DevLaunch.fromCommandLine(arguments: [], environment: [:]) == nil)
        #expect(DevLaunch.fromCommandLine(arguments: [], environment: ["TANGO_DEV_ARGS": "   "]) == nil)
    }

    @Test func devLaunchExpandsSceneAndAppliesOverrides() throws {
        let launch = try #require(DevLaunch.parse([
            "--scene", "agent-question",
            "--appearance", "light",
            "--width", "1280",
            "--height", "800",
        ]))
        #expect(launch.sceneID == "agent-question")
        #expect(launch.surface == .editor)
        #expect(launch.agentMode == true)
        #expect(launch.question == true)
        #expect(launch.assistant != nil)
        #expect(launch.appearance == .light)
        #expect(launch.resolvedSize == CGSize(width: 1280, height: 800))
    }

    @Test func devLaunchParsesAllFlags() throws {
        let launch = try #require(DevLaunch.parse([
            "--surface", "editor",
            "--doc", "flow",
            "--agent-mode",
            "--canvas",
            "--agent-pane", "patches",
            "--agent-sidebar", "inspector",
            "--viewer-floating",
            "--select-layer", "Card",
            "--select-patch", "Spring",
            "--shader-code",
            "--quick-prompt",
            "--fit-graph",
            "--assistant", "Make it springier",
            "--chat", "Earlier message",
            "--attach", "/tmp/a.png,/tmp/b.png",
            "--agents",
            "--apply",
            "--question",
            "--queue", "One more tweak",
            "--appearance", "dark",
            "--width", "1600",
            "--height", "1000",
        ]))
        #expect(launch.surface == .editor)
        #expect(launch.doc == "flow")
        #expect(launch.agentMode)
        #expect(launch.canvas)
        #expect(launch.agentPane == "patches")
        #expect(launch.agentSidebar == .inspector)
        #expect(launch.viewerPlacement == .floating)
        #expect(launch.selectLayer == "Card")
        #expect(launch.selectPatch == "Spring")
        #expect(launch.shaderCode)
        #expect(launch.quickPrompt)
        #expect(launch.fitGraph)
        #expect(launch.assistant == "Make it springier")
        #expect(launch.chat == "Earlier message")
        #expect(launch.attach == ["/tmp/a.png", "/tmp/b.png"])
        #expect(launch.agents)
        #expect(launch.apply)
        #expect(launch.question)
        #expect(launch.queue == "One more tweak")
        #expect(launch.appearance == .dark)
        #expect(launch.resolvedSize == CGSize(width: 1600, height: 1000))
    }

    @Test func devLaunchHandlesUnknownSceneAndMalformedValues() {
        #expect(DevLaunch.parseResult([]) == .none)
        if case .invalid(let msg) = DevLaunch.parseResult(["--scene", "does-not-exist"]) {
            #expect(msg.contains("does-not-exist"))
        } else {
            Issue.record("Expected .invalid for unknown --scene")
        }
        if case .invalid(let msg) = DevLaunch.parseResult(["--scene"]) {
            #expect(msg.contains("--scene"))
        } else {
            Issue.record("Expected .invalid for missing --scene value")
        }
        #expect(DevLaunch.parse(["--scene", "does-not-exist"]) == nil)
        #expect(DevLaunch.parse(["--scene"]) == nil)
        let partial = DevLaunch.parse(["--surface", "welcome", "--width", "not-a-number", "--height", "-10"])
        #expect(partial?.surface == .welcome)
        #expect(partial?.resolvedSize == CGSize(width: 1000, height: 700))

        // Value that happens to match a flag name must not be reparsed as a flag.
        let literalFlagValue = DevLaunch.parse(["--assistant", "--scene"])
        #expect(literalFlagValue?.assistant == "--scene")
        #expect(literalFlagValue?.sceneID == nil)

        // Extreme dimensions must clamp cleanly instead of trapping when converted to Int.
        let clamped = DevLaunch.parse(["--surface", "welcome", "--width", "1e300", "--height", "1e300"])
        #expect(clamped?.resolvedSize == CGSize(width: DevLaunch.maxDimension, height: DevLaunch.maxDimension))
    }

    @Test func previewScenePropagatesCustomSizeToLaunch() {
        let custom = PreviewScene(
            id: "custom-compact",
            group: "ide",
            title: "Compact",
            launch: DevLaunch(surface: .editor),
            defaultWidth: 800,
            defaultHeight: 500
        )
        #expect(custom.defaultWidth == 800)
        #expect(custom.defaultHeight == 500)
        #expect(custom.launch.resolvedSize == CGSize(width: 800, height: 500))
    }

    @Test func blankAssistantWithQuestionDoesNotHang() async throws {
        let launch = DevLaunch(surface: .editor, doc: "card", agentMode: true, assistant: "   ", question: true)
        let prepared = try await PreviewCatalog.withOfflineStubs {
            try await launch.prepareEditor()
        }
        #expect(prepared.chats?.current.waitingQuestion != nil)
    }

    @Test func fitGraphWinsOverAgentPaneSelectionFocus() async throws {
        let launch = DevLaunch(
            surface: .editor,
            doc: "forecast",
            agentPane: "patches",
            selectLayer: "Forecast Sheet",
            fitGraph: true
        )
        let prepared = try await PreviewCatalog.withOfflineStubs {
            try await launch.prepareEditor()
        }
        #expect(prepared.store.agentPane?.surface == .patches)
        #expect(!prepared.store.selectedNodes.isEmpty)
        #expect(prepared.store.revealNode == nil)
        #expect(!prepared.store.patchFocusIsLatest)
        #expect(prepared.store.fitRequest > 0)
        #expect(prepared.store.takeGraphOpensFitted())
    }

    @Test func fitGraphRevealsPatchesAndConsumesFittedFlagAcrossModes() async throws {
        // Default Design mode: first PatchEditorView mount consumes the fitted flag even though showsPatches starts true.
        let designLaunch = DevLaunch(surface: .editor, doc: "forecast", fitGraph: true)
        let designPrepared = try await PreviewCatalog.withOfflineStubs {
            try await designLaunch.prepareEditor()
        }
        #expect(designPrepared.store.showsPatches)
        _ = PatchEditorView(store: designPrepared.store)
        #expect(!designPrepared.store.takeGraphOpensFitted())

        // Agent mode with no explicit --agent-pane: brings patches pane into view so the mount consumes the flag.
        let agentLaunch = DevLaunch(surface: .editor, doc: "forecast", agentMode: true, fitGraph: true)
        let agentPrepared = try await PreviewCatalog.withOfflineStubs {
            try await agentLaunch.prepareEditor()
        }
        #expect(agentPrepared.store.agentPane?.surface == .patches)
        #expect(agentPrepared.store.takeGraphOpensFitted())
    }

    @Test func settingsPreviewDoesNotMutateUserSettingsPane() async throws {
        let key = "settingsPane"
        let prior = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(SettingsPane.general.rawValue, forKey: key)
        defer {
            if let prior {
                UserDefaults.standard.set(prior, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        let scene = try #require(PreviewCatalog.scene("settings-ai"))
        _ = try await PreviewRenderer.render(scene.launch, appearance: .dark, scale: 1, settleSeconds: 0.1)
        #expect(UserDefaults.standard.string(forKey: key) == SettingsPane.general.rawValue)
    }

    @Test func devLaunchCanvasPreviewDoesNotMutateUserWorkspaceDefaults() async throws {
        let canvasKey = DocumentStore.showsCanvasKey
        let patchesKey = DocumentStore.showsPatchesKey
        let priorCanvas = UserDefaults.standard.object(forKey: canvasKey)
        let priorPatches = UserDefaults.standard.object(forKey: patchesKey)
        UserDefaults.standard.set(false, forKey: canvasKey)
        UserDefaults.standard.set(true, forKey: patchesKey)
        defer {
            if let priorCanvas { UserDefaults.standard.set(priorCanvas, forKey: canvasKey) }
            else { UserDefaults.standard.removeObject(forKey: canvasKey) }
            if let priorPatches { UserDefaults.standard.set(priorPatches, forKey: patchesKey) }
            else { UserDefaults.standard.removeObject(forKey: patchesKey) }
        }

        let canvasScene = try #require(PreviewCatalog.scene("ide-canvas"))
        let canvasPrepared = try await PreviewCatalog.withOfflineStubs {
            try await canvasScene.launch.prepareEditor()
        }
        #expect(canvasPrepared.store.showsCanvas == true)
        #expect(UserDefaults.standard.bool(forKey: canvasKey) == false)
        #expect(UserDefaults.standard.bool(forKey: patchesKey) == true)

        UserDefaults.standard.set(true, forKey: canvasKey)
        UserDefaults.standard.set(false, forKey: patchesKey)
        let chatScene = try #require(PreviewCatalog.scene("agent-chat"))
        let chatPrepared = try await PreviewCatalog.withOfflineStubs {
            try await chatScene.launch.prepareEditor()
        }
        #expect(chatPrepared.store.showsCanvas == false)
        #expect(chatPrepared.store.showsPatches == true)
        #expect(UserDefaults.standard.bool(forKey: canvasKey) == true)
        #expect(UserDefaults.standard.bool(forKey: patchesKey) == false)
    }

    @Test func devLaunchFallsBackToEnvironmentVariable() throws {
        let launch = try #require(DevLaunch.fromCommandLine(
            arguments: [],
            environment: ["TANGO_DEV_ARGS": "--scene agent-chat --assistant \"Hello world\""]
        ))
        #expect(launch.sceneID == "agent-chat")
        #expect(launch.assistant == "Hello world")
    }

    // MARK: - PreviewCatalog invariants

    @Test func previewCatalogHasUniqueIDsAndValidFileMappings() {
        let ids = PreviewCatalog.scenes.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.count >= 10)

        let idSet = Set(ids)
        for (file, mapped) in PreviewCatalog.fileToScenes {
            #expect(!mapped.isEmpty, "File \(file) must map to at least one scene")
            for sceneID in mapped {
                #expect(idSet.contains(sceneID), "File \(file) maps to unknown scene \(sceneID)")
            }
        }

        #expect(PreviewCatalog.scenes(forChangedFiles: ["Sources/PaperEditor/WelcomeView.swift"]) == ["welcome"])
        #expect(PreviewCatalog.scenes(forChangedFiles: [
            "Sources/PaperEditor/AssistantQuestionCard.swift",
            "Sources/PaperEditor/WelcomeView.swift",
        ]) == ["welcome", "agent-question"])
        #expect(PreviewCatalog.scenes(forChangedFiles: ["Sources/PaperEditor/UnmappedFile.swift"]) == ["ide", "agent-chat"])
    }

    // MARK: - Offline stubs

    @Test func offlineStubsAvoidLiveProbesAndRestoreCleanly() async {
        let priorProbes = AccountProbes.replacement
        let priorKeys = AIKeys.replacement
        let priorLink = DeviceLink.replacement

        await PreviewCatalog.withOfflineStubs {
            #expect(AccountProbes.replacement != nil)
            #expect(AIKeys.replacement != nil)
            #expect(DeviceLink.replacement != nil)
            #expect(await AccountCheck.check(.claude) == .signedIn)
            #expect(await AccountCheck.check(.openAI) == .signedIn)
            #expect(await AccountCheck.check(.gemini) == .signedIn)
            #expect(AIKeys.shared === AIKeys.replacement)
        }

        #expect((AccountProbes.replacement != nil) == (priorProbes != nil))
        #expect(AIKeys.replacement === priorKeys)
        #expect(DeviceLink.replacement === priorLink)
    }

    // MARK: - HotReload

    @Test func hotReloadIsOptInAndRespondsToNotification() {
        #expect(HotReload.loadIfAvailable(environment: [:]) == false)
        #expect(HotReload.loadIfAvailable(environment: [HotReload.environmentKey: "0"]) == false)
        #expect(HotReload.loadIfAvailable(environment: [HotReload.environmentKey: "1"], bundlePaths: ["/nonexistent/macOSInjection.bundle"]) == false)

        let before = HotReload.shared.revision
        NotificationCenter.default.post(name: HotReload.notificationName, object: nil)
        #expect(HotReload.shared.revision == before + 1)
    }

    // MARK: - Offscreen rendering & batch rotation

    @Test func catalogScenesRenderNonEmptyInLightAndDark() async throws {
        // Keep default `swift test` fast on the serial main actor by rendering a representative
        // pair (a Settings surface and an Editor surface); set `TANGO_FULL_PREVIEW_TESTS=1` to
        // sweep every catalog scene in both appearances.
        let sweepAll = ProcessInfo.processInfo.environment["TANGO_FULL_PREVIEW_TESTS"] == "1"
        let scenesToRender: [PreviewScene]
        if sweepAll {
            scenesToRender = PreviewCatalog.scenes
        } else {
            scenesToRender = try [
                #require(PreviewCatalog.scene("settings-ai")),
                #require(PreviewCatalog.scene("agent-empty")),
            ]
        }

        for scene in scenesToRender {
            for appearance in [DevLaunch.Appearance.dark, .light] {
                let bitmap = try await PreviewRenderer.render(
                    scene.launch,
                    appearance: appearance,
                    scale: 1,
                    settleSeconds: 0.1
                )
                #expect(bitmap.pixelsWide == Int(scene.defaultWidth), "\(scene.id) (\(appearance.rawValue)) width")
                #expect(bitmap.pixelsHigh == Int(scene.defaultHeight), "\(scene.id) (\(appearance.rawValue)) height")
                #expect(hasNonEmptyPixels(bitmap), "\(scene.id) (\(appearance.rawValue)) bitmap should not be uniform/empty")
            }
        }
    }

    @Test func batchPreviewWritesManifestHTMLAndRotatesPrevious() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TangoDevLoopTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsScene = try #require(PreviewCatalog.scene("settings-ai"))
        let agentScene = try #require(PreviewCatalog.scene("agent-empty"))

        // First pass: PNGs, manifest.json, index.html, no previousPath yet.
        let first = try await PreviewRenderer.renderBatch(
            scenes: [settingsScene],
            appearances: [.dark, .light],
            scale: 1,
            settleSeconds: 0.1,
            outputDirectory: dir
        )
        #expect(first.entries.count == 2)
        #expect(first.entries.allSatisfy { $0.previousPath == nil })
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("index.html").path))

        // Second pass: rotates prior PNGs to .prev/ and records previousPath in manifest & HTML.
        let second = try await PreviewRenderer.renderBatch(
            scenes: [settingsScene],
            appearances: [.dark, .light],
            scale: 1,
            settleSeconds: 0.1,
            outputDirectory: dir
        )
        #expect(second.entries.count == 2)
        for entry in second.entries {
            let prev = try #require(entry.previousPath)
            #expect(prev.hasPrefix(".prev/"))
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(entry.path).path))
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(prev).path))
        }

        let decoded = try JSONDecoder().decode(
            PreviewRenderer.Manifest.self,
            from: Data(contentsOf: dir.appendingPathComponent("manifest.json"))
        )
        #expect(decoded == second)

        let html = try String(contentsOf: dir.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(html.contains("settings-ai-dark.png"))
        #expect(html.contains(".prev/settings-ai-dark.png"))
        #expect(html.contains("Show previous"))

        // Removing the current PNG while leaving an old `.prev/` copy must not mislabel the stale file as previous.
        try FileManager.default.removeItem(at: dir.appendingPathComponent("settings-ai-dark.png"))
        let unrotated = try await PreviewRenderer.renderBatch(
            scenes: [settingsScene, settingsScene],
            appearances: [.dark],
            scale: 1,
            settleSeconds: 0.1,
            outputDirectory: dir,
            mergeExistingManifest: true
        )
        #expect(unrotated.entries.count == 2)
        let darkEntry = try #require(unrotated.entries.first { $0.scene == "settings-ai" && $0.appearance == "dark" })
        #expect(darkEntry.previousPath == nil)
        #expect(unrotated.entries.contains { $0.scene == "settings-ai" && $0.appearance == "light" })

        // Incremental merge of a second scene preserves prior entries in manifest & HTML.
        let merged = try await PreviewRenderer.renderBatch(
            scenes: [agentScene],
            appearances: [.dark],
            scale: 1,
            settleSeconds: 0.1,
            outputDirectory: dir,
            mergeExistingManifest: true
        )
        #expect(merged.entries.count == 3)
        #expect(merged.entries.contains { $0.scene == "settings-ai" && $0.appearance == "light" })
        #expect(merged.entries.contains { $0.scene == "agent-empty" && $0.appearance == "dark" })
    }

    /// Fast raw-buffer variance check (avoids generic pixel iterators in Debug builds).
    private func hasNonEmptyPixels(_ bitmap: NSBitmapImageRep) -> Bool {
        guard let data = bitmap.bitmapData else { return false }
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        let bpr = bitmap.bytesPerRow
        let spp = max(1, bitmap.samplesPerPixel)
        guard width > 0, height > 0, spp >= 3 else { return false }

        let firstR = data[0], firstG = data[1], firstB = data[2]
        let stepX = max(1, width / 40)
        let stepY = max(1, height / 40)
        var y = 0
        while y < height {
            let row = data + y * bpr
            var x = 0
            while x < width {
                let px = row + x * spp
                if px[0] != firstR || px[1] != firstG || px[2] != firstB {
                    return true
                }
                x += stepX
            }
            y += stepY
        }
        return false
    }
}
#endif
