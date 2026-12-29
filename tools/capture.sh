#!/bin/bash
# Records store screenshots and preview clips from the Debug demo mode.
# usage: capture.sh <Tanzeel.app> <outdir>
set -u
APP="$1"; OUT="$2"; BID=com.mustafanabil.tanzeel
mkdir -p "$OUT"
# A capture set that starts with "pad" (after the language) is taken on a 13-inch iPad.
DEVICE='Pro Max'; case "${CAPTURE_SET#*:}" in pad*) DEVICE='iPad Pro 13';; esac
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c "import json,sys;r=[x for x in json.load(sys.stdin)['runtimes'] if x['platform']=='iOS' and x['isAvailable']];print(sorted(r,key=lambda x:x['version'])[-1]['identifier'])")
DTYPE=$(xcrun simctl list devicetypes -j | python3 -c "import json,sys;d=[x for x in json.load(sys.stdin)['devicetypes'] if sys.argv[1] in x['name']];print(sorted(d,key=lambda x:x['name'])[-1]['identifier'])" "$DEVICE")
echo "runtime $RUNTIME device $DTYPE" | tee "$OUT/device.txt"
UDID=$(xcrun simctl create capture "$DTYPE" "$RUNTIME")
xcrun simctl boot "$UDID"; xcrun simctl bootstatus "$UDID" -b
xcrun simctl ui "$UDID" appearance dark
xcrun simctl status_bar "$UDID" override --time "9:41" --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
xcrun simctl install "$UDID" "$APP"

launch() { # scene lang [extra...]
  local scene=$1 lang=$2; shift 2
  local locale=en_US; [ "$lang" = ar ] && locale=ar_SA
  xcrun simctl terminate "$UDID" "$BID" >/dev/null 2>&1 || true
  sleep 0.6
  xcrun simctl launch "$UDID" "$BID" -TanzeelDemo YES -demoScene "$scene" -demoLang "$lang" \
    -AppleLanguages "($lang)" -AppleLocale "$locale" "$@" >/dev/null
}
# Warm up: the first launch after boot is slow on some runners.
xcrun simctl launch "$UDID" "$BID" -TanzeelDemo YES >/dev/null 2>&1 || true
sleep 25
ONLY="${CAPTURE_SET:-}"
LANGS="ar en"
# "en:<regex>" / "ar:<regex>" captures one language only.
case "$ONLY" in en:*|ar:*) LANGS="${ONLY%%:*}"; ONLY="${ONLY#*:}";; esac
shot() { # name scene lang wait [extra...]
  local name=$1 scene=$2 lang=$3 wait=$4; shift 4
  if [ -n "$ONLY" ] && ! echo "$name" | grep -Eq "$ONLY"; then return; fi
  mkdir -p "$OUT/shots/$lang"
  local try
  for try in 1 2 3; do
    launch "$scene" "$lang" "$@"; sleep "$(echo "$wait * ${CAPTURE_SLOW:-1}" | bc)"
    # A slow simulator can kill or never show the app: check it is running, else try again.
    if xcrun simctl spawn "$UDID" launchctl list 2>/dev/null | grep -q "UIKitApplication:$BID"; then break; fi
    echo "retry $lang/$name ($try)"; sleep 5
  done
  xcrun simctl io "$UDID" screenshot "$OUT/shots/$lang/$name.png" && echo "shot $lang/$name"
}
rec() { # name scene lang seconds [extra...]
  local name=$1 scene=$2 lang=$3 secs=$4; shift 4
  if [ -n "$ONLY" ] && ! echo "$name" | grep -Eq "$ONLY"; then return; fi
  mkdir -p "$OUT/video/$lang"
  xcrun simctl terminate "$UDID" "$BID" >/dev/null 2>&1 || true
  xcrun simctl io "$UDID" recordVideo --codec=h264 --force "$OUT/video/$lang/$name.mov" &
  local pid=$!
  sleep 1.5
  launch "$scene" "$lang" "$@"; sleep "$secs"
  kill -INT $pid; wait $pid 2>/dev/null; echo "video $lang/$name"
}

if [ "$DEVICE" != 'Pro Max' ]; then
  for L in $LANGS; do
    shot pad-7-browser pad-browser $L 8
    shot pad-8-upright pad-transfers $L 8
  done
  bash "$(dirname "$0")/pad/sideways.sh" "$UDID" "$BID"
  for L in $LANGS; do
    shot pad-1-two pad-two $L 9
    shot pad-2-three pad-three $L 9
    shot pad-3-transfers pad-transfers $L 14
    shot pad-4-files pad-files $L 8
    cp "$(dirname "$0")/store-compose/demo-film.mp4" "$(xcrun simctl get_app_container "$UDID" "$BID" data)/Documents/" 2>/dev/null
    shot pad-5-player player $L 12
    shot pad-6-barq barq $L 8 -demo home
  done
  # The simulator draws the picture as the device is built; the composer turns the sideways ones.
  sips -g pixelWidth -g pixelHeight "$OUT"/shots/*/pad-*.png | grep pixel | sort | uniq -c
  ls -R "$OUT"; exit 0
fi
for L in $LANGS; do
  shot 01-onboarding-1 onboarding $L 4
  shot 02-onboarding-2 onboarding $L 4 -demoPage 1
  shot 03-onboarding-3 onboarding $L 4 -demoPage 2
  shot 04-downloads downloads $L 5
  shot 05-browser browser $L 5.2
  shot 06-quality quality $L 8
  shot 07-refresh refresh $L 3.5
  shot 08-settings settings $L 3.5
  shot 09-onboarding-4 onboarding $L 4.5 -demoPage 3
  shot 10-onboarding-5 onboarding $L 4.5 -demoPage 4
  shot 11-paywall-a paywall-a $L 4
  shot 12-paywall-b paywall-b $L 4
  shot 13-unzip unzip $L 2.6
  shot 14-queue queue $L 3.2
  shot 15-files files $L 3.2
  shot 16-unzipped unzipped $L 3.4
  cp "$(dirname "$0")/store-compose/demo-film.mp4" "$(xcrun simctl get_app_container "$UDID" "$BID" data)/Documents/" 2>/dev/null
  shot 17-player player $L 9
  shot 18-whatsnew whatsnew $L 8
  shot 19-turbo settings $L 4 -settings.turbo YES
  shot 20-barq-progress barq $L 9 -demo progress
  shot 21-barq-done barq $L 9 -demo done
  shot 22-barq-home barq $L 7 -demo home
  rec film-onboarding film-onboarding $L 12
  rec film-downloads film-downloads $L 10
  rec film-browser film-browser $L 8
  rec film-quality film-quality $L 13
done
ls -R "$OUT" | head -80
