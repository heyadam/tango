// Icon names and the Lucide catalog, read the way `IconName` and `LucideIcons.pathData`
// read them (Sources/PaperEngine/Icons.swift).

import type { IconGlyph, IconProvider } from "./providers.ts";
import { own } from "./own.ts";

export type IconSet = "sf" | "lucide" | "material" | "material-rounded" | "material-sharp";

export interface IconName {
  set: IconSet;
  name: string;
  filled: boolean;
}

const SETS: readonly IconSet[] = ["sf", "lucide", "material", "material-rounded", "material-sharp"];

/** A Symbol view's value: a bare name is an SF Symbol; `set:name` another set's icon. */
export function parseIconName(value: string): IconName | null {
  const text = value.trim();
  if (text === "") return null;
  const colon = text.indexOf(":");
  if (colon < 0) return { set: "sf", name: text, filled: text.endsWith(".fill") };
  const set = text.slice(0, colon).toLowerCase() as IconSet;
  if (!SETS.includes(set)) return null;
  let name = text.slice(colon + 1).trim();
  // The engine never writes "sf:"; a hand-written one is still an SF Symbol.
  if (set === "sf") return name === "" ? null : { set, name, filled: name.endsWith(".fill") };
  let filled = false;
  if (name.endsWith(".fill")) {
    filled = true;
    name = name.slice(0, -5);
  }
  if (name === "") return null;
  return { set, name, filled: filled && set !== "lucide" };
}

/** Lucide's line width at a weight: 2 at regular, from half a unit to four and a half. */
export function lucideLineWidth(weight: number): number {
  if (!Number.isFinite(weight)) return 2;
  return Math.min(Math.max(weight / 200, 0.5), 4.5);
}

function numbers(text: string): number[] {
  return (text.match(/-?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?/gi) ?? []).map(Number);
}

function f(n: number): string {
  return String(Math.round(n * 1e4) / 1e4);
}

function ellipse(cx: number, cy: number, rx: number, ry: number): string | null {
  if (!(rx > 0 && ry > 0) || ![cx, cy, rx, ry].every(Number.isFinite)) return null;
  const arc = `A${f(rx)} ${f(ry)} 0 1 0 `;
  return `M${f(cx - rx)} ${f(cy)}${arc}${f(cx + rx)} ${f(cy)}${arc}${f(cx - rx)} ${f(cy)}Z`;
}

/** One icon of `lucide.json` ("p …", "c cx cy r", "r x y w h rx ry", "l", "e", "o", "g") as paths. */
export function lucideGlyph(shapes: readonly string[], weight = 400): IconGlyph {
  const stroked: string[] = [];
  const filled: string[] = [];
  for (const shape of shapes) {
    const kind = shape[0];
    const rest = shape.slice(2);
    const n = numbers(rest);
    switch (kind) {
      case "p":
        stroked.push(rest);
        break;
      case "c":
      case "C": {
        const circle = n.length >= 3 ? ellipse(n[0]!, n[1]!, n[2]!, n[2]!) : null;
        if (!circle) break;
        stroked.push(circle);
        if (kind === "C") filled.push(circle);
        break;
      }
      case "r": {
        if (n.length < 4) break;
        const [x, y, w, h] = [n[0]!, n[1]!, n[2]!, n[3]!];
        const rx = Math.min(Math.max(n[4] ?? 0, 0), w / 2);
        const ry = Math.min(Math.max(n[5] ?? rx, 0), h / 2);
        if (rx > 0 && ry > 0) {
          const arc = `A${f(rx)} ${f(ry)} 0 0 1 `;
          stroked.push(
            `M${f(x + rx)} ${f(y)}H${f(x + w - rx)}${arc}${f(x + w)} ${f(y + ry)}` +
              `V${f(y + h - ry)}${arc}${f(x + w - rx)} ${f(y + h)}` +
              `H${f(x + rx)}${arc}${f(x)} ${f(y + h - ry)}` +
              `V${f(y + ry)}${arc}${f(x + rx)} ${f(y)}Z`,
          );
        } else {
          stroked.push(`M${f(x)} ${f(y)}H${f(x + w)}V${f(y + h)}H${f(x)}Z`);
        }
        break;
      }
      case "l":
        if (n.length >= 4) stroked.push(`M${f(n[0]!)} ${f(n[1]!)}L${f(n[2]!)} ${f(n[3]!)}`);
        break;
      case "e": {
        const oval = n.length >= 4 ? ellipse(n[0]!, n[1]!, n[2]!, n[3]!) : null;
        if (oval) stroked.push(oval);
        break;
      }
      case "o":
      case "g": {
        if (n.length < 4) break;
        let d = `M${f(n[0]!)} ${f(n[1]!)}`;
        for (let i = 2; i + 1 < n.length; i += 2) d += `L${f(n[i]!)} ${f(n[i + 1]!)}`;
        if (kind === "g") d += "Z";
        stroked.push(d);
        break;
      }
    }
  }
  return { viewBox: 24, paths: stroked, fills: filled, lineWidth: lucideLineWidth(weight) };
}

/** An icon provider over the shipped catalog's JSON (`{"icons": {name: shapes}}`). */
export function lucideProvider(catalog: { icons: Record<string, readonly string[]> }): IconProvider {
  return (value, weight) => {
    const icon = parseIconName(value);
    if (!icon || icon.set !== "lucide") return null;
    const shapes = own(catalog.icons, icon.name);
    if (!Array.isArray(shapes)) return null;
    return shapes ? lucideGlyph(shapes, weight) : null;
  };
}
