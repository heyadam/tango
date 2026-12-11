// The real engine (Web/dist/engine.wasm, from scripts/build-web.sh) in Node, through
// `WasmEngine`: skipped when it has not been built.
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { test } from "node:test";
import { FrameDecoder, type Layer } from "../src/frame.ts";
import { WasmEngine, type RequestOut } from "../src/wasm.ts";

const root = new URL("../../../", import.meta.url);
const enginePath = new URL("Web/dist/engine.wasm", root);
const built = existsSync(enginePath);
const skip = built ? false : "Web/dist/engine.wasm is not built (scripts/build-web.sh)";
const examples = new URL("Sources/PaperGallery/Examples/", root);
const catalogs: Record<string, string> = {};
for (const name of ["lucide", "material-symbols", "google-fonts"]) {
  catalogs[name] = readFileSync(new URL(`Sources/PaperEngine/Catalogs/${name}.json`, root), "utf8");
}
let compiled: Promise<WebAssembly.Module> | null = null;
const module = (): Promise<WebAssembly.Module> => (compiled ??= WebAssembly.compile(readFileSync(enginePath) as BufferSource));
const card = (): string => readFileSync(new URL("Card.tango/document.json", examples), "utf8");

function* layers(list: readonly Layer[]): Generator<Layer> {
  for (const layer of list) {
    yield layer;
    yield* layers(layer.children);
  }
}

function texts(frame: { roots: readonly Layer[] }): string[] {
  return [...layers(frame.roots)].flatMap((l) => (l.text ? [l.text.text] : []));
}

test("a gallery example runs: frames decode, text is measured by the page, a tap starts motion that settles", { skip }, async () => {
  let measured = 0;
  const engine = await WasmEngine.create(await module(), card(), {
    catalogs,
    measureText: (text, size) => {
      measured++;
      return { width: Math.ceil(text.length * size * 0.55), height: Math.ceil(size * 1.2) };
    },
  });
  const decoder = new FrameDecoder();
  const first = decoder.decode(engine.tick(1 / 60));
  assert.equal(first.width, 402);
  assert.equal(first.height, 874);
  assert.ok(first.layerCount > 10, `${first.layerCount} layers`);
  assert.ok(measured > 0, "the page measured the text");
  assert.ok(texts(first).includes("Autumn in Kyoto"));
  let frame = first;
  for (let i = 0; i < 600 && frame.wantsAnotherFrame; i++) frame = decoder.decode(engine.tick(1 / 60));
  assert.equal(frame.wantsAnotherFrame, false, "it rests");
  assert.equal(engine.wantsAnotherFrame, false);

  const before = [...layers(frame.roots)].map((l) => `${l.key}:${l.width.toFixed(1)}x${l.height.toFixed(1)}`).join();
  engine.touchBegan(1, 201, 300);
  engine.touchEnded(1, 201, 300);
  frame = decoder.decode(engine.tick(1 / 60));
  assert.equal(frame.wantsAnotherFrame, true, "the tap starts the card's spring");
  for (let i = 0; i < 600 && frame.wantsAnotherFrame; i++) frame = decoder.decode(engine.tick(1 / 60));
  const after = [...layers(frame.roots)].map((l) => `${l.key}:${l.width.toFixed(1)}x${l.height.toFixed(1)}`).join();
  assert.notEqual(after, before, "the card opened");
  assert.equal(frame.wantsAnotherFrame, false);
  engine.dispose();
});

test("a document that is not one is refused with the engine's words", { skip }, async () => {
  await assert.rejects(WasmEngine.create(await module(), "{ not json", { catalogs }), /could not be read/);
});

/** The card with a Network Request patch that sends on start, and a text view showing its Text. */
function withRequest(url: string, method = "GET", headers = ""): string {
  const document = JSON.parse(card());
  document.graph.nodes.push({
    id: "0E0A4F7C-1D7B-4C8E-9C1F-2B0D4C3E5A61",
    kind: "networkRequest",
    inputs: {
      url: { type: "text", value: url },
      method: { type: "text", value: method },
      body: { type: "text", value: "{\"a\":1}" },
      headers: { type: "text", value: headers },
    },
    position: { x: 0, y: 0 },
  });
  return JSON.stringify(document);
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 20));

test("a Network Request patch's request goes to fetch, filtered as the native host filters it, and its answer comes back", { skip }, async () => {
  const asked: Array<{ url: string; init: RequestInit }> = [];
  const fakeFetch = (async (url: string, init: RequestInit) => {
    asked.push({ url, init });
    return new Response("{\"ok\":true}", { status: 201, headers: { "content-type": "application/json", "x-thing": "1" } });
  }) as unknown as typeof fetch;
  const engine = await WasmEngine.create(await module(), withRequest("https://api.example.test/items", "POST", "Authorization: Bearer x\nCookie: no\nUser-Agent: no"), {
    catalogs,
    fetch: fakeFetch,
  });
  let woken = 0;
  engine.onWake = () => woken++;
  engine.tick(1 / 60);
  await settle();
  assert.equal(asked.length, 1);
  const { url, init } = asked[0]!;
  assert.equal(url, "https://api.example.test/items");
  assert.equal(init.method, "POST");
  assert.equal(init.credentials, "omit");
  assert.equal(init.cache, "no-store");
  assert.equal(init.body, "{\"a\":1}");
  const headers = init.headers as Headers;
  assert.equal(headers.get("authorization"), "Bearer x");
  assert.equal(headers.get("cookie"), null, "a connection's own header is dropped");
  assert.equal(headers.get("user-agent"), null);
  assert.equal(headers.get("content-type"), "application/json", "a body is JSON unless the request says");
  assert.ok(woken > 0, "the answer wakes the page");
  assert.equal(engine.wantsAnotherFrame, true, "and the prototype wants a frame for it");
  engine.dispose();
});

test("what the web cannot reach fails with words, and an answer too large is refused", { skip }, async () => {
  const fail = (async () => {
    throw new TypeError("Failed to fetch");
  }) as unknown as typeof fetch;
  const engine = await WasmEngine.create(await module(), withRequest("https://no-cors.example.test/"), { catalogs, fetch: fail });
  const answers: string[] = [];
  const complete = (engine as unknown as { complete: (id: string, answer: { error?: string }) => void }).complete.bind(engine);
  (engine as unknown as { complete: (id: string, answer: { error?: string }) => void }).complete = (id, answer) => {
    answers.push(answer.error ?? "");
    complete(id, answer);
  };
  engine.tick(1 / 60);
  await settle();
  assert.equal(answers.length, 1);
  assert.match(answers[0]!, /CORS/);

  // The rules for what is sent, alone: not a web address, a host a service does not allow,
  // and an answer over 10 MB.
  const perform = (engine as unknown as { perform: (r: RequestOut, s: AbortSignal) => Promise<{ error?: string; status: number }> }).perform.bind(engine);
  const base: RequestOut = { id: "X", url: "", method: "GET", headers: {}, body: "", timeout: 0 };
  assert.match((await perform({ ...base, url: "file:///etc/hosts" }, new AbortController().signal)).error ?? "", /not a web address/);
  assert.match((await perform({ ...base, url: "https://evil.example/", hosts: ["api.polyhaven.com"] }, new AbortController().signal)).error ?? "", /not a web address/);
  const big = new Uint8Array(10_000_001);
  (engine as unknown as { options: { fetch: typeof fetch } }).options.fetch = (async () => new Response(big)) as unknown as typeof fetch;
  assert.match((await perform({ ...base, url: "https://big.example/" }, new AbortController().signal)).error ?? "", /too large/);
  engine.dispose();
});

test("a listing the document carries answers without asking anyone", { skip }, async () => {
  const engine = await WasmEngine.create(await module(), card(), {
    catalogs,
    asset: (name) => (name === "web.polyhaven.list.hdris.json" ? new TextEncoder().encode("{}") : null),
    fetch: (async () => assert.fail("nothing is fetched")) as unknown as typeof fetch,
  });
  const perform = (engine as unknown as { perform: (r: RequestOut, s: AbortSignal) => Promise<{ status: number; body: Uint8Array }> }).perform.bind(engine);
  const answer = await perform({ id: "X", url: "https://api.polyhaven.com/assets?type=hdris", method: "GET", headers: {}, body: "", timeout: 0, listing: "web.polyhaven.list.hdris.json", hosts: ["api.polyhaven.com"] }, new AbortController().signal);
  assert.equal(answer.status, 200);
  assert.equal(new TextDecoder().decode(answer.body), "{}");
  engine.dispose();
});

test("input reaches the runtime: typing into a text field", { skip }, async () => {
  const engine = await WasmEngine.create(await module(), readFileSync(new URL("Recipe.tango/document.json", examples), "utf8"), { catalogs });
  const decoder = new FrameDecoder();
  let frame = decoder.decode(engine.tick(1 / 60));
  const field = [...layers(frame.roots)].find((l) => l.kind === 8);
  assert.ok(field, "the recipe has a text field");
  // Its centre, on the screen: the sum of its ancestors' origins (none of them moves it otherwise here).
  const path: Layer[] = [];
  const find = (list: readonly Layer[]): boolean => list.some((l) => (l === field ? (path.push(l), true) : find(l.children) && (path.push(l), true)));
  find(frame.roots);
  const x = path.reduce((s, l) => s + l.x, 0) + field.width / 2;
  const y = path.reduce((s, l) => s + l.y, 0) + field.height / 2;
  engine.touchBegan(0, x, y);
  engine.touchEnded(0, x, y);
  for (let i = 0; i < 30; i++) frame = decoder.decode(engine.tick(1 / 60));
  assert.equal(engine.isEditingText(), true, "the tap focused the field");
  engine.text("basil");
  frame = decoder.decode(engine.tick(1 / 60));
  assert.ok(texts(frame).some((t) => t.includes("basil")), "the typed text is in the frame");
  engine.deleteBackward();
  frame = decoder.decode(engine.tick(1 / 60));
  assert.ok(texts(frame).some((t) => t.endsWith("basi")));
  engine.dispose();
});
