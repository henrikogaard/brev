#!/bin/bash
# Exercise refusals with a private home, no credentials and no real native tools.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" BREV_ENV_FILE=/dev/null
mkdir -p "$HOME/.local/bin"
for tool in xcodebuild swift open osascript tuist xcrun mise security ps defaults; do
  printf '%s\n' '#!/bin/sh' 'echo "$0" >> "$HOME/unexpected"' 'exit 90' > "$HOME/.local/bin/$tool"
  chmod +x "$HOME/.local/bin/$tool"
done
export PATH="$HOME/.local/bin:$PATH"

refused() {
  local output status=0
  output="$("$@" 2>&1)" || status=$?
  if [[ "$status" != 77 || "$output" != *'disabled on this personal Mac'* || -f "$HOME/unexpected" ]]; then
    echo "Expected refusal before native activity in $1, got status $status" >&2
    exit 1
  fi
}

# A development host can pass the gate. Both guard signals work independently.
unset LOCAL_JOB_ACTIVE
/bin/bash "$root/scripts/require-native-host.sh"
LOCAL_JOB_ACTIVE=1 refused /bin/bash "$root/scripts/require-native-host.sh"
touch "$HOME/.local/bin/local-job"
refused "$root/script/build_and_run.sh" --mock --verify
refused "$root/script/build_and_run.sh" --isolated-mock --build-only
refused "$root/script/build_and_run.sh" --mock --print-config
refused "$root/scripts/test-build-run-env.sh"
refused "$root/scripts/prepare-xcode-workspace.sh" --open
refused "$root/scripts/ios-simulator-destination.sh"
refused "$root/scripts/desktop-compact-layout-check.sh" --runtime
refused "$root/scripts/imap-smtp-local-smoke.sh"
echo "test-native-host: OK"
