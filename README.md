<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/app-icon/dark/full_masked.png">
    <img src="assets/app-icon/light/full_masked.png" alt="" width="84" height="84">
  </picture>
</p>

<h1 align="center">Brev</h1>

<p align="center"><strong>Mail, Calendar, Contacts and Tasks for Mac, iPhone and iPad.</strong></p>

<p align="center">
  <a href="https://github.com/henrikogaard/brev/releases/tag/nightly">Mac nightly</a> ·
  <a href="#building">Build from source</a> ·
  <a href="docs/screenshots/README.md">Screenshots</a> ·
  <a href="PRIVACY.md">Privacy</a> ·
  <a href="LICENSE">MIT license</a>
</p>

Brev is a native, open-source mail client. Search across accounts, reply to one
message in a long conversation, then check your week without leaving the window.
Brev connects directly to your mail provider, keeps a local cache and collects
no telemetry.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/macos-mail-dark.png">
  <img src="docs/screenshots/macos-mail-light.png" alt="Brev on Mac with folders, a threaded inbox and a conversation about a weekend in Hemsedal">
</picture>

**Early release · 0.3.0** · macOS 14+ · iOS and iPadOS 17+

The [Mac nightly](https://github.com/henrikogaard/brev/releases/tag/nightly)
is a pre-release build. You can also [build both apps](#building) and explore
Brev with [sample mail](#running-the-macos-app-locally) before connecting an account.

## Connect your accounts

| Service | How it connects |
| --- | --- |
| Gmail | Native Gmail API for threads, labels and search, with IMAP/SMTP also available |
| Microsoft 365 and Exchange Online | Microsoft Graph or IMAP/SMTP with OAuth where available |
| Other mail providers | IMAP/SMTP with automatic discovery or manual setup, and JMAP for compatible servers such as Fastmail |
| Calendar, Contacts and Tasks | Connect Google services individually, or use CalDAV for events and tasks and CardDAV for contacts |

The last step of setup lists Calendar, Contacts and Tasks. Connect what you use
or choose **Continue with Mail Only**. Each new service syncs when you connect it. New connections offer editing by default where
the provider allows it. You can also choose read-only access.
See [provider setup](docs/design/providers.md) and [Google configuration](docs/qa/google-integration-setup.md).

## Screenshots

### From inbox to weekend plans

Expand a thread in the list and pick the message you want to answer.
Quick Reply follows that message. When you start a new conversation,
[recipient suggestions](docs/screenshots/ios-compose-light.png) include synced
contacts and recent correspondents. Open the full composer to format your reply,
preview an attachment or insert a photo in the text. Switch to Calendar to
check a date without leaving Brev.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-inbox-dark.png">
    <img src="docs/screenshots/ios-inbox-light.png" width="31%" alt="iPhone inbox with grouped conversations">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-reader-dark.png">
    <img src="docs/screenshots/ios-reader-light.png" width="31%" alt="A conversation and Quick Reply on iPhone">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ios-calendar-dark.png">
    <img src="docs/screenshots/ios-calendar-light.png" width="31%" alt="A day-by-day agenda with color-coded calendars on iPhone">
  </picture>
</p>

### See the week on a bigger screen

Choose Agenda, Day, Week or Month. In Settings, search for **24h** to give
Brev a 12-hour or 24-hour clock of its own. The time zone of each event stays
the same.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/macos-calendar-dark.png">
  <img src="docs/screenshots/macos-calendar-light.png" alt="A week on the Mac calendar with the Winter collection meeting selected and its notes open">
</picture>

On an unfolded iPhone Duo, [open the inbox over the reader](docs/screenshots/duo-drawer-light.png)
in portrait or [use two panes side by side](docs/screenshots/duo-mail-dark.png) in landscape.
On iPad, [read a thread beside the inbox](docs/screenshots/ipad-mail-dark.png) or
[see an event beside your agenda](docs/screenshots/ipad-calendar-light.png).
[Browse the gallery and download original PNGs](docs/screenshots/README.md).
All screenshots use fictional data.

## Make Brev yours

- **Organize mail.** Keep work and personal accounts in separate profiles or use
  All Inboxes. Pin favorites and create Smart Views for recurring searches.
- **Style your folders.** Right-click a folder on Mac or touch and hold it on
  iPhone or iPad. Choose **Customize Folder**. Subfolders inherit the icon and
  color independently, so a child can keep the family color and use its own icon.
- **Adjust the layout.** Choose from [45 themes](docs/screenshots/ios-picker-dark.png). Brev starts
  with Paper and Graphite. Preview an accent independently, then apply your
  choices. On Mac, adjust window transparency and text density too.
- **Choose a sound.** Go to **Settings → Notifications → Sound** and try
  [Chime](apps/Shared/Sounds/BrevChime.wav), [Ripple](apps/Shared/Sounds/BrevRipple.wav)
  or [Tap](apps/Shared/Sounds/BrevTap.wav). The system sound remains the default.
- **Control what leaves your device.** Remote images are blocked by default.
  External avatar lookups, AI features and iCloud preference sync are optional.
  [Read the privacy policy](PRIVACY.md) for details.

<details>
<summary><strong>Feature details and provider support</strong></summary>

### Platforms

- macOS app, AppKit-anchored: three-column layout, native menu bar
  and `NSToolbar`, keyboard shortcuts on every common action, hover
  states, translucent sidebar, drag-and-drop, Quick Look on
  attachments.
- iOS app, modern SwiftUI: a dedicated reader on narrow screens and split
  views on wider screens.
- Shared `BrevDesign` package (cards, toasts/snackbars, tooltips,
  skeletons, inline status banners) used by both targets.

### Mail — read, organize, compose

- Open **Mailboxes → Home** on iPhone or iPad to see who needs a reply, who
  you’re waiting on and what’s coming up today. Tap a conversation to read it.
  To start there each time, choose **… → Open Home at launch**. On Mac the
  same overview appears in the reader when no message is selected.
- **Ask Brev** can find attachments, summarize recent threads and help you
  follow up. Choose a question, edit it and press Send. Home works with AI off.

- On Mac, reorder Favorites above your accounts and navigate folders with the
  keyboard. On iPhone, tap Edit next to Favorites to change the list.
- Mailbox folders support creation, renaming and deletion where the provider
  allows it. Folder appearance and notification sound are device-local. Hear the
  sound you chose with **Send a Test**. Incoming mail respects quiet hours and account mute.
- Smart Views with all/any conditions for sender, recipients, subject/preview,
  date, message status, mailbox, and folder. Searches use cached mail from the
  active profile; Sent and Trash inclusion is explicit. Manage visibility and
  mixed built-in/custom display order in Settings → Mailboxes → Smart Views or
  the sidebar.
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
  On iPhone and iPad, open a matching message while typing or tap a sender,
  From or Subject above the results to refine the search.
- Reading pane: lazy body load, automatic mark-as-read, attachment
  preview via Quick Look, a card for calendar invitations, and
  Previous / Next message keyboard navigation (`⌘↑` / `⌘↓`).
- Everything Brev has to say about a message, such as blocked images, a
  signature or a suspicious sender, stands above it in the same calm notices.
- Sandboxed `WKWebView` HTML renderer with JavaScript disabled,
  `WKContentRuleList`-blocked subresources by default. **Load Images**
  shows them for one message, and its menu for everything from a
  sender or a domain.
- Threaded conversations support inline expansion and per-message actions.
  Related messages across folders use the local cache first. You can choose
  whether to fetch more from the provider.
- Compose suggests addresses in To, Cc and Bcc after two characters. Search
  synced Google and CardDAV contacts, optional read-only Apple Contacts, and
  recent senders and recipients from the sending account. Remove individual
  addresses or clear history in Settings → Writing → Advanced.
- Attach files, reply, reply all or forward with a choice of quote placement.
  Pick a signature per account, including “No signature”. Save or discard
  drafts, preview AI changes before applying them, and send once even if
  you tap twice. AI Writer changes only what you wrote. Your signature and the
  quoted message stay as they are.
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
- A card above the message shows the date, the time, the place and the
  organizer, with single-flight Accept / Maybe / Decline buttons gated on
  `serverSideCalendarReply`. **Open in Calendar** goes to the event.

### Calendar, Contacts, and Tasks

- On Mac, switch between Mail, Calendar, Contacts and Tasks at the
  bottom left of the window, even with the sidebar hidden. Hover over
  an icon to see its name. The Window menu also opens each service in a
  separate window. On iPhone and iPad, the same four buttons sit below the
  current view or along the side in wide landscape layouts. On a flat
  iPhone Duo in portrait, tap the sidebar button to reveal the list over
  the reader. Choose a row or tap outside the list to return to the reader.
  A bent Duo keeps each pane on its own side of the hinge.
- After adding a mail account, continue with mail only or connect individual
  services with Google or a compatible DAV server. Each new connection
  syncs immediately and follows the mail fetch schedule. Existing choices
  stay in place. Calendar, Contacts and Tasks each have a page on the account
  in Settings → Accounts. Turn on **Sync automatically** there for an older
  paused source. New connections offer editing
  by default. You can choose read-only access instead. To enable editing
  later, choose **Edit** on an event, contact or task and confirm access
  for that service. Google may ask you to authorize the change. Server
  restrictions still apply.
- Search Settings for **24h** and open **Time format** to choose a
  24-hour or 12-hour clock for mail, events and tasks. **System** follows
  your device. This changes how Brev displays times on this device. Event
  times and time zones stay the same.
- On iPhone, tap the date at the top of Calendar to switch views. Swipe
  across Week to move by a day or tap the calendar icon beside the dates
  to see the whole week. In Month, tap the chevron beside the selected
  date to expand the schedule.
- Events: agenda/day/week/month browsing, event detail with attendee state,
  and create/edit/delete for a single occurrence, this and future
  occurrences, or the whole series.
- Contacts: people browsing with names, addresses, organizations, and
  groups; create/edit/delete with group memberships on CardDAV books
  and Google groups. New contact groups cannot be created from Brev,
  and duplicate contacts are not merged.
- Group tasks by due date or list. Create, edit, complete, reopen or delete a task.
  When offline, Brev queues supported changes to events, contacts and tasks
  for the next sync. [How offline writes work](docs/design/calendar-contacts-tasks.md#offline-pim-write-queue).

### Avatars

- Brev checks its avatar cache, then enabled sources in order (Contacts, BIMI,
  Gravatar and favicon). Initials use the current theme.
- Every external lookup is gated by an opt-in privacy toggle, and
  toggling any source re-resolves visible avatars immediately.
- BIMI SVG payloads that embed remote image or style references are
  rejected before render so an opt-in logo fetch can't trigger
  hidden follow-up loads.

### Theming & appearance

- 45 built-in themes (11 light, 34 dark) including Nord, Nordic, Gruvbox Light/Dark, Solarized
  Light/Dark, Catppuccin Latte/Mocha, Tokyo Night, Rosé Pine, Brev
  Mono Light / Mono Grey / Mono Dark / Paper / Forest / Slate, plus the developer-tool and
  terminal-classic packs (One Dark Pro, Tomorrow Day/Night,
  Synthwave Dusk, Cobalt Night, Amber Terminal, Basalt Shore, Carbon Night and others).
- Light/dark pairing modes: follow system, always light, always
  dark — with independent light and dark theme choices.
- New installations follow the system with Paper in light mode and Ash, a
  neutral gray, in dark mode. Graphite, Carbon, Obsidian and Plum offer four
  more dark options. A choice you have saved in Appearance stays when you update.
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

### Optional AI

- [AI features](docs/design/ai-and-agents.md) include writing assistance,
  conversation summaries and opt-in on-device triage. Availability depends on
  your device and selected provider.

- `AIBackend` protocol with eight shortcut actions (shorten,
  expand, formal, casual, …) plus subject suggestions and reply
  drafting.
- `ProviderHostedAIBackend` is the provider-hosted implementation,
  resolved per active mailbox when the signed-in provider supports it.
- Off by default. Consent gate, per-action transparency label,
  selection-aware rewriting, composer-local preview panel with
  replace/insert/copy/retry/cancel before any draft mutation.
- Choose one assistant in Settings → AI: Apple Intelligence, a downloaded
  model, Ollama or LM Studio, a provider with your own key, or an AI app that
  is already on your Mac. Keys are stored only in the Keychain. Leave out the
  accounts AI shouldn't read. Brev never proxies prompts, sells credits, or
  selects a different provider on your behalf.
- On Mac, Brev finds opencode, Claude Code, Codex, Mistral Vibe and other AI
  apps that support the Agent Client Protocol (ACP) and uses the sign-in they
  already have. Claude Code and Codex also need a connector. Brev shows its
  size and source and downloads it only when you say yes. A helper inside Brev
  starts the app while it is in use, and macOS keeps it out of the rest of
  your home folder.
  [How that works](docs/design/ai-and-agents.md#ai-apps-on-this-mac-brevagentkit-macos).

### Privacy controls

- Zero telemetry. Matomo, Sentry, Firebase, Mixpanel, and Amplitude are
  banned imports.
- Privacy invariants verified by `scripts/privacy-audit.sh`; every external
  lookup (Gravatar, BIMI, favicon, Contacts) is documented in `PRIVACY.md` and
  [docs/design/privacy-and-security.md](docs/design/privacy-and-security.md).
- Optional cross-device preference sync through your own iCloud
  Key-Value Storage (snoozes, VIPs, inbox category choices, pinned
  messages, signatures, templates, and similar small preferences —
  never mail, accounts, or passwords). Off by default; Settings →
  General → Same settings on all devices.
- HTML remote-content detection covers `src` / `srcset` / `poster`
  / `background` / stylesheet URLs (quoted and unquoted) and the
  non-rich fallback skips attributed-HTML import for remote-asset
  messages unless the user explicitly allows.

### Settings

- On Mac, Settings (`⌘,`) opens inside the mail window, with its pages where
  the mailboxes usually are. iPhone and iPad have the same pages in their own
  layout.
- Ten pages: Accounts, Appearance, Mailboxes, Writing, Notifications, Rules,
  AI, Privacy, Storage and General. Each starts with what most people change
  and keeps the rest one click further in.
- Everything about one account, such as its signature, auto-reply, folders and
  calendars, is on that account's page.
- Search finds every setting by its name or by other words for it, and opens
  the page at that row.

### Multi-account & multi-mailbox

- Multiple connected mailboxes in the sidebar header switcher,
  unified inbox across sources with source-scoped backend
  operations, source-aware paged loading, partial source-load
  warnings, safe source-scoped drag/drop, and ordered local
  Profiles that filter visible mailboxes without disconnecting
  accounts. On iOS, tap the Mailboxes title and choose **Manage Profiles…**.
  Then tap **New Profile…**, enter a name and select the mailboxes to include.
- Mailbox switching is single-flight across sidebar, Settings, and
  root paths; pending sign-out and pending mailbox states are
  surfaced inline.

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
- Microsoft Graph supports Microsoft 365 and Exchange Online mail,
  including server search, delta sync, attachments, drafts and sending. It is
  covered by automated tests but not yet tested against a live account.
- `JMAPBackend` (`BrevJMAP`, macOS and iOS): native RFC 8620 / RFC 8621 JMAP
  adapter for Fastmail, Stalwart, Cyrus, and other standards-compliant JMAP
  servers, with HTTPS session discovery (`/.well-known/jmap` or explicit
  session URL), Keychain-backed Bearer/API token or OAuth 2.0 auth, batched
  queries and server search, delta sync (`Mailbox/changes` + `Email/changes`),
  `EventSource` SSE updates, and drafts/attachments/sending. It is covered by
  automated tests but not yet tested against a live server.
- `MockBackend`: two preview mailboxes with distinct folder/message
  stores, mailbox-change events, draft persistence with attachment
  bytes, demo calendar invite, useful Trash/Sent semantics. App demo and
  isolated Mock sessions also persist explicitly scheduled sends locally.
  Used by `BREV_USE_MOCK=1` on both platforms.

### Distribution & updates

- Direct download macOS builds update themselves with Sparkle 2, from
  Stable and Nightly appcasts, with manual update checks, release-machine
  public-key injection, and a release preflight script.

### Developer experience

- Tuist + SPM project generation, `mise`-pinned toolchain,
  custom SwiftLint rules enforcing Brev's theme and privacy invariants,
  and automated privacy audit checks.
- Snapshot tests for shared components and mail views across themes,
  layouts and text sizes, Swift Testing for behavior;
  `scripts/desktop-smoke-mock.sh` and `scripts/privacy-audit.sh`
  for working-app validation without OAuth.
- `script/build_and_run.sh` with `--mock` / `--live` / `--verify` /
  `--logs` / `--telemetry` / `--debug` / `--setup-env` /
  `--preflight` / `--print-config` for fast desktop iteration. Normal runs
  produce a dated `Brev Test (YYYY-MM-DD).app`. Use `--isolated-mock` for
  a separate sandbox. Replacing `Brev.app` requires `--release-main --live`
  and a clean checkout of current main.

</details>

## Roadmap

Brev is in active development. Before v1, the goal is 30 days of daily use on
both Mac and iPhone without switching clients. Current priorities include
real-account testing, large mailbox performance, recovery of formatted drafts
and accessibility on physical devices.

See [open issues](https://github.com/henrikogaard/brev/issues), the
[provider overview](docs/design/providers.md) and the
[Calendar, Contacts and Tasks test matrix](docs/qa/pim-parity-matrix.md).

## Architecture

See [docs/design/README.md](docs/design/README.md) for Brev's living design
documents. Start with:

- [Architecture & Module Boundaries](docs/design/architecture.md)
- [Privacy & Security](docs/design/privacy-and-security.md)
- [Mail Sync, Storage & Offline Engine](docs/design/mail-sync-and-storage.md)
- [Mail Providers & Authentication](docs/design/providers.md)

## Building

Use Xcode on an Apple Silicon Mac. Brev pins the supporting tools with [mise](https://mise.jdx.dev/).

```sh
# One-time setup
mise trust .mise.toml              # allows mise to read the repo-pinned tools
mise install                       # installs pinned tuist / swiftlint / swiftformat / swiftgen
scripts/install-hooks.sh           # installs the pre-commit lint hook

# Generate workspace
scripts/prepare-xcode-workspace.sh # resolves deps, overlays, and generates Brev.xcworkspace

open Brev.xcworkspace
```

Build from the command line with Xcode installed.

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

Only with explicit approval for body, attachment or print preview QA, select
`--isolated-mock-content-qa` instead (ADR-0092). It retains every UUID/mock/data
guard and adds outbound network access, read-only access to files you select, and printing.
This profile no longer has an OS-level outbound-network block. Remote message
content remains blocked by default; use generated picker fixtures only, never
live accounts or personal files. Cancel the print dialog after inspecting the preview.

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

Brev collects no app telemetry. See [`PRIVACY.md`](PRIVACY.md) for details
on local storage, provider connections and optional services.

## Author

Henrik Øgård — [`@henrikogaard`](https://github.com/henrikogaard)

Brev is provided by Ogard Labs AS (Norwegian organisation number 938 990 948).
