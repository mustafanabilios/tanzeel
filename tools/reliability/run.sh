#!/bin/bash
# usage: run.sh <Tanzeel.app> <media folder> <scenarios> <limit seconds>
set -u
APP="$1"; MEDIA="$2"; SCENARIOS="$3"; LIMIT="${4:-240}"; BID=com.mustafanabil.tanzeel; HERE=$(dirname "$0")
python3 "$HERE/server.py" "$MEDIA" 8099 > server.log 2>&1 & SRV=$!
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
DTYPE=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;d=[x for x in json.load(sys.stdin)['devicetypes'] if 'Pro' in x['name'] and 'iPhone' in x['name']];print(sorted(d,key=lambda x:x['name'])[-1]['identifier'])")
UDID=$(xcrun simctl create reliability "$DTYPE" "$RUNTIME"); xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch "$UDID" "$BID" -onboarding.completed YES >/dev/null; sleep 15
FAILED=0
for S in $SCENARIOS; do
  xcrun simctl terminate "$UDID" "$BID" >/dev/null 2>&1; sleep 2
  SUP="$(xcrun simctl get_app_container "$UDID" "$BID" data)/Library/Application Support/Tanzeel"
  rm -f "$SUP/reliability.log" "$SUP/diagnostics.log"
  xcrun simctl launch "$UDID" "$BID" -onboarding.completed YES -AppleLanguages "(en)" ${FOREGROUND:+-ReliabilityForeground YES} -ReliabilityURL "http://127.0.0.1:8099/$S" >/dev/null
  if [ "${BACKGROUND:-}" = 1 ]; then sleep 8; xcrun simctl launch "$UDID" com.apple.Preferences >/dev/null; sleep 45; xcrun simctl launch "$UDID" "$BID" >/dev/null; fi
  for i in $(seq 1 "$LIMIT"); do
    grep -q "state=completed\|state=failed" "$SUP/reliability.log" 2>/dev/null && break; sleep 1
  done
  echo "===== $S"; cp "$SUP/reliability.log" "rel-$(echo "$S" | tr / -).log" 2>/dev/null
  python3 "$HERE/judge.py" "$SUP/reliability.log" "$S" "$MEDIA" || FAILED=1
  echo "--- engine log"; tail -25 "$SUP/diagnostics.log" 2>/dev/null
done
echo "===== server"; head -70 server.log
kill $SRV; exit $FAILED
