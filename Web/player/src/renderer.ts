// Draws the engine's frames into a canvas with WebGL2.
//
// Colour: every texture and target holds premultiplied alpha and blending is
// (ONE, ONE_MINUS_SRC_ALPHA). Colours are blended as stored 8-bit sRGB values, as Core
// Animation does, not in linear light. The canvas is premultiplied and transparent, so
// the page shows around the screen.

import type { Frame } from "./frame.ts";
import { type Affine, multiply, scale, translate } from "./gl/affine.ts";
import { Mask, Painter } from "./gl/painter.ts";
import { TargetPool } from "./gl/targets.ts";
import { RasterCache, SourceCache } from "./gl/textures.ts";
import type { Providers } from "./providers.ts";
import { LayerDrawer } from "./render/layers.ts";
import { Surfaces } from "./render/surfaces.ts";
import { measureText } from "./text.ts";
import { type Fit, fitScreen } from "./viewport.ts";

export interface RendererOptions {
  /** The screen's own corner radius, in points: the device's (62 for the iPhone the
   * examples are made for), or 0 for a square screen. */
  screenCornerRadius?: number;
  /** Space kept around the screen when it is fitted, in CSS pixels. */
  margin?: number;
}

/** Everything made from the GL context; made again when a lost context comes back. */
class Resources {
  readonly painter: Painter;
  readonly pool: TargetPool;
  readonly surfaces: Surfaces;
  readonly rasters: RasterCache;
  readonly sources: SourceCache;
  readonly drawer: LayerDrawer;

  constructor(gl: WebGL2RenderingContext, providers: Providers) {
    this.painter = new Painter(gl);
    this.pool = new TargetPool(gl);
    this.surfaces = new Surfaces(this.painter, this.pool);
    this.rasters = new RasterCache(gl);
    this.sources = new SourceCache(gl);
    this.drawer = new LayerDrawer(this.painter, this.pool, this.surfaces, this.rasters, this.sources, providers);
  }

  dispose(lost: boolean): void {
    this.drawer.dispose();
    if (lost) {
      this.pool.abandon();
      this.rasters.abandon();
      this.sources.abandon();
    } else {
      this.pool.dispose();
      this.rasters.dispose();
      this.sources.dispose();
      this.painter.dispose();
    }
  }
}

export class Renderer {
  readonly canvas: HTMLCanvasElement;
  private readonly gl: WebGL2RenderingContext;
  private readonly providers: Providers;
  private resources: Resources | null;
  private cssWidth = 1;
  private cssHeight = 1;
  private dpr = 1;
  private fixedFit: Fit | null = null;
  private lastFit: Fit | null = null;
  private lastFrame: Frame | null = null;
  private readonly options: Required<RendererOptions>;
  /** Called after a lost context is back and the last frame was drawn again. */
  onRestored: (() => void) | null = null;

  constructor(canvas: HTMLCanvasElement, providers: Providers = {}, options: RendererOptions = {}) {
    this.canvas = canvas;
    this.providers = providers;
    this.options = { screenCornerRadius: options.screenCornerRadius ?? 0, margin: options.margin ?? 16 };
    const gl = canvas.getContext("webgl2", { alpha: true, premultipliedAlpha: true, antialias: false, depth: false, stencil: false, preserveDrawingBuffer: false });
    if (!gl) throw new Error("WebGL2 is not available");
    this.gl = gl;
    this.resources = new Resources(gl, providers);
    canvas.addEventListener("webglcontextlost", (event) => {
      // Without preventDefault the browser never gives the context back.
      event.preventDefault();
      this.resources?.dispose(true);
      this.resources = null;
    });
    canvas.addEventListener("webglcontextrestored", () => {
      this.resources = new Resources(this.gl, this.providers);
      if (this.lastFrame) this.draw(this.lastFrame);
      this.onRestored?.();
    });
  }

  /** The canvas's size in CSS pixels and the device pixel ratio. */
  resize(cssWidth: number, cssHeight: number, devicePixelRatio: number): void {
    this.cssWidth = Math.max(cssWidth, 1);
    this.cssHeight = Math.max(cssHeight, 1);
    this.dpr = devicePixelRatio > 0 && Number.isFinite(devicePixelRatio) ? devicePixelRatio : 1;
    const w = Math.max(Math.round(this.cssWidth * this.dpr), 1);
    const h = Math.max(Math.round(this.cssHeight * this.dpr), 1);
    if (this.canvas.width !== w) this.canvas.width = w;
    if (this.canvas.height !== h) this.canvas.height = h;
  }

  /** Places the screen yourself (CSS pixels); null fits it as `Viewport.fit` does. */
  setViewport(fit: Fit | null): void {
    this.fixedFit = fit;
  }

  /** Where the screen was last drawn, for turning pointer positions into points. */
  get viewport(): Fit | null {
    return this.lastFit;
  }

  get devicePixelRatio(): number {
    return this.dpr;
  }

  /** True when something on screen changes with no new frame: a caret, a playing video. */
  get animating(): boolean {
    return this.resources?.drawer.state.animating ?? false;
  }

  /** Milliseconds until the picture changes with no new frame (a caret's blink), or null. */
  get nextChange(): number | null {
    const state = this.resources?.drawer.state;
    if (!state) return null;
    if (state.animating) return 0;
    return state.nextBlink;
  }

  /** Text sizes for the engine's layout: the same measuring drawing uses. */
  measureText(text: string, fontSize: number, weight: number, family: string, italic: boolean, maxWidth: number | null): { width: number; height: number } {
    return measureText(text, fontSize, weight, family, italic, maxWidth);
  }

  /** Draws `frame` again on the next call with no frame: the page's pictures changed. */
  redraw(now?: number): void {
    if (this.lastFrame) this.draw(this.lastFrame, now);
  }

  draw(frame: Frame, now: number = typeof performance !== "undefined" ? performance.now() : Date.now()): void {
    this.lastFrame = frame;
    const resources = this.resources;
    if (!resources || this.gl.isContextLost()) return;
    const fit = this.fixedFit ?? fitScreen(frame, { width: this.cssWidth, height: this.cssHeight }, { margin: this.options.margin });
    this.lastFit = fit;
    const { painter, pool, surfaces, drawer } = resources;
    painter.bind(null, this.canvas.width, this.canvas.height);
    painter.clear();
    if (!fit || frame.roots.length === 0) return;

    // The screen at the size it is shown, in device pixels.
    const pxPerPoint = fit.scale * this.dpr;
    const screenWidth = Math.max(Math.ceil(frame.width * pxPerPoint), 1);
    const screenHeight = Math.max(Math.ceil(frame.height * pxPerPoint), 1);
    const screen = pool.acquire(screenWidth, screenHeight);
    drawer.beginFrame(now);
    surfaces.begin(screen, screenWidth, screenHeight);
    const base: Affine = scale(pxPerPoint);
    for (const root of frame.roots) drawer.drawLayer(root, base);
    drawer.endFrame();

    // The screen onto the canvas, cut to the device's corners.
    painter.bind(null, this.canvas.width, this.canvas.height);
    painter.scissor(null);
    const place = multiply(translate(fit.x * this.dpr, fit.y * this.dpr), scale(pxPerPoint));
    const radius = Math.min(this.options.screenCornerRadius, Math.min(frame.width, frame.height) / 2);
    painter.drawTexture({
      texture: screen.texture,
      matrix: place,
      rect: { x: 0, y: 0, width: frame.width, height: frame.height },
      uvMatrix: scale(pxPerPoint / screen.width, pxPerPoint / screen.height),
      uvClamp: [0, 0, screenWidth / screen.width, screenHeight / screen.height],
      mask: radius > 0 ? Mask.roundedRect : Mask.none,
      maskSize: [frame.width, frame.height],
      maskRadius: radius,
    });
    pool.release(screen);
    pool.endFrame();
    resources.sources.endFrame();
  }

  /** A touch or key on the player: what waited for one (a video's sound) may go on. */
  userGesture(): void {
    this.resources?.drawer.video.userGesture();
  }

  /** Lets go of the texture made from `source` (a picture no longer kept). */
  forget(source: TexImageSource): void {
    this.resources?.sources.release(source);
  }

  /** The device's corner radius the screen is cut to; 0 for none. */
  setScreenCornerRadius(points: number): void {
    this.options.screenCornerRadius = Math.max(points, 0);
  }

  dispose(): void {
    this.resources?.dispose(false);
    this.resources = null;
  }
}
