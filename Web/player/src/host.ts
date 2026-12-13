// The page around a running prototype: the canvas, pointer and keyboard input turned into
// the engine's touches and keys, a hidden text input for typing (so a phone shows its
// keyboard), the frame loop, and an optional drawn iPhone around the screen.
//
// The canvas draws the whole box but takes no input: a transparent element exactly over
// the drawn screen does (`screen`), with `touch-action: none`. So a finger that comes down
// on the screen drives the prototype, and one that comes down beside it (the bezel, the
// margin) scrolls and zooms the page as on any page. A wheel or trackpad scroll is the
// page's too: the Mac Viewer gives a prototype no scroll wheel (its scroll views follow a
// drag); a pinch over the screen (Control-wheel, Safari's gestures) is the prototype's.

import { type Frame, FrameDecoder } from "./frame.ts";
import { SENTINEL, consumesKey, keyName, pastedText, textEdit } from "./keys.ts";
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
  /** Whether a Keyboard patch listens: then keys the page would use (Tab, Space, arrows)
   * are kept from it while the prototype has focus. */
  usesKeys?(): boolean;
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

export class PlayerHost {
  readonly renderer: Renderer;
  readonly decoder = new FrameDecoder();
  private readonly engine: Engine;
  private readonly container: HTMLElement;
  private readonly canvas: HTMLCanvasElement;
  /** Over the drawn screen: what touches, the mouse and keys reach. */
  private readonly screen: HTMLDivElement;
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
  /** Keys sent down and not yet up (`ViewerView.pressedKeys`): let go of when focus leaves. */
  private readonly pressedKeys = new Set<string>();
  /** Whether the engine was editing text at the last frame. */
  private editing = false;
  /** Set by a tap on the screen: the next sync gives the hidden field focus if it edits. */
  private focusOnSync = false;
  /** The hidden field's value as last read: `SENTINEL` and what was typed since. */
  private typed = SENTINEL;
  /** The engine failed: nothing calls it again. */
  private dead = false;
  /** A draw failed and was reported; cleared once one draws again. */
  private drawFailed = false;
  /** Told once when the engine fails (a trap, a frame it wrote wrong). The host has stopped. */
  onFailure: ((error: unknown) => void) | null = null;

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
    // The canvas only draws: input goes to `screen`, and the page has the rest.
    this.canvas = doc.createElement("canvas");
    Object.assign(this.canvas.style, {
      position: "absolute",
      inset: "0",
      width: "100%",
      height: "100%",
      pointerEvents: "none",
      userSelect: "none",
      webkitUserSelect: "none",
    });
    this.island = doc.createElement("div");
    Object.assign(this.island.style, { position: "absolute", background: "#000", pointerEvents: "none", display: "none" });
    this.screen = doc.createElement("div");
    Object.assign(this.screen.style, {
      position: "absolute",
      display: "none",
      touchAction: "none",
      userSelect: "none",
      webkitUserSelect: "none",
      webkitTouchCallout: "none",
      webkitTapHighlightColor: "transparent",
      outline: "none",
    });
    this.screen.tabIndex = 0;
    this.screen.dataset["tangoScreen"] = "";
    // Typing goes through a real input so a phone shows its keyboard; it is kept out of sight.
    this.input = doc.createElement("input");
    this.input.type = "text";
    this.input.autocomplete = "off";
    this.input.spellcheck = false;
    for (const [name, value] of [["autocapitalize", "off"], ["autocorrect", "off"], ["spellcheck", "false"], ["enterkeyhint", "done"], ["aria-hidden", "true"], ["tabindex", "-1"]]) {
      this.input.setAttribute(name!, value!);
    }
    Object.assign(this.input.style, {
      position: "absolute",
      left: "0",
      top: "0",
      // Not 1px: Chrome composes text in a field that narrow at the start of its value.
      width: "24px",
      height: "24px",
      padding: "0",
      border: "0",
      margin: "0",
      opacity: "0",
      color: "transparent",
      background: "transparent",
      caretColor: "transparent",
      pointerEvents: "none",
      fontSize: "16px", // under 16px iOS zooms the page when it is focused
    });
    container.append(this.bezel, this.canvas, this.island, this.screen, this.input);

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
    if (!this.running || this.raf || this.dead) return;
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    this.raf = requestAnimationFrame(this.loop);
  }

  /** Whether the engine failed and the host stopped for good. */
  get failed(): boolean {
    return this.dead;
  }

  /** Ticks once by `dt` and draws, outside the loop (tests, the harness, stepping). Null
   * when the engine failed. */
  step(dt: number): Frame | null {
    const frame = this.tick(dt);
    if (!frame) return null;
    this.current = frame;
    this.drawFrame(frame);
    this.layoutDevice();
    return frame;
  }

  /** Draws a frame given from outside (a recording), without ticking. */
  show(frame: Frame): void {
    this.current = frame;
    this.drawFrame(frame);
    this.layoutDevice();
  }

  /** The engine's next frame, decoded; null, and the host stopped, when either failed. */
  private tick(dt: number): Frame | null {
    if (this.dead) return null;
    try {
      return this.decoder.decode(this.engine.tick(dt));
    } catch (error) {
      this.fail(error);
      return null;
    }
  }

  /** Draws; a renderer's failure is reported once and the next frame tried, since the
   * engine is fine and the picture may well come back. */
  private drawFrame(frame: Frame, time?: number): void {
    try {
      this.renderer.draw(frame, time);
      this.drawFailed = false;
    } catch (error) {
      if (!this.drawFailed) console.error("[tango] A frame could not be drawn:", error);
      this.drawFailed = true;
    }
  }

  /** The engine failed: it is never called again, and whoever made the host is told. */
  private fail(error: unknown): void {
    if (this.dead) return;
    this.dead = true;
    this.stop();
    this.touches.clear();
    this.pressedKeys.clear();
    if (this.pinch?.timer) clearTimeout(this.pinch.timer);
    this.pinch = null;
    if (this.onFailure) this.onFailure(error);
    else console.error("[tango] The prototype stopped:", error);
  }

  /** Calls the engine for input; false when it is dead or failed now. */
  private send(body: (engine: Engine) => void): boolean {
    if (this.dead) return false;
    try {
      body(this.engine);
      return true;
    } catch (error) {
      this.fail(error);
      return false;
    }
  }

  /** Asks the engine a question; `otherwise` when it is dead or failed now. */
  private ask<T>(body: (engine: Engine) => T, otherwise: T): T {
    if (this.dead) return otherwise;
    try {
      return body(this.engine);
    } catch (error) {
      this.fail(error);
      return otherwise;
    }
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
      const frame = this.tick(dt);
      if (!frame) return;
      this.current = frame;
      this.wantsTick = frame.wantsAnotherFrame;
    }
    if (this.current) this.drawFrame(this.current, time);
    this.layoutDevice();
    this.syncTyping();
    if (!this.running || this.dead) return;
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
    if (this.current) this.drawFrame(this.current);
    this.layoutDevice();
  }

  /** Puts the input element over where the screen was drawn, and the bezel and the island
   * around it. */
  private layoutDevice(): void {
    const fit = this.renderer.viewport;
    const frame = this.current;
    const placed = fit !== null && frame !== null;
    this.screen.style.display = placed ? "block" : "none";
    if (placed) {
      Object.assign(this.screen.style, {
        left: `${fit.x}px`,
        top: `${fit.y}px`,
        width: `${frame.width * fit.scale}px`,
        height: `${frame.height * fit.scale}px`,
      });
    }
    const show = this.device && placed;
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

  /**
   * Gives the hidden field focus when the prototype starts editing text, so a phone shows its
   * keyboard, and again on a tap on the screen while it edits; takes it back when editing
   * ends. Never otherwise: focus the person gave something else on the page (another field,
   * or none, the phone's keyboard dismissed) stays there. The engine has no input that ends
   * editing from outside (natively a field ends on Return, a tap elsewhere in the prototype,
   * or its view going away), so its field stays focused in the prototype meanwhile.
   */
  private syncTyping(): void {
    const editing = this.ask((e) => e.isEditingText(), false);
    const focusNow = this.focusOnSync;
    this.focusOnSync = false;
    const doc = this.container.ownerDocument;
    if (editing && (!this.editing || focusNow)) {
      // A field begun, or tapped: what is typed starts afresh at its end.
      this.resetTyped();
      if (doc.activeElement !== this.input) this.input.focus({ preventScroll: true });
    } else if (!editing && this.editing) {
      if (doc.activeElement === this.input) {
        this.input.blur();
        this.screen.focus({ preventScroll: true });
      }
      this.resetTyped();
    }
    this.editing = editing;
  }

  private resetTyped(): void {
    this.input.value = SENTINEL;
    this.typed = SENTINEL;
  }

  /** Sends what changed in the hidden field since it was last read, as deletes and typing. */
  private readTyped(): void {
    const value = this.input.value;
    if (value === this.typed) return;
    const edit = textEdit(this.typed, value);
    const text = pastedText(edit.text);
    this.send((e) => {
      for (let i = 0; i < edit.deletes; i++) e.deleteBackward();
      if (text) e.text(text);
    });
    if (!value.startsWith(SENTINEL)) this.input.value = SENTINEL + value;
    // The caret stays at the end, where the engine types (some text insertions, Chrome's
    // for one, leave it at the start).
    const end = this.input.value.length;
    if (this.input.selectionStart !== end || this.input.selectionEnd !== end) this.input.setSelectionRange(end, end);
    this.typed = this.input.value;
    this.wake();
  }

  /** Keys sent down are let go of (`ViewerView.releasePressedKeys`): focus left the
   * prototype, or the page was hidden, so their key-ups will not come here. */
  private releaseKeys(): void {
    if (this.pressedKeys.size === 0) return;
    const keys = [...this.pressedKeys].sort();
    this.pressedKeys.clear();
    this.send((e) => {
      for (const key of keys) e.keyUp(key);
    });
    this.wake();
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
    const screen = this.screen;
    const doc = this.container.ownerDocument;
    const view = doc.defaultView ?? window;
    const observer = new ResizeObserver(() => this.resize());
    observer.observe(this.container);
    this.cleanups.push(() => observer.disconnect());
    // A query matches one ratio: asked again with the new one after each change (a window
    // moved to another display, the page zoomed).
    let media: MediaQueryList | null = null;
    const ratioChanged = (): void => {
      this.resize();
      watchRatio();
    };
    const watchRatio = (): void => {
      media?.removeEventListener("change", ratioChanged);
      media = view.matchMedia(`(resolution: ${view.devicePixelRatio || 1}dppx)`);
      media.addEventListener("change", ratioChanged);
    };
    watchRatio();
    this.cleanups.push(() => media?.removeEventListener("change", ratioChanged));

    this.on(screen, "contextmenu", (e) => e.preventDefault());
    // `touch-action: none` keeps the page still under a finger on the screen; iOS before 13
    // and some in-app browsers also need the touch's own default stopped.
    this.on(screen, "touchmove", (e) => e.preventDefault(), { passive: false });
    this.on(screen, "pointerdown", (e) => {
      if (e.pointerType === "mouse" && e.button !== 0) return;
      const p = this.point(e);
      if (!p || !p.inside || this.dead) return;
      e.preventDefault();
      this.renderer.userGesture();
      if (!this.ask((engine) => engine.isEditingText(), false)) screen.focus({ preventScroll: true });
      try {
        screen.setPointerCapture(e.pointerId);
      } catch {
        // A pointer already gone: its up event follows.
      }
      const id = e.pointerType === "mouse" ? 0 : this.nextTouch++;
      if (this.nextTouch > 1_000_000) this.nextTouch = 1;
      this.touches.set(e.pointerId, id);
      this.send((engine) => engine.touchBegan(id, p.x, p.y));
      this.wake();
    });
    this.on(screen, "pointermove", (e) => {
      const p = this.point(e);
      if (!p) return;
      const id = this.touches.get(e.pointerId);
      if (id !== undefined) {
        // Coalesced events keep a fast drag's path; the engine samples per frame anyway.
        this.send((engine) => engine.touchChanged(id, p.x, p.y));
        this.wake();
      } else if (e.pointerType === "mouse" && this.ask((engine) => engine.usesHover?.() !== false, false)) {
        this.send((engine) => (p.inside ? engine.hover(p.x, p.y) : engine.hover(null, null)));
        this.wake();
      }
    });
    const finish = (e: PointerEvent, cancelled: boolean): void => {
      const id = this.touches.get(e.pointerId);
      if (id === undefined) return;
      this.touches.delete(e.pointerId);
      const p = this.point(e);
      if (cancelled || !p) this.send((engine) => engine.touchCancelled(id));
      else this.send((engine) => engine.touchEnded(id, p.x, p.y));
      // A tap that starts typing must focus the field inside this event: a phone only
      // shows its keyboard for focus given while handling the person's own gesture.
      // Lifting a finger is what a browser counts as the person's gesture for touches.
      if (!cancelled) this.renderer.userGesture();
      if (!cancelled && this.running) {
        this.focusOnSync = true;
        this.frameNow();
      }
      this.wake();
    };
    this.on(screen, "pointerup", (e) => finish(e, false));
    this.on(screen, "pointercancel", (e) => finish(e, true));
    this.on(screen, "lostpointercapture", (e) => finish(e, true));
    this.on(screen, "pointerleave", (e) => {
      if (e.pointerType === "mouse" && !this.touches.has(e.pointerId) && this.ask((engine) => engine.usesHover?.() !== false, false)) {
        this.send((engine) => engine.hover(null, null));
        this.wake();
      }
    });

    // A trackpad pinch arrives as wheel events with ctrlKey held (Chrome, Firefox, Edge).
    // Only over the screen (this element): elsewhere it zooms the page.
    this.on(
      screen,
      "wheel",
      (e) => {
        if (!e.ctrlKey || this.dead) return;
        const p = this.point(e);
        if (!p) return;
        if (!this.pinch) {
          if (!p.inside) return;
          this.pinch = { scale: 1, timer: null };
          this.send((engine) => engine.pinchBegan(p.x, p.y));
        }
        e.preventDefault();
        const pinch = this.pinch;
        pinch.scale = Math.max(pinch.scale * Math.exp(-e.deltaY / 100), 0.05);
        this.send((engine) => engine.pinchChanged(pinch.scale, 0));
        if (pinch.timer) clearTimeout(pinch.timer);
        pinch.timer = setTimeout(() => {
          this.pinch = null;
          this.send((engine) => engine.pinchEnded());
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
      screen.addEventListener(type, listener);
      this.cleanups.push(() => screen.removeEventListener(type, listener));
    };
    gesture("gesturestart", (e) => {
      const p = this.point(e);
      if (!p || !p.inside || this.dead) return;
      this.pinch = { scale: 1, timer: null };
      this.send((engine) => engine.pinchBegan(p.x, p.y));
      this.wake();
    });
    gesture("gesturechange", (e) => {
      if (!this.pinch) return;
      this.send((engine) => engine.pinchChanged(e.scale, e.rotation));
      this.wake();
    });
    gesture("gestureend", () => {
      if (!this.pinch) return;
      this.pinch = null;
      this.send((engine) => engine.pinchEnded());
      this.wake();
    });

    // Keys for Keyboard patches, while nothing is being typed (`ViewerView.keyDown`). Keys
    // with Command or Control are the browser's shortcuts and never sent; Option as before.
    const keyHandler = (down: boolean) => (e: KeyboardEvent): void => {
      if (e.target !== screen || this.dead) return;
      const name = keyName(e.key);
      if (name === null) return;
      if (!down) {
        // Only keys sent down go up, even if Command was pressed meanwhile.
        if (!this.pressedKeys.delete(name)) return;
        if (consumesKey(name, this.ask((engine) => engine.usesKeys?.() ?? true, false))) e.preventDefault();
        this.send((engine) => engine.keyUp(name));
        this.wake();
        return;
      }
      if (e.metaKey || e.ctrlKey || e.altKey || e.isComposing) return;
      this.renderer.userGesture();
      if (consumesKey(name, this.ask((engine) => engine.usesKeys?.() ?? true, false))) e.preventDefault();
      if (e.repeat || this.pressedKeys.has(name)) return;
      this.pressedKeys.add(name);
      this.send((engine) => engine.keyDown(name));
      this.wake();
    };
    this.on(screen, "keydown", keyHandler(true));
    this.on(screen, "keyup", keyHandler(false));
    this.on(screen, "blur", () => this.releaseKeys());
    const pageHidden = (): void => {
      if (doc.visibilityState === "hidden") this.releaseKeys();
    };
    const windowBlur = (): void => this.releaseKeys();
    doc.addEventListener("visibilitychange", pageHidden);
    view.addEventListener("blur", windowBlur);
    this.cleanups.push(() => {
      doc.removeEventListener("visibilitychange", pageHidden);
      view.removeEventListener("blur", windowBlur);
    });

    // Typing into a text field. The hidden field holds `SENTINEL` and what was typed since
    // editing began, edited by the browser as any field is (so autocorrect and composition
    // see the words they work on); each change is read back as deletes and typing.
    this.on(this.input, "beforeinput", (e) => {
      if (e.isComposing) return;
      switch (e.inputType) {
        case "insertLineBreak":
        case "insertParagraph":
          e.preventDefault();
          this.send((engine) => engine.submit());
          this.wake();
          break;
        case "insertFromPaste":
        case "insertFromDrop": {
          // One line of printable text, 5,000 characters at most, as the Mac pastes.
          e.preventDefault();
          const text = pastedText(e.dataTransfer?.getData("text/plain") ?? e.data ?? "");
          if (text) this.send((engine) => engine.text(text));
          this.resetTyped();
          this.wake();
          break;
        }
        default:
          break;
      }
    });
    this.on(this.input, "input", (e) => {
      if ((e as InputEvent).isComposing) return;
      this.readTyped();
    });
    this.on(this.input, "compositionend", () => this.readTyped());
    this.on(this.input, "keydown", (e) => {
      if (e.isComposing) return;
      switch (e.key) {
        // An <input> fires no beforeinput for Return.
        case "Enter":
          e.preventDefault();
          if (!e.repeat) this.send((engine) => engine.submit());
          this.wake();
          break;
        // The caret is always at the end, as the Mac keeps it.
        case "ArrowLeft":
        case "ArrowRight":
        case "ArrowUp":
        case "ArrowDown":
        case "Home":
        case "End":
        case "PageUp":
        case "PageDown":
          if (!e.metaKey && !e.ctrlKey) e.preventDefault();
          break;
        default:
          break;
      }
    });
  }

  dispose(): void {
    if (!this.dead) this.releaseKeys();
    this.stop();
    this.dead = true;
    if (this.pinch?.timer) clearTimeout(this.pinch.timer);
    for (const cleanup of this.cleanups) cleanup();
    this.renderer.dispose();
    this.bezel.remove();
    this.screen.remove();
    this.canvas.remove();
    this.island.remove();
    this.input.remove();
  }
}
