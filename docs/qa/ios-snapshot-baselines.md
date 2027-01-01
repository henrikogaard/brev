# iOS snapshot baseline policy

No pull request check fails on an iOS pixel difference today. The non-blocking
`iOS pixel comparison` job in `.github/workflows/snapshot-review.yml` compares
the suites in `.github/snapshots/ios.txt` on GitHub's `xcode-27` runner with
Xcode 27.2, iOS 27.2 and an iPhone 17 Pro simulator that the job creates, the
setup most references were recorded on. It fixes the test language and region
to `en` / `en_US` so host locale settings cannot change dates, number formatting
or localized controls. The job never changes a reference. It uploads the expected,
actual and difference image of every mismatch as `ios-pixel-mismatches`, and the
picture of a test that has no reference yet.

The job becomes a gate when every mismatch has been explained and the
maintainer has accepted the references. Until then, a red job means "look at
the images", not "the change is wrong". The Build workflow only checks that the
required reference files and this metadata exist.

References are not refreshed merely because pixels differ. A refresh requires
visual inspection that explains every change: platform rendering drift, or an
intentional product change linked to its issue and acceptance criteria. Do not
accept unrelated text, ordering, spacing, or state changes. Commit reviewed
PNGs with this metadata updated. Under `xcodebuild`, prefix recording variables
with `TEST_RUNNER_` so they reach the test process; compare again without them.

References are drawn at the default text size. Pictures at accessibility sizes
made the design hard to judge and were removed on December 28. Tests that measure
the layout without a picture still cover larger text. Older notes below that
mention accessibility 3 or 5 describe references that no longer exist.

## Compared on iOS 27.2

The December 30 [Paper and Graphite review](https://github.com/henrikogaard/brev/pull/546)
used [the iPhone 17 Pro comparison](https://github.com/henrikogaard/brev/actions/runs/52656725753/job/162976564837)
with Xcode 27.2, iOS 27.2 and English (US). The 74 refreshed images keep the
same dimensions. Paper now uses a white canvas, Graphite uses charcoal, and
both use blue for actions and unread markers.

- In 26 mail and utility images, Home, search results, selection controls,
  import notices, folded messages and sheets retain their text, order and
  state. The light Move To capture omits the native search prompt in both versions.
- In 24 Calendar, Contacts, Tasks and workspace images, the selected contact
  gains an outline. Calendar positions, task dates, split panes and dock
  placement stay fixed.
- In 24 Settings images, the theme previews and sidebar show the new surfaces.
  Custom accents, switch states, warnings and the selected theme stay the same.
  The disabled Apply label in the dark theme picker is dark in both captures.

The [follow-up comparison](https://github.com/henrikogaard/brev/actions/runs/52667993453/job/163011476276)
matched all 74 references above. We reviewed and refreshed the two remaining
Graphite images on the same simulator. Only the mailbox label and three event
dots changed from the previous run. Ask Brev shows the mailbox address when
there is no scope menu, with all four suggestions and the provider still visible
at 340 pt. In Month view, the dots on the selected day now measure 3.004:1
against the highlight in sRGB, up from 2.627:1.

The December 26 mail shortcuts pass uses Xcode 27.2 and the iPhone 17 simulator on iOS 27.2 in English (US). These fixed-width fixtures cover the From address and account color in Quick Reply, a translated subject and body, the Join action on Home and the typed time field in Schedule Send and Create Meeting. The translation fixture uses sample text and requires no language download.

The Home pass uses Xcode 27.2 and the iPhone 17 Pro simulator on iOS 27.2 in English (US). Check the new Home row above Favorites, including large text and the iPad sidebar. On this runtime the compact setup block sits four points higher in the native list. Two captures matched, and correcting for that offset left the block pixel-identical. The dock and toolbar stay fixed.

The December 17 inbox pass uses Xcode 27.2 (27B52), iPhone 17 Pro with iOS 27.2, English (US). Check the result rows under the sender refinements, the 320 pt Small and Compact list, both profile forms, account headings, unboxed counts and the selected Settings category. The dark split fixture keeps the title and picker on the detail background.

The December 17 pass uses Xcode 27.2 (27B52) and iOS 27.2 on iPhone 17 Pro in English (US). Reviewed the adaptive calendar grids, contact directory and task changes in light, dark and accessibility 3 where applicable. The directory fixtures cover both Duo postures and iPad. The second pass checks the single row of Week headings, the hour ruler, the collapsed Month at accessibility sizes, the selected iPad contact and task deadlines in the fixture’s UTC time zone.

The December 15 workspace pass uses Xcode 27.2 and iOS 27.2 on the iPhone 17 Pro simulator in English (US). The day grid starts near the first event, with the provider stripe and themed text. The dark month marker uses contrasting text. Task detail checks a long title with wrapping actions in light, dark and accessibility 3.

| Test | Reference | Verification |
| --- | --- | --- |
| `CompactReaderSnapshotTests/quickReplyBar(dark:)` | `CompactReaderSnapshotTests/quickReplyBar-dark.quick-reply-*.png` | The sender address, color dot, Expand and Send fit the light and dark 390 pt reader. |
| `CompactReaderSnapshotTests/translatedMessage()` | `CompactReaderSnapshotTests/translatedMessage.translated.png` | The translated subject and wrapping body fit at 340 pt. |
| `NativeUtilitySheetsSnapshotTests/createMeeting()` | `NativeUtilitySheetsSnapshotTests/createMeeting.meeting-light.png` | The typed time appears above both date pickers. |
| `PhoneMailboxSnapshotTests/home(dark:)` | `PhoneMailboxSnapshotTests/home-dark.*.png` | Graphite and Paper at 340 pt with a Join button and meeting host, a task, an unread reply and shortcuts to Ask Brev and Inbox. |
| `PhoneMailboxSnapshotTests/askBrev()` | `PhoneMailboxSnapshotTests/askBrev.graphite.png` | The mailbox, provider, four prompt shortcuts and composer fit a narrow phone. |
| `PhoneMailboxSnapshotTests/assistantSheetUndo(name:height:)` | `PhoneMailboxSnapshotTests/assistantSheetUndo-name-height.*.png` | After a bulk archive, Undo and Dismiss stay below the message field at half-sheet height (Paper) and at 300 pt, the height left above a keyboard (Graphite). Recorded by the [iOS comparison for #551](https://github.com/henrikogaard/brev/actions/runs/53049394013/job/164285724906). No keyboard is drawn. |
| `PhoneMailboxSnapshotTests/liveSearchResults(dark:)` | `PhoneMailboxSnapshotTests/liveSearchResults-dark.*.png` | Graphite and Paper show two messages below one row of filters. |
| `PhoneMailboxSnapshotTests/profiles(hasOwn:)` | `PhoneMailboxSnapshotTests/profiles-hasOwn.*.png` | The Profiles page before the first one is made, in dark mode, and with a saved profile and its mailboxes in light mode. |
| `PhoneMailboxSnapshotTests/accountServices(dark:)` | `PhoneMailboxSnapshotTests/accountServices-dark.*.png` | The last step of adding an account: Calendar, Contacts and Tasks with one Connect each, and Continue with Mail Only. |
| `PhoneMailboxSnapshotTests/outbox()` | `PhoneMailboxSnapshotTests/outbox.standard.png` | Scheduled messages, one that needs a look, and changes waiting to sync. |
| `PhoneMessageListSnapshotTests/smallestRows(dark:)` | `PhoneMessageListSnapshotTests/smallestRows-dark.*.png` | Read and unread messages in Compact with Small text and a one-line preview. |
| `SettingsFormSnapshotTests/splitRoot()` | `SettingsFormSnapshotTests/forms.split-root-dark.png` | Regular width with Accounts selected alongside its pane. |
| `PhoneMailboxSnapshotTests/searchPanel(dark:)` | `PhoneMailboxSnapshotTests/searchPanel-dark.*.png` | Xcode 27.2, iPhone 17 Pro, iOS 27.2, en_US. Field filters, sender suggestions and the space below them share the Graphite or Paper canvas. |
| `PhoneMailboxSnapshotTests/folderAppearance(dark:)` | `PhoneMailboxSnapshotTests/folderAppearance-dark.*.png` | Xcode 27.2, iPhone 17 Pro, iOS 27.2, en_US. Four-column folder picker with an explicit airplane icon and inherited teal, in dark and light mode. |
| `PIMNativeChromeSnapshotTests/directory(hinge:)` | `PIMNativeChromeSnapshotTests/directory-hinge.*.png` | Same simulator. Duo uses the search button. Landscape iPad keeps the field visible and reserves room beside the detail for the switcher. |
| `PIMNativeChromeSnapshotTests/flatDirectory()` | `PIMNativeChromeSnapshotTests/flatDirectory.flat.png` | Xcode 27.2, iPhone 17 Pro, iOS 27.2, en_US. Simulated flat Duo safe area, 390 pt directory, trailing switcher and full-height contact detail. |
| `PIMNativeChromeSnapshotTests/portraitDirectory()` | `PIMNativeChromeSnapshotTests/portraitDirectory.drawer.png` | Same environment. Flat portrait Duo with a leading directory drawer, dimmed contact detail and bottom switcher. |
| `PIMNativeChromeSnapshotTests/agenda(variant:)` | `PIMNativeChromeSnapshotTests/agenda-variant.agenda-*.png` | Xcode 27.2, iPhone 17 Pro, iOS 27.2, en_US. System clock in light, explicit 24-hour clock in dark. |
| `PIMNativeChromeSnapshotTests/dayGrid(variant:)` | `PIMNativeChromeSnapshotTests/dayGrid-variant.day-*.png` | Event titles, hours and provider colors from the first appointment. |
| `PIMNativeChromeSnapshotTests/weekGrid(variant:)` | `PIMNativeChromeSnapshotTests/weekGrid-variant.week-*.png` | Seven-day navigation above three columns. |
| `PIMNativeChromeSnapshotTests/monthGrid(variant:)` | `PIMNativeChromeSnapshotTests/monthGrid-variant.month-*.png` | Selected date and daily agenda below the grid. |
| `PIMNativeChromeSnapshotTests/contactRow(variant:)` | `PIMNativeChromeSnapshotTests/contactRow-variant.contact-row-*.png` | Name and subtitle hierarchy with the new row spacing. |
| `PIMNativeChromeSnapshotTests/taskRows(variant:)` | `PIMNativeChromeSnapshotTests/taskRows-variant.task-rows-*.png` | Due dates and separate checkboxes without repeated group names. |
| `PIMNativeChromeSnapshotTests/taskDetail(variant:)` | `PIMNativeChromeSnapshotTests/taskDetail-variant.task-detail-*.png` | Long title with wrapping actions and no duplicate completion control. |
| `PIMNativeChromeSnapshotTests/workspacePositions()` | `PIMNativeChromeSnapshotTests/workspacePositions.dock-envelope.png` | Xcode 27.2 (27B52), iPhone 17 Pro, iOS 27.2, en_US. Mailboxes toolbar and bottom section switcher align with Calendar/Contacts/Tasks while showing the Home row above Favorites and unboxed unread counts (`3`). |
| `PhoneMessageListSnapshotTests/portraitDrawerHeading()` | `PhoneMessageListSnapshotTests/portraitDrawerHeading.inbox.png` | Same environment. A 401 pt inbox drawer with the account name and a four-digit unread count below the toolbar. |
| `SettingsFormSnapshotTests/page(_:)` | `SettingsFormSnapshotTests/forms.page-*.png` | The Settings pages without a test of their own: Mailboxes, Writing, Rules, AI, Privacy, Storage and General. |
| `BrevSettingsSnapshotTests/davConnectSheetRendersSubmissionError()` | `BrevSettingsSnapshotTests/davConnectSheetRendersSubmissionError.submission-error.png` | Same environment. Editing enabled for a new connection, permission disclosure and server error. |
| `SettingsFormSnapshotTests/pimSources(variant:)` | `SettingsFormSnapshotTests/forms.pim-sources-*.png` | Same environment. One service's page in light and dark: long names wrap beside their switches, and a lock marks what can only be read. |
| `SettingsFormSnapshotTests/subpage(_:)` | `SettingsFormSnapshotTests/forms.subpage-*.png` | Same environment, light. The pages behind the main ones that have no test of their own, opened through the real Settings navigation with sample content. |
| `SettingsFormSnapshotTests/editors()` | `SettingsFormSnapshotTests/forms.rule-*.png`, `forms.template-light.png` | Same environment, light. The form for a rule in Brev and one on the server, and the form for a template. |
| `SettingsFormSnapshotTests/assistants(_:)` | `SettingsFormSnapshotTests/forms.ai-*.png` | Same environment, light. The AI page with an assistant in use, the pages behind it, and the forms for a new assistant, a key and a remembered fact. |
| `SettingsFormSnapshotTests/signInCodes(variant:)` | `SettingsFormSnapshotTests/forms.signin-codes-*.png` | Xcode 27.2, iPhone 17 Pro, iOS 27.2, en_US (#239). Codes, Links and After use for the account that has them, and one line for the account that does not. |
| `MegaThreadConversationSnapshotTests/megaThreadPhoneStates(_:)` | `MegaThreadConversationSnapshotTests/megaThreadPhoneStates-_.phone-*.png` | Xcode 27.2, iOS 27.2, en_US / nb_NO (#523). 80-message conversation showing starter anchors, folded `"Show 58 earlier messages"` + `"Show All"` banner in Paper light and Graphite dark, `+40` step-revealed `"Show 18 earlier messages"` (hiding `"Show All"`), fully unfolded contiguous cards, and Norwegian Bokmål `"80 meldinger"` / `"Vis 58 tidligere meldinger"` / `"Vis alle"`. |
| `BrevMailRootViewSnapshotTests/rootViewCompactLayout()` | `BrevMailRootViewSnapshotTests/rootViewCompactLayout.root-compact.png` | Compact Mailboxes uses the full phone viewport. The initial sync message, Check Again, Compose and all four workspace buttons remain visible. |
| `BrevMailRootViewSnapshotTests/rootViewWideLayout()` | `BrevMailRootViewSnapshotTests/rootViewWideLayout.root-wide.png` | #53: corrected the phone-cropped capture to the actual 960×600 initial empty-reader surface. Does not prove a loaded three-column layout. |
| `MessageDetailViewSnapshotTests/bodyLoadErrorState()` | `MessageDetailViewSnapshotTests/bodyLoadErrorState.body-load-error.png` | #53: reviewed theme contrast refresh; error state/copy preserved. |
| `BrevMailSnapshotTests/threadMessageCardCollapsedRenders()` | `BrevMailSnapshotTests/threadMessageCardCollapsedRenders.collapsed-brev-paper.png` | #53: explicit Brev Paper, fixed 12:00 timestamp and 480×80 capture; Sigrid Moen fixture preserved. |
| `BrevMailSnapshotTests/threadConversationViewRendersDeterministically()` | `BrevMailSnapshotTests/threadConversationViewRendersDeterministically.thread-conversation-deterministic-brev-paper.png` | #53: compact conversation metadata and menu; Hemsedal content and message count preserved. |
| `BrevMailSnapshotTests/composeViewRendersSignaturePicker()` | `BrevMailSnapshotTests/composeViewRendersSignaturePicker.signature-picker.png` | #53: reviewed toolbar changes; Work signature picker remains visible. |
| `ComposeViewSnapshotTests/emptyCompose()` | `ComposeViewSnapshotTests/emptyCompose.empty-compose.png` | #53: Close/mode/Send above, Attach/More below; empty fields and sender preserved. |
| `ComposeViewSnapshotTests/longRecipientAddress()` | `ComposeViewSnapshotTests/longRecipientAddress.long-recipient-compose.png` | #281. Xcode 27.2, iOS 27.2, iPhone 18 Pro Max, English (US), fixed 390 × 844 pt. The chip truncates in the middle and keeps the domain suffix and remove button visible. |
| `ComposeViewSnapshotTests/replyCompose()` | `ComposeViewSnapshotTests/replyCompose.reply-compose.png` | #53: same toolbar changes; recipient chip, subject, sender and quoted body preserved. |
| `ComposeNativeSheetsSnapshotTests` | `ComposeNativeSheetsSnapshotTests/*.png` (10 references) | iOS compose slice: Insert Link (new, existing link), Schedule Send (quick picks, typed time and custom date, calendar and locale pinned to UTC / en_US), Templates (populated, empty), Drive sheet chrome at phone width, Cc/Bcc rows, Description, and a suggestion from AI Writer. Rendered in a real `UIWindow`. |
| `MessageDetailViewSnapshotTests/noSelectionPlaceholder()` | `MessageDetailViewSnapshotTests/noSelectionPlaceholder.no-selection.png` | #53: reviewed theme contrast refresh; envelope and no-selection copy preserved. |
| `MessageDetailViewSnapshotTests/headerPresentRendersSubjectAndSender()` | `MessageDetailViewSnapshotTests/headerPresentRendersSubjectAndSender.header-present.png` | #53: reviewed secondary-text contrast and body sizing; subject, sender, recipients, date and snippet preserved. |
| `PhoneMessageListSnapshotTests` | `PhoneMessageListSnapshotTests/*.png` (7 references) | iOS list slice: unread and read rows (light, dark), compact All Inboxes row, selection circles (ticked/unticked), plain date heading next to the collapsible one, system empty state. Reviewed: accent dot only on unread, semibold sender only on unread, no account line on the compact row. |
| `PhoneMessageListSnapshotTests` `searchFootnoteFailed`, `searchFootnoteServerStage` | `PhoneMessageListSnapshotTests/searchFootnote*.png` (2 new references) | iOS search slice: the status band is now a footnote (no fill) under the results; failed search with Try Again, and cached matches while the server searches (dark). `PhoneMailboxSnapshotTests/inbox(dark:)` references were re-recorded without the old search capsule, which the system search field replaced. |
| `PhoneMailboxSnapshotTests` `expandedInbox` and `inbox` | `PhoneMailboxSnapshotTests/expandedInbox.expanded-standard.png`, `inbox-dark.{light,dark}.png` | iOS list slice: rows now show the accent unread dot instead of the thin bar; thread count and sender metadata unchanged. Re-recorded only these four; the other `PhoneMailboxSnapshotTests` references already fail to compare on this host and were not touched. |
| `SettingsFormSnapshotTests` (root, accounts, notifications, appearance, themes, sign-in codes and services × light and dark) | `SettingsFormSnapshotTests/forms.<pane>-<variant>.png` | Settings panes as inset-grouped forms (iOS slice 7). Notifications shows the denied state, Open Settings row and Alert tone picker. The theme picker previews both terminal palettes. |

Pushed-reader slice (iOS UX audit slice 1, 2026-10-09). Refreshed after
visual review of each diff, all tied to the reader changes: the 44 pt sender
and "to" rows, the "to …" line replacing the raw address on expanded
conversation cards, and the conversation header losing the mailbox address
row. `MessageDetailViewSnapshotTests/headerPresentRendersSubjectAndSender()`,
`BrevMailSnapshotTests/threadMessageCardExpandedRenders()`,
`BrevMailSnapshotTests/threadConversationViewRendersDeterministically()`,
`PhoneMailboxSnapshotTests/detachedReader()` and
`PhoneMailboxSnapshotTests/conversation(accessibility:)` were re-recorded. New
suite `CompactReaderSnapshotTests` (expanded card light and dark, collapsed card
at AX3, quick-reply bar light and dark, undo toast) joins the required lane.

The list intentionally stays small and deterministic. It is not a claim that
every snapshot suite is baseline-complete. The dated notes below call it the
required lane, which was the plan before the comparison ran in hosted CI.

The seven formerly WebKit-backed cases now use the injected
`HTMLBodyRenderTarget.staticSnapshot` target for their UIKit chrome checks in
the required iOS lane. `HTMLBodyWebViewStore` creates WebKit lazily, so plain,
collapsed, and no-selection states do not start a WebContent process. The HTML
document wrapper, remote-content load plan, and blocker rule remain covered by
semantic tests.

| Probe | Disposition |
| --- | --- |
| `BrevMailSnapshotTests/threadMessageCardCollapsedRenders()` | Refreshed after visual review; current fixture renders Sigrid Moen. |
| `BrevMailSnapshotTests/threadConversationViewRendersDeterministically()` | Refreshed after visual review; current fixture renders the Hemsedal thread. |
These references were visually inspected and are now part of the required
lane; the previously pending references are no longer deferred debt.

The AppKit suites that are compiled out of an iOS destination are listed in
`.github/snapshots/macos.txt` and compared on `xcode-27`, which runs macOS 27.
Record macOS references on macOS 27 too: macOS 26 draws text differently and
leaves the sidebar of a split view blank in an offscreen picture. The runner also
draws dark switches, pickers and selected segments a shade darker than a Mac with
macOS 27.3. A Settings picture with many of them can fail there and pass on
GitHub, so take its reference from the job's `.actual.png`. Both comparisons fail
when a listed suite runs no tests, so neither job can report success for
comparing nothing.

## Privacy wording on iOS, 1 January 2027

For [#556](https://github.com/henrikogaard/brev/pull/556), we reviewed the
[iPhone 17 Pro comparison](https://github.com/henrikogaard/brev/actions/runs/53139759791/job/164579861720)
at `dd96aad75` with Xcode 27.2, iOS 27.2 and English (US). Four light
`SettingsFormSnapshotTests` references use that run’s actual images. The
375-point width, heights, controls and selected values stay the same.

- `page-ai` and `ai-in-use` show when setup can contact the provider and how
  writing samples can include mail to others at the same domain. The active
  assistant has a shorter “Turn off AI in Brev” label. Its 1,100-point view
  ends after the writing warning. The shared chat context footer is visible
  in `page-ai` and falls below the captured area in `ai-in-use`.
- `ai-memory` adds a line about sharing saved facts and keeping them when
  memory is off. The example facts and actions move down 18 points.
- `page-storage` explains local indexing and permission to share excerpts
  for one question. The storage values and attachment switch are unchanged.

## Privacy wording on macOS, 1 January 2027

For [#556](https://github.com/henrikogaard/brev/pull/556), we reviewed the
[macOS 27 comparison](https://github.com/henrikogaard/brev/actions/runs/53139759791/job/164570702339)
at `dd96aad75` with Xcode 27.2 and English (US). The 15 Settings references
come from that job's actual images. The explanations fit and the selected
assistant, switches, accounts and action order stay the same.

- Five AI pages grow by 68 pixels to explain setup, writing samples and chat
  context. The chat note now sits next to what AI can see. The neutral
  “Installed” label follows [#546](https://github.com/henrikogaard/brev/pull/546).
- Three Memory pages and Storage grow by 15 pixels for the extra line
  about saved facts or access to indexed attachment excerpts.
- Both external app views and four Privacy Choices views keep their size.
  The copy explains mail permissions, calendar access and image exceptions.

The two JMAP setup pictures and the light server setup picture also differed.
The fields shifted vertically by one to four pixels. Their labels and controls
were unchanged. We kept all three Mail references.

## Explicitly deferred suites

These tests remain in the source tree and are probed separately or require a
semantic baseline decision. They must not be silently added to (or removed
from) `.github/snapshots/ios.txt`.

| Suite | Reason it is deferred | Next action |
| --- | --- | --- |
| `BrevMailSnapshotTests` | Remaining folder/theme cases still have fixture text/order differences from older references (English folder names versus the older Norwegian reference). | Resolve the intended fixture semantics before refreshing the remaining cases. |
| `BrevMailViewSnapshotTests` | UIKit tests have no committed references; first-run recording is not platform drift evidence. | Review and record deterministic iOS 27 references as a dedicated baseline change. |
| `MessageNoteSheetSnapshotTests` | Existing references show semantic/layout differences on the current branch. | Review product intent before recording. |
| `AllAttachmentsViewSnapshotTests`, `MessageRawSourceSheetSnapshotTests` | No committed UIKit references. | Add reviewed references in separate focused changes. |

`ImportProgressBannerSnapshotTests` left this table when its references were
committed, and `ios.txt` compares it.

Run `scripts/check-ios-snapshot-baselines.sh` before changing the list. It
fails if required references disappear or a deferred suite is no longer
documented, preventing a failing suite from being dropped just to make CI
green.

## PR #47 phone layout follow-up — 2026-09-19

`PhoneMailboxSnapshotTests` adds four iOS 27 references (inbox/search and folder
hierarchy, light and dark). These are intentional layout baselines: the search
control is bounded to 44 points, phone rows retain previews and wrap subjects,
and folder disclosure no longer consumes an empty leading column. The references
were visually inspected before comparison. The required iOS lane now selects
this suite. Older deferred snapshot debt remains separate.

The app-hosted `MailboxLayoutTests` reproduces the unbounded UIKit field at
319 points before the fix, then verifies a 44–52 point field under a full-screen
height proposal. This behavioral sizing test does not depend on pixels.

The same suite also covers a 660pt regular-width compose scene with a signature.
The reference was inspected on iPad Pro 13-inch / iOS 27 after moving secondary
iOS compose tools into overflow; Close, Send and More remain visible.

The narrow compose reference uses the iPhone-hosted regular-width fixture to
match the required CI destination. Comparing it with the iPad-hosted render
showed text antialiasing differences only; control positions, labels and state
were unchanged. The iPad comparison passed against its original capture.

## Compact settings rows — 2026-09-20

`CompactSettingsRowSnapshotTests` covers template and local-rule rows at 216pt
and 271pt content widths, representing padded 320–375pt phone settings. The
before render visibly lost the text and trailing actions. The reviewed new
references put content above Pin/Enable, Edit and a 44pt overflow menu; reorder
and Delete remain available in that menu. These two references join the iOS 27
CI lane. An existing iOS-only snapshot fixture enum needed internal visibility
for the Settings test target to compile; no unrelated references were refreshed.

The same suite now includes full Signature sections at 320pt and 375pt. The
old row collapsed the name field; the reviewed references keep the field on
its own line and put Enabled plus a 44pt action menu below it. Both sizes were
visually inspected before comparison. All three newly enlarged settings action
rows (templates, rules, signatures) now have compact coverage.

All `PhoneMailboxSnapshotTests` references are required by
`scripts/check-ios-snapshot-baselines.sh`, including on CI hosts that cannot
run the iOS 27 pixel comparisons. Missing or empty phone references fail the
presence gate.

The detached-reader action bar (660-point regular-width scene) and thread-summary
Retry panel have iOS 27 references covering their 44-point touch targets.

## Full native audit follow-up (#53 / PR #52) — 2026-09-20

The approved audit changes intentionally update the sidebar, reader metadata,
body sizing, theme contrast and compose controls. All modified references above
were inspected before comparison; evidence is in
[the native audit report](native-audit-polish-2026-09-20.md).

The phone suite now contains eight tests / thirteen rendered cases, including
two-account light/dark sidebars with a long account label and genuine nested
folders. Sidebar fixtures include navigation hosting. Standard/AX5 reader and
320 pt compose fixtures now set UIKit content-size traits explicitly, so the
large-text reference cannot silently render standard text. These six added
presence checks join the inventory script. The final iOS selection passes
eighteen tests in five suites on iOS 27 with `en` / `en_US`.

The 660 pt compose reference now shows Close, mode and Send across the header,
with Attach/More below the form. This supersedes the earlier overflow placement
described in the PR #47 history above. Deferred suites remain explicitly separate.

## iOS compose slice — 2026-10-09

The compose sheet changed on purpose, so `ComposeViewSnapshotTests/emptyCompose()`,
`ComposeViewSnapshotTests/replyCompose()`,
`BrevMailSnapshotTests/composeViewRendersSignaturePicker()`,
`PhoneMailboxSnapshotTests/narrowCompose()` and both `phoneCompose(accessibility:)` references were re-recorded after visual
review. Every difference is explained by the slice: a text "Cancel" replaces the
✕, the reply quote now uses the Dynamic Type body font instead of UIKit's small
default font, and the reply attribution line is localized and in local time
(`replyCompose()` pins `ComposeReplyFormatter` to `en_GB` / UTC so the text does
not depend on the machine). At accessibility sizes the centred title is dropped
so Cancel and Send keep their room.

Recorded on the iOS 27.0 (24A434) simulator, iPhone 17 Pro. On that runtime
`PhoneMailboxSnapshotTests` references for views this slice does not touch
(favourites, settings categories, folder hierarchy, sidebar, search) also fail
to compare locally; they were left untouched and still need a runtime-matched
refresh.


Mailboxes list slice (iOS UX audit slice 8a, 2026-10-10). The sidebar became a
native inset-grouped list with a large title, so the five phone sidebar
references were re-recorded after visual review with `-testLanguage en
-testRegion en_US`: `PhoneMailboxSnapshotTests/accessibleFavorites()`,
`mailboxes(dark:)` and `twoAccountMailboxes(dark:)` (both appearances). Two
cases are new: `mailboxesAccessibility5()` (AX5, apps and an expanded account)
and `ipadSidebarLongAccountName()` (a long account name wraps instead of
truncating).

### Mailbox redesign (PR #436, 2026-12-12)

Reviewed the four `PhoneMailboxSnapshotTests` inbox and expanded inbox references
on iPhone 18 Pro, iOS 27.2, Xcode 27.2, en / en_US. The sender leads the row,
unread subjects use medium weight, and the space between lines follows density.
The light and dark rows keep the timestamp, unread dot and preview. At the
accessibility size the subject still wraps above the preview and the reply
stays connected to its parent. The iOS 27.0 reference runtime was unavailable.

The wide empty reader no longer includes a bottom search field. Search now
belongs to the list. Added the missing Mailboxes toolbar reference for the
inline Favorites edit action. The unhosted snapshot omits the glass Settings
button, so the Settings route was also checked in the running simulator.
Sixteen other phone snapshot mismatches reproduced byte-for-byte on 1d8f42b1
with this runtime. Their references are unchanged.

### Mailbox controls and setup covers (2026-12-13)

Reviewed eight sidebar references in `PhoneMailboxSnapshotTests` and the
compact and unfolded Calendar, Contacts and Tasks covers in
`PIMRootViewSnapshotTests` on iPhone 18 Pro, iOS 27.2, Xcode 27.2, en / en_US.
The iOS 27.0 reference runtime was unavailable.

The sidebar captures show the taller rows, independent disclosure controls,
inline Favorites edit action, wrapped account names and the current utility
dock at accessibility sizes. Some older references still showed leaf
chevrons and a separate Apps section. In the running simulator, taps near
both edges of a disclosure expanded or collapsed its children while taps
on the adjacent folder opened the folder.

The new 669 × 951 pt Duo references and refreshed compact references show
a full-width setup action and Done with no connected source. Contacts and
Tasks omit the disabled sync action. On the Duo simulator a local Contacts
source with no records showed a selection prompt and Done with the sidebar
hidden, and the empty-list text wrapped when the sidebar was open.
With an empty local calendar, hiding the sidebar kept No Events, Sync and
Done visible. Folding the Duo returned to the agenda with the same actions.

### Composer Send icon (2026-12-13)

On iPhone 18 Pro, iOS 27.2 and Xcode 27.2 with en / en_US, inspected
the two ComposeView snapshots, the signature picker, narrow compose and
both phone compose sizes. The paper plane replaces the up arrow. The Work
signature, addressing fields, quoted message, Later and attachment controls
remain in place where applicable. All six refreshed references passed
without recording. The iOS 27.0 runtime was unavailable.

Six other phone renders matched the earlier 1d8f42b1 iOS 27.2 captures
byte for byte (Favorites editor, detached reader, two conversation and two
Settings sizes). Their references were unchanged by this composer pass.

### Settings search and signatures (2026-12-13)

The subsequent Settings change updates both phone category sizes, three
root form references and the two compact signature widths. The bottom
search field now has its own surface and the signature pane drops repeated
instructions. Reviewed on iOS 27.2 with Xcode 27.2, en / en_US. Both phone
categories also passed in the integrated mail run. The reference iOS 27.0
runtime was unavailable.

### Duo Mailboxes and reader (2026-12-13)

Reviewed twelve phone references on iPhone 18 Pro, iOS 27.2, Xcode 27.2,
en / en_US. The eight sidebar cases show tighter section spacing, theme
colours, selection, account markers and the separate utility dock. The
single-account fixture selects the actual mock inbox and includes all three
utility actions. Checked the native toolbar and dock in the Duo simulator.

The Favorites editor uses the same folder colours. Its en_US title, drag
handles, Drafts symbol, footer wrapping and opt-in account inboxes already
differed from the old image before this change. The fixture enables All
Inboxes and Personal Drafts. Both conversation sizes now show “1 message”,
the current disclosure control and inset, and no leading rule. The detached
reader keeps the action bar and shows the current margins and initials.
Before recolouring Favorites, all four renders matched the earlier
1d8f42b1 captures byte for byte on this runtime. The full phone suite
passed without recording. The iOS 27.0 reference runtime was unavailable.

### Adaptive Mail, Settings and organizer screens (2026-12-14)

Reviewed 46 updated images against the same fixtures on `df24f8c5` and
six new images using Xcode 27.2 (27B52), iPhone 18 Pro, iOS 27.2, en / en_US.
The new cases cover the email-only account picker in two appearances,
contact rows in light, dark and AX3, and both attachment controls at
320 pt with the opt-in on and off. Recompared without recording.

- Mailboxes shows account initials, highlighted folder symbols and unread
  counts. Inbox, thread, detached reader and sender fixtures use contrasting
  initials. Expanded messages reclaim the space below the avatar.
- Compose keeps the clock and send actions together, with a stacked sender
  and signature at accessibility sizes. Settings uses category colours.
- Calendar, Contacts and Tasks use inline titles for disconnected panes and
  an accent setup action. Long task rows align the check control at the top.

Light-only hosts explicitly request light UIKit chrome so a prior dark-mode
walkthrough cannot recolour them. Both system appearances were exercised.
The iOS 27.0 CI runtime was unavailable. Kept 24 Mail and 12 Settings
references unchanged where the 27.2 output also differed on the base and
matched it byte for byte. See the [simulator results](results/2026-12-14-ios-adaptive-polish.md).

### Inbox space, workspace navigation and source setup (2026-12-14)

Reviewed 12 updated and eight new images on iPhone 18 Pro with Xcode
27.2 (27B52), iOS 27.2 and en / en_US. Recompared without recording.

- Reader cards and conversations use tighter spacing. Expanded child
  selection uses a check column shared with the parent. The two new nested
  selection references cover light and dark mode.
- Three switcher and three setup references cover light, dark and AX3.
  The DAV error reference includes the on-device and sync disclosure and
  the full Connect and sync action.
- Kept the unrelated Quick Reply bar (two appearances) and undo toast
  references unchanged. These three iOS 27.2 renders match the earlier
  control images byte for byte. The pinned iOS 27.0 runtime was unavailable.

### Section switcher, empty panes and account setup (2026-12-14)

Reviewed and compared 22 references without recording on the iPhone 18 Pro
simulator with Xcode 27.2 (27B52), iOS 27.2 and en / en_US.

- Three switcher images include the labelled and toolbar layouts. Light,
  dark and AX3 cover the selected section and the icon-only fallback.
- Three no-source images and six compact and wide organizer covers show
  the new icon treatment, the connection action and Done where applicable.
  Two idle reader images retain the reading hint. On a running iPad with a
  connected demo mailbox, New Message opened the existing composer.
- Three onboarding images show read-only sync consent above the service
  rows and provider guidance below them. The DAV submission error also
  runs in the Settings comparison lane.
- Five stale references matched earlier control renders byte for byte.
  The accessibility row uses the semantic unread dot and current subject
  weight. The two date headings keep their different disclosure behavior.
  Quick Reply uses the paper plane from 42e805ee in both appearances.
  Native glass on Quick Reply and Undo is not captured by the offscreen
  renderer on 27.2. The tests still compare the full controls and text
  without a tolerance change. The iOS 27.0 runtime was unavailable.

The Duo simulator check used both orientations and both screens. With an
open search, the query survived folding and reopening. The portrait setup
action stayed above the fold and the landscape switcher remained in the
first pane when switching between sections.

### Stable workspace switcher and service setup (2026-12-14)

Compared on an iPhone 17 Pro simulator with Xcode 27.2, iOS 27.2 and
English (US). Four fixed iPhone 13 Pro viewports show the same bottom
edge for Mailboxes, Calendar, Contacts and Tasks. The selected label
keeps the same font weight, and the Mailboxes title bar carries Compose
and sync status. The provider picker explains the optional setup step.
The existing source setup references still match in light, dark and AX3.
The day grid prints times in the fixture’s UTC calendar so the labels
agree with the hour ruler.

### Inbox and organizer alignment (2026-12-15)

Recorded on iPhone 17 Pro with Xcode 27.2, iOS 27.2 and English (US).
Three switcher references compare Mail and Calendar at identical widths
in light, dark and AX3. Three organizer position references include the
full-width background behind the shared dock. The Mailboxes reference
stayed unchanged. Three setup references and six compact and wide covers
align the connection buttons while allowing accessibility labels to wrap.
The root suite now includes the compact Mailboxes reference in CI. The
old empty folder state predated the initial account check. The fixture
mounts the window switcher and uses the phone’s safe area instead of a
fixed height. In the 960 × 600 empty reader the obsolete bottom toolbar
is gone and the prompt centers in the available height. The running app
check covers Search and Compose with a populated inbox.

### Sheet accents and navigation bars (2026-12-15)

Xcode 27.2, iOS 27.2, iPhone 17 Pro, en_US. Compared the three suites
against 15e80c33 on the same simulator. The nine NativeUtilitySheets
references reflect the new action tint, including Move To. Seven Compose
and three Snooze differences were also present on the control build.
The Compose fixture now applies the action accent and pins UTC and
appearance. Snooze sets the detached controller's style to match the
theme so its navigation title stays legible in dark mode. Reviewed the
eight Compose and three Snooze images and reran the required Mail lane.

### One bar in the iPhone reader (2026-12-27)

Xcode 27.2, iOS 27.2, iPhone 17 Pro, en_US. Compared the 24 BrevMail
selections in `.github/snapshots/ios.txt` with the references from
`fbf22f3d1`. 17 of them changed, all for the two reasons below, and the
rest matched. A second comparison without recording passed.

- The subject comes before the sender in a single message, as it already
  did in a conversation: `MessageDetailViewSnapshotTests` header-present
  and header-accessibility, `PhoneMailboxSnapshotTests` detached-reader.
  Six grey loading lines replace eight.
- Subject, sender and message text share one left edge:
  `BrevMailSnapshotTests` thread conversation, collapsed and expanded
  cards, the three `CompactReaderSnapshotTests` cards, the six
  `MegaThreadConversationSnapshotTests` phone states and the two
  `PhoneMailboxSnapshotTests` conversation references.

The reader bar, the folded reply field and the menu depend on the running
app. `testReplyOpensAboveTheReaderBarAndFoldsAway` covers them.

### New Message beside the dock, selection and search (2026-12-27)

Xcode 27.2, iOS 27.2, iPhone 17 Pro, en_US. Compared the BrevMail
selections in `.github/snapshots/ios.txt` with the references from
`abaed612b`. 12 of them changed, for the three reasons below, and the rest
matched. A second comparison without recording passed.

- New Message moved from the toolbars to the dock:
  `BrevMailRootViewSnapshotTests` root-compact and
  `PIMNativeChromeSnapshotTests` dock-envelope. The dock is narrower there.
  In root-compact the button is dimmed, because the account is still being
  set up.
- Compose shows where to write while the message is empty, and its toolbar
  icons are larger and use the primary text color:
  `ComposeViewSnapshotTests` empty, reply and long-recipient,
  `ComposeNativeSheetsSnapshotTests` cc-bcc, `BrevMailSnapshotTests`
  signature-picker, `PhoneMailboxSnapshotTests` narrow-compose, standard and
  accessibility. In the accessibility reference the title has its own line.
- The mailbox heading has more room at the largest text sizes:
  `PhoneMailboxSnapshotTests` nb-ax3 and nb-ax5. The fixture now has the
  buttons that the app shows: Back, Search and the filter menu.

New references cover the dock with its button in light, dark and large text,
the wide iPad dock and side rail, the selection bar at 280 and 390 pt, Select All
and Cancel over search results at 320 and 390 pt, and the search count and scope
in light and dark.

The place of the button across Mail, the selection bar, the More list and
selecting in search results depend on the running app.
`testListActionsStayWithinReach` covers them on iPhone. The iPad sidebar that
closes and the place of Undo were checked in a rendered build on iPad Pro
11-inch.

### One look for every surface (2026-12-28)

Xcode 27.2, iOS 27.2, iPhone 17 Pro, en_US. Compared the BrevMail and
BrevSettings selections in `.github/snapshots/ios.txt` with the references
from `4163cf72e`. 104 of them changed, for the reasons below, and 78
matched. A second comparison without recording passed.

- Settings has ten pages, and every page and form uses the shared rows and
  groups: `SettingsFormSnapshotTests`, `CompactSettingsRowSnapshotTests`,
  `BrevSettingsSnapshotTests` submission-error, and settingsCategories,
  organizerPicker and accountPicker in `PhoneMailboxSnapshotTests`.
- The accent marks what a page is there for. Cancel, Edit, "…" and the other
  buttons in the bars have the color of the text: `ComposeViewSnapshotTests`,
  `ComposeNativeSheetsSnapshotTests`, `NativeUtilitySheetsSnapshotTests`,
  `SnoozePickerSnapshotTests`, the directories and sections in
  `PIMNativeChromeSnapshotTests`, and favorites, folder appearance and the
  bar above selected search results.
- Forms name a field above it and show an example in it, with the theme's
  placeholder color: `ComposeNativeSheetsSnapshotTests`,
  `NativeUtilitySheetsSnapshotTests` and `BrevSettingsSnapshotTests`.
- Times stand in the order they come, and Schedule Send, Snooze and Follow Up
  share one page: `ComposeNativeSheetsSnapshotTests` scheduleSendSheet and
  `SnoozePickerSnapshotTests`.
- Calendar, Contacts and Tasks say what is missing and offer one button:
  `PIMRootViewSnapshotTests` and noSources in `PIMNativeChromeSnapshotTests`.
  Task rows and the page of a task show their facts as pairs.
- Lists, search and notices use one status line, and the assistant starts
  with examples: `PhoneMailboxSnapshotTests`, `PhoneMessageListSnapshotTests`,
  `MessageDetailViewSnapshotTests` body-load-error and
  `RelatedConversationFootnoteSnapshotTests` partial.

68 references are new. They cover the pages below the ten in Settings, AI, the
forms for a rule, a template and a Smart View, Follow Up, an AI suggestion, the
Outbox, profiles, the services of an account, and what the reader shows above a
message, in light and dark and at the largest text size where it matters.
`compactItems` replaces `compactRows`, and `notices` replaces the four pictures
of the import banner.

The colors in the bars, the section buttons that stay behind the keyboard on
iPad, the narrow section names with the iPad on its side and the large text
sizes were also checked in the running app, on iPhone 17 Pro and iPad Pro
11-inch simulators.
