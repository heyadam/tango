// Textures made from pictures: uploaded premultiplied, kept while used.

import { setSampling } from "./targets.ts";

export interface Texture {
  readonly texture: WebGLTexture;
  readonly width: number;
  readonly height: number;
}

export function sourceSize(source: TexImageSource): { width: number; height: number } {
  if (typeof HTMLVideoElement !== "undefined" && source instanceof HTMLVideoElement) {
    return { width: source.videoWidth, height: source.videoHeight };
  }
  if (typeof HTMLImageElement !== "undefined" && source instanceof HTMLImageElement) {
    return { width: source.naturalWidth, height: source.naturalHeight };
  }
  if (typeof VideoFrame !== "undefined" && source instanceof VideoFrame) {
    return { width: source.displayWidth, height: source.displayHeight };
  }
  const sized = source as { width: number; height: number };
  return { width: sized.width, height: sized.height };
}

/** Uploads a picture into `texture` (made if null), premultiplied. */
export function upload(gl: WebGL2RenderingContext, source: TexImageSource, texture: WebGLTexture | null = null): Texture | null {
  const { width, height } = sourceSize(source);
  if (!(width > 0 && height > 0)) return null;
  const made = texture ?? gl.createTexture();
  if (!made) return null;
  gl.bindTexture(gl.TEXTURE_2D, made);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
  setSampling(gl);
  return { texture: made, width, height };
}

/** Pictures this renderer drew itself (text, icons, drawings), by what they show. The one
 * used longest ago is let go first, one at a time, within a budget of bytes. */
export class RasterCache {
  private readonly gl: WebGL2RenderingContext;
  private readonly entries = new Map<string, Texture & { bytes: number }>();
  private bytes = 0;
  private readonly mostBytes: number;
  private readonly mostEntries: number;

  constructor(gl: WebGL2RenderingContext, mostBytes = 64 * 1024 * 1024, mostEntries = 800) {
    this.gl = gl;
    this.mostBytes = mostBytes;
    this.mostEntries = mostEntries;
  }

  get(key: string): Texture | undefined {
    const entry = this.entries.get(key);
    if (entry) {
      // Re-inserting moves it to the end: Map keeps insertion order.
      this.entries.delete(key);
      this.entries.set(key, entry);
    }
    return entry;
  }

  /** Makes the texture from a picture drawn by `draw` unless it is kept already. */
  obtain(key: string, draw: () => TexImageSource | null): Texture | null {
    const known = this.get(key);
    if (known) return known;
    const source = draw();
    if (!source) return null;
    const made = upload(this.gl, source);
    if (!made) return null;
    const bytes = made.width * made.height * 4;
    this.entries.set(key, { ...made, bytes });
    this.bytes += bytes;
    while (this.entries.size > 1 && (this.entries.size > this.mostEntries || this.bytes > this.mostBytes)) {
      const oldest = this.entries.keys().next().value as string;
      const gone = this.entries.get(oldest)!;
      this.gl.deleteTexture(gone.texture);
      this.bytes -= gone.bytes;
      this.entries.delete(oldest);
    }
    return made;
  }

  abandon(): void {
    this.entries.clear();
    this.bytes = 0;
  }

  dispose(): void {
    for (const entry of this.entries.values()) this.gl.deleteTexture(entry.texture);
    this.abandon();
  }
}

/** Textures of the page's pictures (assets, video frames), by the object that holds them. */
export class SourceCache {
  private readonly gl: WebGL2RenderingContext;
  private readonly entries = new Map<TexImageSource, { texture: Texture; used: number; version: number }>();
  private frame = 0;

  constructor(gl: WebGL2RenderingContext) {
    this.gl = gl;
  }

  /** The texture of `source`; uploaded again when `version` changed (a video's frame). */
  texture(source: TexImageSource, version = 0): Texture | null {
    const entry = this.entries.get(source);
    if (entry && entry.version === version) {
      entry.used = this.frame;
      return entry.texture;
    }
    const made = upload(this.gl, source, entry?.texture.texture ?? null);
    if (!made) return entry?.texture ?? null;
    this.entries.set(source, { texture: made, used: this.frame, version });
    return made;
  }

  /** Deletes the texture of `source` now. */
  release(source: TexImageSource): void {
    const entry = this.entries.get(source);
    if (!entry) return;
    this.gl.deleteTexture(entry.texture.texture);
    this.entries.delete(source);
  }

  endFrame(): void {
    this.frame++;
    for (const [source, entry] of this.entries) {
      if (this.frame - entry.used > 300) {
        this.gl.deleteTexture(entry.texture.texture);
        this.entries.delete(source);
      }
    }
  }

  abandon(): void {
    this.entries.clear();
  }

  dispose(): void {
    for (const entry of this.entries.values()) this.gl.deleteTexture(entry.texture.texture);
    this.abandon();
  }
}
