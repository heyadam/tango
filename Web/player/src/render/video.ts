// Video elements following the engine's playhead (`VideoPlayer.follow` natively): while the
// playhead moves the element plays on its own and is only pulled back when it drifts more
// than a quarter second; while it stands the element is seeked to it.

import type { VideoPart } from "../frame.ts";

const DRIFT = 0.25;

export class VideoSync {
  private shown = new Set<HTMLVideoElement>();
  private known = new Set<HTMLVideoElement>();
  private frame = 0;
  /** Videos with sound that the browser would not start before the person touched the page
   * (its autoplay policy): playing muted until they do (`userGesture`). */
  private readonly policyMuted = new Set<HTMLVideoElement>();

  beginFrame(): void {
    this.frame++;
    this.shown = new Set();
  }

  /** The elements views showed in the frame being drawn (after `endFrame`, the last one). */
  get showing(): ReadonlySet<HTMLVideoElement> {
    return this.shown;
  }

  /** Pauses the videos no view showed this frame. True while one plays, or is still
   * loading or seeking: its picture changes with no new frame from the engine. */
  endFrame(): boolean {
    let moving = false;
    for (const element of this.known) {
      if (!this.shown.has(element)) {
        if (!element.paused) element.pause();
        this.known.delete(element);
      } else if (!element.paused || element.seeking || (element.readyState < 2 && element.networkState !== 3 && !element.error)) {
        moving = true;
      }
    }
    return moving;
  }

  follow(element: HTMLVideoElement, part: VideoPart): void {
    this.shown.add(element);
    this.known.add(element);
    // Sound before the person touched the page: browsers refuse to play it, or pause a
    // playing video that is unmuted, so it stays muted until they do (`userGesture`).
    if (!part.muted && !this.policyMuted.has(element) && !hasBeenActive()) this.policyMuted.add(element);
    const muted = part.muted || this.policyMuted.has(element);
    if (element.muted !== muted) element.muted = muted;
    element.volume = Math.min(Math.max(Number.isFinite(part.volume) ? part.volume : 1, 0), 1);
    element.loop = part.loops;
    element.playsInline = true;
    const time = Number.isFinite(part.time) ? Math.max(part.time, 0) : 0;
    const duration = Number.isFinite(element.duration) && element.duration > 0 ? element.duration : null;
    // A looping playhead counts on past the end; the element's time wraps.
    const target = duration !== null && part.loops ? time % duration : duration !== null ? Math.min(time, duration) : time;
    const rate = Number.isFinite(part.rate) ? part.rate : 1;
    // Browsers cannot play backwards: a playhead that moves back is followed by seeking.
    if (part.playing && rate > 0) {
      if (element.playbackRate !== rate) element.playbackRate = Math.min(Math.max(rate, 0.0625), 16);
      if (Math.abs(element.currentTime - target) > DRIFT && !element.seeking) element.currentTime = target;
      if (element.paused) {
        void element.play().catch((error: unknown) => {
          // Not allowed with sound yet: muted it may play, and gets its sound at the first
          // touch or key on the player.
          if (error instanceof Error && error.name === "NotAllowedError" && !element.muted) {
            this.policyMuted.add(element);
            element.muted = true;
            void element.play().catch(() => undefined);
          }
        });
      }
    } else {
      if (!element.paused) element.pause();
      if (Math.abs(element.currentTime - target) > 0.001 && !element.seeking) element.currentTime = target;
    }
  }

  /** The person touched the player or pressed a key on it: videos muted only because the
   * browser asked are given their sound (inside the gesture, which unmuting needs). */
  userGesture(): void {
    for (const element of this.policyMuted) element.muted = false;
    this.policyMuted.clear();
  }

  /** Changes whenever the element may show another picture, so its texture is uploaded again. */
  version(element: HTMLVideoElement): number {
    return element.paused ? Math.round(element.currentTime * 1000) : -this.frame;
  }

  dispose(): void {
    for (const element of this.known) element.pause();
    this.known.clear();
    this.policyMuted.clear();
  }
}

/** Whether the person has touched the page (`navigator.userActivation`); true where a
 * browser does not say, so the retry after a refused play() decides there. */
function hasBeenActive(): boolean {
  const activation = (typeof navigator !== "undefined" ? (navigator as { userActivation?: { hasBeenActive: boolean } }).userActivation : undefined);
  return activation ? activation.hasBeenActive : true;
}
