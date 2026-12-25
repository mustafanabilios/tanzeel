#!/bin/bash
# Pictures of every place Barq shows up in Tanzeel, in every language.
# The simulator itself stays in Arabic, so a screen that follows the phone instead of Tanzeel's own setting shows.
# usage: shots.sh <Tanzeel.app> <out folder> "<languages>" [scale of the waits] [only names matching this]
set -u
APP="$1"; OUT="$2"; LANGS="$3"; SLOW="${4:-1}"; ONLY="${5:-}"; ID=com.mustafanabil.tanzeel
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:[int(p) for p in x['version'].split('.')])[-1]['identifier'])")
DTYPE=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;d=[x['identifier'] for x in json.load(sys.stdin)['devicetypes'] if x['name'].startswith('iPhone 17')];print(d[0])")
D=$(xcrun simctl create shots "$DTYPE" "$RUNTIME"); xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" -b >/dev/null
xcrun simctl status_bar "$D" override --time "9:41" --wifiBars 3 --batteryState charged --batteryLevel 100
xcrun simctl install "$D" "$APP"; mkdir -p "$OUT"
xcrun simctl launch "$D" "$ID" -TanzeelDemo YES >/dev/null; sleep 25
shot() { # language, name, wait, arguments…
  local lang="$1" name="$2" wait="$3"; shift 3
  if [ -n "$ONLY" ] && ! echo "$name" | grep -Eq "$ONLY"; then return; fi
  # The phone is in Arabic, except for the Arabic pictures: there it is in English.
  local phone=ar; [ "$lang" = ar ] && phone=en
  xcrun simctl terminate "$D" "$ID" >/dev/null 2>&1; sleep 0.7
  xcrun simctl launch "$D" "$ID" -TanzeelDemo YES -demoLang "$lang" -AppleLanguages "($phone)" "$@" >/dev/null
  sleep "$(echo "$wait * $SLOW" | bc)"
  xcrun simctl io "$D" screenshot "$OUT/$lang-$name.png" >/dev/null 2>&1 && sips -Z 1100 -s format jpeg "$OUT/$lang-$name.png" --out "$OUT/$lang-$name.jpg" >/dev/null && rm "$OUT/$lang-$name.png"
}
for L in $LANGS; do
  xcrun simctl ui "$D" appearance light
  shot "$L" 01-files 5 -demoScene files -demoNoPro YES
  shot "$L" 02-empty 5 -demoScene barq-empty -demoNoPro YES
  shot "$L" 03-settings 5 -demoScene settings -demoNoPro YES
  shot "$L" 04-whatsnew 8 -demoScene whatsnew
  shot "$L" 05-tour1 6 -demoScene barq-tour -demoPage 0 -demoNoPro YES
  shot "$L" 06-tour2 6 -demoScene barq-tour -demoPage 1 -demoNoPro YES
  shot "$L" 07-tour3 6 -demoScene barq-tour -demoPage 2 -demoNoPro YES
  shot "$L" 08-paywall 6 -demoScene barq-paywall -demoNoPro YES
  shot "$L" 09-home 6 -demoScene barq -demo home
  shot "$L" 10-who 6 -demoScene barq -demo who
  shot "$L" 11-progress 6 -demoScene barq -demo progress
  shot "$L" 12-done 6 -demoScene barq -demo done
  shot "$L" 21-tips 6 -demoScene barq -demo tips
  shot "$L" 22-tips-android 6 -demoScene barq -demo tipsandroid
  shot "$L" 23-sent 6 -demoScene barq -demo sent
  if [ "$L" = ar ] || [ "$L" = en ]; then
    shot "$L" 13-welcome 6 -demoScene barq -demo welcome
    shot "$L" 14-receive 6 -demoScene barq -demo receive
    shot "$L" 15-web 6 -demoScene barq -demo web
    shot "$L" 16-incoming 6 -demoScene barq -demo incoming
    shot "$L" 17-tour3-pro 6 -demoScene barq-tour -demoPage 2
    xcrun simctl ui "$D" appearance dark
    shot "$L" 18-files-dark 5 -demoScene files -demoNoPro YES
    shot "$L" 19-settings-dark 5 -demoScene settings -demoNoPro YES
    shot "$L" 20-home-dark 6 -demoScene barq -demo home
  fi
done
ls "$OUT" | wc -l
# What is written on every screen, for the log.
swiftc -O -o /tmp/readscreens "$(dirname "$0")/readscreens.swift" && /tmp/readscreens "$OUT"
