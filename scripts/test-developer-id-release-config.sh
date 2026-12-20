#!/usr/bin/env bash
# Validate the direct-download Developer ID signing and export policy.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

plist="scripts/export-options-developer-id.plist"
archive_script="scripts/release-archive.sh"
project_file="apps/macOS/Project.swift"
dmg_script="scripts/release-dmg.sh"
release_workflow=".github/workflows/release.yml"
nightly_workflow=".github/workflows/nightly.yml"
signing_action=".github/actions/release-signing/action.yml"

if [[ ! -f "$plist" ]]; then
  echo "ERROR: missing $plist" >&2
  exit 1
fi

if ! grep -Fq 'plutil -extract TeamIdentifier.0 raw -o - "$WORK/profile.plist"' "$signing_action" ||
    grep -Fq 'Entitlements.com-apple-developer-team-identifier.0' "$signing_action"; then
  echo "ERROR: release signing must read and validate TeamIdentifier.0 without leaking a failed plutil probe" >&2
  exit 1
fi

if ! grep -Fq 'IDENTITY_CERT_SHA256=' "$signing_action" ||
    ! grep -Fq 'PROFILE_CERT_SHA256=' "$signing_action" ||
    ! grep -Fq 'Developer ID certificate and provisioning profile do not match' "$signing_action"; then
  echo "ERROR: release signing must fail closed on a certificate/profile fingerprint mismatch" >&2
  exit 1
fi

if ! grep -Fq 'Developer ID certificate and widget provisioning profile do not match' "$signing_action" ||
    ! grep -Fq 'widget-profile-base64: ${{ secrets.BREV_MACOS_WIDGET_PROFILE_STABLE_BASE64 }}' "$release_workflow" ||
    ! grep -Fq 'widget-profile-base64: ${{ secrets.BREV_MACOS_WIDGET_PROFILE_NIGHTLY_BASE64 }}' "$nightly_workflow"; then
  echo "ERROR: release signing must install a matching Developer ID profile for the widget extension" >&2
  exit 1
fi

if grep -Fq "sed -e :a" "$release_workflow" ||
    ! grep -Fq 'lines[++count]=$0' "$release_workflow"; then
  echo "ERROR: release notes extraction must use the portable awk-only trim path" >&2
  exit 1
fi

if ! grep -Fq 'BREV_GOOGLE_OAUTH_MACOS_CLIENT_ID: ${{ secrets.BREV_GOOGLE_OAUTH_MACOS_CLIENT_ID }}' "$release_workflow" ||
    ! grep -Fq 'BREV_GOOGLE_OAUTH_CLIENT_SECRET: ${{ secrets.BREV_GOOGLE_OAUTH_CLIENT_SECRET }}' "$release_workflow"; then
  echo "ERROR: the release archive must receive the configured Google OAuth values" >&2
  exit 1
fi

if ! grep -Fq 'BREV_GOOGLE_OAUTH_MACOS_CLIENT_ID: ${{ secrets.BREV_GOOGLE_OAUTH_MACOS_CLIENT_ID }}' "$nightly_workflow" ||
    ! grep -Fq 'BREV_GOOGLE_OAUTH_CLIENT_SECRET: ${{ secrets.BREV_GOOGLE_OAUTH_CLIENT_SECRET }}' "$nightly_workflow"; then
  echo "ERROR: the nightly archive must receive the configured Google OAuth values" >&2
  exit 1
fi

if ! grep -Fq -- 'gh run list' "$nightly_workflow" ||
    ! grep -Fq -- '--repo "$GITHUB_REPOSITORY"' "$nightly_workflow" ||
    ! grep -Fq -- '--workflow Build' "$nightly_workflow" ||
    ! grep -Fq -- '--commit "$SHA"' "$nightly_workflow"; then
  echo "ERROR: the no-checkout nightly plan must scope gh run list to GITHUB_REPOSITORY" >&2
  exit 1
fi

for workflow in "$release_workflow" "$nightly_workflow"; do
  for key in BREV_GOOGLE_API_KEY BREV_GOOGLE_APP_ID BREV_MICROSOFT_OAUTH_CLIENT_ID; do
    if ! grep -Fq "$key: \${{ secrets.$key }}" "$workflow"; then
      echo "ERROR: $workflow must receive $key" >&2
      exit 1
    fi
  done
done

plutil -lint "$plist" >/dev/null

require_value() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(plutil -extract "$key" raw -o - "$plist" 2>/dev/null || true)"
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: ${key}: expected '${expected}', got '${actual:-<missing>}'" >&2
    exit 1
  fi
}

require_value method developer-id
require_value destination export
require_value teamID 45AD7E7G5G
require_value signingStyle manual
require_value signingCertificate "Developer ID Application"
require_value 'provisioningProfiles.eu\.brevmail\.brev' "Brev Stable Developer ID CI Distribution"

nightly_plist="scripts/export-options-developer-id-nightly.plist"
if [[ ! -f "$nightly_plist" ]]; then
  echo "ERROR: missing $nightly_plist" >&2
  exit 1
fi
plutil -lint "$nightly_plist" >/dev/null

require_nightly_value() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(plutil -extract "$key" raw -o - "$nightly_plist" 2>/dev/null || true)"
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: nightly ${key}: expected '${expected}', got '${actual:-<missing>}'" >&2
    exit 1
  fi
}

require_nightly_value method developer-id
require_nightly_value destination export
require_nightly_value teamID 45AD7E7G5G
require_nightly_value signingStyle manual
require_nightly_value signingCertificate "Developer ID Application"
require_nightly_value 'provisioningProfiles.eu\.brevmail\.brev\.nightly' "Brev Nightly Developer ID CI Distribution"

if ! grep -q 'BREV_MACOS_PROVISIONING_PROFILE_SPECIFIER_NIGHTLY' "$archive_script" ||
    ! grep -q 'Brev Nightly Developer ID CI Distribution' "$archive_script"; then
  echo "ERROR: release archive must support the nightly provisioning profile specifier" >&2
  exit 1
fi

if ! grep -Fq '"CODE_SIGN_STYLE": "Manual"' "$project_file" ||
    ! grep -Fq '"PROVISIONING_PROFILE_SPECIFIER": "$(BREV_PROVISIONING_PROFILE_SPECIFIER)"' "$project_file" ||
    grep -Fq '  PROVISIONING_PROFILE_SPECIFIER="$PROFILE_SPECIFIER"' "$archive_script" ||
    grep -Fq '  CODE_SIGN_IDENTITY="$BREV_SIGNING_IDENTITY"' "$archive_script" ||
    grep -Fq '  DEVELOPMENT_TEAM="$BREV_TEAM_ID"' "$archive_script" ||
    grep -Fq 'CODE_SIGN_STYLE=Manual' "$archive_script"; then
  echo "ERROR: Developer ID profile settings must be scoped to the BrevMacOS app target" >&2
  exit 1
fi

python3 - "$project_file" "apps/macOS/BrevMacOS.xcodeproj/project.pbxproj" <<'PY'
import re
import sys
from pathlib import Path

project_swift = Path(sys.argv[1]).read_text(encoding="utf-8")
pbxproj = Path(sys.argv[2]).read_text(encoding="utf-8")

for helper_name in ("BrevMCPHelper", "BrevAgentBridge"):
    helper_match = re.search(
        rf'\.target\(\s*\n\s*name:\s*"{helper_name}"[\s\S]*?(?=\n\s*\.target\(|\n\s*\],\n\s*schemes:)',
        project_swift,
    )
    if not helper_match:
        sys.exit(f"ERROR: {helper_name} target block not found in apps/macOS/Project.swift")
    helper_block = helper_match.group(0)
    base_match = re.search(r'base:\s*\[([\s\S]*?)\]', helper_block)
    base_body = re.sub(r'/\*[\s\S]*?\*/', '', base_match.group(1)) if base_match else ""
    base_body = re.sub(r'//.*', '', base_body)
    if not re.search(r'^\s*"SKIP_INSTALL"\s*:\s*"YES"\s*,?\s*$', base_body, re.MULTILINE):
        sys.exit(
            f'ERROR: {helper_name} must set "SKIP_INSTALL": "YES" in base settings so '
            "xcodebuild archive produces an Application Archive rather than a Generic Xcode Archive"
        )

    config_list = re.search(
        rf'/\* Build configuration list for PBXNativeTarget "{helper_name}" \*/ = \{{[\s\S]*?buildConfigurations = \(([\s\S]*?)\);',
        pbxproj,
    )
    if not config_list:
        sys.exit(f"ERROR: {helper_name} configuration list not found in BrevMacOS.xcodeproj/project.pbxproj")
    config_ids = re.findall(r'([0-9A-F]{24})\s*/\*\s*(Debug|Release)\s*\*/', config_list.group(1))
    if len(config_ids) < 2:
        sys.exit(f"ERROR: expected Debug and Release configurations for {helper_name} in project.pbxproj")
    for config_id, config_name in config_ids:
        cfg_match = re.search(
            rf'{config_id}\s*/\*\s*{config_name}\s*\*/\s*=\s*\{{[\s\S]*?buildSettings = \{{([\s\S]*?)\}};',
            pbxproj,
        )
        cfg_body = re.sub(r'/\*[\s\S]*?\*/', '', cfg_match.group(1)) if cfg_match else ""
        cfg_body = re.sub(r'//.*', '', cfg_body)
        skip_values = re.findall(r'^\s*SKIP_INSTALL\s*=\s*([^;\s]+)\s*;\s*$', cfg_body, re.MULTILINE)
        if skip_values != ["YES"]:
            sys.exit(
                f"ERROR: {helper_name} {config_name} configuration in project.pbxproj must set SKIP_INSTALL = YES;"
            )
PY

if ! grep -q 'BREV_APP_BUNDLE_ID=eu.brevmail.brev.nightly' "$archive_script" ||
    ! grep -q 'BREV_RELEASE_RING' "$archive_script"; then
  echo "ERROR: release archive must inject the nightly ring overrides" >&2
  exit 1
fi

if ! grep -q 'export-options-developer-id-nightly.plist' "$dmg_script" ||
    ! grep -q 'Brev-Nightly-' "$dmg_script"; then
  echo "ERROR: release packaging must select the nightly export options and DMG name" >&2
  exit 1
fi

if ! grep -q 'ENABLE_HARDENED_RUNTIME=YES' "$archive_script"; then
  echo "ERROR: release archive must enable hardened runtime for notarization" >&2
  exit 1
fi

if ! grep -q 'BREV_SPARKLE_PUBLIC_ED_KEY' "$archive_script" ||
    ! grep -q '44-character base64 Sparkle EdDSA public key' "$archive_script"; then
  echo "ERROR: release archive must require a real Sparkle public key" >&2
  exit 1
fi

if ! grep -Fq '[[ -z "${BREV_BUILD_NUMBER:-}" ]]' "$archive_script" ||
    ! grep -Fq 'CURRENT_PROJECT_VERSION="$BREV_BUILD_NUMBER"' "$archive_script"; then
  echo "ERROR: release archive must require and pass an explicit monotonic build number" >&2
  exit 1
fi

release_env=(
  env
  BREV_SIGNING_IDENTITY="Developer ID Application: Test (AAAAAAAAAA)"
  BREV_TEAM_ID="AAAAAAAAAA"
  BREV_MACOS_PROVISIONING_PROFILE_SPECIFIER="Test Developer ID Profile"
  BREV_SPARKLE_PUBLIC_ED_KEY="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
  BREV_GOOGLE_OAUTH_MACOS_CLIENT_ID="test.apps.googleusercontent.com"
  BREV_GOOGLE_OAUTH_CLIENT_SECRET="test-client-credential"
)

# Exercise the real script without loading a developer's .env.local over fixtures.
archive_fixture="$(mktemp -d "${TMPDIR:-/tmp}/brev-release-config.XXXXXX")"
trap 'rm -rf "$archive_fixture"' EXIT
mkdir -p "$archive_fixture/scripts"
cp "$archive_script" "$archive_fixture/scripts/release-archive.sh"
fixture_script="$archive_fixture/scripts/release-archive.sh"

if "${release_env[@]}" BREV_BUILD_NUMBER=0 "$fixture_script" --dry-run >/dev/null 2>&1; then
  echo "ERROR: release archive accepted a non-positive build number" >&2
  exit 1
fi

if ! "${release_env[@]}" BREV_BUILD_NUMBER=5 "$fixture_script" --dry-run >/dev/null; then
  echo "ERROR: release archive rejected a valid explicit build number" >&2
  exit 1
fi

microsoft_client_id="11111111-2222-3333-4444-555555555555"
for ring in stable nightly; do
  archive_command="$("${release_env[@]}" BREV_BUILD_NUMBER=5 \
    BREV_MICROSOFT_OAUTH_CLIENT_ID="$microsoft_client_id" "$fixture_script" --ring "$ring" --dry-run)"
  if [[ "$archive_command" != *"BREV_MICROSOFT_OAUTH_CLIENT_ID=$microsoft_client_id"* ]]; then
    echo "ERROR: $ring archive must forward the Microsoft OAuth client ID to xcodebuild" >&2
    exit 1
  fi
done

if ! grep -Fq 'codesign --force --sign "$BREV_SIGNING_IDENTITY" --timestamp "$DMG_PATH"' "$dmg_script"; then
  echo "ERROR: release packaging must sign the DMG before notarization" >&2
  exit 1
fi

if ! grep -Fq 'rm -f "$DMG_PATH" "$DMG_PATH.sha256"' "$dmg_script"; then
  echo "ERROR: release packaging must remove stale DMG/checksum outputs before rebuilding" >&2
  exit 1
fi

if ! grep -Fq 'DMG asset: \`$ASSET_NAME\`' scripts/release-draft-fill.sh ||
    ! grep -Fq 'SHA-256: \`$CHECKSUM_DIGEST\`' scripts/release-draft-fill.sh; then
  echo "ERROR: release draft fill must cross-check asset naming and checksum readback" >&2
  exit 1
fi

picker_command="$("${release_env[@]}" BREV_BUILD_NUMBER=5 \
  BREV_GOOGLE_API_KEY="picker-should-not-print" BREV_GOOGLE_APP_ID="123456789" \
  "$fixture_script" --dry-run)"
if [[ "$picker_command" != *"BREV_GOOGLE_APP_ID=123456789"* || "$picker_command" == *"picker-should-not-print"* ]]; then
  echo "ERROR: archive must forward the project number without printing the Picker key" >&2
  exit 1
fi

python3 scripts/test-release-dispatch.py

echo "test-developer-id-release-config.sh: OK"

exit 0
