#!/bin/bash
# usage: run.sh <Tanzeel.app>
set -u
ID=com.mustafanabil.tanzeel; HERE=$(dirname "$0")
python3 "$HERE/server.py" 8098 & S=$!; trap 'kill $S' EXIT
TYPE=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys,re;print([x for x in json.load(sys.stdin)['devicetypes'] if re.search(sys.argv[1],x['name'])][-1]['identifier'])" "${DEVICE:-iPhone 17 Pro\$}")
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
xcrun simctl shutdown all # (the link test leaves its phone on, and two are too much for this machine)
D=$(xcrun simctl create browserprobe "$TYPE" "$RUNTIME")
xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" -b >/dev/null
for i in 1 2 3; do xcrun simctl install "$D" "$1" && break; sleep 10; done
DATA=$(xcrun simctl get_app_container "$D" $ID data); FAILS=0
for LANG_ in en ar; do
  echo "=== $LANG_"
  rm -f "$DATA/Library/Application Support/"*/browser.log
  xcrun simctl launch "$D" $ID -BrowserProbe http://127.0.0.1:8098/ -onboarding.completed YES -AppleLanguages "($LANG_)" >/dev/null
  L=""; for i in $(seq 90); do sleep 5; L=$(find "$DATA" -name browser.log | head -1); [ -n "$L" ] && grep -q FINISHED "$L" && break; done
  [ -n "$L" ] && cat "$L" || echo "FAILED no log"
  { [ -n "$L" ] && grep -q FINISHED "$L" && ! grep -q "^FAILED" "$L"; } || { FAILS=1; bash "$HERE/../crash.sh"; }
  xcrun simctl terminate "$D" $ID
done
echo "load average: $(sysctl -n vm.loadavg)"
[ $FAILS = 0 ] && echo "ALL PASSED"; exit $FAILS
