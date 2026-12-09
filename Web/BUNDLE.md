# The bundle a shared page carries

A shared prototype is one `.html` file: the player (`Web/player/dist/player.js`), the engine
(`Web/dist/engine.wasm`), and one **bundle** of everything the Mac prepared at export. The
Mac writes the bundle (`ShareBundle` in `Sources/PaperEditor`), the page reads it
(`Web/player/src/boot.ts`), and both follow this file.

## The page

```html
<div id="tango"><img id="tango-poster" src="data:image/png;base64,…"></div>
<script type="application/json" id="tango-bundle">{ …the bundle… }</script>
<script type="application/octet-stream" id="tango-engine">…engine.wasm, gzipped, base64…</script>
<script type="module">/* player.js, inlined */
Tango.boot(document.getElementById("tango")).then(() => /* the poster removed */)</script>
```

Everything is inline, so the file works from `file://` and from any static host, with no
requests of its own. `player.js` is a plain script that defines the global `Tango` (esbuild's
IIFE), so the last block works as a module script or a classic one. Text inside a `<script>`
must not end it: in the bundle's JSON every `<`, `>` and `&` (and U+2028, U+2029) is written as
a `\u` escape (`\u003c`…), which JSON reads back as the character and which can only occur
inside its strings; in `player.js` every `</script` is written `<\/script` and every `<!--`
`<\!--` (`HTMLText` in `Sources/PaperEditor`). `boot(element, options?)` reads
the two data blocks from the document unless `options.bundle` / `options.engine` (bytes or a
URL) are given, which is how the harness and a hosted page that shares one engine between
prototypes use it (`options.device` and `options.margin` are `PlayerHost`'s). It returns a
promise of the running player and shows `poster` until the first frame is drawn. The page
the Mac writes shows the poster itself, as an `<img>` in the markup (there without
JavaScript), and so leaves `poster` out of its bundle; a bundle made for a page by other means
(`BundleFixture`, `Web/tools/make-page.mjs`) keeps it.

## The bundle (JSON)

```
{
  "version": 1,
  "title": "Now Playing",
  "note": "",                         // what the designer wrote for whoever opens it
  "width": 402, "height": 874,        // the screen, in points
  "poster": "data:image/png;base64,…", // optional: a page that shows its own leaves it out
  "document": "…",                    // document.json, as text
  "assets": { "<name>": { "type": "image/png", "data": "<base64>" } },
                                      // by the names the document uses; videos as video/mp4.
                                      // Not those only scenes read; a video from a web
                                      // address is not fetched or carried (a note says so)
  "shaders": [                        // one per distinct shader source in the document
    { "source": "<the Metal source>", "fragment": "<GLSL ES 3.00>",
      "uniforms": [{ "name": "u_in_tint", "input": "tint", "kind": "float4", "default": [1,1,1,1] }],
      "readsContent": false, "readsBehind": true, "animates": false },
    { "source": "…", "problem": "Line 12: …" }        // one the web cannot run: its fill shows
  ],
  "symbols": {                        // every symbol the document can show, by its name there
    "heart.fill": { "box": [0,0,24,24], "stroked": ["M…"], "filled": [], "lineWidth": 2, "solid": true }
  },
  "catalogs": { "google-fonts": "<json text>", "lucide": "<json text>", "material-symbols": "<json text>" },
                                      // what the engine's patches look names up in; trimmed
                                      // to what the document uses where that is safe
  "scenes": { … },                    // baked 3D data (Web/SCENES.md has its shape): `SceneBake.
                                      // bundleJSON`'s JSON as it is, `{}` with no scene view;
                                      // the page hands it to `sceneProvider` (Web/player/src/scene/)
  "prototype": "<base64 .tangoz>",    // the file "Open in Tango" hands over; may be absent
  "unsupported": ["AI patches are unavailable in the web preview."]   // shown once, quietly
}
```

A uniform's `default` is a number, a bool, or an array of 2 to 4 numbers. A symbol's paths
are SVG path data in `box` units; `solid` says to fill the stroked outline too (an SF
Symbol's `.fill` variant stood in for by a Lucide icon). Each is keyed by the value as the
document has it: an SF Symbol by its bare name (`heart.fill`), any other icon by its full name
(`lucide:heart`, `material-rounded:home`). Sizes: base64 costs a third more
than the bytes, and with `prototype` every asset is there twice (converted in `assets`, as it
is in the `.tangoz`). The Mac refuses to write a page past 400 MB, counted on the bytes written
(a browser reads the bundle as one string, and Chrome's stop near 512 MB) and warns past 50 MB (`docs/web-player.md`); a
bundle with a long video is better served as a folder, which is step 2.
