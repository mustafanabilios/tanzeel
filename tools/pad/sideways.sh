#!/bin/bash
# Lays a simulated iPad on its side. usage: sideways.sh <udid> <bundle id of an installed debug build>
# simctl can't do it; the Simulator app can, through its remembered window or its menu.
D="$1"; ID="$2"
wide() { # asks the app itself how big its window is
  local data log; data=$(xcrun simctl get_app_container "$D" "$ID" data)
  xcrun simctl terminate "$D" "$ID" >/dev/null 2>&1; rm -f "$data/tmp/window.txt"
  xcrun simctl launch "$D" "$ID" -WindowSize YES -onboarding.completed YES >/dev/null
  for _ in $(seq 20); do sleep 2; [ -f "$data/tmp/window.txt" ] && break; done
  log=$(cat "$data/tmp/window.txt" 2>/dev/null); echo "window: ${log:-unknown}"
  xcrun simctl terminate "$D" "$ID" >/dev/null 2>&1
  [ -n "$log" ] && [ "${log%x*}" -gt "${log#*x}" ]
}
xcrun simctl shutdown "$D"; sleep 3
killall Simulator >/dev/null 2>&1; sleep 2
defaults write com.apple.iphonesimulator DevicePreferences -dict-add "$D" '<dict><key>SimulatorWindowOrientation</key><string>LandscapeLeft</string><key>SimulatorWindowRotationAngle</key><real>90</real></dict>'
open -a "$(xcode-select -p)/Applications/Simulator.app" --args -CurrentDeviceUDID "$D"
xcrun simctl bootstatus "$D" -b >/dev/null; sleep 12
wide && exit 0
for try in 1 2 3; do
  echo "asking the Simulator's menu ($try)"
  osascript -e 'tell application "Simulator" to activate' -e 'delay 2' \
    -e 'tell application "System Events" to tell process "Simulator" to click menu item "Rotate Left" of menu "Device" of menu bar 1' 2>&1 | tail -2
  sleep 5; wide && exit 0
done
echo "the iPad did not turn"; exit 1
