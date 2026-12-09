#!/usr/bin/env node
// Compiles every translated shader in a folder in a real WebGL 2 context (headless Chrome),
// links it with the vertex shader, draws one frame and reports what the driver said.
//
//   TANGO_DUMP_SHADERS=/tmp/shaders swift test --filter ShaderTranslatorTests
//   node Web/tools/check-shaders.mjs /tmp/shaders [--angle swiftshader|metal|gl] [--verbose]
//
// The folder holds `<name>.frag` files and `tango.vert` (ShaderTranslator.vertexShader), as
// that test writes them; `<name>.problem` files (shaders the translator refused) are listed.
// Needs Google Chrome (or CHROME=/path/to/chrome); installs nothing. Exits 1 on any error.

import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";

const args = process.argv.slice(2);
const folder = args.find((arg) => !arg.startsWith("--"));
const angleIndex = args.indexOf("--angle");
const angle = angleIndex >= 0 ? args[angleIndex + 1] : "swiftshader";
const verbose = args.includes("--verbose");
if (!folder) {
  console.error("usage: check-shaders.mjs <folder of .frag files> [--angle swiftshader|metal|gl] [--verbose]");
  process.exit(2);
}

const chrome = process.env.CHROME ?? [
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary",
  "/Applications/Chromium.app/Contents/MacOS/Chromium",
].find((path) => existsSync(path));
if (!chrome) {
  console.error("Google Chrome was not found; set CHROME to a Chrome or Chromium binary.");
  process.exit(2);
}

const files = readdirSync(folder).sort();
const vertex = readFileSync(join(folder, "tango.vert"), "utf8");
const shaders = files.filter((file) => file.endsWith(".frag"))
  .map((file) => ({ name: basename(file, ".frag"), source: readFileSync(join(folder, file), "utf8") }));
const refused = files.filter((file) => file.endsWith(".problem"))
  .map((file) => ({ name: basename(file, ".problem"), problem: readFileSync(join(folder, file), "utf8").trim() }));

// The page: compile, link, set every uniform to something, draw a frame, read a pixel back.
const page = `<!doctype html><html><body><pre id="out"></pre><script>
const shaders = ${JSON.stringify(shaders)};
const vertexSource = ${JSON.stringify(vertex)};
const canvas = document.createElement("canvas");
canvas.width = 32; canvas.height = 32;
const gl = canvas.getContext("webgl2", { premultipliedAlpha: true });
const results = [];
if (!gl) {
  results.push({ name: "(context)", ok: false, log: "no WebGL 2 context" });
} else {
  const renderer = gl.getExtension("WEBGL_debug_renderer_info");
  results.push({ name: "(renderer)", ok: true, log: renderer ? gl.getParameter(renderer.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER) });
  function texture(unit) {
    const t = gl.createTexture();
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 2, 2, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(16).fill(128));
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  }
  texture(0); texture(1);
  const vs = gl.createShader(gl.VERTEX_SHADER);
  gl.shaderSource(vs, vertexSource);
  gl.compileShader(vs);
  if (!gl.getShaderParameter(vs, gl.COMPILE_STATUS)) results.push({ name: "tango.vert", ok: false, log: gl.getShaderInfoLog(vs) });
  const vao = gl.createVertexArray();
  for (const shader of shaders) {
    const fs = gl.createShader(gl.FRAGMENT_SHADER);
    gl.shaderSource(fs, shader.source);
    gl.compileShader(fs);
    if (!gl.getShaderParameter(fs, gl.COMPILE_STATUS)) {
      results.push({ name: shader.name, ok: false, log: "compile: " + gl.getShaderInfoLog(fs) });
      continue;
    }
    const program = gl.createProgram();
    gl.attachShader(program, vs);
    gl.attachShader(program, fs);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      results.push({ name: shader.name, ok: false, log: "link: " + gl.getProgramInfoLog(program) });
      continue;
    }
    gl.useProgram(program);
    const count = gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS);
    const names = [];
    for (let i = 0; i < count; i++) {
      const info = gl.getActiveUniform(program, i);
      names.push(info.name);
      const at = gl.getUniformLocation(program, info.name);
      switch (info.type) {
        case gl.FLOAT: gl.uniform1f(at, info.name === "u_size" ? 32 : 0.5); break;
        case gl.FLOAT_VEC2: gl.uniform2f(at, 32, 32); break;
        case gl.FLOAT_VEC3: gl.uniform3f(at, 0.5, 0.5, 0.5); break;
        case gl.FLOAT_VEC4: gl.uniform4f(at, 0.5, 0.5, 0.5, 1); break;
        case gl.INT: case gl.BOOL: gl.uniform1i(at, 1); break;
        case gl.SAMPLER_2D: gl.uniform1i(at, info.name === "u_behind" ? 1 : 0); break;
      }
    }
    gl.bindVertexArray(vao);
    gl.viewport(0, 0, 32, 32);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    const pixel = new Uint8Array(4);
    gl.readPixels(16, 16, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
    const error = gl.getError();
    results.push({ name: shader.name, ok: error === gl.NO_ERROR, log: (error === gl.NO_ERROR ? "" : "GL error " + error + " ") + "uniforms " + names.join(" ") + " pixel " + Array.from(pixel).join(",") });
    gl.deleteProgram(program);
    gl.deleteShader(fs);
  }
}
document.getElementById("out").textContent = "@@RES" + "ULTS@@" + JSON.stringify(results) + "@@E" + "ND@@";
</script></body></html>`;

const work = mkdtempSync(join(tmpdir(), "tango-shaders-"));
try {
  const html = join(work, "check.html");
  writeFileSync(html, page);
  const flags = [
    "--headless=new", `--user-data-dir=${join(work, "profile")}`, "--no-first-run", "--no-default-browser-check",
    "--disable-extensions", "--ignore-gpu-blocklist", "--enable-webgl", "--use-gl=angle", `--use-angle=${angle}`,
    "--enable-unsafe-swiftshader", "--virtual-time-budget=60000", "--dump-dom", `file://${html}`,
  ];
  const dom = execFileSync(chrome, flags, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024, stdio: ["ignore", "pipe", "ignore"] });
  const match = dom.match(/@@RESULTS@@(.*?)@@END@@/s);
  if (!match) {
    console.error("Chrome did not report results. Its page:\n" + dom.slice(0, 2000));
    process.exit(2);
  }
  const results = JSON.parse(match[1].replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&amp;/g, "&"));
  let failures = 0;
  for (const result of results) {
    if (result.name.startsWith("(")) {
      console.log(`${result.name} ${result.log}`);
      if (!result.ok) failures++;
      continue;
    }
    if (!result.ok) failures++;
    console.log(`${result.ok ? "ok   " : "ERROR"} ${result.name}${!result.ok || verbose ? "  " + result.log.trim() : ""}`);
  }
  for (const item of refused) console.log(`refused ${item.name}  ${item.problem}`);
  console.log(`\n${shaders.length} compiled with ANGLE ${angle}: ${shaders.length - failures} ok, ${failures} with errors; ${refused.length} refused by the translator.`);
  process.exit(failures > 0 ? 1 : 0);
} finally {
  rmSync(work, { recursive: true, force: true });
}
