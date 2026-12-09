// 2D affine transforms: (x, y) -> (a x + c y + tx, b x + d y + ty), y down.

export type Affine = readonly [a: number, b: number, c: number, d: number, tx: number, ty: number];

export const IDENTITY: Affine = [1, 0, 0, 1, 0, 0];

/** `m` then `n`: the transform that applies `n` first, then `m` (m · n). */
export function multiply(m: Affine, n: Affine): Affine {
  return [
    m[0] * n[0] + m[2] * n[1],
    m[1] * n[0] + m[3] * n[1],
    m[0] * n[2] + m[2] * n[3],
    m[1] * n[2] + m[3] * n[3],
    m[0] * n[4] + m[2] * n[5] + m[4],
    m[1] * n[4] + m[3] * n[5] + m[5],
  ];
}

export function translate(x: number, y: number): Affine {
  return [1, 0, 0, 1, x, y];
}

export function scale(sx: number, sy = sx): Affine {
  return [sx, 0, 0, sy, 0, 0];
}

export function apply(m: Affine, x: number, y: number): [number, number] {
  return [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]];
}

export function invert(m: Affine): Affine | null {
  const det = m[0] * m[3] - m[1] * m[2];
  if (!Number.isFinite(det) || Math.abs(det) < 1e-12) return null;
  const a = m[3] / det;
  const b = -m[1] / det;
  const c = -m[2] / det;
  const d = m[0] / det;
  return [a, b, c, d, -(a * m[4] + c * m[5]), -(b * m[4] + d * m[5])];
}

/** How many units of the destination one unit of the source is (the transforms here are
 * similarities: uniform scale and rotation). */
export function scaleOf(m: Affine): number {
  return Math.hypot(m[0], m[1]);
}

/** Whether `m` keeps rectangles axis-aligned and the right way round. */
export function isAxisAligned(m: Affine): boolean {
  return Math.abs(m[1]) < 1e-6 && Math.abs(m[2]) < 1e-6 && m[0] > 0 && m[3] > 0;
}

export interface Rect {
  x: number;
  y: number;
  width: number;
  height: number;
}

/** The box around a rectangle after `m`. */
export function boundsOf(m: Affine, r: Rect): Rect {
  const corners = [apply(m, r.x, r.y), apply(m, r.x + r.width, r.y), apply(m, r.x, r.y + r.height), apply(m, r.x + r.width, r.y + r.height)];
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const [x, y] of corners) {
    minX = Math.min(minX, x);
    minY = Math.min(minY, y);
    maxX = Math.max(maxX, x);
    maxY = Math.max(maxY, y);
  }
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
}

export function intersect(a: Rect, b: Rect): Rect | null {
  const x = Math.max(a.x, b.x);
  const y = Math.max(a.y, b.y);
  const right = Math.min(a.x + a.width, b.x + b.width);
  const bottom = Math.min(a.y + a.height, b.y + b.height);
  if (!(right > x && bottom > y)) return null;
  return { x, y, width: right - x, height: bottom - y };
}

export function union(a: Rect, b: Rect): Rect {
  const x = Math.min(a.x, b.x);
  const y = Math.min(a.y, b.y);
  return { x, y, width: Math.max(a.x + a.width, b.x + b.width) - x, height: Math.max(a.y + a.height, b.y + b.height) - y };
}

/** The smallest whole-pixel rectangle holding `r`. */
export function roundOut(r: Rect): Rect {
  const x = Math.floor(r.x);
  const y = Math.floor(r.y);
  return { x, y, width: Math.ceil(r.x + r.width) - x, height: Math.ceil(r.y + r.height) - y };
}

export function inset(r: Rect, by: number): Rect {
  return { x: r.x + by, y: r.y + by, width: r.width - by * 2, height: r.height - by * 2 };
}

/** The 3×3 column-major matrix GLSL's `mat3` takes. */
export function toMat3(m: Affine, out: Float32Array = new Float32Array(9)): Float32Array {
  out[0] = m[0];
  out[1] = m[1];
  out[2] = 0;
  out[3] = m[2];
  out[4] = m[3];
  out[5] = 0;
  out[6] = m[4];
  out[7] = m[5];
  out[8] = 1;
  return out;
}
