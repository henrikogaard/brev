#!/usr/bin/env bash
# Temporary: only used by the Freeze trial workflow. Records what a frozen or silent app does, then stops it.
# Usage: watch.sh <folder>
set -u
record() { # <pid> <reason>
  {
    echo "== $(date +%s) $2 pid=$1"
    ps -o pid,stat,pri,time,etime,wchan -p "$1"
    ps -M -p "$1" | head -40
    sysctl -n vm.loadavg
  } >> "$folder/outside.log" 2>&1
  count=$(ls "$folder"/dump-*.txt 2>/dev/null | wc -l)
  (( count < 3 )) && sudo spindump "$1" 3 10 -o "$folder/dump-$((count + 1)).txt" >/dev/null 2>&1
  kill -9 "$1"
  sleep 3
  if kill -0 "$1" 2>/dev/null; then echo "kill -9 did not stop it: $(ps -o stat= -p "$1")"; else echo "stopped"; fi >> "$folder/outside.log"
}
folder="$1"
while sleep 0.5; do
  for file in "$folder"/frozen-*; do
    [[ -e "$file" ]] || continue
    rm -f "$file"
    record "${file##*-}" frozen
  done
  # The app writes every three seconds while it works.
  pid="$(tail -c 2000000 "$folder/app.log" | grep -aE ' (START|ALIVE) pid=' | tail -1 | sed 's/.*pid=//')"
  if [[ -n "$pid" && "$pid" != "${done_with:-}" ]] && kill -0 "$pid" 2>/dev/null \
    && (( $(date +%s) - $(stat -f %m "$folder/app.log") > 30 )); then
    done_with="$pid"
    record "$pid" silent
  fi
done
