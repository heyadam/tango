import assert from "node:assert/strict";
import { test } from "node:test";
import { breakPieces, cssFont, cssFontFamily, layoutText, type TextMeasurerBackend, truncateEnd } from "../src/text.ts";

/** Every character 10 wide; ascent 8, descent 2. */
const fake: TextMeasurerBackend = {
  width: (text) => Array.from(text).length * 10,
  metrics: () => ({ ascent: 8, descent: 2.5 }),
};

test("text wraps at spaces, keeping each line within the width", () => {
  const layout = layoutText("the quick brown fox", "f", 100, fake);
  assert.deepEqual(layout.lines, ["the quick", "brown fox"]);
  assert.equal(layout.width, 90);
  assert.equal(layout.height, 21); // 2 × 10.5, rounded up
  assert.equal(layout.lineHeight, 10.5);
});

test("hard newlines always break; with no width nothing else does", () => {
  assert.deepEqual(layoutText("one two\nthree", "f", null, fake).lines, ["one two", "three"]);
  assert.deepEqual(layoutText("a\r\nb\n\nc", "f", null, fake).lines, ["a", "b", "", "c"]);
});

test("a word wider than the line is broken between its characters", () => {
  const layout = layoutText("abcdefghijkl xy", "f", 50, fake);
  assert.deepEqual(layout.lines, ["abcde", "fghij", "kl xy"]);
});

test("empty text measures as a space, as the native measurer does", () => {
  const layout = layoutText("", "f", null, fake);
  assert.equal(layout.width, 10);
  assert.equal(layout.height, 11);
});

test("sizes are rounded up and the width is the widest line", () => {
  const odd: TextMeasurerBackend = { width: (t) => t.length * 7.3, metrics: () => ({ ascent: 10.2, descent: 3.1 }) };
  const layout = layoutText("ab\nabcd", "f", null, odd);
  assert.equal(layout.width, Math.ceil(4 * 7.3));
  assert.equal(layout.height, Math.ceil(2 * 13.3));
});

test("scripts without spaces may break between words", () => {
  const pieces = breakPieces("日本語のテキスト");
  assert.ok(pieces.length > 1);
  assert.equal(pieces.join(""), "日本語のテキスト");
});

test("punctuation stays with its word", () => {
  assert.deepEqual(breakPieces("Hello, world."), ["Hello, ", "world."]);
});

test("a single line too long is cut with an ellipsis", () => {
  assert.equal(truncateEnd("abcdefgh", "f", 50, fake), "abcd…");
  assert.equal(truncateEnd("abc", "f", 50, fake), "abc");
  assert.equal(truncateEnd("abcdef", "f", 5, fake), "…");
});

test("document families map to CSS stacks", () => {
  assert.match(cssFontFamily(""), /^system-ui/);
  assert.match(cssFontFamily("SF Pro"), /^system-ui/);
  assert.match(cssFontFamily("SF Pro Rounded"), /^ui-rounded/);
  assert.match(cssFontFamily("New York"), /^ui-serif/);
  assert.match(cssFontFamily("SF Mono"), /^ui-monospace/);
  assert.match(cssFontFamily("Playfair Display"), /^"Playfair Display", system-ui/);
  assert.equal(cssFont({ family: "", size: 17, weight: 590, italic: true }).startsWith("italic 600 17px"), true);
});
