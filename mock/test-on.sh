#!/bin/bash
# Runs the tests on one simulated phone:  mock/test-on.sh "iPhone 14" 16.4 [xcodebuild arguments, e.g. -only-testing:…]
# Needs: xcodebuild build-for-testing into dd/, and mock/server.py running. Pictures end up in shots/<phone> iOS <version>/.
set -uo pipefail
phone=$1 ios=$2
shift 2
name="$phone iOS $ios"

while pgrep -qf downloadPlatform; do sleep 3; done      # the workflow has started it already
if ! xcrun simctl list runtimes | grep -q "iOS $ios"; then
  # Apple's older simulators can be downloaded without an account
  xcodebuild -downloadPlatform iOS -buildVersion "$ios" > /dev/null 2>&1
fi
runtime=$(xcrun simctl list runtimes -j | python3 -c "import json,sys; print([r['identifier'] for r in json.load(sys.stdin)['runtimes'] if r['version'].startswith('$ios') and 'iOS' in r['name'] and r['isAvailable']][0])")
udid=$(xcrun simctl create "test $name" "$phone" "$runtime")
xcrun simctl bootstatus "$udid" -b > /dev/null      # boots it and waits until it is ready
# one of the unit tests records with the real recorders
xcrun simctl install "$udid" dd/Build/Products/Debug-iphonesimulator/CarDJ.app
xcrun simctl privacy "$udid" grant microphone com.cardj.app
xcrun simctl status_bar "$udid" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 || true

log="logs/$name.log" result="results/$name.xcresult"
mkdir -p logs results
xcodebuild test-without-building -project CarDJ.xcodeproj -scheme CarDJ -destination "id=$udid" -derivedDataPath dd \
  -resultBundlePath "$result" CODE_SIGNING_ALLOWED=NO "$@" 2>&1 | tee "$log" \
  | grep --line-buffered -E "error:|Test Case.*(passed|failed|skipped)|Executed|TEST" || true
python3 mock/screenshots.py "$result" "shots/$name"
xcrun simctl delete "$udid"
grep -q "TEST EXECUTE SUCCEEDED" "$log"
