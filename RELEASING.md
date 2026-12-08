# Releasing Tango

A release is a signed, notarized `Tango-<version>.dmg` on a GitHub release. People download it, open it, and drag Tango into Applications; Gatekeeper opens it with no warning.

```bash
git tag v0.2 && git push origin v0.2     # CI builds it and makes a draft release
```

Before tagging, write the notes people see in the update window to `release-notes/<version>.md` (plain English about what changed for them, in Markdown; `release-notes/0.4.md` is an example) and merge it, so the tagged commit has it. Without one the notes are generated from the pull requests.

Review the draft on GitHub, then Publish. Publishing is also what offers the update to everyone running Tango: the draft carries `appcast.xml`, and the app reads the appcast of the newest published release (see "Updates" below). The Actions tab can also run **Release** by hand with a version, for a build from any branch.

`scripts/release.sh <version>` is what CI runs, and runs the same on this Mac. In order, it:

1. archives a Release build and exports it signed with Developer ID: hardened runtime, with the entitlements in `App/Tango.entitlements` (camera, microphone, location, and JIT for JavaScriptCore). It checks that the camera, microphone and JIT entitlements and the update key (`SUPublicEDKey`) survived signing;
2. notarizes the app (as a zip) and staples its ticket to it, so a copy dragged out of the DMG opens offline;
3. puts it in a DMG with an Applications link, signs the DMG, notarizes it, staples the ticket, and checks both with Gatekeeper.

It signs with one certificate named by its SHA-1 hash: the Developer ID Application certificate of `TEAM_ID` (or the only one in the keychain); with several, it stops and lists them, and `SIGN_IDENTITY=<hash>` picks one. The output is in `build/release/`: `Tango-<version>.dmg` and its `.sha256`. The version is what you pass (a leading `v` is dropped); the build number is the commit count, so each release is higher than the last (`BUILD_NUMBER` overrides it).

## One-time setup

You need a paid Apple Developer Program membership (the Account Holder or an Admin role, to make a Developer ID certificate).

### 1. The Developer ID certificate

Xcode > Settings > Accounts > your team > Manage Certificates… > **+** > **Developer ID Application**. It lands in your login keychain. Check:

```bash
security find-identity -v -p codesigning
```

There should be a line `Developer ID Application: <Name> (<TEAMID>)`. Apple allows only a few of these per team, and they last five years: make one, and keep it.

Export it for CI: Keychain Access > My Certificates > the Developer ID Application certificate (with its private key under it) > right-click > Export… > `.p12`, with a strong password. Keep the `.p12` somewhere safe (a password manager) — it is the identity that every copy of Tango is signed with.

### 2. Notarization credentials

For this Mac, store an app-specific password once (make one at account.apple.com > Sign-In and Security > App-Specific Passwords):

```bash
xcrun notarytool store-credentials tango --apple-id <your Apple ID> --team-id <TEAMID>
```

For CI, use an App Store Connect API key, which needs no password or two-factor: App Store Connect > Users and Access > Integrations > App Store Connect API > Team Keys > **+**, role **Developer**. Download the `.p8` (it can be downloaded only once) and note its Key ID and the Issuer ID above the list.

### 3. GitHub secrets

Settings > Secrets and variables > Actions > New repository secret, or with `gh`:

| Secret | Value |
|---|---|
| `DEVELOPER_ID_CERT_P12` | `base64 -i DeveloperID.p12 \| gh secret set DEVELOPER_ID_CERT_P12` |
| `DEVELOPER_ID_CERT_PASSWORD` | the `.p12`'s password |
| `TEAM_ID` | the 10 characters in the certificate's name |
| `NOTARY_KEY_P8` | `gh secret set NOTARY_KEY_P8 < AuthKey_XXXXXXXXXX.p8` |
| `NOTARY_KEY_ID` | the API key's Key ID |
| `NOTARY_ISSUER` | the Issuer ID |
| `SPARKLE_ED_PRIVATE_KEY` | `gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle-key.txt` (step 4) |

CI imports the certificate into a keychain of its own for the run and deletes it afterwards.

### 4. The update key

Updates inside the app are Sparkle's, and Sparkle installs only an update signed with this key (on top of Apple's notarization). Make it once, after any build has fetched the Sparkle package (`./build-debug.sh` does):

```bash
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account tango
```

It keeps the private key in your login keychain and prints the public one. Put the public key in `project.yml` as `SPARKLE_PUBLIC_KEY` (it is public; commit it). Then export the private key for CI and for safe keeping:

```bash
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account tango -x sparkle-key.txt
gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle-key.txt
```

Keep `sparkle-key.txt` in a password manager and delete it. **Never lose it and never change it:** every copy of Tango out there trusts only this key, so without it they can no longer update and everyone has to download a new DMG by hand.

## Releasing from this Mac

```bash
NOTARY_PROFILE=tango scripts/release.sh 0.2
cp release-notes/0.2.md build/release/notes.md   # or, with none written:
gh api repos/heyadam/tango/releases/generate-notes -f tag_name=v0.2 -f target_commitish="$(git rev-parse HEAD)" --jq .body > build/release/notes.md
SPARKLE_KEYCHAIN=1 scripts/appcast.sh 0.2 build/release/notes.md
gh release create v0.2 build/release/Tango-0.2.dmg build/release/Tango-0.2.dmg.sha256 build/release/appcast.xml --title "Tango 0.2" --notes-file build/release/notes.md --draft --target "$(git rev-parse HEAD)"
```

`scripts/appcast.sh` reads the live appcast over the network and signs with `sign_update` from the release build's own Sparkle package (`build/release/DerivedData/SourcePackages/…`), so run it right after `scripts/release.sh`. `SPARKLE_KEYCHAIN=1` signs with the key `generate_keys` left in the login keychain; without it the private key is read from standard input, as CI passes it.

`SKIP_NOTARIZE=1` stops after signing (to check the signing quickly). `UNSIGNED=1` needs no Apple account at all: an ad hoc build in a DMG, which other Macs will refuse to open without right-click > Open.

## Updates

The app has Sparkle's "Check for Updates…" in the tango menu, and checks by itself once a day (`App/Updates.swift`). Its feed (`SUFeedURL` in `project.yml`) is `https://github.com/heyadam/tango/releases/latest/download/appcast.xml`: GitHub sends that address to the `appcast.xml` of the newest release that is published and not a pre-release. So a draft offers nothing until it is published, and a release marked pre-release is never offered.

`scripts/appcast.sh` writes that appcast after `scripts/release.sh`, before the draft is made: one item, the DMG, with its EdDSA signature, the build number (the commit count, which is what Sparkle compares), the version, the minimum macOS, and the notes in Markdown (`release-notes/<version>.md`, or generated ones). It refuses to write one that installed copies would not take: a signature that does not verify against the app's `SUPublicEDKey` (checked with CryptoKit, `scripts/verify-update.swift`), or a build number not above the one in the live appcast (a release from a branch with fewer commits than the last one's). The app also checks the signature before it mounts the DMG (`SUVerifyUpdateBeforeExtraction`); with that on, the key can only ever be changed through a Developer ID-signed DMG, which ours are. Edit the notes on the draft after CI made it and the appcast keeps the first ones (the update window shows those); its "full release notes" link goes to the release page, which has the edited ones. To change what the update window shows on a draft, replace the `<description>` in its `appcast.xml` and upload it again (`gh release upload v<version> appcast.xml --clobber`): the signature covers only the DMG.

The updater is off in Debug builds (they are all build 1, so every release would look newer) and in a build without `SPARKLE_PUBLIC_KEY`; `scripts/release.sh` refuses to make a release without the key. Updating works only from the first release that has Sparkle in it: anyone on an earlier one downloads the DMG once more by hand.

To check a release before people get it: install the previous release, publish the new one, and choose Check for Updates….

## When it goes wrong

- **Notarization: Invalid.** The script prints Apple's log. Usually a binary in the bundle that is not signed with the hardened runtime and a timestamp. Everything in the app today is built by Xcode, so it is signed; anything added that ships its own binary must be signed too.
- **"No Developer ID Application certificate in the keychain."** The certificate is missing, or only its public half is there (the private key must be under it in Keychain Access), or it is not `TEAM_ID`'s.
- **"More than one Developer ID Application certificate matches."** A renewed certificate beside the old one, or another team's. Set `SIGN_IDENTITY` to the hash of the one to use (the script lists them), or `TEAM_ID`.
- **CI: "No Xcode 27 on this runner."** The runner image has not got the Xcode the project needs. Change `runs-on`, or run the script on this Mac.
- **"No SPARKLE_PUBLIC_KEY in project.yml"** or **"No SPARKLE_ED_PRIVATE_KEY secret".** Step 4 of the setup.
- **"The update key does not match SPARKLE_PUBLIC_KEY in project.yml."** The private key that signed the appcast is not the one whose public half is in `project.yml`. Use the original key.
- **"Build N is not above the published build M."** The release was built from a branch with fewer commits than the last release's. Release from main.
- **Check for Updates says the update is improperly signed.** The appcast was signed with a different key from the one in the installed app. Sign it with the original key; never make a new one.
- **The camera, microphone or location never asks.** The hardened runtime blocks them without the entitlement. The script checks that the camera, microphone and JIT entitlements survived signing, but not location: check it with `codesign -d --entitlements - build/release/export/Tango.app`.

## Not yet

- A DMG window background. (The app icon is `Icon/Tango.icon`.)
