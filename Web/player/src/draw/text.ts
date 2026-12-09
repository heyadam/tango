// Text views and text fields painted with Canvas 2D, laid out by the same `layoutText`
// the engine measures with, placed as a CATextLayer places them: lines from the top of
// the frame, each `lineHeight` below the last, the first baseline at the font's ascent.

import type { Layer, TextPart } from "../frame.ts";
import { cssFont, layoutText, textBackend, truncateEnd } from "../text.ts";
import { colorKey, cssColor, scratchContext } from "./canvas.ts";

export interface Raster {
  key: string;
  /** Pixels per point it is painted at. */
  scale: number;
  /** Its size in points. */
  width: number;
  height: number;
  paint: () => TexImageSource | null;
}

/** Pictures are capped so a huge view cannot ask for more than the GPU holds. */
export function rasterScale(width: number, height: number, scale: number, most = 4096): number {
  const largest = Math.max(width, height) * scale;
  return largest > most ? (scale * most) / largest : scale;
}

export function textViewRaster(layer: Layer, part: TextPart, scale: number): Raster | null {
  const width = layer.width;
  const height = layer.height;
  if (!(width > 0 && height > 0)) return null;
  const s = rasterScale(width, height, scale);
  const font = cssFont({ family: part.fontFamily, size: part.fontSize, weight: part.fontWeight, italic: part.italic });
  const wraps = !part.singleLine && !part.autoWidth;
  const truncates = part.singleLine && !part.autoWidth;
  const key = ["T", part.text, font, colorKey(part.color), part.alignment, wraps ? 1 : 0, truncates ? 1 : 0, width.toFixed(2), height.toFixed(2), s.toFixed(3)].join("\u0001");
  return {
    key,
    scale: s,
    width,
    height,
    paint: () => {
      const backend = textBackend();
      const layout = layoutText(part.text, font, wraps ? width : null, backend);
      const scratch = scratchContext(width * s, height * s);
      if (!scratch) return null;
      const c = scratch.context;
      c.scale(s, s);
      c.font = font;
      c.fillStyle = cssColor(part.color);
      layout.lines.forEach((raw, index) => {
        const line = truncates ? truncateEnd(raw, font, width, backend) : raw;
        const lineWidth = backend.width(line, font);
        const x = part.alignment === 1 ? (width - lineWidth) / 2 : part.alignment === 2 ? width - lineWidth : 0;
        c.fillText(line, x, layout.ascent + index * layout.lineHeight);
      });
      return scratch.canvas;
    },
  };
}

/** Where a text field's line and caret go (`LayerRenderer.applyField`). */
export interface FieldLayout {
  padding: number;
  available: number;
  start: number;
  lineY: number;
  lineHeight: number;
  shown: string;
  placeholder: boolean;
  textWidth: number;
  caretX: number;
}

/** A text field's padding: not in the frame, so the default every text field starts with. */
export const FIELD_PADDING = 12;

export function fieldLayout(layer: Layer, part: TextPart): FieldLayout {
  const width = Math.max(layer.width, 0);
  const height = Math.max(layer.height, 0);
  const font = cssFont({ family: part.fontFamily, size: part.fontSize, weight: part.fontWeight, italic: part.italic });
  const backend = textBackend();
  const typed = part.text;
  const shown = typed === "" ? part.placeholder : typed;
  const { ascent, descent } = backend.metrics(font);
  const lineHeight = Math.max(Math.ceil(ascent + descent - 1e-6), 0);
  const textWidth = Math.max(Math.ceil(backend.width(shown, font) - 1e-6), 0);
  const typedWidth = typed === "" ? 0 : textWidth;
  const padding = Math.max(Math.min(FIELD_PADDING, width / 2), 0);
  const available = Math.max(width - padding * 2, 0);
  let start = 0;
  if (part.alignment === 1) start = (available - textWidth) / 2;
  else if (part.alignment === 2) start = available - textWidth;
  // Text longer than the field keeps its end, where the typing happens, in view.
  if (layer.isEditing && typedWidth > available - 2) start = available - typedWidth - 2;
  if (!layer.isEditing) start = Math.max(start, 0);
  const lineY = Math.round((height - lineHeight) / 2);
  const caretStart = typed === "" ? Math.max(start, 0) + (part.alignment === 1 ? textWidth / 2 : 0) : start + typedWidth;
  return {
    padding,
    available,
    start,
    lineY,
    lineHeight,
    shown,
    placeholder: typed === "",
    textWidth,
    caretX: padding + Math.min(Math.max(caretStart, 0), available),
  };
}

/** The field's line, painted into the clipped strip inside its padding. */
export function fieldRaster(layer: Layer, part: TextPart, field: FieldLayout, scale: number): Raster | null {
  const width = field.available;
  const height = layer.height;
  if (!(width > 0 && height > 0) || field.shown === "") return null;
  const s = rasterScale(width, height, scale);
  const font = cssFont({ family: part.fontFamily, size: part.fontSize, weight: part.fontWeight, italic: part.italic });
  const color: [number, number, number, number] = [part.color[0], part.color[1], part.color[2], part.color[3] * (field.placeholder ? 0.3 : 1)];
  const truncates = !layer.isEditing;
  const key = ["F", field.shown, font, colorKey(color), field.start.toFixed(2), field.lineY, truncates ? 1 : 0, width.toFixed(2), height.toFixed(2), s.toFixed(3)].join("\u0001");
  return {
    key,
    scale: s,
    width,
    height,
    paint: () => {
      const backend = textBackend();
      const scratch = scratchContext(width * s, height * s);
      if (!scratch) return null;
      const c = scratch.context;
      c.scale(s, s);
      c.font = font;
      c.fillStyle = cssColor(color);
      const room = Math.max(Math.min(field.textWidth + 2, width - field.start), 0);
      const line = truncates ? truncateEnd(field.shown, font, room, backend) : field.shown;
      c.fillText(line, field.start, field.lineY + backend.metrics(font).ascent);
      return scratch.canvas;
    },
  };
}
