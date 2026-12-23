// The GL passes the renderer is built from: a shape, a texture, a blur, a copy. Everything
// is premultiplied, blended (ONE, ONE_MINUS_SRC_ALPHA). A quad is given in some local
// space (`rect`) with `matrix` from it to the bound target's pixels (y down).

import { type Affine, IDENTITY, type Rect, multiply, scale, toMat3 } from "./affine.ts";
import { Program } from "./program.ts";
import { BLUR_FRAGMENT, QUAD_VERTEX, SHAPE_FRAGMENT, TEXTURE_FRAGMENT } from "./shaders.ts";
import type { RenderTarget, TargetPool } from "./targets.ts";

export type Premultiplied = readonly [number, number, number, number];
export const CLEAR: Premultiplied = [0, 0, 0, 0];

function unit(v: number, fallback: number): number {
  return Number.isFinite(v) ? Math.min(Math.max(v, 0), 1) : fallback;
}

/** An sRGB colour (not premultiplied, 0...1) premultiplied, with alpha times `alpha`. */
export function premultiply(rgba: readonly number[], alpha = 1): Premultiplied {
  const a = unit(rgba[3] ?? 1, 1) * alpha;
  return [unit(rgba[0] ?? 0, 0) * a, unit(rgba[1] ?? 0, 0) * a, unit(rgba[2] ?? 0, 0) * a, a];
}

export const Mask = { none: 0, roundedRect: 1, ellipse: 2 } as const;
export type Mask = (typeof Mask)[keyof typeof Mask];

export interface ShapePass {
  matrix: Affine;
  /** The quad drawn, in the shape's space; large enough for its shadow and stroke. */
  rect: Rect;
  ellipse?: boolean;
  width: number;
  height: number;
  radius?: number;
  fill?: Premultiplied;
  stroke?: Premultiplied;
  strokeWidth?: number;
  strokeCentered?: boolean;
  shadow?: Premultiplied;
  sigma?: number;
  shadowOffset?: readonly [number, number];
  shadowCorner?: number;
  opacity?: number;
}

export interface TexturePass {
  texture: WebGLTexture;
  matrix: Affine;
  rect: Rect;
  /** From the quad's space to texture coordinates. */
  uvMatrix: Affine;
  /** Texture coordinates are clamped inside this (minU, minV, maxU, maxV). */
  uvClamp?: readonly [number, number, number, number];
  opacity?: number;
  mask?: Mask;
  maskSize?: readonly [number, number];
  maskRadius?: number;
}

/** Where drawing goes: a target, or the canvas (null), with its size in pixels. */
interface Bound {
  target: RenderTarget | null;
  width: number;
  height: number;
  /** Row 0 at the bottom, as GL and the canvas have it (shader views' pictures); targets
   * are otherwise kept with row 0 at the top. */
  glUp: boolean;
}

export class Painter {
  readonly gl: WebGL2RenderingContext;
  private readonly shape: Program;
  private readonly textured: Program;
  private readonly blurProgram: Program;
  private readonly quad: WebGLVertexArrayObject;
  private readonly buffer: WebGLBuffer;
  private bound: Bound = { target: null, width: 1, height: 1, glUp: true };
  /** A vertex array with nothing enabled, for programs that make their own triangle. */
  private readonly empty: WebGLVertexArrayObject;
  private readonly mat = new Float32Array(9);
  private readonly uvMat = new Float32Array(9);

  constructor(gl: WebGL2RenderingContext) {
    this.gl = gl;
    this.shape = new Program(gl, QUAD_VERTEX, SHAPE_FRAGMENT);
    this.textured = new Program(gl, QUAD_VERTEX, TEXTURE_FRAGMENT);
    this.blurProgram = new Program(gl, QUAD_VERTEX, BLUR_FRAGMENT);
    const vao = gl.createVertexArray();
    const buffer = gl.createBuffer();
    if (!vao || !buffer) throw new Error("could not create the quad");
    gl.bindVertexArray(vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    this.quad = vao;
    this.buffer = buffer;
    const empty = gl.createVertexArray();
    if (!empty) throw new Error("could not create a vertex array");
    this.empty = empty;
    gl.bindVertexArray(null);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.disable(gl.DEPTH_TEST);
  }

  /** Draws into `target`, or the canvas when null, sized `width` × `height` pixels.
   * `glUp` keeps a target's row 0 at the bottom (the canvas always has it so). */
  bind(target: RenderTarget | null, width?: number, height?: number, glUp = false): void {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target ? target.framebuffer : null);
    const w = target ? target.width : (width ?? gl.drawingBufferWidth);
    const h = target ? target.height : (height ?? gl.drawingBufferHeight);
    gl.viewport(0, 0, w, h);
    this.bound = { target, width: w, height: h, glUp: target === null || glUp };
  }

  get boundTarget(): RenderTarget | null {
    return this.bound.target;
  }

  clear(): void {
    const gl = this.gl;
    gl.disable(gl.SCISSOR_TEST);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
  }

  /** Limits drawing to `rect` (bound target pixels, y down), or lifts the limit. */
  scissor(rect: Rect | null): void {
    const gl = this.gl;
    if (!rect) {
      gl.disable(gl.SCISSOR_TEST);
      return;
    }
    const x = Math.max(Math.round(rect.x), 0);
    const y = Math.max(Math.round(rect.y), 0);
    const w = Math.max(Math.round(rect.x + rect.width) - x, 0);
    const h = Math.max(Math.round(rect.y + rect.height) - y, 0);
    gl.enable(gl.SCISSOR_TEST);
    // Targets keep row 0 at the top, which is GL's y = 0; the canvas is the other way up.
    gl.scissor(x, this.bound.glUp ? this.bound.height - y - h : y, w, h);
  }

  private common(program: Program, matrix: Affine, rect: Rect, uvMatrix: Affine): void {
    const gl = this.gl;
    gl.useProgram(program.program);
    gl.bindVertexArray(this.quad);
    program.set("u_rect", [rect.x, rect.y, rect.width, rect.height]);
    program.set("u_matrix", toMat3(matrix, this.mat));
    program.set("u_uvMatrix", toMat3(uvMatrix, this.uvMat));
    program.set("u_target", [this.bound.width, this.bound.height]);
    program.set("u_flipY", this.bound.glUp ? -1 : 1);
  }

  private draw(): void {
    this.gl.drawArrays(this.gl.TRIANGLE_STRIP, 0, 4);
  }

  drawShape(p: ShapePass): void {
    if (!(p.rect.width > 0 && p.rect.height > 0)) return;
    const s = this.shape;
    this.common(s, p.matrix, p.rect, IDENTITY);
    const radius = Math.max(Math.min(p.radius ?? 0, Math.min(p.width, p.height) / 2), 0);
    s.set("u_shape", p.ellipse ? 1 : 0);
    s.set("u_size", [p.width, p.height]);
    s.set("u_radius", radius);
    s.set("u_fill", p.fill ?? CLEAR);
    s.set("u_stroke", p.stroke ?? CLEAR);
    s.set("u_strokeWidth", p.strokeWidth ?? 0);
    s.set("u_strokeCentered", p.strokeCentered ? 1 : 0);
    s.set("u_shadow", p.shadow ?? CLEAR);
    s.set("u_sigma", p.sigma ?? 0);
    s.set("u_shadowOffset", p.shadowOffset ?? [0, 0]);
    s.set("u_shadowCorner", Math.max(Math.min(p.shadowCorner ?? radius, Math.min(p.width, p.height) / 2), 0));
    s.set("u_opacity", p.opacity ?? 1);
    this.draw();
  }

  drawTexture(p: TexturePass): void {
    if (!(p.rect.width > 0 && p.rect.height > 0)) return;
    const gl = this.gl;
    const t = this.textured;
    this.common(t, p.matrix, p.rect, p.uvMatrix);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, p.texture);
    t.set("u_texture", 0);
    t.set("u_uvClamp", p.uvClamp ?? [0, 0, 1, 1]);
    t.set("u_opacity", p.opacity ?? 1);
    t.set("u_mask", p.mask ?? Mask.none);
    t.set("u_maskSize", p.maskSize ?? [0, 0]);
    t.set("u_maskRadius", p.maskRadius ?? 0);
    this.draw();
  }

  /** Copies `rect` of `from` (pixels) to the top-left of `to`, clearing `to` first. */
  copy(from: RenderTarget, rect: Rect, to: RenderTarget): void {
    const gl = this.gl;
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, from.framebuffer);
    gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, to.framebuffer);
    gl.disable(gl.SCISSOR_TEST);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    // The part of `rect` that is inside `from`; the rest stays clear.
    const x0 = Math.max(rect.x, 0);
    const y0 = Math.max(rect.y, 0);
    const x1 = Math.min(rect.x + rect.width, from.width);
    const y1 = Math.min(rect.y + rect.height, from.height);
    if (x1 > x0 && y1 > y0) {
      gl.blitFramebuffer(x0, y0, x1, y1, x0 - rect.x, y0 - rect.y, x1 - rect.x, y1 - rect.y, gl.COLOR_BUFFER_BIT, gl.NEAREST);
    }
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.bound.target ? this.bound.target.framebuffer : null);
  }

  /**
   * Blurs the top-left `width` × `height` pixels of `source` with a Gaussian of `sigma`
   * pixels: halved first `halvings` times (each a 2×2 average), then blurred across and
   * down. Returns the target holding it and how many source pixels one of its pixels is.
   */
  blur(pool: TargetPool, source: RenderTarget, width: number, height: number, sigma: number, halvings: number): { target: RenderTarget; factor: number; width: number; height: number } {
    let current = source;
    let w = width;
    let h = height;
    let factor = 1;
    for (let i = 0; i < halvings && w > 2 && h > 2; i++) {
      const nw = Math.ceil(w / 2);
      const nh = Math.ceil(h / 2);
      const next = pool.acquire(nw, nh);
      this.bind(next);
      this.clear();
      this.blitScaled(current, nw, nh, 2, [w, h]);
      if (current !== source) pool.release(current);
      current = next;
      w = nw;
      h = nh;
      factor *= 2;
    }
    const texelSigma = sigma / factor;
    const across = pool.acquire(w, h);
    this.blurPass(current, across, w, h, [1, 0], texelSigma);
    const down = current !== source ? current : pool.acquire(w, h);
    this.blurPass(across, down, w, h, [0, 1], texelSigma);
    pool.release(across);
    return { target: down, factor, width: w, height: h };
  }

  /** Draws `from` into the bound target, `factor` source pixels to one. */
  private blitScaled(from: RenderTarget, w: number, h: number, factor: number, used: readonly [number, number]): void {
    this.drawTexture({
      texture: from.texture,
      matrix: IDENTITY,
      rect: { x: 0, y: 0, width: w, height: h },
      uvMatrix: multiply(scale(1 / from.width, 1 / from.height), scale(factor)),
      uvClamp: [0.5 / from.width, 0.5 / from.height, (used[0] - 0.5) / from.width, (used[1] - 0.5) / from.height],
    });
  }

  private blurPass(from: RenderTarget, to: RenderTarget, w: number, h: number, direction: readonly [number, number], sigma: number): void {
    const gl = this.gl;
    this.bind(to);
    this.clear();
    const b = this.blurProgram;
    this.common(b, IDENTITY, { x: 0, y: 0, width: w, height: h }, scale(1 / from.width, 1 / from.height));
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, from.texture);
    b.set("u_texture", 0);
    b.set("u_step", [direction[0] / from.width, direction[1] / from.height]);
    b.set("u_sigma", sigma);
    b.set("u_uvClamp", [0.5 / from.width, 0.5 / from.height, (w - 0.5) / from.width, (h - 0.5) / from.height]);
    // Blurred pixels replace what is there.
    gl.disable(gl.BLEND);
    this.draw();
    gl.enable(gl.BLEND);
  }

  /** Runs a program that makes its own triangle over the viewport (a shader view's, from
   * `ShaderTranslator.vertexShader`) on the top-left `width` × `height` pixels of the bound
   * target. The caller sets its uniforms in `setup`. */
  drawFullscreen(program: Program, width: number, height: number, setup: (program: Program) => void): void {
    const gl = this.gl;
    gl.useProgram(program.program);
    gl.bindVertexArray(this.empty);
    // Row 0 at the bottom: the picture's top-left is at the top of this viewport.
    gl.viewport(0, this.bound.glUp ? this.bound.height - height : 0, width, height);
    setup(program);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.viewport(0, 0, this.bound.width, this.bound.height);
    gl.bindVertexArray(this.quad);
  }

  dispose(): void {
    const gl = this.gl;
    this.shape.dispose();
    this.textured.dispose();
    this.blurProgram.dispose();
    gl.deleteVertexArray(this.quad);
    gl.deleteVertexArray(this.empty);
    gl.deleteBuffer(this.buffer);
  }
}
