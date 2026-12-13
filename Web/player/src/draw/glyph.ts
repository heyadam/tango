// Icons as pictures: a vector glyph fitted into a box, centred, in one colour
// (`VectorGlyph.image` in Sources/PaperEngine/IconsCoreGraphics.swift).

import type { IconGlyph } from "../providers.ts";
import { cssColor, scratchContext } from "./canvas.ts";

export function glyphBox(glyph: IconGlyph): [number, number, number, number] {
  const box = glyph.viewBox;
  if (typeof box === "number") return [0, 0, box, box];
  return [box[0], box[1], box[2], box[3]];
}

/**
 * Paints `glyph` into `width` × `height` pixels, its box (or `box`, in the glyph's units)
 * fitted and centred.
 */
export function paintGlyph(glyph: IconGlyph, width: number, height: number, color: readonly number[], options: { filled?: boolean; box?: readonly [number, number, number, number] } = {}): TexImageSource | null {
  const [minX, minY, w, h] = options.box ?? glyphBox(glyph);
  if (!(w > 0 && h > 0 && width >= 1 && height >= 1)) return null;
  const scratch = scratchContext(width, height);
  if (!scratch) return null;
  const c = scratch.context;
  const fit = Math.min(width / w, height / h);
  c.translate((width - w * fit) / 2, (height - h * fit) / 2);
  c.scale(fit, fit);
  c.translate(-minX, -minY);
  trace(c, glyph, cssColor(color), options.filled === true);
  return scratch.canvas;
}

function trace(c: CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D, glyph: IconGlyph, css: string, filled: boolean): void {
  c.fillStyle = css;
  c.strokeStyle = css;
  for (const d of glyph.fills ?? []) c.fill(new Path2D(d));
  if (glyph.filled === true || filled) for (const d of glyph.paths) c.fill(new Path2D(d));
  if (glyph.filled !== true) {
    const lineWidth = glyph.lineWidth ?? 2;
    if (lineWidth > 0) {
      c.lineWidth = lineWidth;
      c.lineCap = "round";
      c.lineJoin = "round";
      for (const d of glyph.paths) c.stroke(new Path2D(d));
    }
  }
}

const INK_PIXELS = 128;
const inks = new Map<string, [number, number, number, number] | null>();
let ink: CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D | null = null;

/** A canvas of its own for reading pixels back, so the one pictures are painted in stays on the GPU. */
function inkContext(): CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D | null {
  if (ink) return ink;
  if (typeof OffscreenCanvas !== "undefined") ink = new OffscreenCanvas(INK_PIXELS, INK_PIXELS).getContext("2d", { willReadFrequently: true });
  else if (typeof document !== "undefined") {
    const canvas = document.createElement("canvas");
    canvas.width = INK_PIXELS;
    canvas.height = INK_PIXELS;
    ink = canvas.getContext("2d", { willReadFrequently: true });
  }
  return ink;
}

/**
 * The part of a glyph's box its strokes and fills reach, in its units, found by painting
 * it once: an SF Symbol's picture is its ink, so an icon standing in for one is fitted
 * by its ink, not by its box (a chevron in a narrow frame would otherwise be tiny).
 */
export function inkBox(key: string, glyph: IconGlyph, filled: boolean): [number, number, number, number] | null {
  if (inks.has(key)) return inks.get(key) ?? null;
  const [minX, minY, w, h] = glyphBox(glyph);
  let found: [number, number, number, number] | null = null;
  const c = w > 0 && h > 0 ? inkContext() : null;
  if (c) {
    c.setTransform(1, 0, 0, 1, 0, 0);
    c.clearRect(0, 0, INK_PIXELS, INK_PIXELS);
    const fit = INK_PIXELS / Math.max(w, h);
    c.scale(fit, fit);
    c.translate(-minX, -minY);
    trace(c, glyph, "#000", filled);
    const pixels = c.getImageData(0, 0, INK_PIXELS, INK_PIXELS).data;
    let x0 = INK_PIXELS, y0 = INK_PIXELS, x1 = -1, y1 = -1;
    for (let y = 0; y < INK_PIXELS; y++) {
      for (let x = 0; x < INK_PIXELS; x++) {
        if (pixels[(y * INK_PIXELS + x) * 4 + 3]! > 8) {
          x0 = Math.min(x0, x);
          y0 = Math.min(y0, y);
          x1 = Math.max(x1, x);
          y1 = Math.max(y1, y);
        }
      }
    }
    if (x1 >= x0 && y1 >= y0) found = [minX + x0 / fit, minY + y0 / fit, (x1 - x0 + 1) / fit, (y1 - y0 + 1) / fit];
  }
  if (inks.size > 512) inks.clear();
  inks.set(key, found);
  return found;
}

/** What a Symbol view shows when no icon could be found: a soft rounded square. */
export function paintPlaceholder(width: number, height: number, color: readonly number[]): TexImageSource | null {
  const scratch = scratchContext(width, height);
  if (!scratch) return null;
  const c = scratch.context;
  const side = Math.min(width, height) * 0.7;
  const x = (width - side) / 2;
  const y = (height - side) / 2;
  c.fillStyle = cssColor([color[0] ?? 0, color[1] ?? 0, color[2] ?? 0, (color[3] ?? 1) * 0.25]);
  c.beginPath();
  c.roundRect(x, y, side, side, side * 0.22);
  c.fill();
  return scratch.canvas;
}
