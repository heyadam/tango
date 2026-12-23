#!/bin/bash
# Build, sign, notarize and package Tango as a DMG.
#
#   scripts/release.sh 0.2            # build/release/Tango-0.2.dmg, signed, notarized and stapled
#   SKIP_NOTARIZE=1 scripts/release.sh 0.2   # signed only (quick check of the signing)
#   UNSIGNED=1 scripts/release.sh 0.2        # ad hoc, no Apple account needed (the DMG warns on other Macs)
#
# Signing: a "Developer ID Application" certificate in the keychain. Set TEAM_ID, or it is read
# from that certificate. The identity is named by its SHA-1 hash everywhere, so a second
# certificate (another team's, or a renewed one) cannot be picked instead. SIGN_IDENTITY (a hash
# or the full name from `security find-identity -v -p codesigning`) picks one by hand.
#
# Notarizing, one of:
#   NOTARY_PROFILE=tango        a profile made once with `xcrun notarytool store-credentials tango`
#   NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER   an App Store Connect API key (what CI uses)
#
# The app is notarized and stapled before it goes in the DMG, and then the DMG is: the copy
# dragged out of the DMG carries its own ticket, so it opens offline with no warning.
#
# The build number is the commit count, so every release is higher than the last.
set -euo pipefail

VERSION="${1:?usage: scripts/release.sh <version>, e.g. 0.2}"
VERSION="${VERSION#v}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release"
BUILD_NUMBER="${BUILD_NUMBER:-$(git -C "$ROOT" rev-list --count HEAD)}"
ARCHIVE="$OUT/Tango.xcarchive"
APP="$OUT/export/Tango.app"
DMG="$OUT/Tango-$VERSION.dmg"

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }

rm -rf "$OUT"
mkdir -p "$OUT"
cd "$ROOT"

if [[ -n "${UNSIGNED:-}" ]]; then
  SIGN_ARGS=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual)
  SKIP_NOTARIZE=1
else
  IDENTITIES="$(security find-identity -v -p codesigning)"
  CANDIDATES="$(grep -F '"Developer ID Application: ' <<<"$IDENTITIES" || true)"
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    CANDIDATES="$(grep -F -- "$SIGN_IDENTITY" <<<"$CANDIDATES" || true)"
  fi
  if [[ -n "${TEAM_ID:-}" ]]; then
    CANDIDATES="$(grep -F "($TEAM_ID)\"" <<<"$CANDIDATES" || true)"
  fi
  if [[ -z "$CANDIDATES" ]]; then
    echo "No Developer ID Application certificate${TEAM_ID:+ for team $TEAM_ID}${SIGN_IDENTITY:+ matching $SIGN_IDENTITY} in the keychain. See RELEASING.md." >&2
    exit 1
  fi
  if [[ "$(wc -l <<<"$CANDIDATES" | tr -d ' ')" != 1 ]]; then
    echo "More than one Developer ID Application certificate matches; set SIGN_IDENTITY to the hash of the one to use:" >&2
    echo "$CANDIDATES" >&2
    exit 1
  fi
  # A line reads `  1) <40 hex digits> "Developer ID Application: Name (TEAMID)"`.
  SIGN_HASH="$(awk '{print $2}' <<<"$CANDIDATES")"
  SIGN_NAME="$(sed -n 's/.*"\(Developer ID Application: .*\)".*/\1/p' <<<"$CANDIDATES")"
  if [[ ! "$SIGN_HASH" =~ ^[0-9A-F]{40}$ ]]; then
    echo "Could not read the certificate's hash from: $CANDIDATES" >&2
    exit 1
  fi
  if [[ -z "${TEAM_ID:-}" ]]; then
    TEAM_ID="$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<<"$SIGN_NAME")"
  fi
  if [[ -z "$TEAM_ID" ]]; then
    echo "Could not read the team from \"$SIGN_NAME\"; set TEAM_ID." >&2
    exit 1
  fi
  echo "Signing as $SIGN_NAME ($SIGN_HASH)"
  SIGN_ARGS=(
    CODE_SIGN_STYLE=Manual
    "CODE_SIGN_IDENTITY=$SIGN_HASH"
    DEVELOPMENT_TEAM="$TEAM_ID"
    "OTHER_CODE_SIGN_FLAGS=--timestamp"
  )
fi

if [[ -z "${SKIP_NOTARIZE:-}" ]]; then
  # Checked before the build, which takes minutes, rather than after it.
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    AUTH=(--keychain-profile "$NOTARY_PROFILE")
  elif [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
    AUTH=(--key "$NOTARY_KEY_PATH" --key-id "${NOTARY_KEY_ID:?set NOTARY_KEY_ID}" --issuer "${NOTARY_ISSUER:?set NOTARY_ISSUER}")
  else
    echo "Set NOTARY_PROFILE or NOTARY_KEY_PATH/NOTARY_KEY_ID/NOTARY_ISSUER, or SKIP_NOTARIZE=1. See RELEASING.md." >&2
    exit 1
  fi
fi

# Sends a file to Apple's notary service and waits for it. Stops the release, with Apple's
# log, if it is not accepted. $2 names the result file in $OUT.
notarize() {
  local file="$1" result="$OUT/$2.json" status
  if ! xcrun notarytool submit "$file" "${AUTH[@]}" --wait --output-format json > "$result"; then
    cat "$result" >&2
    exit 1
  fi
  status="$(/usr/bin/plutil -extract status raw "$result")"
  if [[ "$status" != "Accepted" ]]; then
    xcrun notarytool log "$(/usr/bin/plutil -extract id raw "$result")" "${AUTH[@]}" >&2 || true
    echo "Notarization of $(basename "$file"): $status" >&2
    exit 1
  fi
}

# File > Share as HTML… inlines the web player, a resource of PaperEditor that is build output and
# not in git (Sources/PaperEditor/WebPlayer/README.md): built here, so no release ships without it.
step "Building the web player"
"$ROOT/scripts/build-web.sh"
for file in player.js engine.wasm qr.js; do
  if [[ ! -s "$ROOT/Sources/PaperEditor/WebPlayer/$file" ]]; then
    echo "The web player's $file is missing after scripts/build-web.sh." >&2
    exit 1
  fi
done

step "Generating the project"
xcodegen generate --quiet

step "Archiving Tango $VERSION ($BUILD_NUMBER)"
xcodebuild archive \
  -project Tango.xcodeproj -scheme Tango -configuration Release \
  -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE" \
  -derivedDataPath "$OUT/DerivedData" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  -quiet "${SIGN_ARGS[@]}"

if [[ -z "$(find "$ARCHIVE/Products/Applications/Tango.app" -path '*WebPlayer/engine.wasm' -print -quit)" ]]; then
  echo "The archived app has no web player (TangoKit_PaperEditor.bundle/…/WebPlayer/engine.wasm)." >&2
  exit 1
fi

mkdir -p "$OUT/export"
if [[ -n "${UNSIGNED:-}" ]]; then
  cp -R "$ARCHIVE/Products/Applications/Tango.app" "$APP"
else
  step "Exporting for Developer ID"
  cat > "$OUT/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$SIGN_HASH</string>
  <key>teamID</key><string>$TEAM_ID</string>
</dict>
</plist>
EOF
  xcodebuild -exportArchive -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$OUT/ExportOptions.plist" -exportPath "$OUT/export"

  step "Checking the signature"
  codesign --verify --deep --strict --verbose=2 "$APP"
  ENTITLEMENTS="$(codesign -d --entitlements - "$APP" 2>/dev/null)"
  for entitlement in device.camera device.audio-input cs.allow-jit; do
    grep -q "$entitlement" <<<"$ENTITLEMENTS" \
      || { echo "The app lost its $entitlement entitlement" >&2; exit 1; }
  done
  # Without it the updater stays off and this copy never sees another release.
  [[ -n "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$APP/Contents/Info.plist" 2>/dev/null || true)" ]] \
    || { echo "No SPARKLE_PUBLIC_KEY in project.yml, so the app could not update itself. See RELEASING.md." >&2; exit 1; }
fi

if [[ -z "${SKIP_NOTARIZE:-}" ]]; then
  # The app first, through a zip (notarytool takes no bare bundle), so the copy people drag
  # into Applications has its own ticket stapled and opens offline.
  step "Notarizing the app (a few minutes)"
  ZIP="$OUT/Tango-notarize.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP" notary-app
  rm -f "$ZIP"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

step "Making the DMG"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "tango $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

if [[ -z "${UNSIGNED:-}" ]]; then
  codesign --sign "$SIGN_HASH" --timestamp "$DMG"
fi

if [[ -z "${SKIP_NOTARIZE:-}" ]]; then
  step "Notarizing the DMG (a few minutes)"
  notarize "$DMG" notary
  xcrun stapler staple "$DMG"
  step "Gatekeeper"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
echo "$DMG"
