#!/usr/bin/env bash
# Scroll proxy for hosts whose Animation Hitches tables stay empty (#269).
# Launches an isolated-mock test build, attaches Time Profiler, wheel-scrolls
# the message list down and up through cua-driver, then exports the samples for
# `scripts/perf/time_profile.py runs`. Busy runs are a proxy, not frame times.
#
# usage: scripts/perf/scroll-proxy.sh --out <new-dir> [--messages <n>] [--steps <n>]
#          [--notches <n>] [--point <x>,<y>] <app>
#
# --point is in window-local screenshot coordinates over the message list.
# Needs cua-driver (CUA_DRIVER, CUA_DRIVER_SOCKET) and a logged-in desktop.
set -euo pipefail

usage() {
  sed -n '7,8p' "$0" | sed 's/^# //' >&2
  exit 2
}

OUT=""
MESSAGES=10000
STEPS=50
NOTCHES=6
POINT="330,420"
APP=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="${2:-}"; shift 2 ;;
    --messages) MESSAGES="${2:-}"; shift 2 ;;
    --steps) STEPS="${2:-}"; shift 2 ;;
    --notches) NOTCHES="${2:-}"; shift 2 ;;
    --point) POINT="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "scroll-proxy: unknown argument: $1" >&2; usage ;;
    *) APP="$1"; shift ;;
  esac
done
[[ -n "$OUT" && -n "$APP" && "$MESSAGES" =~ ^[0-9]+$ && "$STEPS" =~ ^[1-9][0-9]*$ \
  && "$NOTCHES" =~ ^[1-9][0-9]*$ && "$POINT" =~ ^[0-9]+,[0-9]+$ ]] || usage
X="${POINT%,*}"
Y="${POINT#*,}"

DRIVER="${CUA_DRIVER:-/Applications/Cua Spaces.app/Contents/Helpers/cua-driver}"
SOCKET="${CUA_DRIVER_SOCKET:-$HOME/.cua/run/cua-driver.sock}"
[[ -x "$DRIVER" && -S "$SOCKET" ]] || { echo "scroll-proxy: cua-driver or its socket is missing" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/perf/mock-app.sh
source "$HERE/mock-app.sh"
BUNDLE="$(mock_app_bundle "$APP")"
EXE="$(mock_app_executable "$BUNDLE")"

umask 077
mkdir -m 700 "$OUT" || { echo "scroll-proxy: choose a new output directory" >&2; exit 1; }
app_pid=""
tracer_pid=""
# An ended cua-driver session name cannot be reused, so each run gets its own.
SESSION="brevperf-$(date +%s)-$$"
cleanup() {
  [[ -n "$tracer_pid" ]] && kill -INT "$tracer_pid" 2>/dev/null || true
  [[ -n "$app_pid" ]] && mock_app_stop "$app_pid" || true
  "$DRIVER" call --socket "$SOCKET" end_session "{\"session\":\"$SESSION\"}" > /dev/null 2>&1 || true
}
trap cleanup EXIT

before="$(mock_app_pids "$EXE")"
/usr/bin/open -n --env BREV_USE_MOCK=1 --env BREV_MOCK_EXTRA_MESSAGES="$MESSAGES" \
  "$BUNDLE" --args -ApplePersistenceIgnoreState YES
app_pid="$(mock_app_wait_new_pid "$EXE" "$before")" || { echo "scroll-proxy: app did not start" >&2; exit 1; }
sleep 8

driver() {
  "$DRIVER" call --socket "$SOCKET" "$@"
}
window_id="$(driver list_windows "{\"pid\":$app_pid}" | python3 -c '
import json, sys
windows = [w for w in json.load(sys.stdin)["windows"] if w.get("is_on_screen")]
print(windows[0]["window_id"] if windows else "")')"
[[ -n "$window_id" ]] || { echo "scroll-proxy: no on-screen window" >&2; exit 1; }
# A named session keeps the screenshot context that scroll coordinates refer to.
driver start_session "{\"session\":\"$SESSION\"}" > /dev/null
driver get_window_state "{\"pid\":$app_pid,\"window_id\":$window_id,\"session\":\"$SESSION\",\"include_accessibility_tree\":false}" > /dev/null

xcrun xctrace record --quiet --template 'Time Profiler' --attach "$app_pid" \
  --time-limit 60s --output "$OUT/scroll.trace" > "$OUT/record.log" 2>&1 &
tracer_pid=$!
sleep 4
failures=0
for direction in down up; do
  for _ in $(seq 1 "$STEPS"); do
    reply="$(driver scroll "{\"pid\":$app_pid,\"window_id\":$window_id,\"session\":\"$SESSION\",\"x\":$X,\"y\":$Y,\"direction\":\"$direction\",\"amount\":$NOTCHES,\"post_action_wait\":\"none\"}" || true)"
    [[ "$reply" == *'"delivery"'* ]] || failures=$((failures + 1))
  done
done
sleep 2
kill -INT "$tracer_pid" 2>/dev/null || true
wait "$tracer_pid" 2>/dev/null || true
tracer_pid=""
ps -o rss= -p "$app_pid" | awk '{printf "rss_after_scroll_mb=%.0f\n", $1 / 1024}' > "$OUT/rss.txt"
mock_app_stop "$app_pid"
app_pid=""
[[ "$failures" -eq 0 ]] || echo "scroll-proxy: $failures scroll steps were not delivered" >&2
xcrun xctrace export --input "$OUT/scroll.trace" \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > "$OUT/time-profile.xml"
echo "scroll-proxy: wrote $OUT/time-profile.xml; $(cat "$OUT/rss.txt")" >&2
