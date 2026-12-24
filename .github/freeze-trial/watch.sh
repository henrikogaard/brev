#!/usr/bin/env bash
# Temporary: only used by the Freeze trial workflow. Changes the simulator's text
# size when the test asks, and samples a frozen app before stopping it.
# Usage: watch.sh <folder> <simulator id>
set -u
folder="$1" device="$2"
while sleep 0.3; do
  if [[ -f "$folder/request-size" ]]; then
    xcrun simctl ui "$device" content_size "$(cat "$folder/request-size")"
    rm -f "$folder/request-size"
  fi
  for file in "$folder"/frozen-*; do
    [[ -e "$file" ]] || continue
    pid="${file##*-}"
    sample "$pid" 2 -mayDie -file "$folder/sample-$pid.txt" >/dev/null 2>&1
    rm -f "$file"
    kill -9 "$pid"
  done
done
