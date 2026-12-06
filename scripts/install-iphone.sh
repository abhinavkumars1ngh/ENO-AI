#!/bin/bash
set -euo pipefail
: "${APPLE_TEAM_ID:?Set APPLE_TEAM_ID to your Xcode Personal Team ID}"
: "${IPHONE_ID:?Set IPHONE_ID to your connected iPhone identifier}"
cd "$(dirname "$0")/../apps/client_mobile"
private_build="$PWD/build/private-iphone"
mkdir -p "$private_build"
symbols=$(mktemp -d "$private_build/symbols.XXXXXXXX")
flutter pub get --enforce-lockfile
flutter build ios --release --config-only --no-codesign --no-pub --obfuscate --split-debug-info="$symbols"
(cd ios && pod install)
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release \
  -destination "id=$IPHONE_ID" -derivedDataPath "$private_build/xcode" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" -allowProvisioningUpdates build
app="$private_build/xcode/Build/Products/Release-iphoneos/Runner.app"
codesign --verify --strict "$app"
xcrun devicectl device install app --device "$IPHONE_ID" "$app"
xcrun devicectl device process launch --device "$IPHONE_ID" "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
