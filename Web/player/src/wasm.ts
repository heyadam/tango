// The engine compiled to WebAssembly (`Web/dist/engine.wasm`, `Web/Sources/PaperWeb`), as
// an `Engine`: what `PrototypeHost` does around a runtime on a phone, done by the page.
// Bytes cross through the module's memory: the page asks for room (`tango_alloc`), writes,
// passes address and length, and frees. Views of the memory are made afresh after every
// call, since the memory may have grown (which detaches every older view).

import type { Engine } from "./host.ts";
import { wasiImportsFor } from "./wasi.ts";

/** What a patch asked the device to do (`DeviceEffect`). */
export type Effect =
  | { type: "haptic"; style: string }
  | { type: "sound"; name: string; volume: number }
  | { type: "capturePhoto" };

/** The services a prototype asks for (`Runtime.capabilities`), one bit each. */
export const Capability = { camera: 1, microphone: 2, location: 4, clock: 8, appearance: 16, motion: 32 } as const;

export type TextMeasure = (
  text: string,
  fontSize: number,
  weight: number,
  family: string,
  italic: boolean,
  maxWidth: number | null,
) => { width: number; height: number } | null;

export interface WasmEngineOptions {
  /** The engine's catalogs by name (`lucide`, `material-symbols`, `google-fonts`), as JSON text. */
  catalogs?: Record<string, string>;
  /** The extensions the prototype uses, each as its files by path (`extension.json`,
   * `patches/count.js`…). Their patches and drawn views run their scripts in the engine. */
  extensions?: ReadonlyArray<Record<string, Uint8Array>>;
  /** Text measured as the renderer draws it (`Renderer.measureText`). Without one the engine guesses. */
  measureText?: TextMeasure;
  /** A document asset's bytes, for answers the document carries (a Poly Haven listing). */
  asset?: (name: string) => Uint8Array | null;
  /** Keeps a picture that came back from a request under `name` (`fetched:<id>`), for the
   * image provider to show; resolves false when the bytes are not a picture it can decode. */
  keepPicture?: (name: string, bytes: Uint8Array, type: string) => Promise<boolean>;
  /** Told what patches asked the device to do, after each tick. */
  onEffect?: (effect: Effect) => void;
  /** Told when the services the prototype asks for change (`Capability` bits). */
  onCapabilities?: (bits: number) => void;
  /** The module's console output and its `log` calls. */
  log?: (text: string) => void;
  fetch?: typeof fetch;
  WebSocket?: typeof WebSocket;
}

interface Exports {
  memory: WebAssembly.Memory;
  _initialize(): void;
  tango_alloc(length: number): number;
  tango_free(pointer: number): void;
  tango_result_length(): number;
  tango_catalog(name: number, nameLength: number, data: number, dataLength: number): void;
  tango_extension(pointer: number, length: number): number;
  tango_load(pointer: number, length: number): number;
  tango_error(): number;
  tango_restart(): void;
  tango_tick(dt: number): number;
  tango_effects(): number;
  tango_wants_frame(): number;
  tango_is_editing_text(): number;
  tango_uses_hover(): number;
  tango_capabilities(): number;
  tango_touch(phase: number, id: number, x: number, y: number): void;
  tango_hover(present: number, x: number, y: number): void;
  tango_key(down: number, name: number, length: number): void;
  tango_text(text: number, length: number): void;
  tango_delete_backward(): void;
  tango_submit(): void;
  tango_pinch_began(x: number, y: number): void;
  tango_pinch_changed(scale: number, rotation: number): void;
  tango_pinch_ended(): void;
  tango_set_device_number(key: number, keyLength: number, value: number): void;
  tango_set_device_bool(key: number, keyLength: number, value: number): void;
  tango_set_device_text(key: number, keyLength: number, text: number, textLength: number): void;
  tango_device_event(key: number, keyLength: number): void;
  tango_complete(
    id: number, idLength: number, status: number, headers: number, headersLength: number,
    body: number, bodyLength: number, hasError: number, error: number, errorLength: number,
  ): void;
  tango_socket_event(id: number, idLength: number, kind: number, text: number, textLength: number): void;
  tango_video_duration(name: number, length: number, seconds: number): void;
  tango_video_unplayable(name: number, length: number): void;
  tango_fonts_changed(): void;
}

/** What the module hands the page for a Network Request patch (`WebPlayer.requestJSON`). */
export interface RequestOut {
  id: string;
  url: string;
  method: string;
  headers: Record<string, string>;
  body: string;
  timeout: number;
  /** The only hosts the request and its redirects may reach (Poly Haven's). */
  hosts?: string[];
  /** A document asset that answers it, when the document has it. */
  listing?: string;
}

interface SocketOut {
  id: string;
  action: "connect" | "send" | "close";
  url?: string;
  headers?: Record<string, string>;
  text?: string;
}

export interface Answer {
  status: number;
  headers: Record<string, string>;
  body: Uint8Array;
  error?: string;
}

/** The largest answer a Network Request patch keeps (`PrototypeNetwork.largestAnswer`). */
export const LARGEST_ANSWER = 10_000_000;
/** Headers a prototype may not set (`PrototypeNetwork.forbiddenHeaders`). */
const FORBIDDEN_HEADERS = new Set([
  "host", "content-length", "connection", "cookie", "cookie2", "origin", "transfer-encoding",
  "upgrade", "te", "trailer", "keep-alive", "expect", "proxy-authorization", "proxy-connection", "user-agent",
]);
const METHODS = new Set(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]);
const HEADER_NAME = /^[A-Za-z0-9!#$%&'*+.^_`|~-]+$/;

const encoder = new TextEncoder();
const decoder = new TextDecoder();

export class WasmEngine implements Engine {
  /** Called when something arrived that needs a frame (an answer, a socket's message). */
  onWake: (() => void) | null = null;
  private readonly exports: Exports;
  private readonly options: WasmEngineOptions;
  private readonly requests = new Map<string, AbortController>();
  private readonly sockets = new Map<string, WebSocket>();
  private capabilityBits = -1;
  private disposed = false;

  private constructor(exports: Exports, options: WasmEngineOptions) {
    this.exports = exports;
    this.options = options;
  }

  /** Compiles `wasm` (bytes or an already compiled module), gives it the catalogs and starts
   * `document` (document.json). Rejects with the engine's words when the document cannot be read. */
  static async create(wasm: BufferSource | WebAssembly.Module, document: string | Uint8Array, options: WasmEngineOptions = {}): Promise<WasmEngine> {
    const module = wasm instanceof WebAssembly.Module ? wasm : await WebAssembly.compile(wasm);
    let engine: WasmEngine | null = null;
    let memory: WebAssembly.Memory | null = null;
    const getMemory = (): WebAssembly.Memory => {
      if (!memory) throw new Error("The engine's memory is not ready");
      return memory;
    };
    const log = options.log ?? ((text: string) => console.log(`[tango] ${text}`));
    const pending = ["", "", ""];
    const tango: WebAssembly.ModuleImports = {
      measure_text: (text: number, textLength: number, fontSize: number, weight: number, family: number, familyLength: number, italic: number, maxWidth: number, out: number): number =>
        engine ? engine.measure(text, textLength, fontSize, weight, family, familyLength, italic, maxWidth, out) : 0,
      request: (pointer: number, length: number): void => engine?.request(pointer, length),
      socket: (pointer: number, length: number): void => engine?.socket(pointer, length),
      log: (pointer: number, length: number): void => log(decoder.decode(new Uint8Array(getMemory().buffer, pointer, length))),
    };
    const imports: WebAssembly.Imports = {
      tango,
      wasi_snapshot_preview1: wasiImportsFor(module, {
        memory: getMemory,
        write: (fd, text) => {
          const lines = (pending[fd] + text).split("\n");
          pending[fd] = lines.pop() ?? "";
          for (const line of lines) log(line);
        },
      }),
    };
    const instance = await WebAssembly.instantiate(module, imports);
    const exports = instance.exports as unknown as Exports;
    memory = exports.memory;
    exports._initialize();
    engine = new WasmEngine(exports, options);
    for (const [name, text] of Object.entries(options.catalogs ?? {})) {
      engine.withBytes(encoder.encode(name), (n, nl) => engine!.withBytes(encoder.encode(text), (d, dl) => exports.tango_catalog(n, nl, d, dl)));
    }
    for (const files of options.extensions ?? []) {
      const encoded: Record<string, string> = {};
      for (const [path, data] of Object.entries(files)) encoded[path] = base64(data);
      if (engine.withBytes(encoder.encode(JSON.stringify(encoded)), (p, l) => exports.tango_extension(p, l)) === 0) {
        throw new Error(engine.read(exports.tango_error(), exports.tango_result_length()) || "An extension could not be read.");
      }
    }
    const bytes = typeof document === "string" ? encoder.encode(document) : document;
    const views = engine.withBytes(bytes, (p, l) => exports.tango_load(p, l));
    if (views < 0) {
      const pointer = exports.tango_error();
      throw new Error(engine.read(pointer, exports.tango_result_length()) || "The prototype could not be read.");
    }
    return engine;
  }

  // MARK: Frames

  tick(dt: number): Uint8Array {
    const e = this.exports;
    const pointer = e.tango_tick(dt);
    const length = e.tango_result_length();
    // Effects first: answering them may grow the memory, which would detach a view made now.
    this.drainEffects();
    const bits = e.tango_capabilities();
    if (bits !== this.capabilityBits) {
      this.capabilityBits = bits;
      this.options.onCapabilities?.(bits);
    }
    return new Uint8Array(e.memory.buffer, pointer, length);
  }

  private drainEffects(): void {
    const pointer = this.exports.tango_effects();
    const text = this.read(pointer, this.exports.tango_result_length());
    if (text === "[]" || text === "") return;
    let effects: Effect[];
    try {
      effects = JSON.parse(text) as Effect[];
    } catch {
      return;
    }
    for (const effect of effects) this.options.onEffect?.(effect);
  }

  get wantsAnotherFrame(): boolean {
    return this.exports.tango_wants_frame() !== 0;
  }

  get capabilities(): number {
    return this.exports.tango_capabilities();
  }

  isEditingText(): boolean {
    return this.exports.tango_is_editing_text() !== 0;
  }

  usesHover(): boolean {
    return this.exports.tango_uses_hover() !== 0;
  }

  restart(): void {
    this.cancelAll();
    this.exports.tango_restart();
  }

  // MARK: Input

  touchBegan(id: number, x: number, y: number): void {
    this.exports.tango_touch(0, id, x, y);
  }
  touchChanged(id: number, x: number, y: number): void {
    this.exports.tango_touch(1, id, x, y);
  }
  touchEnded(id: number, x: number, y: number): void {
    this.exports.tango_touch(2, id, x, y);
  }
  touchCancelled(id: number): void {
    this.exports.tango_touch(3, id, 0, 0);
  }
  hover(x: number | null, y: number | null): void {
    if (x === null || y === null) this.exports.tango_hover(0, 0, 0);
    else this.exports.tango_hover(1, x, y);
  }
  keyDown(key: string): void {
    this.withText(key, (p, l) => this.exports.tango_key(1, p, l));
  }
  keyUp(key: string): void {
    this.withText(key, (p, l) => this.exports.tango_key(0, p, l));
  }
  text(s: string): void {
    this.withText(s, (p, l) => this.exports.tango_text(p, l));
  }
  deleteBackward(): void {
    this.exports.tango_delete_backward();
  }
  submit(): void {
    this.exports.tango_submit();
  }
  pinchBegan(x: number, y: number): void {
    this.exports.tango_pinch_began(x, y);
  }
  pinchChanged(scale: number, rotation: number): void {
    this.exports.tango_pinch_changed(scale, rotation);
  }
  pinchEnded(): void {
    this.exports.tango_pinch_ended();
  }

  // MARK: The device

  /** A value from the device (`clock.hours`, `device.dark`), for Device patches. */
  setDevice(key: string, value: number | boolean | string): void {
    this.withText(key, (k, kl) => {
      if (typeof value === "number") this.exports.tango_set_device_number(k, kl, value);
      else if (typeof value === "boolean") this.exports.tango_set_device_bool(k, kl, value ? 1 : 0);
      else this.withText(value, (t, tl) => this.exports.tango_set_device_text(k, kl, t, tl));
    });
  }

  deviceEvent(key: string): void {
    this.withText(key, (k, kl) => this.exports.tango_device_event(k, kl));
  }

  videoDuration(name: string, seconds: number): void {
    if (!(Number.isFinite(seconds) && seconds > 0)) return;
    this.withText(name, (p, l) => this.exports.tango_video_duration(p, l, seconds));
  }

  videoUnplayable(name: string): void {
    this.withText(name, (p, l) => this.exports.tango_video_unplayable(p, l));
  }

  /** A font finished loading: text is measured again on the next frame. */
  fontsChanged(): void {
    this.exports.tango_fonts_changed();
  }

  /** Ends requests in flight and closes sockets: nothing answers a prototype that is gone. */
  dispose(): void {
    this.disposed = true;
    this.cancelAll();
  }

  private cancelAll(): void {
    for (const controller of this.requests.values()) controller.abort();
    this.requests.clear();
    for (const socket of this.sockets.values()) socket.close();
    this.sockets.clear();
  }

  // MARK: Imports

  private measure(text: number, textLength: number, fontSize: number, weight: number, family: number, familyLength: number, italic: number, maxWidth: number, out: number): number {
    const measure = this.options.measureText;
    if (!measure) return 0;
    const size = measure(this.read(text, textLength), fontSize, weight, this.read(family, familyLength), italic !== 0, Number.isNaN(maxWidth) ? null : maxWidth);
    if (!size || !Number.isFinite(size.width) || !Number.isFinite(size.height)) return 0;
    const view = new DataView(this.exports.memory.buffer);
    view.setFloat64(out, size.width, true);
    view.setFloat64(out + 8, size.height, true);
    return 1;
  }

  private request(pointer: number, length: number): void {
    let request: RequestOut;
    try {
      request = JSON.parse(this.read(pointer, length)) as RequestOut;
    } catch {
      return;
    }
    const controller = new AbortController();
    this.requests.set(request.id, controller);
    // Never answered inside the tick that asked: the runtime is in the middle of a frame.
    void Promise.resolve()
      .then(() => this.perform(request, controller.signal))
      .catch((error: unknown) => failure(error))
      .then((answer) => {
        if (this.requests.get(request.id) !== controller) return;
        this.requests.delete(request.id);
        if (!this.disposed) this.complete(request.id, answer);
      });
  }

  /** Sends a request as `PrototypeNetwork` does: http(s) only, no cookies or cache, the
   * headers a page may set, a body for methods other than GET and HEAD, 10 MB at most. */
  private async perform(request: RequestOut, signal: AbortSignal): Promise<Answer> {
    if (request.listing) {
      const kept = this.options.asset?.(request.listing);
      if (kept) return { status: 200, headers: { "content-type": "application/json" }, body: kept };
    }
    let url: URL;
    try {
      url = new URL(request.url);
    } catch {
      return { status: 0, headers: {}, body: new Uint8Array(), error: "That is not a web address." };
    }
    if ((url.protocol !== "http:" && url.protocol !== "https:") || url.hostname === "") {
      return { status: 0, headers: {}, body: new Uint8Array(), error: "That is not a web address." };
    }
    if (request.hosts && !request.hosts.includes(url.hostname)) {
      return { status: 0, headers: {}, body: new Uint8Array(), error: "That is not a web address." };
    }
    const method = METHODS.has(request.method.trim().toUpperCase()) ? request.method.trim().toUpperCase() : "GET";
    const headers = new Headers();
    let hasContentType = false;
    for (const [name, value] of Object.entries(request.headers)) {
      const lowered = name.toLowerCase();
      if (!HEADER_NAME.test(name) || FORBIDDEN_HEADERS.has(lowered) || lowered.startsWith("proxy-") || lowered.startsWith("sec-")) continue;
      if (/[\u0000-\u001f\u007f]/.test(value)) continue;
      if (lowered === "content-type") hasContentType = true;
      try {
        headers.set(name, value);
      } catch {
        // A value the browser refuses is left out, as one with a line break is.
      }
    }
    let body: string | undefined;
    if (method !== "GET" && method !== "HEAD" && request.body !== "") {
      body = request.body;
      if (!hasContentType) headers.set("Content-Type", "application/json");
    }
    const seconds = request.timeout > 0 ? request.timeout : 60;
    const timedOut = new AbortController();
    const timer = setTimeout(() => timedOut.abort(), seconds * 1000);
    const both = anySignal([signal, timedOut.signal]);
    try {
      const fetcher = this.options.fetch ?? fetch;
      const response = await fetcher(url.href, {
        method,
        headers,
        body,
        credentials: "omit",
        cache: "no-store",
        redirect: "follow",
        referrerPolicy: "no-referrer",
        signal: both,
      });
      // A redirect may only go where the request could: a web address, and a service's own hosts.
      if (response.redirected) {
        const final = new URL(response.url);
        if ((final.protocol !== "http:" && final.protocol !== "https:") || (request.hosts && !request.hosts.includes(final.hostname))) {
          return { status: 0, headers: {}, body: new Uint8Array(), error: "That is not a web address." };
        }
      }
      const named: Record<string, string> = {};
      response.headers.forEach((value, name) => {
        named[name.toLowerCase()] = value;
      });
      const declared = Number(response.headers.get("content-length") ?? "NaN");
      if (Number.isFinite(declared) && declared > LARGEST_ANSWER) {
        return { status: 0, headers: named, body: new Uint8Array(), error: "The answer was too large." };
      }
      const bytes = await readCapped(response, LARGEST_ANSWER);
      if (!bytes) return { status: 0, headers: named, body: new Uint8Array(), error: "The answer was too large." };
      // A picture is kept for the patch's Image output to name, as `PictureStore.settle` does.
      if ((named["content-type"] ?? "").toLowerCase().startsWith("image/") && this.options.keepPicture) {
        const kept = await this.options.keepPicture(`fetched:${request.id.toUpperCase()}`, bytes, named["content-type"]!);
        if (!kept) named["content-type"] = "application/octet-stream";
      }
      return { status: response.status, headers: named, body: bytes };
    } catch (error) {
      if (timedOut.signal.aborted) return { status: 0, headers: {}, body: new Uint8Array(), error: "The request timed out." };
      return failure(error);
    } finally {
      clearTimeout(timer);
    }
  }

  private complete(id: string, answer: Answer): void {
    const e = this.exports;
    this.withText(id, (i, il) =>
      this.withText(JSON.stringify(answer.headers), (h, hl) =>
        this.withBytes(answer.body, (b, bl) =>
          this.withText(answer.error ?? "", (r, rl) => e.tango_complete(i, il, answer.status, h, hl, b, bl, answer.error !== undefined ? 1 : 0, r, rl)),
        ),
      ),
    );
    this.onWake?.();
  }

  private socket(pointer: number, length: number): void {
    let request: SocketOut;
    try {
      request = JSON.parse(this.read(pointer, length)) as SocketOut;
    } catch {
      return;
    }
    const id = request.id;
    if (request.action === "send") {
      const socket = this.sockets.get(id);
      try {
        socket?.send(request.text ?? "");
      } catch (error) {
        this.socketEnded(id, 3, error instanceof Error ? error.message : "The message could not be sent.");
      }
      return;
    }
    if (request.action === "close") {
      const socket = this.sockets.get(id);
      this.sockets.delete(id);
      socket?.close();
      return;
    }
    // Connect. Browsers send no headers of a page's own on the handshake: they are left out.
    let url: URL | null = null;
    try {
      url = new URL(request.url ?? "");
    } catch {
      url = null;
    }
    if (!url || (url.protocol !== "ws:" && url.protocol !== "wss:") || url.hostname === "") {
      queueMicrotask(() => this.socketEnded(id, 3, "That is not a ws or wss address."));
      return;
    }
    const Socket = this.options.WebSocket ?? (typeof WebSocket !== "undefined" ? WebSocket : null);
    if (!Socket) {
      queueMicrotask(() => this.socketEnded(id, 3, "WebSockets are not available here."));
      return;
    }
    let socket: WebSocket;
    try {
      socket = new Socket(url.href);
    } catch (error) {
      queueMicrotask(() => this.socketEnded(id, 3, error instanceof Error ? error.message : "Could not connect."));
      return;
    }
    socket.binaryType = "arraybuffer";
    this.sockets.set(id, socket);
    let opened = false;
    socket.onopen = () => {
      if (this.sockets.get(id) !== socket) return;
      opened = true;
      this.socketEvent(id, 0, "");
    };
    socket.onmessage = (event: MessageEvent) => {
      if (this.sockets.get(id) !== socket) return;
      const data: unknown = event.data;
      const text = typeof data === "string" ? data : data instanceof ArrayBuffer ? decoder.decode(new Uint8Array(data)) : String(data);
      this.socketEvent(id, 1, text);
    };
    socket.onclose = (event: CloseEvent) => {
      if (this.sockets.get(id) !== socket) return;
      const normal = event.code === 1000 || event.code === 1001 || event.code === 1005;
      if (opened && normal) this.socketEnded(id, 2, "");
      else if (!opened) this.socketEnded(id, 3, "Could not connect to the server.");
      else this.socketEnded(id, 3, event.reason || `The server closed the connection (${event.code}).`);
    };
  }

  private socketEnded(id: string, kind: number, text: string): void {
    this.sockets.delete(id);
    this.socketEvent(id, kind, text);
  }

  private socketEvent(id: string, kind: number, text: string): void {
    if (this.disposed) return;
    this.withText(id, (i, il) => this.withText(text, (t, tl) => this.exports.tango_socket_event(i, il, kind, t, tl)));
    this.onWake?.();
  }

  // MARK: Memory

  /** UTF-8 the module wrote. */
  private read(pointer: number, length: number): string {
    if (!pointer || length <= 0) return "";
    return decoder.decode(new Uint8Array(this.exports.memory.buffer, pointer, length));
  }

  private withText<T>(text: string, body: (pointer: number, length: number) => T): T {
    return this.withBytes(encoder.encode(text), body);
  }

  /** Copies `bytes` into the module for the length of `body`. */
  private withBytes<T>(bytes: Uint8Array, body: (pointer: number, length: number) => T): T {
    const e = this.exports;
    const pointer = e.tango_alloc(bytes.length);
    try {
      new Uint8Array(e.memory.buffer, pointer, bytes.length).set(bytes);
      return body(pointer, bytes.length);
    } finally {
      e.tango_free(pointer);
    }
  }
}

function failure(error: unknown): Answer {
  const words = error instanceof Error ? error.message : String(error);
  return {
    status: 0,
    headers: {},
    body: new Uint8Array(),
    // A browser says no more than "Failed to fetch" for a server that does not allow pages
    // to read its answers (CORS), which is the usual reason here.
    error: `The request failed (${words}). In a browser, a server must allow web pages to read its answers (CORS).`,
  };
}

function anySignal(signals: AbortSignal[]): AbortSignal {
  const any = (AbortSignal as unknown as { any?: (signals: AbortSignal[]) => AbortSignal }).any;
  if (any) return any(signals);
  const controller = new AbortController();
  for (const signal of signals) signal.addEventListener("abort", () => controller.abort(), { once: true });
  return controller.signal;
}

/** The body, or null once it passes `limit` bytes (the rest is not read). */
async function readCapped(response: Response, limit: number): Promise<Uint8Array | null> {
  if (!response.body) {
    const whole = new Uint8Array(await response.arrayBuffer());
    return whole.length > limit ? null : whole;
  }
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > limit) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const chunk of chunks) {
    out.set(chunk, at);
    at += chunk.length;
  }
  return out;
}

/** Bytes as base64, in a page or in Node. */
function base64(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}
