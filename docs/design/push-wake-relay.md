# Zero-Content Wake Relay & Opt-In iOS Closed-App Push

> User-facing privacy guarantee: [PRIVACY.md](../../PRIVACY.md)
> Reference deployable worker: [tools/push-wake-relay/](../../tools/push-wake-relay/)

## Design Goal

Deliver near-instant closed-app mail wakes on iOS (matching cloud-backed mail apps) while upholding Brev's core privacy invariant: **zero Brev-operated mail proxy, zero stored OAuth tokens or mail passwords, and zero message content leaving the user's mail provider or device**.

## Platform Boundaries

| Platform | Live delivery while running | Closed-app wakes | APNs entitlement? |
| --- | --- | --- | --- |
| **macOS (Developer ID / Sparkle)** | IMAP `IDLE`, JMAP SSE, 20 s Gmail `history.list` (or opt-in ~1–2 s `imap.gmail.com` `IDLE` doorbell), 45 s Graph `messages/delta`; windowless background mode via `AppSession` | Optional JMAP WebPush or `NSBackgroundActivityScheduler` refresh | **NEVER** (`BrevMacOS.entitlements` and `BrevMacOSRelease.entitlements` are mechanically verified to forbid `aps-environment` so AMFI never rejects Developer ID builds) |
| **iOS (App Store / TestFlight)** | Live sync while active; `BGAppRefreshTask` arrival-diff local alerts while suspended | Opt-in APNs silent wake (`content-available: 1`) from a user-hosted Zero-Content Wake Relay or JMAP WebPush | **Opt-in only** (`aps-environment` in `BrevIOS.entitlements`, `remote-notification` in `Info.plist`; `registerForRemoteNotifications()` is called **only** when `PushRelaySettings.isEnabled == true` in `.userHostedRelay` mode) |

A silent wake reads the newest cached Inbox header before refresh. After refresh it checks newer dates, IMAP UIDs, provider-confirmed deliveries, and the IDs of delivered alerts. A per-folder mutation counter on `BoundedCachedHeaderProviding` detects updates and removals outside that window without starting a live subscription. Providers that return a nil counter use a full local header comparison.

## Zero-Content Data Flow (Gmail + Self-Hosted Wake Relay)

```mermaid
flowchart LR
    Gmail["Gmail API (users.watch)"] -->|"Pub/Sub {emailAddress, historyId}"| Relay["User-Hosted Wake Relay (Cloudflare Worker)"]
    Relay -->|"SHA-256(email:salt) -> acct-uuid"| KV["User KV Namespace"]
    Relay -->|"Silent APNs (content-available: 1, acct-uuid, historyId)"| APNs["Apple APNs"]
    APNs -->|"Silent background wake"| iOS["Brev iOS (PushWakeCoordinator)"]
    iOS -->|"Direct HTTPS history.list"| Gmail
    iOS -->|"Local UNUserNotificationCenter alert"| LockScreen["iOS Lock Screen"]
```

## Security & Privacy Invariants

1. **Strictly off by default:** `PushRelaySettings.defaults.isEnabled == false`, stored device-local (`UserDefaults`), excluded from iCloud preference sync (`PreferenceSyncAllowlist`) and `.brevbackup`.
2. **Opt-in APNs lifecycle on iOS:** Fresh installs never call `UIApplication.shared.registerForRemoteNotifications()`. Enabling Closed-App Push in `.userHostedRelay` mode registers with APNs and retains the hex token strictly in memory (`PushDeviceTokenStore`, never persisted to disk). Disabling calls `unregisterForRemoteNotifications()` and clears memory immediately.
3. **Opaque account tokens only:** Registration payloads carry `acct-<uuid>` tokens generated per device (`PushRelaySettings.opaqueAccountTokens`), never raw email addresses or IMAP account IDs. The reference worker rejects any `accountID` containing `@`.
4. **Provider watch lifecycle (`PushWatchManaging`):** `GmailAPIBackend` exposes `PushWatchManaging` (`POST /users/me/watch` with validated `projects/<id>/topics/<name>` and `POST /users/me/stop`). `PushRelayRegistrationController` activates watches on opted-in Gmail accounts during registration, stops them on unregister/disable, and `renewExpiringWatchesIfNeeded` automatically renews watches within 24 hours of Gmail's 7-day expiry (~every 6 days).
5. **No content in APNs payloads:** Every wake carries only `{ "aps": { "content-available": 1 }, "brev": { "accountID": "acct-...", "stateToken": "...", "eventKind": "new_mail" } }`. Brev wakes on-device, fetches headers directly from the user's mail provider, evaluates `NotificationAlertFilter` + VIP + sign-in code rules locally, and posts a local notification.
