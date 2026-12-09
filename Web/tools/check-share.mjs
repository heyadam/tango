// Opens shared pages (`papertool share <doc> <out.html>`) from file:// in headless Chrome and
// checks each one boots as a recipient's would: no errors in the console or the page, the
// poster replaced by the first frame, and a canvas that is not blank.
//
//   PLAYWRIGHT=<folder with node_modules/playwright-core> node Web/tools/check-share.mjs page.html… [--shots <folder>]
//
// Exits 1 when any page fails. With --shots, writes <name>.png of each page beside the report.
import { createRequire } from "node:module";
import { createServer } from "node:http";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { readPNG } from "../player/tools/png.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const shotsAt = args.indexOf("--shots");
const shots = shotsAt >= 0 ? resolve(args.splice(shotsAt, 2)[1]) : null;
if (args.length === 0) {
  console.error("usage: PLAYWRIGHT=<folder> node Web/tools/check-share.mjs page.html… [--shots <folder>]");
  process.exit(2);
}
const require = createRequire(join(resolve(process.env.PLAYWRIGHT ?? join(here, "..", "player")), "package.json"));
const { chromium } = require("playwright-core");
if (shots) mkdirSync(shots, { recursive: true });

// WebGL 2 without a GPU: SwiftShader, which headless Chrome only uses when told it may.
const browser = await chromium.launch({ args: ["--enable-unsafe-swiftshader", "--use-angle=swiftshader", "--ignore-gpu-blocklist"] });
let failed = 0;

/** Serves one file at http://127.0.0.1:<port>/<name>. */
async function serve(path) {
  const body = readFileSync(path);
  const server = createServer((request, response) => {
    response.writeHead(200, { "content-type": "text/html; charset=utf-8" });
    response.end(body);
  });
  await new Promise((ready) => server.listen(0, "127.0.0.1", ready));
  return { url: `http://127.0.0.1:${server.address().port}/${encodeURIComponent(basename(path))}`, close: () => server.close() };
}

try {
  for (const file of args) {
    const name = basename(file, ".html");
    const problems = [];
    const page = await browser.newPage({ viewport: { width: 1100, height: 1000 }, deviceScaleFactor: 1, acceptDownloads: true });
    page.on("console", (message) => {
      if (message.type() === "error") problems.push(`console: ${message.text()}`);
    });
    page.on("pageerror", (error) => problems.push(`page: ${error.message}`));
    page.on("requestfailed", (request) => {
      if (!request.url().startsWith("blob:") && !request.url().startsWith("data:")) problems.push(`request: ${request.url()}`);
    });
    const started = Date.now();
    await page.goto(pathToFileURL(resolve(file)).href);
    // Booted: the poster has gone (it is removed after the first frame), or the player failed.
    const outcome = await page
      .waitForFunction(
        () => {
          const box = document.getElementById("tango");
          if (!box) return "no #tango";
          const failure = box.querySelector('[role="status"]');
          if (failure && failure.textContent) return `failed: ${failure.textContent}`;
          return box.querySelector("canvas") && !box.querySelector("img") ? "drawn" : false;
        },
        null,
        { timeout: 60000, polling: 100 },
      )
      .then((handle) => handle.jsonValue())
      .catch(() => "timed out waiting for the first frame");
    const bootTime = Date.now() - started;
    if (outcome !== "drawn") problems.push(String(outcome));
    await page.waitForTimeout(500);

    // A picture of the player's box: more than one colour, and not mostly the page's own.
    const picture = readPNG(await page.locator("#tango").screenshot());
    const counts = new Map();
    for (let i = 0; i < picture.data.length; i += 4 * 7) {
      const key = (picture.data[i] >> 4) << 8 | (picture.data[i + 1] >> 4) << 4 | (picture.data[i + 2] >> 4);
      counts.set(key, (counts.get(key) ?? 0) + 1);
    }
    const samples = [...counts.values()].reduce((a, b) => a + b, 0);
    const commonest = Math.max(...counts.values()) / samples;
    if (counts.size < 8 || commonest > 0.97) problems.push(`the canvas looks blank (${counts.size} colours, the commonest ${(commonest * 100).toFixed(1)}%)`);
    if (shots) writeFileSync(join(shots, `${name}.png`), await page.screenshot({ fullPage: true }));

    // Open in Tango saves the .tangoz the bundle carries: a zip, under the title's name.
    if (await page.locator("#open-in-tango").count()) {
      const [download] = await Promise.all([page.waitForEvent("download", { timeout: 10000 }), page.click("#open-in-tango")]);
      const saved = readFileSync(await download.path());
      const zip = saved[0] === 0x50 && saved[1] === 0x4b;
      if (!zip || !download.suggestedFilename().endsWith(".tangoz")) problems.push(`Open in Tango saved ${download.suggestedFilename()} (${saved.length} bytes, zip: ${zip})`);
      else console.log(`ok   ${name}: Open in Tango saves ${download.suggestedFilename()} (${saved.length} bytes)`);
    }

    const notes = await page.evaluate(() => {
      const bundle = JSON.parse(document.getElementById("tango-bundle").textContent);
      return bundle.unsupported ?? [];
    });
    if (problems.length) {
      failed++;
      console.log(`FAIL ${name} (${bootTime} ms)`);
      for (const problem of problems) console.log(`     ${problem}`);
    } else {
      console.log(`ok   ${name}: first frame after ${bootTime} ms, ${counts.size} colours`);
    }
    for (const note of notes) console.log(`     note: ${note}`);
    await page.close();

    // Served over http to a computer, the page shows a QR code of its address.
    const served = await serve(resolve(file));
    const web = await browser.newPage({ viewport: { width: 1100, height: 1000 } });
    try {
      await web.goto(served.url);
      const code = await web.waitForFunction(() => {
        const figure = document.getElementById("qr");
        return figure && !figure.hidden && figure.querySelector("svg path") ? figure.querySelector("svg").outerHTML.length : false;
      }, null, { timeout: 30000 }).then((h) => h.jsonValue()).catch(() => 0);
      if (code) console.log(`ok   ${name}: over http it shows a QR code of its address`);
      else {
        failed++;
        console.log(`FAIL ${name}: over http no QR code appeared`);
      }
    } finally {
      await web.close();
      served.close();
    }
  }
} finally {
  await browser.close();
}
process.exit(failed ? 1 : 0);
