import assert from "node:assert/strict";
import { test } from "node:test";
import { KeptPictures, MOST_KEPT, MOST_KEPT_BYTES } from "../src/pictures.ts";

test("fetched pictures are capped at 64, the one shown longest ago let go first", () => {
  const forgotten: string[] = [];
  const kept = new KeptPictures<string>(() => 100, (p) => forgotten.push(p));
  for (let i = 0; i < MOST_KEPT; i++) kept.keep(`fetched:${i}`, `p${i}`);
  // Shown again: no longer the oldest.
  assert.equal(kept.get("fetched:0"), "p0");
  kept.keep("fetched:new", "pnew");
  assert.equal(kept.count, MOST_KEPT);
  assert.deepEqual(forgotten, ["p1"]);
  assert.equal(kept.get("fetched:1"), undefined);
  assert.equal(kept.get("fetched:0"), "p0");
});

test("and at 192 MB decoded, but one picture alone is always kept", () => {
  const forgotten: string[] = [];
  const sizes = new Map([["a", 100 * 1024 * 1024], ["b", 100 * 1024 * 1024], ["huge", MOST_KEPT_BYTES * 2]]);
  const kept = new KeptPictures<string>((p) => sizes.get(p)!, (p) => forgotten.push(p));
  kept.keep("1", "a");
  kept.keep("2", "b");
  assert.deepEqual(forgotten, ["a"]);
  assert.equal(kept.keptBytes, 100 * 1024 * 1024);
  kept.keep("3", "huge");
  assert.deepEqual(forgotten, ["a", "b"]);
  assert.equal(kept.get("3"), "huge");
  // Replacing a name lets the old picture go.
  kept.keep("3", "a");
  assert.deepEqual(forgotten, ["a", "b", "huge"]);
  kept.clear();
  assert.equal(kept.count, 0);
  assert.equal(kept.keptBytes, 0);
});
