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

/// Service-level sync failures that are not adapter errors.
public enum PIMEventSyncServiceError: Error, Sendable, Hashable, LocalizedError {
    /// No source exists for the requested ID.
    case unknownSource
    /// The source is disconnected or still connecting; reconnect first.
    case sourceNotReady
    /// The source record has no usable credential path.
    case missingCredential
    /// This session cannot resolve a Google access token.
    case googleAuthorizationUnavailable
    /// The source does not serve calendars.
    case unsupportedKind

    public var errorDescription: String? {
        switch self {
        case .unknownSource:
            return String(
                localized: "This account is no longer connected.",
                bundle: .module
            )
        case .sourceNotReady:
            return String(
                localized: "Connect the account again before you sync.",
                bundle: .module
            )
        case .missingCredential:
            return String(
                localized: "Brev has no saved sign-in for this account. Connect the account again in Settings → Accounts.",
                bundle: .module
            )
        case .googleAuthorizationUnavailable:
            return String(
                localized: "Brev can't use your Google sign-in right now. Restart Brev and try again.",
                bundle: .module
            )
        case .unsupportedKind:
            return String(
                localized: "This account doesn't offer calendars.",
                bundle: .module
            )
        }
    }
}

/// Owns event sync and the cached event set per calendar source
/// (ADR-0072 sync rules 1–3).
///
/// Sync is always user-initiated in this slice — a Sync Now action or
/// the enable gesture — so it adds no background network traffic
/// (ADR-0006). Each visible collection syncs independently: a failure
/// records a per-collection error and keeps the prior snapshot, so one
/// unhealthy collection never blanks the others. A new generation's
/// cursor commits only after its complete batch is saved; an expired
/// cursor retries once as a full sync while the previous snapshot stays
/// readable.
public actor PIMEventSyncService {
    private let coordinator: PIMSourceCoordinator
    private let collectionStore: any PIMCollectionStore
    private let eventStore: any PIMEventStore
    private let cursorStore: any PIMSyncCursorStore
    private let credentials: any CalDAVCredentialStore
    private let googleSync: GoogleCalendarEventSync
    private let davSync: PIMDAVEventSync
    /// Resolves a Google access token for a linked mail account ID.
    /// Injected by the session so this package stays provider-agnostic.
    private let googleAccessToken: (@Sendable (String) async throws -> String)?
    /// Full-sync listing window: how far back and ahead a complete
    /// fetch reads. Incremental syncs are unbounded — the provider's
    /// token already scopes them to changes.
    private let windowPast: TimeInterval
    private let windowFuture: TimeInterval
    private let now: () -> Date

    public init(
        coordinator: PIMSourceCoordinator,
        collectionStore: any PIMCollectionStore,
        eventStore: any PIMEventStore,
        cursorStore: any PIMSyncCursorStore,
        credentials: any CalDAVCredentialStore,
        googleSync: GoogleCalendarEventSync = GoogleCalendarEventSync(),
        davSync: PIMDAVEventSync = PIMDAVEventSync(),
        googleAccessToken: (@Sendable (String) async throws -> String)? = nil,
        windowPast: TimeInterval = 365 * 24 * 60 * 60,
        windowFuture: TimeInterval = 2 * 365 * 24 * 60 * 60,
        now: @escaping () -> Date = Date.init
    ) {
        self.coordinator = coordinator
        self.collectionStore = collectionStore
        self.eventStore = eventStore
        self.cursorStore = cursorStore
        self.credentials = credentials
        self.googleSync = googleSync
        self.davSync = davSync
        self.googleAccessToken = googleAccessToken
        self.windowPast = windowPast
        self.windowFuture = windowFuture
        self.now = now
    }

    /// Statuses from which a sync may run. Disconnected, connecting and
    /// authentication-required sources must complete that transition
    /// first.
    private static let syncableStatuses: Set<PIMSourceStatus> = [
        .ready, .syncing, .permissionLimited, .failed
    ]

    // MARK: - Queries

    /// Cached events for one collection, sorted by start.
    public func events(
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws -> [PIMEvent] {
        try await eventStore
            .events(for: sourceID, collectionID: collectionID)
            .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    /// Cached events across every collection of a source, sorted by
    /// start. Offline browsing reads only this cache — it never issues
    /// provider requests.
    public func events(for sourceID: PIMSource.ID) async throws -> [PIMEvent] {
        try await eventStore
            .events(for: sourceID)
            .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    // MARK: - Sync

    /// Syncs every visible collection of a calendar source.
    ///
    /// Hidden collections keep their cached records but do not sync —
    /// the user's visibility choice gates provider traffic. The source
    /// is marked syncing for the duration and returns to ready, or
    /// failed when every collection failed.
    @discardableResult
    public func syncNow(
        sourceID: PIMSource.ID
    ) async throws -> PIMEventSyncSummary {
        guard let source = try await coordinator.source(id: sourceID) else {
            throw PIMEventSyncServiceError.unknownSource
        }
        guard source.kind == .calendar else {
            throw PIMEventSyncServiceError.unsupportedKind
        }
        guard Self.syncableStatuses.contains(source.status) else {
            throw PIMEventSyncServiceError.sourceNotReady
        }
        _ = try? await coordinator.markStatus(.syncing, for: sourceID)

        let collections = try await collectionStore
            .collections(for: sourceID)
            .filter(\.isVisible)

        var summary = PIMEventSyncSummary()
        for collection in collections {
            do {
                let counts = try await syncCollection(
                    collection,
                    source: source
                )
                summary.syncedCollections += 1
                summary.upsertedEvents += counts.upserted
                summary.removedEvents += counts.removed
            } catch let error as PIMEventSyncError
                where error == .authenticationRequired {
                // One credential serves every collection on the source —
                // when it is rejected the rest cannot succeed either.
                _ = try? await coordinator.markStatus(
                    .authenticationRequired,
                    for: sourceID,
                    detail: PIMErrorText.text(for: error)
                )
                summary.failures.append(
                    .init(
                        collectionID: collection.id,
                        message: PIMErrorText.text(for: error)
                    )
                )
                return summary
            } catch {
                summary.failures.append(
                    .init(
                        collectionID: collection.id,
                        message: PIMErrorText.text(for: error)
                    )
                )
            }
        }

        if summary.failures.isEmpty {
            _ = try? await coordinator.markStatus(.ready, for: sourceID)
        } else if summary.syncedCollections == 0 {
            _ = try? await coordinator.markStatus(
                .failed,
                for: sourceID,
                detail: summary.failures.first?.message
            )
        } else {
            // Partial success: the source stays usable and the summary
            // names the collections that kept their prior snapshot.
            _ = try? await coordinator.markStatus(
                .ready,
                for: sourceID,
                detail: summary.failures.first?.message
            )
        }
        return summary
    }

    // MARK: - Discarding an offline change

    /// Puts the server's copy back when the user discards a rejected
    /// offline change. An event the server never received is removed.
    ///
    /// Throws before changing the cache when the server copy cannot be
    /// read, so the change can stay listed.
    public func restoreServerCopy(
        discarding operation: PIMOfflineWriteOperation
    ) async throws {
        guard operation.kind == .calendar, let collectionID = operation.payload.targetCollectionID
        else { throw PIMEventSyncServiceError.unsupportedKind }
        let itemKey = operation.payload.targetProviderItemKey
        var current: [PIMEvent] = []
        if let itemKey {
            // The unsent create still owns an event the server never had.
            guard !PIMOfflineWriteOperation.isOfflinePendingKey(itemKey) else { return }
            current = try await serverEvents(
                itemKey: itemKey,
                collectionID: collectionID,
                sourceID: operation.sourceID
            )
        }
        // Changed occurrences of a series that was never sent name its temporary key.
        let groupKey = itemKey ?? PIMOfflineWriteOperation.makeOfflinePendingKey(operationID: operation.id)
        let currentIDs = Set(current.map(\.id))
        let others = try await eventStore
            .events(for: operation.sourceID, collectionID: collectionID)
            .filter {
                // A Google exception has its own key and names its series.
                $0.id != operation.localItemID && !currentIDs.contains($0.id)
                    && $0.providerItemKey != groupKey && $0.seriesMasterItemKey != groupKey
            }
        try await eventStore.saveEvents(others + current, for: operation.sourceID, collectionID: collectionID)
    }

    private func serverEvents(
        itemKey: String,
        collectionID: PIMCollection.ID,
        sourceID: PIMSource.ID
    ) async throws -> [PIMEvent] {
        guard let source = try await coordinator.source(id: sourceID) else {
            throw PIMEventSyncServiceError.unknownSource
        }
        guard Self.syncableStatuses.contains(source.status) else {
            throw PIMEventSyncServiceError.sourceNotReady
        }
        // The calendar itself can be gone from the server.
        guard let collection = try await collectionStore.collections(for: sourceID)
            .first(where: { $0.id == collectionID })
        else { return [] }
        return try await adapterSync(
            collection: collection,
            source: source,
            cursorToken: nil,
            cachedVersions: [:],
            itemKey: itemKey
        ).events
    }

    // MARK: - Per-collection sync

    private func syncCollection(
        _ collection: PIMCollection,
        source: PIMSource
    ) async throws -> (upserted: Int, removed: Int) {
        let cursor = try await cursorStore.cursor(
            for: source.id,
            collectionID: collection.id
        )
        let cached = try await eventStore.events(
            for: source.id,
            collectionID: collection.id
        )
        // Multiple components can share a DAV resource. Refetch if their ETags disagree.
        let cachedVersions = Dictionary(
            cached.map { ($0.providerItemKey, $0.providerVersion ?? "") },
            uniquingKeysWith: { first, next in first == next ? first : "" }
        )

        var result = try await runSync(
            collection: collection,
            source: source,
            cursorToken: cursor?.token,
            cachedVersions: cachedVersions
        )
        if result.nextCursorToken == nil {
            result.nextCursorToken = cursor?.token
        }

        // Read again: an item may have been saved here while the provider answered.
        let current = try await eventStore.events(
            for: source.id,
            collectionID: collection.id
        )
        let local = PIMSyncLocalChanges(before: cached, now: current, key: \.providerItemKey)
        // The cursor would skip what the provider sent for an item that changed here, so the next sync asks again.
        if local.overlap(result.events.map(\.providerItemKey) + result.removedItemKeys) {
            result.nextCursorToken = cursor?.token
        }
        let incoming = result.events.filter { !local.changedKeys.contains($0.providerItemKey) }
        var merged = local.kept(from: current, result: (
            isFullSnapshot: result.isFullSnapshot, keptKeys: result.keptItemKeys,
            upsertedKeys: incoming.map(\.providerItemKey), removedKeys: result.removedItemKeys
        ))
        merged = result.isFullSnapshot ? incoming + merged : merged + incoming
        merged = droppingStaleHrefs(in: merged, incoming: incoming)

        // The complete generation commits before its checkpoint: a crash
        // between the two writes re-syncs conservatively rather than
        // skipping changes (ADR-0072 sync rule 1). An unchanged generation
        // is already on disk. The first one is always written, so an empty
        // collection has a cache too.
        try await requireRegistered(source)
        if merged != current || cursor == nil {
            try await eventStore.saveEvents(
                merged,
                for: source.id,
                collectionID: collection.id
            )
        }
        try await requireRegistered(source)
        try await cursorStore.saveCursor(
            PIMSyncCursor(
                collectionID: collection.id,
                token: result.nextCursorToken,
                completedAt: now()
            ),
            for: source.id
        )
        return (result.events.count, result.removedItemKeys.count)
    }

    /// The user can remove the source while the provider answers. Nothing may be stored for it after that.
    private func requireRegistered(_ source: PIMSource) async throws {
        guard try await coordinator.source(id: source.id) != nil else { throw PIMEventSyncServiceError.unknownSource }
    }

    /// Drops cached records an incoming item supersedes by identity:
    /// a server-side rename reports the item at a new href while the
    /// dead-href copy stays cached (see `PIMSyncItemIdentity`).
    private func droppingStaleHrefs(
        in merged: [PIMEvent],
        incoming: [PIMEvent]
    ) -> [PIMEvent] {
        var liveKeys: [PIMSyncItemIdentity: Set<String>] = [:]
        for event in incoming {
            guard let uid = event.uid else { continue }
            liveKeys[
                PIMSyncItemIdentity(
                    uid: uid,
                    recurrenceID: event.recurrenceID
                ),
                default: []
            ].insert(event.providerItemKey)
        }
        guard !liveKeys.isEmpty else { return merged }
        return merged.filter { event in
            guard let uid = event.uid,
                  let keys = liveKeys[
                      PIMSyncItemIdentity(
                          uid: uid,
                          recurrenceID: event.recurrenceID
                      )
                  ]
            else { return true }
            return keys.contains(event.providerItemKey)
        }
    }

    /// Runs the provider adapter with one full-resync retry when the
    /// stored cursor was rejected (ADR-0072 sync rule 2).
    private func runSync(
        collection: PIMCollection,
        source: PIMSource,
        cursorToken: String?,
        cachedVersions: [String: String]
    ) async throws -> PIMEventSyncResult {
        do {
            return try await adapterSync(
                collection: collection,
                source: source,
                cursorToken: cursorToken,
                cachedVersions: cachedVersions
            )
        } catch PIMEventSyncError.cursorExpired {
            guard cursorToken != nil else { throw PIMEventSyncError.cursorExpired }
            return try await adapterSync(
                collection: collection,
                source: source,
                cursorToken: nil,
                cachedVersions: cachedVersions
            )
        }
    }

    /// Reads one collection, or only `itemKey` and its series when set.
    private func adapterSync(
        collection: PIMCollection,
        source: PIMSource,
        cursorToken: String?,
        cachedVersions: [String: String],
        itemKey: String? = nil
    ) async throws -> PIMEventSyncResult {
        let windowStart = now().addingTimeInterval(-windowPast)
        let windowEnd = now().addingTimeInterval(windowFuture)
        switch source.provider {
        case .google:
            guard let accountID = source.linkedAccountID else {
                throw PIMEventSyncServiceError.missingCredential
            }
            guard let googleAccessToken else {
                throw PIMEventSyncServiceError.googleAuthorizationUnavailable
            }
            let token = try await googleAccessToken(accountID)
            if let itemKey {
                return try await PIMEventSyncResult(events: googleSync.currentEvents(
                    itemKey: itemKey,
                    collection: collection,
                    source: source,
                    accessToken: token
                ))
            }
            return try await googleSync.syncCollection(
                collection,
                source: source,
                cursorToken: cursorToken,
                windowStart: windowStart,
                windowEnd: windowEnd,
                accessToken: token
            )
        case .calDAV:
            guard let account = source.credentialAccount,
                  let credential = try await credentials.credential(
                      for: account
                  )
            else {
                throw PIMEventSyncServiceError.missingCredential
            }
            if let itemKey {
                return try await PIMEventSyncResult(events: davSync.currentEvents(
                    itemKey: itemKey,
                    collection: collection,
                    source: source,
                    credential: credential
                ))
            }
            return try await davSync.syncCollection(
                collection,
                source: source,
                cursorToken: cursorToken,
                cachedVersions: cachedVersions,
                windowStart: windowStart,
                windowEnd: windowEnd,
                credential: credential
            )
        case .cardDAV:
            throw PIMEventSyncServiceError.unsupportedKind
        }
    }
}
