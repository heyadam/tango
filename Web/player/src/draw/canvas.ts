// A scratch Canvas 2D that text, icons and drawings are painted into before they become
// textures. One is reused: each picture is uploaded as soon as it is painted.

export type Canvas2D = OffscreenCanvasRenderingContext2D | CanvasRenderingContext2D;

let scratch: { canvas: OffscreenCanvas | HTMLCanvasElement; context: Canvas2D } | null = null;

/** The scratch context, cleared, sized to `width` × `height` pixels, identity transform. */
export function scratchContext(width: number, height: number): { canvas: OffscreenCanvas | HTMLCanvasElement; context: Canvas2D } | null {
  if (!scratch) {
    const canvas: OffscreenCanvas | HTMLCanvasElement | null =
      typeof OffscreenCanvas !== "undefined"
        ? new OffscreenCanvas(1, 1)
        : typeof document !== "undefined"
          ? document.createElement("canvas")
          : null;
    const context = canvas?.getContext("2d") as Canvas2D | null | undefined;
    if (!canvas || !context) return null;
    scratch = { canvas, context };
  }
  const w = Math.max(1, Math.ceil(width));
  const h = Math.max(1, Math.ceil(height));
  if (scratch.canvas.width !== w || scratch.canvas.height !== h) {
    scratch.canvas.width = w;
    scratch.canvas.height = h;
  } else {
    scratch.context.setTransform(1, 0, 0, 1, 0, 0);
    scratch.context.clearRect(0, 0, w, h);
  }
  const c = scratch.context;
  c.setTransform(1, 0, 0, 1, 0, 0);
  c.globalAlpha = 1;
  c.globalCompositeOperation = "source-over";
  c.shadowColor = "transparent";
  c.shadowBlur = 0;
  c.shadowOffsetX = 0;
  c.shadowOffsetY = 0;
  c.lineCap = "butt";
  c.lineJoin = "miter";
  c.setLineDash([]);
  c.textAlign = "left";
  c.textBaseline = "alphabetic";
  return scratch;
}

/** A colour as CSS, from 0...1 sRGB components. */
export function cssColor(rgba: readonly number[]): string {
  const c = (v: number | undefined): number => Math.round(Math.min(Math.max(Number.isFinite(v) ? v! : 0, 0), 1) * 255);
  const a = rgba[3];
  const alpha = Math.min(Math.max(Number.isFinite(a) ? a! : 1, 0), 1);
  return `rgba(${c(rgba[0])}, ${c(rgba[1])}, ${c(rgba[2])}, ${alpha})`;
}

export function colorKey(rgba: readonly number[]): string {
  return rgba.map((v) => Math.round((Number.isFinite(v) ? v : 0) * 1000)).join(",");
}
