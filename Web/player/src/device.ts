// What of the browser a prototype gets (`PlayerDevice` on the phone): the clock, the
// appearance, motion where the browser reports it without asking, a little vibration and
// the document's own sounds. Camera, microphone and location are not offered: their
// patches say they are unavailable, as on a device without them.

import { Capability, type Effect } from "./wasm.ts";
import { own } from "./own.ts";

/** What the device services drive: the engine's device values and its frames. */
export interface DeviceTarget {
  setDevice(key: string, value: number | boolean | string): void;
  /** Something changed that needs a frame. */
  wake(): void;
}

export interface DeviceOptions {
  /** A sound asset's bytes and type by name, for Play Sound. */
  sound?: (name: string) => { bytes: Uint8Array; type: string } | null;
  /** What the device calls itself (`device.name`). */
  name?: string;
}

/** Haptics as `navigator.vibrate` patterns: phones with a vibration motor feel them. */
const VIBRATIONS: Record<string, number | number[]> = {
  light: 8,
  soft: 8,
  selection: 5,
  medium: 15,
  rigid: 12,
  heavy: 25,
  success: [10, 60, 10],
  warning: [20, 80, 20],
  error: [30, 60, 30, 60, 30],
};

export class DeviceServices {
  private readonly target: DeviceTarget;
  private readonly options: DeviceOptions;
  private active = 0;
  private clock: ReturnType<typeof setInterval> | null = null;
  private readonly stops: Array<() => void> = [];
  private motionStop: (() => void) | null = null;
  private appearanceStop: (() => void) | null = null;
  private readonly sounds = new Map<string, { url: string; playing: HTMLAudioElement | null }>();

  constructor(target: DeviceTarget, options: DeviceOptions = {}) {
    this.target = target;
    this.options = options;
  }

  /** Starts what the prototype asks for and stops what it no longer does (`Capability` bits). */
  sync(bits: number): void {
    const wanted = bits & (Capability.clock | Capability.appearance | Capability.motion);
    const started = wanted & ~this.active;
    const stopped = this.active & ~wanted;
    this.active = wanted;
    if (stopped & Capability.clock && this.clock) {
      clearInterval(this.clock);
      this.clock = null;
    }
    if (stopped & Capability.motion) {
      this.motionStop?.();
      this.motionStop = null;
    }
    if (stopped & Capability.appearance) {
      this.appearanceStop?.();
      this.appearanceStop = null;
    }
    if (started & Capability.clock) this.startClock();
    if (started & Capability.appearance) this.startAppearance();
    if (started & Capability.motion) this.startMotion();
  }

  perform(effect: Effect): void {
    switch (effect.type) {
      case "haptic": {
        const pattern = own(VIBRATIONS, String(effect.style).toLowerCase()) ?? 10;
        const vibrating = navigator as unknown as { vibrate?: (pattern: number | number[]) => boolean };
        try {
          if (typeof vibrating.vibrate === "function") vibrating.vibrate(pattern);
        } catch {
          // Not allowed before the person has touched the page: nothing to feel then.
        }
        break;
      }
      case "sound":
        this.play(effect.name, effect.volume);
        break;
      case "capturePhoto":
        break;
    }
  }

  dispose(): void {
    this.sync(0);
    for (const stop of this.stops) stop();
    for (const sound of this.sounds.values()) {
      sound.playing?.pause();
      URL.revokeObjectURL(sound.url);
    }
    this.sounds.clear();
  }

  // MARK: Sounds

  /** A document's sound, by its asset name; a second play of the same one starts it over. */
  private play(name: string, volume: number): void {
    let sound = this.sounds.get(name);
    if (!sound) {
      const asset = this.options.sound?.(name);
      if (!asset) return;
      sound = { url: URL.createObjectURL(new Blob([asset.bytes as BlobPart], { type: asset.type })), playing: null };
      this.sounds.set(name, sound);
    }
    sound.playing?.pause();
    const audio = new Audio(sound.url);
    audio.volume = Math.min(Math.max(Number.isFinite(volume) ? volume : 1, 0), 1);
    sound.playing = audio;
    // A page may only play sound after the person touched it; before that it stays silent.
    void audio.play().catch(() => {});
  }

  // MARK: Clock

  private startClock(): void {
    const report = (): void => {
      const now = new Date();
      const t = this.target;
      t.setDevice("clock.hours", now.getHours());
      t.setDevice("clock.minutes", now.getMinutes());
      t.setDevice("clock.seconds", now.getSeconds());
      t.setDevice("clock.time", now.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" }));
      t.setDevice("clock.date", now.toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" }));
      t.wake();
    };
    report();
    this.clock = setInterval(report, 500);
  }

  // MARK: Appearance

  private startAppearance(): void {
    const media = typeof matchMedia === "function" ? matchMedia("(prefers-color-scheme: dark)") : null;
    const report = (): void => {
      this.target.setDevice("device.name", this.options.name ?? "Browser");
      this.target.setDevice("device.dark", media?.matches ?? false);
      this.target.setDevice("device.scale", typeof devicePixelRatio === "number" && devicePixelRatio > 0 ? devicePixelRatio : 1);
      this.target.wake();
    };
    report();
    media?.addEventListener("change", report);
    this.appearanceStop = () => media?.removeEventListener("change", report);
  }

  // MARK: Motion

  /** Device orientation, where the browser gives it without asking (not iOS Safari, which
   * asks first: a prototype never makes the page ask). The first reading is the rest. */
  private startMotion(): void {
    const Orientation = (globalThis as { DeviceOrientationEvent?: { requestPermission?: unknown } }).DeviceOrientationEvent;
    this.target.setDevice("motion.available", false);
    if (!Orientation || typeof Orientation.requestPermission === "function") return;
    let rest: { alpha: number; beta: number; gamma: number } | null = null;
    const wrap = (degrees: number): number => ((((degrees + 180) % 360) + 360) % 360) - 180;
    const listener = (event: DeviceOrientationEvent): void => {
      if (event.alpha === null || event.beta === null || event.gamma === null) return;
      const now = { alpha: event.alpha, beta: event.beta, gamma: event.gamma };
      if (!rest) rest = now;
      const t = this.target;
      t.setDevice("motion.pitch", wrap(now.beta - rest.beta));
      t.setDevice("motion.roll", wrap(now.gamma - rest.gamma));
      t.setDevice("motion.yaw", wrap(now.alpha - rest.alpha));
      t.setDevice("motion.available", true);
      t.wake();
    };
    addEventListener("deviceorientation", listener);
    this.motionStop = () => removeEventListener("deviceorientation", listener);
  }
}
