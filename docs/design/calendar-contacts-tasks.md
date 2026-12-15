# Calendar, Contacts & Tasks

> Consolidates former ADRs `0007`, `0072`, `0084`, and `0089`.

## Scope & Architecture

Brev integrates provider-neutral **Calendar**, **Contacts**, and **Tasks** inside `packages/BrevCalendar/` for connected **Google** (Calendar, People, Tasks) and **standards-based DAV** (CalDAV / CardDAV) sources. All sources are explicit opt-in, cached locally, and rendered via capability flags—never provider type-checks.

- **Mail invitations (iMIP, RFC 6047):** `BrevCalendar` parses `.ics` attachments (`METHOD:REQUEST`, RFC 5545 line-unfolding, UTC/floating/all-day, `ORGANIZER`/`ATTENDEE`) and renders an inline RSVP banner in the reader (Accept / Maybe / Decline gated on `serverSideCalendarReply` or configured CalDAV invite write) plus one-off "Create Meeting from Message" EventKit handoff.
- **Main window** — The window switcher opens Calendar, Contacts and Tasks in place. Connected services keep search in the list pane. On iPhone with iOS 26 or later a toolbar button opens the search field. Mac has a toolbar fallback when the list is hidden. The list opens alongside the detail on a wide iPad. Duo uses the same divider and switcher position as Mail, including when opened flat. Setup uses a single pane without a sidebar toggle. On Mac, the calendar grid takes most of a wide window. Agenda, Contacts and Tasks share more space with the detail pane, where a bounded text width keeps long fields readable. The window owns the active section and keeps mail selection and drafts across switches. Mac users can still open auxiliary windows from Window. Opening an organizer during a docked Mac reply uses an auxiliary window to keep the draft mounted. Editing requires a writable source and separate consent. The three detail views share Edit, Delete and Copy Link actions. Delete requires confirmation, including the recurring scope for calendar events.
- **Lists** — Contacts uses a continuous directory with a jump menu from 20 people across multiple letter groups. Tasks groups by date by default, with a list grouping option. Completion, reopening and undo use the same write permissions as editing. The selection button stays available for read-only tasks.
- **Calendar time format** is a device-local display preference. System respects the current locale. The 24-hour and 12-hour options override only the hour cycle for Calendar, mail invitations and the Today schedule. The grid, accessibility labels and event ranges use the same display calendar. Floating all-day dates stay pinned to UTC.
- **System calendars:** Device-local Apple EventKit calendars are not browsed inside Brev; EventKit stays scoped to one-off message-to-event creation.

## Sync & Authoring Rules

- **Setup and sync** — After new mailbox setup, users can keep mail only or connect each service separately. Gmail API accounts use incremental Google authorization. IMAP and JMAP users can supply separate credentials for compatible DAV servers. Setup and Settings disclose on-device caching, an immediate read and background sync on the mail fetch schedule before connecting a source. Reconnecting or retrying keeps existing sync and editing choices. Restoring mail does not repeat setup. Sync retries failed collection discovery only when there are no cached collections, including hidden ones.
- **Discovery and consent** — CalDAV/CardDAV supports RFC 6764 `.well-known` discovery and manual URLs with `PROPFIND` principal/collection discovery. Google requests `calendar.readonly`, `contacts.readonly` or `tasks.readonly` for the chosen service. Editing requires a separate opt-in and, for Google, the corresponding write scope.
- **Precondition-safe writes:** Every create/edit/delete carries ETag preconditions (`If-Match` / `If-None-Match`), merges CardDAV vCard edits into stored raw payloads so unknown fields survive intact, and surfaces 412 conflicts clearly for user resolution.
- **Google Drive attachments:** Opt-in `drive.file` picker/save integration lets users attach Drive files or save mail/event attachments to Drive without sending file bytes to the calendar server.

## Bounded Calendar Recurrence Projection

- Recurring `VEVENT` rules (`RRULE`, `RDATE`, `EXDATE`, and `RECURRENCE-ID` exception instances) are expanded deterministically over a **bounded visible query window** rather than materializing unbounded infinite series into storage.
- The event editor and detail surface support **this event only**, **this and future events**, and **all events** edits and deletes across all projected occurrences:
  - **CalDAV:** single-occurrence deletes add `EXDATE` matching the master's value type (`VALUE=DATE`, `TZID`, or UTC) and remove any detached `RECURRENCE-ID` subcomponent for that timestamp; single-occurrence edits upsert a detached `RECURRENCE-ID` `VEVENT` carrying the master `UID`, clear any conflicting `EXDATE`, and preserve unrelated sibling exceptions, `VTIMEZONE` blocks, and unknown RFC 5545 properties under `If-Match` preconditions.
  - **Google Calendar:** single-occurrence edits and deletes target the concrete recurring instance ID (`<masterEventId>_<YYYYMMDDTHHMMSSZ>` or `<masterEventId>_<YYYYMMDD>` for all-day / existing detached exception ID) via the instance `PATCH` / `DELETE` endpoints with `If-Match` ETag preconditions and record cancelled instance markers locally so projection stays accurate immediately.

## Offline PIM Write Queue

- Calendar event (including single-occurrence), Contact, and Task creates, edits, moves, and deletes that fail due to offline/unreachable transport errors are captured in `PIMOfflineWriteQueue` (file-backed per `sourceID` under `<sourceID>/write-queue/` with iOS `completeFileProtectionUntilFirstUserAuthentication` data protection; never queuing auth, 400 validation, or read-only errors).
- Optimistic local cache updates apply immediately with a **Pending sync** badge and inline queue status banner across Calendar, Contacts, and Tasks.
- `PIMOfflineWriteReplayer` replays queued writes in strict FIFO order per source on network reconnect (`AppSession.replayOfflineMutationsForAllBackends`) and before scheduled or manual PIM syncs, propagating re-keyed IDs and refreshed ETags across chained operations, purging per-source queues on source removal (`clearPendingWrites(for:)`), and surfacing HTTP 412 precondition conflicts as `PIMOfflineWriteConflict` entries with explicit **Retry** and **Discard** actions so user edits are never silently lost.
