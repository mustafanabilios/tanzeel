#!/bin/bash
# Barq inside Tanzeel against the standalone Barq, against another Tanzeel, against the Android engine
# and against a browser. Everything runs in simulators on one Mac.
# usage: interop.sh <scenario> <Tanzeel.app> <Barq.app> <barq checkout>
#   tanzeel-to-tanzeel | barq-to-tanzeel | tanzeel-to-barq   rounds of files, leaving the receiver in between
#   iphone-to-ipad | ipad-to-barq   the same with an iPad on one side
#   myfiles    My Files › Send with Barq, one file and one folder, to the standalone Barq
#   android    pairing, sending and receiving with Barq for Android's own engine (Java)
#   web        the browser page: page, file out, file in
#   gate       without Pro nothing of Barq opens
#   screens    the lightning, the pickers and the moving picture inside Tanzeel
set -uo pipefail
SCENARIO="$1"; TANZEEL="$2"; BARQ="$3"; SRC="$4"
TID=com.mustafanabil.tanzeel; BID=com.mustafanabil.barq
W="$(mktemp -d)"; FAILS=0
T0=$(date +%s)
say() { echo "[$(( $(date +%s) - T0 )) s] $*"; }
# simctl sometimes never returns on a busy machine.
sim() { perl -e 'alarm shift; exec @ARGV' 120 xcrun simctl "$@"; }
put() { # device, app: installs it, and makes sure it is really there
  for try in 1 2 3 4 5; do
    perl -e 'alarm shift; exec @ARGV' 400 xcrun simctl install "$1" "$2" && return 0
    echo "install: try $try did not finish"; sleep 10
  done
  bad "could not install $(basename "$2")"; return 1
}
ok() { echo "OK $*"; }
bad() { echo "FAILED $*"; FAILS=$((FAILS + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
DTYPE=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;d=[x for x in json.load(sys.stdin)['devicetypes'] if 'Pro' in x['name'] and 'iPhone' in x['name']];print(sorted(d,key=lambda x:x['name'])[-1]['identifier'])")
phone() { # name → boots a fresh simulator, prints its id
  local id; id=$(xcrun simctl create "$1" "$DTYPE" "$RUNTIME"); xcrun simctl boot "$id"; perl -e 'alarm shift; exec @ARGV' 600 xcrun simctl bootstatus "$id" -b >/dev/null
  # A fresh simulator keeps itself busy for a while; wait until it calms down.
  for _ in $(seq 9); do [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -lt 40 ] && break; sleep 10; done
  echo "$id"
}
home() { xcrun simctl get_app_container "$1" "$2" data; }
pid() { xcrun simctl spawn "$1" launchctl list 2>/dev/null | awk -v id="UIKitApplication:$2" 'index($0,id){print $1; exit}'; }
ports() { lsof -nP -a -p "$(pid "$1" "$2")" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR>1{n=split($9,a,":"); print a[n]}' | sort -u; }
TARGS=(-onboarding.completed YES -pro.legacyUser YES -barqHasPro YES -AppleLanguages "(en)")
run() { # device, bundle id, arguments…
  local d="$1" id="$2"; shift 2
  sim terminate "$d" "$id" >/dev/null 2>&1
  if [ "$id" = "$TID" ]; then sim launch "$d" "$id" "${TARGS[@]}" "$@" >/dev/null; else sim launch "$d" "$id" "$@" >/dev/null; fi
}
waitfor() { # file, text, seconds
  for _ in $(seq "$3"); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 1; done; return 1
}
begin() { # device, id, role: starts Barq's own two-phone test and waits until it is ready
  local docs; docs="$(home "$1" "$2")/Documents"
  for try in 1 2 3 4; do run "$1" "$2" -auto "$3"; waitfor "$docs/auto.log" ready 60 && return 0; echo "$3: try $try"; done
  bad "$3 never started"; return 1
}
probe_log() { echo "$(home "$P" $TID)/Library/Application Support/barq-probe.log"; }
probe() { # scenario, arguments…: a busy machine sometimes needs a second try
  rm -f "$(probe_log)"
  for try in 1 2 3 4; do
    run "$P" $TID -barqProbe "$@"
    waitfor "$(probe_log)" "scenario $1" 75 && return 0
    echo "try $try: no sign of the app (process: $(pid "$P" $TID)), load $(uptime | sed 's/.*averages*: //')"
  done
  bad "the app never started"; return 1
}
nothing_open() { # after the probe wrote CLOSED
  local open; open="$(ports "$P" $TID | tr '\n' ' ')"
  check "closed: no port is open (found: ${open:-none})" "[ -z \"$open\" ]"
}
finish_probe() { # name
  waitfor "$(probe_log)" CLOSED "${2:-120}" && nothing_open
  waitfor "$(probe_log)" END 120 || bad "$1 did not finish"
  sed "s/^/  $1: /" "$(probe_log)"
  FAILS=$((FAILS + $(grep -c FAILED "$(probe_log)" || true)))
}

two_phones() { # sender app, sender id, receiver app, receiver id
  local R S RD SD FIRST="" ROUNDS="${ROUNDS:-5}" # Barq measures speed with other files after five
  # A small screen: these machines draw without a graphics chip, and Barq 1.2 draws a lot.
  local SMALL; SMALL=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;d=[x['identifier'] for x in json.load(sys.stdin)['devicetypes'] if x['name'].startswith(('iPhone SE (3', 'iPhone 16e', 'iPhone 17e'))];print(d[0] if d else '')")
  DTYPE="${SMALL:-$DTYPE}"
  local PAD; PAD=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;d=[x['identifier'] for x in json.load(sys.stdin)['devicetypes'] if 'iPad mini (A17' in x['name'] or 'iPad Air 11-inch' in x['name']];print(d[-1] if d else '')")
  local PHONE="$DTYPE"
  [ "${IPAD:-}" = receiver ] && DTYPE="$PAD"; R=$(phone receiver); DTYPE="$PHONE"
  [ "${IPAD:-}" = sender ] && DTYPE="$PAD"; S=$(phone sender); DTYPE="$PHONE"
  put "$R" "$3"; put "$S" "$1"
  clang -o "$W/reclaim" "$SRC/interop/c/reclaim.c" 2>/dev/null
  # If the machine is too slow, say how far it got instead of vanishing.
  ( sleep 4200; echo "TOO SLOW, so far:"; cat "$(home "$S" "$2")/Documents/auto.log" "$(home "$R" "$4")/Documents/auto.log"; kill $$ ) & local DOG=$!
  say "phones are up"
  for _ in $(seq 60); do [ "$(sysctl -n vm.loadavg | awk '{print int($2)}')" -lt 60 ] && break; sleep 10; done
  say "begins with a load of $(sysctl -n vm.loadavg)"
  begin "$R" "$4" receive || return
  say "receiver ready"
  # The Mac sees what the simulator announces to phones nearby.
  dns-sd -B _barq._tcp local > "$W/bonjour" 2>&1 & local B=$!; sleep 8; kill $B; wait $B 2>/dev/null
  check "it announces itself as _barq._tcp" "grep -q 'Add.*_barq._tcp.*Barq-' '$W/bonjour'"
  begin "$S" "$2" send || return
  say "sender ready"
  RD="$(home "$R" "$4")/Documents"; SD="$(home "$S" "$2")/Documents"
  for round in $(seq $ROUNDS); do
    local RP PORT; RP=$(pid "$R" "$4"); PORT=$(ports "$R" "$4" | grep -x 47810 || ports "$R" "$4" | head -1)
    say "round $round: the receiver listens on ${PORT:-nothing}"
    [ "$round" = 1 ] && check "it listens on Barq's fixed port 47810" "[ \"$PORT\" = 47810 ]"
    FIRST="${FIRST:-$PORT}"; echo "$FIRST" > "$SD/go.tmp"; mv "$SD/go.tmp" "$SD/go$round"
    waitfor "$SD/auto.log" "round $round " 120
    if [ "$round" -ne "$ROUNDS" ]; then
      # Leave for another app, as when looking at what arrived, then come back. `reclaim` closes the
      # sockets the way iOS does to an app that was away for a while.
      sim launch "$R" com.apple.Preferences >/dev/null; sleep 1
      [ -n "$RP" ] && [ -x "$W/reclaim" ] && sudo -n "$W/reclaim" "$RP"
      sleep $((round * 4)); sim launch "$R" "$4" >/dev/null; sleep 2
    fi
  done
  kill $DOG 2>/dev/null
  sed 's/^/  sender: /' "$SD/auto.log"; sed 's/^/  receiver: /' "$RD/auto.log"
  if [ "$(grep -c ' OK ' "$SD/auto.log")" != "$ROUNDS" ]; then
    # What each side saw, and moments when a phone could not draw.
    for side in "$S $2 sender" "$R $4 receiver"; do
      set -- $side "$@"; local H; H="$(home "$1" "$2")"
      echo "== $3: connections.log"; tail -60 "$H/Library/Caches/connections.log" 2>/dev/null
      echo "== $3: motion.log"; tail -40 "$H/Documents/motion.log" 2>/dev/null
      shift 3
    done
  fi
  check "$ROUNDS of $ROUNDS sends arrived" "[ $(grep -c ' OK ' "$SD/auto.log") = $ROUNDS ]"
  python3 - "$RD/Received" $ROUNDS <<'PY' || FAILS=$((FAILS + 1))
import pathlib, sys
folder, rounds, wrong = pathlib.Path(sys.argv[1]), int(sys.argv[2]), 0
for r in range(1, rounds + 1):
    for i, size in enumerate([30_000_000, 1_200_000, 0, 77]):
        f = folder / f"report {r}-{i}.pdf"
        if not f.exists() or f.read_bytes() != bytes([r & 255]) * size:
            wrong += 1; print("FAILED wrong or missing:", f.name)
print("OK every file is byte for byte the same" if not wrong else "FAILED files differ")
sys.exit(1 if wrong else 0)
PY
}

case "$SCENARIO" in
tanzeel-to-tanzeel) two_phones "$TANZEEL" $TID "$TANZEEL" $TID;;
barq-to-tanzeel) two_phones "$BARQ" $BID "$TANZEEL" $TID;;
iphone-to-ipad) IPAD=receiver; two_phones "$TANZEEL" $TID "$TANZEEL" $TID;;
ipad-to-barq) IPAD=sender; two_phones "$TANZEEL" $TID "$BARQ" $BID;;
tanzeel-to-barq) two_phones "$TANZEEL" $TID "$BARQ" $BID;;
gate)
  P=$(phone tanzeel); put "$P" "$TANZEEL"
  TARGS=(-onboarding.completed YES -pro.legacyUser YES -AppleLanguages "(en)")
  probe gate && waitfor "$(probe_log)" END 90 || bad "gate did not finish"
  sed 's/^/  /' "$(probe_log)"; FAILS=$((FAILS + $(grep -c FAILED "$(probe_log)")));;
screens)
  P=$(phone tanzeel); put "$P" "$TANZEEL"
  probe screens && finish_probe screens 180;;
myfiles)
  P=$(phone tanzeel); R=$(phone receiver)
  put "$P" "$TANZEEL"; put "$R" "$BARQ"
  D="$(home "$P" $TID)/Documents"; mkdir -p "$D/Trip photos/Day 1"
  dd if=/dev/urandom of="$D/محاضرة 1.mp4" bs=1048576 count=60 2>/dev/null
  for i in 1 2 3; do dd if=/dev/urandom of="$D/Trip photos/Day 1/IMG_$i.jpg" bs=1024 count=$((900 * i)) 2>/dev/null; done
  cp -R "$D" "$W/before"
  begin "$R" $BID receive
  RD="$(home "$R" $BID)/Documents/Received"
  for item in "محاضرة 1.mp4" "Trip photos"; do
    PORT=$(ports "$R" $BID | head -1); echo "sending: $item (to port ${PORT:-none})"
    probe send -barqItem "$item" -barqPort "${PORT:-1}" && finish_probe "$item"
    # Barq's test stays on Done until the app is left and opened again.
    sim launch "$R" com.apple.Preferences >/dev/null; sleep 2; sim launch "$R" $BID >/dev/null; sleep 3
  done
  ls -la "$RD"
  check "the file arrived identical" "cmp '$RD/محاضرة 1.mp4' '$W/before/محاضرة 1.mp4'"
  mkdir "$W/unzipped"; ditto -x -k "$RD/Trip photos.zip" "$W/unzipped"
  check "the folder arrived as a zip with the same photos" "diff -r '$W/unzipped/Trip photos' '$W/before/Trip photos'"
  check "the originals are untouched" "cmp '$D/محاضرة 1.mp4' '$W/before/محاضرة 1.mp4' && diff -r '$D/Trip photos' '$W/before/Trip photos'";;
android)
  P=$(phone tanzeel); put "$P" "$TANZEEL"
  D="$(home "$P" $TID)/Documents"; mkdir -p "$D" "$W/classes" "$W/back"
  dd if=/dev/urandom of="$D/to android.mov" bs=1048576 count=80 2>/dev/null
  dd if=/dev/urandom of="$W/back/صورة.jpg" bs=1000 count=3457 2>/dev/null
  dd if=/dev/urandom of="$W/back/clip.mp4" bs=1048576 count=70 2>/dev/null
  dd if=/dev/urandom of="$W/back/doc.pdf" bs=1000 count=800 2>/dev/null; : > "$W/back/empty.txt"
  export LC_ALL=en_US.UTF-8
  javac -d "$W/classes" "$SRC"/android/app/src/main/java/com/mustafanabil/barq/engine/*.java $(find "$SRC/interop/java" -name '*.java')
  java -Dsun.jnu.encoding=UTF-8 -Dfile.encoding=UTF-8 -cp "$W/classes" Peer serve 47811 "$W/got" "$W/back" > "$W/java.log" 2>&1 &
  sleep 2
  probe android -barqItem "to android.mov" -barqCode "barq://l?s=&p=&a=127.0.0.1&o=47811&k=interop-token&n=Android"
  finish_probe android 180
  cat "$W/java.log"; ls -la "$D/Received"
  check "the Android got the file identical" "cmp '$W/got/to android.mov' '$D/to android.mov'"
  check "its files are in My Files › Received, photos and videos too" "diff -r '$W/back' '$D/Received'";;
web)
  P=$(phone tanzeel); put "$P" "$TANZEEL"
  D="$(home "$P" $TID)/Documents"; mkdir -p "$D"
  dd if=/dev/urandom of="$D/to browser.bin" bs=1048576 count=50 2>/dev/null
  dd if=/dev/urandom of="$W/up.mov" bs=1048576 count=40 2>/dev/null
  probe web -barqItem "to browser.bin" || exit 1
  waitfor "$(probe_log)" "URL http" 90; U=$(awk '/URL/{print $3}' "$(probe_log)")
  KEY="${U##*k=}"; BASE="http://127.0.0.1:$(echo "$U" | sed -E 's#.*:([0-9]+)/.*#\1#')"; Q="k=$KEY&c=ci"; echo "page: $U"
  curl -s "$BASE/?k=$KEY" > "$W/page.html"
  check "the page opens" "grep -q '<title>Barq</title>' '$W/page.html'"
  check "no link to Android software on it" "! grep -qiE 'github|apk|android.html|getApp' '$W/page.html'"
  check "a wrong key gets nothing" "[ \"$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/state?k=wrong&c=ci")\" = 403 ]"
  curl -s "$BASE/api/state?$Q" >/dev/null; waitfor "$(probe_log)" "allowed the browser" 20; sleep 1
  ID=$(curl -s "$BASE/api/state?$Q" | python3 -c "import json,sys;print(json.load(sys.stdin)['files'][0]['id'])")
  curl -s -o "$W/dl" "$BASE/api/file/$ID?$Q"; check "file out is identical" "cmp '$W/dl' '$D/to browser.bin'"
  SIZE=$(stat -f %z "$W/up.mov")
  UP=$(curl -s -X POST "$BASE/api/upload?$Q" -d "{\"files\":[{\"name\":\"up.mov\",\"size\":$SIZE}]}" | python3 -c "import json,sys;print(json.load(sys.stdin)['ids'][0])")
  curl -s -X PUT -H 'Expect:' -o /dev/null -T "$W/up.mov" "$BASE/api/upload/$UP?$Q&offset=0"
  curl -s -X POST "$BASE/api/upload/$UP/done?$Q" >/dev/null
  finish_probe web 90
  check "file in is in My Files › Received, identical" "cmp '$D/Received/up.mov' '$W/up.mov'"
  check "the server is gone" "! curl -s -m 3 '$BASE/?k=$KEY' >/dev/null";;
*) echo "unknown scenario"; exit 2;;
esac
for f in $(ls -t ~/Library/Logs/DiagnosticReports/{Tanzeel,Barq}*.ips 2>/dev/null | head -2); do bad "crash $f"; python3 "$(dirname "$0")/../reliability/crash.py" "$f"; done
echo "load: $(uptime)"
if [ "$FAILS" = 0 ]; then echo "===== $SCENARIO PASSED"; else echo "===== $SCENARIO: $FAILS problem(s)"; exit 1; fi
