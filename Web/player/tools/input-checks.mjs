// Checks the page around a running prototype in real browsers, on shared pages
// (`swift run papertool share <id> <dir>/<id>.html`): what a unit test cannot reach.
//
//   node Web/player/tools/input-checks.mjs <dir> [chromium|webkit…]   (PLAYWRIGHT=<folder> for another playwright-core)
//
// <dir> holds chat.html, kit.html, flow.html and video.html. Checks, per browser:
//   - phone (390 × 844, touch): a swipe that starts beside the screen scrolls the page; one on
//     the screen drives the prototype and the page stays (Chromium: real touches through CDP;
//     WebKit: what each point hits and its touch-action, since it takes no synthetic swipes)
//   - Backspace with the prototype focused and nothing edited: sent as "\u007f", and the page
//     does not go back; Tab moves focus on when the prototype has no Keyboard patch
//   - typing goes to the hidden field only when editing begins: focus given to another field
//     on the page stays there; autocorrect replacing a word replaces it
//   - an engine that traps stops the player for good, with the poster and a message
//   - idle: no frames and no ticks on chat, flow and kit; a lost context comes back and draws
//   - a second change of the device pixel ratio is noticed (Chromium)
//   - a video with sound the autoplay policy holds plays muted, and gets its sound at a tap (Chromium)
// Exits 1 when any check fails.

import { createRequire } from "node:module";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const [dirArg, ...browsers] = process.argv.slice(2);
if (!dirArg) {
  console.error("usage: PLAYWRIGHT=<folder> node Web/player/tools/input-checks.mjs <pages dir> [chromium|webkit…]");
  process.exit(2);
}
// playwright-core: this package's own (a development dependency), or the one under PLAYWRIGHT.
const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(join(resolve(process.env.PLAYWRIGHT ?? join(here, "..")), "package.json"));
const pw = require("playwright-core");

// The pages, with the player handed to the test (`window.__player`).
const work = mkdtempSync(join(tmpdir(), "tango-input-"));
const pageURL = {};
for (const id of ["chat", "kit", "flow", "video"]) {
  const html = readFileSync(join(resolve(dirArg), `${id}.html`), "utf8");
  const patched = html.replace(
    /Tango\.boot\(document\.getElementById\("tango"\)\)\.then\(function \(\) \{/,
    'Tango.boot(document.getElementById("tango")).then(function (p) { window.__player = p; ',
  );
  if (patched === html) throw new Error(`${id}.html: the boot call was not found`);
  writeFileSync(join(work, `${id}.html`), patched);
  pageURL[id] = pathToFileURL(join(work, `${id}.html`)).href;
}

const failures = [];
const check = (ok, what) => {
  console.log(`${ok ? "ok  " : "FAIL"} ${what}`);
  if (!ok) failures.push(what);
};

/** Opens a page and waits for the player; counts ticks, draws and engine calls. */
async function open(browser, id, context = {}) {
  const ctx = await browser.newContext(context);
  const page = await ctx.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await page.goto(pageURL[id]);
  await page.waitForFunction(() => window.__player || document.querySelector('#tango [role="status"]'), null, { timeout: 120000 });
  await page.evaluate(() => {
    // Room to scroll on a phone, whatever the page's own height.
    const tall = document.createElement("div");
    tall.style.height = "3000px";
    document.body.append(tall);
    const p = window.__player;
    window.__calls = [];
    window.__ticks = 0;
    window.__draws = 0;
    const e = p.engine;
    for (const name of ["touchBegan", "touchEnded", "keyDown", "keyUp", "text", "deleteBackward", "submit"]) {
      const real = e[name].bind(e);
      e[name] = (...args) => {
        window.__calls.push([name, ...args]);
        return real(...args);
      };
    }
    const tick = e.tick.bind(e);
    e.tick = (dt) => {
      window.__ticks++;
      return tick(dt);
    };
    const r = p.host.renderer;
    const draw = r.draw.bind(r);
    r.draw = (...args) => {
      window.__draws++;
      return draw(...args);
    };
  });
  await page.waitForTimeout(1000);
  const box = await page.evaluate(() => {
    const p = window.__player;
    const fit = p.host.renderer.viewport;
    const c = document.querySelector("#tango canvas").getBoundingClientRect();
    return { x: c.left + fit.x, y: c.top + fit.y, s: fit.scale, w: p.host.frame.width, h: p.host.frame.height, left: c.left, right: c.right };
  });
  const at = (px, py) => ({ x: box.x + px * box.s, y: box.y + py * box.s });
  return { ctx, page, errors, box, at, calls: () => page.evaluate(() => window.__calls.splice(0)) };
}

async function phone(browser, name) {
  const { ctx, page, box, at, calls } = await open(browser, "flow", { viewport: { width: 390, height: 844 }, deviceScaleFactor: 3, hasTouch: true, isMobile: true });
  // A point beside the screen (the margin or the bezel), and one on it.
  // Halfway across the margin left of the bezel: browsers move a touch a few pixels to the
  // element it was probably meant for, so one right at the screen's edge is the screen's.
  const bezelLeft = box.x - 12 * box.s;
  const beside = { x: Math.max((box.left + bezelLeft) / 2, 2), y: Math.min(box.y + 300 * box.s, 700) };
  const on = at(box.w / 2, 300);
  const hits = await page.evaluate(([a, b]) => {
    const what = (p) => {
      const el = document.elementFromPoint(p.x, p.y);
      return { screen: el?.hasAttribute("data-tango-screen") ?? false, touchAction: el ? getComputedStyle(el).touchAction : "" };
    };
    return { beside: what(a), on: what(b) };
  }, [beside, on]);
  check(!hits.beside.screen && hits.beside.touchAction !== "none", `${name} phone: beside the screen is the page's (touch-action ${hits.beside.touchAction})`);
  check(hits.on.screen && hits.on.touchAction === "none", `${name} phone: the screen takes touches (touch-action ${hits.on.touchAction})`);
  if (name === "chromium") {
    const cdp = await ctx.newCDPSession(page);
    const swipe = async (from, dy) => {
      await cdp.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x: from.x, y: from.y }] });
      for (let i = 1; i <= 12; i++) {
        await cdp.send("Input.dispatchTouchEvent", { type: "touchMove", touchPoints: [{ x: from.x, y: from.y + (dy * i) / 12 }] });
        await page.waitForTimeout(16);
      }
      await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
      await page.waitForTimeout(400);
    };
    await calls();
    const before = await page.evaluate(() => window.scrollY);
    await swipe(beside, -200);
    const afterBeside = await page.evaluate(() => window.scrollY);
    const besideCalls = (await calls()).filter((c) => c[0] === "touchBegan").length;
    check(afterBeside > before && besideCalls === 0, `chromium phone: a swipe beside the screen scrolls the page (${before} → ${afterBeside}) and reaches no touch (${besideCalls})`);
    const onNow = await page.evaluate(() => {
      const p = window.__player;
      const fit = p.host.renderer.viewport;
      const c = document.querySelector("#tango canvas").getBoundingClientRect();
      return { x: c.left + fit.x + (p.host.frame.width / 2) * fit.scale, y: c.top + fit.y + 300 * fit.scale };
    });
    await swipe(onNow, -150);
    const afterOn = await page.evaluate(() => window.scrollY);
    const onCalls = (await calls()).filter((c) => c[0] === "touchBegan" || c[0] === "touchEnded").length;
    check(afterOn === afterBeside && onCalls === 2, `chromium phone: a swipe on the screen drives the prototype (${onCalls} calls) and the page stays (${afterBeside} → ${afterOn})`);
  }
  await ctx.close();
}

async function keys(browser, name) {
  const { ctx, page, at, calls } = await open(browser, "chat", { viewport: { width: 1280, height: 900 } });
  // A page to go back to, as a recipient who followed a link has.
  await page.evaluate(() => history.pushState({}, "", location.href + "#here"));
  let navigated = 0;
  page.on("framenavigated", (f) => {
    if (f === page.mainFrame()) navigated++;
  });
  await page.mouse.click(at(200, 400).x, at(200, 400).y);
  await page.waitForTimeout(200);
  await calls();
  await page.keyboard.press("Backspace");
  await page.keyboard.press("Delete");
  await page.waitForTimeout(400);
  const sent = (await calls()).filter((c) => c[0] === "keyDown").map((c) => c[1]);
  const still = await page.evaluate(() => location.hash);
  const codes = sent.map((k) => [...k].map((c) => c.codePointAt(0).toString(16)).join("+"));
  check(still === "#here" && navigated === 0 && codes.join() === "7f,f728", `${name}: Backspace and Delete go to the prototype as the Mac names them (${codes.join(", ")}), the page stays (${still})`);
  // chat has no Keyboard patch: Tab is the page's, and moves focus off the prototype.
  await page.keyboard.press("Tab");
  const focused = await page.evaluate(() => document.activeElement?.hasAttribute("data-tango-screen") ?? false);
  check(!focused, `${name}: Tab moves focus on when the prototype has no Keyboard patch`);
  // Keys held when focus goes are let go of.
  await page.mouse.click(at(200, 400).x, at(200, 400).y);
  await calls();
  await page.keyboard.down("x");
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.up("x");
  const held = await calls();
  check(JSON.stringify(held.filter((c) => c[0].startsWith("key"))) === JSON.stringify([["keyDown", "x"], ["keyUp", "x"]]), `${name}: a key held when focus leaves is let go of (${JSON.stringify(held)})`);
  await ctx.close();
}

async function focus(browser, name) {
  const { ctx, page, at, calls } = await open(browser, "chat", { viewport: { width: 1280, height: 900 } });
  await page.evaluate(() => {
    const input = document.createElement("input");
    input.id = "other";
    input.style.cssText = "position:fixed;left:4px;top:4px;z-index:9";
    document.body.append(input);
  });
  await page.mouse.click(at(168, 800).x, at(168, 800).y);
  await page.waitForTimeout(300);
  const editing = await page.evaluate(() => ({ editing: window.__player.engine.isEditingText(), tag: document.activeElement?.tagName, id: document.activeElement?.id }));
  check(editing.editing && editing.tag === "INPUT" && editing.id === "", `${name}: a tap on the field gives the hidden field focus (${JSON.stringify(editing)})`);
  await page.keyboard.type("hi");
  await page.click("#other");
  await page.keyboard.type("abc");
  await page.waitForTimeout(1500); // a few caret blinks
  await page.keyboard.type("def");
  const other = await page.evaluate(() => ({ value: document.getElementById("other").value, active: document.activeElement?.id }));
  check(other.value === "abcdef" && other.active === "other", `${name}: another field on the page keeps focus through caret blinks (${JSON.stringify(other)})`);
  // Back in the prototype: a tap on its field takes typing again.
  await page.mouse.click(at(168, 800).x, at(168, 800).y);
  await page.waitForTimeout(300);
  await calls();
  await page.keyboard.type("x");
  // Autocorrect replacing "teh" with "the", as a phone does to the field's own words.
  await page.evaluate(() => {
    const input = document.activeElement;
    input.value += " teh";
    input.dispatchEvent(new InputEvent("input", { inputType: "insertText", data: " teh" }));
    input.value = input.value.slice(0, -3) + "the";
    input.dispatchEvent(new InputEvent("input", { inputType: "insertReplacementText", data: "the" }));
  });
  const typed = (await calls()).filter((c) => c[0] === "text" || c[0] === "deleteBackward").map((c) => (c[0] === "text" ? c[1] : "⌫")).join("");
  check(typed === "x teh⌫⌫he", `${name}: typing and an autocorrect replacement reach the field as they should (${typed})`);
  // A keyboard that composes a word already typed again (as Android's do): "the" becomes
  // "then" inside a composition; only what changed is sent, once it ends.
  await page.evaluate(() => {
    const input = document.activeElement;
    input.dispatchEvent(new CompositionEvent("compositionstart", { data: "" }));
    input.value = input.value.slice(0, -3) + "th";
    input.dispatchEvent(new InputEvent("input", { inputType: "insertCompositionText", data: "th", isComposing: true }));
    input.value = input.value.slice(0, -2) + "then";
    input.dispatchEvent(new InputEvent("input", { inputType: "insertCompositionText", data: "then", isComposing: true }));
    input.dispatchEvent(new CompositionEvent("compositionend", { data: "then" }));
    input.dispatchEvent(new InputEvent("input", { inputType: "insertFromComposition", data: "then" }));
  });
  const composed = (await calls()).filter((c) => c[0] === "text" || c[0] === "deleteBackward").map((c) => (c[0] === "text" ? c[1] : "⌫")).join("");
  check(composed === "n", `${name}: a composition over a word typed before sends what changed (${composed})`);
  if (name === "chromium") {
    // An input method, as Chrome's own composes.
    const cdp = await ctx.newCDPSession(page);
    await cdp.send("Input.imeSetComposition", { text: "に", selectionStart: 1, selectionEnd: 1 });
    await cdp.send("Input.imeSetComposition", { text: "にほ", selectionStart: 2, selectionEnd: 2 });
    await cdp.send("Input.insertText", { text: "日本" });
    await page.waitForTimeout(100);
    const ime = (await calls()).filter((c) => c[0] === "text" || c[0] === "deleteBackward").map((c) => (c[0] === "text" ? c[1] : "⌫")).join("");
    check(ime === "日本", `chromium: an input method's composition types what it commits (${ime})`);
  }
  await ctx.close();
}

async function trap(browser, name) {
  const { ctx, page, at, errors } = await open(browser, "flow", { viewport: { width: 1280, height: 900 } });
  await page.evaluate(() => {
    const e = window.__player.engine;
    const tick = e.tick;
    let once = true;
    e.tick = (dt) => {
      if (once) {
        once = false;
        throw new WebAssembly.RuntimeError("unreachable");
      }
      return tick(dt);
    };
  });
  await page.mouse.click(at(200, 650).x, at(200, 650).y);
  await page.waitForTimeout(800);
  const after = await page.evaluate(() => ({ ticks: window.__ticks, message: document.querySelector('#tango [role="status"]')?.textContent ?? null, poster: !window.__player.bundle.poster || !!document.querySelector("#tango img"), canvas: !!document.querySelector("#tango canvas") }));
  await page.mouse.click(at(200, 650).x, at(200, 650).y);
  await page.waitForTimeout(500);
  const ticks = await page.evaluate(() => window.__ticks);
  check(after.message === "This prototype stopped." && after.poster && !after.canvas, `${name}: a trap stops the player with the poster and a message (${JSON.stringify(after)})`);
  check(ticks === after.ticks && errors.length === 0, `${name}: nothing calls the engine after it (${after.ticks} → ${ticks} ticks; errors ${errors.join("; ")})`);
  await ctx.close();
}

async function idle(browser, name) {
  for (const id of ["chat", "flow", "kit"]) {
    const { ctx, page } = await open(browser, id, { viewport: { width: 1280, height: 900 } });
    await page.waitForTimeout(1500);
    await page.evaluate(() => {
      window.__ticks = 0;
      window.__draws = 0;
    });
    await page.waitForTimeout(2500);
    const counts = await page.evaluate(() => ({ ticks: window.__ticks, draws: window.__draws }));
    check(counts.ticks === 0 && counts.draws === 0, `${name} ${id}: idle is idle (${JSON.stringify(counts)})`);
    if (id === "kit") {
      const restored = await page.evaluate(async () => {
        const canvas = document.querySelector("#tango canvas");
        const gl = canvas.getContext("webgl2");
        const lose = gl.getExtension("WEBGL_lose_context");
        if (!lose) return "no WEBGL_lose_context";
        lose.loseContext();
        await new Promise((r) => setTimeout(r, 100));
        lose.restoreContext();
        await new Promise((r) => setTimeout(r, 400));
        const pixel = new Uint8Array(4);
        window.__player.host.renderer.redraw();
        gl.readPixels(canvas.width >> 1, canvas.height >> 1, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
        return pixel[3] > 0 ? "ok" : `alpha ${pixel[3]}`;
      });
      check(restored === "ok", `${name} kit: a lost context comes back and draws (${restored})`);
    }
    await ctx.close();
  }
}

async function ratio(browser) {
  // Headless Chrome changes devicePixelRatio under emulation but fires no media query
  // change, so the queries the host makes are recorded and their change fired by hand.
  const ctx = await browser.newContext({ viewport: { width: 1000, height: 800 }, deviceScaleFactor: 1 });
  await ctx.addInitScript(() => {
    window.__queries = [];
    const matchMedia = window.matchMedia.bind(window);
    window.matchMedia = (query) => {
      const list = matchMedia(query);
      if (query.startsWith("(resolution")) {
        const entry = { query, listeners: [] };
        window.__queries.push(entry);
        const add = list.addEventListener.bind(list);
        const remove = list.removeEventListener.bind(list);
        list.addEventListener = (type, fn, options) => (entry.listeners.push(fn), add(type, fn, options));
        list.removeEventListener = (type, fn, options) => ((entry.listeners = entry.listeners.filter((f) => f !== fn)), remove(type, fn, options));
      }
      return list;
    };
  });
  const page = await ctx.newPage();
  await page.goto(pageURL.kit);
  await page.waitForFunction(() => window.__player, null, { timeout: 120000 });
  const cdp = await ctx.newCDPSession(page);
  const seen = [];
  for (const factor of [2, 3, 1.5]) {
    await cdp.send("Emulation.setDeviceMetricsOverride", { width: 1000, height: 800, deviceScaleFactor: factor, mobile: false });
    await page.evaluate(() => {
      for (const fn of window.__queries.at(-1).listeners) fn(new Event("change"));
    });
    seen.push(await page.evaluate(() => `${window.__player.host.renderer.devicePixelRatio}@${window.__queries.at(-1).query}`));
  }
  const live = await page.evaluate(() => window.__queries.filter((q) => q.listeners.length > 0).length);
  check(seen.join() === "2@(resolution: 2dppx),3@(resolution: 3dppx),1.5@(resolution: 1.5dppx)" && live === 1, `chromium: every change of the pixel ratio is noticed, one query listened to at a time (${seen.join(", ")}; ${live})`);
  await ctx.close();
}

async function video(browserType) {
  const browser = await browserType.launch({ args: ["--use-angle=swiftshader", "--enable-unsafe-swiftshader"] });
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
  const page = await ctx.newPage();
  await page.addInitScript(() => {
    // The autoplay policy as phones apply it (headless Chrome from file:// does not): no
    // sound before the person has touched the page.
    // Headless Chrome counts the page as touched once it has loaded: activation is kept here.
    window.__activated = false;
    for (const type of ["pointerdown", "keydown"]) addEventListener(type, () => (window.__activated = true), true);
    Object.defineProperty(navigator, "userActivation", { value: { get hasBeenActive() { return window.__activated; }, get isActive() { return window.__activated; } } });
    window.__videos = [];
    window.__refused = 0;
    const play = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function () {
      if (!window.__videos.includes(this)) window.__videos.push(this);
      if (!this.muted && !navigator.userActivation.hasBeenActive) {
        window.__refused++;
        return Promise.reject(new DOMException("play() can only be initiated by a user gesture.", "NotAllowedError"));
      }
      return play.call(this);
    };
  });
  await page.goto(pageURL.video);
  await page.waitForFunction(() => window.__player || document.querySelector('#tango [role="status"]'), null, { timeout: 120000 });
  await page.waitForTimeout(2500);
  const before = await page.evaluate(() => ({ refused: window.__refused, videos: window.__videos.map((v) => ({ paused: v.paused, muted: v.muted, inline: v.hasAttribute("playsinline") && v.playsInline })) }));
  // Tap the screen (video's play button area is irrelevant: any gesture on the player).
  const at = await page.evaluate(() => {
    const p = window.__player;
    const fit = p.host.renderer.viewport;
    const c = document.querySelector("#tango canvas").getBoundingClientRect();
    return { x: c.left + fit.x + 20 * fit.scale, y: c.top + fit.y + 120 * fit.scale };
  });
  await page.mouse.click(at.x, at.y);
  await page.waitForTimeout(800);
  const after = await page.evaluate(() => window.__videos.map((v) => ({ paused: v.paused, muted: v.muted })));
  console.log(`     video before a tap ${JSON.stringify(before)}, after ${JSON.stringify(after)}`);
  check(
    before.videos.length > 0 && before.videos.every((v) => v.inline && v.muted && !v.paused) && after.every((v) => !v.muted && !v.paused),
    "chromium: a video the autoplay policy held is inline, plays muted, and has its sound after a tap",
  );
  await browser.close();
}

for (const name of browsers.length ? browsers : ["chromium", "webkit"]) {
  const type = pw[name];
  const browser = await type.launch(name === "chromium" ? { args: ["--use-angle=swiftshader", "--enable-unsafe-swiftshader"] } : {});
  try {
    await phone(browser, name);
    await keys(browser, name);
    await focus(browser, name);
    await trap(browser, name);
    await idle(browser, name);
    if (name === "chromium") {
      await ratio(browser);
      await video(type);
    }
  } finally {
    await browser.close();
  }
}
process.exit(failures.length ? 1 : 0);
