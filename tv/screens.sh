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
adb shell monkey -p "$id" -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null
# The first set-up, skipping the sign-in.
shot benvenuto 15; ok; ok; shot accesso; down; ok; shot aspetto
down; ok; shot ascolto; down; down; down; down; ok; shot pronto; ok; ok
shot home 12
down; down; down; shot home-giu; key DPAD_RIGHT DPAD_RIGHT; shot home-destra
adb shell input keyevent --longpress KEYCODE_DPAD_CENTER; shot menu-tenuto-premuto 2
down; shot menu-giu; back; shot menu-chiuso
ok; shot pagina-album 8; down; down; shot album-giu; ok; shot album-suona 10
back; back; shot indietro 2; back; back; shot barra
for t in esplora radio libreria cerca; do key DPAD_RIGHT DPAD_CENTER; shot "$t" 7; back; [ "$t" = cerca ] && back; done
shot dopo-schede 2
for _ in 1 2 3 4 5 6 7 8; do up; done; shot in-alto; key DPAD_RIGHT DPAD_RIGHT; shot profilo; ok; shot impostazioni 4
for i in 1 2 3 4; do down; down; down; shot "impostazioni-$i"; done; ok; shot voce 3
back; back; back; shot fine 2
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$out/ui.xml" >/dev/null 2>&1
adb shell pidof "$id" && echo "still running" || echo "NOT RUNNING"
adb logcat -d > "$out/logcat.txt"
grep -n 'FATAL EXCEPTION' -A 12 "$out/logcat.txt" | head -60
exit 0
