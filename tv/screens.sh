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
# Each part starts from Home with the app just opened, so one part can't lead the next astray. Google's
# keyboard starts again too: closing an app that was typed in leaves it taking the arrows for itself.
fresh() { [ -z "${ime:-}" ] || adb shell am force-stop "$ime"; adb shell am force-stop "$id"; launch; sleep 12; }
# A part that ends outside the app lost its way: the pictures of it are worthless, and nothing is published.
lost=0
part() {
  local front; front=$(adb shell dumpsys window | grep -m1 mCurrentFocus | tr -d '\r'); echo "$1: $front"
  case $front in *"$id"*) ;; *) echo "::error::$1 ended outside the app"; lost=1 ;; esac
}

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
[ "$(adb shell getprop ro.build.version.sdk | tr -d '\r')" -lt 30 ] || ime=$(adb shell settings get secure default_input_method | tr -d '\r' | cut -d/ -f1)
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
down; down; down; shot home-giu; ok; shot tutti-gli-umori 5; down; down; shot tutti-gli-umori-giu; back; shot tutti-gli-umori-indietro 2; part home

# Back leads from any page to Home, as on the phone, so every tab starts from a fresh Home.
steps=
for t in esplora radio libreria cerca; do
  fresh; back; steps="$steps DPAD_RIGHT"; [ "$t" = esplora ] && shot barra
  key $steps DPAD_CENTER; shot "$t" 6; up; shot "$t-su"; down; shot "$t-giu"; ok; shot "$t-ok" 5; back; shot "$t-indietro" 2
done; part sezioni

# A mood opened from the middle of the tiles, and a playlist from there: back finds each of them again.
fresh; back; key DPAD_RIGHT DPAD_CENTER; sleep 5; up; down; key DPAD_RIGHT DPAD_RIGHT; shot umore-scelto; ok; shot umore 5
ok; shot playlist 7; down; down; shot playlist-giu; up; up
# Several of its songs picked from the page's menu, with the buttons beside them.
up; up; key DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT; shot scelta-barra; ok; down; down; down; shot scelta-menu; ok; shot scelta-inizio 3
ok; down; ok; shot scelta-due; key DPAD_RIGHT; shot scelta-pulsanti; up; ok; shot scelta-tutti; key DPAD_LEFT; shot scelta-ritorno; down; back; shot scelta-fine 2
back; shot playlist-indietro 3; back; shot umore-indietro 3; part umore

# AI playlists, from the card in the Library to the page of the keys.
fresh; back; key DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT DPAD_CENTER; sleep 5; up; shot libreria-inizio; down; down; shot libreria-playlist; key DPAD_RIGHT; shot libreria-ai; ok; shot ai 3; ok; shot ai-chiavi 3; ok; shot ai-chiave 2; down; down; shot ai-collega; back; back; shot ai-indietro 2; part ai

# A real search: typed, sent, walked and opened.
fresh; back; key $steps DPAD_CENTER; sleep 3; down; key DPAD_RIGHT; shot cerca-fonti; up; ok; adb shell input text queen; shot cerca-scritto 4
# The arrows type on a keyboard that is on the screen: it goes away first.
adb shell dumpsys input_method | grep -q 'mInputShown=true' && back
down; shot cerca-suggerimenti; up; ok; key ENTER; shot cerca-risultati 8; down; shot cerca-risultati-giu; down; down; shot cerca-risultati-giu-2
hold; shot cerca-menu 2; back; ok; shot cerca-aperto 5; back; shot cerca-indietro 2; part ricerca
# Out to the TV's own Home and in again after typing: the arrows are still the app's.
key HOME; sleep 4; launch; sleep 5; back; up; shot cerca-rientro; ok; shot cerca-rientro-lettore 4

fresh; back; up; shot mini-lettore; ok; shot lettore 4; up; up; up; shot lettore-su; key DPAD_RIGHT DPAD_RIGHT; ok; shot lettore-menu 2; back; key DPAD_DOWN DPAD_DOWN DPAD_DOWN DPAD_DOWN; shot lettore-volume; down; shot lettore-coda; ok; shot lettore-coda-aperta 2; part lettore

# Settings: the main page, then each of its pages, opened from it and left again.
fresh; up; shot profilo; ok; shot impostazioni 4; down; down; down; down
for one in audio riproduzione download locale tema lettore copertine contenuti memoria dati lingua avanzate; do
  down; ok; shot "impostazioni-$one" 2; [ $one != riproduzione ] || { for step in 1 2 3 4 5 6 7 8 9; do down; done; shot impostazioni-riproduzione-giu; }
  back; sleep 1
done; shot impostazioni-indietro; part impostazioni

# The diagnostic log, and its page, found by searching. Switched off, it deletes the log: taken first.
adb shell "cat /sdcard/Android/data/$id/files/log/bitchord*.log" > "$out/bitchord.log" 2>&1; tail -5 "$out/bitchord.log" | cut -c1-300
fresh; up; ok; sleep 4; ok; adb shell input text diagnostic; sleep 2; key ENTER; sleep 1; shot registro-cercato; ok; shot registro 4; ok; shot registro-spento 2; ok; shot registro-riacceso 2; part registro

# What the iPhone has too, switched on by searching for it: the longest mix, the cover's glow, the tinted mini player.
# A row found by searching is pressed right there: a switch turns, the longest mix opens its page.
setting() { fresh; up; ok; sleep 4; ok; adb shell input text "$1"; sleep 2; key ENTER; sleep 1; ok; shot "$2" 2; }
setting automix automix; setting bars durata; setting glow bagliore; setting intero copertina-quadrata; setting 'barra%stint' colorato
fresh; back; up; shot colori-mini-lettore 4; ok; shot colori-lettore 6; part colori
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
exit $lost
