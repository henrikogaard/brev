#!/usr/bin/env bash
# Self-test for the opt-in guards, the messages and the verdicts of
# sign-in-live-evidence.sh. Requires no credentials and makes no network calls.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/brev-test-sign-in-evidence.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
# A copy in a scratch tree cannot read a developer's .env.local or reach the build.
mkdir -p "$SCRATCH/scripts"
cp "$ROOT/scripts/sign-in-live-evidence.sh" "$SCRATCH/scripts/"
SCRIPT="$SCRATCH/scripts/sign-in-live-evidence.sh"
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

credentials=(
  BREV_LIVE_GMAIL_REFRESH_TOKEN=x BREV_LIVE_GMAIL_CLIENT_ID=x BREV_LIVE_MAIL_EMAIL=b@example.invalid
  BREV_LIVE_MAIL_PASSWORD=x BREV_LIVE_IMAP_HOST=imap.invalid BREV_LIVE_SMTP_HOST=smtp.invalid
)
expect "no credentials is a clean skip" 0 "skipped" "$SCRIPT"
expect "--require-live without credentials exits 2" 2 "BREV_LIVE_GMAIL_REFRESH_TOKEN" "$SCRIPT" --require-live
expect "credentials without --require-live are refused" 2 "pass --require-live" "${credentials[@]}" "$SCRIPT"
expect "--allow-forged-headers alone does not start a run" 2 "pass --require-live" \
  "${credentials[@]}" "$SCRIPT" --allow-forged-headers
expect "--compile-only cannot be combined with a live run" 2 "cannot be combined" "$SCRIPT" --compile-only --require-live
expect "an unknown direction is an error" 2 "gmail or imap" "$SCRIPT" --only jmap
expect "an unknown flag is an error" 2 "unknown argument" "$SCRIPT" --unknown

# .env.local may describe other accounts, so it must not replace or complete those chosen for the run.
printf '%s\n' "${credentials[@]}" >"$SCRATCH/.env.local"
printf 'BREV_LIVE_MAIL_EMAIL=a@example.invalid\n' >"$SCRATCH/live.env"
printf 'BREV_LIVE_GMAIL_REFRESH_TOKEN=y\n' >"$SCRATCH/token.env"
expect ".env.local is read when only a token file is given" 2 "pass --require-live" "$SCRIPT" --token-file "$SCRATCH/token.env"
expect ".env.local does not complete exported accounts" 2 "BREV_LIVE_MAIL_PASSWORD" \
  BREV_LIVE_MAIL_EMAIL=a@example.invalid "$SCRIPT" --require-live
expect ".env.local does not complete --env-file" 2 "BREV_LIVE_MAIL_PASSWORD" \
  "$SCRIPT" --require-live --env-file "$SCRATCH/live.env" --token-file "$SCRATCH/token.env"

cat "$ROOT/scripts/LiveSmokeSupport.swift" "$ROOT/scripts/LiveSignInCases.swift" >"$SCRATCH/check.swift"
cat >>"$SCRATCH/check.swift" <<'EOF'

func message(_ signInCase: SignInCase) -> SignInMessage {
    SignInMessage(
        signInCase, run: "run", from: "b@sender.example", to: "a@example.com", receivingServer: "mx.google.com"
    )
}
for signInCase in SignInCase.allCases {
    let message = message(signInCase)
    let parts = message.raw.components(separatedBy: "\r\n\r\n")
    precondition(!message.raw.replacingOccurrences(of: "\r\n", with: "").contains { $0.isNewline })
    precondition(parts.count == 2 && parts[1].contains(message.secret) && !parts[0].contains(message.secret))
    precondition(parts[0].contains("Authentication-Results:") == signInCase.needsForgedHeader)
    precondition(parts[0].contains(message.forgeryMarker) == signInCase.needsForgedHeader)
}
precondition(message(.forgedTrustedServer).raw.hasPrefix("Authentication-Results: mx.google.com; dmarc=pass header.from=sender.example;"))
precondition(message(.forgedOtherServer).raw.hasPrefix("Authentication-Results: auth.example.net;"))
precondition(message(.genuine).messageID != message(.genuine).messageID)

func check(
    _ signInCase: SignInCase, _ refusal: String?, _ expected: SignInVerdict.Result,
    kept: Bool? = nil, spam: Bool = false, notice: Bool? = nil
) {
    let verdict = SignInVerdict(
        signInCase: signInCase, refusal: refusal, forgedHeaderKept: kept, landedInSpam: spam, noticeShown: notice
    )
    precondition(verdict.result == expected, verdict.line(provider: "test", latency: nil))
}
check(.genuine, nil, .match)
check(.genuine, nil, .match, notice: true)
check(.genuine, nil, .mismatch, notice: false)
check(.genuine, nil, .review, spam: true)
check(.genuine, "stale", .mismatch)
check(.forgedTrustedServer, "conflictingTrustedHeaders", .match, kept: true)
check(.forgedTrustedServer, nil, .mismatch, kept: true)
check(.forgedTrustedServer, nil, .mismatch)
check(.forgedTrustedServer, nil, .review, kept: false)
check(.forgedOtherServer, nil, .match, kept: true)
check(.failingDMARC, "dmarcNotPass", .match)
check(.failingDMARC, "stale", .review)
check(.failingDMARC, nil, .mismatch)
check(.failingDMARC, "dmarcNotPass", .mismatch, notice: true)
check(.failingDMARCForgedPass, "conflictingTrustedHeaders", .match, kept: true)
check(.fullSyncFallback, "notFreshDelivery", .match)
check(.fullSyncFallback, nil, .mismatch)
check(.spam, "wrongFolder", .match)
check(.trash, nil, .mismatch)

print(SignInVerdict(signInCase: .forgedTrustedServer, refusal: "conflictingTrustedHeaders", forgedHeaderKept: true)
    .line(provider: "gmail-api", latency: 4))
EOF
swift "$SCRATCH/check.swift" >"$SCRATCH/verdict.txt"
grep -Fxq "MATCH E2 gmail-api expected=unavailable observed=unavailable reason=conflictingTrustedHeaders notice=off forged-header=kept latency=4s" \
  "$SCRATCH/verdict.txt" || fail "unexpected verdict line: $(cat "$SCRATCH/verdict.txt")"
"$ROOT/scripts/check-live-evidence-redaction.sh" "$SCRATCH/verdict.txt" >/dev/null || fail "a verdict line fails the redaction check"
pass "messages, verdicts and verdict lines match docs/qa/live-mail-acceptance.md"

if grep -Eq '\.(deleteFolder|flushFolder|emptyTrash|batchDelete|deleteMessage)\(' "$ROOT/scripts/LiveSignInEvidence.swift"; then
  fail "the evidence runner may only trash or delete messages it sent"
fi
pass "no folder-wide mutations"

# Both directions of a case share a subject, so a sent copy can only be told apart by its Message-ID.
if grep -Eq 'fixtures\[[^]]*subject\]' "$ROOT/scripts/LiveSignInEvidence.swift"; then
  fail "sent messages must be looked up by Message-ID"
fi
pass "sent messages are looked up by Message-ID"

echo "test-sign-in-live-evidence: all checks passed"
