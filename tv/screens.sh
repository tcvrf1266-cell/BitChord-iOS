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
hold() { adb shell input keyevent --longpress KEYCODE_DPAD_CENTER; }
# OK kept down for a second and a half, as a thumb does: the key repeats until it is let go. Only root
# may write to the keyboard, so Google TV doesn't get this one. The picture is taken while it is down.
thumb() {
  local keys; [ "$(adb shell id -u | tr -d '\r')" = 0 ] || return
  keys=$(adb shell getevent -pl 2>/dev/null | awk '/^add device/{d=$4} /KEY_ENTER/{print d; exit}' | tr -d '\r')
  adb shell "getevent -pl $keys" > "$out/keyboard.txt" 2>&1
  adb shell "sendevent $keys 1 28 1; sendevent $keys 0 0 0"; shot "$1-giu" 1.5
  adb shell "sendevent $keys 1 28 0; sendevent $keys 0 0 0"; shot "$1-lasciato" 2
}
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
# Past the first set-up.
shot benvenuto 15; down; down; shot benvenuto-giu; ok
shot home 12
down; down; down; key DPAD_RIGHT; shot home-album
hold; shot menu-tenuto-premuto 2
down; down; shot menu-giu; back; shot menu-chiuso; ok; shot album 7; down; shot album-giu; down; down; shot album-giu-2; back; shot album-indietro 2; part home

# Back leads from any page to Home, as on the phone, so every tab starts from a fresh Home.
steps=
for t in esplora radio libreria cerca; do
  fresh; back; steps="$steps DPAD_RIGHT"; [ "$t" = esplora ] && shot barra
  key $steps DPAD_CENTER; shot "$t" 6; up; shot "$t-su"; down; shot "$t-giu"; ok; shot "$t-ok" 5; back; shot "$t-indietro" 2
done; part sezioni

# A mood opened from the middle of the tiles: back finds that tile again.
fresh; back; key DPAD_RIGHT DPAD_CENTER; sleep 5; up; down; key DPAD_RIGHT DPAD_RIGHT; shot umore-scelto; ok; shot umore 5; back; shot umore-indietro 3; part umore

# The same menu, with the key really held.
fresh; down; down; down; key DPAD_RIGHT; thumb menu-pollice; back; part pollice

# AI playlists, from the card in the Library to the page of the keys.
fresh; back; key DPAD_RIGHT DPAD_RIGHT DPAD_RIGHT DPAD_CENTER; sleep 5; up; shot libreria-inizio; down; down; key DPAD_RIGHT; shot libreria-ai; ok; shot ai 3; ok; shot ai-chiavi 3; ok; shot ai-chiave 2; down; down; shot ai-collega; back; back; shot ai-indietro 2; part ai

# A real search: typed, sent, walked and opened.
fresh; back; key $steps DPAD_CENTER; sleep 3; down; key DPAD_RIGHT; shot cerca-fonti; up; ok; adb shell input text queen; shot cerca-scritto 4
down; shot cerca-suggerimenti; up; ok; key ENTER; shot cerca-risultati 8; down; shot cerca-risultati-giu; down; down; shot cerca-risultati-giu-2
hold; shot cerca-menu 2; back; ok; shot cerca-aperto 5; back; shot cerca-indietro 2; part ricerca

fresh; back; up; shot mini-lettore; ok; shot lettore 4; up; up; up; shot lettore-su; key DPAD_RIGHT DPAD_RIGHT; ok; shot lettore-menu 2; back; key DPAD_DOWN DPAD_DOWN DPAD_DOWN DPAD_DOWN; shot lettore-volume; down; shot lettore-coda; ok; shot lettore-coda-aperta 2; part lettore

fresh; up; shot profilo; ok; shot impostazioni 4; down; down; ok; shot impostazioni-voce 3; down; shot impostazioni-voce-giu; back; shot impostazioni-indietro 2
for i in 1 2 3; do down; down; down; down; down; shot "impostazioni-$i"; done; up; ok; shot impostazioni-voce-2 3; part impostazioni

# The diagnostic log, and its page, found by searching. Switched off, it deletes the log: taken first.
adb shell "cat /sdcard/Android/data/$id/files/log/bitchord*.log" > "$out/bitchord.log" 2>&1; tail -5 "$out/bitchord.log" | cut -c1-300
fresh; up; ok; sleep 4; ok; adb shell input text registro; sleep 2; key ENTER; down; shot registro-cercato; ok; shot registro 4; ok; shot registro-spento 2; ok; shot registro-riacceso 2; part registro
adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$out/ui.xml" >/dev/null 2>&1
adb shell pidof "$id" && echo "still running" || echo "NOT RUNNING"
adb logcat -d > "$out/logcat.txt"
grep -n 'FATAL EXCEPTION' -A 12 "$out/logcat.txt" | head -60
exit 0
