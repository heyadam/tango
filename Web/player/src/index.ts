// The web player: decode the engine's frames, draw them with WebGL2, host them in a page.

export { FrameDecoder, FrameFormatError, Kind, PartBit, walk } from "./frame.ts";
export type { Frame, Layer, RGBA, TextPart, SymbolPart, VideoPart, ShaderPart, ShaderValue, DrawingPart } from "./frame.ts";
export { Renderer } from "./renderer.ts";
export type { RendererOptions } from "./renderer.ts";
export { PlayerHost } from "./host.ts";
export type { Engine, HostOptions } from "./host.ts";
export { ReplayEngine, loadReplayAssets, withoutNewStrings } from "./replay.ts";
export type { ReplayManifest } from "./replay.ts";
export type { Providers, IconGlyph, IconProvider, SymbolSubstitute, ShaderProgramProvider, ShaderTranslation } from "./providers.ts";
export { measureText, layoutText, cssFont, cssFontFamily, setTextBackend } from "./text.ts";
export type { TextMeasurerBackend, TextLayout } from "./text.ts";
export { fitScreen, toScreenPoint } from "./viewport.ts";
export type { Fit } from "./viewport.ts";
export { keyName } from "./keys.ts";
export { parseIconName, lucideGlyph, lucideProvider } from "./icons.ts";
export { TestFrameEncoder } from "./testing/encode.ts";
export type { LayerSpec } from "./testing/encode.ts";
export { WasmEngine, Capability, LARGEST_ANSWER } from "./wasm.ts";
export type { WasmEngineOptions, Effect, TextMeasure } from "./wasm.ts";
export { wasiImports, wasiImportsFor, WasiExit } from "./wasi.ts";
export { DeviceServices } from "./device.ts";
export { boot, fromBase64, gunzip } from "./boot.ts";
export type { Bundle, BootOptions, Player } from "./boot.ts";
// [scene] 3D scene views (Web/SCENES.md).
export { sceneProvider, SceneAssets, SceneRenderer } from "./scene/index.ts";
export type { ScenesProvider, SceneProviderOptions, SceneBundle, SceneRendererOptions, SceneTexture } from "./scene/index.ts";
export type { SceneProvider } from "./providers.ts";
