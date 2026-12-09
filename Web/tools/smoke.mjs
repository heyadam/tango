// Runs the engine built by `scripts/build-web.sh` in Node, with no browser: each gallery
// example is loaded and moved on a few hundred frames, to find what traps (an integer that
// overflows 32 bits, a stack that runs out) before a page does.
//
//   node Web/tools/smoke.mjs [engine.wasm] [document.json…]
//
// With no documents it runs every example in Sources/PaperGallery/Examples. Each runs in a
// fresh instance, so one that traps does not stop the rest. Exits 1 when any trapped.

import { readFileSync, readdirSync, existsSync } from "node:fs";
import { dirname, join, resolve, basename } from "node:path";
import { fileURLToPath } from "node:url";
import { wasiImportsFor } from "../player/src/wasi.ts";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const args = process.argv.slice(2);
const enginePath = args[0]?.endsWith(".wasm") ? args.shift() : join(root, "Web/dist/engine.wasm");
const examples = join(root, "Sources/PaperGallery/Examples");
const documents = args.length
  ? args
  : readdirSync(examples).filter((name) => name.endsWith(".tango")).sort().map((name) => join(examples, name, "document.json"));

if (!existsSync(enginePath)) {
  console.error(`No engine at ${enginePath}: run scripts/build-web.sh first.`);
  process.exit(2);
}
const module = new WebAssembly.Module(readFileSync(enginePath));

function run(path) {
  const output = [];
  let memory;
  const instance = new WebAssembly.Instance(module, {
    wasi_snapshot_preview1: wasiImportsFor(module, { memory: () => memory, write: (_fd, text) => output.push(text) }),
    // The page's side: nothing is measured (the engine's own guess), requests and sockets go nowhere.
    tango: { measure_text: () => 0, request: () => {}, socket: () => {}, log: (pointer, length) => output.push(Buffer.from(memory.buffer, pointer, length).toString("utf8") + "\n") },
  });
  memory = instance.exports.memory;
  const { _initialize, tango_alloc, tango_free, tango_load, tango_tick } = instance.exports;
  _initialize();
  const bytes = readFileSync(path);
  const pointer = tango_alloc(bytes.length);
  new Uint8Array(memory.buffer, pointer, bytes.length).set(bytes);
  const started = performance.now();
  const views = tango_load(pointer, bytes.length);
  tango_free(pointer);
  const loaded = performance.now() - started;
  let wanting = 0;
  const frames = 300;
  const ticking = performance.now();
  for (let frame = 0; frame < frames; frame++) {
    tango_tick(1 / 60);
    wanting += instance.exports.tango_wants_frame();
  }
  const ticked = performance.now() - ticking;
  return {
    views,
    wanting,
    loaded: loaded.toFixed(1),
    perFrame: (ticked / frames).toFixed(3),
    memory: (memory.buffer.byteLength / 1048576).toFixed(0),
    output: output.join("").trim(),
  };
}

let trapped = 0;
for (const path of documents) {
  const name = basename(dirname(path)).replace(/\.tango$/, "") || basename(path);
  try {
    const result = run(path);
    const said = result.output ? `  says: ${result.output.split("\n").slice(0, 3).join(" | ")}` : "";
    console.log(
      `${name.padEnd(22)} views ${String(result.views).padStart(4)}  load ${result.loaded.padStart(6)} ms  ` +
        `frame ${result.perFrame} ms  wanted ${result.wanting}/300  memory ${result.memory} MB${said}`,
    );
    if (result.views < 0) trapped++;
  } catch (error) {
    trapped++;
    console.log(`${name.padEnd(22)} TRAPPED: ${error.message}`);
    if (error.stack) console.log(error.stack.split("\n").slice(1, 8).join("\n"));
  }
}
process.exit(trapped ? 1 : 0);
