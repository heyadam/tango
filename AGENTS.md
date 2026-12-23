# tango

A native macOS app for designing interactive interfaces: a patch graph in which every view is a patch, the patches that give the views behavior, and a live Viewer. The product spec is `tango-product-spec.md`; read it before adding features, and name the section a feature comes from.

This file is the guidance for every coding agent (Claude Code, Codex and others). Keep it here: `CLAUDE.md` only imports it (`@AGENTS.md`), so add nothing to `CLAUDE.md`.

## Build, test, run

```bash
./build-debug.sh [--run] [--hot] [--regen] [-- <DevLaunch flags…>]  # Debug build (skips xcodegen when unchanged; --run launches, --hot enables TANGO_HOT_RELOAD=1)
./scripts/dev.sh --watch [--scene <id>]   # watch Sources/ & App/, incremental rebuild + deep-link relaunch
./scripts/dev.sh --hot [--scene <id>]     # launch Debug Tango.app with opt-in InjectionNext HMR
./scripts/dev.sh --preview [scene…]       # watch Sources/ & refresh .build/previews/index.html
swift test                                # all tests (Swift Testing); run once before finishing
swift test --filter <SuiteName>           # targeted test run while revving
xcodegen generate                         # regenerate Tango.xcodeproj from project.yml (the project is gitignored)
xcodebuild -project Tango.xcodeproj -scheme Tango -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Tango.app

# the iOS player, in the simulator (after touching anything it links: swift test never compiles its UIKit code)
xcodebuild -project Tango.xcodeproj -scheme TangoPlayer -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2' -derivedDataPath build build
scripts/player-shots.sh [gallery id…]   # its pictures beside the Mac's, in build/player-shots

# the web player (File > Share as HTML…; docs/web-player.md): Web/ is a package of its own, with QuickJS
scripts/build-web.sh [--player-only]      # the engine for WebAssembly and the player, into Sources/PaperEditor/WebPlayer/
swift test --package-path Web --scratch-path Web/.build-mac   # scripts in QuickJS (the web's) against JavaScriptCore
node Web/tools/check-share.mjs page.html… [--shots dir]       # a shared page in headless Chrome: desktop, phone touch, short window
```

### Fast inner loop (for UI & Assistant iteration)

When iterating on Editor UI or Assistant views, avoid full app rebuilds on every tweak. Render targeted scenes in one process with `papertool preview` (writes PNGs, `.prev/` copies, `manifest.json`, and `index.html` using offline stubs), run targeted `swift test --filter <Suite>` during revving, and run full `swift test` once before finishing:

```bash
swift run papertool preview /tmp/tango-preview <scene…> [--appearance dark|light|both] [--scale 1|2]
swift run papertool preview --list
```

| Edited file (`Sources/PaperEditor/`) | Scenes to preview |
|---|---|
| `WelcomeView.swift`, `WelcomeAI.swift` | `welcome` |
| `EditorView.swift`, `ViewerView.swift` | `ide`, `agent-chat` |
| `WorkspaceSplitView.swift`, `PatchEditorView.swift`, `InspectorView.swift` | `ide`, `agent-pane` |
| `CanvasView.swift` | `ide-canvas` |
| `PatchStyle.swift`, `LayerListView.swift` | `ide` |
| `AgentModeView.swift` | `agent-empty`, `agent-chat`, `agent-pane` |
| `AssistantView.swift`, `ToolsPanel.swift` | `ide-assistant`, `agent-chat` |
| `AssistantComposer.swift` | `agent-empty`, `agent-chat` |
| `AssistantAgentsView.swift`, `ViewerDeckView.swift` | `agent-variations` |
| `AssistantQuestionCard.swift` | `agent-question` |
| `QuickPromptHUD.swift` | `quick-prompt` |
| `AgentSettingsView.swift` | `settings-ai` |
| `ShareSheetView.swift` | `share` |
| `AccountCheck.swift` | `welcome`, `settings-ai` |
| `ModelPickerView.swift` | `agent-empty`, `welcome` |

See `docs/fast-dev-loop.md` for deep-link flags, `--watch`, and opt-in `InjectionNext.app` hot reload.

In the simulator, the player runs only on an **iPhone 18 Pro with iOS 27.2** (`OS=27.2`). Older iOS 27.0 simulators (including iPhone 17 Pro) lack FoundationModels symbols the 27.2 SDK links and abort at launch with "Symbol not found"; never run the player on them (`Reference/run.sh` uses iPhone 17 Pro by default, or `REFERENCE_DEVICE`, for its iOS 26 app).

CI (`.github/workflows/ci.yml`) runs on pull requests only (and by hand): `swift test` when `Sources/`, `Tests/`, `Extensions/` (which `ExampleExtensionTests` reads), `Examples/*.tango/` (which includes the offline scenes `SceneVignetteTests` reads), `Web/page/` (whose QR encoder `ShareBundleTests` runs), `Package.swift`, `Package.resolved` or `ci.yml` changed, the `TangoPlayer` simulator build when those package files, `ci.yml`, `Player/`, `Icon/`, `project.yml` or something the player links changed (not the editor, papertool or the fixtures), and the web player (`scripts/build-web.sh --no-opt`, `npm test`, the QR test, `Web/tools/smoke.mjs`, the script conformance suite, and a page from `papertool share` checked in Chrome by `Web/tools/check-share.mjs`) when `Web/`, PaperModel, PaperEngine, `Sources/PaperEditor/Share*.swift` or `HTMLText.swift`, `Package.swift`/`Package.resolved` or the web scripts changed. A skipped job counts as passed for the required checks. `claude-review.yml` reviews non-draft PRs from branches here or named contributors. Releases (a signed, notarized DMG on GitHub, from a `v*` tag) are `scripts/release.sh` (which builds the web player File > Share as HTML… inlines first, `scripts/build-web.sh`) and `.github/workflows/release.yml`; `RELEASING.md` has the steps and the signing setup. Hardened runtime is on in Release only, so a new device capability needs its entitlement in `project.yml`.

The app icon is `Icon/Tango.icon`, an Icon Composer file both apps build from (`ASSETCATALOG_COMPILER_APPICON_NAME: Tango`). It holds the full-bleed square artwork only: macOS and iOS cut the rounded shape, the margin, the shadow and the glass edge themselves, so never bake corners into its artwork, `Icon/Tango.icon/Assets/tango.png`. Edit it in Icon Composer (in Xcode's Applications), which also gives it dark and tinted looks.

Requires Xcode 27 / Swift 6.4 / macOS 27 (the iPhone player iOS 27) with its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain` if `xcrun metal --version` fails: the scene shaders are compiled at build time), and `brew install xcodegen`. Claude account sign-in needs Node.js 18.14+ (not an API key), and `dev.sh --watch`/`--preview` need Node 18+.

`papertool` drives the same code without showing a window:

```bash
swift run papertool snapshot-ios <commit-sha>       # refresh the offline iOS snapshot from heyadam/tango-ios (docs/ios-shelf-and-player.md)
swift run papertool examples                       # open and re-save every gallery file, upgraded (after a document format change)
swift run papertool sample-video Sources/PaperGallery/Examples/VideoScrubbing.tango/assets/Sunset.mov   # the clip the Video Scrubbing pattern plays
swift run papertool viewer <doc> out.png [--tap x,y] [--seconds t]
swift run papertool frames <doc> <out-dir> [--tap x,y] [--seconds t] [--every n]   # the web player's frames (Web/FRAME_FORMAT.md), one a tick, with assets/, manifest.json and the Mac's stills: the renderer's fixture
swift run papertool record <doc> out.mov [--tap x,y] [--seconds t] [--no-touches] [--replay '<interact_prototype steps as JSON>']
swift run papertool share <doc> out.html [--title "…"] [--note "…"] [--no-prototype]   # the prototype as one web page, as File > Share as HTML… writes it (needs scripts/build-web.sh once)
swift run papertool editor <doc> out.png [--width w] [--height h] [--appearance light|dark] [--canvas] [--agent-mode] [--agent-pane canvas|patches|inspector] [--agent-sidebar viewer|inspector|views] [--viewer-docked|--viewer-floating] [--select-layer name] [--select-patch name] [--shader-code] [--quick-prompt] [--tools tools.png] [--assistant "<request>" [--chat "<earlier chat>"] [--attach file,…] [--queue "<request>"] [--question] [--agents [--apply] [--viewer row.png [--viewer-tools|--viewer-tools-open] [--tap x,y] [--seconds t] [--tilt yaw,pitch[,roll]] [--no-frame] [--no-island]]]]
swift run papertool preview <out-dir> [scene…] [--appearance dark|light|both] [--scale 1|2] [--files path1,path2,…] | preview --list
swift run papertool json <doc>
swift run papertool arrange <doc> [out.tango] [--layout builtin|elk] [--scope level|cabled|free] [--tidy] [--elk key=value]… [--times n] [--picture out.png [--level view]]   # lay the patches out again and count crossings (no --layout: as they are; --times n repeats the layout, to time it)
swift run papertool reference                       # what agents are told: every view property, patch and port id, component, icon set
swift run papertool link <doc> [--port n] [--edit "<text>"] [--design [--rehearse [ask] | --model <model>]]   # send a document to a player on this Mac (the simulator), as Play on iPhone does; --design also answers a phone that designs
swift run papertool glassfit build/reference/shots blur=24:3 detail=0.3:0.04 …   # fit the glass shader to iOS 26's (after Reference/run.sh glass-checker glass-stripes glass-circle)
swift run papertool redline <pictures> <out> [case…] | redline-motion <recordings> <out> [case…] [--dark]   # compare the shelf with real SwiftUI (docs/ios-shelf-and-player.md)
swift run papertool assistant <doc> "<request>" [--out result.tango] [--model fable|opus|sonnet|haiku|openai:<id>|gemini:<id>|openrouter:<id>|opencode:<id>|local:<id>] [--account] [--base-url http://localhost:8000/v1] [--no-pictures] [--effort low|medium|high|xhigh|max] [--fast] [--agents] [--variations n] [--attach picture-or-video,…] [--log folder]
swift run papertool extension new <name> [folder] | validate <folder> | install <folder> | list | uninstall <id>
swift run papertool extension export-component <doc> <component> <folder> | window out.png [--select id] [--review folder]
```

Every command takes `--extensions <folder>`, which keeps installed extensions there instead of in the app's own folder. Use it whenever you install one to try something: without it `extension install` changes what the person's app has.

`<doc>` is a `.tango` path, `empty`, or a gallery id (`Gallery.items`): `tahoe`, `muir`, `flight`, `chat`, `recipe`, `player`, `holo`, `forecast`, `card`, `kit`, `flow`, `header`, `pinch`, `video`, `photos`, `product`.

## Layout

One Swift package, `TangoKit`, with a strict one-way dependency chain, wrapped by two thin app targets: `App/` (macOS, an `@main` around `EditorScene`) and `Player/` (iOS, an `@main` around `PlayerScene`). Beside it, `Web/` is a package of its own (`Web/Package.swift`, never built by the app's): the engine's WebAssembly entry points (`PaperWeb`), QuickJS (`CQuickJS`, quickjs-ng vendored, MIT) behind the engine's `ScriptEngine` (`PaperScriptQuickJS`), the script conformance suite and `BundleFixture`; `Web/player/` is the page's TypeScript (`docs/web-player.md`).

```
PaperModel  <-  PaperEngine  <-  PaperRender  <-  PaperHost  <-  PaperEditor  <-  App      (macOS)
                                                             <-  PaperPlayer  <-  Player   (iOS)
PaperModel  <-  PaperLink        (PaperEditor sends with it, PaperPlayer receives)
PaperEngine <-  PaperGallery     (PaperEditor, PaperPlayer and papertool; never PaperRender or PaperHost)
PaperGallery <- PaperFixtures    (test targets only)
```

- **PaperModel** — values and documents, no UI imports. `Value`/`PortType`, `Layer`/`LayerProperty`/`ViewType`/`ViewInput`, `Graph`/`PatchNode`/`Connection`/`GraphComment`, `ComponentDefinition`, `Document` (with `normalize` and the version 2 upgrade), `DocumentPackage` (the `.tango` package: `document.json` plus `assets/` and `extensions/`; `PackageArchive`, the same as one `.tangoz` file), `ExtensionManifest` and `PaperExtension` (an extension as its files), `Portable` and `JSONValue` (what it needs of Foundation, so it builds against FoundationEssentials for WebAssembly).
- **PaperEngine** — runs a document. `PatchDefinition` + `StandardPatches`, `PatchRegistry`, `Runtime`, `ResolvedLayer` + `Layout`, `ComponentExpansion`, `Script` (JavaScript patches), `Icons`, `SVGPath`, `Fonts`, `MediaPatches` and `PolyHaven` (icons, fonts, photos and Poly Haven's 3D assets from outside: see "Icons, fonts and photos" in `docs/rendering.md`; `Catalogs/` holds what ships of them), `ControlPatches` (the controls a design tool is made of, `ControlRange`), `ShaderSource` (reads a shader view's source; no Metal), `ShaderTranslator` (that source as GLSL for the web), `FrameEncoder`/`FrameDecoder` (the resolved tree as the web player's bytes), `SymbolSubstitution` (Lucide stand-ins for SF Symbols), `Extension` (`ExtensionSet`, what extensions add to the registry, `ExtensionLog`) and `Drawing` (`DrawCommand`, `ViewPainter`).
- **PaperGallery** — what ships on top of the engine, kept out of it so a change here does not rebuild everything that imports the engine. The gallery's examples are `.tango` files in `Sources/PaperGallery/Examples/`, made and edited in Tango and bundled as they are (`Bundle.module`); `Gallery.swift` lists them (`GalleryItem`, `Gallery.items`, `load()`). Also `ComponentLibrary` (`Library/`: the iOS shelf, its tokens in `SystemStyle`, `ViewTemplate`, the glass shader, and `ReferenceCase`/`ReferenceMotion`, our side of the SwiftUI rig), `Builder.swift` (`SampleDocuments.Builder`, which the test fixtures build with) and `ExampleStyle.swift` (the examples' shared look). Isolation-free and compiles for iOS like the engine. The engine knows nothing of it (an extension's shelf is the engine's `ComponentShelf`); `PaperRender` and `PaperHost` must not depend on it.
- **PaperFixtures** — isolation-free test-only target (`Sources/PaperFixtures/`) holding, in `Examples/`, one handle per gallery example (`SampleDocuments.nowPlaying()` and the rest: the bundled file, with the views and patches its tests use found by name through `ExampleFile`), and `Fixtures.*` builders for engine and editor behaviours that no longer ship as gallery items (`controls`, `scrollingList`, `people`, `liveList`, `signIn`, `swipeMenu`, `sheet`, `camera`, `hoverButton`, `shaderLens`, `shaderBackground`, `nestedScroll`, `photoSelection`). Only test targets depend on it.
- **PaperRender** — `LayerRenderer`: a resolved layer tree to a `CALayer` tree. `ShaderCompiler` and `ShaderSurface` (`ShaderRenderer.swift`): Metal for shader views. `SceneRendering`, `SceneSurface` (`SceneRenderer.swift`), `SceneModels`, `SceneEnvironment` (HDRIs) and `SceneTextures` (materials' maps): Metal for scene views, with ray tracing. `DrawingRasterizer`: what an extension's view drew, as a picture. `VideoStills` and `VideoPlayer` (`VideoRenderer.swift`): AVFoundation for video views. `PhoneFrameSurface`: Metal for the Viewer's 3D iPhone frame.
- **PaperHost** — what anything that hosts a running prototype does that is not a view, so it is written once: `PrototypeNetwork` (a Network Request patch's request as a `URLRequest`, the guarded session, sending), `PictureStore` (the pictures a prototype shows by name: assets decoded once, fetched and made ones kept, `ExtensionImages`), `VideoFiles`, `Viewport` (where a screen goes in the view that shows it), `WebAssets` (Material glyphs and Google fonts fetched and cached, and `WebAssetClient`, which hands them to a renderer), `PolyHavenFiles`, `USDZPacker` and `SceneAssetClient` (Poly Haven's files downloaded, checked and cached, and a scene's models, HDRIs and maps handed to a renderer), `PrototypeSockets`, `AppleIntelligence`, and `PrototypeHost`, which owns a `Runtime`, a `LayerRenderer` and all of those for a view that only forwards touches and frames: the player's `PlayerView`, the Mac's `ViewerView` (which adds the mouse, keys, display link, recording, replays, `DeviceServices` and the person's keys through `handlesAI` and `forwardsRequest`) and `ViewerSnapshot` (no view at all). `AssetSounds` plays sounds for `DeviceServices` and `PlayerDevice`. The Mac's Viewer and Canvas use the rest; a host service a second host needs moves here from `PaperEditor`, it is not copied. AppKit only behind `canImport`.
- **PaperLink** — the wire between the Mac and a phone: `LinkMessage`, `LinkFrame`, `LinkOutbox` and `LinkInbox`, `LinkKey`, `LinkDesign` (what a phone asks of the Mac's assistant, and the chat it is shown), and the sockets (`LinkTransport.swift`). It knows documents, never the engine. No default isolation.
- **PaperPlayer** — the iOS player (see "The device player" in `docs/ios-shelf-and-player.md`): `PlayerStore`, `PlayerLibrary` and `PlayerDesign` (portable, tested on the Mac), and `PlayerScene`, `PlayerView` and `PlayerDesignView` (the experimental design chat), whose files are whole inside `#if os(iOS)`.
- **PaperEditor** — the app's UI. `DocumentStore` (+ `DocumentCommands`, `Clipboard`), `EditorView` (its two modes, IDE and Agents, the second in `AgentModeView`, each laid out in one `WorkspaceSplitView`), `CanvasView`, `PatchEditorView`, `ViewerView` + `ViewerWindow` + `ViewerDeck` + `ViewerDeckView` + `ViewerSnapshot`, `InspectorView`, `LayerListView`, `PatchLibraryView` + `PatchGuide`, `GalleryView`, `DeviceServices`, `Recorder`, Play on iPhone (`DeviceLink`, `DeviceLinkView`, and `PhoneDesign`, a paired phone driving a window's chat), Share (`SharePrototype`: the prototype as one `.tangoz` file), and the assistant (`AssistantToolbox`, `AssistantPrompt`, `AssistantSession`, `AssistantProvider`, `AssistantTransport`, `ChatTransport`, `CodexTransport`, `ACPTransport` (`AntigravityTransport`, `OpenCodeTransport`) + `ChatToolServer`, `OpenCodeGo`, `AssistantView`, `AssistantAgents`, `AssistantQuestions`, `Assistant/sidecar.mjs`), the MCP server for outside agents (`AgentServer`, `AgentListener`, `OpenDocuments`, `AgentSettingsView`), extensions (`ExtensionStore`, `ExtensionNetwork`, `KeyVault`, `ExtensionManagerView`), design tools (`ToolCommands`, `ToolsPanel`), laying patches out (`PatchArranger`, `ElkLayout` with elkjs in `Elk/`), and sharing on the web (`ShareBundle`, `ShareMedia`, `SharePage` + `WebRuntime` with the built web player in `WebPlayer/`, `ShareSheetView`).

`PaperRender`, `PaperHost`, `PaperPlayer`, `PaperEditor` and `papertool` use `defaultIsolation(MainActor.self)`. `PaperModel`, `PaperEngine` and `PaperGallery` are isolation-free and must stay free of AppKit.

The package builds for macOS and iOS. Everything in `Sources/` compiles for macOS and is tested there; `PaperModel`, `PaperEngine`, `PaperGallery`, `PaperRender`, `PaperHost`, `PaperLink` and `PaperPlayer` also compile for iOS, so AppKit and UIKit appear in them only behind `canImport`. `PaperEditor` and `papertool` never build for iOS: only the `TangoPlayer` scheme is built for it (the package's own schemes would try to build the editor).

## Where the rest is

Each subsystem is written up in `docs/`. Read the file before changing what it covers, and keep it true when you do.

| Read | when you touch |
|---|---|
| [engine-and-patches](docs/engine-and-patches.md) | view ports, frame outputs, levels, published ports, old documents; loops, network and AI patches, components, touches, gestures, text fields, scroll views, layout; copying patches; `RandomizedTests`; gallery examples |
| [screens-and-flows](docs/screens-and-flows.md) | screens, Navigate, morphs, swipe back, the Canvas board and its mouse handling |
| [rendering](docs/rendering.md) | shader and scene views, icons, fonts and photos, video, background blur |
| [ios-shelf-and-player](docs/ios-shelf-and-player.md) | the iOS shelf and glass, the SwiftUI reference rig, the iPhone player, Play on iPhone, designing from the phone |
| [editor-and-assistant](docs/editor-and-assistant.md) | the editor window, Inspector, patch graph, Viewer; the assistant; the MCP server; sketching from code |
| [tools](docs/tools.md) | design tools: control patches, `Graph.tools`, the Tools column beside the Viewer, the `*_design_tool` operations, the quick update for stored values |
| [extensions](docs/extensions.md) | extensions, their scripts, requests, keys and drawn views |
| [authoring-examples](docs/authoring-examples.md) | making or changing a gallery example in Tango, and the tests that reach it |
| [fast-dev-loop](docs/fast-dev-loop.md) | fast UI iteration: `papertool preview`, `DevLaunch`, `scripts/dev.sh --watch`/`--hot`, `HotReload` |
| [web-player](docs/web-player.md) | File > Share as HTML…: the one-file web page, its bundle, the web runtime and its scripts, `papertool share`, what the web cannot do |
| [spec-status](docs/spec-status.md) | what is built against the spec; update it when a feature lands |

## Views are patches

This is the model everything else follows from (spec 6.5).

- **A layer in code is a view in the interface.** The Swift types keep the name `Layer…` because a type called `View` would collide with SwiftUI's in every editor file. Everything a person or an agent sees says "view".
- **One object, shown in several places.** A view is one entry in the tree (`Layer`: nesting, order, stored values) plus exactly one graph node of kind `view` bound to it by `layerID`. The outline, the canvas, the Inspector and the patch all read and write the same stored values; the patch itself holds none (`node.inputs` stays empty, `node.name` unused).
- **`Document.normalize()` keeps that true**: one view patch per layer, none for a layer that is gone, the same inside every component. It runs on `Document.init`, on decode, and after every edit in `DocumentStore.changing`, so a new view gets its patch in the same undo step. It is idempotent. It also keeps every stored value as a file would read it back (`Layer.settleStoredValues`, `Document.settleStoredValues(of:)`): a number that is not finite is dropped, so the default applies (JSON cannot write one), and a container's one `padding` is split into horizontal and vertical, as decoding does. The runtime does not depend on it: a tree with no view patches just has no cables.

The rest of the model (ports, frame outputs, levels, published ports, old documents) is in `docs/engine-and-patches.md`.

## How the engine works

- `Runtime.tick(dt:)` is deterministic and has no clock. Tests simulate frames with `advance(seconds:)`; a test that only waits for motion to end uses `settle(within:)`, which stops once nothing wants a frame (not for waiting out a delay that counts time, such as two taps a second apart). Tests run on the main actor one at a time, so a slow one slows the whole run: keep long waits out of `ViewerSnapshot` runs and pixel loops out of generic iterators (debug builds are slow there). One stretch of more than a quarter of a second on it without an `await` (a 2x snapshot of a 3D scene, a scene bake, two hundred frames in a loop) can also fail tests elsewhere that count real time on the main queue: `ChatToolServerTests`' listener drops its connection after 0.25 s idle, and then waits a minute before failing. The runtime does no I/O: the host performs network requests (`requestHandler` / `complete`) and device work (`setDevice`, `deviceEvent`, `takeEffects`), which is what lets tests fake them.
- A patch is a `PatchDefinition`: ports plus `evaluate(inout EvalContext)` over scalar values. A new patch should be about 20 lines in `StandardPatches`.
- A patch re-evaluates only when an input changed or it set `wantsNextFrame`. When nothing wants a frame, `needsAnotherFrame` is false and the Viewer pauses its display link. Idle CPU should be 0.
- Pulses last exactly one frame; the runtime clears them at the emitting patch's turn, after gathering that patch's own inputs, so a patch cabled to itself reads its pulse from the last frame as any back edge does. A patch with a pulse arriving is evaluated even when its inputs equal last frame's, so pulses in two frames running are two.
- Cycles are allowed; a back edge reads the previous frame.

Loops, network and AI patches, components, touches and gestures, text fields, scroll views and layout are in `docs/engine-and-patches.md`.

## Conventions

- **UI uses standard Apple components**: SwiftUI, `NavigationSplitView`, `List`, `Form`, `.inspector`, toolbar items, sheets, Liquid Glass. Only the canvas, patch graph and viewer surfaces are custom-drawn AppKit. Do not hand-roll headers, sidebars, selection highlights or inspectors.
- In files that import SwiftUI or Foundation, write `PaperModel.Document` and `PaperEngine.Port`; the bare names are ambiguous.
- New `PortType`, `LayerKind`, `ViewType`, `LayerProperty` or `PatchCategory` cases break exhaustive switches in the model (`Layer.swift`), the editor (`PatchStyle`, `LayerListView`, `PatchLibraryView`, `PatchEditorView.parse`) and in `LayerRenderer`. Build to find them. A new property also needs a place in `LayerProperty.properties(for:)` (both of them) and in `inspectorSections` (`InspectorView.swift`), alone or in a group row that shares a label (Position is X and Y); a property with a few fixed choices can show them as icons in `optionSymbols`.
- A feature that shows something in the patch graph or on the Canvas calls `DocumentStore.bringGraphIntoView` / `revealInGraph` or `showOnCanvas`, not its own `viewMode` check: in Agents mode those surfaces are in the summoned pane.
- A patch, view type or renderer change that an extension could also provide should go through the same registry and resolved tree; do not add a second path for extensions.
- New optional model fields must decode from older files: use optionals or `decodeIfPresent`. `Document.currentVersion` is 5 (3 made views patches, 4 gave the graph levels, 5 counted the anchor on the parent too).
- Every feature gets tests that drive `Runtime` or `DocumentStore` directly. Tests that register undo need an `UndoManager` with `groupsByEvent = false` and explicit grouping (see `StoreTests`).
- After touching the model, the runtime or the store, run `RandomizedTests` with more seeds, and pin what it finds (`docs/engine-and-patches.md`). A new or changed gallery example follows `docs/authoring-examples.md`.

## Gotchas

- Never write `Int(someDouble)` on a value that comes from a document, a patch or an agent: it stops the app on a number that is too large or not a number (a Loop with a count of -1e308 did). Use `Double.whole`, which clamps. Arithmetic that can overflow into infinity (layout adding huge sizes) ends in `Double.clampedFinite`.
- A shared page runs JavaScript patches in QuickJS, not JavaScriptCore: no `Intl`, local time is UTC, shallower recursion, errors worded differently. After changing `Script.swift` or what scripts are given, run the conformance suite (`swift test --package-path Web --scratch-path Web/.build-mac`). The web draws 3D scenes without ray tracing; `TANGO_NO_RAY_TRACING=1` makes the Mac draw them the same way, to compare.
- `PaperModel` and `PaperEngine` also build for WebAssembly (`scripts/build-web.sh`) against FoundationEssentials alone (`#if os(WASI)` at each import), where `Int` has 32 bits. There is no `JSONSerialization`, `NSRegularExpression`, `NSNumber`, `String(format:)` or full `CharacterSet`: read JSON with `JSONValue` (or `Value.parseJSON`), and use what `Portable.swift` provides; it gives the few Foundation spellings the two use (`trimmingCharacters(in:)`, `range(of:)`, `replacingOccurrences(of:with:)`…) under WASI. Convert a `UInt32` from data with `Int(exactly:)`.
- A pulse is never stored as firing: `store.setLiteral` writes `.pulse(true)` as off, since `Value` saves every pulse as off and a stored one would fire every frame until the document was reopened. Likewise `LayerRenderer.apply` replaces non-finite geometry before Core Animation sees it; keep new geometry going through `finite`.
- A test that uses a `DocumentStore` with an `UndoManager` whose `groupsByEvent` is false must make every edit inside a group, or AppKit stops the test.
- Quit the app before rebuilding (`pkill -x Tango`); a sheet left open blocks a normal quit and you end up testing the old build.
- `xcodegen generate` must be re-run after editing `project.yml` (for example the privacy strings in Info.plist).
