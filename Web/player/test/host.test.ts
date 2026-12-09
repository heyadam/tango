import assert from "node:assert/strict";
import { test } from "node:test";
import { lucideGlyph, lucideLineWidth, parseIconName } from "../src/icons.ts";
import { keyName } from "../src/keys.ts";
import { fitScreen, toScreenPoint } from "../src/viewport.ts";
import { uniformValue } from "../src/render/shaders.ts";
import { layerMatrix } from "../src/render/layers.ts";
import { apply } from "../src/gl/affine.ts";
import type { Layer } from "../src/frame.ts";

test("the screen is fitted as Viewport.fit does: centred, a 16 point margin, never grown", () => {
  const fit = fitScreen({ width: 402, height: 874 }, { width: 1000, height: 600 })!;
  assert.equal(fit.scale, (600 - 32) / 874);
  assert.equal(fit.y, 16);
  assert.equal(fit.x, (1000 - 402 * fit.scale) / 2);
  const roomy = fitScreen({ width: 402, height: 874 }, { width: 2000, height: 2000 })!;
  assert.equal(roomy.scale, 1);
  assert.deepEqual([roomy.x, roomy.y], [(2000 - 402) / 2, (2000 - 874) / 2]);
  const filled = fitScreen({ width: 100, height: 100 }, { width: 400, height: 200 }, { fills: true })!;
  assert.equal(filled.scale, 2);
  assert.equal(fitScreen({ width: 0, height: 10 }, { width: 10, height: 10 }), null);
  assert.equal(fitScreen({ width: 10, height: 10 }, { width: 20, height: 20 }, { margin: 10 }), null);
  const p = toScreenPoint(fit, fit.x + 10 * fit.scale, fit.y + 20 * fit.scale);
  assert.ok(Math.abs(p.x - 10) < 1e-9 && Math.abs(p.y - 20) < 1e-9);
});

test("keys are named as the Mac Viewer names them", () => {
  assert.equal(keyName(" "), "space");
  assert.equal(keyName("Enter"), "return");
  assert.equal(keyName("Escape"), "escape");
  assert.equal(keyName("ArrowUp"), "up");
  assert.equal(keyName("ArrowDown"), "down");
  assert.equal(keyName("ArrowLeft"), "left");
  assert.equal(keyName("ArrowRight"), "right");
  assert.equal(keyName("A"), "a");
  assert.equal(keyName("é"), "é");
  assert.equal(keyName("Shift"), null);
  assert.equal(keyName("Dead"), null);
  // The rest by AppKit's characters, as charactersIgnoringModifiers gives them.
  assert.equal(keyName("Backspace"), "\u{7f}");
  assert.equal(keyName("Delete"), "\u{f728}");
  assert.equal(keyName("Tab"), "\t");
  assert.equal(keyName("Home"), "\u{f729}");
  assert.equal(keyName("PageDown"), "\u{f72d}");
  assert.equal(keyName("F1"), "\u{f704}");
  assert.equal(keyName("F12"), "\u{f70f}");
});

test("icon names read as IconName reads them", () => {
  assert.deepEqual(parseIconName("heart.fill"), { set: "sf", name: "heart.fill", filled: true });
  assert.deepEqual(parseIconName("sf:star"), { set: "sf", name: "star", filled: false });
  assert.deepEqual(parseIconName("lucide:heart"), { set: "lucide", name: "heart", filled: false });
  assert.deepEqual(parseIconName("material-rounded:favorite.fill"), { set: "material-rounded", name: "favorite", filled: true });
  assert.equal(parseIconName("nope:thing"), null);
  assert.equal(parseIconName("  "), null);
});

test("Lucide shapes become paths, with the weight's line width", () => {
  const glyph = lucideGlyph(["c 12 12 10", "C 6 6 1", "r 2 3 20 18 2", "l 1 2 3 4", "p M4 4h16"], 700);
  assert.equal(glyph.viewBox, 24);
  assert.equal(glyph.paths.length, 5);
  assert.equal(glyph.fills!.length, 1);
  assert.equal(glyph.lineWidth, 3.5);
  assert.equal(lucideLineWidth(400), 2);
  assert.equal(lucideLineWidth(50), 0.5);
  assert.equal(lucideLineWidth(2000), 4.5);
  assert.match(glyph.paths[2]!, /^M4 3H20A2 2 0 0 1 22 5/);
});

test("shader inputs are set as ShaderSurface writes them, defaults filling what the frame leaves out", () => {
  assert.equal(uniformValue({ name: "u_in_r", input: "r", kind: "float", defaultValue: 28 }, undefined), 28);
  assert.equal(uniformValue({ name: "u_in_r", input: "r", kind: "float", defaultValue: 28 }, { type: "number", value: 22 }), 22);
  assert.equal(uniformValue({ name: "u_in_n", input: "n", kind: "int" }, { type: "number", value: 3.9 }), 3);
  assert.equal(uniformValue({ name: "u_in_b", input: "b", kind: "bool" }, { type: "bool", value: true }), 1);
  assert.deepEqual(uniformValue({ name: "u_in_t", input: "t", kind: "float4", defaultValue: [1, 1, 1, 0.2] }, undefined), [1, 1, 1, 0.2]);
  assert.deepEqual(uniformValue({ name: "u_in_c", input: "c", kind: "float3" }, { type: "color", value: [0.1, 0.2, 0.3, 0.4] }), [0.1, 0.2, 0.3]);
  assert.deepEqual(uniformValue({ name: "u_in_p", input: "p", kind: "float2", defaultValue: { x: 4, y: 5 } }, undefined), [4, 5]);
  assert.deepEqual(uniformValue({ name: "u_in_c", input: "c", kind: "float4", defaultValue: { red: 1, green: 0, blue: 0 } }, undefined), [1, 0, 0, 1]);
});

test("a view turns clockwise about its centre and scales about it", () => {
  const layer = { x: 10, y: 20, width: 100, height: 40, scale: 2, rotation: 90 } as Layer;
  const m = layerMatrix(layer);
  const centre = apply(m, 50, 20);
  assert.ok(Math.abs(centre[0] - 60) < 1e-9 && Math.abs(centre[1] - 40) < 1e-9);
  // The top-left corner, turned a quarter clockwise (y down) and doubled, is up and right of the centre.
  const corner = apply(m, 0, 0);
  assert.ok(Math.abs(corner[0] - (60 + 40)) < 1e-9 && Math.abs(corner[1] - (40 - 100)) < 1e-9);
});
