# Formatted draft fixes on macOS and iOS (#278)

This follows [round 6 of native acceptance](formatted-drafts-native-acceptance-2026-12-20.md).
The checks used synthetic mail on the physical macOS 27.3 desktop of
`studio-devbox` with Xcode 27.2. All macOS apps came from
`script/build_and_run.sh --isolated-mock-content-qa --build-only`.
For each app, the UUID container and Application Scripts folder were absent
before first launch. Checks covered the ad hoc signature, test and mock
markers, absence of plug-ins, executable path and process ID. Entitlements
were sandbox, network client, user-selected read-only files and printing.

## First pass

The 12 changed implementation files in the first build matched `2fb84bc6`
by SHA-256. Its bundle UUID was `E93D52E8-7E89-4E74-9972-381520686D83`.
The private mock journal held three synthetic sent messages and two
canceled drafts. The editable draft had To, Cc, Bcc, an explicit thread
ID, a 45-byte text file, no schedule and no security requirement. It
included bold, italic, combined emphasis, underline, line breaks and a link.

| Action | Expected | Observed |
|---|---|---|
| Preview one short note and a two-message conversation on A4 | One page each | Both native panels reported “Page 1 of 1”. Both messages appeared on the conversation page. Both panels were canceled. |
| Select Italic at the start, then select Large and Serif in Settings | Update the open editor and preserve pending emphasis | Text changed in place. The typed prefix was italic. The stored HTML gained only the expected emphasis and prefix. |
| Save, reopen, save unchanged, reopen and add another prefix | Refresh the selection and keep the saved content | The selected row and reader showed each edit without switching rows. The no-edit journal matched byte for byte. Both edits preserved the remaining HTML, recipients, subject, draft and thread IDs, attachment ID and bytes, and schedule and security fields. Only HTML and projection date changed. |
| Change the subject, wait for inactivity save and interrupt only the test process | Recover the latest verified copy | The hint and journal matched before interruption. After relaunch New Message recovered the new subject, recipients, formatted text and ready attachment. Save cleared the hint and left the journal byte-identical. |
| Replay the hint with a newer subject, then with no matching draft | Explain refusal without changing the draft or hint | Both opened a separate blank editor with the Drafts notice. After ⌘W both journal and hint bytes matched their inputs. Restoring the matching journal allowed the next New Message to recover it. Normal close then cleared the hint. |
| Remove the attachment bytes but keep its ID in the journal | Refuse incomplete content | The mock store rejected the inconsistent journal before loading folders. The journal was unchanged. This does not exercise a server-only attachment in the native editor. |
| Switch from a two-message conversation to a three-message conversation | Display all cards from the selected thread | **Failed on this build.** One card remained visible from the first thread after the heading changed. The first draft invalidation used a shared empty identity for ordinary cards. |

## Thread identity correction

`deb31d3b` uses a single identity containing the message ID and, only for
a live draft, its reload revision. The lazy stack and scroll targets use
that same identity. The regression test compares siblings before and after
two reloads in both Drafts and Inbox.

The second unmodified test app used bundle UUID
`6F647D52-5FD1-4C4D-9A9C-7E082D65B972`. All 21 changed Swift files,
including tests, matched `deb31d3b` by SHA-256.

| Action | Expected | Observed |
|---|---|---|
| Open the two-message thread, expand the earlier post, then switch to a different three-message thread | Preserve distinct card contents and expansion | Both posts rendered with their links and emphasis. The other thread displayed three correct headers and the new body. Both A4 preview checks again showed one page and were canceled. |
| Type in italic, select bold as well, change the editor from Light to Dark to Light, then type again | Keep existing runs and pending emphasis | The first prefix remained italic, the second was bold italic and the original HTML followed unchanged. The list and reader refreshed on Save. A no-edit reopen and resave preserved the entire journal. |
| Open a styled table with a merged cell | Explain refusal without flattening content | The editor explained that formatting could not be restored safely. Close left the file unchanged. |
| Group two drafts under one thread ID. Edit the newest and save | Update the selected card and keep its sibling | Both the list snippet and expanded card showed the new italic prefix. The other draft was identical. The edited draft kept all fields apart from the HTML, including the thread ID and attachment ID. The file bytes matched. |

## Supplemental cancellation check

The stock mock completes its lookup in memory. To exercise a user closing
the window mid-lookup, a separate disposable copy of `deb31d3b` delayed
the two mock lookup entry points for one synthetic draft ID by 35 seconds.
All 11 changed mail implementation files matched the commit. The delay
was confined to the mock backend in this build
(`3F36A7D3-DC0C-4A91-A57F-C1A236599104`).

| Action | Expected | Observed |
|---|---|---|
| Open New Message with a matching hint | Block editing and saving until the lookup completes | The busy indicator and Close replaced the body, Send dimmed and Save Draft was disabled in the menu and accessibility tree. |
| Click Close during lookup, then retry and use ⌘W | Keep recovery available without a partial save | Each dismissal returned to the main window. The full mock journal and the recovery value in preferences were byte-identical immediately and after both delays expired. |
| Allow the third lookup to finish | Reopen the same draft and end recovery on Save | The subject, recipients, rich text and ready attachment reappeared. Save cleared the matching hint without changing the journal. |

## Automated evidence and limits

- Before the fixes, the focused regression run failed in the recovery,
  editor appearance and print suites. Afterward 282 macOS BrevMail tests
  in 22 suites passed, including the WebKit receipt layout and draft
  cancellation tests. Both backend suites passed all 88 tests.
- A separate 275-test run had three pixel mismatches. In both appearances
  the rich editor used more of the available width than the reference.
  The dark reader avatar used a different shade. Replaying those tests
  against the earlier implementation and the fix on the same host produced
  byte-identical output for each of the three images. No baselines changed.
- Strict lint, SwiftFormat (zero changes across 1,696 files), the SwiftLint
  coverage check and the privacy audit passed.
- The iOS 27.2 Simulator targets compiled. The Release run on iPhone 17e
  (before the card correction) and Debug run on iPhone 18 Pro (after it)
  timed out loading the XCTest bundle before tests began. Neither counts
  as a passing iOS run here.

The annotated window recording remains private. No message was sent,
print job submitted or live account used. These checks cover the reported
defects. They do not establish the complete reader family, size, width and
rendering-mode matrix, native server-only attachment behavior or physical
iOS behavior. The earlier interaction checks were not all repeated on
this build.
