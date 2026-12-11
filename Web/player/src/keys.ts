// Key names as the Mac Viewer gives them to Keyboard patches (`ViewerView.keyName`), and
// what the hidden text field turns into the engine's typing.
//
// The Mac names a key by `charactersIgnoringModifiers`: space, return, escape and the four
// arrows by name, every other key by its character, lowercased. So Backspace is "\u{7f}",
// Tab "\t", and the keys AppKit gives private-use characters (Forward Delete, Home, F1…)
// are those characters (`NSDeleteFunctionKey` and the rest).

/** AppKit's characters for keys that type none (`NSF1FunctionKey`…, `NSDeleteFunctionKey`…). */
const FUNCTION_KEYS: ReadonlyMap<string, string> = new Map([
  ["Insert", "\u{f727}"],
  ["Delete", "\u{f728}"],
  ["Home", "\u{f729}"],
  ["End", "\u{f72b}"],
  ["PageUp", "\u{f72c}"],
  ["PageDown", "\u{f72d}"],
  ["PrintScreen", "\u{f72e}"],
  ["ScrollLock", "\u{f72f}"],
  ["Pause", "\u{f730}"],
  ["Clear", "\u{f739}"],
  ["Help", "\u{f746}"],
]);

/** The engine's name for a `KeyboardEvent.key`, or null for keys it has no name for
 * (modifiers alone, dead keys, keys a browser does not name). */
export function keyName(key: string): string | null {
  switch (key) {
    case " ":
    case "Spacebar":
      return "space";
    case "Enter":
      return "return";
    case "Escape":
    case "Esc":
      return "escape";
    case "ArrowUp":
    case "Up":
      return "up";
    case "ArrowDown":
    case "Down":
      return "down";
    case "ArrowLeft":
    case "Left":
      return "left";
    case "ArrowRight":
    case "Right":
      return "right";
    case "Backspace":
      return "\u{7f}";
    case "Tab":
      return "\t";
    case "Del":
      return "\u{f728}";
  }
  const named = FUNCTION_KEYS.get(key);
  if (named) return named;
  // F1…F35: NSF1FunctionKey is U+F704.
  const f = /^F(\d{1,2})$/.exec(key);
  if (f) {
    const n = Number(f[1]);
    return n >= 1 && n <= 35 ? String.fromCodePoint(0xf704 + n - 1) : null;
  }
  // A printable character is one grapheme; other named keys ("Shift", "Dead", "Unidentified")
  // are longer words, which the Mac sends no key for.
  if (Array.from(key).length === 1) return key.toLowerCase();
  return null;
}

/**
 * Whether the page's own use of a key the prototype was sent is stopped (`preventDefault`).
 * Backspace always: WebKit goes back a page for it. Tab never: it is sent to the prototype
 * and still moves focus on, so someone with only a keyboard is never held in the player and
 * reaches what is after it on the page (Open in Tango). Every other key only when the
 * prototype has a Keyboard patch to use it; otherwise Space and the arrows scroll, as on any
 * page. Keys with Command or Control are never sent (`keyHandler`).
 */
export function consumesKey(name: string, usesKeys: boolean): boolean {
  if (name === "\u{7f}") return true;
  if (name === "\t") return false;
  return usesKeys;
}

/** The most characters one paste types (`ViewerView.paste`). */
export const MOST_PASTED = 5000;

/** Pasted text as the Mac types it: one line (line breaks become spaces), printable
 * characters only (no controls, no DEL), at most `MOST_PASTED` of them. */
export function pastedText(text: string): string {
  const line = text.split(/\r\n|[\n\r\v\f\u0085\u2028\u2029]/u).join(" ");
  let out = "";
  let count = 0;
  for (const ch of line) {
    const code = ch.codePointAt(0)!;
    if (code < 0x20 || code === 0x7f) continue;
    out += ch;
    if (++count >= MOST_PASTED) break;
  }
  return out;
}

/** One character kept at the start of the hidden field, so Backspace always has something to
 * delete (a browser fires nothing for Backspace in an empty field). */
export const SENTINEL = "\u200b";

/** What turns the hidden field's old value into its new one, as the engine types (the
 * caret is always at the end): characters deleted from the end, then text typed. */
export interface TextEdit {
  deletes: number;
  text: string;
}

let graphemeSegmenter: Intl.Segmenter | null = null;
/** Characters as Swift counts them (`String.dropLast` drops one grapheme cluster). */
function graphemes(text: string): string[] {
  graphemeSegmenter ??= new Intl.Segmenter(undefined, { granularity: "grapheme" });
  return Array.from(graphemeSegmenter.segment(text), (s) => s.segment);
}

/**
 * The edit from the hidden field's value `before` to `after` (both normally starting with
 * `SENTINEL`, then what was typed since editing began): everything after their common start
 * is deleted and typed again. Autocorrect replacing a word, a composition committing and a
 * word deleted at once all come out right, whatever events the browser fired for them.
 * The sentinel deleted alone is one Backspace past what was typed here.
 */
export function textEdit(before: string, after: string): TextEdit {
  const strip = (s: string): string => (s.startsWith(SENTINEL) ? s.slice(SENTINEL.length) : s);
  const a = graphemes(strip(before));
  const b = graphemes(strip(after));
  let same = 0;
  while (same < a.length && same < b.length && a[same] === b[same]) same++;
  const edit = { deletes: a.length - same, text: b.slice(same).join("") };
  if (before.startsWith(SENTINEL) && !after.startsWith(SENTINEL) && edit.deletes === 0 && edit.text === "") edit.deletes = 1;
  return edit;
}
