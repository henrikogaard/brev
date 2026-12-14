# Search, Inbox Organization & Conversations

> Consolidates former ADRs `0020`, `0035`, `0041`, `0044`, `0060`, and `0078`.

## Conversation View

- Unified Inbox tracks a page cursor per source, inbox and backend instance. Refresh checks the page boundary before dropping displaced rows. A failed source keeps its loaded window, while a disconnected source loses it. Scene-local changes update retained rows by source and message ID.
- The visible snapshot indexes keyboard targets in order, rebuilding the index when thread expansion or the snapshot changes. Multi-message actions group by source and folder and reuse those groups for Undo.

- Threads group related messages into a stacked conversation in the reading pane (`ThreadConversationView`), auto-expanding unread/newest messages and collapsing read history with clear count indicators.
- Collapsed conversations in the message list preserve logical selection when an older child message is selected and restore child highlight cleanly on re-expansion.
- When a child is selected explicitly, Reply and Quick Reply use that message’s sender and quotation source. A conversation opened as a whole defaults to the latest replyable message. Unsent replies stay with their original message, mailbox and recipients across new arrivals and display changes.
- The unfolded workspace measures the hinge in the window safe area so the keyboard cannot collapse the split. Both navigation stacks remain mounted during editing. When folded, only the stack containing the active editor is interactive and exposed to accessibility.
- HTML bodies render through the shared sandboxed `WKWebView` pipeline with consistent typography, centered reading measure, attachment cards, and inline reply dock.
- On Mac, conversation chevrons toggle inline replies independently of date sections. The first of multiple date headings toggles all sections. Collapsing a date section removes hidden rows from bulk selection. Folder rows read counts from the same thread buckets used for expansion. Changing only date disclosure reuses those buckets and the sorted headers, then updates visible selection targets.
- The folder list can reuse ordering, grouping and date sections when only snippets change. A changed sort or filter, an active category, ambiguous message IDs or other header changes require a fresh projection. A failed refresh keeps the loaded rows and selection for the same mailbox.
- Today reads the cached Inbox and Sent folders together for each account. An account contributes only after both reads finish, so a missing Sent result cannot make a conversation appear unanswered. The digest marks incomplete results and offers a retry after loading.

## Inbox Classification & Subscriptions

- **Two-way People / Updates split:** The inbox separates mail from real people (**People**) from receipts, notifications, and newsletters (**Updates**), plus an **All** tab with live unread/total counts.
- **Deterministic local classification:** Uses local signals (`List-Unsubscribe`, `Precedence: bulk`, no-reply addresses, transactional patterns, and reply history) with remembered per-sender overrides ("Move sender to People / Updates"). For Gmail accounts, Gmail's cached `CATEGORY_SOCIAL`, `CATEGORY_PROMOTIONS`, `CATEGORY_UPDATES` and `CATEGORY_FORUMS` labels place mail in Updates (and in the matching inbox category) right after the user's override. Gmail has no Transactions tab and files receipts under Updates, so for `CATEGORY_UPDATES` Brev's transaction check runs first. Gmail Primary adds no signal and falls through to Brev's own rules.
- **Updates sender bundling:** Multiple messages from the same automated sender fold into an expandable sender bundle with one-click undoable Archive.
- **Subscriptions view:** Metadata reads are batched by source and shared across folder memberships. The file-backed IMAP adapter checks candidate IDs in a single traversal of each relevant account cache directory. The dedicated sidebar mailbox is built locally from cached `List-Unsubscribe` headers (`CachedListUnsubscribeProviding`), showing one row per newsletter sender with message count, last received date, undoable **Archive all**, and explicitly confirmed **Unsubscribe** (RFC 8058 One-Click POST, browser URL, or `mailto:` draft—never triggered automatically).

## Plain-Language Search & Query Chips

- **Cross-account by default:** Searching from a multi-account workspace searches across all visible accounts by default, with an explicit scope switcher (All accounts / Current account / This folder) and field filter (All / From / Subject) preserved across scope changes.
- **Bilingual query chips (`en` and `nb`):** Natural-language phrases (sender names, unread/flagged, date ranges, folder phrases like `in Sent` / `i Sendt`, and file filters like `pdf`) parse into removable visual chips.
- **Progressive execution:** Local cache results appear immediately (250 ms debounce) followed by server pages from IMAP/Gmail without disturbing the open reader; status chrome surfaces cached vs. server coverage and partial errors clearly.
- **Saved searches (Smart Views):** User-defined all/any rule combinations over sender, recipients, subject, date, status, attachment type, mailbox, and folder, runnable from the sidebar.

## Attachment Search & Background Indexing (Relaxed from Former ADRs `0041`/`0060`)

- **Metadata & content indexing:** `All Attachments` and PDF/attachment search combine cached attachment metadata (`CachedAttachmentMessage`) with local SQLite FTS indexing of downloaded attachment text (`BrevSyncEngine`).
- The attachment browser collects metadata from up to 32 cached messages at a time, discarding the body after extracting attachment descriptors. Content matches are keyed by both source and message ID. A folder-local ID may be identical in two accounts.
- **Explicit server fetch:** Users can trigger on-demand server attachment fetches when searching beyond the local cache, with stale-request cancellation if the query changes mid-flight.
- **Background recent-mail indexing:** Opt-in **"Index recent mail & attachments in background"** (`BackgroundIndexingSettings`, strictly off by default, device-local and excluded from iCloud preference sync) in **Settings → Sync & Storage → Mail Storage**. When enabled, `BackgroundRecentIndexingCoordinator` politely backfills missing recent message bodies (30 / 90 / 365-day window, newest first, excluding Trash and Spam, never altering read flags) and optionally extracts text from eligible non-inline attachments up to 10 MiB (PDF, plain text, RTF, HTML) into the local SQLite FTS index (`LocalAttachmentTextIndexing`), automatically pausing on cellular/constrained networks or Low Power Mode when **Wi-Fi & power friendly** is enabled and cancelling cleanly on opt-out or account removal.
- **Cache-only Attachment Q&A & Offline Hybrid Semantic Search:** `LocalAttachmentTextIndexing` exposes bounded, cache-only read queries (`indexedAttachmentTexts`, `searchIndexedAttachments`) backed by `SQLiteSyncStore`'s `attachment_search` table so Mailbox Assistant and local MCP `read_attachment_text` can answer questions over already-indexed PDFs/documents with filename citations, OTP redaction, and Trash/Spam exclusion without downloading attachments on demand. Offline `LocalSemanticSearchIndex` (`BrevAI`) pairs locally present Apple `NaturalLanguage` sentence embeddings with deterministic English/Norwegian concept vectors and fuses lexical + semantic ranks via Reciprocal Rank Fusion (`LocalHybridSearchRanker`) inside `MailboxToolRuntime.searchMessages` with zero external downloads.
