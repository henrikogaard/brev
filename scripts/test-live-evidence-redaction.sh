#!/usr/bin/env bash
# Self-test for check-live-evidence-redaction.sh. Every secret below is made up
# and assembled at run time, so no scanner sees a credential in this file.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ROOT/scripts/check-live-evidence-redaction.sh"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/brev-test-redaction.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
# The check also searches for the values of these variables.
while IFS= read -r name; do unset "$name"; done < <(compgen -e | grep '^BREV_' || true)

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

b64() { printf '%b' "$1" | base64 | tr -d '\n'; }

rejects() {
  local label="$1" kind="$2" line="$3" output status=0
  printf 'Result: PASS\n%s\n' "$line" >"$SCRATCH/evidence.md"
  output="$("$CHECK" "$SCRATCH/evidence.md" 2>&1)" || status=$?
  [[ $status -eq 1 ]] || fail "$label should be rejected, got exit $status: $output"
  grep -Fq "evidence.md:2: $kind" <<<"$output" || fail "$label should be reported as '$kind'; got: $output"
  # The report must not repeat the secret it found.
  if grep -Fq -- "$line" <<<"$output"; then fail "$label was echoed by the check"; fi
  pass "rejects $label"
}

accepts() {
  local label="$1" output status=0
  printf '%s\n' "$2" >"$SCRATCH/evidence.md"
  output="$("$CHECK" "$SCRATCH/evidence.md" 2>&1)" || status=$?
  [[ $status -eq 0 ]] || fail "$label should pass, got exit $status: $output"
  pass "accepts $label"
}

person="kari.nordmann@"
rejects "an address on a real domain" "email address" "From: ${person}brevtest-mailbox.no"
rejects "a SASL PLAIN command" "AUTH payload" "C: AUTH PLAIN $(b64 '\0000kari\0000hunter2hunter2')"
rejects "a bare SASL PLAIN line" "AUTH payload" "C: $(b64 '\0000kari\0000hunter2hunter2')"
rejects "a bare XOAUTH2 line" "AUTH payload" "$(b64 'user=kari\0001auth=Bearer abcdefgh\0001\0001')"
rejects "an IMAP LOGIN command" "LOGIN command" "C: a1 LOGIN \"kari\" \"hunter2\""
rejects "a password assignment" "password" "password: hunter2hunter2"
rejects "a hyphenated app password" "app password" "used abcd-efgh-ijkl-mnop to connect"
rejects "a spaced app password" "app password" "app password abcd efgh ijkl mnop"
rejects "a credential variable" "credential variable" "BREV_LIVE_MAIL_PASSWORD=correcthorse"
rejects "a numeric sign-in code" "possible sign-in code" "Your verification code is 418302"
rejects "a Norwegian sign-in code" "possible sign-in code" "Engangskode: 7K2M9Q"
rejects "a grouped sign-in code" "possible sign-in code" "sign-in code 418 302"
rejects "a sign-in link" "sign-in link" "https://login.example.com/verify?to""ken=a1b2c3d4e5"
rejects "a refresh token" "OAuth token" "refresh_to""ken=1a2b3c4d5e6f7g8h"
rejects "a Google access token" "provider token" "ya29"".a0AfB_byC1234567890"
rejects "a bearer token" "Bearer token" "Authorization: Bearer ""abcdefghijklmnop"

export BREV_LIVE_MAIL_PASSWORD="plainwordsecret"
rejects "a credential value from this shell" "value of BREV_LIVE_MAIL_PASSWORD" "connected with plainwordsecret"
unset BREV_LIVE_MAIL_PASSWORD
printf 'export BREV_LIVE_JMAP_TOKEN="anotherplainsecret"\ntouch %s/executed\n' "$SCRATCH" >"$SCRATCH/live.env"
printf 'token anotherplainsecret was used\n' >"$SCRATCH/evidence.md"
status=0
output="$("$CHECK" --env-file "$SCRATCH/live.env" "$SCRATCH/evidence.md" 2>&1)" || status=$?
[[ $status -eq 1 ]] || fail "a value from --env-file should be rejected; got: $output"
grep -q "value of BREV_LIVE_JMAP_TOKEN" <<<"$output" || fail "the variable should be named; got: $output"
[[ ! -e "$SCRATCH/executed" ]] || fail "--env-file must not be executed"
pass "rejects a credential value from --env-file without running the file"

accepts "redacted values and reserved domains" "From: <email>
To: brev-smoke@example.invalid, alice@example.com, <brev-live-1@brev.local>
password: <redacted>
refresh_token=<redacted>
BREV_LIVE_MAIL_PASSWORD=<redacted>
Authorization: Bearer <redacted-token-value>"
accepts "ordinary evidence" "Source: 1c00e4479, macOS 27.3 (26D5034), run 51058664657 on 2026-12-22 14:05
E1 gmail expected=pass observed=pass latency=4s result=MATCH
Sign-in panel closed after 60 s. exit code 1. HTTP 404. PR #516, issue #284.
SMTP AUTH PLAIN and AUTH LOGIN exchange accepted; IMAP LOGIN command was rejected
Icon@2x.png and actions/checkout@v4 are not addresses"

printf 'PNG\0kari' >"$SCRATCH/shot.png"
printf 'PASS\n' >"$SCRATCH/evidence.md"
output="$("$CHECK" "$SCRATCH/shot.png" "$SCRATCH/evidence.md")"
grep -q "1 binary file(s) not scanned" <<<"$output" || fail "binary files should be called out; got: $output"
status=0
"$CHECK" "$SCRATCH/shot.png" >/dev/null 2>&1 || status=$?
[[ $status -eq 2 ]] || fail "evidence without any text should not pass, got $status"
pass "binary evidence is never reported as clean"

for arguments in "" "--unknown" "$SCRATCH/missing"; do
  status=0
  # shellcheck disable=SC2086
  "$CHECK" $arguments >/dev/null 2>&1 || status=$?
  [[ $status -eq 2 ]] || fail "bad usage '$arguments' should exit 2, got $status"
done
pass "missing paths and unknown options exit 2"

"$CHECK" "$ROOT/docs/qa/results" >/dev/null || fail "docs/qa/results must pass the redaction check"
pass "docs/qa/results is clean"

echo "test-live-evidence-redaction: all checks passed"
