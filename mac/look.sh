#!/bin/bash
# Opens the app on this Mac, uses it with keyboard and mouse, and takes a picture of each step.
#   mac/look.sh <BitChord.app> <folder for the pictures>
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=$1 out=$2; mkdir -p "$out"
name=$(basename "$app" .app)
tool=$(mktemp -d)/input
swiftc -O "$here/input.swift" -o "$tool" 2>&1 | grep error: ; "$tool"
step=0
shot() { step=$((step + 1)); screencapture -x "$out/$(printf %02d $step)-$1.png"; }
pid() { pgrep -x BitChord | head -1; }
start() { # arguments
  open -n -F "$app" --stdout "$out/output.txt" --stderr "$out/errors.txt" --args -AppleLanguages '(it)' -AppleLocale it_IT "$@"
}
stop() { local p; p=$(pid); [ -n "$p" ] && kill "$p"; sleep 2; }
alive() { local p; p=$(pid); if [ -n "$p" ]; then ps -o rss=,%cpu= -p "$p" | sed "s/^/$1: running, /"; else echo "$1: gone"; fi; }

for probe in margin nudge none; do
  start -macSearch $probe; sleep 20
  "$tool" key 3 cmd; sleep 2; "$tool" type "lucio dalla"; sleep 1; "$tool" key 36; sleep 9; shot probe-$probe
  cp "$out/output.txt" "$out/scroll-$probe.txt"; stop
done
start; sleep 14; "$tool" key 19 cmd; sleep 8; "$tool" click 600 250; sleep 8; shot probe-page; cp "$out/output.txt" "$out/scroll-page.txt"; stop
exit 0
"$tool" key 19 cmd; sleep 6; shot esplora                       # cmd-2
"$tool" click 903 94; sleep 5; shot clic-radio                  # the tab in the middle of the title bar
"$tool" key 18 cmd; sleep 3; shot home                          # cmd-1
"$tool" key 3 cmd; sleep 2; "$tool" type "lucio dalla"; sleep 1; "$tool" key 36; sleep 8; shot cerca; sleep 6; shot cerca-dopo   # cmd-F
"$tool" right 900 460; sleep 2; shot tasto-destro
"$tool" key 53; sleep 2; shot esc-chiude                        # Esc
"$tool" click 900 460; sleep 14; shot brano; alive brano        # the song under it
"$tool" key 49; sleep 2; shot spazio                            # space
"$tool" key 37 cmd; sleep 5; shot player                        # cmd-L
"$tool" key 125 cmd; "$tool" key 125 cmd; "$tool" key 125 cmd; "$tool" key 125 cmd; sleep 2; shot volume
"$tool" key 53; sleep 3; shot player-chiuso
"$tool" key 43 cmd; sleep 4; shot impostazioni                  # cmd-,
"$tool" key 33 cmd; sleep 2; shot indietro                      # cmd-[
"$tool" key 13 cmd; sleep 3; shot finestra-chiusa; alive finestra-chiusa   # cmd-W
open "$app"; sleep 5; shot riaperta
for item in 2 3 4 5 6; do
  osascript -e "tell application \"System Events\" to tell process \"BitChord\" to click menu bar item $item of menu bar 1" 2>&1 | tail -1; sleep 2; shot menu-$item
  "$tool" key 53; sleep 1
done
stop
# Without a graphics card these two end in Metal's own assertion ("Target device architecture is nil").
if system_profiler SPDisplaysDataType | grep -q Metal; then
start -accountOpen library -accountDemo; sleep 15; shot libreria; alive libreria; stop
start -socialDemo replay; sleep 8; open bitchord://replay; sleep 8; shot replay; alive replay; stop
fi

sleep 15 # crash reports are written a little after
cp ~/Library/Logs/DiagnosticReports/*.ips "$out/" 2>/dev/null
find ~/Library/Containers/*/Data/Library/Application\ Support/Logs -name '*.log' -exec cp {} "$out/" \; 2>/dev/null
ls "$out"
