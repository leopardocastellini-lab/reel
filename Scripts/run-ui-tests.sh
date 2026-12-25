#!/bin/bash
# Runs the end-to-end tests in a simulator: run-ui-tests.sh "iPad Pro 13-inch (M5)" [test ...]
set -uo pipefail
cd "$(dirname "$0")/.."
DEVICE="$1"; shift
mkdir -p build && rm -rf build/ui.xcresult build/screens
SETTINGS=(-project Reel.xcodeproj -scheme Reel -derivedDataPath build/ui CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-)

# The simulator starts while the app compiles; a cold one is too slow for the first launch.
UDID=$(xcrun simctl list devices available | grep -F "    $DEVICE (" | tail -1 | grep -oE '[0-9A-F-]{36}')
[ -n "$UDID" ] || { echo "No simulator named $DEVICE"; exit 1; }
xcrun simctl boot "$UDID" 2>/dev/null; xcrun simctl bootstatus "$UDID" -b > build/boot.log 2>&1 & BOOT=$!
xcodebuild build-for-testing "${SETTINGS[@]}" -destination "id=$UDID" > build/ui-build.log 2>&1 || { grep -E 'error:' build/ui-build.log | sort -u | head -40; exit 1; }
wait $BOOT

python3 Scripts/test_server.py --port 8123 --media TestMedia > build/server.log 2>&1 & SERVER=$!
trap 'kill $SERVER' EXIT
xcrun simctl install "$UDID" build/ui/Build/Products/Debug-iphonesimulator/Reel.app && xcrun simctl launch "$UDID" app.reel.library > /dev/null; sleep 5; xcrun simctl terminate "$UDID" app.reel.library

ONLY=(); for name in "$@"; do ONLY+=("-only-testing:ReelUITests/ReelUITests/$name"); done
xcodebuild test-without-building "${SETTINGS[@]}" -destination "id=$UDID" -resultBundlePath build/ui.xcresult -collect-test-diagnostics never ${ONLY[@]+"${ONLY[@]}"} > build/ui.log 2>&1
STATUS=$?
grep -E 'error:|Test Case.*(passed|failed)|TEST (EXECUTE )?(SUCCEEDED|FAILED)' build/ui.log | sort -u | head -60
xcrun simctl spawn "$UDID" log show --last 30m --style compact --predicate 'subsystem == "app.reel"' > build/app.log 2>/dev/null; tail -40 build/app.log
xcrun xcresulttool export attachments --path build/ui.xcresult --output-path build/screens > /dev/null 2>&1 || true
exit $STATUS
