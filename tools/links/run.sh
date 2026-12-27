#!/bin/bash
# usage: run.sh <Tanzeel.app>
set -u
ID=com.mustafanabil.tanzeel; HERE=$(dirname "$0")
python3 "$HERE/server.py" 8099 & S=$!; trap 'kill $S' EXIT
D=$(xcrun simctl list devices available -j | python3 -c "import json,sys;print([x['udid'] for r in json.load(sys.stdin)['devices'].values() for x in r if x['name'].startswith('iPhone')][-1])")
xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" -b >/dev/null
for i in 1 2 3; do xcrun simctl install "$D" "$1" && break; sleep 10; done
xcrun simctl launch "$D" $ID -LinkProbe http://127.0.0.1:8099/
DATA=$(xcrun simctl get_app_container "$D" $ID data)
for i in $(seq 60); do sleep 5; L=$(find "$DATA" -name links.log | head -1); [ -n "$L" ] && grep -q FINISHED "$L" && break; done
cat "$L"
python3 - "$L" <<'P'
import sys
got = dict(l.split(" ", 1) for l in open(sys.argv[1]).read().splitlines() if " " in l)
want = {"mail": "opened=1 message=0", "store": "opened=1 message=0"}  # these prove that the probe sees what is opened
want |= {n: "opened=0 message=1" for n in ("install", "upper", "blank", "redirect", "window", "location", "frame", "address")}
bad = {n: got.get(n) for n in want if got.get(n) != want[n]}
print("ALL PASSED" if not bad else f"FAILED {bad}"); sys.exit(bool(bad))
P
