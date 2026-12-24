#!/bin/bash
# Opens an APK in the running emulator, in Italian, and takes pictures of the main screens.
#   tv/screens.sh <apk> <folder for the pictures>
set -uo pipefail
apk=$1; out=$2; id=com.music.bitchord.tv.plus
mkdir -p "$out"
shot() { sleep "${2:-3}"; adb exec-out screencap -p > "$out/$1.png"; }
key() { for k in "$@"; do adb shell input keyevent "$k"; sleep 1; done; }
# Older images take the language as root; those that refuse root (Google TV) take it per app, below.
if adb root 2>&1 | grep -qv 'cannot run as root'; then
  sleep 3; adb wait-for-device
  adb shell "setprop persist.sys.locale it-IT; stop; start"; sleep 5
fi
until [ "$(adb shell getprop sys.boot_completed | tr -d '\r')" = 1 ] && adb shell pm path android >/dev/null 2>&1; do sleep 3; done
sleep 15
adb install -r "$apk" || exit 1
adb shell cmd locale set-app-locales "$id" --user 0 --locales it-IT 2>/dev/null
adb logcat -c
adb shell monkey -p "$id" -c android.intent.category.LEANBACK_LAUNCHER 1
shot 01-benvenuto 15
key KEYCODE_DPAD_CENTER; shot 02-accesso
key KEYCODE_DPAD_DOWN KEYCODE_DPAD_CENTER; shot 03-aspetto
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$out/03.xml" >/dev/null 2>&1
for n in 04 05 06; do key KEYCODE_DPAD_DOWN KEYCODE_DPAD_DOWN KEYCODE_DPAD_DOWN KEYCODE_DPAD_DOWN KEYCODE_DPAD_DOWN KEYCODE_DPAD_DOWN KEYCODE_DPAD_CENTER; shot "$n"; done
shot 07-home 12
# Experiment: the phone app's own interface on the TV.
if adb shell am start -n "$id/com.music.bitchord.PhoneLookActivity" 2>&1 | grep -qv Error; then
  shot 20-telefono 20
  for n in 21 22 23 24; do key KEYCODE_DPAD_DOWN; shot "$n-giu" 1; done
  for n in 31 32; do key KEYCODE_DPAD_RIGHT; shot "$n-destra" 1; done
  key KEYCODE_DPAD_CENTER; shot 40-ok 10
  key KEYCODE_BACK; shot 41-indietro 2
  for n in 42 43 44 45 46 47 48; do key KEYCODE_DPAD_DOWN KEYCODE_DPAD_DOWN KEYCODE_DPAD_DOWN; shot "$n-giu" 1; done
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$out/40.xml" >/dev/null 2>&1
fi
adb shell pidof "$id" && echo "still running" || echo "NOT RUNNING"
adb logcat -d > "$out/logcat.txt"
grep -n 'FATAL EXCEPTION' -A 12 "$out/logcat.txt" | head -60
exit 0
