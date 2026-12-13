# Shader views in the web player

A shader view's code is Metal Shading Language (`float4 shader(Frame frame, Inputs in)`, see
"Shader views" in `docs/rendering.md`). When a prototype is exported, the Mac translates each
one to GLSL ES 3.00 with `ShaderTranslator.translate(_:)` (`Sources/PaperEngine/ShaderTranslator.swift`).
This is the contract between that GLSL and the WebGL 2 renderer. It mirrors what
`ShaderSurface.draw` and `ShaderCompiler.prelude`/`wrapper` do on the Mac
(`Sources/PaperRender/ShaderRenderer.swift`); keep the three in step.

## What the export gives you

`ShaderTranslator.Output`, per distinct source:

| field | meaning |
|---|---|
| `fragment` | the whole fragment shader, starting `#version 300 es` |
| `uniforms` | the members of `Inputs`, in order: `name` (`u_in_<member>`), `input` (the member, the key in `ShaderUse.inputs`), `kind` (`float`, `int`, `bool`, `float2`, `float3`, `float4`), `defaultValue`, `port` (`shader.<member>`) |
| `readsContent` | it calls `content()`: draw the views inside into `u_content` |
| `readsBehind` | it calls `behind()`: give it a picture of what is behind (`u_behind`) |
| `animates` | it reads the time: draw it every frame |

`ShaderTranslator.vertexShader` is the one vertex shader they all link with. A source the
translator refuses gives a `Problem` (`line` in the person's own source, `message` for a
designer); show the views inside unchanged, as the Mac does for a shader that does not compile.

## Drawing one

- Program: `vertexShader` + `fragment`. No attributes: bind an empty vertex array object and
  call `drawArrays(TRIANGLES, 0, 3)`; the triangle covers the viewport.
- Viewport: the view's size in device pixels, `ceil(size * scale)` on each side, at most
  4096 (`ShaderSurface.limit`).
- Output: `out vec4 fragColor`, **premultiplied**, already clamped: `alpha = clamp(a)`,
  `rgb = clamp(rgb) * alpha`. Composite with `blendFunc(ONE, ONE_MINUS_SRC_ALPHA)`, or into a
  canvas made with `premultipliedAlpha: true` (the default). Corner radius, border, shadow,
  opacity and transforms of the view are applied after, as Core Animation applies them on the Mac.

## Uniforms

| uniform | type | value |
|---|---|---|
| `u_size` | `vec2` | the view's size in **points** (CSS pixels) |
| `u_time` | `float` | seconds the prototype has run (`ResolvedShader.time`; 0 when it does not animate) |
| `u_scale` | `float` | device pixels per point: the drawn pixel width / `u_size.x` (after the rounding up and the 4096 limit) |
| `u_margin` | `float` | how far, in points, the behind picture reaches past the view on every side: `LayerRenderer.behindMargin`, 32; 0 when there is no picture |
| `u_content` | `sampler2D` | texture unit **0**: the views inside |
| `u_behind` | `sampler2D` | texture unit **1**: what is behind |
| `u_in_<member>` | see below | one for each member of `Inputs` |

Input values are `ShaderSource.value(of:stored:driven:)`: the cabled value, else the stored
one, else the source's default. Set them as `ShaderSurface.write` writes Metal's buffer:

| kind | call | from the `Value` |
|---|---|---|
| `float` | `uniform1f` | `numberValue` |
| `int` | `uniform1i` | `numberValue.whole`, clamped to Int32 |
| `bool` | `uniform1i` | 1 or 0 |
| `float2` | `uniform2f` | point x, y |
| `float3` | `uniform3f` | color red, green, blue |
| `float4` | `uniform4f` | color red, green, blue, alpha |

A uniform the driver optimised away has a null location; skip it. Colors are the stored
numbers as they are (sRGB-encoded, not linear), exactly as on the Mac.

## Coordinates

- `frame.position` is in points from the view's top left, **y down**; `frame.uv` is 0 to 1,
  y down; `frame.size` is `u_size`; `frame.scale` is `u_scale`. The fragment shader builds
  `Frame` from `v_uv * u_size`, so these hold whatever the canvas's orientation.
- The vertex shader puts uv (0, 0) at clip (-1, 1), the top left of the framebuffer **as WebGL
  shows it on a canvas**. Drawing straight to the canvas needs no flip. Drawing into a texture
  to composite later leaves it the GL way up (row 0 at the bottom), so sample that texture with
  y flipped, or draw it with the usual GL texture coordinates.
- **Textures are read the GL way up: row 0 of the texture data is the bottom of the picture.**
  A framebuffer WebGL drew into already is. An image, a canvas or a video uploaded with
  `texImage2D` needs `pixelStorei(UNPACK_FLIP_Y_WEBGL, true)`. `content()` and `behind()` then
  read at `(uv.x, 1 - uv.y)`, as Metal's prelude does with the picture `CARenderer` makes.

## The two pictures

Both: RGBA8, **premultiplied** (`pixelStorei(UNPACK_PREMULTIPLY_ALPHA_WEBGL, true)` for an
upload), `LINEAR` min and mag filter, no mipmaps, `CLAMP_TO_EDGE` on S and T. The shader
un-premultiplies what it reads (`rgb / a`, or 0 where `a` is 0), as Metal's does.

- **`u_content`**: the view's fill and the views inside it, drawn at the view's pixel size
  (the same size as the viewport). Metal samples it with clamp-to-zero; WebGL 2 has no border
  color, so the translated `content()` samples with clamp-to-edge and multiplies by the share
  of the bilinear footprint that is inside the picture, which equals clamp-to-zero exactly.
  When `readsContent` is false nothing inside the view is visible (as on the Mac: the views
  inside only reach the screen through the shader), so it need not be drawn; bind anything.
- **`u_behind`**: what is on the screen behind the view (everything painted before it, with
  the view and everything after it hidden), over the view's frame grown by `u_margin` points on
  every side: `(size + 2 * margin)` points, at the same scale. Clamp-to-edge, as Metal's.
  When the shader does not read it, or there is no picture (a shader view inside another
  shader view), **bind a 1 x 1 transparent texture**: WebGL reads an incomplete or missing
  texture as opaque black, the Mac reads clear. Shader views that read behind are drawn after
  the others, back to front (`LayerRenderer.backToFront`), and the picture is taken again on
  every frame that is drawn.

## What the translation does

- Every name GLSL keeps (`in`, `out`, `sample`, `filter`, `input`, `texture`, `mod`, …), every
  name starting `gl_`, `tango_`, `webgl_` or `u_in_`, and the fixed names above, are renamed
  `tango_r_<name>`. The uniforms keep the input's own name (`u_in_sample`).
- `floatN`/`halfN`/`intN`/`uintN`/`boolN`/`floatNxM` become `vecN`/`ivecN`/`uvecN`/`bvecN`/`matNxM`
  (both column-major, constructors alike); `half` is `float`.
- Where Metal converts a number implicitly, a constructor (`float(i)`) or the other kind of
  literal (`1` → `1.0`) is put in: GLSL ES converts nothing.
- `saturate` → `clamp(x, 0.0, 1.0)`; `atan2` → `atan`; `rsqrt` → `inversesqrt`; `fmod` → a
  helper truncating toward zero (`x - y * trunc(x / y)`); `round` → a helper rounding halves
  away from zero; `smoothstep` → a helper that is the formula, since GLSL leaves reversed
  edges undefined; `fma`/`mad`, `select`, `length_squared`, `distance_squared`, `log10`,
  `exp10`, `dfdx`/`dfdy`, `rint`, `fmin`/`fmax`/`fabs`, `powr` likewise; vector comparisons →
  `lessThan` and the rest; `metal::`/`precise::`/`fast::` dropped; `discard_fragment()` →
  `discard`.
- Brace initialisers (`float2{a, b}`, `(float2){…}`, `T x = {…}`), C casts, `static_cast`,
  `auto`, `#define NAME value`, `switch`, struct definitions and `constant`/`constexpr` globals
  are supported. Every function gets a prototype first.
- Refused, with the line: templates, pointers, references, recursion, textures and samplers of
  the shader's own, attributes, `#if`, function-like macros, methods, enums, classes,
  `typedef`, `goto`, unknown functions.

## Checking it

```bash
TANGO_DUMP_SHADERS=/tmp/shaders swift test --filter ShaderTranslatorTests
node Web/tools/check-shaders.mjs /tmp/shaders              # ANGLE on SwiftShader
node Web/tools/check-shaders.mjs /tmp/shaders --angle metal
```

The test writes every shader that ships (the examples, the shelf's glass, the reference
cases, the fixtures, the assistant's recipes) and every one the tests write, translated, with
the vertex shader; the script compiles, links and draws each one in headless Chrome and exits 1
on any error.
