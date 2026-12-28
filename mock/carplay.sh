#!/bin/bash
# Connects a booted simulator to a CarPlay screen:  mock/carplay.sh <udid>
# Only the Simulator app can do that, in its menu I/O > External Displays; there is no command for it.
set -uo pipefail
udid=$1

windows() { osascript -e 'with timeout of 15 seconds' -e 'tell application "System Events" to tell process "Simulator" to get name of every window' -e 'end timeout' 2>&1; }

choose() { # an entry of that menu
  osascript -e 'with timeout of 20 seconds' -e 'tell application "Simulator" to activate' -e 'delay 1' \
    -e "tell application \"System Events\" to tell process \"Simulator\" to click menu item \"$1\" of menu 1 of menu item \"External Displays\" of menu 1 of menu bar item \"I/O\" of menu bar 1" \
    -e 'end timeout'
}

for try in 1 2 3; do
  open -a Simulator --args -CurrentDeviceUDID "$udid"
  for i in $(seq 60); do [[ "$(windows)" == *iPhone* || "$(windows)" == *test* ]] && break; sleep 1; done
  [ "$try" = 1 ] || choose Disabled          # it may believe that the screen is there already
  choose CarPlay
  for i in $(seq 40); do
    if [[ "$(windows)" == *CarPlay* ]]; then
      echo "the CarPlay screen is there: $(windows)"
      sleep 5
      exit 0
    fi
    sleep 1
  done
  echo "try $try: no CarPlay screen; windows: $(windows)"
  killall -9 Simulator 2> /dev/null
  sleep 3
done
exit 1
