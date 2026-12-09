// Starts a shared prototype in a page (Web/BUNDLE.md): reads the bundle and the engine,
// makes the providers the renderer asks (pictures, videos, icons, shaders), loads the
// document's fonts, starts the engine and the page around it, and shows the poster until
// the first frame is drawn.

import { type Engine, PlayerHost } from "./host.ts";
import { lucideLineWidth, lucideProvider, parseIconName } from "./icons.ts";
import type { IconGlyph, Providers, ShaderTranslation, ShaderUniform } from "./providers.ts";
import { measureText, ownFontFamily, useOwnFontFamily } from "./text.ts";
import { catalogFamilies, fontAsset } from "./fonts.ts";
import { own, ownMap } from "./own.ts";
import { KeptPictures } from "./pictures.ts";
import { KeptVideos } from "./videos.ts";
import { DeviceServices } from "./device.ts";
import { WasmEngine } from "./wasm.ts";
import { sceneProvider } from "./scene/index.ts";

/** The bundle a shared page carries (Web/BUNDLE.md). */
export interface Bundle {
  version: number;
  title?: string;
  note?: string;
  width?: number;
  height?: number;
  poster?: string;
  document: string;
  assets?: Record<string, { type: string; data: string }>;
  shaders?: BundleShader[];
  symbols?: Record<string, BundleSymbol>;
  catalogs?: Record<string, string>;
  scenes?: Record<string, unknown>;
  prototype?: string;
  unsupported?: string[];
}

export interface BundleShader {
  source: string;
  fragment?: string;
  uniforms?: Array<{ name: string; input: string; kind: ShaderUniform["kind"]; default?: unknown }>;
  readsContent?: boolean;
  readsBehind?: boolean;
  animates?: boolean;
  problem?: string;
}

export interface BundleSymbol {
  box: [number, number, number, number];
  stroked?: string[];
  filled?: string[];
  lineWidth?: number;
  solid?: boolean;
}

export interface BootOptions {
  /** The bundle, or where to fetch it; else the page's `#tango-bundle` block. */
  bundle?: Bundle | string;
  /** The engine: its bytes (plain or gzipped), a compiled module, or where to fetch it;
   * else the page's `#tango-engine` block (gzipped, base64). */
  engine?: BufferSource | WebAssembly.Module | string;
  /** The iPhone drawn around the screen; on by default. */
  device?: boolean;
  margin?: number;
}

/** A prototype running in a page. */
export interface Player {
  readonly host: PlayerHost;
  readonly engine: WasmEngine;
  readonly bundle: Bundle;
  /** Milliseconds from `boot` to the first frame on screen. */
  readonly firstFrameTime: number;
  dispose(): void;
}

const TEXT = "font: 13px -apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif;";

export async function boot(element: HTMLElement, options: BootOptions = {}): Promise<Player> {
  const started = performance.now();
  const doc = element.ownerDocument;
  if (getComputedStyle(element).position === "static") element.style.position = "relative";
  let bundle: Bundle | null = null;
  let poster: HTMLImageElement | null = null;
  try {
    bundle = await readBundle(doc, options.bundle);
    poster = showPoster(element, bundle);
    if (!hasWebGL2(doc)) throw new PlayerError(NO_WEBGL);
    const [module, fonts] = await Promise.all([readEngine(doc, options.engine), loadFonts(doc, bundle)]);
    let host: PlayerHost | null = null;
    let device: DeviceServices | null = null;
    const assets = new Assets(bundle);
    const pictures = new Pictures(assets, () => host?.wake(false), (picture) => host?.renderer.forget(picture));
    let engine: WasmEngine;
    try {
      engine = await WasmEngine.create(module, bundle.document, {
        catalogs: bundle.catalogs ?? {},
        measureText: (text, size, weight, family, italic, maxWidth) => measureText(text, size, weight, family, italic, maxWidth),
        asset: (name) => assets.bytes(name),
        keepPicture: (name, bytes, type) => pictures.keep(name, bytes, type),
        onEffect: (effect) => device?.perform(effect),
        onCapabilities: (bits) => device?.sync(bits),
      });
    } catch (error) {
      throw new PlayerError(error instanceof Error ? error.message : "The prototype could not be started.");
    }
    if (fonts > 0) engine.fontsChanged();
    const providers = makeProviders(bundle, assets, pictures, engine, () => host?.wake(false), (source) => host?.renderer.forget(source));
    try {
      host = new PlayerHost(element, engine as Engine, { providers, device: options.device, margin: options.margin });
    } catch (error) {
      engine.dispose();
      throw /WebGL/i.test(error instanceof Error ? error.message : "") ? new PlayerError(NO_WEBGL) : error;
    }
    const running = host;
    engine.onWake = () => running.wake();
    let notes: HTMLElement | null = null;
    let ended = false;
    const end = (): void => {
      if (ended) return;
      ended = true;
      running.dispose();
      engine.dispose();
      device?.dispose();
      pictures.dispose();
      assets.dispose();
      notes?.remove();
    };
    // The engine failed (a trap, a frame it wrote wrong): nothing calls it again, and the
    // page shows what it shows when the prototype cannot start.
    const stopped = (error: unknown): void => {
      if (ended) return;
      console.error("[tango] The prototype stopped:", error);
      end();
      showPoster(element, bundle!);
      showFailure(element, "This prototype stopped.");
    };
    running.onFailure = stopped;
    engine.onFailure = stopped;
    device = new DeviceServices({ setDevice: (key, value) => engine.setDevice(key, value), wake: () => running.wake() }, {
      sound: (name) => assets.file(name),
    });
    device.sync(engine.capabilities);
    // The first frame now, then the loop.
    running.step(0);
    if (ended) throw new PlayerError("This prototype stopped.");
    running.start();
    const firstFrameTime = performance.now() - started;
    poster?.remove();
    notes = showNotes(element, bundle);
    return {
      host: running,
      engine,
      bundle,
      firstFrameTime,
      dispose: end,
    };
  } catch (error) {
    const words = error instanceof PlayerError ? error.message : `The prototype could not be started. ${error instanceof Error ? error.message : ""}`.trim();
    showFailure(element, words);
    console.error("[tango]", error);
    throw error;
  }
}

class PlayerError extends Error {}

// MARK: Reading the page

async function readBundle(doc: Document, given: Bundle | string | undefined): Promise<Bundle> {
  let bundle: unknown;
  if (typeof given === "string") {
    const response = await fetch(given);
    if (!response.ok) throw new PlayerError(`The prototype could not be loaded (${response.status}).`);
    bundle = await response.json();
  } else if (given) {
    bundle = given;
  } else {
    const block = doc.getElementById("tango-bundle");
    if (!block?.textContent) throw new PlayerError("This page has no prototype in it.");
    bundle = JSON.parse(block.textContent);
  }
  const b = bundle as Bundle;
  if (!b || typeof b.document !== "string") throw new PlayerError("This page's prototype is damaged.");
  if (b.version > 1) throw new PlayerError("This prototype was made by a newer Tango than this page knows.");
  return b;
}

async function readEngine(doc: Document, given: BootOptions["engine"]): Promise<WebAssembly.Module> {
  if (given instanceof WebAssembly.Module) return given;
  let bytes: Uint8Array;
  if (typeof given === "string") {
    const response = await fetch(given);
    if (!response.ok) throw new PlayerError(`The player's engine could not be loaded (${response.status}).`);
    bytes = new Uint8Array(await response.arrayBuffer());
  } else if (given) {
    bytes = given instanceof Uint8Array ? given : ArrayBuffer.isView(given) ? new Uint8Array(given.buffer, given.byteOffset, given.byteLength) : new Uint8Array(given);
  } else {
    const block = doc.getElementById("tango-engine");
    const text = block?.textContent?.trim();
    if (!text) throw new PlayerError("This page has no player engine in it.");
    bytes = fromBase64(text);
  }
  // gzip starts 1f 8b; a module starts "\0asm".
  if (bytes[0] === 0x1f && bytes[1] === 0x8b) bytes = await gunzip(bytes);
  try {
    return await WebAssembly.compile(bytes as BufferSource);
  } catch (error) {
    throw new PlayerError(`This browser could not run the prototype's engine. ${error instanceof Error ? error.message : ""}`.trim());
  }
}

export function fromBase64(text: string): Uint8Array {
  const fromBase64 = (Uint8Array as unknown as { fromBase64?: (s: string) => Uint8Array }).fromBase64;
  const clean = text.replace(/\s+/g, "");
  if (fromBase64) return fromBase64(clean);
  const binary = atob(clean);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

export async function gunzip(bytes: Uint8Array): Promise<Uint8Array> {
  if (typeof DecompressionStream === "undefined") throw new PlayerError("This browser is too old to show the prototype.");
  const stream = new Blob([bytes as BlobPart]).stream().pipeThrough(new DecompressionStream("gzip"));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}

const NO_WEBGL = "This browser cannot show the prototype: it needs WebGL 2.";

/** Whether WebGL 2 is there, asked before the engine is read. The probe's context is let go
 * at once: a page has only a few (Chrome 16), and each player needs its own. */
function hasWebGL2(doc: Document): boolean {
  try {
    const canvas = doc.createElement("canvas");
    canvas.width = 1;
    canvas.height = 1;
    const gl = canvas.getContext("webgl2");
    if (!gl) return false;
    gl.getExtension("WEBGL_lose_context")?.loseContext();
    return true;
  } catch {
    return false;
  }
}

// MARK: Assets

/** The bundle's assets, decoded once each when first asked for. */
class Assets {
  /** By name, own entries only: a document names them, and "constructor" is not one. */
  private readonly assets: Map<string, { type: string; data: string }>;
  private readonly decoded = new Map<string, Uint8Array>();
  private readonly urls = new Map<string, string>();

  constructor(bundle: Bundle) {
    this.assets = ownMap(bundle.assets);
  }

  /** The asset names. */
  get names(): IterableIterator<string> {
    return this.assets.keys();
  }

  type(name: string): string | null {
    const type = this.assets.get(name)?.type;
    return typeof type === "string" ? type : null;
  }

  bytes(name: string): Uint8Array | null {
    const known = this.decoded.get(name);
    if (known) return known;
    const asset = this.assets.get(name);
    if (!asset || typeof asset.data !== "string") return null;
    let bytes: Uint8Array;
    try {
      bytes = fromBase64(asset.data);
    } catch {
      return null;
    }
    this.decoded.set(name, bytes);
    return bytes;
  }

  file(name: string): { bytes: Uint8Array; type: string } | null {
    const bytes = this.bytes(name);
    const type = this.type(name);
    return bytes && type ? { bytes, type } : null;
  }

  url(name: string): string | null {
    const known = this.urls.get(name);
    if (known) return known;
    const file = this.file(name);
    if (!file) return null;
    const url = URL.createObjectURL(new Blob([file.bytes as BlobPart], { type: file.type }));
    this.urls.set(name, url);
    return url;
  }

  dispose(): void {
    for (const url of this.urls.values()) URL.revokeObjectURL(url);
    this.urls.clear();
  }
}

/** Pictures by the names views show them by: assets, and answers kept as `fetched:<id>`. */
class Pictures {
  private readonly assets: Assets;
  private readonly changed: () => void;
  private readonly ready = new Map<string, HTMLImageElement>();
  private readonly loading = new Set<string>();
  private readonly failed = new Set<string>();
  /** Answers kept as `fetched:<id>`: capped as `PictureStore` caps them, each one let go
   * taking its texture with it. */
  private readonly fetched: KeptPictures<HTMLImageElement>;

  constructor(assets: Assets, changed: () => void, forget: (picture: HTMLImageElement) => void) {
    this.assets = assets;
    this.changed = changed;
    this.fetched = new KeptPictures((image) => image.naturalWidth * image.naturalHeight * 4, forget);
  }

  picture(name: string): HTMLImageElement | null {
    const fetched = this.fetched.get(name);
    if (fetched) return fetched;
    const ready = this.ready.get(name);
    if (ready) return ready;
    if (this.loading.has(name) || this.failed.has(name)) return null;
    const file = this.assets.file(name);
    if (!file || !file.type.startsWith("image/")) return null;
    this.loading.add(name);
    void decodePicture(file.bytes, file.type).then((bitmap) => {
      this.loading.delete(name);
      if (bitmap) this.ready.set(name, bitmap);
      else this.failed.add(name);
      this.changed();
    });
    return null;
  }

  async keep(name: string, bytes: Uint8Array, type: string): Promise<boolean> {
    const bitmap = await decodePicture(bytes, type);
    if (!bitmap) return false;
    this.fetched.keep(name, bitmap);
    return true;
  }

  dispose(): void {
    this.fetched.clear();
    this.ready.clear();
  }
}

/** A picture decoded as an image element, which the renderer's upload premultiplies (an
 * ImageBitmap would not be: WebGL ignores its unpack settings for one). */
async function decodePicture(bytes: Uint8Array, type: string): Promise<HTMLImageElement | null> {
  if (typeof Image === "undefined") return null;
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type }));
  const image = new Image();
  image.src = url;
  try {
    await image.decode();
    return image;
  } catch {
    return null;
  } finally {
    URL.revokeObjectURL(url);
  }
}

// MARK: Fonts

/** Registers the fonts the document carries that `fontAsset` allows (families of the
 * Google Fonts catalog, never Apple's), each under its private name (`ownFontFamily`) with
 * its weight and style, and waits until they are ready. */
async function loadFonts(doc: Document, bundle: Bundle): Promise<number> {
  if (typeof FontFace === "undefined") return 0;
  const assets = new Assets(bundle);
  const families = catalogFamilies(own(bundle.catalogs, "google-fonts"));
  const loads: Array<Promise<number>> = [];
  for (const name of assets.names) {
    const font = fontAsset(name, families);
    const bytes = font ? assets.bytes(name) : null;
    if (!font || !bytes) continue;
    loads.push(
      (async () => {
        try {
          const face = new FontFace(ownFontFamily(font.family), bytes as BufferSource, { weight: font.weight, style: font.style });
          await face.load();
          doc.fonts.add(face);
          useOwnFontFamily(font.family);
          return 1;
        } catch {
          return 0;
        }
      })(),
    );
  }
  return (await Promise.all(loads)).reduce<number>((a, b) => a + b, 0);
}

// MARK: Providers

function makeProviders(
  bundle: Bundle,
  assets: Assets,
  pictures: Pictures,
  engine: WasmEngine,
  redraw: () => void,
  forget: (source: TexImageSource) => void,
): Providers {
  const symbols = ownMap(bundle.symbols);
  let lucide: ReturnType<typeof lucideProvider> | null | undefined;
  const fallbackLucide = (name: string, weight: number): IconGlyph | null => {
    if (lucide === undefined) {
      try {
        const catalog = own(bundle.catalogs, "lucide");
        lucide = catalog ? lucideProvider(JSON.parse(catalog)) : null;
      } catch {
        lucide = null;
      }
    }
    return lucide ? lucide(name, weight) : null;
  };
  const glyph = (symbol: BundleSymbol, weight: number): IconGlyph => {
    const [x, y, w, h] = symbol.box;
    // Lucide's lines thicken with the weight, as `LucideIcons.lineWidth` has them.
    const lineWidth = w === 24 && h === 24 && x === 0 && y === 0 ? lucideLineWidth(weight) : symbol.lineWidth ?? 2;
    return { viewBox: symbol.box, paths: symbol.stroked ?? [], fills: symbol.filled ?? [], lineWidth };
  };

  /** An SF Symbol's entry: under its name as the document has it, bare or (rarely) `sf:`. */
  const sfSymbol = (name: string): BundleSymbol | undefined => symbols.get(name) ?? symbols.get(`sf:${name}`);

  const shaders = new Map<string, ShaderTranslation | null>();
  for (const shader of bundle.shaders ?? []) {
    shaders.set(
      shader.source,
      shader.fragment && !shader.problem
        ? {
            fragment: shader.fragment,
            uniforms: (shader.uniforms ?? []).map((u) => ({ name: u.name, input: u.input, kind: u.kind, defaultValue: u.default })),
            readsContent: shader.readsContent ?? false,
            readsBehind: shader.readsBehind ?? false,
            animates: shader.animates ?? false,
          }
        : null,
    );
  }

  const videos = new KeptVideos<HTMLVideoElement>(
    (name) => {
      const url = assets.type(name)?.startsWith("video/") ? assets.url(name) : null;
      if (!url) {
        engine.videoUnplayable(name);
        return null;
      }
      const element = document.createElement("video");
      // iOS plays a video inline, and before a touch, only when it is muted and inline
      // before it has a source: as properties and as attributes.
      element.playsInline = true;
      element.muted = true;
      element.defaultMuted = true;
      element.setAttribute("playsinline", "");
      element.setAttribute("webkit-playsinline", "");
      element.setAttribute("muted", "");
      element.preload = "auto";
      element.crossOrigin = "anonymous";
      element.addEventListener("loadedmetadata", () => {
        engine.videoDuration(name, element.duration);
        engine.onWake?.();
      });
      element.addEventListener("loadeddata", redraw);
      element.addEventListener("seeked", redraw);
      element.addEventListener("error", () => {
        // Not one let go below, whose source was taken away.
        if (!element.hasAttribute("src")) return;
        engine.videoUnplayable(name);
        engine.onWake?.();
      });
      element.src = url;
      return element;
    },
    (element) => {
      forget(element);
      element.removeAttribute("src");
      element.load();
    },
  );
  return {
    image: (name) => pictures.picture(name),
    video: (name, key) => videos.get(name, key),
    videosShown: (shown) => videos.frameShowed(shown),
    icons: (name, weight) => {
      const icon = parseIconName(name);
      const symbol = icon?.set === "sf" ? sfSymbol(icon.name) : symbols.get(name.trim());
      if (symbol) return glyph(symbol, weight);
      return fallbackLucide(name, weight);
    },
    // An SF Symbol is drawn as the stand-in the Mac chose; the icon provider finds it by
    // the SF name it is kept under.
    substituteSymbol: (sfName) => {
      const symbol = sfSymbol(sfName);
      return symbol ? { name: `sf:${sfName}`, filled: symbol.solid ?? false } : null;
    },
    shader: (source) => shaders.get(source) ?? null,
    // 3D scenes, from what the Mac baked (Web/SCENES.md); drawn once decoded.
    ...(bundle.scenes && typeof bundle.scenes === "object" && Object.keys(bundle.scenes).length ? { scene: sceneProvider(bundle.scenes, { onReady: redraw }) } : {}),
  };
}

// MARK: What the page shows around it

function showPoster(element: HTMLElement, bundle: Bundle): HTMLImageElement | null {
  if (!bundle.poster) return null;
  const image = element.ownerDocument.createElement("img");
  image.src = bundle.poster;
  image.alt = bundle.title ?? "";
  Object.assign(image.style, { position: "absolute", inset: "0", width: "100%", height: "100%", objectFit: "contain", pointerEvents: "none" });
  element.append(image);
  return image;
}

function showFailure(element: HTMLElement, words: string): void {
  const doc = element.ownerDocument;
  const box = doc.createElement("div");
  box.setAttribute("role", "status");
  box.style.cssText = `position:absolute;left:50%;bottom:24px;transform:translateX(-50%);max-width:min(420px,90%);padding:10px 14px;border-radius:10px;background:rgba(30,30,32,0.88);color:#fff;text-align:center;${TEXT}`;
  box.textContent = words;
  element.append(box);
}

/** A small "i" in the corner: what the web does not run. The designer's note is the page's to
 *  show (it sits under the player), so it is not repeated here. */
function showNotes(element: HTMLElement, bundle: Bundle): HTMLElement | null {
  const lines = bundle.unsupported ?? [];
  if (lines.length === 0) return null;
  const doc = element.ownerDocument;
  const wrap = doc.createElement("div");
  wrap.style.cssText = "position:absolute;right:12px;top:12px;z-index:2;display:flex;flex-direction:column;align-items:flex-end;gap:6px;";
  const button = doc.createElement("button");
  button.type = "button";
  button.textContent = "i";
  button.title = "About this prototype";
  button.setAttribute("aria-expanded", "false");
  button.style.cssText = `width:26px;height:26px;border-radius:13px;border:none;cursor:pointer;background:rgba(120,120,128,0.24);color:inherit;font:italic 600 14px Georgia, serif;`;
  const panel = doc.createElement("div");
  panel.hidden = true;
  panel.style.cssText = `max-width:260px;padding:10px 12px;border-radius:10px;background:rgba(30,30,32,0.9);color:#fff;${TEXT}line-height:1.4;`;
  for (const line of lines) {
    const p = doc.createElement("p");
    p.style.margin = "0 0 4px";
    p.textContent = line;
    panel.append(p);
  }
  button.addEventListener("click", () => {
    panel.hidden = !panel.hidden;
    button.setAttribute("aria-expanded", String(!panel.hidden));
  });
  wrap.append(button, panel);
  element.append(wrap);
  return wrap;
}
