#!/usr/bin/env bash
# Self-test for the opt-in behaviour and mutation scope of gmail-live-smoke.sh.
# Requires no credentials and makes no network calls.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# Run a copy of the script in a scratch tree, so a developer's .env.local
# cannot supply credentials. None of these paths reaches the Swift build.
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/brev-test-gmail-live-smoke.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/scripts"
cp "$ROOT/scripts/gmail-live-smoke.sh" "$SCRATCH/scripts/gmail-live-smoke.sh"
SCRIPT="$SCRATCH/scripts/gmail-live-smoke.sh"

clean_run() {
  env -u BREV_LIVE_GMAIL_REFRESH_TOKEN -u BREV_LIVE_GMAIL_CLIENT_ID -u BREV_LIVE_GMAIL_CLIENT_SECRET \
    "$SCRIPT" "$@"
}

# No credentials: a clean skip with exit 0.
status=0
output="$(clean_run 2>&1)" || status=$?
[[ $status -eq 0 ]] || fail "no credentials should exit 0, got $status: $output"
grep -q "skipped" <<<"$output" || fail "no credentials should print a skip line; got: $output"
pass "no credentials produces a clean skip with exit 0"

# --require-live without credentials: exit 2.
status=0
output="$(clean_run --require-live 2>&1)" || status=$?
[[ $status -eq 2 ]] || fail "--require-live without credentials should exit 2, got $status: $output"
pass "--require-live without credentials exits 2"

# Only one of the two required values: still a skip.
status=0
output="$(env -u BREV_LIVE_GMAIL_CLIENT_ID BREV_LIVE_GMAIL_REFRESH_TOKEN="x" "$SCRIPT" 2>&1)" || status=$?
[[ $status -eq 0 ]] || fail "a missing client ID should skip with exit 0, got $status: $output"
grep -q "BREV_LIVE_GMAIL_CLIENT_ID" <<<"$output" || fail "the skip line should name the missing variable; got: $output"
pass "a missing client ID names the variable and skips"

# Credentials alone must not start a live run.
status=0
output="$(env BREV_LIVE_GMAIL_REFRESH_TOKEN="x" BREV_LIVE_GMAIL_CLIENT_ID="x" "$SCRIPT" 2>&1)" || status=$?
[[ $status -eq 2 ]] || fail "credentials without --require-live should exit 2, got $status: $output"
grep -q -- "--require-live" <<<"$output" || fail "the refusal should name --require-live; got: $output"
pass "credentials without --require-live are refused"

# .env.local may describe another account, so it must not complete the one chosen for the run.
printf 'BREV_LIVE_GMAIL_%s\n' REFRESH_TOKEN=x CLIENT_ID=x >"$SCRATCH/.env.local"
status=0
output="$(env -u BREV_LIVE_GMAIL_CLIENT_ID BREV_LIVE_GMAIL_REFRESH_TOKEN="y" "$SCRIPT" --require-live 2>&1)" || status=$?
rm "$SCRATCH/.env.local"
[[ $status -eq 2 ]] || fail "an incomplete account should exit 2, got $status: $output"
grep -q "missing: BREV_LIVE_GMAIL_CLIENT_ID" <<<"$output" || fail ".env.local completed an exported account; got: $output"
pass ".env.local does not complete an exported account"

# --sign-in needs a token file and a client ID.
status=0
env -u BREV_LIVE_GMAIL_CLIENT_ID "$SCRIPT" --sign-in >/dev/null 2>&1 || status=$?
[[ $status -eq 2 ]] || fail "--sign-in without --token-file should exit 2, got $status"
pass "--sign-in without --token-file exits 2"

status=0
env -u BREV_LIVE_GMAIL_CLIENT_ID "$SCRIPT" --sign-in --token-file "$SCRATCH/t" >/dev/null 2>&1 || status=$?
[[ $status -eq 2 ]] || fail "--sign-in without a client ID should exit 2, got $status"
[[ ! -e "$SCRATCH/t" ]] || fail "--sign-in without a client ID must not write the token file"
pass "--sign-in without a client ID exits 2"

status=0
output="$(clean_run --compile-only --sign-in --token-file "$SCRATCH/t" 2>&1)" || status=$?
[[ $status -eq 2 ]] || fail "--compile-only must reject --sign-in"
grep -q "cannot be combined" <<<"$output" || fail "--compile-only must reject sign-in before credential checks"
pass "--compile-only cannot open the sign-in flow"

status=0
output="$(clean_run --with-pim 2>&1)" || status=$?
[[ $status -eq 2 ]] || fail "--with-pim without --sign-in should exit 2, got $status: $output"
pass "--with-pim belongs to --sign-in"

# The sign-in asks for exactly what Brev asks for, so one grant covers both live tests.
sed -n "/<<'PY_EOF'/,/^PY_EOF/p" "$SCRIPT" | sed '1d;$d' | sed '/^verifier = /,$d' >"$SCRATCH/scopes.py"
echo 'print(*needed, sep=chr(10))' >>"$SCRATCH/scopes.py"
asked() { BREV_LIVE_GMAIL_CLIENT_ID=x python3 -I "$SCRATCH/scopes.py" "$SCRATCH/t" "$1" | grep 'www\.googleapis' | sort; }
[[ "$(asked 0)" == "https://www.googleapis.com/auth/gmail.settings.basic" ]] || fail "a mail sign-in asks for more than mail"
expected="$({
  echo "https://www.googleapis.com/auth/gmail.settings.basic"
  sed -n '/enum GooglePIMScopes/,/^}/p' "$ROOT/packages/BrevCalendar/Sources/BrevCalendar/PIMSource.swift"
  cat "$ROOT/packages/BrevBackend/Sources/BrevBackend/GoogleDriveClient.swift"
} | grep -o 'https://www\.googleapis\.com/auth/[a-z.]*' | sort -u)"
[[ "$(asked 1)" == "$expected" ]] || fail "--with-pim must ask for the scopes in GooglePIMScopes and GoogleDriveClient"
pass "--with-pim asks for the scopes that Brev uses"

# Unknown arguments are rejected.
status=0
"$SCRIPT" --unknown-flag >/dev/null 2>&1 || status=$?
[[ $status -eq 2 ]] || fail "an unknown flag should exit 2, got $status"
pass "an unknown flag exits 2"

# Folder mutations cascade by name. Live label cleanup must use individual IDs.
if grep -Eq 'backend\.(renameFolder|deleteFolder|flushFolder|blockSender)\(|batchDelete|gmailRaw\("DELETE", "/labels/' "$SCRIPT"; then
  fail "Gmail smoke must not mutate whole folders or every message matching a sender"
fi
pass "no folder-wide or sender-wide Gmail mutations"

cp "$ROOT/scripts/LiveSmokeScope.swift" "$SCRATCH/check.swift"
cat >>"$SCRATCH/check.swift" <<'EOF'

let subject = "Brev Smoke test mail"
let inbox = [("old", subject), ("sent", "other"), ("sent", subject)]
let eligible = inbox.filter {
    GmailSmokeScope.isDelivery(id: $0.0, subject: $0.1, sentID: "sent", expectedSubject: subject)
}
precondition(eligible.count == 1 && eligible.first?.0 == "sent" && eligible.first?.1 == subject)
precondition(!GmailSmokeScope.isDelivery(id: "", subject: subject, sentID: "", expectedSubject: subject))

let existing: Set<String> = ["old"]
let rejected: [[String]] = [[], [""], ["old"], ["different"], ["old", "new"], ["new", "second"]]
for candidates in rejected {
    do {
        _ = try GmailSmokeScope.newBlockID(saved: "new", existing: existing, matching: candidates)
        fatalError("unverified block rule selected")
    } catch SmokeScopeError.unverifiedTarget {}
}
let created = try GmailSmokeScope.newBlockID(saved: "new", existing: existing, matching: ["new"])
precondition(created == "new")
EOF
swift "$SCRATCH/check.swift"
pass "only the sent message and a unique new block filter are eligible"

echo "test-gmail-live-smoke: all checks passed"
