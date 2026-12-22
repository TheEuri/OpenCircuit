#!/bin/bash
# Fork-only: simulator screenshots of the demo screens listed in fork_screens.txt.
# usage: fork_screens.sh <simulator udid> <OpenCircuit.app> <output dir>
# Each line of the list: name | appearance (light, dark) | text size | language | launch arguments
set -uo pipefail
UDID="$1"; APP="$2"; OUT="$3"; HERE="$(cd "$(dirname "$0")" && pwd)"
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
mkdir -p "$OUT"
# simctl can hang on a tired simulator, and the job would wait with it: every call gets a limit in seconds.
sim() { local limit="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$limit" xcrun simctl "$@"; }
# Cold iOS 26 simulators on Intel runners take 5-7 min to finish first boot and start installd.
# Do not pass -b to bootstatus: fork_simulator.sh already triggers boot in the background, and -b fails with code 405 once Booted.
echo "$(date -u +%H:%M:%S) booting $UDID"
sim 120 boot "$UDID" 2>/dev/null || true
sim 600 bootstatus "$UDID" || exit 1
echo "$(date -u +%H:%M:%S) installing app"
sim 600 install "$UDID" "$APP" || { sleep 20; sim 600 install "$UDID" "$APP" || exit 1; }
echo "$(date -u +%H:%M:%S) status bar and warm-up"
sim 60 status_bar "$UDID" override --time "22:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4 >/dev/null 2>&1
# The first launch after an install shows the splash for longer than the wait below.
sim 120 launch "$UDID" "$BUNDLE" -OCDemoData YES -onboarding.completed.v2 YES >/dev/null 2>&1; sleep "${FIRST_WAIT:-25}"
# SHOT_PART=1/2 takes every second one, 2/2 the others.
PART="${SHOT_PART:-1/1}"
grep -vE '^\s*(#|$)' "$HERE/fork_screens.txt" | awk -v part="${PART%/*}" -v parts="${PART#*/}" '(NR - 1) % parts == part - 1' |
while IFS='|' read -r name look size lang args; do
  name=$(echo "$name" | xargs); look=$(echo "$look" | xargs); size=$(echo "$size" | xargs); lang=$(echo "$lang" | xargs)
  sim 60 ui "$UDID" appearance "$look" >/dev/null 2>&1
  sim 60 ui "$UDID" content_size "$size" >/dev/null 2>&1
  # shellcheck disable=SC2086
  sim 60 launch --terminate-running-process "$UDID" "$BUNDLE" -OCDemoData YES -onboarding.completed.v2 YES -device.activeChoice.v1 helioStrap $args -AppleLanguages "($lang)" -AppleLocale "${lang/-/_}" </dev/null >/dev/null 2>"$OUT/$name.err"
  sleep "${SHOT_WAIT:-5}"
  if sim 60 io "$UDID" screenshot --type=png "$OUT/$name.png" </dev/null >/dev/null 2>&1; then echo "ok   $name"; else echo "FAIL $name"; fi
  [ -s "$OUT/$name.err" ] || rm -f "$OUT/$name.err"
done
sim 60 ui "$UDID" appearance light >/dev/null 2>&1; sim 60 ui "$UDID" content_size large >/dev/null 2>&1
ls -1 "$OUT" | wc -l
