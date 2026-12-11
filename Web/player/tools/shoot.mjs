// Screenshots the harness showing one frame of each recording at 2× and compares each with
// the Mac's picture of it (`frame-0000.png`). Needs a browser driver that is not one of
// this package's dependencies: run with PLAYWRIGHT=<folder holding node_modules/playwright-core>.
//   PLAYWRIGHT=/tmp/pw node tools/shoot.mjs --fixtures <recordings> --out <folder> [kit card …] [--frame 0]
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { spawn } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { compare } from "./compare.mjs";
import { readPNG, writePNG } from "./png.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const option = (name, fallback) => {
  const at = args.indexOf(name);
  if (at < 0) return fallback;
  const value = args[at + 1];
  args.splice(at, 2);
  return value;
};
const fixtures = resolve(option("--fixtures", join(here, "../fixtures")));
const out = resolve(option("--out", join(here, "../.shots")));
const frame = Number(option("--frame", "0"));
const port = Number(option("--port", "8799"));
const ids = args.length > 0 ? args : ["card", "flow", "header", "kit", "player"];
const require = createRequire(join(resolve(process.env.PLAYWRIGHT ?? "."), "package.json"));
const { chromium } = require("playwright-core");

await mkdir(out, { recursive: true });
const server = spawn(process.execPath, [join(here, "serve.mjs"), "--port", String(port), "--fixtures", fixtures], { stdio: ["ignore", "pipe", "inherit"] });
await new Promise((ready) => server.stdout.once("data", ready));
const browser = await chromium.launch({ args: ["--use-angle=metal", "--enable-gpu", "--ignore-gpu-blocklist"] });
const results = {};
try {
  for (const id of ids) {
    const manifest = JSON.parse(await readFile(join(fixtures, id, "manifest.json"), "utf8"));
    const page = await browser.newPage({ viewport: { width: manifest.width, height: manifest.height }, deviceScaleFactor: 2 });
    const messages = [];
    page.on("console", (m) => messages.push(`${m.type()}: ${m.text()}`));
    page.on("pageerror", (e) => messages.push(`pageerror: ${e.message}`));
    await page.goto(`http://127.0.0.1:${port}/index.html?fixture=fixtures/${id}/&frame=${frame}&device=0&margin=0&status=0`);
    await page.waitForFunction(() => window.__playerReady === true || window.__playerError, null, { timeout: 30000 });
    const error = await page.evaluate(() => window.__playerError ?? null);
    if (error) throw new Error(`${id}: ${error}`);
    await page.waitForTimeout(150);
    const shot = join(out, `${id}-web.png`);
    await page.screenshot({ path: shot });
    const name = manifest.stills?.[manifest.frames[frame]];
    if (name) {
      const result = compare(readPNG(await readFile(join(fixtures, id, name))), readPNG(await readFile(shot)));
      await writeFile(join(out, `${id}-diff.png`), writePNG(result.diff));
      results[id] = { mean: +result.mean.toFixed(3), offShare: +result.offShare.toFixed(4), sizeMatches: result.sizeMatches };
    } else {
      results[id] = { note: "no reference picture for this frame" };
    }
    if (messages.length) results[id].console = messages.slice(0, 8);
    await page.close();
  }
} finally {
  await browser.close();
  server.kill();
}
console.log(JSON.stringify(results, null, 2));
