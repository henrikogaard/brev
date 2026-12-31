#!/usr/bin/env bash
# Times process launches of isolated-mock test builds to their first Performance
# log lines (#269). With two apps it interleaves them in pairs, alternating which
# goes first. Mock mail only: it refuses any bundle that is not an isolated mock.
#
# usage: scripts/perf/launch-timing.sh --out <new-dir> --runs <n> [--messages <n>]
#          [--settle <seconds>] [--warmup <n>] <label>=<app> [<label>=<app>]
#
# Each app first gets --warmup unrecorded launches (default 1): a new copy's
# first launch also pays for its container and LaunchServices registration.
# Writes <out>/runs.tsv and one log per run under <out>/logs. Summarize with
# scripts/perf/launch_stats.py. Logs hold mock-only Performance lines.
set -euo pipefail

usage() {
  sed -n '6,7p' "$0" | sed 's/^# //' >&2
  exit 2
}

OUT=""
RUNS=""
MESSAGES=10000
SETTLE=8
WARMUP=1
APPS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="${2:-}"; shift 2 ;;
    --runs) RUNS="${2:-}"; shift 2 ;;
    --messages) MESSAGES="${2:-}"; shift 2 ;;
    --settle) SETTLE="${2:-}"; shift 2 ;;
    --warmup) WARMUP="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *=*) APPS+=("$1"); shift ;;
    *) echo "launch-timing: unknown argument: $1" >&2; usage ;;
  esac
done
[[ -n "$OUT" && "$RUNS" =~ ^[1-9][0-9]*$ && "$MESSAGES" =~ ^[0-9]+$ && "$SETTLE" =~ ^[1-9][0-9]*$ && "$WARMUP" =~ ^[0-9]+$ ]] || usage
[[ ${#APPS[@]} -eq 1 || ${#APPS[@]} -eq 2 ]] || usage

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/perf/mock-app.sh
source "$HERE/mock-app.sh"

LABELS=()
EXES=()
BUNDLES=()
for spec in "${APPS[@]}"; do
  label="${spec%%=*}"
  [[ "$label" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "launch-timing: bad label: $label" >&2; exit 2; }
  bundle="$(mock_app_bundle "${spec#*=}")"
  LABELS+=("$label")
  BUNDLES+=("$bundle")
  EXES+=("$(mock_app_executable "$bundle")")
done
if [[ ${#APPS[@]} -eq 2 && "${EXES[0]}" == "${EXES[1]}" ]]; then
  echo "launch-timing: the two apps must be separate copies" >&2
  exit 2
fi

umask 077
mkdir -m 700 "$OUT" || { echo "launch-timing: choose a new output directory" >&2; exit 1; }
mkdir -m 700 "$OUT/logs"
printf 'label\trun\tpair\tpid\tt0\trss_mb\tlog\n' > "$OUT/runs.tsv"

stream_pid=""
app_pid=""
cleanup() {
  [[ -n "$stream_pid" ]] && kill "$stream_pid" 2>/dev/null || true
  [[ -n "$app_pid" ]] && mock_app_stop "$app_pid" || true
}
trap cleanup EXIT

launch_once() {
  local index="$1" run="$2" pair="$3"
  local label="${LABELS[$index]}" bundle="${BUNDLES[$index]}" exe="${EXES[$index]}"
  local log="$OUT/logs/$label-$run.ndjson" before t0 rss
  /usr/bin/log stream --info --style ndjson \
    --predicate "process == \"$(basename "$exe")\" AND category == \"Performance\"" > "$log" 2>/dev/null &
  stream_pid=$!
  sleep 1.5
  before="$(mock_app_pids "$exe")"
  t0="$(python3 -c 'import time; print(f"{time.time():.6f}")')"
  /usr/bin/open -n -g --env BREV_USE_MOCK=1 --env BREV_MOCK_EXTRA_MESSAGES="$MESSAGES" --env BREV_PERF_FIRST_ROW=1 \
    "$bundle" --args -ApplePersistenceIgnoreState YES
  app_pid="$(mock_app_wait_new_pid "$exe" "$before")" || {
    echo "launch-timing: $label run $run did not start" >&2
    exit 1
  }
  sleep "$SETTLE"
  rss="$(ps -o rss= -p "$app_pid" | awk '{printf "%.0f", $1 / 1024}')"
  kill "$stream_pid" 2>/dev/null || true
  wait "$stream_pid" 2>/dev/null || true
  stream_pid=""
  mock_app_stop "$app_pid"
  if [[ "$run" != warmup-* ]]; then
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$run" "$pair" "$app_pid" "$t0" "$rss" "logs/$label-$run.ndjson" >> "$OUT/runs.tsv"
  fi
  app_pid=""
  sleep 2
}

for index in "${!LABELS[@]}"; do
  # macOS seq counts down for `seq 1 0`, so guard the zero case.
  for warm in $(seq 1 "$WARMUP"); do
    [[ "$WARMUP" -gt 0 ]] || break
    launch_once "$index" "warmup-$warm" 0
  done
done
for run in $(seq 1 "$RUNS"); do
  if [[ ${#APPS[@]} -eq 1 ]]; then
    launch_once 0 "$run" "$run"
  elif (( run % 2 == 1 )); then
    launch_once 0 "$run" "$run"
    launch_once 1 "$run" "$run"
  else
    launch_once 1 "$run" "$run"
    launch_once 0 "$run" "$run"
  fi
  echo "launch-timing: run $run of $RUNS done" >&2
done
echo "launch-timing: wrote $OUT/runs.tsv" >&2
