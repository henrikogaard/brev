# Platform Presence, Release Rings, Enforcement & QA

> Consolidates former ADRs `0005`, `0009`, `0037`, `0056`, `0075`, `0080`, `0091`, and `0092`.

## Mechanical Enforcement (Simplified from Former ADR-0005)

Brev enforces architectural and privacy invariants mechanically in CI and local scripts—**without** requiring a document update for routine code edits in UI or feature packages:

| Gate | Command / Workflow | What It Enforces |
| --- | --- | --- |
| **Formatting** | `scripts/format.sh` / `swiftformat --lint` | Deterministic Swift formatting |
| **Strict Lint** | `scripts/lint.sh` / `swiftlint --strict` | No literal colors in views, no banned telemetry imports, SwiftLint self-tests |
| **Privacy Audit** | `scripts/privacy-audit.sh` | Zero telemetry imports/artifacts, no Realm in views, no secret/body logging, defaults-off checks synced with [PRIVACY.md](../../PRIVACY.md) and [privacy-and-security.md](privacy-and-security.md) |
| **OpenPGP Retirement** | `scripts/test-openpgp-retired.sh` | Ensures retired OpenPGP code/docs do not reappear |
| **Build & Snapshot CI** | `.github/workflows/build.yml` | Reproducible Tuist projects, `BrevMacOS` + `BrevIOS` builds, all SPM test suites, macOS 26+ and iOS snapshot comparisons |

*(The former `adr-required` protected-path CI gate is retired. Update the matching doc in `docs/design/` when architecture, privacy, or protocols actually change.)*

## Distribution & Release Rings

- **macOS direct download (Developer ID + Notarization + Sparkle 2):**
  - **Stable ring (`eu.brevmail.brev`):** Tagged `vX.Y.Z` releases via `.github/workflows/release.yml`, EdDSA-signed Sparkle appcast on `gh-pages`.
  - **Nightly ring (`eu.brevmail.brev.nightly`):** Automated nightly pre-releases via `.github/workflows/nightly.yml` with distinct Nightly app icon (the release plane on indigo, `AppIcon-Nightly`) and separate appcast feed.
  - Both rings build with the current macOS SDK (`>= 26`) to preserve native system chrome, embed signed `BrevMacWidgets` and `Contents/Helpers/brev-mcp`, and verify signatures via `scripts/release-artifact-verify.sh`.
- **iOS (App Store / TestFlight):** Released via `scripts/release-ios-beta.sh` and App Store Connect (`docs/release.md`).

## Background Mail & Notifications (Relaxed from Former ADR-0037)

- **Local notifications on by default & scene-less delivery:** Local `UNUserNotificationCenter` new-mail notifications default to enabled (prompting OS permission once after the user adds their first real account, suppressed in mock/demo/test runs), with `All Inbox mail` / `People & VIPs` / `VIPs only` alert filters, thread-grouped banners, and automatic cross-device dismissal of delivered alerts when messages are read, archived, or deleted elsewhere. `AppSession.notificationCoordinator` drives scene-less banner delivery and badge updates both when all macOS windows are closed and during iOS `BGAppRefreshTask` wakes.
- **macOS background presence:** Opt-in menu-bar/background mode with launch-at-login (`SMAppService`) keeps IMAP IDLE / Gmail sync, scheduled sends, actionable notifications (Archive / Mark as read / Reply), Dock badge updates, and the opt-in drop-down new-mail panel working when all windows are closed, with clean shutdown and no orphaned processes.
- **Closed-app notifications (iOS & generic IMAP):** Brev will **never** operate a cloud mail-proxy server that holds user credentials. For real-time closed-app delivery without a Brev proxy, Brev supports macOS background IDLE, iOS background fetch (`BGAppRefreshTask`), and an opt-in, device-local **Closed-App Push (Self-Hosted)** seam (`PushRelayClient`, `JMAPWebPushSubscriptionSpec` for RFC 8620 §7.2 + RFC 8291 P-256 keys, `PushRelaySettings`, `PushRelayKeychainSecretStore`, and `PushWakeCoordinator`). Off by default, excluded from backups and iCloud sync, strictly `https://` with no embedded credentials, Keychain-only origin-scoped bearer/private-key storage, and opaque wake-only payloads (supporting both custom opaque wakes and RFC 8620 §7.1 `StateChange` / §7.2.2 `PushVerification` payloads forwarded by a user-owned WebPush-to-device delivery bridge) that trigger Brev's normal local sync and arrival-diffed notification delivery for opted-in accounts.

## iCloud Key-Value Preference Sync

- Opt-in (`Settings → Sync & Storage → Preferences`), off by default, syncing only allowlisted lightweight preferences (snoozes, done markers, VIPs, inbox category overrides, pins, blocked senders, follow-up reminders, signatures, templates, smart mailboxes, compose/sidebar preferences) via `NSUbiquitousKeyValueStore`.
- Remote absence never deletes local state. Mail content, credentials, and device-local security consents (sign-in codes, local MCP Agent access) are **never** synced.

## Local Development & Isolated Mock QA

- **Daily-driver protection (Hard Rule):** All local development and QA builds use `script/build_and_run.sh`'s dated Test identity (`Brev Test (YYYY-MM-DD).app`) and never replace or kill `/Applications/Brev.app`. Only an explicit `--release-main --live` run from clean `origin/main` updates `/Applications/Brev.app`.
- **Strict isolated mock (`--isolated-mock`):** Runs under a fresh per-run UUID bundle ID, pure App Sandbox entitlement (zero network, zero App Group, zero Contacts/Calendar), in-memory mock stores, and a private container so automated/UI tests cannot touch real user data.
- **Content-QA mock (`--isolated-mock-content-qa`):** Explicitly adds `network.client` and `files.user-selected.read-only` to the isolated UUID sandbox for native WebKit body and attachment-picker verification while still blocking App Groups, broad filesystem access, and live mail accounts.
