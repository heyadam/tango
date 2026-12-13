// The stack of targets a frame is drawn into. The screen is drawn back to front into one
// screen-sized target; a group (opacity over several draws) or a clip that the scissor
// cannot do is drawn into a target of its own, in the same pixel grid as the one under it
// (offset by whole pixels, so composing it back is 1:1 with no resampling), then composed
// down with its opacity or its rounded mask.
//
// Because every surface knows how it will be composed, "what is behind" a view can be
// taken at any depth: the screen target's pixels under the view, with each open surface
// on the stack composed over them as it would be.

import { type Affine, type Rect, intersect, multiply, scale, translate } from "../gl/affine.ts";
import { Mask, type Painter } from "../gl/painter.ts";
import type { RenderTarget, TargetPool } from "../gl/targets.ts";

/** How a surface is drawn into the one under it, in that one's pixels. */
export interface Composite {
  localToParent: Affine;
  rect: Rect;
  uvMatrix: Affine;
  uvClamp: readonly [number, number, number, number];
  opacity: number;
  mask: Mask;
  maskSize: readonly [number, number];
  maskRadius: number;
}

export interface Surface {
  target: RenderTarget;
  /** Where this target's pixel (0, 0) is on the screen, in screen pixels. */
  originX: number;
  originY: number;
  /** What drawing can reach, in this target's pixels. */
  clip: Rect;
  scissor: Rect | null;
  /** Views inside see nothing behind them (a shader view's content, as natively). */
  isolated: boolean;
  /** Row 0 at the bottom (a picture a translated shader reads). */
  glUp: boolean;
  composite: Composite | null;
}

export class Surfaces {
  private readonly painter: Painter;
  private readonly pool: TargetPool;
  private stack: Surface[] = [];

  constructor(painter: Painter, pool: TargetPool) {
    this.painter = painter;
    this.pool = pool;
  }

  begin(screen: RenderTarget, width: number, height: number): void {
    this.stack = [{ target: screen, originX: 0, originY: 0, clip: { x: 0, y: 0, width, height }, scissor: null, isolated: false, glUp: false, composite: null }];
    this.painter.bind(screen);
    this.painter.clear();
  }

  get top(): Surface {
    return this.stack[this.stack.length - 1]!;
  }

  get screen(): Surface {
    return this.stack[0]!;
  }

  /**
   * Opens a surface over `box` (whole pixels of the current one). Content inside is drawn
   * with `translate(-box.x, -box.y)` before the matrices it would have used. `draw` runs
   * inside; then it is composed down: through `localToParent` over `rect` (a layer's
   * bounds, for a mask) or, by default, 1:1 over the box.
   */
  within(box: Rect, options: { opacity?: number; localToParent?: Affine; rect?: Rect; mask?: Mask; maskSize?: readonly [number, number]; maskRadius?: number }, draw: () => void): void {
    const parent = this.top;
    const target = this.pool.acquire(box.width, box.height);
    const localToParent = options.localToParent ?? translate(0, 0);
    const composite: Composite = {
      localToParent,
      rect: options.rect ?? box,
      uvMatrix: multiply(scale(1 / target.width, 1 / target.height), multiply(translate(-box.x, -box.y), localToParent)),
      uvClamp: [0, 0, box.width / target.width, box.height / target.height],
      opacity: options.opacity ?? 1,
      mask: options.mask ?? Mask.none,
      maskSize: options.maskSize ?? [0, 0],
      maskRadius: options.maskRadius ?? 0,
    };
    this.stack.push({
      target,
      originX: parent.originX + box.x,
      originY: parent.originY + box.y,
      clip: { x: 0, y: 0, width: box.width, height: box.height },
      scissor: null,
      isolated: parent.isolated,
      glUp: parent.glUp,
      composite,
    });
    this.painter.bind(target, undefined, undefined, parent.glUp);
    this.painter.clear();
    try {
      draw();
    } finally {
      this.stack.pop();
      this.rebind();
      this.compose(target, composite, 0, 0);
      this.pool.release(target);
    }
  }

  /** Opens a surface that is not in the screen's grid: a picture of `width` × `height`
   * pixels that the caller draws with its own matrices and uses as it likes. `exact` makes
   * the texture that size; `glUp` keeps its row 0 at the bottom. */
  isolated(width: number, height: number, draw: (target: RenderTarget) => void, options: { exact?: boolean; glUp?: boolean } = {}): RenderTarget {
    const target = options.exact ? this.pool.acquireExact(width, height) : this.pool.acquire(width, height);
    const glUp = options.glUp ?? false;
    this.stack.push({ target, originX: 0, originY: 0, clip: { x: 0, y: 0, width, height }, scissor: null, isolated: true, glUp, composite: null });
    this.painter.bind(target, undefined, undefined, glUp);
    this.painter.clear();
    try {
      draw(target);
    } finally {
      this.stack.pop();
      this.rebind();
    }
    return target;
  }

  /** Narrows drawing to `rect` (current pixels) for `draw`; nothing is drawn when they miss. */
  scissored(rect: Rect, draw: () => void): void {
    const top = this.top;
    const clip = intersect(rect, top.clip);
    if (!clip) return;
    const saved = { clip: top.clip, scissor: top.scissor };
    top.clip = clip;
    top.scissor = clip;
    this.painter.scissor(clip);
    try {
      draw();
    } finally {
      top.clip = saved.clip;
      top.scissor = saved.scissor;
      this.painter.scissor(saved.scissor);
    }
  }

  /** Binds the top surface again, with its scissor, after something drew elsewhere. */
  rebind(): void {
    const top = this.top;
    this.painter.bind(top.target, undefined, undefined, top.glUp);
    this.painter.scissor(top.scissor);
  }

  private compose(target: RenderTarget, c: Composite, dx: number, dy: number): void {
    this.painter.drawTexture({
      texture: target.texture,
      matrix: multiply(translate(dx, dy), c.localToParent),
      rect: c.rect,
      uvMatrix: c.uvMatrix,
      uvClamp: c.uvClamp,
      opacity: c.opacity,
      mask: c.mask,
      maskSize: c.maskSize,
      maskRadius: c.maskRadius,
    });
  }

  /**
   * What has been drawn so far under `region` (screen pixels, whole), as the screen would
   * show it now: a new target the caller releases. Null inside an isolated surface.
   */
  behind(region: Rect): RenderTarget | null {
    if (this.top.isolated || !(region.width >= 1 && region.height >= 1)) return null;
    const picture = this.pool.acquire(region.width, region.height);
    this.painter.copy(this.screen.target, region, picture);
    this.painter.bind(picture);
    for (let i = 1; i < this.stack.length; i++) {
      const surface = this.stack[i]!;
      const parent = this.stack[i - 1]!;
      if (!surface.composite) continue;
      const dx = parent.originX - region.x;
      const dy = parent.originY - region.y;
      const s = parent.scissor;
      this.painter.scissor(s ? { x: s.x + dx, y: s.y + dy, width: s.width, height: s.height } : null);
      this.compose(surface.target, surface.composite, dx, dy);
    }
    this.rebind();
    return picture;
  }
}
