#!/usr/bin/env bash
# Opt-in live test of Google Calendar, Contacts, Tasks and Drive on a disposable Google account.
# No network calls are made without --require-live and the BREV_LIVE_GMAIL_* credentials.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
  cat <<'USAGE'
usage: scripts/google-pim-live-smoke.sh --require-live [--token-file <path>]
       scripts/google-pim-live-smoke.sh --compile-only

Runs Brev's Calendar, Contacts, Tasks and Drive services against a disposable
Google account. Missing credentials produce a clean skip and exit 0, or exit 2
with --require-live. With credentials the run still refuses to start without
--require-live. Each step prints PASS, FAIL or SKIP, and NOTE lines tell what
Google answered. Any FAIL exits 1.

The account and the variables are the same as for gmail-live-smoke.sh. One
sign-in covers both:

  scripts/gmail-live-smoke.sh --sign-in --with-pim --token-file <path>

Required:
  BREV_LIVE_GMAIL_REFRESH_TOKEN   refresh token from that sign-in
  BREV_LIVE_GMAIL_CLIENT_ID       Google OAuth client ID the token was issued to

Optional:
  BREV_LIVE_GMAIL_CLIENT_SECRET   client secret, when the OAuth client needs one
  BREV_LIVE_PIM_CALENDAR_ONLY     set to 1 to leave out Contacts, Tasks and Drive

Steps: grant and first sync for each service; events, all-day events and a
repeating event with a changed and a deleted date; contacts with photo and
group; tasks with a subtask; conflicts, offline changes and lost answers; a
Drive file; token renewal, full sync, source removal and cleanup. The step that
moves a series needs a second calendar named "Brev Smoke", made by hand.

Everything carries a random run tag. Events are more than a year away and have
no guests. Only IDs that Google gave this run are changed or deleted.
Allow 15 to 30 minutes, since Google's contact feed is slow. Ctrl-C stops the
steps and still cleans up. The last steps count what still has the run tag.

.env.local is read only when no BREV_LIVE_* variable is set.
--compile-only builds the runner and makes no network calls.
USAGE
}

require_live=0
compile_only=0
token_file=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --require-live) require_live=1; shift ;;
    --compile-only) compile_only=1; shift ;;
    --token-file)
      if [[ $# -lt 2 || ! -f "$2" ]]; then
        echo "google-pim-live-smoke: --token-file needs an existing file" >&2
        exit 2
      fi
      token_file="$2"
      shift 2
      ;;
    -h | --help) usage; exit 0 ;;
    *)
      echo "google-pim-live-smoke: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ $compile_only -eq 1 && $require_live -eq 1 ]]; then
  echo "google-pim-live-smoke: --compile-only cannot be combined with --require-live" >&2
  exit 2
fi

if [[ $compile_only -eq 0 ]]; then
  # .env.local must not replace or complete the account chosen for this run.
  env_file=""
  if [[ -z "$(compgen -v BREV_LIVE_)" ]]; then env_file="$ROOT/.env.local"; fi
  for file in "$env_file" "$token_file"; do
    if [[ -f "$file" ]]; then
      set -a
      # shellcheck disable=SC1090
      source "$file"
      set +a
    fi
  done
  missing=()
  for name in BREV_LIVE_GMAIL_REFRESH_TOKEN BREV_LIVE_GMAIL_CLIENT_ID; do
    [[ -n "${!name:-}" ]] || missing+=("$name")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "google-pim-live-smoke: skipped; missing: ${missing[*]}"
    [[ $require_live -eq 0 ]] || exit 2
    exit 0
  fi
  if [[ $require_live -eq 0 ]]; then
    echo "google-pim-live-smoke: credentials are set; pass --require-live to contact the live account" >&2
    exit 2
  fi
  # The production token refresher reads the client secret from this variable.
  if [[ -n "${BREV_LIVE_GMAIL_CLIENT_SECRET:-}" ]]; then
    export BREV_GOOGLE_OAUTH_CLIENT_SECRET="$BREV_LIVE_GMAIL_CLIENT_SECRET"
  fi
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/brev-google-pim-live-smoke.XXXXXX")"
CACHE_DIR="${TMPDIR:-/tmp}/brev-google-pim-live-smoke-cache"
trap 'rm -rf "$WORK_DIR"' EXIT
SOURCES="$WORK_DIR/Sources/BrevGooglePIMLiveSmoke"
mkdir -p "$SOURCES" "$CACHE_DIR"
cp "$ROOT/scripts/LiveSmokeScope.swift" "$ROOT/scripts/LiveSmokeSupport.swift" "$ROOT/scripts/LiveGmailAccount.swift" \
  "$ROOT/scripts/LiveGoogleSignIn.swift" "$SOURCES/"
cp "$ROOT/scripts/LiveGooglePIMSmoke.swift" "$SOURCES/main.swift"

cat >"$WORK_DIR/Package.swift" <<EOF
// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "BrevGooglePIMLiveSmoke",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "$ROOT/packages/BrevBackend"),
        .package(path: "$ROOT/packages/BrevCalendar"),
        .package(path: "$ROOT/packages/BrevGmail")
    ],
    targets: [
        .executableTarget(
            name: "BrevGooglePIMLiveSmoke",
            dependencies: [
                .product(name: "BrevBackend", package: "BrevBackend"),
                .product(name: "BrevCalendar", package: "BrevCalendar"),
                .product(name: "BrevGmail", package: "BrevGmail")
            ]
        )
    ]
)
EOF

if [[ $compile_only -eq 1 ]]; then
  swift build --package-path "$WORK_DIR" --scratch-path "$CACHE_DIR"
  echo "google-pim-live-smoke: compile check OK"
else
  swift run --package-path "$WORK_DIR" --scratch-path "$CACHE_DIR" BrevGooglePIMLiveSmoke
fi
