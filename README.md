# tango

<p align="center">
  <a href="https://github.com/heyadam/tango/releases/download/v0.2/Tango-0.2.dmg"><img alt="Download Tango 0.2 for Mac" src="https://img.shields.io/badge/Download-Tango%200.2%20for%20Mac-0A84FF?style=for-the-badge&logo=apple&logoColor=white" height="44"></a>
</p>
<p align="center">
  Free · macOS 27 · signed, notarized and updates itself · <a href="#get-started">How to install</a> · <a href="https://github.com/heyadam/tango/releases/latest">Release notes</a>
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

No coding needed: you only have to download the app. (Building from source is further down, for developers.)

1. **Check your Mac.** tango needs **macOS 27**. To see yours, choose Apple menu > About This Mac.
2. **Download.** Click **[Download Tango 0.2](https://github.com/heyadam/tango/releases/download/v0.2/Tango-0.2.dmg)**. A file called `Tango-0.2.dmg` lands in your Downloads folder.
3. **Install.** Double-click `Tango-0.2.dmg`, then drag the Tango icon onto the Applications folder in the window that opens. You can then eject the disk image (the eject button beside it in Finder) and delete the `.dmg`.
4. **Open it.** Open Tango from Applications, Launchpad or Spotlight (⌘-Space, type "Tango"). If macOS asks whether you're sure you want to open an app downloaded from the internet, click **Open**: tango is signed and notarized by Apple.
5. **Try an example.** Choose File > New from Gallery… and pick one, such as the music player or the holographic card. The Viewer plays it straight away: click and drag in it as you would tap and swipe on a phone.
6. **Turn on the assistant (optional).** To ask for screens and changes in words, open Tango > Settings… > AI and sign in with your Claude, ChatGPT or Google account, or paste an API key. Signing in with a Claude account also needs [Node.js](https://nodejs.org) 18 or later installed; an API key does not.

Updates arrive by themselves (or choose Tango > Check for Updates…). Every past version is on the [Releases page](https://github.com/heyadam/tango/releases).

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

On your own iPhone: create `Player/Signing.local.xcconfig` with your team and a bundle id you own (`Player/Signing.xcconfig` shows the two lines), and run the `TangoPlayer` scheme from Xcode. Then turn on Play on iPhone in the Mac app's toolbar and scan the code it shows.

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
