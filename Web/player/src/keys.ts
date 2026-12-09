// Key names as the Mac Viewer gives them to Keyboard patches (`ViewerView.keyName`).

/** The engine's name for a `KeyboardEvent.key`, or null for keys it has no name for. */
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
  }
  // A printable character is one grapheme; named keys ("Shift", "F1", "Tab") are longer
  // words, which the Mac has no characters for either.
  if (Array.from(key).length === 1) return key.toLowerCase();
  return null;
}
