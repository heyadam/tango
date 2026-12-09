#!/bin/bash
# Builds the web player: the engine, PaperModel and PaperEngine for WebAssembly (`Web/Package.swift`),
# against FoundationEssentials only, then shrunk, into Web/dist/engine.wasm; and the player script
# (Web/player/dist/player.js). Then copies both, with the page's QR encoder (Web/page/qr.js), into
# Sources/PaperEditor/WebPlayer/, where File > Share… and `papertool share` find them
# (docs/web-player.md). Run it before building the app when any of them changed.
#
#   scripts/build-web.sh                release build, optimised with binaryen's wasm-opt -Oz
#   scripts/build-web.sh --no-opt       skip wasm-opt (about 100 s; the file is a third larger)
#   scripts/build-web.sh --debug        a debug build with names and debug information, unoptimised
#   scripts/build-web.sh --player-only  only the player and the page: the engine already in Web/dist
#
# Needs the swift.org toolchain and its WebAssembly SDK (`scripts/web-toolchain.sh` installs
# them). wasm-opt is the one on PATH, or else binaryen from npm through npx (Node 18+).
# `node Web/tools/smoke.mjs` then runs every gallery example in it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION=release
OPTIMISE=1
ENGINE=1
for arg in "$@"; do
  case "$arg" in
    --no-opt) OPTIMISE=0 ;;
    --debug) CONFIGURATION=debug; OPTIMISE=0 ;;
    --player-only) ENGINE=0 ;;
    *) echo "usage: $0 [--no-opt] [--debug] [--player-only]" >&2; exit 2 ;;
  esac
done

size() { wc -c <"$1" | tr -d ' '; }
mb() { awk -v b="$1" 'BEGIN { printf "%.2f MB", b / 1048576 }'; }
OUT="$ROOT/Web/dist/engine.wasm"

# The player (TypeScript, esbuild), and the three files a shared page inlines copied where
# PaperEditor carries them as a resource.
build_player() {
  local player="$ROOT/Web/player"
  if [[ ! -d "$player/node_modules" ]]; then
    if [[ -f "$player/package-lock.json" ]]; then npm --prefix "$player" ci --no-audit --no-fund; else npm --prefix "$player" install --no-audit --no-fund; fi
  fi
  npm --prefix "$player" run build
  local resources="$ROOT/Sources/PaperEditor/WebPlayer"
  mkdir -p "$resources"
  cp "$player/dist/player.js" "$resources/player.js"
  cp "$ROOT/Web/page/qr.js" "$resources/qr.js"
  cp "$OUT" "$resources/engine.wasm"
  echo "player:  $(mb "$(size "$resources/player.js")")  copied with the engine and qr.js to $resources"
}

if [[ "$ENGINE" == 0 ]]; then
  if [[ ! -f "$OUT" ]]; then echo "error: no engine at $OUT; run $0 without --player-only first." >&2; exit 1; fi
  build_player
  exit 0
fi

"$ROOT/scripts/web-toolchain.sh" >/dev/null
SDK="$("$ROOT/scripts/web-toolchain.sh" --print)"
VERSION="${SDK#swift-}"
VERSION="${VERSION%%-*}"
BINARYEN_VERSION=132

# TANGO_WASM drops the catalogs from PaperEngine (`Package.swift`): the page provides them.
# -Osize here reaches the two libraries; Web/Package.swift's own reaches PaperWeb alone.
build=(swiftly run "+$VERSION" swift build --package-path "$ROOT/Web" -c "$CONFIGURATION" --swift-sdk "$SDK" --product PaperWeb)
if [[ "$CONFIGURATION" == release ]]; then build+=(-Xswiftc -Osize); fi
export TANGO_WASM=1
"${build[@]}"
BIN="$("${build[@]}" --show-bin-path)"

mkdir -p "$ROOT/Web/dist"
if [[ "$OPTIMISE" == 1 ]]; then
  # The features the Swift SDK's code uses; wasm-opt must be told, the file no longer says.
  features=(--enable-bulk-memory --enable-sign-ext --enable-mutable-globals --enable-nontrapping-float-to-int)
  if command -v wasm-opt >/dev/null; then
    wasm_opt=(wasm-opt)
  else
    wasm_opt=(npx --yes -p "binaryen@$BINARYEN_VERSION" wasm-opt)
  fi
  echo "Optimising with wasm-opt -Oz…"
  "${wasm_opt[@]}" -Oz "${features[@]}" "$BIN/PaperWeb.wasm" -o "$OUT"
else
  cp "$BIN/PaperWeb.wasm" "$OUT"
fi

echo "Linked:  $(mb "$(size "$BIN/PaperWeb.wasm")")"
echo "engine:  $(mb "$(size "$OUT")")  $OUT"
echo "gzip -9: $(mb "$(gzip -9c "$OUT" | wc -c | tr -d ' ')")"
if command -v brotli >/dev/null; then
  echo "brotli:  $(mb "$(brotli -c -q 11 "$OUT" | wc -c | tr -d ' ')")"
fi

build_player
