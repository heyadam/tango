// Reads the frame the engine writes each tick (Web/FRAME_FORMAT.md) into a typed tree.
// The decoder is stateful: interned strings arrive once and are referred to by index in
// every later frame, and a drawing's commands are sent only when its stamp changes.

export const FRAME_MAGIC = 0x464e4754; // "TGNF"
export const FRAME_VERSION = 2;

/** r g b a, sRGB 0...1, not premultiplied. */
export type RGBA = readonly [number, number, number, number];

export const Kind = {
  screen: 0,
  view: 1,
  ellipse: 2,
  text: 3,
  image: 4,
  symbol: 5,
  camera: 6,
  video: 7,
  textField: 8,
  component: 9,
} as const;
export type Kind = (typeof Kind)[keyof typeof Kind];

export const PartBit = {
  text: 1 << 0,
  image: 1 << 1,
  symbol: 1 << 2,
  video: 1 << 3,
  shader: 1 << 4,
  scene: 1 << 5,
  drawing: 1 << 6,
  custom: 1 << 7,
} as const;
const KNOWN_PARTS = 0xff;

export const Alignment = { left: 0, center: 1, right: 2 } as const;
export type Alignment = (typeof Alignment)[keyof typeof Alignment];

export interface TextPart {
  text: string;
  placeholder: string;
  fontFamily: string;
  fontSize: number;
  fontWeight: number;
  color: RGBA;
  alignment: Alignment;
  italic: boolean;
  singleLine: boolean;
  autoWidth: boolean;
  autoHeight: boolean;
  /** A text field's inner padding at each side, resolved as the native renderer does; 0 for text. */
  padding: number;
}

export interface SymbolPart {
  name: string;
  fontWeight: number;
}

export interface VideoPart {
  name: string;
  fit: boolean;
  muted: boolean;
  playing: boolean;
  loops: boolean;
  volume: number;
  rate: number;
  time: number;
}

export type ShaderValue =
  | { type: "number"; value: number }
  | { type: "bool"; value: boolean }
  | { type: "text"; value: string }
  | { type: "color"; value: RGBA }
  | { type: "point"; value: readonly [number, number] }
  | { type: "size"; value: readonly [number, number] }
  | { type: "other"; value: string };

export interface ShaderPart {
  source: string;
  time: number;
  values: ReadonlyArray<{ name: string; value: ShaderValue }>;
}

export interface DrawingPart {
  stamp: number;
  /** The commands as JSON; filled from the last frame when the stamp is unchanged. */
  json: string;
}

export interface Layer {
  key: string;
  name: string;
  kind: Kind;
  isPage: boolean;
  isEditing: boolean;
  clips: boolean;
  enabled: boolean;
  x: number;
  y: number;
  width: number;
  height: number;
  scale: number;
  rotation: number;
  opacity: number;
  cornerRadius: number;
  fill: RGBA;
  stroke: RGBA;
  strokeWidth: number;
  shadow: RGBA;
  shadowRadius: number;
  shadowOffset: readonly [number, number];
  backgroundBlur: number;
  text?: TextPart;
  image?: string;
  symbol?: SymbolPart;
  video?: VideoPart;
  shader?: ShaderPart;
  /** The `SceneUse` as JSON. */
  scene?: string;
  drawing?: DrawingPart;
  /** An extension's view kind. */
  custom?: string;
  children: Layer[];
}

export interface Frame {
  version: number;
  wantsAnotherFrame: boolean;
  width: number;
  height: number;
  /** The top-level layers; the screen is the first. */
  roots: Layer[];
  layerCount: number;
}

export class FrameFormatError extends Error {}

/** A cursor over the bytes: every read is bounds-checked so a short buffer fails loudly. */
class Reader {
  private readonly bytes: Uint8Array;
  private readonly view: DataView;
  private offset = 0;
  private static readonly utf8 = new TextDecoder("utf-8");

  constructor(bytes: Uint8Array) {
    this.bytes = bytes;
    this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  }

  get remaining(): number {
    return this.bytes.byteLength - this.offset;
  }

  private need(count: number): number {
    if (this.offset + count > this.bytes.byteLength) {
      throw new FrameFormatError(`frame ends early at byte ${this.offset} (needed ${count} more)`);
    }
    const at = this.offset;
    this.offset += count;
    return at;
  }

  u8(): number {
    return this.view.getUint8(this.need(1));
  }
  u16(): number {
    return this.view.getUint16(this.need(2), true);
  }
  u32(): number {
    return this.view.getUint32(this.need(4), true);
  }
  f32(): number {
    return this.view.getFloat32(this.need(4), true);
  }
  f64(): number {
    return this.view.getFloat64(this.need(8), true);
  }
  rgba(): RGBA {
    return [this.f32(), this.f32(), this.f32(), this.f32()];
  }
  pair(): readonly [number, number] {
    return [this.f32(), this.f32()];
  }
  string(): string {
    const length = this.u32();
    const at = this.need(length);
    return Reader.utf8.decode(this.bytes.subarray(at, at + length));
  }
}

export class FrameDecoder {
  /** Index 0 is always the empty string. */
  private strings: string[] = [""];
  /** The last drawing each layer was sent with, so an unchanged one can be filled in. Kept
   * for layers that leave the tree for a while too (a page swiped away and back), up to a
   * bound, the one seen longest ago let go first (a Map keeps insertion order). */
  private drawings = new Map<string, DrawingPart>();
  private static readonly mostDrawings = 512;

  /** Forgets the interned strings: for a new prototype, whose encoder starts again. */
  reset(): void {
    this.strings = [""];
    this.drawings.clear();
  }

  get internedCount(): number {
    return this.strings.length;
  }

  decode(bytes: Uint8Array): Frame {
    const r = new Reader(bytes);
    const magic = r.u32();
    if (magic !== FRAME_MAGIC) throw new FrameFormatError(`not a frame (magic 0x${magic.toString(16)})`);
    const version = r.u16();
    if (version !== FRAME_VERSION) throw new FrameFormatError(`frame version ${version}, this player reads ${FRAME_VERSION}`);
    const flags = r.u16();
    const width = r.f32();
    const height = r.f32();
    const added = r.u32();
    // A reset (bit 1): every interned string but the empty one is forgotten before this
    // frame's own are read, which then take indices from 1 (Web/FRAME_FORMAT.md).
    if ((flags & 2) !== 0) this.strings = [""];
    for (let i = 0; i < added; i++) this.strings.push(r.string());
    const layerCount = r.u32();

    const roots: Layer[] = [];
    let read = 0;
    // Pre-order with child counts: an explicit stack of parents still waiting for children.
    const open: Array<{ layer: Layer; left: number }> = [];
    while (read < layerCount) {
      const { layer, childCount } = this.layer(r);
      read++;
      const parent = open[open.length - 1];
      if (parent) {
        parent.layer.children.push(layer);
        parent.left--;
      } else {
        roots.push(layer);
      }
      while (open.length > 0 && open[open.length - 1]!.left === 0) open.pop();
      if (childCount > 0) open.push({ layer, left: childCount });
    }
    if (open.length > 0) throw new FrameFormatError(`layer count ${layerCount} leaves children missing`);
    // Bytes after the last layer are ignored, so a later encoder can append to a frame.
    return { version, wantsAnotherFrame: (flags & 1) !== 0, width, height, roots, layerCount };
  }

  private interned(r: Reader): string {
    const index = r.u32();
    const value = this.strings[index];
    if (value === undefined) throw new FrameFormatError(`string ${index} was never sent (have ${this.strings.length})`);
    return value;
  }

  private layer(r: Reader): { layer: Layer; childCount: number } {
    const key = this.interned(r);
    const name = this.interned(r);
    const kind = r.u8();
    if (kind > 9) throw new FrameFormatError(`unknown layer kind ${kind}`);
    const flags = r.u8();
    const parts = r.u16();
    if ((parts & ~KNOWN_PARTS) !== 0) {
      // Parts carry no length, so one this decoder does not know cannot be stepped over.
      throw new FrameFormatError(`unknown part bits 0x${(parts & ~KNOWN_PARTS).toString(16)} on "${name}"`);
    }
    const childCount = r.u32();
    const layer: Layer = {
      key,
      name,
      kind: kind as Kind,
      isPage: (flags & 1) !== 0,
      isEditing: (flags & 2) !== 0,
      clips: (flags & 4) !== 0,
      enabled: (flags & 8) !== 0,
      x: r.f32(),
      y: r.f32(),
      width: r.f32(),
      height: r.f32(),
      scale: r.f32(),
      rotation: r.f32(),
      opacity: r.f32(),
      cornerRadius: r.f32(),
      fill: r.rgba(),
      stroke: r.rgba(),
      strokeWidth: r.f32(),
      shadow: r.rgba(),
      shadowRadius: r.f32(),
      shadowOffset: r.pair(),
      backgroundBlur: r.f32(),
      children: [],
    };
    if (parts & PartBit.text) {
      const text = r.string();
      const placeholder = r.string();
      const fontFamily = this.interned(r);
      const fontSize = r.f32();
      const fontWeight = r.f32();
      const color = r.rgba();
      const alignment = r.u8();
      const textFlags = r.u8();
      const padding = r.f32();
      layer.text = {
        text,
        placeholder,
        fontFamily,
        fontSize,
        fontWeight,
        color,
        alignment: (alignment <= 2 ? alignment : 0) as Alignment,
        italic: (textFlags & 1) !== 0,
        singleLine: (textFlags & 2) !== 0,
        autoWidth: (textFlags & 4) !== 0,
        autoHeight: (textFlags & 8) !== 0,
        padding,
      };
    }
    if (parts & PartBit.image) layer.image = this.interned(r);
    if (parts & PartBit.symbol) layer.symbol = { name: this.interned(r), fontWeight: r.f32() };
    if (parts & PartBit.video) {
      const videoName = this.interned(r);
      const videoFlags = r.u8();
      layer.video = {
        name: videoName,
        fit: (videoFlags & 1) !== 0,
        muted: (videoFlags & 2) !== 0,
        playing: (videoFlags & 4) !== 0,
        loops: (videoFlags & 8) !== 0,
        volume: r.f32(),
        rate: r.f32(),
        time: r.f64(),
      };
    }
    if (parts & PartBit.shader) {
      const source = this.interned(r);
      const time = r.f64();
      const count = r.u16();
      const values: Array<{ name: string; value: ShaderValue }> = [];
      for (let i = 0; i < count; i++) values.push({ name: this.interned(r), value: this.value(r) });
      layer.shader = { source, time, values };
    }
    if (parts & PartBit.scene) layer.scene = r.string();
    if (parts & PartBit.drawing) {
      const stamp = r.u32();
      let json = r.string();
      const last = this.drawings.get(key);
      if (json === "" && last && last.stamp === stamp) json = last.json;
      layer.drawing = { stamp, json };
      this.drawings.delete(key);
      this.drawings.set(key, layer.drawing);
      if (this.drawings.size > FrameDecoder.mostDrawings) {
        const oldest = this.drawings.keys().next().value;
        if (oldest !== undefined) this.drawings.delete(oldest);
      }
    }
    if (parts & PartBit.custom) layer.custom = this.interned(r);
    return { layer, childCount };
  }

  private value(r: Reader): ShaderValue {
    const type = r.u8();
    switch (type) {
      case 0:
        return { type: "number", value: r.f32() };
      case 1:
        return { type: "bool", value: r.u8() !== 0 };
      case 2:
        return { type: "text", value: r.string() };
      case 3:
        return { type: "color", value: r.rgba() };
      case 4:
        return { type: "point", value: r.pair() };
      case 5:
        return { type: "size", value: r.pair() };
      case 6:
        return { type: "other", value: r.string() };
      default:
        throw new FrameFormatError(`unknown value type ${type}`);
    }
  }
}

/** Every layer of a frame, in drawing order. */
export function* walk(layers: readonly Layer[]): Generator<Layer> {
  for (const layer of layers) {
    yield layer;
    yield* walk(layer.children);
  }
}
