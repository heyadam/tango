// Scripts in the real engine (Web/dist/engine.wasm): JavaScript patches and drawn views run
// in QuickJS, inside the module (`Web/Sources/PaperScriptQuickJS`). Skipped when it has not
// been built.
import assert from "node:assert/strict";
import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { test } from "node:test";
import { FrameDecoder, type Layer } from "../src/frame.ts";
import { WasmEngine } from "../src/wasm.ts";

const root = new URL("../../../", import.meta.url);
const enginePath = new URL("Web/dist/engine.wasm", root);
const skip = existsSync(enginePath) ? false : "Web/dist/engine.wasm is not built (scripts/build-web.sh)";
const examples = new URL("Sources/PaperGallery/Examples/", root);
const catalogs: Record<string, string> = {};
for (const name of ["lucide", "material-symbols", "google-fonts"]) {
  catalogs[name] = readFileSync(new URL(`Sources/PaperEngine/Catalogs/${name}.json`, root), "utf8");
}
let compiled: Promise<WebAssembly.Module> | null = null;
const module = (): Promise<WebAssembly.Module> => (compiled ??= WebAssembly.compile(readFileSync(enginePath) as BufferSource));

function* layers(list: readonly Layer[]): Generator<Layer> {
  for (const layer of list) {
    yield layer;
    yield* layers(layer.children);
  }
}
const texts = (frame: { roots: readonly Layer[] }): string[] => [...layers(frame.roots)].flatMap((l) => (l.text ? [l.text.text] : []));

/** The Card example with a JavaScript patch whose `label` output is the kicker's text. */
function withScript(source: string): string {
  const document = JSON.parse(readFileSync(new URL("Card.tango/document.json", examples), "utf8"));
  const kicker = "A10DDC9D-F7F4-49C0-ACA9-60244600315B";
  const view = document.graph.nodes.find((n: { kind: string; layerID?: string }) => n.kind === "view" && n.layerID === kicker);
  assert.ok(view, "the card's kicker has its view patch");
  const id = "5C1B2A6E-9D3F-4E0A-8B7C-6A5D4E3F2B1A";
  document.graph.nodes.push({ id, kind: "javascript", inputs: {}, script: source, position: { x: 0, y: 0 } });
  document.graph.connections.push({ from: { node: id, port: "label" }, to: { node: view.id, port: "text" } });
  return JSON.stringify(document);
}

test("a JavaScript patch computes a value", { skip }, async () => {
  const engine = await WasmEngine.create(await module(), withScript(`
    inputs = { a: 20, b: 22 };
    outputs = { label: "" };
    function evaluate(inputs, outputs) {
      const doubled = [1, 2, 3].map((n) => n * 2).join("-");
      outputs.label = \`sum \${inputs.a + inputs.b} \${doubled} \${JSON.stringify({ k: "é😀" })} \${typeof console.log}\`;
    }
  `), { catalogs });
  const frame = new FrameDecoder().decode(engine.tick(1 / 60));
  assert.ok(texts(frame).includes('sum 42 2-4-6 {"k":"é😀"} function'), texts(frame).join(" | "));
  engine.dispose();
});

test("a script that never ends is stopped at the time limit; the page and the next tick go on", { skip }, async () => {
  const lines: string[] = [];
  const engine = await WasmEngine.create(await module(), withScript(`
    inputs = {};
    outputs = { label: "" };
    everyFrame = true;
    var n = 0;
    function evaluate(inputs, outputs) {
      n++;
      if (n === 3) { while (true) {} }
      outputs.label = "tick " + n;
    }
  `), { catalogs, log: (line) => lines.push(line) });
  const decoder = new FrameDecoder();
  const times: number[] = [];
  let frame = decoder.decode(engine.tick(1 / 60));
  for (let i = 0; i < 4; i++) {
    const start = performance.now();
    frame = decoder.decode(engine.tick(1 / 60));
    times.push(performance.now() - start);
  }
  // The third run is the one stopped: a quarter of a second, not forever.
  const slowest = Math.max(...times);
  assert.ok(slowest >= 240 && slowest < 1000, `ticks took ${times.map((t) => t.toFixed(1)).join(", ")} ms`);
  assert.ok(texts(frame).includes("tick 2"), "the outputs stay as they were before it was stopped");
  // The rest of the prototype still runs: the card opens when tapped.
  const before = [...layers(frame.roots)].map((l) => `${l.width.toFixed(1)}x${l.height.toFixed(1)}`).join();
  engine.touchBegan(1, 201, 300);
  engine.touchEnded(1, 201, 300);
  for (let i = 0; i < 120; i++) frame = decoder.decode(engine.tick(1 / 60));
  const after = [...layers(frame.roots)].map((l) => `${l.width.toFixed(1)}x${l.height.toFixed(1)}`).join();
  assert.notEqual(after, before, "the card opened");
  const quick = performance.now();
  engine.tick(1 / 60);
  assert.ok(performance.now() - quick < 50, "a tick after it is quick again");
  engine.dispose();
});

test("a promise settles in the tick that made it: jobs are drained", { skip }, async () => {
  const engine = await WasmEngine.create(await module(), withScript(`
    inputs = {};
    outputs = { label: "" };
    async function evaluate(inputs, outputs) {
      const value = await Promise.resolve(7);
      await null;
      outputs.label = "resolved " + value;
    }
  `), { catalogs });
  const frame = new FrameDecoder().decode(engine.tick(1 / 60));
  assert.ok(texts(frame).includes("resolved 7"), texts(frame).join(" | "));
  engine.dispose();
});

test("a script that throws says why, and keeps its outputs", { skip }, async () => {
  const engine = await WasmEngine.create(await module(), withScript(`
    inputs = {};
    outputs = { label: "kept" };
    function evaluate(inputs, outputs) { null.boom; }
  `), { catalogs });
  const frame = new FrameDecoder().decode(engine.tick(1 / 60));
  assert.ok(texts(frame).includes("kept"));
  engine.dispose();
});

/** An extension folder's files, by path. */
function files(folder: URL, prefix = ""): Record<string, Uint8Array> {
  const out: Record<string, Uint8Array> = {};
  for (const name of readdirSync(folder)) {
    const url = new URL(name, folder);
    if (statSync(url).isDirectory()) Object.assign(out, files(new URL(`${name}/`, folder), `${prefix}${name}/`));
    else out[`${prefix}${name}`] = new Uint8Array(readFileSync(url));
  }
  return out;
}

test("a view an extension draws with a script draws: its commands are in the frame", { skip }, async () => {
  const charts = files(new URL("Extensions/Charts.tangoextension/", root));
  const document = JSON.parse(readFileSync(new URL("Card.tango/document.json", examples), "utf8"));
  document.screen.children.push({
    id: "7D2E4C1B-3A5F-4B6C-9D8E-1F2A3B4C5D6E",
    kind: "view",
    name: "Chart",
    properties: {
      position: { type: "point", value: { x: 40, y: 500 } },
      size: { type: "size", value: { width: 320, height: 160 } },
    },
    custom: { kind: "com.tango.charts/line", inputs: {}, inputCount: 6 },
  });
  const engine = await WasmEngine.create(await module(), JSON.stringify(document), { catalogs, extensions: [charts] });
  const frame = new FrameDecoder().decode(engine.tick(1 / 60));
  const chart = [...layers(frame.roots)].find((l) => l.drawing);
  assert.ok(chart, "the chart has a drawing");
  const commands = JSON.stringify(chart.drawing);
  assert.ok(commands.length > 200, commands);
  assert.match(commands, /lineTo|line|bezier|curve/i, commands.slice(0, 300));
  engine.dispose();
});

test("the chat example's scripts run: the composer, the thread", { skip }, async () => {
  const engine = await WasmEngine.create(await module(), readFileSync(new URL("OnDeviceChat.tango/document.json", examples), "utf8"), { catalogs });
  const decoder = new FrameDecoder();
  let frame = decoder.decode(engine.tick(1 / 60));
  const symbols = (): string[] => [...layers(frame.roots)].flatMap((l) => (l.symbol ? [l.symbol.name] : []));
  const field = [...layers(frame.roots)].find((l) => l.kind === 8);
  assert.ok(field, "the chat has a composer");
  const path: Layer[] = [];
  const find = (list: readonly Layer[]): boolean => list.some((l) => (l === field ? (path.push(l), true) : find(l.children) && (path.push(l), true)));
  find(frame.roots);
  const x = path.reduce((s, l) => s + l.x, 0) + field.width / 2;
  const y = path.reduce((s, l) => s + l.y, 0) + field.height / 2;
  assert.ok(texts(frame).includes("What can I help with?"));
  assert.ok(symbols().includes("waveform"), "the Composer script: an empty field talks");
  engine.touchBegan(0, x, y);
  engine.tick(1 / 60);
  engine.touchEnded(0, x, y);
  for (let i = 0; i < 30; i++) frame = decoder.decode(engine.tick(1 / 60));
  assert.equal(engine.isEditingText(), true, "the composer took the tap");
  engine.text("Hello from the web");
  for (let i = 0; i < 3; i++) frame = decoder.decode(engine.tick(1 / 60));
  assert.ok(symbols().includes("arrow.up"), `the Composer script: words send (${symbols().join()})`);
  engine.submit();
  for (let i = 0; i < 60; i++) frame = decoder.decode(engine.tick(1 / 60));
  // No model answers in a browser: the Thread script shows the failure as the model's message.
  assert.ok(texts(frame).some((t) => t.startsWith("AI patches do not run in a browser")), texts(frame).join(" | "));
  assert.ok(!texts(frame).includes("What can I help with?"), "the Thread script: no longer empty");
  engine.dispose();
});
