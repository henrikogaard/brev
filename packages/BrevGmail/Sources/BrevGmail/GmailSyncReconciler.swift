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

/// Errors emitted while reconciling Gmail's full or history-based state.
public enum GmailSyncError: Error, Sendable, Equatable, LocalizedError {
    /// The persisted history cursor is no longer available and a full sync is
    /// required. The cursor is intentionally retained in the local store.
    case fullSyncRequired(historyID: String)
    /// Delta sync was requested before a full-sync cursor existed.
    case missingHistoryCursor
    /// The API failed while a sync was being assembled.
    case api(GmailAPIError)
    /// The local store rejected an atomic commit.
    case store(GmailAccountStoreError)
    /// Gmail returned the same pagination cursor twice.
    case repeatedHistoryPageToken(String)
    /// History pagination exceeded the configured safety bound.
    case historyPaginationLimitExceeded(limit: Int)
    /// A history response contained more events than the configured bound.
    case historyEventLimitExceeded(limit: Int)

    public var errorDescription: String? {
        switch self {
        case .fullSyncRequired:
            return String(localized: "Brev has to get your mail from Gmail again. This can take a while.", bundle: .module)
        case .missingHistoryCursor:
            return String(localized: "Brev is still getting your mail from Gmail. Try again in a moment.", bundle: .module)
        case .api(let error): return error.localizedDescription
        case .store(let error): return error.localizedDescription
        case .repeatedHistoryPageToken:
            return String(localized: "Gmail sent the same changes twice. Refresh the mailbox and try again.", bundle: .module)
        case .historyPaginationLimitExceeded(let limit):
            return String(
                localized: "There were too many changes in Gmail (\(limit) pages). Brev gets your mail again.",
                bundle: .module
            )
        case .historyEventLimitExceeded(let limit):
            return String(
                localized: "There were too many changes in Gmail (\(limit) changes). Brev gets your mail again.",
                bundle: .module
            )
        }
    }
}

/// Bounds the concurrent detail fetches used by a Gmail reconciliation.
public struct GmailSyncConfiguration: Sendable, Equatable {
    /// Maximum number of in-flight `messages.get` calls. The conservative
    /// default leaves quota headroom for profile, label, and list requests.
    public let maxConcurrentDetailFetches: Int
    /// Number of references requested from each list page.
    public let pageSize: Int
    /// Maximum number of recent message headers cached by the initial sync.
    /// Older mail remains available through Gmail search and paged reads.
    public let maxInitialMessages: Int
    /// Maximum history pages fetched in one delta reconciliation.
    public let maxHistoryPages: Int
    /// Maximum history events assembled in one delta.
    public let maxHistoryEvents: Int
    /// Minimum interval between `labels.list` catalog refreshes on delta polls
    /// when no unknown label ID appears (seconds). Defaults to 300s (5 min).
    public let labelListRefreshInterval: TimeInterval
    /// Messages one delta may fetch, about five minutes of Gmail's quota. With more than this waiting, starting over
    /// from the newest mail is quicker.
    var maxDeltaDetails = 1000
    /// Messages fetched before the result is saved.
    var detailsPerCommit = 100
    /// History records per page, Gmail's maximum. A page costs the same whatever its size.
    var historyPageSize = 500

    /// Creates sync bounds, clamping concurrency to Gmail's safe batch range.
    public init(
        maxConcurrentDetailFetches: Int = 10,
        pageSize: Int = 100,
        maxInitialMessages: Int = 250,
        maxHistoryPages: Int = 100,
        maxHistoryEvents: Int = 10000,
        labelListRefreshInterval: TimeInterval = 300
    ) {
        self.maxConcurrentDetailFetches = min(50, max(1, maxConcurrentDetailFetches))
        self.pageSize = min(500, max(1, pageSize))
        self.maxInitialMessages = max(1, maxInitialMessages)
        self.maxHistoryPages = max(1, maxHistoryPages)
        self.maxHistoryEvents = max(1, maxHistoryEvents)
        self.labelListRefreshInterval = max(0, labelListRefreshInterval)
    }
}

/// Result of a reconciliation pass that additionally reports fresh-delivery
/// provenance (ADR-0088): message IDs that appeared in a `messagesAdded`
/// history record of an incremental delta and were not deleted in the same
/// delta. The set is empty for `fullSync()` and for the `fullSyncRequired`
/// fallback — those paths carry no delivery provenance.
public struct GmailSyncOutcome: Sendable, Equatable {
    /// The committed account state.
    public let state: GmailAccountState
    /// IDs observed as fresh deliveries in this delta.
    public let freshDeliveryIDs: Set<String>
}

/// Builds and atomically commits Gmail account snapshots and history deltas.
public final class GmailSyncReconciler: @unchecked Sendable {
    private let client: any GmailAPIClientProtocol
    private let store: any GmailAccountStore
    private let accountID: String
    private let configuration: GmailSyncConfiguration
    private let now: @Sendable () -> Date
    private let inboxRepairLock = NSLock()
    private var didRepairInbox = false
    private let labelSyncLock = NSLock()
    private var lastLabelListSyncedAt: Date?
    private let fullSyncLock = NSLock()
    private var unfinishedFullSync: UnfinishedFullSync?

    /// Creates a reconciler for one stable Gmail account identifier.
    public init(
        client: any GmailAPIClientProtocol,
        store: any GmailAccountStore,
        accountID: String,
        configuration: GmailSyncConfiguration = .init(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.store = store
        self.accountID = accountID
        self.configuration = configuration
        self.now = now
    }

    /// Reconciles the initial listing atomically. A capped refresh of the same
    /// mailbox retains cached messages beyond the fetched window.
    @discardableResult
    public func fullSync() async throws -> GmailAccountState {
        try await fullSyncWithCoverage().state
    }

    /// Only the provider exhausting its account-wide listing proves that all
    /// labels are complete. Legacy snapshots have no such proof.
    func fullSyncWithCoverage() async throws -> (state: GmailAccountState, complete: Bool) {
        try Task.checkCancellation()
        let listing = try await startOrResumeFullSync()
        let profile = listing.profile
        let references = listing.references
        let complete = listing.complete
        let rawLabels = try await api { try await client.listLabels() }
        if !rawLabels.isEmpty {
            markLabelListSynced(at: now())
        }
        let labels = await hydrateSystemLabelCounts(rawLabels)
        let details = try await fetchListedDetails(listing)
        try Task.checkCancellation()

        let state = GmailAccountState(
            accountID: accountID,
            emailAddress: profile.emailAddress,
            historyID: profile.historyID,
            lastFullSyncAt: Date()
        )
        do {
            if !complete,
               let previous = try await store.accountState(accountID: accountID),
               previous.accountID == accountID,
               previous.emailAddress.caseInsensitiveCompare(profile.emailAddress) == .orderedSame {
                // An expired history cursor does not make an omitted message a
                // deletion. Only the label catalog and explicit 404s are authoritative.
                let priorLabels = try await store.labels(accountID: accountID)
                let removed = Set(priorLabels.map(\.id)).subtracting(labels.map(\.id))
                let corrected = try await cachedMessagesWithCorrectedLabels(
                    excluding: Set(references.map(\.id)), catalog: labels
                )
                try Task.checkCancellation()
                try await store.apply(GmailStoreDelta(
                    accountID: accountID,
                    upsertedLabels: labels,
                    removedLabelIDs: labels.isEmpty ? [] : removed.sorted(),
                    upsertedMessages: details.messages + corrected,
                    removedMessageIDs: details.missingIDs,
                    historyID: profile.historyID,
                    lastDeltaSyncAt: state.lastFullSyncAt
                ))
                fullSyncLock.withLock { unfinishedFullSync = nil }
                guard let updated = try await store.accountState(accountID: accountID) else {
                    throw GmailAccountStoreError.accountMismatch
                }
                return (updated, false)
            }
            try await store.replaceSnapshot(
                GmailAccountSnapshot(accountID: accountID, state: state, labels: labels, messages: details.messages)
            )
            fullSyncLock.withLock { unfinishedFullSync = nil }
            return (state, complete)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as GmailSyncError {
            throw error
        } catch let error as GmailAccountStoreError {
            throw GmailSyncError.store(error)
        } catch {
            throw GmailSyncError.store(.databaseFailure)
        }
    }

    /// Applies all available history pages as one idempotent delta. The cursor moves only when everything is in.
    /// An expired cursor is surfaced as `fullSyncRequired` without changing the
    /// persisted cursor or cached messages.
    @discardableResult
    public func deltaSync() async throws -> GmailAccountState {
        try await deltaSyncWithProvenance().state
    }

    /// Delta sync that additionally reports which message IDs arrived through
    /// a `messagesAdded` history record and were not deleted in the same
    /// delta (ADR-0088 fresh-delivery provenance).
    @discardableResult
    public func deltaSyncWithProvenance() async throws -> GmailSyncOutcome {
        try await deltaSyncWithProvenance(beforeCommit: { _ in })
    }

    /// Delta sync for a caller that follows what is written.
    ///
    /// A long delta is saved in parts, so a sync that is interrupted continues where it was: messages that are
    /// already here aren't fetched again. All of it runs in the background of what the user does.
    /// - Parameters:
    ///   - beforeCommit: Gets the exact write set before each commit, so the event producer can capture prior
    ///     membership. `nil` means that any message can change.
    ///   - didSavePart: Runs after each commit except the last, with the fresh deliveries in it.
    func deltaSyncWithProvenance(
        beforeCommit: ([String]?) async throws -> Void,
        didSavePart: (Set<String>) async throws -> Void = { _ in }
    ) async throws -> GmailSyncOutcome {
        try await GmailRequestPriority.$current.withValue(.background) {
            try await performDeltaSync(beforeCommit: beforeCommit, didSavePart: didSavePart)
        }
    }

    private func performDeltaSync(
        beforeCommit: ([String]?) async throws -> Void,
        didSavePart: (Set<String>) async throws -> Void
    ) async throws -> GmailSyncOutcome {
        try Task.checkCancellation()
        guard let current = try await store.accountState(accountID: accountID),
              let historyID = current.historyID,
              !historyID.isEmpty
        else {
            throw GmailSyncError.missingHistoryCursor
        }

        let pages: [GmailHistoryPage]
        do {
            pages = try await collectHistoryPages(startHistoryID: historyID)
        } catch let error as GmailAPIError where error == .httpFailure(statusCode: 404) {
            throw GmailSyncError.fullSyncRequired(historyID: historyID)
        } catch let error as GmailSyncError {
            if case .api(.httpFailure(statusCode: 404)) = error {
                throw GmailSyncError.fullSyncRequired(historyID: historyID)
            }
            throw error
        } catch let error as GmailAPIError {
            throw GmailSyncError.api(error)
        }

        let changes = GmailHistoryChanges(pages: pages)
        let cached = try await cachedMessages(ids: Array(changes.changedIDs))
        let relabeled = changes.relabeled(cached)
        var missing = changes.idsToFetch(cached: cached)
        guard missing.count <= configuration.maxDeltaDetails else {
            throw GmailSyncError.historyEventLimitExceeded(limit: configuration.maxDeltaDetails)
        }
        var completesMetadataBackfill = false
        if current.metadataHeadersVersion < GmailAPIClient.metadataHeadersVersion,
           let stored = try? await store.messages(accountID: accountID) {
            let backfill = Self.metadataBackfill(
                of: stored,
                excluding: changes.removedIDs.union(missing),
                from: current.metadataHeadersVersion,
                limit: configuration.maxInitialMessages
            )
            missing += backfill.ids
            completesMetadataBackfill = backfill.isLast
        }

        let context = GmailDeltaContext(
            pages: pages, changes: changes, historyID: historyID, completesMetadataBackfill: completesMetadataBackfill
        )
        var parts = missing.chunked(maxCount: configuration.detailsPerCommit)
        var pending = GmailDeltaPart(messages: relabeled, removedIDs: changes.removedIDs)
        if parts.count > 1 {
            // What needs no request is right at once, before the wait for the rest.
            try await commit(pending, of: context, at: .start, beforeCommit: beforeCommit)
            try await didSavePart([])
            pending = GmailDeltaPart()
        }
        let last = parts.popLast() ?? []
        for part in parts {
            pending = try await GmailDeltaPart(fetchDetails(for: part))
            if !pending.isEmpty {
                try await commit(pending, of: context, at: .middle, beforeCommit: beforeCommit)
                try await didSavePart(changes.freshDeliveryIDs.intersection(pending.messages.map(\.id)))
            }
            if let failure = pending.failure { throw GmailSyncError.api(failure) }
            pending = GmailDeltaPart()
        }
        try await pending.add(fetchDetails(for: last))
        if let failure = pending.failure {
            // What did arrive needs no second fetch.
            if !pending.isEmpty {
                try await commit(pending, of: context, at: .start, beforeCommit: beforeCommit)
                try await didSavePart(changes.freshDeliveryIDs.intersection(pending.messages.map(\.id)))
            }
            throw GmailSyncError.api(failure)
        }
        try await commit(pending, of: context, at: .end, beforeCommit: beforeCommit)
        guard let updated = try await store.accountState(accountID: accountID) else {
            throw GmailSyncError.store(.accountMismatch)
        }
        return GmailSyncOutcome(state: updated, freshDeliveryIDs: changes.freshDeliveryIDs)
    }

    /// The cached messages whose headers one pass fetches again.
    ///
    /// Messages without any headers come first: a list can't show who they are from. An account that is only
    /// missing those gets them over as many passes as it takes.
    /// - Returns: The message IDs, and whether the account is up to date after this pass.
    static func metadataBackfill(
        of stored: [GmailMessage],
        excluding known: Set<String>,
        from version: Int,
        limit: Int
    ) -> (ids: [String], isLast: Bool) {
        let candidates = stored.filter { !known.contains($0.id) }
        let withoutHeaders = candidates.filter { $0.payload == nil }.map(\.id)
        let others = version < 1 ? candidates.filter { $0.payload != nil }.map(\.id) : []
        return (Array((withoutHeaders + others).prefix(limit)), withoutHeaders.count <= limit)
    }

    /// Writes one part of a delta together with the labels it needs. Only the last part moves the cursor.
    private func commit(
        _ part: GmailDeltaPart,
        of context: GmailDeltaContext,
        at position: GmailDeltaPart.Position,
        beforeCommit: ([String]?) async throws -> Void
    ) async throws {
        let isLast = position == .end
        let completesBackfill = isLast && context.completesMetadataBackfill
        let currentLabels = try await store.labels(accountID: accountID)
        let currentLabelByID = Dictionary(uniqueKeysWithValues: currentLabels.map { ($0.id, $0) })

        var referencedLabelIDs = Set<String>()
        for message in part.messages {
            referencedLabelIDs.formUnion(message.labelIDs)
        }
        for page in context.pages {
            for event in page.history {
                for change in event.labelsAdded {
                    referencedLabelIDs.formUnion(change.labelIDs)
                }
                for change in event.labelsRemoved {
                    referencedLabelIDs.formUnion(change.labelIDs)
                }
            }
        }
        let hasUnknownLabelID = referencedLabelIDs.contains { currentLabelByID[$0] == nil }
        let pollTimestamp = now()
        let shouldFetchLabelList = currentLabels.isEmpty
            || completesBackfill
            || hasUnknownLabelID
            || !isLabelListFresh(at: pollTimestamp)
        let rawLabels: [GmailLabel]
        if shouldFetchLabelList {
            rawLabels = try await api { try await client.listLabels() }
            if !rawLabels.isEmpty {
                markLabelListSynced(at: pollTimestamp)
            }
        } else {
            rawLabels = currentLabels
        }

        // Counting walks through the whole history, so a long delta does it when it starts and when it is done.
        let targetHydrationIDs = position == .middle ? [] : await affectedHydratedLabelIDs(
            pages: context.pages,
            fetchedMessages: part.messages,
            missingIDs: part.missingIDs,
            removedIDSet: context.changes.removedIDs,
            rawLabels: rawLabels,
            existingLabels: currentLabelByID
        )
        let labels: [GmailLabel]
        if !targetHydrationIDs.isEmpty {
            labels = await hydrateSystemLabelCounts(
                rawLabels,
                existing: currentLabelByID,
                targetLabelIDs: targetHydrationIDs,
                forceRefreshTargets: !shouldFetchLabelList
            )
        } else if shouldFetchLabelList {
            labels = Self.preservingCachedCounts(rawLabels, existing: currentLabelByID)
        } else {
            labels = rawLabels
        }
        let changedLabels = labels.filter { currentLabelByID[$0.id] != $0 }
        let nextLabelIDs = Set(labels.map(\.id))
        let removedLabelIDs = labels.isEmpty ? [] : Set(currentLabelByID.keys).subtracting(nextLabelIDs)
        // Only a quiet pass can compare: otherwise the cache lags behind the counts by the changes in this pass.
        var messages = part.messages
        if context.changes.isEmpty {
            let backfilled = Set(messages.map(\.id))
            messages += try await messagesToRepairInOverfullInbox(catalog: labels).filter { !backfilled.contains($0.id) }
        }
        // History can name a label that was deleted later. Saving it on a message would fail the whole commit.
        let storedLabelIDs = Set(currentLabelByID.keys).union(nextLabelIDs).subtracting(removedLabelIDs)
        messages = messages.map { message in
            guard part.relabeledIDs.contains(message.id), !storedLabelIDs.isSuperset(of: message.labelIDs) else { return message }
            return message.withLabelIDs(message.labelIDs.filter(storedLabelIDs.contains))
        }
        let delta = GmailStoreDelta(
            accountID: accountID,
            upsertedLabels: changedLabels,
            removedLabelIDs: removedLabelIDs.sorted(),
            upsertedMessages: messages,
            // A changed message whose detail fetch returns 404 no longer exists
            // server-side, so it is removed locally instead of aborting the delta.
            removedMessageIDs: (part.removedIDs.sorted() + part.missingIDs).sorted(),
            historyID: isLast ? context.pages.reversed().compactMap(\.historyID).first ?? context.historyID : nil,
            lastDeltaSyncAt: isLast ? pollTimestamp : nil,
            metadataHeadersVersion: completesBackfill ? GmailAPIClient.metadataHeadersVersion : nil
        )
        // Removing a label also rewrites cached members absent from this history page.
        try await beforeCommit(delta.removedLabelIDs.isEmpty ? delta.upsertedMessages.map(\.id) + delta.removedMessageIDs : nil)
        try Task.checkCancellation()
        do {
            try await store.apply(delta)
        } catch let error as GmailAccountStoreError {
            throw GmailSyncError.store(error)
        } catch {
            throw GmailSyncError.store(.databaseFailure)
        }
    }

    private func cachedMessages(ids: [String]) async throws -> [String: GmailMessage] {
        guard !ids.isEmpty else { return [:] }
        if let reader = store as? any GmailStoreAcceleratedRead {
            return try await reader.messages(accountID: accountID, messageIDs: ids)
        }
        var found: [String: GmailMessage] = [:]
        for id in ids {
            found[id] = try await store.message(accountID: accountID, messageID: id)
        }
        return found
    }

    /// Chooses a full or delta sync based on the persisted cursor.
    @discardableResult
    public func sync() async throws -> GmailAccountState {
        try await syncWithProvenance().state
    }

    /// Chooses a full or delta sync based on the persisted cursor and reports
    /// which message IDs were fresh deliveries (ADR-0088). A full sync has no
    /// fresh-delivery provenance, so the set is empty.
    @discardableResult
    public func syncWithProvenance() async throws -> GmailSyncOutcome {
        if let historyID = try await store.accountState(accountID: accountID)?.historyID,
           !historyID.isEmpty {
            return try await deltaSyncWithProvenance()
        }
        return try await GmailSyncOutcome(state: fullSync(), freshDeliveryIDs: [])
    }

    /// System labels whose exact server unread/total counts are hydrated via
    /// `labels.get` because Gmail's `labels.list` endpoint omits count fields.
    private static let hydratedCountLabelIDs: [String] = ["INBOX", "DRAFT", "SPAM", "STARRED"]
    private static let hydratedCountLabelIDSet = Set(hydratedCountLabelIDs)

    private func markLabelListSynced(at timestamp: Date) {
        labelSyncLock.withLock { lastLabelListSyncedAt = timestamp }
    }

    private func isLabelListFresh(at timestamp: Date) -> Bool {
        guard configuration.labelListRefreshInterval > 0 else { return false }
        return labelSyncLock.withLock {
            guard let last = lastLabelListSyncedAt else { return false }
            let elapsed = timestamp.timeIntervalSince(last)
            return elapsed >= 0 && elapsed < configuration.labelListRefreshInterval
        }
    }

    /// Computes the exact subset of `hydratedCountLabelIDs` whose server unread
    /// or total count could have changed in this delta, avoiding redundant
    /// `labels.get` calls for untouched system labels.
    private func affectedHydratedLabelIDs(
        pages: [GmailHistoryPage],
        fetchedMessages: [GmailMessage],
        missingIDs: [String],
        removedIDSet: Set<String>,
        rawLabels: [GmailLabel],
        existingLabels: [String: GmailLabel]
    ) async -> Set<String> {
        var targets = Set<String>()
        for id in Self.hydratedCountLabelIDs where rawLabels.contains(where: { $0.id == id }) {
            let cached = existingLabels[id]
            if cached?.messagesUnread == nil || cached?.messagesTotal == nil {
                targets.insert(id)
            }
        }

        let fetchedByID = Dictionary(fetchedMessages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fallbackAll = false
        for page in pages {
            for event in page.history {
                for change in event.messagesAdded {
                    if let fetched = fetchedByID[change.message.id] {
                        targets.formUnion(Self.hydratedCountLabelIDSet.intersection(fetched.labelIDs))
                    } else if !removedIDSet.contains(change.message.id) {
                        fallbackAll = true
                    }
                }
                for change in event.labelsAdded + event.labelsRemoved {
                    if change.labelIDs.isEmpty {
                        fallbackAll = true
                        continue
                    }
                    targets.formUnion(Self.hydratedCountLabelIDSet.intersection(change.labelIDs))
                    if change.labelIDs.contains("UNREAD") {
                        if let fetched = fetchedByID[change.message.id] {
                            targets.formUnion(Self.hydratedCountLabelIDSet.intersection(fetched.labelIDs))
                        } else if let cached = try? await store.messageLabelIDs(
                            accountID: accountID,
                            messageID: change.message.id
                        ), !cached.isEmpty {
                            targets.formUnion(Self.hydratedCountLabelIDSet.intersection(cached))
                        } else {
                            fallbackAll = true
                        }
                    }
                }
                for change in event.messagesDeleted {
                    if let cached = try? await store.messageLabelIDs(
                        accountID: accountID,
                        messageID: change.message.id
                    ), !cached.isEmpty {
                        targets.formUnion(Self.hydratedCountLabelIDSet.intersection(cached))
                    } else {
                        fallbackAll = true
                    }
                }
            }
        }
        for id in missingIDs {
            if let cached = try? await store.messageLabelIDs(accountID: accountID, messageID: id),
               !cached.isEmpty {
                targets.formUnion(Self.hydratedCountLabelIDSet.intersection(cached))
            } else {
                fallbackAll = true
            }
        }
        if fallbackAll {
            targets.formUnion(Self.hydratedCountLabelIDSet)
        }
        return targets
    }

    private func hydrateSystemLabelCounts(
        _ labels: [GmailLabel],
        existing: [String: GmailLabel] = [:],
        targetLabelIDs: Set<String>? = nil,
        forceRefreshTargets: Bool = false
    ) async -> [GmailLabel] {
        let missingIDs = Self.hydratedCountLabelIDs.filter { id in
            if let targetLabelIDs, !targetLabelIDs.contains(id) { return false }
            guard let label = labels.first(where: { $0.id == id }) else { return false }
            return forceRefreshTargets || label.messagesUnread == nil || label.messagesTotal == nil
        }
        guard !missingIDs.isEmpty else {
            return Self.preservingCachedCounts(labels, existing: existing)
        }
        var hydratedByID: [String: GmailLabel] = [:]
        // Hydrate sequentially and stop immediately if the account enters a
        // rate-limit pause rather than launching a 4-way burst right after sync.
        for id in missingIDs {
            guard !Task.isCancelled, (client as? any GmailAPITransporting)?.retryAvailableAt == nil else { break }
            if let fetched = try? await client.getLabel(id: id) {
                hydratedByID[id] = fetched
            }
        }
        return labels.map { label in
            if let hydrated = hydratedByID[label.id] {
                return hydrated
            }
            return Self.mergingCachedCounts(into: label, from: existing[label.id])
        }
    }

    private static func preservingCachedCounts(
        _ labels: [GmailLabel],
        existing: [String: GmailLabel]
    ) -> [GmailLabel] {
        labels.map { mergingCachedCounts(into: $0, from: existing[$0.id]) }
    }

    private static func mergingCachedCounts(
        into label: GmailLabel,
        from cached: GmailLabel?
    ) -> GmailLabel {
        guard let cached,
              label.messagesUnread == nil || label.messagesTotal == nil
        else {
            return label
        }
        return GmailLabel(
            id: label.id,
            name: label.name,
            type: label.type,
            labelListVisibility: label.labelListVisibility,
            messageListVisibility: label.messageListVisibility,
            color: label.color,
            messagesTotal: label.messagesTotal ?? cached.messagesTotal,
            messagesUnread: label.messagesUnread ?? cached.messagesUnread,
            threadsTotal: label.threadsTotal ?? cached.threadsTotal,
            threadsUnread: label.threadsUnread ?? cached.threadsUnread
        )
    }

    private func collectMessageReferences() async throws -> ([GmailMessageReference], Bool) {
        var pageToken: String?
        var visited = Set<String>()
        var references: [GmailMessageReference] = []
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            let remaining = configuration.maxInitialMessages - references.count
            guard remaining > 0 else { return (references, false) }
            if let pageToken, !visited.insert(pageToken).inserted {
                throw GmailSyncError.api(.malformedResponse)
            }
            let page = try await api {
                try await client.listMessages(
                    maxResults: min(configuration.pageSize, remaining),
                    pageToken: pageToken,
                    labelIDs: [],
                    query: nil,
                    includeSpamTrash: true
                )
            }
            for reference in page.messages where seen.insert(reference.id).inserted {
                guard references.count < configuration.maxInitialMessages else { return (references, false) }
                references.append(reference)
            }
            pageToken = page.nextPageToken
        } while pageToken != nil
        return (references, true)
    }

    /// Labels that decide where a cached message shows and how it looks there.
    static let relistedLabelIDs = ["INBOX", "UNREAD", "STARRED", "SPAM", "TRASH"]
    /// Pages of 500 IDs read per label. A page costs 5 quota units, a single message 20.
    static let maxLabelPages = 20

    /// Starting over skips the changes since the saved position, so older cached messages would keep labels that they
    /// have lost in the meantime. This lists the members of each label and returns the cached messages that differ.
    /// Only a finished list proves that a message has lost its label.
    private func cachedMessagesWithCorrectedLabels(
        excluding fetched: Set<String>, catalog: [GmailLabel]
    ) async throws -> [GmailMessage] {
        let known = Set(catalog.map(\.id))
        var members: [(label: String, ids: Set<String>, complete: Bool)] = []
        for label in Self.relistedLabelIDs where known.contains(label) {
            let (ids, complete) = try await collectMemberIDs(labelID: label)
            members.append((label, ids, complete))
        }
        return try await store.messages(accountID: accountID).compactMap { message in
            guard !fetched.contains(message.id) else { return nil }
            var labels = message.labelIDs
            for (label, ids, complete) in members {
                if ids.contains(message.id) {
                    if !labels.contains(label) { labels.append(label) }
                } else if complete {
                    labels.removeAll { $0 == label }
                }
            }
            guard labels != message.labelIDs else { return nil }
            // The same commit removes labels that were deleted in Gmail. Saving one again would fail the whole commit.
            return message.withLabelIDs(labels.filter(known.contains))
        }
    }

    /// Repairs an account that started over before Brev corrected older labels. More cached mail in Inbox than Gmail
    /// has there can't be right. Runs at most once per reconciler, so a wrong count can't repeat it. If a list can't be
    /// read, the sync goes on without the repair, and the next launch tries again.
    private func messagesToRepairInOverfullInbox(catalog: [GmailLabel]) async throws -> [GmailMessage] {
        guard !inboxRepairLock.withLock({ didRepairInbox }),
              let total = catalog.first(where: { $0.id == "INBOX" })?.messagesTotal,
              let cached = try await store.labelCounts(accountID: accountID)["INBOX"]?.total, cached > total
        else { return [] }
        var corrected: [GmailMessage] = []
        do {
            corrected = try await cachedMessagesWithCorrectedLabels(excluding: [], catalog: catalog)
        } catch {
            // A sync that was stopped repairs the inbox next time.
            try Task.checkCancellation()
        }
        inboxRepairLock.withLock { didRepairInbox = true }
        return corrected
    }

    private func collectMemberIDs(labelID: String) async throws -> (ids: Set<String>, complete: Bool) {
        var ids = Set<String>()
        var pageToken: String?
        for _ in 0 ..< Self.maxLabelPages {
            try Task.checkCancellation()
            let page = try await api {
                try await client.listMessages(
                    maxResults: 500, pageToken: pageToken, labelIDs: [labelID], query: nil, includeSpamTrash: true
                )
            }
            ids.formUnion(page.messages.map(\.id))
            guard let next = page.nextPageToken else { return (ids, true) }
            guard next != pageToken else { throw GmailSyncError.api(.malformedResponse) }
            pageToken = next
        }
        return (ids, false)
    }

    private func collectHistoryPages(startHistoryID: String) async throws -> [GmailHistoryPage] {
        var pageToken: String?
        var pages: [GmailHistoryPage] = []
        var visitedPageTokens = Set<String>()
        var eventCount = 0
        repeat {
            try Task.checkCancellation()
            if pages.count >= configuration.maxHistoryPages {
                throw GmailSyncError.historyPaginationLimitExceeded(limit: configuration.maxHistoryPages)
            }
            if let pageToken, !visitedPageTokens.insert(pageToken).inserted {
                throw GmailSyncError.repeatedHistoryPageToken(pageToken)
            }
            let page = try await api {
                try await client.listHistory(
                    startHistoryID: startHistoryID,
                    maxResults: configuration.historyPageSize,
                    pageToken: pageToken,
                    labelID: nil,
                    historyTypes: []
                )
            }
            eventCount += page.history.count
            if eventCount > configuration.maxHistoryEvents {
                throw GmailSyncError.historyEventLimitExceeded(limit: configuration.maxHistoryEvents)
            }
            pages.append(page)
            pageToken = page.nextPageToken
        } while pageToken != nil
        return pages
    }

    /// Fetches message details, treating a 404 for an individual message as a
    /// missing message instead of failing the whole sync. Any other API error
    /// comes with the messages that did arrive.
    private func fetchDetails(for ids: [String]) async throws -> GmailFetchedDetails {
        guard !ids.isEmpty else { return GmailFetchedDetails() }
        try Task.checkCancellation()
        let results = try await api {
            try await self.client.getMessages(
                ids: ids,
                format: .metadata,
                metadataHeaders: GmailAPIClient.requiredMetadataHeaders,
                maxConcurrentRequests: self.configuration.maxConcurrentDetailFetches
            )
        }
        var details = GmailFetchedDetails()
        for id in ids {
            switch results[id] {
            case .success(let message):
                details.messages.append(message)
            case .failure(.httpFailure(statusCode: 404)):
                details.missingIDs.append(id)
            case .failure(let error):
                details.failure = details.failure ?? error
            case nil:
                details.failure = details.failure ?? .malformedResponse
            }
        }
        details.messages.sort { $0.id < $1.id }
        details.missingIDs.sort()
        return details
    }

    /// Continues a full sync that was interrupted a moment ago. The history position is from its start, so the next
    /// delta brings what has changed since.
    private func startOrResumeFullSync() async throws -> UnfinishedFullSync {
        let startedAt = now()
        if let unfinished = fullSyncLock.withLock({ unfinishedFullSync }),
           (0 ..< UnfinishedFullSync.lifetime).contains(startedAt.timeIntervalSince(unfinished.startedAt)) {
            return unfinished
        }
        let profile = try await api { try await client.getProfile() }
        let (references, complete) = try await collectMessageReferences()
        return UnfinishedFullSync(startedAt: startedAt, profile: profile, references: references, complete: complete)
    }

    private func fetchListedDetails(_ listing: UnfinishedFullSync) async throws -> GmailFetchedDetails {
        var listing = listing
        let known = Set(listing.details.messages.map(\.id)).union(listing.details.missingIDs)
        let missing = listing.references.map(\.id).filter { !known.contains($0) }
        for part in missing.chunked(maxCount: configuration.detailsPerCommit) {
            let fetched = try await fetchDetails(for: part)
            listing.details.messages += fetched.messages
            listing.details.missingIDs += fetched.missingIDs
            fullSyncLock.withLock { unfinishedFullSync = listing }
            if let failure = fetched.failure { throw GmailSyncError.api(failure) }
        }
        listing.details.messages.sort { $0.id < $1.id }
        return listing.details
    }

    private func api<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch let error as GmailSyncError {
            throw error
        } catch let error as GmailAPIError {
            throw GmailSyncError.api(error)
        }
    }
}

/// Message details from one request, with the failure that kept the rest away.
private struct GmailFetchedDetails {
    var messages: [GmailMessage] = []
    var missingIDs: [String] = []
    var failure: GmailAPIError?
}

/// What a full sync had when it was interrupted.
private struct UnfinishedFullSync {
    /// After this, starting again is safer than trusting the old listing.
    static let lifetime: TimeInterval = 600

    let startedAt: Date
    let profile: GmailProfile
    let references: [GmailMessageReference]
    let complete: Bool
    var details = GmailFetchedDetails()
}

/// What every part of a delta is written with.
private struct GmailDeltaContext {
    let pages: [GmailHistoryPage]
    let changes: GmailHistoryChanges
    /// The position that the delta started from.
    let historyID: String
    /// No message is left without the headers that this version of Brev asks for.
    let completesMetadataBackfill: Bool
}

/// Messages of a delta that are written together.
private struct GmailDeltaPart {
    enum Position {
        case start, middle, end
    }

    var messages: [GmailMessage] = []
    /// Cached messages that only got other labels.
    var relabeledIDs = Set<String>()
    var removedIDs = Set<String>()
    var missingIDs: [String] = []
    /// What kept the rest of the messages away.
    var failure: GmailAPIError?

    var isEmpty: Bool { messages.isEmpty && removedIDs.isEmpty && missingIDs.isEmpty }

    init(messages: [GmailMessage] = [], removedIDs: Set<String> = []) {
        self.messages = messages
        relabeledIDs = Set(messages.map(\.id))
        self.removedIDs = removedIDs
    }

    init(_ details: GmailFetchedDetails) {
        add(details)
    }

    /// A fetched message replaces the copy that only got other labels.
    mutating func add(_ details: GmailFetchedDetails) {
        let fetched = Set(details.messages.map(\.id)).union(details.missingIDs)
        messages = messages.filter { !fetched.contains($0.id) } + details.messages
        relabeledIDs.subtract(fetched)
        missingIDs += details.missingIDs
        failure = details.failure
    }
}

/// The outcome of a stretch of Gmail history, message by message.
///
/// Gmail never changes a message, only its labels, and history tells which labels it has. So a cached message can
/// follow along without being fetched.
struct GmailHistoryChanges {
    /// Messages that arrived and are still there.
    private(set) var freshDeliveryIDs = Set<String>()
    /// Messages that arrived or got other labels, and are still there.
    private(set) var changedIDs = Set<String>()
    /// Messages that are gone.
    private(set) var removedIDs = Set<String>()
    /// Each label that came or went, with its last state.
    private var labels: [String: [String: Bool]] = [:]
    /// All labels on a message after its last change.
    private var allLabels: [String: [String]] = [:]
    private var addedIDs = Set<String>()

    var isEmpty: Bool { changedIDs.isEmpty && removedIDs.isEmpty }

    init(pages: [GmailHistoryPage]) {
        var deletedIDs = Set<String>()
        for event in pages.flatMap(\.history) {
            for change in event.messagesAdded {
                keep(change.message.id)
                addedIDs.insert(change.message.id)
            }
            for change in event.labelsAdded {
                note(change, isPresent: true)
            }
            for change in event.labelsRemoved {
                note(change, isPresent: false)
            }
            // A deletion in the same history record wins over any other
            // event representation for that message.
            for change in event.messagesDeleted {
                changedIDs.remove(change.message.id)
                removedIDs.insert(change.message.id)
                deletedIDs.insert(change.message.id)
            }
        }
        freshDeliveryIDs = addedIDs.subtracting(deletedIDs)
    }

    private mutating func keep(_ id: String) {
        changedIDs.insert(id)
        removedIDs.remove(id)
    }

    private mutating func note(_ change: GmailHistoryLabelChange, isPresent: Bool) {
        let id = change.message.id
        keep(id)
        allLabels[id] = change.message.labelIDs
        labels[id, default: [:]].merge(change.labelIDs.map { ($0, isPresent) }) { $1 }
    }

    /// The labels that a cached message has now, or `nil` when only Gmail can tell.
    private func currentLabels(of message: GmailMessage) -> [String]? {
        guard let changes = labels[message.id] else { return message.labelIDs }
        if let all = allLabels[message.id], !all.isEmpty { return all }
        // Gmail leaves the list out for a message without labels. Then nothing may be left of the known ones either.
        let isBare = !changes.isEmpty && !changes.values.contains(true) && message.labelIDs.allSatisfy { changes[$0] == false }
        return isBare ? [] : nil
    }

    /// The cached messages whose labels have changed, with the new labels.
    func relabeled(_ cached: [String: GmailMessage]) -> [GmailMessage] {
        cached.values.compactMap { message in
            guard changedIDs.contains(message.id), let labels = currentLabels(of: message),
                  Set(labels) != Set(message.labelIDs) else { return nil }
            return message.withLabelIDs(labels)
        }.sorted { $0.id < $1.id }
    }

    /// Messages to get from Gmail, new mail first and the newest of it first.
    ///
    /// A message that isn't cached and only lost labels, or was marked as unread, belongs in no list that Brev has
    /// finished. It comes when its folder is opened.
    func idsToFetch(cached: [String: GmailMessage]) -> [String] {
        changedIDs.filter { id in
            if let message = cached[id] { return currentLabels(of: message) == nil }
            guard !addedIDs.contains(id), let changes = labels[id], !changes.isEmpty else { return true }
            return changes.contains { $0.value && $0.key != "UNREAD" }
        }.sorted { first, second in
            let isNew = (addedIDs.contains(first), addedIDs.contains(second))
            if isNew.0 != isNew.1 { return isNew.0 }
            // Gmail's IDs are hexadecimal numbers that grow with time.
            return (first.count, first) > (second.count, second)
        }
    }
}
