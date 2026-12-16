# Brev

Modern, open-source mail client for macOS and iOS.
Local-first, standards-friendly, and free of telemetry.

**Status:** Early release (`v0.3.0`). Active development toward v1.

## Screenshots

### macOS

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/macos-mail-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/macos-mail-light.png">
  <img alt="Brev for macOS — three-column mail window with message reader" src="docs/screenshots/macos-mail-light.png">
</picture>

### iOS

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-inbox-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/ios-inbox-light.png">
  <img alt="Brev for iOS — inbox message list" src="docs/screenshots/ios-inbox-light.png" width="320">
</picture>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-reader-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/ios-reader-light.png">
  <img alt="Brev for iOS — message reader" src="docs/screenshots/ios-reader-light.png" width="320">
</picture>

## What this is

Brev is an open-source mail client for macOS and iOS. The current
app is built as a standalone Brev-owned product for both platforms,
with:

- A real Mac app (not iPad-on-Mac via Catalyst): three-column layout,
  menu bar, keyboard shortcuts, hover states, translucent sidebar.
- An iOS app rebuilt with modern SwiftUI.
- 45 built-in themes (Nord, Nordic, Gruvbox, Solarized,
  Catppuccin, Tokyo Night, Rosé Pine, Brev's own Paper / Forest /
  Slate, Basalt Shore, Carbon Night, and a developer-tool theme pack), plus user themes via JSON.
- Sender avatars with a cascading resolution chain: Contacts →
  Gravatar → BIMI → favicon → generated initials.
- Zero telemetry. No analytics, no crash reporting. Verifiable.
- MIT licensed.

## What this is not

- **Not finished.** v1 ships when Henrik can use it as a daily
  driver on both platforms for 30 days.
- **Not release-proven across providers yet.** The launch backend is
  standards-first IMAP/SMTP with built-in profiles, autodiscovery,
  manual setup, and OAuth/XOAUTH2 where provider credentials are
  configured. Real-provider QA is still in progress before v1.
- **Not a system-calendar replacement.** Brev browses and edits
  calendar, contact, and task data on connected Google and DAV
  sources. Device calendars are not browsable inside Brev; the
  one-off "create event from message" handoff to the system calendar
  stays the only EventKit path.
- **Not an AI product.** The optional AI Writer exists but is off by
  default and limited to compose assistance.

## Features

Brev is in active development toward v1 (current release: `v0.3.0`). The list below reflects what's actually wired up
in the current `main`. Things marked _partial_ work in the common
path but still have known gaps tracked on the GitHub project board.
Anything not listed is roadmap, not release-blocker.

### Platforms

- macOS app, AppKit-anchored: three-column layout, native menu bar
  and `NSToolbar`, keyboard shortcuts on every common action, hover
  states, translucent sidebar, drag-and-drop, Quick Look on
  attachments.
- iOS app, modern SwiftUI: phone and iPad layouts, compact-width
  reading pane stacked below the message list, iOS alternate app
  icons.
- Shared `BrevDesign` package (cards, toasts/snackbars, tooltips,
  skeletons, inline status banners) used by both targets.

### Mail — read, organize, compose

- Folder sidebar with capability-gated right-click actions: create
  subfolder, rename, delete, empty trash/junk, refresh. Right-click a
  folder on Mac or touch and hold it on iPhone or iPad and choose
  **Customize Folder**. Pick an icon, a color or both. Each choice flows
  to subfolders independently. Choose **Use parent** to restore inheritance
  or **Use default** to go back to the standard appearance. Choices stay
  on this device.
- In **Settings → Notifications → Alert tone**, choose System Default,
  Chime, Ripple or Tap for new mail. Use **Test notification** to hear it
  when notifications and sounds are allowed. The tone stays on this device.
  Muting an account or using quiet hours still silences incoming mail.
- Smart Views with all/any conditions for sender, recipients, subject/preview,
  date, message status, mailbox, and folder. Searches use cached mail from the
  active profile; Sent and Trash inclusion is explicit. Manage visibility and
  mixed built-in/custom display order in Settings > Smart Views or the sidebar.
- Message list with: thread grouping, inline thread expansion,
  Outlook-style date sections (Today / Yesterday / Last week / …),
  pinned section, quick-filter chips (Unread, Flagged, …),
  per-folder stats footer (Compact / Detailed).
- Per-row swipe actions, context menus, and bulk actions for
  read/unread, flag/unflag, archive, move, delete, with single-flight
  guards across every entry point (toolbar, menu, swipe, drag).
- Mailbox search on a 250 ms debounce, with progressive IMAP and Gmail results in folder
  and unified lists. Shared status shows cached coverage, server completion,
  partial failures and retry; the open reader stays stable while pages arrive.
- Reading pane: lazy body load, automatic mark-as-read, attachment
  preview via Quick Look, RSVP banner for calendar invites,
  Previous / Next message keyboard navigation (`⌘↑` / `⌘↓`).
- Sandboxed `WKWebView` HTML renderer with JavaScript disabled,
  `WKContentRuleList`-blocked subresources by default, and an
  explicit "load remote images" override per message or per
  sender/domain.
- Threaded conversation view (Gmail / Apple Mail style) for backends
  that advertise `serverSideThreading`. Newest message auto-expands;
  HTML bodies render through the shared safe-body pipeline. ADR-0074's cross-folder
  conversation foundation includes source-owned domain models, indexed Gmail
  cache lookup and an IMAP reply-identifier cache index. References ingestion,
  reader integration and consented remote discovery remain pending.
- Compose suggests addresses in To, Cc and Bcc after two characters. Search
  synced Google and CardDAV contacts, optional read-only Apple Contacts, and
  recent senders and recipients from the sending account. Remove individual
  addresses or clear history in Settings → Compose.
- Attach files, reply, reply all or forward with a choice of quote placement.
  Pick a signature per account, including “No signature”. Save or discard
  drafts, preview AI changes before applying them, and send once even if
  you tap twice.
- Drag-and-drop messages onto sidebar folders.
- Gmail Send Later keeps a durable local queue with frozen message content.
  Outbox shows schedules for the selected account and supports time changes,
  cancellation and explicit retry after uncertain delivery. Brev must be running
  and connected to send; interrupted attempts require review rather than automatic
  resend. Choosing a date during draft autosave does not submit a schedule.

### Calendar invites

- `BrevCalendar` ICS parser (RFC 5545 line-unfolding, escaped text,
  UTC / floating / all-day, ORGANIZER / ATTENDEE parsing) — used as
  the local invite parser for standards-based mail backends.
- Inline invite banner in the reading pane (summary, start–end,
  location, organizer) with single-flight Accept / Maybe / Decline
  buttons gated on `serverSideCalendarReply`.

### Calendar, Contacts, and Tasks

- On Mac, switch between Mail, Calendar, Contacts and Tasks at the
  bottom left of the window, even with the sidebar hidden. Hover over
  an icon to see its name. The Window menu also opens each service in a
  separate window. On iPhone and iPad, the same four buttons sit below the
  current view or along the side in wide landscape layouts. On a flat
  iPhone Duo in portrait, tap the sidebar button to reveal the list over
  the reader. Choose a row or tap outside the list to return to the reader.
  A bent Duo keeps each pane on its own side of the hinge.
- After adding a mail account, choose Mail only or connect individual
  services with Google or a compatible DAV server. Each new connection
  syncs immediately and follows the mail fetch schedule. Existing choices
  stay in place. Open Calendar, Contacts & Tasks in Settings (under Accounts on Mac) and turn on
  Background sync for an older paused source. New connections offer editing
  by default. You can choose read-only access instead. To enable editing
  later, choose **Edit** on an event, contact or task and confirm access
  for that service. Google may ask you to authorize the change. Server
  restrictions still apply.
- Search Settings for **24h** and open **Time format** to choose a
  24-hour or 12-hour calendar clock. **System** follows your device.
  This changes how Brev displays times on this device. Event times and
  time zones stay the same.
- Events: agenda/day/week/month browsing, event detail with attendee state,
  and create/edit/delete for a single occurrence, this and future
  occurrences, or the whole series.
- Contacts: people browsing with names, addresses, organizations, and
  groups; create/edit/delete with group memberships on CardDAV books
  and Google groups. New contact groups cannot be created from Brev,
  and duplicate contacts are not merged.
- Tasks: task lists grouped by collection with completion state, plus
  create, complete, edit, and delete. Brev queues offline changes to
  events, contacts and tasks and retries when the connection returns.

### Avatars

- Cascading resolution chain: Contacts → in-memory cache → Gravatar
  → BIMI → favicon → generated initials with the active theme
  palette.
- Every external lookup is gated by an opt-in privacy toggle, and
  toggling any source re-resolves visible avatars immediately.
- BIMI SVG payloads that embed remote image or style references are
  rejected before render so an opt-in logo fetch can't trigger
  hidden follow-up loads.

Desktop mailbox navigation puts editable Favourites above collapsible accounts,
using the same shortcut model as iPhone with compact, keyboard-navigable rows.

### Theming & appearance

- 45 built-in themes (11 light, 34 dark) including Nord, Nordic, Gruvbox Light/Dark, Solarized
  Light/Dark, Catppuccin Latte/Mocha, Tokyo Night, Rosé Pine, Brev
  Mono Light / Mono Grey / Mono Dark / Paper / Forest / Slate, plus the developer-tool and
  terminal-classic packs (One Dark Pro, Tomorrow Day/Night,
  Synthwave Dusk, Cobalt Night, Amber Terminal, Basalt Shore, Carbon Night and others).
- Light/dark pairing modes: follow system, always light, always
  dark — with independent light and dark theme choices.
- New installations follow the system with Paper in light mode and Graphite
  in dark mode. Carbon, Obsidian, Ash and Plum offer four more dark options.
  Carbon Night and Brev Paper remain separate choices.
- In Settings → Appearance, open either theme to search the collection,
  compare both panes and reset either slot. Apply saves both choices.
  Choose the theme accent, the system accent, Stone, Sand, Clay, Iris,
  Sage or a custom color. Switching to a preset preserves your custom color.
- User themes via JSON files in `themes/`.
- Desktop window transparency: Off, Sidebars only, or Full windows.
  Sidebars only affects Mail and Settings sidebars; Full windows also covers
  reading panes, compose windows and separately opened messages.
- Independent sidebar/window background opacity, labelled from More transparent
  to Fully opaque, with a live schematic preview. Advanced controls hold the
  material style and unified title bar; Reduce Transparency keeps surfaces solid.
- A paper-plane app icon that follows light and dark mode on macOS and iOS
  (artwork in [`assets/app-icon/`](assets/app-icon/README.md)).

### AI Writer (opt-in)

- `AIBackend` protocol with eight shortcut actions (shorten,
  expand, formal, casual, …) plus subject suggestions and reply
  drafting.
- `ProviderHostedAIBackend` is the provider-hosted implementation,
  resolved per active mailbox when the signed-in provider supports it.
- Off by default. Consent gate, per-action transparency label,
  selection-aware rewriting, composer-local preview panel with
  replace/insert/copy/retry/cancel before any draft mutation.
- User-controlled AI providers are configured in Settings: direct
  OpenAI-compatible, Ollama/local, and custom endpoints with Keychain-only
  API-key storage, a default provider, and explicit per-account overrides.
  Brev never proxies prompts, sells credits, or selects a different provider
  on the user's behalf.

### Privacy

- Zero telemetry. Matomo, Sentry, Firebase, Mixpanel, and Amplitude are
  banned imports.
- Privacy invariants verified by `scripts/privacy-audit.sh`; every external
  lookup (Gravatar, BIMI, favicon, Contacts) is documented in `PRIVACY.md` and
  [docs/design/privacy-and-security.md](docs/design/privacy-and-security.md).
- Optional cross-device preference sync through your own iCloud
  Key-Value Storage (snoozes, VIPs, inbox category choices, pinned
  messages, signatures, templates, and similar small preferences —
  never mail, accounts, or passwords). Off by default; Settings →
  Sync & Storage → Preferences.
- HTML remote-content detection covers `src` / `srcset` / `poster`
  / `background` / stylesheet URLs (quoted and unquoted) and the
  non-rich fallback skips attributed-HTML import for remote-asset
  messages unless the user explicitly allows.

### Settings

- Native macOS Settings window, iOS Settings screen, and an
  in-window settings sheet on macOS, all driven by a shared typed
  persistence boundary.
- Eight task categories: Accounts & Connections, Appearance, Mailboxes &
  Reading, Writing, Notifications, Rules & Organisation, Privacy & Security,
  and Sync & Storage; About & Updates sits separately below them. Desktop
  uses a compact sidebar with subpage tabs; iPhone uses grouped push navigation.
- Writing brings Compose, Signature, Templates, and AI Writer together, with
  Send safety before expandable recipient history. Privacy owns remote-content
  and sender-image consent; Reading owns browser choice; Sync & Storage owns
  iCloud preference sync. Search opens the relevant control and subpage.
- Section availability is gated by an explicit feature-flag model
  so roadmap-only panels stay hidden by default.

### Multi-account & multi-mailbox

- Multiple connected mailboxes in the sidebar header switcher,
  unified inbox across sources with source-scoped backend
  operations, source-aware paged loading, partial source-load
  warnings, safe source-scoped drag/drop, and ordered local
  Profiles that filter visible mailboxes without disconnecting
  accounts.
- Mailbox switching is single-flight across sidebar, in-window
  Settings, and root paths; pending sign-out and pending mailbox
  states are surfaced inline.

### Backends today

- `IMAPSMTPBackend` (macOS and iOS): standards-first IMAP receive/sync
  and SMTP send, with provider profiles, RFC 6186 DNS SRV probing,
  provider-local autoconfig, manual setup, Keychain-backed credentials,
  OAuth/XOAUTH2 where configured, server-side search, local cache/index
  repair, offline mutation recovery, IDLE/polling refresh, draft
  persistence, attachment handling, and capability-driven settings.
- `GmailAPIBackend` (macOS and iOS): Gmail-native message and thread identity,
  labels, history synchronization, search, drafts, send-as identities, and
  provider errors behind the same `MailBackend` interface.
- `JMAPBackend` (`BrevJMAP`, macOS and iOS): native RFC 8620 / RFC 8621 JMAP
  adapter for Fastmail, Stalwart, Cyrus, and other standards-compliant JMAP
  servers, with HTTPS session discovery (`/.well-known/jmap` or explicit
  session URL), Keychain-backed Bearer/API token or OAuth 2.0 auth, batched
  queries and server search, delta sync (`Mailbox/changes` + `Email/changes`),
  `EventSource` SSE updates, drafts/attachments/sending, and opt-in WebPush
  delivery bridge support.
- `MockBackend`: two preview mailboxes with distinct folder/message
  stores, mailbox-change events, draft persistence with attachment
  bytes, demo calendar invite, useful Trash/Sent semantics. App demo and
  isolated Mock sessions also persist explicitly scheduled sends locally.
  Used by `BREV_USE_MOCK=1` on both platforms.

### Distribution & updates

- Direct download macOS builds ship an in-app Updates surface with
  Sparkle 2 integration, stable/beta appcasts, manual update
  checks, release-machine public-key injection, and a release
  preflight script.

### Developer experience

- Tuist + SPM project generation, `mise`-pinned toolchain,
  custom SwiftLint rules enforcing Brev's theme and privacy invariants,
  and automated privacy audit checks.
- Snapshot tests for every BrevDesign primitive and BrevMail
  surface across every built-in theme; Swift Testing for behavior;
  `scripts/desktop-smoke-mock.sh` and `scripts/privacy-audit.sh`
  for working-app validation without OAuth.
- `script/build_and_run.sh` with `--mock` / `--live` / `--verify` /
  `--logs` / `--telemetry` / `--debug` / `--setup-env` /
  `--preflight` / `--print-config` for fast desktop iteration. Normal runs
  produce an isolated `Brev Test (YYYY-MM-DD).app`; only explicit
  `--release-main --live` from clean current main can replace `Brev.app`.

## Roadmap

The roadmap is governed by Brev's living design documents in
[docs/design/README.md](docs/design/README.md) (starting with
[architecture.md](docs/design/architecture.md) and
[providers.md](docs/design/providers.md)).
The lists below are the user-facing shape of those designs, not
commitments to dates.

### Toward v1 release

v1 ships when Henrik can use Brev as a daily driver on macOS and
iOS for 30 days each without falling back to another client.
The current focus is closing the remaining gaps:

- Real-provider QA under realistic mailbox volumes, including Gmail API,
  Gmail IMAP fallback, Fastmail/profile autodiscovery, and generic IMAP/SMTP.
- Full-mail download/indexing, server-side search, and local storage
  visibility QA with redacted live-provider evidence.
- Real-device QA on iOS (compact reading pane and
  local/background notifications) — currently driven by snapshot and unit
  coverage.
- macOS notarization, Sparkle release-machine hardening, and the
  first signed beta (`docs/release.md`).
- App Store submission for iOS; macOS App Store is a v1.1 concern.

See `docs/github/issue-drafts.md` for the working list.

### Provider support status

Current:

- Standards-first IMAP/SMTP account setup with built-in provider
  profiles, DNS SRV probing, provider-local autoconfig, manual setup,
  Keychain-backed credentials, STARTTLS/implicit TLS, IMAP IDLE, SMTP
  send, and capability-driven UI.
- OAuth/XOAUTH2 for Gmail and Microsoft accounts when the app build is
  generated with the required provider client IDs.
- Microsoft 365 and Exchange Online use Microsoft Graph by default, with
  OAuth over IMAP/SMTP as an explicit fallback.
- Native Gmail API support alongside the standards-first IMAP/SMTP path.
- Native JMAP support (`BrevJMAP`) for Fastmail, Stalwart, Cyrus, and other
  standards-compliant JMAP servers.

Live-QA pending before v1:

- End-to-end onboarding for Gmail, Fastmail, and generic IMAP/SMTP accounts.
- Server-side search, Download all mail / local index rebuild, storage
  accounting, retention, reset, and restart/offline behavior against
  real or disposable provider accounts.

Future/deferred:

- On-premises Exchange via EWS and enterprise/admin policy controls.
- Calendar/contact result groups inside mail search, Meet creation,
  Drive picking, and Notes.
- Contact-group creation and duplicate merging across sources.

### v3+ — recorded, not architected

These appear in ADR-0028 so v1 and v2 decisions don't foreclose
them. They are not committed.

- Privacy-proxy infrastructure on `brevmail.eu` so optional
  avatar / favicon / BIMI lookups go through Brev instead of
  directly to third parties.
- End-to-end-encrypted backend for cross-device settings sync, if
  it ever becomes desirable.
- Read-side AI features (summarize, triage) gated on local-LLM-only
  paths and separate consent.

### Calendar and Contacts status

Calendar, Contacts, and Tasks browsing and authoring ship under
[docs/design/calendar-contacts-tasks.md](docs/design/calendar-contacts-tasks.md)
for connected Google and DAV sources; availability still depends on the source
reporting write capability, and the roadmap slices that remain open are listed
under Future/deferred above.

### Permanent non-goals

- Windows or Linux ports.
- Brev-operated cloud mail proxies or hosted AI proxies.
- Telemetry of any kind, even "anonymous" or "crash-only".

## Architecture

See [docs/design/README.md](docs/design/README.md) for Brev's living design
documents. Start with:

- [Architecture & Module Boundaries](docs/design/architecture.md)
- [Privacy & Security](docs/design/privacy-and-security.md)
- [Mail Sync, Storage & Offline Engine](docs/design/mail-sync-and-storage.md)
- [Mail Providers & Authentication](docs/design/providers.md)

## Building

Brev builds with Xcode 16.2+ on Apple Silicon Macs. Tool versions are
pinned via [mise](https://mise.jdx.dev/).

```sh
# One-time setup
mise trust .mise.toml              # allows mise to read the repo-pinned tools
mise install                       # installs pinned tuist / swiftlint / swiftformat / swiftgen
scripts/install-hooks.sh           # installs the pre-commit lint hook

# Generate workspace
scripts/prepare-xcode-workspace.sh # resolves deps, overlays, and generates Brev.xcworkspace

open Brev.xcworkspace
```

Direct builds without Xcode:

```sh
scripts/prepare-xcode-workspace.sh

xcodebuild -workspace Brev.xcworkspace -scheme BrevIOS \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -skipMacroValidation build

xcodebuild -workspace Brev.xcworkspace -scheme BrevMacOS \
  -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -skipMacroValidation build
```

Run the prepare script again after changing Tuist manifests, package
dependencies, or generated project files. Direct Xcode and
XcodeBuildMCP builds need the generated `Tuist/.build/tuist-derived`
module maps; if those are stale or missing, builds can fail with
missing module map errors and then a cascade of unresolved package
modules.

Google Calendar, Contacts, Tasks, and Drive setup is documented in
[Google integration configuration](docs/qa/google-integration-setup.md).

### Running the macOS app locally

The Codex app Run action is wired to:

```sh
./script/build_and_run.sh
```

That script builds `BrevMacOS`, stops any previously running copy,
and launches the fresh app. It defaults to `BREV_USE_MOCK=1` so the
desktop UI opens against `MockBackend` without needing network or
OAuth configuration.

Debug builds launched in live mode also show a "Use demo mailbox"
button on the login screen. It opens the same local `MockBackend`
without making a network call, which is useful when you want to test
the real login screen or settings flow without provider accounts.

Live mode uses the standards-first IMAP/SMTP account setup path.
Server settings and credentials are entered in the app. Gmail and
Microsoft sign-in require the corresponding client IDs in `.env.local`
(see `.env.example`). Manual IMAP/SMTP setup remains available.

You can ask the run script to create an ignored `.env.local`
placeholder and then run:

```sh
./script/build_and_run.sh --setup-env
./script/build_and_run.sh --preflight --live
./script/build_and_run.sh --print-config --live
./script/build_and_run.sh --live
```

`.env.local` is ignored by git and is loaded by the run script before
launching the app. The file is parsed as simple dotenv-style
`KEY=VALUE` assignments, not as a shell script, and only the
run-script keys shown in `.env.example` are imported. The run script passes
the current platform OAuth values as explicit Xcode build settings, so a
stale tracked/generated project cannot retain an old client ID. Direct
Xcode or `xcodebuild` builds still need
`scripts/prepare-xcode-workspace.sh` after changing OAuth values so Tuist
regenerates the target settings. Google native OAuth
uses separate native clients for macOS/Desktop and iOS, both protected by
PKCE and state validation. macOS uses a Google Desktop client, its generated
non-confidential client credential, and an ephemeral
`http://127.0.0.1:<port>/oauth2redirect` listener; its configured redirect base
and callback scheme default to `http://127.0.0.1` and `http`. The generated
Desktop value is required by Google's token endpoint and may be recoverable
from the app bundle, so it is never treated as proof of app identity, committed,
or printed. Brev uses `ASWebAuthenticationSession` for the system web session.
On macOS, the session asks the user's default browser to handle sign-in and
falls back to Safari when needed. On iOS, Brev uses the configured callback
scheme and redirect URI when present; otherwise it passes Google's
reversed-client-ID scheme to the session and derives
`<reversed-client-ID>:/oauth2redirect`. iOS does not receive the Desktop
credential. The non-ephemeral session may reuse system
browser cookies for SSO, but Brev cannot access those cookies. Cancelling stops
the web session on both platforms and also stops the loopback listener on
macOS. `scripts/check-imap-oauth-setup.sh`
fails fast when the credential, scheme, exact callback, or effective plist keys
are inconsistent. Microsoft OAuth continues to use `brev://oauth`.

The script also supports:

```sh
./script/build_and_run.sh --mock
./script/build_and_run.sh --isolated-mock
./script/build_and_run.sh --isolated-mock --build-only
./script/build_and_run.sh --live
./script/build_and_run.sh --preflight
./script/build_and_run.sh --verify
./script/build_and_run.sh --logs
./script/build_and_run.sh --telemetry
./script/build_and_run.sh --debug
./script/build_and_run.sh --setup-env
./script/build_and_run.sh --help
```

For native UI validation without existing account data, use `--isolated-mock`
(ADR-0091). Each invocation creates a UUID sandbox identity and a private build
directory, keeping the dated `Brev Test (YYYY-MM-DD).app` name. It never installs
into Applications, opens production App Groups, or constructs live account
connectors. The sandbox has no network, Contacts, Calendar or iCloud permissions;
embedded widgets and shared attachment handoff are disabled. Local environment
files and OAuth build values are ignored. Ordinary `--mock` is **not** this
isolation guarantee.

Only with explicit approval for body/attachment QA, select
`--isolated-mock-content-qa` instead (ADR-0092). It retains every UUID/mock/data
guard, but adds network-client and user-selected-file read-only permissions.
This profile no longer has an OS-level outbound-network block. Remote message
content remains blocked by default; use generated picker fixtures only, never
live accounts or personal files. The strict flag and release signing are unchanged.

Use `--build-only` to verify the generated bundle and empty sandbox location
before launching it explicitly. The command prints that build's exact identity
and artifact path. Relaunch the same generated bundle to retain its isolated
settings; a new script invocation creates a new profile. The bundle always starts mock-only,
even if the surrounding environment requests live mode. Do not redirect HOME:
startup checks its real sandbox home and signed entitlements before SwiftUI
initializes. Retained build products and sandbox data must be cleaned up only
by their generated identity, never by a production path. This profile cannot
validate account setup, storage migration, widgets, sharing or provider sync.

After every `tuist install` (or when package dependencies change), run
`scripts/prepare-xcode-workspace.sh` before direct `xcodebuild` or
XcodeBuildMCP builds from a fresh checkout.

## Linting

```sh
scripts/lint.sh        # CI-equivalent: swiftformat --lint + swiftlint --strict
scripts/format.sh      # apply swiftformat fixes
```

Custom lint rules enforce the invariants in
[architecture.md](docs/design/architecture.md) and
[privacy-and-security.md](docs/design/privacy-and-security.md) — see
[platform-release-and-qa.md](docs/design/platform-release-and-qa.md) for the
full list.

## Localization

Brev uses Xcode String Catalogs (`.xcstrings`) for user-visible text.
Both app targets set `SWIFT_EMIT_LOC_STRINGS = YES`, so building in
Xcode extracts new strings into the target's `Localizable.xcstrings`
(and `InfoPlist.xcstrings` for `Info.plist` values) automatically —
no separate extraction step to run.

- **App targets** (`apps/macOS`, `apps/iOS`,
  `apps/iOS/BrevShareExtension`): use `String(localized: "...")` for
  non-SwiftUI strings (`NSAlert`, `NSSavePanel`/`NSOpenPanel`,
  `UILabel.text`) and plain `Text("...")` for SwiftUI — both resolve
  against the main app bundle, so no `bundle:` argument is needed.
- **SPM packages**: use `Text("...", bundle: .module)` for SwiftUI and
  `String(localized: "...", bundle: .module)` for everything else
  (`LocalizedError.errorDescription`, `.accessibilityLabel`,
  disclosure copy). Omitting `bundle: .module` in a package silently
  falls back to resolving against the host app's bundle instead of the
  package's own catalog. Each localized package carries
  `Sources/<Package>/Resources/Localizable.xcstrings` and declares
  `resources: [.process("Resources")]` on its target in
  `Package.swift`.
- Protocol strings, log lines, storage keys, identifiers, and wire
  formats (MIME, ICS, CalDAV XML) are never wrapped — only
  user-visible text is localized.

See [design-system-and-ui.md](docs/design/design-system-and-ui.md) for the
full localization contract.

**Adding a language:** open the relevant `.xcstrings` file in Xcode
and add the locale there — Xcode manages per-string translation state
in the same file, no new file to create per language.

## Snapshot tests

`packages/BrevDesign/Tests/BrevDesignTests/` covers the design
primitives with [`swift-snapshot-testing`](https://github.com/pointfreeco/swift-snapshot-testing).
UIKit snapshots run on iOS and AppKit snapshots run on macOS; references live
next to the test file under `__Snapshots__/`.

```sh
# Run the required iOS snapshot lane. The helper selects the newest installed
# runtime/device; CI pins the pair below while refreshing the supported
# baseline.
BREV_IOS_RUNTIME=27.0 BREV_IOS_DEVICE="iPhone 17 Pro" \
  scripts/check-ios-snapshot-baselines.sh
BREV_IOS_RUNTIME=27.0 BREV_IOS_DEVICE="iPhone 17 Pro" \
  xcodebuild test -scheme BrevMail \
  -destination "$(scripts/ios-simulator-destination.sh)" \
  -testLanguage en -testRegion en_US \
  '-only-testing:BrevMailTests/BrevMailRootViewSnapshotTests/rootViewWideLayout()' \
  '-only-testing:BrevMailTests/MessageDetailViewSnapshotTests/bodyLoadErrorState()'

# macOS-only AppKit snapshot suites run against a macOS destination; they are
# compiled out of the iOS package test bundle.
xcodebuild test -scheme BrevMail \
  -destination 'platform=macOS,arch=arm64' \
  -testLanguage en -testRegion en_US \
  -only-testing:BrevMailTests/FolderSidebarSnapshotTests \
  -only-testing:BrevMailTests/MailContextColumnSnapshotTests \
  -only-testing:BrevMailTests/MailRootStatusRailSnapshotTests \
  -only-testing:BrevMailTests/MessageListRowSnapshotTests \
  -only-testing:BrevMailTests/ThreadInlineChildRowSnapshotTests

# Re-record only after reviewing a visual diff and confirming the change is
# platform rasterization drift, not changed copy/layout/state. See
# `docs/qa/ios-snapshot-baselines.md` for the required/deferred suite policy.
TEST_RUNNER_RECORD_SNAPSHOTS=YES xcodebuild test ...
```

Commit the regenerated PNGs alongside the change that produced
them, and mention the visual delta in the PR description.

## Contributing

Focused bug fixes, accessibility improvements, tests, and documentation are
welcome. Read [`CONTRIBUTING.md`](CONTRIBUTING.md) before opening a pull request.

If you're an AI agent (Claude Code, Codex CLI, etc.) working in
this repo, read [`AGENTS.md`](AGENTS.md) first.

## License

MIT. See [`NOTICE`](NOTICE) and [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md)
for bundled third-party notices.

## Privacy

Brev collects no data. See [`PRIVACY.md`](PRIVACY.md) for the
specifics.

## Author

Henrik Øgård — [`@henrikogaard`](https://github.com/henrikogaard)
