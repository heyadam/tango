# The bundle a shared page carries

A shared prototype is one `.html` file: the player (`Web/player/dist/player.js`), the engine
(`Web/dist/engine.wasm`), and one **bundle** of everything the Mac prepared at export. The
Mac writes the bundle (`ShareBundle` in `Sources/PaperEditor`), the page reads it
(`Web/player/src/boot.ts`), and both follow this file.

## The page

```html
<div id="tango"></div>
<script type="application/json" id="tango-bundle">{ …the bundle… }</script>
<script type="application/octet-stream" id="tango-engine">…engine.wasm, gzipped, base64…</script>
<script type="module">/* player.js, inlined */ Tango.boot(document.getElementById("tango"))</script>
```

Everything is inline, so the file works from `file://` and from any static host, with no
requests of its own. `player.js` is a plain script that defines the global `Tango` (esbuild's
IIFE), so the last block works as a module script or a classic one. Text inside a `<script>`
must not end it: every `</` in the bundle's JSON is written `<\/` (JSON reads it back as
`</`), and every `</script` in `player.js` as `<\/script`. `boot(element, options?)` reads
the two data blocks from the document unless `options.bundle` / `options.engine` (bytes or a
URL) are given, which is how the harness and a hosted page that shares one engine between
prototypes use it (`options.device` and `options.margin` are `PlayerHost`'s). It returns a
promise of the running player and shows `poster` until the first frame is drawn.

## The bundle (JSON)

```
{
  "version": 1,
  "title": "Now Playing",
  "note": "",                         // what the designer wrote for whoever opens it
  "width": 402, "height": 874,        // the screen, in points
  "poster": "data:image/png;base64,…",
  "document": "…",                    // document.json, as text
  "assets": { "<name>": { "type": "image/png", "data": "<base64>" } },
                                      // by the names the document uses; videos as video/mp4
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
  "scenes": { "version": 1, … },      // baked 3D data, by the names scenes give (Web/SCENES.md):
                                      // `SceneBake.bundleJSON`'s JSON as it is; the page hands
                                      // it to `sceneProvider` (Web/player/src/scene/)
  "prototype": "<base64 .tangoz>",    // the file "Open in Tango" hands over; may be absent
  "unsupported": ["AI patches report that they are unavailable."]   // shown once, quietly
}
```

A uniform's `default` is a number, a bool, or an array of 2 to 4 numbers. A symbol's paths
are SVG path data in `box` units; `solid` says to fill the stroked outline too (an SF
Symbol's `.fill` variant stood in for by a Lucide icon). Each is keyed by the value as the
document has it: an SF Symbol by its bare name (`heart.fill`), any other icon by its full name
(`lucide:heart`, `material-rounded:home`). Sizes: base64 costs a third more
than the bytes; a bundle with a long video is better served as a folder, which is step 2.
