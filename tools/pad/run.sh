#!/bin/bash
# The iPad layout, drag and drop and several files at once, in simulators. usage: run.sh <Tanzeel.app>
set -u
ID=com.mustafanabil.tanzeel; FAILS=0
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
pick() { xcrun simctl list devicetypes -j | python3 -c "import json,sys,re;d=[x for x in json.load(sys.stdin)['devicetypes'] if re.search(sys.argv[1],x['name'])];print(d[-1]['identifier'] if d else '')" "$1"; }
# PADS: only these device names; SCENES: only these scenes, without the self-test.
IFS='|' read -r -a NAMES <<< "${PADS:-iPad Pro 13|iPad Air 11|iPad mini .A17|iPhone 17 Pro\$}"
for NAME in "${NAMES[@]}"; do
  TYPE=$(pick "$NAME"); [ -z "$TYPE" ] && { echo "no $NAME"; continue; }
  D=$(xcrun simctl create probe "$TYPE" "$RUNTIME") || { echo "cannot make $NAME"; continue; }
  xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" -b >/dev/null
  for i in 1 2 3; do xcrun simctl install "$D" "$1" && break; sleep 10; done
  for LANG_ in en ar; do
    # English upright, Arabic sideways.
    if [ "$LANG_" = ar ]; then case "$NAME" in iPad*) bash "$(dirname "$0")/sideways.sh" "$D" $ID;; esac; fi
    echo "=== $NAME, $LANG_ ($TYPE)"
    DATA=$(xcrun simctl get_app_container "$D" $ID data)
    if [ -z "${SCENES:-}" ]; then
    rm -f "$DATA/Library/Application Support/"*/pad.log
    xcrun simctl launch "$D" $ID -PadProbe YES -barqHasPro YES -onboarding.completed YES -AppleLanguages "($LANG_)" >/dev/null
    L=""; LEFT=""; for i in $(seq 75); do sleep 4; L=$(find "$DATA" -name pad.log | head -1); [ -n "$L" ] && grep -q FINISHED "$L" && break
      # The self-test sends the app to the background once: bring it back.
      [ -n "$L" ] && [ -z "$LEFT" ] && grep -q LEAVING "$L" && { LEFT=1; sleep 4; xcrun simctl launch "$D" $ID >/dev/null; }; done
    [ -n "$L" ] && cat "$L" || echo "FAILED no log"
    [ -n "$L" ] && { grep -q FINISHED "$L" || { echo "FAILED did not finish"; FAILS=1; ls -t ~/Library/Logs/DiagnosticReports 2>/dev/null | head -3; }; grep -q FAILED "$L" && FAILS=1; rm -f "$L"; } || FAILS=1
    xcrun simctl terminate "$D" $ID
    fi
    case "$NAME" in iPad*) ;; *) continue;; esac
    for SCENE in ${SCENES:-pad-two pad-three pad-transfers pad-files player barq settings onboarding paywall-a}; do
      [ "$SCENE" = barq ] && EXTRA="-demo home" || EXTRA=""
      xcrun simctl launch "$D" $ID -TanzeelDemo YES -demoScene $SCENE -demoLang $LANG_ -PadScene YES $EXTRA >/dev/null
      L=""; for i in $(seq 25); do sleep 4; L=$(find "$DATA" -name pad.log | head -1); [ -n "$L" ] && grep -q FINISHED "$L" && break; done
      sleep 3
      if xcrun simctl spawn "$D" launchctl list 2>/dev/null | grep -q "UIKitApplication:$ID" && [ -n "$L" ] && ! grep -q FAILED "$L"; then
        echo "OK scene $SCENE: $(grep -v FINISHED "$L" | tr '\n' ';')"
      else echo "FAILED scene $SCENE: $([ -n "$L" ] && tr '\n' ';' < "$L")"; FAILS=1; fi
      rm -f "$L"; xcrun simctl terminate "$D" $ID
    done
  done
  xcrun simctl delete "$D"
done
[ $FAILS = 0 ] && echo "ALL PASSED"; exit $FAILS
