# Formatted Drafts & Compose Native Acceptance Evidence (#278 / #279)

- **Date:** 2026-12-20
- **Source:** `chore/backlog-qa-closeout` on `main` `73ef107c` (including dismissal-attachment persistence fix in `ComposeView.swift` / `ComposeAttachmentUploadState.swift`)
- **Host:** `studio-devbox` (Apple Silicon, macOS 27.3, Xcode 27.2)
- **Strict isolated mock build:** `./script/build_and_run.sh --isolated-mock --build-only`
  - Bundle ID: `eu.brevmail.brev.test.mock.234ECC92-BC73-4017-9CE9-CD7C9B738DF5`
  - Entitlements verified via `codesign -d --entitlements :-`: `com.apple.security.app-sandbox = true` only (no `network.client`, no `application-groups`, no extensions, ad-hoc signed)
  - Private container clean before launch; `/Applications/Brev.app` untouched.
- **Content-QA isolated mock build (ADR-0092):** `./script/build_and_run.sh --isolated-mock-content-qa --build-only`
  - Pre-fix run: `eu.brevmail.brev.test.mock.D0BE8FE7-A049-47B8-A098-88F911CD34AE` (exposed the macOS dismissal-attachment drop defect below)
  - Final fixed build: `eu.brevmail.brev.test.mock.36055AF8-C1B3-40D7-8F87-FEB635C2E3EB`
  - Entitlements verified via `codesign -d --entitlements :-`: `com.apple.security.app-sandbox = true`, `com.apple.security.network.client = true`, `com.apple.security.files.user-selected.read-only = true`, `com.apple.security.application-groups = false`, ad-hoc signed; private container clean before launch.
- **Driver:** `cua-driver` (`accessibility: true`, `screen_recording: true`, real `delivery_mode: "foreground"` keyboard/pointer events, live AX readback, and local recorded trajectory).

## 1. Defect Found and Fixed During Native Acceptance

- **Observed on pre-fix content-QA build (`D0BE8FE7-A049-47B8-A098-88F911CD34AE`):** Attaching `brev-qa-attachment-279.txt` (65 bytes) via macOS `NSOpenPanel`, removing it, re-adding it, and closing the compose window (`Cmd-W`) saved the rich body to Drafts but dropped the attachment on reopen.
- **Root cause:** `close()` built `DismissalSaveSnapshot` without `pendingAttachments` and delegated to `autoSaveDraftOnDismiss`, where `ComposeAttachmentUploadState.shouldUploadAttachments(for: .autoSaveDraft)` returned `false`.
- **Fix & tests:** Added `isDismissal` support to `ComposeAttachmentUploadState.shouldUploadAttachments(for:isDismissal:)` (keeping periodic background autosave non-uploading while uploading pending files on dismissal close), snapshotted `pendingAttachments` in `DismissalSaveSnapshot`, reconciled uploaded IDs in `persistDraft`, added regression tests in `ComposeAttachmentUploadStateTests` and `ComposeDraftPreservationTests.dismissalCloseUploadsPendingAttachments`, and re-verified on fresh content-QA build `36055AF8-C1B3-40D7-8F87-FEB635C2E3EB`.

## 2. Automated Verification on Final Source

| Suite / Check | Host / Runner | Result | Notes |
|---|---|---|---|
| `BrevMail` Debug focused (`Compose\|Draft`, non-snapshot) | `studio-devbox` | **Pass** (`672/672` + `36/36` post-fix `ComposeAttachmentUploadStateTests` + `ComposeDraftPreservationTests`) | Includes `restartBoundaryPreservesRichDraft` and `dismissalCloseUploadsPendingAttachments`. |
| `BrevMail` Release focused (`ComposeDraftPreservationTests`, `ComposeRichDraftRoundTripTests`, `ComposeRecoveryProofTests`, `ComposeQuoteEditGuardTests`, `ComposeEditorTextReplacementTests`, `DemoMailboxReleaseGuardTests`) | `studio-devbox` | **Pass** (`51/51` in 6 suites, 2.65 s) | Plus CI Release macOS & iOS checks on PR `#495`. |
| `BrevMail` Debug workflow-shaped concurrent suite | `studio-devbox` | **Pass** (`3,369/3,369` in 408 suites, 25.18 s) | Plus main-actor `--no-parallel` suites (`MessageBodyStyleTests`, `MailConcurrentWorkTests`: `19/19`). |
| Contacts access policy (`ContactsAccessPolicyTests`) | `studio-devbox` | **Pass** (`7/7` in 1 suite) | — |
| `BrevMail` iOS hosted editor tests (`ComposeDraftPreservationIOSTests`, `ComposeListIOSTests`) | GitHub Actions iOS Simulator (`Release`, `ENABLE_TESTABILITY=YES`) | **Verified in CI** (`PR #495` `snapshot-test`) | Covers `9` hosted `UIWindow`/`UITextView` preservation + restart-boundary tests and `4` iOS list tests. |
| `BrevBackend` & `BrevSettings` suites | `studio-devbox`, `macmini-devbox`, GitHub Actions CI | **Pass** on CI (`22/23` green on first push; all non-iOS-fixture jobs green) | Local SSH runs hit expected locked-keychain `-25308` / macOS 27 vs 26 pixel diffs. |
| `./scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage.sh`) | `studio-devbox` | **Pass** (`0/1,695` format diffs) | Re-run after final fix. |
| Privacy, retirement, isolation, guard & redaction scripts (`privacy-audit.sh`, `test-privacy-audit-coverage.sh`, `test-openpgp-retired.sh`, `test-remote-push-retired.sh`, `test-telemetry-artifacts.sh`, `test-isolated-mock.sh`, `test-mail-release-guard.py`, `check-live-evidence-redaction.sh`) | `studio-devbox` | **Pass** | Zero leaks or regressions. |

## 3. Native macOS Acceptance Executed (`36055AF8-C1B3-40D7-8F87-FEB635C2E3EB` & `234ECC92-BC73-4017-9CE9-CD7C9B738DF5`)

| Check | Expected | Observed | Result |
|---|---|---|---|
| Identity, entitlements, PID & clean container preflight | UUID-only bundle ID, exact profile entitlements, fresh container | `36055AF8-C1B3-40D7-8F87-FEB635C2E3EB`: `app-sandbox=true`, `network.client=true`, `files.user-selected.read-only=true`, `application-groups=false`, container absent before launch | **Pass** |
| WebKit rich HTML rendering & wide/narrow layouts | Rich HTML renders without plain-text fallback across wide (`1440×820`) and narrow (`920×760`) layouts | Microsoft 365 invoice, Q4 finance table, Drafts, and Sent rendered cleanly in WebKit with zero fallback banner | **Pass** |
| App-level remote-content blocking with WebKit networking enabled | Remote images blocked by default with explicit banner | `porkbun.com \| domain renewal & DNSSEC report` displayed `Remote content blocked` (`Download images` / `Always allow`) with alt text only and zero remote fetches | **Pass** |
| Reader typography matrix (4 families, 3 sizes, rich ON/OFF) | Readable rendering across `system`/`serif`/`monospaced`/`rounded`, `small`/`medium`/`large`, and rich ON vs OFF | Captured `system` + `medium` + rich ON, `serif` + `large` + rich ON, `monospaced` + `small` + rich OFF (preserving clickable link & bullets), and `rounded` + `medium` + rich ON | **Pass** |
| Keyboard & toolbar rich formatting (`Cmd-B/I/U`, `Aa Format`, multiline), WebKit `Preview` -> `Edit`, `Editor Appearance` Dark -> Light | Runs survive Preview return and appearance transitions with readable contrast | `Line 1 Bold Both Italic Underline` + `Second paragraph.` preserved across `Aa Format`, read-only WebKit `Preview`, return to `Edit`, and Dark -> Light paper canvas | **Pass** |
| File-picker attachment cancel, add, remove without resurrection, re-add | Cancel leaves empty, add shows chip, remove clears chip, re-add restores chip | `NSOpenPanel` Escape cancel, attach `brev-qa-attachment-279.txt` (65 bytes), remove via `Remove brev-qa-attachment-279.txt`, and re-add all verified via AX and screenshots | **Pass** |
| Save/Close (`Cmd-W`), immediate-paint Reopen #1, no-edit Resave, Reopen #2, Edit (`Edited cleanly.`), Resave, Reopen #3, mock Send -> Sent once & Drafts cleared | Rich formatting and attachment survive every reopen and land in Sent exactly once with Drafts cleared | Drafts showed rich body + `1 attachment (65 bytes)`; all 3 reopens painted immediately with `Ready to send` attachment and intact emphasis; after Send + Undo Send expiry, Drafts showed `No messages` and Sent contained `ContentQA 279 Rich Draft` once with rich body + attachment | **Pass** |
| Forced crash (`SIGKILL`) + relaunch on in-memory mock (`234ECC92`) | Fail-closed refused recovery on missing in-memory store, clean relaunch | Clean relaunch with recovery hint cleared and no crash/hang | **Pass** (refused-recovery path; persistent restart boundary verified in macOS & iOS hosted tests) |

## 4. Explicitly Open (Not Executed Interactively in Native macOS UI)

- Interactive UI walkthrough of link-insertion sheet and signature switch/removal (covered by hosted `ComposeDraftPreservationTests` + `ComposeDraftPreservationIOSTests`).
- Interactive UI walkthrough of persistent-backing crash recovery with attachments (mock store is in-memory across process exit; persistent restart boundary covered by hosted macOS + iOS `restartBoundaryPreservesRichDraft`).
- Interactive UI refusal-alert walkthrough for unsupported quote/list/block and foreign/CID/unsafe attachment payloads (covered by hosted macOS + iOS tests).
- Full 12-cell Thread-view typography grid and print output inspection.
- Published annotated video recording (local `cua-driver` frames captured during QA were kept local and removed during devbox cleanup).
