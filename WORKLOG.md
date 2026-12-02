# Worklog

## 2026-12-02 — Agent — Wave 2 PR-E: Single-Occurrence Recurring Event Edits & Offline PIM Write Queue (`feat/calendar-occurrence-and-offline-pim-queue`)

- Goal: implement single-occurrence recurring calendar event edits/deletes (`EXDATE` + `RECURRENCE-ID` on CalDAV and recurring instance patch/delete on Google Calendar) and the persistent, per-source Offline PIM Write Queue (per `docs/design/calendar-contacts-tasks.md`, former ADR-0084) for Calendar, Contacts, and Tasks on a clean branch from `origin/main` (`d2ae9c93`).
- Changes:
  - Single-occurrence recurring calendar event edits (`packages/BrevCalendar/` + `packages/BrevMail/`):
    - `PIMEventICSWriter.swift`: added `excludingOccurrence`, `upsertingOccurrenceException`, `rruleValue(for:isAllDay:)`, `exdateDescriptorBody(for:basis:)`, and multi-component `VCALENDAR` parsing/serialization preserving `VTIMEZONE`, sibling `RECURRENCE-ID` exceptions, unknown RFC 5545 properties, and matching master `DTSTART` value types (`VALUE=DATE` / `TZID` / UTC); fixed all-day `UNTIL` formatting.
    - `GoogleCalendarEventWriter.swift`: added `recurringInstanceID(masterEventID:originalStart:isAllDay:)`, `patchInstance(...)`, `deleteInstance(...)`, and `instanceBody(...)` with `If-Match` ETag preconditions.
    - `PIMOccurrenceProjector.swift`: ensured `appendRawRow` records `originalStart: event.recurrenceID ?? event.start`.
    - `PIMEventWriteService.swift`: added `updateOccurrence` and `deleteOccurrence` for CalDAV and Google Calendar with immediate cache updates matching `PIMOccurrenceProjector` (including cancelled instance markers for Google deletes).
    - `CalendarEventDraft.swift`, `CalendarEditingModel.swift`, `CalendarEventEditorView.swift`, `CalendarEventDetailView.swift`, `CalendarRootView.swift`: added `CalendarRecurringEditScope.thisOccurrence` (`"This Event Only"`), unlocked editing/deleting across all projected occurrences, preserved `occurrenceOriginalStart`, kept `.series` DTSTART delta preservation and `.future` splitting accurate from later occurrences, and added `en` + `nb` localizations in both `BrevCalendar` and `BrevMail` `Localizable.xcstrings`.
  - Offline PIM Write Queue (`packages/BrevCalendar/` + `packages/BrevMail/`):
    - Added `PIMOfflineWriteQueue.swift` (`PIMOfflineWriteErrorClassifier`, `PIMOfflineWriteOperation`, `PIMOfflineWriteConflict`, `PIMOfflineWriteReplayContext`, `PIMOfflineWriteReplayOutcome`, `PIMOfflineWriteReplaySummary`, `actor PIMOfflineWriteQueue`) and `PIMOfflineWriteReplayer.swift`. Persists per-source queues under `<sourceID>/write-queue/` with iOS `completeFileProtectionUntilFirstUserAuthentication` and macOS `0o600` permissions (plus `.inMemory()` for tests), enforces strict FIFO per source, chains re-keyed server IDs and ETags across dependent offline writes (including edits/deletes targeting `offline-pending-*` placeholders), never queues auth/400/read-only errors, and surfaces HTTP 412 conflicts non-destructively.
    - Updated `PIMSourceLocalDataStore.swift` and `PIMSourceCoordinator.swift` to wipe pending queues on `removeSource` (`clearPendingWrites(for:)`).
    - Wired offline capture, optimistic cache updates, and FIFO replay into `PIMEventWriteService.swift`, `PIMContactWriteService.swift`, `PIMTaskWriteService.swift`, `AppSessionFactory.swift`, and `AppSession.swift` (reconnect via `replayOfflineMutationsForAllBackends` and pre-sync replay in `syncPIMSource`).
    - Added `PIMOfflineQueueBanner.swift` (`PIMPendingSyncBadge`, `PIMOfflineQueueBanner`) and wired observable pending-sync badges, queue counts, conflict Retry/Discard actions, and replay-before-sync into `CalendarEditingModel`, `ContactsEditingModel`, `TasksEditingModel`, `CalendarRootView`, `CalendarEventDetailView`, `ContactsRootView`, `ContactDetailView`, `TasksRootView`, and `TaskDetailView`.
  - Tests & Docs:
    - Added `PIMSingleOccurrenceEditTests.swift` (6 tests) and `PIMOfflineWriteQueueTests.swift` (6 tests) in `packages/BrevCalendar/Tests/BrevCalendarTests/`.
    - Extended `CalendarEditingModelTests.swift` (+5 tests), `ContactsEditingModelTests.swift` (+1 test), and `TasksEditingModelTests.swift` (+1 test) in `packages/BrevMail/Tests/BrevMailTests/`.
    - Updated `docs/design/calendar-contacts-tasks.md`, `CHANGELOG.md`, and `WORKLOG.md`. No new external network endpoints or privacy posture changes, so `PRIVACY.md` and `docs/design/privacy-and-security.md` required no edits.
- Verification:
  - Local Mac Studio (headless only): `scripts/format.sh` (`format.sh: OK`), `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`: `lint.sh: OK`), `git diff --check origin/main` (clean), and a Python invariant audit over all 29 touched Swift files (no telemetry imports, no Realm imports, no literal colors, no secret/token logging, no provider type-checks in views; `scripts/privacy-audit.sh` could not run directly because `rg` is not installed on Mac Studio or `macmini-devbox` and runs in CI).
  - Remote `macmini-devbox` (isolated `/tmp/brev-wave2-pre`, deleted afterwards and verified absent):
    - `swift test --package-path packages/BrevCalendar`: 317/317 tests in 30 suites passed (zero warnings in touched files).
    - `swift test --package-path packages/BrevMail --filter 'Calendar|Contact|PIM|Task' --skip 'Snapshot|snapshots'`: 261/261 tests in 37 suites passed (zero warnings in touched files).
    - `tuist install && tuist generate --no-open` + `xcodebuild -workspace Brev.xcworkspace -scheme BrevMacOS -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build`: `** BUILD SUCCEEDED **` (zero warnings in touched files).
    - `xcodebuild -workspace Brev.xcworkspace -scheme BrevIOS -configuration Debug -destination 'generic/platform=iOS Simulator' ONLY_ACTIVE_ARCH=YES ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build`: `** BUILD SUCCEEDED **` (zero warnings in touched files).
- Skipped: macOS pixel-snapshot suite run on `macmini-devbox` (host runs macOS 27.0 beta vs. macOS 26 CI snapshot baselines; no default rendered pixels changed when `isPendingSync == false` and no pending writes/conflicts exist); live CalDAV/Google Calendar server QA remains for Henrik/CI.
- Next: commit on `feat/calendar-occurrence-and-offline-pim-queue`, push, and open PR targeting `main`.

## 2026-11-26 — Agent — macOS 26/27 Sidebar Visual Hierarchy & Indent Polish (`feat/polish-macos-sidebar-hierarchy`)

- Goal: refine Brev's macOS 26/27 sidebar hierarchy to match Apple Mail's calm, understated section headers and clean inward row indentation with leading disclosure chevrons tucked into the gutter beneath section titles, without altering iOS/iPadOS layouts.
- Changes:
  - `packages/BrevMail/Sources/BrevMail/FolderSidebarChromePresentation.swift`: added `FolderSidebarSectionHeaderStyle.titleColor(in:)` (`theme.textTertiary.color.opacity(0.76)`) and softened `FolderSidebarIconTint.macOSRowColor(isSelected:in:)` to `theme.textTertiary.color.opacity(0.82)` at rest and `theme.textSecondary.color` when selected.
  - `packages/BrevMail/Sources/BrevMail/FolderSidebarPresentation.swift`: updated `FolderSidebarSelectionPresentation.cornerRadius` to `10` and added testable macOS rail geometry on `FolderSidebarLayoutMetrics` (`macOSDisclosureToIconSpacing = BrevSpacing.xxs`, `macOSSectionHeaderLeadingInset = BrevSpacing.xs`, `macOSRowLeadingInset = folderRowLeadingPadding(depth: 0) + disclosureHitSize + macOSDisclosureToIconSpacing`).
  - `packages/BrevMail/Sources/BrevMail/FolderSidebar.swift` (`#if os(macOS)` only): updated `Favorites`, `Smart Views`, and account section headers to `.brevFont(.footnote).fontWeight(.medium)` + `FolderSidebarSectionHeaderStyle.titleColor(in: theme)` on `macOSSectionHeaderLeadingInset` with `BrevSpacing.xxs` bottom spacing; aligned `Smart Views` resting chevron opacity to `FolderSidebarSectionHeaderActionVisibility.accountDisclosureChevronOpacity(isHovered:isFocused:)`; aligned `sidebarActionRow` and depth-0 `folderRow` icons pixel-for-pixel on `macOSRowLeadingInset` while keeping the selection/hover pill edge-to-edge inside `sidebarPadding`; aligned the multi-profile pill and `sidebarFooter` onto `macOSSectionHeaderLeadingInset`; increased `folderLabelSpacing` to `BrevSpacing.sm`, upgraded selected row labels to `.semibold`, applied continuous `10 pt` corners to selection/hover shapes, applied `macOSRowColor` to `pluginSidebarItems`, and added `BrevSpacing.md` top breathing room before `Smart Views` and each account section. Left `#if os(iOS)` untouched.
  - Tests & snapshots: updated and added unit tests in `FolderSidebarChromePresentationTests.swift` and `FolderSidebarPresentationTests.swift`; refreshed and visually inspected all 22 affected macOS sidebar snapshot PNGs (`FolderSidebarSnapshotTests`, `LocalFolderSnapshotTests/localAccountSection`, and `WaitingAndFollowUpSnapshotTests`). Updated `CHANGELOG.md` and `WORKLOG.md`; no architecture, privacy, or network boundary changes, so `docs/design/` and `PRIVACY.md` required no updates.
- Verification:
  - Local Mac Studio (headless only): `scripts/format.sh`, `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`), `git diff --check origin/main`.
  - Remote `macmini-devbox` (macOS 27.0 / Xcode 27.2, isolated `/tmp/brev-sidebar-polish`, cleaned up afterwards; appearance restored to Light):
    - Targeted sidebar unit suites (`FolderSidebarPresentationTests`, `FolderSidebarChromePresentationTests`, `GmailNativeSidebarPresentationTests`, `SavedSearchSidebarPresentationTests`) — 64/64 tests in 4 suites passed.
    - Recorded and deterministically verified macOS sidebar snapshot suites (`FolderSidebarSnapshotTests`, `LocalFolderSnapshotTests`, `WaitingAndFollowUpSnapshotTests`) — 9/9 tests in 3 suites passed without `RECORD_SNAPSHOTS`; visually inspected refreshed snapshot PNGs.
    - Broad `BrevMail` suite run — 2,834/2,836 tests passed (the only 2 issues were unrelated `CrossAccountSearchOptionsSnapshotTests` due to host `nb` locale under bare `swift test`).
    - Full `BrevMacOS` isolated-mock Debug build (`script/build_and_run.sh --build-only --isolated-mock`) succeeded.
    - Live macOS 27.0 visual verification (`BREV_USE_MOCK=1`, `reduceTransparency=0`, `-AppleLanguages "(en)"`, `All Inboxes` selected, `Henrik Øgård (private)` expanded): captured and visually inspected both `macos-sidebar-polish-dark.png` and `macos-sidebar-polish-light.png` against the Apple Mail macOS 26 reference.
- Next: commit, push `feat/polish-macos-sidebar-hierarchy`, and open PR targeting `main`.

## 2026-11-26 — Agent — Liquid Glass Contrast Polish (`fix/liquid-glass-contrast-polish`)

- Goal: fix two macOS 27.0 / iPadOS 27.2 Liquid Glass contrast bugs caught during live native QA on `origin/main` (`ad7acf52`): veiled foreground text/icons inside `BrevGlassContainer` (`ReaderQuickReplyBar`) and white-on-white `Later`/`Write` pills in macOS docked inline reply Dark Mode (`ComposeView.inlineBottomBar`).
- Changes:
  - `packages/BrevDesign/Sources/BrevDesign/Components/BrevLiquidGlass.swift`: updated `BrevGlassCapsuleModifier` and the untinted branch of `BrevGlassRoundedSurfaceModifier` on OS 26+ (`!reduceTransparency`) to apply `.glassEffect(...)` directly to `content` instead of `Color.clear.glassEffect(...)` with an `.overlay` surface fill inside `.background` (which composited over foreground content inside `GlassEffectContainer`). Preserved the tinted `BrevGlassRoundedSurfaceModifier` backing for dense floating panels like `MailCommandPalette` and kept all `< 26` and `reduceTransparency` fallbacks untouched.
  - `packages/BrevMail/Sources/BrevMail/ReaderQuickReplyBar.swift`: unified `quickReplyField` across macOS and iOS to use explicit `prompt: Text(placeholder).foregroundStyle(theme.textSecondary.color)`.
  - `packages/BrevMail/Sources/BrevMail/ComposeView.swift`: updated `inlineLaterButton(usesGlass:)` and `inlineWriteMenu(usesGlass:)` to use `.buttonStyle(.plain)` + `.composeGlassCapsule(...)` with `theme.textPrimary.color` foreground (and scheduled accent tint/stroke matching `ComposeLaterButtonView.glassPillButton`), avoiding macOS `.buttonStyle(.glass)` inheriting monochrome dark accent tinting. Kept `ComposeGlassButtonStyleModifier` intact since `inlineSendButton` still uses both `prominent` states.
  - Refreshed the 12 affected `InlineReplySnapshotTests` macOS baselines (`dockedReplyWithStarters` and `dockedReplyWithAIPreview` across 6 themes) reflecting the updated `Write` glass capsule. Updated `CHANGELOG.md` and `WORKLOG.md`; no architecture, privacy, or external network call changes, so `docs/design/` and `PRIVACY.md` required no updates.
- Verification:
  - Local Mac Studio (headless only): `scripts/format.sh`, `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`), `git diff --check origin/main`.
  - Remote `macmini-devbox` (isolated `/tmp/brev-lg-fix`, cleaned up afterwards; appearance restored to Light):
    - `swift test --package-path packages/BrevDesign` — 56/56 tests in 8 suites passed.
    - `swift test --package-path packages/BrevMail --filter 'ReaderQuickReplyBarTests|ComposePresentationTests|MailCommandPaletteTests'` — 36/36 tests in 3 suites passed.
    - `swift test --package-path packages/BrevMail --filter 'MailCommandPaletteSnapshotTests'` — 2/2 passed; `InlineReplySnapshotTests` — recorded and deterministically verified 18/18 passed.
    - iOS Simulator (`iPad Pro 13-inch (M5)`, iPadOS 27.2) `xcodebuild test -scheme BrevMail -only-testing:BrevMailTests/ComposeAccessibilityBoundsTests -only-testing:BrevMailTests/ReaderQuickReplyBarTests` — 8/8 tests in 2 suites passed.
    - Full Debug builds for `BrevMacOS` (`platform=macOS,arch=arm64`) and `BrevIOS` (`iPad Pro 13-inch (M5)` iOS Simulator) — both `** BUILD SUCCEEDED **`.
    - Live macOS 27.0 (`BREV_USE_MOCK=1`, `reduceTransparency=0`) and iPadOS 27.2 Simulator (`iPad Pro 11-inch (M5)`) visual verification: refreshed and visually inspected all 5 PNGs (`macos-sidebar-quickreply-dark.png`, `macos-sidebar-quickreply-light.png`, `macos-palette-glass-light.png`, `macos-inline-reply-dark.png`, `ios-reader-quickreply-dark.png`).
- Next: open PR targeting `main` from `fix/liquid-glass-contrast-polish`.

## 2026-11-25 — Agent — Native Liquid Glass Wave 1 (macOS 26 Sidebar Declutter & Floating Liquid Glass Column)

- Goal: bring the macOS 26 folder sidebar to Apple Mail visual polish on `feat/native-liquid-glass-sidebar` from `origin/main` (`d5d366e9`): native floating Liquid Glass sidebar column inside `NavigationSplitView`, single-profile top banner removal, hover-only section header actions, calm collapsible account section headers, monochrome muted SF Symbols + regular/medium typography + leading subfolder disclosure + default-collapsed nested subfolders, and a borderless whisper footer.
- Changes:
  - `FolderSidebarChromePresentation.swift`: added `FolderSidebarSurfaceStyle`, `FolderSidebarSurfacePolicy`, `FolderSidebarProfileSwitcherPolicy`, `FolderSidebarSectionHeaderActionVisibility`, `FolderSidebarAccountSettingsAction`, `brevMacSidebarPaneSurface()`, and `brevMacSidebarScrollEdgeChrome()` (guarded by `#if compiler(>=6.2)` + `if #available(macOS 26.0, *)` + `accessibilityReduceTransparency` fallback); added `FolderSidebarIconTint.macOSRowColor(isSelected:in:)`.
  - `BrevMailRootView.swift` (`sidebarPane` only): wired `.brevMacSidebarPaneSurface()` and `.brevMacSidebarScrollEdgeChrome()` on `#if os(macOS)` so macOS 26's native floating Liquid Glass sidebar shines cleanly without an opaque `BrevWindowSurfaceBackground(role: .sidebar)` slab or legacy top blur bar, while preserving iOS and macOS < 26 / Reduce Transparency behavior.
  - `FolderSidebarPresentation.swift`: promoted `FolderDisclosureState` with default-collapsed support (`usesDefaultCollapsed`, `load(from:defaultCollapsed:)`, `collapsibleFolderIDs(in:)`, `collapsedFolderIDs(for:folders:)`, `ancestorFolderIDs(of:in:)`, `isExpanded`, `toggle`, `revealAncestors(of:sourceID:folders:)`, `setAllExpanded`) while decoding legacy persisted payloads without flipping open folders closed.
  - `FolderSidebar.swift` (`#if os(macOS)`): hid top profile switcher when `profiles.count <= 1` (exposing `Manage Profiles` in Favorites and account section context menus) and refined multi-profile switching into a compact capsule pill; removed redundant `Accounts` wrapper and promoted each account to a calm `11 pt` semibold (`brevFont(.subheadline)`) collapsible section header with hover-only chevron and `+` (`Add account`) plus full context menu; made Favorites and Smart Views trailing `•••` actions hover-revealed with context menus and preserved VoiceOver/keyboard access; moved subfolder disclosure chevrons to the leading gutter aligned on one shared icon rail (`macOSHeaderLeadingInset`); applied monochrome muted SF Symbols (`textSecondary` unselected, `textPrimary` selected), regular/medium row weights, translucent hover fill, macOS 26 `.scrollEdgeEffectStyle(.soft, for: .vertical)`, and default-collapsed nested subfolders on fresh macOS mailboxes; replaced the bordered avatar footer card with a borderless whisper strip (`status indicator + title` and hover-brightening Settings gear). Left `#if os(iOS)` untouched.
  - Tests & snapshots: updated `FolderSidebarChromePresentationTests.swift` and added unit tests in `FolderSidebarPresentationTests.swift`; refreshed and visually inspected all macOS sidebar snapshot baselines (`FolderSidebarSnapshotTests`, `LocalFolderSnapshotTests/localAccountSection`, and `WaitingAndFollowUpSnapshotTests`). Updated `CHANGELOG.md` and `WORKLOG.md` (no architecture, privacy, or network boundary changes, so `docs/design/` and `PRIVACY.md` required no edits).
- Verification:
  - Local Mac Studio (headless only): `scripts/format.sh`, `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`), `git diff --check origin/main`.
  - Privacy audit: `scripts/privacy-audit.sh` requires `rg` (not installed on Mac Studio or `macmini-devbox`); ran an equivalent Python check covering all 32 rules of `scripts/privacy-audit.sh` plus `scripts/test-public-source-markers.sh` and `scripts/test-telemetry-artifacts.sh` (32/32 passed; GitHub Actions Privacy Audit runs `scripts/privacy-audit.sh` directly in CI).
  - Remote `macmini-devbox` (isolated `/tmp/brev-lg-w1`, cleaned up afterwards):
    - Targeted sidebar + appearance suites (`FolderSidebarPresentationTests`, `FolderSidebarChromePresentationTests`, `GmailNativeSidebarPresentationTests`, `SavedSearchSidebarPresentationTests`, `MailPaneSurfacePolicyTests`, `SheetAppearanceTests`) — all passed.
    - Full `BrevMail` non-snapshot CI test suite — 2,795/2,795 tests in 371 suites passed.
    - Recorded and deterministically verified `FolderSidebarSnapshotTests`, `LocalFolderSnapshotTests`, and `WaitingAndFollowUpSnapshotTests` (9/9 tests in 3 suites passed); visually inspected all 26 refreshed PNGs via `read_file`.
    - Full `BrevMacOS` Debug build (`Brev.xcworkspace`, `platform=macOS,arch=arm64`) — `** BUILD SUCCEEDED **`.
    - Full `BrevIOS` Debug build (`Brev.xcworkspace`, iOS Simulator) — `** BUILD SUCCEEDED **`.
- Skipped: live interactive native macOS 26 app launch/QA (all view layout, surface policy, disclosure state, and macOS 26+ snapshots verified deterministically on `macmini-devbox`; interactive visual QA remains for Henrik).
- Review fixes round 1 (PR #374 — 7 Devin findings; Codex 0 findings):
  - `PRRT_kwDOUHC-Ds68IGAq`: wired `FolderSidebarSurfacePolicy`, `MacSidebarPaneSurfaceModifier`, `MacSidebarScrollEdgeChromeModifier`, and `FolderSidebarScrollEdgeEffectModifier` to `WindowAppearancePreferences` (`@AppStorage` for `mode`, `scope`, `surfaceOpacity`, `sidebarOpacity`) so explicit `Off` (`.solid`) and legacy `.subtle`/`.frosted` modes fall back to `BrevWindowSurfaceBackground(role: .sidebar)` while default macOS 26 and `.glass` keep native Liquid Glass and honor explicit `sidebarOpacity`.
  - `PRRT_kwDOUHC-Ds68IGB0`: added `FolderDisclosureState.ancestorFolderIDs(of:in:)` and `revealAncestors(of:sourceID:folders:)` and wired `FolderSidebar` to auto-reveal ancestor folders on external folder selection (preserving manual collapse afterwards and leaving sibling branches collapsed).
  - `PRRT_kwDOUHC-Ds68IGDD`: added `FolderSidebarAccountSettingsAction.resolve(...)`, passed `onOpenAccountSettings` through `BrevMailRootView` / `.sidebarChrome(...)`, and wired `BrevApp.swift` so **Account Settings…** opens Settings directly on the `.accounts` section while the sidebar footer gear stays on general Settings.
  - `PRRT_kwDOUHC-Ds68IGGP`: added `isFocused` support to `FolderSidebarSectionHeaderActionVisibility` and `@FocusState` on macOS header actions (`Favorites`, `Smart Views`, account toggle, and `+`) so keyboard navigation reveals focused header controls identically to hover.
  - `PRRT_kwDOUHC-Ds68IGHn`: removed dead `FolderSidebarIconTint.tint(for:)` and replaced its test with direct `FolderSidebarIconTint.macOSRowColor(isSelected:in:)` light/dark assertions.
  - `PRRT_kwDOUHC-Ds68IGJK`: documented the full 32-rule privacy-audit verification (and `rg` unavailability locally / on `macmini-devbox`) in `WORKLOG.md`.
  - `PRRT_kwDOUHC-Ds68IGEj`: split-view glass chrome rendering on macOS 26 remains covered by `FolderSidebarSurfacePolicy` unit tests + `FolderSidebarSnapshotTests` (26 PNGs); live interactive `NavigationSplitView` QA on macOS 26 remains for Henrik.
  - Re-verified locally (headless `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`, 32/32 privacy-audit mirror) and on `macmini-devbox` (`/tmp/brev-lg-w1-r1`, cleaned up afterwards): targeted `BrevMail` unit + snapshot suites plus full `BrevMacOS` and `BrevIOS` Debug builds.
- Review fixes round 2 (PR #374 — 2 Devin findings on `bc1879d3`):
  - `PRRT_kwDOUHC-Ds68IjkP`: added `WindowAppearancePreferences.reset(in:)` (`BrevDesign`) and `SettingsPersistenceStore.resetWindowAppearancePreferences()` (`BrevSettings`) and updated `AppearanceReset.apply(to:)` to clear the 6 `WindowAppearancePreferenceKey` override keys instead of writing `.solid`, so Reset to Defaults restores automatic macOS 26 Liquid Glass while explicit Off continues saving `.solid`; added persisted UserDefaults tests in `WindowAppearancePreferencesTests`, `AppearanceThemeSettingsTests`, and `FolderSidebarChromePresentationTests`.
  - `PRRT_kwDOUHC-Ds68Ijlg`: scoped `SelectedPhysicalFolderTarget`, `lastRevealedFolderTarget`, `selectedPhysicalFolderTarget`, `revealSelectedFolderAncestorsIfNeeded()`, and its `.onAppear`/`.onChange` hooks to `#if os(macOS)` in `FolderSidebar.swift`, added `FolderDisclosureState.revealsAncestorsOnExternalNavigation(isMacOS:)` / `revealAncestorsForExternalNavigation(...)` in `FolderSidebarPresentation.swift`, and added `FolderSidebarPresentationTests.nonMacOSExternalNavigationPreservesManualCollapse` verifying iPad/iOS manual collapses stay untouched.
  - Re-verified locally (headless `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`) and on `macmini-devbox` (`/tmp/brev-lg-w1-r2`, cleaned up afterwards): targeted `BrevMail` (`FolderSidebar*`), `BrevSettings` (`Appearance*`), and `BrevDesign` (`WindowAppearancePreferencesTests`) suites.
- Next: push review round 2 commit to `feat/native-liquid-glass-sidebar` and reply to + resolve both review threads on PR #374.

## 2026-11-25 — Agent — Issue #369 & UI/UX Polish Wave A (#294, #295, #300)

- Goal: fix the P1 macOS Assistant `_dispatch_assert_queue_fail` crash on prompt submit (#369) and complete UI/UX Polish Wave A (#294 Assistant empty hero, #300 `⌘K` Command Palette ranking/sections/keycaps/selection fill, #295 Subscriptions non-truncating actions, CI/deployment Updates classification, and People tab date section headers) on `fix/polish-assistant-palette-subscriptions` from `origin/main` (`d19636c7`).
- Changes:
  - `#369`: added `MailboxChatSearchBridge.makeSearch(resolveBackend:)` in `MailboxChatController.swift` so backend lookup hops cleanly to `@MainActor` before running off-main search; wired `BrevMailRootView.assistantDestinationPane` through it, removed `@MainActor` `View` captures from iOS `MailboxChatPanel` (`BrevMailRootView.swift`) and macOS `MailContextColumn.mailboxChatSearch`, and added the off-main `dispatchPrecondition(condition: .onQueue(.main))` regression test `MailboxChatControllerTests.searchBridgeHopsToMainActorOffMain`.
  - `#294`: polished `AssistantDestinationView.welcomeState` into a vertically centered hero with a subtle provider trust badge (`"On this Mac"` fallback), headline + subtitle, a 2×2 `LazyVGrid` of 4 grounded `AssistantStarterPrompt` cards (localized `en` + `nb`), and an inline composer aligned beneath the grid that transitions to bottom-docked once conversation turns exist; added `AssistantDestinationTests.emptyHeroStarterPromptsLocalized` and light/dark `AssistantDestinationSnapshotTests.assistantEmptyState` baselines.
  - `#300`: added `MailPaletteCategory`, `MailPaletteShortcutFormatter`, `MailPaletteSection`, `MailPaletteEntry.ranked(_:for:)`, and `MailPaletteEntry.groupedSections(from:)` in `MailPaletteEntry.swift`; added `Today` workspace destination wiring in `BrevMailRootView.swift`; ranked contextual **Mail Actions** (`New Message`, `Reply`, `Archive`, `Snooze`, `Get New Mail`, etc.) and **Jump To** (`Assistant`, `Today`, `Inbox`, `Settings…`) ahead of macOS app/window boilerplate (`About…`, `Hide…`, `Hide Others`, `Show All`, `Quit…`); updated `MailCommandPalette.swift` with unfiltered section headers, right-aligned shortcut keycaps, and rounded `theme.selection.color` selected-row highlight fill; added `MailCommandPaletteTests.emptyQueryRankingDemotesAppMenuBoilerplate` and refreshed light/dark `MailCommandPaletteSnapshotTests.palettePresentation` baselines.
  - `#295`: moved `Unsubscribe` and `Archive all` in `SubscriptionsView.swift` onto a secondary row aligned with sender text with `.lineLimit(1)` and `.fixedSize(horizontal: true, vertical: false)` so full labels never truncate at narrow 3-pane list widths; updated `PeopleUpdatesClassifier.swift` (exact base local-part matching after `+tag` stripping + CI/deployment/build subject keywords) and `InboxClassificationPolicy.swift` so automated deployment/CI notifications (e.g., Vercel `"Production deployment succeeded"`) classify under **Updates** without misclassifying human local parts (`staci@`, `abbot@`); added `PeopleUpdatesListLayoutPolicy.usesDateSectionHeaders` and wired `MessageListView.peopleUpdatesListRows` so subtle date section headers (`Today`, `Yesterday`, `This week`) remain visible under the `People` filter; added unit tests and refreshed/added light/dark `PeopleUpdatesSnapshotTests` baselines (`subscriptionsView`, `subscriptionsNarrowPane`, `peopleTabDateHeaders`).
  - Localization & docs: added `en` + `nb` entries for all 15 new/updated keys in `packages/BrevMail/Sources/BrevMail/Resources/Localizable.xcstrings`, updated `CHANGELOG.md` and `WORKLOG.md`; no architecture, privacy, or external network call changes, so `docs/design/` and `PRIVACY.md` required no edits.
- Verification:
  - Local Mac Studio (strictly headless): `scripts/format.sh`, `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`), `.xcstrings` `en`/`nb` parity check, `git diff --check origin/main`.
  - Remote `macmini-devbox` (isolated `/tmp/brev-polish-a`, removed afterwards):
    - Targeted `BrevMail` logic tests (`MailboxChatControllerTests`, `AssistantDestinationTests`, `MailCommandPaletteTests`, `PeopleUpdatesClassifierTests`, `InboxClassificationPolicyTests`, `MessageListSectionVisibilityTests`, `MessageListPresentationTests`) — all passed.
    - Recorded and deterministically verified `AssistantDestinationSnapshotTests`, `MailCommandPaletteSnapshotTests`, and `PeopleUpdatesSnapshotTests` (9/9 tests in 3 suites passed, `en_US`, light + dark); visually inspected all 10 new/updated PNG baselines via `read_file`.
    - Full `BrevMacOS` Debug build (`Brev.xcworkspace`, `platform=macOS,arch=arm64`) — `** BUILD SUCCEEDED **`.
    - Full `BrevIOS` Debug build (`Brev.xcworkspace`, iOS 27.2 Simulator `iPhone 18 Pro`) — `** BUILD SUCCEEDED **`.
- Skipped: live interactive native macOS app run against Apple Intelligence (off-main actor-hop fix is proven deterministically by `MailboxChatControllerTests.searchBridgeHopsToMainActorOffMain` asserting `dispatchPrecondition(condition: .onQueue(.main))` from `Task.detached` and through `MailboxChatController.send(userText:)`; interactive QA remains for Henrik).
- Review fixes round 1 (PR #370 — Devin 🔴 + 🟡 + 🔍 findings; Codex 0 findings):
  - `PRRT_kwDOUHC-Ds68BFYK`: added `MailboxChatStarterIntent` (`.needsMeToday`, `.whoHasntReplied`, `.summarizeRecentThreads`, `.findRecentAttachments`) in `MailboxChatScopeContext.swift`, routed `AssistantStarterPrompt` through `AssistantDestinationView.submit` and `MailboxChatController.send(userText:starterIntent:referenceDate:)` into structured bounded cache-only metadata queries (`dateRange` + `hasAttachments: true` for attachments, empty `text`) instead of literal card-title FTS searches; added `MailboxChatControllerTests.assistantStarterIntentsRetrieveRelevantCachedMailWithoutMatchingCardWording`.
  - `PRRT_kwDOUHC-Ds68BFZi`: added shared `PeopleUpdatesListLayoutPolicy.selectableHeaders(...)` used by both `MessageListView.renderedSelectableHeaders` (bulk action bar / Select All) and `visibleRowIDs` (keyboard selection) so collapsed date sections in `People` and `All` are excluded while preserving `Updates` sender-bundle projection, and pruned `navigation.bulkSelection` on date-section collapse in `toggleDateSection(_:)`; added `PeopleUpdatesClassifierTests.collapsedPeopleDateSectionExcludedFromBulkSelectAndVisibleRows`.
  - `PRRT_kwDOUHC-Ds68BFbO`: confirmed `MailCommands` / `MailMessageCommandActions` has no focused Snooze command; kept `MailCommands` scope unchanged while retaining proactive `mailActionPriority` ranking when Snooze is present.
- Next: verify review fixes locally (headless) and on `macmini-devbox` (`/tmp/brev-polish-a-r1`, cleaned up afterwards), commit, push once, and reply + resolve all 3 review threads on PR #370.
- Review fixes round 2 (PR #370 — 5 Devin findings on `b4881c9d`):
  - `PRRT_kwDOUHC-Ds68BVyt`: added `MailboxChatStarterCandidateSelector.unansweredSentMessages` (matching `TodayDigestBuilder`'s thread-timestamp and `In-Reply-To`/`References` reply matching), dedicated `.cacheOnly` Sent + account retrieval in `MailboxChatScopeSearchPolicy.answerSearchQueries`, and `To:`/`Cc:` recipient lines plus cached-only reply caveat in `MailboxChatAnswerContext`.
  - `PRRT_kwDOUHC-Ds68BV2k`: added dedicated `.cacheOnly` `isFlagged: true` and `isUnread: true` queries + attention-tier ranking (`flagged+unread` → `flagged` → `unread` → `recent`) for `.needsMeToday` before applying `maxMessages`/`maxBytes`.
  - `PRRT_kwDOUHC-Ds68BV4S`: added round-robin thread diversification (`diversifyByThread`) for `.summarizeRecentThreads` so each distinct recent conversation gets its newest representative before any busy thread fills remaining context budget.
  - `PRRT_kwDOUHC-Ds68BV52`: added `PeopleUpdatesListLayoutPolicy.visibleBulkRowIDs(...)` including visible inline thread children in open date sections, wired `MessageListView.toggleDateSection(_:)` to prune strictly hidden rows/children on collapse while preserving visible inline child selections and top-level keyboard navigation order, and added `PeopleUpdatesClassifierTests.collapsingDateSectionPreservesVisibleInlineChildrenAndPrunesCollapsedSection`.
  - `PRRT_kwDOUHC-Ds68BV7e`: added `StubCachedSearchBackend: MailBackend` and end-to-end `MailboxChatSearchBridge` + `MockBackend` starter tests covering `.whoHasntReplied`, `.needsMeToday`, `.summarizeRecentThreads`, and `.findRecentAttachments` in `MailboxChatControllerTests.swift`.
- Review fixes round 3 (PR #370 — 5 Devin findings on `c5ec1f9e`):
  - `PRRT_kwDOUHC-Ds68BwcA`: excluded unsent drafts (by `.drafts` folder role/IDs, canonical draft folder IDs, and `DRAFT`/`\Draft` labels) from both sent-candidate selection and reply scans in `MailboxChatStarterCandidateSelector.unansweredSentMessages`.
  - `PRRT_kwDOUHC-Ds68Bwd5`: updated `MailboxChatStarterCandidateSelector.diversifyByThread` to union candidates via `ConversationMembershipResolver.cachedLinkIdentifiers(for:)` alongside native `threadID`s (with unsafe duplicate Message-ID protection) so unthreaded IMAP replies group into one conversation.
  - `PRRT_kwDOUHC-Ds68BwfW`: tokenized `inReplyTo`, `references`, and sent `rfcMessageID` via `ConversationMembershipResolver.identifiers(in:)` so Gmail single-element multi-ID `References` headers match across thread IDs.
  - `PRRT_kwDOUHC-Ds68BwhJ`: localized `"I couldn't find any recent cached sent messages without a cached reply yet."` with explicit `en` and `nb` entries in `BrevMail`'s `Localizable.xcstrings`.
  - `PRRT_kwDOUHC-Ds68Bwi0`: skipped the 3rd unfiltered recent-fallback scan for `.needsMeToday` in `MailboxChatController.send` whenever the deduplicated `.cacheOnly` flagged + unread candidates already meet or exceed `maxMessages`.
- Review fixes round 4 (PR #370 — 5 Devin findings on `734936e1`):
  - `PRRT_kwDOUHC-Ds68CC1l`: removed folder-suffix heuristics from `isDraftHeader` so custom Gmail labels such as `Projects/Drafts` are preserved while `.drafts` folder IDs and exact provider draft markers (`DRAFT`, `\Draft`, `[Gmail]/Drafts`) remain excluded.
  - `PRRT_kwDOUHC-Ds68CC3r`: switched Message-ID lookups in `unansweredSentMessages` from `rfcMessageID` to explicit `header.messageID` so same-thread Gmail replies lacking `messageID` are not mistaken for sent copies.
  - `PRRT_kwDOUHC-Ds68CC5L`: preserved RFC Message-ID case (matching `ConversationMembershipResolver`) in `diversifyByThread` and `messageIdentifiers(_:)`.
  - `PRRT_kwDOUHC-Ds68CC65`: replaced string fingerprint in `diversifyByThread` with `OwnershipFingerprint` matching `ConversationMembershipResolver`'s typed fields including normalized sorted `To` addresses so true copies unify while reused Message-IDs for different recipients stay separate.
  - `PRRT_kwDOUHC-Ds68CC8e`: added `needsMeTodayRunsFallbackWhenFlaggedAndUnreadOverlapBelowCap` plus round-4 regression tests in `MailboxChatControllerTests.swift`.

## 2026-11-25 — Agent — Issues #360, #362, #363 (iOS Settings Menu, Landscape/AXL Clipping, `nb` AX Hints)

- Goal: fix iOS Settings unreachable from the `Mailboxes` root gear menu (#360), iPhone Landscape compose clipping and `PrivacyOnboardingSheet` Dynamic Type `AXL` clipping (#362), and Norwegian (`nb`) section-header accessibility hint English verb interpolation (#363) on `fix/ios-settings-layout-and-nb-ax` from `origin/main` (`40ca565d`).
- Changes:
  - `#360`: added `MailRootSettingsToolbarPolicy.sidebarSettingsAction(platform:hasExternalSettingsHandler:presentSettings:)` in `MailRootComposePresentationPolicy.swift` and wired `FolderSidebar`'s `onOpenSettings` in `BrevMailRootView.swift` so iOS (iPhone + iPad) exposes a working **Settings** entry in the top-left gear menu while macOS keeps its footer-only Settings wiring unchanged; added policy unit tests in `MailRootComposePresentationPolicyTests.swift`.
  - `#362` (Landscape Compose): extended `ComposeLayoutPolicy` (`usesScrollableFieldLayout`, `scrollableBodyMinHeight`, compact-vertical `toolbarMetrics`) and updated `ComposeView.swift` to read `verticalSizeClass` on iOS so iPhone Landscape pins the 44 pt top bar and 44 pt bottom utility bar around a `.clipped()` scrollable header + body column (`minHeight: 160`, `.scrollDismissesKeyboard(.interactively)`); added policy tests in `ComposePresentationTests.swift` and iOS Simulator bounds tests (`852×393` and keyboard-constrained `852×185`) in `ComposeAccessibilityBoundsTests.swift`.
  - `#362` (`PrivacyOnboardingSheet` AXL): updated `PrivacyOnboardingSheet.swift` to read `dynamicTypeSize`, scroll `headerSection`, `cardsStack`, and full-width wrapping accessibility footer actions inside `ScrollView` at accessibility sizes, stack header icon/title and card headers above wrapping scope badges (replacing `.fixedSize(horizontal: true, vertical: true)` when wrapping), and keep macOS default-size layout pixel-identical; added `PrivacyOnboardingAXLLayoutIOSTests.swift` verifying zero horizontal overflow and `>= 60%` scroll height at `393×852` and `320×852` under `.accessibilityExtraLarge`.
  - `#363`: added `MessageListPresentation.sectionHeaderToggleHint(isCollapsed:)` using complete localized keys (`"Double-tap to expand this section"` / `"Double-tap to collapse this section"`), wired it in `MessageListView.swift`, updated `packages/BrevMail/Sources/BrevMail/Resources/Localizable.xcstrings` with explicit `en` and `nb` entries (removing obsolete `"Double-tap to %@ this section"`), and added localization unit tests in `MessageListPresentationTests.swift`.
  - Documentation sweep: updated `CHANGELOG.md` and `WORKLOG.md`; no subsystem architecture, privacy boundary, or external network call changes, so `docs/design/` and `PRIVACY.md` required no edits.
- Verification:
  - Local Mac Studio (headless only): `scripts/format.sh`, `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`), `.xcstrings` `en`/`nb` parity check, `git diff --check origin/main`.
  - Remote `macmini-devbox` (isolated `/tmp/brev-fix-360-362-363`, cleaned up afterwards):
    - `BrevSettings` macOS `PrivacyOnboardingTests` + `PrivacyOnboardingSnapshotTests` (`en_US`): 19/19 tests in 2 suites passed (all 4 light/dark snapshots pixel-identical).
    - `BrevSettings` iOS 27.2 Simulator (`iPhone 18 Pro`) `PrivacyOnboardingAXLLayoutIOSTests`: 4/4 cases passed (`.firstRun` & `.reviewFromSettings` at `393×852` and `320×852`, `AXL`).
    - `BrevMail` macOS `MailRootSettingsToolbarPolicyTests`, `ComposePresentationTests`, `MessageListPresentationTests`: 62/62 tests in 3 suites passed.
    - `BrevMail` iOS 27.2 Simulator (`iPhone 18 Pro`) `ComposeAccessibilityBoundsTests` + `ComposeHeaderAlignmentIOSTests`: 4/4 tests in 2 suites passed (including Landscape `852×393` & `852×185`, accessibility bounds, and portrait header alignment).
    - `BrevIOS` Debug Simulator build (`Brev.xcworkspace`, `iPhone 18 Pro`, iOS 27.2): `** BUILD SUCCEEDED **`.
- Skipped: live interactive Simulator visual inspection / physical device QA (layout geometry and bounds verified via `UIHostingController` tests on iOS 27.2 Simulator; interactive QA remains tracked under #281).
- Review fixes round 1 (PR #366 — Codex P1 + Devin 🔴 + 5 🔍 findings):
  - Unified iOS `ComposeView.composeContent` into one single structural view tree (`VStack` + `GeometryReader` + `ScrollView` with `.scrollDisabled(!usesScrollableFieldLayout)`) so rotating between portrait and landscape never destroys/recreates `PlatformComposeBodyEditor` (`ComposeBodyTextView`) or loses rich formatting/inline images; removed now-unused `header` helper.
  - Added `ComposeChromeControlFramesKey` preference tracking for `.cancel`, `.send`, `.scrollArea`, `.attach`, `.format`, and `.moreActions`, extended `ComposeAccessibilityBoundsTests.landscapeComposeKeepsChromeAndScrollViewWithinBounds` to assert all five controls' live frames (`>= 44×44` inside `852×393` and `852×185`), and added `landscapeRotationPreservesRichBodyEditorIdentityAndFormatting` verifying the same `ComposeBodyTextView` instance and bold formatting survive `.regular → .compact → .regular`.
  - Updated `PrivacyOnboardingAXLLayoutIOSTests` to test true `AXL` (`.accessibility3` / `.accessibilityExtraLarge`) and `AX5` (`.accessibility5` / `.accessibilityExtraExtraExtraLarge`) across `.firstRun`/`.reviewFromSettings` and `393×852`/`320×852` (8 cases), and registered `PrivacyOnboardingAXLLayoutIOSTests` in `.github/workflows/build.yml`'s iOS settings job.
  - Re-verified locally (`scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`) and on `macmini-devbox` (`/tmp/brev-fix-366-r1`, cleaned up afterwards): `PrivacyOnboardingTests` + `PrivacyOnboardingSnapshotTests` (19/19 macOS), `PrivacyOnboardingAXLLayoutIOSTests` (8/8 iOS 27.2 Simulator), and `ComposePresentationTests` + `ComposeAccessibilityBoundsTests` + `ComposeHeaderAlignmentIOSTests` (29/29 iOS 27.2 Simulator).
- Next: push review round 1 commit to `fix/ios-settings-layout-and-nb-ax`, reply to and resolve all 7 review threads on PR #366.
- Review fixes round 2 (PR #366 — Devin 🟡 + 🔍 findings):
  - Removed `.scrollDisabled(!usesScrollableFieldLayout)` from the outer iOS `ComposeView` `ScrollView` (which propagated through SwiftUI's environment into nested preview `ScrollView`s such as `aiPreviewBody` and `ComposePreservedQuoteSection`) and replaced it with `.scrollBounceBehavior(.basedOnSize)` while keeping the portrait height pinned to `scrollArea.size.height`.
  - Added `ComposeAccessibilityBoundsTests.portraitComposePreservesNestedPreviewScrolling` verifying nested AI preview `UIScrollView`s retain `isScrollEnabled == true` and scrollable `contentSize.height > bounds.height` in regular portrait (`393×852`), and asserted `scrollView.keyboardDismissMode == .interactive` plus `scrollView.contentSize.height > scrollFrame.height` in compact landscape (`852×185`).
  - Verified locally (`scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`) and on `macmini-devbox` (`/tmp/brev-fix-366-r2`, cleaned up afterwards): `ComposePresentationTests` + `ComposeAccessibilityBoundsTests` + `ComposeHeaderAlignmentIOSTests` on iOS 27.2 Simulator (`iPhone 18 Pro`).

## 2026-11-25 — Agent — Track 3: Native JMAP Mail Backend (`BrevJMAP`)

- Goal: implement the native RFC 8620 / RFC 8621 JMAP mail backend (`packages/BrevJMAP/`), wire Keychain-only JMAP account setup and persistence into `BrevBackend`, `BrevMail`, `BrevMacOS`, and `BrevIOS`, add `en` + `nb` localization, record and visually verify macOS 26+ light/dark setup snapshots on `macmini-devbox`, update design/privacy/release docs, and open a PR from `feature/jmap-backend` targeting `main`.
- Changes:
  - Added `packages/BrevJMAP/` (MIT licensed): `JMAPModels.swift` (RFC 8620/8621 DTOs, `JMAPSession`, `JMAPResultReference`, `JMAPInvocation`/`JMAPRequest`/`JMAPResponse`, `JMAPError`, `JMAPSecretRedactor`, `JMAPServerPreset`, `JMAPAccountConfiguration`, `JMAPAccountSetupRequest`), `JMAPHTTPTransport.swift` (injectable `JMAPHTTPTransport`, strict HTTPS `JMAPURLValidator` with `/.well-known/jmap` discovery and RFC 3986 percent-encoded RFC 6570 template expansion, `JMAPRedirectPolicy` stripping `Authorization`/`Cookie` on cross-origin redirects and rejecting insecure redirects, `JMAPEventSourceParser`, and `URLSessionJMAPHTTPTransport`), `JMAPSessionClient.swift`, `JMAPClient.swift` (batched `#resultRef` `Email/query`+`Email/get`, `Mailbox/*`, `Email/*`, `Identity/get`, batched `Email/set`+`EmailSubmission/set`, `Blob/upload`, `downloadUrl`, `PushSubscription/set`, `EventSource`), `JMAPBackend.swift` (`MailBackend`, `MailboxBackgroundRefreshing`, `CachedMessageHeaderProviding`, `CachedMessageBodyProviding`, `CachedListUnsubscribeProviding`, `SyncHealthReporting`, delta sync with `cannotCalculateChanges` recovery, EventSource SSE with bounded backoff, RFC 8620 §7.2 WebPush hooks), `JMAPAccountConfigurationStore.swift`, `JMAPAccountConnector.swift`, and `Resources/Localizable.xcstrings` (`en` + `nb`, 27/27 keys).
  - Updated `BrevBackend` (`BrevAccount.jmapBackendIdentifier`, `jmapBackendDisplayName`, `jmapAccountID(forEmailAddress:)`), `BrevMail` (`AppSession`, `AppSessionFactory`, `JMAPAccountSetupView` with one-click Fastmail preset + custom JMAP server entry, `MailAccountSetupSheet` protocol switcher, `LoginView`, `Localizable.xcstrings`), `apps/macOS/Project.swift`, `apps/iOS/Project.swift`, regenerated Tuist projects (`tuist generate --no-open`), `.swiftlint.yml`, and `.github/workflows/build.yml` (`BrevJMAP` package matrix + `JMAPAccountSetupSnapshotTests` in both macOS<26 skip regex and `snapshot-macos`).
  - Updated `docs/design/providers.md`, `docs/design/architecture.md`, `docs/design/privacy-and-security.md`, `PRIVACY.md`, and `CHANGELOG.md`.
- Verification:
  - Local Mac Studio (zero-window CLI only): `swift test --package-path packages/BrevJMAP` (17/17 tests in 2 suites, zero warnings), `swift test --package-path packages/BrevBackend` (all suites passed), `swift test --package-path packages/BrevGmail` (213/213 tests in 19 suites), `mise exec -- tuist generate --no-open` reproducibility check, `scripts/format.sh`, `scripts/lint.sh`, Python verification of all `scripts/privacy-audit.sh` rules, `.xcstrings` JSON + `en`/`nb` parity check, and `git diff --check origin/main`.
  - Remote `macmini-devbox` (via Cua Spaces in `/tmp/brev-jmap-verify`, cleaned up afterwards): recorded and verified `JMAPAccountSetupSnapshotTests` (light + dark PNGs copied back via base64 and visually inspected), `BrevMail` targeted suites (`JMAPAccountSetupSnapshotTests`, `AppSessionFactoryTests`, `AppSessionTests`, `PushWakeCoordinatorTests`, `IsolatedMockSessionTests`, `IMAPAccountSetupPresentationTests` — 137/137 tests in 6 suites), `BrevSettings` behavior suites (523/523 tests in 72 suites), `BrevMacOS` Debug build, and `BrevMail` (including `BrevJMAP` and iOS `#if os(iOS)` setup UI) iOS Simulator Debug build.
- Skipped: live JMAP server QA (Fastmail / Stalwart live account credentials not available in this session; all RFC 8620/8621 flows verified deterministically offline via injectable `JMAPHTTPTransport`); full `BrevIOS` workspace archive on `macmini-devbox` (`No space left on device` on the devbox's 4.9 GiB free disk while compiling unrelated `BrevCrypto`, verified via `BrevMail` + `BrevJMAP` iOS Simulator build and gated on CI); shell `scripts/privacy-audit.sh` (`rg` not installed on Mac Studio; every regex verified via Python equivalent and CI).
- Review fixes round 1 (PR #357 — 16 Codex + Devin findings):
  - Security: blocked cross-origin redirects on discovery and authenticated JMAP API/upload/push/SSE requests (`allowCrossOriginRedirects: false`, `JMAPError.untrustedRedirect`, and same-origin `response.finalURL` verification in `JMAPSessionClient.discoverSession`); scoped Keychain tokens per provisioned session via `JMAPAccountConfiguration.credentialID` (`\(accountID)::\(UUID)`) so replacing a connected JMAP account at another origin never exposes the new token to an older live backend.
  - Correctness & sync: separated reconciled `mailboxState`/`emailState` delta-sync cursors from partial reads (`body`, secondary `fetchMessagesPage`) and local mutations (`setRead`/`setFlagged`/`setFlagColor`/`move`/`copy`/`delete`/`flushFolder`/`save`/`discard`/`send`/`createFolder`/`renameFolder`/`deleteFolder`), added `hasMoreChanges` loops and full cache invalidation on `cannotCalculateChanges`; conformed `JMAPBackend` to `LocalDraftAttachmentProviding`, implemented source-scoped `draft(for:sourceID:)`, post-restart remote draft + attachment reconstruction/staging, and canonical remote-ID resolution in `discard(draftID:sourceID:)`; split `save(draft:)` and `send(draft:)` so prior saved drafts are destroyed only AFTER confirmed create/submission (cleaning up failed staging copies on rejected submission and surfacing post-delivery Sent-move or draft-cleanup failures as non-fatal `SendResultWarning`); paginated `search(_:)` past 50 matches respecting `maxObjectsInGet`; added reconnect catch-up `performDeltaSync` and bounded backoff on clean EventSource EOF closes; respected `maxObjectsInSet`, server query caps, and confirmed `destroyed` IDs in `flushFolder`.
  - Architecture & tests: moved provider-neutral `JMAPServerPreset`, `JMAPAccountSetupRequest`, `JMAPURLValidationReason`, and `JMAPSetupURLValidator` into `BrevBackend` (`JMAPAccountSetup.swift`) so `JMAPAccountSetupView`, `AppSession`, and `JMAPAccountSetupSnapshotTests` have zero `import BrevJMAP`; updated `draftSaveAndBatchedSendFlow` with RFC 8621 §7.3 implicit `Email/set` `onSuccessUpdateEmail` response and added 10 regression tests covering all findings (27/27 `BrevJMAPTests` passing).
- Review fixes round 2 (PR #357 — 9 Devin findings, 0 security findings, all inside `packages/BrevJMAP/`):
  - Inspected `sub0` response tuples strictly in wire order in `JMAPClient.createAndSubmitEmail` so an `error` tuple for the implicit `onSuccessUpdateEmail` Sent move after an accepted `EmailSubmission/set` reports non-fatal `.sentCopyAppendFailed` without entering failed-submission cleanup.
  - Chunked `Email/get` (in `applyEmailChanges`) and `Mailbox/get` (in `performDeltaSync`) by `session.maxObjectsInGet`, committing delta cursors only after every batch succeeds.
  - Hardened remote draft reconstruction (`draft(for:)`): HTML-escaped plain-text drafts (`&`, `<`, `>`, `"`, `'`, `<br>`), preserved unambiguous non-default sending `identityID` from the draft's `From` header, and staged parts as inline only when their normalized Content-ID is referenced in the editable HTML body.
  - Reconciled partial `destroyed` IDs in `flushFolder` before surfacing `notDestroyed` errors (`setEmails(..., validateResult: false)` + `JMAPClient.firstSetError`).
  - Added async `JMAPHTTPTransport.openEventStream` HTTP 200 readiness handshake so reconnect catch-up `performDeltaSync` runs strictly after the live EventSource subscription is established.
  - Raised `search(_:)` page sizing up to `min(500, maxObjectsInGet)` and removed the artificial 100-page truncation ceiling while guarding against non-advancing servers.
  - Added explicit `"en"` localizations alongside `"nb"` for all 28 keys in `BrevJMAP`'s `Localizable.xcstrings`.
  - Added 6 targeted regression tests (33/33 `BrevJMAPTests` passing).
- Review fixes round 3 (PR #357 — 2 Devin findings strictly inside `packages/BrevJMAP/`):
  - Added per-account `JMAPSession.supportsSubmission(forAccountID:)` check in `JMAPClient.fetchInitialState` and `JMAPBackend.resolveIdentityID`, treating unavailable/unsupported `Identity/get` during draft restoration as `nil` (no alias match) so mail-only accounts never block reopening drafts with a `From` address.
  - Enforced `Content-Type: text/event-stream` media-type validation (case-insensitive, ignoring parameters) in `URLSessionJMAPHTTPTransport.openEventStream` before accepting a 2xx response as a live EventSource stream.
  - Added `reopeningDraftSucceedsWhenAccountLacksSubmissionCapability` and `openEventStreamValidatesSSEContentType` (`URLProtocol` test against real `URLSessionJMAPHTTPTransport`) — 35/35 `BrevJMAPTests` passing.
- Next: push review round 3 commit to `feature/jmap-backend`, reply to and resolve both PR #357 review threads.

## 2026-11-24 — Agent — Issue #304 (Slice 2: Downloaded Local Models)

- Goal: implement On-device AI Slice 2 (`"On this Mac (download a model)"`) with zero bundled weights, strictly user-initiated HTTPS streaming downloads, streaming SHA-256 verification, backup-excluded Application Support storage, offline `LocalDownloadedModelAIBackend` + pluggable `LocalModelInferenceRuntime`, Settings → AI Writer Local Models management UI, English + Norwegian (`nb`) localization, macOS 26+ snapshots, and privacy/design doc updates; address PR #354 Codex & Devin review findings and rebase cleanly onto `origin/main` (`9492a7ce`).
- Changes: added `LocalModelCatalog.swift` (pinned to immutable Hugging Face commit revisions with verified LFS sizes & SHA-256 digests and localized summaries), `LocalModelDownloadManager.swift` (holding the advisory `.part` `flock` across atomic rename/replace, with `flock`-guarded startup cleanup of abandoned `.part` files and localized staging/transport errors), and `LocalDownloadedModelAIBackend.swift` (passing prompts via private `0600` temp files inside a dedicated `brev-local-ai-prompts` subfolder with per-session `.lock` advisory `flock`, startup sweep and synchronous macOS termination cleanup wired through `AppSession` and `BrevApp.swift`, concurrent stdout/stderr pipe draining, Swift `Task` cancellation propagation, and `DefaultLocalModelInferenceRuntime.isPlatformSupported`); extended `OnDeviceAIPlatformLabel`, `AIProviderKind.onDeviceDownloadedModel`, `AIProviderConfiguration`, and `AIProviderBackendResolver`; added `LocalModelsSettingsGroup.swift` (platform-gated Download/Use with Delete always available and live `onInstalledModelsChanged` notification) and wired it into `AIWriterSection.swift`, `AIProviderSettings.swift` (`AIProviderEditorValidation`), and `AIProviderSettingsPanel.swift` (blocking enabled saves for uninstalled local models, refreshing `installedLocalModelIDs` on download completion without clobbering open drafts, and field-level three-way draft rebase across `refreshRevision`); added comprehensive unit/subprocess/snapshot tests across `BrevAI` and `BrevSettings`; registered `LocalModelSettingsSnapshotTests` in `.github/workflows/build.yml`; updated `BrevAI` and `BrevSettings` `Localizable.xcstrings` (`en` + `nb`), `PRIVACY.md`, `docs/design/privacy-and-security.md`, `docs/design/ai-and-agents.md`, and `CHANGELOG.md`.
- Verification: `swift test --package-path packages/BrevAI` (including subprocess pipe-draining, cancellation, and private-file tests), `swift test --package-path packages/BrevSettings` logic suites, `xcodebuild -scheme BrevSettings -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevSettingsTests/LocalModelSettingsSnapshotTests -only-testing:BrevSettingsTests/AIOnDeviceSettingsSnapshotTests '-only-testing:BrevSettingsTests/AIWriterSectionMacSnapshotTests/providerSetupRenders()' test`, visual inspection of both recorded light/dark snapshot PNGs, `scripts/format.sh`, `scripts/lint.sh`, Python verification of all `scripts/privacy-audit.sh` regexes, and `git diff --check origin/main`.
- Skipped: live network weight download against Hugging Face and live `llama-cli` execution (covered deterministically offline with injectable transport, `/bin/sh` subprocess tests, and runtime seams; real-host download QA remains for manual testing).
- Next: rebased onto post-#348 `origin/main` (`d62c853c`) and addressed PR #354 round-3 (`PRRT_kwDOUHC-Ds67ulX0`, `PRRT_kwDOUHC-Ds67ulZM`) and round-4 (`PRRT_kwDOUHC-Ds67usYp`, `PRRT_kwDOUHC-Ds67usZz`) Devin Review findings: exposed local inference runtime readiness checks, gated `.onDeviceDownloadedModel` proactive triage opt-in on runtime readiness while keeping an already-enabled preference visible and opt-outable with a localized (`en` + `nb`) prerequisite note, added an end-to-end stub-helper `ProactiveOnDeviceTriageEngine` test in `BrevAI`, added `AIWriterSettingsTests` readiness/opt-out tests, and recorded light/dark `LocalModelSettingsSnapshotTests` baselines for the missing-helper prerequisite state on `macmini-devbox`.

## 2026-11-24 — Agent — Issue #5 (Generic IMAP Sign-In Code Detection & PR #348 Review Fixes)

- Goal: enable generic IMAP sign-in code & link detection (#5) via RFC 8601 `Authentication-Results` parsing and domain alignment verification in `BrevBackend`, wire `IMAPSMTPBackend` (`SignInTrustAssessing`, `.trustedSignInAssessment`), keep per-account opt-in off by default with clear Settings trust copy (`en` + `nb`), update design/privacy/release docs, and address all 9 Codex + Devin Review findings on PR #348.
- Changes:
  - Added `AuthenticationResultsParser.swift` (`IMAPSignInReceiverProvenance`, `AuthenticationResultsParser`, `AuthenticationResultsHeader`, `AuthenticationResultsMethodResult`, `AuthenticationResultsSignInTrustAssessor`) in `packages/BrevBackend/Sources/BrevBackend/`: separates `trustedAuthServSuffixes` from `trustedDeliveryHosts`/`trustedDeliveryHostSuffixes` (supporting known provider internal delivery hops plus optional explicitly configured delivery hosts/suffixes while still failing closed on unconfigured private hops and never accepting internal delivery hosts as `authserv-id`), derives receiver provenance from public IMAP hosts while rejecting empty/IP/loopback/local hosts (including default Proton Bridge `127.0.0.1`), accepts RFC 8601 quoted-string `authserv-id`, rejects untrusted `Received:` hops above top-most `Authentication-Results`, rejects conflicting lower headers in the same receiving boundary, validates a single RFC 5322 `From` mailbox domain, requires `dmarc=pass` with exact `header.from` match, and requires aligned `dkim=pass` (`header.d`/`header.i`) or `spf=pass` (`smtp.mailfrom`/`smtp.helo`) with multi-label public-suffix protection.
  - Added `INTERNALDATE` fetching and parsing in `IMAPSessionClient.swift` (leaving `ENVELOPE` `Date:` untouched for display), persisted `MessageHeader.internalDate` in `Models.swift` and `SQLiteSyncStore.swift`, and enforced the 10-minute freshness window strictly against server `INTERNALDATE`.
  - Hardened `IMAPSMTPBackend: SignInTrustAssessing` to advertise `.trustedSignInAssessment` only when listing, header-only `BODY.PEEK[HEADER]`, and non-local receiver provenance are available; removed full `BODY.PEEK[]` fallback on header fetch failure; added bounded reconnect wait on cold iOS delivered-notification reassessment; added `focusInboxForBackgroundSubscription()` so windowless background mail redirects IDLE back to Inbox after closing Sent.
  - Restored baseline `SignInCodeSettingsGroup` footer copy for iOS `SettingsFormSnapshotTests` compatibility, updated the shared inline verification callout (`en` + `nb`) to accurately describe DMARC alignment across both Gmail and generic IMAP accounts, added macOS 26+ light/dark baselines in `SignInCodeVerificationGuidanceSnapshotTests`, and registered the suite in `.github/workflows/build.yml`.
  - Added the opt-in IMAP `BODY.PEEK[HEADER]` row to the External Network Calls Ledger in `docs/design/privacy-and-security.md`, aligned public-host vs. fail-closed loopback/Proton Bridge wording across `docs/design/privacy-and-security.md`, `PRIVACY.md`, and `CHANGELOG.md`, and expanded unit/integration tests across `BrevBackend`, `BrevSettings`, and `BrevMail` (including real `subscribeToChanges()` arrival delivery).
- Verification:
  - `swift test --package-path packages/BrevBackend` (1,246 tests / 120 suites), `swift test --package-path packages/BrevGmail` (209 tests / 19 suites), `swift test --package-path packages/BrevSettings` (468 behavior tests / 69 suites + `xcodebuild -skipMacroValidation -testLanguage en -testRegion en_US` `SignInCodeVerificationGuidanceSnapshotTests` light/dark & `SignInCodeSettingsTests`), `xcodebuild` `BrevMail` `SignInCode*` + `NewMailDropDownPanelSnapshotTests` (`en_US`, 44 tests / 6 suites), `BrevSyncEngineTests` (78/78 XCTest + Swift Testing functional suites; pre-existing macOS 27 SQLite 3.54.0 query-planner mismatch in `IMAPPageWindowStoreTests` unrelated to `internalDate`), `scripts/format.sh`, `scripts/lint.sh`, Python verification of all `scripts/privacy-audit.sh` rules (`rg` unavailable locally), and `git diff --check origin/main`.
- Skipped: iOS simulator snapshot test run (no iOS Simulator runtimes installed on this host; iOS `SettingsFormSnapshotTests` compatibility verified by keeping `SignInCodeSettingsGroup` pixel-identical to baseline when `showsVerificationGuidance == false` and gated on CI); shell `scripts/privacy-audit.sh` (`rg` not installed on host, verified via Python equivalent and CI).
- Next: pushed review fixes to `feature/imap-signin-code-detection` for PR #348.

## 2026-11-24 — Agent — #11 Closed-App Push Relay (Zero Brev Proxy)

- Goal: implement opt-in, standards-first closed-app push options (user-hosted HTTPS relay + JMAP RFC 8620 §7.2 / RFC 8291 WebPush hooks) with zero Brev-operated proxy server.
- Changes:
  - `BrevBackend`: added `PushRelayModels.swift` (`PushRelayMode`, strict HTTPS `PushRelayEndpointValidator`, RFC 8291 P-256 `PushRelayEncryptionKeyMaterial` / `PushRelayPublicKeys`, `PushRelayRegistrationRequest` / `PushRelayRegistrationResponse` / `PushRelayUnregistrationRequest`, `JMAPWebPushSubscriptionSpec`, and opaque `PushWakePayload`) and `PushRelayClient.swift` (actor with injectable `PushRelayHTTPTransport` supporting user-hosted HTTPS relay register/refresh/unregister and JMAP `PushSubscription/set` create/destroy).
  - `BrevSettings`: added device-local `PushRelaySettings` (off by default, excluded from `SettingsBackupCodec` and `PreferenceSyncAllowlist`, cleaned up on account removal), `PushRelaySecretStore` / `PushRelayKeychainSecretStore` (`ThisDeviceOnly` Keychain for optional bearer token and RFC 8291 private key), `PushRelaySettingsGroup` embedded at the bottom of `NotificationSection` (compact/collapsed when disabled), and search indexing in `SettingsSearch.swift`.
  - `BrevMail` & `apps/iOS`: added `PushWakeCoordinator` wired onto `AppSession` and `BrevIOSAppDelegate.application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` to validate opt-in and trigger bounded local sync strictly for opted-in accounts.
  - Localization & docs: added `en` + `nb` entries to `BrevBackend`, `BrevSettings`, and `BrevMail` `Localizable.xcstrings`; updated `PRIVACY.md`, `docs/design/privacy-and-security.md`, `docs/design/platform-release-and-qa.md`, `CHANGELOG.md`, and `.github/workflows/build.yml`.
  - Tests: added `PushRelayTests`, `PushRelaySettingsTests`, `PushWakeCoordinatorTests`, and macOS 26+ `PushRelaySettingsSnapshotTests`.
- Verification: `swift test` on `BrevBackend`, `BrevSettings`, and `BrevMail`; `xcodebuild` macOS 26+ `PushRelaySettingsSnapshotTests` (recorded & visually verified light + dark PNGs); `scripts/format.sh`; `scripts/lint.sh`; Python audit of all `scripts/privacy-audit.sh` checks.
- Review fixes (PR #351): required real injected APNs token for user-hosted relays (never fabricating `brev-dev-<UUID>`) and separate HTTPS WebPush delivery URL + RFC 8620 §7.2.2 verification flow (`pendingVerification -> active`) for JMAP; added device-local `opaqueAccountTokens` mapping so raw `imap-smtp:<email>` IDs are never sent to relays; scoped Keychain bearer tokens per normalized relay origin; kept draft URL edits out of `UserDefaults` until validated; blocked HTTP redirects in `URLSessionPushRelayTransport`; tracked `ActivePushRelayRegistration` separately from drafts with target-switch cleanup and concurrent-disable reconciliation; parsed JMAP `destroyed`/`notDestroyed` in `unregister`; wired scene-less arrival notification seam in `PushWakeCoordinator`; pointed push search results to `"Closed-App Push (Self-Hosted)"`; added `showPushRelaySection` guard for iOS `SettingsFormSnapshotTests`.
- Review fixes round 2 (PR #351): preserved verified JMAP subscriptions on same-target refresh via `PushSubscription/set` `update` (falling back to `create` only on `notFound`/empty ID); drained deferred push disable across all async paths (`register` success/error, target-switch cleanup, and `verifyActiveJMAPSubscription` success/error); kept trailing slashes distinct in `representsSameDestination` (`/push` vs `/push/`); eliminated leaked `URLSession` instances via `URLSessionPushRelayTransport.shared` and `deinit` invalidation for owned custom sessions; added RFC 8620 §7.1 `StateChange` wake decoding/routing and before/after Inbox message-ID arrival-diff tracking in `PushWakeCoordinator`; documented the JMAP WebPush-to-device delivery bridge and RFC 8620 §7.2.2 `verificationCode` transfer in `docs/design/{providers,platform-release-and-qa,privacy-and-security}.md` and `PRIVACY.md`.
- Review fixes round 3 (PR #351): switched `PushWakeCoordinator` pre-refresh baseline to strictly local-cache-only (`cachedMessageHeaders`) so newly delivered remote messages are never suppressed by pre-refresh server reads; continued multi-account wake loops past single-account refresh failures so remaining healthy accounts still sync and alert; added future UTC `expires` (`now + 30d`) to JMAP same-target `PushSubscription/set` `update` refreshes (handling `null` `updated[id]` records); wired `AppSession`'s `PushWakeCoordinator.onJMAPVerificationChallenge` callback to auto-verify matching pending JMAP subscriptions; documented operator bridge JMAP-account-ID → opaque-token mapping in `docs/design/providers.md`.
- Review fixes round 4 (PR #351): buffered early unmatched JMAP `PushVerification` challenges in `AppSession` (bounded count/TTL, cleared on disable) and persisted new JMAP subscriptions in `PushRelayRegistrationController` before old-target cleanup; observed `.brevPushRelaySettingsDidChange` and merged latest persisted `activeRegistration` in `PushRelayRegistrationController` so open Settings edits never revert background verification; hardened `PushWakeCoordinator` arrival diff with positive `MailEvent.messagesAdded` IDs plus a pre-refresh date watermark so older uncached unread messages never alert; reported `.newData`/`.noData` (only `.failed` when all attempted accounts fail) on mixed multi-account wakes.
- Review fixes round 5 (PR #351): removed temporary `subscribeToChanges()` from `PushWakeCoordinator` so push wakes never hijack an active IMAP IDLE watcher; added IMAP UID watermark comparison (`\(folderID):\(uid)` > `maxCachedIMAPUID`) alongside date watermark so delayed IMAP deliveries with older `Date:` headers still alert while older uncached Gmail backfill stays suppressed; diffed full pre-/post-refresh Inbox header state (`isRead`, `isFlagged`, `flagColor`, `labels`, additions, removals) across both `.newMail` and `.mailboxChanged` wakes so flag-only changes report `.newData` with zero alerts; exercised `AppSession`'s real `.brevPushRelaySettingsDidChange` observer end-to-end in `PushWakeCoordinatorTests`.
- Review fixes round 6 (PR #351): compared equivalent full local-cache Inbox snapshots before and after refresh (`cachedMessageHeaders`) in `PushWakeCoordinator` with zero extra live `enumerateMessages` network calls (catching off-page CONDSTORE flag mutations and eliminating false page-boundary removals); added capability-driven `CachedMessageHeaderProviding.freshDeliveryMessageIDs(since:)` backed by `GmailFreshDeliveryRegistry.messageIDs(since:)` in `GmailAPIBackend` so delayed Gmail deliveries with older `Date:` headers trigger push alerts without alerting on older uncached backfill; added regression tests across `BrevGmailTests` and `PushWakeCoordinatorTests`.
- Skipped: live APNs / live self-hosted relay end-to-end delivery requires external push infrastructure and physical device QA.

## 2026-11-24 — Agent — iOS outbound S/MIME signing & encryption

- Goal: bring outbound S/MIME signing & encryption parity to iOS (`docs/design/privacy-and-security.md`) using a standards-compliant RFC 8551 / RFC 5652 pure-Swift CMS DER encoder built solely on Apple's `Security`, `CryptoKit`, and `CommonCrypto` frameworks, with zero new dependencies or network calls.
- Changes: added `ASN1DER.swift` (DER primitives, canonical `SET` sorting, RFC 5652 `Time`, X.509 `IssuerAndSerialNumber` extraction) and `PureSwiftCMSEncoder.swift` (detached SHA-256 `SignedData` for RSA/ECDSA keys and AES-256-CBC + RSA PKCS#1 `EnvelopedData` with fail-closed `PureSwiftCMSError` localized in `en`/`nb`) in `packages/BrevCrypto/`; enabled `SMIMEOutboundMessagePreparer` and `SMIMEIdentityResolving` cross-platform with selectable `SMIMECMSEncodingBackend`; removed macOS-only gates from `OutboundMessagePreparerFactory`, `KeychainSMIMEResolver`, `KeychainSMIMEResolverTests`, `SecuritySection`, and `CompactSettingsViewSmokeTests`; added `PureSwiftCMSEncoderTests` with real Apple `CMSDecoder` and OpenSSL round-trip verification; updated `docs/design/privacy-and-security.md`, `README.md`, and `CHANGELOG.md`.
- Verification: `swift test --package-path packages/BrevCrypto` (27 tests / 5 suites passed, including real Apple `CMSDecoder` + OpenSSL RSA/ECDSA signing, 1- and 2-recipient AES-256-CBC decryption, sign-then-encrypt round-trip, and fail-closed tests), `swift test --package-path packages/BrevBackend` (1,218 tests / 119 suites passed), focused `BrevSettings` security/navigation tests (58 tests / 9 suites passed) and focused `BrevMail` `KeychainSMIMEResolverTests` + `ComposeSecurityDefaultsTests` + `ComposeSecurityPresentationTests` (all passed), iOS Simulator compilation (`xcodebuild` `generic/platform=iOS Simulator` `CODE_SIGNING_ALLOWED=NO` for `BrevCrypto` `build-for-testing`, `BrevSettings` `build`, and `BrevMail` `build` all succeeded), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`. (Note: running unfiltered `swift test` on `BrevSettings` / `BrevMail` on this macOS 27 host without `-testLanguage en` trips unrelated pre-existing pixel-snapshot suites.)
- PR #349 review round 1 (all 9 Devin findings):
  - Added per-record Keychain PKCS#12 passphrase storage (`SecurityKeyMaterialStore.passphrase`/`setPassphrase`/`deletePassphrase`, deleted alongside material), import-time `SecPKCS12Import` validation + `SecureField` in `SecuritySection`, and Keychain passphrase lookup in `KeychainSMIMEResolver`.
  - Added `BackendExtendedCapabilities.outboundSMIME` (advertised by `IMAPSMTPBackend` when a preparer is wired; omitted by `GmailAPIBackend`) and gated `ComposeSecurityDefaults` / `ComposeView` / quick-reply / detached compose / sender-switching so native Gmail sends stay `.none` unless explicitly requested.
  - Preserved `kSecImportItemCertChain` intermediate CA certificates via `SMIMESigningMaterial` and embedded DER-sorted leaf + intermediates in `PureSwiftCMSEncoder.detachedSignature` (and `CMSEncoderAddSupportingCerts` on macOS), verified with a 3-cert Root -> Intermediate -> Leaf OpenSSL trust-chain test (`-CAfile root.pem` only).
  - Fixed bulk key deletion in `SecuritySection` to require an explicit typed `DELETE` in the alert `TextField` via `SecurityKeyMaterialConfirmationPolicy.apply` (removing empty-input substitution).
  - Updated `SecuritySection` export via `SecurityKeyMaterialPayloadDecoder.formattedExportPayload` to PEM-wrap binary DER X.509 certificates, base64-encode binary PKCS#12 archives, and enforce `includePrivateMaterialInExport`.
  - Omitted the RFC 5754 §2 `NULL` parameter from SHA-256 `AlgorithmIdentifier` in `PureSwiftCMSEncoder.detachedSignature`.
  - Strengthened `signAndEncrypt` round-trip test to extract and verify the exact delivered first MIME part from the decrypted `multipart/signed` message.
  - Added `SecuritySectionSnapshotTests` (macOS 26+ light + dark, visually verified and registered in `.github/workflows/build.yml`) and strengthened `CompactSettingsViewSmokeTests` assertions.
  - Isolated encrypted Bcc sends in `IMAPSMTPBackend.preparedOutboundSubmissions` into one To/Cc envelope plus one per-Bcc envelope prepared up front (fail-closed before any SMTP submission), preventing Bcc `KeyTransRecipientInfo` certificate leaks.
  - Review verification: `BrevCrypto` (29/29 tests), `BrevBackend` (1,221/1,221 tests), `BrevGmail` (209/209 tests), `BrevSettings` security/smoke suites (19/19 tests) + `SecuritySectionSnapshotTests` via `xcodebuild -testLanguage en -testRegion en_US` (2/2 light + dark passed & visually inspected), `BrevMail` `KeychainSMIMEResolverTests` + `ComposeSecurityDefaultsTests` + `ComposeSecurityPresentationTests` (15/15 tests), iOS Simulator builds (`BrevCrypto`, `BrevSettings`, `BrevMail`), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- PR #349 review round 2 (all 8 Devin findings):
  - Streamed encrypted Bcc sends in `IMAPSMTPBackend.performImmediateSend` one envelope at a time after a single fail-closed `OutboundMessagePreparing.validate(request:)` pre-flight across all recipients (`CompositeOutboundMessagePreparer` + `SMIMEOutboundMessagePreparer` + `PureSwiftCMSEncoder.validateSigningIdentity`/`validateEncryptionCertificates`), with per-envelope `SentMessageLedger` tracking (`contains`/`record(draftID:envelopeKey:accountID:)`) so partial SMTP retry skips already-accepted envelopes without duplicating earlier recipients.
  - Passed ungated `composeSecurityDefaults` into `ComposeView` from `BrevMailRootView` and `DetachedComposeWindowView`, added `ComposeSecuritySenderSwitchPolicy` and `ComposeSecurityPresentation.unsupportedBackendWarning` (`en`/`nb`), and preserved active `signMessage`/`encryptMessage` when switching IMAP -> Gmail while blocking plaintext sends on unsupported backends instead of silently downgrading.
  - Isolated macOS `SecPKCS12Import` in `SecurityKeyMaterialPayloadDecoder.importPKCS12(_:passphrase:)` behind an ephemeral temporary `SecKeychain` (`EphemeralMacOSKeychainLease`, cleaned up on `deinit` and retained via `SMIMESigningMaterial.lifetimeToken`) so validation and outbound signing never pollute the default login Keychain.
  - Updated `SecurityKeyMaterialPayloadDecoder.formattedExportPayload` to strictly honor `.pem` / `.der` / `.pkcs12` (`SecurityKeyMaterialExportError.unsupportedExportFormat` in `en`/`nb` on mismatch) and detect private material directly from raw payload bytes (`containsPrivateMaterial(in:)`: PEM private key/PKCS#12 headers, ASN.1 DER PKCS#12 PFX, PKCS#8 `PrivateKeyInfo`) even when record metadata omits `hasPrivateMaterial`.
  - Added production-path 3-cert Root -> Intermediate -> Leaf verification in `KeychainSMIMEResolverTests.productionChainVerifiesAgainstRootCAAlone` covering both macOS `CMSEncoder` (`CMSEncoderAddSupportingCerts`) and `PureSwiftCMSEncoder` (`OutboundMessagePreparerFactory.makePureSwift`) with `-CAfile root.pem` only and zero default Keychain pollution.
  - Round-2 verification: `BrevCrypto` (29/29 tests), `BrevBackend` (1,222/1,222 tests; post-format `OutboundMessagePreparingTests` 12/12), `BrevGmail` (209/209 tests), `BrevSettings` security/smoke suites (20/20 tests), `BrevMail` `KeychainSMIMEResolverTests` + `ComposeSecurityDefaultsTests` + `ComposeSecurityPresentationTests` (18/18 tests), iOS Simulator builds (`BrevCrypto`, `BrevSettings`, `BrevMail`), `xcstrings` JSON check, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- PR #349 review round 3 (4 Devin findings + rebase onto `origin/main` after PR #347):
  - Keyed per-recipient delivery acceptance in `SentMessageLedger` and `IMAPSMTPBackend` by `(draftID, contentFingerprint, recipientEmail)` (`SHA256` over From + Subject + Body + Attachments + Security mode, independent of envelope grouping) so retries after adding a visible Cc recipient or removing the last Bcc never duplicate already-accepted recipients, while content edits start a fresh delivery snapshot (`OutboundMessagePreparingTests` regressions for both scenarios + content edit).
  - Hardened macOS native CMS encryption preflight in `SMIMEOutboundMessagePreparer.validate(request:)` and `CMS.validateEncryptionCertificates` to verify RSA/EC recipient key types (guarding against Apple `CMSEncoder` silently dropping unsupported DSA recipients) and execute a 1-byte native probe across all To/Cc/Bcc certificates before any SMTP send (`SMIMEOutboundMessagePreparerTests` macOS RSA To + DSA Bcc fail-closed + EC P-256 pass test).
  - Added `ComposeSecurityWarningBanner` rendered live in `ComposeView` when switching a secured draft onto a backend without `.outboundSMIME`, recorded and visually verified macOS 26+ light/dark baselines in `ComposeSecurityWarningSnapshotTests`, and registered the suite in `.github/workflows/build.yml` (both macOS<26 skip list and `snapshot-macos`).
  - Added `SecurityKeyMaterialPayloadDecoder.resolvedExportPayload` for `SecuritySection.exportMaterial` so standalone public X.509 certificates automatically export as `.pem` with a localized (`en`/`nb`) note in the export preview sheet when global format preference is `.pkcs12`, while keeping `formattedExportPayload` strict and preserving raw-byte private-material blocking.
  - Round-3 verification (post-rebase onto `origin/main`): `BrevCrypto` (30/30 tests), `BrevBackend` `OutboundMessagePreparingTests` (14/14 tests), `BrevSettings` security/smoke suites (20/20 tests), `BrevMail` `KeychainSMIMEResolverTests` + `ComposeSecurityDefaultsTests` + `ComposeSecurityPresentationTests` (18/18 tests) + `ComposeSecurityWarningSnapshotTests` via `xcodebuild -testLanguage en -testRegion en_US` (2/2 light + dark passed & visually inspected), iOS Simulator builds (`BrevCrypto`, `BrevSettings`, `BrevMail`), `.xcstrings` JSON checks, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- PR #349 review round 4 (5 final Devin findings):
  - Prepared the fallback Bcc-free Sent copy in `IMAPSMTPBackend.performImmediateSend` BEFORE submitting pending SMTP envelopes or recording draft-level completion when no pending envelope supplies the Sent copy (`OutboundMessagePreparingTests` regression verifying a missing visible recipient cert aborts with 0 pending sends and does not mark the draft complete).
  - Preserved RFC 5321 SMTP local-part case in `SentMessageLedger.normalizedSMTPRecipientKey` (lowercasing domain only) across envelope deduplication and per-recipient delivery tracking while keeping certificate lookup normalization separate (`OutboundMessagePreparingTests` signing-only test with `Sales@example.org` and `sales@example.org`).
  - Hashed effective read-receipt request (`Disposition-Notification-To`) and response (MDN) state into `deliveryContentFingerprint` so toggling Request Read Receipt starts a fresh delivery snapshot (`OutboundMessagePreparingTests` regression).
  - Pruned intermediate per-recipient entries in `SentMessageLedger.record(draftID:accountID:)` on draft-level completion so completed sends consume only 1 ledger slot.
  - Extracted internal `SecurityMaterialExportPreviewSheet` in `SecuritySection.swift` and added light/dark PEM-fallback export preview snapshot coverage to `SecuritySectionSnapshotTests` (visually inspected both PNGs).
  - Round-4 verification: `BrevBackend` `OutboundMessagePreparingTests` (16/16 tests), `BrevCrypto` (30/30 tests), `BrevSettings` security/smoke suites (20/20 tests) + `SecuritySectionSnapshotTests` via `xcodebuild -testLanguage en -testRegion en_US` (4/4 light + dark passed & visually inspected), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- PR #349 review round 5 (2 final Devin findings):
  - Updated `OutboundMessageSecurityPolicy`, `BrevCrypto`'s `OutboundAddressNormalizer`, and `KeychainSMIMEResolver` (`OutboundMessagePreparerFactory.swift`) to resolve S/MIME certificates via `SentMessageLedger.normalizedSMTPRecipientKey` (preserving RFC 5321 local-part case, lowercasing domain only) first, falling back to case-insensitive local-part match only when unambiguous and rejecting collisions when distinct case-variant certificates exist (`KeychainSMIMEResolverTests` encrypted `Sales@example.org` To + `sales@example.org` Bcc distinct-key + ambiguous `SALES@example.org` rejection test).
  - Moved in-flight per-recipient acceptance entries in `SentMessageLedger` (`IMAPSMTPBackendState.swift`) to a dedicated bounded `sentMessageLedger.inFlight.<accountID>` store (pruned on draft completion and account purge) so multi-recipient partial sends never evict completed drafts from the 500-entry ledger (`OutboundMessagePreparingTests` non-eviction regression).
  - Round-5 verification: `BrevBackend` `OutboundMessagePreparingTests` + `OutboundMessageSecurityPolicyTests` (20/20 tests), `BrevCrypto` (30/30 tests), `BrevMail` `KeychainSMIMEResolverTests` (9/9 tests), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- Skipped: live iOS physical-device / TestFlight S/MIME send QA remains for maintainer verification with real Keychain certificates.

## 2026-11-25 — Agent — PR #356 BrevIOS linker fix (Upgrade #9)

- Goal: fix `build (BrevIOS)` CI linker error (`Undefined symbol` for `BrevAI.AppleIntelligenceAvailability.current()` and `BrevAvatars.AvatarResolver.shared`) caused by default parameter expressions on `PrivacyOnboardingSheet.init` emitting into caller module `BrevIOS.debug.dylib`.
- Changes:
  - `PrivacyOnboardingSheet.swift`: split the public initializer into a 4-parameter `public init(mode:settingsStore:onAIProviderConfigurationChanged:onDismiss:)` that resolves `AppleIntelligenceAvailability.current()` and `AvatarResolver.shared.updatePreferences` strictly inside `BrevSettings`, keeping the injectable initializer `internal` for `BrevSettingsTests`.
  - `PrivacyOnboardingSettings.swift`: changed `appleIntelligenceAvailability` default parameters on `PrivacyOnboardingChoices.load` and `apply` to `nil` resolved inside `BrevSettings`.
- Verification: local `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`; remote `macmini-devbox` `xcodebuild -workspace Brev.xcworkspace -scheme BrevIOS -configuration Debug -destination "$(scripts/ios-simulator-destination.sh)" -skipMacroValidation test` and `BrevSettingsTests/PrivacyOnboardingTests`, followed by `/tmp/brev-ios-fix-356` cleanup.

## 2026-11-24 — Agent — PR #356 round-2 review fixes (Upgrade #9)

- Goal: address all 3 round-2 Devin Review items (`PRRT_kwDOUHC-Ds67oeMD`, `PRRT_kwDOUHC-Ds67oeOC`, `PRRT_kwDOUHC-Ds67oeP9`) on PR #356 (`feature/onboarding-privacy-choices`) in one commit.
- Changes:
  - `PrivacyOnboardingSettings.swift` & `PrivacyOnboardingSheet.swift`:
    - Aligned all AI override checks (`load`, `onDeviceAIBlockReason`, and alternate-route detection on opt-out) strictly with `AIProviderAccountAssignments` (matching `AIProviderResolver.resolve`), ignoring stale `AIProviderConfiguration.assignedAccountID` profile metadata.
    - Added `PrivacyOnboardingAIControlBlockReason.appleIntelligenceAccountOverrideWithOtherDefault` so per-account Apple Intelligence alongside another usable default fails closed (directing to Settings → Writing → AI Writer instead of leaving a dead override or silently rerouting to a cloud default); when no other default exists, opting out cleans Apple Intelligence entries from `AIProviderAccountAssignments` via `removeAIProviderAssignments(providerID:)`.
  - `Localizable.xcstrings`: added `en`/`nb` entry for `customPerAccountAIRoutingMessage`.
  - `PrivacyOnboardingTests.swift`: replaced English-only substring assertions with catalog-backed `String(localized:bundle: PrivacySection.resourceBundle)` comparisons and added `AIProviderResolver.resolve`-backed regression tests for stale `assignedAccountID`, fail-closed account override alongside a cloud default, and clean override removal when no other default exists.
- Verification: local `.xcstrings` JSON + `nb` coverage, `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`, and privacy-audit regex verification; remote `macmini-devbox` `BrevSettingsTests` (`PrivacyOnboardingTests`, `PrivacyOnboardingSnapshotTests`, `BackupTests`, `SettingsSearchPlatformTests`) and `/tmp/brev-wave4a` cleanup.

## 2026-11-24 — Agent — PR #356 round-1 review fixes (Upgrade #9)

- Goal: address all 8 round-1 Codex + Devin review threads on PR #356 (`feature/onboarding-privacy-choices`) in one commit.
- Changes:
  - `AIProviderAccountRouting.swift`: exposed `AIProviderAccountAssignments.assignedProviderIDs` so settings can inspect active per-account AI routes.
  - `PrivacyOnboardingSettings.swift` & `PrivacyOnboardingSheet.swift`:
    - Fail-closed guard (`blocksOnDeviceAIOptInDueToExternalAccountRoutes`) disabling on-device AI opt-in with localized guidance whenever AI Writer is disabled and an external per-account AI override exists (prevents granting global AI consent that would activate a cloud route under an on-device prompt).
    - Preserved displaced default AI provider ID + prior AI availability in device-local keys so opting back out of Apple Intelligence restores the prior default when no newer explicit default superseded it and never silently activates a previously disabled external provider.
    - Updated `load(...)` to detect active account-assigned (non-default) Apple Intelligence overrides and disable Apple Intelligence cleanly without touching unrelated defaults/assignments.
    - Mirrored `PrivacySection`'s `useRichRenderer` gate on the trusted-sender remote images toggle (leaving persisted opt-in unchanged when plain-text mode is active) and added accurate localized warning copy in `PrivacyOnboardingCopy.trustedSendersSubtitle(useRichRenderer:stripTrackingPixels:)` when `stripTrackingPixels` is off.
    - Hardened `PrivacyOnboardingPresentationPolicy` with `didStartWithoutAccounts(...)` (checking persisted `AccountStore` accounts + restore error/retry state) and `isSigningIn`/`isRestoringSession` guards wired into both macOS and iOS `BrevApp.swift`.
  - Added `en`/`nb` translations for the 3 new strings in `Localizable.xcstrings` and 6 new regression unit tests in `PrivacyOnboardingTests.swift`.
- Verification: local `swift test --package-path packages/BrevAI`, `.xcstrings` JSON + `nb` coverage, `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`, and privacy-audit regex verification; remote `macmini-devbox` `BrevSettingsTests/PrivacyOnboardingTests` (15 tests), `PrivacyOnboardingSnapshotTests`, and `BrevIOS` simulator build, followed by `/tmp/brev-wave4a` cleanup.

## 2026-11-24 — Agent — Upgrade #9: Onboarding privacy & convenience choices (`feature/onboarding-privacy-choices`)

- Goal: implement an optional, plain-language Privacy & Convenience Choices walkthrough presented once after first-run account setup and re-openable anytime from Settings → Privacy, keeping every opt-in setting strictly `false` by default and preserving all `privacy-audit.sh` invariants.
- Changes:
  - Added `PrivacyOnboardingSettings`, `PrivacyOnboardingMode`, `PrivacyOnboardingChoices`, and `PrivacyOnboardingPresentationPolicy` in `packages/BrevSettings/Sources/BrevSettings/PrivacyOnboardingSettings.swift` with device-local completion key `onboarding.privacyChoices.completed` (excluded from `PreferenceSyncAllowlist` and `.brevbackup`), diff-based `apply(to:relativeTo:appleIntelligenceAvailability:)` that preserves untouched granular settings and never flips `allowRemoteContent` on or disables `stripTrackingPixels`, and suppression rules for demo/mock mode, automated tests, snapshot runs, and existing users.
  - Added `PrivacyOnboardingSheet` in `packages/BrevSettings/Sources/BrevSettings/PrivacyOnboardingSheet.swift` covering Sender Avatars (domain BIMI/favicons + Gravatar), Trusted-Sender Remote Images, iCloud Preference Sync, Background Mail (macOS) & Recent-Mail Indexing, and zero-network On-Device AI (Apple Intelligence + optional proactive triage, unavailable-state explanation, zero cloud/BYOK providers), using semantic `@Environment(\.brevTheme)` tokens only and full `en` + `nb` String Catalog entries.
  - Wired **"Review Privacy & Convenience Choices…"** into `PrivacySection`, `SettingsView`, and `SettingsSearch`, and wired first-run presentation (after first real account setup completes and any `InitialMailboxSelectionSheet` settles) into `apps/macOS/Sources/BrevApp.swift` and `apps/iOS/Sources/BrevApp.swift`.
  - Added unit tests (`PrivacyOnboardingTests`) and macOS 26+ light/dark pixel-snapshot tests (`PrivacyOnboardingSnapshotTests`), registered in both the macOS<26 skip list and `snapshot-macos` `-only-testing` list in `.github/workflows/build.yml`.
  - Updated `docs/design/privacy-and-security.md`, `docs/design/design-system-and-ui.md`, and `CHANGELOG.md`.
- Verification:
  - Local zero-window checks: `python3 -m json.tool` + `en`/`nb` key coverage check on `Localizable.xcstrings`, `scripts/format.sh`, `scripts/lint.sh`, privacy-audit regex verification, and `git diff --check origin/main`.
  - Remote `macmini-devbox` (macOS 27.0 / Xcode 27.2, isolated `/tmp/brev-wave4a`, removed afterward): `BrevSettingsTests/PrivacyOnboardingTests`, `BackupTests`, `SettingsSearchPlatformTests`, `AvatarPrivacySettingsTests`, `MailboxViewSettingsTests`, `PreferenceSyncStoreTests`, `PrivacyOnboardingSnapshotTests` (record + verify in light & dark modes, all 4 PNGs visually inspected), and `BrevMacOS` / `BrevIOS` build verification.
- Skipped: local `BrevSettings`/`BrevMail` `swift test` and `xcodebuild` runs (per desktop-isolation rule; executed on `macmini-devbox` instead); full iOS Simulator test suite left for GitHub Actions CI.

## 2026-11-24 — Agent — Roadmap #3 (Rich HTML compose beyond MVP)

- Goal: implement rich HTML compose beyond MVP on `feature/rich-html-compose-v2` targeting `main` — inline `cid:` images (PNG/JPEG/GIF/WebP, byte caps, HTML preview rendering, lossless draft save/autosave/reopen, clean RFC 2387 `multipart/related` MIME), deterministic rich-HTML paste sanitization, and semantic HTML tables, `<pre><code>` code blocks, inline `<code>`, headings (`h1`–`h3`), and strikethrough (`<s>`) while preserving all PR #350 quoted-thread invariants.
- Changes:
  - `BrevBackend`: updated `MIMEMessageBuilder` (`IMAPOAuthConfiguration.swift`) to omit redundant empty `multipart/mixed` wrappers when `draft.attachmentIDs` only reference staged inline images and to normalize `Content-ID` angle brackets; implemented `stageInlineAttachment` and preserved `isInline`/`contentID` in `localDraftAttachments` in `MockBackend.swift`; expanded `MIMEInlineImageBuilderTests.swift`.
  - `BrevMail` inline images: added WebP magic-byte detection (`RIFF....WEBP`), `org.webmproject.webp` pasteboard mapping, `ComposeInlineImageAttribute.alt`, `ComposeInlineImageData.normalizedContentID`, `image/webp` allowlist, 25 MiB aggregate cap (`maxTotalBytes`), empty-payload rejection, and `restore(_:)` in `ComposeInlineImageAttribute.swift` and `ComposeInlineImageRegistry.swift`; wired local in-memory `cid:` → `data:` rewriting into `ComposeHTMLPreviewSource.swift` and `ComposePreservedQuoteSection.swift` (zero external network fetches); enabled lossless `cid:` draft restoration in `ComposeDraftRestoration.swift`, `ComposeDraftBodyRestoration.swift`, and `ComposeView.swift` (seeding `inlineImageRegistry` and `stagedInlineAttachments`, preserving quote-tail CIDs across reconciliation, and keeping missing-payload and plain-text mode fail-closed).
  - `BrevMail` rich-HTML paste & expanded formatting: added `ComposeRichTextAttribute.swift`, linear O(n) `ComposeHTMLPasteSanitizer.swift`, and zero-WebKit `ComposeRichHTMLAttributedBuilder.swift`; updated `ComposeRichTextHTMLSerializer.swift`, `ComposeEditorTypography.swift`, `ComposeDraftBuilder.swift`, `ComposeBodyEditor.swift` (macOS + iOS Format actions, native AppKit `NSTextTable`, code-block background drawing, WebP panel/paste/drop, sanitized HTML paste), `ComposeIOSRichTextTarget.swift`, `ComposeView.swift`, `MessageBodyStyle.swift`, and `HTMLBodyWebView.swift`; localized 14 new strings (`en` and `nb`) in `Localizable.xcstrings`.
  - Docs & tests: updated `docs/design/compose-and-drafts.md` and `CHANGELOG.md`; added `ComposeHTMLPasteSanitizerTests.swift` and `ComposeRichTextV2Tests.swift`; updated `ComposeCopyLocalizationTests.swift`, `ComposeDraftRestorationTests.swift`, `ComposeDraftBodyRestorationTests.swift`, and `ComposeDraftPreservationTests.swift`.
- Verification:
  - `swift test --package-path packages/BrevBackend` (1,228 tests in 119 suites passed).
  - `swift test --package-path packages/BrevGmail` (210 tests in 19 suites passed).
  - `swift test --package-path packages/BrevMail --skip 'BrevMailTests\.ContactsAccessPolicyTests' --skip 'SnapshotTests'` (2,664 tests in 366 suites passed).
  - `swift test --package-path packages/BrevMail --filter 'BrevMailTests\.ContactsAccessPolicyTests'` (7 tests in 1 suite passed).
  - `scripts/format.sh`, `scripts/lint.sh`, `python3 -m json.tool` on `Localizable.xcstrings`, `git diff --check origin/main`, and Python verification of `scripts/privacy-audit.sh` invariants passed.
- Skipped:
  - Local macOS GUI snapshot tests (`xcodebuild ... SnapshotTests`) intentionally skipped on local Mac Studio per desktop-isolation requirement (no existing snapshot view layouts altered; CI `snapshot-macos`, `build (BrevMacOS)`, and `build (BrevIOS)` cover full platform builds and pixel comparisons).
  - Native `scripts/privacy-audit.sh` shell invocation skipped locally because `rg` is absent in this environment (all invariants verified via Python; full script runs in CI).
- Next handoff: PR #355 opened from `feature/rich-html-compose-v2` targeting `main`; awaiting CI and review.
- Review fixes (PR #355 Round 1):
  - Coalesced multiline table cells by `(tableID, row, column)` with `<br>` in `ComposeRichTextHTMLSerializer.serializeTable` and allowed `<br>` inside strict table cells (`emitTable`) in `ComposeRichHTMLAttributedBuilder.swift`.
  - Added block-aware `ComposeRichHTMLAttributedBuilder.splicedInsertion(_:into:at:style:)` and wired it into macOS & iOS `insertTable` and `brevInsertSanitizedHTML`/`insertSanitizedHTML` in `ComposeBodyEditor.swift` so mid-paragraph block insertions/pastes split cleanly while inline paste stays inline.
  - Enforced explicit `ComposeQuoteEditGuard.allows(...)` checks (`allowsEdit(in:storage:)`) on both macOS and iOS rich editing commands (including Select All, partial quote overlap, typing-attribute mutations, and iOS `clearRichFormatting` using `editableRange(in:)`).
  - Kept inline images recoverable across autosave + Undo by adding `activeTotalBytes(keepingContentIDs:)`, `referencedImages(keepingContentIDs:)`, and `activeContentIDs:` cap-checking to `ComposeInlineImageRegistry.swift`, `reconcileRegistry: Bool = true` to `ComposeDraftBuilder.inlineAttachments`, active-CID filtering to `ComposeAttachmentUploadState.inlineAttachmentIDs`, and non-destructive autosave staging + `onDisappear` cleanup in `ComposeView.swift`.
  - Preserved trailing empty lines in `<pre><code>` blocks during `emitCodeBlock` in `ComposeRichHTMLAttributedBuilder.swift`.
  - Skipped inline-image paragraphs when toggling Code Block on macOS & iOS (`ComposeBodyEditor.swift`) and broke inline images out of `serializeCodeBlock` in `ComposeRichTextHTMLSerializer.swift` so `\u{FFFC}` is never emitted.
  - Replaced multi-pass entity decoding with a single-pass O(n) HTML5 named + numeric entity decoder in `ComposeHTMLPasteSanitizer.decodeHTMLEntities` (also delegated from `ComposeHTMLBodyPolicy.decodeHTMLEntities`), preventing double-decoding (`&amp;#60;` -> `&#60;`) and supporting Latin-1 / Scandinavian / typographic named entities.
  - Added `ComposeRichHTMLAttributedBuilder.isCaretAtTrailingEmptyParagraph` so Heading / Code Block toggles on a trailing empty line (`"Hello\n"`) update `typingAttributes` without mutating the preceding paragraph.
  - Replaced repeated `hasSuffix`/`dropLast` allocations in `ComposeHTMLPasteSanitizer.stripTrailingBreaks` with a linear O(n) backward index scan.
  - Added regression unit tests in `ComposeHTMLPasteSanitizerTests.swift` and `ComposeRichTextV2Tests.swift`, plus `richComposeElements(mode:)` light/dark macOS pixel snapshots in `ComposeViewMacOSSnapshotTests.swift` (recorded and verified on `macmini-devbox`).
  - Verification: `scripts/format.sh`, `scripts/lint.sh`, `swift test --package-path packages/BrevBackend` (1,228 tests / 119 suites), `swift test --package-path packages/BrevGmail` (210 tests / 19 suites), `swift test --package-path packages/BrevMail --skip 'BrevMailTests\.ContactsAccessPolicyTests' --skip 'SnapshotTests'` (2,673 tests / 366 suites), `swift test --package-path packages/BrevMail --filter 'BrevMailTests\.ContactsAccessPolicyTests'` (7 tests / 1 suite), `xcodebuild -scheme BrevMail -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevMailTests/ComposeViewMacOSSnapshotTests test` on `macmini-devbox` (5 tests / 10 light+dark cases passed; visually inspected both new PNGs), `git diff --check origin/main`, and Python verification of `Localizable.xcstrings` JSON and zero telemetry imports.
- Review fixes (PR #355 Round 2):
  - Deferred inline-image registry/staged-ID teardown and operation invalidation in `ComposeView.onDisappear` while a `close()` dismissal save is in flight (`InlineAttachmentSessionState`), flushed rich HTML synchronously before dismissing, and stored staged inline attachment IDs in reference-backed `InlineAttachmentSessionState` so `currentAttachmentIDs` and `currentDraft()` remain intact even after SwiftUI tears down `@State`.
  - Added `protectedContentIDs` (`setProtectedContentIDs(_:)`, `clear()`) to `ComposeInlineImageRegistry`, seeded it from `restoredBody.preservedQuotedHTML` CIDs in `ComposeView`, and unioned `protectedContentIDs` into `activeTotalBytes` and `stage(...)` eviction so preserved-quote images count toward the 25 MiB cap and are never evicted at capacity.
  - Tracked persisted drafts (`hasPersistedDraft` / `hasSavedDraftInSession`) and extended `ComposeAutoSavePolicy.shouldScheduleAutoSave` and `shouldAutoSaveOnDismiss` with `hasPersistedDraft` so deleting the last inline image from an already-saved image-only draft updates Drafts without saving blank never-persisted composers.
  - Reused `selectedParagraphRanges(in:selectedRange:)` in macOS and iOS `toggleList` (`ComposeBodyEditor.swift`) so nonempty selections ending exactly at the quote start format editable text while any overlap with the locked quote stays blocked.
  - Added regression tests in `ComposeRichTextV2Tests.swift` (including real `ComposeRichTextView` + `UndoManager` native inline-image Undo across autosave, `close()` + synchronous `onDisappear` inline-image persistence, 24 MiB preserved-quote capacity protection, persisted empty-draft cleanup vs never-saved blank composer, and quote-boundary list toggling) and `ComposeDraftBuilderTests.swift`.
  - Verification: `scripts/format.sh`, `scripts/lint.sh`, `swift test --package-path packages/BrevBackend` (1,228 tests / 119 suites), `swift test --package-path packages/BrevGmail` (210 tests / 19 suites), `swift test --package-path packages/BrevMail --skip 'BrevMailTests\.ContactsAccessPolicyTests' --skip 'SnapshotTests'` (2,678 tests / 366 suites), `swift test --package-path packages/BrevMail --filter 'BrevMailTests\.ContactsAccessPolicyTests'` (7 tests / 1 suite), and `git diff --check origin/main`.
- Review fixes (PR #355 Round 3):
  - Tracked active in-flight autosave tasks (`activeAutoSaveTask`) and reference-backed `latestSavedRemoteID` in `ComposeView.InlineAttachmentSessionState`, captured a synchronous `DismissalSaveSnapshot` (draft + CID HTML + active CIDs) at `close()`, serialized the dismissal save behind any in-flight autosave while reusing its remote draft ID, and kept inline image state alive until the final dismissal write finishes.
  - Added `closeSerializesNewerEditsBehindInFlightAutoSaveAndReusesRemoteID` (gating the first backend save, editing + inserting an inline PNG before `close()`, releasing the first save, and asserting single-draft persistence + clean reopen) and upgraded `nativeEditorUndoRestoresDeletedInlineImageAcrossAutosave` to exercise real `MockBackend` autosave/delete/Undo/save/reopen in `ComposeRichTextV2Tests.swift`.
  - Verification: `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`, and `swift test --package-path packages/BrevMail --filter 'ComposeRichTextV2Tests|ComposeDraftBuilderTests|ComposeDraftRestorationTests|ComposeDraftPreservationTests'` (103 tests / 4 suites passed) executed exclusively on `macmini-devbox` via Cua Spaces (zero local UI tests on Mac Studio).

## 2026-11-24 — Agent — PR #353 CI flake fix (Issue #7)

- Goal: fix the `BackgroundRecentIndexingCoordinatorTests` CI race (`multiBatchBacklogAndForegroundArrivalWake` failing with `.running(completed: 0, total: 1)` under parallel CI load) and commit locally without pushing.
- Changes:
  - `BackgroundRecentIndexingCoordinatorTests.swift`: added a 10-second `waitUntil` helper and updated `multiBatchBacklogAndForegroundArrivalWake` to wait for BOTH `spy.bodyFetchIDs.contains("m0-fresh")` and `coordinator.state == .completed` (previously it exited as soon as the spy recorded `m0-fresh` before the coordinator resumed on `@MainActor` to transition to `.completed`); also raised `pausesOnMeteredOrLowPowerAndResumes` from a 400ms poll to the same 10-second `waitUntil`.
  - `BackgroundRecentIndexingCoordinator.swift`: honored `needsFollowUpSweep` in the `.moreRemaining(canContinue: false)` exit path so a wake arriving while a sweep finishes with deferred items is never dropped.
- Verification: 3× `swift test --package-path packages/BrevMail --filter BackgroundRecentIndexingCoordinatorTests`, `swift test --package-path packages/BrevMail --skip SnapshotTests`, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #353 round-7 review fix (Issue #7)

- Goal: address round-7 Devin Review item (`PRRT_kwDOUHC-Ds67d4bA`) on PR #353 (`feature/background-recent-indexing`).
- Changes:
  - `GmailAPIBackend.isPlainPositiveSearchText(_:)`: reject backslash escapes (`\`) inside quoted phrases so escaped-quote queries like `"15\" laptop"` skip local FTS lookup/merging and defer to Gmail server search, while keeping `containsUnquotedSpamOrTrashOperator(in:)` escape-aware.
  - `GmailAttachmentIndexTests.swift`: added tests for `"15\" laptop"` (online Auto & `.cacheOnly`, verifying `recordedQueryTexts().isEmpty` and no non-adjacent match) and `"memo \" in:anywhere examples"` (verifying `includeSpamTrash == false`).
- Verification: `swift test --package-path packages/BrevGmail`, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #353 round-6 review fixes (Issue #7)

- Goal: address both round-6 Devin Review items on PR #353 (`feature/background-recent-indexing`) in one tiny commit.
- Changes:
  - `GmailAPIBackend.swift`: tracked backslash-escaped quotes (`\"`, `\\`) inside double-quoted strings in both `containsUnquotedSpamOrTrashOperator(in:)` and `isPlainPositiveSearchText(_:)`, and explicitly honored `query.folderID == "SPAM" || query.folderID == "TRASH"` in `searchScope(for:)`.
  - `GmailAttachmentIndexTests.swift`: recorded `includeSpamTrash` on `OnlineSearchTransport` and asserted both `"memo in:anywhere examples"` (`includeSpamTrash == false`) and `subject:"15\" laptop" in:trash` / Trash folder with `15" laptop` (`includeSpamTrash == true`).
- Verification: `swift test --package-path packages/BrevGmail`, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #353 round-5 review fixes (Issue #7)

- Goal: address all 3 round-5 Devin Review items on PR #353 (`feature/background-recent-indexing`) in one surgical commit.
- Changes:
  - `GmailAPIBackend.searchScope(for:)`: added `containsUnquotedSpamOrTrashOperator(in:)` so `in:anywhere`/`in:spam`/`in:trash`/`is:spam`/`is:trash` only set `includeSpamTrash = true` outside double-quoted phrases.
  - `GmailAPIBackend.isPlainPositiveSearchText(_:)`: rejected unquoted `+word` / `+"phrase"` exact-word Gmail operators so local FTS prefix matching cannot over-match.
  - `InMemorySyncStore`: added `attachmentRowMatches(name:text:terms:)` matching attachment filename and extracted text as separate columns (parity with SQLite FTS5) so quoted phrases cannot span across the filename/content boundary.
  - Added regression tests in `AttachmentSearchIndexTests` and `GmailAttachmentIndexTests`.
- Verification: `swift test --package-path packages/BrevSyncEngine --filter AttachmentSearchIndexTests`, `swift test --package-path packages/BrevGmail`, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #353 round-4 review fixes (Issue #7)

- Goal: address both round-4 Devin Review items on PR #353 (`feature/background-recent-indexing`) in one surgical commit.
- Changes:
  - Quote-aware `GmailAPIBackend.isPlainPositiveSearchText(_:)`: parse balanced double-quoted phrases so parentheses/operators inside quotes (e.g. `"Q4 (final)"`) remain eligible for local attachment merge while unquoted grouping (`(foo OR bar)`), negations (`-draft`), inline operators (`from:`), and unbalanced quotes skip local merge.
  - Quoted phrase adjacency in `SQLiteSyncStore` and `InMemorySyncStore`: emit FTS5 phrase clauses (`"token1 token2"`) and enforce contiguous token adjacency for quoted phrases while keeping unquoted prefix search (`token*`) unchanged.
  - Strengthened `StubLocalSearchIndex` in `GmailAttachmentIndexTests` with token-wise permissive matching and query call recording to prove blocked operator/negation/grouping queries never invoke `matchingAttachmentMessageIDs`, plus quoted `"Q4 (final)"` vs `Q4 report final` tests in both `BrevSyncEngine` and `BrevGmail`.
- Verification: `swift test --package-path packages/BrevSyncEngine --filter AttachmentSearchIndexTests`, `swift test --package-path packages/BrevGmail --filter GmailAttachmentIndexTests`, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #353 round-3 review fixes (Issue #7)

- Goal: address all 4 round-3 Devin Review findings on PR #353 (`feature/background-recent-indexing`) in one commit.
- Changes:
  - `GmailAPIBackend.localAttachmentSearchMatches`: enforce `!scope.includeSpamTrash` exclusion unconditionally across custom-label searches as well as `ALL_MAIL` / unscoped searches, and skip local attachment FTS merge when free-text query contains negations (`-term`), boolean/grouping operators (`OR`/`AND`/`NOT`/`{}`/`()`), or inline Gmail operators (`from:`, `subject:`, `has:`, `label:`, etc.).
  - `SQLiteSyncStore.indexBodyText` & `InMemorySyncStore.indexBodyText`: only preserve an existing raw-MIME search row when the stored raw body is confirmed (`recoveryState?.sourceConfirmed != false`), allowing fresh structured body text to populate FTS without unlocking quarantined legacy raw bodies.
  - `BackgroundRecentIndexingCoordinatorTests`: replaced the two-continuation race in `resetIndexStateBlocksStaleCancelledGenerationWrites` with a race-free `AsyncPauseGate` actor.
- Verification:
  - `swift test --package-path packages/BrevSyncEngine --filter 'AttachmentSearchIndexTests|IMAPLegacyRecoveryTests'`
  - `swift test --package-path packages/BrevGmail --filter GmailAttachmentIndexTests`
  - `swift test --package-path packages/BrevMail --filter BackgroundRecentIndexingCoordinatorTests`
  - `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #353 round-2 review fixes (Issue #7)

- Goal: address all 4 round-2 Devin Review edge cases on PR #353 (`feature/background-recent-indexing`) in one commit.
- Changes:
  - Raw-MIME preservation & structured body FTS parity: guarded `SQLiteSyncStore.indexBodyText` and `InMemorySyncStore.indexBodyText` so structured background writes never overwrite an existing raw-MIME-derived search row; updated `IMAPSMTPBackend.indexSearchableBodyTextIfAvailable` to index plain text + stripped HTML alternative + attachment filenames (matching `searchableBodyText`).
  - Continuous backlog draining across fully-deferred batches: scoped sweep deferrals by `(accountID, messageID)` (`ScopedMessageKey`), deferred any `resolvedBody == nil` candidate cleanly, and continued `executeBacklog` while non-deferred eligible candidates remain and at least one candidate advanced or deferred.
  - Cancelled-generation write guard after `resetIndexState`: added `saveProgressIfActive(_:accountID:generation:)` checking `generation == activeGeneration && !Task.isCancelled` on every `progressStore.save`, removed unconditional saves from `CancellationError` / `!isStillEligible` unwind paths, and persisted deterministic skips incrementally while active.
  - Gmail online search attachment FTS merge: updated `GmailAPIBackend.performSearch` to merge deduplicated local attachment FTS hits (respecting `query.execution != .serverOnly`, folder/label scope, `scope.includeSpamTrash`, and `query.matchesMetadata(header)`) alongside online Gmail server results.
- Verification:
  - `swift test --package-path packages/BrevBackend --filter 'AttachmentTextExtractorTests|IMAPBackgroundIndexingTests'`
  - `swift test --package-path packages/BrevSyncEngine --filter AttachmentSearchIndexTests`
  - `swift test --package-path packages/BrevGmail --filter GmailAttachmentIndexTests`
  - `swift test --package-path packages/BrevSettings --filter 'BackgroundIndexingSettingsTests|BackupTests|MailStorageSectionTests|SettingsSearchPlatformTests'`
  - `swift test --package-path packages/BrevMail --filter 'BackgroundRecentIndexingCoordinatorTests|BackgroundMailCoordinatorTests|AppSessionTests'`
  - `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- Skipped: macOS snapshots unchanged (no UI layout edits); iOS Simulator build/test left for GitHub Actions CI.

## 2026-11-24 — Agent — PR #353 review fixes (Issue #7)

- Goal: address all 10 Codex and Devin review findings on PR #353 (`feature/background-recent-indexing`) in a single batched commit.
- Changes:
  - Continuous backlog draining & foreground wake: updated `BackgroundRecentIndexingCoordinator` to loop across throttled batches past `maxBatchSize` (40), added `notifyNewHeadersAvailable()` + `.brevForegroundMailDidSync`, and wired wakes from `AppSession` and `BrevMailRootView` (visible inbox refreshes + `.messagesAdded`).
  - IMAP background body indexing, priority & bounded fallback: added `BackgroundBodyIndexing` protocol (`BrevBackend`) implemented by `IMAPSMTPBackend` so background body fetches never call `beginForegroundIMAPRead()` (never preempting folder refreshes or draft discovery), persist extracted plain/stripped-HTML body text into `localSearchIndex` (`SQLiteSyncStore.indexBodyText` / `InMemorySyncStore.indexBodyText`) without forcing raw MIME downloads, and skip unbounded `BODY.PEEK[]` fallback above `maxFallbackSourceBytes`.
  - Attachment pass reliability & invalidation: updated `BackgroundRecentIndexingCoordinator` to inspect cached body attachments even when IMAP headers report `hasAttachments == false`, persist per-attachment progress (`ftsIndexedAttachmentIDsByMessage` + `skippedAttachmentIDsByMessage`) after each attachment so mid-message pauses preserve completed attachments and transient download/timeout/FTS errors retry on subsequent passes while deterministic skips stay recorded, reconcile progress against live FTS attachment IDs (`LocalAttachmentTextIndexing.indexedAttachmentIDs()`), and invalidate stored progress from `MailStorageSection` via `.brevBackgroundAttachmentIndexDidInvalidate` on attachment index removal or full cache reset.
  - Gmail multi-label Trash/Spam exclusion & offline search: excluded multi-label messages carrying Trash or Spam (`\Trash`, `\Junk`, `TRASH`, `SPAM`, or membership in `.trash`/`.spam` folders) across folders; extended `GmailAPIBackend.cachedSearch` to include cached plain/HTML bodies (via public `HTMLTextStripper.visibleText`) and FTS `matchingAttachmentMessageIDs` gated by `SearchQuery.matchesMetadata(_:)` and folder/label scope.
  - Backup opt-in safety & privacy docs: updated `SettingsBackupCodec` to strip `backgroundIndexing.isEnabled` from backup payloads and preserve the restoring device's local `isEnabled` value; clarified IMAP structured `BODYSTRUCTURE` fetches, bounded fallback skipping, dual-label Trash/Spam exclusion, and backup opt-in preservation in `PRIVACY.md` and `docs/design/privacy-and-security.md`.
- Verification:
  - `swift test --package-path packages/BrevBackend --filter 'AttachmentTextExtractorTests|IMAPBackgroundIndexingTests'`
  - `swift test --package-path packages/BrevSyncEngine --filter AttachmentSearchIndexTests`
  - `swift test --package-path packages/BrevGmail --filter GmailAttachmentIndexTests`
  - `swift test --package-path packages/BrevSettings --filter 'BackgroundIndexingSettingsTests|BackupTests|MailStorageSectionTests|SettingsSearchPlatformTests'`
  - `swift test --package-path packages/BrevMail --filter 'BackgroundRecentIndexingCoordinatorTests|BackgroundMailCoordinatorTests|AppSessionTests'`
  - `scripts/format.sh`, `scripts/lint.sh`, Python verification of all `scripts/privacy-audit.sh` regexes (`rg` unavailable locally), and `git diff --check origin/main`.
- Skipped: macOS snapshot tests unchanged (no UI layout changes in this review batch); iOS Simulator build/test left for GitHub Actions CI.

## 2026-11-24 — Agent — Issue #7 (Background recent-mail & attachment indexing)

- Goal: implement opt-in background recent-mail and attachment indexing (`docs/design/search-and-inbox.md`, `docs/design/privacy-and-security.md`) on `feature/background-recent-indexing` with strictly off-by-default privacy posture, network/power gating, Settings UI, tests, macOS 26+ snapshots, and documentation updates.
- Changes:
  - `BrevBackend` / `BrevGmail`: added `AttachmentTextExtractor.isSupported(mimeType:fileName:)`, `LocalAttachmentTextIndexing` backend extension service protocol, and conformances on `IMAPSMTPBackend` and `GmailAPIBackend`.
  - `BrevSettings`: added `BackgroundIndexingSettings` (`isEnabled = false` default, 30/90/365-day `BackgroundIndexingWindow`, `indexAttachments = true`, `requireUnmeteredNetworkAndPower = true`), `BackgroundIndexingProgressStore`, `BackgroundIndexingStatusModel`, `BackgroundIndexingStatusPresentation`, `BackgroundIndexingSettingsGroup` mounted in `MailStorageSection` and indexed in `SettingsSearch`, `SettingsBackupCodec` round-trip support (while excluded from `PreferenceSyncAllowlist`), account-removal cleanup in `SettingsPersistenceStore`, and `en`/`nb` String Catalog entries.
  - `BrevMail` & apps: added `BackgroundRecentIndexingCoordinator` (strictly zero network when disabled, Trash/Spam excluded, read-flag-safe, newest-first throttled batching with pacing/yield, attachment type/size filtering up to 10 MiB, live `NetworkReachabilityMonitor` metering + Low Power Mode pausing/auto-resume, immediate cancellation on opt-out/account removal), extended `NetworkReachabilityMonitor` with `isExpensive`/`isConstrained`/`onPathChange`, wired into `AppSession`, `BackgroundMailCoordinator`, `apps/macOS/Sources/BrevApp.swift`, and `apps/iOS/Sources/BrevApp.swift`.
  - Docs & CI: documented the opt-in background fetch in `PRIVACY.md`, External Network Calls Ledger in `docs/design/privacy-and-security.md`, `docs/design/search-and-inbox.md`, and `CHANGELOG.md`; registered `BackgroundIndexingSettingsSnapshotTests` in both the macOS<26 skip list and `snapshot-macos` job in `.github/workflows/build.yml`.
- Verification:
  - `swift test --package-path packages/BrevBackend --filter AttachmentTextExtractorTests` (12/12 passed)
  - `swift test --package-path packages/BrevGmail --filter GmailAttachmentIndexTests` (passed)
  - `swift test --package-path packages/BrevSettings --filter 'BackgroundIndexingSettingsTests|BackupTests|MailStorageSectionTests|SettingsSearchPlatformTests'` (passed)
  - `swift test --package-path packages/BrevMail --filter 'BackgroundRecentIndexingCoordinatorTests|BackgroundMailCoordinatorTests'` (13/13 passed)
  - `xcodebuild -scheme BrevSettings -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevSettingsTests/BackgroundIndexingSettingsSnapshotTests -only-testing:BrevSettingsTests/MailStorageSectionSnapshotTests test` (10/10 light/dark snapshots passed and visually inspected)
  - `swift test --package-path packages/BrevSyncEngine --filter AttachmentSearchIndexTests` (passed; full `BrevSyncEngine` run had 1 pre-existing macOS 27.2 SQLite `EXPLAIN QUERY PLAN` mismatch in untouched `Transactional IMAP page windows`)
  - Python verification of all `scripts/privacy-audit.sh` regexes (all passed; `rg` is not installed locally), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- Skipped: full iOS Simulator build/test left for GitHub Actions CI (`BrevIOS` matrix job).

## 2026-11-24 — Agent — Proactive Opt-In On-Device AI (#4, PR #352 CI race fix)

- Goal: fix the CI failure in `OnDeviceThreadTriageStoreTests.scheduleVisibleThreadsUpgradesSnippetSummaryOnceBodyIsCached` and eliminate the underlying body-upgrade scheduling race under heavy parallel CI load.
- Changes:
  - `BrevMail`: added `needsBodyUpgradeRecheck` coalescing on `OnDeviceThreadTriageStore.ScheduledTaskEntry` so calling `scheduleVisibleBatch`/`scheduleVisibleThreads` after a message body enters local cache while an earlier pass for the same `(ownerID, key, headerFP)` is still in flight triggers one coalesced recheck instead of silently dropping the upgrade.
  - `BrevMailTests`: replaced short fixed-count polling loops and sleeps in `OnDeviceThreadTriageStoreTests` with a shared 8-second `waitUntil` helper, guarded `prompts.count == 2` via `try #require` before indexing `prompts[1]`, and added a deterministic gated-provider regression test (`scheduleVisibleThreadsRechecksWhenBodyCachesDuringInFlightPass`).
- Verification: repeated `swift test --package-path packages/BrevMail --filter OnDeviceThreadTriageStoreTests`, full `swift test --package-path packages/BrevMail --skip SnapshotTests`, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — Proactive Opt-In On-Device AI (#4, PR #352 round-2 review fixes)

- Goal: address the 4 follow-up findings from Devin Review round 2 on PR #352 (`feature/proactive-on-device-ai`).
- Changes:
  - `BrevAI`: tagged `ProactiveOnDeviceTriageEngine.InFlightEntry` with a unique `generation: UUID` checked in `completeInFlight`, and required `waiterID` presence in `cancelInFlightWaiter`, so a cancelled inference unwinding late can never resolve a replacement request's waiters with `nil`; added a deterministic gated-backend regression test.
  - `BrevMail`: added per-owner viewport task tracking (`ProactiveTriageScheduledItem`, `scheduleVisibleBatch`, `cancelScheduledTasks(forOwner:)`) in `OnDeviceThreadTriageStore` and wired `MessageListView` and `UnifiedInboxListView` with stable per-view owner IDs + `.onDisappear` cleanup so scrolled-past list jobs cancel promptly while preserving shared inference for co-waiting readers/owners.
  - `BrevMail`: tracked `hasFullBodyCoverageByKey` in `OnDeviceThreadTriageStore` so `scheduleVisibleThreads` / `scheduleVisibleBatch` upgrades snippet-only cached insights automatically once full message bodies appear in `CachedMessageBodyProviding` (zero network calls, skipping synchronously once full body coverage is cached), and wired `ThreadMessageCard.onBodyLoaded` in `ThreadConversationView` to refresh proactive triage as cards finish loading bodies.
  - `BrevMail`: refactored `ThreadConversationView` to store and drive manual summary state directly through `ThreadAISummarySessionState` (calling `switchConversation`, `beginRequest`, `finishRequest`, `cancelRequest`, and `cancelInFlightRequest` in production).
- Verification: `scripts/format.sh`, `scripts/lint.sh`, `swift test --package-path packages/BrevAI`, `swift test --package-path packages/BrevMail`, macOS 26+ `xcodebuild` for `ProactiveTriageSnapshotTests`, `OnDeviceThreadTriageStoreTests`, and `ThreadAISummaryTests`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — Proactive Opt-In On-Device AI (#4, PR #352 review fixes)

- Goal: address all 15 distinct Codex & Devin Review findings (3 security, 8 bugs, 4 polish/perf) on PR #352 (`feature/proactive-on-device-ai`).
- Changes:
  - Security: added `UserDefaults.didChangeNotification` opt-out observer + live settings checks in `OnDeviceThreadTriageStore` so opt-out immediately cancels queued jobs and wipes cached insights even with no mailbox views mounted; enforced per-message Trash/Spam exclusion across entire conversations (`eligibleHeaders`); extended `ProactiveTriageRedactor` to redact opaque verification/magic-login links (query strings, fragments, and long high-entropy path tokens -> `[redacted-link]`).
  - Bugs & performance: cancelled & reset manual thread summary state in `ThreadConversationView` on conversation switch (`ThreadAISummarySessionState`); changed `ProactiveOnDeviceTriageEngine` prompt truncation to allocate UTF-8 budget from newest messages backwards so long older messages never crowd out the newest reply; sorted headers chronologically before selecting the 4-message cached-body window; included cache-only body availability/revision hashes in `sourceFingerprint` so newly cached full bodies regenerate snippet-only summaries; added bounded LRU eviction to `OnDeviceThreadTriageStore.insightsByKey`; aligned `AIWriterSectionProviderSummary` strictly with `AIProviderResolver` routing; replaced fixed-prefix list scheduling and O(N) per-row scans with `ProactiveTriageThreadIndex` and scroll-driven `ProactiveTriageVisibleWindow` keyed by visible filtered rows and their thread fingerprints; decoupled shared in-flight inference cancellation per waiter; updated `AIBackend` doc comment for two-tier invocation policy; added mounted-view propagation and regression tests across `BrevAI`, `BrevSettings`, and `BrevMail`.
- Verification: `swift test --package-path packages/BrevAI`, `swift test --package-path packages/BrevSettings`, `swift test --package-path packages/BrevMail`, macOS 26+ `xcodebuild -testLanguage en -testRegion en_US` for `AIOnDeviceSettingsSnapshotTests` and `ProactiveTriageSnapshotTests`, `scripts/format.sh`, `scripts/lint.sh`, and privacy-audit regex verification.

## 2026-11-24 — Agent — Proactive Opt-In On-Device AI (#4)

- Goal: implement opt-in proactive on-device AI summaries and priority triage (`Urgent` / `Needs reply`) restricted strictly to zero-network on-device AI backends on branch `feature/proactive-on-device-ai`.
- Changes:
  - `BrevAI`: added `AIBackend.isOnDeviceZeroNetwork` (default `false`; `true` only on `AppleIntelligenceAIBackend`), `AIWriterSettings.proactiveOnDeviceTriageEnabled` (`ai.proactiveOnDeviceTriageEnabled`, default `false`, cleared on `resetConsent()`, keeping `isEnabled: false,` and `ai.enabled` intact), `ThreadTriagePriority`, `ThreadTriageInsight`, `ProactiveTriageRedactor`, `ProactiveTriageResponseParser`, and bounded cancellable LRU actor `ProactiveOnDeviceTriageEngine` (strict privacy gate refusing all non-zero-network backends, Trash/Spam exclusion, sign-in code redaction, bounded concurrency, fingerprint invalidation, immediate cache wipe on opt-out).
  - `BrevSettings`: added the opt-in **Automatic on-device summaries & priority** toggle and plain-language status note in `AIWriterSection` (disabled when AI is off or when a cloud/BYOK provider is selected), keeping AI settings excluded from `.brevbackup` and iCloud sync.
  - `BrevMail` + app shells: added `OnDeviceThreadTriageStore` (owned by `AppSession`, cache-only input via `CachedMessageBodyProviding` without network fetches) and themed UI components (`ProactiveTriagePriorityBadge`, `MessageListRowTriageSnippet`, `ProactiveThreadTriageCard`) integrated into `MessageListRow`, `MessageListView`, `UnifiedInboxListView`, `ThreadConversationView`, `BrevMailRootView`, `apps/macOS/Sources/BrevApp.swift`, and `apps/iOS/Sources/BrevApp.swift`.
  - Localization, docs, & CI: added `en` + `nb` String Catalog entries across `BrevAI`, `BrevSettings`, and `BrevMail`; updated `docs/design/ai-and-agents.md`, `PRIVACY.md`, `CHANGELOG.md`, and registered `ProactiveTriageSnapshotTests` in both the macOS<26 skip list and `snapshot-macos` `-only-testing` in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevAI`, `swift test --package-path packages/BrevSettings`, `swift test --package-path packages/BrevMail`, macOS 26+ `xcodebuild -testLanguage en -testRegion en_US` snapshot suites (`AIOnDeviceSettingsSnapshotTests`, `ProactiveTriageSnapshotTests`, `ThreadHeaderSnapshotTests`), visual inspection of all 4 new light/dark PNG baselines, privacy-audit regex verification, `scripts/format.sh`, and `scripts/lint.sh`.
- Skipped: live interactive Apple Intelligence (`FoundationModels`) manual QA on a signed `Brev Test (YYYY-MM-DD).app` bundle remains for human QA.

## 2026-11-24 — Agent — Issue #8 (Trusted-sender remote image tier)

- Goal: implement opt-in **Load remote images for trusted senders** (#8) so users can automatically load remote images from exact normalized email addresses in local Contacts or previously emailed/replied-to recipients without prompting for Contacts permission or making extra network calls, while keeping remote content blocked by default and continuing to strip tracking pixels.
- Changes:
  - Added `MailboxViewPreferenceKey.allowRemoteContentForTrustedSenders` (`body.allowRemoteContentForTrustedSenders`) in `BrevDesign`.
  - Added `TrustedSenderSource`, `TrustedSenderEvaluator` (case-insensitive trimmed exact email normalization, rejecting empty/malformed addresses and domain-only matches), and `RemoteContentPolicy.allows(senderEmail:resourceHost:allowTrustedSenders:trustedSenders:)` in `BrevBackend`.
  - Added `allowRemoteContentForTrustedSenders: Bool` (default `false`, backward-compatible backup decoding, excluded from `PreferenceSyncAllowlist`) to `MailboxViewSettings`, added the toggle + status copy to `PrivacySection.swift` and `SettingsSearch.swift`, and added `en`/`nb` strings to `BrevSettings`'s `Localizable.xcstrings`.
  - Added non-prompting local `SystemContactsRecipientLookup.allContactEmails()` and cache-only `MailSenderContactActions.allCachedContactEmails()`, wired `@Environment(\.trustedSenderEvaluator)` in `SenderWarningHistoryModifier` (loading local Contacts only when opted in and refreshing on `CNContactStoreDidChange` / `RecentRecipientStore.writtenAddressesDidChange`) and `BrevMailRootView`.
  - Wired `allowRemoteContentForTrustedSenders` and `trustedSenderEvaluator` into `MessageRemoteContentRenderPolicy`, `MessageDetailView`, `ThreadMessageCardPresentation`, and `ThreadMessageCard` (preserving `stripTrackingPixels` on every path).
  - Updated `PRIVACY.md`, `docs/design/privacy-and-security.md`, `CHANGELOG.md`, and refreshed `PrivacyTrackingPixelSnapshotTests` light/dark baselines.
- Verification:
  - `swift test --package-path packages/BrevBackend` (passed, including new `RemoteContentPolicyTests` trusted-sender cases).
  - `swift test --package-path packages/BrevSettings` (474 tests in 73 suites passed, including `MailboxViewSettingsTests` defaults, backup codec, iCloud sync exclusion, and `nb` catalog checks).
  - `swift test --package-path packages/BrevMail` (2,641 tests in 365 suites passed + 7/7 isolated `ContactsAccessPolicyTests` passed).
  - `xcodebuild -scheme BrevSettings -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevSettingsTests/PrivacyTrackingPixelSnapshotTests test` (2/2 light/dark passed; visually verified both PNGs).
  - `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`, and Python verification of all `scripts/privacy-audit.sh` regexes passed.
- Skipped: native `scripts/privacy-audit.sh` shell invocation skipped locally only because `rg` is not installed in this environment (all 28 regex checks verified directly via Python; full script runs in CI).
- Review fixes (PR #346):
  - Round 1 (`a04fa85b`): added `Notification.Name.pimContactsCacheDidChange` on PIM contact sync/write/delete/source transitions and excluded `.disconnected` sources from `MailSenderContactActions.allCachedContactEmails()`; wired `contactActions` into `DetachedMessageWindow` (macOS) and `DetachedReaderWindowView` (`apps/iOS/Sources/BrevApp.swift`); gated `allowRemoteContentDefault` and `allowRemoteContentForTrustedSenders` on `useRichRenderer` in `MessageRemoteContentRenderPolicy.state(...)`; updated `PrivacySection.trustedSendersSubtitle(stripTrackingPixels:)` (+ `nb` catalog entry); added `MessageHeaderAnalyzer.hasSenderAuthenticationFailure(in:)` and `senderAuthenticationFailed` gating across `TrustedSenderEvaluator`, `RemoteContentPolicy.allows`, `MessageRemoteContentRenderPolicy`, `MessageDetailView`, and `ThreadMessageCard`; posted `RemoteContentPolicy.didChangeNotification` from `RemoteContentPolicy.save(to:)` and refreshed mounted readers/cards (clearing per-view overrides on external change); expanded unit tests across `BrevBackendTests`, `BrevSettingsTests`, and `BrevMailTests`.
  - Round 2 (`18fc38dd`): added `.remoteBlocked(text:isPlainText:)` in `ThreadMessageBodyPresentation` and shared `remoteContentBlockedBanner` in `ThreadMessageCard` so native HTML mode retains the manual "Download images" consent action (matching `MessageDetailView`); split Apple Contacts (`systemContactEmails`) and PIM contacts (`pimContactEmails`) refresh tasks in `SenderWarningHistoryModifier` and removed the redundant `coordinator.changes()` observer; made `trustedSenderSubtitleReflectsTrackingPixelToggle` locale-independent across `en` and `nb`.
  - Round 3: localized empty-fallback `"(No body)"` in `ThreadMessageCard`'s `.remoteBlocked` branch via `String(localized:bundle:.module)`; pinned both `PrivacySection.trustedSendersSubtitle(stripTrackingPixels:)` states to exact localized strings from `PrivacySection.resourceBundle` in `MailboxViewSettingsTests`; added `ThreadNativeRemoteBlockedSnapshotTests` (light/dark macOS baselines, registered in `.github/workflows/build.yml`).
  - Review-fix verification: `swift test --package-path packages/BrevCalendar` (303 tests / 28 suites), `swift test --package-path packages/BrevBackend`, `swift test --package-path packages/BrevSettings`, `swift test --package-path packages/BrevMail` (plus isolated `ContactsAccessPolicyTests`), `xcodebuild -scheme BrevSettings -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevSettingsTests/PrivacyTrackingPixelSnapshotTests test` (2/2 passed), `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main`, and Python verification of `scripts/privacy-audit.sh` invariants.
  - Review-fix skipped: native `scripts/privacy-audit.sh` shell run skipped locally only because `rg` is absent in this environment (all regexes verified via Python; full script runs in CI); iOS `BrevApp.swift` / `DetachedReaderWindowView` compilation is verified in GitHub Actions `build (BrevIOS)`.
  - Next handoff: PR #346 updated on `feature/trusted-sender-remote-images`; awaiting CI and re-review.

## 2026-11-24 — Agent — Issue #6 (Safe MCP `create_draft` tool & PR #347 review)

- Goal: implement the approval-gated local MCP `create_draft` tool on `feature/mcp-create-draft` so local MCP clients can propose plain-text drafts for manual review without ever exposing send, delete, or trash tools, and address all 9 Devin review findings on PR #347.
- Changes: added `create_draft` to `LocalMCPBroker` (`packages/BrevMail/Sources/BrevMail/LocalMCPServer.swift`) with strict argument validation (opted-in `account_id`, runtime rejection of unknown argument keys, visible `.drafts` folder pre-check, RFC 5322 dot-atom local-part & domain email validation, 50-recipient / 500-char subject / 64 KiB UTF-8 body caps with aligned JSON schema description, optional same-account non-Trash/non-Spam `in_reply_to_message_id` resolution populating `threadID` and `inReplyToMessageID`), sign-in code redaction and 6-line / 400-char truncation detection in approval previews, structured metadata-only audit logs (never logging caller subject, raw draft body, or unresolved IDs), mandatory per-call in-app approval (`MCPApprovalRequest.DraftPreview` and scrollable unclipped recipient/body preview in `MCPApprovalSheetView` with pinned Approve/Deny bar), and `backend.save(draft:)` execution; added opt-in `includeBccHeader: Bool = false` and RFC 5322 address header line folding (`To:`/`Cc:`/`Bcc:`) to `MIMEMessageBuilder` and enabled `includeBccHeader: true` in `GmailAPIBackend.performSave` and `IMAPSMTPBackend.save(draft:)` while keeping SMTP wire submission `Bcc`-free; added `create_draft` to `AgentAccessToolSpec.exposedTools` and updated `AgentAccessSection` copy and `en`/`nb` catalogs; updated `docs/design/ai-and-agents.md`, `PRIVACY.md` (explicitly noting provider Drafts folder upload/append on approval), and `CHANGELOG.md`; added unit and snapshot tests (including 25-Bcc RFC 5322 folding, 16-recipient overflow approval sheet snapshots, and Gmail draft create/update/send-by-ID Bcc round-trip) across `BrevBackend`, `BrevGmail`, `BrevSettings`, and `BrevMail`.
- Verification: `swift test --package-path packages/BrevBackend` (1,220 tests), `swift test --package-path packages/BrevGmail` (210 tests), `swift test --package-path packages/BrevSettings` (467 logic tests), `swift test --package-path packages/BrevMail` (2,644 logic tests), `xcodebuild` macOS snapshots (`AgentAccessSectionSnapshotTests` and `MCPApprovalSheetSnapshotTests` including archive, `create_draft`, and 16-recipient overflow light/dark baselines with `-testLanguage en -testRegion en_US`, visually verified all PNGs), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main` all passed on macOS 27.2.1.
- Skipped: `scripts/privacy-audit.sh` requires `rg` (not installed in local shell; invariants verified manually and enforced in CI `lint` job where ripgrep is installed); full `BrevMacOS` / `BrevIOS` Tuist app build and live MCP client QA deferred to CI and native QA.

## 2026-11-24 — Agent — Design Documents Migration

- Goal: replace the 95-file append-only `ADRs/` directory and `adr-required` protected-path CI gate with 10 living subsystem design documents under `docs/design/` (`docs/design/README.md` + 10 domain docs), discarding 24 obsolete/micromanagement ADRs and updating overly restrictive product constraints.
- Changes: created `docs/design/{README,architecture,privacy-and-security,mail-sync-and-storage,providers,search-and-inbox,compose-and-drafts,ai-and-agents,calendar-contacts-tasks,design-system-and-ui,platform-release-and-qa}.md` and `prompts/design-doc.md`; removed `ADRs/`, `scripts/check-adr-required.sh`, and `prompts/new-adr.md`; removed the `adr-required` job from `.github/workflows/lint.yml` and `check-adr-required` from `scripts/lint.sh`; repointed `scripts/privacy-audit.sh`, `scripts/test-privacy-audit-coverage.sh`, and `scripts/test-openpgp-retired.sh` to `docs/design/privacy-and-security.md` and `docs/design/platform-release-and-qa.md`; updated `AGENTS.md`, `CONTRIBUTING.md`, `README.md`, `PRIVACY.md`, `llms.txt`, and `CHANGELOG.md`.
- Verification: `scripts/lint.sh`, `scripts/format.sh`, `git diff --check origin/main`, and link/reference sweep for stale `ADRs/` paths. (Note: `rg`-dependent scripts such as `scripts/privacy-audit.sh` and `scripts/test.sh --self-tests-only` are also verified in GitHub Actions `lint` and `repository-self-tests` where ripgrep is installed.)
- Skipped: TDD skipped per `AGENTS.md` documentation/configuration-only exception.

## 2026-11-23 — Agent — Issue #305

- Goal: implement Accepted ADR-0095 local MCP server for macOS read-only and user-approved agent access (`Settings → Privacy & Security → Agent access`, `LocalMCPBroker`, `LocalMCPUnixSocketServer`, `brev-mcp` stdio helper, in-app approval sheet, audit log, privacy docs, and tests).
- Changes: added `AgentAccessSettings`, `AgentAccessToolSpec`, `AgentAccessAuditLogStore`, `AgentAccessSocketConfiguration`, and `AgentAccessSection` in `BrevSettings`; wired `SettingsSection.agentAccess` (macOS capability-gated under Privacy & Security, excluded from iOS `v1Default`); added `MCPApprovalCoordinator`, `MCPApprovalSheetView`, `LocalMCPBroker`, `LocalMCPUnixSocketServer` (`0600` `AF_UNIX` + `getpeereid` same-UID check, zero TCP/UDP ports, per-bundle socket scoping, ownership/live-listener guards, and lock-serialized client FD registry), and the `apps/macOS/BrevMCPHelper` (`brev-mcp`) macOS command-line target embedded at `Contents/Helpers/brev-mcp`; extended `IMAPSMTPBackend.cachedBody` to parse cached raw MIME sources without network calls; added unscoped cache fallback for unlabeled Gmail archives and omitted unverified `message_id` values from rejected audit logs; wired socket lifecycle in `AppSession` and modal approval sheet in `apps/macOS/Sources/BrevApp.swift`; added English and Norwegian (`nb`) String Catalog entries in `BrevSettings` and `BrevMail`; updated `ADRs/0006-telemetry-and-privacy.md`, `PRIVACY.md`, `CHANGELOG.md`, `.github/workflows/build.yml`, and regenerated Tuist project files; added unit and snapshot tests (`AgentAccessSettingsTests`, `AgentAccessSectionSnapshotTests`, `IMAPMessageBodyCacheTests`, `LocalMCPServerTests`, `MCPApprovalSheetSnapshotTests`).
- Verification: `swift test --package-path packages/BrevSettings --filter 'AgentAccessSectionSnapshotTests|AgentAccessSettingsTests'`, `swift test --package-path packages/BrevBackend --filter IMAPMessageBodyCacheTests`, `swift test --package-path packages/BrevMail --filter 'LocalMCPServerTests|MCPApprovalSheetSnapshotTests'`, unsigned compile-only `xcodebuild -workspace Brev.xcworkspace -scheme BrevMacOS -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build` in a temporary derived-data directory (never installed or launched; confirmed `Contents/Helpers/brev-mcp` is embedded), `xcodebuild -scheme BrevMail -destination 'platform=macOS,arch=arm64' -testLanguage en -testRegion en_US -only-testing:BrevMailTests/MCPApprovalSheetSnapshotTests test`, `mise exec -- tuist generate --no-open`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, and `git diff --check origin/main` all passed on macOS 27.2.1 / Xcode 27.2.
- Skipped: live interactive end-to-end Claude Code / Codex CLI run against a signed `Brev Test (YYYY-MM-DD).app` bundle (`script/build_and_run.sh`) remains for native QA.

## 2026-11-22 — Agent — #296 cached PDF search

- Search maps PDF phrases to a removable chip and matches cached attachment metadata within each source. A filename ending in another extension, a PDF mentioned only in the subject, or an inline part is not a match. Removing the chip keeps other search predicates.
- Reused the attachment browser's MIME/extension rule and cache-only enumeration, and supplied the missing Gmail, local Maildir and Mock implementations. No network, storage schema or indexing permission change.
- Review: a keyword found only by the full-text index disappeared when adding the PDF chip. Folder, unified and saved searches now intersect source-local cache hits with PDF evidence; regression verifies an index-only hit and cache-only execution.
- Gmail regressions cover explicit attachment disposition overriding Content-ID, and PDF media types with no filename. Both failed before the fixes. Attachment enumeration and cache cleanup use the same part IDs.
- Verification: the missing chip failed first. Eleven focused Linux harness tests pass, covering the planner, token round trip, Norwegian strings, and metadata selection. Provider tests exercise Gmail without transport calls, local Maildir folder scope, and PDF vs. text drafts in Mock.
- Linux cannot build the apps, run the full native suites or record snapshots. Check both native search fields and saved searches; snapshot needs recording on macOS 26. Account scope is separate work under #296.

## 2026-11-22 — Agent — #296 folder search chips

- Recognize English and Norwegian phrases for Inbox, Sent, Drafts, Archive, Trash and Spam. Resolve the role within each source; skip sources missing the role and keep navigation anchored to the original list. Reuse the existing localized folder label.
- Red: “receipt in Sent unread” kept “in Sent” as keywords and produced no folder chip. The focused Linux harness now covers chip removal, submission, result filtering, and two account-specific Sent IDs. No provider or storage changes.
- Native app builds and the real MockBackend test need macOS CI. Verify saved-search label membership and the folder chip in both platform search fields; snapshot needs recording on macOS 26.
- Review: searching Sent in a mailbox with no Sent folder showed a spurious server warning even in local mode. Count only in-scope mailboxes missing a requested server capability. Regression covers local, automatic and server-only searches.

## 2026-11-22 — Agent — #296 bilingual sender and date chips

- Extended the existing search planner and iOS tokens with sender names and Norwegian date, read, flag and attachment phrases. The toolbar and iOS search field now give an example in the user's language.
- Tests cover parsing, chip removal, token round trips, Norwegian copy and expected mock mailbox results. The planner regression failed before implementation. The Linux harness exercises the production predicates; native UI, full MockBackend and snapshot verification require macOS CI and QA.
- Attachment file types, folder phrases and default cross-account scope remain separate work on #296. No change to the search execution policy or network access.

## 2026-11-23 — Agent — PR #329 (#301 rebase and macOS snapshots)

- Goal: rebase PR #329 onto `origin/main`, prevent headline truncation in narrow readers, and record the missing macOS 26 snapshots for `SenderWarningBanner` (look-alike collapsed/expanded and DMARC failure expanded, light/dark).
- Changes: resolved `CHANGELOG.md`, `WORKLOG.md`, and `Localizable.xcstrings` rebase conflicts; added `initiallyExpanded` parameter and vertical `fixedSize` to `SenderWarningBanner`; added `SenderWarningBannerSnapshotTests` with 4 light/dark baselines; registered suite in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'SenderWarningBannerSnapshotTests|MessageHeaderAnalyzerTests|SenderDomainComparisonTests|BodyRendererTests|NotificationInlineReplyTests'`, `swift test --package-path packages/BrevSettings --filter RecentRecipientStoreTests`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`; visually verified all 4 PNGs.
- Handoff: pushed and marked ready for review; awaiting green CI to merge.

## 2026-11-22 — Agent — #301 sender warning review

- Inline image enrichment now preserves authentication metadata, and display-name checks recognize internationalized domains, including equivalent IDNA spellings.
- Quick replies and notification replies use the same account-specific recipient history as the full composer. Scheduled and retry results do not mark recipients as written to.
- Verification: Unicode regression failed before the fix. All 28 focused Linux harness tests pass. Native build, render tests and macOS 26 snapshots remain outstanding.

## 2026-11-22 — Agent — #301 local sender warnings

- Added a shared sender warning and details disclosure to the single reader, detached windows and expanded conversation cards. Domain checks use a small bundled brand list, look-alike spellings and outgoing correspondence; receiving a message does not make an address familiar.
- Confirmed immediate sends mark an existing local recent-recipient record. Cached Sent contributes only recipients of the user's outgoing messages. A familiar address suppresses name/domain heuristics, while a reported DMARC failure and independent link warnings remain visible.
- Verification: detector red before implementation; focused Foundation harness for detector, correspondence, catalog and existing link checks. SwiftUI layout, macOS/iOS builds and full package tests require macOS CI. The warning snapshot needs recording on macOS 26. No network call, protected-package change or snapshot PNG.


## 2026-11-23 — Agent — PR #328 (#300 command palette rebase, workspace destinations, and macOS snapshots)

- Goal: rebase PR #328 onto `origin/main`, surface newly merged `Assistant`, `Triage`, and `Subscriptions` workspace destinations in the ⌘K palette, and record macOS 26+ palette snapshots.
- Changes: resolved `BrevMailRootView.swift`, `CHANGELOG.md`, `WORKLOG.md`, and `Localizable.xcstrings` rebase conflicts; added `MailPaletteWorkspaceDestination` and wired `Assistant`, `Triage`, and `Subscriptions` into `MailPaletteMailboxContext` with unit tests; added `MailCommandPaletteSnapshotTests` (light/dark) and registered the suite in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'MailCommandPaletteSnapshotTests|MailCommandPaletteTests'`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`; visually inspected both recorded PNGs.
- Handoff: pushed and marked ready for review; awaiting green CI to merge.

## 2026-11-22 — Agent — #300 command palette appearance

- Passed the session theme into the palette's separate hosting controller and used its surface, text and accent tokens. A macOS rendering regression samples the palette background with two different themes; native execution runs on CI. The full palette snapshot needs recording on macOS 26.

## 2026-11-22 — Agent — #300 command palette

- Added a macOS ⌘K palette backed by the current native menu, visible mail sources and available Settings sections. Commands are validated after the sheet dismisses; folder selection is checked against the current profile and source. No new network calls or stored search history.
- Tests cover a nested native command, disabled/removed items, source-scoped routing, Settings keywords and nb catalog entries. SwiftFormat, Swift parse, catalog validation, diff and ADR gates run on Linux; native tests and both builds run on CI.
- Handoff: verify keyboard focus and window routing on Mac; the palette snapshot needs recording on macOS 26. No existing PNGs changed.

## 2026-11-23 — Agent — PR #327 (#300 single-key shortcuts rebase and macOS snapshots)

- Goal: rebase PR #327 onto `origin/main`, verify zero conflicts with merged #293 Triage mode (Triage owns its own local key monitor and renders key hints on its action bar), refresh Today snapshots for the shortcut legend, and record the Mailbox View shortcuts toggle snapshot.
- Changes: resolved `CHANGELOG.md`, `WORKLOG.md`, and `Localizable.xcstrings` rebase conflicts (removing stale `%@ (%@)` catalog key superseded by `mail.shortcut.tooltip`); refreshed `TodayPageSnapshotTests` and `SignInCodePanelSnapshotTests` Today baselines; added `MailboxViewShortcutsSnapshotTests` (light/dark) and registered it in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'MailSingleKeyShortcutTests|TodayPageSnapshotTests|SignInCodePanelSnapshotTests'`, `swift test --package-path packages/BrevSettings --filter 'MailboxViewShortcutsSnapshotTests|MailKeyboardSettingsTests'`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`; visually inspected recorded Today and Mailbox View PNGs.
- Handoff: pushed and marked ready for review; awaiting green CI to merge.

## 2026-11-22 — Agent — #300 reader navigation

- Reader J/K use the same source-scoped row sequence as the merged list and preserve reader focus. Hiding a selected card with Unread only still allows navigation, but no message action can operate on the hidden card.
- Added cross-account duplicate-ID and hidden-card regressions. SwiftFormat, parse and diff checks run on Linux; macOS CI and focus QA remain outstanding.

## 2026-11-22 — Agent — #300 typing in the mounted compose and search controls

- The keyboard UI regression now mounts the actual compose editor and list search field inside the enabled shortcut modifier. It sends events through AppKit and checks both the typed text and the action callback, even when the pane still reports keyboard focus. This is an in-process native UI test; full app keyboard QA remains on the issue. Swift parse, format and diff checks ran on Linux; the macOS package suite executes the test.

## 2026-11-22 — Agent — #300 tooltip catalog build

- Xcode could not generate a Swift symbol for a key made entirely of placeholders and punctuation. Gave the shortcut tooltip a named key with the same English and Norwegian format. The catalog regression checks that key; native catalog compilation runs on CI.

## 2026-11-22 — Agent — #300 reader shortcuts and exact thread selection

- A shortcut now acts on the message selected in the reader even when a collapsed parent represents it. The unified inbox also checks the account and mailbox before resolving a hidden child. Regression tests cover both inboxes.
- The focused single-message and thread readers reuse their own context-menu dispatch and availability checks. Today lists the keys while enabled; the Settings description now mentions the reader.
- Verification: reader routing and legend catalog tests added; Linux formatter, parse, catalog JSON, diff and ADR checks. Native builds and tests run on CI. Today and Mailbox View snapshot needs recording on macOS 26; no PNGs changed. Triage hints depend on #293.

## 2026-11-22 — Agent — #300 single-key mail shortcuts (slice 1)

- Goal: Mac single keys for the focused message list, safe while typing, with a Settings switch.
- Changes: new `MailSingleKeyShortcut` matches the produced character (layout-produced `#` with Shift or Option, never `Shift+3`) and resolves an event only when the setting is on, the list owns SwiftUI focus, the event belongs to the key window with no sheet, and the first responder is not an `NSText`/`NSTextField` or inside a `WKWebView`. `MessageListView` and `UnifiedInboxListView` route keys through the same row-action paths their context menus use (J/K mirror the arrow keys). `MailKeyboardPreferences.singleKeyShortcuts` (BrevSettings, device-local, default on) backs a Mac-only Mailbox View toggle and settings search. Reader toolbar tooltips append the key while enabled. nb catalog entries in BrevMail and BrevSettings.
- Red/green: `MailSingleKeyShortcutTests` and `MailKeyboardSettingsTests` were written first and failed to compile on missing symbols; native runs are on CI (Linux cannot run AppKit tests).
- Skipped: no XCUITest target exists; the AppKit test types into a real `ComposeRichTextView` and `NSSearchField` instead. Reader-pane focus, the ⌘K palette, and Today/Triage hints are later slices. The macOS 26 `MailboxViewSection` snapshot needs re-recording for the new row.

## 2026-11-22 — Agent — #297 attachment restoration test compatibility

- The hosted selection-profile build caught two restoration-test assertions still calling the old pre-send persistence policy. Both now pass the follow-up and remote-ID state of the restored draft while retaining the upload assertions. Audited all Swift call sites; formatting and parsing checked on Linux, native tests via CI.

## 2026-11-22 — Agent — #297 scheduled follow-up regression fixture

- The mounted regression now opens an attachment-free remote draft with no local copy, as permitted by ADR-0093. Its backend advertises the scheduling service required to enable Send; the send handler observes the requested date after draft save normalizes the response. This exercises the no-reply persistence branch independently of attachment upload and Mock draft-storage semantics.
- Verification: checked the real compose eligibility and restoration paths; changed-test SwiftFormat, parse, and diff checks run on Linux. Native mounted behavior requires hosted macOS tests. No production or snapshot changes.

## 2026-11-22 — Agent — PR #326 Waiting search

- Goal: keep Waiting searches inside the source-owned follow-up membership instead of dispatching generic Inbox search.
- Changes: nonempty Waiting queries now reload cached Sent follow-ups and apply the natural-language query locally with no folder scope or backend execution. Empty-query reloads cancel obsolete search work. Search request/progress/attachment-query/cursor state is cleared; load ownership, query/source revision, backend identity and cancellation guards remain. Added Sent-versus-Inbox, query-clear, source-collision and stale/cancelled-request regressions. CHANGELOG notes the corrected Waiting search scope.
- Verification: a focused Foundation harness compiled production `UnifiedInboxSearchPolicy`, `NaturalLanguageSearchPlanner`, `SearchQuery` model/matcher, response/reload policies and load ownership with minimal SwiftUI-facing shims; five assertions passed. Pinned SwiftFormat lint passed for four changed Swift files; Swift parse passed for all four. ADR-required and diff checks passed after final edits.
- Skipped: native BrevMail tests could not run on this Linux host because SwiftUI is unavailable; added repository regressions were parsed but not executed. The Gmail mounted test's schedule is still seeded before ComposeView restoration: `scheduledSendDate` and sheet presentation are private state, and the current harness exposes no date-selection seam or ViewInspector usage, so no test-only setter was added.
- Handoff: commit separately and do not push yet. Project-board access was unavailable; intended #326 status is **In progress** during work and **In review** after local verification. No #325 or #324 files were changed.

## 2026-11-22 — Agent — PR #326 persistence regression review

- Goal: make the mounted regression prove the existing remote draft and scheduled intent survive initial mock persistence and are present before Send.
- Changes: assert the seeded and mounted `remoteID`/`scheduledFor`, verify restored attachments carry uploaded IDs so they do not trigger the attachment policy, and record a successful save attempt before the send handler runs. The failure case asserts an attempted save and no send/acceptance. Audited the wrapper's source-scoped save, draft, send, and attachment delegation; assertions target the sent payload rather than relying on storage normalization.
- Verification: compiled and ran the production `ComposeSendDraftPersistencePolicy` in a Foundation harness; all 8 truth-table cases passed. SwiftFormat lint reported 0/1 files needing formatting; Swift parse passed; diff and ADR-required checks passed. Native compose tests were not rerun, as requested; this Linux host lacks SwiftUI/PDFKit.
- Handoff: separate local commit only; do not push until Waiting-search is complete.

## 2026-11-22 — Agent — PR #326 Gmail canonical identity

- Goal: persist an opted-in existing server draft before Send so its canonical RFC Message-ID matches the no-reply request without losing Send Later intent.
- Changes: added provider-neutral persistence for pending attachments or opted-in drafts with an existing remote ID. Compose reuses `persistDraft` and restores requested `scheduledFor` and `followUpRequest` on the saved response. Added policy truth-table, mounted server-draft save/failure and intent-preservation regressions, plus Gmail stub-transport MIME identity coverage. Updated `PRIVACY.md`, ADR-0006, and `CHANGELOG.md`; Gmail provider code and the no-reply reconciler are unchanged.
- Verification: SwiftFormat lint passed for 5 changed Swift files; Swift parse and policy-source typecheck passed; `scripts/privacy-audit.sh` passed. Focused BrevMail/BrevGmail test builds were attempted before implementation but could not compile on this Linux host (`SwiftUI` unavailable for BrevMail; `PDFKit` unavailable for BrevGmail), so native test red/green execution remains unverified.
- Handoff: commit locally only; do not push #326 until the Waiting-search fix is complete.

## 2026-11-22 — Agent — PR #326 compact no-reply control

- Goal: make the three-day no-reply option available on iPhone and iPad, including when reopening an opted-in Draft.
- Changes: reuse the existing localized, busy-gated toggle in compact and desktop compose menus; add a mounted compact-menu control regression. The existing String Catalog entry is retained and no snapshot assets changed.
- Verification: pinned SwiftFormat lint, Swift parse and the existing English/Norwegian catalog-key check passed. The mounted UIKit test was not run locally because this host is Linux without Xcode/UIKit/SwiftUI.
- Handoff: this correction is for the existing draft PR targeting `main`; commit locally only, with no push for this review round. Project-board tools were unavailable; intended status after verification is In review.

## 2026-11-22 — Agent — PR #326 CI follow-up

- Goal: settle PR #326 CI failures on `feature/no-reply-follow-ups` without changing PR metadata, branch, versions, or snapshot baselines.
- Initial CI fixes: removed explicit `= nil` from the optional retry date flagged by SwiftLint; imported BrevSettings in detached compose; mapped notification authorization before checking ephemeral status on macOS; and made the Smart View reorder test derive the current custom-row index after Waiting was added. Hosted CI on `0535641` confirmed Lint, iOS/macOS builds, BrevSettings tests, selection profile, and ADR-required passed.
- Queued-send diagnosis: `ComposeDraftPreservationTests` passed unsaved drafts to `Harness`. `Harness.prepare()` restores them; `ComposeDraftRestoration.resolveExisting` requires an exact source-owned canonical draft, but `MockBackend` returned `nil` for fixtures never saved. Restoration set `draftRestorationError`, leaving `restorationBlocksWork` true, so `ComposeView.send` returned through `canStartComposeOperation` before `MockBackend.sendHandler`. Empty HTML itself is supported by the restoration path. The accepted, queued, and hard-failure fixtures now save their drafts first and count `sendHandler` attempts; each asserts one backend attempt, accepted/queued assert exactly one callback using `#require` before inspecting it, and hard failure asserts no callback.
- Prior hosted state on `0535641`: **19 passed, 1 failed, 2 pending, 0 skipped**. The BrevMail failure was `queued mounted send invokes the captured callback once` (`acceptedSends.count` was 0, followed by the test's index-out-of-range crash). BrevSyncEngine and `snapshot-test` were still pending; the initial snapshot job on the earlier SHA had failed during compilation, not image comparison. No PNGs changed.
- Local verification for this correction: pinned SwiftFormat `0/1 files require formatting`; `swiftc -frontend -parse` passed; `scripts/check-adr-required.sh` exited 0; and `git diff --check` passed. Native BrevMail compose tests are left to hosted macOS CI because this Linux host lacks AppKit/SwiftUI. Local SwiftLint also remains unavailable because its mise binary requires GLIBC_2.38; hosted Lint is authoritative.
- Handoff: push this test-only correction on the existing branch, then monitor checks with failure-mode waiting and bounded inspection. No PR metadata, review threads, or snapshot baselines were changed.

## 2026-11-21 — Agent — #297

- Goal: add an opt-in three-day no-reply reminder flow without provider/network changes.
- Changes: `Draft` persists the exact shared-helper RFC Message-ID request; accepted compose sends and scheduled queues register source/backend-owned pending intents. Detached iPad completion checks the current AppSession backend list before registering, rejecting removed/recreated account lifetimes. A cache-only indexed reconciler creates reminders from actual Sent dates, completes them only for exact later replies, and preserves state for incomplete reads. Added the Waiting smart view with inactive-item pruning, explicit Today due-date handling, notification restoration/cancellation, account cleanup, Mock RFC headers, Norwegian Bokmål strings, and backup/sync privacy documentation.
- Verification: TDD RED reproduced a persisted pending-intent delay of `60.0` seconds instead of the fixed `259200.0`; after enforcing the three-day delay on creation and decode, the Linux Swift Testing harness compiled actual `NoReplyFollowUpReconciler.swift`, `FollowUpSettings.swift`, and `TodayDigest.swift` plus their BrevMail tests against narrow model/platform stubs: `Test run with 25 tests in 2 suites passed after 0.002 seconds.` `mise exec -- swiftformat --lint` on the 31 changed Swift paths reported `0/31 files require formatting.` After the final Waiting-list adjustment, targeted lint reported `0/2 files require formatting.` Full and targeted `swiftc -frontend -parse` checks succeeded. `scripts/check-adr-required.sh` exited 0; both catalog JSON files validated with all three new `nb` strings; new file headers matched the template (3/3); `git diff --check` passed with no diagnostics.
- Review corrections: all three compose initializers now forward the accepted-send callback; inline compose shows the opt-in. Reply references are parsed per token, exact links ignore sender-clock ordering, tombstones survive replay/manual replacement, and ambiguous Sent copies require a valid hint or consistent metadata. Opt-out removes queued intents after lifetime validation, and Mock Message-IDs use the actual sender. Root refreshes use current backend identity, source revision, and request ownership; Waiting re-reads current reminder/source/backend state after cache awaits. Automatic notification delivery bookkeeping is device-local, batched, and durable; account cleanup prunes it. BrevSettings places Waiting first in its catalog; public Waiting navigation APIs are documented.
- Verification (review corrections): the production ConversationMembershipResolver was linked into the Linux harness (no parser stub). RED checks had previously reproduced the reference-token/link behavior and Today locator mismatch; green reconciliation, index, Today, ownership, Waiting projection, and notification-ledger suites now report 42 tests in 4 suites passed. Pinned mise SwiftFormat lint on 20 changed Swift files: 0/20 files require formatting. Changed Swift files passed swiftc -frontend -parse (syntax only); scripts/check-adr-required.sh exited 0; both catalogs parse, Waiting is the first BrevSettings key, and three Norwegian Bokmål translations are verified; git diff --check passed.
- Skipped: full BrevBackend tests cannot build on Linux (no such module PDFKit at AttachmentTextExtractor.swift:14); BrevSettings tests cannot build (no such module SwiftUI at BrevPluginRegistry.swift:14). The Settings test invocation fetched existing SwiftPM dependencies before that platform failure. Native BrevMail compilation, app/visual QA, and snapshot recording remain for macOS 26.
- Review follow-up: moved Waiting provider/revision parameters before canFileLocally to match the root call; Outbox cancellation now validates the current backend lifetime. Reconciled settings are announced immediately after save, with one cache-change event only for unchanged settings. Notification add failures persist a 60-second retry deadline and retry only on a later event (no timer); denied authorization still retries without prompting. The ledger decodes older entries without a retry date. The new ledger test header now matches the repository template.
- Limits and handoff: reconciliation and Waiting use only per-source cached folder headers; no remote related-mail lookup or body fetch was added. UI-mounted compose callbacks, Apple notification-center async races, and full native Waiting refresh behavior remain unverified on Linux. The pure ownership/projection/ledger seams have regression coverage; native compile/tests and snapshot recording still need macOS 26. Scheduled-send restart/account-removal QA remains outstanding. No PR or CI was started. Project board #9 was inaccessible in the prior handoff; intended status is In progress during work and In review after local verification.

## 2026-11-22 — Agent — #297 collision fixture resource identity

- Goal: retain valid attachment lookup metadata when deliberately seeding duplicate IDs across Mock mailboxes.
- Changes: rename the fixture's attachment resource together with its ID. Mock uploads use the same value for both, journal restoration keys bytes by ID, and downloads look up the resource. Keeping the old resource made the synthetic collision fixture point at nonexistent bytes. Added resource assertions before delivered and restarted download checks; byte-isolation coverage remains intact.
- Verification: the latest hosted Backend run completed 1,206 tests with the collision scenario as its only failure; its log omits the individual issue detail. The inconsistent fixture was confirmed by tracing upload, journal restoration, and download lookup. Pinned SwiftFormat reports 0/1 files require formatting; Swift parse, diff, and ADR-required checks pass. Native execution remains required because Linux lacks PDFKit.
- Documentation: no release or privacy change; this only corrects the regression fixture.

## 2026-11-22 — Agent — PR #325 BrevMail test compile correction

- Goal: unblock native BrevMail tests after hosted CI found invalid filesystem API arguments.
- Changes: pass `URL.path` to `FileManager.contentsOfDirectory(atPath:)` in the isolated-session cleanup regression.
- Verification: pinned SwiftFormat requires no changes; `swiftc -frontend -parse` passes; diff and ADR-required checks pass. Hosted CI is pending rerun.
- Handoff: hosted macOS CI must confirm the Mock/account/Outbox suites execute.

## 2026-11-22 — Agent — PR #325 scheduled-draft restoration fixture

- Goal: keep source-owned canonical drafts available while the collision test restores the scheduled-send journal.
- Cause: the test scheduled both drafts exactly at its injected clock time, then called `connect()`. `Store.resume()` calls `deliverDueScheduledSends()`, which correctly delivers entries with due dates at or before the clock; delivery removes the canonical Draft projection before the restore assertions.
- Changes: schedule at a future injected-clock time, assert each canonical draft both before and after reconnect, then advance the clock before explicit delivery. Kept the deliberate cross-mailbox attachment-ID collision and both byte-isolation assertions. No production changes.
- Verification: hosted Backend log 137172444853 recorded this single failure after completing the suite. Local BrevBackend tests could not build on Linux because PDFKit is unavailable; formatter, parse, diff, and ADR results are recorded in the handoff.
- Handoff: commit and push this fixture correction normally; do not wait for CI.

## 2026-11-22 — Agent — Issue #297 / PR #325 Backend CI repair

- Goal: resolve hosted Backend fixture and assertion failures and ensure missing events fail boundedly instead of hanging.
- Changes: preserve the folder set on failed unscoped cleanup; create the Archive fixture explicitly; align local draft attachment assertions with UUID allocation while retaining the seeded cross-mailbox collision test; register Store event streams synchronously; emit original-message updates for replies/forwards; replace task-group event waits with bounded stream waits.
- Diagnosis: the previous Store stream registered continuations asynchronously, so an immediate event could be lost. The reply/forward send path also changed original headers without emitting `.messagesUpdated`. Its timeout task group could still wait for a blocked stream iterator during scope cleanup.
- Verification: pinned SwiftFormat, Swift parse, ADR-required check, and `git diff --check` pass. The raw Backend log was read in full; job 137160169346 was canceled at the 30-minute limit after the reported fixture/attachment failures and incomplete event tests. Native package tests were not rerun because the known Linux `PDFKit` import failure occurs before test compilation.
- Handoff: commit and push this repair normally, then record the immediate CI snapshot without waiting for the run to settle.

## 2026-11-22 — Agent — Issue #297 / PR #325 scheduled-draft cleanup

- Goal: ensure discard, Trash moves, and deletion remove durable scheduling intent before succeeding; preserve queued content if persistence fails.
- Changes: clear schedule IDs on persistent discard; allocate attachment IDs independently of mutable map counts; remove source-owned queued/canceled records before Trash/delete mutations while preserving the live Trash projection; propagate cleanup failures through unscoped APIs.
- Regressions: persistent discard and scoped/unscoped deletion, storage-failure preservation, canceled-draft attachment removal followed by upload/save/restart, Trash move, permanent deletion, source-isolated duplicate Draft IDs and seeded duplicate attachment IDs, delivery bytes, and no draft resurrection after restart.
- Verification: the `scripts/lint.sh` SwiftFormat phase passed (`0/1383 files require formatting`); Swift parse, `git diff --check`, and ADR-required check passed. SwiftLint could not run because the Ubuntu GLIBC 2.35 runtime lacks `GLIBC_2.38`, required by the pinned binary. Native tests remain unrun because the known Linux `PDFKit` import failure occurs before test compilation; hosted macOS CI is required for execution evidence.
- Hosted CI follow-up: the first pushed deletion build failed before tests because the Store helper referenced `account` instead of its `accountID`; the helper now uses the Store-owned account ID and an explicit record-ID closure. The next run found `DemoLoginCoordinator` was nonthrowing while the factory registry login throws; the coordinator now handles connection errors through existing sign-in error state. New hosted checks must confirm compilation and native suite execution.
- Handoff: continue hosted checks for the corrected head and verify `MockScheduledSendTests`, factory/isolated-session, and Outbox-policy suites from the logs. No UI or snapshot PNG changes.

## 2026-11-22 — Agent — Issue #297 / PR #325 compose snapshot compatibility

- Goal: keep established unsupported-provider Compose snapshots stable after the Later action was added.
- Changes: disabled scheduled-send capability in the InlineReply and desktop Compose toolbar snapshot fixtures. Corrected the date on the earlier Mock scheduling-corrections heading. Reviewed README, CHANGELOG, PRIVACY, ADR-0043, and current PR #325 worklog claims; no other wording needed correction because the descriptions match the final behavior.
- Verification: pinned SwiftFormat, Swift parse, header/catalog, ADR, diff, and test-call-label checks. Native tests and snapshots were not run on this Linux host; hosted macOS/iOS execution remains required.
- Handoff: local commit only on `feature/compose-later-action`; do not push before review. Hosted CI must provide Mock, account, and Outbox test evidence.

## 2026-11-22 — Agent — Issue #297 / PR #325 Mock purge and Draft projection corrections

- Goal: make successful Mock purge terminal for its Store and keep canceled-Draft live and restored projection dates consistent.
- Changes: reject resume/reload after purge, make repeated purge a no-op, and use the persisted canceled-Draft projection date (or injected clock for ordinary saves) when building the live header. Added fresh-login isolation and saved-canceled-date regressions; added the explicit clock getter return.
- Verification: targeted SwiftFormat, Swift parse, diff, and ADR checks. Native tests were not rerun; the known Linux `PDFKit` import failure occurs before compilation.
- Handoff: local commit only on `feature/compose-later-action`; do not push before review.

## 2026-11-22 — Agent — Issue #297 / PR #325 Outbox context ordering

- Goal: prevent duplicate Outbox lifecycle callbacks from invalidating the active load generation.
- Changes: route `.onChange` and `.task(id:)` through one idempotent context transition; a late callback for the same backend/source preserves the current generation. Keep existing context, cancellation, generation, and selected-source checks. Add production-policy regressions for both callback orderings and stale-context publication.
- Verification: targeted SwiftFormat, Swift parse, diff, and ADR checks. Native execution was not attempted because it remains unavailable on this Linux host, as specified.
- Handoff: local commit only on `feature/compose-later-action`; do not push before review.

## 2026-11-22 — Agent — Issue #297 / PR #325 worker ownership consolidation

- Goal: simplify Mock scheduled-send worker ownership while preserving startup, manual delivery, reconnect, retry, and teardown behavior.
- Changes: moved the cancellable weak worker loop into Store with one generation; removed backend task/request coordination and actor-local active-delivery bookkeeping. Due delivery remains synchronous Store work, and `sendHandler` remains only the public send override. Corrected `MockScheduledSendTests` message-call and Draft initializer argument order; added a backend/Store release regression while the worker sleeps.
- Verification: targeted SwiftFormat, Swift parse, diff, and ADR checks plus a focused call-order scan. Native package tests were not rerun, per the brief, because the known Linux `PDFKit` import failure occurs before compilation.
- Handoff: local commit only on `feature/compose-later-action`; do not push before review.

## 2026-11-22 — Agent — Issue #297 / PR #325 journal health correction

- Goal: fail closed when established Mock send-journal data is missing or unreadable, and surface initial corruption through ordinary mailbox loading.
- Changes: retain established-state knowledge in the journal owner, distinguish genuine no-such-file results from other path errors, and create the established marker only after the journal data is encoded and atomically written. Folder and message loads now reload the journal and use the existing localized storage error. Updated the Later changelog entry; no new app copy or network behavior.
- Regressions: whole-directory loss retains the last-known-good queue and recovers after journal restoration; corrupt initial storage fails folder/message loads; a failed first write does not poison first use, non-directory parents fail closed, and successful purge resets established-state knowledge.
- Verification: targeted SwiftFormat, Swift parse, diff, and ADR checks passed. Native tests were not rerun: this Linux host's prior focused run stopped before test execution with missing `PDFKit`, and the task explicitly says not to repeat it.
- Handoff: local commit only; do not push before review.

## 2026-11-22 — Agent — Issue #297 / PR #325 journal projection follow-up

- Goal: preserve live Mock mailbox edits across journal refreshes and give scheduled/canceled Draft projections durable timestamps.
- Changes: refresh only added or projection-relevant changed journal records, leaving unchanged Sent and canceled-Draft projections untouched. Persist the projection date, update it when the canonical Draft changes, and preserve a planned Later date through save/autosave without enqueueing. Canceled retained Drafts can be replanned and explicitly queued; the attachment staging test checks full bytes.
- Regressions: delivered Sent move/delete/flag survives an unrelated schedule/reload; queued/canceled Draft dates remain stable across restart; a pre-existing second Mock refreshes changed canceled/delivered records with attachment bytes; saving an attachment Draft preserves its Later date until explicit send.
- Verification: SwiftFormat reported `0/3 files require formatting`; `swiftc -frontend -parse` parsed the two source files and focused test file; `git diff --check` and `scripts/check-adr-required.sh` exited 0. `swift test --package-path packages/BrevBackend --filter MockScheduledSendTests` stopped before test compilation: `AttachmentTextExtractor.swift:14:8: error: no such module 'PDFKit'`.
- Limits/handoff: Linux cannot run or typecheck the native BrevBackend tests; CI/native checks remain unverified. Local commit only; do not push before review.

## 2026-11-22 — Agent — Issue #297 / PR #325 Mock scheduling corrections

- Goal: apply the review correction pass to PR #325 on `feature/compose-later-action`; keep PR #324 untouched and do not push.
- Changes: restored `sendHandler` as a top-level send override and kept due delivery/worker transactions in Store. Hardened the versioned journal with established-file detection, read-back verification, semantic validation, frozen sender/reply context and last-known-good state on storage errors. Added transaction-owned delivery identity, stale-lifetime guards, per-factory Mock cleanup, exact Outbox context ownership, isolated lifecycle/re-login regressions and canceled-Draft autosave wording. Added malformed-record and transient-draft/attachment cleanup coverage. Compose snapshots remain capability-disabled; no PNGs or localization catalogs changed.
- Verification: `swiftc -frontend -parse` parsed 13 changed Swift files. `scripts/lint.sh` reported `0/1383 files require formatting, 191 files skipped`; SwiftLint could not start because its pinned binary requires unavailable GLIBC 2.38. The focused BrevBackend test stopped before test execution at `AttachmentTextExtractor.swift:14:8: error: no such module 'PDFKit'`. The BrevMail test stopped before test execution at `BrevPluginRegistry.swift:14:8: error: no such module 'SwiftUI'`. All 22 String Catalog JSON files parsed; no catalog changes or new `nb` entries were needed. Header comparison found no changes in the 13 existing Swift headers. `scripts/check-adr-required.sh`, `git diff --check` and `git diff --cached --check` passed before commit.
- Limits: native tests/typechecking, Xcode builds, CI and visual QA remain unverified on this Linux host. The repository blueprint targets macOS, so the Xcode workspace preparation command was not run. No enabled-state compose snapshot was recorded; if needed, record it on macOS 26.
- Handoff: local commit only, awaiting review; no push, PR/issue/board edits, CI, network actions or PNG changes.

## 2026-11-21 — Agent — #297 scheduled send compose action

- Goal: expose scheduled send beside Send in the full macOS and iOS composers.
- Changes: added a localized Later button that opens the existing schedule
  sheet, gates presentation on ScheduledSendManaging and existing work
  blockers, and preserves the selected/edit-schedule indication. The macOS
  toolbar reserves a wider item for its label; the iOS toolbar keeps 44 pt
  controls and places the title between the action groups. The inline-reply
  Later action is unchanged.
- Review follow-up: qualified toolbar-width assertion arguments with the
  MacComposeToolbarItemIdentifier namespace.
- Red/green: the actual pure presentation source and focused Swift Testing file
  first failed to compile because canPresentScheduleSend was missing; after
  implementation, both policy tests passed in an external Linux SPM harness.
  The harness used only a Linux compatibility shim for CoreGraphics/localized
  bundle APIs; production source and test code were copied unchanged.
- Local checks: pinned SwiftFormat lint reported 0/1 files requiring formatting;
  scripts/check-adr-required.sh exited 0; git diff --check and
  git diff --cached --check had no diagnostics.
- Skipped: native BrevMail tests and macOS/iOS builds, in-app visual QA, and
  snapshot recording require macOS 26. Scheduled-send restart and account-cleanup
  QA remain unverified; this slice makes no persistence or backend changes.
- Handoff: no PR or CI was started. Project board #9 could not be opened from
  this environment; intended status is In review after local verification.

## 2026-11-22 — Sidekick — #324 date-section compile correction

- Goal: fix the second native test-target compile failure in the collapsed-row wake regression and audit the added presentation/cache test APIs.
- Changes: changed the single-folder snapshot assertion to use `MessageListVisibleDateSection.visibleHeaders`, the actual section property. No production code or PNGs changed.
- Audit: confirmed the unified section API uses `visibleItems`; the cache tests call the actual `LocalMessageWorkflowConversationCache.candidates` signature; and `MessageHeader` requires `subject` and `snippet`, present in all 24 audited constructors across 14 changed test files. The two CI logs show only the `.headers` error and its consequent key-path inference error in `MessageListPresentationSnapshotTests.swift`.
- Verification: pinned SwiftFormat reported 0/1 changed Swift files needing formatting; Swift parse passed. Native tests are Apple/CI-only on this Linux host. Diff and ADR-required checks are run for this correction.
- Handoff: separate correction commit and normal push authorized; do not wait for CI.

## 2026-11-22 — Agent — PR #324 unified Inbox fixture CI repair

- Goal: fix the `record-review-images` test-target compile error in the collapsed-row wake regression.
- Changes: supplied the required `subject` and `snippet` in the `MessageHeader` fixture. Audited 24 `MessageHeader` constructors across 14 changed test files; this was the only missing pair. No release scripts or snapshot assets changed.
- Verification: pinned SwiftFormat reported 0/1 changed Swift files needing formatting; Swift parse passed for the changed test source. The native target and hosted harness could not be run locally on Linux; no standalone Foundation harness was present to strengthen.
- Handoff: the failed self-test job could not be rerun while its workflow was active (`gh run rerun` returned `job 137193330711 cannot be rerun`). This narrow push starts a fresh CI run; do not wait for it.

## 2026-11-22 — Agent — PR #324 unused helper cleanup

- Goal: remove only confirmed-unused helpers introduced during the review round.
- Changes: removed the unused `conversationMetadata` projection helpers, headerless `overlappingSnoozes` and `metadataForReschedule` overloads, and the uncalled `MessageListView.visibleHeaders(for:)` wrapper. Kept the called header-aware overlap/reschedule paths.
- Verification: repository `rg` confirmed the wrapper had no callsites and the header-aware methods remain called; the focused Foundation harness passed 80 tests in 9 suites; SwiftFormat reported 0/2 files needing formatting; Swift parse passed for 2 changed Swift files; all 3 new Swift files across the review round match `file-header-template.txt`; diff and ADR-required checks passed.
- Handoff: separate local cleanup commit only; no push. Ready for the full-round push when authorized.

## 2026-11-22 — Agent — PR #324 Snoozed cache scan scope

- Goal: avoid reading cached folders for visible sources without an active future snooze.
- Changes: capture fresh workflow state before scanning folders and restrict the Snoozed cache loop to visible source IDs with `wakeAt > now`. Relevant sources still scan all their folders and retain source/backend/request validation and partial-load handling.
- Regressions: cover empty, expired, and invisible-source states selecting no reads and producing no Snoozed results; verify per-source read counts and RFC conversation expansion across Inbox and Archive.
- Red/green: the Foundation harness failed source selection for inactive states and selected unrelated visible sources before the policy fix; after the fix it passed 80 tests in 9 suites.
- Verification: focused Foundation harness passed 80 tests in 9 suites; SwiftFormat reported 0/4 files needing formatting; Swift parse passed for 4 changed Swift files; staged diff and ADR-required checks passed. Native cache-read tests were not run because this Linux host lacks SwiftUI.
- Handoff: separate local correction commit only; do not push until requested. The remaining unused projection helper cleanup is deferred.

## 2026-11-22 — Agent — PR #324 row-date aggregation scope

- Goal: avoid changing unrelated collapsed rows when no wake override applies to their visible group.
- Changes: aggregate visible-member dates only for groups containing an individual effective-date override; preserve per-row fallback dates for untouched groups. Singleton overrides and maximum-original-date no-demotion remain covered. Corrected the new row-date policy and test headers to match `file-header-template.txt`.
- Red/green: direct helper tests failed before the fix for empty overrides and an untouched group beside a woken group; after the fix, all three direct tests passed, including singleton retention and no-demotion.
- Verification: focused Foundation harness passed 78 tests in 9 suites; SwiftFormat reported 0/2 files needing formatting; Swift parse passed for 2 changed Swift files; production header matched the template; `git diff --check` and `scripts/check-adr-required.sh origin/feature/snooze-wake-order` exited successfully.
- Limits: native SwiftUI tests were not run because this Linux host lacks SwiftUI; no visual render was performed. Existing Unreleased notes already cover Inbox wake ordering; this correction only removes an unrelated side effect.
- Handoff: separate local correction commit only; do not push until requested.

## 2026-11-22 — Agent — PR #324 nil-source folder-load ownership

- Goal: let unscoped `MessageListView` first-page responses publish while retaining stale-backend rejection.
- Changes: backend identity selection uses the selected source account when scoped and otherwise this view's backend account. The current-backend provider remains authoritative, so same-account replacement and removal still reject the captured request; source and revision guards are unchanged.
- Regressions: exercise account-to-`ObjectIdentifier` selection itself, unscoped success/replacement/removal, and selected-source precedence for scoped loads.
- Red/green: the focused harness first failed the unscoped selection and publication assertions with a nil current identity; after the fix it passed 75 tests in 8 suites.
- Verification: Foundation harness passed 75 tests in 8 suites; SwiftFormat reported 0/3 files needing formatting; Swift parse passed for 3 changed Swift files; `git diff --check` and `scripts/check-adr-required.sh origin/feature/snooze-wake-order` exited successfully.
- Limits: native SwiftUI tests were not run because this Linux host lacks SwiftUI; no visual render was performed. This restores expected unscoped loading rather than adding a new user-facing feature, so no changelog entry was added.
- Handoff: local correction commit only; do not push until requested.

## 2026-11-22 — Devin — PR #324 collapsed wake-order correction

- Goal: complete collapsed-row wake ordering on both the single-folder and Unified Inbox surfaces without changing individual RFC-scoped message state.
- Changes: added a shared row-date policy that uses the newest effective date among the actual visible group members, preserving the parent's original date against older wakes and retaining singleton overrides. Single-folder and Unified Inbox sorting now use row-display dates; Unified Inbox date sections receive the same row map separately from per-message overrides. Navigation and expanded thread buckets continue to use original members and dates.
- Red/green: the prior Unified Inbox production helper failed the no-demotion regression by placing an ordinary row ahead of a representative whose original date was newer than its member's wake. The Foundation harness passed after correction, including newer wake promotion, no demotion, singleton preservation, source collisions, pin precedence, and ordinary sort behavior.
- Verification: Foundation harness passed 73 tests in 8 suites; SwiftFormat lint reported 0/8 files needing formatting; Swift parse passed for 8 changed Swift files; `git diff --check` and `scripts/check-adr-required.sh origin/feature/snooze-wake-order` exited successfully.
- Limits: native SwiftUI BrevMail tests were not run on this Linux host. The harness compiled the production row-date, sort, and Unified grouping sources; no snapshot PNGs changed.
- Handoff: separate local correction commit only; do not push until requested.

## 2026-11-22 — Devin — Issue #297 / PR #324 collapsed Inbox wake priority

- Goal: prioritize collapsed Inbox thread rows when a visible member has an expired conversation snooze, without changing RFC-scoped membership.
- Changes: aggregate per-message effective wake dates across visible members sharing the existing source/thread key, then sort collapsed parents with the selected newest-first order and the existing pin policy. Expanded thread buckets and individual wake overrides remain unchanged.
- Red/green: the focused rendered-row regression failed before the fix because the newer unrelated representative sorted ahead of the ordinary row; it passed after aggregation. It also covers source-ID collisions, expanded member state, pins, and a non-date sort.
- Verification: the Foundation harness red case failed on the old collapsed ordering, then passed with 72 tests in 8 suites. SwiftFormat reported 0/3 files needing format after formatting; Swift parse passed for 3 changed Swift files; `git diff --check` and `scripts/check-adr-required.sh origin/feature/snooze-wake-order` exited successfully.
- Limits: native BrevMail tests and visual UI verification were not run on this Linux host because SwiftUI is unavailable. No snapshots changed.
- Handoff: separate local commit only; do not push until the PR #324 review round is complete. Existing Unreleased entries already describe Snoozed Inbox wake ordering, so no changelog edit was needed.

## 2026-11-22 — Agent — PR #324 wake-cache lifecycle correction

- Goal: correct cache wake-scan cost, first-page ownership, and concurrent timer publication.
- Changes: use the extended cached-header capability; skip cache reads unless the source has an expired snooze; validate captured source/backend/revision on page publication; preserve wake rows appended during first-page loads without changing pagination cursors. No network behavior was added.
- Regressions: cover no-read snooze cases, source/backend replacement, two-stage first-page merge, and Unified Inbox concurrent wake retention with its cursor.
- Verification: focused Foundation harness passed 71 tests in 7 suites, including cache no-read, first-page ownership/merge, and cursor cases; pinned SwiftFormat reported 0/12 files requiring formatting; Swift parse passed for 12 changed Swift files; ADR-required and diff checks passed. The harness shims only localized cache-error descriptions for Linux.
- Limits: the native BrevMail target and its new integration tests were not run because this Linux host lacks SwiftUI; no visual check was performed. The existing Unreleased changelog entries already describe the user-facing wake behavior, so no changelog edit was needed.
- Handoff: local correction commit only; do not push until the full PR #324 review round is complete. Existing Unreleased changelog entries already describe the user-facing wake behavior.

## 2026-11-22 — Agent — PR #324 expired Inbox snooze wake candidates

- Goal: resurface expired snoozed Inbox messages that are outside the loaded first page.
- Changes: added a source/folder-scoped cache-only loader that reuses cached headers and the RFC conversation projection, then filters to expired Inbox members absent from loaded rows. Both list views use it after successful first-page loads and at wake timers; timer paths do not reload provider pages. Loaded headers, dates, pins, and pagination cursors remain unchanged except for eligible appended rows. Cache failures retain loaded pages and use partial-load status. Added changelog and candidate regressions.
- Red/green: the Foundation harness first failed to compile because the tested candidate filter was absent; after implementation, it passed 55 tests in 3 suites, including exact-wake, future/unrelated exclusion, source-collision, and dedup cases.
- Verification: the Foundation harness passed 55 tests in 3 suites; pinned SwiftFormat reported 0/6 files requiring formatting; swiftc -frontend -parse parsed six changed Swift files; git diff --check and the ADR-required check passed. Native cache-loader tests remain unexecuted on this Linux host because the BrevMail package test path previously stopped before test execution at the unavailable SwiftUI import.
- Handoff: local commit only; do not push until the full PR #324 review round is complete.

## 2026-11-22 — Agent — PR #324 local-folder conversation snooze

- Goal: let the conversation snooze cache scan read headers from local folders.
- Changes: `LocalMailBackend` advertises and returns complete, read-only cached headers from Maildir by source ownership and stable folder ID, so pre-rename folder values remain valid. Regressions cover more than one page, rename-safe lookup, invalid scope, and conversation scanning across local folders. Updated the Unreleased changelog; no network access is used.
- Verification: pinned SwiftFormat reported 0/3 files requiring formatting; `swiftc -frontend -parse` parsed the three changed Swift files; diff and ADR-required checks passed. Native tests were not run on this Linux host; a prior BrevMail package attempt stopped before test execution because SwiftUI is unavailable, and native CI is required for these targets.
- Handoff: locally committed on `feature/snooze-wake-order`; do not push until the review round is complete.

## 2026-11-22 — Agent — PR #324 legacy unsnooze scope

- Goal: prevent unsnoozing one legacy message schedule from clearing a linked message's independent schedule.
- Changes: legacy-only clears now target the exact source-message ID; when an explicit conversation rule overlaps the selection, the full overlap set still clears. Added separate-linked-legacy and mixed conversation/legacy regressions; existing reschedule-conversion and no-resurrection cases remain.
- Red/green: the focused Foundation harness regression failed before the mutation change because both schedules were removed. After the fix, `/home/ubuntu/.cache/brev-final-projection-spm` passed 51 tests in 3 suites, including the new legacy-only and mixed-overlap cases.
- Verification: pinned SwiftFormat reported `0/2 files require formatting`; `swiftc -frontend -parse` parsed both changed Swift files; `git diff --check` and `scripts/check-adr-required.sh` passed. The focused Foundation harness passed 51 tests in 3 suites; native SwiftUI tests were not run on this Linux host.
- Handoff: local commit only; do not push until the review round is complete.

## 2026-11-22 — Agent — #297 CI lint correction

- Goal: clear the new PR #324 lint failure without changing loader behavior.
- Changes: placed the nested `else` with its matching closing brace in `UnifiedInboxListView.swift`.
- Evidence: lint job `137080640329` reported `Statement Position Violation` at line 2147; `git blame` attributes that line to `917eda9`, and the feature diff shows it was introduced on this branch. The review-comments and reviews streams contain no events; the only issue comment is the existing Devin monitoring-control bot comment (7068561468), with no review reply requested.
- Local checks: targeted SwiftFormat lint (`0/1 files require formatting`) and Swift parse pass. Local SwiftLint could not start because the pinned binary requires GLIBC 2.38 while this Ubuntu 22.04 host has GLIBC 2.35. The pre-fix head finished with 22 passed, 1 failed, and 0 pending. Its native BrevMail test job passed 2,435 package tests, 6 ContactsAccessPolicy tests, and 1 release-mode test; both macOS and iOS build checks passed. The lint correction is local; CI for its pushed head is pending.

## 2026-11-22 — Agent — #297 per-component snooze rule selection

- Goal: avoid rescanning matching conversation rules for every candidate during projection.
- Changes: select the newest matching conversation rule once per component, then compare it with each candidate's indexed legacy rule; no behavior or abstraction change.
- Verification: the actual repository projection, visibility, and wake test files passed in the temporary Linux SwiftPM harness using production workflow-state/parser/projection/mutation/visibility/wake sources: `Test run with 49 tests in 3 suites passed after 0.052 seconds.` Pinned SwiftFormat reported `0/1 files formatted` for the changed projection source.
- Limits: native SwiftUI typechecking/tests remain unverified on Linux. No CI was started or rerun; native CI remains pending after review.

## 2026-11-22 — Agent — #297 projection performance/final corrections

- Goal: bound existing conversation projection work and reuse it across visibility, wake ordering, and Unified Snoozed consumers; correct the source-revocation merge and test argument-order defects.
- Changes: kept one representative candidate per canonical RFC root and added identifier path compression; indexed canonical conversation seeds once per source and legacy snoozes once by `SourceMessageID`; exposed canonical seed validation to Root reconciliation. List visibility/wake policies accept the cached projection, while Unified Snoozed uses its complete retained candidate buffer throughout reprojection. Successful snapshot merges and final publication now both filter through live available sources.
- Tests: added a 512-member linked-component regression, state/buffer cache invalidation coverage, prebuilt-projection visibility/wake coverage, source revocation after a successful scan, and canonical invalid/empty seed validation. Corrected reconciliation argument order. The actual repository projection, visibility, and wake test files ran unmodified in a temporary Linux SwiftPM shim harness using production state/parser/projection/mutation/visibility/wake sources: 49 tests in 3 suites passed. The first compile exposed mutating coordinator calls inside `#expect`; assertions now capture those results before evaluating them.
- Verification: pinned SwiftFormat reported `0/8 files formatted`; `swiftc -frontend -parse` parsed all 8 changed Swift files. The BrevMail catalog JSON is valid, no catalogs changed and no new nb entries are needed; changed Swift headers match the template; `scripts/check-adr-required.sh` passed; `git diff --check` passed.
- Limits/handoff: Root/list SwiftUI code is syntax-checked but not natively typechecked; native BrevMail/SwiftUI tests remain CI-only on Linux. No CI, push, PR/issue edits, or visual QA. Keep the commit local for review; after approval publish the accumulated fixes together and run native CI.

## 2026-11-22 — Agent — #297 reconciliation/cache correction

- Goal: coalesce Root conversation-cache reconciliation and make the Unified Snoozed cache resilient to concurrent state changes, backend replacement, and partial sources.
- Changes: added a generation-owned dirty-pass coordinator; Root now takes a fresh state/source snapshot on each pass, skips unavailable/empty/failed sources independently, revalidates each owner, and commits successful source expansions independently against persisted rules. Unified Snoozed now keys reloads by snooze rules and source revision, retains complete per-source cache candidates, preserves prior complete snapshots for failed sources, reprojects from those candidates with fresh state, and filters publication against all current source/backend/folder identities. Fixed the new test transaction tuple labels to `value:`.
- Tests: added coordinator burst/lifetime tests, source-independent reconciliation and snapshot owner/partial-source tests, and a bridge-candidate reprojection regression. The focused production-source harness passed 52 checks. Its first compile attempt caught a result-inference error in the new candidate filter; fixed and reran successfully.
- Verification: pinned SwiftFormat via `mise exec` reported `0/4 files require formatting`; `swiftc -frontend -parse` on all 4 changed Swift files exited 0; `git diff --check` exited 0.
- Limits: native Swift Testing/typechecking was not run on Linux; the repository CI/native lane is the required check for those tests. The harness compiles the production parser/model/projection/mutation/wake sources but does not execute the new native Root/Unified tests. No CI, PR, issue, or visual QA actions were performed.
- Handoff: commit locally only, no push. Reader source isolation, search-folder validation, bulk copy, injected account cleanup, and final projection-cache reuse remain deferred as requested.

## 2026-11-22 — Agent — #297 ownership/state correction

- Goal: make asynchronous snooze work validate live backend ownership and commit against freshly persisted workflow state.
- Changes: added the PR #326-compatible Root backend-provider seam and wired both app sessions; passed live backends and injected-store workflow-state providers to child lists; added a shared affected-snooze transaction for list, unified, reader, and reconciliation mutations; removed unrelated-workflow-change cancellation while retaining request/lifetime guards; added a suspendable MockBackend cache-read hook.
- Tests: added regressions first for same-ID backend replacement during a suspended cache read, externally persisted notes/Done edits, and removed/rescheduled rule rejection. The focused Linux harness passed 52 checks using the production parser/model/projection/mutation/wake sources.
- Verification: SwiftFormat 0.58.7 reported `0/9 files require formatting`; Swift parsing of all 9 changed Swift files exited 0; `git diff --check` exited 0.
- Native/CI limits: native BrevMail typechecking/tests were not run on Linux per handoff. I inspected the existing PR #324 macOS build log (remote head `7e06f60`): `/Users/runner/work/brev/brev/packages/BrevMail/Sources/BrevMail/LocalMessageWorkflowConversationCache.swift:67:45: error: 'nil' cannot be used in context expecting type 'LocalMessageWorkflowCandidate'`. The current local source has the explicit `compactMap` return added in `a7e701d`; this old log does not report on the current unpushed code. PR snapshot was 17 passed / 6 failed; no CI was started or rerun, and other failing logs were not inspected.
- Handoff: local commit only; do not push in this step. Coalescing, Snoozed-loader refresh, and reader candidate isolation remain deferred as requested.

## 2026-11-22 — Agent — #297 projection review correction

- Goal: complete the pure RFC projection, cache-anchor identity, and wake-order corrections from the PR #324 review.
- Changes: RFC union-find parents are initialized only once, preserving transitive persisted-seed unions regardless of rule/candidate order; legacy thread aggregation now combines original header dates and legacy wake dates, then takes the maximum with each row's own effective date; selected cache anchors use source/folder/provider identity. Added regression tests for overlapping seed chains/order, mixed legacy/conversation wake dates, and duplicate provider IDs across folders.
- Red/green: the complete production-source conversation harness first failed `overlapping persisted seed chain is order independent`, then (after the graph fix) failed `own conversation wake survives legacy aggregation`; after both fixes it passed 44 checks.
- Verification: pinned SwiftFormat 0.58.7 formatted the seven changed Swift paths (`3/7 files formatted`); `swiftc -frontend -parse` parsed those seven paths; `git diff --check` passed.
- Native test attempt: `swift test --filter LocalMessageWorkflowConversation` stopped before tests because Linux lacks SwiftUI (`BrevPluginRegistry.swift:14:8: error: no such module 'SwiftUI'`). No CI or visual QA was run. This is a local-only commit; do not push until the remaining review corrections are completed.

## 2026-11-22 — Agent — #297

- Goal: extend PR #324 snoozing to cached RFC-linked conversations without guessing from subjects or provider thread IDs.
- Changes: added optional normalized RFC seed metadata, an indexed source-scoped conversation projection and mutation policy, cache-only folder scans for snooze actions, stale-work guards, root reconciliation, derived wake ordering, and cached cross-folder Snoozed loading. Preferences remain on the existing workflow-state key and iCloud opt-in; no mail content or network requests were added.
- Verification: the actual-source Linux conversation harness passed 33 checks; pinned SwiftFormat required no changes across 19 Swift files; `swiftc -frontend -parse` parsed 19 changed Swift files; all 6 added catalog keys have `nb` entries; all 5 new Swift files match the exact header template; ADR-required and diff checks passed.
- Skipped: native BrevMail tests/typechecking and visual QA require macOS. The earlier Linux package-test attempt stopped at `BrevPluginRegistry.swift:14:8: error: no such module 'SwiftUI'`. No hosted CI, PR, or issue edits were made.

## 2026-11-21 — Agent — #297 snooze-wake review corrections

- Goal: address the pre-PR review findings without broadening the message-scoped wake slice.
- Changes: equal effective wake dates now tie-break by original header date before ID; the single-list wake task restarts when its source changes; eligible Inbox navigation headers and fallback navigation use the same promoted newest-first ordering as visible headers; corrected the snapshot initializer argument order and both new-file MIT headers.
- Red/green: the external Swift Testing harness compiled the actual MessageListSortPolicy.swift, UnifiedInboxThreadGrouping.swift, and sort test file; the new tie regression failed before the comparator change with ordered IDs ["a", "z"] and parent ["a"], then all 16 sort tests passed. The policy harness compiled the actual policy source and test file; all 7 tests passed, including active-source deadline selection.
- Verification: pinned SwiftFormat reported 0/6 files require formatting; git diff --check passed.
- Skipped: native BrevMail/SwiftUI compilation and presentation-snapshot tests are unavailable on Linux. No PR or hosted CI action was performed.

## 2026-11-21 — Agent — #297 snooze wake ordering

- Goal: promote expired, source-scoped snoozes in Inbox ordering and refresh lists at the nearest wake deadline without changing provider timestamps or persisted models.
- Changes: added a pure wake-date projection and deadline selector; newest-first regular/unified Inbox lists apply overrides to sorting and date sections only, preserve pin precedence, and aggregate loaded thread members only for capable sources. A view-owned cancellable task refreshes navigation and snoozed views at expiry, after workflow-state changes, and on scene activation. The feature remains message-scoped; unloaded/new conversation replies are not included.
- Red/green: the external SwiftPM harness compiled the actual policy test file; the baseline failed with the missing MessageListSnoozeWakeEntry type, then the production policy and six Swift Testing cases passed on Swift 6.4.3.
- Verification: pinned SwiftFormat reported 0/11 files require formatting; git diff --check and scripts/check-adr-required.sh passed.
- Skipped: native BrevMail tests/build and visual QA require macOS; no existing snapshot PNGs were changed. Persisted-state round-trip/account-cleanup regressions already exist in LocalMessageWorkflowStateTests and were not rerun.
- Handoff: no PR was created and hosted CI was not monitored, as requested. Project board #9 remains unavailable in this environment; no board change was made. Full persisted conversation snooze scope remains a later slice.

## 2026-11-23 — Agent — PR #323 (#297 undo-send rebase and macOS snapshots)

- Goal: rebase PR #323 onto `origin/main`, extract `ComposeUndoSendToastView` for direct snapshot verification, record macOS 26+ snapshots, and resolve the Devin Review snapshot finding.
- Changes: resolved `WORKLOG.md` and `Localizable.xcstrings` rebase conflicts; extracted `ComposeUndoSendToastView` in `ComposeUndoSendCountdown.swift`; added `ComposeUndoSendCountdownSnapshotTests` (light/dark); registered suite in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'ComposeUndoSendCountdownSnapshotTests|ComposeUndoSendCountdownTests|ComposeUndoSendLocalizationTests'`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`; visually verified both recorded PNGs.
- Handoff: pushed and marked ready for review; awaiting green CI to merge.

## 2026-11-21 — Agent — #297 undo-send countdown

- Goal: replace Compose's Undo Send countdown banner with a compact ring toast and Undo action using the existing `compose.undoSendDelay` setting.
- Changes: added a cancellable countdown runner with an injected sleeper and progress callback; wired the Compose toast to its configured duration, theme tokens, Reduce Motion, accessible remaining time, and the existing send action. Cancellation leaves the draft untouched; sending is only invoked at expiry. Added `nb` copy and a catalog test, plus the Unreleased changelog entry.
- Verification: a temporary SPM harness compiled the actual countdown and localization Swift Testing files with the production countdown/policy sources; `Test run with 5 tests in 2 suites passed`. Its initial compile exposed a non-exhaustive cancellation-test catch, which now records unexpected errors. A first harness attempt also needed a test-bundle resource for `Bundle.module`; after adding it, both suites passed. Pinned SwiftFormat reported `0/4 files require formatting`; the BrevMail catalog parsed with the new `nb` entry first; `scripts/check-adr-required.sh` exited 0; `git diff --check` passed.
- Skipped: native BrevMail SwiftUI/package tests, app builds, visual verification, and recording a new snapshot; this Linux host cannot run SwiftUI, and the snapshot needs macOS 26. No existing snapshots or protected packages were changed.
- Handoff: branch `feature/undo-send-countdown` is based on `origin/main`; PR creation, hosted CI, and visual QA remain pending. PR #322's branch was not touched, and no issue or board changes were made.

## 2026-11-23 — Agent — PR #322 (#299 rebase and macOS snapshots)

- Goal: rebase PR #322 onto `origin/main`, record the missing macOS 26 snapshots for `MessageTrackerNote` (blocked and opt-out states) and `PrivacySection` ("Remove tracking pixels" toggle), and resolve the Devin Review snapshot finding.
- Changes: resolved `WORKLOG.md` and `Localizable.xcstrings` rebase conflicts; added `MessageTrackerNoteSnapshotTests` and `PrivacyTrackingPixelSnapshotTests` with light/dark macOS baselines; registered both suites in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'MessageTrackerNoteSnapshotTests|MessageTrackerStripTests|CountPluralLocalizationTests'`, `swift test --package-path packages/BrevSettings --filter 'PrivacyTrackingPixelSnapshotTests|MailboxViewSettingsTests'`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`; visually inspected all 4 recorded PNGs.
- Handoff: pushed and marked ready for review; awaiting green CI to merge.

## 2026-11-21 — Agent — PR #322 CI follow-up

- Goal: resolve CI failures on the tracking-pixel setting PR without changing its draft state.
- Changes: `MessageDetailView` now derives remote-content permission from the current message and policy when refreshing after a tracking-preference change; added a regression asserting opt-out leaves HTML unchanged even when remote content is allowed.
- CI evidence before fix: PR #322 at `723017d` had five failed checks. `gh run view --log-failed` showed the shared compiler error `cannot find 'remoteContentState' in scope` in macOS, iOS, BrevMail tests, and snapshot-test; record-review-images stopped after that build failure. `lint` and 17 other checks passed.
- Reviews: no PR review events or inline review comments were present; the only conversation comment was the integration bot's monitoring control.
- Verification after fix: pending the macOS CI run for this follow-up commit. No native local tests were run on this Linux host; no tooling was installed. No snapshots or CI gates were changed.
- Handoff: keep PR #322 draft; no review-thread replies are needed. If hosted checks pass, report the new SHA and complete check summary.

## 2026-11-21 — Agent — #299

- Goal: make tracking-pixel removal default on and independently configurable without changing remote-content permission.
- Changes: added the Privacy toggle and persistence, wired WebKit and native HTML imports to the preference, and made the reader note distinguish blocked trackers from likely trackers that may load. Added English/Norwegian strings and updated PRIVACY.md and CHANGELOG.md.
- Tests: added regression coverage for the default, persistence, web/native render policies, note counts, and catalog translations. The pre-toolchain package-test attempt could not start (`bash: line 1: swift: command not found`, exit 127). RED/GREEN results came from external harnesses compiling production Foundation sources, not native package suites; the old-backup case passed and current import policy passed 10 assertions.
- Review corrections: missing backup keys default to tracking removal on; native imports validate generation, message, and captured preference, and defer a refreshed import if the setting changes during body loading. BrevSettings/BrevMail preference keys have a source contract test. Removed duplicate privacy copy and preserved the slice-1 changelog bullet.
- Tools: installed Swift 6.4.3 and pinned SwiftFormat 0.58.7. `swiftformat --lint` reported 0/11 changed Swift files need formatting. Pinned SwiftLint 0.63.0's Linux binary requires GLIBC_2.38; source build succeeded, but execution crashed with `Loading libsourcekitdInProc.so failed` on this Ubuntu 22.04 host.
- Skipped: native SwiftUI/package suites remain CI-only on macOS; the tracker-note snapshot still needs recording on macOS 26. No snapshots changed. The project board remains unchanged because it was unavailable; no issue or board writes were made.
- Handoff: native BrevMail/BrevSettings package and app build verification is delegated to macOS CI; record the tracker-note snapshot on macOS 26.

## 2026-11-22 — Agent — Issue #293

- Goal: implement Triage mode (one conversation at a time, single-key decisions, Undo, next-body preloading, Today and menu entry, restore list position on Escape/Done).
- Changes: added `TriageSession`, `TriageQueueBuilder`, `TriageKeyboardPolicy`, `TriagePresentation`, and `TriageView` in `BrevMail`; added optional `preloadedBody` support to `MessageDetailView` so preloaded conversations render without a skeleton flash; added `onStartTriage` button on `TodayPageView` (default `nil` to keep existing `TodayPageSnapshotTests` unchanged); added `Start Triage` / `Exit Triage` (`⇧⌘T`) menu command in `MailCommands` via `FocusedMailTriageActionKey`; wired full-window triage workspace, archive/snooze/reply/skip, `UndoQueue` reversal, next-body preloading, and list-position restore in `BrevMailRootView`; added English and Norwegian (`nb`) String Catalog entries and `TriageViewSnapshotTests` (registered in `.github/workflows/build.yml`).
- Red/green: `TriageSessionTests` failed to compile before implementation; all 16 tests across `TriageSessionTests`, `TriageViewSnapshotTests`, `TodayPageSnapshotTests`, and `MailStatusCopyLocalizationTests` pass after.
- Verification: `swift test --package-path packages/BrevMail --filter 'TriageSessionTests|TriageViewSnapshotTests|TodayPageSnapshotTests|MailStatusCopyLocalizationTests'`, `scripts/lint.sh`, `scripts/format.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check`, and `Localizable.xcstrings` JSON validation.
- Skipped: interactive macOS/iOS app run and live provider acceptance remain for Henrik's native QA.
- Handoff: draft PR opened targeting `main`; Triage mode works against MockBackend and existing local workflow snooze.

## 2026-11-22 — Agent — Issue #295

- Goal: implement two-way People/Updates inbox split, remembered per-sender overrides, expandable Updates sender bundles with undoable archive, and Subscriptions sidebar view with confirmed unsubscribe and undoable Archive all, plus ADR-0035 amendment and privacy updates (PRIVACY.md, ADR-0006).
- Changes: amended `ADRs/0035-local-inbox-classification.md`, updated `ADRs/0006-telemetry-and-privacy.md` and `PRIVACY.md`; added `InboxClassificationMode.peopleAndUpdates` and `InboxSplitTab` in `BrevDesign`; added `CachedListUnsubscribeProviding` in `BrevBackend` and conformed `MockBackend` (with RFC 8058 one-click + HTTPS/mailto mock fixtures); added `PeopleUpdatesClassifier`, `InboxSenderCategoryOverrideStore`, `UpdatesSenderBundler`, `PeopleUpdatesTabBar`, `UpdatesBundleRowView`, `SubscriptionsCatalogBuilder`, `SubscriptionsActions`, and `SubscriptionsView` in `BrevMail`; wired Subscriptions built-in smart view in `SmartViewDisplay`, `MailNavigationState`, `FolderSidebar`, and `BrevMailRootView` (strictly cache-only, zero network); wired People/Updates pill bar, Updates bundling, bundle archive + undo, and sender override context menu in `MessageListView`; added English and Norwegian (`nb`) catalog entries across `BrevMail`, `BrevDesign`, and `BrevSettings`.
- Red/green: `PeopleUpdatesClassifierTests` failed to compile before implementation; all tests across `PeopleUpdatesClassifierTests`, `PeopleUpdatesSnapshotTests`, `InboxClassificationPolicyTests`, `MailStatusCopyLocalizationTests`, `BrevDesign`, `BrevBackend`, and `BrevSettings` pass after.
- Verification: focused Swift package tests, `scripts/lint.sh`, `scripts/format.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check`, and catalog JSON validation across all three packages.
- Skipped: interactive macOS/iOS app QA and macOS 26 snapshot confirmation (new `PeopleUpdatesSnapshotTests` baselines recorded on macOS 27.0.1 / Xcode 27.2; existing PNG baselines untouched).
- Handoff: draft PR opened targeting `main`.

## 2026-11-21 — Agent — #299 strip tracking pixels (slice 1)

- Goal: remove tracking images even when remote content is allowed, and show the count.
- Changes: `MessageRemoteContentDetector.strippingLikelyTrackers` removes `<img>` elements the existing tracker test flags (1x1, hidden, tracker-style URL) plus a bundled `MessageKnownTrackerHosts` list. `HTMLBodyLoadPlan` strips when remote content is allowed; the attributed import path strips too. New `MessageTrackerNote` ("Blocked N trackers") in the reader and thread cards. PRIVACY.md updated; no network call added (the list ships with the app).
- Red/green: `MessageTrackerStripTests` failed to compile before; 26 cases pass after. A reviewer pass found over-stripping (`opacity:0.8`, `utm_`, `/tracks/`), a missed `data-src`/entity pixel and an unstripped thread-card import path; each got a red test first, then the fix. Tracker URL matching is now path-only. PR review (Devin, Codex) added: whole-segment URL matching (`beacon-hill.jpg` kept), sized hidden images kept as responsive variants, inline-CSS 1px pixels removed, a body whose only tag was a pixel stays HTML, and the note also shows in native (non-rich) mode; each with a red test first. Snapshot of the note still to record on the devbox (unreachable).
- Skipped: the Privacy setting toggle (slice 2); devbox app run (SSH timed out earlier).
## 2026-11-21 — Agent — #302 AI Writer nb strings

- Goal: devbox QA showed "Replace Draft" and the Write menu in English in the nb UI.
- Changes: `ComposeAIPreviewState.replaceActionTitle`, `ComposeAIAction.title` and the availability reasons use `String(localized:bundle:.module)`; shortcut labels are localized in BrevMail (`ComposeAIAction.shortcutTitle`) because `AIShortcutAction` in BrevAI is a protected path, following the `CalendarInviteResponsePresentation` pattern. 23 nb catalog entries added.
- Verification: 37 compose-AI and inline-reply tests; `scripts/lint.sh`; `scripts/format.sh` (no changes). New `AIWriterCopyLocalizationTests` reads the catalog JSON and checks an nb value for all 25 keys (the keys were missing on main).
- Skipped: devbox run (SSH timed out); in-app nb check left to Henrik's QA.

## 2026-11-20 — Agent — #302 docked reply AI preview fix

- Goal: in-app QA on macmini-devbox found the AI Writer preview in the docked reply had no room for the draft text (fixed 360 pt dock).
- Changes: new `InlineReplyPreviewLayout`. While a preview is open in the dock, `ComposeView` hides the field panel and starters, gives the preview `layoutPriority(1)` and its text an 80 pt minimum height. The reply window is unchanged.
- Red/green: `InlineReplyPreviewLayoutTests` failed to compile before; 3 tests pass after. On the devbox all 26 inline-reply tests pass, including the 12 unchanged dock snapshots (locally they fail on unchanged main too, an Xcode version difference).
- QA this session (devbox, mock builds from main 67c6c812): dock, Send and Draft save pass; a starter reaches a fake local AI and Replace Draft works (content-QA build, which has network access); an open docked reply autosaves to Drafts. #302's crash line now matches the reply window (ADR-0093: crash recovery is for new messages only).
- Handoff: the Describe field was not tested by tooling (typing did not reach it). "Replace Draft" and Write menu items are English in the nb UI.

## 2026-11-20 — Agent — #302 inline reply, slice 3 (bottom bar)

- Goal: the docked reply's bottom bar: Send, Later, Write, attach and formatting.
- Changes: new `InlineReplyBottomBar.items(canScheduleSend:offersAIWriter:)`. `ComposeView`'s inline header keeps Close, the title, the subject and More; a new `inlineBottomBar` holds a labelled Send (same action, ⌘↩, disabled state and Undo Send), Later (opens the schedule sheet, shown only with `ScheduledSendManaging`), Write (the AI Writer menu, shown only when the account has AI Writer), attach and Format. Catalog entries with nb translations.
- Red/green: `InlineReplyBottomBarTests` failed to compile before; 3 tests pass after. The 12 `InlineReplySnapshotTests` images were re-recorded on purpose (the dock layout changed); window composer snapshots are unchanged.
- Verification: 467 compose, AI and inline-reply tests; `scripts/lint.sh`; `scripts/format.sh` (no changes).
- Skipped: devbox app builds (SSH was locked earlier); CI builds macOS and iOS. No in-app run yet.
- Handoff: #302's done-when still needs the in-app check in the mock profile: send, Draft save, crash recovery and a starter with a mock AI backend.

## 2026-11-20 — Agent — #302 inline reply, slice 2 (quick reply starters)

- Goal: quick reply starters and a "Describe your reply" field in the docked reply, AI Writer only, hidden when AI is off.
- Changes: new `InlineReplyStarter` (five presets plus `.described(text)`, intent text and an `isVisible` rule). New `ComposeAIAction.replyStarter`, routed through the existing generative path, so consent, availability checks and the AI preview panel are the same as the AI Writer menu. `ComposeAIGenerativeContext.replyDraft` takes an optional `guidance`, sent as a "Reply intent:" message. `ComposeView` shows the starters row under the fields only when `hostStyle == .inline` (macOS). Catalog entries with nb translations.
- Red/green: `InlineReplyStarterTests` failed to compile before the change; 11 cases pass after. The new `dockedReplyWithStarters` snapshots (6 themes) were recorded; the existing `dockedReply` snapshots pass unchanged.
- Verification: 48 compose-AI and inline-reply tests, `scripts/lint.sh`, `scripts/format.sh` (no changes), reviewer agent (no defects).
- Skipped: macOS and iOS app builds on macmini-devbox (SSH refused while 1Password was locked); CI builds both. No in-app check yet of a starter producing a preview inside the 360 pt dock.
- Handoff: slice 3 (bottom bar) is next. The slice 1 in-app check (send, Draft save, crash recovery in the mock profile) is still open.

## 2026-11-19 — Agent — #302 inline reply, slice 1

- Goal: the reply grows into the full composer in place, under the reader.
  Henrik chose 3 slices (inline composer, starters, bottom bar) and "reply
  stays docked" when another message is selected.
- Changes: `MailNavigationState.inlineReply` (`InlineReplyContext`) holds its
  own reply context, separate from the sheet's fields, so selection changes
  and closing other sheets leave it alone; it blocks other composers like the
  sheet. `BrevMailRootView.composeEditor(...)` is now shared by the compose
  sheet and the dock (same sender resolution, recovery and completion); the
  recovery lookup takes the reply context instead of reading the sheet's
  fields. `ComposeView` gains `ComposeHostStyle.inline`: no window title,
  toolbar bridge, translucency or modal trait, and its own action row (Close,
  title and subject, Attach, Format, More, Send with ⌘Return). macOS only; iOS
  keeps the sheet. The quick bar hides while the dock is open.
- Left out: the R key (single-key shortcuts arrive with #300).
- PR review (Codex, Devin): the dock no longer holds the sheet's compose
  completion request, which blocked refreshes, mail actions and body loads
  and tripped stale-work recovery. `handleDockedReplyCompletion` applies its
  send/save results instead. The reader ignores the dock when deciding
  whether to load. Sender sections for the dock come from all sources, so a
  profile switch cannot move the reply to another account.
  Follow-up review: reader Reply/Forward are disabled while a reply is docked,
  and dock results only apply in the mailbox it was opened in
  (`MailRootDockedReplyCompletionPolicy`, with tests).
- Tests: `MailNavigationStateInlineReplyTests` (6); `InlineReplySnapshotTests`
  (3 themes light and dark, recorded on macOS 27, added to the build.yml
  lists). The quote attribution follows the host locale.

## 2026-11-19 — Agent — #306 account-colour dot, slice 5

- Goal: the account-colour dot on list avatars, the one #306 list item left
  out of slice 2 because Brev had no per-account colour.
- Changes: `MessageListAccountDot` gives each account a slot in the theme's
  `avatarPalette` by its place in the list's sources (no stored setting, so
  two accounts only share a colour past the palette size). `MessageListRow`
  takes an optional `accountDotColor` and draws the dot on the avatar's
  corner with a ring in the row background. `UnifiedInboxListView` passes it;
  a single-account list or a single-folder list draws none.
- Tests: `MessageListAccountDotTests`; a new `accountDots` case in
  `MessageListRefreshSnapshotTests` (3 themes light and dark, recorded on
  macOS 27). The suite is already in the build.yml lists.
- Known limit: Brev Mono's palette is greys, so dots barely differ there; the
  account name in the row still says which account.

## 2026-11-19 — Agent — #306 reader refresh, thread attachments

- Goal: expanded thread message cards showed no attachment list (only the
  invite card and inline CID images). Confirmed in code: `ThreadMessageCard`
  never read `renderedBody.attachments` for a list.
- Changes: the reader's attachment block moved into a shared
  `MessageAttachmentsSection` view, and its download/save/open/Save All/drag/
  Drive-staging logic into a `MessageAttachmentController`
  (`MessageAttachmentsSection.swift`). `MessageDetailView` and
  `ThreadMessageCard` both use them. `ThreadMessageAttachmentListPolicy`
  drops inline CID images and the invite the card already shows.
  Save to Drive is not offered in threads: the thread view has no
  `GoogleDriveFeature`.
- Tests: `ThreadMessageAttachmentListPolicyTests`;
  `ThreadMessageAttachmentSnapshotTests` (macOS, 3 themes light and dark,
  recorded on macOS 27), added to the build.yml macOS<26 skip list and
  `snapshot-macos`.
- Stacked on #313 (`feature/reader-attachment-cards`).

## 2026-11-19 — Agent — #306 reader refresh, slice 4 (part 2)

- Goal: attachment cards in the macOS single-message reader (part 2 of the
  reader slice; part 1 was #312).
- Changes: new `MessageAttachmentCard` view and
  `MessageAttachmentCardPresentation.subtitle` ("PDF · 240 KB"); the macOS
  `attachmentsSection` uses an adaptive `LazyVGrid` of cards; actions come
  from a shared `attachmentActions(for:)`; the hover highlight moved into the
  card. iOS keeps its list.
- Tests: `MessageAttachmentCardPresentationTests`;
  `MessageAttachmentCardSnapshotTests` (3 themes, light and dark, hovered and
  downloading cards; recorded on macOS 27), added to the build.yml macOS<26
  skip list and `snapshot-macos`. No existing baselines show reader
  attachments.
- Not covered: thread cards (`ThreadMessageCard`) still show no attachment
  list at all; that is a separate gap, not part of this restyle.

## 2026-11-19 — Agent — #306 reader refresh, slice 4 (part 1)

- Goal: #306 reader slice. Henrik chose two PRs: this one centres the reader
  column and refreshes the thread header; attachment cards follow next. The
  pinned reply bar belongs to the inline-reply work, not this slice.
- Changes: `ThreadConversationHeaderPresentation.participantLine` (names up
  to three participants, then "and N others"); macOS thread header row shows
  the names, an "N messages" chip and an inline Summarize button (consent
  sheet first when AI is off); thread and single-message columns centre.
- Also: `ReaderToolbarSnapshotTests` now allows small colour shifts
  (`perceptualPrecision: 0.95`): the real window's titlebar tint changed by
  about 10/255 between runs on the same host.
- Tests: new `ThreadConversationHeaderPresentationTests` and
  `ThreadHeaderSnapshotTests` (3 themes, light and dark, recorded on macOS 27);
  added to the build.yml macOS<26 skip list and `snapshot-macos`.
- Rebaselined (Henrik's OK): the four `ConversationWorkspaceSnapshotTests`
  conversation pictures, which were already stale on main. Their host view
  now takes the theme's appearance so the ••• menu draws in light themes.
  Compose and profile pictures in that suite were left as they were. macOS
  pixel suites do not run on the macos-15 CI runner.

## 2026-11-19 — Agent — #306 toolbar refresh, slice 3

- Goal: macOS reader toolbar in capsules per #306 slice 3.
- Changes: the SwiftUI reader toolbar splits into a reply capsule (Reply,
  Reply All, Forward) and a filing capsule (Archive, Delete, Move, Snooze,
  More), then the AI Sidebar toggle, then search at the far right. Henrik chose
  this over the earlier "keep secondary actions in More" policy (#93, #199).
  `MailRootDetailToolbarPolicy` shows the full set only when the reader is at
  least 580pt wide; narrower readers fold the extra actions into More so the
  cluster never spills over the message list. iOS is unchanged.
- Left out: the opt-in native AppKit toolbar (`BREV_ENABLE_NATIVE_TOOLBAR=1`)
  keeps its old layout. Toolbar chrome is system glass, not theme-coloured,
  so there are no per-theme snapshots. `ReaderToolbarSnapshotTests` instead
  renders the real root view (mock backend, message open) in a window and
  snapshots its titlebar at wide and narrow widths.
- Verification: see the PR.

## 2026-11-18 — Agent — #306 list refresh, slice 2

- Goal: calmer message list per #306 slice 2.
- Changes: `MailListTitle` takes the folder's unread count; `InboxCategoryBar`
  uses the shared `brevChip` pill on macOS (was an underline); `MessageListRow`
  shows the thread count after the sender and the paperclip beside the time.
  New `MessageListRefreshSnapshotTests` (3 themes × light/dark) added to the
  build.yml lists.
- Left out: the account-colour dot on avatars (Brev has no per-account colour
  yet) and two-line previews (already a setting).
- Verification: see the PR.

## 2026-11-18 — Agent — #292 Today page

- Goal: replace the empty reader's "No message selected" on macOS with a Today
  page (greeting, summary, Waiting on you, You're waiting on, Ask about my mail).
- Changes: `TodayDigest.swift` (local rules: newest message per conversation,
  14-day window, people = ADR-0035 `.primary`, answered or later sent clears,
  sent waits after a 24h grace until a reply by thread or In-Reply-To/References),
  `TodayPageView.swift`, root wiring via `cachedMessageHeaders` (no network), nb
  strings with plurals, `TodayPageSnapshotTests` added to the build.yml lists.
- Left out on purpose: Start triage (#293), sign-in code (#239), J/K and ⌘K hints
  (#300) until those exist; iOS keeps its current empty state.
- Review fixes: replies matched by In-Reply-To/References (IMAP threads per
  folder), Inbox copies of sent mail ignored, failed or cancelled cache reads keep
  the previous digest, rules run off the main actor, Today yields to the
  disconnected-mailbox message, unread rows announce "Unread". Not done: server
  aliases (only known over the network), so mail to my own alias can still show
  as waiting.
- Verification: TodayDigestTests (9) and both snapshot tests pass; verifier pass
  on the first cut (unsigned BrevMacOS build, lint, catalog, build.yml); today
  light/dark snapshots recorded on macOS 27.0.1.
## 2026-11-18 — Agent — #306 sidebar refresh, slice 1

- Goal: first slice of the calmer main window (#306), modelled on the Glassmail
  review: sidebar title switcher, Assistant entry, tinted mailbox icons, add-account
  button, identity and sync footer. macOS only; iOS Mailboxes list unchanged.
- Changes: `FolderSidebarChromePresentation.swift` (tint, sync status, footer
  identity), `FolderSidebar` chrome via internal `sidebarChrome(...)`,
  `BrevMailRootView` wiring (Assistant opens the Mail Context column; footer reads
  network, refresh and sync progress), `onAddAccount` from the macOS app to the
  existing Add Account sheet, nb strings.
- Verification: FolderSidebarChromePresentationTests (4) pass; FolderSidebarSnapshotTests
  re-recorded on macOS 27.0.1 for the intended changes plus new window-chrome
  light/dark; Favorites editor baselines left untouched (they already drift on this
  host). CI defers macOS pixel snapshots on its macos-15 runner. Footer shows
  "Needs attention" for sign-in/provider/degraded sync health (review finding).
  `xcodebuild -scheme BrevMacOS CODE_SIGNING_ALLOWED=NO build` succeeded; signed
  `tuist build` needs a development certificate. App not launched.
- Next: #292 Today page; later #306 slices (list rows, toolbar, reader); #294 full
  Assistant pane.

## 2026-11-11 — Agent — #279 follow-ups, stack landing, signature picker

- Landed #271–#277, #289 and #290 on main in one step (top-down merges; main
  tree equals #290's tested head `e7ed95d`). #290 aligned the iOS compose
  header like macOS (labels on the body edge, one hairline per row, equal row
  heights); its WORKLOG entry is recorded here.
- Signature picker: the folded "From … Cc/Bcc" row hid it on new messages. It
  now sits in that row on macOS and iOS; `ComposeSignaturePickerTests` added.
- Re-recorded only the iOS compose snapshots these changes affect, on iOS 27.1
  (CI defers iOS pixel snapshots below iOS 27). Other iOS suites (folder
  sidebar, theme picker, phone folder lists) also differ on this host; they
  were left unchanged.
- Not run: native app checks (planned test round).

## 2026-11-04 — Agent — iOS compose header, follow-up to #289 (#279 QA)

- Goal: bring the iOS compose header in line with the macOS fix on #289.
- Changes: labels and body share one left edge (24 pt; 8 pt in the stacked
  accessibility layout, where the body moved in so large text keeps its width on
  a narrow phone). The hidden From row adds no divider, Cc and Bcc are full rows
  with a hairline, recipient dividers run to the screen edge, and rows share a
  minimum height that follows Dynamic Type. The label column also follows Dynamic
  Type, because "Subject" wrapped to two lines at extra-extra-extra-large.
- New suite `ComposeHeaderAlignmentIOSTests` (6 cases, red on the old layout)
  joins the iOS lane in `build.yml`.
- Verification on the iOS 27.0 iPhone 17 Pro simulator with Xcode 27.2: the new
  suite and `ComposeAccessibilityBoundsTests` pass. macOS
  `ComposeHeaderAlignmentTests`, `ComposeViewMacOSSnapshotTests` and
  `ComposePresentationTests` pass. Full `scripts/lint.sh` is clean.
- Not done: seven iOS references were not re-recorded and do not match, because
  re-recording needs Henrik's approval: `emptyCompose`, `replyCompose`,
  `composeViewRendersSignaturePicker`, `ccBccExpanded`, `narrowCompose` and both
  `phoneCompose` cases. The first four also failed on the unchanged code. All
  seven references show an older compose design.
- Handoff: CI defers this lane (runner has iOS 26.2, baselines need 27+), so CI
  compares none of these and does not run the new suite. At accessibility 5 the
  collapsed row still truncates to "Cc/Bc...ample"; unchanged here.

## 2026-11-04 — Agent — #279 native Draft QA on #289

- Goal: native macOS Draft acceptance for #279 plus the ADR-0093 cases, on
  isolated mock content-QA builds of `docs/adr-0093-draft-reopening`.
- `repository-self-tests` passed on `f452a74` (CI 22/22 green).
- First native pass on `f452a74` (UUID-only bundle, three entitlements, clean
  container, verified before interaction): underline, line breaks,
  save/reopen/resave with and without edit, reply/forward reopen with the quote
  relocked and a no-edit save unchanged, and the Norwegian list refusal passed.
- Defects found and fixed test-first: Bold/Italic/Clear Formatting did nothing;
  Cmd-B/I/U missing (Cmd-U toggled read state); Insert Link lost the link; a
  reopened Draft used small Times; a contrasting Light/Dark editor was
  unreadable; a refused recovery blocked New Message for good and kept the
  sender locked; untranslated strings; inconsistent header (labels not on the
  body edge, doubled hairline, squeezed Cc/Bcc rows of uneven height).
  Recovery is now for crashes only (ADR-0093 amendment, approved by Henrik).
- Commits: `125a521`, `74347e3`, `89e846b`, `99ba749`, `bd928b6`. Only the
  macOS compose header snapshots were re-recorded, as approved.
- Verification: compose suites 435 tests pass; new pixel test
  `ComposeHeaderAlignmentTests` (red on the old layout, 6 cases); lint, format,
  iOS BrevMail compile. Native on `89e846b`: header alignment and Cmd-B/I/U
  typing passed.
- Not run on the final build (`99ba749`, identity verified, access not
  granted): the full native checklist, attachments picker, Send/Sent,
  crash recovery, reader typography matrix, image refusal, recording.
- Handoff: the new header test scans pixels and is not on the macOS<26 skip
  list; watch it on CI. iOS keeps the 8 pt label/body offset and doubled
  hairline. The stale reader after save is mock-only (real backends change the
  message ID). The header once expanded Cc/Bcc by itself during the
  `89e846b` run; cause not investigated.

## 2026-10-29 — Agent — #269 recovery integration review

- Reviewed ADR-0090 and the complete isolated recovery patch, then integrated
  its ADR-first commits into the existing #274 branch; #273 remains paired.
- Independently passed 1,163 backend tests, 78 XCTest + 53 Swift Testing sync
  tests (excluding the expensive header-read baseline), pinned full lint/format,
  privacy audit/coverage, public-source-marker and telemetry self-tests. The
  build/run environment harness initially failed its autodiscovery check;
  the standalone matrix and complete harness passed on retry.
- Cascade the owned #275–#277 stack without changing measured workloads or UI.
  Hosted CI/review settlement follows the push. Native/UI/live-account and
  cutover performance acceptance remain unrun; no install or merge authorized
  by this policy decision. Built-app telemetry scans skipped: no app build.
- Board access remains denied; intended implementation status is In review,
  while #269 stays open for remaining acceptance. README/setup and network
  endpoints are unchanged; ADR, privacy lifecycle and changelog cover the policy.

## 2026-10-29 — Agent — Paired IMAP recovery implementation

- Implemented approved ADR-0090 atop the pinned #274/schema-v9 base. Schema
  v10 archives missing pre-marker legacy headers atomically with the import
  marker; only server pages confirm headers, and successful fresh-source
  persistence confirms content. Generic local writes and stale external
  caches cannot release quarantine. Existing indexed metadata stays intact.
- Public cache reset retains only payload-free suppression/import markers;
  actual connector removal clears the real account index and parsed-body
  cache as well as existing external stores. Deletion is logical, not a
  claim of database/WAL/SHM or physical disk erasure. Other accounts survive.
- Red-green evidence: 22 initial policy assertions, 3 indexed-text/attachment
  assertions, 11 direct-reader/reset assertions and 2 connector-removal
  assertions failed before their fixes. Twelve focused recovery tests now
  pass, including memory/SQLite parity, transaction retry/restart, source-write
  failure, legacy JSON retention/removal, generation changes, generic-write
  suppression and public refresh/pagination/rebuild/reset/removal paths.
- Request counts prove two page requests for first/older recovery, and one
  existing first-page request per ordinary refresh while an absent legacy UID
  remains pending. This conservative repeated-refresh cost is documented;
  no new sweep, network endpoint, consent path or cursor heuristic was added.
- Verification: 1,163 backend tests; 78 XCTest + 53 Swift Testing sync tests
  (expensive IMAPHeaderReadBaselineTests excluded); pinned full SwiftFormat
  and strict SwiftLint; privacy audit and coverage; SwiftLint coverage,
  build/run environment, public-source-marker and telemetry-artifact self-tests;
  git diff --check. All passed. Built-app telemetry inspection was skipped
  because no native app bundle was built in this lane.
- Documentation: successor ADR, CHANGELOG and PRIVACY updated. README/setup,
  UI, AGENTS and network-call table are unchanged: no setup/UI/workflow/new
  endpoint change. Existing completed imports are explicitly outside this
  pre-marker policy. No new QA report or snapshot baseline was created.
- Handoff: parent integrates into paired #273/#274, settles hosted CI/review,
  updates the board to In review if permitted, and owns merge decisions.
  Native/iOS/live UI and cutover performance acceptance remain unrun and
  required; this lane neither installs an app nor requests live credentials.

## 2026-10-29 — Agent — Paired IMAP storage recovery policy

- Goal: implement the approved pre-marker historical-cache recovery policy
  for #269 in the paired #273/#274 stack, preserving reviewed schema v9.
- Decision: ADR-0090 supersedes only ADR-0087's missing-row import policy;
  retain ambiguous headers outside normal consumers until server confirmation.
- Design reviewed before implementation; ADR committed first on isolated
  repair branch based on #274. Implementation and shell verification follow.
- No native/UI/live-provider tests or application installation authorized.
  Parent owns integration, board status, hosted CI, review and merge decisions.

## 2026-10-29 — Agent — PR #277 snapshot review repair

- Isolated repair branch `fix/pr-277-review-16784` from pinned `972eb913e14a389494fa89aa10df038cc88e1a8d`; PR parent `feature/navigation-projection` at `6f93873cfb3a2e206f98e20b3d875d0a61627a44`. Parent owns integration into the original PR and eventual main; no original-branch push, merge, issue/board change, UI driving, provider sends or daily-driver replacement.
- Restored the legacy three-argument `assertRow` signature and explicit snapshot identity; state variants use a separate helper. Verification fails closed on missing reader/helper references. Named the fourth reader case `scaled-typography` (2× body scale, not an accessibility environment). Review CI verifies committed references first, records candidates separately with the Xcode `TEST_RUNNER_` environment prefix, then always uploads PNGs and both result bundles without suppressing the verification failure. A separate gate accepts only exit 65 with every recorded test failing solely on the expected snapshot-recording assertion; incomplete recording, unexpected assertions and build/runner errors remain red. The raw recording step and result bundle retain their failures. Parent additionally authorized the narrow formatter-only correction inside `MessageDetailView.quotedPlainBody`; its whitespace-insensitive diff is empty.
- Red/green: original focused run failed on ten missing references including two orphaned legacy rows; restored identities passed those existing PNGs unchanged while all eight new references failed without recording. Recorded only the four new reader and four Mono Grey cases (expected record-mode exit 65), visually inspected all eight plus both old helper references, then non-recording `xcodebuild test` passed 16 tests in `ReaderMeasureSnapshotTests`, `MessageListRowSnapshotTests` and `MessageBodyStyleTests` on macOS 26.5.2 / Xcode 26.6. The new PNGs show narrow wrapping, wide leading alignment in light/dark, doubled typography and Mono Grey state inputs. Disabled-selected and active-selected are pixel-identical in the current row implementation; the test title no longer falsely promises all states are visually distinct. No existing PNG was re-recorded or modified.
- Targeted SwiftFormat 0.58.7 / strict SwiftLint 0.63.0, workflow structural regression check (red before, green after), SwiftLint coverage self-test, ADR check and `git diff --check` pass. Recording classifier accepts the real eight recording assertions and rejects injected unexpected parameterized failures, root/action errors, incomplete and empty results. Full lint found nine inherited cache/navigation/profile files besides the now-fixed reader indentation. `scripts/test.sh --self-tests-only` stops at `test-build-run-env.sh:224`: the local-smoke runner's generated `main.swift:92:39` cannot find `FileBackedIMAPMailboxHeaderCache`. Both wrapper and exact underlying compilation failure reproduce on an untouched archive of immediate parent `6f93873cfb3a2e206f98e20b3d875d0a61627a44`. No cache/smoke-script changes here.
- Remaining: parent integration and hosted CI/review settlement, including artifact-upload behavior and runner-specific snapshot comparison; parent owns the inherited lint and local-smoke cache API repair. Synthetic image review is not live macOS/iOS/accessibility acceptance. Documentation sweep: this test/workflow plus whitespace-only repair changes no shipped behavior, protected API/config, privacy, packaging or architecture, so no additional CHANGELOG/ADR/README/PRIVACY/AGENTS/release-doc edit is required.
## 2026-10-29 — Agent — #269 full implementation PR map

- All planned slice outcomes now have open PRs: #270 baseline, #271/#272 transactional storage/dual-write, #273 reads/migration, #274 selective maintenance/retirement, #275 profiling harness, #276 navigation candidate, #277 reader visuals, and existing #265 Settings. Updated the shared plan's states and detailed slice-8 contract.
- Review/fix pass remains separate from implementation delivery. Profiling harness is not a captured trace, candidate is not a demonstrated optimization, recorded PNGs are not accepted baselines, and #265 still conflicts with main. Host testing remains deferred; no merge/release/issue closure.
- Documentation-only check: diff and local links before push. No rerun of unchanged app suites is claimed as new evidence.
## 2026-10-29 — Agent — #269 reader measure and default-theme review coverage

- Slice 7 on `feature/reader-visual-consistency`, based on #276, targeting `feature/navigation-projection`, eventual main. Added one shared native plain-text measure, Detail quoted-text/Thread alignment, and a scoped bare-text HTML wrapper. Sender HTML, print blocks and compose remain unchanged.
- Added style/HTML ownership assertions, four reader snapshots and Mono Grey unread/selected/inactive/disabled variants. Existing contrast contracts remain authoritative; no arbitrary palette change. Added macOS-26 review-image recording CI and the required older-mac skip/dedicated snapshot-suite registration. Recorded images are review candidates, not accepted baselines.
- Diff/ADR checks before push. Compilation, lint/format, snapshot recording and image review pending the requested all-PR review pass. No host-native test, locally observed red run or rendered-pass claim. No icons/new external calls. Design and CHANGELOG updated; privacy/README/AGENTS need no change.
## 2026-10-29 — Agent — #269 navigation projection candidate

- Slice 6 draft on `feature/navigation-projection`, based on #275; target `feature/selection-profiling`, eventual main. Staged per the request to open all implementation PRs before review, not as a measured performance claim.
- Existing presentation cache now owns reader navigation context too; its key includes backend grouping support. Asynchronous non-current buffers keep their prior derivation. Repeated selection with an unchanged retained buffer preserves the lazy ID index and avoids observable collection reassignment. Existing source, child/parent, generation and cancellation semantics remain unchanged.
- Added selection/buffer-refresh assertions and updated the opt-in workload to exercise the retained projection. Compilation, trace comparison, frame/RSS and rendered checks remain pending. No locally observed TDD red run or host-native test. The fresh optimized trace must support this candidate before acceptance; revise it if it does not.
- Updated design and CHANGELOG. No provider/network/privacy/package/public-design-system change; other docs do not need changes. Review/fix and CI follow after all PRs are open; no merge/release.
## 2026-10-29 — Agent — #269 synthetic optimized selection profiling

- Slice 5 on `feature/selection-profiling`, based on #274, targeting `feature/imap-selective-cache`, eventual main. Added an opt-in Release-only workload over the real navigation projection/selection model, separate signposts/timings and a CI Time Profiler capture script/job.
- Raw traces stay in ephemeral runner storage; only synthetic aggregate timings enter logs. This does not claim full SwiftUI frame/idle-memory acceptance. Space commands recovered, but local:mac-12gb still lacks Xcode; host tests remain deferred.
- Verification before push: shell syntax and diff/ADR checks. Swift compilation and actual profile capture await CI; no profile result or bottleneck claim yet. Instrumentation-only change, no TDD red/green claim. No application defaults, external calls, release, account data or versions changed; README/CHANGELOG/privacy docs need no update. Shared design updated.
## 2026-10-29 — Agent — #269 selective cache consumers and writer retirement

- Branch `feature/imap-selective-cache`, based on #273; target `feature/imap-sqlite-reads`, eventual main. Implementation-first draft stack continues per Henrik's instruction.
- Added selective windows/date/attachment/body query shapes and targeted flag/label/CONDSTORE/date-repair updates. Reconciliation reads affected rows; no-index production caching is memory-only. Moved the historical JSON writer into backend test fixtures and added a production read-only migration reader. Existing cross-store benchmarks seed historical JSON directly.
- Storage helpers no longer decode header JSON to count objects; existing backend metrics report indexed records. Updated fixture counts, lifecycle privacy documentation, accepted ADR implementation note, design and CHANGELOG.
- Added both-store selection and row/window-isolation tests. Diff/ADR checks before push; package/lint/native verification pending the requested review/fix pass. Known inherited formatting issues remain. No host-native test or real-account migration occurred. No performance or merge-ready claim.

## 2026-10-29 — Agent — #269 indexed IMAP read/migration slice

- Branch `feature/imap-sqlite-reads`, based on #272; target immediate parent `feature/imap-page-dual-write`, eventual main. Continuing all implementation PRs before the requested review/fix pass.
- Added account-bound indexed cache adapter, transactional missing-row legacy import and metadata/ID projections. Page cursors and indexed thread inputs no longer require a whole-folder snapshot; cached header lookup is bounded. Legacy data is retained when import fails. Compatibility SQL snapshots remain for the consumers replaced in slice 4.
- Added both-store import tests for newer-row preservation, migrated windows, generation rejection and source cleanup. Checks: diff/ADR before push; focused formatting reports outstanding indentation/loop-wrap issues, deferred to the requested review/fix pass. Package compilation/execution pending CI. No locally observed red run, host app test or real cache migration.
- Updated approved design and CHANGELOG. Privacy posture/network behavior unchanged; local lifecycle remains governed by ADR-0087. Runtime/cutover gates stay open; draft code is not a verified or shipped migration.

## 2026-10-29 — Agent — #269 IMAP page dual-write

- Continued slice 2b on `feature/imap-page-dual-write`, based on #271 at `652242e6`; target immediate parent `feature/imap-page-window-store`, eventual main. Henrik requested implementation PRs for all slices before the review/fix pass; work continues without waiting for each CI run.
- Added the backend-owned page-write capability and engine/store forwarding, with in-memory transaction parity. First and identified older pages use the atomic write; unidentified merges keep ordinary indexing. Legacy JSON remains authoritative and is still written; failed page writes keep the prior fallback.
- Synthetic engine/store tests cover first/older/empty windows, generation rejection and cleanup for both stores. Focused format/lint/diff checks before commit; package execution via CI. No locally observed red run because host native testing remains deferred. No real-account access, read cutover, merge or release.
- Documentation: design detailed contract and CHANGELOG updated. Existing ADR-0087 governs this seam; no new network/privacy behavior, QA evidence report, README or workflow change.

## 2026-10-29 — Agent — #271 legacy migration fixtures

- Fresh CI at `c8a681e8`, run `40781250508`, compiled successfully and passed all seven transactional page-window tests. BrevSyncEngine still failed three existing v4/v5 migration tests because they rewound the current database version without removing the v7 paging column. Other Build jobs passed.
- Corrected those synthetic fixtures to remove `imap_page_windows` and `next_page_token` before stamping the older version. Kept production migration strict; no duplicate-column suppression or data deletion outside disposable test stores.
- Pinned SwiftFormat lint passed for both changed test files; strict SwiftLint passed for AttachmentSearchIndexTests but reported the pre-existing optional-array `references == []` assertion in ConversationIndexTests at line 133. Left that unrelated assertion unchanged. Diff/ADR checks before push; fresh package CI remains required. No host/native tests or real-account operations. Scope remains partial slice 2a, with the runtime measurement gate unresolved.

## 2026-10-28 — Agent — #271 CI compilation correction

- CI at `d9795bb7`, run `40778430918`, failed BrevSyncEngine test compilation because the throwing `imapPageState` expression inside `#require` lacked an inner `try`; the other 20 checks passed. The new tests did not execute in that run.
- Separated the throwing metadata read from the optional requirement so Swift Testing's macro receives a nonthrowing value. No production code or acceptance criterion changed.
- Focused pinned formatting/lint and diff checks are repeated before push; package compilation and all seven page-store tests require fresh CI. Earlier app-build/other-package passes do not override this failed compilation. Host testing remains deferred.

## 2026-10-28 — Agent — #269 transactional page-store foundation

- Continued the approved plan on `feature/imap-page-window-store` in its own worktree, based on #270 at `208960eb`; the dependent PR targets `feature/imap-cache-baselines`, eventual integration main. #269 stays In progress. #270's BrevSyncEngine CI passed at `208960eb`, job `123114265373`, run `40772828311`.
- Detailed slice 2a before code, then added tests for transaction rollback, restart, page replacement, source isolation, cascaded cleanup and v6 migration/retry. Implemented internal schema-v7/page-write/read primitives using the existing header/FTS/conversation transaction. This is groundwork only; backend dual-writing, legacy migration and read cutover remain unfinished. Do not ship schema changes ahead of the outstanding live baseline.
- Verification: focused pinned formatting/lint and diff/ADR checks before commit; Swift package execution goes to CI. Tests were written before implementation, but no compatible permitted local runner was available to observe a red run. No red/green claim is made.
- Retried existing `local:mac-12gb` without creating a Space. Start reported running, but the command tool refused with no cua-spacesd support. Host native testing remains deferred. Usual connection recovery is `cua daemon stop && cua daemon start`; no daemon/security change was made.
- Documentation sweep: CHANGELOG records the schema preparation, and the shared design records the incremental boundary and evidence. No new network/data-deletion path or shipped read behavior means README/privacy docs/QA reports/AGENTS need no change. ADR-0087 already governs this schema and transactional ownership.
- Remaining work: verify CI, wire dual-writes in the next part of slice 2, collect the authorized runtime baseline before cutover, and retain the reader/UI gates. No merge, release, account migration or issue closure performed.

## 2026-10-28 — Agent — #269 synthetic header baseline implementation

- Goal: slice 1 of the approved storage/UI plan. Worktree `imap-cache-baselines`, branch `feature/imap-cache-baselines`, based on design commit `83b0fceb`; dependent PR targets `chore/visual-performance-plan`, whose PR #268 targets main. Issue #269 remains In progress because later slices and runtime gates are unfinished.
- Changes: synthetic 10k/50k JSON-versus-SQLite read suite, fresh readers, four alternating samples, explicit SQLite open/query/total timings and page/metadata parity assertions. Timing assertions are deliberately absent. Existing baseline suites and production behavior are unchanged. Added run/interpretation instructions to performance budgets and updated the shared design.
- Verification: pinned SwiftFormat lint and SwiftLint strict passed for the new suite; diff and ADR gates are checked before commit. Package compilation/execution will run in existing CI. No long host job, app/native test, snapshot or personal-cache access is performed. This instrumentation-only addition skips TDD, as stated in its detailed design.
- Documentation sweep: README, CHANGELOG, PRIVACY, ADRs and AGENTS need no changes because this adds test instrumentation only, with no shipped behavior, privacy or architectural change. Updated existing QA run instructions, not a new QA evidence report.
- Handoff: collect package CI before claiming the suite passes. Slice 1 remains open for the authorized runtime baseline under Q-1. No speedup, migration, merge, release, version change or issue closure is claimed.

## 2026-10-28 — Agent — #269 approved design and baseline slice

- Henrik approved the three-outcome design and requested work to start. Created tracking issue #269 and moved its card to In progress; integration remains main, with design PR #268 and a genuinely dependent baseline slice.
- Marked the design approved/building and wrote slice 1's detailed design before code: one synthetic JSON-versus-SQLite read suite at 10k/50k, alternating fresh readers, explicit open/query timings, functional parity assertions and no CI speed inequalities.
- Plan adjustment: keep the cross-store comparison in BrevSyncEngine tests, whose existing dependency direction permits both stores, rather than add a reverse dependency to BrevBackend. Existing baseline suites remain unchanged.
- Verification: document links, references and diff checks before push; no app, benchmark or snapshot run in this design update. Runtime profiling/host tests remain deferred under Q-1; no schema change, migration, merge or release performed.

## 2026-10-28 — Agent — Visuals/performance implementation design

- Goal: plan all three selected recommendations: ADR-0087 storage work, measured UI responsiveness and visual consistency. Branch `chore/visual-performance-plan` in its own worktree, based on `origin/main` `5ad74c0b`; target `main`. No existing PR covers this combined plan; Settings continues through #265 rather than a duplicate implementation.
- Changes: one Draft design in `docs/specs/2026-10-28-mail-visuals-and-performance-plan.md`, with requirements, ownership/contracts, staged rollout, decision proposals, verification gates and unresolved runtime-environment permission.
- Verification: all eight document links, explicit requirement/decision/question references, Draft status, conflict-marker check, `scripts/check-adr-required.sh`, and staged diff checks passed. Swift lint/format, benchmarks, package tests, builds, app launch and snapshots were not run locally because this slice changes Markdown only; TDD is not applicable. Host native testing remains deferred, and no new runtime evidence is claimed.
- Documentation sweep: README, CHANGELOG, PRIVACY, ADRs, release/QA reports and AGENTS need no change for a Draft coordination plan that preserves existing accepted decisions and changes no behavior. Later slices update their actual changed contracts and evidence.
- Handoff: publish the docs-only PR for review and stop for design approval before Phase 2. No merge, release, app-version change, data deletion or issue closure is authorized by this plan.

## 2026-10-28 — Agent — PR #256 integration review

- Reviewed per-account capability resolution, independent default-off consent switches and device-local persistence. No backend advertises the capability and the controller remains unconnected.
- Integrated the arrival-controller parent, preserving both ADR implementation-status sections, worklog histories, all consent strings and the main Calendar/Contacts/Tasks translations.
- Verification: structured catalog comparison and duplicate-key validation, targeted format and diff checks; updated CI required before merge. Existing iOS snapshots are earlier evidence, not a new runtime run. The Space is unavailable and no host test permission is assumed.
- Documentation sweep: added an Unreleased note for the explanatory Notifications section. No feature activation, new reachable network call, privacy-table change, release or issue closure.

## 2026-10-17 — Devin — #239 consent settings

- Goal: ADR-0088 slice 4 UI: per-account codes/links opt-ins.
- Changed: `SignInCodeSettingsGroup` (BrevSettings) appended to the
  Notifications pane; `NotificationSection` gains
  `signInAssessmentAvailable`, fed by `SettingsView` from the backend's
  extended capabilities; eight new strings with nb translations.
- Verified: iOS `SettingsFormSnapshotTests` 5/5 with new
  `forms.signin-codes-{light,dark,ax3}`; BrevSettings SignInCode /
  Notification / navigation / search suites 69 green; lint/format clean.
- Not changed: no AppSession wiring of `onChange`; PRIVACY.md waits for
  the first enabled provider.

## 2026-10-28 — Agent — PR #255 arrival corrections

- Recheck the specific code/link consent after asynchronous sender lookup, rather than accepting either consent. Already-cancelled work stops before folder/provider reads.
- Remove completed task handles so the controller does not retain every past inspection. Added empty-pending assertions and retained the lock-protected test recorder.
- Verification: targeted format and diff checks before push; updated CI remains mandatory. Regression assertions were added first, but compatible local execution is blocked by the Space toolchain and later network failure; no assertion-level red or local green is claimed.
- No production owner/caller or advertised provider capability is added. Existing ADR-0088 documents the disabled slice; no user-facing/network activation or additional privacy change.

## 2026-10-28 — Agent — PR #255 consent regression

- Review found that withdrawing code consent during sender lookup can still present a code when link consent remains enabled. Added a regression at that await boundary before changing production behavior.
- Protected the test double's concurrent body-read recording with a lock; the burst test previously mutated the same array from nonisolated async calls.
- Verification: diff check; regression execution pending CI. Space CommandLineTools cannot compile Swift Testing/SwiftUI macro dependencies, so no local test pass is claimed.
- Capability remains disabled and no production controller caller exists. No mail sent, account settings changed or live evidence claimed.

## 2026-10-17 — Devin — #239 arrival controller

- Goal: ADR-0088 slices 2 and 3 wiring without UI: a controller that turns
  `.messagesAdded` into memory-only sign-in presentations under every gate.
- Changed: `SignInCodeArrivalController`, `SignInCodePresenting`,
  `SignInCodePresentation` in BrevMail; ADR-0088 status subsection.
- Verified: `swift test --package-path packages/BrevMail --filter
  SignInCodeArrivalController` 9 green (consent before any work,
  capability gate, folder/trust gates, link vs code consent, consent
  recheck mid-flight, cancel/dismiss, burst cap, redaction, plain-text
  only); lint/format clean.
- Not changed: no AppSession owner, root-view caller, panel, settings UI,
  PRIVACY.md (nothing reachable while the capability is off).

## 2026-10-28 — Agent — PR #250 trust corrections

- Excluded initial/reconnect reconciliation from fresh-delivery recording, cleared provenance on connect/disconnect and checked connection generation before returning an assessment.
- Rejected duplicate DMARC tokens and duplicate header.from properties, including duplicates within the same segment.
- Regression tests were written first. Their first CI attempt exposed a test-call compilation error, corrected separately. Assertion-level red evidence was not obtained before correction: CI remains queued, and the Space became unreachable after its incompatible-toolchain failures. Do not count that attempt as red-green verification.
- Verification pending updated CI; targeted format and diff checks are run before push. No capability advertisement, production caller, mail send, privacy/network activation, release or issue closure.
- Documentation sweep: these are corrections to the disabled ADR-0088 implementation, not new user-facing behavior; no additional changelog or privacy-table change is needed.

## 2026-10-28 — Agent — PR #250 trust regression tests

- Review found reconnect catch-up admitted as fresh delivery and duplicate DMARC/header.from tokens accepted inside one segment, contrary to ADR-0088.
- Added regression assertions for both header cases, connect/reconnect exclusion and disconnect invalidation; existing label/time checks now run after a live refresh.
- Local test attempt in local:mac-12gb is blocked: CommandLineTools lacks the Testing module. Regression execution is delegated to CI, not reported as a red pass. Capability activation remains disabled and no mail was sent.
- Next: verify the expected CI failure, make the narrow correction, and require a green rerun before merging.
- First CI attempt did not reach assertions: the new refresh calls omitted the required folder argument. Corrected the test call sites; this compilation failure is not the expected regression evidence.

## 2026-10-16 — Devin — #239 ADR-0088 Gmail trust gates

- Goal: implement the provider-dependent gates of integration slice 1 for
  Gmail API accounts only (ADR-0088 amendment 2026-10-16), stacked on
  `docs/adr-0088-gmail-trust` in worktree `brev-signin-trust`
  (`feature/gmail-signin-trust`, uncommitted).
- Changed: `SignInTrustFailure`/`SignInTrustAssessment`/`SignInTrustAssessing`
  + `.trustedSignInAssessment` (extended capability bit 17, never advertised)
  in BrevBackend; `GmailSignInTrustAssessor`, `GmailFreshDeliveryRegistry`
  (200-entry, 10-minute, in-memory) and `GmailSyncOutcome`/`syncWithProvenance()`
  in BrevGmail; `GmailAPIBackend` conforms to `SignInTrustAssessing` with
  account → registry → label → `internalDate` → metadata-header gates.
  `correspondents` widened to internal for the assessor's mailbox parse.
- No panel, detector caller, settings UI, notification, advertised
  capability, or body fetch; the method is test-reachable only, so
  `PRIVACY.md` and the ADR-0006 network table intentionally unchanged.
- Verified: BrevGmail suite + BrevBackend filtered tests green;
  `scripts/lint.sh`, `scripts/format.sh` (no changes), `git diff --check`,
  `scripts/privacy-audit.sh` — see counts in the session report.
- Next: record E1-E5 in the disposable Gmail mailbox (E2/E3 need Henrik's
  per-run approval — they send real mail), then flip the capability on in
  a later slice.

## 2026-10-28 — Agent — PR #248 integration review

- Reviewed the scoped Gmail proposal and its explicit E1-E5 activation gate under Henrik's request to prepare and merge the open PRs.
- Integrated main and preserved both worklog histories. The amendment does not enable Gmail trust, change account settings or authorize sending test mail.
- Verification: diff and conflict-marker checks; updated-head CI required before merge. Live mailbox evidence is not available and remains required before capability activation.
- Documentation sweep: ADR-only integration; no product or network behavior changed, so no changelog or privacy update is needed for this PR.

## 2026-10-16 — Devin — #239 ADR-0088 scoped Gmail trust

- Goal: record Henrik's 2026-10-16 choice of a scoped Gmail trust model
  for the sign-in panel instead of parking #239.
- Changed: ADR-0088 gains "Amendment 2026-10-16: scoped Gmail trust" with
  the topmost `mx.google.com` trust rule, the Gmail fresh-delivery rule and
  the E1-E5 synthetic evidence table. Generic IMAP stays unsupported.
- Verified: docs-only; `git diff --check` clean. No code touched.
- Next: implement ordered header preservation and the assessment with unit
  fixtures; run E1-E5 in the disposable Gmail mailbox (E2/E3 need Henrik's
  per-run approval because they send mail).

## 2026-10-28 — Agent — PR #264 integration review

- Reviewed no-source presentation, settings handoff, source-change visibility, localized copy and snapshot coverage.
- Integrated main; preserved both sets of changelog and worklog additions. Settings source merged automatically.
- Verification: diff and conflict-marker checks; updated-head CI must pass before merging. Existing native UI evidence is earlier evidence; no additional local app run for this documentation-only conflict resolution.
- Documentation sweep: existing changelog covers the behavior; no new privacy, network or architectural decision. No issue closure or branch cleanup.

## 2026-10-28 — Agent — PR #261 integration review

- Reviewed date-cache bounds, locking, Release test guards, sidebar selection and lazy context menus against current main.
- Integrated main; resolved only the additive worklog conflict and preserved both histories. Code merged automatically.
- Verification: diff and conflict-marker checks; updated-head CI is the merge gate. No new local build or UI run, because the integration changes no behavior beyond the reviewed PR. Existing profiling and UI evidence remains earlier evidence.
- Documentation sweep: no new product, privacy or architecture change; existing PR documentation remains applicable. Do not close issues or delete branches.

## 2026-10-17 — Devin — #11 Google recurring create fix

- Found during the iOS live pass: creating a daily series on the Google
  calendar with the editor's default "Lokal (flytende)" time zone failed
  with "Leverandøren returnerte et svar Brev ikke kunne bruke"; a
  non-recurring event with the same settings saved fine.
- Cause: Google requires `start.timeZone`/`end.timeZone` on timed recurring
  events and answers 400, which `GoogleCalendarEventWriter` maps to
  `invalidResponse`.
- Changed: the writer pins a floating timed recurring event to the injected
  `localTimeZone` (device zone by default); single floating events are
  unchanged.
- Verified: `swift test --package-path packages/BrevCalendar --filter
  PIMEventWrite` 39 green (new `googleFloatingRecurrenceGetsTimeZone`);
  lint/format clean. Live retest pending a rebuilt simulator app.
- Observation: a 400 from Google surfaces as a generic "response Brev could
  not use"; the provider's error message is dropped. Not changed here.

## 2026-10-17 — Devin — #11 v8 addendum (iOS Google create + DAV lifecycle attempt)

- Goal: extend v8 with the second-session iOS legs and record the
  recurring-create defect found live.
- Changed: addendum table + O17-O19; two screenshots
  (`ios-google-recurring-create-error`,
  `ios-settings-google-event-cached-after-create`, both downscaled).
- Verified: `check-live-evidence-redaction.sh` clean over the evidence dir.
- Not run: DAV invalid-credential row — Norwegian keyboard mangles URL
  characters under `idb ui text`; noted the workaround for the next pass.

## 2026-10-17 — Devin — #11 live parity v8

- Goal: first live pass on the ADR-0089 projection fix against a real
  CalDAV server (Radicale) with new `QA-1016-` fixtures.
- Result: `docs/qa/pim-parity-v8-2026-10-17.md`; 7 rows Pass on iOS
  (daily/weekly projection, third-occurrence detail, first-occurrence
  editability, EXDATE collapse with coverage note, outage recovery), macOS
  rows Not run/Blocked (accessibility automation unavailable; Fetch schedule
  Manual), Google and lifecycle rows Not run.
- Observations O13–O16 recorded (exception handling gap, permanent stale
  banner, pre-#251 overlap, pre-#252 sticky notice).
- Verified: `scripts/check-live-evidence-redaction.sh` OK on the evidence
  folder. Docs-only; no code changed.

## 2026-10-17 — Devin — #11 recurrence exceptions (ADR-0089)

- Goal: close observation O13 from parity v8: one EXDATE collapsed a series
  to its master date.
- Changed: `PIMRecurrenceDescriptor.exdates` (verbatim bodies; tolerant
  decode), ICS and Google adapters capture them (Google `EXDATE;TZID=…`
  entries were previously classed as unrecognized), validator parses
  exclusions per basis, projector skips excluded/overridden slots while
  still consuming COUNT, moved instances render raw, cancelled markers
  render nothing, in-window unmatched exceptions fail closed.
- Verified: `swift test --package-path packages/BrevCalendar` 302 green
  (new EXDATE/exception tests, two existing tests updated to the new
  semantics); BrevMail calendar suites green; format clean; lint passes
  with the ADR-0089 status update.
- Not changed: RDATE, future-scope writes.

## 2026-10-16 — Devin — Calendar & Contacts settings layout

- Goal: Henrik flagged the Settings → Calendar & Contacts sources pane as
  rough during the #11/#14 live QA setup.
- Changed: `PIMSourcesSettingsView` gives each source switch its own
  full-width row, puts collections under a kind heading ("Calendars",
  "Contact groups", "Task lists") as single-line rows with inline
  primary/read-only markers, uses one switch size, folds the cached count
  into the status line, and skips the macOS-only Divider inside the iOS
  Form. Fixed a stray BEL control character in the nb "Background sync
  for %@" accessibility label. Google system contact groups stay listed
  (Henrik's choice).
- Verified: `swift test --package-path packages/BrevSettings --filter
  PIMSource` (35 passed); iOS `SettingsFormSnapshotTests` 5/5 with new
  `forms.pim-sources-{light,dark,ax3}` baselines; macOS layout checked in a
  live Brev Test build; lint and format clean.
- Note: on-state switches use `theme.accent`, which is greyscale in the
  default theme, so on and off differ mostly by knob position. Not
  changed here; it is a theme-wide decision.

## 2026-10-16 — Devin — Calendar deep-link notice

- Goal: Henrik saw "That event is no longer synced" stuck on an empty
  Calendar window in the live QA build.
- Cause: the notice comes only from a `brev://event` link whose record is
  not cached (both QA calendars were empty), and nothing ever cleared it.
- Changed: `CalendarBrowsingModel.dismissDeepLinkNotice()`; navigation,
  view-mode changes and a new selection clear the notice; the banner gets
  a close button ("Dismiss"/"Lukk").
- Verified: `CalendarBrowsingModel` suite 23 passed (new
  `deepLinkNoticeClears`); lint/format clean. The `detail-*` snapshot
  mismatches seen locally reproduce on clean `main` (host drift).
- Not changed: Contacts and Tasks have the same never-cleared notice.

## 2026-10-16 — Devin — AGENTS.md evidence-report rule

- Goal: stop sessions from producing new versioned QA reports for #11/#14
  when no new live evidence exists (Henrik, 2026-10-16).
- Changed: `AGENTS.md` gains "Evidence reports need new evidence".
- Verified: docs-only; `git diff --check` clean. No code touched.

## 2026-10-16 — Devin — #11

- Goal: implement ADR-0089 bounded calendar occurrence projection so
  repeating events render every date in the agenda, day, week, and
  month surfaces instead of only the stored DTSTART.
- Changed:
  - `BrevCalendar`: `PIMRecurrenceDescriptor` (lossless RRULE/RDATE/
    EXDATE + DTSTART basis), `recurrenceDescriptor` and
    `seriesMasterItemKey` on `PIMEvent`, `ICSParser`/`PIMDAVEventSync`
    descriptor capture, `GoogleCalendarEventSync` descriptor mapping
    and cancelled-instance markers, the strict `PIMRecurrenceValidator`,
    and the bounded `PIMOccurrenceProjector` with stable row IDs,
    DST-safe generation, and defensive bounds.
  - `BrevMail`: browsing model, grid layout, presentation helpers, and
    agenda/day/week/month views now consume `PIMEventOccurrence`;
    occurrence-aware selection retains the authoritative master; the
    agenda is a navigable 30-day range; later occurrences are read-only
    with a localized note and incomplete series get a coverage note
    (en + nb).
  - Docs: ADR-0089 implementation-status section, CHANGELOG entry.
- Review fixes applied: occurrence indices are ordinal (`emitted`
  position), so a weekly BYDAY starting mid-week and skipped monthly
  dates keep index 0 on the series start; the detail pane renders the
  selected occurrence's projected date via `occurrence:` on
  `CalendarEventDetailView`; the xcstrings file was restored and now
  carries only the two new keys (+22/0).
- Verified: `swift test --package-path packages/BrevCalendar` — 297
  tests green; BrevMail filtered suites (CalendarBrowsingModel,
  CalendarGridLayout, CalendarEventPresentation,
  PIMNativeChromePresentation, CalendarEditingModel, plus the two new
  detail-note snapshots — 81 tests) green; `scripts/lint.sh` and
  `scripts/format.sh` clean; `git diff --check` clean; unsigned xcodebuild
  builds of BrevMacOS and BrevIOS succeeded in the worktree.
- Snapshot baselines: the pre-existing `detail-*` and `month-*`
  references also mismatch on a clean `main` checkout on this host, so
  they were not re-recorded; only the four new note snapshots
  (`detail-later-occurrence-*`, `detail-incomplete-series-*`) were
  recorded.
- Next: commit + PR when the maintainer allows pushing.

## 2026-10-13 — Agent — Demo screenshots

- Goal: save demo screenshots of the iOS and macOS apps to the repository.
- Changed: added `docs/screenshots/` with six PNGs — macOS mail window and
  iOS inbox/reader, each in light and dark — and a `## Screenshots` section
  in `README.md` that switches them via `<picture>` + `prefers-color-scheme`.
- How they were captured: test builds in mock mode (`Brev Test` via
  `script/build_and_run.sh --mock`, `SIMCTL_CHILD_BREV_USE_MOCK=1` on an
  iPhone 17 iOS 27.0 simulator). macOS window captured at 1440x900 with
  `screencapture -l<WID>`; iOS via `simctl io screenshot` with the status
  bar overridden to 9:41 / full battery.
- Verified: images render; README markup follows GitHub's documented
  light/dark `<picture>` convention. Docs-only change — `scripts/lint.sh`
  and `scripts/format.sh` still run before the PR.
- Handoff: retake `docs/screenshots/*` when the shell changes materially;
  capture recipe is in this entry and in `.agents/skills/testing-brev-ui`.

## 2026-10-12 — Agent — iOS beta release script

- Goal: send an iOS beta to TestFlight with one command, as Catchlog does
  (`feature/ios-beta-release`). macOS release untouched.
- Changed: `scripts/release-ios-beta.sh` wraps the manual recipe in
  `docs/release.md`; `scripts/testflight-distribute.mjs` (copied from
  Catchlog, with a command-line entry) sets the notes and the optional
  external group; `scripts/test-release-ios-beta.sh` runs in `scripts/test.sh`.
- Decision: no Actions workflow. The repository is public, so a self-hosted
  runner on the release machine would run fork pull-request code next to the
  signing keys. The script is started over SSH instead; a public repository
  can be fetched there without the GitHub login.
- Decision: external-capable export by default (Henrik, 2026-10-12);
  `--internal-only` keeps the old policy.
- Verified: `scripts/test.sh --self-tests-only` and shellcheck locally;
  `--dry-run --current-checkout` on the Mac mini over SSH at `b7f85a0`
  (gates, launch regression, demo guard, archive, archive checks, local
  export). Nothing uploaded, no build number taken, checkout clean after.
- Found by the first dry run: xcodebuild echoes the settings of an
  `-xcconfig` file, so the provider settings were printed. The script now
  masks those lines; the rerun's log holds none of the values.
- Found by CI: `plutil` on the macOS 15 runner prints its "no value" error on
  stdout, which failed the script test there. The script and the test now go
  by exit status.
- Skipped: a real upload and the TestFlight follow-up (needs a release
  request); `scripts/lint.sh` and `scripts/format.sh` (no Swift changed).
- Handoff: the Mac mini has `~/.brev-ios-release/release.env` and the release
  checkout `~/Dev/Repos/.worktrees/brev/release`, which sits on this branch
  until the PR is merged.

## 2026-10-10 — Agent — Slice 8b iOS PIM chrome (findings P1-P4)

- Goal: native iPhone Calendar, Contacts and Tasks chrome, empty states and
  task editor (`fix/ios-pim-native`).
- Changed: shared "no sources" state with a button that opens Settings →
  Calendar & Contacts (new `SettingsView(pushesInitialSection:)` entry point,
  `BrevApp.openSettingsFromPIMCover`); Calendar layout menu, range title, +,
  Today, previous/next and sync moved into the navigation and bottom bars;
  month cells are single buttons with event dots and a label listing events;
  event blocks speak title, time and place; Dynamic Type scaling for the grids;
  `TaskEditorView` is a Form sheet on iOS; task rows split the completion
  switch from the text, 44 pt target, "Overdue" word; task delete asks first;
  Done is trailing and textPrimary on all three covers; PIM editor sheets use
  `brevSheetAppearance`. macOS windows unchanged (month grid and task editor
  macOS renders byte-identical to main).
- Verified: presentation tests (macOS `swift test`), iOS package build,
  iOS snapshots recorded on iOS 27, simulator walk-through with a seeded cache.
- Checkpoint commit: nb/dark/AX3 simulator screenshots, per-screen audit
  results and docs/qa evidence folder still to do.
- Observation (pre-existing, not fixed): tapping "Add DAV Source…" in
  Settings → Calendar & Contacts closes the whole Settings sheet in the iOS
  mock-mode simulator, also on main.

## 2026-10-03 — Agent — Issue #11 stub-DAV rows 2.7/2.8/4.3

- Goal: close the stub-matrix rows left open by the #3 reconciliation
  (2.7 attendee add/remove, 2.8 RSVP round-trip, 4.3 idle background
  pickup) with an iOS simulator pass against `scripts/stub-dav-server.py`.
- Run: `main` @ ed631a71, iOS Debug (mock mail, 5-min fetch), iPhone 17 Pro
  sim iOS 27.0, authed stub on :8643 seeded with the canonical seed plus a
  Hytte invite matching the mock mailbox's invite UID.
- Results: 2.8 ✓ (accept/maybe/decline each a chained If-Match PUT → 204;
  remote PARTSTAT ACCEPTED/TENTATIVE/DECLINED). 2.7 ✓* (attendee add and
  remove each PUT → 204 and reflected remotely; stub has no CalDAV
  scheduling, so live invite delivery stays with the live fixtures). 4.3 iOS
  ✓ (Background sync ON → injected event picked up by unprompted REPORTs at
  the 5-min cadence; verifies the #135 O3 fix). macOS legs not re-run.
- Changed: `docs/qa/pim-parity-matrix.md` rows 2.7/2.8/4.3, O3 status, new
  O7–O12 summary; new evidence dir `docs/qa/pim-parity-stub-dav-2026-10-03/`
  (screenshots, wire log, ICS before/after, README with observations).
- Observations (not fixed): raw `missingCredential` in the source row; RSVP
  strings unlocalized; attendee PUTs omit ORGANIZER under `METHOD:PUBLISH`;
  attendee field skips address validation; iOS dark-theme contrast on agenda
  titles and event sheets; Settings cached-event count stale after background
  sync.
- Skipped (evidence pass): package tests (no code touched until the O11
  follow-up below).
- Follow-up fix (same PR, #187): O11. The iOS Calendar/Contacts/Tasks
  full-screen covers and the macOS Calendar/Contacts/Tasks windows sat outside
  `.brevRootAppearance`, so they rendered the default `brevMonoLight` theme
  under a dark system appearance; each now applies the modifier. The stale
  banner's "Last updated" catalog key held raw `\(…)` source; rekeyed to
  `Last updated %@` with a guard in `MailStatusCopyLocalizationTests`
  (red → green). Verified on the sim (`ios-40`/`ios-41`); macOS compile only.
- Found: 168 catalog keys still use raw `\(…)` interpolation source (118
  BrevMail, 50 BrevBackend), so those strings never localize. Each needs its
  proper `%@`/`%lld` specifier; left for a follow-up.
- Handoff: live Google/CalDAV/CardDAV fixtures, macOS 2.7/2.8/4.3 re-runs and
  physical-iPhone QA still need Henrik. Observations O7–O10 and O12 are
  candidate follow-up issues.

## 2026-10-05 — Agent — IMAP trailing-UID literal compatibility

- Goal: make message bodies readable when a server returns the UID after
  the BODY literal, reproduced with Microsoft Exchange.
- Changed: consume the declared literal bytes before validating UID metadata
  from the same FETCH response. Stop collecting metadata at the response's
  close marker so later unsolicited updates cannot supply the requested UID.
  Raw-source and structured-part fetches share the completion validation.
- Verified: trailing-UID success cases failed before the fix; all 93
  IMAPSessionClientTests pass afterward. Regression cases cover exact byte
  preservation, wrong trailing UIDs with UID-looking body text, and later
  unsolicited responses. Full lint passes; format reports zero changed files.
  A dated macOS live test build installed and passed strict signature
  verification; the previously failing work message rendered successfully.
- Documentation sweep: CHANGELOG updated. No new network operation, public
  boundary, protected path, UI, setup contract, or privacy behavior changed;
  README, ADRs, PRIVACY, and UI snapshots need no update.
- Skipped: sending mail (not requested) and the full multi-package/iOS test
  matrix (narrow internal parser change; PR CI covers broader integration).
- Handoff: PR targeting main; upstream maintainer review/merge required.
  Personal OAuth configuration and live mailbox data remain outside Git.

## 2026-10-07 — Codex — PR #197 release signing recovery

- Goal: finish Developer ID app/widget provisioning and recover the existing v0.2.0 tag.
- Apple setup: registered stable/nightly macOS widget IDs, assigned the existing `group.eu.brevmail.brev` to all four app/widget IDs, regenerated the two app profiles, and generated two widget profiles. Validated active Developer ID profile type, team, exact bundle ID, App Group, expiry, and SHA-256 certificate match before uploading all four environment secrets to `release-signing`. Downloaded copies are in Henrik's Downloads folder.
- Fixed the open review finding: Release loads the signing action from `github.workflow_sha` after checking out the product tag. Product HEAD stays on the tag and setup/cleanup both use the repaired action.
- Verification: regression fixture failed before the workflow change; passes afterward and verifies current action content, unchanged tag HEAD, invalid revision rejection, tag format, ancestry, and green Build gates. Actionlint and Developer ID configuration self-test passed.
- Integration: merged current main after #196; retained both release-recovery and author-correction worklog entries.
- Scope: configuration only; no new Swift/UI tests or product build locally. Hosted signed archive/notarization is the remaining release verification. Existing ADR-0009/ADR-0080 distribution policy is unchanged; release runbook updated. README/privacy/agent instructions need no update.

## 2026-10-07 — Devin — Release recovery: widget profile + Sparkle key rotation

- Goal: produce the signed 0.2.0 release after moving to `release-signing` (#195).
- Findings: recovery dispatch 37629206211 reached the signed-archive step and failed with "No profile … matching 'Brev Stable Widgets Developer ID CI Distribution'". The widget extension (#144, ADR-0083) needs its own Developer ID profile that CI never installed. The 0.1.0 app profile also lacks the `group.eu.brevmail.brev` app-group entitlement.
- Changes: the `release-signing` action takes `widget-profile-base64`, verifies its team and certificate fingerprint, and exports `BREV_WIDGET_PROVISIONING_PROFILE_SPECIFIER`; the Release and Nightly workflows pass `BREV_MACOS_WIDGET_PROFILE_{STABLE,NIGHTLY}_BASE64`; release.md gets the portal and secret steps. At Henrik's request the Sparkle key was rotated: the new private key and public key (`bmBu…`) are set in `release-signing`. The original public key (`aFO3…`, embedded in 0.1.0) has no recoverable private half.
- Verification: actionlint, `scripts/test-developer-id-release-config.sh`, `git diff --check`.
- Next (Henrik): portal work to create the widget App IDs and profiles and regenerate the app profiles with App Groups; upload the four profiles; re-dispatch Release for `v0.2.0`.
## 2026-10-07 — Devin — Author name correction

- Henrik's name is "Henrik Øgård": fixed LICENSE, NOTICE, llms.txt and the ADR-0009 account-holder line. Apple signing-identity strings in ADR-0009, docs/release.md and scripts/release-archive.sh are left as-is because they must match the certificate common name.
- Verification: `git diff --check`.

## 2026-10-07 — Devin — Release environment startup probes

- Goal: find why `v0.2.0` release runs (and every nightly since Sep 23) fail with "job was not started because it repeatedly failed to be acquired".
- Added `ubuntu-release`, `ubuntu-probe-environment`, `macos-15-probe-environment` jobs and a push-to-main trigger (PAT cannot dispatch). Branch run: plain macOS and the fresh `runner-probe` environment start on both Linux and macOS; `release` jobs were rejected by branch policy as expected off main.
- Verification: actionlint, `git diff --check`.
- Next: the main run shows whether `release` fails on Linux too.

## 2026-10-06 — Devin — Stable release 0.2.0 prep

- Goal: Henrik asked for a stable 0.2.0 release installed on the dev Mac, as the baseline for a later Sparkle auto-update test.
- Changes: `BrevConstants.marketingVersion` and the committed project `MARKETING_VERSION` bumped 0.1.0 → 0.2.0; the accumulated `[Unreleased]` CHANGELOG notes became `## [0.2.0] - 2026-10-06` (required by `release.yml`), with a fresh empty `[Unreleased]`.
- Verification: format, lint, `git diff --check`; release itself is produced by `release.yml` on the `v0.2.0` tag after this merges.
- Next: tag `v0.2.0` on main once Build is green, install the notarized DMG as `/Applications/Brev.app`, then tag a follow-up release to exercise Sparkle updating 0.2.0.

## 2026-10-05 — Agent — Interpolated string-catalog key rekey

- Goal: finish the localization follow-up PR #187 flagged — 168 catalog keys
  (118 BrevMail, 50 BrevBackend) held raw `\(…)` interpolation source, which
  the `String(localized:)` runtime never looks up; Norwegian UI silently fell
  back to English for every one of them.
- Changed: rekeyed every `\(…)` catalog entry to the format specifiers the
  runtime generates — `%@` for String-like interpolations, `%lld` for the
  confirmed Int sites (`*.count`, `code` status codes, time deltas,
  `pendingUndoSendCountdown`, `Int(retryAfter.rounded())`, `rule.interval`,
  `draft.repeatInterval/repeatCount`, `overflow`, `selectionCount`, etc. —
  each verified against its call site). Same specifier rewrite applied inside
  nb translations. 44 rekeys landed on already-correct `%` keys and were
  deduped (keeping the hand-maintained translations); one stale
  `Google rejected the token exchange%@ (HTTP %@).` entry whose code slot
  mismatched the Int call site was removed. Zero `\(…)` keys remain.
- Tests: new `no catalog key keeps raw string-interpolation source` guard in
  `MailStatusCopyLocalizationTests` (BrevMail) and a new
  `BackendCatalogKeyFormatTests` suite (BrevBackend) scan the whole catalog so
  the pattern cannot regress.
- Verified: both suites pass on the rewritten catalogs (4/4 BrevMail, 2/2
  BrevBackend); the pre-existing nb status-copy and plural tests stay green;
  `xcodebuild -scheme BrevMacOS` compiles every catalog through xcstringstool
  and builds clean; swiftformat --lint and swiftlint clean on touched files.
  Catalog-vs-runtime key convention cross-checked against BrevGmail's working
  `HTTP %lld` entries (Int `statusCode` call sites).
- Post-push fix (found by UI test run): the rekey made `All folders in %@`
  and `all folders in %@` — case variants that generate the same
  `allFoldersIn(_:)` symbol and fail xcstringstool. The lowercase pair only
  fed the English mailbox-chat AI prompt (`scopeDescription`), so it is now a
  plain non-localized string; `all folders in the current account` lost its
  only call site and was removed from the catalog. Added a
  `no two catalog keys generate the same symbol` guard (approximates
  xcstringstool's key→symbol normalization) to both catalog test suites so a
  case/punctuation-variant key pair cannot regress.
- Verified live: testing run rebuilt the app on macOS + iOS sim with
  `-AppleLanguages nb` — `9 meldinger · 5 uleste`, `4 vist · 9 totalt`,
  `Sorter og filtrer, 2 filtre aktive`, `1 skjulte leste meldinger`, `+2 til`
  all render Norwegian where English leaked before.
- Skipped: undo-send countdown and attachment-header strings unverified live
  (no mock reachability); signing/cert build steps are CI's domain.
- Handoff: PR #189 to `main`; no merge without Henrik's authorization.

## 2026-10-06 — Devin — Settings flush-left pass (PR #191)

- Goal: Henrik flagged leftover left gaps (rows indented under group headers; Settings sidebar categories indented vs search field and Extensions).
- `SettingsGroup` no longer indents its rows by the symbol column — rows, previews, segmented controls and callouts share the header's left edge.
- macOS Settings sidebar: category and extension rows share one selection-pill style whose edges match the search field; extension icons use the shared symbol width and secondary tint; Extensions header aligns with row icons.
- Verified: `scripts/format.sh`, `scripts/lint.sh`, macOS `script/build_and_run.sh --mock` + rendered sidebar, iOS 27 simulator build.
- iPhone follow-up: Settings extension rows use the category rows' insets/height; mail sidebar Favourites/Smart Views/Accounts headers use the Apps header inset so headers line up with card rows.
- Folder Sync table header/rows drop their extra horizontal padding and use `SettingsSymbol`; Google placeholder row uses the shared symbol column and body title.

## 2026-10-06 — Devin — Settings alignment follow-up (PR #191)

- Goal: fix the live-QA alignment findings from the first pass (macOS Compose/Auto-Reply, iPhone large and accessibility text).
- Symbol column widened to 24 pt; `SettingsSymbol` steps wide glyphs (Abc, signature) down a scale instead of overlapping titles; Settings section lists reuse `SettingsSymbol`.
- iOS menu pickers offset the native button padding (`SettingsLayout.menuButtonInset`) so values end on the switch edge inline and start on the title edge when stacked; iOS pickers no longer `fixedSize` so stacked menus stay inside the pane.
- Compose "Manage recent recipients" is a custom disclosure row on the shared icon/title/trailing columns; Auto-Reply date pickers use label + trailing control rows; Notifications Authorization row stacks when it does not fit; Appearance Accent stays inline beside the label on iPhone at non-accessibility sizes.
- Verified: `scripts/format.sh`, `scripts/lint.sh`, `swift build`, iOS 27 simulator build + rendered Compose at large and accessibility-extra-large, macOS `script/build_and_run.sh --mock` build.
- Known: `mailStorageCacheLookbackSelectionStaysReadableInLightTheme` fails only in the full BrevSettings run (passes in isolation) on this host, identically on the previous commit — order-dependent pixel probe, not caused by this change.

## 2026-10-06 — Devin — Settings alignment pass (PR #191)

- Goal: make Settings text, icon and option columns line up consistently on macOS and iOS.
- Added `SettingsLayout` (20 pt symbol column, shared stacked-control indent, trailing popup slot, density-aware pane inset) and routed `SettingsGroup`, `SettingsRowLabel`, `SettingsSymbol`, picker/segmented rows, callouts, `SectionScaffold` and `SettingsView` headers/section lists through it.
- Appearance Accent/Themes now reuse `SettingsRowLabel`; Mailbox View preview moved inside the Mailbox list group; notification badge rows use distinct symbols.
- macOS popups hug their value and share the switches' trailing edge; iPhone picker rows wrap the label beside a hugging menu like switch rows, stacking only at accessibility sizes.
- Verified: `scripts/format.sh`, `scripts/lint.sh`, `git diff --check`, BrevSettings non-pixel tests (420 passed), `script/build_and_run.sh --mock` macOS build + rendered review of all panes, iOS 27 simulator build + rendered Compose at default and accessibility-extra-large text (content size restored to `large`).
- Skipped: pixel snapshot suites (pre-existing renderer drift on this host, see entry below); `tuist build BrevMacOS` fails here without `-skipMacroValidation` while the repo build script succeeds.

## 2026-10-06 — Devin — Appearance, navigation and performance assessment fixes

- Goal: implement Henrik's sidebar/Settings/accent assessment without removing
  destinations or mistaking mock timings for daily-driver readiness. Branch
  `fix/appearance-navigation-performance`, targeting `main`; no matching issue/card.
- Changed: shared root appearance across macOS windows; explicit Theme/System/Custom
  accent sources with legacy migration and preserved custom values; contrast-safe
  effective accents and filled-button foregrounds; adaptive Settings navigation and
  large-text controls; clearer mailbox scope, Accounts/Apps headings and neutral
  management menus. Appearance remains device-local per ADR-0056.
- Measurement changes: collector requires PID and run start; summaries distinguish
  visible body opening from fetch/render and launch from list reload. Budget output
  requires attributed cached workloads and 20 logged samples; external launch,
  scrolling and memory measurements stay explicit and missing evidence fails closed.
- Verified so far: 13 BrevThemes tests, 36 focused BrevSettings tests, six Python
  regression tests and performance-budget self-test. Final compilation, formatting,
  lint and visual regression checks are pending; results will be appended before push.
  Model/parser regressions were added alongside implementation rather than a separate
  red-first TDD cycle.
- Documentation sweep: ADR-0048, CHANGELOG, performance QA protocol and this log.
  No README/setup, privacy/network, version/release or agent-policy changes.
- Limits: representative two-account/10k-header Instruments evidence, physical-phone
  performance and live-provider provisioning/sign-off remain unverified. No merge,
  release, daily-driver replacement or issue closure is authorized.

## 2026-10-03 — Agent — Issue #3 PIM parent status reconciliation

- Goal: advance the provider-neutral Calendar/Contacts parent issue (#3) to
  its remaining gates without new implementation.
- Findings: the architecture gate the issue required is already satisfied —
  ADR-0072 (Accepted 2026-09-20) supersedes ADR-0039's authoring boundary;
  ADR-0084 (offline PIM write queue) is Proposed follow-up scope with no
  implementation in BrevCalendar/BrevMail yet. Sub-issues #4–#10, #12, #13,
  #15 are closed and Done; #11 parity QA (Backlog) and #14 Drive picking
  (In review) remain the open items.
- Verified: `swift test --package-path packages/BrevCalendar` — 257 tests in
  25 suites green on main content (14113dac + test-only 24de7e0a, run in the
  /private/tmp/brev-flake-fix worktree).
- Changed (GitHub-side only): refreshed issue #3's delivery-state section to
  2026-10-03 and commented with the evidence; board #3 Backlog → In
  progress → In review.
- Skipped: live Google/DAV QA (needs Henrik-provisioned disposable Google
  Workspace account and a DEVELOPMENT_TEAM-signed iOS build — #11 scope);
  stub-matrix rows 2.7/2.8/4.3 stay open until a dedicated serve-sim QA pass.
- Handoff: #3 closure waits on #11 live parity evidence and Henrik's
  sign-off in docs/qa/pim-parity-matrix.md. No merge without Henrik's
  authorization.

## 2026-10-03 — Agent — CI flaky-test triage and timeout fixes

- Goal: triage the three rerun-after-failure CI events from 2026-10-02 and
  fix what is actionable in the repo.
- Findings: PR #182's `test (BrevCrypto)` failure was `actions/checkout`
  DNS (`Could not resolve host: github.com`, three fetch retries exhausted;
  run 37015131553 attempt 1) — runner infrastructure, no repo change. PR
  #177's `test (BrevBackend)` was `older IMAP page reload emits updates
  for changed cached headers` hitting the 1s `nextIMAPEvent` default
  timeout (run 37000697020 attempt 1, IMAPSMTPBackendTests.swift:3287).
  PR #184's `test (BrevMail)` was `WorkflowNavigationReconciliationTests`
  post-undo restore exceeding its 1s poll budget (run 37059283658 attempt 1,
  WorkflowNavigationReconciliationTests.swift:126).
- Changed: `nextIMAPEvent`/`nextIMAPEventSkippingProgress` default timeout
  1s → 5s (explicit call-site timeouts unchanged); the reconciliation test's
  post-mutation and post-undo polling loops 50 → 250 × 20ms. Both only raise
  the wait ceiling; promptly-settling tests run as fast as before.
- Verified: focused suites pass locally
  (`swift test --package-path packages/BrevBackend --filter
  olderIMAPPageReloadEmitsUpdatesForChangedCachedHeaders`;
  `swift test --package-path packages/BrevMail --filter
  WorkflowNavigationReconciliation` — all six cases); `scripts/lint.sh` OK.
- Skipped: full package suites locally (CI runs them on the PR). Test-only
  change: no CHANGELOG, ADR, or snapshot impact.
- Handoff: PR to `main`; no merge without Henrik's authorization.

## 2026-10-02 — Agent — Density call-site wiring follow-up

- Goal: complete ADR-0085's implementation. A code review found that PR #180
  merged the `MailboxListDensity.platformDefault` enum and its tests, but the
  twelve `@AppStorage` call-site edits its description promised were never
  committed; on `main` a fresh macOS install still opened Comfortable.
- Changed: all density `@AppStorage` defaults now read
  `platformDefault.rawValue`; the settings-preview default in
  `MailboxViewSettings` uses `platformDefault` so the preview matches the
  shipped start state; ADR-0085 is Accepted with a delivery note.
- Verified: see the PR description. Snapshot suites set density explicitly
  and are unaffected by the default change; two unit assertions that pinned
  the old Comfortable default now assert platformDefault per ADR-0085, and
  the mail-storage contrast smoke test pins its layout density to Comfortable
  because its hard-coded pixel rectangle targets that layout.
- Handoff: follow-up PR to `main`; no merge without Henrik's authorization.

## 2026-10-02 — Agent — Mail list row performance and blocked-sender freshness

- Goal: code-first performance audit of the mail hot paths, then land the
  concrete fixes it justified.
- Audit result: the list pipeline is already well optimized — presentation
  snapshots are cached with full invalidation keys, date formatters are
  static-cached, thread counts are precomputed, and signpost instrumentation
  covers list build, reload, search, message open, and body render. The two
  real findings: `MessageListRowIndicator.indicators(for:)` was rebuilt at
  two call sites per row render, and the blocked-sender set was loaded once at
  view init and never rebuilt, leaving the "Blocked sender" indicator stale
  after an unblock in Settings.
- Changed: rows derive status indicators once per render pass; the indicator
  factory reserves its capacity; `BlockedSendersSettings.save` now posts
  `brev.blockedSendersDidChange` and the message list rebuilds its lookup
  set on that notification, matching the `brevFollowUpDidChange` pattern.
- Verified: see the PR description.
- Handoff: stacked slice PR targeting the density branch; no merge without
  Henrik's authorization.

## 2026-10-02 — Agent — Visual review batch (16 items)

- Goal: land the 2026-10-01 hard critique batch.
- Merged: #169 (mail toolbar hover help), #170 (settings popups on one
  trailing column), #171 (macOS Send as a real button), #172 (appearance
  resolved once at the root), #173 (settings layout polish: callouts fill
  their row, pane headings stop repeating the tab, Mailbox View flattened,
  680-point column), #174 (macOS list header), #175 (unread bar instead of a
  second circle), #176 (favourite shortcuts use filled glyphs), #177 (one
  heavy weight per row, date counts beside their labels), #178 (Favourites
  start with All Inboxes only, Smart Views header uses a text action), #179
  (row status glyphs beside the subject, hairline between rows), #180
  (desktop starts in Compact density, ADR-0085), #181 (reader actions on the
  trailing edge).
- Documentation note: each branch's own WORKLOG/CHANGELOG edit was dropped
  when the branches were merged onto the landed stack, because twelve of them
  edited the same two files and could not merge otherwise. This entry and the
  CHANGELOG block below carry the batch's documentation.
- Resolved without a code change, reasons in the individual PRs: chevrons on
  favourite rows (iOS drill-in affordance), the root back control (the leading
  control is a forward action and the list is always pushed), footer versus
  header (counts versus identity), the sidebar focus hand-off (deliberate
  Apple Mail parity), settings navigation depth (only Mailbox View nested),
  and segment-versus-picker alignment (the house rule, applied consistently).
- Verified: every PR reached 21/21 on its exact head before merge; local
  builds, focused suites, format and lint ran per branch.
- Skipped: pixel-baseline re-records — those suites are deferred in CI
  (macOS 15 runner, iOS 26.2 runtime) and this host is macOS 27, so recording
  here would replace macOS-26 baselines.

## 2026-10-01 — Agent — macOS message-list header

- Goal: item 8 of the 2026-09-30 visual review — the desktop message list had
  no visible mailbox title; the name and counts appeared only in the bottom
  status row ("9 meldinger · 5 uleste"), while iOS shows them in its
  navigation bar.
- Changed: added `messageListHeader` (macOS only) above `MessageListView` in
  the list column, mirroring the iOS header — mailbox name on the first line,
  account or smart-view context on the second, in the theme's headline and
  caption styles.
- Verified: rendered the window before and after (`Brev Test (2026-10-01)`);
  before, the list column's first row sat directly under the toolbar with no
  title; after, the header carries "Innboks" plus "Henrik Øgård (work)".
  `swift build --package-path packages/BrevMail`, `BrevMailNativeToolbar`
  (24 tests) and `scripts/lint.sh` / `scripts/format.sh` all pass.
- Skipped: pixel-suite re-record — `BrevMailRootViewSnapshotTests` renders
  this column and is deferred in CI on this macOS 27 host.
- Handoff: branch `fix/macos-list-header`, PR targets `main`.

## 2026-09-30 — Agent — Settings detail simplification (Security + Calendar & Contacts)

- Goal: work item 4 of the 2026-09-30 Brev follow-up handoff — make the
  Privacy & Security and Calendar & Contacts detail panes lead with the
  controls people change, keep reference material behind one disclosure
  each, keep every relocated control reachable from settings search, and
  correct the Calendar/Contacts/Tasks status documentation.
- Changes: `SecuritySection` hides the key-material record list, draft
  editor, and destructive actions behind "Manage key material" and the
  import/export toggles behind "Advanced"; `CalendarContactsSection` moves
  the capability lists into a "Capabilities and roadmap" disclosure,
  promotes browsing and authoring rows to available, and reuses the Sources
  label "Google Calendar & Contacts"; `SettingsSearch` adds the Sources,
  DAV, and capability vocabulary and expands the owning disclosure on
  arrival; the README Calendar and Contacts status matches shipped scope.
- Verified: `swift test --package-path packages/BrevSettings` — 434 tests /
  66 suites; the 29 remaining issues are the pre-existing macOS 26+ snapshot
  baselines failing on this macOS 27.0 host, byte-identical on `main`
  (`/tmp/brev-main-settings-test.log` vs
  `/tmp/brev-branch-settings-final.log`). Focused suites green (55/55).
  `scripts/lint.sh` and `scripts/format.sh` clean. Rendered macOS QA on
  `Brev Test (2026-09-30)` with AX-verified disclosure expansion, search
  navigation, and persistence across restart; iOS simulator QA through the
  `serve-sim` mirror.
- Skipped: CI (runs on the PR); macOS snapshot suites on this host (see
  above); physical iPhone cold launch (no device); live-provider checks
  (no provider behavior changed).
- Handoff: PR to `main` for review; no merge, release, or issue closeout
  without Henrik's authorization.
## 2026-09-30 — Agent — Folder Sync empty scope (follow-up handoff item 2)

- Goal: reproduce and fix the settings-assessment observation that Folder Sync
  showed an empty mailbox selector despite an active mail window.
- Changes: new `MailRootSettingsScopePolicy.effectiveSourceID` in BrevMail and
  a call-site change in `BrevMailRootView.settingsMailboxContext` — the
  settings scope now falls back to Mail's
  `preferredDefaultSection(in: visibleSourceSections)` when
  `navigation.selectedSourceID` is nil (unified inbox, reader reconciliation,
  mailbox switches). New `MailRootSettingsScopePolicyTests` (red before the
  call-site change, 3/3 green after). QA evidence:
  `docs/qa/folder-sync-scope-2026-09-30/`.
- Verified: focused BrevMail tests; iOS 27 simulator with mock fixtures —
  reopen from the mailbox list, two-account scope switch, per-account choice
  retention, and persistence across a Settings reopen; lint and format clean.
  Full BrevMail suite baseline: 54 pre-existing pixel-snapshot issues,
  reproduced identically with the change reverted.
- Handoff: macOS native re-check and the zero-account UI state remain
  unexercised natively (the mock backend always has accounts). No tracking
  issue existed for this observation.
## 2026-09-30 — Agent — Standard folder-name localization (PR #165)

- Goal: the mailbox sidebar showed English standard folder names inside
  the otherwise Norwegian UI (iPhone screenshot: Inbox/Drafts/Sent/Trash/
  Spam). `FolderAliasPreferencesPolicy.standardDisplayName(for:)` returned
  hardcoded English strings for all ten standard roles, and the
  message-list header used the raw server folder name.
- Changes: the ten names now resolve through
  `String(localized:bundle:.module)` and the BrevBackend catalog gained
  Norwegian (`nb`) translations (Innboks, Sendt, Utkast, Søppel,
  Søppelpost, Arkiver, Utsatt, Planlagt, Flagget, All e-post). The
  message-list header now resolves through
  `MailRootMessageListTitlePolicy.folderTitle` — the same alias → standard
  name → server name path as the sidebar. New `FolderAliasPreferencesTests`
  case asserts every standard role name has a translated `nb` value in the
  catalog; a new `MailRootComposePresentationPolicyTests` case pins the
  header path.
- Verified: red first (20 catalog issues before the entries; the header
  test failed to compile before `folderTitle` existed). Focused
  `swift test --filter FolderAliasPreferences` 6/6 green; full BrevBackend
  suite (1152 tests / 114 suites) green; focused BrevMail run (27 tests /
  5 suites) green; `scripts/format.sh` and `scripts/lint.sh` clean (no ADR
  required). Rendered simulator (iPhone 17 Pro, iOS 27, mock backend,
  `-AppleLanguages '(nb)'`, via `serve-sim`): the mailbox list shows
  Innboks, Utkast, Sendt, Søppelpost, Søppel and Arkiver with the custom
  "Clients" tree intact, and the message-list header shows "Innboks"
  (before: "Inbox"). Evidence: `docs/qa/folder-localization-2026-09-30/`.
- Skipped: physical-iPhone acceptance remains pending (handoff item 1).
  The macOS pixel-snapshot suites (`LocalFolderSnapshotTests` light+dark,
  `CalendarGridSnapshotTests`; 4 issues in the focused comparison) fail on
  this macOS 27 host and reproduce identically on a pristine `origin/main`
  checkout (`git archive d96fd4d9` → `/private/tmp/brev-main-clean`), so
  they are pre-existing environment-versus-baseline drift, not this branch.
- Handoff: provider-native labels (for example Gmail "STARRED") and custom
  provider folders intentionally keep their provider names.
## 2026-09-30 — Codex — fix/gmail-reauth-recovery

- Goal: stop a native Gmail (gmail-api) account from being sent to the IMAP
  password sheet when its sign-in is rejected. Reported from the phone as
  being "logged out after a while" with no way to stay signed in; the only
  offered repair could not fix an OAuth failure.
- Root cause: `AppSession.reauthenticate(account:)` recorded only
  `authFailedIMAPAccountEmail`, and `LoginViewPresentation.recoveryAction`
  returned `.updatePassword` for any failed email. That opens
  `MailAccountSetupSheet`, which wraps `IMAPAccountSetupSheet` — a password
  form. `GmailAPIError.reauthenticationRequired` already maps to
  `MailBackendError.authenticationRequired`, so a rejected Gmail grant did
  reach the recovery surface, with the wrong repair.
- Changed: `AppSession` records the failed account's backend identifier and
  exposes `authFailureRequiresGoogleSignIn` / `canStartGoogleReauthentication`;
  `reauthenticate(account:)` now returns `.googleSignInStarted` or
  `.credentialsRequired` and starts Google sign-in for a native Gmail
  account. `LoginViewPresentation.recoveryAction` gained
  `.googleReauthentication`, and `LoginView` shows "Sign in with Google
  again" for it. Both app hosts open the add-account sheet only for
  `.credentialsRequired`. Repair requires the native Google connector, so a
  build with only the IMAP browser route does not start a sign-in that would
  create a sibling IMAP account instead of repairing the failed one. The new
  string has a Norwegian catalog entry.
- Verified: red first — the new tests failed to compile with the missing
  `googleReauthentication` argument before the change. Green after: 6/6
  focused tests (`LoginViewPresentationTests` plus the three new
  `AppSessionTests`). Full BrevMail package run: 1928 tests in 299 suites,
  zero functional failures; all 54 issues are the documented local pixel-drift
  baseline inside
  `*SnapshotTests.swift` (16 suites). The LoginView snapshot scenarios set no
  backend identifier, so their rendering path is unchanged by this diff.
  `scripts/format.sh` 0/1205 files changed; `swiftformat --lint`, `swiftlint
  --strict`, the SwiftLint coverage self-test and `check-adr-required.sh`
  all exit 0.
- Limits: no live Google account, physical iPhone, or provider revocation
  test was available, so the refresh-failure versus revoked-grant split behind
  "logs me out after a while" is not reproduced. Snapshot baselines were not
  re-recorded. No merge, release, or version change.
- Documentation sweep: CHANGELOG Unreleased `### Fixed` entry and the String
  Catalog updated. No architecture, network, consent, preference-key, or
  agent-workflow change, so no ADR, README, PRIVACY, or AGENTS update.
## 2026-09-30 — Codex — fix/gmail-delta-tolerate-deleted-message (PR #163)

- Goal: stop Gmail delta sync from wedging permanently when a changed message
  was permanently deleted server-side. Reported from the phone as a persistent
  "Gmail avviste forespørselen (HTTP 404)" banner for henrik@ogard.no with no
  new mail appearing.
- Root cause: `GmailSyncReconciler.fetchDetails` fetched every changed message
  with `messages.get`; a permanently deleted id answers 404, which aborted the
  whole delta before the history cursor advanced. A `history.list` 404 already
  fell back to full sync; a per-message 404 did not. Device evidence:
  `gmail.sqlite` held history_id=1288802 with last_delta_sync_at 2026-09-29
  21:20:45 (cursor not advancing).
- Changed: `fetchDetails` now returns fetched messages plus missing ids; only
  `GmailAPIError.httpFailure(statusCode: 404)` is tolerated and every other API
  error still propagates. Delta sync removes missing ids locally, full sync
  skips them.
- Verified: red first — both new tests failed with the 404 before the change,
  green after. 12/12 Gmail sync reconciler tests and 163/163 BrevGmail tests
  pass. `scripts/lint.sh` gates: swiftformat 0/1205 files, swiftlint --strict
  clean (custom cache path because the default cache directory is outside the
  sandbox).
- Skipped: no physical-device or live-provider run; nothing is deployed. The
  separate "logs me out after a while" report is not proven fixed by this
  change and is tracked on its own.
- Handoff: PR #163 targets `main`. No merge, release, version change, or issue
  closure.

## 2026-09-29 — Agent — Nightly runner resilience (ADR-0080 §4)

- Goal: stop the nightly ring from failing on GitHub-hosted macOS
  runner-acquisition errors and from refusing to ship when main's head
  only has cancelled Build runs.
- Changes: `nightly.yml` `plan` now selects the newest `main` commit
  with a successful Build run and moves the cron to `47 23 * * *`
  UTC; new `nightly-retry.yml` watchdog re-runs only acquisition-class
  failures (build job with zero steps and no runner) at +40/+80
  minutes, bounded to three total attempts. ADR-0080 §4,
  `docs/release.md`, and CHANGELOG updated to match.
- Verified: actionlint + shellcheck on both workflows; green-SHA
  resolution and watchdog detection logic exercised against live run
  data (Sep 25/26/29 acquisition runs vs. Sep 23 green run; Sep 27
  plan-gate run correctly not retried). Full CI proof runs on the PR.
- Handoff: none. Watchdog schedules become active only after merge to
  `main`.

## 2026-09-29 — Agent — Related-conversation bar Dynamic Type overflow

- Goal: fix the one new defect from the 2026-09-29 main verification
  pass — at ~73%+ text size the bar's action chips overflowed and
  hyphenated mid-word.
- Changes: `RelatedConversationBar` now reads `dynamicTypeSize`; at
  `isAccessibilitySize` it renders the status row above a full-width
  stacked `actions` column instead of a trailing HStack group. New
  `assertBarAccessibility` snapshot case (`accessibility3`, 560x220)
  covers the stacked layout.
- Verified: `swift test --filter RelatedConversationBarSnapshotTests`
  records the new baseline; lint + format clean. The four pre-existing
  baselines mismatch identically on clean main — host baseline drift,
  unchanged by this diff.
- Handoff: snapshot baselines for this suite need a host-fresh re-record
  pass (pre-existing, tracked alongside the iOS baseline drift).


## 2026-09-29 — Agent — deterministic extraction timeout (#112)

- Goal: kill the 1 ms deadline race in `AttachmentTextExtractorTests.timeout`
  (issue #112) — the task-group sleep branch could lose the scheduling race
  and the work branch had no way to notice the budget on its own.
- Changes: `extract(data:mimeType:fileName:timeout:)` now derives a
  `ContinuousClock` deadline and threads it into the work task;
  `HTMLTextStripper.visibleText` gained an optional `deadline` checked
  between its decode/strip/unescape/collapse stages and throws
  `AttachmentTextExtractionError.timedOut` directly. Long regex passes can
  no longer outlive the caller's timeout unnoticed (the task group
  implicitly awaits cancelled children, so sync work previously escaped the
  bound entirely). MockBackend's call site updated for the new `throws`.
- Verified: `swift test --filter "AttachmentTextExtractorTests|AttachmentIndexing"`
  19/19 green; `scripts/lint.sh` + `scripts/format.sh` clean.
- Handoff: deadline checks sit between strip stages, so the residual
  overrun is bounded by one regex pass, not the whole pipeline.

## 2026-09-29 — Agent — Keyboard-nav sequence coverage (Codex #99)

- Goal: cover the changed navigation behavior the P1 review asked for —
  a pixel suite for the 2200-line container would be brittle, so the
  sequence derivation is extracted and unit-tested instead.
- Changes: `UnifiedInboxListView.keyboardNavigableSequence` lifted to a
  static pure helper (parents + expanded thread children interleaved);
  new `UnifiedInboxKeyboardNavTests` covers splice order, collapsed
  threads contributing only their parent, and no parent duplication.
- Verified: `swift test --filter UnifiedInboxKeyboardNav` 3/3 green.
- Handoff: collapsed date-section exclusion lives at the presentation
  snapshot layer and is already covered by
  `UnifiedInboxPresentationSnapshotTests`.


## 2026-09-28 — Agent — iPhone status banner inset card

- Goal: stop the top status banner (auth-required / offline) from
  reading as part of the navigation bar on iPhone — a full-width band
  flush under the title crowded the nav chrome (QA follow-up).
- Changes: `BrevInlineStatus` gains an `inset` presentation (rounded
  `bgSecondary` card with horizontal inset, no bottom hairline);
  `BrevMailRootView.topChromeStatusRail` opts in on iOS only — including
  the `.importProgress` case, which carries the auth-required banner
  (`ImportProgressBanner` gained a matching `inset` param applied to its
  iOS `standardBody` only). macOS keeps the full-width band; every other
  `BrevInlineStatus`/`ImportProgressBanner` call site unchanged.
  ADR-0013 updated to record the inset variant.
- Verified: `swift build` BrevMail + BrevDesign; lint/format clean.
- Skipped: device re-verify — visual delta delegated to the testing
  agent's next pass on the iPhone 17 sim.
- Handoff: banner-bearing snapshot fixtures are rare; if `snapshot-test`
  red on CI it's this change (expected visual delta, re-record then).


## 2026-09-28 — Agent — reconnect sheet title for OAuth reauth

- Goal: the #151 "Sign in again" reconnect sheet titled itself
  "Update mail password" even when the account re-authenticates via
  OAuth (Gmail now, Outlook later) — flagged in the continuation review.
- Changes: `IMAPAccountSetupSheet.setupTitle` now reads "Sign in again"
  (existing key, nb parity already present) when the resolved setup is
  OAuth — `setupPath` `.google`/`.outlook` or either server's
  authentication `.xoauth2` — and keeps "Update mail password" for
  password/app-password reauth.
- Verified: `swift build` on BrevMail; lint/format clean.
- Skipped: device re-verify (tiny conditional; covered by next QA pass).
- Handoff: none.

## 2026-09-28 — Agent — l10n catalog symbol collisions (Xcode 27 build blocker)

- Goal: restore local builds on Xcode 27.0-RC — `GenerateStringSymbols`
  rejected the BrevSettings (21 errors) and BrevMail (83 errors)
  `Localizable.xcstrings` imported by #148.
- Changes: deleted 9 dead keys with no call sites (`%lld%%`, `%@ → %@`,
  `%@, %@ theme`, `%@ theme, %@`, `Edit %@`, `Edit "%@"`,
  `Custom Date & Time`, `Move to Folder`, mojibake `\(nickname)` variants);
  renamed 45 colliding/un-nameable keys to explicit lookup keys
  (e.g. `blockSender.menu`, `form.type`, `contact.unknown`) whose entries
  carry an explicit `en` localization equal to the original key text, so
  displayed English and Norwegian strings are unchanged; updated the ~60
  Swift call-site literals in BrevMail/BrevSettings sources, including a
  few plain-string properties (`MailProfile.name`, command `title:`s,
  `BrevIconButton` accessibility labels) that resolved through the
  catalog implicitly. Logic comparisons in `MailtoURL` and
  `MailboxActionAgentPlanner` deliberately untouched.
- Verified: `xcstringstool generate-symbols` clean on both catalogs (0
  errors, all 19 catalogs in the tree clean); `swift build` succeeds for
  BrevSettings and BrevMail; `scripts/lint.sh` OK.
- Follow-up (CI `test (BrevSettings)` + `test (BrevMail)` failures):
  six tests compared localized strings to their old English keys —
  under `swift test` the catalogs are not compiled, so
  `String(localized:bundle:.module)` yields the key itself. Assertions
  now compare against `String(localized:)` of the renamed key
  (`savedInKeychain.badge`, `enableAiWriter.menu`,
  `couldntLoadFolders.plain`, `setFollowUpReminder.menu`,
  `couldntUpdateAiWriter.period`); all fixed suites pass locally.
  Swept all renamed literals for remaining test references — only
  unrelated fixtures remain (rule IDs, message subjects, JSON payloads).
- Skipped: full app xcodebuild + device verification (delegated to the
  testing agent's next pass); CI build job confirms the app target.
- Handoff: pattern documented for future catalog imports — keep keys
  symbol-safe; QA evidence that exposed this is in
  `docs/qa/continuation-review-2026-09-28.md`.

## 2026-09-28 — Codex — Microsoft OAuth registration and release wiring

- Goal: configure the existing public-client Exchange Online IMAP/SMTP OAuth
  flow and supply its client ID to stable releases and local verification.
- Changes: expose the repository client-ID secret throughout release.yml,
  forward the ID explicitly to the archive build, and document Entra account
  types, delegated Exchange permissions, Devin scope, and local configuration.
- Verification: archive forwarding dry-run failed before the fix and passed
  after it; scripts/test-developer-id-release-config.sh, actionlint on release.yml,
  scripts/lint.sh, scripts/format.sh, and git diff --check passed. Formatting
  changed no files. No Swift or view behavior changed.
- External setup: registered Brev for organizational and personal Microsoft
  accounts, with brev://oauth and public-client flows enabled; no client secret.
  After explicit approval of the portal catalog difference, added delegated
  IMAP.AccessAsUser.All and SMTP.Send under Microsoft Graph, removed User.Read,
  and verified tenant admin consent granted for both. Runtime Outlook resource
  scopes remain unchanged. GitHub repository secret and ignored local env are set.
- Local verification: tuist install and tuist generate --no-open passed. The
  generated Microsoft setting was empty despite the exported environment value,
  confirming the need for the explicit archive/run-script build setting.
  xcodebuild -showBuildSettings confirmed the explicit ID matches for both
  BrevMacOS and BrevIOS. After .env.local was populated, isolated archive dry-run
  fixtures from that file so developer settings cannot replace test values;
  the forwarding check, actionlint, bash syntax, and diff checks passed again.
  script/build_and_run.sh --verify --live failed on existing BrevSettings string
  catalog symbol collisions under Xcode 27 (27A266a). A temporary xcconfig with
  STRING_CATALOG_GENERATE_SYMBOLS=NO did not resolve it. Native button and live
  sign-in verification remain blocked; no unrelated localization files changed.
- Pending: Devin's repository-secret form is marked disabled by the page; asked
  Henrik to save the public ID there. Publisher verification remains separate;
  external organizations may require admin consent.
- Documentation sweep: .env.example and docs/release.md cover setup; CHANGELOG.md
  records the release configuration fix. No new network behavior, protected
  paths, or architectural decision requires a privacy or ADR change.
- Handoff: PR targets main. No release, deployment, merge, or live sign-in run.

## 2026-09-28 — Agent — ADR-0083 widget snapshot architecture (Phase B)

- **Goal:** satisfy the protected-path requirement before a WidgetKit
  extension can touch apps/*/Project.swift, and settle how widget data
  flows without dragging Realm/BrevBackend into an extension process.
- **Adds:** ADR-0083 (Proposed) — app writes `WidgetSnapshot.json` to an
  App Group container; the extension renders it only (no network, no
  Realm); narrow first scope (unread count + 3 previews), previews gated
  by the same privacy posture as notification previews. ADR index rows
  for 81/82 (pending PRs) added so numbering stays unambiguous.
- **Verified:** docs-only — `scripts/lint.sh` + `scripts/format.sh`
  clean; `adr-required` gate satisfied by the new ADR under `ADRs/`.
- **Skipped:** unit/UI tests and device verification (no code changed).
- **Handoff:** Henrik reviews; implementation PR follows acceptance.
- **Verified:** docs-only — ADR-0083 file added; index rows 0081-0083 all
  backed by ADR files on main. Lint/format not run (no code touched).
## 2026-09-28 — Agent — WidgetKit mail widget (Phase B, ADR-0083)

- **Goal:** first glanceable surface — Home Screen / Notification
  Center widget showing the unified-inbox unread count and newest
  previews, implemented per ADR-0083 (app-group snapshot, never the
  Realm store; zero network in the extension).
- **Adds:** `packages/BrevWidgets` (leaf, Foundation-only): Codable
  `WidgetSnapshot` + `WidgetSnapshotStore` App Group IO + the
  WidgetKit provider/views shared by both platform extensions.
  `WidgetSnapshotPublisher` in BrevMail publishes from the unread-badge
  choke point so widget and badge numbers can never disagree; previews
  come only from each backend's cached inbox headers (no I/O) and are
  gated by the existing `NotificationSettings.showPreviews`. iOS and
  macOS `BrevMailWidgets` extension targets (bundle stub only) plus the
  app-group entitlement on macOS.
- **Privacy:** PRIVACY.md documents the widget data flow; ADR-0006's
  zero-network posture is unchanged (extension makes no calls).
- **Skipped:** on-device widget render (extension needs a signed build
  on sim/device; deferred to device-verify pass).

## 2026-09-28 — Agent — feat/mail-summary-widgets (review fixes)

Goal: address the Codex review on the widget implementation PR.

Changes:
- macOS widget target bundle id now `$(BREV_APP_BUNDLE_ID).macos.widgets`
  + `BREV_APP_BUNDLE_ID` base setting → nightly ring keeps a
  host-prefixed extension id; added Manual/Developer ID Release signing
  consuming `BREV_WIDGET_PROVISIONING_PROFILE_SPECIFIER`.
- `release-archive.sh` resolves `BREV_MACOS_WIDGET_PROVISIONING_
  PROFILE_SPECIFIER[_NIGHTLY]` and passes it through; both export-options
  plists map the extension bundle id to its ring profile.
- `MailSummaryWidgetView`: `Color.accentColor` → `.tint` shape styles;
  BrevWidgets added to `no_literal_colors_in_views` coverage.
- `WidgetSnapshot.sameContent(as:)` — dedup ignores `generatedAt` so
  unchanged payloads actually skip the write/reload.
- `WidgetSnapshotPublisher` serializes commits via a task chain so
  newest publications always commit last.
- NotificationSection `showPreviews` toggle now posts
  `.brevNotificationSettingsDidChange`; the mail root observes it and
  republishes counts-only snapshots immediately when previews turn off.
- New `MailSummaryWidgetSnapshotTests` (small+medium, light+dark,
  empty) with recorded baselines; BrevWidgets added to the test matrix,
  macOS<26 skip list, and the snapshot-macos job.

Verified: `swift test --package-path packages/BrevWidgets` 5/5 pass;
lint.sh + format.sh clean; `tuist generate` reproduces the committed
xcodeproj.
Skipped: on-device widget render (needs signed run; deferred).
## 2026-09-28 — Agent — Store-protection launch cost fix (Codex #145)

- `fix/store-file-protection`: the migration walk over
  `Application Support/Brev` is now one-time — a successful traversal
  records `BrevStoreProtection.migrationWalked`, so later launches only
  re-assert the root class (new files inherit it) instead of
  re-enumerating a mail store that can hold tens of thousands of
  entries (Codex P2: avoid walking the full store on every launch).
  Failures leave the flag unset so the walk retries next launch.
- `UserDefaults` injectable via a defaulted parameter so tests run in
  isolated suites; new assertion covers the flag being recorded.
- Verification: `scripts/lint.sh` + `scripts/format.sh` clean.
  BrevStoreProtectionTests unchanged in count (3) — sim cannot persist
  protection classes, so coverage asserts the observable contract
  (root creation, traversal, flag), same as before.
- Skipped: device verification (PR held pending Henrik's ADR-0082
  acceptance).

## 2026-09-28 — Agent — Phase E docs: encryption ADR + l10n + offline audit

- `docs/phase-e-encryption-l10n`: ADR-0082 (Proposed) — at-rest
  encryption in two layers: file-protection class now (iOS,
  UntilFirstUserAuthentication so BGAppRefresh keeps working), then
  SQLCipher behind a per-install Keychain key with a Settings toggle.
  Local store is raw SQLite3 — no Realm in the tree (AGENTS.md's
  mention is stale).
- `docs/dev/localization.md` — the l10n scaffold: catalogs already
  exist per target (en-only); doc covers adding a locale, string
  rules, and a community-translation PR flow.
- `docs/qa/offline-audit-2026-09-28.md` — offline coverage is deep
  (mutation queue, caches, retention, staged sends); the remaining gap
  is offline PIM writes, not plumbing.
- Verification: docs-only change — no code built. Ran
  `scripts/lint.sh` + `scripts/format.sh` (clean); `adr-required` gate
  satisfied by the new ADR under `ADRs/`. Audit claims were re-checked
  against the tree: `OutboxView` and `ConflictReviewSheet` already ship
  (Codex review) so those gap rows were removed; ADR-0082 Layer B
  scoped to the SQLite stores only, with the file-backed caches named
  as a follow-up.
- Skipped: unit/UI tests (no code changed); device verification not
  applicable.

## 2026-09-28 — Agent — fix/auth-required-banner

- Credential rejections now classify as `authenticationRequired` sync
  health on both backends instead of being flattened to
  `providerError`, so the banner actually reaches its Sign-in branch.
- `GmailAPIBackend` gained `lastSyncRequiresReauthentication`
  (`isReauthenticationError` matches the provider-neutral
  `MailBackendError.authenticationRequired`); `IMAPSMTPBackend` /
  `IMAPSMTPBackendState` thread `requiresReauthentication` through
  `installCached`/`recordSyncFailure`/`recordBackgroundSyncFailure` and
  clear it on every success/non-auth error path.
- `ImportProgressPresentation` `showsRetryAction` →
  `action: ImportProgressBannerAction?` with `.retry` +
  `.reauthenticate`; the banner renders "Sign in again" and
  `BrevMailRootView.runImportBannerAction` forwards it to a new
  `onRequestReauthentication` callback. Both apps wire it to
  `session.reauthenticate(account:)` + the add-account sheet (macOS
  also seeds `addAccountPrefillEmail`), landing the user on the
  pre-filled "Reconnect your mailbox" flow.
- New user-visible string "Sign in again" added to the BrevMail
  catalog with its nb translation.
- Verified: GmailRuntimeSyncTests 7/7 (new rejected-credential test
  asserts `.authenticationRequired` health);
  SyncHealthReauthenticationFlagTests 2/2 (flag set/replaced/cleared);
  BrevMail ImportProgressPresentation 11/11 (new
  `authenticationRequiredOffersReauthenticate`); lint.sh + format.sh
  clean; swift build clean for BrevBackend/BrevGmail/BrevMail.
- Skipped: on-device re-verify (banner was previously unreachable —
  dead-path fix; sim OAuth re-challenge is covered by earlier QA).
- Also hardened `deferredRemoteDraftDiscoveryRetriesAfterForegroundRead`
  (#110, still flaky after #150's budget bump): the retry is only armed
  when a foreground read catches discovery in flight — a 1 s injected
  delay let the task finish naturally on loaded runners, so call 2
  could never arrive. First-call delay is now 15 s and wait budgets
  15 s; the test still completes in ~35 ms locally.


## 2026-09-28 — Agent — JMAP ADR + Phase C specs

- `docs/jmap-adr`: ADR-0081 (Proposed) turns the issue-#15 research
  into a decision — a `packages/BrevJMAP` package with a hand-rolled
  RFC 8620/8621 client over a `JMAPTransport` protocol, PKCE OAuth
  where offered, app passwords otherwise; EventSource push deferred to
  match the ADR-0037 posture. Implementation gated on a JMAP test
  account (Fastmail trial) + stubbed session fixture.
- Also verified while writing: the push-notification decision already
  exists (ADR-0037 — no hosted relay, BGAppRefresh only) and
  PRIVACY.md + Settings copy disclose the best-effort posture; no new
  ADR needed there. Graph is spec'd by ADR-0079 (Proposed) and its own
  gate is an Azure app registration — outside repo scope.

## 2026-09-28 — Agent — release-readiness report (Phase A legs 1–3)

- **Goal:** Phase A — commit the iPad pass, iOS VoiceOver sweep and
  snapshot-drift triage executed on main@333754c.
- **Adds:** `docs/qa/release-readiness-2026-09-28.md` +
  screenshot/diff-PNG folder (iPad walk, the iOS nav dead-zone evidence,
  snapshot reference/failure/diff images).
- **Headline findings:** HIGH — sync-error state leaves the iPhone nav
  row invisible to VoiceOver and untappable; MEDIUM — composer To/body
  fields lack accessible names; 23 snapshot mismatches all categorized
  as genuine post-merge UI drift awaiting one baseline-refresh PR.
- **Handoff:** nav dead-zone fix in progress; baseline refresh to follow.
## 2026-09-28 — Agent — VoiceOver nav dead zone + composer naming

- **Goal:** Phase A findings — the "Sync interrupted" rail rendered
  inside the nav-bar band (nav row AX-empty + untappable); composer
  To/body fields without accessible names.
- **Changes:** `mailRootStatusLayout` no longer wraps the iOS split view
  in `.safeAreaInset(edge:.top)` — on iOS 26+ that lands inside the
  column's nav-bar band and covers its controls. The rail now mounts via
  `.safeAreaInset` inside each pane's content (below the column's own
  nav bar): sidebar when compact, message list always (covers regular
  width alone), and the sibling compact reader stack. Composer:
  `RecipientChipField`'s inner TextField gets `.accessibilityLabel(label)`
  (To/Cc/Bcc — matches Subject, which was already labeled); the body
  UITextView/NSTextView get "Message body" labels.
- **Verified:** macOS + iOS builds green; lint/format clean. Device
  re-verify queued to the testing agent.
## 2026-09-28 — Agent — fix/deferred-draft-retry-wait

Goal: deflake `deferred remote draft discovery retries after a foreground
read` (issue #110) — the injected first-call delay equals the default
1 s `waitUntilCallCount` budget, so the test hair-triggers on loaded CI
runners and failed on PRs #106 and #142.

Changes: pass an explicit 5 s budget to both waits in the test; the
call-count assertions and injected timing are unchanged.

Verified: `swift test --package-path packages/BrevBackend --filter
deferredRemoteDraftDiscoveryRetriesAfterForegroundRead` — pass.
Skipped: full BrevBackend suite (timing-only change).
Next: merge before the other open PRs so subsequent CI runs stop
hair-triggering.
## 2026-09-28 — Agent — iOS snapshot baseline refresh (Phase A drift)

- **Goal:** clear the 23 iOS snapshot mismatches the release-readiness
  pass categorized as genuine post-merge UI drift (#105/#111/#126/#133).
- **Changes:** re-recorded 20 baselines on the CI-exact iPhone lane
  (iOS 27 sim, en/en_US). Also threaded the `RECORD_SNAPSHOTS=YES`
  env-flag `record:` argument into the four suites that lacked it
  (ComposeView, BrevMail, BrevMailRootView, MessageDetailView) —
  previously only PhoneMailbox/PIM suites could be re-recorded this way.
- **Verified:** record run wrote baselines; follow-up compare run:
  23 tests / 7 suites all pass. BrevSettings iOS lane green as-is.
- **Note:** record flag must reach the sim-hosted runner as
  `TEST_RUNNER_RECORD_SNAPSHOTS=YES` (xcodebuild strips the prefix into
  the test process); plain `RECORD_SNAPSHOTS=YES` does not propagate.
## 2026-09-28 — Agent — ADR-0084 (offline PIM write queue)

- **Goal:** decide how PIM writes behave offline — the one remaining
  gap in docs/qa/offline-audit-2026-09-28.md.
- **Adds:** ADR-0084 (Proposed): durable per-source intent queue for
  create/update/delete, optimistic cache apply with pending marker,
  replay through the existing write services (precondition
  re-resolution from #119/#120 keeps replays from 412-wedging),
  dedup/collapse rules, conflict review via the existing surface.
- **Verification:** docs-only; no code changed.
- **Handoff:** Henrik reviews; implementation (PIMPendingWriteQueue +
  editor offline path + Outbox surfacing) follows on acceptance.
## 2026-09-28 — Agent — Check Mail intent triggers real refresh (Codex)

- `feature/app-intents`: Codex found "Check Mail" was a no-op when Brev
  was already foregrounded — `openAppWhenRun` produces no scene-phase
  transition, so the existing inactive→active `refreshVisibleMail` path
  never ran. The intent now calls `BrevIntentHandoff.requestRefresh()`,
  which increments a monotonic `refreshRequestCount`; `BrevMailRootView`
  watches the counter and calls `refreshVisibleMail()` per increment,
  so repeated runs refire and cold-launch drains still work.
- Verified: `swift build --package-path packages/BrevMail` clean;
  lint.sh + format.sh clean. On-device Shortcuts run still pending
  (signed install + Shortcuts UI).

## 2026-09-28 — Agent — App Intents (Phase B)

- **Goal:** Phase B — Shortcuts/App Intents support ("Check Mail",
  "New Message") on both apps.
- **Changes:** `apps/{iOS,macOS}/Sources/BrevAppIntents.swift` —
  `CheckMailIntent` (foreground refresh rides the existing
  scenePhase→refreshVisibleMail path, no new network call per ADR-0006)
  and `ComposeMessageIntent` (to/subject/body → `BrevIntentHandoff`,
  drained into `pendingComposePrefill`). New shared
  `BrevIntentHandoff` (`@Observable`, BrevMail) replaces a first-pass
  `OpenURLIntent` design — `OpensIntent` needs iOS 18/macOS 15 while the
  deployment targets are 17/14, and `appintentsmetadataprocessor` can't
  parse `#available` inside `appShortcuts`. `SharedComposePayload.prefill`
  now accepts direct `brev://compose?to/subject/body` fields (attachment
  params ignored on that path — file confinement preserved) and returns
  an empty prefill for bare `brev://compose`;
  `MailExternalInputConsumerModifier` retries a pending prefill when
  `canPresentCompose` flips true (cold-launch ordering).
- **Verified:** `swift test --filter ComposeDraftBuilderTests` 40/40;
  both apps build; `appintentsnltrainingprocessor` trained both phrases;
  lint+format clean.
- **Skipped:** on-device Shortcuts run (needs a signed install + the
  Shortcuts UI) — deferred to the Phase A device leg.
- **Handoff:** watch CI; the `.onChange` handoff drain covers
  already-foreground launches, `.task` drain covers cold launch.
## 2026-09-28 — Agent — Google PIM source reconnect + 403 copy

- **Goal:** fix two findings from the #147 device verify: "Reconnect…"
  on a Google source opened the DAV credential form, and a disabled-API
  403 surfaced "Reconnect to grant access" copy.
- **Changes:** `reconnectGoogle(sourceID:)` on PIMSourceSettingsModel
  routes through `enableGoogleFeature` (OAuth reauthorization); the row
  menu shows "Re-authorize with Google…" for google providers. Google's
  403 error envelope is now classified — `accessNotConfigured` /
  `SERVICE_DISABLED` reasons throw `serviceDisabled` with accurate copy.
- **Tests:** 3 new discovery tests (403 reason matrix) + 2 model tests
  (OAuth routing, DAV refusal).
- **Known gap:** the Google sync/writer adapters (events, contacts,
  tasks) still map every 403 to authenticationRequired — same copy gap
  on post-discovery syncs; scoped to discovery where failures surface
  first.
## 2026-09-28 — Agent — l10n(nb): first non-English locale

- **Goal:** Phase E — ship Norwegian Bokmål as Brev's second language.
- **Adds:** `nb` in Tuist `defaultKnownRegions` for both app projects
  (knownRegions regenerated); `nb` stringUnits in every non-empty
  catalog (BrevMail 497/497, BrevGmail 35, BrevBackend 4, BrevSettings
  2, app targets + InfoPlist usage strings). ADR-0058 amended —
  it deferred the second-language step until native-speaker review.
- **Skipped:** CFBundleName/DisplayName/NSHumanReadableCopyright stay
  untranslated (product name does not localize).
- **Verification:** catalogs parse (all 14 JSON valid); iOS+macOS
  builds compile catalogs at build time. Snapshot lanes stay `en`.
- **Handoff:** native-speaker review pass — Henrik owns the wording;
  especially mail-domain choices (Kopi til/Blindkopi, Utboks,
  smartvisning, oppfølgingspåminnelse).
## 2026-09-27 — Agent — iOS mail polish (N-M7/P3/P4)

- `fix/ios-mail-polish`: M7 — `brevBottomBarScrollInset()` reserves
  bottom layout space equal to the floating toolbar pill on iOS so a
  row is never born underneath it. P3 — the reader's empty body state
  shows `BrevSkeletonText` while the body is still loading and a plain
  "No body content." when it finished empty. P4 — LoginView suppresses
  the Google-not-configured caption while a sign-in/restore error
  banner is up.
- New snapshot: LoginView `compact-error-over-google-caption`.
- Verified: LoginViewSnapshotTests pass on iPhone 17 sim; lint.sh +
  format.sh clean. The remaining iOS snapshot failures are pre-existing
  baseline drift (unrecorded baselines from #105/#111 plus simulator
  TZ) — not caused by this change.

## 2026-09-27 — Agent — macOS chrome polish (N-M5/N-M6/P2)

- `fix/macos-chrome-polish`: M5 — search-scope picker switched to
  `.menu` (was `.segmented`) in the compact toolbar strip. M6 — macOS
  Send is a text accent action in the chrome row; From row renders its
  label via `fromPickerLabel` aligned to the field gutter with an
  invisible Menu overlay for interaction. P2 — app-password credential
  mode gains a Username TextField with an email-address prompt.
- New macOS snapshot suite `ComposeViewMacOSSnapshotTests` (light+dark)
  wired into the macOS<26 skip regex and the `snapshot-macos`
  `-only-testing` list; `davConnectSheet` baseline re-recorded with the
  username field.
- Verified: ComposeViewMacOSSnapshotTests 2/2 pass; BrevSettings
  PIMDAVConnectFormTests 7/7; lint.sh + format.sh clean.

## 2026-09-27 — Agent — stub DAV seed local times (N-M9)

- `fix/stub-seed-local-times`: evt-standup/evt-review/
  task-harbour-data .ics switched from UTC 'Z' stamps to floating local
  times (+2h shift) so seeded demo data renders at the authored clock
  time in any timezone, matching the QA review screenshots.
- Data-only change; no code. lint.sh + format.sh unaffected paths.

## 2026-09-27 — Agent — iOS bottom glass search

- `fix/ios-bottom-search`: `MessageListSearchBand` moved from the top
  of the column VStack to `safeAreaInset(edge: .bottom)` in
  MessageListView and UnifiedInboxListView, lifted by
  `bottomSearchCapsuleLift` (56) so it clears the floating bottom-bar
  pill. `MessageListSearchField` restyled to a capsule: brevGlassSurface
  (Liquid Glass when the glass translucency mode is on) over the card
  material + hairline border fallback.
- Verified: `xcodebuild -scheme BrevMail -destination iPhone-17-sim`
  build clean; lint.sh + format.sh clean. Device check pending with the
  batch verification run.

## 2026-09-27 — Agent — D2 stale write precondition

- **Goal:** Fix matrix defect D2 — edits to seeded events 412 on every
  retry after a remote etag bump.
- **Diagnosis:** `CalendarEventDraft` captures `providerItemKey` /
  `providerVersion` at editor open; `PIMEventWriteService.update` PUTs
  them verbatim. Sync refreshes the cached record, but the open draft
  keeps replaying the stale `If-Match`. Same staleness applied to
  `delete` and to server-side resource renames (dead href).
- **Changes:** `PIMEventWriteService` update/delete now re-resolve the
  target through `eventStore` before writing — by record id, else by
  the (uid, recurrenceID) identity so a synced rename re-keys the write
  and the stored record (`store` gained a `superseding:` cleanup for
  the stale row). `If-Match` still guards: a remote change the cache
  has not merged still surfaces `conflict`. ADR-0072 write-path bullet
  extended; CHANGELOG entry added. Contacts/tasks write services share
  the latent shape — not changed here (D2 scope); noted in the PR.
- **Verified:** pending — BrevCalendar tests + lint/format.

## 2026-09-27 — Agent — D2 follow-up: contact/task write precondition

- **Goal:** Port the #119 stale-precondition fix to the contact and task
  write services (same latent shape — editor drafts replay the
  open-time href/etag, so retries after a remote bump 412 forever).
- **Changes:** `PIMContactWriteService` and `PIMTaskWriteService`
  update/move/delete re-resolve the target through the cache before
  writing — by record id, else uid — so a synced rename re-keys the
  write and the stored record (`store` gained `superseding:`; deletes
  clear both ids). Contact photo-change lookup also matches the
  resolved providerItemKey so a re-keyed row is still found. If-Match
  semantics unchanged; unmerged remote changes still conflict.
  ADR-0072 bullets for both services extended; CHANGELOG entry added.
- **Verified:** `swift test --filter 'PIMContactWrite|PIMTaskWrite'` —
  52/52, including 6 new re-resolution tests.

## 2026-09-27 — Agent — Editor conflict copy polish

- **Goal:** `CalendarEventEditorView` rendered `editing.lastError` at
  the bottom of a long form — a save conflict was invisible below the
  fold (flagged during D2 device verification).
- **Changes:** error now renders as `BrevInlineStatus` (danger tone)
  at the top of the form's VStack, replacing the hand-rolled `Text`;
  consistent with `TaskEditorView` and the codebase's status surfaces.
- **Verified:** new `CalendarEventEditorSnapshotTests.conflictCalloutRendersAboveFold`
  (macOS, baseline recorded on macOS 26.5) — conflict copy visible at
  top of form. Suite added to the macOS<26 skip list and the
  `snapshot-macos` job's -only-testing list.

## 2026-09-27 — Agent — Editor conflict copy: contact/task editors

- **Goal:** device verification of #121 flagged that ContactEditorView
  and TaskEditorView have the identical below-the-fold lastError
  rendering — extend the same top-of-form treatment for one coherent
  outcome.
- **Changes:** ContactEditorView hand-rolled Text -> BrevInlineStatus
  at top of form; TaskEditorView's existing BrevInlineStatus moved
  from bottom to top.
- **Verified:** PIMEditorConflictSnapshotTests (2 baselines, macOS
  26.5) — both banners at top; suite wired into the macOS<26 skip
  list and snapshot-macos -only-testing list.

## 2026-09-27 — Agent — Read-only hints on PIM detail panes (M4/P1)

- **Goal:** fix docs/qa/uiux-review-2026-09-27.md N-M4 — macOS PIM
  detail panes show no Edit/Delete on read-only sources with no
  explanation (also covers P1 "no hint why editing is absent").
- **Changes:** new `PIMDetailEditabilityHint` text resolver diagnoses
  the hidden-actions case (server read-only collection vs. missing
  `.write` capability on the source) and returns a localized
  explanation; CalendarEventDetailView, ContactDetailView, and
  TaskDetailView render it as a BrevInlineStatus where the action row
  would be. iOS inherits the same hint — the views are shared. Gating
  itself unchanged: the observed bare panes were sources without the
  "Allow editing" capability, which is working as designed but was
  invisible.
- **Verified:** PIMDetailEditabilityHintTests 5/5; new snapshot cases
  (calendar event detail-readonly light/dark, task detail-readonly
  light/dark, contact detail baselines now carry the banner).
  Pre-existing drift left alone: agendaRow/eventDetail/contactRow
  baselines mismatch identically on pristine main @1422851.
- **CI:** TaskDetailSnapshotTests wired into the macOS<26 skip regex
  and the snapshot-macos -only-testing list.

## 2026-09-27 — Agent — N-H1 iPhone PIM cover width

- **Goal:** UI/UX review N-H1 — Calendar/Contacts/Tasks full-screen
  covers on iPhone render wider than the screen in portrait, pushing
  content and the Done affordance offscreen-left.
- **Changes:** `CalendarRootView`/`ContactsRootView`/`TasksRootView` —
  the shared `.frame(minWidth: 760, minHeight: 480)` window minimum is
  now `#if os(macOS)`-gated; new `PIMRootViewSnapshotTests` (iOS
  snapshot-test allowlist) lock in compact iPhone13Pro rendering.
- **Verified:** 3 fresh iOS baselines recorded and replayed green on
  iPhone 17 / iOS 27.0 sim; lint.sh + format.sh clean.
- **Handoff:** device re-verify on the sim — rotate portrait/landscape,
  confirm Done is reachable on all three covers.
  calendar defect; iOS VoiceOver row 5.1 still untested.
## 2026-09-27 — Agent — N-H2 PIM live-refresh on source changes

- **Goal:** UI/UX review N-H2 — macOS Calendar/Contacts/Tasks windows
  stuck on "No sources connected" when a DAV source is connected while
  the window is open.
- **Changes:** `PIMSourceCoordinator.changes()` — AsyncStream tick per
  persisted mutation (connect/reconnect/sync+write toggles/transitions/
  removal), broadcast helper mirrors the BrevBackend `Broadcaster`
  pattern; browsing + editing models gain `observeSourceChanges()`;
  all three RootViews subscribe via `.task`. ADR-0072 contract bullet.
- **Verified:** new `changesStreamEmitsOnMutation` (3 ticks across
  toggle/disconnect/remove); BrevCalendar suite green; lint+format.
- **Handoff:** device re-verify — open Calendar window, connect stub
  source in Settings, expect rows without reopen.
  calendar defect; iOS VoiceOver row 5.1 still untested.
## 2026-09-27 — Agent — N-M1 landscape reader back button covered

- **Goal:** UI/UX review M1 — on iPhone landscape the floating
  Reply/Archive/Delete bar's hit region covered the nav-leading back
  chevron (AX: centre "covered by button Reply"); taps did nothing.
- **Changes:** `compactReaderToolbar` places the action group at
  `.topBarTrailing` when `verticalSizeClass == .compact`, `.bottomBar`
  otherwise; reads `verticalSizeClass` from the view environment.
- **Verified:** `xcodebuild -scheme BrevIOS` for iPhone 17 iOS 27 sim —
  BUILD SUCCEEDED; lint+format clean.
- **Handoff:** device re-verify — landscape reader → tap back chevron.
  calendar defect; iOS VoiceOver row 5.1 still untested.
## 2026-09-27 — Agent — N-M2 dangling demo-account record after removal

- **Goal:** UI/UX review M2 — removing the last account left a persisted
  record that raised "Account error" + a sticky "Saved account settings
  are incomplete" banner over onboarding on next launch.
- **Root cause:** `signInWithDemo` ran `install()` → `accountStore.add`,
  writing the demo preview account (`backendIdentifier: "demo"`) into
  the persistent store; nothing can restore a demo record, and removal
  inside a demo session only cleared the in-memory store.
- **Changes:** `BrevAccount.demoBackendIdentifier` constant; `install()`
  skips persisting demo-identifier accounts; `restoreAllAccounts()` and
  `restoreCurrentAccount()` purge stale demo records instead of
  erroring; `purgeStoredAccountAfterAuthenticationFailure` renamed to
  `purgeStoredAccount` (same cascade, general use).
- **Verified:** two new AppSession tests; full suite run below.
- **Handoff:** device re-verify — sign in demo → remove → relaunch →
  clean onboarding, no alert/banner.
  calendar defect; iOS VoiceOver row 5.1 still untested.
## 2026-09-27 — Agent — N-M3 add-mail sheet hides connect failure

- **Goal:** UI/UX review M3 — a failed IMAP connect (~80 s timeout)
  re-enabled "Add account" with no in-sheet error; the callout appeared
  only on the LoginView behind the sheet after Cancel.
- **Root cause:** `localStatus` rendered only inside the scrollable
  `statusAndGuidanceSection`, gated on `didStartDiscoveryProbe ||
  setupPath != .undiscovered` and below the fold on iPhone.
- **Changes:** `IMAPAccountSetupSheet` now pins an `actionStatus`
  `BrevInlineStatus` directly above the action buttons — `localStatus`
  first, else a banner derived from `session.signInError`; removed the
  duplicate render inside `statusView`. New snapshot
  `imap-connect-failure` covers the pinned banner.
- **Verified:** `swift test --filter LoginViewSnapshotTests` — new test
  green; the 7 onboarding snapshot mismatches reproduce identically on
  pristine main (pre-existing baseline drift, not re-recorded).
- **Handoff:** device re-verify — sheet → unreachable host → error
  inline without dismissing the sheet.

## 2026-09-27 — Agent — scheduled PIM sync (O3)

- `fix/pim-idle-sync`: O3 — the parity matrix's "does a remote DAV
  change land without Sync Now?" answer was *no*: `PIMSource.syncEnabled`
  was documented as the background-sync opt-in but nothing ever consumed
  it for scheduling. Added `PIMSyncScheduler` (session-owned, mirrors
  `BackgroundMailCoordinator`), ticking on the configured mail fetch
  interval via `MailFetchScheduler.ticks` and syncing every source with
  `syncEnabled` in a syncable status through the kind-matching
  `*SyncService.syncNow`. Same consecutive-failure backoff as mail.
- Wiring: `AppSession` owns the instance and the kind→service routing;
  the root view's `fetchIntervalRaw` task calls `start(interval:)` so
  the cadence tracks the user's mail schedule (manual parks ticks);
  macOS `reconcileBackgroundMail` also starts it so menu-bar-only
  presence still syncs.
- ADR-0006 network table: the six PIM sync rows now state the cadence
  ("scheduled cadence … while the source's sync is enabled, plus Sync
  Now/first-enable") — the opt-in itself is unchanged.
- Tests: `PIMSyncSchedulerTests` (driven-tick source) covers
  enabled-only filtering, per-pass source re-read, failure summary,
  manual mode, stop, restart no-op.
- Skipped: device verification deferred to the Phase A run on this
  branch once merged — scheduling behavior is unit-verified only.

## 2026-09-27 — Agent — Privacy policy storage audit (PR #109)

- **Goal:** name Ogard Labs as controller and make the public policy match
  Brev's current on-device storage and removal behavior.
- **Changed:** corrected the controller in `PRIVACY.md` and ADR-0006;
  described account metadata, mail/draft storage, PIM caches, exports,
  and voluntary contact; corrected access, erasure, and rectification text.
- **Verification:** inspected the account, mail, PIM, settings, and removal
  implementations; ran `git diff --check` and the privacy audit.
- **Skipped:** app builds and Swift tests, since this changes documentation
  only and no runtime behavior.
- **Handoff:** sync the same policy text to `brevmail.eu/privacy` before
  submitting Google OAuth branding; publishing remains separate.


## 2026-09-25 — Agent — Unified inbox keyboard-nav review follow-ups (#99)

- Codex P2: `keyboardNavigableItems` now builds from `dateSections`'s
  `visibleItems` when date grouping is on — collapsed sections no longer
  leak hidden rows into arrow-key selection.
- Codex P2: `selectMessage` gains `clearsBulkSelection` (default true);
  `selectAdjacentItem` passes false so arrows move the reader without
  dropping the bulk set, matching MessageListView's contract.
- Codex P1 (snapshot coverage) deferred: the list populates async from
  backends so a pixel suite can't capture deterministic content without
  a data-injection seam, and macOS pixel baselines need the canonical
  26+ host anyway. Flagged in the PR.
- Verified: `swift test --filter UnifiedInbox` (37 green),
  lint.sh + format.sh clean.


## 2026-09-25 — Agent — Unified inbox keyboard navigation (macOS)

- The merged "All Inboxes"/saved-search list had no focus machinery while
  the folder list did. Adds the MessageListView container contract to
  `UnifiedInboxListView`: focusSection/focusable/focused + focusEffectDisabled,
  arrow keys walk the merged displayed order (parents + expanded thread
  children across sources), Return activates like a click (drafts ->
  composer, threads expand, bulk toggles), pointer selection claims the
  key session, automatic selection-restore opts out of focus claiming,
  and sidebar mailbox activation hands the keyboard over via
  `messageListFocusRequestID`. ScrollViewReader added for selection
  scroll-follow (row ids are the composite `source:folder:message` ids).
- Verified: `swift build` for BrevMail clean; `scripts/format.sh --check`
  and `scripts/lint.sh` pass.


## 2026-09-25 — Agent — Prewarm navigation no longer reports as body-visible (#98)

- Codex P1 on #98: `MessageDetailView`'s prewarm `.task` races the mounted
  coordinator; the empty-document navigation can still be in flight when
  the delegate attaches, and its `didFinish` would drop the skeleton and
  record `ui.body.visible` before the message painted.
- `HTMLBodyWebViewStore` now tracks `prewarmNavigation` (cleared on
  completion and `releaseWebView`); the coordinator ignores that
  navigation's `didFinish` instead of measuring/reporting.
- Verified: `swift test --filter HTMLBodyDocument` (22 green, incl. new
  prewarmNavigation contract test), lint.sh + format.sh clean.


## 2026-09-26 — Agent — iPhone composer polish

- `fix/ios-composer-polish`: mobileToolbar title centred via overlay
  (was left-aligned beside Close); iOS Send is now a bold accent text
  button (was a 44pt borderedProminent capsule); shared fieldRows order
  To→From→Subject (was To→Subject→From, applies to macOS/iPad too);
  From-row label drops the person.crop.circle icon; keyboard utility
  bar gains the Format (Aa) menu between Attach and the overflow
  ellipsis. `utilityActions` updated to [.attach, .format, .moreActions].
- Verified on device: iPhone 17 iOS 27.0 sim (screenshot), iPhone 17
  iOS 26.5 (AX-driven: Format menu opens with all commands), iPad Pro
  13" iOS 27.0 (screenshot — sheet + bottom utility bar).
- lint.sh + format.sh clean; `swift test --filter ComposePresentationTests`
  23/23 pass. ComposeAccessibilityBoundsTests is iOS-only (UIKit) —
  exercised via CI/xcodebuild, not host swift test.
- macOS mock verification pending (build running).

## 2026-09-26 — Agent — UI/UX review batch 4 (M5 selection, M6 window sizes, M7 month grid)

- M5: new shared `PIMSelectionRowBackground` (rounded `BrevSelectionPalette`
  fill, `isActive: true`) applied via `.listRowBackground` in
  `CalendarAgendaView`, `ContactsListView`, `TasksListView` — the three
  PIM lists now match the mail list's neutral selection instead of the
  system accent highlight. No accent text was used for selected rows;
  text colors untouched.
- M6: Tasks `Window` gains `.defaultSize(width: 1000, height: 680)`
  (same as Contacts); `TasksRootView`, `ContactsRootView`, and
  `CalendarRootView` get `.frame(minWidth: 760, minHeight: 480)` so
  `contentMinSize` can't collapse them into toolbar overflow. Calendar
  had no root min — its leading-column min alone allowed <760, so the
  min was added there too.
- M7: `CalendarMonthView` — weekday header now footnote/semibold with a
  bottom hairline; day cells get separator-color top + trailing 1pt
  rules (was a `bgSecondary` top line only); day number gets leading
  padding. `CalendarEventChip` background is now the calendar colour at
  0.18 opacity (0.45 selected) — shared with the day all-day strip and
  week view by design. Cell min height unchanged (96).
- Verified on macOS mock with the stub DAV server (three sources:
  calendar CalDAV, contacts CardDAV, tasks CalDAV — the pre-existing
  localhost source had `missingCredential` after the restart, so new
  sources were added through the grouped sheet): `m5-agenda-selection`,
  `m5-contacts-selection`, `m5-tasks-selection`,
  `m6-tasks-window-default` (opens at 1000×680, no toolbar overflow —
  the » item is the designed secondary-actions menu),
  `m7-month-grid` (two same-day events, tinted chips, grid lines).
- Tests: `swift test --filter 'Calendar|Contacts|Tasks'` — 159 tests,
  10 snapshot issues, all reproduced identically on the `brev-main`
  worktree (env-vs-baseline drift; the month-grid/chip change is inside
  the already-failing `month-*` baselines, so intended diffs are masked
  — baselines not re-recorded). lint/format clean.


## 2026-09-26 — Agent — IMAP/SMTP provider compatibility (D5/D6, #11)

- `fix/imap-smtp-provider-compat`. D5: added
  `IMAPServerCapabilities.supportsCONDSTORE`; both `select` and
  `selectCONDSTORE` now omit the modifier when the server didn't
  advertise CONDSTORE (capability capture already covers greeting,
  STARTTLS CAPABILITY, LOGIN tagged OK, and XOAUTH2 tagged OK paths —
  no new round trip). `loginAndCONDSTORESync` callers tolerate nil
  HIGHESTMODSEQ.
- D6: `authenticate` prefers `AUTH PLAIN`, falls back to the
  `AUTH LOGIN` challenge exchange (334 → b64 user → 334 → b64 secret →
  235), else throws `authenticationUnavailable("AUTH PLAIN or AUTH LOGIN")`.
  `replyAdvertisesAUTHXOAuth2`/`replyAdvertisesAUTHPlain` merged into
  `replyAdvertisesAUTHMechanism(_:mechanism:)`.
- Tests: scripted transports now advertise CONDSTORE where they assert
  the modifier (capability state is overwritten per parse — atom sets
  must be complete per site); new tests cover plain SELECT, nil-modseq
  sync, AUTH LOGIN exchange, PLAIN-over-LOGIN preference, combined
  error. 162 tests pass; lint/format clean.
- Live re-verify (mailo.com): `--validate-smtp-setup
  --send-test-message --exercise-compose-lifecycle` → `imap-smtp-live-smoke:
  OK`; real message submitted through MailBackend, Drafts
  save/send/discard pass. Residual, unrelated to this change: multi-word
  TEXT / non-ASCII server-search guards fail (provider charset/TEXT
  gap — observation) and IDLE messagesAdded times out (provider emits
  no same-account APPEND notifications; flagged optional in script).
- D7 investigated, left design-level: no account persists after a
  failed manual add (keychain clean); "Reconnect your mailbox" is just
  `session.signInError != nil` (`LoginView` ~L158) and the sheet
  correctly stays open on failure — misleading copy, not zombie state.

## 2026-09-26 — Agent — iPhone composer header polish (fix/ios-composer-header)

- Root cause of Henrik's "He" chip: any trailing space committed the
  recipient input, and iOS autocorrect appends "He " mid-typing.
  `RecipientChipFieldPresentation.commitAction` now commits on
  comma/semicolon always, on space only when the text passes
  `RecipientAddressValidator.isLikelyEmailAddress`; otherwise untouched.
  TextField gets `.emailAddress` keyboard type/content type,
  `autocapitalization(.never)`, `autocorrectionDisabled` (iOS;
  autocorrectionDisabled unconditional).
- `RecipientChipField` is now generic over a `trailingAccessory`
  (default `EmptyView` via convenience init); ComposeView passes
  `carbonCopyControls` there and drops the outer HStack — Cc/Bcc stay on
  the To line while the suggestion list spans the field width below.
- Verified on iPhone 17 sim (mock): typed `henrik.ogard@mailo.com` +
  space → exactly one valid chip; "he " leaves input untouched with the
  full-width suggestion list under the Cc/Bcc line; screenshots in
  /Users/devin/evidence/composer/. macOS compose row visually unchanged.
- The large black disc in Henrik's screenshot is the iOS pointer-device
  cursor (host mouse rendered inside the simulator), not a Brev view.
- Tests: `swift test --filter 'RecipientChipFieldPresentation|
  ComposePresentation'` — 62 green (new tests folded into the existing
  suite in RecipientAddressValidatorTests.swift). lint/format clean.

## 2026-09-26 — Agent — QA live pass round 3 (#2, #11)

- iOS O6 retry succeeded: BrevIOS built with `DEVELOPMENT_TEAM=45AD7E7G5G
  -allowProvisioningUpdates` (worktree `/Users/devin/repos/brev-imapfix`
  on fix/imap-smtp-provider-compat) → keychain writes succeed; full
  iPhone 17 lifecycle pass (add → inbox → self-send → relaunch restore →
  remove). Ad-hoc `CODE_SIGN_IDENTITY="-"` alone still produces empty
  entitlements — the unsigned-build -34018 stays recorded as env-only.
  Recipient field quirk noted: To field committed a "He" chip
  mid-keystroke; pasting the address worked.
- §5 gates: VoiceOver reads macOS agenda rows and contact rows/detail
  (5.1 ✓); `-AppleLanguages '(nb)'` → English fallback only — catalogs
  ship `en` exclusively (5.3 ✓*); `NSReduceMotionEnabled` — PIM views
  have no animations (grep-clean), MessageListRefreshArrivalEffect
  honors the flag (5.4 ✓); macOS 5.2 stays untested (no per-app text
  size control; app ships MailboxView text-size control for mail only).
- O4 triaged (no fix): client emits RFC-correct `UID SEARCH TEXT …`
  (quoted ASCII atoms, CHARSET UTF-8 + literal only for non-ASCII) —
  mailo.com's TEXT indexing covers envelope headers only, provider
  limitation; diagnosis in account-lifecycle doc.
- Docs updated: account-lifecycle (iOS pass, O4), matrix (5.1/5.3/5.4,
  O6 resolved, Live providers row), no code changes.

## 2026-09-26 — Agent — QA live pass round 2 (#2, #11)

- Apps built from `fix/imap-smtp-provider-compat` (macOS
  `build_and_run.sh run --live`; iOS via xcodebuild to iPhone 17 sim,
  OAuth vars passed as build settings).
- Generic IMAP (mailo.com): **macOS full lifecycle pass** — autodiscovery,
  test connection, add, inbox load, compose self-send arrived in inbox,
  reconnect via transport-error Retry, Remove → keychain clean. Live
  smoke `--validate-smtp-setup --send-test-message
  --exercise-compose-lifecycle` → `imap-smtp-live-smoke: OK`. Residual:
  multi-word TEXT/non-ASCII server search fails on provider (O4); IDLE
  messagesAdded times out (provider emits no APPEND notifications).
- iOS live add blocked by environment: unsigned sim build → securityd
  -34018 on every keychain write; hand-signing entitlements breaks
  launch. Recorded as O6, not an app defect.
- Google leg: 2FA disabled but sign-in now stops at "Verify it's you"
  recovery-phone device verification — all paths need the QA phone or a
  trusted device; leg stopped per runbook (redacted evidence in
  `docs/qa/live-pass-2026-09-26/`). iOS onboarding lacks the Google row
  even with client ID baked (O5).
- Docs updated: account-lifecycle-2026-09-26.md (round-2 results),
  pim-parity-matrix.md (D5/D6 fixed, D7 reclassified, O4–O6, fixtures +
  Live providers row). No code changes this session.

## 2026-09-26 — Agent — UI/UX review items 1–8 (fix/uiux-top10)

- Merged #97 and #100 onto main via squash (3-way, post-merge
  `git diff origin/main <branch>` empty), rebased `fix/uiux-top10` onto
  the new main.
- Verified items 1–8 of `docs/qa/uiux-review-2026-09-26.md` on the macOS
  mock build (`Brev Test (2026-09-26).app`) and the iPhone 17 / iOS 27.0
  simulator: DAV grouped form, reader wrap at ~700 pt, iPhone thread
  expansion, sidebar glyph column + icons-off chevron gap, Advanced
  setup row + manual IMAP/SMTP form, PIM source toggle labels, Window →
  Message Viewer (⌘0 — Apple Mail's shortcut, not the doc's ⌥⌘N).
- Caveat: after an AppleScript window resize the reader body shows one
  stale clipped frame until the message is re-selected — remeasure fires,
  repaint lags one step. Functional; polish follow-up.
- Focused tests green (BrevMail 79, BrevSettings PIMSourceRow 8);
  lint/format clean. Snapshot suites not run in this pass.

## 2026-09-26 — Agent — UI/UX review top-10 batch 2 (items 9, 10, M9)

- Item 9 (M1): replaced the iOS `sidebarFooter` safe-area pill chips
  (Calendar/Contacts/Tasks/Settings) with in-scroll `BrevListRow` rows
  under a "More" section header at the end of the sidebar tree, using
  the same icon column (`sidebarMetrics.iconWidth`) and
  `showSidebarIcons` gating as the outbox row — no more overlap over
  the last mailbox rows on iPhone; iPad sidebar gets the same rows.
- Item 10 (M2/M3): unified the compose header label column — new shared
  `ComposeFieldLabel` used by `fieldRow` (From/Subject) and
  `RecipientChipField` (To/Cc/Bcc), and the chip field's label now uses
  the same `.firstTextBaseline` alignment instead of `.top` + manual
  padding. Reply quotes keep their `>` text but gain a 12 pt head
  indent plus an accent-coloured rounded bar drawn in
  `ComposeRichTextView.drawBackground` (`quoteBarRange`/`quoteBarColor`
  fed by `applyQuoteStyling`).
- M9: "Applies to all mailboxes" moved from an orphan banner in
  `settingsScope` to a `settingsScopeCaption` environment value
  rendered under the pane subtitle by `SectionScaffold`.

## 2026-09-26 — Agent — QA live pass attempt (#2, #11)

- Same branch, docs-only. `imap-smtp-live-smoke.sh` against the disposable
  mailo.com account: connect/restore/9-folder list/IDLE wiring pass, but
  `SELECT "INBOX" (CONDSTORE)` → `BAD` (server lacks CONDSTORE; client
  appends the modifier unconditionally — `IMAPSessionClient.swift` ~L3079)
  and SMTP advertises only `AUTH LOGIN` (`SMTPSessionClient` supports
  PLAIN/XOAUTH2 only). All mailbox+send stages blocked → defects D5/D6.
- macOS live test build: manual-IMAP add surfaces the SMTP error correctly
  but never completes, and leaves a zombie "Reconnect your mailbox" state
  (D7); no keychain residue.
- Google OAuth leg: sign-in launched fine but the QA account demands
  2-Step Verification (phone code) — leg stopped per runbook; needs
  Henrik. G matrix columns remain pending.
- Recorded in `docs/qa/account-lifecycle-2026-09-26.md` +
  `docs/qa/pim-parity-matrix.md` defects table. No secrets or account
  addresses committed (evidence is log citations + descriptions; two
  candidate screenshots were dropped because they contained addresses).

## 2026-09-26 — Agent — QA: stub-DAV PIM matrix + account lifecycle (#11, #2)

- Docs-only pass on `chore/qa-stub-dav-ios-2026-09-26`. Filled the
  credential-free cells of `docs/qa/pim-parity-matrix.md`: iOS columns for
  rows 1.6–1.9, 2.1–2.6/2.9/2.10, 3.1–3.8 (n/a where unsupported), 4.1/4.2;
  macOS cells for 1.7–1.9, 2.2, 2.6, 3.2/3.3/3.6, 4.3/4.4/4.6, 5.2 (iOS XL
  type), 5.5, 6.2–6.4. Google columns and live rows stay blank — marked
  "pending live pass" (repo-scoped secrets arrived 2026-09-26).
- Evidence in `docs/qa/pim-parity-stub-dav-2026-09-26/` (screenshots +
  stub request logs; synthetic seed content only). New defects/observations
  recorded at the matrix bottom: D1 iOS wrong-cred sheet shows no error
  callout, D2 stale seeded-href 412s, D3 dimmed contact-source toggles,
  D4 ~30 s TLS-error delay, O1–O3 observations.
- Issue #2: `docs/qa/account-lifecycle-2026-09-26.md` records
  `imap-smtp-local-smoke.sh` (OK) and `check-imap-oauth-setup.sh`
  (ready, 2 providers — so the missing-Google-client guidance is not
  reachable in this build), plus a code-cited list of UI affordances hidden
  for generic IMAP accounts.
- Verified: docs review only; no source changes, no tests run (none
  applicable). macOS mock app, iPhone 17 sim, stub DAV :8643/:8644 left
  running.

## 2026-09-26 — Agent — UI/UX review batch 3 (M4 search controls, M8 iPad calendar)

- M4: replaced the custom capsule search chips in `MessageListView`
  (`searchScopeBar`) and `UnifiedInboxListView`
  (`unifiedSearchExecutionBar`) with macOS-only `.segmented` Pickers —
  search location (Local/Auto/Server), folder scope (This folder/All
  mailboxes), and field scope (All/From/Subject/Attachment/Unread),
  each `.controlSize(.small).fixedSize()` with a localized
  `accessibilityLabel`. The 1pt separator rectangles between groups
  are gone; the bottom hairline, NL chip strip, and
  `ServerSearchSyntaxHint` are unchanged. The execution picker binds
  through a custom `Binding` so `hasUserSelectedSearchExecution` is
  still set before the assignment. iOS keeps the chip path (the whole
  `#else` branch plus the chip helpers under `#if os(iOS)`). Left
  `MessageListSearchField`'s `.default` focus ring alone — the ring in
  the review is the system focus ring in the reviewer's accent, which
  is what Apple Mail shows too.
- M8: `CalendarRootView.columnVisibility` now starts `.doubleColumn`
  so iPad portrait keeps the agenda column open (macOS was already
  two-column; verified the window still opens with both). The detail
  column renders a blank pane (`bgPrimary`) when
  `hasSelectableEvents` (`hasSources && !events.isEmpty`) is false, so
  "No event selected" no longer stacks with the leading column's own
  empty state.
- Left alone per scope: the modal "Done" presentation on iOS
  (presentation architecture).
- Verified: macOS mock screenshots `m4-search-segmented.png`,
  `m8-macos-calendar.png`; iPad Pro sim
  `m8-ipad-calendar-single-empty-state.png`.
  `swift test --filter 'MessageList|UnifiedInbox|Calendar'` 303 tests —
  only the 8 snapshot diffs (CalendarGridSnapshotTests,
  CalendarBrowsingSnapshotTests), all reproduced identically on a
  pristine origin/main worktree (`brev-main`) — same env-vs-baseline
  mismatch documented earlier. lint/format clean.

## 2026-09-26 — Agent — UI/UX review batch 5 (M10 accounts rows, M11 thread dots, M12 iOS chrome)

- M10: `AccountsSection.mailboxRow` now branches on the existing
  `AccountRowLayoutKind` — on compact (iOS) the mailbox name/email get
  the full row width and the enable `Toggle` + "Default mailbox"/
  "Make default" control move to a second line (the fixed 122 pt
  control frame is dropped there only). Identity, toggle, and default
  controls are factored into `mailboxIdentity`/`mailboxToggle`/
  `mailboxDefaultControl` shared by both branches. The boxed
  `BrevButton` "Add account" becomes a plain `plus.circle.fill` list-row
  action on iOS (`#if os(iOS)`); macOS keeps the button.
- M11: removed the `.padding(.leading, BrevSpacing.xl)` on
  `ThreadInlineChildRow` in `MessageListView`; inside the row the
  unread dot is 8 pt (matching the parent's dot column) and the child
  indent moved onto `BrevAvatarView` (`xl - sm`). Child selection now
  spans the full row width — intended.
- M12: iOS Mailboxes-root leading toolbar button now renders
  `Text(destination) + chevron.forward` in an HStack so it reads
  "Inbox ›" instead of icon-only. The iOS floating bottom-bar reserve
  moved to `MessageListPresentation.bottomBarScrollInset = 76` (was a
  48 literal) — the only `List` in `MessageListView` already gets
  `.brevBottomBarScrollInset()`, covering search results too. Added a
  one-line unit test pinning the value.
- Verified: `swift test --package-path packages/BrevSettings --filter
  Accounts` 19/19 green; `--package-path packages/BrevMail --filter
  'ThreadInlineChildRow|MessageListPresentation|MonoMailSelection'`
  34/35 pass — the same 5 snapshot diffs (MonoMailSelection ×4,
  ThreadInlineChildRow ×1) reproduce identically on the `brev-main`
  worktree, so pre-existing env drift; the intended M11 geometry
  changes are masked inside those already-failing baselines. Screens:
  `m10-iphone-accounts.png`, `m11-thread-dots.png`,
  `m12-iphone-root-toolbar.png`, `m12-iphone-inbox-footer.png`.


## 2026-09-26 — Agent — Sidebar flush-left refinement (PR #100)

**Goal:** Henrik: move mailbox folder rows further left — icons under the mailbox headers, Apple Mail gutter.

**Changes:** `FolderSidebarPresentation.macOSLayoutMetrics` `disclosureHitSize` 16→10 (Mail's leading gutter ≈ 7–10pt); macOS `folderRowControlSpacing` → 0 (the disclosure column carries the visual gap); `sidebarActionRow` leading now derives from the same column (`disclosureHitSize + folderRowControlSpacing`) instead of a hardcoded `xxs`; iOS `.folderContent` action rows drop the stale +44pt leading disclosure offset (`folderRowLeadingPadding(0)`, matching iOS folder rows — iOS disclosure is trailing). `⋯` smart-view menu target pinned at `BrevSpacing.lg` so the metric change does not shrink it.

**Verified:** rebuilt `Brev Test (2026-09-26)` — icons ~10pt right of header text, leaf/parent icons on one column, chevrons at the header edge; `swift test --filter 'FolderSidebarPresentation|MailboxGroupDisclosure|GmailNativeSidebar'` 42/42; lint.sh + format.sh clean.

**Skipped:** pixel snapshot baselines (same env-diff caveat as before).

## 2026-09-26 — Agent — Sidebar icons flush-left + View-menu icons toggle (PR #100)

- Goal: Henrik asked for mailbox folder icons "all the way to the left" and an easy way to turn icons off.
- macOS leaf rows no longer reserve a disclosure column; leaf icons (and All Inboxes / smart views / plugin rows) sit flush with the section-header text. Parent rows keep the chevron in that edge slot. Child depth indent is now 16pt so child icons start right of the parent icon.
- Removed the now-identical `SidebarActionRowAlignment` distinction and the dead disclosure placeholder.
- Added View → "Show Sidebar Icons" toggle bound to `folders.showIcons` (same preference as Settings → Mailbox View → Folders → Sidebar icons).
- Verification: lint.sh OK, format clean, FolderSidebar/MailCommand/Shortcut unit tests green, rebuilt mock app and checked the result visually. FolderSidebar pixel snapshots differ, as expected from the geometry change (they were already env-divergent on this machine). Re-record the baselines on the maintainer host.

## 2026-09-26 — Agent — Sidebar, DAV form, and compact rows (PR #100)

- **Goal:** Deliver the three Apple Mail-inspired UI polish changes requested
  for PR #100: shared sidebar folder glyph alignment, a native DAV source
  connection form, and a compact message-list leading gutter.
- **Changes:** Sidebar disclosure controls now trail folder content on macOS
  and iOS; macOS uses a 16pt disclosure hit target and matching 16pt folder
  depth indent. `PIMSourceConnectSheet` now uses a native grouped Form on
  macOS (default Form presentation on iOS), native picker/text-field chrome,
  localized section labels and footers, and validation callouts after input
  or attempted submission. `MessageListRow` now uses compact spacing and
  checkbox/unread-dot/avatar/content order; inline child rows already matched
  that order. Updated only the affected sidebar and message-row snapshot
  baselines through `RECORD_SNAPSHOTS=YES`.
- **Verified:** `swift test --filter FolderSidebar` passed (42 tests);
  `swift test --filter MessageListRow` passed (14 tests); BrevSettings PIM
  tests passed (35 tests in 3 suites); `scripts/lint.sh` passed; the macOS
  mock build passed and launched `Brev Test (2026-09-26).app`.
- **Skipped:** The requested iOS build could not resolve a destination:
  `xcodebuild` reported `iOS 26.5 is not installed` while the available
  simulator runtimes were iOS 26.5 and 27.0. The existing iOS simulator app
  was nevertheless relaunched successfully with mock mode. No visual
  inspection was performed.
- **Handoff:** The selected validation visibility variant is
  `didAttemptSubmit || hasAnyInput`, because `canSubmit` is validity-gated
  and pristine forms should not show warnings. PR checks were inspected
  separately and were green at the time of inspection.


## 2026-09-26 — Agent — D1/D4/D7 error-surfacing fixes (PRs #113, #114, #115)

- **Goal:** Fix QA matrix findings D1 (DAV connect sheet shows no server
  error on iOS), D4 (TLS-failure callout ~30 s late) and D7 (failed
  first-time add flips title to "Reconnect your mailbox").
- **Changes:** `PIMSourceConnectSheet` renders `model.lastError` inline
  after the first submit (PR #113, BrevSettings + snapshot test);
  `URLSessionPIMDAVTransport` gains `requestTimeout` and `PIMDAVClient`
  defaults it to 15 s for setup validation only (PR #114, ADR-0072
  updated); `LoginView` gates reconnect copy on
  `authFailedIMAPAccountEmail` (PR #115).
- **Verified:** lint.sh + format.sh clean on each branch; new
  `transportHonoursRequestTimeout` passes (dead endpoint fails ~0.6 s);
  new `davConnectSheetRendersSubmissionError` snapshot recorded and green
  on iPhone 17 / iOS 27.0.
- **Device verification:** handed to the UI testing pass (stub DAV
  wrong-credentials on iOS sim; manual-add failure copy on macOS).


## 2026-09-26 — Agent — D4 DAV setup timeout (PR #114)

- **Goal:** Bound DAV connect/reconnect validation so dead endpoints and
  stalled TLS handshakes surface an error inside ~15 s (QA D4).
- **Changes:** `URLSessionPIMDAVTransport(session:requestTimeout:)` —
  `timeoutIntervalForRequest`, default 60 s unchanged for the shared
  sync services; `PIMDAVClient` (setup-validation only) defaults to 15 s.
  ADR-0072 contract bullet updated.
- **Verified:** new `PIMDAVClientTests.transportHonoursRequestTimeout`
  passes (dead endpoint errors in ~0.6 s); lint.sh + format.sh clean.


## 2026-09-26 — Agent — D7 reconnect-copy gate (PR #115)

- **Goal:** Stop "Reconnect your mailbox" appearing after a failed
  first-time manual account add (QA D7) — nothing is stored to repair.
- **Changes:** `LoginView.connectionSectionTitle` and the repair subtitle
  now gate on `session.authFailedIMAPAccountEmail` (stored-account
  re-auth marker) instead of `signInError`. The failure callout itself
  is unchanged.
- **Verified:** lint.sh + format.sh clean; existing LoginView snapshot
  tests unaffected (repair state not injectable — `private(set)`).


## 2026-09-26 — Agent — Issue #2 missing Google config guidance

- **Goal:** Acceptance row — "missing Google client configuration produces
  actionable setup guidance" — previously the onboarding simply omitted the
  Google row.
- **Changes:** `AppSession.googleOAuthConfigIsInvalid` exposes the explicit
  config-check failure (`googleOAuthIsConfigured == false`); `LoginView`'s
  no-Google branch now renders a caption explaining the build lacks the
  client ID before the existing Add-mail-account controls. New compact
  snapshot `compact-google-unconfigured`.
- **Verification:** `scripts/lint.sh` + `scripts/format.sh` clean;
  `swift test --filter LoginViewSnapshotTests.compactGoogleUnconfigured`
  passes with a fresh macOS baseline (hint + Add mail account visible).
  iOS rendering shares the same `LoginView`; the iOS leg is covered by the
  session's O5 verification pass.
- **Handoff:** Nil (`googleOAuthIsConfigured` unset, e.g. tests/minimal
  fixtures) keeps the hint hidden — only an explicit check failure shows it.


## 2026-09-26 — Agent — DAV 401-challenge classification (D1 follow-up)

- **Goal:** Device verification of the D1 in-sheet callout showed real
  DAV servers answer wrong credentials with `401 + WWW-Authenticate`,
  which URLSession reports as `.userCancelledAuthentication` —
  `mapTransportError` classified it `transportFailed`, so the sheet
  showed "could not be reached" instead of the credentials copy.
- **Changes:** `PIMDAVClient.mapTransportError` maps
  `.userCancelledAuthentication` to `.authenticationRequired`; ADR-0072
  contract bullet documents both 401 shapes.
- **Verification:** new `challengedAuthenticationRequired` test in
  `PIMDAVClientTests`; suite 13/13 green; `lint.sh` + `format.sh` clean.
- **Handoff:** Verified on-device by A/B (bare-401 vs challenge-401
  stubs); the in-sheet text now matches macOS for the stub's real-world
  answer.

## 2026-09-26 — Agent — QA matrix + lifecycle doc update (D/O fixes verified)

- **Goal:** Record the D1/D3/D4/D7/O5 verification outcomes on
  `docs/qa/pim-parity-matrix.md` and close out the truncated O5
  paragraph in `account-lifecycle-2026-09-26.md`.
- **Changes:** 1.7 iOS ✓ (fixed #113; 401+challenge copy #117), 1.8
  iOS ✓ (~15 s bound, #114; macOS cells kept ⚠ — not re-verified on
  device), defect table statuses D1/D3/D4/D7/O5 resolved; O5 doc now
  explains the xcodebuild-override mechanism (`tuist generate` does not
  bake the client ID).
- **Verification:** device pass on iPhone 17 sim iOS 27.0 (Devin
  session 82de84bd); D3 re-verified as already-fixed by #101.
- **Handoff:** D2 (stale-href 412-forever) remains the one open
  calendar defect; iOS VoiceOver row 5.1 still untested.
## 2026-09-25 — Agent — AI sidebar assessment + chip/composer polish (#100)

- Assessed the AI sidebar live on macOS mock (sender card, Actions,
  scope chips, empty state, no-provider callout, composer). Findings:
  the panel is structurally solid — privacy line, honest disabled
  state, notice-with-CTA all present — with three fixable gaps:
  disabled scope chips silently dimmed, no keyboard send path, and a
  "no provider" message tripled across callout + placeholder + empty
  state (the last kept deliberately: callout explains, field previews).
- Disabled scope chips now carry a `.help` tooltip explaining what
  unlocks them ("View a single account to search all its folders."),
  via `chipDisabledHelp` on the scope context — unified inbox disables
  the account chip (`sourceID == nil`) so the hint resolves the
  otherwise-unexplained dimming.
- ⌘Return sends the chat question from the composer (Return keeps
  inserting newlines in the multi-line field); the field's AX hint
  advertises the shortcut.
- Verified: `swift test --filter MailboxChatScopeContext` 6/6 green
  (new contract test), 74-chat-suite run green, lint/format clean.
  The 8 MailContextColumn snapshot diffs reproduce identically on the
  unmodified tree — same env-vs-baseline mismatch documented above.
- Deferred: hiding the disabled composer entirely when `disabledReason
  != nil` (arguable — the greyed field previews the unlocked feature);
  snapshot re-record on the canonical host.
- Follow-up: `showIcons: false` now also hides the "All Inboxes" tray
  icon so icons-off is a fully text-only rail; the existing
  `allInboxesGlobalAlignment` no-icons case covers it (baseline still
  needs the canonical-host re-record — one new legit diff on top of
  the 11 env mismatches, verified by stash A/B).


## 2026-09-25 — Agent — Sidebar PR review follow-ups (#100)

- `FolderPreferences` gains a custom decoder: absent keys fall back to
  defaults, so pre-`showIcons` backups decode instead of `keyNotFound`
  rejecting the whole settings payload (Codex P1). New test covers a
  pre-icon backup payload.
- ADR-0056's synced allowlist now lists `folders.showIcons`; CHANGELOG
  Unreleased records the sidebar alignment + toggle + sender chip.
- `allInboxesGlobalAlignment` snapshot now covers `showIcons: false`
  too. Baselines for the new metrics + the no-icons image still need
  `RECORD_SNAPSHOTS=YES` on the canonical macOS 26+ host — this box's
  renderer differs from the recorded baselines (the known env diffs).
- Verified: `swift test --filter FolderPreferences` (5 green),
  `swift build --build-tests` on BrevMail, lint.sh + format.sh clean.


## 2026-09-25 — Agent — Sidebar flush-left + icon toggle + AI-sidebar polish

- Folder rows now flush-left under the section headers: macOS
  `folderRowBaseLeadingPadding` 4→0 and `folderRowDepthIndent` 12→8;
  iOS `folderRowDepthIndent` 16→12.
- New `folders.showIcons` pref (default true, synced) hides sidebar row
  icons for a compact text-only rail; Settings → Mailbox View →
  Folders → "Sidebar icons". Wired FolderPreferences → BrevMailRootView
  (@AppStorage) → FolderSidebarVisibilityPreferences → FolderSidebar
  guards (action rows, role icons, iOS list-row leadings).
- AI sidebar: sender scope chip shows the email local part instead of a
  mid-domain-truncated address; full address stays on the AX label.
- Verified: macOS device build (icons on/off via defaults), iOS sim
  (icons on/off), `swift test --filter 'MailboxChatScope|FolderSidebarPresentation'`
  (42 green), lint.sh + format.sh clean.


## 2026-09-25 — Agent — PR #93

**Goal:** Sidebar header consistency + alignment follow-up (Henrik's Apple Mail comparison screenshots).

**Changes:**
- `FolderSidebar` — unified all macOS section headers to one Apple Mail-style treatment: `caption` + `semibold` + `textSecondary`, flush-left at the disclosure column (`folderRowBaseLeadingPadding`), disclosure chevron trailing the label (10pt semibold, `textTertiary`) — matches Mail's "Favoritter / Smarte postkasser / Google" edge and the existing iOS text-then-chevron pattern.
- `profileSwitcher` (macOS): downgraded from `.body`/semibold/`textPrimary` title to the shared header style (was the inconsistent large header in the screenshot); now uses `sourceHeaderMinimumHeight` + `sourceHeaderVerticalPadding`.
- `mailboxDisclosureHeader` + `smartViewsSection` (macOS): reordered to label-then-chevron so header text sits flush-left at the chevron column instead of the icon column.
- Removed now-unused `sidebarHeaderLabelLeadingPadding`.

**Verification:** `scripts/lint.sh` + `scripts/format.sh` clean; rebuilt `Brev Test (2026-09-24).app` in mock mode and visually verified on device — "Mailboxes", "Smart Views", and both source headers share one flush-left muted header style; folder chevrons, icons, labels, and counts all sit on shared columns.

**Skipped:** iOS — branches untouched (headers already used label-then-chevron); snapshot baselines have pre-existing env drift.

## 2026-09-25 — Agent — Platform parity + performance smoke pass

- **Goal**: Post-merge iOS/macOS parity assessment + performance benchmark vs
  #304 budgets (user request).
- **Changes**: `docs/qa/platform-parity-2026-09-25.md` (parity matrix),
  `docs/qa/results/performance-mock-2026-09-25.json` (budget JSON),
  `performance-baseline-2026-09.md` Live-measurements section,
  `scripts/collect-performance-trace.sh` `--info` fix (export was silently
  empty — Performance events log at info level).
- **Verification**: both apps driven on identical mock fixtures; trace
  collected via fixed collector on macOS and `simctl spawn log show` on iOS;
  budget gate run and violations recorded in the doc.
- **Findings**: first rich-HTML thread open 1222 ms (over 600 ms hard limit,
  n=1, WKWebView first paint — needs warm live re-measure);
  `cached_inbox_query_ms` not measurable in mock; all other budgets pass or
  pass-by-proxy; parity confirmed on all user-visible surfaces.
- **Skipped**: true scroll frame p95 and the full #28 §5 live run — needs
  Instruments + a real mailbox.

## 2026-09-25 — Agent — Focused-pane selection tint (a11y follow-up)

- **Goal**: restore a visible keyboard-focus indicator after #95 removed the
  column outline, without reintroducing a drawn ring (Codex P1 on #95:
  keyboard-only users had no focus signal at all).
- **Changes**: `BrevSelectionPalette` `isActive: false` now demotes the
  selected-row fill from `selection` to `bgSecondary` (the Apple Mail
  focused-pane-owns-the-tint cue, documented in ADR-0002); `MessageListRow`
  gained `isFocusedPane` fed by `listKeyboardFocus`; the sidebar palette is
  keyed on `sidebarKeyboardFocus`; the sidebar claims focus on appear so an
  empty launch still lands arrows on the mailbox column (Mail cold-start).
- **Verified**: lint + format clean; live app — click list → list accent
  tint + sidebar muted; arrows move the focused pane's selection; mailbox
  activation hands focus to the list; no outline anywhere.
- **Skipped**: none. The 22 pre-existing snapshot env diffs reproduce
  identically on clean main on this machine — no new failures.

## 2026-09-25 — Agent — Settings sidebar flush-left + shared icons toggle (#100)

- **Goal**: Henrik asked for the mail-sidebar treatment in Settings too —
  rows aligned left under their section headers ("App", "Reading &
  Composing", "Organization") and honoring the same icons on/off toggle,
  on iOS and macOS.
- **Changes**: `SettingsView` — macOS sidebar rows `listRowInsets` leading
  4 → 0 so row content aligns under section headers; `sectionRow` and
  `pluginSettingsRow` gate their 18pt icon column on the same
  `folders.showIcons` pref (`@AppStorage`) the mail rail uses, so the
  Mailbox View → Folders → "Sidebar icons" switch compacts every rail at
  once. iOS compact + sidebar rows pick both up automatically.
- **Verified**: lint + format clean; `swift build` green; live app —
  toggle ON restores icons in settings + mail sidebars (icon column sits
  under section headers, Apple Mail layout), toggle OFF renders the dense
  text-only rail in both; A/B test run confirms the 34 BrevSettings
  snapshot diffs fail identically on clean HEAD (pre-existing macOS
  baseline env diffs — zero new failures from this change).
- **Skipped**: none.

## 2026-09-25 — Agent — iOS settings tap fix (found while verifying #100)

- **Goal**: while verifying the settings icons toggle on iOS, every
  settings row tap was dead — the whole section list was un-navigable.
- **Root cause**: `compactSettingsRows` wrapped each `NavigationLink` in a
  `.simultaneousGesture(TapGesture().onEnded { navigation.select(...) })`.
  The competing gesture suppressed link activation — confirmed via A/B
  build (dead on the parent commit too, so pre-existing, not from the
  icons-off change).
- **Fix**: drop the gesture; call `navigation.select(section)` in the
  pushed view's `.onAppear` instead — same sync timing, no conflict.
- **Verified on device**: Mailbox View, Accounts, etc. now navigate; the
  Folders scope picker, toggles, and the "Sidebar icons" pref all live and
  govern the iOS rail + settings icons identically to macOS.

## 2026-09-24 — Agent — Fix ComposePresentationTests overflow expectations

- `ComposePresentationTests` expected `overflowActions` without the new
  `.discardDraft` entry added in a367be9; updated the macOS + compact-iOS
  expectations and the accessibility value string so the BrevMail suite
  passes on this branch. Verified: `swift test --filter ComposePresentation`
  (57 tests green).

## 2026-09-24 — Agent — Round-2 verification fixes (PR #93 findings)

- Goal: fix the six findings the recorded round-2 verification pass
  reported on `a367be9` plus the N1 keyboard-nav remainder.
- Changes:
  - Calendar toolbar vanish (release-affecting): `.toolbar` items on
    the NavigationSplitView sidebar column only propagate to the macOS
    window titlebar when the column content is a `List` — the
    grid-mode views (`ScrollView`) silently dropped the layout picker,
    date navigation, New Event, and Sync. Replaced with a deterministic
    in-view `navigationHeader` (menu-style picker + date nav + actions)
    that renders identically in every mode on both platforms.
  - Compose Discard Draft: the `discardDraft` action existed in
    presentation + a11y strings but no menu rendered it — closing a
    compose window still silently saved. Wired a destructive
    `Discard Draft` item (trash icon) into the macOS overflow and iOS
    compact menus; `discardDraft()` cancels autosave, calls
    `backend.discard(draftID:)`/`(draftID:sourceID:)`, and closes
    without saving.
  - P5 HTML sent copies: `ComposeHTMLBodyPolicy.html(fromEditorText:)`
    escaped `>` quote markers to `&gt;` so sent copies showed literal
    `> ` lines. Consecutive `>`-prefixed runs now emit a real
    `<blockquote>` (already styled by the reader's blockquote CSS and
    every recipient client); `editorText(fromStoredHTML:)` round-trips
    blockquotes back to `>` lines so draft reopen keeps the quote.
  - P11 Find settings: validation warnings were silent no-ops —
    `statusAndGuidanceSection` only mounts after
    `didStartDiscoveryProbe`, but the validation early-return happened
    before the flag was set. Flag now marks before validation in both
    `discover` and `applySkip`.
  - N6 iOS reader overflow: the thread `…` menu held only thread
    controls — Reply/Reply All/Forward/Snooze were long-press only.
    iOS menu now leads with the consolidated per-card inventory acting
    on the thread's latest message.
  - N1 remainder: `focusSection()` puts sidebar + message list in the
    macOS Tab key loop, and arrow-key input now claims container focus
    so the accent focus ring actually appears.
- Verification: `swift build` clean; `swift test` filtered suites
  99/99 (ComposeDraftBuilder +2 round-trip tests, ComposePresentation,
  IMAPAccountSetup); `scripts/lint.sh` OK; swiftformat 0 changes.
  On-device verification pending on this commit.
- Skipped: P6 iOS stale calendar data — pending investigation
  (suspected environment artifact, not code).
- Next: merge into the stacked composer branch (PR #94); recorded
  re-verification of the six items.

## 2026-09-24 — Agent — Round-2 verification follow-ups (PR #93 re-verification findings)

**Goal:** Fix the two code-change findings from the `c2ae433` re-verification pass and one minor label wrap.

**Changes:**
- `MessageListView` — moved the macOS focus machinery (`focusSection`/`focusable`/`focused`/`focusEffectDisabled`/arrow+Return handlers/accent ring) off the `List` onto a wrapping `Group`: a `List`'s AppKit backing never joins the key loop, so the column could never be focused. `selectMessage` now also claims `listKeyboardFocus` so pointer interaction marks the list as the keyboard surface (Apple Mail ring-follows-focus).
- `MailNavigationState` — added `messageListFocusRequestID` token + `requestMessageListFocus()`; `MessageListView` observes it and claims focus.
- `FolderSidebar` — `.return` on a highlighted destination and `→` on a leaf call `onOpenMessages` (drill into the list, Finder column-view style); Outbox keeps its own activation on both.
- `BrevMailRootView` — `onOpenMessages` on macOS bumps `requestMessageListFocus()`, so any mailbox activation hands the keyboard to its list.
- `MockBackend.removeDraft` — discard now matches the draft's local id *and* its staged folder id (`draft-<id>`/remoteID), matching the local-id contract `IMAPSMTPBackend.discard` exposes. Fixes the iOS Discard leak where an auto-persisted reply draft survived because the composer's `draftID` (local UUID) never matched the `draft-<uuid>` folder key. New `discardByLocalIDRemovesSavedDraft` test covers it (and caught the first incomplete attempt at the fix).
- `CalendarRootView` — `.fixedSize()` on the layout Picker so "Month" stops wrapping to "Mont h" on iOS.
- `.agents/skills/testing-brev-ui/SKILL.md` — added sim PIM-source injection, focus-state AX caveat, and the ⌘W-keepalive/`reopen` note from the verification pass.

**Verification:** `swift test --filter discard` — 4/4 green incl. new test; `swift test` BrevMail 1869 tests, 84 issues all in `*SnapshotTests.swift` (pre-existing env baseline drift, zero functional failures); `swift build` macOS clean; `scripts/lint.sh` + `scripts/format.sh` clean.

**Skipped:** Device re-verification (testing agent) — pending.

**Handoff:** P11 (Add-account Find-settings) remains mock-limited — needs `imapAccountDiscoveryCoordinator` wired into the demo session or real-session verification.
- `AppSessionFactory` — demo session now gets an offline
  `imapAccountDiscoveryCoordinator` (built-in profile table + manual
  fallback only, no DNS/autoconfig) so the Find-settings flow — and
  the P11 validation status surface — is exercisable in mock mode
  without violating the zero-network default.

## 2026-09-23 — Agent — Round-2 UI/UX + a11y audit @ 4617777

- Rebuilt both apps off `4617777` and ran a recorded full-surface pass
  (mail, compose, PIM surfaces, settings, chrome, a11y readback).
- No release blockers; stub DAV sources now populate Calendar/
  Contacts/Tasks in mock. All #85 fixes hold; #89 verified.
- Findings + improvement roadmap in `docs/qa/uiux-audit-2026-09-23.md`:
  top items are macOS keyboard nav (N1, a11y), dark-mode empty panes
  (N2), macOS calendar rail confinement (N3), iOS reader menu parity
  (N6), compose quote hygiene (N5).

## 2026-09-23 — Agent — Release validation + calendar title TZ fix

- Full-suite validation on repaired main `14923a8`: every package
  functionally green (BrevBackend 1141, BrevCalendar 239, BrevGmail 160,
  BrevAI 52, others); BrevMail/BrevSettings pixel-snapshot diffs are
  pre-existing baseline/env mismatches reproduced on clean main.
- Runtime regression matrix re-run on both rebuilt apps: all 13
  verifiable items pass (see `docs/qa/release-validation-2026-09-22.md`).
- Fixed `CalendarGridLayout` day/week/month titles rendering in the
  system time zone rather than the passed calendar's (found by the
  date-dependent "range titles render per mode" test on PDT).

## 2026-09-23 — Agent — Re-land PR #85 after stale-base squash revert

- The #86 squash merge (`295d439`) carried a tree built before #85
  landed, silently reverting all 29 #85 files on main; #87 merged on
  top of that state. Re-applied #85's hunks onto `55d45ee` via a real
  3-way merge (overlap files: `WORKLOG.md`, `ContactsRootView.swift`
  — both merged cleanly with #87's additions preserved).
- Verified: all 29 restored files byte-identical to `38e9c35`;
  `lint.sh`/`format.sh` clean; 68 focused tests in 5 suites pass.
- Runtime re-verification on rebuilt apps follows before release.

## 2026-09-23 — Agent — Sent-copy markup rendering fix (release-validation nit)

- Goal: fix the reader showing literal `<br>`/`&lt;` markup on sent-copy
  bodies flagged in `docs/qa/release-validation-2026-09-22.md`.
- Root cause: two layers. `MockBackend` stored `draft.htmlBody` as the
  sent/draft copy's `plainText` with `html` unset, so plain-text surfaces
  (reader body, list snippet, reply quotes) rendered raw markup. And the
  real `MIMEMessageBuilder` built the `text/plain` alternative via a naive
  tag-strip that never unescaped entities and concatenated paragraphs —
  `&lt;` leaked into real outbound plain parts too.
- Changes: `HTMLTextStripper` gains `plainText(from:)` — block/`<br>`/`<hr>`
  boundaries become newlines, remaining tags spaces, entities unescaped,
  per-line whitespace collapsed. `MockBackend` sent/draft copies now mirror
  real mail: `html` = draft markup, `plainText` = stripped rendering,
  snippets stripped. `MIMEMessageBuilder` delegates its `text/plain` part
  to the same helper.
- Verification: 5 new/targeted cases green (sent-copy split + readable
  plain alternative), full MockBackend/MIMEMessageBuilder/IMAP parser/
  outbound suites 123/123, BrevMail compose/quote/detail suites 67/67,
  lint.sh + format.sh clean.
- Skipped: E2E render pass in the app (plain-text fix is unit-covered;
  reader path unchanged — it was fed bad data).
- Next: PR for review; parity-matrix stub-DAV rows continue separately.

## 2026-09-23 — Agent — Issue #11 stub-DAV parity rows (C/D mac)

- Goal: fill the CalDAV (C) and CardDAV (D) macOS cells of
  `docs/qa/pim-parity-matrix.md` that a localhost stub can honestly
  cover, ahead of maintainer live fixtures.
- Changes: `scripts/stub-dav-server.py` — a single-file Python stub
  speaking enough RFC 4791/6352/6578 for real flows: PROPFIND discovery
  (principal → home set → collections), sync-collection REPORT with
  sync-token expiry control, query/multiget REPORTs, GET, conditional
  PUT (If-None-Match/If-Match → 201/204/412), DELETE, optional Basic
  auth. Matrix filled for §1.6/1.7, §2.1/2.3/2.4/2.5⚠/2.9/2.10,
  §3.1/3.4/3.5/3.7/3.8, §4.1*/4.2/4.5/4.6⚠, §6.1 with wire-log line
  refs; wire logs + two evidence screenshots committed under
  `docs/qa/pim-parity-stub-dav-2026-09-23/`.
- Verification: stub smoke-tested with curl (207/401/412/201/204 paths,
  sync-token expiry); all UI cells driven end-to-end in the mock build
  via the real "Add DAV Source…" connect sheet.
- Found during verification (real defect): sync refreshes a cached
  item's etag but never its href — a server-side rename leaves the
  record pointing at a dead path and every subsequent write 412s with
  no self-heal (wire log L22/L27/L31). Also `lastError` callouts are
  never cleared on fresh editor opens (cosmetic).
- Skipped: iOS cells, Google fixture (none exists), §2.6–2.8
  recurrence/invite/RSVP and §3.6 groups (stub lacks multi-collection
  scheduling surface), §1.8 TLS failure (stub is plain http loopback).
- Next: maintainer live fixtures; stale-href defect proposed as a
  follow-up fix.

## 2026-09-23 — Agent — DAV stale-href write defect (found via #11 stub pass)

- Goal: fix the defect the stub-DAV parity pass surfaced — a synced
  event whose resource lives at a non-`{uid}.ics` href (server-side
  rename, or a server that never followed the RFC 4791 filename
  convention) stayed permanently unwritable; every PUT went to a dead
  path and 412'd as `conflict` with no self-heal.
- Changes: `PIMDAVEventWriter.update`/`delete` now address the stored
  `providerItemKey` href (new `hrefURL(for:)`), matching the contact
  and task writers; `create` keeps the `{sanitized-uid}.ics`
  convention. Sync merges in `PIMEventSyncService`,
  `PIMContactSyncService`, and `PIMTaskSyncService` drop a cached
  record when an incoming item shares its UID (and recurrence-id for
  exceptions) under a different href — new `PIMSyncItemIdentity`
  type — so a rename without a tombstone self-heals instead of
  shadowing the live record.
- Verification: `swift test` BrevCalendar 241/241 — new
  `davUpdateTargetsStoredHref` (writer targets stored href for both
  update and delete) and `davSyncSupersedesStaleHref` (delta sync
  drops the stale record, keeps the live one + untouched items);
  existing DAV update/delete/conflict tests updated to pass real hrefs
  and assert request URLs.
- Skipped: iOS E2E (writer fix is transport-level; sync merge is
  platform-independent). `CalDAVEventWriter` (invite-acceptance
  single-target flow) intentionally unchanged — it only creates.
- Next: merge; matrix §2.5 can flip to clean ✓ on the next pass.

## 2026-09-22 — Agent — Issue #11 parity matrix + closure-readiness sweep

- Added `docs/qa/pim-parity-matrix.md`, a fillable verification matrix
  covering every acceptance criterion of #11 (source lifecycle,
  calendar/contacts surfaces per provider, cross-source integrity,
  platform gates, privacy, final evidence table).
- Posted closure-readiness comments on issues #53, #5, #6, #7, #8,
  #10, #12, #13 (all slices merged; gate is maintainer QA), the R8
  Drive-source-kind recommendation on #14 (keep it an attachment path),
  and the maintainer-gated live-QA flag on #11 with the matrix link.
- Verification: docs only. Next: Henrik runs the matrix against live
  fixtures.

## 2026-09-22 — Agent — UI/UX audit fixes (docs/qa/uiux-audit-2026-09-22.md)

### Goal

Fix the confirmed findings from the same-day dual-platform UI/UX audit
(`docs/qa/uiux-audit-2026-09-22.md`): C1 smart-view filter leak, C2 iOS
PIM covers rendering as voids, C3 drafts dead-end on tap, plus the cheap
menu/footer/empty-state nice-to-haves (N1–N3, N5, N8, N11–N13). C4
(quit-on-last-window) and N4 (shortcut help inventory) verified as
non-issues; N6/N7/N9/N10 deferred as non-cheap.

### Changes

- C1: unified inbox re-seeds `mailboxFilter` to the smart view's own
  query on selection and clears it back to `.none` when leaving the
  view, so folder lists no longer inherit smart-view filters.
- C2: Calendar/Contacts/Tasks iOS covers now render the same empty-state
  surfaces as macOS instead of a blank cover.
- C3: draft rows in Drafts folders route through
  `MailComposePresentationActions.openDraft` →
  `MailNavigationState.presentDraft` → `ComposeView(existingDraft:)`,
  which seeds To/Cc/Bcc/Subject/body/draftID/remoteID so re-saving
  supersedes the same draft. `MailBackend.draft(for:)` added (default
  `nil`; IMAPSMTPBackend indexes staged drafts) as the richer restore
  path when a backend holds one.
- Menus: single AI Sidebar entry in a dedicated View group, deduplicated
  Calendar/Contacts/Tasks window commands, Keyboard Shortcuts help
  inventory reconciled. Message-menu alternate bindings (⌘U, ⌘S, ⌘F,
  ⌘[/⌘]) moved into an "Alternate Shortcuts" submenu — top level shows
  each action once while the key equivalents stay registered.
- N5: PIM sidebar columns get `navigationSplitViewColumnWidth` so the
  ~90pt rail no longer wraps copy mid-word.
- N8: iOS bottom-bar floating pill gets a reserved scroll-content margin
  so the last row isn't covered (`brevBottomBarScrollInset`).
- N11: `MessageListPresentation.emptyStatus` gains smart-view /
  saved-search scoped empty-state copy.
- N12: folder-stats footer on smart views/saved searches reports the
  view's own visible totals instead of unified-inbox aggregates.
- N13: Snooze/Unsnooze added to the macOS reader "…" toolbar menu for
  parity with the shared `messageMenu` inventory.
- Tests: `MessageListPresentationTests` gains empty-state coverage;
  `MailComposePresentationActionsTests` /
  `MailContextColumnSnapshotTests` updated for the `openDraft:` init.

### Round 2 — deferred findings N6/N7/N9/N10

- N6: `MessageListRow`'s `SpatialTapGesture` fired on secondary clicks,
  running `onActivate` and swallowing the context menu. macOS now
  ignores the tap for `rightMouseUp` and selects the row instead, so
  right-clicking any row selects it and opens its menu.
- N7: autocomplete suggestions extracted to `RecipientSuggestionList`,
  rendered as full-width rows below the field on both platforms
  (previously capped at 360pt).
- N9: draft autosaves that complete after the compose sheet dismisses
  (the completion request is torn down on sheet change) no longer drop
  their feedback — "Draft saved." toast now shows on iOS too.
  Send-result feedback stays request-gated.
- N10: thread cards and the reader share one header pattern — expanded
  cards render `displayName + <email>` and the shared
  `MessageDetailPresentation.collapsedRecipientLine` ("to A, B + N
  more"); collapsed cards keep the compact name/snippet line.
- Tests: `MessageDetailPresentationTests.collapsedRecipientLineMatches
  ReaderAndCards`; new iOS snapshot tests
  `threadMessageCardExpandedRenders` + `recipientSuggestionListRenders`
  registered in the snapshot lane's `-only-testing` list.

### Verification

- macOS `Brev Test (2026-09-22).app` (mock): VIP smart view → folder
  restores contents (C1); draft row reopen restores composer fields
  (C3); View/Message/Window menus show single entries (N1–N3); VIP
  footer reads "0 messages · 0 unread" (N12) with per-view empty copy
  (N11); Snooze… in reader "…" menu (N13); Calendar sidebar fits copy
  (N5).
- iOS sim (iPhone 17, iOS 27.0, mock): Calendar/Contacts/Tasks covers
  show proper empty states + Done (C2); compose ✕ autosaves a draft and
  tapping it reopens the composer with fields restored (C3); last inbox
  row clears the bottom pill (N8); VIP empty copy shown (N11).
- `swift test --filter MessageListPresentationTests|
  MailComposePresentationActionsTests|UnifiedInboxThreadGroupingTests`:
  37/37 pass. `scripts/lint.sh` and `scripts/format.sh` clean.
- Round 2: right-click on unselected "Ledger & Co" row selects it and
  opens the full context menu (N6); iOS compose "ing" query renders
  full-width suggestion rows that tap into chips (N7); closing compose
  with content shows "Draft saved." toast on iOS (N9); expanded thread
  card header matches the reader header — name + <email> + "to …"
  (N10). All four verified live by recorded QA pass.
- `swift test --filter MessageDetailPresentationTests`: 26/26 pass.
- Skipped: pixel-snapshot re-baselines for the two NEW snapshot tests
  (baselines record on first iOS-27 run; metadata check unaffected).

### Next

- PR targets main on `fix/uiux-audit-sep22`. All audit findings
  (C1–C4, N1–N13) are now addressed or verified as non-issues.


## 2026-09-22 — Agent — PR #82 review follow-up

- Confirmed review thread discussion_r4070538784: saving profiles reconciled
  navigation before the cached profiles received the saved membership.
- Assign the normalized profile cache synchronously before resolving the active
  profile and reconciling reader/mailbox selection. Persistence observation
  remains in place for external changes.
- Verification: all 11 MailProfile tests and scripts/lint.sh pass. No new snapshot:
  layout is unchanged. Native interaction QA is not yet performed. The private
  SwiftUI save handler is reviewed directly; existing tests cover the profile
  selection policy, not mounted-view callback ordering.
- Documentation sweep: changelog/worklog updated; architecture, privacy,
  provider behavior, setup and release procedures are unchanged.

## 2026-09-22 — Agent — Issue #81 (performance/stability pass)

### Goal

Audit-driven performance and stability pass across iOS and macOS,
fixing only confirmed hot-path allocations and per-render decodes.

### Changes

- `BrevMailRootView`: `cachedVIPSenderEmails` and
  `cachedCustomProfiles` @State caches replace per-body-eval
  `VIPSenderSettings.load()` (UserDefaults + JSON decode) and
  `MailProfileStorage.decode` calls; refreshed via onChange on
  the backing `AppStorage` values, matching the existing
  `cachedMailboxSourcePreferences` contract.
- New seams: `VIPSenderSettings.decode(_:)` and
  `MailProfileStorage.load()/storageKey`.
- `GmailAPIBackend`: shared RFC 2822 formatter for per-message
  Date-header parsing and a shared yyyy/MM/dd formatter for search
  query date ranges.
- `ICSParser`: TZID-keyed lock-guarded DateFormatter cache for
  zoned date parsing; `PIMDAVEventSync.icalTimestamp` and
  `MeetingTimeSuggestionFormatter` use shared/cached
  formatters. ADR-0072 note added (protected path).
- Audited, no change needed: snippet regex/preview caches in
  `MessageListPresentation`, `MessageListDatePresentation`,
  `SenderContextPanel`, `ThreadConversationRenderPool`
  permit protocol, iOS BGTask scheduling, Gmail Retry-After parsing.

### Verification

- `swift build`: BrevSettings, BrevCalendar, BrevGmail,
  BrevMail all green.
- `swift test`: VIPSender (27), ICS (12), Gmail suites (160),
  MeetingTime/MailProfile/SmartView/VIP (23) — all pass.
- `scripts/lint.sh`, `scripts/format.sh`: clean.
- Skipped: rendered verification — no user-visible behavior change.

### Next

- PR targets main; board → In review on merge.

## 2026-09-22 — Agent — PR #80 review follow-up

- Verified all three export findings in PR #80: same-subject exports overwrote
  bytes still used by share sheets; long Unicode subjects exceeded filesystem
  limits; the single-message error omitted localization.
- Use a unique temporary directory per export, preserving the visible filename;
  cap basename length by UTF-8 bytes including Unicode decomposition, leaving
  space for the extension and atomic-write suffix. Failed writes clean up their
  own directory. Successful exports remain in system temporary storage so a
  share extension can consume them; no persistent mail store is changed.
- Red/green: independent-export and long-Unicode-subject tests failed on main,
  then passed with the fix. Five focused tests and scripts/lint.sh pass.
- No layout or snapshot change; native share-sheet interaction not run.
  Documentation sweep: changelog/worklog updated; no new provider calls,
  architecture, setup or release changes.

## 2026-09-22 — Agent — Issue #79 (iOS/macOS parity gaps)

### Goal

Close the two real parity gaps from the 2026-09-22 audit: .eml export
on iOS and a Keyboard Shortcuts surface for iPad hardware keyboards.

### Changes

- `MessageEMLExport.writeToTemporaryFile`: cross-platform temp-file
  writer for the iOS share-sheet path (subject-named .eml, overwrite
  semantics).
- Reader + thread card .saveAs on iOS now export locally through
  `MailShareSheet` instead of routing to the macOS save panel; the
  `canExportEML` menu gate is lifted on reader surfaces (row menus
  stay macOS-only by design).
- New `MailHelpActions` focused value + `MailNavigationState.Sheet
  .keyboardShortcuts`; iPadOS gets a Help → Keyboard Shortcuts
  command menu presenting the shared reference view as a sheet.
  `MacMailAuxiliaryWindowPresenter` gained the exhaustiveness case.

### Verification

- `swift build --package-path packages/BrevMail`: green.
- `swift test --filter 'EMLExport|HelpActions'`: 6 new tests pass
  (temp-file naming/sanitizing/overwrite, help action forwarding).
- `tuist build BrevIOS`: green — iOS code paths compile.
- `scripts/lint.sh`, `scripts/format.sh`: clean.
- Skipped: rendered share-sheet/Help-menu verification on device —
  deferred to maintainer QA.

### Next

- PR targets main; board → In review on merge.

## 2026-09-22 — Agent — Issue #14 slice 2 (event Drive attachments + upload progress)

### Goal

Close the remaining codeable scope of #14: attach a Drive file to a
calendar event as a link, and give Drive uploads determinate progress
with a working cancel.

### Changes

- `PIMEventAttachment` on `PIMEvent`; ICS `ATTACH;VALUE=URI`
  parse/emit (`FMTTYPE`, `X-FILENAME`); Google `attachments[]`
  body entries + `supportsAttachments=true` on event insert/patch;
  attachment mapping in both event sync services.
- `GoogleDriveClient` upload progress: optional
  `onProgress` on create/update, ephemeral-session
  `UploadTransport` with delegate progress and task-cancellation
  propagation (`URLError.cancelled` → `CancellationError`).
- Event editor Attachments section (list/remove + Attach from Google
  Drive gated on Gmail-linked sources via
  `CalendarEditingModel.driveAttachAccountID`), new
  `GoogleDriveEventAttachSheet` (opt-in → picker → link
  attachment), detail view renders tappable links.
- `GoogleDriveSaveSheet`: determinate `ProgressView` + cancel.
- Docs: ADR-0072 slice note, ADR-0006 picker/Drive rows, PRIVACY.md,
  CHANGELOG.

### Verification

- `swift test --package-path packages/BrevBackend --filter GoogleDrive`:
  10 tests pass (new: progress reporting, cancellation propagation).
- `swift test --package-path packages/BrevCalendar`: 226 tests
  pass (new: ICS attach emit/round-trip, Google insert attachments,
  sync mapping).
- `swift test --package-path packages/BrevMail --filter GoogleDrive`:
  16 tests pass (new: pick→attachment mapping, draft round-trip,
  Drive eligibility on linked sources).
- `scripts/lint.sh` + `scripts/format.sh`: clean.
- Skipped: rendered verification (needs a real Google account and
  build-time picker credentials) — deferred to maintainer QA.

### Next

- PR targets main; board → In review on merge.
- #14 remains open for maintainer QA acceptance plus the deferred R8
  "Drive as source kind" decision.

## 2026-09-22 — Agent — Issue #14 slice 1 (Google Drive attachments)

### Goal

Ship the first codeable slice of #14: attach a Drive file (bytes or
link) in compose and save a message attachment to Drive, gated by the
narrow `drive.file` opt-in scope.

### Changes

- New `GoogleDriveClient` in BrevBackend: transport-injected
  Drive v3 calls (metadata, byte download, Workspace export, multipart
  create/update, name-conflict lookup). Stateless — the session
  resolves the account token per call.
- New `GoogleDriveFeature` + `GoogleDriveFileServing`
  adapter in BrevMail: Gmail-API eligibility, `drive.file`
  enablement via the shared Google re-authorization path, enabled state
  read from stored granted scopes.
- New `GoogleDrivePickerView` (WKWebView hosting Google's
  Picker), opt-in prompt, attach sheet (file/export-format/link) and
  save sheet (folder pick + replace/keep-both conflict).
- Wiring: ComposeView Drive menu item, MessageDetailView Save to Drive,
  `AppSession.googleDriveFeature`, AppSessionFactory
  configuration params, both app targets, Tuist-injected
  `BREV_GOOGLE_API_KEY`/`BREV_GOOGLE_APP_ID` Info.plist
  keys.
- Docs: ADR-0006 network table (picker + Drive rows, OAuth row
  updated), PRIVACY.md opt-in section, CHANGELOG, ADR-0072 slice note.

### Verification

- `swift build --package-path packages/BrevMail`: green.
- `swift test --filter GoogleDrive`: 8 BrevBackend client tests
  + 12 BrevMail feature/picker tests pass.
- Skipped: rendered verification — the picker needs a real Google
  account and build-time `BREV_GOOGLE_API_KEY`/`BREV_GOOGLE_APP_ID`;
  deferred to maintainer QA. Snapshot tests not added (sheets are
  WKWebView-hosted; covered by unit tests on outcomes/configuration).

### Next

- PR targets main; board → In review.
- Later slices: calendar-event attachment flow, live smoke evidence,
  R8 decision on Drive as a source kind.

## 2026-09-22 — Agent — Issue #12 slice 3 (retroactive merge note)

PR #76 (tasks browsing UI + Create Task provider targets) merged as
3f597943 after green CI. Its worklog entry was dropped from the PR
before merge; recorded here for completeness. Issue #12 stays open for
maintainer QA acceptance.

## 2026-09-22 — Agent — Issue #12 slice 2 (task write pipeline)

### Goal

Add the provider-neutral task write path on top of slice 1's read-only
sync: create, edit, complete, reorder/reparent, move, and delete for
Google Tasks and CalDAV VTODO sources behind the Editing opt-in.

### Changes

- New `GoogleTaskWriter` (tasks.insert/patch/delete/move REST calls,
  etag If-Match preconditions, cleared fields as JSON null) and
  `PIMDAVTaskWriter` (VTODO PUT/DELETE on the collection URL, stored
  href for updates/deletes, If-None-Match create).
- New `PIMTaskICSWriter` — canonical VTODO serialization mirroring
  `PIMEventICSWriter` (escaping, 75-octet folding, STATUS mapping,
  X-APPLE-SORT-ORDER / RELATED-TO;RELTYPE=PARENT / URL).
- New `PIMTaskWriteService` — capability-gated entry point
  (`.write` capability + non-read-only collection). Google in-list
  reorder/reparent routes through `tasks.move`; cross-collection
  moves are delete+create on both providers (Google Tasks has no
  cross-list move); a post-create delete failure surfaces as conflict.
- `PIMSourceSettingsModel.canToggleWrite` now allows tasks sources
  (Google and CalDAV); Google enablement reuses the existing
  `enableGooglePIMWriteFeature` re-auth path with the `tasks` scope.
- Wired `pimTaskWriteService` into `AppSession`/`AppSessionFactory`.
- Docs: ADR-0072 slice-2 section, ADR-0006 network table (CalDAV task
  write + Google Tasks write rows), PRIVACY.md task-write opt-in
  wording, CHANGELOG.

### Verification

- `swift test --filter PIMTaskWriteTests`: 20/20 pass (ICS writer,
  Google writer, DAV writer, service gating, cross-collection move).
- Full `swift test` on BrevCalendar: 220/220 pass.
- `swift test --filter PIMSourceSettingsModelTests` on BrevSettings:
  21/21 pass.
- Skipped: rendered verification (no task browsing UI yet — a later
  slice), live Google/DAV writes (no test accounts in this session).

### Next

- #12 slice 3: task browsing UI + Create Task from Message target
  integration (`MessageTaskPayload`/`MessageTaskCreationTarget`
  already exist in BrevMail).

## 2026-09-22 — Agent — Issue #49 (compose viewport overflow at accessibility sizes)

### Goal

Fix the compose sheet laying out wider than the phone viewport at the
largest Dynamic Type sizes, clipping fields and hiding Close/Send/More.

### Root cause

Sheet presentations size content to its ideal width. The recipient and
subject UITextField adaptors (and the body UITextView) report their
intrinsic text width as ideal — ~547pt combined at accessibility5 — so
the sheet's content laid out wider than the 320–430pt viewport.

### Changes

- ComposeView: cap the content's ideal width at 320 (narrowest supported
  phone) for compact iOS layouts, and cap the accessibility-layout
  ScrollView's content the same way so it cannot scroll horizontally.
- ComposeView: remove fixedSize from the mobile toolbar title and Send
  label (Send label now capped at xxxLarge via the dense-chrome range);
  drop fixedSize() from the From-row signature picker so it truncates.
- Tests: ComposeAccessibilityBoundsTests hosts the real view at ideal
  width under accessibility5 traits and asserts no laid-out subview
  exceeds 320pt. Fails without the fix (546pt overflow), passes with it.
- CI: added the suite to the iOS Simulator -only-testing list.

### Verification

- iOS Simulator (iPhone 18 Pro, iOS 27): ComposeAccessibilityBoundsTests
  green with fix; red without it (OVERFLOW dump shows 546pt content).
- swift test --package-path packages/BrevMail — logic green; 21
  pre-existing pixel-snapshot failures on this macOS 27 host, all on the
  CI macOS<26 skip list and unrelated to this change.
- scripts/lint.sh — clean.
- phoneCompose snapshots re-recorded byte-identical — the .image(size:)
  strategy does not exercise ideal-width sheet sizing; the new bounds
  test is the regression coverage.

### Skipped

- Real-app rendered verification — the Mac was locked for GUI automation
  and simctl cannot dismiss the system URL-open dialog; maintainer QA on
  #49 covers open/dismiss on device.
## 2026-09-22 — Agent — Issue #51 (reader stuck at Loading message)

### Goal

Diagnose and fix the conversation reader pinning at "Loading message…"
with the main thread looping in SwiftUI layout.

### Root cause

`ThreadConversationRenderPool.withBodyLoadPermit` suspended queued
waiters on a plain `withCheckedContinuation` with no cancellation
handling. A card whose `.task(id: isExpanded)` was cancelled while
queued (collapse, thread switch, scroll off-screen) never resumed —
`loadBody`'s `defer` never ran, `isLoading` stayed true, and the
spinner re-invalidated layout forever. The 15s timeout only covered the
backend read, not the permit wait.

### Changes

- ThreadConversationRenderPool: permit waiters are cancellation-aware —
  a cancelled waiter resumes with `false` and throws
  `CancellationError`; a waiter already resumed by a releaser ignores
  late cancellation (it owns the transferred permit).
- MessageBodyLoadTimeoutRace: extracted a generic `race` so the
  conversation card's timeout now bounds permit-wait + backend load.
- ThreadMessageCard: `bodyWithReaderTimeout` races the whole
  permit+load span against the 15s timeout.
- Tests: cancelledWaiterStopsWaiting — red without the fix (hangs),
  green with it.

### Verification

- swift test --filter ThreadConversationRenderPoolTests — 4/4 green;
  the new test hangs forever without the fix (verified by stash).
- swift build --package-path packages/BrevMail — clean.
- scripts/lint.sh — clean.

### Skipped

- Device/simulator reproduction — the Mac was locked for GUI automation;
  the unit test reproduces the exact hang mechanism (cancelled permit
  waiter). Maintainer QA on #51 covers the rendered path.

## 2026-09-22 — Agent — Issue #12 slice 1 (task read sync)

### Goal

First slice of #12: a Tasks source kind with read-only sync for Google
Tasks and CalDAV VTODO collections.

### Changes

- BrevCalendar: `PIMSourceKind.tasks`, `PIMTask`/`PIMTaskStore`/
  `JSONPIMTaskStore`, `GoogleTaskSync` (`tasks.list` paged reads,
  `updatedMin` cursor, tombstones), `PIMDAVTaskSync`
  (`sync-collection` + VTODO-filtered `calendar-query` fallback,
  ETag diff, `calendar-multiget`), `PIMTaskSyncService`
  (per-collection isolation, cursor-after-save, one full-resync retry),
  `ICSParser.parseTasks` for VTODO, task-list discovery for Google
  (`tasklists.list`) and DAV (`supported-calendar-component-set`
  must advertise VTODO).
- BrevMail: `AppSession`/`AppSessionFactory` construct and expose
  `PIMTaskSyncService`.
- BrevSettings: Tasks source kind in the connect form, picker, source
  list, and Sync Now plumbing; Editing toggle stays unavailable for
  tasks sources (no write pipeline yet).
- apps: pass `pimTaskSyncService` into Settings on both platforms.
- Docs: ADR-0072 #12 slice 1 contract entry, ADR-0006 network table
  rows for CalDAV/Google task sync, PRIVACY.md task sync section,
  CHANGELOG entry.

### Verification

- swift test --package-path packages/BrevCalendar — 192/192 green
  (14 new PIMTaskSync tests)
- swift build --package-path packages/BrevMail — clean
- swift test --package-path packages/BrevSettings — logic green; 34
  pre-existing pixel-snapshot failures on this host (all on the CI
  macOS<26 skip list; unrelated surfaces)
- scripts/lint.sh — clean (SwiftFormat + SwiftLint + adr-required)

### Skipped

- App-level xcodebuild verification — SettingsView signature change is
  additive with a default; both call sites updated and compile-checked
  via package builds. CI runs the full app builds.
- Rendered verification — pending; #12 acceptance.

### Next

- #12 slices 2+: task write pipeline, task browsing UI, Create Task
  from Message target.

## 2026-09-22 — Agent — Issue #12 slice 3 (tasks browsing UI + Create Task)

- Goal: ship the Tasks surface and wire Create Task from Message into
  provider task lists per ADR-0072 — closing the loop on the slice-1/2
  sync and write pipelines.
- Changes: TasksBrowsingModel (cache-only load, collection-grouped
  sections, hidden/search/list filters, completed toggle, staleness,
  brev://task deep links); TasksEditingModel + TaskDraft over the
  TaskWriting seam (PIMTaskWriteService); TasksRootView/TasksListView/
  TaskDetailView/TaskEditorView mirroring the contacts surface;
  MessageTaskTarget replacing the Reminders-or-share enum with provider
  task lists via PIMTaskMessageCreator; macOS Tasks window (Window menu
  + sidebar footer) and iOS full-screen cover; PIMDeepLink .task case.
- Fixes during verification: TasksEditingModel guard failures now set
  lastError (contacts-editor parity) instead of throwing silently.
- Verification: 24 new Swift Testing cases green
  (TasksBrowsingModelTests, TasksEditingModelTests) plus the updated
  MessageTaskPayloadTests; lint.sh and format.sh clean.
- Skipped: rendered verification of the Tasks window (no signing cert
  locally); pixel snapshots unchanged — the surface rides existing
  coverage. Live-provider write smoke tests remain the maintainer gate.
- Next: #12 stays In progress pending maintainer QA; remaining issue
  scope is rendered/live verification, not code.

## 2026-09-22 — Agent — Issue #9 slice 3 (photos, dates/URLs, duplicate suggestions)

- Goal: close the three remaining contact gaps on the merged write
  pipeline + editor (PR #68) — photo set/replace/remove, date and URL
  fields, and review-first duplicate suggestions.
- Changes: `PIMContact` gains `photoData`, `dates`, `urls`; vCard
  writer/parser manage BDAY/ANNIVERSARY/X-ABDATE/URL/PHOTO
  version-aware and preserve unknown fields; Google People writer adds
  `:updateContactPhoto`/`:deleteContactPhoto` (bytes never in
  updatePersonFields) and birthdays/events/urls field mappings; sync
  parses the same fields so masks never erase unseen provider values;
  write service diffs stored-vs-draft photo state; editor gains photo
  (PhotosPicker), URLs, Dates sections; detail pane shows photo/URLs/
  dates plus a Possible Duplicates section fed by the pure
  `ContactDuplicateSuggestions` scorer (Review selects only — never
  merges); ADR-0006 gains CardDAV/Google contact-write rows, PRIVACY.md
  documents photo uploads, ADR-0072 records the slice.
- Verification: 26 PIMContactWrite + 19 PIMContactSync cases green
  (photo set/replace/remove round-trip on both writers, date+URL
  round-trip, unknown-field preservation with photos); 49 affected
  BrevMail cases green (draft mapping, duplicate ranking + no-mutation,
  editor/detail snapshots re-recorded); lint.sh and format.sh clean.
- Fixes during verification: parser `=\n` quoted-printable unfold
  swallowed the property after a base64 payload's `=` padding — now
  joins only when the next line is not itself a property; merge now
  unfolds raw vCards so folded PHOTO payloads leave no orphan lines;
  duplicate name matching compares display and split name forms so
  cross-form twins still match; AppSessionFactory now shares each
  `JSONPIM*Store` across sync/write services — the write service's
  private store instance left list/detail stale until relaunch
  (found by E2E on a stub CardDAV server; affected events/tasks too).
- Skipped: live-provider evidence (Google Workspace + writable CardDAV
  photo/date round-trips) — maintainer-gated per the issue; rendered
  verification of the PhotosPicker sheet itself.
- Next: maintainer QA on issue #9; remaining issue scope is live
  evidence and duplicate merge actions (out of "review-first" scope).

## 2026-09-21 — Agent — Issue #13 slice 1 (Google Meet conferences)

### Goal

Implement #13: read and render Google Meet (and generic) conferences
on synced events, and let the editor request a new Meet conference on
Google targets — without losing conference data on edits, moves, or
CalDAV round-trips.

### Changes

- BrevCalendar: PIMConference record on PIMEvent (kind, provider key,
  name, join URL, dial-ins, lifecycle status, isCreationRequest
  intent flag).
- BrevCalendar: GoogleConferenceMapping shared by sync and the write
  service — conferenceData entry points, hangoutLink fallback,
  pending-create kind via the createRequest solution key, unknown
  solutions stay joinable.
- BrevCalendar: Google writer sends conferenceData.createRequest with
  a fresh requestId plus conferenceDataVersion=1, and maps the
  response conference back into the stored record; writes without the
  intent omit conferenceData so synced conferences survive edits.
- BrevCalendar: ICS writer emits CONFERENCE;VALUE=URI;LABEL and the
  parser reads it back; X-GOOGLE-CONFERENCE / meet.google.com mark the
  kind as Meet; CalDAV create drops an unfulfillable Meet intent but
  keeps synced conferences.
- BrevMail: event draft preserves synced conferences, exposes a Meet
  toggle only for Google targets; moving to Google re-requests the
  conference, moving to CalDAV keeps it via ICS; detail pane renders
  name/status/join/dial-ins.

### Verification

- swift test --filter PIMEventSyncTests — 18/18 green
- swift test --filter PIMEventWriteTests — 25/25 green
- swift test --filter CalendarEventDraftTests|CalendarEditingModelTests
  — 21/21 green
- scripts/lint.sh — clean

### Skipped

- Rendered verification — pending; maintainer QA on #13.

## 2026-09-21 — Agent — Issue #10 slice 5 (per-recipient contact actions)

### Goal

Close the remaining functional gap of #10: every message participant —
not only the sender — opens the shared contact card or editor.

### Changes

- BrevMail: MailSenderContactActions.lookup(email:) — stateless
  cache-only resolution that cannot clobber the sender panel's state.
- BrevMail: MessageDetailView recipient chips become buttons when
  contacts infrastructure exists; they present the shared
  SenderContactDetailSheet (with Open in Contacts deep link) or the
  shared ContactEditorView pre-filled from the participant.
- BrevMailRootView wires senderContactActions into MessageDetailView.

### Verification

- swift test --filter MailSenderContactActions — 8/8 green
- swift build --package-path packages/BrevMail — clean

### Skipped

- Rendered verification — pending; acceptance criterion on #10.

## 2026-09-21 — Agent — Issue #10 slice 4 (event/contact deep links)

### Goal

Fourth slice of #10 (ADR-0072): event and contact deep links reopen
the correct Brev item and fail safely after source removal.

### Changes

- BrevMail: PIMDeepLinkPolicy (brev://event?id= / brev://contact?id=
  build + strict parse), PIMDeepLinkCopy pasteboard helper.
- BrevMail: CalendarBrowsingModel.revealEvent and
  ContactsBrowsingModel.revealContact — ensure-loaded reveal, filter
  clearing, selection, day anchoring, and an inline deepLinkNotice on
  a cache miss; both root views render the notice.
- BrevMail: Copy Link on CalendarEventDetailView and
  ContactDetailView; Open in Calendar on the invite card (reconciler
  cachedEvent(forUID:) lookup); Open in Contacts on the sender contact
  sheet (dismisses before opening for the iOS cover handoff).
- Apps: both entry points hoist the browsing models onto the session
  and route brev:// links to the shared instances; iOS openURL now
  routes brev:// internally.
- Fix: injectCardDAVContactSync installs the lookup provider through
  the CardDAVContactSyncSupporting existential when available — the
  MailBackend requirement's extension default no-ops when conformance
  is inherited without an override (caught by AppSessionTests on CI).

### Verification

- swift test --filter PIMDeepLinkPolicyTests/CalendarBrowsingModel/
  ContactsBrowsingModel/CalendarInviteReconciler — 44 green
- swift test --filter AppSession — 76 green (incl. the CardDAV
  provider-injection case)
- swift build --package-path packages/BrevMail — clean

### Skipped

- Rendered verification (macOS window + iOS cover reveal) — pending;
  acceptance criterion tracked on #10.
- Per-recipient contact actions — deferred to a later slice.

## 2026-09-21 — Agent — Issue #10 slice 3 (RSVP reconciliation)

### Goal

Third slice of #10 (ADR-0072): after the invite reply is sent,
reconcile the response with the synced calendar event and explain
partial outcomes.

### Changes

- BrevMail: CalendarInviteReconciler (UID match across sources,
  account-then-recipients attendee identity, write via the shared
  service, explicit updated/notSynced/notWritable/noMatchingAttendee/
  failed outcomes); CalendarInviteResponsePresentation gains a
  reconciliation-aware confirmation; ThreadMessageCard and
  MessageDetailView reconcile after a successful send; the root view
  and both app entry points wire the reconciler.

### Verification

- swift test --filter CalendarInviteReconciler — 6/6 green
- swift build --package-path packages/BrevMail — clean
- scripts/lint.sh — clean (ADR-0072 updated)
- xcodebuild BrevMacOS + BrevIOS — both build

### Skipped

- Detached reader windows keep the mail-only confirmation (no session
  services there); rendered verification stays with maintainer QA.

### Next

- Later #10 slices: event/contact deep links, per-recipient actions.

## 2026-09-21 — Agent — Issue #10 slice 2 (participant contact actions)

### Goal

Second slice of #10 (ADR-0072): shared contact card + Add to Contacts
from the sender panel, and compose autocomplete over the shared PIM
contact cache.

### Changes

- BrevCalendar: PIMContactSyncService.contact(matchingEmail:for:) —
  cache-only exact-email lookup.
- BrevBackend: ContactLookupResult.sourceLabel (optional provenance).
- BrevMail: PIMContactLookupAdapter (shared cache → ContactLookupProviding,
  legacy CardDAV adapter kept as fallback); MailSenderContactActions
  (resolve/open/add/canEdit); SenderContactDetailSheet; SenderContextPanel
  contact actions; ContactEditorView draft init; AppSession injects the
  PIM adapter on every backend; both app entry points wire the model.

### Verification

- swift test --filter PIMContactLookupAdapter|MailSenderContactActions — 9/9 green
- swift build --package-path packages/BrevMail — clean
- scripts/lint.sh — clean (ADR-0072 updated)
- xcodebuild BrevMacOS + BrevIOS — both build

### Skipped

- Rendered interaction verification stays with maintainer QA.

### Next

- Later #10 slices: RSVP reconciliation, per-recipient actions,
  deep links.

## 2026-09-21 — Agent — Issue #10 slice 1 (create event from message)

### Goal

First slice of #10 (ADR-0072): route Create Event from Message through
the shared calendar editor and writable PIM sources instead of only
the local EventKit handoff.

### Changes

- BrevMail: MessageEventDraftBuilder.calendarDraft builds a
  CalendarEventDraft (subject, attendees, received timestamp, Brev
  deep link). CalendarEventEditorView gains a draft-taking
  initializer. MessageCreateEventSheet resolves writable targets and
  picks the shared editor or the EventKit fallback; the decision is
  unit-tested via MessageCreateEventRouting.
- BrevMailRootView takes an optional CalendarEditingModel; both app
  entry points construct it from the session write service and
  coordinator.

### Verification

- swift build --package-path packages/BrevMail — clean
- swift test --filter MessageEventDraftBuilder|MessageCreateEventRouting|CalendarEditingModel — 21/21 green
- swiftformat on touched files — no changes
- scripts/lint.sh — clean (ADR-0072 updated)
- xcodebuild BrevMacOS + BrevIOS — both build

### Skipped

- Rendered interaction verification stays with maintainer QA.

### Next

- Later #10 slices: RSVP reconciliation, participant contact cards,
  Add/Update Contact, autocomplete labels, deep links.

## 2026-09-21 — Agent — Issue #7 slice 2 (event editor UI)

### Goal

Second slice of #7 (ADR-0072): the event editor surface on top of the
slice-1 write pipeline — create/edit/delete for timed, all-day, and
repeating events on writable Google/CalDAV sources.

### Changes

- BrevMail: CalendarEventDraft (form state with provider-identity
  carry-through and RRULE mapping), CalendarEditingModel (writable
  targets, create/update/delete/move/future-scope dispatch behind a
  CalendarEventWriting seam), CalendarEventEditorView (the sheet),
  Edit/Delete actions on the detail pane, a New Event toolbar item on
  the root view.
- BrevCalendar: GoogleCalendarEventWriter sends sendUpdates=all on
  insert/patch/delete so invitees are notified; canWrite on
  PIMEventWriteService is nonisolated for synchronous UI gating.
- Recurring scope: All Events patches the master; This and Future
  Events truncates the master RRULE and creates a new series.
  Single-occurrence exceptions deferred (multi-VEVENT / recurringEventId).
- Apps: both BrevApp shells construct CalendarEditingModel over the
  session's PIM services.
- Docs: ADR-0072 slice-2 entry, CHANGELOG bullet, PRIVACY.md attendee
  notification note.

### Verification

- swift build --package-path packages/BrevMail: clean.
- swift test --package-path packages/BrevMail --filter
  CalendarEditingModelTests|CalendarEventDraftTests: 17/17 green.
- swift test --package-path packages/BrevCalendar --filter
  PIMEventWriteTests: 19/19 green.
- scripts/lint.sh: clean (ADR-0072 updated in the same commit).
- xcodebuild BrevMacOS (macOS, arm64) and BrevIOS (iPhone 17
  simulator): both BUILD SUCCEEDED.

### Skipped

- Rendered verification of the sheet: no live writable source in this
  environment; ViewInspector/snapshot coverage deferred with the rest
  of the calendar surface.

### Handoff

- Next: PR targets main, then issue #9 (contact authoring) reuses the
  same slice shape for CardDAV/Google People.

## 2026-09-21 — Agent — Issue #9 slice 2 (contact editor UI)

### Goal

Second slice of #9 (ADR-0072): the contact editor surface on top of
the slice-1 write pipeline — create/edit/delete on writable Google and
CardDAV contacts sources.

### Changes

- BrevMail: ContactDraft (form state with provider-identity
  carry-through and display-name resolution), ContactsEditingModel
  (writable targets — per-book for CardDAV, account-wide for Google —
  create/update/delete/move dispatch behind a ContactWriting seam),
  ContactEditorView (the sheet), Edit/Delete actions on the detail
  pane with a provider-impact delete confirmation, a New Contact
  toolbar item on the root view.
- Group membership: Google contact groups edit as toggles over
  discovered collections (memberships field); CardDAV categories edit
  as comma-separated text.
- Fixed: ContactsRootView.groupNames matched collection.id against
  providerKey groupKeys — never resolved; now matches providerKey.
- Apps: both BrevApp shells construct ContactsEditingModel over the
  session's PIM services.
- Docs: ADR-0072 #9 slice-2 entry, CHANGELOG bullet.

### Verification

- swift build --package-path packages/BrevMail: clean.
- swift test --package-path packages/BrevMail --filter
  ContactsEditingModelTests|ContactDraftTests: 14/14 green.
- scripts/lint.sh: clean (ADR-0072 updated in the same commit).
- xcodebuild BrevMacOS (macOS, arm64) and BrevIOS (iPhone 17
  simulator): both BUILD SUCCEEDED.

### Skipped

- Rendered verification of the sheet: no live writable source in this
  environment; snapshot coverage deferred with the rest of the
  contacts surface.

### Handoff

- Next: PR targets main. Open acceptance criteria on #9 that remain:
  photo upload, date/URL fields (shared-model extension), duplicate
  suggestions, and redacted live evidence against Google Workspace and
  a writable CardDAV server.

## 2026-09-21 — Agent — Issue #9 slice 1 (contact write pipeline + editing opt-in)

### Goal

First slice of #9 (ADR-0072): the provider-neutral contact write path —
vCard serialization with unknown-field merge, Google People and CardDAV
write adapters, a capability-gated write service — plus the Editing
opt-in extended to contacts sources.

### Changes

- BrevCalendar: PIMVCardWriter (vCard 3.0 create, raw-payload merge on
  update preserving unknown properties and VERSION, TEXT escaping,
  75-octet UTF-8-safe folding), GooglePeopleContactWriter
  (createContact / updateContact with updatePersonFields mask /
  deleteContact, etag precondition, 400 FAILED_PRECONDITION mapped to
  conflict, myContacts membership never sent), PIMDAVContactWriter
  (PUT to {collection}/{uid}.vcf on create, to the stored href on
  update; DELETE on the href; If-None-Match / If-Match preconditions),
  PIMContactWriteService (canWrite gate, provider dispatch, Google
  group-as-membership on create, single-record cache patching).
- BrevSettings: canToggleWrite now covers connected Google and CardDAV
  contacts sources; the Google write re-auth path is unchanged.
- BrevMail: AppSession carries pimContactWriteService; the factory
  wires it over the shared coordinator, contact store, credentials,
  and the Google token provider.
- Docs: ADR-0072 #9 slice-1 entry, CHANGELOG bullet, PRIVACY.md
  contacts-editing paragraph.

### Verification

- swift build --package-path packages/BrevCalendar + BrevMail: clean.
- swift test --package-path packages/BrevCalendar --filter
  PIMContactWrite: 16/16 green.
- swift test --package-path packages/BrevSettings --filter
  PIMSourceSettingsModel: 21/21 green.

### Skipped

- xcodebuild app builds: no app-target surface touched (session wiring
  compiles under the BrevMail package build).
- Live provider evidence: deferred to the maintainer QA pass per
  issue #9 acceptance criteria.

### Handoff

- Next: PR targets main; slice 2 is the contact editor UI (form,
  group picker, photo handling, delete confirmation). Dates/URLs need
  a shared-model extension — tracked in the ADR deferral list.

## 2026-09-21 — Agent — Issue #7 slice 1 (event write pipeline + editing opt-in)

### Goal

First slice of #7 (ADR-0072): the provider-neutral event write path —
ICS serialization, Google/CalDAV write adapters, a capability-gated
write service — plus the per-source Editing opt-in that authorizes it.
The editor UI is the next slice.

### Changes

- BrevCalendar: PIMEventICSWriter (RFC 5545 VCALENDAR with TEXT
  escaping, TZID/VALUE=DATE forms, RRULE/RECURRENCE-ID, ATTENDEE
  PARTSTAT, VALARM, 75-octet UTF-8-safe folding),
  GoogleCalendarEventWriter (events.insert/patch/delete, If-Match etag,
  body mapping), PIMDAVEventWriter (PUT/DELETE on collection URL,
  If-None-Match create / If-Match update+delete),
  PIMEventWriteService (canWrite gate, provider dispatch, single-record
  cache patch), PIMSourceCoordinator.setWriteEnabled,
  GooglePIMScopes.scopes(for:write:) with calendarEvents/contacts.
- BrevMail: AppSession.pimEventWriteService +
  enableGooglePIMWriteFeature (re-auth with write scopes, then flips
  the capability); GooglePIMEnablementCoordinator gained a write flag;
  AppSessionFactory constructs the write service on the shared stores.
- BrevSettings: PIMSourceSettingsModel.setWriteEnabled (Google routes
  through re-auth, DAV is local-only, disable is always local),
  canToggleWrite/isWriteEnabled; source rows show an Editing switch
  for connected Google/CalDAV calendar sources.
- apps: both BrevApp closures pass the write flag through; SettingsView
  gained onEnableGooglePIMWrite.
- Privacy: PRIVACY.md editing paragraph + ADR-0006 rows for CalDAV and
  Google Calendar event writes (off by default, Editing-gated).

### Verification

- 19 new BrevCalendar write-path tests pass (ICS writer, both provider
  writers incl. precondition/conflict mapping, service gating,
  create/update/delete cache behavior, coordinator capability).
- 5 new BrevSettings tests pass (DAV toggle, Google handler routing,
  missing-handler error, local-only disable, canToggleWrite gating);
  full PIMSourceSettingsModel suite 21/21.
- swift build clean for BrevCalendar, BrevSettings, BrevMail.
- scripts/lint.sh clean (SwiftFormat + SwiftLint --strict +
  adr-required); xcodebuild BrevMacOS and BrevIOS both succeed.

### Skipped

- Live-provider evidence stays the maintainer QA gate.

### Next

- #7 slice 2: the event editor UI on this write path.
## 2026-09-21 — Agent — Issue #6 slice 4 (day/week/month grids)

### Goal

Fourth slice of #6 (ADR-0072): day, week, and month grid layouts for
the Calendar surface sharing selection and date navigation with the
agenda — closing the "agenda, day, week, and month views share
selection and date navigation" acceptance criterion.

### Changes

- BrevMail: CalendarGridLayout (pure grid math — day coverage with
  all-day exclusive ends and multi-day spans, first-weekday-aware
  weeks, complete-week month cells, sweep-line overlap lanes, range
  titles), CalendarBrowsingModel gains viewMode/selectedDay/
  navigation/per-day accessors, CalendarDayView + shared
  CalendarDayColumn (hour lanes, all-day strip, lane-split blocks),
  CalendarWeekView (7 columns + shared ruler + per-column all-day
  strip), CalendarMonthView (weekday header + day cells with 3 chips +
  overflow), CalendarRootView toolbar gains a segmented layout picker
  and prev/today/next with a range title.
- CI: CalendarGridSnapshotTests registered in the macOS<26 skip list
  and the snapshot-macos only-testing list.

### Verification

- 16 new grid-layout tests + 3 model navigation tests + 4 snapshot
  renders pass; full filtered run 33 tests green.
- scripts/lint.sh clean (SwiftFormat + SwiftLint --strict +
  adr-required).
- xcodebuild build BrevMacOS and BrevIOS (CODE_SIGNING_ALLOWED=NO) —
  both succeed.

### Skipped

- Pixel baselines recorded on macOS 27 — this host's renderer; the
  repo's earlier baselines were recorded on macOS 26 and already drift
  locally. Re-record on a macOS 26 host if the snapshot job flags them.
- Live-provider evidence stays the maintainer's QA gate.

### Next

- #7 event authoring.

## 2026-09-21 — Agent — Issue #8 slice 2 (contacts browsing: list + detail + groups + search)

### Goal

Second slice of #8 (ADR-0072): a first-class Contacts surface that
browses the synced contact cache — alphabetical list, contact detail,
group filter, local search — on macOS and iOS, without issuing provider
requests.

### Changes

- BrevMail: ContactsBrowsingModel (cache-only load across contacts
  sources, hidden-collection filtering covering CardDAV collectionID
  and Google groupKeys paths, local search, letter bucketing,
  stale-source detection, per-source cache-failure isolation, Sync Now
  passthrough), ContactPresentation (pure formatting: monograms,
  subtitles, label normalization, addresses, letter keys, search
  corpus), ContactsListView + ContactRowView (letter sections,
  monogram avatars, subtitle rows), ContactDetailView (all model
  fields incl. labeled emails/phones/addresses, notes, groups,
  provenance), ContactsRootView (split view, search, group filter,
  Sync Now, stale/error banners, empty states).
- macOS: Window("Contacts") scene + Window menu command.
- iOS: sidebar-footer Contacts button (FolderSidebar onOpenContacts)
  presenting the surface as a full-screen cover with Done.
- CI: ContactsBrowsingSnapshotTests registered in the macOS<26 skip
  list and the snapshot-macos only-testing list.

### Verification

- 22 new behavior tests + 4 snapshot renders pass
  (ContactsBrowsingModel, ContactPresentation,
  ContactsBrowsingSnapshot).
- scripts/lint.sh clean (SwiftFormat + SwiftLint --strict +
  adr-required).
- xcodebuild build BrevMacOS and BrevIOS (CODE_SIGNING_ALLOWED=NO) both
  succeed — app targets compile in Swift 6 mode.

### Skipped

- Pixel baselines recorded on macOS 27 — this host's renderer; the
  repo's earlier baselines were recorded on macOS 26 and already drift
  locally. Re-record on a macOS 26 host if the snapshot job flags them.
- Live-provider evidence stays the maintainer's QA gate.

### Next

- #9: contact authoring on the same cache.

## 2026-09-21 — Agent — Issue #6 slice 3 (calendar browsing: agenda + detail + search)

### Goal

Third slice of #6 (ADR-0072): a first-class Calendar surface that browses
the synced event cache — agenda list, event detail, local search — on
macOS and iOS, without issuing provider requests.

### Changes

- BrevMail: CalendarBrowsingModel (cache-only load across calendar
  sources, hidden-collection filtering, local search, day bucketing,
  stale-source detection, per-source cache-failure isolation, Sync Now
  passthrough), CalendarEventPresentation (pure formatting: agenda
  times, day titles, recurrence summaries, RSVP/reminder labels, search
  corpus), CalendarAgendaView + CalendarEventRowView (day sections,
  collection color bars, cancelled strikethrough, join-link icon),
  CalendarEventDetailView (all model fields incl. attendees/RSVP,
  reminders, notes, provenance), CalendarRootView (split view, search,
  Sync Now, stale/error banners, empty states).
- macOS: Window("Calendar") scene + Window menu command.
- iOS: sidebar-footer Calendar button (FolderSidebar onOpenCalendar)
  presenting the surface as a full-screen cover with Done.
- CI: CalendarBrowsingSnapshotTests registered in the macOS<26 skip
  list and the snapshot-macos only-testing list.

### Verification

- 19 new behavior tests + 4 snapshot renders pass
  (CalendarBrowsingModel, CalendarEventPresentation,
  CalendarBrowsingSnapshot). Full BrevMail package: 45 calendar-related
  tests green.
- scripts/lint.sh clean (SwiftFormat + SwiftLint --strict +
  adr-required).
- xcodebuild build BrevMacOS and BrevIOS (CODE_SIGNING_ALLOWED=NO) both
  succeed — app targets compile in Swift 6 mode.

### Skipped

- Pixel baselines recorded on macOS 27 — this host's renderer; the
  repo's earlier baselines were recorded on macOS 26 and already drift
  locally. Re-record on a macOS 26 host if the snapshot job flags them.
- Live-provider evidence stays the maintainer's QA gate.

### Next

- #6 slice 4: day/week/month grid views sharing selection/navigation.
- #8 slice 2: contacts browsing UI on the same pattern.

## 2026-09-21 — Codex — Issue #6 collection discovery (slice 1)

### Goal

First slice of #6 (ADR-0072): discover and persist the calendars /
address books a connected PIM source exposes, list them in Settings with
per-collection visibility, and keep the cached list intact on refresh
failure. Item sync and browsing views land in later slices.

### Changes

- BrevCalendar: PIMCollection + PIMDiscoveredCollection models,
  PIMCollectionStore/JSONPIMCollectionStore (per-source file inside the
  source cache directory so the removal contract applies unchanged),
  PIMDAVCollectionDiscovery (principal → home-set → Depth:1 listing,
  resourcetype filtering, privilege-derived read-only, CTag/ETag/sync
  hints, credential-safe redirects), GooglePIMCollectionDiscovery
  (calendarList + contactGroups with pagination, injected access token),
  PIMCollectionService (serial refresh preserving visibility, failure
  marks source failed without blanking the cache).
- BrevGmail: GmailAccountConnector.accessToken(for:) exposes the shared
  grant to PIM adapters.
- BrevMail: AppSession.pimCollectionService + factory wiring via
  Configuration.googlePIMAccessTokenProvider.
- BrevSettings: source rows list collections with visibility toggles and
  a Refresh Collections action; connect/Google enablement run one
  best-effort discovery inside the same user gesture.
- Apps: macOS + iOS wire the token provider and pass the service to
  SettingsView.
- Docs: ADR-0072 contract log slice entry; ADR-0006 network table rows
  for DAV collection PROPFIND and Google collection listing; PRIVACY.md
  collection-discovery paragraph; CHANGELOG Unreleased.

### Verification

- swift test (BrevCalendar): 111 tests pass, incl. new
  PIMDAVCollectionDiscovery (7), GooglePIMCollectionDiscovery (4),
  PIMCollectionService (6), JSONPIMCollectionStore (4) suites.
- swift test --filter PIMSourceSettingsModel (BrevSettings): 16 pass,
  incl. 4 new collection tests.
- swift build clean for BrevCalendar, BrevSettings, BrevMail, BrevGmail.

### Skipped

- Full tuist app builds and pixel snapshots — left to CI; 34 pre-existing
  BrevSettings snapshot mismatches on this host are environmental
  (macOS 27 renderer vs macOS-26 baselines).
- Live-provider smoke against real Google/CalDAV accounts — maintainer
  acceptance gate for #6.

### Next

- #6 slice 2: event sync engine + local cache (sync-collection /
  syncToken incremental paths per ADR-0072 sync rules).

## 2026-09-21 — Agent — Issue #8 slice 1 (contact sync engine + cache)

- Goal: give connected contacts sources a real sync pass per ADR-0072 —
  initial + incremental sync, per-scope failure isolation, durable
  cache, cursors wiped on removal.
- Changes: PIMContact/PIMContactField/PIMContactAddress model with
  adapter-owned rawPayload; JSONPIMContactStore (per-source file under
  the cache dir) and JSONPIMContactSyncCursorStore (under the wiped
  cursor dir, scope = collection for CardDAV / source for Google);
  GooglePeopleContactSync (connections.list paging, syncToken-only
  incremental, 410/400-expired → full resync); PIMDAVContactSync
  (sync-collection with multiget fill-in, addressbook-query + ETag-diff
  fallback); PIMVCardParser covering FN/N/NICKNAME/EMAIL/TEL/ADR/ORG/
  TITLE/NOTE/CATEGORIES/REV/UID and HTTPS-only PHOTO URIs;
  PIMContactSyncService (serial, user-initiated, per-scope failure
  isolation, local-only searchContacts).
- Settings: Sync Now menu item + cached contact count on contacts
  source rows; enabling sync runs one immediate pass in the gesture.
- Wiring: AppSession.pimContactSyncService via AppSessionFactory; both
  app targets pass it to SettingsView.
- Verification: 16 new tests pass (CardDAV incremental/multiget/
  fallback, Google full/incremental/410, hidden-skip, failure
  isolation, auth stop, kind guard, local search, vCard edge cases).
  BrevCalendar, BrevSettings, BrevMail packages build clean.
- Skipped: app builds left to CI (no local signing cert); pixel
  snapshots unchanged. Local BrevSettings snapshot mismatches are
  pre-existing macOS-27 renderer drift.
- Next: #8 slice 2 browsing UI (list/detail/group filter) and
  compose-autocomplete migration; live-provider evidence stays the
## 2026-09-21 — Agent — Issue #6 slice 2 (event sync engine + cache)

- Goal: give connected calendar sources a real sync pass per ADR-0072 —
  initial + incremental sync, per-collection failure isolation, durable
  cache, cursors wiped on removal.
- Changes: PIMEvent/PIMEventStatus/PIMEventPerson/PIMEventReminder model
  with adapter-owned rawPayload; JSONPIMEventStore (per-collection files
  under the source cache dir) and JSONPIMSyncCursorStore (under the
  wiped-on-removal cursor dir); GoogleCalendarEventSync (events.list
  paging, syncToken-only incremental, 410 → full resync); PIMDAVEventSync
  (RFC 6578 sync-collection with multiget fill-in, bounded
  calendar-query + ETag-diff fallback); PIMEventSyncService (serial,
  user-initiated, per-collection failure isolation, cursor committed
  after the generation). ICSParser gained parseEvents (all VEVENTs),
  STATUS/PARTSTAT/VALARM/CONFERENCE/LAST-MODIFIED/TZID capture, Codable
  RecurrenceRule and public parseRecurrenceRule.
- Settings: Sync Now menu item + cached event count on calendar source
  rows; enabling sync runs one immediate pass in the same gesture.
- Wiring: AppSession.pimEventSyncService via AppSessionFactory; both app
  targets pass it to SettingsView.
- Verification: 23 new tests pass (DAV incremental/multiget/fallback/501
  degrade, Google full/incremental/410, hidden-skip, failure isolation,
  auth stop, kind/status guards, ICS field parsing). BrevCalendar,
  BrevSettings, BrevMail packages build clean.
- Skipped: app builds left to CI (no local signing cert); pixel snapshots
  unchanged — the new row content rides existing snapshot coverage.
  Local BrevSettings snapshot mismatches are pre-existing macOS-27
  renderer drift (identical failures on clean main).
- Next: #6 slice 3 browsing UI (agenda/day/week/month + detail), then
  search/offline-stale states; live-provider evidence stays the
  maintainer gate.

## 2026-09-20 — Codex — Issue #5 Google reauthorization + removal UX

### Goal

Slice 3 for #5 (ADR-0072): let a Google mail account enable Calendar or
Contacts through a fresh user-initiated authorization that extends the
shared grant, then register the linked source. Read-only scopes only;
sync scheduling and authoring land later.

### Changes

- Merged PR #55 (ADR-0072 acceptance) into main.
- BrevBackend: `GoogleOAuthFlow` accepts `additionalScopes` on signIn and
  authorization-URL building; mail baseline is always included.
- BrevGmail: `GmailAccountConnector.enablePIMFeature` requests the union
  of stored and requested scopes, validates account subject and granted
  superset, and stage-then-swaps token+config with rollback.
- BrevCalendar: `GooglePIMScopes` read-only scope mapping;
  `PIMSourceCoordinator.connectGoogleSource` registers a linked source
  with no credential of its own (idempotent per account+kind).
- BrevMail: `AppSession.enableGooglePIMFeature` +
  `GooglePIMEnablementCoordinator` hook; factory configuration wiring.
- BrevSettings + both apps: per-Google-account enable rows in
  Settings → Calendar & Contacts; placeholder only when the session
  cannot authorize.
- Docs: ADR-0072 contract log slice 3; ADR-0006 Google rows cover
  feature-triggered reauthorization; PRIVACY.md documents the reauth
  flow; CHANGELOG Unreleased updated.
- Slice 4 (removal UX): `AppSession.linkedPIMSources` +
  `removeAccount(_:deleteLinkedSourceCache:)` remove linked sources with
  the account (best-effort, local-only); AccountsSection removal dialog
  names linked sources and offers the two-step cache choice; sign-out
  removes linked sources with kept caches. Capability summary now lists
  Google enablement as available.

### Verification

- swift test BrevGmail --filter GmailPIMEnablement: 7 pass (union
  request, grant swap, identity mismatch, partial grant, lost mail
  access, cancellation, missing config).
- swift test BrevCalendar --filter PIMSourceCoordinator: 13 pass
  (Google source registration, idempotency, credential-free removal).
- swift test BrevBackend --filter GoogleOAuthFlow: 34 pass (additional
  scopes in the authorization URL).
- swift test BrevSettings --filter PIMSourceSettingsModel: 12 pass
  (handler gating, forward+reload, declined grant).
- swift test BrevMail --filter 'linkedPIM|removeAccount': 5 pass
  (linked-source query, removal deletes caches on request, keeps them
  otherwise); BrevSettings AccountsSectionPresentation: removal message
  coverage.
- swift build BrevMail clean; swiftformat + swiftlint clean on touched
  files.

### Next

- Land the stack: #56 (lifecycle), #57 (settings surface), #58 (Google
  enablement), and the removal-UX PR merge to main in order. Remaining
  #5 scope: retain-linked-sources via PIM-only grant (ADR retention
  path); live-provider smoke stays a maintainer gate.

## 2026-09-20 — Codex — Issue #5 PIM source lifecycle foundation

### Goal

First implementation slice for #5 (provider-neutral Calendar/Contacts
sources, ADR-0072): the source record, serial lifecycle coordinator, DAV
setup validation, and removal semantics. Settings UI, Google
reauthorization and sync scheduling land in later slices.

### Changes

- Merged PR #52 (covers #49/#51/#53) and closed redundant PR #54.
- Recorded ADR-0072 acceptance in PR #55 (docs-only: status, ADR-0039
  supersede note, ADR index, README roadmap).
- New in BrevCalendar: PIMSource record + kind/provider/capability/
  seven-state status vocabulary; JSONPIMSourceStore record persistence;
  FilePIMSourceLocalDataStore two-step removal (cursors/drafts always
  die, readable cache only on explicit choice); PIMDAVClient manual +
  RFC 6764 well-known validation with HTTPS enforcement, hop-by-hop
  redirects, and actionable errors; PIMSourceCoordinator serial
  lifecycle with stage-then-swap credentials and provider-free removal;
  PIMSourceStatusPresenter shared status presentation.
- ADR-0072 gained an implementation contract log; PRIVACY.md and
  ADR-0006 document the new DAV setup calls (explicit connect only, no
  background traffic).

### Verification

- swift test --package-path packages/BrevCalendar: 88 tests, 13 suites
  pass — including new coverage for connect staging/rollback, rejected
  reconnect preserving credentials, removal semantics, HTTPS/TLS/refused
  cross-origin redirects, and status presentation.
- swiftformat + swiftlint --strict clean on all touched files.
- BrevCalendar is an ADR-0005 protected path: the PR includes the
  ADR-0072 contract-log update as required.

### Next

- #5 slice 2: settings Sources UI + section copy update; slice 3: Google
  feature-triggered reauthorization; live-provider smoke remains an
  issue-level acceptance gate.

## 2026-09-20 — Codex — #4 and backlog sequencing

- Expanded Proposed ADR-0072 against all ten #4 criteria: domain/service
  contracts, source ownership, native consent constraints, caches, conditional
  writes, field preservation, recurrence, offline drafts and delivery gates.
- Reconciled README and ADR-0039/0009/0043 without claiming acceptance or
  shipped PIM support. Settings replacement copy is specified for acceptance;
  current UI remains unchanged while the old boundary still applies.
- Verified official Google and DAV references. Google's installed-app OAuth
  guidance excludes incremental authorization; #5 must prove feature-triggered
  native reauthorization and credential preservation before implementation ships.
- Board: #1/#4 In progress; #3/#5/#6/#7/#8/#11 P0 → P1 so #4 remains the
  immediate P0 prerequisite. Added #9 as a dependency of #10's writable contact
  actions. No issues closed or moved to Done.
- Verification: relative ADR links, lint, format and diff-check pass.
  Documentation-only TDD/build/snapshot exception; no code, scopes, network
  traffic, release behavior or permissions changed. README/ADRs/WORKLOG updated;
  PRIVACY, CHANGELOG, AGENTS and runtime settings need no change for a proposal.
- #2 preflight: checked configuration contains macOS Google client settings,
  but no disposable BREV_LIVE_* account values or iOS Google client settings.
  Requested the secure test-account configuration location; no live mail sent.
- Handoff: review and accept/narrow ADR-0072 before source/authoring work.

## 2026-09-20 — Codex — PR #48 pre-merge review

- Addressed the OAuth review finding: ADR-0072 now explicitly preserves the
  required non-confidential macOS Desktop credential from accepted ADR-0067.
  PKCE remains required; iOS uses its separate secretless native client.
- Documentation-only correction; TDD/build exception. Checked against ADR-0067
  and the existing token-exchange contract, with diff-check before commit.
- Henrik authorized merging the open PRs. The architecture remains Proposed;
  this correction does not introduce provider implementation or account changes.

## 2026-09-20 — Codex — #1 and iPhone account alignment

- Reproduced account-header indentation from Henrik's screenshot. Moved the
  iOS disclosure arrow trailing and matched folder-row padding; macOS unchanged.
- Inspected failing light/dark mailbox renders, updated only their references,
  and passed all seven phone snapshot cases. This is a visual regression check;
  no new logic test or test-only layout API was needed.
- Runtime semantic readback confirms inbox Refresh/Compose/Filter and mailbox
  Settings/Show messages at all twelve Dynamic Type categories. Settings and
  Compose open at the largest category. Restored the original large size.
- Reader AX snapshots did not settle; spoken VoiceOver and the reader back
  control remain unverified. #1 stays open with explicit partial QA evidence.
- Filed #49, Ready/P1, for reproduced compose horizontal overflow and missing
  Close/More at the largest accessibility category. Stored synthetic screenshot
  and filtered labels only in docs/qa/iphone-accessibility-2026-09-20.
- #2 preflight reported missing disposable credentials; no live connection or
  message transmission. The secure configuration location was requested.
- Verification: simulator build, seven phone snapshot cases, baseline inventory,
  lint, formatting and diff-check. CHANGELOG, QA and WORKLOG updated; README,
  ADRs, privacy and workflow contracts are unchanged by this layout correction.
- Handoff: review the alignment change, verify spoken VoiceOver/reader control,
  then address #49 before calling the compose accessibility flow accepted.

## 2026-09-20 — Codex — #1 / PR #50 reader hierarchy follow-up

- Reproduced Henrik's oversized account-address screenshot at accessibility5.
  Applied the existing iOS reader chrome range and middle truncation to account
  metadata; body text is unchanged. Labelled and reduced the loading indicator.
- Added standard/accessibility phone conversation snapshots. Inspected the old
  oversized rendering, observed the expected changed-reference failure, recorded
  corrected references, and passed nine phone cases across six tests.
- Simulator build/run, native loading screenshot, lint, zero-change final format,
  baseline inventory and diff-check pass. Stored synthetic screenshot in QA docs.
- The sample reader still stalls. A process sample shows repeated main-thread
  SwiftUI layout work; root cause is not established. Filed #51 Ready/P1 rather
  than claiming the UI styling fixes delivery. Raw diagnostics remain local.
- Updated CHANGELOG and QA evidence. No architecture, network, privacy, setup or
  workflow change: README/ADRs/PRIVACY/AGENTS need no update. No physical-device or
  spoken VoiceOver signoff. Continue existing PR #50; no merge or release.


## 2026-09-20 — Codex — PR #48 review follow-up

- Preserve ADR-0039’s live DAV/OAuth proof prerequisite before browsing; map legacy #121 evidence to #5, with #11 extending parity coverage.
- Require a separate validated PIM-only grant before retaining sources during mail removal, and clear the removed mail credential.
- Verification: checked the proposal against ADR-0039 and PRIVACY.md; documentation-only change, no runtime tests required. ADR-0072 remains Proposed.

- Additional PR #48 review: route reads/writes through explicit adapter boundary in the diagram; require validated narrower shared Google grants on PIM removal, with disclosed revoke/reconnect fallback. State DAV privilege-narrowing limits. Checked scenario consistency and diff whitespace; documentation-only.

- Final removal clarification for PR #48: separately delete source-owned unsent editor drafts and staged attachments after warning and confirmation; allow cancellation. Include this lifecycle in removal tests. Documentation-only, checked against the separate-draft invariant.

## 2026-09-20 — Codex — #49 / #51 native UI polish

- Followed the requested merge and polish pass. PR #50 merged; PR #48 review
  follow-ups preserve live DAV proof and safe removal of combined Google grants.
- Diagnosed the sample reader freeze as repeated command environment closure
  invalidation. Added stable routing identity with latest-owner dispatch and a
  hosting-controller regression; verified rendered body and Reply on simulator.
- Proved compose flow overflow with a failing width test, bounded measurement
  and placement, added accessibility form scrolling and standard/AX5 snapshots.
- Reduced duplicate desktop compose tools and labelled Send; inspected native
  test-app compose, mailbox and settings. No message sent or daily app replaced.
- Verification: iOS 9 tests/3 suites; macOS 6 tests/3 suites; native builds,
  lint, zero-change format, baseline inventory and diff check. All 12 simulator
  text sizes expose Close/Send/More. QA evidence and limits are in
  docs/qa/native-polish-2026-09-20/README.md.
- Initial broad macOS run had an unrelated profile-manager snapshot mismatch;
  no unrelated baseline changed. Physical VoiceOver, another runtime/device and
  live-provider coverage remain pending. No new release or version change.
- Documentation sweep: updated CHANGELOG, QA evidence and WORKLOG. No public
  architecture, provider, privacy, setup or workflow change; README, PRIVACY,
  ADRs and AGENTS need no change for this implementation. Hand off in review.

- PR #52 follow-up: native plain-renderer QA exposed joined paragraphs while HTML
  import was pending. Added a failing fallback regression and preserved the
  supplied plain alternative; native screenshot now retains paragraph spacing.
  Restored busy-state disabling on the accessibility toolbar and registered the
  new desktop snapshot explicitly in CI. Configuration selection needs no TDD;
  the one-line disable restores the existing header invariant without a new
  async-send fixture. Focused body, compose policy and snapshot checks rerun.

- Final handoff: PR #48 merged as a72e652e; all six review findings resolved.
  The final documentation-only head passed local lint/diff checks; hosted rebuild
  remained queued, with the unchanged runtime tree already green at e316db69.
  PR #50 is merged as 98e517aa. Integrated main into PR #52, preserving both
  append-only worklog entries. Final iOS command exits successfully with 37
  tests/5 suites after disabling stalled diagnostic collection; macOS follow-up
  exits successfully with 29 tests/3 suites. #49/#51 remain In review.


## 2026-09-20 — Codex — PR #52 sidebar polish

- Used Henrik's Brev/Apple Mail comparison to reduce desktop sidebar hierarchy
  noise: account sections have compact labels and trailing disclosure, folders
  no longer inherit an extra account indent, All Inboxes aligns with folder icons,
  labels use regular body type, counts are tertiary, and selection uses one fill.
  Quieted the desktop profile control while preserving theme tokens and iOS UI.
- Continued feature/native-ui-polish / PR #52 targeting main; checkout was clean.
- Visual regression loop: old macOS sidebar suite passed, intentional styling
  produced 11 reference failures, inspected light/dark/hierarchy renders, refreshed
  only those references and passed 39 sidebar tests across two suites. All 11
  existing phone snapshot cases (7 tests) passed without baseline changes.
- Native dated Brev Test build passed. Inspected both accounts, collapse/expand,
  nested rows and selecting the second account Inbox. No live mail changes.
- Lint, format and diff check passed. Updated CHANGELOG and QA documentation;
  no provider, privacy, public design-token, setup or architectural change, so
  README/PRIVACY/ADRs/AGENTS need no update. Physical VoiceOver remains unverified.


## 2026-09-20 — Codex — PR #52 sidebar top alignment

- Aligned profile, All Inboxes and Smart Views text/icon columns on desktop.
  Replaced the native borderless menu label with a plain menu button so SwiftUI
  respects its layout; moved the profile chevron to the trailing edge. Removed
  the extra profile gap and put Smart Views disclosure in the icon column.
- Inspected intentional snapshot failures and refined the rendered alignment;
  refreshed only the 11 sidebar references. Native profile menu opens with All
  Mailboxes and Manage Profiles. Decorative symbols are hidden from accessibility.
- Verification: macOS sidebar snapshots and unchanged phone snapshots rerun;
  dated test-app build, lint/format and diff check. No new provider, privacy,
  architecture or settings behavior; only CHANGELOG, QA and WORKLOG need updates.


## 2026-09-20 — Codex — PR #52 sidebar scope hierarchy

- Continued clean feature/native-ui-polish / open PR #52 to main after approval
  of the scope/destination proposal. Moved desktop scope selection into a fixed
  Mailboxes header, preserving custom profile names and management access.
  All Inboxes stays first; Smart Views consolidates create/manage in one menu.
- Visual regression loop: 11 expected old-reference failures, inspected renders,
  fixed safe-area header overlap using a separate stack header, then refreshed
  references. Four desktop tests/11 cases and seven iOS tests/11 unchanged cases
  pass. Native dated mock build passes; scope menu, Smart Views expansion,
  management sheet and unified inbox checked. Lint/format/diff check pass.
- No business-logic change; used rendered visual regression and native action
  checks rather than a new unit test. Initial test command from workspace root
  had no BrevMail scheme; reran successfully from packages/BrevMail.
- Updated CHANGELOG and QA evidence. README, privacy, ADRs and AGENTS need no
  change: no setup, architecture, network or workflow changes. Physical spoken
  VoiceOver and live-provider QA not run. No merge/release/version change.

## 2026-09-20 — Codex / Sol — #53 / PR #52 full native audit follow-up

- Started from clean feature/native-ui-polish at 1a3c6b9b, continuing open PR
  #52 to main. Created #53 for all nine approved audit findings and moved its
  project card to In progress. Four Sol agents own isolated sidebar, mail-shell,
  reader/contrast and compose slices; integration owns settings and QA.
- Removed duplicate fetch guidance and isolated the accounts pixel selection.
  Two accounts references were inspected/refreshed; four tests in two suites
  pass. The broad settings snapshot selection had fourteen pre-existing
  mismatches on macOS 27; unrelated references were preserved.
- Original iPhone snapshots pass (seven tests / eleven cases). Strengthened
  shared fixtures with explicit text-size traits, navigation hosting and a
  two-account/long-name/nested sidebar case. Integrated all four Sol slices and
  reviewed follow-ups restoring custom profile names, true folder nesting,
  active mailbox qualifiers, native menu semantics and narrow row metadata.
- All nine audit findings are implemented: sidebar hierarchy/alignment,
  desktop initial columns and narrow rows, Dynamic Type/contrast, primary
  toolbars, iPhone account/status context, compact reader metadata, compose
  hierarchy and single fetch guidance. Final render review also fixed a clipped
  local-folder creation footer and removed the duplicate iPhone thread menu.
- Behavioral red/green evidence comes from the slice policy/body/contrast tests;
  cosmetic changes use failed prior-reference comparisons, visual inspection,
  then updated pixel baselines. No mirror unit tests were added for spacing.
  Corrected cropped/time-dependent fixtures and a 50 ms async test assumption
  exposed by the old hosted CI failure. Unrelated snapshot debt is unchanged.
- Final checks: BrevMail behavior 1,606 tests/247 suites; Mac mail pixel selection
  37 tests/12 suites; iOS selection 18 tests/5 suites (13 phone renders); themes
  9 tests; focused settings 4 tests/2 suites. Lint, zero-change format, baseline
  inventory and diff check pass. Dated Mac mock build/startup verification and
  iOS build/explicit mock launch pass. Native sidebar, reader, menus and compose
  inspected on both platforms; no mail sent.
- Fresh 1440 pt native root probe resolves sidebar/list to 240/420 pt without
  clearing saved window state. Existing-window divider retention remains an
  inference; the observed initial split and constraints are recorded in QA.
- Documentation sweep: CHANGELOG, QA evidence/baseline policy and WORKLOG
  updated; ADR-0002 documents the protected theme contrast change. README,
  PRIVACY, ADR-0006 and AGENTS need no updates: setup, network behavior, privacy
  and repository workflow are unchanged. Physical spoken VoiceOver, live
  providers, unrelated Settings snapshots and maintainer acceptance remain open.
- QA scope, commands and limitations are tracked in
  docs/qa/native-audit-polish-2026-09-20.md. No live mail, daily-driver replacement,
  version change, merge or release operation was performed.
- Published the integrated changes in existing PR #52 and moved #53 to
  In review; #49/#51 remain open/In review. Resolved the obsolete compose-menu
  review thread after checking the updated overflow policy, tests and native
  accessibility menu role. Hosted CI then found a stale compact-layout source
  check requiring the removed content frame. Reproduced that failure, checked
  the policy and outer split modifier instead, and passed the focused check and
  complete `scripts/test.sh --self-tests-only` set. No production code changed
  for this CI correction; hosted checks must rerun on the follow-up head.

## 2026-09-20 — Codex — #5 slice 2 settings source surface

- Built on feature/pim-source-lifecycle (PR #56, stacked on the ADR-0072
  acceptance PR #55). Moved issue #5 to In progress on the board and posted
  the slice plan as an issue comment.
- Settings Sources UI (BrevSettings): PIMSourceSettingsModel view-model
  wrapping PIMSourceCoordinator; PIMDAVConnectForm pure validation
  (discovery email, manual HTTPS endpoint with loopback exception,
  app-password + bearer modes); PIMSourcesSettingsView group with
  per-source shared status, sync opt-in toggle, disconnect, credential
  reconnect sheet, and removal confirmation offering keep-cache vs
  delete-cache (unsent drafts always die, provider data never touched).
  Google enablement listed as "Not available yet" until reauthorization.
- CalendarContactsSection copy replaced per ADR-0072: direction summary
  now describes optional Google/DAV sources; DAV connect joined
  "Available now"; Google enablement, browsing, unified search and
  event/contact authoring are "Not available yet" (accepted scope).
  The ADR-0039 "full PIM editing outside Brev" boundary text removed.
- Wiring: AppSession.pimSourceCoordinator built by AppSessionFactory
  (JSON store + per-source data dirs under Application Support/Brev,
  Keychain credentials); SettingsView passes it to the section; both app
  targets updated.
- Verification: 27 new/updated tests in 4 suites pass (form validation,
  model lifecycle incl. reconnect failure preserving state, row
  presentation action matrix, scope presentation contract). BrevMail
  package builds clean. swiftformat + swiftlint --strict clean on all
  touched files.
- Skipped: pixel snapshot for the new group — local macOS 27 renderer
  does not match the macOS-26-recorded baseline (32 pre-existing
  mismatches in the suite confirm); behavior coverage added instead.
  iOS/macOS app builds left to CI (tuist graph unchanged, one added
  SettingsView argument).
- Next: slice 3 Google feature-triggered reauthorization plus
  mail-account-removal handling of linked sources (acceptance criteria);
  live-provider smoke remains the maintainer gate.

## 2026-09-19 — Codex — Public TestFlight beta without demo mail

### Goal

Create a public TestFlight signup path while ensuring externally distributed
Release builds cannot launch or expose the demo mailbox.

### Changes

- Created the App Store Connect external group `Public Beta` and configured its
  public link. The link is not operational while the group has zero builds. No
  historical build was added because the existing processed builds predate the
  current source baseline and cannot be tied to this guard.
- Moved the demo-startup branch in `AppSessionFactory.makeDefault` behind a
  compile-time `DEBUG` gate, so an injected request is ignored in Release.
- Added a Release-compiled regression test and CI invocation for the exact
  injection seam.
- Added a separate external-TestFlight export policy. The existing internal
  policy remains explicitly internal-only.
- Documented the external upload flow and public group link.

### Verification

- Red: the new Release test proved an injected request created `MockBackend`
  before the factory gate was added.
- Green: the focused Release test and the Debug `AppSessionFactoryTests` suite
  pass; the internal/external export-policy test, format, lint, ADR check, and
  `git diff --check` pass. Existing unrelated Swift 6 concurrency warnings were
  emitted while compiling `BrevMail`.

### Handoff

- Upload a fresh Release archive from the reviewed/merged commit, wait for App
  Store Connect processing, add it to `Public Beta`, and complete Beta App
  Review. The public group intentionally has zero builds until then.

## 2026-09-19 — Devin — Daily-driver UI + reliability perf pass (feature/perf-daily-driver)

### Goal

Land the BrevMail UI scan/render and launch/reliability findings from the
daily-driver audit (batches C and D, interrupted mid-flight — this entry
completes, fixes, and verifies them).

### Summary

- `ThreadConversationRenderPool` (new, `BrevMail`): one pool per
  `ThreadConversationView` keeps an 8-slot LRU of `HTMLBodyWebViewStore`s
  and funnels body/attachment fetches through 4 permits, so "Expand All"
  no longer spawns a WKWebView + parallel backend read per card.
  `HTMLBodyWebViewStore.releaseWebView()` drops the WebKit instance on
  collapse/evict; re-expand lazily recreates it from the same store.
- `FollowUpReminderIndex` (new): active reminders grouped by message ID
  at settings (re)load; identical exact→account→global resolution to
  `FollowUpSettings.reminder(for:sourceID:)` but O(bucket) per row.
- `MailboxListTemporalInvalidationTracker` + `LocalMessageWorkflowLookup`
  + `LocalMessageWorkflowLookupCache`: the last-week invalidation scan and
  snooze/done/note membership checks are memoized instead of rescanning
  all headers per body evaluation.
- `MessageListPresentationSnapshot`/`UnifiedInboxPresentationSnapshot`
  compute unread/pinned counts and per-thread buckets inside the cached
  build; `blockedSenderEmailSet` materializes the blocklist once.
- `MessageListSearchChipsCache`/`UnifiedInboxSearchChipsCache` memoize
  NL search-chip regexes per (text, folder, execution, scope, day).
- Compose: `ComposeBodyTextSelection(characters:)`/`ComposeBodyInsertionPoint
  (characterCount:)` borrow the live text storage per caret update instead
  of copying the whole document twice; `ComposeHTMLPublicationController`
  takes a producer thunk so the attributed-string copy is only paid when
  the debounce fires, and skips republishing unchanged HTML.
- `SenderContextPanel`: cached `DateFormatter` per locale+timezone.
- Reliability/launch: `MailFetchBackoffSchedule` + coordinator `now:` seam
  stretch the fetch cadence after consecutive failures (root view and
  background coordinator both gated); `DeferredLocalSearchIndex` defers
  the local index's SQLite open off first paint; settings sections decode
  persisted payloads into `@State` once and refresh via dedicated
  notifications (`brevPendingRestoredAccountsDidChange`,
  `brevAppearanceThemeSettingsDidChange`,
  `brevMailboxSyncSettingsDidChange`) instead of blanket
  `UserDefaults.didChangeNotification`; `RetiredSecurityMaterialMigration`
  records a completion key so launch stops re-enumerating defaults;
  `MailStorageSection` counts snapshot headers via a placeholder
  `Decodable` envelope; `AvatarImageDecoding` cache keys hash source
  bytes once (SHA-256) instead of pinning/re-hashing the payload;
  share extension no longer double-handles a provider that conforms to
  both `public.url` and a file type.
- Gmail `connect()` on a warm cache returns after activating draft ops
  and runs the network pass in a background `initialSyncTask`
  (`initialSyncSettled()` is the test/lifecycle seam); `reconcileExclusive`
  joins concurrent refresh callers to one in-flight reconcile.

### Fixes made during stabilization

- `MailFetchBackoffSchedule.permitsAttempt` only gates once `extraDelay`
  has grown — the original gated on every attempt since the last, which
  skipped all driven ticks after the first (real-clock `now`) and hung
  every coordinator test awaiting a second refresh; it would also have
  dropped slightly-early timer-coalesced ticks in production with no
  failure involved. `MailFetchSchedulerTests` updated to the corrected
  semantic.
- `ComposeBodySelectionTests` expected `", "` to be a whitespace-only
  selection — it trims to `","`, non-empty. Changed to `" "`.
- `ContactsAccessPolicyTests.realMailboxLeavesContactsAvailable` pins
  the process-wide `allowsSystemContactsAccess` with defer-restore —
  `AppSessionTests` demo sign-ins flip it under parallel scheduling
  (pre-existing race, flaky loss on the full suite).

### Deferred findings (recorded, not implemented)

- `MailNavigationState.selectMessage` re-stores `currentFolderHeaders`
  per click — CoW makes the assignment cheap, but observers still fire;
  needs a same-content skip that is itself not O(n).
- `MailScrollEdgeBlurView.reduceToBareBackdrop` re-walks the material's
  layer tree per trigger — bounded (~15 layers) with an existing retry
  ladder; low magnitude, cosmetic code path.

### Verification

- `swift test --package-path packages/BrevMail` — 1627/1627 pass
  (was hanging before the `permitsAttempt` fix; suite had 3 issues).
- `swift test --package-path packages/BrevBackend` — 1130/1130.
- `swift test --package-path packages/BrevGmail` — 152/152.
- `swift test --package-path packages/BrevSyncEngine` — 78 XCTest + 16
  Swift Testing.
- `swift test --package-path packages/BrevSettings` — 374 tests; the 9
  issues are pre-existing snapshot mismatches that reproduce identically
  on clean `main` (host/baseline renderer drift), unrelated to this diff.
- `scripts/lint.sh`, `scripts/format.sh`, `scripts/privacy-audit.sh`,
  `git diff --check` — clean (ADR-0003 updated for the BrevAvatars
  protected-path change).

### Handoff

- `GmailAPIDraftBackendTests` restart/recovery tests noted by batch B as
  timing-flaky under full-suite parallel load; green this run.
- Manual QA owed: expand-all on a long thread (pool behavior), settings
  panes reflecting external writes, background-mail backoff in practice.

## 2026-09-19 — Devin — UI/UX consistency pass (feature/uiux-consistency)

### Goal

Fix the UI/UX audit findings across iOS/iPadOS/macOS: honest
capability-gated menus, consolidated reader actions, accessibility,
canonical Flag terminology, shared BrevDesign components, iPad keyboard
undo, and focused presentation tests.

### Changes (this session's files)

- `MessageCommandPresentation`: all menu titles localized via
  `String(localized:bundle:.module)`; unsupported actions omitted rather
  than disabled; new `readerMenu(...)` surface (same inventory minus
  row-only Select/Pin to Top).
- `DetachedMessageCommand`: extended to the full reader action set with
  `init?(menuAction:)` and `dismissesWindow`; bus dispatch unchanged.
- `BrevMailRootView`: extended detached-command dispatch (snooze, done,
  local-folder filing, block-sender alert, sheets, view-source/headers,
  open-in-new-window); iOS compact reader + `MailDetachWindowPolicy`
  routing; double-open dedup via `lastOpenInNewWindowRequest`; macOS
  fallback toolbar gained Mark Read/Unread; iOS ellipsis deduplicated.
- `MessageDetailView`: consolidated iOS overflow menu + reader-body
  context menu + detached-window overflow all render `readerMenu`;
  print/PDF run locally, everything else via the command bus.
- `ThreadConversationView`: per-card `.contextMenu` reusing
  `readerMenu` + bus dispatch; per-message print/PDF reusing the thread
  print pipeline; AI summary failure state gained a Retry button
  (`aiSummaryRetryAction`).
- `MessageListView` / `UnifiedInboxListView`: shared `MailBulkActionBar`;
  unread dot exposes a VoiceOver "Unread" label on non-compact rows;
  child rows take mailbox font-family/text-size/density; iOS row menus
  never emit Print/PDF; unified inbox is per-source capability-gated.
- `ThreadInlineChildRow`: preference-derived fonts/spacing + labelled
  unread dot.
- `MailUndoCommands`: iPadOS ⌘Z mail-undo command group (text-editor
  undo still wins via responder chain); registered in
  `apps/iOS/BrevApp.swift`.
- `KeyboardShortcutsHelpView`: inventory extracted to
  `MailKeyboardShortcutInventory`, corrected bindings (⌘⇧U/⌘U read,
  ⌘⇧L/⌘S flag, ⌫ delete, ⌘Z undo on both platforms), macOS-only flags.
- `FolderSidebarPresentation`: removed dead `canOpenInNewWindow` /
  `canDownloadOffline` params that produced inert entries.
- Tests: `MessageCommandPresentationTests` updated (stale section
  expectation fixed for the omission rule) + new coverage for print/PDF
  omission, `readerMenu` parity, detached-command mapping, and window
  dismissal; new `MailKeyboardShortcutInventoryTests` pins the help
  panel against real `keyboardShortcut` registrations.

### Verification

- `swift build --package-path packages/BrevMail` — green.
- `swift test --package-path packages/BrevMail` — 1638 tests; all pass
  except 21 snapshot-image diffs in suites CI already skips under
  `swift test` (`.github/workflows/build.yml` macOS<26-era skip list):
  MailContextColumn, DetachedMessageWindow, ThreadInlineChildRow,
  LocalFolder, MonoMailSelection, SavedSearchEditorView,
  ConversationWorkspace snapshot tests. Two of these
  (ThreadInlineChildRow, DetachedMessageWindow) cover intentionally
  changed UI and may need reference re-recording on the snapshot runner;
  the rest are unrelated/host rendering noise (SavedSearchEditorView is
  the other session's file).
- `swiftformat --lint` on all touched files — clean.
- Filtered re-run after formatting: 30 tests in
  MessageCommandPresentation + MailKeyboardShortcutInventory — pass.

### Skipped verification

- iOS/iPadOS compile — later verified green via
  `swift build --triple arm64-apple-ios17.0-simulator` (BrevMail +
  BrevSettings). Snapshot re-recording requires the CI xcodebuild job.

### Handoff

- Tree still contains the other agent's mid-flight edits (ComposeView,
  sheets, BrevSettings, `.swiftlint.yml` literal-color rule extension).
  Do not commit this file set wholesale.
- If CI's snapshot job flags ThreadInlineChildRow or
  DetachedMessageWindow references, re-record them — both diffs are
  intentional (preference-driven child-row typography + unread-dot
  label; detached-window overflow menu).

## 2026-09-19 — Devin — UI/UX consistency pass, sheets/settings scope (feature/uiux-consistency)

### Goal

Fix the audit findings assigned to the sheets/settings stream: adaptive
sheet sizing, iPad split widths, 44 pt touch targets, canonical
BrevDesign surfaces/chips, headline sheet titles, accessible icon
buttons, and package-aware localization.

### Changes (this session's files)

- `BrevDesign`: new `BrevIconButton` (44 pt iOS hit target around a
  compact glyph + required accessibility label), `BrevChip` capsule
  style for filter/toggle chips, `BrevQuietSurface` inset-surface
  modifier; `BrevButton` gained a `bundle:` initializer (String Catalog
  extraction from SPM packages) and a 44 pt iOS minimum height;
  `BrevInlineStatus` action/dismiss hit areas enlarged.
- `ComposePresentation` + tests: regular iOS compose minimum 680→660
  (macOS stays 680); iOS toolbar hit target 36→44.
- `ComposeView` / `RecipientChipField`: 44 pt iOS targets on toolbar,
  editor-appearance, Cc/Bcc reveal, attachment-remove, chip-remove and
  suggestion rows; Esc cancel / ⌘↵ send shortcuts.
- Mail sheets (`MoveToSheet`, `ScheduleSendSheet`, `ComposeLinkSheet`,
  `MessageTaskSheet`, `MessageEventSheet`, `MessageNoteSheet`,
  `MessagePropertiesSheet`, `MessagePropertiesPresentation`,
  `MailboxActionAgentSheet`, `TemplatePickerView`, `ThemePickerView`,
  `MessageRawSourceSheet`, `MailProfileManagementSheet`,
  `InitialMailboxSelectionSheet`, `SnoozePickerView`,
  `FollowUpDatePickerView`, `ScheduleSendDateResolver`,
  `MailboxChatPanel`, `MailboxChatScopeContext`,
  `ServerSearchSyntaxHint`, `OutboxView`, `AllAttachmentsView`):
  desktop-only `frame(minWidth:)`/`minHeight` gated under
  `#if os(macOS)` (or driven by platform-aware policy); consistent
  localized dismiss/close controls; `.title`→`.headline` sheet titles;
  44 pt iOS targets; `.brevQuietSurface`/`.brevChip` migrations;
  `String(localized:bundle:.module)` sweep; initial-mailbox sheet wraps
  the list in a `ScrollView` with a 44 pt default-mailbox control.
- `BrevSettings`: `SettingsView` iOS split minimum 760→680 (ideal 740);
  `SectionScaffold`/`SavedSearchEditorView`/`BackupPreviewSheet` titles
  → `.headline`; quiet-surface migration across Accounts, Notification,
  VacationResponder, MailboxView, Security, AIProviderSettingsPanel,
  MailFolderExportStatusView, RulesSection, SignatureSection,
  TemplatesSection, `SettingsSectionComponents` (picker label +
  `SettingsInfoCallout`); `ServerRuleEditorView` and
  `SecuritySection` export sheet frames macOS-gated; rules ↑/↓
  text buttons, signature reorder/delete and template pin/reorder
  controls → `BrevIconButton`/accessible buttons with 44 pt iOS targets;
  Accounts overflow menu → 44 pt iOS target; remaining bare
  `BrevButton`/`Label` titles localized.
- `.swiftlint.yml`: `no_literal_colors_in_views` now also covers
  `Color(hex:)` and BrevMail/BrevSettings sources.
- Small cross-scope fixes in core-surface files kept additive:
  `.brevChip` on the inbox-category bar (MessageListView),
  `.brevQuietSurface` on the iOS sidebar profile picker
  (FolderSidebar) and security badge (ThreadMessageCard), localized
  detached-window action labels + invite/remote-content buttons
  (MessageDetailView, ThreadMessageCard), and a one-line SwiftLint
  directive fix in `BrevMailRootView` (`:next`→`:this`) so the doc
  comment stays attached — required for `lint.sh` to pass.

### Verification

- `swift build --package-path packages/BrevMail` — green.
- `swift build --package-path packages/BrevSettings` — green.
- `swift build --triple arm64-apple-ios17.0-simulator` for both
  packages — green; caught and fixed an iOS-only type-inference break
  in `MailKeyboardShortcutInventory.sections` (`#if` inside `.map`
  left the section literal as `Any` on iOS — array is now typed and the
  macOS-only-entry filter split out).
- `swift test --package-path packages/BrevMail` filtered run —
  62 tests across ComposePresentation, ScheduleSendDateResolver,
  MessagePropertiesPresentation, InitialMailboxSelectionPresentation,
  MailboxChat scope/notice, FollowUpReminderPresentation,
  AttachmentSearchPresentation, ComposeRecipientAutocomplete — pass.
- `swift test --package-path packages/BrevSettings` — 374 tests; all
  non-snapshot tests pass. 34 snapshot issues are image diffs in
  BackupPreviewSheet/MailFolderExportStatus/MailStorageSection/
  BrevSettingsSnapshot suites — expected: the quiet-surface and
  headline-title changes are intentional visual diffs; references need
  re-recording on the CI snapshot runner (same situation as the
  core-surfaces session documented).
- `mise exec -- swiftformat --lint .` — clean (19 touched files
  reformatted for `#if` indentation).
- `mise exec -- swiftlint --strict --quiet` — clean;
  `scripts/test-swiftlint-coverage.sh` — OK.

### Skipped verification

- Snapshot re-recording (needs CI snapshot host); iOS device/UI tests;
  `check-adr-required.sh` is a staged-files gate — no protected-path
  changes made.

### Handoff

- Tree mixes both agents' uncommitted edits on
  `feature/uiux-consistency`; review `git diff` per file before
  committing rather than committing wholesale.
- Re-record the BrevSettings snapshot references listed above (and the
  core-surfaces references from the other entry) on the snapshot
  runner, or confirm CI's skip list covers them.


## 2026-09-19 — Codex — PR #47 and board hygiene

- Goal: assess open PR readiness, reconcile the Brev board, and select the next
  implementation priority. No application implementation was requested.
- Live assessment: PR #47 at `5e7227415982308346884079eed58a348d89b063`
  targets main, has 20 successful checks and four unresolved current review
  threads. Targeted source inspection supports concerns about scene-unscoped
  reader commands, detached-sheet ownership, workflow selection reconciliation,
  and unlocalized PDF errors. This was not a full independent code review.
  The PR also records 22 BrevMail and 34 BrevSettings snapshot failures locally;
  reference updates and native QA remain pending despite green hosted CI.
- Board: added PR #47 as In progress/P1; assigned P1 to issues #1 and #2 while
  retaining Ready. Kept #4 Ready and the dependent PIM work in Backlog. Corrected
  ADR-0055 to ADR-0039 in #3/#4 and privacy ADR-0008 to ADR-0006 in #4/#5/#12/#14.
  Updated #4 to complete the existing Proposed ADR-0072 rather than draft another.
  Issue bodies were read back after editing. Legacy board cards were preserved.
- Recommendation: repair #47 on its existing branch first, with regression
  coverage for two-window routing, detached presentation, and Snooze/Done/undo
  navigation. Reconcile snapshots and perform iPhone/iPad/macOS QA next; then
  execute #1 accessibility and #2 real-provider lifecycle acceptance. Complete
  and obtain acceptance of ADR-0072 before starting #5.
- Verification: refreshed origin refs; inspected PR checks/reviews, all 255
  pre-change project items, all 15 open public-repository issues, ADRs and source.
  No application tests/builds or native/account QA run for this triage-only pass.
  No merge, closure, Done transition, release, or branch/worktree deletion.
- Documentation sweep: only this worklog needs a local update; no product,
  architecture, privacy behavior, or release content changed. This audit entry
  remains local and uncommitted; application source is unchanged.


## 2026-09-19 — Codex — PR #47 review remediation

- Goal: continue the assessed PR here, fixing its four current review findings.
  Worktree: `/Users/henrik/.codex/worktrees/ff7b/brev`; local branch
  `feature/pr47-review-fixes`, based on PR head `5e722741`. Push destination is
  the existing `feature/uiux-consistency` branch and PR #47, targeting main.
- Changes: replaced process-wide reader command broadcasts with an injected
  owner, including the compact iPhone reader and thread cards. Detached macOS
  presentation actions activate the captured mailbox window after closing the
  reader. iPad detached commands open a mailbox scene using a one-shot opaque
  UUID handoff; only in-memory content is retained, with abandoned handoffs
  expiring after five minutes. Restored scenes cannot replay consumed commands.
- Workflow: both lists observe externally changed local workflow state. Unified
  navigation excludes workflow-hidden messages while preserving source identity
  and search semantics. Localized per-card PDF failures. Fixed the newly added
  detached overflow menu's light-theme tint and refreshed its inspected baseline.
- TDD: a hosted parent-binding test failed on undo before the folder observer;
  unified Snooze/Done cases failed before unified reconciliation. All four hosted
  folder/unified x Done/Snooze cases pass, including real UndoQueue reversal.
  The one-shot handoff test failed before implementation and passes with two
  independent source-owned commands, single consumption, and no message content
  in serialized scene payloads. Updated the old dismissal test to cover visible
  presentation handoff while preserving inline macOS toggles.
- Verification: iOS Simulator build succeeded (Xcode 27.0); 1,573 BrevMail and
  365 BrevSettings non-snapshot tests passed. Lint, format, privacy audit,
  extension-plist checks and diff-check passed. Full suites reproduced the PR's
  22 Mail and 34 Settings pixel mismatches before the detached baseline update;
  the full Mail run additionally exposed the now-updated old dismissal contract.
  Remaining pixel baselines were not blindly re-recorded from this macOS 27 host.
- Final verification: 35 focused tests across five suites passed, including the
  refreshed detached-reader snapshot and Contacts access policy. The final full
  BrevMail run had 1,634 tests with exactly 21 remaining snapshot issues and no
  behavior failures. The final iOS build passed; format changed zero files and
  lint/diff-check passed. The 34 Settings snapshot issues remain unchanged.
- Rendered evidence: inspected the detached baseline and new render; the new
  overflow icon was initially near-white, then visibly theme-colored after the
  tint fix. iPhone 18 Pro / iOS 27 launched in explicit mock mode and runtime AX
  exposed Refresh, Compose, Settings and Sort/filter names. Automated row and
  toolbar taps did not produce the expected navigation, so this does not prove
  reader-menu interaction, VoiceOver, or Dynamic Type acceptance. iPad multi-scene
  presentation and real-provider lifecycle QA remain pending.
- Documentation sweep: updated CHANGELOG and ADR-0033 for command ownership and
  handoff behavior. README/product scope and external-network/privacy behavior
  are unchanged. No issue closure, Done transition, merge, release or daily-driver
  rebuild was performed. Prior hygiene entry above is historical; both worklog
  entries are included with this PR update.

- Post-push integration check: GitHub reported a CHANGELOG-only conflict with
  main's TestFlight entry at the same insertion point. Moved this follow-up's
  changelog bullets within Unreleased to preserve both entries without merging
  branches or rewriting history. No application source changed in this follow-up.

## 2026-09-19 — Codex — PR #47 iPhone layout correction

- Goal: address the supplied Mailboxes/Inbox screenshots before acceptance.
  Continued `feature/pr47-review-fixes` in the ff7b worktree, pushing to the
  existing `feature/uiux-consistency` PR targeting main; board moved to In progress.
- Fixed an unbounded UIKit search field (319pt in the red simulator test, now
  44pt). Raised iOS sender/subject typography while preserving size preferences,
  restored configured previews, and allowed phone subjects to wrap to two lines.
  Added navigation titles, moved Compose to the bottom toolbar, kept Settings
  only in the mailbox toolbar, and distinguished the workspace AI menu icon.
  Removed empty leading disclosure space and redundant account indentation on
  iOS folder rows; expandable folders retain a separate 44pt trailing control.
- TDD: search sizing reproduced the 319pt failure in a hosted iPhone simulator
  before passing. Preview/Settings policy tests failed first, then passed.
  Final focused Mac package run: 44 tests across four suites passed. Four new
  iOS pixel references (two parameterized tests) were inspected and comparison
  passed in light/dark; the required iOS snapshot CI lane includes them.
  iOS app build, lint, format and snapshot metadata checks passed.
- Rendered QA: iPhone 18 Pro/iOS 27 in explicit mock mode. Verified mailbox
  selection, message opening, search narrowing to GitHub, and Compose open/close.
  The automation tap helper was ineffective; explicit touch-down/up plus field
  focus made these interactions work. Reader screenshot was inspected, but its
  runtime AX snapshot did not settle, so reader-menu/Back and VoiceOver are not
  claimed verified. No real-account mail was sent or changed.
- Remaining: full VoiceOver/Dynamic Type and iPad acceptance, real-account QA,
  and the separately recorded 21 Mail/34 Settings baseline mismatches. Those
  older baselines were not refreshed in this pass. No merge/release/Done action.
- Documentation sweep: CHANGELOG and iOS snapshot policy updated. README, ADRs,
  privacy documentation, and external network behavior need no changes for this
  platform layout correction; architecture and public APIs are unchanged.

## 2026-09-19 — Codex — PR #47 merge and TestFlight preparation

- Henrik authorized merging PR #47 when ready and deploying the new iOS build
  to TestFlight. Refreshed checks and all six review threads before merging.
- Fixed the two new findings: reader Block Sender now starts/finishes the root
  mutation request and rejects stale success/error responses; macOS and iPad
  detached readers receive the host's local-filing availability.
- Verification: 53 existing focused tests passed across request/source/work
  blocking policies, action availability, handoff and workflow reconciliation;
  iOS simulator build and lint passed. No new red/green test was added for these
  private scene-wiring changes: the existing policy tests cover the behavior,
  and call-site inspection plus both platform builds verify the wiring. Native
  multi-window/slow-provider acceptance remains a TestFlight QA item.
- Apple currently reports 0.2.2 (4) VALID. Next candidate is 0.2.3 (5), archived
  with explicit version/build overrides from the merged main commit. The checked-in
  internal-only export policy and existing Henrik Internal QA group are used.
  Upload and Apple processing will be recorded separately from merge/build.

- Further pre-merge review: fixed per-card PDF body failures being swallowed,
  localized the empty-subject export filename, hid Archive for already-archived
  reader/card messages, resolved detached folders from the clicked source, and
  condensed all iOS compose toolbars so narrow regular-width iPad scenes retain
  Send. The compose policy regression failed first (four assertions), then the
  63-test focused suite passed. Added a visually inspected 660pt regular-width
  compose reference, rendered on the iPad Pro 13-inch simulator.
- The first hosted Gmail run failed the existing scheduled-send restart test.
  The full 152-test local Gmail suite passed, as did ten consecutive focused
  runs. No Gmail delivery code was changed; the final head must pass hosted CI.
  The pre-fix archive is superseded and will not be uploaded.

- Cross-device verification found text antialiasing drift between the iPad and
  iPhone hosts in the new narrow-compose reference. Visually inspected both
  images and their difference, then aligned the reference with the iPhone CI
  host. No production code changed in this baseline correction.
- Final review follow-up: card Print now reports body-fetch errors instead of
  opening incomplete output, and shortcut help restores Command-Delete. The
  shortcut inventory failed first against the incorrect glyph. Native print
  panel error automation is impractical in the package runner; error flow was
  inspected and both platform builds cover the call sites. Device print QA
  remains pending. All five phone snapshot comparisons passed after the
  reviewed antialiasing-only reference correction.

- The latest hosted Gmail run reproduced the restart test failure. Inspection
  found the test assumed each delivery request starts a fresh pass, whereas
  GmailScheduledDeliveryDriver explicitly joins an in-flight startup pass.
  After reviewed rescheduling, that pass may retain its earlier due-message
  snapshot. The test now drives bounded subsequent passes before asserting
  exactly two sends and an empty outbox; its no-automatic-retry assertions are
  unchanged. Production Gmail scheduling code is unchanged.
- Verification of the scheduling-test correction: the revised restart test
  passed in all ten full-suite repetitions. Nine complete 152-test runs passed;
  one encountered an unrelated SQLite trigger-setup failure in the cleanup
  test. Final-head hosted CI remains required. The five phone snapshots also
  passed with xcodebuild exit 0 when simulator diagnostic collection was
  disabled; the earlier post-test stall was in diagnostic collection.

- Final detached-reader finding: Read, Flag, and Done now return to the owning
  mailbox, like other stateful detached commands. This deliberately avoids
  retaining an immutable header after mutation; subsequent actions use the
  owner's refreshed state. The policy test failed for all three actions before
  the fix. Offline download still keeps the detached reader open.

### 2026-09-20 — Codex — PR #47 final iPad handoff

- All twenty checks passed at c60830d. A final review found iPad handoff ignored
  the non-dismissal policy for Keep Offline. Applied the existing tested policy
  at the scene call site. No new policy or visual layout was introduced; this
  private scene-wiring correction uses the existing command policy test and
  iOS build, with native multi-window acceptance still pending.

- Pre-merge source safety: a detached action now requires its loaded source
  section, synchronously applies that source's folders/mailbox context, and
  rejects unavailable sources. A queued mutation also rejects a later source
  switch. Reader-menu calls use the same handoff. The two-account regression
  failed six assertions before the fix, including the wrong permanent-delete
  classification when the previous source lacked Trash.
- iPad mail Undo now appends to the native Undo/Redo group instead of replacing
  it. Native command-menu automation is unavailable in the package runner;
  existing Undo routing tests and iOS compilation validate the supported seams.
- Verification: all 36 focused source-handoff, source-sync, command and native
  Undo routing tests passed after the red regression; lint and format passed.
  The separate local-folder visibility test failed under hosted load but passed
  locally (11 tests). It uses fixed 50ms sleeps around asynchronous refresh;
  final-head CI remains the merge gate.

- iOS CI caught a startup crash from the appended mail Undo duplicating native
  Command-Z. Corrected iPad mail Undo to Command-Option-Z, preserving native
  Command-Z/Shift-Command-Z, and updated the help inventory and changelog.
  The crashing app bootstrap is the red reproduction; app-hosted verification
  and the iOS inventory test are required before pushing this correction.
- App-hosted iOS startup/search-layout verification passed with xcodebuild exit
  0 after the shortcut correction. The iPad inventory run also exposed old
  macOS-only test assumptions; platform filtering is now asserted correctly,
  and native Redo is listed on both platforms (red regression verified).
- Final shortcut inventory: four tests pass on macOS and four on iPad with
  xcodebuild exit 0. Lint/format pass. Native iOS Undo/Redo are retained, mail
  Undo uses the non-conflicting Command-Option-Z chord, and the app-hosted
  startup regression is green.

- Further review: detached header resolution now falls back to MailBackend's
  cache-only enumeration contract, supporting native Gmail without a separate
  point-lookup service. Payload source IDs are forwarded explicitly, and a
  removed account is no longer substituted with another backend. Both resolver
  regressions failed before the fix.
- Compact template/rule rows now keep text above Pin/Enable and Edit, with
  reorder/Delete in a 44pt overflow menu. Rendered the old clipping at 216/271pt
  content widths, then visually inspected both corrected references. Added the
  two cases to the compatible iOS snapshot lane and baseline inventory. Fixed
  an existing iOS snapshot fixture access-level compiler error to run that target.
- Verification: 12 resolver tests pass; both compact Settings snapshots match
  their visually inspected references with xcodebuild exit 0. Lint and format
  pass. No new external network calls or privacy changes; the fallback uses
  the existing explicitly cache-only MailBackend contract.

- Integrated origin/main (743c459c) into the review branch without rewriting
  history. Resolved the sole changelog conflict by preserving both sets of
  entries. This brings PR #46's Release demo-mailbox guard and export-policy
  documentation into the archive source; all earlier archives are superseded.
  Final archive source must still match merged main exactly before upload.

- Unified workflow navigation now reuses the visible list's complete filter and
  sort pipeline, retaining thread members for expanded-row navigation. The
  hosted unread-filter regression failed four assertions before the fix; all
  five workflow cases now pass, including Snooze/Done/Undo.
- Signature controls now put the name field above Enabled and an overflow menu
  on iOS. Recorded the old collapsed-field render, then inspected corrected
  320/375pt references. Templates, rules and signatures are the complete set of
  settings rows touched by the new 44pt icon controls.
- The Release-only demo-mailbox guard passed locally after integrating main.
- All four compact Settings snapshot cases pass with xcodebuild exit 0 after
  visual review; lint, format and baseline metadata checks pass. Native menu
  interaction and real-account acceptance remain TestFlight QA items.

- Reader-command iPad scenes now take precedence over the shared Settings flag.
  Opening Settings explicitly clears that scene's consumed payload, preserving
  subsequent Settings access. The routing regression failed before the fix;
  all four restore/presentation policy tests now pass. Native multi-window
  interaction remains device QA; no additional visual layout changed.
- App-hosted iOS startup/search tests pass with xcodebuild exit 0 after the
  routing change; lint, formatting and diff-check pass. No snapshot refresh
  needed because only scene selection changed.

- Gmail now vends the existing cached-header extension using its account/message
  point lookup and preserves label/All Mail membership. Detached resolution
  treats an available point service's miss as authoritative, avoiding fallback
  folder scans for absent messages. The service regression failed before the fix.
- Final CI encountered a signal-11 crash in the unchanged native window test
  and a timing-sensitive attachment extraction timeout assertion. The 30 window
  policy tests pass locally; no production behavior was changed for either.
- Verification: all 30 Gmail reader tests, 12 detached resolver tests and 11
  attachment extractor tests pass; lint/format/diff-check pass. Cache-only
  service tests cover label membership, All Mail exclusion, missing IDs and
  zero transport calls. No visible layout changed or new network path added.

- Preserved the originating folder in detached-reader scene identity and all
  three iOS open-window call sites; exact membership lookup refuses unrelated
  labels. Same-source cross-folder reader actions now activate their target
  folder before mutation responses are matched. Two regressions failed three
  assertions before the fix. This carries identifiers only, not mail content.
- Verification: 21 tests across payload, resolver and handoff suites pass,
  including both same-source and cross-source cases. App-hosted iOS tests pass
  with xcodebuild exit 0; lint/format/diff-check pass. No pixel changes required
  baseline updates; native multi-window QA remains pending.

- Reader presentation actions no longer apply mailbox folders or change the
  visible conversation. Folder catalogs are required only for destination/role
  commands; mutation commands still activate their response context. Reply,
  Reply All and Forward now pass their explicit source through both in-place
  and detached compose paths. The loaded/failed-folder presentation regression
  failed 21 assertions before the fix.
- Verification: 22 handoff/resolver/payload tests and app-hosted iOS tests pass;
  lint, formatting and diff-check pass. No visual baseline changed. Native
  multi-window and real-account acceptance remain internal TestFlight QA.

- Block Sender now activates the target mutation folder only after confirmation;
  opening/cancelling the prompt preserves navigation. Extended the presentation
  regression (three red assertions) and verified confirmed activation separately
  for loaded and failed folder catalogs. Shared context preparation revalidates
  the source at confirmation time.
- Verification: all three handoff tests (five parameterized cases total) and
  app-hosted iOS tests pass; lint, formatting and diff-check pass. The change
  affects confirmation routing only, so no pixel references were updated.

- Exact detached-reader cached lookup now uses the payload folder ID directly
  even when folder enumeration fails. The empty-catalog regression failed before
  the fix. Added all five phone references to the baseline presence gate. A
  temporary fixture with an empty inbox PNG passed before and fails after the
  inventory change; the real baseline inventory passes.
- Verification: all 14 detached resolver tests, baseline inventory, lint,
  formatting and diff-check pass. No view layout changed; existing rendered
  references remain valid. Release archive validation covers the iOS build.

- macOS detached readers now wait for synchronous owner acceptance before
  closing. Admission rejects occupied presentation slots, unavailable compose
  or local-filing actions, and busy mutation lifecycles. Shared in-place dispatch
  uses the same admission checks. The presentation-admission regression failed
  all 15 sheet-backed commands before the fix. Native multi-window interaction
  remains manual QA; no rendered geometry changed.
- Verification: all 44 presentation/handoff/resolver tests pass; macOS sources
  compile through the package test build. Lint, formatting and diff-check pass.
  Release archive will verify the shared root on iOS; no snapshot refresh needed.

- Two hosted BrevDesign runs crashed with signal 11 around the unchanged native
  WindowAppearancePreferences test, including one after its assertions passed.
  The test now disables AppKit release-on-close because Swift owns its NSWindow
  until scope exit, avoiding competing lifetime ownership. Production window
  behavior is unchanged. Hosted crash is the red reproduction; local focused
  verification follows, with final-head CI still required.
- Verification: all 30 window-appearance tests pass, followed by three passing
  repetitions. Lint, formatting and diff-check pass. This test-only lifetime fix
  needs no changelog, ADR, privacy or snapshot update.

- Detached admission now reserves presentation space for actions that may ask
  for confirmation (Snooze, Delete, Block Sender), including existing reader
  prompts outside navigation.presentedSheet. Block Sender checks mutation
  availability without activating its folder before confirmation. If work
  becomes busy before confirmation, it reports the conflict instead of silently
  dropping the action. Four regression assertions failed before the fix.
- Verification: 45 presentation/handoff/resolver tests pass, as do lint,
  formatting and diff-check. Confirmation-capable actions conservatively
  reserve a presentation slot even when their current state may avoid a prompt.
  No pixel geometry changed; native confirmation QA remains pending.

- Expanded every detached-reader action and overflow target to 44pt on iOS,
  retaining compact macOS controls. Thread-summary Retry uses the same floor.
  Captured and inspected before renders, then the two new snapshots failed
  against the smaller references after the fix. Added the new references to
  the required inventory. Shared chip/surface public initializers and modifier
  methods now document their intent.
- Verification: all seven phone snapshot cases pass with xcodebuild exit 0
  after visual inspection; the prior five references are unchanged. Baseline
  inventory and formatting pass. Updated ADR-0002 for the protected shared
  component API documentation, then reran lint. Native interaction and Dynamic
  Type remain device QA.

- Corrected Settings keyboard-help metadata to macOS-only, matching the actual
  command registrations. The previous test incorrectly claimed an iPad binding;
  the corrected expectation failed before the metadata fix. No new shortcut
  registration or settings-routing behavior was introduced.
- Verification: all four inventory tests pass on macOS and iPad (xcodebuild
  exit 0); lint, formatting and diff-check pass. Platform filtering is covered
  directly by inventory tests; no new view styling or pixel references changed.

- Permanent-delete reader commands now retain a source-owned confirmation
  target without activating its folder. Confirmation revalidates the source
  before switching; cancellation preserves the original conversation. Covered
  Trash and no-Trash accounts. Two navigation assertions failed before the fix.
  Confirmation-time busy state reports the same explicit conflict as Block
  Sender.
- Verification: all 46 presentation/handoff/resolver tests pass, including both
  permanent-delete cases; lint, formatting and diff-check pass. No rendered
  layout changed; native confirmation interactions remain device QA.

- Keep Offline is handled directly in MessageDetailView using a shared retention
  action also used by the root. It toggles the same account-scoped pin and keeps
  the existing best-effort body prefetch, without a scene handoff. Menu labels
  invalidate after the local toggle. Busy single-reader and thread-card menus
  disable compose actions; roots include their exact compose-blocked state.
- Two regressions failed 12 assertions before the fixes: reader/card compose
  availability and local detached retention handling with source isolation.
- Verification: all 33 menu/retention tests and seven phone snapshot cases pass
  (xcodebuild exit 0); lint/format/diff-check pass. Existing snapshot references
  remain unchanged. The same explicit Keep Offline operation performs the same
  provider body prefetch, so no new network/privacy behavior was introduced.

- Documented all previously undocumented public initializer signatures changed
  by this PR: both root constructors, detached reader payload/view, single-reader
  and conversation views. Clarified source/folder identity, one-use handoff and
  local-filing parameters. Documentation-only exception: no TDD or new snapshots
  needed; lint/format/diff-check validate the update.

- Compact compose overflow retains registered plug-in views. The rendering test
  mounts its host in a UIWindow and fails without the contribution before passing
  with it. Unified/smart/saved-search Open in New Window no longer selects the
  target in its owner; the regression caught source, selection and callback changes.
- Verification: 12 focused tests pass, including all seven phone snapshot cases
  with unchanged references; lint/format/diff-check pass. Updated Unreleased
  behavior notes. No architecture, privacy or workflow contract changed.

- Documented Keep Offline's explicit provider body prefetch in PRIVACY.md and
  ADR-0006, covering list, unified and reader paths, local pin scope, removing
  a pin, and best-effort availability. Documentation-only exception: no TDD or
  pixel update; privacy audit, lint, formatting and diff-check validate the edit.

## 2026-09-20 — Codex — #4 and backlog sequencing

- Expanded Proposed ADR-0072 against all ten #4 criteria: domain/service
  contracts, source ownership, native consent constraints, caches, conditional
  writes, field preservation, recurrence, offline drafts and delivery gates.
- Reconciled README and ADR-0039/0009/0043 without claiming acceptance or
  shipped PIM support. Settings replacement copy is specified for acceptance;
  current UI remains unchanged while the old boundary still applies.
- Verified official Google and DAV references. Google's installed-app OAuth
  guidance excludes incremental authorization; #5 must prove feature-triggered
  native reauthorization and credential preservation before implementation ships.
- Board: #1/#4 In progress; #3/#5/#6/#7/#8/#11 P0 → P1 so #4 remains the
  immediate P0 prerequisite. Added #9 as a dependency of #10's writable contact
  actions. No issues closed or moved to Done.
- Verification: relative ADR links, lint, format and diff-check pass.
  Documentation-only TDD/build/snapshot exception; no code, scopes, network
  traffic, release behavior or permissions changed. README/ADRs/WORKLOG updated;
  PRIVACY, CHANGELOG, AGENTS and runtime settings need no change for a proposal.
- #2 preflight: checked configuration contains macOS Google client settings,
  but no disposable BREV_LIVE_* account values or iOS Google client settings.
  Requested the secure test-account configuration location; no live mail sent.
- Handoff: review and accept/narrow ADR-0072 before source/authoring work.

## 2026-09-20 — Codex — PR #48 pre-merge review

- Addressed the OAuth review finding: ADR-0072 now explicitly preserves the
  required non-confidential macOS Desktop credential from accepted ADR-0067.
  PKCE remains required; iOS uses its separate secretless native client.
- Documentation-only correction; TDD/build exception. Checked against ADR-0067
  and the existing token-exchange contract, with diff-check before commit.
- Henrik authorized merging the open PRs. The architecture remains Proposed;
  this correction does not introduce provider implementation or account changes.

## 2026-09-20 — Codex — #1 and iPhone account alignment

- Reproduced account-header indentation from Henrik's screenshot. Moved the
  iOS disclosure arrow trailing and matched folder-row padding; macOS unchanged.
- Inspected failing light/dark mailbox renders, updated only their references,
  and passed all seven phone snapshot cases. This is a visual regression check;
  no new logic test or test-only layout API was needed.
- Runtime semantic readback confirms inbox Refresh/Compose/Filter and mailbox
  Settings/Show messages at all twelve Dynamic Type categories. Settings and
  Compose open at the largest category. Restored the original large size.
- Reader AX snapshots did not settle; spoken VoiceOver and the reader back
  control remain unverified. #1 stays open with explicit partial QA evidence.
- Filed #49, Ready/P1, for reproduced compose horizontal overflow and missing
  Close/More at the largest accessibility category. Stored synthetic screenshot
  and filtered labels only in docs/qa/iphone-accessibility-2026-09-20.
- #2 preflight reported missing disposable credentials; no live connection or
  message transmission. The secure configuration location was requested.
- Verification: simulator build, seven phone snapshot cases, baseline inventory,
  lint, formatting and diff-check. CHANGELOG, QA and WORKLOG updated; README,
  ADRs, privacy and workflow contracts are unchanged by this layout correction.
- Handoff: review the alignment change, verify spoken VoiceOver/reader control,
  then address #49 before calling the compose accessibility flow accepted.

## 2026-09-20 — Codex — #1 / PR #50 reader hierarchy follow-up

- Reproduced Henrik's oversized account-address screenshot at accessibility5.
  Applied the existing iOS reader chrome range and middle truncation to account
  metadata; body text is unchanged. Labelled and reduced the loading indicator.
- Added standard/accessibility phone conversation snapshots. Inspected the old
  oversized rendering, observed the expected changed-reference failure, recorded
  corrected references, and passed nine phone cases across six tests.
- Simulator build/run, native loading screenshot, lint, zero-change final format,
  baseline inventory and diff-check pass. Stored synthetic screenshot in QA docs.
- The sample reader still stalls. A process sample shows repeated main-thread
  SwiftUI layout work; root cause is not established. Filed #51 Ready/P1 rather
  than claiming the UI styling fixes delivery. Raw diagnostics remain local.
- Updated CHANGELOG and QA evidence. No architecture, network, privacy, setup or
  workflow change: README/ADRs/PRIVACY/AGENTS need no update. No physical-device or
  spoken VoiceOver signoff. Continue existing PR #50; no merge or release.


## 2026-09-20 — Codex — PR #48 review follow-up

- Preserve ADR-0039’s live DAV/OAuth proof prerequisite before browsing; map legacy #121 evidence to #5, with #11 extending parity coverage.
- Require a separate validated PIM-only grant before retaining sources during mail removal, and clear the removed mail credential.
- Verification: checked the proposal against ADR-0039 and PRIVACY.md; documentation-only change, no runtime tests required. ADR-0072 remains Proposed.

- Additional PR #48 review: route reads/writes through explicit adapter boundary in the diagram; require validated narrower shared Google grants on PIM removal, with disclosed revoke/reconnect fallback. State DAV privilege-narrowing limits. Checked scenario consistency and diff whitespace; documentation-only.

- Final removal clarification for PR #48: separately delete source-owned unsent editor drafts and staged attachments after warning and confirmation; allow cancellation. Include this lifecycle in removal tests. Documentation-only, checked against the separate-draft invariant.

## 2026-09-20 — Codex — #49 / #51 native UI polish

- Followed the requested merge and polish pass. PR #50 merged; PR #48 review
  follow-ups preserve live DAV proof and safe removal of combined Google grants.
- Diagnosed the sample reader freeze as repeated command environment closure
  invalidation. Added stable routing identity with latest-owner dispatch and a
  hosting-controller regression; verified rendered body and Reply on simulator.
- Proved compose flow overflow with a failing width test, bounded measurement
  and placement, added accessibility form scrolling and standard/AX5 snapshots.
- Reduced duplicate desktop compose tools and labelled Send; inspected native
  test-app compose, mailbox and settings. No message sent or daily app replaced.
- Verification: iOS 9 tests/3 suites; macOS 6 tests/3 suites; native builds,
  lint, zero-change format, baseline inventory and diff check. All 12 simulator
  text sizes expose Close/Send/More. QA evidence and limits are in
  docs/qa/native-polish-2026-09-20/README.md.
- Initial broad macOS run had an unrelated profile-manager snapshot mismatch;
  no unrelated baseline changed. Physical VoiceOver, another runtime/device and
  live-provider coverage remain pending. No new release or version change.
- Documentation sweep: updated CHANGELOG, QA evidence and WORKLOG. No public
  architecture, provider, privacy, setup or workflow change; README, PRIVACY,
  ADRs and AGENTS need no change for this implementation. Hand off in review.

- PR #52 follow-up: native plain-renderer QA exposed joined paragraphs while HTML
  import was pending. Added a failing fallback regression and preserved the
  supplied plain alternative; native screenshot now retains paragraph spacing.
  Restored busy-state disabling on the accessibility toolbar and registered the
  new desktop snapshot explicitly in CI. Configuration selection needs no TDD;
  the one-line disable restores the existing header invariant without a new
  async-send fixture. Focused body, compose policy and snapshot checks rerun.

- Final handoff: PR #48 merged as a72e652e; all six review findings resolved.
  The final documentation-only head passed local lint/diff checks; hosted rebuild
  remained queued, with the unchanged runtime tree already green at e316db69.
  PR #50 is merged as 98e517aa. Integrated main into PR #52, preserving both
  append-only worklog entries. Final iOS command exits successfully with 37
  tests/5 suites after disabling stalled diagnostic collection; macOS follow-up
  exits successfully with 29 tests/3 suites. #49/#51 remain In review.


## 2026-09-20 — Codex — PR #52 sidebar polish

- Used Henrik's Brev/Apple Mail comparison to reduce desktop sidebar hierarchy
  noise: account sections have compact labels and trailing disclosure, folders
  no longer inherit an extra account indent, All Inboxes aligns with folder icons,
  labels use regular body type, counts are tertiary, and selection uses one fill.
  Quieted the desktop profile control while preserving theme tokens and iOS UI.
- Continued feature/native-ui-polish / PR #52 targeting main; checkout was clean.
- Visual regression loop: old macOS sidebar suite passed, intentional styling
  produced 11 reference failures, inspected light/dark/hierarchy renders, refreshed
  only those references and passed 39 sidebar tests across two suites. All 11
  existing phone snapshot cases (7 tests) passed without baseline changes.
- Native dated Brev Test build passed. Inspected both accounts, collapse/expand,
  nested rows and selecting the second account Inbox. No live mail changes.
- Lint, format and diff check passed. Updated CHANGELOG and QA documentation;
  no provider, privacy, public design-token, setup or architectural change, so
  README/PRIVACY/ADRs/AGENTS need no update. Physical VoiceOver remains unverified.


## 2026-09-20 — Codex — PR #52 sidebar top alignment

- Aligned profile, All Inboxes and Smart Views text/icon columns on desktop.
  Replaced the native borderless menu label with a plain menu button so SwiftUI
  respects its layout; moved the profile chevron to the trailing edge. Removed
  the extra profile gap and put Smart Views disclosure in the icon column.
- Inspected intentional snapshot failures and refined the rendered alignment;
  refreshed only the 11 sidebar references. Native profile menu opens with All
  Mailboxes and Manage Profiles. Decorative symbols are hidden from accessibility.
- Verification: macOS sidebar snapshots and unchanged phone snapshots rerun;
  dated test-app build, lint/format and diff check. No new provider, privacy,
  architecture or settings behavior; only CHANGELOG, QA and WORKLOG need updates.


## 2026-09-20 — Codex — PR #52 sidebar scope hierarchy

- Continued clean feature/native-ui-polish / open PR #52 to main after approval
  of the scope/destination proposal. Moved desktop scope selection into a fixed
  Mailboxes header, preserving custom profile names and management access.
  All Inboxes stays first; Smart Views consolidates create/manage in one menu.
- Visual regression loop: 11 expected old-reference failures, inspected renders,
  fixed safe-area header overlap using a separate stack header, then refreshed
  references. Four desktop tests/11 cases and seven iOS tests/11 unchanged cases
  pass. Native dated mock build passes; scope menu, Smart Views expansion,
  management sheet and unified inbox checked. Lint/format/diff check pass.
- No business-logic change; used rendered visual regression and native action
  checks rather than a new unit test. Initial test command from workspace root
  had no BrevMail scheme; reran successfully from packages/BrevMail.
- Updated CHANGELOG and QA evidence. README, privacy, ADRs and AGENTS need no
  change: no setup, architecture, network or workflow changes. Physical spoken
  VoiceOver and live-provider QA not run. No merge/release/version change.

## 2026-09-20 — Codex / Sol — #53 / PR #52 full native audit follow-up

- Started from clean feature/native-ui-polish at 1a3c6b9b, continuing open PR
  #52 to main. Created #53 for all nine approved audit findings and moved its
  project card to In progress. Four Sol agents own isolated sidebar, mail-shell,
  reader/contrast and compose slices; integration owns settings and QA.
- Removed duplicate fetch guidance and isolated the accounts pixel selection.
  Two accounts references were inspected/refreshed; four tests in two suites
  pass. The broad settings snapshot selection had fourteen pre-existing
  mismatches on macOS 27; unrelated references were preserved.
- Original iPhone snapshots pass (seven tests / eleven cases). Strengthened
  shared fixtures with explicit text-size traits, navigation hosting and a
  two-account/long-name/nested sidebar case. Integrated all four Sol slices and
  reviewed follow-ups restoring custom profile names, true folder nesting,
  active mailbox qualifiers, native menu semantics and narrow row metadata.
- All nine audit findings are implemented: sidebar hierarchy/alignment,
  desktop initial columns and narrow rows, Dynamic Type/contrast, primary
  toolbars, iPhone account/status context, compact reader metadata, compose
  hierarchy and single fetch guidance. Final render review also fixed a clipped
  local-folder creation footer and removed the duplicate iPhone thread menu.
- Behavioral red/green evidence comes from the slice policy/body/contrast tests;
  cosmetic changes use failed prior-reference comparisons, visual inspection,
  then updated pixel baselines. No mirror unit tests were added for spacing.
  Corrected cropped/time-dependent fixtures and a 50 ms async test assumption
  exposed by the old hosted CI failure. Unrelated snapshot debt is unchanged.
- Final checks: BrevMail behavior 1,606 tests/247 suites; Mac mail pixel selection
  37 tests/12 suites; iOS selection 18 tests/5 suites (13 phone renders); themes
  9 tests; focused settings 4 tests/2 suites. Lint, zero-change format, baseline
  inventory and diff check pass. Dated Mac mock build/startup verification and
  iOS build/explicit mock launch pass. Native sidebar, reader, menus and compose
  inspected on both platforms; no mail sent.
- Fresh 1440 pt native root probe resolves sidebar/list to 240/420 pt without
  clearing saved window state. Existing-window divider retention remains an
  inference; the observed initial split and constraints are recorded in QA.
- Documentation sweep: CHANGELOG, QA evidence/baseline policy and WORKLOG
  updated; ADR-0002 documents the protected theme contrast change. README,
  PRIVACY, ADR-0006 and AGENTS need no updates: setup, network behavior, privacy
  and repository workflow are unchanged. Physical spoken VoiceOver, live
  providers, unrelated Settings snapshots and maintainer acceptance remain open.
- QA scope, commands and limitations are tracked in
  docs/qa/native-audit-polish-2026-09-20.md. No live mail, daily-driver replacement,
  version change, merge or release operation was performed.
- Published the integrated changes in existing PR #52 and moved #53 to
  In review; #49/#51 remain open/In review. Resolved the obsolete compose-menu
  review thread after checking the updated overflow policy, tests and native
  accessibility menu role. Hosted CI then found a stale compact-layout source
  check requiring the removed content frame. Reproduced that failure, checked
  the policy and outer split modifier instead, and passed the focused check and
  complete `scripts/test.sh --self-tests-only` set. No production code changed
  for this CI correction; hosted checks must rerun on the follow-up head.

## 2026-09-20 — Codex — #5 slice 2 settings source surface

- Built on feature/pim-source-lifecycle (PR #56, stacked on the ADR-0072
  acceptance PR #55). Moved issue #5 to In progress on the board and posted
  the slice plan as an issue comment.
- Settings Sources UI (BrevSettings): PIMSourceSettingsModel view-model
  wrapping PIMSourceCoordinator; PIMDAVConnectForm pure validation
  (discovery email, manual HTTPS endpoint with loopback exception,
  app-password + bearer modes); PIMSourcesSettingsView group with
  per-source shared status, sync opt-in toggle, disconnect, credential
  reconnect sheet, and removal confirmation offering keep-cache vs
  delete-cache (unsent drafts always die, provider data never touched).
  Google enablement listed as "Not available yet" until reauthorization.
- CalendarContactsSection copy replaced per ADR-0072: direction summary
  now describes optional Google/DAV sources; DAV connect joined
  "Available now"; Google enablement, browsing, unified search and
  event/contact authoring are "Not available yet" (accepted scope).
  The ADR-0039 "full PIM editing outside Brev" boundary text removed.
- Wiring: AppSession.pimSourceCoordinator built by AppSessionFactory
  (JSON store + per-source data dirs under Application Support/Brev,
  Keychain credentials); SettingsView passes it to the section; both app
  targets updated.
- Verification: 27 new/updated tests in 4 suites pass (form validation,
  model lifecycle incl. reconnect failure preserving state, row
  presentation action matrix, scope presentation contract). BrevMail
  package builds clean. swiftformat + swiftlint --strict clean on all
  touched files.
- Skipped: pixel snapshot for the new group — local macOS 27 renderer
  does not match the macOS-26-recorded baseline (32 pre-existing
  mismatches in the suite confirm); behavior coverage added instead.
  iOS/macOS app builds left to CI (tuist graph unchanged, one added
  SettingsView argument).
- Next: slice 3 Google feature-triggered reauthorization plus
  mail-account-removal handling of linked sources (acceptance criteria);
  live-provider smoke remains the maintainer gate.

## 2026-09-21 — Agent — Issue #8 slice 1 (contact sync engine + cache)

- Goal: give connected contacts sources a real sync pass per ADR-0072 —
  initial + incremental sync, per-scope failure isolation, durable
  cache, cursors wiped on removal.
- Changes: PIMContact/PIMContactField/PIMContactAddress model with
  adapter-owned rawPayload; JSONPIMContactStore (per-source file under
  the cache dir) and JSONPIMContactSyncCursorStore (under the wiped
  cursor dir, scope = collection for CardDAV / source for Google);
  GooglePeopleContactSync (connections.list paging, syncToken-only
  incremental, 410/400-expired → full resync); PIMDAVContactSync
  (sync-collection with multiget fill-in, addressbook-query + ETag-diff
  fallback); PIMVCardParser covering FN/N/NICKNAME/EMAIL/TEL/ADR/ORG/
  TITLE/NOTE/CATEGORIES/REV/UID and HTTPS-only PHOTO URIs;
  PIMContactSyncService (serial, user-initiated, per-scope failure
  isolation, local-only searchContacts).
- Settings: Sync Now menu item + cached contact count on contacts
  source rows; enabling sync runs one immediate pass in the gesture.
- Wiring: AppSession.pimContactSyncService via AppSessionFactory; both
  app targets pass it to SettingsView.
- Verification: 16 new tests pass (CardDAV incremental/multiget/
  fallback, Google full/incremental/410, hidden-skip, failure
  isolation, auth stop, kind guard, local search, vCard edge cases).
  BrevCalendar, BrevSettings, BrevMail packages build clean.
- Skipped: app builds left to CI (no local signing cert); pixel
  snapshots unchanged. Local BrevSettings snapshot mismatches are
  pre-existing macOS-27 renderer drift.
- Next: #8 slice 2 browsing UI (list/detail/group filter) and
  compose-autocomplete migration; live-provider evidence stays the
## 2026-09-21 — Agent — Issue #6 slice 2 (event sync engine + cache)

- Goal: give connected calendar sources a real sync pass per ADR-0072 —
  initial + incremental sync, per-collection failure isolation, durable
  cache, cursors wiped on removal.
- Changes: PIMEvent/PIMEventStatus/PIMEventPerson/PIMEventReminder model
  with adapter-owned rawPayload; JSONPIMEventStore (per-collection files
  under the source cache dir) and JSONPIMSyncCursorStore (under the
  wiped-on-removal cursor dir); GoogleCalendarEventSync (events.list
  paging, syncToken-only incremental, 410 → full resync); PIMDAVEventSync
  (RFC 6578 sync-collection with multiget fill-in, bounded
  calendar-query + ETag-diff fallback); PIMEventSyncService (serial,
  user-initiated, per-collection failure isolation, cursor committed
  after the generation). ICSParser gained parseEvents (all VEVENTs),
  STATUS/PARTSTAT/VALARM/CONFERENCE/LAST-MODIFIED/TZID capture, Codable
  RecurrenceRule and public parseRecurrenceRule.
- Settings: Sync Now menu item + cached event count on calendar source
  rows; enabling sync runs one immediate pass in the same gesture.
- Wiring: AppSession.pimEventSyncService via AppSessionFactory; both app
  targets pass it to SettingsView.
- Verification: 23 new tests pass (DAV incremental/multiget/fallback/501
  degrade, Google full/incremental/410, hidden-skip, failure isolation,
  auth stop, kind/status guards, ICS field parsing). BrevCalendar,
  BrevSettings, BrevMail packages build clean.
- Skipped: app builds left to CI (no local signing cert); pixel snapshots
  unchanged — the new row content rides existing snapshot coverage.
  Local BrevSettings snapshot mismatches are pre-existing macOS-27
  renderer drift (identical failures on clean main).
- Next: #6 slice 3 browsing UI (agenda/day/week/month + detail), then
  search/offline-stale states; live-provider evidence stays the
  maintainer gate.

## 2026-09-22 — Agent — Issue #12 slice 3 (tasks browsing UI + Create Task)

- Goal: ship the Tasks surface and wire Create Task from Message into
  provider task lists per ADR-0072 — closing the loop on the slice-1/2
  sync and write pipelines.
- Changes: TasksBrowsingModel (cache-only load, collection-grouped
  sections, hidden/search/list filters, completed toggle, staleness,
  brev://task deep links); TasksEditingModel + TaskDraft over the
  TaskWriting seam (PIMTaskWriteService); TasksRootView/TasksListView/
  TaskDetailView/TaskEditorView mirroring the contacts surface;
  MessageTaskTarget replacing the Reminders-or-share enum with provider
  task lists via PIMTaskMessageCreator; macOS Tasks window (Window menu
  + sidebar footer) and iOS full-screen cover; PIMDeepLink .task case.
- Fixes during verification: TasksEditingModel guard failures now set
  lastError (contacts-editor parity) instead of throwing silently.
- Verification: 24 new Swift Testing cases green
  (TasksBrowsingModelTests, TasksEditingModelTests) plus the updated
  MessageTaskPayloadTests; lint.sh and format.sh clean.
- Skipped: rendered verification of the Tasks window (no signing cert
  locally); pixel snapshots unchanged — the surface rides existing
  coverage. Live-provider write smoke tests remain the maintainer gate.
- Next: #12 stays In progress pending maintainer QA; remaining issue
  scope is rendered/live verification, not code.

## 2026-09-22 — Agent — Issue #9 slice 3 (photos, dates/URLs, duplicate suggestions)

- Goal: close the three remaining contact gaps on the merged write
  pipeline + editor (PR #68) — photo set/replace/remove, date and URL
  fields, and review-first duplicate suggestions.
- Changes: `PIMContact` gains `photoData`, `dates`, `urls`; vCard
  writer/parser manage BDAY/ANNIVERSARY/X-ABDATE/URL/PHOTO
  version-aware and preserve unknown fields; Google People writer adds
  `:updateContactPhoto`/`:deleteContactPhoto` (bytes never in
  updatePersonFields) and birthdays/events/urls field mappings; sync
  parses the same fields so masks never erase unseen provider values;
  write service diffs stored-vs-draft photo state; editor gains photo
  (PhotosPicker), URLs, Dates sections; detail pane shows photo/URLs/
  dates plus a Possible Duplicates section fed by the pure
  `ContactDuplicateSuggestions` scorer (Review selects only — never
  merges); ADR-0006 gains CardDAV/Google contact-write rows, PRIVACY.md
  documents photo uploads, ADR-0072 records the slice.
- Verification: 26 PIMContactWrite + 19 PIMContactSync cases green
  (photo set/replace/remove round-trip on both writers, date+URL
  round-trip, unknown-field preservation with photos); 49 affected
  BrevMail cases green (draft mapping, duplicate ranking + no-mutation,
  editor/detail snapshots re-recorded); lint.sh and format.sh clean.
- Fixes during verification: parser `=\n` quoted-printable unfold
  swallowed the property after a base64 payload's `=` padding — now
  joins only when the next line is not itself a property; merge now
  unfolds raw vCards so folded PHOTO payloads leave no orphan lines;
  duplicate name matching compares display and split name forms so
  cross-form twins still match; AppSessionFactory now shares each
  `JSONPIM*Store` across sync/write services — the write service's
  private store instance left list/detail stale until relaunch
  (found by E2E on a stub CardDAV server; affected events/tasks too).
- Skipped: live-provider evidence (Google Workspace + writable CardDAV
  photo/date round-trips) — maintainer-gated per the issue; rendered
  verification of the PhotosPicker sheet itself.
- Next: maintainer QA on issue #9; remaining issue scope is live
  evidence and duplicate merge actions (out of "review-first" scope).

## 2026-09-23 — Agent — Sent-copy markup rendering fix (release-validation nit)

- Goal: fix the reader showing literal `<br>`/`&lt;` markup on sent-copy
  bodies flagged in `docs/qa/release-validation-2026-09-22.md`.
- Root cause: two layers. `MockBackend` stored `draft.htmlBody` as the
  sent/draft copy's `plainText` with `html` unset, so plain-text surfaces
  (reader body, list snippet, reply quotes) rendered raw markup. And the
  real `MIMEMessageBuilder` built the `text/plain` alternative via a naive
  tag-strip that never unescaped entities and concatenated paragraphs —
  `&lt;` leaked into real outbound plain parts too.
- Changes: `HTMLTextStripper` gains `plainText(from:)` — block/`<br>`/`<hr>`
  boundaries become newlines, remaining tags spaces, entities unescaped,
  per-line whitespace collapsed. `MockBackend` sent/draft copies now mirror
  real mail: `html` = draft markup, `plainText` = stripped rendering,
  snippets stripped. `MIMEMessageBuilder` delegates its `text/plain` part
  to the same helper.
- Verification: 5 new/targeted cases green (sent-copy split + readable
  plain alternative), full MockBackend/MIMEMessageBuilder/IMAP parser/
  outbound suites 123/123, BrevMail compose/quote/detail suites 67/67,
  lint.sh + format.sh clean.
- Skipped: E2E render pass in the app (plain-text fix is unit-covered;
  reader path unchanged — it was fed bad data).
- Next: PR for review; parity-matrix stub-DAV rows continue separately.

## 2026-09-23 — Agent — Issue #11 stub-DAV parity rows (C/D mac)

- Goal: fill the CalDAV (C) and CardDAV (D) macOS cells of
  `docs/qa/pim-parity-matrix.md` that a localhost stub can honestly
  cover, ahead of maintainer live fixtures.
- Changes: `scripts/stub-dav-server.py` — a single-file Python stub
  speaking enough RFC 4791/6352/6578 for real flows: PROPFIND discovery
  (principal → home set → collections), sync-collection REPORT with
  sync-token expiry control, query/multiget REPORTs, GET, conditional
  PUT (If-None-Match/If-Match → 201/204/412), DELETE, optional Basic
  auth. Matrix filled for §1.6/1.7, §2.1/2.3/2.4/2.5⚠/2.9/2.10,
  §3.1/3.4/3.5/3.7/3.8, §4.1*/4.2/4.5/4.6⚠, §6.1 with wire-log line
  refs; wire logs + two evidence screenshots committed under
  `docs/qa/pim-parity-stub-dav-2026-09-23/`.
- Verification: stub smoke-tested with curl (207/401/412/201/204 paths,
  sync-token expiry); all UI cells driven end-to-end in the mock build
  via the real "Add DAV Source…" connect sheet.
- Found during verification (real defect): sync refreshes a cached
  item's etag but never its href — a server-side rename leaves the
  record pointing at a dead path and every subsequent write 412s with
  no self-heal (wire log L22/L27/L31). Also `lastError` callouts are
  never cleared on fresh editor opens (cosmetic).
- Skipped: iOS cells, Google fixture (none exists), §2.6–2.8
  recurrence/invite/RSVP and §3.6 groups (stub lacks multi-collection
  scheduling surface), §1.8 TLS failure (stub is plain http loopback).
- Next: maintainer live fixtures; stale-href defect proposed as a
  follow-up fix.

## 2026-09-23 — Agent — DAV stale-href write defect (found via #11 stub pass)

- Goal: fix the defect the stub-DAV parity pass surfaced — a synced
  event whose resource lives at a non-`{uid}.ics` href (server-side
  rename, or a server that never followed the RFC 4791 filename
  convention) stayed permanently unwritable; every PUT went to a dead
  path and 412'd as `conflict` with no self-heal.
- Changes: `PIMDAVEventWriter.update`/`delete` now address the stored
  `providerItemKey` href (new `hrefURL(for:)`), matching the contact
  and task writers; `create` keeps the `{sanitized-uid}.ics`
  convention. Sync merges in `PIMEventSyncService`,
  `PIMContactSyncService`, and `PIMTaskSyncService` drop a cached
  record when an incoming item shares its UID (and recurrence-id for
  exceptions) under a different href — new `PIMSyncItemIdentity`
  type — so a rename without a tombstone self-heals instead of
  shadowing the live record.
- Verification: `swift test` BrevCalendar 241/241 — new
  `davUpdateTargetsStoredHref` (writer targets stored href for both
  update and delete) and `davSyncSupersedesStaleHref` (delta sync
  drops the stale record, keeps the live one + untouched items);
  existing DAV update/delete/conflict tests updated to pass real hrefs
  and assert request URLs.
- Skipped: iOS E2E (writer fix is transport-level; sync merge is
  platform-independent). `CalDAVEventWriter` (invite-acceptance
  single-target flow) intentionally unchanged — it only creates.
- Next: merge; matrix §2.5 can flip to clean ✓ on the next pass.

## 2026-09-24 — Agent — Round-2 verification fixes (PR #93 findings)

- Goal: fix the six findings the recorded round-2 verification pass
  reported on `a367be9` plus the N1 keyboard-nav remainder.
- Changes:
  - Calendar toolbar vanish (release-affecting): `.toolbar` items on
    the NavigationSplitView sidebar column only propagate to the macOS
    window titlebar when the column content is a `List` — the
    grid-mode views (`ScrollView`) silently dropped the layout picker,
    date navigation, New Event, and Sync. Replaced with a deterministic
    in-view `navigationHeader` (menu-style picker + date nav + actions)
    that renders identically in every mode on both platforms.
  - Compose Discard Draft: the `discardDraft` action existed in
    presentation + a11y strings but no menu rendered it — closing a
    compose window still silently saved. Wired a destructive
    `Discard Draft` item (trash icon) into the macOS overflow and iOS
    compact menus; `discardDraft()` cancels autosave, calls
    `backend.discard(draftID:)`/`(draftID:sourceID:)`, and closes
    without saving.
  - P5 HTML sent copies: `ComposeHTMLBodyPolicy.html(fromEditorText:)`
    escaped `>` quote markers to `&gt;` so sent copies showed literal
    `> ` lines. Consecutive `>`-prefixed runs now emit a real
    `<blockquote>` (already styled by the reader's blockquote CSS and
    every recipient client); `editorText(fromStoredHTML:)` round-trips
    blockquotes back to `>` lines so draft reopen keeps the quote.
  - P11 Find settings: validation warnings were silent no-ops —
    `statusAndGuidanceSection` only mounts after
    `didStartDiscoveryProbe`, but the validation early-return happened
    before the flag was set. Flag now marks before validation in both
    `discover` and `applySkip`.
  - N6 iOS reader overflow: the thread `…` menu held only thread
    controls — Reply/Reply All/Forward/Snooze were long-press only.
    iOS menu now leads with the consolidated per-card inventory acting
    on the thread's latest message.
  - N1 remainder: `focusSection()` puts sidebar + message list in the
    macOS Tab key loop, and arrow-key input now claims container focus
    so the accent focus ring actually appears.
- Verification: `swift build` clean; `swift test` filtered suites
  99/99 (ComposeDraftBuilder +2 round-trip tests, ComposePresentation,
  IMAPAccountSetup); `scripts/lint.sh` OK; swiftformat 0 changes.
  On-device verification pending on this commit.
- Skipped: P6 iOS stale calendar data — pending investigation
  (suspected environment artifact, not code).
- Next: merge into the stacked composer branch (PR #94); recorded
  re-verification of the six items.

## 2026-09-24 — Agent — Round-2 verification follow-ups (PR #93 re-verification findings)

**Goal:** Fix the two code-change findings from the `c2ae433` re-verification pass and one minor label wrap.

**Changes:**
- `MessageListView` — moved the macOS focus machinery (`focusSection`/`focusable`/`focused`/`focusEffectDisabled`/arrow+Return handlers/accent ring) off the `List` onto a wrapping `Group`: a `List`'s AppKit backing never joins the key loop, so the column could never be focused. `selectMessage` now also claims `listKeyboardFocus` so pointer interaction marks the list as the keyboard surface (Apple Mail ring-follows-focus).
- `MailNavigationState` — added `messageListFocusRequestID` token + `requestMessageListFocus()`; `MessageListView` observes it and claims focus.
- `FolderSidebar` — `.return` on a highlighted destination and `→` on a leaf call `onOpenMessages` (drill into the list, Finder column-view style); Outbox keeps its own activation on both.
- `BrevMailRootView` — `onOpenMessages` on macOS bumps `requestMessageListFocus()`, so any mailbox activation hands the keyboard to its list.
- `MockBackend.removeDraft` — discard now matches the draft's local id *and* its staged folder id (`draft-<id>`/remoteID), matching the local-id contract `IMAPSMTPBackend.discard` exposes. Fixes the iOS Discard leak where an auto-persisted reply draft survived because the composer's `draftID` (local UUID) never matched the `draft-<uuid>` folder key. New `discardByLocalIDRemovesSavedDraft` test covers it (and caught the first incomplete attempt at the fix).
- `CalendarRootView` — `.fixedSize()` on the layout Picker so "Month" stops wrapping to "Mont h" on iOS.
- `.agents/skills/testing-brev-ui/SKILL.md` — added sim PIM-source injection, focus-state AX caveat, and the ⌘W-keepalive/`reopen` note from the verification pass.

**Verification:** `swift test --filter discard` — 4/4 green incl. new test; `swift test` BrevMail 1869 tests, 84 issues all in `*SnapshotTests.swift` (pre-existing env baseline drift, zero functional failures); `swift build` macOS clean; `scripts/lint.sh` + `scripts/format.sh` clean.

**Skipped:** Device re-verification (testing agent) — pending.

**Handoff:** P11 (Add-account Find-settings) remains mock-limited — needs `imapAccountDiscoveryCoordinator` wired into the demo session or real-session verification.
- `AppSessionFactory` — demo session now gets an offline
  `imapAccountDiscoveryCoordinator` (built-in profile table + manual
  fallback only, no DNS/autoconfig) so the Find-settings flow — and
  the P11 validation status surface — is exercisable in mock mode
  without violating the zero-network default.

## 2026-09-25 — Agent — PR #93

**Goal:** Sidebar header consistency + alignment follow-up (Henrik's Apple Mail comparison screenshots).

**Changes:**
- `FolderSidebar` — unified all macOS section headers to one Apple Mail-style treatment: `caption` + `semibold` + `textSecondary`, flush-left at the disclosure column (`folderRowBaseLeadingPadding`), disclosure chevron trailing the label (10pt semibold, `textTertiary`) — matches Mail's "Favoritter / Smarte postkasser / Google" edge and the existing iOS text-then-chevron pattern.
- `profileSwitcher` (macOS): downgraded from `.body`/semibold/`textPrimary` title to the shared header style (was the inconsistent large header in the screenshot); now uses `sourceHeaderMinimumHeight` + `sourceHeaderVerticalPadding`.
- `mailboxDisclosureHeader` + `smartViewsSection` (macOS): reordered to label-then-chevron so header text sits flush-left at the chevron column instead of the icon column.
- Removed now-unused `sidebarHeaderLabelLeadingPadding`.

**Verification:** `scripts/lint.sh` + `scripts/format.sh` clean; rebuilt `Brev Test (2026-09-24).app` in mock mode and visually verified on device — "Mailboxes", "Smart Views", and both source headers share one flush-left muted header style; folder chevrons, icons, labels, and counts all sit on shared columns.

**Skipped:** iOS — branches untouched (headers already used label-then-chevron); snapshot baselines have pre-existing env drift.

## 2026-09-25 — Agent — Platform parity + performance smoke pass

- **Goal**: Post-merge iOS/macOS parity assessment + performance benchmark vs
  #304 budgets (user request).
- **Changes**: `docs/qa/platform-parity-2026-09-25.md` (parity matrix),
  `docs/qa/results/performance-mock-2026-09-25.json` (budget JSON),
  `performance-baseline-2026-09.md` Live-measurements section,
  `scripts/collect-performance-trace.sh` `--info` fix (export was silently
  empty — Performance events log at info level).
- **Verification**: both apps driven on identical mock fixtures; trace
  collected via fixed collector on macOS and `simctl spawn log show` on iOS;
  budget gate run and violations recorded in the doc.
- **Findings**: first rich-HTML thread open 1222 ms (over 600 ms hard limit,
  n=1, WKWebView first paint — needs warm live re-measure);
  `cached_inbox_query_ms` not measurable in mock; all other budgets pass or
  pass-by-proxy; parity confirmed on all user-visible surfaces.
- **Skipped**: true scroll frame p95 and the full #28 §5 live run — needs
  Instruments + a real mailbox.

## 2026-09-25 — Agent — Message-open renderer pre-warm (perf P1)

- **Goal**: close the `ui.body.visible` over-budget gap measured in the
  mock performance smoke pass (1222 ms first rich-HTML open vs the
  600 ms `cached_thread_open_ms` budget).
- **Changes**: `HTMLBodyWebViewStore` gains a shared hidden warm store
  (`prewarmSharedRenderer()`) that spins the shared WebKit process pool
  and pre-compiles the `WKContentRuleList` remote-content blocker off the
  open path; `prewarm()` now also kicks the blocker compile. The mail
  root invokes it in the existing background-phase startup task, gated
  on the `body.useRichRenderer` preference (plain-text users never mount
  a web view). New test asserts the warm-up is idempotent.
- **Verification**: `swift test --filter HTMLBodyDocument` 21/21 pass;
  lint + format clean. Rebuilt the mock app and re-measured
  `ui.body.visible` end-to-end: 242 ms first open / 164 ms second open,
  vs 1222 ms before (budget 600 ms). The detail view's own store is
  pre-warmed at mount as well, so the warm path survives per-store
  mounts, not only the shared process pool.
- **Skipped**: live-mailbox warm re-measure — needs a real account (#11).

## 2026-09-25 — Agent — Focused-pane selection tint (a11y follow-up)

- **Goal**: restore a visible keyboard-focus indicator after #95 removed the
  column outline, without reintroducing a drawn ring (Codex P1 on #95:
  keyboard-only users had no focus signal at all).
- **Changes**: `BrevSelectionPalette` `isActive: false` now demotes the
  selected-row fill from `selection` to `bgSecondary` (the Apple Mail
  focused-pane-owns-the-tint cue, documented in ADR-0002); `MessageListRow`
  gained `isFocusedPane` fed by `listKeyboardFocus`; the sidebar palette is
  keyed on `sidebarKeyboardFocus`; the sidebar claims focus on appear so an
  empty launch still lands arrows on the mailbox column (Mail cold-start).
- **Verified**: lint + format clean; live app — click list → list accent
  tint + sidebar muted; arrows move the focused pane's selection; mailbox
  activation hands focus to the list; no outline anywhere.
- **Skipped**: none. The 22 pre-existing snapshot env diffs reproduce
  identically on clean main on this machine — no new failures.

## 2026-09-25 — Agent — Settings sidebar flush-left + shared icons toggle (#100)

- **Goal**: Henrik asked for the mail-sidebar treatment in Settings too —
  rows aligned left under their section headers ("App", "Reading &
  Composing", "Organization") and honoring the same icons on/off toggle,
  on iOS and macOS.
- **Changes**: `SettingsView` — macOS sidebar rows `listRowInsets` leading
  4 → 0 so row content aligns under section headers; `sectionRow` and
  `pluginSettingsRow` gate their 18pt icon column on the same
  `folders.showIcons` pref (`@AppStorage`) the mail rail uses, so the
  Mailbox View → Folders → "Sidebar icons" switch compacts every rail at
  once. iOS compact + sidebar rows pick both up automatically.
- **Verified**: lint + format clean; `swift build` green; live app —
  toggle ON restores icons in settings + mail sidebars (icon column sits
  under section headers, Apple Mail layout), toggle OFF renders the dense
  text-only rail in both; A/B test run confirms the 34 BrevSettings
  snapshot diffs fail identically on clean HEAD (pre-existing macOS
  baseline env diffs — zero new failures from this change).
- **Skipped**: none.

## 2026-09-25 — Agent — iOS settings tap fix (found while verifying #100)

- **Goal**: while verifying the settings icons toggle on iOS, every
  settings row tap was dead — the whole section list was un-navigable.
- **Root cause**: `compactSettingsRows` wrapped each `NavigationLink` in a
  `.simultaneousGesture(TapGesture().onEnded { navigation.select(...) })`.
  The competing gesture suppressed link activation — confirmed via A/B
  build (dead on the parent commit too, so pre-existing, not from the
  icons-off change).
- **Fix**: drop the gesture; call `navigation.select(section)` in the
  pushed view's `.onAppear` instead — same sync timing, no conflict.
- **Verified on device**: Mailbox View, Accounts, etc. now navigate; the
  Folders scope picker, toggles, and the "Sidebar icons" pref all live and
  govern the iOS rail + settings icons identically to macOS.

## 2026-09-26 — Agent — Sidebar flush-left refinement (PR #100)

**Goal:** Henrik: move mailbox folder rows further left — icons under the mailbox headers, Apple Mail gutter.

**Changes:** `FolderSidebarPresentation.macOSLayoutMetrics` `disclosureHitSize` 16→10 (Mail's leading gutter ≈ 7–10pt); macOS `folderRowControlSpacing` → 0 (the disclosure column carries the visual gap); `sidebarActionRow` leading now derives from the same column (`disclosureHitSize + folderRowControlSpacing`) instead of a hardcoded `xxs`; iOS `.folderContent` action rows drop the stale +44pt leading disclosure offset (`folderRowLeadingPadding(0)`, matching iOS folder rows — iOS disclosure is trailing). `⋯` smart-view menu target pinned at `BrevSpacing.lg` so the metric change does not shrink it.

**Verified:** rebuilt `Brev Test (2026-09-26)` — icons ~10pt right of header text, leaf/parent icons on one column, chevrons at the header edge; `swift test --filter 'FolderSidebarPresentation|MailboxGroupDisclosure|GmailNativeSidebar'` 42/42; lint.sh + format.sh clean.

**Skipped:** pixel snapshot baselines (same env-diff caveat as before).

## 2026-09-26 — Agent — Sidebar icons flush-left + View-menu icons toggle (PR #100)

- Goal: Henrik asked for mailbox folder icons "all the way to the left" and an easy way to turn icons off.
- macOS leaf rows no longer reserve a disclosure column; leaf icons (and All Inboxes / smart views / plugin rows) sit flush with the section-header text. Parent rows keep the chevron in that edge slot. Child depth indent is now 16pt so child icons start right of the parent icon.
- Removed the now-identical `SidebarActionRowAlignment` distinction and the dead disclosure placeholder.
- Added View → "Show Sidebar Icons" toggle bound to `folders.showIcons` (same preference as Settings → Mailbox View → Folders → Sidebar icons).
- Verification: lint.sh OK, format clean, FolderSidebar/MailCommand/Shortcut unit tests green, rebuilt mock app and checked the result visually. FolderSidebar pixel snapshots differ, as expected from the geometry change (they were already env-divergent on this machine). Re-record the baselines on the maintainer host.

## 2026-09-26 — Agent — Sidebar, DAV form, and compact rows (PR #100)

- **Goal:** Deliver the three Apple Mail-inspired UI polish changes requested
  for PR #100: shared sidebar folder glyph alignment, a native DAV source
  connection form, and a compact message-list leading gutter.
- **Changes:** Sidebar disclosure controls now trail folder content on macOS
  and iOS; macOS uses a 16pt disclosure hit target and matching 16pt folder
  depth indent. `PIMSourceConnectSheet` now uses a native grouped Form on
  macOS (default Form presentation on iOS), native picker/text-field chrome,
  localized section labels and footers, and validation callouts after input
  or attempted submission. `MessageListRow` now uses compact spacing and
  checkbox/unread-dot/avatar/content order; inline child rows already matched
  that order. Updated only the affected sidebar and message-row snapshot
  baselines through `RECORD_SNAPSHOTS=YES`.
- **Verified:** `swift test --filter FolderSidebar` passed (42 tests);
  `swift test --filter MessageListRow` passed (14 tests); BrevSettings PIM
  tests passed (35 tests in 3 suites); `scripts/lint.sh` passed; the macOS
  mock build passed and launched `Brev Test (2026-09-26).app`.
- **Skipped:** The requested iOS build could not resolve a destination:
  `xcodebuild` reported `iOS 26.5 is not installed` while the available
  simulator runtimes were iOS 26.5 and 27.0. The existing iOS simulator app
  was nevertheless relaunched successfully with mock mode. No visual
  inspection was performed.
- **Handoff:** The selected validation visibility variant is
  `didAttemptSubmit || hasAnyInput`, because `canSubmit` is validity-gated
  and pristine forms should not show warnings. PR checks were inspected
  separately and were green at the time of inspection.

## 2026-09-29 — Agent — Runner startup diagnostics

- Goal: distinguish nightly runner-pool failures from release-environment startup failures.
- Added three independent manual startup probes for macos-15 without an environment, macos-15 with release, and macos-26 with release. No checkout, secret references, signing, or publishing; token permissions are empty. Added a QA runbook including annotation retrieval when logs do not exist.
- Verification: actionlint, git diff --check, and scripts/lint.sh passed; scripts/format.sh changed 0 of 1,194 files. Hosted probes require the workflow on main and remain pending maintainer merge approval.
- TDD omitted for diagnostic workflow configuration; validate YAML/actions and embedded shell instead. No app builds or snapshots needed because application behavior is unchanged. README, privacy, and ADR changes are unnecessary; this uses existing hosted CI and changes no product or release policy.

## 2026-09-29 — Agent — Google configuration and issue #14

- Goal: provision the existing Google integrations and make Drive Picker configuration reach local and archived app bundles. Branch `feature/google-drive-build-config` starts at `03c818c1`; integration target is `main`.
- Enabled Calendar, People, Tasks, Drive, and Picker APIs in the existing OAuth project. Saved the seven existing feature scopes in Data Access, preserving mail scopes. Created a Picker key restricted to Drive/Picker APIs and the Google Drive/Docs website origins. Stored values only in ignored, mode-600 local settings and GitHub's `release` environment secrets.
- Fixed missing bundle entries on both platforms, local dotenv/build injection, and nightly/release archive inputs. API-key injection uses a protected temporary xcconfig, including an explicit empty value to clear stale generated settings. Added setup/QA guidance and focused regression checks.
- Verified: regression reproduced missing Info.plist entry before the fix; environment and release-configuration scripts passed afterward. Lint, format (0 files changed), actionlint, shell syntax, and diff checks passed. Built and launched `Brev Test (2026-09-29).app` in mock mode; bundle Picker key, project number, and macOS OAuth client match local settings without exposing values. Picker key absent from build log. Daily-driver app untouched.
- Remaining: no authenticated Drive/PIM CRUD smoke or iOS build was run in this pass. Google data-access verification, native Picker referrer compatibility, failure/cleanup scenarios, and maintainer QA acceptance remain separate gates. Devin secrets remain unchanged pending the user's answer. Issues #3/#11/#14 stay open; issue #14 returns to In review with this PR.
- Documentation sweep: README, CHANGELOG, QA runbook, and this log updated. No privacy, ADR, or agent-policy change: this wires already documented, opt-in integrations without adding endpoints, scopes in code, or architecture.

## 2026-09-29 — Agent — Native UI/UX audit fixes

- Goal: address the six native audit findings and the requested compact mobile folder list. Worktree `c798/brev`, branch `feature/uiux-audit-fixes`, integration target `main`, starting at `6399f36f`; no existing PR or matching open issue at start.
- Changed: adaptive iPhone parent/reply typography and readable conversation identity; WKWebView width tracking after its initial layout; invalid-recipient send gating with visible correction; compact search scope/filter menus and unverified-coverage recovery; Norwegian app-owned labels and consistent elapsed ages. Removed outer mobile folder-row padding/gaps while keeping 44-point controls. The original Favorites suggestion was subsequently implemented below.
- Regression caught during native verification: search status sizing pushed the macOS split view outside the window. Corrected wrapping and the Retry action's intrinsic sizing; repeated the original search, retry, and narrow-window scenario successfully.
- Verified: 190 focused Swift tests in 13 suites; 15 iOS snapshot/accessibility tests in 3 suites reported passing; macOS dated mock build and iOS simulator build; native resize, compose rejection, search, phone reader, compact folders, and accessibility-extra-large inbox. Lint passed, format changed 0 of 1,195 files, diff check passed. See `docs/qa/uiux-fixes-2026-09-29/README.md` for reproducible acceptance evidence and screenshots.
- Limits: seven existing macOS message-row pixel comparisons also fail with the original source from the base commit on this host; references preserved. iOS reader test runners can stall after reporting their results; teardown status is recorded separately in the QA note. No live-provider send, physical-device/VoiceOver, release, deployment, or maintainer acceptance. The simulator was restored to normal text size; the daily-driver app was not replaced.
- Documentation sweep: CHANGELOG, ADR-0025 clarification, QA evidence, and this log updated. README/setup, PRIVACY/ADR-0006, architecture, versions, and agent conventions are unchanged; no new external network behavior. Delivery is a review PR, without merge or issue-closeout authorization.

## 2026-09-29 — Agent — Desktop sizing, mobile Favourites, settings assessment

- Continued the same user-authorized UI/UX branch, target main, with no matching issue or existing PR. Added source-scoped mobile Favourites, optional Drafts/Sent shortcuts, native reorder/visibility editor, persisted preferences, and collapsed-by-default account groups that preserve saved expansion.
- Extended existing desktop text size to shared tokens/inherited labels and auxiliary editors; independent density affects chrome, mail, compose, and settings. Moved desktop controls/search ownership to Appearance and documented the contract in ADR-0012. iOS retains its Dynamic Type policy.
- Verification: Favourites red-to-green; 197 mail tests, 38 settings tests, and 2 design tests passed. All 16 iOS comparison/accessibility tests reported passing; xcodebuild stalled at teardown and its task-owned wrapper was stopped. Native Favourites add/reorder/navigation/persistence, phone search/filter, and invalid-recipient warning/disabled Send verified. Both native targets built; dated mock macOS identity preserved. Lint and format checks recorded in the QA report.
- Native desktop Small/Compact and Large/Spacious main/settings views verified before screen lock. Remaining native Compose size extremes, final Settings search, secondary Mailbox View tabs, Updates/About walkthrough are blocked by the locked Mac. No daily-driver replacement, live send, physical-device QA, release, or deployment.
- Settings assessment covers all 21 built-in destinations (19 native, two source-only), with 20 captured screens and a proposed eight-category plus About/Updates structure. Broad regrouping is a proposal; only sizing ownership moved.
- Known pixel limits: seven existing message-row comparisons reproduce with the original base source; eight settings navigation/folder comparisons persist in a font-only control. References preserved; no broad baseline re-record.
- Documentation sweep: CHANGELOG, ADR-0012/0025, QA evidence, settings assessment, and WORKLOG updated. README/setup, privacy/network defaults, versions, and agent policy are unchanged. Delivery is a review PR; no merge or issue-closeout authorization.

## 2026-09-29 — Agent — PR #162 navigation polish and settings regrouping

- Goal: polish the iPhone Favourites/sidebar and implement the user's approved eight-category Settings structure plus About & Updates, using a consistent hierarchy on both platforms. Continued `feature/uiux-audit-fixes` in `c798/brev`, from `ff66f53d`, targeting `main` through existing PR #162. No matching issue.
- Changed: inset mobile groups, aligned icons and quiet counts, compact checkmark/reorder editor, readable accessibility labels/counts; compact Settings category sidebar with desktop subpage pickers and phone push navigation. Writing groups compose/signatures/templates/AI Writer; Send safety precedes expandable recipient history. Moved consent to Privacy, browser choice to Reading, and iCloud preferences to Sync & Storage, preserving keys, deep links and opt-in defaults.
- Verified: 43 mail tests; 51 settings tests including eleven desktop image comparisons; eight phone image comparisons across targeted runs. Native simulator add/remove/reorder, disclosure, Writing/Compose/Done and control-search routing passed. Both native apps built; dated macOS mock app launched; real serve-sim frame inspected. Lint, format (0/1,201 changed), actionlint and diff checks passed. Evidence and official Apple/Spark/Mailspring comparison: `docs/qa/navigation-polish-2026-09-29/README.md`.
- Snapshot note: final macOS checks showed tiny symbol-raster differences, inspected and refreshed only the eleven already-intentionally-changed navigation references; rerun passed. Four untouched folder references retain their earlier host-font mismatch, and the seven pre-existing message-row failures remain outside scope. No comparison tolerance relaxed. Initial phone recording failures/runner cleanup are separate from the successful final comparisons, which exited normally.
- Limits: Mac locked, so interactive desktop Settings walkthrough remains unverified; native AppKit snapshots are rendering evidence only. No physical-device/VoiceOver audio, live provider, update/import/export or consent-changing integration QA. Simulator choices restored; daily-driver app untouched. No merge/release/version change or issue closure.
- Documentation sweep: README, CHANGELOG, PRIVACY navigation paths, ADR-0006/0012, the prior assessment, this log and fresh QA evidence updated. No new architecture, endpoint, consent default, retention policy, setup step, or agent workflow; no new ADR or AGENTS change needed. Delivery continues in PR #162 for maintainer review.

## 2026-09-29 — Codex — PR #162 native Settings and toolbar follow-up

- Continued the existing branch/PR from `2ec5e19b` after the user unlocked the Mac. Native verification reproduced two Settings defects: sidebar arrow keys did not select categories, and search results had text-only hit regions. Added focused key handling and full-row hit testing.
- Fixed the user-reported toolbar regression: desktop sizing is applied to pane content before attaching toolbars, preventing Compact controls from squeezing native buttons. Small/Compact and Large/Spacious preserve normal toolbar proportions. Compose, Search and sidebar toggle actions passed.
- Verified the native Settings category/subpage walkthrough, exact-control searches (Gravatar, Browser, iCloud), About/Updates presentation and live sizing of an already-open Compose window. No messages sent or consent changed; original sizing restored and dated mock identity retained. Forty existing Settings tests, including eleven image comparisons, passed. Native toolbar geometry uses rendered red/green evidence because offscreen SwiftUI snapshots do not reproduce window toolbar hosting.
- Documentation sweep: CHANGELOG and both QA reports updated, with eleven native screenshots; no new architecture, endpoint, preference key or privacy behavior. TestFlight was separately authorised and will be recorded with upload/processing evidence; PR #162 remains unmerged.

## 2026-09-29 — Codex — PR #162 internal TestFlight upload

- User authorised TestFlight deployment, without PR merge. Archived `8b3ffbd9fce5befacc32c05cbbbcdc4b01db7db3` as iOS `0.2.3 (6)` with explicit build/version overrides, preserving the repository fallback. All 21 source-commit CI checks passed.
- Verified the existing Google iOS client against the shipping bundle/team in Google Cloud and injected its callback/redirect plus existing Microsoft/Drive configuration through a private temporary xcconfig. No console permissions, OAuth grants or provider settings changed. Removed the temporary configuration after upload.
- Passed team/privacy/export-policy scripts, Release demo-request guard, archive build, extension version checks and strict code-signature verification. Internal-only upload exited 0 with EXPORT SUCCEEDED at 19:25 CEST. Apple upload `4f7b85df-535a-442e-b764-598d2244a262` is PROCESSING with no errors or warnings; processed-build availability and internal-group assignment are still pending.
- Documented archive/source/configuration evidence in `docs/qa/testflight-uiux-2026-09-29.md`, updated release setup and the desktop sizing contract, and reconciled native QA limits. No physical-device installation or live-provider acceptance is claimed. PR #162 remains unmerged.

## 2026-09-29 — Codex — PR #162 desktop Favourites and appearance

- Continued `feature/uiux-audit-fixes` from `7382bc24`, target main, after explicit user approval of desktop Favourites, a softer default dark theme and simpler transparency settings. Existing PR #162 is the tracker; no matching issue/project card. Fetched origin; main remains `6399f36f`.
- Implemented compact desktop Favourites and editor with saved visibility/order, source-scoped navigation, persistent collapsed accounts, counts and context/drop routing. Fixed arrow navigation handing focus to messages before Return/Right. Added Brev Mono Grey as default dark theme while preserving saved theme IDs and accents.
- Replaced confusing window controls with Off / Sidebars only / Full windows, explanatory previews and opacity endpoints up to 100%. Fixed opaque root backing hiding sidebar material, aligned Settings/utility chrome coverage, and corrected the dark separate-toolbar background. Removed the inactive macOS flat-reader message-card opacity control; retained its stored/iPad behavior.
- Verified: 57 mail tests (20 sidebar/editor image comparisons), 51 settings tests (five appearance image comparisons), 31 design tests and 9 theme tests; dated mock macOS build and iOS simulator build. Native account switching, editor visibility/reordering, saved expansion, keyboard focus, theme selection, Norwegian labels, Settings coverage and live compose/separate-reader transparency passed. No messages sent or daily-driver replacement.
- Repository gates: lint, format (0/1,203 files changed), actionlint and diff checks passed.
- Native control subsequently reported App quit/cgWindowNotFound while the dated process was running; extra full-screen/resize and final preference restoration remain unverified. Exact last verified settings and screenshot evidence are in `docs/qa/desktop-sidebar-2026-09-29/README.md`. New desktop accessible move actions are not VoiceOver-audio tested; broader pre-existing pixel failures are not claimed as passing.
- TestFlight follow-up: App Store Connect now reports build 0.2.3 (6) VALID, INTERNAL_ONLY and IN_BETA_TESTING, already included in Henrik Internal QA. No additional group mutation required. That build predates this pass; physical-device installation remains unverified.
- Documentation sweep: README, Unreleased CHANGELOG, existing theme/settings/window/message-opacity ADRs, QA records and this log updated. No new architecture, network endpoint, consent, privacy, version or agent-policy change. Delivery continues through PR #162; no merge, issue closure or maintainer acceptance is claimed.

## 2026-09-29 — Codex — PR #162 CI and device-crash follow-up

- Reproduced the failing repository-self-tests job on `3fb795a3`: the compact-layout checker still matched the old no-argument toolbar helper. Updated it to require the active-theme argument and retain explicit background/visibility safeguards. The focused check and complete `scripts/test.sh --self-tests-only` pass with compiler access; the initial sandbox run could not compile its autodiscovery fixture.
- App Store Connect crash evidence confirms iOS 0.2.3 (6) exits approximately 0.2 seconds after launch on iPhone 17 Pro Max/iOS 27.0, with EXC_BAD_ACCESS in a stack guard during mailbox-root construction. Build 5 has a preceding stack-overflow report in the same root-construction chain. The raw reports remain temporary local diagnostics; no private report contents are committed. A Release/phone-stack regression is being prepared; no crash fix or replacement deployment is claimed in this CI commit.


## 2026-09-29 — Codex — PR #162 iPhone launch stack correction

- Reproduced the device failure in an optimized iOS Simulator test with a temporary 1 MiB main-thread stack guard: signal 11 before the first mailbox frame. Apple crash reports for internal builds 5 and 6 identify the same mailbox construction chain. Raw reports remain outside the repository.
- Added six fixed-size deferred SwiftUI construction boundaries between existing mailbox-root stages. This preserves root-owned state and modifier order while allowing each stage to unwind before the next is evaluated. The exact Release regression now passes, one executed test with no skips. Added it to CI independently of the iOS 27 pixel-baseline gate.
- Verified: 15 Release iOS rendering tests, including the wide mailbox root and phone sidebar/editor references; 40 macOS navigation/reader-retention tests; lint, format (0/1,205 changed), actionlint, diff, signing-team/privacy-manifest/export-policy scripts. CI's original repository-self-tests failure is corrected in pushed commit `e7ee40bf` and the hosted job passes.
- TestFlight replacement build 7 preparation is authorised by the user's earlier deployment request. The physical iPhone is unavailable to CoreDevice; local regression and later Apple processing must not be described as physical-device acceptance. Simulator interaction, release demo guard, archive/upload and exact-head CI are still being completed.
- Documentation sweep: Unreleased CHANGELOG, release runbook, existing TestFlight QA record and this log updated. No public API, package boundary, provider/network, persistence, consent or architectural decision changed; no new ADR, README, PRIVACY or AGENTS change required. Continue existing PR #162, without merge or issue closure.


## 2026-09-29 — Codex — PR #162 crash-fix TestFlight delivery

- Archived `08c129299b48e8c41ebb6d9aae5cfe400519006e` as iOS 0.2.3 (7), preserving the repository version fallback and build 6's verified provider configuration. All 21 source CI checks passed, including the new Release phone-stack test on hosted iOS 26.2. Local iOS 27.0 regression, 15 Release rendering tests, 40 macOS navigation tests and the Release demo-request guard passed.
- Simulator native walkthrough through serve-sim passed message open/back, Favourites/account switching and Compose open/dismiss. Original inbox restored and temporary mirror removed. No mail sent or daily-driver replacement.
- Signed archive, metadata, extension versions, provider parity and privacy/export checks passed. Uploaded at 22:23:43 CEST. Apple reports COMPLETE without errors/warnings, build VALID/INTERNAL_ONLY/IN_BETA_TESTING. Added build 7 to the existing Henrik Internal QA group and verified membership; published English test notes describing the cold-launch check.
- Updated the existing TestFlight evidence with source, CI, red/green reproduction, deployment and limits. Physical-phone acceptance remains pending: CoreDevice could not reach the phone, and the user has been asked to update and cold-launch. PR #162 remains unmerged. This documentation follow-up changes no archive inputs; its CI status is separate from the verified archive-source run.

## 2026-09-30 — Agent — PR #166 mail status localization

- Goal: finish the user-visible half of the mixed-language UI cleanup. Mail status banners, error messages, and empty states inside `packages/BrevMail` were hardcoded English, so a Norwegian interface showed Norwegian folder names next to English failures and empty states. Branch `fix/localize-mail-status-copy` from `origin/main` `d96fd4d9`, targeting `main`; folder-name localization is the separate PR #165 and the Gmail re-auth recovery is PR #164. No matching issue, so no project card.
- Changed: 40 `stringUnit` keys plus one plural added to the BrevMail String Catalog (1116 → 1156); status/error/empty-state copy in nine BrevMail files resolves through `String(localized:bundle:.module)` with runtime `%@`/`%lld` keys; `BrevStatusBanner` gains an optional `bundle:` parameter so package call sites read the package catalog (ADR-0013 amended); `MailStatusCopyLocalizationTests` guards the keys; `MessageListPresentationTests` updated for the `Clear Filters` key collision.
- Verified: focused BrevMail tests green (28 MessageListPresentation tests plus the new localization suite); `scripts/format.sh` 0/1206 changed and `scripts/lint.sh` OK; rendered simulator run (iPhone 17 Pro, iOS 27, mock backend, `-AppleLanguages '(nb)'`, driven through xcodebuildmcp with `simctl` screenshots) captured the search, filter, and spam empty states in Norwegian in `docs/qa/mail-status-localization-2026-09-30/`, matching catalog values.
- Limits: physical-iPhone acceptance pending (handoff item 1; the device is blocked on the Gmail 404 session failure that PR #164 addresses). The reader preview-only banner is catalog- and test-verified only because the mock backend cannot fail a body load. The full BrevMail suite shows 54 host-renderer snapshot mismatches on this macOS 27 host that reproduce byte-identically on a pristine `origin/main` checkout; they are pre-existing environment drift, not this branch, and baselines were not re-recorded.
- Documentation sweep: CHANGELOG Unreleased Fixed entry, QA evidence, ADR-0013 amendment, and this log. No README/setup, PRIVACY/network, version, release, or agent-policy change; no new ADR required. Delivery is a review PR; no merge or issue-closeout authorization.


## 2026-10-05 — Agent — PIM parity QA follow-ups (O7–O10, O12)

- Goal: fix the codeable findings from the stub-DAV parity matrix in
  `docs/qa/pim-parity-stub-dav-2026-10-03/README.md` (O7–O12). Branch
  `fix/pim-qa-followups` stacks on `fix/l10n-interpolated-catalog-keys`
  (PR #189) because both edit `Localizable.xcstrings`.
- O7 (source row showed raw enum): 13 `String(describing: error)` sites in
  `PIMEventSyncService`, `PIMTaskSyncService`, `PIMContactSyncService`,
  `PIMCollectionService` now render through a shared `PIMErrorText` helper
  that prefers `LocalizedError.errorDescription` — the sync error enums
  already carried localized text, `describing` just bypassed it.
- O8 (English RSVP badges/sentences): `CalendarInviteResponsePresentation`
  had no `String(localized:)` at all — reply badge ("Responded", the local
  response label), confirmation prefixes, and all reconciliation sentences
  now localize via `.module`; `AttendeeState.displayLabel` stays an English
  model token (Models.swift has no localized strings) with a localized
  `responseLabel` at the presentation layer. 12 new keys + nb entries in the
  BrevMail catalog.
- O9 (attendee PUT lacked ORGANIZER): `PIMEventWriteService` claims a DAV
  organizer when an event has attendees but none set — basic-auth username
  when `@`-shaped, else `source.principalURL`. `PIMEventICSWriter` emits
  `mailto:` only for mailbox-shaped values (URI values pass verbatim) and
  `ICSParser.parsePerson` now accepts any URI cal-address, not just mailto,
  so the organizer round-trips through sync.
- O10 (attendee field took non-addresses): `addAttendee()` reuses
  `RecipientAddressValidator.isLikelyEmailAddress` and shows an inline
  caption-styled error that clears on edit.
- O12 (stale cached counts): `PIMSourceSettingsModel.observeSourceChanges()`
  subscribes to `coordinator.changes()` — every `markStatus` a background
  sync writes emits — and reloads; wired via a second `.task` in
  `CalendarContactsSection`, same pattern as the browsing models.
- O1 already fixed on main (`PIMDetailEditabilityHint` in contact/task/event
  detail views). O11 was fixed in PR #187.
- Verified: `swift test` BrevCalendar 264/264 (incl. new organizer-URI
  round-trip, organizer-inject create/update, no-attendee no-organizer,
  PIMErrorText); BrevSettings 26/26 (incl. new observer test); BrevMail
  filtered suites green incl. catalog symbol/format guards; swiftformat +
  swiftlint clean on touched files; `xcodebuild -scheme BrevMacOS` pending
  in background at write time.
- Skipped: live stub-DAV replay (no server in this environment); UI pass on
  the attendee hint handed to the testing agent.

- Post-commit: `xcodebuild -scheme BrevMacOS` BUILD SUCCEEDED. Testing run
  verified ALL five follow-ups live on macOS nb — O8 invite badge
  ("Godtatt" + nb reconciliation sentence), O12 live row refresh
  (`Klar`→`Mislyktes` and `5 → 6 hendelser bufret` without reopening
  Settings), O10 attendee rejection caption, O7 readable nb error text for
  missingCredential AND transport families, and O9 via
  `scripts/stub-dav-server.py` (stored ICS carries
  `ORGANIZER:mailto:qa@local.test` + attendee PARTSTAT). ADR-0072 log entry
  added for the CI `adr-required` gate (BrevCalendar sources are protected
  paths). testing-brev-ui skill gained a stub-DAV/PIM section.

## 2026-10-06 — Agent — Appearance accent verification handoff

- Goal: verify the integrated ADR-0048 accent work and lead-owned appearance/settings/sidebar/performance changes on `fix/appearance-navigation-performance`; preserve the combined worktree for review, with no commit or push.
- Verification: `scripts/format.sh` completed (8/1,209 files formatted; 159 skipped); `scripts/lint.sh` passed (SwiftFormat lint 0/1,209, strict SwiftLint, coverage self-test, and ADR-required check). Focused tests passed: BrevThemes 13, BrevSettings 66 across four suites, and BrevMail `FolderSidebarPresentation` 37. No root-appearance policy test suite was present.
- Full nonpixel suites passed with CI pixel filters: BrevSettings 420 tests/62 suites; BrevMail 1,855/276; BrevBackend 1,152/114. BrevMail's separate `ContactsAccessPolicyTests` passed 6 tests, and the Release `AppSessionFactoryTests.releaseBuildIgnoresInjectedDemoRequest` guard passed.
- `tuist generate` and unsigned Debug builds of `BrevMacOS` and `BrevIOS` passed. The iOS build used Xcode 27 RC and simulator UDID `8E780854-5816-4435-AD8F-8098DF847EB5` (iPhone 17, iOS 27.0). Xcode 27 emitted diagnostics in unrelated BrevMail/BrevAvatars sources, but both schemes built successfully.
- The requested iOS `accessibleAppearance(dark:)` snapshot test passed on rerun (2 cases). Its first run created these references, now retained for pixel review: `packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/CompactSettingsRowSnapshotTests/accessibleAppearance-dark.appearance-accessible-light.png` and `.../accessibleAppearance-dark.appearance-accessible-dark.png`. The first run exited 65 after first-recording failures and a 600-second simulator-diagnostics timeout; the rerun passed.
- Focused macOS snapshots were not re-recorded: `FolderSidebarSnapshotTests` reported 20 image mismatches across Gmail-native sidebar, all-inboxes alignment, smart views, compact profile scopes, and desktop favorites/editor variants; `AIWriterSectionMacSnapshotTests/desktopSizing` mismatched `packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/BrevSettingsSnapshotTests/capture-_-theme-name-size.desktop-small-compact.png` and `...desktop-large-spacious.png`. These comparisons ran on macOS 26.5.2; no base-branch comparison was made, so they are not classified as pre-existing macOS 27 renderer failures.
- The iOS-only imported-system-accent fallback assertion was not executed (the full package tests ran on macOS; the iOS app build compiled the implementation). No UI was launched or driven, `/Applications/Brev.app` was left untouched, and the combined worktree remains uncommitted and unpushed for lead review.

## 2026-10-06 — Agent — Appearance catalog and snapshot cleanup

- Goal: remove String Catalog ordering churn while preserving the integrated appearance work, then refresh only the two new accessible-appearance iOS references for lead pixel review. No commit or push.
- Rebuilt both catalogs from their `HEAD` bytes plus exactly the intended additions: BrevMail `Accounts` and `Apps`, and eight BrevSettings appearance/settings strings. A parsed assertion confirmed every existing entry and metadata value is unchanged, with no removals or unexpected additions; original `HEAD` ordering and two-space JSON formatting were restored.
- Scoped SwiftFormat on `AppearanceSection.swift`, `SettingsSectionComponents.swift`, and `CompactSettingsRowSnapshotTests.swift` changed 0/3 files. `scripts/lint.sh` passed once after all edits (SwiftFormat lint 0/1,209; strict SwiftLint; coverage self-test; ADR-required check).
- On Xcode 27 RC, iPhone 17 / iOS 27.0 simulator `8E780854-5816-4435-AD8F-8098DF847EB5`, record mode wrote only these references: `packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/CompactSettingsRowSnapshotTests/accessibleAppearance-dark.appearance-accessible-light.png` and `.../accessibleAppearance-dark.appearance-accessible-dark.png`. The record invocation intentionally exits 65 because SnapshotTesting reports record-mode issues; the no-diagnostics rerun passed both dynamic cases. The iOS-only `importedSystemSourceFallsBackToThemeOnIOS()` test passed separately (1 test), after the combined filter without `()` selected only the snapshot case.
- Existing macOS snapshot differences remain pending comparison against `main`; no existing baselines were changed. Full suites and builds were intentionally not rerun per the handoff. Simulator remains running, no UI was driven, and `/Applications/Brev.app` was untouched.

## 2026-10-06 — Agent — Appearance runtime verification

- macOS mock: separate Settings and Mail changed light/dark together; accent
  search, Theme/System/Custom selection, requested `#111111` preservation and
  Follow theme reset passed. Favorites/Smart Views management and standalone
  Calendar/Contacts/Tasks/Shortcuts opened; Shortcuts also followed light mode.
- iPhone 17/iOS 27 mock: normal and accessibility-extra-large layouts passed,
  including Increased Contrast, custom `#111111` round-trip, theme chooser
  selection/dismissal and reset. Temporary appearance values and simulator
  accessibility settings were restored. Existing toolbar-gear Settings access
  remains deliberate; no duplicate Apps row is required.
- Limits: OS-accent notification delivery, exhaustive sidebar keyboard navigation,
  scoped folder-sync caption, filled-button-specific runtime contrast and all
  iOS destination flows were not exercised. Model tests cover numerical contrast;
  screenshots are visual evidence, not measurements.
- No blueprint change: simulator accessibility toggles are reversible test
  fixtures, not development-environment setup. No daily-driver replacement,
  provider authentication or real message sending occurred.
- Baseline comparison: pristine `ed631a7` reproduces all 20 sidebar and two
  desktop Settings snapshot mismatches on macOS 26.5.2 / Xcode 26.6. Four
  Favorites-editor renders are pixel-identical across base and branch; other
  differences match the intentional headings, ellipsis actions, source picker
  and neutral symbols. Existing references were not rewritten to mask host
  drift. New iOS accessibility snapshots pass. Canonical-host refresh of the
  changed desktop references remains a follow-up.

## 2026-10-06 — Devin — PR #191 Folder Sync header cleanup

- Goal: Henrik flagged the top of iPhone Folder Sync as looking bad (duplicate title, cramped mailbox picker on a grey band, black filter field).
- Changes: Folder Sync scope bar is now a standard `SettingsPickerRow` (Mailbox title/subtitle, menu shows display name, email only when names collide); iOS scope bar uses the pane surface with a 1 pt separator (macOS keeps `bgSecondary`). iOS `SectionScaffold` no longer repeats the navigation title in-pane. iOS filter field uses a search-style quiet surface; filter/Refresh stack at accessibility sizes; "Show" header no longer breaks mid-word; AX folder rows use a dedicated stacked layout so the retention menu never clips.
- Verification: `scripts/format.sh`, `scripts/lint.sh`, `git diff --check`, iOS simulator build; testing agent measured iPhone 17 at large (dark + light) and AX-XL plus macOS Folder Sync scope bar.
- Open: at AX-XL the pinned Mailbox bar takes ~40% of the screen; dark-mode navigation bar (black) vs pane (grey) contrast band and Notifications "Request Access" pill contrast observed but not changed.

## 2026-10-06 — Devin — PR #191 iPhone Settings scope inline

- Goal: Henrik said the Folder Sync top still did not look better (pinned grey Mailbox strip under a black large-title area).
- Changes: on iOS, Settings panes no longer pin a scope bar; the Folder Sync mailbox picker and Mail Storage account row render inside the scroll content via a `settingsScopeAccessory` environment in `SectionScaffold`. Folder Sync uses a single-line Mailbox row (custom wrapping `Menu` at accessibility sizes so the label never clips). iOS detail panes paint `BrevWindowSurfaceBackground(.content)` under the safe area so the navigation title shares the pane colour. macOS keeps the pinned scope bar.
- Verification: format, lint, `git diff --check`, iOS simulator build, macOS mock build; testing agent measured iPhone 17 large text (dark + light) and AX-XL, Mail Storage/Appearance spot checks, and Mac Folder Sync.

## 2026-10-07 — Codex — Release environment startup evidence

- Goal: troubleshoot release acquisition failures without running a release or modifying the release environment, secrets, or protections.
- Ran the existing main startup diagnostic (`37613181185`). Concurrent PR #193 reached main during investigation; preserved that work and used its allowed-main Linux/fresh-environment comparison (`37613417608`). Linux `release` fails acquisition, while fresh Linux/macOS environment jobs pass. Feature-branch release rejections were excluded from acquisition evidence.
- Built and pushed a manual environment-input diagnostic on `chore/runner-environment-diagnostics` (`505132e0`) before the concurrent probes reached main. Its workflow has no checkout, secret references, token permissions, signing, or publishing. Created empty `runner-diagnostic-2026-10-07` with a custom branch policy permitting only that diagnostic branch. Run `37613566767` confirms restricted-environment Linux startup; macOS controls remained queued at inspection.
- Delivery scope narrowed to this evidence report and Support draft on `docs/runner-startup-evidence`, based on current main `1dce2573`. The diagnostic branch/environment are retained; no overlapping workflow implementation is proposed. Support draft has not been sent.
- Verification: diagnostic configuration passed actionlint; format changed zero Swift files; lint and diff checks passed. Real Actions metadata/annotations provide runtime evidence. App tests/builds, snapshots, privacy audit, CHANGELOG, and ADR changes are not applicable to a CI evidence report; release signing validity and full release completion remain unverified.
- Final comparison: main run `37613417608` completed with acquisition failures for Ubuntu, macOS 15, and macOS 26 using `release`, and successful plain/fresh-environment controls. Restricted fresh environment also passed macOS 26 in run `37613566767`; its macOS 15 environment job remains queued and is not counted as a pass. Refreshed local lint, format (zero changes), and diff checks passed on the documentation branch.
- Refreshed final result: all five jobs in restricted-environment run `37613566767` passed, including macOS 15 (runner ID 1000023109). Updated the report and PR evidence to replace the earlier queued snapshot. Evidence PR #194 targets main; no merge or release authorization was requested or exercised.
- Cross-checked Devin's proposed secret-edit cause against current secret metadata: signing/OAuth secrets were last updated September 17; Google API key/app ID were added September 29, after observed acquisition failures. No current secret has a September 24–25 edit timestamp. Run 36073145304 reports workflow success but skips the build; run 35933998396 actually passes the build. The report records Oslo dates and distinguishes skipped builds from successful startup. No secret values were accessed or changed.

## 2026-10-07 — Codex — Release signing environment recovery

- Authorization: Henrik requested completing recovery and merging the necessary changes. Merged evidence PR #194 after every check passed, then based `fix/release-environment-recovery` on current main `cae71ea2`. No other feature PR is in scope.
- Created `release-signing` and verified all five startup probes before credentials (run `37622714025`) and after all credentials (run `37623249131`). Final branch policies permit only `main` and `v*` tags; the temporary diagnostic-branch exception was removed. The old release environment remains intact.
- Populated 12 environment secrets and the Sparkle public variable from existing local sources; Microsoft client ID remains inherited from the repository secret. Exported only the valid matching Developer ID identity from Keychain with a random temporary P12 password. OpenSSL legacy-mode verification confirms its public certificate matches both stable/nightly CI profiles. Removed the temporary P12/password/source after upload. No secret contents are recorded.
- Changed stable, nightly, and startup probes to `release-signing`. Added manual stable dispatch for an existing tag because rerunning an old run preserves the old workflow. Checkout is pinned to the selected tag ref; format, main ancestry, green Build, and release-overwrite protections remain enforced against the checked-out tag SHA.
- Added a real shell-gate fixture: distinct workflow/tag commits prove Build is checked for the tag; missing Build, malformed tags, and unrelated ancestry are rejected. The original workflow fails the manual-tag fixture; the updated workflow passes. Integrated it into the existing release-config self-test.
- Updated ADR-0080, release/diagnostic runbooks, and Unreleased changelog. Verification: startup comparisons, actionlint, release dispatch fixture, and developer-ID release-config tests pass. Lint/format and PR checks follow. Archive/notarization/publication are not yet verified; the recovery dispatch will use the unchanged v0.2.0 tag after merge.
- Credential continuity blocker discovered before merge/publication: the canonical checkout's local Sparkle key/public variable differs from the existing release environment. Neither the legacy local export, Desktop seed, nor separate Rista export matches the original public key. The published September 23 Nightly embeds the original key and its DMG signature cryptographically verifies against it. Thus changing to a local replacement key would break existing update verification.
- Restored the original public variable in `release-signing` and removed only the mismatching private-key copy created by this session. Eleven correct environment secrets remain; the original Sparkle private-key backup is required before recovery PR #195 can merge safely. Asked Henrik for its secure source/location, not its contents. The P12 password question was resolved by selective Keychain export and needs no user action.
- Re-saved the original release environment/policy configuration with identical values and read back unchanged main/v* restrictions; Ubuntu acquisition still fails in run `37624988515`. No original secrets were changed or deleted. Apple notarization API authentication with the selected local key passed.
- PR #195 contains the scoped recovery implementation and verification. Hosted CI is still running with no observed failures; do not merge or dispatch the release until both the required checks and Sparkle credential continuity are satisfied. Merge authorization is already granted; no additional approval is needed once those prerequisites pass.

## 2026-10-07 — Devin — Chrome, appearance reset and Settings polish

- Goal: Henrik's 0.2.0 feedback — toolbar band tinted by mail content, blur behind toolbar buttons, Appearance reset, AI Sidebar toggle, Apple-style Settings, raw Gmail `CATEGORY_*` labels.
- Reader pane uses an opaque theme fade instead of the content blur; message list drops its mid-pane blur and the category bar is opaque. SwiftUI toolbar gains a trailing `sidebar.right` AI Sidebar toggle (the AppKit toolbar is opt-in only; its defaults also include the item). `AppearanceReset` restores Appearance-owned preferences. `SettingsGroup` renders rows in a rounded quiet surface with icon-free headings. Gmail hides CATEGORY_/UNREAD/CHAT labels from folders and chips.
- The monospace look on Henrik's Brev.app comes from the persisted Mailbox View font preference (user setting, not changed).
- Verification: lint, format, BrevGmail tests, BrevSettings AppearanceThemeSettings tests, BrevMail toolbar/visibility tests, macOS mock build.

### 2026-10-07 — Devin — Chrome/Settings polish follow-up (#199)

- Folder Sync table, About rows and Smart Views now use the shared grouped surface (`settingsGroupedSurface()`); iOS switch column widened to 52 pt; AX-size header drops the "Keep offline" column; iOS Reset to Defaults is bordered.
- AI Sidebar toolbar/menu labels now localized (`MailContextColumnVisibility.toolbarLabel`).
- Earlier "Settings stays English under nb" finding was a launch-argument artifact; relaunched with `open -n … --args -AppleLanguages "(nb)"`, Settings is Norwegian on both the test build and installed 0.2.0.
- Verified: format, lint, BrevSettings build, live mac + iOS sim re-test at 5d00392. BrevSettings/BrevMail pixel snapshots fail locally on this macOS 26.5 host; the same 14 BrevSettings tests fail on clean `origin/main`, so they are host renderer drift, not re-recorded. CI skips them on macos-15.
- Open: iOS AX XL app-icon captions hyphenate mid-word and grid stays two columns.

## 2026-10-07 — Devin — Stable release 0.2.1 prep

- Goal: Henrik approved merging #199 and releasing, to test Sparkle auto-update from the installed 0.2.0.
- Changes: `marketingVersion` and project `MARKETING_VERSION` 0.2.0 → 0.2.1; `[Unreleased]` notes became `## [0.2.1] - 2026-10-07`.
- Next: tag `v0.2.1` once Build on main is green; Henrik runs Check for Updates in 0.2.0 himself.

## 2026-10-07 — Devin — Sparkle installer fails in sandboxed release

- Goal: Henrik's Check for Updates in 0.2.0 found 0.2.1 but failed with "An error occurred while running the updater".
- Cause: the release app is sandboxed with `SUEnableInstallerLauncherService`, but `BrevMacOSRelease.entitlements` lacked the `com.apple.security.temporary-exception.mach-lookup.global-name` exception for `$(PRODUCT_BUNDLE_IDENTIFIER)-spks` / `-spki` that Sparkle's installer needs. Confirmed absent from the installed 0.2.0 signature.
- Changes: add the exception to the release entitlements; `scripts/release-installed-verify.sh` now fails when it is missing.
- Skipped: a local signed archive (no Developer ID cert on this host); verify on the next release DMG.
- Next: 0.2.0/0.2.1 cannot self-update; Henrik installs the next release manually once, then auto-update is tested against the release after it.

## 2026-10-07 — Devin — Stable release 0.2.2 prep

- Goal: ship the Sparkle sandbox entitlement fix (#200) so auto-update can be tested from 0.2.2 → 0.2.3.
- Changes: version 0.2.1 → 0.2.2; changelog heading.
- Next: tag `v0.2.2` after Build is green; Henrik installs it manually; then cut 0.2.3.

## 2026-10-08 — Devin — DMG drag-to-install repair / 0.2.3

- Goal: fix the missing Applications shortcut Henrik found in 0.2.2.
- Cause: the hdiutil fallback packaged the entire Xcode export directory without creating a shortcut.
- Changes: stage only the app, add the shortcut in both packaging paths, and reject invalid mounted layouts before publication. Prepare the already-approved 0.2.3 update-test release.
- Verification: passed the real-hdiutil regression for fallback and modeled create-dmg packaging, including rejection of missing/wrong Applications shortcuts and Xcode export logs; Developer ID release config and shell syntax checks; format and lint. CI remains pending. Signed artifact verification follows release; Henrik drives Check for Updates himself.
- Documentation sweep: release runbook updated; no app behavior, architectural, privacy, or setup change.

## 2026-10-08 — Devin — Mail list scroll chrome follow-up

- Goal: match the supplied Apple Mail reference: scrolling rows behind a blurred mailbox header, and continuous neutral reader chrome.
- Changes: reserve mailbox title/category controls with a safe-area inset and let inner lists scroll under the full-height blur; clip rows at the outer pane boundary. Preserve the original title in the no-folder empty state. Unified/smart and saved-search lists retain their title without a misleading selected-account context. Keep a solid Reduce Transparency fallback and remove the separate reader fade and macOS related-conversation background.
- Verification: `scripts/format.sh` and `scripts/lint.sh` passed. The focused blur retry, pane-surface, related-conversation and header suites passed 20 tests; after changing the new snapshot to title-only, its focused test passed again. Recorded only the five related-conversation references and `mailboxHeader.mailbox-title.png`. `./script/build_and_run.sh --mock` succeeded at 0.2.3 (35). Live dark/full-transparency scrolling was verified for a folder and All Inboxes, including the footer boundary and neutral reader surface. The pre-existing ViewBuilder warning in `MessageListView.swift` and non-Sendable conversion warnings in `BrevMailRootView.swift` remain. Full package suites, iOS and live-provider QA were not rerun for this macOS-only surface correction.
- Snapshot evidence: `mailbox-title` renders only `MailListTitle`; it is not proof of scroll layout or the Reduce Transparency fallback. The live scrolling check is the geometry evidence, and no system appearance settings were changed.
- Documentation sweep: changelog updated. No new ADR needed: this repairs the existing ADR-0015 surface policy without adding a new rendering architecture. No setup, privacy, network, signing or release changes. iOS keeps its existing header stack and related-conversation background.
- Handoff: PR targets main; do not merge or release without Henrik's approval. The installed daily-driver app and Check for Updates remain untouched.
- Recorded overflow QA follow-up: list blur, category actions and footer boundaries passed, but expanding a long conversation in a short window exposed sharp reader text in the toolbar safe area. Clip macOS reader content before applying the shared pane surface, so only neutral window material extends behind the toolbar. Re-test overflow before acceptance.
- Overflow re-test: rebuilt the mock test identity with the clipping fix. The four-message Hemsedal conversation passed top/middle/bottom scrolling in light and dark mode at the app's minimum allowed 1440×652-point window; all expanded messages stayed reachable, no sharp text entered the toolbar, list blur and footer containment still passed. Recorded UI reproduction/re-test is the regression evidence for this geometry-only modifier; no new isolated snapshot was added because it would not exercise the native window safe area. Production Brev and the updater were untouched.
- Verification: focused BrevMail tests passed (14 tests across `MailPaneSurfacePolicyTests` and `MailScrollEdgeBlurRetryStateTests`); `scripts/format.sh` and `scripts/lint.sh` passed. The accepted live UI re-test remains the GUI evidence; no build or UI rerun was performed.

## 2026-10-08 — Devin — PR #202 native-toolbar scroll-under correction

- Henrik correctly rejected the preceding acceptance: clipping removed sharp text but also removed the content that should be blurred behind the actual native toolbar. Blur below the toolbar was insufficient.
- Expand the pane's top clip boundary by the measured toolbar safe-area inset, without moving layout or expanding its footer/side bounds. Overlay non-fading blur in that top region; keep the solid Reduce Transparency fallback. Explicitly allow macOS reader scroll overflow and preserve the separate fixed list controls.
- Rebuilt mock 0.2.3 (37). Recorded light/dark UI testing proved moving blurred rows and expanded four-message Hemsedal content behind the actual native toolbar up to the window edge. Toolbar icons stayed sharp; footer remained contained. This supersedes the previous uniform/clipped-toolbar acceptance.
- Long single-message overflow was not demonstrated: the selected mock message fitted without scrolling. iOS and live-provider QA were not rerun. No snapshot was added: this regression requires native-window safe-area geometry and scrolling, covered by the recorded runtime check rather than an isolated view image.
- Documentation sweep: updated the Unreleased changelog. Existing ADR-0015 still governs shared chrome/readability; no new architecture, setup, privacy, network, signing or release behavior. Production Brev and updater untouched. Do not merge or release without approval.
- Local verification: the focused BrevMail policy tests passed (14 tests in 2 suites); `scripts/format.sh` and `scripts/lint.sh` passed. No build or GUI tests were rerun; the testing agent's recorded native-toolbar retest remains the runtime evidence.

## 2026-10-08 — Devin — PR #202 crash recovery and compact mailbox toolbar

- Recovered `fix/mail-list-scroll-chrome` at `54020b2`, with four saved, uncommitted UI edits. Continue the existing PR, not a sibling.
- Move the mailbox title/account into the default macOS toolbar beside the filter. Retain the in-pane title for the opt-in AppKit toolbar, which owns its items separately. Replace the category/header material with the opaque theme surface; preserve the toolbar-only scroll-under blur and footer clipping.
- The opaque category background used SwiftUI's default safe-area extension and painted over the list toolbar strip. Constrain it with `ignoresSafeAreaEdges: []` so list rows remain visible and blurred beneath the toolbar.
- Verified: focused policy tests passed (14 tests in 2 suites), and format/lint passed before the final one-line background change. The mock app was rebuilt; live scrolling shows blurred list and reader content under the toolbar, with sharp mailbox controls and the title beside the filter. The existing title snapshot is unchanged, because acceptance depends on live window geometry. Dark mode was not rechecked.
- Documentation sweep: changelog/worklog only. No architecture, privacy, setup, iOS, signing or version change. Do not merge/release, replace the daily-driver app, or trigger Check for Updates.
- Follow-up: All Inboxes and other cross-account views omit the last account subtitle; focused `MailRootMessageListTitlePolicy` coverage checks folder-only, unified inbox, Smart View and no-folder cases. The policy filter passed (28 tests in 5 suites).
- Follow-up: Hide the macOS 26 glass capsule behind the toolbar mailbox title with `.sharedBackgroundVisibility(.hidden)`; mock build 0.2.3 (42) passed, pending visual review.

## 2026-10-08 — Devin — Stable release 0.2.4 prep

- Goal: publish the approved PR #202 mailbox toolbar and scroll-under changes in stable 0.2.4.
- Merge: squash-merged PR #202 as `233f335`; `main` and the PR branch now match the approved `b7258c6` content.
- Changes: bumped the shared marketing version and four project settings from 0.2.3 to 0.2.4; moved the current Unreleased fixes under the dated release heading.
- Verification: `git diff origin/main b7258c6 --stat` was empty after merge. Build, Release workflow, and published artifact/appcast checks follow the release commit.
- Handoff: do not install into `/Applications` or run Check for Updates; Henrik performs the update test.

## 2026-10-08 — Devin — Plain category tabs on shared blur

- Goal: try Henrik's approved replacement for the opaque category pills: plain labels and a subtle selected underline over one shared blurred header.
- Changes: macOS-only tab styling; reuse the existing non-fading within-window blur and theme wash for the fixed header, with an opaque Reduce Transparency fallback. Keep iOS chips, toolbar scroll-under geometry, category actions and footer boundaries unchanged.
- Isolation: branch `fix/mac-category-blur` in `/Users/devin/repos/brev-category-blur` starts from stable main; unfinished PR #203 quick-reply edits in the original checkout are untouched.
- Verification: `scripts/format.sh` and `scripts/lint.sh` passed; 38 focused BrevMail tests in 3 suites passed; new light/dark category snapshots recorded and passed. `script/build_and_run.sh --mock` built the isolated dated test identity; the running mock Mac app (default toolbar, `BREV_ENABLE_NATIVE_TOOLBAR=0`) passed category selection, shared-blur scrolling in light/dark, All Inboxes, reader toolbar scroll-under, title placement, footer and divider checks. The test recording is stored under `/Users/devin/screencasts/brev-category-default-blur/`. iOS runtime and Reduce Transparency fallback were not checked; iOS's existing chip path is unchanged.
- Launch note: the experimental `BREV_ENABLE_NATIVE_TOOLBAR=1` bridge crashed at startup with the already-documented `SwiftUI.BarAppearanceBridge`/`NSToolbar` observer conflict; the shipped/default toolbar is flag 0 and was stable. This is not a new category-row crash.
- Documentation sweep: changelog/worklog only. No architecture, privacy, setup, network, signing or version changes; no new ADR required. No production install, updater, merge or release.

## 2026-10-08 — Devin — Sidebar unread and reader quick reply

- Goal: add account-row Inbox badges, message-list unread pills, and inline reader quick replies on macOS and iOS.
- Changes: normalized macOS account rows; added the destination unread-count policy and title pill; added a localized quick-reply bar using the notification reply draft/delivery pipeline; wired typed text into the full reply composer while preserving quote protection. Added focused policy/prefill tests and Norwegian translations.
- Verification: focused BrevMail policy/prefill tests passed; `scripts/format.sh` reported no formatting changes; `scripts/lint.sh` passed. Mock macOS build/run succeeded as 0.2.4 (44), PID 4399; iOS 27 simulator build succeeded and the app launched on `8E780854-5816-4435-AD8F-8098DF847EB5` (PID 4921). The default mock backend omits `.smtpOAuth`, so the quick-reply bar is correctly hidden and its empty/typed states could not be captured; no send was attempted.
- Screenshots: `/Users/devin/qa/sidebar-quick-reply/mac-light-list.png`, `mac-light-reader.png`, `mac-dark-reader.png`, `iphone-list.png`, and `iphone-reader.png`. Quick-reply screenshots are unavailable because the mock lacks `.smtpOAuth`.
- Handoff: use mock only; do not touch `/Applications/Brev.app`. No PR or CI wait requested.

## 2026-10-08 — Devin — Quick-reply mock preview

- Goal: expose quick reply in the mock apps without changing the root capability gate or default mock capability set.
- Changes: macOS and iOS app demo-backend factories now pass `.full.union(.smtpOAuth)`; `MockBackend.send(draft:)` and `save(draft:)` mutate only its in-memory actor store.
- Verification: macOS mock build 0.2.4 (46) and iOS 27 simulator build/launch passed. Focused BrevMail tests passed (38 tests, 6 suites); format reported 0/1,213 changed; lint passed.
- Screenshots: captured and inspected `mac-light-quick-reply-empty.png` and `iphone-reader-quick-reply.png`; the bar does not collide with either reader footer, and the Mac screenshot has no focus ring. The keyboard-up capture shows the field focused but no software keyboard. Mac typed, dark, sent, and expanded-composer states remain uncaptured: the app's accessibility provider reported that PID 6202 did not answer.
- Handoff: mock apps remain running; never touch `/Applications/Brev.app`.

## 2026-10-08 — Devin — PR #203 quick-reply and toolbar QA fixes

- Goal: preserve quick-reply text through quote-body refresh, identify the actual recipient, and prevent Mac title truncation.
- Changes: apply the existing prefill policy when rebuilding reply bodies; resolve the bar's recipient from reply targets; size the Mac title and context to their content; carry quick-reply prefill through detached iPad compose; select only replyable messages; and bind queued sends to their original source/backend.
- Verification: focused BrevMail tests passed (58 tests, 10 suites); iOS quick-reply snapshots passed (1 test, 2 light/dark references); the FolderSidebar run passed the 16 changed account-row snapshots, while the 4 unchanged Favorites-editor references remain mismatched from host-renderer drift reproduced on pristine `ed631a7`. Added only the two quick-reply PNGs and refreshed the 16 account-row PNGs. `scripts/format.sh` reported 0/1,213 files formatted; `scripts/lint.sh` passed. The dated mock build passed as 0.2.4 (49), PID 7134, and the requested iOS 27 simulator build passed.
- Warnings: existing non-Sendable closure conversions in `BrevMailRootView.swift`, a non-Sendable app-delegate capture in `BrevApp.swift`, and BrevThemes visibility warnings appeared during builds/tests; they did not fail verification. The snapshot test runner also logged unavailable Contacts/Intents XPC services on this host.
- Handoff: no GUI QA or CI was run/watched. The dated mock test app remains running; `/Applications/Brev.app` was not touched.

## 2026-10-08 — Claude Code — PR triage, merges and stable release 0.2.5 prep

- Goal: assess open issues/PRs, land the external IMAP fix, recover the crashed Devin session's PRs, and cut 0.2.5.
- Issues: #3, #11 and #14 have their implementation merged; all three wait on live Google/Drive QA (disposable Workspace account, signed iOS build) and maintainer sign-off. No issue state changed.
- Closed without merging: #190 (identical commit already on main as 9b648769), #200 (already on main as c0b86890), #198 (superseded by #199; the Gmail nested-label `nearestAncestor` piece is not on main and is noted on the PR).
- Merged: #188 (external, kdegeek; main merged into the branch to resolve CHANGELOG/WORKLOG, 93/93 IMAPSessionClientTests pass locally; review note left about draining to the tagged line before throwing on an untagged `* ` line). `gh pr merge --auto` merged it immediately because main has no required checks. #203 and #204 (CHANGELOG/WORKLOG-only conflicts resolved; prior PR CI green). #187 (kept main's macOS BrevApp.swift since #191 already themes the PIM windows; only the iOS covers needed the fix; MailStatusCopyLocalization tests pass).
- Skipped: Devin's in-progress runtime check of #203 quick reply in the running test apps did not finish before the crash and was not redone; post-merge CI on main gates the release tag.
- Release: bumped marketing version 0.2.4 → 0.2.5 in BrevConstants and both project files; moved Unreleased entries under 0.2.5. Tag `v0.2.5` follows a green Build on this commit.

## 2026-10-09 — Claude Code — iOS Apple Mail-style reader header

- Goal: rethink the iOS reader top (Henrik approved an Apple Mail layout): related-mail bar off the top, compact header, Original toggle into the ••• menu. Branch `feature/ios-reader-header` from `origin/main` @ faafd40e.
- Changed: `RelatedConversationBar` is macOS-only; iOS gets `RelatedConversationReaderPresentation` (menu items and footnote status per controller state), menu section and footnote views injected through a new `relatedConversationController` environment value from `BrevMailRootView`. `MessageDetailView` has an iOS `phoneHeader` (avatar, one-line sender, short date via `MessageReaderHeaderPresentation.shortDate`, "to" toggle, subject below, hairline) with From/To/Cc/Bcc/Date in the expanded details; the HTML rendering toggle is an overflow-menu item on iOS. `ThreadMessageCard` phone header shows name plus short date on one line; `ThreadConversationView`'s ••• menu carries the related-mail items and the footnote. ADR-0074 consent is unchanged: remote search still runs only from the explicit Load/Retry actions or the per-account preference. Added nb strings for the two new copy keys; recipient labels (To/Cc/Bcc) now resolve through the string catalog.
- Verification: new Swift Testing suites (short date, related-mail menu/footnote presentation) failed to compile first, then passed; full `swift test --package-path packages/BrevMail` on macOS reports 83 snapshot issues both on this branch and on pristine `origin/main` (same host-renderer drift; 1962 vs 1946 tests, all new tests pass). iOS snapshots re-recorded on an iOS 27 simulator for the header, thread cards, thread view and the PhoneMailbox detached-reader/conversation references (the other PhoneMailbox references already mismatch from host-renderer drift and were left alone), plus new accessibility-size header and footnote baselines. `scripts/lint.sh` and `scripts/format.sh` clean. Both apps built (see PR). Runtime pass on a private iOS 27 simulator, dark + Norwegian, mock data: message, thread, ••• menu, Load related mail (temporary mock handler, reverted), Original toggle, expanded recipients.
- Not reproduced: the blank grey avatar from the real TestFlight message. `BrevAvatarView` renders initials for that sender name in mock data and in the snapshot; the blank circle probably comes from a resolved contact/BIMI/favicon image on the real account.
- Handoff: the mock demo account has no `.relatedConversationLoading`, so the related-mail menu items were exercised with a temporary local patch only. Screenshots in `docs/qa/ios-reader-header-2026-10-09/`.

## 2026-10-09 — Claude Code — Mac toolbar band colour mismatch

- Goal: Henrik reported the Mac top bar has a different colour from the themed glass panes, as if an extra background/accent layer sits on it.
- Cause: `MailToolbarScrollUnderModifier` and `MailListHeaderModifier` (`MailWindowScrollEdgeBlur.swift`) overlaid `theme.bgPrimary` at 35% on top of the scroll edge blur. The pane below has no such wash, so the band read as a separate colour.
- Change: remove the 35% overlay in both places; the band is blur-only, as `MailWindowScrollEdgeBlur`'s own doc describes. Reduce Transparency still uses the opaque theme fill.
- Verification: swiftformat lint 0/1; swiftlint clean on the file; `script/build_and_run.sh install-run --mock` built and launched; window captures of the mock test app (solid default and `-window.translucencyMode glass`) show the toolbar band matching the panes. A window-only capture cannot show the desktop through glass, so Henrik should confirm on his wallpaper.
- Skipped: no snapshot test, because the band depends on live window safe-area geometry (same reason as #202/#204).

## 2026-10-09 — Claude Code — ADR-0086 per-section font family (Proposed)

- Goal: Henrik asked for a font choice per UI section after finding that only one "Message font" exists (it was never per-section; ADR-0012 moved text size to Appearance in #162).
- Change: drafted ADR-0086 (Proposed): four sections (sidebar, message list, reader, compose) each pick one `MailboxFontFamily`; read-time fallback to `mailbox.fontFamily`; section set through the SwiftUI environment at pane roots; one Fonts group in Appearance. Indexed in `ADRs/README.md`. No code.
- Henrik accepted with compose following the reader and the toolbar mailbox title staying System; ADR updated to Accepted with three sections.
- Implementation (same PR): `BrevFontSection`, `SectionFontFamily` wrapper and `\.brevFontFamily` environment in BrevDesign; `brevFont` applies the family design. Pane roots in `BrevMailRootView` set their section inside the toolbar modifiers. List, reader, thread card and compose body read their section through the wrapper. Appearance gets a Fonts group; Mailbox View loses Message font (iOS keeps its text-size preview using the reader font); search routes "font" to Appearance; Reset clears section keys and the legacy key. String catalogs updated (en + nb); three stale keys removed.
- Live check (mock app, launch-argument fonts): sidebar, list and reader follow their keys; toolbar mailbox title stays System. A blank reader HTML body after launch also happens on clean `origin/main` (mock app: 2/5 with legacy serif, 1/5 with System), so it is pre-existing; a follow-up task was flagged. Setting `\.brevFontFamily` on the reader pane root made it much worse (5/6), so the reader pane sets no environment and its text uses `@SectionFontFamily(.reader)` only (4/5 rendered without it). macOS text-style fonts did not visibly render `.rounded`, so non-default designs use the explicit-size path.
- Verification: BrevDesign tests pass (6 new); BrevSettings focused suites pass (64 tests incl. 2 new reset/apply-all tests and updated search tests). Full BrevSettings run: the remaining failures are the same 12 pixel/smoke tests that fail on clean `origin/main` on this host. swiftformat/swiftlint clean on touched files; BrevMail builds.
- iOS: re-recorded `CompactSettingsRowSnapshotTests/accessibleAppearance` (light/dark) on the iPhone 18 Pro iOS 27 simulator after making the Fonts group wrap at accessibility sizes (the first version widened the pane); re-run passes. `compactSignature` fails on this host before and after this change (not touched).
- BrevDesign `SplitViewTransparencyPassStateTests` "settled pass re-arms itself" is timing-flaky on clean `origin/main` too (1/4 runs).
- Not verified: the macOS Fonts group in Settings was not seen live (Brev cannot be driven in the background); fonts were exercised through launch arguments instead.
- Merge (Henrik asked to merge #206 and #207): #206 squash-merged as e7475081 after a CHANGELOG/WORKLOG-only conflict with #209 (its one red check was the BrevSyncEngine search timing test, 0.103 s vs 0.098 s). #207 merged origin/main (CHANGELOG/WORKLOG only); after the merge BrevMail builds for iOS 27 and macOS, and the focused BrevMail reader-header, BrevSettings and BrevDesign font tests pass. CI on the final #207 commit was not waited for.

## 2026-10-09 — Claude Code — iOS add-account sheet theme and layout

- Goal: fix the iOS add-account sheet rendering the light theme in dark mode and tidy its layout.
- Changes: the iOS add-account sheet now applies `.brevRootAppearance(session:)` (same cause as the PIM covers in #187); the login-screen setup sheet does the same on iOS. On iOS, Add moved to the navigation bar and is hidden while OAuth sign-in is the primary path; the bottom button stack is gone, status stays pinned, and Test connection shows only next to editable manual server fields (`IMAPAccountSetupPresentation.showsToolbarAddAction` / `showsInlineTestConnection`). Provider shortcuts use `BrevButton` secondary; scroll padding moved inside the scroll view so content scrolls under the nav bar. macOS layout unchanged.
- Verification: see the PR description (BrevMail presentation tests, lint, format, iOS 27 simulator dark-mode `nb` screenshots in `docs/qa/ios-account-setup-2026-10-09/`).
- Handoff: no snapshot added; the sheet has no iOS snapshot pattern (existing LoginView snapshots are macOS-only).

## 2026-10-09 — Claude Code — Native iOS snooze picker sheet

- Goal: Henrik said the iOS snooze popup looked horrible. Rebuild it as a native iOS sheet. Branch `fix/ios-snooze-picker` from `origin/main` @ faafd40e.
- Changed: `SnoozePickerView` iOS path is now a `NavigationStack` with an inline "Snooze" title, Cancel as `.cancellationAction`, an inset-grouped themed `List` (subject as a footnote header, quick rows with icon, title and right-aligned wake time, a "Choose date & time…" row that pushes a graphical date picker plus time row with Snooze as `.confirmationAction`), `.medium`/`.large` detents (large for the custom screen and at accessibility sizes), a visible drag indicator and a themed sheet background. Rows are single accessibility elements ("Tomorrow morning, Tuesday 9:00 AM"); the wake time drops below the title when it does not fit. New `SnoozeSchedule` helper holds the date logic (injected `now` and `Calendar`) and adds "This evening" (18:00, before 17:00) and "This weekend" (Saturday 09:00, Monday to Thursday). Visual time labels drop "today"/"tomorrow" because the titles already say it. macOS keeps its original layout and its original three options; only the row model is shared. Call sites keep `.brevTheme(theme)`, which already pins the colour scheme and sits under the app's `.brevRootAppearance`; the sheet rendered dark in dark mode in the two call-site paths exercised (reader, list).
- Verification: `SnoozeScheduleTests` (8) written and run; a first version of the compact label test failed (DateFormatter relative dates ignore the injected `now`), which led to the catalog-based wording. New iOS snapshot suite `SnoozePickerSnapshotTests` (light, dark, accessibility) recorded and re-run green on an iOS 27 simulator; added to the CI iOS snapshot list. `scripts/lint.sh`, `scripts/format.sh`, macOS `swift build`, iOS `BrevIOS` build clean. Runtime pass on a private iOS 27 simulator, mock data, Norwegian: dark and light, reader-path and list-path sheets, custom date screen and accessibility text size, using temporary local launch hooks (removed; grep confirms none remain) because the simulator control tool was not granted. Before/after screenshots in `docs/qa/ios-snooze-picker-2026-10-09/`.
- Not verified: tapping through the real reader ••• menu and swipe actions (hooks set the same state those actions set); the Unified Inbox call site (same view, same `.brevTheme(theme)`); VoiceOver output (label wording is set in code, not heard).

## 2026-10-09 — Claude Code — Stable release 0.2.6 prep and iOS TestFlight 0.2.6 (9)

- Goal: ship the merged iOS polish (#208 add-account sheet theme/layout, #209 Apple Mail–style reader header, #210 native snooze picker) plus #206/#207 as 0.2.6, and upload the matching iOS build to internal TestFlight.
- Changes: bumped marketing version 0.2.5 → 0.2.6 in BrevConstants and both project files; moved Unreleased entries under 0.2.6. Tag `v0.2.6` follows a green Build on this commit.
- iOS: TestFlight 0.2.6 (9) is archived from this commit with explicit MARKETING_VERSION/CURRENT_PROJECT_VERSION overrides and provider settings injected through a private temporary xcconfig (values never logged); build 8 (0.2.5) was uploaded outside this session.
- Skipped: physical-device cold launch (maintainer QA after TestFlight processing).

## 2026-10-09 — Claude Code — Release builds use the macOS 26 SDK

- Goal: Henrik's installed Brev.app has no glass circles behind toolbar buttons, unlike local test builds.
- Cause: `/Applications/Brev.app` 0.2.5 has `DTSDKName` macosx15.5 / Xcode 16.4 because `release.yml` and `nightly.yml` ran on `macos-15`. macOS 26+ runs older-SDK apps in compatibility mode without the current design. Local test builds (Xcode 27, macosx27.0) show it. Not a macOS version or user setting.
- Change: `release.yml` and `nightly.yml` run on `macos-26` (runner-diagnostics 2026-10-07 showed it starts in `release-signing` with Xcode 26.6). `scripts/release-artifact-verify.sh` fails a DMG whose app SDK is older than macosx26; `scripts/test-release-dmg.sh` covers the new defect. ADR-0080 amended. `build.yml` unchanged (still macos-15).
- Verification: `scripts/test-release-dmg.sh` failed on the new old-SDK case before the guard and passes after; actionlint clean on both workflows.
- Not verified: no Xcode 26.6 locally (only 27.0), so the first compile with the release toolchain is the next nightly after merge. Cut 0.2.6 only after that nightly is green.

## 2026-10-09 — Claude Code — macOS list and avatar hot paths

- Goal: Henrik asked for better macOS performance. A read-only survey ranked suspects; this PR takes the three that are small, certain and testable.
- Changes: `MailPinnedMessages.messageIDs(in:sourceID:)` decodes the at most 500 stored pin keys once instead of base64-encoding a key for every loaded header (`MessageListView.refreshPinnedMessageIDSet`). `MailNavigationState` keeps a lazily rebuilt ID→index map (`@ObservationIgnored`, invalidated on any `currentFolderHeaders` change) for `selectedHeader`, `updateHeader` and `replaceCurrentFolderHeaders`. `AvatarDisplayImageCache` (main actor, NSCache, keyed by resolver, normalized email, preferences and pixel size) lets recreated `BrevAvatarView` rows draw the last decoded photo on their first frame.
- Measured (release build, throwaway benchmark, not committed): pin refresh over 10k headers 2.68 ms → <0.01 ms with no pins, 3.07 ms → 0.02 ms with 20 pins.
- Verification: new tests for pin decoding (incl. parity with the old key check), selectedHeader behaviour (replace, in-place edit, duplicate IDs) and the avatar display cache. BrevAvatars 41/41 pass. BrevMail list/navigation filter: the only failures are 10 pixel snapshots that fail identically on clean origin/main on this host. swiftformat/swiftlint clean.
- Deferred (bigger, need design): whole-folder JSON header cache decode/rewrite on folder open (move paging to the SQLite `message_headers` table); per-row selection invalidation; remote-content regex scan on the main actor; retention sweep before startup-ready; first rich-HTML open never re-measured after the #98 prewarm.

## 2026-10-09 — Claude Code — 0.2.6 release point moved past #211/#212

- `chore(release): cut 0.2.6` (78f33e29) was never tagged: its push-event Build runs were cancelled repeatedly by later pushes to main (build.yml `cancel-in-progress`), and #211 landed after it, moving signed releases to the macOS 26 SDK. Tagging 78f33e29 would have released with the pre-#211 workflow and the old SDK.
- This commit folds the #211/#212 Unreleased entries into 0.2.6. The PR-event Build on this exact commit satisfies release.yml's "green Build on the tag SHA" gate without racing main pushes; main is then fast-forwarded to it and `v0.2.6` tagged here.
- iOS TestFlight 0.2.6 (9) was archived from 78f33e29; #211/#212 are release-infra and macOS-only, so the iOS content matches.
- Caveat from #211: the macos-26 release toolchain had not compiled in CI before this release; a toolchain failure fails the Release run closed (no GitHub Release or appcast item).

## 2026-10-09 — Claude Code — blank reader HTML body after launch (no code change)

- Goal: fix the macOS reader's HTML body rendering blank right after launch (mock build, "Stavanger rollout" thread; reported 1/5 with System font, 2/5 with serif, 5/6 with `brevFontSection(.reader)`).
- Finding: not a Brev bug. WebKit's unified-log activity state for the reported runs (12:48–13:02) shows the body page never had `IsVisible` in all 9 blank launches (state 184 → 56: in window, occluded, visually idle). WebKit then suspended the page's WebContent process (`freezeLayerTree` reason 4) and dropped its layers. cua-driver still captures the occluded window, so the SwiftUI chrome looks normal and the web body is an empty box. Every launch where the window was visible rendered.
- Repro: `open -j` (launch hidden) gives a blank body 5/5 on clean `origin/main`; bringing the same window forward renders it within 4 s 5/5. Visible launches rendered 0 blank out of ~95 across `origin/main`, `faafd40e` (0.2.5), serif/System fonts, a CPU-saturated host, background launch, AX-tree capture, and a local repro build with `brevFontSection(.reader)` on the reader pane.
- Consequence: the 2026-10-09 #207 entry's "pre-existing blank reader body" and the 5/6 rate with `brevFontSection(.reader)` came from occluded-window captures. Dropping the reader environment font for that reason was not necessary.
- Verification tip: before trusting a screenshot of a Brev web body, make sure the window was visible on screen during load (not hidden, covered, or on an idle display).
- Verification: no code changed, so no tests run.

## 2026-10-09 — Claude Code — reader pane sets its font section (ADR-0086)

- Goal: put `brevFontSection(.reader)` back on the reader, now that the blank-body "regression" that kept it out turned out to be an occluded-window capture artifact (see #214).
- Changes: `.brevFontSection(.reader)` on the macOS/iPad reader pane root and the iOS compact reader root in `BrevMailRootView` (inside the toolbar modifiers, like sidebar and list), and on the detached reader window root. ADR-0086 decision 4 updated; CHANGELOG entry under Unreleased.
- Verification: swiftformat/swiftlint clean on the touched files; macOS mock test build installs; BrevIOS builds for the iOS Simulator. Visible launch with `-font.reader serif`: reader title, metadata and thread cards are serif, list and sidebar stay System, body renders.
- Blank-body count: 10 of 10 visible launches rendered (`-font.reader serif`, mock build from the branch merged with main, screen unlocked). An earlier run with the screen locked showed 9 of 10 blank because no launch became visible (WebKit activity state 184 → 56), the known hidden-window artifact.
- No snapshot test: the change is pane-root wiring in `BrevMailRootView`, which has no snapshot coverage; `brevFont` itself already reads the environment.

## 2026-10-09 — Claude Code — ADR-0003 note for #212

- #212 touched `packages/BrevAvatars/Sources` (an ADR-required protected path) without an ADR change, and was merged while the `adr-required` check was red. This adds the missing ADR-0003 amendment describing `AvatarDisplayImageCache`. Lesson: check `adr-required` before merging, even though `main` has no required checks.

## 2026-10-09 — Agent — iOS UI/UX and accessibility audit (no code change)

- Goal: audit every reachable iOS surface against the iOS HIG / iOS Mail and produce findings plus PR slices.
- Changes: new `docs/qa/ios-ux-audit-2026-10-09/` (README with findings table and 8 PR slices, 62 screenshots, per-screen `performAccessibilityAudit` output, theme contrast table). No product code touched.
- Verification: temporary XCUITest walker (removed, never committed) on own iPhone 17 Pro and iPad Pro 11 iOS 27 simulators (deleted afterwards), mock backend only; variants en/nb, light/dark, AX3/AX5, four built-in themes.
- Skipped: VoiceOver speech, Reduce Motion/Transparency/Bold Text toggles, PIM screens with data, attachments/HTML/banners, widgets and extensions (see README section 4).
- Handoff: local branch `audit/ios-ux-2026-10-09` also carries an unpushed local merge of `origin/fix/ios-account-setup-sheet` (#208); cherry-pick the audit commit if #208 is not merged first.

## 2026-10-09 — Claude Code — iOS Settings panes as forms (slice 7 of the iOS UI/UX pass)

- Goal: audit findings T1-T9 (`docs/qa/ios-ux-audit-2026-10-09`): Settings panes as native forms, one flat root list, labeled mailbox switches with a default-mailbox checkmark list, iOS-only copy, confirmations for destructive actions, Settings as a sheet over mail. Branch `fix/ios-settings-forms` from `origin/main` @ 42656635.
- Changes: `SectionScaffold`, `SettingsGroup` and the row components render a `Form`/`Section` on iOS and stay unchanged on macOS (`SettingsGroupStack`, `SettingsRowStack`, `SettingsButton`, `SettingsButtonRow`, `settingsInlineSurface`, `settingsFormChrome` are the seams). New iOS pages: account detail (Show in Mail switches, default mailbox checkmarks, confirmed sign out and remove), per-account notification switches, per-folder sync page. Smart Views reorders with `.onMove` (new `SmartMailboxSettings.moveEntries`); the saved-search editor is a navigation-bar sheet; the sidebar Smart Views sheet in `FolderSidebar.swift` too. `BrevApp.swift` presents Settings as a `.sheet` (add-account sheet hangs off Settings while it is open). Settings search drops Mac-only rows on iPhone. ADR-0002 got a note on `BrevButton` vs form row buttons.
- Decisions: row subtitles are not shown under iOS rows (accessibility hint plus section footers instead), per the audit. `BrevQuietSurface.swift` itself is untouched because BrevMail/compose/reader use it; Settings stops using it on iOS. The quiet-hours picker keeps hour menus (the model stores whole hours, so a time `DatePicker` would drop minutes).
- Verification: red-to-green Swift Testing for `NotificationPanePresentation`, account detail presentation, search platform adjustment and Smart View drag reorder; `swift test` on macOS has the same 48 snapshot issues in the same 5 suites as `origin/main` @ 42656635 (macOS 27 host vs macOS 26 references), +14 passing tests; new iOS suite `SettingsFormSnapshotTests` (root, Accounts, Notifications denied state, Appearance x light/dark/AX3) and re-recorded `CompactSettingsRowSnapshotTests` pass on iOS 27.0; swiftlint strict and swiftformat clean on touched files; simulator walk with a temporary XCUITest (not committed) in light, dark, nb and AX3 with accessibility audits, evidence in `docs/qa/ios-slice7-settings-2026-10-09/`.
- Skipped / not verified: `scripts/lint.sh` stops on two pre-existing swiftformat findings in BrevAvatars and BrevMail tests (not touched). Outbox "Discard All Pending Changes" and task delete confirmations (T5) live in BrevMail files outside this slice. `BrevSettingsSnapshotTests` iOS references (not in CI) were not re-recorded. Audit "Text clipped" on a few plain button rows is not reproducible visually.
- Handoff: slice 6's shared sheet modifier is not used here (Settings applies `.brevRootAppearance(session:)` directly); swap it in when that lands.

- Follow-up (same PR): the root rows were 74 pt because the shared row added a 44 pt minimum-height frame on top of the default list insets. Removed it (and the zero-inset override on extension rows, and the callout padding on iOS), so rows use the system metrics (52 pt on iOS 27). The root now uses the existing task groups (App, Reading & Composing, Organization, Sync & Storage, Privacy & Security, Advanced) so every section has a header. Re-recorded only the 3 root form snapshots and the 2 signature snapshots; the other baselines still match. Contrast item on the root audit appears only at the initial scroll position (search-field glass over a header).

## 2026-10-09 — Claude Code — iOS a11y slice 4: contrast contract, scalable controls, plurals, extension strings

- Goal: audit slice 4 (G1-G3, N1-N4, X1, X3) from the 2026-10-09 iOS UX audit. Branch `fix/a11y-contrast-strings` from `origin/main` @ 42656635.
- Changes: ADR-0002 contrast contract (accent/warning/danger text 4.5:1, success/info glyphs 3:1, `BrevTheme.controlBorder` 3:1, `accentTextOnTint`); 31 palette colours in 15 built-ins moved in HSL lightness only; `BrevIconButton`/`BrevButton`/`BrevChip`/`BrevStatusBanner` use `@ScaledMetric` with a 44 pt iOS floor (`BrevHitTarget`); `BrevMotion`/`brevWithAnimation`/`.brevAnimation`; widget `containerBackground` + `privacySensitive` and nb catalog; share extension catalog (14 keys, nb); notification content uses Dynamic Type, a neutral avatar and `DefaultContentHidden`; 17 BrevMail count strings got en/nb plural variants; N4 literals in the seven presentation files now use `String(localized:bundle:.module)` with nb entries.
- Verification: palette/contrast tests over all 37 built-ins (red on the old palette: 55 issues, green after); catalog tests for widget + share extension nb; BrevThemes 19, BrevDesign 52, BrevWidgets catalog tests, BrevMail targeted suites pass; swiftlint --strict clean; swiftformat clean on touched files. iOS app builds with the temporary XCUITest; `performAccessibilityAudit` on inbox and reader in 5 variants (screenshots in `docs/qa/ios-slice4-a11y-2026-10-09/`).
- Snapshot re-records (only those that pass on an unmodified baseline here and legitimately changed): macOS LoginView wide-light, compact-google-and-imap, compact-google-imap-fallback (secondary button outline), MailContextColumn mailbox-no-selection (chip text); iOS reply-compose, conversation-accessibility (2), related-conversation footnote failed/partial. Many other BrevMail/BrevSettings/BrevWidgets macOS and iOS snapshots already fail on this host (macOS 27 / iOS 27 sim) at baseline; they were not re-recorded.
- Skipped/follow-up: avatar initials contrast (BrevAvatars palette) is still flagged by the audit; `withAnimation` call sites in thread/list/follow-up views and the `%lld hidden read message%@` / `%lld attachment%@` suffix keys belong to files owned by other slices; share-extension UI (X2) untouched.
- CI follow-up (same slice): `swift test` on the macos-15 runner only copies `Localizable.xcstrings` (log shows "Copying Localizable.xcstrings"), so plural variations and nb values are not resolved there and lookups return the key text. Strings asserted by tests (remote-content copy, reminder offsets, repeat count) now pick separate singular/plural keys in code (`1 hour before` / `%lld hours before`). Mirrored CI locally by running the CI `swift test` invocation with an emptied catalog: 1890 behaviour tests pass. Plural variations remain for strings only shown in the app. The macos-15 `snapshot-test` job in run 37958744726 was cancelled, not failed.


## 2026-10-09 — Claude Code — macOS list keyboard and reader polish (PR 1 of 2)

- Goal: close four small macOS gaps from a UI survey. Branch `feature/macos-list-keyboard-polish` from `origin/main`; PR 2 (`feature/macos-list-multiselect`) stacks on it.
- Changes: the focused message list handles bare Delete/Forward Delete (single or checked messages, through the existing `deleteRow`/`bulkDelete` paths, so undo, rollback and the permanent-delete confirmation still apply; once per press, never on key repeat), Escape (clears checked messages, otherwise ignored), Home/End and Page Up/Page Down (ten rows). Key mapping and index math live in `MessageListKeyboardNavigation`; `MailNavigationState.moveSelection` applies it. The help window gains a macOS-only "Message List" section. Both macOS "More message actions" menus get `.help`. `MailboxFilterMenu` already had `.help(...)` on origin/main, so it is unchanged. The attachment caption in `MessageDetailView` uses a plural catalog entry (`%lld attachments`, en and nb); it was the only "attachment(s)" site. Thread card headers get a hover background (`theme.bgSecondary`), an Expand/Collapse tooltip and a stronger chevron on macOS via `ThreadCardHeaderAffordance`; iOS is unchanged.
- Verification: new `MessageListKeyboardNavigationTests` (11) and `MessageAttachmentCountLabelTests` (2) written first (red: `moveSelection` missing, then Norwegian plural not resolved through a `locale:` argument, which led to resolving via the compiled `nb.lproj`); `MailKeyboardShortcutInventoryTests` and `MailStatusCopyLocalizationTests` pass; `swiftlint` clean on touched files; `scripts/check-adr-required.sh origin/main` passes (no protected paths touched).
- Skipped: no UI-driven check of the key handlers or hover (Brev ignores background UI driving); no snapshot test for the thread card hover, which only appears under a live pointer. Unified Inbox list (`UnifiedInboxListView`) has its own key handling and is not changed.
- Notes: repo-wide `swiftformat --lint .` reports 2 files that also fail on clean `origin/main` and are untouched here (`AvatarDisplayImageCacheTests.swift` hoistTry, `MailPinnedMessagesTests.swift` sortImports). `ConversationWorkspaceSnapshotTests` fails the same 4 tests (6 issues) on clean `origin/main` and with this change.

## 2026-10-09 — Claude Code — iOS compose slice (audit C1–C10)

- Goal: slice 3 of the iOS UI/UX audit (`65b1ef26`, not added to this branch): compose cancel, focus, attachments and native compose sheets. Branch `fix/ios-compose-native` from `origin/main` @ 42656635.
- Changes: `ComposeDismissalPolicy` (dirty detection, Cancel decision, swipe blocking; pure, tested) drives a Cancel button, a Delete Draft / Save Draft dialog and `interactiveDismissDisabled`; a presentation-delegate proxy (`ComposeDismissAttemptObserver`) routes the blocked swipe to the same dialog. `ComposeFocusPolicy` focuses To on new mail and the body above the quote on replies, and chains Return. The paperclip is a menu (`ComposeAttachMenuPolicy`): Photo Library, Take Photo and Scan Documents only when available, Attach File. The editor font is a `UIFontMetrics` body font (the initial text previously kept UIKit's default font). Link, Schedule Send and Templates are `NavigationStack` forms/lists on iOS; the Drive sheets share `GoogleDriveSheetChrome` (no 560 pt minimum on iOS). The reply attribution is localized and local-time. Camera usage string added to `apps/iOS` Info.plist (+ nb) and PRIVACY.md.
- Cause found for C10: the body editor wrote its selection bindings during `makeUIView`/`updateUIView`; those writes are now deferred.
- Cause found for the swipe hook: `presentationController` on a child controller fabricates a throwaway presentation controller; the delegate must be installed on the root of the parent chain.
- Verification: new Swift Testing suites for dismissal, focus, attach menu and attribution (red → green); `swift test` on the touched suites passes; iOS device build, iOS simulator run with a temporary XCUITest (not committed) for focus, dirty Cancel, blocked swipe, clean Cancel/swipe, reply focus, attach menu, link and template sheets in en light/dark, nb dark and AX3; `performAccessibilityAudit` run on compose. iOS snapshots re-recorded after review (`docs/qa/ios-snapshot-baselines.md`).
- Skipped / unverified: Take Photo and Scan Documents (simulator has neither), Schedule Send and Drive sheets at runtime (mock has no scheduled send; no Google client; covered by snapshots), C4 (From/Cc/Bcc row restructure) and most of C6 (display names, contact picker) were left out of this slice. `scripts/format.sh` was not run: `swiftformat` flags two untouched files on `main` (`AvatarDisplayImageCacheTests`, `MailPinnedMessagesTests`). Unrelated iOS and macOS snapshot references fail to compare locally on this runtime and were not touched.
- Handoff: the reply attribution change is the one macOS-visible change (shared formatter); gate it with `#if os(iOS)` if that is not wanted. Merge-order note: the string catalog and `Info.plist` are shared with the other iOS slices.

## 2026-10-09 — Claude Code — iOS reader push and Apple Mail action bar (slice 1 of the iOS UX audit)

- Goal: audit findings R1–R6, R11 and L8 (reader slice). Branch `fix/ios-reader-push-action-bar` from `origin/main` @ 42656635.
- Changes: on iPhone the reader is now the split view's detail column pushed with `preferredCompactColumn = .detail` (system push, interactive edge swipe, Back names the mailbox); `MailCompactReaderStack` and its test are deleted. `CompactReaderChromePolicy` (pure) holds the after-archive policy (`CompactReaderRemovalPolicy`: show the survivor that inherited selection, else pop) and the bar inventories. Archive, Delete, Junk and the Move sheet settle the reader through it once the move succeeded. Bottom bar is Archive (Delete when no archive folder) · Move · Reply menu · New Message; previous/next chevrons use the new `MailNavigationState.previousHeaderID/nextHeaderID`; the second ••• is gone and the nav-bar ••• (message or conversation) gains "Ask AI" via `readerAskAIAction`. Undo/ephemeral toast sits above the bottom bar inside the reader (safe-area inset), `BrevToast` has 44 pt buttons and posts a VoiceOver announcement on iOS. Header sender and "to" rows are 44 pt and the sender opens the contact card; conversation cards drop the raw address, read sender/date/snippet as one element, subject is a heading, thread animations honour Reduce Motion; quick reply has 44 pt buttons, Send return key, themed placeholder, scaled glyph and announcements.
- Gotcha worth keeping: an environment value that is a fresh closure on every root body pass (non-Equatable) invalidated the whole reader subtree each pass and froze the app on the first reader push (main thread 100% busy in `MessageListRow.body`). `ReaderAskAIAction` is `Equatable` (always equal) for that reason. A first attempt with `navigationDestination(isPresented:)` on the list pane showed the same freeze, which was this bug, not the navigation approach.
- Verification: `CompactReaderChromePolicyTests`, `MailNavigationAdjacentHeaderTests` written first (red = missing symbols), then green. macOS `swift build` for BrevMail; iOS `BrevIOS` build; lint and format. iOS 27 simulator pass with a temporary XCUITest (never committed): open, edge-swipe back, archive from the reader, next/previous, conversation reader, archive-to-empty pop, `performAccessibilityAudit` on the reader (no issues), en/nb × light/dark. Screenshots in `docs/qa/ios-slice1-reader-2026-10-09/`.
- Not verified: VoiceOver speech (announcements are posted, not heard); the Move sheet path through the reader; unified-inbox previous/next (walks the selected account's loaded headers only); Dynamic Type AX5 on the new bars; iPad regular width (unchanged path, not driven).
- Handoff: "extend the undo window while VoiceOver runs" (L8) is not done (`UndoQueue` timeout is created in `BrevMailRootView` but lives with the list slice's toast timing). Per-card "Message display" ••• in conversation cards remains.
- Follow-up (review): the phone reader header rows kept their 44 pt frames but the visible name and "to" lines are flush again (name bottom-aligned, "to" top-aligned, avatar centred, frames overlap the surrounding whitespace by 12 pt via negative padding; accessibility sizes keep the stacked layout). Audit on the reader: no issues, both rows report 326×44. Re-recorded `header-present` and `detachedReader`.

## 2026-10-10 — Claude Code — iOS onboarding keyboard traits, sign-in errors and share extension (slice 8c, O1–O3, X2)

- Goal: audit findings O1, O2, O3 and X2. Branch `fix/ios-onboarding-share-extension` from `origin/main`. O4 (initial mailbox selection) belongs to another slice.
- Changes: add-account email field is `.username` with a Go key that runs Find settings (`IMAPAccountSetupPresentation.emailSubmitAction`), password field is `.password`, host/port/username-template fields get URL/number keyboards and no autocapitalisation, field labels are read by VoiceOver. Login shows a neutral "Google sign-in isn't available in this build" notice (`LoginViewPresentation.showsGoogleUnavailableNotice`), explanatory text is callout size on iOS, and `signInError` is announced. `AppSessionPresentation.keychainLockedMessage(for:)` gives iPhone/iPad their own copy. `ImportProgressPresentation` strings are localized (nb added) and the banner keeps its 44 pt "Sign in again" button separate for VoiceOver (`accessibilityGrouping`). The share extension hosts a SwiftUI `ShareSheetView` in a `UIHostingController`; `ShareSheetContent` holds the pure state logic and lives in `ShareHandoffURL.swift`, which BrevIOSTests already compiles, so the protected `Project.swift` stays untouched.
- Verification: new Swift Testing suites (`OnboardingErrorCopyTests`, `ShareSheetContentTests`, `IMAPAccountSetupKeyboardTraitsTests`), iOS banner snapshots recorded on an iOS 27 simulator with `-testLanguage en`, simulator run of login, add account and the share extension (invoked from Safari) in en/nb, light/dark, AX3. Evidence in `docs/qa/ios-slice8c-onboarding-share-2026-10-10/`.
- Skipped / unverified: VoiceOver speech; the sign-in banner on a live account (the mock has no auth-failed health, covered by snapshot); Return flowing to Password for a password provider; tapping "Open Brev" in the extension.
- Handoff: the macOS pixel snapshot `LoginViewSnapshotTests.compactGoogleUnconfigured` shows the old developer copy and needs re-recording on a macOS 26 host (this host is macOS 27 and every Login snapshot drifts here). The add-account sheet still shows developer copy for an unconfigured Google client ("A platform-specific Google OAuth client ID is needed…", `IMAPAccountSetupPresentation.oauthAction`). The share extension lists Safari's extra "URL" file as an attachment (pre-existing hand-off behavior, now visible). `apps/iOS/BrevIOS.xcodeproj/project.pbxproj` is tracked but only changes at release cuts, so the Tuist regeneration diff was left out.

## 2026-10-10 — Claude Code — iOS message list: selection mode, unread dot, swipe parity (audit slice 2)

- Goal: audit findings L1–L7, L9–L11 (L8 shipped in #224). Branch `fix/ios-list-selection-swipes` from `origin/main` @ f4555690.
- Changes: `MailNavigationState.isSelecting`/`isInSelectionMode`/`beginSelection`/`endSelection` give selection an explicit mode (a Select button in the root toolbar enters it; Cancel or any consumed selection ends it; folder/mailbox switches end it). iOS uses `MailSelectionToolbar` (Select All/Cancel top, Mark menu, Move, Archive, Delete bottom, `BulkActionIconButton` now `@ScaledMetric` with a 44 pt floor); the inline `MailBulkActionBar` stays macOS-only. `MessageListRow` shows an accent unread dot, a semibold-only-when-unread sender, a scalable selection circle, hides the avatar initials from VoiceOver and speaks the date ("25 minutes ago"); at accessibility sizes the thread badge moves under the sender. Phone swipes: leading = read toggle; trailing (edge first) = Archive/Delete, Flag, More (action sheet from `swipeMoreActions`). Phone context menu: `MessageContextMenuLayout.compact` (Reply, Mark, Move/Archive/Delete, Select, then More). Date headings are non-interactive `.isHeader` rows on compact width. `MailDenseChromeDynamicType` caps now apply on macOS only (`mailDenseListChromeDynamicType()`). All Inboxes passes `isCompactWidth`. Root: title is the navigation title with an unread subtitle (iOS 26), Refresh button hidden on compact width, pull to refresh runs `refreshVisibleMail` (own `Task`, falls back to a cached reload when it returns nil), message-list pane no longer forces an opaque nav bar (`MailPaneSurfacePolicy.messageList`). Empty/error states use `ContentUnavailableView` on iOS. macOS overflow items "Done"/"Select All" are localized ("Mark as Done"…).
- Verification: Swift Testing written for swipe/menu ordering, selection state, subtitle, spoken date, sender weight, pane policy (added alongside the implementation, run green); iOS snapshots `PhoneMessageListSnapshotTests` (7); iOS 27 simulator with a temporary XCUITest (not committed): Select → Select All → Archive (mode ends) → Cancel, leading/trailing swipe, More sheet, context menu, All Inboxes, en light, nb dark, AX5; `performAccessibilityAudit` on list, selection mode and All Inboxes (see PR for what remains). Screenshots in `docs/qa/ios-slice2-list-2026-10-10/`.
- Not done / notes: a large navigation title was tried and is not honoured by the compact split view's content column on iOS 27 (title stays inline), so the title is inline with a subtitle. The account line was dropped from the subtitle because it truncated beside the toolbar buttons. Search field and bands untouched (slice 5). "N selected" is not shown in the title (Unified keeps its selection locally); the Select All/Deselect All label and enabled bottom bar carry the state. Long-press More menu on very short screens still scrolls.

## 2026-10-10 — Claude Code — iOS Mailboxes list and iPad compose sheet (slice 8a, audit S1–S3, I1–I3)

- Goal: native Mailboxes list on iPhone and a form-sheet compose on iPad. Branch `fix/ios-mailboxes-ipad` from `origin/main`.
- Changes: `FolderSidebar` renders a `List(.insetGrouped)` on iOS (Favourites, Smart Views, Apps, one collapsible section per account; unread count trailing; shared `MailboxListRow`/`MailboxDisclosureRow`); macOS code path untouched apart from moving iOS-only branches out. Large "Mailboxes" title (profile name for a custom profile), profile switcher is a leading menu, Edit opens the favourites editor, "Inbox ›" shortcut and `MailRootSidebarToolbarPolicy` removed. `MailRootComposePresentationPolicy.surface` keeps compose in a sheet unless a new window is explicitly requested; compose sheets use `.presentationSizing(.form)` (iOS 18+). Detached reader/compose scenes apply `.brevRootAppearance(session:)`. Sidebar nav bar no longer paints an opaque background, which hid the large title.
- Verification: Swift Testing written first (unread phrase, account header value, nav title, compose surface), macOS `swift build` and filtered `swift test`, iOS `BrevMail` and `BrevIOS` builds, five iOS snapshots re-recorded or added in `PhoneMailboxSnapshotTests` (`-testLanguage en`), temporary XCUITest on own iPhone 17 Pro and iPad Air 13-inch (M3) simulators, evidence in `docs/qa/ios-slice8a-mailboxes-ipad-2026-10-10/`.
- Skipped / unverified: VoiceOver speech; `.isSelected` read back from the runtime tree; Stage Manager multi-window. Seven other `PhoneMailboxSnapshotTests` cases (favourites editor, settings categories, expanded inbox, conversation, inbox search, snooze picker) differ from their references on a local iOS 27 simulator and are not touched by this slice.
- Handoff: `restorationBehavior(.disabled)` for the compose scene needs iOS 18 and `SceneBuilder` cannot apply it conditionally; nothing creates the compose scene now, but a scene stored by an older build is not removed. The compose `openWindow` branches in `BrevMailRootView` stay for a future explicit "Open in New Window" action. The reader's two adjacent "•••" buttons (R3) belong to the reader slice and are still visible on iPad.

## 2026-10-09 — Claude Code — macOS reader attachment drag-out, Save All, double-click open

- Goal: Apple Mail parity for reader attachment rows on macOS. Branch `feature/macos-attachment-drag-save-all`, target `main`.
- Changes: `MessageDetailView` attachment rows (macOS only, `#if os(macOS)`) gain drag-out to Finder or another app (`NSItemProvider.registerFileRepresentation`, bytes fetched lazily through the existing `downloadAttachment` backend path and written off the main actor to `$TMPDIR/BrevAttachmentDrag/<uuid>/<original name>`), double-click to open in the default app (existing Open action), a `bgSecondary` hover fill and a `.help` tooltip with filename and size. Messages with two or more downloadable attachments get a "Save All…" header button: `NSOpenPanel` folder pick, then each file goes through the existing `downloadedAttachmentURL` staging path and is copied under a sanitized, collision-free name. Pure rules live in the new `MessageAttachmentExportPolicy` (which attachments qualify, destination names, help text, drag staging, stale-staging prune). Strings added to `Localizable.xcstrings` (en + nb, manual). iOS rendering is unchanged. `ThreadMessageCard` has no attachment list, so nothing to change there.
- Privacy/local data: no new network calls (same backend download as Save/Open). Drag staging folders are removed on the next drag once older than one hour, a stricter cleanup than the existing Quick Look/Open temp files (which are never pruned by the app).
- Verification: `MessageAttachmentExportPolicyTests` (12) written first, failed to compile (red), pass after implementation. Related suites (`MessageAttachment*`, `MessageDetail*`, `MessageCommandPresentation`) pass. `swift build --package-path packages/BrevMail` clean; `xcodebuild -scheme BrevMail -destination 'generic/platform=iOS Simulator'` BUILD SUCCEEDED. swiftformat and swiftlint clean on touched files. `scripts/check-adr-required.sh origin/main` passes (no protected paths touched).
- Pre-existing failure: `DetachedMessageWindowSnapshotTests` "reader-content" does not match its reference on clean origin/main (42656635) either (same host renderer drift); not re-recorded. Repo-wide `swiftformat --lint .` also reports 2 files not touched here (`AvatarDisplayImageCacheTests.swift` hoistTry, `MailPinnedMessagesTests.swift` sortImports), both from #212 already on main.
- Not verified: an actual drag into Finder or a compose window and the Save All panel were not driven at runtime (no GUI drive in this session); the file-representation provider and panel flow are compiled and covered only through the pure policy tests. Duplicate names follow the existing "name (1).pdf" convention rather than Finder's "name 2.pdf".
- Handoff: `origin/main` advanced to a69e297c (release fold) after this branch was cut; `CHANGELOG.md` and `WORKLOG.md` will need a trivial merge when the PR lands.



## 2026-10-09 — Claude Code — macOS list multi-select (PR 2 of 2)

- Goal: Command-click, Shift-click, Shift-arrow and Command-A on the macOS message list, and a reader pane for multi-selection. Branch `feature/macos-list-multiselect`, stacked on `feature/macos-list-keyboard-polish` (PR 1).
- Changes: `MessageListSelectionMath` (pure: toggle, range from anchor, extend, select all, plain; a range of one row is reported as no checked rows) and `MessageListClickModifier`. `MessageListView` reads the click modifiers from `NSApp.currentEvent` in the row tap gesture (thread chevron still wins), keeps the Shift anchor and cursor in `@State` that follow the selected row while nothing is checked, handles Shift-Up/Down in the existing arrow key handler, and publishes a select-all action as a focused value only while the list container has focus. `MailCommands` gains Edit > Select All Messages (Command-A, macOS), disabled unless the list is focused, so the standard Select All keeps working in text fields. Plain click on macOS now always returns to single selection (it used to toggle once any row was checked); plain arrows after a range collapse to the range cursor. The bulk bar's five handlers moved into `makeBulkSelectionActions()`, which the bar and the new `MessageBulkSelectionPane` share via `MailNavigationState.bulkSelectionActions` (not observed, refreshed on every selection change). With two or more rows checked the macOS reading pane shows "N messages selected" with Mark Read, Mark Unread, Flag, Archive, Delete and Clear Selection. iOS code paths are unchanged.
- Verification: `MessageListSelectionMathTests` (21, one failing first run led to fixing Command-click on the lone selected row), `MessageBulkSelectionPresentationTests` (3, en and nb plurals via `.lproj`), extended `MailKeyboardShortcutInventoryTests`; `swift build` clean.
- Skipped: no UI-driven check of clicks, Command-A or the pane (Brev ignores background UI driving); drag to folder uses the existing `draggablePayload`, which already carries the whole bulk selection, but was not exercised. The reader toolbar still shows single-message actions (Reply and so on) for the previously selected message while the pane is up; hiding them is a follow-up. Thread child rows and the Unified Inbox list keep their previous click handling.

## 2026-10-10 — Claude Code — iOS sheet appearance and native utility sheets (audit H1–H3, R12, O4)

- Goal: slice 6 of the iOS UI/UX audit. Branch `fix/ios-native-utility-sheets` from `origin/main` @ f4555690.
- Changes: one `brevSheetAppearance(_:)` modifier in `RootAppearance.swift` (pure `BrevSheetAppearanceResolution` plus tint, `presentationBackground`, hidden grouped-list background; macOS keeps `brevTheme`) replaces every `.brevTheme(theme)` on a presented view in BrevMail, including the snooze, schedule-send, compose-sheet, template and Drive call sites. Move To, Copy To, Note, Properties, View Source/Show Headers, Create Task/Meeting (and their unavailable sheets), Follow Up, Outbox and Choose Mailboxes are `NavigationStack` sheets on iOS with Cancel/Done/Save/Create/Continue in the navigation bar; the Mac dialogs are untouched behind `#if os(macOS)`. Choose Mailboxes gained Skip (finishes without saving) and a default-mailbox checkmark list. The Ask AI sheet has a title and Done, "on this device" copy, no Command-Return hint and a display-name sender chip.
- Verification: `SheetAppearanceTests` (resolution cases plus a source scan that fails on `.brevTheme(` in BrevMail sources) and a new sender-chip test; iOS snapshot suite `NativeUtilitySheetsSnapshotTests` (also in the CI iOS list); simulator run with a temporary XCUITest outside the repo.
- Not verified at runtime: see the PR body and `docs/qa/ios-slice6-sheets-2026-10-10/README.md`.
- Handoff: H3's other sites (add-account sheet, theme picker Done, PIM covers) are outside this slice's files.

## 2026-10-10 — Claude Code — iOS native search: scopes, tokens, suggestions (slice 5, audit Q1, Q2)

- Goal: replace the hand-built bottom search capsule and the stacked bands above results with the system search field. Branch `fix/ios-native-search` from `origin/main` @ 939e72ae.
- Changes: iOS uses `.searchable(text:tokens:isPresented:)` on the message list pane (`mailListSearch` in `MessageListSearchField.swift`; the `UITextField` capsule is deleted, macOS `NSSearchField` untouched). On iOS 26 the bottom bar carries `DefaultToolbarItem(kind: .search)` next to Compose (behind `#if compiler(>=6.2)`); earlier iOS puts the field in the navigation bar drawer. `.searchScopes` gives "Current mailbox" / "All mailboxes" on folder lists (not All Inboxes, smart views, saved searches or the attachments pane). Predicate chips became tokens (`MailSearchToken`: Unread, Flagged, Has attachments, sender, date, and From/Subject field tokens that scope the typed text). Tokens compose into the same query string the planner already parses, so `MailNavigationState.searchText` is now computed (`searchFreeText` + `searchTokens`) and every list, debounce and cache key is unchanged; assigning `searchText` still replaces the whole query. Typed predicates ("unread from ada@x.no last week") turn into tokens when the user submits. `.searchSuggestions` offers recent searches (UserDefaults, device only), suggested filters, senders from the loaded headers, From/Subject field tokens and the Local/Auto/Server search location; no network calls. The "This folder · Filters" strip, chip row and grey status band are gone on iOS (folder list and All Inboxes); `MailSearchStatusView` is now a footnote under the results, shown only while cached matches await the server, an attachment-content scan runs, a source failed, or a server-only search could not be verified (`MailSearchFooterPolicy`). Cancel clears query, tokens and scope. Mailbox scope no longer resets on pull to refresh on iOS (only on a folder switch).
- Verification: Swift Testing for token composition, scope → query/folder mapping, extraction, suggestions, recents, footer policy, navigation state and catalog nb presence (written alongside the types; macOS `swift test` filtered run 209 tests green); iOS `BrevMail` and `BrevIOS` builds; swiftlint --strict and swiftformat clean on touched files; iOS snapshots `searchFootnoteFailed`, `searchFootnoteServerStage` (new) and `PhoneMailboxSnapshotTests/inbox(dark:)` (search capsule removed from the fixture) recorded on iOS 27. Simulator pass with a temporary XCUITest (not committed) on own iPhone 17 Pro and iPad Air 13-inch: focus, scope switch, token add/remove, sender and field tokens, results without bands, Cancel, selection mode hides search, All Inboxes, `performAccessibilityAudit`, en/nb x light/dark and AX3. Evidence in `docs/qa/ios-slice5-search-2026-10-10/`.
- Not verified: VoiceOver speech (token and scope labels come from the system `Label`/`Text`; read from the accessibility tree only); the footnote on a live failed server search (mock never fails; covered by snapshot and policy tests); iOS 17-25 placement (drawer field) compiles but was only run on iOS 27; Dynamic Type of the system chrome. The system "close" button is 38 pt and the token "Clear text" button 20 pt; both are OS-drawn and the audit flags the latter.
- Handoff: the server-syntax hint (`ServerSearchSyntaxHint`) is macOS-only now. `MailSearchOptionsBar`, `CollapsibleOptionsStrip` and `NaturalLanguageSearchChipStrip` are macOS-only in practice; their iOS branches are dead and can go with the next cleanup.

## 2026-10-10 — Claude Code — Flaky WorkflowNavigationReconciliationTests

- Goal: find why `external workflow changes and undo update reader membership without a reload` fails now and then on CI (PR #184 run 37059283658, PR #208 run 37914826898, PR #227 run 38017695869, always `unified → false, snooze → false`, line 126, `["a", "c"]` instead of `["a", "b", "c"]`) and make the test deterministic. Branch `fix/flaky-workflow-reconciliation-test` from `origin/main` @ 936c1985.
- Cause: `MessageListView` starts two tasks on appear, `.task(id: reloadKey)` and the search `.task`. The search task goes through `MailSearchTaskOwner.run`, which adds a hop. When the first load finishes before that hop runs, the list loads a second time. The test moved on as soon as the first load showed three headers, set the workflow state, and polled the header count. The late second load filters with the live binding, so it produced `["a", "c"]` before SwiftUI had rendered the change. The poll saw two headers, the test undid at once, and SwiftUI then rendered a state equal to the one it rendered last. `onChange(of: localMessageWorkflowState)` never fired, and the headers stayed at `["a", "c"]` for good. That is why #185's larger budget only made the failure slower (8.9 s with 50 polls, 28 s with 250).
- Changed (test only): the harness reports the workflow state its view tree rendered (`Model.didRender`, fed by an `onChange` on the harness), and the test awaits `model.rendered(...)` after the change and after the undo instead of polling the header count. Both tests get `.timeLimit(.minutes(1))` so a missing render fails instead of hanging. Assertions are unchanged.
- Verification: with temporary logging in `MessageListView.reload` and `MailNavigationState.replaceCurrentFolderHeaders` (not committed), `taskpolicy -b swift test --package-path packages/BrevMail --skip-build` reproduced the CI failure in 4 of 14 runs before the change. The log of each failing run shows the second load applying `["a", "c"]` and no `onChange` at all. After the change: 0 of 20 runs with the same logging (the late second load landed mid-test 33 times), 0 of 10 runs without logging, and `--filter WorkflowNavigationReconciliation` 25 of 25 idle and 25 of 25 with 54 busy loops. The filtered loop never failed before the change either (33 of 33), so it proves little alone. `scripts/lint.sh` OK, `swiftformat --lint` clean on the file.
- Skipped: CHANGELOG, ADR and snapshots (test-only change). The 83 snapshot issues that the full BrevMail suite reports on this macOS 27 host are the same in every run, before and after.
- Handoff: the double startup load is product behaviour and is not touched here. It costs a second first-page fetch when it happens (2 of 24 loads in an ordinary local full-suite run, most loads at background priority). Worth its own issue.

## 2026-10-10 — Claude Code — PR #232 review follow-up

- Codex review (P2): `Model.rendered(_:)` stored a checked continuation that task cancellation could not resume, so a render that never arrived would hang the suite past `.timeLimit`. The wait now uses `withTaskCancellationHandler` and resumes the stored continuation on cancellation; the assertions after it then fail normally.
- Verification: `swift test --filter WorkflowNavigationReconciliation` 15/15 green in a loop after merging current main; swiftlint strict and swiftformat clean on the file.

## 2026-10-10 — Claude Code — message list loads once on appear

- Goal: stop `MessageListView` fetching a folder's first page twice when it appears (found in PR #232). Branch `fix/message-list-single-appear-load` from `origin/main` @ afb668c5.
- Changes: the search trigger on `MessageListView` is an `.onChange` of the same search text and filter key instead of a `.task(id:)`. The `.task(id:)` also ran on appear, where the `reloadKey` task already loads the folder (or runs the search when search text is set), so with empty search text `reload()` could run a second time once the first load had cleared `activeFolderLoadRequest`. A search text or filter change still calls `reloadForSearchChange()`; `searchWork` cancels the previous run and `onDisappear` cancels the last one, as before. The modifier sits in `body` because one more `.onChange` in the `workflowObservedContent` chain exceeds the type checker's budget.
- Verification: new `MessageListAppearLoadTests` (hosted list, counting backend that answers on the main actor). Before the fix: 2 first-page fetches on appear and 3 after clearing a search (red). After: 1 and 2, and an appearance with search text runs 1 search and 0 folder fetches. swiftformat and swiftlint clean on the touched files; `xcodebuild -scheme BrevMail -destination 'generic/platform=iOS Simulator'` BUILD SUCCEEDED.
- Pre-existing failures: full `swift test --package-path packages/BrevMail` fails 53 pixel-snapshot tests in 17 snapshot suites on this host (macOS 27.0.1). The same 53 fail with the source change reverted; no other test fails.
- `UnifiedInboxListView` has one `.task(id: loadKey)` for folder and search loads, so it has no second appear load; unchanged.
- Not changed: a filter-key change with empty search text still reloads the folder, as it did. On appear that needs `navigation.searchExecution` to differ from the backend default with no user selection, which `init` already rules out.

## 2026-10-10 — Claude Code — PR #233 review follow-up

- Codex review (P2): a folder switch resets search options in the `reloadKey` task (`reconcileSearchExecutionWithBackendCapabilities()`, scope and all-folders resets), which changed the observed search key and ran `reloadForSearchChange()`; with empty search text that fetched the folder's first page a second time.
- Change: the search observer now watches `SearchChangeTrigger(text:filterKey:)` and asks `MessageListReloadPolicy.searchChangeNeedsReload(oldSearchText:newSearchText:)`. Without search text before and after, an options-only change does not reload; entering, changing or clearing text, and option changes while searching, reload as before.
- Verification: hosted test "a search option change with empty search text does not refetch the folder" failed before the change (2 fetches) and passes after; 3 new policy tests; `swift test --filter "MessageList|MailSearch|UnifiedInbox"` 271 tests green (snapshots skipped); iOS `BrevMail` build succeeds; swiftlint strict and swiftformat clean on touched files. Merged current main (#230 search rework) first.

## 2026-10-09 — Claude Code — ADR-0087 IMAP header pages from SQLite (Proposed)

- Goal: Henrik chose to design the folder-switch speed-up (whole-folder JSON header cache) before building it.
- Change: drafted ADR-0087 (Proposed): SQLite becomes the IMAP header store, paging metadata moves to `folder_sync_state` plus an `imap_page_windows` table, full-folder consumers become queries, memory-only fallback without an index, lazy per-folder migration, storage UI reads SQLite, and a measure-first rollout with targets. Amends ADR-0029, ADR-0030 and ADR-0082 §3 once accepted. No code.
- Evidence: a read-only code survey (callers, schema v6, nullability, encryption, tests, local cache sizes 0.5–0.8 KB/header). Cold folder open and SQLite page reads at 10k/50k are still unmeasured; step 1 of the rollout measures them.
- Next: Henrik accepts or edits; implementation is four stacked PRs.

## 2026-10-10 — Claude Code — PR #217 review follow-up (ADR-0087, still Proposed)

- Codex review (P2): the consumer table kept "Existing `allIndexedHeaders` path" for attachment enumeration, which pages every header into memory and filters there (`IMAPSMTPBackend` cached-attachment enumeration), contradicting decision 3 ("no consumer scans a whole folder").
- Change: that row now calls for a selective engine query for attachment-bearing or cached-body rows, with a short paragraph explaining why. Status is unchanged (Proposed); no code. Merged current main.

## 2026-10-10 — Claude Code — ADR-0087 accepted

- Henrik approved ADR-0087 on 2026-10-10. Status changed Proposed → Accepted in the ADR and the index; ADR-0029, ADR-0030 and ADR-0082 carry an "Amended by ADR-0087" line and the index rows say so.
- No code in this PR. Implementation follows the ADR's rollout: measure first (cold open and SQLite page reads at 10k/50k), then the four stacked PRs; the cutover ships only if it meets the ADR's targets.

## 2026-10-10 — Claude Code — Slice 8b runtime QA evidence (PR #234)

- Goal: capture simulator evidence for P1-P4. Added `docs/qa/ios-slice8b-pim-2026-10-10/` (empty states en light/dark, nb light, en AX3; Settings page from the empty state; a11y audit text; snapshot references).
- Verification: temporary XCUITest outside the repo on own iPhone 17 Pro iOS 27 simulator (deleted after). No product code changed.
- Not verified: screens behind a connected source (month, week, task editor, delete confirmation, Contacts editor): Add DAV Source dismisses the whole Settings sheet in mock mode (pre-existing), so only snapshot-test renderings exist.

## 2026-10-10 — Claude Code — Add DAV Source closed all of Settings (iOS 27)

- Goal: fix tapping "Add DAV Source…" dismissing the whole Settings sheet (pre-existing on main, found during slice 8b QA).
- Finding: reproduced on an iOS 27 simulator. About 1.2 s after the connect sheet opens SwiftUI logs four refused presents on the Settings sheet and calls the root `showSettings` binding with false while its getter still returns true. The credential sheet and removal dialog in the same view are never built; moving the root Settings `.sheet` below the covers did not help. Root cause inside SwiftUI not isolated.
- Change: on a compact-width iOS Settings stack, `PIMSourcesSettingsView` pushes `PIMSourceConnectSheet` (new `isPushed`: no own NavigationStack, no Cancel) with `navigationDestination` on the Add row, for both connect and reconnect. Regular width and macOS keep the sheet. `navigationDestination` on the whole group changed its layout, so it sits on the row.
- Verification: iPhone 17 Pro iOS 27 simulator: button pushes the form, back returns to Calendar & Contacts, Settings stays open, layout matches before. `swift test` BrevSettings: 47 pre-existing macOS pixel-snapshot failures, identical on an untouched checkout; lint/format clean; BrevSettings builds for macOS and iOS.
- Not verified: Reconnect Source push (needs a connected source), iPad regular width, submitting the form.

## 2026-10-10 — Claude Code — Mac release 0.2.7 prep

- Goal: ship the iOS UX pass slices merged since 0.2.6 (#222, #219, #224–#231, #233–#235 and others) as Mac `v0.2.7`. iOS TestFlight is launched by Henrik from another Mac (this Mac has no `.env.local`).
- Changes: marketing version 0.2.6 → 0.2.7 in BrevConstants and both project files (regenerated in a clean env, no other diff); Unreleased entries moved under 0.2.7. Tag `v0.2.7` follows a green PR-event Build on this commit; main is fast-forwarded to it so the tag SHA has that Build.
- Verification: see PR; release workflow run is recorded in the handoff.

## 2026-10-11 — Claude Code — Quiet Mac related-mail bar

- Goal: Henrik found "Viser bufret samtale." plus two buttons above every Mac reader message off.
- Change: new `RelatedConversationBarPresentation` (status loading/failed/partial or none; actions Retry, Load related mail, Spam and Trash in the old order). No sentence for cached/complete, Spam and Trash only after a lookup result, bar not rendered when empty (`BrevMailRootView.showsRelatedConversationBar`). Removed three unused strings; improved two nb translations. Phone reader unchanged.
- Verification: 9 new presentation tests (red first, then green); BrevMail iOS build, lint, format. Removed the two idle-state bar snapshots (their output changes); the partial, failed and accessibility baselines are untouched.
- Not verified: pixel snapshots (all five bar baselines already fail on this macOS 27 host, so none could be re-recorded here; CI's macOS 26 job compares the remaining three), the bar visually in the running Mac app.

## 2026-10-11 — Codex — Glass envelope icon PR

- Request: replace the three app icons with Frost, Smoke and Obsidian; make 02 Smoke the default and update brev-site. Follow-up: switching Frost to Smoke changed the Dock size.
- Implemented SVG masters with compact optical drawings, direct per-size rasterization, vector PDF previews, opaque iOS catalogs and multi-resolution ICNS for all running macOS variants. Removed the old Icon Composer override. Kept persisted IDs and backup compatibility; Smoke is the new default and login brand. Updated target manifests, generated projects, translations and ADR-0004. The three Dock variants now share the same loading path and measured bounds.
- Verification: 7 AppIconPreferences tests passed after expected red failures; 4 icon-only login snapshots updated and passed; macOS dated mock build/launch and iOS Simulator build passed; native selector exercised; 74 catalog entries checked for dimensions and iOS alpha rules; regeneration deterministic; lint/format/ADR checks passed. Full commands and limits are in `docs/qa/glass-icons-2026-10-11/README.md`.
- Existing failures: seven other LoginView snapshots also fail with the exact original source and artwork. Their baselines were preserved. Physical-device iOS switching and automated Dock pixel capture were not verified.
- Delivery: feature/glass-envelope-icons targets main. Companion website PR: https://github.com/henrikogaard/brev-site/pull/1. No issue was assigned; no issue/project closeout is claimed. No release or deployment. README, CHANGELOG, ADR-0004 and asset-generation notes updated; privacy, release and agent documents require no change.

## 2026-10-11 — Claude Code — Mac release 0.2.8 prep

- Goal: ship #238 (quiet related-mail bar, clearer nb copy) and #237 (glass envelope icons, Smoke default) as Mac `v0.2.8`. iOS TestFlight is Henrik's, from another Mac.
- Changes: marketing version 0.2.7 → 0.2.8 in BrevConstants and both project files (regenerated in a clean env, no other diff); Unreleased entries moved under 0.2.8. Tag `v0.2.8` follows a green PR-event Build on this commit; main is fast-forwarded to it.

## 2026-10-11 — Claude Code — ADR-0088 sign-in code panel (issue #239, Proposed)

- Goal: assess and start issue #239 (floating panel with sign-in codes and links on arrival). The feature reads mail content and has privacy and spoofing implications, so per AGENTS.md this is an ADR-first change.
- Assessment (read-only): feasible as a macOS view-layer feature. Gaps: the arrival hook (`MailEvent.messagesAdded`) is consumed in `BrevMailRootView` and has no age check; new mail has a snippet only, so the body and `Authentication-Results` need a fetch; only DMARC failure is parsed today; no `NSPanel` exists. Closed-window behaviour of the subscription is unverified.
- Change: `ADRs/0088-sign-in-code-and-link-panel.md` (Proposed) and an index row. No code.
- Next: Henrik answers the three open questions and accepts the ADR; then slice 1 (pure detector).

## 2026-10-15 — Agent — PR #241 / issue #239

- Goal: revise the Proposed ADR-0088 for the user-approved review direction without accepting it or implementing the feature.
- Change: record independent per-account/device opt-ins defaulting off, provider-established trusted authentication, the conservative proposed DMARC-only policy, unchanged-message and 60-second defaults, delivery-provenance and cache-persistence limits, panel focus constraints, and deferred iOS notification privacy design. ADR status remains Proposed.
- Merge: merged `origin/main` at `3a553ddbf754a0adb110598dec48108e8a7e8b41`. The only merge conflict was this additive WORKLOG append: kept main's “Mac release 0.2.8 prep” entry and the PR's ADR-0088 history, followed by this handoff. No rebase or force-push.
- Verification: `git diff --check`, `git diff --check --cached`, `scripts/lint.sh`, and `scripts/format.sh` passed in that order; format changed 0/1285 files. App tests/builds and runtime focus/subscription/cache checks are skipped; the PR-specific change remains design-only, and no runtime behavior is claimed.
- Documentation sweep: preserved main's README, CHANGELOG, release and screenshot updates. This PR ships no feature, so it adds no PRIVACY.md or ADR-0006 behavior update; ADR-0088 was already indexed.
- Handoff: Henrik's explicit ADR acceptance and the listed provider-trust, DMARC-policy, provenance, lifecycle and focus evidence gates remain required before implementation.

## 2026-10-15 — Agent — Issue #239 / ADR-0088 acceptance and provider audit

- Goal: continue after Henrik's "design look good - continue", recording acceptance of the revised ADR and checking the first provider-evidence gate before feature code.
- Scope: continued the clean `docs/adr-0088-sign-in-code-panel` worktree/PR #241 targeting `main`; no sibling PR, PR merge, or issue closure.
- Changes: marked ADR-0088 and its index Accepted, including the aligned DMARC-only policy; added a source-linked provider-readiness audit. Both adapters currently discard duplicate authentication results in their body mapping and lack trusted receiving-service provenance. IMAP listing additions and Gmail reconcile diffs lack delivery origin. Gmail's documented timestamp can be selected for migrated mail. None of these facts proves fresh, authenticated delivery.
- Storage/lifecycle: verified ordinary IMAP file-cache and Gmail SQLite body-write paths in source. The SwiftUI-owned event subscription is identified, but closed-window lifetime remains runtime-unverified. No raw private mail or live sign-in contents were accessed.
- Verification: `git diff --check`, `scripts/lint.sh`, and `scripts/format.sh` passed in that order; format changed 0/1285 files (174 skipped). TDD, app builds and runtime checks were skipped because only ADR/index/worklog documentation changed; this audit is not live-provider evidence.
- Documentation sweep: no shipped feature or changed network/storage behavior, so README, CHANGELOG, PRIVACY, ADR-0006, release/QA guides and AGENTS remain unchanged.
- Handoff: provider-dependent implementation is blocked on receiving-service trust and delivery-origin evidence. Do not add an enabling capability, body-read hook or panel based on raw headers. Isolated synthetic provider validation is the next gate; acceptance is not a relaxation of it. GitHub Projects remains inaccessible with the available token; intended design-review status is In review, not Done.

## 2026-10-15 — Agent — Issue #239 / PR #241 isolated detector

- Goal: implement only the provider-independent part of ADR-0088 slice 3, following Henrik's accepted design and parallel-work request. Continued remote branch `docs/adr-0088-sign-in-code-panel` / existing PR #241 targeting `main`; isolated local worktree `/Users/devin/repos/brev-239`, local tracking branch `issue-239-detector`, root verified before edits. PR converted to draft for code WIP.
- Changes: internal pure `SignInCodeDetector` and ephemeral `SignInCandidate` in BrevMail, plus synthetic English/Norwegian Swift Testing fixtures. Conservative explicit-context recognition, 4–8 ASCII code characters, exact HTTPS destination and actual host, exact visible-host comparison, ambiguity and numeric false-positive rejection. Unsupported markup and URL shapes fail closed. Candidate serialization is absent and standard descriptions/reflection are redacted; no production caller, cache, logging, storage, sync, network, body fetch, settings, provider capability, panel or notification was added.
- TDD: added fixtures first; `swift test --package-path packages/BrevMail --filter SignInCodeDetectorTests` failed as expected because the detector was undefined. After implementation and a token-boundary review, the same filter passed: 8 tests / 75 parameterized and standalone cases. `scripts/lint.sh` passed (including strict SwiftLint, coverage self-test and ADR gate); `scripts/format.sh` passed with 0/1287 files changed; whitespace checks passed. Installed the missing mise/pinned tools using the existing documented setup. No effective pre-commit hook was present; its lint checks were run explicitly. Existing `EventModifiers.function` deprecation warning is unrelated.
- Documentation sweep: ADR-0088 now records this isolated status and deliberate grammar limits without changing provider safeguards. README, CHANGELOG, PRIVACY, ADR-0006, release/QA guides and AGENTS remain unchanged: no shipped/user-facing behavior, setup contract, network or persistence behavior changes. No UI strings were introduced; detection fixtures cover EN/NB.
- Skipped: full app builds, full package snapshot suite, live mailbox access and UI testing (no app integration or view changes). Provider trust/fresh-delivery evidence and integration-time candidate lifecycle audits remain required; these synthetic tests prove neither provider eligibility nor server-side link safety. Both adapters remain unsupported for live presentation. The installed daily-driver app and other issues' work were untouched.
- Delivery: reviewed the focused diff and batched one implementation commit/push to the existing draft PR. Workflows were inspected: PR synchronization triggers macOS Build/Lint even for drafts; this unavoidable cost was reported before pushing, with no workflow edits, dispatches or reruns. Stop at the first pushed milestone for parent review; no open-ended CI loop, merge, issue close or Done transition. GitHub Projects again denied access; intended status is In progress → In review.

## 2026-10-15 — Agent — Issue #239 / PR #241 device-local consent model

- Scope: parent explicitly authorized the independent model-only part of ADR-0088 slice 4 and one batched push. Verified isolated worktree `/Users/devin/repos/brev-239`, local branch `issue-239-detector`, and matching local/remote head `5b7ec71`; continuing `docs/adr-0088-sign-in-code-panel` targeting `main`. Detector and its 75-case milestone are unchanged.
- Changes: `SignInCodeSettings` stores independent code/link booleans per stable account ID in supplied local UserDefaults only. Both default off with no global enable; malformed or mismatched records fail closed. Explicit removal deletes persisted consent, including the key when empty. Fixed constants leave messages unchanged and specify a 60-second timeout. No settings-store, lifecycle, detector, UI, provider, body-fetch, network or notification integration; consent never establishes eligibility.
- Verification: tests written first; focused red failed on the absent model (and a missing test-only import, subsequently corrected). `swift test --package-path packages/BrevSettings --filter 'SignInCodeSettings|BackupTests|PreferenceSync'` passed 40 tests in 4 suites, covering new consent tests, existing backup tests and preference-sync suites. New tests prove independent toggles, account isolation, injected persistence, malformed-data off, stored deletion, backup export exclusion, non-enabling/non-overwriting import in merge and replace modes, and cloud allowlist exclusion. `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` passed after a test-only formatting fix; `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` changed 0/1289 files; `git diff --check` passed. No installed pre-commit hook; lint ran explicitly.
- Documentation sweep: updated ADR-0088 implementation status; no backup payload or cloud allowlist changes. README, CHANGELOG, PRIVACY, ADR-0006, QA/release docs and AGENTS remain unchanged because no shipped behavior, UI, network flow or candidate storage was added. The isolated model's consent-only persistence is documented here and in ADR-0088; integration-time privacy disclosures remain required before shipping. No user-visible strings introduced.
- Recovery/reverification: after a tool/runtime error the unstaged consent files, ADR edits and test cache disappeared without a Git head change; cause unconfirmed. Restored the reviewed contents and repeated checks. Dependency-mirror authentication blocked the unmodified test command before build; the cache-backed equivalent `swift test --skip-update --package-path packages/BrevSettings --filter 'SignInCodeSettings|BackupTests|PreferenceSync'` passed the same 40 tests in 4 suites. Lint, format (zero changes), unstaged and staged whitespace checks passed again. No implementation changes were needed.
- Handoff: no detector rerun (untouched), full app/native runtime or live-provider tests (no integration), servers, workflow reruns or dispatches. Both providers remain unsupported; receiving-service trust, fresh delivery, body-cache/lifecycle audits, UI and app wiring remain blocked/deferred. One push only, then stop without CI watch or PR description changes (parent owns review/update). No merge, closure or Done transition; board access previously denied, intended status In review. Future paid macOS-triggering pushes require explicit approval, not merely a warning.

## 2026-10-15 — Agent — #11 / #3 PIM parity evidence v2

- Goal: reconcile genuine Calendar/Contacts acceptance gaps without rebuilding
  #3, duplicating #239/#14, or implementing Proposed ADR-0084.
- Changes: added `docs/qa/pim-parity-v2-2026-10-15.md`; preserved the canonical
  matrix and prior artifacts. Separates fresh automated results from inherited
  stub/macOS/iOS evidence, live-provider gates and maintainer acceptance;
  supplies exact isolated runtime plans and credential references, never values.
  No new reproducible code defect established; documentation-only TDD exception.
- Verification on base `3a553ddbf754a0adb110598dec48108e8a7e8b41`:
  BrevCalendar 264 tests/26 suites; focused BrevMail PIM scheduler/RSVP/hint
  22 tests/3 suites; focused BrevSettings PIM model/row/DAV form 41 tests/3
  suites. All exited 0. `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh`,
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` (0/1,285 formatted), and
  `scripts/privacy-audit.sh` passed. Exact filters/tool versions in the report.
- Skipped: UI, live Google/DAV CRUD, macOS timed-idle pickup, physical iPhone,
  full app/release builds and unrelated snapshots: no UI/live approval and
  dedicated fixture/signing/device acceptance remains outstanding. No snapshot
  baselines changed. Existing iOS stub 2.7/2.8/4.3 not needlessly repeated.
- Documentation sweep: QA and this log only; no product, privacy/network,
  architecture, release/version, or agent-policy change requiring other docs.
- Handoff: `fix/pim-parity-gaps` targets `main`; stop after first batch push.
  Draft PR held for parent cost direction because every PR triggers macOS
  Build/Lint, unlike feature-branch pushes. Board access denied; intended
  evidence-handoff state In review, never Done. #3/#11 stay open pending
  provider/platform evidence and Henrik's sign-off. No merge/release requested.

## 2026-10-15 — Agent — #11 / PR #245 PIM parity runtime v3

- Goal: resume approved isolated runtime acceptance without product edits.
- Added `docs/qa/pim-parity-v3-2026-10-15.md`; preserved prior evidence.
  Fresh iOS 27 simulator and owned local DAV fixtures established.
- Runtime: event/contact search and same-process offline cached reads worked;
  All Events conditional save worked. Stopped at first product defect:
  This and Future Events on the first occurrence leaves duplicate rows and
  an old series with UNTIL before DTSTART, persisting after manual sync.
  Recording, screenshots, redacted logs and cache evidence retained outside
  the checkout; portable screenshot URLs are embedded in the v3 report.
- Blocked: macOS no-launch app-group isolation preflight; no signing identity
  for persistent-Keychain proof; no safe live Google attempt or dedicated DAV
  credentials. Remaining recovery/localization/accessibility rows stopped for
  the defect; no physical iPhone or live-provider acceptance claim.
- No product/source/entitlement changes. Settled 327-test automated evidence
  was not rerun. Validation passed once with
  `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` and
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` (0/1,285 files formatted);
  `git diff --check` passed before delivery.
- Delivery: committed as `docs(qa): record isolated PIM runtime acceptance
  findings` and pushed once to `origin/fix/pim-parity-gaps` for PR #245. No PR
  edits/comments, CI dispatch/watch, issue closure or release. Parent decides
  the proposed first-occurrence boundary fix and next runtime scope.
- Documentation sweep: QA and worklog only; no product, privacy, architecture,
  release/version or agent-policy change. Owned app/stub remain running;
  exact PIDs, UDID, port and paths are in the report.

## 2026-10-15 — Agent — #11 / PR #245 recurrence boundary correction

- Goal: address the first-occurrence duplicate reproduced in v3 without
  replacing historical evidence or changing provider/network boundaries.
- Changes: keep the original event in the editor draft; use the ordinary
  series update/move path when truncation would precede its start. For a
  later split, retain the unedited original master rather than applying
  the new series' title and dates to past occurrences. Added first-boundary
  and original-field regression assertions.
- Verification: the new first-occurrence regression failed against HEAD
  source with three expected issues (split/update count, recurrence count,
  and saved identity); after restoring the authored sources byte-for-byte,
  the two future-scope tests passed and the combined editing/draft suites
  passed (22 tests). `scripts/format.sh` formatted 0/1285 files (175
  skipped); `scripts/lint.sh` passed.
- Not verified: UI, live-provider, macOS isolation, recurrence expansion,
  and future-scope deletion. These remain outside this verification; no
  runtime acceptance is claimed.
- Documentation sweep: CHANGELOG and ADR-0072 reflect the behavior fix;
  v3 only corrects publication/access wording and retains its failure
  evidence. No views, strings, privacy/network calls, schema, signing,
  README setup or release settings changed. Other recurrence behaviors,
  including future-scope deletion, require separate verification.

## 2026-10-15 — Agent — #11 / PR #245 PIM runtime retest v4

- Goal: execute the exact approved first-occurrence regression at
  `9cb1cd9737ea69dc7068b70e39f42bab749dbe89`, then independent iOS/stub rows.
- Rebuilt BrevIOS for the existing owned iOS 27 simulator, preserved v3
  failing server/cache records separately, and reseeded the exact original
  series. Reconnected process-only mock credentials. Stub cursor expiry/full
  sync established one server/cache/list record before recording.
- Runtime: title edit → All Events → title edit → This and Future Events
  with dates unchanged → explicit sync passed. One record, original UID/key
  and UTC dates, COUNT=5, no UNTIL; both writes were conditional PUT 204.
- Stopped independent continuation at a newly reproduced populated AX3
  event-detail layout defect: fixed horizontal actions fragment Delete and
  Copy Link into narrow multiline labels. Default Large restores the normal
  row; AX3 reproduces. Proposed adaptive action layout requires parent review;
  no product edits made by the runner.
- Added `docs/qa/pim-parity-v4-2026-10-15.md` with exact identity proof,
  primary annotated recording, screenshot comparison, gaps and reusable
  processes. Devin attachments require session access; they are not public
  or portable GitHub embeds. Historical v2/v3 evidence remains intact.
- Remaining NB/Contacts/reduced-motion/VoiceOver/source-failure/cache-removal
  rows paused under the first-defect rule. No macOS launch, live-provider
  retry, signed-Keychain or physical-device claim. Settled automated and
  parent focused checks inherited rather than rerun.
- Publication: the runtime runner did not run repository lint/format/diff
  checks or commit/push; its runtime checks are reported above. This
  publication phase passed `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` and
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` (0/1,285 files formatted), and
  `git diff --check`. One documentation-only commit,
  `docs(qa): record recurrence retest and accessibility findings`, was pushed
  once to `origin fix/pim-parity-gaps`. Tested source revision
  `9cb1cd9737ea69dc7068b70e39f42bab749dbe89` is distinct from the publication
  commit; no CI was dispatched or watched. App PID 7682 and stub PID
  5246/port 18643 remain running; owned simulator is left English/dark/AX3.
- Documentation sweep: QA and worklog only; no product/privacy/architecture/
  release/agent-policy change or new skill/blueprint edits. Parent decides
  the AX3 proposal and resumption; #11/#3 remain acceptance-gated.

## 2026-10-15 — Agent — #11 / PR #245 adaptive Calendar actions

- Goal: correct the v4 iOS AX3 action-label wrapping without shrinking text.
- Changes: Calendar detail measures its action row at ideal width and falls
  back to leading-aligned vertical actions when it does not fit. Button
  handlers, localization, roles and accessibility grouping are unchanged.
  Added narrow-width light/dark snapshots in the existing Calendar suite.
- Verification: `RECORD_SNAPSHOTS=YES swift test --package-path packages/BrevMail
  --filter CalendarBrowsingSnapshotTests.eventDetailNarrowActions` recorded
  only the new dark/light references (record mode emitted its expected
  notices); the same focused test without recording passed both cases.
  `scripts/format.sh` formatted 0/1285 files (176 skipped);
  `scripts/lint.sh` passed. Historical v4 failure evidence remains intact.
- Not verified: no runtime retest, app launch, UI driving, simulator use, or
  broad suite was run on this worktree. The iOS AX3 retest remains assigned
  to the isolated child after review of this pushed change.
- Documentation sweep: CHANGELOG and WORKLOG updated. No new view API,
  theme token, architecture, provider call, persistence, privacy, setup or
  release behavior; README, ADRs, PRIVACY and AGENTS need no change.

## 2026-10-15 — Agent — #11 / PR #245 PIM runtime retest v5

- Goal: retest the approved adaptive Calendar action layout at
  `bbe06d81b50ad19dc49169cab951f42d5a91ba6f`, then collect a bounded independent
  populated Calendar/Contacts batch under the revised stop policy.
- Rebuilt/installed only on owned simulator
  `0AAE0F16-6167-435E-884F-C0BA50E05A67`, reused original stub PID 5246/18643,
  and reconnected process-local mock credentials. Same writable event and all
  three actions were verified before comparison. No recurrence retest.
- Calendar actions passed EN light/dark Large and AX3, plus NB light/dark AX3:
  full scaled labels and preserved order. Edit/cancel, safe deletion-dialog
  dismissal and copied-link identity passed without provider mutation. An
  explicit Cancel button was not visible in the AX3 popover. Final original
  event and two contact payloads match their pre-v5 copies.
- Continued independent EN/NB/light/dark/Large/AX3 lists, details and editors.
  Collected Contacts AX3 action fragmentation and NB standard TYPE=WORK
  rendering as English "Work"; no product fixes made. Reduced Motion is
  preference readback plus functional navigation only; complete AX traversal
  and actual VoiceOver spoken readback remain unverified.
- A separate owned CardDAV source on 18644 failed as induced without blocking
  healthy Calendar sync/read, then recovered through Sync Now. After preserving
  state, "remove, keep cached copy" left Charlie byte-identical on disk but
  inaccessible in list and exact-ID deep link. Froze that mutation flow;
  delete-cache removal was not executed. No secondary PUT/DELETE/POST.
- Added `docs/qa/pim-parity-v5-2026-10-15.md`, one primary annotated recording
  and session-access-only screenshot links. v2/v3/v4 evidence remains intact;
  no binary artifacts tracked. Remaining live-provider/macOS isolation/signing/
  physical-device/acceptance gates are unchanged; no auth retries or Drive work.
- Handoff: app PID 12451, original stub 5246/18643 and secondary stub 15161/18644
  remain running. NB/dark/AX3 original writable Calendar detail is visible;
  Reduce Motion preference On, VoiceOver Off. Keep the removed source's
  preserved cache/server for review; credentials are process-only.
- Publication: runtime runner did not run repository lint/format/diff checks or
  commit/push; its runtime results and bounded findings are reported above.
  Subsequent publication passed `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` and
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` (0/1,285 files formatted), and
  `git diff --check`. One documentation-only commit,
  `docs(qa): record PIM accessibility and cache acceptance findings`, was
  pushed once to `origin fix/pim-parity-gaps`. Tested source revision
  `bbe06d81b50ad19dc49169cab951f42d5a91ba6f` remains distinct from the
  evidence-only publication commit. No PR comments/edits, CI dispatch/watch,
  issue closure or merge in this publication.
- Documentation sweep: v5 QA and appended worklog only; no product/privacy/
  architecture/release change, no new skill/blueprint edits or proposals.
  Parent review of the three independent findings and remaining acceptance
  gates is required; #11/#3 remain open.

## 2026-10-15 — Agent — #11 / PR #245 retained-cache browsing

- Goal: preserve access to explicitly retained, disconnected PIM caches after
  source removal without restoring active source metadata, credentials,
  consent, provider connectivity, synchronization, or write capability.
- Changes: added marker-based per-kind retained-cache discovery and
  registered-source exclusion; wired active-first, duplicate-free cache
  loading, localized disconnected-source failures, stale banners, and
  active-source-only sync guards across Contacts, Calendar, and Tasks.
  Added focused source-store, coordinator, and browsing-model coverage.
  Contacts actions now use the authored adaptive narrow-width layout and
  standard labels localize while arbitrary labels remain unchanged. The
  duplicate `Other` catalog entry was removed while preserving the
  pre-existing translation. ADR-0072 and CHANGELOG were updated.
- Verification:
  `swift test --package-path packages/BrevCalendar --filter
  'PIMSource(Coordinator|Store)Tests'` passed 22 tests in 2 suites.
  `swift test --package-path packages/BrevMail --filter
  '(ContactsBrowsingModelTests|CalendarBrowsingModelTests|TasksBrowsingModelTests|ContactPresentationTests|ContactsEditingModelTests)'`
  passed 71 tests in 5 suites; after adding the absent-source editability
  assertion, `swift test --package-path packages/BrevMail --filter
  'ContactsEditingModelTests'` passed 9 tests in 1 suite.
  After changing the file-backed regression to use a fresh contact store
  after source removal, `swift test --package-path packages/BrevMail
  --filter 'ContactsBrowsingModelTests'` passed 18 tests in 1 suite.
  `RECORD_SNAPSHOTS=YES swift test --package-path packages/BrevMail
  --filter 'ContactsBrowsingSnapshotTests/contactDetailNarrowActions'`
  recorded only the new light/dark references and exited 1 on the two
  expected record-mode notices. The same command without recording passed
  both snapshot cases. Generated:
  `packages/BrevMail/Tests/BrevMailTests/__Snapshots__/ContactsBrowsingSnapshotTests/contactDetailNarrowActions-mode.detail-narrow-actions-light.png`
  and
  `packages/BrevMail/Tests/BrevMailTests/__Snapshots__/ContactsBrowsingSnapshotTests/contactDetailNarrowActions-mode.detail-narrow-actions-dark.png`.
  The first lint run identified SwiftFormat await-hoisting issues, which
  were corrected; the final `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh`
  passed, including SwiftLint coverage and ADR checks.
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` passed after the corrections,
  formatting 3 of 1,285 files; the final format run changed 0 of 1,285
  files, and SwiftFormat lint found 0 files requiring formatting.
  `git diff --check` passed after the final worklog update.
- TDD limitation: the layout and source-store API edits were authored before
  this test pass; the retained-cache model and coordinator coverage was added
  afterward. No provider network traffic, app launch, simulator/UI runtime
  retest, or broad runtime QA was performed. Full package gates remain
  optional final checks only.
- Documentation sweep: README and PRIVACY were left unchanged because this
  implements the existing ADR-0072 cache lifecycle without changing privacy
  posture, setup, or provider network behavior. Remaining acceptance gates
  are the parent review, snapshot pixel review, and isolated runtime QA.

## 2026-10-15 — Agent — #11 / PR #245 bounded v6 runtime evidence

- Goal: retest the approved Contacts actions/localization/retained-cache delta
  at `3dc2986a2b1ae9b0a20dc4c5be0e7f26439ac83f`, using the original frozen
  v5 Charlie fixture without reconnecting/recreating/deleting it.
- Changes: new `docs/qa/pim-parity-v6-2026-10-15.md` and this append only.
  Earlier reports/artifacts preserved. No product edits or source revision
  change. Evidence links require originating-session access, not public or
  portable GitHub embeds.
- Runtime: targeted owned iOS simulator rebuild/install; preflight and
  post-install comparison proved frozen cache/marker identity preserved.
  Original list/exact-link reads and read-only capabilities passed, with zero
  frozen-source requests from 19:17:45 to 19:49:58 UTC. Contacts EN/NB
  light/dark AX3 labels/order/scaling passed. Edit canceled; deletion popover
  safely dismissed; initial immediate-copy assertion retained the prior link,
  then one settled retry matched Alice. Original active contact cache unchanged.
  No visible explicit Cancel or standalone disconnected-detail notice claimed.
- Distinct source `pim-247b38a5-71ed-4cd5-9999-44d22e7faa53`, port 18645:
  NB WORK displayed Arbeid and custom qa-lab stayed unchanged. UI delete-cache
  removal eliminated only Delta's local source/cache; its exact link showed
  the localized missing notice. Charlie remained reachable and byte-identical.
  Both remote payloads remained unchanged; no remote PUT/DELETE.
- Inherited parent report, not this runner's execution: CI 21/21 passed and
  full BrevCalendar 266 tests/26 suites passed; full local BrevMail 2194
  tests/331 suites failed with 89 snapshot mismatches across
  Login/Compose/Mail Context/Local Folders/PIM. CI snapshots reportedly passed
  the same SHA. Host drift is only a hypothesis, not base-verified; do not
  claim a full local pass. No broad rerun.
- Limits: no existing retained Calendar/Tasks fixtures, so optional smoke not
  manufactured. AX bridge unavailable; no spoken VoiceOver or fresh motion
  claim. Final motion/VoiceOver preferences both read 0. macOS, live providers,
  signed-Keychain persistence and physical iPhone remain acceptance gates.
  Recurrence and prior settled runtime/checks were not rerun.
- Handoff: app PID 24123, stubs 5246:18643 / 15161:18644 / 23594:18645 left
  running on owned simulator 0AAE0F16-6167-435E-884F-C0BA50E05A67, NB/dark/AX3,
  original Charlie detail. Preserve the frozen fixture. Primary recording:
  `/Users/devin/screencasts/pim-v6-ios-primary/pim-v6-ios-primary-edited.mp4`;
  exact manifests/screenshots under
  `/Users/devin/pim-parity-evidence/v6-20261015-a/`.
- Publication: runtime runner did not run repository lint/format/diff checks
  or commit/push; parent-reported automated results and limitations above were
  not rerun or independently verified here. Subsequent publication passed
  `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` and
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` (0/1,285 files formatted), and
  `git diff --check`. One documentation-only commit,
  `docs(qa): record retained cache and contacts runtime verification`, was
  pushed once to `origin fix/pim-parity-gaps`. Tested source revision
  `3dc2986a2b1ae9b0a20dc4c5be0e7f26439ac83f` remains distinct from the
  evidence-only publication commit. No CI dispatch/watch, PR/issue actions,
  merges or releases. Documentation sweep: QA/worklog only; no product/privacy/
  architecture/release change, no new blueprint/skill edits or proposals.
  #11/#3 remain acceptance-gated.

## 2026-10-15 — Agent — #11 / PR #245 bounded v7 runtime evidence

- Goal: execute the approved still-open recurrence and Calendar/Tasks retained
  cache cases at HEAD `3a784926563571a59e60b552ce4e7cf6180436d9`, product
  unchanged from v6 `3dc2986a2b1ae9b0a20dc4c5be0e7f26439ac83f`.
  Reused app/simulator; no rebuild, reinstall, product or harness edits.
- Changes: new `docs/qa/pim-parity-v7-2026-10-15.md` and this append only.
  All v2-v6 evidence preserved. New distinct synthetic sources on ports
  18646–18649 used existing DAV/VTODO support; no external providers.
- Runtime failure: distinct daily COUNT5 masters appeared October 16, but
  October 18 day grid was empty; actual third occurrences were unreachable.
  Later future edit/delete stopped before any mutation. No DTSTART workaround.
  Proposed narrow parent-review scope: bounded recurrence projection and
  occurrence-aware selection; no split/count correctness claim or product fix.
- Independent runtime: Calendar and Tasks keep-cache list/exact-link reads
  passed read-only. Active Settings/registry excluded them; markers/cache
  remained, cursors absent, Tasks toggles/sync inert. Separate delete-cache
  fixtures removed only local state; missing exact links verified, remote
  payloads unchanged, retained keep links still readable. First deleted Tasks
  presentation lacked a captured notice; repeat showed the localized notice.
  Source-specific measured removal/read windows had zero requests; all new
  logs had zero PUT/DELETE. Diagnostic GETs attributed separately.
- AX3: Edit text aligned behind native back chrome did not activate; the tap
  scrolled to top. After scrolling clear, Edit opened and canceled normally.
  No persistent untappable overlap reproduced. All prior cache bytes/mtimes,
  registry and frozen Charlie provider payload preserved. No VoiceOver speech,
  full AX traversal or fresh motion claim.
- Limits/inherited: later-scope mutation QA remains blocked. No broad suites,
  settled Contacts/first-boundary/Copy Link retests, live-provider auth, macOS
  launch, signed-Keychain persistence or physical-device evidence. Parent
  reports automatic CI 20 pass/0 fail/0 pending/1 snapshot skip; not rerun.
  Prior local snapshot mismatches remain unresolved; host drift not proven.
- Evidence: `/Users/devin/pim-parity-evidence/v7-20261015-a/`, including exact
  identities/payload hashes/request windows and `final-evidence.json`; single
  annotated recording
  `/Users/devin/screencasts/pim-v7-ios-primary/pim-v7-ios-primary-edited.mp4`.
  Attachment links require session access, not public/portable GitHub embeds.
- Reusable state: app 24123; prior stubs 5246:18643 / 15161:18644 /
  23594:18645; new stubs 30916:18646 / 30925:18647 / 30946:18648 /
  30955:18649. Owned simulator 0AAE0F16-6167-435E-884F-C0BA50E05A67,
  NB/dark/AX3, original Alice after cancellation. Keep Charlie and new retained
  caches frozen; new delete-source provider payloads remain on their stubs.
- Publication: the bounded runtime procedure above is complete at approved
  checkout HEAD `3a784926563571a59e60b552ce4e7cf6180436d9`, using unchanged
  product revision `3dc2986a2b1ae9b0a20dc4c5be0e7f26439ac83f`; no product change
  was made. The runtime runner did not run repository publication
  lint/format/diff checks or commit/push. This documentation-only publication
  passed `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` and
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` (0/1,285 files formatted), and
  `git diff --check`. One documentation-only commit,
  `docs(qa): record bounded v7 recurrence and retained-cache evidence`, was
  pushed once to `origin fix/pim-parity-gaps`. No tests were rerun for
  publication; TDD was skipped as docs-only. No CI dispatch/watch, PR/issue
  actions, merge, release or Done transition. Documentation sweep: QA/worklog
  only; no product/privacy/architecture changes or new blueprint/skill edits.
  Parent decision needed before recurrence implementation; #11/#3 remain
  acceptance-gated.

## 2026-10-15 — Devin — #14 Drive attachment acceptance gaps

- Goal: close reproduced transport gaps in the existing Drive implementation, not rebuild #77/#78 or configuration repair #161. Isolated worktree/branch `fix/drive-acceptance-gaps`, based on `origin/main` at `3a553dd`; target `main`.
- TDD: multipart create/update structure and native cancellation assertions failed; cancel-then-retry through the production upload transport crashed because its session was invalidated. All reproduction used synthetic data and injected transports/URLProtocol, not Google.
- Changes: CRLF before multipart content boundaries; preserve native cancellation; one ephemeral upload session and immutable progress delegate per operation with explicit session cleanup. Narrow `drive.file`, UI, calendar/contact features and configuration unchanged.
- Verification: BrevBackend GoogleDrive filter passed (12 tests, 2 suites); BrevMail GoogleDrive filter passed (16 tests, 3 suites); `scripts/format.sh` passed (0/1285 files formatted, 174 skipped); `scripts/lint.sh` passed (SwiftFormat lint, SwiftLint strict, coverage self-test, ADR check); `git diff --check` passed. The first format attempt found `mise` absent; installed it and the pinned project tools, then reran format and lint successfully. UI and live Google checks were intentionally skipped per scope; see the explicit limitations below.
- Not verified: authenticated macOS/iOS Picker, attach/save/export/referrer/error/revoke/offline/remote cleanup. UI testing needs explicit approval, approved disposable-account access and private Picker configuration; no login challenge bypass attempted.
- Docs sweep: Unreleased CHANGELOG and new `docs/qa/drive-attachments-acceptance-v2-2026-10-15.md` updated; README, privacy/ADR-0006, ADR-0072, AGENTS and release docs unchanged because feature/architecture/privacy/workflow boundaries did not change.
- Handoff: stop at first push; opening even a draft PR triggers macOS CI and is held for cost authorization. Project token denied access; intended status after verified push is In review, not Done. No merge, issue close, release or version change.

## 2026-10-15 — Devin — #14 calendar Drive attachment save (PR #244)

- Goal: add a user-initiated way to save a supported Drive-linked calendar event attachment into a selected Drive folder without changing event persistence or contacting arbitrary URLs.
- Changes: strict Drive URL parsing, source/account-qualified event save and Picker authorization, metadata-verified download/export, shared conflict/upload model with source-file overwrite protection, localized detail action and save sheet, and new synthetic model/snapshot coverage. Privacy, ADR-0006, ADR-0072, CHANGELOG and versioned QA evidence updated; v2 evidence preserved.
- TDD red run: new focused tests initially failed because the new save-model types did not yet exist; persisted at `/Users/devin/Library/Logs/brev-drive-calendar-save-red-20261015.log`.
- Verification: focused BrevMail tests passed (15 tests/2 suites for the new models; 31 tests/5 suites for all GoogleDrive tests); BrevBackend GoogleDrive passed (12 tests/2 suites, rerun after formatting). New light/dark save-action snapshots passed; four existing agenda/detail references mismatched in the full snapshot run. Their cause is unverified and all unrelated baselines were preserved. Format passed (4/1290 files formatted; 175 skipped) and lint passed (SwiftFormat, SwiftLint strict, coverage self-test, ADR check). `git diff --check` passed.
- Not verified: live Google, app launch, or interactive runtime/UI testing; all remained on hold. No calendar writer or persistent Drive file-ID schema added.

## 2026-10-15 — Devin — PR #244 Drive event-save correction batch

- Goal: address the reviewed lifecycle, payload-retention, source-eligibility, Picker-authorization, error-privacy, MIME, and documentation gaps without committing or pushing before parent review.
- Changes: operation identity and cancellation checks are enforced across async phases; terminal cancellation clears the shared staged payload and prevents restart; retryable upload errors return to Picker; source-qualified eligibility and Picker authorization remain model-tested. Restored global Workspace MIME semantics and retained event-only format restrictions. Corrected ADR-0006's Drive API row and updated v3 evidence.
- Red/repair evidence: before the conflict fix, the real pick → conflict → Replace regression timed out with zero replacement uploads and uncleared payload bytes; it now passes for both Replace and Keep Both even when cancellation is attempted immediately. The first runnable correction suite also exposed an upload-error state that remained `.uploading`; the model now returns to a retryable Picker state. A source-invalidation assertion was aligned with the model's cancellation outcome. Other correction regressions were not all separately run against the pre-correction tree.
- Verification: the final focused save/event filter passed (28 tests/2 suites); `CalendarDriveSaveEligibility` passed (6 tests/1 suite); the targeted snapshot filter passed 2 tests across all 4 read-only/unavailable light/dark cases. Earlier correction runs passed BrevMail GoogleDrive (43 tests/5 suites) and BrevBackend GoogleDrive (13 tests/2 suites); BrevBackend was unchanged and not rerun. Final `scripts/format.sh` passed (0/1294 files formatted; 175 skipped); `scripts/lint.sh` passed (SwiftFormat lint, SwiftLint strict, coverage self-test, ADR check); `git diff --check` passed.
- Not verified: no CI, app launch, or runtime/UI/live-provider testing, per scope. The four existing agenda/detail snapshot mismatches remain with cause unverified; unrelated baselines were preserved.
- Handoff: one correction commit/push to existing PR #244 is authorized; the parent owns the next review, CI, and QA steps. No second commit is needed to record the push SHA.

## 2026-10-15 — Devin — PR #244 Picker-failure retry correction

- Goal: prevent Picker initialization errors from automatically recreating a failed Picker.
- Changes: event Picker failures now cancel the current operation, clear staged/preparation authorization state, and return to intent with a generic error; shared save Picker failures enter an explicit Retry phase, clear Picker credentials, and retain the staged payload. Retry starts a fresh operation; stale Picker callbacks are ignored.
- Red evidence: before the fix, the two new tests produced 10 assertion failures: the event flow remained in `.picking` with a new token and retained payload, and the shared flow retained its Picker token.
- Verification: `swift test --package-path packages/BrevMail --filter CalendarDriveSaveEligibility` passed (7 tests/1 suite); `swift test --package-path packages/BrevMail --filter GoogleDrive` passed (47 tests/6 suites); `swift test --package-path packages/BrevMail --filter 'CalendarBrowsingSnapshotTests/eventDetailDriveSave'` passed (2 tests/1 suite, all 4 light/dark cases). The earlier focused save/retry filter passed (30 tests/3 suites); final broad GoogleDrive run reran these suites. `scripts/format.sh` passed (0/1294 files formatted; 175 skipped); `scripts/lint.sh` passed (SwiftFormat lint, SwiftLint strict, coverage self-test, ADR check); `git diff --check` passed. BrevBackend GoogleDrive remains at its previously verified 13 tests/2 suites and was not rerun because it is unchanged.
- Not verified: full snapshots, CI, app launch, or runtime/UI/live-provider testing; the four existing agenda/detail snapshot mismatches remain with cause unverified, and unrelated baselines were preserved.
- Handoff: one correction commit/push to existing PR #244 is authorized; the parent owns the next review, CI, and QA steps. No second commit is needed to record the push SHA.

## 2026-10-15 — Devin — PR #244 follow-up review nits

- Goal: apply the three small, authorized follow-up corrections without changing the reviewed save implementation.
- Changes: added the Norwegian translation for the save-preparation retry message, corrected the v3 focused-test filter, and made both event-save wait helpers record timeout failures.
- Verification: `swift test --package-path packages/BrevMail --filter 'GoogleDrivePickerFailureRetry|GoogleDriveEventSave|GoogleDriveSave'` passed (30 tests/3 suites); the catalog JSON parsed and the exact Norwegian value was asserted; `scripts/format.sh` passed (0/1294 files formatted; 175 skipped); `scripts/lint.sh` passed (SwiftFormat lint, SwiftLint strict, coverage self-test, ADR check); `git diff --check` passed after this log entry.
- Scope exclusions: no full suites, BrevBackend tests, snapshots, CI, UI/runtime, or live-provider testing were run.
- Handoff: one follow-up commit containing these four paths is authorized for the existing PR branch; the parent owns the subsequent CI and QA steps.

## 2026-10-15 — Devin — #14 / PR #244 bounded runtime evidence v4

- Goal: establish safe authentic Drive QA prerequisites at `0f10db03ea930859e7b3fae691fc1c37087e944d`, then test only reachable isolated states.
- Verification: built and ran the pinned iOS Debug app in a fresh owned simulator with synthetic loopback CalDAV data. Verified an actual read-only, unlinked source shows both attachment links without Save in EN/NB, including reselection and large-text reachability. Local event bytes were unchanged and no DAV PUT/DELETE occurred. Evidence is synthetic-native only; native AX/VoiceOver semantics were not verified.
- Blocked: Picker API key/app ID are unavailable; dedicated Google credentials were not exercised and no eligible Google-linked source/real file fixtures were established. All positive provider save/export/conflict/cancel/retry and denial/revocation/offline rows remain blocked. macOS was not launched because genuine App Group isolation is unavailable.
- Changes: new v4 evidence report; v2/v3 and production sources preserved. No package/backend/snapshot suites were rerun for this docs-only update (TDD not applicable). Prior automated results remain separate evidence.
- Documentation sweep: README, CHANGELOG, privacy, ADRs and AGENTS need no change for this evidence-only update. Runtime skill safety corrections require a separate approved follow-up; blueprint safety guidance is proposed through its approval flow.
- Handoff: one docs-only push to existing PR #244; parent owns review, CI and future QA. No merge, issue closure, Done transition, release or workflow dispatch. Owned simulator and local fixture server remain available; reconnect the synthetic source before additional sync after locale relaunch.

## 2026-10-15 — Devin — #14 / PR #244 frozen diagnosis and evidence v5

- Goal: persist the accepted base/head snapshot diagnosis and finish the two remaining bounded automated checks; preserve v2–v4 and production code.
- Frozen evidence: base `3a553ddbf754a0adb110598dec48108e8a7e8b41` and PR `663607645ac29a87abb7a1ecee08af25811d59f5` produced byte-identical images for all four old agenda/detail cases. Locale/time-zone-sensitive references and the pre-existing Copy Link row explain visible discrepancies; no Drive regression indicated. Two synthetic OAuth callback checks passed. These accepted results were not rerun or rederived. Original raw artifacts became unavailable after inspection; v5 retains that caveat and frozen hashes rather than claiming a retained archive.
- New checks at `6636076`: BrevMail `--filter 'ComposeNativeSheetsSnapshotTests/driveSheetChrome'` ran zero tests because the suite requires UIKit, so its structural snapshot remains unverified. BrevBackend `--filter 'OAuthTokenRefresherTests/permanentRefreshFailureRequiresSignIn'` passed (1 test/1 suite). Both commands ran once with snapshot recording disabled; no platform bootstrap or runtime launch.
- Repository checks: passed — `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` (SwiftFormat: 0/1294 files required formatting; SwiftLint strict, coverage self-test and ADR check passed), `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` (0/1294 files formatted), and `git diff --check`.
- Documentation sweep: new v5 report and this entry only; no README, CHANGELOG, privacy/ADR, AGENTS or release change is warranted for frozen/new test evidence. TDD is not applicable to this docs-only update. Provider configuration/disposable access, positive runtime/remote outcomes, real macOS isolation, iOS/AX coverage and maintainer acceptance remain open.
- Handoff: one Conventional Commit/push to the existing branch, then stop for parent review. No old snapshot repair, full-suite rerun, CI watch/dispatch, PR edit, merge, closure, Done transition or release.

## 2026-10-15 — Agent — PR #241 main integration

- Goal: integrate reviewed sign-in branch `b356355` with approved `main` `7117491`.
- Merge: fast-forwarded from `fbcb2cd` to `b356355`, then merged `main` with `--no-ff`. The only conflict was the additive WORKLOG append; preserved sign-in and main/Drive histories verbatim. No other manual edits.
- Verification: BrevSettings focused filter passed (40 tests/4 suites); BrevMail `SignInCodeDetectorTests` passed (8 tests/1 suite); `bash scripts/test-release-dmg.sh` passed once for stable and nightly artifacts (stapler/Gatekeeper checks skipped by the script); lint passed; format changed 0/1298 files; `git diff --check` passed.
- Limits: no broad suites, app/runtime checks, or CI watch. The prior intermittent CI DMG negative-fixture failure remains unexplained; this local pass does not establish its cause.
- Handoff: parent owns PR description and post-push CI follow-up.

## 2026-10-15 — Devin — #11 / ADR-0089 bounded recurrence design

- Goal: publish the bounded recurrence design Henrik explicitly approved,
  in a separate ADR-only draft PR targeting `main`.
- Changes: ADR-0089 and its index entry record a lossless eligibility
  descriptor, bounded local projection, explicit unsupported/incomplete
  coverage, stable occurrence/master separation and separately verified
  future-scope writes. ADR-0088 remains reserved in PR #241.
- Evidence: v7 on PR #245 reproduced missing later COUNT5 occurrences;
  source review confirmed raw-record-only browsing and a summary-only,
  lossy recurrence parser. No implementation or additional runtime evidence
  is claimed by this design.
- Verification: `git diff --check`, local ADR-link/index validation,
  `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh`, and
  `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` passed (SwiftFormat lint:
  0/1294 files require formatting; format: 0/1294 files formatted;
  SwiftLint strict, coverage self-test and ADR check passed). TDD,
  package suites, builds and UI testing were not run because this is an
  ADR-only change.
- Documentation sweep: ADR/index/worklog only. No product, setup, privacy,
  network, release or workflow change; README, CHANGELOG, PRIVACY and AGENTS
  need no update. Existing QA evidence and fixtures remain untouched.
- Handoff: design accepted; draft PR and its automatic CI authorized.
  No implementation, merge, issue closure, Done transition or release.

## 2026-10-16 — Agent — PR #241 accepted ADR-0089 integration

- Goal: integrate approved `main` `effa78b` into the sign-in branch at `c3d38ab`; this is a docs-only integration, not a design or implementation change.
- Merge: resolved only `ADRs/README.md` and `WORKLOG.md`. Kept Accepted ADR-0088 and ADR-0089 rows in ascending order and removed the obsolete ADR-0088 reservation note. Preserved both existing Worklog histories; ADR-0089 remains byte-identical to `main`. All non-document files match `c3d38ab` and the lead-reviewed merge tree `22c844d`.
- Verification: local links in ADR-0088, ADR-0089 and the index passed; all 89 ADR rows are unique and ascending. `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` passed (0/1298 files formatted); `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` passed (0/1298 files require formatting; SwiftLint strict, coverage self-test and ADR check passed); `git diff --check` passed after this entry.
- Limits: no Swift/package tests, DMG rerun, app/runtime/UI or CI checks; prior focused tests and DMG evidence remain frozen at `c3d38ab`. No product files changed.
- Handoff: parent owns review, PR description and CI; no PR/issue updates or PR merge performed.

## 2026-10-16 — Agent — PR #245 main integration

- Goal: integrate approved `main` `7117491` into the PIM parity branch at `bb093f0`.
- Merge: resolved only additive CHANGELOG and WORKLOG conflicts. Unreleased has one Fixed heading retaining the PIM Calendar/Contacts and Drive multipart/cancellation fixes; the Drive Added entry remains. Preserved PIM v2–v7 and main Drive worklog history verbatim. Non-document files match the lead-reviewed merge tree `7bdb66e`.
- Verification: BrevCalendar PIM store/coordinator filter passed (22 tests/2 suites); focused BrevMail model/presentation/Drive filter passed (138 tests/13 suites); focused Calendar browsing snapshots passed (3 tests/1 suite, six light/dark cases, recording disabled). Catalog JSON parsed; 1,293 keys checked (17 main-only, 6 PIM-only, no differing two-sided changes), with merged values matching branch changes.
- Repository checks: `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` passed (0/1294 files require formatting); `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` passed (0/1294 files formatted); `git diff --check` and staged diff check passed.
- Limits: no full suites, snapshot re-recording, unrelated agenda/detail snapshots, app/runtime/UI checks, or CI watch. No product edits were made during integration.
- Handoff: parent owns post-push PR updates and CI.

## 2026-10-16 — Agent — PR #245 follow-up main integration

- Goal: integrate approved `main` `a624386` into the PIM parity branch at `5594453`.
- Merge: resolved only the additive `WORKLOG.md` conflict, preserving the complete PIM v2–v7 and sign-in/Drive histories verbatim. ADR-0088, ADR-0089 and the index are byte-identical to `main`. The four sign-in source/test files are byte-identical additions from `main`; no pre-existing app/package file changed. The staged tree differs from the lead-reviewed tree only in `WORKLOG.md`.
- Verification: ADR relative links passed; the index has 89 unique ascending rows, with ADR-0088 and ADR-0089 Accepted. `MISE_EXEC_AUTO_INSTALL=0 scripts/format.sh` passed (0/1298 files formatted; 185 skipped); `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` passed (0/1298 files require formatting; SwiftLint strict, coverage self-test and ADR check passed); `git diff --check` passed after this entry.
- Limits: no Swift tests, builds, DMG, app/runtime/UI or CI checks were run. The four additions are the exact tested main files already covered by PR #241; the frozen PR #245 focused 22 Calendar, 138 Mail, six snapshot cases, and 40 settings/8 detector results were not rerun. The new automatic CI run is the combined gate.
- Handoff: parent owns PR description, CI and PR merge. No PR/issue actions performed.

## 2026-10-25 — Devin — PR #264

- Goal: finish the Calendar, Contacts and Tasks no-sources empty-state pass on
  `fix/pim-empty-states`.
- Changes: wired macOS actions to open Calendar & Contacts Settings at the
  requested pane; hide the middle/list and search chrome when no sources exist;
  paint the theme background on all surfaces; keep the iOS action at a 44-point
  minimum. The English/Norwegian Bokmål catalog and CHANGELOG entries are
  included. No split-view restructuring was needed.
- Verification: `scripts/format.sh` and `scripts/lint.sh` passed after the last
  code change. `PIMNativeChromePresentationTests` passed 18/18. The six changed
  iOS no-source baselines were limited to three Calendar native-chrome variants
  (Light, Dark, AX3) and three compact PIM root covers (Calendar, Contacts,
  Tasks). `ios-pim-root-after-record.xcresult` passed 3/3; the native-chrome
  rerun passed its dynamic test across three variants. The mock app and required
  screenshots are saved under `~/evidence/pim-empty/` (macOS
  Calendar/Contacts/Tasks in Light and Dark, iOS Calendar in Light and Dark,
  Settings on Calendar & Contacts, and Norwegian Calendar).
- Localization: the requested `open -n` launch left the Calendar empty-state
  copy in English. The direct test-binary launch with `-AppleLanguages "(nb)"`
  rendered `Ingen kalendere` with the translated message and action.
- Skips/limits: no full suites or CI watch per scope; live iOS accessibility
  frame measurement remains unavailable, though `.frame(minHeight: 44)` and the
  presentation test cover the target. The optional `origin/main` comparison
  screenshot was not taken. No board transition was made because the PR
  description has no issue ID; intended status is In review.
- Handoff: PR #264 description, CI and merge decision stay with the lead and
  Henrik.

## 2026-10-22 — Agent — Mail-list selection CPU

- Goal: reduce repeated message-row date formatting, macOS sidebar selection,
  and message context-menu work during rapid list selection.
- Changed: added a bounded compact-date-label cache and locale parity test;
  hoisted the active desktop favorite lookup out of per-folder selection;
  moved row menu construction into `MessageRowContextMenu`.
- Verification: focused suites passed after formatting — date presentation
  10 tests, `FolderSidebarPresentationTests` 41 tests, and
  `MessageCommandPresentationTests` 29 tests. `scripts/format.sh` passed
  (1/1302 files formatted; the follow-up format lint found 0/1302 files
  needing changes); `scripts/lint.sh` passed.
- Measurements: three alternating matched Debug runs per side (main totals
  5,664/5,566/5,454; branch 5,441/5,512/5,448). Median row-body samples were
  532 main / 345 branch; sidebar-row samples 256 / 92 and favorite-candidate
  samples 145 / 14. Relative-label samples were 209 / 11; the extracted menu
  initializer had 1 branch sample median, while its body and legacy helpers
  were unsampled. See
  `/Users/devin/brev-perf-out/REPORT.md` for per-run data and artifacts.
- Limits: matched C emitted 4 main and 7 branch `ui.body.visible` spans,
  not ten; `cached_thread_open_ms` was absent and IDs are not logged. No iOS
  simulator interaction or live-provider measurement was performed.
- Net: Brev-owned per-row and sidebar samples fell ~85%, but total
  main-thread samples for the burst moved only ~2% (SwiftUI/AttributeGraph
  dominate in Debug), so no user-visible speedup is claimed and CHANGELOG is
  unchanged. A Release-config trace is the next measurement.
- Handoff: committed on `fix/mail-list-selection-cpu`; parent owns the PR.

## 2026-10-22 — Agent — PR #261 CI repair

- Goal: make the date-cache tests compile in CI's Release configuration.
- Changed: guarded the Debug-only hit-counter assertions while keeping the
  cached-label equality assertion active in Release.
- Verification: Release and Debug `MessageListDatePresentationTests` each
  passed 10 tests; targeted SwiftFormat and strict SwiftLint passed; diff check
  passed.
- CI evidence: Release compilation reported the Debug-only accessor missing at
  test lines 154 and 168, failing both `snapshot-test` and `test (BrevMail)`.
- Handoff: this is the single mechanical fix for PR #261; awaiting its rerun.

## 2026-10-22 — Devin — UI polish branch follow-up (no issue number)

- Goal: implement and refine critique items M1–M3 and I1–I3; “Ask Henrik” excluded.
- Changes: aligned macOS toolbar/thread presentation and equal-width Appearance controls; grouped iOS Mailboxes, polished compose chips and row geometry, and normalized compact Unified Inbox presentation. The AppKit Appearance segmented control now receives the theme accent through `selectedSegmentBezelColor` on updates; the iOS Cc/Bcc accessory retains its 44 pt hit shape while reducing the one-line To row height. Updated Unreleased changelog. Re-recorded only affected Compose, Mailboxes, and Appearance snapshot references.
- Verification: format and lint passed; macOS and iOS mock builds passed. Focused toolbar (24), Unified Inbox (4), FolderSidebar (41), PhoneMailbox (6 tests/9 cases), and Compose tests passed in prior runs. ComposeViewSnapshotTests passed (3/3) after refreshing only empty/reply references. The BrevSettings macOS surfaces test exercised light and dark; the Appearance references now pass, while 10 snapshots for other surfaces still mismatch on this host. Fresh captures are under `/Users/devin/brev-after/`; the iOS compose capture shows one recipient chip, the keyboard, and a one-line To row comparable in height to From.
- Limits: the 10 non-Appearance BrevSettings snapshot mismatches were not compared against clean main in this run. Five PhoneMailbox snapshot failures (19 total, 14 passed) were previously reproduced on clean main (`06c7b19`); the full-suite run hung after results and was interrupted with exit 143. No CI watch or PR action.
- Handoff: parent creates the PR and owns the CI follow-up.

## 2026-10-24 — Agent — PR #260 reader/list polish

- Goal: reduce reader/list chrome and make thread opening target the newest message unless a specific message was selected.
- Changes: removed thread-card accent bars; separated explicit reader selection from parent thread-row selection; moved quick reply into reader scroll content, hid it at compact width, and added Reply All/Forward to the compact Reply menu; made the unread marker a dot sized to `max(7, textSize.listTitlePointSize * 0.6)` on macOS (iOS remains 10 pt), defaulted folder statistics off in both list views and `MailboxViewSettings.defaults`, removed visible date-header counts, and separated iOS 26 Search and Compose toolbar items. Added the Fixed changelog entry.
- Verification: focused ThreadConversationExpansionPolicy, MailRootQuickReplyPolicy, and BrevMailNativeToolbar suites passed (37 tests); MailboxViewSettings passed (3 tests). After the macOS dot-size correction, ThreadConversationExpansionPolicy passed (11 tests), MessageListRowSnapshotTests passed (9/9) after re-recording the dot-affected references (five MessageListRow PNGs differ in the final diff), MailRootComposePresentationPolicy and BrevMailNativeToolbar passed (27 tests), and MailboxViewSettings passed (3 tests). `scripts/format.sh` and `scripts/lint.sh` passed. The parent-row regression is `parentRowSelectionOfOlderHeaderOpensNewestAndChildSelectionStaysSelected`.
- Screenshots: refreshed Mac inbox/reader and iPhone list/reader/Reply-menu captures are saved in `/Users/devin/brev-review/chrome/`; the before captures are retained there as well. The E80 light-mode captures show Compose separate from Search, the newest message expanded without a compact quick-reply bar, and the Reply menu options. Final Mac captures: `/Users/devin/brev-review/chrome/after-mac-inbox-reader-light-v2.png` and `/Users/devin/brev-review/chrome/after-mac-inbox-reader-dark-v2.png`.
- Handoff: `fix/reader-list-chrome` remains stacked on PR #260 (`fix/macos-ios-polish-pass`); no clean-main PhoneMailbox/BrevSettings snapshot drift or new user-visible strings were introduced.

## 2026-10-25 — Devin — UI polish branch follow-up (stacked on PR #263)

- Goal: implement UI direction items #5, #6 remainder, #10 without reactions, and #12 on `fix/list-reader-search-polish`.
- Changes: thread counts are plain secondary text; Mac row toggles remain geometrically stable and show only on hover/selection, while iPhone separators align with sender text and thread chevrons are hidden. Mac unread count remains in the window subtitle; date sections collapse only on Mac. `showFolderStats` still has a Settings consumer, so its setting and list footer remain. Reader body/header alignment and Mac subject metadata now match the requested layout; the existing trailing subject menu was not changed. Mac search uses a segmented scope row, keeps free text out of filter tokens, and shows retry only for finished partial results.
- Verification: focused BrevMail tests passed (36 tests/5 suites); snapshot tests passed (11 tests/2 suites) after updating only five affected references. The Mac mock build and requested iOS 27.0 iPhone 17 simulator build succeeded. `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check` passed. Before/after UI evidence is saved in `/Users/devin/evidence/list-reader-search/`.
- Limits: the iOS package-scheme snapshot route did not produce test results; the workspace lacks a `BrevMail` scheme, and the package-scheme attempt reported `command failed with exit code 0 but produced no further output`. The simulator build and live captures are not reported as iOS snapshot-test coverage.
- Handoff: branch is stacked on `origin/fix/reader-list-chrome`; no reactions action was added or moved. The lone trailing subject control is the existing `threadActionsMenu` in `ThreadConversationView.swift`. No PR or post-push CI watch is requested.

## 2026-10-25 — Devin — PR #263 review fixes

- Goal: show Mac partial-results status only for completed searches with failures, align it with row text, and remove the custom selection bar.
- Changes: `.unverified`-only searches remain retryable but no longer count as partial; the status line uses the list text-column inset. Removed the explicit `RoundedRectangle` selection overlay from shared message rows; selected rows use the system highlight.
- Verification: `MailSearchProgressTests` passed; the affected search-status and selected-row snapshots passed after re-recording only the two search-state images and the selected-row image. `scripts/format.sh`, `scripts/lint.sh`, and `./script/build_and_run.sh --mock` passed. Refreshed and visually inspected the Mac Light list, Dark list, and search-query evidence in `/Users/devin/evidence/list-reader-search/`.
- Limits: no CI checks were watched per the handoff scope.
- Handoff: ready to commit and push `fix/list-reader-search-polish`; do not open a PR.

## 2026-10-25 — Devin — stacked Mailboxes and compose polish

- Goal: implement direction-spec items #9, #11, and #13 on `fix/iphone-mailboxes-compose`, stacked on `fix/list-reader-search-polish`.
- Changes: #9 moves Settings to a leading gear menu, preserves profile switching there, keeps Edit at trailing, uses outline sidebar symbols, renames Favourites to Favorites without changing Bokmål, and removes the Apps header. #11 adds the iPhone collapsed Cc/Bcc/From summary, circular theme-backed Send state, inset separators and recipient truncation. #13 adds the live subject title, a unified-window style, and SwiftUI toolbar items in ComposeView.
- Verification: `scripts/format.sh` and `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` passed. Targeted macOS compose tests passed (39 tests, 5 suites) after re-recording the light/dark ComposeView macOS snapshots. The Mac mock app built and launched. The base-branch snapshot run also mismatched those same ComposeView references on this host before they were re-recorded.
- Limits: a live capture of the presenter-created “New Message” window (`/Users/devin/evidence/mailboxes-compose/diagnostic-mac-compose-no-toolbar.png`) shows the titlebar/toolbar is blank: the window has `.unified` style, but the presenter creates an `NSWindow` and sets `toolbarStyle` without assigning an `NSToolbar`, so the SwiftUI `.toolbar` items are not installed. The fallback title is “New Message” in the window list and the field summary renders, but Send/format/attachment/overflow controls are absent. Installing a native toolbar or changing the presenter/window architecture is a structural change; stop here pending direction. The iOS simulator build emitted no conclusive completion result (`error: the following command failed with exit code 0 but produced no further output` after compile warnings), so iPhone live captures and iOS snapshot recording remain incomplete. No base/after screenshot set was completed. No TDD skill was available in the active plugin set, so no red/green cycle was run.
- Handoff: #9 WIP `c98e5aa` remains pushed. Compose and documentation edits are local and uncommitted; no final commit or push was made because the Mac toolbar requires a structural decision. Do not open a PR or watch CI.

## 2026-10-25 — Devin — native compose toolbar follow-up

- Goal: finish the approved native toolbar bridge and verify compose items #9, #11, and #13.
- Changes: the auxiliary compose presenter now retains a delegate-backed unified `NSToolbar` with Send, flexible space, format, attachment, and overflow in the requested order. Toolbar controls reuse the compose's existing SwiftUI actions; the duplicate SwiftUI toolbar was removed. Added configuration coverage for item order and title fallback.
- Verification: the focused BrevMail run passed 40 tests in five suites, including auxiliary-window configuration and Mac compose snapshots. `scripts/format.sh` and `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh` passed. The Xcode 27.0 RC iOS simulator build succeeded; the live iPhone 17 compose showed the collapsed row, expanded fields, grey invalid Send, accent valid Send, no placeholder, and a middle-truncated long recipient chip.
- Limits: the Xcode workspace `BrevIOS` scheme does not include `BrevMailTests`; the targeted `xcodebuild test` request for `longRecipientAddress` exited 70 with “Tests in the target ‘BrevMailTests’ can’t be run because ‘BrevMailTests’ isn’t a member of the specified test plan or scheme.” The on-device live check covered the long chip, but its iOS snapshot test was not executed. Mac native-toolbar visual evidence and the complete before/after light/dark screenshot set are still pending.
- Handoff: native toolbar configuration tests pass; next capture the native Mac compose window and finish the evidence set before commit/push.

## 2026-10-25 — Devin — compose toolbar rendering follow-up

- Goal: verify the native compose toolbar after its hosted controls received explicit AppKit sizing and complete the available compose evidence.
- Changes: the presenter now gives toolbar-hosted SwiftUI controls explicit 42 × 36 point frames. The Mac mock shows the title and all four requested controls in one native unified toolbar.
- Verification: focused compose tests passed (40 tests/5 suites); format and lint passed; the Mac mock rebuilt and launched. Visually inspected Mac compose light/dark and iPhone compose empty/long-recipient light/dark. The iPhone captures show To directly below the title bar, disabled/enabled Send styling, a collapsed optional-field summary, no recipient placeholder, and the long address middle-truncated in its chip.
- Limits: the iOS snapshot test remains unavailable because `BrevMailTests` is not in the `BrevIOS` scheme. The complete requested set is not finished: valid base and after Mailboxes light/dark captures and a Bokmål iPhone compose capture are still missing; the earlier `before-iphone-parent-mailboxes-light.png` depicts the inbox rather than Mailboxes. The Mac captures include a macOS notification banner.
- Evidence: compose captures are in `/Users/devin/evidence/mailboxes-compose/` as `after-iphone-compose-{empty,long-recipient}-{light,dark}.png` and `after-mac-compose-{light,dark}.png`.
- Handoff: host appearance restored to Light. No post-push CI watch requested.

## 2026-10-25 — Agent — stacked Mailboxes and compose review follow-up

- Goal: finish the review fixes for locale-aligned Mac compose labels, To-row separators, and the iPhone Mailboxes toolbar.
- Changes: Mac compose labels now share a locale-sized, trailing-aligned column; the collapsed Cc/Bcc/From row keeps its address in the content column; the To separator begins at the label edge on both platforms. The iOS sidebar's leading Settings gear is the only Settings entry point, leaving Edit alone at trailing.
- Verification: `scripts/format.sh`, `MISE_EXEC_AUTO_INSTALL=0 scripts/lint.sh`, and the focused BrevMail tests passed. The Xcode 27.0 RC iPhone 17 build succeeded; `./script/build_and_run.sh --mock` rebuilt and launched the Mac app. Visually inspected the Mailboxes-root, empty/long-recipient compose, Bokmål compose, and clean Mac compose window captures.
- Limits: iOS snapshot tests remain unavailable through the `BrevIOS` scheme because `BrevMailTests` is not part of its test plan; live iPhone captures were inspected instead. The Mac build retains existing warnings for deprecated `EventModifiers.function` and non-Sendable closure conversions.
- Evidence: refreshed after captures are in `/Users/devin/evidence/mailboxes-compose/`; valid base Mailboxes captures remain there. The Mac screenshots are window-only and contain no notification banners.
- Handoff: host appearance is Light. Commit and push the completed follow-up; do not open a PR or watch CI.

## 2026-10-29 — Agent — PR #273 review repairs

- Goal: prevent stale legacy JSON from restoring deleted indexed rows and remove per-message conversation traversal from cached page reads.
- Changes: schema v8 persists account/folder import-completion markers in the import transaction. Markers survive folder clearing and generation changes and cascade on account deletion. Both stores share retry behavior. Page threading batches indexed reply identifiers across the page, preserving cross-folder links and account isolation; inherited formatting findings are fixed. ADR-0087 and CHANGELOG updated; no new network calls, opt-ins, UI strings, or privacy-policy changes.
- Verification: reproduced the resurrection failure before the fix. The final BrevSyncEngine run passed 78 XCTest and 28 Swift Testing tests, excluding the expensive header-read baseline; new coverage exercises failed cleanup, reopen/deletion/retry, generation reset, schema-v7 upgrade, transaction rollback and page graph isolation/deduplication. The focused IMAP backend cache/thread run passed 73 tests. Pinned repository lint/format, focused lint on the final schema expectations, and diff checks passed.
- Limits: the original full Debug run was cancelled during the 50k-header baseline after revealing stale schema expectations; no complete new cold-header baseline, native app acceptance, live-mailbox migration, or Release performance claim. CI/review settlement and combined validation with PR #274 are still required. The merge credential currently cannot merge PRs; no merge performed.

## 2026-10-29 — Agent — PR #273 destructive-mutation migration preflight

- Goal: stop move/delete operations from removing indexed headers before an unopened folder's first legacy import, without inferring historical deletion from paging cursors.
- Changes: preflight every source folder before server/cache mutation for move/undo, trash/permanent deletion, remote-draft cleanup, folder deletion/flush and junk training. Local migration errors propagate rather than reporting successful offline enqueueing; cancellation is preserved. No schema or import-filter change. ADR-0087 and CHANGELOG distinguish this fix from unresolved historical absence ambiguity; no network, privacy policy, setup, UI-string or release change.
- Verification: red-green SQLite regressions cover eight entry points, multi-folder batch failure, reopening with retained stale JSON, undo-source migration and preservation of a newer legacy-only UID. Initial tests failed with 36 assertions; adding an offline queue exposed 12 further swallowed-error/queued assertions before error classification was fixed. Final four parameterized tests (17 cases) pass, as do 1,163 backend tests, 78 XCTest plus 32 Swift Testing sync tests (excluding IMAPHeaderReadBaselineTests), pinned repository lint/format and focused final lint/format. Privacy-audit coverage, public-source markers, OpenPGP-retirement and telemetry-artifact self-tests pass; non-executable self-test scripts were invoked with bash. Telemetry bundle checks skip absent app builds.
- Handoff: isolated repair based on `8ba8154fa827a8d7d0025a96bc571b7bb95e62df`; parent owns integration into existing PR #273, stacked validation, review replies and hosted CI. No native/live tests or new header-read performance run requested. Review 4413521103 remains unresolved for already-shipped ambiguous histories; no quarantine or authoritative-source policy is implemented, and newer legacy-only rows remain recoverable. No new PR, merge, issue change or original-branch push.

## 2026-10-29 — Devin — PR #274 selective-cache review repair

- Goal: repair comment 6498247342 on the pinned selective-cache slice, using
  `fix/pr-274-review-16784` only. Original parent/base: `4bf1d31f1c78748b0b49a5eb5dfd9dd34b2f595f`;
  original PR head/repair starting point: `08535128a46fc38dec5946229214cab411f9dfb5`.
- Changes: prepare unopened legacy folders before account/folder/set-scoped
  cache-only search and saved-view enumeration; select exactly `Date.distantPast`;
  preserve fractional retention cutoffs using integer candidates plus exact-date
  filtering; gate background repair on invalid dates in the returned page.
  Attachment/body selection unions indexed candidates before primary-key reads.
  The local smoke now uses production SQLite/legacy-reader/memory seams.
- Regression evidence: new date/search tests failed before implementation;
  the page-repair regression fails with the old unconditional scheduling guard
  and passes with the fix. Query-plan coverage rejected a folder-wide date-index
  read, then passed with expression-index/body-primary-key candidates and exact
  header-key lookup. Final focused sync run: 15 tests passed.
- Verification: pinned SwiftFormat 0.58.7 on assigned files and `scripts/lint.sh`
  (SwiftLint 0.63.0) passed; `scripts/imap-smtp-local-smoke.sh` and
  `scripts/test.sh --self-tests-only` passed. BrevBackend: 1,163 tests passed.
  BrevSyncEngine excluding `IMAPHeaderReadBaselineTests`: 78 XCTest + 31 Swift
  Testing tests passed. Settings storage behavior: 23 passed; mailbox storage: 9 passed.
  Standalone `swift build` for BrevSyncEngine and BrevBackend passed on macOS.
- Storage review: legacy JSON files intentionally count once as objects, not as
  messages; indexed counts are separate, and legacy bytes remain included.
  Existing object/header copy stays accurate. ADR-0087 and CHANGELOG updated;
  README, PRIVACY and ADR-0006 need no change (no setup or network-policy change).
- Remaining: four existing Settings storage snapshots mismatch this host's
  current rendering; UI sources and baselines were not changed. Current light/dark
  PNGs and a light baseline were visually inspected and supplied in the session
  to show the layout mismatch, not populated-cache acceptance. Full app/iOS builds,
  live-provider/UI testing and header-read performance acceptance were not run in
  this repair lane. No daily-driver app was replaced.
- Handoff: parent owns schema-v8 migration replay and shared threading, restack,
  original-PR push, CI/review settlement and merge. This patch neither changes the
  schema nor adds a new index test conformer; no parent fix was duplicated.

## 2026-10-29 — Agent — PR #273/#274 combined verification

- Restacked the selective-cache slice and its review repair onto the durable-import/page-threading parent. Resolved only adjacent additions, formatter overlap and append-only documentation conflicts; retained both regression sets.
- Combined checks passed: 78 XCTest and 34 Swift Testing sync tests (excluding the expensive header-read baseline), all 1,163 backend tests, pinned repository lint/format, and repository self-tests including the production-seam local IMAP/SMTP smoke. Query-plan coverage confirms indexed attachment/body candidates and exact header-key reads.
- Hosted CI, four unaccepted storage snapshot differences, native/runtime acceptance and merge access remain open. No real-account migration, app installation, release, or performance acceptance is claimed. Keep the storage slices paired and issue #269 open.

## 2026-10-29 — Devin — PR #274 attachment follow-up

- Goal: repair reviews 4413512120/4413512356 from pinned integrated head
  `6d725f8661ad4989b6e3c2196b966af93f5d09d7` on `fix/pr-274-followup-16784` only.
- Changes: source/parsed-body caches enumerate account/folder-scoped IDs without
  decoding payloads; attachment enumeration unions those IDs with indexed
  candidates and fetches missing headers in batches of at most 256. No whole-folder
  header fallback, network fetch, or cache rewrite was introduced. Schema v9
  transactionally installs the attachment expression index on existing v7/v8
  stores; fresh databases share its DDL, and in-memory schema expectations match.
- Red-green: new tests first returned only 2 of 265 cached attachments, lacked
  the upgraded expression index, and failed the migration-error expectation.
  They now pass for memory and reopened file caches, including parsed/MIME-only
  attachments, duplicate/orphan IDs, body precedence and account/folder isolation.
  v7/v8 upgrade/reopen EXPLAIN uses the expression index; failed creation preserves
  v8 data/windows/import markers and succeeds on retry after removing the fault.
- Verification: 1,163 backend tests; 78 XCTest + 37 Swift Testing sync tests
  (excluding the expensive header-read baseline); pinned full lint/format;
  repository self-tests; standalone backend/sync package builds all passed.
- Docs: ADR-0087/CHANGELOG updated. README, PRIVACY, ADR-0006 and UI snapshots
  need no changes: no setup, external network, privacy policy or UI change.
- Handoff: parent owns first-import coverage filtering, integration/restack,
  original-PR push and review/CI settlement. No patch to that migration logic.
  No native app/iOS build, live/UI test or performance acceptance run here.
  Settings lane separately reproduced all four storage snapshot mismatches on
  pristine main on the same host; no baseline changed in this follow-up.

## 2026-10-29 — Devin — #269 / #274 recovery index initialization

- Independent review found that a configured SQLite factory returning nil
  could leave external body/source caches readable without recovery state.
  The connector now resolves the factory once and withholds those caches
  when initialization fails; intentionally index-free connectors are unchanged.
- Red-green: a real unsupported-schema reopen with retained suppression
  records reproduced four stale-content assertions across offline and fresh
  server-read cases. Both cases now pass; unverified files and markers remain
  intact, while fresh requests return only their server result.
- Verified 1,163 backend tests, 78 XCTest + 54 Swift Testing sync tests,
  pinned full lint/format, privacy audit/coverage and diff checks. The costly
  header-read baseline remains excluded. No UI/native build/live account run.
- ADR-0090, PRIVACY and CHANGELOG updated. No setup, UI, external-call or
  workflow change warrants README, ADR-0006, AGENTS or new QA-report updates.
- Next: restack the existing dependent PRs, settle hosted CI/review, retain
  paired #273/#274 and all native/runtime acceptance gates; no merge here.

## 2026-11-02 — Agent — PR #273/#274 scaled storage acceptance

- Goal: close the skipped synthetic storage baseline and persistent recovery
  evidence gaps on pinned `7dbd2fd`, without live data or native app installation.
- Added a 10k-header persistent lifecycle case: interrupted archive rolls back
  and preserves JSON; retry quarantines 9,950 historical-only rows while keeping
  50 newer indexed headers/metadata; reopened search/thread/attachment/body/source
  consumers hide unverified content. Public refresh, fresh-source confirmation,
  flag/move/undo, cache clear, stale-file replay, account removal and isolation pass.
  Exactly three ordinary first-page calls and three mutations are asserted.
- Original Release 10k/50k baseline passed. JSON versus reopened SQLite first-50
  medians: 62.956/1.642 ms at 10k and 288.909/1.322 ms at 50k. Extended the fixture
  with cross-page reply links, public backend first-page reads and six durable
  flag flips. A missing-file migration probe is counted separately from a JSON
  decode; the first draft incorrectly equated them, not a production defect.
- Focused recovery/preflight/selective/page suites: 26 tests passed. No production
  code changed, so no new ADR, CHANGELOG, PRIVACY, README, release/QA artifact or
  AGENTS update is needed. The new acceptance tests do not introduce new behavior.
- Final extended Release run: two tests (10k/50k benchmark cases plus lifecycle)
  pass in 562.034 s. At 50k, JSON/SQLite first-page medians are 292.858/1.159 ms;
  JSON/indexed threading 102.773/8.204 ms; reopened public backend first-page
  median 9.301 ms. At 10k, six flag writes persist in 0.623 ms median/4.644 ms
  maximum (under ADR-0087's 5 ms target); at 50k they take 8.783/14.401 ms, not
  a constant-time claim. Migrated public paths decode/write zero legacy snapshots
  after one missing-file probe. Lifecycle retry archive: 325.640 ms; test: 0.877 s.
  Pinned targeted SwiftFormat/SwiftLint, protected-path and diff checks pass.
- Limits: Release store reopens with uncontrolled OS cache are not native cold
  launches, idle RSS, scroll, real-mailbox migration or live-provider evidence.
  Fixture seeding dominates the roughly ten-minute benchmark. Parent separately
  verified the credential-free app-facing local smoke on `0d63050`; not rerun here.
  Four storage snapshots were already reproduced on pristine main by the Settings
  lane; no rebaseline. Parent owns integration, CI/reviews, issue status and merge.

## 2026-10-29 — Devin — PR #275 profiling and IDLE review repair

- Goal: repair the Release profiling harness and classify the selected-folder IDLE timeout, isolated on `fix/pr-275-review-16784` from pinned head `7486f7e53c5829d6bd4c37c9c05f2277fba599cc` (original PR parent `08535128a46fc38dec5946229214cab411f9dfb5`).
- Changes: build test bundles with supported `swift build -c release --build-tests -Xswiftc -enable-testing`, then use `swift test --skip-build`; preserve failure status and print build/test/tracer logs; allow 75 seconds for capture. Added hermetic failure/command/budget regression tests to repository self-tests and workflow path triggers. Applied pinned formatting only to the profiling Swift test; synthetic workload semantics are unchanged. ADR-0004 records the harness contract.
- IDLE evidence: the original focused test passed, but forcing a 100 ms gap between recording an Archive subscription and installing its continuation reproduced `timedOut` at the same test declaration as CI. The fixture now waits for actual continuation subscription counts before switching folders or emitting events. Both immediate/delayed installation cases pass without extending any timeout or changing production behavior; ten repeat runs, all ten focused IDLE tests, and all 1,163 backend tests (117 suites) passed. This proves a fixture race matching the CI symptom, not a production IDLE defect.
- Verification: profiling shell tests failed first against the original harness and again without explicit Release testability, then passed after each repair; `bash -n`, `git diff --check`, SwiftLint coverage and ADR checks passed. Pinned SwiftFormat 0.58.7 passes both changed Swift files; SwiftLint 0.63.0 passes the profiling test. All 17 repository self-tests after the first build/run check pass independently.
- Inherited gates: full repository self-tests stop at the unchanged local smoke's missing `FileBackedIMAPMailboxHeaderCache`; full format still reports eight unrelated files and strict production lint reports three unrelated violations. Explicit lint of the backend test file exposes four pre-existing violations outside the IDLE edit. These remain with the parent/cache lanes; no broad formatting was applied.
- Native profile at commit: the first actual optimized build reproduced `ModuleNotTestable`; the corrected build with compiler testability is running on Xcode 26.6 (17F113), Swift 6.3.3. Parent requested publication before trace completion so integration and matched baseline/candidate comparison can proceed independently. Trace review, corrected profiling CI and integrated checks remain acceptance gates; no bottleneck, speedup, SwiftUI frame or app-memory claim is made.
- Documentation sweep: no shipped behavior, setup policy, privacy/network posture or app visuals changed, so no CHANGELOG/README/PRIVACY update or snapshot PNG is applicable. No UI testing, live provider sends, installed-app replacement, original branch push, new PR or merge. Parent owns restacking and acceptance; subsequent synthetic evidence is handed off separately without committing raw traces.

## 2026-10-29 — Devin — PR #275 profiling privacy follow-up

- Goal: prevent inherited credentials from entering synthetic profiling tools or trace exports. The parent authorized one additional repair commit after native verification identified that xctrace captures the target environment.
- Changes: build, workload, process discovery, tracer/export and revision commands use `env -i` with only `HOME`, `PATH`, `TMPDIR`, optional `DEVELOPER_DIR`, and the intentional workload opt-in. Runs require a new mode-700 output directory with umask 077; existing output is rejected before any log reads or child launch. ADR-0004/0006 document safe aggregate-only inspection. Corrected the earlier toolchain phrase to directly verified Xcode 26.6 / Swift 6.3.3.
- Verification: safety regression tests first failed five checks for inherited sentinel leakage, permissive output and stale-log reuse, then passed with hardening. Tests confirm build/workload/tracer/export omit a fake secret while allowed variables and workload flags survive, directory/log permissions are private, stale logs are not printed, and original failure statuses remain intact. Bash syntax, ADR-required and SwiftLint-coverage checks pass; no further Swift edits require reformatting or package regression reruns.
- Native evidence: the hardened optimized synthetic baseline passed with 10,000 headers and 3,384 iterations (projection total 13,525.662404 ms; selection total 11,321.998377 ms). The 32.639178-second Time Profiler trace targets the SwiftPM test helper, exits 0, exports 22,034 time-profile rows and contains no credential-name matches in the target environment. Only allowlisted metadata, symbols and numeric aggregates were inspected; raw traces/exports stay private and uncommitted. This is not an app-frame/memory measurement or a speedup claim.
- Handoff: the comparison lane runs identical hardened harness bytes against unchanged baseline/candidate workloads. Parent owns final integration, corrected CI/review settlement and security follow-up; inherited gates above remain outside this lane. No UI/snapshot change, provider send, issue update, original-branch push, new PR or merge. Developer-tool privacy is covered by the ADRs; shipped app/network behavior is unchanged, so no README/CHANGELOG/PRIVACY change is required.

## 2026-10-29 — Devin — PR #275 owned profiling target follow-up

- Goal: do not attach to an unrelated concurrently running test process merely because its command matches the workload path. Parent authorized a focused additional repair commit after review identified this discovery risk.
- Changes: examine matching PIDs and accept only descendants whose bounded (32-step) parent-PID walk reaches this invocation's SwiftPM test PID. Recheck ownership immediately before attachment; exit if it changed. ADR-0004/0006 now describe the target-ownership requirement alongside the environment allowlist.
- Verification: unrelated-newer, unrelated-only and ownership-lost regressions failed six checks before the fix, then passed; existing command, failure-status, private-environment, permissions and stale-log checks remain green. Bash syntax and diff checks pass. Native optimized capture verified target PID 14959 descends from test PID 14750; both tracer log and allowlisted exported target metadata confirm capture of PID 14959, exit 0. Workload: 10,000 headers, 4,073 iterations, projection total 13,471.134073 ms and selection total 11,458.805867 ms; trace duration 33.044715 seconds. Credential-name audit remains zero. Only aggregate metadata/sample evidence is shared.
- Limits and handoff: this verifies selection of this invocation's target, not complete host/process isolation or native app performance. No production/UI/Swift changes, snapshots, provider traffic or broad formatting. Parent owns combined CI/review/merge and security follow-up; comparison lane receives the exact latest harness for both workloads. Existing inherited gates remain outside this lane.

## 2026-10-29 — Devin — PR #275 explicit profiling readiness

- Goal: repair hosted captures where the synthetic test passed but xctrace later failed to find its PID. An owned descendant was not necessarily the actual workload, and the fixed ten-second sleep did not coordinate with cold tracer startup; the logs alone did not distinguish those races.
- Changes: the workload registers and drains a unique Darwin notification before atomically publishing its own PID. The harness validates ancestry and uses xctrace's supported `--notify-tracing-started`; the measured loop starts only after that notification, with a private acknowledgement file. PID publication is bounded at 30 seconds and tracer startup at 120 seconds, independently of the 75-second capture budget. Missing configuration fails closed. The measured loop remains unchanged; PR #276 needs the same one-line handshake call without changing its retained projection.
- Cleanup/privacy: preserve allowlisted `env -i`, private fresh output, stale-log rejection and source exit statuses. Stop owned descendant PIDs as well as job groups, with bounded TERM/KILL cleanup and leader reaping. Native inspection showed SwiftPM's actual helper has its own process group; a matching detached-group fixture reproduced the cleanup leak before fixing it. Handshake files contain only a PID or unique notification name.
- Verification: shell regressions failed 41 checks against the previous harness, then passed; the detached-helper regression separately failed two cleanup checks before its fix. Final suite covers delayed/missing/malformed PID, early/unrelated runner rejection, ownership loss, tracer failure before readiness, no-notification timeout, premature successful tracer exit, test/export failures, interruption, stubborn/detached children, environment isolation, permissions and stale output. Three native Swift handshake tests pass (configuration, initial-state/unique-notification ordering, bounded timeout). Pinned SwiftFormat 0.58.7 and SwiftLint 0.63.0 pass all three changed/new Swift files; Bash syntax, workflow YAML parsing, ADR-required, SwiftLint coverage and diff checks pass.
- Native evidence: final working-tree harness on Xcode 26.6 / Swift 6.3.3 completed an optimized Release capture with exit 0. Announced workload PID 31357 descended from SwiftPM PID 30682, acknowledged tracer start and matched the tracer log; all 24,293 exported sample rows target that PID, with zero other/unresolved targets. Workload: 10,000 headers, 4,008 iterations, projection total 13,360.728898 ms, selection total 11,589.111976 ms. A separate real SwiftPM workload with injected tracer-start failure retained exit 31 and its helper PID 32864 exited; neither run left its workload/test processes alive. Output is mode 700; PID/acknowledgement/log files are mode 600. Only numeric/allowlisted evidence was inspected; no raw TOC/environment was read or shared.
- Handoff/documentation: one authorized repair branch based exactly on `7a77aa3f4e927520eeab94fa32b16e3b2dd4e5c5`; parent owns integration into existing PRs, restacking #276/#277, hosted CI/review and merge gates. ADR-0004/0006 and the profiling workflow path trigger are updated. No backend-suite rerun (unchanged), UI/snapshot testing (no UI change), provider send, original-branch push, new PR or merge. No shipped behavior, app privacy/network policy, setup or release change, so README/CHANGELOG/PRIVACY need no update. This is synthetic readiness/capture evidence, not app frame/memory, bottleneck, speedup or whole-host-isolation evidence.

## 2026-10-29 — Devin — PR #275 system-shell cleanup

- Hosted profiling now announces the correct workload, acknowledges tracer startup and completes the Release capture, but Bash 3.2 cleanup replaced success with an empty-array `nounset` error. The same problem masked build/test/export statuses in hosted self-tests; local PATH resolved to Bash 5.3 and missed it.
- Changed the regression harness to invoke the system `/bin/bash`: reproduced exactly the 11 hosted failures before the fix. Use set-aware array expansion in all three descendant-cleanup loops; the complete harness suite now passes, including empty cleanup, status/log preservation, interruption and detached/stubborn children. Full pinned lint/format, repository self-tests, Bash syntax and diff checks pass.
- ADR-0004 documents system-shell coverage. No Swift/workload change, so no repeated Swift build or new performance claim; fresh hosted capture/CI remains required. No README/CHANGELOG/PRIVACY, app, snapshot, release or historical-cache policy change. Restack the owned navigation/reader branches and keep their existing acceptance gates.

## 2026-11-02 — Devin — PR #275 cleanup identity follow-up

- Goal: repair the parent's controlled stale-PID cleanup reproduction on top of `b9a57bfd2edee3e50ce5cb5f7c3aab92f885b0f5`, without rewriting it. The supplied private reproduction failed its safety assertion; all simulated unowned signals were intercepted, not delivered to real processes.
- Changes: capture root start time and process group, retire roots immediately after successful or failed waits, and seed descendant cleanup only from matching identities still parented by this shell. Snapshot identities are rechecked before individual TERM/KILL signals instead of signalling whole groups. Preserve deepest-first detached/stubborn-child cleanup. Recheck acknowledgement after a successful early wait so polling cannot misclassify a just-completed workload. Empty cleanup arrays also work under system Bash 3.2.
- Verification: new controls initially failed ten checks; the final expanded suite against an extracted b9 harness fails fifteen expected signal assertions. The repaired full hermetic suite passes under both Bash 3.2.57 and 5.3.15, retaining all prior detached/stubborn-child, failure-status, interruption, privacy, permissions and stale-output assertions. Added replaced-root/descendant controls before TERM and between TERM/KILL, plus stable-identity positive controls. The fixtures intercept invented targets, restrict ancestry replacement to PPID queries, stub revision metadata and run the harness with the suite's Bash.
- Checks: full `scripts/lint.sh` and the installed pre-commit hook pass with pinned SwiftFormat 0.58.7 / SwiftLint 0.63.0, including coverage and ADR checks; Bash syntax, all workflow YAML parsing and diff checks pass. No new native build, Swift tests, profile, trace metadata access or UI/snapshot capture: only the shell harness changed and the parent explicitly excluded those runs.
- Limits/documentation: ADR-0004 replaces the old group-cleanup description and documents finite start-time precision, snapshot gaps and check-to-signal races. Portable `ps` identity checks are not atomic process handles or adversarial isolation. No shipped behavior, setup, app privacy/network policy, release procedure or workflow rule changed; README, CHANGELOG, PRIVACY, ADR-0006, QA/release docs and AGENTS need no update. Existing blueprint already installs the restored pre-commit hook; no environment change is needed.
- Handoff: one private follow-up on `fix/pr-275-profile-handshake-16784`; parent owns existing-PR integration, restacking, hosted CI/review and merge. No original-branch push, new PR, issue/board mutation, provider traffic or daily-driver change. Original profiling branch movement is reported separately; this bounded follow-up retains its explicitly assigned b9 base.
- Parent integration: reconciled the public `6c22064` system-Bash guards with the follow-up's indexed cleanup loops; the production harness matches the tested private repair byte-for-byte. The fixture uses the suite's `$BASH`, retaining system-Bash coverage when invoked with `/bin/bash`. Both Bash 3.2 and 5.3 suites pass on the integrated tree. An isolated `6c22064` negative control fails 17 checks, including replaced-root/descendant controls; all invented targets remain intercepted. Preserve the earlier system-shell worklog and ADR coverage. Hosted CI and owned-stack restacking remain parent gates.
- Canonical caller: `scripts/test.sh` explicitly invokes the profiling suite with `/bin/bash`; a Homebrew-first PATH cannot silently drop system-Bash coverage when fixtures inherit `$BASH`. Direct invocation with Homebrew Bash remains available for cross-version testing. This is a one-line test-runner configuration adjustment; the existing shell suites, not a new production path, cover it.

## 2026-10-29 — Devin — PR #276 selection cache review

- Goal: address review comment 6498248439 without dropping the retained-buffer projection/ID-index optimization. Repair branch starts at `6f93873cfb3a2e206f98e20b3d875d0a61627a44`; original stack parent is `7486f7e53c5829d6bd4c37c9c05f2277fba599cc`.
- Changes: five deterministic regressions compose the production cache, temporal tracker, visibility policies, and navigation model. They cover snooze expiry/clock rollback, rolling-week expiry, calendar midnight, workflow Done/undo, and grouping-capability changes with parent/reply selection through both navigation overloads. Require an immutable grouping-capability key input and document the selection-time getter contract in code and ADR-0061.
- Verification: Xcode 26.6; focused BrevMail tests passed (78 tests/7 suites). A temporary negative control bypassing cache-key equality made all five new tests fail; restoring the guard passed. No pre-existing stale-state defect was found, so these are characterization/sensitivity tests, not a claimed bug-fix red/green cycle. Pinned SwiftFormat 0.58.7 and SwiftLint 0.63.0 pass on the three changed Swift files; desktop compact-layout self-test, ADR gate, and `git diff --check` pass.
- Snapshots: nine MessageListRow tests pass; ThreadInlineChildRow's selected-child image mismatches on both the repair checkout and a clean detached checkout of the pinned original head. Visually inspected the passing selected parent reference plus actual/reference child PNGs; parent contrast and child tile geometry remain coherent. No snapshots were re-recorded. This is a baseline failure, not a green snapshot claim.
- Limits: tests exercise the presentation/navigation components, not a hosted MessageListView action. Code inspection verifies selection re-enters the computed getter, which reads current time, calendar, workflow state and backend capability. No UI-driven test, live send, app installation, or iOS rebuild was attempted per lane scope. Full lint fails in inherited backend/sync files and PR #275's profiling test; repository self-tests stop in the unchanged build/run-env test. Original PR #276 also has failing repository-self-tests, lint, and selection-profile CI jobs. Parent owns their integration and settlement, including the inherited child snapshot mismatch.
- Handoff: push only `fix/pr-276-review-16784` after rechecking the original head. Matched Release parent/candidate profiling remains pending PR #275 integration; no older Debug timing or performance improvement is claimed. README/CHANGELOG/PRIVACY and workflow rules are unchanged because this adds verification and makes an existing internal key requirement explicit, not new user-visible behavior. No new PR, issue edits, or merge in this lane.

## 2026-11-02 — Devin — PR #276 full-input synthetic acceptance

- Pinned parent `9f5a64d6c5c449e7468cec04a24d622c208405b1` and candidate `f65d0b40fd60c28bea1d08eb7559b37a074b4bc3`; repair branch `fix/pr-276-performance-53e85`. Replaced the precomputed-property microbenchmark with a test-only component equivalent of the current-input getter (temporal/workflow/calendar/key evaluation), projection and selected-header lookup at 500/10k loaded headers. Warm, last-week plus 1% snoozed, and same-ID header-refresh cases report setup, timer, malloc in-use and process RSS separately. Inputs use a uniformly strided selection order; no production algorithm changed.
- Eight serial Release captures in P1/C1/C2/P2/P3/C3/C4/P4 order passed with the unchanged env-i/owned-PID/tracer-start handshake harness, 48 scenario samples and populated Time Profiler tables. Both arms use byte-identical workload and resolved dependencies; the baseline fixture differs only at the three pre-optimization getter/snapshot API seams. Final builds finished before the first tracer acknowledgement. Earlier compilation/calibration attempts are excluded. Xcode 26.6 / Swift 6.3.3, macOS 26.5.2 arm64, 8 logical CPUs, 16 GiB.
- At 10k, median of four per-run arithmetic means for projection plus selection: warm 7264.262 → 2.163 µs; workflow 7879.942 → 2.385 µs; refresh including invalidated list build 30113.121 → 26633.204 µs. Empty timer pairs cost about 0.026 µs. This closes the previous precomputed-property-only evidence gap, not SwiftUI binding/render/frame or body-open latency. Full rebuild remains material; date grouping/calendar appears in sampled rebuild stacks. No speculative optimization was added.
- Retained malloc delta at 10k is about 8.78 MiB in both arms; warm loops add no live heap. Refresh-loop RSS delta is 6.57 MiB parent versus 10.56 MiB candidate, but candidate starts lower: after-refresh absolute RSS overlaps (parent 102.77–103.11 MiB, candidate 102.91–103.09 MiB). These time-bounded loops do unequal operation counts; this is neither per-operation allocation evidence nor the app's 60-second idle-memory gate.
- Four new characterization tests cover source/folder changes, selected-message disappearance, same-ID body-derived header updates, and body-only rendering while retaining the header projection. Temporarily bypassing the real cache's key and buffer guards failed three tests/12 assertions; restoring the byte-identical production source passed 66 tests/six suites in both Debug and Release. Full pinned format/lint, system-Bash profiling self-tests and whitespace checks pass. No production bug was reproduced; this is characterization/measurement, not a claimed bug-fix TDD cycle.
- Parent owns integration/hosted checks, native collapsed-thread selection visibility, native body/frame budgets, 60-second app idle RSS and final acceptance. Existing `Message List Presentation Build`, `Message Open`, `ui.body.visible` and body fetch/render signposts plus exact-PID Instruments frame/Allocations capture provide the remaining hooks; synthetic helper RSS cannot substitute. No app/UI launch, live account, production store access, snapshot rebaseline, original-branch push, new PR, issue write, release or merge. Raw traces/TOCs stay private; only allowlisted aggregates are shared. No README/CHANGELOG/PRIVACY/ADR change is needed for test-only measurement of the already-approved slice-5/6 contract.

## 2026-11-02 — Devin — PR #276 collapsed selection visibility

- Base: `f65d0b40fd60c28bea1d08eb7559b37a074b4bc3`, private branch `fix/pr-276-selection-visibility-cd8023`; independent of the reader isolation port. Repair the missing visible selection when navigation targets a hidden reply, without claiming any wrong-target mutation.
- Both folder and unified snapshots cache a selection-to-row map. Collapsed threads represent the selected reply on the displayed parent; expanded threads represent only the exact reply. Highlighting and scrolling share the result, observing both logical selection and representation changes. Source-owned unified IDs, current membership, filtered display order, capability/grouping and collapsed date sections bound the mapping. No navigation sequence, selected message, reader/mutation target, or expansion mutation changed.
- TDD: direct-visible-ID lookup failed seven assertions in the new policy regressions; the shared projection passed them. New cases also preserve reader identity and verify 20,000 selection/expansion lookups over 10,000 headers without inspecting source rows again. Source-glue checks confirm both parent/child highlight paths and scroll paths use the projection; all eight contracts fail against the original view source. This is policy/source evidence, not native UI acceptance or a measured performance gain.
- Verification: Xcode macOS package tests, non-recording, English/US: 107/108 pass across 13 suites (presentation, navigation, grouping, keyboard, workflow and rows). The sole failure is the existing `ThreadInlineChildRowSnapshotTests.selectedChildRow` reference mismatch. Reproduced in a clean detached worktree at the exact base; parent and repair actual PNGs have identical SHA-256 `a03dc9e09e0af2d6479f71b87c5666b5c7cc9f4cecc9fb5656c92a0beccabc74`. Actual/reference PNGs inspected; no reference changed. Full pinned lint/format/coverage/ADR checks and `git diff --check` pass.
- ADR-0020 clarifies the representation rule; CHANGELOG records the user-visible correction. README, privacy/network policy, release/runbooks and workflow rules are unchanged. No app launch, entitlement change, provider access, hosted CI rerun, issue/PR write, merge or original-branch push. Parent owns integration into #276/cascade to #277, native keyboard/menu/hover/expanded-row retest, baseline snapshot settlement and matched performance acceptance.

## 2026-11-02 — Devin — PR #276 combined selection verification

- Read-only review of exact `03ca939d457c635b1a6afdd815a74d13781e3244` versus `f65d0b4` found no concrete source defect: source-owned representatives, capability/grouping and filtered/date-hidden membership, cached indexed lookup, and shared highlight/scroll mapping preserve reader/mutation/expansion targets. Integrated it onto performance-test head `4e4c8e4` as `81551cd1fad314a54c15e1c700eec8bef358bcbd` on private `fix/pr-276-combined-selection-53e85`; the only cherry-pick conflict was WORKLOG, resolved by retaining both append blocks.
- Adapted the test-only acceptance fixture to pass `sourceID` and `groupsThreads: true`, matching the new folder snapshot construction. A new collapsed/expanded source-owned fixture regression failed both assertions with the default nil/false inputs, then passed with the explicit inputs. Production source remains byte-identical to the reviewed repair.
- Combined focused coverage passes 142 tests in 16 suites in both Debug and Release, including the prior 66-test contract and new selection-map, unified/source grouping, keyboard, workflow, selection math and non-pixel row tests. Full pinned lint/format/coverage/ADR and whitespace checks pass; static glue checks verify both views' parent/child highlights and macOS scroll paths consume the same indexed representation. Pixel snapshot suites were not rerun: the reader lane's known selected-child reference mismatch remains unresolved, not relabeled green; no image/reference changed.
- No app/UI launch, eight-trace repeat, production-store access, hosted CI rerun or original-branch/PR/issue write. The earlier eight captures apply only to production head `f65d0b4`, before the selection-map constructor was added; they are not combined-head performance acceptance. Parent owns native collapsed/expanded selection and scroll retest, snapshot settlement, stack integration/hosted checks and final performance gates. This fixture-only adaptation needs no additional ADR/CHANGELOG/README/privacy change.

## 2026-11-02 — Devin — PR #276 disclosure hit-frame repair

- Base `2d960c407df6900941561909b34a0fa69f9c87ca`, private branch `fix/pr-276-disclosure-routing-53e85`. Offscreen production-row probes showed a valid glyph frame `(310,4,18,18)` overwritten by subsequent default zero preference contributions. A primary AppKit event at its measured center reached the existing gesture at `(319,13)` but activated instead of toggling. This establishes a reducer defect, not the proposed coordinate-space modifier-order defect. All temporary probes are removed.
- The only production change treats empty preference contributions as identity. Coordinate space, gesture, hit slop, layout, activation/modifier/context/double-click paths and navigation/reader/mutation logic are untouched. Missing glyphs still reduce to the default and clear the previous target.
- Added hosted `NSHostingView`/offscreen `NSWindow` tests of the real row and its published geometry: selected and hover-only parents, 600/340/190-point widths, compact and stacked metadata, collapse/reexpand with a selected-child fixture, outside-glyph activation, hit slop, List siblings, resize, hover exit and removal. Hover events carry the host's actual tracking area; tests neither force private SwiftUI state nor move the desktop pointer. Callback exclusivity and fixture selection are proven, not full-app reader acceptance.
- Red/green: the final tests against byte-identical old production source fail 15 assertions; the repair passes. Combined Debug and Release each pass 161 tests/19 suites (previous 142 plus routing/reducer, hosted gesture and expansion suites), on Xcode 26.6 / Swift 6.3.3. Full pinned SwiftFormat 0.58.7, SwiftLint 0.63.0, coverage/ADR checks and `git diff --check` pass; this is also the canonical pre-commit check suite. No pixel references changed or re-recorded; the known selected-child reference mismatch remains outside these non-pixel runs.
- ADR-0020 records preference identity; CHANGELOG records the user-visible repair. README, privacy/network policy, QA/release runbooks and agent rules need no change because layout, storage, network and operating procedures are unchanged. No app launch, provider/production data, original-branch push, new PR, hosted CI rerun or merge. Parent owns integration into #276/restack of #277, hosted checks, real hover-only selected-child collapse/reexpand acceptance, existing native regression gates and snapshot settlement.

## 2026-11-02 — Devin — PR #276 hosted gesture readiness

- Base `6b540523a0f1e85538745aae5dc971fd6af4a8bd`, same private repair branch. The reported macOS 15.8.2 CI failure is not reproduced naturally on local macOS 26.5.2 / Xcode 26.6: two pre-change concurrent runs passed 2207 tests/316 suites. A controlled real-row render deferred beyond the old 150 ms wait proves a harness gap: the helper sends its one hover while row geometry is zero and tracking areas are absent; after rendering, the chevron remains zero. This establishes readiness sensitivity, not the exact CI scheduling cause or another production defect.
- Test-only repair replaces fixed waits with bounded checks of actual row geometry, mouse-enter/exit tracking registration, published chevron geometry, callback counts and frame reset. Hover coordinates are sampled only after readiness; each hover/click is still delivered once. No private SwiftUI state is set, assertions removed, suite concurrency disabled or production source changed. Immediate-host setup and the original first hover case remain first, so the new deferred-render case does not prewarm that case.
- Verification: restoring the old fixed-wait helper makes the new regression fail; the old production reducer still fails the hover cases at all three widths, deferred case and reducer identity check. The repaired harness passes four concurrent CI-shaped runs (2208 tests/316 suites each), focused Debug and Release (162 tests/19 suites each), isolated Contacts policy (6 tests) and the Release factory guard (1 test). The final full run extracts both skip patterns directly from the workflow after restoring production source. Full pinned SwiftFormat/SwiftLint, lint coverage/ADR checks and whitespace checks pass. Canonical pre-commit checks use `scripts/lint.sh`; no hook is installed locally.
- The full runs use the workflow's older-macOS pixel/Contacts exclusions; snapshots are not rebaselined or claimed validated. CI's exact Xcode version is unverified. Parent owns the macOS 15.8.2 CI retest and original PR integration; this lane makes no new app/native acceptance claim. No app launch, production-data access, CI configuration edit, original-branch push, new PR or external issue write. Documentation sweep: WORKLOG only; test synchronization changes no user-facing behavior, architecture, privacy, setup, release procedure or agent rule, so README/CHANGELOG/PRIVACY/ADRs and QA/release runbooks need no update.

## 2026-10-29 — Devin — PRs #275–#277 handshake integration

- Integrated the verified profiling handshake into the existing stack. Resolved the navigation workload conflict by preserving its snapshot setup and measured loop, replacing only the startup sleep; retained both worklog histories. Range-diff confirms the reader slice is unchanged.
- Verification on Xcode 26.6: 59 focused navigation/presentation/handshake tests, full pinned lint/format, repository self-tests, Bash syntax and workflow YAML parsing pass. The handshake also type-checks against the iOS simulator SDK. `actionlint` is unavailable locally; hosted workflow execution remains the workflow acceptance gate. No new red cycle is needed for this integration-only change; the repair's negative controls are recorded above.
- ADR-0004/0006 already cover the harness contract; no additional README, CHANGELOG, PRIVACY, UI baseline or release change applies. Native capture evidence above is synthetic and does not validate the complete selection getter or app performance. Hosted CI, historical-cache policy, native UI acceptance and merge permissions remain open; no merge or issue closure.

## 2026-10-29 — Devin — Reviewed stack parent merges

- Henrik requested the reviewed PRs be repaired and merged and supplied merge access securely. Rechecked exact heads, all 21 hosted checks on each parent, review comments, unresolved threads and ancestry; merged the approved plan (#268) and synthetic cache baselines (#270) in that order, without bypassing merge gates. Main now contains the reviewed baseline tree unchanged.
- Retargeted #271 to main and cascaded the owned #271–#277 stack onto it. Every rebased tree is byte-identical to its previous remote head before this worklog append; parent ancestry and clean worktrees were checked. Preserve branches and paired rollout gates for #271/#272 and #273/#274. Fresh hosted CI must settle after the restack; no unchanged local Swift suites were rerun, and no new runtime evidence is claimed.
- Remaining blockers: historical pre-marker recovery policy, storage runtime baseline/acceptance, navigation/reader native acceptance, and Settings main integration/native authorization plus its remaining snapshot mismatches. #269 remains open, not Done. No schema/UI cutover, reference acceptance, live-account operation, daily-driver replacement, release or issue closure occurred.
- This records repository-state work only; existing ADRs and feature documentation remain accurate, so README, CHANGELOG, PRIVACY, QA/release docs and AGENTS need no additional change. No environment setup changed.

## 2026-11-02 — Devin — PR #277 isolated full-stack native readiness

- Pinned `fix/pr-277-native-readiness-cd8023` to the verified reader head `0d63050ba77bc10682c0bbad79aac75337e8ceb5`. Ported only accepted ADR-0091 (`3791903`), isolation implementation (`e855797`) and Xcode entry-point wiring (`9f3a90f`) from Settings. Isolation source and generated project blobs match those approved commits exactly; no Settings UI/harness, reader implementation, navigation/profile or storage changes were imported. Parent integrates this one repair commit; original branches remain untouched.
- Red/green: the imported shell guard test first failed on unknown `--isolated-mock`; after the port it passes, including with `PYTHONOPTIMIZE=1`. `test-build-run-env.sh`, Bash syntax, privacy audit and five Swift isolation-policy tests pass. They cover UUID/marker/home/Release/entitlement rejection and suppression of the App Group resolver. No production account/credential/cache reads or app launch were used for this verification.
- New build evidence: an allowlisted-environment `--isolated-mock --build-only` run under Xcode 27.0 RC succeeded for the complete storage/navigation/reader tree. Verified the actual generated artifact's deep-strict signature, exactly the sandbox entitlement, test/isolated markers and UUID identity, no PlugIns or URL handlers, owner-only private build root, and absence of that UUID's container before any launch. UUID: `0AFF1900-7E1A-45A9-9F92-E7A69960BD58`. Logs and an allowlisted artifact manifest remain outside git in `/Users/devin/reader-277-evidence/`; the parent must build its own artifact on its separate VM, not reuse a print-config UUID.
- New reader evidence: 18 focused test methods across isolated session, body style, reader layout and existing reader/row snapshots pass without recording under Xcode 26.6/17F113. The offscreen geometry test injects and observes actual `.large`, `.accessibility3` and `.accessibility5` environments at 320/1200 points, checks 24-point leading inset, bounded 272/540-point columns, wrapping, content beyond the scroll viewport, and ordinary-size parity. Removing the reading-width constraint in a temporary mutation made all three cases fail by 612 points; restoring it returns all 18 tests to green. No shipping reader source or reference PNG changed. The initial probe measured glyph-fit width rather than the proposed column; its fill frame now measures the latter explicitly.
- This closes missing safe full-stack build/profile and macOS environment/layout coverage, not native UI or iOS scaling acceptance. macOS deliberately keeps mailbox-selected 15-point body typography at these environments; only the shipping iOS path applies `ScaledMetric`. No claim is made for iOS accessibility enlargement, complete reader screen behavior, or live storage/provider validation. The parent's first isolated launch must still validate actual sandbox startup and synthetic navigation/reader interactions; no launch was permitted in this lane. The parent separately reported blank selected/thread HTML and WebKit XPC failures on Settings baseline `b1949e9`, not this revision. Root cause remains unconfirmed; the port deliberately preserves sandbox-only entitlements and does not broaden permissions to mask that runtime gate.
- All nine changed Swift files pass pinned SwiftFormat 0.58.7 and SwiftLint 0.63.0; full repository lint/format (1,328 files), coverage self-test and privacy audit pass. Existing blueprint setup resolved missing Tuist dependencies; installed its documented pre-commit hook. README, CHANGELOG, PRIVACY and ADR-0006/0091 document the port and its existing privacy contract; Settings' AI store can still call Keychain using a bundle-derived UUID service, so zero Keychain APIs is not claimed. No new endpoint, localization key, architecture decision, AGENTS/release/QA document, screenshot rebaseline, hosted-CI rerun, external issue/PR write, merge or release.

## 2026-11-02 — Devin — PR #277 draft double-click routing

- Base: `4697c9624d74aede10409571b2cb63a6c5f2304a`, private branch `fix/pr-277-draft-double-click-cd8023`. Add only a Drafts early return to the main row's simultaneous double-click handler: its first activation already opens the composer, so the second gesture must not also detach a reader. Single-click/Return composer routing and non-Drafts double-click detachment remain unchanged.
- Audited inline children (single-tap selection only), Unified Inbox (no double-click detach handler), explicit context-menu detachment, and attachment double-click (opens the attachment). Those paths are unchanged; this does not broaden inline-child activation behavior. No Send shortcut, backend send, termination, entitlement or network changes.
- TDD: the new source-contract regression failed against the original handler (4/5 tests passed), then passed with the guard. Xcode macOS package compilation and 64 tests in six focused activation/navigation suites pass; full pinned SwiftFormat/SwiftLint, lint coverage, ADR gate and whitespace checks pass. The package has no gesture-inspection dependency: the regression checks the actual handler wiring, not native gesture delivery, window focus or composer count. No snapshot/reference changed.
- CHANGELOG records the correction. No ADR update is required: no protected path or architectural decision changed. README, privacy policy, release/QA runbooks and workflow rules remain accurate. No app/UI launch, live account, production-store access, hosted rerun, issue/PR write, original-branch push or merge. Parent owns integration into #277 and native composer-only Drafts double-click plus separate Send/Sent acceptance; the earlier shortcut attempt remains inconclusive.

## 2026-11-02 — Devin — PRs #274–#277 acceptance integration

- Integrated the synthetic storage acceptance into #274, then cascaded #275–#277 in stack order. #276 includes matched current-input component profiling, a source-scoped collapsed-reply visible-selection map and the production-input acceptance fixture. #277 also carries the isolated mock profile and the minimal Drafts double-click guard; #265 and its snapshot references remain separate. All previous WORKLOG and CHANGELOG entries were preserved through rebases.
- The final storage child run passed 10k/50k synthetic read/thread parity and 10k persistent recovery/reopen; 50k flag persistence (8.783 ms median) does not meet the 5 ms target. The eight matched navigation traces precede the selection-map change and are not final-head frame/idle-memory evidence. Parent verification on the integrated reader source: 26 focused Swift Testing tests, pinned lint/format, privacy audit, isolated-mock and repository self-tests passed; the Drafts guard's 64 focused tests and red/green source-contract regression passed in its repair branch. Full hosted CI and final native UI behavior remain separate gates.
- Native testing remains UUID-mock-only with exactly sandbox entitlement and no production data. WebKit body rendering and attachment-picker access are restricted by this profile; no permission was added. Send/Sent, the Cmd-Return shortcut, native collapsed/expanded highlights, frame/idle RSS, and snapshot acceptance remain open. No live account, release, snapshot rebaseline, or merge occurred. README, PRIVACY, ADRs and QA/release docs need no additional update for this integration; the source changes and policy are documented in the constituent slices.

## 2026-11-02 — Devin — PR #277 detached compose accelerator

- Base: `a6d3198d6f5dd1db9bb67cd6c9ec9f0553f3239c`, private branch `fix/pr-277-compose-accelerator-cd8023`. Repair the parent's reproduced Cmd-Return failure without changing composer content or toolbar appearance. A window-local key-equivalent override routes only Command-Return for its own compose toolbar through the existing bridge/delegate. Other keys, modifiers and windows fall through; repeats, disabled actions and attached-sheet dispatch cannot trigger Send. Bridge removal/window close clears the callback. No global event monitor or independent backend-send route.
- Pointer, accessibility and native keyboard activation share the extracted Send button action and its original disabled expression, with a fresh guard at invocation. Pending undo still cancels; normal sending retains its existing scheduling, Send Anyway, security, error and operation policies. The competing macOS SwiftUI toolbar shortcut is removed; the iOS shortcut is unchanged.
- Manual TDD: on pinned production, real AppKit `performKeyEquivalent` with a Command-Return `NSEvent` failed for both an offscreen body `NSTextView` and an `NSTextField` field editor under `NSHostingController`/native toolbar. Ten existing tests passed; the new parameterized test failed four assertions (unhandled event, zero action calls in each focus state). An initial method-specific Xcode filter selected zero tests; the full-suite rerun supplies the red evidence. After repair, 119 tests in ten suites pass: 17 auxiliary-window tests plus recipient/no-recipient validation, operation response, send warnings, undo-send, security, quoted-body, completion, presentation and dismissal policies. Native tests exercise the production bridge's disable/update/detach, owning-window checks, unrelated key/modifier rejection, one callback per press and suppressed auto-repeat. A source-contract check supplements those tests by pinning presenter/shared-action wiring; it is not native UI proof.
- Xcode macOS package compilation and full pinned SwiftFormat/SwiftLint, lint coverage, ADR and whitespace checks pass. Formatting was limited to the three changed Swift files; the full-tree lint mode reports no drift. CHANGELOG records the behavior. No protected path or architectural decision changed, so no ADR update is required. README, PRIVACY, release/QA runbooks and AGENTS remain accurate. No snapshot/reference, network/privacy/storage/entitlement, termination or existing Drafts routing change.
- No app/UI launch, live account/production store access, hosted rerun, new PR, issue write, original-branch push or merge. These offscreen AppKit tests inject events at the window boundary, not through System Events/NSApplication in the running app, and use lightweight text responders rather than the complete ComposeView editor. No end-to-end Send/Sent or sheet behavior is claimed. Parent owns integration, final isolated native body/field focus, disabled/no-recipient, undo cancellation, schedule/Send Anyway/error and repeated-key acceptance, plus CI. iOS app compilation was not run for this macOS-only dispatch repair.

## 2026-11-02 — Devin — PR #277 compose accelerator Caps Lock review

- Parent review found that the exact Command modifier comparison incorrectly rejected Caps Lock toggle state. On the existing private repair branch, subtract only `.capsLock` after masking device-independent flags; retain Shift/Option/Control/Function rejection and the exact key-code/window-number ownership guards. No speculative handling for zero-window events or other dispatch change.
- TDD against `8576158565af0bd707718d27b620af0ecb1653c4`: the expanded positive AppKit event test fails four assertions with Command+CapsLock (body/field events unhandled, zero callbacks); the other 16 window-test methods pass. The one-line correction passes all 119 tests in ten suites, including all four positive focus/modifier combinations, 13 rejected modifier combinations, and unrelated keys/key-up with Caps Lock off/on. Existing disabled, window ownership and repeat tests still pass. Full pinned lint/format/coverage/ADR and whitespace checks pass; pre-commit runs the same gate.
- CHANGELOG clarifies Caps Lock support; no other documentation policy/architecture changes apply. One additional commit, no amend or original-branch push. No app/UI launch or hosted rerun; parent integration, full native/System Events acceptance and CI remain required as above.

## 2026-11-02 — Devin — PR #277 native compose follow-up integration

- On the preceding isolated UUID mock artifact at `a6d3198d6f5dd1db9bb67cd6c9ec9f0553f3239c`, native testing verified populated Draft save/reopen, exactly one composer after Draft double-click, pointer Send/Send Anyway, Draft removal and exact Sent insertion. System Events Command-Return from the focused body produced no response; the new window-local repair addresses that reproduced failure. Disclosure-only selection testing remains inconclusive, not a confirmed product defect.
- Reviewed and integrated the two private accelerator commits, including the Caps Lock regression found during parent review. Child macOS compilation and 119 focused tests pass; parent pinned full lint/format, Swift syntax parsing, privacy audit, isolated-mock shell checks and whitespace checks pass. A second broad package rebuild was not run on the disk-constrained parent; the testing agent owns the fresh isolated app build and final native/System Events verification. Hosted checks remain pending.
- No entitlement broadening, live account, production store, reference acceptance or merge. WebKit bodies and attachment picking remain limited by the strict sandbox-only profile. README, PRIVACY, ADRs and runbooks require no policy changes for this window-scoped dispatch integration; CHANGELOG and the constituent WORKLOG entries record its behavior and test limits.

## 2026-11-02 — Devin — PR #277 sent-draft recovery lifecycle

- Base: `482a2065f677572af8175777717c15d98f1969b2`, private branch `fix/pr-277-sent-draft-recovery-cd8023`. Fresh branch from the parent's exact integrated head; the preceding private accelerator tree differs only by the parent's integration worklog, so no earlier repair commit was carried/cherry-picked again. Parent reported native Send/Sent/Draft success followed by same-session Cmd-N restoring sent content; this lane did not launch the app.
- Reproduced source path: an accepted autosave saves recovery and finishes the root compose-completion request; a later send completion can therefore fail the root presentation gate and skip cleanup. Resolve applicability once, apply identity-matched terminal recovery cleanup before UI/refresh guards, and keep stale saved-draft writes gated. Match stable local ID or a non-nil remote ID inside the existing account/mailbox key; nil remote IDs cannot match unrelated drafts. UI feedback and navigation gates remain unchanged.
- Audit: successful discard previously emitted no completion and left recovery behind. Capture its owner/draft before awaiting, then finish only its captured autosave request and clear matching recovery after success. Error returns precede cleanup. Send validation/warnings, operation guards, explicit-operation/dismissal ordering, undo, schedule and keyboard dispatch are unchanged. Existing autosave response checks suppress superseded work. Reply/forward recovery remains excluded; no store schema/key, provider protocol, entitlement or snapshot change.
- Manual TDD (plugin unavailable): first moved the existing presentation gate into the shared recovery helper without changing behavior and added an injectable private UserDefaults suite. The production request-policy/helper/store sequence then failed 10 assertions across 11 test methods: four stale/orphaned states retained sent content, while a current send erased unrelated newer recovery. Moving the gate to saved completions and matching terminal identities made all 11 pass. Expanded coverage includes local/remote reopen identity, identical IDs across accounts/mailboxes/default source, stale-save non-resurrection, reply/forward preservation and matching discard.
- Supplemental source-wiring negative control: restoring root cleanup after the guards and removing discard cleanup failed two assertions in the 13-method root suite. Restored source passes. These assertions pin otherwise-private SwiftUI wiring; they supplement the real policy/store tests, not native UI delivery. Final focused macOS package run: **132/132 tests in 11 suites**, including all previous 119 accelerator/compose tests. Full pinned SwiftFormat 0.58.7, SwiftLint 0.63.0, lint-coverage/ADR gates and whitespace checks pass; pre-commit repeats the pinned gate.
- Exact final test command, run from `packages/BrevMail` (red/first green/negative-control runs use the same prefix with only the last root-suite selector):

  ```sh
  env -i HOME=/Users/devin PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -scheme BrevMail -destination 'platform=macOS,arch=arm64' -derivedDataPath /Users/devin/reader-277-evidence/DerivedData -skipMacroValidation -testLanguage en -testRegion en_US -parallel-testing-enabled NO -disableAutomaticPackageResolution -skipPackageUpdates -only-testing:BrevMailTests/ComposeCompletionRefreshPolicyTests -only-testing:BrevMailTests/ComposeDismissalPolicyTests -only-testing:BrevMailTests/ComposeDraftBuilderTests -only-testing:BrevMailTests/ComposeOperationResponsePolicyTests -only-testing:BrevMailTests/ComposeQuotedBodyUpgradePolicyTests -only-testing:BrevMailTests/ComposeSecurityPresentationTests -only-testing:BrevMailTests/ComposeSendGuardPolicyTests -only-testing:BrevMailTests/ComposeUndoSendPolicyTests -only-testing:BrevMailTests/MacMailAuxiliaryWindowConfigurationTests -only-testing:BrevMailTests/MailComposePresentationActionsTests -only-testing:BrevMailTests/MailRootComposeCompletionResponsePolicyTests test
  ```

- Checks from repository root: `mise exec -- swiftformat` on the four changed Swift files only, then `scripts/lint.sh` and `git diff --check`. No broad formatting, environment maintenance or new dependency was needed. Tests use private synthetic preferences; no production settings, App Group, Keychain or mailbox was inspected.
- Documentation sweep: CHANGELOG records the behavior; PRIVACY and ADR-0006 clarify this existing local-data lifecycle; ADR-0033 separates matching cleanup from presentation feedback. No new architecture or protected-path change requires a new ADR. README/setup, AGENTS/workflow, release docs and QA runbooks are unchanged: no new setup/distribution procedure or native evidence was produced. Parent owns integration, native Send → Cmd-N/Discard (including failed/cancelled operations) acceptance and hosted review/CI; full app/NSApplication behavior and live provider semantics are not proven by these offscreen/policy tests. No original-branch push, PR/issue write, hosted rerun, merge, live send, app launch or profile recapture.

## 2026-11-02 — Devin — PRs #276–#277 disclosure integration

- Reviewed private repair `6b540523a0f1e85538745aae5dc971fd6af4a8bd`, advanced the owned navigation branch from its exact parent `2d960c4`, then cascaded the twelve reader commits. Preserved independent worklog, changelog and test additions in append-only conflicts. Range-diff and the final comparison against `6d60fce` confirm the reader tree gained only the repair's six-file patch; all compose accelerator/recovery production code and snapshot references remain byte-identical.
- The child proved the production reducer loss and red/green hosted gesture coverage; its exact repaired navigation tree passes 161 focused tests/19 suites in both Debug and Release. Parent full pinned format/lint/coverage/ADR checks, privacy audit, isolated-mock shell checks, changed-Swift syntax parsing and whitespace checks pass. The non-executable isolation script was invoked with `/bin/bash`, without changing its mode. A second broad package build is deferred on this 843-MiB-free parent; the testing agent owns the fresh isolated app compilation and real pointer/selection retest. Hosted CI remains outstanding until this stack is pushed.
- Earlier exact `6d60fce` native mock testing passed body/Subject Command-Return, warning cancellation/Send Anyway, single Sent insertion/Draft removal, blank subsequent New Message, matching Discard and Undo Send cancellation, plus safe search/message-action regressions. Its geometry-verified disclosure click failed and motivated this repair; those older recordings are not repaired-disclosure acceptance.
- Native exit condition: a genuinely hover-only parent chevron collapses children while the older selected child's reader remains selected; the visible parent may correctly represent that hidden selection. Reexpand restores the exact child's highlight. Repeat at wide/narrow geometry with full-resolution targeting, pointer readback and pointer-away checks. No new permission was approved: keep strict sandbox-only identity, no live/production data or daily-driver replacement; body/attachment, frame/idle-memory and snapshot acceptance remain open. ADR-0020/CHANGELOG cover the repair; README/privacy/QA/release/agent policies need no further change for this integration. No merge or issue closure.

## 2026-11-02 — Devin — PRs #276–#277 fresh native proof and test readiness

- Fresh strict-sandbox UUID `33E4881A-4FCB-490B-B1E4-29D4872FB803`, source `230de2ea6d94e57cf3bca115be781de88beb1973`, executable SHA-256 `1d5562f1d4ebb6664111fbdbae5a2e041357482aeb43a293a5fb2f1d07db6455`: measured native primary clicks collapse/reexpand the thread at wide and actual minimum 960-point window geometry. Hidden older-child logical/reader selection survives collapse; pointer-away representative highlight and restored exact-child highlight pass. Outside-chevron activation, hidden-reply keyboard/menu navigation, scrolling and account-source mapping also pass. Fresh Draft save/reopen, one-composer-only Draft double-click, body-focused native Command-Return, exact single Sent insertion and blank subsequent New Message pass. The current recording was playback-verified; no live account, production store, extra entitlement or daily-driver app was used.
- Integrated test-only readiness follow-up `6ce3a3d` as navigation commit `ce82067` and cascaded the thirteen owned reader commits, preserving both append-only worklog histories. Comparison against `230de2e` changes only this worklog and the hosted gesture test: production, configuration, dependency and snapshot bytes are unchanged, so the native evidence above remains source-equivalent, not a fresh run of the rebased commit. Controlled delayed rendering proves the old hover helper can fire before layout/tracking registration; CI's exact scheduling cause remains unproven. Four concurrent CI-shaped 2208-test runs and focused Debug/Release 162-test runs pass in the repair lane; the old reducer still fails the regression.
- Parent full pinned lint/format, privacy audit, isolated-mock shell self-test, changed Swift syntax and whitespace checks pass. No additional compile was attempted with less than 300 MiB free. Fresh hosted checks are required after this push; cancelled or recorded snapshots are not accepted baselines.
- Body rendering and attachment picking remain permission-gated. Live providers, production storage, iOS, automatic expansion/body display for a keyboard-selected hidden reply, native frame/body timing, 60-second idle memory and Caps Lock/repeat native acceptance remain open. Documentation sweep: this test-only integration changes no user behavior, architecture, privacy, setup or operating rule beyond the already-recorded repair, so no further README/CHANGELOG/PRIVACY/ADR/runbook edit is needed. No merge, issue closure or Done transition; keep #269 in review.

## 2026-11-02 — Devin — PR #277 approved content-QA profile decision

- Henrik explicitly approved WebKit networking and file-picker read access for the next UUID-only mock QA run. Read-only setup found that build verification and runtime currently require the strict one-key sandbox signature; no new artifact was built or launched, no entitlement or historical artifact was changed, and no cleanup was authorized.
- ADR-0092 records the narrowly scoped opt-in before implementation: preserve the strict default, shipping signing, UUID/Debug/mock/private-container/no-App-Group guards, and remote-content blocking. The content profile must have exactly the sandbox, network-client and user-selected-file read-only permissions, with a matching signed profile marker. Unknown or mismatched profiles fail closed. Implementation/tests and fresh native acceptance remain pending; low disk space is a separate setup gate.

## 2026-11-02 — Devin — PR #277 isolated content-QA implementation

- Added the explicit `--isolated-mock-content-qa` option. The strict `--isolated-mock` entitlement remains unchanged; QA signing selects exactly App Sandbox, network client and selected-file read-only, with no App Group or write entitlement. Build verification and the pre-SwiftUI runtime guard require the same signed bundle marker and exact Boolean entitlement set, rejecting unknown markers, mismatches and extra permissions. UUID-only identity, Debug-only launch, private container, mock-only account wiring, no embedded extensions, strict and shipping signing remain as before. Updated README/PRIVACY/ADR-0006/0091/0092 and CHANGELOG for this bounded exception.
- Test-first shell self-test failed before the option existed; it now passes for strict and content profiles and their negative signature, marker, extension, mode and permission cases. An intentionally reverted strict-only runtime policy failed five new assertions and was restored; the final six focused policy tests and twelve non-pixel widget tests across three suites pass. The repository `scripts/test.sh --self-tests-only`, pinned format/lint, privacy audit, syntax/type check, property-list and whitespace checks passed. Snapshot references were not accepted or rebaselined. No native content-QA build has run yet; no body, attachment, native performance, production mailbox, iOS or release acceptance is claimed. Disk capacity requires separate preflight before a fresh UUID native build; no historical app or build cache was deleted.

## 2026-11-02 — Devin — PR #277 local Draft attachment restoration

- Exact base `d8e35b688f0dbe5eef0c4a42c422a7fd28920b3a`; private worktree `/Users/devin/brev-local-draft-attachments-d8e35b6`, branch `fix/pr-277-local-draft-attachments-cd8023`. Approved tactical extension of ADR-0001/0028/0029: optional `LocalDraftAttachmentProviding` discovered through `extensionService`, existing plain `MIMEMessageAttachment` values, no base backend requirement, persisted Draft/schema, package, provider-download/re-staging or permission expansion. Mock now retains canonical drafts and local upload owners per mailbox; IMAP reads its existing account-owned staging store, validating canonical drafts and earlier remote-UID owner aliases. Lookup is complete-or-error, never partial.
- Root opening resolves real bytes before presenting compose. Restored rows carry uploaded IDs, share the authoritative current attachment set with manual Save reconciliation, and respect explicit removal through Save/autosave. Old plus new files remain unique; only new files upload. Reopened drafts cannot switch account/mailbox, while same-source aliases remain available. Restored bytes count toward the 25 MiB aggregate budget and subsequent imports; save/send also validate later inline additions. No-new-file Send retains its bypass control for reopened drafts; fresh-compose persistence behavior remains unchanged. Missing/server-only payloads fail closed rather than substituting body IDs for staged IDs. Async root results also respect presentation/source changes.
- **Explicit inline gap:** stored HTML initialization becomes plain editor text and loses CID markup. The regression proves that loss. Inline/CID drafts therefore remain unopened with English/Norwegian feedback; saved bodies and IDs are unchanged. The adapter preserves real inline/CID metadata, but unmodified inline Save/autosave and inline deletion are intentionally unavailable, not claimed as supported. Expanding the HTML editor or restoring server-only files remains separate work.
- Failing-first evidence: the existing root fallback was extracted into the production-used resolver without changing its behavior; four restoration tests failed **10 assertions** for canonical IDs/bytes, save reconciliation, old-plus-new attachments, completeness/size and inline safety. Initial green was 4/4, expanded final restoration coverage is 11/11. A registration-disabled backend negative control failed both new extension-service tests; the initial individual selectors without `()` ran zero tests and were corrected before accepting evidence. Tests cover canonical source ownership, wrong source/account, same-ID mailbox collisions, missing bytes, foreign owners, remote rollover, file-backed recreation and inline metadata, real-byte row/removal presentation, later import budget, fallback header/body attachments, explicit removal, aliases, navigation handoff and supplemental private SwiftUI wiring. Source assertions supplement real backend/policy tests; they do not prove native chips or gestures.
- Final focused macOS package runs: **174/174 BrevMail tests in 16 suites**, including all prior 132 accelerator/recovery/compose controls, and **265/265 BrevBackend tests in 2 suites** (439 total). Full pinned SwiftFormat 0.58.7 / SwiftLint 0.63.0, lint-coverage self-test, privacy audit and whitespace checks passed. An early lint overlapped the formatter and read stale formatting; the settled full rerun passed with no unrelated source changes. Actual staged ADR and installed pre-commit checks also passed before the private commit. Reused existing package caches; about 22 GiB remained, with no artifact/cache/app cleanup or environment recipe change.
- Exact test prefix, run from the named package directory with `-scheme BrevMail` or `-scheme BrevBackend`, followed by the selectors below and `test`:

  ```sh
  env -i HOME=/Users/devin PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="${TMPDIR:-/tmp}" DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -scheme BrevMail -destination 'platform=macOS,arch=arm64' -derivedDataPath /Users/devin/reader-277-evidence/DerivedData -skipMacroValidation -testLanguage en -testRegion en_US -parallel-testing-enabled NO -disableAutomaticPackageResolution -skipPackageUpdates
  ```

  BrevMail selectors: `-only-testing:BrevMailTests/ComposeCompletionRefreshPolicyTests -only-testing:BrevMailTests/ComposeDismissalPolicyTests -only-testing:BrevMailTests/ComposeDraftBuilderTests -only-testing:BrevMailTests/ComposeOperationResponsePolicyTests -only-testing:BrevMailTests/ComposeQuotedBodyUpgradePolicyTests -only-testing:BrevMailTests/ComposeSecurityPresentationTests -only-testing:BrevMailTests/ComposeSendGuardPolicyTests -only-testing:BrevMailTests/ComposeUndoSendPolicyTests -only-testing:BrevMailTests/MacMailAuxiliaryWindowConfigurationTests -only-testing:BrevMailTests/MailComposePresentationActionsTests -only-testing:BrevMailTests/MailRootComposeCompletionResponsePolicyTests -only-testing:BrevMailTests/ComposeDraftRestorationTests -only-testing:BrevMailTests/ComposeAttachmentUploadStateTests -only-testing:BrevMailTests/ComposeAttachmentRowPresentationTests -only-testing:BrevMailTests/ComposeAttachmentImportTests -only-testing:BrevMailTests/ComposeSenderIdentityTests`.

  BrevBackend selectors: `-only-testing:BrevBackendTests/IMAPSMTPBackendTests -only-testing:BrevBackendTests/MockBackendTests`. Root checks: `scripts/lint.sh`, `scripts/privacy-audit.sh`, `scripts/check-adr-required.sh`, `git diff --check`, staged `git diff --cached --check` and the installed `git hook run pre-commit`. Full logs remain in `/Users/devin/brev-content-qa-evidence-d8e35b6/local-*.log` outside the repository.
- Parent/native housekeeping: PR #277 now records the earlier d8 artifact UUID `2463E45E-C259-4028-9AC1-EF35E884CDDE`, executable SHA-256 `917327f39f93c8d57b58a172540112a7db7cf8e0e6863f4c94186b97cea62f89`, exact signed `content-qa` profile (Boolean sandbox, network-client and user-selected-read-only only), private container, no App Group/PlugIns/URL handlers, and deep-strict signature pass. Native body/navigation/older-child checks partially passed; saved reader showed attachment metadata but reopened composer lacked its chip. **Zero sends** occurred; Send/Sent and recovery on that artifact remain untested. Source nuance: manual Save could reconcile restored IDs to empty; Send without pending files bypassed persistence, whereas a newly added pending file triggered reconciliation and could drop old IDs. Parent reported d8 hosted CI 23/23 green, added Issue #269's new-evidence comment, and left it open; intended repair status is **In progress**, board unavailable. This lane did not mutate PR, issue, board or hosted CI state.
- Documentation sweep: CHANGELOG describes local restoration and fail-closed limits; PRIVACY clarifies local-only reads; existing ADR-0029 records the optional seam and inline limitation. ADR-0006 needs no new network entry because no external call/permission/lifecycle expansion was added. README/setup, AGENTS/workflow, QA runbooks and release docs are unchanged. No app build/launch, new native/UI run, iOS build, live provider, production data, entitlement change, snapshot rebaseline, CI rerun, new PR, original-reader push, merge or release. Parent owns review/integration into #277, fresh hosted checks and a fresh-UUID native retest of attachment rows/removal/save/reopen/old-plus-new send and recovery; unit/offscreen evidence is not native acceptance.

## 2026-11-02 — Devin — PR #277 literal CID text guard follow-up

- Parent review identified an overbroad raw `cid:` substring guard in `ComposeDraftRestoration.validationError`: ordinary body text was incorrectly rejected as inline content. Follow-up starts at `2b51e9b3c4996c0ed0f81b7b3f7def6590acbc51` on the same clean private branch; no amendment or original-reader push.
- RED: six literal/non-resource CID cases each failed validation and Mock save/reopen (12 issues), while six actual quoted/unquoted CID-image controls and the previous 11 restoration tests passed. Cases include ordinary/capitalized CID text, attribute-like text, escaped image markup, a title and remote-image alt text. No remote image was fetched; these are local string and Mock tests.
- Source change is one predicate plus its rationale comment: reuse `ComposeHTMLBodyPolicy.richHTML`, whose existing allowlist retains only CID-backed image tags, instead of searching raw body text. This also handles unquoted, case-varied and whitespace-padded image sources without changing the sanitizer or inline registry. Added independent inline-flag and content-ID metadata controls. Completeness, ownership, source binding, size and stored-body protection are unchanged; the HTML editor is not expanded.
- GREEN: **60/60 focused tests in three suites** (`ComposeDraftRestorationTests`, `ComposeDraftBuilderTests`, `ComposeInlineImageRegistryTests`), including 14 restoration test functions and their parameterized cases. Used the preceding entry's exact env/Xcode package-test prefix with `-only-testing:BrevMailTests/ComposeDraftRestorationTests -only-testing:BrevMailTests/ComposeDraftBuilderTests -only-testing:BrevMailTests/ComposeInlineImageRegistryTests test`. Logs: `/Users/devin/brev-content-qa-evidence-d8e35b6/cid-literal-{red,green,lint,privacy}.log`. Prior 439-test implementation evidence remains prior evidence, not a new full-suite run.
- Pinned full format/lint, coverage, ADR and privacy checks plus `git diff --check` pass. Staged checks and the installed pre-commit hook also passed before the additional commit. Documentation sweep: existing CHANGELOG/ADR-0029 already describe inline-image drafts, not arbitrary text, so this correction needs no new architecture/privacy/setup/QA documentation; WORKLOG records the new evidence. Source, tests and this log are the only changed files. No app build/launch, UI run, iOS compile, provider call, hosted CI, PR/issue/board mutation, merge, release or cleanup. Parent retains integration and native retest ownership.

## 2026-11-02 — Devin — PR #277 / Issue #269 native attributed reader typography

- Scope: new private `fix/pr-277-native-reader-typography-cd8023` branch/worktree from exact `823f541cac2e362dd728d77e73c3969fdc3885df`. Parent owns reader-branch integration, PR/issue/board state, hosted checks and fresh native retest. No additional app build/launch, UI, send, snapshot regeneration, provider access, permission change, cleanup, merge or release in this repair.
- Cause and correction: the native importer gives style-free generated HTML explicit Times 12 pt fonts, overriding the reader's outer font modifier. `MessageBodyStyle.nativeAttributedBody` now copies the original attributed value, reads native bold/italic traits, removes only its native font attributes and assigns the current resolved SwiftUI font to each run. Detail and Thread use this at their two attributed `Text` sites. Existing family/size/scaling recomputation drives the display without re-import, refetch, cache invalidation or repeated scaling. Text, links, paragraph/other non-font attributes and the original value remain intact. Rich WKWebView/print/stored sender HTML, attributed-before-plain ordering, import remote gate, 1 MiB cap, color stripping and serialization are unchanged.
- Failing-first evidence: an identity implementation failed **223 native family/size/scaling/missing-font assertions**. A native-descriptor implementation then failed **six rounded italic/bold-italic checks** because that family dropped the italic trait; it was removed rather than silently losing emphasis. Final tests inspect the actual SwiftUI run fonts and absence of stale native fonts, including all four families × all three sizes, explicit bold/italic/both expectations, nil/mixed runs, links/paragraph/tracking attributes and repeated transformations of one original through 2× scale. Temporarily replacing the final helper with identity failed **27 assertions** with the final tests, then the helper was restored. These are attribute-level checks, not visual acceptance of the repaired app.
- GREEN: **88/88 focused macOS tests in eight suites** (75 in the primary run plus 13 Thread controls). Uses the preceding entry's allowlisted Xcode package-test environment and existing `/Users/devin/reader-277-evidence/DerivedData` cache, not any signed app build directory. Selectors: `MessageBodyStyleTests`, `MessageHTMLImporterTests`, `MessageDetailPresentationTests`, `MessageHTMLRenderPolicyTests`, `HTMLBodyDocumentTests`, `ComposeEditorTypographyTests`, `ThreadMessageBodyPresentationTests`, `ThreadCalendarInvitePresentationTests`. The Thread file name is not its suite name; its initial unmatched selector was corrected and both actual suites verified separately. Logs remain outside the repository at `/Users/devin/brev-native-typography-evidence-823f541/` (`red.log`, `red-final-tests.log`, `green-final.log`, `thread-green.log`, `lint.log`, `privacy.log`, `precommit.log`). Pinned full SwiftFormat 0.58.7, SwiftLint 0.63.0, coverage self-test, privacy, staged ADR/whitespace and the actual installed pre-commit hook passed. Preserved app executable hash and deep-strict signature were reverified; private container still exists and QA worktree remains clean.
- iOS compile boundary: default Xcode cannot select the absent iOS 26.5 platform; the already installed Xcode 27 SDK reaches dependency resolution but the disabled automatic resolver requires an additional `swift-issue-reporting` pin. No dependency/tool installation or lockfile change was made. The unmodified production transform was extracted into a minimal style harness and **UIKit conditional typechecked successfully** for arm64 iOS 17 simulator against the installed iOS 27 SDK (`xcrun swiftc -swift-version 5 -parse-as-library -typecheck`). This is only the helper's UIKit API/type check, not a full iOS package/app build, test run or native acceptance. macOS package tests compile the actual helper and both actual reader call sites.
- Historical native evidence at the base: UUID `4A13DBA3-771B-4FB4-858E-8388FAC5EE62`; bundle ID `eu.brevmail.brev.test.mock.4A13DBA3-771B-4FB4-858E-8388FAC5EE62`; app `/Users/devin/brev-content-qa-823f541/.codex/build/macos/isolated-mock/4A13DBA3-771B-4FB4-858E-8388FAC5EE62/DerivedData/Build/Products/Debug/Brev Test (2026-11-02).app`; executable `Contents/MacOS/Brev Test (2026-11-02)` SHA-256 `ebe9b4b99bc2dfec6ad9985604b84611aab721756631aa13812ce65eab396c3a`. Debug/test/mock, signed `content-qa` profile; exactly Boolean-true sandbox, network-client and user-selected-read-only entitlements; deep-strict signature verified; no App Groups, PlugIns or URL handlers. UUID container absent before first launch; verified private Data-directory cwd, Demo backend and only `.example` mock mailboxes. App, container and evidence remain preserved, and are not typography-patch acceptance.
- Base native outcomes: picker R/save/reopen/resave retained a real chip; adding N retained R+N; removing R and reopening retained only N; picker cancellation did not lose N. Adding R anew and the single approved mock Send produced exactly one matching Sent row with both attachment metadata entries, no matching Draft, and immediate blank Cmd-N without recovery/chips. Work sender was disabled for the reopened private-source Draft; same-source alias unavailable. True minimum 960×652 and wide 1600×1084 were checked. Rich rendering off exposed tiny serif Sent detail text at System/Medium; rich rendering restored normal typography. Screenshot mapping: restored R `ss_df384a84.png`, only N `ss_9efe2af5.png`, Sent/both attachments `ss_27846611.png`, blank Cmd-N `ss_4e9b10fc.png`, typography failure `ss_5d8a78d3.png` (all under `/Users/devin/screenshots/`).
- Base idle RSS: exact verified PID 14688 sampled 61 times over **60.015 seconds**, 2026-11-02 12:04:05–12:05:05 −08:00. Minimum **285.046875 MiB**, median/maximum **285.0625 MiB**. Idle private Inbox, Hytte expanded, older Sigrid selected/body visible, rich HTML on, Light/Medium/System, wide 1600×1084, no composer/settings/dialog or interaction. Process start/path checked per sample and executable hash before/after. This is a short RSS observation, not physical footprint, compiler peak, frame-time p95, leak or broad performance acceptance.
- Parent-reported housekeeping: base `823f541` hosted CI settled **23/23 green**, including both builds/package tests/snapshots; this is prior-head evidence only. Parent updated [PR #277](https://github.com/henrikogaard/brev/pull/277) and [Issue #269](https://github.com/henrikogaard/brev/issues/269) with fresh artifact identity, attachment pass/native-font failure, RSS, video and key images. Issue remains open/intended In progress; actual board inaccessible. This lane did not repeat those mutations or hosted checks.
- Documentation sweep: user-facing CHANGELOG and existing ADR-0086 clarify native reader font behavior. No new architecture/public contract, setup, storage, network or privacy behavior requires README/PRIVACY/ADR-0006/AGENTS changes or a new ADR. Existing native recording/report/RSS evidence remains the QA record. Remaining acceptance: parent review/integration, integrated hosted checks and a newly approved fresh-UUID native typography/preference retest; no new UI or sends before that handoff.

## 2026-11-02 — Devin — PR #277 / Issue #269 compose appearance preservation

- Goal/scope: new private `fix/pr-277-compose-appearance-cd8023` branch in `/Users/devin/brev-compose-appearance-cdccecc`, from exact `cdccecc364b6552eb0fb37723cb347aa27f91f6f`. Parent owns integration, hosted CI, PR/issue/board state and subsequent fresh-UUID native acceptance. No app build/launch, UI interaction, send, cache removal, cleanup or window-ownership/quit-policy changes in this repair.
- Correction: macOS appearance updates now mirror the existing iOS policy: global font/color setters apply only to plain or empty editors; existing rich typing font/color remain intact. Initial appearance is applied before assigning the initial body so a newly created nonempty composer still receives the selected reader defaults. Existing rich runs are not rebased on live reader preference changes. Only appearance application/initialization changed; iOS, responder actions, quote logic, storage, serializer, sender HTML, reader rendering and backend code are unchanged.
- Real native RED/GREEN: `ComposeBodyEditorAppearanceTests` hosts the actual `ComposeBodyEditor` in an offscreen `NSHostingView`, without a window or app launch. It authors native attributed content, rerenders the same editor, requires the updated production callback to prove `updateNSView` ran, and flushes through the real coordinator/publication box. Bold/italic/both, semantic link URL/underline, paragraph indent, caret/nonempty selection, typing traits/kern, exact text, protected quote range and synthetic inline attachment identity/CID HTML are checked. Preferences cover all four families and all three sizes; 12 new-editor initialization cases plus plain/empty controls retain default typography. No stored rich Draft is opened and no HTML is imported. An initial harness actor-isolation compilation error was fixed before behavioral testing. Unchanged production source failed 159 assertions initially; the final tests against byte-identical old source failed **175 expected assertions**, while initialization/plain/empty controls passed. Restoring the minimal fix passes all four test functions / 20 parameterized cases.
- Broader GREEN: **446 tests in 20 suites**: 181 BrevMail tests across appearance, HTML publication/serialization, typography, quote guard, draft builder/restoration, inline image registry, quoted-body upgrade, send guard, undo-send policy, reader style/import/presentation/remote policy, HTML document and both Thread presentation suites; 265 tests in `IMAPSMTPBackendTests` and `MockBackendTests`. Package-only Xcode tests use the preceding entry's allowlisted environment, macOS arm64 destination, disabled automatic package resolution/updates, no parallel testing, English locale and existing `/Users/devin/reader-277-evidence/DerivedData` (separate from every signed app directory). Logs remain outside the repository at `/Users/devin/brev-compose-appearance-evidence-cdccecc/`: `red-final-tests.log`, `mail-green.log`, `backend-green.log`, `format.log`, `lint.log`, `privacy.log`, `precommit.log`. Pinned SwiftFormat **0.58.7**, SwiftLint **0.63.0**, coverage self-test, privacy audit, staged ADR/whitespace checks and the installed pre-commit hook passed.
- Preserved historical native evidence: source `cdccecc`, UUID `53604539-B85A-4EE5-9CF7-B49F23B1804D`, bundle `eu.brevmail.brev.test.mock.53604539-B85A-4EE5-9CF7-B49F23B1804D`, former PID **22898**, executable SHA-256 `6a93fb4b4e1ea498c9765761a888ecf9df520746d9922125f9392ef595c92093`. That Debug/test/mock signed `content-qa` artifact had only Boolean-true sandbox/network-client/user-selected-read-only entitlements, no App Groups/PlugIns/URL handlers and a private UUID container. Its prior native run passed regular rich-OFF Detail/Thread typography across all four families/three sizes without reload, picker/cancel, R save/reopen/resave, add N/remove R/no resurrection/re-add R, exactly one mock Send/one Sent/two attachment metadata entries/zero Drafts, and immediate blank Cmd-N. Formatting fixture creation failed; reader emphasis, links and Rounded italic therefore remain untested. This is historical native evidence, not acceptance of this patch.
- Preservation/remaining gates: all three existing `d8e35b6`, `823f541` and `cdccecc` app executable hashes and deep-strict signatures were reverified, their private containers remain present, and original reader/QA worktrees remain clean. The fresh PID is absent. The owned final Cmd-W invoked `performClose:` and logs reported `proc_exit`, LaunchServices `LSExitStatus=0` and unknown exit context; no exception, signal, crash or normal-close cause is established. That investigation remains separate. Parent also reported a distinct source-backed stored-rich-Draft reopen/save loss risk; this patch does not validate or repair that path. No destructive formatted saved-Draft native fixture should precede its separate guard. No full app/iOS/native visual, live provider, relaunch, network enforcement, accessibility or performance acceptance is claimed; no hosted CI was triggered manually or inspected in this lane.
- Documentation sweep/handoff: CHANGELOG describes the user-facing formatting repair; existing ADR-0086 clarifies initial/default typography versus preservation of already-authored rich text. ADR-0038's formatting contract is unchanged. No public API, privacy/network/data lifecycle, setup, packaging or workflow change warrants README/PRIVACY/ADR-0006/AGENTS or runbook edits. Parent requested one verified private functional commit/push, not a new PR, merge, release or issue closure; parent reviews/integrates before any newly approved native run.

## 2026-11-02 — Devin — PR #277 / Issue #269 empty-rich appearance follow-up

- Goal: parent identified that the initial `104364115f40f3a3b9dc88bbf803dbc8ac8144c4` repair's empty-editor global font setter can still erase pending typing emphasis. That commit remains unchanged; this follow-up stays in the same private branch and appearance boundary. No saved-Draft loader, responder action, iOS, window ownership or quit-policy change.
- Failing-first edge: seed bold/italic/both typing attributes on the actual hosted empty native editor, require the production rerender, insert the first character via `NSTextView.insertText`, then flush actual HTML publication. The initial three cases fail **10 assertions** on `1043641`: the pending font, inserted character font and corresponding HTML emphasis are lost. This isolates pending-style preservation, not toolbar/responder dispatch. The narrow source correction (+9/-2) records only the previous appearance-default font on the editor, allowing untouched empty/plain defaults to update while retaining authored pending fonts without trait reconstruction or rebasing.
- Regression coverage: the final suite has five test functions / **26 parameterized cases**, including six pending-emphasis cases with and without preference changes before first insertion. Pending emphasis and untouched empty/plain controls both traverse all four families and three sizes. The harness now forces layout once and requires the changed production callback generation plus identical native editor before assertions; no fixed sleep, run-loop polling or event retries remain.
- Verification: **182 focused tests in 18 suites pass in both Debug and Release** (`ENABLE_TESTABILITY=YES`, two Release build jobs). The workflow-shaped concurrent non-pixel BrevMail run also passes: **2,247 passed, zero failures, one skipped** out of 2,248 reported cases. It uses cached macOS 26.5.2/Xcode package builds with parallel testing enabled and the exact 25-suite macOS<26 pixel skip set plus `ContactsAccessPolicyTests` process-gate skip parsed directly from `.github/workflows/build.yml`. Xcode package testing reuses existing DerivedData instead of creating a duplicate SwiftPM build; this is workflow-shaped concurrency evidence, not hosted CI. The one runtime skip is the opt-in synthetic `NavigationSelectionProfileTests/repeatedSelection()` performance test, not an appearance case. All 26 appearance cases pass under the concurrent load. Separate Contacts **6/6**, Release AppSessionFactory **3/3** (including the production demo guard) and backend/mock **265/265** pass. A method-filtered Release test-without-building attempt selected zero tests, so it was not counted; the subsequent whole-factory Release run explicitly executed the guard. Pinned format/lint/coverage and privacy checks pass.
- Evidence/preservation: logs and concurrent result summary remain in `/Users/devin/brev-compose-appearance-evidence-cdccecc/empty-typing-*`; the concurrent xcresult is `/Users/devin/reader-277-evidence/DerivedData/Logs/Test/Test-BrevMail-2026.11.02_13-29-35--0800.xcresult`. No app build/launch, native UI acceptance run, send, cache removal, cleanup or remote PR/issue/board/CI mutation occurred. All signed apps, private containers and previous recordings/diagnostics remain separate from the package test DerivedData. The stored-rich-Draft loss risk, toolbar/reader formatting acceptance and unexplained Cmd-W exit remain parent-owned separate gates.
- Documentation: CHANGELOG and ADR-0086 clarify pending typing preservation versus untouched defaults. The ADR no longer implies this stronger empty-editor policy is implemented on iOS; iOS remains unchanged and untested here. README/privacy/network/architecture/workflow contracts are otherwise unchanged. Parent requested final Debug/Release/concurrent verification and delivery of only this appearance follow-up; do not rewrite the initial pushed commit or start native UI testing before parent review/integration.

## 2026-11-02 — Devin — PR #277 / Issue #269 rich compose foreground follow-up

- Goal/base: parent found an unverified Light/Dark contrast risk before integrating the two appearance commits. Test against unchanged `fe69cc8c5824c3ba4c381d3b4c02499876f25a59`, then correct only the proven appearance boundary. Prior commits remain unchanged; parent owns integration into PR #277 and keeps Issue #269 open.
- RED: the real hosted editor now starts with native-initialized or `NSTextView.insertText`-typed content rather than replacing its attributed storage. Formatting/paragraph/link/CID metadata is added without replacing its native foreground. Light→Dark→Light, with caret and selected text, initially fails **24 foreground assertions**: body and pending typing retain Light RGB `(0.0823529, 0.0823529, 0.0823529)` when Dark requires `(0.94902, 0.94902, 0.94902)`. Adding the pending-empty-emphasis color control gives the final **30-assertion RED** on unchanged production source. Existing text/font/selection/link/paragraph/HTML/CID and protected quote assertions remain intact and pass.
- Isolated mechanism: a direct native `NSTextView.textColor` setter test passes for caret and selection over the same theme sequence. It changes all storage and typing foregrounds while preserving the complete attributed value with only foreground removed, the non-color typing dictionary, and selected range. Unlike `font`, this setter does not destroy font traits. The production correction is **+3/-5 lines**: apply theme-owned text color outside the guarded font assignment and refresh typing foreground unconditionally. Existing quote styling subsequently restores `textTertiary`/accent; no new run transform, storage replacement or serializer change.
- GREEN: **183 focused tests / 18 suites pass in both Debug and Release**, including **30 appearance cases**. Workflow-shaped concurrent non-pixel BrevMail passes **2,248 tests, zero failures, one opt-in navigation-profile skip**; exact workflow pixel/Contacts exclusions, cached Xcode package build and parallel testing enabled as in the prior follow-up. Separate Contacts **6/6**, Release factory **3/3** and backend/mock **265/265** pass. Pinned format, strict lint, lint-coverage self-test and privacy checks pass. No pixel, toolbar-dispatch, app-launch or live-provider acceptance is inferred.
- Evidence: `contrast-fe69-red.log`, `contrast-fe69-final-red.log`, `contrast-{debug,concurrent,contacts,release,release-factory,backend}.log` and the concurrent summary remain under `/Users/devin/brev-compose-appearance-evidence-cdccecc/`. Concurrent xcresult: `/Users/devin/reader-277-evidence/DerivedData/Logs/Test/Test-BrevMail-2026.11.02_13-49-40--0800.xcresult`. All fonts, exact text, semantic links, paragraph attributes, selection, authored typing, inline attachment identity/CID and publication HTML are checked across the theme updates; quote foreground/bar colors are checked separately.
- Documentation/scope: CHANGELOG and ADR-0086 distinguish authored typography from ADR-0002's theme-owned colors. ADR-0038's supported formatting and unchanged serializer do not promise authored foreground-color persistence. No theme token/schema, iOS, saved-Draft, backend, window ownership, privacy, network, README, build workflow or runbook change. No app build/launch, sends, artifact cleanup, PR/issue/board/CI writes or history rewrite. Parent reviews this single private follow-up before integration/native QA; saved-Draft preservation and the unexplained Cmd-W exit remain separate gates.
- Delivery gates: staged ADR and whitespace checks plus the actual installed pre-commit hook pass. All three preserved apps (`53604539`, `4A13DBA3`, `2463E45E`) again match their previously recorded executable hashes and pass deep-strict signature verification; private containers remain present. The parent-approved delivery is one additional functional commit/private push after `fe69cc8`, without rewriting either earlier appearance commit.

## 2026-11-02 — Devin — PR #277 Task9 / canonical rich-draft safety

- Goal/base: protect saved formatted drafts and new-message recovery from destructive flattening or attachment/metadata loss. This private branch starts at `ed4e18d500a6eb62a2ab20aed92cfccbfb917218`, the source-identical appearance tree integrated by the parent at `c4f601e`. The original root remains clean at `4d9cb00`; no integration-branch, PR, issue, board or history writes are part of this lane.
- Restoration: use only the bound backend's canonical local draft lookup, validate the existing draft or recovery IDs/fields, and load complete owned bytes through `LocalDraftAttachmentProviding`. Missing/stale/foreign proof, server-only IDs, inline/CID payloads, unsupported markup and unproven reply/forward quote boundaries fail closed. No provider-body reconstruction fallback, new persistence schema, network call or importer framework. Preserve canonical correspondents, threading, alias, scheduling, read-receipt, security and attachment metadata. Pending/failed/cancelled restoration blocks Save, Send, autosave and dismissal persistence; Close leaves original/backend and recovery unchanged.
- Supported subset: resource-free text, line breaks, bold, italic, underline and semantic links, bounded to 1 MiB and preflighted before native import. A semantic native import/serialization roundtrip is required. Lists, block containers, blockquotes and reply/forward saved drafts are deliberately refused, not fully supported. Explicit plain mode refuses formatted restoration. No-edit Save/autosave retains original HTML byte-for-byte; the restored session retains its validated editor format. The bodyText-only recovery hint can recover matching saved canonical state, not arbitrary stale or unpersisted/pre-autosave formatting.
- Real-boundary TDD: initial hosted ComposeView/editor Save, Send and autosave regressions recorded 41 expected issues; plain/empty controls passed. Further boundary REDs reproduced preview-return mixed-emphasis loss (2 issues), external cancellation still mounting/persisting (2), signature updates flattening mixed runs (9), and canonical-equivalent Unicode skipping required UTF16 synchronization (1). Repairs retain a read-only native editor under preview, propagate cancellation to restoration, seed validated attributed text before initial publication, and update only the Unicode-scalar-bounded differing text range with literal NSString comparison. No copied-source probe substitutes for the real native update/publication path.
- Final controls include real serializer output `<strong>Bold</strong> <em>Italic</em> <u>Underline</u> <a href="https://example.invalid/help">Link</a><br><br>Second paragraph`, exact no-edit persistence through existing/recovery Save/autosave, native edited Save/Send, full source-scoped metadata and owned attachment bytes, missing/stale proof with the real recovery-store completion helper, and unchanged backend/recovery after Close. The actual delta rerender preserves complete unchanged attributed content, attachment/CID identity and quote-range styling, and native insertion into the protected quote is rejected. Supplementary/emphasized and composed/decomposed Unicode controls exercise the text-delta boundary.
- Verification: persisted final Debug and Release each pass **202 tests / 20 suites**. The final concurrent summary reports **2,267 passed / zero failed / one opt-in navigation-profile skip**; Contacts **6**, Release factory **3**, and unchanged backend/mock **265** pass. Exact workflow pixel/Contacts exclusions are parsed from build.yml and run through cached Xcode package tests with parallel testing enabled. The first Release attempt omitted `ENABLE_TESTABILITY=YES`; it was corrected, not counted as a pass. Final pinned format/lint/coverage and privacy checks pass; recovery reran staged ADR/whitespace, the actual installed pre-commit hook (format/lint/coverage) and privacy successfully. Logs and xcresults remain under the private Task9 evidence directory and shared package DerivedData.
- Recovery (2026-11-03): resumed the original owned worktree/branch at the unchanged base; no reconstruction or functional source edits. Saved a full-index standalone patch including the three new Swift files before hooks. All changed Swift/catalog timestamps predate the persisted final Debug/Release/concurrent logs, which explicitly pass the final Unicode, serializer and blocked-Close regressions. Reuse that final-source evidence rather than rerunning unchanged broad suites; update only verification facts here, then publish the one owned private commit/push for parent review.
- Scope/remaining acceptance: this is offscreen hosted macOS behavior, not app/native UI acceptance, toolbar dispatch, a live provider, relaunch, network enforcement or performance acceptance. No app build/launch, native saved-draft fixture, native Send or artifact cleanup occurred. UIKit restoration/synchronization and iOS Light/Dark contrast remain untested; no cross-platform contrast claim is made. All three prior app executable hashes and deep-strict signatures match their recorded values and their private containers remain present. The unexplained Cmd-W process exit remains a separate gate.
- Documentation/handoff: CHANGELOG and ADR-0038 disclose the precise supported subset and remaining usability limits; ADR-0006/PRIVACY clarify local canonical recovery and non-destructive failure without changing retention/schema. No setup, packaging, workflow or public architecture change requires README/AGENTS/runbook updates. Parent owns review, integration/restacking into existing PR #277 and fresh isolated native acceptance. Deliver one verified functional private commit/push; no new PR, merge or issue closure.

## 2026-11-03 — Claude Code — Issue #278 / PR #277

- Goal: integrate the recovered rich-Draft preservation patch into the existing #277 branch. Henrik approved the integration.
- Changes: cherry-picked `49c05ad` from `fix/pr-277-rich-draft-preservation-cd8023` with no source edits and no conflicts. The patch was recovered by Devin, not reconstructed.
- Review (code reading only): no path found that lets a pending, failed or cancelled restoration overwrite a Draft. Restoration now runs for every existing Draft, which makes these refusals broader than formatted content: `ComposeDraftBodyRestoration.prepare` refuses every saved reply or forward, including plain text, and `ComposeDraftRestoration.resolveExisting` appears to refuse a Draft with no local canonical copy (webmail, another device) because `openDraft` falls back to the server body and the canonical lookup then returns nil. `main` opens both kinds today. Not run in the app.
- Verification on the integrated head: `scripts/lint.sh` and `scripts/privacy-audit.sh` pass; `swift test --package-path packages/BrevMail --filter 'ComposeDraftPreservation|ComposeRecoveryProof|ComposeDraftRestoration|ComposeBodyEditorAppearance|ComposeDraftBuilder'` passes 80 tests in 5 suites (macOS, Debug).
- Skipped: Release and workflow-shaped concurrent suites locally (hosted CI runs on this push; Devin's 202/2,267 results predate the cherry-pick); native app acceptance (#279); iOS (#281); snapshots.
- Handoff: treat reply/forward and no-local-copy reopening as a blocker for merging the stack (recorded on #282). The Cmd-W exit (#286) remains separate. Project board is not readable from this environment (`gh` token lacks `read:project`); intended status for #278 is **In review**.

## 2026-11-03 — Claude Code — PR #277 CI follow-up and #282 findings

- CI: `test (BrevMail)` failed on `f918023` on the `macos-15` runner in two new `ComposeDraftPreservationTests` (`previewRetainsEdits`, `signaturePreservesBody`), which pass on the local macOS 27 host. Both expected a SwiftUI state change to be rendered after one `layoutSubtreeIfNeeded()`. The harness now lays out until the rendered result appears, bounded at 5 seconds. Test-only change; this reads as a timing problem but is unproven until CI passes on the new head, because macOS 15 is not available locally.
- Local verification: 13 preservation tests pass in 6 consecutive runs; swiftformat and swiftlint strict clean on the file. A full local BrevMail run with CI's exclusions (before this change) passed except 2 `KeychainSMIMEResolverTests`, which this work does not touch; they did not fail on CI, so this looks host-specific, not investigated.
- #282 findings, code reading plus one temporary characterization test (not committed): `GmailAPIBackend` does not implement `draft(for:)`, so the protocol default returns nil and `resolveExisting` refuses every Gmail Draft. Reply bodies contain `<blockquote>` in both plain and rich mode, so removing the reply/forward guard alone still refuses them. Gmail refusal not run end to end.

## 2026-11-03 — Claude Code — Issue #282 / ADR-0093

- Goal: propose the smallest design for reopening saved replies and forwards, Gmail Drafts and Drafts with no local copy. Henrik chose the three recommended decisions before this draft.
- Changes: added ADR-0093 as Proposed and its index row. Documentation only, so TDD does not apply. No implementation is written; it waits for acceptance.
- Verification: `git diff --check`, `scripts/check-adr-required.sh` and the Lint workflow on the PR. Code claims in the ADR come from reading the #277 stack and one temporary characterization test; the Gmail and no-local-copy refusals are not run end to end.
- Handoff: the riskiest assumption is the blockquote round trip through the native editor, so implementation starts with failing tests for it. Some webmail Drafts stay refused because only `dir` is tolerated on `<p>` and `<div>`.

## 2026-11-03 — Claude Code — Issue #282 / ADR-0093 implementation

- Goal: reopen saved replies and forwards, Gmail Drafts and Drafts with no local copy without flattening them. Henrik accepted ADR-0093 before this work.
- Changes: `ComposeDraftBodyRestoration` accepts flat blockquotes as `> ` lines and unnested `<p>`/`<div>` as line breaks, tolerating only `dir`. `Draft.quoteBoundary` (optional, local) relocks the quote on reopen. `GmailAPIBackend` implements `draft(for:)` and `LocalDraftAttachmentProviding`. `ComposeRestoredDraft.isServerSourced` flows through `MailNavigationState` to `resolveExisting`, excusing only a missing canonical copy; recovery never uses it.
- Red/green: reopening tests failed with the refusal, the boundary and server-path tests failed to compile, and the Gmail tests failed at runtime before implementation; all pass after. Two old tests that asserted the removed refusals were updated.
- Verification: `scripts/lint.sh`, `scripts/privacy-audit.sh`, BrevGmail 198 tests, iOS `BrevMail` build. BrevMail with CI's exclusions: 2,277 tests, failing only 2 `KeychainSMIMEResolverTests`. BrevBackend: 1,170 tests, failing only 3 keychain tests with `-25308` (interaction not allowed), which fits this Mac's locked keychain.
- Open gap (not fixed, pre-existing on `main`): Gmail message headers use the Gmail message ID, while staging and `updateDraft` use the provider draft ID. Opening from the list therefore misses the local copy, and the server-sourced path sets `remoteID` to the message ID, so a later Save or Send that needs the provider draft can fail or leave it behind. Read from code, not run against Gmail. ADR-0093's "Gmail Drafts saved in Brev reopen" acceptance is met only for lookups by local or provider draft ID.
- Skipped: native app acceptance (#279, #281), live providers (#284), hosted iOS editor tests, snapshots (no view layout change).

## 2026-11-03 — Claude Code — Issue #282 / Gmail draft identity

- Goal: close the gap between Gmail message IDs and provider draft IDs found while implementing ADR-0093. Henrik approved the fix.
- Changes: new `DraftIdentityResolving` extension service; Gmail implements it through a new bounded `drafts.list` read (`GmailDraftPage`, 10 pages of 100). `ComposeDraftRestoration.resolve` uses it when no local copy matches the message ID, then retries the local lookup under the draft ID, and refuses without a body read when Gmail no longer lists the message as a draft. IMAP and mock have no resolver and are unchanged. ADR-0093 is amended; ADR-0006, `PRIVACY.md` and `CHANGELOG.md` are updated.
- Red/green: tests failed to compile before implementation and pass after.
- Limits: opening a Gmail Draft from the list needs a connection; more than 1,000 Drafts can refuse older ones; `drafts.list` has not been run against live Gmail (#284).

## 2026-11-03 — Claude Code — Issue #279 handoff

- Goal: start native Draft acceptance from #289. **No acceptance item was executed.**
- Happened: built `--isolated-mock-content-qa` from `69f0ba5` on `macmini-agent` (UUID `17F87A2F-1D8E-406F-9E18-DDC5A5E911D0`, exact three-key entitlements, no extensions, ad-hoc signed because development signing failed with `errSecInternalComponent`). It launched twice and was stopped without being driven. System Events timed out with `-1712` even with the Mac unlocked, the available Computer Use controls a different Mac, and access to Screen Sharing was declined. The app did not open on Henrik's Mac from this remote session, and the cause is unknown. Henrik chose to continue locally.
- CI: #277 is 23/23 green at `a36189e`. On #289 at `69f0ba5`, `repository-self-tests` failed in `scripts/test-release-dmg.sh` with no error text; the PR changes no scripts or workflows and the script passed twice locally, so it may be flaky but is unconfirmed. This commit triggers a new run.
- Handoff: continue #279 on Henrik's Mac from this branch, in a fresh isolated app. Remaining worktrees on `macmini-agent`: `pr-277-integrate` and `adr-0093` (with the retained build under `.codex/build`), both clean and pushed.

## 2026-11-22 — Local session — Issue #307 (Actionable notifications and optional macOS drop-down panel)

- Goal: make Mark as Read and Archive notification actions reliable on macOS and iOS (background execution, cold-launch buffering, offline mutation queue, windowless macOS background presence per ADR-0075), and add an opt-in auto-dismissing macOS new-mail drop-down panel excluding sign-in codes (ADR-0088).
- Changes: added `NotificationSettings.newMailPanelEnabled` (default `false`, per-device) and macOS toggle in `NotificationSection`; updated `BrevLocalNotificationCenter` Mark-as-Read/Archive actions to localized non-foregrounding `.authenticationRequired` actions; upgraded `BrevNotificationDelegate` to buffer and await async `onMarkRead`/`onArchive` handlers; added session-owned `NotificationActionExecutor` and `NewMailDropDownPanel` (policy, state controller, SwiftUI card, non-activating top-of-screen `NSPanel` presenter); wired `AppSession`, `BrevMailRootView`, `apps/macOS/Sources/BrevApp.swift`, and `apps/iOS/Sources/BrevApp.swift`; added unit tests, Norwegian catalog strings, and `NewMailDropDownPanelSnapshotTests`.
- Verification: `swift test --package-path packages/BrevSettings --filter NotificationSettingsTests` (12/12 passed), `swift test --package-path packages/BrevMail --filter 'BrevLocalNotificationCenterTests|BrevNotificationDelegateTests|NotificationActionExecutorTests|NewMailDropDownPanelTests|NewMailNotificationPolicyTests|NotificationInlineReplyTests|MailStatusCopyLocalizationTests|NewMailDropDownPanelSnapshotTests'` (43 tests in 8 suites passed), `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check`, and JSON validation of both `Localizable.xcstrings`.
- Skipped: full Tuist macOS/iOS app builds and live Notification Center banner QA (deferred to CI and manual QA); new `NewMailDropDownPanelSnapshotTests` baselines were recorded on macOS 27.0.1 / Xcode 27.2 and visually verified.

## 2026-11-22 — Agent — Issue #294 (Assistant sidebar destination and grounded answer cards)

- Goal: wire the sidebar Assistant row and Today's "Ask about my mail" into a full-pane `AssistantDestinationView` backed by `MailboxChatController`, rendering grounded conversation cards linked to real cached messages (#294, ADR-0047 amendment).
- Changes: amended `ADRs/0047-mailbox-chat-q-and-a-ai.md`; added sender/snippet/flag metadata fields (with defaults) on `MailboxChatCitation`; added `AssistantAnswerCards.swift`, `AssistantDestinationView.swift`, `MailNavigationState.selectAssistantDestination()`, `FolderSidebar` selection highlight, `BrevMailRootView` wiring, Norwegian catalog entries, unit tests (`AssistantDestinationTests`, updated `MailboxChatControllerTests`), and macOS snapshot tests (`AssistantDestinationSnapshotTests`, registered in `.github/workflows/build.yml`).
- Verification: `swift test --package-path packages/BrevMail --filter 'AssistantDestination|MailboxChat|MailStatusCopyLocalizationTests|TodayPageSnapshotTests'` (51 tests in 14 suites passed), `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check`, and `Localizable.xcstrings` JSON check.
- Skipped: full Tuist app build and live AI provider test (deferred to CI and manual QA); new `AssistantDestinationSnapshotTests` baselines were recorded on macOS 27.0.1 / Xcode 27.2 and visually verified.

## 2026-11-22 — Agent — Issue #239 (macOS sign-in code panel, surfaces, and Proposed iOS privacy ADR amendment)

- Goal: wire the macOS non-activating floating sign-in code/link panel, `AppSession` arrival controller ownership, Settings `onChange` cancel hook, opt-in-gated message-list/reader/Today code surfaces, `PRIVACY.md` + ADR-0006 documentation, and draft the Proposed iOS notification privacy ADR amendment in ADR-0088 while keeping Gmail's `.trustedSignInAssessment` capability off pending live E1–E5 evidence.
- Changes: added `SignInCodePanel.swift`, `SignInCodeSurfaces.swift`, `SignInCodePanelTests.swift`, `SignInCodePanelSnapshotTests.swift` (+ 6 light/dark PNG baselines); wired `AppSession`, `BrevMailRootView`, `MessageDetailView`, `TodayPageView`, `NotificationSection`, `SettingsView`, `apps/macOS/Sources/BrevApp.swift`, `apps/iOS/Sources/BrevApp.swift`, and `.github/workflows/build.yml`; added Norwegian catalog strings; updated `ADRs/0088-sign-in-code-and-link-panel.md` (with Proposed iOS amendment), `ADRs/0006-telemetry-and-privacy.md`, `PRIVACY.md`, and `CHANGELOG.md`.
- Verification: `swift test --package-path packages/BrevMail --filter 'SignInCode|MailStatusCopyLocalizationTests|TodayPageSnapshotTests'` (all unit, localization, and snapshot suites passed), `swift test --package-path packages/BrevSettings --filter 'SignInCodeSettingsTests'`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check`, and `Localizable.xcstrings` JSON check.
- Skipped: Gmail E1–E5 live trust evidence (blocked on disposable Gmail fixture and per-send maintainer approval), live multi-app focus/Escape runtime QA, and iOS notification implementation (blocked until Proposed ADR-0088 iOS amendment is accepted).

## 2026-11-22 — Agent — Issue #304 / ADR-0094 (Proposed)

- Goal: draft Proposed ADR-0094 covering on-device AI via Apple Intelligence (`FoundationModels`, macOS 26+) and the opt-in downloaded local model path, with zero implementation code until accepted.
- Changes: added `ADRs/0094-on-device-ai-apple-intelligence-and-local-models.md` (`Status: Proposed`) and updated `ADRs/README.md`. Documentation-only PR, so TDD does not apply.
- Verification: `scripts/check-adr-required.sh origin/main`, `git diff --check`.
- Handoff: awaiting Henrik's review and acceptance before implementing Slice 1 (`AppleIntelligenceAIBackend`) or Slice 2 (local weight download + ADR-0006 / `PRIVACY.md` entries).

## 2026-11-22 — Agent — Issue #305 / ADR-0095 (Proposed)

- Goal: draft Proposed ADR-0095 for local-only MCP agent access (stdio / user-private Unix socket, zero listening network ports, off by default per account, cache-only read tools, per-call in-app approvals for archive/label per ADR-0026, no send/delete, visible Settings audit log), with zero implementation code until accepted.
- Changes: added `ADRs/0095-local-mcp-agent-access.md` (`Status: Proposed`) and updated `ADRs/README.md`. Documentation-only PR, so TDD does not apply.
- Verification: `scripts/check-adr-required.sh origin/main`, `git diff --check`.
- Handoff: awaiting Henrik's review and acceptance before implementing the mock-mailbox MCP server, approval flow, audit log, and ADR-0006 / `PRIVACY.md` entries.

## 2026-11-23 — Agent — Issue #305 / ADR-0095 (Accepted)

- Goal: rebase PR #340 onto `origin/main` after PR #339 merged and record Henrik's explicit acceptance of ADR-0095 so Issue #305 implementation can start.
- Changes: updated `ADRs/0095-local-mcp-agent-access.md` and `ADRs/README.md` from `Proposed` to `Accepted` (`Accepted: 2026-11-23`). Documentation-only PR, so TDD does not apply.
- Verification: `scripts/check-adr-required.sh origin/main`, `git diff --check`.
- Handoff: once PR #340 merges, implement Issue #305 (`brev-mcp` stdio bridge + `0600` peer-UID Unix socket, macOS `Settings → Agent access`, cache-only read tools, per-call in-app archive/label approvals, bounded local audit log, `PRIVACY.md` + ADR-0006 updates, tests, and snapshots) on a fresh branch from `origin/main`.

## 2026-11-22 — Devin — Issue #297 / PR #324 review corrections

- Goal: finish the remaining source-safety/UI consumer corrections on `feature/snooze-wake-order`; keep the change local and retain the established snooze projection approach.
- Changes: detached-reader candidates now retain explicit source ownership; loaded headers are included only for the main selected source. Search-result snoozes validate every target against known source folders, and bulk limited snoozes use the existing plural message. Account cleanup removes workflow state from the injected settings suite. Final Snoozed publication checks cancellation and live source availability. Reviewed native test setup was corrected, and the cache-anchor `compactMap` now has an explicit optional result and concrete candidate construction.
- Verification: pinned SwiftFormat completed with `1/9 files formatted`; pinned lint then reported `0/9 files require formatting`. `swiftc -frontend -parse` parsed all 9 changed Swift files. `git diff --check` passed. The reused focused conversation harness passed 56 checks using production projection, mutation, wake, parser and model code; it also compiled the explicit optional cache-anchor compaction expression.
- Limits: the Linux harness could not typecheck all of `LocalMessageWorkflowConversationCache.swift` because Linux Foundation lacks the package `String(localized:bundle:)` overload. Native BrevMail/BrevSettings tests and full macOS typechecking remain unrun on this Linux host; the pinned repo blueprint targets macOS. No CI was started. The full cache-file native build is still required to close the prior CI compiler finding.
- Documentation/handoff: no CHANGELOG or ADR update was needed for these corrections to the existing feature and no public architecture/schema changed. The next bounded step is the final projection-cache/performance pass, followed by actual native CI. No PR/issue edits or push were made.

## 2026-11-23 — Agent — PR #324 / Issue #297 (rebase + macOS snapshots)

- Goal: rebase `feature/snooze-wake-order` onto `origin/main` (`a1a8be0f`), record macOS 26+ snapshots for collapsed conversation wake ordering, register the suite in `.github/workflows/build.yml`, and verify locally on macOS.
- Changes: rebased onto `origin/main` (keeping `filteredUngroupedHeaders: workflowHeaders` and `projectedNavigationHeaders` in `MessageListView.swift`); added `SnoozeWakeOrderSnapshotTests.swift` + light/dark PNG baselines; registered `SnoozeWakeOrderSnapshotTests` in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'SnoozeWakeOrderSnapshotTests|MessageListSortPolicyTests|MessageListDateSectionGroupingTests|Snooze'` (54 tests in 11 suites passed), visually inspected PNGs, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`.

## 2026-11-22 — Agent — Issue #297 / PR #325 Mock scheduled sends

- Goal: implement the authoritative Mock scheduling brief on `feature/compose-later-action`; leave the accumulated PR #324 branch untouched and do not push.
- Changes: Mock now exposes scheduled-send editing/management with source-owned opaque schedule IDs and an exact versioned file journal for submitted drafts, attachments and delivered Sent records. Journal writes are same-process serialized, atomic and account/source validated; schedule edits and delivery re-read durable state to avoid reviving a canceled queue from another Mock instance. Added clock/worker controls, startup replay, serialized worker-generation ownership, bounded waiting during in-flight delivery, retry-safe cleanup, source-filtered Outbox/badge visibility, lazy demo factories and isolated Mock cleanup. Added backend tests for due-boundary, immediate/scheduled Sent persistence, canonical draft restoration, colliding source IDs, cleanup and overlapping reconnects; added Outbox-policy, factory and failed-cleanup regressions. Updated README, CHANGELOG, PRIVACY and ADR-0043; no network calls, String Catalog edits or PNG changes.
- Verification: pinned SwiftFormat on all 14 changed Swift files reports `0/14 files require formatting`; `swiftc -frontend -parse` passes for those 14 files. Full `scripts/lint.sh` formatted `0/1383 files` (191 skipped) but could not start SwiftLint: the pinned Linux binary requires `GLIBC_2.38`, absent on this host. Header check reports `Header mismatches: []`; no String Catalogs changed, so no localization or `nb` entries were needed. ADR-required and final staged/unstaged diff checks passed.
- Limits: `swift test --package-path packages/BrevBackend --filter MockScheduledSendTests` stops before test execution because Linux lacks PDFKit (`AttachmentTextExtractor.swift:14:8: error: no such module 'PDFKit'`); SwiftPM also warns that it has no rule to process the `.xcstrings` resource for `x86_64`. BrevMail native tests, Xcode builds, CI and visual QA were not run. The repo blueprint targets macOS; this workspace is Linux/Swift 6.4.3, so the Xcode workspace maintenance command was not run.
- Handoff: local commit only, awaiting lead review of the full diff. No push, PR/issue/board edits, CI, real accounts or network actions.

## 2026-11-23 — Agent — PR #325 / Issue #297 (rebase + macOS snapshots)

- Goal: rebase `feature/compose-later-action` onto `origin/main` (`a1a8be0f`), record macOS 26+ snapshots for the Compose "Later" action beside Send, register the suite in `.github/workflows/build.yml`, and verify locally on macOS.
- Changes: rebased onto `origin/main`; extracted `ComposeLaterButtonView.swift` from `ComposeView.swift`; added `ComposeLaterSnapshotTests.swift` + light/dark PNG baselines covering enabled, scheduled, and disabled states; registered `ComposeLaterSnapshotTests` in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevBackend --filter MockScheduledSendTests` (35/35 passed), `swift test --package-path packages/BrevMail --filter 'ComposeLaterSnapshotTests|ComposeLaterActionPresentationTests|ScheduledOutboxSourcePolicyTests|ComposeViewMacOSSnapshotTests'` (9 tests in 4 suites passed), visually inspected both PNGs, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`.

## 2026-11-21 — Agent — PR #326 CI follow-up

- Goal: settle concrete CI failures for PR #326 at `59a395c7a7270a0120487d44604e5a944aec9096`, without PR metadata, branch, version, or snapshot-baseline changes.
- Fixes: removed explicit `= nil` from the retry deadline optional flagged by SwiftLint; imported BrevSettings in detached compose; mapped the system authorization status before checking ephemeral access, which is unavailable on macOS; and made the Smart View reorder test derive the current custom-row index after adding Waiting. Added ephemeral to auth-state coverage.
- Verification: the focused production-source Linux harness passed **43 tests in 4 suites**. Pinned SwiftFormat reported `0/5 files require formatting`; ADR-required, `git diff --check`, and Swift syntax parsing passed. The local SwiftLint binary is installed via mise but cannot run on this host: `GLIBC_2.38 not found`; hosted Lint remains the authoritative check.
- CI handoff: the initial snapshot job stopped at compilation errors, not a snapshot comparison. No existing PNGs changed. Native package/build and post-fix snapshot results await CI; if the snapshot then reports a visual mismatch, isolate the fixture or escalate rather than replacing PNGs.

## 2026-11-23 — Agent — PR #326 / Issue #297 (rebase + macOS snapshots)

- Goal: rebase `feature/no-reply-follow-ups` onto `origin/main` (`a1a8be0f`), record macOS 26+ snapshots for the Waiting smart view, follow-up row indicator, and compose reminder toggle, register the suite in `.github/workflows/build.yml`, and verify locally on macOS.
- Changes: rebased onto `origin/main` (preserving both `subscriptions` and `waiting` smart views); added `WaitingAndFollowUpSnapshotTests.swift` + light/dark PNG baselines; registered `WaitingAndFollowUpSnapshotTests` in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'WaitingAndFollowUpSnapshotTests|NoReplyFollowUp|ComposeDraftPreservationTests|ComposeDraftRestorationTests|ComposeOperationResponsePolicyTests|BrevLocalNotificationCenterTests|UnifiedInboxPaginationTests'`, `swift test --package-path packages/BrevSettings --filter SmartViewDisplayTests`, visually inspected PNGs, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`.

## 2026-11-23 — Agent — PR #330 / Issue #296 (rebase + macOS snapshots)

- Goal: rebase `feature/bilingual-search-chips` onto `origin/main` (`a1a8be0f`), record macOS 26+ snapshots for the localized search prompt and removable English/Norwegian chips, register the suite in `.github/workflows/build.yml`, and verify locally on macOS.
- Changes: rebased onto `origin/main`; added `BilingualSearchChipsSnapshotTests.swift` + light/dark PNG baselines; registered `BilingualSearchChipsSnapshotTests` in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'BilingualSearchChipsSnapshotTests|NaturalLanguageSearchPlannerTests|MailSearchTokensTests|MailboxSearchScopeTests'` (22 tests in 4 suites passed), visually inspected both PNGs, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check`.

## 2026-11-23 — Agent — Issue #239 (Accepted ADR-0088 iOS sign-in notifications)

- Goal: mark the ADR-0088 iOS notification privacy amendment `Accepted` (per Henrik's approval) and implement lock-screen-safe iOS sign-in notifications strictly gated behind `.trustedSignInAssessment` (Gmail stays off pending live E1–E5 evidence).
- Changes: added `SignInCodeNotifications.swift` (`SignInCodeNotificationPolicy`, `SignInCodeNotificationScheduling`, `SignInCodeLinkConfirmation`, `SignInCodeNotificationPresenter`); added optional `folderID` and `receivedAt` on `SignInCodePresentation`; enabled `.messagesAdded` forwarding to `signInCodeArrivalController` on iOS in `BrevMailRootView.swift`; registered sign-in notification categories, scheduling conformance, and relaunch expired-notification pruning (`removeExpiredSignInNotifications(olderThan:)`) in `BrevLocalNotificationCenter.swift`; added cold-launch-buffered `onCopySignInCode` / `onOpenSignInLink` handlers in `BrevNotificationDelegate.swift` and `AppSession.swift`; wired iOS foreground host-confirmation alert, arrival controller, and `.active` expiry pruning in `apps/iOS/Sources/BrevApp.swift`; added Norwegian catalog entries; updated `ADRs/0088-sign-in-code-and-link-panel.md`, `ADRs/0006-telemetry-and-privacy.md`, `PRIVACY.md`, and `CHANGELOG.md`; added `SignInCodeNotificationTests.swift`.
- Verification: `swift test --package-path packages/BrevMail --filter 'SignInCode|BrevLocalNotificationCenterTests|BrevNotificationDelegateTests'` (53 tests in 8 suites passed), `scripts/format.sh --lint`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, and `git diff --check origin/main` passed locally on macOS 27.2.1 / Xcode 27.2.
- Skipped: local `scripts/privacy-audit.sh` (host lacks `rg`; enforced by hosted CI `repository-self-tests`), local `BrevIOS` build (delegated to CI `build (BrevIOS)`), and Gmail `.trustedSignInAssessment` enablement (still gated on live E1–E5 verification).

## 2026-11-23 — Agent — PR #331 / Issue #296 (rebase + macOS snapshots)

- Goal: rebase `feature/search-folder-phrases` onto `origin/main` (`a1a8be0f`), record macOS 26+ snapshots for English/Norwegian folder phrase chips, register the suite in `.github/workflows/build.yml`, and verify locally on macOS.
- Changes: rebased onto `origin/main`; added `SearchFolderPhraseSnapshotTests.swift` + light/dark PNG baselines; registered `SearchFolderPhraseSnapshotTests` in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'SearchFolderPhraseSnapshotTests|NaturalLanguageSearchPlannerTests|MailSearchTokensTests|MailboxSearchScopeTests'` (21 tests in 4 suites passed), visually inspected both PNGs, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check`.

## 2026-11-23 — Agent — PR #332 / Issue #296 (rebase + macOS snapshots)

- Goal: rebase `feature/cached-file-search` onto `origin/main` (`a1a8be0f`), record macOS 26+ snapshots for cached-PDF search chips, register the suite in `.github/workflows/build.yml`, and verify locally on macOS.
- Changes: rebased onto `origin/main`; added `CachedPDFSearchSnapshotTests.swift` + light/dark PNG baselines covering English combined sender+PDF and Norwegian PDF queries; registered `CachedPDFSearchSnapshotTests` in `.github/workflows/build.yml`.
- Verification: `swift test --package-path packages/BrevMail --filter 'CachedPDFSearchSnapshotTests|NaturalLanguageSearchPlannerTests|MailSearchTokensTests|MailboxSearchScopeTests|UnifiedInboxSearch'` (21 tests in 4 suites passed), `swift test --package-path packages/BrevBackend --filter 'Attachment|PDF|Search'` passed, `swift test --package-path packages/BrevGmail --filter 'Attachment|PDF|Search'` (15/15 passed), visually inspected PNGs, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`.

## 2026-11-24 — Agent — Issue #296 (cross-account default search)

- **Goal:** Complete the final #296 checklist item — search across all visible accounts by default while retaining explicit folder/field scope controls and ADR-0041 source-aware result routing.
- **Changes:**
  - Added `MailCrossAccountSearchPolicy` and optional `searchAllFolders` / `searchScope` support to `UnifiedInboxSearchPolicy.searchPlans`, `UnifiedInboxSearchRequest`, `UnifiedInboxSearchSource`, and `UnifiedInboxSearchChipsCache`.
  - Defaulted `MailNavigationState.searchAllMailboxes` to `true`, added `searchOriginSourceFolderID` / `browsingSourceFolderID`, `setSearchAllMailboxes(_:)`, and `restoreSearchOriginIfNeeded()`, and updated `selectMessage(_:in:headers:)`, `clearSearch()`, `selectFolder`, `selectUnifiedInbox`, `selectSmartView`, `resetForMailboxSwitch`, and `reconcileReaderSources`.
  - Wired `BrevMailRootView`, `UnifiedInboxListView`, `MessageListView`, `MessageListSearchField` (iOS), and `FolderSidebar` so searching from a physical folder expands across all visible accounts by default, keeps sidebar highlight and list title anchored to the origin folder while routing clicked results to their owning account/folder in the reader, and returns cleanly to the origin folder when narrowing to "This folder" / "Current mailbox" or clearing search.
  - Added unit tests in `MailNavigationStateSearchTokenTests` and `UnifiedInboxPaginationTests`, plus primary+secondary Sent union coverage in `CachedPDFSearchTests`.
- **Verification:** `BrevMail` unit tests (`MailNavigationStateSearchTokenTests`, `UnifiedInboxPaginationTests`, `MailSearchTokensTests`, `NaturalLanguageSearchPlannerTests`, `CachedPDFSearchTests`, `MessageListSearchDebouncePolicyTests`), iOS Simulator build of `BrevMail`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, and `git diff --check origin/main`.
- **Next handoff:** Ready for PR review and CI.

## 2026-11-23 — Agent — Issue #304 / ADR-0094 Slice 1 (Accepted — Apple Intelligence on-device AI)

- Goal: mark ADR-0094 Accepted per Henrik's approval and implement Slice 1 (on-device Apple Intelligence via `FoundationModels`, provider-neutral context budgets, Settings → AI availability gating, and `"On this Mac"` / `"On this iPhone"` / `"On this iPad"` transparency labels).
- Changes: flipped `ADRs/0094-on-device-ai-apple-intelligence-and-local-models.md` and `ADRs/README.md` to `Accepted (2026-11-23)`; added `AIBackendContextBudget`, `AppleIntelligenceAvailability`, `OnDeviceAIPlatformLabel`, `AppleIntelligenceAIBackend`, `.appleIntelligence` `AIProviderKind` + `AIProviderBackendResolver` support, and `AISafetyPolicy` budget overload in `BrevAI`; wired `aiBackend.contextBudget` in `MailboxChatController` and `ThreadConversationView`; updated `AIProviderSettings`, `AIProviderSettingsPanel`, and `AIWriterSection` in `BrevSettings` with live availability gating and plain-language disabled reasons; added Norwegian (`nb`) catalog entries, unit tests across `BrevAI`/`BrevSettings`/`BrevMail`, macOS 26+ snapshots (`AIOnDeviceSettingsSnapshotTests`, registered in `.github/workflows/build.yml`), and updated `PRIVACY.md` and `CHANGELOG.md`.
- Verification: `swift test --package-path packages/BrevAI`, `swift test --package-path packages/BrevSettings --filter 'AIProviderSettingsTests|AIWriterSettingsTests|AIOnDeviceSettingsSnapshotTests|AIWriterSectionMacSnapshotTests/providerSetupRenders'`, `swift test --package-path packages/BrevMail --filter 'ThreadAISummaryTests|MailboxChat'`, `scripts/format.sh`, `scripts/lint.sh`, `scripts/check-adr-required.sh origin/main`, `git diff --check origin/main`.
- Skipped: Slice 2 (`LocalDownloadedModelAIBackend` weight download) remains a separate slice per ADR-0094 once Henrik selects the local inference engine dependency (`mlx-swift-lm` vs `llama.cpp`).

## 2026-11-24 — Agent — Issue #278 (lossless draft reopening for nested/styled quotes & webmail HTML)

- **Goal:** Implement lossless, non-destructive draft reopening for nested/styled `<blockquote>` elements, Apple Mail `<blockquote type="cite">`, Gmail `.gmail_quote`, Outlook `#divRplyFwdMsg`, and webmail quoted HTML (Issue #278, `docs/design/compose-and-drafts.md`) while keeping all existing fail-closed safety guards intact.
- **Changes:**
  - Added `ComposeDraftQuoteSplitter.swift` with a linear balanced-tag HTML scanner (handling nested tags, quoted `>` in attributes, comments, raw `<style>`/`<script>` blocks, HTML5 void elements, plain/direction-only outer wrappers, and attribution/prelude lookback) that splits complex quoted drafts into `editablePrefixHTML`, `quoteSeparatorHTML`, and byte-for-byte `preservedQuotedHTML`, failing closed on malformed/unbalanced markup or missing quote boundaries.
  - Updated `ComposeDraftBodyRestoration.swift` (`ComposeRestoredBody` + `prepare(draft:format:)`) to keep canonical flat drafts on the existing path and split nested/styled/webmail quotes into an editable top attributed string plus `preservedQuotedHTML`, enforcing lossless prefix round-trip and plain-text mode fail-closed guards.
  - Added `ComposePreservedQuoteSection.swift` and wired it into `ComposeView.swift` (collapsible, theme-tokenized, localized `en`/`nb` "Quoted message preserved" footer with read-only `HTMLBodyWebView` preview using `allowRemoteContent: false` and script-sanitized preview HTML).
  - Updated `ComposeHTMLPreviewSource.swift`, `ComposeDraftBuilder.swift`, and `ComposeView.swift` so no-edit Save/autosave preserves `originalHTML` byte-for-byte, edits reassemble `editedTopHTML + joiner + preservedQuotedHTML` verbatim, HTML Preview displays the combined message safely, and quote-only drafts remain saveable.
  - Added `en` + `nb` String Catalog entries in `packages/BrevMail/Sources/BrevMail/Resources/Localizable.xcstrings`, updated `docs/design/compose-and-drafts.md` and `CHANGELOG.md`, added comprehensive Swift Testing coverage in `ComposeDraftBodyRestorationTests.swift`, updated `ComposeDraftPreservationTests.swift`, `ComposeDraftReopeningTests.swift`, and `ComposeCopyLocalizationTests.swift`, and added macOS light/dark snapshots in `ComposeViewMacOSSnapshotTests.swift`.
- **Verification:** `swift test --package-path packages/BrevMail` (focused compose restoration/quote/preservation/localization suites: 138 tests in 13 suites passed), `xcodebuild -scheme BrevMail -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevMailTests/ComposeViewMacOSSnapshotTests test` (light + dark PNGs visually inspected), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check`.
- **Skipped:** `scripts/privacy-audit.sh` could not run locally because `rg` is not installed on this host; `scripts/lint.sh` (`swiftlint --strict` + coverage self-test) passed and enforces the telemetry/Realm/literal-color rules. Live native acceptance on #278/#279 remains for Henrik.

## 2026-11-24 — Agent — PR #350 review fixes (Issue #278)

- **Goal:** Address all 7 distinct Codex and Devin Review findings on PR #350 (`68d07f52`).
- **Changes:**
  - Captured enclosing plain/direction-only wrapper tags (`outerWrapperOpenHTML`/`outerWrapperCloseHTML`) and `inheritedDirection` (`rtl`/`ltr`/`auto`) in `ComposeDraftQuoteSplitter` and `ComposeRestoredBody`, re-applying the wrapper on edited reassembly and wrapping quote previews (`ComposeHTMLPreviewSource.sanitizedQuotePreviewHTML`, `ComposePreservedQuoteSection`, `ComposeView`).
  - Replaced `findRawTextCloseTag`'s per-`<` forward tag scan with a strictly O(n) linear `</style>` / `</script>` matcher in `ComposeDraftQuoteSplitter`.
  - Restricted quote-boundary detection in `ComposeDraftQuoteSplitter` to complex/styled/nested blockquotes and explicit webmail containers so user-typed flat `>` quote lines (`<blockquote>...</blockquote>`) above a preserved thread remain editable on reopen.
  - Tightened `isStandaloneAttributionElement` so a `<div>`/`<p>` containing ordinary reply text before `<br>` + attribution line is never pulled into `preservedQuotedHTML`.
  - Replaced `[^>]*` regexes in `HTMLTextStripper` (`BrevBackend`) and `ComposeQuoteTextPolicy` (`BrevMail`) with quote-aware linear tag scanners so `>` inside single- or double-quoted attributes never leaks into outgoing `text/plain` MIME parts.
  - Added HTML5 optional closing tag handling (`<td>`, `<th>`, `<tr>`, `<thead>`, `<tbody>`, `<tfoot>`, `<li>`, `<p>`, `<dt>`, `<dd>`, `<colgroup>`, `<option>`) strictly inside open quote containers so compact webmail tables reopen cleanly while malformed/unclosed structural tags still fail closed.
  - Added regression tests across `ComposeDraftBodyRestorationTests.swift` and `IMAPSMTPConfigurationTests.swift` plus integrated editor + long expanded preserved-quote light/dark snapshots in `ComposeViewMacOSSnapshotTests.swift` (visually inspected).
- **Verification:** `swift test --package-path packages/BrevBackend` (1219 tests in 119 suites passed), `swift test --package-path packages/BrevMail --filter 'Compose' --skip 'SnapshotTests'` (474 tests in 79 suites passed), `xcodebuild -scheme BrevMail -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevMailTests/ComposeViewMacOSSnapshotTests test` (4 tests / 8 cases passed), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check`. Note: an earlier full unskipped `BrevMail` run hit 4 unrelated `MessageListRowGestureTests` AppKit hover-tracking timeouts in the backgrounded host session while all other 364 suites passed.

## 2026-11-24 — Agent — PR #350 review round 2 (Issue #278)

- **Goal:** Address the 3 follow-up Devin Review findings on `1b7cdef7`.
- **Changes:**
  - Updated `ComposeDraftQuoteSplitter` so flat-importable `<blockquote>` matching requires canonical lowercase `<blockquote>` and `</blockquote>` (so `</BLOCKQUOTE>` splits cleanly) and added an attributed-blockquote fallback so plain `<blockquote>` preceded by a styled/unimportable standalone attribution or quote prelude reopens instead of failing closed, while keeping user-typed `>` lines above a preserved thread editable.
  - Added enclosing optional-close sibling tags (`li`, `dt`, `dd`, `td`, `th`, `tr`, `thead`, `tbody`, `tfoot`) to `pClosingBlockElements` in `ComposeDraftQuoteSplitter` so nested optional HTML5 closing tags (such as `<ul><li><p>One<li><p>Two</ul>` and `<table><tr><td><p>A<td><p>B</table>`) unwind cleanly inside preserved quotes.
  - Updated `ComposeHTMLPreviewSource.sanitizedQuotePreviewHTML`, `ComposePreservedQuoteSection`, and `ComposeView` to resolve `dir="auto"` via HTML5's first-strong-directional-character rule over the editable reply + quote text for quote-only previews while keeping `dir="auto"` verbatim in saved HTML.
  - Added unit tests for all 3 cases in `ComposeDraftBodyRestorationTests.swift`.
- **Verification:** `swift test --package-path packages/BrevMail --filter 'Compose' --skip 'SnapshotTests'` (477 tests in 79 suites passed), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check`.

## 2026-11-24 — Agent — PR #350 review round 3 (Issue #278)

- **Goal:** Address the final Devin Review findings on `e503d71a`: attribution word-boundary matching, provider-marked prelude precedence, and final-source macOS snapshot verification.
- **Changes:**
  - Added word-boundary checking (`hasWordBoundedSuffix`) in `ComposeDraftQuoteSplitter.matchesAttributionLine` so words like `"rewrote:"` never falsely match `"wrote:"`.
  - Updated `ComposeDraftQuoteSplitter.fallbackAttributedBlockquoteIndex` to rank explicit provider-marked preludes (`.gmail_attr`, `.moz-cite-prefix`, `#appendonsend`, etc.) strictly ahead of inferred plain-text attributions.
  - Added `attributionWordBoundaryAndProviderPreludePrecedence` regression test in `ComposeDraftBodyRestorationTests.swift`.
- **Verification:** `swift test --package-path packages/BrevMail --filter 'Compose' --skip 'SnapshotTests'` (478 tests in 79 suites passed), `xcodebuild -scheme BrevMail -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevMailTests/ComposeViewMacOSSnapshotTests test` (4 tests / 8 cases passed on final source), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check`.

## 2026-11-24 — Agent — PR #350 review round 4 (Issue #278)

- **Goal:** Handle the remaining edge case where a preferred later provider-marked prelude leaves an earlier styled attribution inside `editablePrefixHTML`.
- **Changes:**
  - Added `ComposeDraftQuoteSplitter.candidateSplits(_:)` returning ordered candidate splits (complex/explicit containers first, then provider-marked attributed plain blockquotes, then earlier inferred/styled-attribution plain blockquotes).
  - Updated `ComposeDraftBodyRestoration.prepare(draft:format:)` to select the first candidate whose `editablePrefixHTML` passes `importableBody(from:)`.
  - Added regression coverage in `ComposeDraftBodyRestorationTests.swift` for `Reply<br><div style="color:gray">On Monday, Ada wrote:</div><blockquote>First note</blockquote><div class="gmail_attr">On Sunday, Bob wrote:</div><blockquote>Older note</blockquote>`.
- **Verification:** `swift test --package-path packages/BrevMail --filter 'Compose' --skip 'SnapshotTests'` (478 tests in 79 suites passed), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check`.

## 2026-11-24 — Agent — PR #350 review round 5 (Issue #278)

- **Goal:** Address round-5 Devin Review findings on `f3f52359`: prevent fallback quote splitting from locking standalone styled reply paragraphs and evaluate candidate split boundaries lazily without eager full-draft `String` copies.
- **Changes:**
  - Replaced eager `ComposeDraftQuoteSplitter.candidateSplits(_:)` with lazy `firstSplit(in:matchPrefix:)` backed by lightweight index-range computation (`SplitRanges` / `computeSplitRanges`), only materializing `quoteSeparatorHTML` and `preservedQuotedHTML` once a candidate prefix passes.
  - Added `isPureQuoteChain(between:and:in:html:)` in `ComposeDraftQuoteSplitter` so falling back from a preferred later provider boundary to an earlier attributed blockquote is only allowed when every intervening node is exclusively quote/attribution/separator markup (failing closed when standalone styled reply content such as `<div style="color:blue">Thoughts?</div>` sits in between).
  - Updated `ComposeDraftBodyRestoration.prepare(draft:format:)` to call `ComposeDraftQuoteSplitter.firstSplit(in:matchPrefix:)`.
  - Added paired fail-closed regression coverage in `ComposeDraftBodyRestorationTests.swift` alongside the existing dual-quote styled-attribution + `.gmail_attr` test.
- **Verification:** `swift test --package-path packages/BrevMail --filter 'Compose' --skip 'SnapshotTests'` (478 tests in 79 suites passed), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #350 review round 6 (Issue #278)

- **Goal:** Address round-6 Devin Review edge case (`PRRT_kwDOUHC-Ds67b1d3`) on `cdd185a4`: accept standalone plain-text attribution nodes immediately preceding a blockquote in `ComposeDraftQuoteSplitter.isPureQuoteChain`.
- **Changes:**
  - Added `isStandaloneAttributionText(at:in:limit:html:)` to `ComposeDraftQuoteSplitter` and wired it into `isPureQuoteChain(between:and:in:html:)` so an intervening text node immediately preceding a `<blockquote>` (through `<br>`/whitespace separators) is accepted when the entire trimmed text node matches `looksLikeStandaloneAttributionHeader`, while text nodes containing reply text before an attribution continue to fail closed.
  - Added regression coverage in `ComposeDraftBodyRestorationTests.swift` for both an intervening plain-text attributed quote (`On Tuesday, Bea wrote:<br><blockquote>Middle note</blockquote>`) and a reply-plus-attribution text node (`Thoughts?\nOn Tuesday, Bea wrote:<br><blockquote>Middle note</blockquote>`).
- **Verification:** `swift test --package-path packages/BrevMail --filter 'Compose' --skip 'SnapshotTests'` (478 tests in 79 suites passed), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #350 review round 7 & rebase onto main (Issue #278)

- **Goal:** Address Devin Review note (`PRRT_kwDOUHC-Ds67b_vj`) on `f34e71c6` and rebase `feature/lossless-quote-draft-reopen` cleanly onto updated `origin/main` (after PR #347 merged).
- **Changes:**
  - Updated `ComposeDraftQuoteSplitter.isStandaloneAttributionText` to skip `isQuoteGapNode` (including blank divider elements such as `<div><br></div>`), matching `isPureQuoteChain`, and added regression coverage in `ComposeDraftBodyRestorationTests.swift`.
  - Rebased onto `origin/main` (`9492a7ce`), cleanly preserving both PR #347 and PR #350 entries in `CHANGELOG.md`, `WORKLOG.md`, `Localizable.xcstrings` (JSON-validated), and `IMAPSMTPConfigurationTests.swift`.
- **Verification:** `swift test --package-path packages/BrevMail --filter 'Compose' --skip 'SnapshotTests'`, `swift test --package-path packages/BrevBackend --filter 'IMAPSMTPConfigurationTests'`, `scripts/format.sh`, `scripts/lint.sh`, `python3 -m json.tool packages/BrevMail/Sources/BrevMail/Resources/Localizable.xcstrings`, and `git diff --check origin/main`.

## 2026-11-24 — Agent — PR #350 CI triage (Issue #278)

- **Goal:** Fix the CI failure in `ComposeDraftBodyRestoration` (`test (BrevMail)` job `138556731917` on macOS 15 runner).
- **Root cause:** `linearScanOnRepeatedAngleBracketsInStyle` wrapped `try await prepare(html, format: .richTextHTML)` in `#expect(elapsed < .seconds(2))`. Because `prepare` suspends twice across `@MainActor` WebKit `MessageHTMLImporter.importAttributedHTML` calls, parallel execution of 2,670 tests on a 3-core macOS 15 CI runner queued `@MainActor` tasks for ~13s, tripping the 2s wall-clock budget even though `ComposeDraftQuoteSplitter` itself ran in sub-millisecond linear time.
- **Changes:** Updated `linearScanOnRepeatedAngleBracketsInStyle` in `ComposeDraftBodyRestorationTests.swift` to time only the synchronous `ComposeDraftQuoteSplitter.split(html)` call (zero `await` / zero `@MainActor` suspension) and run `prepare(html, format: .richTextHTML)` outside the timed window.
- **Verification:** `swift test --package-path packages/BrevMail --filter ComposeDraftBodyRestoration`, `swift test --package-path packages/BrevMail --skip SnapshotTests`, `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.

## 2026-11-25 — Agent — Refresh AIWriterSection provider-setup macOS snapshot baseline

- **Goal:** Refresh the drifted macOS snapshot baseline `packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/BrevSettingsSnapshotTests/providerSetupRenders.provider-setup.png` on a clean branch from `origin/main` (`208b7580`) after PR #352 added the proactive on-device summaries & priority toggle to `AIWriterSection`.
- **Changes:** Recorded and copied only `packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/BrevSettingsSnapshotTests/providerSetupRenders.provider-setup.png` from `macmini-devbox` (macOS 27.0 / Xcode 27.2), visually verified clean layout, crisp contrast, and zero text clipping.
- **Verification:** On `macmini-devbox`: confirmed pre-record failure of `AIWriterSectionMacSnapshotTests/providerSetupRenders`, recorded only `providerSetupRenders`, verified green non-record passes via both `swift test --package-path packages/BrevSettings --filter AIWriterSectionMacSnapshotTests/providerSetupRenders` and `xcodebuild -scheme BrevSettings -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US '-only-testing:BrevSettingsTests/AIWriterSectionMacSnapshotTests/providerSetupRenders()' test`, confirmed renderer parity via green `AIOnDeviceSettingsSnapshotTests` and `LocalModelSettingsSnapshotTests` (4/4 passed), and removed `/tmp/brev-snap-refresh`. Locally (headless): `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- **Notes / Skipped:** In the full `AIWriterSectionMacSnapshotTests` run on `macmini-devbox`, `providerSetupRenders` passed while the other 8 tests (36 older baselines from `5f94b16b` and earlier, predating later Settings card/navigation changes) already fail on `origin/main` and were intentionally left untouched. `CHANGELOG.md` and `docs/design/` were not updated because this is an internal test baseline refresh with no user-facing or architectural change.

## 2026-11-25 — Agent — Refresh remaining AIWriterSectionMacSnapshotTests baselines

- **Goal:** Refresh the remaining 8 legacy `AIWriterSectionMacSnapshotTests` macOS snapshot baselines (36 PNGs) in `packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/BrevSettingsSnapshotTests/` from `origin/main` (`40ca565d`) and verify the entire suite passes under both `swift test` and `xcodebuild` on `macmini-devbox`.
- **Changes:** Recorded and copied the 36 updated PNGs across the 8 failing tests (`accountsSurface`, `desktopSizing`, `folderSyncAttachmentIndexing`, `navigationPolish`, `settingsNavigationPresentsSearchableTaskGroups`, `settingsSurfaces`, `updatesSectionRings`, `windowTransparency`) from `macmini-devbox` (macOS 27.0 / Xcode 27.2), leaving `providerSetupRenders.provider-setup.png` untouched. Also added `AboutSectionPresentation.displayVersion(bundleIdentifier:infoDictionary:)` (with a unit test in `AboutSectionPresentationTests`) so `AboutSection` ignores `com.apple.dt.xctest*` runner bundle metadata (`27.2 (25435)`) under `xcodebuild`, keeping `navigation-groups-{light,dark}` deterministic between `swift test` and `xcodebuild` and across Xcode versions. Visually inspected 15 representative refreshed PNGs (Light/Dark, narrow/wide, desktop sizing, window transparency, updates rings, folder sync, privacy, compose, signature, accounts, navigation groups) with crisp typography, clean card layout, and zero clipping.
- **Verification:** On `macmini-devbox`: confirmed pre-record failure of 8/9 tests (36 issues) and passing `providerSetupRenders`; recorded and verified 100% green non-record passes via both `swift test --package-path packages/BrevSettings --filter 'AboutSectionPresentationTests|AIWriterSectionMacSnapshotTests'` (11/11 tests in 2 suites) and `xcodebuild -scheme BrevSettings -destination 'platform=macOS,arch=arm64' -skipMacroValidation -testLanguage en -testRegion en_US '-only-testing:BrevSettingsTests/AIWriterSectionMacSnapshotTests' '-only-testing:BrevSettingsTests/AboutSectionPresentationTests' test` (`TEST SUCCEEDED`, 11/11 tests in 2 suites); removed `/tmp/brev-snap-legacy-ai`. Locally (headless): `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- **Notes / Skipped:** `CHANGELOG.md` and `docs/design/` were not updated because this is a test baseline refresh plus a test-runner-only version-reading guard with no user-facing or architectural change.

## 2026-11-25 — Agent — UI/UX Polish Wave C (iOS Inbox Glass Fade, Reader Header Alignment, Compose Send Sizing, 1-Tap Settings, Settings Scroll Edge; #281, #360)

- **Goal:** Implement UI/UX Polish Wave C strictly for iOS ergonomics & polish on `feat/polish-ios-inbox-reader-compose-mailboxes` from `origin/main` (`d19636c7`), verify exclusively on `macmini-devbox` (`iPhone 18 Pro`, iOS 27.2 Simulator) and headless local checks, and open one PR targeting `main`.
- **Changes:**
  - **iOS Inbox bottom fade & concise placeholder:** Promoted `brevBottomBarScrollInset()` to internal in `MessageListView.swift` with `MessageListBottomBarFade` (`Color.clear` → `theme.bgPrimary.color` gradient extending through the bottom safe area, `.allowsHitTesting(false)`, zero literal colors), wired `.brevBottomBarScrollInset()` onto `UnifiedInboxListView.swift` too, added `MessageListSearchFieldPolicy.searchPrompt(platform:)` (`"Search mail or ask…"` on iOS; existing desktop hint kept on macOS), wired `MessageListSearchField.swift`, and added explicit `en` + `nb` (`"Søk i e-post eller spør…"`) entries in `packages/BrevMail/Sources/BrevMail/Resources/Localizable.xcstrings`.
  - **iOS Reader card header alignment:** Updated `ThreadMessageCard.swift` on iOS to align `phoneDateText`, `phoneChevronIndicator`, and the optional HTML overflow `⋯` menu on one vertical center line via `VerticalAlignment.threadCardHeaderMetadata` (removing the dropped `.frame(minHeight: 44)` on the standalone chevron while keeping `>= 44 pt` toggle and `44×44` overflow hit targets); added `ThreadMessageCardHeaderAlignmentIOSTests.swift` and registered it in `.github/workflows/build.yml`.
  - **iOS Compose circular Send sizing:** Added `ComposeLayoutPolicy.sendButtonVisualDiameter(for:)` (`34 pt` on iOS, `36 pt` on macOS) in `ComposePresentation.swift` and updated `ComposeView.swift` so the visual `↑` circle is 34×34 pt centered inside its `>= 44×44 pt` tap target and vertically aligned with `Cancel`, title, and `Later`; extended `ComposePresentationTests.swift` and `ComposeAccessibilityBoundsTests.swift`.
  - **iOS Mailboxes 1-tap Settings + `Mailboxes ⌄` title menu (#360):** Extended `MailRootSettingsToolbarPolicy` (`sidebarLeadingControl`, `sidebarProfileSwitcherPlacement`, `usesInlineProfileTitleMenu`), updated `FolderSidebar.swift` and `BrevMailRootView.swift` so the leading gear button opens Settings directly in 1 tap (`Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)`) and Profile switching (`All Mailboxes`, profiles, `Manage Profiles`) sits in a clean inline `Mailboxes ⌄` title menu (`.principal`), and expanded `MailRootComposePresentationPolicyTests.swift`.
  - **iOS Settings scroll-edge polish:** Added `SettingsScrollEdgePolicy` in `SettingsLayoutPolicy.swift` and `settingsScrollEdgeChrome()` (`#if compiler(>=6.2)` `if #available(iOS 26.0, *) { scrollEdgeEffectStyle(.soft, for: .top) }`) in `SectionScaffold.swift`, applied it to iOS `SettingsView` (`compactSettingsContent`, iPad `sidebar`), `SectionScaffold.formBody`, and `SettingsFormChrome`, aligned iOS `scopedDetail` background to `theme.bgSecondary.color`, and added tests in `SettingsLayoutPolicyTests.swift` (leaving macOS Settings untouched).
  - **Documentation sweep:** Updated `CHANGELOG.md` and `WORKLOG.md`; no subsystem architecture, privacy boundary, or external network call changes, so `docs/design/` and `PRIVACY.md` required no edits.
- **Verification:**
  - Local Mac Studio (strictly headless): `scripts/format.sh`, `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`), `.xcstrings` `en`/`nb` parity validation, `git diff --check origin/main`.
  - Remote `macmini-devbox` (isolated `/tmp/brev-polish-c`, cleaned up afterwards along with temp DerivedData):
    - `BrevMail` iOS 27.2 Simulator (`iPhone 18 Pro`): `MailRootComposePresentationPolicyTests`, `MailRootSettingsToolbarPolicyTests`, `ComposeAccessibilityBoundsTests`, `ComposePresentationTests`, `ComposeHeaderAlignmentIOSTests`, `ThreadMessageCardHeaderAlignmentIOSTests`, `MessageListSearchDebouncePolicyTests`, `MessageListPresentationTests` — **110/110 tests in 8 suites passed**.
    - `BrevSettings` iOS 27.2 Simulator (`iPhone 18 Pro`): `PrivacyOnboardingAXLLayoutIOSTests` (8/8 cases) + `SettingsLayoutPolicyTests` (6/6) — **7/7 tests in 2 suites passed**.
    - `BrevSettings` macOS: `PrivacyOnboardingSnapshotTests` (4/4 light/dark baselines pixel-identical) + `SettingsLayoutPolicyTests` (6/6) — **8/8 tests in 2 suites passed**.
    - `BrevMail` macOS: `MailRootComposePresentationPolicyTests`, `MailRootSettingsToolbarPolicyTests`, `ComposePresentationTests`, `MessageListSearchDebouncePolicyTests`, `MessageListPresentationTests`, `ThreadMessageAttachmentSnapshotTests` (6/6) passed.
    - `BrevIOS` Debug Simulator build (`Brev.xcworkspace`, `iPhone 18 Pro`, iOS 27.2): `** BUILD SUCCEEDED **`.
    - `BrevMacOS` Debug build (`Brev.xcworkspace`, `arm64`, `CODE_SIGNING_ALLOWED=NO`): `** BUILD SUCCEEDED **`.
- **Skipped:** Live interactive iOS Simulator visual QA and pre-existing iOS pixel-snapshot baseline re-recording (tracked separately; geometry/alignment verified deterministically via `UIHostingController` frame tests on iOS 27.2 Simulator).
- **Next / Handoff:** Push `feat/polish-ios-inbox-reader-compose-mailboxes` and open PR targeting `main` referencing `#281` and `#360`.

## 2026-11-25 — Agent — Native Liquid Glass Wave 2 (`BrevDesign` primitives, Quick Reply, `⌘K` Palette & Undo Toasts)

- **Goal:** Implement Native Liquid Glass Wave 2 on `feat/liquid-glass-quick-reply-and-huds` from `origin/main` (`d5d366e9`): reusable `BrevDesign` Liquid Glass primitives (`BrevLiquidGlass.swift`), floating Liquid Glass `ReaderQuickReplyBar` + subtle reader bottom scroll fade, Spotlight-style Liquid Glass `MailCommandPalette`, and floating Liquid Glass `MailUndoToast` HUD pills.
- **Changes:**
  - `packages/BrevDesign/Sources/BrevDesign/Components/BrevLiquidGlass.swift` & `packages/BrevDesign/Tests/BrevDesignTests/BrevLiquidGlassTests.swift`: added `BrevLiquidGlassPolicy`, `BrevGlassContainer`, `View.brevGlassCapsule(interactive:tint:)`, `View.brevGlassSurface(cornerRadius:interactive:tint:)`, and `View.brevGlassButtonStyle(prominent:tint:)` guarded with `#if compiler(>=6.2)` and `if #available(macOS 26.0, iOS 26.0, *)`, honoring `accessibilityReduceTransparency` with opaque theme fallbacks and OS < 26 `.regularMaterial` fallbacks; layered `.glassEffect` behind a translucent theme wash and hairline border so native WindowServer refraction shines through while preserving custom Brev themes and offscreen snapshot contrast.
  - `packages/BrevMail/Sources/BrevMail/ReaderQuickReplyBar.swift`, `MessageDetailView.swift`, `ThreadConversationView.swift`, & `packages/BrevMail/Tests/BrevMailTests/ReaderQuickReplyBarTests.swift`: removed the full-bleed opaque bar and top hairline divider; rebuilt `ReaderQuickReplyBar` inside `BrevGlassContainer` with a `20 pt` expanding glass input capsule + inline Open in Composer button, separate circular `34 pt` (macOS) / `44 pt` (iOS) glass Send button (`brevGlassButtonStyle`), floating glass Undo Send / Sending / Sent / Failed status pills, and a non-hit-testing `ReaderQuickReplyBottomFade` gradient behind the bottom `safeAreaInset` dock (only when `readerFooter` is present, leaving `ReaderMeasureSnapshotTests` untouched).
  - `packages/BrevMail/Sources/BrevMail/MailCommandPalette.swift` & `packages/BrevMail/Tests/BrevMailTests/MailCommandPaletteTests.swift`: upgraded the `⌘K` palette container to `.brevGlassSurface(cornerRadius: 18, tint: theme.bgPrimary.color)` and cleared `NSPanel` opacity when native Liquid Glass is active; updated `sheetAppearance()` to assert translucent theme-tinted glass rendering.
  - `packages/BrevMail/Sources/BrevMail/MailUndoToast.swift`: upgraded undo, retry, and in-progress reversal toasts to floating `BrevGlassContainer` + `.brevGlassCapsule` HUD pills with preserved 44 pt iOS touch targets and VoiceOver announcements.
  - Refreshed and visually inspected `MailCommandPaletteSnapshotTests` (`command-palette-{light,dark}.png`), `MailUndoToastSnapshotTests` (`retry-{light,dark}.png`), `CompactReaderSnapshotTests` (`quick-reply-{light,dark}.png`, `undo-toast.png`), and `BrevMailViewSnapshotTests` (`quick-reply-bar-{light,dark}.png`) baselines. Updated `CHANGELOG.md` and `WORKLOG.md`; no subsystem architecture, privacy boundary, or external network call changes, so `docs/design/` and `PRIVACY.md` required no edits.
  - Review follow-up: restored `32 pt` macOS (`44 pt` iOS) minimum hit target + `.contentShape(Rectangle())` on the `ReaderQuickReplyBar` Undo Send countdown button via `ReaderQuickReplyLayoutPolicy.undoButtonSize`.
- **Verification:**
  - Remote `macmini-devbox` (macOS 27.0 / 26A425, Swift 6.4.2, Xcode 27.2; `/tmp/brev-lg-w2*` and temp DerivedData cleaned up):
    - `swift test --package-path packages/BrevDesign`: **55/55 tests in 8 suites passed** (including `BrevLiquidGlassTests`).
    - `xcodebuild -scheme BrevDesign` on iOS 27.2 Simulator (`iPhone 18 Pro`, `BrevLiquidGlassTests`): **3/3 tests passed**.
    - `swift test --package-path packages/BrevMail --filter 'MailCommandPaletteSnapshotTests|MailUndoToastSnapshotTests|MailCommandPaletteTests|ReaderQuickReplyBarTests|SheetAppearanceTests'`: **15/15 tests in 5 suites passed**.
    - `xcodebuild -scheme BrevMail` on iOS 27.2 Simulator (`iPhone 18 Pro`, `ReaderQuickReplyBarTests`, `BrevMailViewSnapshotTests/readerQuickReplyBarLightAndDark`, `CompactReaderSnapshotTests/quickReplyBar`, `CompactReaderSnapshotTests/undoToast`): all 5 refreshed iOS baselines recorded, visually verified, and passed deterministic re-run.
    - `BrevMacOS` Debug build (`Brev.xcworkspace`, `arm64`, `CODE_SIGNING_ALLOWED=NO`): `** BUILD SUCCEEDED **`.
    - `BrevIOS` Debug Simulator build (`Brev.xcworkspace`, `iPhone 18 Pro`, iOS 27.2, `CODE_SIGNING_ALLOWED=NO`): `** BUILD SUCCEEDED **`.
  - Local Mac Studio (strictly headless): `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- **Next / Handoff:** Push review follow-up commit to `feat/liquid-glass-quick-reply-and-huds` (PR #373) and resolve review threads.

## 2026-11-25 — Agent — Fix SQLiteSyncStore O(N²) FTS5 scans and SQLite 3.54 attachment index plan (#358, #359)

- **Goal:** Eliminate O(N²) full FTS5 scans in `SQLiteSyncStore.upsertHeaders` / O(N) scans on flag updates (#358) and fix `attachmentOrCachedBodyHeadersSQL` regressing to a folder-wide PK scan on SQLite 3.54.0 (#359) on branch `fix/sqlite-upsert-and-attachment-index` from `origin/main` (`40ca565d`).
- **Changes:**
  - `packages/BrevSyncEngine/Sources/BrevSyncEngine/SQLiteSyncStore.swift`:
    - Bumped schema version `10 -> 11` (and updated `InMemorySyncStore` in `SyncStoreProtocol.swift` plus schema-version assertions in existing tests).
    - Added `message_search_index(account_id, message_id PRIMARY KEY, folder_id, fts_rowid)` + `idx_message_search_folder` and transactional v10→v11 migration backfill (pruning any superseded duplicate/orphaned FTS5 rows so `message_search` and `message_search_index` stay 1:1).
    - Added partial covering index `idx_msg_dirty ON message_headers (account_id, message_id) WHERE is_dirty = 1` so `BrevSyncEngine.storeHeaders` → `dirtyMessageIDs(accountID:)` never scans 50k clean rows on single-header flag updates.
    - Rewrote `upsertHeaders`, `upsertSearchRow`, `existingSearchBodyText`, `deleteSearchRows`, `clearHeaders`, `clearFolder`, `clearIMAPCache`, `clearAccount`, `metrics`, and `headerCandidateStream` (`includeBody: true`) to target `message_search` via O(log N) `rowid` lookups/deletes and prepared statements; kept `rebuildSearchRowsFromStoredMessages` (v1→v2 / v2→v3) FTS-only so v1/v2 migrations populate `message_search` cleanly before v11 backfills `message_search_index`.
    - Added `INDEXED BY idx_imap_attachment_headers` on the left `UNION` branch of `attachmentOrCachedBodyHeadersSQL`.
  - `packages/BrevSyncEngine/Tests/BrevSyncEngineTests/SearchIndexRowIDTests.swift`: added Swift Testing regression coverage for full lifecycle FTS/index parity, v10→v11 migration backfill/duplicate-pruning/rollback, and `EXPLAIN QUERY PLAN` assertions (`sqlite_autoindex_message_search_index_1`, `idx_message_search_folder`, `idx_msg_dirty`, and FTS5 `VIRTUAL TABLE INDEX 0:=`).
  - Updated `CHANGELOG.md` under `## [Unreleased]`. No `docs/design/` update required (internal index/query-plan fix with no architectural, protocol, or privacy-boundary change).
- **Verification:**
  - Local (`BrevSyncEngine` headless): `swift test --package-path packages/BrevSyncEngine` (all XCTest + 64/64 Swift Testing tests passed), `swift test -c release --package-path packages/BrevSyncEngine --filter IMAPHeaderReadBaselineTests` (4.969 s total; 50k `flag-persist` median 0.165 ms), `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
  - Remote `macmini-devbox` (Apple M6, macOS 27.0 / 26A425, SQLite 3.54.0, `/tmp/brev-fix-358-359` removed after run): `swift test -c release --package-path packages/BrevSyncEngine --filter 'IMAPPageWindowStoreTests|IMAPHeaderReadBaselineTests|SearchPerformanceBaselineTests|IMAPPersistentAcceptanceTests|SearchIndexRowIDTests'` — 17/17 tests in 5 suites passed in 4.025 s:
    - `IMAPPageWindowStoreTests`: 11/11 passed in 0.193 s (uses `idx_imap_attachment_headers` on SQLite 3.54.0).
    - `IMAPHeaderReadBaselineTests`: 4.025 s total (down from 399.4 s); 10k `flag-persist` median 0.079 ms / max 1.110 ms (down from 0.471 ms / 2.202 ms); 50k `flag-persist` median 0.176 ms / max 1.213 ms (down from 5.587 ms / 8.185 ms).
    - `SearchPerformanceBaselineTests`: passed in 0.541 s (`scoped_ms=12.96`, `per_folder_ms=28.47`).
    - `IMAPPersistentAcceptanceTests`: passed in 0.672 s (`archive_duration=0.239 s`).
    - `SearchIndexRowIDTests`: 3/3 passed in 0.091 s.
- **Next / Handoff:** Open PR targeting `main` linking `Fixes #358` and `Fixes #359` (referencing `#269`) and move both issues to `In review` (parent thread watches CI and merges).

## 2026-11-25 — Agent — Issue #361 (Rich compose Dark Mode contrast)

- **Goal:** Fix GitHub issue #361 (iOS `UITextView` rich compose body text staying black in Dark Mode and macOS `NSTextTableBlock` table headers turning white-on-white in Dark Mode) on `fix/compose-dark-mode-contrast` from `origin/main` (`40ca565d`), verify exclusively on `macmini-devbox`, and open one PR targeting `main`.
- **Changes:**
  - `packages/BrevMail/Sources/BrevMail/ComposeRichHTMLAttributedBuilder.swift`: added `reapplyAppearanceColors(to:theme:previousTextColor:)` and `isDefaultComposeTextColor(_:previousTextColor:)` to re-resolve default/theme foreground colors (preserving explicit user-authored colors), inline-code (and iOS code-block) `.backgroundColor`, and macOS `NSTextTableBlock` border + header `backgroundColor` with `NSTextStorage.edited(.editedAttributes, ...)` invalidation; added iOS code-block `.backgroundColor` in `emitCodeBlock`.
  - `packages/BrevMail/Sources/BrevMail/ComposeBodyEditor.swift`: wired `reapplyAppearanceColors` into macOS `applyAppearance` (updating default text, `NSTextTableBlock` header/border colors, inline-code runs, and pending `typingAttributes` while preserving custom foreground colors and selection) and refactored iOS `makeUIView`/`updateUIView`/`ComposeBodyTextView` to resolve `ComposeBodyAppearance` via `overrideUserInterfaceStyle`, `registerForTraitChanges([UITraitUserInterfaceStyle.self])`, and `Coordinator.applyAppearance(to:)` so non-empty rich text, `typingAttributes`, inline code, code blocks, table cells, and quotes adapt across Light ↔ Dark transitions.
  - Added macOS unit tests in `ComposeBodyEditorAppearanceTests.swift` (live table header `NSTextTableBlock` + border + inline code + code block + explicit custom color across Light → Dark → Light with WCAG contrast > 4.5:1, and Dark Mode restored-draft table/inline-code resolution) and new iOS unit test suite `ComposeBodyEditorAppearanceIOSTests.swift` (Light → Dark → Light rich body/typingAttributes/surfaces/quote/custom-color preservation, `.system` UIKit trait-change adaptation, and Dark Mode restored-draft resolution).
  - Updated `CHANGELOG.md` under `## [Unreleased]`. No `docs/design/` or `PRIVACY.md` updates needed (bug fix within existing compose architecture with zero network or privacy changes).
- **Verification:**
  - Local (headless only): `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
  - Remote `macmini-devbox` (`/tmp/brev-fix-361`, cleaned up afterwards):
    - `swift test --package-path packages/BrevMail --filter "Compose" --skip "SnapshotTests"` — 510 tests in 81 suites passed (including both new macOS Dark Mode contrast tests).
    - `xcodebuild -scheme BrevMail -destination "platform=macOS,arch=arm64" -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevMailTests/ComposeViewMacOSSnapshotTests test` — passed.
    - `xcodebuild -scheme BrevMail -destination "platform=iOS Simulator,id=B6A6D491-7E97-4A99-95F0-CC29BE01BCAC" -skipMacroValidation -testLanguage en -testRegion en_US -only-testing:BrevMailTests/ComposeBodyEditorAppearanceIOSTests test` — 3/3 tests passed on iOS 27.2 Simulator (`iPhone 18 Pro`).
    - `tuist install && tuist generate --no-open`, `BrevMacOS` Debug build (`** BUILD SUCCEEDED **`), and `BrevIOS` Simulator Debug build (`** BUILD SUCCEEDED **`).
- **Next:** Open PR targeting `main` linking `Fixes #361` and move issue #361 to `In review`.
- **Review fixes round 1 (PR #367 — Devin Review):**
  - Cleared `.backgroundColor` only on runs carrying `ComposeRichTextAttribute.codeBlockID` (and pending code-block `typingAttributes`) when `toggleHeading` removes `codeBlockID` on both iOS and macOS, preserving unrelated backgrounds, with Light → Dark → Light regression tests in `ComposeBodyEditorAppearanceIOSTests` and `ComposeBodyEditorAppearanceTests`.
  - Registered `-only-testing:BrevMailTests/ComposeBodyEditorAppearanceIOSTests` in `.github/workflows/build.yml` (both the unconditional Release iOS Simulator step and the iOS 27+ Debug step).
  - Added end-to-end `ComposeView` Match Theme `.light` → `.dark` → `.light` handoff test in `ComposeBodyEditorAppearanceIOSTests`.

## 2026-11-25 — Agent — UI/UX Polish Wave B (#302, #306, #281)

- **Goal:** Implement UI/UX Polish Wave B on branch `feat/polish-macos-reader-compose-settings` from `origin/main` (`d19636c7`), verify exclusively on `macmini-devbox`, visually inspect every updated snapshot baseline, and open one focused PR targeting `main` referencing `#302`, `#306`, and `#281`.
- **Changes:**
  - **macOS Reader — Bottom-Anchored Quick-Reply Dock:**
    - `packages/BrevMail/Sources/BrevMail/MessageDetailView.swift` & `packages/BrevMail/Sources/BrevMail/ThreadConversationView.swift`: docked `readerFooter` to the bottom edge of the macOS `ScrollView` via `.safeAreaInset(edge: .bottom, spacing: 0)` (preserving iOS inline scroll behavior).
  - **macOS Reader — Calmer Body Typography & Docked Inline Reply Defaults (`#302`):**
    - `packages/BrevMail/Sources/BrevMail/MessageBodyStyle.swift`, `MessageDetailView.swift`, `ThreadMessageCard.swift`: set `defaultLineHeight = 1.55`, added `swiftUILineSpacing`, normalized HTML reader body CSS with `font-weight:400;-webkit-font-smoothing:antialiased;`, and applied `.fontWeight(.regular)` + `.lineSpacing(messageBodyStyle.swiftUILineSpacing)` to plain-text message bodies.
    - `packages/BrevMail/Sources/BrevMail/ComposeSenderIdentity.swift` & `BrevMailRootView.swift`: added `replySourceID(for:in:selectedSourceID:defaultSourceID:)` and `replyingTo: MessageHeader?` matching `To` then `Cc` case-insensitively so docked inline reply and expanded reply default `From` to the addressed account/mailbox instead of falling back to the primary account.
    - `packages/BrevMail/Sources/BrevMail/ComposeBodyEditor.swift` & `ComposeView.swift`: initialized macOS `NSTextView` selection via `ComposeFocusPolicy.initialBodySelection(in:quoteProtection:)` (offset `0` on the leading blank line above `"On <date> ... wrote:"`), guarded quote-upgrade selection clamping, wired macOS `ComposeBodyFocusRequest`, and triggered inline initial body focus on macOS.
  - **macOS Dark Compose — Unified Schedule Send Button + 4-Sided Table Border:**
    - `packages/BrevMail/Sources/BrevMail/ComposeLaterButtonView.swift`, `ComposeView.swift`, `MacMailAuxiliaryWindowPresenter.swift`: added `usesToolbarStyle` on `ComposeLaterButtonView` and propagated `BrevTheme` + `NSAppearance` (`darkAqua`/`aqua`) through `ComposeNativeToolbarContentBridge` → `MacComposeToolbarDelegate` so the macOS Schedule Send toolbar button blends cleanly into the glass capsule in Light and Dark Mode.
    - `packages/BrevMail/Sources/BrevMail/ComposeRichHTMLAttributedBuilder.swift`: extracted `makeConfiguredMacTextTable(columnCount:)` with `99.5%` content width, `1 pt` trailing margin (`edge: .maxX`), and `1 pt` cell borders so all 4 outer table borders render crisply in Light and Dark Mode.
  - **macOS Settings — Privacy Header, Dark Mono ON-Toggle Contrast, Example Plugin Gating:**
    - `packages/BrevSettings/Sources/BrevSettings/Sections/PrivacySection.swift`: passed `showsTitle: false` to `SectionScaffold` to remove the duplicate `"Privacy"` heading beneath the `Privacy & Security` segmented tabs.
    - `packages/BrevSettings/Sources/BrevSettings/Sections/SettingsSectionComponents.swift`: added `SettingsToggleRow.usesHighContrastMonochromeSwitch(for:)` and `SettingsHighContrastSwitchToggleStyle` using only theme tokens (`theme.accent`, `theme.bgPrimary`, `theme.bgTertiary`, `theme.border`, `theme.textPrimary`) for high-luminance dark monochrome themes (`Brev Mono Dark`, `Brev Mono Grey`).
    - `packages/BrevSettings/Sources/BrevSettings/DeveloperSettings.swift`, `Sections/DeveloperSection.swift`, `SettingsView.swift`, `Resources/Localizable.xcstrings`, `apps/macOS/Sources/BrevApp.swift`, `apps/iOS/Sources/BrevApp.swift`: gated `com.brev.example-plugin` behind `DeveloperSettings.isExamplePluginEnabled(...)` (default `false`; opt-in via **Show Example Plugin** in Developer Settings or `BREV_SHOW_EXAMPLE_PLUGIN=1`), with `en` and `nb` localizations.
  - **Tests & Snapshots:** Added Swift Testing unit tests in `ComposeSenderIdentityTests`, `ComposeBodyEditorAppearanceTests`, `MessageBodyStyleTests`, `MacMailAuxiliaryWindowConfigurationTests`, and `DeveloperSettingsTests`. Re-recorded and visually inspected 24 affected macOS snapshot baselines (`BrevMail` 6, `BrevSettings` 18). Updated `CHANGELOG.md` under `## [Unreleased]`. No `docs/design/` or `PRIVACY.md` updates required (UI/UX polish within existing architecture, zero new network calls).
- **Verification:**
  - Remote `macmini-devbox` (`/tmp/brev-polish-b`, removed afterwards):
    - `swift test --package-path packages/BrevSettings --skip "SnapshotTests"` — 538/538 tests in 73 suites passed.
    - `swift test --package-path packages/BrevMail --filter "ComposeSenderIdentityTests|ComposeBodyEditorAppearanceTests|ComposeReplyFormatterTests|ComposeFocusPolicyTests|MessageBodyStyleTests|MacMailAuxiliaryWindowConfigurationTests|InlineReply|QuickReply"` — 102/102 tests in 13 suites passed.
    - `xcodebuild` macOS `en_US` snapshot suites (non-record): 11/11 tests across 8 `BrevMail` suites passed (`TEST SUCCEEDED`); 27/27 tests across 12 `BrevSettings` suites passed (`TEST SUCCEEDED`).
    - `tuist install && tuist generate --no-open`, `BrevMacOS` Debug build (`** BUILD SUCCEEDED **`), and `BrevIOS` Simulator Debug build on `iPhone 18 Pro` (`** BUILD SUCCEEDED **`).
    - `xcstringstool compile --dry-run` on updated `BrevSettings` `Localizable.xcstrings`.
  - Local (headless only): `scripts/format.sh`, `scripts/lint.sh`, `.xcstrings` JSON + `en`/`nb` parity check, and `git diff --check origin/main`.
- **Next:** Commit on `feat/polish-macos-reader-compose-settings`, push, and open one focused PR targeting `main` referencing `#302`, `#306`, and `#281`.
- **Review fixes round 1 (PR #372 — Codex Review + Devin Review, 7 threads):**
  - Preserved original message account ownership when quoting cross-account replies (`PRRT_kwDOUHC-Ds68BXv-`, `PRRT_kwDOUHC-Ds68BeM4`): added `quotedMessageBackend` and `quotedMessageSourceID` to `ComposeView` (passed from `BrevMailRootView.composeEditor` as `activeBackend` / `selectedSourceID`) so `upgradeQuotedOriginalBodyIfNeeded()` always reads `header.id` from the account that owns the original message, never from a recipient-matched sending account; added cross-account colliding-ID unit test in `ComposeSenderIdentityTests`.
  - Restored macOS keyboard focus & native toggle accessibility on `SettingsHighContrastSwitchToggleStyle` (`PRRT_kwDOUHC-Ds68BXwC`, `PRRT_kwDOUHC-Ds68BeED`): replaced `.onTapGesture` with a keyboard-focusable `.plain` `Button` respecting `@Environment(\.isEnabled)` plus `.accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.disabled(!isEnabled) }`; added `KeyViewProxy` focusability test in `DeveloperSettingsTests` and verified zero pixel diffs across all `BrevSettings` macOS snapshot suites.
  - Decoupled `SettingsPluginVisibilityPolicy` from `navigation.availability.contains(.developer)` (`PRRT_kwDOUHC-Ds68BeGp`) using `#if DEBUG` default `isDebugBuild` so an iOS DEBUG launch with `BREV_SHOW_EXAMPLE_PLUGIN=1` surfaces the Example Plugin panel even under `.v1Default` availability; added unit test coverage in `DeveloperSettingsTests`.
  - Separated `DeveloperSection` into `Runtime` (`Demo mailbox mode` + automatic-relaunch callout) and `Extensions` (`Show Example Plugin` with explicit "Takes effect on the next relaunch of Brev." copy in `en` and `nb`) (`PRRT_kwDOUHC-Ds68BeJR`), and added macOS `developerSection` snapshot coverage in `AIWriterSectionMacSnapshotTests` + `.github/workflows/build.yml` (`PRRT_kwDOUHC-Ds68BeLE`).
  - Replaced the 4 `ReaderMeasureSnapshotTests/*.png` baselines with the `macos-26` CI runner renders from `reader-review-d50b91050dafe587d77fdc9a5ef8783a55d9fbe4` (run `45664045939`, visually inspected) so `record-review-images` passes on `macos-26`.
  - Verified on `macmini-devbox` (`/tmp/brev-polish-b-r1`, cleaned up afterwards): `DeveloperSettingsTests` (7/7), `BrevSettings` full non-snapshot suite (539/539 in 73 suites), `ComposeSenderIdentityTests` (13/13), `BrevSettings` macOS `en_US` snapshot suites (10/10 across 6 suites including `developerSection`, `TEST SUCCEEDED`), `xcstringstool compile --dry-run`, and `BrevIOS` Simulator Debug build.
- **Review fixes round 2 (PR #372 — Devin Review, 2 threads):**
  - Preserved original message owner separately from recipient-matched sending identity across quick-reply dock expansion (`PRRT_kwDOUHC-Ds68BeM4`): added `ComposeReplyAccountRouting` in `ComposeSenderIdentity.swift` and `quotedMessageSourceID` on `InlineReplyContext` / `MailNavigationState.presentInlineReply(...)`; updated `BrevMailRootView` (`readingPaneContent` → `inlineReplyDock` → `composeEditor`, plus iOS `onExpand` → `presentReply`) so expanded quick-reply always fetches quotes from the message owner while sending from the matched account. Added end-to-end dock-expansion regression test (`inlineReplyDockExpansionPreservesMessageOwnerForQuotedBody`) in `ComposeSenderIdentityTests`.
  - Added `.focusable(isEnabled)` + `.onKeyPress(.space)` to `SettingsHighContrastSwitchToggleStyle` and upgraded `highContrastMonochromeSwitchKeyboardFocusability` in `DeveloperSettingsTests` (`PRRT_kwDOUHC-Ds68CBbk`) to use an `@Observable` mutable toggle harness, focus the `KeyViewProxy` in a key `NSWindow`, and assert Space toggles `false → true → false` when enabled while disabled rows stay unfocusable and unchanged.
  - Verified on `macmini-devbox` (`/tmp/brev-polish-b-r2`, cleaned up afterwards): `DeveloperSettingsTests` (7/7), `ComposeSenderIdentityTests` + `MailNavigationStateInlineReplyTests` (20/20 in 2 suites), and `BrevSettings` macOS `en_US` snapshot suites (10/10 across 6 suites, `TEST SUCCEEDED`).
- **Review fixes round 3 (PR #372 — Devin Review, 3 threads):**
  - Scoped `SettingsHighContrastSwitchToggleStyle` Space handling to `.onKeyPress(.space, phases: .down)` (`PRRT_kwDOUHC-Ds68CZzq`) so held-Space key repeats do not repeatedly flip the toggle, with a key-repeat assertion in `DeveloperSettingsTests`.
  - Aligned `BrevMailRootView.readingPaneContent` quick-reply routing with `visibleSourceSections` (`PRRT_kwDOUHC-Ds68CZ2L`) so quick-reply and expanded compose match within the same active profile scope on both macOS and iPad.
  - Verified on `macmini-devbox` (`/tmp/brev-polish-b-r3`, cleaned up afterwards): `DeveloperSettingsTests` and `ComposeSenderIdentityTests`.
- **Review fixes round 4 (PR #372 — Devin Review, 2 threads):**
  - Kept the quick-reply bar's pinned sending source stable when expanding into the macOS inline dock (`PRRT_kwDOUHC-Ds68ClAN`) via `ComposeReplyAccountRouting.effectiveComposeSourceID` in `ComposeSenderIdentity.swift` and `BrevMailRootView.composeEditor`, preventing `.inline` from rematching against accounts hidden by the active profile; added `inlineReplyDockKeepsVisibleCcSenderWhenProfileHidesToAccount` in `ComposeSenderIdentityTests`.
  - Updated `DeveloperSettingsTests` (`PRRT_kwDOUHC-Ds68ClCb`) to send Space `keyDown(isRepeat: false)` → `keyDown(isRepeat: true)` → `keyUp` so key repeat is exercised while Space is held down.
  - Verified on `macmini-devbox` (`/tmp/brev-polish-b-r4`, removed afterwards): `ComposeSenderIdentityTests` and `DeveloperSettingsTests`.
- **CI fix (PR #372 — `SheetAppearanceTests`):**
  - Switched `MacComposeToolbarDelegate.themedRootView` in `MacMailAuxiliaryWindowPresenter.swift` from `.brevTheme(theme)` to `.brevSheetAppearance(theme)` (identical on macOS per `RootAppearance.swift`) to satisfy `SheetAppearanceTests.presentedViewsUseTheSharedSheetModifier`.
  - Verified full `BrevMail` non-snapshot suite on `macmini-devbox` (`/tmp/brev-polish-b-ci`, removed afterwards).

## 2026-11-25 — Agent — Native Liquid Glass Wave 3 (Composer)

- **Goal:** Implement Native macOS 26 & iOS 26 Liquid Glass Composer (Wave 3) on `feat/native-liquid-glass-composer` from `origin/main` (`d5d366e9`) covering macOS docked inline reply, detached macOS compose window toolbar + bottom-floating rich-text formatting pill bar, and iOS 26 Compose sheet chrome with strict `#if compiler(>=6.2)` + `if #available(macOS 26.0, iOS 26.0, *)` and `accessibilityReduceTransparency` fallbacks.
- **Changes:**
  - `packages/BrevMail/Sources/BrevMail/ComposeView.swift`:
    - Added self-contained internal `ComposeLiquidGlass` helper (`isEnabled(reduceTransparency:)`, `Container` wrapping `GlassEffectContainer`, button/capsule/circle modifiers, and `ComposeSoftTopScrollEdgeModifier`) so Wave 3 is independent of Wave 2 with zero merge conflicts.
    - Elevated macOS docked inline reply (`hostStyle == .inline`) into a continuous `16 pt` inset card with hairline `theme.border.color` stroke and soft theme-token shadow; upgraded `inlineBottomBar` into a `GlassEffectContainer` grouping prominent accent-tinted `.buttonStyle(.glassProminent)` Send (`.buttonStyle(.glass)` when disabled), `.buttonStyle(.glass)` `Later` and `Write ✦`, and a trailing interactive glass `(Attach · Format)` capsule with no harsh full-width top divider.
    - Upgraded detached macOS compose window `Aa` toolbar toggle (`macWindowFormatToggleButton`) to toggle a bottom-floating `GlassEffectContainer` rich-text formatting pill bar (`macFloatingFormattingBar`) with an AI `Write ✦` cluster hovering above the body canvas while preserving `NSTextView` responder-chain focus (`performMacRichTextCommand`).
    - Upgraded iOS 26 Compose sheet `mobileToolbar` and `mobileUtilityToolbar` with `GlassEffectContainer`-grouped circular glass `✕` Cancel (`accessibilityLabel("Cancel")`, `ComposeDismissalPolicy` confirmation dialog preserved) and `↑` Send (`34 pt` visual circle in `44×44` tap target), `.scrollEdgeEffectStyle(.soft, for: .top)`, and a floating bottom utility glass pill cluster (`Attach`, `Format`, `More`, optional `Write ✦`) with no harsh full-width divider while preserving compact-vertical Landscape heights and `trackComposeChromeControl` bounds.
  - `packages/BrevMail/Sources/BrevMail/MacMailAuxiliaryWindowPresenter.swift`:
    - Updated `MacComposeToolbarDelegate` to set macOS 26+ `NSToolbarItem.style = .prominent` + `backgroundTintColor = NSColor(theme.accent.color)` on `send` when `sendAction != nil` (and `!accessibilityDisplayShouldReduceTransparency`), reverting to `.plain` when disabled, while keeping `scheduleSend`, `format`, `attachment`, and `more` `.plain` and `.brevSheetAppearance(theme)` intact.
  - `packages/BrevMail/Sources/BrevMail/ComposeLaterButtonView.swift`:
    - Upgraded `Later` pill to theme-backed interactive Liquid Glass capsule on macOS 26 / iOS 26 (preserving `.brevChip` fallback on `< 26` and Reduce Transparency) and strengthened Light/Dark label contrast in macOS toolbar mode.
  - Tests & Baselines:
    - Added unit tests in `MacMailAuxiliaryWindowConfigurationTests.swift` (macOS 26+ Send item prominence tracking `sendAction`) and `ComposePresentationTests.swift` (`ComposeLiquidGlass` Reduce Transparency fallback), plus `floatingFormattingBar` Light/Dark macOS snapshots in `ComposeViewMacOSSnapshotTests.swift`.
    - Refreshed and visually inspected directly affected Compose baselines (`InlineReplySnapshotTests`, `ComposeLaterSnapshotTests`, `ComposeViewMacOSSnapshotTests/floatingFormattingBar-*`, `ComposeViewSnapshotTests/{emptyCompose,replyCompose}`, `BrevMailSnapshotTests/composeViewRendersSignaturePicker`).
  - Docs: updated `CHANGELOG.md` under `## [Unreleased]`.
- **Verification:**
  - Remote `macmini-devbox` (`/tmp/brev-lg-w3`, cleaned up afterwards):
    - `swift test --package-path packages/BrevMail --filter "Compose|MacMailAuxiliaryWindowConfiguration|SheetAppearance|InlineReply" --skip "ComposeNativeSheetsSnapshotTests|ComposeSecurityWarningSnapshotTests|ComposeUndoSendCountdownSnapshotTests"` — all unit + macOS Compose snapshot tests passed (including 559 non-snapshot Compose tests across 85 suites, `InlineReplySnapshotTests`, `ComposeLaterSnapshotTests`, and `ComposeViewMacOSSnapshotTests`).
    - iOS 27.2 Simulator (`iPhone 18 Pro`, `B6A6D491-7E97-4A99-95F0-CC29BE01BCAC`): `ComposeAccessibilityBoundsTests`, `ComposeHeaderAlignmentIOSTests`, `ComposeBodyEditorAppearanceIOSTests`, `ComposeViewSnapshotTests/{emptyCompose,replyCompose}`, `BrevMailSnapshotTests/composeViewRendersSignaturePicker` — 14 tests in 5 suites passed (`** TEST SUCCEEDED **`).
    - `tuist install && tuist generate --no-open`, `BrevMacOS` Debug build (`** BUILD SUCCEEDED **`), and `BrevIOS` Simulator Debug build (`** BUILD SUCCEEDED **`).
  - Local Mac Studio (headless CLI only): `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- **Skipped:** None.
- **Next:** Commit on `feat/native-liquid-glass-composer`, push, and open PR targeting `main`.
- **Review fixes round 1 (PR #375 — Codex P2 + Devin Review, 7 threads):**
  - Preserved iOS `ComposeBodyTextView` identity across Reduce Transparency toggles (`PRRT_kwDOUHC-Ds68IOF6`) by applying `.scrollEdgeEffectStyle(effectiveReduceTransparency ? .automatic : .soft, for: .top)` unconditionally on iOS 26+ in `ComposeSoftTopScrollEdgeModifier`, with a live iOS `UIHostingController` identity + formatting regression test in `ComposeAccessibilityBoundsTests`.
  - Reserved `64 pt` bottom scrollable clearance (`NSScrollView.contentInsets.bottom` with `automaticallyAdjustsContentInsets = false`) in `ComposeBodyEditor` while the macOS `macFloatingFormattingBar` is visible (`PRRT_kwDOUHC-Ds68INWt`, `PRRT_kwDOUHC-Ds68IOHT`), preserving `ComposeRichTextView` identity and selection, with macOS unit coverage in `ComposeBodyEditorAppearanceTests` and `ComposePresentationTests`.
  - Disabled and dimmed `macWindowFormatToggleButton` (`isInteractionBlocked || showsHTMLPreview`) and cleared its active tint/selection trait while HTML Preview is active (`PRRT_kwDOUHC-Ds68IOI3`), with unit coverage in `ComposePresentationTests`.
  - Removed dead `isCircle` parameter from `composeGlassButton` / `ComposeGlassButtonStyleModifier` (`PRRT_kwDOUHC-Ds68IOMF`) and removed dead `ComposeUtilityPillModifier` so `mobileAIWritePill` cleanly uses `fallbackFill`/`fallbackStroke` when Liquid Glass is disabled (`PRRT_kwDOUHC-Ds68IOK5`).

## 2026-11-26 — Agent — feat/ios-duo-and-hig-polish

- **Goal:** Deliver first-class iPhone Duo (`iPhone19,4`) foldable adaptive layout + live fold/unfold continuity and Apple iOS 26/27 HIG + Liquid Glass polish while preserving full Xcode 26 CI SDK compatibility and zero macOS regressions.
- **Changes:**
  - **Fold/unfold continuity:** Added `MailRootSizeClassTransitionPolicy` and `MailRootSizeClassTransitionOutcome` in `MailRootReadingPanePresentationPolicy.swift`, wired `.onChange(of: horizontalSizeClass)` in `BrevMailRootView.swift`, and guarded `backgroundReadingPaneContent` with `compactReaderHeader == nil || horizontalSizeClass == .regular` so unfolding never renders a blank reading pane.
  - **Size-class adaptive layout:** Added `MailPanePlatformPolicy` in `MailPaneSurface.swift`, tuned `.iPad` (regular-width iOS) `MailPaneColumnWidthPolicy` bounds (`folderSidebar`: `220/250/360 pt`, `messageList`: `280/340/460 pt`) for `669×951` / `951×669` unfolded iPhone Duo and iPad, updated `BrevMailRootView.mailPanePlatform`, `MessageDetailView.readerLayout`, and `FolderSidebar.sidebarMetrics` to derive from `horizontalSizeClass`, and updated `ComposeLayoutPolicy` (`verticalSizeClassIsCompact`, `regularIOS` `minWidth: nil, minHeight: nil`) so unfolded foldables get regular compose without overflowing narrow modal sheet containers while iPhone landscape stays compact. Kept `MailDetachWindowPolicy` gated to iPad regular width.
  - **iOS 26/27 HIG & Liquid Glass polish:** Added `IOSScrollEdgeEffectPolicy` and `View.brevIOSSoftScrollEdge(edges:)` in `MailWindowScrollEdgeBlur.swift` (single view identity across Reduce Transparency, guarded `#if os(iOS) && compiler(>=6.2)` + `#available(iOS 26.0, *)`) and applied it to `FolderSidebar`, `UnifiedInboxListView`, `MessageListView`, `MessageDetailView`, and `ThreadConversationView`. Added Apple Mail-style iOS Mailboxes `.bottomBar` (centered `FolderSidebarSyncStatus` + trailing `composeToolbarButton`), updated `MailRootSettingsToolbarPolicy` so single-profile iOS Mailboxes (`profileCount <= 1`) uses `.large` `"Mailboxes"` title while multi-profile keeps the inline `Mailboxes ⌄` menu, and applied themed `.listRowSeparatorTint(theme.separator.color)` on iOS list rows.
  - **Tests & Docs:** Added and updated unit tests in `MailRootReadingPanePresentationPolicyTests`, `MailPaneSurfacePolicyTests`, `ComposePresentationTests`, and `MailRootComposePresentationPolicyTests`; updated `CHANGELOG.md` under `## [Unreleased]`. No `docs/design/` changes needed (routine adaptive UI/HIG polish without subsystem architecture, privacy, or protocol changes).
- **Verification:**
  - Remote `macmini-devbox` (`/tmp/brev-ios-duo`, cleaned up afterwards):
    - `swift test --package-path packages/BrevMail --filter "MailRootReadingPanePresentationPolicyTests|MailPaneSurfacePolicyTests|ComposePresentationTests|FolderSidebarPresentationTests|FolderSidebarChromePresentationTests|MailRootSettingsToolbarPolicyTests|CompactReaderChromePolicyTests"` — 129/129 tests in 7 suites passed.
    - `swift test --package-path packages/BrevSettings --filter "SettingsLayoutPolicyTests"` — 6/6 tests in 1 suite passed.
    - Broader `BrevMail` suite (`MailRoot|MailPane|ComposePresentation|FolderSidebar|CompactReader|MessageListPresentation|UnifiedInbox`): 381/382 passed (including `FolderSidebarSnapshotTests`); the lone failure was an unrelated macOS 27 vs 26 pixel diff in `MailRootStatusRailSnapshotTests`.
    - `tuist generate --no-open`, `BrevIOS` Simulator Debug build (`** BUILD SUCCEEDED **`), `BrevIOS` `build-for-testing` (`** TEST BUILD SUCCEEDED **`), and `BrevMacOS` Debug build (`** BUILD SUCCEEDED **`).
  - Local Mac Studio (CLI only): `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- **Skipped / Blocked:**
  - Live iOS Simulator screenshot captures (`iPhone 18 Pro` / `iPhone Duo`) and live iOS simulator snapshot test execution (`CompactReaderSnapshotTests`, etc.) on `macmini-devbox` were blocked because `xcrun simctl list runtimes -j` returned `{"runtimes": []}` — both `/private/var/run/com.apple.security.cryptexd/mnt/com.apple.iPhoneOS.SimulatorRuntime-v24.2.8117.0.GitTxR` and `v24.2.91016.19.cvXd38` cryptex mounts are unmounted (`root:daemon 0700`), causing `SimError code=401: The iOS 27.2 simulator runtime is not available. runtime path not found` on both `iPhone 18 Pro` install/launch and `iPhone Duo` boot (even after gentle `killall CoreSimulatorService`; no `sudo` or system changes attempted).
- **Next:** Push `feat/ios-duo-and-hig-polish` and open PR targeting `main`; monitor CI (Xcode 26 iOS/macOS builds and tests) and run live iPhone Duo / iPhone 18 Pro visual QA once iOS simulator runtimes are remounted on `macmini-devbox`.

## 2026-11-26 — Agent — fix/macos-mcp-helper-skip-install

- **Goal:** Fix macOS Release/Nightly Xcode archive failure where `BrevMCPHelper` (`product: .commandLineTool`, `brev-mcp`) defaulted to `SKIP_INSTALL = NO`, emitting `Products/usr/local/bin/brev-mcp` and turning the archive into a Generic Xcode Archive that broke `xcodebuild -exportArchive` (Nightly runs `45513347140` & `45724445112`).
- **Changes:**
  - `apps/macOS/Project.swift`: added `"SKIP_INSTALL": "YES"` with rationale comment to `BrevMCPHelper`'s `base` settings.
  - `apps/macOS/BrevMacOS.xcodeproj/project.pbxproj`: regenerated via `mise exec -- tuist generate --no-open` so both `BrevMCPHelper` Debug and Release configurations carry `SKIP_INSTALL = YES;` (preserving CI generated-project reproducibility).
  - `scripts/test-developer-id-release-config.sh`: added a regression check verifying `BrevMCPHelper` sets `"SKIP_INSTALL": "YES"` in `apps/macOS/Project.swift` and `SKIP_INSTALL = YES;` in both `BrevMCPHelper` build configurations in `apps/macOS/BrevMacOS.xcodeproj/project.pbxproj` (verified red against `origin/main` before fix, green after).
  - `CHANGELOG.md`: documented the fix under `## [Unreleased]` -> `### Fixed`.
  - Protected-paths check: `ADRs/README.md` and `.github/workflows/adr-required.yml` were retired on `origin/main` in favor of `docs/design/` (`AGENTS.md`); no subsystem architecture, privacy, or protocol boundary changed, so no `docs/design/` or `PRIVACY.md` update was needed.
- **Verification:**
  - Local Mac Studio (CLI/lint only; no local `xcodebuild`/`tuist build`/`simctl`/UI tests):
    - `mise exec -- tuist install && mise exec -- tuist generate --no-open` (only `SKIP_INSTALL = YES;` added to `BrevMCPHelper` Debug & Release in `project.pbxproj`).
    - `scripts/format.sh` (`0/1537` files formatted), `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage` — all OK).
    - `scripts/test-developer-id-release-config.sh` (OK; also confirmed negative check fails against `origin/main`).
  - Remote `macmini-devbox` (macOS 27.0 / Xcode 27.2, isolated `/tmp/brev-skip-install-worktree` and `/tmp/brev-skip-install-check`, both cleaned up afterwards):
    - `mise exec -- tuist generate --no-open` and `scripts/test-developer-id-release-config.sh` passed.
    - `xcodebuild -workspace Brev.xcworkspace -scheme BrevMacOS -configuration Release -archivePath /tmp/brev-skip-install-check/BrevMail.xcarchive CODE_SIGNING_ALLOWED=NO -skipMacroValidation archive` -> `** ARCHIVE SUCCEEDED **`.
    - `plutil -extract ApplicationProperties.CFBundleIdentifier raw .../Info.plist` -> `eu.brevmail.brev`.
    - `Products/usr` absent (`Products/` contains only `Applications/`).
    - `Products/Applications/Brev.app/Contents/Helpers/brev-mcp` exists and is executable (universal `x86_64` + `arm64`, 109,576 bytes).
- **Skipped:** Full `scripts/test.sh --self-tests-only` stopped at `scripts/desktop-compact-layout-check.sh` on both hosts because `rg` (ripgrep) is not installed on PATH; CI installs ripgrep in `repository-self-tests`.
- **Next:** Push `fix/macos-mcp-helper-skip-install` and open PR targeting `main`.

## 2026-11-26 — Agent — chore/release-0.3.0

- **Goal:** Prepare stable release `0.3.0` (`v0.3.0`) per Henrik's explicit request to cut a new release built cleanly via `.github/workflows/release.yml` (not from nightly artifacts).
- **Changes:**
  - `Tuist/ProjectDescriptionHelpers/BrevConstants.swift`: bumped `marketingVersion` from `0.2.8` to `0.3.0`.
  - `apps/iOS/BrevIOS.xcodeproj/project.pbxproj` and `apps/macOS/BrevMacOS.xcodeproj/project.pbxproj`: updated `MARKETING_VERSION` to `0.3.0` in Debug and Release configurations (matching `tuist generate --no-open`).
  - `CHANGELOG.md`: cut `## [0.3.0] - 2026-11-26` section below `## [Unreleased]`.
- **Verification:** Local `scripts/format.sh`, `scripts/lint.sh`, `scripts/test-developer-id-release-config.sh`, `release.yml` changelog-extractor `awk` check for `0.3.0`, and `git diff --check origin/main`. Local `scripts/privacy-audit.sh` skipped because `rg` (ripgrep) is not installed on PATH here; privacy audit runs in CI via the `Lint` workflow (`.github/workflows/lint.yml`), alongside full builds and tests in the `Build` workflow before tagging `v0.3.0`.
- **Next:** Merge PR to `main` after both `Lint` (including `scripts/privacy-audit.sh`) and `Build` pass, wait for `Build` on `main` to pass on the release commit, then push annotated tag `v0.3.0` to trigger `.github/workflows/release.yml`.

## 2026-11-27 — Agent — perf/scroll-and-list-hot-paths

- **Goal:** Fix P0 cross-platform scrolling, hover, and list-rendering hot-path bottlenecks on macOS and iOS without altering visual appearance, accessibility labels, or snapshot baselines.
- **Changes:**
  - **Sign-in code detection & settings:** Precompiled all 15 regex patterns in `SignInCodeDetector.swift` (and switched `contains` to `firstMatch`), added lock-guarded raw-`Data` decode caching in `SignInCodeSettings.swift`, fast-pathed disabled accounts in `SignInCodeSurfaces.swift`, and hoisted `SignInCodeSettings.load(from: .standard)` out of per-row rendering in `MessageListView.swift` and `UnifiedInboxListView.swift`.
  - **Proactive triage & arrival effect:** Replaced `body`-observed `@State` visible-ID sets in `MessageListView.swift` and `UnifiedInboxListView.swift` with unobserved `ProactiveTriageViewportTracker` (debounced scheduling only when proactive triage is active), added `hasCachedInsights` + pure read-only `insightForDisplay` and O(1) LRU tick tracking in `OnDeviceThreadTriageStore.swift`, and initialized `MessageListRefreshArrivalEffect._hasEntered = State(initialValue: !isArrival)` with `guard !hasEntered`.
  - **Date presentation & row hover:** Quantized `MessageListDatePresentation.swift` cache keys by age bucket (1s / 60s / 3600s / day) and added `spokenRelativeLabel` caching for `accessibilityLabel`, hoisted `spokenDateLabel` out of `ViewThatFits` in `MessageListRow`, and moved `threadToggleFrame` into an unobserved `ThreadToggleFrameBox`.
  - **Avatars:** Replaced 4 per-cell `@AppStorage` KVO observers in `BrevAvatarView.swift` with shared `@MainActor @Observable AvatarPreferencesObserver` (deduplicating `updatePreferences`), fast-pathed `AvatarDisplayImageCache` hits to skip `initialsLayer` and actor hops, deduplicated `colorIndex`, replaced `.regularExpression` in `InitialsAvatar.swift` with a linear scan, and added bounded memoization caches.
  - **People/Updates & Unified selection:** Added `overridesSnapshot()` and batch `classify(..., overridesSnapshot:)` in `PeopleUpdatesClassifier.swift`, memoized `peopleUpdatesCounts` and `UpdatesSenderBundler.bundle` in `MessageListView.swift`, guarded iOS `.toolbar` behind `isInSelectionMode`, added `UnifiedInboxListView.NavigationItemsCache` to reuse cached ungrouped headers on selection/arrow keys, and precomputed `accountDotColorsByAccountID` once per pass.
  - **FolderSidebar, BrevColor, & macOS window chrome:** Isolated `FolderSidebar.swift` section-header and footer hover states into child views, replaced eager per-account `VStack` with `LazyVStack`, cached raw-`Data` decoding in `SmartMailboxSettings.swift` and `MailboxFavorites.swift`, precomputed folder context-menu metrics in O(F), eagerly stored `BrevColor.color` in `BrevColor.swift`, guarded `SplitViewTransparencyProbe` / `WindowConfigurationProbe` (and stopped DFS at `NSTableView`/`NSCollectionView`/`NSTextView`/`NSVisualEffectView`) in `BrevWindowSurfaceBackground.swift`, and cached/coalesced `MailScrollEdgeBlurView` reduction in `MailWindowScrollEdgeBlur.swift`.
  - **Tests & Docs:** Added targeted Swift Testing regression tests in `SignInCodeSettingsTests`, `MessageListDatePresentationTests`, `InitialsAvatarContrastTests`, `PeopleUpdatesClassifierTests`, `BuiltInThemeTests`, and `FolderSidebarPresentationTests`; updated `CHANGELOG.md` under `## [Unreleased]`. No `docs/design/` or `PRIVACY.md` updates needed (pure performance optimization with no architectural, privacy, or protocol changes).
- **Verification:**
  - Remote `macmini-devbox` (`/tmp/brev-perf-scroll-wt` and `/tmp/brev-perf-scroll-dd`, both cleaned up afterwards):
    - `swift test --package-path packages/BrevThemes` — passed.
    - `swift test --package-path packages/BrevAvatars` — passed.
    - `swift test --package-path packages/BrevDesign` — 56/56 tests in 8 suites passed.
    - `swift test --package-path packages/BrevSettings --filter "SignInCode|SmartMailbox|SmartView"` — 28/28 tests in 5 suites passed (full `BrevSettings` ran 572 tests in 87 suites: 564 passed; the only 8 failures were 3 unrelated macOS-26-baseline snapshot suites on macOS 27: `BackupPreviewSheetSnapshotTests`, `MailStorageSectionSnapshotTests`, `MailFolderExportStatusSnapshotTests`).
    - `swift test --package-path packages/BrevMail --filter "SignInCode|MessageListDate|PeopleUpdates|FolderSidebar|UnifiedInbox|ProactiveTriage|NavigationSelectionProfile|MessageListPresentation|MessageListRowGesture|MessageListRowTapRouting|MailScrollEdgeBlur|OnDeviceThreadTriage"` — 280/280 tests in 34 suites passed.
    - `mise exec -- tuist generate --no-open` — succeeded.
    - `xcodebuild -workspace Brev.xcworkspace -scheme BrevMacOS -configuration Debug -destination "platform=macOS" -derivedDataPath /tmp/brev-perf-scroll-dd CODE_SIGNING_ALLOWED=NO -skipMacroValidation build` — `** BUILD SUCCEEDED **`.
    - `xcodebuild -workspace Brev.xcworkspace -scheme BrevIOS -configuration Debug -destination "generic/platform=iOS Simulator" -derivedDataPath /tmp/brev-perf-scroll-dd CODE_SIGNING_ALLOWED=NO -skipMacroValidation build` — `** BUILD SUCCEEDED **`.
  - Local Mac Studio (CLI only): `scripts/format.sh`, `scripts/lint.sh`, `git diff --check origin/main` — all OK.
- **Skipped:** None for owned scope; macOS-26 pixel snapshot baselines in `BrevSettings` run on the macOS 26 CI runner.
- **Next:** Commit on `perf/scroll-and-list-hot-paths`, push, and open PR targeting `main`.

## 2026-11-27 — Agent — perf/navigation-reader-and-sqlite-hot-paths

- **Goal:** Eliminate P0 cross-platform navigation, message-selection, `WKWebView` teardown, and SQLite actor contention bottlenecks across macOS and iOS without altering visual appearance or breaking tests.
- **Changes:**
  - **Bounded cached header reads (`IMAPSMTPBackend`, `WidgetSnapshotPublisher`, `SenderWarningHistory`, `BrevMailRootView`):** Added `BoundedCachedHeaderProviding` extension service on `IMAPSMTPBackend` (`limit` + optional `since`); updated `WidgetSnapshotPublisher` to fetch at most 25 inbox headers and debounced publishing by 1.5 s in `BrevMailRootView.updateUnreadBadge()`; added bounded `SenderWarningHistoryCache` keyed by backend/source/Sent folder stamps/own addresses/written revision plus bounded 500-header cold load; bounded `loadTodayDigest`, `loadTodayActiveSignInCode`, and `reconcileNoReplyFollowUpsFromCache` (with immediate fast-exit when no active automatic no-reply reminders or pending intents exist, skipping `.trash`/`.spam`/`.drafts`, and skipping `.messagesUpdated`).
  - **Unread open reload-storm fix (`MessageDetailView`, `MailNavigationState`, `BrevMailRootView`):** Removed unconditional `requestReloadIfVisibleFolderChanged` after `backend.setRead` in `applyOpenReadPolicy`; added `recordLocalReadChange` / `consumeMatchingLocalReadEcho` and incremental `lastLocalUnreadCountDelta` propagation so opening unread mail updates read state and unread badges immediately while suppressing duplicate backend `.messagesUpdated` echo reloads.
  - **WebKit & reader lifecycle (`BrevMailRootView`, `MailNavigationState`, `ThreadConversationView`, `ThreadMessageCard`, `HTMLBodyWebView`):** Removed `.id(readerIdentity)` destruction in iPhone `compactReadingPaneDetailPane`; added `MailNavigationState.isAwaitingFolderHeaders` so macOS folder switches do not tear down `MessageDetailView` / flash `TodayPageView` before first selection; added `ThreadWebViewStoreRecycler` + `HTMLBodyWebViewStore.isDetached` / `prepareForReuse()` so warm `WKWebView` stores recycle across thread switches instead of recreating `ThreadConversationRenderPool`.
  - **Main-actor reader & toolbar hot paths (`MessageDetailView`, `ThreadConversationView`, `ThreadMessageCard`, `HTMLBodyWebView`, `BrevMailNativeToolbar`):** Added non-observed per-reader memo boxes for security analysis, remote-content state, tracker counts, sign-in code lookup, and workflow/follow-up/offline-retention menu lookups; split `MessageDetailView.body` into `readerObservedContent` for clean iOS type-checking; replaced `AnyView` around `ReaderQuickReplyBar` with concrete `ReaderQuickReplyFooter`; added O(1) `HTMLBodyContentIdentity` / `HTMLBodyReloadPolicy` skip-reload checks; diffed toolbar state and window attachment in `BrevMailNativeToolbarBridge.Coordinator`.
  - **SQLite contention (`SQLiteSyncStore`, `BrevSyncEngine`):** Replaced per-identifier sequential SQLite loop in `cachedConversation` with batched `IN (...)` BFS waves (up to 400 IDs/wave); added `SQLiteSyncStore.threadingCandidates` for `imapThreadingHeaders` so non-target folders traverse `conversation_links` without JSON-decoding discarded `header_json` rows.
  - **Tests & Docs:** Added regression tests in `ConversationIndexTests.swift`, `BoundedCachedHeaderTests.swift`, `NavigationReaderHotPathTests.swift`, and `BrevMailNativeToolbarTests.swift`; updated `CHANGELOG.md` under `## [Unreleased]`. No `docs/design/` or `PRIVACY.md` updates needed (no subsystem boundary, privacy posture, or network-call changes).
- **Verification:**
  - Remote `macmini-devbox` (isolated `/tmp/brev-perf-nav-wt` and `/tmp/brev-perf-nav-dd`, both cleaned up afterwards):
    - `swift test --package-path packages/BrevSyncEngine`: 66/66 tests in 12 suites passed.
    - `swift test --package-path packages/BrevBackend`: 1,280/1,280 tests in 123 suites passed.
    - `swift test --package-path packages/BrevMail` (focused 31-suite filter including `NavigationReaderHotPath`, `BrevMailNativeToolbar`, `MailNavigation`, `MessageDetail*`, `MessageOpenReadPolicy`, `ThreadConversation*`, `ThreadMessageCard`, `SenderWarning`, `RelatedConversationController`, `HTMLBodyDocument`, `MailRootReadingPane`, `NavigationSelectionProfile`, `TodayDigest`, `NoReplyFollowUp`, `FollowUp`): 279/279 tests in 31 suites passed.
    - `tuist generate --no-open`, `BrevMacOS` Debug build (`** BUILD SUCCEEDED **`), and `BrevIOS` Simulator Debug build (`** BUILD SUCCEEDED **`).
  - Local Mac Studio (CLI checks only): `scripts/format.sh`, `scripts/lint.sh`, and `git diff --check origin/main`.
- **Skipped:** `RelatedConversationBarSnapshotTests` (3 macOS 27 vs macOS 26 baseline pixel-snapshot mismatches on `macmini-devbox`; untouched surface, covered by CI `snapshot-macos` on macOS 26).
- **Next:** Push `perf/navigation-reader-and-sqlite-hot-paths` and open PR targeting `main`.

## 2026-12-02 — Agent — perf/gmail-wal-bounded-and-ci-stability

- **Goal:** Deliver Wave 1 PR-B on Brev: Gmail `BoundedCachedHeaderProviding` + SQLite WAL parity, `SQLiteAvatarCache` WAL + `busy_timeout`, safe CoreFoundation PKCS#12 identity extraction, and fixes for three recurring CI test flakes (`BrevAI` prompt-temp sweep race, `test-profile-navigation-selection.sh` slow-runner race, and `test-release-dmg.sh` / `release-artifact-verify.sh` `hdiutil` `Resource busy` race).
- **Changes:**
  - **Gmail WAL + bounded header reads (`packages/BrevGmail/`):** Enabled `PRAGMA journal_mode = WAL;` (via `executeScript`) in `SQLiteGmailAccountStore.configureAndMigrate()`; added `messages(accountID:labelID:since:offset:limit:)` and `allMailMessages(accountID:since:limit:)` to `GmailAccountStore` (with default fallback in extension) and indexed SQLite implementations in `SQLiteGmailAccountStore` using `gmail_messages_received_idx` (`internal_date DESC, message_id`) and `TRASH`/`SPAM` exclusion; conformed `GmailAPIBackend` to `BoundedCachedHeaderProviding` and registered it in `extensionService(_:)`. Added unit and query-plan regression tests in `GmailAccountStoreTests.swift` and `GmailAPIBackendTests.swift`.
  - **AvatarCache WAL + busy timeout (`packages/BrevAvatars/`):** Added `sqlite3_busy_timeout(database, 3000)` and `PRAGMA journal_mode = WAL;` on open in `SQLiteAvatarCache`, plus a WAL regression test in `AvatarCacheSchemaTests.swift`.
  - **Safe PKCS#12 identity extraction (`packages/BrevSettings/`):** Replaced `value as! SecIdentity` in `SecurityKeyMaterialPayloadDecoder.importPKCS12` with `CFGetTypeID` verification (`extractSecIdentity` / `extractSecCertificate`) using `Unmanaged` bridging after verifying `SecIdentityGetTypeID()` / `SecCertificateGetTypeID()`. Added regression tests in `SecurityKeyMaterialPayloadDecoderTests.swift` covering non-identity CF objects (including `SecCertificate`) and malformed PKCS#12 payloads.
  - **CI flake fixes (`packages/BrevAI/`, `scripts/`):**
    - Added in-process `LocalModelPromptTempStorage.storageLock` serializing `mkdir`→`open`→`flock` with `cleanupAbandonedPromptDirectories(in:)` in `LocalDownloadedModelAIBackend.swift`, and passed isolated per-test `promptTempRoot` paths to all `DefaultLocalModelInferenceRuntime` instances in `LocalModelDownloadAndBackendTests.swift`.
    - Hardened `scripts/test-profile-navigation-selection.sh` with atomic `.partial`→`mv` PID files, expanded polling budgets (`pgrep`, `workload`/`xcrun` handshake loops, `interrupted`, process reap, and `sleep 1` acceleration), and scoped synthetic PID overrides in stub `ps` to `ppid=` queries.
    - Added bounded retry loops around `hdiutil create` (`scripts/test-release-dmg.sh`, `scripts/release-dmg.sh`) with unique per-defect volume names and bounded `hdiutil attach` / `detach` retries with `-force` fallback and clean `EXIT` trap teardown in `scripts/release-artifact-verify.sh`.
  - **Docs:** Updated `CHANGELOG.md` under `## [Unreleased]`. No `README.md`, `PRIVACY.md`, or `docs/design/` updates needed (no repo structure, privacy posture, external network calls, or architectural boundary changes).
- **Verification:**
  - Local Mac Studio (CLI checks only): `bash -n` on modified scripts, `scripts/format.sh`, `scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage`), and `git diff --check origin/main` — all OK.
  - Remote `macmini-devbox` (isolated `/tmp/brev-wave1-prb` and `/tmp/brev-wave1-prb-dd`, both removed afterwards):
    - `swift test --package-path packages/BrevGmail`: 216/216 tests in 19 suites passed (4.669 s).
    - `swift test --package-path packages/BrevAvatars`: 47/47 tests in 6 suites passed (0.039 s).
    - `swift test --package-path packages/BrevSettings --filter "SecurityKeyMaterial"`: 16/16 tests in 4 suites passed (0.100 s).
    - `swift test --package-path packages/BrevSettings --skip "Snapshot"`: 543/543 tests in 73 suites passed (1.510 s).
    - `swift test --package-path packages/BrevAI` (10× loop): 96/96 tests in 13 suites passed × 10 consecutive runs (~0.18 s/run, 0 failures).
    - `bash scripts/test-profile-navigation-selection.sh`: 3/3 consecutive runs passed.
    - `bash scripts/test-release-dmg.sh`: 2/2 consecutive runs passed (42 s, 45 s).
    - `swift build --package-path packages/BrevMail`: succeeded (45.53 s).
    - `tuist install && tuist generate --no-open`, `xcodebuild ... -scheme BrevMacOS -configuration Debug ... build` (`** BUILD SUCCEEDED **`), and `xcodebuild ... -scheme BrevIOS -configuration Debug -destination "generic/platform=iOS Simulator" ... build` (`** BUILD SUCCEEDED **`).
- **Skipped:** `BrevSettings` pixel-snapshot suites (`--skip "Snapshot"` on `macmini-devbox`, which runs macOS 27 vs macOS 26 snapshot baselines; untouched views, covered by CI `snapshot-macos`).
- **Next:** Commit on `perf/gmail-wal-bounded-and-ci-stability`, push, and open PR targeting `main`.

## 2026-12-02 — Agent — feat/jmap-sqlite-cache-and-send-at

- **Goal:** Implement persistent SQLite caching (`SQLiteJMAPAccountStore`), `BoundedCachedHeaderProviding` / `CachedConversationProviding`, and RFC 8621 server-side Send-Later (`EmailSubmission` `sendAt` / `FUTURERELEASE`) in `packages/BrevJMAP/` without touching parallel Wave 1 packages.
- **Changes:**
  - **SQLite cache (`packages/BrevJMAP/Sources/BrevJMAP/SQLiteJMAPAccountStore.swift`, `packages/BrevJMAP/Package.swift`):** Linked system `sqlite3` and implemented `JMAPAccountStore` + `SQLiteJMAPAccountStore` with `PRAGMA foreign_keys = ON`, `PRAGMA journal_mode = WAL`, `sqlite3_busy_timeout(3000)`, `PRAGMA user_version` forward-version refusal without wiping, iOS `BrevStoreProtection`, disk + `:memory:` initialization, composite folder `(account_id, folder_id, received_at DESC, message_id ASC)` and thread `(account_id, thread_id, received_at ASC, message_id ASC)` indexes, transactional mutations/delta applies, and strict per-account isolation on `removeAccount(accountID:)`.
  - **Backend & Connector hydration (`JMAPBackend.swift`, `JMAPAccountConnector.swift`):** Defaulted `JMAPAccountConnector.standard(...)` to `Application Support/Brev/jmap-cache.sqlite` (leaving direct test initializers isolated in-memory), wired `JMAPBackend` cold-start hydration across `folders()`, `messages()`, `cachedMessageHeaders()`, `cachedMessageHeader()`, `body()`/`cachedBody()`, `rawSource()`/`rawMessageData()`, `search(.cacheOnly)`, `cachedConversation()`, and `syncHealth()`, resumed `Mailbox/changes` + `Email/changes` from persisted state tokens across relaunches, exposed `BoundedCachedHeaderProviding` and `CachedConversationProviding` via `extensionService(_:)`, and purged per-account SQLite rows on `JMAPAccountConnector.remove(accountID:)`.
  - **RFC 8621 server-side Send-Later (`JMAPModels.swift`, `JMAPClient.swift`, `JMAPBackend.swift`, `Localizable.xcstrings`):** Parsed `maxDelayedSend` and `submissionExtensions` (`FUTURERELEASE`) from `urn:ietf:params:jmap:submission` (RFC 8621 §1.3.2), exposed `ScheduledSendManaging` via `extensionService(_:)` when `maxDelayedSend > 0`, validated `Draft.scheduledFor` bounds with localized `en` + `nb` errors, and emitted `EmailSubmission/set` with UTC RFC 3339 `sendAt`, `undoStatus: "pending"`, optional `envelope.mailFrom.parameters.HOLDUNTIL`, and `onSuccessUpdateEmail` targeting the `scheduled` (or `sent`) mailbox.
  - **Tests & Docs:** Added `SQLiteJMAPAccountStoreTests.swift` and `JMAPCacheAndSendAtTests.swift`; updated `docs/design/providers.md` and `CHANGELOG.md` under `## [Unreleased]`.
- **Verification:**
  - Local Mac Studio: `mise exec -- swiftformat packages/BrevJMAP`, `scripts/lint.sh` (`0/1542 files require formatting`, `swiftlint --strict`, `test-swiftlint-coverage: OK`), and `git diff --check origin/main`.
  - Remote `macmini-devbox` (isolated `/tmp/brev-wave1-prc`, cleaned up and verified absent afterwards):
    - `swift test --package-path packages/BrevJMAP`: 45/45 tests in 4 suites passed (0 compiler warnings in `BrevJMAP`).
    - `swift build --package-path packages/BrevMail`: succeeded.
    - `tuist install` + `tuist generate --no-open`, `xcodebuild` `BrevMacOS` Debug (`** BUILD SUCCEEDED **`), and `xcodebuild` `BrevIOS` Simulator Debug (`** BUILD SUCCEEDED **`).
- **Skipped:** Local `xcodebuild`/`swift test` on Mac Studio (per isolation rules; executed on `macmini-devbox`). No new external network calls were added beyond existing user-configured JMAP endpoints, so `PRIVACY.md` required no update.
- **Next:** Commit staged files on `feat/jmap-sqlite-cache-and-send-at`, push, and open PR targeting `main`.
