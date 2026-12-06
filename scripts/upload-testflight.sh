#!/bin/bash
# Run on a Mac signed in to Xcode with an enrolled distribution team.
set -euo pipefail
: "${APPLE_TEAM_ID:?Set the enrolled App Store Connect team ID}"
: "${BUILD_NUMBER:?Set a new positive integer build number}"
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || exit 2
cd "$(dirname "$0")/../apps/client_mobile"
umask 077
mkdir -p build/testflight
job=$(mktemp -d "$PWD/build/testflight/run.XXXXXXXX")
flutter pub get --enforce-lockfile
flutter build ios --config-only --release --no-pub --no-codesign \
  --build-number="$BUILD_NUMBER" --obfuscate --split-debug-info="$job/symbols"
(cd ios && pod install)
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$job/ENO.xcarchive" \
  DEVELOPMENT_TEAM="$APPLE_TEAM_ID" -allowProvisioningUpdates archive
python3 - "$job/export.plist" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], 'wb') as out:
    plistlib.dump(dict(method='app-store-connect', destination='upload',
                       signingStyle='automatic', teamID=os.environ['APPLE_TEAM_ID'],
                       manageAppVersionAndBuildNumber=False), out)
PY
xcodebuild -exportArchive -archivePath "$job/ENO.xcarchive" \
  -exportPath "$job/export" -exportOptionsPlist "$job/export.plist" -allowProvisioningUpdates
