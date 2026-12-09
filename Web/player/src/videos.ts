// The elements that play a document's videos: one for each view instance, as the Mac keeps a
// player for each layer and instance, so two views of the same asset (two instances of a
// component, say) each keep their own playhead, sound and picture. They share the asset's
// URL, so its bytes are fetched once.

/** How many elements no view shows are kept for a view that comes back. */
export const MOST_IDLE = 8;

export class KeptVideos<T> {
  /** By asset name, then by view key. A null name entry: the asset cannot be played. */
  private readonly entries = new Map<string, Map<string, T> | null>();
  private readonly make: (name: string) => T | null;
  private readonly forget: (element: T) => void;
  private readonly mostIdle: number;

  /** `make`: a new element for an asset, null when it cannot be played; `forget`: told of
   * each one let go. */
  constructor(make: (name: string) => T | null, forget: (element: T) => void, mostIdle = MOST_IDLE) {
    this.make = make;
    this.forget = forget;
    this.mostIdle = mostIdle;
  }

  /** The element of the view `key` for the asset `name`; null when it cannot be played. */
  get(name: string, key: string): T | null {
    let views = this.entries.get(name);
    if (views === null) return null;
    const found = views?.get(key);
    if (found !== undefined) {
      // Asked for again: the newest.
      views!.delete(key);
      views!.set(key, found);
      return found;
    }
    const element = this.make(name);
    if (element === null) {
      // Remembered, so it is made (and reported) once.
      if (!views) this.entries.set(name, null);
      return null;
    }
    if (!views) this.entries.set(name, (views = new Map()));
    views.set(key, element);
    return element;
  }

  get count(): number {
    let count = 0;
    for (const views of this.entries.values()) count += views?.size ?? 0;
    return count;
  }

  /** A frame was drawn showing `shown`: of the elements it did not show, all but a few
   * are let go, the one asked for longest ago first. */
  frameShowed(shown: ReadonlySet<T>): void {
    const idle: { views: Map<string, T>; key: string; element: T }[] = [];
    for (const views of this.entries.values()) {
      if (!views) continue;
      for (const [key, element] of views) if (!shown.has(element)) idle.push({ views, key, element });
    }
    for (const { views, key, element } of idle.slice(0, Math.max(0, idle.length - this.mostIdle))) {
      views.delete(key);
      this.forget(element);
    }
  }
}
