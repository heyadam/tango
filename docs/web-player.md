# Sharing a prototype on the web

_Part of the guidance for coding agents: [AGENTS.md](../AGENTS.md) has the build commands, the layout, the rules every change follows and the index of these files._

File > Share as HTML… (the menu item reads "Share as HTML (Beta)…" while this is new; spec 7.9, and 9 step 8: "share a runnable prototype … with enough context to explain the design decision") writes the prototype as **one `.html` file** that runs it live in any browser: the engine compiled to WebAssembly, a WebGL 2 renderer, and everything the prototype uses, inline. Opened from a mail, a chat, a disk or any static host, it makes no requests of its own. Its Open in Tango button saves the `.tangoz` (the single-file prototype, `PackageArchive.swift`) for Tango on a Mac or Tango Player on an iPhone.

This is step 1. Step 2, a hosted form that serves the bundle, the engine and the `.tangoz` beside a small page (and so can hand an iPhone a `tango://open?url=` link), is not built; the page is ready for it (below).

## Contents

- [The pieces](#the-pieces)
- [The two formats](#the-two-formats)
- [What the bundle carries](#what-the-bundle-carries)
- [The page](#the-page)
- [Sizes](#sizes)
- [The share sheet and papertool](#the-share-sheet-and-papertool)
- [Scripts on the web](#scripts-on-the-web)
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
| `Web/Package.swift`, `Web/Sources/PaperWeb` | the engine's WebAssembly entry points (`scripts/build-web.sh` → `Web/dist/engine.wasm`); a package of its own, which the app's never builds |
| `Web/Sources/CQuickJS`, `PaperScriptQuickJS` | QuickJS (quickjs-ng 0.18, MIT, vendored), and the engine's `ScriptEngine` on it: JavaScript patches on the web ([below](#scripts-on-the-web)) |
| `Web/Tests/ScriptConformanceTests` | the same scripts through QuickJS and JavaScriptCore, on the Mac |
| `Web/Sources/BundleFixture` | a Mac tool that writes a bundle without the app, for working on the page alone ([Web/player/README.md](../Web/player/README.md)) |
| `Web/player/` | the page side: renderer, host, `boot` ([Web/player/README.md](../Web/player/README.md)) → `Web/player/dist/player.js`, which defines the global `Tango` |
| `Web/page/qr.js` | the page's QR encoder (byte mode, level M, versions 1–10), tested by `Web/page/qr.test.mjs` |
| `Sources/PaperEditor/ShareBundle.swift` | the bundle, from a document as the Viewer plays it |
| `Sources/PaperEditor/ShareMedia.swift` | assets made fit for browsers |
| `Sources/PaperEditor/SharePage.swift` | `SharePage.html`: the page; `WebRuntime`: the three built files; `Gzip` |
| `Sources/PaperEditor/HTMLText.swift` | escaping for the page (shared with the preview catalog's index) |
| `Sources/PaperEditor/ShareSheetView.swift` | File > Share as HTML…'s sheet (`ShareModel`) |
| `Sources/PaperEditor/WebPlayer/` | where `scripts/build-web.sh` copies `player.js`, `engine.wasm` and `qr.js`; a resource of PaperEditor (`Package.swift`), not in git |
| `Web/tools/check-share.mjs` | opens shared pages in headless Chrome and checks them |

## The two formats

- **The page and its bundle**, [Web/BUNDLE.md](../Web/BUNDLE.md): one `.html` with three inline blocks, `#tango-bundle` (JSON), `#tango-engine` (the engine, gzipped, base64) and the player script, which ends `Tango.boot(document.getElementById("tango"))`. That file is the contract between `ShareBundle`/`SharePage` and `Web/player/src/boot.ts`; change it there first.
- **The `.tangoz`**, the prototype as one file, which the bundle carries as `prototype` (base64) unless the person leaves it out. It is the whole document, as the bundle's `document` is.

3D scenes are baked into the bundle's `scenes` section ([Web/SCENES.md](../Web/SCENES.md)) by `SceneBake.bundleJSON` (`Sources/PaperRender/SceneBake.swift`), through `ShareBundle.sceneBaker`: a closure given the bundle's document and its assets that returns the section and notes (merged into `unsupported`). It is called only when the document has a scene view; `make(…, sceneBaker:)` puts another in its place (tests do). With an empty section, a document with scenes gets the note "3D scenes are not shown in the web preview." The page hands the section to `sceneProvider` (`Web/player/src/scene/`) in `boot.ts`.

## What the bundle carries

`ShareBundle.make(package:runtimeDocument:registry:options:sceneBaker:drawsPoster:progress:)` (`drawsPoster: false` is for tests that do not look at the first frame: drawing one holds the main actor, most of a second for a 3D scene):

- **document** is the whole document (`DocumentStore.fullDocument`), settled as `ViewerSnapshot` settles it (normalized, published ports settled), even while a component is open: the Viewer then plays that component alone on a stand-in screen (`runtimeDocument`), a shared page never does (`ShareModel.bundle(for:title:)`, tested by `sharingInsideAComponentSharesTheWholeDocument`). The page starts it on its own first screen; there is no start screen in the bundle.
- **poster**: the first frame at twice the screen's size (`ViewerSnapshot.bitmap`), a PNG unless that is over 300 KB, then a JPEG (a shader's gradient made the Now Playing PNG 1.5 MB). The data URL says which.
- **assets**: every asset except those only 3D scenes read (the `scenes` section carries what the page needs of them): Poly Haven's files (`web.polyhaven.…`, but not its listings, `web.polyhaven.list.*.json`, which the Poly Haven patches choose from), models and environments by their type (`usdz`, `obj`, `glb`, `hdr`, `exr`…) and pictures a scene names that no Image or Video view names or can be brought by a cable (`DocumentWalk.cabled`: a cable of literals, as for symbols below, keeps the names it carries; any other cable into an Image or Video view keeps every picture). Everything else goes, since a cable can name any asset while the prototype runs. `ShareMedia` converts them, keeping each name:
  - pictures: PNG, JPEG, GIF, WebP, AVIF and SVG as they are; HEIC, TIFF, BMP and the like become PNG (with transparency) or JPEG (without);
  - videos: always made again as H.264 (High, no reordered frames, a key frame every half second, at most 1920 on the long side, about 0.1 bit a pixel a frame) and AAC in an `.mp4`, through `AVAssetReader`/`AVAssetWriter` (an export session cannot set key frames); the engine scrubs by seeking, which wants key frames close together. Frames are read and written as 8-bit BT.709 (`AVVideoColorPropertiesKey` on both sides), so an HDR source (HLG, PQ) is tone mapped by AVFoundation to standard range, with the note "HDR video is shown in standard range."; a source with transparency (HEVC with alpha) loses it, with "Video transparency is not kept…". What changes with every run is taken out: the creation and modification times in `mvhd`, `tkhd` and `mdhd` are zeroed (`ShareMedia.zeroTimes`), and the note VideoToolbox's encoder writes into the first frame (an SEI of unregistered user data with a field that changes every run) is filled with 0xFF at the same length (`blankEncoderInfo`). The frames themselves are the encoder's, which does not promise the same bits twice (CI's runner, or a Mac converting two clips at once, gives different ones), so the same page again comes from the session's cache, not from converting again. Cancelling stops the reader and the writer;
  - sounds: MP3, AAC/M4A, WAV, FLAC and Ogg as they are; CAF and AIFF become AAC in M4A;
  - fonts (`web.font.….ttf`) and anything else as they are, with a MIME type from the extension or, failing that, the first bytes.
  Conversions are kept by the bytes they came from (`ConversionCache`), at most 256 MB of them (`ShareMedia.cacheBudget`), the least recently used let go first, so the sheet making its page again after an edit does not transcode again and sharing many video-heavy documents does not keep them all. Every asset is carried twice when the prototype file is included: converted in `assets`, and as it is inside the `.tangoz` (a known cost; the size line in the sheet says what leaving the file out saves).
- **shaders**: each distinct source in the tree and in components, with the code that last arrived by cable (`ShaderUse.arriving`) and shader code kept as a patch's literal text, translated or with its problem (`"Line 12: …"`). `shaderProblems` names each view that uses a failing source, for the sheet.
- **symbols**: every name of an icon anywhere in the document's JSON (split at anything a name cannot hold, so a list in one string counts; an SF name only when it has a Lucide stand-in, others only when known), since a cable can bring a name to a view in ways no walk follows; and every symbol value the document can be seen to show, keyed as the document writes it (`heart.fill`, `lucide:house`, `material-rounded:favorite.fill`): stored on views, named by an Icon patch's literal inputs, or written as literal text that names a known icon (also each piece of a comma-separated list, as Split Text takes it apart, and inside arrays and component instances' inputs). An SF Symbol becomes its Lucide stand-in with `solid` for a `.fill`; Lucide comes from the catalog at the regular weight (line width 2: the page scales it by weight); Material from the SVG the document keeps for it (`web.<set>.<name>.<variant>.svg`), at the weight it is shown at or any it has. One with neither is left out, the page draws its placeholder, and a note counts them.
- **catalogs** (`ShareBundle.catalogRule`), measured: Lucide is 640 KB, Material Symbols' names 300 KB, Google Fonts' 90 KB, so they are trimmed where that is provably safe:
  - Lucide whole unless every symbol is fixed: no Icon patch, and every cable into a view's Symbol carries only literals, through patches that choose among their texts (If, Option Picker, Value, Sample and Hold, the loop patches, Split Text at commas or lines) or from a component's input that no cable reaches on any instance (`DocumentWalk.cabled`). Then only the icons used.
  - Material Symbols' names whole when there is an Icon patch (its Known output looks names up), else only the names used.
  - Google Fonts whole when there is a Font patch (it looks families up), else only the families used.
- **unsupported**: notes the page shows once, quietly, derived from the document: AI patches, the camera and the microphone, motion and location (the browser's), haptics, network requests and WebSockets (cross-origin rules), Unsplash (its key stays on the Mac), system sounds, extensions (carried in the `.tangoz`, not run), shaders that cannot run (how many and the first problem), SF Symbols drawn as Lucide icons, symbols with no web equivalent, 3D scenes when nothing was baked, what converting a video lost (HDR, transparency), and Video views the page cannot play: one whose source is a web address (stored, or a literal a cable brings; the page is one file and fetches no video, so the note names the view and says to import the clip) and one whose source a cable chooses (it may be a web address).

## The page

`SharePage.write(_:runtime:to:)` (`html(_:runtime:)` for the same bytes in memory). The title above the player, then the note (escaped, its lines kept; `<p id="tango-note">`, there and hidden when empty), an Open in Tango button and a line under it, light or dark with `prefers-color-scheme`, system fonts only.

- **Layout, for a phone first.** The player's box (`#tango`) has the screen's shape plus 28 points a side for the drawn iPhone (`aspect-ratio`, the size clamped to 1…10,000 points so no document can make a page that cannot be laid out) and the height `clamp(360px, 100svh − 160px, 940px)`: never the whole window, so the start of what follows (the note, or Open in Tango) is always in view and a finger has somewhere to scroll from. On a 390 × 844 phone the box is about 337 × 684 with a margin either side; in a 600-high desktop window it is 440 high. The page sets no `touch-action`: the player (`Web/player/src/host.ts`) takes touches only over the drawn screen (an element there with `touch-action: none`), so a finger that comes down on the bezel, the margin or the page beside the iPhone scrolls the page, and one on the screen is the prototype's (`check-share.mjs` checks both). Safe-area insets pad the page (`viewport-fit=cover`).
- **Poster.** The first frame is in the markup as `<img id="tango-poster">` inside the box, so it shows before any script and with none; the player's canvas draws over it, and the module block removes it once `Tango.boot` has resolved (on a failure it stays, under the player's message). The page's bundle leaves `poster` out (it would be the same picture twice). `<noscript>` adds a line saying the prototype needs JavaScript.
- **Head**: a small data-URI favicon (so a hosted page asks no server for `/favicon.ico`), and `<meta name="description">` from the note (one line, at most 200 characters, escaped).
- **Open in Tango** decodes the bundle's `prototype` only when pressed and saves it as `<Title>.tangoz` through a Blob. The line under it says, on a Mac, "Open it in Tango on a Mac, or in Tango Player on an iPhone."; on an iPhone, that the file goes to Files and opens there with Tango Player; anywhere else, "Tango runs on Mac and iPhone." (the download is still offered). Without the prototype file there is no button and no line.
- **On a computer, served over http(s)**, the page shows a QR code of its own address (`TangoQR.svg(location.href)`), so a phone can open the same page. Not from `file://`, where a phone could not follow it, and not on touch devices.
- **On an iPhone** the player opens `tango://open?url=<the .tangoz's https address>`. A one-file page has no such address (the prototype is inside it), so the button saves the file, which the Files app hands to Tango Player. A hosted page names the file in `<meta name="tango-prototype" content="…">`; with it, an iPhone gets an Open in Tango Player link instead. Step 2 only has to write that tag.
- **Safety**: every text is escaped (`HTMLText.escaped`); the bundle's JSON has `<`, `>`, `&`, U+2028 and U+2029 written as `\u` escapes (`HTMLText.scriptSafeJSON`), so no title, note or text in the document can end its block; inlined scripts have `</script` and `<!--` broken with a backslash (`HTMLText.scriptSafeJavaScript`).
- **The engine** is gzipped (zlib, level 9, a real gzip stream: header, deflate, CRC-32, size) and base64'd once per engine for the session (`WebRuntime.engineBlock`); the page inflates it with `DecompressionStream('gzip')`.
- **Written in pieces.** The page goes to a file beside the destination a megabyte at a time (`FileSink`), assets and the prototype as base64 in pieces of 768 KB, never the whole page or the whole bundle in memory, then is renamed into place. Cancellation is checked between pieces. The size limit is counted on the bytes written (`LimitedSink`): past it nothing more is written, the file beside is removed, and a file already at the destination is left as it was.

## Sizes

December 2026, the engine built by `scripts/build-web.sh` with `wasm-opt -Oz`: `engine.wasm` 10.1 MB, 3.7 MB gzipped, 4.9 MB (4.7 MiB) as the page carries it. Pages, as `papertool share` prints them (MiB): `flow` 5.4, `kit` 6.0, `video` 6.0, `forecast` 7.7 and `product` 10.9 with their baked scenes (`product`'s `.tangoz` also carries a 2 MB statue). Most of a page is the engine.

- Past **50 MB** (`SharePage.warningBytes`) the sheet says, under the size, "Large pages are slow to open on a phone. Turning off Include the prototype file saves N MB." (`sizeWarning`; `papertool share` prints it too).
- Past **400 MB** (`largestBytes`) the page is not written: a browser holds the bundle as one string, and Chrome's strings stop near 512 MB, after which the page cannot read its own bundle. `SharePage.checkSize` refuses early from an estimate made from the parts (`estimatedSize`: exact for the engine, assets and the prototype, about right for the JSON around them; text full of markup escapes to more), and the limit itself is counted as the page is written (`LimitedSink`, in memory and on disk alike), so no page past it is ever published. Both throw `SizeError.tooLarge`, whose words say what the prototype file adds; the sheet shows it, `papertool share` exits non-zero. A five-minute 1080p clip makes about half a gigabyte: a long video is better served as a folder, which is step 2.

## The share sheet and papertool

- **File > Share as HTML…** (Option-Command-S) and the Share button beside Play on iPhone set `store.showsShareSheet`; `EditorView` presents `ShareSheetView`. What is made again when:
  - **the bundle** (`ShareBundle.make`: the first frame, converted media, the scene bake, the `.tangoz`) once when the sheet opens, and again when the document changes under the sheet (an agent at work): the model watches `documentRevision` (`Observations`) while the sheet is open, so the file is stale at once (`fileIsCurrent` compares the revision it was made from, which takes Share away), and makes the bundle again 0.3 s after edits pause; Save… waits for the page of the document as it is (`currentFile`). The `.tangoz` is made apart from the rest (`ShareBundle.archived`): a package an archive cannot hold (more than 4,000 files) fails only while Include the prototype file is on, with words saying to turn it off, and the sheet writes the page without it once it is, as `papertool share --no-prototype` does. It runs on the main actor where it must (the poster through `ViewerSnapshot`; `SceneBake` is main-actor through PaperRender, so `make` yields before it and checks for cancellation after each step), and off it for conversions and the archive (`@concurrent`).
  - **the page file** (`SharePage.write`, off the main actor) after the bundle, at once when Include the prototype file changes (the bundle without `prototype`), and 0.45 s after the title or note stops changing. A newer write cancels an older one; none holds a copy of the assets of its own (the bundle's `Data` is shared).
  - **the preview** is a `WKWebView` loading the file with `loadFileURL`, as a recipient opens it, and loads again only for a new bundle or the toggle. Typing puts the title, the note and the button's file name into the page already loaded (`callAsyncJavaScript` with the words as arguments, set as text), so the prototype keeps running and its sound does not restart. The poster stands in until the player has drawn. Closing the sheet cancels what is being made and tears the web view down (`dismantleNSView`: media paused, `about:blank`), so a playing prototype goes quiet.
- The sheet lists the notes and the shader problems (a problem names its view and line; clicking it shows the view in the graph and on the Canvas through `revealInGraph` and `showOnCanvas`), the page's size (with the warning past 50 MB, or the refusal past 400 MB), Include the prototype file, Save… (Command-S; not Return, which belongs to the Note), Share (`ShareLink` of the file, offered only once the file has the document and the words as they are) and Cancel. Save… asks with an `NSSavePanel` on the sheet's window and puts the page in place with `FileManager.replaceItemAt` through a folder beside the destination, so a file already there is never lost to a failed copy. Pages are written in `Tango Share/<process id>/<sheet>/` in the temporary folder and kept for the session (a share or AirDrop may still be reading one); the folders of sessions that have ended go the next time a session shares. Without the web runtime built in, the sheet says to run `scripts/build-web.sh`.
- **`papertool share <doc> <out.html> [--title "…"] [--note "…"] [--no-prototype]`** writes the same page (streamed, the same limits; exits 1 past 400 MB) and prints its parts' sizes, the warning and the notes.
- **`papertool preview <dir> share`** pictures the sheet (scene `share`, the `.share` dev surface), with the page made first. The web view draws out of process, so the picture has the page only when it drew in time (otherwise blank, or the poster).

## Scripts on the web

JavaScript patches run in **QuickJS** (quickjs-ng 0.18, MIT, vendored in `Web/Sources/CQuickJS`, `README.md` there) compiled into the engine, behind the engine's `ScriptEngine` (`Web/Sources/PaperScriptQuickJS`), where the Mac uses JavaScriptCore. The limits are the Mac's: 0.25 s a run (`Script.timeLimit`, promise jobs included), and also 64 MB a script and 256 MB for all of them. What a script can see differ:

- no `Intl` and no locale-aware formatting (`toLocaleString`, `localeCompare` are plain);
- local time is UTC (`Date` has no zone, and `toString` no zone name);
- errors' messages and `stack` are worded differently, with no `line` property;
- recursion is shallower (about 1,100 plain calls);
- source or JSON nested very deeply (about 300–1000 levels) overflows the browser's own stack in QuickJS's parser, and the prototype stops.

`swift test --package-path Web --scratch-path Web/.build-mac` runs the same scripts through both engines on the Mac (`Web/Tests/ScriptConformanceTests`) and is where a difference is pinned. Extensions' patches and views are scripts too but do not run on a shared page: bundles do not carry extensions.

## Building the web runtime

```bash
scripts/web-toolchain.sh            # once: the swift.org toolchain (swiftly) and its WebAssembly SDK, pinned
scripts/build-web.sh                # the engine (wasm-opt -Oz), the player (npm ci + build), copied into Sources/PaperEditor/WebPlayer/
scripts/build-web.sh --player-only  # only the player and qr.js, with the engine already in Web/dist
```

Then build the app as usual: Xcode copies PaperEditor's resource bundle, `WebPlayer/` with it, into `Tango.app` as it copies `Assistant/` and `Elk/`. `scripts/release.sh` runs `scripts/build-web.sh` first and stops if the archived app has no `WebPlayer/engine.wasm`; `release.yml` sets up Node and the toolchain for it.

- **Pinned.** Swift 6.4.3 and its WebAssembly SDK (by checksum) in `web-toolchain.sh`; binaryen's `wasm-opt` (132, whose output ships inside the signed app), esbuild, TypeScript and `playwright-core` (1.65.2, for the checks) in `Web/player/package-lock.json` with their integrity hashes. `build-web.sh` runs `npm ci` when `node_modules` is missing or older than the lockfile and uses `Web/player/node_modules/.bin/wasm-opt`; a `wasm-opt` on PATH only when that is missing, with a warning unless it is version 132. swiftly itself comes from Homebrew, which has no versioned formula: the script reports a version other than the one it was tested with (1.2.0); the toolchain and SDK it installs are pinned either way.
- **Checked by running.** `web-toolchain.sh` runs `swiftly run +6.4.3 swift --version` and looks for the SDK in `swift sdk list`, and installs again what does not answer, rather than trusting `swiftly list`: swiftly's records (`~/.swiftly`) can outlive the toolchain, which on macOS is a package in `~/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain`. CI caches all three places (with `~/Library/org.swift.swiftpm/swift-sdks`), keyed by the script.
- **CI's Web player job** (`ci.yml`, when `Web/` (its `Sources`, `Tests`, `player`, `page`, `tools`), PaperModel, PaperEngine, `Sources/PaperEditor/Share*.swift` or `HTMLText.swift`, `Package.swift`/`Package.resolved` or the two scripts change) builds the engine without wasm-opt and the player, runs `npm test`, the QR test, `Web/tools/smoke.mjs`, the script conformance suite, then builds papertool, shares `flow` and runs `check-share.mjs` on it in the runner's Google Chrome (`--channel chrome` through `TANGO_CHROME_CHANNEL`; Playwright's own Chromium when the runner has no Chrome), keeping the pictures when it fails.

## Verifying

```bash
swift test --filter ShareBundleTests        # bundle per gallery example, escaping, the page's markup, streaming, limits (counted on the bytes written), gzip, the sheet after an edit and without an archive, scene textures a cable can show, web-address videos, the conversion cache, video (BT.709, HDR, alpha, the same bytes twice, cancelling), catalogs, a component open, QR read by Vision
swift test --package-path Web --scratch-path Web/.build-mac   # scripts in QuickJS against JavaScriptCore
node --test Web/page/qr.test.mjs            # the QR encoder against Core Image's codes, and read back
swift run papertool share player /tmp/player.html
node Web/tools/check-share.mjs /tmp/player.html [--shots /tmp/shots] [--channel chrome]
```

`check-share.mjs` takes `playwright-core` from `Web/player` (or `PLAYWRIGHT=<folder>`). It opens each page from `file://` in headless Chrome (SwiftShader for WebGL 2) and fails on a console error, a page error, a request, a page that does not draw its first frame within a minute, or a canvas of next to one colour; it checks Open in Tango saves a zip named `.tangoz`, and that served over http the page shows its QR code. Then as a phone (390 × 844, touch, three pixels a point, real touch input through the DevTools protocol): the title is above the player and something below it is in view; a drag on the iPhone's screen does not scroll the page; a drag beside the iPhone, and one on the player's box below the drawn iPhone, do; Open in Tango can be scrolled to by dragging and tapped. And in a 1100 × 600 window, light and dark, the player and the start of what follows fit. `--shots` keeps `<name>.png`, `-phone.png`, `-phone-scrolled.png`, `-short-light.png` and `-short-dark.png`.

## What the web player cannot do

What the notes above say, and: AI patches answer that they are unavailable; the camera, the microphone and haptics are not there; a shader the translator refuses draws its view without the effect; 3D scenes draw the Mac's path without ray tracing ([Web/SCENES.md](../Web/SCENES.md): no ray-traced shadows, mirrored objects or what shows through glass; `TANGO_NO_RAY_TRACING=1` makes the Mac draw the same, to compare); SF Symbols are Lucide's look-alikes; system fonts are the browser's; network requests are the browser's, under its cross-origin rules; a one-file page cannot hand an iPhone a link to open in Tango Player. Known limits besides:

- in 3D scenes an Ocean and placed Lights are not drawn, nor fog, weather (rain, snow, mist, wetness), depth of field, sun shafts, relief, color grading (saturation, contrast, vignette, tone mapping, bloom threshold), contact shade, bounce light, coated, sheen and brushed materials, surface grain, wear and subsurface scattering (a Finish's metalness, roughness and transmission are sent, `FrameEncoder.forThePage`), a model's animation or maps set one by one (normal, ARM, emission, scatter); a Group places what is in it, a shared Material is applied before the scene is sent (`FrameEncoder`), and the camera turns round its target; the notes name what a document uses of these;
- the page has no file's triangles or height maps to give the engine, so Scene Pick and 3D Drag hit a model by its box, and Surface Sample has no answer on a plane with a Height Map (Scene math runs on `PortableSIMD.swift`, WebAssembly's stand-in for simd);
- a shader with a `texture` input is refused (the page has no pictures to give it), so the Flight Tracker example's Earth is not drawn;
- extensions' patches and views do not run on the web (they travel in the `.tangoz`);
- the fonts a document carries are embedded as they are, with no check of their licence;
- the sheet's title and note are not remembered: the next File > Share as HTML… starts from the document's name and no note;
- every asset is in the page twice when the prototype file is included;
- scripts: QuickJS's differences above;
- in Firefox an engine tick takes about 9 ms, a large part of a frame, which a busy prototype feels.

The page and the engine's own limits are in [Web/player/README.md](../Web/player/README.md) and the contract files beside it.
