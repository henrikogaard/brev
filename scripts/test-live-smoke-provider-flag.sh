#!/usr/bin/env bash
# Self-test for the --provider flag and IMAP fixture scope.
# Requires no credentials and makes no network calls.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/brev-test-imap-smoke.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/scripts"
SCRIPT="$SCRATCH/scripts/imap-smtp-live-smoke.sh"
cp "$ROOT/scripts/imap-smtp-live-smoke.sh" "$SCRIPT"
unset BREV_LIVE_MAIL_EMAIL BREV_LIVE_MAIL_PASSWORD BREV_LIVE_IMAP_HOST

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

# Exercise the same Swift code as the generated runner, without provider dependencies.
cp "$ROOT/scripts/LiveSmokeScope.swift" "$SCRATCH/check.swift"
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

let scope = IMAPSmokeScope()
await scope.created("run")
await scope.record(folder: "run", uid: 3)
await scope.record(folder: "run", uid: 4)
for (folder, empty) in [("Trash", true), ("run", false)] {
    do {
        try await scope.retire(folder, isEmpty: empty)
        fatalError("unowned or nonempty folder eligible for removal")
    } catch SmokeScopeError.unverifiedTarget {}
}
for (folder, uids) in [("Trash", [3]), ("run", [3, 8]), ("run", [8])] {
    do {
        try await scope.consume(folder: folder, uids: uids)
        fatalError("unexpected folder or UID authorized")
    } catch SmokeScopeError.unverifiedTarget {}
}
try await scope.consume(folder: "run", uids: [3, 4])
do {
    try await scope.consume(folder: "run", uids: [3])
    fatalError("a consumed UID was reusable")
} catch SmokeScopeError.unverifiedTarget {}
try await scope.retire("run", isEmpty: true)
EOF
swift "$SCRATCH/check.swift"
pass "IMAP cleanup and flush require exact fixture identity and folder-specific UIDs"

echo "test-live-smoke-provider-flag: all checks passed"
