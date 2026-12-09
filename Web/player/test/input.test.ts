import assert from "node:assert/strict";
import { test } from "node:test";
import { MOST_PASTED, SENTINEL, consumesKey, pastedText, textEdit } from "../src/keys.ts";

test("Backspace is always kept from the page; other keys only when the prototype has a Keyboard patch", () => {
  assert.equal(consumesKey("\u{7f}", false), true);
  assert.equal(consumesKey("space", false), false);
  assert.equal(consumesKey("up", true), true);
  assert.equal(consumesKey("escape", true), true);
});

test("Tab is never kept from the page, so a keyboard can always leave the player", () => {
  assert.equal(consumesKey("\t", false), false);
  assert.equal(consumesKey("\t", true), false);
});

test("a paste is one line of printable text, at most 5,000 characters, as the Mac types it", () => {
  assert.equal(pastedText("a\r\nb\nc d"), "a b c d");
  assert.equal(pastedText("x\u0000y\u0007z\u007f\u001b!"), "xyz!");
  assert.equal(pastedText("\ttab"), "tab");
  assert.equal(Array.from(pastedText("😀".repeat(MOST_PASTED + 10))).length, MOST_PASTED);
});

const S = SENTINEL;

test("typing, Backspace and Backspace past what was typed here", () => {
  assert.deepEqual(textEdit(S, S + "h"), { deletes: 0, text: "h" });
  assert.deepEqual(textEdit(S + "hi", S + "h"), { deletes: 1, text: "" });
  // Backspace with nothing typed here deletes the sentinel: one Backspace in the field.
  assert.deepEqual(textEdit(S, ""), { deletes: 1, text: "" });
  // A word deleted with the sentinel is the word's characters, not one more.
  assert.deepEqual(textEdit(S + "hello", ""), { deletes: 5, text: "" });
  // Characters as Swift counts them: one emoji with a modifier, one flag.
  assert.deepEqual(textEdit(S + "a👍🏽🇫🇷", S + "a"), { deletes: 2, text: "" });
});

test("autocorrect replacing a word replaces that word, not adds to it", () => {
  // insertReplacementText over "teh" in "I teh" (what a phone's autocorrect does).
  assert.deepEqual(textEdit(S + "I teh", S + "I the"), { deletes: 2, text: "he" });
  assert.deepEqual(textEdit(S + "I teh ", S + "I the "), { deletes: 3, text: "he " });
});

test("a composition commits what it ended with", () => {
  // The field holds the composing text while composing; only the committed text counts.
  assert.deepEqual(textEdit(S + "a", S + "a日本"), { deletes: 0, text: "日本" });
  // A composition that rewrote its own start: にほ then 日本, diffed from before it began.
  assert.deepEqual(textEdit(S + "a", S + "aにほ"), { deletes: 0, text: "にほ" });
  assert.deepEqual(textEdit(S + "aにほ", S + "a日本"), { deletes: 2, text: "日本" });
});
