# Privacy

[English policy](https://brevmail.eu/privacy) · [Personvern på norsk](https://brevmail.eu/privacy#no) · [Terms](https://brevmail.eu/terms) · [Vilkår](https://brevmail.eu/terms#no)

Brev connects directly to your mail provider. The app sends no mailbox
data or account credentials to Ogard Labs AS and contains no analytics or
crash reporting SDK. **If you test Brev through TestFlight**, Apple
automatically collects crash logs and usage information and shares them
with Ogard Labs AS. [How TestFlight works](#testflight-beta-testing)

If you email us or submit a GitHub issue, you choose what information
to share with us. Your mail provider, optional services you enable,
and the platform distributing Brev process data under their own policies.

Your settings and choices determine which services receive mail, selected settings or AI requests. These services may process information outside the EEA. Our [connected service disclosures](https://ogardlabs.no/legal/subprocessors/#brev) form part of this notice.

This document explains the data that *does* leave your device and
where it goes. On a fresh App Store install, Brev makes no external
requests until you start adding an account or use an optional feature. Direct-download macOS builds may check Brev's update
feed as often as you choose in Settings → General → Look for updates, using
Sparkle's signed appcast.
After account sign-in, Brev contacts your mail provider to sync mail.
Other app connections are opt-in unless noted below. Handoff, device
backups and account sync in other apps follow your system settings.

Brev Nightly is a separate pre-release app (`eu.brevmail.brev.nightly`)
built from `main` every night; it follows exactly the same privacy
posture as Stable — the only difference is which appcast feed it checks.

## What data leaves your device, by default

Brev uses these connections for account setup, mail and updates.
Apple handles [TestFlight beta diagnostics](#testflight-beta-testing) separately.

| Data | Where it goes | Why |
|---|---|---|
| Email domain, and sometimes full email address during account setup | Your mail provider's DNS and provider-local autoconfig hosts | To discover IMAP/SMTP (and, where advertised, ManageSieve) server settings after you choose to add an account |
| IMAP account credentials and mail requests | Your selected mail provider's IMAP server | To authenticate, list folders, sync, search, read, view or export original message source, copy, and manage mail after you add an account. If you opt an existing remote draft into a no-reply reminder and explicitly send it, Brev first updates that draft with the composed MIME using your account's existing authenticated IMAP draft-save request before SMTP submission so its canonical Message-ID matches the reminder; this adds no endpoint or background request |
| SMTP submission credentials and message payloads | Your selected mail provider's SMTP submission server | To send mail after you add an account |
| Google OAuth token and Gmail mail requests | `gmail.googleapis.com` | For a Gmail API account: to load Gmail labels, messages, threads, bodies, raw source and attachments; run Gmail search; synchronize mailbox history; find, check and save drafts; apply label/read/star/archive/trash actions; create, rename and delete labels; permanently delete everything in Trash or Spam when you choose Empty Trash or Empty Spam; and send mail after you add the account. Message details are fetched in groups of up to 25 through Gmail's batch endpoint (`/batch/gmail/v1`) on the same host. When you permanently delete selected messages, Brev first requests their Gmail metadata to confirm each message is still in Trash. If you opt an existing remote draft into a no-reply reminder and explicitly send it, Brev first updates that draft with the composed MIME using the existing authenticated draft-save request so its canonical Message-ID matches the reminder; this adds no endpoint or background request |
| Gmail vacation responder and filter settings | `gmail.googleapis.com` | Only for a Gmail API account, when you open or save an auto-reply or server rules in Settings, or choose Block Sender. Brev reads and changes your Gmail vacation responder (text, dates) and filters (criteria, actions, and the blocked sender's address). Block Sender also moves that sender's current Inbox mail to Spam. Reads use your existing mail permission; the first change asks you to grant Google's extra Gmail settings permission (`gmail.settings.basic`), and nothing is requested until you confirm that prompt |
| JMAP Bearer / API token and RFC 8620/8621 mail requests | Your selected JMAP server over strict HTTPS (e.g., `api.fastmail.com` or your self-hosted Stalwart/Cyrus server) | For a JMAP account: to discover the JMAP session (`/.well-known/jmap` or explicit HTTPS session URL), sync mailboxes and messages via batched JSON and state deltas, stream live `EventSource` state updates, search, download/upload blobs, and send mail after you add the account. Tokens stay in Keychain and are stripped on cross-origin redirects |
| Microsoft OAuth token and Microsoft Graph mail requests | `graph.microsoft.com` | For a Microsoft 365 (Graph) account: to load profile metadata, mail folders, messages, conversations, bodies, raw RFC 822 source (`$value`) and attachments; run Graph `$search`; synchronize folder and message deltas; mark, flag, copy, move and delete messages, several at a time (`$batch`); manage Exchange categories and explicitly added shared mailboxes; find the standard folders (such as Deleted Items) by name; save drafts, including reply drafts that Microsoft 365 creates from the message you answer; and send mail after you add the account. Tokens stay in Keychain and are stripped on cross-origin redirects |
| Update check | `henrikogaard.github.io` (appcast and release notes), `github.com` / `objects.githubusercontent.com` (DMG download) | Direct-download macOS builds of either release ring only; checks the signed Sparkle appcast as often as Settings → General → Look for updates says |

For standards-first IMAP/SMTP setup, Brev first checks built-in
provider profiles. If discovery is needed, DNS SRV probes use only the
email domain — this includes the `_sieve._tcp` ManageSieve record, so a
server-side-filter endpoint can be pre-filled for your review. The SRV
lookup never connects to the ManageSieve server; an actual ManageSieve
connection stays user-initiated (ADR-0032). Provider-local HTTPS
autoconfig probes may include your full email address. The setup page says
so before anything is sent. Manual server entry remains available.

Brev does not proxy your mailbox through Brev-operated servers. Your
mail provider's privacy policy governs how they handle the mail data
you access through IMAP/SMTP.

## What data leaves your device only if you opt in

These calls are off until you enable the relevant setting, connect a
source, or choose the described action. Each section explains its own
trigger and control.

### Message links, translation and filing

**Copy Message Link** puts account, mailbox, folder and message identifiers
on the system clipboard. Those identifiers may include addresses or folder
names. The link contains no message text, attachments or sign-in credentials.
Anyone you share it with can see the identifiers. Opening the link requires
access to the mailbox in Brev.

**Translate Message** uses Apple's on-device Translation framework for
the subject and body text. Brev keeps the translation in the reader and
does not send mail to an AI service. If a language is missing, the system
may ask to download it from Apple. You can decline.

**Also move future mail** stores the sender address, mailbox and destination
folder identifiers, folder name and creation time in device preferences.
The rule uses the same provider operations as a manual move. Stop a rule
under **Move by sender** in Settings → Rules. These rules stay out of iCloud
preference sync and Brev settings backups.

**Join** opens a meeting link in your browser or meeting app only when you
choose it. The meeting provider can receive the meeting identifier, any
access information in the link and normal connection details. Brev uses
cached event data to show the shortcut without contacting the meeting host.
Typed times are interpreted on your device.

### Maps, phone and email links

An event, a contact or a task can show a place, a phone number, an email or a
web address. Brev does nothing with them until you press one. **Show in Maps**
then hands the address to the system's Maps app, which looks it up online. A
phone number goes to the app your system uses for calls, and a web address opens
in your browser. An email address opens a new message in Brev.

**How to disable:** Do not press the link or button. Nothing is sent before that.

### Manual GitHub release check

If you choose **Check Now** in Settings → General → About Brev, Brev
requests Brev's latest public release metadata from `api.github.com`.
The request can expose normal HTTPS metadata such as your IP address,
user agent, and the requested Brev repository to GitHub. Brev does not
run this check automatically when Settings opens.

**How to disable:** Do not choose the manual GitHub release check.
Defaults to off.

### iCloud preference sync

If enabled: Brev mirrors a short, fixed list of local preferences to
Apple's iCloud Key-Value Storage under your own Apple ID so they follow
you between your Mac and iPhone: snoozes (including normalized RFC message
identifier seeds used to keep a snoozed conversation together), done markers,
local message notes, VIP senders,
manual inbox category choices, pinned messages, blocked senders,
follow-up reminders, including pending no-reply follow-ups and their source,
draft, RFC Message-ID, and delivery-date metadata, signatures, message templates, smart mailbox
definitions, compose preferences, and sidebar smart-folder visibility.
See `PreferenceSyncSettings.swift` for the allowlist. Text you put in notes,
signatures, or templates can be sensitive. Original message bodies, attachments, account
settings, passwords, tokens, and settings that would turn on other
network features are never included. Apple stores this data subject to
Apple's iCloud terms; Brev has no server and never sees it.

No-reply notification delivery bookkeeping (scheduled, delivered, denied,
or failed) is stored only in local device preferences. It is not part of
FollowUpSettings backup or iCloud synchronization and is not sent to a
service.

**How to disable:** Settings → General → "Same settings on all devices".
Defaults to off. Turning it off stops reading and writing on
that device; values already in your iCloud account remain there until
overwritten by another device that still syncs.

### Local profiles and pins

Profiles preserve mailbox membership while an account is unavailable. Pins use
account, mailbox, and message identifiers so one mailbox cannot pin another's
message. The source-scoped pin preference follows the existing optional iCloud
preference-sync setting. Legacy pin IDs have no reliable account ownership;
Brev retains those records and asks the user to pin the messages again rather
than assigning them to an arbitrary account. No message bodies are included.

### Local mail notifications

Brev does not register an APNS device token for mail delivery and does not
share a push token with a provider, relay, or Brev-operated server. New-mail alerts are
created on the device after IMAP IDLE, polling, Gmail history synchronization,
or an operating-system-granted background refresh observes new mail. Brev checks
for new mail only by talking directly to your own mail server.

When Brev is closed, delivery is best effort. The operating system may delay or
skip background refresh, so Brev does not promise closed-app mail alerts.
Notification badges, sounds, previews, account overrides, and quiet hours are
local presentation settings.

**How to disable:** Settings → Notifications → "Notifications for new mail".
Defaults to on (local on-device alerts only, zero external network calls; OS
notification permission is requested only after you add your first real account).

### Instant Gmail push (IMAP IDLE)

By default, native Gmail API accounts sync automatically against
`gmail.googleapis.com` using lightweight `history.list` delta checks while Brev
is active (every 20 seconds in **Automatic** fetch mode).

If you explicitly opt in under Settings → Accounts → **Instant delivery for Gmail**,
Brev also opens a direct, strictly read-only TLS connection to `imap.gmail.com:993`
authenticated with your existing Google OAuth token (`AUTHENTICATE XOAUTH2`),
selects `INBOX` read-only (`EXAMINE INBOX`), and waits in RFC 2177 `IDLE` for
mailbox-change signals (`EXISTS` / `EXPUNGE` / `FETCH`) so new mail triggers an
immediate `history.list` sync within ~1–2 seconds with no intermediary server.
No message bodies are downloaded over IMAP and no mailbox flags are modified.
This toggle is device-local and excluded from iCloud preference sync and
`.brevbackup` exports.

**How to disable:** Settings → Accounts → **Instant delivery for Gmail**.
Defaults to off.

### Closed-app push relay (retired)

Earlier builds offered an optional, self-hosted closed-app push relay (iOS APNs
wakes, JMAP WebPush subscriptions, and Gmail `users.watch` with a Pub/Sub topic).
It has been removed: Brev has no push relay code, settings, or APNs entitlement,
and no information about arriving mail leaves your device except in direct
connections to your own mail server.

On first launch after updating, Brev deletes any relay settings and relay
Keychain secrets an earlier build stored on this device. This cleanup is local
and makes no network call. A Gmail watch registered by an earlier build is not
renewed and expires on Google's side within seven days; Brev does not contact
Google to stop it.

If you used JMAP push or your own push relay in an earlier build, delete that
push subscription or registration on your JMAP server or relay. Brev no longer
renews or uses it, but the server may keep sending notices to it until you do.

### Home Screen widgets

The optional macOS `--isolated-mock` development profile uses a fresh sandbox
identity with in-memory synthetic accounts and no production credential-store
or connector wiring. It disables App Group lookup and embedded extensions, so
it cannot read or overwrite the daily driver's widget snapshot or share handoff.
Its sandbox has no network, system Contacts/Calendar, or iCloud permissions;
local test preferences remain in that generated sandbox until explicitly
removed. Normal release and ordinary test builds keep their existing behavior.
Settings may still use its bundle-derived UUID Keychain service for AI provider
secrets; this is not a claim that every Keychain API is disabled. Production
credential migration is skipped.

For explicitly authorized body, attachment and print preview QA, the separate
`--isolated-mock-content-qa` flag adds network-client access, read-only access
to user-selected files and printing (ADR-0092). The signed bundle marker and
exact permission set must match at build verification and startup. This removes
the OS-level outbound-network prohibition, not the mock-only data boundary or
default remote-content blocking. Generated picker fixtures are the only files
authorized for these tests. No App Group, broad filesystem, file-write, system
Contacts/Calendar or iCloud access is granted. Strict mock builds cannot print.

The macOS app uses the system print dialog when you choose Print for a
message or conversation. You can review the preview and cancel before printing.

The mail widget extension renders a `WidgetSnapshot.json` file the app
writes into the shared App Group container after each sync: the unread
count and the colours of the theme you use in Brev. When previews are on, it
also has the newest messages: sender, subject, time, whether you have read it,
the name and colour of the account, and a link that opens the message in Brev.
It never has the text of a message. The extension performs no network requests
and never opens Brev's databases. Each message is shown with the time it
arrived. Previews follow "Show sender and subject" in Settings → Notifications.
When you sign out of or remove an account, Brev deletes the saved snapshot
right away and creates a new one from your remaining accounts. If no accounts
remain, no snapshot is kept.

On macOS, "Check mail when the window is closed" (Settings → General)
keeps Brev running and checking the configured mail servers with no window
open, and shows its status in the menu bar. "Open Brev at login" is a separate
choice on the same page. Both contact only the mail servers the added accounts
already use. Both default to off.

### Background recent-mail and attachment indexing

If enabled: Brev politely pre-fetches missing recent message bodies (within
your chosen 30-, 90-, or 365-day window, newest first, excluding Trash and
Spam — including Gmail messages that carry Trash or Spam alongside another
label) and, when **Attachments too** is on, eligible text-extractable
attachments (PDF, plain text, RTF, and HTML up to 10 MB) into your device's
local search index so offline and attachment search respond immediately. While
you read, the message after the open one is fetched first, under the same
rules, so that it opens at once.

On IMAP accounts, background body indexing uses structured `BODYSTRUCTURE`
text-part fetches (`BODY.PEEK[...]`) at background priority so binary
attachments are not downloaded during body indexing and foreground reads or
folder refreshes are not preempted. If a structured IMAP fetch fails for a
malformed or unusually encoded message, background indexing skips the
unbounded full-source (`BODY.PEEK[]`) fallback and leaves that message for
explicit on-demand open. Backends without structured body fetches enforce the
same 10 MB cap on fallback source payloads.

Indexing only contacts the configured mail provider, using read-only
requests that leave unread mail unread. Extraction runs on your device.
Separately, [Ask Brev](#ai-writer-and-mailbox-chat) and
[other AI apps on Mac](#local-agent-access-via-mcp-opt-in-macos-only) can
use indexed excerpts under the permissions described below.

With **Save data and power** enabled (the default
when opted in), indexing pauses automatically on cellular, Low Data Mode, or
Low Power Mode. Turning the setting off cancels in-flight indexing immediately.
The setting is device-local, excluded from iCloud preference sync, and never
enabled automatically when restoring a settings backup.

**How to disable:** Settings → Storage → Advanced → "Make recent mail
searchable". Defaults to off.

### Remote HTML assets

When remote content is allowed, Brev lets message HTML load remote images
and fonts over **HTTPS only** from the hosts referenced by the message;
unencrypted `http://` subresources stay blocked by a WebKit content rule list
and Apple App Transport Security. The reader runs in a non-persistent WebKit
data store (`WKWebsiteDataStore.nonPersistent()`) with `no-referrer` metadata
so remote asset loads cannot share cookies across messages or leak a Referer
header. Remote hosts can still see your IP address and the time of the
request. By default, images that look like tracking pixels (1x1 or hidden
images, tracker-style URLs, and a small list of tracking-only hosts that ships
with the app) are removed before the message renders, even when remote content
is allowed. The reader shows how many were removed. The tracker list is never
fetched from the network.

**Remove tracking pixels** is on by default in Settings → Privacy. Turning it off
leaves likely tracker images in the message; they may load only when remote
content is separately allowed. The reader then shows how many likely trackers
may load. Turning this setting off does not enable remote content.

Brev blocks remote HTML assets by default. You can load remote content once
for a single message, always allow a sender, always allow a domain, choose
"From people I know" under "Load images from the internet" ("Load images" on
iPhone and iPad) in Settings → Privacy (which matches exact sender addresses
locally against your already-authorized Contacts and people you have previously
emailed, without prompting for Contacts access or making extra network calls;
tracking pixels remain stripped), or choose "Always" there.

**How to disable:** Settings → Privacy → "Load images from the internet" ("Load
images" on iPhone and iPad) → "Ask each time".
Senders and domains you have allowed are listed under Settings → Rules →
Trusted senders, where you can remove them. Defaults to blocked.

### List-Unsubscribe actions and Subscriptions view

If a message includes standard `List-Unsubscribe` headers, Brev can
show an unsubscribe notice above the message and list the sender in the
**Subscriptions** sidebar view. Header detection and sender grouping are
local-only using already-cached mail and never send any network request
or follow unsubscribe links automatically.

If you choose an unsubscribe action (above a message or in the
**Subscriptions** view), Brev shows exactly what it will do and asks for
confirmation first:
- HTTPS actions open the unsubscribe URL in your browser (or, when a
  sender advertises RFC 8058 one-click unsubscribe, confirm that the
  list provider will receive a direct unsubscribe request). The site may
  learn your IP address and request time.
- `mailto:` actions open a draft addressed to the list provider. You
  review and send the message yourself.

**How to disable:** Do not choose the unsubscribe action. Detection
and the Subscriptions list are passive and local.

### Server-side filters (ManageSieve)

If enabled: during IMAP account setup you can enter a ManageSieve
server endpoint for your mail provider. Brev does not probe it in the
background. Later, if you choose "Copy the rules in Brev to the server" in
Settings → Rules → Mail rules, Brev sends your account credentials and a
generated Brev-owned Sieve script derived from your compatible local rules to
that configured provider endpoint.

Brev writes only its own script name (`brev-rules`) through this path.
Local rules remain the fallback when no ManageSieve endpoint is
configured or when a local rule cannot be translated safely.

**How to disable:** Leave Server-side filters off during account setup,
or do not choose "Copy the rules in Brev to the server" in Settings → Rules →
Mail rules. Defaults to off.

### Related-mail header discovery

If enabled: when you choose **Load Related Mail** on a conversation, or
**Try Again** after that failed or missed some folders, Brev asks that
account's provider for other messages linked by reply identifiers
(Message-ID, In-Reply-To, References) across every eligible folder in
that mailbox — including folders not currently synced. IMAP
accounts send bounded `UID SEARCH HEADER` queries and fetch only message
metadata (envelope, flags, and References headers). Gmail accounts fetch
the native thread with metadata format only, plus at most one minimal
message lookup to resolve the thread when an older cache record lacks a
stored thread ID.

Only message headers are transferred. Bodies and attachments are never
downloaded by this feature, messages are never marked read, and nothing
is searched across other accounts. A per-account setting in Settings →
Accounts → the account → Folders can additionally allow the same lookup
automatically when you open a conversation; it defaults off.

**How to disable:** Do not choose Load Related Mail, and keep
"Find related mail automatically" off in Settings → Accounts → the
account → Folders. Removing the account revokes the consent.

### Apple Reminders task creation

If you choose **Create Task** from a message, Brev shows an editable
task draft first. If you create it in Apple Reminders, the task title,
notes, optional due date, sender, subject, preview text, and Brev
message link are saved to the local Reminders database through Apple's
system API.

Brev does not call Todoist, Asana, or any third-party task API. If you
sync Apple Reminders with iCloud or another account, that sync is
handled by Apple/system account settings, not by Brev.

**How to disable:** Do not choose the Create Task action, or deny
Reminders permission when macOS/iOS asks.

### Apple Calendar event creation

If you choose **Create Meeting from Message**, Brev shows an editable
event draft first. If you create it, the event title, start/end time,
attendees (sender + recipients), notes, and Brev message link are saved
to the local Calendar database through Apple's system API.

Brev does not become a calendar client: it does not sync or browse
calendars, and it does not write the event to any CalDAV server through
this action. If you sync Apple Calendar with iCloud or another account,
that sync is handled by Apple/system account settings, not by Brev.

**How to disable:** Do not choose the Create Meeting action, or deny
Calendar permission when macOS/iOS asks.

### Composer attachment previews

Selecting a file in a draft opens a local Quick Look preview of the copy
in the draft. Brev stages that copy in a separate temporary directory and
removes it when the preview or composer closes. The next preview or
attachment share cleans up abandoned directories older than an hour.
Previewing does not upload a file or read the original again.

### iOS photo, camera, and document-scan attachments

In the iOS compose sheet the paperclip menu can attach pictures from your
Photo Library, take a photo with the camera, or scan documents with the
system document scanner. Photo Library items arrive through Apple's photo
picker, which gives Brev only the pictures you select. The camera and
scanner run on the device, and a scan is turned into a PDF on the device.
Photos and files can be attached separately. In rich text you can also
insert an image from Photos or Files in the message body. Images and files
follow the same draft and delivery settings as the rest of the message.

Brev makes no network request for these actions.

**How to disable:** Do not use Take Photo or Scan Documents, or deny Camera
access when iOS asks.

### Meeting-time suggestions

If enabled: Brev can suggest meeting times while you compose a message.
The current helper uses only locally stored working-hour and timezone
settings plus availability sources you explicitly enable in Settings.
Suggested times are inserted into the draft as normal editable text.
Brev does not send the draft automatically.

This feature does not contact Apple Calendar, CalDAV, task services, or
AI providers by default. Future calendar-account availability readers
must remain explicitly enabled before their data is consulted. If you
use AI separately to phrase the reply, that is covered by the AI Writer
rules below and requires explicit invocation. (Accepting a calendar
invite is a separate action that *can* write to CalDAV — see "Calendar
invite responses (CalDAV)" below.)

Brev has no setting that turns this on yet, so it is off.

### OAuth account sign-in (Microsoft / Google)

If you add an Outlook/Microsoft or Gmail/Google account, Brev signs you
in using OAuth in a system web session. After you authenticate, Brev
exchanges the resulting authorization code with the provider's token
endpoint (`login.microsoftonline.com` for Microsoft, `oauth2.googleapis.com`
for Google) to obtain access and refresh tokens, and contacts the same
endpoint again when a token needs refreshing. The exchange uses PKCE;
Brev does not claim a confidential native-client secret. The macOS Google
Desktop client requires a Google-generated client credential in token and
refresh exchanges. That value can be recovered from a native app bundle, is
treated as a public identifier, and is not stored with your account data.
Security comes from PKCE, state validation, the exact loopback callback, user
consent, and Keychain-protected user tokens. The iOS client does not receive the
Desktop credential. For Google, Brev also
uses the resulting access token once with Google's OpenID UserInfo endpoint
(`openidconnect.googleapis.com`) to obtain the verified email and stable
account subject. The email in an unsigned token payload is never trusted.
Tokens are stored in the system Keychain, never in plaintext, and are never
sent anywhere except the provider.

On macOS, Google Desktop OAuth returns through an ephemeral HTTP listener bound
only to `127.0.0.1` on a random port. The listener exists only while you are
actively signing in, accepts the single OAuth callback, does not log the
authorization code, and closes immediately afterward. It is not reachable
from another device or network interface. Brev uses
`ASWebAuthenticationSession` for the system web session. On macOS, the system
asks your default browser to handle sign-in and falls back to Safari if needed.
On iOS, Brev passes Google's reversed-client-ID callback scheme to the session
and derives `<reversed-client-ID>:/oauth2redirect` when callback values are
empty. The non-ephemeral session may reuse system browser cookies for SSO, but
Brev cannot read those cookies. Cancelling stops the web session on both
platforms; only macOS also stops the loopback listener.

**How Brev uses Google data:** Brev requests Google access only to provide the
Gmail, Calendar, Contacts, Tasks, and Drive features you choose. Requests
go directly from the app to Google's APIs; account data is stored on your
device as described below and in "Where Brev stores data." Ogard Labs AS does
not receive a copy of your Google account content, sell it, or use it for
advertising. When you use AI, your chosen assistant can receive Google
mail, calendar and task data as described in
[AI Writer and mailbox chat](#ai-writer-and-mailbox-chat).
Removing a Google account starts local cleanup of its Keychain tokens, Gmail
configuration, pending work and mail cache. Brev also attempts to revoke Google
access (`POST https://oauth2.googleapis.com/revoke`). Local cleanup can fail or
leave separate copies. A separate Gmail search database can retain extracted
attachment text. Before removal, turn off **Search inside attachments** in
**Settings → Storage**, open the account’s storage details, choose **Delete**
beside **Text from attachments** and check the reported size. This does not
remove the original files. If you are offline, check the connection later at
`myaccount.google.com/permissions`. Sign Out keeps readable, disconnected copies
of linked calendar, contact and task data. During account removal you can choose
whether to keep linked copies. Exports remain where you saved them.

#### Google API Services User Data Policy (Limited Use)

Brev's use and transfer to any other app of information received from Google
APIs will adhere to the
[Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
including the Limited Use requirements. In particular:

- **User-facing mail and PIM features only:** Google user data is accessed and
  used solely to provide and improve the user-facing email, calendar, contacts,
  tasks, and Drive attachment features visible in Brev.
- **No transfer or sale:** Google user data is never sent to Ogard Labs AS, never
  sold or rented, and never transferred to third parties except as directly
  initiated by you (for example, sending message text, calendar events or
  tasks to an optional AI provider you explicitly configured, or exposing
  already-cached mail, calendar events or tasks to a local MCP/ACP agent you
  explicitly enabled on your Mac).
- **No advertising:** Google user data is never used or transferred for serving
  advertisements, retargeting, or profiling.
- **No generalized AI/ML model training:** Google user data is never used to
  develop, improve, or train generalized or foundational artificial
  intelligence or machine learning models. Google Workspace APIs are not used
  to develop, improve, or train non-personalized AI or ML models.
- **No human reading:** Brev operates without a mail backend server; Ogard Labs AS
  never receives or reads your Google account data.

**Google OAuth scopes requested by Brev:**

| Scope | When requested | Why |
|---|---|---|
| `openid`, `email` | Baseline Google sign-in | Verify the signed-in email address and stable account identifier via Google's OpenID UserInfo endpoint |
| `https://mail.google.com/` | Baseline Google sign-in | Read, organize, draft, send, and manage Gmail via Gmail API (including permanent Empty Trash / Empty Spam via `messages.batchDelete`), plus optional IMAP/SMTP XOAUTH2 fallback and opt-in read-only IMAP `IDLE` wake doorbell |
| `https://www.googleapis.com/auth/gmail.settings.basic` | Incremental opt-in (only when saving Gmail Auto-Reply, server rules, or Block Sender) | Update your Gmail vacation responder and Gmail filters on your behalf |
| `https://www.googleapis.com/auth/calendar.readonly` / `calendar.events` | Incremental opt-in (only when connecting Google Calendar read-only or with editing) | Sync and optionally create, update, or delete events in your Google Calendars |
| `https://www.googleapis.com/auth/contacts.readonly` / `contacts` | Incremental opt-in (only when connecting Google Contacts read-only or with editing) | Sync and optionally create, update, or delete contacts in Google Contacts |
| `https://www.googleapis.com/auth/tasks.readonly` / `tasks` | Incremental opt-in (only when connecting Google Tasks read-only or with editing) | Sync and optionally create, update, or delete items in Google Tasks |
| `https://www.googleapis.com/auth/drive.file` | Incremental opt-in (only when attaching from or saving to Google Drive) | Access only the specific Google Drive files you choose on Google's page or save from Brev |

When you choose Calendar, Contacts, or Tasks for a Gmail API account during
setup or on the account's page in Settings → Accounts, Brev offers **Connect
with editing** and **Connect read-only**. Google asks for the access you
choose for that service. Brev replaces your token only if the new grant
belongs to the same account and covers mail, previously granted services and
the new service. Cancelling or declining leaves your existing connections
unchanged.

Allowing editing on a calendar source lets Brev write events to that
source using `PUT`/`DELETE` to the collection URL for CalDAV or
`events.insert`/`patch`/`move`/`delete` for Google Calendar.
Before some of these changes, Brev looks up that event in Google
Calendar by its UID with `events.list`, for example to avoid a duplicate
or to see whether a save would undo changes to single dates.
Google must grant the `calendar.events` scope before editing is enabled.
Every mutation carries the stored ETag as an `If-Match`
precondition, so Brev never silently overwrites a newer server-side
change — a conflict asks you to sync first. The exception is
`events.move`, which changes only which of your Google calendars holds
the event. Turning Editing off is
local-only: the provider grant remains but Brev stops issuing writes.
When an event has attendees, Google mutations send
`sendUpdates=all` so Google notifies invitees; CalDAV servers notify
per their own scheduling support. Brev itself never emails attendees.

Enabling Editing on a contacts source works the same way: CardDAV
sources write vCards with `PUT`/`DELETE` to the contact's
address URL, Google sources call the People API's
`people:createContact`/`updateContact`/`deleteContact`
with the `contacts` scope. Updates carry the
stored etag precondition, CardDAV edits merge into the stored vCard so
fields Brev does not read are preserved, and Google edits are masked to
the fields Brev owns. A photo you set or remove in the editor travels
with the same opt-in: CardDAV encodes it inside the vCard payload and
Google uploads it through the dedicated contact-photo endpoints —
photo bytes are never part of a field mask and are never fetched or
uploaded otherwise. Brev never modifies provider-side contact groups.

For a Gmail API account, Brev then contacts `gmail.googleapis.com` using the
Google access token. Gmail returns stable account-wide message and thread IDs,
label metadata, message content requested by the user or sync policy, and an
account `historyId` used for incremental synchronization. Brev stores a local
Gmail cache under Application Support so downloaded mail can open offline and
so one Gmail message is not duplicated for every label. The cache can contain
headers, bodies, raw source, attachment metadata, labels, and sync cursors, but
never OAuth access or refresh tokens.

Brev keeps a new-message recovery snapshot in local app preferences for
each account and mailbox source. It contains draft identifiers, recipients,
subject and editor text so Brev can recover after a crash or force quit.
Successful send, discard, Save and normal Close remove only the matching
snapshot. Failed or canceled sends leave it intact.

Recovery treats that text-only snapshot as a hint: Brev requires a matching
locally stored draft and its complete owned attachment bytes before editing.
It does not fetch a provider message body to reconstruct missing recovery data.
Unsafe or unproven content cannot be saved, autosaved or sent. Closing during
recovery or failing to verify the draft leaves both the snapshot and the saved
draft unchanged. If verification fails, Brev opens a separate blank message
with a notice. The next new message may retry recovery. Saving a new message
as a draft in that mailbox can replace the snapshot.

Gmail compose drafts and staged attachment bytes are also stored locally in
that database until send/discard cleanup or account removal. They are separate
from the evictable message cache, so clearing downloaded mail or synchronizing
the mailbox does not delete unsent content. Staged attachments have a 25 MiB
aggregate limit per account. This local staging does not add a network call;
saving a Gmail draft still uploads its MIME content to Gmail as requested.

Brev stores an IMAP draft on this device before uploading it. If the upload
fails, the text and attachments stay in the local draft staging store and appear
in Drafts on this device until you save, send or delete the draft. Microsoft
Graph drafts that fail to save stay in Brev's local Graph database until you
save, send or discard them.

IMAP Send Later retains its scheduling intent locally as draft identifiers,
dates, attempt counts, and recovery reasons. Message content remains in the local
draft staging store. The Outbox keeps interrupted delivery and missing drafts
visible until you cancel or explicitly retry; cancellation retains recoverable
content. Brev also remembers which held scheduled messages you have been told
about, as one-way digests in the app's preferences.
Account removal clears scheduling metadata. Time changes and cancellation
add no network request. Sending uses the account's existing SMTP connection.

Submitting Gmail Send Later stores a frozen draft, complete MIME content,
delivery time and attempt state in the same account-owned database. An in-process
poller checks submitted schedules every 30 seconds and uses the existing Gmail
send endpoint when due. It also checks on connection and during permitted app
refresh windows. It cannot deliver while Brev is fully quit. Rate-limit, network
and authentication failures may wait for retry; uncertain delivery requires explicit
review before another attempt. Canceling retains an editable local draft; account
removal clears the queue. Changing an autosaved draft does not itself schedule mail.

Gmail API access is on only after the user explicitly adds a Google account.
Removing the account clears its Keychain token, Gmail configuration, pending
provider work, and Brev-owned local Gmail cache, and sends a best-effort token
revocation request to `https://oauth2.googleapis.com/revoke`. The
standards-based IMAP/SMTP fallback remains available as an explicit
alternative (and also sends a best-effort Google token revocation request when
a Google XOAUTH2 IMAP account is removed).

Brev's installed macOS/iOS Gmail implementation uses local foreground,
background-refresh, and periodic Gmail history synchronization. It does not
register a Gmail Pub/Sub watch (`users.watch`) or send Gmail notifications
through any relay. A push path through an intermediary would require a separate
privacy and architecture decision before it is enabled.

For a native Microsoft 365 (Graph) account, Brev contacts `graph.microsoft.com`
over strict HTTPS using your Microsoft OAuth bearer token (stored exclusively in
the system Keychain, never forwarded across origins on redirect, and never
written to SQLite or preferences). Initial sign-in requests core delegated mail
scopes (`openid`, `profile`, `email`, `offline_access`, `User.Read`,
`Mail.ReadWrite`, `Mail.Send`); shared-mailbox scopes (`Mail.ReadWrite.Shared`,
`Mail.Send.Shared`) remain opt-in and are only requested when you attach a
shared mailbox. Brev stores a local SQLite cache under
`Application Support/Brev/microsoft-graph-cache.sqlite` containing synced
folders, message headers, bodies, raw MIME bytes, downloaded attachments,
Exchange categories, delta tokens, and shared-mailbox metadata so mail opens
offline. Microsoft Graph access is strictly off until you explicitly add a
Microsoft 365 (Graph) account, and standards IMAP/SMTP OAuth remains available
as an explicit alternative. Account removal cleans up SQLite cache rows, Keychain tokens
and account metadata in separate steps. A failed step can leave local data.
Resolve the error and retry before handing over a device.

**How to disable:** Don't add an OAuth-based account, or remove it via
Settings → Accounts. No OAuth network calls occur until you start adding
such an account.

### Provider policy metadata (future enterprise integrations)

If enabled in a future provider-native account backend: Brev may ask your mail
provider for mailbox policy metadata such as shared/delegated mailbox
permissions, Send As / Send on Behalf rights, retention policy names,
sensitivity labels, or admin-disabled feature states. This metadata goes only to
the provider that hosts the mailbox and is used to show supported, read-only, or
policy-disabled controls in Brev.

Generic IMAP/SMTP accounts do not expose this metadata, and this #260 scope work
does not add a new network call. Before any provider policy fetch ships, the
provider hosts, OAuth scopes, exact data sent, cache behavior, and user controls
must be documented here and in `docs/design/privacy-and-security.md`.

**How to disable:** Do not add or enable a provider-native enterprise account
integration. Standards-only IMAP/SMTP account setup does not fetch provider
policy metadata.

### Provider-backed workflow state (future provider integrations)

If enabled in a future provider-native account backend: Brev may read or write
workflow state through your mail provider, such as labels/categories, snooze
state, server signatures, server aliases, or shared-mailbox workflow metadata.
Those requests go only to the provider that hosts the mailbox and are used so
the same workflow state can appear on other clients/devices that support it.

Generic IMAP/SMTP accounts keep Brev's local-only fallback for these features.
This #261 scope work adds the local capability matrix and cleanup behavior; it
does not add provider workflow network calls. Before any provider-backed
workflow state sync ships, the concrete provider hosts, OAuth scopes, exact data
read/written, conflict behavior, and local cache behavior must be documented
here and in `docs/design/privacy-and-security.md`.

**How to disable:** Use a standards-only IMAP/SMTP account or keep the workflow
surface in local-only mode where Brev offers a choice.

### Contacts sync (CardDAV)

Adding a mail account never starts a contacts sync. Brev contacts a
CardDAV server only after you connect it as a contacts source, with the
address and credentials you enter for that source. The Calendar,
contacts, and tasks source settings below apply.

**How to disable:** Don't connect a CardDAV source, or remove it.

### Calendar invite responses (CalDAV)

If enabled: when you accept (or decline) a calendar invitation and you
have configured a CalDAV target, Brev sends your credentials and the
response/event payload via an HTTPS `PUT` to the CalDAV collection URL
you configured. This is the only situation in which the calendar
features write to a remote server, and it never happens without a
configured target and an explicit invite action.

**How to disable:** Don't configure a CalDAV target. Without one,
accepting an invite stays local. Defaults to off.

### Calendar, contacts, and tasks sources (Google and DAV)

You can keep mail only, or connect individual services in the last step of the
account setup or later on the account's page in Settings → Accounts. Each new
connection offers editing by default. You can choose read-only access before
connecting, or turn off **Allow editing** when you enter a server yourself.
Connecting reads your data and stores a copy on this device. It does not change
any items on the server. Automatic sync follows your mail fetch schedule. A
manual schedule has no periodic refresh.

Existing sources keep their sync and editing settings. If editing is off,
choose **Edit** on an eligible event, contact or task to allow editing for
that source. Brev asks you to confirm and, for Google, requests permission
for that service. Cancelling leaves editing off. Server restrictions still
apply. You can turn off **Allow editing** in Settings at any time without
revoking the provider grant.

For CalDAV or CardDAV, you enter a separate credential for each source.
Brev does not copy your mail password. Sources added during onboarding are
linked to that mail account for removal. When you choose discovery, Brev
sends an unauthenticated HTTPS `GET` to your address domain's
`/.well-known/caldav` or `/.well-known/carddav`. Brev validates the credential by
sending it with a `PROPFIND current-user-principal` request to the
discovered or manually entered endpoint. Credentials are only ever sent
to the endpoint you chose. Brev follows discovery redirects hop by hop
and never forwards a request with credentials to a different host.
Brev keeps credentials in Keychain and only a reference in the
source record. Discovery and validation require an explicit connection,
reconnection or collection refresh.

If the first listing fails and nothing is cached, Brev retries it at the
next manual or automatic sync. Hiding all collections does not
trigger a new listing.

When you connect a source or choose "Sync Now" on its page, Brev
lists the calendars, address books, or task lists the source exposes: for DAV
sources, the credential plus `PROPFIND` requests for the principal
home-set and a collection listing (names, colors, permissions, sync
hints, and only VTODO-capable collections for task sources); for Google
sources you enabled on a mail account, the account's OAuth token plus
read-only `calendarList`, `contactGroups`, or `tasklists`
requests to Google. The results are cached on-device so the list stays
readable offline; hiding a collection is a local choice and never
contacts the provider.

When you choose "Sync Now" on a calendar source, enable its sync, or
its sync is enabled and the fetch interval ticks, Brev reads events
from the visible calendars only: for CalDAV sources,
the credential plus `REPORT` requests (`sync-collection`, or a
bounded `calendar-query` listing plus `calendar-multiget` fetches on
servers without sync tokens) to the collection URLs; for Google
sources, the account's OAuth token plus paged `events.list` reads.
Events are cached on-device under the source's data directory so they
stay readable offline; the cache stores each event's fields plus the
provider's original payload so provider-specific data survives
refreshes. Sync cursors live separately and are always deleted when the
source is removed. A failed collection keeps its last snapshot — one
unhealthy calendar never empties the others.

When you choose "Sync Now" on a contacts source, enable its sync, or
its sync is enabled and the fetch interval ticks, Brev reads contacts
from the visible address books only: for CardDAV
sources, the credential plus `REPORT` requests (`sync-collection`,
or an `addressbook-query` listing plus `addressbook-multiget`
fetches on servers without sync tokens); for Google sources, the
account's OAuth token plus a paged `people.connections.list` read.
Contacts are cached on-device under the source's data directory so
they stay readable offline; the cache stores each contact's fields
plus the provider's original payload so provider-specific data
survives refreshes. Photo URLs are stored as references only — Brev
never downloads contact photos during sync. Sync cursors live
separately and are always deleted when the source is removed. A failed
address book keeps its last snapshot — one unhealthy collection never
empties the others.

When you choose "Sync Now" on a tasks source, enable its sync, or
its sync is enabled and the fetch interval ticks, Brev reads tasks
from the visible task lists only: for CalDAV task
sources, the credential plus `REPORT` requests (`sync-collection`,
or a `calendar-query` listing filtered to VTODO components plus
`calendar-multiget` fetches on servers without sync tokens) to the
collection URLs; for Google sources, the account's OAuth token plus
paged `tasks.list` reads (with `updatedMin` incremental passes) to
the Google Tasks API. Tasks are cached on-device under the source's
data directory so they stay readable offline; the cache stores each
task's fields plus the provider's original payload so provider-specific
data survives refreshes. Sync cursors live separately and are always
deleted when the source is removed. A failed task list keeps its last
snapshot — one unhealthy collection never empties the others. Allowing
editing on a tasks source lets Brev create, edit, complete, move and
delete provider tasks using CalDAV PUT/DELETE on the collection URLs or
Google tasks.insert/patch/delete/move with the `tasks` scope.
Every mutation carries a version precondition so a stale edit
never silently overwrites a newer server change; a task that changed
remotely surfaces as a conflict instead.

To pause automatic reads, turn off **Sync automatically** on the service's page
under the account in Settings → Accounts. You can still use Sync Now. Removing a source deletes its DAV
credential, sync cursors and unsent drafts. You decide whether to keep its
local cache. Removal leaves the provider's data and any shared Google mail
credential intact.

### Google Drive attachments

Gmail API accounts can attach files from Google Drive in compose and
save message attachments to Google Drive from the reader. The event
editor can also attach a Drive file to a calendar event as a link.
All of these actions are off until you choose them. Brev asks before it
opens Google Drive the first time after each launch.

You choose files and folders on Google's own page, which opens in the
system browser sheet. Brev sends Google the account's email address, so the
page opens the right Drive, and the ID of the file when you save one that is
attached to an event. Google asks for your permission each time, for the
narrow `drive.file` scope alone. That scope only covers what you choose
there and files Brev itself created, so Brev cannot list or read the rest of
your Drive. Google then gives Brev access that lasts about an hour. Brev
uses it to check that you chose from the same account, and to read, download
or save what you chose. It is kept in memory only, never stored, and is
separate from the account's mail sign-in. If you decline or close the page,
nothing changes.

After you pick a file to attach, Brev downloads it (or exports a
Google Docs/Sheets/Slides file to the format you choose) and attaches
the bytes to the draft like a local file. **Save to Google Drive**
uploads the attachment to the folder you pick, with a rename-or-replace
choice when the name already exists, and shows upload progress with a
working cancel. Attach-as-link adds a Drive URL to the message body
instead of the file bytes. Attaching to an event stores only the Drive
link on the event — Brev never sends file bytes to the calendar
provider. If you explicitly choose **Save to Google Drive** on a
supported Drive-backed event attachment, Brev opens Google's page with
that exact file, reads its metadata, downloads its bytes
(or exports a Workspace document in the format you choose), and
uploads a copy to the folder you select. This leaves the event link
unchanged and does not require calendar write access. Generic external
and CalDAV attachment URLs are not downloaded.

**How to disable:** Do not choose the Drive actions. You can remove what
you have allowed in your Google account's third-party access settings,
which also signs Brev out of that account's mail. Defaults to off.

### Gravatar (sender avatars)

If enabled: Brev sends an SHA-256 hash of each sender's email
address to `gravatar.com` to fetch their avatar if one exists.
The hash is sent over HTTPS. Gravatar is operated by Automattic,
based in the United States.

**Why this is a real privacy event:** the hash identifies a specific
email address. Anyone with a list of email addresses can compute
their hashes, so a hashed lookup table is not anonymous. Automattic
sees which senders you receive email from, by IP, over time.

**How to disable:** Settings → Privacy → Sender images → "Gravatar".
Defaults to off.

### BIMI (sender brand logos)

If enabled: Brev performs a DNS TXT lookup at
`default._bimi.<sender-domain>` for each sender. If a BIMI record
exists, Brev fetches the linked SVG logo. This means your DNS
resolver and the logo host can see that you received mail from that
domain.

**How to disable:** Settings → Privacy → Sender images → "Company logos (BIMI)".
Defaults to off.

### Domain favicons

If enabled: Brev fetches `favicon.ico` (and similar) from sender
domains to display as a fallback avatar. The favicon server sees
your IP address and the time of fetch.

Brev fetches favicons during background sync, not when you open a
message — the sender's server cannot infer the moment you opened
their email.

**How to disable:** Settings → Privacy → Sender images → "Website icons".
Defaults to off.

### AI Writer and mailbox chat

AI is off by default. Choosing an assistant in **Settings → AI** or
pressing **Add and Use** for a new service turns AI on. This choice
allows Brev to share the context described below when you ask for help.
There is no separate prompt for each request. You can choose a different
assistant or **No AI** for individual mail accounts under **Accounts**.
Setup can contact a provider before your first question, for example to
sign in, list models or check a Mac app's connection.

**Writing.** The chosen assistant receives your instructions and the
text needed for the action. Rewriting uses the text you wrote, excluding
the signature and quoted message. For a reply, Brev can include the
sender, subject, message snippet and current draft. Subject suggestions
use the current subject and draft body. The draft can include quoted mail.

**My writing style** is off by default. When you enable it, a new draft
or reply can include up to five active style preferences from memory and
up to three short excerpts from Sent on the sending account. Brev prefers
matches to a To or Cc address but also matches **other people at the same
domain**, even a shared email service. Brev filters sign-in codes and
verification links it detects in samples. The excerpts can still identify
people or contain sensitive details.

**Thread summaries.** When you ask for a summary, Brev sends the loaded
conversation and any commitments it finds there to the chosen assistant,
within size limits. **Calendar in summaries** (off by default) can add
titles and times for up to three matching meetings and up to two conflict
warnings. Brev substitutes “another calendar commitment” for the title of
an unrelated overlapping event. This switch applies to summaries only.
Chat uses the sources described below.

**Proactive on-device summaries & priority triage (opt-in)**

If you explicitly turn on **Summaries and priority** in
Settings → AI (off by default, device-local only, excluded
from `.brevbackup` and iCloud sync), Brev can automatically generate short
thread preview summaries and `Urgent` / `Needs reply` badges strictly when
the account's active AI backend is zero-network on-device (such as Apple
Intelligence via `FoundationModels`).

- **Zero network egress:** Cloud, BYOK, provider-hosted, and localhost HTTP
  endpoints are never invoked automatically; accounts using those providers
  always remain explicit click-only.
- **Cache-only input:** Proactive triage reads only already-cached local
  headers and bodies and never initiates mail network fetches.
- **Safety filters:** Trash and Spam folders are excluded, sign-in codes and
  verification links are redacted before prompting, and results stay in a
  bounded in-memory LRU cache that clears immediately when AI or proactive
  triage is turned off.

Home uses cached mail and works with AI off. Choosing an example question
in Ask Brev fills the input field. You can edit it or close the sheet without
sending it. Under the field stands the service that gets the question. The optional daily brief uses an on-device provider only.

**Ask Brev.** When you send a question, your selected assistant can
receive more than the text you typed. Depending on the assistant, profile
and chat scope, this can include

- Earlier turns in this chat and the current selection, such as the
  account, folder, sender and message identifiers.
- Results of searches in downloaded mail within the chat scope, including
  names, addresses, subjects, dates, snippets, message or thread text and
  attachment names. The assistant can search beyond the message on screen.
- Cached calendar events and tasks across sources in Brev, **including
  sources linked to other accounts**. Examples include meeting titles,
  locations, availability, task notes and due dates. Mail account choices
  and **Calendar in summaries** do not restrict these sources. Hidden
  calendars and task lists and copies kept after source removal are
  excluded from this lookup.
- Active saved facts when **Use memory** is on. Memory is shared across
  accounts. A prompt summary can include up to 2 KiB. Turning off memory
  stops new lookups and keeps existing entries. Review or delete them in
  **Settings → AI → Memory**.

Brev filters detected sign-in codes and verification links in retrieved
text. This does not anonymize it. Brev asks for confirmation before the
assistant changes mail, saves a draft or updates memory.

**Attachment text.** In Ask Brev, including when a Mac app answers,
the assistant can read indexed excerpts only if **Search inside attachments**
is on for the account and you enable **Attachments** for that question.
The choice is off by default and resets after sending or changing scope,
account, context or assistant. Asking in words alone grants no access.
Brev rechecks indexing permission during the turn. Each lookup can return
up to ten excerpts of up to 16 KiB each with filenames, excluding Trash
and Spam. It does not download missing attachments.

[Other AI apps on this Mac](#local-agent-access-via-mcp-opt-in-macos-only)
with separately enabled MCP mail access can read indexed excerpts for
allowed accounts **without** the per-question switch.

**Chat history on this device**

By default Brev keeps the last 16 completed questions and answers per conversation
(up to 64 KiB of text) for up to 128 conversations. It filters detected sign-in codes,
encrypts the archive with a device key, and excludes it from backups. Conversations
are separate for each account, mailbox, profile, assistant and selected scope.
Follow-up questions can include earlier turns from that conversation. Switching
assistants starts or resumes that assistant's own history.

Unsent text, message links and reading position stay in memory. Brev leaves
tool output, pending approvals and turns with attachment reading enabled out
of the archive. **Start Over** clears the current conversation. Removing an
account clears its conversations. In the question field's **Chat History**
menu, turning off **Save chat history on this device** removes all saved chats
after confirmation. Chats in memory remain available until you quit. These
controls do not erase anything held separately by a provider or its app.

Brev does not run cloud mailbox chat in the background, widen searches to the
mail server implicitly, persist chat answers as mailbox metadata, send mail
automatically, or send transcripts to a Brev service.

**AI provider choice**

Brev shows the destination when you use AI. You can choose an AI app on
your Mac, a hosted service, your own server or a local model. On supported
macOS 26+ and iOS 26+ devices, **Apple Intelligence** runs on the device
through Apple's `FoundationModels`, with no network request or API key.
Brev connects directly to your chosen service and does not proxy requests
or silently switch providers.

**Downloaded local models (user-initiated, offline inference)**

Brev ships with zero bundled model weights and never downloads model files in
the background. On a Mac, you can click **Download** in **Settings → AI →
Advanced** on a curated open-weights model after reviewing its name,
parameter count, download size, SPDX license, and source host. Only that explicit
Download action contacts the model host over HTTPS (non-HTTPS redirects are
blocked; no cookies or account credentials are sent). Downloaded bytes stream to
a temporary file, are verified against the catalog's SHA-256 digest before
activation (any mismatch or cancellation immediately deletes the temporary file),
and are stored in a backup-excluded folder
(`~/Library/Application Support/Brev/LocalModels/<model-id>/`). The model runs in
llama.cpp, which you install yourself. macOS denies it all network access while
it works for Brev. It requires no API key and displays `"On this Mac"`. You can
cancel an in-flight download or delete downloaded weights at any time on the same
page.

**AI apps on your Mac (opt-in, macOS only)**

Brev can use an AI app that is already installed on your Mac, such as Claude
Code, Codex, OpenCode or Mistral Vibe. Brev finds these apps by looking for their
files in the usual program folders. Nothing is started and nothing is sent while
it looks.

- **What the app gets:** Your question or draft, the earlier turns of the same
  conversation, and what the app looks up through Brev's mail tools to answer
  you. Brev limits mail reads to the selected mailbox and any folder, sender
  or thread you chose. Account and folder chats (including Inbox) can also
  use cached events and tasks across sources and a summary of active memory.
  Account-wide sessions can also read individual active memory entries.
  Mail tools exclude Trash and Spam and filter detected sign-in codes and
  links. Reading indexed attachment text requires **Attachments** for that
  question as described above.
- **Where it goes:** The app sends this to its own provider, with the sign-in you
  already have there. That provider's privacy policy applies. Brev never sees
  your password or key for it. When you choose an app, Brev starts it once
  without asking it anything, and the app may contact its provider then.
  The setup check uses a temporary session with no accounts or mail tools.
  If sign-in is needed, you can copy a command supplied by Brev and run
  it yourself in Terminal.
- **What the app keeps:** AI apps normally store their conversations on your Mac,
  in their own folders. Mail text the app was shown can be part of that. Brev
  can't remove it. Use the app itself or its folder to do that.
- **Limits:** The app runs only while Brev uses it, in an empty folder, with
  limits that macOS enforces. It can't open your other files, start other
  programs, use the clipboard or reach other programs on your Mac. The apps Brev
  is tested with can't change their own settings either. Brev refuses every tool
  it asks to use except Brev's own. A change to your mail needs your approval in
  Brev each time, and Brev gives the app no way to send or delete mail. It does
  have network access, because it must reach its provider. Some apps may also
  contact services you have connected to your account with them.
- **Connectors:** Claude Code and Codex need a small program between them and
  Brev, a connector. Brev downloads it only when you click **Download and Use**,
  after showing where it comes from and how big it is. The connector for Claude
  Code comes from `github.com` (which passes the download on to
  `release-assets.githubusercontent.com`) and the one for Codex from
  `registry.npmjs.org`. These servers can see your IP address and that you
  downloaded the file. No mail content, account details or cookies are sent. Brev
  checks that the file is the right one, keeps it in
  `~/Library/Application Support/Brev/Connectors` and never updates it in the
  background. You can remove it from the app's menu in Settings → AI.

**How to disable:** Settings → AI → "No AI". Defaults to off. You can also
decline when Brev asks to turn on AI in compose or in the assistant, or turn off
only "Write and improve drafts" or "Summaries and priority".

**BYOK, subscriptions & local servers (OpenAI, Anthropic, Gemini, Mistral, OpenCode, OpenRouter, Ollama, LM Studio)**

When enabled and configured, AI requests go directly to your configured
endpoint (including native OpenAI Responses `/v1/responses`, Anthropic Messages
`/v1/messages`, Google Gemini `:streamGenerateContent`, OpenAI-compatible
presets for OpenCode Go/Zen, OpenRouter, and Mistral, or local servers such as
Ollama and LM Studio) only when you
explicitly invoke an AI action. **Add and Use** saves the new provider
and makes it the default assistant. Saving edits to an existing endpoint
does not send a test prompt. Separate setup actions can contact the service
without sending mail.

- **On-demand model discovery:** Clicking **Show Models** while you set up a provider sends a single `GET /models` request directly to it (HTTPS enforced for remote hosts, cross-origin and HTTP-downgrade redirects blocked, header-only authentication, zero mail content). Clicking **Use** on Ollama or LM Studio, which Brev recognizes by the installed app, asks the same of `http://localhost` with no credentials. Neither runs in the background or when opening Settings.
- **OpenRouter 1-click sign-in (OAuth PKCE):** Clicking **Sign in with OpenRouter** opens `https://openrouter.ai/auth` in `ASWebAuthenticationSession` with a PKCE S256 challenge (`brev://oauth/openrouter`) and exchanges the returned code at `https://openrouter.ai/api/v1/auth/keys` directly from your device to save a user-scoped key into your device-only Keychain.
- **Official ChatGPT OAuth 2.0 + PKCE:** When a build includes an official `BREV_OPENAI_OAUTH_CLIENT_ID`, clicking **Sign in with ChatGPT** authenticates directly with `https://auth.openai.com` via `ASWebAuthenticationSession` + PKCE S256 + CSRF `state` and stores the token bundle in device-only Keychain; builds without an official client ID fail closed. When an access token later expires during an explicit AI action or **Show Models** request, Brev performs a single-flight `grant_type=refresh_token` exchange directly with `https://auth.openai.com/oauth/token` (zero mail content) and saves the rotated tokens back to device-only Keychain. Browser cookies and local CLI credentials are never scraped or reused.
- Network location can be a hosted provider such as OpenAI, Anthropic, Google Gemini, Mistral, OpenCode, or OpenRouter, or a local endpoint (for example `http://localhost:11434/v1` for Ollama, or `http://localhost:1234/v1` for LM Studio).
- API keys and OAuth tokens are never sent to Brev and never placed in URL query strings; they are stored locally in the device-only system Keychain and sent only to the endpoint you configure in an HTTP header (`Authorization: Bearer`, `x-api-key`, or `x-goog-api-key`), with HTTPS enforced for all remote hosts and cross-origin or HTTP-downgrade redirects blocked for both inference and discovery.
- A ChatGPT subscription, browser session, and local developer-CLI credentials
  are never imported or reused as an AI-provider credential. An AI app on your
  Mac uses its own sign-in, and Brev never reads it.
- Local endpoints are still network calls from Brev to the configured
  host, but can avoid public-internet transit when they stay local.
- Brev requests `"store": false` when using the OpenAI Responses API.
- Brev cannot enforce the retention, training, or logging policy of a
  provider you configure. Review that provider's privacy policy before
  sending message content.
- Brev requires HTTPS for hosted or remote endpoints. Only an endpoint on the
  same device, such as Ollama on `http://localhost`, may use plain HTTP.
- BYOK/local providers can be removed, or left out for single accounts, in
  **Settings → AI**.

### API keys and redaction

- BYOK API keys are stored in the OS Keychain (`Keychain` on macOS/iOS),
  never in `UserDefaults`, and never committed to git.
- Provider configuration metadata (names, endpoint URL, model ID, enabled
  state) is stored in local settings, not sent to our servers.
- The settings UI redacts API keys in all status and message output so
  key values are not mirrored into logs or text fields.
- Removing a BYOK/local provider also removes its stored API key from
  Keychain.

## Mail file import and export

Exporting a folder reads original messages from its owning mailbox. Cached
originals are used when available; missing originals may be downloaded from the
mail provider through the existing mail connection. Full-folder export requires
the provider connection to enumerate every page; it does not treat the end of a
partial offline cache as a complete folder. Exports are prepared in a
temporary replacement location and published only after all selected-folder
pages succeed. Brev attempts to remove unpublished temporary output when the
operation exits.

MBOX and EML files contain full messages and attachments. Brev does not add its
saved account passwords, OAuth tokens, or app settings to these files. The files are written to the location
you choose; if that location is managed by iCloud or another file provider, that
provider's own synchronization settings apply.

Import adds messages to the chosen mailbox. A provider-backed import can upload
the imported messages to that provider. Current import availability depends on
the account's importer support.

## Local IMAP header cache

IMAP header rows and paging metadata are stored in the account's local
SQLite index. Before a folder's legacy import marker exists, missing records
from its historical JSON header file are retained in a separate local recovery
archive. They are not shown in mail lists, search, conversations, attachments,
or cached body/source reads until confirmed by existing authorized server
fetches. Offline gaps are deliberate: an interrupted old cache write cannot
prove whether a missing message was deleted. Existing indexed headers and
server paging metadata remain authoritative; old cursors are not proof.

The original JSON is removed only after the archive and import marker commit
together. A failed transaction leaves it intact for retry. Header confirmation
does not release old raw-source or parsed-body files: a fresh server source
must be persisted successfully before recovery-aware cached source reads work.
Recovery uses normal refresh, older pagination and explicit index rebuild,
without a new endpoint, background sweep or consent path. While unconfirmed
records remain, unchanged CONDSTORE may still lead to the existing first-page
request on each ordinary refresh, including for messages no longer on server.

Recovery payloads have no automatic expiry and are not backups. Clear Cache,
targeted deletion and generation invalidation discard the affected recovery
payloads; minimal account/folder/message suppression IDs and folder import
markers remain so stale files cannot revive them. Clear Cache also requests
deletion of unvisited legacy files and normal external content caches.
Account removal deletes the account's indexed rows, including recovery and
import markers, and requests external-cache cleanup. Updating an account's
password or OAuth sign-in keeps unvisited legacy files, external content
caches, staged drafts and queued offline changes with their conflict records.
When the update changes the incoming server host, port or login, Brev deletes
those for that account, because they belong to the previous mailbox; its
indexed rows remain until one of the triggers above. SQLite deletion is
logical: physical destruction of database, WAL, SHM or disk bytes is not
guaranteed. Other accounts are unaffected. Already-completed historical
imports cannot be retroactively classified by this policy. If the index
cannot open, new header caching remains memory-only and the connector does
not read or write persisted source/body caches whose recovery state cannot
be checked. Fresh server reads remain available; offline reads cannot fall
back to those unverified files.

## Local mail folders

Brev can keep mail in local folders ("On My Mac" / "On My iPhone"), stored as
Maildir files under the app's Application Support directory — outside every
cache root. Brev does not automatically upload this mail or evict it during
cache cleanup. It persists until you delete a local
folder (which permanently removes its messages) or remove the app's data.
Creating, renaming, and deleting local folders and copying or moving mail into
them are macOS-only actions; on iOS local folders are read-only. When you copy
mail from a provider account into a local folder, the full message is read from
that provider and written locally; moving mail additionally deletes it from the
server through the same undoable path as a server-side move. Local folders are
indexed by the same on-device search index as cached mail.

## Keep Offline

Choosing **Keep Offline** in a message list, Unified Inbox, reader or conversation
menu records a device-local pin scoped to the message's account and mailbox. The
same action asks the configured mail backend for the message body; if it needs to
fetch that body, it uses the account's existing IMAP connection or Gmail API with
the account credentials/token and message identifiers. The request goes to your
mail provider. It does not enable remote HTML images or send content to an AI
provider. This fetch is initiated only when you turn Keep Offline on; removing
the pin does not initiate a body fetch or immediately delete cached content.
The prefetch is best-effort, so the pin alone does not prove the body is available
while disconnected.

## Brev backups

Settings → Storage → Brev backup can write a `.brevbackup` package — a folder
containing a manifest, your settings, and your account setup (names, email
addresses, and server hostnames/ports) — to a location you choose. Backups
never include passwords, OAuth tokens, Keychain references, or other
credentials; the manifest records `containsSecrets: false` and a SHA-256 hash
of each payload so a restore can detect tampering. Restored accounts are
listed under "Restored from a backup" in Settings → Accounts until you sign in again.
When local folders exist, the backup preview offers to include them as
`mail/*.mbox` payloads (on by default); unlike the settings payload, those
files contain full messages and attachments. The manifest describes excluded
account credentials, not the contents of your mail. Treat the package as
readable by anyone with access. The file is written where you
choose; if that location is managed by iCloud or another file provider, that
provider's own synchronization settings apply.

## What Brev does not report, and when local actions use the network

- **Analytics and crash reports.** Brev has no built-in usage tracking or
  crash reporter. Apple handles system diagnostics and automatically shares
  beta usage and crash data for [TestFlight](#testflight-beta-testing).
  You choose whether to share a report directly with support.
- **Your contacts.** When you allow Contacts access, Brev reads local
  macOS/iOS Contacts to suggest recipients while composing. It also shows
  saved photos if you turn on "Photos from Contacts" in Settings; that is off
  by default. It never uploads, creates, edits, or merges Apple Contacts. The
  synthetic demo mailbox never requests or reads Contacts, including when
  access was granted during an earlier real-mailbox run.
- **Recent recipients.** Brev keeps a separate, local-only list of addresses
  learned from already-cached correspondence and successful sends. Opening
  Compose or changing the sending mailbox can read up to 250 cached headers
  each from Inbox and Sent for that mailbox. This uses no message bodies and
  makes no mail requests. Suggestions from history stay within the sending
  account. You can remove an address across accounts or clear history in
  Settings → Writing → Advanced. New correspondence can add an address again. Brev
  never uploads this list or adds it to Apple Contacts. Successful immediate
  sends, including quick replies and notification replies, mark the recipient
  as written to. For sender warnings, Brev compares addresses with these
  records and the recipients of your own messages in locally cached Sent
  folders. It compares domains on device; there is no reputation lookup.
  An incoming message alone does not mark its sender as written to.
- **Gmail search.** Cached-only queries remain on this device, including when
  disconnected. Auto search previews one local page before sending the query to
  Gmail. Online results arrive in bounded pages and may use full-message reads
  for uncached matches; search does not call the attachment-download endpoint or
  persist newly fetched search-only data. Opening a result may fetch it again.
- **Search coverage.** Explicit online IMAP searches check all server result
  pages, even when there are cached matches. Ordinary queries retrieve headers;
  attachment predicates may retrieve message sources under ADR-0060. Cache-only
  searches and sender context remain local. Broad searches can take longer and
  transfer more headers than the previously truncated results. Search progress
  distinguishes cached results from completed server coverage; interrupted
  searches retain partial results with an incomplete-search notice. Both searches
  with and without attachments disclose possible source downloads.
- **Attachment content indexing.** Off by default. Turn it on for all accounts
  with "Search inside attachments" in Settings → Storage, or for one account on
  the Folders page of that account. When enabled, Brev extracts text locally — on this
  device, with no network call — from attachments already present in the local
  cache, and stores the text in the local SQLite index so message search can
  match it. Indexing never downloads a message or attachment for that purpose;
  uncached content is skipped. Inputs are limited to 25 MB, extracted text is
  truncated at 512 KB, and supported formats are plain text, CSV/Markdown,
  RTF, HTML, and PDF. Office documents are not indexed, and HTML text is
  extracted without loading any remote content the page references. Inline
  attachments are skipped.
  Turning the toggle off — or choosing Remove under Settings → Storage →
  Advanced — deletes every indexed attachment row for that account. Diagnostics record counts,
  byte totals, and durations only: never filenames, subjects, addresses, or
  content. The setting is per-device and is not included in `.brevbackup`
  exports.
- **Search terms, draft contents, attachments.** Online search, saving
  drafts, uploading attachments and sending mail can share this data with
  your mail provider. AI requests and separately enabled local apps can
  use mail and indexed excerpts as described above. Exported copies go
  where you save them, including locations managed by file-sync providers.

## Where Brev stores data

- **Credentials and secrets:** account passwords, OAuth tokens, DAV
  credentials, and configured AI API keys are kept in the macOS or iOS
  Keychain, not in mail caches, settings, or logs.
- **Account and source settings:** account names and email addresses,
  selected account, server and provider configuration, PIM source
  endpoints and credential references, and feature preferences are
  stored locally in UserDefaults or JSON files in Application Support.
  Credential references are not the credentials themselves.
- **Folder appearance:** Brev stores your icon and color choices on the
  device with the account, mailbox and folder identifiers. A folder identifier
  can include its IMAP path. These preferences stay out of iCloud preference
  sync and are removed when you remove the account.
- **Recent searches (iOS)** keep up to eight queries in UserDefaults on the
  device. Brev remembers the text when you submit a search or tap a result
  while typing. Clear in the search suggestions removes this history. The
  history stays on the device. A server search sends the active query to
  your mail provider.
- **Mail and drafts:** local SQLite databases and files in Application
  Support hold synchronized message and folder identifiers, headers,
  bodies, raw source, attachments, search indexes and sync cursors.
  Persisted mail payloads inside Brev's IMAP, Gmail, JMAP, and Microsoft Graph
  SQLite stores (headers, bodies, raw source, cached and staged attachments,
  drafts, scheduled-send MIME payloads, and custom folder/label names) are
  encrypted at rest with AES-256-GCM using a device-only 256-bit key stored in
  the system Keychain (`eu.brevmail.brev` on macOS, `eu.brevmail.brev.ios` on
  iOS; `AfterFirstUnlockThisDeviceOnly`, never synced via iCloud Keychain or
  included in portable backups). Pre-upgrade plaintext rows remain readable
  and are encrypted as they are rewritten; corrupted or unauthenticated
  encrypted payloads fail closed. Structural index metadata (identifiers,
  timestamps, flags, sync cursors), IMAP full-text search indexes and text
  extracted into the separate Gmail attachment index are **not encrypted by
  Brev**. They rely on iOS Data Protection or macOS FileVault.
  Some files outside those databases are not encrypted by Brev. For IMAP
  accounts these are downloaded message bodies, raw message source, folder
  lists, saved drafts with their attachments, and changes waiting to be sent.
  They are plain JSON files in Brev's own storage area and rely on the same OS
  storage protection. Turn on FileVault to protect them on a Mac.
  The encryption key never leaves your device and is not included in backups.
  If you restore a backup to a new device or reset the Keychain, Brev can no
  longer read the mail it had encrypted there. It then deletes that saved copy
  and downloads your mail again from your provider. Drafts stored only on the
  old device, attachments not yet uploaded and messages waiting to be sent at a
  scheduled time can't be recovered if they were encrypted with the missing key.
  Brev shows how many drafts and scheduled messages are affected for each
  account. The account name and these counts stay on your device until you
  dismiss the notice. To detect a missing key, Brev stores a one-way fingerprint
  of the key next to each mail database. The key can't be derived from it. A
  locked Keychain, a canceled prompt or a single damaged entry deletes nothing.
  Drafts and staged attachment bytes are stored separately from
  evictable cache content; submitted Send Later messages can also keep
  frozen MIME content and delivery state until resolved or removed.
  Demo and isolated Mock scheduled sends are kept in a private,
  account-scoped JSON journal under the app's Application Support/container
  directory; message content is copied there only after an explicit send or
  send-later submission. Autosaving a retained canceled Draft updates its
  persisted content but does not enqueue it again. This fixture content is not
  placed in UserDefaults or iCloud metadata, is not sent over a network, and is
  purged when the Mock account is removed.
  Local Maildir folders are persistent user data, not a disposable cache.
  Reopening a locally saved draft can read its account-owned staged attachment
  bytes into the composer; it does not download or re-stage missing provider
  attachments. Unsupported or unavailable attachment drafts remain unchanged.
- **Calendar, contacts, and tasks:** when you connect and sync a source,
  its collection metadata, event/contact/task fields, provider payloads,
  and sync cursors are saved in the app's Application Support directory
  for offline use. Cached contacts can include addresses, notes, dates,
  group membership, and photo bytes when the provider supplied an inline
  photo or you selected one. These files are plain JSON and rely on OS
  storage protection. On successful source removal, Brev clears the source's
  own credentials, cursors, pending changes and unsent drafts. The mail
  account retains any shared Google sign-in until you remove it.
  **Sign Out** keeps linked calendar, contact and task caches as disconnected
  read-only copies. When removing a source or its account, choose **Remove
  and Delete the Copy** to discard these caches instead. Copies kept earlier
  can remain on the device after account removal and have no automatic expiry.
- **Avatar cache:** in-memory cache for the current app session plus
  local SQLite cache in the app's Caches directory. You can clear it
  with "Delete Saved Pictures" in Settings → Privacy → Sender images.
- **Logs:** Brev writes diagnostics to Apple's system log (`OSLog`,
  subsystem `eu.brevmail.brev`) on your device. The system removes old
  entries. See [Get help with Brev](docs/support.md) before sharing them.
  On Mac, Brev also keeps a separate [agent activity log](#local-agent-access-via-mcp-opt-in-macos-only)
  that you can review and clear.
- **Files you export:** mail exports and `.brevbackup` packages are
  written to a location you choose. They can contain full messages and
  attachments; deleting Brev does not delete copies you saved elsewhere.
  Optional iCloud preference sync is described above and uses your own
  Apple account.

## Website and support

Ogard Labs AS controls brevmail.eu and support correspondence. For our
legitimate interests in providing and securing the site and improving its
content, the web host handles IP address, request path, time and browser
details. Security logs are needed only for troubleshooting or investigating
incidents. We use self-hosted Plausible for aggregate traffic statistics,
without analytics cookies. Do Not Track or Global Privacy Control disables the
tracker. See [website providers](https://ogardlabs.no/legal/subprocessors/#websites).

We use your address, message and any files you send to answer requests
(legitimate interest in support), or to meet legal duties such as handling
privacy requests. Support email uses Google Workspace. Keep personal data out
of public GitHub issues. Redact messages, addresses, tokens and diagnostics
before contacting us privately. We need correspondence only as long as needed
to resolve and follow up on the issue, or for applicable legal obligations
or claims. See the [website policy](https://brevmail.eu/privacy) for transfers
and safeguards.

## Your rights under GDPR

- **Right of access / portability:** Ogard Labs AS has no central copy of
  your mailbox or app storage and cannot retrieve it from your device.
  You can view your data in Brev and use its mail export and settings
  backup features where supported. Your mail provider holds its own
  server-side copy under its policy. Contact us about information you
  deliberately sent us, such as a privacy email or bug report.
- **Right to erasure:** Remove accounts and connected sources in Brev,
  and delete local folders or saved exports/backups you no longer want.
  Resetting local mail in Settings → Storage → Advanced deletes and then re-downloads a connected
  account's cache. Signing out retains read-only copies of linked calendars,
  contacts and tasks. Choose to delete the copies when removing the source
  or account. Also check previously retained copies, memory and agent activity.
  On macOS, uninstalling the app alone may leave Application
  Support files behind. Mail on your provider's servers and optional
  iCloud preferences must be managed through those providers.
- **Right to rectification:** You can edit account settings and many
  preferences in Brev. Correct provider-held mail, contacts, calendar
  events, or tasks through the supported app actions or your provider;
  Brev's local copy is then updated by sync.
- **Restriction and objection:** Contact us to request restriction of our
  processing or object on grounds relating to your situation where we rely
  on legitimate interests.
- **Right to lodge a complaint:** With your national data
  protection authority. In Norway, the Datatilsynet.

## Contact

`privacy@brevmail.eu` for any data subject rights request or
privacy question.

For bug reports that mention privacy, please redact email addresses,
message content, or any other sensitive material before attaching
log files to GitHub issues. The issue tracker is public.

## App Store distribution

When Brev is distributed via the Mac App Store or iOS App Store,
Apple's standard data collection on installations and updates
applies. This is outside Brev's control. See Apple's privacy
documentation.

## TestFlight beta testing

When you test Brev through TestFlight, Apple automatically collects and
shares crash logs and usage data with Ogard Labs AS. These can include
installs, session counts, build, device and OS information. You cannot
opt out while testing through TestFlight. If you joined only through a
public link, Apple hides your name and email address in the tester list.
Email invitations can identify you. Sending feedback is optional and can
share your contact details, comments and screenshots. Remove private
information first. See [Apple's TestFlight privacy notice](https://www.apple.com/legal/privacy/data/en/test-flight/).

## Sign-in codes and links (opt-in, local-only)

Accounts connected through the Gmail API do not have this feature yet. It stays
off for them until it has been tested against real Gmail messages.

Brev's optional sign-in code and link detection (ADR-0088) runs strictly on
your device using deterministic local matching — no AI, no third-party service,
and no new network endpoints. Both one-time codes and sign-in links are **off
by default** per account and per device, and consent is excluded from backups
and iCloud preference sync. When enabled on a supported, verified account (off by default per account under
Settings → Notifications → Sign-in codes and links), on fresh Inbox arrivals
Brev requests only the message's raw headers from your configured IMAP server
via `BODY.PEEK[HEADER]` (when not already cached locally) and never falls back
to downloading the full raw source (`BODY.PEEK[]`). Generic IMAP support
applies to public-hostname IMAP providers (such as Fastmail, iCloud IMAP, Gmail
IMAP, Outlook/Exchange IMAP, Migadu, Mailbox.org, and custom domains); loopback
or IP-literal IMAP hosts (such as default Proton Bridge on `127.0.0.1`) fail
closed because receiving-server provenance cannot be verified from a loopback
host. Brev verifies that the
receiving server's top-most `Authentication-Results` header matches your
account's receiving server boundary with no untrusted `Received` hop above it,
carries `dmarc=pass` matching a single `From` domain plus an aligned
`dkim=pass` or `spf=pass`, and arrived within the 10-minute server
`INTERNALDATE` window. Messages that fail, lack authentication headers, or
cannot be verified are dropped closed before reading the plain-text body over
that account's own mail connection. Extracted codes and links live in memory
only while shown, are never written to logs, analytics, or sync payloads, and
are copied to the macOS clipboard with `org.nspasteboard.ConcealedType` and
optional change-count-guarded clearing. On iOS, lock-screen-safe local
notifications announce only the sender and generic copy (never the raw code or
link), require Face ID / Touch ID / passcode for **Copy code** (written with
`.localOnly` and a 60-second expiration) and **Open link** (which shows the
real destination host in Brev before opening your browser), and are removed
from Notification Center after use, on consent withdrawal, or after 10 minutes.

## Local agent access via MCP (opt-in, macOS-only)

Brev on macOS includes an optional local Model Context Protocol (MCP) server
(`brev-mcp` + a user-private `0600` Unix domain socket, ADR-0095). It opens no
TCP or UDP ports and makes no network requests of its own. External clients
share the configured permissions on this Mac. There is no separate account
allowlist per external client. Apps started by Brev follow their own path
below and can produce activity log entries with external access switched off.

- **Off by default:** The switch for other apps, every per-account switch, and
  separate read-only switches for cached calendar and tasks and for memory under
  **Settings → AI → Use Brev from other AI apps** default to off, stay on this
  Mac only, and are excluded from `.brevbackup` exports and iCloud preference
  sync.
- **An AI app you have chosen as your assistant** uses the same tools while Brev
  runs it, but follows Settings → AI instead of these switches, see "AI apps on
  your Mac" above. It gets a key that opens one account and stops working when
  the app stops.
- **Bounded scope:** Mail read tools (`list_accounts`, `list_folders`,
  `get_cache_coverage`, `search_messages`, `read_message`, `read_thread`,
  `read_attachment_text`) return only already-cached mail and already-indexed
  attachment text for enabled accounts (capped at 50 search results and 16 KiB
  per attachment excerpt with filename attribution, excluding Trash and Spam,
  with detected sign-in codes and sign-in links redacted; unindexed attachments
  are never downloaded automatically). For an external client,
  `read_attachment_text` requires mail access to that account and **Search
  inside attachments**. There is **no per-question approval** for these reads.
- **Other sources:** Separate switches allow read-only access to calendar
  and task data across registered sources (`list_calendar_events`,
  `find_scheduling_conflicts`, `find_free_slots`, `list_tasks`) and active
  memory entries (`read_user_memory`). These switches work independently
  of which mail accounts you allow, even if you allow none.
- **Changes:** `archive_messages`,
  `label_messages` (at most 25 messages per request), and `create_draft`
  (plain-text draft up to 64 KiB, saved as a Draft for your manual review and
  never sent) require explicit per-call confirmation in Brev with a 60-second
  automatic deny timeout and no session-wide auto-approve. While the MCP socket
  itself is strictly local-only and opens no network ports, approving
  `create_draft` saves the draft through the selected account's mail backend,
  which uploads or appends the draft to that mail provider's Drafts folder (for
  example Gmail Drafts via `gmail.googleapis.com` or IMAP Drafts on your
  configured IMAP server), just like saving a draft in Brev's composer. Sending
  mail, deleting or trashing mail, emptying Trash, bulk spam cleanup, writing to
  Agent Memory, and changing credentials or settings are not exposed.
- **Encrypted local Agent Memory:** Brev keeps its copy of saved facts in
  `agent-memory.brv1` inside the app sandbox, encrypted with AES-256-GCM
  using this device's Keychain-backed key. The file is excluded from iCloud
  sync and `.brevbackup` exports. Brev filters for secrets, sign-in codes
  and card numbers and guards against silent writes from untrusted mail.
  Active facts can still be shared with an assistant or an authorized client.
- **External client boundary:** When you let other AI apps read mail and connect a local
  tool such as Claude Code or Codex CLI, mail returned by Brev leaves Brev to
  that local tool and may then be sent to that tool's configured model provider
  under its privacy policy.
- **Local audit log:** On Mac, Brev keeps up to 1,000 entries about tool
  requests, including those from an assistant it starts. The local file
  `agent-access-audit.json` is excluded from backups. Entries can include
  the time, client name and process ID, tool, account identifier, a short
  parameter summary and outcome. Summaries can include message and folder
  IDs, even for denied requests. Brev omits message bodies, snippets and draft text. Review or clear **Activity** under
  **Settings → AI → Use Brev from other AI apps**.

**How to disable:** Settings → AI → Use Brev from other AI apps → turn off
**Let other AI apps read mail**. Turning off an individual account stops
mail reads for that account only. Choose **No AI** separately to turn off
Brev's assistant.

## On-device Spotlight search (opt-in, local-only)

Brev's optional Spotlight search indexing ("Show mail in Spotlight" in
Settings → Privacy) is **off by default**, device-local,
and excluded from iCloud preference sync and `.brevbackup` exports/restores.
When enabled outside mock/demo mode, Brev indexes only already-cached mail
headers (subject, sender, recipients, date, and preview snippet) in the local
CoreSpotlight store with zero network calls. Trash and Spam folders are
excluded, detected sign-in codes and sign-in links are redacted before indexing,
and credentials or tokens are never indexed. Turning the toggle off purges
Brev's Spotlight index immediately; removing an account purges that account's
Spotlight domain; deleting messages or moving them to Trash or Spam removes
those items immediately.

## Apple Handoff (Apple Continuity)

When viewing a message or composing a draft on macOS or iOS outside mock/demo
mode, Brev advertises an `NSUserActivity` (`eu.brevmail.brev.view-message` or
`eu.brevmail.brev.compose`) eligible for Apple Handoff so you can continue the
same message or draft on another signed-in Apple device through Apple
Continuity. Handoff payloads can contain sensitive information (local
account/folder/message identifiers, recipients, subject, and a bounded plain-text
draft body) and never include passwords, OAuth tokens, or API keys. Continuing a
handed-off activity requires that the referenced account already exists locally
on the receiving device. Handoff uses Apple's system Continuity transport and
adds no Brev-operated network endpoints; it can be disabled globally in macOS or
iOS System Settings → General → AirDrop & Handoff.

## Children

Brev does not target users under 16. Brev has no sign-up of its own;
you authenticate against your mail provider, whose terms apply.

## Changes to this policy

This policy is versioned in the Brev source repository. Material
changes will be reflected in CHANGELOG.md and announced in release
notes. The current version of this document lives at
[`brevmail.eu/privacy`](https://brevmail.eu/privacy) and at
[`PRIVACY.md` in the repository](https://github.com/henrikogaard/brev/blob/main/PRIVACY.md).

---

**Data controller:** Ogard Labs AS (Norwegian organisation number 938 990 948).
**Contact:** `privacy@brevmail.eu`.
**Last updated:** 28 December 2026.
