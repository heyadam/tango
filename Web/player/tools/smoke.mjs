// Drives the harness in a real browser: the frame loop plays a recording and then stops
// (no frames while idle), pointer, wheel and keys reach the engine as touches, pinches and
// key names, typing reaches it while it edits text, and a lost WebGL context comes back.
//   PLAYWRIGHT=<folder with node_modules/playwright-core> node tools/smoke.mjs --fixtures <recordings> [id]
import { spawn } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const at = args.indexOf("--fixtures");
const fixtures = resolve(at >= 0 ? args.splice(at, 2)[1] : join(here, "../fixtures"));
const id = args[0] ?? "card";
const port = 8798;
const require = createRequire(join(resolve(process.env.PLAYWRIGHT ?? "."), "package.json"));
const { chromium } = require("playwright-core");

const server = spawn(process.execPath, [join(here, "serve.mjs"), "--port", String(port), "--fixtures", fixtures], { stdio: ["ignore", "pipe", "inherit"] });
await new Promise((ready) => server.stdout.once("data", ready));
const browser = await chromium.launch();
const failures = [];
const check = (ok, what) => {
  console.log(`${ok ? "ok  " : "FAIL"} ${what}`);
  if (!ok) failures.push(what);
};
try {
  const page = await browser.newPage({ viewport: { width: 600, height: 900 }, deviceScaleFactor: 2 });
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await page.goto(`http://127.0.0.1:${port}/index.html?fixture=fixtures/${id}/&status=0`);
  await page.waitForFunction(() => window.__playerReady === true || window.__playerError, null, { timeout: 30000 });
  await page.waitForFunction(() => window.__engine.frameIndex >= window.__engine.frameCount - 1, null, { timeout: 30000 });
  await page.waitForTimeout(300);
  const idle = await page.evaluate(() => ({ raf: window.__host.raf, wants: window.__host.wantsTick }));
  check(idle.raf === 0 && idle.wants === false, "the loop stops once the recording asks for no more frames");

  // Count animation frames the page itself runs for a while: none of them should draw.
  const ticks = await page.evaluate(async () => {
    const engine = window.__engine;
    let calls = 0;
    const tick = engine.tick.bind(engine);
    engine.tick = (dt) => (calls++, tick(dt));
    await new Promise((r) => setTimeout(r, 500));
    return calls;
  });
  check(ticks === 0, `no ticks while idle (${ticks})`);

  const box = await page.evaluate(() => {
    const fit = window.__host.renderer.viewport;
    return { x: fit.x, y: fit.y, scale: fit.scale };
  });
  const at = (x, y) => [box.x + x * box.scale, box.y + y * box.scale];
  await page.mouse.move(...at(100, 200));
  await page.mouse.down();
  await page.mouse.move(...at(120, 260), { steps: 3 });
  await page.mouse.up();
  await page.mouse.move(5, 5);
  const inputs = await page.evaluate(() => window.__engine.inputs.slice());
  check(inputs.some((s) => s.startsWith("touchBegan 0 100.0,200.0")), "a click inside the screen begins touch 0 at its point");
  check(inputs.some((s) => s.startsWith("touchChanged 0 120.0,260.0")), "dragging changes it");
  check(inputs.some((s) => s.startsWith("touchEnded 0 120.0,260.0")), "letting go ends it");
  check(inputs.some((s) => s.startsWith("hover ")) && inputs.at(-1) === "hover none", "the pointer hovers, then leaves");
  const woke = await page.evaluate(() => window.__engine.inputs.length > 0);
  check(woke, "input reached the engine");

  await page.mouse.click(...at(10, 10));
  await page.keyboard.press("ArrowUp");
  await page.keyboard.press(" ");
  await page.keyboard.press("x");
  const keys = await page.evaluate(() => window.__engine.inputs.filter((s) => s.startsWith("key")));
  check(["keyDown up", "keyUp up", "keyDown space", "keyUp space", "keyDown x", "keyUp x"].every((k) => keys.includes(k)), `keys are named (${keys.join(", ")})`);

  await page.mouse.move(...at(200, 400));
  await page.evaluate(() => {
    // The element over the screen takes input; the canvas only draws.
    const screen = document.elementFromPoint(300, 450);
    const fire = (deltaY) => screen.dispatchEvent(new WheelEvent("wheel", { deltaY, ctrlKey: true, clientX: 300, clientY: 450, bubbles: true, cancelable: true }));
    fire(-10);
    fire(-10);
  });
  await page.waitForTimeout(250);
  const pinch = await page.evaluate(() => window.__engine.inputs.filter((s) => s.startsWith("pinch")));
  check(pinch[0]?.startsWith("pinchBegan") && pinch.some((s) => s.startsWith("pinchChanged 1.2")) && pinch.at(-1) === "pinchEnded", `a trackpad pinch is a pinch (${pinch.join(", ")})`);

  // Typing: make the recording say it edits text, then type.
  await page.evaluate(() => {
    window.__engine.isEditingText = () => true;
    window.__host.wake();
  });
  await page.waitForTimeout(100);
  const focused = await page.evaluate(() => document.activeElement?.tagName);
  check(focused === "INPUT", "the hidden field has focus while text is edited");
  await page.keyboard.type("hé");
  await page.keyboard.press("Backspace");
  await page.keyboard.press("Enter");
  const typed = await page.evaluate(() => window.__engine.inputs.filter((s) => s.startsWith("text") || s === "deleteBackward" || s === "submit"));
  check(typed.join("|") === 'text "h"|text "é"|deleteBackward|submit', `typing reaches the engine (${typed.join(", ")})`);
  await page.evaluate(() => {
    window.__engine.isEditingText = () => false;
    window.__host.wake();
  });

  // Losing the context and getting it back draws the frame again.
  const restored = await page.evaluate(async () => {
    const canvas = document.querySelector("canvas");
    const gl = canvas.getContext("webgl2");
    const lose = gl.getExtension("WEBGL_lose_context");
    if (!lose) return "no WEBGL_lose_context";
    let back = false;
    window.__host.renderer.onRestored = () => (back = true);
    lose.loseContext();
    await new Promise((r) => setTimeout(r, 100));
    lose.restoreContext();
    await new Promise((r) => setTimeout(r, 300));
    const pixel = new Uint8Array(4);
    // Read the middle of the canvas after a draw: the screen is there.
    window.__host.renderer.redraw();
    gl.readPixels(canvas.width >> 1, canvas.height >> 1, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
    return back && pixel[3] > 0 ? "ok" : `restored=${back} alpha=${pixel[3]}`;
  });
  check(restored === "ok", `a lost context comes back and draws (${restored})`);
  check(errors.length === 0, `no page errors (${errors.join("; ")})`);
} finally {
  await browser.close();
  server.kill();
}
process.exit(failures.length ? 1 : 0);
