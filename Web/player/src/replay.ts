// Plays recorded frames (`papertool frames <doc> <dir>`) as if an engine made them: for
// the harness and for checking the renderer before the engine runs in the browser.
// A recording is a folder with manifest.json, frame-0000.bin … and assets/.

import { FRAME_MAGIC } from "./frame.ts";
import type { Engine } from "./host.ts";

export interface ReplayManifest {
  width: number;
  height: number;
  frames: string[];
  secondsPerFrame: number;
  assets: string[];
  shaders?: Array<{ source: string }>;
  stills?: Record<string, string>;
  stillScale?: number;
}

/**
 * The same frame with no new strings: a frame's strings are added to the decoder's table
 * when it is read, so a frame shown a second time must not add them again.
 */
export function withoutNewStrings(frame: Uint8Array): Uint8Array {
  const view = new DataView(frame.buffer, frame.byteOffset, frame.byteLength);
  if (frame.byteLength < 20 || view.getUint32(0, true) !== FRAME_MAGIC) return frame;
  const count = view.getUint32(16, true);
  let offset = 20;
  for (let i = 0; i < count; i++) offset += 4 + view.getUint32(offset, true);
  const out = new Uint8Array(frame.byteLength - (offset - 20));
  out.set(frame.subarray(0, 16));
  out.set(frame.subarray(offset), 20);
  new DataView(out.buffer).setUint32(16, 0, true);
  return out;
}

/** Sets or clears a frame's "wants another frame" flag, in place. */
export function setWantsAnotherFrame(frame: Uint8Array, wants: boolean): void {
  const view = new DataView(frame.buffer, frame.byteOffset, frame.byteLength);
  const flags = view.getUint16(6, true);
  view.setUint16(6, wants ? flags | 1 : flags & ~1, true);
}

/** Frames played one a tick, then the last one held. Input is noted, not acted on. */
export class ReplayEngine implements Engine {
  readonly manifest: ReplayManifest;
  private readonly frames: Uint8Array[];
  private index = -1;
  private held: Uint8Array | null = null;
  /** Where playing stops (the harness shows one frame). */
  stopAt: number;
  readonly inputs: string[] = [];

  constructor(manifest: ReplayManifest, frames: Uint8Array[]) {
    this.manifest = manifest;
    this.frames = frames;
    this.stopAt = frames.length - 1;
  }

  static async load(base: string, fetcher: typeof fetch = fetch): Promise<ReplayEngine> {
    const root = base.endsWith("/") ? base : base + "/";
    const response = await fetcher(root + "manifest.json");
    if (!response.ok) throw new Error(`no manifest at ${root}`);
    const manifest = (await response.json()) as ReplayManifest;
    const frames = await Promise.all(
      manifest.frames.map(async (name) => {
        const r = await fetcher(root + name);
        if (!r.ok) throw new Error(`missing ${name}`);
        return new Uint8Array(await r.arrayBuffer());
      }),
    );
    return new ReplayEngine(manifest, frames);
  }

  get frameIndex(): number {
    return this.index;
  }

  get frameCount(): number {
    return this.frames.length;
  }

  tick(_dt: number): Uint8Array {
    if (this.held) return this.held;
    this.index++;
    const frame = this.frames[this.index];
    if (!frame) throw new Error("a recording with no frames");
    if (this.index >= this.stopAt || this.index >= this.frames.length - 1) {
      // Held from now on: read again with no new strings and asking for no more frames.
      const held = withoutNewStrings(frame);
      setWantsAnotherFrame(held, false);
      this.held = held;
      const once = frame.slice();
      setWantsAnotherFrame(once, false);
      return once;
    }
    const once = frame.slice();
    setWantsAnotherFrame(once, true);
    return once;
  }

  touchBegan(id: number, x: number, y: number): void {
    this.inputs.push(`touchBegan ${id} ${x.toFixed(1)},${y.toFixed(1)}`);
  }
  touchChanged(id: number, x: number, y: number): void {
    this.inputs.push(`touchChanged ${id} ${x.toFixed(1)},${y.toFixed(1)}`);
  }
  touchEnded(id: number, x: number, y: number): void {
    this.inputs.push(`touchEnded ${id} ${x.toFixed(1)},${y.toFixed(1)}`);
  }
  touchCancelled(id: number): void {
    this.inputs.push(`touchCancelled ${id}`);
  }
  hover(x: number | null, y: number | null): void {
    this.inputs.push(x === null || y === null ? "hover none" : `hover ${x.toFixed(1)},${y.toFixed(1)}`);
  }
  keyDown(key: string): void {
    this.inputs.push(`keyDown ${key}`);
  }
  keyUp(key: string): void {
    this.inputs.push(`keyUp ${key}`);
  }
  text(s: string): void {
    this.inputs.push(`text ${JSON.stringify(s)}`);
  }
  deleteBackward(): void {
    this.inputs.push("deleteBackward");
  }
  submit(): void {
    this.inputs.push("submit");
  }
  pinchBegan(x: number, y: number): void {
    this.inputs.push(`pinchBegan ${x.toFixed(1)},${y.toFixed(1)}`);
  }
  pinchChanged(scale: number, rotation: number): void {
    this.inputs.push(`pinchChanged ${scale.toFixed(3)} ${rotation.toFixed(1)}`);
  }
  pinchEnded(): void {
    this.inputs.push("pinchEnded");
  }
  isEditingText(): boolean {
    return false;
  }
}

const VIDEO = /\.(mov|mp4|m4v|webm)$/i;

/** The recording's pictures and videos, loaded from its assets/ folder. */
export async function loadReplayAssets(base: string, names: readonly string[]): Promise<{ images: Map<string, HTMLImageElement>; videos: Map<string, HTMLVideoElement> }> {
  const root = (base.endsWith("/") ? base : base + "/") + "assets/";
  const images = new Map<string, HTMLImageElement>();
  const videos = new Map<string, HTMLVideoElement>();
  await Promise.all(
    names.map(async (name) => {
      const url = root + name.split("/").map(encodeURIComponent).join("/");
      if (VIDEO.test(name)) {
        const video = document.createElement("video");
        video.src = url;
        video.muted = true;
        video.playsInline = true;
        video.preload = "auto";
        videos.set(name, video);
        await new Promise<void>((resolve) => {
          video.addEventListener("loadeddata", () => resolve(), { once: true });
          video.addEventListener("error", () => resolve(), { once: true });
        });
        return;
      }
      const image = new Image();
      image.src = url;
      try {
        await image.decode();
        images.set(name, image);
      } catch {
        // Not a picture the browser reads (a font, a model): left out.
      }
    }),
  );
  return { images, videos };
}
