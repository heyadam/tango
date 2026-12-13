// Where the screen goes in the page: the same fit as `Viewport.fit` in
// Sources/PaperHost/Viewport.swift (centred, scaled down to fit with a margin, never grown
// past its true size unless `fills`).

export const MAX_SCALE = 64;

export interface Fit {
  /** CSS pixels per screen point. */
  scale: number;
  /** The screen's top-left in the container, in CSS pixels. */
  x: number;
  y: number;
}

export function fitScreen(
  screen: { width: number; height: number },
  bounds: { width: number; height: number },
  options: { fills?: boolean; margin?: number } = {},
): Fit | null {
  const fills = options.fills ?? false;
  const margin = fills ? 0 : (options.margin ?? 16);
  const availableWidth = bounds.width - margin * 2;
  const availableHeight = bounds.height - margin * 2;
  const finite = [screen.width, screen.height, bounds.width, bounds.height, availableWidth, availableHeight].every(Number.isFinite);
  if (!finite || screen.width <= 0 || screen.height <= 0 || availableWidth <= 0 || availableHeight <= 0) return null;
  const fitted = Math.min(availableWidth / screen.width, availableHeight / screen.height, MAX_SCALE);
  if (!(fitted > 0)) return null;
  const scale = fills ? fitted : Math.min(1, fitted);
  return {
    scale,
    x: (bounds.width - screen.width * scale) / 2,
    y: (bounds.height - screen.height * scale) / 2,
  };
}

/** A point in the container (CSS pixels) as a point on the screen. */
export function toScreenPoint(fit: Fit, x: number, y: number): { x: number; y: number } {
  return { x: (x - fit.x) / fit.scale, y: (y - fit.y) / fit.scale };
}
