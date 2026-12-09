# tango

A native macOS design tool for rapidly exploring UI ideas, designing alongside agents, and mirroring live to your iPhone. Every view is a patch in a graph, next to the patches that give it behavior (gestures, springs, state, network requests, WebSockets, shaders, 3D scenes, video), and a live Viewer plays the prototype as you build it.

You lay out a screen, then cable a tap to a state, the state to a spring, and the spring to a card's size, position and corners. Change the motion and try it again at once: the behavior is something you edit, not something you describe to an engineer.

[Install](#install) · [Gallery](#gallery) · [Design alongside agents](#design-alongside-agents) · [Build from source](#build-from-source) · [Documentation](#documentation)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/ide-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/ide-light.png">
    <img alt="tango IDE showing Weather in 3D with the Views outline, patch graph, Shader Inspector, live iPhone 18 Pro Viewer and Weather Studio design tools" src="docs/assets/ide-light.png" width="880">
  </picture>
  <br>
  <sub>Weather in 3D in IDE mode: Views outline, patch graph, Shader Inspector, live Viewer and Weather Studio design tools</sub>
</p>

## What's in it

- **Views are patches.** The outline, the canvas, the Inspector and the graph all show the same views; behavior is cables with live data streaks. Tidy Patches (`elkjs`) lays out a level or selection and keeps comments around their patches.
- **Design alongside agents.** Switch any window between the patch-first IDE (with a sidebar assistant and Cmd-K Quick Prompt) and chat-first Agents mode: pick views straight from the Viewer, answer questions mid-turn, summon scoped Canvas or Patches panes from edit cards, and compare variations side by side with mirrored touches. Answered by Claude, OpenAI, Gemini, OpenRouter or a local model.
- **Mirror to your iPhone.** The prototype in the front window plays on a paired iPhone and follows every edit.
- **Live 3D Viewer.** Docked or floating, framed in a Metal 3D iPhone 18 Pro (Natural Titanium in Light mode, Black Titanium in Dark mode); right-drag or Control-drag peeks in 3D and springs back on release, and toggling the Viewer's 3D button enters persistent 360-degree orbit. Turning the phone drives the Device Motion patch on the Mac, and when a paired iPhone plays a prototype that uses Device Motion, the Mac's frame mirrors its tilt.
- **Design tools.** Panels of sliders, switches, XY pads, springs, curves and graphs beside or below the Viewer, each control a real patch.
- **Screens and flows.** Several screens on a Canvas board, with push, modal, fade, morph and swipe-back transitions between them.
- **An iOS shelf.** iOS 26 controls, bars, rows and presentations, measured against real SwiftUI, with Liquid Glass as a Metal shader.
- **Rich media and real data.** Metal shader views, 3D scenes (USDZ models, HDRIs, PBR texture maps, with ray tracing where the GPU has it), video views, HTTP requests, WebSockets, JavaScript patches, on-device and cloud AI patches, Lucide and Material icons, Google Fonts, Unsplash photos and Poly Haven assets. Drop images, movies and audio straight into the patch graph, or paste them into the graph in IDE mode (pasting an image in Agents mode attaches it to chat).
- **An MCP server.** Claude Code, Codex or any MCP client can build, play and compare prototypes in the running app, and sketch a screen from your code and carry tuned layout and motion back.
- **Extensions.** Your own patches, views, shaders and components in sandboxed JavaScript, Metal and JSON (`.tangoextension`), with declared network hosts and Keychain-bound secrets. Double-click a `.tangoextension` in Finder to review and install it.

## Gallery

Open any of the 12 bundled `.tango` examples from the Welcome window or File > New from Gallery…, or pass its ID to `papertool`.

<details open>
<summary>Interactive demos (click to hide)</summary>

<table align="center">
  <tr>
    <td align="center">
      <img alt="Weather in 3D switching between San Francisco sun, storm, Reykjavik snow with aurora and a five-day forecast sheet" src="docs/assets/demo-weather-3d.gif" width="210"><br>
      <sub><b>Weather in 3D</b> (<code>forecast</code>)</sub>
    </td>
    <td align="center">
      <img alt="Holographic Card tilting on drag with rainbow foil glare and settling back with a spring" src="docs/assets/demo-holo-card.gif" width="220"><br>
      <sub><b>Holographic Card</b> (<code>holo</code>)</sub>
    </td>
    <td align="center">
      <img alt="Now Playing toggling play and pause on a spring over a live mesh light shader" src="docs/assets/demo-now-playing.gif" width="220"><br>
      <sub><b>Now Playing</b> (<code>player</code>)</sub>
    </td>
  </tr>
</table>

</details>

### Showcase

| Example | ID | Summary |
|---|---|---|
| On-Device Chat | `chat` | Streaming Apple on-device model chat with persistent history and a glowing composer |
| Recipe from What You Have | `recipe` | On-device model streaming structured recipe cards from typed ingredients or chips |
| Now Playing | `player` | Mesh shader of light, shimmering cover and glass controls driven by one spring |
| Holographic Card | `holo` | Drag-tilted foil rainbow and glare shader that settles back with a spring |
| Weather in 3D | `forecast` | Live 3D clouds behind glass cards for sun, storm and snow, with sky orbit and a five-day sheet |

<details>
<summary>Patterns (7 focused examples)</summary>

| Example | ID | Summary |
|---|---|---|
| Card That Opens | `card` | One spring driving card position, size, corners and background dimming together |
| Settings from the Shelf | `kit` | iOS settings screen built from shelf bars, grouped rows, a switch and an alert |
| Screens and Flows | `flow` | Four screens wired with push, morph and modal transitions |
| Sticky Header | `header` | Scroll-driven header that shrinks to a navigation bar |
| Pinch to Zoom | `pinch` | Multi-touch drag, pinch zoom and rotation that spring back on release |
| Video Scrubbing | `video` | Video playback that scrubs continuously along a bar |
| Product in 3D | `product` | 3D statue with drag orbit, finish picker and studio lighting design tool |

</details>

## Install

Download `Tango-<version>.dmg` from the [latest release](https://github.com/heyadam/tango/releases/latest) (every version is on the [Releases page](https://github.com/heyadam/tango/releases)), open it and drag Tango into Applications. It is signed and notarized, and updates itself (Tango > Check for Updates…).

Requires macOS 27. API keys run natively; to use a local OpenAI-compatible server (such as Ollama, oMLX or LM Studio), start the server, choose its preset or enter its address under Settings > AI > Local Models, and click Connect. Claude account sign-in needs Node.js 18.14 or later, and Codex or Antigravity account sign-ins use their locally installed CLIs.

## Design alongside agents

Work directly with the built-in assistant in IDE or Agents mode, or connect an external coding agent over MCP.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/agents-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/agents-light.png">
    <img alt="tango Agents mode showing chat, a summoned patch graph, the live iPhone 18 Pro Viewer and spring design tools" src="docs/assets/agents-light.png" width="880">
  </picture>
  <br>
  <sub>Agents mode: chat-first workflow with a summoned patch graph, live Viewer and spring design tools</sub>
</p>

tango runs an MCP server on `127.0.0.1:47821` while it is open (Settings > Agents has the switch and the exact commands).

```bash
claude mcp add --transport http tango http://127.0.0.1:47821/mcp
```

```bash
codex mcp add tango --url http://127.0.0.1:47821/mcp
```

For sketching a SwiftUI or React Native screen from your code and carrying tuned spacing, colors and springs back as a diff, load the Claude Code plugin in [`Integrations/claude-code`](Integrations/claude-code):

```bash
claude --plugin-dir /path/to/tango/Integrations/claude-code
```

Use `/tango:sketch ProfileScreen.swift` to build the screen in tango, adjust how it looks and moves, then run `/tango:apply` to write the changes back without committing.

## Build from source

Requires Xcode 27 (Swift 6.4) on macOS 27 with its Metal Toolchain, and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
```

If `xcrun metal --version` fails, add the Metal Toolchain:

```bash
xcodebuild -downloadComponent MetalToolchain
```

Then build and launch the Debug app:

```bash
./build-debug.sh --run
```

Or by hand:

```bash
xcodegen generate
xcodebuild -project Tango.xcodeproj -scheme Tango -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/Tango.app
```

Run the tests (Swift Testing) with:

```bash
swift test
```

### Fast UI iteration

When editing Editor or Assistant views, avoid a full rebuild on every tweak (see [`docs/fast-dev-loop.md`](docs/fast-dev-loop.md)):

```bash
swift run papertool preview /tmp/tango-preview ide agent-chat --appearance both
./scripts/dev.sh --watch --scene agent-chat   # incremental rebuild + deep-link relaunch (needs Node.js 18+)
./scripts/dev.sh --hot --scene agent-chat     # opt-in InjectionNext in-place hot reload
```

### The iPhone player

In the simulator (an iPhone 18 Pro with iOS 27.2; older iOS 27.0 simulators abort at launch):

```bash
xcodebuild -project Tango.xcodeproj -scheme TangoPlayer -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2' -derivedDataPath build build
```

On your own iPhone: create `Player/Signing.local.xcconfig` with your team and a bundle id you own (`Player/Signing.xcconfig` shows the two lines), and run the `TangoPlayer` scheme from Xcode. Then turn on Play on iPhone in the Mac app's toolbar and scan the code it shows.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/viewer-3d-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/viewer-3d-light.png">
    <img alt="Holographic Card shown inside the tilted 3D Metal iPhone 18 Pro frame" src="docs/assets/viewer-3d-light.png" width="280">
  </picture>
  <br>
  <sub>Holographic Card (<code>holo</code>) in the tilted 3D Metal iPhone 18 Pro frame</sub>
</p>

### `papertool`

`papertool` drives the same code without a window: render a prototype or editor scene, record it, lay out patches, run the assistant, or manage extensions.

```bash
swift run papertool viewer card out.png --tap 200,400
swift run papertool record player out.mov --seconds 4
swift run papertool preview /tmp/tango-preview ide agent-chat --appearance both
swift run papertool arrange flow --tidy
swift run papertool assistant empty "a login screen with a shaking error" --out login.tango
swift run papertool reference
```

A document is a `.tango` path, `empty` or a gallery id (`chat`, `recipe`, `player`, `holo`, `forecast`, `card`, `kit`, `flow`, `header`, `pinch`, `video`, `product`). [`AGENTS.md`](AGENTS.md) lists every command.

## Project layout

One Swift package, `TangoKit`, wrapped by two thin app targets (each arrow points to a target that builds on it; the diagram shows the main dependency edges only, with `papertool` and test-only `PaperFixtures` omitted):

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

`PaperModel` defines documents and values, `PaperEngine` runs them, `PaperGallery` bundles the examples and iOS shelf, `PaperRender` draws layers with Core Animation and Metal, `PaperHost` handles runtime services for both Mac and iPhone, `PaperLink` syncs documents over the local wire, `PaperPlayer` runs on iOS, and `PaperEditor` is the macOS app. [`AGENTS.md`](AGENTS.md) has the whole layout.

## Documentation

- [`tango-product-spec.md`](tango-product-spec.md): what the product is for
- [`docs/spec-status.md`](docs/spec-status.md): what is built against the spec, and what is not
- [`AGENTS.md`](AGENTS.md): the layout, the conventions and the rules every change follows
- [`docs/`](docs): how each part works (engine and patches, screens and flows, rendering, the iOS shelf and player, the editor and assistant, design tools, extensions, fast dev loop)
- [`docs/fast-dev-loop.md`](docs/fast-dev-loop.md): `papertool preview`, `--watch`, and opt-in `InjectionNext` hot reload
- [`Extensions/README.md`](Extensions/README.md): writing an extension
- [`docs/authoring-examples.md`](docs/authoring-examples.md): making or changing a gallery example
- [`RELEASING.md`](RELEASING.md): cutting a signed release

## Contributing

Issues and pull requests are welcome. [`CONTRIBUTING.md`](CONTRIBUTING.md) covers proposing a change, setting up, and opening a pull request. [`AGENTS.md`](AGENTS.md) is the technical guide for people and coding agents alike.

## License

[MIT](LICENSE) © 2026 Adam Presson

Patches are laid out with [elkjs](https://github.com/kieler/elkjs) (EPL-2.0), bundled in `Sources/PaperEditor/Elk/` with [its license](Sources/PaperEditor/Elk/LICENSE-elkjs.md).
