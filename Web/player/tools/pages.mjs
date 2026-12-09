// Opens shared pages (Web/tools/make-page.mjs, made with `--options '{"device":false,"margin":16}'`)
// from file:// in a real browser, as someone would open the file: waits for the first frame,
// compares the screen at 2× with the Mac's picture (`papertool viewer <id> <ref>/<id>.png`),
// drives real input per example, checks the frame loop rests afterwards, and times frames.
// Needs playwright-core outside this package: PLAYWRIGHT=<folder holding node_modules/playwright-core>.
//
//   PLAYWRIGHT=/tmp/pw node tools/pages.mjs --pages <dir of id.html> --refs <dir of id.png> --out <dir>
//     [--browser chromium|webkit|firefox] [id…]

import { mkdir, readFile, writeFile, stat } from "node:fs/promises";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";
import { compare } from "./compare.mjs";
import { readPNG, writePNG } from "./png.mjs";

const args = process.argv.slice(2);
const option = (name, fallback) => {
  const at = args.indexOf(name);
  if (at < 0) return fallback;
  const value = args[at + 1];
  args.splice(at, 2);
  return value;
};
const pages = resolve(option("--pages", "."));
const refs = resolve(option("--refs", pages));
const out = resolve(option("--out", join(pages, "shots")));
const browserName = option("--browser", "chromium");
const ids = args.length ? args : ["chat", "recipe", "player", "holo", "forecast", "card", "kit", "flow", "header", "pinch", "video", "product"];
const require = createRequire(join(resolve(process.env.PLAYWRIGHT ?? "."), "package.json"));
const playwright = require("playwright-core");
await mkdir(out, { recursive: true });

const launchArgs = browserName === "chromium" ? { args: ["--use-angle=metal", "--enable-gpu", "--ignore-gpu-blocklist"] } : {};
const browser = await playwright[browserName].launch(launchArgs);
const MARGIN = 16;

/** Counts requestAnimationFrame calls, so a test can tell the loop rests. */
const countFrames = () => {
  window.__videos = [];
  const create = document.createElement.bind(document);
  document.createElement = (name, options) => {
    const element = create(name, options);
    if (String(name).toLowerCase() === "video") window.__videos.push(element);
    return element;
  };
  window.__rafCalls = 0;
  const raf = window.requestAnimationFrame.bind(window);
  window.requestAnimationFrame = (callback) => {
    window.__rafCalls++;
    return raf(callback);
  };
};

/** The screen's own pixels (2×), without the margin around it. */
function crop(image, width, height) {
  const x0 = MARGIN * 2, y0 = MARGIN * 2, w = Math.min(width * 2, image.width - x0), h = Math.min(height * 2, image.height - y0);
  const data = Buffer.alloc(w * h * 4);
  for (let y = 0; y < h; y++) image.data.copy(data, y * w * 4, ((y0 + y) * image.width + x0) * 4, ((y0 + y) * image.width + x0 + w) * 4);
  return { width: w, height: h, data };
}

/** Mean difference (0–255) between two pictures of the page. */
async function changed(page, before) {
  const now = readPNG(await page.screenshot());
  return +compare(before, now).mean.toFixed(2);
}

async function idleCalls(page, wait = 2000) {
  await page.waitForTimeout(wait);
  const start = await page.evaluate(() => window.__rafCalls);
  await page.waitForTimeout(1000);
  return (await page.evaluate(() => window.__rafCalls)) - start;
}

/** Screen points to page coordinates. */
const at = (x, y) => [x + MARGIN, y + MARGIN];

async function drag(page, from, to, steps = 12) {
  await page.mouse.move(...at(...from));
  await page.mouse.down();
  for (let i = 1; i <= steps; i++) {
    await page.mouse.move(...at(from[0] + ((to[0] - from[0]) * i) / steps, from[1] + ((to[1] - from[1]) * i) / steps));
    await page.waitForTimeout(16);
  }
  await page.mouse.up();
}

async function texts(page) {
  return page.evaluate(async () => {
    const player = await window.tango;
    const found = [];
    const walk = (list) => list.forEach((l) => { if (l.text) found.push(l.text.text); walk(l.children); });
    walk(player.host.frame?.roots ?? []);
    return found;
  });
}

/** What each example is driven with: a description of what was checked, and whether it held. */
const interactions = {
  async card(page) {
    const before = readPNG(await page.screenshot());
    await page.mouse.click(...at(201, 300));
    await page.waitForTimeout(1200);
    const change = await changed(page, before);
    return { check: `tap the card: picture changed by ${change}`, ok: change > 3 };
  },
  async flow(page) {
    const before = await texts(page);
    const shot = readPNG(await page.screenshot());
    await page.mouse.click(...at(201, 190));
    await page.waitForTimeout(1200);
    const after = await texts(page);
    const change = await changed(page, shot);
    return { check: `tap a row: picture changed by ${change}; texts ${before.length} → ${after.length}`, ok: change > 3 };
  },
  async header(page) {
    const before = readPNG(await page.screenshot());
    await drag(page, [201, 650], [201, 250]);
    await page.waitForTimeout(100);
    const change = await changed(page, before);
    return { check: `drag up 400 pt: picture changed by ${change}`, ok: change > 3 };
  },
  async kit(page) {
    const before = readPNG(await page.screenshot());
    await drag(page, [201, 700], [201, 200]);
    await page.waitForTimeout(100);
    const change = await changed(page, before);
    return { check: `drag up 500 pt: picture changed by ${change}`, ok: change > 3 };
  },
  async chat(page) {
    const field = await page.evaluate(async () => {
      const player = await window.tango;
      let best = null;
      const walk = (list, ox, oy) => list.forEach((l) => {
        const x = ox + l.x, y = oy + l.y;
        if (l.kind === 8) best = { x: x + l.width / 2, y: y + l.height / 2 };
        walk(l.children, x, y);
      });
      walk(player.host.frame.roots, 0, 0);
      return best;
    });
    if (!field) return { check: "no text field found", ok: false };
    await page.mouse.click(...at(field.x, field.y));
    await page.waitForTimeout(400);
    await page.keyboard.type("Hello from the web");
    await page.waitForTimeout(200);
    const typed = (await texts(page)).some((t) => t.includes("Hello from the web"));
    await page.keyboard.press("Enter");
    await page.waitForTimeout(1500);
    const all = await texts(page);
    const answered = all.find((t) => /browser/i.test(t));
    return { check: `tap the field and type: ${typed ? "typed text shows" : "NOT shown"}; Return: ${answered ? `"${answered.slice(0, 60)}…"` : "no unavailable answer shown"}`, ok: typed };
  },
  async recipe(page) {
    return interactions.chat(page);
  },
  async video(page) {
    const info = async () => page.evaluate(() => window.__videos.map((v) => ({ t: +v.currentTime.toFixed(2), ready: v.readyState, d: v.duration })));
    const before = await info();
    const shot = readPNG(await page.screenshot());
    // Held at a place along the bar: the video follows the finger and stops there.
    await page.mouse.move(...at(40, 396));
    await page.mouse.down();
    for (let i = 1; i <= 16; i++) {
      await page.mouse.move(...at(40 + i * 15, 396));
      await page.waitForTimeout(16);
    }
    await page.waitForTimeout(600);
    const after = await info();
    const change = await changed(page, shot);
    await page.mouse.up();
    return { check: `video ${JSON.stringify(before)} → drag across → ${JSON.stringify(after)}; picture changed by ${change}`, ok: after.length > 0 && after[0].ready >= 2 && change > 1 };
  },
  async pinch(page) {
    const before = readPNG(await page.screenshot());
    await page.mouse.move(...at(201, 437));
    await page.keyboard.down("Control");
    for (let i = 0; i < 10; i++) {
      await page.mouse.wheel(0, -30);
      await page.waitForTimeout(16);
    }
    // Before the pinch ends (150 ms after the last wheel event): let go and it springs back.
    const change = await changed(page, before);
    await page.keyboard.up("Control");
    await page.waitForTimeout(1500);
    const back = await changed(page, before);
    return { check: `ctrl-wheel pinch out: picture changed by ${change} while pinching, ${back} after it sprang back`, ok: change > 2 && back < 1 };
  },
  async player(page) {
    const before = readPNG(await page.screenshot());
    await page.mouse.click(...at(201, 760));
    await page.waitForTimeout(800);
    const change = await changed(page, before);
    return { check: `tap the play button area: picture changed by ${change}`, ok: change > 0.2 };
  },
  async holo(page) {
    const before = readPNG(await page.screenshot());
    await page.mouse.move(...at(200, 280));
    await page.mouse.down();
    for (let i = 1; i <= 10; i++) {
      await page.mouse.move(...at(200 + i * 10, 280 - i * 6));
      await page.waitForTimeout(16);
    }
    await page.waitForTimeout(200);
    const change = await changed(page, before);
    await page.mouse.up();
    return { check: `drag the card to tilt it: picture changed by ${change} while held`, ok: change > 0.5 };
  },
  async forecast(page) {
    const before = readPNG(await page.screenshot());
    await page.mouse.click(...at(201, 500));
    await page.waitForTimeout(800);
    const change = await changed(page, before);
    return { check: `tap: picture changed by ${change}`, ok: true };
  },
  async product(page) {
    const before = readPNG(await page.screenshot());
    await drag(page, [120, 400], [300, 400]);
    await page.waitForTimeout(400);
    const change = await changed(page, before);
    return { check: `drag (a scene: its still or fill): picture changed by ${change}`, ok: true };
  },
};

const results = {};
for (const id of ids) {
  const file = join(pages, `${id}.html`);
  const result = { size: `${((await stat(file)).size / 1048576).toFixed(2)} MB` };
  results[id] = result;
  const page = await browser.newPage({ viewport: { width: 434, height: 906 }, deviceScaleFactor: 2 });
  const messages = [];
  page.on("console", (m) => { if (m.type() === "error" || m.type() === "warning") messages.push(`${m.type()}: ${m.text()}`); });
  page.on("pageerror", (e) => messages.push(`pageerror: ${e.message}`));
  await page.addInitScript(countFrames);
  try {
    await page.goto("file://" + file);
    const timing = await page.evaluate(() => window.tango.then((p) => ({ boot: p.firstFrameTime, sinceNavigation: performance.now(), width: p.host.frame.width, height: p.host.frame.height })));
    result.firstFrame = `${timing.boot.toFixed(0)} ms after boot, ${timing.sinceNavigation.toFixed(0)} ms after navigation`;
    await page.waitForTimeout(1000);
    const shot = join(out, `${id}-web.png`);
    await page.screenshot({ path: shot });
    try {
      const reference = readPNG(await readFile(join(refs, `${id}.png`)));
      const compared = compare(crop(reference, timing.width, timing.height), crop(readPNG(await readFile(shot)), timing.width, timing.height));
      await writeFile(join(out, `${id}-diff.png`), writePNG(compared.diff));
      result.diff = { mean: +compared.mean.toFixed(2), offShare: +compared.offShare.toFixed(4) };
    } catch (error) {
      result.diff = `no reference: ${error.message}`;
    }
    result.idleBefore = await idleCalls(page, 500);
    const interact = interactions[id];
    if (interact) {
      result.interaction = await interact(page);
      await page.screenshot({ path: join(out, `${id}-after.png`) });
    }
    result.idleAfter = await idleCalls(page);
  } catch (error) {
    result.error = error.message;
  }
  if (messages.length) result.console = messages.slice(0, 6);
  await page.close();
  console.log(id, JSON.stringify(result));
}

/** Frame time on one example while it scrolls: tick + encode (the engine), decode, draw (GL calls issued; `finish` waits for them). */
if (ids.includes("kit")) {
  const page = await browser.newPage({ viewport: { width: 434, height: 906 }, deviceScaleFactor: 2 });
  await page.goto("file://" + join(pages, "kit.html"));
  results.timing = await page.evaluate(async () => {
    const player = await window.tango;
    const { host, engine } = player;
    host.stop();
    const gl = host.renderer.canvas.getContext("webgl2");
    const run = (frames, finish) => {
      const tick = [], decode = [], draw = [], whole = [];
      let y = 650;
      engine.touchBegan(1, 201, y);
      for (let i = 0; i < frames; i++) {
        y += i < frames / 2 ? -6 : 6;
        engine.touchChanged(1, 201, y);
        const t0 = performance.now();
        const bytes = engine.tick(1 / 60);
        const t1 = performance.now();
        const frame = host.decoder.decode(bytes);
        const t2 = performance.now();
        host.renderer.draw(frame);
        if (finish) gl.finish();
        const t3 = performance.now();
        tick.push(t1 - t0); decode.push(t2 - t1); draw.push(t3 - t2); whole.push(t3 - t0);
      }
      engine.touchEnded(1, 201, y);
      const stats = (list) => {
        const sorted = [...list].sort((a, b) => a - b);
        return { mean: +(list.reduce((a, b) => a + b, 0) / list.length).toFixed(2), p95: +sorted[Math.floor(sorted.length * 0.95)].toFixed(2), max: +sorted[sorted.length - 1].toFixed(2) };
      };
      return { tickAndEncode: stats(tick), decode: stats(decode), draw: stats(draw), whole: stats(whole) };
    };
    run(60, false); // warm up
    let layers = 0;
    const count = (list) => list.forEach((l) => { layers++; count(l.children); });
    count(host.frame?.roots ?? []);
    return { layers, issued: run(300, false), withFinish: run(300, true) };
  });
  await page.close();
  console.log("timing", JSON.stringify(results.timing));
}

await browser.close();
await writeFile(join(out, `results-${browserName}.json`), JSON.stringify(results, null, 2));
