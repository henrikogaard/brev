#!/usr/bin/env bash
# Temporary: only used by the Reader stall check workflow. Records from outside what the app does when an
# opening gets no result, then lifts the block to see whether the app goes on.
# Usage: watch.sh <folder> <device>
set -u
folder="$1" device="$2" stalls=0 seen=""
say() { echo "$(date +%s) $*" >> "$folder/outside.log"; }
# A command that hangs on a stalled app must not hold up the recorder.
limited() {
  local tries=$(($1 * 5)) job
  shift
  "$@" > /dev/null 2>&1 &
  job=$!
  while ((tries-- > 0)); do
    kill -0 "$job" 2> /dev/null || return 0
    sleep 0.2
  done
  kill -9 "$job" 2> /dev/null
  return 1
}
picture() { limited 20 xcrun simctl io "$device" screenshot "$folder/$1.png" || say "no picture $1"; }
last_line() { tail -1 "$folder/events.log"; }
app() { tail -c 3000000 "$folder/app.log" | grep -aE ' START pid=| ALIVE pid=' | tail -1 | sed -E 's/.* pid=([0-9]+).*/\1/'; }
# Waits some seconds. Succeeds as soon as the test has gone on.
goes_on() {
  for ((second = 0; second < $1; second++)); do
    [[ "$(last_line)" != "$last" ]] && return 0
    sleep 1
  done
  return 1
}

while sleep 1; do
  for file in "$folder"/frozen-*; do
    [[ -e "$file" ]] || continue
    pid="${file##*-}"
    rm -f "$file"
    seen="$(last_line)"
    say "FROZEN pid=$pid"
    picture "loop-$pid"
    kill -9 "$pid"
  done
  last="$(last_line)"
  [[ -n "$last" && "$last" != "$seen" ]] || continue
  case "$last" in
    *" TAP "*) patience=30 ;;
    *" DONE "* | *"GIVING UP"*) continue ;;
    *) patience=150 ;;
  esac
  (($(date +%s) - ${last%%.*} > patience)) || continue
  seen="$last"
  stalls=$((stalls + 1))
  pid="$(app)"
  say "STALL $stalls pid=$pid ${last#* }"
  picture "stall-$stalls-030"
  if ((stalls <= 3)); then sudo spindump "$pid" 3 10 -o "$folder/dump-stall-$stalls.txt" > /dev/null 2>&1 & fi
  if goes_on 30; then say "went on by itself"; continue; fi
  picture "stall-$stalls-060"
  if goes_on 30; then say "went on by itself"; continue; fi
  picture "stall-$stalls-090"
  touch "$folder/release"
  say "block lifted"
  went_on=false
  for pause in 10 20 30; do
    if goes_on "$pause"; then went_on=true; break; fi
    picture "stall-$stalls-lifted-$pause"
  done
  if $went_on; then say "went on after the block was lifted"; continue; fi
  say "still stalled 60 s after the block was lifted. Stopped by the recorder"
  kill -9 "$pid"
done
