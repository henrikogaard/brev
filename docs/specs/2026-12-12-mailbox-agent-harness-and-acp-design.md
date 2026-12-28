# Mailbox Agent Harness, Subscription Auth & Local ACP Bridge — Design

- **Date:** 2026-12-12
- **Status:** Approved baseline (decisions 1–3 confirmed; updated with Today Home Briefing & Shared Agent Memory)
- **Branch:** `feat/expand-agent-harness`
- **Related living docs:**
  - `docs/design/ai-and-agents.md`
  - `docs/design/privacy-and-security.md`
  - `docs/design/architecture.md`
  - `docs/design/platform-release-and-qa.md`
- **Related specs:** `docs/specs/2026-07-25-mail-context-column-design.md`

> **Update 2026-12-28:** The bridge described here (`brev-agent-bridge`, its
> LaunchAgent and `acp-bridge.sock` in sections 1, 3, 7 and 9–11) is gone. A
> helper inside the app, `BrevAgentHelper.xpc`, finds and starts AI apps
> instead, and macOS enforces what they can reach. The provider picker in
> section 8.1 became the AI page in Settings. See
> [AI and agents](../design/ai-and-agents.md) for how it works today.

---

## 1. Goal

Make Brev's **Mailbox Chat** and **Assistant** genuinely **proactive**, **cross-aware of Mail, Calendar, and Tasks**, and frictionless to set up across macOS and iOS—while preserving Brev's strict privacy posture and keeping `Brev.app` **App-Sandboxed** on macOS:

1. **Proactive Mail & Calendar Assistant (zero-network local engine + optional on-device AI):** Automatically surface actionable intelligence when the user opens Assistant—**scheduling conflicts**, **duplicate bookings across calendars**, **unanswered invites colliding with busy slots**, **inbox clutter / high-volume senders**, and **threads waiting on replies**—without ever calling a cloud LLM in the background.
2. **Capable built-in agent harness & inbox cleanup (macOS + iOS):** Upgrade Mailbox Chat from single-shot header/snippet RAG + regex commands into a streaming, multi-turn, tool-calling agent that understands active context (*"remove all mails from this sender since it is spam"*), reads full cached threads/calendars/tasks, suggests real free meeting slots, drafts replies, and executes compound cleanup plans (Move to Spam/Trash + Block Sender + Unsubscribe) behind clean inline review cards.
3. **Frictionless provider & subscription setup (macOS + iOS):** Let users connect with what they already pay for—**OpenCode (Go/Zen)**, **OpenRouter (1-click PKCE)**, **ChatGPT (official Sign in with ChatGPT OAuth or local Codex)**, **Anthropic / Mistral / Gemini / OpenAI**, **Ollama / LM Studio**, and **Apple Intelligence**—without hand-typing endpoint URLs and model IDs.
4. **Local ACP & CLI harness support (macOS, App-Sandbox-safe):** Auto-detect and drive installed local harnesses (**OpenCode**, **Mistral Vibe**, **Antigravity ACP**, **Claude Code**, **Codex**, **Gemini CLI**, or any custom ACP agent) via an opt-in, unsandboxed companion bridge (`brev-agent-bridge`) over a user-private `0600` `AF_UNIX` socket—with mailbox access strictly scoped through Brev's existing `LocalMCPBroker` (`brev-mcp`).

---

## 2. SDK Decision: Do We Use a Third-Party AI SDK Today?

**No.** `packages/BrevAI/Package.swift` has **zero external dependencies** (the entire workspace depends only on `Sparkle` in `Tuist/Package.swift`). Today `BrevAI` uses:

- `URLSession` + `Codable` for `OpenAICompatibleBackend` and `ProviderHostedAIBackend`
- Apple's OS-provided `FoundationModels` (`SystemLanguageModel.default`) for `AppleIntelligenceAIBackend`
- Local subprocess invocation (`llama-cli`) for `LocalDownloadedModelAIBackend`

### Recommendation: Stay zero-dependency for HTTP/ACP; adopt Apple's native `FoundationModels` Tool & Streaming APIs

| Option | Pros | Cons | Decision |
| --- | --- | --- | --- |
| **Keep `BrevAI` zero-dependency** (`URLSession.bytes` SSE + `Codable` + native `FoundationModels` `Tool`s + ~350-line ACP JSON-RPC client) | Zero supply-chain/telemetry risk; `SWIFT_STRICT_CONCURRENCY = complete` clean; uniform key redaction, untrusted-mail wrapping, OTP redaction, and cancellation; matches `BrevGmail`, `BrevJMAP`, and `BrevMicrosoftGraph` | ~250–300 LOC per wire protocol (OpenAI Responses/Chat, Anthropic Messages, Gemini) | **Selected** |
| Pull third-party Swift LLM / Agent SDKs (`SwiftOpenAI`, `SwiftAnthropic`, etc.) | Saves ~200 LOC of DTO structs | Fragmented across providers, inconsistent Swift 6 concurrency, extra privacy-audit surface, still doesn't include Brev's mail approval/redaction/ACP bridge semantics | Rejected |

---

## 3. Unified Architecture: One UI & Safety Boundary, Two Interchangeable Engines

Views (`AssistantDestinationView`, `MailboxChatPanel`) stay strictly capability-driven (`AGENTS.md` Rule 3) and talk only to `MailboxChatController` / `AIBackend` capabilities—never switching on concrete backend types.

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  Brev UI (macOS + iOS): AssistantDestinationView / MailboxChatPanel        │
│  • Proactive Briefing Cards (conflicts, duplicate bookings, inbox clutter) │
│  • Streaming markdown + live step trace ("Searching Inbox… Checking cal…") │
│  • Grounded clickable citations + inline Draft / Cleanup / Action cards    │
│  • Quick provider/model switcher + honest destination badge                │
└──────────────────────────┬────────────────────────────┬────────────────────┘
                           │ (zero-network local)       │ (user-invoked chat)
              ┌────────────▼──────────────┐  ┌──────────▼──────────────┐
              │ ProactiveAssistantEngine  │  │ MailboxChatController   │
              │ • CalendarConflictAnalyzer│  │ (transcript + active    │
              │ • MailClutterAnalyzer     │  │  selection + approvals) │
              │ • InviteConflictMatcher   │  └────┬──────────────┬─────┘
              │ • Optional on-device AI   │       │              │
              │   (zero-network only)     │       │              │
              └────────────┬──────────────┘       │              │
                           │        ┌─────────────▼──┐     ┌─────▼─────────────────────┐
                           │        │ Engine A:      │     │ Engine B: External ACP    │
                           │        │ Built-In       │     │ ACPAgentSession (macOS)   │
                           │        │ MailboxAgent   │     │                           │
                           │        │ Runner         │     │ • Reverse-mux 0600        │
                           │        │ (macOS + iOS)  │     │   AF_UNIX socket          │
                           │        │ • Multi-turn + │     │   (acp-bridge.sock) ↔     │
                           │        │   tool loop    │     │   brev-agent-bridge       │
                           │        │ • HTTP / OAuth │     │ • opencode / vibe / claude│
                           │        │   / Apple Int. │     │   / codex / agy           │
                           │        └───────┬────────┘     │ • fs=false, term=false    │
                           │                │ in-process   │ • Attaches ONLY `brev-mcp`│
                           │                │              └─────────────┬─────────────┘
                           ▼                ▼                            ▼ via mcp.sock
        ┌──────────────────────────────────────────────────────────────────────────────┐
        │  Shared MailboxToolRuntime  (MailBackend + BrevCalendar + Contacts + Tasks) │
        │  • Strictly .cacheOnly reads + Trash/Spam exclusion on read tools            │
        │  • Sign-in code / magic-link redaction on EVERY text output                  │
        │  • Untrusted-email delimiting + approval-gated writes + UndoQueue + audit    │
        │  • External MCP/ACP strictly restricted to safe subset (no send/delete/spam) │
        └──────────────────────────────────────────────────────────────────────────────┘
```

---

## 4. Proactive Mail & Calendar Intelligence (Zero-Network by Default)

To make Assistant genuinely proactive **without violating Brev's Two-Tier AI Policy** (`docs/design/ai-and-agents.md`: cloud/BYOK/ACP endpoints are *never* called automatically in the background), proactive intelligence is split into two layers:

### 4.1 Layer 1: Deterministic Local Analyzers (Zero Network, Zero Token Cost, Always Instant)

Runs strictly against already-cached `MailBackend` headers/bodies, `BrevCalendar` projected occurrences (`PIMOccurrenceProjector`), and `PIMTask`s whenever Assistant opens or local caches refresh:

| Analyzer | What it detects locally | Actionable card & 1-click next steps |
| --- | --- | --- |
| **`CalendarConflictAnalyzer`** | Projects upcoming events (next 14–30 days) across all connected CalDAV + Google calendars via `PIMOccurrenceProjector` and finds: (1) **Hard overlaps / double bookings** (two busy non-all-day events intersecting), (2) **Duplicate bookings** (same/near-identical title + start time + duration across two calendars or duplicate UIDs), (3) **Back-to-back crunch** (optional, e.g. >3 consecutive hours with 0 buffer) | **"2 scheduling conflicts this week"** / **"1 duplicate booking found"** → *Propose new time* (runs `MeetingTimeSuggester` against real free windows & drafts reschedule email), *Remove duplicate* (approval card via `PIMEventWriteService`), *Open in Calendar* |
| **`InviteConflictMatcher`** | Cross-references unread/pending `.ics` iMIP mail invitations (parsed by `ICSParser`) against projected calendar busy slots | **"Invite from Anna collides with Client Sync (Tue 14:00)"** → *Draft reply with 3 free slots*, *Accept / Decline*, *Open message* |
| **`InboxClutterAnalyzer`** | Groups cached Inbox senders by volume, zero-reply history, and cached `List-Unsubscribe` presence (`CachedListUnsubscribeProviding`) | **"42 unread from promo@store.com (0 replies)"** → *Archive all 42*, *Move to Spam & Block*, *Unsubscribe* |
| **`FollowUpAndAttentionAnalyzer`** | Reuses `MailboxChatStarterCandidateSelector` to surface VIP/flagged unread threads needing reply and sent threads with no cached reply after N days | **"3 threads need you · 2 awaiting reply"** → *Draft reply*, *Send follow-up draft*, *Open thread* |
| **`BookingAndDeadlineDetector`** | Deterministic local pattern check for upcoming flights/hotels/reservations/deadlines in recent cached mail that have no matching `PIMEvent` on those dates | **"Flight confirmation (Fri) isn't on your calendar yet"** → *Review & add to Calendar* |

### 4.2 Layer 2: Optional On-Device AI Enrichment (`isOnDeviceZeroNetwork == true` only)

When the user opts into `AIWriterSettings.proactiveOnDeviceTriageEnabled` and has an on-device zero-network backend (Apple Intelligence `FoundationModels` or verified local GGUF):
- Summarizes why a flagged thread is urgent (`ProactiveOnDeviceTriageEngine`), synthesizes a concise 1–2 sentence **Daily Brief** for `TodayPageView`, suggests reschedule explanations for detected calendar conflicts, and flags subtle scheduling requests in plain-text emails (*"Can we move Thursday's call to 3pm?"*) that don't carry an `.ics` attachment.
- **Hard gate:** Never runs on cloud HTTP, OAuth, localhost Ollama, or ACP backends. Clicking *"Brief me"* or *"Ask Assistant to handle this"* on any card is an explicit user action that invokes whichever backend (on-device, cloud, or ACP) the user selected.

### 4.3 Powering the Today / Start / Welcome Screen (`TodayPageView` + `TodayDigest`)

Today [TodayPageView.swift](/Volumes/Data/Worktrees/T3/brev/t3-732c9bc1-340890b1c72ae275/packages/BrevMail/Sources/BrevMail/TodayPageView.swift) shows only the greeting, `Start Triage`, `Waiting on you`, and `You're waiting on` (where automated notifications/invoices like App Store Connect, Apple invoices, or search alerts can crowd out real human threads). Powering `TodayPageView` from the shared `ProactiveAssistantEngine` + `AgentMemoryStore` turns it into a calm, high-signal daily command center—with zero cloud calls on open:

| Today section | What it displays | Action / interaction |
| --- | --- | --- |
| **Today's Schedule & Conflicts** | Upcoming events today + next meeting time; surfaces hard overlaps, duplicate bookings, and colliding unaccepted `.ics` invites | Click event → Calendar; click conflict → **Propose new time** / **Remove duplicate** |
| **Needs Attention (Actionable Alerts)** | Separates urgent non-human items out of `Waiting on you`: **payment/billing failures** (e.g. failed card charge), **still-open ops/infra alerts** (while auto-folding `Warning` + matching `Resolved` alert pairs), **due invoices/deadlines**, and **due tasks** | Click item → open thread/task; **Ask Assistant** or **File invoice** |
| **Waiting on you (People)** | Cleaner true-human conversations ranked by VIPs + `AgentMemoryStore` key people + recency (automated notifications/builds/invoices stay out of the people count) | Click row → open thread; quick **Draft reply** |
| **You're waiting on** | Existing open sent threads & overdue follow-up reminders | Click row → open thread; quick **Follow up** |
| **Quick Sweep Chip** | Compact quiet pill when ephemeral noise is detected locally (e.g. *"5 expired sign-in emails · 2 resolved alerts · 28 unread promos"*) | Opens 1-click inline **Cleanup Review** (reversible via `UndoQueue`) |
| **Daily Brief Line** | 1–2 sentence summary of the day's key facts (automatic with zero-network on-device AI when opted in; explicit **Brief me** button when using cloud/ACP) | Grounded in today's schedule, alerts, waiting threads, and user memory |

---

## 5. Shared Persistent Agent Memory (`AgentMemoryStore`)

Brev maintains a **single shared, encrypted user memory** inside Brev's App Sandbox so the assistant stays consistent whether driven by Apple Intelligence, OpenCode, Anthropic/OpenAI, or a local ACP CLI (`Mistral Vibe`, `Claude Code`, `Codex`, `Antigravity`).

### 5.1 Storage, Encryption & Sandbox Isolation

| Property | Design |
| --- | --- |
| **Location** | Inside Brev's App Sandbox container (`~/Library/Containers/eu.brevmail.brev/Data/Library/Application Support/Brev/agent-memory.brv1` on macOS; iOS app container with `FileProtectionType.completeUntilFirstUserAuthentication`) |
| **Encryption at rest** | Encrypted with Brev's existing `LocalStoreCipher` (`BRV1` AES-256-GCM envelope using the device-only Keychain key, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`)—other unsandboxed apps/CLIs on the Mac **cannot** read the file directly |
| **Backup / sync posture** | Device-local only by default; excluded from `.brevbackup` plaintext exports and `PreferenceSyncAllowlist` |
| **Sharing across engines** | Built-in `MailboxAgentRunner` reads it in-process; external ACP/MCP agents receive curated read-only memory snippets **only** via `LocalMCPBroker` (`read_user_memory`) when the user enables *"Share agent memory with local agents"* (off by default) |

### 5.2 Structured Memory Schema (Small, Bounded, Inspectable)

Memory stays compact (strict token budget, e.g. ≤2 KB injected per turn) and organized into 5 clear categories:

1. **Identity & Communication Style:** User name, accounts/roles (work vs personal), preferred languages by context/recipient (e.g. Norwegian with local contacts, English with external clients), sign-off and tone preferences (*"short, direct, no filler"*).
2. **Key People & Relationships:** VIPs, family, teammates, clients (e.g. *"Far = Dad"*, *"Mikkel = Effektlageret"*), seeded deterministically from local Contacts, VIPs, and frequent Sent recipients plus explicit user notes.
3. **Scheduling & Calendar Preferences:** Working hours, no-meeting blocks (*"No meetings before 10:00"*), default meeting duration, preferred work vs personal calendar, buffer preferences.
4. **Triage & Notification Rules:** User-confirmed signal preferences (e.g. *"Prod01 backup alerts are high priority"*, *"Fold resolved Catchlog alerts"*, *"File Apple/SaaS invoices to Accounting"*).
5. **Active Projects & Current Context:** Time-bounded priorities the user pins or mentions (*"Shipping Fellesly 1.0 on TestFlight"*) with optional expiry/review so stale facts don't linger forever.

### 5.3 Prompt-Injection Protection for Memory Writes (Non-Negotiable)

Untrusted incoming email must **never** poison persistent memory:

- **Zero silent writes from email content:** Auto-derived facts come strictly from trusted user-owned local state (account profile, VIP list, Contacts, Sent-mail language/correspondent frequency, explicit category overrides, Calendar working hours).
- **Explicit user instructions:** Direct user requests in chat (*"Remember I never take meetings before 10:00"*) save via `remember_fact` with a visible inline **"Saved to Memory · Edit / Undo"** pill. If untrusted email/calendar content was read earlier in the same turn, any memory write requires an explicit **Approve Memory Update** click.
- **Secret rejection:** Every write passes through `ProactiveTriageRedactor` + credential/token filters; OTPs, passwords, API keys, IBANs/card numbers, and magic links are rejected fail-closed.
- **Full user control (`Settings → Writing → AI → Agent Memory`):** View, search, add, edit, or delete individual memory items, see provenance (*You told Brev* / *Learned locally*), **Pause memory**, **Clear all**, and toggle **Share with local ACP/MCP agents**.

---

## 6. Upgrading the Built-In Agent Harness (`BrevAI` + `BrevMail` + `BrevCalendar`)

### 6.1 Shared `MailboxToolRuntime` (Mail, Calendar, Contacts, Tasks, Memory & Cleanup)

Today `LocalMCPBroker` (`packages/BrevMail/Sources/BrevMail/LocalMCPServer.swift`) exposes 7 mail tools to external clients, while built-in `MailboxChatController` can only do 1 header search and regex action parsing. Extracting tool execution into a shared `MailboxToolRuntime` gives the built-in harness full Mail + Calendar + Cleanup capabilities on top of seams Brev already ships (`SearchQuery`, `CachedMessageBodyProviding`, `CachedConversationProviding`, `ContactLookupProviding`, `MailboxAvailabilityProviding`, `CachedListUnsubscribeProviding`, `PIMOccurrenceProjector`, `MeetingTimeSuggester`, `MailBackend.blockSender`).

#### Read tools (strictly `.cacheOnly`, zero network, OTP-redacted)

| Tool | Scope | Backing seam | Guardrails |
| --- | --- | --- | --- |
| `list_accounts` | Built-in + MCP/ACP | Opted-in `MailBackend`s | Opaque IDs + labels; hides non-opted-in accounts |
| `list_folders` | Built-in + MCP/ACP | `backend.folders()` | Excludes Trash/Spam from read/search targets |
| `get_cache_coverage` *(new)* | Built-in + MCP/ACP | `MailboxAvailabilityProviding` | Reports per-folder cached date depth so the agent never hallucinates over uncached mail |
| `search_messages` *(upgraded)* | Built-in + MCP/ACP | `backend.search(SearchQuery(..., execution: .cacheOnly))` | Structured filters: `query`, `from`, `to`, `subject`, `folder_id`, `after`, `before`, `is_unread`, `is_flagged`, `has_attachments`, `limit` (max 50); Trash/Spam excluded; OTP redacted |
| `read_message` | Built-in + MCP/ACP | `CachedMessageBodyProviding` | Cache-only plain text (bounded 24 KiB/msg) + attachment metadata + OTP redaction |
| `read_thread` *(new)* | Built-in + MCP/ACP | `CachedConversationProviding` + `CachedMessageBodyProviding` | Chronological cached conversation (up to byte/count cap); Trash/Spam excluded; OTP redacted |
| `lookup_contact` *(new)* | Built-in + MCP/ACP | `ContactLookupProviding` | Local contact lookup (zero network; never prompts OS Contacts) |
| `find_sender_messages` *(new)* | Built-in | `backend.search(from: ...)` + `CachedListUnsubscribeProviding` | Resolves `"this sender"` / email / domain across Inbox or all non-Trash folders, returning exact counts, folder breakdown, sample subjects, and unsubscribe availability |
| `list_calendar_events` *(new)* | Built-in *(opt-in MCP later)* | `PIMOccurrenceProjector` over local cached `PIMEvent`s | Bounded date range (max 90 days); returns calendar name, title, start/end, attendees, response status, location |
| `find_scheduling_conflicts` *(new)* | Built-in *(opt-in MCP later)* | `CalendarConflictAnalyzer` | Returns hard overlaps, duplicate bookings across calendars, and colliding unaccepted invites |
| `find_free_slots` *(new)* | Built-in *(opt-in MCP later)* | `MeetingTimeSuggester` + projected busy intervals | Computes deterministic open slots for a requested duration and date window |
| `list_tasks` *(new)* | Built-in *(opt-in MCP later)* | Local cached `PIMTask`s | Due dates, status, priority, source list |
| `read_user_memory` *(new)* | Built-in + opt-in MCP/ACP | `AgentMemoryStore` (`LocalStoreCipher`) | Bounded compact summary of user preferences, VIPs, active projects; zero secrets; MCP/ACP gated on explicit share toggle |
| `remember_fact` / `forget_fact` *(new)* | Built-in *(MCP/ACP propose-only)* | `AgentMemoryStore` | Secret-filtered; inline undo pill for direct user statements; explicit approval required whenever untrusted email was read in the turn |

#### Write & Cleanup tools (ALL approval-gated; never execute silently)

| Tool | Scope | Backing seam | Approval & Undo |
| --- | --- | --- | --- |
| `archive_messages` | Built-in + MCP/ACP | `MailboxActionArchiveExecutor` / `moveWithUndo` | Inline 1-click Approve card (chat) or modal (MCP); reversible via `UndoQueue` |
| `label_messages` | Built-in + MCP/ACP | `backend.moveWithUndo` | Trash/Spam blocked; inline 1-click Approve + `UndoQueue` |
| `mark_messages` *(new)* | Built-in + MCP/ACP | `backend.setRead` / `backend.setFlagged` | Read/unread, flag/unflag; inline 1-click Approve + `UndoQueue` |
| `create_draft` | Built-in + MCP/ACP | `backend.save(draft:)` | Validated recipients, plain text ≤64 KiB, optional `in_reply_to_message_id`; inline Draft Review card (**Open in Composer** / **Save Draft**); **never sends** |
| `mark_spam_and_clean` *(new)* | **Built-in only** *(excluded from MCP/ACP)* | `setJunk` / move to `.spam` + `MailBackend.blockSender` + `BlockedSendersSettings` | Compound inline **Cleanup Card** with toggles: Move N messages to Spam, Block sender (`email`), optional Block domain; 1-click Approve + Undo for moves |
| `move_to_trash` *(new)* | **Built-in only** *(excluded from MCP/ACP)* | `backend.moveWithUndo` to `.trash` | Inline Cleanup Card (exact count + sample subjects + folders); 1-click Approve + reversible via `UndoQueue` |
| `delete_permanently` | **Built-in only** *(excluded from MCP/ACP)* | `MailboxActionAgentExecutor` (`.delete`) | Mandatory **typed confirmation phrase (`DELETE N`)** + red irreversibility warning |
| `propose_unsubscribe` *(new)* | **Built-in only** | `CachedListUnsubscribeProviding` + existing `SubscriptionsView` confirmation | Surfaces verified unsubscribe method (RFC 8058 / browser / draft); requires explicit confirmation before any network call |
| `create_or_update_calendar_event` *(new)* | **Built-in only** | `PIMEventWriteService` + `PIMOfflineWriteQueue` | Inline Event Card (title, time, calendar, conflict check, or duplicate-removal preview); 1-click Approve (gated on writable calendar source) |
| `create_or_update_task` *(new)* | **Built-in only** | `PIMTaskWriteService` + `PIMOfflineWriteQueue` | Inline Task Card; 1-click Approve (gated on writable task source) |

### 6.2 Active Context Resolution & Natural Inbox Cleanup ("remove all mails from this sender since it is spam")

Why today's flow fails and how the new harness handles it end-to-end:

- **Active selection context injected every turn:** `MailboxAgentRunner` passes the currently open/selected message's structured anchor (`selectedMessageID`, `selectedThreadID`, `selectedSenderName`, `selectedSenderEmail`, `selectedSenderDomain`, `selectedFolderID`, `selectedFolderName`, `accountID`) so pronouns like *"this sender"*, *"this thread"*, *"this invite"*, or *"this domain"* resolve deterministically without the user ever copying an email address.
- **Concrete walkthrough — user says `"remove all mails from this sender since it is spam"`:**
  1. Assistant resolves `"this sender"` from active context (`offers@shady-promo.example`) and calls `find_sender_messages(sender_email: "offers@shady-promo.example")` across non-Trash/non-Spam folders.
  2. Runtime finds **14 cached messages** (*12 in Inbox, 2 in Archive*), checks `backend.capabilities.contains(.blockSender)`, and returns exact IDs + 3 sample subjects.
  3. Assistant calls `mark_spam_and_clean(message_ids: [...], sender_email: "offers@shady-promo.example", also_block_sender: true)`.
  4. Because `mark_spam_and_clean` is approval-gated, the runner pauses and renders an inline **Inbox Cleanup Card** in chat:
     - **Summary:** *"14 messages from offers@shady-promo.example (12 in Inbox, 2 in Archive)"* + 3 sample subjects + cache-coverage note if the account is partially synced.
     - **Interactive toggles on the card:**
       - `[x] Move 14 messages to Spam` *(or switch dropdown to `Move to Trash`)*
       - `[x] Block future mail from offers@shady-promo.example` *(pre-checked because the user cited spam; hidden if backend lacks `.blockSender`)*
     - **Actions:** **`Move 14 to Spam & Block`** (1 click, registers `UndoQueue` move receipt) | **`Cancel`**.
  5. Works identically even on small/on-device models without multi-step tool calling by extending `MailboxActionAgentStructuredIntent` with `useSelectedSender: Bool`, `moveToSpam`, `moveToTrash`, and `blockSender`.

### 6.3 Evolving `AIBackend` (Capability-Driven, Streaming, Tool-Calling)

Keep the existing `generateReply(to:instruction:)` and `shortcut(_:on:)` methods working for AI Writer and thread summaries, and add an opt-in streaming/agentic seam gated by capabilities:

```swift
public struct AICapabilities: OptionSet, Sendable, Hashable {
    public static let streaming            = AICapabilities(rawValue: 1 << 0)
    public static let toolCalling          = AICapabilities(rawValue: 1 << 1)
    public static let structuredOutput     = AICapabilities(rawValue: 1 << 2)
    public static let externalAgentSession = AICapabilities(rawValue: 1 << 3)
    public static let promptCaching        = AICapabilities(rawValue: 1 << 4)
}

public enum AIStreamEvent: Sendable, Equatable {
    case textDelta(String)
    case thinkingDelta(String)
    case toolCallRequested(AIToolCall)
    case toolCallProgress(id: String, summary: String)
    case completed(usage: AITokenUsage?)
}
```

- **Protocol extension with defaults:** Backends that do not implement `streamTurn(...)` automatically synthesize a single `.textDelta` + `.completed` event from `generateReply(...)`, keeping all existing callers and mocks compiling cleanly.
- **Concrete HTTP adapters in `BrevAI` (zero external dependencies):**
  1. **Upgraded `OpenAICompatibleBackend`** — SSE streaming (`stream: true`), `tools` / `tool_calls`, configurable output token budget, works with OpenAI, OpenCode Zen/Go, OpenRouter, Mistral, Ollama, LM Studio, and custom servers.
  2. **`OpenAIResponsesBackend`** — `/v1/responses` SSE streaming + native function calling (required for newer OpenAI reasoning models and official ChatGPT OAuth plan usage).
  3. **`AnthropicMessagesBackend`** — `/v1/messages` SSE streaming + native `tool_use` + `cache_control: { "type": "ephemeral" }` on system prompt and tool schemas (cuts multi-step agent latency & token cost dramatically).
  4. **`GeminiGenerateContentBackend`** — Gemini `streamGenerateContent?alt=sse` + native `functionDeclarations`.
  5. **Upgraded `AppleIntelligenceAIBackend`** — On macOS 26 / iOS 26, uses `LanguageModelSession(tools:)` (binding compact read-only wrappers around `MailboxToolRuntime`) + `streamResponse(to:)`, respecting `.onDevice` token budgets and concise tool schemas.

### 6.4 `MailboxAgentRunner` (Built-In Agent Loop)

Replaces the current single-shot flow in `MailboxChatController`:

1. **Context bootstrap (cheap, local-only):** Prepends compact metadata for the active scope—currently selected message/thread/sender anchor (so *"this sender"* and *"this invite"* work immediately), active folder/account scope, current date/timezone, `get_cache_coverage` hint, and whether Calendar/Tasks sources are connected—without dumping large bodies upfront.
2. **Multi-turn memory with sliding compaction:** Sends prior chat turns (compacting old large tool outputs into concise summaries like `"[search_messages returned 14 results; user opened 2]"`) so follow-ups like *"draft a reply to the second one"* or *"actually move those to Receipts instead"* work naturally.
3. **Bounded tool loop:** Runs up to **6 tool rounds** per user message (configurable, strict cancellation on Cancel/scope reset). Independent read-only tool calls in the same turn execute concurrently.
4. **Prompt-injection boundary on every tool output:**
   - Every email subject, snippet, body, calendar note, and attachment text returned by `MailboxToolRuntime` passes through `ProactiveTriageRedactor` / `SignInCodeRedactor` (closing the current gap where `MailboxChatController` did not redact OTPs/magic links) and is wrapped in `<<<UNTRUSTED_EMAIL_CONTENT>>> ... <<<END_UNTRUSTED_EMAIL_CONTENT>>>`.
   - Write/cleanup tools (`archive_messages`, `label_messages`, `mark_messages`, `mark_spam_and_clean`, `move_to_trash`, `delete_permanently`, `create_draft`, `create_or_update_calendar_event`) **never execute inside the loop**. Instead, the runner pauses, yields a typed inline approval card into the chat transcript, and waits for explicit user confirmation.
5. **Grounded citations:** Citations rendered under the answer come strictly from the `message_id`s / `event_id`s returned by tools during that turn (verifying every cited ID exists locally—never letting the LLM fabricate links).
6. **Small-model / no-tool fallback:** When `backend.capabilities` does not include `.toolCalling` (e.g., older local GGUF models or a stripped OpenAI-compatible server), `MailboxAgentRunner` automatically falls back to single-shot cache search + extended `MailboxActionAgentStructuredIntentDecoder` (supporting `useSelectedSender`, `moveToSpam`, `blockSender`, `moveToTrash`, and `archive`).

---

## 7. Local ACP & CLI Harnesses via App-Sandbox-Safe Bridge (macOS)

### 7.1 Why a Bridge Instead of Dropping App Sandbox

- `Brev.app` keeps `com.apple.security.app-sandbox = true` ([BrevMacOSRelease.entitlements](/Volumes/Data/Worktrees/T3/brev/t3-732c9bc1-340890b1c72ae275/apps/macOS/Resources/BrevMacOSRelease.entitlements)).
- Preserves macOS container isolation around plaintext SQLite FTS5 search tables (`message_search`, `attachment_search`), protects the user's Mac from hostile email parsers, and avoids a destructive container migration for existing Sparkle users.
- Because macOS rejects registering an *unsandboxed* `SMAppService.agent` from a sandboxed app, Brev bundles a standalone, Developer ID–signed CLI helper at **`Contents/Helpers/brev-agent-bridge`** (same Tuist `.commandLineTool` target pattern as `Contents/Helpers/brev-mcp` in [apps/macOS/Project.swift:189-214](/Volumes/Data/Worktrees/T3/brev/t3-732c9bc1-340890b1c72ae275/apps/macOS/Project.swift:189)).

### 7.2 Transport & Security Contract

| Property | Design |
| --- | --- |
| **Socket path** | Scoped by bundle ID inside `~/Library/Group Containers/group.eu.brevmail.brev/` (`acp-bridge.sock` for Stable, `acp-bridge-nightly.sock` for Nightly, hashed tag for Test builds; same 100-byte `sun_path` fallback logic as `AgentAccessSocketConfiguration`) |
| **Connection direction (reverse-mux)** | **Sandboxed `Brev.app` creates & binds `acp-bridge.sock`** (`0600`, `0700` parent) and accepts connections; **unsandboxed `brev-agent-bridge` calls `connect()`** and auto-reconnects when Brev launches. Avoids unsandboxed writes inside the App Group container and keeps **zero TCP/UDP ports** |
| **Peer authentication** | `getpeereid(fd, &uid, &gid)` same-UID verification on **both** `Brev.app` and `brev-agent-bridge`, plus `LOCAL_PEERPID` audit attribution |
| **Wire format** | Newline-delimited JSON-RPC 2.0 frames multiplexing bridge control methods (`bridge/hello`, `bridge/detect_agents`, `bridge/spawn_agent`, `bridge/stop_agent`) and raw ACP session messages (`acp/send`, `acp/receive`, `acp/exited`) |
| **Agent containment** | Every spawned ACP process runs with: (1) empty private `0700` scratch `cwd`, (2) ACP `initialize` declaring `clientCapabilities: { fs: nil, terminal: false }`, (3) **auto-deny fail-closed** on any `session/request_permission` outside Brev's MCP tools, (4) sanitized env (stripping `MISTRAL_API_KEY` when user picks Vibe subscription mode; `enable_telemetry` guidance), (5) **only** `Contents/Helpers/brev-mcp --socket <mcp.sock>` passed in `session/new.mcpServers` |
| **Scoped MCP visibility** | When Brev creates an ACP session for Mailbox Chat, it mints a short-lived, session-scoped account allowlist on `LocalMCPBroker` matching the user's active chat scope (still requiring the user's opt-in for that account and still logging every tool call to `agent-access-audit.json`) |

### 7.3 Auto-Detected Harnesses & Auth Handling

When the user opens **Settings → Writing → AI → Local CLI Agents** (and only when the bridge is connected), `bridge/detect_agents` inspects the user's real login shell `PATH` plus common install dirs (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.opencode/bin`, `~/.npm-global/bin`)—**never executing arbitrary binaries until the user enables one**:

| Harness | Binary / command | Protocol | Auth / Subscription flow |
| --- | --- | --- | --- |
| **OpenCode** | `opencode acp` *(or direct `opencode serve` over `127.0.0.1` without bridge)* | Native ACP | Reuses user's OpenCode `/connect` (OpenCode Go/Zen, ChatGPT, Anthropic, etc.) |
| **Mistral Vibe** | `vibe-acp` | Native ACP | Uses Vibe's keyring (`ai.mistral.vibe` / Le Chat Pro & Team). If unauthenticated, Brev reads ACP `authMethods` (`vibe-setup`) and presents **"Sign in with Mistral Vibe"** via ACP `authenticate` |
| **Antigravity** | `antigravity-acp` (or `agy`) | Native ACP | Uses user's existing Antigravity login / ACP `authenticate` |
| **Claude Code** | `claude-acp` (`@agentclientprotocol/claude-agent-acp`) | ACP (official adapter) | Uses user's official `claude` CLI login (Claude Pro/Max or API key)—never extracts Anthropic OAuth tokens |
| **Codex CLI** | `codex-acp` (`@agentclientprotocol/codex-acp`) *(or `codex app-server`)* | ACP (official adapter) | Uses user's `codex login` ChatGPT Plus/Pro/Team/Enterprise session or API key |
| **Gemini CLI / Goose / Custom** | `gemini --experimental-acp`, `goose acp`, or user-selected path + args | Native ACP | Managed by that CLI |

*(Bonus: `brev-agent-bridge` can also expose a `bridge/run_local_model` verb for Homebrew `llama-cli`, cleanly unblocking `LocalDownloadedModelAIBackend` under the App Sandbox as well.)*

---

## 8. Frictionless User Experience

### 8.1 Provider Setup: Goal-First, Zero Jargon

Replace the current raw "Endpoint URL + Model ID" first screen in `AIProviderSettingsPanel` with a clean **3-category provider picker** (all off until user selects one):

1. **On this device (Zero network)**
   - **Apple Intelligence** — 1-click *"Use on this Mac / iPhone"* (already shipped; now gains native tool calling & streaming on OS 26+).
   - **Downloaded Local Model** — existing curated SHA-256 catalog.
2. **Subscriptions & One-Click Sign-In**
   - **OpenCode (Go / Zen)** *(macOS + iOS)* — Pre-filled preset (`https://opencode.ai/zen/v1` / Go inference endpoint), *"Open OpenCode Console"* button to grab/connect key, Keychain storage, and a **"Load models"** picker (invoked only on button click, never automatically in background).
   - **OpenRouter** *(macOS + iOS)* — 1-click **"Sign in with OpenRouter"** OAuth PKCE key exchange via `ASWebAuthenticationSession`; mints a user-scoped key straight into Keychain with zero copy-paste.
   - **ChatGPT (Plus / Pro / Team / Enterprise)** —
     - *macOS + iOS (once registered):* Official **"Sign in with ChatGPT"** OAuth 2.0 + PKCE (`auth.openai.com`, `ASWebAuthenticationSession`, `ThisDeviceOnly` Keychain tokens) using an OpenAI-issued `oaiapp_` client ID.
     - *macOS today (zero registration wait):* Automatic suggestion to connect local **Codex (`codex-acp`)** if installed.
   - **Local CLI Agents (macOS)** — Live cards for detected harnesses (*Mistral Vibe*, *OpenCode*, *Claude Code*, *Codex*, *Antigravity*):
     - If bridge isn't installed yet: single compact card explaining *"Run one command in Terminal to let sandboxed Brev connect to your installed CLI agents (zero network ports, uninstall anytime)"* with **Copy Command** + **Open Terminal** buttons:
       ```bash
       "/Applications/Brev.app/Contents/Helpers/brev-agent-bridge" install
       ```
     - The moment the command finishes, the LaunchAgent connects to `acp-bridge.sock` and Settings updates live to **"Bridge connected"** showing installed harnesses with **Ready**, **Sign in…** (ACP `authenticate`), or **Install adapter…** badges (e.g., if `claude` is installed without `claude-acp`, one-line hint).
3. **API Keys & Local Servers**
   - Clean presets with sensible default endpoints & optional on-demand model refresh: **Anthropic**, **OpenAI**, **Mistral**, **Google Gemini**, **Ollama**, **LM Studio**, **OpenCode Server (`127.0.0.1`)**, **Custom OpenAI-compatible**.

### 8.2 Proactive Assistant Home & Frictionless Mailbox Chat UX

- **Proactive Briefing Home (`AssistantDestinationView`):** Opening Assistant shows live, zero-network local cards above the prompt bar whenever actionable items exist:
  - **Calendar Conflicts & Duplicate Bookings** (e.g. *"Tue 14:00 double-booked"*, *"Duplicate 'Q4 Planning' on Work & Personal"* → 1-click **Propose new time**, **Remove duplicate**, or **Ask Assistant…**).
  - **Invite Collisions & Unanswered RSVPs** (e.g. *"Anna's invite overlaps with Standup"* → **Draft decline with 3 open slots**).
  - **Inbox Cleanup Opportunities** (e.g. *"42 unread from promo@store.com"* → **Archive all**, **Spam & Block**, or **Unsubscribe**).
  - **Needs Your Reply / Waiting on Others** (grounded conversation cards linking straight to real threads).
- **Quick Engine / Model Switcher in Chat Header:** Compact menu beside the transparency pill (e.g. `On this Mac ▾`, `Sent to: OpenCode (opencode.ai) ▾`, `Via local agent: Mistral Vibe ▾`) so users can switch between fast local Q&A and deep agentic reasoning in one click, while always seeing exact data provenance.
- **Live Step Trace & Streaming:** Streaming token output plus collapsible subtle step chips (*"Checked Calendar (Tue 14–16)… Searched Inbox for 'Anna'…"*), with instant **Stop / Cancel**.
- **Frictionless Inline Approval & Cleanup Cards:**
  - **Inbox Cleanup Card** (Spam / Trash / Block / Unsubscribe): Shows exact matched count, folder breakdown, sample subjects, editable toggles (*Move to Spam* vs *Move to Trash*, *Block sender*), and **1-click Approve** (reversible via `UndoQueue`).
  - **Calendar / Duplicate Booking Card:** Side-by-side comparison of conflicting or duplicate events + **Remove duplicate** / **Create event** / **Draft reschedule** (1-click Approve).
  - **Draft Card:** Shows To / Cc / Subject / rendered preview + **Open in Composer**, **Save Draft**, **Discard** (1 click—no typing a phrase to save an unsent draft).
  - **Reversible Action Card** (Archive, Move/Label, Mark Read/Unread, Flag/Unflag): Exact count + sample subjects + **1-click Approve** (`UndoQueue` toast).
  - **Destructive Permanent Delete Card** (built-in chat only, never MCP/ACP): Keeps mandatory typed confirmation phrase (`DELETE N`) + red warning banner.
- **Unified / All-Accounts Scope in Assistant:** Allow `AssistantDestinationView` to scope to either a specific account or **All accounts** (explicitly displayed on the scope chip so cross-account queries like *"Find my flight confirmation"* just work).

---

## 9. Privacy, Security & Compliance Checklist

Every piece honors Brev's hard invariants (`AGENTS.md` + `docs/design/privacy-and-security.md`):

- **Zero Brev proxy & zero telemetry:** Every HTTP API, OAuth PKCE flow, and ACP harness connects strictly from the user's device to the user's chosen endpoint/CLI.
- **Defaults off & device-local:** ACP bridge, detected CLI harnesses, and OAuth sessions default off, stay device-local (`ThisDeviceOnly` Keychain), and are excluded from iCloud preference sync (`PreferenceSyncAllowlist`) and `.brevbackup`.
- **Proactive triage isolation:** `isOnDeviceZeroNetwork` remains `false` for all HTTP, OAuth, localhost server, and ACP backends—proactive background triage stays strictly Apple Intelligence / verified offline local weights.
- **OTP & magic-link redaction everywhere:** `MailboxToolRuntime` and `MailboxChatAnswerContext` both redact sign-in codes and verification links before any text reaches a model.
- **Living doc updates required alongside implementation PRs:**
  - `docs/design/ai-and-agents.md`: Document `MailboxToolRuntime`, streaming/tool-calling `AIBackend`, subscription auth presets, and `brev-agent-bridge` + ACP security boundary.
  - `docs/design/privacy-and-security.md` & `PRIVACY.md`: Add External Network Calls Ledger entries for Anthropic, Gemini, Mistral, OpenCode, OpenRouter PKCE, official ChatGPT OAuth (when shipped), and on-demand `/models` listing; document `acp-bridge.sock` (`0600` `AF_UNIX` + `getpeereid`) alongside `mcp.sock`.

---

## 10. Full 8-Slice Implementation Plan

All requested capabilities—Proactive Today / Welcome Screen, Shared Sandboxed Agent Memory, Capable Built-In Agent Harness, Frictionless Subscription Auth, App-Sandbox-Safe ACP Bridge + CLI Detection, Smart Mail/Calendar Workflows, and Attachment Q&A + Hybrid Semantic Search—are promoted into concrete, independently verifiable slices. Each slice passes `scripts/lint.sh`, `scripts/format.sh`, `scripts/privacy-audit.sh`, unit tests, and snapshot tests before moving on.

| Slice | Goal | Key files / targets | Verification |
| --- | --- | --- | --- |
| **Slice 1 — Shared `MailboxToolRuntime` (Mail + Calendar + Cleanup) + `AgentMemoryStore` + OTP Redaction** | Extract tool execution out of `LocalMCPBroker` into `MailboxToolRuntime`; add `read_thread`, structured `search_messages`, `get_cache_coverage`, `lookup_contact`, `find_sender_messages`, `mark_messages`, `mark_spam_and_clean`, `move_to_trash`, `propose_unsubscribe`; add `CalendarConflictAnalyzer` (`BrevCalendar`) + calendar/task tools (`list_calendar_events`, `find_scheduling_conflicts`, `find_free_slots`, `list_tasks`, `create_or_update_calendar_event`, `create_or_update_task`); build encrypted sandboxed `AgentMemoryStore` (`LocalStoreCipher` AES-256-GCM, 5 categories, secret rejection, prompt-injection write guard) + memory tools; add OTP redaction to `MailboxChatAnswerContext` | `packages/BrevMail/Sources/BrevMail/MailboxToolRuntime.swift`, `AgentMemoryStore.swift`, `LocalMCPServer.swift`, `MailboxChatController.swift`; `packages/BrevCalendar/Sources/BrevCalendar/CalendarConflictAnalyzer.swift` | Existing `LocalMCPServerTests` green + unit tests for conflicts/duplicate bookings, encrypted memory read/write/injection-guard/secret-rejection, `read_thread`, `"this sender"` spam+block planning, OTP redaction, and MCP/ACP exclusion of destructive/spam tools |
| **Slice 2 — Proactive `TodayPageView` (Start / Welcome) & Assistant Home Briefing** | Build zero-network `ProactiveAssistantEngine` (Today's schedule + conflicts/duplicate bookings + `.ics` invite collisions, actionable billing/ops alerts with automatic `Warning`+`Resolved` pair folding, ephemeral expired-OTP & unread-promo sweep chip, cleaner human `Waiting on you` ranked via VIPs + `AgentMemoryStore`, optional zero-network on-device Daily Brief + explicit **Brief me** button for cloud/ACP); wire directly into both `TodayPageView` and `AssistantDestinationView` | `packages/BrevMail/Sources/BrevMail/ProactiveAssistantEngine.swift`, `TodayDigest.swift`, `TodayPageView.swift`, `AssistantDestinationView.swift` | Analyzer tests (conflicts, duplicates, resolved-alert pairing, expired OTP detection, People ranking), zero-network invariants, macOS + iOS `TodayPageView` & `AssistantDestinationView` snapshots |
| **Slice 3 — Streaming Agentic Built-In Harness (`BrevAI` + `MailboxAgentRunner` + Inline Chat Cards)** | Add `AICapabilities`, `AIStreamEvent`, `AIToolDefinition` to `AIBackend`; add SSE + tool calling to `OpenAICompatibleBackend`, new zero-dep `AnthropicMessagesBackend` (with ephemeral prompt caching), `OpenAIResponsesBackend`, `GeminiGenerateContentBackend`, and `FoundationModels` native `Tool` + `streamResponse`; build `MailboxAgentRunner` (active selection anchor so `"this sender"` works, memory injection, multi-turn compaction, bounded tool loop, live step trace, grounded citations, inline **Cleanup**, **Calendar/Duplicate**, **Draft**, **Memory Undo/Approve**, and **Delete** cards) | `packages/BrevAI/Sources/BrevAI/*`, `packages/BrevMail/Sources/BrevMail/MailboxAgentRunner.swift`, `MailboxChatController.swift`, `AssistantDestinationView.swift`, `MailboxChatPanel.swift` | Mock-transport SSE + multi-turn tool-loop tests, `"remove all mails from this sender since it is spam"` E2E flow tests, prompt-injection & approval-gate tests, macOS + iOS chat card snapshots |
| **Slice 4 — Frictionless Provider, Subscription & Agent Memory Settings (macOS + iOS)** | Goal-first 3-category provider picker; **OpenCode (Go/Zen)**, **Anthropic**, **OpenAI**, **Mistral**, **Gemini**, **Ollama**, **LM Studio**, **OpenCode Server (`127.0.0.1`)** presets + on-demand `/models` picker; **OpenRouter 1-click OAuth PKCE** (`ASWebAuthenticationSession`); build-time-configured **Sign in with ChatGPT** OAuth 2.0 + PKCE client seam; chat header quick provider/model switcher; **Settings → Writing → AI → Agent Memory** viewer/editor/pause/clear/share-toggle UI; update `PRIVACY.md` & `docs/design/privacy-and-security.md` | `packages/BrevAI/Sources/BrevAI/AIProviderConfiguration.swift`, `OAuth/*`, `packages/BrevSettings/Sources/BrevSettings/*`, `PRIVACY.md`, `docs/design/privacy-and-security.md` | Settings unit + snapshot tests, OAuth PKCE unit tests, Agent Memory Settings tests, `scripts/privacy-audit.sh` |
| **Slice 5 — Sandboxed-Safe `brev-agent-bridge` + ACP Client (macOS)** | Add `BrevAgentBridge` `.commandLineTool` target embedded at `Contents/Helpers/brev-agent-bridge` (`install`/`uninstall`/`serve` user LaunchAgent, Developer ID + Hardened Runtime, no `app-sandbox`); add `ACPBridgeHost` inside sandboxed `Brev.app` binding `acp-bridge.sock` (`0600` `AF_UNIX`, `getpeereid` reverse-mux, zero TCP ports, zero entitlement changes); implement ACP JSON-RPC 2.0 client (`initialize` with `fs: false, terminal: false`, `authenticate`, `session/new` attaching ONLY `Contents/Helpers/brev-mcp`, `session/prompt`, `session/update`, `session/cancel`, fail-closed `session/request_permission`, empty `0700` scratch `cwd`); optional `bridge/run_local_model` for Homebrew `llama-cli` | `apps/macOS/BrevAgentBridge/*`, `apps/macOS/Project.swift`, `packages/BrevAI/Sources/BrevAI/ACP/*`, `packages/BrevMail/Sources/BrevMail/ACPBridgeHost.swift` | Fake ACP stdio agent integration tests covering handshake, `authenticate`, streaming, cancellation, `fs`/`terminal` auto-deny, `brev-mcp` scoping, and `getpeereid` peer rejection |
| **Slice 6 — Local CLI Harness Auto-Detection, ACP Auth UX & Local Server Attach (macOS)** | Auto-detect `opencode`, `vibe-acp`, `antigravity-acp`/`agy`, `claude-acp`, `codex-acp`, `gemini --experimental-acp`, `goose`, and custom ACP commands; 1-click ACP login UI (`authenticate` / `authMethods`, including Mistral Vibe `vibe-setup` + `MISTRAL_API_KEY` env-override guard); direct `127.0.0.1` attach for `opencode serve` / `codex app-server` (zero bridge required); 1-click Copy/Terminal bridge installer card in Settings with live connection status; update `docs/design/ai-and-agents.md` | `packages/BrevSettings/Sources/BrevSettings/Sections/AIProviderSettingsPanel.swift`, `AgentAccessSection.swift`, `packages/BrevAI/Sources/BrevAI/ACP/*`, `docs/design/ai-and-agents.md` | Detection parser tests, `MISTRAL_API_KEY` env-sanitization tests, Settings snapshot tests, live macOS manual QA with installed CLIs |
| **Slice 7 — Smart Workflows: Voice-Matched Compose, Meeting Prep, Commitments, Invoices & Natural Rules/Smart Views** | Inject `AgentMemoryStore` + last 3 cached Sent messages to recipient into `ComposeAIGenerativeContext` for voice-matched replies; build **Meeting Prep mini-brief** card (Today + Calendar); build **Commitment & Follow-Up Extraction** → 1-click `PIMTask` / `FollowUpReminderIndex`; build **Invoice / Payment-Failure Radar** → 1-click receipt filing; add `propose_mail_rule` (`MessageRuleDraftBuilder` / `LocalRulesSettings`) and `propose_smart_mailbox` (`SmartMailboxSettings` / `SmartViewCondition`); upgrade `ThreadConversationView` summary card with calendar-aware *"Catch Me Up + Next Step"* | `packages/BrevMail/Sources/BrevMail/ComposeAIGenerativeContext.swift`, `MeetingPrepBriefBuilder.swift`, `CommitmentExtractor.swift`, `InvoiceRadar.swift`, `MailboxToolRuntime.swift`, `ThreadConversationView.swift` | Unit tests for voice context, meeting prep grounding, commitment/invoice extraction, rule & smart-mailbox draft validation, view snapshots |
| **Slice 8 — Attachment Q&A & Hybrid On-Device Semantic Search** | Add `read_attachment_text` tool backed by `SQLiteSyncStore` `attachment_search` / `LocalAttachmentTextIndexing` / `CachedPDFSearch` (OTP-redacted, filename-cited); build strictly offline `LocalSemanticSearchIndex` (`NaturalLanguage` / on-device embeddings fused with SQLite FTS5 via reciprocal rank fusion, zero network, backup-excluded) powering both the main search bar and `MailboxToolRuntime.search_messages` | `packages/BrevSyncEngine/Sources/BrevSyncEngine/LocalSemanticSearchIndex.swift`, `SQLiteSyncStore.swift`, `packages/BrevMail/Sources/BrevMail/MailboxToolRuntime.swift`, `MailSearchTaskOwner.swift` | Attachment Q&A citation & redaction tests, FTS5 + semantic hybrid ranking tests, zero-network verification, performance benchmark |

---

## 11. Decisions Confirmed & Remaining Choices

### Confirmed
- **1-click inline approvals** (backed by `UndoQueue`) for reversible actions (Move to Spam + Block, Move to Trash, Archive, Label, Mark Read/Flag, Save Draft, Calendar duplicate removal); typed phrase (`DELETE N`) kept strictly for irreversible permanent delete.
- **Zero-network deterministic proactive briefing cards** enabled in both `TodayPageView` and `AssistantDestinationView` whenever local caches exist; AI-generated summaries/enrichments remain gated on opt-in zero-network on-device AI (`isOnDeviceZeroNetwork == true`).
- **Keep `Brev.app` App-Sandboxed** on macOS and use `brev-agent-bridge` (`0600` `AF_UNIX` + `getpeereid`) for local ACP CLIs.
- **Full scope approved** (Slices 1 through 8).

### Final pre-build decisions (defaults proposed)
1. **PR / stack shape:** Linear PR stack (1 PR per slice into `main` / parent slice, staying under `AGENTS.md`'s ~1,500-line guideline) vs committing all slices to `feat/expand-agent-harness` as one PR. *(Default: **Linear stack — 1 reviewable PR per slice**, starting with Slice 1 on `feat/expand-agent-harness`.)*
2. **External ACP/MCP access to Calendar, Tasks & Agent Memory:** Keep Mail tools as the default scope in Settings → Agent access, with **separate opt-in read-only toggles** for *(a)* Calendar & Tasks and *(b)* Agent Memory (both default **off**; built-in Assistant always has local access). *(Default: **Separate opt-in toggles, off by default**.)*
3. **ChatGPT OAuth Client ID (`oaiapp_`):** Wire official **"Sign in with ChatGPT"** OAuth 2.0 + PKCE behind a build-time constant (same pattern as Google/Microsoft OAuth in `Project.swift`) while shipping **Codex ACP (`codex-acp` / `codex app-server`)** immediately on macOS. *(Default: **Yes** — unless you already have an `oaiapp_` client ID ready to plug in.)*
