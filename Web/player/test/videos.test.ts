import assert from "node:assert/strict";
import { test } from "node:test";
import { KeptVideos, MOST_IDLE } from "../src/videos.ts";

interface Fake {
  name: string;
  paused: boolean;
}

test("two views of one video each get their own element, and the same one again", () => {
  let made = 0;
  const kept = new KeptVideos<Fake>((name) => (made++, { name, paused: false }), () => undefined);
  const a = kept.get("clip.mp4", "card#0");
  const b = kept.get("clip.mp4", "card#1");
  assert.notEqual(a, b);
  assert.equal(kept.get("clip.mp4", "card#0"), a);
  assert.equal(kept.get("clip.mp4", "card#1"), b);
  assert.equal(made, 2);
});

test("a video that cannot be played is tried once", () => {
  let tried = 0;
  const kept = new KeptVideos<Fake>(() => (tried++, null), () => undefined);
  assert.equal(kept.get("missing.mov", "a"), null);
  assert.equal(kept.get("missing.mov", "b"), null);
  assert.equal(tried, 1);
});

test("after a frame, elements it did not show are let go past a few, never one it showed", () => {
  const forgotten: Fake[] = [];
  const kept = new KeptVideos<Fake>((name) => ({ name, paused: true }), (v) => forgotten.push(v));
  // Paused, and on screen: kept however many others there are.
  const visible = Array.from({ length: 12 }, (_, i) => kept.get("clip.mp4", `visible#${i}`)!);
  const gone = Array.from({ length: MOST_IDLE + 2 }, (_, i) => kept.get("clip.mp4", `row#${i}`)!);
  kept.frameShowed(new Set([...visible, ...gone]));
  assert.deepEqual(forgotten, []);
  kept.frameShowed(new Set(visible));
  assert.deepEqual(forgotten, gone.slice(0, 2));
  assert.equal(kept.count, 12 + MOST_IDLE);
  assert.equal(kept.get("clip.mp4", "visible#0"), visible[0]);
  // A view that comes back soon finds its element; one let go gets a new one.
  assert.equal(kept.get("clip.mp4", `row#${MOST_IDLE + 1}`), gone[MOST_IDLE + 1]);
  assert.notEqual(kept.get("clip.mp4", "row#0"), gone[0]);
});
