#!/bin/bash
# usage: run.sh <Tanzeel.app> <media folder> <scenario/target[#mode]> <limit seconds>
# modes: bg     leave the app for 40 s mid-transfer, then come back
#        kill   close the app mid-transfer (as iOS does), open it 25 s later
#        pro    Pro, 8 connections       turbo  Pro with Turbo       play  watch while it arrives
#        two    two files together, with Turbo
#        mergekill  close the app while it joins the parts, open it again
#        limit=<KB/s>, limitbg=<KB/s>, limitkill=<KB/s>  with a speed limit; leave / close the app
#        full   the phone runs out of space while the parts are joined, then has room again
#        refresh=<scenario>  at 40 %, continue from the same file on that scenario's link
set -u
APP="$1"; MEDIA="$2"; FULL="$3"; LIMIT="${4:-240}"; BID=com.mustafanabil.tanzeel; HERE=$(dirname "$0")
S="${FULL%%#*}"; MODE=""; [ "$FULL" != "$S" ] && MODE="${FULL##*#}"
python3 "$HERE/server.py" "$MEDIA" 8099 > server.log 2>&1 & SRV=$!
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
DTYPE=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;d=[x for x in json.load(sys.stdin)['devicetypes'] if ('iPad Pro 13' in x['name'] if '${DEVICE:-}' == 'ipad' else 'Pro' in x['name'] and 'iPhone' in x['name'])];print(sorted(d,key=lambda x:x['name'])[-1]['identifier'])")
UDID=$(xcrun simctl create reliability "$DTYPE" "$RUNTIME"); xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b >/dev/null
# A fresh simulator keeps itself busy for a while; wait until it calms down.
for _ in $(seq 24); do [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -lt 40 ] && break; sleep 10; done
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch "$UDID" "$BID" -onboarding.completed YES >/dev/null; sleep 15
xcrun simctl terminate "$UDID" "$BID" >/dev/null 2>&1; sleep 2
SUP="$(xcrun simctl get_app_container "$UDID" "$BID" data)/Library/Application Support/Tanzeel"
rm -f "$SUP/reliability.log" "$SUP/diagnostics.log"
ARGS=(-onboarding.completed YES -AppleLanguages "(en)" -ReliabilityURL "http://127.0.0.1:8099/$S")
[ -n "${FOREGROUND:-}" ] && ARGS+=(-ReliabilityForeground YES)
case "$MODE" in
  pro) ARGS+=(-pro.unlocked YES);;
  turbo) ARGS+=(-pro.unlocked YES -settings.turbo YES);;
  play) ARGS+=(-ReliabilityPlay YES);;
  two) ARGS+=(-pro.unlocked YES -settings.turbo YES -ReliabilityTwo YES);;
  mergekill) ARGS+=(-ReliabilitySlowMerge 0.8);;
  full) ARGS+=(-ReliabilityDiskFull 5);;
  limit=*|limitbg=*|limitkill=*) ARGS+=(-pro.unlocked YES -settings.speedLimit "$(( ${MODE#*=} * 1024 ))");;
  refresh=*) ARGS+=(-ReliabilityRefresh "http://127.0.0.1:8099/${MODE#refresh=}/file.bin");;
esac
xcrun simctl launch "$UDID" "$BID" "${ARGS[@]}" >/dev/null
reached() { python3 - "$SUP/reliability.log" "$1" <<'PY'
import re,sys
try: v=[float(x) for x in re.findall(r"percent=([\d.]+)", open(sys.argv[1]).read())]
except OSError: v=[]
sys.exit(0 if v and v[-1] >= float(sys.argv[2]) else 1)
PY
}
LEAVE="$MODE"; case "$MODE" in limitbg=*) LEAVE=bg;; limitkill=*) LEAVE=kill;; esac
if [ "$LEAVE" = bg ] || [ "$LEAVE" = kill ]; then
  for i in $(seq 1 120); do reached 25 && break; sleep 1; done
  echo "AWAY" >> "$SUP/reliability.log"; echo "=== AWAY ($MODE)" >> server.log
  if [ "$LEAVE" = bg ]; then xcrun simctl launch "$UDID" com.apple.Preferences >/dev/null; sleep 40; echo "=== BACK" >> server.log; echo "BACK" >> "$SUP/reliability.log"; xcrun simctl launch "$UDID" "$BID" >/dev/null
  else
    pid() { pgrep -f "Tanzeel.app/Tanzeel" | tr '\n' ' '; }
    echo "pid before: $(pid)" | tee -a kill.log
    pkill -9 -f "Tanzeel.app/Tanzeel"; sleep 2
    echo "pid after kill -9: [$(pid)]" | tee -a kill.log
    sleep 25; echo "pid after 25 s: [$(pid)]" | tee -a kill.log
    echo "=== BACK" >> server.log; echo "BACK" >> "$SUP/reliability.log"
    xcrun simctl launch "$UDID" "$BID" "${ARGS[@]}" -ReliabilityContinue YES 2>&1 | tee -a kill.log
    sleep 15; echo "pid 15 s after opening: [$(pid)]" | tee -a kill.log
  fi
fi
if [ "$MODE" = mergekill ]; then
  for i in $(seq 1 240); do grep -q "note=Merging" "$SUP/reliability.log" && break; sleep 0.5; done
  sleep 4; pkill -9 -f "Tanzeel.app/Tanzeel"; sleep 2; curl -s http://127.0.0.1:8099/mark >/dev/null
  echo "=== KILLED WHILE JOINING" >> server.log; echo "AWAY" >> "$SUP/reliability.log"; echo "BACK" >> "$SUP/reliability.log"
  ls -la "$SUP/Staging" "$SUP/Staging/"*/ | head -20
  xcrun simctl launch "$UDID" "$BID" "${ARGS[@]}" -ReliabilitySlowMerge 0 -ReliabilityContinue YES >/dev/null
fi
if [ "$MODE" = play ]; then sleep 45; fi
END="state=completed\|state=failed"; [ "$MODE" = full ] && END="state=completed\|GAVE UP"
[ "$MODE" = two ] && END="ALL DONE"
for i in $(seq 1 "$LIMIT"); do
  grep -q "$END" "$SUP/reliability.log" 2>/dev/null && break; sleep 1
done
curl -s http://127.0.0.1:8099/stats > stats.json
echo "===== $FULL"; cp "$SUP/reliability.log" rel.log 2>/dev/null
python3 "$HERE/judge.py" "$SUP/reliability.log" "$S" "$MEDIA" "$MODE"; CODE=$?
[ "$MODE" = play ] && grep -E "PLAY|OPENED|CLOSED" "$SUP/reliability.log" | awk 'NR%4==1' | head -40
if [ "$LEAVE" = kill ]; then cat kill.log; grep -n -A3 "AWAY\|BACK\|RELAUNCHED" "$SUP/reliability.log" | cut -c1-140 | head -20
  for f in $(ls -t ~/Library/Logs/DiagnosticReports/Tanzeel*.ips 2>/dev/null | head -2); do echo "CRASH $f"; python3 "$HERE/crash.py" "$f"; done; fi
echo "--- progress"; grep -E "percent=" "$SUP/reliability.log" | awk 'NR%4==1' | sed 's/ lane=.*note=/ note=/; s/ error=.*//' | cut -c1-110 | head -60
echo "load: $(uptime)"
echo "--- engine log"; tail -45 "$SUP/diagnostics.log" 2>/dev/null
echo "===== server"; head -90 server.log
kill $SRV; exit $CODE
