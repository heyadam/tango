# Fast Dev & Agentic Iteration Loop

Tango supports three complementary fast-iteration loops for Editor UI and AI Assistant work — all with zero external SwiftPM or npm dependencies and zero Release binary impact:

1. **Batch offscreen previews (`papertool preview`)** — render one or many Editor/Assistant/Settings/Welcome scenes in a single process to PNGs + `.prev/` + `manifest.json` + a static `index.html` contact sheet. Best for coding agents and before/after visual checks.
2. **Live auto-relaunch watcher (`./scripts/dev.sh --watch`)** — watches `Sources/` and `App/`, runs incremental cached builds (~7 s for a one-file `PaperEditor` edit), keeps the running window alive on compile errors, and relaunches directly into the same `--scene` or flags on success.
3. **Opt-in ~1 s in-place hot reload (`./scripts/dev.sh --hot`)** — runs Debug `Tango.app` with `TANGO_HOT_RELOAD=1` and `InjectionNext.app` so SwiftUI body and AppKit `draw(_:)` edits update in place without relaunching.

---

## 1. One-Command Batch Previews (`papertool preview`)

```bash
# List all catalog scenes and file-to-scene mappings
swift run papertool preview --list

# Render targeted scenes (dark by default)
swift run papertool preview /tmp/tango-preview welcome agent-chat agent-variations settings-ai

# Render both dark and light appearances at 1x or 2x scale
swift run papertool preview /tmp/tango-preview agent-chat agent-question --appearance both --scale 2

# Auto-pick scenes from changed Swift files
swift run papertool preview /tmp/tango-preview --files Sources/PaperEditor/AssistantQuestionCard.swift

# Open the generated contact sheet (shows dark/light + .prev side-by-side + click-to-zoom)
open /tmp/tango-preview/index.html
```

Every run boots `NSApplication.shared` once, installs offline stubs (`DeviceLink.replacement`, `AccountProbes.replacement`, `AIKeys.replacement` backed by `MemoryVault`) so nothing touches macOS Keychain or spawns `claude`/`codex`/`agy`, rotates existing PNGs into `<out>/.prev/`, and writes `manifest.json` and `index.html`. The `welcome` and `editor` preview surfaces and `papertool editor` set `.environment(\.isStillCapture, true)` (with `.background(.windowBackground)` on editor roots) because offscreen `NSHostingView.cacheDisplay` omits window-server vibrancy and 3D transforms: `LayerSidebar` and `AgentWorkspacePane` render explicit dynamic text/pill tokens and `WelcomeCarouselCard` flattens 3D perspective and blur so captures stay crisp without changing live windows.

### Catalog Scenes

| Scene ID | Surface / Mode | Default Size | Notes |
|---|---|---|---|
| `welcome` | `WelcomeView` | 1000×700 | Pre-warmed gallery carousel + ready AI prompt dock |
| `ide` | `EditorView` (IDE, `player`) | 1440×900 | Default IDE workspace (graph, Inspector, docked Viewer) |
| `ide-canvas` | `EditorView` (IDE + Canvas, `flow`) | 1440×900 | Multi-screen Canvas above Patch Graph |
| `ide-assistant` | `EditorView` (IDE + Assistant sidebar, `card`) | 1440×900 | Sidebar chat with rehearsed edit transcript |
| `agent-empty` | `EditorView` (Agents mode, `empty`) | 1440×900 | Empty-state chat surface + prominent composer |
| `agent-chat` | `EditorView` (Agents mode, `card`) | 1440×900 | Rehearsed conversation, markdown, edit card, docked Viewer |
| `agent-pane` | `EditorView` (Agents mode + summoned pane, `card`) | 1440×900 | Middle Patches pane + Inspector right sidebar |
| `agent-variations` | `EditorView` (Agents mode + 3-agent team, `card`) | 1440×900 | 3 variation cards + ViewerDeck |
| `agent-question` | `EditorView` (Agents mode + question card, `card`) | 1440×900 | Waiting `AssistantQuestionCard` |
| `quick-prompt` | `EditorView` (Cmd-K HUD open, `card`) | 1440×900 | Floating `QuickPromptHUD` overlay |
| `settings-ai` | `AgentSettingsView(initialPane: .ai)` | 600×700 | AI providers & account status with stubbed probes |

---

## 2. Deep-Link Launches & File Watcher

`build-debug.sh` caches `xcodegen generate` behind a SHA-256 stamp (`build/.xcodegen.sha` over `project.yml`, `Package.swift`, `App/`, `Player/`), passes `COMPILER_INDEX_STORE_ENABLE=NO`, skips redundant package resolution when unchanged, and forwards app flags after `--`:

```bash
# Deep-link straight into a scene (no clicking through Welcome/document open)
./build-debug.sh --run -- --scene agent-question
./build-debug.sh --run -- --scene agent-chat --appearance light
./build-debug.sh --run -- --surface settings-agents

# Watch Sources/ + App/ and auto-rebuild/relaunch into the same scene
./scripts/dev.sh --watch --scene agent-chat

# Watch Sources/ and keep .build/previews/index.html continuously refreshed
./scripts/dev.sh --preview agent-chat agent-variations --appearance both
```

### `DevLaunch` Flags

`DevLaunch` reuses `papertool editor`'s flag vocabulary (also readable from `TANGO_DEV_ARGS`):

- `--scene <id>`: expand any `PreviewCatalog` scene (subsequent flags override it)
- `--surface <editor|welcome|gallery|settings-general|settings-ai|settings-agents|extensions>`
- `--doc <gallery-id|empty|path.tango>`
- `--agent-mode`, `--canvas`, `--agent-pane <canvas|patches|inspector>`, `--agent-sidebar <viewer|inspector|views>`
- `--viewer-docked`, `--viewer-floating`, `--select-layer <name>`, `--select-patch <name>`, `--shader-code`, `--quick-prompt`, `--fit-graph`
- `--assistant <text>`, `--chat <text>`, `--attach <csv>`, `--agents`, `--apply`, `--question`, `--queue <text>`
- `--appearance <dark|light>`, `--width <w>`, `--height <h>`

---

## 3. Opt-In ~1 s In-Place Hot Reload (`InjectionNext.app`)

Debug builds of `Tango` link with `-Xlinker -interposable` and `EMIT_FRONTEND_COMMAND_LINES=YES` (`project.yml`, `Debug` config only). Hot reload is strictly opt-in via `TANGO_HOT_RELOAD=1`, so normal Debug launches, `swift test`, `papertool`, and Release builds never load external bundles.

### Setup (3 steps)

1. Install [InjectionNext.app](https://github.com/johnno1962/InjectionNext) in `/Applications`.
2. Open `InjectionNext.app` and select this repository folder (it reads Xcode's emitted frontend command lines from `build/`).
3. Launch Tango with hot reload enabled:
   ```bash
   ./scripts/dev.sh --hot --scene agent-chat
   ```

### What Hot-Reloads vs. What Needs a Relaunch

| Change | In-place (~1 s) | Quick relaunch (`--watch`) |
|---|---|---|
| SwiftUI `body`, padding, colors, fonts, modifiers (`@ObserveInjection` + `.enableInjection()`) | Yes | — |
| AppKit `draw(_:)` / layout in `PatchEditorView`, `CanvasView`, `ViewerView` (`@objc func injected()`) | Yes | — |
| Adding/removing stored properties on structs/classes, changing type signatures, adding files | No | Yes (~7 s) |
| Changes to `project.yml`, `Package.swift`, or `.metal` shaders | No | Yes (`./build-debug.sh`) |

High-churn views (`WelcomeView`, `AgentChatSurface`, `AssistantView`, `AssistantComposer`, `AgentTeamView`, `AssistantQuestionCard`, `AgentSettingsView`) already carry `@ObserveInjection` + `.enableInjection()`. To opt any other SwiftUI view in, add `@ObserveInjection private var inject` and `.enableInjection()` on its `body` (preserves concrete `Self` type with zero `AnyView` erasure).

Xcode Canvas `#Preview` blocks are also provided under `#if DEBUG` in `AssistantView.swift`, `AssistantComposer.swift`, and `AgentSettingsView.swift`.
