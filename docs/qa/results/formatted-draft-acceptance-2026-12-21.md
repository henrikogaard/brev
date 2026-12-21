# Formatted draft acceptance on macOS, 21 December 2026

This continues the [draft fixes report](formatted-draft-fixes-2026-12-21.md)
for #278. The unmodified build came from `71cebfa15148953e555566ee4df8f623e9843d18`.
The only difference from the merge of #501 (`d4180b57`) was the preceding
QA report from #500. The app, packages, tests and scripts matched.

## Setup

- Used the physical macOS 27.3 desktop on `studio-devbox`, Xcode 27.2 and
  `script/build_and_run.sh --isolated-mock-content-qa --build-only`.
  Verified the ad hoc signature, test and mock markers, executable and
  process ID, no plug-ins, and a fresh UUID
  `6FFA8079-26FF-4C16-BF09-938867B33ADD`. Neither the container nor its
  Application Scripts folder existed before launch. The only entitlements
  were sandbox, network client, user-selected read-only files and printing.
- Used synthetic mail only. The isolated mock journal held three sent
  messages with identical HTML, a remote image control and nine draft
  cases. The plain alternative had a distinct marker. The thread and
  standalone message had different subjects. No external link was followed
  and neither image-loading option was selected. No message or print job
  was submitted.
- The annotated recording of the test windows stays private. No live
  mailbox, physical iOS device or server was tested.

## Reader

Selected the standalone message in Sent, narrowed its window, selected
the two-message conversation and widened the window again. Repeated in
a fresh process for each reader family, text size and renderer setting.
Each cell covers Detail and Thread at 960 × 820 and 1440 × 820 points
with rich rendering on and off.

| Family | Small | Medium | Large |
|---|---:|---:|---:|
| System | 8/8 | 8/8 | 8/8 |
| Serif | 8/8 | 8/8 | 8/8 |
| Rounded | 8/8 | 8/8 | 8/8 |
| Monospaced | 8/8 | 8/8 | 8/8 |

Expected the same rich content at both widths and more wrapping in the
narrow layout. Checked the selected subject and body pixels in all 96
captures. For each setting the first line’s width, spacing to the next
line and link underline length matched across the four views. All 48
narrow views wrapped the last sentence onto more lines than their wide
counterparts. Large monospaced text also wrapped the second line in
both narrow panes. The body stayed inside the pane. Narrow headers
sometimes abbreviated names and addresses.

Visual spot checks showed bold, italic, combined emphasis, underline
and the Field map link in both renderers. The journal still matched all
13,582 input bytes and there was no recovery hint. These checks measure
the displayed text and stored HTML. They do not test link navigation.

## Drafts that cannot reopen safely

| Input and action | Expected | Observed |
|---|---|---|
| Move a mock Inbox message with an attachment indicator but no staged file to the same account’s Drafts. Open it. | Explain the missing local file and keep the draft. | The main window reported unavailable attachments. No editor opened and no journal or recovery hint appeared. This was a mock stand-in for a server-only attachment. |
| Open a styled table with a spanning cell, a broken blockquote and a nested list. | Block editing without flattening the body. | Each editor explained that the formatting could not be restored safely. Closed the table and list with Close and the quote with ⌘W. |
| Open a missing CID and a text file labeled as an inline image. | Refuse unsafe inline content. | Both displayed the inline image notice in the main window. No editor opened. |
| Reuse one attachment ID across two synthetic records so the second owns the projected file. Open the first. Also open a delivered record projected in Drafts. | Keep both records intact when the editor cannot obtain an owned attachment. | Both showed the unavailable attachment notice. Neither opened an editor. |
| Open a rich draft with a file in plain-text mode using Norwegian Bokmål. | Explain the conflict in Norwegian and preserve the original. | The localized message explained that the current mode cannot restore the formatting. Lukk returned to Drafts. |

For every refusal after seeding, the entire journal still matched the
input byte for byte and no recovery hint appeared.

## Editing, saving and recovery

After the refusal checks, with the app stopped, added identity, schedule
and security fields to the editable fixture and saved a new baseline.
It remained a canceled mock record outside the delivery queue.
Its draft contained To, Cc, Bcc, subject, draft and remote IDs,
thread and identity IDs, a future scheduled date, `signAndEncrypt` and
a 45-byte text attachment with an owned ID. The editor displayed the
date and warned that the account does not support signing or encryption.
No cryptographic operation was attempted.

| Action | Expected | Observed |
|---|---|---|
| Insert a new line above the original formatted text. Select words with the keyboard and apply ⌘B, ⌘I, both, toolbar Underline and Insert Link. | Preserve the distinct styles, link and line break on autosave. | The HTML gained strong, emphasis, combined strong and emphasis, underline, an anchor and a break. The original HTML followed unchanged. The link sheet enabled Insert only after a destination was entered. |
| At the start of bold text, select Italic, change to Large and Serif, then switch the editor Light → Dark → Light. Type a prefix and save. | Update the open editor and preserve pending emphasis through all changes. | The font and size changed in place. The prefix serialized as nested strong and emphasis. The list and reader updated together. Only the HTML and projection date changed in the decoded journal. All other records, metadata and attachment bytes matched. |
| Reopen the edited draft and save without editing. | Preserve the entire saved message. | Both links, all styles and the ready attachment returned. All 13,270 journal bytes matched and the hint cleared. |
| Edit the subject, wait for autosave and compare the hint with the stored draft. Interrupt only the verified test process, relaunch and press ⌘N. | Recover the latest supported draft. | Only the subject and projection date had changed. New Message showed the recovery notice, latest subject, all three recipient fields, two links, formatted body, date, security warning and ready attachment. |
| Keep that hint but substitute a newer subject, then remove the matching synthetic record. | Avoid overwriting an unverified draft or losing recovery. | Each ⌘N opened a blank editor with a Drafts notice. Dismissing the notice in the missing case and closing both windows with ⌘W kept the 288-byte hint and each input journal unchanged. |
| Reinstate the matching journal and save the recovered draft without edits. | Clear only the matching hint. | All 13,281 journal bytes matched and the hint cleared. |

## Interaction and test coverage

| Check | Expected | Observed |
|---|---|---|
| Open a mock message with remote content. | Offer image-loading controls. | The reader reported blocked content and offered one-time and persistent options. Neither was selected. Network traffic was not measured. |
| Hover the earlier thread header, expand it and select text in Quick Reply. | Show the hover target, both bodies and the current selection. | The header background changed on hover. Both messages appeared after release. Typing enabled Send and deleting the selection disabled it again. |
| Hold Expand Reply in the reader and Format in the editor. | Show feedback before opening the associated controls. | Both dimmed during the hold. The inline reply and formatting palette opened on release. The editor showed a caret and selection. No send action was used. |

Hovering over Format alone showed no distinct change to the button.
The first attempt to capture a held thread header completed after
release. Separate captures during the two button holds above verified
pressed states. The reply quoted the fixture’s plain alternative.
The background shortcut driver could not dispatch ⌘U. Underline was
verified through the toolbar.

- All 147 focused macOS tests in nine suites passed, including recovery
  proof, preservation, appearance, body style, HTML, remote content
  and print layout. The [hosted iOS run](https://github.com/henrikogaard/brev/actions/runs/50796386730/job/156759228207)
  passed 23 tests, including draft preservation and compose lists.
- The [preceding run](formatted-draft-fixes-2026-12-21.md) documents
  the one-page print previews and delayed mock lookup cancellation on
  the same app code. This run did not reopen the native print panel,
  inject a delay, repeat the attachment picker or exercise Send.
  It does not establish full native acceptance or publication.
