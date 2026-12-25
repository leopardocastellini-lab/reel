#!/bin/bash
# Runs the end-to-end tests in a simulator: run-ui-tests.sh "iPad Pro 13-inch (M5)" [Test/method ...]
set -uo pipefail
cd "$(dirname "$0")/.."
DEVICE="$1"; shift
mkdir -p build
python3 Scripts/test_server.py --port 8123 --media TestMedia > build/server.log 2>&1 & SERVER=$!
trap 'kill $SERVER' EXIT
ONLY=(); for name in "$@"; do ONLY+=("-only-testing:ReelUITests/ReelUITests/$name"); done
rm -rf build/ui.xcresult
xcodebuild test -project Reel.xcodeproj -scheme Reel -destination "platform=iOS Simulator,name=$DEVICE" -derivedDataPath build/ui -resultBundlePath build/ui.xcresult \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- "${ONLY[@]}" > build/ui.log 2>&1
STATUS=$?
grep -E 'error:|Test Case.*(passed|failed)|TEST (SUCCEEDED|FAILED)|BUILD FAILED' build/ui.log | sort -u | head -60
xcrun xcresulttool export attachments --path build/ui.xcresult --output-path build/screens > /dev/null 2>&1 || true
exit $STATUS
