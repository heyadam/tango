# Sharing a prototype on the web

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

File > Share… (spec 7.9, and 9 step 8: "share a runnable prototype … with enough context to explain the design decision") writes the prototype as **one `.html` file** that runs it live in any browser: the engine compiled to WebAssembly, a WebGL 2 renderer, and everything the prototype uses, inline. Opened from a mail, a chat, a disk or any static host, it makes no requests of its own. Its Open in Tango button saves the `.tangoz` (the single-file prototype, `PackageArchive.swift`) for Tango on a Mac or Tango Player on an iPhone.

This is step 1. Step 2, a hosted form that serves the bundle, the engine and the `.tangoz` beside a small page (and so can hand an iPhone a `tango://open?url=` link), is not built; the page is ready for it (below).

## Contents

- [The pieces](#the-pieces)
- [The two formats](#the-two-formats)
- [What the bundle carries](#what-the-bundle-carries)
- [The page](#the-page)
- [The share sheet and papertool](#the-share-sheet-and-papertool)
- [Building the web runtime](#building-the-web-runtime)
- [Verifying](#verifying)
- [What the web player cannot do](#what-the-web-player-cannot-do)

## The pieces

| where | what |
|---|---|
| `Sources/PaperEngine/FrameEncoder.swift`, `FrameDecoder.swift` | a resolved view tree as bytes each tick, for the page's renderer ([Web/FRAME_FORMAT.md](../Web/FRAME_FORMAT.md)) |
| `Sources/PaperEngine/ShaderTranslator*.swift` | a shader view's Metal source as GLSL ES 3.00, or a `Problem` with its line ([Web/SHADERS.md](../Web/SHADERS.md)) |
| `Sources/PaperEngine/SymbolSubstitution.swift` | the Lucide icon (ISC) that stands in for each SF Symbol, which Apple's licence keeps off the web; `LucideIcons.pathData` / `MaterialSymbols.pathData(svg:)` give icons as SVG path data (`GlyphPaths`) |
| `Sources/PaperModel/Portable.swift`, `JSON.swift` | what the model needs from Foundation, written so PaperModel and PaperEngine build against FoundationEssentials for WebAssembly |
| `Sources/PaperModel/PackageArchive.swift` | the `.tangoz`: a stored zip of the package, read defensively |
| `Web/Package.swift`, `Web/Sources/PaperWeb` | the engine's WebAssembly entry points (`scripts/build-web.sh` → `Web/dist/engine.wasm`) |
| `Web/player/` | the page side: renderer, host, `boot` ([Web/player/README.md](../Web/player/README.md)) → `Web/player/dist/player.js`, which defines the global `Tango` |
| `Web/page/qr.js` | the page's QR encoder (byte mode, level M, versions 1–10), tested by `Web/page/qr.test.mjs` |
| `Sources/PaperEditor/ShareBundle.swift` | the bundle, from a document as the Viewer plays it |
| `Sources/PaperEditor/ShareMedia.swift` | assets made fit for browsers |
| `Sources/PaperEditor/SharePage.swift` | `SharePage.html`: the page; `WebRuntime`: the three built files; `Gzip` |
| `Sources/PaperEditor/HTMLText.swift` | escaping for the page (shared with the preview catalog's index) |
| `Sources/PaperEditor/ShareSheetView.swift` | File > Share…'s sheet (`ShareModel`) |
| `Sources/PaperEditor/WebPlayer/` | where `scripts/build-web.sh` copies `player.js`, `engine.wasm` and `qr.js`; a resource of PaperEditor (`Package.swift`), not in git |
| `Web/tools/check-share.mjs` | opens shared pages in headless Chrome and checks them |

## The two formats

- **The page and its bundle**, [Web/BUNDLE.md](../Web/BUNDLE.md): one `.html` with three inline blocks, `#tango-bundle` (JSON), `#tango-engine` (the engine, gzipped, base64) and the player script, which ends `Tango.boot(document.getElementById("tango"))`. That file is the contract between `ShareBundle`/`SharePage` and `Web/player/src/boot.ts`; change it there first.
- **The `.tangoz`**, the prototype as one file, which the bundle carries as `prototype` (base64) unless the person leaves it out. It is the whole document, not only what the Viewer shows while a component is being edited.

3D scenes are baked into the bundle's `scenes` section ([Web/SCENES.md](../Web/SCENES.md)) by `SceneBake.bundleJSON` (`Sources/PaperRender/SceneBake.swift`), through `ShareBundle.sceneBaker`: a closure given the bundle's document and its assets that returns the section and notes (merged into `unsupported`). It is called only when the document has a scene view; `make(…, sceneBaker:)` puts another in its place (tests do). With an empty section, a document with scenes gets the note "3D scenes are not shown in the web preview." The page hands the section to `sceneProvider` (`Web/player/src/scene/`) in `boot.ts`.

## What the bundle carries

`ShareBundle.make(package:runtimeDocument:registry:options:sceneBaker:progress:)`:

- **document** is what the Viewer runs (`DocumentStore.runtimeDocument`, settled as `ViewerSnapshot` settles it: normalized, published ports settled). The page starts it on its own first screen; there is no start screen in the bundle.
- **poster**: the first frame at twice the screen's size (`ViewerSnapshot.bitmap`), a PNG unless that is over 300 KB, then a JPEG (a shader's gradient made the Now Playing PNG 1.5 MB). The data URL says which.
- **assets**: every asset except those only 3D scenes read (the `scenes` section carries what the page needs of them): Poly Haven's files (`web.polyhaven.…`, but not its listings, `web.polyhaven.list.*.json`, which the Poly Haven patches choose from), models and environments by their type (`usdz`, `obj`, `glb`, `hdr`, `exr`…) and pictures a scene names that no Image or Video view names. Everything else goes, since a cable can name any asset while the prototype runs. `ShareMedia` converts them, keeping each name:
  - pictures: PNG, JPEG, GIF, WebP, AVIF and SVG as they are; HEIC, TIFF, BMP and the like become PNG (with transparency) or JPEG (without);
  - videos: always made again as H.264 (High, no reordered frames, a key frame every half second, at most 1920 on the long side, about 0.1 bit a pixel a frame) and AAC in an `.mp4`, through `AVAssetReader`/`AVAssetWriter` (an export session cannot set key frames); the engine scrubs by seeking, which wants key frames close together;
  - sounds: MP3, AAC/M4A, WAV, FLAC and Ogg as they are; CAF and AIFF become AAC in M4A;
  - fonts (`web.font.….ttf`) and anything else as they are, with a MIME type from the extension or, failing that, the first bytes.
  Conversions are kept for the session by the bytes they came from, so the sheet does not transcode again as the title is typed.
- **shaders**: each distinct source in the tree and in components, with the code that last arrived by cable (`ShaderUse.arriving`) and shader code kept as a patch's literal text, translated or with its problem (`"Line 12: …"`). `shaderProblems` names each view that uses a failing source, for the sheet.
- **symbols**: every name of an icon anywhere in the document's JSON (split at anything a name cannot hold, so a list in one string counts; an SF name only when it has a Lucide stand-in, others only when known), since a cable can bring a name to a view in ways no walk follows; and every symbol value the document can be seen to show, keyed as the document writes it (`heart.fill`, `lucide:house`, `material-rounded:favorite.fill`): stored on views, named by an Icon patch's literal inputs, or written as literal text that names a known icon (also each piece of a comma-separated list, as Split Text takes it apart, and inside arrays and component instances' inputs). An SF Symbol becomes its Lucide stand-in with `solid` for a `.fill`; Lucide comes from the catalog at the regular weight (line width 2: the page scales it by weight); Material from the SVG the document keeps for it (`web.<set>.<name>.<variant>.svg`), at the weight it is shown at or any it has. One with neither is left out, the page draws its placeholder, and a note counts them.
- **catalogs** (`ShareBundle.catalogRule`), measured: Lucide is 640 KB, Material Symbols' names 300 KB, Google Fonts' 90 KB, so they are trimmed where that is provably safe:
  - Lucide whole unless every symbol is fixed: no Icon patch, and every cable into a view's Symbol carries only literals, through patches that choose among their texts (If, Option Picker, Value, Sample and Hold, the loop patches, Split Text at commas or lines) or from a component's input that no cable reaches on any instance (`DocumentWalk.cablesChooseSymbols`). Then only the icons used.
  - Material Symbols' names whole when there is an Icon patch (its Known output looks names up), else only the names used.
  - Google Fonts whole when there is a Font patch (it looks families up), else only the families used.
- **unsupported**: notes the page shows once, quietly, derived from the document: AI patches, the camera and the microphone, motion and location (the browser's), haptics, network requests and WebSockets (cross-origin rules), Unsplash (its key stays on the Mac), system sounds, extensions (carried in the `.tangoz`, not run), shaders that cannot run (how many and the first problem), SF Symbols drawn as Lucide icons, symbols with no web equivalent, and 3D scenes when nothing was baked.

## The page

`SharePage.html(_:runtime:)`. Around the player: the title, the note (escaped, its lines kept), an Open in Tango button and the line "Open it in Tango on a Mac, or in Tango Player on an iPhone", light or dark with `prefers-color-scheme`, system fonts only. On a narrow screen the player takes the whole height and the rest follows below.

- **Open in Tango** decodes the bundle's `prototype` only when pressed and saves it as `<Title>.tangoz` through a Blob.
- **On a computer, served over http(s)**, the page shows a QR code of its own address (`TangoQR.svg(location.href)`), so a phone can open the same page. Not from `file://`, where a phone could not follow it, and not on touch devices.
- **On an iPhone** the player opens `tango://open?url=<the .tangoz's https address>`. A one-file page has no such address (the prototype is inside it), so the button saves the file, which the Files app hands to Tango Player. A hosted page names the file in `<meta name="tango-prototype" content="…">`; with it, an iPhone gets an Open in Tango Player link instead. Step 2 only has to write that tag.
- **Safety**: every text is escaped (`HTMLText.escaped`); the bundle's JSON has `<`, `>`, `&`, U+2028 and U+2029 written as `\u` escapes (`HTMLText.scriptSafeJSON`), so no title, note or text in the document can end its block; inlined scripts have `</script` and `<!--` broken with a backslash (`HTMLText.scriptSafeJavaScript`).
- **The engine** is gzipped (zlib, level 9, a real gzip stream: header, deflate, CRC-32, size) and base64'd once per engine for the session (`WebRuntime.engineBlock`); the page inflates it with `DecompressionStream('gzip')`.

Sizes (December 2026, the engine built by `scripts/build-web.sh` with `wasm-opt -Oz` at 9.0 MB, 4.4 MB as the page carries it): `flow` 5.1 MB; `player` 5.2 MB; `kit` 5.6 MB; `video` 5.7 MB; `forecast` 7.4 MB and `product` 10.6 MB with their baked scenes (`product`'s `.tangoz` also carries a 2 MB statue). Most of a page is the engine; a long video is better served as a folder, which is step 2.

## The share sheet and papertool

- **File > Share…** (Option-Command-S) and the Share button beside Play on iPhone set `store.showsShareSheet`; `EditorView` presents `ShareSheetView`. `ShareModel` makes the page with `ShareBundle.make` on the main actor (the poster needs it; conversions run concurrently, `@concurrent`) and puts the page's bytes together off it, writes it to a temporary folder as `<Title>.html`, and makes it again 0.45 s after the title or note stops changing (at once for the toggle). The preview is a `WKWebView` loading that file with `loadFileURL`, as a recipient opens it; the poster stands in until the player has drawn. The sheet lists the notes and the shader problems (a problem names its view and line; clicking it shows the view in the graph and on the Canvas through `revealInGraph` and `showOnCanvas`), the page's size, Include the prototype file, Save… (`NSSavePanel`), Share (`ShareLink` of the file: AirDrop, Messages, Mail) and Cancel. Without the web runtime built in, it says to run `scripts/build-web.sh`.
- **`papertool share <doc> <out.html> [--title "…"] [--note "…"] [--no-prototype]`** writes the same page and prints its parts' sizes and the notes.
- **`papertool preview <dir> share`** pictures the sheet (scene `share`, the `.share` dev surface), with the page made first. The web view draws out of process, so the picture shows the poster in its place.

## Building the web runtime

```bash
scripts/web-toolchain.sh            # once: the swift.org toolchain (swiftly) and its WebAssembly SDK, pinned
scripts/build-web.sh                # the engine (wasm-opt -Oz), the player (npm ci + build), copied into Sources/PaperEditor/WebPlayer/
scripts/build-web.sh --player-only  # only the player and qr.js, with the engine already in Web/dist
```

Then build the app as usual: Xcode copies PaperEditor's resource bundle, `WebPlayer/` with it, into `Tango.app` as it copies `Assistant/` and `Elk/`. `scripts/release.sh` runs `scripts/build-web.sh` first and stops if the archived app has no `WebPlayer/engine.wasm`; `release.yml` sets up Node and the toolchain for it. CI's Web player job (`ci.yml`, when `Web/`, PaperModel, PaperEngine, `Package.swift` or the two scripts change) builds both without wasm-opt, runs `npm test`, the QR test and `Web/tools/smoke.mjs`.

## Verifying

```bash
swift test --filter ShareBundleTests        # bundle per gallery example, escaping, gzip, video, catalogs, QR read by Vision
node --test Web/page/qr.test.mjs            # the QR encoder against Core Image's codes, and read back
swift run papertool share player /tmp/player.html
PLAYWRIGHT=<folder with node_modules/playwright-core> node Web/tools/check-share.mjs /tmp/player.html [--shots /tmp/shots]
```

`check-share.mjs` opens each page from `file://` in headless Chrome (SwiftShader for WebGL 2) and fails on a console error, a page error, a request, a page that does not draw its first frame within a minute, or a canvas of next to one colour; it checks Open in Tango saves a zip named `.tangoz`, and that served over http the page shows its QR code.

## What the web player cannot do

What the notes above say, and: AI patches answer that they are unavailable; the camera, the microphone and haptics are not there; extensions do not run; a shader the translator refuses draws its view without the effect; 3D scenes draw the Mac's non-ray-traced path ([Web/SCENES.md](../Web/SCENES.md)); SF Symbols are Lucide's look-alikes; system fonts are the browser's; network requests are the browser's, under its cross-origin rules; a one-file page cannot hand an iPhone a link to open in Tango Player. The page and the engine's own limits are in [Web/player/README.md](../Web/player/README.md) and the contract files beside it.
