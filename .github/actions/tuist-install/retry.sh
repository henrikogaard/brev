#!/usr/bin/env bash
# Run a command until it succeeds, at most three times with a pause between.
# Usage: retry.sh <command> [arguments...]

set -uo pipefail

attempts=3
pause="${RETRY_PAUSE_SECONDS:-15}"

for ((attempt = 1; ; attempt++)); do
  "$@" && exit 0
  status=$?
  if ((attempt == attempts)); then
    echo "::error::failed after $attempts attempts: $*"
    exit "$status"
  fi
  echo "::warning::attempt $attempt of $attempts exited with $status, trying again in ${pause}s: $*"
  sleep "$pause"
done
