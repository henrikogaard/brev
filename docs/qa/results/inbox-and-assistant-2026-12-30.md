# Inbox and assistant acceptance, 30 December 2026

## Test setup

The Mac mini ran macOS 27.3.1 and Xcode 27.2 on Apple M6 with 16 GB of
memory. All app launches used dated, isolated test builds with synthetic
mail. The Mac builds used Debug with whole-module optimization (`-O`) so
the mock account was available. No personal mailbox was connected.

## Launch and scrolling

The starting point was `f5eb1dd6e`. The strict mock distributed 10,000
extra messages among several folders, leaving 6,033 headers in Inbox.
The launch harness recorded 20 fresh processes after one warm-up.

| Baseline marker | Median | p95 |
| --- | ---: | ---: |
| Open to first completed list load | 550 ms | 564 ms |
| Open to workspace ready | 979.5 ms | 997 ms |
| Resident memory two seconds after launch | 233 MiB | 236 MiB |

The first marker measures data availability. The second records workspace
setup, which originally included an offline-retention pass. Neither
establishes when the user can select the first message. The [live run
procedure](../performance-live-run.md) measures that separately on a
warm mail cache.

Cua delivered 42 scroll inputs in each direction. Instruments returned
no rows in the Animation Hitches frame-lifetime or hitch tables. An empty
trace cannot establish the refresh rate. The strict sandbox showed the
plain-text recovery notice on HTML messages, so those opens are excluded
from formatted-message timings.

### Optimized test build with formatted messages

The content QA build used 16,607 extra messages to put exactly 10,000
headers in Inbox. The mock creates them at launch and returns them in one
page. A typical cached account fetches a smaller first page. The different
fixtures and rendering modes make the two runs unsuitable for a direct
speedup comparison. These readings precede the final removal of duplicate
folder reconciliation and badge updates.

A temporary probe recorded the first main-queue callback with an attached
row and a nonempty visible rectangle. The probe was present only in the
measurement copy. It measures presentation readiness, without confirming
that the window server presented a frame or that the first click worked.

One of 20 measured launches produced no timing markers. Three more
launches with the same configuration brought the sample to 22. The
visible-row p95 exceeded the 800 ms target by 120 ms and was within the
1,500 ms hard limit. The warm-cache launch target remains unverified.

| Launch marker | Median | p95 |
| --- | ---: | ---: |
| First completed list load | 556.5 ms | 569 ms |
| Workspace ready | 827 ms | 838 ms |
| First visible row callback | 830 ms | 920 ms |
| App resident memory after three seconds (23 runs) | 269 MiB | 273 MiB |

| Scenario | Observation |
| --- | --- |
| First automatic HTML open with cold WebKit | 539 ms |
| 27 subsequent selections across three HTML messages | 24 ms median, 32 ms p95, 107 ms maximum |
| App resident memory after opening messages | 290.1 MiB |
| Immediately after scrolling and after 60 seconds idle | 290.7 MiB, then 290.7 MiB |
| Last idle CPU sample | 0.3% |

These repeated opens exercise reader reuse. A mixed sample of distinct
cached threads with attachments is still needed for the release budget.
The memory reading covers the app process. It does not include WebKit
helper processes or establish long-term memory use.

During 28 scroll inputs down and 28 back up, the display link reported
1,557 callback intervals around scroll events. The target was 16.67 ms,
the median was 16.67 ms and p95 was 25.25 ms. Of those intervals, 78
exceeded 1.5 times the target. Scheduling delays merit further profiling.
Measuring presented frames still requires a working Core Animation trace.
The position tests support retaining the bounded SwiftUI list. A switch
to NSTableView would need evidence that the list itself causes missed frames.

## List stability and chat continuity

- A hosted macOS list with 10,000 rows preserved the offset of a partially
  visible row within one point during forward and backward window changes.
  A separate prepend test also passed. The projection tests cover removal
  of the window's first row, removal of its neighbors, date collapse,
  explicit reset and traversal of all 10,000 rows in both directions.
- Hosted unified-inbox keyboard navigation and the indexed selection tests
  passed. Reconciliation and rendering now use the same ordered snapshot.
- A separate executable wrote five synthetic conversations through
  `MailboxChatStore` with a test key and exited. A second process restored
  distinct answers for Inbox, two senders and two threads. Unsent drafts
  stayed out of the archive. Unit tests also checked account removal,
  starting over and selecting a newly cached parent while a reply was in
  progress. This exercises the storage boundary without a signed-in app
  relaunch or changes to Keychain.
- In a synthetic stream of 1,025 chunks, the controller preserved the next
  draft, returned the full answer in order and published fewer than one
  transcript update per four chunks. A queued send across a provider
  change left the question in its original draft.

## Assistant setup

The automated setup test uses five local stand-ins. Each verifies its own
launch arguments or environment and responds to ACP initialization and
session creation through the XPC helper. No question is sent. The isolated
mail probe must advertise an empty tool list, even if an account is enabled
for external MCP clients.

The real-client check ran on the same Mac with a temporary home and no
signed-in accounts. A local XPC listener ran the helper with the catalog
launch plans. The mail bridge completed initialization and returned zero
tools using the standalone `brev-mcp` build product. The copy inside the
strict mock app could not open that connection. This check does not
establish that the distributed app and its embedded helper work together.
No prompts were sent to a provider.

| Installed client | Observed result in an empty profile |
| --- | --- |
| Mistral Vibe 3.2.9 | Timed out at 60 seconds on a cold start. With the new allowance Vibe reached sign-in after 115 seconds. A warm run took 18 seconds. |
| Antigravity 1.6.6 | Reached sign-in. |
| Gemini CLI 0.74.1 on Node 24.24.0 | Usage reporting tried to start a blocked process. A separate test profile with usage statistics disabled reached sign-in. |
| Codex with codex-acp 2.18.0 | Reached sign-in. |
| Grok Build 2.0.31 | Reached sign-in. |

Vibe's entry point and agent imports took about 59 and 48 seconds
respectively while the disk was busy. The new setup allowance is 150
seconds for Vibe alone. The final check exercised the default setup
deadline and left the ordinary request timeout at 30 seconds.

Gemini's GPU reporting called `system_profiler` via a shell during
initialization. The final check confirmed that Brev keeps the process
restrictions in place and explains the `privacy.usageStatisticsEnabled`
setting on this failure. Only the
temporary test profile had that option changed. No existing provider
profile was modified. Authenticated sessions and mail tool calls with
real accounts remain unverified.

## Appearance and regression checks

Paper and Graphite were inspected on the Mac and in iOS 27.2 simulators
for iPhone 17 Pro and iPad Pro 11-inch. The iPad account line now uses
the same secondary text color as the phone. The new snapshots show the
full subtitle and a narrow column retaining the unread count.

The iOS app and test suite were built with Xcode. The final heading
check incrementally recompiled the affected Swift files and relinked the
simulator products. All 59 checks in six suites passed with English,
24-hour time and UTC matching the reference images. These included the
root view, compact accessibility heading, paging, mailbox and message
list images, and chat storage. No physical iOS device was tested.

The final Mac assistant and helper runs passed 229 tests. The focused
Mac mail run passed 255 functional checks. Four existing
sidebar images differed on this host. The system empty-state content
sat nine points lower. The reference images were left intact. A separate
Keychain round-trip test returned `-25308` in the SSH session, where
interactive access was unavailable.

## Follow-up regression checks

The Mac tests used a scripted ACP helper and the mail broker. Switching
from an IMAP parent to a linked reply and back replayed both exchanges.
Selecting a reply kept the existing grant alive until Send. The next
question revoked that grant and a further question on the same message
reused the session without duplicating the transcript.

The 70 assistant and helper checks included real local sockets in
temporary directories for three simulated app identities. The helper
accepted its own host's socket with the required owner and permissions
and rejected other identities. This does not exercise a signed app and
its bundled helper together on a Mac with a long home path.

All 62 focused Mac mail tests passed. They covered the selection visible
at Send before and after the controller updates, a repeated Send, changed
thread anchors, and a reused row with two markers for the same message.
The startup tests exercised the retention rules for a late second account
and a retry after a partial load. They used simulated source revisions.

Five focused iOS checks passed on the iPad simulator using the production
viewport and heading policies. A hidden cell could not displace the live
row. The unfolded phone kept the compact toolbar width. The hosted heading
checks also passed at five phone and three tablet text-size and width
combinations. These check the heading in isolation, without resizing a live
split view.

On iPad Pro 11-inch, the new accessibility image repeated successfully.
The existing Paper and Graphite references differed in text rendering.
On iPhone 17 Pro, the model used by CI, both existing images matched
unchanged. The new reference was recorded there and all four tests in
the two heading suites passed on the repeat run. Both simulators ran
iOS 27.2. The lint script passed on the 17 changed Swift files.
