// Offscreen targets: an RGBA8 texture with a framebuffer, premultiplied, row 0 at the top.
// Pooled, since groups, clips and blurs ask for a few every frame.

export interface RenderTarget {
  readonly texture: WebGLTexture;
  readonly framebuffer: WebGLFramebuffer;
  /** The texture's size; what is drawn may use only its top-left part. */
  readonly width: number;
  readonly height: number;
}

/** Sizes are rounded up to a step so a target that changes by a pixel is reused. */
const STEP = 64;

export class TargetPool {
  private readonly gl: WebGL2RenderingContext;
  private free: Array<{ target: RenderTarget; idle: number }> = [];
  private readonly maxSize: number;

  constructor(gl: WebGL2RenderingContext) {
    this.gl = gl;
    this.maxSize = Math.min(gl.getParameter(gl.MAX_TEXTURE_SIZE) as number, 8192);
  }

  get largest(): number {
    return this.maxSize;
  }

  acquire(width: number, height: number): RenderTarget {
    const w = Math.max(1, Math.min(Math.ceil(width), this.maxSize));
    const h = Math.max(1, Math.min(Math.ceil(height), this.maxSize));
    // The smallest free one that holds it, so a big one is not used up by small work.
    let best = -1;
    let bestArea = Infinity;
    for (let i = 0; i < this.free.length; i++) {
      const t = this.free[i]!.target;
      const area = t.width * t.height;
      if (t.width >= w && t.height >= h && area < bestArea && area <= w * h * 4 + STEP * STEP * 4) {
        best = i;
        bestArea = area;
      }
    }
    if (best >= 0) return this.free.splice(best, 1)[0]!.target;
    return this.create(Math.min(Math.ceil(w / STEP) * STEP, this.maxSize), Math.min(Math.ceil(h / STEP) * STEP, this.maxSize));
  }

  /** A target of exactly this size: for pictures a shader reads whole (`textureSize`). */
  acquireExact(width: number, height: number): RenderTarget {
    const w = Math.max(1, Math.min(Math.ceil(width), this.maxSize));
    const h = Math.max(1, Math.min(Math.ceil(height), this.maxSize));
    const at = this.free.findIndex((entry) => entry.target.width === w && entry.target.height === h);
    if (at >= 0) return this.free.splice(at, 1)[0]!.target;
    return this.create(w, h);
  }

  release(target: RenderTarget): void {
    this.free.push({ target, idle: 0 });
  }

  /** Called once a frame: targets unused for a while are deleted. */
  endFrame(): void {
    const kept: Array<{ target: RenderTarget; idle: number }> = [];
    for (const entry of this.free) {
      entry.idle++;
      if (entry.idle > 90 || kept.length >= 24) this.destroy(entry.target);
      else kept.push(entry);
    }
    this.free = kept;
  }

  /** Forgets every target without deleting (the context they belonged to is lost). */
  abandon(): void {
    this.free = [];
  }

  dispose(): void {
    for (const entry of this.free) this.destroy(entry.target);
    this.free = [];
  }

  create(width: number, height: number): RenderTarget {
    const gl = this.gl;
    const texture = gl.createTexture();
    const framebuffer = gl.createFramebuffer();
    if (!texture || !framebuffer) throw new Error("could not create a render target");
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, width, height);
    setSampling(gl);
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
    return { texture, framebuffer, width, height };
  }

  destroy(target: RenderTarget): void {
    this.gl.deleteTexture(target.texture);
    this.gl.deleteFramebuffer(target.framebuffer);
  }
}

export function setSampling(gl: WebGL2RenderingContext): void {
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
}
