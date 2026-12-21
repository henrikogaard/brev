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

## 4. Round 2 Interactive macOS Acceptance (`6465DC62-6900-43FC-9A67-2B64837416E3`)

- **Build:** `./script/build_and_run.sh --isolated-mock-content-qa --build-only` on `main` `d564e0bd` (`eu.brevmail.brev.test.mock.6465DC62-6900-43FC-9A67-2B64837416E3`, `app-sandbox=true`, `network.client=true`, `files.user-selected.read-only=true`, `application-groups=false`, clean container before first launch).
- **Defect found & fixed during visual inspection (`f09-preview-link-after-sig.png`):** When a dark app theme (`Graphite`, `Carbon`, `Obsidian`, `Brev Mono Dark`) forced a white `#FFFFFF` canvas in `.original` mode (Compose Preview in Light paper or Reader "Original colors"), `MessageBodyStyle.resolve` kept the dark theme's pale light link and quote colors (`#C9C9CD` on `#FFFFFF`, 1.6:1 contrast), making links nearly illegible. Fixed in `packages/BrevMail/Sources/BrevMail/MessageBodyStyle.swift` so forced light canvases remap light-on-dark link, quote, border, and metadata tokens to `BrevTheme.brevMonoLight` tokens; covered by `MessageBodyStyleTests.forcedOriginalLightCanvasKeepsLinksReadable`.

| Check | Expected | Observed | Result |
|---|---|---|---|
| Pending typing emphasis across `Editor Appearance` Dark → Light | Turning on Italic (`⌘I`), switching `Editor Appearance` Dark → Light, and typing produces italic text without losing prior runs | `Check Bold Both Underline and` remained intact while `pending-italic` typed after returning to Light rendered in real italic (`f02a`, `f03`) | **Pass** |
| Real `Insert Link` sheet (`AXSheet`) & button disabled/enabled transition | `Insert` starts disabled when URL is empty, enables after URL entry, and inserts a semantic clickable link | `AXButton (Insert)` transitioned `enabled=false → enabled=true` after entering `https://example.invalid/brev-docs` + `Brev Docs`; inline blue underlined link rendered immediately (`f03`–`f05`) | **Pass** |
| Seeded signature switching & removal (`Work Sig` → `Personal Sig` → `No signature`) | Switching or removing signatures via the Compose `Signature` menu never flattens surrounding rich runs or links | `-- \nBest regards, Henrik QA (Work)` → `-- \nCheers, Henrik QA (Personal)` → removed cleanly while Bold, Bold-Italic, Underline, Italic, and `Brev Docs` link remained intact in editor, Preview, Drafts, and reopened Drafts (`f06`–`f11b`) | **Pass** |
| Drafts hover actions, Reopen #1, no-edit Close (`⌘W`), Reopen #2, Edit + Resave | Draft preserves link + rich traits across no-edit and edited reopens without re-inserting removed signature | Drafts rendered rich body + row hover triage buttons (`f10`); Reopen #1 and post-no-edit Reopen #2 painted immediately with link + formatting and no signature; appended `Edited on second reopen.` saved cleanly (`f11`–`f11b`) | **Pass** |
| Remote-content blocking (`Porkbun Support Dept.`) | Remote images stay blocked with banner and alt text only | `Remote content blocked` (`Download images` / `Always allow`) rendered with `Porkbun` and `Renewal Summary` alt text and zero remote fetches (`f12a`) | **Pass** |
| 4-message Thread-view typography across all 4 families, all 3 sizes, wide/narrow, rich ON/OFF | `Re: Hytte weekend in Hemsedal — 12–14 September` renders cleanly across `system`/`serif`/`rounded`/`monospaced`, `small`/`medium`/`large`, `1440×820` & `920×760`, and rich ON/OFF | Captured `system` + `small` + rich ON (wide & narrow `920×760`), `serif` + `medium` + rich ON, `rounded` + `large` + rich ON, and `monospaced` + `medium` + rich OFF with crisp typography and zero overlap (`f12`, `f12b`, `f13`–`f15`) | **Pass** |

## 5. Native macOS follow-up on 2026-12-21

All runs used the physical desktop on `studio-devbox`, the dated test app and
`script/build_and_run.sh --isolated-mock-content-qa --build-only`. Before each
first launch, the UUID container and Application Scripts folder were absent.
The ad hoc signature, test and content-QA markers, exact sandbox permissions,
absence of plug-ins and running executable were checked for each build.
The stock profile allowed sandbox, network client and read-only user-selected
files. The updated profile adds only printing. Strict mock remains sandbox-only.

| Build UUID | Changes under test |
|---|---|
| `B68FAD93-11F6-4EE1-96BC-7C91CA926A22` | Baseline `271b49b8` |
| `2534BC0B-4D6F-49EB-8DE7-549C53A48B25` | Print entitlement and guards (`6d986c7b`) |
| `E3F7E8CB-AC38-4E9D-93F9-A6B89648DB17` | Successive autosaves (`17ca83ae`) |
| `8F9D54F6-3F0D-4B02-848E-E62D58E91517` | Selected draft refresh (`724242e3`). The SHA-256 manifest of the 16 changed source, configuration, test and accompanying documentation files matched the build workspace. |

### Making the restart test reproducible

The ordinary mock draft store is in memory. To exercise a real process
restart, I used the mock outbox's private journal. In the native composer I
entered a reserved `.invalid` recipient, two lines of text, bold, italic,
combined emphasis, underline and a link inserted through the Format sheet.
I attached a synthetic 53-byte text file through the picker, scheduled the
message for Next Monday and canceled the schedule in Outbox. The canceled
record retained the draft and attachment. No message went to a provider.

After the clean first launch of each subsequent build, I stopped its process
and copied that synthetic canceled record into its own empty mock journal.
Additional fixtures were derived from the same record with distinct draft
IDs. The app performed the actual saves, restorations and dismissals.
Comparisons below use decoded journal records, full HTML strings, attachment
IDs and decoded bytes. Recovery hints were checked separately.

| Action | Expected | Observed |
|---|---|---|
| Press ⌘P for a message and a conversation | Open the native print preview without submitting a job | Baseline reported “This application does not support printing.” With printing enabled, the Microsoft invoice and the four-message Hytte weekend thread each showed a two-page system preview. No printer was selected. I canceled both dialogs. |
| Schedule and cancel, then reopen and save without editing | Keep all authored content and clear the schedule | Only `scheduledFor` changed in the draft on cancellation. The no-edit save preserved the entire canceled record, including HTML, recipients, sender, security mode and attachment. Outbox initially opened at 32 × 84 points and needed resizing to reach the action. |
| Edit the subject twice, waiting for separate inactivity saves | Recovery should point to the latest canonical version | Before the fix, the journal held B while the hint held A. After force-quitting only the test PID, New Message refused the stale hint and kept the stored draft. With the fix, each save updated the hint. After a second forced quit and relaunch, ⌘N showed “Draft recovered from a previous session.” with subject B, the original formatted body, link and a ready 53-byte attachment. |
| Save the recovered draft without changes | Keep the record intact and clear the hint after dismissal | The entire decoded record matched and the recovery hint cleared. |
| Set pending italic, change System/Medium to Serif/Large, type, toggle bold, switch Light → Dark → Light, type again and close | Preserve pending traits and existing formatting through display changes | The new prefix serialized as italic then bold-italic. The original HTML followed unchanged. Only the body and projection date changed. Reopening showed the new prefix in Serif with the attachment ready. The already selected reader initially kept the old body even though the list snippet had updated. |
| Open missing CID, styled table, unclosed quote, malformed list and remote image fixtures | Refuse unsupported content without modifying it | The CID banner said the draft was left unchanged. The other four windows explained that the formatting could not be restored safely. Closing them preserved all records and left no recovery hint. |
| Open the rich draft with plain text selected and Norwegian Bokmål enabled | Explain the conflict and disable sending | The editor showed “Formateringen i dette utkastet kan ikke gjenopprettes trygt i den valgte redigeringsmodusen.” Clicking Lukk preserved the entire record. |

### Recheck on `724242e3`

| Action | Expected | Observed |
|---|---|---|
| Recheck ⌘P for the invoice and four-post conversation | Display both documents before printing | Both panels showed pages 1 and 2, No Printer Selected and a disabled Print button. Both were canceled. |
| Insert an italic prefix and close with ⌘W, then underline one word and close again | The selected Drafts reader should reflect each save even if the snippet is unchanged | The list and reader both showed the new prefix. The second save underlined “Opening” in the reader without changing the snippet or requiring reselection. Only the HTML and projection date changed in each record. The attachment ID and bytes matched. |
| Autosave subjects A and B separately, force quit after the hint matches B, relaunch, press ⌘N and save without editing | Recover B and both body edits, preserve the record on Save and clear the hint | The recovered composer showed B, both edits, the original rich runs, link and ready attachment. The complete record matched after Save and the hint cleared. |
| Open an unsafe inline attachment and a draft that references another draft's attachment | Refuse both and keep the original data | The first fixture marked a text file as an inline image. The second used the same attachment ID in two synthetic drafts so the projected owner differed from the first draft. Brev reported unsafe inline content and unavailable local attachments respectively. Neither opened an editable composer. Both records matched their originals. |
| Save a plain control and a threaded draft with To, Cc and Bcc, then append text to the threaded draft | No change on no-edit saves and no loss of metadata on edit | Both no-edit saves preserved the entire record. After the edit only the HTML and projection date differed. The thread ID, recipients, sender, security mode and existing bold text survived. The selected reader showed the appended text. No recovery hints remained. |

### Automated checks and open items

- `MessageDetailLoadResponsePolicyTests.sameMessageFolderRefresh` failed on
  the unchanged reader key for Drafts and passed for Inbox. With the fix,
  all 106 focused BrevMail tests in 10 suites passed, including
  `MailRootComposeCompletionResponsePolicyTests.successiveAutosaves`,
  `ComposeDraftPreservationTests` and `MailPrintDocumentTests`.
- All six `IsolatedMockConfigurationTests` passed. The entitlement script
  first failed on the missing Mac permission, then passed with the corrected
  manifests. Strict mock still rejects printing.
- Both the macOS content-QA build and generic iOS Simulator Debug build
  passed. The telemetry scan checked the generated projects and both app
  bundles. Lint and the privacy audit passed. SwiftFormat reported zero changes across
  1,696 files. The complete `scripts/test-build-run-env.sh` stopped at line
  225 in the local IMAP/SMTP smoke test with Keychain error `-25308` over SSH.
  A separate diagnostic run excluding that one check passed. No Keychain
  settings were changed.
- Interactive cancellation during pending lookup, server-only attachments,
  the complete reader typography and control-state matrix on this build,
  physical iOS verification and publication of an annotated recording remain
  open. No live account, actual print job or production install was involved.
