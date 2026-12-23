#!/usr/bin/env bash
# Opt-in live JMAP smoke runner for a disposable account.
# No network calls are made without --require-live and the BREV_LIVE_JMAP_* credentials.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
  cat <<'USAGE'
usage: scripts/jmap-live-smoke.sh --require-live [--env-file <path>]
       scripts/jmap-live-smoke.sh --compile-only

Runs Brev's JMAP backend against a disposable account (Fastmail or Stalwart)
through JMAPAccountConnector. Missing credentials produce a clean skip and exit
0, or exit 2 with --require-live. With credentials the run still refuses to
start without --require-live. Each step prints PASS, FAIL or SKIP; any FAIL
exits 1.

Required:
  BREV_LIVE_JMAP_EMAIL         address of the disposable account
  BREV_LIVE_JMAP_TOKEN         API token for that account
  BREV_LIVE_JMAP_SESSION_URL   HTTPS session URL, or the bare server name

Steps: connect, required folders, Inbox listing, draft save, replace and
discard, send to self with an attachment, Send Later when the server supports
it, move to a new folder, move to Trash, permanent delete, cleanup.

The account mails only itself: at most two messages. Everything is tagged with
a random run tag. Only message, draft and folder IDs captured by the run are
deleted. Empty Trash and whole-folder operations are never used.

--env-file sources a mode-600 file with the variables above. .env.local is read
only without --env-file and when no BREV_LIVE_* variable is set.
--compile-only builds the runner and makes no network calls.
USAGE
}

require_live=0
compile_only=0
env_file=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --require-live) require_live=1; shift ;;
    --compile-only) compile_only=1; shift ;;
    --env-file)
      if [[ $# -lt 2 || ! -f "$2" ]]; then
        echo "jmap-live-smoke: --env-file needs an existing file" >&2
        exit 2
      fi
      env_file="$2"
      shift 2
      ;;
    -h | --help) usage; exit 0 ;;
    *)
      echo "jmap-live-smoke: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ $compile_only -eq 1 && $require_live -eq 1 ]]; then
  echo "jmap-live-smoke: --compile-only cannot be combined with --require-live" >&2
  exit 2
fi

if [[ $compile_only -eq 0 ]]; then
  # .env.local must not replace or complete the account chosen for this run.
  if [[ -z "$env_file" && -z "$(compgen -v BREV_LIVE_)" ]]; then env_file="$ROOT/.env.local"; fi
  if [[ -f "$env_file" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$env_file"
    set +a
  fi
  missing=()
  for name in BREV_LIVE_JMAP_EMAIL BREV_LIVE_JMAP_TOKEN BREV_LIVE_JMAP_SESSION_URL; do
    [[ -n "${!name:-}" ]] || missing+=("$name")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "jmap-live-smoke: skipped; missing: ${missing[*]}"
    [[ $require_live -eq 0 ]] || exit 2
    exit 0
  fi
  if [[ $require_live -eq 0 ]]; then
    echo "jmap-live-smoke: credentials are set; pass --require-live to contact the live account" >&2
    exit 2
  fi
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/brev-jmap-live-smoke.XXXXXX")"
CACHE_DIR="${TMPDIR:-/tmp}/brev-jmap-live-smoke-cache"
trap 'rm -rf "$WORK_DIR"' EXIT
SOURCES="$WORK_DIR/Sources/BrevJMAPLiveSmoke"
mkdir -p "$SOURCES" "$CACHE_DIR"
cp "$ROOT/scripts/LiveSmokeScope.swift" "$ROOT/scripts/LiveSmokeSupport.swift" "$SOURCES/"
cp "$ROOT/scripts/LiveJMAPSmoke.swift" "$SOURCES/main.swift"

cat >"$WORK_DIR/Package.swift" <<EOF
// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "BrevJMAPLiveSmoke",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "$ROOT/packages/BrevBackend"),
        .package(path: "$ROOT/packages/BrevJMAP")
    ],
    targets: [
        .executableTarget(
            name: "BrevJMAPLiveSmoke",
            dependencies: [
                .product(name: "BrevBackend", package: "BrevBackend"),
                .product(name: "BrevJMAP", package: "BrevJMAP")
            ]
        )
    ]
)
EOF

if [[ $compile_only -eq 1 ]]; then
  swift build --package-path "$WORK_DIR" --scratch-path "$CACHE_DIR"
  echo "jmap-live-smoke: compile check OK"
else
  swift run --package-path "$WORK_DIR" --scratch-path "$CACHE_DIR" BrevJMAPLiveSmoke
fi
