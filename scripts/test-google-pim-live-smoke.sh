#!/usr/bin/env bash
# Self-test for the opt-in behaviour and mutation scope of google-pim-live-smoke.sh.
# Requires no credentials and makes no network calls.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/brev-test-google-pim-smoke.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
# A copy in a scratch tree cannot read a developer's .env.local or reach the build.
mkdir -p "$SCRATCH/scripts"
cp "$ROOT/scripts/google-pim-live-smoke.sh" "$SCRATCH/scripts/"
SCRIPT="$SCRATCH/scripts/google-pim-live-smoke.sh"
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
expect "--require-live without credentials exits 2" 2 "BREV_LIVE_GMAIL_REFRESH_TOKEN" "$SCRIPT" --require-live
expect "a partial setup names what is missing" 2 "missing: BREV_LIVE_GMAIL_CLIENT_ID" \
  BREV_LIVE_GMAIL_REFRESH_TOKEN=x "$SCRIPT" --require-live
expect "credentials without --require-live are refused" 2 "pass --require-live" \
  BREV_LIVE_GMAIL_REFRESH_TOKEN=x BREV_LIVE_GMAIL_CLIENT_ID=x "$SCRIPT"
expect "--compile-only cannot be combined with a live run" 2 "cannot be combined" "$SCRIPT" --compile-only --require-live
expect "a missing token file is an error" 2 "existing file" "$SCRIPT" --token-file "$SCRATCH/none"
expect "an unknown flag is an error" 2 "unknown argument" "$SCRIPT" --unknown

# .env.local may describe another account, so it must not complete the one chosen for the run.
printf 'BREV_LIVE_GMAIL_%s\n' REFRESH_TOKEN=x CLIENT_ID=x >"$SCRATCH/.env.local"
printf 'BREV_LIVE_GMAIL_REFRESH_TOKEN=x\n' >"$SCRATCH/token.env"
expect ".env.local is read when nothing else is set" 2 "pass --require-live" "$SCRIPT"
expect ".env.local does not complete an exported account" 2 "missing: BREV_LIVE_GMAIL_CLIENT_ID" \
  BREV_LIVE_GMAIL_REFRESH_TOKEN=x "$SCRIPT" --require-live
rm "$SCRATCH/.env.local"
expect "--token-file supplies the refresh token" 2 "pass --require-live" \
  BREV_LIVE_GMAIL_CLIENT_ID=x "$SCRIPT" --token-file "$SCRATCH/token.env"

# Every request must go through the network that asks the scope.
RUNNER="$ROOT/scripts/LiveGooglePIMSmoke.swift"
[[ $(grep -Ec 'URLSession(\(|\.)' "$RUNNER") -eq 1 ]] || fail "only LiveNetwork may use URLSession"
if grep -Eq 'Google[A-Za-z]+\(\)|KeychainCredentialStore|attendees|PIMEventPerson' "$RUNNER"; then
  fail "the smoke must not use a service outside LiveNetwork, the Keychain or guests"
fi
pass "every change passes the scope check, and events have no guests"

cp "$ROOT/scripts/LiveSmokeScope.swift" "$SCRATCH/check.swift"
cat >>"$SCRATCH/check.swift" <<'EOF'

let calendar = "https://www.googleapis.com/calendar/v3/calendars"
let people = "https://people.googleapis.com/v1"
let list = "https://tasks.googleapis.com/tasks/v1/lists/l1/tasks"
let drive = "https://www.googleapis.com/drive/v3/files"
let upload = "https://www.googleapis.com/upload/drive/v3/files"
let scope = GooglePIMSmokeScope(tag: "tag123")

func request(_ method: String, _ url: String, _ body: String? = nil) -> URLRequest {
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = method
    request.httpBody = body.map { Data($0.utf8) }
    return request
}
func allows(_ request: URLRequest) -> Bool {
    do { try scope.check(request) } catch { return false }
    return true
}
func answer(_ request: URLRequest, _ status: Int, _ body: String = "") {
    scope.record(request, status: status, answer: Data(body.utf8))
}
var failures = 0
func expect(_ condition: Bool, _ label: String) {
    if !condition { failures += 1; print("  wrong: \(label)") }
}

// Reads are free, but the token only goes to the four APIs.
expect(allows(request("GET", "\(calendar)/a%40b/events?syncToken=x")), "a read")
expect(!allows(request("GET", "https://example.com/calendar/v3/calendars/a/events")), "another host")
expect(!allows(request("GET", "http://www.googleapis.com/drive/v3/files")), "a read without TLS")

// A create carries the run tag and has no guests.
let creates = [
    ("\(calendar)/a%40b/events?sendUpdates=all", #"{"id":"ev1"}"#, "\(calendar)/a%40b/events/ev1"),
    ("\(people)/people:createContact", #"{"resourceName":"people/c1","etag":"e"}"#, "\(people)/people/c1:deleteContact"),
    ("\(people)/contactGroups", #"{"resourceName":"contactGroups/g1"}"#, "\(people)/contactGroups/g1"),
    ("\(list)", #"{"id":"t1"}"#, "\(list)/t1"),
    ("\(upload)?uploadType=multipart", #"{"id":"f1"}"#, "\(drive)/f1"),
]
expect(!allows(request("POST", creates[0].0, #"{"summary":"tag123","attendees":[{"email":"a"}]}"#)), "an event with guests")
for (url, body, deletion) in creates {
    expect(!allows(request("POST", url, #"{"summary":"no tag"}"#)), "a create without the tag: \(url)")
    let create = request("POST", url, #"{"summary":"tag123"}"#)
    expect(allows(create), "a create: \(url)")
    expect(!allows(request("DELETE", deletion)), "a delete before Google gave the ID: \(url)")
    answer(create, 500, body)
    expect(!allows(request("DELETE", deletion)), "a delete after a refused create: \(url)")
    answer(create, 200, body)
    expect(allows(request("DELETE", deletion)), "a delete of the item: \(url)")
    expect(scope.remaining.map(\.absoluteString).contains(deletion), "the cleanup address: \(url)")
}

// Items that a read shows are not the run's own.
answer(request("GET", "\(list)/t9"), 200, #"{"id":"t9"}"#)
let foreign = [
    request("PATCH", "\(calendar)/a%40b/events/ev9", "{}"), request("DELETE", "\(calendar)/a%40b/events/ev9"),
    request("POST", "\(calendar)/a%40b/events/ev9/move?destination=c"), request("DELETE", "\(calendar)/a%40b/events/ev9_20280101"),
    request("DELETE", "\(calendar)/a%40b"), request("POST", "\(calendar)/a%40b/clear", "tag123"),
    request("DELETE", "\(people)/people/c9:deleteContact"), request("DELETE", "\(people)/people/c9:deleteContactPhoto"),
    request("POST", "\(people)/people:batchDeleteContacts", #"{"resourceNames":["people/c1"],"x":"tag123"}"#),
    request("POST", "\(people)/contactGroups/g1/members:modify", "tag123"),
    request("DELETE", "\(list)/t9"), request("DELETE", "https://tasks.googleapis.com/tasks/v1/users/@me/lists/l1"),
    request("POST", "https://tasks.googleapis.com/tasks/v1/lists/l1/clear", "tag123"),
    request("DELETE", "\(drive)/f9"), request("DELETE", "\(drive)/trash"), request("PATCH", "\(upload)/f9", "{}"),
]
for item in foreign { expect(!allows(item), "\(item.httpMethod ?? "") \(item.url?.absoluteString ?? "")") }

// Changes to the run's own items, also to one date of a series.
let own = [
    request("PATCH", "\(calendar)/a%40b/events/ev1?sendUpdates=all", "{}"),
    request("PATCH", "\(calendar)/a%40b/events/ev1_20280101T090000Z", "{}"),
    request("DELETE", "\(calendar)/a%40b/events/ev1_20280101"),
    request("PATCH", "\(people)/people/c1:updateContact?updatePersonFields=names", "{}"),
    request("PATCH", "\(people)/people/c1:updateContactPhoto", "{}"),
    request("POST", "\(list)/t1/move?parent=t2"), request("PATCH", "\(upload)/f1", "{}"),
]
for item in own { expect(allows(item), "\(item.httpMethod ?? "") \(item.url?.absoluteString ?? "")") }
expect(!allows(request("PATCH", "\(calendar)/a%40b/events/ev1", #"{"attendees":[{"email":"a"}]}"#)), "adding a guest")

// The cleanup follows a moved event and forgets only what is deleted.
answer(request("POST", "\(calendar)/a%40b/events/ev1/move?destination=c%40d"), 200, #"{"id":"ev1"}"#)
answer(request("DELETE", "\(calendar)/c%40d/events/ev1_20280101"), 204)
answer(request("DELETE", "\(people)/people/c1:deleteContactPhoto"), 200, "{}")
answer(request("DELETE", "\(list)/t1"), 412)
expect(scope.remaining.count == 5, "five items are left")
expect(scope.remaining.map(\.absoluteString).contains("\(calendar)/c%40d/events/ev1"), "the moved event")
for (url, status) in [("\(calendar)/c%40d/events/ev1", 410), ("\(people)/people/c1:deleteContact", 200),
                      ("\(people)/contactGroups/g1", 200), ("\(list)/t1", 204), ("\(drive)/f1", 404)] {
    answer(request("DELETE", url), status)
}
expect(scope.remaining.isEmpty, "nothing is left")
exit(failures == 0 ? 0 : 1)
EOF
swift "$SCRATCH/check.swift" || fail "the mutation scope lets something through or stops too much"
pass "only items that Google created for the run can be changed or deleted"

echo "test-google-pim-live-smoke: all checks passed"
