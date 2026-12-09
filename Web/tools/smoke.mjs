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
import { webcrypto } from "node:crypto";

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

/// What the engine imports from WASI: only what it needs to start, keep time, draw random
/// numbers and write a line. It has no files, no arguments and no environment.
function wasi(getMemory, output) {
  const ok = 0, badDescriptor = 8, notSupported = 52;
  const view = () => new DataView(getMemory().buffer);
  const imports = {
    args_sizes_get: (count, size) => { view().setUint32(count, 0, true); view().setUint32(size, 0, true); return ok; },
    args_get: () => ok,
    environ_sizes_get: (count, size) => { view().setUint32(count, 0, true); view().setUint32(size, 0, true); return ok; },
    environ_get: () => ok,
    clock_res_get: (_id, resolution) => { view().setBigUint64(resolution, 1000n, true); return ok; },
    clock_time_get: (id, _precision, time) => {
      const now = id === 0 ? BigInt(Date.now()) * 1_000_000n : process.hrtime.bigint();
      view().setBigUint64(time, now, true);
      return ok;
    },
    random_get: (buffer, length) => {
      webcrypto.getRandomValues(new Uint8Array(getMemory().buffer, buffer, length));
      return ok;
    },
    fd_write: (fd, iovs, count, written) => {
      if (fd !== 1 && fd !== 2) return badDescriptor;
      const memory = new Uint8Array(getMemory().buffer);
      let total = 0;
      for (let index = 0; index < count; index++) {
        const pointer = view().getUint32(iovs + index * 8, true);
        const length = view().getUint32(iovs + index * 8 + 4, true);
        output.push(Buffer.from(memory.subarray(pointer, pointer + length)).toString("utf8"));
        total += length;
      }
      view().setUint32(written, total, true);
      return ok;
    },
    fd_fdstat_get: (fd, stat) => {
      if (fd > 2) return badDescriptor;
      // A character device, with no rights to speak of.
      new Uint8Array(getMemory().buffer, stat, 24).fill(0);
      view().setUint8(stat, 2);
      return ok;
    },
    fd_prestat_get: () => badDescriptor, // no directories are open
    proc_exit: (code) => { throw new Error(`proc_exit(${code})`); },
  };
  // Every other call (files, directories, polling) is refused.
  return new Proxy(imports, {
    get: (target, name) => target[name] ?? (() => notSupported),
  });
}

function run(path) {
  const output = [];
  let memory;
  const instance = new WebAssembly.Instance(module, {
    wasi_snapshot_preview1: wasi(() => memory, output),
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
  for (let frame = 0; frame < frames; frame++) wanting += tango_tick(1 / 60);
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
