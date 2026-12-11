// One line-breaking routine for both what the engine measures during layout and what the
// renderer draws, so a text is drawn in exactly the room it was given. It mirrors the
// native `TextMeasurer` (Sources/PaperEngine/Layout.swift): empty text measures as " ",
// sizes are rounded up, the width is the widest line, the height is lines × line height,
// and the line height is the font's ascent + descent (+ leading, which the browser does
// not report and system fonts set to 0).

const SYSTEM_STACK = 'system-ui, -apple-system, "Inter", sans-serif';

/** The families a document's own font files were registered for, by their name in lower
 * case, to the private name the page registered them under (`ownFontFamily`). */
const ownFamilies = new Map<string, string>();

/** The private family name a document's own font is registered under, which only the
 * player's text asks for: the page's CSS never names it, so no document can restyle the
 * page around the player, or stand in for a family the page uses. */
export function ownFontFamily(family: string): string {
  return `tango-${family.trim().replace(/[^\p{L}\p{N} _-]/gu, "")}`;
}

/** Tells text that `family` is set in the font the document carries, under `ownFontFamily`. */
export function useOwnFontFamily(family: string): void {
  ownFamilies.set(family.trim().toLowerCase(), ownFontFamily(family));
}

/** The CSS font-family list for a document's family name. */
export function cssFontFamily(family: string): string {
  const name = family.trim();
  switch (name.toLowerCase()) {
    case "":
    case "sf pro":
    case "sf pro text":
    case "sf pro display":
    case "system":
      return SYSTEM_STACK;
    case "sf pro rounded":
      return `ui-rounded, ${SYSTEM_STACK}`;
    case "new york":
      return "ui-serif, Georgia, serif";
    case "sf mono":
      return "ui-monospace, Menlo, monospace";
    default: {
      const own = ownFamilies.get(name.toLowerCase());
      if (own) return `"${own}", ${SYSTEM_STACK}`;
      return `"${name.replace(/["\\]/g, "")}", ${SYSTEM_STACK}`;
    }
  }
}

export interface FontSpec {
  family: string;
  size: number;
  weight: number;
  italic: boolean;
}

/** The native renderer clamps sizes to `FontBook.sizes`; 1...2000 is what it allows. */
export function clampFontSize(size: number): number {
  return Number.isFinite(size) ? Math.min(Math.max(size, 1), 2000) : 17;
}

/** Weights snap to the nine steps the native renderer draws with (100 ... 900). */
export function snapWeight(weight: number): number {
  if (!Number.isFinite(weight)) return 400;
  return Math.min(Math.max(Math.round(weight / 100) * 100, 100), 900);
}

export function cssFont(spec: FontSpec): string {
  return `${spec.italic ? "italic " : ""}${snapWeight(spec.weight)} ${clampFontSize(spec.size)}px ${cssFontFamily(spec.family)}`;
}

/** What layout needs from a font engine: a string's advance and the font's vertical metrics. */
export interface TextMeasurerBackend {
  width(text: string, font: string): number;
  metrics(font: string): { ascent: number; descent: number };
}

export interface TextLayout {
  lines: string[];
  /** Each line's advance, in points, unrounded. */
  lineWidths: number[];
  /** Rounded up, as the engine is told. */
  width: number;
  height: number;
  lineHeight: number;
  ascent: number;
}

const segmenters = new Map<string, Intl.Segmenter>();
function segmenter(granularity: "word" | "grapheme"): Intl.Segmenter {
  let made = segmenters.get(granularity);
  if (!made) {
    made = new Intl.Segmenter(undefined, { granularity });
    segmenters.set(granularity, made);
  }
  return made;
}

/** Scripts written without spaces, where a line may break between any two words. */
const CLOSE_SCRIPT = /[\u1100-\u11ff\u2e80-\u9fff\uac00-\ud7af\uf900-\ufaff\uff00-\uffef]/u;

/** Pieces of a paragraph that a line may break after: a word with the spaces after it. */
export function breakPieces(paragraph: string): string[] {
  const pieces: string[] = [];
  let current = "";
  let endsWithSpace = false;
  let lastClose = false;
  for (const { segment } of segmenter("word").segment(paragraph)) {
    const space = /^\s+$/u.test(segment);
    const close = CLOSE_SCRIPT.test(segment);
    if (current !== "" && !space && (endsWithSpace || close || lastClose)) {
      pieces.push(current);
      current = "";
    }
    current += segment;
    endsWithSpace = space;
    if (!space) lastClose = close;
  }
  if (current !== "" || pieces.length === 0) pieces.push(current);
  return pieces;
}

function graphemes(text: string): string[] {
  return Array.from(segmenter("grapheme").segment(text), (s) => s.segment);
}

/** Lines are measured without the spaces they end in, as Core Text does when wrapping. */
function trimEnd(line: string): string {
  return line.replace(/\s+$/u, "");
}

/**
 * Breaks `text` into lines no wider than `maxWidth` (null: only at hard newlines) and
 * measures them. Breaks at spaces, between words of scripts without spaces, and inside a
 * word that is wider than a line by itself.
 */
export function layoutText(text: string, font: string, maxWidth: number | null, backend: TextMeasurerBackend): TextLayout {
  const source = text === "" ? " " : text;
  const { ascent, descent } = backend.metrics(font);
  const lineHeight = ascent + descent;
  const limit = maxWidth === null || !Number.isFinite(maxWidth) ? null : Math.max(maxWidth, 1);
  const fits = (s: string): boolean => limit === null || backend.width(trimEnd(s), font) <= limit + 0.01;

  const lines: string[] = [];
  for (const paragraph of source.split(/\r\n|[\n\r\u2028\u2029]/u)) {
    if (limit === null) {
      lines.push(paragraph);
      continue;
    }
    let line = "";
    for (const piece of breakPieces(paragraph)) {
      if (fits(line + piece)) {
        line += piece;
        continue;
      }
      if (line !== "") {
        lines.push(trimEnd(line));
        line = "";
      }
      if (fits(piece)) {
        line = piece;
        continue;
      }
      // A word wider than the line: broken between its characters.
      for (const g of graphemes(piece)) {
        if (line !== "" && !fits(line + g)) {
          lines.push(trimEnd(line));
          line = "";
        }
        line += g;
      }
    }
    lines.push(trimEnd(line));
  }
  const lineWidths = lines.map((line) => backend.width(line, font));
  const widest = lineWidths.reduce((a, b) => Math.max(a, b), 0);
  return {
    lines,
    lineWidths,
    width: Math.ceil(widest - 1e-6),
    height: Math.ceil(lines.length * lineHeight - 1e-6),
    lineHeight,
    ascent,
  };
}

/** The text cut to fit `maxWidth` on one line, ending in an ellipsis when it was cut. */
export function truncateEnd(line: string, font: string, maxWidth: number, backend: TextMeasurerBackend): string {
  if (backend.width(line, font) <= maxWidth + 0.01) return line;
  const parts = graphemes(line);
  // Binary search on how many characters stay.
  let low = 0;
  let high = parts.length;
  while (low < high) {
    const mid = Math.ceil((low + high) / 2);
    const candidate = trimEnd(parts.slice(0, mid).join("")) + "…";
    if (backend.width(candidate, font) <= maxWidth + 0.01) low = mid;
    else high = mid - 1;
  }
  return low === 0 ? "…" : trimEnd(parts.slice(0, low).join("")) + "…";
}

// MARK: The browser's measurer

/** The size vertical metrics are read at, so a browser's rounding to pixels is negligible. */
const METRICS_SIZE = 1000;

type Context2D = CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D;

/** Measures with a Canvas 2D context. Widths are cached: layout asks every frame. */
export class CanvasTextBackend implements TextMeasurerBackend {
  private readonly context: Context2D;
  private font = "";
  private readonly widths = new Map<string, number>();
  private readonly vertical = new Map<string, { ascent: number; descent: number }>();
  private static readonly mostWidths = 8192;

  constructor(context: Context2D) {
    this.context = context;
  }

  private use(font: string): void {
    if (this.font !== font) {
      this.context.font = font;
      this.font = font;
    }
  }

  width(text: string, font: string): number {
    const key = font + "\u0000" + text;
    const known = this.widths.get(key);
    if (known !== undefined) return known;
    this.use(font);
    const width = this.context.measureText(text).width;
    if (this.widths.size >= CanvasTextBackend.mostWidths) this.widths.clear();
    this.widths.set(key, width);
    return width;
  }

  metrics(font: string): { ascent: number; descent: number } {
    const known = this.vertical.get(font);
    if (known) return known;
    const size = Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 17);
    // Browsers round the font's box to whole pixels (Chrome gives 16 and 4 for 17px SF,
    // where Core Text gives 16.44 and 3.59), which puts every line a pixel off. Measured at
    // 1000px the rounding is lost in the size, and the ratio scales back down.
    this.use(font.replace(/(\d+(?:\.\d+)?)px/, `${METRICS_SIZE}px`));
    const m = this.context.measureText("Hg");
    const ascent = Number.isFinite(m.fontBoundingBoxAscent) ? (m.fontBoundingBoxAscent / METRICS_SIZE) * size : size * 0.95;
    const descent = Number.isFinite(m.fontBoundingBoxDescent) ? (m.fontBoundingBoxDescent / METRICS_SIZE) * size : size * 0.24;
    const result = { ascent, descent };
    this.vertical.set(font, result);
    return result;
  }

  /** Forget measured widths: a web font arrived and changes them. */
  clear(): void {
    this.widths.clear();
    this.vertical.clear();
  }
}

/** With no canvas (Node), a guess from the size of the type, as the native fallback does. */
export class GuessTextBackend implements TextMeasurerBackend {
  width(text: string, font: string): number {
    const size = Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 17);
    return Array.from(text).length * size * 0.5;
  }
  metrics(font: string): { ascent: number; descent: number } {
    const size = Number(/(\d+(?:\.\d+)?)px/.exec(font)?.[1] ?? 17);
    return { ascent: size * 0.95, descent: size * 0.25 };
  }
}

let shared: TextMeasurerBackend | null = null;

/** The measurer drawing and layout share. A canvas where there is one, a guess otherwise. */
export function textBackend(): TextMeasurerBackend {
  if (shared) return shared;
  let context: Context2D | null = null;
  if (typeof OffscreenCanvas !== "undefined") context = new OffscreenCanvas(1, 1).getContext("2d");
  else if (typeof document !== "undefined") context = document.createElement("canvas").getContext("2d");
  shared = context ? new CanvasTextBackend(context) : new GuessTextBackend();
  return shared;
}

/** Replaces the shared measurer (tests, or a host with its own font engine). */
export function setTextBackend(backend: TextMeasurerBackend | null): void {
  shared = backend;
}

/**
 * What the engine calls during layout, synchronously: the size `text` takes, wrapped at
 * `maxWidth` (null: not wrapped). Agrees with what the renderer draws.
 */
export function measureText(
  text: string,
  fontSize: number,
  weight: number,
  family: string,
  italic: boolean,
  maxWidth: number | null,
): { width: number; height: number } {
  const font = cssFont({ family, size: fontSize, weight, italic });
  const layout = layoutText(text, font, maxWidth, textBackend());
  return { width: layout.width, height: layout.height };
}
