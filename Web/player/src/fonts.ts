// Which of a document's font files the page registers, as `FontBook.register` decides it
// natively: a file is taken only when its asset name (`web.font.<Family>.<style>.ttf`,
// `GoogleFonts.assetName`) names a family of the Google Fonts catalog, and never one of the
// Apple families every device has (`FontBook.systemFamilies`). It is then registered under
// a private name (`ownFontFamily`), so it is set only in the prototype's own text.

/** A Google font the document carries: `web.font.<Family_Name>.<weight><i?>.ttf`. */
export const FONT_ASSET = /^web\.font\.(.+)\.(\d{3})(i?)\.ttf$/;

/** `FontBook.systemFamilies`: never taken from a document. */
export const SYSTEM_FAMILIES: ReadonlySet<string> = new Set(
  [
    "SF Pro", "SF Pro Rounded", "New York", "SF Mono",
    "Helvetica Neue", "Helvetica", "Avenir Next", "Avenir", "Futura", "Gill Sans", "Optima", "Verdana",
    "Trebuchet MS", "Arial", "Arial Rounded MT Bold", "DIN Alternate", "DIN Condensed",
    "Georgia", "Charter", "Baskerville", "Didot", "Bodoni 72", "Hoefler Text", "Palatino", "Times New Roman",
    "Cochin", "Rockwell", "American Typewriter", "Copperplate",
    "Menlo", "Courier New",
    "Marker Felt", "Noteworthy", "Chalkboard SE", "Bradley Hand", "Snell Roundhand", "Savoye LET", "Zapfino", "Papyrus",
  ].map((f) => f.toLowerCase()),
);

/** The catalog's families by the name their assets carry (`GoogleFonts.assetName`: every
 * character that is not a letter or a digit an underscore). */
export function catalogFamilies(catalogJSON: string | undefined): Map<string, string> {
  const families = new Map<string, string>();
  try {
    const catalog = JSON.parse(catalogJSON ?? "{}") as { families?: unknown };
    for (const entry of Array.isArray(catalog.families) ? catalog.families : []) {
      const family = Array.isArray(entry) ? entry[0] : null;
      if (typeof family !== "string" || family.trim() === "") continue;
      const assetName = Array.from(family, (c) => (/[\p{L}\p{N}]/u.test(c) ? c : "_")).join("");
      if (!families.has(assetName)) families.set(assetName, family);
    }
  } catch {
    // No catalog: no font of the document's is registered.
  }
  return families;
}

export interface FontAsset {
  family: string;
  weight: string;
  style: "normal" | "italic";
}

/** The family, weight and style a font asset is registered with, or null when the page
 * must not register it (not a font asset, a family the catalog does not list, Apple's). */
export function fontAsset(name: string, families: ReadonlyMap<string, string>): FontAsset | null {
  const match = FONT_ASSET.exec(name);
  if (!match) return null;
  const family = families.get(match[1]!);
  if (!family || SYSTEM_FAMILIES.has(family.toLowerCase())) return null;
  return { family, weight: match[2]!, style: match[3] ? "italic" : "normal" };
}
