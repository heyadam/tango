// Pictures kept by name that the document does not carry: answers to Network Request patches
// (`fetched:<id>`). As `PictureStore.keep` natively: at most 64 of them, or 192 MB decoded,
// the one shown longest ago let go first, one at a time.

/** How many fetched pictures are kept (`PictureStore.mostKept`). */
export const MOST_KEPT = 64;
/** How many bytes of them, decoded (`PictureStore.mostKeptBytes`). */
export const MOST_KEPT_BYTES = 192 * 1024 * 1024;

export class KeptPictures<T> {
  private readonly entries = new Map<string, { picture: T; cost: number }>();
  private bytes = 0;
  private readonly cost: (picture: T) => number;
  private readonly forget: (picture: T) => void;
  private readonly most: number;
  private readonly mostBytes: number;

  /** `cost`: a picture's decoded bytes; `forget`: told of each one let go (its texture). */
  constructor(cost: (picture: T) => number, forget: (picture: T) => void, most = MOST_KEPT, mostBytes = MOST_KEPT_BYTES) {
    this.cost = cost;
    this.forget = forget;
    this.most = most;
    this.mostBytes = mostBytes;
  }

  get count(): number {
    return this.entries.size;
  }

  get keptBytes(): number {
    return this.bytes;
  }

  /** A kept picture, which now counts as just shown. */
  get(name: string): T | undefined {
    const entry = this.entries.get(name);
    if (!entry) return undefined;
    // Re-inserting moves it to the end: a Map keeps insertion order.
    this.entries.delete(name);
    this.entries.set(name, entry);
    return entry.picture;
  }

  keep(name: string, picture: T): void {
    const old = this.entries.get(name);
    if (old) {
      this.entries.delete(name);
      this.bytes -= old.cost;
      if (old.picture !== picture) this.forget(old.picture);
    }
    const cost = Math.max(this.cost(picture), 0);
    this.entries.set(name, { picture, cost });
    this.bytes += cost;
    while (this.entries.size > 1 && (this.entries.size > this.most || this.bytes > this.mostBytes)) {
      const [first, gone] = this.entries.entries().next().value as [string, { picture: T; cost: number }];
      this.entries.delete(first);
      this.bytes -= gone.cost;
      this.forget(gone.picture);
    }
  }

  clear(): void {
    for (const entry of this.entries.values()) this.forget(entry.picture);
    this.entries.clear();
    this.bytes = 0;
  }
}
