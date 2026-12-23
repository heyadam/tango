#!/usr/bin/env node
// Copies a .tango package and adds a Keyboard patch to it, for check-share.mjs: with one in
// the document the page keeps the keys it is sent from the browser, and a keyboard-only
// visitor must still be able to Tab out of the prototype (no gallery example has one).
//
//   node Web/tools/with-keyboard.mjs Sources/PaperGallery/Examples/ScreenFlow.tango /tmp/keys.tango

import { cpSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";

const [from, to] = process.argv.slice(2);
if (!from || !to) {
  console.error("usage: with-keyboard.mjs <in.tango> <out.tango>");
  process.exit(2);
}
rmSync(resolve(to), { recursive: true, force: true });
cpSync(resolve(from), resolve(to), { recursive: true });
const path = join(resolve(to), "document.json");
const document = JSON.parse(readFileSync(path, "utf8"));
document.graph.nodes.push({ id: "4B455953-0000-4000-8000-000000000001", inputs: {}, kind: "keyboard", position: { x: 48, y: 480 } });
writeFileSync(path, JSON.stringify(document));
