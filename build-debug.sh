#!/bin/zsh
# Build the Debug version of the Tango Mac app.
#
#   ./build-debug.sh                                  # build (skips xcodegen if unchanged)
#   ./build-debug.sh --regen                          # force xcodegen regeneration
#   ./build-debug.sh --run                            # build, then launch it
#   ./build-debug.sh --run -- --scene agent-question  # build, then deep-link into a dev scene
#   ./build-debug.sh --run --hot -- --scene agent-chat # build, then launch with TANGO_HOT_RELOAD=1
#
# The app lands in build/Build/Products/Debug/Tango.app.
set -euo pipefail
cd "$(dirname "$0")"

run_app=0
hot_reload=0
force_regen=0
keep_running=0
app_args=()

while (( $# > 0 )); do
  case "$1" in
    --run)
      run_app=1
      shift
      ;;
    --hot)
      hot_reload=1
      run_app=1
      shift
      ;;
    --regen)
      force_regen=1
      shift
      ;;
    --keep-running)
      keep_running=1
      shift
      ;;
    --)
      shift
      app_args=("$@")
      break
      ;;
    *)
      echo "error: unknown option '$1' (pass app arguments after --)" >&2
      exit 1
      ;;
  esac
done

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

# Cache xcodegen behind a SHA-256 stamp of project.yml, Package.swift, any Package.resolved
# lockfiles, and the App/ + Player/ file trees.
mkdir -p build
stamp_file="build/.xcodegen.sha"
current_sha="$({
  shasum -a 256 project.yml Package.swift
  for resolved in Package.resolved Tango.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved; do
    if [[ -f "$resolved" ]]; then
      shasum -a 256 "$resolved"
    fi
  done
  find App Player -maxdepth 4 -not -name '.DS_Store' 2>/dev/null | LC_ALL=C sort
} | shasum -a 256 | awk '{print $1}')"

regenerated=0
if (( force_regen )) || [[ ! -f Tango.xcodeproj/project.pbxproj ]] || [[ ! -f "$stamp_file" ]] || [[ "$(cat "$stamp_file")" != "$current_sha" ]]; then
  echo "Generating Tango.xcodeproj..."
  xcodegen generate --quiet
  print -r -- "$current_sha" > "$stamp_file"
  regenerated=1
else
  echo "Tango.xcodeproj up to date (skipping xcodegen; pass --regen to force)."
fi

stop_running_tango() {
  if ! pgrep -x Tango >/dev/null 2>&1; then
    return 0
  fi
  pkill -x Tango 2>/dev/null || true
  local tries=0
  while pgrep -x Tango >/dev/null 2>&1 && (( tries < 40 )); do
    sleep 0.05
    (( tries += 1 ))
  done
  if pgrep -x Tango >/dev/null 2>&1; then
    pkill -9 -x Tango 2>/dev/null || true
    sleep 0.05
  fi
}

# A running copy would keep the old build in front of you (skipped with --keep-running for watch mode).
if (( ! keep_running )); then
  stop_running_tango
fi

xcode_args=(
  -project Tango.xcodeproj
  -scheme Tango
  -configuration Debug
  -derivedDataPath build
  COMPILER_INDEX_STORE_ENABLE=NO
)
if (( ! regenerated )) && [[ -f build/SourcePackages/workspace-state.json ]] && [[ -f Tango.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved ]]; then
  xcode_args+=(-disableAutomaticPackageResolution)
fi

echo "Building Tango (Debug)..."
xcodebuild "${xcode_args[@]}" build

app="build/Build/Products/Debug/Tango.app"
echo "Built: $PWD/$app"

if (( run_app )); then
  if (( keep_running )); then
    stop_running_tango
  fi
  open_cmd=(open)
  if (( hot_reload )); then
    open_cmd+=(--env "TANGO_HOT_RELOAD=1")
  fi
  open_cmd+=("$app")
  if (( ${#app_args[@]} > 0 )); then
    open_cmd+=(--args "${app_args[@]}")
  fi
  "${open_cmd[@]}"
fi
