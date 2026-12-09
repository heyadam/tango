// The page around a running prototype: the canvas, pointer and keyboard input turned into
// the engine's touches and keys, a hidden text input for typing (so a phone shows its
// keyboard), the frame loop, and an optional drawn iPhone around the screen.

import { type Frame, FrameDecoder } from "./frame.ts";
import { keyName } from "./keys.ts";
import type { Providers } from "./providers.ts";
import { Renderer } from "./renderer.ts";
import { type Fit, toScreenPoint } from "./viewport.ts";

/** What runs the prototype: the engine compiled to WebAssembly, or recorded frames. */
export interface Engine {
  /** Advances by `dt` seconds and returns the frame (Web/FRAME_FORMAT.md). */
  tick(dt: number): Uint8Array;
  touchBegan(id: number, x: number, y: number): void;
  touchChanged(id: number, x: number, y: number): void;
  touchEnded(id: number, x: number, y: number): void;
  touchCancelled(id: number): void;
  /** The pointer over the screen, in points, or null when it left. */
  hover(x: number | null, y: number | null): void;
  keyDown(key: string): void;
  keyUp(key: string): void;
  text(s: string): void;
  deleteBackward(): void;
  submit(): void;
  pinchBegan(x: number, y: number): void;
  /** Scale since the pinch began, and rotation in degrees, clockwise. */
  pinchChanged(scale: number, rotation: number): void;
  pinchEnded(): void;
  isEditingText(): boolean;
  /** Whether a view reacts to a pointer over it; when false, plain mouse moves are not sent. */
  usesHover?(): boolean;
}

export interface HostOptions {
  providers?: Providers;
  /** A dark iPhone around the screen, with its corners and Dynamic Island. On by default. */
  device?: boolean;
  /** Space around the screen, in CSS pixels (16, as the Mac Viewer keeps). */
  margin?: number;
}

/** The iPhone the examples are made for: its screen's corners and its island, in points. */
const DEVICE_CORNER_RADIUS = 62;
const BEZEL = 12;
const ISLAND = { y: 13, width: 128, height: 39 };
/** The longest step a frame takes, so a tab coming back does not jump the prototype. */
const MAX_DT = 1 / 20;
/** One character kept in the hidden field, so Backspace always has something to delete. */
const SENTINEL = "​";

export class PlayerHost {
  readonly renderer: Renderer;
  readonly decoder = new FrameDecoder();
  private readonly engine: Engine;
  private readonly container: HTMLElement;
  private readonly canvas: HTMLCanvasElement;
  private readonly input: HTMLInputElement;
  private readonly bezel: HTMLDivElement;
  private readonly island: HTMLDivElement;
  private readonly device: boolean;
  private readonly margin: number;
  private current: Frame | null = null;
  private raf = 0;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private lastTime: number | null = null;
  private wantsTick = true;
  private running = false;
  /** Pointer ids to the engine's touch ids: the mouse is 0, fingers count from 1. */
  private readonly touches = new Map<number, number>();
  private nextTouch = 1;
  private pinch: { scale: number; timer: ReturnType<typeof setTimeout> | null } | null = null;
  private readonly cleanups: Array<() => void> = [];

  constructor(container: HTMLElement, engine: Engine, options: HostOptions = {}) {
    this.container = container;
    this.engine = engine;
    this.device = options.device ?? true;
    this.margin = options.margin ?? 16;
    const doc = container.ownerDocument;
    if (getComputedStyle(container).position === "static") container.style.position = "relative";

    this.bezel = doc.createElement("div");
    Object.assign(this.bezel.style, {
      position: "absolute",
      background: "#0b0b0c",
      boxShadow: "0 0 0 1.5px #3a3a3c, 0 20px 60px rgba(0,0,0,0.35)",
      pointerEvents: "none",
      display: "none",
    });
    this.canvas = doc.createElement("canvas");
    Object.assign(this.canvas.style, {
      position: "absolute",
      inset: "0",
      width: "100%",
      height: "100%",
      touchAction: "none",
      userSelect: "none",
      webkitUserSelect: "none",
      outline: "none",
    });
    this.canvas.tabIndex = 0;
    this.island = doc.createElement("div");
    Object.assign(this.island.style, { position: "absolute", background: "#000", pointerEvents: "none", display: "none" });
    // Typing goes through a real input so a phone shows its keyboard; it is kept out of sight.
    this.input = doc.createElement("input");
    this.input.type = "text";
    this.input.autocapitalize = "off";
    this.input.autocomplete = "off";
    this.input.spellcheck = false;
    this.input.setAttribute("aria-hidden", "true");
    Object.assign(this.input.style, {
      position: "absolute",
      left: "0",
      top: "0",
      width: "1px",
      height: "1px",
      opacity: "0",
      pointerEvents: "none",
      fontSize: "16px", // under 16px iOS zooms the page when it is focused
    });
    container.append(this.bezel, this.canvas, this.island, this.input);

    this.renderer = new Renderer(this.canvas, options.providers ?? {}, {
      screenCornerRadius: this.device ? DEVICE_CORNER_RADIUS : 0,
      margin: this.margin + (this.device ? BEZEL : 0),
    });
    this.renderer.onRestored = () => this.wake(false);
    this.listen();
    this.resize();
  }

  get frame(): Frame | null {
    return this.current;
  }

  start(): void {
    this.running = true;
    this.wake();
  }

  stop(): void {
    this.running = false;
    if (this.raf) cancelAnimationFrame(this.raf);
    if (this.timer) clearTimeout(this.timer);
    this.raf = 0;
    this.timer = null;
    this.lastTime = null;
  }

  /** Asks for a frame: with a tick (input arrived), or only a redraw. */
  wake(tick = true): void {
    if (tick) this.wantsTick = true;
    if (!this.running || this.raf) return;
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    this.raf = requestAnimationFrame(this.loop);
  }

  /** Ticks once by `dt` and draws, outside the loop (tests, the harness, stepping). */
  step(dt: number): Frame {
    const frame = this.decoder.decode(this.engine.tick(dt));
    this.current = frame;
    this.renderer.draw(frame);
    this.layoutDevice();
    return frame;
  }

  /** Draws a frame given from outside (a recording), without ticking. */
  show(frame: Frame): void {
    this.current = frame;
    this.renderer.draw(frame);
    this.layoutDevice();
  }

  /** Runs the next frame now, outside the animation frame callback. */
  private frameNow(): void {
    if (this.raf) {
      cancelAnimationFrame(this.raf);
      this.raf = 0;
    }
    this.wantsTick = true;
    this.loop(performance.now());
  }

  private readonly loop = (time: number): void => {
    this.raf = 0;
    const dt = this.lastTime === null ? 1 / 60 : Math.min(Math.max((time - this.lastTime) / 1000, 0), MAX_DT);
    this.lastTime = time;
    if (this.wantsTick) {
      const frame = this.decoder.decode(this.engine.tick(dt));
      this.current = frame;
      this.wantsTick = frame.wantsAnotherFrame;
    }
    if (this.current) this.renderer.draw(this.current, time);
    this.layoutDevice();
    this.syncTyping();
    if (!this.running) return;
    if (this.wantsTick || this.renderer.animating) {
      this.raf = requestAnimationFrame(this.loop);
      return;
    }
    // Idle: nothing asks for frames. A blinking caret wakes the loop only when it blinks.
    this.lastTime = null;
    const next = this.renderer.nextChange;
    if (next !== null) this.timer = setTimeout(() => {
      this.timer = null;
      this.wake(false);
    }, next);
  };

  private resize(): void {
    const rect = this.container.getBoundingClientRect();
    this.renderer.resize(rect.width, rect.height, window.devicePixelRatio || 1);
    if (this.current) this.renderer.draw(this.current);
    this.layoutDevice();
  }

  /** Puts the bezel and the island around where the screen was drawn. */
  private layoutDevice(): void {
    const fit = this.renderer.viewport;
    const frame = this.current;
    const show = this.device && fit !== null && frame !== null;
    this.bezel.style.display = show ? "block" : "none";
    this.island.style.display = show ? "block" : "none";
    if (!show || !fit || !frame) return;
    const s = fit.scale;
    Object.assign(this.bezel.style, {
      left: `${fit.x - BEZEL * s}px`,
      top: `${fit.y - BEZEL * s}px`,
      width: `${(frame.width + BEZEL * 2) * s}px`,
      height: `${(frame.height + BEZEL * 2) * s}px`,
      borderRadius: `${(DEVICE_CORNER_RADIUS + BEZEL) * s}px`,
    });
    Object.assign(this.island.style, {
      left: `${fit.x + ((frame.width - ISLAND.width) / 2) * s}px`,
      top: `${fit.y + ISLAND.y * s}px`,
      width: `${ISLAND.width * s}px`,
      height: `${ISLAND.height * s}px`,
      borderRadius: `${(ISLAND.height / 2) * s}px`,
    });
  }

  /** Focuses the hidden field while the prototype edits text, so a keyboard shows. */
  private syncTyping(): void {
    const editing = this.engine.isEditingText();
    const doc = this.container.ownerDocument;
    if (editing && doc.activeElement !== this.input) {
      this.input.value = SENTINEL;
      this.input.focus({ preventScroll: true });
    } else if (!editing && doc.activeElement === this.input) {
      this.input.blur();
      this.canvas.focus({ preventScroll: true });
    }
  }

  private point(event: { clientX: number; clientY: number }): { x: number; y: number; inside: boolean } | null {
    const fit: Fit | null = this.renderer.viewport;
    const frame = this.current;
    if (!fit || !frame) return null;
    const rect = this.canvas.getBoundingClientRect();
    const p = toScreenPoint(fit, event.clientX - rect.left, event.clientY - rect.top);
    return { ...p, inside: p.x >= 0 && p.y >= 0 && p.x <= frame.width && p.y <= frame.height };
  }

  private on<K extends keyof HTMLElementEventMap>(target: HTMLElement, type: K, handler: (event: HTMLElementEventMap[K]) => void, options?: AddEventListenerOptions): void {
    target.addEventListener(type, handler, options);
    this.cleanups.push(() => target.removeEventListener(type, handler, options));
  }

  private listen(): void {
    const canvas = this.canvas;
    const observer = new ResizeObserver(() => this.resize());
    observer.observe(this.container);
    this.cleanups.push(() => observer.disconnect());
    const media = window.matchMedia(`(resolution: ${window.devicePixelRatio}dppx)`);
    const dprChanged = (): void => this.resize();
    media.addEventListener("change", dprChanged);
    this.cleanups.push(() => media.removeEventListener("change", dprChanged));

    this.on(canvas, "contextmenu", (e) => e.preventDefault());
    this.on(canvas, "pointerdown", (e) => {
      if (e.pointerType === "mouse" && e.button !== 0) return;
      const p = this.point(e);
      if (!p || !p.inside) return;
      e.preventDefault();
      if (!this.engine.isEditingText()) canvas.focus({ preventScroll: true });
      canvas.setPointerCapture(e.pointerId);
      const id = e.pointerType === "mouse" ? 0 : this.nextTouch++;
      if (this.nextTouch > 1_000_000) this.nextTouch = 1;
      this.touches.set(e.pointerId, id);
      this.engine.touchBegan(id, p.x, p.y);
      this.wake();
    });
    this.on(canvas, "pointermove", (e) => {
      const p = this.point(e);
      if (!p) return;
      const id = this.touches.get(e.pointerId);
      if (id !== undefined) {
        // Coalesced events keep a fast drag's path; the engine samples per frame anyway.
        this.engine.touchChanged(id, p.x, p.y);
        this.wake();
      } else if (e.pointerType === "mouse" && this.engine.usesHover?.() !== false) {
        if (p.inside) this.engine.hover(p.x, p.y);
        else this.engine.hover(null, null);
        this.wake();
      }
    });
    const finish = (e: PointerEvent, cancelled: boolean): void => {
      const id = this.touches.get(e.pointerId);
      if (id === undefined) return;
      this.touches.delete(e.pointerId);
      const p = this.point(e);
      if (cancelled || !p) this.engine.touchCancelled(id);
      else this.engine.touchEnded(id, p.x, p.y);
      // A tap that starts typing must focus the field inside this event: a phone only
      // shows its keyboard for focus given while handling the person's own gesture.
      if (!cancelled && this.running) this.frameNow();
      this.wake();
    };
    this.on(canvas, "pointerup", (e) => finish(e, false));
    this.on(canvas, "pointercancel", (e) => finish(e, true));
    this.on(canvas, "pointerleave", (e) => {
      if (e.pointerType === "mouse" && !this.touches.has(e.pointerId)) {
        this.engine.hover(null, null);
        this.wake();
      }
    });

    // A trackpad pinch arrives as wheel events with ctrlKey held (Chrome, Firefox, Edge).
    this.on(
      canvas,
      "wheel",
      (e) => {
        if (!e.ctrlKey) return;
        e.preventDefault();
        const p = this.point(e);
        if (!p) return;
        if (!this.pinch) {
          if (!p.inside) return;
          this.pinch = { scale: 1, timer: null };
          this.engine.pinchBegan(p.x, p.y);
        }
        const pinch = this.pinch;
        pinch.scale = Math.max(pinch.scale * Math.exp(-e.deltaY / 100), 0.05);
        this.engine.pinchChanged(pinch.scale, 0);
        if (pinch.timer) clearTimeout(pinch.timer);
        pinch.timer = setTimeout(() => {
          this.pinch = null;
          this.engine.pinchEnded();
          this.wake();
        }, 150);
        this.wake();
      },
      { passive: false },
    );
    // Safari's trackpad gestures, which also carry rotation. Touchscreens send touches.
    type GestureEvent = UIEvent & { scale: number; rotation: number; clientX: number; clientY: number };
    const gesture = (type: string, handler: (e: GestureEvent) => void): void => {
      const listener = (e: Event): void => {
        if (this.touches.size > 0) return;
        e.preventDefault();
        handler(e as GestureEvent);
      };
      canvas.addEventListener(type, listener);
      this.cleanups.push(() => canvas.removeEventListener(type, listener));
    };
    gesture("gesturestart", (e) => {
      const p = this.point(e);
      if (!p || !p.inside) return;
      this.pinch = { scale: 1, timer: null };
      this.engine.pinchBegan(p.x, p.y);
      this.wake();
    });
    gesture("gesturechange", (e) => {
      if (!this.pinch) return;
      this.engine.pinchChanged(e.scale, e.rotation);
      this.wake();
    });
    gesture("gestureend", () => {
      if (!this.pinch) return;
      this.pinch = null;
      this.engine.pinchEnded();
      this.wake();
    });

    // Keys for Keyboard patches, while nothing is being typed.
    const keyHandler = (down: boolean) => (e: KeyboardEvent): void => {
      if (e.target === this.input || e.metaKey || e.ctrlKey || e.altKey) return;
      const name = keyName(e.key);
      if (name === null) return;
      if (down && e.repeat) return;
      e.preventDefault();
      if (down) this.engine.keyDown(name);
      else this.engine.keyUp(name);
      this.wake();
    };
    this.on(canvas, "keydown", keyHandler(true));
    this.on(canvas, "keyup", keyHandler(false));

    // Typing into a text field.
    this.on(this.input, "beforeinput", (e) => {
      if (e.isComposing) return;
      switch (e.inputType) {
        case "insertText":
        case "insertReplacementText":
          if (e.data) this.engine.text(e.data);
          break;
        case "insertFromPaste":
        case "insertFromDrop": {
          const text = e.dataTransfer?.getData("text/plain") ?? e.data;
          if (text) this.engine.text(text.replace(/\r?\n/g, " "));
          break;
        }
        case "insertLineBreak":
        case "insertParagraph":
          this.engine.submit();
          break;
        case "deleteContentBackward":
        case "deleteWordBackward":
        case "deleteSoftLineBackward":
        case "deleteHardLineBackward":
          this.engine.deleteBackward();
          break;
        default:
          break;
      }
      e.preventDefault();
      this.input.value = SENTINEL;
      this.wake();
    });
    this.on(this.input, "compositionend", (e) => {
      if (e.data) this.engine.text(e.data);
      this.input.value = SENTINEL;
      this.wake();
    });
    this.on(this.input, "keydown", (e) => {
      // An <input> fires no beforeinput for Return.
      if (e.key === "Enter" && !e.isComposing) {
        e.preventDefault();
        if (!e.repeat) this.engine.submit();
        this.wake();
      }
    });
  }

  dispose(): void {
    this.stop();
    for (const cleanup of this.cleanups) cleanup();
    this.renderer.dispose();
    this.bezel.remove();
    this.canvas.remove();
    this.island.remove();
    this.input.remove();
  }
}
