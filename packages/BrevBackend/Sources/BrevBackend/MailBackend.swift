/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

import Foundation

/// The body-cache policy for one folder in a source-wide retention pass.
public struct FolderBodyRetention: Sendable {
    /// Number of days to retain bodies, or nil for unlimited retention.
    public let days: Int?
    /// Whether bodies should be retained within the date window.
    public let keepsBodies: Bool

    /// Creates a policy from the user's folder retention settings.
    public init(days: Int?, keepsBodies: Bool) {
        self.days = days
        self.keepsBodies = keepsBodies
    }
}

/// Lets label-based stores apply all folder policies in one account scan.
public protocol SourceRetentionApplying: BackendExtensionService {
    /// Enforces the supplied policies, excluding user-pinned messages.
    func applyRetention(
        policies: [Folder.ID: FolderBodyRetention], sourceID: MailSourceID, keepingMessageIDs: Set<MessageHeader.ID>
    ) async throws
}

/// Provider-neutral marker for authentication/setup errors that may be
/// retried through a standards IMAP/XOAUTH2 connector when native APIs are
/// unavailable or administrator-blocked.
public protocol IMAPFallbackEligibleError: Error, Sendable {
    var isIMAPFallbackEligible: Bool { get }
}

/// Errors a `MailBackend` may throw. Backends translate provider-specific
/// failure modes onto these so the view layer doesn't grow
/// provider-specific error handling. Anything that doesn't fit becomes
/// `.backendSpecific` with an underlying error for logging.
public enum MailBackendError: Error, Sendable {
    case notConnected
    case authenticationRequired
    case notSupported(BackendCapabilities)
    case notFound(id: String)
    /// The server refused the action. `message` is the provider's own text and is
    /// shown only as a detail after a localized explanation.
    case permissionDenied(message: String)
    case quotaExceeded
    case rateLimited(retryAfter: TimeInterval?)
    /// The server can't be reached. `underlying` is shown as is, so pass a localized sentence.
    case network(underlying: String)
    /// The credential store can't be read right now (e.g. the system Keychain
    /// is locked before first unlock at launch). Distinct from
    /// `authenticationRequired` so callers retry instead of forcing re-sign-in.
    case credentialStoreUnavailable
    /// Anything else. `message` is shown as is, so pass a localized sentence and
    /// add raw provider text only as a detail within it.
    case backendSpecific(message: String)
}

/// Validation failures for a draft that must be fixed before sending.
public enum DraftValidationError: Error, LocalizedError, Sendable, Equatable {
    /// The draft has no To, Cc, or Bcc recipients.
    case missingRecipients
    /// The account can't send from the draft's `identityID`, or from its own address when that is `nil`.
    case senderUnavailable

    public var errorDescription: String? {
        switch self {
        case .missingRecipients:
            String(localized: "Add at least one recipient.", bundle: .module)
        case .senderUnavailable:
            String(
                localized: "This account can't send from the address the message had. Choose a sender under From and try again.",
                bundle: .module
            )
        }
    }
}

extension MailBackendError: LocalizedError {
    public var isNetwork: Bool {
        if case .network = self { return true }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            String(localized: "This account isn't connected.", bundle: .module)
        case .authenticationRequired:
            String(localized: "Sign in again to continue.", bundle: .module)
        case .notSupported:
            String(localized: "This account doesn't support that action.", bundle: .module)
        case .notFound:
            // The ID is Brev's own and says nothing to the reader.
            String(localized: "Brev can't find this any more. It may have been moved or deleted.", bundle: .module)
        case .permissionDenied(let message):
            if message.isEmpty {
                String(localized: "The mail server didn't allow this action.", bundle: .module)
            } else {
                String(localized: "The mail server didn't allow this action. \(message)", bundle: .module)
            }
        case .quotaExceeded:
            String(localized: "This mailbox is full.", bundle: .module)
        case .rateLimited(let retryAfter):
            if let retryAfter {
                String(
                    localized: "The mail server asked Brev to wait. Try again in \(Int(retryAfter.rounded())) seconds.",
                    bundle: .module
                )
            } else {
                String(localized: "The mail server asked Brev to wait. Try again later.", bundle: .module)
            }
        case .network(let underlying):
            underlying.isEmpty ? String(localized: "Brev couldn't reach the mail server.", bundle: .module) : underlying
        case .credentialStoreUnavailable:
            String(
                localized: "The keychain is locked, so Brev can't read your sign-in yet. Try again in a moment.",
                bundle: .module
            )
        case .backendSpecific(let message):
            message.isEmpty ? String(localized: "The mail account couldn't complete this action.", bundle: .module) : message
        }
    }
}

/// The surface every Brev backend exposes to the view layer.
///
/// View code (`apps/*`, `packages/BrevDesign/...`, future view-models)
/// always talks to this protocol — never to a concrete backend, never
/// to a Realm `Object`. See ADR-0001 and ADR-0028 invariants 1 / 2 / 5.
///
/// Implementations are reference types (`AnyObject`) so connection
/// state can be mutated internally. They are `Sendable` so view-models
/// can hold them across actors; the protocol contract is that all
/// mutating internal state is serialized inside the implementation.
public protocol MailBackend: AnyObject, Sendable {
    /// The account this backend is bound to. One backend instance per
    /// account; switching accounts means switching backends.
    var account: BrevAccount { get }

    /// What this backend supports. View code branches on capabilities,
    /// not on the concrete type.
    var capabilities: BackendCapabilities { get }

    /// Capability flags that overflow the fully-allocated 32-bit `capabilities`
    /// set. Defaults to empty; backends override to advertise extended
    /// features. See `BackendExtendedCapabilities` and ADR-0045.
    var extendedCapabilities: BackendExtendedCapabilities { get }

    // MARK: Lifecycle

    /// Open the connection — sign in, refresh tokens, prime any local
    /// cache. Throws `.authenticationRequired` if the user needs to
    /// re-auth.
    func connect() async throws

    /// Tear down the connection. Idempotent.
    func disconnect() async

    /// Forces deferred local-cache writes to durable storage. Called before
    /// process suspension or termination; providers that write through
    /// immediately rely on the default no-op.
    func flushLocalCaches() async

    /// Replay any mutations that were queued while the device was offline.
    ///
    /// Call this when network connectivity is restored. Backends that do not
    /// support offline mutation queuing provide a default no-op.
    func replayOfflineMutations() async

    // MARK: Mailboxes

    /// All mailboxes this account exposes.
    func mailboxes() async throws -> [Mailbox]

    /// The currently active mailbox.
    func currentMailbox() async throws -> Mailbox

    /// Switch the active mailbox.
    func switchMailbox(id: String) async throws

    // MARK: Folders

    /// All folders the user can see, with current counts. The order is
    /// backend-defined; view code is responsible for sorting / nesting.
    func folders() async throws -> [Folder]

    /// Locally cached folders with authoritative roles without requiring a live
    /// provider connection. Backends whose `folders()` requires an active
    /// connection override this to read their persisted folder/label catalog.
    func cachedFolders() async throws -> [Folder]

    /// Force a refresh of one folder's metadata + recent messages.
    func refresh(folder: Folder) async throws

    /// Create a folder. `parentID` is optional; `nil` creates a
    /// top-level custom folder.
    func createFolder(name: String, parentID: Folder.ID?) async throws -> Folder

    /// Rename an existing folder and return the updated folder.
    func renameFolder(id: Folder.ID, name: String) async throws -> Folder

    /// Delete a folder.
    func deleteFolder(id: Folder.ID) async throws

    /// Purge all messages from a folder (for example empty Trash/Spam).
    func flushFolder(id: Folder.ID) async throws

    /// Apply an offline-retention window to a folder's local cache by
    /// evicting message bodies that fall outside it. `retentionDays == nil`
    /// means no age cutoff; `keepsBodies == false` drops every cached body
    /// (Headers-only). Headers are preserved. Backends without a local body
    /// cache no-op. Plain `Int?`/`Bool` are used (not the BrevSettings enum)
    /// so this layer needs no dependency on the settings package.
    func applyRetention(folderID: Folder.ID, retentionDays: Int?, keepsBodies: Bool) async

    /// As `applyRetention(folderID:retentionDays:keepsBodies:)`, but never evicts a
    /// body whose message ID is in `keepingMessageIDs` — the per-message
    /// "keep offline" pins (#268). The default forwards to the pin-unaware sweep
    /// (ignoring pins); backends with a body cache override to honour them.
    func applyRetention(
        folderID: Folder.ID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async

    // MARK: Messages

    /// Headers for a single folder, sorted newest-first. `pageToken` is
    /// opaque; `nil` requests the first page. Returns the next page
    /// token (or `nil` when the folder is exhausted).
    func messages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?)

    /// Like `messages(in:pageToken:)` but does NOT mark the folder as the
    /// active folder for live (IDLE) watching. Use for bulk or background
    /// enumeration — local rules, import/export — that must not hijack the
    /// folder the user is currently viewing.
    /// Server-backed adapters enumerate server pages or throw; a partial offline
    /// cache must not be reported as the exhausted folder.
    func enumerateMessages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?)

    /// Full body for one message — HTML, plain text, attachment list.
    func body(for messageID: String) async throws -> MessageBody

    /// The message's raw RFC822 source. Cache-first: returns the cached source
    /// when present, otherwise fetches it over the existing connection and
    /// caches it — the same posture as `body(for:)`. Capability-gated by
    /// `BackendExtendedCapabilities.rawMessageSource`. See ADR-0045.
    func rawSource(for messageID: String) async throws -> String

    /// Original RFC message bytes, including MIME attachments and original encodings.
    /// Reconstructed text is not a valid fallback for this export contract.
    func rawMessageData(for messageID: String) async throws -> Data

    /// Download the bytes for an attachment. Backends without a
    /// dedicated download endpoint may throw `.notSupported`.
    func downloadAttachment(_ attachment: Attachment) async throws -> Data

    /// Toggle the read / unread flag.
    func setRead(_ isRead: Bool, for messageIDs: [String]) async throws

    /// Toggle the message flag.
    func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws

    /// Set (or clear, when `color` is `nil`) the flag color for messages.
    ///
    /// Capability-gated by `.flagColors` and surfaced through
    /// `BackendFeature.flagColors`. A non-nil color implies the message
    /// becomes flagged. Providers that can persist color (JMAP, IMAP with
    /// custom keywords) round-trip it as Apple-compatible keywords;
    /// providers that expose only a boolean flag set the boolean and
    /// store the color in Brev's local store. See ADR-0019.
    func setFlagColor(_ color: FlagColor?, for messageIDs: [String]) async throws

    /// Move messages between folders.
    func move(messageIDs: [String], to folder: Folder) async throws

    /// Copy messages into a folder, leaving the originals in place. Mirrors
    /// `move`. Capability-gated by `BackendExtendedCapabilities.messageCopy`.
    /// See ADR-0045.
    func copy(messageIDs: [String], to folder: Folder) async throws

    /// Delete messages. Implementations decide trash-vs-permanent based
    /// on the source folder.
    func delete(messageIDs: [String]) async throws

    // MARK: Drafts / send

    /// Persist a draft remotely (if supported) or just locally.
    func save(draft: Draft) async throws -> Draft

    /// Whether exactly this draft is stored on this device and listed in Drafts, so the
    /// compose window may close although `save` could not upload it. `false` unless the
    /// backend keeps failed uploads.
    func keepsLocalCopy(of draft: Draft) async -> Bool

    /// How many drafts and queued mail changes exist only on this device. Removing the account
    /// or signing out deletes them.
    func unsyncedChangeCount() async -> Int

    /// The backend's staged copy of a draft for `messageID`, when it keeps
    /// one (for example an IMAP draft saved on this device). `messageID` is
    /// the message header id shown in the drafts folder. `nil` means there is
    /// no staged copy — callers should rebuild the draft from the header and
    /// body instead.
    func draft(for messageID: String) async throws -> Draft?

    /// Upload an attachment for the given draft. Returns the
    /// backend-assigned attachment ID to include in `Draft.attachmentIDs`.
    func uploadAttachment(draftID: String, data: Data, filename: String, mimeType: String) async throws -> String

    /// Stage an inline image for the given draft and return its attachment ID.
    ///
    /// Unlike `uploadAttachment`, inline images are kept in-memory for the
    /// compose session; they are emitted as `multipart/related` parts during
    /// MIME construction. The returned ID must be included in
    /// `Draft.attachmentIDs` so `stagedAttachments(for:)` finds them at send
    /// time.
    ///
    /// - Parameters:
    ///   - draftID: The draft that owns this image.
    ///   - contentID: The RFC 2392 Content-ID (no angle brackets) used in
    ///     the `<img src="cid:…">` reference in the HTML body.
    ///   - filename: A display filename for the attachment part.
    ///   - mimeType: The image MIME type (e.g. `image/png`).
    ///   - data: The raw image bytes.
    /// - Returns: A backend-assigned attachment ID.
    func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> String

    /// Discard a draft.
    func discard(draftID: String) async throws

    /// Discard a composer draft with its last confirmed remote identity. A nil remote ID
    /// must never promote a failed first save's local staging ID to a server ID.
    ///
    /// `draftID` is always the composer's own. The account does not know it when the composer opened
    /// a draft that exists only on the server and never saved it. The server draft is then deleted,
    /// unless another draft on this device has that remote ID: another window has saved it, so this
    /// throws and deletes nothing.
    func discard(draftID: String, confirmedRemoteID: String?, sourceID: MailSourceID?) async throws

    /// Send a draft. Returns the resulting message id (or scheduled
    /// time, if the draft had `scheduledFor` set) plus non-fatal
    /// warnings for follow-up work that must not retry delivery.
    func send(draft: Draft) async throws -> SendResult

    // MARK: Aliases and server signatures — capability-gated

    /// Returns the server-side sender aliases for this account.
    ///
    /// Capability-gated by `BackendExtendedCapabilities.serverAliases`.
    /// Backends without the capability must throw `.notSupported`.
    func listAliases() async throws -> [ServerAlias]

    /// The identity to send with when nobody chose a sender and the account may not send from its own address.
    ///
    /// Put it in `Draft.identityID`, and show its address wherever the user can see the sender. `nil` means that
    /// the account's own address works, or that there is nothing to use instead.
    func fallbackIdentityID() async -> String?

    /// Returns the server-side signatures or signature templates.
    ///
    /// Capability-gated by `BackendExtendedCapabilities.serverSignatures`.
    /// Backends without the capability must throw `.notSupported`.
    func listServerSignatures() async throws -> [ServerSignature]

    // MARK: Junk / sender safety — capability-gated

    /// Mark messages as junk (isJunk = true) or not-junk (isJunk = false).
    ///
    /// Capability-gated by `.junkAPI`. Backends without the capability
    /// should throw `.notSupported`; the UI falls back to a folder-move
    /// to the spam folder via `move(messageIDs:to:)`.
    func setJunk(_ isJunk: Bool, for messageIDs: [String]) async throws

    /// Block the sender of a message via the provider's block list.
    ///
    /// Capability-gated by `.blockSender`. New messages from the blocked
    /// address are expected to stay out of the inbox after this call (Gmail
    /// files them into Trash, because its filters cannot file into Spam).
    /// View code must gate the action on the capability flag and display a
    /// confirmatory UI before calling.
    func blockSender(email: String) async throws

    // MARK: Search

    /// Search across folders. Backends with `.serverSideSearch` should
    /// hit their search endpoint; others scan a local index.
    func search(_ query: SearchQuery) async throws -> [MessageHeader]

    /// All locally cached headers for one folder, without connecting, fetching,
    /// or applying ordinary search result limits. Used by local condition evaluators.
    func cachedMessageHeaders(in folder: Folder, sourceID: MailSourceID) async throws -> [MessageHeader]

    /// Moves one source-folder batch and returns a source-bound safe reversal when supported.
    func moveWithUndo(messageIDs: [MessageHeader.ID], from sourceFolder: Folder, to destination: Folder,
                      sourceID: MailSourceID) async throws -> MailMoveUndo?

    // MARK: Cached attachment enumeration

    /// Returns attachment-bearing messages already present in Brev's local
    /// cache for the given folders, for the All Attachments view (#259/#264).
    ///
    /// Read-only and cache-only: implementations MUST NOT connect, fetch
    /// bodies, or download attachment bytes (ADR-0006, ADR-0041, ADR-0044).
    /// Folders or messages that are not cached are simply omitted; messages
    /// without attachments are excluded. Backends without a local body cache
    /// return an empty array via the default implementation, so any backend
    /// that gains a cache must override this to surface its attachments.
    func cachedAttachmentMessages(in folders: [Folder]) async -> [CachedAttachmentMessage]

    /// Source-scoped variant of `cachedAttachmentMessages(in:)`. Lets callers
    /// address a specific account/mailbox without relying on mutable active
    /// mailbox state. Same read-only, cache-only contract.
    func cachedAttachmentMessages(
        in folders: [Folder],
        sourceID: MailSourceID
    ) async -> [CachedAttachmentMessage]

    /// Visits cached messages one at a time, with backpressure and no network access.
    func visitCachedAttachmentMessages(
        in folders: [Folder], sourceID: MailSourceID, visit: (CachedAttachmentMessage) async -> Void
    ) async

    // MARK: Calendar — capability-gated

    /// Render an `ICS` attachment into a structured event. Backends
    /// without `.serverSideIcsRender` parse client-side.
    func calendarEvent(from attachmentID: String) async throws -> CalendarEvent

    /// Reply to a calendar invite. Backends with
    /// `.serverSideCalendarReply` POST the response to their server;
    /// others compose and send an iMIP REPLY.
    func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws

    // MARK: Change stream

    /// A bounded async stream of coarse change events. Cancelling the
    /// stream releases backend resources; multiple subscribers are
    /// supported by the implementation choosing whether to multiplex.
    func subscribeToChanges() -> AsyncStream<MailEvent>

    // MARK: Source-scoped operations

    /// Stable source identity for a mailbox exposed by this backend.
    func sourceID(for mailbox: Mailbox) -> MailSourceID

    /// Source-scoped variants let callers address multiple accounts
    /// and multiple mailboxes without relying on mutable active
    /// mailbox state.
    func folders(in sourceID: MailSourceID) async throws -> [Folder]
    /// Source-scoped locally cached folders without requiring a live connection.
    func cachedFolders(in sourceID: MailSourceID) async throws -> [Folder]
    func refresh(folder: Folder, in sourceID: MailSourceID) async throws
    func applyRetention(
        folderID: Folder.ID,
        sourceID: MailSourceID,
        retentionDays: Int?,
        keepsBodies: Bool
    ) async throws
    /// Pin-aware form of the source-scoped sweep (#268). Declared here, not only in the
    /// extension, so a call through `any MailBackend` reaches a backend's own version
    /// instead of the default that switches the active mailbox first (#281).
    func applyRetention(
        folderID: Folder.ID,
        sourceID: MailSourceID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async throws
    func createFolder(
        name: String,
        parentID: Folder.ID?,
        sourceID: MailSourceID
    ) async throws -> Folder
    func renameFolder(
        id: Folder.ID,
        name: String,
        sourceID: MailSourceID
    ) async throws -> Folder
    func deleteFolder(id: Folder.ID, sourceID: MailSourceID) async throws
    func flushFolder(id: Folder.ID, sourceID: MailSourceID) async throws
    func messages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?)
    func enumerateMessages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?)
    func body(for messageID: String, sourceID: MailSourceID) async throws -> MessageBody
    func rawSource(for messageID: String, sourceID: MailSourceID) async throws -> String
    /// Original message bytes within an explicitly owned mailbox.
    func rawMessageData(for messageID: String, sourceID: MailSourceID) async throws -> Data
    func downloadAttachment(_ attachment: Attachment, sourceID: MailSourceID) async throws -> Data
    func setRead(_ isRead: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws
    func setFlagged(_ isFlagged: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws
    func setFlagColor(_ color: FlagColor?, for messageIDs: [String], sourceID: MailSourceID) async throws
    func move(messageIDs: [String], to folder: Folder, sourceID: MailSourceID) async throws
    func copy(messageIDs: [String], to folder: Folder, sourceID: MailSourceID) async throws
    func delete(messageIDs: [String], sourceID: MailSourceID) async throws
    func save(draft: Draft, sourceID: MailSourceID) async throws -> Draft
    /// Source-scoped variant of `draft(for:)`.
    func draft(for messageID: String, sourceID: MailSourceID) async throws -> Draft?
    func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String,
        sourceID: MailSourceID
    ) async throws -> String
    func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data,
        sourceID: MailSourceID
    ) async throws -> String
    func discard(draftID: String, sourceID: MailSourceID) async throws
    func send(draft: Draft, sourceID: MailSourceID) async throws -> SendResult
    func setJunk(_ isJunk: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws
    func blockSender(email: String, sourceID: MailSourceID) async throws
    func search(_ query: SearchQuery, sourceID: MailSourceID) async throws -> [MessageHeader]
    func calendarEvent(from attachmentID: String, sourceID: MailSourceID) async throws -> CalendarEvent
    func replyToCalendarInvite(
        messageID: String,
        response: AttendeeState,
        sourceID: MailSourceID
    ) async throws

    // MARK: Optional provider extensions

    /// Optional provider services for features outside core mail.
    ///
    /// Call sites must still gate on `BackendFeature` support and must
    /// tolerate `nil`; unsupported providers should never be reached
    /// through concrete backend type checks.
    func extensionService<Service>(_ type: Service.Type) -> Service?

    /// Injects a contact lookup provider. No-op by default; override in
    /// backends that support contact lookup.
    func setContactLookupProvider(_ provider: (any ContactLookupProviding)?)
}

/// Optional, read-only access to a saved draft's complete locally staged payloads.
/// Discover through `extensionService`; never connect, fetch, download or re-stage.
public protocol LocalDraftAttachmentProviding: Sendable {
    /// Returns all canonical draft payloads in ID order, or throws if any is unavailable.
    func localDraftAttachments(for draft: Draft) async throws -> [MIMEMessageAttachment]
    /// Validates the owning account/mailbox before resolving any local staging IDs.
    func localDraftAttachments(for draft: Draft, sourceID: MailSourceID) async throws -> [MIMEMessageAttachment]
}

/// Maps a Drafts-folder message to the provider's draft identity, for providers
/// where the two differ (ADR-0093). May contact the provider; call it only when
/// the user explicitly opens a Draft.
public protocol DraftIdentityResolving: Sendable {
    /// Returns the provider draft ID, or nil when the message is no longer a draft.
    func remoteDraftID(forMessageID messageID: String, sourceID: MailSourceID?) async throws -> String?
}

/// Default implementations so existing backends compile without
/// implementing new optional surface immediately. Concrete backends
/// that can satisfy the call should override.
public extension MailBackend {
    func replayOfflineMutations() async {}

    func flushLocalCaches() async {}

    /// Backends without a header cache cannot enumerate saved-view candidates.
    func cachedMessageHeaders(in folder: Folder, sourceID: MailSourceID) async throws -> [MessageHeader] {
        throw MailBackendError.notSupported(capabilities)
    }

    /// Default: no staged drafts to reopen.
    func draft(for messageID: String) async throws -> Draft? {
        _ = messageID
        return nil
    }

    /// Default: no staged drafts to reopen.
    func draft(for messageID: String, sourceID: MailSourceID) async throws -> Draft? {
        _ = messageID
        _ = sourceID
        return nil
    }

    /// Legacy adapters still move mail, but never invent destination identities for Undo.
    func moveWithUndo(messageIDs: [MessageHeader.ID], from sourceFolder: Folder, to destination: Folder,
                      sourceID: MailSourceID) async throws -> MailMoveUndo? {
        try await move(messageIDs: messageIDs, to: destination, sourceID: sourceID)
        return nil
    }

    /// Default: no local body cache to prune, so retention is a no-op.
    /// Backends with a body cache (IMAP) override to evict bodies.
    func applyRetention(folderID: Folder.ID, retentionDays: Int?, keepsBodies: Bool) async {
        _ = folderID
        _ = retentionDays
        _ = keepsBodies
    }

    /// Default: ignore the "keep offline" pins and run the standard sweep.
    /// Backends with a body cache (IMAP) override to exempt `keepingMessageIDs`.
    func applyRetention(
        folderID: Folder.ID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async {
        _ = keepingMessageIDs
        await applyRetention(folderID: folderID, retentionDays: retentionDays, keepsBodies: keepsBodies)
    }

    func createFolder(name: String, parentID: Folder.ID?) async throws -> Folder {
        _ = name
        _ = parentID
        throw MailBackendError.notSupported(.folderCreate)
    }

    func renameFolder(id: Folder.ID, name: String) async throws -> Folder {
        _ = id
        _ = name
        throw MailBackendError.notSupported(.folderRename)
    }

    func deleteFolder(id: Folder.ID) async throws {
        _ = id
        throw MailBackendError.notSupported(.folderDelete)
    }

    func flushFolder(id: Folder.ID) async throws {
        _ = id
        throw MailBackendError.notSupported(.folderFlush)
    }

    func setFlagColor(_ color: FlagColor?, for messageIDs: [String]) async throws {
        _ = color
        _ = messageIDs
        throw MailBackendError.notSupported(.flagColors)
    }

    func downloadAttachment(_ attachment: Attachment) async throws -> Data {
        _ = attachment
        throw MailBackendError.notSupported(capabilities)
    }

    func uploadAttachment(draftID: String, data: Data, filename: String, mimeType: String) async throws -> String {
        throw MailBackendError.notSupported(capabilities)
    }

    func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> String {
        throw MailBackendError.notSupported(capabilities)
    }

    func listAliases() async throws -> [ServerAlias] {
        throw MailBackendError.notSupported(capabilities)
    }

    func fallbackIdentityID() async -> String? { nil }

    func listServerSignatures() async throws -> [ServerSignature] {
        throw MailBackendError.notSupported(capabilities)
    }

    func setJunk(_ isJunk: Bool, for messageIDs: [String]) async throws {
        _ = isJunk
        _ = messageIDs
        throw MailBackendError.notSupported(.junkAPI)
    }

    func blockSender(email: String) async throws {
        _ = email
        throw MailBackendError.notSupported(.blockSender)
    }

    var extendedCapabilities: BackendExtendedCapabilities { [] }

    /// Whether `MessageHeader.threadID` groups a conversation on this backend,
    /// however the grouping is produced. Threading UI branches on this rather
    /// than on either capability flag alone, so a server-threaded provider and
    /// a standards IMAP account behave identically (ADR-0020, ADR-0052).
    var groupsMessagesIntoThreads: Bool {
        capabilities.contains(.serverSideThreading)
            || extendedCapabilities.contains(.clientSideThreading)
    }

    func copy(messageIDs: [String], to folder: Folder) async throws {
        _ = messageIDs
        _ = folder
        throw MailBackendError.notSupported(capabilities)
    }

    func rawSource(for messageID: String) async throws -> String {
        _ = messageID
        throw MailBackendError.notSupported(capabilities)
    }

    /// Backends must provide original bytes; text-only source is insufficient for export.
    func rawMessageData(for messageID: String) async throws -> Data {
        throw MailBackendError.notSupported(capabilities)
    }

    /// Default: no local body cache, so there are no cached attachments to
    /// enumerate. Backends with a body cache (IMAP) override to read it.
    func cachedAttachmentMessages(in folders: [Folder]) async -> [CachedAttachmentMessage] {
        _ = folders
        return []
    }

    /// Default: ignore the source scope and defer to the single-account
    /// variant. Backends that can address multiple sources override both.
    func cachedAttachmentMessages(
        in folders: [Folder],
        sourceID: MailSourceID
    ) async -> [CachedAttachmentMessage] {
        _ = sourceID
        return await cachedAttachmentMessages(in: folders)
    }

    /// Compatibility for stores that expose only the cache-only array API.
    func visitCachedAttachmentMessages(
        in folders: [Folder], sourceID: MailSourceID, visit: (CachedAttachmentMessage) async -> Void
    ) async {
        for message in await cachedAttachmentMessages(in: folders, sourceID: sourceID) {
            guard !Task.isCancelled else { return }
            await visit(message)
        }
    }

    /// Matched attachment names for results that hit only the local
    /// attachment-content index (ADR-0078 §5). Backends without an attachment
    /// index return empty.
    func matchedAttachmentNames(
        matching query: SearchQuery,
        account: BrevAccount,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String] {
        _ = query
        _ = account
        _ = messageIDs
        return [:]
    }

    /// Size in bytes of the local attachment-content index for this account
    /// (ADR-0078). Backends without an index return 0.
    func attachmentIndexBytes() async -> Int { 0 }

    /// Rebuilds the local attachment index from already-cached sources.
    /// Default is a no-op for backends without `.localAttachmentIndex`.
    func rebuildAttachmentIndex() async {}

    /// Removes all local attachment-index rows and stops indexing. Default
    /// is a no-op for backends without `.localAttachmentIndex`.
    func removeAttachmentIndex() async {}

    func extensionService<Service>(_ type: Service.Type) -> Service? {
        _ = type
        return nil
    }

    func setContactLookupProvider(_ provider: (any ContactLookupProviding)?) {
        _ = provider
    }

    /// All mailboxes this account exposes. Default: a single
    /// synthesized mailbox derived from the account.
    func mailboxes() async throws -> [Mailbox] {
        [
            Mailbox(
                id: account.id,
                email: account.emailAddress,
                displayName: account.displayName,
                isPrimary: true
            )
        ]
    }

    /// The currently active mailbox. Default: the first entry from
    /// `mailboxes()`.
    func currentMailbox() async throws -> Mailbox {
        let all = try await mailboxes()
        guard let first = all.first else {
            throw MailBackendError.notFound(id: account.id)
        }
        return first
    }

    /// Switch the active mailbox. Default: throws `.notSupported`.
    func switchMailbox(id: String) async throws {
        _ = id
        throw MailBackendError.notSupported(capabilities)
    }

    /// Stable source identity for a mailbox exposed by this backend.
    func sourceID(for mailbox: Mailbox) -> MailSourceID {
        MailSourceID(accountID: account.id, mailboxID: mailbox.id)
    }

    /// Source-scoped variants let callers address multiple accounts
    /// and multiple mailboxes without relying on mutable active
    /// mailbox state. Backends should override these when they can
    /// read a mailbox directly; the default preserves compatibility
    /// by switching to the requested mailbox first.
    func folders(in sourceID: MailSourceID) async throws -> [Folder] {
        try await selectSourceIfNeeded(sourceID)
        return try await folders()
    }

    func cachedFolders() async throws -> [Folder] {
        try await folders()
    }

    func cachedFolders(in sourceID: MailSourceID) async throws -> [Folder] {
        try await folders(in: sourceID)
    }

    func refresh(folder: Folder, in sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await refresh(folder: folder)
    }

    func applyRetention(
        folderID: Folder.ID,
        sourceID: MailSourceID,
        retentionDays: Int?,
        keepsBodies: Bool
    ) async throws {
        try await selectSourceIfNeeded(sourceID)
        await applyRetention(
            folderID: folderID,
            retentionDays: retentionDays,
            keepsBodies: keepsBodies
        )
    }

    /// Source-scoped pin-aware retention (#268): selects the source, then runs
    /// the sweep exempting `keepingMessageIDs`.
    func applyRetention(
        folderID: Folder.ID,
        sourceID: MailSourceID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async throws {
        try await selectSourceIfNeeded(sourceID)
        await applyRetention(
            folderID: folderID,
            retentionDays: retentionDays,
            keepsBodies: keepsBodies,
            keepingMessageIDs: keepingMessageIDs
        )
    }

    func createFolder(
        name: String,
        parentID: Folder.ID?,
        sourceID: MailSourceID
    ) async throws -> Folder {
        try await selectSourceIfNeeded(sourceID)
        return try await createFolder(name: name, parentID: parentID)
    }

    func renameFolder(
        id: Folder.ID,
        name: String,
        sourceID: MailSourceID
    ) async throws -> Folder {
        try await selectSourceIfNeeded(sourceID)
        return try await renameFolder(id: id, name: name)
    }

    func deleteFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await deleteFolder(id: id)
    }

    func flushFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await flushFolder(id: id)
    }

    func messages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await selectSourceIfNeeded(sourceID)
        return try await messages(in: folder, pageToken: pageToken)
    }

    /// Default forwards to `messages(in:pageToken:)`; backends with live folder
    /// tracking (IMAP IDLE) override to skip the active-folder side effect.
    func enumerateMessages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        try await messages(in: folder, pageToken: pageToken)
    }

    func enumerateMessages(
        in folder: Folder,
        sourceID: MailSourceID,
        pageToken: String?
    ) async throws -> (headers: [MessageHeader], nextPageToken: String?) {
        try await selectSourceIfNeeded(sourceID)
        return try await enumerateMessages(in: folder, pageToken: pageToken)
    }

    func body(for messageID: String, sourceID: MailSourceID) async throws -> MessageBody {
        try await selectSourceIfNeeded(sourceID)
        return try await body(for: messageID)
    }

    func rawSource(for messageID: String, sourceID: MailSourceID) async throws -> String {
        try await selectSourceIfNeeded(sourceID)
        return try await rawSource(for: messageID)
    }

    /// Default mailbox routing for backends that implement original source export.
    func rawMessageData(for messageID: String, sourceID: MailSourceID) async throws -> Data {
        try await selectSourceIfNeeded(sourceID)
        return try await rawMessageData(for: messageID)
    }

    func downloadAttachment(_ attachment: Attachment, sourceID: MailSourceID) async throws -> Data {
        try await selectSourceIfNeeded(sourceID)
        return try await downloadAttachment(attachment)
    }

    func setRead(_ isRead: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await setRead(isRead, for: messageIDs)
    }

    func setFlagged(_ isFlagged: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await setFlagged(isFlagged, for: messageIDs)
    }

    func setFlagColor(_ color: FlagColor?, for messageIDs: [String], sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await setFlagColor(color, for: messageIDs)
    }

    func move(messageIDs: [String], to folder: Folder, sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await move(messageIDs: messageIDs, to: folder)
    }

    func copy(messageIDs: [String], to folder: Folder, sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await copy(messageIDs: messageIDs, to: folder)
    }

    func delete(messageIDs: [String], sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await delete(messageIDs: messageIDs)
    }

    func save(draft: Draft, sourceID: MailSourceID) async throws -> Draft {
        try await selectSourceIfNeeded(sourceID)
        return try await save(draft: draft)
    }

    func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String,
        sourceID: MailSourceID
    ) async throws -> String {
        try await selectSourceIfNeeded(sourceID)
        return try await uploadAttachment(
            draftID: draftID,
            data: data,
            filename: filename,
            mimeType: mimeType
        )
    }

    func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data,
        sourceID: MailSourceID
    ) async throws -> String {
        try await selectSourceIfNeeded(sourceID)
        return try await stageInlineAttachment(
            draftID: draftID,
            contentID: contentID,
            filename: filename,
            mimeType: mimeType,
            data: data
        )
    }

    func keepsLocalCopy(of _: Draft) async -> Bool { false }

    func unsyncedChangeCount() async -> Int { 0 }

    func discard(draftID: String, confirmedRemoteID: String?, sourceID: MailSourceID?) async throws {
        func stored(_ id: String) async throws -> Draft? {
            guard let sourceID else { return try await draft(for: id) }
            return try await draft(for: id, sourceID: sourceID)
        }
        var draftID = draftID
        if let confirmedRemoteID, try await stored(draftID) == nil {
            guard try await stored(confirmedRemoteID) == nil else { throw MailBackendError.notFound(id: draftID) }
            draftID = confirmedRemoteID
        }
        if let sourceID {
            try await discard(draftID: draftID, sourceID: sourceID)
        } else {
            try await discard(draftID: draftID)
        }
    }

    func discard(draftID: String, sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await discard(draftID: draftID)
    }

    func send(draft: Draft, sourceID: MailSourceID) async throws -> SendResult {
        try await selectSourceIfNeeded(sourceID)
        return try await send(draft: draft)
    }

    func setJunk(_ isJunk: Bool, for messageIDs: [String], sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await setJunk(isJunk, for: messageIDs)
    }

    func blockSender(email: String, sourceID: MailSourceID) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await blockSender(email: email)
    }

    func search(_ query: SearchQuery, sourceID: MailSourceID) async throws -> [MessageHeader] {
        try await selectSourceIfNeeded(sourceID)
        return try await search(query)
    }

    func calendarEvent(from attachmentID: String, sourceID: MailSourceID) async throws -> CalendarEvent {
        try await selectSourceIfNeeded(sourceID)
        return try await calendarEvent(from: attachmentID)
    }

    func replyToCalendarInvite(
        messageID: String,
        response: AttendeeState,
        sourceID: MailSourceID
    ) async throws {
        try await selectSourceIfNeeded(sourceID)
        try await replyToCalendarInvite(messageID: messageID, response: response)
    }

    private func selectSourceIfNeeded(_ sourceID: MailSourceID) async throws {
        guard sourceID.accountID == account.id else {
            throw MailBackendError.notFound(id: sourceID.accountID)
        }
        if let current = try? await currentMailbox(),
           current.id == sourceID.mailboxID {
            return
        }
        try await switchMailbox(id: sourceID.mailboxID)
    }
}
