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
# Before Android 11 `input --longpress` lets go at once, which is a plain press; there the key is held
# on the emulator's own keyboard, as a finger on the remote does. That takes root.
hold() {
  if [ -n "${keyboard:-}" ]; then
    adb shell "sendevent $keyboard 1 28 1; sendevent $keyboard 0 0 0; sleep 1.2; sendevent $keyboard 1 28 0; sendevent $keyboard 0 0 0"
  else
    adb shell input keyevent --longpress KEYCODE_DPAD_CENTER
  fi
}
booted() { until [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && adb shell pm path android >/dev/null 2>&1; do sleep 3; done; }
launch() { adb shell monkey -p "$id" -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1; }
# Each part starts from Home with the app just opened, so one part can't lead the next astray.
fresh() { adb shell am force-stop "$id"; launch; sleep 12; }
part() { echo "$1: $(adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r')"; }

booted
# Older images take the language as root; those that refuse root (Google TV) take it per app, below.
adb root 2>&1 | grep -v 'cannot run as root'; sleep 3; adb wait-for-device
if [ "$(adb shell id -u | tr -d '\r')" = 0 ]; then
  adb shell "setprop persist.sys.locale it-IT; setprop sys.boot_completed 0; stop; start"; sleep 5
  booted
  [ "$(adb shell getprop ro.build.version.sdk | tr -d '\r')" -ge 30 ] ||
    keyboard=$(adb shell getevent -pl | tr -d '\r' | awk '/^add device/ {d = $NF} /KEY_ENTER/ {print d; exit}')
  echo "keyboard: ${keyboard:-none}"
fi
sleep 15
adb install -r "$apk" || exit 1
adb logcat -c
launch; sleep 15
# Once it is open: the app's very first start puts a language set before it back to the system's.
for try in 1 2 3 4 5; do
  adb shell cmd locale set-app-locales "$id" --user 0 --locales it-IT 2>/dev/null
  adb shell "getprop persist.sys.locale; cmd locale get-app-locales $id --user 0 2>/dev/null" | tee "$out/language.txt" | grep -q it && break
  sleep 5
done; echo "language: $(tr -d '\r' < "$out/language.txt" | tr '\n' ' ')"
# Past the first set-up.
shot benvenuto 10; down; down; shot benvenuto-giu; ok
shot home 12
steps='DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT'
ime() { adb shell settings get secure default_input_method | tr -d '\r' | cut -d/ -f1; }
note() { adb shell "log -t System.out 'TRACE ==== $1'"; echo "$1 $(adb shell dumpsys input_method | grep -E 'mInputShown|mCurMethodId|mCurClient=|inputType=|mShowImeWithHard' | tr -d '\r' | tr -s ' ' | sort -u | tr '\n' ' ')"; }
echo "keyboard app: $(ime)"
walk() { note "$1"; back; up; shot "$1-mini"; ok; shot "$1-lettore" 4; note "$1-fine"; }
fresh; back; key $steps DPAD_CENTER; sleep 3; ok; adb shell input text queen; sleep 4; shot scritto; note scritto; adb shell dumpsys input_method | grep -q "mInputShown=true" && back; key ENTER; sleep 6; down; down; down; ok; sleep 4; shot suona
fresh; walk chiusa
fresh; back; key $steps DPAD_CENTER; sleep 3; ok; adb shell input text queen; sleep 4; shot scritto; note scritto; adb shell dumpsys input_method | grep -q "mInputShown=true" && back; key ENTER; sleep 6; down; down; down; ok; sleep 4; shot suona
key HOME; sleep 4; launch; sleep 5; walk casa
fresh; back; key $steps DPAD_CENTER; sleep 3; ok; adb shell input text queen; sleep 4; shot scritto; note scritto; adb shell dumpsys input_method | grep -q "mInputShown=true" && back; key ENTER; sleep 6; down; down; down; ok; sleep 4; shot suona
adb shell am force-stop "$(ime)"; fresh; walk tastiera-chiusa
adb shell settings put secure show_ime_with_hard_keyboard 1
fresh; back; key $steps DPAD_CENTER; sleep 3; ok; adb shell input text queen; sleep 4; shot scritto; note scritto; adb shell dumpsys input_method | grep -q "mInputShown=true" && back; key ENTER; sleep 6; down; down; down; ok; sleep 4; shot suona
fresh; walk tastiera-vista
fresh; back; key $steps DPAD_CENTER; sleep 3; ok; adb shell input text queen; sleep 4; shot scritto; note scritto; adb shell dumpsys input_method | grep -q "mInputShown=true" && back; key ENTER; sleep 6; down; down; down; ok; sleep 4; shot suona
key HOME; sleep 4; launch; sleep 5; walk tastiera-vista-casa
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$out/ui.xml" >/dev/null 2>&1
adb shell pidof "$id" && echo "still running" || echo "NOT RUNNING"
# Before Android 10 the app has itself compiled straight after an update, then ends (TvCompile): the same APK over itself is one.
if [ "$(adb shell getprop ro.build.version.sdk | tr -d '\r')" -lt 29 ]; then
  launch; sleep 5; key HOME
  adb shell "rm -f /sdcard/Android/data/$id/files/log/*"; adb install -r "$apk"
  for try in $(seq 20); do
    sleep 8; adb shell "cat /sdcard/Android/data/$id/files/log/bitchord*.log" 2>/dev/null | grep 'Startup' | tee "$out/compiled.txt" | grep -q 'compiled now' && break
  done
  cut -c1-250 "$out/compiled.txt"; sleep 8
  echo "still running after it: $(adb shell pidof "$id" | tr -d '\r')"
  adb shell dumpsys package "$id" | grep -A4 'Dexopt state' | head; adb shell dumpsys package "$id" | grep -m2 'compilation_filter\|status='
fi
adb logcat -d > "$out/logcat.txt"
grep -n 'FATAL EXCEPTION' -A 12 "$out/logcat.txt" | head -60
exit 0
