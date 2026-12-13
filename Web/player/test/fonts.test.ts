import assert from "node:assert/strict";
import { test } from "node:test";
import { catalogFamilies, fontAsset } from "../src/fonts.ts";
import { cssFontFamily, ownFontFamily, useOwnFontFamily } from "../src/text.ts";

const catalog = JSON.stringify({ families: [["Roboto", "sans-serif"], ["Playfair Display", "serif"], ["Georgia", "serif"], ["constructor"]] });

test("only fonts of families the Google catalog lists are registered, never Apple's or the page's", () => {
  const families = catalogFamilies(catalog);
  assert.deepEqual(fontAsset("web.font.Roboto.700i.ttf", families), { family: "Roboto", weight: "700", style: "italic" });
  assert.deepEqual(fontAsset("web.font.Playfair_Display.400.ttf", families), { family: "Playfair Display", weight: "400", style: "normal" });
  // Not in the catalog: a family the page's own text is set in, or the system's.
  assert.equal(fontAsset("web.font.Helvetica_Neue.400.ttf", families), null);
  assert.equal(fontAsset("web.font.system-ui.400.ttf", families), null);
  assert.equal(fontAsset("web.font.Inter.400.ttf", families), null);
  // In the catalog, but one of the families every Apple device has.
  assert.equal(fontAsset("web.font.Georgia.400.ttf", families), null);
  // Names Object.prototype answers for are not families.
  assert.equal(fontAsset("web.font.toString.400.ttf", families), null);
  assert.equal(fontAsset("web.font.__proto__.400.ttf", families), null);
  assert.equal(fontAsset("logo.png", families), null);
  assert.equal(catalogFamilies("not json").size, 0);
});

test("a registered family is set under its private name; others as before", () => {
  assert.equal(ownFontFamily("Playfair Display"), "tango-Playfair Display");
  assert.match(cssFontFamily("Lobster"), /^"Lobster", /);
  useOwnFontFamily("Lobster");
  assert.match(cssFontFamily("Lobster"), /^"tango-Lobster", /);
  assert.match(cssFontFamily("lobster "), /^"tango-Lobster", /);
});
