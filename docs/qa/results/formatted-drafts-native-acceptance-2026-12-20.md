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

## 6. Native checks on the source merged in #498 (2026-12-21)

All results here use synthetic messages on the physical macOS 27.3 desktop
of `studio-devbox` with Xcode 27.2. The input was a verified archive of
`450829e9d4dba3418aa510f2541f462e58eeea8f`. Its Git tree matches the
squash merge `6e5f6bfb` on `main`. The isolated build used
`--isolated-mock-content-qa --build-only`. Its bundle UUID was
`F4118F2F-E105-4536-BDA6-22203E87D92D`. The container and Application Scripts
folder were absent before first launch. Checks covered the ad hoc signature,
test and content-QA markers, absence of plug-ins and the executable path
for each PID. The only entitlements were sandbox, network client, read-only
access to user-selected files and printing. No live account or production
install was used.

| Check | Expected | Observed |
|---|---|---|
| Locally unavailable attachment | Refuse editing when an attachment has no local draft bytes | Moved the synthetic Q4 report from Inbox to Drafts. The attachment indicator remained. Double-click displayed “Attachments for this draft are not available locally. The draft was left unchanged.” The original row and reader stayed visible. There was no compose window, journal entry or recovery hint. This covers the mock equivalent of a server-only attachment. |
| Editor input | Preserve separate rich runs, a newline, a link and pending emphasis | Keyboard selection and ⌘B/I/U produced bold, bold-italic, italic and underline. The Format toolbar’s Insert Link action added linked text on line two. Clicking Italic at the beginning and typing inserted an italic prefix without changing the other runs. |
| Recovery without the canonical draft | Explain why the hint cannot be used and avoid recreating an incomplete draft | Waited until the hint matched the full edited text and subject. Force-quit only the verified mock PID. The in-memory draft vanished on restart. ⌘N opened a blank composer explaining that any saved copy was still in Drafts. The stale hint cleared after dismissal. |
| Remote images | Require explicit consent to download | The Porkbun renewal message displayed the blocked-content banner, alt text and download controls. Neither download option was selected. This was a UI check without packet capture. |
| Printing | Reader preferences should leave the preview unchanged | The same two-message thread produced byte-identical PNG captures of the native print panel with Serif/Large and rich rendering on, then Monospaced/Small and rich rendering off. Page two appeared blank in both. Both panels were canceled without submitting a print job. |
| Unsupported table | Explain the refusal and leave the saved draft untouched | A synthetic styled table opened with a safety explanation, dimmed send and formatting controls, and Close. The decoded five-record journal matched its prior state after Close. No recovery hint appeared. |
| Save without editing | Preserve the stored rich body and every other field | Used Compose actions → Save Draft for the supported orchard message. The complete decoded journal matched. |
| Reopen, edit and close | Preserve pending traits and existing runs through appearance changes, then update the selected reader | Set italic at the start of the body, switched the editor Light → Dark → Light and typed “Early ”. Closing with ⌘W prepended `<em>Early </em>` to the original HTML. The only other change in that draft record was its projection date. The reader and reopened composer both showed the new emphasis and original link. The hint cleared after dismissal. |
| Reader and compose controls | Show focus, selection and disabled states | Search Mail showed a focus ring and filtered the list. The active draft row was highlighted. The composer showed a text selection, an insertion point and a dimmed Send button with no recipient. The link sheet enabled Insert only after a destination was present. |

### Reader typography

The fixture contained one standalone message and a two-message thread,
all with identical HTML. Each combination below was captured in Detail
and Thread at 960 × 760 and 1440 × 820 points, with rich rendering on
and off. The app clamped the requested narrow window to 960 points.
A capture counted only after checking the selected subject, layout and
rendered body.

| Family | Small | Medium | Large |
|---|---:|---:|---:|
| System | 8/8 | 8/8 | 8/8 |
| Rounded | 8/8 | 8/8 | 8/8 |
| Serif | 8/8 | 8/8 | 8/8 |
| Monospaced | 8/8 | 8/8 | 8/8 |

All 96 views showed the bold, italic, combined and underlined runs,
line breaks and “Field map” link. Longer lines wrapped at narrow widths.
Some sender names or addresses were shortened in the narrow header.
The stored HTML for all three messages matched the input after the sweep.
The test URL was not opened.

### Metadata and refresh after Save Draft

Used a synthetic canceled record with an owned 47-byte attachment, To,
Cc, Bcc, subject, thread and identity IDs, a future date on the draft and
`signAndEncrypt`. The record was outside the send queue. Brev displayed
the scheduled date and warned that the mock account cannot sign or encrypt.
No delivery or cryptographic operation was attempted.

| Action | Expected | Observed |
|---|---|---|
| Save without edits, then reopen | Preserve the full record and display the file | The decoded record matched, including all IDs and attachment bytes. The composer showed the file as ready. |
| Set bold at the start of italic text, change System/Large to Serif/Small, type “Fresh ” and save | Preserve pending emphasis and existing HTML | The new prefix serialized as `<strong><em>Fresh </em></strong>` followed by the exact prior HTML. The open editor body still looked like the old font. Reopening showed the new font and size. |
| Inspect the selected draft after Save | List and reader should agree with the record | **Mismatch.** The list started with “Fresh”. The reader still showed the previous plain snippet starting with “Early” and no attachment. Reopening showed the correct draft. Selecting another draft and returning restored the rich reader and file. |
| Add “Today ” in the same editor settings and save again | Both panes should show “Today Fresh” | **Mismatch.** The reader now matched the saved record, but the list still started with “Fresh” on a later read. After relaunch both showed “Today Fresh” and the file was present. |

For both edits the only changes to the record were the draft HTML and
projection date. All other records matched, the recovery hint cleared and
the attachment ID and payload survived relaunch. These observations are
specific to the synthetic canceled draft. They do not establish a cause or
live-provider behavior.

### Automated coverage and remaining acceptance

- 181 focused tests passed in 16 suites. `ComposeDraftPreservationTests`
  covered pending restoration, both cancellation paths and the four
  metadata/attachment combinations. During suspended lookup the harness
  recorded zero writes and body reads. Task cancellation retained the
  hint. Explicit Close cleared it. `ComposeDraftRestorationTests` covered
  server-only attachments and `MessageBodyStyleTests` covered all 12
  family and size combinations.
- Section 5's successful attached-draft recovery on `724242e3` used the
  same application code. Only this report and the work log changed between
  that commit and `450829e9`. This run separately exercised missing proof.
- Keep the refresh mismatches, apparent blank print page, live editor
  font refresh, interactive cancellation during a pending lookup, hover
  and held-down controls open. The unchanged mock reads from memory and
  offers no pause between lookup and restoration. The hosted tests do
  not replace that interactive check.
- A captioned, window-only time-lapse of the synthetic run is private for
  maintainer review. It contains discrete captures, with no desktop video
  or audio. Publication remains open. No physical iOS device was tested.

## 7. Native controls and recovery after #499 (2026-12-21)

Used a verified archive of `0f35ac21ee56c7ed096f826040ec8666af1522d1` on
the physical macOS 27.3 desktop of `studio-devbox` with Xcode 27.2.
Only this report changed from `6e5f6bfb`, so the 96 reader captures in
section 6 cover the same app code. The unmodified build used
`--isolated-mock-content-qa --build-only` and bundle UUID
`7092DA0F-DB02-4A56-B08B-6502F6C663CE`. Both builds in this section
started with absent containers and Application Scripts folders. Each
passed the signature, profile, entitlement and PID checks in section 6.
The only mail was synthetic. No message or print job was sent.

### Pointer and keyboard checks

| Action | Expected | Observed |
|---|---|---|
| Select text in Quick Reply, then clear it | Show selection and disable Send on empty input | ⌘A highlighted the text. Deleting it dimmed Send and accessibility reported it disabled. |
| Hover a collapsed thread card, move off it and hold Reply | Show transient hover and press feedback | The card lightened only under the pointer. Reply had a distinct highlight during mouse-down. Release opened a reply with the quote intact. |
| Open a blank message, hover and hold Format | Focus To, dim Send and respond to the pointer | A caret appeared in To. Send was dimmed. Hover showed the Format tooltip. The label dimmed during mouse-down. Release selected Format and opened the formatting bar. |
| Read the renewal message | Require consent for remote images | The blocked-content banner and both download options appeared. Neither was used. This checks the UI only. |
| Preview a one-line message and a two-post thread on A4 | Fit each short document on one page | **Mismatch.** Both panels reported two pages. Scrolling to the end showed an entirely blank second thumbnail in each. All text appeared on page one. Both panels were canceled. |

The two pressed-state captures were taken between pointer down and up.
Neither required an action on another app. There was no unexpected exit
of either test app.

### Draft storage and refresh

The mock journal held three synthetic sent items and two canceled drafts
outside the send queue. The supported new-message draft had To, Cc, Bcc,
a 45-byte text file, bold, italic, combined emphasis, underline, line
breaks and a link. It had no schedule or signing requirement.

| Action | Expected | Observed |
|---|---|---|
| Edit the subject twice and wait for the latest autosave | Match the recovery hint to the saved version | The hint and draft both held version B. Only subject and projection date changed in the record. |
| Force-stop the verified test PID, relaunch and press ⌘N | Recover recipients, rich runs and the attachment | The recovery banner, all three recipient fields, formatting, link and ready file appeared. Save Draft without edits left the whole journal byte-identical and cleared the hint. |
| Reopen, click Italic at the start, change Medium to Large and apply Serif, type “Early ” and save | Preserve pending emphasis and existing runs | The saved body was `<em>Early </em>` followed by the exact original HTML. Only the body and projection date changed. The attachment ID, payload and every other record matched. The open editor kept its previous font. Reopening applied Serif and the larger size. |
| Inspect the selected draft after that save | Match the edited body and show the file | **Mismatch.** The list showed “Early” while the reader showed the previous plain snippet and no file on two captures. Reopening the composer showed the right content. After closing it the reader showed the new rich text and attachment. |

This reproduces the first refresh mismatch in section 6 without a
schedule or a security warning. It does not establish a cause or a
live-provider result.

### Blocked restores on the unmodified build

| Fixture | Expected | Observed |
|---|---|---|
| Older recovery hint with the edited draft still present | Avoid restoring the wrong version | New Message opened blank with a warning that the saved copy was still in Drafts. Brev requests removal of the hint on refusal. The preferences file still contained it during the warning and a later read after dismissal found it gone. The saved journal was byte-identical. |
| Styled table, unclosed quote and nested list | Refuse lossy editing | Each showed the formatting safety explanation and Close. The journal matched before and after each case. |
| Text file marked inline or missing CID image | Avoid inserting an unsafe image | Both showed the inline image warning and left the journal unchanged. |
| Two drafts with the same attachment ID in one mailbox | Refuse the draft that does not own the local bytes | Opening the first draft reported that attachments were unavailable locally. The journal matched. This exercises a conflicting owner within one mailbox. |
| Rich draft in plain-text mode with Norwegian Bokmål | Explain why editing is blocked | The window said “Formateringen i dette utkastet kan ikke gjenopprettes trygt i den valgte redigeringsmodusen.” Lukk left the journal unchanged. |

### Supplemental interactive cancellation check

The stock mock looks up drafts in memory. To make cancellation repeatable,
a separate temporary build (`0C86D256-B1F0-4066-A577-A41B3100EE7D`)
added a 35-second cancellable delay to the two mock draft lookups for
one test ID. It used copies of the original version B journal and hint.
The app UI and persistence code were unchanged. The delay is absent
from the repository. These results are supplemental. They do not count
as an interactive pause on the unmodified build.

| Action | Expected | Observed |
|---|---|---|
| Open New Message during lookup | Prevent editing and persistence | “Restoring draft…” and Close replaced the editor. Send was dimmed and Save Draft was disabled in the menu and accessibility tree. Journal and hint matched byte for byte. |
| Click Close, then repeat with ⌘W in a fresh replay | Cancel lookup without writing a partial draft | Both returned to the main window. Past the original delay, the journal still matched and the matching recovery hint was gone in both runs. |
| Force-stop only the test PID during lookup and relaunch | Preserve recovery until the next successful restore | Journal and hint still matched. After the delay the recovered message showed all recipients, rich runs and the ready file. Save Draft cleared the hint without changing the journal. |

**Acceptance discrepancy.** The issue asks for the hint to survive a
blocked Close. [Crash Recovery](../../design/compose-and-drafts.md#crash-recovery)
and `ComposeDraftPreservationTests.cancellationDuringLookup` distinguish
explicit Close from task cancellation. Close forgets the matching hint.
An interrupted process retained it here. No claim is made about a
standalone task cancellation in the native UI.

Keep #278 open for that discrepancy, the stale reader, the extra print
page and review of when the open editor should adopt a new font. The
captioned, window-only time-lapse is private. It separates the temporary
delay build from the unmodified run. Publication remains open.
