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

/// Marker for optional provider services that sit beside core mail.
///
/// Views should ask for these only after checking a matching capability
/// or `BackendFeature` support state.
public protocol BackendExtensionService: Sendable {}

/// A provider's cached sending identities for the reader. Only expose this
/// service when the account supports saving and sending a reply. Reading it
/// must never cause a network request.
public struct QuickReplySenders: BackendExtensionService {
    /// Addresses the provider has authorized for automatic sender selection.
    public let aliases: [ServerAlias]
    /// Required when the account cannot send from its own address.
    public let fallback: ServerAlias?

    /// Creates a snapshot of the available identities for this account.
    public init(aliases: [ServerAlias] = [], fallback: ServerAlias? = nil) {
        self.aliases = aliases
        self.fallback = fallback
    }
}

/// Auto-reply fields a provider stores, so the UI hides the ones it would drop.
public struct AutoReplyFeatures: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    /// Creates a feature set from its raw bits.
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The reply has its own subject line.
    public static let subject = AutoReplyFeatures(rawValue: 1 << 0)
    /// The reply is active between a start and an end date.
    public static let schedule = AutoReplyFeatures(rawValue: 1 << 1)
    /// The reply is sent only on chosen weekdays.
    public static let weekdayRecurrence = AutoReplyFeatures(rawValue: 1 << 2)
    /// Chosen recipients are skipped.
    public static let excludedRecipients = AutoReplyFeatures(rawValue: 1 << 3)
    /// People who already got the reply can be made to get it again.
    public static let counterReset = AutoReplyFeatures(rawValue: 1 << 4)
}

public protocol AutoReplyManaging: BackendExtensionService {
    /// What this provider's auto-reply can do. Defaults to dates, weekday repeats, skipped
    /// recipients and a counter that can be reset, without a subject.
    var autoReplyFeatures: AutoReplyFeatures { get }
    func vacationResponderSettings(
        for sourceID: MailSourceID
    ) async throws -> [VacationResponderSettings]

    func saveVacationResponder(
        _ draft: VacationResponderDraft,
        sourceID: MailSourceID
    ) async throws -> VacationResponderSettings

    func deleteVacationResponder(id: String, sourceID: MailSourceID) async throws
    func resetVacationResponderCounter(id: String, sourceID: MailSourceID) async throws
}

public extension AutoReplyManaging {
    var autoReplyFeatures: AutoReplyFeatures { [.schedule, .weekdayRecurrence, .excludedRecipients, .counterReset] }
}

/// Rule fields a provider stores, so the UI hides the ones it would drop.
public struct ServerRuleFeatures: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    /// Creates a feature set from its raw bits.
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Rules keep a user-chosen name.
    public static let names = ServerRuleFeatures(rawValue: 1 << 0)
    /// Rules can be turned off without being deleted.
    public static let disabling = ServerRuleFeatures(rawValue: 1 << 1)
    /// Rules can add and remove labels, and look for mail with a search.
    public static let labels = ServerRuleFeatures(rawValue: 1 << 2)
}

public protocol ServerRuleManaging: BackendExtensionService {
    /// Which rule fields this provider stores. Defaults to names and on/off state.
    var ruleFeatures: ServerRuleFeatures { get }
    func serverRules(for sourceID: MailSourceID) async throws -> [ServerRule]
    func saveServerRule(_ rule: ServerRule, sourceID: MailSourceID) async throws -> ServerRule
    func deleteServerRule(id: String, sourceID: MailSourceID) async throws
    func reorderServerRules(ids: [String], sourceID: MailSourceID) async throws
}

public extension ServerRuleManaging {
    var ruleFeatures: ServerRuleFeatures { [.names, .disabling] }
}

/// Syncs Brev's local rules to a Brev-owned server-side Sieve script.
///
/// This is intentionally narrower than `ServerRuleManaging`: ManageSieve does
/// not imply Brev can safely list, edit, or reorder arbitrary server scripts.
/// Callers invoke this only after a user action and a matching `.manageSieve`
/// capability, per ADR-0032.
public protocol ManageSieveRuleSyncing: BackendExtensionService {
    func syncLocalRulesToServer(
        _ rules: [ServerRule],
        sourceID: MailSourceID,
        scriptName: String
    ) async throws -> SieveScriptPlan
}

public extension ManageSieveRuleSyncing {
    func syncLocalRulesToServer(
        _ rules: [ServerRule],
        sourceID: MailSourceID
    ) async throws -> SieveScriptPlan {
        try await syncLocalRulesToServer(
            rules,
            sourceID: sourceID,
            scriptName: "brev-rules"
        )
    }
}

public struct ContactLookupQuery: Sendable, Hashable, Codable {
    public let text: String
    public let sourceID: MailSourceID
    public let limit: Int

    public init(text: String, sourceID: MailSourceID, limit: Int = 8) {
        self.text = text
        self.sourceID = sourceID
        self.limit = limit
    }
}

public struct ContactLookupResult: Sendable, Hashable, Codable, Identifiable {
    public let id: String
    public let displayName: String?
    public let email: String
    public let sourceID: MailSourceID
    /// Human-readable origin of the match (the PIM source's display
    /// name, "Contacts", ...). Nil keeps the caller's generic label.
    public let sourceLabel: String?

    public init(
        id: String,
        displayName: String? = nil,
        email: String,
        sourceID: MailSourceID,
        sourceLabel: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.email = email
        self.sourceID = sourceID
        self.sourceLabel = sourceLabel
    }
}

public protocol ContactLookupProviding: BackendExtensionService {
    func contacts(matching query: ContactLookupQuery) async throws -> [ContactLookupResult]
}

public protocol CachedMessageHeaderProviding: BackendExtensionService {
    func cachedMessageHeader(
        messageID: MessageHeader.ID,
        folderID: Folder.ID
    ) async -> MessageHeader?

    /// Returns the cached headers for `messageIDs` in one folder, keyed by message ID. IDs without a
    /// cached row are left out. Providers with a local store answer this with one batched read. The
    /// default asks for one header at a time.
    func cachedMessageHeaders(
        messageIDs: [MessageHeader.ID],
        folderID: Folder.ID
    ) async -> [MessageHeader.ID: MessageHeader]

    /// Returns message IDs observed as fresh incremental deliveries by the provider
    /// at or after `since`, excluding initial backfill. Default returns empty.
    func freshDeliveryMessageIDs(since: Date) async -> Set<MessageHeader.ID>
}

public extension CachedMessageHeaderProviding {
    func cachedMessageHeaders(
        messageIDs: [MessageHeader.ID],
        folderID: Folder.ID
    ) async -> [MessageHeader.ID: MessageHeader] {
        var found: [MessageHeader.ID: MessageHeader] = [:]
        for messageID in messageIDs where found[messageID] == nil {
            guard !Task.isCancelled else { break }
            found[messageID] = await cachedMessageHeader(messageID: messageID, folderID: folderID)
        }
        return found
    }

    func freshDeliveryMessageIDs(since: Date) async -> Set<MessageHeader.ID> {
        _ = since
        return []
    }
}

/// Adds or removes provider labels on messages. Offered only by backends that
/// advertise `BackendCapabilities.labels` (Gmail `X-GM-LABELS` over IMAP);
/// views resolve it through `MailBackend.extensionService(_:)` and never
/// branch on the backend type (ADR-0028 invariant 2).
public protocol MessageLabelManaging: BackendExtensionService {
    /// Applies (`isEnabled == true`) or removes `labels` on `messageIDs`.
    /// `MessageHeader.labels` on cached headers is updated in place.
    func setLabels(
        _ labels: [String],
        isEnabled: Bool,
        for messageIDs: [MessageHeader.ID],
        sourceID: MailSourceID?
    ) async throws
}

public struct MailImportSummary: Sendable, Hashable, Codable {
    public let importedCount: Int
    public let errors: [String]

    public init(importedCount: Int, errors: [String] = []) {
        self.importedCount = importedCount
        self.errors = errors
    }
}

public protocol MailImporting: BackendExtensionService {
    func importMessages(_ messages: [ImportedMessage], into folder: Folder) async throws -> MailImportSummary
}

/// Read-only availability information for an account's cached mailbox.
public protocol MailboxAvailabilityProviding: BackendExtensionService {
    /// Earliest instant a remote operation may be attempted again, or nil when unrestricted.
    var retryAvailableAt: Date? { get }
    /// True until the provider has confirmed that the local folder contains every page.
    func hasIncompleteCache(in folder: Folder) -> Bool
}

public protocol SyncHealthReporting: BackendExtensionService {
    func syncHealth(for sourceID: MailSourceID) async -> AccountSyncHealth
}

public protocol SyncConflictReviewing: BackendExtensionService {
    func syncConflicts(for sourceID: MailSourceID) async throws -> [MutationConflict]
}

public protocol SyncHealthRepairing: BackendExtensionService {
    func retrySync(for sourceID: MailSourceID) async throws
    func retryConflict(id: UUID, sourceID: MailSourceID) async throws
    func rebuildSearchIndex(for sourceID: MailSourceID) async throws
    func resetLocalCacheAndIndex(for sourceID: MailSourceID) async throws
    func clearSyncConflicts(for sourceID: MailSourceID) async throws
}

public protocol MailboxBackgroundRefreshing: BackendExtensionService {
    func refreshMailbox(for sourceID: MailSourceID) async throws
}

/// Exposes the per-conflict replay conflict list and lets the user dismiss
/// individual conflicts or all at once.
///
/// Backends that track `MutationConflict` records should implement this so
/// the Settings sync-health panel can show actionable details instead of
/// only a raw count. See ADR-0022.
public protocol SyncConflictManaging: BackendExtensionService {
    /// Returns all undismissed replay conflicts for `sourceID` in
    /// descending detection order (newest first).
    func replayConflicts(for sourceID: MailSourceID) async -> [ReplayConflict]
    /// Removes the conflict with `id` from the stored list. Decrements
    /// the conflict count returned by `SyncHealthReporting.syncHealth`.
    func dismissConflict(id: UUID, sourceID: MailSourceID) async
    /// Clears all conflicts for `sourceID`. Equivalent to the existing
    /// bulk "Clear reviewed conflicts" action.
    func dismissAllConflicts(for sourceID: MailSourceID) async
}

/// Exposes the outbox queue of pending offline mutations and lets the user
/// view, retry, and discard them individually or all at once.
///
/// Backends that queue mutations while offline should implement this so the
/// sidebar outbox row and outbox sheet can show actionable pending changes.
/// See ADR-0022.
public protocol OutboxManaging: BackendExtensionService {
    /// Returns all pending mutations in insertion order.
    func pendingMutations() async -> [PendingMutation]
    /// Removes the mutation with `id` from the queue. No-op if absent.
    func discardMutation(id: UUID) async
    /// Removes all pending mutations.
    func discardAllMutations() async
}

/// Local scheduled-delivery lifecycle, including outcomes that require explicit review.
public enum ScheduledSendState: String, Codable, Sendable {
    case waiting, delivering, needsReview
}

/// Metadata for a submitted scheduled send; autosaved dates do not create entries.
public struct PendingScheduledSend: Sendable, Hashable, Identifiable {
    /// Identity within the owning account's Outbox; may differ from `draftID`.
    public let id: String
    /// The staged draft that will be sent.
    public let draftID: String
    /// The owning mailbox when the adapter exposes source-scoped schedules.
    public let sourceID: MailSourceID?
    /// When the draft is due to be sent.
    public let scheduledFor: Date
    /// Submitted subject, without loading message bodies for the list.
    public let subject: String
    /// Names or addresses the message goes to; empty when the adapter does not
    /// know them yet.
    public let recipients: [String]
    /// Whether automatic delivery is permitted or held for review.
    public let state: ScheduledSendState
    /// Safe user-facing failure detail when delivery needs attention.
    public let lastError: String?
    /// Earliest automatic retry after a known-safe failure.
    public let nextAttemptAt: Date?

    /// Creates metadata; older adapters may supply just the draft and due date.
    public init(
        draftID: String,
        scheduledFor: Date,
        id: String? = nil,
        sourceID: MailSourceID? = nil,
        subject: String = "",
        recipients: [String] = [],
        state: ScheduledSendState = .waiting,
        lastError: String? = nil,
        nextAttemptAt: Date? = nil
    ) {
        self.id = id ?? draftID
        self.draftID = draftID
        self.sourceID = sourceID
        self.scheduledFor = scheduledFor
        self.subject = subject
        self.recipients = recipients
        self.state = state
        self.lastError = lastError
        self.nextAttemptAt = nextAttemptAt
    }

    /// Names, or addresses without a name, of everyone a draft goes to.
    public static func recipientNames(in draft: Draft) -> [String] {
        (draft.to + draft.cc + draft.bcc).map { $0.name ?? $0.email }
    }
}

/// Exposes the queue of scheduled ("send later") drafts.
///
/// Scheduled delivery only runs while the app process is alive: backends
/// deliver due drafts from an in-app poller and on reconnect. The app uses
/// this service to warn before quitting with pending sends and to flush
/// overdue sends from a background-refresh window.
public protocol ScheduledSendManaging: BackendExtensionService {
    /// Returns every draft still waiting for scheduled delivery, including
    /// overdue ones that have not yet been sent.
    func pendingScheduledSends() -> [PendingScheduledSend]
    /// Delivers every scheduled draft whose due date has passed. Safe to call
    /// concurrently with the backend's own poller; retryable failures stay
    /// queued, while ambiguous deliveries require explicit review and
    /// are never retried automatically.
    func deliverDueScheduledSends() async
}

/// User-requested changes to submitted schedules, separate from ordinary draft autosave.
public protocol ScheduledSendEditing: ScheduledSendManaging {
    /// Loads retained message content with the submitted schedule for review.
    func scheduledDraft(id: String) async throws -> Draft
    /// Removes scheduling intent, retaining content; nil means the draft could not be recovered.
    func cancelScheduledSend(id: String) async throws -> Draft?
    /// Changes a waiting schedule; uncertain attempts require the separate reviewed retry action.
    func rescheduleSend(id: String, for date: Date) async throws
    /// Explicitly retries after the user has reviewed Sent and accepted possible duplicate delivery.
    func retryReviewedScheduledSend(id: String, for date: Date) async throws
}

/// Takes over the drafts and files that only the previous session of an account holds.
///
/// Signing in again puts a new backend in place of the old one. A backend that keeps staged drafts on
/// disk finds them there, so only one that holds them in memory needs this.
public protocol StagedDraftAdopting: AnyObject, Sendable {
    /// Copies the staged drafts and their attachments from the backend being replaced.
    /// - Parameter previous: The earlier backend of the same account. Another kind of backend is ignored.
    func adoptStagedDrafts(from previous: any MailBackend)
}

/// Returns a locally cached message body without performing any network fetch.
/// Used by surfaces such as Triage preloading (#293, ADR-0006) so cache misses
/// never trigger unrequested provider requests.
public protocol CachedMessageBodyProviding: AnyObject, Sendable {
    /// Returns the locally cached parsed body for `messageID`, or `nil` on a cache miss.
    /// - Parameters:
    ///   - messageID: Provider message identifier to look up in local cache.
    ///   - sourceID: Optional mailbox source; `nil` targets the backend's default mailbox.
    func cachedBody(for messageID: MessageHeader.ID, sourceID: MailSourceID?) async -> MessageBody?

    /// Returns locally cached bytes for `attachment` without performing any network fetch, or `nil` on a cache miss.
    /// - Parameters:
    ///   - attachment: Attachment metadata from a cached message body.
    ///   - sourceID: Optional mailbox source; `nil` targets the backend's default mailbox.
    func cachedAttachmentData(_ attachment: Attachment, sourceID: MailSourceID?) async -> Data?
}

public extension CachedMessageBodyProviding {
    /// Default cache-only attachment lookup returns `nil` when a backend does not retain attachment payloads locally.
    func cachedAttachmentData(_: Attachment, sourceID _: MailSourceID?) async -> Data? {
        nil
    }
}

/// One locally extracted attachment text record stored in the opt-in attachment FTS index (cache-only; zero network).
public struct LocalIndexedAttachmentText: Equatable, Hashable, Sendable {
    /// Owning message identifier.
    public let messageID: MessageHeader.ID
    /// Folder identifier recorded when the attachment was indexed.
    public let folderID: Folder.ID
    /// Attachment identifier within the message.
    public let attachmentID: String
    /// Original attachment filename used for grounded citations.
    public let filename: String
    /// Extracted plain text stored locally for this attachment.
    public let text: String

    /// Creates a locally indexed attachment text record.
    public init(
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        filename: String,
        text: String
    ) {
        self.messageID = messageID
        self.folderID = folderID
        self.attachmentID = attachmentID
        self.filename = filename
        self.text = text
    }
}

/// Persists and reads extracted searchable attachment text in the backend's local FTS index.
/// Discovered through `MailBackend.extensionService(_:)` so callers never branch on
/// concrete backend types.
public protocol LocalAttachmentTextIndexing: BackendExtensionService {
    /// Whether reading locally indexed attachment text is currently permitted by live account consent.
    /// Backends backed by `AttachmentIndexConsentStore` MUST return `false` immediately on revocation.
    var isAttachmentTextReadingEnabled: Bool { get }

    /// Inserts or replaces extracted text for one attachment in the local search index.
    func indexAttachmentText(
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws

    /// Returns message IDs that already have at least one indexed attachment row locally.
    func indexedAttachmentMessageIDs() async -> Set<MessageHeader.ID>

    /// Returns the per-message sets of attachment IDs currently stored in the local FTS index.
    func indexedAttachmentIDs() async -> [MessageHeader.ID: Set<String>]

    /// Returns all locally indexed attachment texts for `messageID` without hitting the network.
    func indexedAttachmentTexts(for messageID: MessageHeader.ID) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts across cached folders excluding `excludedFolderIDs`.
    func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs`, optionally
    /// constraining results to `allowedFolderID` and/or `allowedMessageIDs` before applying `limit`.
    func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs` and `excludedMessageIDs`,
    /// optionally constraining results to `allowedFolderID` and/or `allowedMessageIDs` before applying `limit`.
    func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]
}

public extension LocalAttachmentTextIndexing {
    /// Default returns `true` for test doubles without a separate consent store; live backends override this.
    var isAttachmentTextReadingEnabled: Bool { true }

    /// Default returns empty for adapters that only report message-level IDs.
    func indexedAttachmentIDs() async -> [MessageHeader.ID: Set<String>] { [:] }

    /// Default returns empty for adapters that do not support local attachment text reads.
    func indexedAttachmentTexts(for messageID: MessageHeader.ID) async -> [LocalIndexedAttachmentText] {
        _ = messageID
        return []
    }

    /// Default returns empty for adapters that do not support local attachment text search.
    func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        _ = query
        _ = excludedFolderIDs
        _ = limit
        return []
    }

    /// Default scoped attachment search delegates to per-message reads when `allowedMessageIDs`
    /// is supplied so active chat scope is applied before limiting, even on test doubles.
    func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        let boundedLimit = min(max(1, limit), 25)
        if allowedFolderID == nil, allowedMessageIDs == nil {
            return await searchIndexedAttachments(
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                limit: boundedLimit
            )
        }
        let terms = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }

        if let allowedMessageIDs {
            guard !allowedMessageIDs.isEmpty else { return [] }
            var matches: [LocalIndexedAttachmentText] = []
            for messageID in allowedMessageIDs.sorted() {
                guard isAttachmentTextReadingEnabled else { return [] }
                let rows = await indexedAttachmentTexts(for: messageID)
                guard isAttachmentTextReadingEnabled else { return [] }
                for row in rows {
                    if excludedFolderIDs.contains(row.folderID) { continue }
                    if let allowedFolderID, row.folderID != allowedFolderID { continue }
                    let nameLower = row.filename.lowercased()
                    let textLower = row.text.lowercased()
                    guard terms.allSatisfy({ nameLower.contains($0) || textLower.contains($0) }) else { continue }
                    matches.append(row)
                }
            }
            matches.sort { lhs, rhs in
                let cmp = lhs.filename.localizedCaseInsensitiveCompare(rhs.filename)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                if lhs.messageID != rhs.messageID { return lhs.messageID < rhs.messageID }
                return lhs.attachmentID < rhs.attachmentID
            }
            return Array(matches.prefix(boundedLimit))
        }

        let rows = await searchIndexedAttachments(
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            limit: max(boundedLimit, 25)
        )
        let filtered = rows.filter { row in
            !excludedFolderIDs.contains(row.folderID)
                && (allowedFolderID == nil || row.folderID == allowedFolderID)
        }
        return Array(filtered.prefix(boundedLimit))
    }

    /// Default message-exclusion-aware attachment search filters out `excludedMessageIDs`
    /// before limiting so moved-to-Trash/Spam rows never starve eligible results.
    func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        let boundedLimit = min(max(1, limit), 25)
        if excludedMessageIDs.isEmpty {
            return await searchIndexedAttachments(
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                allowedFolderID: allowedFolderID,
                allowedMessageIDs: allowedMessageIDs,
                limit: boundedLimit
            )
        }
        if let allowedMessageIDs {
            let eligible = allowedMessageIDs.subtracting(excludedMessageIDs)
            guard !eligible.isEmpty else { return [] }
            return await searchIndexedAttachments(
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                allowedFolderID: allowedFolderID,
                allowedMessageIDs: eligible,
                limit: boundedLimit
            )
        }
        let indexedIDs = await indexedAttachmentMessageIDs()
        if !indexedIDs.isEmpty {
            let eligible = indexedIDs.subtracting(excludedMessageIDs)
            guard !eligible.isEmpty else { return [] }
            return await searchIndexedAttachments(
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                allowedFolderID: allowedFolderID,
                allowedMessageIDs: eligible,
                limit: boundedLimit
            )
        }
        let rows = await searchIndexedAttachments(
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: nil,
            limit: max(boundedLimit, 25)
        )
        return Array(rows.filter { !excludedMessageIDs.contains($0.messageID) }.prefix(boundedLimit))
    }
}

/// Low-priority, size-bounded body fetch and FTS indexing seam used by
/// background recent-mail indexing so it never preempts foreground refreshes
/// or triggers unbounded full-source downloads.
public protocol BackgroundBodyIndexing: BackendExtensionService {
    /// Fetches (or reads from cache) a message body at background priority,
    /// indexes its searchable body text into the local FTS index before returning,
    /// and skips unbounded raw-source fallback above `maxFallbackSourceBytes`.
    /// Returns `nil` when structured fetch failed and raw fallback was skipped.
    func indexBackgroundBody(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID,
        maxFallbackSourceBytes: Int
    ) async throws -> MessageBody?
}
