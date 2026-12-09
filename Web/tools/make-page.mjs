// Assembles one self-contained page (Web/BUNDLE.md) from a bundle, the engine and the
// player, to try the web player before the app exports one:
//
//   node Web/tools/make-page.mjs <bundle.json> [engine.wasm] <out.html> [--options '<boot options as JSON>']
//
// `--options` is passed to `Tango.boot` (`{"device":false,"margin":16}` matches the Mac's
// `papertool viewer` pictures, for comparing).
//
// The bundle comes from `swift run --package-path Web --scratch-path Web/.build-mac
// BundleFixture <doc|gallery id> <bundle.json>`; the engine from `scripts/build-web.sh`
// (Web/dist/engine.wasm when not given); the player from `npm run build` in Web/player.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { gzipSync, constants } from "node:zlib";

const web = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const optionsAt = args.indexOf("--options");
const bootOptions = optionsAt >= 0 ? JSON.stringify(JSON.parse(args.splice(optionsAt, 2)[1])) : null;
if (args.length < 2 || args.length > 3) {
  console.error("usage: node Web/tools/make-page.mjs <bundle.json> [engine.wasm] <out.html>");
  process.exit(2);
}
const [bundlePath, enginePath, outPath] = args.length === 3 ? args : [args[0], join(web, "dist/engine.wasm"), args[1]];

const bundleText = readFileSync(bundlePath, "utf8");
const bundle = JSON.parse(bundleText);
const engine = gzipSync(readFileSync(enginePath), { level: constants.Z_BEST_COMPRESSION });
const player = readFileSync(join(web, "player/dist/player.js"), "utf8");

/** Text inside a <script> element must not close it: every "</" is written "<\/", which
 * JSON and JavaScript strings read back as "</". */
const inScript = (text) => text.replace(/<\/(script)/gi, "<\\/$1").replace(/<!--/g, "<\\!--");
const escapeHTML = (text) => text.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

const page = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${escapeHTML(bundle.title ?? "Prototype")}</title>
<style>
  html, body { margin: 0; height: 100%; background: #f2f2f7; overscroll-behavior: none; }
  @media (prefers-color-scheme: dark) { html, body { background: #1c1c1e; color: #fff; } }
  #tango { position: fixed; inset: 0; }
</style>
</head>
<body>
<div id="tango"></div>
<script type="application/json" id="tango-bundle">${bundleText.replace(/<\//g, "<\\/")}</script>
<script type="application/octet-stream" id="tango-engine">${engine.toString("base64")}</script>
<script type="module">${inScript(player)}
window.tango = Tango.boot(document.getElementById("tango")${bootOptions ? ", " + bootOptions : ""});</script>
</body>
</html>
`;
writeFileSync(outPath, page);
const mb = (n) => (n / 1048576).toFixed(2) + " MB";
console.log(`${outPath}: ${mb(page.length)} (engine ${mb(engine.length)} gzipped, bundle ${mb(bundleText.length)}, player ${mb(player.length)})`);
