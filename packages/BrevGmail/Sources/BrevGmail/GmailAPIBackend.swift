/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the following conditions:

 The above copyright notice and this permission notice shall be included in all
 copies or substantial portions of the Software.

 THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 SOFTWARE.
 */

import BrevBackend
import Foundation

/// Stable Gmail account identity helpers used by account provisioning.
public enum GmailAccountIdentity {
    /// Returns the durable account key derived from Google's verified OIDC subject.
    public static func accountID(forGoogleSubject subject: String) -> String {
        "gmail-api:\(subject.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

/// Gmail REST adapter behind the provider-neutral `MailBackend` API.
///
/// Gmail labels are projected as folders while message and thread IDs remain
/// account-wide. An injected reconciler keeps the canonical store current on
/// connect and refresh while the typed client handles native mutations,
/// drafts, MIME send, aliases, and signatures.
public final class GmailAPIBackend: MailBackend, SourceRetentionApplying, MessageLabelManaging, ProviderLabelCatalogManaging,
    ServerSearchSyntaxProviding, MailboxBackgroundRefreshing, MailboxAvailabilityProviding, SyncHealthReporting,
    MutationApplying, OutboxManaging, SyncConflictManaging, ScheduledSendEditing, ProgressiveMailSearching,
    CachedMessageHeaderProviding, BoundedCachedHeaderProviding, CachedConversationProviding, RelatedConversationLoading,
    @unchecked Sendable {
    private static let pageSize = 50

    /// The account this adapter serves.
    public let account: BrevAccount

    private let transport: any GmailAPITransporting
    private let store: any GmailAccountStore
    private let client: (any GmailAPIClientProtocol)?
    private let grantedScopes: Set<String>
    /// Reads the account's current grant so a scope added after launch
    /// (incremental consent) counts without restarting the app.
    private let grantedScopesProvider: (@Sendable () async -> Set<String>)?
    private let syncReconciler: GmailSyncReconciler?
    private let liveSyncConfiguration: GmailLiveSyncConfiguration
    private var liveSyncTask: Task<Void, Never>?
    private var liveSyncActiveMode: (automatic: Bool, instantPush: Bool)?
    private var liveSyncPreferenceObservers: [NSObjectProtocol] = []
    private let draftStaging: any GmailDraftStagingStore
    private let draftOperations = GmailDraftOperationCoordinator()
    /// Gmail drafts that were deleted, moved or sent, which uses up their ID. `true` until the user has been told
    /// that one may have been sent.
    private var goneServerDrafts: [String: Bool] = [:]
    /// Gmail drafts that a draft here must leave alone, because they have a version from another app. A window that
    /// is still open keeps sending their ID.
    private var formerServerDrafts: [String: Set<String>] = [:]
    /// The versions of each Gmail draft that Brev wrote or opened in this session, newest last. A row in Drafts may
    /// still show an earlier one.
    private var draftMessageIDs: [String: [String]] = [:]
    private let scheduledDelivery = GmailScheduledDeliveryDriver()
    private var scheduledPollTask: Task<Void, Never>?
    private var scheduledSummary: [PendingScheduledSend] = []
    private var scheduledSummaryRevision = 0
    private var recoveredSchedules = false
    private var scheduledSession: GmailScheduledSession?

    private var scheduledStore: (any GmailScheduledSendStore)? { store as? any GmailScheduledSendStore }
    /// Consent boundary for remote related-header discovery (ADR-0074/ADR-0006).
    private let relatedConversationConsent: (any RelatedConversationConsenting)?
    /// Per-account opt-in store for attachment content indexing (ADR-0078).
    private let attachmentIndexConsent: AttachmentIndexConsentStore?
    /// Shared local index receiving attachment-content rows (ADR-0078).
    private let localSearchIndex: (any MailLocalSearchIndex)?
    /// Cache-only attachment indexer; nil when no index/consent store is wired.
    private(set) var attachmentIndexer: AttachmentIndexer?
    private var attachmentConsentObserver: NSObjectProtocol?
    private let offlineMutationQueue: (any OfflineMutationQueue)?
    private let offlineMutationConflictStore: (any OfflineMutationConflictStore)?
    private let lock = NSLock()
    private var isConnected = false
    private var connectionGeneration = UUID()
    private var profile: GmailProfile?
    private var labelCatalog: [GmailLabel] = []
    private var subscribers: [UUID: AsyncStream<MailEvent>.Continuation] = [:]
    private var lastSyncError: String?
    /// True when `lastSyncError` came from a rejected credential — drives the
    /// `.authenticationRequired` sync-health state so the UI offers re-sign-in
    /// rather than a retry that cannot succeed.
    private var lastSyncRequiresReauthentication = false
    private var lastSuccessfulSyncAt: Date?
    /// A sync that is still bringing in mail it has saved parts of.
    private var isCatchingUp = false
    private var sendAsAliases: [GmailSendAs]?
    private var sendAsProbeCompleted = false
    private var replayInProgress = false
    /// Messages in a queued move that Gmail may have moved without confirming it, by queued change.
    private var unsureMoves: [UUID: Set<String>] = [:]
    private var completedFolders = Set<Folder.ID>()
    private var completeSnapshot = false
    private var listingGeneration = UUID()
    // In a sparse label, discoveries can sort ahead of the cached prefix.
    // Windows advance independently, so remember the IDs for each consumed
    // continuation until disconnect or snapshot replacement, never whole messages.
    private struct ListingReplay {
        let ids: [String]
        let next: String?
    }

    private var listingReplays: [Folder.ID: [String: ListingReplay]] = [:]
    private var refreshedCachedFolders: [Folder.ID: Date] = [:]
    private var cachedFolderRefreshTasks: [Folder.ID: Task<Void, Never>] = [:]
    /// The single in-flight reconcile; concurrent refresh callers join it
    /// instead of racing a second pass over the same store.
    private var reconcileTask: Task<Void, Error>?
    /// The background network pass when `connect()` returned early on a
    /// warm cache. Cancelled by `disconnect()`.
    private var initialSyncTask: Task<Void, Never>?
    private static let headerFTSDocIDLock = NSLock()
    private nonisolated(unsafe) static var nextHeaderFTSDocIDValue: Int64 = 1
    private static func allocateHeaderFTSDocID() -> Int64 {
        headerFTSDocIDLock.withLock {
            let id = nextHeaderFTSDocIDValue
            nextHeaderFTSDocIDValue &+= 1
            return id
        }
    }

    private struct CachedHeaderIndexEntry: Sendable {
        var ftsDocID: Int64
        let messageID: String
        let labelIDs: Set<String>
        let header: MessageHeader
        let hasInlineBodyContent: Bool
        let normalizedSubject: String
        let normalizedSnippet: String
        let normalizedFromEmail: String
        let normalizedFromName: String
        let normalizedRecipients: String

        var ftsDocument: GmailInMemoryFTSIndex.HeaderDocument {
            let sender = normalizedFromName.isEmpty
                ? normalizedFromEmail
                : "\(normalizedFromEmail)\u{1F}\(normalizedFromName)"
            return GmailInMemoryFTSIndex.HeaderDocument(
                docID: ftsDocID,
                subject: normalizedSubject,
                snippet: normalizedSnippet,
                sender: sender,
                recipients: normalizedRecipients
            )
        }

        func hasSameSearchableHeaderText(as other: CachedHeaderIndexEntry) -> Bool {
            normalizedSubject == other.normalizedSubject
                && normalizedSnippet == other.normalizedSnippet
                && normalizedFromEmail == other.normalizedFromEmail
                && normalizedFromName == other.normalizedFromName
                && normalizedRecipients == other.normalizedRecipients
        }

        static func make(
            from message: GmailMessage,
            labels: [GmailLabel],
            labelNameByID: [String: String]
        ) -> CachedHeaderIndexEntry {
            let folderID = GmailAPIBackend.primaryFolderID(for: message, labels: labels)
            let header = GmailAPIBackend.header(from: message, folderID: folderID, labelNameByID: labelNameByID)
            let normalizedSubject = SearchTextNormalizer.normalized(header.subject)
            let normalizedSnippet = SearchTextNormalizer.normalized(header.snippet)
            let normalizedEmail = SearchTextNormalizer.normalized(header.from.email)
            let normalizedName = header.from.name.map(SearchTextNormalizer.normalized) ?? ""
            var recipientParts: [String] = []
            let totalRecipients = header.to.count + header.cc.count + header.bcc.count
            if totalRecipients > 0 {
                recipientParts.reserveCapacity(totalRecipients * 2)
                for recipient in header.to {
                    recipientParts.append(SearchTextNormalizer.normalized(recipient.email))
                    if let name = recipient.name, !name.isEmpty {
                        recipientParts.append(SearchTextNormalizer.normalized(name))
                    }
                }
                for recipient in header.cc {
                    recipientParts.append(SearchTextNormalizer.normalized(recipient.email))
                    if let name = recipient.name, !name.isEmpty {
                        recipientParts.append(SearchTextNormalizer.normalized(name))
                    }
                }
                for recipient in header.bcc {
                    recipientParts.append(SearchTextNormalizer.normalized(recipient.email))
                    if let name = recipient.name, !name.isEmpty {
                        recipientParts.append(SearchTextNormalizer.normalized(name))
                    }
                }
            }
            let normalizedRecipients = recipientParts.joined(separator: "\u{1F}")
            return CachedHeaderIndexEntry(
                ftsDocID: GmailAPIBackend.allocateHeaderFTSDocID(),
                messageID: message.id,
                labelIDs: Set(message.labelIDs),
                header: header,
                hasInlineBodyContent: GmailAPIBackend.hasInlineBodyPayload(message),
                normalizedSubject: normalizedSubject,
                normalizedSnippet: normalizedSnippet,
                normalizedFromEmail: normalizedEmail,
                normalizedFromName: normalizedName,
                normalizedRecipients: normalizedRecipients
            )
        }

        func matchesMetadata(_ prepared: PreparedSearchQuery, effectiveFolderID: String) -> Bool {
            if let isUnread = prepared.query.isUnread, header.isRead == isUnread { return false }
            if let isFlagged = prepared.query.isFlagged, header.isFlagged != isFlagged { return false }
            if let hasAttachments = prepared.query.hasAttachments, header.hasAttachments != hasAttachments {
                return false
            }
            if let folderScope = prepared.query.folderScope, !folderScope.contains(effectiveFolderID) {
                return false
            }
            if let dateRange = prepared.query.dateRange, !dateRange.contains(header.date) { return false }
            if let normalizedFrom = prepared.normalizedFrom, !normalizedFrom.isEmpty {
                let matchFrom = SearchTextNormalizer.containsNormalized(normalizedFromEmail, needle: normalizedFrom)
                    || (!normalizedFromName.isEmpty
                        && SearchTextNormalizer.containsNormalized(normalizedFromName, needle: normalizedFrom))
                if !matchFrom { return false }
            }
            if let normalizedTo = prepared.normalizedTo, !normalizedTo.isEmpty {
                if !SearchTextNormalizer.containsNormalized(normalizedRecipients, needle: normalizedTo) { return false }
            }
            if let normalizedSubject = prepared.normalizedSubject, !normalizedSubject.isEmpty {
                if !SearchTextNormalizer.containsNormalized(self.normalizedSubject, needle: normalizedSubject) {
                    return false
                }
            }
            return true
        }

        func matches(_ prepared: PreparedSearchQuery, effectiveFolderID: String) -> Bool {
            guard matchesMetadata(prepared, effectiveFolderID: effectiveFolderID) else { return false }
            guard !prepared.normalizedText.isEmpty else { return true }
            let needle = prepared.normalizedText
            if prepared.normalizedFrom == needle {
                // Sender already verified in matchesMetadata.
                return true
            }
            return SearchTextNormalizer.containsNormalized(normalizedSubject, needle: needle)
                || SearchTextNormalizer.containsNormalized(normalizedSnippet, needle: needle)
                || SearchTextNormalizer.containsNormalized(normalizedFromEmail, needle: needle)
                || (!normalizedFromName.isEmpty
                    && SearchTextNormalizer.containsNormalized(normalizedFromName, needle: needle))
                || (!normalizedRecipients.isEmpty
                    && SearchTextNormalizer.containsNormalized(normalizedRecipients, needle: needle))
        }
    }

    private struct CachedSenderKey: Hashable, Sendable {
        let normalizedEmail: String
        let normalizedName: String
    }

    private struct CachedSenderBucket: Sendable {
        let normalizedEmail: String
        let normalizedName: String
        var indices: [Int]
    }

    private struct CachedHeaderIndex: Sendable {
        var version: UInt64
        var isComplete: Bool
        var oldestHeaderDate: Date?
        var oldestMessageID: String?
        var entries: [CachedHeaderIndexEntry]
        var indexByMessageID: [String: Int]
        var senderBuckets: [CachedSenderBucket]
        var bucketIndexBySender: [CachedSenderKey: Int]
        var bucketIndicesByEmail: [String: [Int]] = [:]
        let ftsIndex: GmailInMemoryFTSIndex?
        var entryIndexByDocID: [Int64: Int] = [:]
        var inlineBodyIndices: [Int] = []

        private static func precedes(_ lhs: CachedHeaderIndexEntry, _ rhs: CachedHeaderIndexEntry) -> Bool {
            lhs.header.date == rhs.header.date
                ? lhs.messageID > rhs.messageID
                : lhs.header.date > rhs.header.date
        }

        mutating func applyPreparedDelta(
            upsertedEntries: [CachedHeaderIndexEntry],
            removedMessageIDs: [String],
            newVersion: UInt64
        ) {
            var needsBucketRebuild = false
            var insertedNewEntries: [CachedHeaderIndexEntry] = []
            var reorderedExisting = false
            var removedSet = Set<String>()
            var removedDocIDs: [Int64] = []
            var ftsUpsertsByDocID: [Int64: GmailInMemoryFTSIndex.HeaderDocument] = [:]
            for id in removedMessageIDs {
                if let existingIdx = indexByMessageID[id], removedSet.insert(id).inserted {
                    removedDocIDs.append(entries[existingIdx].ftsDocID)
                }
            }
            for var entry in upsertedEntries {
                if removedSet.contains(entry.messageID) {
                    removedSet.remove(entry.messageID)
                }
                if let existingIdx = indexByMessageID[entry.messageID] {
                    let oldEntry = entries[existingIdx]
                    entry.ftsDocID = oldEntry.ftsDocID
                    entries[existingIdx] = entry
                    removedDocIDs.removeAll { $0 == oldEntry.ftsDocID }
                    if !oldEntry.hasSameSearchableHeaderText(as: entry) {
                        ftsUpsertsByDocID[entry.ftsDocID] = entry.ftsDocument
                    }
                    if oldEntry.header.date != entry.header.date {
                        reorderedExisting = true
                    }
                    if oldEntry.normalizedFromEmail != entry.normalizedFromEmail
                        || oldEntry.normalizedFromName != entry.normalizedFromName
                        || oldEntry.hasInlineBodyContent != entry.hasInlineBodyContent {
                        needsBucketRebuild = true
                    }
                } else {
                    if !isComplete, let oldestDate = oldestHeaderDate, let oldestID = oldestMessageID {
                        let date = entry.header.date
                        if date < oldestDate || (date == oldestDate && entry.messageID < oldestID) {
                            continue
                        }
                    }
                    insertedNewEntries.append(entry)
                    ftsUpsertsByDocID[entry.ftsDocID] = entry.ftsDocument
                }
            }
            if !removedSet.isEmpty {
                entries.removeAll { removedSet.contains($0.messageID) }
                needsBucketRebuild = true
            }
            if !insertedNewEntries.isEmpty || reorderedExisting {
                if !reorderedExisting, insertedNewEntries.count <= 16 {
                    // Binary-search insert small live-sync batches without re-sorting 100,000 entries.
                    for entry in insertedNewEntries {
                        var low = 0
                        var high = entries.count
                        while low < high {
                            let mid = (low + high) / 2
                            if Self.precedes(entry, entries[mid]) {
                                high = mid
                            } else {
                                low = mid + 1
                            }
                        }
                        entries.insert(entry, at: low)
                    }
                } else {
                    entries.append(contentsOf: insertedNewEntries)
                    entries.sort(by: Self.precedes)
                }
                if entries.count > GmailAPIBackend.maxIndexedHeaders {
                    for trimmed in entries[GmailAPIBackend.maxIndexedHeaders...] {
                        if ftsUpsertsByDocID.removeValue(forKey: trimmed.ftsDocID) == nil {
                            removedDocIDs.append(trimmed.ftsDocID)
                        }
                    }
                    entries.removeLast(entries.count - GmailAPIBackend.maxIndexedHeaders)
                    isComplete = false
                }
                needsBucketRebuild = true
            }
            if !removedDocIDs.isEmpty || !ftsUpsertsByDocID.isEmpty {
                ftsIndex?.applyHeaderDelta(
                    removedDocIDs: removedDocIDs,
                    upsertedDocuments: Array(ftsUpsertsByDocID.values)
                )
            }
            if needsBucketRebuild {
                oldestHeaderDate = entries.last?.header.date
                oldestMessageID = entries.last?.messageID
                rebuildLookups()
            }
            version = newVersion
        }

        mutating func applyDelta(
            upsertedMessages: [GmailMessage],
            removedMessageIDs: [String],
            labels: [GmailLabel],
            labelNameByID: [String: String],
            newVersion: UInt64
        ) {
            let preparedEntries = upsertedMessages.map {
                CachedHeaderIndexEntry.make(from: $0, labels: labels, labelNameByID: labelNameByID)
            }
            applyPreparedDelta(
                upsertedEntries: preparedEntries,
                removedMessageIDs: removedMessageIDs,
                newVersion: newVersion
            )
        }

        mutating func rebuildLookups() {
            indexByMessageID.removeAll(keepingCapacity: true)
            entryIndexByDocID.removeAll(keepingCapacity: true)
            inlineBodyIndices.removeAll(keepingCapacity: true)
            senderBuckets.removeAll(keepingCapacity: true)
            bucketIndexBySender.removeAll(keepingCapacity: true)
            bucketIndicesByEmail.removeAll(keepingCapacity: true)
            for (idx, entry) in entries.enumerated() {
                indexByMessageID[entry.messageID] = idx
                entryIndexByDocID[entry.ftsDocID] = idx
                if entry.hasInlineBodyContent {
                    inlineBodyIndices.append(idx)
                }
                let senderKey = CachedSenderKey(
                    normalizedEmail: entry.normalizedFromEmail,
                    normalizedName: entry.normalizedFromName
                )
                if let bucketIdx = bucketIndexBySender[senderKey] {
                    senderBuckets[bucketIdx].indices.append(idx)
                } else {
                    let newBucketIdx = senderBuckets.count
                    bucketIndexBySender[senderKey] = newBucketIdx
                    bucketIndicesByEmail[entry.normalizedFromEmail, default: []].append(newBucketIdx)
                    senderBuckets.append(CachedSenderBucket(
                        normalizedEmail: entry.normalizedFromEmail,
                        normalizedName: entry.normalizedFromName,
                        indices: [idx]
                    ))
                }
            }
        }
    }

    private static let maxIndexedHeaders = 100_000
    private static let maxSearchMetadataCacheEntries = 1000
    private static let maxCachedBodySearchEntries = 10000
    private static let maxCachedBodySearchUTF8Bytes = 64 * 1024 * 1024
    private static let bodySearchBatchSize = 200

    /// One download of a message that everyone who asks for it at the same time shares.
    /// It stops when the last of them has left.
    private final class InFlightBodyFetch: @unchecked Sendable {
        let id = UUID()
        private let lock = NSLock()
        private var task: Task<Void, Never>?
        private var result: Result<MessageBody, Error>?
        private var isStopped = false
        private var activeWaiterCount = 1
        private var waiters: [UUID: CheckedContinuation<MessageBody, Error>] = [:]

        var callerCount: Int { lock.withLock { activeWaiterCount } }

        /// Adds a caller. False when the others have left and the download is stopping.
        func join() -> Bool {
            lock.withLock {
                guard !isStopped else { return false }
                activeWaiterCount += 1
                return true
            }
        }

        func start(_ operation: @escaping @Sendable () async throws -> MessageBody) {
            let launched = Task { [weak self] in
                let outcome: Result<MessageBody, Error>
                do {
                    outcome = try await .success(operation())
                } catch {
                    outcome = .failure(error)
                }
                self?.finish(with: outcome)
            }
            lock.withLock { task = launched }
        }

        func waitForResult(onLastWaiterCancelled: @escaping @Sendable () -> Void) async throws -> MessageBody {
            let waiterID = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MessageBody, Error>) in
                    let (immediateOutcome, wasLast): (Result<MessageBody, Error>?, Bool) = lock.withLock {
                        if let result { return (result, leave()) }
                        // It left before it was waiting, so `onCancel` found nobody to take away.
                        if Task.isCancelled { return (.failure(CancellationError()), leave()) }
                        waiters[waiterID] = continuation
                        return (nil, false)
                    }
                    if wasLast {
                        onLastWaiterCancelled()
                    }
                    if let immediateOutcome {
                        continuation.resume(with: immediateOutcome)
                    }
                }
            } onCancel: {
                let (continuation, wasLast): (CheckedContinuation<MessageBody, Error>?, Bool) = lock.withLock {
                    guard let continuation = waiters.removeValue(forKey: waiterID) else {
                        return (nil, false)
                    }
                    return (continuation, leave())
                }
                continuation?.resume(throwing: CancellationError())
                if wasLast {
                    onLastWaiterCancelled()
                }
            }
        }

        /// Takes one caller away, with the lock held. True when it was the last one of a download
        /// that was still running, which then stops.
        private func leave() -> Bool {
            activeWaiterCount = max(0, activeWaiterCount - 1)
            guard activeWaiterCount == 0, result == nil else { return false }
            isStopped = true
            task?.cancel()
            return true
        }

        func cancelAll() {
            let pending: [CheckedContinuation<MessageBody, Error>] = lock.withLock {
                task?.cancel()
                guard result == nil else { return [] }
                result = .failure(CancellationError())
                activeWaiterCount = 0
                let drained = Array(waiters.values)
                waiters.removeAll()
                return drained
            }
            for continuation in pending {
                continuation.resume(throwing: CancellationError())
            }
        }

        private func finish(with outcome: Result<MessageBody, Error>) {
            let pending: [CheckedContinuation<MessageBody, Error>] = lock.withLock {
                guard result == nil else { return [] }
                result = outcome
                activeWaiterCount = 0
                let drained = Array(waiters.values)
                waiters.removeAll()
                return drained
            }
            for continuation in pending {
                continuation.resume(with: outcome)
            }
        }
    }

    private var inFlightBodyFetches: [String: InFlightBodyFetch] = [:]
    private var cachedHeaderIndex: CachedHeaderIndex?
    private var headerIndexWarmTask: (version: UInt64, task: Task<CachedHeaderIndex, Error>)?
    private let bodySearchFTSIndex = GmailInMemoryBodyFTSIndex(
        maxEntries: GmailAPIBackend.maxCachedBodySearchEntries,
        maxTotalUTF8Bytes: GmailAPIBackend.maxCachedBodySearchUTF8Bytes
    )
    private var searchMetadataCache: [String: GmailMessage] = [:]
    private var searchMetadataCacheOrder: [String] = []
    /// Live fresh-delivery IDs observed by history deltas (ADR-0088).
    /// In-memory only, capped and time-expired — never persisted.
    private let freshDeliveryRegistry: GmailFreshDeliveryRegistry
    private let signInTrustNow: @Sendable () -> Date
    /// S/MIME engine; `nil` means protected sends are rejected and `.outboundSMIME` is not advertised.
    private let outboundMessagePreparer: (any OutboundMessagePreparing)?

    /// Creates a Gmail API backend with injected REST and canonical-store seams.
    public init(
        account: BrevAccount,
        transport: any GmailAPITransporting,
        store: any GmailAccountStore,
        client: (any GmailAPIClientProtocol)? = nil,
        grantedScopes: Set<String> = [],
        grantedScopesProvider: (@Sendable () async -> Set<String>)? = nil,
        syncReconciler: GmailSyncReconciler? = nil,
        draftStaging: (any GmailDraftStagingStore)? = nil,
        offlineMutationQueue: (any OfflineMutationQueue)? = nil,
        offlineMutationConflictStore: (any OfflineMutationConflictStore)? = nil,
        relatedConversationConsent: (any RelatedConversationConsenting)? = nil,
        localSearchIndex: (any MailLocalSearchIndex)? = nil,
        attachmentIndexConsent: AttachmentIndexConsentStore? = nil,
        liveSyncConfiguration: GmailLiveSyncConfiguration = .disabled,
        signInTrustNow: @escaping @Sendable () -> Date = { Date() },
        outboundMessagePreparer: (any OutboundMessagePreparing)? = nil
    ) {
        self.outboundMessagePreparer = outboundMessagePreparer
        self.account = account
        self.transport = transport
        self.store = store
        self.client = client
        self.grantedScopes = grantedScopes
        self.grantedScopesProvider = grantedScopesProvider
        self.syncReconciler = syncReconciler
        self.liveSyncConfiguration = liveSyncConfiguration
        self.draftStaging = draftStaging ?? (store as? any GmailDraftStagingStore) ?? InMemoryGmailDraftStagingStore()
        self.offlineMutationQueue = offlineMutationQueue
        self.offlineMutationConflictStore = offlineMutationConflictStore
        self.relatedConversationConsent = relatedConversationConsent
        self.attachmentIndexConsent = attachmentIndexConsent
        self.localSearchIndex = localSearchIndex
        self.signInTrustNow = signInTrustNow
        freshDeliveryRegistry = GmailFreshDeliveryRegistry(now: signInTrustNow)
        if let localSearchIndex {
            attachmentIndexer = AttachmentIndexer(
                accountID: account.id,
                isEnabled: { attachmentIndexConsent?.isEnabled(accountID: account.id) ?? false },
                index: localSearchIndex,
                sweepEntries: { [weak self] in
                    await self?.attachmentSweepEntries() ?? []
                },
                rawMessageProvider: { [weak self] messageID in
                    await self?.cachedRawMessageForIndexing(messageID: messageID)
                }
            )
        }
        if let attachmentIndexConsent {
            attachmentConsentObserver = NotificationCenter.default.addObserver(
                forName: AttachmentIndexConsentStore.didChangeNotification,
                object: attachmentIndexConsent,
                queue: nil
            ) { [weak self] note in
                guard (note.userInfo?["accountID"] as? String) == account.id else { return }
                Task { [weak self] in
                    await self?.attachmentIndexingConsentChanged()
                }
            }
        }
        if liveSyncConfiguration.isEnabled {
            liveSyncPreferenceObservers = liveSyncConfiguration.preferenceChangeNotificationNames.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.refreshLiveSyncLoop()
                }
            }
        }
    }

    deinit {
        if let attachmentConsentObserver {
            NotificationCenter.default.removeObserver(attachmentConsentObserver)
        }
        for observer in liveSyncPreferenceObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        liveSyncTask?.cancel()
    }

    /// Creates a backend using a typed client for Gmail write operations.
    /// Existing read-only callers can continue using the initializer above.
    public convenience init(
        account: BrevAccount,
        transport: any GmailAPITransporting,
        store: any GmailAccountStore,
        client: any GmailAPIClientProtocol,
        grantedScopes: Set<String> = [],
        syncReconciler: GmailSyncReconciler? = nil,
        draftStaging: (any GmailDraftStagingStore)? = nil,
        offlineMutationQueue: (any OfflineMutationQueue)? = nil,
        offlineMutationConflictStore: (any OfflineMutationConflictStore)? = nil,
        relatedConversationConsent: (any RelatedConversationConsenting)? = nil
    ) {
        self.init(
            account: account,
            transport: transport,
            store: store,
            client: Optional(client),
            grantedScopes: grantedScopes,
            syncReconciler: syncReconciler,
            draftStaging: draftStaging,
            offlineMutationQueue: offlineMutationQueue,
            offlineMutationConflictStore: offlineMutationConflictStore,
            relatedConversationConsent: relatedConversationConsent
        )
    }

    /// Capabilities become available after profile/label discovery succeeds.
    public var capabilities: BackendCapabilities {
        lock.withLock {
            guard isConnected else { return [] }
            var result: BackendCapabilities = [
                .providerAPI,
                .oauthAuth,
                .serverSideSearch,
                .serverSideThreading,
                .junkAPI
            ]
            if client != nil {
                // Settings reads work with the mail scope; writes ask for consent on first use.
                result.formUnion([
                    .folderCreate, .folderRename, .folderDelete, .folderFlush,
                    .autoReply, .serverRules, .blockSender
                ])
            }
            if !labelCatalog.isEmpty { result.insert(.labels) }
            if profile?.historyID != nil { result.insert(.historyDeltaSync) }
            if sendAsProbeCompleted, sendAsAliases != nil {
                result.insert(.aliases)
                if sendAsAliases?.contains(where: {
                    Self.isUsableSendAs($0) && !($0.signature ?? "").isEmpty
                }) == true {
                    result.insert(.serverSignatures)
                }
            }
            return result
        }
    }

    /// Extended provider capabilities for aliases, server signatures and
    /// consented related-conversation loading.
    public var extendedCapabilities: BackendExtendedCapabilities {
        lock.withLock {
            var result: BackendExtendedCapabilities = [
                .rawMessageSource,
                .rawMessageBytes,
                .cachedConversations,
                .cachedMessageHeaders,
                .foldersAreLabels
            ]
            if isConnected, sendAsProbeCompleted, let aliases = sendAsAliases {
                result.insert(.serverAliases)
                if aliases.contains(where: {
                    Self.isUsableSendAs($0) && !($0.signature ?? "").isEmpty
                }) {
                    result.insert(.serverSignatures)
                }
                if aliases.contains(where: { Self.isUsableSendAs($0) && $0.isPrimary != true }) {
                    result.insert(.sendAs)
                }
            }
            // Consent is still enforced per invocation; the flag only tells the
            // reader the provider can run remote discovery at all.
            if relatedConversationConsent != nil {
                result.insert(.relatedConversationLoading)
            }
            if attachmentIndexer != nil {
                result.insert(.localAttachmentIndex)
            }
            if outboundMessagePreparer != nil {
                result.insert(.outboundSMIME)
            }
            return result
        }
    }

    // MARK: Lifecycle

    public func connect() async throws {
        let generation = lock.withLock {
            freshDeliveryRegistry.removeAll()
            return connectionGeneration
        }
        let draftGeneration = await draftOperations.connectionGeneration()
        do {
            let cachedState = try await store.accountState(accountID: account.id)
            let cachedLabels = try await store.labels(accountID: account.id)
            let hasCachedSnapshot = try lock.withLock { () -> Bool in
                guard connectionGeneration == generation else { throw MailBackendError.notConnected }
                if !cachedLabels.isEmpty { labelCatalog = cachedLabels }
                if let cachedState {
                    profile = GmailProfile(emailAddress: cachedState.emailAddress, historyID: cachedState.historyID)
                }
                isConnected = true
                // A store reset after losing its key keeps the account row but has nothing to show.
                return cachedState?.historyID != nil || !cachedLabels.isEmpty
            }

            // A warm snapshot makes the mailbox usable immediately, so the
            // network pass runs in the background and any failure surfaces
            // through sync health like a failed refresh would. A cold
            // provision keeps the blocking path so a failed first sync
            // still rolls the sign-in back.
            guard hasCachedSnapshot else {
                try await performConnectSync(generation: generation, draftGeneration: draftGeneration)
                refreshLiveSyncLoop()
                return
            }
            refreshLiveSyncLoop()
            // Draft writes only need the connection generation, not the
            // reconcile result — activate before the background pass so
            // compose works while the first sync is still running.
            try await draftOperations.activate(generation: draftGeneration)
            try lock.withLock {
                guard connectionGeneration == generation else { throw CancellationError() }
                initialSyncTask = Task { [weak self] in
                    guard let self else { return }
                    defer {
                        self.lock.withLock {
                            if self.connectionGeneration == generation { self.initialSyncTask = nil }
                        }
                    }
                    do {
                        try await performConnectSync(generation: generation, draftGeneration: draftGeneration)
                    } catch {
                        guard !(error is CancellationError) else { return }
                        recordSyncFailure(error, generation: generation)
                        // Scheduled messages are stored on this device. So Outbox lists them also after a start without
                        // a network, and they go out once Gmail answers. When Google refuses the sign-in, they wait for
                        // the next sync that succeeds, so they use up no attempts here.
                        guard !Self.isReauthenticationError(Self.providerNeutralError(error)) else { return }
                        do { try await prepareScheduledDelivery(generation: generation) }
                        catch { recordSyncFailure(error, generation: generation) }
                    }
                }
            }
        } catch {
            lock.withLock {
                guard connectionGeneration == generation else { return }
                let neutral = Self.providerNeutralError(error)
                lastSyncError = neutral.localizedDescription
                lastSyncRequiresReauthentication = Self.isReauthenticationError(neutral)
                isConnected = false
                cachedFolderRefreshTasks.values.forEach { $0.cancel() }
                cachedFolderRefreshTasks.removeAll()
                refreshedCachedFolders.removeAll()
            }
            throw Self.providerNeutralError(error)
        }
    }

    /// Awaits the background network pass a warm-cache `connect()` started.
    /// Returns immediately when connect ran synchronously (cold provision)
    /// or the pass already finished — used by tests and lifecycle code that
    /// need "the first sync is done" rather than "the mailbox is usable".
    func initialSyncSettled() async {
        await lock.withLock { initialSyncTask }?.value
    }

    /// The network half of `connect()`: reconcile through the sync engine,
    /// or a profile/label fetch when no reconciler is wired, followed by
    /// the send-as probe, draft-operation activation, and scheduled-send
    /// preparation.
    private func performConnectSync(generation: UUID, draftGeneration: UUID) async throws {
        if let syncReconciler {
            try await reconcileExclusive(syncReconciler, allowsFreshDeliveries: false, expectedGeneration: generation)
            await probeSendAsMetadata(generation: generation)
            try await draftOperations.activate(generation: draftGeneration)
            try requireConnectionGeneration(generation)
            try await prepareScheduledDelivery(generation: generation)
            return
        }
        let fetchedProfile = try await transport.profile()
        let fetchedLabels = try await transport.listLabels()
        let currentState = try await store.accountState(accountID: account.id)
        try requireConnectionGeneration(generation)
        let state = GmailAccountState(
            accountID: account.id,
            emailAddress: fetchedProfile.emailAddress,
            historyID: fetchedProfile.historyID,
            lastFullSyncAt: currentState?.lastFullSyncAt,
            lastDeltaSyncAt: currentState?.lastDeltaSyncAt
        )
        let existingLabels = try await currentState == nil ? [] : (store.labels(accountID: account.id))
        let existingByID = Dictionary(uniqueKeysWithValues: existingLabels.map { ($0.id, $0) })
        let mergedLabels = fetchedLabels.map { label -> GmailLabel in
            guard label.messagesUnread == nil || label.messagesTotal == nil,
                  let existing = existingByID[label.id] else { return label }
            return GmailLabel(
                id: label.id,
                name: label.name,
                type: label.type,
                labelListVisibility: label.labelListVisibility,
                messageListVisibility: label.messageListVisibility,
                color: label.color,
                messagesTotal: label.messagesTotal ?? existing.messagesTotal,
                messagesUnread: label.messagesUnread ?? existing.messagesUnread,
                threadsTotal: label.threadsTotal ?? existing.threadsTotal,
                threadsUnread: label.threadsUnread ?? existing.threadsUnread
            )
        }
        if currentState == nil {
            try await store.replaceSnapshot(
                GmailAccountSnapshot(
                    accountID: account.id,
                    state: state,
                    labels: mergedLabels,
                    messages: []
                )
            )
        } else {
            let changedLabels = mergedLabels.filter { existingByID[$0.id] != $0 }
            try await store.apply(GmailStoreDelta(
                accountID: account.id,
                upsertedLabels: changedLabels,
                historyID: fetchedProfile.historyID
            ))
        }
        try lock.withLock {
            guard connectionGeneration == generation else { throw MailBackendError.notConnected }
            profile = fetchedProfile
            labelCatalog = mergedLabels
            isConnected = true
            lastSuccessfulSyncAt = Date()
        }
        await probeSendAsMetadata(generation: generation)
        try await draftOperations.activate(generation: draftGeneration)
        try requireConnectionGeneration(generation)
        try await prepareScheduledDelivery(generation: generation)
        await attachmentIndexer?.sweep()
    }

    /// Re-applies the consent boundary: enabling sweeps cached sources;
    /// disabling stops work and removes every indexed row (ADR-0078 §1).
    private func attachmentIndexingConsentChanged() async {
        guard let attachmentIndexConsent else { return }
        if attachmentIndexConsent.isEnabled(accountID: account.id) {
            await attachmentIndexer?.sweep()
        } else {
            await attachmentIndexer?.disable()
        }
    }

    /// Local attachment-content matches for cached search results (ADR-0078 §5).
    public func matchedAttachmentNames(
        matching query: SearchQuery,
        account: BrevAccount,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String] {
        let trimmedText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shouldQueryLocalAttachmentIndex(trimmedText: trimmedText) else { return [:] }
        return await localSearchIndex?.matchedAttachmentNames(
            matching: query, account: account, messageIDs: messageIDs
        ) ?? [:]
    }

    /// Size of this account's local attachment-content index (ADR-0078).
    public func attachmentIndexBytes() async -> Int {
        await localSearchIndex?.attachmentIndexBytes(accountID: account.id) ?? 0
    }

    /// Clears the attachment index and re-sweeps cached sources.
    public func rebuildAttachmentIndex() async {
        await attachmentIndexer?.rebuild()
    }

    /// Removes every indexed attachment row and stops indexing work.
    public func removeAttachmentIndex() async {
        await attachmentIndexer?.disable()
    }

    /// Every canonical message as an indexing sweep entry; the indexer skips
    /// messages with no cached source and rows already indexed.
    private func attachmentSweepEntries() async -> [AttachmentIndexer.SweepEntry] {
        let messages = await (try? store.messages(accountID: account.id)) ?? []
        let labels = lock.withLock { labelCatalog }
        return messages.map { message in
            AttachmentIndexer.SweepEntry(
                messageID: message.id,
                folderID: Self.primaryFolderID(for: message, labels: labels)
            )
        }
    }

    /// Cache-only raw source for indexing: original bytes first, then the
    /// legacy decoded-text cache. Never fetches (ADR-0078 §2).
    private func cachedRawMessageForIndexing(messageID: String) async -> String? {
        if let data = try? await readCache?.cachedRawMessageData(accountID: account.id, messageID: messageID),
           !data.isEmpty {
            return IMAPMessageBodyParser().rawMessageString(from: data)
        }
        return try? await readCache?.cachedRawSource(accountID: account.id, messageID: messageID)
    }

    private func requireConnectionGeneration(_ expected: UUID) throws {
        try lock.withLock {
            guard connectionGeneration == expected else { throw MailBackendError.notConnected }
        }
    }

    public func disconnect() async {
        let (continuations, cancelledLiveTask, cancelledBodyFetches) = lock.withLock {
            () -> ([AsyncStream<MailEvent>.Continuation], Task<Void, Never>?, [InFlightBodyFetch]) in
            isConnected = false
            connectionGeneration = UUID()
            isCatchingUp = false
            completedFolders.removeAll()
            listingReplays.removeAll()
            completeSnapshot = false
            listingGeneration = UUID()
            freshDeliveryRegistry.removeAll()
            scheduledPollTask?.cancel()
            scheduledPollTask = nil
            recoveredSchedules = false
            if let scheduledSession { GmailScheduledSessionRegistry.shared.retire(scheduledSession, accountID: account.id) }
            scheduledSession = nil
            initialSyncTask?.cancel()
            initialSyncTask = nil
            let existingLiveTask = liveSyncTask
            liveSyncTask = nil
            liveSyncActiveMode = nil
            reconcileTask?.cancel()
            reconcileTask = nil
            let bodyFetches = Array(inFlightBodyFetches.values)
            inFlightBodyFetches.removeAll()
            cachedFolderRefreshTasks.values.forEach { $0.cancel() }
            cachedFolderRefreshTasks.removeAll()
            refreshedCachedFolders.removeAll()
            cachedHeaderIndex = nil
            headerIndexWarmTask?.task.cancel()
            headerIndexWarmTask = nil
            bodySearchFTSIndex.clear()
            searchMetadataCache.removeAll(keepingCapacity: false)
            searchMetadataCacheOrder.removeAll(keepingCapacity: false)
            let values = Array(subscribers.values)
            subscribers.removeAll()
            return (values, existingLiveTask, bodyFetches)
        }
        for bodyFetch in cancelledBodyFetches {
            bodyFetch.cancelAll()
        }
        cancelledLiveTask?.cancel()
        await cancelledLiveTask?.value
        await scheduledDelivery.cancel()
        await draftOperations.deactivate()
        await attachmentIndexer?.stop()
        continuations.forEach { $0.finish() }
    }

    // MARK: Folders and listing

    public func folders() async throws -> [Folder] {
        try requireConnected()
        let labels = lock.withLock { labelCatalog }
        let localCounts = await (try? store.labelCounts(accountID: account.id)) ?? [:]
        return Self.folders(from: labels, localCounts: localCounts)
    }

    /// Reads cached Gmail label roles without requiring a live connection so offline
    /// cache-only search retains authoritative folder and Trash/Spam roles.
    public func cachedFolders() async throws -> [Folder] {
        let inMemoryLabels = lock.withLock { labelCatalog }
        let labels: [GmailLabel] = if !inMemoryLabels.isEmpty {
            inMemoryLabels
        } else {
            try await store.labels(accountID: account.id)
        }
        guard !labels.isEmpty else {
            throw MailBackendError.notConnected
        }
        let localCounts = await (try? store.labelCounts(accountID: account.id)) ?? [:]
        var folders = Self.folders(from: labels, localCounts: localCounts)
        // Always expose Gmail's canonical TRASH and SPAM roles even for partial offline
        // snapshots so cache-only callers retain fail-closed Trash/Spam exclusion.
        if !folders.contains(where: { $0.role == .trash }) {
            let count = localCounts["TRASH"]
            folders.append(Folder(
                id: "TRASH",
                name: "Trash",
                role: .trash,
                unreadCount: count?.unread ?? 0,
                totalCount: count?.total ?? 0
            ))
        }
        if !folders.contains(where: { $0.role == .spam }) {
            let count = localCounts["SPAM"]
            folders.append(Folder(
                id: "SPAM",
                name: "Spam",
                role: .spam,
                unreadCount: count?.unread ?? 0,
                totalCount: count?.total ?? 0
            ))
        }
        return folders
    }

    public func cachedFolders(in sourceID: MailSourceID) async throws -> [Folder] {
        try validateSource(sourceID)
        return try await cachedFolders()
    }

    public func refresh(folder: Folder) async throws {
        if let syncReconciler {
            try await reconcileExclusive(syncReconciler)
            return
        }
        do {
            let page = try await remoteMessages(in: folder, pageToken: nil)
            emit(.messagesUpdated(folderID: folder.id, messageIDs: page.headers.map(\.id)))
        } catch {
            if !Task.isCancelled, !(error is CancellationError) { recordSyncFailure(error) }
            throw Self.providerNeutralError(error)
        }
    }

    public func applyRetention(folderID: Folder.ID, retentionDays: Int?, keepsBodies: Bool) async {
        await applyRetention(
            folderID: folderID,
            retentionDays: retentionDays,
            keepsBodies: keepsBodies,
            keepingMessageIDs: []
        )
    }

    public func applyRetention(
        folderID: Folder.ID,
        retentionDays: Int?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<MessageHeader.ID>
    ) async {
        try? await applyRetention(
            policies: [folderID: FolderBodyRetention(days: retentionDays, keepsBodies: keepsBodies)],
            sourceID: MailSourceID(accountID: account.id, mailboxID: account.id),
            keepingMessageIDs: keepingMessageIDs
        )
    }

    /// Applies all Gmail label policies in one pass over the local message summaries.
    public func applyRetention(
        policies: [Folder.ID: FolderBodyRetention], sourceID: MailSourceID, keepingMessageIDs: Set<MessageHeader.ID>
    ) async throws {
        try validateSource(sourceID)
        let active = policies.filter { !$0.value.keepsBodies || $0.value.days != nil }
        guard !active.isEmpty, let cache = readCache else { return }
        let now = Date().timeIntervalSince1970
        func expired(_ id: String, labels: [String], milliseconds: Double?) -> String? {
            guard !keepingMessageIDs.contains(id) else { return nil }
            return labels.contains { label in
                guard let policy = active[label] else { return false }
                guard policy.keepsBodies else { return true }
                guard let days = policy.days, let milliseconds else { return false }
                return milliseconds / 1000 < now - Double(days) * 86400
            } ? id : nil
        }
        let evicted: Set<String>
        do {
            if let scanner = store as? any GmailMessageSummaryScanning {
                evicted = try await Set(scanner.messageSummaries(accountID: account.id).compactMap {
                    expired($0.id, labels: $0.labelIDs, milliseconds: $0.internalDateMilliseconds.map(Double.init))
                })
            } else {
                evicted = try await Set(store.messages(accountID: account.id).compactMap {
                    expired($0.id, labels: $0.labelIDs, milliseconds: $0.internalDate.flatMap(Double.init))
                })
            }
        } catch {
            recordSyncFailure(error)
            throw error
        }
        guard !evicted.isEmpty else { return }
        do {
            try await cache.removeCachedContent(accountID: account.id, messageIDs: evicted)
            evictCachedBodySearchText(messageIDs: evicted)
        } catch {
            recordSyncFailure(error)
            throw error
        }
    }

    /// Earliest instant a provider request may resume for this account.
    public var retryAvailableAt: Date? { transport.retryAvailableAt }

    /// A timestamp on the bounded account snapshot does not prove label coverage.
    public func hasIncompleteCache(in folder: Folder) -> Bool {
        lock.withLock { !completeSnapshot && !completedFolders.contains(folder.id) }
    }

    public func messages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        do {
            let page = try await serverMessages(in: folder, pageToken: pageToken)
            guard pageToken == nil else { return page }
            // After the page, because a row in it can already stand for a stored draft.
            return await (localDraftHeaders(in: folder) + page.headers, page.nextPageToken)
        } catch where pageToken == nil && Self.isOffline(error) {
            // Any other error must reach the user, also when this device has something to list.
            guard await !localDraftHeaders(in: folder).isEmpty else { throw error }
            recordSyncFailure(error)
            // No page follows, so Drafts would lose the stored Gmail drafts left out here.
            return try await (cachedMessageHeaders(in: folder, sourceID: mailboxSourceID), nil)
        }
    }

    private func serverMessages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        try requireConnected()
        // Every continuation includes a local offset. A cancelled caller or
        // another window may already have committed the next provider page.
        let parts = pageToken?.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false) ?? []
        let generation = lock.withLock { listingGeneration }
        let offset: Int
        if parts.first == "cached", parts.count >= 2, let index = Int(parts[1]), index >= 0, index <= Int.max - Self.pageSize {
            offset = index
        } else if let pageToken, pageToken != "remote:" {
            // Support opaque provider cursors issued before local replay.
            return try await remoteMessages(in: folder, pageToken: pageToken)
        } else {
            offset = 0
        }
        let labelID = folder.role == .allMail || folder.id.uppercased() == "ALL_MAIL" ? "ALL_MAIL" : folder.id
        if let pageToken, let replay = lock.withLock({ listingReplays[folder.id]?[pageToken] }) {
            return try await replayListing(replay, in: folder, generation: generation)
        }
        let cached = try await store.messages(
            accountID: account.id, labelID: labelID, offset: offset, limit: Self.pageSize + 1
        )
        let complete = !hasIncompleteCache(in: folder)
        if !cached.isEmpty || complete {
            let labels = lock.withLock { labelCatalog }
            let labelNameByID = Self.labelNameMap(from: labels)
            let headers = cached.prefix(Self.pageSize).map {
                Self.header(from: $0, folderID: folder.id, labelNameByID: labelNameByID)
            }
            // Distinguish a cache boundary from an ordinary local offset.
            // After expansion, a new window can cross that offset locally.
            let local = "cached:\(offset + headers.count)"
            let next = cached.count > Self.pageSize ? local : (complete ? nil : local + ":\(generation.uuidString):")
            if pageToken == nil { refreshCachedFolderInBackground(folder) }
            return (headers, next)
        }
        // Gmail's account-wide initial cursor cannot be used for a filtered
        // label. Start a label scan on demand, skipping the cached prefix.
        var cursor = parts.count == 4 && parts[2] == generation.uuidString && !parts[3].isEmpty ? String(parts[3]) : nil
        func continuation(_ token: String, appended: Int) -> String {
            "cached:\(offset + appended):\(generation.uuidString):\(token)"
        }
        var visited = Set<String>()
        // The default 250-row seed can fill five 50-row pages. Bound the
        // overlap work per request even for much larger warm caches.
        for _ in 0 ..< 6 {
            if let cursor { visited.insert(cursor) }
            let page = try await remoteMessages(in: folder, pageToken: cursor, skippingCached: pageToken != nil)
            // A concurrent window may have filled this boundary while the
            // provider request was in flight, making every result look cached.
            if let pageToken, let replay = lock.withLock({ listingReplays[folder.id]?[pageToken] }) {
                return try await replayListing(replay, in: folder, generation: generation)
            }
            if let next = page.nextPageToken {
                guard !next.isEmpty, !visited.contains(next) else { throw GmailAPIError.malformedResponse }
                cursor = next
                if page.headers.isEmpty { continue }
            }
            let next = page.nextPageToken.map { continuation($0, appended: page.headers.count) }
            try lock.withLock {
                guard generation == listingGeneration else { throw CancellationError() }
                if let pageToken, !page.headers.isEmpty {
                    listingReplays[folder.id, default: [:]][pageToken] = ListingReplay(ids: page.headers.map(\.id), next: next)
                }
                if next == nil {
                    completedFolders.insert(folder.id)
                    if syncReconciler == nil, cachedFolderRefreshTasks[folder.id] == nil {
                        refreshedCachedFolders[folder.id] = Date()
                    }
                }
            }
            return (page.headers, next)
        }
        // If the server returned only empty pages there is no visible row
        // from which the view can trigger a continuation. Surface retry.
        guard pageToken != nil else { throw GmailAPIError.malformedResponse }
        return ([], cursor.map { continuation($0, appended: 0) })
    }

    private func replayListing(_ replay: ListingReplay, in folder: Folder, generation: UUID) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        let local = try await cachedMessages(ids: replay.ids)
        let labels = try lock.withLock {
            guard generation == listingGeneration else { throw CancellationError() }
            return labelCatalog
        }
        let headers = replay.ids.compactMap { id -> MessageHeader? in
            guard let message = local[id], Self.belongs(message, to: folder) else { return nil }
            return Self.header(from: message, folderID: folder.id, labels: labels)
        }
        return (headers, replay.next)
    }

    private func refreshCachedFolderInBackground(_ folder: Folder) {
        let refreshKey = syncReconciler == nil ? folder.id : "__account__"
        lock.withLock {
            let startedAt = Date()
            guard isConnected, retryAvailableAt == nil, cachedFolderRefreshTasks[refreshKey] == nil,
                  startedAt.timeIntervalSince(refreshedCachedFolders[refreshKey] ?? .distantPast) >= 30 else { return }
            refreshedCachedFolders[refreshKey] = startedAt
            cachedFolderRefreshTasks[refreshKey] = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.withLock {
                        if self.refreshedCachedFolders[refreshKey] == startedAt {
                            self.cachedFolderRefreshTasks.removeValue(forKey: refreshKey)
                        }
                    }
                }
                do { try await refresh(folder: folder) }
                catch { if !Task.isCancelled { recordSyncFailure(error) } }
            }
        }
    }

    private func remoteMessages(in folder: Folder, pageToken: String?, skippingCached: Bool = false) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        try requireConnected()
        let requestLabelID: String? = (folder.role == .allMail || folder.id.uppercased() == "ALL_MAIL")
            ? nil
            : folder.id
        let page = try await transport.listMessages(
            labelID: requestLabelID,
            query: nil,
            pageToken: pageToken,
            maxResults: Self.pageSize,
            includeSpamTrash: folder.role == .spam || folder.role == .trash
        )
        var seen = Set<MessageHeader.ID>()
        let ids = page.messages.map(\.id).filter { seen.insert($0).inserted }
        let cached = try await cachedMessages(ids: ids)
        // A cached message may have entered this label since the last delta.
        // Refresh its membership before marking even the first page complete.
        let missing = ids.filter { id in
            guard let local = cached[id] else { return true }
            return !Self.belongs(local, to: folder)
        }
        let loaded = try await listingMetadata(missing)
        let labels = lock.withLock { labelCatalog }
        let headers = (skippingCached ? missing : ids).compactMap { id -> MessageHeader? in
            guard let message = loaded[id] ?? (skippingCached ? nil : cached[id]),
                  Self.belongs(message, to: folder) else { return nil }
            return Self.header(from: message, folderID: folder.id, labels: labels)
        }
        return (headers, page.nextPageToken)
    }

    private static func belongs(_ message: GmailMessage, to folder: Folder) -> Bool {
        GmailLabelVisibility.lists(
            message.labelIDs, under: folder.role == .allMail ? GmailLabelVisibility.allMailID : folder.id
        )
    }

    /// Reads messages from the store in one go when it can. IDs without a row are left out.
    private func cachedMessages(ids: [String]) async throws -> [String: GmailMessage] {
        if let reader = store as? any GmailStoreAcceleratedRead {
            return try await reader.messages(accountID: account.id, messageIDs: ids)
        }
        var found: [String: GmailMessage] = [:]
        for id in ids {
            found[id] = try await store.message(accountID: account.id, messageID: id)
        }
        return found
    }

    /// Commit a listing page as one batch so retrying an interrupted load
    /// never skips rows written by a partially successful group.
    private func listingMetadata(_ ids: [String]) async throws -> [String: GmailMessage] {
        guard !ids.isEmpty else { return [:] }
        let generation = lock.withLock { listingGeneration }
        let fetched = try await transport.getMessages(
            messageIDs: ids,
            format: .metadata,
            metadataHeaders: GmailAPIClient.requiredMetadataHeaders,
            maxConcurrentRequests: 4
        )
        var loaded: [String: GmailMessage] = [:]
        for id in ids {
            switch fetched[id] {
            case .success(let message): loaded[message.id] = message
            case .failure(.httpFailure(statusCode: 404)): continue // Deleted between list and get.
            case .failure(let error): throw error
            case nil: throw GmailAPIError.malformedResponse
            }
        }
        try Task.checkCancellation()
        guard lock.withLock({ listingGeneration == generation && isConnected }) else { throw CancellationError() }
        if !loaded.isEmpty {
            try await applyStoreDelta(GmailStoreDelta(accountID: account.id, upsertedMessages: Array(loaded.values)))
        }
        return loaded
    }

    public func enumerateMessages(in folder: Folder, pageToken: String?) async throws
        -> (headers: [MessageHeader], nextPageToken: String?) {
        try await remoteMessages(in: folder, pageToken: pageToken)
    }

    // MARK: Read operations

    /// Reads attachment metadata from locally stored payloads or parsed bodies, without fetching a message.
    public func cachedAttachmentMessages(in folders: [Folder]) async -> [CachedAttachmentMessage] {
        var messages: [CachedAttachmentMessage] = []
        await visitCachedMessages(in: folders) { messages.append($0) }
        return Task.isCancelled ? [] : messages
    }

    /// Streams from the owning local cache without collecting parsed message bodies.
    public func visitCachedAttachmentMessages(
        in folders: [Folder], sourceID: MailSourceID, visit: (CachedAttachmentMessage) async -> Void
    ) async {
        guard sourceID.accountID == account.id, sourceID.mailboxID == account.id else { return }
        await visitCachedMessages(in: folders, visit: visit)
    }

    private func visitCachedMessages(in folders: [Folder], visit: (CachedAttachmentMessage) async -> Void) async {
        guard !folders.isEmpty else { return }
        let labels = await (try? store.labels(accountID: account.id)) ?? []
        var cursor: String?
        while !Task.isCancelled, let page = try? await store.cachedSearchPage(
            accountID: account.id,
            afterMessageID: cursor,
            limit: 100
        ),
            let lastID = page.last?.id, cursor.map({ $0 < lastID }) ?? true {
            cursor = lastID
            for message in page {
                guard !Task.isCancelled else { return }
                let matches = folders.filter { GmailLabelVisibility.lists(message.labelIDs, under: $0.id) }
                guard !matches.isEmpty else { continue }
                let body: MessageBody
                if Self.hasAttachments(message.payload) {
                    body = Self.body(from: message)
                } else if let cached = try? await readCache?.cachedBody(accountID: account.id, messageID: message.id) {
                    body = cached
                } else { continue }
                guard !body.attachments.isEmpty else { continue }
                for folder in matches {
                    await visit(CachedAttachmentMessage(
                        folder: folder,
                        header: Self.header(from: message, folderID: folder.id, labels: labels),
                        body: body
                    ))
                }
            }
        }
    }

    /// Restricts cache reads to this Gmail account's mailbox.
    public func cachedAttachmentMessages(in folders: [Folder], sourceID: MailSourceID) async -> [CachedAttachmentMessage] {
        guard sourceID.accountID == account.id, sourceID.mailboxID == account.id else { return [] }
        return await cachedAttachmentMessages(in: folders)
    }

    public func body(for messageID: String) async throws -> MessageBody {
        try requireConnected()
        if let cached = try await readCache?.cachedBody(accountID: account.id, messageID: messageID) {
            if Self.hasBodyContent(cached) { return cached }
        }
        let cachedMessage = try await store.message(accountID: account.id, messageID: messageID)
        if cachedMessage == nil, let body = await localDraftBody(for: messageID) { return body }
        // A non-nil payload is not enough: label sync stores format=metadata
        // messages whose payload carries only headers. Serving those here
        // returned an empty body with no error, so the reader silently kept
        // the list snippet. Only a payload that yields actual content (or
        // attachments) can satisfy a body read without a full fetch.
        if let cachedMessage, cachedMessage.payload != nil {
            let inlineBody = Self.body(from: cachedMessage)
            if Self.hasBodyContent(inlineBody) {
                try await readCache?.storeBody(inlineBody, accountID: account.id)
                cacheNormalizedBodySearchText(for: inlineBody)
                return inlineBody
            }
        }
        return try await sharedRemoteBody(messageID: messageID)
    }

    /// How many callers share the download of a message. Internal for tests.
    func downloadCallerCount(messageID: String) -> Int {
        lock.withLock { inFlightBodyFetches[messageID]?.callerCount ?? 0 }
    }

    /// Downloads a message once, however many ask for it at the same time.
    private func sharedRemoteBody(messageID: String) async throws -> MessageBody {
        let (fetch, isOwner, generation): (InFlightBodyFetch, Bool, UUID) = try lock.withLock {
            guard isConnected else { throw MailBackendError.notConnected }
            if let existing = inFlightBodyFetches[messageID], existing.join() {
                return (existing, false, connectionGeneration)
            }
            let created = InFlightBodyFetch()
            inFlightBodyFetches[messageID] = created
            return (created, true, connectionGeneration)
        }
        let fetchID = fetch.id
        if isOwner {
            fetch.start { [weak self] in
                guard let self else { throw CancellationError() }
                defer {
                    self.lock.withLock {
                        if self.inFlightBodyFetches[messageID]?.id == fetchID {
                            self.inFlightBodyFetches.removeValue(forKey: messageID)
                        }
                    }
                }
                try requireConnectionGeneration(generation)
                let fetched = try await transport.getMessage(messageID: messageID, format: .full)
                let parsedBody = Self.body(from: fetched)
                if fetched.payload != nil, Self.hasBodyContent(parsedBody) {
                    try await readCache?.storeBody(parsedBody, accountID: account.id)
                    cacheNormalizedBodySearchText(for: parsedBody)
                }
                if let readCache, let payload = fetched.payload {
                    for attachment in parsedBody.attachments {
                        if let resource = attachment.resource,
                           let separator = resource.firstIndex(of: "|") {
                            let partKey = String(resource[resource.index(after: separator)...])
                            if let part = Self.part(in: payload, id: partKey),
                               let data = Self.inlineAttachmentData(part) {
                                try await readCache.storeAttachment(
                                    data,
                                    accountID: account.id,
                                    attachmentID: attachment.id
                                )
                            }
                        }
                    }
                }
                // Keep `gmail_messages` compact metadata when `gmail_bodies` owns body storage
                // so list/search header queries never decrypt multi-hundred-KB MIME payloads.
                let storedRecord = readCache != nil ? fetched.strippingInlineBodyData() : fetched
                try await applyStoreDelta(GmailStoreDelta(accountID: account.id, upsertedMessages: [storedRecord]))
                return parsedBody
            }
        }
        return try await fetch.waitForResult { [weak self] in
            self?.lock.withLock {
                if self?.inFlightBodyFetches[messageID]?.id == fetchID {
                    self?.inFlightBodyFetches.removeValue(forKey: messageID)
                }
            }
        }
    }

    public func rawSource(for messageID: String) async throws -> String {
        if let cached = try await readCache?.cachedRawSource(accountID: account.id, messageID: messageID) {
            return cached
        }
        let data = try await rawMessageData(for: messageID)
        return IMAPMessageBodyParser().rawMessageString(from: data)
    }

    /// Returns original MIME octets, including offline cache reads and legacy-cache repair.
    public func rawMessageData(for messageID: String) async throws -> Data {
        if let cached = try await readCache?.cachedRawMessageData(accountID: account.id, messageID: messageID), !cached.isEmpty {
            return cached
        }
        try requireConnected()
        let message = try await transport.getMessage(messageID: messageID, format: .raw)
        guard let raw = message.raw, let data = Self.decodeBase64URL(raw), !data.isEmpty else {
            throw GmailAPIError.malformedResponse
        }
        try await readCache?.storeRawMessageData(data, accountID: account.id, messageID: messageID)
        // The source is now on device; index its attachments when the account
        // opted in (ADR-0078 §2). Folder is derived from the local store only.
        if let cached = try? await store.message(accountID: account.id, messageID: messageID) {
            let labels = lock.withLock { labelCatalog }
            await attachmentIndexer?.noteSourceCached(
                messageID: messageID,
                folderID: Self.primaryFolderID(for: cached, labels: labels)
            )
        }
        return data
    }

    /// Restricts original source access to this Gmail account's own mailbox.
    public func rawMessageData(for messageID: String, sourceID: MailSourceID) async throws -> Data {
        try validateSource(sourceID)
        return try await rawMessageData(for: messageID)
    }

    public func downloadAttachment(_ attachment: Attachment) async throws -> Data {
        try requireConnected()
        // The first component is intentionally not interpreted as a URL;
        // Gmail IDs are opaque and can contain URL-significant characters.
        guard let resource = attachment.resource,
              let separator = resource.firstIndex(of: "|") else {
            throw MailBackendError.notFound(id: attachment.id)
        }
        return try await downloadAttachment(
            messageID: String(resource[..<separator]),
            attachmentID: String(resource[resource.index(after: separator)...]),
            attachment: attachment
        )
    }

    /// Reads one cached message by ID, preserving the requested label membership without network access.
    public func cachedMessageHeader(messageID: MessageHeader.ID, folderID: Folder.ID) async -> MessageHeader? {
        await cachedMessageHeaders(messageIDs: [messageID], folderID: folderID)[messageID]
    }

    /// Reads cached messages by ID with one store read and one label lookup, without network access.
    public func cachedMessageHeaders(
        messageIDs: [MessageHeader.ID], folderID: Folder.ID
    ) async -> [MessageHeader.ID: MessageHeader] {
        guard !messageIDs.isEmpty else { return [:] }
        let messages = await (try? cachedMessages(ids: messageIDs)) ?? [:]
        let members = messages.values.filter { GmailLabelVisibility.lists($0.labelIDs, under: folderID) }
        var headers: [MessageHeader.ID: MessageHeader] = [:]
        if !members.isEmpty, let labels = try? await store.labels(accountID: account.id) {
            let labelNameByID = Self.labelNameMap(from: labels)
            for message in members {
                headers[message.id] = Self.header(from: message, folderID: folderID, labelNameByID: labelNameByID)
            }
        }
        if folderID == Self.draftsFolder.id, messageIDs.contains(where: { messages[$0] == nil }) {
            let missing = Set(messageIDs).subtracting(messages.keys)
            for header in await localDraftHeaders(in: Self.draftsFolder) where missing.contains(header.id) {
                headers[header.id] = header
            }
        }
        return headers
    }

    /// Returns unexpired Gmail History fresh-delivery message IDs observed at or after `since`.
    public func freshDeliveryMessageIDs(since: Date) async -> Set<MessageHeader.ID> {
        freshDeliveryRegistry.messageIDs(since: since)
    }

    /// Reads cached label membership without fetching MIME data or using the primary folder.
    public func cachedMessageHeaders(in folder: Folder, sourceID: MailSourceID) async throws -> [MessageHeader] {
        try await cachedMessageHeaders(in: folder, sourceID: sourceID, limit: Int.max, since: nil)
    }

    /// Returns at most `limit` newest cached headers in `folder` without network access, optionally bounded by `since`.
    public func cachedMessageHeaders(
        in folder: Folder,
        sourceID: MailSourceID,
        limit: Int,
        since: Date?
    ) async throws -> [MessageHeader] {
        try validateSource(sourceID)
        guard limit > 0 else { return [] }
        try Task.checkCancellation()
        let labels = try await store.labels(accountID: account.id)
        let cached: [GmailMessage]
        if folder.role == .allMail || folder.id == "ALL_MAIL" {
            cached = try await store.allMailMessages(accountID: account.id, since: since, limit: limit)
        } else {
            cached = try await store.boundedMessages(
                accountID: account.id,
                labelID: folder.id,
                since: since,
                limit: limit
            )
        }
        try Task.checkCancellation()
        let labelNameByID = Self.labelNameMap(from: labels)
        let headers = cached.map { Self.header(from: $0, folderID: folder.id, labelNameByID: labelNameByID) }
        let localDrafts = await localDraftHeaders(in: folder).filter { $0.date >= since ?? .distantPast }
        guard !localDrafts.isEmpty else { return headers }
        return Array((localDrafts + headers).sorted { $0.date > $1.date }.prefix(limit))
    }

    /// Finds cached members across label memberships without connecting or fetching message content.
    public func cachedConversation(around anchor: ConversationMember,
                                   includeSpamAndTrash: Bool) async throws -> ConversationSnapshot {
        guard anchor.sourceID == mailboxSourceID else { throw ConversationLookupError.foreignSource }
        let generation = lock.withLock { connectionGeneration }
        try checkSearch(generation)
        let labels = try await store.labels(accountID: account.id)
        let cachedAnchor = try await store.message(accountID: account.id, messageID: anchor.header.id)
        try checkSearch(generation)
        let nativeID = cachedAnchor?.threadID.flatMap { $0.isEmpty ? nil : $0 }
            ?? (anchor.header.threadID.isEmpty ? anchor.header.id : anchor.header.threadID)
        let selectedFolderID = cachedAnchor.map {
            Self.conversationFolderID(for: $0, preferred: anchor.header.folderID, labels: labels)
        } ?? anchor.header.folderID
        let selected = ConversationMember(
            sourceID: anchor.sourceID,
            header: anchor.header.withIdentity(anchor.header.id, folderID: selectedFolderID),
            folderGeneration: selectedFolderID == anchor.header.folderID ? anchor.folderGeneration : nil,
            references: anchor.references
        )
        var members = [selected]
        var seen: Set<String> = [anchor.header.id]
        var cursor: String?
        while true {
            try checkSearch(generation)
            let page = try await store.cachedConversationMessages(
                accountID: account.id,
                threadID: nativeID,
                afterMessageID: cursor,
                limit: 100
            )
            try checkSearch(generation)
            for message in page {
                guard seen.insert(message.id).inserted else { continue }
                if !includeSpamAndTrash, message.labelIDs.contains("SPAM") || message.labelIDs.contains("TRASH") { continue }
                members.append(Self.conversationMember(
                    for: message,
                    sourceID: anchor.sourceID,
                    preferredFolderID: selectedFolderID,
                    labels: labels
                ))
            }
            guard let last = page.last else { break }
            if let cursor, last.id <= cursor { throw ConversationLookupError.invalidSnapshot }
            cursor = last.id
        }
        try checkSearch(generation)
        return try ConversationSnapshot(anchor: selected.location, members: members, coverage: .cached,
                                        excludedFolderIDs: includeSpamAndTrash ? [] : ["SPAM", "TRASH"])
    }

    /// Consented remote discovery through `users.threads.get` in metadata
    /// format — one bounded request resolves the whole native thread; bodies
    /// and attachments stay lazy (ADR-0074 §3). The account's consent is
    /// enforced here at invocation, not only by the caller.
    public func loadRelatedConversation(
        around anchor: ConversationMember,
        includeSpamAndTrash: Bool,
        continuation: String?,
        onUpdate: @escaping @Sendable (ConversationSnapshot) async -> Void
    ) async throws -> ConversationSnapshot {
        guard anchor.sourceID == mailboxSourceID else { throw ConversationLookupError.foreignSource }
        guard relatedConversationConsent != nil else { throw unsupported() }
        guard await relatedConversationConsent?.isRelatedConversationConsented(accountID: account.id) == true else {
            throw ConversationLookupError.consentRequired
        }
        try requireConnected()
        let generation = lock.withLock { connectionGeneration }
        try checkSearch(generation)
        let labels = try await store.labels(accountID: account.id)
        let cachedAnchor = try await store.message(accountID: account.id, messageID: anchor.header.id)
        var threadID = cachedAnchor?.threadID.flatMap { $0.isEmpty ? nil : $0 }
        if threadID == nil {
            let candidate = anchor.header.threadID
            threadID = candidate.isEmpty || candidate == anchor.header.id ? nil : candidate
        }
        if threadID == nil {
            // Older cache records predate stored thread IDs: one minimal
            // message lookup resolves the anchor's native thread ID.
            let fetched = try await transport.getMessage(messageID: anchor.header.id, format: .minimal)
            try checkSearch(generation)
            threadID = fetched.threadID.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let threadID else { throw ConversationLookupError.invalidSnapshot }

        let excludedFolderIDs: [Folder.ID] = includeSpamAndTrash ? [] : ["SPAM", "TRASH"]
        try await onUpdate(ConversationSnapshot(
            anchor: anchor.location, members: [anchor], coverage: .loading,
            excludedFolderIDs: excludedFolderIDs
        ))
        let thread = try await transport.getThread(
            threadID: threadID, metadataHeaders: GmailAPIClient.requiredMetadataHeaders
        )
        try checkSearch(generation)

        var members: [ConversationMember] = []
        var seen: Set<String> = []
        var discoveredMessages: [GmailMessage] = []
        for message in thread.messages {
            guard seen.insert(message.id).inserted else { continue }
            if !includeSpamAndTrash, message.labelIDs.contains("SPAM") || message.labelIDs.contains("TRASH") {
                continue
            }
            discoveredMessages.append(message)
            // The selected message keeps its original identity and folder
            // context even when the thread root changes (ADR-0074 §5).
            if message.id == anchor.header.id {
                members.append(anchor)
                continue
            }
            members.append(Self.conversationMember(
                for: message,
                sourceID: anchor.sourceID,
                preferredFolderID: anchor.header.folderID,
                labels: labels
            ))
        }
        if !members.contains(where: { $0.location == anchor.location }) {
            members.append(anchor)
        }

        // Persist discovered metadata through the provider-owned store only;
        // a metadata payload never replaces a richer cached one (§10). The
        // write is best-effort cache enrichment — the snapshot is already
        // materialized, so a failed apply only loses offline reuse.
        var upserts: [GmailMessage] = []
        for message in discoveredMessages {
            let existing = try await store.message(accountID: account.id, messageID: message.id)
            if existing?.payload == nil { upserts.append(message) }
        }
        if !upserts.isEmpty {
            try? await applyStoreDelta(GmailStoreDelta(accountID: account.id, upsertedMessages: upserts))
        }
        try checkSearch(generation)

        let final = try ConversationSnapshot(
            anchor: anchor.location, members: members, coverage: .completeForScope,
            excludedFolderIDs: excludedFolderIDs
        )
        await onUpdate(final)
        return final
    }

    public func search(_ query: SearchQuery) async throws -> [MessageHeader] {
        try await performSearch(query, onUpdate: nil)
    }

    /// Publishes source-validated cached matches and bounded Gmail pages as they arrive.
    public func searchWithProgress(
        _ query: SearchQuery,
        sourceID: MailSourceID?,
        onUpdate: @escaping MailSearchProgressHandler
    ) async throws -> [MessageHeader] {
        try validateSource(sourceID)
        return try await performSearch(query, onUpdate: onUpdate)
    }

    private func performSearch(_ query: SearchQuery, onUpdate: MailSearchProgressHandler?) async throws -> [MessageHeader] {
        try Task.checkCancellation()
        let generation = lock.withLock { connectionGeneration }
        let cachedCatalog = lock.withLock { labelCatalog }
        let labels: [GmailLabel] = if !cachedCatalog.isEmpty {
            cachedCatalog
        } else {
            try await store.labels(accountID: account.id)
        }
        let labelNameByID = Self.labelNameMap(from: labels)
        try requireConnectionGeneration(generation)
        let localOnly = query.execution == .cacheOnly
            || (query.execution == .cacheThenServer && (retryAvailableAt != nil || !lock.withLock { isConnected }))
        if localOnly {
            let cached = try await cachedSearch(
                query,
                labels: labels,
                labelNameByID: labelNameByID,
                generation: generation,
                previewOnly: false,
                onUpdate: onUpdate
            )
            try checkSearch(generation)
            return cached
        }
        try requireConnected()
        let scope = Self.searchScope(for: query)
        let trimmedFreeText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldPaceShortPrefixRemote = onUpdate != nil
            && query.execution == .cacheThenServer
            && !trimmedFreeText.isEmpty
            && trimmedFreeText.count < 3
            && query.from == nil
            && query.to == nil
            && query.subject == nil
        // Fire the first Gmail server search page concurrently with local cache preview so
        // network round-trip latency overlaps with local matching instead of waiting on it.
        // For 1-2 character free-text prefixes during interactive typing, pause briefly so
        // rapid mid-word keystrokes avoid launching doomed remote Workspace quota bursts.
        let firstServerPageTask: Task<GmailMessagePage, Error>? = query.execution == .serverOnly
            ? nil
            : Task { [transport, scope, shouldPaceShortPrefixRemote] in
                if shouldPaceShortPrefixRemote {
                    try await Task.sleep(nanoseconds: 150_000_000)
                }
                return try await transport.listMessages(
                    labelID: scope.labelID,
                    query: scope.query,
                    pageToken: nil,
                    maxResults: Self.pageSize,
                    includeSpamTrash: scope.includeSpamTrash
                )
            }
        defer { firstServerPageTask?.cancel() }

        if query.execution != .serverOnly {
            _ = try await cachedSearch(
                query,
                labels: labels,
                labelNameByID: labelNameByID,
                generation: generation,
                previewOnly: true,
                onUpdate: onUpdate
            )
            try checkSearch(generation)
        }

        var result: [MessageHeader] = []
        var seen = Set<MessageHeader.ID>()
        var pageToken: String?
        var visited = Set<String?>()
        var receivedPage = false
        var usedPrefetchedFirstPage = false
        do {
            repeat {
                try Task.checkCancellation()
                try requireConnectionGeneration(generation)
                guard visited.insert(pageToken).inserted else { throw Self.incompleteSearchError }
                let isFirstPage = pageToken == nil
                let page: GmailMessagePage
                if !usedPrefetchedFirstPage, isFirstPage, let firstServerPageTask {
                    usedPrefetchedFirstPage = true
                    page = try await firstServerPageTask.value
                } else {
                    page = try await transport.listMessages(
                        labelID: scope.labelID,
                        query: scope.query,
                        pageToken: pageToken,
                        maxResults: Self.pageSize,
                        includeSpamTrash: scope.includeSpamTrash
                    )
                }
                try Task.checkCancellation()
                try requireConnectionGeneration(generation)
                receivedPage = true
                let references = page.messages.filter { seen.insert($0.id).inserted }
                let leadStreamingCount = 16
                if isFirstPage, onUpdate != nil, references.count > leadStreamingCount {
                    // Hydrate and emit the visible viewport batch first so the first server
                    // results appear in ~1/3 the time instead of waiting for all 50 hits.
                    let leadBatch = try await searchHeaders(
                        Array(references.prefix(leadStreamingCount)),
                        folderID: query.folderID,
                        labels: labels,
                        labelNameByID: labelNameByID,
                        generation: generation
                    )
                    result.append(contentsOf: leadBatch)
                    try checkSearch(generation)
                    await onUpdate?(MailSearchUpdate(headers: leadBatch, coverage: .server))
                    try Task.checkCancellation()
                    try requireConnectionGeneration(generation)

                    let tailBatch = try await searchHeaders(
                        Array(references.dropFirst(leadStreamingCount)),
                        folderID: query.folderID,
                        labels: labels,
                        labelNameByID: labelNameByID,
                        generation: generation
                    )
                    result.append(contentsOf: tailBatch)
                    try checkSearch(generation)
                    await onUpdate?(MailSearchUpdate(headers: tailBatch, coverage: .server))
                } else {
                    let batch = try await searchHeaders(
                        references,
                        folderID: query.folderID,
                        labels: labels,
                        labelNameByID: labelNameByID,
                        generation: generation
                    )
                    result.append(contentsOf: batch)
                    try checkSearch(generation)
                    await onUpdate?(MailSearchUpdate(headers: batch, coverage: .server))
                }
                try Task.checkCancellation()
                try requireConnectionGeneration(generation)
                pageToken = page.nextPageToken
            } while pageToken != nil
        } catch {
            firstServerPageTask?.cancel()
            try Task.checkCancellation()
            try requireConnectionGeneration(generation)
            if !receivedPage, query.execution == .cacheThenServer, Self.searchCanUseCache(error) {
                return try await cachedSearch(
                    query,
                    labels: labels,
                    labelNameByID: labelNameByID,
                    generation: generation,
                    previewOnly: false,
                    onUpdate: onUpdate
                )
            }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Self.providerNeutralError(error)
        }
        try checkSearch(generation)
        if query.execution != .serverOnly {
            let localAttachmentHits = try await localAttachmentSearchMatches(
                for: query,
                scope: scope,
                labels: labels,
                labelNameByID: labelNameByID,
                excluding: seen,
                generation: generation
            )
            if !localAttachmentHits.isEmpty {
                result.append(contentsOf: localAttachmentHits)
                await onUpdate?(MailSearchUpdate(headers: localAttachmentHits, coverage: .server))
            }
        }
        try checkSearch(generation)
        await onUpdate?(MailSearchUpdate(headers: [], coverage: .server, isComplete: true))
        try Task.checkCancellation()
        try requireConnectionGeneration(generation)
        return result
    }

    private func shouldQueryLocalAttachmentIndex(trimmedText: String) -> Bool {
        guard !trimmedText.isEmpty,
              Self.isPlainPositiveSearchText(trimmedText),
              localSearchIndex != nil,
              let attachmentIndexConsent
        else { return false }
        return attachmentIndexConsent.isEnabled(accountID: account.id)
    }

    private func localAttachmentSearchMatches(
        for query: SearchQuery,
        scope: SearchScope,
        labels: [GmailLabel],
        labelNameByID: [String: String],
        excluding seen: Set<MessageHeader.ID>,
        generation: UUID
    ) async throws -> [MessageHeader] {
        let trimmedText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shouldQueryLocalAttachmentIndex(trimmedText: trimmedText),
              let localSearchIndex
        else { return [] }
        let attachmentHitIDs = await localSearchIndex.matchingAttachmentMessageIDs(
            for: query,
            account: account
        )
        try checkSearch(generation)
        let candidateIDs = attachmentHitIDs.subtracting(seen)
        guard !candidateIDs.isEmpty else { return [] }

        let prepared = query.prepared()
        let prefetched: [String: GmailMessage]
        if let accelerated = store as? any GmailStoreAcceleratedRead {
            prefetched = await (try? accelerated.messages(accountID: account.id, messageIDs: Array(candidateIDs))) ?? [:]
        } else {
            prefetched = [:]
        }

        var matches: [MessageHeader] = []
        for messageID in candidateIDs {
            try checkSearch(generation)
            let message: GmailMessage?
            if let cached = prefetched[messageID] {
                message = cached
            } else {
                message = try? await store.message(accountID: account.id, messageID: messageID)
            }
            guard let message else { continue }
            if !scope.includeSpamTrash {
                guard !message.labelIDs.contains("SPAM"), !message.labelIDs.contains("TRASH") else { continue }
            }
            if let folderID = query.folderID, !folderID.isEmpty {
                guard GmailLabelVisibility.lists(message.labelIDs, under: folderID) else { continue }
            }
            let header = Self.header(
                from: message,
                folderID: query.folderID ?? Self.primaryFolderID(for: message, labels: labels),
                labelNameByID: labelNameByID
            )
            guard prepared.matchesMetadata(header) else { continue }
            matches.append(header)
        }
        return matches.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
    }

    /// Returns `true` only when free-text search terms contain plain positive keywords
    /// or balanced quoted phrases without backslash escapes (no negations like `-draft`,
    /// exact-word `+budget`, Gmail boolean/grouping syntax like `OR`/`{}`/`()`, inline
    /// Gmail operators like `from:`/`subject:`/`has:`/`label:` outside double quotes,
    /// backslash-escaped quotes inside phrases, or unbalanced quotes).
    private static func isPlainPositiveSearchText(_ text: String) -> Bool {
        var inQuotes = false
        var currentUnquoted = ""
        var currentQuoted = ""
        var hasContent = false

        func isValidUnquotedSegment(_ segment: String) -> Bool {
            if segment.contains(where: { $0 == "(" || $0 == ")" || $0 == "{" || $0 == "}" }) {
                return false
            }
            for rawToken in segment.split(whereSeparator: \.isWhitespace) {
                let token = String(rawToken)
                if token.hasPrefix("-") || token.hasPrefix("+") { return false }
                if token == "OR" || token == "AND" || token == "NOT" { return false }
                if token.range(of: #"^[A-Za-z][A-Za-z0-9_-]*:"#, options: .regularExpression) != nil {
                    return false
                }
                hasContent = true
            }
            return true
        }

        for char in text {
            if inQuotes {
                if char == "\\" {
                    // Local FTS phrase tokenizers split on `"` without unescaping `\"`;
                    // defer backslash-escaped phrases to Gmail's server search.
                    return false
                } else if char == "\"" {
                    if !currentQuoted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        hasContent = true
                    }
                    currentQuoted = ""
                    inQuotes = false
                } else {
                    currentQuoted.append(char)
                }
            } else if char == "\"" {
                if currentUnquoted.hasSuffix("-") || currentUnquoted.hasSuffix("+") || currentUnquoted.hasSuffix(":") {
                    return false
                }
                guard isValidUnquotedSegment(currentUnquoted) else { return false }
                currentUnquoted = ""
                inQuotes = true
            } else {
                currentUnquoted.append(char)
            }
        }
        guard !inQuotes else { return false }
        guard isValidUnquotedSegment(currentUnquoted) else { return false }
        return hasContent
    }

    /// Returns `true` when `text` contains an unquoted Gmail Spam/Trash scope operator
    /// (`in:anywhere`, `in:spam`, `in:trash`, `is:spam`, or `is:trash`). Operators inside
    /// double-quoted phrases (e.g. `"memo in:anywhere examples"`) are ignored, and
    /// backslash-escaped quotes inside quoted strings (`\"`, `\\`) are tracked cleanly.
    private static func containsUnquotedSpamOrTrashOperator(in text: String) -> Bool {
        let spamTrashOperators: Set<String> = [
            "in:anywhere",
            "in:spam",
            "in:trash",
            "is:spam",
            "is:trash"
        ]
        var inQuotes = false
        var escaping = false
        var unquoted = ""
        let delimiters = CharacterSet(charactersIn: "(){}")

        func segmentMatches(_ segment: String) -> Bool {
            for rawToken in segment.split(whereSeparator: \.isWhitespace) {
                let trimmed = rawToken
                    .trimmingCharacters(in: delimiters)
                    .lowercased()
                if spamTrashOperators.contains(trimmed) {
                    return true
                }
            }
            return false
        }

        for char in text {
            if inQuotes {
                if escaping {
                    escaping = false
                } else if char == "\\" {
                    escaping = true
                } else if char == "\"" {
                    inQuotes = false
                }
            } else if char == "\"" {
                if segmentMatches(unquoted) { return true }
                unquoted = ""
                inQuotes = true
            } else {
                unquoted.append(char)
            }
        }
        return !inQuotes && segmentMatches(unquoted)
    }

    private func checkSearch(_ generation: UUID) throws {
        try Task.checkCancellation()
        try requireConnectionGeneration(generation)
    }

    private static func searchCanUseCache(_ error: Error) -> Bool {
        if let error = error as? GmailAPIError {
            switch error {
            case .transportFailure, .quotaExceeded, .retryable(statusCode: 429, retryAfter: _): return true
            default: return false
            }
        }
        guard let error = error as? URLError else { return false }
        return [
            .notConnectedToInternet,
            .networkConnectionLost,
            .timedOut,
            .cannotConnectToHost,
            .cannotFindHost,
            .dnsLookupFailed
        ].contains(error.code)
    }

    private func applyStoreDelta(
        _ delta: GmailStoreDelta,
        adjustsServerLabelCounts: Bool = false
    ) async throws {
        let shouldAdjustCatalogCounts = adjustsServerLabelCounts
            && (!delta.upsertedMessages.isEmpty || !delta.removedMessageIDs.isEmpty)
            && lock.withLock { labelCatalog.contains { $0.messagesUnread != nil || $0.messagesTotal != nil } }
        var previousLabelsByMessageID: [String: Set<String>] = [:]
        if shouldAdjustCatalogCounts {
            let affectedIDs = Set(delta.upsertedMessages.map(\.id)).union(delta.removedMessageIDs)
            previousLabelsByMessageID.reserveCapacity(affectedIDs.count)
            for messageID in affectedIDs {
                if let existingLabels = try? await store.messageLabelIDs(accountID: account.id, messageID: messageID),
                   !existingLabels.isEmpty {
                    previousLabelsByMessageID[messageID] = Set(existingLabels)
                }
            }
        }
        guard let acceleratedStore = store as? any GmailStoreAcceleratedRead else {
            try await store.apply(delta)
            if shouldAdjustCatalogCounts {
                adjustLabelCatalogCounts(for: delta, previousLabelsByMessageID: previousLabelsByMessageID)
            }
            if !delta.removedMessageIDs.isEmpty {
                try? await localSearchIndex?.removeAttachmentText(
                    accountID: account.id,
                    messageIDs: delta.removedMessageIDs
                )
            }
            return
        }
        guard let transition = try await acceleratedStore.applyReturningVersionTransition(delta) else {
            lock.withLock { cachedHeaderIndex = nil }
            if shouldAdjustCatalogCounts {
                adjustLabelCatalogCounts(for: delta, previousLabelsByMessageID: previousLabelsByMessageID)
            }
            if !delta.removedMessageIDs.isEmpty {
                try? await localSearchIndex?.removeAttachmentText(
                    accountID: account.id,
                    messageIDs: delta.removedMessageIDs
                )
            }
            return
        }
        if shouldAdjustCatalogCounts {
            adjustLabelCatalogCounts(for: delta, previousLabelsByMessageID: previousLabelsByMessageID)
        }
        if delta.upsertedLabels.isEmpty, delta.removedLabelIDs.isEmpty {
            let labelsForDelta: ([GmailLabel], [String: String])? = lock.withLock {
                guard cachedHeaderIndex?.version == transition.before else {
                    cachedHeaderIndex = nil
                    return nil
                }
                let labels = labelCatalog
                return (labels, Self.labelNameMap(from: labels))
            }
            if let (labels, labelNameByID) = labelsForDelta {
                // Normalize upserted entries outside `lock` so active UI reads
                // are not stalled by string normalization during delta commits.
                let preparedEntries = delta.upsertedMessages.map {
                    CachedHeaderIndexEntry.make(from: $0, labels: labels, labelNameByID: labelNameByID)
                }
                lock.withLock {
                    guard cachedHeaderIndex?.version == transition.before else {
                        cachedHeaderIndex = nil
                        return
                    }
                    cachedHeaderIndex?.applyPreparedDelta(
                        upsertedEntries: preparedEntries,
                        removedMessageIDs: delta.removedMessageIDs,
                        newVersion: transition.after
                    )
                }
            }
        }
        if !delta.removedMessageIDs.isEmpty {
            try? await localSearchIndex?.removeAttachmentText(
                accountID: account.id,
                messageIDs: delta.removedMessageIDs
            )
        }
    }

    private func startSingleFlightHeaderIndexWarm(
        acceleratedStore: any GmailStoreAcceleratedRead,
        version: UInt64,
        labels: [GmailLabel],
        labelNameByID: [String: String],
        generation: UUID
    ) -> Task<CachedHeaderIndex, Error> {
        lock.withLock {
            if let existing = headerIndexWarmTask, existing.version == version {
                return existing.task
            }
            headerIndexWarmTask?.task.cancel()
            let task = Task<CachedHeaderIndex, Error> { [self] in
                defer {
                    lock.withLock {
                        if headerIndexWarmTask?.version == version {
                            headerIndexWarmTask = nil
                        }
                    }
                }
                let built = try await buildCachedHeaderIndex(
                    acceleratedStore: acceleratedStore,
                    version: version,
                    labels: labels,
                    labelNameByID: labelNameByID,
                    generation: generation
                )
                lock.withLock {
                    if connectionGeneration == generation {
                        cachedHeaderIndex = built
                    }
                }
                return built
            }
            headerIndexWarmTask = (version, task)
            return task
        }
    }

    private func buildCachedHeaderIndex(
        acceleratedStore: any GmailStoreAcceleratedRead,
        version: UInt64,
        labels: [GmailLabel],
        labelNameByID: [String: String],
        generation: UUID
    ) async throws -> CachedHeaderIndex {
        try checkSearch(generation)
        let limit = Self.maxIndexedHeaders
        let messages = try await acceleratedStore.newestCachedMessages(accountID: account.id, limit: limit + 1)
        try checkSearch(generation)
        let isComplete = messages.count <= limit
        let capped = isComplete ? messages : Array(messages.prefix(limit))

        var entries: [CachedHeaderIndexEntry] = []
        entries.reserveCapacity(capped.count)
        for message in capped {
            try Task.checkCancellation()
            let entry = CachedHeaderIndexEntry.make(
                from: message,
                labels: labels,
                labelNameByID: labelNameByID
            )
            entries.append(entry)
        }
        try Task.checkCancellation()
        let ftsIndex = GmailInMemoryFTSIndex()
        ftsIndex?.replaceAllHeaders(entries.map(\.ftsDocument))
        let oldest = capped.last
        var built = CachedHeaderIndex(
            version: version,
            isComplete: isComplete,
            oldestHeaderDate: oldest.map(GmailMessageDateOrdering.projectedDate(of:)),
            oldestMessageID: oldest?.id,
            entries: entries,
            indexByMessageID: [:],
            senderBuckets: [],
            bucketIndexBySender: [:],
            ftsIndex: ftsIndex
        )
        built.rebuildLookups()
        return built
    }

    private func warmCachedHeaderIndex(
        acceleratedStore: any GmailStoreAcceleratedRead,
        labels: [GmailLabel],
        labelNameByID: [String: String],
        generation: UUID
    ) async throws -> CachedHeaderIndex {
        let version = await acceleratedStore.currentMutationVersion()
        if let existing = lock.withLock({ cachedHeaderIndex }), existing.version == version {
            return existing
        }
        let task = startSingleFlightHeaderIndexWarm(
            acceleratedStore: acceleratedStore,
            version: version,
            labels: labels,
            labelNameByID: labelNameByID,
            generation: generation
        )
        let built = try await task.value
        try checkSearch(generation)
        return built
    }

    /// Scans only the newest 500 cached rows when a `.cacheThenServer` preview arrives
    /// before the full 25k header index has warmed, preventing local preview from
    /// stalling both the UI and page-1 Gmail server hydration.
    private func fastColdPreviewSearch(
        _ query: SearchQuery,
        prepared: PreparedSearchQuery,
        acceleratedStore: any GmailStoreAcceleratedRead,
        labels: [GmailLabel],
        labelNameByID: [String: String],
        generation: UUID,
        onUpdate: MailSearchProgressHandler?
    ) async throws -> [MessageHeader] {
        try checkSearch(generation)
        let scope = Self.searchScope(for: query)
        let newest = try await acceleratedStore.newestCachedMessages(accountID: account.id, limit: 500)
        try checkSearch(generation)
        var results: [MessageHeader] = []
        for message in newest {
            try Task.checkCancellation()
            let entry = CachedHeaderIndexEntry.make(
                from: message,
                labels: labels,
                labelNameByID: labelNameByID
            )
            guard scope.includes(entry.labelIDs, folderID: query.folderID) else { continue }
            let effectiveFolderID = query.folderID ?? entry.header.folderID
            if entry.matches(prepared, effectiveFolderID: effectiveFolderID) {
                let header = effectiveFolderID == entry.header.folderID
                    ? entry.header
                    : Self.copyHeader(entry.header, folderID: effectiveFolderID)
                results.append(header)
            }
        }
        try checkSearch(generation)
        if !results.isEmpty {
            await onUpdate?(MailSearchUpdate(headers: results, coverage: .cached, replacesResults: true))
        }
        return results
    }

    private func cachedSearch(
        _ query: SearchQuery,
        labels: [GmailLabel],
        labelNameByID: [String: String],
        generation: UUID,
        previewOnly: Bool,
        onUpdate: MailSearchProgressHandler?
    ) async throws -> [MessageHeader] {
        let trimmedText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prepared = query.prepared()
        let scope = Self.searchScope(for: query)
        let attachmentHitIDs: Set<MessageHeader.ID>
        if !previewOnly, shouldQueryLocalAttachmentIndex(trimmedText: trimmedText), let localSearchIndex {
            attachmentHitIDs = await localSearchIndex.matchingAttachmentMessageIDs(
                for: query,
                account: account
            )
        } else {
            attachmentHitIDs = []
        }

        // Fast in-memory path backed by the incrementally maintained pre-normalized
        // header index: serves sender lookups, mailbox chat, and text search in
        // milliseconds without re-normalizing fields or discarding the index on writes.
        if let acceleratedStore = store as? any GmailStoreAcceleratedRead {
            if previewOnly {
                let version = await acceleratedStore.currentMutationVersion()
                let isWarm = lock.withLock { cachedHeaderIndex?.version == version }
                if !isWarm {
                    _ = startSingleFlightHeaderIndexWarm(
                        acceleratedStore: acceleratedStore,
                        version: version,
                        labels: labels,
                        labelNameByID: labelNameByID,
                        generation: generation
                    )
                    return try await fastColdPreviewSearch(
                        query,
                        prepared: prepared,
                        acceleratedStore: acceleratedStore,
                        labels: labels,
                        labelNameByID: labelNameByID,
                        generation: generation,
                        onUpdate: onUpdate
                    )
                }
            }
            let index = try await warmCachedHeaderIndex(
                acceleratedStore: acceleratedStore,
                labels: labels,
                labelNameByID: labelNameByID,
                generation: generation
            )
            try checkSearch(generation)

            var exactFromIndices: [Int]?
            var usedExactFrom = false
            if let normalizedFrom = prepared.normalizedFrom, !normalizedFrom.isEmpty {
                // O(1) exact email bucket lookup when `from` is a full address (e.g. SenderContextLoader),
                // or short-needle bucket scan when `from` is < 3 Unicode scalars; 3+ scalar substring
                // `from` queries delegate directly to the FTS5 `sender` column.
                if normalizedFrom.contains("@"),
                   let exactBucketIndices = index.bucketIndicesByEmail[normalizedFrom],
                   !exactBucketIndices.isEmpty {
                    var matched: [Int] = []
                    for bucketIdx in exactBucketIndices {
                        matched.append(contentsOf: index.senderBuckets[bucketIdx].indices)
                    }
                    if index.bucketIndicesByEmail.count > exactBucketIndices.count {
                        let exactSet = Set(exactBucketIndices)
                        for (bIdx, bucket) in index.senderBuckets.enumerated() where !exactSet.contains(bIdx) {
                            if (bucket.normalizedEmail.count > normalizedFrom.count
                                && SearchTextNormalizer.containsNormalized(bucket.normalizedEmail, needle: normalizedFrom))
                                || (bucket.normalizedName.count >= normalizedFrom.count
                                    && SearchTextNormalizer.containsNormalized(bucket.normalizedName, needle: normalizedFrom)) {
                                matched.append(contentsOf: bucket.indices)
                            }
                        }
                    }
                    exactFromIndices = matched
                    usedExactFrom = true
                } else if !GmailInMemoryFTSIndex.supportsTrigramMatch(forNormalized: normalizedFrom)
                    || index.ftsIndex == nil {
                    var matched: [Int] = []
                    for bucket in index.senderBuckets
                        where SearchTextNormalizer.containsNormalized(bucket.normalizedEmail, needle: normalizedFrom)
                        || (!bucket.normalizedName.isEmpty
                            && SearchTextNormalizer.containsNormalized(bucket.normalizedName, needle: normalizedFrom)) {
                        matched.append(contentsOf: bucket.indices)
                    }
                    exactFromIndices = matched
                    usedExactFrom = true
                }
            }

            let checksBodyAndAttachments = !previewOnly
                && !trimmedText.isEmpty
                && prepared.normalizedFrom != prepared.normalizedText
            var results: [MessageHeader] = []
            var bodyCandidates: [(messageID: String, header: MessageHeader, hasInlineBody: Bool)] = []
            var cachedBodyIDs: Set<String>?

            if checksBodyAndAttachments,
               GmailInMemoryFTSIndex.supportsTrigramMatch(forNormalized: prepared.normalizedText),
               let ftsIndex = index.ftsIndex,
               let headerDocIDs = ftsIndex.queryHeaderDocIDs(
                   for: prepared,
                   includeSenderClause: !usedExactFrom,
                   includeFreeTextClause: true
               ) {
                let exactFromSet = exactFromIndices.map(Set.init)
                var headerHitIndices: [Int] = []
                headerHitIndices.reserveCapacity(headerDocIDs.count)
                for docID in headerDocIDs {
                    if let idx = index.entryIndexByDocID[docID],
                       exactFromSet?.contains(idx) ?? true {
                        headerHitIndices.append(idx)
                    }
                }
                headerHitIndices.sort()

                var matchedMessageIDs = Set<String>()
                matchedMessageIDs.reserveCapacity(headerHitIndices.count)
                for idx in headerHitIndices {
                    try Task.checkCancellation()
                    let entry = index.entries[idx]
                    guard scope.includes(entry.labelIDs, folderID: query.folderID) else { continue }
                    let effectiveFolderID = query.folderID ?? entry.header.folderID
                    if entry.matches(prepared, effectiveFolderID: effectiveFolderID) {
                        let header = effectiveFolderID == entry.header.folderID
                            ? entry.header
                            : Self.copyHeader(entry.header, folderID: effectiveFolderID)
                        results.append(header)
                        matchedMessageIDs.insert(entry.messageID)
                    }
                }

                // O(|attachmentHitIDs|) lookup instead of scanning 100k non-matching headers.
                for attID in attachmentHitIDs where !matchedMessageIDs.contains(attID) {
                    guard let idx = index.indexByMessageID[attID],
                          exactFromSet?.contains(idx) ?? true else { continue }
                    let entry = index.entries[idx]
                    guard scope.includes(entry.labelIDs, folderID: query.folderID) else { continue }
                    let effectiveFolderID = query.folderID ?? entry.header.folderID
                    if entry.matchesMetadata(prepared, effectiveFolderID: effectiveFolderID) {
                        let header = effectiveFolderID == entry.header.folderID
                            ? entry.header
                            : Self.copyHeader(entry.header, folderID: effectiveFolderID)
                        results.append(header)
                        matchedMessageIDs.insert(entry.messageID)
                    }
                }

                // Only messages that actually have cached or inline bodies can match via body text.
                let ids = try await acceleratedStore.cachedBodyMessageIDs(accountID: account.id)
                cachedBodyIDs = ids
                if !ids.isEmpty || !index.inlineBodyIndices.isEmpty {
                    var bodyIndexSet = Set<Int>(index.inlineBodyIndices)
                    for bodyID in ids where !matchedMessageIDs.contains(bodyID) {
                        if let idx = index.indexByMessageID[bodyID] {
                            bodyIndexSet.insert(idx)
                        }
                    }
                    for idx in bodyIndexSet.sorted() where exactFromSet?.contains(idx) ?? true {
                        try Task.checkCancellation()
                        let entry = index.entries[idx]
                        guard !matchedMessageIDs.contains(entry.messageID),
                              scope.includes(entry.labelIDs, folderID: query.folderID) else { continue }
                        let effectiveFolderID = query.folderID ?? entry.header.folderID
                        if entry.matchesMetadata(prepared, effectiveFolderID: effectiveFolderID) {
                            let header = effectiveFolderID == entry.header.folderID
                                ? entry.header
                                : Self.copyHeader(entry.header, folderID: effectiveFolderID)
                            bodyCandidates.append((entry.messageID, header, entry.hasInlineBodyContent))
                        }
                    }
                }
            } else {
                let ftsDocIDs = index.ftsIndex?.queryHeaderDocIDs(
                    for: prepared,
                    includeSenderClause: !usedExactFrom,
                    includeFreeTextClause: !checksBodyAndAttachments
                )
                let candidateIndices: [Int]
                if let ftsDocIDs {
                    let exactFromSet = exactFromIndices.map(Set.init)
                    var mapped: [Int] = []
                    mapped.reserveCapacity(ftsDocIDs.count)
                    for docID in ftsDocIDs {
                        if let idx = index.entryIndexByDocID[docID],
                           exactFromSet?.contains(idx) ?? true {
                            mapped.append(idx)
                        }
                    }
                    mapped.sort()
                    candidateIndices = mapped
                } else if let exactFromIndices {
                    candidateIndices = exactFromIndices
                } else if previewOnly {
                    candidateIndices = Array(0 ..< min(index.entries.count, 500))
                } else {
                    candidateIndices = Array(index.entries.indices)
                }

                for idx in candidateIndices {
                    try Task.checkCancellation()
                    let entry = index.entries[idx]
                    guard scope.includes(entry.labelIDs, folderID: query.folderID) else { continue }
                    let effectiveFolderID = query.folderID ?? entry.header.folderID
                    if entry.matches(prepared, effectiveFolderID: effectiveFolderID) {
                        let header = effectiveFolderID == entry.header.folderID
                            ? entry.header
                            : Self.copyHeader(entry.header, folderID: effectiveFolderID)
                        results.append(header)
                    } else if checksBodyAndAttachments,
                              entry.matchesMetadata(prepared, effectiveFolderID: effectiveFolderID) {
                        let header = effectiveFolderID == entry.header.folderID
                            ? entry.header
                            : Self.copyHeader(entry.header, folderID: effectiveFolderID)
                        if attachmentHitIDs.contains(entry.messageID) {
                            results.append(header)
                        } else {
                            bodyCandidates.append((entry.messageID, header, entry.hasInlineBodyContent))
                        }
                    }
                }
            }

            if !bodyCandidates.isEmpty {
                let ids: Set<String>
                if let cachedBodyIDs {
                    ids = cachedBodyIDs
                } else {
                    let loadedIDs = try await acceleratedStore.cachedBodyMessageIDs(accountID: account.id)
                    cachedBodyIDs = loadedIDs
                    ids = loadedIDs
                }
                let matchedBodies = try await filterBodyCandidates(
                    bodyCandidates,
                    cachedBodyIDs: ids,
                    acceleratedStore: acceleratedStore,
                    prepared: prepared,
                    generation: generation
                )
                results.append(contentsOf: matchedBodies)
            }

            // When a very large mailbox exceeds `maxIndexedHeaders`, serve the indexed
            // newest headers first and stream only older rows rather than discarding
            // the index and rescanning the entire account.
            if !previewOnly, !index.isComplete,
               let oldestDate = index.oldestHeaderDate,
               let oldestID = index.oldestMessageID {
                var cursorDate = oldestDate
                var cursorID = oldestID
                let bodyIDs: Set<String>
                if let cachedBodyIDs {
                    bodyIDs = cachedBodyIDs
                } else if !trimmedText.isEmpty {
                    bodyIDs = try await acceleratedStore.cachedBodyMessageIDs(accountID: account.id)
                } else {
                    bodyIDs = []
                }
                while true {
                    try checkSearch(generation)
                    let page = try await acceleratedStore.cachedMessagesOlderThan(
                        accountID: account.id,
                        headerDate: cursorDate,
                        messageID: cursorID,
                        limit: Self.bodySearchBatchSize
                    )
                    guard !page.isEmpty else { break }
                    var pageBodyCandidates: [(messageID: String, header: MessageHeader, hasInlineBody: Bool)] = []
                    for message in page {
                        try Task.checkCancellation()
                        if index.indexByMessageID[message.id] != nil { continue }
                        guard scope.includes(message.labelIDs, folderID: query.folderID) else { continue }
                        let header = Self.header(
                            from: message,
                            folderID: query.folderID ?? Self.primaryFolderID(for: message, labels: labels),
                            labelNameByID: labelNameByID
                        )
                        if prepared.matches(header) {
                            results.append(header)
                        } else if !trimmedText.isEmpty, prepared.matchesMetadata(header) {
                            if attachmentHitIDs.contains(message.id) {
                                results.append(header)
                            } else {
                                let hasInline = Self.hasInlineBodyPayload(message)
                                if hasInline || bodyIDs.contains(message.id) {
                                    pageBodyCandidates.append((message.id, header, hasInline))
                                }
                            }
                        }
                    }
                    if !pageBodyCandidates.isEmpty {
                        let matchedBodies = try await filterBodyCandidates(
                            pageBodyCandidates,
                            cachedBodyIDs: bodyIDs,
                            acceleratedStore: acceleratedStore,
                            prepared: prepared,
                            generation: generation
                        )
                        results.append(contentsOf: matchedBodies)
                    }
                    guard let last = page.last else { break }
                    let nextDate = GmailMessageDateOrdering.projectedDate(of: last)
                    if nextDate > cursorDate || (nextDate == cursorDate && last.id >= cursorID) {
                        break
                    }
                    cursorDate = nextDate
                    cursorID = last.id
                }
            }

            let sorted = results.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
            if !previewOnly || !sorted.isEmpty {
                try checkSearch(generation)
                await onUpdate?(MailSearchUpdate(headers: sorted, coverage: .cached, replacesResults: true))
                try checkSearch(generation)
            }
            if !previewOnly {
                try checkSearch(generation)
                await onUpdate?(MailSearchUpdate(headers: [], coverage: .cached, isComplete: true))
                try checkSearch(generation)
            }
            return sorted
        }

        var cursor: String?
        var results: [MessageHeader] = []
        var first = true
        while true {
            try checkSearch(generation)
            let page = try await store.cachedSearchPage(accountID: account.id, afterMessageID: cursor, limit: 100)
            try checkSearch(generation)
            var batch: [MessageHeader] = []
            for message in page {
                try Task.checkCancellation()
                guard scope.includes(message.labelIDs, folderID: query.folderID) else { continue }
                let header = Self.header(
                    from: message,
                    folderID: query.folderID ?? Self.primaryFolderID(for: message, labels: labels),
                    labelNameByID: labelNameByID
                )
                if prepared.matches(header) {
                    batch.append(header)
                } else if !previewOnly, !trimmedText.isEmpty, prepared.matchesMetadata(header) {
                    if attachmentHitIDs.contains(message.id) {
                        batch.append(header)
                    } else if await cachedBodyMatchesQuery(messageID: message.id, prepared: prepared) {
                        batch.append(header)
                    }
                }
            }
            results.append(contentsOf: batch)
            if !previewOnly || !batch.isEmpty {
                try checkSearch(generation)
                await onUpdate?(MailSearchUpdate(headers: batch, coverage: .cached, replacesResults: first))
                try checkSearch(generation)
            }
            if previewOnly { break }
            guard let last = page.last else { break }
            if let cursor, last.id <= cursor { throw Self.incompleteSearchError }
            cursor = last.id
            first = false
        }
        if !previewOnly {
            try checkSearch(generation)
            await onUpdate?(MailSearchUpdate(headers: [], coverage: .cached, isComplete: true))
            try checkSearch(generation)
        }
        return results.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
    }

    private func filterBodyCandidates(
        _ candidates: [(messageID: String, header: MessageHeader, hasInlineBody: Bool)],
        cachedBodyIDs: Set<String>,
        acceleratedStore: any GmailStoreAcceleratedRead,
        prepared: PreparedSearchQuery,
        generation: UUID
    ) async throws -> [MessageHeader] {
        guard !prepared.normalizedText.isEmpty else { return [] }
        let eligible = candidates.filter { $0.hasInlineBody || cachedBodyIDs.contains($0.messageID) }
        guard !eligible.isEmpty else { return [] }

        let needle = prepared.normalizedText
        let indexedOutcome = bodySearchFTSIndex.searchIndexed(
            needle: needle,
            candidateMessageIDs: eligible.map(\.messageID)
        )
        var matched: [MessageHeader] = []
        var uncached: [(messageID: String, header: MessageHeader, hasInlineBody: Bool)] = []
        for item in eligible {
            if indexedOutcome.matchedIDs.contains(item.messageID) {
                matched.append(item.header)
            } else if indexedOutcome.unindexedIDs.contains(item.messageID) {
                uncached.append(item)
            }
        }
        guard !uncached.isEmpty else { return matched }

        for start in stride(from: 0, to: uncached.count, by: Self.bodySearchBatchSize) {
            try checkSearch(generation)
            let slice = Array(uncached[start ..< min(start + Self.bodySearchBatchSize, uncached.count)])
            let tableIDs = slice.filter { cachedBodyIDs.contains($0.messageID) }.map(\.messageID)
            let bodies = tableIDs.isEmpty
                ? [:]
                : try await acceleratedStore.cachedBodies(accountID: account.id, messageIDs: tableIDs)
            try checkSearch(generation)
            var normalizedBatch: [(String, String)] = []
            normalizedBatch.reserveCapacity(slice.count)
            for item in slice {
                let resolvedBody: MessageBody?
                if let body = bodies[item.messageID] {
                    resolvedBody = body
                } else if item.hasInlineBody {
                    resolvedBody = await cachedBody(for: item.messageID, sourceID: nil)
                } else {
                    resolvedBody = nil
                }
                guard let resolvedBody else { continue }
                let normalized = Self.normalizedBodySearchText(from: resolvedBody)
                normalizedBatch.append((item.messageID, normalized))
                if SearchTextNormalizer.containsNormalized(normalized, needle: needle) {
                    matched.append(item.header)
                }
            }
            if !normalizedBatch.isEmpty {
                storeNormalizedBodySearchTextBatch(normalizedBatch, generation: generation)
            }
        }
        return matched
    }

    private static func hasInlineBodyPayload(_ message: GmailMessage) -> Bool {
        if let raw = message.raw, !raw.isEmpty { return true }
        guard let payload = message.payload else { return false }
        return partHasInlineBodyData(payload)
    }

    private static func partHasInlineBodyData(_ part: GmailMessagePart) -> Bool {
        if let data = part.body?.data, !data.isEmpty {
            return true
        }
        return part.parts.contains(where: partHasInlineBodyData)
    }

    private static func normalizedBodySearchText(from body: MessageBody) -> String {
        var parts: [String] = []
        if let plain = body.plainText, !plain.isEmpty {
            parts.append(SearchTextNormalizer.normalized(plain))
        }
        if let html = body.html, !html.isEmpty,
           let stripped = try? HTMLTextStripper.visibleText(from: Data(html.utf8)),
           !stripped.isEmpty {
            parts.append(SearchTextNormalizer.normalized(stripped))
        }
        return parts.joined(separator: "\u{1F}")
    }

    private func cacheNormalizedBodySearchText(for body: MessageBody) {
        let normalized = Self.normalizedBodySearchText(from: body)
        bodySearchFTSIndex.upsert(messageID: body.messageID, normalizedText: normalized)
    }

    private func storeNormalizedBodySearchTextBatch(_ batch: [(String, String)], generation: UUID) {
        let isActive = lock.withLock { connectionGeneration == generation }
        guard isActive else { return }
        bodySearchFTSIndex.upsertBatch(
            batch.map { (messageID: $0.0, normalizedText: $0.1) }
        )
    }

    private func evictCachedBodySearchText(messageIDs: Set<String>) {
        guard !messageIDs.isEmpty else { return }
        bodySearchFTSIndex.remove(messageIDs: messageIDs)
    }

    private func cachedBodyMatchesQuery(
        messageID: MessageHeader.ID,
        prepared: PreparedSearchQuery
    ) async -> Bool {
        if let matched = bodySearchFTSIndex.matchesIfIndexed(
            messageID: messageID,
            needle: prepared.normalizedText
        ) {
            return matched
        }
        guard let body = await cachedBody(for: messageID, sourceID: nil) else { return false }
        let normalized = Self.normalizedBodySearchText(from: body)
        bodySearchFTSIndex.upsert(messageID: messageID, normalizedText: normalized)
        return SearchTextNormalizer.containsNormalized(normalized, needle: prepared.normalizedText)
    }

    private func cachedSearchMetadata(for messageID: String, generation: UUID) -> GmailMessage? {
        lock.withLock {
            guard connectionGeneration == generation else { return nil }
            return searchMetadataCache[messageID]
        }
    }

    private func storeSearchMetadata(_ message: GmailMessage, generation: UUID) {
        lock.withLock {
            guard connectionGeneration == generation else { return }
            if searchMetadataCache[message.id] == nil {
                searchMetadataCacheOrder.append(message.id)
                if searchMetadataCacheOrder.count > Self.maxSearchMetadataCacheEntries {
                    let evicted = searchMetadataCacheOrder.removeFirst()
                    searchMetadataCache.removeValue(forKey: evicted)
                }
            }
            searchMetadataCache[message.id] = message
        }
    }

    private func searchHeaders(
        _ references: [GmailMessageReference],
        folderID: String?,
        labels: [GmailLabel],
        labelNameByID: [String: String],
        generation: UUID
    ) async throws -> [MessageHeader] {
        guard !references.isEmpty else { return [] }
        let prefetchedFromStore: [String: GmailMessage]
        if let accelerated = store as? any GmailStoreAcceleratedRead {
            prefetchedFromStore = try await accelerated.messages(
                accountID: account.id,
                messageIDs: references.map(\.id)
            )
            try requireConnectionGeneration(generation)
        } else {
            prefetchedFromStore = [:]
        }

        var resolvedByID: [String: GmailMessage] = [:]
        var missingIDs: [String] = []
        var missingSeen = Set<String>()
        for reference in references {
            try Task.checkCancellation()
            try requireConnectionGeneration(generation)
            let messageID = reference.id
            if let cached = prefetchedFromStore[messageID] {
                resolvedByID[messageID] = cached
            } else if let inMemory = cachedSearchMetadata(for: messageID, generation: generation) {
                resolvedByID[messageID] = inMemory
            } else if !(store is any GmailStoreAcceleratedRead),
                      let cached = try await store.message(accountID: account.id, messageID: messageID) {
                try requireConnectionGeneration(generation)
                resolvedByID[messageID] = cached
            } else if missingSeen.insert(messageID).inserted {
                missingIDs.append(messageID)
            }
        }

        if !missingIDs.isEmpty {
            // Fetch lightweight metadata headers through the transport's batch
            // seam; search-only fetches stay in memory and never mutate the
            // persistent store.
            let fetched = try await transport.getMessages(
                messageIDs: missingIDs,
                format: .metadata,
                metadataHeaders: GmailAPIClient.requiredMetadataHeaders,
                maxConcurrentRequests: 4
            )
            try Task.checkCancellation()
            try requireConnectionGeneration(generation)
            for id in missingIDs {
                switch fetched[id] {
                case .success(let message):
                    storeSearchMetadata(message, generation: generation)
                    resolvedByID[id] = message
                case .failure(.httpFailure(statusCode: 404)):
                    // Deleted between listMessages and metadata hydration.
                    continue
                case .failure(let error):
                    throw error
                case nil:
                    throw GmailAPIError.malformedResponse
                }
            }
        }

        try Task.checkCancellation()
        try requireConnectionGeneration(generation)
        return references.compactMap { reference -> MessageHeader? in
            guard let message = resolvedByID[reference.id] else { return nil }
            return Self.header(
                from: message,
                folderID: folderID ?? Self.primaryFolderID(for: message, labels: labels),
                labelNameByID: labelNameByID
            )
        }
    }

    private static var incompleteSearchError: MailBackendError {
        .backendSpecific(message: String(
            localized: "Gmail stopped before every result was loaded. Search again.",
            bundle: .module
        ))
    }

    // MARK: Drafts, send, and provider identities

    public func save(draft: Draft) async throws -> Draft {
        try requireConnected()
        try validateDraftID(draft)
        do {
            return try await draftOperations.withOperation(identifiers: [draft.id, draft.remoteID ?? ""]) { lease in
                try await self.performSave(draft: draft, lease: lease)
            }
        } catch {
            refreshDraftsList()
            throw error
        }
    }

    /// Stores a draft on this device first, so that a failure never loses it, and then makes its Gmail draft match
    /// it. When that Gmail draft is gone or was changed in another app, the text gets a new one.
    private func performSave(draft: Draft, lease: GmailDraftOperationCoordinator.Lease) async throws -> Draft {
        let staged = try await stageForSubmission(draft, lease: lease)
        var record = staged.record
        if staged.isSeparated { emit(.draftKeptSeparately) }
        if let remoteID = record.draft.remoteID {
            let version: ServerVersion
            do {
                version = try await serverVersion(of: record, text: staged.text)
            } catch where !record.isUnsynced && !(error is CancellationError) {
                // Gmail has this text from an earlier save, so nothing waits for an answer.
                return record.draft
            }
            switch version {
            case .known(let known, let message):
                if let message { await showRow(message, of: remoteID, lease: lease) }
                record = known
                guard known.isUnsynced else {
                    try await setStored(known, lease: lease)
                    return known.draft
                }
            case .gone(let id):
                record = await serverDraftIsGone(id, mayBeSent: true, lease: lease) ?? record.withoutServerCopy(lost: id)
            case .changed:
                // The other app started from this text, so there is nothing newer here to keep.
                guard record.isUnsynced else { return record.draft }
                record = try await separate(record, lease: lease)
                emit(.draftKeptSeparately)
            }
        }
        let sender = try await sender(for: draft)
        let raw = String(
            decoding: MIMEMessageBuilder(
                draft: draft, from: sender, attachments: staged.files, includeBccHeader: true
            ).build(),
            as: UTF8.self
        )
        var updated: GmailDraft?
        if let remoteID = record.draft.remoteID {
            record = try await noteAttempt(staged.text, in: record, lease: lease)
            do {
                updated = try await inConversation(draft.threadID) {
                    try await self.transport.updateDraft(id: remoteID, rawMIME: raw, threadID: $0)
                }
            } catch GmailAPIError.httpFailure(statusCode: 404) {
                record = await serverDraftIsGone(remoteID, mayBeSent: true, lease: lease)
                    ?? record.withoutServerCopy(lost: remoteID)
            }
        }
        let remote: GmailDraft
        if let updated {
            remote = updated
        } else {
            record = try await noteAttempt(staged.text, in: record, lease: lease)
            remote = try await inConversation(draft.threadID) {
                try await self.transport.createDraft(rawMIME: raw, threadID: $0)
            }
        }
        confirmServerDraft(remote.id, version: remote.message?.id)
        record.draft.remoteID = remote.id
        record.messageID = remote.message?.id
        record.serverTexts = [staged.text]
        record.isUnsynced = false
        // Preserve the confirmed remote identity so a local failure cannot make
        // the composer retry this as a new provider draft.
        do { try await setStored(record, lease: lease) } catch { recordSyncFailure(error) }
        await showServerDraft(remote, holding: draft, from: sender, lease: lease)
        if updated == nil || staged.wasUnsynced {
            emit(.messagesRemoved(folderID: Self.draftsFolder.id, messageIDs: [draft.id]))
        }
        if updated == nil { refreshDraftsList() }
        return record.draft
    }

    /// Runs a request in a conversation. Gmail also answers 404 when the conversation no longer exists. Then the
    /// message starts a new one.
    private func inConversation<Value: Sendable>(
        _ threadID: String?, request: @Sendable (String?) async throws -> Value
    ) async throws -> Value {
        do {
            return try await request(threadID)
        } catch GmailAPIError.httpFailure(statusCode: 404) where threadID != nil {
            return try await request(nil)
        }
    }

    public func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String
    ) async throws -> String {
        try requireConnected()
        let attachment = GmailStagedAttachment(
            id: "gmail-stage-" + UUID().uuidString,
            draftID: draftID,
            filename: filename,
            mimeType: mimeType,
            data: data
        )
        try await draftOperations.withOperation(identifiers: [draftID]) { lease in
            try await self.draftOperations.withStaging(lease) {
                try await self.draftStaging.setAttachment(attachment, accountID: self.account.id)
            }
        }
        return attachment.id
    }

    public func stageInlineAttachment(
        draftID: String,
        contentID: String,
        filename: String,
        mimeType: String,
        data: Data
    ) async throws -> String {
        try requireConnected()
        let attachment = GmailStagedAttachment(
            id: "gmail-inline-" + UUID().uuidString,
            draftID: draftID,
            filename: filename,
            mimeType: mimeType,
            data: data,
            isInline: true,
            contentID: contentID
        )
        try await draftOperations.withOperation(identifiers: [draftID]) { lease in
            try await self.draftOperations.withStaging(lease) {
                try await self.draftStaging.setAttachment(attachment, accountID: self.account.id)
            }
        }
        return attachment.id
    }

    /// The stored draft with this local ID or Gmail draft ID, without network, or the one behind a row in Drafts.
    ///
    /// A row opens in the version Gmail has now. Without an answer from Gmail, the stored text opens.
    public func draft(for messageID: String) async throws -> Draft? {
        if let record = try await draftStaging.stagedDraft(accountID: account.id, draftID: messageID) { return record.draft }
        let knownID = lock.withLock { draftMessageIDs.first { $0.value.contains(messageID) }?.key }
        let stored: GmailStagedDraft? = if let knownID {
            try await draftStaging.stagedDraft(accountID: account.id, draftID: knownID)
        } else {
            try await draftStaging.stagedDrafts(accountID: account.id).first { $0.messageID == messageID }
        }
        guard let stored, let remoteID = liveServerDraftID(of: stored), lock.withLock({ isConnected }),
              case .changed(let message?)? = await promptServerVersion(of: stored) else { return stored?.draft }
        return try await openServerVersion(message, of: remoteID, replacing: stored)
    }

    /// Rejects a foreign source before reading the account's staging store.
    public func draft(for messageID: String, sourceID: MailSourceID) async throws -> Draft? {
        try validateSource(sourceID)
        return try await draft(for: messageID)
    }

    public func discard(draftID: String) async throws {
        let stored = try await draftStaging.draft(accountID: account.id, draftID: draftID)
        try await discard(
            draftID: stored?.id ?? draftID,
            confirmedRemoteID: stored == nil ? draftID : stored?.remoteID,
            sourceID: nil
        )
    }

    /// Keep the confirmed ID even when recording Gmail's acknowledgement locally failed.
    public func discard(draftID: String, confirmedRemoteID: String?, sourceID: MailSourceID?) async throws {
        try validateSource(sourceID)
        try requireConnected()
        let stored = try await draftStaging.draft(accountID: account.id, draftID: draftID)
        let identifiers = [draftID, stored?.id, stored?.remoteID, confirmedRemoteID].compactMap { $0 }
        try await draftOperations.withOperation(identifiers: identifiers) { lease in
            try await self.performDiscard(draftID: draftID, confirmedRemoteID: confirmedRemoteID, lease: lease)
        }
    }

    /// Deletes a Gmail draft only while it has the version this text builds on. A version from another app stays:
    /// the first discard tells the user, and the next one removes only what Brev shows.
    private func performDiscard(
        draftID: String, confirmedRemoteID: String?, lease: GmailDraftOperationCoordinator.Lease
    ) async throws {
        let stored = try await draftStaging.stagedDraft(accountID: account.id, draftID: draftID)
        let knownID = stored.flatMap { liveServerDraftID(of: $0) }
        guard stored == nil || stored?.draft.id == draftID, knownID == nil || knownID == confirmedRemoteID,
              confirmedRemoteID?.isEmpty != true else {
            throw MailBackendError.notFound(id: draftID)
        }
        if let scheduledStore,
           try await scheduledStore.scheduledDraft(accountID: account.id, draftID: draftID) != nil {
            throw GmailScheduledSendError.inFlight
        }
        try await draftOperations.check(lease)
        let remoteID = liveServerDraftID(confirmedRemoteID, for: draftID)
        if let remoteID {
            // Without a stored draft, only a caller that names the Gmail draft itself means this very version.
            var record = stored ?? GmailStagedDraft(draft: Draft(id: draftID, remoteID: remoteID), serverTexts: [])
            record.draft.remoteID = remoteID
            switch try await draftID == remoteID ? .known(record) : serverVersion(of: record) {
            case .known:
                do {
                    try await transport.deleteDraft(id: remoteID)
                } catch GmailAPIError.httpFailure(statusCode: 404) {
                    // A prior discard may have succeeded remotely before local cleanup failed.
                }
                lock.withLock { goneServerDrafts[remoteID] = false }
                await removeRows(of: remoteID, lease: lease)
            case .gone:
                lock.withLock { goneServerDrafts[remoteID] = false }
                await removeRows(of: remoteID, lease: lease)
            case .changed:
                if let stored, stored.isUnsynced || stored.serverTexts == nil {
                    _ = try await separate(record, lease: lease)
                } else {
                    leaveServerDraft(remoteID, for: draftID)
                }
                throw Self.changedElsewhereDiscardError
            }
        }
        try await draftOperations.withStaging(lease) {
            try await self.draftStaging.removeDraft(accountID: self.account.id, draftID: draftID)
        }
        if remoteID == nil || stored?.isUnsynced == true {
            emit(.messagesRemoved(folderID: Self.draftsFolder.id, messageIDs: [draftID]))
        }
    }

    public func send(draft: Draft) async throws -> SendResult {
        try requireConnected()
        try validateSendDraft(draft)
        do {
            return try await draftOperations.withOperation(identifiers: [draft.id, draft.remoteID ?? ""]) { lease in
                if draft.scheduledFor != nil { return try await self.schedule(draft: draft, lease: lease) }
                return try await self.performSend(draft: draft, lease: lease)
            }
        } catch {
            refreshDraftsList()
            throw error
        }
    }

    private func performSend(draft: Draft, lease: GmailDraftOperationCoordinator.Lease) async throws -> SendResult {
        if let scheduledStore, try await scheduledStore.scheduledDraft(accountID: account.id, draftID: draft.id) != nil {
            throw GmailScheduledSendError.inFlight
        }
        let staged = try await stageForSubmission(draft, isForSending: true, lease: lease)
        if staged.isSeparated { throw Self.changedElsewhereSendError }
        try await requireNoLostCopy(of: staged.record, lease: lease)
        var record = staged.record
        let isProtected = draft.securityMode != .none
        let message: Data = if isProtected {
            try await preparedProtectedMIME(for: draft, attachments: staged.files)
        } else {
            // Both endpoints take recipients from the MIME headers. Sending just
            // a saved ID would use the recipients and body of the last autosave.
            try await MIMEMessageBuilder(
                draft: draft, from: requiredSender(for: draft), attachments: staged.files, includeBccHeader: true
            ).build()
        }
        let raw = String(decoding: message, as: UTF8.self)
        // Sending uses up the Gmail draft, so the user must first know about another version of it. Without this,
        // `messages.send` would also accept a message that was already sent from that draft.
        if record.draft.remoteID != nil {
            switch try await serverVersion(of: record, text: staged.text) {
            case .known(let known, _):
                record = known
            case .gone(let id):
                await serverDraftIsGone(id, mayBeSent: false, lease: lease)
                throw Self.missingServerDraftError
            case .changed:
                _ = try await separate(record, lease: lease)
                throw Self.changedElsewhereSendError
            }
        }
        let remoteID = record.draft.remoteID
        try await draftOperations.check(lease)
        // An ambiguous outcome keeps the staged draft and its files. Delivery may have occurred.
        let sent: GmailMessage
        if let remoteID, !isProtected {
            // Gmail may take over this text even when it then refuses to send it.
            _ = try await noteAttempt(staged.text, in: record, lease: lease)
            do {
                sent = try await inConversation(draft.threadID) {
                    try await self.transport.sendDraft(id: remoteID, rawMIME: raw, threadID: $0).confirmedDelivery()
                }
            } catch GmailAPIError.httpFailure(statusCode: 404) {
                await serverDraftIsGone(remoteID, mayBeSent: false, lease: lease)
                throw Self.missingServerDraftError
            }
        } else {
            sent = try await sendWithoutServerDraft(raw, of: record, lease: lease)
        }
        if let remoteID {
            // `drafts.send` would deliver the unprotected stored draft, so protected
            // mail is sent raw; the stale remote draft is removed after.
            await finishServerDraft(remoteID, isDeleted: !isProtected, lease: lease)
        }
        // A local cleanup failure must not turn a confirmed send into a retryable send error.
        do {
            try await draftOperations.withStaging(lease) {
                try await self.draftStaging.removeDraft(accountID: self.account.id, draftID: draft.id)
            }
        } catch { recordSyncFailure(error) }
        if remoteID == nil || staged.wasUnsynced {
            emit(.messagesRemoved(folderID: Self.draftsFolder.id, messageIDs: [draft.id]))
        }
        return SendResult(sentMessageID: sent.id)
    }

    /// Gmail keeps no trace of this kind of send that Brev could look for later. So the stored draft says that the
    /// message may have been sent, until Gmail confirms or refuses it. That also holds when Brev quits meanwhile.
    private func sendWithoutServerDraft(
        _ raw: String, of record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease
    ) async throws -> GmailMessage {
        var record = record
        record.mayBeSent = true
        try await setStored(record, lease: lease)
        do {
            return try await inConversation(record.draft.threadID) {
                try await self.transport.sendMessage(rawMIME: raw, threadID: $0).confirmedDelivery()
            }
        } catch {
            // The transport reports a cancellation only before the request leaves.
            let isUnsent = (error as? GmailAPIError).map { !$0.isAmbiguousSend } ?? (error is CancellationError)
            if isUnsent {
                record.mayBeSent = false
                let cleared = record
                // A cancelled task can't store anything, so another one does.
                await Task { _ = try? await self.setStored(cleared, lease: lease) }.value
            }
            throw error
        }
    }

    private func schedule(draft: Draft, lease: GmailDraftOperationCoordinator.Lease) async throws -> SendResult {
        guard let scheduledStore else { throw unsupported() }
        let staged = try await stageForSubmission(draft, isForSending: true, lease: lease)
        if staged.isSeparated { throw Self.changedElsewhereSendError }
        try await requireNoLostCopy(of: staged.record, lease: lease)
        // Protected drafts store plaintext MIME and are prepared at delivery time, as on IMAP.
        // Delivery uses `messages.send`, which needs the Bcc header to reach Bcc recipients.
        let mime = try await MIMEMessageBuilder(draft: draft, from: requiredSender(for: draft),
                                                attachments: staged.files,
                                                includeBccHeader: true).build()
        try await draftOperations.withStaging(lease) {
            try await scheduledStore.enqueueScheduledSend(staged.record.draft, rawMIME: mime, accountID: self.account.id)
        }
        // From now on Outbox lists it.
        emit(.messagesRemoved(folderID: Self.draftsFolder.id, messageIDs: [draft.id]))
        do { try await reloadScheduledSummary() } catch { recordSyncFailure(error) }
        return SendResult(sentMessageID: nil, scheduledFor: draft.scheduledFor)
    }

    /// Cached metadata supports the synchronous native quit warning without reading MIME content.
    public func pendingScheduledSends() -> [PendingScheduledSend] { lock.withLock { scheduledSummary } }

    /// Drafts with text or files that Gmail may lack, scheduled messages and queued offline changes. A scheduled
    /// draft counts once. Read from storage, because `scheduledSummary` is empty until the backend has connected.
    public func unsyncedChangeCount() async -> Int {
        let drafts = await (try? draftStaging.unsyncedDraftIDs(accountID: account.id)) ?? []
        let queued = await (try? offlineMutationQueue?.pending().count) ?? 0
        return await drafts.union(scheduledDraftIDs()).count + queued
    }

    /// Whether exactly this draft is stored here and listed in Drafts as one that exists only on this device.
    ///
    /// A failed change to a Gmail draft answers `false` when Drafts has a row for the version in Gmail.
    public func keepsLocalCopy(of draft: Draft) async -> Bool {
        guard let stored = try? await deviceOnlyDrafts().first(where: { $0.draft.id == draft.id }),
              stored.draft.hasSameContent(as: draft),
              await (try? cachedFolders())?.contains(where: { $0.role == .drafts }) == true else { return false }
        // A file that never reached the store exists only in the editor.
        return await (try? stagedFiles(of: stored)) != nil
    }

    /// Concurrent poller/background/manual requests join one delivery pass.
    public func deliverDueScheduledSends() async {
        await scheduledDelivery.run { [weak self] in await self?.deliverScheduledBatch() }
    }

    /// Returns the explicitly submitted content, not a later autosave.
    public func scheduledDraft(id: String) async throws -> Draft {
        guard let scheduledStore, let draft = try await scheduledStore.scheduledDraft(accountID: account.id, draftID: id) else {
            throw GmailScheduledSendError.notFound
        }
        return draft
    }

    /// Withdraws the schedule and preserves content for editing.
    public func cancelScheduledSend(id: String) async throws -> Draft? {
        guard let scheduledStore else { throw unsupported() }
        let original = try await scheduledDraft(id: id)
        let draft = try await draftOperations.withOperation(identifiers: [id, original.remoteID ?? ""]) { lease in
            let draft = try await self.draftOperations.withStaging(lease) {
                try await scheduledStore.cancelScheduledSend(accountID: self.account.id, draftID: id)
            }
            // While it was scheduled, its Gmail draft may have been removed or changed. The message must be found in
            // Drafts either way.
            guard var record = try? await self.draftStaging.stagedDraft(accountID: self.account.id, draftID: id) else {
                return draft
            }
            guard let version = await self.promptServerVersion(of: record) else {
                // The next sync finds out. Until then nobody knows whether Gmail still has this text.
                if self.liveServerDraftID(of: record) != nil, record.serverTexts != nil, !record.isUnsynced {
                    record.isUnsynced = true
                    try? await self.setStored(record, lease: lease)
                }
                return draft
            }
            _ = try? await self.settle(record, as: version, lease: lease)
            return await (try? self.draftStaging.draft(accountID: self.account.id, draftID: id)) ?? draft
        }
        refreshDraftsList()
        do { try await reloadScheduledSummary() } catch { recordSyncFailure(error) }
        return draft
    }

    /// Reschedules frozen content following an explicit user request.
    public func rescheduleSend(id: String, for date: Date) async throws {
        try await changeScheduledTime(id: id, date: date, allowReview: false)
    }

    /// Retries uncertain delivery only through an explicit reviewed action.
    public func retryReviewedScheduledSend(id: String, for date: Date) async throws {
        try await changeScheduledTime(id: id, date: date, allowReview: true)
    }

    private func changeScheduledTime(id: String, date: Date, allowReview: Bool) async throws {
        guard let scheduledStore else { throw unsupported() }
        let original = try await scheduledDraft(id: id)
        try await draftOperations.withOperation(identifiers: [id, original.remoteID ?? ""]) { lease in
            try await self.draftOperations.withStaging(lease) {
                try await scheduledStore.rescheduleSend(
                    accountID: self.account.id,
                    draftID: id,
                    date: date,
                    allowReview: allowReview
                )
            }
        }
        do { try await reloadScheduledSummary() } catch { recordSyncFailure(error) }
    }

    private func prepareScheduledDelivery(generation: UUID) async throws {
        guard let scheduledStore else { return }
        if !lock.withLock({ recoveredSchedules }) {
            try await draftOperations.withOperation(identifiers: []) { lease in
                try await self.draftOperations.withStaging(lease) {
                    try await scheduledStore.recoverInterruptedScheduledSends(accountID: self.account.id) {
                        GmailScheduledSessionRegistry.shared.activeIDs(accountID: self.account.id)
                    }
                }
            }
        }
        try await reloadScheduledSummary()
        try lock.withLock {
            guard connectionGeneration == generation else { throw MailBackendError.notConnected }
            if scheduledSession == nil { scheduledSession = GmailScheduledSessionRegistry.shared.register(accountID: account.id) }
            recoveredSchedules = true
            guard scheduledPollTask == nil else { return }
            scheduledPollTask = Task { [weak self] in
                await self?.deliverDueScheduledSends()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    await deliverDueScheduledSends()
                }
            }
        }
    }

    private func reloadScheduledSummary() async throws {
        guard let scheduledStore else { return }
        let request = lock.withLock { () -> (Int, UUID) in
            scheduledSummaryRevision += 1
            return (scheduledSummaryRevision, connectionGeneration)
        }
        let values = try await scheduledStore.scheduledSends(accountID: account.id)
        let changed = lock.withLock { () -> Bool in
            guard scheduledSummaryRevision == request.0, connectionGeneration == request.1 else { return false }
            let changed = scheduledSummary != values
            scheduledSummary = values
            return changed
        }
        if changed { emit(.outboxChanged) }
    }

    private func deliverScheduledBatch() async {
        guard let scheduledStore, lock.withLock({ isConnected }), !Task.isCancelled else { return }
        // Nothing queued locally: skip the per-tick SQLite recovery and
        // summary reads. Enqueues and edits always refresh the summary first.
        guard !pendingScheduledSends().isEmpty else { return }
        do {
            let ownID = lock.withLock { scheduledSession?.id }
            try await draftOperations.withOperation(identifiers: []) { lease in
                try await self.draftOperations.withStaging(lease) {
                    try await scheduledStore.recoverInterruptedScheduledSends(accountID: self.account.id) {
                        var owners = GmailScheduledSessionRegistry.shared.activeIDs(accountID: self.account.id)
                        if let ownID { owners.remove(ownID) }
                        return owners
                    }
                }
            }
            try await reloadScheduledSummary()
            let now = Date()
            let due = pendingScheduledSends().filter {
                $0.state == .waiting && $0.scheduledFor <= now && ($0.nextAttemptAt.map { $0 <= now } ?? true)
            }
            for entry in due {
                try Task.checkCancellation()
                let snapshot = try await scheduledDraft(id: entry.draftID)
                do {
                    try await draftOperations.withOperation(identifiers: [snapshot.id, snapshot.remoteID ?? ""]) { lease in
                        guard let ownerID = self.lock.withLock({ self.scheduledSession?.id })
                        else { throw MailBackendError.notConnected }
                        // Before the claim, so a disconnect while Gmail is asked leaves the message waiting.
                        let check: DeliveryCheck
                        do { check = try await self.checkBeforeDelivery(of: snapshot) } catch { check = .failed(error) }
                        guard let attempt = try await self.draftOperations.withStaging(lease, operation: {
                            () -> GmailScheduledSendAttempt? in
                            guard let attempt = try await scheduledStore.claimScheduledSend(
                                accountID: self.account.id, draftID: snapshot.id, now: Date(), ownerID: ownerID
                            ) else { return nil }
                            guard let error = check.error else { return attempt }
                            try await scheduledStore.failScheduledSend(
                                accountID: self.account.id, draftID: snapshot.id, attemptID: attempt.attemptID,
                                message: error.localizedDescription,
                                retryAt: GmailScheduledRetryPolicy.retryDate(
                                    for: error, attempt: attempt.attemptCount, now: Date(), isSubmitted: false
                                )
                            )
                            return attempt
                        }) else { return }
                        do { try await self.reloadScheduledSummary() } catch { self.recordSyncFailure(error) }
                        guard case .ready(let sender, let remoteID) = check else {
                            // Only now, when the schedule tells it: a stopped message must not go out unannounced.
                            if case .missing(let record) = check {
                                if record.lostRemoteID != nil {
                                    try await self.forgetLostCopy(of: record, lease: lease)
                                } else if let id = record.draft.remoteID {
                                    await self.serverDraftIsGone(id, mayBeSent: false, lease: lease)
                                }
                            }
                            return
                        }
                        try await self.draftOperations.check(lease)
                        var isSubmitted = false
                        do {
                            try self.validateSendDraft(attempt.draft)
                            var source = try GmailScheduledMIME.source(attempt.rawMIME, sentAt: Date())
                            if let sender {
                                source = try await String(
                                    decoding: self.prepareProtected(
                                        mime: Data(source.utf8), draft: attempt.draft, senderEmail: sender.email
                                    ),
                                    as: UTF8.self
                                )
                            }
                            let raw = source
                            isSubmitted = true
                            _ = try await self.inConversation(attempt.draft.threadID) {
                                try await self.transport.sendMessage(rawMIME: raw, threadID: $0).confirmedDelivery()
                            }
                        } catch {
                            let retryAt = GmailScheduledRetryPolicy.retryDate(
                                for: error,
                                attempt: attempt.attemptCount,
                                now: Date(),
                                isSubmitted: isSubmitted
                            )
                            try await self.draftOperations.withStaging(lease) {
                                try await scheduledStore.failScheduledSend(accountID: self.account.id, draftID: snapshot.id,
                                                                           attemptID: attempt.attemptID,
                                                                           message: error.localizedDescription, retryAt: retryAt)
                            }
                            return
                        }
                        // Once sent, local failure leaves a non-retryable delivering record for recovery.
                        let canRemoveProviderDraft: Bool
                        do {
                            canRemoveProviderDraft = try await self.draftOperations.withStaging(lease) {
                                try await scheduledStore.completeScheduledSend(accountID: self.account.id, draftID: snapshot.id,
                                                                               attemptID: attempt.attemptID)
                            }
                        } catch {
                            self.recordSyncFailure(error)
                            let message = String(
                                localized: "The message is sent, but Brev couldn't remove it from the Outbox. Look in Sent, then remove it here.",
                                bundle: .module
                            )
                            try await self.draftOperations.withStaging(lease) {
                                try await scheduledStore.failScheduledSend(accountID: self.account.id, draftID: snapshot.id,
                                                                           attemptID: attempt.attemptID, message: message,
                                                                           retryAt: nil)
                            }
                            return
                        }
                        if canRemoveProviderDraft, let remoteID {
                            try await self.draftOperations.check(lease)
                            await self.finishServerDraft(remoteID, isDeleted: false, lease: lease)
                        }
                        // Later edits stay behind as a draft.
                        if !canRemoveProviderDraft { self.refreshDraftsList() }
                    }
                } catch GmailDraftOperationError.busy {
                    continue // A composer owns the draft; leave its unclaimed schedule for the next tick.
                }
            }
            try await reloadScheduledSummary()
        } catch {
            if !Task.isCancelled { recordSyncFailure(error) }
        }
    }

    private enum DeliveryCheck {
        /// The message can go out: `sender` protects it, and the Gmail draft `removing` goes with it.
        case ready(sender: Correspondent?, removing: String?)
        /// A Gmail draft of this message is gone and may have been sent.
        case missing(GmailStagedDraft)
        case failed(any Error)

        var error: (any Error)? {
            switch self {
            case .ready: nil
            case .missing: GmailAPIBackend.missingServerDraftError
            case .failed(let error): error
            }
        }
    }

    /// Everything about a due message that waits for an answer. The stored draft decides which Gmail draft belongs
    /// to it. When another app changed that one, the message still goes out as it was scheduled, and the other
    /// version stays.
    private func checkBeforeDelivery(of scheduled: Draft) async throws -> DeliveryCheck {
        let stored = try await draftStaging.stagedDraft(accountID: account.id, draftID: scheduled.id)
        let record = stored ?? GmailStagedDraft(draft: scheduled, serverTexts: [])
        guard record.lostRemoteID == nil else { return .missing(record) }
        // Gmail may use the main address for a sender it doesn't know, without an error.
        let isProtected = scheduled.securityMode != .none
        let chosen = isProtected || scheduled.identityID != nil ? try await requiredSender(for: scheduled) : nil
        let sender = isProtected ? chosen : nil
        guard let remoteID = liveServerDraftID(of: record) else { return .ready(sender: sender, removing: nil) }
        switch try await serverVersion(of: record) {
        case .known: return .ready(sender: sender, removing: remoteID)
        case .gone: return .missing(record)
        case .changed: return .ready(sender: sender, removing: nil)
        }
    }

    /// Returns existing Gmail send-as identities.
    public func listAliases() async throws -> [ServerAlias] {
        try requireConnected()
        let aliases = try await loadSendAs()
        return aliases.filter(Self.isUsableSendAs).map(Self.serverAlias)
    }

    private static func serverAlias(_ alias: GmailSendAs) -> ServerAlias {
        ServerAlias(
            id: alias.sendAsEmail,
            email: alias.sendAsEmail,
            displayName: alias.displayName,
            isDefault: alias.isDefault == true
        )
    }

    private var quickReplySenders: QuickReplySenders? {
        guard grantedScopes.contains("https://mail.google.com/"),
              let known = lock.withLock({ isConnected && sendAsProbeCompleted ? sendAsAliases : nil }),
              let primary = known.first(where: { $0.isPrimary == true }) else { return nil }
        // A manually selectable legacy address without a verification status
        // is never an automatic choice based on an incoming message.
        let confirmed = known.filter {
            $0.isPrimary != true && $0.verificationStatus?.lowercased() == "accepted"
        }
        let fallback = primary.sendAsEmail.caseInsensitiveCompare(account.emailAddress) == .orderedSame
            ? nil : Self.serverAlias(primary)
        return QuickReplySenders(aliases: confirmed.map(Self.serverAlias), fallback: fallback)
    }

    /// Maps Gmail's per-alias HTML signatures into provider-neutral signatures.
    public func listServerSignatures() async throws -> [ServerSignature] {
        try requireConnected()
        return try await loadSendAs().filter(Self.isUsableSendAs).compactMap { alias in
            guard let signature = alias.signature, !signature.isEmpty else { return nil }
            return ServerSignature(
                id: alias.sendAsEmail,
                name: alias.displayName ?? alias.sendAsEmail,
                body: signature,
                isDefault: alias.isDefault == true
            )
        }
    }

    // MARK: Native message mutations

    public func setRead(_ isRead: Bool, for messageIDs: [String]) async throws {
        let add = isRead ? [] : ["UNREAD"]
        let remove = isRead ? ["UNREAD"] : []
        do { try await applyLabelMutation(messageIDs: messageIDs, add: add, remove: remove) }
        catch { guard await enqueueIfRetryable(.setRead(isRead), messageIDs: messageIDs, error: error) else { throw error } }
    }

    public func setFlagged(_ isFlagged: Bool, for messageIDs: [String]) async throws {
        let add = isFlagged ? ["STARRED"] : []
        let remove = isFlagged ? [] : ["STARRED"]
        do { try await applyLabelMutation(messageIDs: messageIDs, add: add, remove: remove) }
        catch { guard await enqueueIfRetryable(.setFlagged(isFlagged), messageIDs: messageIDs, error: error) else { throw error }
        }
    }

    public func setJunk(_ isJunk: Bool, for messageIDs: [String]) async throws {
        let add = isJunk ? ["SPAM"] : ["INBOX"]
        let remove = isJunk ? ["INBOX"] : ["SPAM"]
        do {
            try await applyLabelMutation(messageIDs: messageIDs, add: add, remove: remove)
            emit(.folderRefreshed(folderID: add[0]))
        } catch { guard await enqueueIfRetryable(.setJunk(isJunk), messageIDs: messageIDs, error: error) else { throw error } }
    }

    /// Captures the label delta for this move so Undo preserves unrelated labels.
    public func moveWithUndo(messageIDs: [MessageHeader.ID], from sourceFolder: Folder, to destination: Folder,
                             sourceID: MailSourceID) async throws -> MailMoveUndo? {
        try validateSource(sourceID)
        guard !messageIDs.isEmpty, sourceFolder.id != destination.id else { return nil }
        let localIDs = await deviceOnlyDraftIDs(in: messageIDs)
        if !localIDs.isEmpty, destination.role == .trash {
            // A draft without a Gmail copy has nothing to move. Handle Gmail's messages first, so a failure
            // there leaves the drafts alone.
            let serverIDs = messageIDs.filter { !localIDs.contains($0) }
            let serverUndo = serverIDs.isEmpty ? nil : try await moveServerMessages(
                serverIDs, from: sourceFolder, to: destination, undoesQueuedMove: true
            )
            let restoreDrafts = try await removeDeviceOnlyDrafts(localIDs)
            return MailMoveUndo(sourceID: sourceID, originalFolder: sourceFolder) {
                // The drafts come back first, so a failure in Gmail cannot cost their text.
                try await restoreDrafts()
                let restored = try await serverUndo?.restore() ?? [:]
                return localIDs.reduce(into: restored) { $0[$1] = $1 }
            }
        }
        return try await moveServerMessages(messageIDs, from: sourceFolder, to: destination, undoesQueuedMove: false)
    }

    /// `undoesQueuedMove` tells whether a move that waits for a network can be undone too.
    private func moveServerMessages(
        _ messageIDs: [MessageHeader.ID], from sourceFolder: Folder, to destination: Folder, undoesQueuedMove: Bool
    ) async throws -> MailMoveUndo? {
        try await requireServerMessages(messageIDs)
        let originals = try await canonicalMessages(messageIDs).mapValues { Set($0.labelIDs) }
        let drafts = destination.role == .trash ? await storedDrafts(behind: messageIDs) : []
        var queued: PendingMutation?
        var unsure: [String] = []
        do {
            try await performMove(messageIDs: messageIDs, to: destination, unsure: &unsure)
        } catch {
            queued = await enqueue(.move(folderID: destination.id), messageIDs: messageIDs, error: error)
            if error is PartialMutationError { emit(.folderRefreshed(folderID: destination.id)) }
            guard let queued else { throw error }
            if !undoesQueuedMove { return nil }
            noteUnsure(unsure, inMove: queued.id)
        }
        if queued == nil { emit(.folderRefreshed(folderID: destination.id)) }
        let waiting = queued?.id
        let progress = GmailMoveUndoProgress()
        let changes = Self.moveLabelChanges(to: destination)
        return MailMoveUndo(sourceID: mailboxSourceID, originalFolder: sourceFolder) { [self] in
            try requireConnected()
            guard let client else { throw unsupported() }
            let restored = try await progress.restore(messageIDs) {
                if let waiting { try await self.withdraw(waiting) } else { nil }
            } operation: { id in
                let original = originals[id] ?? []
                var add = original.intersection(changes.remove)
                var remove = Set(changes.add).subtracting(original)
                if remove.remove("TRASH") != nil {
                    _ = try await client.untrashMessage(id: id)
                    if !original.contains("INBOX") { remove.insert("INBOX") }
                }
                try Task.checkCancellation()
                if add.remove("TRASH") != nil { _ = try await client.trashMessage(id: id) }
                try Task.checkCancellation()
                if !add.isEmpty || !remove.isEmpty {
                    _ = try await client.modifyMessageLabels(id: id, addLabelIDs: add.sorted(), removeLabelIDs: remove.sorted())
                }
            }
            restoredFromTrash(restored)
            await putBack(drafts)
            try await refreshStoredMessages(restored)
            emit(.folderRefreshed(folderID: destination.id))
            emit(.folderRefreshed(folderID: sourceFolder.id))
            return Dictionary(messageIDs.map { ($0, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private static func moveLabelChanges(to folder: Folder) -> (add: [String], remove: [String]) {
        if folder.role == .trash || folder.id.uppercased() == "TRASH" { return (["TRASH"], ["INBOX"]) }
        let remove = folder.role == .inbox || folder.id.uppercased() == "INBOX"
            ? ["TRASH", "SPAM"] : ["INBOX", "TRASH", "SPAM"]
        let add = folder.role == .allMail || folder.role == .archive || folder.id.uppercased() == "ALL_MAIL"
            ? []
            : [folder.id]
        // Gmail rejects a modify that adds and removes the same label (HTTP 400),
        // which a move into Spam did before, so Report Junk failed.
        return (add, remove.filter { !add.contains($0) })
    }

    public func move(messageIDs: [String], to folder: Folder) async throws {
        do {
            try await performMove(messageIDs: messageIDs, to: folder)
            emit(.folderRefreshed(folderID: folder.id))
        } catch {
            if error is PartialMutationError { emit(.folderRefreshed(folderID: folder.id)) }
            guard await enqueueIfRetryable(.move(folderID: folder.id), messageIDs: messageIDs, error: error) else { throw error }
        }
    }

    /// Tells open lists and the sidebar which messages left which folders.
    private func announceLeft(_ left: [String: [String]]) {
        for (folderID, ids) in left.sorted(by: { $0.key < $1.key }) {
            emit(.messagesRemoved(folderID: folderID, messageIDs: ids))
        }
    }

    /// The folders that list a message with these labels. In Trash or Spam it keeps its labels, but no label lists it.
    private static func listingFolderIDs(_ labels: some Collection<String>) -> Set<String> {
        GmailLabelVisibility.listedLabelIDs(labels).filter { !isHiddenStateLabel($0) }
            .union(GmailLabelVisibility.isHidden(labels) ? [] : [GmailLabelVisibility.allMailID])
    }

    /// The folders that listed a message with the labels `old` and no longer do with `new`.
    private static func foldersLeft(from old: some Collection<String>, to new: some Collection<String>) -> Set<String> {
        listingFolderIDs(old).subtracting(listingFolderIDs(new))
    }

    private func performMove(messageIDs: [String], to folder: Folder) async throws {
        var unsure: [String] = []
        try await performMove(messageIDs: messageIDs, to: folder, unsure: &unsure)
    }

    /// `unsure` gets the messages that Gmail may have moved without confirming it. The messages it did confirm are
    /// in the `PartialMutationError` when a later one fails.
    private func performMove(
        messageIDs: [String], to folder: Folder, requestedAt: Date? = nil, unsure: inout [String]
    ) async throws {
        var seen = Set<String>()
        let ids = messageIDs.filter { seen.insert($0).inserted }
        if folder.role == .trash || folder.id.uppercased() == "TRASH" {
            try await requireServerMessages(ids)
            try await trashMessages(ids, requestedAt: requestedAt, unsure: &unsure)
            return
        }
        let changes = Self.moveLabelChanges(to: folder)
        try await changeLabels(of: ids, add: changes.add, remove: changes.remove, leavesTrash: true, unsure: &unsure)
    }

    /// Moves messages to Trash and stores what Gmail confirmed after each hundred. Gmail has no bulk request that
    /// treats drafts and the 30-day limit like its own Trash does.
    private func trashMessages(_ messageIDs: [String], requestedAt: Date? = nil, unsure: inout [String]) async throws {
        let client = try mutationClient()
        var completed = Set<String>()
        var left: [String: [String]] = [:]
        defer { announceLeft(left) }
        do {
            for chunk in messageIDs.chunked(maxCount: 100) {
                let cached = try await cachedMessages(ids: chunk)
                let outcome = await Self.sendForEach(chunk) { try await client.trashMessage(id: $0) }
                unsure += outcome.unsure
                var updated: [GmailMessage] = []
                var unknown: [String] = []
                for id in chunk {
                    guard let response = outcome.responses[id] else { continue }
                    await movedToTrash(id, requestedAt: requestedAt)
                    if response.labelIDs.contains("TRASH"), let local = cached[id] {
                        // Gmail may return just the ID and labels. The warm search
                        // index consumes this delta directly, before any store reread.
                        updated.append(Self.message(
                            response.preservingCachedContent(from: local), labels: confirmedLabels(in: response, of: local)
                        ))
                    } else {
                        unknown.append(id)
                    }
                }
                if !updated.isEmpty {
                    try await applyStoreDelta(
                        GmailStoreDelta(accountID: account.id, upsertedMessages: updated),
                        adjustsServerLabelCounts: true
                    )
                    completed.formUnion(updated.map(\.id))
                }
                if !unknown.isEmpty {
                    unsure += unknown
                    try await refreshStoredMessages(unknown)
                    completed.formUnion(unknown)
                }
                for id in chunk where completed.contains(id) {
                    guard let old = cached[id]?.labelIDs else { continue }
                    for folderID in Self.foldersLeft(from: old, to: old + ["TRASH"]) {
                        left[folderID, default: []].append(id)
                    }
                }
                if let failure = outcome.failure { throw failure }
            }
        } catch {
            throw Self.partialFailure(error, completed: completed, of: messageIDs)
        }
    }

    /// Gmail's labels for a message it just changed. A label this device has not synced yet can't be stored, so the
    /// next sync adds that one.
    private func confirmedLabels(in response: GmailMessage, of local: GmailMessage) -> [String] {
        let known = lock.withLock { Set(labelCatalog.map(\.id)) }.union(local.labelIDs).union(["TRASH"])
        return response.labelIDs.filter(known.contains)
    }

    /// Sends one request per message, four at a time, and starts no more after a failure.
    /// - Returns: The answers, the messages whose request got no answer, and the failure of the first of those.
    private static func sendForEach(
        _ messageIDs: [String], request: @escaping @Sendable (String) async throws -> GmailMessage
    ) async -> (responses: [String: GmailMessage], unsure: [String], failure: (any Error)?) {
        await withTaskGroup(of: (Int, Result<GmailMessage, any Error>).self) { group in
            var responses: [String: GmailMessage] = [:]
            var failures: [Int: any Error] = [:]
            var next = 0
            func start() {
                guard next < messageIDs.count, failures.isEmpty else { return }
                let index = next
                let id = messageIDs[index]
                next += 1
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        let response = try await request(id)
                        guard response.id == id else { throw GmailAPIError.malformedResponse }
                        return (index, .success(response))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for _ in 0 ..< 4 {
                start()
            }
            while let (index, result) = await group.next() {
                switch result {
                case .success(let response): responses[messageIDs[index]] = response
                case .failure(let error): failures[index] = error
                }
                start()
            }
            let failed = failures.keys.sorted()
            return (responses, failed.map { messageIDs[$0] }, failed.first.flatMap { failures[$0] })
        }
    }

    private static func partialFailure(_ error: any Error, completed: Set<String>, of messageIDs: [String]) -> any Error {
        guard !completed.isEmpty else { return error }
        return PartialMutationError(completedMessageIDs: messageIDs.filter(completed.contains), underlying: error)
    }

    public func delete(messageIDs: [String]) async throws {
        // Freeze intent before any write can move an ID into Trash. A mixed
        // selection can be a retry of a partially completed move to Trash.
        var seen = Set<String>()
        let ids = messageIDs.filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { return }
        let localIDs = await deviceOnlyDraftIDs(in: ids)
        if !localIDs.isEmpty {
            // Gmail's messages go first, so a failure there leaves the drafts that exist only here alone.
            try await delete(messageIDs: ids.filter { !localIDs.contains($0) })
            _ = try await removeDeviceOnlyDrafts(localIDs)
            return
        }
        let current = try await canonicalMessages(ids)
        let toTrash = ids.filter { current[$0]?.labelIDs.contains("TRASH") == false }
        if toTrash.isEmpty {
            try await permanentlyDeleteTrashedMessages(ids)
            return
        }
        var unsure: [String] = []
        do {
            try await trashMessages(toTrash, unsure: &unsure)
            emit(.folderRefreshed(folderID: "TRASH"))
        } catch { guard await enqueueIfRetryable(.delete, messageIDs: toTrash, error: error) else { throw error } }
    }

    private func permanentlyDeleteTrashedMessages(_ ids: [String]) async throws {
        let client = try mutationClient()
        guard grantedScopes.contains("https://mail.google.com/") else {
            throw MailBackendError.notSupported(.providerAPI)
        }
        var completed = Set<String>()
        defer { if !completed.isEmpty { announceLeft(["TRASH": ids.filter(completed.contains)]) } }
        do {
            for id in ids {
                // Another device may have restored this message since the last sync.
                let current = try await client.getMessage(
                    id: id, format: .metadata, metadataHeaders: GmailAPIClient.requiredMetadataHeaders
                )
                guard current.id == id else { throw GmailAPIError.malformedResponse }
                guard current.labelIDs.contains("TRASH") else {
                    try await applyStoreDelta(
                        GmailStoreDelta(accountID: account.id, upsertedMessages: [current]),
                        adjustsServerLabelCounts: true
                    )
                    throw MailBackendError.notFound(id: id)
                }
                try Task.checkCancellation()
                try requireConnected()
                try await client.deleteMessage(id: id)
                try await applyStoreDelta(
                    GmailStoreDelta(accountID: account.id, removedMessageIDs: [id]),
                    adjustsServerLabelCounts: true
                )
                evictCachedBodySearchText(messageIDs: [id])
                completed.insert(id)
            }
        } catch {
            throw Self.partialFailure(error, completed: completed, of: ids)
        }
    }

    // MARK: MessageLabelManaging

    public func setLabels(
        _ labels: [String],
        isEnabled: Bool,
        for messageIDs: [MessageHeader.ID],
        sourceID: MailSourceID?
    ) async throws {
        try validateSource(sourceID)
        let labelIDs = try labels.map(resolveLabelID)
        do {
            try await applyLabelMutation(
                messageIDs: messageIDs,
                add: isEnabled ? labelIDs : [],
                remove: isEnabled ? [] : labelIDs
            )
        } catch {
            // Persist immutable Gmail IDs, never mutable display names, so a
            // renamed label still replays against the intended target.
            guard await enqueueIfRetryable(.setLabels(labelIDs, isEnabled: isEnabled), messageIDs: messageIDs, error: error)
            else { throw error }
        }
    }

    // MARK: Provider label catalog

    public func labelCatalog(for sourceID: MailSourceID) async throws -> [ProviderLabel] {
        try validateSource(sourceID)
        try requireConnected()
        return lock.withLock { labelCatalog.map { Self.providerLabel(from: $0, labels: labelCatalog) } }
    }

    public func createLabel(name: String, parentID: String?, sourceID: MailSourceID) async throws -> ProviderLabel {
        try validateSource(sourceID)
        guard let client else { throw unsupported() }
        try requireConnected()
        let fullName = Self.fullLabelName(name: name, parentID: parentID, labels: labelCatalog)
        let created = try await client.createLabel(GmailLabelWrite(name: fullName))
        try await store.apply(GmailStoreDelta(accountID: account.id, upsertedLabels: [created]))
        updateLabelCatalog(created)
        return Self.providerLabel(from: created, labels: lock.withLock { labelCatalog })
    }

    public func renameLabel(id: String, name: String, sourceID: MailSourceID) async throws -> ProviderLabel {
        try validateSource(sourceID)
        guard let client else { throw unsupported() }
        let current = try label(id: id)
        guard current.type == "user" else { throw unsupported() }
        // Use the sidebar's parent (nearest existing ancestor) so a label shown as
        // `Mid/Leaf` under `Parent` stays under `Parent` after a rename.
        let labelIDByName = lock.withLock {
            Dictionary(labelCatalog.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
        }
        let renamed = Self.parentMatch(for: current, labelIDByName: labelIDByName)
            .map { "\($0.name)/\(name)" } ?? name
        let updated = try await client.patchLabel(id: id, with: GmailLabelWrite(name: renamed))
        try await store.apply(GmailStoreDelta(accountID: account.id, upsertedLabels: [updated]))
        updateLabelCatalog(updated)
        return Self.providerLabel(from: updated, labels: lock.withLock { labelCatalog })
    }

    public func deleteLabel(id: String, sourceID: MailSourceID) async throws {
        try validateSource(sourceID)
        guard let client else { throw unsupported() }
        let current = try label(id: id)
        guard current.type == "user" else { throw unsupported() }
        try await client.deleteLabel(id: id)
        try await store.apply(GmailStoreDelta(accountID: account.id, removedLabelIDs: [id]))
        lock.withLock { labelCatalog.removeAll { $0.id == id } }
    }

    public func updateLabel(
        id: String,
        visibility: ProviderLabelVisibility?,
        color: ProviderLabelColor?,
        sourceID: MailSourceID
    ) async throws -> ProviderLabel {
        try validateSource(sourceID)
        guard let client else { throw unsupported() }
        let current = try label(id: id)
        guard current.type == "user" else { throw unsupported() }
        let write = GmailLabelWrite(
            labelListVisibility: visibility.map(Self.gmailListVisibility),
            messageListVisibility: visibility.map(Self.gmailMessageVisibility),
            color: color.map { GmailLabelColor(textColor: $0.foregroundHex, backgroundColor: $0.backgroundHex) }
        )
        let updated = try await client.patchLabel(id: id, with: write)
        try await store.apply(GmailStoreDelta(accountID: account.id, upsertedLabels: [updated]))
        updateLabelCatalog(updated)
        return Self.providerLabel(from: updated, labels: lock.withLock { labelCatalog })
    }

    // MARK: Folder management (Gmail user labels)

    public func createFolder(name: String, parentID: Folder.ID?) async throws -> Folder {
        // Gmail nests by name, so a system parent would yield `INBOX/Name`, and an
        // unknown one would silently create a top-level label.
        if let parentID, (try? label(id: parentID))?.type != "user" {
            throw MailBackendError.notSupported(.folderCreate)
        }
        let label = try await createLabel(name: name, parentID: parentID, sourceID: mailboxSourceID)
        return try folder(forLabelID: label.id)
    }

    public func createFolder(name: String, parentID: Folder.ID?, sourceID: MailSourceID) async throws -> Folder {
        try validateSource(sourceID)
        return try await createFolder(name: name, parentID: parentID)
    }

    public func renameFolder(id: Folder.ID, name: String) async throws -> Folder {
        guard let client else { throw MailBackendError.notSupported(.folderRename) }
        try requireConnected()
        let current = try label(id: id)
        guard current.type == "user" else { throw MailBackendError.notSupported(.folderRename) }
        let oldPrefix = current.name + "/"
        let children = lock.withLock { labelCatalog.filter { $0.type == "user" && $0.name.hasPrefix(oldPrefix) } }
        let renamed = try await renameLabel(id: id, name: name, sourceID: mailboxSourceID)
        // Gmail does not cascade renames, so nested labels are re-prefixed here.
        let newPrefix = Self.label(id: id, in: lock.withLock { labelCatalog })?.name ?? renamed.name
        // One failed child must not strand the rest; report the first failure afterwards.
        var firstFailure: (any Error)?
        for child in children {
            let newName = newPrefix + "/" + child.name.dropFirst(oldPrefix.count)
            do {
                let updated = try await client.patchLabel(id: child.id, with: GmailLabelWrite(name: newName))
                try await store.apply(GmailStoreDelta(accountID: account.id, upsertedLabels: [updated]))
                updateLabelCatalog(updated)
            } catch {
                firstFailure = firstFailure ?? error
            }
        }
        if let firstFailure { throw firstFailure }
        return try folder(forLabelID: id)
    }

    public func renameFolder(id: Folder.ID, name: String, sourceID: MailSourceID) async throws -> Folder {
        try validateSource(sourceID)
        return try await renameFolder(id: id, name: name)
    }

    public func deleteFolder(id: Folder.ID) async throws {
        guard client != nil else { throw MailBackendError.notSupported(.folderDelete) }
        try requireConnected()
        let current = try label(id: id)
        guard current.type == "user" else { throw MailBackendError.notSupported(.folderDelete) }
        // The API removes only this label, but Gmail's web client and Brev's
        // confirmation ("and all subfolders") delete nested labels too. Deepest
        // first, stopping at the first failure, so a failed delete never strands
        // a child without its parent.
        let prefix = current.name + "/"
        let nested = lock.withLock { labelCatalog.filter { $0.type == "user" && $0.name.hasPrefix(prefix) } }
            .sorted { $0.name.split(separator: "/").count > $1.name.split(separator: "/").count }
        for child in nested {
            try await deleteLabel(id: child.id, sourceID: mailboxSourceID)
        }
        try await deleteLabel(id: id, sourceID: mailboxSourceID)
    }

    public func deleteFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try validateSource(sourceID)
        try await deleteFolder(id: id)
    }

    /// Permanently deletes every message in Trash or Spam.
    public func flushFolder(id: Folder.ID) async throws {
        guard id == "TRASH" || id == "SPAM", let client else { throw MailBackendError.notSupported(.folderFlush) }
        try requireConnected()
        guard grantedScopes.contains("https://mail.google.com/") else {
            throw MailBackendError.notSupported(.providerAPI)
        }
        var messageIDs: [String] = []
        var pageToken: String?
        repeat {
            let page = try await client.listMessages(
                maxResults: 500, pageToken: pageToken, labelIDs: [id], query: nil, includeSpamTrash: true
            )
            messageIDs += page.messages.map(\.id)
            pageToken = page.nextPageToken
        } while pageToken != nil
        for chunk in messageIDs.chunked(maxCount: 1000) {
            try await client.batchDeleteMessages(messageIDs: chunk)
            try await applyStoreDelta(
                GmailStoreDelta(accountID: account.id, removedMessageIDs: chunk),
                adjustsServerLabelCounts: true
            )
            evictCachedBodySearchText(messageIDs: Set(chunk))
            emit(.messagesRemoved(folderID: id, messageIDs: chunk))
        }
        // Count deltas only cover cached messages, so re-read the label's server
        // counts; otherwise uncached deletions stay in the sidebar count.
        if let refreshed = try? await client.getLabel(id: id) {
            try await store.apply(GmailStoreDelta(accountID: account.id, upsertedLabels: [refreshed]))
            updateLabelCatalog(refreshed)
        }
    }

    public func flushFolder(id: Folder.ID, sourceID: MailSourceID) async throws {
        try validateSource(sourceID)
        try await flushFolder(id: id)
    }

    private var mailboxSourceID: MailSourceID {
        MailSourceID(accountID: account.id, mailboxID: account.id)
    }

    private static func label(id: String, in labels: [GmailLabel]) -> GmailLabel? {
        labels.first { $0.id == id }
    }

    /// The sidebar `Folder` for a label, produced by the same mapping as `folders()`.
    private func folder(forLabelID id: String) throws -> Folder {
        let labels = lock.withLock { labelCatalog }
        guard let folder = Self.folders(from: labels).first(where: { $0.id == id }) else {
            throw MailBackendError.notFound(id: id)
        }
        return folder
    }

    public func calendarEvent(from attachmentID: String) async throws -> CalendarEvent {
        _ = attachmentID; throw unsupported()
    }

    public func replyToCalendarInvite(messageID: String, response: AttendeeState) async throws {
        _ = messageID; _ = response; throw unsupported()
    }

    public func subscribeToChanges() -> AsyncStream<MailEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.withLock { subscribers[id] = continuation }
            refreshLiveSyncLoop()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                _ = lock.withLock { self.subscribers.removeValue(forKey: id) }
                refreshLiveSyncLoop()
            }
        }
    }

    private func refreshLiveSyncLoop() {
        guard liveSyncConfiguration.isEnabled, syncReconciler != nil else { return }
        let automatic = liveSyncConfiguration.isAutomaticModeEnabled()
        let instantPush = automatic && liveSyncConfiguration.isInstantPushEnabled()
        let desiredMode: (automatic: Bool, instantPush: Bool)? = automatic
            ? (automatic: true, instantPush: instantPush)
            : nil

        let taskToCancel: Task<Void, Never>? = lock.withLock {
            guard isConnected, !subscribers.isEmpty, let desiredMode else {
                let existing = liveSyncTask
                liveSyncTask = nil
                liveSyncActiveMode = nil
                return existing
            }
            if let current = liveSyncActiveMode,
               current.automatic == desiredMode.automatic,
               current.instantPush == desiredMode.instantPush,
               liveSyncTask != nil {
                return nil
            }
            let existing = liveSyncTask
            let generation = connectionGeneration
            liveSyncActiveMode = desiredMode
            liveSyncTask = Task { [weak self] in
                await self?.runLiveSyncLoop(generation: generation, instantPush: desiredMode.instantPush)
            }
            return existing
        }
        taskToCancel?.cancel()
    }

    private func runLiveSyncLoop(generation: UUID, instantPush: Bool) async {
        guard let reconciler = syncReconciler else { return }
        let config = liveSyncConfiguration

        var doorbellTask: Task<Void, Never>?
        let doorbellActive = LiveSyncFlagBox(false)
        if instantPush, let doorbell = config.doorbellFactory?() {
            doorbellActive.set(true)
            doorbellTask = Task { [weak self] in
                defer { doorbellActive.set(false) }
                for await _ in doorbell.wakeEvents() {
                    guard !Task.isCancelled, let self else { break }
                    if config.wakeCoalesceDelay > 0 {
                        try? await Task.sleep(
                            nanoseconds: UInt64(config.wakeCoalesceDelay * 1_000_000_000)
                        )
                    }
                    guard !Task.isCancelled else { break }
                    guard lock.withLock({ self.isConnected && self.connectionGeneration == generation }) else {
                        break
                    }
                    _ = try? await reconcileExclusive(reconciler, expectedGeneration: generation)
                }
            }
        }
        defer { doorbellTask?.cancel() }

        func currentBaseInterval() -> TimeInterval {
            max(0.05, doorbellActive.value ? config.doorbellCompanionInterval : config.activePollInterval)
        }

        var currentDelay = currentBaseInterval()

        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: UInt64(currentDelay * 1_000_000_000))
            } catch {
                break
            }
            guard !Task.isCancelled else { break }
            let stillActive = lock.withLock {
                isConnected && connectionGeneration == generation && !subscribers.isEmpty
            }
            guard stillActive else { break }

            do {
                try await reconcileExclusive(reconciler, expectedGeneration: generation)
                currentDelay = currentBaseInterval()
            } catch {
                if error is CancellationError { break }
                let requiresReauth = lock.withLock { lastSyncRequiresReauthentication }
                if requiresReauth { break }
                let baseInterval = currentBaseInterval()
                currentDelay = min(currentDelay * 2, max(baseInterval, config.maxBackoffInterval))
                if let retryAvailableAt {
                    currentDelay = max(currentDelay, min(3600, retryAvailableAt.timeIntervalSinceNow))
                }
            }
        }
    }

    public func extensionService<Service>(_ type: Service.Type) -> Service? {
        switch ObjectIdentifier(type) {
        case ObjectIdentifier(QuickReplySenders.self):
            return quickReplySenders as? Service
        case ObjectIdentifier(MailboxAvailabilityProviding.self),
             ObjectIdentifier(SourceRetentionApplying.self), ObjectIdentifier(CachedMessageHeaderProviding.self),
             ObjectIdentifier(BoundedCachedHeaderProviding.self),
             ObjectIdentifier(CachedMessageBodyProviding.self),
             ObjectIdentifier(CachedListUnsubscribeProviding.self),
             ObjectIdentifier(CachedConversationProviding.self):
            return self as? Service
        case ObjectIdentifier(RelatedConversationLoading.self):
            guard relatedConversationConsent != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(LocalAttachmentTextIndexing.self):
            guard localSearchIndex != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(ProgressiveMailSearching.self),
             ObjectIdentifier(LocalDraftAttachmentProviding.self),
             ObjectIdentifier(DraftIdentityResolving.self):
            return self as? Service
        case ObjectIdentifier(ScheduledSendManaging.self), ObjectIdentifier(ScheduledSendEditing.self):
            guard scheduledStore != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(MessageLabelManaging.self):
            guard client != nil else { return nil }
            return self as? Service
        case ObjectIdentifier(AutoReplyManaging.self), ObjectIdentifier(ServerRuleManaging.self):
            return settingsService() as? Service
        case ObjectIdentifier(ProviderLabelCatalogManaging.self):
            return self as? Service
        case ObjectIdentifier(ServerSearchSyntaxProviding.self):
            return self as? Service
        case ObjectIdentifier(MailboxBackgroundRefreshing.self),
             ObjectIdentifier(SyncHealthReporting.self):
            return self as? Service
        case ObjectIdentifier(OutboxManaging.self),
             ObjectIdentifier(SyncConflictManaging.self):
            guard offlineMutationQueue != nil else { return nil }
            return self as? Service
        default:
            return nil
        }
    }

    private func settingsService() -> GmailSettingsService? {
        guard let client, lock.withLock({ isConnected }) else { return nil }
        return GmailSettingsService(accountID: account.id, client: client) { [weak self] in
            await self?.currentGrantedScopes() ?? []
        }
    }

    /// The scopes the account holds right now: the stored grant, re-read per
    /// call, plus the grant this backend was created with.
    private func currentGrantedScopes() async -> Set<String> {
        let stored = await grantedScopesProvider?() ?? []
        return grantedScopes.union(stored)
    }

    /// Blocks `email` with a Gmail filter that skips the inbox and moves new mail to
    /// Trash (Gmail filters cannot file into Spam), then moves the sender's current
    /// Inbox mail to Spam, because a Gmail filter applies only to new mail.
    public func blockSender(email: String) async throws {
        guard let service = settingsService(), let client else { throw unsupported() }
        try await service.blockSender(email: email)
        let address = try GmailSettingsService.blockableAddress(email)
        var messageIDs: [String] = []
        var pageToken: String?
        repeat {
            let page = try await client.listMessages(
                maxResults: 500, pageToken: pageToken, labelIDs: ["INBOX"], query: "from:\(address)", includeSpamTrash: false
            )
            messageIDs += page.messages.map(\.id)
            pageToken = page.nextPageToken
        } while pageToken != nil
        // Cached messages update the local store too; the rest change only on the server.
        let known = try await cachedMessages(ids: messageIDs)
        try await setJunk(true, for: messageIDs.filter { known[$0] != nil })
        for chunk in messageIDs.filter({ known[$0] == nil }).chunked(maxCount: 1000) {
            try await client.batchModifyMessageLabels(messageIDs: chunk, addLabelIDs: ["SPAM"], removeLabelIDs: ["INBOX"])
        }
    }

    public func refreshMailbox(for sourceID: MailSourceID) async throws {
        try validateSource(sourceID)
        guard let syncReconciler else { throw unsupported() }
        try await reconcileExclusive(syncReconciler)
    }

    public func syncHealth(for sourceID: MailSourceID) async -> AccountSyncHealth {
        let state: GmailAccountState? = try? await store.accountState(accountID: account.id)
        let isPaused = retryAvailableAt != nil
        // A pause that a message or a folder ran into has no sync error, but the user needs the reason all the same.
        let error = lock.withLock { lastSyncError }
            ?? (isPaused ? GmailAPIError.quotaExceeded(reason: .rateLimitExceeded, retryAfter: nil).localizedDescription : nil)
        let isCatchingUp = lock.withLock { self.isCatchingUp }
        let successfulAt = lock.withLock { lastSuccessfulSyncAt }
            ?? state?.lastDeltaSyncAt
            ?? state?.lastFullSyncAt
        let pendingCount = await (try? offlineMutationQueue?.pending().count) ?? 0
        let conflicts = await (try? offlineMutationConflictStore?.conflicts().count) ?? 0
        let requiresReauthentication = lock.withLock { lastSyncRequiresReauthentication }
        let healthState: SyncHealthState = if error == nil {
            isCatchingUp ? .syncing : .healthy
        } else if requiresReauthentication {
            .authenticationRequired
        } else {
            .providerError
        }
        return AccountSyncHealth(
            sourceID: sourceID,
            state: healthState,
            lastSuccessfulSyncAt: successfulAt,
            lastErrorDescription: error,
            indexStatus: .notBuilt,
            cacheSizeBytes: 0,
            pendingMutationCount: pendingCount,
            replayConflictCount: conflicts
        )
    }

    public func replayOfflineMutations() async {
        guard let queue = offlineMutationQueue else { return }
        // Claim the snapshot before the first suspension so a wake and a
        // manual Retry cannot both apply the same queued changes.
        let generation = lock.withLock { () -> UUID? in
            guard isConnected, !replayInProgress else { return nil }
            replayInProgress = true
            return connectionGeneration
        }
        guard let generation else { return }
        defer { lock.withLock { replayInProgress = false } }
        do {
            let items = try await queue.pending()
            guard !items.isEmpty else { return }
            // A previous attempt may have persisted a conflict and then
            // failed to remove its queued item. Only finish the removal.
            let recorded = try await Set(offlineMutationConflictStore?.conflicts().map(\.mutation.id) ?? [])
            for mutation in items {
                try Task.checkCancellation()
                try requireConnectionGeneration(generation)
                if !recorded.contains(mutation.id) {
                    do {
                        try await apply(mutation)
                    } catch {
                        let reason = PartialMutationError.reason(for: error)
                        let remaining = Self.remaining(of: mutation, after: error)
                        guard isPermanentReplayError(reason) else {
                            // The next replay must not repeat what Gmail confirmed: it can have changed since.
                            if remaining != mutation { try? await queue.update(remaining) }
                            throw reason
                        }
                        try await recordConflict(remaining, message: reason.localizedDescription)
                    }
                }
                try await queue.remove(id: mutation.id)
                lock.withLock { unsureMoves[mutation.id] = nil }
            }
        } catch {
            // Leave this item and all following items in insertion order.
            if !(error is CancellationError) { recordSyncFailure(error, generation: generation) }
        }
    }

    public func pendingMutations() async -> [PendingMutation] {
        await (try? offlineMutationQueue?.pending()) ?? []
    }

    public func discardMutation(id: UUID) async {
        try? await offlineMutationQueue?.remove(id: id)
    }

    public func discardAllMutations() async {
        try? await offlineMutationQueue?.removeAll()
    }

    public func replayConflicts(for sourceID: MailSourceID) async -> [ReplayConflict] {
        guard sourceID == mailboxSourceID else { return [] }
        let conflicts = await (try? offlineMutationConflictStore?.conflicts()) ?? []
        guard !conflicts.isEmpty else { return [] }
        let folders = await (try? cachedFolders()) ?? []
        return conflicts.map {
            ReplayConflict(
                id: $0.id,
                folderName: account.emailAddress,
                operationDescription: $0.mutation.kind.operationDescription(in: folders),
                failureReason: $0.message,
                detectedAt: $0.detectedAt
            )
        }
    }

    public func dismissConflict(id: UUID, sourceID: MailSourceID) async {
        guard sourceID == mailboxSourceID else { return }
        try? await offlineMutationConflictStore?.remove(id: id)
    }

    public func dismissAllConflicts(for sourceID: MailSourceID) async {
        guard sourceID == mailboxSourceID else { return }
        try? await offlineMutationConflictStore?.removeAll()
    }

    // MARK: Private helpers

    private var readCache: (any GmailReadCacheStore)? {
        store as? (any GmailReadCacheStore)
    }

    private func validateDraftID(_ draft: Draft) throws {
        guard !draft.id.isEmpty else { throw GmailAPIError.invalidRequest }
    }

    private func validateSendDraft(_ draft: Draft) throws {
        try validateDraftID(draft)
        if draft.securityMode != .none {
            guard outboundMessagePreparer != nil else {
                throw OutboundCryptoEngineUnavailableError(mode: draft.securityMode)
            }
            // A single Gmail message cannot isolate Bcc recipients, so an encrypted copy
            // would reveal them through its recipient list.
            if draft.securityMode.requiresEncryption, !draft.bcc.isEmpty {
                throw GmailProtectedSendError.encryptedBccUnsupported
            }
        }
        guard !(draft.to + draft.cc + draft.bcc).isEmpty else {
            throw DraftValidationError.missingRecipients
        }
    }

    /// Builds the draft's MIME (with Bcc header, which Gmail strips on delivery) and prepares it once.
    private func preparedProtectedMIME(
        for draft: Draft, attachments: [MIMEMessageAttachment]
    ) async throws -> Data {
        let from = try await requiredSender(for: draft)
        let mime = try MIMEMessageBuilder(
            draft: draft,
            from: from,
            attachments: attachments,
            includeBccHeader: true
        ).build()
        return try await prepareProtected(mime: mime, draft: draft, senderEmail: from.email)
    }

    private func prepareProtected(mime: Data, draft: Draft, senderEmail: String) async throws -> Data {
        guard let outboundMessagePreparer else {
            throw OutboundCryptoEngineUnavailableError(mode: draft.securityMode)
        }
        let request = OutboundMessageSecurityRequest(
            senderEmail: senderEmail,
            to: draft.to.map(\.email),
            cc: draft.cc.map(\.email),
            bcc: draft.bcc.map(\.email),
            mode: draft.securityMode
        )
        return try await outboundMessagePreparer.prepare(mimeData: mime, request: request)
    }

    private struct StagedSubmission {
        let record: GmailStagedDraft
        let files: [MIMEMessageAttachment]
        let text: GmailServerText
        /// Whether the stored text was not in Gmail, so Drafts may list it as a draft on this device.
        let wasUnsynced: Bool
        /// Whether Brev has opened a newer version of its Gmail draft since. The user has not been told yet.
        let isSeparated: Bool
    }

    /// Stores what is about to be saved or sent, with the Gmail draft it belongs to. It counts as unsynced until
    /// Gmail has exactly this text, and before a send until Gmail has confirmed that: when a send or schedule fails,
    /// the user expects the message in Drafts, whatever happened to its Gmail draft.
    private func stageForSubmission(
        _ draft: Draft, isForSending: Bool = false, lease: GmailDraftOperationCoordinator.Lease
    ) async throws -> StagedSubmission {
        let current = try await draftStaging.stagedDraft(accountID: account.id, draftID: draft.id)
        guard current == nil || current?.draft.id == draft.id else { throw MailBackendError.notFound(id: draft.id) }
        // Reject stale or foreign parts before replacing the last recoverable draft.
        let stagedFiles = try await stagedFiles(of: draft, owners: [draft.remoteID, current?.draft.remoteID])
        let files = stagedFiles.map(\.part)
        // The stored ID is the one Gmail confirmed last. A window that missed an answer has an older one or none,
        // and a second Gmail draft would be a duplicate.
        let knownID = current.flatMap { liveServerDraftID(of: $0) }
        var remoteID = knownID ?? liveServerDraftID(draft.remoteID, for: draft.id)
        var isSeparated = false
        if let id = remoteID, try await isTaken(id, by: draft.id) {
            leaveServerDraft(id, for: draft.id)
            remoteID = nil
            isSeparated = true
        }
        var texts: [GmailServerText] = []
        if let current, remoteID != nil {
            // An earlier build believed that Gmail has the text it stored.
            texts = if let known = current.serverTexts { known } else { await [text(of: current)] }
        }
        let lostID = lock.withLock { draft.remoteID.flatMap { goneServerDrafts[$0] == true ? $0 : nil } }
        // Drafts stored by earlier builds are checked first: those builds did not record a failed edit.
        let isSynced = remoteID != nil && current?.draft.remoteID == remoteID && current?.isUnsynced == false
            && current?.serverTexts != nil && current?.draft.hasSameContent(as: draft) == true
        var record = GmailStagedDraft(
            draft: draft,
            messageID: remoteID == nil ? nil : current?.messageID,
            serverTexts: texts,
            isUnsynced: !isSynced,
            lostRemoteID: current?.lostRemoteID ?? lostID,
            mayBeSent: current?.mayBeSent == true,
            savedAt: Date()
        )
        record.draft.remoteID = remoteID
        record.isUnsynced = !isSynced || isForSending
        let staged = record
        try await draftOperations.withStaging(lease) {
            for file in stagedFiles where file.draftID != draft.id {
                try await self.draftStaging.setAttachment(file.owned(by: draft.id), accountID: self.account.id)
            }
            try await self.draftStaging.setStagedDraft(staged, accountID: self.account.id)
        }
        return StagedSubmission(
            record: staged, files: files, text: GmailServerText(draft, files: files),
            wasUnsynced: current?.isUnsynced == true, isSeparated: isSeparated
        )
    }

    // MARK: Stored drafts and their versions in Gmail

    private static let draftsFolder = Folder(id: "DRAFT", name: "Drafts", role: .drafts)

    private static func isOffline(_ error: Error) -> Bool {
        if case MailBackendError.notConnected = error { return true }
        return error as? GmailAPIError == .transportFailure
    }

    private func refreshDraftsList() { emit(.folderRefreshed(folderID: Self.draftsFolder.id)) }

    /// `id`, or `nil` when there is none, Gmail no longer has that draft, or it holds a text from another app that
    /// the draft here must leave alone.
    private func liveServerDraftID(_ id: String?, for draftID: String) -> String? {
        guard let id, !id.isEmpty, lock.withLock({
            goneServerDrafts[id] == nil && formerServerDrafts[draftID]?.contains(id) != true
        }) else { return nil }
        return id
    }

    private func liveServerDraftID(of record: GmailStagedDraft) -> String? {
        liveServerDraftID(record.draft.remoteID, for: record.draft.id)
    }

    private func leaveServerDraft(_ id: String, for draftID: String) {
        lock.withLock { _ = formerServerDrafts[draftID, default: []].insert(id) }
    }

    /// Whether another stored draft belongs to this Gmail draft.
    private func isTaken(_ id: String, by draftID: String) async throws -> Bool {
        guard let owner = try await draftStaging.draft(accountID: account.id, draftID: id) else { return false }
        return owner.id != draftID
    }

    /// A version that came from Brev or is open in Brev, so a row with it stands for the stored draft.
    private func rememberVersion(_ messageID: String?, of id: String) {
        lock.withLock {
            guard let messageID, draftMessageIDs[id]?.last != messageID else { return }
            draftMessageIDs[id, default: []].append(messageID)
        }
    }

    private func confirmServerDraft(_ id: String, version messageID: String?) {
        lock.withLock { goneServerDrafts[id] = nil }
        rememberVersion(messageID, of: id)
    }

    private func setStored(_ record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease) async throws {
        try await draftOperations.withStaging(lease) {
            try await self.draftStaging.setStagedDraft(record, accountID: self.account.id)
        }
    }

    private func text(of record: GmailStagedDraft) async -> GmailServerText {
        await GmailServerText(record.draft, files: (try? stagedFiles(of: record)) ?? [])
    }

    private enum ServerVersion {
        /// Gmail has a version from Brev. The record says which, and whether it is the newest text. The message comes
        /// along when Brev did not know that version yet.
        case known(GmailStagedDraft, GmailMessage? = nil)
        /// Gmail no longer has the draft, or has it in Trash.
        case gone(id: String)
        /// Gmail has a version from another app, or one that another stored draft stands for.
        case changed(GmailMessage?)
    }

    /// Finds out which version of a draft Gmail has.
    ///
    /// Gmail cannot refuse a save based on the version, so Brev looks right before it replaces, sends or deletes
    /// one. The version decides, and the text is read only for a version Brev does not know: after a lost answer it
    /// can still be Brev's own.
    private func serverVersion(of record: GmailStagedDraft, text: GmailServerText? = nil) async throws -> ServerVersion {
        guard let id = record.draft.remoteID else { throw MailBackendError.notFound(id: record.draft.id) }
        if try await isTaken(id, by: record.draft.id) { return .changed(nil) }
        rememberVersion(record.messageID, of: id)
        for _ in 0 ..< 2 {
            let remote: GmailDraft
            do {
                remote = try await transport.getDraft(id: id)
            } catch GmailAPIError.httpFailure(statusCode: 404) {
                return .gone(id: id)
            }
            guard remote.message?.labelIDs.contains("TRASH") != true else { return .gone(id: id) }
            let own: GmailServerText = if let text { text } else { await self.text(of: record) }
            var known = record
            var found: GmailMessage?
            if let messageID = remote.message?.id, messageID != record.messageID {
                let message: GmailMessage
                do {
                    message = try await transport.getMessage(messageID: messageID, format: .full)
                } catch GmailAPIError.httpFailure(statusCode: 404) {
                    continue // It just changed again.
                }
                let digest = Self.textDigest(of: message)
                // Without a list, an earlier build stored this text as the one in Gmail.
                let texts = record.serverTexts ?? [own]
                if let given = texts.last(where: { $0.message == digest }) {
                    known.serverTexts = [given]
                } else {
                    let isOwn = digest == own.message ? true : await isWritten(message, from: record)
                    guard isOwn else { return .changed(message) }
                    known.serverTexts = [GmailServerText(message: digest, draft: "")]
                }
                known.messageID = messageID
                found = message
            }
            confirmServerDraft(id, version: known.messageID)
            known.isUnsynced = known.serverTexts != [own]
            return .known(known, found)
        }
        throw GmailAPIError.transportFailure
    }

    /// Whether Brev on this device gave Gmail this version of a draft whose stored version is unknown. 0.3.0 recorded
    /// neither the version nor a failed edit, so only the message itself can tell.
    ///
    /// Brev names every message after the local ID of its draft and marks where the text begins in its own way. Another
    /// app writes both anew. Gmail may replace the name. For a scheduled message the mark is then enough, because the
    /// text was finished.
    private func isWritten(_ message: GmailMessage, from record: GmailStagedDraft) async -> Bool {
        guard record.messageID == nil, let payload = message.payload,
              ([payload] + payload.parts.prefix(1)).contains(where: { part in
                  part.mimeType?.lowercased() == "multipart/alternative"
                      && Self.headerMap(part.headers)["content-type"]?.contains("boundary=\"text-") == true
              }) else { return false }
        let header = Self.header(from: message, folderID: Self.draftsFolder.id, labels: [])
        let name = MIMEMessageBuilder.messageIDHeaderValue(draftID: record.draft.id, fromEmail: header.from.email)
        if header.messageID == name { return true }
        guard header.messageID?.hasPrefix("<brev-") != true else { return false }
        return await scheduledDraftIDs().contains(record.draft.id)
    }

    /// The version when Gmail answers soon, for an action that must not wait for it.
    private func promptServerVersion(of record: GmailStagedDraft) async -> ServerVersion? {
        guard liveServerDraftID(of: record) != nil else { return nil }
        return try? await withThrowingTaskGroup(of: ServerVersion?.self) { group in
            group.addTask { try await self.serverVersion(of: record) }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    private static func textDigest(of message: GmailMessage) -> String {
        GmailServerText.message(
            header: header(from: message, folderID: draftsFolder.id, labels: []), body: body(from: message, isDraft: true)
        )
    }

    /// Records a text right before Gmail gets it, so Brev recognizes its own version when the answer is lost.
    private func noteAttempt(
        _ text: GmailServerText, in record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease
    ) async throws -> GmailStagedDraft {
        var record = record
        var texts = record.serverTexts ?? []
        if texts.last != text { texts.append(text) }
        if texts.count > 20 { texts.remove(at: 1) }
        record.serverTexts = texts
        try await setStored(record, lease: lease)
        return record
    }

    /// Makes stored text a draft on this device only, with its files.
    private func release(
        _ record: GmailStagedDraft, lost lostID: String? = nil, lease: GmailDraftOperationCoordinator.Lease
    ) async throws -> GmailStagedDraft {
        let released = record.withoutServerCopy(lost: lostID)
        try await draftOperations.withStaging(lease) {
            for id in record.draft.attachmentIDs {
                // Files staged under the Gmail ID now belong to the draft on this device.
                guard let file = try await self.draftStaging.attachment(accountID: self.account.id, attachmentID: id),
                      file.draftID == record.draft.remoteID else { continue }
                try await self.draftStaging.setAttachment(file.owned(by: record.draft.id), accountID: self.account.id)
            }
            try await self.draftStaging.setStagedDraft(released, accountID: self.account.id)
        }
        refreshDraftsList()
        return released
    }

    /// Keeps the text here as a draft of its own, because its Gmail draft has a version from another app.
    private func separate(
        _ record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease
    ) async throws -> GmailStagedDraft {
        if let id = record.draft.remoteID { leaveServerDraft(id, for: record.draft.id) }
        return try await release(record, lease: lease)
    }

    /// Stops using a Gmail draft after it was deleted, moved or sent. Its text stays as a draft on this device.
    @discardableResult
    private func serverDraftIsGone(
        _ id: String, mayBeSent: Bool, lease: GmailDraftOperationCoordinator.Lease
    ) async -> GmailStagedDraft? {
        let isLost = lock.withLock {
            // A later sync also reports a draft that Brev itself removed.
            let isLost = mayBeSent && goneServerDrafts[id] != false
            goneServerDrafts[id] = isLost
            return isLost
        }
        await removeRows(of: id, lease: lease)
        // If this fails, `goneServerDrafts` still keeps the ID from being used.
        guard let stored = try? await draftStaging.stagedDraft(accountID: account.id, draftID: id),
              stored.draft.remoteID == id else { return nil }
        return try? await release(stored, lost: isLost ? id : nil, lease: lease)
    }

    /// Brev sent the message, which ends its Gmail draft.
    private func finishServerDraft(
        _ id: String, isDeleted: Bool, lease: GmailDraftOperationCoordinator.Lease
    ) async {
        var isDeleted = isDeleted
        if !isDeleted {
            do {
                try await transport.deleteDraft(id: id)
                isDeleted = true
            } catch GmailAPIError.httpFailure(statusCode: 404) {
                isDeleted = true
            } catch { recordSyncFailure(error) }
        }
        lock.withLock { goneServerDrafts[id] = true }
        if isDeleted { await removeRows(of: id, lease: lease) }
    }

    /// Stops a send once when this message may already have been sent: Gmail never confirmed an earlier attempt, or
    /// a Gmail draft of it is gone. The user can look in Sent and then send it again.
    private func requireNoLostCopy(
        of record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease
    ) async throws {
        guard record.mayBeSent || record.lostRemoteID != nil else { return }
        try await forgetLostCopy(of: record, lease: lease)
        throw record.mayBeSent ? Self.unconfirmedSendError : Self.missingServerDraftError
    }

    /// The user is about to be told.
    private func forgetLostCopy(
        of record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease
    ) async throws {
        guard record.mayBeSent || record.lostRemoteID != nil else { return }
        var told = record
        told.mayBeSent = false
        told.lostRemoteID = nil
        try await setStored(told, lease: lease)
        if let lostID = record.lostRemoteID { lock.withLock { goneServerDrafts[lostID] = false } }
    }

    private static var unconfirmedSendError: MailBackendError {
        .backendSpecific(message: String(
            localized: "This message may already have been sent, because Gmail never confirmed an earlier attempt. It was not sent now. Check Sent, then send it again if you still want to.",
            bundle: .module
        ))
    }

    private static var missingServerDraftError: MailBackendError {
        .backendSpecific(message: String(
            localized: "A saved copy of this draft is no longer on the server, so the message was not sent. That copy may have been sent or deleted elsewhere. Check Sent, then send the message again if you still want to.",
            bundle: .module
        ))
    }

    private static var changedElsewhereSendError: MailBackendError {
        .backendSpecific(message: String(
            localized: "This draft was changed in another app, so the message was not sent. The other version is still in Drafts. Send the message again if you still want to send the text you see here.",
            bundle: .module
        ))
    }

    private static var changedElsewhereDiscardError: MailBackendError {
        .backendSpecific(message: String(
            localized: "This draft was changed in another app, so that version was not deleted. Discard again to remove only the text you see here.",
            bundle: .module
        ))
    }

    /// Moving a draft to Trash ends the Gmail draft, and its text and files leave this device. Text that Gmail lacks
    /// stays as a draft here, and a scheduled message still goes out. A move can have waited for a network since
    /// `requestedAt`. Text that was saved, or whose schedule was canceled, after that stays too.
    private func movedToTrash(_ messageID: String, requestedAt: Date? = nil) async {
        let records = await (try? draftStaging.stagedDrafts(accountID: account.id)) ?? []
        let known = lock.withLock { draftMessageIDs.first { $0.value.contains(messageID) }?.key }
        guard let id = known ?? records.first(where: { $0.messageID == messageID })?.draft.remoteID else { return }
        rememberVersion(messageID, of: id)
        // When the draft was already gone, Brev dealt with its text then.
        let wasGone = lock.withLock { goneServerDrafts.updateValue(false, forKey: id) != nil }
        guard !wasGone, let draftID = records.first(where: { $0.draft.remoteID == id })?.draft.id else { return }
        let isScheduled = await scheduledDraftIDs().contains(draftID)
        _ = try? await draftOperations.withOperation(identifiers: [draftID, id]) { lease in
            guard var stored = try await self.draftStaging.stagedDraft(accountID: self.account.id, draftID: draftID),
                  stored.draft.remoteID == id else { return }
            // Opening a version from Gmail stores it, but that is not a change.
            let isNewer = !stored.isServerCopy && requestedAt.map { $0 < stored.savedAt ?? .distantPast } ?? false
            guard stored.isUnsynced || isScheduled || isNewer else {
                // An earlier build did not record a failed edit, so its text stays.
                if stored.serverTexts != nil { try await self.removeStored(stored, lease: lease) }
                return
            }
            if !isNewer, await stored.serverTexts == [self.text(of: stored)] {
                // The user deleted exactly this text, although an action with it had failed.
                stored.isUnsynced = false
                guard isScheduled else { return try await self.removeStored(stored, lease: lease) }
                stored = try await self.withoutSyncedEdit(stored, lease: lease)
            }
            _ = try await self.release(stored, lease: lease)
        }
    }

    /// Text that was in Gmail goes with its Gmail draft. For a scheduled message, that leaves what was scheduled.
    /// Earlier builds did not record whether Gmail got the text, so theirs stays.
    private func withoutSyncedEdit(
        _ record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease
    ) async throws -> GmailStagedDraft {
        guard !record.isUnsynced, record.serverTexts != nil, let submitted = try await scheduledStore?.scheduledDraft(
            accountID: account.id, draftID: record.draft.id
        ), !submitted.hasSameContent(as: record.draft) else { return record }
        let kept = record.holding(submitted)
        try await setStored(kept, lease: lease)
        return kept
    }

    /// The stored drafts of these messages, so Undo of a move to Trash can put them back as they were.
    private func storedDrafts(behind messageIDs: [String]) async -> [RemovedDraft] {
        let ids = lock.withLock { draftMessageIDs.filter { !Set($0.value).isDisjoint(with: messageIDs) }.map(\.key) }
        var drafts: [RemovedDraft] = []
        for record in await (try? draftStaging.stagedDrafts(accountID: account.id)) ?? [] {
            guard ids.contains(record.draft.remoteID ?? "") || messageIDs.contains(record.messageID ?? "") else { continue }
            await drafts.append(RemovedDraft(record: record, files: ownedFiles(of: record)))
        }
        return drafts
    }

    /// Undoes the removal of stored drafts, unless something newer is stored for the same draft. If this fails, opening
    /// the row downloads the draft again.
    private func putBack(_ drafts: [RemovedDraft]) async {
        for removed in drafts {
            let draft = removed.record.draft
            let identifiers = [draft.id, draft.remoteID ?? ""]
            _ = try? await draftOperations.withOperation(identifiers: identifiers) { lease in
                for id in identifiers where !id.isEmpty {
                    guard try await self.draftStaging.stagedDraft(accountID: self.account.id, draftID: id) == nil else { return }
                }
                try await self.draftOperations.withStaging(lease) { try await self.put(removed.files, removed.record) }
            }
        }
    }

    private func removeStored(_ record: GmailStagedDraft, lease: GmailDraftOperationCoordinator.Lease) async throws {
        // A window can still hold this text, and it may have been sent.
        if record.mayBeSent || record.lostRemoteID != nil, let id = record.draft.remoteID {
            lock.withLock { goneServerDrafts[id] = true }
        }
        try await draftOperations.withStaging(lease) {
            try await self.draftStaging.removeDraft(accountID: self.account.id, draftID: record.draft.id)
        }
    }

    private func restoredFromTrash(_ messageIDs: [String]) {
        lock.withLock {
            for (id, known) in draftMessageIDs where !Set(known).isDisjoint(with: messageIDs) {
                goneServerDrafts[id] = nil
            }
        }
    }

    /// After a sync, finds out what happened to the Gmail drafts of text that waits here, and of scheduled messages.
    /// Without this, text whose Gmail draft was deleted or sent elsewhere could be missing from Drafts. Text that was in
    /// Gmail is removed here with its files once its draft there is gone.
    ///
    /// Gmail is asked only when Drafts has no row for the stored version: about the drafts whose message just changed,
    /// and in the first sync about all of them. That happens before the draft is locked, so a save never waits for it.
    private func settleStoredDrafts(changedIDs: [String]?, isFirstSync: Bool) async {
        let scheduled = await scheduledDraftIDs()
        for record in await (try? draftStaging.stagedDrafts(accountID: account.id)) ?? [] {
            guard let remoteID = liveServerDraftID(of: record) else { continue }
            let isScheduled = scheduled.contains(record.draft.id)
            let isWaiting = record.isUnsynced || isScheduled
            // An earlier build did not record a failed edit, so its text stays until the draft is opened.
            guard isWaiting || record.serverTexts != nil else { continue }
            let hasChanged = changedIDs == nil || record.messageID.map { changedIDs?.contains($0) == true } ?? false
            let version: ServerVersion
            if await hasRow(record) {
                // Gmail still has the version this text builds on. That can be this very text.
                guard record.isUnsynced, record.serverTexts?.count == 1 else { continue }
                var known = record
                known.isUnsynced = await record.serverTexts != [text(of: record)]
                version = .known(known)
            } else if hasChanged || isFirstSync, let found = try? await serverVersion(of: record) {
                version = found
            } else { continue }
            // A composer that owns the draft right now finds out by itself.
            _ = try? await draftOperations.withOperation(identifiers: [record.draft.id, remoteID]) { lease in
                if isWaiting { return try await self.settle(record, as: version, lease: lease) }
                switch version {
                case .gone: break
                // A version that was only opened here holds nothing that Gmail lacks.
                case .changed where record.isServerCopy: break
                case .known, .changed: return
                }
                guard try await self.draftStaging.stagedDraft(accountID: self.account.id, draftID: record.draft.id) == record
                else { return }
                try await self.removeStored(record, lease: lease)
            }
        }
    }

    /// Makes a stored draft follow what Gmail has, unless it was saved again since the lookup.
    private func settle(
        _ record: GmailStagedDraft, as version: ServerVersion, lease: GmailDraftOperationCoordinator.Lease
    ) async throws {
        guard try await draftStaging.stagedDraft(accountID: account.id, draftID: record.draft.id) == record else { return }
        switch version {
        case .known(let known, _):
            guard known != record else { return }
            try await setStored(known, lease: lease)
            refreshDraftsList()
        case .gone(let id):
            _ = try await withoutSyncedEdit(record, lease: lease)
            await serverDraftIsGone(id, mayBeSent: true, lease: lease)
        case .changed:
            let kept = try await separate(withoutSyncedEdit(record, lease: lease), lease: lease)
            // A scheduled message still goes out as it is.
            if await !isInOutbox(kept) { emit(.draftKeptSeparately) }
        }
    }

    /// Makes Gmail's version of a draft the one Brev edits, with its files, under a new local ID. A window that still
    /// shows the text it replaces saves that as a separate draft.
    private func openServerVersion(_ message: GmailMessage, of id: String,
                                   replacing old: GmailStagedDraft?) async throws -> Draft {
        guard let payload = message.payload else { throw GmailAPIError.malformedResponse }
        let header = Self.header(from: message, folderID: Self.draftsFolder.id, labels: [])
        let body = Self.body(from: message, isDraft: true)
        // Saving replaces the whole message, so nothing in it may be missing from the editor.
        let pieces = Self.unlistedPieces(payload)
        guard pieces == 0 || pieces == 1 && (body.html != nil || body.plainText != nil) else {
            throw Self.unreadableDraftError
        }
        let html = body.html ?? GmailServerText.html(fromPlainText: body.plainText ?? "")
        let localID = UUID().uuidString
        var files: [GmailStagedAttachment] = []
        for attachment in body.attachments {
            let partID = attachment.resource?.split(separator: "|", maxSplits: 1).last.map(String.init) ?? ""
            let data: Data = if let data = Self.part(in: payload, id: partID).flatMap(Self.inlineAttachmentData) {
                data
            } else {
                try await downloadAttachment(attachment)
            }
            // The editor shows only the images that the text refers to. Any other file is an ordinary attachment.
            let contentID = attachment.contentID.flatMap { html.contains("cid:\($0)") ? $0 : nil }
            files.append(GmailStagedAttachment(
                id: (contentID == nil ? "gmail-stage-" : "gmail-inline-") + UUID().uuidString, draftID: localID,
                filename: attachment.name, mimeType: attachment.mimeType, data: data,
                isInline: contentID != nil, contentID: contentID
            ))
        }
        let identityID = await identityID(of: header.from, replacing: old?.draft)
        let draft = Draft(
            id: localID, remoteID: id, identityID: identityID,
            threadID: message.threadID ?? old?.draft.threadID, inReplyToMessageID: header.inReplyTo,
            forwardedMessageID: old?.draft.forwardedMessageID, to: header.to, cc: header.cc, bcc: header.bcc,
            subject: header.subject, htmlBody: html, attachmentIDs: files.map(\.id),
            followUpRequest: old?.draft.followUpRequest, readReceiptRequest: old?.draft.readReceiptRequest,
            securityMode: old?.draft.securityMode ?? .none
        )
        let given = GmailServerText(draft, files: files.map(\.part)).draft
        let record = GmailStagedDraft(
            draft: draft, messageID: message.id,
            serverTexts: [GmailServerText(message: Self.textDigest(of: message), draft: given)],
            isServerCopy: true, savedAt: Date()
        )
        let newFiles = files
        let identifiers = [localID, id, old?.draft.id ?? ""]
        try await draftOperations.withOperation(identifiers: identifiers) { lease in
            guard try await self.draftStaging.stagedDraft(accountID: self.account.id, draftID: id) == old else {
                throw GmailDraftOperationError.busy
            }
            var replaced: RemovedDraft?
            if let old {
                let isScheduled = await self.scheduledDraftIDs().contains(old.draft.id)
                if old.isUnsynced || old.serverTexts == nil || isScheduled {
                    let kept = try await self.separate(self.withoutSyncedEdit(old, lease: lease), lease: lease)
                    if await !self.isInOutbox(kept) { self.emit(.draftKeptSeparately) }
                } else {
                    replaced = await RemovedDraft(record: old, files: self.ownedFiles(of: old))
                    try await self.draftOperations.withStaging(lease) {
                        try await self.draftStaging.removeDraft(accountID: self.account.id, draftID: old.draft.id)
                    }
                }
            }
            let previous = replaced
            try await self.draftOperations.withStaging(lease) {
                do {
                    try await self.put(newFiles, record)
                } catch {
                    try? await self.draftStaging.removeDraft(accountID: self.account.id, draftID: localID)
                    if let previous { try? await self.put(previous.files, previous.record) }
                    throw error
                }
            }
            self.rememberVersion(old?.messageID, of: id)
            self.confirmServerDraft(id, version: message.id)
            await self.showRow(message, of: id, lease: lease)
        }
        return draft
    }

    private func put(_ files: [GmailStagedAttachment], _ record: GmailStagedDraft) async throws {
        try await draftStaging.setStagedDraft(record, files: files, accountID: account.id)
    }

    /// How many pieces of a message are not listed as files. `MessageBody` holds the text of one such piece. An app that
    /// puts a file between two paragraphs makes two, and an attached message that cannot be downloaded counts as two.
    private static func unlistedPieces(_ part: GmailMessagePart) -> Int {
        if part.resolvedAttachmentFilename != nil { return 0 }
        if part.isAttachedMessage { return 2 }
        let isContainer = part.mimeType?.lowercased().hasPrefix("multipart/") == true
        guard isContainer || !part.parts.isEmpty else {
            return part.body?.data?.isEmpty == false || (part.body?.size ?? 0) > 0 ? 1 : 0
        }
        let pieces = part.parts.map(unlistedPieces)
        // The alternatives are versions of the same text.
        return part.mimeType?.lowercased() == "multipart/alternative" ? pieces.max() ?? 0 : pieces.reduce(0, +)
    }

    private static var unreadableDraftError: MailBackendError {
        .backendSpecific(message: String(
            localized: "Brev can't show everything in this draft, and saving it here would remove the rest. The draft was left unchanged. Continue in the app you wrote it in.",
            bundle: .module
        ))
    }

    // MARK: Rows of stored drafts

    /// Shows Brev's own change to a Gmail draft in Drafts right away. The next sync brings Gmail's row for it.
    private func showServerDraft(
        _ remote: GmailDraft, holding draft: Draft, from sender: Correspondent,
        lease: GmailDraftOperationCoordinator.Lease
    ) async {
        guard let message = remote.message else { return }
        func list(_ people: [Correspondent]) -> String {
            people.map { person in
                guard let name = person.name else { return person.email }
                let quoted = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(quoted)\" <\(person.email)>"
            }.joined(separator: ", ")
        }
        var headers = [
            GmailMessageHeader(name: "From", value: list([sender])),
            GmailMessageHeader(name: "To", value: list(draft.to)),
            GmailMessageHeader(name: "Cc", value: list(draft.cc)),
            GmailMessageHeader(name: "Bcc", value: list(draft.bcc)),
            GmailMessageHeader(name: "Subject", value: draft.subject)
        ]
        if let parent = draft.inReplyToMessageID {
            headers.append(GmailMessageHeader(name: "In-Reply-To", value: parent))
        }
        await showRow(GmailMessage(
            id: message.id,
            threadID: message.threadID ?? draft.threadID ?? message.id,
            labelIDs: message.labelIDs.isEmpty ? [Self.draftsFolder.id] : message.labelIDs,
            snippet: Self.snippet(of: draft),
            internalDate: String(Int64(Date().timeIntervalSince1970 * 1000)),
            payload: GmailMessagePart(headers: headers)
        ), of: remote.id, lease: lease)
    }

    private func removeRows(of id: String, lease: GmailDraftOperationCoordinator.Lease) async {
        await showRow(nil, of: id, lease: lease)
    }

    /// Makes `message` the only row of a Gmail draft in the cache.
    private func showRow(_ message: GmailMessage?, of id: String, lease: GmailDraftOperationCoordinator.Lease) async {
        var old: [String] = []
        for messageID in Set(lock.withLock { draftMessageIDs[id] } ?? []).sorted() where messageID != message?.id {
            if await isDraftRow(messageID) { old.append(messageID) }
        }
        guard message != nil || !old.isEmpty else { return }
        let isNew = if let message { await !isDraftRow(message.id) } else { false }
        let delta = GmailStoreDelta(
            accountID: account.id,
            // The body cache owns the text.
            upsertedMessages: message.map { [readCache == nil ? $0 : $0.strippingInlineBodyData()] } ?? [],
            removedMessageIDs: old
        )
        do {
            try await draftOperations.withStaging(lease) { try await self.applyStoreDelta(delta) }
        } catch { return } // The next sync brings the row.
        if !old.isEmpty { emit(.messagesRemoved(folderID: Self.draftsFolder.id, messageIDs: old)) }
        if let message, isNew { emit(.messagesAdded(folderID: Self.draftsFolder.id, messageIDs: [message.id])) }
    }

    private func isDraftRow(_ messageID: String) async -> Bool {
        let labels = try? await store.messageLabelIDs(accountID: account.id, messageID: messageID)
        return labels.map { GmailLabelVisibility.lists($0, under: Self.draftsFolder.id) } == true
    }

    private func hasRow(_ record: GmailStagedDraft) async -> Bool {
        guard let messageID = record.messageID else { return false }
        return await isDraftRow(messageID)
    }

    private static func snippet(of draft: Draft) -> String {
        String(HTMLTextStripper.plainText(from: draft.htmlBody)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }

    private func scheduledDraftIDs() async -> Set<String> {
        await Set((try? scheduledStore?.scheduledSends(accountID: account.id))?.map(\.draftID) ?? [])
    }

    /// Whether Outbox lists exactly this text. Text typed after scheduling is a draft again.
    private func isInOutbox(_ record: GmailStagedDraft) async -> Bool {
        let submitted = try? await scheduledStore?.scheduledDraft(accountID: account.id, draftID: record.draft.id)
        return submitted?.hasSameContent(as: record.draft) == true
    }

    /// Text that Gmail lacks and that neither a row of a Gmail draft nor Outbox stands for.
    private func deviceOnlyDrafts() async throws -> [GmailStagedDraft] {
        let records = try await draftStaging.stagedDrafts(accountID: account.id).filter(\.isUnsynced)
        var result: [GmailStagedDraft] = []
        for record in records {
            if liveServerDraftID(of: record) != nil, await hasRow(record) { continue }
            if await !isInOutbox(record) { result.append(record) }
        }
        return result
    }

    /// Rows for that text. They are never written to the message cache, where a full sync would
    /// remove them.
    private func localDraftHeaders(in folder: Folder) async -> [MessageHeader] {
        guard folder.role == .drafts, let records = try? await deviceOnlyDrafts() else { return [] }
        return records.map { record in
            let draft = record.draft
            var header = MessageHeader(
                id: draft.id,
                threadID: draft.id,
                folderID: folder.id,
                from: Correspondent(name: account.displayName, email: account.emailAddress),
                to: draft.to,
                cc: draft.cc,
                bcc: draft.bcc,
                subject: draft.subject,
                snippet: Self.snippet(of: draft),
                date: record.savedAt ?? Date(),
                isRead: true,
                hasAttachments: !draft.attachmentIDs.isEmpty
            )
            header.isOnlyOnThisDevice = true
            return header
        }.sorted { $0.date > $1.date }
    }

    private func localDraftBody(for messageID: String) async -> MessageBody? {
        guard let record = try? await draftStaging.stagedDraft(accountID: account.id, draftID: messageID),
              record.draft.id == messageID else { return nil }
        let html = record.draft.htmlBody
        return MessageBody(messageID: messageID, html: html, plainText: HTMLTextStripper.plainText(from: html))
    }

    /// The members of `messageIDs` that are rows of text on this device.
    private func deviceOnlyDraftIDs(in messageIDs: [String]) async -> Set<String> {
        guard let drafts = try? await deviceOnlyDrafts(), !drafts.isEmpty else { return [] }
        return Set(drafts.map(\.draft.id)).intersection(messageIDs)
    }

    /// Refuses the whole selection before any request when it holds a draft with nothing in Gmail to act on.
    /// Skipping such a draft would look like success for every row.
    private func requireServerMessages(_ messageIDs: [String]) async throws {
        guard await deviceOnlyDraftIDs(in: messageIDs).isEmpty else {
            throw MailBackendError.backendSpecific(message: String(
                localized: "A draft that exists only on this device can't be moved or changed here. Open it and save it to the server first.",
                bundle: .module
            ))
        }
    }

    private struct RemovedDraft {
        let record: GmailStagedDraft
        let files: [GmailStagedAttachment]
        /// The text that is stored instead.
        var replacement: Draft?
    }

    /// Deletes text that is listed as a draft on this device, all or none. An older version in Gmail stays, and so
    /// does the message in Outbox when the text was typed after scheduling. The returned closure puts the text and
    /// files back.
    private func removeDeviceOnlyDrafts(_ ids: Set<String>) async throws -> @Sendable () async throws -> Void {
        var removed: [RemovedDraft] = []
        do {
            for id in ids {
                let draft = try await draftOperations.withOperation(identifiers: [id]) { lease -> RemovedDraft? in
                    guard let record = try await self.draftStaging.stagedDraft(accountID: self.account.id, draftID: id)
                    else { return nil }
                    let files = await self.ownedFiles(of: record)
                    if let submitted = try await self.scheduledStore?.scheduledDraft(accountID: self.account.id, draftID: id) {
                        try await self.setStored(record.holding(submitted), lease: lease)
                        return RemovedDraft(record: record, files: files, replacement: submitted)
                    }
                    try await self.draftOperations.withStaging(lease) {
                        try await self.draftStaging.removeDraft(accountID: self.account.id, draftID: id)
                    }
                    return RemovedDraft(record: record, files: files)
                }
                guard let draft else { continue }
                removed.append(draft)
                emit(.messagesRemoved(folderID: Self.draftsFolder.id, messageIDs: [id]))
            }
        } catch {
            try? await restoreDeviceOnlyDrafts(removed)
            throw error
        }
        let drafts = removed
        return { [self] in try await restoreDeviceOnlyDrafts(drafts) }
    }

    private func restoreDeviceOnlyDrafts(_ drafts: [RemovedDraft]) async throws {
        for removed in drafts {
            let record = removed.record
            try await draftOperations.withOperation(identifiers: [record.draft.id]) { lease in
                try await self.draftOperations.withStaging(lease) {
                    let stored = try await self.draftStaging.stagedDraft(accountID: self.account.id, draftID: record.draft.id)
                    guard let stored else { return try await self.put(removed.files, record) }
                    // A window that is still open may have saved newer text under the same ID.
                    guard removed.replacement?.hasSameContent(as: stored.draft) == true else { return }
                    try await self.put(removed.files, stored.holding(record.draft))
                }
            }
        }
        refreshDraftsList()
    }

    /// The files of a draft, each staged under its local ID or under a Gmail ID it has or had. 0.3.0 used the
    /// latter. The error names a file that is missing or belongs to another draft.
    private func stagedFiles(of draft: Draft, owners: [String?]) async throws -> [GmailStagedAttachment] {
        var result: [GmailStagedAttachment] = []
        for id in draft.attachmentIDs {
            guard let file = try await draftStaging.attachment(accountID: account.id, attachmentID: id) else {
                throw MailBackendError.notFound(id: id)
            }
            if file.draftID != draft.id {
                let other = try await draftStaging.draft(accountID: account.id, draftID: file.draftID)
                guard owners.contains(file.draftID), other == nil || other?.id == draft.id
                    || other?.attachmentIDs.contains(id) == false else { throw MailBackendError.notFound(id: id) }
            }
            result.append(file)
        }
        return result
    }

    private func stagedFiles(of record: GmailStagedDraft) async throws -> [MIMEMessageAttachment] {
        try await stagedFiles(of: record.draft, owners: [record.draft.remoteID]).map(\.part)
    }

    /// The files that go when the draft is removed, without those that are already missing.
    private func ownedFiles(of record: GmailStagedDraft) async -> [GmailStagedAttachment] {
        var files: [GmailStagedAttachment] = []
        for id in record.draft.attachmentIDs {
            let file = try? await draftStaging.attachment(accountID: account.id, attachmentID: id)
            if let file, file.draftID == record.draft.id || file.draftID == record.draft.remoteID { files.append(file) }
        }
        return files
    }

    /// The address a message goes out from. Someone who chose an alias must not reveal the main address instead.
    private func requiredSender(for draft: Draft) async throws -> Correspondent {
        // The address may have been removed since the list was read, so an old list is no answer.
        if let chosen = draft.identityID, chosen != account.emailAddress { _ = try await loadSendAs(again: true) }
        let sender = try await sender(for: draft)
        guard draft.identityID == nil || draft.identityID == sender.email else {
            throw DraftValidationError.senderUnavailable
        }
        return sender
    }

    /// The alias another app chose for a draft, or the one chosen here when Gmail's list doesn't tell.
    private func identityID(of from: Correspondent, replacing old: Draft?) async -> String? {
        func isFrom(_ email: String) -> Bool { email.caseInsensitiveCompare(from.email) == .orderedSame }
        var aliases = await (try? loadSendAs()) ?? []
        // It may have been added in Gmail since the list was read.
        if !isFrom(account.emailAddress), !aliases.contains(where: { isFrom($0.sendAsEmail) }) {
            aliases = await (try? loadSendAs(again: true)) ?? aliases
        }
        guard let alias = aliases.first(where: { Self.isUsableSendAs($0) && isFrom($0.sendAsEmail) })
        else { return old?.identityID }
        return alias.isPrimary == true ? nil : alias.sendAsEmail
    }

    private func sender(for draft: Draft) async throws -> Correspondent {
        let aliases: [GmailSendAs]
        do {
            aliases = try await loadSendAs()
        } catch {
            guard draft.identityID == nil else { throw error }
            return Correspondent(email: account.emailAddress)
        }
        if let identityID = draft.identityID,
           let alias = aliases.first(where: { Self.isUsableSendAs($0) && $0.sendAsEmail == identityID }) {
            return Correspondent(name: alias.displayName, email: alias.sendAsEmail)
        }
        if let primary = aliases.first(where: { Self.isUsableSendAs($0) && $0.isPrimary == true }) {
            return Correspondent(name: primary.displayName, email: primary.sendAsEmail)
        }
        return Correspondent(email: account.emailAddress)
    }

    private func loadSendAs(again: Bool = false) async throws -> [GmailSendAs] {
        if !again, let cached = lock.withLock({ sendAsAliases }) { return cached }
        guard hasSendAsScope else { throw MailBackendError.notSupported(.aliases) }
        let fetched = try await transport.listSendAs()
        lock.withLock {
            sendAsAliases = fetched
            sendAsProbeCompleted = true
        }
        return fetched
    }

    /// Probes send-as metadata during connect so capabilities describe the
    /// account's actual grants and Workspace policy rather than optimistic UI.
    private func probeSendAsMetadata(generation: UUID) async {
        guard hasSendAsScope else {
            lock.withLock {
                guard connectionGeneration == generation else { return }
                sendAsProbeCompleted = true
                sendAsAliases = nil
            }
            return
        }
        do {
            let fetched = try await transport.listSendAs()
            lock.withLock {
                guard connectionGeneration == generation else { return }
                sendAsAliases = fetched
                sendAsProbeCompleted = true
            }
        } catch {
            lock.withLock {
                guard connectionGeneration == generation else { return }
                sendAsAliases = nil
                sendAsProbeCompleted = true
            }
        }
    }

    private var hasSendAsScope: Bool {
        grantedScopes.contains("https://mail.google.com/")
            || grantedScopes.contains("https://www.googleapis.com/auth/gmail.settings.basic")
    }

    private static func isUsableSendAs(_ alias: GmailSendAs) -> Bool {
        guard alias.isPrimary != true else { return true }
        guard let status = alias.verificationStatus?.trimmingCharacters(in: .whitespacesAndNewlines),
              !status.isEmpty
        else { return true }
        return status.caseInsensitiveCompare("accepted") == .orderedSame
    }

    private func requireConnected() throws {
        guard lock.withLock({ isConnected }) else { throw MailBackendError.notConnected }
    }

    public func apply(_ mutation: PendingMutation) async throws {
        try validateSource(mutation.sourceID)
        switch mutation.kind {
        case .setRead(let value):
            try await applyLabelMutation(
                messageIDs: mutation.messageIDs,
                add: value ? [] : ["UNREAD"],
                remove: value ? ["UNREAD"] : []
            )
        case .setFlagged(let value):
            try await applyLabelMutation(
                messageIDs: mutation.messageIDs,
                add: value ? ["STARRED"] : [],
                remove: value ? [] : ["STARRED"]
            )
        case .move(let folderID):
            guard let folder = try? await folders().first(where: { $0.id == folderID })
            else { throw MailBackendError.notFound(id: folderID) }
            var unsure: [String] = []
            do {
                try await performMove(
                    messageIDs: mutation.messageIDs, to: folder, requestedAt: mutation.createdAt, unsure: &unsure
                )
            } catch {
                noteUnsure(unsure, inMove: mutation.id)
                throw error
            }
        case .setJunk(let value):
            try await applyLabelMutation(
                messageIDs: mutation.messageIDs,
                add: value ? ["SPAM"] : ["INBOX"],
                remove: value ? ["INBOX"] : ["SPAM"]
            )
        case .setLabels(let ids, let isEnabled):
            // The queue holds provider IDs. A deleted ID must never resolve to a different label's display name.
            for id in ids {
                _ = try label(id: id)
            }
            try await applyLabelMutation(messageIDs: mutation.messageIDs, add: isEnabled ? ids : [], remove: isEnabled ? [] : ids)
        case .delete:
            var unsure: [String] = []
            try await trashMessages(mutation.messageIDs, requestedAt: mutation.createdAt, unsure: &unsure)
        case .setFlagColor, .copy, .send, .sendStagedDraft:
            throw MailBackendError.notSupported(.providerAPI)
        }
    }

    private func enqueueIfRetryable(
        _ kind: PendingMutation.Kind,
        messageIDs: [String],
        error: Error
    ) async -> Bool {
        await enqueue(kind, messageIDs: messageIDs, error: error) != nil
    }

    /// Queues what Gmail has not confirmed yet, when `error` can pass.
    private func enqueue(_ kind: PendingMutation.Kind, messageIDs: [String], error: Error) async -> PendingMutation? {
        guard shouldQueue(PartialMutationError.reason(for: error)), let queue = offlineMutationQueue else { return nil }
        let mutation = Self.remaining(
            of: PendingMutation(kind: kind, sourceID: mailboxSourceID, messageIDs: messageIDs), after: error
        )
        guard await (try? queue.enqueue(mutation)) != nil else { return nil }
        return mutation
    }

    /// The same change without the messages that Gmail confirmed before `error`.
    private static func remaining(of mutation: PendingMutation, after error: Error) -> PendingMutation {
        guard let partial = error as? PartialMutationError else { return mutation }
        let completed = Set(partial.completedMessageIDs)
        return PendingMutation(
            id: mutation.id, kind: mutation.kind, sourceID: mutation.sourceID,
            messageIDs: mutation.messageIDs.filter { !completed.contains($0) },
            createdAt: mutation.createdAt, attempt: mutation.attempt
        )
    }

    private func noteUnsure(_ messageIDs: [String], inMove id: UUID) {
        guard !messageIDs.isEmpty else { return }
        lock.withLock { unsureMoves[id, default: []].formUnion(messageIDs) }
    }

    /// Takes back a queued move that has not reached Gmail. A replay that is running may be sending it, so that
    /// finishes first. Returns `nil` when the move is no longer queued.
    private func withdraw(_ id: UUID) async throws -> GmailWithdrawnMove? {
        guard let queue = offlineMutationQueue else { return nil }
        while lock.withLock({
            if replayInProgress { return true }
            replayInProgress = true
            return false
        }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        defer { lock.withLock { replayInProgress = false } }
        guard let mutation = try await queue.pending().first(where: { $0.id == id }) else { return nil }
        try await queue.remove(id: id)
        let unsure = lock.withLock { unsureMoves.removeValue(forKey: id) } ?? []
        return GmailWithdrawnMove(waiting: Set(mutation.messageIDs), unsure: unsure)
    }

    private func shouldQueue(_ error: Error) -> Bool {
        if let error = error as? GmailAPIError {
            if case .quotaExceeded = error { return true }
            return error == .transportFailure || error.isRetryable
        }
        guard let error = error as? MailBackendError else { return false }
        switch error {
        case .notConnected, .network, .rateLimited: return true
        default: return false
        }
    }

    private func isPermanentReplayError(_ error: any Error) -> Bool {
        switch error {
        case let error as MailBackendError:
            switch error {
            case .notFound, .permissionDenied, .quotaExceeded, .notSupported, .authenticationRequired: true
            default: false
            }
        case let error as GmailAPIError:
            switch error {
            case .reauthenticationRequired, .domainPolicy, .httpFailure(statusCode: 403), .httpFailure(statusCode: 404): true
            default: false
            }
        default: false
        }
    }

    private func recordConflict(_ mutation: PendingMutation, message: String) async throws {
        guard let offlineMutationConflictStore else { throw unsupported() }
        let conflict = MutationConflict(mutation: mutation, reason: .rejectedByServer, message: message)
        try await offlineMutationConflictStore.append([conflict])
    }

    /// Runs at most one reconcile at a time. Callers arriving while a pass
    /// is in flight — including the background pass started by `connect()`
    /// on a warm cache — await the same task instead of racing a second
    /// pass over the same store.
    private func reconcileExclusive(
        _ reconciler: GmailSyncReconciler,
        allowsFreshDeliveries: Bool = true, expectedGeneration: UUID? = nil
    ) async throws {
        let task = try lock.withLock {
            if let expectedGeneration, connectionGeneration != expectedGeneration { throw CancellationError() }
            guard isConnected else { throw MailBackendError.notConnected }
            if let reconcileTask { return reconcileTask }
            let generation = connectionGeneration
            let task = Task {
                defer {
                    lock.withLock {
                        if connectionGeneration == generation { reconcileTask = nil }
                    }
                }
                do {
                    try await reconcile(reconciler, generation: generation, allowsFreshDeliveries: allowsFreshDeliveries)
                } catch {
                    guard lock.withLock({ connectionGeneration == generation }),
                          !Task.isCancelled else { throw CancellationError() }
                    if !(error is CancellationError) { recordSyncFailure(error, generation: generation) }
                    throw Self.providerNeutralError(error)
                }
            }
            reconcileTask = task
            return task
        }
        try await task.value
    }

    private func reconcile(
        _ reconciler: GmailSyncReconciler, generation: UUID, allowsFreshDeliveries: Bool
    ) async throws {
        var changedIDs: [String]?
        var savedIDs: [String]? = []
        var before: [String: GmailMessageSummary] = [:]
        let state: GmailAccountState
        var freshDeliveryIDs = Set<String>()
        defer {
            lock.withLock {
                if connectionGeneration == generation { isCatchingUp = false }
            }
        }
        do {
            let outcome = try await reconciler.deltaSyncWithProvenance { ids in
                try self.requireConnectionGeneration(generation)
                changedIDs = ids
                if let ids { savedIDs?.append(contentsOf: ids) } else { savedIDs = nil }
                before = try await self.messageSummaries(ids: ids)
            } didSavePart: { deliveries in
                try await self.publishChanges(
                    since: before, changedIDs: changedIDs, freshDeliveryIDs: allowsFreshDeliveries ? deliveries : [],
                    generation: generation
                ) {
                    // Gmail answers, so an earlier problem is over.
                    self.isCatchingUp = true
                    self.lastSyncError = nil
                    self.lastSyncRequiresReauthentication = false
                }
            }
            state = outcome.state
            freshDeliveryIDs = outcome.freshDeliveryIDs
        } catch let error as GmailSyncError {
            switch error {
            // Too many changes for one pass would stop every later pass at the same place, so they also start over
            // from the newest mail.
            case .missingHistoryCursor, .fullSyncRequired, .historyPaginationLimitExceeded, .historyEventLimitExceeded:
                changedIDs = nil
                savedIDs = nil
                before = try await messageSummaries(ids: nil)
                try Task.checkCancellation()
                lock.withLock {
                    if connectionGeneration == generation { isCatchingUp = true }
                }
                let snapshot = try await reconciler.fullSyncWithCoverage()
                state = snapshot.state
                lock.withLock {
                    guard connectionGeneration == generation else { return }
                    completedFolders.removeAll()
                    listingReplays.removeAll()
                    completeSnapshot = snapshot.complete
                    listingGeneration = UUID()
                }
            default:
                throw error
            }
        }
        try Task.checkCancellation()
        try await publishChanges(
            since: before, changedIDs: changedIDs, freshDeliveryIDs: allowsFreshDeliveries ? freshDeliveryIDs : [],
            generation: generation
        ) {
            profile = GmailProfile(emailAddress: state.emailAddress, historyID: state.historyID)
            lastSyncError = nil
            lastSyncRequiresReauthentication = false
            lastSuccessfulSyncAt = Date()
            if cachedFolderRefreshTasks["__account__"] == nil {
                refreshedCachedFolders["__account__"] = lastSuccessfulSyncAt
            }
        }
        // The first sync after connecting checks them all.
        await settleStoredDrafts(changedIDs: savedIDs, isFirstSync: !allowsFreshDeliveries)
        guard allowsFreshDeliveries else { return }
        // A failed first sync never got to the sender addresses, and after a refused sign-in not to scheduled messages.
        if !lock.withLock({ sendAsProbeCompleted }) { await probeSendAsMetadata(generation: generation) }
        guard lock.withLock({ scheduledPollTask == nil }) else { return }
        do { try await prepareScheduledDelivery(generation: generation) }
        catch { recordSyncFailure(error, generation: generation) }
    }

    /// Tells the subscribers what a commit has changed. `update` runs together with the new label catalog.
    private func publishChanges(
        since before: [String: GmailMessageSummary], changedIDs: [String]?, freshDeliveryIDs: Set<String>,
        generation: UUID, update: () -> Void
    ) async throws {
        let after = try await messageSummaries(ids: changedIDs)
        let labels = try await store.labels(accountID: account.id)
        var events = Self.diff(before: before, after: after, labels: labels)
        // An update is routed to one folder only, so every list that the message left is told here.
        var left: [String: [String]] = [:]
        for (id, prior) in before {
            let folderIDs = after[id].map { Self.foldersLeft(from: prior.labelIDs, to: $0.labelIDs) }
                ?? Self.listingFolderIDs(prior.labelIDs)
            for folderID in folderIDs {
                left[folderID, default: []].append(id)
            }
        }
        for (folderID, ids) in left.sorted(by: { $0.key < $1.key }) {
            for chunk in ids.sorted().chunked(maxCount: 1000) {
                events.append(.messagesRemoved(folderID: folderID, messageIDs: chunk))
            }
        }
        let continuations = try lock.withLock {
            guard connectionGeneration == generation, !Task.isCancelled else { throw CancellationError() }
            for event in events {
                mutationRevisions.record(event)
            }
            if isConnected {
                freshDeliveryRegistry.record(freshDeliveryIDs)
            }
            labelCatalog = labels
            update()
            return Array(subscribers.values)
        }
        for event in events {
            for continuation in continuations {
                continuation.yield(event)
            }
        }
    }

    private func recordSyncFailure(_ error: Error, generation: UUID? = nil) {
        lock.withLock {
            if let generation, generation != connectionGeneration { return }
            let neutral = Self.providerNeutralError(error)
            lastSyncError = neutral.localizedDescription
            lastSyncRequiresReauthentication = Self.isReauthenticationError(neutral)
        }
    }

    private static func isReauthenticationError(_ error: Error) -> Bool {
        if case MailBackendError.authenticationRequired = error { return true }
        return false
    }

    private static func providerNeutralError(_ error: Error) -> Error {
        if let error = error as? GmailSyncError {
            if case .api(let apiError) = error {
                return providerNeutralError(apiError)
            }
            return error
        }
        if let connectorError = error as? GmailAccountConnectorError,
           connectorError == .missingToken {
            return MailBackendError.authenticationRequired
        }
        guard let error = error as? GmailAPIError else { return error }
        switch error {
        case .reauthenticationRequired, .missingAccessToken:
            return MailBackendError.authenticationRequired
        default:
            return error
        }
    }

    /// Per-message change markers for the refresh diff. Stores offering the
    /// summary scan answer from cheap columns; other stores keep the previous
    /// decode-based snapshot so the produced events stay identical.
    private func messageSummaries(ids: [String]?) async throws -> [String: GmailMessageSummary] {
        if let ids {
            guard !ids.isEmpty else { return [:] }
            if let reader = store as? any GmailStoreAcceleratedRead {
                return try await reader.messages(accountID: account.id, messageIDs: ids)
                    .mapValues(GmailMessageSummary.init(encoding:))
            }
            var summaries: [String: GmailMessageSummary] = [:]
            for id in ids {
                if let message = try await store.message(accountID: account.id, messageID: id) {
                    summaries[id] = GmailMessageSummary(encoding: message)
                }
            }
            return summaries
        }
        if let scanner = store as? any GmailMessageSummaryScanning {
            return try await Dictionary(uniqueKeysWithValues: scanner
                .messageSummaries(accountID: account.id).map { ($0.id, $0) })
        }
        return try await Dictionary(uniqueKeysWithValues: store.messages(accountID: account.id)
            .map { message -> (String, GmailMessageSummary) in
                (message.id, GmailMessageSummary(encoding: message))
            })
    }

    /// Emits the added and updated messages, at most 1,000 per event.
    private static func diff(before: [String: GmailMessageSummary], after: [String: GmailMessageSummary],
                             labels: [GmailLabel]) -> [MailEvent] {
        let added = after.keys.filter { before[$0] == nil }.sorted()
        let updated = after.keys.filter { id in
            guard let previous = before[id], let current = after[id] else { return false }
            return previous.contentHash != current.contentHash
        }.sorted()
        var events: [MailEvent] = []
        for (folderID, ids) in Self.groupedByFolder(added.map { ($0, after[$0]?.labelIDs ?? []) }, labels: labels) {
            events += ids.chunked(maxCount: 1000).map { .messagesAdded(folderID: folderID, messageIDs: $0) }
        }
        for (folderID, ids) in Self.groupedByFolder(updated.map { ($0, after[$0]?.labelIDs ?? []) }, labels: labels) {
            events += ids.chunked(maxCount: 1000).map { .messagesUpdated(folderID: folderID, messageIDs: $0) }
        }
        return events
    }

    /// Groups message IDs by their primary folder in deterministic order.
    private static func groupedByFolder(
        _ entries: [(id: String, labelIDs: [String])],
        labels: [GmailLabel]
    ) -> [(folderID: String, messageIDs: [String])] {
        var grouped: [String: [String]] = [:]
        for entry in entries {
            grouped[primaryFolderID(forLabelIDs: entry.labelIDs, labels: labels), default: []].append(entry.id)
        }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    private var mutationRevisions = CachedFolderMutationRevisions()

    /// Observes off-page updates without starting a live subscription.
    public func cachedMutationRevision(in folder: Folder) async -> UInt64? {
        lock.withLock { mutationRevisions.revision(for: folder.id) }
    }

    private func emit(_ event: MailEvent) {
        let continuations = lock.withLock {
            mutationRevisions.record(event)
            return Array(subscribers.values)
        }
        continuations.forEach { $0.yield(event) }
    }

    private func unsupported() -> MailBackendError { .notSupported(capabilities) }

    private func validateSource(_ sourceID: MailSourceID?) throws {
        guard let sourceID else { return }
        guard sourceID.accountID == account.id else { throw MailBackendError.notFound(id: sourceID.accountID) }
        guard sourceID.mailboxID == account.id else { throw MailBackendError.notFound(id: sourceID.mailboxID) }
    }

    private func mutationClient() throws -> any GmailAPIClientProtocol {
        guard let client else { throw unsupported() }
        try requireConnected()
        return client
    }

    /// Reads messages that must all exist.
    private func canonicalMessages(_ messageIDs: [String]) async throws -> [String: GmailMessage] {
        let messages = try await knownMessages(messageIDs)
        if let missing = messageIDs.first(where: { messages[$0] == nil }) { throw MailBackendError.notFound(id: missing) }
        return messages
    }

    /// Reads messages from the store, and those found only by a search in Gmail from there. The result lacks messages
    /// that Gmail no longer has. Without a network, the search result itself has to do.
    private func knownMessages(_ messageIDs: [String]) async throws -> [String: GmailMessage] {
        var messages = try await cachedMessages(ids: messageIDs)
        let missing = messageIDs.filter { messages[$0] == nil }
        guard !missing.isEmpty, lock.withLock({ isConnected }) else { return messages }
        do {
            try await messages.merge(listingMetadata(missing)) { $1 }
        } catch {
            let found = lock.withLock { missing.compactMap { searchMetadataCache[$0] } }
            guard found.count == missing.count else { throw error }
            messages.merge(found.map { ($0.id, $0) }) { $1 }
        }
        return messages
    }

    private func applyLabelMutation(messageIDs: [String], add: [String], remove: [String]) async throws {
        var unsure: [String] = []
        try await changeLabels(of: messageIDs, add: add, remove: remove, leavesTrash: false, unsure: &unsure)
    }

    /// Changes labels with one request per 1,000 messages, and stores what Gmail confirmed after each. The labels are
    /// worked out here instead of fetched again, and the next history sync corrects them if Gmail disagrees.
    /// - Parameters:
    ///   - leavesTrash: Takes messages out of Trash first, which Gmail does only one message at a time.
    ///   - unsure: Gets the messages that Gmail may have changed without confirming it.
    private func changeLabels(
        of messageIDs: [String], add: [String], remove: [String], leavesTrash: Bool, unsure: inout [String]
    ) async throws {
        let client = try mutationClient()
        guard !messageIDs.isEmpty else { return }
        try await requireServerMessages(messageIDs)
        var completed = Set<String>()
        var left: [String: [String]] = [:]
        defer { announceLeft(left) }
        do {
            for chunk in messageIDs.chunked(maxCount: 1000) {
                let before = try await knownMessages(chunk)
                var current = before
                var failure: (any Error)? = chunk.first { current[$0] == nil }.map { MailBackendError.notFound(id: $0) }
                var ready = chunk
                var restored: [String: GmailMessage] = [:]
                if leavesTrash {
                    let trashed = chunk.filter { current[$0]?.labelIDs.contains("TRASH") == true }
                    let outcome = await Self.sendForEach(trashed) { try await client.untrashMessage(id: $0) }
                    failure = failure ?? outcome.failure
                    for (id, response) in outcome.responses {
                        guard let local = current[id] else { continue }
                        // Without labels in the answer, only Trash is known to be gone.
                        let labels = response.labelIDs.isEmpty ? local.labelIDs : confirmedLabels(in: response, of: local)
                        restored[id] = Self.message(local, labels: labels.filter { $0 != "TRASH" })
                    }
                    unsure += outcome.unsure + outcome.responses.keys
                    ready = chunk.filter { id in
                        restored[id] != nil || current[id]?.labelIDs.contains("TRASH") == false
                    }
                    current.merge(restored) { $1 }
                }
                let outcome = await modifyLabels(of: ready, add: add, remove: remove, client: client)
                if outcome.failure != nil { unsure += ready }
                failure = outcome.failure ?? failure
                // One delta per chunk keeps the whole local rewrite in a single
                // store transaction instead of one transaction per message.
                var updated = restored
                for id in outcome.confirmed {
                    guard let message = current[id] else { continue }
                    let labels = Set(message.labelIDs).subtracting(remove).union(add)
                    updated[id] = Self.message(message, labels: labels.sorted())
                }
                if !updated.isEmpty {
                    try await applyStoreDelta(
                        GmailStoreDelta(accountID: account.id, upsertedMessages: chunk.compactMap { updated[$0] }),
                        adjustsServerLabelCounts: true
                    )
                }
                for id in chunk {
                    guard let old = before[id]?.labelIDs, let new = updated[id]?.labelIDs else { continue }
                    // A message that loses its star stays in an open list of starred mail, so a slip can be taken back.
                    for folderID in Self.foldersLeft(from: old, to: new)
                        where folderID != "STARRED" || GmailLabelVisibility.isHidden(new) {
                        left[folderID, default: []].append(id)
                    }
                }
                completed.formUnion(outcome.confirmed.filter { current[$0] != nil })
                if let failure { throw failure }
            }
        } catch {
            throw Self.partialFailure(error, completed: completed, of: messageIDs)
        }
    }

    /// Changes up to 1,000 messages in one request. When Gmail refuses the request as a whole, each message gets its
    /// own, so that one of them does not hold back those before it.
    private func modifyLabels(
        of messageIDs: [String], add: [String], remove: [String], client: any GmailAPIClientProtocol
    ) async -> (confirmed: [String], failure: (any Error)?) {
        guard !messageIDs.isEmpty else { return ([], nil) }
        do {
            try await client.batchModifyMessageLabels(messageIDs: messageIDs, addLabelIDs: add, removeLabelIDs: remove)
            return (messageIDs, nil)
        } catch GmailAPIError.invalidRequest, GmailAPIError.httpFailure(statusCode: 400) {
            var confirmed: [String] = []
            for id in messageIDs {
                do { _ = try await client.modifyMessageLabels(id: id, addLabelIDs: add, removeLabelIDs: remove) }
                catch { return (confirmed, error) }
                confirmed.append(id)
            }
            return (confirmed, nil)
        } catch {
            return ([], error)
        }
    }

    /// Fetches messages again, 25 per request, and stores those that arrived also when others fail.
    private func refreshStoredMessages(_ messageIDs: [String]) async throws {
        guard let client else { throw unsupported() }
        let fetched = try await client.getMessages(
            ids: messageIDs,
            format: .metadata,
            metadataHeaders: GmailAPIClient.requiredMetadataHeaders,
            maxConcurrentRequests: 4
        )
        let upserted = try messageIDs.compactMap { try? fetched[$0]?.get() }
        if !upserted.isEmpty {
            try await applyStoreDelta(
                GmailStoreDelta(accountID: account.id, upsertedMessages: upserted),
                adjustsServerLabelCounts: true
            )
        }
        for id in messageIDs {
            guard let result = fetched[id] else { throw GmailAPIError.malformedResponse }
            _ = try result.get()
        }
    }

    private func resolveLabelID(_ value: String) throws -> String {
        let labels = lock.withLock { labelCatalog }
        // Live menus send full display names, which may themselves look like provider IDs.
        if let exact = labels.first(where: { $0.name == value }) ?? labels.first(where: { $0.id == value }) {
            return exact.id
        }
        let matches = labels.filter { $0.name.split(separator: "/").last == Substring(value) }
        guard matches.count == 1, let label = matches.first else { throw MailBackendError.notFound(id: value) }
        return label.id
    }

    private func label(id: String) throws -> GmailLabel {
        guard let label = lock.withLock({ labelCatalog.first(where: { $0.id == id }) }) else {
            throw MailBackendError.notFound(id: id)
        }
        return label
    }

    private func updateLabelCatalog(_ label: GmailLabel) {
        lock.withLock {
            if let index = labelCatalog.firstIndex(where: { $0.id == label.id }) {
                labelCatalog[index] = label
            } else {
                labelCatalog.append(label)
            }
        }
    }

    private func cachedAttachmentBytes(_ attachment: Attachment) async throws -> Data? {
        // Older builds could cache an empty placeholder for a nonempty remote file.
        guard let cached = try await readCache?.cachedAttachment(accountID: account.id, attachmentID: attachment.id),
              !cached.isEmpty, attachment.sizeBytes == 0 || attachment.sizeBytes == cached.count else { return nil }
        return cached
    }

    private static func inlineAttachmentData(_ part: GmailMessagePart) -> Data? {
        guard let body = part.body, let encoded = body.data else { return nil }
        // Gmail can send an empty data field alongside an external attachmentId.
        if encoded.isEmpty, body.attachmentID?.isEmpty == false { return nil }
        return decodeBase64URL(encoded)
    }

    private func downloadAttachment(messageID: String, attachmentID: String, attachment: Attachment) async throws -> Data {
        if let cached = try await cachedAttachmentBytes(attachment) { return cached }
        if let message = try await store.message(accountID: account.id, messageID: messageID),
           let part = Self.part(in: message.payload, id: attachmentID),
           let data = Self.inlineAttachmentData(part) {
            try await readCache?.storeAttachment(data, accountID: account.id, attachmentID: attachment.id)
            return data
        }
        let response = try await transport.getAttachment(messageID: messageID, attachmentID: attachmentID)
        guard let encoded = response.data, let data = Self.decodeBase64URL(encoded),
              response.size == nil || response.size == data.count,
              attachment.sizeBytes == 0 || attachment.sizeBytes == data.count else {
            throw GmailAPIError.malformedResponse
        }
        try await readCache?.storeAttachment(data, accountID: account.id, attachmentID: attachment.id)
        return data
    }

    /// Gmail state labels that are not mailboxes: inbox categories surface as
    /// the category bar, and UNREAD/CHAT as flags, so none get a sidebar row.
    static func isHiddenStateLabel(_ id: String) -> Bool {
        let upper = id.uppercased()
        return upper.hasPrefix("CATEGORY_") || upper == "UNREAD" || upper == "CHAT"
    }

    private func adjustLabelCatalogCounts(
        for delta: GmailStoreDelta,
        previousLabelsByMessageID: [String: Set<String>]
    ) {
        var unreadDeltas: [String: Int] = [:]
        var totalDeltas: [String: Int] = [:]
        for message in delta.upsertedMessages {
            // Only adjust server totals for messages whose pre-mutation label
            // set was already known locally; never treat a newly cached older
            // server message as a newly delivered message.
            guard let previousLabels = previousLabelsByMessageID[message.id] else { continue }
            let wasUnread = previousLabels.contains("UNREAD")
            let isUnread = message.labelIDs.contains("UNREAD")
            let oldLabels = GmailLabelVisibility.listedLabelIDs(previousLabels)
            let newLabels = GmailLabelVisibility.listedLabelIDs(message.labelIDs)
            for labelID in oldLabels.union(newLabels) where labelID != "UNREAD" {
                let hadLabel = oldLabels.contains(labelID)
                let hasLabel = newLabels.contains(labelID)
                if hadLabel != hasLabel {
                    totalDeltas[labelID, default: 0] += hasLabel ? 1 : -1
                }
                let oldUnreadContribution = (hadLabel && wasUnread) ? 1 : 0
                let newUnreadContribution = (hasLabel && isUnread) ? 1 : 0
                if oldUnreadContribution != newUnreadContribution {
                    unreadDeltas[labelID, default: 0] += newUnreadContribution - oldUnreadContribution
                }
            }
        }
        for removedID in delta.removedMessageIDs {
            guard let oldLabels = previousLabelsByMessageID[removedID] else { continue }
            let wasUnread = oldLabels.contains("UNREAD")
            for labelID in GmailLabelVisibility.listedLabelIDs(oldLabels) where labelID != "UNREAD" {
                totalDeltas[labelID, default: 0] -= 1
                if wasUnread {
                    unreadDeltas[labelID, default: 0] -= 1
                }
            }
        }
        guard !unreadDeltas.isEmpty || !totalDeltas.isEmpty else { return }
        lock.withLock {
            labelCatalog = labelCatalog.map { label in
                let unreadDelta = unreadDeltas[label.id] ?? 0
                let totalDelta = totalDeltas[label.id] ?? 0
                guard unreadDelta != 0 || totalDelta != 0 else { return label }
                let updatedUnread = label.messagesUnread.map { max(0, $0 + unreadDelta) }
                let updatedTotal = label.messagesTotal.map { max(0, $0 + totalDelta) }
                return GmailLabel(
                    id: label.id,
                    name: label.name,
                    type: label.type,
                    labelListVisibility: label.labelListVisibility,
                    messageListVisibility: label.messageListVisibility,
                    color: label.color,
                    messagesTotal: updatedTotal,
                    messagesUnread: updatedUnread,
                    threadsTotal: label.threadsTotal,
                    threadsUnread: label.threadsUnread
                )
            }
        }
    }

    private static func folders(
        from labels: [GmailLabel],
        localCounts: [String: GmailLabelCount] = [:]
    ) -> [Folder] {
        let visibleLabels = labels.filter { !isHiddenStateLabel($0.id) }
        let labelIDByName = Dictionary(
            visibleLabels.map { ($0.name, $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        var folders = visibleLabels.map { label in
            let parentMatch = parentMatch(for: label, labelIDByName: labelIDByName)
            let displayName: String
            if let matchedPrefix = parentMatch?.name {
                let prefixWithSlash = matchedPrefix + "/"
                if label.name.hasPrefix(prefixWithSlash), label.name.count > prefixWithSlash.count {
                    displayName = String(label.name.dropFirst(prefixWithSlash.count))
                } else {
                    displayName = label.name
                }
            } else {
                displayName = label.name
            }
            let localCount = localCounts[label.id]
            return Folder(
                id: label.id,
                name: displayName,
                role: role(for: label),
                parentID: parentMatch?.id,
                unreadCount: label.messagesUnread ?? localCount?.unread ?? 0,
                totalCount: label.messagesTotal ?? localCount?.total ?? 0
            )
        }
        // Gmail's labels.list never returns ALL_MAIL, yet archiving removes INBOX
        // and keeps mail in All Mail. Expose the synthetic All Mail destination so
        // capability-driven archive and All Mail browsing work on every Gmail account.
        if !folders.contains(where: { $0.role == .allMail || $0.id.uppercased() == "ALL_MAIL" }) {
            folders.append(Folder(
                id: "ALL_MAIL",
                name: "All Mail",
                role: .allMail,
                parentID: nil,
                unreadCount: localCounts["ALL_MAIL"]?.unread ?? 0,
                totalCount: localCounts["ALL_MAIL"]?.total ?? 0
            ))
        }
        return folders
    }

    public func serverSearchSyntax(for sourceID: MailSourceID) async throws -> ServerSearchSyntaxDescription? {
        try validateSource(sourceID)
        return ServerSearchSyntaxDescription(
            identifier: "gmail-q",
            displayName: String(localized: "Gmail Search Words", bundle: .module),
            examples: [
                ServerSearchSyntaxExample(
                    query: "from:",
                    explanation: String(localized: "Mail from someone", bundle: .module)
                ),
                ServerSearchSyntaxExample(
                    query: "label:",
                    explanation: String(localized: "Mail with a label", bundle: .module)
                ),
                ServerSearchSyntaxExample(
                    query: "has:attachment",
                    explanation: String(localized: "Mail with attachments", bundle: .module)
                ),
                ServerSearchSyntaxExample(
                    query: "is:unread",
                    explanation: String(localized: "Unread mail", bundle: .module)
                )
            ],
            documentationURL: URL(string: "https://support.google.com/mail/answer/7190")
        )
    }

    private static func providerLabel(from label: GmailLabel, labels: [GmailLabel]) -> ProviderLabel {
        let knownSystemIDs: Set<String> = [
            "INBOX", "SPAM", "TRASH", "SENT", "DRAFT", "STARRED", "IMPORTANT", "ALL_MAIL", "SNOOZED", "UNREAD"
        ]
        let kind: ProviderLabelKind = label.type == "user" || !knownSystemIDs.contains(label.id) ? .user : .system
        let visibility = ProviderLabelVisibility(
            sidebar: providerListVisibility(label.labelListVisibility),
            messageList: providerMessageVisibility(label.messageListVisibility)
        )
        let color = label.color.map {
            ProviderLabelColor(foregroundHex: $0.textColor, backgroundHex: $0.backgroundColor)
        }
        let counts = ProviderLabelCounts(
            messagesTotal: label.messagesTotal,
            messagesUnread: label.messagesUnread,
            threadsTotal: label.threadsTotal,
            threadsUnread: label.threadsUnread
        )
        let parentID: String? = label.name.lastIndex(of: "/").flatMap { slash in
            let parentName = String(label.name[..<slash])
            return labels.first { $0.name == parentName }?.id
        }
        return ProviderLabel(
            id: label.id,
            name: label.name,
            parentID: parentID,
            kind: kind,
            visibility: visibility,
            color: color,
            counts: counts,
            allowedOperations: kind == .user
                ? [.rename, .delete, .setVisibility, .setColor, .applyToMessages, .removeFromMessages]
                : nil
        )
    }

    private static func providerListVisibility(_ value: String?) -> ProviderLabelListVisibility {
        switch value {
        case "labelHide": return .hidden
        case "labelShowIfUnread": return .shownIfUnread
        default: return .shown
        }
    }

    private static func providerMessageVisibility(_ value: String?) -> ProviderLabelMessageVisibility {
        value == "hide" ? .hidden : .shown
    }

    private static func gmailListVisibility(_ visibility: ProviderLabelVisibility) -> String {
        switch visibility.sidebar {
        case .shown: return "labelShow"
        case .shownIfUnread: return "labelShowIfUnread"
        case .hidden: return "labelHide"
        }
    }

    private static func gmailMessageVisibility(_ visibility: ProviderLabelVisibility) -> String {
        visibility.messageList == .hidden ? "hide" : "show"
    }

    private static func fullLabelName(name: String, parentID: String?, labels: [GmailLabel]) -> String {
        guard let parentID, let parent = labels.first(where: { $0.id == parentID }), !parent.name.isEmpty else {
            return name
        }
        return "\(parent.name)/\(name)"
    }

    private static func message(_ message: GmailMessage, labels: [String]) -> GmailMessage {
        GmailMessage(
            id: message.id,
            threadID: message.threadID,
            labelIDs: labels,
            snippet: message.snippet,
            historyID: message.historyID,
            internalDate: message.internalDate,
            sizeEstimate: message.sizeEstimate,
            payload: message.payload,
            raw: message.raw
        )
    }

    private static func role(for label: GmailLabel) -> FolderRole {
        switch label.id.uppercased() {
        case "INBOX": return .inbox
        case "SENT": return .sent
        case "DRAFT": return .drafts
        case "TRASH": return .trash
        case "SPAM": return .spam
        case "ALL_MAIL": return .allMail
        case "STARRED": return .starred
        case "SNOOZED": return .snoozed
        default: return .custom
        }
    }

    private static func parentMatch(
        for label: GmailLabel,
        labelIDByName: [String: String]
    ) -> (id: String, name: String)? {
        var candidate = label.name
        while let slash = candidate.lastIndex(of: "/") {
            let parentName = String(candidate[..<slash])
            if let parentID = labelIDByName[parentName], parentID != label.id {
                return (parentID, parentName)
            }
            candidate = parentName
        }
        return nil
    }

    // Gmail label order is not folder provenance. Keep a selected membership when
    // still present; otherwise choose a deterministic folder, never a state label.
    private static func conversationFolderID(for message: GmailMessage, preferred: String,
                                             labels: [GmailLabel]) -> String {
        let memberships = Set(message.labelIDs)
        if memberships.contains(preferred) { return preferred }
        if preferred == "ALL_MAIL", memberships.isDisjoint(with: ["TRASH", "SPAM"]) { return preferred }
        for folder in ["TRASH", "SPAM", "INBOX", "SENT", "DRAFT"] where memberships.contains(folder) {
            return folder
        }
        let stateLabels: Set<String> = ["UNREAD", "STARRED", "IMPORTANT", "CHAT", "ALL_MAIL"]
        return labels.filter {
            memberships.contains($0.id) && !stateLabels.contains($0.id) &&
                !$0.id.hasPrefix("CATEGORY_") && ($0.type == nil || $0.type == "user")
        }.map(\.id).sorted().first ?? "ALL_MAIL"
    }

    private static func primaryFolderID(for message: GmailMessage, labels: [GmailLabel]) -> String {
        primaryFolderID(forLabelIDs: message.labelIDs, labels: labels)
    }

    /// Resolves deterministic folder provenance matching `conversationFolderID` so state
    /// labels like `IMPORTANT` or `STARRED` never shadow `INBOX`, `SENT`, or user folders.
    private static func primaryFolderID(forLabelIDs labelIDs: [String], labels: [GmailLabel]) -> String {
        let memberships = Set(labelIDs)
        for folder in ["TRASH", "SPAM", "INBOX", "SENT", "DRAFT"] where memberships.contains(folder) {
            return folder
        }
        let stateLabels: Set<String> = ["UNREAD", "STARRED", "IMPORTANT", "CHAT", "ALL_MAIL"]
        return labels.filter {
            memberships.contains($0.id) && !stateLabels.contains($0.id) &&
                !$0.id.hasPrefix("CATEGORY_") && ($0.type == nil || $0.type == "user")
        }.map(\.id).sorted().first ?? "ALL_MAIL"
    }

    private static func labelNameMap(from labels: [GmailLabel]) -> [String: String] {
        var map: [String: String] = [:]
        map.reserveCapacity(labels.count)
        for label in labels {
            map[label.id] = label.name
        }
        return map
    }

    private static func copyHeader(_ header: MessageHeader, folderID: Folder.ID) -> MessageHeader {
        MessageHeader(
            id: header.id,
            threadID: header.threadID,
            folderID: folderID,
            from: header.from,
            replyTo: header.replyTo,
            to: header.to,
            cc: header.cc,
            bcc: header.bcc,
            subject: header.subject,
            snippet: header.snippet,
            date: header.date,
            isRead: header.isRead,
            isFlagged: header.isFlagged,
            isAnswered: header.isAnswered,
            hasAttachments: header.hasAttachments,
            messageID: header.messageID,
            inReplyTo: header.inReplyTo,
            references: header.references,
            labels: header.labels
        )
    }

    /// Builds a conversation member from a Gmail message for both the cached
    /// and remote paths: resolves folder provenance, maps the metadata
    /// payload to a header, and carries References — nil when the payload was
    /// never fetched, empty when the message has none.
    private static func conversationMember(
        for message: GmailMessage,
        sourceID: MailSourceID,
        preferredFolderID: Folder.ID,
        labels: [GmailLabel]
    ) -> ConversationMember {
        let folderID = conversationFolderID(for: message, preferred: preferredFolderID, labels: labels)
        let fields = headerMap(message.payload?.headers ?? [])
        let references: [String]? = message.payload == nil ? nil : fields["references"].map { [$0] } ?? []
        return ConversationMember(
            sourceID: sourceID,
            header: header(from: message, folderID: folderID, labels: labels),
            references: references
        )
    }

    private static func header(from message: GmailMessage, folderID: String, labels: [GmailLabel]) -> MessageHeader {
        header(from: message, folderID: folderID, labelNameByID: labelNameMap(from: labels))
    }

    private static func header(
        from message: GmailMessage,
        folderID: String,
        labelNameByID: [String: String]
    ) -> MessageHeader {
        let headers = Self.headerMap(message.payload?.headers ?? [])
        let from = correspondents(headers["from"] ?? "").first ?? Correspondent(email: "unknown@example.invalid")
        let date = parseDate(headers["date"], internalDate: message.internalDate)
        let labelNames = message.labelIDs.map { id in
            switch id.uppercased() {
            case "INBOX": return "\\Inbox"
            case "SENT": return "\\Sent"
            case "DRAFT": return "\\Draft"
            case "TRASH": return "\\Trash"
            case "SPAM": return "\\Junk"
            case "STARRED": return "\\Starred"
            case "IMPORTANT": return "\\Important"
            case let other where isHiddenStateLabel(other): return "\\" + other
            default: return labelNameByID[id] ?? id
            }
        }
        return MessageHeader(
            id: message.id,
            threadID: message.threadID ?? message.id,
            folderID: folderID,
            from: from,
            replyTo: correspondents(headers["reply-to"] ?? ""),
            to: correspondents(headers["to"] ?? ""),
            cc: correspondents(headers["cc"] ?? ""),
            bcc: correspondents(headers["bcc"] ?? ""),
            subject: headers["subject"] ?? "",
            snippet: HTMLTextStripper.unescapingEntities(message.snippet ?? ""),
            date: date,
            internalDate: message.internalDate.flatMap(Double.init).flatMap {
                $0.isFinite ? Date(timeIntervalSince1970: $0 / 1000) : nil
            },
            isRead: !message.labelIDs.contains("UNREAD"),
            isFlagged: message.labelIDs.contains("STARRED"),
            isAnswered: message.labelIDs.contains("ANSWERED"),
            hasAttachments: hasAttachments(message.payload),
            messageID: headers["message-id"],
            inReplyTo: headers["in-reply-to"],
            references: message.payload == nil ? nil : headers["references"].map { [$0] } ?? [],
            labels: labelNames
        )
    }

    /// The reader also lists the files inside an attached message. In a draft they belong to the attached message alone.
    private static func body(from message: GmailMessage, isDraft: Bool = false) -> MessageBody {
        guard let payload = message.payload else {
            return MessageBody(messageID: message.id)
        }
        var plain: String?
        var html: String?
        var attachments: [Attachment] = []
        collectParts(
            payload, messageID: message.id, plain: &plain, html: &html, attachments: &attachments, opensMessages: !isDraft
        )
        if !isDraft, plain == nil, html == nil {
            // A message without text of its own shows the text of what comes with it, when Gmail sent that along.
            var listed: [Attachment] = []
            collectParts(payload, messageID: message.id, plain: &plain, html: &html, attachments: &listed, readsFiles: true)
        }
        let headers = headerMap(payload.headers)
        let parsedUnsubscribe = ListUnsubscribeOptions.parse(
            listUnsubscribe: headers["list-unsubscribe"],
            listUnsubscribePost: headers["list-unsubscribe-post"]
        )
        let isBulk = ListUnsubscribeOptions.isBulkPrecedence(
            precedence: headers["precedence"],
            autoSubmitted: headers["auto-submitted"]
        )
        return MessageBody(
            messageID: message.id,
            html: html,
            plainText: plain,
            attachments: attachments,
            listUnsubscribe: parsedUnsubscribe.methods.isEmpty ? nil : parsedUnsubscribe,
            isBulkPrecedence: isBulk,
            readReceiptRequest: headers["disposition-notification-to"].map(ReadReceiptRequest.init),
            authenticationResults: headers["authentication-results"]
        )
    }

    private static func collectParts(
        _ part: GmailMessagePart,
        messageID: String,
        plain: inout String?,
        html: inout String?,
        attachments: inout [Attachment],
        path: String = "mime:0",
        inRelatedContainer: Bool = false,
        inFile: Bool = false,
        opensMessages: Bool = true,
        readsFiles: Bool = false
    ) {
        let mimeType = part.mimeType?.lowercased() ?? ""
        let childInRelated = inRelatedContainer || mimeType == "multipart/related"
        // The text in a file or an attached message is not the text of this message.
        let isFile = inFile || part.isAttachedMessage || part.attachmentFilename != nil
        let children = part.isAttachedMessage && !opensMessages ? [] : part.parts
        for (index, child) in children.enumerated() {
            collectParts(
                child,
                messageID: messageID,
                plain: &plain,
                html: &html,
                attachments: &attachments,
                path: "\(path).\(index)",
                inRelatedContainer: childInRelated,
                inFile: isFile,
                opensMessages: opensMessages,
                readsFiles: readsFiles
            )
        }
        if isFile, !readsFiles {
            // Listed below.
        } else if mimeType == "text/plain", let data = part.body?.data.flatMap(decodeBase64URL),
                  !data.isEmpty || plain == nil {
            plain = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        } else if mimeType == "text/html", let data = part.body?.data.flatMap(decodeBase64URL),
                  !data.isEmpty || html == nil {
            html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        }
        if let filename = part.resolvedAttachmentFilename, let key = part.attachmentKey(at: path) {
            let headers = headerMap(part.headers)
            let normalizedContentID = part.normalizedContentID
            let disposition = headers["content-disposition"]?.components(separatedBy: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let providerAttachmentID = part.body?.attachmentID.flatMap { $0.isEmpty ? nil : $0 } ?? key
            let isRelatedImage = inRelatedContainer && mimeType.hasPrefix("image/") && normalizedContentID != nil
            attachments.append(Attachment(
                id: "gmail-attachment:\(messageID):\(key)",
                name: filename,
                mimeType: part.mimeType ?? "application/octet-stream",
                sizeBytes: part.body?.size ?? 0,
                isInline: isRelatedImage || (disposition.map { $0 == "inline" } ?? (normalizedContentID != nil)),
                contentID: normalizedContentID,
                resource: "\(messageID)|\(providerAttachmentID)"
            ))
        }
    }

    private static func hasAttachments(_ part: GmailMessagePart?) -> Bool {
        guard let part else { return false }
        return part.attachmentFilename != nil || part.parts.contains(where: hasAttachments)
    }

    private static func part(in root: GmailMessagePart?, id: String, path: String = "mime:0") -> GmailMessagePart? {
        guard let root, !id.isEmpty else { return nil }
        if root.partID == id || root.body?.attachmentID == id || root.attachmentKey(at: path) == id { return root }
        for (index, child) in root.parts.enumerated() {
            if let match = Self.part(in: child, id: id, path: "\(path).\(index)") { return match }
        }
        return nil
    }

    static func correspondents(_ value: String) -> [Correspondent] {
        splitAddressList(value).compactMap { token in
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let start = trimmed.lastIndex(of: "<"), let end = trimmed.lastIndex(of: ">"), start < end {
                let email = String(trimmed[trimmed.index(after: start) ..< end]).trimmingCharacters(in: .whitespaces)
                let rawName = String(trimmed[..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
                return Correspondent(name: rawName.isEmpty ? nil : rawName, email: email)
            }
            return Correspondent(email: trimmed)
        }
    }

    private static func splitAddressList(_ value: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var escaping = false
        for char in value {
            if escaping {
                current.append(char)
                escaping = false
                continue
            }
            if char == "\\", inQuotes {
                current.append(char)
                escaping = true
                continue
            }
            if char == "\"" {
                inQuotes.toggle()
                current.append(char)
                continue
            }
            if char == ",", !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts
    }

    private static func parseDate(_ value: String?, internalDate: String?) -> Date {
        GmailMessageDateOrdering.parseDate(value, internalDate: internalDate)
    }

    private static func headerMap(_ headers: [GmailMessageHeader]) -> [String: String] {
        headers.reduce(into: [String: String]()) { result, header in
            let key = header.name.lowercased()
            if result[key] == nil { result[key] = header.value }
        }
    }

    private static func gmailOperatorValue(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: \.isWhitespace),
              !(trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2)
        else { return trimmed }
        let escaped = trimmed.replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Whole seconds since 1970, also for the open ends that callers write as `distantPast` and `distantFuture`.
    private static func epochSeconds(_ date: Date) -> Int {
        Int(min(max(date.timeIntervalSince1970.rounded(.down), 1), 253_402_300_799))
    }

    private struct SearchScope {
        let labelID: String?
        let query: String
        let includeSpamTrash: Bool

        func includes(_ labels: some Collection<String>, folderID: String?) -> Bool {
            if !includeSpamTrash || folderID == "ALL_MAIL" {
                guard !labels.contains("SPAM"), !labels.contains("TRASH") else { return false }
            }
            guard let folderID, folderID != "ALL_MAIL" else { return true }
            return labels.contains(folderID)
        }
    }

    private static func searchScope(for query: SearchQuery) -> SearchScope {
        var terms = [String]()
        if !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { terms.append(query.text) }
        if let from = query.from, !from.isEmpty { terms.append("from:\(gmailOperatorValue(from))") }
        if let to = query.to, !to.isEmpty { terms.append("to:\(gmailOperatorValue(to))") }
        if let subject = query.subject, !subject.isEmpty { terms.append("subject:\(gmailOperatorValue(subject))") }
        if let value = query.hasAttachments { terms.append(value ? "has:attachment" : "-has:attachment") }
        if let value = query.isUnread { terms.append(value ? "is:unread" : "is:read") }
        if let value = query.isFlagged { terms.append(value ? "is:starred" : "-is:starred") }
        if let range = query.dateRange {
            // Gmail reads a date as midnight in its own time zone, which leaves out the last day. Seconds are exact, and
            // both limits are exclusive.
            terms.append("after:\(epochSeconds(range.lowerBound) - 1)")
            terms.append("before:\(epochSeconds(range.upperBound) + 1)")
        }

        var labelID: String?
        if let folderID = query.folderID, !folderID.isEmpty {
            switch folderID {
            case "INBOX": terms.append("in:inbox")
            case "SPAM": terms.append("in:spam")
            case "TRASH": terms.append("in:trash")
            case "ALL_MAIL": terms.append(contentsOf: ["-in:spam", "-in:trash"])
            case "SENT": terms.append("in:sent")
            case "DRAFT": terms.append("in:drafts")
            case "STARRED": terms.append("is:starred")
            case "IMPORTANT": terms.append("is:important")
            default: labelID = folderID
            }
        }
        let joined = terms.joined(separator: " ")
        let includeSpamTrash = query.folderID == "SPAM"
            || query.folderID == "TRASH"
            || Self.containsUnquotedSpamOrTrashOperator(in: joined)
        return SearchScope(labelID: labelID, query: joined, includeSpamTrash: includeSpamTrash)
    }

    private static func hasBodyContent(_ body: MessageBody) -> Bool {
        body.plainText != nil || body.html != nil || !body.attachments.isEmpty
    }

    private static func decodeBase64URL(_ value: String) -> Data? {
        var normalized = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        normalized += String(repeating: "=", count: (4 - normalized.count % 4) % 4)
        return Data(base64Encoded: normalized)
    }
}

extension Array {
    func chunked(maxCount: Int) -> [[Element]] {
        guard maxCount > 0 else { return [self] }
        var chunks: [[Element]] = []
        var index = startIndex
        while index < endIndex {
            let end = self.index(index, offsetBy: Swift.min(maxCount, distance(from: index, to: endIndex)))
            chunks.append(Array(self[index ..< end]))
            index = end
        }
        return chunks
    }
}

/// A queued move that was taken back before all of it reached Gmail.
private struct GmailWithdrawnMove {
    /// The messages Gmail had not confirmed.
    let waiting: Set<String>
    /// The messages Gmail can have moved without Brev hearing about it.
    let unsure: Set<String>
}

// Keeps provider-batch progress across explicit Undo retries.
private actor GmailMoveUndoProgress {
    private var restoredIDs: Set<String> = []
    private var isRestoring = false
    /// What Gmail had confirmed when the rest of the move was withdrawn.
    private var confirmedIDs: [String]?

    /// When part of the move still waited for a network and could be withdrawn, only the other messages were moved.
    /// - Returns: The messages that had been moved.
    func restore(
        _ messageIDs: [String], withdraw: @Sendable () async throws -> GmailWithdrawnMove?,
        operation: @Sendable (String) async throws -> Void
    ) async throws -> [String] {
        guard !isRestoring else { throw GmailAPIError.invalidRequest }
        isRestoring = true
        defer { isRestoring = false }
        if confirmedIDs == nil, let withdrawn = try await withdraw() {
            confirmedIDs = messageIDs.filter { !withdrawn.waiting.contains($0) }
            for id in messageIDs where withdrawn.waiting.contains(id) && withdrawn.unsure.contains(id) {
                do { try await operation(id) }
                catch let error as GmailAPIError where error.isRetryable { break } // Still offline.
                catch { continue }
            }
        }
        let moved = confirmedIDs ?? messageIDs
        for id in moved where !restoredIDs.contains(id) {
            try Task.checkCancellation()
            try await operation(id)
            restoredIDs.insert(id)
        }
        return moved
    }
}

// MARK: - ADR-0088 scoped Gmail sign-in trust

extension GmailAPIBackend: LocalDraftAttachmentProviding {
    /// Reads complete payloads owned by the canonical staged Draft, without network.
    public func localDraftAttachments(for draft: Draft) async throws -> [MIMEMessageAttachment] {
        guard let staged = try await draftStaging.stagedDraft(accountID: account.id, draftID: draft.id),
              staged.draft.hasSameContent(as: draft) else {
            throw MailBackendError.notFound(id: draft.id)
        }
        return try await stagedFiles(of: staged)
    }

    /// Rejects a foreign source before reading the account's staging store.
    public func localDraftAttachments(for draft: Draft, sourceID: MailSourceID) async throws -> [MIMEMessageAttachment] {
        try validateSource(sourceID)
        return try await localDraftAttachments(for: draft)
    }
}

extension GmailAPIBackend: DraftIdentityResolving {
    /// Gmail headers carry the message ID, while saves need the draft ID. Message
    /// IDs change on every save, so this asks Gmail rather than relying on the known ones.
    /// Searches at most 1,000 drafts; beyond that the Draft is treated as not found.
    ///
    /// The draft with the returned ID is then the version of that row, stored here with its files.
    public func remoteDraftID(forMessageID messageID: String, sourceID: MailSourceID?) async throws -> String? {
        try validateSource(sourceID)
        var pageToken: String?
        for _ in 0 ..< 10 {
            let page = try await transport.listDrafts(maxResults: 100, pageToken: pageToken)
            if let draft = page.drafts.first(where: { $0.message?.id == messageID }) {
                try await prepareToOpen(draft.id, version: messageID)
                return draft.id
            }
            guard let next = page.nextPageToken else { return nil }
            pageToken = next
        }
        return nil
    }

    private func prepareToOpen(_ id: String, version messageID: String) async throws {
        let message: GmailMessage?
        let stored = try await draftStaging.stagedDraft(accountID: account.id, draftID: id)
        if let stored {
            guard stored.messageID != messageID else { return }
            let version = try await serverVersion(of: stored)
            guard case .changed(let changed) = version else {
                guard case .known = version else { return }
                // Remember the version, so Drafts keeps one row when a later edit fails.
                _ = try? await draftOperations.withOperation(identifiers: [stored.draft.id, id]) { lease in
                    try await self.settle(stored, as: version, lease: lease)
                }
                return
            }
            message = changed
        } else {
            message = try await transport.getMessage(messageID: messageID, format: .full)
        }
        // Without content there is nothing to open here, and the caller reads the message itself.
        guard let message, message.payload != nil else { return confirmServerDraft(id, version: messageID) }
        _ = try await openServerVersion(message, of: id, replacing: stored)
    }
}

extension GmailAPIBackend: SignInTrustAssessing {
    /// Scoped Gmail trust assessment (ADR-0088 amendment 2026-10-16).
    ///
    /// Gates in order: Gmail API account → live fresh-delivery registry →
    /// cached INBOX-only label set → `internalDate` within 10 minutes → a
    /// metadata header fetch assessed by `GmailSignInTrustAssessor`. Every
    /// failure is closed; no caller is wired until the E1-E5 evidence is
    /// recorded, so this is reachable from tests only.
    public func signInTrustAssessment(for messageID: String) async -> SignInTrustAssessment {
        await evaluateSignInTrust(for: messageID, requireLiveFreshDelivery: true)
    }

    public func signInTrustAssessmentForDeliveredNotification(for messageID: String) async -> SignInTrustAssessment {
        await evaluateSignInTrust(for: messageID, requireLiveFreshDelivery: false)
    }

    private func evaluateSignInTrust(
        for messageID: String,
        requireLiveFreshDelivery: Bool
    ) async -> SignInTrustAssessment {
        guard account.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier else {
            return .unavailable(.unsupportedAccount)
        }
        guard let generation = lock.withLock({ isConnected ? connectionGeneration : nil }) else {
            return .unavailable(.notFreshDelivery)
        }
        if requireLiveFreshDelivery {
            guard freshDeliveryRegistry.contains(messageID) else {
                return .unavailable(.notFreshDelivery)
            }
        }
        guard let cached = try? await store.message(accountID: account.id, messageID: messageID) else {
            return .unavailable(.notFreshDelivery)
        }
        let labelIDs = Set(cached.labelIDs.map { $0.uppercased() })
        guard labelIDs.contains("INBOX"),
              labelIDs.isDisjoint(with: ["SPAM", "TRASH", "SENT", "DRAFT"]) else {
            return .unavailable(.wrongFolder)
        }
        guard let milliseconds = cached.internalDate.flatMap(Double.init),
              abs(signInTrustNow().timeIntervalSince1970 - milliseconds / 1000) < 600 else {
            return .unavailable(.stale)
        }
        // A failed metadata fetch supplies no trusted header evidence; the
        // assessment fails closed rather than fabricating one.
        guard let client,
              let message = try? await client.getMessage(
                  id: messageID,
                  format: .metadata,
                  metadataHeaders: ["Authentication-Results", "From"]
              ) else {
            return .unavailable(.noTrustedHeader)
        }
        guard lock.withLock({ isConnected && connectionGeneration == generation }) else {
            return .unavailable(.notFreshDelivery)
        }
        return GmailSignInTrustAssessor.assess(headers: message.payload?.headers ?? [])
    }
}

extension GmailAPIBackend: CachedMessageBodyProviding {
    /// Returns the locally cached Gmail body for `messageID` without network fetches.
    /// - Parameters:
    ///   - messageID: Gmail message identifier.
    ///   - sourceID: The owning Gmail mailbox, or nil to use this backend's only mailbox.
    public func cachedBody(for messageID: MessageHeader.ID, sourceID: MailSourceID?) async -> MessageBody? {
        guard sourceID == nil || sourceID == mailboxSourceID else { return nil }
        if let cached = try? await readCache?.cachedBody(accountID: account.id, messageID: messageID),
           Self.hasBodyContent(cached) {
            return cached
        }
        guard let cachedMessage = try? await store.message(accountID: account.id, messageID: messageID) else {
            return await localDraftBody(for: messageID)
        }
        guard cachedMessage.payload != nil else { return nil }
        let parsed = Self.body(from: cachedMessage)
        return Self.hasBodyContent(parsed) ? parsed : nil
    }

    /// Returns locally cached Gmail attachment bytes or inline cached payload bytes without network fetches.
    public func cachedAttachmentData(_ attachment: Attachment, sourceID: MailSourceID?) async -> Data? {
        guard sourceID == nil || sourceID == mailboxSourceID else { return nil }
        if let cached = try? await cachedAttachmentBytes(attachment) { return cached }
        guard let resource = attachment.resource,
              let separator = resource.firstIndex(of: "|")
        else {
            return nil
        }
        let messageID = String(resource[..<separator])
        let attachmentID = String(resource[resource.index(after: separator)...])
        guard let message = try? await store.message(accountID: account.id, messageID: messageID),
              let part = Self.part(in: message.payload, id: attachmentID)
        else {
            return nil
        }
        return Self.inlineAttachmentData(part)
    }
}

extension GmailAPIBackend: CachedListUnsubscribeProviding {
    /// Reads bounded batches of local bodies and falls back to stored payload headers.
    public func cachedListUnsubscribe(
        for messageIDs: Set<MessageHeader.ID>, sourceID: MailSourceID
    ) async -> [MessageHeader.ID: ListUnsubscribeOptions] {
        guard sourceID == mailboxSourceID else { return [:] }
        guard let cache = store as? any GmailStoreAcceleratedRead else {
            return await cachedListUnsubscribeIndividually(for: messageIDs, sourceID: sourceID)
        }
        var result: [MessageHeader.ID: ListUnsubscribeOptions] = [:]
        var remaining = Array(messageIDs)[...]
        while !remaining.isEmpty {
            guard !Task.isCancelled else { return [:] }
            let batch = Array(remaining.prefix(64))
            remaining = remaining.dropFirst(batch.count)
            do {
                let bodies = try await cache.cachedBodies(accountID: account.id, messageIDs: batch)
                for (id, body) in bodies {
                    if let options = body.listUnsubscribe, !options.methods.isEmpty { result[id] = options }
                }
                let missing = batch.filter { result[$0] == nil }
                guard !missing.isEmpty else { continue }
                let records = try await cache.messages(accountID: account.id, messageIDs: missing)
                for (id, message) in records {
                    if let headers = message.payload?.headers { result[id] = Self.unsubscribeOptions(headers) }
                }
            } catch {
                let fallback = await cachedListUnsubscribeIndividually(for: Set(batch), sourceID: sourceID)
                result.merge(fallback) { _, new in new }
            }
        }
        return result
    }

    public func cachedListUnsubscribe(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID
    ) async -> ListUnsubscribeOptions? {
        guard sourceID == mailboxSourceID else { return nil }
        if let options = try? await readCache?.cachedBody(accountID: account.id, messageID: messageID)?.listUnsubscribe,
           !options.methods.isEmpty {
            return options
        }
        guard let cached = try? await store.message(accountID: account.id, messageID: messageID),
              let payloadHeaders = cached.payload?.headers else {
            return nil
        }
        return Self.unsubscribeOptions(payloadHeaders)
    }

    private static func unsubscribeOptions(_ payloadHeaders: [GmailMessageHeader]) -> ListUnsubscribeOptions? {
        let headers = Self.headerMap(payloadHeaders)
        let parsed = ListUnsubscribeOptions.parse(
            listUnsubscribe: headers["list-unsubscribe"],
            listUnsubscribePost: headers["list-unsubscribe-post"]
        )
        return parsed.methods.isEmpty ? nil : parsed
    }

    public func cachedIsBulkPrecedence(
        for messageID: MessageHeader.ID,
        sourceID: MailSourceID
    ) async -> Bool {
        guard sourceID == mailboxSourceID else { return false }
        if let body = try? await readCache?.cachedBody(accountID: account.id, messageID: messageID),
           body.isBulkPrecedence {
            return true
        }
        guard let cached = try? await store.message(accountID: account.id, messageID: messageID),
              let payloadHeaders = cached.payload?.headers else {
            return false
        }
        let headers = Self.headerMap(payloadHeaders)
        return ListUnsubscribeOptions.isBulkPrecedence(
            precedence: headers["precedence"],
            autoSubmitted: headers["auto-submitted"]
        )
    }
}

extension GmailAPIBackend: LocalAttachmentTextIndexing {
    /// Stores extracted searchable text for a Gmail message attachment in the local FTS index.
    public func indexAttachmentText(
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws {
        try await localSearchIndex?.indexAttachmentText(
            accountID: account.id,
            messageID: messageID,
            folderID: folderID,
            attachmentID: attachmentID,
            name: name,
            text: text
        )
    }

    /// Returns message IDs that already have indexed attachment text for this Gmail account.
    public func indexedAttachmentMessageIDs() async -> Set<MessageHeader.ID> {
        await localSearchIndex?.indexedAttachmentMessageIDs(accountID: account.id) ?? []
    }

    /// Returns per-message sets of attachment IDs currently indexed for this Gmail account.
    public func indexedAttachmentIDs() async -> [MessageHeader.ID: Set<String>] {
        await localSearchIndex?.indexedAttachmentIDs(accountID: account.id) ?? [:]
    }

    /// Whether live attachment-indexing consent permits reading indexed text for this Gmail account.
    public var isAttachmentTextReadingEnabled: Bool {
        attachmentIndexConsent?.isEnabled(accountID: account.id) == true
    }

    /// Returns locally indexed attachment texts for one Gmail message without network calls.
    public func indexedAttachmentTexts(for messageID: MessageHeader.ID) async -> [LocalIndexedAttachmentText] {
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        let rows = await localSearchIndex?.indexedAttachmentTexts(accountID: account.id, messageID: messageID) ?? []
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        return rows
    }

    /// Searches locally indexed attachment texts for this Gmail account excluding `excludedFolderIDs`.
    public func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await searchIndexedAttachments(
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            allowedFolderID: nil,
            allowedMessageIDs: nil,
            limit: limit
        )
    }

    /// Searches locally indexed attachment texts for this Gmail account excluding `excludedFolderIDs`,
    /// optionally constrained to `allowedFolderID` and/or `allowedMessageIDs` before limiting.
    public func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await searchIndexedAttachments(
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: [],
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: allowedMessageIDs,
            limit: limit
        )
    }

    /// Searches locally indexed attachment texts for this Gmail account excluding `excludedFolderIDs`
    /// and `excludedMessageIDs`, optionally constrained to `allowedFolderID` and/or `allowedMessageIDs` before limiting.
    public func searchIndexedAttachments(
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        let rows = await localSearchIndex?.searchIndexedAttachments(
            accountID: account.id,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: excludedMessageIDs,
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: allowedMessageIDs,
            limit: limit
        ) ?? []
        guard isAttachmentTextReadingEnabled else {
            return []
        }
        return rows
    }
}
