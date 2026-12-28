#!/bin/bash
# Runs the tests on one simulated phone:  mock/test-on.sh "iPhone 14" 16.4 [xcodebuild arguments, e.g. -only-testing:…]
# Needs: xcodebuild build-for-testing into dd/, and mock/server.py running. Pictures end up in shots/<phone> iOS <version>/.
# With CARPLAY=1 the phone is connected to a car's screen; dd/ then has to be signed with mock/carplay.entitlements.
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
if [ "${CARPLAY:-}" = 1 ]; then
  # there the car starts the app, not the test, which therefore can't give it the addresses
  cat > "$(xcrun simctl get_app_container "$udid" com.cardj.app data)/Library/overrides.json" <<'EOF'
{"CARDJ_DJ_URL": "http://127.0.0.1:8095", "CARDJ_ND_URL": "http://127.0.0.1:4533", "CARDJ_USER": "listener", "CARDJ_PASSWORD": "secret",
 "CARDJ_TOKEN": "mock-token", "CARDJ_FAKE_MIC": "1", "CARDJ_CAR_GREETING": "for the best passenger there is"}
EOF
  busy() { echo "== $1 ($(sysctl -n vm.loadavg))"; top -l 2 -n 12 -o cpu -stats command,cpu | tail -12; }
  busy "before the car"
  bash mock/carplay.sh "$udid" || { xcrun simctl delete "$udid"; exit 1; }
  busy "the car is connected"
  sleep 45; busy "45 s later"
  osascript -e 'tell application "System Events" to set visible of process "Simulator" to false' || true
  sleep 15; busy "Simulator hidden"
  xcrun simctl spawn "$udid" launchctl list | grep -iE "maps|carplay" || true
  xcrun simctl terminate "$udid" com.apple.Maps || true
  sleep 15; busy "without Maps"
  export TEST_RUNNER_CARDJ_CARPLAY=1
  xcrun simctl spawn "$udid" log stream --level debug --style compact --predicate \
    '(process == "CarDJ" AND (subsystem == "com.cardj.app" OR messageType == error OR messageType == fault)) OR (process CONTAINS "CarPlay" AND (messageType == error OR messageType == fault))' \
    > logs/system.log 2>&1 &
  mkdir -p "shots/$name"
  xcrun simctl io "$udid" screenshot --display=external "shots/$name/car-before.png" || true
  screencapture -x "shots/$name/desktop.png" || true
  uptime
fi
xcodebuild test-without-building -project CarDJ.xcodeproj -scheme CarDJ -destination "id=$udid" -derivedDataPath dd \
  -resultBundlePath "$result" CODE_SIGNING_ALLOWED=NO "$@" 2>&1 | tee "$log" \
  | grep --line-buffered -E "error:|Test Case.*(passed|failed|skipped)|Executed|TEST" || true
cp ~/Library/Logs/DiagnosticReports/CarDJ*.ips logs/ 2> /dev/null || true
python3 mock/screenshots.py "$result" "shots/$name"
xcrun simctl delete "$udid"
grep -q "TEST EXECUTE SUCCEEDED" "$log"
