# Releasing to TestFlight / App Store

This project ships from the command line so releases don't depend on the Xcode
GUI (which currently can't launch on this Mac's macOS version). It mirrors the
`join.the.dots.` release flow.

## Why the CLI flow exists — build against the GA SDK, not the beta

`xcode-select` points at **Xcode-beta** (iOS 27 SDK). A beta-SDK build can link
symbols that don't exist on iOS 26 devices (crashing at launch), and App Store
review **rejects beta-SDK builds** outright. Fishing's deployment target is
iOS 26 / macOS 26, so it must be built against the **GA iOS 26 SDK** by pointing
`DEVELOPER_DIR` at `/Applications/Xcode.app`. `scripts/distribute.sh` does that.

Verify which SDK the GA Xcode has:

```sh
/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -showsdks | grep -i 'iOS '
```

## One-time setup

1. **GA Xcode present** at `/Applications/Xcode.app` (its command-line tools run
   fine even when its GUI won't launch on a newer macOS).

2. **App Store Connect app record** — the app must exist in App Store Connect
   with bundle id `app.fishingforinsights` before the first upload
   (App Store Connect → Apps → + → New App, platform iOS).

3. **App Store Connect API key** (lets `xcodebuild` create the distribution
   certificate/profile and upload — no GUI, no manually managed certs):
   - App Store Connect → Users and Access → Integrations → App Store Connect API
     → generate a **Team key with the _Admin_ role** (App Manager can upload but
     can't do the cloud signing that creates the distribution certificate).
   - Download the `AuthKey_XXXXXXXXXX.p8` once (non-recoverable) and keep it
     **outside the repo** (`*.p8` is gitignored anyway).
   - Save the identifiers next to the key so releases are repeatable —
     `~/Developer/AppStoreKeys/asc-key.env`:
     ```sh
     export ASC_KEY_ID=XXXXXXXXXX                              # the part after AuthKey_ in the filename
     export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx # top of the API keys page
     export ASC_KEY_PATH="$HOME/Developer/AppStoreKeys/AuthKey_XXXXXXXXXX.p8"
     ```

## Each release

1. **Bump the build number** — `CFBundleVersion` in `App/Info.plist` (must be
   higher than the last uploaded build). Bump `CFBundleShortVersionString` too
   for a new public version. (Both are set in `Project.json`; if you edit there,
   re-run `xcodegen generate --spec Project.json` first.)

2. **Archive + upload:**
   ```sh
   source ~/Developer/AppStoreKeys/asc-key.env
   ./scripts/distribute.sh
   ```
   `scripts/distribute.sh` archives the iOS app with the GA SDK
   (`DEVELOPER_DIR` → `/Applications/Xcode.app`) and then exports/uploads per
   `ExportOptions.plist` (`destination: upload` sends it straight to TestFlight).

3. The build appears in App Store Connect / TestFlight after processing.

## Distributing the macOS app

Fishing is multiplatform. `distribute.sh` ships the **iOS** build (matching
`join.the.dots.`). To also ship the Mac app to TestFlight/App Store, archive the
macOS destination and export with the same API key:

```sh
source ~/Developer/AppStoreKeys/asc-key.env
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Fishing.xcodeproj -scheme fishing \
  -destination 'generic/platform=macOS' \
  -archivePath build/Fishing-macOS.xcarchive \
  -allowProvisioningUpdates \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  -authenticationKeyPath "$ASC_KEY_PATH" \
  archive
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -exportArchive \
  -archivePath build/Fishing-macOS.xcarchive \
  -exportPath build/export-macOS \
  -exportOptionsPlist ExportOptions.plist \
  -allowProvisioningUpdates \
  -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
  -authenticationKeyPath "$ASC_KEY_PATH"
```

(For distributing the Mac app **outside** the App Store instead, use a Developer
ID archive + notarization — not covered here.)

## Troubleshooting

- **`Cloud signing permission error` / `No signing certificate "iOS Distribution" found`**
  — the API key isn't Admin. Regenerate it with the **Admin** role and re-run
  just the export (the archive is already built at `build/Fishing.xcarchive`):
  ```sh
  source ~/Developer/AppStoreKeys/asc-key.env
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -exportArchive \
    -archivePath build/Fishing.xcarchive \
    -exportPath build/export \
    -exportOptionsPlist ExportOptions.plist \
    -allowProvisioningUpdates \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
    -authenticationKeyPath "$ASC_KEY_PATH"
  ```

- **`Your Apple Account or password was entered incorrectly` / `No Accounts with App Store Connect Access`**
  — `ASC_KEY_ID` / `ASC_ISSUER_ID` are unset or still placeholders. Run
  `echo $ASC_KEY_ID $ASC_ISSUER_ID` to confirm they're real values.

- **`xcodebuild` rejects `method = app-store-connect`** (older toolchains) —
  change it to `app-store` in `ExportOptions.plist`.

- **Continuous background mic at review** — Fishing captures ambient audio in the
  background (`UIBackgroundModes: audio`). Be ready to justify it in App Review
  notes: on-device `SoundAnalysis` + `SpeechAnalyzer` classify/transcribe
  locally; only the derived text transcript is sent to Anthropic's Claude API,
  and only after the user stops a session. The orange recording indicator makes
  capture visible to the user at all times.

- **Can't get local signing to work at all** — fall back to **Xcode Cloud**:
  configure it from Xcode-beta (its GUI does run), and set the workflow's Xcode
  version to the GA one so Apple builds against the iOS 26 SDK and distributes.

## Long term

Once the deployment target moves to iOS 27 (and testers/users are on iOS 27),
building with Xcode-beta is fine and this GA-SDK workaround is no longer needed.
