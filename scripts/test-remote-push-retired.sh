#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLIST_BUDDY="/usr/libexec/PlistBuddy"
VERIFY_FIXTURE="$(mktemp -d)"
trap 'rm -rf "$VERIFY_FIXTURE"' EXIT

if ! command -v rg >/dev/null 2>&1; then
  echo "test-remote-push-retired.sh: ripgrep (rg) is required" >&2
  exit 1
fi

# Fails closed: returns 0 on a match, 1 on no match, and exits the script on any
# other rg status (bad pattern, unreadable path) so a broken scan never passes.
rg_finds() {
  local status=0
  rg "$@" || status=$?
  case $status in
    0) return 0 ;;
    1) return 1 ;;
    *)
      echo "test-remote-push-retired.sh: rg failed with status $status" >&2
      exit 1
      ;;
  esac
}

# Developer ID macOS builds MUST NEVER embed aps-environment (AMFI rejects them).
for entitlements in \
  "$ROOT/apps/macOS/Resources/BrevMacOS.entitlements" \
  "$ROOT/apps/macOS/Resources/BrevMacOSRelease.entitlements"; do
  if [[ ! -f "$entitlements" ]]; then
    echo "test-remote-push-retired.sh: missing ${entitlements#$ROOT/}" >&2
    exit 1
  fi
  for key in aps-environment com.apple.developer.aps-environment; do
    if "$PLIST_BUDDY" -c "Print :$key" "$entitlements" >/dev/null 2>&1; then
      echo "test-remote-push-retired.sh: ${entitlements#$ROOT/} still contains $key" >&2
      exit 1
    fi
  done
done

# The closed-app push relay is retired (#428): iOS carries no APNs entitlement
# and no remote-notification background mode. Background fetch stays, because
# BGAppRefreshTask drives local new-mail alerts.
IOS_ENTITLEMENTS="$ROOT/apps/iOS/Resources/BrevIOS.entitlements"
IOS_INFO_PLIST="$ROOT/apps/iOS/Resources/Info.plist"
for key in aps-environment com.apple.developer.aps-environment; do
  if "$PLIST_BUDDY" -c "Print :$key" "$IOS_ENTITLEMENTS" >/dev/null 2>&1; then
    echo "test-remote-push-retired.sh: apps/iOS/Resources/BrevIOS.entitlements still contains $key" >&2
    exit 1
  fi
done
IOS_BACKGROUND_MODES="$("$PLIST_BUDDY" -c "Print :UIBackgroundModes" "$IOS_INFO_PLIST" 2>/dev/null || true)"
if grep -q "remote-notification" <<<"$IOS_BACKGROUND_MODES"; then
  echo "test-remote-push-retired.sh: apps/iOS/Resources/Info.plist still declares the remote-notification background mode" >&2
  exit 1
fi
if ! grep -qx '[[:space:]]*fetch' <<<"$IOS_BACKGROUND_MODES"; then
  echo "test-remote-push-retired.sh: apps/iOS/Resources/Info.plist lost the fetch background mode local alerts need" >&2
  exit 1
fi

for retired_file in \
  "$ROOT/apps/macOS/Resources/BrevMacOSPush.entitlements" \
  "$ROOT/packages/BrevBackend/Sources/BrevBackend/APNSTokenStore.swift" \
  "$ROOT/packages/BrevBackend/Tests/BrevBackendTests/PushNotificationRegistrationPolicyTests.swift" \
  "$ROOT/packages/BrevBackend/Tests/BrevBackendTests/RemotePushRegistrationCoordinatorPolicyTests.swift" \
  "$ROOT/scripts/test-macos-push-entitlements.sh" \
  "$ROOT/scripts/test-ios-push-entitlements.sh" \
  "$ROOT/scripts/verify-ios-apns-app.sh" \
  "$ROOT/tools/push-wake-relay" \
  "$ROOT/docs/design/push-wake-relay.md" \
  "$ROOT/packages/BrevBackend/Sources/BrevBackend/PushRelayClient.swift" \
  "$ROOT/packages/BrevBackend/Sources/BrevBackend/PushRelayModels.swift" \
  "$ROOT/packages/BrevBackend/Sources/BrevBackend/PushWatchManaging.swift" \
  "$ROOT/packages/BrevMail/Sources/BrevMail/PushWakeCoordinator.swift" \
  "$ROOT/packages/BrevSettings/Sources/BrevSettings/PushRelaySettings.swift" \
  "$ROOT/packages/BrevSettings/Sources/BrevSettings/PushRelaySecretStore.swift" \
  "$ROOT/packages/BrevSettings/Sources/BrevSettings/PushRelayRegistrationController.swift" \
  "$ROOT/packages/BrevSettings/Sources/BrevSettings/Sections/PushRelaySettingsGroup.swift"; do
  if [[ -e "$retired_file" ]]; then
    echo "test-remote-push-retired.sh: retired file remains at ${retired_file#$ROOT/}" >&2
    exit 1
  fi
done

if rg_finds -n \
  'registerForRemoteNotifications|didRegisterForRemoteNotificationsWithDeviceToken|didReceiveRemoteNotification' \
  "$ROOT/apps" "$ROOT/packages" \
  --glob '*.swift' --glob '!**/.build/**'; then
  echo "test-remote-push-retired.sh: apps or packages must not register for or handle APNs remote notifications" >&2
  exit 1
fi

# `\b` lets the local upgrade cleanup (`RetiredPushRelayCleanup`) through.
if rg_finds -n \
  '\b(PushRelay|PushWake|PushWatch|PushDeviceToken)|brevPushRelay|JMAPWebPush|PushSubscription/set' \
  "$ROOT/apps" "$ROOT/packages" \
  --glob '*.swift' --glob '!**/.build/**'; then
  echo "test-remote-push-retired.sh: push relay, JMAP WebPush, or push watch code returned" >&2
  exit 1
fi

if rg_finds -n \
  'users\.watch|/watch"|/stop"|watchMailbox|stopWatch|GmailWatch|GmailPubSubTopic' \
  "$ROOT/apps" "$ROOT/packages" \
  --glob '*.swift' --glob '!**/.build/**'; then
  echo "test-remote-push-retired.sh: Gmail users.watch wiring returned" >&2
  exit 1
fi

if rg_finds -n \
  'APNSTokenStore|PushNotificationRegistering|PushRegistrationCoordinator|RemotePushCoordinator|RemotePushRegistrationCoordinator|PushNotificationRegistrationPolicy|\.pushNotifications' \
  "$ROOT/apps" "$ROOT/packages" \
  --glob '*.swift' --glob '!**/.build/**'; then
  echo "test-remote-push-retired.sh: production or test Swift still references retired remote push symbols" >&2
  exit 1
fi

if rg_finds -n 'BrevMacOSPush|BREV_APS_ENVIRONMENT' \
  "$ROOT/apps" "$ROOT/script" "$ROOT/scripts" \
  --glob '!test-remote-push-retired.sh'; then
  echo "test-remote-push-retired.sh: build tooling still references remote push configuration" >&2
  exit 1
fi

mkdir -p "$VERIFY_FIXTURE/Brev.app/Contents" "$VERIFY_FIXTURE/bin"
cat >"$VERIFY_FIXTURE/Brev.app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>eu.brevmail.brev</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>3</string>
</dict>
</plist>
EOF
cat >"$VERIFY_FIXTURE/bin/codesign" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--verify" ]]; then
  exit 0
fi
if [[ "${1:-}" == "-d" ]]; then
  exit 1
fi
exit 1
EOF
chmod +x "$VERIFY_FIXTURE/bin/codesign"

if verify_output="$(
  PATH="$VERIFY_FIXTURE/bin:$PATH" \
    "$ROOT/scripts/release-installed-verify.sh" \
    --app-path "$VERIFY_FIXTURE/Brev.app" \
    --skip-gatekeeper 2>&1
)"; then
  echo "test-remote-push-retired.sh: entitlement inspection failure unexpectedly passed" >&2
  exit 1
fi
if [[ "$verify_output" != *"could not inspect embedded entitlements"* ]]; then
  echo "test-remote-push-retired.sh: entitlement inspection failure was not diagnosed" >&2
  exit 1
fi

echo "test-remote-push-retired.sh: OK"
