// Writes a recording by hand (with the test encoder) that exercises what the gallery's
// recordings do not: background blur, a text field being typed in, group opacity, nested
// clips under rotation, an ellipse's stroke and shadow, pictures, a drawing, placeholders.
//   node tools/synthetic.mjs <out folder>
// A video at <out folder>/assets/sunset.webm, if there is one, is shown paused at 1.5 s, fitted.
import { existsSync } from "node:fs";
import { mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { Kind } from "../src/frame.ts";
import { TestFrameEncoder } from "../src/testing/encode.ts";
import { writePNG } from "./png.mjs";

const out = process.argv[2];
if (!out) {
  console.error("usage: node tools/synthetic.mjs <out folder>");
  process.exit(2);
}
await mkdir(join(out, "assets"), { recursive: true });

// A picture: diagonal stripes with a circle, 240 × 160.
const W = 240, H = 160;
const data = Buffer.alloc(W * H * 4);
for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) {
  const i = (y * W + x) * 4;
  const stripe = Math.floor((x + y) / 16) % 2 === 0;
  const inCircle = (x - 170) ** 2 + (y - 70) ** 2 < 40 ** 2;
  data[i] = inCircle ? 250 : stripe ? 40 : 230;
  data[i + 1] = inCircle ? 200 : stripe ? 120 : 90;
  data[i + 2] = inCircle ? 60 : stripe ? 200 : 60;
  data[i + 3] = 255;
}
await writeFile(join(out, "assets", "stripes.png"), writePNG({ width: W, height: H, data }));

const hasVideo = existsSync(join(out, "assets", "sunset.webm"));

const drawing = JSON.stringify([
  ["b"], ["a", 60, 50, 36, 0, Math.PI * 2, 0], ["F", { kind: "linear", x0: 24, y0: 14, x1: 96, y1: 86, stops: [[0, "#ff2d55"], [1, "#5856d6"]] }, 1],
  ["sr", 8, 8, 104, 84, "#00000055", 1, null, 3, "round", "round", [6, 4]],
  ["t", "drawn", 60, 98, "#1c1c1e", 1, null, 13, 600, "center", "alphabetic"],
]);

const screen = {
  key: "screen#0", kind: Kind.screen, name: "Screen", width: 402, height: 874, fill: [0.95, 0.95, 0.97, 1], clips: true,
  children: [
    { key: "pic#0", kind: Kind.image, name: "Picture", x: 16, y: 60, width: 370, height: 180, cornerRadius: 28, image: "stripes.png",
      children: [{ key: "badge#0", kind: Kind.view, name: "Badge", x: 300, y: -20, width: 100, height: 60, cornerRadius: 30, fill: [1, 0.8, 0, 1] }] },
    { key: "blur#0", kind: Kind.view, name: "Material", x: 40, y: 150, width: 322, height: 70, cornerRadius: 22, fill: [1, 1, 1, 0.35], backgroundBlur: 16,
      stroke: [1, 1, 1, 0.8], strokeWidth: 1,
      children: [{ key: "mat-text#0", kind: Kind.text, name: "Label", x: 16, y: 12, width: 290, height: 46, text: { text: "Blurred behind, with a long line that wraps onto a second", fontSize: 17, fontWeight: 600, color: [0.1, 0.1, 0.12, 1], alignment: 1 } }] },
    { key: "group#0", kind: Kind.view, name: "Faded group", x: 24, y: 262, width: 160, height: 110, opacity: 0.5,
      children: [
        { key: "g1#0", kind: Kind.view, x: 0, y: 0, width: 110, height: 110, cornerRadius: 24, fill: [0, 0.48, 1, 1] },
        { key: "g2#0", kind: Kind.view, x: 50, y: 0, width: 110, height: 110, cornerRadius: 24, fill: [1, 0.23, 0.19, 1] },
      ] },
    { key: "turned#0", kind: Kind.view, name: "Turned clip", x: 220, y: 262, width: 150, height: 110, rotation: 12, cornerRadius: 26, clips: true, fill: [0.2, 0.78, 0.35, 1],
      shadow: [0, 0, 0, 0.35], shadowRadius: 16, shadowOffset: [0, 8],
      children: [
        { key: "inner#0", kind: Kind.view, x: 70, y: 40, width: 120, height: 120, cornerRadius: 40, clips: true, rotation: -30, fill: [1, 1, 1, 0.9],
          children: [{ key: "dot#0", kind: Kind.ellipse, x: -20, y: -20, width: 70, height: 70, fill: [1, 0.58, 0, 1] }] },
      ] },
    { key: "ring#0", kind: Kind.ellipse, name: "Ring", x: 40, y: 410, width: 90, height: 90, fill: [1, 1, 1, 1], stroke: [0.35, 0.34, 0.84, 1], strokeWidth: 8,
      shadow: [0.35, 0.34, 0.84, 0.5], shadowRadius: 20, shadowOffset: [0, 10] },
    { key: "drawn#0", kind: Kind.view, name: "Drawn", x: 160, y: 404, width: 120, height: 110, cornerRadius: 16, fill: [1, 1, 1, 1], drawing: { stamp: 1, json: drawing } },
    { key: "missing#0", kind: Kind.image, name: "Missing", x: 300, y: 410, width: 80, height: 80, cornerRadius: 18, image: "not-there.png" },
    { key: "pending#0", kind: Kind.image, name: "Pending", x: 300, y: 500, width: 80, height: 30, cornerRadius: 8, image: "fetched:abc" },
    { key: "field#0", kind: Kind.textField, name: "Field", x: 16, y: 548, width: 370, height: 44, cornerRadius: 10, fill: [1, 1, 1, 1], stroke: [0.8, 0.8, 0.82, 1], strokeWidth: 1, isEditing: true,
      text: { text: "Typing into a field that is far too long to fit inside it", fontSize: 17, color: [0, 0, 0, 1] } },
    { key: "field2#0", kind: Kind.textField, name: "Empty field", x: 16, y: 604, width: 370, height: 44, cornerRadius: 10, fill: [1, 1, 1, 1],
      text: { text: "", placeholder: "Placeholder at 30%", fontSize: 17, color: [0, 0, 0, 1] } },
    { key: "trunc#0", kind: Kind.text, name: "Truncated", x: 16, y: 662, width: 200, height: 22, text: { text: "A single line that is cut off at the end", fontSize: 17, color: [0.2, 0.2, 0.2, 1], singleLine: true } },
    { key: "right#0", kind: Kind.text, name: "Right", x: 226, y: 662, width: 160, height: 22, text: { text: "Right, italic", fontSize: 17, italic: true, color: [0.2, 0.2, 0.2, 1], alignment: 2 } },
    { key: "cam#0", kind: Kind.camera, name: "Camera", x: 16, y: 700, width: 110, height: 110, cornerRadius: 20 },
    { key: "vid#0", kind: Kind.video, name: "Video", x: 136, y: 700, width: 130, height: 110, cornerRadius: 20, fill: [0.1, 0.1, 0.1, 1],
      video: hasVideo ? { name: "sunset.webm", fit: true, time: 1.5, muted: true } : { name: "none.mov" } },
    { key: "comp#0", kind: Kind.component, name: "Component", x: 276, y: 700, width: 110, height: 110 },
    { key: "sym#0", kind: Kind.symbol, name: "Symbol", x: 300, y: 820, width: 40, height: 40, fill: [1, 0.18, 0.33, 1], symbol: { name: "lucide:heart" } },
    { key: "sym2#0", kind: Kind.symbol, name: "Unknown symbol", x: 350, y: 820, width: 40, height: 40, fill: [0, 0, 0, 1], symbol: { name: "no.such.symbol" } },
  ],
};
const bytes = new TestFrameEncoder().encode([screen]);
await writeFile(join(out, "frame-0000.bin"), bytes);
await writeFile(join(out, "manifest.json"), JSON.stringify({ width: 402, height: 874, frames: ["frame-0000.bin"], secondsPerFrame: 1 / 60, assets: hasVideo ? ["stripes.png", "sunset.webm"] : ["stripes.png"], shaders: [], stills: {} }, null, 2));
console.log(`wrote ${out}`);
