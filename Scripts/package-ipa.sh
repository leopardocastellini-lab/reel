#!/bin/bash
# Builds an unsigned Reel.ipa. SideStore, iloader or Sideloadly sign it with your own Apple ID.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-1.0.0}"; BUILD="${2:-1}"
xcodebuild -project Reel.xcodeproj -scheme Reel -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build/ipa MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" CODE_SIGNING_ALLOWED=NO build | tee build/ipa.log | grep -E 'error:|warning: unre|BUILD' || true
APP=build/ipa/Build/Products/Release-iphoneos/Reel.app
[ -d "$APP" ] || { echo "Build failed"; tail -60 build/ipa.log; exit 1; }
rm -rf build/Payload && mkdir -p build/Payload && cp -R "$APP" build/Payload/
(cd build && rm -f Reel.ipa && zip -qry -9 Reel.ipa Payload)
echo "Checks:"
lipo -archs "$APP/Reel"; ls "$APP/PlugIns" "$APP/Frameworks"
test -d "$APP/Metadata.appintents" && echo "App Intents metadata present"
! strings "$APP/Reel" | grep -qE 'REEL_TEST_SERVER' && echo "No test hooks in the release build"
ls -lh build/Reel.ipa
