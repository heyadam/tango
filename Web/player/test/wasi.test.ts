import assert from "node:assert/strict";
import { test } from "node:test";
import { WasiExit, wasiImports } from "../src/wasi.ts";

function shim() {
  const memory = new WebAssembly.Memory({ initial: 1 });
  const written: Array<[number, string]> = [];
  const imports = wasiImports({ memory: () => memory, write: (fd, text) => written.push([fd, text]), now: () => 1234.5 }) as Record<string, (...args: unknown[]) => unknown>;
  return { memory, written, imports, view: new DataView(memory.buffer) };
}

test("the clocks: the wall clock in nanoseconds, the others from the page's own", () => {
  const { imports, view } = shim();
  const before = BigInt(Date.now()) * 1_000_000n;
  assert.equal(imports.clock_time_get!(0, 0n, 64), 0);
  const wall = view.getBigUint64(64, true);
  assert.ok(wall >= before && wall < before + 5_000_000_000n);
  assert.equal(imports.clock_time_get!(1, 0n, 72), 0);
  assert.equal(view.getBigUint64(72, true), 1_234_500_000n);
  assert.equal(imports.clock_res_get!(1, 80), 0);
  assert.equal(view.getBigUint64(80, true), 1000n);
});

test("random bytes fill what was asked, even past what getRandomValues takes at once", () => {
  const { imports, memory } = shim();
  assert.equal(imports.random_get!(1024, 40000), 0);
  const bytes = new Uint8Array(memory.buffer, 1024, 40000);
  assert.ok(bytes.some((b) => b !== 0));
  assert.equal(new Uint8Array(memory.buffer, 1024 + 40000, 16).every((b) => b === 0), true, "nothing past the end");
});

test("stdout and stderr are written as text; other descriptors are refused", () => {
  const { imports, view, memory, written } = shim();
  const text = new TextEncoder().encode("héllo\n");
  new Uint8Array(memory.buffer).set(text, 512);
  view.setUint32(256, 512, true);
  view.setUint32(260, 3, true);
  view.setUint32(264, 515, true);
  view.setUint32(268, text.length - 3, true);
  assert.equal(imports.fd_write!(2, 256, 2, 300), 0);
  assert.equal(view.getUint32(300, true), text.length);
  assert.equal(written.map(([, t]) => t).join(""), "héllo\n");
  assert.equal(written[0]![0], 2);
  assert.equal(imports.fd_write!(5, 256, 1, 300), 8, "EBADF");
});

test("no arguments, no environment, no files; exiting throws", () => {
  const { imports, view } = shim();
  view.setUint32(0, 9, true);
  assert.equal(imports.args_sizes_get!(0, 4), 0);
  assert.equal(view.getUint32(0, true), 0);
  assert.equal(imports.environ_sizes_get!(0, 4), 0);
  assert.equal(imports.fd_prestat_get!(3, 0), 8, "no preopened directories");
  assert.equal(imports.path_open!(3, 0, 0, 0), 52, "ENOSYS for every other call");
  assert.equal(imports.poll_oneoff!(0, 0, 0, 0), 52);
  assert.throws(() => imports.proc_exit!(3), WasiExit);
});
