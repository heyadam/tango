// Bundles src/index.ts into dist/player.js (one ES module, no dependencies) and copies the
// harness page beside it.
import { build } from "esbuild";
import { copyFile, mkdir } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
await mkdir(join(root, "dist"), { recursive: true });
await build({
  entryPoints: [join(root, "src/index.ts")],
  outfile: join(root, "dist/player.js"),
  bundle: true,
  format: "esm",
  target: "es2022",
  sourcemap: true,
  minify: process.argv.includes("--minify"),
  logLevel: "warning",
});
await copyFile(join(root, "harness/index.html"), join(root, "dist/index.html"));
console.log("built dist/player.js and dist/index.html");
