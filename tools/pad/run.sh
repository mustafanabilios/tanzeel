#!/bin/bash
# The iPad layout, drag and drop and several files at once, in simulators. usage: run.sh <Tanzeel.app>
set -u
ID=com.mustafanabil.tanzeel; FAILS=0
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
pick() { xcrun simctl list devicetypes -j | python3 -c "import json,sys,re;d=[x for x in json.load(sys.stdin)['devicetypes'] if re.search(sys.argv[1],x['name'])];print(d[-1]['identifier'] if d else '')" "$1"; }
for NAME in 'iPad Pro 13' 'iPad (Pro|Air) 11' 'iPad mini .A17' 'iPhone 17 Pro$'; do
  TYPE=$(pick "$NAME"); [ -z "$TYPE" ] && { echo "no $NAME"; continue; }
  D=$(xcrun simctl create probe "$TYPE" "$RUNTIME") || { echo "cannot make $NAME"; continue; }
  xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" -b >/dev/null
  for i in 1 2 3; do xcrun simctl install "$D" "$1" && break; sleep 10; done
  for LANG_ in en ar; do
    # English upright, Arabic sideways.
    if [ "$LANG_" = ar ]; then case "$NAME" in iPad*) bash "$(dirname "$0")/sideways.sh" "$D" $ID;; esac; fi
    echo "=== $NAME, $LANG_ ($TYPE)"
    DATA=$(xcrun simctl get_app_container "$D" $ID data); rm -f "$DATA/Library/Application Support/"*/pad.log
    xcrun simctl launch "$D" $ID -PadProbe YES -barqHasPro YES -onboarding.completed YES -AppleLanguages "($LANG_)" >/dev/null
    L=""; for i in $(seq 50); do sleep 4; L=$(find "$DATA" -name pad.log | head -1); [ -n "$L" ] && grep -q FINISHED "$L" && break; done
    [ -n "$L" ] && cat "$L" || echo "FAILED no log"
    [ -n "$L" ] && { grep -q FINISHED "$L" || { echo "FAILED did not finish"; FAILS=1; ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | head -3; }; grep -q FAILED "$L" && FAILS=1; rm -f "$L"; } || FAILS=1
    xcrun simctl terminate "$D" $ID
  done
  xcrun simctl delete "$D"
done
[ $FAILS = 0 ] && echo "ALL PASSED"; exit $FAILS
