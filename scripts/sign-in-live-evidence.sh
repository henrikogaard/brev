#!/usr/bin/env bash
# Opt-in live evidence for sign-in notices, cases E1 to E5.
# No network calls are made without --require-live and the BREV_LIVE_* credentials.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
  cat <<'USAGE'
usage: scripts/sign-in-live-evidence.sh --require-live [--allow-forged-headers] [--only gmail|imap]
                                        [--token-file <path>] [--env-file <path>]
       scripts/sign-in-live-evidence.sh --compile-only

Connects a Gmail API account (A) and an IMAP account (B) the way Brev does,
mails them synthetic sign-in messages and prints one verdict per case:

  MATCH|MISMATCH|REVIEW <case> <provider> expected= observed= reason= notice= ...

Messages sent in each direction (at most six, twelve in all):
  E1         other account        ordinary message with a made-up code
  E2         other account        forged result naming the receiving server    (*)
  E3         other account        forged result naming auth.example.net        (*)
  E4         E4 sender            ordinary message that does not pass DMARC
  E4-FORGED  E4 sender            the same with a forged pass                 (*)
  E5         other account        arrives while Brev is disconnected
The E1 message is also checked in Spam and in Trash.

(*) Sent only with --allow-forged-headers. Get the maintainer's approval for
each run that uses it.

Required:
  BREV_LIVE_GMAIL_REFRESH_TOKEN, BREV_LIVE_GMAIL_CLIENT_ID   account A, as in gmail-live-smoke.sh
  BREV_LIVE_MAIL_EMAIL, BREV_LIVE_MAIL_PASSWORD              account B, as in imap-smtp-live-smoke.sh
  BREV_LIVE_IMAP_HOST, BREV_LIVE_SMTP_HOST
Optional, needed for E4:
  BREV_LIVE_E4_EMAIL, BREV_LIVE_E4_PASSWORD, BREV_LIVE_E4_SMTP_HOST
                              an address on a domain without DMARC
  BREV_LIVE_E4_SMTP_PORT      default: 465 for implicit TLS, 587 for STARTTLS
  BREV_LIVE_E4_SMTP_TLS       implicit | startTLS, default: implicit
  BREV_LIVE_E4_SMTP_USERNAME  default: BREV_LIVE_E4_EMAIL
  BREV_LIVE_E4_AUTH           password | appPassword, default: password

.env.local is read only without --env-file and when no BREV_LIVE_* variable is
set.

B's domain must publish DMARC. Both accounts must be disposable. Messages of
this run are moved to Trash on A and deleted by UID on B. Codes, links,
addresses and header values are never printed.

Exit codes: 0 every case matched, 1 a mismatch or an error, 2 setup,
3 incomplete (a case was skipped or needs review).

--compile-only builds the runner and makes no network calls.
USAGE
}

require_live=0
compile_only=0
allow_forged=0
only=""
files=("$ROOT/.env.local")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --require-live) require_live=1; shift ;;
    --compile-only) compile_only=1; shift ;;
    --allow-forged-headers) allow_forged=1; shift ;;
    --only)
      if [[ "${2:-}" != gmail && "${2:-}" != imap ]]; then
        echo "sign-in-live-evidence: --only needs gmail or imap" >&2
        exit 2
      fi
      only="$2"
      shift 2
      ;;
    --env-file | --token-file)
      if [[ $# -lt 2 || ! -f "$2" ]]; then
        echo "sign-in-live-evidence: $1 needs an existing file" >&2
        exit 2
      fi
      [[ "$1" == --token-file ]] || files[0]=""
      files+=("$2")
      shift 2
      ;;
    -h | --help) usage; exit 0 ;;
    *)
      echo "sign-in-live-evidence: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ $compile_only -eq 1 && $require_live -eq 1 ]]; then
  echo "sign-in-live-evidence: --compile-only cannot be combined with --require-live" >&2
  exit 2
fi

if [[ $compile_only -eq 0 ]]; then
  # .env.local must not replace or complete the accounts chosen for this run.
  [[ -z "$(compgen -v BREV_LIVE_)" ]] || files[0]=""
  for file in "${files[@]}"; do
    [[ -f "$file" ]] || continue
    set -a
    # shellcheck disable=SC1090
    source "$file"
    set +a
  done
  missing=()
  for name in BREV_LIVE_GMAIL_REFRESH_TOKEN BREV_LIVE_GMAIL_CLIENT_ID BREV_LIVE_MAIL_EMAIL BREV_LIVE_MAIL_PASSWORD \
    BREV_LIVE_IMAP_HOST BREV_LIVE_SMTP_HOST; do
    [[ -n "${!name:-}" ]] || missing+=("$name")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "sign-in-live-evidence: skipped; missing: ${missing[*]}"
    [[ $require_live -eq 0 ]] || exit 2
    exit 0
  fi
  if [[ $require_live -eq 0 ]]; then
    echo "sign-in-live-evidence: credentials are set; pass --require-live to contact the live accounts" >&2
    exit 2
  fi
  # The production token refresher reads the client secret from this variable.
  if [[ -n "${BREV_LIVE_GMAIL_CLIENT_SECRET:-}" ]]; then
    export BREV_GOOGLE_OAUTH_CLIENT_SECRET="$BREV_LIVE_GMAIL_CLIENT_SECRET"
  fi
  # Set from the flags only, so a leftover variable cannot approve forged headers.
  export BREV_LIVE_SIGN_IN_ALLOW_FORGED="$allow_forged" BREV_LIVE_SIGN_IN_ONLY="$only"
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/brev-sign-in-evidence.XXXXXX")"
CACHE_DIR="${TMPDIR:-/tmp}/brev-sign-in-evidence-cache"
trap 'rm -rf "$WORK_DIR"' EXIT
SOURCES="$WORK_DIR/Sources/BrevSignInEvidence"
mkdir -p "$SOURCES" "$CACHE_DIR"
for file in LiveSmokeScope LiveSmokeSupport LiveGoogleSignIn LiveMailAccount LiveGmailAccount LiveSignInCases; do
  cp "$ROOT/scripts/$file.swift" "$SOURCES/"
done
cp "$ROOT/scripts/LiveSignInEvidence.swift" "$SOURCES/main.swift"

cat >"$WORK_DIR/Package.swift" <<EOF
// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "BrevSignInEvidence",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "$ROOT/packages/BrevBackend"),
        .package(path: "$ROOT/packages/BrevGmail"),
        .package(path: "$ROOT/packages/BrevMail"),
        .package(path: "$ROOT/packages/BrevSettings")
    ],
    targets: [
        .executableTarget(
            name: "BrevSignInEvidence",
            dependencies: [
                .product(name: "BrevBackend", package: "BrevBackend"),
                .product(name: "BrevGmail", package: "BrevGmail"),
                .product(name: "BrevMail", package: "BrevMail"),
                .product(name: "BrevSettings", package: "BrevSettings")
            ]
        )
    ]
)
EOF

if [[ $compile_only -eq 1 ]]; then
  swift build --package-path "$WORK_DIR" --scratch-path "$CACHE_DIR"
  echo "sign-in-live-evidence: compile check OK"
else
  swift run --package-path "$WORK_DIR" --scratch-path "$CACHE_DIR" BrevSignInEvidence
fi
