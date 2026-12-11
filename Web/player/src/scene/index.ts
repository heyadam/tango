// Scene views on the web: the `scene` provider a page gives the renderer, made from the
// bundle's `scenes` section (Web/SCENES.md).
//
//   const scenes = sceneProvider(bundle.scenes, { onReady: () => renderer.redraw() });
//   new Renderer(canvas, { ...providers, scene: scenes });
//   await scenes.ready;   // or let `onReady` draw again once it is decoded
//
// Until the section is decoded (meshes inflated, pictures decoded) the provider draws
// nothing, and a scene view shows its fill as it does without one.

import type { SceneProvider } from "../providers.ts";
import { type SceneBundle, isSceneBundle } from "./data.ts";
import { SceneAssets, SceneRenderer, type SceneRendererOptions } from "./renderer.ts";

export type { SceneBundle } from "./data.ts";
export type { SceneRendererOptions, SceneTexture } from "./renderer.ts";
export { SceneAssets, SceneRenderer } from "./renderer.ts";

export interface SceneProviderOptions extends SceneRendererOptions {
  /** Called once the section is decoded: draw again (`Renderer.redraw`). */
  onReady?: () => void;
}

/** A `scene` provider, with `ready` (settles once the section is decoded, problems or not)
 * and `problems` (what could not be decoded). */
export type ScenesProvider = SceneProvider & { ready: Promise<void>; problems: string[] };

export function sceneProvider(section: unknown, options: SceneProviderOptions = {}): ScenesProvider {
  const assets = isSceneBundle(section) ? new SceneAssets(section as SceneBundle) : null;
  let decoded = false;
  const renderers = new WeakMap<WebGL2RenderingContext, SceneRenderer | null>();
  const ready = (assets?.ready ?? Promise.resolve()).then(() => {
    decoded = true;
    options.onReady?.();
  });
  const provider = ((gl: WebGL2RenderingContext, layer: { key: string; scene?: string; width: number; height: number }, scale: number) => {
    if (!assets || !decoded || layer.scene === undefined) return null;
    let renderer = renderers.get(gl);
    if (renderer === undefined) {
      try {
        renderer = new SceneRenderer(gl, assets, { ...phoneDefaults(), ...definedOnly(options) });
      } catch (error) {
        assets.problems.push(String(error));
        console.warn("Scene views cannot be drawn here:", error);
        renderer = null;
      }
      renderers.set(gl, renderer);
      // A lost context takes every GL object with it: made again when it is back.
      gl.canvas.addEventListener?.("webglcontextlost", () => renderers.delete(gl), { once: true });
    }
    return renderer ? renderer.draw(layer.key, layer.scene, layer.width, layer.height, scale) : null;
  }) as ScenesProvider;
  provider.ready = ready;
  provider.problems = assets?.problems ?? [];
  return provider;
}

/** On a phone (a coarse pointer): clouds marched in 32 steps rather than 56 (measured
 * against the Mac's: a mean difference of 0.3 of 255 on the weather example) and at most
 * 1600 × 1600 pixels a view. */
function phoneDefaults(): SceneRendererOptions {
  const coarse = typeof matchMedia === "function" && matchMedia("(pointer: coarse)").matches;
  return coarse ? { cloudSteps: 32, mostPixels: 1600 * 1600 } : {};
}

function definedOnly(options: SceneRendererOptions): SceneRendererOptions {
  const out: SceneRendererOptions = {};
  if (options.cloudSteps !== undefined && Number.isFinite(options.cloudSteps)) out.cloudSteps = options.cloudSteps;
  if (options.mostPixels !== undefined) out.mostPixels = options.mostPixels;
  if (options.samples !== undefined) out.samples = options.samples;
  return out;
}
