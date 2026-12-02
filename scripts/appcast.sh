#!/bin/bash
# Write the Sparkle appcast for a release: one item, the DMG scripts/release.sh made, signed
# with the update key. The app reads it from the newest published GitHub release
# (SUFeedURL in project.yml), so it is attached to each release beside the DMG.
#
#   scripts/appcast.sh 0.2 notes.md < private-key   # build/release/appcast.xml
#
# The private EdDSA key comes on standard input (never as an argument: it would show in `ps`),
# as CI passes it from the SPARKLE_ED_PRIVATE_KEY secret. On this Mac, with the key in the
# login keychain where generate_keys put it, set SPARKLE_KEYCHAIN=1 and pass nothing.
# notes.md is the release notes, in Markdown (Sparkle 2.9 shows them as such); optional.
set -euo pipefail

VERSION="${1:?usage: scripts/appcast.sh <version> [notes.md]}"
VERSION="${VERSION#v}"
NOTES="${2:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release"
APP="$OUT/export/Tango.app"
DMG="$OUT/Tango-$VERSION.dmg"
REPO="${GITHUB_REPOSITORY:-heyadam/tango}"
SIGN_UPDATE="$OUT/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"

[[ -f "$DMG" ]] || { echo "No $DMG; run scripts/release.sh $VERSION first." >&2; exit 1; }
[[ -x "$SIGN_UPDATE" ]] || { echo "No sign_update at $SIGN_UPDATE (it comes with the Sparkle package)." >&2; exit 1; }

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
BUILD="$(plist CFBundleVersion)"
SHORT="$(plist CFBundleShortVersionString)"
MINIMUM="$(plist LSMinimumSystemVersion)"
[[ -n "$(plist SUPublicEDKey 2>/dev/null || true)" ]] \
  || { echo "The app has no SUPublicEDKey, so it could not verify this update. See RELEASING.md." >&2; exit 1; }

# `sparkle:edSignature="…" length="…"`, signed with whatever private key it is given.
if [[ -n "${SPARKLE_KEYCHAIN:-}" ]]; then
  SIGNATURE="$("$SIGN_UPDATE" --account tango "$DMG")"
else
  SIGNATURE="$("$SIGN_UPDATE" --ed-key-file - "$DMG")"
fi
[[ "$SIGNATURE" == *'sparkle:edSignature="'* ]] || { echo "sign_update gave: $SIGNATURE" >&2; exit 1; }

# The signature must verify against the public key the app carries, or every installed copy
# refuses the update. The 32-byte key is wrapped in an Ed25519 SubjectPublicKeyInfo for
# OpenSSL 3 (macOS's own LibreSSL cannot verify Ed25519).
OPENSSL="$(brew --prefix openssl@3 2>/dev/null || true)/bin/openssl"
[[ -x "$OPENSSL" ]] || OPENSSL=openssl
CHECK="$(mktemp -d)"
trap 'rm -rf "$CHECK"' EXIT
{ printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'; plist SUPublicEDKey | base64 -d; } > "$CHECK/key.der"
sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$SIGNATURE" | base64 -d > "$CHECK/signature"
"$OPENSSL" pkeyutl -verify -pubin -keyform DER -inkey "$CHECK/key.der" -rawin -in "$DMG" -sigfile "$CHECK/signature" >/dev/null \
  || { echo "The update key does not match SPARKLE_PUBLIC_KEY in project.yml; installed copies would refuse this update. See RELEASING.md." >&2; exit 1; }

DESCRIPTION=""
if [[ -n "$NOTES" && -s "$NOTES" ]]; then
  # CDATA ends at the first "]]>", so one in the notes is split across two sections.
  BODY="$(sed 's/]]>/]]]]><![CDATA[>/g' "$NOTES")"
  DESCRIPTION="      <description sparkle:format=\"markdown\"><![CDATA[$BODY]]></description>"
fi

cat > "$OUT/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>tango</title>
    <link>https://github.com/$REPO/releases</link>
    <item>
      <title>tango $SHORT</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$SHORT</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MINIMUM</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/$REPO/releases/tag/v$VERSION</sparkle:fullReleaseNotesLink>
$DESCRIPTION
      <enclosure url="https://github.com/$REPO/releases/download/v$VERSION/Tango-$VERSION.dmg" type="application/x-apple-diskimage" $SIGNATURE/>
    </item>
  </channel>
</rss>
EOF
xmllint --noout "$OUT/appcast.xml"
echo "$OUT/appcast.xml"
