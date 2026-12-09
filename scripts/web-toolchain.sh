#!/bin/bash
# Installs what building the web player's engine needs: the swift.org toolchain (Xcode's cannot
# target WebAssembly) and its WebAssembly SDK, both pinned to one version. Safe to run again:
# each is checked by running it and installed again when it does not run. It never edits a
# shell profile: build scripts call the toolchain through `swiftly run`.
#
# Where they go on macOS (what CI caches): swiftly's records in ~/.swiftly, the toolchain in
# ~/Library/Developer/Toolchains/swift-<version>-RELEASE.xctoolchain, the SDK in
# ~/Library/org.swift.swiftpm/swift-sdks.
#
#   scripts/web-toolchain.sh          install (or confirm) the toolchain and the SDK
#   scripts/web-toolchain.sh --print  print the SDK id the build passes to --swift-sdk
set -euo pipefail

SWIFT_VERSION="6.4.3"
SDK_ID="swift-${SWIFT_VERSION}-RELEASE_wasm"
SDK_URL="https://download.swift.org/swift-${SWIFT_VERSION}-release/wasm-sdk/swift-${SWIFT_VERSION}-RELEASE/swift-${SWIFT_VERSION}-RELEASE_wasm.artifactbundle.tar.gz"
SDK_CHECKSUM="5f24408dc9737ce4cb23b7e3ed4306cabfa02cc02f22ab260b14579b955d4b12"

if [[ "${1:-}" == "--print" ]]; then
  echo "$SDK_ID"
  exit 0
fi

# swiftly from Homebrew, which has no versioned formula to pin: a different swiftly installs
# the same pinned toolchain and SDK, so the version is only checked and reported.
SWIFTLY_TESTED="1.2.0"
if ! command -v swiftly >/dev/null; then
  if ! command -v brew >/dev/null; then
    echo "error: swiftly is not installed, and neither is Homebrew to install it with." >&2
    echo "       See https://www.swift.org/install/macos/ and run this again." >&2
    exit 1
  fi
  brew install swiftly
fi
found_swiftly="$(swiftly --version 2>/dev/null | head -1 || true)"
if [[ "$found_swiftly" != "$SWIFTLY_TESTED" ]]; then
  echo "note: swiftly $found_swiftly (this script was tested with $SWIFTLY_TESTED)." >&2
fi

export SWIFTLY_HOME_DIR="${SWIFTLY_HOME_DIR:-$HOME/.swiftly}"
export SWIFTLY_BIN_DIR="${SWIFTLY_BIN_DIR:-$SWIFTLY_HOME_DIR/bin}"
if [[ ! -f "$SWIFTLY_HOME_DIR/config.json" ]]; then
  swiftly init --no-modify-profile --skip-install --assume-yes
fi

# Checked by running it, not by `swiftly list`: swiftly's own records (~/.swiftly) can outlive
# the toolchain, which on macOS is a package in ~/Library/Developer/Toolchains (a CI cache that
# restored one and not the other did exactly that).
toolchain_runs() { swiftly run "+$SWIFT_VERSION" swift --version >/dev/null 2>&1; }
if ! toolchain_runs; then
  if swiftly list 2>/dev/null | grep -q "$SWIFT_VERSION"; then
    echo "Swift $SWIFT_VERSION is listed but does not run: installing it again." >&2
    swiftly uninstall "$SWIFT_VERSION" --assume-yes || true
  fi
  swiftly install "$SWIFT_VERSION" --assume-yes
  if ! toolchain_runs; then
    echo "error: Swift $SWIFT_VERSION was installed but does not run (swiftly run +$SWIFT_VERSION swift --version)." >&2
    exit 1
  fi
fi

sdk_listed() { swiftly run "+$SWIFT_VERSION" swift sdk list 2>/dev/null | grep -qx "$SDK_ID"; }
if ! sdk_listed; then
  swiftly run "+$SWIFT_VERSION" swift sdk install "$SDK_URL" --checksum "$SDK_CHECKSUM"
  if ! sdk_listed; then
    echo "error: the WebAssembly SDK $SDK_ID was installed but swift sdk list does not show it." >&2
    exit 1
  fi
fi

echo "Swift $SWIFT_VERSION and $SDK_ID are ready."
