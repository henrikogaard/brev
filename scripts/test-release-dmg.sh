#!/usr/bin/env bash
# Exercise both packaging paths with a fake export and real disk images.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/brev-dmg-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/scripts" "$WORK/bin"
cp "$ROOT/scripts/release-dmg.sh" "$ROOT/scripts/release-artifact-verify.sh" \
  "$ROOT/scripts/verify-dmg-contents.py" "$WORK/scripts/"

cat > "$WORK/bin/xcodebuild" <<'SH'
#!/bin/bash
set -eu
while [[ $# -gt 0 ]]; do
  case "$1" in
    -exportPath) export_dir="$2"; shift 2 ;;
    *) shift ;;
  esac
done
mkdir -p "$export_dir/$TEST_APP/Contents"
printf '<plist version="1.0"><dict><key>DTSDKName</key><string>macosx26.6</string></dict></plist>\n' \
  > "$export_dir/$TEST_APP/Contents/Info.plist"
touch "$export_dir/DistributionSummary.plist" "$export_dir/ExportOptions.plist" "$export_dir/Packaging.log"
SH
chmod +x "$WORK/bin/xcodebuild"

verify_test_dmg() {
  local dmg="$1" log="$WORK/verify.log" status
  local verify=(bash "$WORK/scripts/release-artifact-verify.sh" --skip-gatekeeper --skip-stapler)
  if "${verify[@]}" --dmg-path "$dmg" 2>"$log"; then
    cat "$log" >&2
    return 0
  else
    status=$?
  fi
  cat "$log" >&2
  # A freshly created image can stay busy for all of the verifier's mount attempts.
  # Retry only that failure on a new file, retaining the original checksum.
  if ! grep -Fqx 'hdiutil: attach failed - Resource temporarily unavailable' "$log"; then
    return "$status"
  fi
  echo "Retrying the test mount on a fresh copy of $(basename "$dmg")" >&2
  cp "$dmg" "$WORK/retry.dmg"
  "${verify[@]}" --dmg-path "$WORK/retry.dmg" --checksum-path "$dmg.sha256"
}

# Exclude Homebrew's optional create-dmg for the fallback run.
export PATH="$WORK/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export TEST_APP="Brev.app"
bash "$WORK/scripts/release-dmg.sh" --skip-notarize --version 1.2.3
verify_test_dmg "$WORK/build/release/Brev-1.2.3.dmg"

# Model create-dmg's --app-drop-link behavior, asserting the staging contract.
cat > "$WORK/bin/create-dmg" <<'SH'
#!/bin/bash
set -eu
for arg in "$@"; do
  previous="${last:-}"
  last="$arg"
done
src="$last"
dmg="$previous"
[[ "$(find "$src" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" == 1 ]]
[[ -d "$src/$TEST_APP" ]]
[[ " $* " == *" --app-drop-link 430 180 "* ]]
ln -s /Applications "$src/Applications"
status=0
for attempt in 1 2 3 4 5; do
  rm -f "$dmg"
  if hdiutil create -volname "Brev Nightly Test" -srcfolder "$src" -format UDZO "$dmg"; then
    exit 0
  else
    status=$?
  fi
  sleep "$attempt"
done
exit "$status"
SH
chmod +x "$WORK/bin/create-dmg"
export TEST_APP="Brev Nightly.app"
bash "$WORK/scripts/release-dmg.sh" --ring nightly --skip-notarize --version 1.2.3-nightly.20261008
verify_test_dmg "$WORK/build/release/Brev-Nightly-20261008.dmg"

# Both packaging paths above exercise real mounts. Test each malformed layout
# directly so disk-image service contention cannot mask the expected rejection.
mkdir -p "$WORK/bad/Brev.app/Contents"
printf '<plist version="1.0"><dict><key>DTSDKName</key><string>macosx26.6</string></dict></plist>\n' \
  > "$WORK/bad/Brev.app/Contents/Info.plist"
for defect in missing-shortcut wrong-shortcut export-log old-sdk missing-licence; do
  expected_error=""
  case "$defect" in
    missing-shortcut)
      expected_error="Unexpected DMG contents"
      ;;
    wrong-shortcut)
      ln -s /tmp "$WORK/bad/Applications"
      expected_error="DMG must contain an Applications symlink"
      ;;
    export-log)
      rm "$WORK/bad/Applications"
      ln -s /Applications "$WORK/bad/Applications"
      touch "$WORK/bad/Packaging.log"
      expected_error="Unexpected DMG contents"
      ;;
    old-sdk)
      # A macOS 15 SDK build ships without the macOS 26 design (ADR-0080).
      rm "$WORK/bad/Packaging.log"
      printf '<plist version="1.0"><dict><key>DTSDKName</key><string>macosx15.5</string></dict></plist>\n' \
        > "$WORK/bad/Brev.app/Contents/Info.plist"
      expected_error="built with the macosx15.5 SDK"
      ;;
    missing-licence)
      printf '<plist version="1.0"><dict><key>DTSDKName</key><string>macosx26.6</string></dict></plist>\n' \
        > "$WORK/bad/Brev.app/Contents/Info.plist"
      mkdir -p "$WORK/bad/Brev.app/Contents/Frameworks/Sparkle.framework"
      expected_error="does not include Sparkle-LICENSE.txt"
      ;;
  esac
  if python3 "$WORK/scripts/verify-dmg-contents.py" "$WORK/bad" > "$WORK/$defect.log" 2>&1; then
    echo "ERROR: accepted $defect layout" >&2
    exit 1
  fi
  if ! grep -Fq "$expected_error" "$WORK/$defect.log"; then
    echo "ERROR: $defect did not fail with expected message ($expected_error); verifier log:" >&2
    cat "$WORK/$defect.log" >&2
    exit 1
  fi
done
# The same app passes once the licence is in a package resource bundle.
mkdir -p "$WORK/bad/Brev.app/Contents/Resources/BrevSettings_BrevSettings.bundle/Contents/Resources"
touch "$WORK/bad/Brev.app/Contents/Resources/BrevSettings_BrevSettings.bundle/Contents/Resources/Sparkle-LICENSE.txt"
python3 "$WORK/scripts/verify-dmg-contents.py" "$WORK/bad"
echo "test-release-dmg.sh: OK"
