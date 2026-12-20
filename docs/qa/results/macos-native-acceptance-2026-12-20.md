# macOS Native Acceptance Evidence — Settings, Accessibility & Localization (#281)

- **Date:** 2026-12-20
- **Source:** `chore/backlog-qa-closeout` on `main` `73ef107c`
- **Host:** `studio-devbox` (Apple Silicon, macOS 27.3, Xcode 27.2)
- **Build:** `./script/build_and_run.sh --isolated-mock --build-only` — strict UUID-only isolated mock (`eu.brevmail.brev.test.mock.234ECC92-BC73-4017-9CE9-CD7C9B738DF5`, pure `com.apple.security.app-sandbox = true`, ad-hoc signed, private container). `/Applications/Brev.app` untouched.
- **Driver:** `cua-driver` (`accessibility: true`, `screen_recording: true`, real `delivery_mode: "foreground"` keyboard/pointer events and live AX readback).

## 1. Settings native acceptance on macOS (#285 slice)

| Check | Languages / Modes | Result | Observed |
|---|---|---|---|
| Open Settings via `⌘,` & close via `⌘W` | `en`, `nb` | Pass | Window opens reliably (`45` top-level AX elements); `⌘W` closes cleanly without affecting main window. |
| Accounts & Connections | `en` (Dark Graphite), `nb` (Dark Graphite) | Pass | Account card (`Default account`, `Demo`), mailbox toggles (`Default mailbox` / `Make default`), and `Fetch schedule` (`Automatic`) render cleanly without clipping. |
| Appearance (Light Paper & Dark Graphite) | `en` (Light & Dark), `nb` (Dark) | Pass | Mode segmented control (`System` / `Light` / `Dark`), Light Paper / Dark Graphite pickers, Accent, Text size (`Small`/`Medium`/`Large`), Interface density (`Compact`/`Comfortable`/`Spacious`), and live Mail preview all render with readable contrast. |
| Notifications & bottom-row scrolling | `en` (Light & Dark), `nb` (Dark) | Pass | `Enable notifications`, `Permission`, `Alert for`, `Alert tone`, `Show message previews`, `Show new-mail drop-down panel`, `Dock badge`, `Background mail`, per-account `Accounts` notifications, and `Quiet hours` all reachable by scrolling; no truncation. |
| Mailboxes & Reading / Privacy & Security | `en` (Dark) | Pass | `Privacy | Security | Agent access` tabs; `Load remote images for trusted senders` off, `Remove tracking pixels` on; Gravatar, BIMI, Contacts photos, and domain favicons all off by default (`Initials only`). |
| Settings Search (`Search Settings`) | `en` | Pass | Typing `Sign-in` filters sidebar cleanly to `Sign-in codes and links` under `Notifications`; `Escape` clears filter. |
| Preference persistence across relaunch | `en` | Pass | Switching Appearance Mode to `Light` (`Paper`) persisted after terminating and relaunching the app (`27-light-persisted-after-relaunch.png`); restored to `System`. |

## 2. Accessibility, keyboard & localization on macOS (#280 slice)

| Check | Result | Observed |
|---|---|---|
| Main window & Settings AX readback (`en` + `nb`) | Pass | `140` AX elements in main window and `45` in Settings in both `en` and `nb`: named buttons (`New Message` / `Ny melding`, `Drafts` / `Utkast`, `Settings` / `Innstillinger`), unread badges (`22 uleste`), disclosure controls, help tooltips, and search fields expose accurate AX roles/labels/actions. |
| Collapsed-thread older selected child retention | Pass | Expanded `Jonas Ryland 4` (`→`/chevron), selected older child `Sigrid Moen (09:57)` (reader, context column, and quick reply bar updated to `Sigrid Moen`), collapsed thread via chevron (reader, context column, and `Reply to Sigrid Moen...` stayed anchored on the selected child), and re-expanded (child row highlight restored without selection or AX drift). |
| Verified Command-key keyboard navigation | Pass | `⌘N` opened `New Message`, `⌘W` closed it (`2 → 1`), `⌘,` opened Settings, `⌘F` focused `Search Mail` and accepted text, `Escape` cleared search, and arrow keys (`↑`/`↓`/`→`/`←`) stepped predictably. |
| Narrow (`900×720`) & wide (`1440×820`) layouts | Pass | Both layouts rendered cleanly without overlapping panes or unreachable controls. |
| Norwegian (`-AppleLanguages (nb)`) UI audit | Pass | All visible sidebar folders (`Alle innbokser`, `Innboks`, `Utkast`, `Sendt`, `Søppelpost`, `Søppel`, `Arkiver`), Settings categories (`Kontoer`, `Utseende`, `Postkasser`, `Skriving`, `Varsler`, `Regler`, `Personvern`, `Synkronisering`, `Om og oppdateringer`, `Utvikler`), and Notifications rows localized cleanly with zero raw untranslated UI keys observed. |

## 3. Explicitly open (not exercised in this macOS-only pass)

- All iOS native mail acceptance items (`#281` iOS section — requires iOS Simulator / physical iPhone).
- iOS Settings snapshots, iOS accessibility text sizes (`AX3`), portrait/landscape iPhone/iPad checks, and macOS/iOS High Contrast, Reduced Transparency, and Reduced Motion OS toggle runs.
- Physical `DEVELOPMENT_TEAM`-signed iOS Keychain persistence checks.
