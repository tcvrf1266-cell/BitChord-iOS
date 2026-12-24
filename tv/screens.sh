#!/bin/bash
# Opens an APK in the running emulator, in Italian, drives it with the remote's keys and takes
# pictures of what it shows.
#   tv/screens.sh <apk> <folder for the pictures>
set -uo pipefail
apk=$1; out=$2; id=com.music.bitchord.tv.plus
mkdir -p "$out"
n=10
shot() { sleep "${2:-1}"; adb exec-out screencap -p > "$out/$n-$1.png"; n=$((n + 1)); }
key() { for k in "$@"; do adb shell input keyevent "KEYCODE_$k"; sleep 0.7; done; }
up() { key DPAD_UP; }; down() { key DPAD_DOWN; }; ok() { key DPAD_CENTER; }; back() { key BACK; }
booted() { until [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && adb shell pm path android >/dev/null 2>&1; do sleep 3; done; }
launch() { adb shell monkey -p "$id" -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1; }
# Each part starts from Home with the app just opened, so one part can't lead the next astray.
fresh() { adb shell am force-stop "$id"; launch; sleep 12; }
part() { echo "$1: $(adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r')"; }

booted
# Older images take the language as root; those that refuse root (Google TV) take it per app, below.
if adb root 2>&1 | grep -qv 'cannot run as root'; then
  sleep 3; adb wait-for-device
  adb shell "setprop persist.sys.locale it-IT; setprop sys.boot_completed 0; stop; start"; sleep 5
  booted
fi
sleep 15
adb install -r "$apk" || exit 1
adb shell cmd locale set-app-locales "$id" --user 0 --locales it-IT 2>/dev/null
adb logcat -c
launch
# The first set-up, skipping the sign-in.
shot benvenuto 15; ok; ok; shot accesso; down; ok; shot aspetto
down; ok; shot ascolto; down; down; down; down; ok; shot pronto; ok; ok
shot home 12
down; down; down; shot home-giu
adb shell input keyevent --longpress KEYCODE_DPAD_CENTER; shot menu-tenuto-premuto 2
down; shot menu-giu; back; shot menu-chiuso; down; down; shot home-piu-giu; part home

fresh; down; back; shot barra
for t in esplora radio libreria cerca; do key DPAD_RIGHT DPAD_CENTER; shot "$t" 6; up; up; shot "$t-su"; back; done; part sezioni

fresh; down; back; up; shot mini-lettore; ok; shot lettore 4; down; shot lettore-giu; down; shot lettore-giu-2
key DPAD_RIGHT DPAD_RIGHT; shot lettore-destra; ok; shot lettore-aperto 3; back; shot lettore-indietro; part lettore

fresh; down; down; down; key DPAD_RIGHT DPAD_RIGHT DPAD_CENTER; shot impostazioni 4
down; down; down; shot impostazioni-1; ok; shot impostazioni-voce 3; down; down; shot impostazioni-voce-giu; back
for i in 2 3 4; do down; down; down; down; down; shot "impostazioni-$i"; done; part impostazioni
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$out/ui.xml" >/dev/null 2>&1
adb shell pidof "$id" && echo "still running" || echo "NOT RUNNING"
adb logcat -d > "$out/logcat.txt"
grep -n 'FATAL EXCEPTION' -A 12 "$out/logcat.txt" | head -60
exit 0
