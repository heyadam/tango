# Scene views on the web

A scene view (spec 6.5, `SceneUse`) is drawn on the Mac with Metal
(`Sources/PaperRender/SceneRenderer.swift`, `Shaders/Scene.metal`, `ScenePost.metal`). A
shared page draws it with WebGL2 (`Web/player/src/scene/`), from two things:

- **each frame**, the scene as the engine resolves it, cables included: the frame's `scene`
  part, the `SceneUse` as JSON (`FRAME_FORMAT.md`);
- **once**, what the Mac baked at export: the bundle's `scenes` section (below), made by
  `SceneBake` (`Sources/PaperRender/SceneBake.swift`) through the very code the Mac draws
  with: `SceneMesh` for the shapes, `SceneModels` (Model I/O) for model files,
  `SceneEnvironments` and its `environment_prefilter` kernel for HDRIs, the `cloud_noise`
  kernel for the clouds' noise.

The page draws the non-ray-traced path: what a Mac with `TANGO_NO_RAY_TRACING=1` (or a GPU
without rays, as the iOS Simulator's) draws. Ray-traced shadows, mirrored objects, the shade
where things meet and what is seen through glass are not drawn on the web.

## Making it

```swift
// The exporter (`ShareBundle.sceneBaker`): the document and its assets.
let (json, notes) = try await SceneBake.bundleJSON(document: document, assets: assets)
// or, with a package:
let (section, notes) = await SceneBake.bundleSection(for: package)   // section.jsonData(), section.jsonObject()
```

`files:` (optional) says where the files a scene names are; by default the package's assets,
then the Poly Haven files kept on this Mac (`~/Library/Caches/Tango/PolyHaven`), never the
network: what `SceneAssetClient(…, fetches: false)` finds. A host can pass its own client's:
`SceneBake.Files(model: client.model, environment: client.environment, texture: client.texture, modelMaps: client.modelMaps)`.

What is baked:

- the meshes of every shape made in code;
- every model file a scene names (stored values, and what cables bring in the document's
  first `SceneBake.runSeconds` of running, Poly Haven listings answered from the document's
  own, as a host does), and every model file among the document's assets, by its asset name;
- every Texture a scene names, and a Poly Haven model's own normal and ARM maps;
- every HDRI a scene's Environment names, and every `.hdr` asset; one that is not on the Mac
  (a Poly Haven HDRI never downloaded) is left out with a note: the scene is lit as the
  Studio, as on a Mac without it;
- the clouds' noise, when some scene has a cloud.

The presets' skies (Studio, Daylight, Sunset, Night) are functions of direction in the
shader, and the shader's reflectance is Karis's analytic fit, so neither needs a table.
`notes` are sentences for the bundle's `unsupported` list.

The exporter need not put in `assets` what only a scene reads (model files, HDRIs, Poly Haven
files, pictures only a Texture names): `scenes` carries what the page needs of them. It must
keep a Poly Haven listing (`web.polyhaven.list.*.json`): the engine's Poly Haven patches choose
from it, and without it an HDRI patch names nothing.

## The section

`bundle.scenes` is one JSON object, passed as it is to `sceneProvider` (the page's code only
hands it over). Every map is keyed by a name a scene can give: the name in a scene
(`polyhaven:horse_statue_01@1k`, an asset's name) and, for Poly Haven files, the asset name
too (`web.polyhaven.horse_statue_01.1k.usdz`), so a cable naming either finds it.

```
{
  "version": 1,
  "shapes":   { "<shape>": "<mesh key>" },          // box, roundedBox, sphere, cylinder, cone,
                                                    // capsule, torus, plane, and cloud (a box)
  "meshes":   { "<mesh key>": Mesh },
  "models":   { "<name>": { "parts": [Part], "problem": "…"? } },
  "materials":{ "<Texture name>": Material },       // a Poly Haven texture's maps, or a picture
  "modelMaps":{ "<model name>": Material },         // a Poly Haven model's normal and ARM maps
  "textures": { "<texture key>": Picture },
  "environments": { "<Environment name>": Environment },
  "cloudNoise": Volume                              // only when a scene has a cloud
}
```

A **Blob** is bytes: `{ "bytes": n, "deflated": bool, "planes"?: k, "data": "<base64>" }`,
raw DEFLATE (RFC 1951; `DecompressionStream("deflate-raw")`) when that was smaller, `bytes`
long inflated. With `planes` k (environments and the noise, k = 4), the inflated bytes are
the original dealt into k planes (bytes 0, k, 2k… then 1, k+1…), each byte the difference
from the one before it in its plane modulo 256: undo by a running sum per plane, then
interleave (`gather` in `data.ts`). Pixels deflate a fifth to a quarter smaller so. All
numbers in blobs are little-endian.

**Mesh** `{ "vertices", "indices", "index32", "low": [x,y,z], "high": [x,y,z], "uvLow": [u,v], "uvHigh": [u,v], "data": Blob }`.
`data` is `vertices` points of 20 bytes, then `indices` indices (u16, or u32 when `index32`):

| bytes | what |
|---|---|
| 0–5 | position, three u16: `low + v / 65535 × (high − low)` |
| 6–7 | nothing |
| 8–13 | normal, three i16: `max(v / 32767, −1)` (GL's normalized SHORT) |
| 14–15 | nothing |
| 16–19 | picture coordinates, two u16: `uvLow + v / 65535 × (uvHigh − uvLow)`; v runs down the picture |

Triangles wind counter-clockwise seen from outside. There are no tangents: the shader finds
the normal map's frame from screen derivatives, as Metal's does.

**Part** `{ "mesh", "transform": [16 numbers, column by column, mesh to object], "color": [r,g,b]?, "metalness"?, "roughness"?, "picture": "<texture key>"? }`:
one per Model I/O submesh, the model already fitted into one unit (`SceneMesh.fitting`);
`color` is linear light, as the file gives it.

**Material** `{ "baseColor"?, "normal"?, "arm"? }`: texture keys. Base color is sRGB; the
normal map is OpenGL's convention (green up); ARM is ambient occlusion, roughness and
metalness in red, green and blue, linear.

**Picture** `{ "type": "image/jpeg" | "image/png", "width", "height", "data": "<base64>" }`:
the file as stored when it is PNG or JPEG and at most `SceneBake.mostPictureWidth` (2048)
wide, else drawn again; a model's own picture is read back from the GPU as the Mac holds it.
The page decodes it with no colour management and no premultiplying, makes mips and repeats it.

**Environment** `{ "format": "rgb9e5", "width", "height", "radiance": Blob, "blurredWidth", "blurredHeight", "levels", "blurred": Blob }`:
an HDRI as the scene shader reads it, equirectangular (across from −z round through +x, down
from straight up, rows from the top). Each pixel is a u32 in GL's `RGB9_E5`
(`UNSIGNED_INT_5_9_9_9_REV`: red bits 0–8, green 9–17, blue 18–26, exponent 27–31, bias 15),
which WebGL2 samples and filters with no extension. `radiance` is the sharp picture (what a
mirror and the backdrop show), at most `SceneBake.mostRadianceWidth` (512) wide, or `mostBackdropWidth` (1024) when some scene shows it behind (`backdrop`): the Mac's
own mip of that width. `blurred` is the prefilter's five levels one after another,
`blurredWidth × blurredHeight` (256 × 128) then halving, level n for roughness (n + 1) / 5;
the page makes them one texture's mips.

**Volume** `{ "size": 64, "format": "rgba8", "data": Blob }`: the clouds' noise, `size`³
texels, x fastest, then y, then z, as `cloud_noise` wrote it: red Perlin–Worley, green, blue
and alpha Worley at three finer sizes. A `TEXTURE_3D`, linear, repeating.

## Sizes

| example | JSON | meshes | pictures | HDRI | noise |
|---|---|---|---|---|---|
| Product in 3D (`product`) | 3.1 MB | 0.69 MB (horse 0.57) | 0.70 MB (normal, ARM, colour at 1K) | 0.81 MB (512 + prefiltered levels) | — |
| Weather in 3D (`forecast`) | 1.5 MB | 0.12 MB (shapes) | — | — | 1.32 MB |

(Sizes are of the base64 text. The shapes alone are 0.12 MB.)

## Drawing it

`Web/player/src/scene/`: `model.ts` (the scene's inputs and defaults, `SceneMath`),
`draw.ts` (what `SceneSurface.draw` works out on the CPU: uniforms, parts, emitters, clouds,
glows, order), `shaders.ts` (Scene.metal and ScenePost.metal in GLSL ES 3.00), `renderer.ts`
(GL), `data.ts` (this format), `index.ts` (`sceneProvider`).

- Into a multisampled target of 16-bit floats with 32-bit depth (`EXT_color_buffer_float`;
  without it, 8 bits, and nothing is bright enough to bloom), resolved, bloomed at a quarter
  and an eighth, toned (ACES, sRGB) into an RGBA8 picture the layer renderer composites,
  premultiplied, cut to the view's rounded rectangle.
- Pictures keep row 0 at the top as Metal's do: the vertex shaders turn y over and front faces
  are clockwise; Metal's 0…1 depth is kept (`z' = 2z − w`), so the depth the clouds read is
  Metal's.
- A view is drawn again only when its scene's JSON or its size changes (the scene has no
  clock: emitters and clouds move because their `time` and `drift` inputs do).
- The page's GL state is put back after every view drawn.
- On a phone (a coarse pointer) clouds are marched in 32 steps rather than 56 and a view has
  at most 1600 × 1600 pixels (`sceneProvider` options `cloudSteps`, `mostPixels`, `samples`).

Checking it against the Mac: `TANGO_DUMP_SCENES=<dir> swift test --filter SceneBakeTests`
writes each gallery scene's section, each scene view alone as a document
(`<dir>/docs/<id>.tango`, its scene frozen as running the example made it) and the matrices
the TS tests hold the page's to. Record those documents with rays off
(`TANGO_NO_RAY_TRACING=1 papertool frames <dir>/docs/<id>.tango <frames>/<id>`), copy
`<dir>/<id>/scenes.json` beside, and `tools/shoot.mjs` compares (`Web/player/README.md`).
