#!/bin/sh
# MinUI Zero entry for BaseOS (pvaibhav/BaseOS) on the Anbernic H700 boards. BaseOS's frontend-session runs
# System/launch_frontend.sh as its generic frontend, from the card root, with its own output in /tmp/generic.log.
# This is the whole hand-off: MinUI.pak/launch.sh is the same launcher our own image runs, and it does the rest.
# This entry ranks above BaseOS's NextUI lane (.system/h700/paks/MinUI.pak/launch.sh found directly), so Zero never
# depends on that lane. Zero ships no MinUI.zip and no .tmp_update for BaseOS: a MinUI.zip at the card root makes
# frontend-session run .tmp_update/h700.sh from it first, whichever entry is picked.
# stderr goes to the card so a launcher that dies before its own log is open still leaves a trace; the previous
# run's copy is kept, since BaseOS starts this again when it exits. A card that went read-only cannot take the
# file, and a failed redirect on exec ends the shell: test with touch first and fall back to /dev/null.
cd "$(dirname "$0")/.." || exit 1
L=.userdata/h700/logs
mkdir -p "$L" 2>/dev/null
[ -f "$L/frontend.txt" ] && mv -f "$L/frontend.txt" "$L/frontend.prev.txt" 2>/dev/null
E="$L/frontend.txt"
touch "$E" 2>/dev/null || E=/dev/null
exec /bin/sh "$PWD/.system/h700/paks/MinUI.pak/launch.sh" 2> "$E"
