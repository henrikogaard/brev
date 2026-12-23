# iOS 27.2 Simulator Native Acceptance Evidence (#281)

- **Date:** 2026-12-20
- **Source:** `main` `d564e0bd` (`chore/backlog-qa-round2`)
- **Host & Runtime:** `studio-devbox` (Apple Silicon, macOS 27.3, Xcode 27.2) — `iPhone 18 Pro` (**iOS 27.2 Simulator**).
  - **Runtime labeling note (#285):** This run exercises the local **iOS 27.2** simulator runtime and does **not** prove pixel snapshot parity.
  - **Correction (2026-12-22):** This note first named a hosted iOS 26.5 run. GitHub Actions `snapshot-test` runs on iOS 26.2, the references were recorded on iOS 27, and the job did not compare pixels at that time.
- **Build:** `BrevIOS.app` Debug (`CODE_SIGNING_ALLOWED=NO`, `BREV_USE_MOCK=1`, `BREV_MOCK_EXTRA_MESSAGES=25`), installed cleanly on `iPhone 18 Pro` and uninstalled after capture.

## 1. Visually Inspected iOS 27.2 Simulator Checks

| Check | Locale / Appearance / Dynamic Type | Observed | Result |
|---|---|---|---|
| Inbox list & tabs (`Mail`, `Calendar`, `Contacts`, `Tasks`) | `en`, Dark Graphite, `large` | `Inbox · 11 unread`, sender avatars, unread dots, thread disclosure pills (`4 >`, `3 >`), toolbar controls (`<`, Search, Compose, Filter, Select), and bottom tab bar rendered cleanly with readable contrast (`ios02`) | **Pass** |
| Inbox High Contrast + Accessibility text size (`AX3`) | `en`, Dark Graphite, `increase_contrast=enabled`, `accessibility-extra-large` | Avatars collapsed cleanly, timestamps stacked below sender names, subjects wrapped across multiple lines with no overlapping chrome (`ios03`) | **Pass** |
| Appearance Light ↔ Dark ↔ Light transition | `en`, Light → Dark → Light (`large`) | Light Paper and Dark Graphite surfaces, cards, unread badges, and tab bar updated cleanly (`ios02`, `ios04`, `ios07`–`ios09`); see observation O2 below | **Pass (with obs O2)** |
| Norwegian (`nb`) localization | `nb`, Light Paper & Dark Graphite, `large` & `AX3` | Initial setup state (`Postkasser`, `Oppdatert`, `Setter opp innboksen din`, `Sjekk igjen`), inbox chrome (`Innboks`, `11 uleste`, `I dag`, `I går`, `45 min`, `2 t`), and tabs (`E-post`, `Kalender`, `Kontakter`, `Oppgaver`) localized cleanly (`ios05`, `ios06`, `ios11`); see observation O1 below | **Pass (with obs O1)** |
| `mailto:` URL handoff registration | `en` & `nb`, Light/Dark/HC+AX3 | `xcrun simctl openurl` routed cleanly to Brev via iOS's `Åpne i «Brev»?` system confirmation sheet across Light, Dark, and AX3 (`ios07`–`ios11`) | **Pass (handoff registration)** |
| Simulator runtime log health (`BrevIOS`) | Full sweep (`3m` window) | `simctl spawn log show --predicate 'process == "BrevIOS"'`: `0` fatal/crash/assertion lines | **Pass** |

## 2. Visual Observations Recorded During Inspection

- **O1 (Norwegian AX3 navigation title truncation — FIXED in Round 3):** At `accessibility-extra-large` (`AX3`) in Norwegian (`nb`), the center navigation title `Innboks` previously truncated to `Innb...` (`11 uleste`) because `compactHeadingWidth` stayed at `64 pt` while `.minimumScaleFactor(0.85)` required ~69.6 pt for `"Innboks"` at `.title3.bold()` `.xLarge`. An intermediate test widening `.principal` to `84 pt` confirmed UIKit's inline Liquid Glass bar drops `.principal` completely in both `nb` and `en` above `64 pt`; keeping the UIKit-safe `64 pt` cap and lowering `MailRootMessageListTitlePolicy.compactHeadingTitleMinimumScaleFactor` to `0.72` rendered full untruncated `Innboks` / `11 uleste` (`live-nb-dark-hc-ax3-after-o1-v2.png`) and `Inbox` / `11 unread` (`live-en-dark-hc-ax3-after-o1-v2.png`) on `iPhone 18 Pro` (iOS 27.2 Simulator).
- **O2 (Simultaneous AX3→Large + Dark→Light status bar lag, `ios04-en-light-restored.png`):** Switching `content_size` from `accessibility-extra-large` to `large` and `appearance` from `dark` to `light` back-to-back left the iOS status bar text white on Light Paper until the next view update, whereas a standalone `dark → light` switch at standard text size (`ios09`) restored dark status bar text immediately (`RootAppearance` uses `.preferredColorScheme(nil)` when following system appearance, so this is a `simctl ui` back-to-back transition quirk).

## 3. Round 3 Hosted iOS 27.2 Simulator Verification (`fix/ios-ax3-title-and-native-qa`)

Executed on `studio-devbox` (`iPhone 18 Pro`, iOS 27.2 Simulator) against `BrevMailTests` (`TEST EXECUTE SUCCEEDED`) and a fresh `BrevIOS.app` Debug build (`CODE_SIGNING_ALLOWED=NO`):

| Suite / Check | Scope | Result |
|---|---|---|
| `IOSNativeAcceptanceHostedTests` (`4/4` tests, `10.48 s`) | `MailCompactListHeading` Norwegian/English `AX3`/`AX5` sizing (`5/5`: `Innboks`, `Utkast`, `Arkiv`, `Inbox`); `BrevMailRootView` portrait (`390×844`) ↔ landscape (`844×390`) rotation with selection retention and search transition; `ThreadConversationView` reader typography matrix (`system`/`small`, `serif`/`medium`, `rounded`/`large` landscape, `monospaced`/`medium` plain), remote-content blocking (`Eksternt innhold er blokkert` + `Last ned bilder`), and PDF attachment card (`renewal-report.pdf 42 kB`); `SettingsView` portrait & landscape `en`/`nb` Light/Dark `AX3` scrolling (`4/4`) — all rendered PNGs visually inspected | **Pass** |
| `BrevMailRootLaunchTests` (`6/6`) | Phone main-thread stack budget, search bottom-bar reclamation/cancellation, portrait drawer fold with reply, workspace switcher, unfold/refold stack budget | **Pass** |
| `ComposeAccessibilityBoundsTests` (`5/5`) | `AX5` narrow 320 pt bounds, landscape keyboard-constrained viewport (`852×393`, `852×185`), portrait ↔ landscape rotation preserving live rich `UITextView` identity/formatting, nested preview scrollability, Reduce Transparency toggle preserving live rich editor identity/formatting | **Pass** |
| `ComposeBodyEditorAppearanceIOSTests` (`5/5`) | Real `UITextView` rich body, typing attributes, code surfaces, quotes, custom colors across Light → Dark → Light and system appearance trait changes | **Pass** |
| `ComposeDraftPreservationIOSTests` (`9/9`, `35` cases) & `ComposeListIOSTests` (`4/4`) | Multiline serializer round-trips, no-edit Save/autosave, edit + Send, signature/Unicode deltas, nested/Gmail/Outlook quotes, plain/empty controls, refused recovery, cross-session restart boundaries, bulleted/numbered list editing | **Pass** |
| Live `BrevIOS.app` Norwegian & English `AX3` + High Contrast (`iPhone 18 Pro`) | Visually verified untruncated `Innboks` / `11 uleste` and `Inbox` / `11 unread` inside the real Liquid Glass inline navigation bar | **Pass** |

## 4. Explicitly Open on #281 (Not Proven Here)

- Live touch/VoiceOver gesture walkthrough inside Xcode's interactive simulator GUI (Xcode 27.2 `DeviceHub.app` opened `DevicesSystemUpdater` instead of an interactive simulator screen window; hosted `UIWindow` suites above cover real UIKit/SwiftUI compose, reader, rotation, and Settings behavior).
- Physical `DEVELOPMENT_TEAM`-signed iPhone verification (Keychain persistence, real-device VoiceOver/Dynamic Type/rotation).
- macOS VoiceOver spoken navigation walkthrough (macOS High Contrast, Reduced Transparency, Reduced Motion, and live AX tree readback are now proven in `docs/qa/results/macos-native-acceptance-2026-12-20.md` Section 4).
- Settings snapshot reference sign-off (recorded on iOS 27; hosted CI runs iOS 26.2) and final maintainer sign-off.
