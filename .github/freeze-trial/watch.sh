#!/usr/bin/env bash
# Temporary: only used by the Reader stall check workflow. Pauses the simulator's process launcher when the
# app asks for it, so that iOS can't start WebKit's helper processes.
# Usage: watch.sh <folder>
set -u
folder="$1" launcher="" since=0
say() { echo "$(perl -MTime::HiRes=time -e 'printf "%.1f", time') $*" >> "$folder/outside.log"; }
resume() {
  # shellcheck disable=SC2086 # One word per process.
  sudo kill -CONT $launcher
  say "RESUMED $launcher ($1)"
  launcher=""
  rm -f "$folder/paused"
}
trap '[[ -z "$launcher" ]] || resume "recorder ends"' EXIT
trap 'exit 0' TERM INT

while sleep 0.2; do
  if [[ -e "$folder/pause" && -z "$launcher" ]]; then
    rm -f "$folder/pause"
    launcher="$(pgrep -x launchd_sim | tr '\n' ' ')"
    # shellcheck disable=SC2086
    if [[ -n "$launcher" ]] && sudo kill -STOP $launcher; then
      since=$SECONDS
      say "PAUSED $launcher"
      touch "$folder/paused"
    else
      say "could not pause: ${launcher:-no launcher}"
      launcher=""
    fi
  fi
  if [[ -n "$launcher" ]]; then
    ((SECONDS - since < 25)) || resume "25 s"
  fi

  # A frozen app ends its launch. While processes can't start, wait for them instead.
  for file in "$folder"/frozen-*; do
    [[ -e "$file" && -z "$launcher" ]] || continue
    pid="${file##*-}"
    rm -f "$file"
    say "FROZEN pid=$pid"
    kill -9 "$pid"
  done
done
