// Draws a layer tree the way LayerRenderer (Sources/PaperRender/LayerRenderer.swift) shows
// it with Core Animation: what each kind draws, in what order, what clips and what fades
// as a group. Matrices map a layer's own points to the current target's pixels.

import type { Layer, RGBA } from "../frame.ts";
import { Kind } from "../frame.ts";
import {
  type Affine,
  type Rect,
  boundsOf,
  intersect,
  isAxisAligned,
  multiply,
  roundOut,
  scale,
  scaleOf,
  translate,
  union,
} from "../gl/affine.ts";
import { Mask, type Painter, type Premultiplied, premultiply } from "../gl/painter.ts";
import type { RasterCache, SourceCache, Texture } from "../gl/textures.ts";
import type { TargetPool } from "../gl/targets.ts";
import { parseIconName } from "../icons.ts";
import type { Providers } from "../providers.ts";
import { colorKey, scratchContext } from "../draw/canvas.ts";
import { replayDrawing } from "../draw/drawing.ts";
import { inkBox, paintGlyph, paintPlaceholder } from "../draw/glyph.ts";
import { type Raster, fieldLayout, fieldRaster, rasterScale, textViewRaster } from "../draw/text.ts";
import type { Surfaces } from "./surfaces.ts";
import { ShaderViews } from "./shaders.ts";
import { VideoSync } from "./video.ts";

/** The widest shadow drawn, as natively (`LayerRenderer.maxShadowRadius`). */
const MAX_SHADOW_RADIUS = 200;
/** Core Animation's `shadowRadius` as a Gaussian's sigma: half of it. Measured against the
 * Mac's pictures (sweeping the factor, 0.5 matched best on every fixture with shadows). */
const SIGMA_PER_RADIUS = 0.5;
/** How far past a shader view what is behind it reaches (`LayerRenderer.behindMargin`). */
export const BEHIND_MARGIN = 32;
/** The caret of a text field being typed in (`LayerRenderer.caretColor`), and its blink. */
const CARET: RGBA = [0, 0.478, 1, 1];
export const BLINK_PERIOD_MS = 1100;
export const BLINK_ON = 0.55;

/** Room around an SF stand-in's ink, as a share of it on each side: the ink then fills
 * 1 / 1.25 = 0.8 of the frame, as an SF Symbol's does. */
const SF_INK_MARGIN = 0.125;

const GREY_09: RGBA = [0.9, 0.9, 0.9, 1];
const CAMERA_FILL: RGBA = [0.12, 0.12, 0.12, 1];
const COMPONENT_FILL: RGBA = [0.5, 0.5, 0.5, 0.2];

function finite(v: number, fallback = 0): number {
  return Number.isFinite(v) ? v : fallback;
}

export function cornerRadius(layer: Layer): number {
  const w = Math.max(finite(layer.width), 0);
  const h = Math.max(finite(layer.height), 0);
  return Math.max(Math.min(finite(layer.cornerRadius), Math.min(w, h) / 2), 0);
}

/** A layer's own points to its parent's: placed at its origin, scaled and turned about its centre. */
export function layerMatrix(layer: Layer): Affine {
  const w = Math.max(finite(layer.width), 0);
  const h = Math.max(finite(layer.height), 0);
  const s = finite(layer.scale, 1);
  const angle = (finite(layer.rotation) * Math.PI) / 180;
  const cos = Math.cos(angle) * s;
  const sin = Math.sin(angle) * s;
  const cx = finite(layer.x) + w / 2;
  const cy = finite(layer.y) + h / 2;
  // translate(centre) · rotate · scale · translate(-half size)
  return [cos, sin, -sin, cos, cx - (cos * w) / 2 + (sin * h) / 2, cy - (sin * w) / 2 - (cos * h) / 2];
}

function bounds(layer: Layer): Rect {
  return { x: 0, y: 0, width: Math.max(finite(layer.width), 0), height: Math.max(finite(layer.height), 0) };
}

function hasShadow(layer: Layer): boolean {
  return (layer.kind === Kind.view || layer.kind === Kind.ellipse) && finite(layer.shadowRadius) > 0 && finite(layer.shadow[3]) > 0;
}

function shadowSigma(layer: Layer): number {
  return Math.min(Math.max(finite(layer.shadowRadius), 0), MAX_SHADOW_RADIUS) * SIGMA_PER_RADIUS;
}

/** Kinds whose children are not drawn: their sublayers are their own (LayerRenderer.sync). */
function drawsChildren(layer: Layer): boolean {
  return layer.kind !== Kind.camera && layer.kind !== Kind.video && layer.kind !== Kind.textField && layer.children.length > 0;
}

/** Whether a layer's children are cut to its shape. (A shader view's are, inside its
 * picture, but only when it has a program; counting them as not cut only makes a group's
 * box larger.) */
function clipsChildren(layer: Layer): boolean {
  return layer.kind === Kind.screen || layer.kind === Kind.image || (layer.kind === Kind.view && layer.clips);
}

function blurRadius(layer: Layer): number {
  return layer.kind === Kind.view ? Math.min(Math.max(finite(layer.backgroundBlur), 0), 100) : 0;
}

/** How far a layer's own drawing reaches past its bounds, in its points. */
function reach(layer: Layer): number {
  let out = 0;
  if (hasShadow(layer)) {
    out = shadowSigma(layer) * 3 + Math.max(Math.abs(finite(layer.shadowOffset[0])), Math.abs(finite(layer.shadowOffset[1])));
  }
  if (layer.kind === Kind.ellipse) out = Math.max(out, Math.max(finite(layer.strokeWidth), 0) / 2);
  return out + 1;
}

export interface DrawState {
  /** Milliseconds, for the caret's blink. */
  now: number;
  /** Whether something drawn moves without the engine: a blinking caret, a playing video. */
  animating: boolean;
  /** Milliseconds until a caret blinks next, if one shows. */
  nextBlink: number | null;
}

export class LayerDrawer {
  private readonly painter: Painter;
  private readonly pool: TargetPool;
  private readonly surfaces: Surfaces;
  private readonly rasters: RasterCache;
  private readonly sources: SourceCache;
  private readonly providers: Providers;
  private readonly shaders: ShaderViews;
  readonly video = new VideoSync();
  /** When each field being typed in started, so its caret blinks from then. */
  private readonly editingSince = new Map<string, number>();
  private editingSeen = new Set<string>();
  state: DrawState = { now: 0, animating: false, nextBlink: null };

  constructor(painter: Painter, pool: TargetPool, surfaces: Surfaces, rasters: RasterCache, sources: SourceCache, providers: Providers) {
    this.painter = painter;
    this.pool = pool;
    this.surfaces = surfaces;
    this.rasters = rasters;
    this.sources = sources;
    this.providers = providers;
    this.shaders = new ShaderViews(painter.gl);
  }

  beginFrame(now: number): void {
    this.state = { now, animating: false, nextBlink: null };
    this.editingSeen = new Set();
    this.video.beginFrame();
  }

  endFrame(): void {
    for (const key of this.editingSince.keys()) if (!this.editingSeen.has(key)) this.editingSince.delete(key);
    if (this.video.endFrame()) this.state.animating = true;
    this.providers.videosShown?.(this.video.showing);
  }

  dispose(): void {
    this.shaders.dispose();
    this.video.dispose();
  }

  // MARK: The tree

  drawLayer(layer: Layer, parent: Affine): void {
    const opacity = Math.min(Math.max(finite(layer.opacity, 1), 0), 1);
    if (opacity <= 0 || !(finite(layer.width, -1) >= 0 && finite(layer.height, -1) >= 0)) return;
    const m = multiply(parent, layerMatrix(layer));
    if (opacity < 1 && this.needsGroup(layer)) {
      // Group opacity: the layer and everything in it composed, then faded.
      const box = this.surfaceBox(this.visualBounds(layer, m));
      if (!box) return;
      this.surfaces.within(box, { opacity }, () => this.drawContent(layer, multiply(translate(-box.x, -box.y), m), 1));
    } else {
      this.drawContent(layer, m, opacity);
    }
  }

  /** Whether a layer draws more than once, so fading each draw would differ from fading the group. */
  private needsGroup(layer: Layer): boolean {
    if (drawsChildren(layer)) return true;
    switch (layer.kind) {
      case Kind.view:
        return blurRadius(layer) > 0 || layer.scene !== undefined || layer.drawing !== undefined || layer.shader !== undefined;
      case Kind.textField:
      case Kind.video:
      case Kind.camera:
        return true;
      default:
        return false;
    }
  }

  /** The box (current pixels) a layer and what it holds may draw into. */
  private visualBounds(layer: Layer, m: Affine): Rect {
    const r = reach(layer);
    const b = bounds(layer);
    let box = boundsOf(m, { x: -r, y: -r, width: b.width + r * 2, height: b.height + r * 2 });
    if (!clipsChildren(layer) && drawsChildren(layer)) {
      for (const child of layer.children) {
        if (!(finite(child.opacity, 1) > 0)) continue;
        box = union(box, this.visualBounds(child, multiply(m, layerMatrix(child))));
      }
    }
    return box;
  }

  /** A box in whole pixels of the current surface, cut to what can be drawn there. */
  private surfaceBox(box: Rect): Rect | null {
    const cut = intersect(roundOut(box), this.surfaces.top.clip);
    return cut ? roundOut(cut) : null;
  }

  private drawChildren(layer: Layer, m: Affine): void {
    for (const child of layer.children) this.drawLayer(child, m);
  }

  /** The children cut to the layer's continuous rounded rectangle: by the scissor when that
   * is exact (no rotation, no corners), otherwise through a surface with a mask. */
  private drawChildrenClipped(layer: Layer, m: Affine): void {
    if (!drawsChildren(layer)) return;
    const radius = cornerRadius(layer);
    const b = bounds(layer);
    if (radius < 0.01 && isAxisAligned(m)) {
      const rect = boundsOf(m, b);
      const snapped = { x: Math.round(rect.x), y: Math.round(rect.y), width: Math.round(rect.x + rect.width) - Math.round(rect.x), height: Math.round(rect.y + rect.height) - Math.round(rect.y) };
      this.surfaces.scissored(snapped, () => this.drawChildren(layer, m));
      return;
    }
    const box = this.surfaceBox(boundsOf(m, b));
    if (!box) return;
    this.surfaces.within(box, { localToParent: m, rect: b, mask: Mask.roundedRect, maskSize: [b.width, b.height], maskRadius: radius }, () =>
      this.drawChildren(layer, multiply(translate(-box.x, -box.y), m)),
    );
  }

  // MARK: Kinds

  private drawContent(layer: Layer, m: Affine, opacity: number): void {
    switch (layer.kind) {
      case Kind.screen:
        this.shape(layer, m, { fill: premultiply(layer.fill, opacity) });
        this.drawChildrenClipped(layer, m);
        break;
      case Kind.view:
        this.drawView(layer, m, opacity);
        break;
      case Kind.ellipse:
        this.shape(layer, m, {
          ellipse: true,
          fill: premultiply(layer.fill),
          stroke: finite(layer.strokeWidth) > 0 ? premultiply(layer.stroke) : undefined,
          strokeCentered: true,
          shadow: true,
          opacity,
        });
        this.drawChildren(layer, m);
        break;
      case Kind.text:
        if (layer.text) this.raster(textViewRaster(layer, layer.text, scaleOf(m)), m, 0, 0, opacity);
        this.drawChildren(layer, m);
        break;
      case Kind.image:
        this.drawImage(layer, m, opacity);
        this.drawChildrenClipped(layer, m);
        break;
      case Kind.symbol:
        if (layer.symbol) this.drawSymbol(layer.symbol.name, layer.symbol.fontWeight, layer.fill, m, bounds(layer), opacity, true);
        this.drawChildren(layer, m);
        break;
      case Kind.camera: {
        this.shape(layer, m, { fill: premultiply(CAMERA_FILL, opacity) });
        const side = Math.min(layer.height * 0.25, 44);
        const glyph = { x: (layer.width - side) / 2, y: (layer.height - side) / 2, width: side, height: side };
        this.drawSymbol("camera.fill", 400, [0.45, 0.45, 0.45, 1], m, glyph, opacity, false);
        break;
      }
      case Kind.video:
        this.drawVideo(layer, m, opacity);
        break;
      case Kind.textField:
        this.drawField(layer, m, opacity);
        break;
      case Kind.component:
        // Only seen when the component's definition is missing.
        this.painter.drawShape({ matrix: m, rect: bounds(layer), width: layer.width, height: layer.height, fill: premultiply(COMPONENT_FILL, opacity) });
        this.drawChildren(layer, m);
        break;
    }
  }

  /** A view's shape pass: shadow, fill and stroke in one, as a leaf's are. */
  private shape(
    layer: Layer,
    m: Affine,
    o: { ellipse?: boolean; fill?: Premultiplied; stroke?: Premultiplied | undefined; strokeCentered?: boolean; shadow?: boolean; opacity?: number; radius?: number },
  ): void {
    const w = Math.max(finite(layer.width), 0);
    const h = Math.max(finite(layer.height), 0);
    const shadow = o.shadow === true && hasShadow(layer);
    const r = shadow || o.ellipse ? reach(layer) : 1;
    const radius = o.radius ?? cornerRadius(layer);
    this.painter.drawShape({
      matrix: m,
      rect: { x: -r, y: -r, width: w + r * 2, height: h + r * 2 },
      ellipse: o.ellipse ?? false,
      width: w,
      height: h,
      radius,
      fill: o.fill,
      stroke: o.stroke,
      strokeWidth: o.stroke ? Math.max(finite(layer.strokeWidth), 0) : 0,
      strokeCentered: o.strokeCentered ?? false,
      // Core Animation's shadow colour has no alpha; its opacity is the colour's.
      shadow: shadow ? premultiply(layer.shadow) : undefined,
      sigma: shadow ? shadowSigma(layer) : 0,
      shadowOffset: [finite(layer.shadowOffset[0]), finite(layer.shadowOffset[1])],
      // The native shadow path is CGPath(roundedRect:) with circular corners.
      shadowCorner: o.ellipse ? Math.min(w, h) / 2 : radius,
      opacity: o.opacity ?? 1,
    });
  }

  private drawView(layer: Layer, m: Affine, opacity: number): void {
    const stroke = finite(layer.strokeWidth) > 0 ? premultiply(layer.stroke) : undefined;
    if (layer.shader && this.drawShaderView(layer, m, stroke)) return;
    const blur = blurRadius(layer);
    const busy = drawsChildren(layer) || blur > 0 || layer.scene !== undefined || layer.drawing !== undefined;
    if (!busy) {
      this.shape(layer, m, { fill: premultiply(layer.fill), stroke, shadow: true, opacity });
      return;
    }
    if (blur > 0) {
      // Under the children: what is behind, blurred, with the fill over it.
      this.shape(layer, m, { shadow: true });
      this.drawBackdrop(layer, m, blur);
      this.shape(layer, m, { fill: premultiply(layer.fill) });
    } else {
      this.shape(layer, m, { fill: premultiply(layer.fill), shadow: true });
    }
    if (layer.scene !== undefined) this.drawSceneStill(layer, m);
    if (layer.drawing) this.drawDrawing(layer, m);
    if (layer.clips) this.drawChildrenClipped(layer, m);
    else this.drawChildren(layer, m);
    // A Core Animation border is drawn over the layer's sublayers.
    if (stroke) this.shape(layer, m, { stroke });
  }

  // MARK: Pictures

  /** Draws a raster (painted at `scaleOf(m)`) with its top-left at (x, y) in the layer. */
  private raster(raster: Raster | null, m: Affine, x: number, y: number, opacity: number, mask?: { size: readonly [number, number]; radius: number }): void {
    if (!raster) return;
    const texture = this.rasters.obtain(raster.key, raster.paint);
    if (!texture) return;
    this.texture(texture, m, { x, y, width: raster.width, height: raster.height }, opacity, mask, raster.scale);
  }

  /** Draws `texture` filling `rect` (layer points), painted at `pxPerPoint` when it was
   * made to measure (so only its used part is drawn), else stretched over `rect`. */
  private texture(texture: Texture, m: Affine, rect: Rect, opacity: number, mask?: { size: readonly [number, number]; radius: number; ellipse?: boolean }, pxPerPoint?: number): void {
    const usedW = pxPerPoint ? Math.min(rect.width * pxPerPoint, texture.width) : texture.width;
    const usedH = pxPerPoint ? Math.min(rect.height * pxPerPoint, texture.height) : texture.height;
    const uv = multiply(scale(usedW / texture.width / rect.width, usedH / texture.height / rect.height), translate(-rect.x, -rect.y));
    this.painter.drawTexture({
      texture: texture.texture,
      matrix: m,
      rect,
      uvMatrix: uv,
      uvClamp: [0, 0, usedW / texture.width, usedH / texture.height],
      opacity,
      mask: mask ? (mask.ellipse ? Mask.ellipse : Mask.roundedRect) : Mask.none,
      maskSize: mask?.size ?? [0, 0],
      maskRadius: mask?.radius ?? 0,
    });
  }

  /** A picture over the layer, aspect-filled or fitted, cut to its rounded rectangle. */
  private picture(texture: Texture, layer: Layer, m: Affine, fit: boolean, opacity: number): void {
    const b = bounds(layer);
    if (!(b.width > 0 && b.height > 0 && texture.width > 0 && texture.height > 0)) return;
    const s = fit ? Math.min(b.width / texture.width, b.height / texture.height) : Math.max(b.width / texture.width, b.height / texture.height);
    const dw = texture.width * s;
    const dh = texture.height * s;
    const shown = { x: (b.width - dw) / 2, y: (b.height - dh) / 2, width: dw, height: dh };
    const rect = fit ? shown : b;
    this.painter.drawTexture({
      texture: texture.texture,
      matrix: m,
      rect,
      uvMatrix: multiply(scale(1 / dw, 1 / dh), translate(-shown.x, -shown.y)),
      opacity,
      mask: Mask.roundedRect,
      maskSize: [b.width, b.height],
      maskRadius: cornerRadius(layer),
    });
  }

  private drawImage(layer: Layer, m: Affine, opacity: number): void {
    const name = layer.image ?? "";
    const source = name === "" ? null : (this.providers.image?.(name) ?? null);
    const texture = source ? this.sources.texture(source) : null;
    if (texture) {
      this.picture(texture, layer, m, false, opacity);
      return;
    }
    // Grey says there is no picture; one on its way leaves what is behind it showing.
    const pending = name.startsWith("fetched:") || name.startsWith("ai:") || name.startsWith("capture:");
    if (!pending) this.shape(layer, m, { fill: premultiply(GREY_09, opacity) });
  }

  private drawVideo(layer: Layer, m: Affine, opacity: number): void {
    this.shape(layer, m, { fill: premultiply(layer.fill, opacity) });
    const part = layer.video;
    const element = part && part.name !== "" ? (this.providers.video?.(part.name, layer.key) ?? null) : null;
    if (part && element) {
      this.video.follow(element, part);
      if (element.readyState >= 2 && element.videoWidth > 0) {
        const texture = this.sources.texture(element, this.video.version(element));
        if (texture) {
          this.picture(texture, layer, m, part.fit, opacity);
          return;
        }
      }
    }
    const side = Math.min(layer.height * 0.25, 44);
    const glyph = { x: (layer.width - side) / 2, y: (layer.height - side) / 2, width: side, height: side };
    this.drawSymbol("play.rectangle.fill", 400, [0.5, 0.5, 0.5, 1], m, glyph, opacity, false);
  }

  /** An icon fitted into `rect`; with nothing to draw, a placeholder when `placeholder`. */
  private drawSymbol(value: string, weight: number, color: RGBA, m: Affine, rect: Rect, opacity: number, placeholder: boolean): void {
    if (!(rect.width > 0 && rect.height > 0)) return;
    const s = rasterScale(rect.width, rect.height, scaleOf(m));
    const pw = Math.max(Math.ceil(rect.width * s), 1);
    const ph = Math.max(Math.ceil(rect.height * s), 1);
    const icon = parseIconName(value);
    let glyph = null;
    let filled = false;
    let box: [number, number, number, number] | null = null;
    if (icon?.set === "sf") {
      const substitute = this.providers.substituteSymbol?.(icon.name) ?? null;
      if (substitute) {
        glyph = this.providers.icons?.(substitute.name, weight) ?? null;
        filled = substitute.filled;
        // An SF Symbol is drawn at 0.8 of its frame's height (`symbolImage`): its ink fills
        // about that much. The stand-in's ink is fitted to it, not its box with its margins.
        const ink = glyph ? inkBox(`${substitute.name}|${Math.round(finite(weight, 400))}|${filled}`, glyph, filled) : null;
        if (ink) box = [ink[0] - ink[2] * SF_INK_MARGIN, ink[1] - ink[3] * SF_INK_MARGIN, ink[2] * (1 + 2 * SF_INK_MARGIN), ink[3] * (1 + 2 * SF_INK_MARGIN)];
      }
    } else if (icon) {
      glyph = this.providers.icons?.(value, weight) ?? null;
    }
    if (!glyph && !placeholder) return;
    const key = ["S", value, Math.round(finite(weight, 400)), colorKey(color), pw, ph, glyph ? 1 : 0].join("|");
    const texture = this.rasters.obtain(key, () => (glyph ? paintGlyph(glyph, pw, ph, color, box ? { filled, box } : { filled }) : paintPlaceholder(pw, ph, color)));
    if (texture) this.texture(texture, m, rect, opacity, undefined, s);
  }

  private drawSceneStill(layer: Layer, m: Affine): void {
    // [scene] The scene drawn in 3D, cut to the view's rounded rectangle as the Mac's is.
    const drawn = this.providers.scene?.(this.painter.gl, layer, scaleOf(m)) ?? null;
    if (drawn) {
      const b = bounds(layer);
      this.texture(drawn, m, b, 1, { size: [b.width, b.height], radius: cornerRadius(layer) }, drawn.scale);
      return;
    }
    const still = this.providers.sceneStill?.(layer.key) ?? null;
    const texture = still ? this.sources.texture(still) : null;
    if (texture) this.picture(texture, layer, m, false, 1);
  }

  private drawDrawing(layer: Layer, m: Affine): void {
    const drawing = layer.drawing;
    if (!drawing || drawing.json === "") return;
    const b = bounds(layer);
    if (!(b.width > 0 && b.height > 0)) return;
    const s = rasterScale(b.width, b.height, scaleOf(m));
    const key = ["D", layer.key, drawing.stamp, b.width.toFixed(2), b.height.toFixed(2), s.toFixed(3)].join("|");
    const texture = this.rasters.obtain(key, () => {
      const scratch = scratchContext(b.width * s, b.height * s);
      if (!scratch) return null;
      scratch.context.scale(s, s);
      replayDrawing(scratch.context, drawing.json, (name) => {
        const picture = this.providers.image?.(name) ?? null;
        return picture && !(typeof ImageData !== "undefined" && picture instanceof ImageData) ? (picture as CanvasImageSource) : null;
      });
      return scratch.canvas;
    });
    if (texture) this.texture(texture, m, b, 1, { size: [b.width, b.height], radius: cornerRadius(layer) }, s);
  }

  // MARK: Text fields

  private drawField(layer: Layer, m: Affine, opacity: number): void {
    const stroke = finite(layer.strokeWidth) > 0 ? premultiply(layer.stroke) : undefined;
    this.shape(layer, m, { fill: premultiply(layer.fill, opacity) });
    const part = layer.text;
    if (part) {
      const field = fieldLayout(layer, part);
      this.raster(fieldRaster(layer, part, field, scaleOf(m)), m, field.padding, 0, opacity);
      if (layer.isEditing) {
        this.editingSeen.add(layer.key);
        let since = this.editingSince.get(layer.key);
        if (since === undefined) {
          since = this.state.now;
          this.editingSince.set(layer.key, since);
        }
        const phase = ((this.state.now - since) % BLINK_PERIOD_MS) / BLINK_PERIOD_MS;
        const on = phase < BLINK_ON;
        const untilChange = ((on ? BLINK_ON : 1) - phase) * BLINK_PERIOD_MS;
        this.state.nextBlink = Math.min(this.state.nextBlink ?? Infinity, Math.max(untilChange, 1));
        if (on && field.lineHeight > 0) {
          this.painter.drawShape({
            matrix: multiply(m, translate(field.caretX, field.lineY)),
            rect: { x: -1, y: -1, width: 4, height: field.lineHeight + 2 },
            width: 2,
            height: field.lineHeight,
            radius: 1,
            fill: premultiply(CARET, opacity),
          });
        }
      }
    }
    if (stroke) this.shape(layer, m, { stroke: [stroke[0] * opacity, stroke[1] * opacity, stroke[2] * opacity, stroke[3] * opacity] });
  }

  // MARK: What is behind

  /** What is behind a view, blurred with sigma = radius / 2 points, cut to its shape
   * (`LayerRenderer.drawBackdrop`). */
  private drawBackdrop(layer: Layer, m: Affine, radius: number): void {
    const top = this.surfaces.top;
    if (top.isolated) return;
    const toScreen = multiply(translate(top.originX, top.originY), m);
    const pxPerPoint = scaleOf(toScreen);
    const screen = this.surfaces.screen.clip;
    const area = intersect(boundsOf(toScreen, bounds(layer)), screen);
    if (!area) return;
    const margin = Math.ceil(radius * 2 * pxPerPoint);
    const region = intersect(roundOut({ x: area.x - margin, y: area.y - margin, width: area.width + margin * 2, height: area.height + margin * 2 }), screen);
    if (!region) return;
    const behind = this.surfaces.behind(region);
    if (!behind) return;
    const sigma = (radius / 2) * pxPerPoint;
    // Half the pixels are plenty for something blurred (as natively), fewer for a wide blur.
    let halvings = radius >= 4 ? 1 : 0;
    while (sigma / 2 ** halvings > 12 && halvings < 6) halvings++;
    const blurred = this.painter.blur(this.pool, behind, region.width, region.height, sigma, halvings);
    this.pool.release(behind);
    this.surfaces.rebind();
    const t = blurred.target;
    const b = bounds(layer);
    this.painter.drawTexture({
      texture: t.texture,
      matrix: m,
      rect: b,
      uvMatrix: multiply(scale(1 / (blurred.factor * t.width), 1 / (blurred.factor * t.height)), multiply(translate(-region.x, -region.y), toScreen)),
      uvClamp: [0.5 / t.width, 0.5 / t.height, (blurred.width - 0.5) / t.width, (blurred.height - 0.5) / t.height],
      mask: Mask.roundedRect,
      maskSize: [b.width, b.height],
      maskRadius: cornerRadius(layer),
    });
    this.pool.release(t);
  }

  /**
   * A shader view (Web/SHADERS.md): its fill and children drawn into `u_content`, what is
   * behind it (its frame and 32 points around) into `u_behind` when it reads it, both the
   * GL way up and exactly the size the shader samples; the program's output then goes over
   * the view with the shadow under it and the border over it. False when there is no
   * program for its source: it is then drawn as a plain view, as with no Metal.
   */
  private drawShaderView(layer: Layer, m: Affine, stroke: Premultiplied | undefined): boolean {
    const shader = layer.shader;
    if (!shader) return false;
    const program = this.shaders.program(shader.source, this.providers.shader);
    if (!program) return false;
    const b = bounds(layer);
    if (!(b.width > 0 && b.height > 0)) return true;
    // ShaderSurface.limit: at most 4096 pixels a side.
    const s = rasterScale(b.width, b.height, scaleOf(m), 4096);
    const pw = Math.max(Math.ceil(b.width * s), 1);
    const ph = Math.max(Math.ceil(b.height * s), 1);
    this.shape(layer, m, { shadow: true });

    const behind = program.translation.readsBehind ? this.behindPicture(layer, m) : null;
    const content = program.translation.readsContent
      ? this.surfaces.isolated(
          pw,
          ph,
          () => {
            const inner = scale(pw / b.width, ph / b.height);
            this.painter.drawShape({ matrix: inner, rect: b, width: b.width, height: b.height, fill: premultiply(layer.fill) });
            this.drawChildren(layer, inner);
          },
          { exact: true, glUp: true },
        )
      : null;
    const output = this.surfaces.isolated(
      pw,
      ph,
      () => {
        this.shaders.run(this.painter, program, {
          size: [b.width, b.height],
          pixels: [pw, ph],
          content,
          behind,
          margin: BEHIND_MARGIN,
          time: shader.time,
          values: shader.values,
        });
      },
      { exact: true, glUp: true },
    );
    if (content) this.pool.release(content);
    if (behind) this.pool.release(behind);
    // The output is the GL way up: the view's top is its last row. It is cut to the view's
    // corners, as the layer showing it natively is (`ShaderSurface.display`).
    this.painter.drawTexture({
      texture: output.texture,
      matrix: m,
      rect: b,
      uvMatrix: [pw / b.width / output.width, 0, 0, -ph / b.height / output.height, 0, ph / output.height],
      uvClamp: [0, 0, pw / output.width, ph / output.height],
      mask: Mask.roundedRect,
      maskSize: [b.width, b.height],
      maskRadius: cornerRadius(layer),
    });
    this.pool.release(output);
    if (stroke) this.shape(layer, m, { stroke });
    return true;
  }

  /** What is behind a shader view over its frame and `BEHIND_MARGIN` points around, in the
   * view's own axes, the GL way up, at no more than a pixel a point (as natively:
   * `LayerRenderer.behindScale`). Null inside another shader view. */
  private behindPicture(layer: Layer, m: Affine): ReturnType<TargetPool["acquire"]> | null {
    const top = this.surfaces.top;
    if (top.isolated) return null;
    const b = bounds(layer);
    const margin = BEHIND_MARGIN;
    const toScreen = multiply(translate(top.originX, top.originY), m);
    const area = { x: -margin, y: -margin, width: b.width + margin * 2, height: b.height + margin * 2 };
    const region = roundOut(boundsOf(toScreen, area));
    const screenPicture = this.surfaces.behind(region);
    if (!screenPicture) return null;
    const s = Math.min(scaleOf(toScreen), 1);
    const pw = Math.max(Math.ceil(area.width * s), 1);
    const ph = Math.max(Math.ceil(area.height * s), 1);
    const picture = this.surfaces.isolated(
      pw,
      ph,
      () => {
        this.painter.drawTexture({
          texture: screenPicture.texture,
          matrix: multiply(scale(pw / area.width, ph / area.height), translate(margin, margin)),
          rect: area,
          uvMatrix: multiply(scale(1 / screenPicture.width, 1 / screenPicture.height), multiply(translate(-region.x, -region.y), toScreen)),
          uvClamp: [0, 0, region.width / screenPicture.width, region.height / screenPicture.height],
        });
      },
      { exact: true, glUp: true },
    );
    this.pool.release(screenPicture);
    return picture;
  }
}
