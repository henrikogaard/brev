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

/// Provider-neutral task write path (ADR-0072 #12).
///
/// Create, update, delete, and move dispatch on the source's provider —
/// Google via the `tasks` REST resource, CalDAV via PUT/DELETE on the
/// collection URL — behind one capability check: a write runs only when
/// the source's `enabledCapabilities` carries `.write` *and* the
/// target collection is not read-only. Preconditions ride every
/// mutation (Google `If-Match` etag, CalDAV `If-Match` /
/// `If-None-Match`) so a stale edit surfaces as `conflict` instead
/// of overwriting a newer remote change.
///
/// Ordering and parenting are capability fields: Google mutates them
/// through `tasks.move`, CalDAV through the VTODO properties
/// `X-APPLE-SORT-ORDER` and `RELATED-TO;RELTYPE=PARENT` on a normal
/// update. Cross-collection moves are a delete+create on both
/// providers — Google Tasks cannot move between lists.
///
/// After a successful write the local cache updates in place — the next
/// sync reconciles the provider's canonical record
/// (`rawPayload` included).
public actor PIMTaskWriteService {
    /// Errors surfaced by the write path.
    public enum WriteError: Error, Sendable, Hashable, LocalizedError {
        /// The source lacks the write capability or the collection is
        /// read-only — the UI should never have offered the action.
        case notWritable
        /// The source record has no usable credential path.
        case missingCredential
        /// The remote changed since the cached copy — reload and re-ask.
        case conflict
        /// The credential was rejected or lacks the write scope.
        case authenticationRequired
        /// The provider answered with a status or body Brev cannot use.
        case invalidResponse
        /// Connectivity or an unspecified transport failure.
        case transportFailed
        /// The provider is not served by this write path.
        case unsupportedProvider

        public var errorDescription: String? {
            switch self {
            case .notWritable:
                String(
                    localized:
                    "This task list is read-only.",
                    bundle: .module
                )
            case .missingCredential:
                String(
                    localized:
                    "The source has no stored credential. Reconnect it first.",
                    bundle: .module
                )
            case .conflict:
                String(
                    localized:
                    "This task changed on the server. Sync, then try again.",
                    bundle: .module
                )
            case .authenticationRequired:
                String(
                    localized:
                    "Editing needs a fresh grant. Reconnect the source in Settings.",
                    bundle: .module
                )
            case .invalidResponse:
                String(
                    localized:
                    "The provider returned a response Brev could not use.",
                    bundle: .module
                )
            case .transportFailed:
                String(
                    localized:
                    "The server could not be reached. Check the connection and try again.",
                    bundle: .module
                )
            case .unsupportedProvider:
                String(
                    localized:
                    "This source does not support editing.",
                    bundle: .module
                )
            }
        }
    }

    private let coordinator: PIMSourceCoordinator
    private let collectionStore: any PIMCollectionStore
    private let taskStore: any PIMTaskStore
    private let credentials: any CalDAVCredentialStore
    private let googleWriter: GoogleTaskWriter
    private let davWriter: PIMDAVTaskWriter
    /// Optional offline write queue; when provided, transport-unreachable writes
    /// apply optimistically to the local cache and enqueue for FIFO replay.
    public nonisolated let offlineQueue: PIMOfflineWriteQueue?
    /// Resolves a Google access token for a linked mail account ID —
    /// injected by the session so this package stays provider-agnostic.
    private let googleAccessToken: (@Sendable (String) async throws -> String)?
    private let now: () -> Date
    private let localTimeZone: @Sendable () -> TimeZone

    public init(
        coordinator: PIMSourceCoordinator,
        collectionStore: any PIMCollectionStore,
        taskStore: any PIMTaskStore,
        credentials: any CalDAVCredentialStore,
        googleWriter: GoogleTaskWriter = GoogleTaskWriter(),
        davWriter: PIMDAVTaskWriter = PIMDAVTaskWriter(),
        offlineQueue: PIMOfflineWriteQueue? = nil,
        googleAccessToken: (@Sendable (String) async throws -> String)? = nil,
        now: @escaping () -> Date = Date.init,
        localTimeZone: @escaping @Sendable () -> TimeZone = { .current }
    ) {
        self.coordinator = coordinator
        self.collectionStore = collectionStore
        self.taskStore = taskStore
        self.credentials = credentials
        self.googleWriter = googleWriter
        self.davWriter = davWriter
        self.offlineQueue = offlineQueue
        self.googleAccessToken = googleAccessToken
        self.now = now
        self.localTimeZone = localTimeZone
    }

    // MARK: - Capability

    /// Whether a write may run: the source carries the `.write`
    /// capability and the collection is not read-only. Provider
    /// support is checked separately — CardDAV sources never reach
    /// the task write path. nonisolated: a pure function of the two
    /// records, so UI code can gate affordances without an await.
    public nonisolated func canWrite(
        source: PIMSource,
        collection: PIMCollection
    ) -> Bool {
        source.kind == .tasks && collection.kind == .tasks && collection.sourceID == source.id
            && source.status != .disconnected && source.enabledCapabilities.contains(.write)
            && !collection.isReadOnly
            && [PIMSourceProvider.google, .calDAV].contains(source.provider)
    }

    private func canWrite(_ task: PIMTask, in collection: PIMCollection, source: PIMSource) -> Bool {
        task.sourceID == source.id && task.collectionID == collection.id && canWrite(source: source, collection: collection)
    }

    /// The writable collections on a source — the editor's target list.
    public func writableCollections(
        for sourceID: PIMSource.ID
    ) async throws -> [PIMCollection] {
        guard let source = try await coordinator.source(id: sourceID)
        else { return [] }
        let collections = try await collectionStore.collections(
            for: sourceID
        )
        return collections.filter {
            canWrite(source: source, collection: $0)
        }
    }

    // MARK: - Create

    /// Creates a task in a writable collection and stores the
    /// provider-assigned record in the cache. The new UID is generated
    /// here — callers never invent one.
    @discardableResult
    public func create(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMTask {
        guard canWrite(task, in: collection, source: source) else {
            throw WriteError.notWritable
        }
        do {
            return try await performCreate(
                task,
                in: collection,
                source: source,
                supersedingLocalID: nil
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            let operationID = UUID()
            let pendingKey = PIMOfflineWriteOperation.makeOfflinePendingKey(
                operationID: operationID
            )
            let uid = task.uid ?? "\(UUID().uuidString)@brev"
            var optimistic = PIMTask(
                id: PIMTask.makeID(
                    collectionID: collection.id,
                    providerItemKey: pendingKey
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: pendingKey,
                providerVersion: nil,
                uid: uid,
                title: task.title,
                notes: task.notes,
                due: task.due,
                dueIsDateOnly: task.isDueDateOnly,
                completedAt: task.completedAt,
                status: task.status,
                position: task.position,
                parentKey: task.parentKey,
                links: task.links,
                rawPayload: task.rawPayload,
                providerUpdatedAt: task.providerUpdatedAt,
                syncedAt: now()
            )
            optimistic.dueIsDateOnly = task.isDueDateOnly
            if source.provider == .google {
                Self.normalizeGoogleDueForWrite(&optimistic, localTimeZone: localTimeZone())
            }
            try await store(optimistic, in: collection)
            try await offlineQueue.enqueue(
                PIMOfflineWriteOperation(
                    id: operationID,
                    sourceID: source.id,
                    payload: .createTask(task: optimistic, collection: collection),
                    localItemID: optimistic.id,
                    itemTitle: optimistic.title ?? "",
                    createdAt: now()
                )
            )
            return optimistic
        }
    }

    private func performCreate(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource,
        supersedingLocalID: PIMTask.ID?
    ) async throws -> PIMTask {
        var draft = task
        switch source.provider {
        case .google:
            Self.normalizeGoogleDueForWrite(&draft, localTimeZone: localTimeZone())
            let token = try await googleToken(for: source)
            let result = try await mapGoogleError {
                try await googleWriter.insert(
                    draft,
                    into: collection,
                    accessToken: token
                )
            }
            draft.providerItemKey = result.taskID
            draft.providerVersion = result.etag
            if let item = result.item {
                draft.position = item.position
                draft.parentKey = item.parent
                draft.completedAt = Self.parseRFC3339(item.completed)
                    ?? draft.completedAt
                draft.providerUpdatedAt = Self.parseRFC3339(item.updated)
                if let raw = Self.encodeGoogleRawPayload(item) {
                    draft.rawPayload = raw
                }
            }
            Self.applyGoogleCanonicalDue(
                from: result.item,
                to: &draft,
                localTimeZone: localTimeZone()
            )
        case .calDAV:
            if draft.uid == nil {
                draft.uid = "\(UUID().uuidString)@brev"
            }
            draft.dueIsDateOnly = draft.isDueDateOnly
            let credential = try await davCredential(for: source)
            let ics = PIMTaskICSWriter.vcalendar(
                for: draft,
                dtstamp: now()
            )
            let result = try await mapDAVError {
                try await davWriter.create(
                    draft,
                    ics: ics,
                    in: collection,
                    credential: credential
                )
            }
            draft.providerItemKey = result.resourceURL.absoluteString
            draft.providerVersion = result.etag
            draft.rawPayload = ics
        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
        // id/sourceID/collectionID are immutable identity — re-anchor
        // the stored record onto the provider-assigned key via the
        // memberwise init rather than mutating the draft in place.
        var stored = PIMTask(
            id: PIMTask.makeID(
                collectionID: collection.id,
                providerItemKey: draft.providerItemKey
            ),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: draft.providerItemKey,
            providerVersion: draft.providerVersion,
            uid: draft.uid ?? draft.providerItemKey,
            title: draft.title,
            notes: draft.notes,
            due: draft.due,
            dueIsDateOnly: draft.dueIsDateOnly,
            completedAt: draft.completedAt,
            status: draft.status,
            position: draft.position,
            parentKey: draft.parentKey,
            links: draft.links,
            rawPayload: draft.rawPayload,
            providerUpdatedAt: draft.providerUpdatedAt,
            syncedAt: now()
        )
        stored.dueIsDateOnly = draft.isDueDateOnly
        try await store(stored, in: collection, superseding: supersedingLocalID)
        return stored
    }

    // MARK: - Update

    /// Replaces the writable fields of a cached task under its stored
    /// version precondition. Returns the updated cache record.
    ///
    /// Callers may hold a copy older than the last sync, so the write
    /// re-resolves the target through the cache (same contract as
    /// `PIMEventWriteService`). The etag/href the provider sees always
    /// comes from the synced record; a remote change sync has not
    /// merged still conflicts.
    @discardableResult
    public func update(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMTask {
        guard canWrite(task, in: collection, source: source) else {
            throw WriteError.notWritable
        }
        var target = task
        let stored = try await storedRecord(
            matching: task,
            in: collection
        )
        if let stored {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        let preservedTaskFields = Self.unchangedTaskFields(
            candidate: target,
            comparedTo: stored,
            provider: source.provider,
            localTimeZone: localTimeZone()
        )
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(target.providerItemKey) {
            return try await enqueueOptimisticUpdate(
                target,
                supersedingID: task.id,
                in: collection,
                source: source,
                preservedUnchangedTaskFields: preservedTaskFields,
                queue: offlineQueue
            )
        }
        do {
            return try await performUpdate(
                target,
                in: collection,
                source: source,
                supersedingID: task.id
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            return try await enqueueOptimisticUpdate(
                target,
                supersedingID: task.id,
                in: collection,
                source: source,
                preservedUnchangedTaskFields: preservedTaskFields,
                queue: offlineQueue
            )
        }
    }

    private func enqueueOptimisticUpdate(
        _ target: PIMTask,
        supersedingID: PIMTask.ID,
        in collection: PIMCollection,
        source: PIMSource,
        preservedUnchangedTaskFields: Set<PIMOfflinePreservedTaskField>,
        queue: PIMOfflineWriteQueue
    ) async throws -> PIMTask {
        var optimistic = target
        optimistic.dueIsDateOnly = optimistic.isDueDateOnly
        if source.provider == .google {
            Self.normalizeGoogleDueForWrite(&optimistic, localTimeZone: localTimeZone())
        }
        optimistic.syncedAt = now()
        let record = reanchored(optimistic, in: collection)
        try await store(record, in: collection, superseding: supersedingID)
        try await queue.enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .updateTask(task: record, collection: collection),
                localItemID: record.id,
                itemTitle: record.title ?? "",
                createdAt: now(),
                preservedUnchangedTaskFields: preservedUnchangedTaskFields
            )
        )
        return record
    }

    private func performUpdate(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource,
        supersedingID: PIMTask.ID?
    ) async throws -> PIMTask {
        var updated = task
        switch source.provider {
        case .google:
            Self.normalizeGoogleDueForWrite(&updated, localTimeZone: localTimeZone())
            let token = try await googleToken(for: source)
            let result = try await mapGoogleError {
                try await googleWriter.patch(
                    updated,
                    in: collection,
                    accessToken: token
                )
            }
            updated.providerVersion = result.etag
            if let item = result.item {
                // Patch responses carry the full resource — refresh the
                // provider-owned fields so a server-side completion
                // timestamp resolves in place.
                updated.position = item.position
                updated.parentKey = item.parent
                updated.completedAt = Self.parseRFC3339(item.completed)
                    ?? updated.completedAt
                updated.providerUpdatedAt = Self.parseRFC3339(item.updated)
                if let raw = Self.encodeGoogleRawPayload(item) {
                    updated.rawPayload = raw
                }
            }
            Self.applyGoogleCanonicalDue(
                from: result.item,
                to: &updated,
                localTimeZone: localTimeZone()
            )
        case .calDAV:
            updated.dueIsDateOnly = updated.isDueDateOnly
            let credential = try await davCredential(for: source)
            let ics = PIMTaskICSWriter.vcalendar(
                for: updated,
                dtstamp: now()
            )
            let result = try await mapDAVError {
                try await davWriter.update(
                    updated,
                    ics: ics,
                    in: collection,
                    credential: credential
                )
            }
            updated.providerVersion = result.etag
            updated.rawPayload = ics
        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
        updated.syncedAt = now()
        let record = reanchored(updated, in: collection)
        try await store(
            record,
            in: collection,
            superseding: supersedingID
        )
        return record
    }

    // MARK: - Reorder / reparent

    /// Reorders or reparents a task inside its collection.
    ///
    /// Google routes through `tasks.move` with provider task IDs;
    /// `parent`/`previous` nil leaves that axis unchanged. CalDAV
    /// has no move verb — the caller updates `position` or
    /// `parentKey` on the record and calls `update`, so this path
    /// applies those fields as a normal conditional replace.
    @discardableResult
    public func move(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource,
        parent: String?,
        previous: String?
    ) async throws -> PIMTask {
        guard canWrite(task, in: collection, source: source) else {
            throw WriteError.notWritable
        }
        var target = task
        if let stored = try await storedRecord(
            matching: task,
            in: collection
        ) {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(target.providerItemKey) {
            return try await enqueueOptimisticMove(
                target,
                supersedingID: task.id,
                in: collection,
                source: source,
                parent: parent,
                previous: previous,
                queue: offlineQueue
            )
        }
        do {
            return try await performMove(
                target,
                in: collection,
                source: source,
                parent: parent,
                previous: previous,
                supersedingID: task.id
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            return try await enqueueOptimisticMove(
                target,
                supersedingID: task.id,
                in: collection,
                source: source,
                parent: parent,
                previous: previous,
                queue: offlineQueue
            )
        }
    }

    private func enqueueOptimisticMove(
        _ target: PIMTask,
        supersedingID: PIMTask.ID,
        in collection: PIMCollection,
        source: PIMSource,
        parent: String?,
        previous: String?,
        queue: PIMOfflineWriteQueue
    ) async throws -> PIMTask {
        var optimistic = target
        optimistic.parentKey = parent ?? optimistic.parentKey
        optimistic.dueIsDateOnly = optimistic.isDueDateOnly
        if source.provider == .google {
            Self.normalizeGoogleDueForWrite(&optimistic, localTimeZone: localTimeZone())
        }
        optimistic.syncedAt = now()
        let record = reanchored(optimistic, in: collection)
        try await store(record, in: collection, superseding: supersedingID)
        try await queue.enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .moveTask(
                    task: record,
                    parent: parent,
                    previous: previous,
                    collection: collection
                ),
                localItemID: record.id,
                itemTitle: record.title ?? "",
                createdAt: now()
            )
        )
        return record
    }

    private func performMove(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource,
        parent: String?,
        previous: String?,
        supersedingID: PIMTask.ID?
    ) async throws -> PIMTask {
        var updated = task
        switch source.provider {
        case .google:
            let token = try await googleToken(for: source)
            let result = try await mapGoogleError {
                try await googleWriter.move(
                    updated,
                    in: collection,
                    parent: parent,
                    previous: previous,
                    accessToken: token
                )
            }
            updated.providerVersion = result.etag
            if let item = result.item {
                updated.position = item.position
                updated.parentKey = item.parent
                updated.completedAt = Self.parseRFC3339(item.completed)
                    ?? updated.completedAt
                updated.providerUpdatedAt = Self.parseRFC3339(item.updated)
                if let raw = Self.encodeGoogleRawPayload(item) {
                    updated.rawPayload = raw
                }
            }
            Self.applyGoogleCanonicalDue(
                from: result.item,
                to: &updated,
                localTimeZone: localTimeZone()
            )
        case .calDAV:
            updated.dueIsDateOnly = updated.isDueDateOnly
            let credential = try await davCredential(for: source)
            let ics = PIMTaskICSWriter.vcalendar(
                for: updated,
                dtstamp: now()
            )
            let result = try await mapDAVError {
                try await davWriter.update(
                    updated,
                    ics: ics,
                    in: collection,
                    credential: credential
                )
            }
            updated.providerVersion = result.etag
            updated.rawPayload = ics
        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
        updated.syncedAt = now()
        let record = reanchored(updated, in: collection)
        try await store(
            record,
            in: collection,
            superseding: supersedingID
        )
        return record
    }

    // MARK: - Cross-collection move

    /// Moves a task to another collection on the same source. Neither
    /// provider has a cross-list move: the write is a create in the
    /// target followed by a delete in the origin. A create failure
    /// leaves the task untouched; a delete failure after a successful
    /// create throws `conflict` so the caller re-syncs rather than
    /// keeping a silent duplicate.
    @discardableResult
    public func move(
        _ task: PIMTask,
        to target: PIMCollection,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMTask {
        guard canWrite(task, in: collection, source: source),
              canWrite(source: source, collection: target)
        else {
            throw WriteError.notWritable
        }
        let stored = try await storedRecord(matching: task, in: collection)
        var resolvedTask = task
        if let stored {
            resolvedTask.providerItemKey = stored.providerItemKey
            resolvedTask.providerVersion = stored.providerVersion
        }
        let originIDs = [task.id, stored?.id, resolvedTask.id].compactMap { $0 }
        let originLocalItemID = stored?.id ?? resolvedTask.id
        let preservedTaskFields = Self.unchangedTaskFields(
            candidate: resolvedTask,
            comparedTo: stored,
            provider: source.provider,
            localTimeZone: localTimeZone()
        )
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(resolvedTask.providerItemKey) {
            return try await enqueueOptimisticCrossCollectionMove(
                resolvedTask,
                originIDs: originIDs,
                originLocalItemID: originLocalItemID,
                to: target,
                from: collection,
                source: source,
                preservedUnchangedTaskFields: preservedTaskFields,
                queue: offlineQueue
            )
        }
        do {
            return try await performCrossCollectionMove(
                resolvedTask,
                to: target,
                in: collection,
                source: source,
                supersedingTargetID: nil,
                extraOriginIDs: [task.id, stored?.id].compactMap { $0 }
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            return try await enqueueOptimisticCrossCollectionMove(
                resolvedTask,
                originIDs: originIDs,
                originLocalItemID: originLocalItemID,
                to: target,
                from: collection,
                source: source,
                preservedUnchangedTaskFields: preservedTaskFields,
                queue: offlineQueue
            )
        }
    }

    private func enqueueOptimisticCrossCollectionMove(
        _ resolvedTask: PIMTask,
        originIDs: [PIMTask.ID],
        originLocalItemID: String,
        to target: PIMCollection,
        from collection: PIMCollection,
        source: PIMSource,
        preservedUnchangedTaskFields: Set<PIMOfflinePreservedTaskField>,
        queue: PIMOfflineWriteQueue
    ) async throws -> PIMTask {
        let operationID = UUID()
        let pendingKey = PIMOfflineWriteOperation.makeOfflinePendingKey(
            operationID: operationID
        )
        var queuedTask = resolvedTask
        queuedTask.dueIsDateOnly = resolvedTask.isDueDateOnly
        if source.provider == .google {
            Self.normalizeGoogleDueForWrite(&queuedTask, localTimeZone: localTimeZone())
        }
        var optimistic = PIMTask(
            id: PIMTask.makeID(
                collectionID: target.id,
                providerItemKey: pendingKey
            ),
            sourceID: source.id,
            collectionID: target.id,
            providerItemKey: pendingKey,
            providerVersion: nil,
            uid: "\(UUID().uuidString)@brev",
            title: queuedTask.title,
            notes: queuedTask.notes,
            due: queuedTask.due,
            dueIsDateOnly: queuedTask.dueIsDateOnly,
            completedAt: queuedTask.completedAt,
            status: queuedTask.status,
            position: nil,
            parentKey: nil,
            links: queuedTask.links,
            rawPayload: nil,
            providerUpdatedAt: queuedTask.providerUpdatedAt,
            syncedAt: now()
        )
        optimistic.dueIsDateOnly = queuedTask.dueIsDateOnly
        try await store(optimistic, in: target)
        try await removeFromCache(
            ids: originIDs,
            sourceID: source.id,
            collectionID: collection.id
        )
        try await queue.enqueue(
            PIMOfflineWriteOperation(
                id: operationID,
                sourceID: source.id,
                payload: .moveTaskCollection(
                    task: queuedTask,
                    to: target,
                    from: collection
                ),
                localItemID: optimistic.id,
                originLocalItemID: originLocalItemID,
                itemTitle: queuedTask.title ?? "",
                createdAt: now(),
                preservedUnchangedTaskFields: preservedUnchangedTaskFields
            )
        )
        return optimistic
    }

    private func performCrossCollectionMove(
        _ task: PIMTask,
        to target: PIMCollection,
        in collection: PIMCollection,
        source: PIMSource,
        supersedingTargetID: PIMTask.ID?,
        extraOriginIDs: [PIMTask.ID]
    ) async throws -> PIMTask {
        // A fresh record in the target: provider identity fields reset,
        // user-facing fields carry over. Parent links are list-scoped
        // on Google and UID-scoped on DAV — a moved task re-roots.
        var draft = task
        draft.dueIsDateOnly = task.isDueDateOnly
        draft.uid = nil
        draft.providerItemKey = ""
        draft.providerVersion = nil
        draft.parentKey = nil
        draft.position = nil
        let created = try await performCreate(
            draft,
            in: target,
            source: source,
            supersedingLocalID: supersedingTargetID
        )
        do {
            try await performDelete(
                task,
                extraRemovedIDs: extraOriginIDs,
                in: collection,
                source: source
            )
        } catch {
            throw WriteError.conflict
        }
        return created
    }

    // MARK: - Delete

    /// Deletes a cached task remotely, then removes it from the cache.
    /// A remote 404 still clears the local record — the desired end
    /// state already held.
    public func delete(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws {
        guard canWrite(task, in: collection, source: source) else {
            throw WriteError.notWritable
        }
        // Same staleness contract as update: the remote delete and its
        // precondition address the synced record, not the caller's
        // possibly older copy.
        let stored = try await storedRecord(
            matching: task,
            in: collection
        )
        var target = task
        if let stored {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(target.providerItemKey) {
            try await removeFromCache(
                ids: [task.id, stored?.id, target.id].compactMap { $0 },
                sourceID: source.id,
                collectionID: collection.id
            )
            try await offlineQueue.enqueue(
                PIMOfflineWriteOperation(
                    sourceID: source.id,
                    payload: .deleteTask(task: target, collection: collection),
                    localItemID: target.id,
                    itemTitle: target.title ?? "",
                    createdAt: now()
                )
            )
            return
        }
        do {
            try await performDelete(
                target,
                extraRemovedIDs: [task.id, stored?.id].compactMap { $0 },
                in: collection,
                source: source
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            try await removeFromCache(
                ids: [task.id, stored?.id, target.id].compactMap { $0 },
                sourceID: source.id,
                collectionID: collection.id
            )
            try await offlineQueue.enqueue(
                PIMOfflineWriteOperation(
                    sourceID: source.id,
                    payload: .deleteTask(task: target, collection: collection),
                    localItemID: target.id,
                    itemTitle: target.title ?? "",
                    createdAt: now()
                )
            )
        }
    }

    private func performDelete(
        _ target: PIMTask,
        extraRemovedIDs: [PIMTask.ID],
        in collection: PIMCollection,
        source: PIMSource
    ) async throws {
        switch source.provider {
        case .google:
            let token = try await googleToken(for: source)
            try await mapGoogleError {
                try await googleWriter.delete(
                    target,
                    in: collection,
                    accessToken: token
                )
            }
        case .calDAV:
            let credential = try await davCredential(for: source)
            try await mapDAVError {
                try await davWriter.delete(
                    target,
                    in: collection,
                    credential: credential
                )
            }
        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
        var removedIDs = extraRemovedIDs
        removedIDs.append(target.id)
        removedIDs.append(
            PIMTask.makeID(
                collectionID: collection.id,
                providerItemKey: target.providerItemKey
            )
        )
        try await removeFromCache(
            ids: removedIDs,
            sourceID: source.id,
            collectionID: collection.id
        )
    }

    private func removeFromCache(
        ids: [PIMTask.ID],
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws {
        var remaining = try await taskStore.tasks(
            for: sourceID,
            collectionID: collectionID
        )
        remaining.removeAll { ids.contains($0.id) }
        try await taskStore.saveTasks(
            remaining,
            for: sourceID,
            collectionID: collectionID
        )
    }

    // MARK: - Offline replay

    /// Replays queued task writes for `sourceID` in strict FIFO order.
    @discardableResult
    public func replayPendingWrites(
        for sourceID: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary {
        guard let offlineQueue else { return PIMOfflineWriteReplaySummary() }
        return await offlineQueue.replayPendingWrites(for: sourceID) { op, context in
            await self.replayOperation(op, context: context)
        }
    }

    /// Replays queued task writes across all tasks sources.
    @discardableResult
    public func replayAllPendingWrites() async -> PIMOfflineWriteReplaySummary {
        guard offlineQueue != nil else { return PIMOfflineWriteReplaySummary() }
        let sources = await (try? coordinator.allSources()) ?? []
        var total = PIMOfflineWriteReplaySummary()
        for source in sources where source.kind == .tasks {
            let sub = await replayPendingWrites(for: source.id)
            total.merge(sub)
        }
        return total
    }

    /// Executes one queued task operation during FIFO replay.
    func replayOperation(
        _ operation: PIMOfflineWriteOperation,
        context: PIMOfflineWriteReplayContext
    ) async -> PIMOfflineWriteReplayOutcome {
        do {
            guard let source = try await coordinator.source(id: operation.sourceID) else {
                return .conflicted(
                    reason: .rejectedByServer,
                    message: WriteError.notWritable.errorDescription ?? ""
                )
            }
            switch operation.payload {
            case .createTask(let task, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                let created = try await performCreate(
                    task,
                    in: collection,
                    source: source,
                    supersedingLocalID: operation.localItemID
                )
                return .succeeded(
                    rekeyedItemKey: created.providerItemKey,
                    updatedVersion: created.providerVersion,
                    canonicalTaskState: PIMOfflineChainedTaskState(task: created)
                )

            case .updateTask(var task, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                var staleID: PIMTask.ID? = task.id
                if let rekeyed = context.rekeyedItemKey {
                    task.providerItemKey = rekeyed
                    task.providerVersion = context.updatedVersion
                } else if let updatedVersion = context.updatedVersion {
                    task.providerVersion = updatedVersion
                } else if context.resolveLatestPrecondition,
                          let stored = try await storedRecord(matching: task, in: collection) {
                    task.providerItemKey = stored.providerItemKey
                    task.providerVersion = stored.providerVersion
                    staleID = stored.id
                }
                context.canonicalTaskState?.applying(
                    to: &task,
                    preservedFields: operation.preservedUnchangedTaskFields
                )
                if let latestStored = try await storedRecord(matching: task, in: collection) {
                    PIMOfflineChainedTaskState(task: latestStored).applying(
                        to: &task,
                        preservedFields: operation.preservedUnchangedTaskFields
                    )
                }
                let saved = try await performUpdate(
                    task,
                    in: collection,
                    source: source,
                    supersedingID: staleID
                )
                return .succeeded(
                    rekeyedItemKey: saved.providerItemKey,
                    updatedVersion: saved.providerVersion,
                    canonicalTaskState: PIMOfflineChainedTaskState(task: saved)
                )

            case .moveTask(var task, let parent, let previous, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                var staleID: PIMTask.ID? = task.id
                if let rekeyed = context.rekeyedItemKey {
                    task.providerItemKey = rekeyed
                    task.providerVersion = context.updatedVersion
                } else if let updatedVersion = context.updatedVersion {
                    task.providerVersion = updatedVersion
                } else if context.resolveLatestPrecondition,
                          let stored = try await storedRecord(matching: task, in: collection) {
                    task.providerItemKey = stored.providerItemKey
                    task.providerVersion = stored.providerVersion
                    staleID = stored.id
                }
                let allTaskFields = Set(PIMOfflinePreservedTaskField.allCases)
                context.canonicalTaskState?.applying(to: &task, preservedFields: allTaskFields)
                if let latestStored = try await storedRecord(matching: task, in: collection) {
                    PIMOfflineChainedTaskState(task: latestStored).applying(
                        to: &task,
                        preservedFields: allTaskFields
                    )
                }
                let saved = try await performMove(
                    task,
                    in: collection,
                    source: source,
                    parent: parent,
                    previous: previous,
                    supersedingID: staleID
                )
                return .succeeded(
                    rekeyedItemKey: saved.providerItemKey,
                    updatedVersion: saved.providerVersion,
                    canonicalTaskState: PIMOfflineChainedTaskState(task: saved)
                )

            case .moveTaskCollection(var task, let target, let origin):
                guard canWrite(task, in: origin, source: source),
                      canWrite(source: source, collection: target)
                else {
                    throw WriteError.notWritable
                }
                var extraOriginIDs = [task.id]
                if let rekeyed = context.rekeyedItemKey {
                    task.providerItemKey = rekeyed
                    task.providerVersion = context.updatedVersion
                } else if let updatedVersion = context.updatedVersion {
                    task.providerVersion = updatedVersion
                } else if context.resolveLatestPrecondition,
                          let stored = try await storedRecord(matching: task, in: origin) {
                    task.providerItemKey = stored.providerItemKey
                    task.providerVersion = stored.providerVersion
                    extraOriginIDs.append(stored.id)
                }
                context.canonicalTaskState?.applying(
                    to: &task,
                    preservedFields: operation.preservedUnchangedTaskFields
                )
                if let latestStored = try await storedRecord(matching: task, in: origin) {
                    PIMOfflineChainedTaskState(task: latestStored).applying(
                        to: &task,
                        preservedFields: operation.preservedUnchangedTaskFields
                    )
                }
                let created = try await performCrossCollectionMove(
                    task,
                    to: target,
                    in: origin,
                    source: source,
                    supersedingTargetID: operation.localItemID,
                    extraOriginIDs: extraOriginIDs
                )
                return .succeeded(
                    rekeyedItemKey: created.providerItemKey,
                    updatedVersion: created.providerVersion,
                    canonicalTaskState: PIMOfflineChainedTaskState(task: created)
                )

            case .deleteTask(var task, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                var extraIDs = [operation.localItemID, task.id]
                if let rekeyed = context.rekeyedItemKey {
                    task.providerItemKey = rekeyed
                    task.providerVersion = context.updatedVersion
                } else if let updatedVersion = context.updatedVersion {
                    task.providerVersion = updatedVersion
                } else if context.resolveLatestPrecondition,
                          let stored = try await storedRecord(matching: task, in: collection) {
                    task.providerItemKey = stored.providerItemKey
                    task.providerVersion = stored.providerVersion
                    extraIDs.append(stored.id)
                }
                try await performDelete(
                    task,
                    extraRemovedIDs: extraIDs,
                    in: collection,
                    source: source
                )
                return .succeeded()

            default:
                return .conflicted(
                    reason: .rejectedByServer,
                    message: WriteError.unsupportedProvider.errorDescription ?? ""
                )
            }
        } catch {
            return Self.mapReplayError(error)
        }
    }

    private static func mapReplayError(_ error: any Error) -> PIMOfflineWriteReplayOutcome {
        if PIMOfflineWriteErrorClassifier.shouldQueueOffline(error) {
            return .deferred(
                errorMessage: (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            )
        }
        if let writeError = error as? WriteError {
            switch writeError {
            case .conflict:
                return .conflicted(
                    reason: .preconditionFailed,
                    message: writeError.errorDescription ?? error.localizedDescription
                )
            case .authenticationRequired, .missingCredential:
                return .pausedForAuthentication(
                    errorMessage: writeError.errorDescription ?? error.localizedDescription
                )
            case .notWritable, .invalidResponse, .unsupportedProvider:
                return .conflicted(
                    reason: .rejectedByServer,
                    message: writeError.errorDescription ?? error.localizedDescription
                )
            case .transportFailed:
                return .deferred(
                    errorMessage: writeError.errorDescription ?? error.localizedDescription
                )
            }
        }
        return .conflicted(
            reason: .rejectedByServer,
            message: error.localizedDescription
        )
    }

    // MARK: - Cache

    /// Inserts or replaces the record inside its collection's cached
    /// task list — the sync engine owns full-generation saves, so the
    /// write path patches the single record instead. `superseding` names
    /// the caller's earlier record id when the write re-keyed onto a
    /// renamed href: that stale row goes away with the patch.
    private func store(
        _ task: PIMTask,
        in collection: PIMCollection,
        superseding staleID: PIMTask.ID? = nil
    ) async throws {
        var tasks = try await taskStore.tasks(
            for: task.sourceID,
            collectionID: collection.id
        )
        if let staleID, staleID != task.id {
            tasks.removeAll { $0.id == staleID }
        }
        if let index = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[index] = task
        } else {
            tasks.append(task)
        }
        try await taskStore.saveTasks(
            tasks,
            for: task.sourceID,
            collectionID: collection.id
        )
    }

    /// The freshest cached record for the item a caller wants to
    /// write — by propagated provider key first (so chained offline
    /// replay resolves the canonical destination record even when
    /// `id` and `uid` still hold the optimistic placeholder), else by
    /// record id, else by uid so an href the server renamed still
    /// resolves. nil when the cache holds nothing matching, e.g. a
    /// remote delete sync has not merged.
    private func storedRecord(
        matching task: PIMTask,
        in collection: PIMCollection
    ) async throws -> PIMTask? {
        let tasks = try await taskStore.tasks(
            for: task.sourceID,
            collectionID: collection.id
        )
        if !task.providerItemKey.isEmpty {
            let canonicalID = PIMTask.makeID(
                collectionID: collection.id,
                providerItemKey: task.providerItemKey
            )
            if let byProviderKey = tasks.first(where: {
                $0.id == canonicalID || $0.providerItemKey == task.providerItemKey
            }) {
                return byProviderKey
            }
        }
        if let exact = tasks.first(where: { $0.id == task.id }) {
            return exact
        }
        guard let uid = task.uid else { return nil }
        return tasks.first { $0.uid == uid }
    }

    /// Re-anchors the record onto the provider key the write actually
    /// targeted — the id embeds the href, so a key re-resolution needs
    /// a rebuilt identity rather than a mutation.
    private func reanchored(
        _ task: PIMTask,
        in collection: PIMCollection
    ) -> PIMTask {
        let id = PIMTask.makeID(
            collectionID: collection.id,
            providerItemKey: task.providerItemKey
        )
        guard id != task.id else { return task }
        var copy = PIMTask(
            id: id,
            sourceID: task.sourceID,
            collectionID: collection.id,
            providerItemKey: task.providerItemKey,
            providerVersion: task.providerVersion,
            uid: task.uid,
            title: task.title,
            notes: task.notes,
            due: task.due,
            dueIsDateOnly: task.isDueDateOnly,
            completedAt: task.completedAt,
            status: task.status,
            position: task.position,
            parentKey: task.parentKey,
            links: task.links,
            rawPayload: task.rawPayload,
            providerUpdatedAt: task.providerUpdatedAt,
            syncedAt: task.syncedAt
        )
        copy.dueIsDateOnly = task.isDueDateOnly
        return copy
    }

    /// Returns every writable content field that `candidate` left unchanged
    /// relative to `stored` under `provider`'s normalization rules so offline
    /// replay preserves canonical updates produced by earlier queued operations.
    private static func unchangedTaskFields(
        candidate: PIMTask,
        comparedTo stored: PIMTask?,
        provider: PIMSourceProvider,
        localTimeZone: TimeZone
    ) -> Set<PIMOfflinePreservedTaskField> {
        guard let stored else { return [] }
        var fields: Set<PIMOfflinePreservedTaskField> = []
        if candidate.title == stored.title {
            fields.insert(.title)
        }
        if candidate.notes == stored.notes {
            fields.insert(.notes)
        }
        if hasUnchangedDue(
            candidate: candidate,
            comparedTo: stored,
            provider: provider,
            localTimeZone: localTimeZone
        ) {
            fields.insert(.due)
        }
        // Treat completion status and completion timestamp atomically so an
        // explicit status change never inherits an earlier deferred completedAt
        // (or vice versa).
        if candidate.status == stored.status && candidate.completedAt == stored.completedAt {
            fields.insert(.status)
            fields.insert(.completedAt)
        }
        if candidate.links == stored.links {
            fields.insert(.links)
        }
        return fields
    }

    /// True when `candidate` leaves the deadline unchanged relative to `stored`
    /// under `provider`'s normalization rules.
    private static func hasUnchangedDue(
        candidate: PIMTask,
        comparedTo stored: PIMTask?,
        provider: PIMSourceProvider,
        localTimeZone: TimeZone
    ) -> Bool {
        guard let stored else { return false }
        if provider == .google {
            var lhs = candidate
            var rhs = stored
            normalizeGoogleDueForWrite(&lhs, localTimeZone: localTimeZone)
            normalizeGoogleDueForWrite(&rhs, localTimeZone: localTimeZone)
            return lhs.due == rhs.due && lhs.isDueDateOnly == rhs.isDueDateOnly
        }
        return candidate.due == stored.due && candidate.isDueDateOnly == stored.isDueDateOnly
    }

    /// Normalizes a task's `due` into Google Tasks' floating UTC-midnight representation
    /// before sending to Google or persisting optimistically offline.
    ///
    /// - Already date-only tasks (`task.isDueDateOnly == true`) preserve their floating UTC
    ///   calendar day untouched so non-UTC zones never shift an existing Google due date.
    /// - Timed local deadlines (`task.isDueDateOnly == false`) preserve the user's selected
    ///   Gregorian calendar day in `localTimeZone` before encoding as midnight UTC (e.g.
    ///   Dec 12 17:00 PST encodes as `2026-12-12T00:00:00.000Z`, not Dec 13).
    private static func normalizeGoogleDueForWrite(
        _ task: inout PIMTask,
        localTimeZone: TimeZone
    ) {
        guard let due = task.due else {
            task.dueIsDateOnly = false
            return
        }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        if task.isDueDateOnly {
            task.due = utc.startOfDay(for: due)
            task.dueIsDateOnly = true
            return
        }
        var localGregorian = Calendar(identifier: .gregorian)
        localGregorian.timeZone = localTimeZone
        let localDayComponents = localGregorian.dateComponents([.year, .month, .day], from: due)
        task.due = utc.date(from: localDayComponents) ?? utc.startOfDay(for: due)
        task.dueIsDateOnly = true
    }

    /// Normalizes a Google Tasks cached record to Google's date-only `due` semantics:
    /// when Google returned a canonical `Task` resource (`item != nil`), that resource is
    /// authoritative — a present `due` adopts Google's midnight-UTC date (`dueIsDateOnly = true`),
    /// while an omitted `due` clears any obsolete local deadline (`due = nil`, `dueIsDateOnly = false`).
    /// Only when no canonical resource is present (`item == nil`) does it fall back to preserving
    /// the selected local calendar day as midnight UTC.
    private static func applyGoogleCanonicalDue(
        from item: GoogleTaskSync.TaskItem?,
        to task: inout PIMTask,
        localTimeZone: TimeZone
    ) {
        if let item {
            if let canonicalDue = parseRFC3339(item.due) {
                task.due = canonicalDue
                task.dueIsDateOnly = true
            } else {
                task.due = nil
                task.dueIsDateOnly = false
            }
            return
        }
        normalizeGoogleDueForWrite(&task, localTimeZone: localTimeZone)
    }

    private static func encodeGoogleRawPayload(_ item: GoogleTaskSync.TaskItem) -> String? {
        guard let data = try? JSONEncoder().encode(item),
              let raw = String(data: data, encoding: .utf8)
        else { return nil }
        return raw
    }

    // MARK: - Credentials

    private func googleToken(for source: PIMSource) async throws -> String {
        guard let accountID = source.linkedAccountID,
              let googleAccessToken
        else { throw WriteError.missingCredential }
        return try await googleAccessToken(accountID)
    }

    private func davCredential(
        for source: PIMSource
    ) async throws -> CalDAVCredential {
        guard let account = source.credentialAccount,
              let credential = try await credentials.credential(
                  for: account
              )
        else { throw WriteError.missingCredential }
        return credential
    }

    // MARK: - Error mapping

    private func mapGoogleError<T>(
        _ work: () async throws -> T
    ) async throws -> T {
        do {
            return try await work()
        } catch let error as GoogleTaskWriter.WriteError {
            switch error {
            case .authenticationRequired:
                throw WriteError.authenticationRequired
            case .conflict:
                throw WriteError.conflict
            case .invalidResponse:
                throw WriteError.invalidResponse
            case .transportFailed:
                throw WriteError.transportFailed
            }
        }
    }

    private func mapDAVError<T>(
        _ work: () async throws -> T
    ) async throws -> T {
        do {
            return try await work()
        } catch let error as PIMDAVTaskWriter.WriteError {
            switch error {
            case .authenticationRequired:
                throw WriteError.authenticationRequired
            case .conflict:
                throw WriteError.conflict
            case .invalidResponse:
                throw WriteError.invalidResponse
            case .transportFailed:
                throw WriteError.transportFailed
            case .invalidCollection:
                throw WriteError.invalidResponse
            }
        }
    }

    // MARK: - Dates

    /// RFC 3339 with optional fractional seconds — the Tasks API's
    /// timestamp form.
    private static func parseRFC3339(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [
            .withInternetDateTime, .withFractionalSeconds,
        ]
        if let date = withFractional.date(from: raw) { return date }
        return ISO8601DateFormatter().date(from: raw)
    }
}
