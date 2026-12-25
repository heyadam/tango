<div align="center">

<img src="docs/assets/app-icon.png" alt="tango app icon" width="96" height="96">

<h1>tango</h1>

<p>
  <strong>A native macOS design tool for exploring interactive UI, designing alongside agents, and mirroring live to your iPhone.</strong>
</p>

<p>
  <a href="https://github.com/heyadam/tango/releases/latest">
    <img alt="Download for macOS" src="docs/assets/download.svg" width="232">
  </a>
</p>

<p>
  <sub>
    Requires macOS 27+
    &nbsp;&middot;&nbsp;
    Signed &amp; Notarized
    &nbsp;&middot;&nbsp;
    <a href="https://github.com/heyadam/tango/releases">All Releases</a>
    &nbsp;&middot;&nbsp;
    <a href="LICENSE">MIT License</a>
  </sub>
</p>

<br>

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/ide-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/ide-light.png">
    <img alt="tango IDE showing Weather in 3D with the Views outline, patch graph, Shader Inspector, live iPhone 18 Pro Viewer and Weather Studio design tools" src="docs/assets/ide-light.png" width="900">
  </picture>
</p>

<p>
  <sub>Weather in 3D in IDE mode — Views outline, patch graph, Shader Inspector, live 3D Viewer, and Weather Studio design tools.</sub>
</p>

<p>
  <a href="#download">Download</a>
  &nbsp;&middot;&nbsp;
  <a href="#gallery">Gallery</a>
  &nbsp;&middot;&nbsp;
  <a href="#highlights">Highlights</a>
  &nbsp;&middot;&nbsp;
  <a href="#design-alongside-agents">Agents &amp; MCP</a>
  &nbsp;&middot;&nbsp;
  <a href="#iphone-player-and-3d-viewer">iPhone Player</a>
  &nbsp;&middot;&nbsp;
  <a href="#build-from-source">Build from Source</a>
  &nbsp;&middot;&nbsp;
  <a href="#documentation">Docs</a>
</p>

</div>

---

Every view in **tango** is a patch in a graph, right next to the patches that give it behavior—gestures, springs, state, network requests, WebSockets, Metal shaders, 3D scenes, and video—while a live Viewer plays the prototype as you edit it.

Lay out a screen, cable a tap to a state, the state to a spring, and the spring to a card's size, position, and corners. Change the motion and feel it at once: the behavior is something you edit directly, not something you describe to an engineer.

## Download

Requires **macOS 27 or later**.

1. **Download the latest `.dmg`** — Go to the [**Latest Release**](https://github.com/heyadam/tango/releases/latest) page and download **`Tango-<version>.dmg`** under **Assets** *(every version and changelog is on the [Releases page](https://github.com/heyadam/tango/releases))*.
2. **Install** — Open the downloaded `.dmg` and drag **Tango** into your **Applications** folder.
3. **Stay up to date** — Signed and notarized by Apple with automatic updates via **Tango › Check for Updates…**.

<details>
<summary>AI provider setup</summary>

<br>

| | Setup |
|---|---|
| **API keys** | Claude, OpenAI, Gemini, OpenRouter, and OpenCode Go run natively with your key in **Settings › AI** |
| **Account sign-in** | Claude account requires **Node.js 18.14+**; Codex, Antigravity, and OpenCode sign-ins use their locally installed CLIs |
| **Local models** | Any OpenAI-compatible server (Ollama, oMLX, LM Studio): start the server, choose its preset or enter its address in **Settings › AI › Local Models**, and click **Connect** |

</details>

## Design systems

[![Install in Tango](https://heyadam.github.io/tango/install/badge.svg)](https://heyadam.github.io/tango/install/#repo=heyadam/tango-ios&branch=main&path=iOS.tangolibrary)

[**Tango iOS**](https://github.com/heyadam/tango-ios) is the official iOS design system and a GitHub template for creating your own library. Tango includes a snapshot for offline use. Open the badge to check for updates.

Choose **Component → Manage Design Systems…** to duplicate the built-in iOS library, create a `.tangolibrary`, add one from disk or connect a GitHub repository. Tango checks for updates and lets you choose when to apply them to each prototype. See [Design system libraries](docs/design-system-components-plan.md).

## Gallery

Open any of the **13 bundled `.tango` examples** from the Welcome window or **File › New from Gallery…**, or pass its ID to `papertool`.

<div align="center">
<table>
  <tr>
    <td align="center" width="33%" valign="top">
      <img alt="Weather in 3D switching between San Francisco sun, storm, Reykjavik snow with aurora and a five-day forecast sheet" src="docs/assets/demo-weather-3d.gif" width="210"><br><br>
      <strong>Weather in 3D</strong> &nbsp;<code>forecast</code><br>
      <sub>3D clouds, Liquid Glass cards &amp; 5-day sheet</sub>
    </td>
    <td align="center" width="33%" valign="top">
      <img alt="Holographic Card tilting on drag with rainbow foil glare and settling back with a spring" src="docs/assets/demo-holo-card.gif" width="210"><br><br>
      <strong>Holographic Card</strong> &nbsp;<code>holo</code><br>
      <sub>Drag-tilted foil rainbow shader &amp; spring</sub>
    </td>
    <td align="center" width="33%" valign="top">
      <img alt="Now Playing toggling play and pause on a spring over a live mesh light shader" src="docs/assets/demo-now-playing.gif" width="210"><br><br>
      <strong>Now Playing</strong> &nbsp;<code>player</code><br>
      <sub>Live mesh light shader &amp; glass controls</sub>
    </td>
  </tr>
</table>
</div>

### Showcase

| Example | ID | What it explores |
|---|---|---|
| **On-Device Chat** | `chat` | Streaming Apple on-device model chat with persistent history and a glowing composer |
| **Recipe from What You Have** | `recipe` | On-device model streaming structured recipe cards from typed ingredients or chips |
| **Now Playing** | `player` | Mesh shader of light, shimmering cover, and glass controls driven by one spring |
| **Holographic Card** | `holo` | Drag-tilted foil rainbow and glare shader that settles back with a spring |
| **Weather in 3D** | `forecast` | Live 3D clouds behind glass cards for sun, storm, and snow, with sky orbit and a five-day sheet |

<details>
<summary>Patterns — 8 focused building blocks</summary>

<br>

| Example | ID | What it explores |
|---|---|---|
| **Card That Opens** | `card` | One spring driving card position, size, corners, and background dimming together |
| **Settings from the Shelf** | `kit` | iOS settings screen built from shelf bars, grouped rows, a switch, and an alert |
| **Screens and Flows** | `flow` | Four screens wired with push, morph, and modal transitions |
| **Sticky Header** | `header` | Scroll-driven header that shrinks cleanly into a navigation bar |
| **Pinch to Zoom** | `pinch` | Multi-touch drag, pinch zoom, and rotation that spring back on release |
| **Video Scrubbing** | `video` | Video playback that scrubs continuously along a bar |
| **Photo Wall** | `photos` | Choose photos from the Photo Library and display them in selection order |
| **Product in 3D** | `product` | 3D statue with drag orbit, finish picker, and a studio lighting design tool |

</details>

## Highlights

<table>
  <tr>
    <td width="50%" valign="top">
      <strong>Views Are Patches</strong><br>
      The Views outline, Canvas, Inspector, and patch graph all edit the same objects. Behavior is live cables with data streaks, and <em>Tidy Patches</em> (<code>elkjs</code>) arranges a level or selection while keeping comments attached.
    </td>
    <td width="50%" valign="top">
      <strong>IDE &amp; Agents Modes</strong><br>
      Switch any window between the patch-first IDE (with sidebar assistant and <code>⌘K</code> Quick Prompt) and chat-first Agents mode: pick views directly from the Viewer, summon scoped Canvas or Patches panes, and compare variations side by side with mirrored touches.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>Live 3D &amp; Resizable Viewer</strong><br>
      Docked or floating in a Metal 3D iPhone 18 Pro (Natural Titanium in Light mode, Black Titanium in Dark mode). Right-drag to peek in 3D, toggle persistent 360° orbit to drive Device Motion, or drag edges in Resizable mode to test adaptive layouts.
    </td>
    <td width="50%" valign="top">
      <strong>Mirror &amp; Design on iPhone</strong><br>
      Stream the front window live to a paired iPhone and follow every edit. Turn on <em>Design from iPhone</em> (experimental) to prompt your Mac's assistant straight from the phone player.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>Design Tools</strong><br>
      Build live control panels—sliders, switches, XY pads, springs, curves, and graphs—docked beside or below the Viewer, where every control is a real patch in your graph.
    </td>
    <td width="50%" valign="top">
      <strong>Screens, Flows &amp; iOS Shelf</strong><br>
      Lay out multi-screen flows on a Canvas board with push, modal, fade, morph, and swipe-back transitions, backed by an iOS 26 shelf measured against SwiftUI with a Metal Liquid Glass shader.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <strong>Shaders, 3D &amp; Real Data</strong><br>
      Metal shader views, ray-traced 3D USDZ scenes with HDRIs and PBR texture maps, video, Photo Library, HTTP, WebSockets, JavaScript, on-device &amp; cloud AI patches, Lucide &amp; Material icons, Google Fonts, Unsplash, and Poly Haven. Drop or paste media right into the graph.
    </td>
    <td width="50%" valign="top">
      <strong>MCP Server &amp; Extensions</strong><br>
      Connect Claude Code, Codex, or any MCP client to sketch screens from code and carry tuned layout and motion back. Add custom patches, views, shaders, and components via sandboxed <code>.tangoextension</code> bundles with declared hosts and Keychain secrets.
    </td>
  </tr>
</table>

## Design Alongside Agents

Work directly with the built-in assistant—powered by **Claude**, **OpenAI**, **Gemini**, **OpenRouter**, **OpenCode Go**, or **local models**—or connect your external coding agent over MCP.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/agents-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/agents-light.png">
    <img alt="tango Agents mode showing chat, a summoned patch graph, the live iPhone 18 Pro Viewer and spring design tools" src="docs/assets/agents-light.png" width="900">
  </picture>
  <p>
    <sub>Agents mode — chat-first workflow with a summoned patch graph, live Viewer, and spring design tools.</sub>
  </p>
</div>

### Connect over MCP

While open, tango serves an MCP endpoint at `http://127.0.0.1:47821/mcp` (**Settings › Agents** has the toggle and copy-ready commands):

```bash
# Claude Code
claude mcp add --transport http tango http://127.0.0.1:47821/mcp

# Codex
codex mcp add tango --url http://127.0.0.1:47821/mcp
```

### Round-trip from code

Sketch a SwiftUI or React Native screen directly from your codebase, refine spacing, colors, and springs visually in tango, and apply the changes back as a clean diff using the Claude Code plugin in [`Integrations/claude-code`](Integrations/claude-code):

```bash
claude --plugin-dir /path/to/tango/Integrations/claude-code
```

Run `/tango:sketch ProfileScreen.swift` to build the screen in tango, tune how it looks and moves, then run `/tango:apply` to write the updates back without committing.

## iPhone Player and 3D Viewer

<table>
  <tr>
    <td align="center" width="320" valign="middle">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/assets/viewer-3d-dark.png">
        <source media="(prefers-color-scheme: light)" srcset="docs/assets/viewer-3d-light.png">
        <img alt="Holographic Card shown inside the tilted 3D Metal iPhone 18 Pro frame" src="docs/assets/viewer-3d-light.png" width="240">
      </picture>
      <br>
      <sub>Holographic Card (<code>holo</code>) in the tilted 3D Metal iPhone 18 Pro frame</sub>
    </td>
    <td valign="top">
      <strong>Mirror live to your device</strong><br>
      Turn on <strong>Play on iPhone</strong> in the Mac toolbar and scan the pairing code with the iOS player. Every layout, shader, and spring edit streams over the local wire, and tilting a paired phone mirrors onto the Mac's 3D frame and Device Motion patch.
      <br><br>
      <strong>Design from iPhone</strong> <em>(experimental)</em><br>
      Enable <em>Design from iPhone</em> in the Play on iPhone panel to open a chat inside the player that drives your Mac's assistant—tweak the running prototype in your hand or start a new one from a prompt.
      <br><br>
      <strong>Run the player yourself</strong><br>
      <em>Simulator (iPhone 18 Pro, iOS 27.2 — older iOS 27.0 simulators abort at launch):</em>
      <pre lang="bash"><code>xcodebuild -project Tango.xcodeproj -scheme TangoPlayer \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2' \
  -derivedDataPath build build</code></pre>
      <em>Physical iPhone:</em> create <code>Player/Signing.local.xcconfig</code> with your team and bundle ID (see <code>Player/Signing.xcconfig</code>), then run the <code>TangoPlayer</code> scheme from Xcode.
    </td>
  </tr>
</table>

## Build from Source

Requires **Xcode 27** (Swift 6.4) on **macOS 27** with the Metal Toolchain, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
# 1. Install prerequisites
brew install xcodegen
xcrun metal --version >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain

# 2. Build and launch Debug Tango.app
./build-debug.sh --run

# 3. Run the test suite (Swift Testing)
swift test
```

<details>
<summary>Manual xcodebuild, fast UI iteration, and <code>papertool</code> CLI</summary>

<br>

#### Build manually with `xcodebuild`

```bash
xcodegen generate
xcodebuild -project Tango.xcodeproj -scheme Tango -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Tango.app
```

#### Fast UI iteration

When editing Editor or Assistant views, avoid a full rebuild on every tweak (see [`docs/fast-dev-loop.md`](docs/fast-dev-loop.md)):

```bash
swift run papertool preview /tmp/tango-preview ide agent-chat --appearance both
./scripts/dev.sh --watch --scene agent-chat   # incremental rebuild + deep-link relaunch (Node.js 18+)
./scripts/dev.sh --hot --scene agent-chat     # opt-in InjectionNext in-place hot reload
```

#### Headless CLI (`papertool`)

`papertool` drives the same engine and renderer without opening a window:

```bash
swift run papertool viewer card out.png --tap 200,400
swift run papertool record player out.mov --seconds 4
swift run papertool preview /tmp/tango-preview ide agent-chat --appearance both
swift run papertool arrange flow --tidy
swift run papertool assistant empty "a login screen with a shaking error" --out login.tango
swift run papertool reference
```

Pass any `.tango` path, `empty`, or gallery ID (`chat`, `recipe`, `player`, `holo`, `forecast`, `card`, `kit`, `flow`, `header`, `pinch`, `video`, `photos`, `product`). [`AGENTS.md`](AGENTS.md) lists every command.

</details>

## Architecture

One Swift package, `TangoKit`, wrapped by two thin app targets (arrows point from dependencies to dependents; the diagram shows the main dependency edges only, with `papertool` and test-only `PaperFixtures` omitted):

```mermaid
flowchart LR
  PaperModel --> PaperEngine --> PaperRender --> PaperHost
  PaperHost --> PaperEditor --> Tango["Tango (macOS)"]
  PaperHost --> PaperPlayer --> TangoPlayer["TangoPlayer (iOS)"]
  PaperEngine --> PaperGallery --> PaperEditor
  PaperGallery --> PaperPlayer
  PaperModel --> PaperLink --> PaperEditor
  PaperLink --> PaperPlayer
```

`PaperModel` defines documents and values · `PaperEngine` evaluates the patch graph · `PaperGallery` bundles the examples and iOS shelf · `PaperRender` draws layers with Core Animation and Metal · `PaperHost` provides shared runtime services for Mac and iPhone · `PaperLink` syncs documents over the local wire · `PaperPlayer` runs on iOS · `PaperEditor` is the macOS app. See [`AGENTS.md`](AGENTS.md) for the full layout.

## Documentation

| Guide | Covers |
|---|---|
| [`tango-product-spec.md`](tango-product-spec.md) | Product vision and specification |
| [`docs/spec-status.md`](docs/spec-status.md) | What is built against the spec, and what is not |
| [`AGENTS.md`](AGENTS.md) | Architecture, conventions, and rules every change follows |
| [`docs/`](docs) | Deep dives on the engine, screens &amp; flows, rendering, iOS shelf &amp; player, editor &amp; assistant, tools, and extensions |
| [`docs/fast-dev-loop.md`](docs/fast-dev-loop.md) | `papertool preview`, `--watch`, and opt-in `InjectionNext` hot reload |
| [`Extensions/README.md`](Extensions/README.md) | Authoring and packaging a `.tangoextension` |
| [`docs/authoring-examples.md`](docs/authoring-examples.md) | Creating or updating a gallery example |
| [`RELEASING.md`](RELEASING.md) | Cutting a signed, notarized release |

## Contributing & License

Issues and pull requests are welcome. Read [`CONTRIBUTING.md`](CONTRIBUTING.md) for setup and PR guidelines, and [`AGENTS.md`](AGENTS.md) for the technical guide for people and coding agents alike.

[MIT](LICENSE) © 2026 Adam Presson · Patch auto-layout powered by [elkjs](https://github.com/kieler/elkjs) (EPL-2.0, bundled in `Sources/PaperEditor/Elk/` with [its license](Sources/PaperEditor/Elk/LICENSE-elkjs.md)).
