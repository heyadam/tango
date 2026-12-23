// Opens shared pages (`papertool share <doc> <out.html>`) from file:// in headless Chrome and
// checks each one boots as a recipient's would: no errors in the console or the page, the
// poster replaced by the first frame, and a canvas that is not blank. Then as a phone does
// (390 by 844 points, touch, three pixels a point): a drag that starts outside the iPhone's
// screen scrolls the page, Open in Tango can be scrolled to and tapped, and a drag on the
// screen does not scroll the page. And as a short desktop window (1100 by 600) in light and
// dark, for the pictures.
//
//   node Web/tools/check-share.mjs page.html… [--shots <folder>] [--channel chrome]
//
// playwright-core comes from Web/player's packages (`npm --prefix Web/player ci`), or from
// PLAYWRIGHT=<folder with node_modules/playwright-core>. Its own Chromium is used when it has
// been downloaded (`npx playwright-core install chromium`), else `--channel chrome` (or
// TANGO_CHROME_CHANNEL=chrome) uses the Google Chrome installed on the machine, as CI does.
//
// Exits 1 when any page fails. With --shots, writes <name>.png (desktop), <name>-phone.png,
// <name>-phone-scrolled.png, <name>-short-light.png and <name>-short-dark.png.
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
const channelAt = args.indexOf("--channel");
const channel = channelAt >= 0 ? args.splice(channelAt, 2)[1] : process.env.TANGO_CHROME_CHANNEL || undefined;
if (args.length === 0) {
  console.error("usage: node Web/tools/check-share.mjs page.html… [--shots <folder>] [--channel chrome]");
  process.exit(2);
}
const require = createRequire(join(resolve(process.env.PLAYWRIGHT ?? join(here, "..", "player")), "package.json"));
const { chromium } = require("playwright-core");
if (shots) mkdirSync(shots, { recursive: true });

// WebGL 2 without a GPU: SwiftShader, which headless Chrome only uses when told it may.
const browser = await chromium.launch({ channel, args: ["--enable-unsafe-swiftshader", "--use-angle=swiftshader", "--ignore-gpu-blocklist"] });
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

/** Waits until the player has drawn (the poster gone) or failed; returns "drawn" or why not. */
async function waitForFirstFrame(page) {
  return page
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
}

/** A finger dragged from (x, y) by (dx, dy), in steps, as the browser's own touch input. */
async function drag(cdp, x, y, dx, dy, steps = 12) {
  const point = (i) => [{ x: x + (dx * i) / steps, y: y + (dy * i) / steps, id: 1, radiusX: 4, radiusY: 4, force: 1 }];
  await cdp.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: point(0) });
  for (let i = 1; i <= steps; i++) {
    await cdp.send("Input.dispatchTouchEvent", { type: "touchMove", touchPoints: point(i) });
    await new Promise((done) => setTimeout(done, 16));
  }
  await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
  await new Promise((done) => setTimeout(done, 400));
}

/** The page on a phone: what a finger can and cannot scroll, and Open in Tango reached. */
async function checkPhone(file, name) {
  const problems = [];
  const context = await browser.newContext({
    viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, isMobile: true, hasTouch: true, acceptDownloads: true,
    userAgent: "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0 Mobile Safari/537.36",
  });
  const page = await context.newPage();
  page.on("pageerror", (error) => problems.push(`page: ${error.message}`));
  try {
    await page.goto(pathToFileURL(resolve(file)).href);
    const outcome = await waitForFirstFrame(page);
    if (outcome !== "drawn") return [String(outcome)];
    await page.waitForTimeout(300);
    const cdp = await context.newCDPSession(page);
    const layout = await page.evaluate(() => {
      const box = document.getElementById("tango").getBoundingClientRect();
      const title = document.getElementById("tango-title").getBoundingClientRect();
      const note = document.querySelector("#tango ~ :not([hidden]):not(noscript)")?.getBoundingClientRect();
      return { box: { x: box.x, y: box.y, width: box.width, height: box.height }, titleBottom: title.bottom, next: note ? note.top : null, height: innerHeight };
    });
    if (layout.titleBottom > layout.box.y + 1) problems.push("the title is not above the player");
    if (layout.next === null || layout.next >= layout.height) problems.push(`nothing below the player is in view (it ends at ${Math.round(layout.box.y + layout.box.height)} of ${layout.height})`);
    if (shots) writeFileSync(join(shots, `${name}-phone.png`), await page.screenshot());
    const scrollY = () => page.evaluate(() => scrollY);
    // A drag can fling: wait until the page has stopped before reading or resetting it.
    const settle = async () => {
      let last = await scrollY();
      for (let i = 0; i < 40; i++) {
        await page.waitForTimeout(150);
        const now = await scrollY();
        if (now === last) return now;
        last = now;
      }
      return last;
    };
    const top = async () => {
      await settle();
      await page.evaluate(() => scrollTo(0, 0));
      return settle();
    };
    /** How far the page scrolled for a drag from (x, y) up by `distance`. */
    const scrolledBy = async (x, y, distance) => {
      const before = await top();
      await drag(cdp, x, y, 0, -distance);
      return (await settle()) - before;
    };

    // A drag on the screen of the drawn iPhone is the prototype's: the page stays put.
    const middle = { x: layout.box.x + layout.box.width / 2, y: layout.box.y + layout.box.height * 0.55 };
    await top();
    const beforeDrag = await page.locator("#tango").screenshot();
    const onScreen = await scrolledBy(middle.x, middle.y, 260);
    if (onScreen !== 0) problems.push(`a drag on the iPhone's screen scrolled the page (by ${onScreen})`);
    // Whether the prototype answered is its own business (not every screen moves under a
    // drag), so this is reported, not checked.
    const afterDrag = await page.locator("#tango").screenshot();
    console.log(`     ${name}: after a drag on its screen the prototype ${Buffer.compare(beforeDrag, afterDrag) === 0 ? "looks the same" : "looks different (it took the drag)"}`);

    // A drag beside the iPhone (the page's margin) scrolls the page.
    const margin = Math.max(4, layout.box.x / 2);
    const beside = await scrolledBy(margin, layout.height * 0.7, 300);
    if (beside <= 0) problems.push(`a drag beside the iPhone (x ${Math.round(margin)}) did not scroll the page`);

    // A drag inside the player's box but off the screen (below the drawn iPhone): the page's.
    const below = { x: layout.box.x + layout.box.width / 2, y: layout.box.y + layout.box.height - 6 };
    const offScreen = await scrolledBy(below.x, below.y, 250);
    if (offScreen <= 0) problems.push(`a drag on the player's box below the iPhone's screen (y ${Math.round(below.y)}) did not scroll the page`);
    await top();

    // Open in Tango, reached by dragging beside the iPhone, then tapped.
    const button = page.locator("#open-in-tango");
    if (await button.count()) {
      for (let i = 0; i < 8; i++) {
        const top = await button.evaluate((element) => element.getBoundingClientRect().bottom);
        if (top < 844 - 20) break;
        await drag(cdp, margin, 700, 0, -400);
      }
      const rect = await button.evaluate((element) => { const r = element.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2, bottom: r.bottom }; });
      if (rect.bottom > 844) problems.push("Open in Tango could not be scrolled into view");
      else {
        if (shots) writeFileSync(join(shots, `${name}-phone-scrolled.png`), await page.screenshot());
        const [download] = await Promise.all([page.waitForEvent("download", { timeout: 10000 }).catch(() => null), page.touchscreen.tap(rect.x, rect.y)]);
        if (!download) problems.push("tapping Open in Tango saved nothing");
        else console.log(`ok   ${name}: on a phone, scrolled to Open in Tango and tapped it (${download.suggestedFilename()})`);
      }
    }
    if (!problems.length) console.log(`ok   ${name}: on a phone the page scrolls beside the iPhone and not on its screen`);
  } finally {
    await context.close();
  }
  return problems;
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
    const outcome = await waitForFirstFrame(page);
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

    // With only a keyboard: from the prototype's screen, Tab leaves it and reaches what is
    // after it on the page, even when a Keyboard patch is sent every key.
    const hasKeyboardPatch = await page.evaluate(() => {
      const bundle = JSON.parse(document.getElementById("tango-bundle").textContent);
      return JSON.parse(bundle.document).graph.nodes.some((node) => node.kind === "keyboard");
    });
    const screenFocused = await page.evaluate(() => {
      const screen = document.querySelector("[data-tango-screen]");
      screen?.focus();
      return document.activeElement === screen && screen !== null;
    });
    if (!screenFocused) {
      problems.push("the prototype's screen cannot be focused");
    } else {
      const wanted = (await page.locator("#open-in-tango").count()) ? "open-in-tango" : null;
      let reached = false;
      for (let presses = 0; presses < 12 && !reached; presses++) {
        await page.keyboard.press("Tab");
        reached = await page.evaluate((id) => {
          const active = document.activeElement;
          if (active?.hasAttribute("data-tango-screen")) return false;
          return id === null ? true : active?.id === id;
        }, wanted);
      }
      const withPatch = hasKeyboardPatch ? " (it has a Keyboard patch)" : "";
      if (!reached) problems.push(`Tab does not leave the prototype${wanted ? " for Open in Tango" : ""}${withPatch}`);
      else console.log(`ok   ${name}: Tab leaves the prototype${wanted ? " and reaches Open in Tango" : ""}${withPatch}`);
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

    // As a phone opens it.
    const phoneProblems = await checkPhone(file, name);
    if (phoneProblems.length) {
      failed++;
      console.log(`FAIL ${name} on a phone`);
      for (const problem of phoneProblems) console.log(`     ${problem}`);
    }
    // A short desktop window, light and dark: pictures to look at, and the player in view.
    for (const scheme of ["light", "dark"]) {
      const short = await browser.newPage({ viewport: { width: 1100, height: 600 }, deviceScaleFactor: 1, colorScheme: scheme });
      await short.goto(pathToFileURL(resolve(file)).href);
      await waitForFirstFrame(short);
      await short.waitForTimeout(300);
      const fits = await short.evaluate(() => {
        const box = document.getElementById("tango").getBoundingClientRect();
        const next = document.querySelector("#tango ~ :not([hidden]):not(noscript)")?.getBoundingClientRect();
        return { bottom: box.bottom, next: next ? next.top : null, height: innerHeight };
      });
      if (fits.bottom > fits.height || (fits.next !== null && fits.next >= fits.height)) {
        failed++;
        console.log(`FAIL ${name}: in a 600-high window the player ends at ${Math.round(fits.bottom)} and what follows starts at ${Math.round(fits.next)}`);
      }
      if (shots) writeFileSync(join(shots, `${name}-short-${scheme}.png`), await short.screenshot());
      await short.close();
    }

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
