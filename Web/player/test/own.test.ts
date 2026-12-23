import assert from "node:assert/strict";
import { test } from "node:test";
import { own, ownMap } from "../src/own.ts";
import { lucideProvider } from "../src/icons.ts";
import { objectValue, parseScene } from "../src/scene/model.ts";
import { hasKeyboardPatch } from "../src/wasm.ts";

const inherited = ["constructor", "__proto__", "toString", "hasOwnProperty", "valueOf"];

test("names a document chooses find only what the bundle holds, never Object.prototype's members", () => {
  const record = JSON.parse('{"logo.png": {"type": "image/png", "data": ""}, "__proto__": {"type": "x", "data": "AA=="}}') as Record<string, { type: string }>;
  for (const name of inherited.filter((n) => n !== "__proto__")) {
    assert.equal(own(record, name), undefined, name);
    assert.equal(ownMap(record).get(name), undefined, name);
  }
  // A JSON key "__proto__" is the bundle's own entry, and found as one.
  assert.equal(own(record, "__proto__")?.type, "x");
  assert.equal(ownMap(record).get("__proto__")?.type, "x");
  assert.equal(own(record, "logo.png")?.type, "image/png");
  assert.equal(own(null, "a"), undefined);
});

test("an icon or a scene value named for an inherited member is nothing, not a throw", () => {
  const icons = lucideProvider({ icons: { heart: ["c 12 12 10"] } });
  for (const name of inherited) assert.equal(icons(`lucide:${name}`, 400), null, name);
  assert.ok(icons("lucide:heart", 400));
  const scene = parseScene('{"objects":[{"id":"a","shape":"box","values":{"__proto__":{"type":"number","value":1}}}],"values":{}}')!;
  // The default colour, not one the document put on the prototype chain.
  assert.equal(objectValue(scene.objects[0]!, "constructor").type, "number");
});

test("a Keyboard patch is found anywhere in a document, and only a patch's kind counts", () => {
  assert.equal(hasKeyboardPatch('{"graph":{"nodes":[{"kind":"keyboard"}]}}'), true);
  assert.equal(hasKeyboardPatch('{"components":[{"graph":{"nodes":[{"id":"x","kind":"keyboard"}]}}]}'), true);
  assert.equal(hasKeyboardPatch('{"layers":[{"name":"keyboard"}],"graph":{"nodes":[{"kind":"tap"}]}}'), false);
  assert.equal(hasKeyboardPatch("not json keyboard"), false);
});
