# tango

<p align="center">
  <a href="https://github.com/heyadam/tango/releases/download/v0.2/Tango-0.2.dmg"><img alt="Download Tango 0.2 for Mac" src="https://img.shields.io/badge/Download-Tango%200.2%20for%20Mac-0A84FF?style=for-the-badge&logo=apple&logoColor=white" height="44"></a>
</p>
<p align="center">
  Free · macOS 27 · signed, notarized and updates itself · <a href="#get-started">Get started</a> · <a href="https://github.com/heyadam/tango/releases/latest">Release notes</a>
</p>

A native macOS app for designing interactive interfaces. Every view is a patch in a graph, next to the patches that give it behavior (gestures, springs, state, network requests, shaders, video), and a live Viewer plays the prototype as you build it.

You lay out a screen, then cable a tap to a state, the state to a spring, and the spring to a card's size, position and corners. Change the motion and try it again at once: the behavior is something you edit, not something you describe to an engineer.

## What's in it

- **Views are patches.** The outline, the canvas, the Inspector and the graph all show the same views; behavior is cables between them.
- **Screens and flows.** Several screens on a canvas, with push, modal, fade, morph and swipe-back transitions between them.
- **An iOS shelf.** iOS 26 controls, bars, rows and presentations, measured against real SwiftUI, with Liquid Glass as a shader.
- **Rich media.** Metal shader views, 3D scenes (with ray tracing where the GPU has it), video, icons, Google Fonts, Unsplash photos and Poly Haven assets.
- **An assistant.** Ask for a screen or a change in words, in the IDE's sidebar or the chat-first Agents mode; it can ask you a question mid-answer and build variations side by side to choose from. Answered by Claude, OpenAI, Gemini, OpenRouter or a local model.
- **An MCP server.** Claude Code, Codex or any MCP client can build, play and test prototypes in the running app, and sketch a screen from your code and carry the changes back.
- **Design tools.** Panels of sliders, switches, springs and curves beside the Viewer, each control a patch.
- **An iPhone player.** The prototype in the front window plays on a paired iPhone and follows every edit.
- **Extensions.** Your own patches, views and components in sandboxed JavaScript, Metal and JSON.

The gallery (File > New from Gallery…) opens a dozen worked examples: a music player, a holographic card, weather in 3D, a card that opens, a settings screen from the shelf, pinch to zoom and more.

## Get started

Two steps: the Mac app, then the player on your iPhone so your prototypes run on a real phone. The Mac app works on its own if you skip step 2.

### 1. Download the Mac app

1. **[Download Tango-0.2.dmg](https://github.com/heyadam/tango/releases/download/v0.2/Tango-0.2.dmg)**. It needs macOS 27.
2. Open the DMG and drag **Tango** into **Applications**, then open it. It is signed and notarized, and updates itself.
3. Choose **File > New from Gallery…** and open an example. It plays in the Viewer: click and drag as you would tap and swipe.

To use the assistant, open **Tango > Settings… > AI** and sign in or paste an API key (signing in with a Claude account also needs [Node.js](https://nodejs.org) 18+).

### 2. Run the player on your iPhone and pair it

The player isn't on the App Store yet, so you build it onto your phone with Xcode once. You need **Xcode 27**, an **iPhone with iOS 27**, its cable, and an Apple ID (a free one works).

**Get the code and the one tool it needs:**

```bash
git clone https://github.com/heyadam/tango.git
```

```bash
cd tango && brew install xcodegen
```

If `xcrun metal --version` fails, also add Xcode's Metal Toolchain (the player's shaders are compiled when it builds):

```bash
xcodebuild -downloadComponent MetalToolchain
```

**Open it in Xcode:**

```bash
xcodegen generate && open Tango.xcodeproj
```

**Tell Xcode who signs the app.** In Xcode, add your Apple ID under **Xcode > Settings… > Apple Accounts**. Then click **Tango** at the top of the file list, select the **TangoPlayer** target, open **Signing & Capabilities**, set **Team** to your Apple ID, and change **Bundle Identifier** to one of your own, such as `com.yourname.tango.player`.

**Build it onto the phone:**

1. Plug in your iPhone and tap **Trust** on it. If it asks, turn on **Settings > Privacy & Security > Developer Mode** and let it restart.
2. In Xcode's toolbar choose the **TangoPlayer** scheme and your iPhone, then press **Run** (⌘R).
3. With a free Apple ID, the first launch says "Untrusted Developer": on the phone, open **Settings > General > VPN & Device Management**, tap your Apple ID and **Trust**. (A free account's build stops opening after 7 days; press Run again.)

Running `xcodegen generate` again resets the team. To keep it, put it in `Player/Signing.local.xcconfig` instead, as [`Player/Signing.xcconfig`](Player/Signing.xcconfig) shows.

**Pair the two** (Mac and iPhone on the same Wi-Fi):

1. In tango on the Mac, click the **iPhone button** in the toolbar and turn on **Play on iPhone**. A QR code appears. If macOS asks, allow tango on the local network.
2. On the iPhone, open **tango**, tap **Pair with a Mac** and scan the code. Allow the camera and the local network when asked.

The prototype in the Mac's front window now plays on the phone and follows every edit. Pairing is remembered, so next time just open both apps.

## Connect a coding agent

tango runs an MCP server on `127.0.0.1:47821` while it is open (Settings > Agents has the switch and the exact commands).

```bash
claude mcp add --transport http tango http://127.0.0.1:47821/mcp
```

```bash
codex mcp add tango --url http://127.0.0.1:47821/mcp
```

For sketching a SwiftUI or React Native screen from your code and applying what you changed back to it, see the Claude Code plugin in [`Integrations/claude-code`](Integrations/claude-code).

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

### The iPhone player

In the simulator (an iPhone 18 Pro with iOS 27.2; older iOS 27.0 simulators abort at launch):

```bash
xcodebuild -project Tango.xcodeproj -scheme TangoPlayer -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2' -derivedDataPath build build
```

On your own iPhone, see [Run the player on your iPhone and pair it](#2-run-the-player-on-your-iphone-and-pair-it).

### papertool

`papertool` drives the same code without a window: render a prototype, record it, run the assistant, manage extensions.

```bash
swift run papertool viewer card out.png --tap 200,400
swift run papertool record player out.mov --seconds 4
swift run papertool assistant empty "a login screen with a shaking error" --out login.tango
swift run papertool reference
```

A document is a `.tango` path, `empty` or a gallery id (`chat`, `recipe`, `player`, `holo`, `forecast`, `card`, `kit`, `flow`, `header`, `pinch`, `video`, `product`). [`AGENTS.md`](AGENTS.md) lists every command.

## Project layout

One Swift package, `TangoKit`, with a one-way chain of modules, wrapped by two thin app targets:

```
PaperModel  <-  PaperEngine  <-  PaperRender  <-  PaperHost  <-  PaperEditor  <-  App      (macOS)
                                                             <-  PaperPlayer  <-  Player   (iOS)
```

`PaperModel` is documents and values, `PaperEngine` runs them, `PaperRender` draws them with Core Animation and Metal, and `PaperEditor` is the app. [`AGENTS.md`](AGENTS.md) has the whole layout.

## Documentation

- [`tango-product-spec.md`](tango-product-spec.md): what the product is for
- [`docs/spec-status.md`](docs/spec-status.md): what is built against the spec, and what is not
- [`AGENTS.md`](AGENTS.md): the layout, the conventions and the rules every change follows
- [`docs/`](docs): how each part works (engine and patches, screens and flows, rendering, the iOS shelf and player, the editor and assistant, design tools, extensions)
- [`Extensions/README.md`](Extensions/README.md): writing an extension
- [`docs/authoring-examples.md`](docs/authoring-examples.md): making or changing a gallery example
- [`RELEASING.md`](RELEASING.md): cutting a signed release

## Contributing

Issues and pull requests are welcome. Before opening a PR, read [`AGENTS.md`](AGENTS.md) (it is the guide for people and coding agents alike), add tests that drive `Runtime` or `DocumentStore` for what you change, and make sure `swift test` passes. CI runs the tests and the iPhone player build on pull requests that touch what they cover.

## License

[MIT](LICENSE) © 2026 Adam Presson
