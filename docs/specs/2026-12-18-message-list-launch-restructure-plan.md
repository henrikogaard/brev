# Message list and main-window launch restructure

Size: Medium. The work spans shared mail UI (`BrevMail`) on macOS, with smaller effects on iOS.
Status: Approved 2026-12-18 (Henrik: "approve D-1 to D-4, start phase 0"). Phases 0–3 are done (see §6). Phase 4 does not apply, because D-2 failed on measurement. Phase 5: S1 on the Dovecot fixture ran on 2026-12-19 (§6). Closed 2026-12-19: Henrik accepted the S1 result (about 1.4 s) and skipped frame time. All open questions are resolved, and #269 is closed.
Owner: Henrik · Drafted: 2026-12-18 · Approved: 2026-12-18, Henrik
Tracking: [#269](https://github.com/henrikogaard/brev/issues/269).
Parent plan: [Mail visuals and performance](2026-10-28-mail-visuals-and-performance-plan.md). This plan follows its D-3, "Measure before choosing a UI refactor". The trace now exists.
Baseline: `origin/main` at `c0af4f0a`, after #489.

## 1. Problem and evidence

On the 10k fixture, Brev misses the `cached_inbox_usable_ms` target of 800 ms, and is at or near the 1,500 ms hard limit (see [performance budgets](../qa/performance-budgets.md)). The storage work has already removed the data side. The local first-page query takes about 4 ms. The remaining time is spent building SwiftUI views and laying out the list.

| Evidence | Value | Source |
|---|---|---|
| Launch to first row (Dovecot fixture, Release `-O`, 20 launches) | p95 1,534 ms. The row appears about 755 ms after the first list reload log line. | `docs/qa/results/performance-live-2026-12-17.json` |
| Launch to first `ui.list finished` (mock, 10k, optimized Debug, 20 launches) | median 735 ms, p95 747 ms | #269 comment, 2026-12-18 |
| Launch to `ui.startup.ready surface=workspace` (same runs) | median 1,456 ms, p95 1,475 ms. About 1,338 ms median after #489. | same, and #489 A/B |
| Main thread at launch | Busy from about 0.1 s until ready. | Time Profiler, macmini-devbox |
| Swift type-metadata lookup | About 0.3 s, from about 0.1 to 0.45 s. It is spread over `BrevMailRootView.mailRootContent` and the layers below it (56 samples), `MessageListView.body` (54), `workflowObservedContent` (43), `mailboxContent` (28) and smaller callers. There is no single hotspot. | Time Profiler on `c0af4f0a` |
| List materialization | From about 0.7 to 1.5 s. Rows on or near screen are created, and `NSTableView` measures their automatic row heights and lays them out again over several frames. | Time Profiler and SwiftUI trace |
| Ruled out | Capping the list at 300 rows changed nothing, so the cost is in the visible rows, not in a walk over all rows. #489 removed the per-row selection-reader walk, worth about 64 ms. | #269 comment |
| Scroll | `list_scroll_frame_p95_ms` is unmeasured because the mini has no display. As a proxy, main-thread busy runs during wheel scrolling were median 4 ms, p95 17–20 ms and max 69 ms. | #269 comment |

The arithmetic matters. Even if list rendering cost nothing, the first row could not appear before the list data arrives at about 735 ms. So the 800 ms target needs both of these:

1. **Before the list (0.1–0.735 s).** Cut the type-metadata time, which is most of the 0.35 s up to about 0.45 s.
2. **After the list (0.735–1.4 s).** Reduce row creation and row-height layout from about 650–720 ms to under about 250 ms.

Neither change alone reaches 800 ms. Either one would give the hard limit a safe margin.

### Why the metadata cost exists

On macOS, `MailRootRenderStage` is a plain generic wrapper (`MailRootRenderStage<Content>`). Only iOS erases it with `AnyView`, and that was done to fix stack depth. Computed `some View` properties and `@ViewBuilder` helpers put their entire result type into the parent's type.

Before the first body runs, the Swift runtime has to build type metadata for each of these deeply nested generic types. That includes branches not taken at launch:

- sheet and alert contents
- the organizers
- Triage
- the AI Sidebar
- inline-reply and compose hosts

A `_ConditionalContent<A, B>` or `SheetPresentationModifier<…, Content>` cannot exist without the metadata for `A`, `B` and `Content`.

## 2. Requirements

| ID | Requirement | Priority | Acceptance criterion |
|---|---|---|---|
| FR-1 | Remove launch-time construction of type metadata for UI that is not visible at launch. | Must | Matched Time Profiler traces show the metadata-lookup samples in the launch window down by at least half. The workspace becomes ready sooner in an interleaved A/B (paired median, sign test p < 0.05). |
| FR-2 | Make first-row layout cost scale with the rows on screen, with no repeated height measurement. | Must | Matched traces show the time from list data to first row down by at least half. On macOS, rows are measured at most once before first display. |
| FR-3 | Keep every current message-list behavior. | Must | The feature list in §4 passes its existing tests plus the new characterization tests. Keyboard, VoiceOver, drag, menus, swipe, hover actions, thread expansion, date sections, load-more and live resize are checked on macmini-devbox. |
| NFR-1 | Meet the usable-inbox budget. | Must for the hard limit, Should for the target | Measured by S1 in [performance-live-run.md](../qa/performance-live-run.md) on the 10k fixture: p95 ≤ 1,200 ms after phase 2, which leaves margin under the 1,500 ms limit. Target: p95 ≤ 800 ms. |
| NFR-2 | Do not regress scrolling or memory. | Must | Scroll busy-run p95 and maximum are no worse than baseline. Idle RSS is no worse. The after-scroll RSS figure is reported. Frame p95 is measured once a host with a display is available. |
| CON-1 | No new package, dependency or network behavior. Views still see no Realm or provider types. | Must | AGENTS.md hard rules 3–5 hold. |
| CON-2 | Test builds use the isolated test identity on macmini-devbox. | Must | AGENTS.md rule 6 and remote-testing rules. |

## 3. Scope

- **In:**
  - the macOS main window launch path: `BrevMailRootView` and its render stages
  - the macOS message list: `MessageListView` and `UnifiedInboxListView`
  - committing the launch-measurement harness
- **Shared:** the view-type boundary changes in phase 1 also apply on iOS, since the views are shared. The iOS list stays SwiftUI `List`.
- **Out:**
  - a general rewrite of the 11,640-line root view or 6,953-line list file
  - visual redesign
  - iOS list replacement
  - row-content changes, except as decided in D-3

## 4. Options

### A. Type firewalls in the root view and list (recommended, phase 1)

Move launch-hidden surfaces behind nominal, non-generic `View` structs. Where a struct is impractical, use a stable `AnyView` at a rarely changing boundary.

A nominal struct's own metadata is trivial. Its `Body` metadata is built only when SwiftUI first evaluates it. Candidates, to be ranked by the trace:

- the sheet, alert and confirmation-dialog contents
- the organizer and Triage branches
- the AI Sidebar and inspector
- the docked-compose and inline-reply hosts
- the undo toast and status rail overlays
- the list's empty, error and skeleton branches
- `peopleUpdatesListRows`

Make the macOS `MailRootRenderStage` erase only where the trace shows a gain.

- **Cost:** mechanical extraction, with no behavior change. Each extraction is a small diff that can be checked on its own.
- **Risk:** `AnyView` at a frequently updated boundary would hurt diffing. Prefer nominal structs and leave hot paths alone.
- **Expected effect:** it can only remove the share of the 0.3 s that belongs to hidden surfaces. Visible-content metadata stays. Estimate: 100–250 ms, unproven.

### B. Message-list options (phases 2–3)

| Option | What it removes | Main costs and risks |
|---|---|---|
| **B1. Deterministic row heights inside `List`** | Repeated auto-height passes, if `NSTableView` stops re-measuring once each hosted row reports a fixed size | There is no public switch for `usesAutomaticRowHeights`. The gain depends on SwiftUI internals and may be small. Rows vary in height: sign-in code chip, attachment match, source context, triage snippet, empty preview, accessibility layout. This is the cheapest test. |
| **B2. `ScrollView` + `LazyVStack`** | `NSTableView` row-height and update machinery | No cell reuse: memory grows with scrolling, and after-scroll RSS is already 1.2 GB at 10k. No `swipeActions` and no table semantics for accessibility. Scroll-to-row and keyboard paging would have to be rebuilt. Not recommended. |
| **B3. `NSTableView` through `NSViewRepresentable`, rows hosted in reused `NSHostingView` cells** | Automatic row heights: `heightOfRow` comes from a pure height function. Also SwiftUI `List` diffing over all rows. It adds cell reuse. | About 1,000–1,500 lines of AppKit glue in `BrevMail`, macOS only. It is a second list implementation beside iOS `List`. Drag, context menu, swipe, accessibility and first-responder handling have to be rebuilt on table delegates. #469's live-resize crash area must be checked again. |

How each current feature carries over (macOS):

| Feature | Today | B1 | B3 |
|---|---|---|---|
| Selection highlight | Custom (`ListRowSelectionReader`, #414) | Unchanged | Same row view with a per-cell flag; table selection drawing off |
| Arrow keys, Shift-extend, single-key shortcuts, ⌘A | `onKeyPress` on the wrapping container | Unchanged | Same container. The table must not become first responder, or must forward `keyDown`. Risk. |
| Scroll to selection or range cursor | `ScrollViewReader.scrollTo` | Unchanged | `scrollRowToVisible` |
| Context menu | `.contextMenu` on the row | Unchanged | `.contextMenu` inside the hosted cell (works in `NSHostingView`), or `NSMenu` from `menu(for:)`. Spike decides. |
| Drag to folder | `.draggable` | Unchanged | Table `pasteboardWriterForRow` with the same payload. Risk: conflict with hosted-cell gestures. |
| Trackpad swipe actions | `.swipeActions` | Unchanged | `rowActionsForRow:edge:` (native) |
| Hover quick actions (#476), double-click open | Row view and `simultaneousGesture` | Unchanged | Row view, `doubleAction` |
| Date sections with collapse | Header rows in `List` | Unchanged | Plain rows with their own height |
| Inline thread expansion | Extra rows (`InlineThreadListRows`) | Unchanged | Row insert and remove with animation |
| Load more, footer status | `onAppear` on rows and footer row | Unchanged | Visible-rows observer, footer row |
| VoiceOver | `List` table semantics | Unchanged | `NSTableView` semantics. Hosted-cell labels must be checked. |
| Themed backgrounds and separators | Custom | Unchanged | Custom, table backgrounds off |

## 5. Decisions

### D-1: Do phase 1 (type firewalls) first, on its own (Accepted, 2026-12-18)

It is behavior-neutral, applies to both platforms and is measurable alone.

### D-2: Prove B3 with a throwaway spike before committing to it (Accepted, 2026-12-18)

The spike is a debug-only list behind a developer flag in isolated-mock builds. It covers rows, sections and selection only.

- **Continue to full B3 only if** the spike cuts list-data-to-ready by at least 40 % against B1 in a matched A/B.
- **If not,** keep `List` with B1 and accept a usable-inbox result between 800 and 1,200 ms as the outcome for this layer.

B3 adds a second list implementation on macOS. That is a lasting maintenance cost, so it needs measured proof, not an estimate.

### D-3: Row heights come from a pure function of the row model (Accepted, 2026-12-18)

Both B1 and B3 need a row height known before layout. Two ways to get it:

- **(a) Compute it.** Calculate the height from the density, text size, preview line count and the optional lines present: sign-in code, attachment match, source context, triage snippet. Rows keep their current look.
- **(b) Reserve fixed slots.** Rows get fixed slots per density, as in Apple Mail. Rows with fewer lines keep blank space, which is a visual change.

Accessibility text sizes keep automatic heights in both cases. Accepted: (a).

### D-4: Measure on the mock harness, accept on the Dovecot fixture (Accepted, 2026-12-18)

Iterate on the 10k isolated-mock harness, which is cheap and needs no network, using interleaved A/B pairs.

The budget is accepted only by S1 on the Dovecot fixture. That needs the local test CA trusted on macmini-devbox again, which needs Henrik's password in the trust dialog.

Frame-time p95 was never measured: no host with a real display was used, and Henrik skipped it on 2026-12-19 (Q-3).

## 6. Build plan

Every phase is a commit on this plan's PR (#490), following AGENTS.md: one issue, one branch, one PR. Each phase is measured before it is committed, and a change that does not improve its gate is reported and left out.

| Phase | Deliverable | Gate |
|---|---|---|
| 0 (done) | Commit the launch harness to `scripts/perf/`. It includes the timed launches, per-PID `log stream` capture, interleaved A/B with a sign test, Time Profiler summaries and the main-thread busy-run proxy. These currently live only in a session scratchpad. No app change. | The harness reproduces the `c0af4f0a` baseline within 5 %. |
| 1 (done) | Type firewalls (option A), ranked by metadata samples. Each extraction is its own commit. | FR-1, plus no regression in the existing BrevMail tests, lint and format |
| 2 (measured; not built) | Row-height function (D-3), with unit tests over every optional-line combination and density. Then B1 inside `List`. | FR-2 partial. NFR-1 hard-limit margin (p95 ≤ 1,200 ms on mock). |
| 3 (done, as an upper bound) | B3 spike, debug-only, not merged. | D-2 threshold. Report to Henrik. |
| 4 (does not apply) | Only if D-2 passes: B3 in full. Feature-table parity, characterization tests first, AX check, live resize, iOS untouched. | FR-2, FR-3, NFR-1 target, NFR-2 |
| 5 (S1 done; frame time skipped, Q-3) | Acceptance run: S1 on the Dovecot fixture, plus frame time on a display host. | NFR-1, NFR-2. Results go to `docs/qa/results/`. |

### Phase 0 result (2026-12-18)

The harness ran on macmini-devbox against `main` `c0af4f0a`: an optimized isolated-mock build (`-O` in all 60 Swift compile steps), 10k mock messages, macOS 27.0, Apple M6. The 1-minute host load was 1.3–4.4, with `mediaanalysisd` active at the start.

| Check | Result |
|---|---|
| Baseline, 20 launches | list median 724.5 ms, p95 769 ms. Ready median 1,415.5 ms, p95 1,471 ms. Earlier runs gave 735 ms and 1,405.5 ms, so within 2 % and inside the 5 % gate. |
| A/A, two builds of the same commit, with warm-up (10 pairs) | ready: median difference −0.5 ms, p = 1.0. list: −1.5 ms, p = 0.75. |
| A/A, one build and a copy of it (10 pairs) | ready: +25 ms, p = 0.75. list: +14.5 ms, p = 0.75. |
| A/A before the warm-up launch existed | list +21 ms, slower in 9 of 10 pairs (p = 0.02). The warm-up launch was added because of this. |
| Launch profile | 280 ms of type-metadata lookup on the main thread in the first 1.5 s, against 1,191 ms of main-thread samples. About 51 ms around 1.0 s is in `BrevMailRootView.settleReaderPaneWidth`: a phase 1 candidate. |
| Scroll proxy (50 steps down and 50 up, 6 notches each) | 677 busy runs: median 4 ms, p95 21 ms, max 57 ms. 65 runs were over 16.7 ms and 14 over 33.3 ms. RSS after scrolling: 259 MB. |

### Phases 1–3 results (2026-12-18)

Same host and method as phase 0. Each A/B ran in interleaved pairs against an unchanged build, with one warm-up launch per app. The 1-minute host load was 3–10.

| Step | Change | Result |
|---|---|---|
| 1a | `MailRenderStage` erases its content type on macOS too, as it already did on iOS | Ready −80.5 ms, list −94.5 ms (12 of 12 pairs, p = 0.0005). Metadata lookup 280 → 196 ms. |
| 1b | 1a, plus the same stage boundary at four points of `MessageListView` (all outside the `List`) and a skipped no-op reader-width commit at launch | Ready −205.5 ms, list −134.5 ms (12 of 12). Metadata lookup 156 ms. The `settleReaderPaneWidth` re-render fell from 51–74 ms to 1 ms. |
| 2, B1 bound | Every row pinned to one constant height (throwaway) | Ready +25 ms, p = 0.15: no gain. NSTableView's automatic row heights are not the cost. |
| 2, row stage | Row behaviour modifiers behind a stage boundary (throwaway) | Ready +3,949 ms (12 of 12). Erasing rows makes the `List` resolve every row to find its traits. Reverted, and the code now warns against it. |
| 3, B3 bound | No message rows rendered at all (throwaway) | Ready −249.5 ms against 1b (12 of 12). This is the most any list implementation could save. |
| Accepted | 1b, plus the same stage boundaries in `UnifiedInboxListView` | 20 pairs against `main`: ready median 1,375 → 1,182.5 ms, p95 1,437 → 1,203 ms. List median 737.5 → 598 ms, p95 753 → 620 ms. Faster in 20 of 20 pairs (p ≈ 2e-6). RSS 253 → 252 MB. Scroll proxy: busy-run median 4 ms, p95 21 ms, max 61 ms (`main` 4, 21, 60). |

**What the measurements changed.**
- §1 read the time between list data and readiness as list materialization. That was too broad. `ui.startup.ready` is logged when the workspace load finishes, and its steps queue behind all main-thread UI work, so it marks the end of the launch's main-thread work. The rows account for at most 250 ms of it.
- The rest is AppKit opening the window (ordering it front, first responder, constraints and the first layout), plus SwiftUI updates.
- One SwiftUI trace counted 185 action callbacks (77 ms) caused by changes to the optional `MailSourceID` properties of `MailNavigationState`, and 3,711 `ForEachChild` updates over the header list (65 ms).

**Decisions applied.**
- **D-2.** B3 would still host SwiftUI rows, so it cannot beat the 250 ms upper bound for removing every row. The threshold was 40 % of about 592 ms of list-data-to-ready time, about 237 ms, so B3 is ruled out. The list stays a SwiftUI `List`, and a usable-inbox result between 800 and 1,200 ms is this plan's outcome.
  - The upper bound replaced the B3 spike because it is the stricter test: if no list at all cannot pass, no list implementation can.
- **D-3.** A constant row height gave nothing, so the row-height function was not built. It would have added visual risk with no measured gain.
- **NFR-1.** On the mock, p95 is 1,203 ms against the 1,200 ms margin target, 3 ms over under load. The 1,500 ms hard limit has about 300 ms of margin. The 800 ms target is not reached. The accepting measurement, S1 on the Dovecot fixture, gave p95 1,429 ms on 2026-12-19 (see Phase 5 below).

### Q-4 follow-up results (2026-12-18 and 19)

Henrik asked for the further pass after #490 merged. Same host and mock fixture.

| Lead | Change | Result |
|---|---|---|
| Launch: row modifiers | The parent row's gesture, context menu and appear/disappear modifiers moved inside the selection reader (throwaway) | Ready −1.5 ms (p = 0.77), list +16.5 ms (10 of 12 slower). Reverted. |
| Launch: reader prewarm | The reader's web view prewarm deferred until after the list (throwaway) | List −27 ms (16 of 16), but ready +26.5 ms and the opened message's body 48 ms later. WebKit starts its process asynchronously, so the early prewarm overlaps list building. Reverted. |
| Launch: extra row passes | None | The 7,756 `ForEachChild` updates in the first SwiftUI trace came from the bundle's first launch. Warm launches build the rows once (about 3,700). |
| Selection: focus outline | The list's focus outline read `selectedMessageID` in the list body since `c993b6b3`, which undid #414 (fixed in #491) | 20 arrow-key steps: `ForEachChild` 13,287 → 7,107, all SwiftUI updates 2,551 → 2,124 ms. No launch change. |
| Selection: marking read | The message list, All Inboxes and the root view read the last read change or unread delta in their bodies through `onChange(of:)`. They now read them in an observer modifier. | Each newly read message cost 4 full list passes; now 2 (the header and folder-count updates). 20 steps, n = 3: `ForEachChild` median 8,061 → 4,017, all updates 515,781 → 415,640. |
| Dead code | The root view's shared renderer prewarm ran after a notification loop that never returns, so it never ran. Removed. | No behaviour change. |

The 1,100 ms launch level is not reached by any measured lead. Below it, only a list without per-row hosting (B2, rejected in §4) remains, and it is not planned.

### Phase 5 attempt (2026-12-18 and 19)

- **NFR-2, scroll.** `scroll-proxy.sh`, 10k mock, 7 interleaved pairs (`docs/qa/results/frame-time-2026-12-18.json`). Busy-run p95 is 19 ms for both `main` (`3ece7f78`) and the pre-plan baseline (`c0af4f0a`), median 4 ms for both. The maximum was 329 ms in 1 of 7 `main` traces and 56–63 ms in the other six (baseline 59–62 ms), so the maximum is not settled. RSS after scrolling 259 MB against 260 MB.
- **Frame time.** Still unmeasured. Instruments recorded no display, hitch or frame rows on a temporary `CGVirtualDisplay` (1920×1080 at 60 Hz) or on a Screens virtual display, the same as on 12-17. It needs a physical display or an HDMI dummy plug.
- **S1 on Dovecot (2026-12-19).** A new test CA was made because the old one's private key was gone; Henrik trusted it at the mini. Release build of `main` `3ece7f78`, 10k INBOX fully cached (`docs/qa/results/performance-live-2026-12-19.json`). 20 process-cold launches, first row seen through accessibility: median 1,341 ms, **p95 1,429 ms**.
  - NFR-1: under the 1,500 ms hard limit (71 ms margin). It misses the 1,200 ms margin target and the 800 ms target, so the 800–1,200 ms outcome that D-2 settled for is not reached on the live fixture.
  - Against 2026-12-17 (`main` `24ca46fb`, same method and host): p95 1,534 → 1,429 ms, median 1,494 → 1,341 ms. The first list reload moved from a median of 728 to 586.5 ms. The host load was lower this time (1-minute load 0.9–1.3 against 1.1–2.3), so part of the change may be load.
  - The accessibility first row still trails the first list reload by a median of 748 ms (about 755 ms on 12-17). That gap includes driver overhead and is not calibrated.
- **Outcome (2026-12-19).** Henrik accepted about 1.4 s (S1 p95 1,429 ms) as this plan's result for a SwiftUI `List`, and skipped frame time. NFR-1 meets the hard limit only. For NFR-2, only the busy-run proxy and RSS were measured. Busy-run p95 (19 ms) and RSS matched the baseline. The busy-run maximum is not settled: 329 ms in 1 of 7 `main` traces against a baseline maximum of 62 ms. So NFR-2 is not established.

`docs/design/design-system-and-ui.md` and `docs/design/architecture.md` are updated in phase 4 if B3 lands, since that adds an AppKit list implementation to `BrevMail`. Phases 1–2 do not change architecture.

## 7. Risks

| Risk | Mitigation |
|---|---|
| Type firewalls save less than estimated, because most metadata belongs to visible content | Phase 1 is measured per extraction. Stop when the gains stop. |
| Hosted-cell SwiftUI rows in B3 still cost most of the row time | The spike measures exactly this before any full implementation (D-2). |
| Keyboard focus or VoiceOver regresses with an `NSTableView` | Characterization tests and an AX check on the mini before review. The table never owns key handling. |
| Height function drifts from the real row layout, causing clipped or padded rows | Snapshot tests per optional-line combination. Debug assertion comparing the computed height with the measured fitting size. |
| Shared-host load skews A/B results | Interleaved pairs with a sign test, as in #489. Record the host load. |
| Mini lacks a display, so frame time stays unknown | NFR-2 is reported as unmeasured, not as passing. |

## 8. Open questions

Q-1 resolved: Henrik accepted D-1 to D-4 on 2026-12-18.

Q-2 resolved: Henrik trusted the new test CA on 2026-12-19, and S1 ran (see Phase 5 in §6).

Q-3 resolved: Virtual displays give Instruments no frame data. Henrik skipped the frame-time measurement on 2026-12-19 instead of providing a display host.

Q-4 resolved: Henrik asked for the further pass on 2026-12-18. No launch lead paid off; two selection-step fixes shipped (see Q-4 follow-up results in §6).

No questions remain open.
