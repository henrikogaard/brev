#!/usr/bin/env bash
# Check that retry.sh recovers from one failure and gives up after three.

set -euo pipefail

retry="$(cd "$(dirname "$0")" && pwd)/retry.sh"
calls="$(mktemp)"
trap 'rm -f "$calls"' EXIT
export RETRY_PAUSE_SECONDS=0

# Fails until it has been called $2 times.
flaky='echo call >> "$1"; (( $(wc -l < "$1") >= $2 )) || exit 7'

"$retry" bash -c "$flaky" flaky "$calls" 2 > /dev/null
[[ "$(wc -l < "$calls" | tr -d ' ')" == 2 ]] || { echo "ERROR: one failure must lead to exactly one retry" >&2; exit 1; }

: > "$calls"
status=0
"$retry" bash -c "$flaky" flaky "$calls" 9 > /dev/null || status=$?
[[ "$status" == 7 ]] || { echo "ERROR: retry.sh must return the last exit status, got $status" >&2; exit 1; }
[[ "$(wc -l < "$calls" | tr -d ' ')" == 3 ]] || { echo "ERROR: retry.sh must stop after three attempts" >&2; exit 1; }

echo "retry.sh: recovers from one failure and stops after three attempts"
