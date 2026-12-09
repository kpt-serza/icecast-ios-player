#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/icecastradio.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$ROOT/dist"
rm -f "$ROOT/dist/IcecastRadio.ipa"
xcodebuild -version
xcodebuild -project IcecastRadio.xcodeproj \
  -scheme IcecastRadio -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$WORK/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
  VALIDATE_PRODUCT=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  "CURRENT_PROJECT_VERSION=${GITHUB_RUN_NUMBER:-1}" build
APP="$WORK/DerivedData/Build/Products/Release-iphoneos/IcecastRadio.app"
test -f "$APP/Info.plist"
test -f "$APP/IcecastRadio"
xcrun lipo "$APP/IcecastRadio" -verify_arch arm64
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist"
/usr/libexec/PlistBuddy -c 'Print :CFBundleSupportedPlatforms:0' "$APP/Info.plist" | grep -Fx iPhoneOS
mkdir -p "$WORK/Payload"
ditto "$APP" "$WORK/Payload/IcecastRadio.app"
ditto -c -k --keepParent "$WORK/Payload" "$ROOT/dist/IcecastRadio.ipa"
unzip -t "$ROOT/dist/IcecastRadio.ipa"
# Verify the app is in the standard IPA layout.
unzip -Z1 "$ROOT/dist/IcecastRadio.ipa" > "$WORK/entries.txt"
grep -Fx 'Payload/IcecastRadio.app/Info.plist' "$WORK/entries.txt"
grep -Fx 'Payload/IcecastRadio.app/IcecastRadio' "$WORK/entries.txt"
echo "Unsigned IPA ready: $ROOT/dist/IcecastRadio.ipa"
