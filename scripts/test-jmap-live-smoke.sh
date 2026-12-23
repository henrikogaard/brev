#!/usr/bin/env bash
# Self-test for the opt-in behaviour and mutation scope of jmap-live-smoke.sh.
# Requires no credentials and makes no network calls.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/brev-test-jmap-smoke.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
# A copy in a scratch tree cannot read a developer's .env.local or reach the build.
mkdir -p "$SCRATCH/scripts"
cp "$ROOT/scripts/jmap-live-smoke.sh" "$SCRATCH/scripts/"
SCRIPT="$SCRATCH/scripts/jmap-live-smoke.sh"
while IFS= read -r name; do unset "$name"; done < <(compgen -e | grep '^BREV_LIVE_' || true)

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

expect() {
  local label="$1" expected_status="$2" text="$3" status=0 output
  shift 3
  output="$(env "$@" 2>&1)" || status=$?
  [[ $status -eq $expected_status ]] || fail "$label should exit $expected_status, got $status: $output"
  grep -Fq -- "$text" <<<"$output" || fail "$label should mention '$text'; got: $output"
  pass "$label"
}

expect "no credentials is a clean skip" 0 "skipped" "$SCRIPT"
expect "--require-live without credentials exits 2" 2 "BREV_LIVE_JMAP_TOKEN" "$SCRIPT" --require-live
expect "a partial setup names what is missing" 2 "missing: BREV_LIVE_JMAP_SESSION_URL" \
  BREV_LIVE_JMAP_EMAIL=a@example.invalid BREV_LIVE_JMAP_TOKEN=x "$SCRIPT" --require-live
expect "credentials without --require-live are refused" 2 "pass --require-live" \
  BREV_LIVE_JMAP_EMAIL=a@example.invalid BREV_LIVE_JMAP_TOKEN=x BREV_LIVE_JMAP_SESSION_URL=jmap.invalid "$SCRIPT"
expect "--compile-only cannot be combined with a live run" 2 "cannot be combined" "$SCRIPT" --compile-only --require-live
expect "a missing env file is an error" 2 "existing file" "$SCRIPT" --env-file "$SCRATCH/none"
expect "an unknown flag is an error" 2 "unknown argument" "$SCRIPT" --unknown

# .env.local may describe another account, so it must not replace or complete the one chosen for the run.
printf 'BREV_LIVE_JMAP_%s\n' EMAIL=daily@example.invalid TOKEN=x SESSION_URL=jmap.invalid >"$SCRATCH/.env.local"
printf 'BREV_LIVE_JMAP_EMAIL=a@example.invalid\n' >"$SCRATCH/live.env"
expect ".env.local is read when nothing else is set" 2 "pass --require-live" "$SCRIPT"
expect ".env.local does not complete an exported account" 2 "missing: BREV_LIVE_JMAP_TOKEN BREV_LIVE_JMAP_SESSION_URL" \
  BREV_LIVE_JMAP_EMAIL=a@example.invalid "$SCRIPT" --require-live
expect ".env.local does not complete --env-file" 2 "missing: BREV_LIVE_JMAP_TOKEN BREV_LIVE_JMAP_SESSION_URL" \
  "$SCRIPT" --require-live --env-file "$SCRATCH/live.env"

RUNNER="$ROOT/scripts/LiveJMAPSmoke.swift"
if grep -Eq 'flushFolder|\.standard\(' "$RUNNER"; then
  fail "the JMAP smoke must not empty folders or use the app's own Keychain and cache"
fi
if grep -E 'deleteFolder\(id:' "$RUNNER" | grep -Ev 'deleteFolder\(id: (created\.)?id\)' >/dev/null; then
  fail "the JMAP smoke may only delete folders it created"
fi
pass "no folder-wide mutations and no shared app state"

echo "test-jmap-live-smoke: all checks passed"
