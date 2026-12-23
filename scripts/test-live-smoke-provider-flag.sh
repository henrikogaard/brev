#!/usr/bin/env bash
# Self-test for the --provider flag, the opt-in guards, the delivery verdict
# and the IMAP fixture scope.
# Requires no credentials and makes no network calls.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/brev-test-imap-smoke.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/scripts"
SCRIPT="$SCRATCH/scripts/imap-smtp-live-smoke.sh"
cp "$ROOT/scripts/imap-smtp-live-smoke.sh" "$SCRIPT"
while IFS= read -r name; do unset "$name"; done < <(compgen -e | grep '^BREV_LIVE_' || true)

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# Verify --provider is documented in usage.
usage="$("$SCRIPT" --help)"
grep -q -- "--provider" <<<"$usage" \
  || fail "--provider not found in --help output"
pass "--provider is documented in --help output"

# Verify supported providers are listed in usage.
for provider in fastmail icloud yahoo gmail outlook mailboxorg; do
  grep -q "$provider" <<<"$usage" \
    || fail "provider '$provider' not documented in --help output"
  pass "provider '$provider' is mentioned in --help output"
done

# Verify unknown provider exits non-zero.
"$SCRIPT" --provider unknown_xyz 2>/dev/null \
  && fail "--provider unknown_xyz should have exited non-zero" \
  || pass "--provider unknown_xyz correctly exits non-zero"

# Verify --provider without a value exits non-zero.
"$SCRIPT" --provider 2>/dev/null \
  && fail "--provider with no value should have exited non-zero" \
  || pass "--provider with no value correctly exits non-zero"

# Verify that --provider with a valid name alongside missing credentials
# produces a clean skip (exit 0), not a usage error.
output="$("$SCRIPT" --provider fastmail 2>&1)"
grep -q "skipped" <<<"$output" \
  || fail "--provider fastmail without credentials should produce a skip message"
pass "--provider fastmail without credentials produces a clean skip"

# Credentials alone must not start a live run. The hosts cannot resolve.
refuses() {
  local label="$1" expected="$2" status=0 output
  shift 2
  output="$(env BREV_LIVE_MAIL_EMAIL=a@example.invalid BREV_LIVE_MAIL_PASSWORD=x BREV_LIVE_IMAP_HOST=imap.invalid \
    BREV_LIVE_SMTP_HOST=smtp.invalid "$@" 2>&1)" || status=$?
  [[ $status -eq 2 ]] || fail "$label should exit 2, got $status: $output"
  grep -Fq -- "$expected" <<<"$output" || fail "$label should mention '$expected'; got: $output"
  pass "$label is refused"
}
refuses "a run without --require-live" "pass --require-live" "$SCRIPT" --exercise-delivery
refuses "delivery without a recipient" "BREV_LIVE_SMOKE_SEND_TO" "$SCRIPT" --require-live --exercise-delivery
refuses "a recipient the run cannot read" "must be the test account itself" \
  BREV_LIVE_SMOKE_SEND_TO=someone@example.invalid "$SCRIPT" --require-live --exercise-delivery
refuses "a recipient other than the described mailbox" "must be the test account itself" \
  BREV_LIVE_SMOKE_SEND_TO=someone@example.invalid BREV_LIVE_RECIPIENT_EMAIL=b@example.invalid \
  BREV_LIVE_RECIPIENT_PASSWORD=x BREV_LIVE_RECIPIENT_IMAP_HOST=imap.invalid "$SCRIPT" --require-live --send-test-message

# .env.local may describe another account, so it must not fill in what the run left out.
printf 'BREV_LIVE_SMOKE_SEND_TO=a@example.invalid\n' >"$SCRATCH/.env.local"
refuses "a recipient that only .env.local names" "BREV_LIVE_SMOKE_SEND_TO" "$SCRIPT" --require-live --exercise-delivery
rm "$SCRATCH/.env.local"

# With a Google sign-in the token names the account, so the run can only mail that account.
google() {
  local label="$1" expected="$2"
  shift 2
  refuses "$label" "$expected" BREV_LIVE_MAIL_AUTH=oauth BREV_LIVE_GMAIL_CLIENT_ID=x "$@"
}
google "Google sign-in without a refresh token" "BREV_LIVE_GMAIL_REFRESH_TOKEN" "$SCRIPT" --require-live --daily-driver
google "Google sign-in without --require-live" "pass --require-live" \
  BREV_LIVE_GMAIL_REFRESH_TOKEN=x "$SCRIPT" --daily-driver
google "another recipient with a Google sign-in" "only mails the account itself" BREV_LIVE_GMAIL_REFRESH_TOKEN=x \
  BREV_LIVE_SMOKE_SEND_TO=someone@example.invalid "$SCRIPT" --require-live --daily-driver
google "a full index of a Gmail account" "--exercise-full-index" \
  BREV_LIVE_GMAIL_REFRESH_TOKEN=x "$SCRIPT" --require-live --exercise-full-index
refuses "--token-file without a path" "--token-file needs a path" "$SCRIPT" --require-live --token-file

# The delivery proof must keep using the app's connector and scoped, permanent deletes.
grep -q 'IMAPAccountConnector.standard(' "$ROOT/scripts/LiveMailAccount.swift" \
  || fail "the delivery proof must connect through IMAPAccountConnector.standard"
if grep -Eq '\.(deleteFolder|flushFolder|delete)\(' "$ROOT/scripts/LiveDeliverySmoke.swift" "$ROOT/scripts/LiveMailAccount.swift"; then
  fail "the delivery proof may only delete through the UID scope"
fi
if grep -Eq '_ = try await backend\.send\(draft: (saved|savedDraft)' "$ROOT/scripts/LiveDeliverySmoke.swift" "$ROOT/scripts/imap-smtp-live-smoke.sh"; then
  fail "a send result must be checked for warnings"
fi
pass "delivery uses the app connector, checks warnings and deletes only through the scope"

# A dropped connection stays open until the process ends, and Gmail refuses the sixteenth.
[[ "$(grep -c 'IMAPSessionClient(' "$ROOT/scripts/imap-smtp-live-smoke.sh")" -eq 1 &&
  "$(grep -A3 'IMAPSessionClient(' "$ROOT/scripts/imap-smtp-live-smoke.sh")" == *loginAndIdleEvents* ]] ||
  fail "only the IDLE stream may open an IMAP connection outside withIMAPSession"
pass "every IMAP command closes its connection"

# Outside a test harness the index defaults to the installed app's Keychain key.
# Asking for it opens a system dialog on a Mac that has Brev.
for smoke in imap-smtp-live-smoke imap-smtp-local-smoke; do
  opened="$(grep -c 'BrevSyncEngine(' "$ROOT/scripts/$smoke.sh")"
  scoped="$(grep -c 'cipher: \.processEphemeral' "$ROOT/scripts/$smoke.sh")"
  [[ "$opened" -gt 0 && "$opened" -eq "$scoped" ]] || fail "$smoke must give every index a key that ends with the run"
done
pass "the smokes never ask for the installed app's encryption key"

# Exercise the same Swift code as the generated runner, without provider dependencies.
cat "$ROOT/scripts/LiveSmokeScope.swift" "$ROOT/scripts/LiveSmokeSupport.swift" >"$SCRATCH/check.swift"
cat >>"$SCRATCH/check.swift" <<'EOF'

let fixture = IMAPSmokeFixture(subject: "Brev test")
let unrelated = [
    (uid: 1, subject: fixture.subject, messageID: "<old@example.invalid>"),
    (uid: 2, subject: "other", messageID: fixture.messageID)
]
let current = (uid: 3, subject: fixture.subject, messageID: fixture.messageID)
let absent = try fixture.matchingUID(in: [unrelated[1]])
precondition(absent == nil)
do {
    _ = try fixture.matchingUID(in: unrelated)
    fatalError("a subject match alone cannot authorize cleanup")
} catch SmokeScopeError.unverifiedTarget {}
let found = try fixture.matchingUID(in: unrelated + [current])
precondition(found == 3)
do {
    _ = try fixture.matchingUID(in: [current, (4, fixture.subject, fixture.messageID)])
    fatalError("ambiguous fixtures must not be deleted")
} catch SmokeScopeError.unverifiedTarget {}

// A duplicate delivery repeats the Message-ID. Cleanup must take both and nothing else.
precondition(fixture.ownedUIDs(in: unrelated + [current, (4, fixture.subject, fixture.messageID)]) == [3, 4])
precondition(fixture.ownedUIDs(in: unrelated).isEmpty)

let clean = DeliveryObservation(delivered: 1, sent: 1)
precondition(clean.problems(expecting: 1).isEmpty)
precondition(DeliveryObservation().problems(expecting: 0).isEmpty)
let faults: [(String, DeliveryObservation)] = [
    ("a rejected Sent append", DeliveryObservation(warnings: ["sentCopyAppendFailed"], delivered: 1)),
    ("a warning alone", DeliveryObservation(warnings: ["queuedForRetry"], delivered: 1, sent: 1)),
    ("a draft that survives the send", DeliveryObservation(delivered: 1, sent: 1, drafts: 1)),
    ("two delivered copies", DeliveryObservation(delivered: 2, sent: 1)),
    ("a second Sent copy from the provider", DeliveryObservation(delivered: 1, sent: 2)),
    ("a message that never arrives", DeliveryObservation(sent: 1)),
    ("changed content", DeliveryObservation(delivered: 1, sent: 1, damage: ["the attachment changed on the way"]))
]
for (label, observation) in faults {
    precondition(!observation.problems(expecting: 1).isEmpty, "\(label) was accepted")
}
precondition(!clean.problems(expecting: 0).isEmpty, "a cancelled message that arrived was accepted")

let raw = """
535 5.7.8 kari@example.invalid rejected AGthcmkAaHVudGVyMmh1bnRlcjI= see https://login.example.invalid/x?code=1
code 418302, secret hunter2
"""
let printed = SmokeRedaction.clean(raw, secrets: ["hunter2"])
for leak in ["kari", "AGthcmk", "login.example", "418302", "hunter2", "\n"] {
    precondition(!printed.contains(leak), "\(leak) was printed")
}
precondition(printed.contains("535"), "the server status was lost")
precondition(SmokeRedaction.clean("application/octet-stream{data}") == "application/octet-stream{data}")
precondition(!SmokeRedaction.clean("application/octet-stream/hunter2").contains("hunter2"))

let scope = IMAPSmokeScope()
let invalidGenerations: [Int?] = [nil, 0, -1, Int(UInt32.max) + 1]
for generation in invalidGenerations {
    do {
        try await scope.record(folder: "Trash", uid: 3, uidValidity: generation)
        fatalError("invalid UIDVALIDITY authorized a mutation")
    } catch SmokeScopeError.unverifiedTarget {}
}
try await scope.record(folder: "Trash", uid: 42, uidValidity: 71)
do {
    _ = try await scope.retire("Trash")
    fatalError("recording a message cannot authorize folder removal")
} catch SmokeScopeError.unverifiedTarget {}
try await scope.created("run", uidValidity: 91)
try await scope.record(folder: "run", uid: 3, uidValidity: 91)
try await scope.record(folder: "run", uid: 4, uidValidity: 91)
let flagGeneration = try await scope.validate(folder: "run", uids: [3])
precondition(flagGeneration == 91)
for (folder, uids) in [("Trash", [3]), ("run", [3, 8]), ("run", [8])] {
    do {
        _ = try await scope.consume(folder: folder, uids: uids)
        fatalError("unexpected folder or UID authorized")
    } catch SmokeScopeError.unverifiedTarget {}
}
let flushGeneration = try await scope.consume(folder: "run", uids: [3, 4])
precondition(flushGeneration == 91)
do {
    _ = try await scope.consume(folder: "run", uids: [3])
    fatalError("a consumed UID was reusable")
} catch SmokeScopeError.unverifiedTarget {}
do {
    try await scope.record(folder: "run", uid: 3, uidValidity: 92)
    fatalError("a replacement mailbox was authorized during cleanup")
} catch SmokeScopeError.unverifiedTarget {}
let folderGeneration = try await scope.retire("run")
precondition(folderGeneration == 91)
EOF
swift "$SCRATCH/check.swift"
pass "delivery verdicts reject lost, duplicated, damaged and leftover messages, and output is redacted"
pass "IMAP cleanup and flush require exact fixture identity, folder, UID and UIDVALIDITY"

echo "test-live-smoke-provider-flag: all checks passed"
