#!/usr/bin/env bash
# Shared helpers for the scripts/perf harness. Sourced, not run.
# Every helper works only on isolated-mock test builds, so the harness can
# never launch, profile or stop the daily-driver Brev.app.

MOCK_BUNDLE_PREFIX="eu.brevmail.brev.test.mock."

# Prints the resolved bundle path, or exits if it is not an isolated mock.
mock_app_bundle() {
  local bundle identifier
  bundle="$(cd "${1:?app path}" 2>/dev/null && pwd -P)" || {
    echo "perf: no app bundle at $1" >&2
    exit 2
  }
  identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist" 2>/dev/null || true)"
  if [[ "$identifier" != "$MOCK_BUNDLE_PREFIX"* ]]; then
    echo "perf: $bundle is not an isolated-mock test build (bundle id ${identifier:-missing})" >&2
    exit 2
  fi
  source "$(dirname "${BASH_SOURCE[0]}")/../require-native-host.sh"
  printf '%s\n' "$bundle"
}

mock_app_executable() {
  local name
  name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist")"
  printf '%s\n' "$1/Contents/MacOS/$name"
}

# PIDs whose command line starts with this exact executable path.
mock_app_pids() {
  local exe="$1" pid command
  while read -r pid command; do
    [[ "$command" == "$exe"* ]] && printf '%s\n' "$pid"
  done < <(ps -axo pid=,command=)
  return 0
}

# Waits up to 5 s for a PID of this executable that was not in the earlier list.
mock_app_wait_new_pid() {
  local exe="$1" before="$2" pid
  for _ in $(seq 1 50); do
    while read -r pid; do
      [[ -n "$pid" ]] || continue
      grep -Fxq "$pid" <<<"$before" || { printf '%s\n' "$pid"; return 0; }
    done < <(mock_app_pids "$exe")
    sleep 0.1
  done
  return 1
}

# Stops one launched mock app: TERM, then KILL after 5 s.
mock_app_stop() {
  local pid="$1"
  kill -TERM "$pid" 2>/dev/null || return 0
  for _ in $(seq 1 50); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  kill -KILL "$pid" 2>/dev/null || true
}
