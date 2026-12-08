#!/usr/bin/env node
// Zero-dependency file watcher for Tango's fast dev loop (`scripts/dev.sh --watch` and `--preview`).
// Uses native macOS FSEvents via `fs.watch(..., { recursive: true })` (Node 18+).

import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import process from "node:process";

const DEBOUNCE_MS = 250;
const WATCH_EXTS = new Set([".swift", ".metal"]);

const rawArgs = process.argv.slice(2);
const mode = rawArgs[0];
const sep = rawArgs.indexOf("--");
const passthrough = sep >= 0 ? rawArgs.slice(sep + 1) : rawArgs.slice(1);

if (mode !== "watch" && mode !== "preview") {
  console.error("usage: node scripts/dev-watch.mjs <watch|preview> -- [args...]");
  process.exit(1);
}

const rootDir = process.cwd();

function stamp() {
  return new Date().toTimeString().slice(0, 8);
}

function log(message) {
  console.log(`[${stamp()}] ${message}`);
}

let activeChild = null;
let shuttingDown = false;

function runCommand(cmd, args) {
  return new Promise((resolve) => {
    if (shuttingDown) {
      resolve(1);
      return;
    }
    const child = spawn(cmd, args, {
      cwd: rootDir,
      stdio: "inherit",
      env: process.env,
    });
    activeChild = child;
    child.on("error", (err) => {
      if (activeChild === child) activeChild = null;
      console.error(`[${stamp()}] failed to launch ${cmd}: ${err.message}`);
      resolve(1);
    });
    child.on("close", (code) => {
      if (activeChild === child) activeChild = null;
      resolve(code ?? 1);
    });
  });
}

function parsePreviewArgs(args) {
  let outDir = path.join(rootDir, ".build", "previews");
  let appearance = "dark";
  let scale = null;
  const scenes = [];

  for (let i = 0; i < args.length; i += 1) {
    const token = args[i];
    if (token === "--out") {
      if (i + 1 >= args.length) {
        console.error("error: --out requires a directory path");
        process.exit(1);
      }
      outDir = path.resolve(rootDir, args[++i]);
    } else if (token === "--appearance") {
      if (i + 1 >= args.length) {
        console.error("error: --appearance requires dark, light, or both");
        process.exit(1);
      }
      appearance = args[++i];
    } else if (token === "--scale") {
      if (i + 1 >= args.length) {
        console.error("error: --scale requires a number");
        process.exit(1);
      }
      scale = args[++i];
    } else if (token.startsWith("--")) {
      console.error(`error: unknown preview option '${token}'`);
      process.exit(1);
    } else {
      scenes.push(token);
    }
  }
  return { outDir, appearance, scale, scenes };
}

const previewConfig = mode === "preview" ? parsePreviewArgs(passthrough) : null;

async function runWatchCycle(changedFiles) {
  const started = Date.now();
  if (changedFiles.length > 0) {
    const names = changedFiles.map((f) => path.basename(f)).slice(0, 4).join(", ");
    log(`Changed: ${names}${changedFiles.length > 4 ? ` (+${changedFiles.length - 4})` : ""} — rebuilding Tango...`);
  } else {
    log("Initial build & launch...");
  }

  const buildArgs = ["--run", "--keep-running"];
  if (passthrough.length > 0) {
    buildArgs.push("--", ...passthrough);
  }
  const code = await runCommand("./build-debug.sh", buildArgs);
  const elapsed = ((Date.now() - started) / 1000).toFixed(1);
  if (code === 0) {
    log(`Rebuilt & relaunched in ${elapsed}s. Watching Sources/ and App/...`);
  } else {
    log(`Build failed (${elapsed}s) — keeping running Tango window alive. Fix errors and save to retry.`);
  }
}

async function runPreviewCycle(changedFiles) {
  const started = Date.now();
  if (changedFiles.length > 0) {
    const names = changedFiles.map((f) => path.basename(f)).slice(0, 4).join(", ");
    log(`Changed: ${names}${changedFiles.length > 4 ? ` (+${changedFiles.length - 4})` : ""} — rebuilding papertool...`);
  } else {
    log("Building papertool and rendering initial previews...");
  }

  const buildCode = await runCommand("swift", ["build", "--product", "papertool"]);
  if (buildCode !== 0) {
    const elapsed = ((Date.now() - started) / 1000).toFixed(1);
    log(`papertool build failed (${elapsed}s) — previous previews preserved. Fix errors and save to retry.`);
    return;
  }

  const papertool = path.join(rootDir, ".build", "debug", "papertool");
  const args = ["preview", previewConfig.outDir, "--appearance", previewConfig.appearance];
  if (previewConfig.scale) {
    args.push("--scale", previewConfig.scale);
  }
  if (previewConfig.scenes.length > 0) {
    args.push(...previewConfig.scenes);
  } else if (changedFiles.length > 0) {
    args.push("--files", changedFiles.join(","));
  }

  const renderCode = await runCommand(papertool, args);
  const elapsed = ((Date.now() - started) / 1000).toFixed(1);
  if (renderCode === 0) {
    log(`Updated previews in ${elapsed}s -> ${path.join(previewConfig.outDir, "index.html")}`);
  } else {
    log(`Preview render failed (${elapsed}s).`);
  }
}

let running = false;
let pendingFiles = new Set();
let debounceTimer = null;

async function drain(isInitial = false) {
  if (running || shuttingDown) return;
  if (!isInitial && pendingFiles.size === 0) return;

  running = true;
  if (debounceTimer) {
    clearTimeout(debounceTimer);
    debounceTimer = null;
  }

  const batch = Array.from(pendingFiles);
  pendingFiles.clear();

  try {
    if (mode === "watch") {
      await runWatchCycle(batch);
    } else {
      await runPreviewCycle(batch);
    }
  } finally {
    running = false;
  }

  // If edits arrived during the cycle and their debounce window already elapsed, run now;
  // if a debounceTimer is still armed, let it fire naturally so rapid saves stay coalesced.
  if (!shuttingDown && pendingFiles.size > 0 && !debounceTimer) {
    drain(false);
  }
}

function schedule(relPath) {
  if (shuttingDown) return;
  pendingFiles.add(relPath);
  if (debounceTimer) clearTimeout(debounceTimer);
  debounceTimer = setTimeout(() => {
    debounceTimer = null;
    drain(false);
  }, DEBOUNCE_MS);
}

const watchDirs = mode === "watch" ? ["Sources", "App"] : ["Sources"];
const watchers = [];

for (const dir of watchDirs) {
  const abs = path.join(rootDir, dir);
  if (!fs.existsSync(abs)) continue;
  const watcher = fs.watch(abs, { recursive: true }, (_event, filename) => {
    if (!filename) return;
    const base = path.basename(filename);
    if (base.startsWith(".") || base.endsWith("~")) return;
    if (!WATCH_EXTS.has(path.extname(base))) return;
    schedule(path.join(dir, filename));
  });
  watchers.push(watcher);
}

function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  if (debounceTimer) {
    clearTimeout(debounceTimer);
    debounceTimer = null;
  }
  for (const w of watchers) w.close();
  if (activeChild && !activeChild.killed) {
    try {
      activeChild.kill(signal === "SIGTERM" ? "SIGTERM" : "SIGINT");
    } catch {
      // Child already exited.
    }
  }
  if (signal === "SIGINT") console.log("");
  log("Stopped dev watcher.");
  process.exit(0);
}

process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));

// Trigger initial run immediately.
drain(true);
