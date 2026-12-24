#!/usr/bin/env bash
# Temporary: only used by the Freeze trial workflow. Samples a frozen app, then stops it.
# Usage: watch.sh <folder>
set -u
while sleep 0.3; do
  for file in "$1"/frozen-*; do
    [[ -e "$file" ]] || continue
    pid="${file##*-}"
    sample "$pid" 2 -mayDie -file "$1/sample-$pid.txt" >/dev/null 2>&1
    rm -f "$file"
    kill -9 "$pid"
  done
done
