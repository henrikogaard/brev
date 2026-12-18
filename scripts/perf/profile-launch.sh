#!/usr/bin/env bash
# Records a Time Profiler launch trace of an isolated-mock test build and
# exports the time-profile table for scripts/perf/time_profile.py (#269).
#
# usage: scripts/perf/profile-launch.sh --out <new-dir> [--messages <n>] [--seconds <n>] <app>
#
# Writes <out>/launch.trace and <out>/time-profile.xml. Mock mail only.
set -euo pipefail

usage() {
  sed -n '5p' "$0" | sed 's/^# //' >&2
  exit 2
}

OUT=""
MESSAGES=10000
SECONDS_LIMIT=7
APP=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="${2:-}"; shift 2 ;;
    --messages) MESSAGES="${2:-}"; shift 2 ;;
    --seconds) SECONDS_LIMIT="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "profile-launch: unknown argument: $1" >&2; usage ;;
    *) APP="$1"; shift ;;
  esac
done
[[ -n "$OUT" && -n "$APP" && "$MESSAGES" =~ ^[0-9]+$ && "$SECONDS_LIMIT" =~ ^[1-9][0-9]*$ ]] || usage

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/perf/mock-app.sh
source "$HERE/mock-app.sh"
BUNDLE="$(mock_app_bundle "$APP")"
EXE="$(mock_app_executable "$BUNDLE")"

umask 077
mkdir -m 700 "$OUT" || { echo "profile-launch: choose a new output directory" >&2; exit 1; }
before="$(mock_app_pids "$EXE")"
cleanup() {
  local pid
  while read -r pid; do
    [[ -n "$pid" ]] || continue
    grep -Fxq "$pid" <<<"$before" || mock_app_stop "$pid"
  done < <(mock_app_pids "$EXE")
}
trap cleanup EXIT

# xctrace exits non-zero when the time limit ends the launched process. Pass
# the bundle, not its executable: with two builds of the same name present,
# xctrace rejects the executable path as ambiguous.
xcrun xctrace record --quiet --template 'Time Profiler' --time-limit "${SECONDS_LIMIT}s" \
  --output "$OUT/launch.trace" \
  --env BREV_USE_MOCK=1 --env BREV_MOCK_EXTRA_MESSAGES="$MESSAGES" \
  --launch -- "$BUNDLE" -ApplePersistenceIgnoreState YES > "$OUT/record.log" 2>&1 || true
if [[ ! -d "$OUT/launch.trace" ]]; then
  cat "$OUT/record.log" >&2
  if grep -q 'is ambiguous' "$OUT/record.log"; then
    # Separate builds get separate bundle identifiers; a plain copy does not.
    echo "profile-launch: another copy of this app has the same bundle identifier; remove it and retry" >&2
  fi
  echo "profile-launch: no trace recorded" >&2
  exit 1
fi
xcrun xctrace export --input "$OUT/launch.trace" \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' > "$OUT/time-profile.xml"
echo "profile-launch: wrote $OUT/time-profile.xml" >&2
