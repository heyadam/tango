# Web player

Runs a shared prototype in a browser. The engine (Swift, compiled to WebAssembly) writes the
resolved view tree each tick as bytes (`../FRAME_FORMAT.md`); this package reads them and
draws them with WebGL2 as `Sources/PaperRender/LayerRenderer.swift` draws them with Core
Animation, and hosts them in a page (touches, keys, typing, the frame loop). Shader views
follow `../SHADERS.md`. No run-time dependencies; TypeScript and esbuild to build.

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
| `src/host.ts` | `PlayerHost` and the `Engine` interface |
| `src/replay.ts` | `ReplayEngine`: plays a recording from `papertool frames` |
| `src/icons.ts`, `providers.ts` | icon names, the Lucide catalog, what the page supplies |
| `src/testing/encode.ts` | `TestFrameEncoder`, for tests and hand-made recordings |
| `harness/index.html` | the page that plays a recording (copied to `dist/`) |
| `tools/` | `build.mjs`, `serve.mjs`, `shoot.mjs` + `compare.mjs` + `png.mjs` (pictures against the Mac's), `smoke.mjs` (the host in a browser), `synthetic.mjs`, `shader-fixtures.mjs` |

## Build and test

```bash
cd Web/player
npm install
npm run build      # tsc --noEmit (strict) and dist/player.js + dist/index.html
npm test           # node --test: decoder round trips, line breaking, fit, keys, icons, uniforms
```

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

Comparing with the Mac's pictures and driving the page need a browser driver, which is not a
dependency: install `playwright-core` somewhere else and point `PLAYWRIGHT` at it.

```bash
PLAYWRIGHT=/tmp/pw node tools/shoot.mjs --fixtures /tmp/frames --out .shots [kit card …] [--frame 0]
PLAYWRIGHT=/tmp/pw node tools/smoke.mjs --fixtures /tmp/frames card
```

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
`image(name)`, `video(name)` (an element the renderer drives), `icons(name, weight)` (Lucide
from the shipped catalog with `lucideProvider`), `substituteSymbol(sfName)` (SF Symbols drawn
with another set), `shader(metalSource)` (a translation per `../SHADERS.md`), `sceneStill(key)`.

## Not done yet

- Scene views draw their fill and a still from `sceneStill`; real 3D comes later.
- SF Symbols need the stand-in table; without one a Symbol view shows a soft placeholder.
- Fonts other than the system's are used by name; nothing fetches Google fonts yet.
- A text field's padding is not in the frame; the default (12) is used.
