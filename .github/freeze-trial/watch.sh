#!/usr/bin/env bash
# Temporary: only used by the Freeze trial workflow. Records what a frozen app does, then stops it.
# Usage: watch.sh <folder>
set -u
while sleep 0.3; do
  for file in "$1"/frozen-*; do
    [[ -e "$file" ]] || continue
    pid="${file##*-}"
    [[ -e "$1/dump-1.txt" ]] || sudo spindump "$pid" 3 10 -o "$1/dump-1.txt" >/dev/null 2>&1
    rm -f "$file"
    kill -9 "$pid"
  done
done
