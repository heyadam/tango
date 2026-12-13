// What the engine imports from WASI (`wasi_snapshot_preview1`): only what it needs to start,
// keep time, draw random numbers and write a line. It has no files, no arguments and no
// environment; every other call is refused. Shared by the page (`wasm.ts`) and
// `Web/tools/smoke.mjs` (Node).

const OK = 0;
const BAD_DESCRIPTOR = 8;
const NOT_SUPPORTED = 52;

export interface WasiOptions {
  /** The module's memory, once it is instantiated. */
  memory: () => WebAssembly.Memory;
  /** A line (or part of one) written to stdout (1) or stderr (2). */
  write?: (fd: number, text: string) => void;
  /** Milliseconds, monotonic: `performance.now`. */
  now?: () => number;
}

/** Thrown by `proc_exit`: the module asked to stop, which a library never should. */
export class WasiExit extends Error {
  readonly code: number;
  constructor(code: number) {
    super(`proc_exit(${code})`);
    this.code = code;
  }
}

export function wasiImports(options: WasiOptions): WebAssembly.ModuleImports {
  const view = (): DataView => new DataView(options.memory().buffer);
  const decoder = new TextDecoder();
  const now = options.now ?? (() => (typeof performance !== "undefined" ? performance.now() : Date.now()));
  const imports: Record<string, (...args: never[]) => number | void> = {
    args_sizes_get: (count: number, size: number) => {
      view().setUint32(count, 0, true);
      view().setUint32(size, 0, true);
      return OK;
    },
    args_get: () => OK,
    environ_sizes_get: (count: number, size: number) => {
      view().setUint32(count, 0, true);
      view().setUint32(size, 0, true);
      return OK;
    },
    environ_get: () => OK,
    clock_res_get: (_id: number, resolution: number) => {
      view().setBigUint64(resolution, 1000n, true);
      return OK;
    },
    clock_time_get: (id: number, _precision: bigint, time: number) => {
      // 0 is the wall clock; the others (monotonic, CPU time) all count from the page's start.
      const nanoseconds = id === 0 ? BigInt(Date.now()) * 1_000_000n : BigInt(Math.round(now() * 1_000_000));
      view().setBigUint64(time, nanoseconds, true);
      return OK;
    },
    random_get: (buffer: number, length: number) => {
      const bytes = new Uint8Array(options.memory().buffer, buffer, length);
      // getRandomValues fills at most 65536 bytes a call.
      for (let at = 0; at < length; at += 65536) crypto.getRandomValues(bytes.subarray(at, Math.min(at + 65536, length)));
      return OK;
    },
    fd_write: (fd: number, iovs: number, count: number, written: number) => {
      if (fd !== 1 && fd !== 2) return BAD_DESCRIPTOR;
      const memory = new Uint8Array(options.memory().buffer);
      const v = view();
      let total = 0;
      let text = "";
      for (let index = 0; index < count; index++) {
        const pointer = v.getUint32(iovs + index * 8, true);
        const length = v.getUint32(iovs + index * 8 + 4, true);
        text += decoder.decode(memory.subarray(pointer, pointer + length));
        total += length;
      }
      v.setUint32(written, total, true);
      if (text) (options.write ?? defaultWrite)(fd, text);
      return OK;
    },
    fd_fdstat_get: (fd: number, stat: number) => {
      if (fd > 2) return BAD_DESCRIPTOR;
      // A character device, with no rights to speak of.
      new Uint8Array(options.memory().buffer, stat, 24).fill(0);
      view().setUint8(stat, 2);
      return OK;
    },
    fd_prestat_get: () => BAD_DESCRIPTOR, // no directories are open
    fd_close: () => BAD_DESCRIPTOR,
    fd_seek: () => BAD_DESCRIPTOR,
    fd_read: () => BAD_DESCRIPTOR,
    proc_exit: (code: number) => {
      throw new WasiExit(code);
    },
  };
  // Every other call (files, directories, polling) is refused.
  return new Proxy(imports, {
    get: (target, name: string) => target[name] ?? (() => NOT_SUPPORTED),
  }) as WebAssembly.ModuleImports;
}

/** Fills in every WASI function `module` imports, so instantiating never misses one. */
export function wasiImportsFor(module: WebAssembly.Module, options: WasiOptions): WebAssembly.ModuleImports {
  const shim = wasiImports(options);
  const out: WebAssembly.ModuleImports = {};
  for (const entry of WebAssembly.Module.imports(module)) {
    if (entry.module === "wasi_snapshot_preview1" && entry.kind === "function") out[entry.name] = shim[entry.name]!;
  }
  return out;
}

const pending: Record<number, string> = {};
function defaultWrite(fd: number, text: string): void {
  // Lines are written whole: Swift's print sends a line in pieces.
  const joined = (pending[fd] ?? "") + text;
  const lines = joined.split("\n");
  pending[fd] = lines.pop() ?? "";
  for (const line of lines) (fd === 2 ? console.warn : console.log)(`[tango] ${line}`);
}
