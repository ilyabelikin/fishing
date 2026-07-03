#!/usr/bin/env bash
#
# Archive the app against the GA iOS SDK and upload it to App Store Connect /
# TestFlight — all headless, so it works even when the GA Xcode GUI can't launch
# on this macOS.
#
# Why: building with Xcode-beta (iOS 27 SDK) links symbols that don't exist on
# iOS 26 devices, which crashes every iOS 26 device at launch. App Store review
# also rejects beta-SDK builds. Forcing DEVELOPER_DIR at the GA Xcode builds
# against the iOS 26.x SDK instead.
#
# Prereqs — an App Store Connect API key (App Store Connect → Users and Access →
# Integrations → App Store Connect API → generate a Team key with the "Admin"
# role). Download the .p8 once (it can't be re-downloaded) and set:
#
#   export ASC_KEY_ID=XXXXXXXXXX               # the Key ID
#   export ASC_ISSUER_ID=xxxxxxxx-xxxx-....    # the Issuer ID (top of the keys page)
#   export ASC_KEY_PATH=/absolute/path/AuthKey_XXXXXXXXXX.p8
#
# Then: scripts/distribute.sh
#
# The API key lets xcodebuild create the distribution certificate + provisioning
# profile and upload the build without any GUI. Keep the .p8 OUTSIDE the repo.

set -euo pipefail

: "${ASC_KEY_ID:?set ASC_KEY_ID to your App Store Connect API Key ID}"
: "${ASC_ISSUER_ID:?set ASC_ISSUER_ID to your App Store Connect Issuer ID}"
: "${ASC_KEY_PATH:?set ASC_KEY_PATH to the path of your AuthKey_*.p8}"

# Build with the GA Xcode (iOS 26.x SDK), not Xcode-beta (iOS 27 SDK).
XCODE_APP="${XCODE_APP:-/Applications/Xcode.app}"
export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"

cd "$(dirname "$0")/.."

PROJECT="Fishing.xcodeproj"
SCHEME="fishing"
ARCHIVE="build/Fishing.xcarchive"

echo "==> Using $(xcodebuild -version | tr '\n' ' ')"
echo "==> iOS SDK: $(xcodebuild -showsdks | grep -i 'iOS ' | grep -iv simulator | head -1)"

auth=(
  -allowProvisioningUpdates
  -authenticationKeyID "$ASC_KEY_ID"
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  -authenticationKeyPath "$ASC_KEY_PATH"
)

echo "==> Archiving…"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  "${auth[@]}" \
  archive

echo "==> Exporting / uploading (per ExportOptions.plist)…"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath build/export \
  -exportOptionsPlist ExportOptions.plist \
  "${auth[@]}"

echo "==> Done. If ExportOptions destination is 'upload', the build is on its way"
echo "    to App Store Connect; otherwise the .ipa is in build/export/."
