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
                    "Brev has no saved sign-in for this account. Connect the account again in Settings → Accounts.",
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
                    "Brev no longer has permission to make changes here. Connect the account again in Settings → Accounts.",
                    bundle: .module
                )
            case .invalidResponse:
                String(
                    localized:
                    "The server sent an answer Brev couldn't use.",
                    bundle: .module
                )
            case .transportFailed:
                String(
                    localized:
                    "Brev couldn't reach the server. Check the connection and try again.",
                    bundle: .module
                )
            case .unsupportedProvider:
                String(
                    localized:
                    "Brev can't change anything in this account.",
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
        var task = task
        // A replay finds its own earlier attempt by this UID.
        if source.provider == .calDAV { task.uid = task.uid ?? "\(UUID().uuidString)@brev" }
        do {
            return try await performCreate(
                task,
                in: collection,
                source: source,
                supersedingLocalID: nil,
                existing: .conflict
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
            // Queued first, so the list never shows a task that nothing will send.
            try await enqueueCreate(
                PIMOfflineWriteOperation(
                    id: operationID,
                    sourceID: source.id,
                    payload: .createTask(task: optimistic, collection: collection),
                    localItemID: optimistic.id,
                    itemTitle: optimistic.title ?? "",
                    createdAt: now()
                ),
                after: error, source: source, queue: offlineQueue
            )
            try await store(optimistic, in: collection)
            return optimistic
        }
    }

    /// Queues a create or list move that failed with `error`. Google Tasks cannot look up an
    /// earlier attempt, so one that may have got through waits for the user instead.
    private func enqueueCreate(
        _ operation: PIMOfflineWriteOperation,
        after error: (any Error)?,
        source: PIMSource,
        queue: PIMOfflineWriteQueue
    ) async throws {
        if source.provider == .google, let error, PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error) {
            try await queue.hold(operation, after: error)
        } else {
            try await queue.enqueue(operation)
        }
    }

    private func performCreate(
        _ task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource,
        supersedingLocalID: PIMTask.ID?,
        existing policy: PIMExistingItemPolicy,
        copying document: String? = nil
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
            let copy = document.flatMap {
                PIMTaskICSWriter.mergedCalendar(for: draft, into: $0, replacementUID: draft.uid, dtstamp: now())
            }
            // A list move deletes the original next, so a copy without the rest of it is no copy.
            if document != nil, copy == nil { throw WriteError.conflict }
            let ics = copy?.ics ?? PIMTaskICSWriter.vcalendar(
                for: draft,
                dtstamp: now()
            )
            let result: PIMDAVTaskWriter.WriteResult
            do {
                result = try await mapDAVError {
                    try await davWriter.create(
                        draft,
                        ics: ics,
                        in: collection,
                        credential: credential
                    )
                }
            } catch WriteError.conflict where policy == .adoptSameUID {
                // An earlier attempt got through. Use what it saved.
                let saved = try await mapDAVError {
                    try await davWriter.existing(draft, in: collection, credential: credential)
                }
                let parsed = saved.map { ICSParser.parseTasks(from: $0.body) } ?? []
                guard let saved, parsed.allSatisfy({ $0.uid == draft.uid }),
                      let index = PIMTaskICSWriter.editedComponent(for: draft, in: parsed)
                else { throw WriteError.conflict }
                return try await storeResource(
                    (saved.body, index), href: saved.resourceURL.absoluteString, etag: saved.etag,
                    in: collection, source: source, superseding: supersedingLocalID
                )
            }
            if let copy {
                return try await storeResource(
                    copy, href: result.resourceURL.absoluteString, etag: result.etag,
                    in: collection, source: source, superseding: supersedingLocalID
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
            in: collection, source: source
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
                stored: stored,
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
                stored: stored,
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
                stored: stored,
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
        stored: PIMTask?,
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
        let before = try await taskStore.tasks(for: source.id, collectionID: collection.id)
        let (record, queued) = try await storeOptimistic(
            optimistic, stored: stored, in: collection, source: source, superseding: supersedingID
        )
        try await enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .updateTask(task: queued, collection: collection),
                localItemID: record.id,
                itemTitle: record.title ?? "",
                createdAt: now(),
                preservedUnchangedTaskFields: preservedUnchangedTaskFields
            ),
            in: queue, orRestore: before, in: collection
        )
        return record
    }

    /// Queues a change that the list already shows. When that fails, nothing would ever send it, so the list
    /// goes back to `before`.
    private func enqueue(
        _ operation: PIMOfflineWriteOperation,
        in queue: PIMOfflineWriteQueue,
        orRestore before: [PIMTask],
        in collection: PIMCollection
    ) async throws {
        do {
            try await queue.enqueue(operation)
        } catch {
            try? await taskStore.saveTasks(before, for: operation.sourceID, collectionID: collection.id)
            throw error
        }
    }

    private func performUpdate(
        _ task: PIMTask,
        stored: PIMTask?,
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
            return try await performDAVUpdate(
                updated, stored: stored, in: collection, source: source, superseding: supersedingID
            )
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

    /// Puts the edit inside the stored object, so properties Brev does not read reach the server unchanged.
    private func performDAVUpdate(
        _ task: PIMTask,
        stored: PIMTask?,
        in collection: PIMCollection,
        source: PIMSource,
        superseding staleID: PIMTask.ID?
    ) async throws -> PIMTask {
        var updated = task
        updated.dueIsDateOnly = updated.isDueDateOnly
        let credential = try await davCredential(for: source)
        let document = try await document(for: task, stored: stored, credential: credential)
        guard let merged = PIMTaskICSWriter.mergedCalendar(for: updated, into: document, dtstamp: now())
        else { throw WriteError.conflict }
        let result = try await mapDAVError {
            try await davWriter.update(updated, ics: merged.ics, in: collection, credential: credential)
        }
        return try await storeResource(
            merged, href: task.providerItemKey, etag: result.etag,
            in: collection, source: source, superseding: staleID
        )
    }

    /// The object to edit: the cached one when it has the version this write expects,
    /// otherwise the one captured with the edit.
    private static func document(for task: PIMTask, stored: PIMTask?) -> String? {
        guard let stored, stored.providerVersion == task.providerVersion, let raw = stored.rawPayload
        else { return task.rawPayload }
        return raw
    }

    /// The object to edit. A change that was queued before its task was sent comes without one, so it is read
    /// from the server. Writing the task without its object would replace everything else in there.
    private func document(for task: PIMTask, stored: PIMTask?, credential: CalDAVCredential) async throws -> String {
        if let document = Self.document(for: task, stored: stored) { return document }
        let saved = try await mapDAVError {
            try await davWriter.object(at: PIMDAVTaskWriter.hrefURL(for: task), credential: credential)
        }
        guard let saved, task.providerVersion == nil || task.providerVersion == saved.etag else { throw WriteError.conflict }
        return saved.body
    }

    /// Shows an offline edit in the cache. The queued copy keeps the object the edit started
    /// from, so replay can tell the user's changes from later ones on the server.
    private func storeOptimistic(
        _ task: PIMTask,
        stored: PIMTask?,
        in collection: PIMCollection,
        source: PIMSource,
        superseding staleID: PIMTask.ID
    ) async throws -> (record: PIMTask, queued: PIMTask) {
        var queued = reanchored(task, in: collection)
        if source.provider == .calDAV, let document = Self.document(for: task, stored: stored),
           let merged = PIMTaskICSWriter.mergedCalendar(for: task, into: document, dtstamp: now()) {
            queued.rawPayload = task.rawPayload ?? document
            let record = try await storeResource(
                merged, href: task.providerItemKey, etag: task.providerVersion,
                in: collection, source: source, superseding: staleID
            )
            return (record, queued)
        }
        try await store(queued, in: collection, superseding: staleID)
        return (queued, queued)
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
        let stored = try await storedRecord(
            matching: task,
            in: collection, source: source
        )
        if let stored {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(target.providerItemKey) {
            return try await enqueueOptimisticMove(
                target,
                stored: stored,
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
                stored: stored,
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
                stored: stored,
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
        stored: PIMTask?,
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
        let before = try await taskStore.tasks(for: source.id, collectionID: collection.id)
        let (record, queued) = try await storeOptimistic(
            optimistic, stored: stored, in: collection, source: source, superseding: supersedingID
        )
        try await enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .moveTask(
                    task: queued,
                    parent: parent,
                    previous: previous,
                    collection: collection
                ),
                localItemID: record.id,
                itemTitle: record.title ?? "",
                createdAt: now()
            ),
            in: queue, orRestore: before, in: collection
        )
        return record
    }

    private func performMove(
        _ task: PIMTask,
        stored: PIMTask?,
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
            return try await performDAVUpdate(
                updated, stored: stored, in: collection, source: source, superseding: supersedingID
            )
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
        guard target.id != collection.id, target.providerKey != collection.providerKey else {
            throw WriteError.notWritable
        }
        guard let stored = try await storedRecord(matching: task, in: collection, source: source),
              stored.providerVersion == task.providerVersion else { throw WriteError.conflict }
        var resolvedTask = task
        resolvedTask.providerItemKey = stored.providerItemKey
        resolvedTask.rawPayload = task.rawPayload ?? stored.rawPayload
        let originIDs = [task.id, stored.id]
        let originLocalItemID = stored.id
        let preservedTaskFields = Self.unchangedTaskFields(
            candidate: resolvedTask,
            comparedTo: stored,
            provider: source.provider,
            localTimeZone: localTimeZone()
        )
        let operationID = UUID()
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(resolvedTask.providerItemKey) {
            return try await enqueueOptimisticCrossCollectionMove(
                resolvedTask,
                operationID: operationID,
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
            let created = try await copyForMove(
                resolvedTask, operationID: operationID, stored: stored, to: target, in: collection, source: source,
                supersedingTargetID: nil
            )
            do {
                try await validateMoveSource(resolvedTask, in: collection, source: source)
                try await performDelete(
                    resolvedTask, extraRemovedIDs: originIDs, in: collection, source: source, isMoveCleanup: true
                )
            } catch {
                // The destination already exists. Never enqueue the entire move on a delete failure.
                throw WriteError.conflict
            }
            return created
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            return try await enqueueOptimisticCrossCollectionMove(
                resolvedTask,
                operationID: operationID,
                after: error,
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
        operationID: UUID,
        after error: (any Error)? = nil,
        originIDs: [PIMTask.ID],
        originLocalItemID: String,
        to target: PIMCollection,
        from collection: PIMCollection,
        source: PIMSource,
        preservedUnchangedTaskFields: Set<PIMOfflinePreservedTaskField>,
        queue: PIMOfflineWriteQueue
    ) async throws -> PIMTask {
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
            recurrenceID: queuedTask.recurrenceID,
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
        try await enqueueCreate(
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
            ),
            after: error, source: source, queue: queue
        )
        try await store(optimistic, in: target)
        try await removeFromCache(
            ids: originIDs,
            sourceID: source.id,
            collectionID: collection.id
        )
        return optimistic
    }

    /// The UID of the copy a list move makes. Every attempt uses the same one, so a repeat finds
    /// the copy that an earlier attempt saved.
    private static func copyUID(_ operationID: UUID) -> String {
        "\(operationID.uuidString)@brev"
    }

    private func validateMoveSource(
        _ task: PIMTask, in collection: PIMCollection, source: PIMSource, replay: Bool = false
    ) async throws {
        guard let version = task.providerVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !version.isEmpty, version != "*", !PIMOfflineWriteOperation.isOfflinePendingKey(task.providerItemKey)
        else { throw WriteError.conflict }
        // Optimistic moves evict the source before replay. If sync restored it, it must still match.
        guard let stored = try await storedRecord(matching: task, in: collection, source: source) else {
            if replay { return }
            throw WriteError.conflict
        }
        guard stored.providerItemKey == task.providerItemKey, stored.providerVersion == task.providerVersion,
              stored.uid == task.uid else { throw WriteError.conflict }
    }

    private func copyForMove(
        _ task: PIMTask,
        operationID: UUID,
        stored: PIMTask?,
        to target: PIMCollection,
        in collection: PIMCollection,
        source: PIMSource,
        supersedingTargetID: PIMTask.ID?
    ) async throws -> PIMTask {
        guard target.id != collection.id, target.providerKey != collection.providerKey else { throw WriteError.notWritable }
        try await validateMoveSource(task, in: collection, source: source, replay: supersedingTargetID != nil)
        var document: String?
        if source.provider == .calDAV {
            document = try await self.document(for: task, stored: stored, credential: davCredential(for: source))
        }
        // A fresh record in the target: provider identity fields reset,
        // user-facing fields carry over. Parent links are list-scoped
        // on Google and UID-scoped on DAV — a moved task re-roots.
        var draft = task
        draft.dueIsDateOnly = task.isDueDateOnly
        draft.uid = source.provider == .calDAV ? Self.copyUID(operationID) : nil
        draft.providerItemKey = ""
        draft.providerVersion = nil
        draft.parentKey = nil
        draft.position = nil
        return try await performCreate(
            draft,
            in: target,
            source: source,
            supersedingLocalID: supersedingTargetID,
            existing: .adoptSameUID,
            copying: document
        )
    }

    // MARK: - Delete

    /// Deletes a cached task remotely, then removes it from the cache.
    /// A remote 404 still clears the local record — the desired end
    /// state already held.
    ///
    /// A changed occurrence of a repeating CalDAV task shares its object with the
    /// series, so only that occurrence is removed from the object. When Brev cannot
    /// find it there, this throws `conflict` and deletes nothing.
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
        let recurrenceID = source.provider == .calDAV ? task.recurrenceID : nil
        let stored = try await storedRecord(
            matching: task,
            in: collection, source: source, anyComponent: recurrenceID != nil
        )
        var target = task
        if let stored {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(target.providerItemKey) {
            try await offlineQueue.enqueue(
                PIMOfflineWriteOperation(
                    sourceID: source.id,
                    payload: .deleteTask(task: target, collection: collection),
                    localItemID: target.id,
                    itemTitle: target.title ?? "",
                    createdAt: now()
                )
            )
            try await removeFromCache(
                ids: [task.id, stored?.id, target.id].compactMap { $0 },
                sourceID: source.id,
                collectionID: collection.id
            )
            return
        }
        do {
            if let recurrenceID {
                _ = try await performDelete(
                    occurrence: recurrenceID, of: target, stored: stored, in: collection, source: source
                )
            } else {
                try await performDelete(
                    target,
                    extraRemovedIDs: [task.id, stored?.id].compactMap { $0 },
                    in: collection,
                    source: source
                )
            }
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            let before = try await taskStore.tasks(for: source.id, collectionID: collection.id)
            if let recurrenceID {
                // Without the stored object there is no telling what this delete would leave.
                guard let document = stored?.rawPayload else { throw error }
                try await storeRemoval(
                    Self.removing(recurrenceID, of: target, from: document, dtstamp: now()),
                    of: target, etag: target.providerVersion, in: collection, source: source
                )
            } else {
                try await removeFromCache(
                    ids: [task.id, stored?.id, target.id].compactMap { $0 },
                    sourceID: source.id,
                    collectionID: collection.id
                )
            }
            try await enqueue(
                PIMOfflineWriteOperation(
                    sourceID: source.id,
                    payload: .deleteTask(task: target, collection: collection),
                    localItemID: target.id,
                    itemTitle: target.title ?? "",
                    createdAt: now()
                ),
                in: offlineQueue, orRestore: before, in: collection
            )
        }
    }

    private func performDelete(
        _ target: PIMTask,
        extraRemovedIDs: [PIMTask.ID],
        in collection: PIMCollection,
        source: PIMSource,
        isMoveCleanup: Bool = false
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
            collectionID: collection.id,
            matching: isMoveCleanup ? target : nil
        )
    }

    /// Writes the stored object back without one changed occurrence, and returns its new ETag.
    private func performDelete(
        occurrence recurrenceID: Date,
        of task: PIMTask,
        stored: PIMTask?,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> String? {
        let credential = try await davCredential(for: source)
        var target = task
        // This copy can be older than the version, which follows the changes that were queued before the delete.
        target.rawPayload = nil
        let document = try await document(for: target, stored: stored, credential: credential)
        let rest = try Self.removing(recurrenceID, of: target, from: document, dtstamp: now())
        let etag = try await mapDAVError {
            guard !rest.isEmpty else {
                try await davWriter.delete(target, in: collection, credential: credential)
                return nil as String?
            }
            return try await davWriter.update(target, ics: rest.ics, in: collection, credential: credential).etag
        }
        try await storeRemoval(rest, of: target, etag: etag, in: collection, source: source)
        return etag
    }

    private static func removing(
        _ recurrenceID: Date, of task: PIMTask, from document: String, dtstamp: Date
    ) throws -> (ics: String, isEmpty: Bool) {
        guard let rest = PIMTaskICSWriter.removingOccurrence(
            recurrenceID, uid: task.uid, from: document, dtstamp: dtstamp
        ) else { throw WriteError.conflict }
        return rest
    }

    /// Caches what deleting an occurrence of `task` left of its object.
    private func storeRemoval(
        _ rest: (ics: String, isEmpty: Bool),
        of task: PIMTask,
        etag: String?,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws {
        try await storeObject(
            rest.isEmpty ? nil : rest.ics, href: task.providerItemKey, etag: etag,
            in: collection, source: source, superseding: nil
        )
    }

    private func removeFromCache(
        ids: [PIMTask.ID],
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID,
        matching original: PIMTask? = nil
    ) async throws {
        var remaining = try await taskStore.tasks(
            for: sourceID,
            collectionID: collectionID
        )
        remaining.removeAll { cached in
            guard let original else { return ids.contains(cached.id) }
            // Sync can replace the source while the conditional DELETE is in flight.
            return cached.providerItemKey == original.providerItemKey && cached.uid == original.uid
                && cached.providerVersion == original.providerVersion
        }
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
            // Brev quit before the answer to an earlier attempt.
            if operation.isSending, source.provider == .google { throw PIMWriteInterruption.outcomeUnknown }
            switch operation.payload {
            case .createTask(let task, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                let created = try await performCreate(
                    task,
                    in: collection,
                    source: source,
                    supersedingLocalID: operation.localItemID,
                    existing: .adoptSameUID
                )
                return .succeeded(
                    rekeyedItemKey: created.providerItemKey,
                    updatedVersion: created.providerVersion,
                    canonicalTaskState: PIMOfflineChainedTaskState(task: created)
                )

            case .updateTask(let task, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                let (targetTask, staleID, stored) = try await replayTarget(
                    task, in: collection, source: source, context: context,
                    preservedFields: operation.preservedUnchangedTaskFields
                )
                let saved = try await performUpdate(
                    targetTask,
                    stored: stored,
                    in: collection,
                    source: source,
                    supersedingID: staleID
                )
                return .succeeded(
                    rekeyedItemKey: saved.providerItemKey,
                    updatedVersion: saved.providerVersion,
                    canonicalTaskState: PIMOfflineChainedTaskState(task: saved)
                )

            case .moveTask(let task, let parent, let previous, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                let (targetTask, staleID, stored) = try await replayTarget(
                    task, in: collection, source: source, context: context,
                    preservedFields: Set(PIMOfflinePreservedTaskField.allCases)
                )
                let saved = try await performMove(
                    targetTask,
                    stored: stored,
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

            case .moveTaskCollection(let task, let target, let origin):
                guard canWrite(task, in: origin, source: source),
                      canWrite(source: source, collection: target)
                else {
                    throw WriteError.notWritable
                }
                let (targetTask, _, stored) = try await replayTarget(
                    task, in: origin, source: source, context: context,
                    preservedFields: operation.preservedUnchangedTaskFields, allowRetryRebase: false
                )
                let created = try await copyForMove(
                    targetTask, operationID: operation.id, stored: stored, to: target, in: origin, source: source,
                    supersedingTargetID: operation.localItemID
                )
                return .taskCopied(original: targetTask, created: created)

            case .deleteTask(let task, let collection):
                guard canWrite(task, in: collection, source: source) else {
                    throw WriteError.notWritable
                }
                if operation.isMoveCleanup {
                    try await validateMoveSource(task, in: collection, source: source, replay: true)
                    try await performDelete(task, extraRemovedIDs: [], in: collection, source: source, isMoveCleanup: true)
                    return .succeeded()
                }
                let recurrenceID = source.provider == .calDAV ? task.recurrenceID : nil
                let (targetTask, staleID, stored) = try await replayTarget(
                    task, in: collection, source: source, context: context,
                    preservedFields: [], anyComponent: recurrenceID != nil
                )
                if let recurrenceID {
                    return try await .succeeded(updatedVersion: performDelete(
                        occurrence: recurrenceID, of: targetTask, stored: stored, in: collection, source: source
                    ))
                }
                try await performDelete(
                    targetTask,
                    extraRemovedIDs: [operation.localItemID, task.id, staleID],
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
            if operation.payload.createsItem, PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error),
               await (try? coordinator.source(id: operation.sourceID))?.provider == .google {
                // Google Tasks cannot tell whether this attempt got through, so do not repeat it.
                return .conflicted(reason: .outcomeUnknown, message: error.localizedDescription)
            }
            return Self.mapReplayError(error, of: operation)
        }
    }

    private static func mapReplayError(
        _ error: any Error,
        of operation: PIMOfflineWriteOperation
    ) -> PIMOfflineWriteReplayOutcome {
        if let deferral = PIMOfflineWriteErrorClassifier.deferral(for: error, of: operation) { return deferral }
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

    /// Caches every task of a CalDAV resource as the server now stores it, and returns the edited one.
    private func storeResource(
        _ merged: (ics: String, index: Int),
        href: String,
        etag: String?,
        in collection: PIMCollection,
        source: PIMSource,
        superseding staleID: PIMTask.ID?
    ) async throws -> PIMTask {
        try await storeObject(
            merged.ics, href: href, etag: etag, in: collection, source: source, superseding: staleID
        )[merged.index]
    }

    /// Replaces the cached tasks of a CalDAV resource with those in `ics`, or with none when it is gone.
    @discardableResult
    private func storeObject(
        _ ics: String?,
        href: String,
        etag: String?,
        in collection: PIMCollection,
        source: PIMSource,
        superseding staleID: PIMTask.ID?
    ) async throws -> [PIMTask] {
        var records = ics.map {
            PIMDAVTaskSync.records(from: $0, href: href, etag: etag, collection: collection, source: source)
        } ?? []
        for index in records.indices {
            records[index].syncedAt = now()
        }
        var tasks = try await taskStore.tasks(for: source.id, collectionID: collection.id)
        let isReplaced = { (task: PIMTask) in task.providerItemKey == href || task.id == staleID }
        let position = tasks.firstIndex(where: isReplaced) ?? tasks.endIndex
        tasks.removeAll(where: isReplaced)
        tasks.insert(contentsOf: records, at: position)
        try await taskStore.saveTasks(tasks, for: source.id, collectionID: collection.id)
        return records
    }

    /// A preceding cross-list move supplies a new UID. Apply it before comparing
    /// the cached item, but keep the queued ETag unless the user chose Retry.
    ///
    /// - Parameter anyComponent: Whether any task of the same object will do. A deleted
    ///   occurrence is no longer in the cache, but the rest of its series is.
    private func replayTarget(
        _ pending: PIMTask,
        in collection: PIMCollection,
        source: PIMSource,
        context: PIMOfflineWriteReplayContext,
        preservedFields: Set<PIMOfflinePreservedTaskField>,
        allowRetryRebase: Bool = true,
        anyComponent: Bool = false
    ) async throws -> (task: PIMTask, staleID: PIMTask.ID, stored: PIMTask?) {
        var task = pending
        if let key = context.rekeyedItemKey {
            task.providerItemKey = key
            task.providerVersion = context.updatedVersion
        } else if let version = context.updatedVersion {
            task.providerVersion = version
        }
        context.canonicalTaskState?.applying(to: &task, preservedFields: preservedFields)
        guard let stored = try await storedRecord(
            matching: task, in: collection, source: source, anyComponent: anyComponent
        ) else {
            return (task, pending.id, nil)
        }
        PIMOfflineChainedTaskState(task: stored).applying(to: &task, preservedFields: preservedFields)
        let retry = allowRetryRebase && context.resolveLatestPrecondition
            && context.rekeyedItemKey == nil && context.updatedVersion == nil
        if try retry || (source.provider == .calDAV && task.canReplayRename(to: stored, conflict: WriteError.conflict)) {
            task.providerItemKey = stored.providerItemKey
            task.providerVersion = stored.providerVersion
            return (task, stored.id, stored)
        }
        return (task, pending.id, stored)
    }

    private func storedRecord(
        matching task: PIMTask,
        in collection: PIMCollection,
        source: PIMSource,
        anyComponent: Bool = false
    ) async throws -> PIMTask? {
        let tasks = try await taskStore.tasks(
            for: task.sourceID,
            collectionID: collection.id
        )
        if source.provider == .calDAV {
            return try task.matchingDAVRecord(in: tasks, conflict: WriteError.conflict) {
                anyComponent || $0.recurrenceID == task.recurrenceID
            }
        }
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
            recurrenceID: task.recurrenceID,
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
