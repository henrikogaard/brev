#!/usr/bin/env bash
# Temporary: only used by the Reader stall check workflow. Pauses the simulator's process launcher when the test
# asks for it, so that iOS can't start WebKit's helper processes, and takes process dumps.
# Usage: watch.sh <folder> <device>
set -u
folder="$1" device="$2" launcher="" since=0 done_with=false
say() { echo "$(date +%s) $*" >> "$folder/outside.log"; }
app() { tail -c 3000000 "$folder/app.log" | grep -aE ' START pid=| ALIVE pid=' | tail -1 | sed -E 's/.* pid=([0-9]+).*/\1/'; }
resume() {
  # shellcheck disable=SC2086 # One word per process.
  sudo kill -CONT $launcher
  say "RESUMED $launcher ($1)"
  launcher=""
  rm -f "$folder/paused"
  touch "$folder/resumed"
}
trap '[[ -z "$launcher" ]] || resume "recorder ends"' EXIT
trap 'exit 0' TERM INT

while sleep 0.2; do
  if [[ -e "$folder/pause" ]]; then
    if [[ -z "$launcher" ]] && ! $done_with; then
      launcher="$(pgrep -x launchd_sim | tr '\n' ' ')"
      # shellcheck disable=SC2086
      if [[ -n "$launcher" ]] && sudo kill -STOP $launcher; then
        since=$SECONDS
        say "PAUSED $launcher"
        touch "$folder/paused"
      else
        say "could not pause: ${launcher:-no launcher}"
        launcher="" done_with=true
      fi
    elif [[ -n "$launcher" ]] && ((SECONDS - since > 120)); then
      # The test has stopped. Never leave the simulator paused.
      resume "time is up"
      done_with=true
    fi
  else
    [[ -z "$launcher" ]] || resume "asked"
    done_with=false
  fi

  if [[ -e "$folder/dump-request" ]]; then
    kind="$(cat "$folder/dump-request")"
    rm -f "$folder/dump-request"
    number=1
    while [[ -e "$folder/dump-$kind-$number.txt" ]]; do number=$((number + 1)); done
    if ((number <= 2)); then
      pid="$(app)"
      say "DUMP $kind $number pid=$pid $(tail -1 "$folder/events.log")"
      touch "$folder/dump-$kind-$number.txt"
      sudo spindump "$pid" 2 10 -o "$folder/dump-$kind-$number.txt" > /dev/null 2>&1 &
      xcrun simctl io "$device" screenshot "$folder/$kind-$number.png" > /dev/null 2>&1 &
    fi
  fi

  for file in "$folder"/frozen-*; do
    [[ -e "$file" ]] || continue
    pid="${file##*-}"
    rm -f "$file"
    say "FROZEN pid=$pid"
    kill -9 "$pid"
  done
done
