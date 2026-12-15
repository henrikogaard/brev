#!/usr/bin/env bash
# Verifies the main-window launch matrix refuses everything but an isolated
# mock test build before it touches any window state or launches anything.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/main-window-launch-matrix.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fake_app() {
  local path="$1" bundle_id="$2"
  mkdir -p "$path/Contents/MacOS"
  cat >"$path/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleExecutable</key><string>Brev</string>
</dict>
</plist>
PLIST
}

# expect_refusal <description> <expected message> <command...>
expect_refusal() {
  local description="$1" needle="$2"
  shift 2
  local output status=0
  output="$("$@" 2>&1)" || status=$?
  if [[ "$status" -ne 2 ]] || ! grep -Fq "$needle" <<<"$output"; then
    echo "error: expected the launch matrix to refuse $description (exit 2, \"$needle\"); got exit $status:" >&2
    echo "$output" >&2
    exit 1
  fi
}

expect_refusal "a missing app argument" "usage:" "$SCRIPT"
expect_refusal "a path that is not a bundle" "usage:" "$SCRIPT" "$TMP/missing.app"

fake_app "$TMP/Brev.app" "eu.brevmail.brev"
expect_refusal "the daily-driver bundle" "not an isolated mock test build" "$SCRIPT" "$TMP/Brev.app"

fake_app "$TMP/Brev Test.app" "eu.brevmail.brev.test.d20261204"
expect_refusal "a dated test build" "not an isolated mock test build" "$SCRIPT" "$TMP/Brev Test.app"

# Checked before any launch, so this never opens the fake bundle.
fake_app "$TMP/Brev Mock.app" "eu.brevmail.brev.test.mock.00000000-0000-0000-0000-000000000000"
expect_refusal "an unknown AI Sidebar state" "unknown AI Sidebar state" \
  env BREV_MATRIX_AI_SIDEBAR=sideways "$SCRIPT" "$TMP/Brev Mock.app"

# A relative bundle path must still match the running executable, which `ps`
# lists by its absolute path. Otherwise every launch reads as a quit and the
# launched apps are never closed. A blank language list keeps a broken match
# from launching anything. The stand-in executable is compiled here: macOS 15
# kills a copy of a system binary such as /bin/sleep (arm64e), even re-signed.
physical_tmp="$(cd "$TMP" && pwd -P)"
printf '#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n' \
  | cc -x c -o "$physical_tmp/Brev Mock.app/Contents/MacOS/Brev" -
"$physical_tmp/Brev Mock.app/Contents/MacOS/Brev" &
sleeper=$!
trap 'kill "$sleeper" 2>/dev/null || true; rm -rf "$TMP"' EXIT
expect_refusal "a relative path to a bundle that is already running" "already running" \
  env BREV_MATRIX_LANGUAGES=" " bash -c 'cd "$1" && "$2" "Brev Mock.app"' _ "$physical_tmp" "$SCRIPT"
kill "$sleeper"
wait "$sleeper" 2>/dev/null || true

echo "test-main-window-launch-matrix.sh: OK"
