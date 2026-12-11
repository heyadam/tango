// Writes frames in Web/FRAME_FORMAT.md from a plain description: for unit tests and for
// hand-made fixtures until the engine's own encoder runs in the browser. It interns
// strings across frames as the engine does.

import {
  FRAME_MAGIC,
  FRAME_VERSION,
  Kind,
  PartBit,
  type RGBA,
  type ShaderValue,
  type TextPart,
  type VideoPart,
} from "../frame.ts";

/** A layer to encode: everything but `key` and `kind` has a default. */
export interface LayerSpec {
  key: string;
  kind: Kind;
  name?: string;
  isPage?: boolean;
  isEditing?: boolean;
  clips?: boolean;
  enabled?: boolean;
  x?: number;
  y?: number;
  width?: number;
  height?: number;
  scale?: number;
  rotation?: number;
  opacity?: number;
  cornerRadius?: number;
  fill?: RGBA;
  stroke?: RGBA;
  strokeWidth?: number;
  shadow?: RGBA;
  shadowRadius?: number;
  shadowOffset?: readonly [number, number];
  backgroundBlur?: number;
  text?: Partial<TextPart> & { text: string };
  image?: string;
  symbol?: { name: string; fontWeight?: number };
  video?: Partial<VideoPart> & { name: string };
  shader?: { source: string; time?: number; values?: Array<{ name: string; value: ShaderValue }> };
  scene?: string;
  drawing?: { stamp: number; json: string };
  custom?: string;
  children?: LayerSpec[];
}

const CLEAR: RGBA = [0, 0, 0, 0];

class Writer {
  private buffer = new Uint8Array(1024);
  private view = new DataView(this.buffer.buffer);
  length = 0;
  private static readonly utf8 = new TextEncoder();

  private room(count: number): number {
    if (this.length + count > this.buffer.length) {
      let size = this.buffer.length * 2;
      while (size < this.length + count) size *= 2;
      const grown = new Uint8Array(size);
      grown.set(this.buffer.subarray(0, this.length));
      this.buffer = grown;
      this.view = new DataView(grown.buffer);
    }
    const at = this.length;
    this.length += count;
    return at;
  }

  // Room is made first: it can replace the buffer and its view.
  u8(v: number): void {
    const at = this.room(1);
    this.view.setUint8(at, v);
  }
  u16(v: number): void {
    const at = this.room(2);
    this.view.setUint16(at, v, true);
  }
  u32(v: number): void {
    const at = this.room(4);
    this.view.setUint32(at, v, true);
  }
  f32(v: number): void {
    const at = this.room(4);
    this.view.setFloat32(at, v, true);
  }
  f64(v: number): void {
    const at = this.room(8);
    this.view.setFloat64(at, v, true);
  }
  floats(values: readonly number[]): void {
    for (const v of values) this.f32(v);
  }
  string(s: string): void {
    const bytes = Writer.utf8.encode(s);
    this.u32(bytes.length);
    const at = this.room(bytes.length);
    this.buffer.set(bytes, at);
  }
  bytes(): Uint8Array {
    return this.buffer.slice(0, this.length);
  }
}

export class TestFrameEncoder {
  private table = new Map<string, number>([["", 0]]);
  private pending: string[] = [];

  private intern(s: string): number {
    const known = this.table.get(s);
    if (known !== undefined) return known;
    const index = this.table.size;
    this.table.set(s, index);
    this.pending.push(s);
    return index;
  }

  encode(roots: LayerSpec[], options: { wantsAnotherFrame?: boolean; width?: number; height?: number; reset?: boolean } = {}): Uint8Array {
    // A reset starts the table again, as the engine's encoder does when it has grown.
    if (options.reset) {
      this.table = new Map([["", 0]]);
      this.pending = [];
    }
    // Strings first: they are written before the layers that use them.
    const body = new Writer();
    let count = 0;
    const write = (layer: LayerSpec): void => {
      count++;
      this.layer(body, layer);
      for (const child of layer.children ?? []) write(child);
    };
    for (const root of roots) write(root);

    const out = new Writer();
    out.u32(FRAME_MAGIC);
    out.u16(FRAME_VERSION);
    out.u16((options.wantsAnotherFrame ? 1 : 0) | (options.reset ? 2 : 0));
    out.f32(options.width ?? roots[0]?.width ?? 0);
    out.f32(options.height ?? roots[0]?.height ?? 0);
    out.u32(this.pending.length);
    for (const s of this.pending) out.string(s);
    this.pending = [];
    out.u32(count);
    const head = out.bytes();
    const tail = body.bytes();
    const frame = new Uint8Array(head.length + tail.length);
    frame.set(head);
    frame.set(tail, head.length);
    return frame;
  }

  private layer(w: Writer, l: LayerSpec): void {
    w.u32(this.intern(l.key));
    w.u32(this.intern(l.name ?? ""));
    w.u8(l.kind);
    w.u8((l.isPage ? 1 : 0) | (l.isEditing ? 2 : 0) | (l.clips ? 4 : 0) | (l.enabled === false ? 0 : 8));
    let parts = 0;
    if (l.text) parts |= PartBit.text;
    if (l.image !== undefined) parts |= PartBit.image;
    if (l.symbol) parts |= PartBit.symbol;
    if (l.video) parts |= PartBit.video;
    if (l.shader) parts |= PartBit.shader;
    if (l.scene !== undefined) parts |= PartBit.scene;
    if (l.drawing) parts |= PartBit.drawing;
    if (l.custom !== undefined) parts |= PartBit.custom;
    w.u16(parts);
    w.u32(l.children?.length ?? 0);
    w.floats([l.x ?? 0, l.y ?? 0, l.width ?? 0, l.height ?? 0, l.scale ?? 1, l.rotation ?? 0, l.opacity ?? 1, l.cornerRadius ?? 0]);
    w.floats(l.fill ?? CLEAR);
    w.floats(l.stroke ?? CLEAR);
    w.f32(l.strokeWidth ?? 0);
    w.floats(l.shadow ?? CLEAR);
    w.f32(l.shadowRadius ?? 0);
    w.floats(l.shadowOffset ?? [0, 0]);
    w.f32(l.backgroundBlur ?? 0);
    if (l.text) {
      const t = l.text;
      w.string(t.text);
      w.string(t.placeholder ?? "");
      w.u32(this.intern(t.fontFamily ?? ""));
      w.f32(t.fontSize ?? 17);
      w.f32(t.fontWeight ?? 400);
      w.floats(t.color ?? [0, 0, 0, 1]);
      w.u8(t.alignment ?? 0);
      w.u8((t.italic ? 1 : 0) | (t.singleLine ? 2 : 0) | (t.autoWidth ? 4 : 0) | (t.autoHeight ? 8 : 0));
      w.f32(t.padding ?? (l.kind === Kind.textField ? 12 : 0));
    }
    if (l.image !== undefined) w.u32(this.intern(l.image));
    if (l.symbol) {
      w.u32(this.intern(l.symbol.name));
      w.f32(l.symbol.fontWeight ?? 400);
    }
    if (l.video) {
      const v = l.video;
      w.u32(this.intern(v.name));
      w.u8((v.fit ? 1 : 0) | (v.muted ? 2 : 0) | (v.playing ? 4 : 0) | (v.loops ? 8 : 0));
      w.f32(v.volume ?? 1);
      w.f32(v.rate ?? 1);
      w.f64(v.time ?? 0);
    }
    if (l.shader) {
      w.u32(this.intern(l.shader.source));
      w.f64(l.shader.time ?? 0);
      const values = l.shader.values ?? [];
      w.u16(values.length);
      for (const { name, value } of values) {
        w.u32(this.intern(name));
        this.value(w, value);
      }
    }
    if (l.scene !== undefined) w.string(l.scene);
    if (l.drawing) {
      w.u32(l.drawing.stamp);
      w.string(l.drawing.json);
    }
    if (l.custom !== undefined) w.u32(this.intern(l.custom));
  }

  private value(w: Writer, value: ShaderValue): void {
    switch (value.type) {
      case "number":
        w.u8(0);
        w.f32(value.value);
        break;
      case "bool":
        w.u8(1);
        w.u8(value.value ? 1 : 0);
        break;
      case "text":
        w.u8(2);
        w.string(value.value);
        break;
      case "color":
        w.u8(3);
        w.floats(value.value);
        break;
      case "point":
        w.u8(4);
        w.floats(value.value);
        break;
      case "size":
        w.u8(5);
        w.floats(value.value);
        break;
      case "other":
        w.u8(6);
        w.string(value.value);
        break;
    }
  }
}
