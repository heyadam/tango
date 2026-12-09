// Bundles src/index.ts twice, with no dependencies:
//   dist/player.js   a script that defines the global `Tango` (`Tango.boot(...)`), minified:
//                    what a shared page inlines (Web/BUNDLE.md), in a classic or a module script
//   dist/player.mjs  the same as an ES module, for the harness and tools
// and copies the harness page beside them.
import { build } from "esbuild";
import { copyFile, mkdir } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
await mkdir(join(root, "dist"), { recursive: true });
const common = {
  entryPoints: [join(root, "src/index.ts")],
  bundle: true,
  target: "es2022",
  logLevel: "warning",
};
await Promise.all([
  build({ ...common, outfile: join(root, "dist/player.js"), format: "iife", globalName: "Tango", minify: true, legalComments: "none" }),
  build({ ...common, outfile: join(root, "dist/player.mjs"), format: "esm", sourcemap: true, minify: process.argv.includes("--minify") }),
]);
await copyFile(join(root, "harness/index.html"), join(root, "dist/index.html"));
console.log("built dist/player.js (global Tango), dist/player.mjs and dist/index.html");
