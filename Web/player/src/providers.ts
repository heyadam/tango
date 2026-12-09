// What the renderer asks the page for. Every provider is optional: without one the
// renderer draws what the native renderer draws when it has nothing (a grey picture, a
// placeholder glyph, the view's fill).

/** A vector glyph. `paths` are SVG path data in the `viewBox`'s units. */
export interface IconGlyph {
  /** The square side of the box (Lucide: 24), or `[minX, minY, width, height]`. */
  viewBox: number | readonly [number, number, number, number];
  /** Stroked with round caps and joins, or filled when `filled` is true. */
  paths: readonly string[];
  filled?: boolean;
  /** Paths always filled, beside `paths` (a Lucide "C" circle has both). */
  fills?: readonly string[];
  /** In `viewBox` units; 2 when not given (Lucide's regular weight). */
  lineWidth?: number;
}

/** A Symbol view's name (`lucide:heart`, `material-rounded:favorite.fill`) at a weight. */
export type IconProvider = (name: string, weight: number) => IconGlyph | null;

/** An SF Symbol name (`heart.fill`) to stand in for: another icon's full name. */
export type SymbolSubstitute = (sfName: string) => { name: string; filled: boolean } | null;

/** One member of a shader's `Inputs`, as `ShaderTranslator.Uniform` describes it. */
export interface ShaderUniform {
  /** The GLSL uniform, `u_in_<input>`. */
  name: string;
  /** The member: the name its value has in the frame's shader values. */
  input: string;
  kind: "float" | "int" | "bool" | "float2" | "float3" | "float4";
  /** Used when the frame carries no value for it: a number, a bool, or the numbers of a
   * point or colour (`[x, y]`, `[r, g, b, a]`), or an object with those (`{red, …}`, `{x, y}`). */
  defaultValue?: unknown;
}

/** A shader view's Metal source in GLSL ES 3.00 (`ShaderTranslator.Output`, Web/SHADERS.md). */
export interface ShaderTranslation {
  /** The whole fragment shader, starting `#version 300 es`. */
  fragment: string;
  /** `ShaderTranslator.vertexShader`; the renderer has a copy when it is left out. */
  vertex?: string;
  uniforms: readonly ShaderUniform[];
  /** It calls `content()`: the views inside are drawn into `u_content`. */
  readsContent: boolean;
  /** It calls `behind()`: it is given a picture of what is behind (`u_behind`). */
  readsBehind: boolean;
  animates?: boolean;
}

export type ShaderProgramProvider = (metalSource: string) => ShaderTranslation | null;

// [scene] The picture of a scene view, drawn in the renderer's own GL context (src/scene/,
// Web/SCENES.md): premultiplied sRGB, row 0 at the top, `scale` pixels a point. The
// provider puts back any GL state it changes. Null draws the view as it is without one.
export type SceneProvider = (
  gl: WebGL2RenderingContext,
  layer: { key: string; scene?: string; width: number; height: number },
  pixelsPerPoint: number,
) => { texture: WebGLTexture; width: number; height: number; scale: number } | null;

export interface Providers {
  /** A picture asset by name; null while it is not loaded (call `Renderer.redraw` once it is). */
  image?: (name: string) => TexImageSource | null;
  /** The element playing a video asset for the view `key`; the renderer drives its
   * playhead. One for each view instance: two views of one asset play apart. */
  video?: (name: string, key: string) => HTMLVideoElement | null;
  /** A frame was drawn, showing these video elements: the others may be let go. */
  videosShown?: (shown: ReadonlySet<HTMLVideoElement>) => void;
  icons?: IconProvider;
  substituteSymbol?: SymbolSubstitute;
  shader?: ShaderProgramProvider;
  /** A still of a scene view, by the layer's key. */
  sceneStill?: (key: string) => TexImageSource | null;
  /** [scene] Scene views drawn in 3D (`sceneProvider` in src/scene/); before `sceneStill`. */
  scene?: SceneProvider;
}
