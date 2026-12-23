# Visual review of macOS Settings and the iPhone audit (#281)

This document gives one cause for each macOS Settings image that differs from
its reference, and one verdict for each contrast, clipped-text and text-size
finding from the iPhone walkthrough. It also checks the four Settings references
that [PR #518](https://github.com/henrikogaard/brev/pull/518) adds or changes.

- **Date:** 2026-12-23
- **Runs:** [51123078495](https://github.com/henrikogaard/brev/actions/runs/51123078495)
  on [`5154e887a`](https://github.com/henrikogaard/brev/commit/5154e887acb94aafacffc1e4aeb87172a461dab1)
  (macOS images and iPhone audit) and
  [51196371291](https://github.com/henrikogaard/brev/actions/runs/51196371291)
  on `908cce6da`, the head of PR #518 (macOS images). The iPhone walkthrough had
  not run on `908cce6da` when this was written.
- **Runner:** macOS 26.7.3, English region, blue accent color, Reduce
  Transparency on, scroll bars that always take up space.
- **Mac used for comparison:** macOS 27.3, Norwegian region, Graphite accent
  color. The differences match references recorded with this setup.
- **Method:** a script measured the pixel differences, and every pair was looked
  at side by side. The causes were then checked against the code and the Git history.
- **Fixes:** the two iPhone defects and the waiting in the three Settings tests
  were fixed later the same day, in the same pull request as this document. The
  counts and verdicts below describe the runs above, before those fixes.

## Result

| Part | Checked | Result |
|---|---|---|
| macOS Settings images | 69 | 59 runner or system differences, 4 intended changes with an old reference, 6 test defects (the wait is fixed, 2 references are still open). No defect in the app. |
| iPhone audit findings | 109 | 25 come from 2 real defects (both fixed), 34 are by design, 50 are false reports. |
| Settings references in PR #518 | 4 | All 4 show what the code should show. |

## 1. macOS Settings images

67 of the 69 runner images are byte-identical in the two runs, so the
differences are stable. The other two are the `navigation-groups` images, which
PR #518 changed on purpose. Part 3 covers them.

| Cause | Images | Count | Verdict |
|---|---|---|---|
| The runner cannot capture the glass sidebar. It is drawn as an empty white panel, and the content starts about 8 points further right. In some images a line then wraps earlier. In the two `desktop` images the scroll bar also narrows the content. | `account-mailboxes`, `folder-workspace`, `navigation-groups`, `preferenceSync`, `privacy`, `rules`, `signature` (light and dark), `settings-navigation`, `desktop-large-spacious`, `desktop-small-compact` | 17 | Runner difference |
| The scroll bar takes about 15 points, so the content is narrower. The theme picker gets three columns instead of four. | `appearance` (light and dark), `agent-access-light`, `theme-picker-basalt-shore`, `theme-picker-carbon-night` | 5 | Runner difference |
| System settings on the runner. The selected segment is blue instead of gray. With Reduce Transparency on, Brev shows its note about solid backgrounds, as it should. | Window transparency `off`, `sidebars` and `fullWindows`, `mailbox-view-shortcuts-light` | 4 | Runner difference |
| macOS 26 and 27 draw text edges, switches, segments, pop-up buttons and a few symbols slightly differently. Sizes such as "1,2 MB" become "1.2 MB" because of the region. Layout and content are the same. | `ai-on-device`, `ai-proactive-toggle`, `background-indexing-off`, `background-indexing-paused`, `background-indexing-running`, `backup-preview`, `backup-preview-with-mail`, `local-model-missing-helper`, `local-models`, `export`, `mailstorage-local`, `privacy-onboarding-first-run`, `privacy-tracking-pixel`, `security-section`, `signin-code-verification-guidance` (light and dark), `agent-access-dark`, `privacy-onboarding-review-unavailable-ai-dark`, `provider-setup` | 33 | System difference |
| Undo Send is on at 5 seconds for new installs ([`243a2ec41`](https://github.com/henrikogaard/brev/commit/243a2ec41f5654d0dabc83b295d66b40a024119c), [#471](https://github.com/henrikogaard/brev/pull/471)). The reference still shows Off. The empty sidebar is also visible here. | `compose` (light and dark) | 2 | Intended change |
| The border of a secondary button is now drawn inside its edge and looks clearer ([`910fb9d5a`](https://github.com/henrikogaard/brev/commit/910fb9d5a092288f12edad6b154af2012f4793d5), [#402](https://github.com/henrikogaard/brev/pull/402)). | `privacy-onboarding-review-unavailable-ai-light` | 1 | Intended change |
| Initials on a light avatar are now dark, for better contrast ([`8a27973b2`](https://github.com/henrikogaard/brev/commit/8a27973b20615cffdda8e49439eca96908ea2c4a), [#466](https://github.com/henrikogaard/brev/pull/466)). | `mailbox-view-shortcuts-dark` | 1 | Intended change |
| The picture is taken before the view has loaded its data. The runner shows the empty start state. | `agent-memory-settings`, `local-cli-agents-settings`, `mailstorage-attachment-index` (light and dark) | 6 | Test defect |

### Follow-up

1. **Fixed: the tests wait for the data.** The three views load in `.task`, but
   the tests were synchronous and only ran the run loop for 0.1 or 0.3 seconds.
   Data that `.task` waits for cannot arrive that way, so a longer delay would not
   have helped. The tests now wait until the loaded text is in the view, for at
   most 10 seconds, and fail if it never appears (`LoadedSettingsImage.swift` in
   `packages/BrevSettings/Tests/BrevSettingsTests`). On a Mac with macOS 27.3 they
   show the same loaded content as the `agent-memory-settings` and
   `local-cli-agents-settings` references, so those four references stay. On the
   macOS 26 runner ([run 51225936175](https://github.com/henrikogaard/brev/actions/runs/51225936175))
   the loaded content is there too, and the images now differ only in how text and
   edges are drawn. One exception was the bridge switch in
   `local-cli-agents-settings`, which was still off because the picture was taken
   while the switch was moving. The tests now also wait until the picture stands
   still, and the switch is on in the next run
   ([run 51237253622](https://github.com/henrikogaard/brev/actions/runs/51237253622)).
2. **Open: record the two `mailstorage-attachment-index` references again.** They
   show "Calculating..." where the loaded view has sizes, so they no longer match.
   They also end above the attachment index row. The breakdown is longer when it
   has loaded, so the image must be clearly taller than 900 points. Change the
   height in `attachmentIndexRow` when you record them.
3. **Open: four references are old.** Record only the two `compose` images,
   `privacy-onboarding-review-unavailable-ai-light` and
   `mailbox-view-shortcuts-dark` again. The other references are correct for the
   Mac they were recorded on.
4. **Open: the `mailstorage-local` images also show "Calculating...".** Both the
   reference and the runner have the picture from before the size is loaded, so
   the comparison did not show it. The test needs the same wait and two new
   references.

The runner cannot check the Settings sidebar, because it never draws it. The
[native macOS check from 2026-12-20](macos-native-acceptance-2026-12-20.md) covers
Settings in a real window.

## 2. iPhone accessibility audit

The walkthrough opened the app with sample mail in English and Norwegian, at the
standard text size and at accessibility size 3 (AX3). The audit reported 19
contrast, 30 clipped-text and 60 text-size findings. "Both" means English and
Norwegian. Contrast was measured in the screenshots.

### Contrast

| Element | Where | Count | Verdict | Reason |
|---|---|---|---|---|
| Send button before a recipient is added | Compose, both, standard and AX3 | 4 | False report | The icon has 5.36:1. The button is also disabled. |
| "W" account badge | Mailboxes, both | 2 | False report | The badge has 4.50:1, which meets the limit. The section bar cuts through it, so the audit measures only a part. |
| "BH", "Bergen Hiking Club" and "This week's guided walks" | Inbox, both | 6 | False report | The row is scrolled below the visible list, behind the section bar. The same text styles in visible rows have at least 5.71:1. |
| "Harbour View Residents" | Inbox, both, AX3 | 2 | False report | The row is behind the section bar. |
| "AI Writer" | Settings, English, AX3 | 1 | False report | The row is behind the search field. |
| Time and preview of the third message | Reader, both, AX3 | 4 | False report | The text is under the reply field and the toolbar. It can be scrolled clear of them. |

### Clipped text

| Element | Where | Count | Verdict | Reason |
|---|---|---|---|---|
| Inbox text, no element named | Inbox, English (7 standard, 1 AX3) and Norwegian (4 standard, 1 AX3) | 13 | By design | The subject and the preview are the only text in the list that is cut. At the standard size each gets one line. At AX3 the subject is shown in full and the preview gets two lines. Opening the message shows everything. |
| Previews of closed messages | Reader, both, standard and AX3 | 10 | By design | A closed message shows one line, or two at accessibility sizes (`ThreadMessageCard.swift`). A tap opens the full message. |
| Search field | Settings, both, standard and AX3 | 4 | False report | The field has a minimum height, not a fixed one. It grows from 44 to 56 points, and the whole prompt is visible at AX3. |
| "Favorites" heading | Mailboxes, both, AX3 | 2 | False report | The whole word is visible. |
| Recipient line | Sent message | 1 | False report | The line wraps. The same line in the reader uses three lines at AX3. |

### Text size

| Element | Where | Count | Verdict | Reason |
|---|---|---|---|---|
| "Mail", "Calendar", "Contacts" and "Tasks" | Section bar in Mailboxes, Inbox and Sent, English (12) and Norwegian (8) | 20 | **Real defect**, fixed | See defect 1 below. |
| Send button | Compose, both, standard and AX3, and the filled message | 5 | **Real defect**, fixed | See defect 2 below. |
| Title and status in the navigation bar | Mailboxes (8), Inbox (2) and Sent (1) | 11 | By design | iOS limits text in navigation bars. "Mailboxes" grows from 20 to 25 points in height and its status from 14 to 19. "Inbox" grows from 24 to 26. The Norwegian "Innboks" shrinks from 24 to 21, because it must fit between the buttons. |
| Sender, subject, preview and recipient line | Reader, both | 18 | False report | All of them grow with the text size. The sender grows from 20 to 44 points in height, and the preview from 18 to 43 for each line. |
| "Favorites" heading | Mailboxes, both, standard and AX3 | 4 | False report | It grows from 18 to 43 points in height. |
| "Organization" heading | Settings, both | 2 | False report | It grows from 38 to 63 points in height, including its spacing. |

The audit had two more findings of other types. It called the recipient address
in Compose unreadable, but an address is the right label there. It also reported
text in the sent message that may be inaccessible, without naming an element, so
that one cannot be judged.

### Defects

1. **Fixed: the section bar lost its labels at large text sizes.** At AX3 the bar
   shows four small icons without names, and nothing enlarged them. The standard
   iOS tab bar shows an enlarged label when you hold a finger on it. Brev draws its
   own bar and did not have this. Each button now has the same enlarged label, with
   its name and icon (`BrevSectionSwitcher` in
   `packages/BrevMail/Sources/BrevMail/BrevWorkspace.swift`).
2. **Fixed: the buttons at the top of Compose stayed small.** Cancel, Send Later
   and Send are icons with a fixed size, so they are the same at AX3 as at the
   standard size, and they had no enlarged label. The audit names only Send. All
   three now have one (`ComposeView.swift` and `ComposeLaterButtonView.swift` in
   the same folder).

The icons keep their size, so the audit can still report them. The enlarged labels
have not been checked on an iPhone yet. Hold each button at AX3 to check them. In
Compose this matters most, because the header limits its own text size.

VoiceOver is not affected. Both sets of buttons have names for it.

## 3. Settings references in PR #518

Commit [`61532df77`](https://github.com/henrikogaard/brev/commit/61532df77b2860d08504c34d1044457be4cc5117)
changes two references and adds two.

| Reference | What the code should show | In the reference | On the runner |
|---|---|---|---|
| `navigation-groups-light`, `navigation-groups-dark` | Version, License, Author and Repository, the new Report a Problem and Third-Party Licenses buttons, and the note about free software. All sections are on in this test, so Developer is in the sidebar. | Matches | Same content. The sidebar is empty and the content starts further right, as in part 1. |
| `third-party-licenses-light`, `third-party-licenses-dark` | The title "Brev uses Sparkle to install updates.", the start of the Sparkle license in a scrolling area, and Done. | Matches | Same content and line breaks. The gap after the first line is one to two points smaller, which moves the text below it. |

No other Settings image changed between the two runs.
