# iOS 27.2 Simulator Native Acceptance Evidence (#281)

- **Date:** 2026-12-20
- **Source:** `main` `d564e0bd` (`chore/backlog-qa-round2`)
- **Host & Runtime:** `studio-devbox` (Apple Silicon, macOS 27.3, Xcode 27.2) — `iPhone 18 Pro` (**iOS 27.2 Simulator**).
  - **Runtime labeling note (#285):** This run exercises the local **iOS 27.2** simulator runtime and does **not** prove hosted **iOS 26.5** pixel snapshot parity (which runs separately in GitHub Actions `snapshot-test`).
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

- **O1 (Norwegian AX3 navigation title truncation, `ios06-nb-dark-ax3-inbox.png`):** At `accessibility-extra-large` (`AX3`) in Norwegian (`nb`), the center navigation title `Innboks` truncates to `Innb...` (`11 uleste`) beside the 2 leading buttons (`<`, Search) and 3-button trailing toolbar capsule. At default `large` text size (`ios11`), `Innboks` renders completely without truncation.
- **O2 (Simultaneous AX3→Large + Dark→Light status bar lag, `ios04-en-light-restored.png`):** Switching `content_size` from `accessibility-extra-large` to `large` and `appearance` from `dark` to `light` back-to-back left the iOS status bar text white on Light Paper until the next view update, whereas a standalone `dark → light` switch at standard text size (`ios09`) restored dark status bar text immediately.

## 3. Explicitly Open on #281 (Not Proven Here)

- Interactive iOS Compose sheet, Message/Thread reader, Settings navigation, VoiceOver focus order, and Portrait/Landscape rotation (Xcode 27's `DeviceHub.app` presented `DevicesSystemUpdater` rather than a simulator screen window for `cua-driver` taps).
- Physical `DEVELOPMENT_TEAM`-signed iPhone verification (Keychain persistence, real device VoiceOver/Dynamic Type/rotation).
- macOS VoiceOver, High Contrast, Reduced Transparency, and Reduced Motion OS-level toggle acceptance.
- Hosted iOS 26.5 Settings snapshot baseline sign-off (handled separately via CI `snapshot-test` and maintainer approval).
