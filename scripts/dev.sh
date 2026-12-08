#!/bin/zsh
# Fast development loop for Tango (hot reload, auto-relaunch watcher, and live preview board).
#
#   ./scripts/dev.sh --hot [--scene <id> | <DevLaunch flags…>]
#   ./scripts/dev.sh --watch [--scene <id> | <DevLaunch flags…>]
#   ./scripts/dev.sh --preview [scene…] [--appearance dark|light|both] [--scale 1|2] [--out <dir>]
#
# See docs/fast-dev-loop.md for the full workflow and scene list.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat <<'EOF'
usage:
  ./scripts/dev.sh --hot [--scene <id> | <DevLaunch flags…>]
      Build and launch Debug Tango.app with TANGO_HOT_RELOAD=1 for ~1s InjectionNext HMR.

  ./scripts/dev.sh --watch [--scene <id> | <DevLaunch flags…>]
      Watch Sources/ and App/, run incremental Debug builds, keep Tango alive on compile
      errors, and relaunch directly into the same --scene / flags on success.

  ./scripts/dev.sh --preview [scene…] [--appearance dark|light|both] [--scale 1|2] [--out <dir>]
      Watch Sources/, rebuild papertool, and refresh .build/previews/index.html (auto-mapping
      changed files via PreviewCatalog when no explicit scene IDs are passed).
EOF
}

if (( $# == 0 )); then
  usage
  exit 1
fi

mode="$1"
shift

case "$mode" in
  -h|--help)
    usage
    exit 0
    ;;
  --hot)
    bundle_found=0
    for candidate in \
      "/Applications/InjectionNext.app/Contents/Resources/macOSInjection.bundle" \
      "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle" \
      "$HOME/Applications/InjectionNext.app/Contents/Resources/macOSInjection.bundle" \
      "$HOME/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle"; do
      if [[ -d "$candidate" ]]; then
        bundle_found=1
        break
      fi
    done
    if (( ! bundle_found )); then
      echo "hint: InjectionNext.app not found in /Applications. Install it from https://github.com/johnno1962/InjectionNext for ~1s live hot reload." >&2
    elif ! pgrep -x "InjectionNext" >/dev/null 2>&1 && ! pgrep -x "InjectionIII" >/dev/null 2>&1; then
      echo "hint: launch InjectionNext.app and watch '$PWD' to apply edits without relaunching Tango." >&2
    fi
    if (( $# > 0 )); then
      exec ./build-debug.sh --run --hot -- "$@"
    else
      exec ./build-debug.sh --run --hot
    fi
    ;;
  --watch)
    if ! command -v node >/dev/null 2>&1; then
      echo "error: Node.js 18+ is required for --watch." >&2
      exit 1
    fi
    exec node scripts/dev-watch.mjs watch -- "$@"
    ;;
  --preview)
    if ! command -v node >/dev/null 2>&1; then
      echo "error: Node.js 18+ is required for --preview." >&2
      exit 1
    fi
    exec node scripts/dev-watch.mjs preview -- "$@"
    ;;
  *)
    echo "error: unknown mode '$mode'" >&2
    usage >&2
    exit 1
    ;;
esac
