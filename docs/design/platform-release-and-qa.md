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
| **Build CI** | `.github/workflows/build.yml` | Reproducible Tuist projects, `BrevMacOS` + `BrevIOS` builds with Xcode 16.4, all SPM test suites except pixel suites, iOS Simulator layout and behavior suites |

*(The former `adr-required` protected-path CI gate is retired. Update the matching doc in `docs/design/` when architecture, privacy, or protocols actually change.)*

### Snapshot and SDK review (non-blocking)

`.github/workflows/snapshot-review.yml` reports on pull requests and does not
gate them. A red job needs a look at its log and images, but it does not fail
the workflow run, Nightly or a release. The jobs start when no Build job for the
same commit is waiting for a runner, use at most two macOS runners at a time and
stop when the pull request closes.

| Job | Runner | What it reports |
| --- | --- | --- |
| macOS pixel comparison | `xcode-27` (macOS 27), Xcode 27.2 | Every suite in `.github/snapshots/macos.txt` against its reference |
| iOS pixel comparison | `xcode-27`, Xcode 27.2, iPhone 17 Pro on iOS 27.2 | Every suite in `.github/snapshots/ios.txt` against its reference |
| Compile with the newest SDKs | `xcode-27` and `macos-26` | `BrevIOS` and `BrevMacOS` including `#if compiler(>=6.2)` branches, which Build skips |
| iPhone UI walkthrough | `xcode-27` | `BrevIOSUITests` on synthetic mail, with screenshots, accessibility trees and audit findings |

Snapshots, the walkthrough and pictures in reports use the default text size, so
the design can be judged from them. Draw new pictures in Paper and Ash, the
themes people start with. Larger text is covered by tests that measure the layout
without a picture, such as `IOSNativeAcceptanceHostedTests`.

The pixel jobs never record. They upload expected, actual and difference images
and fail when a listed suite runs no tests. `macos.txt` is also the list of
suites that Build skips on hosts older than macOS 26, so a suite cannot be
skipped there without being compared here. The comparisons become a gate after
the maintainer has accepted or corrected each remaining mismatch. See
[iOS snapshot baseline policy](../qa/ios-snapshot-baselines.md).

### BrevMail Release guard

Every PR and push to `main` builds the full macOS Debug test target. The main actor
and Contacts suites run in separate processes against that same Debug binary.
The demo-mailbox guard always builds BrevMail in Release and must report a passing
test. Only the guard step sets `BREV_CI_RELEASE_GUARD=1`. On the first PR
attempt this limits the Release test module to `Tests/BrevMailTests/ReleaseGuard`.
The normal test target includes this directory recursively.

Re-run the BrevMail job to compile the full Release test module. Pushes to
`main`, unknown events, local builds and the separate navigation profile use
the full target. The iOS Release launch, compose and reader layout tests also
keep the full target.

## Distribution & Release Rings

- **macOS direct download (Developer ID + Notarization + Sparkle 2):**
  - **Stable ring (`eu.brevmail.brev`):** Tagged `vX.Y.Z` releases via `.github/workflows/release.yml`, EdDSA-signed Sparkle appcast on `gh-pages`.
  - **Nightly ring (`eu.brevmail.brev.nightly`):** Automated nightly pre-releases via `.github/workflows/nightly.yml` with distinct Nightly app icon (the release plane on indigo, `AppIcon-Nightly`) and separate appcast feed.
  - Both rings build with the current macOS SDK (`>= 26`) to preserve native system chrome, embed signed `BrevMacWidgets`, `Contents/Helpers/brev-mcp` and `Contents/XPCServices/BrevAgentHelper.xpc`, and verify signatures via `scripts/release-artifact-verify.sh`.
- **iOS (App Store / TestFlight):** Released via `scripts/release-ios-beta.sh` and App Store Connect (`docs/release.md`).

## Background Mail & Notifications (Relaxed from Former ADR-0037)

- **Local notifications on by default & scene-less delivery:** Local `UNUserNotificationCenter` new-mail notifications default to enabled (prompting OS permission once after the user adds their first real account, suppressed in mock/demo/test runs), with `All Inbox mail` / `People & VIPs` / `VIPs only` alert filters, thread-grouped banners, and automatic cross-device dismissal of delivered alerts when messages are read, archived, or deleted elsewhere. `AppSession.notificationCoordinator` drives scene-less banner delivery and badge updates both when all macOS windows are closed and during iOS `BGAppRefreshTask` wakes. `BrevNotificationDelegate` keeps a tap or settings request that launches Brev until the mail window is ready. Sign-in code alerts are time sensitive on iOS. The Mac app lacks that entitlement, because its Developer ID profile does not include it.
- **macOS background presence:** Opt-in menu-bar/background mode with launch-at-login (`SMAppService`) keeps IMAP IDLE / Gmail sync, scheduled sends, actionable notifications (Archive / Mark as read / Reply), Dock badge updates, and the opt-in drop-down new-mail panel working when all windows are closed, with clean shutdown and no orphaned processes.
- **Closed-app notifications (iOS & generic IMAP):** Brev will **never** operate a cloud mail-proxy server that holds user credentials. For real-time closed-app delivery without a Brev proxy, Brev supports macOS background IDLE and iOS background fetch (`BGAppRefreshTask`) with local arrival-diffed alerts. Each account is announced as soon as its own refresh is done, and a refresh that takes longer than 15 seconds announces the mail it has saved so far. iOS can end a refresh at any time, so `PendingNewMailRefreshStore` keeps its starting point (message IDs and dates, on the device only) and the next refresh announces what was saved but not announced. Opening the app discards it. One check alerts for every VIP message and fills up to five alerts with other mail, after the alert filter is applied. An open mail window shows one alert and picks the VIP message first. Settings → Notifications says when Background App Refresh or Low Power Mode stops these checks. The optional self-hosted closed-app push relay (APNs wakes, JMAP WebPush, Gmail `users.watch`) was retired in #428 for strict zero-intermediary mail: no relay code, settings, or APNs entitlement ships, and `scripts/privacy-audit.sh` plus `scripts/test-remote-push-retired.sh` fail if any of it returns.

The Mac menu shows inboxes from the visible profile and honors unread badge preferences. Open Inbox and New Message From reuse the mail window and wait for the selected source. The menu shows up to four imminent calls or later timed appointments today from the cached calendar, updating at the next start, join or end time. Sleep and disabling background mail suspend the menu's calendar work.

## iCloud Key-Value Preference Sync

- Opt-in (`Settings → General → Same settings on all devices`), off by default, syncing only allowlisted lightweight preferences (snoozes, done markers, VIPs, inbox category overrides, pins, blocked senders, follow-up reminders, signatures, templates, smart mailboxes, compose/sidebar preferences) via `NSUbiquitousKeyValueStore`.
- Remote absence never deletes local state. Mail content, credentials, and device-local security consents (sign-in codes, access for other AI apps, the AI app in use) are **never** synced.

## Local Development & Isolated Mock QA

Personal Macs with the local-job launcher refuse native verification in the
desktop launch, layout, performance and package test scripts. A mock app can
still open windows. Even the build environment check runs a native mail smoke
test with Keychain access. Use `scripts/desktop-compact-layout-check.sh` without
runtime flags for a source check. Keep direct Swift commands on the designated
build host. A script check cannot intercept raw SwiftPM invocations.

- **Daily-driver protection (Hard Rule):** All local development and QA builds use `script/build_and_run.sh`'s dated Test identity (`Brev Test (YYYY-MM-DD).app`) and never replace or kill `/Applications/Brev.app`. Only an explicit `--release-main --live` run from clean `origin/main` updates `/Applications/Brev.app`.
- **Strict isolated mock (`--isolated-mock`):** Runs under a fresh per-run UUID bundle ID, pure App Sandbox entitlement (zero network, zero App Group, zero Contacts/Calendar), in-memory mock stores, and a private container so automated/UI tests cannot touch real user data.
- **Content-QA mock (`--isolated-mock-content-qa`):** Adds `network.client`, `files.user-selected.read-only` and `print` to the isolated UUID sandbox for WebKit, attachment picker and print preview checks. App Groups, broad filesystem access and live accounts remain blocked. The normal macOS app also needs `com.apple.security.print` for the system print dialog.
- **iPhone UI walkthrough:** `BrevIOSUITests` launches the app with `BREV_USE_MOCK=1`. With `BREV_MOCK_ATTACHED_DRAFT=1` the demo account also starts with one synthetic draft that has a file, because the system file picker is empty on a new simulator.
