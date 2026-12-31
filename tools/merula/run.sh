#!/bin/bash
# Merula inside Tanzeel, on real files. usage: run.sh <Tanzeel.app> <media> <device name>
set -u
APP=$1; MEDIA=$2; NAME=$3; ID=com.mustafanabil.tanzeel; FAILS=0
python3 "$(dirname "$0")/../reliability/server.py" "$MEDIA" 8099 > server.log 2>&1 & SRV=$!
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable'] and x['version'].startswith('26')];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
TYPE=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;print([x for x in json.load(sys.stdin)['devicetypes'] if x['name']==sys.argv[1]][-1]['identifier'])" "$NAME")
D=$(xcrun simctl create merula "$TYPE" "$RUNTIME"); echo "$NAME $RUNTIME"; xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" -b >/dev/null
for _ in $(seq 24); do [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -lt 40 ] && break; sleep 10; done
xcrun simctl install "$D" "$APP"
for ROUND in "pro YES ar" "free NO en"; do
  set -- $ROUND
  DATA=$(xcrun simctl get_app_container "$D" $ID data); rm -rf "$DATA/Documents/"*
  cp -R "$MEDIA/"* "$DATA/Documents/"; rm -f "$DATA/Documents/film.mkv" "$DATA/Documents/"*.sha256
  echo "=== $1"
  xcrun simctl launch "$D" $ID -MerulaProbe "$1" -barqHasPro "$2" -onboarding.completed YES -AppleLanguages "($3)" >/dev/null
  L=""; for i in $(seq 150); do sleep 4; L=$(find "$DATA/Library" -name merula.log 2>/dev/null | head -1); [ -n "$L" ] && grep -q FINISHED "$L" && break; done
  if [ -n "$L" ]; then cat "$L"; grep -q FINISHED "$L" || { echo "FAILED did not finish"; FAILS=1; }; grep -q FAILED "$L" && FAILS=1; rm -f "$L"; else echo "FAILED no log"; FAILS=1; fi
  ls -t ~/Library/Logs/DiagnosticReports/Tanzeel* 2>/dev/null | head -2 | while read -r C; do echo "CRASH $C"; python3 - "$C" <<'PY'
import json,sys
raw=open(sys.argv[1]).read().split("\n",1)[1]; d=json.loads(raw); print(d.get("exception"), d.get("asi"))
t=d["threads"][d["faultingThread"]]
for f in t["frames"][:25]: print("  ", d["usedImages"][f["imageIndex"]].get("name"), f.get("symbol"), f.get("sourceFile",""), f.get("sourceLine",""))
PY
  done
  xcrun simctl terminate "$D" $ID 2>/dev/null; sleep 2
done
uptime; kill $SRV; echo "--- server"; tail -15 server.log; exit $FAILS
