# Changelog

All notable changes to Brev are documented here.

## [Unreleased]

- Removing a native Gmail API or Google XOAUTH2 IMAP account now sends a best-effort token revocation request (`https://oauth2.googleapis.com/revoke`) after local data and Keychain credentials are cleared.
- Rendered HTML messages now use a non-persistent WebKit data store (`no-referrer`, isolated from shared cookies/storage) and keep unencrypted `http://` subresources blocked even when remote images are allowed (HTTPS-only remote assets).
- Updated `PRIVACY.md`, `docs/design/privacy-and-security.md`, `docs/security-posture.md`, and added `docs/google-oauth-casa-prep.md` with Google API Services User Data Policy (Limited Use) disclosures, exact Google scopes, cryptography inventory, and ADA-CASA AL1 submission readiness documentation.
- The warning about an unverified sender always shows its full advice instead of cutting it off when space is tight.
- Subscriptions, saved searches and the assistant stay open when Brev reloads your mailboxes. Before, Brev could jump back to Inbox.
- On Mac, closing a draft with a pending file waits for the upload. If the upload fails, you can retry in the same window. Brev also remembers edits that change how an accented subject is encoded (#278, #281).
- Gmail moves repeated selections to Trash once and checks that a message is still there before permanently deleting it. A limited refresh keeps older cached mail (#284).
- Scrolling older IMAP mail back onto the first page after a deletion no longer triggers a new sign-in notice (#239).
- Recurring CalDAV events with moved occurrences sync again without a crash. Incomplete DAV reports and malformed Google listings leave the last good collection available (#3).

- Files added after the first Gmail draft save now reopen with the message. An old editor can no longer discard a replacement draft with a different Gmail ID (#278, #281, #284).
- If Gmail accepts a send without confirming the message ID, Brev keeps the draft so you can check Sent before trying again (#284).
- Sign-in codes and links now expire while a panel or confirmation is open, including after your Mac wakes up (#239).
- Once Brev records a successful task copy, retrying the offline move only removes the original if its version still matches (#3).

- Send Later now holds changed or unverifiable IMAP drafts for review. Canceling a schedule keeps newer edits intact (#278, #284).
- If the connection drops before a queued send is confirmed, Brev asks you to check Sent before trying again. Settings keeps the warning visible if a retry fails (#281, #284).
- Brev checks the original delivery time before showing a sign-in code or link, even when downloading the message takes a while (#239).
- Moving a contact or task waits for the destination to confirm the copy. Offline edits keep separate versions for items with the same ID in different calendars, address books or task lists (#3).
- Compose keeps your latest edits and inline images when you pause typing during an autosave (#278, #281).
- Gmail sends your current recipients, text and attachments even if the last autosave is out of date (#284).
- Sending an IMAP draft preserves edits made during delivery. If a queued draft changed or an older queue entry can’t verify its contents, Brev leaves the draft for you to review and send again (#278, #284).
- Sign-in notices use delivery time to pick the newest code in a refresh and keep similarly named services on different domains separate (#239).
- Moving a calendar event or editing future occurrences waits for the destination calendar to confirm the new event before changing the original (#3).
- Saving while autosave is running keeps the latest edits and inline images in a single draft (#278, #281).
- Discarding an older IMAP draft now protects a newer copy and its attachments if another editor has saved it (#278, #284).
- Calendar and task edits stop if a CalDAV server reuses an item's address. Queued changes also check the saved version after a rename (#3).
- Reopening an IMAP draft after restarting Brev no longer substitutes a blank message. Adding another attachment keeps the original file intact (#278, #284).
- Drafts now keep changes to Send Later, signing and encryption even when the message text stays the same. Brev also refuses to open an older copy when the saved text has changed, even if it looks identical (#278).
- Compose recognizes Norwegian attachment reminders and ignores reminders in quoted text. If a file is missing and recipients are external, Send Anyway shows both warnings together (#281).
- An older message that finishes loading late can no longer replace a newer sign-in notice from the same sender (#239).
- Editing or deleting a CardDAV contact stays in the original address book, even after a move. Edits preserve recently synced custom vCard fields (#3).
- Drafts keep the exact text you typed and the order of saved files and inline images. On iPhone, closing just after a formatting change now offers to save it (#278, #281).
- On iPhone, replacing a sign-in notification also retires the old Copy and Open actions, even after Brev restarts (#239).
- In Norwegian, the compose format choices now read “Rik tekst” and “Ren tekst” (#281).
- Calendar edits stop if the original calendar becomes unavailable. Task moves only offer writable lists on the same account (#3).
- On Mac, clicking Copy, Open or Dismiss on an old sign-in panel can no longer affect the next message (#239).
- Read receipt prompts and responses stay with the right message when switching accounts. Failed sends now show a localized retry message (#281).
- VoiceOver identifies the selected message or checked rows and announces whether a conversation is expanded or collapsed (#281).
- Gmail keeps cached messages, drafts and queued changes in the right mailbox. A queued label change reports a conflict if the label was deleted, even if another label has the old ID as its name (#284).
- Save to Google Drive offers to reconnect if access expires while choosing a folder or preparing an event attachment. The conflict dialog explains how to keep both files and marks Replace as destructive (#3).
- On iPhone, opening a message in All Inboxes, a smart view or a saved search keeps the reader open. Updating the list after a swipe no longer opens another message automatically (#281).
- Contact edits stay with the account that owns the contact. Switching accounts for a new contact clears group choices from the previous account. Moving between address books on the same account preserves them (#3).
- Fixed: the Drafts list and reader refresh together after saving, including when an edit keeps the same message ID. The reader now shows the saved formatting and attachments (#278).
- Fixed: changes to the reading and composing font or text size apply to the open editor while preserving links, formatting and the emphasis selected for the next character (#278).
- Fixed: closing a draft while Brev is still restoring it keeps the recovery information for the next attempt. An unsuccessful recovery leaves both the saved draft and its recovery information intact (#278).
- Fixed: short messages and conversations no longer get an extra blank page in macOS print preview (#278).
- Fixed: after a crash, Brev can reopen the latest autosaved version of a formatted draft even when the editor saved it several times (#278).
- Fixed: Print now opens the macOS print dialog for messages and conversations (#278).
- Fixed: on iPhone at accessibility text sizes (`AX3`/`AX5`), localized compact navigation titles such as Norwegian `Innboks` now scale cleanly within the inline toolbar instead of truncating to `Innb...` (#281).
- Fixed: Norwegian VoiceOver/accessibility labels for the compose message body (`Meldingstekst`) and Mac message-list row `Open` action (`Åpne`) are now localized instead of speaking English (#281).
- Fixed: links and quoted metadata in Light-paper Compose Preview and "Original colors" HTML reader views now stay legible when using dark themes such as Graphite, Carbon, Obsidian, and Brev Mono Dark instead of inheriting pale dark-mode link colors (#278).
- Fixed: closing a Mac compose window (`Cmd-W` or the close button) after attaching files now uploads pending attachments with the saved draft instead of silently dropping them (#278).
- Fixed: on Mac, opening All Inboxes and pressing the Down arrow with no message selected now selects the first message instead of leaving focus outside the list; holding Up or Down in All Inboxes now repeats like folder lists (#269).
- Fixed: stepping quickly through rich HTML messages in the reader on a busy Mac no longer falls back prematurely to plain text when a navigation is cancelled or a WebContent process termination overlaps the message switch (#269).
- Fixed: dragging messages from a folder list to a folder in the sidebar works again on Mac, and dragging messages from All Inboxes now works even when no message is selected or another account's message is selected (#269).
- On Mac, stepping through messages in the list does less SwiftUI work in the reader pane, toolbar and AI Sidebar sender panel. Over 20 Down-arrow steps in a 10k-message test mailbox, reader and context action callbacks dropped by 59% (3,342 to 1,368) and total SwiftUI updates dropped by 18% (544,952 to 448,026), with no launch regression (#269).
- On Mac, moving onto an unread message in the message list, with the arrow keys or a click, now rebuilds the list two times instead of four while Brev marks the message read. All Inboxes skips one of those rebuilds too. Over 20 arrow-key steps in a 10k-message test mailbox, SwiftUI updated message rows about half as often (about 4,000 times instead of 8,000) (#269).
- Fixed: on Mac, moving through the message list or All Inboxes with the arrow keys rebuilt the whole list on every step again, because the list's focus outline read the selection. It now redraws only the rows whose selection changed. Over 20 steps in a 10k-message test mailbox, SwiftUI updated about 7,100 list rows instead of 13,300, and spent about 2.1 s instead of 2.6 s on view updates in total (#269).
- Loading older messages in large IMAP folders no longer re-reads the whole folder from Brev's local cache for each page.
- The message list and the unified inbox do a little less work per row when a large folder opens. In a 10k-message test mailbox, the window became ready about 60 ms sooner at launch.
- The Mac mail window is ready about 0.2 s sooner at launch. In a 10k-message test mailbox it now takes about 1.18 s instead of 1.38 s, and the message list appears about 0.14 s sooner. Brev resolves less view type information while it opens, and it no longer redraws the window when the reader pane's restored width is measured.
- Fixed: updating an IMAP account's password, or signing in to it again, no longer deletes the account's local data. Cached messages, drafts waiting to be sent and changes queued offline are kept, and the queued changes are sent once the new sign-in works. Brev still clears them if you point the account at a different incoming server, port or login, because they belong to the previous mailbox.
- Launching Brev and changing offline retention settings no longer re-check every old message in large folders. Retention now only removes downloaded messages that are still stored, so a repeat pass does almost no work.
- Fixed: when an IMAP server renumbers a folder while Brev is closed (its UIDVALIDITY changes), Brev now notices on the next launch or when you select the folder again. It discards the account's cached messages and loads them again, and changes queued offline for that folder show as conflicts instead of being applied. Before, the old list could stay until the next scheduled mail check, and actions taken in that time could reach the wrong messages.

- On iPhone and iPad, open Home from Mailboxes or the inbox menu. See replies, upcoming events and tasks together, or choose to open Home at launch. Mac’s Today pane shares the new layout.
- Ask Brev shows which mailbox you’re asking about. Suggested questions can be edited before sending on iPhone, iPad and Mac.

- Large folders and All Inboxes refresh faster, especially when marking messages as read. Expanded conversations show message text while inline images and calendar invitations load.

- CI compiles a smaller macOS Release test module for the demo-mailbox check on the first PR run. Reruns and pushes to `main` still compile the full module.

- On iPhone and iPad, matching messages stay visible as you type. Tap a result to open it or use the filters above the list to narrow the search.
- Gmail attachments in Inbox and Sent open again. Brev retries empty cached downloads and handles larger files.
- In Mailbox View, choose Small text and Compact rows for a denser iPhone or iPad inbox. Mailboxes has aligned unread counts, Settings uses less space and you can choose which mailboxes to include while naming your first profile.

- On iPhone, tap the date to change Calendar views. Swipe through Week or tap the calendar icon to see all seven days. Collapse Month to give the day’s schedule more room. On iPad, Calendar, Contacts and Tasks wait until you select an item to open the detail pane.
- All-day events now stay on the same dates across time zones, from Agenda through editing. Changing dates clears unrelated event actions. Switching All Day on and back off keeps the original times.
- Narrow Mail toolbars give the mailbox name and unread count more room. On folded iPhone Duo, Search and New stay in place across modes. Contacts puts Copy beside each value. Tasks shows today’s deadlines in your chosen time format and offers one Complete or Reopen action.
- Fixed: on Mac, a reopened draft showed an empty body until you moved the pointer over it; it now shows its text, and its list bullets and numbers, right away. Pressing Return on an empty item in a bulleted or numbered list now ends the list, as in Mail, instead of adding another empty item that was saved with the draft.

- The Mac mode switcher now fits the mailbox sidebar, with larger icons, equal spacing and a clearer selection. Switching between Mail, Calendar, Contacts and Tasks keeps the controls in place.
- New Calendar, Contacts and Tasks connections offer editing by default. You can opt for read-only access or enable editing later from an item’s Edit button. Existing choices and server restrictions are preserved.
- Google contact filters now distinguish groups across accounts. Disconnecting a service also disables edits to its cached items.
- On an unfolded iPhone Duo, portrait mode opens lists over a full-height reader. Landscape gives the mode switcher more space below message actions.
- Sign-in codes and links: Settings → Notifications has a new per-account choice for what happens to the email after you copy the code or open the link. Leave unchanged (the default), Mark as read, or Archive (only for accounts that have an Archive folder). Dismissing the panel or letting it time out never changes the message.
- On Mac, clicking Copy again while the sign-in panel shows “Copied” no longer overwrites a newer clipboard entry or repeats the message action (#239).
- On Mac, pointing at a message in the list shows Archive, Delete, Flag and Mark as Read or Unread buttons over its date. They stay hidden while you scroll, Archive only appears when the account has an archive folder, and VoiceOver offers the same actions on every row.
- On Mac, → expands a conversation in the message list and ← collapses it, or moves from a reply back to its conversation. ↑ and ↓ now step through expanded replies in folders and All Inboxes, and Home, End, Page Up and Page Down follow the rows as shown.

- The security documentation has a new "Post-quantum status" section. Apple's networking offers post-quantum key exchange (`X25519MLKEM768`) by default on macOS 26 and iOS 26 and later. On macOS 27, Brev's IMAP and SMTP connections offer it over both SSL/TLS and STARTTLS and use it when the server supports it; iOS is not yet checked. The section lists what is not yet post-quantum, such as S/MIME.
- Fixed: a STARTTLS connection to a server whose certificate Brev doesn't trust waited forever instead of failing. It now fails after 30 seconds. An SSL/TLS connection with an untrusted certificate still waits up to 30 seconds, but now reports the certificate error instead of a timeout.

- Fixed: on Mac, closing a message window with its close button, Command-W or File > Close, closing the main window, or quitting Brev lost unsaved changes, including a new From address, formatting, attachments and Read Receipt. A reply written under the message, in the reply field or the expanded reply, was lost when you closed the main window or quit. Your changes are now saved as a draft. Closing a reply, a new message or a prefilled message you have not changed no longer leaves a draft behind. Text you typed in the reply field and then expanded into a full reply counts as a change, on Mac and iPhone, so closing that reply keeps it. While a message is sending or counting down to send, its window stays open; quitting Brev or closing the main window during the countdown cancels the send and keeps the message in Drafts.

- Removed the optional closed-app push relay (self-hosted APNs wakes, JMAP WebPush and Gmail push watches), along with its settings and the iOS push entitlement. Brev now talks only to your own mail server to check for new mail. On first launch Brev deletes any relay settings and keys an earlier version saved on the device; a Gmail push watch set up earlier expires on its own within a week. If you used JMAP push or your own relay, delete that push subscription or registration on your server; Brev no longer renews or uses it.

- Fixed: a formatted draft could reopen with its text changed or not reopen at all. This happened when a line started with `>` and had bold, italic or a link in it, when a blank line followed a list, or when the message ended in blank lines. Such drafts now reopen with the same text and formatting; blank lines and spaces at the very end are removed when the draft is saved. A rich reply saved before you type anything also keeps the sender address in its "wrote:" line instead of dropping it.

- Changed: on a new install, Undo Send now waits 5 seconds, so you can take back a message right after sending it. If you already use Brev, your setting stays as it was, including Off. New-mail notifications now always offer Reply; a reply sent from a notification goes out at once, because a notification can't show an Undo button.
- Fixed: the attachment reminder, the external-recipient warning and S/MIME errors now appear as soon as you press Send, before the Undo Send countdown. Before, they appeared after the countdown, and Send Anyway then sent at once with no chance to undo.

- Fixed: on Mac, Bulleted List and Numbered List in a rich message indented the line but showed no bullet or number, also in reopened drafts. Choosing either list on an empty line, on Mac or iPhone, did nothing; the next text you type now starts the list. Clear Formatting, or deleting a whole list, no longer leaves the next lines indented or brings the list back after Return.
- Fixed: on Mac, with the reading pane at the bottom and the AI Sidebar on, Brev could crash when you chose another folder while a message was selected. The AI Sidebar now opens and closes without sliding.

- The security documentation now says plainly that Brev detects incoming S/MIME encrypted and signed mail but does not yet decrypt it or verify signatures.

- To, Cc and Bcc now show tappable suggestions below the active field, including saved contacts and recent senders and recipients from cached Inbox and Sent mail.
- Discard closes a new message without trying to delete an unsaved draft on the server. When autosave is running, Brev waits for it and keeps the draft open if deletion fails.

- Auto-Reply has a subject field where the account supports it, and hides options the account can't store, such as weekday repeats on Gmail. Turning the responder off and saving now says it is disabled.

- Create a top-level folder from an account's context menu in the sidebar; Gmail accounts call it New Label…, and nested ones are New Nested Label…. A message's Labels menu can create and apply a new label in one step.
- Fixed: the sidebar did not show a new, renamed or deleted folder or label until a later refresh or relaunch, unless that folder was the one open.
- Fixed: on Gmail accounts the message Labels menu listed internal IDs such as Label_7 instead of label names, and never showed which labels a message had.

- New installations use Graphite in dark mode and Paper in light mode. Carbon, Obsidian, Ash and Plum bring the collection to 45 themes. Saved choices and transparency settings carry over. The theme browser previews both panes, searches by name and lets you try five accent presets without losing a custom color.
- Mail, Calendar, Contacts and Tasks share a canvas across panes. Selections and initials use quieter colors, with improved text contrast across the collection. Calendar keeps each event’s color on its edge.
- Contacts uses a continuous list with a jump menu for longer directories. Tasks groups by due date or list. Select a task separately from completing it, and undo the last change.
- When iPhone Duo lies flat in landscape, messages get more width. Switch between Mail, Calendar, Contacts and Tasks along the right edge on unfolded landscape Duo and wide landscape iPad. On iPhone, tap the magnifying glass to search without keeping a search row above the list.
- On iPhone, search hides the bottom mode switcher until you close search. On iOS 18 and later, Mail suggestions use your theme across the entire search pane, including on unfolded Duo.

- Choose Chime, Ripple or Tap for new mail in Settings → Notifications → Alert tone. Use Test notification to hear your choice. The default remains the system sound.

- Choose folder icons and colors on Mac, iPhone and iPad. Subfolders inherit each choice independently, with separate overrides and resets. Favorites and Move To show the same choices.
- The Mac mail window now shrinks with the sender sidebar open, preserves room to read, and brings the sidebar back when space allows. Switching reader layouts keeps your sidebar draft, conversation, search scope and pending confirmations in place.
- Compact on Mac now uses smaller mailbox headings, sidebar labels, search and message text. Other densities keep their sizes.
- The optional Mac new-mail alert gives the sender more emphasis and the preview up to two lines. Archive, Mark as Read and Reply share a single action row. Hiding previews shows one generic title.

- Calendar’s agenda aligns start and end times alongside each event. Calendar colors, locations and video meeting indicators make the day easier to scan. With larger accessibility text, times move above the title.
- Choose System, 24-hour or 12-hour time for Calendar on Mac, iPhone and iPad. Search Settings for “24h” to find Time format. Invitations and the schedule in Today follow the same choice.

- Settings → Appearance now puts the light and dark palettes first. Choose Basalt Shore for a charcoal background with seafoam accents or Carbon Night for near-black with blue accents.
- Links, buttons and selections share a clearer blue in Mono Grey and Mono Dark. Control accents adjust for contrast across all 39 built-in themes. Your saved colors and transparency preferences stay in place.
- Calendar, Contacts & Tasks are easier to find in Settings. On iPhone, the Services screen gives long calendar and contact group names room to wrap at larger text sizes.

- Calendar opens Day near the selected or first meeting. Timed events keep their calendar color on a narrow stripe with readable text alongside.
- Calendar, Contacts and Tasks now share labeled actions that wrap on narrow screens. Mac asks before deleting a task. Contact initials follow the chosen accent on both platforms.

- The four mode buttons stay in place across Mailboxes, the inbox, Calendar, Contacts and Tasks. On Mac the last row stays clear of the buttons. On iPhone the inbox keeps Search and Compose up top. On iPad and unfolded Duo you can browse events, contacts and tasks alongside their details.
- Calendar uses more of a large Mac window for the grid and shows more events on busy days. Contacts and Tasks place related fields side by side where space permits. Calendar time labels now follow the time zone used to position events.
- On iPhone and iPad, account setup explains when you can connect Calendar, Contacts and Tasks before you sign in.

- Fixed: new-mail alerts and the macOS drop-down panel now appear only for unread Inbox arrivals; sent mail, drafts, spam and trash no longer alert.
- Gmail accounts gained several features and fixes:
  - Create, rename and delete Gmail labels from the sidebar. Renaming a parent label also renames its nested labels.
  - Empty Trash and Empty Spam, which permanently delete those messages in Gmail.
  - Auto-Reply, server rules (Gmail filters) and Block Sender. Block Sender adds a Gmail filter that moves the sender's new mail to Trash, because Gmail filters can't file mail into Spam, and moves their current Inbox mail to Spam. Gmail filters have no name or on/off switch, so the rule editor hides those fields. The first time you save one, Brev asks you to grant Google's extra Gmail settings permission.
  - Gmail's Social, Promotions, Updates and Forums tabs now place mail in Updates. Receipts in Gmail's Updates tab stay in Transactions, and mail in Gmail's Primary tab still follows Brev's own rules.
  - S/MIME signed and encrypted sending, using the same local certificates as IMAP accounts. Encrypted mail with Bcc recipients is refused for Gmail.
  - Faster first sync and catch-up: message details are fetched in batches of 25.
  - Report Junk and Not Junk use Gmail's Spam label directly.
  - Fixed: Bcc recipients did not receive Gmail messages that were sent without a saved Gmail draft, or that were scheduled.
  - Fixed: Send Now on a scheduled Gmail message could wait for the next delivery check when another check was already running.
  - Fixed: Gmail accounts could not send mail, save drafts or load send-as addresses. Each attempt failed with "The Gmail request could not be created."
  - Fixed: on a Gmail account without filters, server rules, saving a rule and Block Sender failed with "Gmail returned data Brev could not read."
  - Fixed: deleting a Gmail label left its nested labels behind. They are now deleted with it, as in Gmail and as the confirmation says.
  - Fixed: Block Sender failed on Gmail with "Gmail rejected the request", because Gmail refuses filters that file into Spam.
  - Fixed: a Gmail label created in Brev could not get a nested label, be renamed or be deleted until the next full sync.
  - Fixed: Report Junk on Gmail failed with "Gmail rejected the request (HTTP 400)".
- Fixed: confirming Block Sender did nothing, in the message list, the unified inbox and the reader.

- On iPhone and iPad, Mailboxes distinguishes accounts, selected folders and unread counts more clearly. Message initials have stronger contrast, conversation text uses more of the reading column, and Quick Reply follows that column on wide screens.
- New iPad windows show the inbox alongside the reader when space permits. Settings shows the selected category above its detail pane. Account setup, compact compose controls, large-text recipient fields and the Calendar, Contacts and Tasks screens now follow the same visual conventions. The assistant’s attachment and send controls have larger tap targets.

- Switch between Mail, Calendar, Contacts and Tasks in the main window. The four icons have tooltips on Mac and adapt to the available space on iPhone and iPad. The Mac Window menu still opens separate windows.
- Choose which services to connect after adding a mailbox. New connections sync immediately and follow the mail fetch schedule. Older settings and editing permissions stay unchanged.
- On iPhone, open Search from the inbox toolbar, see more of each conversation and select individual messages in an expanded thread with aligned checkmarks.
- Start a new message from the empty reader on iPad and unfolded iPhone Duo. Switching sections on Duo keeps setup and navigation controls clear of the fold.

- Added cache-only Attachment Q&A and offline hybrid on-device semantic search (Slice 8 of the expanded mailbox agent harness):
  - Extended `LocalAttachmentTextIndexing` (`BrevBackend`), `SQLiteSyncStore` / `InMemorySyncStore` (`BrevSyncEngine`), `IMAPSMTPBackend`, and `GmailAPIBackend` with cache-only attachment text read and search queries (`indexedAttachmentTexts`, `searchIndexedAttachments`), keeping Trash and Spam permanently excluded and never downloading unindexed attachments.
  - Added `read_attachment_text` across `MailboxToolRuntime`, `MailboxAgentRunner` (wrapped in `<<<UNTRUSTED_EMAIL_CONTENT>>>` with filename citations), and macOS `LocalMCPBroker` (with audit logging, mid-flight consent checks, OTP/link redaction, and a 16 KiB per-attachment cap).
  - Added offline, zero-network `LocalSemanticSearchIndex` and `LocalHybridSearchRanker` (Reciprocal Rank Fusion, `k = 60`) in `BrevAI` combining locally available Apple `NaturalLanguage` sentence embeddings with deterministic bilingual English/Norwegian concept vectors, wired into `MailboxToolRuntime.searchMessages` while preserving every metadata filter and Trash/Spam exclusion.

- Added smart mailbox and calendar workflows powered by encrypted local memory and cache-only intelligence (Slice 7 of the expanded mailbox agent harness):
  - Added voice-matched Compose/Reply cues (`ComposeVoiceStyleContext`) injecting local `.identityAndStyle` memory facts plus up to 3 OTP-redacted recent Sent samples to the recipient/domain with zero network calls.
  - Added `MeetingPrepBriefBuilder` (linking upcoming meetings to attendee threads, open tasks, and conflicts), multilingual English/Norwegian `CommitmentExtractor` (resolving relative deadlines into 1-click `FollowUpReminder`s), `InvoiceRadar` (ranking payment failures, unpaid invoices, and receipts with extracted amounts and non-destructive filing proposals), and calendar-aware thread "Catch Me Up + Next Step" summary context (`ThreadCalendarSummaryContext`).
  - Added built-in Assistant tools `prepare_meeting_brief`, `extract_commitments`, `scan_invoices_and_receipts`, `propose_mail_rule` (blocking destructive delete/forward rules fail-closed and saving only after user confirmation), and `propose_smart_mailbox`.

- Fixed a race on Mac that could switch an account back to its previous AI provider just after choosing a local agent.

- Added macOS local CLI harness auto-detection, 1-click ACP sign-in, and direct loopback local-server attach (Slice 6 of the expanded mailbox agent harness):
  - Added `ACPHarnessCatalog`, `LocalACPAgentSettings` (off by default, device-local only), and strictly loopback-only `ACPLocalServerProbe` (`127.0.0.1` for `opencode serve` / `codex app-server` with zero bridge needed).
  - Added **Settings → Writing → AI Writer → Local CLI agents (ACP)** on macOS (`LocalCLIAgentsSettingsGroup`): 1-line copyable `brev-agent-bridge install` command, live bridge connection status, detected harness list (*OpenCode*, *Mistral Vibe*, *Antigravity*, *Claude Code*, *Codex CLI*, *Gemini CLI*, *Goose*, plus custom ACP command), 1-click **Sign in…** via ACP `authenticate`, **Use in Chat** activation, and a **Prefer Mistral Vibe subscription login** toggle that unsets `MISTRAL_API_KEY` in Vibe's child environment so Le Chat Pro/Team keyring auth is not overridden.

- Added the macOS App-Sandbox-safe local ACP agent bridge and zero-dependency ACP client (Slice 5 of the expanded mailbox agent harness):
  - Added bundled companion CLI `Contents/Helpers/brev-agent-bridge` (`BrevAgentBridge` target in `apps/macOS/Project.swift`) supporting `install`, `uninstall`, `status`, and `serve` via a user LaunchAgent (`eu.brevmail.agent-bridge`) communicating over a bundle-isolated `0600` `AF_UNIX` socket (`acp-bridge.sock`) with same-UID `getpeereid` verification on both ends and zero TCP/UDP ports or sandbox entitlement changes.
  - Added zero-dependency `ACPClient`, `ACPAgentBackend`, `ACPBridgeHost`, and `BridgeLocalModelInferenceRuntime` in `BrevAI`: advertises `clientCapabilities: { fs: null, terminal: false }`, spawns ACP agents inside an empty `0700` scratch `cwd`, attaches only `brev-mcp`, propagates `session/cancel`, auto-denies fail-closed any inbound permission/fs/terminal request, and exposes optional offline `llama-cli` execution via `0600` prompt files.

- Added frictionless provider presets, 1-click OAuth sign-in, on-demand model discovery, Agent Memory Settings UI, and chat header engine switcher (Slice 4 of the expanded mailbox agent harness):
  - Expanded `AIProviderKind` and `AIProviderBackendResolver` with native/preset routing for **OpenRouter** (1-click OAuth PKCE sign-in via `ASWebAuthenticationSession`), **OpenCode (Go / Zen)**, official **ChatGPT OAuth 2.0 + PKCE** (behind build-time `BREV_OPENAI_OAUTH_CLIENT_ID`, failing closed when unset), **Anthropic Messages**, **OpenAI Responses**, **Mistral**, **Google Gemini**, **Ollama**, **LM Studio**, and local **OpenCode Server (`127.0.0.1:4096`)**.
  - Added goal-first 3-category provider setup in Settings → Writing → AI Writer (`On this device`, `Subscriptions & One-Click Sign-In`, `API Keys & Local Servers`), strictly user-initiated **Load models** discovery (`AIProviderModelDiscovery`), and a 1-click engine switcher menu on the Assistant header transparency pill when multiple providers are enabled.
  - Added **Settings → Writing → AI Writer → Agent Memory** (`AgentMemorySettingsGroup`) to inspect, search, filter, add, pin, edit, pause, delete, or clear encrypted device-local memory facts, and exposed the separate off-by-default Calendar/Tasks and Agent Memory read-only opt-in toggles in **Settings → Privacy & Security → Agent access**.

- Upgraded Brev's built-in Mailbox Assistant with live streaming, native multi-step tool calling, and inline approval cards (Slice 3 of the expanded mailbox agent harness):
  - Extended `AIBackend` in `BrevAI` with capability flags (`AICapabilities`: `.streaming`, `.toolCalling`, `.promptCaching`, `.structuredOutput`, `.externalAgentSession`) and `streamTurn(_:)`, and added zero-dependency SSE streaming + native tool-calling adapters for OpenAI-compatible `/v1/chat/completions`, OpenAI Responses `/v1/responses`, Anthropic Messages `/v1/messages` (with ephemeral prompt caching), Google Gemini `:streamGenerateContent` (header-only `x-goog-api-key`), plus macOS/iOS 26+ `AppleIntelligenceAIBackend` token streaming.
  - Added `MailboxAgentRunner` in `BrevMail` running a bounded 6-round local tool loop over `MailboxToolRuntime` (Mail search/read, Calendar/Tasks conflicts & free slots, shared Agent Memory, Draft proposals, and sender cleanup), anchoring active selection context (`"this sender"` / `"this thread"`), redacting sign-in codes and wrapping email tool outputs in `<<<UNTRUSTED_EMAIL_CONTENT>>>`, enforcing verified grounded citations, and providing deterministic sender spam-cleanup fallback even for non-tool-calling local models.
  - Added inline streaming status and confirmation cards (`MailboxAgentCleanupReviewCard` for reversible Spam + Block / Trash / Archive via `UndoQueue` or typed `DELETE N` for permanent delete, `MailboxAgentMemoryReviewCard` for prompt-injection-guarded memory updates, and `MailboxAgentDraftReviewCard` for review-before-save drafts) across both the Assistant pane and the right-hand Mail Context chat sidebar with Norwegian Bokmål (`nb`) localization.

- Powered the Today (`I dag`) overview and Assistant welcome screen with zero-network proactive local intelligence (Slice 2 of the expanded mailbox agent harness):
  - Added `ProactiveAssistantEngine` and `TodayProactiveBriefing` to project today's cached meetings and due/overdue tasks, flag overlapping meetings and cross-calendar duplicate bookings, surface unresolved payment/system/security alerts (automatically folding `Warning` + newer `Resolved` alert pairs), and highlight active pinned memory context.
  - Improved local `InboxClassificationPolicy` and `PeopleUpdatesClassifier` to keep automated notices (including Norwegian invoices/receipts, search listing alerts, App Store Connect/TestFlight notifications, and sign-in codes) out of **Waiting on you** while keeping real human replies and VIP/memory-recognized contacts prioritized at the top.
  - Added a reversible **Quick sweep** review sheet on Today for expired sign-in emails (>15 min, unflagged), folded resolved alert pairs, and unread promotions, backed by `UndoQueue` (Archive or Move to Trash), plus a **Today's radar** strip on the Assistant empty screen and an optional zero-network on-device Daily Brief (`ProactiveDailyBriefGenerator`, strictly gated on `proactiveOnDeviceTriageEnabled` and `isOnDeviceZeroNetwork`).

- Added the shared local mailbox agent tool runtime, calendar conflict analysis, and encrypted sandboxed Agent Memory (Slice 1 of the expanded mailbox agent harness):
  - Added `CalendarConflictAnalyzer` in `BrevCalendar` to detect overlapping meetings, cross-calendar duplicate bookings, and incoming invite collisions alongside working-hours free-slot suggestions.
  - Added encrypted, device-local `AgentMemoryStore` (`agent-memory.brv1`, `LocalStoreCipher` AES-256-GCM inside Brev's sandbox, excluded from backups and iCloud sync, disabled in mock/demo mode) with secret/OTP/IBAN/payment-card rejection, prompt-injection write guards after untrusted email reads, pause/forget/clear-all controls, expiry, and bounded prompt summaries.
  - Added shared `MailboxToolRuntime` unifying cache-only Mail, Calendar/Tasks, Agent Memory, and built-in-only staged sender cleanup (with reversible `UndoQueue` spam/trash/archive moves + sender blocking, and `DELETE N` typed confirmation for permanent deletion) across the built-in assistant and macOS `LocalMCPBroker`.
  - Extended macOS `LocalMCPBroker` with `get_cache_coverage`, `read_thread`, structured `search_messages` filters, and separate off-by-default device-local opt-in read-only scopes for Calendar & Tasks (`list_calendar_events`, `find_scheduling_conflicts`, `find_free_slots`, `list_tasks`) and Agent Memory (`read_user_memory`), keeping them hidden from `tools/list` and fail-closed unless opted in.
  - Redacted sign-in codes and verification links in `MailboxChatController` message headers and snippets before constructing mailbox chat prompts.

- Search in Mac mail, Find, Move, Settings, attachments and the command palette now shares a field style. Settings keeps the selected category visible during search, avoids repeated names and keeps phone results above the search field.
- Rules and Signatures have shorter guidance. Adding an account takes less space when only one provider route is available. Smart Views explain how to populate empty lists. Subscriptions and All Attachments use the available width. The Assistant avoids duplicate provider names and uses singular labels for a single message.
- Reply and Quick Reply now follow a selected message within a conversation. Brev keeps unsent text with its intended recipient and warns if the selected message has no usable reply address. Narrow Mac windows show the inspector over the reader when requested and restore the wider layout when space permits.
- Fixed a crash when unfolding iPhone Duo to show the mail reader. Browsing folders now stays in Mailboxes through a fold and reopen.
- Mailboxes on iPhone and iPad shows more folders above Calendar, Contacts and Tasks. Folder colours match Favorites, account dots distinguish mailboxes, and the selected row uses the same highlight as the inbox.
- On iPhone Duo, Search and Quick Reply keep focus while the keyboard opens and the display folds or rotates. Calendar, Contacts and Tasks keep setup and Done accessible without a connected account. Mailbox rows and disclosure buttons have separate 44 pt touch targets.
- Preview an attachment from the draft before sending. Use the image button on Mac or the paperclip menu on iPhone to insert an image into rich text. Files can still be attached separately, including the same image.
- Detached Mac readers now offer Reply at the bottom. Quick Reply, inline editing and compose windows use the paper plane for Send. Schedule Send shows a given time only once.
- Agent approval sheets show every requested message in a scrollable list. Archive and Move buttons name the action and number of messages.

- On Mac, right-click an expanded thread’s reply to act on that specific message. Double-click to open it in a separate window. Search now groups scope, match count and Filters together, including in narrow columns.
- Schedule Send labels the next 8 PM correctly after 8 PM has passed. The confirmation button now uses the Norwegian translation.
- Mac search has a taller field and a short prompt that matches the search scope. Hover over the field for an example query.
- Inbox headings show the active mailbox and unread count. Mac keeps the profile switcher, aligns Quick Reply with the message and marks attachments in sender history. iPhone and unfolded Duo keep more of the list readable above Compose.
- Retry a message that failed to load without closing the conversation. Manual setup shows the full server name and resolved username, with the template still available to edit. The offline demo previews settings and skips the disabled password field when you press Return.
- On Mac, the sender panel puts Reply, Calendar, Contacts and sender details below the address. Open sender details for first and last contact dates, or search recent mail by sender. Mail and Settings use clearer headings, aligned controls and quieter dividers.
- All Attachments on iPhone has one search field alongside the file type filter. On an unfolded iPhone Duo, opening a conversation keeps the message list compact. Use the chevron to expand the conversation in the list.

- Mac inboxes now start with Comfortable spacing and two preview lines. Saved choices still apply. Larger mailbox and conversation titles, clearer sender names and a roomier search field carry through to the revised Settings typography and mail preview. A subtle divider separates the list and reader, and the selected row shows keyboard focus without a bright frame around the pane.

- First launch and Add Account share a provider picker on Mac and iPhone. Accounts puts Add Account above the account list. When Microsoft sign-in is unavailable, Outlook setup explains the limitation and offers manual IMAP settings.
- Mail lists emphasize the sender. Mac adds New Message to the sidebar and shows sender details by default unless you’ve hidden the panel. iPhone puts search above the inbox and quick reply in the reader. On an unfolded iPhone Duo, mailboxes and messages share one half while the reader uses the other. An unsent quick reply follows the selected message across folds.

- On Mac, use the arrow beside a conversation to show or hide replies. Date headings stay visible when collapsed, and the first heading offers Collapse All or Expand All when there are multiple sections.
- Folder lists reuse the existing conversation counts and sorted rows when you open or close date groups.
- Confirming Delete keeps the selected message through dialog dismissal in both individual and unified inboxes.
- HTML messages show alternative text for broken images when available. Styled action links keep a visible outline in dark mode.

- Find in Message on Mac shows counts immediately for short plain-text searches, searches the message and quoted replies together, leaves search terms uncorrected and makes the match count available to VoiceOver. Return and Shift-Return move between matches and reveal hits in quoted replies. Escape exits Focus Reading when Find is closed.
- Long messages prepare in the background. HTML can appear while remote images are still loading. If the formatted view fails twice, Brev shows plain text and a Retry button.
- Compose avoids repainting unchanged formatting and keeps inline images through Undo and Redo after autosave. On iOS, rich text picks up missing theme colors while keeping custom colors. File and photo pickers prepare smaller previews asynchronously and explain import failures.

- Brev Nightly on Mac now includes the Microsoft client ID for Microsoft 365 and Exchange Online sign-in. Account setup recognizes work addresses that use Microsoft 365 mail servers. Builds missing the ID explain why sign-in is disabled.

- Gmail loads older mail by label beyond the initial cache. A provider pause shows when to retry, keeps cached search available and applies across the account. Offline changes wait for any earlier replay to finish.
- Unified Inbox keeps paged mail and selection during refreshes and temporary account failures. Keyboard steps reuse the visible order, and bulk actions and Undo group messages once per source.
- Empty folders distinguish offline access, an incomplete cache and a sync failure. Mail panes show keyboard focus and respect Reduce Motion.

- On Mac, opening a window while the first HTML message loads no longer risks a stall during font initialization.
- Large folders reuse their sorted list when just the preview text changes. If a refresh fails, the folder keeps its messages and selection while you retry.
- All Attachments shows cached files in batches. Today shows each account as it finishes loading and offers a retry if some mailboxes could not refresh.
- On Mac, use Focus Reading (⌃⌘R) to temporarily hide the mail columns and Find in Message (⇧⌥⌘F) to highlight text. Long quoted replies can be expanded, and search reveals them automatically.
- The reader gives paragraphs more space and lets wide receipt tables scroll separately from the message. Unaligned totals line up on the right. The new controls and privacy fallback include Norwegian Bokmål.

- Compose only offers addresses for the current input and sender. Attachment content searches keep accounts separate even when two messages have the same local ID.
- Keyboard navigation reuses the folder index. Incoming search pages retain the open conversation in a single update.

- Stepping through mail with the Sender inspector open avoids refreshing the whole window. Compose keeps recipient suggestions steady as contacts arrive. Today opens the chosen conversation once after its full list closes, even on a double-click, and Retry stays readable in narrow mailboxes.
- Receipt headings follow their column alignment. An unavailable staged Drive file asks for a fresh save and keeps the sheet title at the top. IMAP Subscriptions scans each account cache once per lookup.

- Today opens the full list behind either conversation count. The macOS Reply button opens a reply draft with one click and offers Reply All and Forward in its menu. All Attachments distinguishes loading, an empty mailbox, and a search with no matches.
- Unified search merges arriving results incrementally. Conversation readers and the command palette reuse their current ordering, and Subscriptions batches local lookups across folders.
- Compose shows local recipient suggestions while the provider responds and keeps the keyboard selection by address. Autosave tracks edits without rescanning preserved quotes on each keystroke. Saving an attachment to Drive stages its file off the UI thread and reads it when the upload begins.

- On macOS, Flagged explains how to add the first message, Today owns the inbox overview, and selecting a sender in the reader opens their details. Subjects stand out when scanning a folder. Sync interruptions offer retry and provider details in the mailbox sidebar.
- The reader gives preview-only messages an inline retry, shows link warnings in the selected app language, and keeps long lines of preformatted HTML inside a scrollable code block. HTML receipts use row separators and retain the sender’s column alignment.

- Returning to a message during rapid navigation starts a fresh reader load. A late response from the first visit can no longer leave the reader showing only a snippet. The reader checks HTML for remote assets and trackers off the UI thread, and the blocked-image cache accounts for document size.
- An arrival or deletion on the first page of a folder preserves overlapping pages already loaded. Refreshing a fully loaded folder can reveal older mail moved into it, and repeated deletions no longer leave gaps when scrolling. Bulk read and flag actions update the navigation list once per batch.
- Gmail polls compare affected messages, and retention checks all folder policies in one pass. A late sync completion can no longer reconnect a disconnected account. Background notifications and silent push wakes use cached arrival watermarks, and live badge updates reuse counts from unaffected accounts.

- Polished expanded inline mail thread lists on macOS and iOS so nested replies read unmistakably as grouped conversation items:
  - Added a continuous curved vertical thread connector rail descending from the expanded parent row's avatar (or unread-dot axis when avatars are hidden) with rounded `├─` / `╰─` branches into each nested child.
  - Indented nested child rows—including their unread indicator dots, smaller avatars, hover highlights, and rounded selection tiles—inside a unified subtly recessed container to the right of the connector rail, removing the legacy full-width leading selection bar on child rows.
  - Kept the macOS collapse disclosure chevron and a compact pill count visible on expanded parent rows even while a child reply is selected, omitted the hairline divider between an expanded parent and its first child, and added clean closing spacing and a bottom separator after the final child before the next top-level thread.
  - Propagated `showSenderAvatars` and selection-mode alignment into `ThreadInlineChildRow` across both folder lists and All Inboxes while preserving flat lazy `InlineThreadListRows` construction (#269).
- Added opt-in iOS APNs silent-wake wiring, Gmail `users.watch`/`users.stop` management, and a deployable reference Zero-Content Wake Relay (`tools/push-wake-relay/`):
  - Enabled `aps-environment` + `remote-notification` on iOS only (keeping direct-download macOS Developer ID builds strictly free of APNs entitlements), calling `registerForRemoteNotifications()` solely when the user opts into **Settings → Notifications → Closed-App Push (Self-Hosted)**, retaining the APNs hex token memory-only in `PushDeviceTokenStore`, and unregistering immediately on opt-out.
  - Added provider-neutral `PushWatchManaging` in `BrevBackend` and implemented Gmail `POST /users/me/watch` + `POST /users/me/stop` in `BrevGmail` with `GmailPubSubTopicValidator`, automatic 6-day watch renewal before Gmail's 7-day expiry, and optional **Gmail Pub/Sub topic** configuration in Settings.
  - Shipped a zero-dependency Cloudflare Worker reference wake relay (`tools/push-wake-relay/`) and design doc (`docs/design/push-wake-relay.md`) that maps Gmail Pub/Sub or generic webhooks to silent APNs `content-available: 1` wakes carrying only opaque `acct-<uuid>` tokens and zero credentials or mail content.
- Improved macOS and iOS mail notifications to match daily-driver mail clients out of the box:
  - Enabled local new-mail notifications by default on macOS and iOS, prompting OS notification permission automatically once after you add your first real account (skipped in demo/mock mode).
  - Added scene-less `NewMailNotificationCoordinator` on `AppSession` so standard notification banners and unread badge updates now fire reliably both when all macOS windows are closed (with Background Mail enabled) and during cold iOS `BGAppRefreshTask` background wakes.
  - Added **Alert for** notification filters in **Settings → Notifications** (**All Inbox mail**, **People & VIPs**, and **VIPs only**), conversation thread grouping for notification banners, and automatic cross-device dismissal of delivered notifications when messages are read, archived, or deleted elsewhere.
  - Removed the stray passive `"Checking for new mail…"` reminder banner that macOS previously scheduled on backgrounding.
- Added **Automatic** mail fetch as the new default schedule alongside Mimestream-speed live sync for Gmail and Microsoft 365:
  - Native Gmail accounts now run lightweight 20-second `history.list` delta sync automatically while active (pausing cleanly when set to `Manually` or a fixed interval, with exponential backoff on transient failures), plus an opt-in **Instant Gmail push (IMAP IDLE)** toggle in **Settings → Accounts** that opens a direct, read-only `EXAMINE INBOX` + `IDLE` wake connection to `imap.gmail.com:993` using your existing Google OAuth sign-in for ~1–2 second delivery with zero intermediary servers.
  - Native Microsoft 365 (Graph) accounts now run lightweight 45-second `messages/delta` live checks automatically while active.

- Improved macOS message-list scrolling and Gmail/list search responsiveness:
  - Eliminated per-row macOS scroll stalls: cached macOS `calendar` and `absolute` row date labels in `MessageListDatePresentation` (avoiding 3 uncached ICU `DateFormatter` + `Calendar` calls per cell), removed duplicate Gmail label chip scans in `MessageListRow`, stopped `BrevAvatarView` from triggering a redundant `@State` second render on warm avatar cache hits, decoupled `MailNavigationState.selectedHeader` from `currentFolderHeaders` scroll-pagination appends so `loadMore()` no longer invalidates the reader pane or open AI Sidebar, and extended `MailLiveScrollMonitor` to suppress hover repaints during discrete mouse-wheel scrolling.
  - Accelerated Gmail and list search: hydrated and streamed the first 16 visible page-1 Gmail server hits before fetching the remainder of the page, added a fast 500-row cold local-preview path with single-flight background `CachedHeaderIndex` warming, paced 1–2 character mid-word remote Gmail prefixes, reused in-memory `labelCatalog` and gated `matchedAttachmentNames` behind attachment-index consent, hoisted all `NaturalLanguageSearchPlanner` regexes to precompiled statics, isolated macOS search keystrokes via `MailNavigationState.hasActiveSearch` and `MacListSearchBarLeaf`, fixed the per-keystroke `UnifiedInboxPresentationSnapshotCache` miss, and throttled multi-account partial search updates.
- Improved macOS sidebar hierarchy and inspector clarity:
  - Moved **Smart Views** directly beneath Favorites and above accounts on macOS (matching keyboard arrow navigation order), color-coded built-in Smart View icons with each theme's category palette (reserving red exclusively for deletion), and kept a subtle muted disclosure chevron visible when Smart Views is expanded.
  - Auto-hid the redundant default single-entry **Favorites → All Inboxes** section when only one account is active and Favorites hasn't been customized (keeping Favorites visible for multi-account workspaces, customized shortcuts, and active All Inboxes selection, with **Edit Favorites** still reachable via context menu).
  - Unified Norwegian sidebar and Settings copy for flagged/starred mail (`Flagget` / `Kun flagget`) so the yellow flag icon matches consistently across Gmail folders and Smart Views.
  - Added a subtle unread indicator dot and semibold subject emphasis to unread rows in the right-hand Sender sidebar's **Recent mail** list.
- Fixed: Gmail accounts now enable **Archive** (`archivebox`, `E` shortcut, swipe/context menu, Triage, Subscriptions, Unified Inbox, and local rules) by exposing a synthetic `ALL_MAIL` (`.allMail`) destination alongside capability-driven archive resolution, and now display accurate sidebar unread counts hydrated from Gmail's `labels.get` endpoint and local SQLite cache fallback (updating live on read/archive mutations).
- Fixed: replaced the opaque theme-coloured top toolbar gradient in the macOS mail list and message reader (plus sticky list headers and the reader bottom quick-reply fade) with Brev's luminance-neutral blur-only `MailWindowScrollEdgeBlur`, eliminating the dark gradient stripe across translucent windows over bright backgrounds and light HTML emails.
- Fixed: clicking an earlier message in the right-hand Sender sidebar (or a Mailbox Chat citation) no longer wipes `currentFolderHeaders` and blanks the reader and sidebar to "No message selected". Same-folder selections now switch directly without dropping loaded headers, off-page and cross-folder selections preserve the clicked message header across folder reload, and All Inboxes stays in place when the clicked message is already loaded.
- Fixed: macOS **Full windows** transparency now applies to the mail list, message reader, and Settings panes instead of keeping non-sidebar surfaces opaque. Default `Subtle` mode now uses translucent `.underWindowBackground` material rather than opaque `.windowBackground`, `BrevMailRootView` no longer double-paints the `.content` opacity layer on macOS, and split-view column clearing re-runs live when transparency settings change.
- Moved macOS mail search from the reader toolbar to a collapsible in-pane search bar at the top of the message list column. Click the magnifying glass beside Filter (or press Option-Command-F) to open a full-width search field directly above the scope bar and results; active queries stay open while reading messages and collapse cleanly when cleared or dismissed with Escape, eliminating the duplicate query summary row and leaving the reader toolbar dedicated to message actions.
- Fixed: with more than one account, marking several messages read or unread, or moving them, could change the wrong account's unread count. Accounts share folders such as Inbox, and the change went to the first account that had the folder. It now goes to the account shown in the list, and is skipped rather than guessed when the account is unknown; the next refresh corrects it (#281).
- Fixed: in sample-mail (demo) mode on macOS and iOS, Brev opened on the work Inbox while the sidebar showed the private account, with no mailbox selected. The background retention pass switched the sample mailbox and cleared the selection (#281).
- Fixed: VoiceOver could not open All Inboxes and other Favorites in the Mac sidebar; the rows had a label but no press action (#281).
- Brev has a new icon: a metal origami paper plane (#408). It shows a light version in light mode and a dark version in dark mode on macOS and iOS; tinted and clear modes show the plane alone, and macOS 14–15 and iOS 17 show the light plane. Nightly sets the same plane on an indigo background. The sign-in screen shows the same plane.
- The app-icon picker (Frost, Smoke, Obsidian) is gone from Settings. An earlier choice, including an iOS alternate icon, falls back to the new icon, and settings backups that contain one still import.
- macOS looks like Brev rather than Apple Mail (#405):
  - Mailboxes, labels and accounts have their own colours: sidebar icons are coloured by mailbox type (custom folders stay neutral), label chips by label name, and each account has a colour shared by its sidebar card, its header dot and its dot in All Inboxes. Every theme derives the eight colours from its own surfaces and passes 3:1 for icons and 4.5:1 for chip text.
  - Account cards above the mailboxes show one account's folders at a time when more than one account is set up.
  - Message rows in All Inboxes drop the account-name line in favour of the account dot (VoiceOver still reads the account), and macOS rows show the time today, Yesterday, the weekday this week and then a short date instead of an age such as "1h".
  - The list column names its mailbox in a large title with the filter at its right edge, and the reader's actions, the AI Sidebar button and the mailbox-sidebar button are flat icons without the macOS 26 glass capsules and rings, so they no longer crowd into the sender panel. The sidebar button sits where the system one did and moves to the list while the mailboxes are hidden; View > Hide Sidebar and Control-Command-S still work.
  - The AI Sidebar takes the mailbox sidebar's surface and a hairline edge instead of a brighter opaque panel. Its Sender and Mailbox chat tabs sit in its toolbar row as pills and each use the full height, replacing the drag-to-resize split. The sender shows as a card (identity, first and last seen on their own lines, accent actions) in readable text, without the cached-message count; the email keeps its domain when shortened; Recent mail leaves out the message already open; and an ask field at the bottom, level with the reader's reply field, opens Mailbox chat.
  - Settings on the Mac has the same look. Its sidebar icons are coloured, accounts carry their colour from the mail window, a category's panes are soft pills, buttons share one compact shape, deleting and reordering are flat icons, and lists are flat rows with hairlines instead of boxes inside boxes. Red is used only for deleting, and deleting a signature, a downloaded AI model or a saved AI provider asks first.
  - Settings is easier to use: arrow keys and Return work in its search field, and results open the right disclosure; Notifications separates new-mail alerts from the Dock badge and no longer repeats a permission you already gave; Mailbox View is split into Reading, Mailbox list, Sorting and grouping, Keyboard and Folders; Folder Sync and Mail Storage share one mailbox picker; Auto-Reply and server rules show one note for accounts that do not support them.
  - Settings text no longer uses internal terms (Sparkle, appcast, IDLE, backend, roadmap), and the warning before resetting local mail says that unsent drafts and changes are lost. In Norwegian, the confirmations for deleting S/MIME data now ask for the word that works, DELETE.
  - Fixed a crash when opening Settings on macOS 27.
- Fixed: on macOS 27, Brev quit within seconds of launch when its window was shorter than about 850 pt in English (770 pt in Norwegian), most often with the AI Sidebar open. The empty reader's hint text asked AppKit for that much height and the window's split views looped on layout until AppKit stopped the app. The reader column no longer passes its content's minimum height to AppKit (#407).
- Improved mailbox switching and scrolling in long message lists. Brev now builds parent and reply rows on demand when threads are expanded or more messages load. Large folders, All Inboxes, and search results do less work on the main thread, and the iOS Mailboxes sidebar resolves favorite selection once per update.
- Moving through a message list with the arrow keys, or clicking from one message to the next, now redraws only the two rows whose selection changed. Each step used to rebuild the whole list and the sidebar as well. In a release build, a step in a 1,533-message inbox takes about half the main-thread time it did (median 33 ms instead of 66 ms on the test Mac mini) (#269).

- Fixed SQLite Gmail depth-limit crashes, accelerated high-volume search/triage/date-grouping, and resolved macOS toolbar, inspector, list, and reader UX defects:
  - Eliminated SQLite expression-depth crashes (`>1,000` depth) and high-volume search/triage latency in `BrevBackend` and `BrevGmail`: bumped `SQLiteGmailAccountStore` to schema v8 with an indexed `gmail_attachments.message_id` column, rewrote `pruneCachedContent` / `deleteAttachmentCacheRows` using `TEMP TABLE` + `NOT EXISTS` and batched `removeCachedContent` / `scrubContentFromMessages` in 200-ID chunks, added a dedicated WAL read-only SQLite connection and parallel AES-GCM decryption (`DispatchQueue.concurrentPerform`), patched `CachedHeaderIndex` incrementally in-place on `applyStoreDelta` (and skipped `mutationVersion` invalidation on no-op background polls / unchanged label refreshes), raised `maxIndexedHeaders` from 5,000 to 25,000 with cursor streaming beyond the cap, replaced N+1 encrypted body lookups with `cachedBodyMessageIDs` + batched `cachedBodies` + a bounded 1,000-entry normalized body cache, added Darwin SIMD `memmem` normalized substring matching (`SearchTextNormalizer.containsNormalized`), indexed `MockBackend.search`, and added an opt-in `BREV_MOCK_EXTRA_MESSAGES` stress seeder.
  - Eliminated main-thread message-list date grouping and read/flag mutation stalls in `BrevMail`: replaced per-row `Calendar` day/month/year boundary queries in `MessageListDateGrouping` with precomputed `TimeInterval` thresholds and lazy title caching, added in-place read/flag metadata patching in `MessageListPresentationSnapshotCache`, lowered local/auto search debounce to 100 ms with 32 ms streaming update coalescing (`SearchPartialUpdateThrottle`), and pre-normalized `MessageSearchFallback`.
  - Polished macOS toolbar, inspector, message list, and reader UX across `BrevMail`, `BrevDesign`, and `BrevThemes`: kept macOS reply and filing Liquid Glass toolbar capsules invariant across reader widths and inspector toggles, removed `MailContextInspectorTitlebarProbe` (`allowsFullHeightLayout = false`) in favor of `.inspector`'s native full-height toolbar section with a single trailing toggle, added synchronous frame-0 `SenderContextSnapshotCache` reads with visible dark-mode loading skeletons and rapid-selection-only (150 ms) debouncing, lowered macOS split-column minimums and moved the reader floor to `.navigationSplitViewColumnWidth` (cutting 4-column `window.minSize` by 296 pt while fitting 3-column workspaces cleanly at `1,024×768`), filtered raw Gmail system label IDs (`INBOX`, `IMPORTANT`, `CATEGORY_*`) and placed compact label chips inline on the message preview row for uniform row height, aligned list loading skeletons to top with density-matched avatars, switched `BrevChip` selected outlines to `.strokeBorder`, unified `"AI features"` copy and hid generic `"Account"` search-scope fallbacks, added an active search results summary bar (query, localized hit count, clear), softened `brevMonoLight` avatar greys, added `tabular-nums` to semantic HTML data tables, and fixed dark-mode CSS specificity (`:where(...)`) so monochrome HTML links render in `theme.info` instead of inheriting body text color.

- Accelerated mailbox search, scrolling, and message selection, and polished macOS inspector, sidebar, list, and reader UX:
  - Eliminated Gmail/IMAP search and selection latency across `BrevBackend`, `BrevGmail`, and `BrevSyncEngine`: added process-wide `NSLock`-protected in-memory OAuth token caching in `KeychainTokenStore` (avoiding 51 serialized Keychain IPC calls per search page), pre-normalized `PreparedSearchQuery` and an ASCII fast path in `SearchTextNormalizer`, precompiled static regexes in `HTMLTextStripper`, lock-free RFC 2822 fast date parsing (`parseRFC2822Fast`), stripped inline MIME `body.data` before persisting metadata rows in `SQLiteGmailAccountStore`, moved AES-GCM decryption and JSON decoding outside the SQLite store lock, added a `mutationVersion`-validated in-memory `CachedHeaderIndex` (up to 5,000 newest headers + sender index) for instant sender context and local search previews, ran Gmail server search page 1 concurrently with local previews using `.metadata` fetches and a bounded in-memory metadata cache, short-circuited attachment index queries when consent is off, prioritized `INBOX` over `IMPORTANT`/`STARRED` in `GmailAPIBackend.primaryFolderID`, and tightened `SQLiteSyncStore` FTS5 query deduplication, chunk sizing, and SQL `has_attachments` filtering.
  - Eliminated app-wide macOS scroll, selection, and reader rendering overhead in `BrevMail`: removed macOS `AnyView` type erasure in `MailRootRenderStage` (preserving iOS stack protection), replaced `.withinWindow` `CABackdropLayer` gaussian scroll-edge blurs with lightweight theme gradients in `MailWindowScrollEdgeBlur`, precompiled static regexes in `MessageRemoteContentDetector` and `HTMLBodyDocument` with an 8 MiB `NSCache` cost cap, debounced `HTMLBodyWebView` height remeasurement (`80 ms`, `1 pt` width threshold) and skipped redundant content-blocker reloads, guarded eager `MessageDetailView` HTML/remote-content passes when `WKWebView` owns rendering, raised `SenderContextSnapshotCache` (`300 s`, 128 entries), switched `BackgroundRecentIndexingCoordinator` to bounded cached headers, suppressed mouse-click `scrollTo` jitter and search-in-flight pin/triage rebuilds in `MessageListView`, and kept prior search results visible while refining queries in `UnifiedInboxListView`.
  - Fixed macOS right inspector, toolbar chrome, sidebar, message list, and HTML reader visual defects: attached `MailContextInspectorModifier` directly to `mailSplitView` with `allowsFullHeightLayout = false` so the inspector divider terminates below the macOS 26/27 Liquid Glass toolbar instead of slicing through action pills, moved the Search toolbar control before the trailing Inspector toggle and removed duplicate spacers, collapsed unconfigured `MailboxChatPanel` into a compact docked footer strip (`Set Up Provider…`) so `SenderContextPanel` uses full height naturally, removed duplicate `Reply / Reply All / Forward` pills from `SenderContextPanel` and fixed `.secondary` `BrevButton` border clipping, moved collapsed `Smart Views` below accounts on macOS with a larger Settings footer hit target, removed the blank `18 pt` resting gap on thread timestamps and blank preview-line gaps in `MessageListRow` with stronger unfocused selection contrast, and scoped `MessageBodyStyle` table borders and `th` rules strictly to semantic data tables (`:where(...)`, excluding `role="presentation"/"none"`, zero-border variants, nested layout wrappers, and single-column stacks) so Microsoft 365 and transactional HTML emails render without spurious grey boxes.

- macOS mailbox scroll performance and UI/UX polish across inspector, toolbar, sidebar, reader, and onboarding:
  - Eliminated macOS message-list scroll jank across `BrevMail` and `BrevAvatars`: isolated row hover state into leaf observers (`MessageListRowHoverState`) with `MailLiveScrollMonitor` suppressing hover mutations during `NSScrollView` live scrolling, raised `.defaultMinListRowHeight` from `1` to `26` on `MessageListView` and `UnifiedInboxListView`, deferred `.contextMenu` evaluation into a lazy `FolderMessageRowContextMenu` view, removed the redundant `ViewThatFits` date branch in relative-time mode, cached `SignInCodeSettings` and hoisted per-section `Calendar` date boundaries/titles in `MessageListDateGrouping`, raised avatar and relative-date cache capacities (`AvatarDisplayImageCache` 256 → 1024 with negative caching for initials-only senders, `InitialsAvatar` / `MessageListDatePresentation` 512 → 2048), checked `SQLiteAvatarCache` before a shared `CNContactStore` instance, skipped redundant SQLite UPSERT writes on persistent cache hits, made avatar resolution slots cancellation-aware, and isolated `navigation.currentFolderHeaders` Spotlight observation (`SpotlightHeaderIndexObserver` + `hasCurrentFolderHeaders`) so pagination no longer re-evaluates the 3-pane `BrevMailRootView`.
  - Fixed macOS right inspector, toolbar chrome, and Norwegian (`nb`) localization: migrated `MailContextInspectorModifier` on macOS to native SwiftUI `.inspector(isPresented:)` so the inspector border no longer cuts through the macOS 26/27 Liquid Glass toolbar pill, moved idle `"Load related mail"` / `"Include Spam and Trash"` controls into the macOS `"More message actions"` menu (keeping `RelatedConversationBar` inline only while loading or displaying results), fixed clipped `"Recent mail"` subjects and compact `SenderContextPanel` spacing/grid alignment, fixed `"Search scope"` Norwegian translation (`"Søkefelt"` → `"Søkeområde"`), localized inspector headers/metrics/folder names, fell back automated `no_reply` scope chips to the sender domain, and wrapped scope chips cleanly on narrow widths.
  - Polished sidebar, message list, reader, and account onboarding: normalized RFC 5322 quoted sender display names (`Correspondent.normalizedDisplayName`) and punctuation-leading initials (`"Porkbun Support Dept."` → `PS`), fixed Gmail/IMAP nested folder hierarchy (`Arkiv/Archive/*` leaf display names, ancestor role guard, `\Noselect` parent walking, cycle-safe `hasChildren`), hid empty `"Smart Views"` sections when no smart views are enabled, suppressed redundant single-account source lines in Unified Inbox (`showsRowSourceContext`), replaced broken blocked remote `<img>` boxes with borderless `.brev-blocked-img` placeholders, simplified the blocked remote-content banner into a single-row bar, moved macOS reader dark/original switching to a subtle header icon button, and tightened `LoginView` and `MailAccountSetupSheet` (`IMAPAccountSetupSheet` / `JMAPAccountSetupView`) with balanced vertical framing, uniform full-width connect buttons (`BrevButton(expands:)`), unified macOS sheet headers without empty `minHeight: 420` voids, and inline `"Find settings"`.

- Calm iOS/iPadOS UI redesign: decluttered toolbar chrome, compact PIM utility dock, visible mail folders, 1-line subjects, and semantic accent hierarchy (#398):
  - Decluttered iOS/iPadOS navigation chrome: moved Favorites `"Edit"` from a wide `.topBarTrailing` glass pill into a quiet inline trailing control on the `Favorites` section header (keeping 1-tap Settings leading per `#360`), removed the duplicate sidebar bottom Compose bar on regular-width iPad (`MailRootSettingsToolbarPolicy.showsSidebarBottomBar(platform:hasContent:isCompactWidth:)`), removed the redundant iPad list-toolbar manual Refresh button (`MailRootMailboxActionToolbarPolicy.showsListRefreshButton(platform:)`, keeping pull-to-refresh and `⌘R`), and hid the redundant per-card `•••` display menu on single-message iOS thread readers while softening it on multi-message threads.
  - Made the iOS/iPadOS sidebar 100% Mail-first and harmonized the macOS desktop sidebar to match: moved Calendar, Contacts, and Tasks into an opaque anchored iOS bottom utility dock (`FolderSidebarUtilityDock`, automatically switching to icon-only at accessibility Dynamic Type sizes), auto-expanded the active/primary account on first launch (`FolderSidebarIOSPresentation.startsPrimaryAccountExpanded`) with subfolders collapsed by default (`startsSubfoldersCollapsed`), and unified both macOS and iOS/iPadOS sidebars around Apple Mail's two-rail indent hierarchy, compact `26 pt` folder rows / `20 pt` semibold section headers / `16 pt` inter-group spacing, muted contrast ladder (`62%` headers, `68%` resting icons and unread counts), and calm neutral selection pills that stay visible on macOS when focus moves to the message list or reader.
  - Tightened message list scanning rhythm (`MessageListRowPresentationPolicy`): locked subjects to 1 line across iPhone, iPad, and macOS (expanding freely at accessibility Dynamic Type sizes), scaled iOS row avatars to `30 pt` with `8 pt` unread dots and subtle `0.45`-opacity row separators, and added `MailAccentHierarchyPolicy` so monochrome built-in themes (`brevMonoLight`, `brevMonoGrey`, `brevMonoDark`) lift iOS unread dots and message-list selections using their existing Nordic `info` / semantic theme tokens (zero literal colors, chromatic themes preserved verbatim).

- iPhone Duo foldable hinge layout and regular-width iOS reader chrome fixes (#384, #385):
  - Deduplicated the regular-width iOS reader toolbar (`MailRootDetailToolbarPolicy.showsRootOverflowMenu`, `CompactReaderChromePolicy.showsReaderOverflowMenu`) so `MessageDetailView` and `ThreadConversationView` own the single unified `"More message actions"` overflow menu across both compact and regular iOS widths — eliminating the stacked duplicate ellipsis menus on iPad and unfolded iPhone Duo while preserving related mail, HTML rendering toggle, thread controls, capability-gated message actions, and Ask AI (#385).
  - Replaced the unlabeled system back chevron in the pushed compact iOS reader (`compactReadingPaneDetailPane` / `compactReaderToolbar`) with an explicitly labeled `"Back"` / `"Tilbake"` (`en` + `nb` in `Localizable.xcstrings`) chevron button so VoiceOver announces a proper button name on the folded iPhone Duo landscape action rail (#385).
  - Added `MailPaneHingeLayoutPolicy` and `HingeDivisionRegionObserver` (`#if os(iOS) && compiler(>=6.4)` + `if #available(iOS 27.1, *)` over `UIView.reservedRegions(kind: .division, options: .includeInactive)`) to snap the unfolded landscape message-list column and `UISplitViewController` tiling directly to the vertical hinge (`~475 pt`), keep list timestamps and reader headers/body/reply controls clear of the 40 pt hinge band, anchor `ReaderQuickReplyBar` via `.safeAreaInset(edge: .bottom)` on iOS (eliminating portrait hinge overlap at `y ≈ 475 pt`), and align stacked bottom-reading-pane splits across horizontal hinges while leaving iPad, compact iPhone, and macOS layouts unchanged (#384).

- Simplified iOS/iPadOS sidebar and unified reader canvas without HTML layout-table boxes (#394):
  - Switched the iOS/iPadOS Mailboxes sidebar (`FolderSidebar`) from `.listStyle(.insetGrouped)` with opaque row cards, horizontal row dividers, a 2 pt left accent bar, and trailing leaf `>` chevrons to a borderless native `.listStyle(.sidebar)` over the sidebar surface (`Color.clear` at rest, inset continuous rounded pill selection, accent-tinted SF Symbols via `FolderSidebarIconTint.iOSRowColor`, and disclosure chevrons only on expandable parents and collapsible account/Smart Views rows) while keeping the macOS sidebar untouched.
  - Scoped `MessageBodyStyle.documentCSS` table borders, cell padding, and margins strictly to semantic data tables (`th`, direct-child `table:has(>thead)`, `table:has(>tbody>tr>th)`, `table:has(>tr>th)`, and `table[border]:not([border="0"])`, preserving compose-inserted tables) and removed blanket `border-color` overrides from `body *` in dark mode so HTML layout `<table>`/`<td>` wrappers in transactional emails and newsletters render with zero unintended borders.
  - Unified the regular-width iPad/unfolded foldable reader canvas (`MailPanePlatform.iPad` now uses `usesCardSurface: false`, matching macOS and iPhone), made dark-mode `MessageBodyStyle` use a transparent `WKWebView` canvas (`backgroundColorHex: nil` with transparent iOS and macOS `WKWebView` backing) while preserving a crisp rounded light paper card with comfortable padding only when explicitly toggled to **Original** (`forcesOriginalLightCanvas == true`), and refined iOS selected message-list rows (`MessageListView`, `UnifiedInboxListView`) into inset rounded pills without overlapping separators.

- Fixed broken inline `cid:` images (`[?]`) and duplicate inline attachment cards
  in the message reader (#396):
  - Aligned IMAP `BODYSTRUCTURE` inline `Content-ID` parsing
    (`IMAPBodyStructurePlan`) with `IMAPMessageBodyParser` by trimming
    whitespace/angle brackets, treating empty/`NIL` IDs as `nil`, and marking
    parts with a non-empty `Content-ID` inline even when `Content-Disposition`
    is omitted (while preserving explicit `Content-Disposition: attachment`).
  - Updated `GmailAPIBackend` (`GmailModels` / `collectParts`) to capture
    unnamed inline `Content-ID` `image/*` parts with a synthesized fallback
    filename so inline `body.data` and provider `attachmentId` parts resolve
    cleanly without losing cache cleanup IDs.
  - Hardened `MessageInlineCIDRenderPolicy` with precompiled static regexes,
    support for quoted (with whitespace) and unquoted `src=cid:...` attributes,
    resolution of HTML-referenced `Content-ID` image parts even when marked
    non-inline, safe raster MIME inference from `application/octet-stream` or
    empty MIME types (never inferring SVG), and skipping downloads for
    unreferenced inline parts.
  - Added `MessageAttachmentListPolicy` and wired it into `MessageDetailView`
    and `ThreadMessageCard` (preserving pre-rewrite `cid:` references on
    `RenderedBody`) so inline `cid:` images no longer duplicate in the
    attachment footer while genuine non-inline and unreferenced attachments
    remain visible.

- macOS sleep/wake reconnect & mutation replay, hot-path regex/disclosure caches, volatile view-state isolation, and DMG CI hardening:
  - Added `MacSleepWakeCoordinator` observing `NSWorkspace.willSleepNotification` and `NSWorkspace.didWakeNotification` for live macOS sessions (skipped in mock and demo sessions), cleanly pausing live change streams, `BackgroundMailCoordinator`, `PIMSyncScheduler`, and background indexing on sleep without discarding queued offline writes or flashing false errors, coalescing dark-wake/power-nap bursts on wake, and reconnecting live IMAP IDLE / JMAP SSE streams, delta-refreshing active accounts, and replaying queued mail and PIM offline writes once awake (`AppSession`, `BrevMailRootView`, `apps/macOS/Sources/BrevApp.swift`).
  - Precompiled remaining hot-path `NSRegularExpression` patterns in `MessageSecurityWarningPolicy`, `ComposeInlineImageRegistry`, and `ComposeHTMLPasteSanitizer` (with a bounded thread-safe static cache for HTML attribute extraction), and added bounded raw-`Data` in-memory decode caches (seeded on encode) for `FolderSidebarSourceExpansionPolicy` (`mailboxDisclosureData`) and `FolderDisclosureState` (`disclosureStateData`) so repeated sidebar renders avoid redundant `JSONDecoder` passes.
  - Isolated high-churn volatile chrome state out of `BrevMailRootView` (`MailRootStatusBannerState` / `MailRootTopChromeStatusRail`, `MailRootToastState` / `MailRootToastOverlay`, `MailRootFolderExportInset`, `MailRootWatchdogStateBox`) and `MessageListView` (`MessageListStatusBannerState` / `MessageListMutationErrorBanner`, `MessageListDialogState` / `MessageListDialogsHost`, `MessageListWorkStateBox`) so sync progress ticks, toast transitions, mutation errors, and transient confirmation dialogs no longer re-evaluate the 3-pane split view or message list.
  - Hardened `scripts/release-artifact-verify.sh` (`hdiutil attach ... -noverify -noautoopen`, 6 retry attempts with progressive backoff and captured stderr on failure) and `scripts/test-release-dmg.sh` (per-defect `grep -Fq` assertions dumping verifier logs on mismatch) against transient macOS CI `diskimages-helper` `EAGAIN` flakes.

- Layer B application-level SQLite payload encryption at rest (`BrevBackend`, `BrevSyncEngine`, `BrevGmail`, `BrevJMAP`, `BrevMicrosoftGraph`):
  - Added `LocalStoreCipher`, `LocalStoreKeyProviding`, `StaticLocalStoreKeyProvider`, and `KeychainLocalStoreKeyProvider` in `BrevBackend` using Apple `CryptoKit` (`AES.GCM`, 256-bit symmetric key) and `Security` (device-only `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` Keychain item under `eu.brevmail.brev` / `eu.brevmail.brev.ios`, never synced to iCloud Keychain or exported in backups, cached in memory after first read) with a versioned `BRV1` binary envelope (`BRV1:` base64 for SQLite `TEXT` columns), transparent legacy plaintext reads, and fail-closed authentication checks.
  - Encrypted persisted payload columns across all four SQLite mail stores: `SQLiteSyncStore` (bumping schema to v12 with a materialized `has_attachments` column and composite index replacing the legacy `json_extract` expression index so encrypted headers stay selectively queryable), `SQLiteGmailAccountStore` (including messages, bodies, BLOB/TEXT raw sources, attachments, staged drafts/attachments, scheduled-send drafts/MIME, and label names, replacing SQL `json_extract` subject/date extraction with decrypted Swift projections), `SQLiteJMAPAccountStore` (identities, capabilities, mailboxes, headers, bodies, and raw sources), and `SQLiteMicrosoftGraphAccountStore` (headers, bodies, raw sources, cached attachments, staged drafts, and staged attachment filenames/bytes).
  - Wired `LocalStoreCipher.deviceKeychain()` across all production store and connector entry points (`apps/macOS/Sources/BrevApp.swift`, `apps/iOS/Sources/BrevApp.swift`, `GmailAccountConnector.standard(...)`, `SQLiteJMAPAccountStore.sharedDefault` / `JMAPAccountConnector.standard(...)`, `MicrosoftGraphAccountConnector.standard(...)`) and defaulted direct disk-backed initializers via `LocalStoreCipher.defaultForDiskStore()` (persistent device Keychain outside test harnesses, isolated process-ephemeral key under XCTest/Swift Testing).

- On-device CoreSpotlight indexing (opt-in), Apple Handoff (`NSUserActivity`)
  across macOS and iOS, and native iOS attachment Share Sheet:
  - Added device-local opt-in toggle in Settings → Privacy & Security → Privacy
    (**Index cached mail in Spotlight**, off by default and excluded from iCloud
    preference sync and `.brevbackup`). Indexes only already-cached headers
    locally with zero network calls, excludes Trash and Spam, redacts detected
    sign-in codes/links, stays disabled in mock/demo mode, and purges
    immediately on opt-out, account removal, or deletion.
  - Added Apple Handoff support (`eu.brevmail.brev.view-message` and
    `eu.brevmail.brev.compose`) across macOS and iOS with bounded,
    credential-free payloads, local account validation on continuation, and
    disabled advertising in mock/demo mode.
  - Added a native iOS **Share** action (`UIActivityViewController`) on message
    and thread attachments with sanitized temporary file staging, automatic
    cleanup on dismissal, and iPad/foldable-safe `popoverPresentationController`
    anchoring.

- Native Microsoft 365 / Exchange Graph mail backend (`packages/BrevMicrosoftGraph/`):
  - Added the MIT-licensed `BrevMicrosoftGraph` SPM package implementing `MailBackend`, `BoundedCachedHeaderProviding`, `CachedConversationProviding`, `CachedMessageHeaderProviding`, `CachedMessageBodyProviding`, `CachedListUnsubscribeProviding`, `MailboxBackgroundRefreshing`, `ProviderLabelCatalogManaging`, `MessageLabelManaging`, `ServerSearchSyntaxProviding`, and `SyncHealthReporting` over Microsoft Graph v1.0 (`https://graph.microsoft.com/v1.0`), strictly opt-in upon adding a Microsoft 365 (Graph) account.
  - Added incremental Microsoft Graph OAuth scopes (`MicrosoftGraphOAuthScopes`: `openid`, `profile`, `email`, `offline_access`, `User.Read`, `Mail.ReadWrite`, `Mail.Send`, plus opt-in `Mail.ReadWrite.Shared` / `Mail.Send.Shared`) cleanly decoupled from existing `OutlookOAuthFlow.scopes` so Outlook OAuth-over-IMAP accounts continue working unchanged.
  - Added `MicrosoftGraphClient` with strict HTTPS & redirect security (rejecting non-HTTPS URLs, embedded credentials, and cross-origin pagination/delta links, and stripping `Authorization`/`Cookie` on cross-origin redirects), automatic 401 refresh retry, bounded `429 Retry-After` retries, folder and message delta sync with HTTP 410 recovery, raw RFC 822 `$value` MIME downloads, attachments and inline `cid:` handling, Exchange `masterCategories` CRUD, drafts/send, KQL `$search` (`ConsistencyLevel: eventual`), and `/users/{mailbox}/...` shared-mailbox routing.
  - Added `SQLiteMicrosoftGraphAccountStore` (`Application Support/Brev/microsoft-graph-cache.sqlite` with WAL mode, `PRAGMA foreign_keys = ON`, 3-second busy timeout, forward `PRAGMA user_version` refusal without wiping, iOS `BrevStoreProtection`, composite indexes for bounded folder reads and conversation reads, persisted delta links, Exchange categories, shared-mailbox metadata, offline `.cacheOnly` search, and atomic per-account purge on removal) and `MicrosoftGraphAccountConnector` with fail-closed cleanup.
  - Wired `BrevMicrosoftGraph` into `apps/macOS` and `apps/iOS` using `BrevGmail`'s closure-injection pattern (`AppSessionFactory.Configuration` / `AppSession` / `IMAPAccountSetupSheet` / `LoginView`, keeping `BrevMail` backend-agnostic and preserving explicit Microsoft IMAP/SMTP OAuth fallback), added `en` and `nb` String Catalog entries, added `BrevMicrosoftGraph` to CI, and updated `PRIVACY.md`, `docs/design/privacy-and-security.md`, and `docs/design/providers.md`.

- Native JMAP (`BrevJMAP`) persistent SQLite cache, bounded hot-path reads, and RFC 8621 server-side Send-Later:
  - Added persistent `SQLiteJMAPAccountStore` (WAL mode, `PRAGMA foreign_keys = ON`, `PRAGMA user_version` forward-version safety, iOS `BrevStoreProtection`, and composite folder/thread indexes) wired into `JMAPBackend` and `JMAPAccountConnector.standard(...)` (`Application Support/Brev/jmap-cache.sqlite`) so JMAP accounts hydrate folders, headers, bodies, raw RFC 5322 sources, offline `.cacheOnly` search, and `CachedConversationProviding` immediately on cold launch, resume `Mailbox/changes` and `Email/changes` delta sync from persisted state tokens across relaunches, persist local mutations transactionally, and purge per-account rows cleanly on account removal.
  - Conformed `JMAPBackend` to `BoundedCachedHeaderProviding` (backed by indexed SQLite `limit`/`since` queries or bounded in-memory slices) and `CachedConversationProviding`, exposed through `extensionService(_:)`.
  - Added RFC 8621 §1.3.2 `maxDelayedSend` + SMTP `FUTURERELEASE` capability parsing and server-side delayed `EmailSubmission/set` (`envelope.mailFrom.parameters.HOLDUNTIL` UTC RFC 3339, omitting server-set `sendAt`/`undoStatus` per RFC 8621 §7, with `scheduled`/`sent` `onSuccessUpdateEmail` routing) gated via `ScheduledSendManaging` so scheduled JMAP emails deliver server-side even when Brev is closed.

- Single-occurrence recurring calendar event edits and Offline PIM Write Queue (Calendar, Contacts & Tasks):
  - Added **This Event Only** recurring edit and delete scope (`CalendarRecurringEditScope.thisOccurrence`) alongside **This and Future Events** and **All Events**, enabling edits and deletes directly from any projected occurrence in Calendar (`CalendarRootView`, `CalendarEventEditorView`, `CalendarEventDetailView`, `CalendarEditingModel`, `CalendarEventDraft`) with `en` and `nb` localizations.
  - Implemented single-occurrence recurring edits and deletes across both calendar providers behind capability-driven `PIMEventWriteService`: CalDAV `PIMEventICSWriter.excludingOccurrence` / `upsertingOccurrenceException` (managing `EXDATE` and detached `RECURRENCE-ID` `VEVENT` subcomponents while preserving sibling exceptions, `VTIMEZONE`, and unknown RFC 5545 properties with `If-Match` ETags) and Google Calendar `GoogleCalendarEventWriter.patchInstance` / `deleteInstance` targeting concrete recurring instance IDs (`<masterEventId>_<YYYYMMDDTHHMMSSZ>` / `<masterEventId>_<YYYYMMDD>` or existing exception IDs) with ETag preconditions and cancelled instance markers.
  - Added thread-safe, persistent, per-source `PIMOfflineWriteQueue` and `PIMOfflineWriteReplayer` in `BrevCalendar` (file-backed under each source's `write-queue/` directory with iOS data protection, wiped automatically on source removal) capturing offline/transport-unreachable Calendar, Contacts, and Tasks writes while never queuing auth/400/read-only errors.
  - Applied immediate optimistic local cache updates with **Pending sync** badges (`PIMPendingSyncBadge`) and inline queue/conflict banners (`PIMOfflineQueueBanner`) across Calendar, Contacts, and Tasks, strict FIFO replay on network reconnect and before sync (`AppSession`), ETag chaining across dependent offline writes, and non-destructive HTTP 412 conflict surfacing (`PIMOfflineWriteConflict`) with explicit **Retry** and **Discard** controls.

- Gmail & Avatar SQLite WAL parity, bounded Gmail header reads, safe PKCS#12 decoding, and CI stability:
  - Enabled SQLite WAL mode (`PRAGMA journal_mode = WAL;`) in `SQLiteGmailAccountStore` and `SQLiteAvatarCache` (plus `sqlite3_busy_timeout(..., 3000)` in `SQLiteAvatarCache`) to match `SQLiteSyncStore`.
  - Conformed `GmailAPIBackend` to `BoundedCachedHeaderProviding` (exposed via `extensionService(_:)`) backed by indexed `SQLiteGmailAccountStore` queries supporting `limit` and optional `since` filtering for both single-label folders and `ALL_MAIL` (excluding `TRASH` and `SPAM`), avoiding full-mailbox cache loads in bounded UI hot paths.
  - Replaced the `as! SecIdentity` force-cast in `SecurityKeyMaterialPayloadDecoder.importPKCS12` with CoreFoundation `CFGetTypeID` verification for both `SecIdentity` and certificate-chain entries so malformed PKCS#12 items fail cleanly instead of crashing.
  - Eliminated three recurring CI test flakes: serialized `LocalModelPromptTempStorage` directory creation/sweep and isolated per-test `promptTempRoot` paths in `LocalModelDownloadAndBackendTests`, hardened PID-file atomicity and polling budgets in `scripts/test-profile-navigation-selection.sh`, and added bounded `hdiutil` create/attach/detach retries with `-force` detach fallback across `scripts/test-release-dmg.sh`, `scripts/release-artifact-verify.sh`, and `scripts/release-dmg.sh`.

- Cross-platform scrolling, hover, and list-rendering hot-path performance fixes (macOS & iOS):
  - Precompiled all `SignInCodeDetector` regular expressions once as static `NSRegularExpression` instances (using `firstMatch` for presence checks), added raw-`Data` in-memory decode caching in `SignInCodeSettings.load(from:)`, and hoisted settings lookup out of per-row rendering in `MessageListView` and `UnifiedInboxListView` with O(1) short-circuiting when sign-in codes are disabled.
  - Replaced `@State` visible-row sets (`visibleTriageRowIDs` / `visibleTriageItemIDs`) in `MessageListView` and `UnifiedInboxListView` with an unobserved `ProactiveTriageViewportTracker` that debounces scheduling only when proactive triage is active, eliminated read-time LRU mutation in SwiftUI `body` via `OnDeviceThreadTriageStore.insightForDisplay` + `hasCachedInsights`, and replaced O(N) LRU array shifts with O(1) access ticks.
  - Eliminated guaranteed per-row double-renders on scroll in `MessageListRefreshArrivalEffect` by initializing `hasEntered = !isArrival` and guarding `enterIfNeeded()`.
  - Added age-bucket-quantized caching (1s / 60s / 3600s / day) for both compact and spoken (`accessibilityLabel`) relative dates in `MessageListDatePresentation`, hoisted `spokenDateLabel` outside `ViewThatFits` branches in `MessageListRow`, and moved `threadToggleFrame` into an unobserved reference box so macOS hover never triggers an extra layout pass.
  - Replaced four per-cell `@AppStorage` KVO observers in `BrevAvatarView` with a shared `AvatarPreferencesObserver` (deduplicating `resolver.updatePreferences` calls), fast-pathed `AvatarDisplayImageCache` hits to skip `initialsLayer` and actor hops, deduplicated `InitialsAvatar.colorIndex` calls, replaced runtime regex splitting in `InitialsAvatar` with a linear scan, and added bounded memoization caches for initials, color indices, and foreground contrast.
  - Snapshotted `InboxSenderCategoryOverrideStore` once per batch in `PeopleUpdatesClassifier` / `PeopleUpdatesCounts`, memoized `peopleUpdatesCounts` and `UpdatesSenderBundler.bundle` in `MessageListView`, guarded iOS `.toolbar` selection evaluation behind `isInSelectionMode`, cached unified workflow navigation headers alongside `UnifiedInboxListView.presentationSnapshot` (`NavigationItemsCache`), and precomputed account dot colors once per list pass.
  - Isolated macOS `FolderSidebar` section-header and Settings-footer hover state into child views, kept per-account folder trees lazy with `LazyVStack`, cached raw-`Data` JSON decoding in `SmartMailboxSettings` and `MailboxFavorites`, and precomputed folder context-menu tree flags in O(F) instead of O(F²).
  - Pre-parsed `BrevColor.color` eagerly in `init` for lock-free reads, guarded `SplitViewTransparencyProbe` / `WindowConfigurationProbe` in `BrevWindowSurfaceBackground` against redundant SwiftUI update passes and table-cell DFS walks, and cached/coalesced `MailScrollEdgeBlurView` backdrop reduction and fade masks.

- Navigation, message-reader, WebKit lifecycle, and SQLite hot-path performance (macOS & iOS):
  - Added capability-driven `BoundedCachedHeaderProviding` on `IMAPSMTPBackend` so `WidgetSnapshotPublisher` (limit 25, debounced 1.5 s off immediate badge updates), `SenderWarningHistory` (limit 500 + bounded in-memory `SenderWarningHistoryCache`), `TodayPageView` digest/sign-in-code loaders (date-windowed & bounded), and `NoReplyFollowUp` reconciliation (fast-exit when inactive, skipping `.messagesUpdated`/Trash/Spam/Drafts, and date-bounding non-Sent & active-reminder queries to the earliest tracked sent window) no longer issue unbounded `limit: Int.max` full-folder SQLite header scans during navigation.
  - Stopped `MessageDetailView.applyOpenReadPolicy` from triggering a full-folder reload after marking an opened message read, and added local read-echo suppression + incremental unread-count delta propagation in `MailNavigationState` / `BrevMailRootView` so opening unread mail updates read state and unread badges immediately without a reload storm.
  - Preserved mounted `MessageDetailView` / `WKWebView` instances across iPhone compact message switches (removing `.id(readerIdentity)` destruction in `compactReadingPaneDetailPane`), across macOS folder switches (suppressing transient `TodayPageView` flash via `MailNavigationState.isAwaitingFolderHeaders`), and across thread switches (`ThreadWebViewStoreRecycler` reusing detached warm `WKWebView` stores instead of recreating the render pool).
  - Memoized reader `body`-path security analysis, remote-content inspection, tracker counts, sign-in code lookup, workflow/follow-up/offline-retention menu lookups, and replaced `AnyView` around `ReaderQuickReplyBar` with a concrete `ReaderQuickReplyFooter` in `MessageDetailView` and `ThreadConversationView`; added O(1) `HTMLBodyContentIdentity` skip-reload checks in `HTMLBodyWebView` and state/attachment diffing in `BrevMailNativeToolbar`.
  - Batched `BrevSyncEngine.cachedConversation` reply-link traversal into `IN (...)` BFS waves and added folder-filtered `SQLiteSyncStore.threadingCandidates` for `imapThreadingHeaders` so non-target folders contribute indexed links without decoding discarded `header_json` rows.

## [0.3.0] - 2026-11-26

- iOS 26/27 HIG polish and iPhone Duo (`iPhone19,4`) foldable adaptive support:
  - Added `MailRootSizeClassTransitionPolicy` and live `horizontalSizeClass` handling in `BrevMailRootView` so unfolding from a compact message reader to regular split view clears `compactReaderHeader`, preserves live or fallback selection, restores `.doubleColumn` split visibility when compact navigation had set `.detailOnly`, and renders the active message instead of a blank pane; folding back preserves an actively read message in the compact reader (or keeps `.bottomStack` mounted directly) and returns cleanly to the message list / sidebar when no message is selected.
  - Replaced `.userInterfaceIdiom == .pad` layout gates with size-class-driven policies (`MailPanePlatformPolicy`, `MessageDetailView.readerLayout`, `FolderSidebar.sidebarMetrics`, and `ComposeLayoutPolicy`) so unfolded foldable phones (`horizontalSizeClass == .regular`, `verticalSizeClass == .regular`) receive split-view column bounds (`220/250/360 pt` sidebar, `280/340/460 pt` message list fitting `669 pt` portrait and `951 pt` landscape cleanly), bounded reader margins, and non-clipping regular-width compose sheets while keeping `MailDetachWindowPolicy` gated to iPad multi-window scenes.
  - Added reusable iOS 26+ `.brevIOSSoftScrollEdge(edges:)` (`IOSScrollEdgeEffectPolicy`) with single structural view identity across Reduce Transparency toggles, and applied it to iOS `FolderSidebar`, `UnifiedInboxListView`, `MessageListView`, `MessageDetailView`, and `ThreadConversationView`.
  - Added Apple Mail's native iOS Mailboxes bottom bar (`toolbarSidebar`: quiet centered sync status via `FolderSidebarSyncStatus` + trailing Compose button), kept `Manage Profiles` reachable on single-profile iOS workspaces while falling back to Apple's collapsing `.large` `"Mailboxes"` title when profile management is absent (`MailRootSettingsToolbarPolicy`), and applied themed `.listRowSeparatorTint(theme.separator.color)` on iOS message lists and Mailboxes rows.

- macOS 26/27 sidebar visual hierarchy and indentation polish:
  - Softened macOS sidebar section titles (`Favorites`, `Smart Views`, and account headings) to `.brevFont(.footnote).fontWeight(.medium)` using `FolderSidebarSectionHeaderStyle.titleColor(in:)` (`theme.textTertiary.color.opacity(0.76)`) and hid the resting `Smart Views` disclosure chevron until hover or keyboard focus (`FolderSidebarSectionHeaderActionVisibility.accountDisclosureChevronOpacity`).
  - Separated macOS section headers onto an outer left rail (`FolderSidebarLayoutMetrics.macOSSectionHeaderLeadingInset = 4 pt`, shared with the profile switcher pill and whisper footer) and indented all top-level row icons (`Favorites`, `Smart Views` items, `Assistant`, `Outbox`, `Plugins`, and depth-0 folders) cleanly inward past the leading subfolder disclosure gutter (`macOSRowLeadingInset = 18 pt`, 14 pt inward) so subfolder `>` chevrons tuck neatly beneath section titles.
  - Increased macOS sidebar icon-to-label spacing to `BrevSpacing.sm` (`8 pt`), softened monochrome row icon tones (`theme.textTertiary.color.opacity(0.82)` at rest, `theme.textSecondary.color` when selected), elevated selected row labels to `.semibold`, updated row selection and hover pills to smooth continuous `10 pt` corners (`FolderSidebarSelectionPresentation.cornerRadius`), and added calm `BrevSpacing.md` (`12 pt`) inter-section vertical breathing room (`BrevSpacing.xxs` below section headers).

- Liquid Glass contrast polish (macOS 26/27 & iPadOS 26/27):
  - Fixed `BrevGlassCapsuleModifier` and untinted `BrevGlassRoundedSurfaceModifier` in `BrevDesign` (`BrevLiquidGlass.swift`) to apply `.glassEffect(...)` directly to `content` instead of wrapping `Color.clear.glassEffect(...)` + an opaque `.overlay` fill inside `.background`, eliminating the gray veil over `ReaderQuickReplyBar` placeholder text and expand icons inside `GlassEffectContainer` while keeping tinted panels (`MailCommandPalette`) high-contrast over mail content.
  - Applied explicit `prompt: Text(placeholder).foregroundStyle(theme.textSecondary.color)` in `ReaderQuickReplyBar` on both macOS and iOS for consistent placeholder legibility.
  - Replaced `.buttonStyle(.glass)` on macOS docked inline reply `Later` and `Write` controls (`ComposeView.inlineLaterButton` and `ComposeView.inlineWriteMenu`) with `.buttonStyle(.plain)` + `.composeGlassCapsule(...)` so Dark Mode monochrome accent tinting no longer paints an unreadable white-on-white pill.

- macOS 26 Native Liquid Glass sidebar declutter (Wave 1):
  - Let macOS 26 `NavigationSplitView`'s native floating Liquid Glass sidebar column shine cleanly (`FolderSidebarSurfacePolicy`, `brevMacSidebarPaneSurface()`, `scrollEdgeEffectStyle(.soft, for: .vertical)`) without painting an opaque flat slab over it, while falling back to the themed surface when Reduce Transparency is enabled or on macOS < 26.
  - Hid the top macOS profile switcher banner when only a single profile (or All Mailboxes) exists (`FolderSidebarProfileSwitcherPolicy`), keeping `Manage Profiles` accessible in section context menus and Settings, and refined multi-profile switching into a compact native capsule pill.
  - Replaced permanent trailing `•••` and `+` section-header clutter with hover-revealed actions plus full right-click context menus while preserving VoiceOver and keyboard accessibility.
  - Promoted each macOS account directly to its own calm `11 pt` semibold collapsible section header (removing the redundant `Accounts` wrapper and trailing `count >` collisions).
  - Updated macOS sidebar rows to calm regular weight (medium when selected), monochrome muted SF Symbols (`theme.textSecondary.color` unselected, `theme.textPrimary.color` selected), leading subfolder disclosure chevrons aligned to one shared icon rail, and default-collapsed nested subfolders on fresh mailboxes (`FolderDisclosureState`).
  - Replaced the bordered macOS sidebar footer card with a borderless whisper strip showing quiet sync status and a hover-responsive Settings gear button.

- macOS Assistant crash fix and UI/UX Polish Wave A (#369, #294, #295, #300):
  - Fixed P1 macOS Assistant `_dispatch_assert_queue_fail` crash on prompt submit (#369) by routing backend resolution through `MailboxChatSearchBridge` on `@MainActor` before running off-main local searches (and removing `@MainActor` `View` captures from iOS `MailboxChatPanel` and macOS `MailContextColumn` search closures).
  - Polished the macOS Assistant empty state (#294) into a centered hero with a subtle provider trust badge (`"On this Mac"`), concise headline and subtitle, a 2×2 grid of four grounded localized starter prompt cards (`en` + `nb`), and an inline composer that docks to the bottom once conversation turns exist.
  - Improved the macOS `⌘K` Command Palette (#300) to rank contextual **Mail Actions** (`New Message`, `Reply`, `Archive`, `Snooze`, `Get New Mail`) and **Jump To** (`Assistant`, `Today`, `Inbox`, `Settings…`) ahead of macOS app/window boilerplate (`About…`, `Hide…`, `Hide Others`, `Show All`, `Quit…`), with subtle unfiltered section headers, right-aligned shortcut keycaps, and a theme-token rounded selected-row highlight fill.
  - Polished macOS Subscriptions and the People/Updates inbox split (#295): moved `Unsubscribe` and `Archive all` onto a non-truncating secondary action row in `SubscriptionsView` so full labels never ellipsize at default 3-pane list widths, classified automated CI/deployment/infra notifications (such as Vercel `"Production deployment succeeded"`) under **Updates** instead of **People** without misclassifying human local parts, and kept subtle date section headers (`Today`, `Yesterday`, `This week`) visible under the `People` filter.

- Native Liquid Glass Wave 2 — shared `BrevDesign` Liquid Glass primitives and floating glass reader/HUD chrome:
  - Added reusable, `#if compiler(>=6.2)` + OS 26+ availability-guarded Liquid Glass primitives in `BrevDesign` (`BrevLiquidGlassPolicy`, `BrevGlassContainer`, `View.brevGlassCapsule`, `View.brevGlassSurface(cornerRadius:interactive:tint:)`, and `View.brevGlassButtonStyle`) with automatic Reduce Transparency opaque fallbacks and `.regularMaterial` OS < 26 fallbacks.
  - Upgraded `ReaderQuickReplyBar` into a floating `BrevGlassContainer` dock with an expanding continuous-corner glass reply capsule (housing the borderless field and inline trailing Open in Composer action), a separate circular glass Send button (`34 pt` macOS / `44 pt` iOS), floating glass status/Undo Send countdown pills, and a subtle non-hit-testing bottom scroll fade (`ReaderQuickReplyBottomFade`) behind the bottom `safeAreaInset` dock in `MessageDetailView` and `ThreadConversationView`.
  - Upgraded the macOS `⌘K` Command Palette (`MailCommandPalette`) to a Spotlight-style continuous-corner (`18 pt`) Liquid Glass surface while preserving theme tinting, text contrast, and selection row highlights.
  - Upgraded `MailUndoToast` undo, retry, and progress feedback to floating Liquid Glass HUD capsules (`brevGlassCapsule`) while retaining 44 pt iOS touch targets and VoiceOver announcements.

- Rich compose Dark Mode contrast (#361): fixed iOS `UITextView` rich compose
  body text and typing attributes staying dark when switching from Light to Dark
  Mode (including `UITraitUserInterfaceStyle` updates and Dark Mode draft
  reopen), and re-resolved macOS `NSTextTableBlock` header backgrounds, table
  cell borders, and inline-code/code-block surface colors on appearance switches
  while preserving explicit user-authored colors and formatting traits.

- macOS reader, dark compose, and Settings polish (#302, #306, #281):
  - Anchored the macOS reader quick-reply bar (`ReaderQuickReplyBar`) to the bottom edge of both single-message (`MessageDetailView`) and thread (`ThreadConversationView`) panes via `safeAreaInset(edge: .bottom)` so short threads no longer float the reply bar mid-pane.
  - Normalized macOS reader body copy to regular weight (`font-weight: 400`, `-webkit-font-smoothing: antialiased`) with calmer `1.55` line height across HTML and plain-text messages.
  - Fixed docked inline reply defaults (#302): matched the `From` sender identity to the addressed account in `To`/`Cc` before falling back to the default account, and placed the initial macOS caret at offset `0` on the leading blank line above the `"On <date> ... wrote:"` attribution line.
  - Unified the macOS Compose Schedule Send (`Later`) toolbar button inside the glass Send capsule across Light and Dark Mode by propagating `BrevTheme` and `NSAppearance` into `MacComposeToolbarDelegate`, and inset macOS rich-compose `NSTextTable` width/trailing margin so all 4 outer borders render crisply in both modes.
  - De-duplicated the redundant `"Privacy"` section title beneath `Privacy & Security` segmented tabs, lifted ON-switch contrast in dark monochrome themes (`Brev Mono Dark`, `Brev Mono Grey`) with a theme-token high-contrast switch style, and gated the built-in `Example Plugin` behind an opt-in **Show Example Plugin** toggle in Developer Settings (`BREV_SHOW_EXAMPLE_PLUGIN=1`).

- Native macOS 26 & iOS 26 Liquid Glass Composer (Wave 3):
  - Elevated the macOS docked inline reply into a continuous 16 pt inset card with subtle hairline border and shadow, upgraded `inlineBottomBar` into a macOS 26 `GlassEffectContainer` grouping prominent accent-tinted `.buttonStyle(.glassProminent)` Send, `.buttonStyle(.glass)` `Later` and `Write ✦`, and an interactive glass `(Attach · Format)` capsule without a full-width top divider, with full `< 26` and Reduce Transparency fallbacks.
  - Upgraded the detached macOS compose window toolbar (`MacMailAuxiliaryWindowPresenter`) so the macOS 26 `NSToolbar` Send item uses native `.prominent` accent tinting when sendable alongside glass-matched `Later` and a secondary `(Format · Attach · More)` group, and turned the macOS `Aa` rich-text control into a bottom-floating `GlassEffectContainer` formatting pill bar with an AI `Write ✦` cluster that preserves `NSTextView` focus.
  - Upgraded the iOS 26 Compose sheet chrome (`mobileToolbar`, `mobileUtilityToolbar`, `ComposeLaterButtonView`) with `GlassEffectContainer`-grouped circular glass `✕` Cancel and `↑` Send (`34 pt` visual circle in `44×44` tap target), glass `Later` pill, `.scrollEdgeEffectStyle(.soft, for: .top)`, and a floating bottom utility glass pill cluster (`Attach`, `Format`, `More`, optional `Write ✦`) with no harsh full-width divider.

- SQLite sync-store performance and SQLite 3.54 query-plan fixes (#358, #359):
  - Added schema v11 `message_search_index` (`(account_id, message_id) -> fts_rowid`, plus `idx_message_search_folder`) and the partial covering index `idx_msg_dirty` (`WHERE is_dirty = 1`) in `SQLiteSyncStore`, with transactional v10→v11 backfill and duplicate-row pruning. Eliminated O(N²) full FTS5 table scans on `UNINDEXED` columns during bulk `upsertHeaders` and O(N) scans during flag-only updates, body updates, deletes, metrics counts, and tokenless body joins (reducing 50k `IMAPHeaderReadBaselineTests` runtime from 399.4 s to 4.03 s and 50k `flag-persist` median latency from 5.587 ms to 0.176 ms in Release on Apple M6 / macOS 27.0 / SQLite 3.54.0).
  - Pinned `INDEXED BY idx_imap_attachment_headers` on the left `UNION` branch of `SQLiteSyncStore.attachmentOrCachedBodyHeadersSQL` so SQLite 3.54's `MERGE (UNION)` planner cannot regress attachment candidate selection to a folder-wide primary-key scan.

- iOS ergonomics & polish (#281, #360):
  - Added a subtle theme-aware bottom fade gradient (`MessageListBottomBarFade`, `Color.clear` → `theme.bgPrimary.color`) behind the floating iOS bottom search/compose Liquid Glass dock on both single-folder (`MessageListView`) and unified (`UnifiedInboxListView`) lists so rows glide underneath without sender/snippet collision, and shortened the iOS search prompt to `"Search mail or ask…"` (`nb`: `"Søk i e-post eller spør…"`).
  - Aligned the expanded iOS `ThreadMessageCard` trailing metadata cluster (timestamp, collapse chevron, and HTML display overflow `⋯` menu) onto a shared vertical center baseline via `VerticalAlignment.threadCardHeaderMetadata` while preserving 44 pt touch targets.
  - Sized the iOS Compose top bar circular Send (`↑`) pill to a proportionate 34 pt visual diameter centered inside its 44×44 pt tap target (`ComposeLayoutPolicy.sendButtonVisualDiameter`), preventing it from crowding the sheet corner bezel in Landscape while staying aligned with `Cancel`, title, and `Later`.
  - Upgraded iOS `Mailboxes` (`FolderSidebar`) so the top-left gear button opens Settings directly in 1 tap (`accessibilityLabel("Settings")`) and separated Profile switching (`All Mailboxes`, profiles, `Manage Profiles`) into a dedicated inline `Mailboxes ⌄` navigation title menu (#360).
  - Applied native iOS 26+ soft top scroll-edge chrome (`scrollEdgeEffectStyle(.soft, for: .top)`) and matching grouped `theme.bgSecondary.color` backdrop across iOS `SettingsView` and `SectionScaffold` panes without altering macOS Settings chrome.

- iOS Settings access, Landscape/AXL layout fixes, and Norwegian AX hints (#360, #362, #363):
  - Wired `FolderSidebar`'s leading gear menu `onOpenSettings` callback on iOS (iPhone and iPad) via `MailRootSettingsToolbarPolicy.sidebarSettingsAction` so **Settings** is directly reachable from the `Mailboxes` root screen while preserving macOS's footer-only Settings wiring (#360).
  - Updated `ComposeView` on iOS compact vertical height (iPhone Landscape) to pin the top navigation bar (`Cancel`, title, `Later`, `Send`) and bottom utility bar (`Attach`, `Aa`, `⋯`) at compact 44 pt heights around a scrollable header + body column (`minHeight: 160`, interactive keyboard dismissal) so software keyboards no longer push the top bar off-screen or occlude the body and formatting controls (#362).
  - Updated `PrivacyOnboardingSheet` at Dynamic Type accessibility sizes (`AXL`+) to scroll header, cards, and full-width wrapping footer actions together, stack card headers above wrapping scope badges (removing rigid single-line horizontal `.fixedSize`), and keep macOS default snapshots unchanged (#362).
  - Replaced the interpolated English verb in `MessageListDateSectionHeader`'s accessibility hint with two complete localized strings (`"Double-tap to expand this section"` / `"Double-tap to collapse this section"`) with full `en` and `nb` (`"Dobbelttrykk for å utvide denne delen"` / `"Dobbelttrykk for å skjule denne delen"`) entries in `BrevMail`'s String Catalog (#363).

- Native JMAP mail backend (`BrevJMAP`, RFC 8620 / RFC 8621): added the MIT-licensed
  `packages/BrevJMAP/` SPM package implementing strict-HTTPS session discovery
  (`/.well-known/jmap` or explicit HTTPS session URL, rejecting non-HTTPS URLs,
  embedded credentials, and insecure redirects, and stripping `Authorization` headers
  on cross-origin redirects), batched JSON API calls with `#resultRef` back-references,
  `Mailbox/get` + `Mailbox/set` folder management, single-round-trip `Email/query` +
  `Email/get` listing and structured server search, body/attachment/raw-source
  downloads via percent-encoded `downloadUrl` templates, `Email/set` mutations
  (read, flag, Apple `$MailFlagBit0..2` flag colors, move, copy, trash/destroy),
  `Blob/upload` + `Email/set` drafts and batched `EmailSubmission/set` outbound send,
  `Mailbox/changes` + `Email/changes` delta sync with `cannotCalculateChanges` recovery,
  RFC 8620 §7.3 `EventSource` SSE live updates with bounded backoff, and RFC 8620 §7.2
  `PushSubscription/set` WebPush hooks; added Keychain-only `JMAPAccountConnector`
  wiring across `BrevMail`, `BrevMacOS`, and `BrevIOS`, plus the `JMAPAccountSetupView`
  (one-click Fastmail preset and custom JMAP server entry) in English and Norwegian (`nb`).

- On-device AI downloaded local models (#304, Slice 2): added
  `LocalModelCatalog` (curated open-weights models with parameter count,
  quantization, size, SPDX license, HTTPS URL, RAM note, and SHA-256 digest),
  `LocalModelDownloadManager` (strictly user-initiated HTTPS streaming downloads
  with live progress, cancel/delete, streaming SHA-256 verification that deletes
  partial files on mismatch or cancellation, and backup-excluded storage under
  `Application Support/Brev/LocalModels/`), `LocalDownloadedModelAIBackend` and
  `AIProviderKind.onDeviceDownloadedModel` (`"On this Mac (download a model)"`)
  with zero bundled weights, zero network during inference, and `"On this Mac"`
  attribution, plus the Local Models management card in Settings → AI Writer.
- Generic IMAP sign-in code & link detection (#5): added an RFC 8601
  `Authentication-Results` parser and domain-alignment verifier
  (`AuthenticationResultsParser`, `IMAPSignInReceiverProvenance`,
  `AuthenticationResultsSignInTrustAssessor`) in `BrevBackend` and wired
  `IMAPSMTPBackend` (`SignInTrustAssessing`, `.trustedSignInAssessment`) so
  opted-in public-hostname IMAP providers (Fastmail, iCloud IMAP, Gmail IMAP,
  Outlook/Exchange IMAP, Migadu, Mailbox.org, and custom domains) verify the
  top-most server-prepended `Authentication-Results` header (`dmarc=pass`
  matching a single `From` domain plus aligned `dkim=pass` or `spf=pass`, with
  no untrusted `Received` hop above it) via header-only `BODY.PEEK[HEADER]`
  (never falling back to full `BODY.PEEK[]`) within the 10-minute server
  `INTERNALDATE` freshness window before reading a fresh Inbox message body.
  Loopback and IP-literal IMAP hosts (such as default Proton Bridge on
  `127.0.0.1`) fail closed because receiver provenance cannot be verified from
  a loopback host. Per-account opt-in remains off by default, and Settings
  explains the verification rule in English and Norwegian.
- Closed-app push options with zero Brev proxy (#11): added opt-in, device-local
  **Settings → Notifications → Closed-App Push (Self-Hosted)** (off by default,
  excluded from `.brevbackup` and iCloud preference sync) supporting both
  user-hosted HTTPS push relays and RFC 8620 §7.2 JMAP WebPush
  `PushSubscription/set` registration with locally generated RFC 8291 P-256
  encryption keys, Keychain-only bearer and private-key storage, strict HTTPS
  endpoint validation (rejecting `http://` and embedded URL credentials), and
  `PushWakeCoordinator` handling opaque wake triggers to run bounded local sync
  strictly for opted-in accounts.
- iOS outbound S/MIME signing & encryption (`docs/design/privacy-and-security.md`): added a cross-platform pure-Swift RFC 8551 / RFC 5652 CMS DER encoder (`PureSwiftCMSEncoder` + `ASN1DER` / `X509CertificateParser`) in `BrevCrypto` built solely on Apple's `Security`, `CryptoKit`, and `CommonCrypto` frameworks (SHA-256 detached `SignedData` for RSA and ECDSA signing keys; AES-256-CBC + RSA PKCS#1 `EnvelopedData` for single and multiple recipients), removed the macOS-only gates on `SMIMEOutboundMessagePreparer`, `OutboundMessagePreparerFactory`, `KeychainSMIMEResolver`, and `Settings → Security`, and kept fail-closed local-Keychain behavior on both platforms without downgrading to plaintext.
- Onboarding privacy & convenience choices: added an optional, plain-language **Privacy & Convenience Choices** walkthrough presented once after first-run account setup (suppressed in demo/mock mode, automated tests, and for existing users) and re-openable anytime from **Settings → Privacy & Security → Privacy → Review Privacy & Convenience Choices…** (also indexed in Settings Search). Every opt-in convenience starts strictly off by default (sender domain/Gravatar avatars, trusted-sender remote images, iCloud preference sync, macOS background mail checks, background recent-mail & attachment indexing, and zero-network on-device Apple Intelligence + optional proactive triage; no cloud/BYOK providers), with explicit **Keep defaults (all off)** and **Save choices** actions and a device-local completion flag excluded from iCloud sync and `.brevbackup` exports.
- Rich HTML compose beyond MVP (#3):
  - **Inline images (`cid:`):** Added WebP support alongside PNG, JPEG, and GIF
    (with magic-byte sniffing, 10 MiB per-image and 25 MiB aggregate caps, and
    fail-closed format/size validation), local in-memory `cid:` image rendering
    inside HTML Preview and preserved quote previews with zero external network
    fetches, lossless draft Save/autosave/reopen restoration of `cid:` inline
    images, and cleaner RFC 2387 `multipart/related` MIME output (omitting
    redundant `multipart/mixed` wrappers when only inline images are present).
  - **Clean rich-HTML paste (`ComposeHTMLPasteSanitizer`):** Wired a linear
    HTML paste sanitizer into macOS and iOS rich compose editors that preserves
    semantic formatting (bold, italic, underline, strikethrough, `h1`–`h3`,
    safe `http`/`https`/`mailto` links, lists, blockquotes, tables, inline
    `code`, and `<pre><code>` blocks) while stripping scripts, styles, iframes,
    forms, `on*` handlers, remote images/tracking pixels, unsafe link schemes,
    and inline color/background CSS so pasted HTML adapts to light and dark
    themes.
  - **Tables, code blocks, headings, and strikethrough:** Added Format menu
    actions and lossless serialization, preview styling, and draft reopening
    for semantic HTML tables (`<table>`/`<thead>`/`<tbody>`/`<tr>`/`<th>`/`<td>`),
    `<pre><code>` code blocks, inline `<code>`, `<h1>`–`<h3>` headings, and
    `<s>` strikethrough while preserving all PR #350 quoted-thread invariants.
- Opt-in background recent-mail and attachment indexing (#7): added device-local **Settings → Sync & Storage → Mail Storage → Background indexing** (strictly off by default, excluded from iCloud preference sync, included in portable settings backups without enabling `isEnabled` on restore) with 30/90/365-day lookback windows, optional text extraction for eligible non-inline attachments up to 10 MiB (PDF, plain text, RTF, HTML), automatic pausing on cellular/Low Data Mode/Low Power Mode via **Wi-Fi & power friendly**, Trash/Spam exclusion (including multi-label messages), unread-flag preservation, persisted per-account progress cursors, and live status/Pause/Resume/Index now/Reset controls wired into `AppSession` and `BackgroundMailCoordinator`.
- Proactive opt-in on-device AI summaries and priority triage: added
  `AIBackend.isOnDeviceZeroNetwork` (enabled only for zero-network on-device
  backends such as `AppleIntelligenceAIBackend`), the opt-in
  **Automatic on-device summaries & priority** toggle in Settings → Writing →
  AI Writer (off by default, disabled for cloud/BYOK providers), a bounded
  cancellable in-memory `ProactiveOnDeviceTriageEngine` and
  `OnDeviceThreadTriageStore` (cache-only input, Trash/Spam exclusion, sign-in
  code redaction, fingerprint invalidation, immediate cache wipe on opt-out),
  compact `Urgent` / `Needs reply` badges and `"On this Mac"` summary previews
  in message list rows, and an automatic `"On this Mac"` summary card in the
  thread conversation header alongside the manual `Summarize` action.
- Lossless draft reopening for nested, styled, and webmail quoted HTML (#278):
  drafts containing nested `<blockquote>` threads, Apple Mail `<blockquote type="cite">`,
  Gmail `.gmail_quote`, Outlook `#divRplyFwdMsg`, or rich webmail tables inside
  the quoted section now reopen cleanly in rich compose instead of being
  refused. Brev splits the editable top reply from the quoted thread using a
  balanced-tag HTML scanner, keeps the quoted HTML tail byte-for-byte intact
  across Save, autosave, and Send, shows a collapsible non-editable **Quoted
  message preserved** preview below the editor, and continues to fail closed on
  malformed quotes, unsupported editable-prefix markup, plain-text mode on rich
  drafts, and pending/failed/cancelled draft loads.
- Trusted-sender remote image tier (#8): added opt-in **Settings → Privacy & Security → Privacy → Load remote images for trusted senders** (off by default, excluded from iCloud preference sync) to automatically load remote images from exact addresses in local Contacts or people you have previously emailed/replied to without prompting for Contacts access or making extra network calls, while continuing to strip tracking pixels before rendering in both single-message and thread readers.
- Local MCP `create_draft` tool (#6): local MCP clients can now propose
  plain-text drafts (with optional reply threading via an in-scope
  `in_reply_to_message_id`) behind a mandatory per-call in-app approval sheet
  showing account, recipients, subject, and a bounded redacted body preview.
  Approved calls save a draft for manual review via `backend.save(draft:)` and
  never send mail; `send_message`, `delete_message`, `move_to_trash`,
  `empty_trash`, and credential/settings mutations remain permanently excluded.

- Replaced the 95-file `ADRs/` directory and protected-path `adr-required` CI
  gate with 10 living subsystem design documents under `docs/design/`,
  discarding 24 obsolete/micromanagement records and relaxing overly
  restrictive policies around rich compose/draft reopening, on-device AI,
  avatars, background attachment indexing, generic IMAP sign-in codes, iOS
  outbound S/MIME, closed-app push options, and local MCP draft creation.

- Local MCP agent access on macOS (#305, ADR-0095): added opt-in **Settings →
  Agent access** (off by default, per-account toggles, device-local only,
  excluded from backups and iCloud sync), an in-process local MCP broker over a
  `0600` user-private Unix domain socket with peer-UID verification and zero
  listening network ports, the `brev-mcp` stdio helper bridge, cache-only read
  tools (`list_accounts`, `list_folders`, `search_messages`, `read_message`)
  with ADR-0088 sign-in code redaction, per-call in-app approval sheets for
  `archive_messages` and `label_messages` (max 25 messages, 60s fail-closed
  timeout, single active prompt, no send/delete/Trash/Spam tools), and a
  bounded 1,000-entry local audit log with filtering and one-click clear.
- On-device AI with Apple Intelligence (#304, ADR-0094 Slice 1): added
  `AppleIntelligenceAIBackend` backed by Apple's `FoundationModels` framework on
  macOS 26+ and iOS 26+ with zero network calls, zero API keys, conservative
  provider-neutral context budgets (`AIBackendContextBudget.onDevice`), live
  availability gating with plain-language disabled reasons in Settings → AI, and
  localized `"On this Mac"` / `"On this iPhone"` / `"On this iPad"` transparency
  labels wherever AI output appears. AI remains off by default.
- Searching from any mailbox now searches across all visible accounts by default while letting you narrow to the current folder and keeping source-aware result routing (#296).
- Search for “pdf” or “med PDF” to filter downloaded mail by attachment type.
- iOS lock-screen-safe sign-in notifications (#239, ADR-0088 accepted iOS
  amendment): opted-in accounts with `.trustedSignInAssessment` post
  time-sensitive iOS notifications containing only the sender and generic copy
  (zero raw codes or links in Notification Center), with biometric-gated
  background **Copy code** (`.localOnly`, 60-second expiration), foreground
  host-confirming **Open link**, and automatic Notification Center cleanup on
  use, consent withdrawal, or 10-minute expiry. Gmail's
  `.trustedSignInAssessment` capability remains off pending live E1–E5 evidence.
- Search for messages by sender name and relative date in English or Norwegian, for example “from Maya last week” or “fra Maya forrige uke”. Remove a chip to broaden the results (#296).
- The reader flags sender domains that resemble a familiar correspondent or brand. Expand the warning to check the address and see why it was flagged (#301).
- On Mac, press ⌘K to search menu commands, accounts, mailboxes and settings.
- On Mac, single-key shortcuts act on the selected message while the message list or reader has focus (`E` archive, `R` reply, `S` star, `#` delete, `H` snooze, `J`/`K` next and previous) and pause while typing; toggle them in Settings → Mailbox View (#300).
- Cached expired snoozed messages outside the loaded Inbox page now reappear
  on Inbox open and at wake without a timer-triggered provider reload (#297).
- Conversation snoozing now includes messages stored in local folders, using
  complete local headers without network access (#297).
- Snoozing a message now covers its RFC-linked conversation using cached mail,
  including newly discovered replies; unrelated messages are not grouped by
  subject or provider thread identifiers (#297).
- Snoozed messages return to newest-first Inbox ordering when they wake;
  message timestamps and provider data remain unchanged (#297).
- Assistant sidebar destination (#294): clicking Assistant in the sidebar or
  "Ask about my mail" on Today now opens a full Assistant view beside the
  sidebar with grounded conversation cards grouped into Needs you, Worth a
  look, and Updates & newsletters, summary chips, and one-click reply/follow-up
  chips linked directly to local messages. AI remains off by default and only
  runs on explicit send.
- Actionable notifications & optional macOS drop-down panel (#307): Mark as
  Read and Archive notification actions now run in the background without
  foregrounding the app, buffer during cold launch, route through the offline
  mutation queue, and keep working when no main window is open on macOS. An
  opt-in macOS new-mail drop-down panel (off by default in Settings →
  Notifications) shows the sender, one-line preview, and Archive / Mark as Read
  / Reply buttons near the top of the screen and auto-dismisses, while
  excluding sign-in code messages (ADR-0088).
- Triage mode (#293): start sequential, full-window conversation triage from the
  Today page or Message → Start Triage (`⇧⌘T`). Process one conversation at a
  time with single-key shortcuts (`E` archive, `H` snooze until tomorrow, `R`
  reply, `J` skip, `Esc` done), next-body preloading, `⌘Z` undo, and exact list
  position restoration on exit.
- Sign-in codes on screen (#239, ADR-0088): added the non-activating macOS
  bottom-center floating panel (`SignInCodePanelController` with
  `org.nspasteboard.ConcealedType` clipboard writes, change-count-guarded
  auto-clear, and app-active-only Escape dismissal), wired `AppSession`
  ownership and Settings consent-change cancellation, added opt-in-gated
  reader/list/Today sign-in code surfaces, updated `PRIVACY.md` and ADR-0006,
  and drafted the Proposed iOS notification privacy amendment in ADR-0088.
  Gmail's `.trustedSignInAssessment` capability remains off pending E1–E5 live
  evidence.
- Inbox split into People and Updates, plus Subscriptions view (#295, ADR-0035
  amendment, ADR-0006): adds the two-way **People & Updates** inbox mode
  showing live counts (**People N · Updates M · All**), deterministic local
  classification with remembered per-sender People/Updates overrides,
  expandable per-sender bundles in Updates with undoable bundle archive, and a
  **Subscriptions** sidebar mailbox built locally from cached `List-Unsubscribe`
  headers with explicit unsubscribe confirmation and undoable Archive all.
- Tracking pixels are removed before a message renders, even when remote
  images are allowed, so senders can't tell when you opened their mail. The
  reader shows a quiet "Blocked 2 trackers" note (#299).
- Privacy adds a default-on "Remove tracking pixels" setting, independent of
  remote-content permission. The reader reports trackers removed or likely to
  load according to that setting (#299).
- Compose Undo Send now shows a compact countdown toast with a ring and Undo
  action for the configured delay (#297).
- Add an explicitly approved isolated mock content-QA build option for native
  body rendering and read-only attachment picking; strict and shipping permissions stay unchanged.
- Full compose now has a localized Later action beside Send on macOS and iOS.
  Later opens the existing schedule sheet, which explains that delivery needs
  Brev running and connected. Demo and isolated Mock accounts retain explicitly
  scheduled messages locally across restarts and deliver them after reconnect.
  Established Mock schedule data that goes missing or corrupt now surfaces the
  existing local-storage error during folder and message loading instead of
  appearing as an empty queue.

### Changed

- Search accepts folder phrases such as “in Sent” and “i Sendt”. The folder chip
  uses each mailbox’s own folder and can be removed independently (#296).

- macOS sidebar (#306): the account switcher is now the sidebar's title, an
  Assistant row sits right under it when AI is on, Inbox, Drafts, Archive, Spam
  and the other mailboxes get theme-coloured icons, Accounts has a "+" to add an
  account, and a footer shows who is signed in, whether mail is up to date or
  offline, and a Settings button.
- Message list (#306): the list header shows the unread count ("Personal ·
  67 unread"), the category tabs are soft pills on macOS too, a thread's
  message count sits right after the sender, and the attachment clip sits
  beside the time.
- Message list (#306): when the list holds mail from more than one account,
  each avatar has a small dot in that account's colour. Colours come from the
  theme's avatar palette, taken in sidebar order.
- Reader on macOS (#302): the "Reply to…" bar's expand button now opens the
  full composer docked under the reader instead of a sheet. It stays open while
  you read other mail and closes on Send or Close, which save the Draft as
  before.
- Docked reply on macOS (#302): with AI Writer on, quick reply starters (Reply,
  Say yes, Decline politely, Ask for more time, Ask a question) and a
  "Describe your reply" field sit under the fields. They run only when clicked
  and show the usual AI preview before anything lands in the Draft. They are
  hidden when AI Writer is off.
- Docked reply on macOS (#302): Send, Later (schedule send) and Write (AI
  Writer) now sit in a bar at the bottom of the reply, with attach and
  formatting on the right. Later and Write appear only when the account
  supports them. Send keeps ⌘↩ and Undo Send.
- macOS reader toolbar (#306): actions sit in capsules. Reply, Reply All and
  Forward share one; Archive, Delete, Move and Snooze share the next, then
  More. The AI Sidebar button has its own, and search sits at the far right.
  On a narrow reader, Reply All, Forward, Move and Snooze fold into More.
- macOS reader (#306): the message column is centred in a wide reader. A
  thread's header names who is in it, shows the message count as a chip,
  and has a Summarize link next to it instead of only in the ••• menu.
- macOS reader attachments (#306): attachments are cards in a grid, each
  with a file-type icon, the name, the kind and size ("PDF · 240 KB"), the
  main action and a ••• menu. Hover, double-click to open and drag-out still
  work.
- Reader threads (#306): an expanded message in a thread now lists its
  attachments, with the same cards (macOS) or rows (iOS) and actions as the
  single-message reader: preview, save, open, Save All, double-click and
  drag-out. Inline images and the calendar invite stay where they were.
  Save to Google Drive is still only in the single-message reader.
- macOS compose: the Format menu's Bold, Italic and Clear Formatting now work,
  Cmd-B, Cmd-I and Cmd-U format the message body instead of reaching the main
  menu (where Cmd-U marked a message read), and Insert Link applies the link even
  when the link sheet moved focus. Reopened Drafts use the editor font instead of
  Times. A Light or Dark editor that differs from the window paints its own
  background so the text stays readable.
- macOS compose header: To, Cc, Bcc, From and Subject share one label column
  whose labels start on the body text's left edge. Every header row, Cc and Bcc
  included, has the same height and one hairline below it that runs to the
  window edge. The collapsed row reads "From" with a Cc/Bcc control, and a
  refused Draft shows its explanation once. The link
  sheet's "Display text" label and the empty Templates text are now translated.
- iOS compose header: the labels start on the body text's left edge. Every header
  row, Cc and Bcc included, has the same height and one hairline below it that
  runs to the screen edge. The label column grows with the text size, so
  "Subject" stays on one line.
- A saved Draft with a bulleted or numbered list made in Brev reopens with its
  list intact instead of being refused. Nested lists stay refused.
- Closing a detached message window no longer crashes Brev (#286).
- New-message recovery now only reopens a message after a crash or forced quit.
  Closing a compose window normally forgets it, and a Draft that cannot be
  restored no longer blocks New Message: it opens blank with a note that any
  saved copy is still in Drafts. Drafts themselves are never changed.

- Reopening a supported locally saved formatted draft or new-message recovery
  preserves its original HTML on an unchanged Save/autosave and its emphasis,
  links, line breaks, owned attachments and metadata when edited. Pending,
  cancelled or unproven restoration cannot overwrite or send the original.
  Missing local proof, unsupported formatting, inline content and formatted
  drafts opened in plain-text mode show an explanation and a non-destructive
  Close action. Returning from HTML preview preserves the edited rich body.
  The supported restoration subset is text, line breaks, bold, italic, underline
  and links, plus `<p>` and `<div>` as line structure and Brev's own flat quotes.
  Saved replies and forwards reopen, and lock their quote again when it was saved
  with this version. A Draft with no local copy opens from the Drafts folder unless
  it has attachments. Opening a Gmail Draft from the list now asks Gmail for its
  draft ID, so it needs a connection and saves back to the same Draft. Lists,
  nested or styled quotes and inline/CID images are
  currently refused rather than flattened. Recovery still uses a
  text-only hint: missing or stale canonical proof is refused, so arbitrary
  unsaved/pre-autosave formatted content cannot be reconstructed.

- macOS rich compose no longer resets bold, italic or typing emphasis during
  editor updates, including pending emphasis before the first character.
  Existing rich text and authored typing fonts keep their formatting when reader
  typography changes; new, untouched empty and plain-text editors follow reader defaults.
  Body and typing colors still follow Light/Dark appearance changes, with protected
  quotes retaining their separate theme color.

- Message bodies with rich rendering disabled now follow the selected reader
  font and text size, retaining bold, italic and links. Font changes also apply
  to already displayed native message bodies; original HTML rendering is unchanged.

- Reopening locally saved mock and IMAP drafts restores attachment rows from
  their owned staged bytes. Saving, autosaving and adding or removing files
  preserve the intended attachment set without uploading retained files again.
  Reopened drafts stay in their original account/mailbox. Unavailable,
  oversized and inline-image drafts are left unchanged with an explanation
  rather than opened for unsafe editing; server-only attachment downloads are
  not added.

- Ambiguous historical IMAP cache records are retained locally for recovery
  but hidden until ordinary server fetches confirm them. Temporary offline
  gaps replace potentially resurrected deleted mail. Clear Cache discards
  recovery payloads while retaining minimal anti-replay identifiers; account
  removal deletes those identifiers too.

- Plain-text readers share a leading-aligned readable column on wide layouts,
  scaled with the selected font size. Sender HTML, print and compose keep their existing layout.

- Reuse the current list presentation's reader navigation context during
  repeated selection, preserving reply visibility and refreshing changed headers.

- IMAP cache maintenance uses selective header queries and row-level updates.
  The historical JSON header writer is now test-only; production keeps a
  read-only migration reader and a memory-only fallback when the index is unavailable.

- Indexed IMAP accounts migrate legacy header caches on first folder access.
  Cached page cursors and individual header lookups use bounded index reads;
  legacy files are removed only after a successful import.

- IMAP pages dual-write their headers and paging metadata transactionally to
  the local index while retaining the legacy cache during the staged rollout.

- Prepare transactional IMAP page-window metadata in cache schema v7. Existing
  mail reads still use the current cache paths; the SQLite read cutover remains
  gated on performance measurements.

### Fixed

- macOS Release/Nightly archives: set `SKIP_INSTALL = YES` on the embedded
  `BrevMCPHelper` (`brev-mcp`) command-line tool target in
  `apps/macOS/Project.swift` (and regenerated `BrevMacOS.xcodeproj`) so
  `xcodebuild archive` produces an Application Archive with
  `ApplicationProperties` instead of a Generic Xcode Archive containing
  `Products/usr/local/bin/brev-mcp`, restoring `xcodebuild -exportArchive`
  Developer ID exports while keeping `Brev.app/Contents/Helpers/brev-mcp`
  embedded.

- AI Writer speaks Norwegian: the action names (Shorten, Translate and the
  others), Replace Draft, Replace Subject and Replace Selection, and the
  "why is this unavailable" messages now follow the app language.
- macOS docked reply (#302): the AI Writer preview now has room to show the
  draft. While a preview is open, the From, To and Subject fields and the
  reply starters step aside, and they come back when you use or cancel it.
- A new message's folded "From … Cc/Bcc" row shows the signature picker again,
  so a signature can be chosen without opening Cc and Bcc first (macOS and iOS).

- Clicking a conversation's disclosure chevron now preserves its hit target
  through adaptive row layout instead of activating the parent message.

- Opening a new composer no longer recovers already-sent content when an
  earlier autosave consumed the compose presentation request. Send and successful
  discard clear only the matching draft's recovery entry, preserving other drafts.

- Command-Return in a detached macOS composer now reaches Send while a message
  field or body editor has focus, using the same validation and undo-send action
  as the toolbar button, including when Caps Lock is on. Holding the keys does
  not repeatedly trigger Send.

- Double-clicking a Drafts row no longer opens an extra reader window alongside
  the composer. Other folders retain double-click reader detachment.

- Collapsed conversations keep their visible row highlighted when a hidden
  reply is selected, and keyboard/menu navigation scrolls to that row. Expanded
  conversations highlight only the selected reply; the reader target is unchanged.

- macOS native UI validation can use `--isolated-mock` for a fresh, mock-only
  sandbox with no production App Group or live-account access.

- If an IMAP recovery index cannot open, stale external body/source caches
  stay unavailable rather than bypassing recovery checks. Fresh server reads
  remain available.

- Destructive IMAP actions now complete legacy-cache migration before
  changing server messages. Migration failure stops the action instead of
  silently queueing it, and headers deleted by these actions cannot return
  through a later first import. Pre-marker historical ambiguity is handled
  by the recovery quarantine; already-completed imports are not reclassified.

- Cached attachment enumeration retains messages whose attachments exist only
  in raw-source or parsed-body caches, even when the header flag is false.
  Cache schema v9 adds the selective attachment index to existing v7/v8 stores
  transactionally instead of limiting it to fresh databases.

- Retrying a legacy IMAP cache import after failed file cleanup no longer
  restores messages already removed from the index. Cached-page threading
  shares bounded reply-link lookups instead of traversing once per message.

- Cache-only IMAP search includes legacy folders before their first open.
  Date repair now targets only missing-date sentinels and starts only from
  cached pages that need it; retention preserves exact fractional-date cutoffs.

- Calendar, Contacts and Tasks now show a centered, per-surface empty state
  with a single action to open Calendar & Contacts settings and connect an
  account.
- Thread readers open on the newest message by default, and message-list counts no longer repeat.
- On iPad and Mac, quick reply follows the conversation; on iPhone, Reply offers Reply All and Forward on long press.
- Unread messages use dots instead of bars, thread cards no longer show accent bars, and Compose has its own iPhone toolbar button.
- macOS reader actions and conversation controls align as a trailing group, and Appearance segmented rows use the theme's monochrome accent, share equal widths, and align at a trailing edge.
- iOS Mailboxes groups Smart Views with Favourites and accounts in one card; compose recipients use compact chips with aligned labels, non-overlapping remove controls, and a compact one-line To row that still wraps when needed. Compact All Inboxes hides redundant folder statistics with consistent date-header spacing.
- Compose field labels share a locale-sized, trailing-aligned column on Mac, and the To row separator now appears on both platforms.
- Repeating calendar events now show every projected date in the
  agenda, day, week, and month views, and the agenda shows a navigable
  30-day range (ADR-0089).
- Creating a repeating Google Calendar event with the "Local" time zone no
  longer fails; the series is pinned to the device time zone, which Google
  requires for recurring events.
- Repeating calendar events with excluded, moved, or cancelled dates now
  show their remaining dates instead of only the first one.
- Calendar: the "event is no longer synced" notice from a stale event link
  now has a close button and clears when you navigate or pick an event.
- Calendar event-detail actions stack vertically when the available width
  cannot fit their labels, preserving readability at accessibility text sizes.
- Calendar: saving “This and Future Events” at the start of a series
  updates the existing series instead of leaving a duplicate with an
  invalid end date. Later splits preserve the original series' fields.
- Contacts detail actions stack vertically when their labels cannot fit,
  while standard contact labels are localized and arbitrary custom labels
  retain their original spelling.
- Settings → Calendar & Contacts lists each collection on one line with a
  trailing switch, gives source switches their own rows, moves cached
  counts into the status line, and drops the empty separator rows on iOS.
- Message-list thread counts sit beside arrival times, Mac thread chevrons appear on hover or selection, and iPhone separators align with sender names. Mac folder unread counts appear in the window subtitle, date sections collapse only on Mac, and selected rows use the system highlight without a leading bar.
- Mac search keeps its mailbox scope visible, shows only structured filter tokens, and reports partial results only when a mailbox search fails.
- Reader body text aligns with the sender column, and the Mac conversation summary shows only its message count.
- iPhone Mailboxes uses a leading Settings gear menu, keeps Edit trailing, uses outline row icons, and spells Favorites consistently; Calendar, Contacts and Tasks no longer have an Apps header.
- iPhone compose collapses optional recipient and sender fields into a localized summary, truncates long recipient chips, and uses a circular theme-backed Send button.
- Mac compose uses a unified native toolbar for Send, formatting, attachments, and secondary actions, with a live subject title and localized fallback.
- Mac compose labels share a locale-sized trailing column, and To fields have an inset separator.

- Drive attachment uploads use correctly separated multipart parts. Cancelling
  a transfer stays a cancellation, and a later upload no longer reuses an
  invalidated session.

### Added
- Compose (including inline reply) can optionally add a three-day no-reply follow-up reminder; sent copies with an active reminder appear in the **Waiting** smart view and surface in **Today** when overdue, clearing automatically when a reply arrives.
- Opted-in remote server drafts are saved before sending so canonical draft metadata and follow-up identifiers stay aligned across providers, and Waiting searches filter strictly over source-owned cached Sent messages.

- macOS Today page (#292): with no message open, the reader greets you and
  lists conversations from people that wait on you and sent mail still waiting
  on a reply, plus a count of unread updates. It reads only mail already on
  this Mac, with fixed rules and no AI. "Ask about my mail" opens the
  assistant when AI is on.
- Notifications settings explains sign-in code and link availability per account.
  The feature remains unavailable until provider trust evidence and panel wiring are complete.
- Calendar event attachments backed by Google Drive can be saved as a
  copy to a folder you choose. The event keeps its original link.
- README shows demo screenshots of the macOS and iOS apps in light and dark
  mode, kept in `docs/screenshots/` and switched by `prefers-color-scheme`.
- Removed sources with retained, disconnected caches remain browsable as
  read-only Contacts, Calendar, and Tasks data without restoring an active
  source.

### Changed

- iOS TestFlight builds are made by one script, `scripts/release-ios-beta.sh`, on the release machine. It runs the launch regression and export checks, takes the next build number from a counter, verifies the archive and uploads it. `--dry-run` signs and exports without uploading.

## [0.2.8] - 2026-10-11

### Changed

- Mac reader: the related-mail strip above a message is quiet until it has something to say. The "Showing cached conversation" sentence and the always-visible Spam and Trash button are gone; an untouched conversation shows only Load related mail, and Spam and Trash appears after a lookup has run. Norwegian wording is clearer ("Last inn relatert e-post", "Inkluder søppelpost og søppel").
- App icons: Frost, Smoke and Obsidian glass envelopes replace the old finishes. Smoke is the default; saved icon choices keep their corresponding finish. Compact drawings keep small Dock icons sharp, and the login screen uses Smoke.

## [0.2.7] - 2026-10-10

### Added

- Mac message list keyboard: Delete moves the selected message (or the checked messages) to Trash with the usual undo, Escape clears the checked messages, Home and End jump to the first and last message, and Page Up and Page Down move ten messages at a time. The Keyboard Shortcuts window lists them.

### Changed

- iOS Settings: Add DAV Source and Reconnect Source open as a page on the Settings stack instead of a sheet over the Settings sheet. On iOS 27 the nested sheet made SwiftUI close the whole Settings sheet. iPad and Mac keep the sheet.
- iOS: Settings opens as a sheet over the mailbox instead of replacing it, so list selection and scroll position survive, and it follows the app theme and color scheme. The root is one grouped list under the task headers App, Reading & Composing, Organization and so on, and its rows push straight to their pane and use the standard list row height; the extra category level and the clipped "Accounts & Connectio…" title are gone.
- iOS: every Settings pane is a native inset-grouped form. Explanations moved from always-visible captions under each switch into section footers, pills became plain rows, and nested cards are gone. Mac Settings is unchanged.
- iOS Accounts: each account opens its own page with a labeled "Show in Mail" switch per mailbox and a checkmark list for the default mailbox. Sign out and Remove ask for confirmation; so do removing a restored account, a Privacy allowlist entry, an AI provider and a Smart View.
- iOS Notifications: "Show dock badge" is now "App icon badge", the delivery explanation is plain language, per-account switches sit one level down, and a denied permission shows an Open Settings row. The Test notification row only appears once notifications are allowed instead of fading below contrast.
- iOS Smart Views: reorder by dragging (Edit, then drag) instead of up and down buttons, and the editor and saved-search sheets have Cancel and Save in the navigation bar. Folder Sync lists folders and opens one page per folder instead of a three-column table.
- iOS Calendar, Contacts and Tasks: the "no sources" screens name the real Settings path and have a button that opens Calendar & Contacts settings directly, and the search field stays hidden until there is something to search. Done sits at the trailing end of the navigation bar in the primary text colour. Calendar moves the layout menu, range title and + into the navigation bar and Today, previous, next and sync into the bottom bar, with 44 pt controls and labels such as "Next Week". On iPhone the month grid shows event dots, each day is one button whose label lists its events ("Wednesday, October 14, 3 events: Standup, Review, Lunch"), and day and week blocks speak their time and place. Tasks use a native Add/Save sheet with Cancel, rows keep the completion switch as its own 44 pt control, overdue tasks say "Overdue", and deleting a task asks first. Mac Calendar, Contacts and Tasks windows are unchanged.

- Mac message list multi-select: Command-click toggles a message, Shift-click selects the range from the last selected message, Shift-Up and Shift-Down extend it, and Edit > Select All Messages (Command-A, while the list has focus) selects every message in view. With two or more messages selected the reading pane shows how many are selected, with Mark Read, Mark Unread, Flag, Archive and Delete buttons.
- Mac message list: a plain click or arrow key now returns to a single selected message instead of toggling checked messages.
- Mac thread cards highlight on hover, show an "Expand message" or "Collapse message" tooltip, and have a clearer expand chevron. The reader's "More message actions" menu now has a tooltip.
- iOS message list: a Select button in the navigation bar enters selection mode like iOS Mail. Select All and Cancel replace the bar's buttons, Mark, Move, Archive and Delete sit in the bottom bar with 44 pt targets that grow with Dynamic Type, and any action ends the mode. The long-press "Select" still works, and unticking the last row no longer drops you out of selection mode.
- iOS message list: unread rows show a leading accent dot and a semibold sender; read rows have neither. Swipe right toggles read; swipe left shows More, Flag and Archive (Delete when the account has no Archive folder), with a full swipe archiving. More opens an action sheet (Reply, Reply All, Forward, Snooze, Move, Junk). The long-press menu leads with Reply, Mark and Move/Archive/Delete and folds everything else under More.
- iOS message list: All Inboxes uses the same compact rows as a single mailbox. Date headings are plain headings instead of tiny collapse buttons. The title is the navigation title with the unread count under it, the Refresh button is gone on iPhone (pull down to fetch new mail, which now runs the same refresh as the Refresh command), and the empty and error states use the system layout with readable colors.
- iOS Mailboxes is a native inset-grouped list like iOS Mail: Favourites, Smart Views, Calendar/Contacts/Tasks, then one collapsible section per account. Rows share one style with the unread count as trailing secondary text, the title is a large "Mailboxes" (or the active profile name), the profile switcher moved to a toolbar menu, and Edit opens the favourites editor. The leading "Inbox ›" shortcut is gone; open a mailbox and Back reads "Mailboxes". Long account names wrap instead of truncating.
- iOS: Move To, Copy To, Note, Properties, View Source, Show Headers, Create Task, Create Meeting, Follow Up, Outbox and Choose Mailboxes are native sheets with a navigation bar (Cancel on the left, Save, Create, Done or Continue on the right), grouped lists and forms, a system search field for folders, and sensible detents. Choose Mailboxes gains a Skip button and lists the default mailbox as a checkmark list whose rows say "Make <mailbox> the default" to VoiceOver. The Ask AI sheet has a title and Done, says "on this device", names the sender by display name instead of the address's local part, and drops the Command-Return hint. The Mac dialogs are unchanged.
- iOS sheets share one appearance modifier that reads the saved appearance settings, so a sheet follows the system when Brev does and stays pinned when a theme is pinned, instead of pinning its own colour scheme from a theme that could be stale. Sheets also paint the theme's background and tint.
- iOS search uses the system search field like iOS Mail: tap it for Cancel, a Current mailbox / All mailboxes scope bar, suggestions (recent searches, suggested filters and senders from mail already on this device) and tokens for Unread, Flagged, Has attachments, a sender, a date or a From/Subject scope, which replace the chip row. The stacked "This folder · Filters", chip and status bands above results are gone; a single footnote under the results appears only while cached matches wait on the server, an attachment-content scan runs, or a search failed. Recent searches stay on this device (PRIVACY.md). Mac search is unchanged.
### Added

- iOS: the compose paperclip is now a menu like iOS Mail's. It offers Photo Library, Take Photo (only on devices with a camera), Attach File and Scan Documents (only where the document scanner is supported; a scan is attached as one PDF). Photos, camera pictures and scans are processed on the device and nothing is uploaded until you send the message. Brev asks for camera access only when you pick Take Photo or Scan Documents.

- Mac reader attachments behave like Apple Mail: drag a row to Finder, a compose window or another app to copy the file with its original name, double-click a row to open it in its default app, and see the filename and size when you hover. Messages with two or more attachments get a "Save All…" button that saves them into a folder you choose without overwriting existing files.

### Fixed

- Opening a folder no longer fetches its first page of messages twice.
- The reading font in Settings > Appearance > Fonts now also applies to the reader's labels, buttons, and thread headers, not just message text.
- iOS Settings: the Mac-only cache path, the Mac-only import tools, the capability roadmap and the "System accent is available on Mac" note no longer appear, an untranslated "Calculating..." is localized, and settings search no longer offers rows that do not exist on iPhone. "Rules & Organisation" is now "Rules & Organization".
- iOS Appearance: the mail preview text now follows Dynamic Type.
- Accessibility: all 37 built-in themes now meet WCAG contrast for accent, warning and danger text (4.5:1) and for success and info glyphs (3:1). 31 palette colours across 15 themes (Brev Paper, Brev Forest, Nord, Nordic, Gruvbox, Solarized, Catppuccin Latte, One Dark Pro, Blurple Night, Pearl Light, Tender and Tomorrow) were adjusted in lightness only. Outlined buttons use a 3:1 outline, and selected filter chips keep readable text on their accent tint.
- Accessibility: icon buttons, filter chips, status banners and buttons grow with Dynamic Type and keep a 44 pt touch target on iPhone and iPad. A new Reduce Motion helper is available for animations.
- iOS add-account: the email field offers saved Keychain credentials (and the password field fills from Keychain, which matters most when signing in again), Return in Email runs Find settings and then moves to the password, host and port fields use the URL and number keyboards without autocapitalisation or autocorrect, and VoiceOver reads each field's label instead of its placeholder.
- iOS login: a build without a Google client no longer shows developer instructions; it says Google sign-in is unavailable and that a Gmail account can still be added with an app password. Explanations on the page are larger, and a failed sign-in or restore is announced to VoiceOver.
- iOS: a locked Keychain on iPhone or iPad says "Your device is locked" instead of "Mac Keychain is locked". The sign-in-required and sync banners are localized (Norwegian included), the "Sign in again" button is 44 pt and separately focusable for VoiceOver.
- iOS: the share extension is a native sheet. It lists the text, links and files being shared with Cancel and Open Brev in the navigation bar, uses Dynamic Type text styles and system colors, and fills the sheet instead of sitting in a fixed 300 pt card.
- iOS: the Mail widget showed Apple's "please adopt containerBackground" placeholder instead of your mail; it now draws normally and hides sender and subject when the device is locked or content is hidden.
- iOS: the notification content extension scales with Dynamic Type, uses a neutral avatar colour and no longer repeats the sender, subject and body above itself.
- Norwegian: the widget and the share extension are translated; counts read correctly ("I går, 1 melding", "1 filter aktivt", "1 vedlegg"); unsubscribe, remote-content, read-receipt, attachment-action, recipient-source and attachment-status messages are translated. English "1 days before" for a one-day calendar reminder now reads "1 day before".
- iOS compose now behaves like iOS Mail when you close it. Cancel on a draft you have edited asks Delete Draft or Save Draft, and Cancel on an untouched compose or reply just closes it (a reply no longer leaves a stray draft). Swiping the sheet down on an edited draft is blocked and shows the same choice, and Cancel and swipe-down are disabled while a send is counting down. Discard Draft in the ••• menu now asks before deleting.
- iOS compose opens with the keyboard up: New Message focuses To, a reply puts the cursor above the quoted message, and Return moves To, Cc, Bcc, Subject and the body in order.
- iOS compose text follows Dynamic Type. The message body, which previously ignored the system text size and showed a reply's quote in a tiny default font, and the toolbar icons now scale. At the largest accessibility sizes the title yields so Cancel and Send stay on screen.
- iOS Insert Link, Schedule Send and Templates are native sheets with Cancel/Done in the navigation bar. The link field uses the URL keyboard, Schedule Send scrolls on small phones, and templates are searchable with the system search field.
- iOS Google Drive sheets no longer impose a 560 pt minimum width that made them wider than an iPhone screen; they get a navigation bar with Cancel and a scalable icon.
- Reply attribution lines are localized and use your local time ("Den 9. okt. 2026 kl. 10:13 skrev …:") instead of English text in UTC. Signature placement still recognises English lines in older drafts.
- iOS recipient chips read as one VoiceOver element with Remove as an action instead of two stops.
- iOS compose no longer logs "Modifying state during view update" while the body editor is created or its text is replaced.
- iOS: opening a message on iPhone now pushes the reader with the system animation, and swiping from the left edge goes back to the list (the Back button names the mailbox). The list behind it is no longer visible to VoiceOver.
- iOS: the reader has the Apple Mail action bar. Archive (or Delete when the account has no Archive folder), Move, a Reply menu (Reply, Reply All, Forward) and New Message sit along the bottom; previous and next message chevrons sit in the navigation bar. The duplicate bottom ••• menu is gone: the one ••• menu in the navigation bar now holds the message actions, related mail, Original and "Ask AI", for single messages and conversations alike. The conversation header no longer shows the mailbox address, and expanded conversation cards show "to …" like the single-message header.

### Fixed

- iOS message list text and controls follow Dynamic Type up to the accessibility sizes (date headings, status icons, category tabs, bulk actions). VoiceOver no longer reads the avatar initials before the sender, and reads the date as "25 minutes ago" instead of "25m". At accessibility sizes the thread count moves under the sender so names are not cut to "Marte Solh…".
- iOS: archiving, deleting or moving a message from the reader now shows the "Archived/Deleted/Moved" toast with Undo above the bottom bar and announces it to VoiceOver, then shows the next message with a slide, or goes back to the list when none is left. Undo and Dismiss on toasts are 44 pt targets on iPhone.
- iOS: the reader header's sender row and "to …" row are 44 pt tall, and tapping the sender opens their contact card. The quick-reply bar has 44 pt buttons, a Send return key, a themed placeholder, a Dynamic Type send glyph, and VoiceOver announcements for sending, sent and failure. Collapsed conversation cards read sender, date and snippet as one element, the conversation subject is a heading, and the thread animations honour Reduce Motion.
- iOS Mailboxes VoiceOver: counts read as "16 unread", the selected mailbox is marked selected, section titles are headers, and a collapsed account announces its unread count with its state.
- iPad: Reply, Reply All, Forward and New Message open compose as a form sheet over the current window instead of a separate full-window scene, and a relaunch no longer restores a stray compose window. The detached reader and compose windows now follow the app theme and color scheme.


- The attachment count above a message's attachments reads "1 attachment" or "2 attachments" (and "1 vedlegg" in Norwegian) using proper plural rules.

## [0.2.6] - 2026-10-09

### Added

- Settings > Appearance > Fonts picks a font for the sidebar, the message list, and reading (compose uses the reading font), with a "Use One Font Everywhere" shortcut. Your current message font carries over to the list and reader. The Message font row in Mailbox View moved here, and Reset to Defaults now resets fonts too.

### Changed

- iOS: the message reader header now follows Apple Mail. The avatar, a single-line sender name and a short date (time today, weekday this week, day and month this year) share the first row, the "to" line sits beneath, and the subject follows in semibold above a hairline. The sender address and full date moved into the expanded recipient details. Conversation cards use the same name and short date row.
- iOS: the related-conversation bar no longer sits above the reader. "Load related mail", "Retry" and "Include Spam and Trash" moved into the reader's ••• menu, the Original/dark rendering switch moved there too, and a single footnote line reports loading, failed or partial lookups. macOS keeps the existing bar and body toggle.

### Fixed

- iOS: the snooze sheet now looks like a native iOS sheet. It has a navigation bar with Cancel, an inset-grouped list that follows the active Brev theme, quick options that show their wake time (with new "This evening" and "This weekend" options when they apply), and a "Choose date & time…" screen with a graphical calendar and the Snooze button in the navigation bar. The sheet follows the app's dark mode, and the wake time wraps below the title at large text sizes. macOS keeps its existing layout.
- Mac toolbar band and Inbox category bar no longer carry an extra theme-colour layer, so they match the translucent panes beneath them.
- iOS add-account sheet follows the app theme and dark mode instead of rendering the light theme (white background, invisible title). Add now sits in the navigation bar, Test connection appears only with manual server fields, and the provider shortcuts use themed buttons.
- Mac message list does less work on the main thread: pinned-message state no longer re-encodes every loaded message on each list change (about 3 ms to 0.02 ms per change in a 10,000-message folder), the reader finds the selected message without scanning the folder, and sender photos stay visible while rows scroll instead of flashing initials first.
- Mac releases are built with the macOS 26 SDK, so the app uses the current macOS design (toolbar buttons get their glass backgrounds) instead of running in compatibility mode.

## [0.2.5] - 2026-10-08

### Added

- Sidebar account rows show an account icon and collapsed Inbox unread count; mailbox titles show unread counts for the selected Inbox or folder.
- Readers support quick replies with Undo Send and an option to continue in the full composer.

### Changed

- Mac Inbox categories use plain icon-and-label tabs with an underlined selection on one shared blurred surface, so scrolling mail remains visible behind the filters. Reduce Transparency keeps the surface opaque.

### Fixed

- Expanding a quick reply preserves the typed text when the full quoted message loads, and the placeholder names the reply recipient; detached iPad replies preserve the same prefill. Quick reply skips self-authored latest messages, hides when no replyable message exists, and keeps queued sends on the originating account.
- Mac toolbar mailbox titles and unread pills retain their full width instead of truncating.
- IMAP messages now load when the server places the UID after the body
  literal, as Microsoft Exchange can do, while still rejecting data for
  a different UID.
- On iOS, Calendar, Contacts and Tasks now follow the active Brev theme. In dark
  mode they had rendered the light theme over a dark background, leaving event
  titles near-invisible.

## [0.2.4] - 2026-10-08

### Fixed

- Mac mailbox titles and account names sit beside the filter button to save vertical space. Category controls stay on an opaque surface; blur is confined to the top toolbar. All Inboxes and other cross-account views no longer show the last account's name.
- Mac mailbox rows and message content scroll behind the native toolbar up to the window edge, with blur rather than being cut off below it.

## [0.2.3] - 2026-10-08

### Fixed

- Mac installers now include an Applications shortcut for drag-to-install and no longer expose Xcode export logs or plists. Stable and Nightly packaging both verify the mounted installer layout before publication.

## [0.2.2] - 2026-10-07

### Fixed

- Mac auto-update no longer fails with "An error occurred while running the updater": signed builds now carry the sandbox entitlement Sparkle's installer needs. Installs of 0.2.0 or 0.2.1 need one manual download of the next release; updates work from then on.

## [0.2.1] - 2026-10-07

### Added

- Appearance settings have a **Reset to Defaults** button that restores the default themes, accent, window style, text size, density and app icon after confirmation.
- The Mac toolbar has a trailing button to show or hide the AI Sidebar.

### Changed

- Settings groups use rounded grouped surfaces with plain headings, like System Settings.

### Fixed

- The top of the reading pane no longer takes on colours from the selected message; it fades from the theme background instead of blurring the message.
- The inbox category bar is solid, and the message list no longer draws a blur band below the list header.
- Gmail inbox categories (`CATEGORY_UPDATES` and similar), `UNREAD` and `CHAT` no longer appear as sidebar folders or label chips, and `STARRED`/`IMPORTANT` show localized names.

- Signed Release and Nightly builds install a Developer ID provisioning profile for the macOS widget extension, which every signed archive since the widget was added had been missing.

### Changed

- Sparkle update signing uses a new EdDSA key starting with 0.2.0. Installs of 0.1.0 or a September Nightly cannot auto-update to it; install 0.2.0 manually once, and later updates work normally.

### Fixed

- Signed release jobs use a replacement signing environment after the original
  environment stopped assigning runners. Existing release tags can be retried
  through the current workflow without moving the tag.

## [0.2.0] - 2026-10-06

### Fixed

- Calendar and Contacts QA follow-ups: event writes that add attendees
  now set `ORGANIZER` so scheduling servers can send invitations (the
  basic-auth username when it is mailbox-shaped, else the source's
  principal URL); the attendee field rejects non-addresses with an
  inline hint instead of accepting them; sync failures on source rows
  show the readable error text instead of raw enum case names like
  `missingCredential`; RSVP reply badges and confirmation sentences
  localize; and Settings refreshes source rows and cached counts when a
  background sync pass lands while the section is open.
- Norwegian mail and backend strings now localize in every interpolated
  message. The string catalogs carried keys with raw `\(…)` source text, but
  `String(localized:)` looks up the `%@`/`%lld` format key, so 168 entries
  could never match and silently fell back to English. All keys and their
  translations now use the format specifiers the runtime generates.
- Settings and auxiliary macOS windows now share Mail's appearance policy.
  Appearance and Settings section controls adapt to narrow widths and large
  text; theme/icon names wrap, and dismissal/reset controls remain readable.
- Performance exports require a process and run start, exclude unrelated
  test timings, and no longer treat body fetch as visible message opening or
  list reload as launch time. Sparse or missing measurements cannot silently
  pass the budget gate.
- The desktop now starts in Compact list density as ADR-0085 describes. The
  call-site wiring that PR #180 described was missing from its merge, so a
  fresh install still opened Comfortable; every density `@AppStorage` default
  and the settings preview now use `MailboxListDensity.platformDefault`, while
  stored preferences keep winning.
- Unblocking a sender in Settings now updates open message lists immediately;
  the "Blocked sender" indicator disappears without restarting the view.
  Saving the blocklist posts a change notification that lists observe, and
  message rows derive their status glyphs once per render.

### Added

- Appearance separates Theme, macOS System accent, and Custom accent from
  light/dark mode. Quiet theme accents remain the default; saved custom
  colors survive source changes, while effective controls adjust for contrast.
- Sidebar account/app groups and matching neutral management menus reduce
  visual competition without removing favorites, Smart Views, or destinations.

- Desktop Favourites puts All Inboxes and each account inbox above collapsible
  accounts, with editable Drafts/Sent shortcuts and saved order/visibility.
  Compact rows follow desktop sizing; arrow navigation stays in the sidebar
  until Return or Right opens the mailbox.
- Brev Mono Grey is the new default dark theme, with softer charcoal surfaces
  and readable text contrast. Existing saved themes and accents are preserved.
- Appearance now offers Off, Sidebars only, and Full windows transparency,
  with labelled opacity sliders and a preview of Mail/Settings and
  Compose/message windows. Full windows covers all of these surfaces;
  Sidebars only keeps content and auxiliary windows opaque.

- Settings now uses eight task categories plus About & Updates on both
  platforms, with subpages for Writing, mailboxes, privacy, and storage.
  Send safety precedes expandable recipient history; remote-image and avatar
  permissions live in Privacy, browser choice in Reading, and preference sync
  in Sync & Storage. Existing settings and search destinations are preserved.
- iPhone mailbox navigation uses inset Favourites, account, and utility groups,
  aligned counts, and a checkmark-based shortcut editor. Large text wraps
  without icon overlap and keeps the unread/draft count meaning visible.

- iOS mailbox Favourites show All Inboxes and each account inbox first, with
  editable Drafts/Sent shortcuts and saved ordering, visibility, and account
  expansion. Inbox counts use unread mail; Drafts uses the total draft count.

- The nightly release workflow now ships the newest commit with a
  passing Build run (instead of refusing when main's head only has
  cancelled runs), runs at 23:47 UTC to avoid the busiest GitHub
  runner-provisioning window, and a bounded watchdog re-runs failed
  jobs when the macOS runner was never acquired — up to three total
  attempts, never masking genuine build failures.

- Manual runner startup diagnostics compare macOS runner pools and release
  environment access without building or publishing an app.

- Home Screen widgets (ADR-0083): a "Mail" widget in small and medium
  sizes on iOS and macOS shows the unified-inbox unread count — the
  same number as the app badge — plus the three newest senders and
  subjects. Content updates after each sync via a shared
  `WidgetSnapshot.json`; the widget performs no network requests and
  honors Settings → Notifications "Show previews".

- Calendar, Contacts, and Tasks sources now stay fresh on their own:
  sources with sync enabled pick up remote changes on the configured
  fetch interval (the same setting that governs mail), while the app
  is open — no more manual Sync Now to see edits made elsewhere.
  Sync remains strictly opt-in per source.


### Changed

- The desktop message list shows a compact header with the mailbox name and
  account context, matching the iPhone header, instead of leaving the column
  untitled.


### Changed

- Mail toolbar controls show a hover tooltip matching the name VoiceOver
  announces.
- Settings popups share one trailing column, callouts fill their row, pane
  headings stop repeating the tab that names them, and Mailbox View shows
  Reading, Message list, Folders and Browser in a single scroll.
- The macOS composer shows Send as a filled accent button with an obvious
  disabled state.
- Appearance is resolved once at the app root, so settings, account setup,
  PIM covers and compose inherit the same theme.
- The desktop message list has a compact header with the mailbox and account
  context.
- Message rows mark unread with a thin leading bar, keep status glyphs beside
  the subject, and close with a hairline separator.
- Favourites start with All Inboxes only (account inboxes remain available in
  the editor) and the Smart Views header uses the same text action as
  Favourites.
- macOS starts with the Compact list density instead of Comfortable
  (ADR-0085); an existing choice still wins.
- The reader's toolbar actions sit with the search field at the trailing edge
  of the window.


### Fixed

- Settings → Folder Sync now resolves the mailbox Mail is effectively showing
  when the mailbox list is open, instead of an empty "Choose mailbox" scope
  with no folders. An explicit mailbox selection still wins; the zero-account
  empty state is unchanged.
- Mail status banners, error messages, and empty states now follow the app
  language: refresh/load/search failures, message and folder actions, and the
  "no messages" states for search, filters, smart views, and empty folders
  resolve through the BrevMail String Catalog instead of hardcoded English.
- Gmail delta sync no longer aborts when a changed message was permanently
  deleted server-side. A missing message detail removes the local copy instead
  of failing the whole sync with an HTTP 404 error and stalling new mail.

- Fixed an immediate iPhone launch crash caused by mailbox view construction
  exhausting the main-thread stack in Release builds.

- Transparent Mail and Settings sidebars are no longer covered by opaque root
  backgrounds. Window opacity reaches 100%; the desktop's inactive message-card
  opacity control has been removed from its flat reader layout.

- Compact desktop sizing preserves native toolbar button proportions while
  keeping sidebar, message-list and reader content at the selected density.

- Desktop Settings responds to arrow keys when its sidebar has keyboard focus,
  and search results can be activated across the full row.

- Desktop Appearance now controls shared text size and interface density,
  including sidebars, mail views, settings, and auxiliary editors. Existing
  size/density preferences are preserved; Settings search routes to Appearance.

- iPhone and iPad mailbox rows remove excess outer padding, retaining
  44-point touch targets while showing more folders on screen.
- iPhone message rows, inline replies, and conversation identity now scale
  coherently with Dynamic Type and stack at accessibility sizes. Sender
  addresses remain readable at ordinary phone widths.
- Rich message bodies recalculate their height when a reader is resized,
  preserving the final lines without reopening the message.
- Invalid To, Cc, or Bcc recipients prevent sending and display a visible
  correction message; unfinished drafts can still be saved.
- Search keeps mailbox scope visible and groups secondary controls in a
  Filters menu. Unverified result coverage includes an explanation and Retry.
- Mail search controls, message counts, and compose feedback use Norwegian
  translations; elapsed message ages use consistent positive durations.

- Standard mailbox names — Inbox, Sent, Drafts, Trash, Spam, Archive,
  Snoozed, Scheduled, Flagged, and All Mail — now follow the app language
  instead of always showing English, so a Norwegian interface shows
  Innboks, Sendt, Utkast, Søppel, Søppelpost, Arkiver, Utsatt, Planlagt,
  Flagget, and All e-post. The message-list header uses the same name as
  the mailbox sidebar instead of the raw server folder name.

- Google Drive Picker configuration now reaches both app bundles and the local,
  nightly, and release builds. Local configuration reports presence only and
  passes the API key through a protected temporary xcconfig.

- The reader's related-conversation bar no longer overflows at
  accessibility Dynamic Type sizes: its Retry / Load / Spam-and-Trash
  chips now stack full-width beneath the status message instead of
  squeezing into hyphenated columns.

- The top status banner on iPhone — including the sign-in-required
  banner — now presents as an inset rounded card below the navigation
  bar instead of a full-width band flush against it.

- The re-authentication sheet titles itself "Sign in again" when the
  account re-authenticates via OAuth (Google or Microsoft) instead of
  the password-centric "Update mail password".

- Fixed a build blocker introduced by the Norwegian localization import:
  Xcode 27's string-symbol generation rejected ~100 colliding catalog
  keys (case/punctuation variants like `Block Sender`/`Block Sender…`,
  reserved `Type`, un-nameable `?`). Keys were de-duplicated behind
  explicit lookup keys with identical English text, so nothing visible
  changed — builds now succeed on both older and newer toolchains.

- Stable release builds now receive the configured Microsoft OAuth client ID
  during project generation and archiving, enabling the existing Outlook
  IMAP/SMTP sign-in option when the repository secret is set.

- A rejected mailbox credential now offers "Sign in again" in the
  mailbox sync banner instead of a Retry that instantly re-fails —
  pressing it opens the pre-filled "Reconnect your mailbox" flow on
  both macOS and iOS. Previously the banner reported a generic sync
  problem for authentication failures.

- A native Gmail account whose sign-in is rejected now repairs through
  Google sign-in ("Sign in with Google again") instead of the IMAP
  password sheet, which could never fix an OAuth grant. The mailbox sync
  banner's "Sign in again" action takes the same route on both platforms;
  other accounts keep the pre-filled reconnect flow.

- iPhone: a sync warning no longer covers the mailbox navigation bar —
  the status rail now renders inside each column below its nav bar
  instead of over the split view, restoring VoiceOver access to the
  back button, mailbox title, filter and refresh controls.

- Compose accessibility: the To/Cc/Bcc fields announce their field name
  (not just the placeholder) and the message body editor reports
  "Message body" to VoiceOver.

- iOS Google sign-in now carries the extra scopes a feature asks for
  (Calendar, Contacts, Tasks), so enabling a Google PIM feature no
  longer bounces back with "Google did not grant the requested
  access." The macOS authorize URL already included them; the iOS
  arm dropped them.

- Calendar & Contacts settings: "Reconnect…" on a Google source now
  re-runs Google authorization instead of opening the DAV credential
  form (which could never fix an OAuth failure). The row reads
  "Re-authorize with Google…".

- A Google source failing because the sign-in project lacks the
  Calendar/People/Tasks API now says so — "not enabled for Brev's
  sign-in project" — instead of telling you to reconnect when
  reconnecting cannot fix it.

- iPhone PIM covers (Calendar / Contacts / Tasks opened from Mailboxes →
  More) no longer lay out wider than the screen in portrait — the macOS
  window minimum no longer applies on iOS, so row text and the Done
  button stay on-screen.

- macOS Calendar / Contacts / Tasks windows now pick up a DAV source
  connected while the window is open — previously they stayed on
  "No sources connected" until closed and reopened.

- iPhone landscape reader: the "Back to messages" button is tappable
  again — the floating action bar now moves into the top bar in
  compact-height (its hit region covered the back control on iOS 26+).

- Removing the last account no longer leaves a dangling record that
  raises a permanent "Account couldn't be restored" alert and an
  "incomplete settings" banner on the next launch. Demo/preview
  accounts are now session-scoped (never written to the account store),
  and restore silently purges any stale preview record.

- Add mail account sheet: a failed connect now shows its error inline
  above the action buttons instead of only on the LoginView behind the
  sheet (the scrollable status section was gated on discovery and below
  the fold on iPhone).

- iPhone/iPadOS message lists now reserve real bottom space for the
  floating toolbar pill, so the last row is never born underneath it.
- The reader no longer flashes an empty beat while a body loads — a
  text skeleton fills the space instead; messages that truly have no
  body say so plainly.
- Sign-in: the Google-not-configured caption no longer stacks under an
  error banner — the error takes priority.

- macOS toolbar: the search-scope picker is now a compact menu instead
  of heavy segmented chips.
- macOS composer: Send is a text accent action in the chrome row (was a
  filled capsule), matching iOS; the From row label aligns with the
  field gutter.
- Add DAV Source / Reconnect sheets show a Username field labelled
  "Username (usually your email address)" on both platforms.

- Stub-DAV seed data now uses floating local times so the demo events
  and tasks land at sensible morning hours in the reader's own
  timezone instead of drifting with UTC offsets.

- iOS: the mailbox search field moved to a floating glass capsule above
  the bottom bar — the same bottom-search idiom iOS Mail uses — instead
  of a bordered band at the top of the list. The capsule rides up with
  the keyboard and renders Liquid Glass where the translucency
  preference enables it.




- Add DAV Source / Reconnect sheets now show server-side failures
  (rejected credentials, TLS errors, unreachable host) as an inline
  callout after Connect is tapped — previously they only surfaced in the
  section callout behind the sheet, which is unreachable on iOS.
- DAV source connect/reconnect validation now bounds each request at
  15 s, so a dead endpoint or stalled TLS handshake surfaces an error
  callout promptly instead of ~30 s. Steady-state DAV sync keeps the
  previous request timeout.


- Onboarding no longer flips to "Reconnect your mailbox" after a failed
  first-time account add — the repair title and subtitle now appear only
  when a stored account actually awaits re-authentication. The error
  callout itself still describes the failure.



- Onboarding: a build generated without a Google OAuth client ID now
  explains that Google sign-in isn't configured and points at adding a
  mail account, instead of silently omitting the Google row.

- DAV setup: a credentials rejection that arrives through
  URLSession's authentication-challenge path (401/407 carrying
  `WWW-Authenticate`) now surfaces "The server rejected these
  credentials…" instead of the misleading "could not be reached" copy.- IMAP: `SELECT` no longer appends `(CONDSTORE)` to servers that don't
  advertise the capability — those servers (e.g. mailo.com) rejected the
  command outright, so no mailbox could be opened on them.
- SMTP: accounts on servers that advertise only `AUTH LOGIN` now
  authenticate and send; `AUTH PLAIN` is still preferred when offered.
- iPhone composer: the To field no longer commits partial addresses —
  iOS autocorrect/autocapitalise appended a space mid-typing and the
  space separator committed a bogus chip ("He"). Space now commits only
  once the text already looks like an email address; the field also
  uses the email keyboard with autocorrection off.
- iPhone composer: Cc/Bcc stay pinned to the first line of the To row
  and the suggestion list spans the full field width underneath.
- Event, contact, and task detail panes explain hidden Edit/Delete:
  a read-only DAV collection says so, and a source without "Allow
  editing" points at Settings — previously the panes silently showed
  no actions.
- iPhone/iPad composer polish: the header now follows Apple Mail — a
  centred title and Send rendered as accent text instead of a heavy
  capsule, and the From row sits above Subject instead of below it. The
  keyboard utility bar gains a dedicated Format (Aa) menu, and the From
  row drops the redundant person icon.
- macOS reader re-measures the message body after the window or pane
  narrows, so text wraps at ~700 pt instead of clipping mid-line.

- Contacts and Tasks editing: retrying a change after "…changed on the
  server" now lands — the write re-reads the synced record's href/etag
  instead of replaying the stale `If-Match` the editor captured. Same
  fix as the calendar write path; deletes re-resolve the same way.
- Event, contact, and task editors: a failed save (e.g. "changed
  on the server") now shows the error callout at the top of the form
  instead of below the fold — conflicts are visible without scrolling.- iPhone thread view opens with the latest (or first unread) message
  expanded instead of every message collapsed.
- Calendar editing: retrying an event edit after "This event changed on
  the server" now actually lands — the write re-reads the synced
  record's href/etag instead of replaying the stale `If-Match` the
  editor captured at open time, which 412'd on every retry. Deletes
  re-resolve the same way.
- Add Account: the whole "Advanced setup" row toggles, and Manual
  IMAP/SMTP shows the server form instead of a dead-end warning; the iOS
  sheet gains a navigation title and Cancel.
- Settings → Calendar & Contacts labels the per-source toggles
  ("Background sync", "Allow editing") and stops truncating collection
  names on iPhone.
- macOS Window menu gains "Message Viewer" (⌘0), which also reopens the
  main viewer after the last window is closed.
- iOS: Calendar, Contacts, Tasks and Settings are now real in-scroll
  sidebar rows under a "More" section at the foot of the mailbox tree
  instead of floating pill chips that overlapped the last mailbox rows.
- macOS compose: To/Cc/Bcc labels now share one fixed-width, right-aligned
  gutter with From/Subject, and reply quotes render an accent bar beside
  the muted quoted text instead of only raw `>` prefixes.
- Settings: the "Applies to all mailboxes" note now sits under the pane
  subtitle instead of floating as an orphan banner above the section title.
- macOS search options now use system segmented controls for search
  location, folder scope, and field scope instead of custom capsule
  chips.
- iPad calendar now opens with the agenda column visible and shows a
  single empty state instead of stacking "No events" beside "No event
  selected".
- Calendar, Contacts, and Tasks lists now use the same neutral
  selection fill as the mail list instead of the system accent
  highlight.
- macOS Tasks window now opens at a sensible default size instead of a
  minimal window with toolbar overflow.
- Calendar month view gains grid lines, a semibold weekday header,
  and event chips tinted by their calendar colour.
- iPhone Settings → Accounts: per-mailbox rows give the name and email
  the full width and move the enable switch and default control to a
  second line; "Add account" is a plain accent row instead of a boxed
  button.
- macOS message list: expanded thread children keep their unread dot in
  the parent's dot column while the child avatar and text stay indented.
- iPhone mailboxes root shows a text "Inbox ›" back button, and the
  inbox's last row now scrolls fully clear of the floating bottom bar.
- Sidebar folder rows now keep parent and leaf glyphs in one flush-left
  column, with trailing disclosure controls and a larger macOS hit target.
- DAV source connection now uses a native grouped form with platform-appropriate
  pickers, field chrome, and inline validation after input.
- Message-list rows now use a compact Apple Mail-style leading order:
  selection control, unread indicator, avatar, then message content.
- macOS: the pane holding keyboard focus now owns the selection tint —
  the selected row in the unfocused column demotes to the quieter
  background fill and a dimmed indicator (the Apple Mail cue that
  replaces the drawn focus ring removed earlier), including expanded
  inline thread children.
- Sent and saved-draft copies no longer show raw markup: the mock backend
  now stores the draft's `htmlBody` as the `text/html` body plus a stripped
  `text/plain` rendering (matching real multipart/alternative messages), and
  the outgoing `text/plain` alternative part unescapes HTML entities and
  keeps line breaks instead of concatenating markup.
- Editing or deleting a synced calendar event, contact, or task now
  targets the resource's stored href instead of re-deriving
  `{uid}.ics/.vcf` — a server-side rename (or a server that never used
  the uid-filename convention) no longer leaves the item permanently
  unwritable with 412 conflicts. Sync also drops a stale cached copy
  when an incoming item shares its UID under a different href.
- Saving a mail profile immediately reconciles navigation with its new
  membership, including when the selected mailbox is removed from the profile.

### Performance

- The first rich-HTML message open of a session no longer pays the
  WebKit process spawn and remote-content rule-list compile on the open
  path: a hidden renderer is pre-warmed during the background startup
  phase (skipped when bodies render as plain text).
- Mail root view no longer re-decodes the VIP sender list and custom
  mail profiles from persisted JSON on every SwiftUI update pass; both
  are decoded once and refreshed when the stored values change.
- Gmail sync, ICS parsing, meeting-time suggestions, and CalDAV
  freebusy requests now reuse cached date formatters instead of
  constructing one per record.

### Export fixes

- Message exports with the same subject keep independent temporary files.
  Long Unicode subjects now produce bounded filenames, and iOS export failures
  use the package localization catalog.

### Added

- App Intents / Shortcuts: "Check Mail" (foregrounds Brev and refreshes —
  also when the app was already active, via an explicit handoff request)
  and "New Message" (opens the composer with optional To / Subject /
  Body) on both macOS and iOS, exposed to Shortcuts and Siri phrases.
- `brev://compose?to=…&subject=…&body=…` accepts direct fields
  (attachments remain confined to the share handoff), and a bare
  `brev://compose` opens a blank composer.

- Norwegian Bokmål (`nb`) — Brev's first non-English locale (ADR-0058
  amendment). All shipped string catalogs carry `nb` translations
  (BrevMail, BrevSettings, BrevBackend, BrevDesign, BrevCalendar,
  BrevGmail, BrevAI, and both apps' Localizable + InfoPlist strings);
  terminology follows Apple Mail's Norwegian conventions.

- iOS: the on-device store (Realm files, attachments, cached bodies)
  is now marked `NSFileProtectionCompleteUntilFirstUserAuthentication`
  at launch — its contents are encrypted at rest and become readable
  only after the device has been unlocked once since boot (ADR-0082
  Layer A). macOS is unchanged (FileVault already covers it).


- The unified inbox and saved-search lists now have full keyboard
  navigation on macOS: arrow keys move the selection through the merged
  timeline (expanded threads included), Return activates the selected row,
  and the sidebar hand-off moves the keyboard session to the list.
- Calendar/Contacts source foundation (ADR-0072): provider-neutral source
  records, a serial lifecycle coordinator covering connect / reconnect /
  sync opt-in / removal, and CalDAV/CardDAV setup validation (manual
  endpoints and RFC 6764 discovery with HTTPS enforcement and
  credential-safe redirect handling). Sync scheduling lands in a later
  slice.
- Settings Calendar & Contacts source management (ADR-0072): connect
  CalDAV/CardDAV sources with discovery or manual endpoints, see each
  source's shared status, opt into background sync per source, reconnect
  credentials, and remove sources with an explicit keep-or-delete cache
  choice. Unsent source drafts are always deleted on removal; provider
  data is never touched.
- Google Calendar/Contacts enablement (ADR-0072): each Google mail account
  in Settings → Calendar & Contacts can enable Calendar or Contacts through
  a fresh Google authorization that adds the feature's read-only scope. The
  new grant is installed only when it covers mail plus the requested scopes
  for the same account; declining changes nothing. Sync itself is not
  scheduled yet.
- Linked sources on account removal (ADR-0072): removing a mail account
  now lists its linked Calendar/Contacts sources and removes them with an
  explicit keep-or-delete cache choice, so no source is silently orphaned.
  Unsent source drafts are always deleted; provider data is never touched.
- Calendar/Contacts collection discovery (ADR-0072): connected sources now
  list their calendars or address books/contact groups in Settings —
  CalDAV/CardDAV via home-set PROPFIND, Google via the account's shared
  grant. Each collection can be shown or hidden; the choice survives
  refreshes, and a failed refresh never blanks the cached list.
- Calendar event sync (ADR-0072): "Sync Now" on a calendar source (or
  enabling its sync) reads events from the visible calendars into a local
  cache — Google via paged `events.list` with sync-token incremental
  passes and full-resync recovery, CalDAV via RFC 6578
  `sync-collection` or a bounded ETag-diff fallback. Hidden calendars
  are skipped, a failed collection keeps its last snapshot, and each
  event keeps the provider's original payload for round-trip fidelity.
  Browsing views land in a later slice.
- Contact sync (ADR-0072): "Sync Now" on a contacts source (or enabling
  its sync) reads contacts into a local cache — Google via paged
  `people.connections.list` with sync-token incremental passes and
  full-resync recovery, CardDAV via RFC 6578 `sync-collection` or an
  ETag-diff fallback. Hidden address books are skipped, a failed
  collection keeps its last snapshot, photo URLs stay unfetched
  references, and each contact keeps the provider's original payload for
  round-trip fidelity. Browsing views land in a later slice.
- Task sync (ADR-0072): a Tasks source kind joins Calendar & Contacts —
  Google accounts can enable Tasks with the `tasks.readonly` scope, and
  CalDAV sources can be connected as task sources where only
  VTODO-capable collections are listed. "Sync Now" reads tasks into a
  local cache — Google via paged `tasks.list` with `updatedMin`
  incremental passes and full-resync recovery, CalDAV via RFC 6578
  `sync-collection` or a VTODO-filtered ETag-diff fallback. Task sync
  is read-only; browsing lands in a later slice.
- Task writes (ADR-0072 #12): the Editing opt-in on tasks sources
  unlocks create, edit, complete, reorder/reparent, move, and delete —
  Google via `tasks.insert`/`patch`/`delete`/`move` after
  re-authorizing the `tasks` scope, CalDAV via VTODO `PUT`/`DELETE`
  with ETag preconditions. Cross-list moves are a delete+create on both
  providers.
- Tasks browsing and authoring (ADR-0072 #12): a Tasks surface on macOS
  (Window menu) and iOS (sidebar footer) lists synced tasks grouped by
  list with a completed toggle, local search, staleness banners, and a
  detail pane with Copy Link. On writable sources the surface offers
  New/Edit/Delete plus per-row completion; Create Task from a message
  can now write straight into a provider task list instead of only
  Apple Reminders or the share sheet.
- Google Drive attachments (#14): on Gmail API accounts, compose gains
  an Attach from Google Drive action and the reader gains Save to
  Google Drive. Both sit behind a one-time opt-in that re-authorizes
  the account with the narrow `drive.file` scope — Brev can only
  reach files you pick in Google's own chooser and files it created.
  Picked files can attach as bytes (Workspace files export to PDF,
  Office, or CSV) or as a link; saving uploads to a picked folder with
  a rename-or-replace choice on name clashes, with live upload progress
  and a working cancel. The event editor can also attach a picked
  Drive file to a calendar event as a link — providers store the URL,
  never the bytes — and event attachments round-trip through CalDAV
  (`ATTACH;VALUE=URI`) and Google Calendar (`attachments[]`).
- iOS/macOS parity (#79): the iOS reader and thread cards can now Save
  As a message to an .eml file through the share sheet, matching the
  macOS overflow-menu action, and iPad hardware-keyboard users get a
  Help → Keyboard Shortcuts command that opens the same reference the
  macOS window shows.
- Calendar browsing (ADR-0072): a Calendar surface on macOS (Window
  menu) and iOS (sidebar footer) shows synced events in a day-grouped
  agenda with per-calendar colors, cancelled-event strikethrough, and a
  read-only detail covering time zone, recurrence, location, join link,
  organizer, attendees with RSVP state, reminders, and notes. Search
  runs against the local cache only; hidden calendars stay hidden, a
  failed source keeps its cached events with a staleness banner, and
  browsing never contacts a provider. Day/week/month grid views land in
  a later slice.
 - Contacts browsing (ADR-0072): a Contacts surface on macOS (Window
   menu) and iOS (sidebar footer) shows synced contacts in an
   alphabetically sectioned list with monogram avatars, a group filter,
   and a read-only detail covering labeled emails (mailto: links),
   phones, addresses, notes, and group memberships. Search runs against
   the local cache only; hidden address books and groups stay hidden, a
   failed source keeps its cached contacts with a staleness banner, and
   browsing never contacts a provider. Contact editing lands with #9.
 - Calendar day/week/month grids (ADR-0072): the Calendar surface gains a
   layout picker — agenda, day, week, and month — sharing one selection
   and date anchor with previous/today/next navigation. Day and week
   render hour lanes with overlapping events split side by side and an
   all-day strip on top; the month grid shows up to three chips per day
   with a "+N more" overflow, and tapping a day opens it in the day
  layout. Multi-day and all-day events cover every day they span.
- Calendar editing opt-in and write pipeline (ADR-0072): calendar
  sources gain an Editing toggle in Settings → Calendar & Contacts.
  Google sources re-authorize with the calendar.events scope before the
  capability flips; CalDAV sources opt in locally. Behind it, a
  provider-neutral write service creates, updates, and deletes events
  through Google Calendar or CalDAV with ETag/If-Match conflict
  preconditions, and the local cache updates in place. The editor UI
  lands in the next slice.
- Calendar event editor (ADR-0072): on sources with Editing enabled,
  the Calendar surface gains a New Event button and per-event Edit and
  Delete actions. The editor covers title, all-day, times and time
  zone, repeating rules, the target calendar (moving an event between
  calendars is supported), location, attendees, reminders, and notes.
  Changes to repeating events can apply to the whole series or start a
  new series from that date; Google notifies invitees on save or
  delete.
- Contact editing opt-in and write pipeline (ADR-0072): contacts
  sources gain the same Editing toggle — Google re-authorizes with the
  contacts scope, CardDAV opts in locally. Behind it, a
  provider-neutral write service creates, updates, and deletes
  contacts through Google People or CardDAV with etag/If-Match
  conflict preconditions; CardDAV updates merge into the stored vCard
  so unknown fields survive, and Google updates are masked to the
  fields Brev owns. The contact editor UI lands in the next slice.
- Contact editor (ADR-0072): on sources with Editing enabled, the
  Contacts surface gains a New Contact button and per-contact Edit and
  Delete actions. The editor covers names, nickname, organization and
  title, labeled emails/phones/addresses, group membership (Google
  contact groups as toggles, CardDAV categories as text), the target
  address book (moving a CardDAV contact between books is supported),
  and notes. Delete asks for confirmation and names the provider
  impact; unknown provider fields are preserved on every edit.
- Contact photos, dates, and URLs (ADR-0072, #9): the editor can set,
  replace, or remove a contact photo on both platforms — CardDAV
  encodes it inside the vCard, Google uploads through the dedicated
  contact-photo endpoints — and edits labeled dates (birthday,
  anniversary, custom; year optional) and URLs through both writers.
  The detail pane shows them all, and synced provider values survive
  edits they are not part of.
- Review-first duplicate suggestions (ADR-0072, #9): the contact
  detail pane lists Possible Duplicates — contacts sharing an email,
  phone, or name — with a Review action that opens the candidate.
  Suggestions never merge or modify any record.
- Create Event from Message (ADR-0072, #10): the message action now
  opens the shared calendar editor — subject, attendees, received
  timestamp, and a Brev deep link pre-filled — with the writable
  calendar picker when the session has an editable calendar source.
  Sessions without one keep the previous Apple Calendar sheet.
- Contact actions from mail (ADR-0072, #10): the sender panel can open
  the shared contact card for a known sender — with Edit and Delete on
  writable sources — or add an unknown sender through the shared
  contact editor. Compose autocomplete now searches every synced
  contacts source and labels each suggestion with its source.
- Invite RSVP reconciliation (ADR-0072, #10): answering a calendar
  invite now also updates the matching synced event's attendee state
  on writable calendars. The confirmation states the mail result and
  the calendar result separately — reply-only, read-only, unmatched,
  and failed updates are each called out.
- Event and contact deep links (ADR-0072, #10): brev://event and
  brev://contact links reopen the synced item in the Calendar or
  Contacts surface on macOS and iOS — Copy Link on each detail pane,
  Open in Calendar on synced invites, Open in Contacts on the sender
  contact card. A link whose record left the cache fails safe with an
  inline notice instead of landing on an unrelated item.
- Participant contact actions (ADR-0072, #10): recipient chips in the
  message reader open the shared contact card — or the shared editor
  pre-filled when the participant is not in any synced contacts
  source — with the same provenance and capability gating as the
  sender panel.
- Google Meet conferences (ADR-0072, #13): synced conferences render
  in the event detail with name, status, a join button, and tappable
  dial-in numbers. On a Google target the editor offers "Add Google
  Meet video call," which requests a new conference on save and keeps
  the pending state until Google fills in the entry points; edits and
  moves never lose an existing conference, and CalDAV events carry
  synced conferences through CONFERENCE properties.
- Conversation metadata foundation: source-owned members, explicit cached coverage,
  conservative RFC reply-link resolution and indexed Gmail cached-thread lookup.
  This prepares cross-folder reading; reader integration and related-mail loading
  are still pending. Gmail's cache migration preserves existing mail and scheduled
  drafts. The IMAP cache also indexes existing reply identifiers across folders,
  with explicit partial coverage when traversal reaches its bounds.
- Cross-folder conversations: the reader now shows related messages from other
  folders (including Sent and Archive) using cached metadata, with an explicit
  "Load related mail" action that asks the provider for related headers across
  all eligible folders in the account. A per-mailbox "Automatically load related
  mail" preference in Settings › Folder Sync can enable the same metadata-only
  lookup on conversation open; it defaults off, fetches no bodies or
  attachments, and never marks mail read.
- Optional background mail on macOS: keep checking mail with no window open,
  see status in the menu bar, and open Brev at login (Settings ›
  Notifications; off by default).
- Back up and restore Brev settings and account setup from Settings ›
  Import / Export, on macOS and iOS. Backups never include passwords or
  tokens; restored accounts ask you to sign in. Backups can now include
  local folders as `mail/*.mbox` payloads (on by default when local
  folders exist).
- Durable local folders ("On My Mac" / "On My iPhone") keep mail on this
  device outside every cache — nothing is evicted, uploaded, or removed
  until you delete a folder. On macOS and iOS, create folders from the
  sidebar and use Copy/Move to Local Folder on any message. Local folders
  are searchable and browsable like any account. MBOX/Maildir import into
  a local folder remains macOS-only for now.
- Optional attachment-content indexing per account (Settings › Folder Sync ›
  "Search inside attachments"): Brev extracts text locally from attachments
  already cached on this device — nothing is downloaded for indexing — so
  message search can match attachment text and label the hit with "Found in
  <name>". Turning the toggle off deletes the account's attachment index;
  Mail Storage shows its size with Rebuild/Remove actions.
- Brev Nightly: a separate pre-release app (`Brev Nightly.app`,
  `eu.brevmail.brev.nightly`) with its own app icon, preferences, and
  Sparkle feed. Update feeds are now hosted on GitHub Pages with DMGs on
  GitHub Releases; Settings › Updates shows the installed release ring and
  links to the other ring's download.

### Changed

- Privacy & Security and Calendar & Contacts now lead with the controls
  people change: the S/MIME key-material list, draft editor, and destructive
  actions sit behind "Manage key material", the import/export toggles behind
  "Advanced", and the calendar, contact, and task capability lists behind
  "Capabilities and roadmap". Settings search still reaches every relocated
  control and opens its disclosure; persisted values are unchanged.
- The Calendar, Contacts, and Tasks status in the README now matches shipped
  scope: browsing and authoring on connected Google and DAV sources, with
  scoped calendar/contact results inside mail search still roadmap.

- Folder rows in the mailbox sidebar align flush under the section headers
  (a narrower depth indent on both platforms), and a new Settings →
  Mailbox View → Folders → "Sidebar icons" toggle hides the leading
  icons for a denser, text-only rail.
- Settings section rows align flush under their group headers on macOS and
  honor the same "Sidebar icons" toggle on both platforms; on iOS,
  section rows are tappable again (a competing gesture that suppressed
  navigation was dropped).
- The AI sidebar's sender scope chip shows the address's local part
  (e.g. `marte.solheim`) instead of a truncated full address; the
  complete address stays on the accessibility label. Disabled scope
  chips now explain what unlocks them, and Command-Return sends the
  chat question (Return still inserts a newline).
- Desktop sidebar uses compact account headings, aligned top-level folders,
  regular-weight labels, quieter counts and a single rounded selection fill.
  A compact scope menu sits above All Inboxes on Mac and in the navigation
  bar on iPhone; custom profiles keep their names. Smart Views uses a quiet
  section heading with one menu for create/manage actions.
- Reader headers group secondary conversation controls into one menu, with
  larger message controls on iOS. Message bodies follow iOS Dynamic Type,
  and built-in themes use more legible secondary text colors.
- Mail toolbars emphasize the primary actions. Desktop columns start with a
  narrower sidebar and wider message list, while narrow rows keep sender and
  date readable. The iPhone inbox shows account context and groups its status
  with Compose at the bottom.
- Compose puts attachments and Send first, shows the compose mode on iPhone,
  and groups formatting and delivery options in secondary menus. Account
  settings show the fetch-interval explanation once.

- The Beta update channel is retired in favour of the Stable/Nightly
  release rings (ADR-0080). The Stable/Beta picker is gone — the ring is
  fixed per build — and update checks moved from `updates.brevmail.eu` to
  `henrikogaard.github.io` / `github.com`.
- Signed releases are now automated: pushing a `vX.Y.Z` tag builds, signs,
  notarizes, and publishes a Stable release, and a Nightly build ships from
  `main` each night (00:30 UTC) when main has moved (ADR-0080).

- Mail import now defaults to a new local folder named after the imported
  file; provider folder destinations remain available in the destination step.
- Related-mail auto-loading is now set per mailbox under Settings › Folder Sync;
  Smart Views has its own sidebar icon.
- Performance: message lists and unified inbox no longer rescan every header
  per render pass (blocked senders, follow-ups, snooze/done state, last-week
  counts, and search chips are indexed once per change); expanding a long
  thread shares a bounded pool of renderers and fetches instead of one
  WebKit view and parallel fetch per card; Gmail refresh diffs lightweight
  message summaries instead of decoding the whole table twice; local search
  skips redundant index joins and rewrites; and launch does less blocking
  work (local search index opens on first use, the key-material migration
  runs once, and several settings payloads decode once instead of per
  evaluation).
- Automatic mail fetching now backs off after consecutive failures instead
  of polling a stuck account at full rate.
- Cross-platform consistency: the iOS reader now exposes the same
  capability-gated action menu as the message list (Reply All, Mark
  Read/Unread, Move To, Snooze, Done, Block Sender, Print, Export PDF),
  thread cards offer the same menu per message, and iPad can open a
  detached reader window from list context menus. Sheets no longer carry
  macOS minimum sizes on iOS, icon buttons meet the 44 pt touch target,
  iPad hardware keyboards get ⌘⌥Z mail undo without replacing native text Undo/Redo, action labels share one
  canonical wording, and shared `BrevIconButton`/quiet-surface/chip
  components replace hand-rolled copies.

### Fixed

- Keep the Create Folder field visible in short folder destination sheets.
- Preserve supplied plain-text paragraphs while attributed HTML import is pending
  or fails.
- Stop the iPhone conversation reader from repeatedly invalidating its command
  environment and remaining stuck at Loading message; a cancelled body-load
  permit waiter no longer suspends forever, and the load timeout now also
  bounds the permit queue wait.
- Keep compose recipient fields within the available width and allow the form
  to scroll at accessibility text sizes while Close, Send and More stay visible.
- Simplify the desktop compose toolbar by grouping duplicate secondary actions
  in its menu and giving Send a visible label.

- Keep the iPhone conversation account address secondary at accessibility text
  sizes and label the compact message-loading indicator.

- Align iOS account headers with top-level mailbox folders; keep disclosure
  arrows at the trailing edge and indentation only for nested folders.

- iOS compose overflow retains registered plug-in contributions, and opening
  a unified-inbox message in another window preserves the original selection.

- Keep Offline runs in detached readers without opening extra mailbox windows; busy readers disable Reply and Forward.

- Cancelling permanent Delete preserves the conversation; confirmed deletion retains its source and folder.

- iPad shortcut help no longer advertises the macOS-only Settings shortcut.

- Detached-reader controls and thread-summary Retry use 44-point touch targets on iOS.

- Reader actions reserve space for snooze/delete/block confirmations and reject Block Sender while the mailbox is busy.

- macOS detached readers stay open when their mailbox cannot accept an action or present another dialog.

- Offline detached readers resolve exact cached folder membership even when the folder catalog is unavailable.

- Cancelling Block Sender preserves the current conversation; folder activation waits for confirmation.

- Reader presentation actions preserve the current conversation and remain available during transient folder-load errors.

- Detached readers preserve their originating folder, including Gmail labels; cross-folder actions activate the correct mutation context.

- Native Gmail detached readers look up cached messages by ID without decoding whole folders.

- iPad detached reader commands reach their mailbox even when Settings is open in another scene.

- Unified Inbox reader navigation applies the same category, mailbox and saved
  search filters as the list when reconciling Snooze, Done and Undo.

- Detached readers can resolve native Gmail headers through the cache-only
  backend contract. Removed accounts no longer fall back to another account.
- iPhone template, signature and local-rule rows keep their text and primary controls
  visible, with reorder and Delete actions in an accessible overflow menu.

- TestFlight/App Store Release builds now ignore demo-mailbox requests even if
  a future app integration accidentally injects one; CI compiles and tests this
  path under Release optimization.
- iOS: the account-restore error alert now also appears when every account
  fails to restore, and its "Open Settings" action is reachable from the
  login screen, so accounts no longer vanish silently behind the login page.
- iOS: notifications that offer a quick reply now also show the rich
  sender/subject/snippet preview.
- iOS: sharing very large text into Brev now explains that the text was left
  out (with any links and attachments still included) instead of silently
  failing to open the app.
- iOS: the app's privacy manifest now declares its UserDefaults required-reason
  API usage, preventing App Store Connect ITMS-91053 warnings.

- Nightly release archives now receive the configured Google OAuth values, so
  scheduled and manually dispatched builds can pass the archive preflight.

- Nightly release planning now scopes its GitHub Actions Build lookup
  explicitly, allowing the no-checkout gate to run on scheduled builds.

- Gmail search now publishes results page by page without the former 5,000-result
  cap. Cached-only searches work disconnected and respect secondary labels.
  Auto search previews one bounded cache page before contacting Gmail, while
  offline fallback walks all cache pages.
- Gmail custom-label filters use stable IDs, negative read/star/attachment filters
  are preserved, and All Mail excludes Spam/Trash consistently. Cancellation,
  retired-account responses, repeated cursors and later-page errors cannot report
  successful completion; authentication and retry errors retain their types.

- IMAP search shows cached matches and server pages as they arrive in folder and
  unified lists. A shared compact status row identifies cached-only coverage,
  incomplete results and Retry. Open messages stay selected while paging.
- Repeated searches reject stale progress and completion callbacks. Late mailbox
  failures preserve already loaded rows. Attachment-presence and absence searches
  both disclose possible message-data downloads while fetching.
- Faster folder and list performance: header-cache writes are coalesced instead
  of rewriting a folder's JSON on every page load or flag update, "load more"
  merges append without re-sorting the whole folder, CONDSTORE flag deltas only
  re-index the messages that changed, all-folders local search issues one
  scoped index query instead of one per folder, and list/thread projections are
  reused across unrelated redraws instead of being re-derived.

- IMAP searches use server pages to return matches beyond the previous
  50-result display limit. Ordinary searches follow server pages without
  downloading message bodies, and cached matches no longer hide older online
  results. Cache-only search remains local and returns all cached matches.
- Search rejects canceled responses, repeated cursors, and interrupted later
  pages instead of reporting incomplete server results as success. Legacy
  nonpaged ordinary adapters report when their bounded limit prevents completion.

- IMAP scheduled messages now offer Outbox time changes, cancellation, and
  reviewed retry. Interrupted or uncertain delivery and unavailable local drafts
  remain visible for review. Reconnect respects backoff, and automatic retries
  stop after ten failures. Active delivery blocks edits only to that message.
- Account teardown drains local schedule edits and rejects stale delivery cleanup,
  preserving replacement drafts. Scheduling reports a failed local staging write
  instead of claiming the message was queued.

- Gmail Send Later stores submitted content and delivery intent durably. Outbox
  shows waiting, delivering and review states, with time changes, cancellation
  and an explicit reviewed retry. Interrupted delivery is not retried silently.
- Outbox counts update for the selected account without reloading message bodies.
  Unsupported signing/encryption requests are rejected instead of sent as plaintext.

- Gmail draft and attachment staging survives app restarts in the local SQLite
  store. Cache refreshes preserve unsent compose content, account removal clears
  it, and local storage failures no longer turn confirmed sends into failed sends.

- Folder exports include every page and preserve original message bodies and
  attachments. Shared progress and cancellation controls identify the mailbox
  being exported; failed or canceled work leaves existing output intact.
- Settings offers an independent export mailbox selector, and EML exports create
  a new folder without overwriting previous files. Export privacy copy now
  explains when original messages are downloaded.

- Save As writes the original MIME bytes for a message, preserving non-UTF8
  content and attachments. It is offered only by backends with byte-preserving
  export support.

- IMAP and Gmail original-message retrieval preserves MIME encodings and
  attachment bytes through the source cache. Byte-preserving reads refresh
  older text-only entries and support cached source access while offline.

- Undo reopens the restored message with its current provider ID, including older
  mail outside the first refreshed page. It preserves a different folder or
  message selected while the reversal was running.

- Mail Undo covers toolbar, row and bulk flag/move/trash actions using provider
  destination identities. IMAP validates mailbox generations before reversing
  moves; Gmail preserves unrelated labels. Native macOS Undo keeps text editing
  separate, and account retirement invalidates pending Undo.
- Partial bulk moves retain Undo for confirmed folder operations and restore only
  failed rows. Moving to the current folder leaves the list unchanged.
- MBOX escaping preserves non-UTF8 message bytes while quoting separator lines.

- Failed mail Undo actions now show an error with Retry Undo instead of silently
  discarding the failure. Reversals run once at a time and refresh mail on success.

- Selecting an unflagged reply inside a filtered conversation keeps the reader
  open with that reply and the conversation context.
- Smart Views share a compact condition editor in Mail and Settings, with
  all/any matching, text comparisons, dates, status, mailbox, and folder rules.
  Existing saved filters retain their scope when edited.
- Smart Views settings can hide the entire sidebar section, show or hide each
  built-in/custom view, and reorder them together without deleting definitions.
- Saved message views search cached folders across the active profile, with
  explicit Sent/Trash inclusion and duplicate handling for label providers.
  They use all cached IMAP headers rather than the ordinary search-result cap,
  and preserve complete Gmail label membership for positive/negative folder rules.

- Profiles now sit above independently collapsible mailbox groups. Multiple
  inbox/folder trees can stay open together, and expansion choices are saved
  locally across profile changes and relaunches.
- Mailbox headers are compact single lines, with addresses available on hover
  and unread counts on collapsed groups. All Inboxes uses the active profile.
- Folder rows use source-scoped identities so identical provider folder IDs
  remain distinct when several mailboxes are expanded together.

- Mail split gaps and the AI Sidebar resize gutter now paint themed backdrops,
  preventing bright window backing from showing as thick white dividers.
- AI Sidebar resizing uses stable pointer coordinates, responds immediately
  when reversing from a width limit, and commits the final release position.
- Settings groups Accounts with Appearance under App. Advanced and Extensions
  use the same section headings and flat row alignment as the other groups.

- Settings follows the selected mailbox with an explicit source selector in
  Folder Sync. New retention overrides are isolated by account, mailbox, and
  folder; legacy preferences remain available until overridden.
- Folder Sync uses compact hierarchical rows, a folder filter, and labeled
  retention and visibility controls. Settings navigation shares Mail's
  selection palette, with clearer account and mailbox defaults.
- Settings search finds control names and opens the matching location.
  Appearance includes a sample-mail preview and expandable window details;
  Mailbox View separates reading, list, folder, and sender-image preferences.

- Default Mono Light and Mono Dark metadata now meets 4.5:1 contrast across
  normal, hover, and selected surfaces. Mail rows use opaque selection fills
  with separate indicators; custom accents no longer wash out selected text.
- New macOS windows prefer a 1440x820 layout and a 420-point message list.
  Conversations use a bounded 840-point reading column, tighter headers, and
  a message display menu. Dark reading canvases match the app background.
- Split the root view's modifier chain to avoid hosted-compiler type-check
  timeouts while preserving its lifecycle and presentation behavior.

- Reading a message keeps Unified Inbox, smart views, and saved searches open.
  Late list/page responses no longer replace a different profile or search.
- Bulk actions retain successful account changes when another account fails;
  failed messages remain selected with partial-success feedback.
- Profiles retain unavailable mailbox memberships and their active selection.
  Account restoration updates the workspace without resetting navigation.
- Pins are now scoped to account, mailbox, and message. Profile loads never
  prune pins elsewhere. Legacy unscoped records are retained; an in-app notice
  explains that older messages must be pinned again to assign their mailbox.
- Gmail lists cached headers before reconciliation and bounds missing-message
  requests to four at a time. Unified Inbox publishes healthy sources as they
  finish, keeps cached content readable during refresh, and debounces searches.

- The inbox category bar now floats over the message list instead of
  sitting above it, so rows scroll beneath it and fade out behind its
  translucent chrome — restoring the "list hides behind the blur"
  reading at the top of the list on accounts with Gmail categories.

- The message list's scroll-edge blur now sits on the list's own scroll
  viewport instead of the pane top, so rows fade out where they actually
  clip — below the inbox category, bulk-action, and search bars when
  those are shown. On accounts without those bars the band keeps its
  previous position under the toolbar.

- Gmail accounts on the native Gmail API adapter no longer open messages
  as an empty body showing only the list snippet. Label sync stores
  metadata-format messages (headers without body parts), and the body
  read wrongly treated any stored payload as complete; it now performs
  a full-format fetch whenever the stored payload yields no content.

- Opening a message no longer poisons the shared IMAP session. Cancelling
  an in-flight background read (which every message open does) tore down
  the connection while leaving it marked authenticated, so the next body
  fetch ran on a dead socket and the reader silently kept the list
  snippet. The cancellation teardown now invalidates the session so the
  next operation reconnects and logs in again. The structured-body
  fallback path also logs the error it previously swallowed (subsystem
  `eu.brevmail.brev`, category `IMAPBodyFetch`).
- The reader now shows a visible "Showing a preview only" notice with a
  retry action when the full message body fails to download; previously
  the failure was silent and the cached snippet looked like the whole
  message. The underlying error is logged to the `eu.brevmail.brev`
  subsystem (category `MessageBodyLoad`).
- macOS reader and message-list panes no longer lose their translucent
  look when SwiftUI rebuilds split-view chrome after the last layout
  pass: the transparency repair now verifies its own settled pass and
  re-arms while it keeps finding restored opaque fills. The scroll-edge
  blur band also retries briefly while the material's layer tree is
  still building, and logs (subsystem `eu.brevmail.brev`, category
  `ScrollEdgeBlur`) if it has to disable itself.
- Mail import on macOS: the file picker accepts choosing a Maildir
  folder again. The content-type filter was disabling directory
  selection, making the advertised Maildir import unreachable;
  non-Maildir folders are still rejected by the importer itself.
- Opening a `mailto:` link and a `brev://` deep link in the same open
  event no longer drops the deep link; both are handed to the app
  instead of only the last matching URL.

- Reader and conversation-card actions execute in one owning window. Detached
  sheet actions return to a visible mailbox window; iPad handoffs execute once
  and do not replay when restoring a window. Snooze, Done, and undo keep folder
  and unified-inbox reader navigation aligned with visible messages.
- Thread-card PDF export errors use localized package strings on both platforms.
  The detached reader overflow icon follows the theme text color.

- iPhone mailboxes: keep search at one-row height, use larger sender and subject
  text with previews and two-line subjects, label Mailboxes/Inbox navigation,
  move Compose to the bottom toolbar, and remove duplicate Settings controls.
  Folder rows no longer reserve an empty desktop disclosure column; nested
  folders retain indentation and a separate expand/collapse target.

## [0.1.0] - 2026-08-28

### Added

- Initial public source baseline for the native macOS and iOS apps.
- Native Gmail API support for Gmail and Google Workspace accounts.
- Standards-based IMAP/SMTP support for other mail providers.
- Local-first mail storage, search, compose, settings, and privacy controls.

[Unreleased]: https://github.com/henrikogaard/brev/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/henrikogaard/brev/releases/tag/v0.1.0
