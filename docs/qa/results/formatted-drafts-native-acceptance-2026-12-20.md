# Formatted Drafts & Compose Native Acceptance Evidence (#278 / #279)

- **Date:** 2026-12-20
- **Source:** `chore/backlog-qa-closeout` on `main` `73ef107c`
- **Host:** `studio-devbox` (Apple Silicon, macOS 27.3, Xcode 27.2)
- **Strict isolated mock build:** `./script/build_and_run.sh --isolated-mock --build-only`
  - Bundle ID: `eu.brevmail.brev.test.mock.234ECC92-BC73-4017-9CE9-CD7C9B738DF5`
  - Entitlements verified via `codesign -d --entitlements :-`: `com.apple.security.app-sandbox = true` only (no `network.client`, no `application-groups`, no extensions, ad-hoc signed)
  - Private container clean before launch; `/Applications/Brev.app` untouched.
- **Driver:** `cua-driver` (`accessibility: true`, `screen_recording: true`, real `delivery_mode: "foreground"` keyboard/pointer events, live AX readback, and recorded trajectory in local scratch `/tmp/brev-rec-279`).

## 1. Automated Verification on Final Source

| Suite / Check | Host / Runner | Result | Notes |
|---|---|---|---|
| `BrevMail` Debug focused (`Compose\|Draft`, non-snapshot) | `studio-devbox` | **Pass** (`672/672` in 101 suites, 5.36 s) | Includes `ComposeDraftPreservationTests.restartBoundaryPreservesRichDraft`. |
| `BrevMail` Release focused (`ComposeDraftPreservationTests`, `ComposeRichDraftRoundTripTests`, `ComposeRecoveryProofTests`, `ComposeQuoteEditGuardTests`, `ComposeEditorTextReplacementTests`, `DemoMailboxReleaseGuardTests`) | `studio-devbox` | **Pass** (`51/51` in 6 suites, 2.65 s) | Confirms Release compose preservation and Release demo-mailbox guard. |
| `BrevMail` Debug workflow-shaped concurrent suite | `studio-devbox` | **Pass** (`3,369/3,369` in 408 suites, 25.18 s) | Plus main-actor `--no-parallel` suites (`MessageBodyStyleTests`, `MailConcurrentWorkTests`: `19/19`). |
| Contacts access policy (`ContactsAccessPolicyTests`) | `studio-devbox` | **Pass** (`7/7` in 1 suite) | — |
| `BrevMail` iOS hosted editor tests (`ComposeDraftPreservationIOSTests`, `ComposeListIOSTests`) | Compiled on `studio-devbox` (`arm64-apple-ios17.0-simulator`); executed on GitHub Actions iOS Simulator | Pending CI | Added to `.github/workflows/build.yml` Release iOS simulator job (`9` hosted `UIWindow`/`UITextView` preservation + restart-boundary tests). |
| `BrevBackend` suites | `macmini-devbox` | `1,313/1,316` over SSH (full suite on CI) | All transport/draft/mock suites passed; 3 failures were locked SSH keychain `-25308`. |
| `BrevSettings` suites | `studio-devbox` | Non-snapshot/non-keychain pass (`624` total; full suite on CI) | 2 locked SSH keychain `-25308` + macOS 26 pixel snapshots on macOS 27.3. |
| `./scripts/lint.sh` (`swiftformat --lint`, `swiftlint --strict`, `test-swiftlint-coverage.sh`) | `studio-devbox` | **Pass** (`0/1,695` format diffs) | — |
| Privacy, retirement, isolation & redaction scripts (`privacy-audit.sh`, `test-privacy-audit-coverage.sh`, `test-openpgp-retired.sh`, `test-remote-push-retired.sh`, `test-telemetry-artifacts.sh`, `test-isolated-mock.sh`, `test-mail-release-guard.py`, `check-live-evidence-redaction.sh`) | `studio-devbox` | **Pass** | Zero leaks or regressions. |

## 2. Native macOS Acceptance Executed (Strict `--isolated-mock`)

| Check | Expected | Observed | Result |
|---|---|---|---|
| Identity, entitlements, PID & clean container preflight | UUID-only bundle ID, sandbox-only entitlements, fresh container | `eu.brevmail.brev.test.mock.234ECC92-BC73-4017-9CE9-CD7C9B738DF5`, `app-sandbox=true` only, container absent before launch | **Pass** |
| Wide (`1440×820`) & narrow (`900×720`) main/thread layout | Readable panes, no clipping or overlapping controls | Rendered cleanly across inbox, 4-message thread, and narrow width | **Pass** |
| Real keyboard & toolbar rich formatting (`Cmd-B`, `Cmd-I`, `Cmd-U`, `Aa Format`, multiline) | Bold, bold-italic, italic, underline, multiline paragraphs and floating Format bar render distinctly | `Line 1 **Bold** ***Both*** *Italic* Underline` + `Second paragraph.` visually verified in compose editor with bottom `Aa Format` bar (`B/I/U/S/AA/lists/link`) | **Pass** |
| Draft save to Drafts folder (`Cmd-S` + `Cmd-W`) | Draft appears in Drafts list with subject, recipient, and multiline body | `RoundTrip 279 Test` saved to Drafts and visible with both paragraphs | **Pass** |
| Forced crash (`SIGKILL`) + relaunch on in-memory mock | Fail-closed refused recovery (since in-memory mock store resets across process exit), leaving app healthy | Clean relaunch with no hang, no crash, and recovery pointer cleared cleanly | **Pass** (refused-recovery path; persistent restart boundary verified in hosted tests) |

## 3. Explicitly Open (Pending `--isolated-mock-content-qa` Pass)

Strict `--isolated-mock` intentionally strips `com.apple.security.network.client` and `com.apple.security.files.user-selected.read-only`, so WebKit rich HTML rendering (`HTMLBodyWebView`) falls back to plain text (`Showing plain text because the formatted message couldn't load.`) and file-picker attachment access is denied at the OS sandbox layer. The following checks require `--isolated-mock-content-qa` (ADR-0092) and remain open until executed on that build:

- WebKit rich HTML rendering in Detail, Thread, and Compose HTML Preview (with no plain-text fallback), plus reader typography matrix across all 4 font families (`system`, `serif`, `rounded`, `monospaced`), 3 sizes (`small`, `medium`, `large`), and rich rendering on/off.
- App-level remote-content blocking verification with WebKit networking enabled (`Porkbun Support Dept.` remote-images fixture).
- File-picker attachment cancel, attach, remove without resurrection, and re-add.
- Interactive macOS Draft reopen (`Drafts` row activation) → immediate paint → no-edit Save → reopen → edit + Save → reopen → mock Send → Undo Send expiry → Sent once & Drafts cleared.
- Interactive Compose Light → Dark → Light Editor Appearance toggle and signature switch/removal check in native UI.
- Native UI exercise of unsupported quote/list/block and foreign/CID/unsafe attachment refusal alerts.
