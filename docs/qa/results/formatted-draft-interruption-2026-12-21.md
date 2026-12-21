# New-message interruption and thread selection on macOS, 21 December 2026

## Scope

Tested #278 and the older-message selection case from #281 on the physical
macOS 27.3 desktop with Xcode 27.2. Source `6b684d17` differed from
`d4180b57` only by a QA report. The app came from
`script/build_and_run.sh --isolated-mock-content-qa --build-only`.
Verified a new test identity, fresh container, mock mode, ad hoc signature
and no plug-ins. All messages, addresses and files were synthetic. No
provider, live app, send action or printer was used.

New Message began with an empty editor. The ordinary mock keeps new drafts
in memory. To let this test survive a process exit, the harness added one
empty canceled record to the isolated mock journal using the ID from the
app's own recovery hint. It supplied no draft, message body or attachments.
Brev populated that slot through its own saves. The two interruptions below
deliberately stopped only the verified test process after a matching hint
and draft had reached disk.

## Interruption and attachment checks

| Action | Expected | Observed |
| --- | --- | --- |
| Type a recipient, subject and two lines with bold and italic runs. Insert a PNG through the native inline picker. | Autosave the draft and its referenced image. | The stored HTML preserved both runs and line breaks. Its CID matched the inline part. All 9,500 image bytes matched the selected file. |
| Interrupt the process and open New Message in plain-text mode. Dismiss the warning and close with ⌘W. | Refuse a lossy conversion and allow another attempt. | The editor was blank with Send dimmed. The notice directed the user to Drafts. The 14,095-byte journal and 233-byte hint matched their pre-interruption copies after dismissal, Close and exit. |
| Relaunch in rich mode and open New Message. | Restore the original draft. | The recovery banner, recipient, subject, emphasis and inline image appeared. The saved record and hint were still identical. |
| Add a text file through Attach, save and reopen from Drafts. | Keep the inline image in the body and the file separate. | The reader and editor showed both. The ordinary attachment exposed Preview and Remove. Its 56 bytes matched the file. Saving cleared the hint. |
| Edit just the subject and wait for autosave. | Preserve all other draft fields and both attachments. | Only the subject changed in the draft. The local and remote IDs, recipient fields, HTML, security mode, attachment IDs and complete attachment records matched. The record remained unscheduled. |
| Interrupt again and open New Message. Save without edits. | Restore the latest draft with both files and keep list and reader consistent. | The new subject returned with a recovery banner, inline image and a separate file marked ready to send. Before saving, the journal and hint matched their pre-interruption copies. After saving, Drafts and the reader agreed on the subject and showed the attachment state. No post-save byte comparison is claimed. |

## Controls and navigation

- Hovered over Format on the idle desktop. The separate native tooltip
  read “Format”. The editor captures before and during hover were identical,
  so these captures establish the tooltip only. The pointer returned to its
  initial position and Finder regained focus after the test process exited.
- In the folder Inbox, expanded a four-message thread with a 13:37 preview
  and selected its 09:32 child. Collapsing the thread moved the visible
  highlight to the parent. Reopening restored the child highlight. The
  reader kept the 09:32 card open in all three states. Accessibility
  reported the same expanded card, the latest message remained collapsed,
  and the parent action changed from Collapse Thread to Expand Thread and
  back. The captured tree did not expose a separate selected attribute
  for the child. This is visual and accessibility-tree evidence only.

## Print and automated checks

The focused run passed 145 tests in 13 suites. A temporary test in the
isolated test checkout compared the actual print view for one and two
messages across four families, three sizes and both rich-renderer settings.
All 48 combinations preserved the attributed string, bounds, exported HTML,
plain text and original sender HTML. The body used the 13-point system
font. Heights stayed at 206 and 353 points respectively. This check covered
the renderer without opening a print dialog.

The annotated window recording is private. This run does not establish
server durability, message sending, scheduled or encrypted recovery,
VoiceOver speech, physical iPhone behavior or final release acceptance.
