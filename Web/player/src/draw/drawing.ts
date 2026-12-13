// What an extension's view drew, painted again with Canvas 2D. The commands are the JSON
// `DrawCommand.read` reads (Sources/PaperEngine/Drawing.swift): an array of steps, each a
// short name and its arguments, in the view's points, y down. They follow the HTML canvas,
// so each step is one call here.

import { cssFont } from "../text.ts";
import type { Canvas2D } from "./canvas.ts";

type Step = readonly unknown[];

function num(step: Step, index: number): number {
  const value = step[index];
  if (typeof value !== "number" || !Number.isFinite(value)) return 0;
  return Math.min(Math.max(value, -1e7), 1e7);
}

function str(step: Step, index: number): string {
  const value = step[index];
  return typeof value === "string" ? value : "";
}

function paint(c: Canvas2D, value: unknown): string | CanvasGradient {
  if (typeof value === "string") return value;
  if (typeof value !== "object" || value === null) return "#000000";
  const spec = value as Record<string, unknown>;
  const n = (key: string): number => {
    const v = spec[key];
    return typeof v === "number" && Number.isFinite(v) ? v : 0;
  };
  const stops = (Array.isArray(spec["stops"]) ? (spec["stops"] as unknown[]) : [])
    .filter((s): s is [number, string] => Array.isArray(s) && typeof s[0] === "number" && typeof s[1] === "string")
    .slice(0, 32)
    .sort((a, b) => a[0] - b[0]);
  if (stops.length === 0) return "#000000";
  const gradient =
    spec["kind"] === "radial"
      ? c.createRadialGradient(n("x0"), n("y0"), Math.max(n("r0"), 0), n("x1"), n("y1"), Math.max(n("r1"), 0))
      : c.createLinearGradient(n("x0"), n("y0"), n("x1"), n("y1"));
  for (const [at, color] of stops) {
    try {
      gradient.addColorStop(Math.min(Math.max(at, 0), 1), color);
    } catch {
      // A colour the canvas cannot read is left out, as the native reader drops it.
    }
  }
  return gradient;
}

/** Sets fill or stroke paint, alpha and shadow from a style at `index` (paint, alpha, shadow). */
function style(c: Canvas2D, step: Step, index: number, stroke: boolean): void {
  const p = paint(c, step[index] ?? "#000000");
  if (stroke) c.strokeStyle = p;
  else c.fillStyle = p;
  c.globalAlpha = Math.min(Math.max(num(step, index + 1), 0), 1);
  const shadow = step[index + 2];
  if (Array.isArray(shadow) && shadow.length === 4 && typeof shadow[0] === "string") {
    c.shadowColor = shadow[0];
    const n = (v: unknown): number => (typeof v === "number" && Number.isFinite(v) ? v : 0);
    c.shadowBlur = Math.min(Math.max(n(shadow[1]), 0), 200);
    c.shadowOffsetX = n(shadow[2]);
    c.shadowOffsetY = n(shadow[3]);
  } else {
    c.shadowColor = "transparent";
    c.shadowBlur = 0;
    c.shadowOffsetX = 0;
    c.shadowOffsetY = 0;
  }
}

function line(c: Canvas2D, step: Step, index: number): void {
  c.lineWidth = Math.min(Math.max(num(step, index), 0), 1000);
  const cap = str(step, index + 1);
  c.lineCap = cap === "round" || cap === "square" ? cap : "butt";
  const join = str(step, index + 2);
  c.lineJoin = join === "round" || join === "bevel" ? join : "miter";
  const dash = step[index + 3];
  c.setLineDash(Array.isArray(dash) ? dash.slice(0, 16).map((d) => (typeof d === "number" && d > 0 ? d : 0)) : []);
}

export type DrawingImages = (name: string) => CanvasImageSource | null;

/** Replays `json` onto `c`, whose transform maps the view's points to pixels. Returns the
 * number of steps drawn; JSON that is not a list of steps draws nothing. */
export function replayDrawing(c: Canvas2D, json: string, images: DrawingImages = () => null): number {
  let steps: unknown;
  try {
    steps = JSON.parse(json);
  } catch {
    return 0;
  }
  if (!Array.isArray(steps)) return 0;
  let drawn = 0;
  for (const raw of steps.slice(0, 20_000)) {
    if (!Array.isArray(raw) || typeof raw[0] !== "string") continue;
    const step: Step = raw;
    const n = (i: number): number => num(step, i);
    switch (raw[0]) {
      case "sv": c.save(); break;
      case "rs": c.restore(); break;
      case "tr": c.translate(n(1), n(2)); break;
      case "sc": c.scale(n(1), n(2)); break;
      case "ro": c.rotate(n(1)); break;
      case "b": c.beginPath(); break;
      case "m": c.moveTo(n(1), n(2)); break;
      case "l": c.lineTo(n(1), n(2)); break;
      case "q": c.quadraticCurveTo(n(1), n(2), n(3), n(4)); break;
      case "c": c.bezierCurveTo(n(1), n(2), n(3), n(4), n(5), n(6)); break;
      case "a": c.arc(n(1), n(2), Math.max(n(3), 0), n(4), n(5), n(6) !== 0); break;
      case "r": c.rect(n(1), n(2), n(3), n(4)); break;
      case "rr": c.roundRect(n(1), n(2), n(3), n(4), Math.max(n(5), 0)); break;
      case "e": c.ellipse(n(1), n(2), Math.max(n(3), 0), Math.max(n(4), 0), 0, 0, Math.PI * 2); break;
      case "z": c.closePath(); break;
      case "C": c.clip(); break;
      case "F":
        c.save();
        style(c, step, 1, false);
        c.fill();
        c.restore();
        break;
      case "S":
        c.save();
        style(c, step, 1, true);
        line(c, step, 4);
        c.stroke();
        c.restore();
        break;
      case "fr":
        c.save();
        style(c, step, 5, false);
        c.fillRect(n(1), n(2), n(3), n(4));
        c.restore();
        break;
      case "sr":
        c.save();
        style(c, step, 5, true);
        line(c, step, 8);
        c.strokeRect(n(1), n(2), n(3), n(4));
        c.restore();
        break;
      case "cr": c.clearRect(n(1), n(2), n(3), n(4)); break;
      case "t": {
        c.save();
        style(c, step, 4, false);
        c.font = cssFont({ family: "", size: Math.min(Math.max(n(7), 1), 2000), weight: n(8) || 400, italic: false });
        const align = str(step, 9);
        c.textAlign = align === "center" || align === "right" ? align : "left";
        const baseline = str(step, 10);
        c.textBaseline = baseline === "top" || baseline === "middle" || baseline === "bottom" ? baseline : "alphabetic";
        c.fillText(str(step, 1).slice(0, 2000), n(2), n(3));
        c.restore();
        break;
      }
      case "i": {
        const picture = images(str(step, 1));
        if (picture) {
          c.save();
          c.globalAlpha = Math.min(Math.max(n(6), 0), 1);
          c.drawImage(picture, n(2), n(3), n(4), n(5));
          c.restore();
        }
        break;
      }
      default:
        continue;
    }
    drawn++;
  }
  return drawn;
}
