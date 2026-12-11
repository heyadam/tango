# Web player

Runs a shared prototype in a browser. The engine (Swift, compiled to WebAssembly) writes the
resolved view tree each tick as bytes (`../FRAME_FORMAT.md`); this package reads them and
draws them with WebGL2 as `Sources/PaperRender/LayerRenderer.swift` draws them with Core
Animation, and hosts them in a page (touches, keys, typing, the frame loop). Shader views
follow `../SHADERS.md`. No run-time dependencies; TypeScript and esbuild to build, binaryen's
`wasm-opt` for the engine (`scripts/build-web.sh`) and `playwright-core` for the checks that
drive a browser, all development dependencies pinned in `package-lock.json`.

## Layout

| file | what |
|---|---|
| `src/frame.ts` | `FrameDecoder`: the frame format into a `Layer` tree; keeps interned strings and drawings across frames |
| `src/renderer.ts` | `Renderer`: a canvas, `resize`, `draw(frame)`, context loss, `measureText` |
| `src/render/layers.ts` | what each kind draws and in what order, groups, clips, blur, shader views |
| `src/render/surfaces.ts` | the stack of offscreen targets, and the picture of what is behind a view |
| `src/render/shaders.ts`, `video.ts` | shader views' programs and uniforms; videos following the playhead |
| `src/gl/` | `Painter` (shape, texture, blur, copy passes), GLSL, programs, targets, texture caches, affine math |
| `src/draw/` | Canvas 2D painting: text and text fields, icons, extension drawings |
| `src/text.ts` | `layoutText` (one line breaker for drawing and measuring), `measureText`, font stacks |
| `src/host.ts` | `PlayerHost` and the `Engine` interface: input, the frame loop, the hidden text field, an engine that fails |
| `src/keys.ts` | key names as the Mac's (`ViewerView.keyName`), which keys the page keeps, pasted text, the hidden field's edits |
| `src/sockets.ts` | WebSocket patches' sockets: sends queued until open, failures closed and told after the tick |
| `src/pictures.ts` | fetched pictures, capped as `PictureStore` caps them |
| `src/fonts.ts` | which of a document's font files are registered (`FontBook.register`'s rule) |
| `src/own.ts` | lookups by names a document chooses, own entries only |
| `src/wasm.ts` | `WasmEngine`: the engine (`../dist/engine.wasm`, `../Sources/PaperWeb`) as an `Engine`: input, frames, effects, device values, requests through `fetch`, WebSockets, text measured by the renderer |
| `src/wasi.ts` | the little of WASI the engine imports (clocks, random, stdout); every file call refused |
| `src/device.ts` | `DeviceServices`: the clock, the appearance, motion where it needs no asking, vibration, the document's sounds |
| `src/boot.ts` | `boot(element, options)`: a shared page (`../BUNDLE.md`) read, its providers made, its fonts loaded, the engine started |
| `src/replay.ts` | `ReplayEngine`: plays a recording from `papertool frames` |
| `src/scene/` | scene views: `sceneProvider`, the baked section (`../SCENES.md`), the GLSL port of Scene.metal |
| `src/icons.ts`, `providers.ts` | icon names, the Lucide catalog, what the page supplies |
| `src/testing/encode.ts` | `TestFrameEncoder`, for tests and hand-made recordings |
| `harness/index.html` | the page that plays a recording (copied to `dist/`) |
| `tools/` | `input-checks.mjs` (the page's input in Chromium and WebKit: below), `build.mjs`, `serve.mjs`, `shoot.mjs` + `compare.mjs` + `png.mjs` (pictures against the Mac's), `smoke.mjs` (the host in a browser), `pages.mjs` (shared pages from `file://`: pictures, input, idle, frame time), `synthetic.mjs`, `shader-fixtures.mjs` |

## Build and test

```bash
cd Web/player
npm ci
npm run build      # tsc --noEmit (strict); dist/player.js (the global `Tango`, what a page inlines),
                   # dist/player.mjs (the same as a module, for the harness) and dist/index.html
npm test           # node --test: decoder round trips, line breaking, fit, keys, icons, uniforms,
                   # the WASI shim, and the real engine through WasmEngine (when ../dist/engine.wasm is built):
                   # scripts in it too (test/script.test.ts)
```

## A shared page, live

The real path is the app's: File > Share as HTML…, or the same from the command line
(`docs/web-player.md`), checked in headless Chrome by `../tools/check-share.mjs`:

```bash
scripts/build-web.sh                                   # the engine and the player, copied into the app
swift run papertool share kit /tmp/kit.html            # open it from Finder: file:// works
node Web/tools/check-share.mjs /tmp/kit.html --shots /tmp/shots [--channel chrome]   # desktop, phone (touch), short window
```

For working on the page alone, `BundleFixture` (a Mac tool in `../Package.swift`) writes a
bundle for a gallery example or a `.tango` file without the app, and `../tools/make-page.mjs`
puts it in one HTML file with the engine and the player (and takes `--options`, which
`pages.mjs` below wants):

```bash
scripts/build-web.sh                                   # Web/dist/engine.wasm (and this package's build)
swift run --package-path Web --scratch-path Web/.build-mac BundleFixture kit /tmp/kit.json
node Web/tools/make-page.mjs /tmp/kit.json /tmp/kit.html   # open it from Finder: file:// works
node Web/tools/make-page.mjs /tmp/kit.json /tmp/kit-ref.html --options '{"device":false,"margin":16}'
(cd Web/player && node tools/pages.mjs --pages /tmp/pages --refs /tmp/refs --out /tmp/shots [kit …])
```

`pages.mjs` wants pages made with `--options '{"device":false,"margin":16}'`, named `<id>.html`,
and the Mac's pictures as `<id>.png` (`swift run papertool viewer <id> <id>.png`).

## Input in real browsers

`tools/input-checks.mjs` drives shared pages (chat, kit, flow and video, from `papertool share`)
in Chromium and WebKit for what the unit tests cannot reach: on a phone (390 × 844, touch) a
swipe beside the screen scrolls the page and one on it drives the prototype (Chromium through
real CDP touches; WebKit by what each point hits and its `touch-action`); Backspace and Delete
reach Keyboard patches as `\u{7f}` and `\u{f728}` and the page does not go back; Tab moves
focus on; held keys go up when focus leaves; focus given to another field
on the page stays there; typing, autocorrect, compositions (synthetic, and Chrome's IME) send the
right deletes and text; a trap shows the poster and "This prototype stopped." and nothing calls
the engine again; idle is 0 ticks and 0 draws; a lost context comes back; every pixel-ratio
change is noticed; a video with sound plays muted until a tap.

```bash
for id in chat kit flow video; do swift run papertool share $id /tmp/pages/$id.html; done
node tools/input-checks.mjs /tmp/pages [chromium] [webkit]
```

Not covered: a real iPhone or Android phone (WebKit's touch scrolling is only checked by hit
testing, and Chrome's by CDP's emulated touches), and the autoplay policy, which headless
browsers do not apply from `file://` (the check stands one in).

## Run the harness against a recording

```bash
swift run papertool frames kit /tmp/frames/kit          # a recording: manifest.json, frame-0000.bin…, assets/
node tools/serve.mjs --fixtures /tmp/frames             # http://127.0.0.1:8787/index.html?fixture=fixtures/kit/
```

Whatever serves a prototype must answer HTTP range requests (`serve.mjs` does): a browser
seeks in a video only with them, and without them every video plays from its start.

`?frame=N` stops at frame N; `&device=0` drops the drawn iPhone; `&margin=0`; `&symbols=<url>`
a JSON map of SF Symbol names to icon names. Lucide icons come from the shipped catalog at
`/catalogs/lucide.json`. A recording's `shaders.json` gives shader views their GLSL; until the
export writes it, `node tools/shader-fixtures.mjs <dump> <recordings>` makes it from the
shaders `TANGO_DUMP_SHADERS=<dump> swift test --filter ShaderTranslatorTests` writes.

Comparing with the Mac's pictures and driving the page use `playwright-core`, a development
dependency of this package (run the tools from here, or point `PLAYWRIGHT` at another folder
holding one). Its Chromium is `npx playwright-core install chromium`; `check-share.mjs` can use
the installed Google Chrome instead (`--channel chrome`).

```bash
node tools/shoot.mjs --fixtures /tmp/frames --out .shots [kit card …] [--frame 0]
node tools/smoke.mjs --fixtures /tmp/frames card
```

A recording's `scenes.json` (the bundle's `scenes` section, `../SCENES.md`) draws its scene views in
3D; `TANGO_DUMP_SCENES=<dir> swift test --filter SceneBakeTests` writes one for each gallery scene
and scene-only documents to record with `TANGO_NO_RAY_TRACING=1 papertool frames …`, which the
Mac then draws without rays, as the page does. `&scenes=0` leaves them out, `&cloudSteps=n` marches
clouds in fewer steps.

`shoot.mjs` prints, per recording, the mean absolute difference (0–255) from `frame-0000.png`
and the share of pixels more than 32 off, and writes `<id>-web.png` and `<id>-diff.png`.

## How it draws

- **Premultiplied everywhere**: every texture and target, blending `(ONE, ONE_MINUS_SRC_ALPHA)`,
  colours blended as stored sRGB values, as Core Animation does.
- **One screen target** at the size the screen is shown, drawn back to front, then put on the
  canvas (cut to the device's 62-point corners when the iPhone is drawn).
- **Shapes** are one fragment shader: signed distance to a continuous rounded rectangle or an
  ellipse, fill, stroke (inside the edge for views, as a CA border; centred for ellipses), and
  the shadow, stroke over fill over shadow, antialiased by the pixel's size in points.
- **Continuous corners**: a corner of radius r starts 1.528665 r from the corner (as Apple's
  curve does); inside that square the edge is a superellipse `|x/a|^n + |y/a|^n = 1`, with
  `a = min(1.528665 r, half the shorter side)` and `n = ln 2 / -ln(1 - 0.29289 r / a)`, so it
  crosses the diagonal where a circular corner would. n is about 3.26 for small radii and falls
  to 2 (a circle) as the shape becomes a capsule. Measured against the Mac's pictures the edge
  is within about 0.2 device pixels.
- **Shadows**: a Gaussian of the rounded box (Evan Wallace's closed form along x, eight steps
  along y), sigma = shadowRadius / 2 (measured: 0.5 fitted every recording best).
- **Group opacity**: a view drawn in more than one pass with opacity below 1 is drawn into a
  target in the same pixel grid and faded as one; a leaf fades in its single pass.
- **Clips**: the scissor when exact (no rotation, no corners), otherwise a target composed back
  through the rounded mask, so nested clips under rotation are exact.
- **What is behind** a view: the screen target under it with every open target composed over
  it as it will be. Background blur blurs it (sigma = radius / 2, at half resolution or less);
  shader views read it as `u_behind`.
- **Text** is laid out by `layoutText` and painted with Canvas 2D at the device's scale;
  vertical metrics are read at 1000px, because browsers round them to whole pixels.

## Providers

`new Renderer(canvas, providers)` / `new PlayerHost(element, engine, { providers })`:
`image(name)`, `video(name, key)` (an element the renderer drives, one for each view instance), `icons(name, weight)` (Lucide
from the shipped catalog with `lucideProvider`), `substituteSymbol(sfName)` (SF Symbols drawn
with another set), `shader(metalSource)` (a translation per `../SHADERS.md`), `scene` (scene views in 3D:
`sceneProvider(bundle.scenes, { onReady })` from `src/scene/`, per `../SCENES.md`), `sceneStill(key)`.

## The engine in the page

`WasmEngine.create(module, documentJSON, options)` instantiates the module with the WASI shim
and the `tango` imports, hands it the catalogs and starts the document. The exports and
imports are listed at the top of `../Sources/PaperWeb/PaperWeb.swift`. Bytes cross through the
module's memory and every view of it is made afresh after a call (memory growth detaches the
old ones); a frame is a view of the module's own buffer, valid until the next call, which the
host decodes at once. What the native hosts do around a runtime, it does as a phone does:

- **Requests** go through `fetch` with no credentials and no cache, the headers a prototype may
  set (`PrototypeNetwork.forbiddenHeaders`), 10 MB at most, and are answered asynchronously,
  never inside the tick that asked. A server that does not allow pages to read it (CORS) fails
  with words that say so. A script's request, and a service's that needs the Mac's key, fail
  at once with the phone's words; Poly Haven is asked directly, only its hosts, and a listing
  the document carries answers first. A picture that comes back is decoded and shown as
  `fetched:<id>`, as `PictureStore.settle` keeps it.
- **WebSockets** are the browser's (no handshake headers: a page cannot set them). A message
  sent before the socket is open waits for it, as URLSessionWebSocketTask's do (256 messages
  or 1 MB at most; past that the socket fails); a failure closes the browser's socket; the
  engine is told about a socket only after the tick that asked, never from inside it.
- **An engine that fails** (a trap, such as QuickJS's stack running out on very deep source,
  or a frame it wrote wrong) is never called again: the host stops, the engine is disposed,
  and the page shows the poster and "This prototype stopped.", as when it cannot start. A
  frame the renderer fails to draw is reported once and the next one drawn.
- **Pictures that answers bring** (`fetched:<id>`) are kept as `PictureStore` keeps them: 64,
  or 192 MB decoded, the one shown longest ago let go first, with its texture.
- **Names a document chooses** (assets, symbols, icons, models, materials, sounds, haptics)
  are looked up among the bundle's own entries only (`own.ts`): "constructor" names nothing.
- **AI patches** fail at once: nothing runs a model in a browser (`WebPlayer.noAI`).
- **Device**: the clock and the appearance always; motion from `deviceorientation` only where
  the browser gives it without asking (never iOS Safari's prompt); vibration for haptics;
  sounds from the document's own assets. Camera, microphone and location are not offered.
- **Scripts** (JavaScript patches; and extensions' patches and drawn views, when a host passes
  extensions, which a shared page does not: below) run in QuickJS
  (quickjs-ng 0.18, `../Sources/CQuickJS`) compiled into the module, behind the engine's
  `ScriptEngine` (`../Sources/PaperScriptQuickJS`), installed before the first load. A script
  reaches nothing of the page: there is no host object but what `Script.swift` and
  `Drawing.swift` install. As JavaScriptCore on the Mac: 0.25 s a run (`Script.timeLimit`,
  promise jobs included; one stopped is not run again), promise jobs run before a call into a
  script returns, the same exceptions and lines in the editor's words. Also: 64 MB a script
  and 256 MB for all of them, and 384 KB of the module's stack (about 1,100 plain calls deep).
  `swift test --package-path Web --scratch-path Web/.build-mac` holds the two engines side by
  side; differences a script can see: no `Intl` or `WebAssembly`, no locales (`toLocaleString`,
  `localeCompare`), local time is UTC, errors' messages and `stack` are worded differently and
  have no `line` property, recursion is shallower, `Date#toString` has no zone name.
- **Fonts** the document carries (`web.font.<Family>.<style>.ttf`) are registered before the
  first frame only as `FontBook.register` takes them: a family the bundle's Google Fonts catalog
  lists (the exporter keeps the document's own families in it) and not one of Apple's
  (`FontBook.systemFamilies`). Each is registered under a private name (`tango-<Family>`) that
  only the player's text asks for, so the page around the player, and any family the page
  names, never takes a document's font.

## Input

- **Touches**: the canvas draws the whole box and takes no input; a transparent element exactly
  over the drawn screen (`data-tango-screen`, `touch-action: none`) takes the pointer, so a
  finger that comes down beside the screen (the bezel, the margin) scrolls and zooms the page.
  A touch within a few pixels of the screen's edge may be the screen's: browsers move a touch
  to the element it was probably meant for.
- **Wheel**: a scroll is the page's, over the screen too; the Mac Viewer gives a prototype no
  scroll wheel (scroll views follow a drag). A pinch (Control-wheel, Safari's gesture events)
  over the screen is the prototype's; elsewhere the page zooms.
- **Keys** go to Keyboard patches named as the Mac names them (`keys.ts`): space, return,
  escape and the arrows by name, Backspace `\u{7f}`, Tab `\t`, Forward Delete, Home, End, Page
  Up/Down and F1–F35 by AppKit's characters, any other key by its character, lowercased. Keys
  with Command or Control (and Option) are the browser's. Backspace's default is always stopped
  (WebKit goes back a page for it); Tab's never (it is sent, and still moves focus on, so a
  keyboard alone always leaves the player and reaches Open in Tango: `Web/tools/check-share.mjs`
  checks it on a page with a Keyboard patch, made by `Web/tools/with-keyboard.mjs`); other
  keys' only when the document has a Keyboard patch, so Space and the arrows otherwise work as
  on any page. Keys down are let go of when the
  screen loses focus, the window does, or the page is hidden (`releasePressedKeys`).
- **Typing** goes through a hidden field, so a phone shows its keyboard. It is focused when the
  prototype starts editing and on a tap on the screen while it edits, and given up when editing
  ends; never otherwise, so focus the person gives another field, or takes away by dismissing
  the keyboard, stays. The engine has no input that ends editing from outside (natively a field
  ends on Return, a tap elsewhere in the prototype, or its view going away), so its field still
  shows its caret meanwhile. The field holds a sentinel and what was typed since editing began,
  and the browser edits it as any field: each change is read back as deletes and text
  (`textEdit`), so autocorrect, compositions and a keyboard recomposing a word come out right.
  A paste is one line of printable text, 5,000 characters at most (`ViewerView.paste`).
- **Videos** with sound play muted until the person touches the player or presses a key on it
  (browsers' autoplay policy); `playsinline` and `muted` are set before their source.

## Not done yet

- Scene views are drawn without rays (`../SCENES.md`): no ray-traced shadows, mirrored objects or what shows through glass.
- Extensions do not run on a shared page: bundles do not carry them, so `boot.ts` passes none to
  `WasmEngine.create(…, { extensions })` (`tango_extension`), which would take them. An
  extension's patches and views do nothing there; the page's notes say so.
- Source or JSON nested about 300–1000 levels deep (nested function literals first) overflows
  the browser's own stack inside QuickJS's parser before QuickJS's check sees it, and the
  module traps. Only such a document's own page is affected.
- Without a stand-in in the bundle, an SF Symbol view shows a soft placeholder.
