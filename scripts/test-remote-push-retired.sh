#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLIST_BUDDY="/usr/libexec/PlistBuddy"
VERIFY_FIXTURE="$(mktemp -d)"
trap 'rm -rf "$VERIFY_FIXTURE"' EXIT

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

# iOS builds carry opt-in aps-environment + remote-notification background mode,
# and registerForRemoteNotifications() MUST remain gated behind PushRelaySettings opt-in.
IOS_ENTITLEMENTS="$ROOT/apps/iOS/Resources/BrevIOS.entitlements"
IOS_INFO_PLIST="$ROOT/apps/iOS/Resources/Info.plist"
IOS_APP_SWIFT="$ROOT/apps/iOS/Sources/BrevApp.swift"
if ! "$PLIST_BUDDY" -c "Print :aps-environment" "$IOS_ENTITLEMENTS" >/dev/null 2>&1; then
  echo "test-remote-push-retired.sh: apps/iOS/Resources/BrevIOS.entitlements missing aps-environment" >&2
  exit 1
fi
if ! "$PLIST_BUDDY" -c "Print :UIBackgroundModes" "$IOS_INFO_PLIST" 2>/dev/null | grep -q "remote-notification"; then
  echo "test-remote-push-retired.sh: apps/iOS/Resources/Info.plist missing remote-notification background mode" >&2
  exit 1
fi
if ! grep -q "pushSettings.isEnabled" "$IOS_APP_SWIFT"; then
  echo "test-remote-push-retired.sh: apps/iOS/Sources/BrevApp.swift must gate APNs registration on PushRelaySettings opt-in" >&2
  exit 1
fi

for retired_file in \
  "$ROOT/apps/macOS/Resources/BrevMacOSPush.entitlements" \
  "$ROOT/packages/BrevBackend/Sources/BrevBackend/APNSTokenStore.swift" \
  "$ROOT/packages/BrevBackend/Tests/BrevBackendTests/PushNotificationRegistrationPolicyTests.swift" \
  "$ROOT/packages/BrevBackend/Tests/BrevBackendTests/RemotePushRegistrationCoordinatorPolicyTests.swift" \
  "$ROOT/scripts/test-macos-push-entitlements.sh" \
  "$ROOT/scripts/test-ios-push-entitlements.sh" \
  "$ROOT/scripts/verify-ios-apns-app.sh"; do
  if [[ -e "$retired_file" ]]; then
    echo "test-remote-push-retired.sh: retired file remains at ${retired_file#$ROOT/}" >&2
    exit 1
  fi
done

if rg -n \
  'registerForRemoteNotifications|didRegisterForRemoteNotificationsWithDeviceToken' \
  "$ROOT/apps/macOS" "$ROOT/packages" \
  --glob '*.swift' --glob '!**/.build/**'; then
  echo "test-remote-push-retired.sh: macOS app or packages must not invoke APNs registration" >&2
  exit 1
fi

if rg -n \
  'APNSTokenStore|PushNotificationRegistering|PushRegistrationCoordinator|RemotePushCoordinator|RemotePushRegistrationCoordinator|PushNotificationRegistrationPolicy|\.pushNotifications' \
  "$ROOT/apps" "$ROOT/packages" \
  --glob '*.swift' --glob '!**/.build/**'; then
  echo "test-remote-push-retired.sh: production or test Swift still references retired remote push symbols" >&2
  exit 1
fi

if rg -n 'BrevMacOSPush|BREV_APS_ENVIRONMENT' \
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
