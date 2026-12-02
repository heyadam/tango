#!/bin/zsh
# Build the Debug version of the Tango Mac app.
#
#   ./build-debug.sh          # build
#   ./build-debug.sh --run    # build, then launch it
#
# The app lands in build/Build/Products/Debug/Tango.app.
set -euo pipefail
cd "$(dirname "$0")"

if [[ "$(uname)" != "Darwin" ]]; then
  echo "error: Tango builds on macOS only." >&2
  exit 1
fi

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "error: Xcode is required (Xcode 27). Install it, then run: sudo xcode-select -s /Applications/Xcode.app" >&2
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is missing. Install it with: brew install xcodegen" >&2
  exit 1
fi

# The scene shaders compile at build time and need the Metal Toolchain.
if ! xcrun metal --version >/dev/null 2>&1; then
  echo "Metal Toolchain missing; downloading it..."
  xcodebuild -downloadComponent MetalToolchain
fi

echo "Generating Tango.xcodeproj..."
xcodegen generate --quiet

# A running copy would keep the old build in front of you.
pkill -x Tango 2>/dev/null || true

echo "Building Tango (Debug)..."
xcodebuild -project Tango.xcodeproj -scheme Tango -configuration Debug \
  -derivedDataPath build build

app="build/Build/Products/Debug/Tango.app"
echo "Built: $PWD/$app"

if [[ "${1:-}" == "--run" ]]; then
  open "$app"
fi
