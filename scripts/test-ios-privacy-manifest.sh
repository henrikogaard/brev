#!/usr/bin/env bash
# Validate the iOS privacy manifests required for App Store uploads.
#
# Apple wants a manifest in every bundle whose executable uses a required-reason
# API. The app's manifest covers its own sources and the packages linked into it;
# an extension with such an API needs its own.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

project="apps/iOS/Project.swift"
app_manifest="apps/iOS/Resources/PrivacyInfo.xcprivacy"
share_manifest="apps/iOS/BrevShareExtension/Resources/PrivacyInfo.xcprivacy"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

# uses PATTERN PATH... — whether shipped iOS source mentions a required-reason API.
uses() {
  local pattern="$1"
  shift
  local source paths=()
  for source in "$@"; do paths+=("$source/*.swift"); done
  git grep -qE "$pattern" -- "${paths[@]}" ':(exclude)packages/*/Tests/*'
}

# declares MANIFEST CATEGORY REASON — whether the reason sits under that category.
declares() {
  plutil -extract NSPrivacyAccessedAPITypes json -o - "$1" |
    /usr/bin/python3 -c '
import json, sys
category, reason = sys.argv[1:]
sys.exit(not any(
    entry.get("NSPrivacyAccessedAPIType") == category
    and reason in entry.get("NSPrivacyAccessedAPITypeReasons", [])
    for entry in json.load(sys.stdin)
))' "NSPrivacyAccessedAPICategory$2" "$3"
}

timestamps='contentModificationDate|creationDateKey|\.modificationDate|\.creationDate'
boot_time='systemUptime|mach_absolute_time'
defaults='UserDefaults|@AppStorage'

# check_manifest MANIFEST SOURCE_PATH...
check_manifest() {
  local manifest="$1"
  shift

  [[ -f "$manifest" ]] || fail "missing $manifest"
  if git check-ignore -q "$manifest"; then
    fail "$manifest is ignored and cannot be committed"
  fi
  plutil -lint "$manifest" >/dev/null

  local tracking collected
  tracking="$(plutil -extract NSPrivacyTracking raw -o - "$manifest" 2>/dev/null || true)"
  [[ "$tracking" == "false" ]] ||
    fail "$manifest: expected NSPrivacyTracking=false, got '${tracking:-<missing>}'"
  collected="$(plutil -extract NSPrivacyCollectedDataTypes json -o - "$manifest" 2>/dev/null || true)"
  [[ "$collected" == "[]" ]] ||
    fail "$manifest: expected an empty NSPrivacyCollectedDataTypes array"

  if uses "$timestamps" "$@" && ! declares "$manifest" FileTimestamp C617.1; then
    fail "$manifest: missing C617.1 reason for app-container file metadata"
  fi
  if uses "$boot_time" "$@" && ! declares "$manifest" SystemBootTime 35F9.1; then
    fail "$manifest: missing 35F9.1 reason for measuring elapsed time"
  fi
  if uses "$defaults" "$@" && ! declares "$manifest" UserDefaults CA92.1; then
    fail "$manifest: missing CA92.1 reason for the app's own settings"
  fi

  grep -q "\"${manifest#apps/iOS/}\"" "$project" ||
    fail "$project does not bundle $manifest"
}

check_manifest "$app_manifest" apps/iOS/Sources packages
check_manifest "$share_manifest" apps/iOS/BrevShareExtension

# The other extensions have no manifest because they use none of these APIs.
for sources in apps/iOS/BrevNotificationContent apps/iOS/BrevMailWidgets packages/BrevWidgets/Sources; do
  if uses "$timestamps|$boot_time|$defaults" "$sources"; then
    fail "$sources now uses a required-reason API; give that extension a PrivacyInfo.xcprivacy"
  fi
done

echo "test-ios-privacy-manifest.sh: OK"
