# Mail Sync, Storage & Offline Engine

> Consolidates former ADRs `0022`, `0029`, `0030`, `0034`, `0043`, `0050`, `0052`, `0074`, `0076`, `0077`, `0087`, and `0090`.

## Goals

Brev is a **local-first, cache-first** mail client. Launching the app, switching folders, reading cached mail, and queuing mutations work immediately from local storage without waiting on remote IMAP or Gmail round-trips.

## Storage Architecture

- **IMAP SQLite header & page store:** `SQLiteSyncStore` is the canonical store for IMAP folder metadata, transactional page windows, UIDVALIDITY state, and message headers. Whole-folder JSON header caches are retired (no dual-cache drift).
- **Structured body & raw source caches:** Parsed `MessageBody` records (`FileIMAPMessageBodyCache`) and raw RFC 822 sources (`FileIMAPMessageSourceCache`) live separately under account-scoped Application Support directories with bounded byte budgets. `CachedMessageBodyProviding.cachedBody(for:sourceID:)` checks parsed bodies first and falls back to parsing cached raw MIME locally without triggering network fetches.
- **Legacy migration & quarantine:** Unverified pre-marker legacy JSON rows are quarantined locally—retained on disk, hidden from normal browsing and search until confirmed by the server—and failed or future-schema stores are never silently wiped.
- **Gmail local store:** `GmailAPIBackend` maintains an account-scoped SQLite store for labels, messages, threads, history cursors, and separate durable compose staging tables (surviving cache clears; cascade-deleted on account removal).
- **Durable local mail folders (`LocalMailBackend`):** User-created "On My Mac" / local archive folders store durable RFC 822 mail outside evictable provider caches, with MBOX/Maildir import and full-folder export.

## Sync & Session Lifecycle

Gmail treats a bounded resync of an existing mailbox as a partial update. Keep older unlisted rows until a complete listing or explicit removal. Remove a confirmed missing message and its stored parts atomically. A mixed selection moves only messages outside Trash. A selection entirely in Trash requires another membership check before each permanent delete. Only the reversible move can enter the offline queue.

IMAP folder roles come from the server's special-use flags. Without flags, a top-level folder can match a Trash or Junk name in English, Norwegian, Swedish, Danish or German. Only one folder that can hold mail gets the Trash role, and only one gets the Junk role. A flagged folder comes first, then an English name, then the first translated name in the server's list. An account without a Trash role deletes permanently, so the delete confirmation says so.

1. **Cache-first session restore:** On launch, accounts mount their cached folder tree and first header pages immediately before IMAP authentication or remote `LIST`/`SELECT` completes.
2. **Incremental sync & push:** IMAP uses `UIDVALIDITY`, `CONDSTORE`/`QRESYNC` where advertised, bounded page fetches, `IMAP IDLE` on active folders, and configurable polling intervals. Gmail uses `history.list` delta sync with full-sync fallback on expired history IDs. Each pass compares the changed message IDs before and after the store commit. A removed label can also change other local members, so that pass compares the full snapshot. Only the connection that began a pass may publish it.
3. **Offline retention & Keep Offline:** Bounded per-account retention evicts stale cached bodies while honoring explicit per-message "Keep Offline" pins. Gmail applies the folder policies for a source together, evicting each eligible message once even when it has several labels. Sync progress events report folder/backfill counts cleanly to the UI.
4. **Offline mutation queue (`PendingMutation`):** Read/unread, flag, archive, move, delete, junk, and send operations persist locally and replay in order on reconnect, surfacing unrecoverable conflicts clearly in the Outbox / status banner instead of silently dropping changes.
   Gmail allows one replay at a time per backend. A rejected operation stays queued until its conflict record is durable. Transient failures keep the remaining operations in order.
   New IMAP send entries carry a local draft ID and a SHA-256 digest of the submitted draft. A mismatch or a legacy ID-only entry surfaces a conflict on replay and leaves the draft available for review. The queue contains no recipient list, message body or attachment bytes. A failed SMTP attempt can stage a retry only if the stored draft still matches its pre-send snapshot.
   SMTP receipts use the same digest to distinguish edits even when a local save reuses the UID. Earlier ID-only receipts still suppress duplicate delivery. After acceptance, cleanup checks the draft and its aliases again. A concurrent save produces a cleanup warning and keeps the newer draft available.
   Re-authenticating an existing IMAP account (new password or OAuth token) keeps its folder, header, unimported legacy JSON, source and body caches, staged drafts, queue and conflicts; the restored backend replays the queue, and the throwaway validation backend never does. Only a changed incoming host, port or login clears them, because cached UIDs and queued changes belong to the previous mailbox. TLS mode, authentication method and SMTP settings do not count.
   Removing an account or signing out deletes its local drafts and queue. Both dialogs first say how many drafts and mail changes exist only on this device (`MailBackend.unsyncedChangeCount()`) and how many calendar, contact and task changes are unsynced. An account that is not running cannot be counted, so the dialog warns instead. Gmail counts drafts with text that Gmail lacks, scheduled messages and queued changes. A draft that is also scheduled counts once. JMAP counts drafts whose newest text is not on the server, except those moved to Trash. Each of them can be opened from Drafts. They are held in memory only, so they are also lost when Brev quits.
   Apart from the changed IMAP mailbox above, only that choice, for that account, deletes an account's local data. `AppSession.signOut(account:)` and `removeAccount(_:)` are the only ways in, and only the Settings dialogs call them. A backend's `accountDisconnected` event signs nobody out, because a new sign-in also disconnects the old backend. An expired sign-in at launch keeps the account of every provider, with its drafts, snoozes and settings, and offers a new sign-in. That offer belongs to one account ID and disappears when the account is removed, signed out or signed in again. Before a new sign-in replaces the backend, the new one takes over drafts and files that only the old one holds in memory (`StagedDraftAdopting`, used by JMAP).
   If SMTP confirmation is lost during replay, mark the queued mutation as held before persisting the warning. Keep the queue entry until the conflict store accepts it. Settings reads back the stored warnings after an action. Dismissing a warning leaves the draft intact. Retry verifies the original revision again.
   An IMAP copy is not repeatable. If the connection fails after COPY is sent, the outcome is unknown: Brev tells the user to check the destination, refreshes it and never queues the copy. A replayed copy is held for review instead, also if the app quits while it runs. A copy from several folders records each finished folder, so the queue and later replays hold only the rest.
5. **Scheduled sends** run while Brev is open and connected. For IMAP the account’s schedule stores the local draft ID, revision digest and delivery time. The staged draft supplies the content. Scheduling fails with the ID of a missing file unless every attachment is stored on this device, because the message can leave after a relaunch. Compose then adds the file again or tells the user. A message that was scheduled offline is held for review if a file is gone when the queue is replayed. Changing the time preserves the digest. A missing or different revision, an interrupted delivery or an uncertain outcome requires review. Canceling an obsolete schedule leaves any replacement draft alone.
   Schedules from 0.3.0 have no revision digest. Brev never sends them. Outbox marks them for review at once, and canceling one returns the text to Drafts. When Outbox holds scheduled messages that need review, the mail window shows a notice with the count and a link to Outbox. Closing it or opening Outbox hides it until another message is held. The acknowledgement is stored as digests in the app's preferences.
   Gmail requires a final response with a nonblank message ID before removing the draft. A pending or unreadable success response leaves delivery uncertain and stops automatic retries. After a scheduled send, compare the submitted draft with the current staged record, including the exact subject and HTML bytes but ignoring the schedule time. Leave newer edits and their files in place. If the network fails before Brev has passed a scheduled message to Gmail, Brev tries again later. After that point, an unknown outcome waits for review.

## Threading & Complete Conversations

- **Client-side IMAP threading:** Derives `threadID` deterministically from `Message-ID`, `In-Reply-To`, `References`, and normalized subject fallback for servers without `THREAD` extension support.
- **Source-owned complete conversations:** Conversations belong to one `(account, source)` and resolve members across Inbox, Sent, and Archive using local reply-identifier indexes (`Message-ID` / `In-Reply-To` / `References`) for IMAP and native thread IDs for Gmail, with optional user-triggered or per-account remote header discovery (`Load related mail`).

## Workflow State Model

Workflow state (snoozes, done markers, no-reply follow-up reminders, pins, VIPs, local tags) uses an explicit three-tier model:

- **Provider-backed:** Synced natively when the backend supports it (e.g., Gmail labels, IMAP keywords).
- **Local:** Stored locally per account and optionally synced across the user's own devices via opt-in iCloud Key-Value preference sync.
- **Unsupported:** Hidden cleanly when neither provider nor local storage applies.

## Settings & Account Backup (`.brevbackup`)

- Versioned JSON backup format with schema validation, pre-import preview, and explicit merge vs. replace modes.
- **Security boundary:** Passwords, OAuth tokens, AI API keys, and device-local security consents (sign-in code detection, local MCP Agent access) are **excluded** from portable backups so restoring a backup on another Mac never silently transfers credentials or broadens access.
