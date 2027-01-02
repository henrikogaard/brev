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

/// Provider-neutral event write path (ADR-0072 #7).
///
/// Create, update, and delete dispatch on the source's provider —
/// Google via the `events` REST resource, CalDAV via PUT/DELETE on the
/// collection URL — behind one capability check: a write runs only when
/// the source's `enabledCapabilities` carries `.write` *and* the
/// target collection is not read-only. Preconditions ride every
/// mutation (Google `If-Match` etag, CalDAV `If-Match` /
/// `If-None-Match`) so a stale edit surfaces as `conflict` instead
/// of overwriting a newer remote change.
///
/// After a successful write the local cache updates in place — the next
/// sync reconciles the provider's canonical record
/// (`rawPayload` included).
public actor PIMEventWriteService {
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
        /// Another account's calendar could not get the changed or deleted dates of the repeating
        /// event. Nothing was sent.
        case moveLosesOccurrences
        /// Another account's calendar could not get everything in the event. Nothing was sent.
        case moveLosesDetails
        /// An earlier change to the event is still queued or rejected, so the server does not have the
        /// event as the user sees it. Nothing was sent.
        case unsentChanges
        /// The copy in the other calendar is complete, but the original changed or could not be deleted.
        case originalKept
        /// The event is deleted, or it never got to the server. Nothing was changed.
        case eventGone
        /// The repeating event does not have the date of a change that waited. Nothing was changed.
        case occurrenceGone

        public var errorDescription: String? {
            switch self {
            case .notWritable:
                String(
                    localized:
                    "This calendar is read-only.",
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
                    "This event changed on the server. Sync, then try again.",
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
            case .moveLosesOccurrences:
                String(
                    localized:
                    "Some dates of this repeating event were changed or deleted, and Brev can't move them to this calendar. The event stays where it is.",
                    bundle: .module
                )
            case .moveLosesDetails:
                String(
                    localized:
                    "This event has details that Brev can't move to this calendar, such as guests, files or a video call. The event stays where it is.",
                    bundle: .module
                )
            case .unsentChanges:
                String(
                    localized:
                    "Earlier changes to this event are not sent yet. Try to move it again when they are.",
                    bundle: .module
                )
            case .originalKept:
                String(
                    localized:
                    "The event was copied, but the original couldn't be deleted. It is now in both calendars.",
                    bundle: .module
                )
            case .eventGone:
                String(
                    localized:
                    "This event was deleted or never reached the server, so it can't be changed.",
                    bundle: .module
                )
            case .occurrenceGone:
                String(
                    localized:
                    "This repeating event no longer has the date you changed, so the change can't be made.",
                    bundle: .module
                )
            }
        }
    }

    private let coordinator: PIMSourceCoordinator
    private let collectionStore: any PIMCollectionStore
    private let eventStore: any PIMEventStore
    private let credentials: any CalDAVCredentialStore
    private let googleWriter: GoogleCalendarEventWriter
    private let davWriter: PIMDAVEventWriter
    /// Optional offline write queue; when provided, transport-unreachable writes
    /// apply optimistically to the local cache and enqueue for FIFO replay.
    public nonisolated let offlineQueue: PIMOfflineWriteQueue?
    /// Resolves a Google access token for a linked mail account ID —
    /// injected by the session so this package stays provider-agnostic.
    private let googleAccessToken: (@Sendable (String) async throws -> String)?
    private let now: () -> Date
    /// How long Google can hold up a save that waits for an answer.
    private let answerLimit: Duration

    public init(
        coordinator: PIMSourceCoordinator,
        collectionStore: any PIMCollectionStore,
        eventStore: any PIMEventStore,
        credentials: any CalDAVCredentialStore,
        googleWriter: GoogleCalendarEventWriter = GoogleCalendarEventWriter(),
        davWriter: PIMDAVEventWriter = PIMDAVEventWriter(),
        offlineQueue: PIMOfflineWriteQueue? = nil,
        googleAccessToken: (@Sendable (String) async throws -> String)? = nil,
        now: @escaping () -> Date = Date.init,
        answerLimit: Duration = .seconds(10)
    ) {
        self.coordinator = coordinator
        self.collectionStore = collectionStore
        self.eventStore = eventStore
        self.credentials = credentials
        self.googleWriter = googleWriter
        self.davWriter = davWriter
        self.offlineQueue = offlineQueue
        self.googleAccessToken = googleAccessToken
        self.now = now
        self.answerLimit = answerLimit
    }

    // MARK: - Capability

    /// Whether a write may run: the source carries the `.write`
    /// capability and the collection is not read-only. Provider
    /// support is checked separately — CardDAV sources never reach
    /// the event write path. nonisolated: a pure function of the two
    /// records, so UI code can gate affordances without an await.
    public nonisolated func canWrite(
        source: PIMSource,
        collection: PIMCollection
    ) -> Bool {
        source.kind == .calendar && collection.kind == .calendar && collection.sourceID == source.id
            && source.status != .disconnected && source.enabledCapabilities.contains(.write)
            && !collection.isReadOnly
            && [PIMSourceProvider.google, .calDAV].contains(source.provider)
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

    /// Creates the destination of a moved occurrence or a series split. A queued create
    /// cannot authorize deleting or shortening the original event.
    ///
    /// When the answer is lost, the event is looked up before this fails, so
    /// that trying again does not leave a second copy.
    public func createConfirmed(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        guard canWrite(source: source, collection: collection) else { throw WriteError.notWritable }
        return try await performCreate(
            event, in: collection, source: source, supersedingLocalID: nil, existing: .adoptSameContent
        )
    }

    /// Creates an event in a writable collection and stores the
    /// provider-assigned record in the cache. The new UID is generated
    /// here — callers never invent one.
    @discardableResult
    public func create(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        guard canWrite(source: source, collection: collection) else {
            throw WriteError.notWritable
        }
        let uid = event.uid ?? "\(UUID().uuidString)@brev"
        var draft = event
        draft.uid = uid
        do {
            return try await performCreate(
                draft,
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
            let optimistic = PIMEvent(
                id: PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: pendingKey,
                    recurrenceID: draft.recurrenceID
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: pendingKey,
                providerVersion: nil,
                uid: uid,
                summary: draft.summary,
                eventDescription: draft.eventDescription,
                location: draft.location,
                start: draft.start,
                end: draft.end,
                isAllDay: draft.isAllDay,
                timeZoneIdentifier: draft.timeZoneIdentifier,
                status: draft.status,
                organizer: draft.organizer,
                attendees: draft.attendees,
                reminders: draft.reminders,
                conferenceURL: draft.conferenceURL,
                conference: draft.conference,
                attachments: draft.attachments,
                recurrenceRule: draft.recurrenceRule,
                recurrenceID: draft.recurrenceID,
                rawPayload: source.provider == .google ? googleWriter.payload(forNew: draft) : draft.rawPayload,
                providerUpdatedAt: draft.providerUpdatedAt,
                syncedAt: now(),
                recurrenceDescriptor: Self.resolvedDescriptor(for: draft),
                seriesMasterItemKey: draft.seriesMasterItemKey
            )
            // Queued first, so the calendar never shows an event that nothing will send.
            try await offlineQueue.enqueue(
                PIMOfflineWriteOperation(
                    id: operationID,
                    sourceID: source.id,
                    payload: .createEvent(event: optimistic, collection: collection),
                    localItemID: optimistic.id,
                    itemTitle: optimistic.summary ?? "",
                    createdAt: now()
                )
            )
            try await store(optimistic, in: collection)
            return optimistic
        }
    }

    /// - Parameters:
    ///   - original: The stored CalDAV object that a move copies, and its ETag. The event deletes
    ///     the original next, so a copy without the rest of it is no copy.
    ///   - operation: The queued create, when this is its replay.
    private func performCreate(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource,
        supersedingLocalID: PIMEvent.ID?,
        existing policy: PIMExistingItemPolicy,
        copying original: (document: String, version: String?)? = nil,
        replaying operation: PIMOfflineWriteOperation? = nil
    ) async throws -> PIMEvent {
        var draft = event
        draft.uid = event.uid ?? "\(UUID().uuidString)@brev"
        switch source.provider {
        case .google:
            let token = try await googleToken(for: source)
            let result = try await insertGoogleEvent(draft, in: collection, accessToken: token, existing: policy)
            draft.providerItemKey = result.eventID
            draft.providerVersion = result.etag
            draft.rawPayload = googleWriter.payload(forNew: draft)
            // The provider's conference (pending until entry points
            // arrive) replaces the local create intent (#13).
            if let conference = result.conference {
                draft.conference = conference
                draft.conferenceURL = conference.joinURL
            } else if draft.conference?.isCreationRequest == true {
                // The request was sent; the intent flag is local-only.
                draft.conference?.isCreationRequest = false
            }
        case .calDAV:
            // CalDAV cannot mint conferences: drop a create intent so
            // it is neither written nor stored as a phantom pending
            // record. A synced conference travels with the ICS (#13).
            if draft.conference?.isCreationRequest == true {
                draft.conference = nil
            }
            let credential = try await davCredential(for: source)
            if draft.organizer == nil, !draft.attendees.isEmpty {
                // Servers only send scheduling messages for an object
                // that names an ORGANIZER — the DAV account identity is
                // the only attribution Brev can claim.
                draft.organizer = Self.davOrganizer(
                    source: source,
                    credential: credential
                )
            }
            let ics = try original.map { try calendarData(for: draft, into: $0.document, stored: draft) }
                ?? PIMEventICSWriter.vcalendar(for: draft, dtstamp: now())
            let result: PIMDAVEventWriter.WriteResult
            do {
                result = try await mapDAVError {
                    try await davWriter.create(
                        draft,
                        ics: ics,
                        in: collection,
                        credential: credential
                    )
                }
            } catch {
                guard let saved = try await savedEvent(
                    draft, ics: ics, in: collection, credential: credential, after: error, existing: policy,
                    copying: original
                ) else { throw error }
                draft.providerItemKey = saved.resourceURL.absoluteString
                draft.providerVersion = saved.etag
                if await isFollowed(operation) {
                    try await readdress(event.providerItemKey, as: draft, in: collection)
                    return draft
                }
                return try await storeResource(
                    saved.body, for: draft, etag: saved.etag, in: collection, source: source,
                    superseding: supersedingLocalID
                )
            }
            let saved = await savedObject(ics, after: result, credential: credential)
            draft.providerItemKey = result.resourceURL.absoluteString
            draft.providerVersion = saved.version
            draft.rawPayload = saved.body
            let hasLaterChanges = await isFollowed(operation)
            if original != nil || (saved.body != ics && !hasLaterChanges) {
                return try await storeResource(
                    saved.body, for: draft, etag: saved.version, in: collection, source: source,
                    superseding: supersedingLocalID
                )
            }
        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
        // id/sourceID/collectionID are immutable identity — re-anchor the
        // stored record onto the provider-assigned key via the memberwise
        // init rather than mutating the draft in place.
        let stored = PIMEvent(
            id: PIMEvent.makeID(
                collectionID: collection.id,
                providerItemKey: draft.providerItemKey,
                recurrenceID: draft.recurrenceID
            ),
            sourceID: source.id,
            collectionID: collection.id,
            providerItemKey: draft.providerItemKey,
            providerVersion: draft.providerVersion,
            uid: draft.uid,
            summary: draft.summary,
            eventDescription: draft.eventDescription,
            location: draft.location,
            start: draft.start,
            end: draft.end,
            isAllDay: draft.isAllDay,
            timeZoneIdentifier: draft.timeZoneIdentifier,
            status: draft.status,
            organizer: draft.organizer,
            attendees: draft.attendees,
            reminders: draft.reminders,
            conferenceURL: draft.conferenceURL,
            conference: draft.conference,
            attachments: draft.attachments,
            recurrenceRule: draft.recurrenceRule,
            recurrenceID: draft.recurrenceID,
            rawPayload: draft.rawPayload,
            providerUpdatedAt: draft.providerUpdatedAt,
            syncedAt: now(),
            recurrenceDescriptor: Self.resolvedDescriptor(for: draft),
            seriesMasterItemKey: draft.seriesMasterItemKey
        )
        if await isFollowed(operation) {
            try await readdress(event.providerItemKey, as: stored, in: collection)
        } else {
            try await store(stored, in: collection, superseding: supersedingLocalID)
        }
        return stored
    }

    /// Google has no conditional create. A replay therefore looks the event up first, since any
    /// earlier attempt may have got through and a second insert could invite the guests again.
    private func insertGoogleEvent(
        _ event: PIMEvent,
        in collection: PIMCollection,
        accessToken: String,
        existing policy: PIMExistingItemPolicy
    ) async throws -> GoogleCalendarEventWriter.WriteResult {
        func find() async throws -> GoogleCalendarEventWriter.WriteResult? {
            guard let uid = event.uid else { return nil }
            return try await mapGoogleError {
                try await googleWriter.findEvent(uid: uid, in: collection, accessToken: accessToken)
            }
        }
        if policy == .adoptSameUID, let saved = try await find() { return saved }
        do {
            return try await mapGoogleError {
                try await googleWriter.insert(event, into: collection, accessToken: accessToken)
            }
        } catch {
            guard policy == .adoptSameContent, PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error),
                  let saved = try? await find() else { throw error }
            return saved
        }
    }

    /// The event an earlier or interrupted create left on the server, when `policy` allows taking it over.
    private func savedEvent(
        _ event: PIMEvent,
        ics: String,
        in collection: PIMCollection,
        credential: CalDAVCredential,
        after error: any Error,
        existing policy: PIMExistingItemPolicy,
        copying original: (document: String, version: String?)?
    ) async throws -> (body: String, etag: String?, resourceURL: URL)? {
        let isTaken = error as? WriteError == .conflict
        let isUnclear = policy == .adoptSameContent && PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error)
        guard policy != .conflict, isTaken || isUnclear else { return nil }
        let saved: (body: String, etag: String?, resourceURL: URL)?
        do {
            saved = try await mapDAVError { try await davWriter.existing(event, in: collection, credential: credential) }
        } catch let lookupError {
            throw isTaken ? lookupError : error
        }
        guard let saved else { return nil }
        if let original {
            // Two addresses can lead to one calendar. The same ETag may then be the original itself.
            return saved.etag != original.version && PIMEventICSWriter.holdsAll(of: ics, in: saved.body) ? saved : nil
        }
        let (sent, found) = (ICSParser.parseEvents(from: ics), ICSParser.parseEvents(from: saved.body))
        let isSame = policy == .adoptSameUID
            ? found.contains { $0.uid == event.uid && $0.recurrenceID == event.recurrenceID }
            : sent.count == found.count && zip(sent, found).allSatisfy { $0.hasSameContent(as: $1) }
        return isSame ? saved : nil
    }

    // MARK: - Update

    /// Replaces the writable fields of a cached event under its stored
    /// version precondition. Returns the updated cache record.
    ///
    /// Callers may hold a copy older than the last sync — an editor
    /// draft captures the href/etag when it opens — so the write
    /// re-resolves the target through the cache. The `If-Match` the
    /// provider sees always comes from the synced record; a remote
    /// change sync has not merged still conflicts.
    @discardableResult
    public func update(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        guard canWrite(source: source, collection: collection) else {
            throw WriteError.notWritable
        }
        var target = event
        let stored = try await storedRecord(
            matching: event,
            in: collection, source: source
        )
        if let stored {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        if let offlineQueue, try await isWaiting(target) {
            return try await enqueueOptimisticUpdate(
                target,
                stored: stored,
                supersedingID: event.id,
                in: collection,
                source: source,
                queue: offlineQueue
            )
        }
        do {
            return try await performUpdate(
                target,
                stored: stored,
                in: collection,
                source: source,
                supersedingID: event.id
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            return try await enqueueOptimisticUpdate(
                target,
                stored: stored,
                supersedingID: event.id,
                in: collection,
                source: source,
                queue: offlineQueue
            )
        }
    }

    private func enqueueOptimisticUpdate(
        _ target: PIMEvent,
        stored: PIMEvent?,
        supersedingID: PIMEvent.ID,
        in collection: PIMCollection,
        source: PIMSource,
        queue: PIMOfflineWriteQueue
    ) async throws -> PIMEvent {
        var queued = reanchored(target, in: collection)
        queued.syncedAt = now()
        let before = try await eventStore.events(for: source.id, collectionID: collection.id)
        let record: PIMEvent
        if source.provider == .calDAV, let document = Self.document(for: target, stored: stored) {
            // The queued copy keeps the object the edit started from, so replay can tell the
            // user's changes from later ones on the server.
            queued.rawPayload = target.rawPayload ?? document
            record = try await storeResource(
                calendarData(for: target, into: document, stored: stored),
                for: target, etag: target.providerVersion,
                in: collection, source: source, superseding: supersedingID
            )
        } else {
            let shown = source.provider == .google ? googleWriter.applyingChanges(of: queued, to: stored) : queued
            record = Self.withResolvedDescriptor(shown)
            try await store(record, in: collection, superseding: supersedingID)
        }
        try await enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .updateEvent(event: queued, collection: collection),
                localItemID: record.id,
                itemTitle: record.summary ?? "",
                createdAt: now()
            ),
            in: queue, orRestore: before, in: collection
        )
        return record
    }

    /// Queues a change that the calendar already shows. When that fails, nothing would ever send it, so the
    /// calendar goes back to `before`.
    private func enqueue(
        _ operation: PIMOfflineWriteOperation,
        in queue: PIMOfflineWriteQueue,
        orRestore before: [PIMEvent],
        in collection: PIMCollection
    ) async throws {
        do {
            try await queue.enqueue(operation)
        } catch {
            try? await eventStore.saveEvents(before, for: operation.sourceID, collectionID: collection.id)
            throw error
        }
    }

    // MARK: - Order of changes

    /// The changes to an event, or to any occurrence of it, that the server does not have, in the order the
    /// user made them.
    private func unsentChanges(
        to event: PIMEvent, in collectionID: PIMCollection.ID, sourceID: PIMSource.ID
    ) async throws -> [PIMOfflineWriteOperation.Payload] {
        guard let offlineQueue else { return [] }
        let unsent = try await offlineQueue.unsentChanges(to: event, in: collectionID, for: sourceID)
        return (unsent.refused.map(\.operation) + unsent.waiting).map(\.payload)
    }

    /// The changes that a delete settles, see `PIMOfflineWriteQueue.changesSettled(by:before:for:)`. When there
    /// are any, it is sent at once.
    private func changesSettled(
        by delete: PIMOfflineWriteOperation.Payload, sourceID: PIMSource.ID
    ) async throws -> [PIMOfflineWriteOperation] {
        try await offlineQueue?.changesSettled(by: delete, for: sourceID) ?? []
    }

    /// The event with the address and version that the user saw last, according to the changes they made to it
    /// since. Deleting an event removes it from the cache, and a sync only brings back what has changed.
    private func withLastSeenVersion(
        _ event: PIMEvent, in collection: PIMCollection, source: PIMSource
    ) async throws -> PIMEvent {
        let seen = try await unsentChanges(to: event, in: collection.id, sourceID: source.id).compactMap(\.changedEvent?.event)
            // Google keeps a version for each occurrence. A CalDAV object has one for all of them.
            .last { $0.providerVersion != nil && (source.provider == .calDAV || $0.providerItemKey == event.providerItemKey) }
        guard let seen else { return event }
        var event = event
        event.providerItemKey = seen.providerItemKey
        event.providerVersion = seen.providerVersion
        return event
    }

    /// Whether a change to `event` must wait for earlier ones. The calendar shows those already, but the
    /// server may have the series at another time, or not at all. Sent now, the change could miss, and an
    /// older change could overwrite it later.
    ///
    /// Throws when a view still shows an event that the user has deleted, since a change would bring it back.
    private func isWaiting(_ event: PIMEvent) async throws -> Bool {
        if let unsent = try await offlineQueue?.unsentChanges(to: event, in: event.collectionID, for: event.sourceID) {
            let last = unsent.waiting.last ?? unsent.refused.last?.operation
            if case .deleteEvent = last?.payload, try await itemGroup(of: event).isEmpty { throw WriteError.eventGone }
            if !unsent.waiting.isEmpty || unsent.refused.contains(where: \.holdsLaterChanges) { return true }
        }
        // Only a create in the queue can give the event an address on the server.
        guard !PIMOfflineWriteOperation.isOfflinePendingKey(event.providerItemKey) else { throw WriteError.eventGone }
        return false
    }

    /// Whether later changes to the same event wait behind a replayed one. The calendar shows them already.
    private func isFollowed(_ operation: PIMOfflineWriteOperation?) async -> Bool {
        guard let operation, let pending = try? await offlineQueue?.pendingWrites(for: operation.sourceID) else { return false }
        return pending.contains { $0.id != operation.id && $0.payload.changesSameEvent(as: operation.payload) }
    }

    /// Gives cached records the address and version from the server's answer, and leaves the rest as the
    /// user sees it.
    private func readdress(_ key: String, as saved: PIMEvent, in collection: PIMCollection) async throws {
        var events = try await eventStore.events(for: saved.sourceID, collectionID: collection.id)
        for index in events.indices {
            // Changed occurrences of a Google series have keys of their own and name the series.
            if events[index].seriesMasterItemKey == key { events[index].seriesMasterItemKey = saved.providerItemKey }
            guard events[index].providerItemKey == key else { continue }
            events[index].providerItemKey = saved.providerItemKey
            events[index].providerVersion = saved.providerVersion
            if events[index].conference?.isCreationRequest == true {
                // Google has got the request for a video call.
                events[index].conference = saved.conference
                events[index].conferenceURL = saved.conferenceURL
            }
            events[index] = reanchored(events[index], in: collection)
        }
        try await eventStore.saveEvents(events, for: saved.sourceID, collectionID: collection.id)
    }

    /// The object as the server has it, for a change that waited. The cached copy will not do, because it
    /// also holds the changes that still wait.
    ///
    /// The change is sent with the version it was made for, so the server refuses it if this is a newer one.
    /// Throws `eventGone` when neither the server nor the calendar has the event.
    private func serverObject(
        for event: PIMEvent, credential: CalDAVCredential
    ) async throws -> (body: String, version: String?) {
        let saved = try await mapDAVError {
            try await davWriter.object(at: PIMDAVEventWriter.hrefURL(for: event), credential: credential)
        }
        guard let saved else { throw try await itemGroup(of: event).isEmpty ? WriteError.eventGone : .conflict }
        return (saved.body, event.providerVersion ?? saved.etag)
    }

    /// The object as the server has it after a save, and its version. A server that alters an object leaves the
    /// version out of its answer (RFC 4791 §5.3.4), so the object is read once. The version stays unknown when that
    /// fails.
    private func savedObject(
        _ ics: String, after result: PIMDAVEventWriter.WriteResult, credential: CalDAVCredential
    ) async -> (body: String, version: String?) {
        func events(in document: String) -> Set<[String]> {
            Set(ICSParser.parseEvents(from: document).map { [$0.uid ?? "", $0.recurrenceID?.description ?? ""] })
        }
        guard result.etag == nil,
              let saved = try? await davWriter.object(at: result.resourceURL, credential: credential),
              // A weak ETag does not work as a precondition (RFC 9110 §13.1.1).
              let version = saved.etag, !version.hasPrefix("W/"),
              events(in: saved.body) == events(in: ics)
        else { return (ics, result.etag) }
        return (saved.body, version)
    }

    // MARK: - Stored objects

    /// The object to edit: the cached one when it has the version this write expects,
    /// otherwise the one captured with the edit.
    private static func document(for event: PIMEvent, stored: PIMEvent?) -> String? {
        guard let stored, stored.providerVersion == event.providerVersion, let raw = stored.rawPayload
        else { return event.rawPayload }
        return raw
    }

    /// The object to edit. A change that was queued before its event was sent comes without one, so it is read
    /// from the server. Writing the event without its object would replace everything else in there.
    private func document(for event: PIMEvent, stored: PIMEvent?, credential: CalDAVCredential) async throws -> String {
        if let document = Self.document(for: event, stored: stored) { return document }
        let saved = try await mapDAVError {
            try await davWriter.object(at: PIMDAVEventWriter.hrefURL(for: event), credential: credential)
        }
        guard let saved, event.providerVersion == nil || event.providerVersion == saved.etag else { throw WriteError.conflict }
        return saved.body
    }

    /// The stored object with an edited event in it. Throws when the object does not hold the event.
    private func calendarData(for event: PIMEvent, into document: String, stored: PIMEvent?) throws -> String {
        guard let ics = PIMEventICSWriter.calendarData(
            for: event, into: document,
            // An occurrence that was read as a changed one has to be there. Adding it would give it two.
            addingOccurrence: stored?.recurrenceID == nil, dtstamp: now()
        ) else { throw WriteError.conflict }
        return ics
    }

    /// Caches every event in a written object, since one resource holds a series and its changed
    /// occurrences. Returns the record for `event`.
    private func storeResource(
        _ ics: String,
        for event: PIMEvent,
        etag: String?,
        in collection: PIMCollection,
        source: PIMSource,
        superseding staleID: PIMEvent.ID?
    ) async throws -> PIMEvent {
        let records = Self.mapDAVCalendarData(
            ics, href: event.providerItemKey, etag: etag, collection: collection, source: source, syncedAt: now()
        )
        try await replaceItemGroup(
            providerItemKey: event.providerItemKey,
            with: records,
            superseding: staleID,
            sourceID: source.id,
            collectionID: collection.id
        )
        let id = reanchored(event, in: collection).id
        guard let record = records.first(where: { $0.id == id }) else { throw WriteError.invalidResponse }
        return record
    }

    /// - Parameter operation: The queued update, when this is its replay.
    private func performUpdate(
        _ event: PIMEvent,
        stored: PIMEvent?,
        in collection: PIMCollection,
        source: PIMSource,
        supersedingID: PIMEvent.ID?,
        replaying operation: PIMOfflineWriteOperation? = nil
    ) async throws -> PIMEvent {
        var updated = event
        switch source.provider {
        case .google:
            let token = try await googleToken(for: source)
            let result = try await mapGoogleError {
                try await googleWriter.patch(
                    updated,
                    in: collection,
                    accessToken: token
                )
            }
            updated = googleWriter.applyingChanges(of: updated, to: stored)
            updated.providerVersion = result.etag
            // Patch responses carry the full resource — refresh the
            // conference so a pending create resolves in place (#13).
            if let conference = result.conference {
                updated.conference = conference
                updated.conferenceURL = conference.joinURL
            }
        case .calDAV:
            let credential = try await davCredential(for: source)
            if updated.organizer == nil, !updated.attendees.isEmpty {
                // Same attribution as create: a scheduling object
                // without ORGANIZER cannot send invites.
                updated.organizer = Self.davOrganizer(
                    source: source,
                    credential: credential
                )
            }
            let document: String
            if operation == nil {
                document = try await self.document(for: updated, stored: stored, credential: credential)
            } else {
                (document, updated.providerVersion) = try await serverObject(for: updated, credential: credential)
            }
            let ics = try calendarData(for: updated, into: document, stored: stored)
            let result = try await mapDAVError {
                try await davWriter.update(
                    updated,
                    ics: ics,
                    in: collection,
                    credential: credential
                )
            }
            let saved = await savedObject(ics, after: result, credential: credential)
            updated.providerVersion = saved.version
            guard await isFollowed(operation) else {
                return try await storeResource(
                    saved.body, for: updated, etag: saved.version, in: collection, source: source,
                    superseding: supersedingID
                )
            }
        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
        updated.syncedAt = now()
        let record = Self.withResolvedDescriptor(reanchored(updated, in: collection))
        if await isFollowed(operation) {
            try await readdress(record.providerItemKey, as: record, in: collection)
        } else {
            if source.provider == .google, let stored, stored.start != record.start {
                try await removeChangedDates(of: record)
            }
            try await store(record, in: collection, superseding: supersedingID)
        }
        return record
    }

    /// Google drops every changed and deleted date of a series that gets a new time. The next sync says so too, but
    /// until then the calendar would show them next to the new dates.
    private func removeChangedDates(of series: PIMEvent) async throws {
        let dates = try await itemGroup(of: series).filter { $0.seriesMasterItemKey == series.providerItemKey }
        guard !dates.isEmpty else { return }
        try await removeFromCache(ids: dates.map(\.id), sourceID: series.sourceID, collectionID: series.collectionID)
    }

    // MARK: - Changes to single dates

    /// Whether a save puts changed dates of a series back to match it, or brings back deleted ones.
    ///
    /// - The whole series: Google resets its single dates when it gets a new time. A CalDAV object keeps them.
    /// - From a later date on: the new series starts without the changed dates. It keeps the dates that the rule
    ///   leaves out, as long as they have the same time.
    ///
    /// The cache does not hold single dates far from today, so Google is asked when there are none. When it does not
    /// answer in time, the cache decides.
    ///
    /// - Parameters:
    ///   - event: The whole series as edited, with the identity it has in `collection`.
    ///   - split: The date from which a new series takes over, or `nil` when the series stays one.
    public func undoesSingleDates(
        saving event: PIMEvent, from split: Date?, in collection: PIMCollection, source: PIMSource
    ) async -> Bool {
        guard event.recurrenceRule != nil,
              let stored = try? await storedRecord(matching: event, in: collection, source: source),
              stored.recurrenceRule != nil else { return false }
        func zone(_ event: PIMEvent) -> String? { event.isAllDay ? nil : event.timeZoneIdentifier.nonEmpty }
        let hasNewStart = event.start != stored.start || event.isAllDay != stored.isAllDay || zone(event) != zone(stored)
        guard split != nil || (source.provider == .google && (hasNewStart || event.end != stored.end)) else { return false }

        let dates = await (try? itemGroup(of: stored))?.compactMap(\.recurrenceID) ?? []
        if dates.contains(where: { $0 >= split ?? .distantPast }) { return true }
        if hasNewStart, Self.leavesOutDates(stored, from: split) { return true }
        guard source.provider == .google else { return false }
        let isFound = await Self.answer(within: answerLimit) {
            try await self.googleWriter.hasSingleDates(
                in: stored, from: split, collection: collection, accessToken: self.googleToken(for: source)
            )
        }
        return isFound ?? false
    }

    /// What `work` returns, or `nil` when it fails or takes longer than `limit`. Work that ignores a cancellation,
    /// such as a shared token refresh, goes on without the caller.
    private static func answer<Answer: Sendable>(
        within limit: Duration, of work: @escaping @Sendable () async throws -> Answer
    ) async -> Answer? {
        let (answers, continuation) = AsyncStream<Answer?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let working = Task {
            let answer = try? await work()
            continuation.yield(answer)
        }
        let waiting = Task {
            try? await Task.sleep(for: limit)
            continuation.yield(nil)
        }
        defer {
            working.cancel()
            waiting.cancel()
        }
        return await answers.first { _ in true } ?? nil
    }

    /// Whether the rule of a series leaves out dates. When Brev cannot read them, any of them counts.
    private static func leavesOutDates(_ series: PIMEvent, from start: Date?) -> Bool {
        guard series.recurrenceDescriptor?.hasExDate == true else { return false }
        guard let start, case .success(let rule) = PIMRecurrenceValidator.validate(series) else { return true }
        return rule.excludedStarts.contains { $0 >= start }
    }

    // MARK: - Single-occurrence recurring edits & deletes

    /// Edits a single occurrence of a recurring series without modifying
    /// sibling occurrences.
    ///
    /// - CalDAV: upserts a detached `VEVENT` carrying the master `UID` and
    ///   exact `RECURRENCE-ID` inside the same `VCALENDAR` resource (removing
    ///   any conflicting `EXDATE` and preserving sibling exceptions and unknown
    ///   RFC 5545 properties), PUT with `If-Match`.
    /// - Google Calendar: patches the concrete recurring instance ID
    ///   (`<masterId>_<YYYYMMDDTHHMMSSZ>` / `<masterId>_<YYYYMMDD>` or
    ///   existing exception ID) with ETag precondition.
    @discardableResult
    public func updateOccurrence(
        _ exception: PIMEvent,
        originalStart: Date,
        master: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        guard canWrite(source: source, collection: collection) else {
            throw WriteError.notWritable
        }
        let resolved = try await resolveSeriesContext(
            for: master,
            originalStart: originalStart,
            in: collection, source: source
        )
        let exception = Self.restoring(exception, in: resolved, source: source)
        if let offlineQueue, try await isWaiting(resolved.master) {
            return try await enqueueOptimisticUpdateOccurrence(
                exception, originalStart: originalStart, resolved: resolved,
                in: collection, source: source, queue: offlineQueue
            )
        }
        do {
            return try await performUpdateOccurrence(
                exception,
                originalStart: originalStart,
                resolved: resolved,
                in: collection,
                source: source
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            return try await enqueueOptimisticUpdateOccurrence(
                exception, originalStart: originalStart, resolved: resolved,
                in: collection, source: source, queue: offlineQueue
            )
        }
    }

    /// An edit of a date that was deleted in the meantime brings it back. Google then needs all of it, not only
    /// what the user changed.
    private static func restoring(
        _ exception: PIMEvent, in resolved: ResolvedSeriesContext, source: PIMSource
    ) -> PIMEvent {
        guard source.provider == .google, resolved.matchingException?.status == .cancelled else { return exception }
        var exception = exception
        exception.rawPayload = nil
        return exception
    }

    private func enqueueOptimisticUpdateOccurrence(
        _ exception: PIMEvent,
        originalStart: Date,
        resolved: ResolvedSeriesContext,
        in collection: PIMCollection,
        source: PIMSource,
        queue: PIMOfflineWriteQueue
    ) async throws -> PIMEvent {
        let before = try await eventStore.events(for: source.id, collectionID: collection.id)
        let optimistic = try await applyOptimisticUpdateOccurrence(
            exception,
            originalStart: originalStart,
            resolved: resolved,
            in: collection,
            source: source
        )
        try await enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .updateEventOccurrence(
                    exception: exception,
                    originalStart: originalStart,
                    master: resolved.master,
                    collection: collection
                ),
                localItemID: optimistic.id,
                originLocalItemID: optimistic.id == resolved.master.id ? nil : resolved.master.id,
                itemTitle: optimistic.summary ?? resolved.master.summary ?? "",
                createdAt: now()
            ),
            in: queue, orRestore: before, in: collection
        )
        return optimistic
    }

    /// Deletes a single occurrence of a recurring series without removing
    /// sibling occurrences.
    ///
    /// - CalDAV: adds `EXDATE` for `originalStart` on the master `VEVENT`
    ///   (and removes any existing detached `RECURRENCE-ID` subcomponent for
    ///   that timestamp) while preserving all other master properties and
    ///   sibling exceptions, PUT with `If-Match`.
    /// - Google Calendar: deletes the concrete recurring instance ID with
    ///   ETag precondition and records a cancelled instance marker locally.
    public func deleteOccurrence(
        originalStart: Date,
        master: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws {
        guard canWrite(source: source, collection: collection) else {
            throw WriteError.notWritable
        }
        let resolved = try await resolveSeriesContext(
            for: master,
            originalStart: originalStart,
            in: collection, source: source
        )
        let settled = try await changesSettled(
            by: .deleteEventOccurrence(originalStart: originalStart, master: resolved.master, collection: collection),
            sourceID: source.id
        )
        do {
            if let offlineQueue, settled.isEmpty, try await isWaiting(resolved.master) {
                return try await enqueueOptimisticDeleteOccurrence(
                    originalStart: originalStart, resolved: resolved,
                    in: collection, source: source, queue: offlineQueue
                )
            }
        } catch WriteError.eventGone where resolved.master.recurrenceID != nil {
            // Only this occurrence is left of a series that is gone.
            return try await removeFromCache(ids: [resolved.master.id], sourceID: source.id, collectionID: collection.id)
        }
        do {
            try await performDeleteOccurrence(
                originalStart: originalStart,
                resolved: resolved,
                in: collection,
                source: source
            )
            await offlineQueue?.settle(settled, for: source.id)
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            try await enqueueOptimisticDeleteOccurrence(
                originalStart: originalStart, resolved: resolved,
                in: collection, source: source, queue: offlineQueue
            )
        }
    }

    private func enqueueOptimisticDeleteOccurrence(
        originalStart: Date,
        resolved: ResolvedSeriesContext,
        in collection: PIMCollection,
        source: PIMSource,
        queue: PIMOfflineWriteQueue
    ) async throws {
        let before = try await eventStore.events(for: source.id, collectionID: collection.id)
        try await applyOptimisticDeleteOccurrence(
            originalStart: originalStart,
            resolved: resolved,
            in: collection,
            source: source
        )
        try await enqueue(
            PIMOfflineWriteOperation(
                sourceID: source.id,
                payload: .deleteEventOccurrence(
                    originalStart: originalStart,
                    master: resolved.master,
                    collection: collection
                ),
                localItemID: resolved.master.id,
                itemTitle: resolved.master.summary ?? "",
                createdAt: now()
            ),
            in: queue, orRestore: before, in: collection
        )
    }

    // MARK: - Delete

    /// Deletes a cached event remotely, then removes it from the cache.
    /// A remote 404 still clears the local record — the desired end
    /// state already held.
    public func delete(
        _ event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws {
        guard canWrite(source: source, collection: collection) else {
            throw WriteError.notWritable
        }
        // Same staleness contract as update: the remote delete and its
        // precondition address the synced record, not the caller's
        // possibly older copy.
        let stored = try await storedRecord(
            matching: event,
            in: collection, source: source
        )
        var target = event
        if let stored {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        let ids = try await itemGroup(of: target).map(\.id) + [event.id, target.id]
        let payload = PIMOfflineWriteOperation.Payload.deleteEvent(event: target, collection: collection)
        let settled = try await changesSettled(by: payload, sourceID: source.id)
        func enqueueDelete(in queue: PIMOfflineWriteQueue) async throws {
            try await queue.enqueue(
                PIMOfflineWriteOperation(
                    sourceID: source.id,
                    payload: payload,
                    localItemID: target.id,
                    itemTitle: target.summary ?? "",
                    createdAt: now()
                )
            )
            try await removeFromCache(ids: ids, sourceID: source.id, collectionID: collection.id)
        }
        do {
            if let offlineQueue, settled.isEmpty, try await isWaiting(target) {
                return try await enqueueDelete(in: offlineQueue)
            }
        } catch WriteError.eventGone {
            return try await removeFromCache(ids: ids, sourceID: source.id, collectionID: collection.id)
        }
        do {
            try await performDelete(target, extraRemovedIDs: ids, in: collection, source: source)
            await offlineQueue?.settle(settled, for: source.id)
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            try await enqueueDelete(in: offlineQueue)
        }
    }

    /// Deletes the event on the server, then every record of it in the cache.
    private func performDelete(
        _ target: PIMEvent,
        extraRemovedIDs: [PIMEvent.ID],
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
            try await deleteObject(of: target, in: collection, credential: davCredential(for: source))
        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
        var removedIDs = try await extraRemovedIDs + itemGroup(of: target).map(\.id)
        removedIDs.append(target.id)
        removedIDs.append(
            PIMEvent.makeID(
                collectionID: collection.id,
                providerItemKey: target.providerItemKey,
                recurrenceID: target.recurrenceID
            )
        )
        try await removeFromCache(
            ids: removedIDs,
            sourceID: source.id,
            collectionID: collection.id
        )
    }

    /// Deletes the object that holds the event. Many servers refuse an `If-Match` when nothing is there (RFC 9110
    /// §13.1.1), so a delete whose answer was lost looks like a conflict the next time.
    private func deleteObject(of event: PIMEvent, in collection: PIMCollection, credential: CalDAVCredential) async throws {
        do {
            try await mapDAVError { try await davWriter.delete(event, in: collection, credential: credential) }
        } catch WriteError.conflict {
            let left = try await mapDAVError {
                try await davWriter.object(at: PIMDAVEventWriter.hrefURL(for: event), credential: credential)
            }
            guard left == nil else { throw WriteError.conflict }
        }
    }

    // MARK: - Move

    /// Moves an event to another calendar, a repeating one with all its occurrences. The original goes
    /// away only when nothing of it would be lost.
    ///
    /// - Between CalDAV calendars, the stored object is copied as it is, with the edit in it.
    /// - Within one Google account, Google moves the event itself.
    /// - Otherwise Brev rebuilds the event from the fields it reads. For a repeating event that would lose
    ///   something, this throws `moveLosesOccurrences` or `moveLosesDetails` before anything is sent.
    ///
    /// A move is never queued. Only the delete of the original can wait for the connection, since the copy
    /// is confirmed by then.
    ///
    /// - Parameter event: The edited event, still with the identity it has in `origin`.
    @discardableResult
    public func move(
        _ event: PIMEvent,
        from origin: PIMCollection,
        source: PIMSource,
        to target: PIMCollection,
        targetSource: PIMSource
    ) async throws -> PIMEvent {
        guard canWrite(source: source, collection: origin), canWrite(source: targetSource, collection: target),
              source.provider != targetSource.provider || origin.providerKey != target.providerKey
        else { throw WriteError.notWritable }
        guard let stored = try await storedRecord(matching: event, in: origin, source: source) else {
            throw WriteError.conflict
        }
        // The other calendar can also have one: an event that comes back while its delete there waits. The
        // delete would then remove the only copy.
        for (calendar, owner) in [(origin, source), (target, targetSource)] {
            let unsent = try await unsentChanges(to: stored, in: calendar.id, sourceID: owner.id)
            guard unsent.isEmpty else { throw WriteError.unsentChanges }
        }
        // Without a version, the delete could not tell whether the original changed after the copy.
        guard let version = stored.providerVersion, !version.isEmpty else { throw WriteError.conflict }
        var edited = event
        edited.providerItemKey = stored.providerItemKey
        edited.providerVersion = version
        if source.provider == .google, source.id == targetSource.id {
            return try await moveWithinGoogle(edited, stored: stored, from: origin, to: target, source: source)
        }

        var document: String?
        if source.provider == .calDAV {
            document = try await self.document(for: stored, stored: stored, credential: davCredential(for: source))
        }
        let created: PIMEvent
        if targetSource.provider == .calDAV, let document {
            // The other server does not have the files that this one manages (RFC 8607).
            guard source.id == targetSource.id || !document.contains(";MANAGED-ID=") else {
                throw WriteError.moveLosesDetails
            }
            created = try await performCreate(
                edited, in: target, source: targetSource, supersedingLocalID: nil, existing: .adoptSameContent,
                copying: (document, version)
            )
        } else {
            created = try await performCreate(
                rebuilt(edited, stored: stored, document: document, from: origin, source: source, for: targetSource),
                in: target, source: targetSource, supersedingLocalID: nil, existing: .adoptSameContent
            )
        }
        try await deleteOriginal(stored, in: origin, source: source)
        return created
    }

    /// Changes which calendar of a Google account holds the event. An edit made at the same time goes
    /// first, so a move that fails leaves the edited event in its old calendar.
    private func moveWithinGoogle(
        _ event: PIMEvent,
        stored: PIMEvent,
        from origin: PIMCollection,
        to target: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        // Google cannot move one occurrence away from its series.
        guard stored.recurrenceID == nil else { throw WriteError.moveLosesOccurrences }
        if Self.isEdited(event, from: stored) {
            _ = try await performUpdate(event, stored: stored, in: origin, source: source, supersedingID: stored.id)
        }
        let token = try await googleToken(for: source)
        let key = stored.providerItemKey
        let version: String?
        do {
            version = try await mapGoogleError {
                try await googleWriter.move(eventID: key, from: origin, to: target, accessToken: token).etag
            }
        } catch {
            // Google may have moved the event before the answer was lost.
            guard PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error), let uid = stored.uid,
                  let found = try? await googleWriter.findEvent(uid: uid, in: target, accessToken: token),
                  found.eventID == key else { throw error }
            version = found.etag
        }
        let group = try await itemGroup(of: stored)
        let moved = group.map { record in
            var record = record
            // The next change to an occurrence asks Google for the ETag it has now.
            record.providerVersion = record.providerItemKey == key ? version : nil
            record.syncedAt = now()
            return reanchored(record, in: target)
        }
        guard let result = moved.first(where: { $0.providerItemKey == key }) else { throw WriteError.invalidResponse }
        let movedIDs = Set(moved.map(\.id))
        let others = try await eventStore.events(for: source.id, collectionID: target.id)
            .filter { !movedIDs.contains($0.id) }
        try await eventStore.saveEvents(others + moved, for: source.id, collectionID: target.id)
        try await removeFromCache(ids: group.map(\.id), sourceID: source.id, collectionID: origin.id)
        return result
    }

    /// Whether the editor changed anything that Google stores.
    private static func isEdited(_ event: PIMEvent, from stored: PIMEvent) -> Bool {
        func texts(_ event: PIMEvent) -> [String?] {
            [event.summary, event.location, event.eventDescription, event.isAllDay ? nil : event.timeZoneIdentifier].map {
                ($0?.trimmingCharacters(in: .whitespacesAndNewlines)).nonEmpty
            }
        }
        guard texts(event) == texts(stored), event.start == stored.start, event.end == stored.end,
              event.isAllDay == stored.isAllDay, event.status == stored.status,
              event.attendees == stored.attendees, event.attachments == stored.attachments,
              event.reminders.compactMap(\.minutesBefore) == stored.reminders.compactMap(\.minutesBefore)
        else { return true }
        return event.conference?.isCreationRequest == true
            || event.recurrenceRule != stored.recurrenceRule
            && event.rruleValues != (stored.recurrenceDescriptor?.rrules ?? [])
    }

    /// The event as Brev builds it for another provider or account. Throws when a repeating event would
    /// lose something on the way.
    private func rebuilt(
        _ event: PIMEvent,
        stored: PIMEvent,
        document: String?,
        from origin: PIMCollection,
        source: PIMSource,
        for target: PIMSource
    ) async throws -> PIMEvent {
        var copy = event
        copy.rawPayload = nil
        var loss: PIMSeriesLoss?
        if let document {
            let edited = try calendarData(for: event, into: document, stored: event)
            // Turning repeat off drops the occurrences on purpose.
            if PIMEventICSWriter.isSeries(document), PIMEventICSWriter.isSeries(edited) {
                loss = PIMEventICSWriter.seriesLoss(in: document)
                // Excluded dates follow a new start.
                copy.recurrenceDescriptor = ICSParser.parseEvents(from: edited).first?.recurrenceDescriptor
            }
        } else if stored.recurrenceRule != nil || stored.recurrenceDescriptor != nil,
                  stored.recurrenceRule == nil || !event.rruleValues.isEmpty {
            let token = try await googleToken(for: source)
            loss = try await mapGoogleError {
                try await googleWriter.seriesLoss(of: event, in: origin, accessToken: token)
            }
        }
        if stored.recurrenceID != nil { loss = .occurrences }
        switch loss {
        case .occurrences: throw WriteError.moveLosesOccurrences
        case .details: throw WriteError.moveLosesDetails
        case nil: break
        }
        // Google assigns video calls itself, so the event asks for a new one instead of losing it.
        if target.provider == .google, let conference = copy.conference, !conference.isCreationRequest {
            copy.conference = PIMConference(kind: .meet, status: .pending, isCreationRequest: true)
        }
        return copy
    }

    /// Deletes what was copied, and nothing newer. When the server cannot be reached the delete waits, and
    /// a Retry of it does not adopt a later version either.
    private func deleteOriginal(_ original: PIMEvent, in origin: PIMCollection, source: PIMSource) async throws {
        let ids = try await itemGroup(of: original).map(\.id)
        do {
            try await performDelete(original, extraRemovedIDs: ids, in: origin, source: source)
        } catch {
            guard let offlineQueue, PIMOfflineWriteErrorClassifier.shouldQueueOffline(error) else {
                throw WriteError.originalKept
            }
            var operation = PIMOfflineWriteOperation(
                sourceID: source.id, payload: .deleteEvent(event: original, collection: origin),
                localItemID: original.id, itemTitle: original.summary ?? "", createdAt: now()
            )
            operation.isMoveCleanup = true
            guard await (try? offlineQueue.enqueue(operation)) != nil else { throw WriteError.originalKept }
            try await removeFromCache(ids: ids + [original.id], sourceID: source.id, collectionID: origin.id)
        }
    }

    /// The cached records of an event and its changed or deleted occurrences.
    private func itemGroup(of event: PIMEvent) async throws -> [PIMEvent] {
        try await eventStore.events(for: event.sourceID, collectionID: event.collectionID).filter {
            $0.providerItemKey == event.providerItemKey || $0.seriesMasterItemKey == event.providerItemKey
        }
    }

    // MARK: - Offline replay

    /// Replays queued calendar event writes for `sourceID` in strict FIFO order.
    @discardableResult
    public func replayPendingWrites(
        for sourceID: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary {
        guard let offlineQueue else { return PIMOfflineWriteReplaySummary() }
        return await offlineQueue.replayPendingWrites(for: sourceID) { op, context in
            await self.replayOperation(op, context: context)
        }
    }

    /// Replays queued calendar event writes across all calendar sources.
    @discardableResult
    public func replayAllPendingWrites() async -> PIMOfflineWriteReplaySummary {
        guard offlineQueue != nil else { return PIMOfflineWriteReplaySummary() }
        let sources = await (try? coordinator.allSources()) ?? []
        var total = PIMOfflineWriteReplaySummary()
        for source in sources where source.kind == .calendar {
            let sub = await replayPendingWrites(for: source.id)
            total.merge(sub)
        }
        return total
    }

    /// Executes one queued calendar operation during FIFO replay without
    /// re-enqueueing on transport failure.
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
            case .createEvent(let event, let collection):
                guard canWrite(source: source, collection: collection) else {
                    throw WriteError.notWritable
                }
                let created = try await performCreate(
                    event,
                    in: collection,
                    source: source,
                    supersedingLocalID: operation.localItemID,
                    existing: .adoptSameUID,
                    replaying: operation
                )
                return .succeeded(
                    rekeyedItemKey: created.providerItemKey,
                    updatedVersion: created.providerVersion
                )

            case .updateEvent(let pending, let collection):
                guard canWrite(source: source, collection: collection) else {
                    throw WriteError.notWritable
                }
                let (event, staleID, stored) = try await replayTarget(
                    pending, in: collection, source: source, context: context
                )
                let saved = try await performUpdate(
                    event,
                    stored: stored,
                    in: collection,
                    source: source,
                    supersedingID: staleID,
                    replaying: operation
                )
                return .succeeded(
                    rekeyedItemKey: saved.providerItemKey,
                    updatedVersion: saved.providerVersion
                )

            case .deleteEvent(let pending, let collection):
                guard canWrite(source: source, collection: collection) else {
                    throw WriteError.notWritable
                }
                let (event, staleID, _) = try await replayTarget(
                    pending, in: collection, source: source, context: context
                )
                try await performDelete(
                    event,
                    extraRemovedIDs: [operation.localItemID, pending.id, staleID],
                    in: collection,
                    source: source
                )
                return .succeeded()

            case .updateEventOccurrence(let exception, let originalStart, let queuedMaster, let collection):
                guard canWrite(source: source, collection: collection) else {
                    throw WriteError.notWritable
                }
                let resolved = try await resolveReplaySeriesContext(
                    queuedMaster: queuedMaster,
                    originalStart: originalStart,
                    context: context,
                    in: collection, source: source
                )
                let saved = try await performUpdateOccurrence(
                    exception,
                    originalStart: originalStart,
                    resolved: resolved,
                    resolveLatestPrecondition: context.resolveLatestPrecondition,
                    in: collection,
                    source: source,
                    replaying: operation
                )
                // A CalDAV object has one version. Naming it says that the old one is gone, also when the server
                // does not tell the new one. In Google the series keeps its own.
                guard source.provider == .calDAV else { return .succeeded() }
                return .succeeded(
                    rekeyedItemKey: saved.providerItemKey,
                    updatedVersion: saved.providerVersion
                )

            case .deleteEventOccurrence(let originalStart, let queuedMaster, let collection):
                guard canWrite(source: source, collection: collection) else {
                    throw WriteError.notWritable
                }
                let resolved = try await resolveReplaySeriesContext(
                    queuedMaster: queuedMaster,
                    originalStart: originalStart,
                    context: context,
                    in: collection, source: source
                )
                let newVersion = try await performDeleteOccurrence(
                    originalStart: originalStart,
                    resolved: resolved,
                    resolveLatestPrecondition: context.resolveLatestPrecondition,
                    in: collection,
                    source: source,
                    replaying: operation
                )
                guard source.provider == .calDAV else { return .succeeded() }
                return .succeeded(
                    rekeyedItemKey: resolved.master.providerItemKey,
                    updatedVersion: newVersion
                )

            default:
                return .conflicted(
                    reason: .rejectedByServer,
                    message: WriteError.unsupportedProvider.errorDescription ?? ""
                )
            }
        } catch WriteError.conflict {
            return await Self.mapReplayError(isDeletedInGoogle(operation) ? WriteError.eventGone : .conflict, of: operation)
        } catch {
            return Self.mapReplayError(error, of: operation)
        }
    }

    /// Whether the event of a change that the user retried is deleted. Google refuses the change as if there was a
    /// newer version, but a sync does not help then.
    private func isDeletedInGoogle(_ operation: PIMOfflineWriteOperation) async -> Bool {
        guard operation.resolveLatestPrecondition, let (event, collection) = operation.payload.changedEvent,
              let source = try? await coordinator.source(id: operation.sourceID), source.provider == .google,
              let token = try? await googleToken(for: source),
              let hasEvent = try? await googleHasEvent(event.providerItemKey, in: collection, accessToken: token)
        else { return false }
        return !hasEvent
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
            case .notWritable, .invalidResponse, .unsupportedProvider,
                 .moveLosesOccurrences, .moveLosesDetails, .unsentChanges, .originalKept, .eventGone, .occurrenceGone:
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
        // A server that has a problem may take the change later, or has it already.
        return .conflicted(
            reason: PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error) ? .outcomeUnknown : .rejectedByServer,
            message: error.localizedDescription
        )
    }

    // MARK: - Single-occurrence internals

    private struct ResolvedSeriesContext {
        var master: PIMEvent
        let existingExceptions: [PIMEvent]
        let matchingException: PIMEvent?
        /// Whether the master holds the object as the server has it now. If a date is missing there, a sync does
        /// not help.
        var isFromServer = false
    }

    private func resolveSeriesContext(
        for target: PIMEvent,
        originalStart: Date,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> ResolvedSeriesContext {
        guard target.sourceID == source.id, target.collectionID == collection.id else { throw WriteError.notWritable }
        let cached = try await eventStore.events(for: source.id, collectionID: collection.id)
        let master: PIMEvent
        if source.provider == .calDAV {
            // An object can hold changed occurrences without their series. Each has the object and its version.
            func record(where matches: (PIMEvent) -> Bool) throws -> PIMEvent? {
                try target.matchingDAVRecord(in: cached, conflict: WriteError.conflict, component: matches)
            }
            master = try record { $0.recurrenceID == nil }
                ?? record { event in
                    event.recurrenceID.map { Self.occurrenceDatesMatch($0, originalStart, isAllDay: event.isAllDay) } == true
                }
                ?? record { _ in true } ?? target
        } else if target.recurrenceID == nil {
            if let exact = cached.first(where: { $0.id == target.id }) {
                master = exact
            } else if let byKey = cached.first(where: {
                $0.recurrenceID == nil
                    && ($0.providerItemKey == target.providerItemKey
                        || (target.uid != nil && $0.uid == target.uid))
            }) {
                master = byKey
            } else {
                master = target
            }
        } else {
            if let foundMaster = cached.first(where: {
                $0.recurrenceID == nil
                    && ($0.providerItemKey == target.providerItemKey
                        || (target.seriesMasterItemKey != nil
                            && $0.providerItemKey == target.seriesMasterItemKey)
                        || (target.uid != nil && $0.uid == target.uid))
            }) {
                master = foundMaster
            } else {
                master = target
            }
        }
        let exceptions = cached.filter { event in
            if source.provider == .calDAV {
                return event.recurrenceID != nil && event.providerItemKey == master.providerItemKey && event.uid == master.uid
            }
            return event.recurrenceID != nil
                && (event.providerItemKey == master.providerItemKey
                    || event.seriesMasterItemKey == master.providerItemKey
                    || (master.uid != nil && event.uid == master.uid))
        }
        let matchingException = exceptions.first { event in
            guard let recID = event.recurrenceID else { return false }
            return Self.occurrenceDatesMatch(recID, originalStart, isAllDay: master.isAllDay)
        } ?? (target.recurrenceID != nil ? target : nil)
        return ResolvedSeriesContext(
            master: master,
            existingExceptions: exceptions,
            matchingException: matchingException
        )
    }

    /// The series as it was when the change was made. The changes from before then have been sent, so that
    /// is also how the server has it. The cache can hold later ones and gives only the address and version.
    private func resolveReplaySeriesContext(
        queuedMaster: PIMEvent,
        originalStart: Date,
        context: PIMOfflineWriteReplayContext,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> ResolvedSeriesContext {
        guard Self.isReadAsQueued(queuedMaster) else { throw WriteError.occurrenceGone }
        var master = queuedMaster
        if let key = context.rekeyedItemKey {
            master.providerItemKey = key
            master.providerVersion = context.updatedVersion
        } else if let version = context.updatedVersion {
            master.providerVersion = version
        }
        let isRetry = context.resolveLatestPrecondition && context.rekeyedItemKey == nil && context.updatedVersion == nil
        if isRetry { master = try await withLastSeenVersion(master, in: collection, source: source) }
        let live = try await resolveSeriesContext(
            for: master,
            originalStart: originalStart,
            in: collection, source: source
        )
        // The series was sent just before this change was queued. The cache knows its real key.
        let missedKey = PIMOfflineWriteOperation.isOfflinePendingKey(master.providerItemKey)
        if missedKey, PIMOfflineWriteOperation.isOfflinePendingKey(live.master.providerItemKey) { throw WriteError.conflict }
        if try isRetry || missedKey
            || (source.provider == .calDAV && master.canReplayRename(to: live.master, conflict: WriteError.conflict)) {
            master.providerItemKey = live.master.providerItemKey
            master.providerVersion = live.master.providerVersion
        }
        return ResolvedSeriesContext(
            master: master, existingExceptions: live.existingExceptions, matchingException: live.matchingException
        )
    }

    /// Whether the times in a queued series still mean what they did. Those without a zone follow the
    /// device, so after travel the change would hit another occurrence.
    private static func isReadAsQueued(_ series: PIMEvent) -> Bool {
        guard series.recurrenceDescriptor?.startBasis == .floating, let document = series.rawPayload,
              let start = series.start else { return true }
        return ICSParser.parseEvents(from: document).contains { event in
            event.uid == series.uid && event.recurrenceID == nil
                && event.start.map { occurrenceDatesMatch($0, start, isAllDay: false) } == true
        }
    }

    /// Adds the stored object to a series that is about to change. Returns the series with its version.
    private func loadObject(
        of resolved: inout ResolvedSeriesContext, replaying operation: PIMOfflineWriteOperation?, credential: CalDAVCredential
    ) async throws -> PIMEvent {
        let master = resolved.master
        if operation == nil {
            resolved.master.rawPayload = try await document(for: master, stored: nil, credential: credential)
        } else {
            let stored = try await serverObject(for: master, credential: credential)
            resolved.master.rawPayload = stored.body
            resolved.master.providerVersion = stored.version
            resolved.isFromServer = true
        }
        return resolved.master
    }

    /// The stored object with one occurrence changed.
    private func calendarData(
        changing occurrence: PIMEvent, originalStart: Date, in resolved: ResolvedSeriesContext
    ) throws -> String {
        guard try !Self.holdsOnlyOccurrence(originalStart, in: resolved) else {
            guard let ics = PIMEventICSWriter.calendarData(
                for: occurrence, into: resolved.master.rawPayload ?? "", dtstamp: now()
            ) else { throw WriteError.conflict }
            return ics
        }
        return PIMEventICSWriter.upsertingOccurrenceException(
            occurrence, originalStart: originalStart, in: resolved.master,
            existingExceptions: resolved.existingExceptions, dtstamp: now()
        )
    }

    /// The stored object without one occurrence.
    private func calendarData(excluding originalStart: Date, in resolved: ResolvedSeriesContext) throws -> String {
        _ = try Self.holdsOnlyOccurrence(originalStart, in: resolved)
        return PIMEventICSWriter.excludingOccurrence(
            originalStart: originalStart, in: resolved.master,
            existingExceptions: resolved.existingExceptions, dtstamp: now()
        )
    }

    /// Whether the stored object holds this occurrence without its series, as for a guest who was invited to it
    /// alone. Throws when the change has no place in the object: a rebuilt series would replace everything
    /// in it, and a changed occurrence that is no longer found would be there twice.
    private static func holdsOnlyOccurrence(_ originalStart: Date, in resolved: ResolvedSeriesContext) throws -> Bool {
        let master = resolved.master
        // Without a copy of the object, the change is queued and replay reads the object from the server.
        guard let document = master.rawPayload else { return false }
        let stored = ICSParser.parseEvents(from: document).filter { $0.uid == master.uid }
        let series = stored.first { $0.recurrenceID == nil }
        let hasOccurrence = stored.contains { event in
            event.recurrenceID.map { occurrenceDatesMatch($0, originalStart, isAllDay: master.isAllDay) } ?? false
        }
        let wasReadFromObject = resolved.matchingException.map { $0.rawPayload == master.rawPayload } ?? false
        guard hasOccurrence || (!wasReadFromObject && series.map { mayRepeat($0, at: originalStart) } == true) else {
            throw resolved.isFromServer ? WriteError.occurrenceGone : .conflict
        }
        return series == nil
    }

    /// Whether the series has a date at `start`, also one that is deleted. A change to a date it does not
    /// have would add one, or do nothing. Assumes that it has the date when Brev cannot read its rule.
    private static func mayRepeat(_ series: ICSParser.ParsedEvent, at start: Date) -> Bool {
        let dates = PIMEvent(
            id: "series", sourceID: "", collectionID: "", providerItemKey: "", start: series.start, end: series.end,
            isAllDay: series.isAllDay, recurrenceRule: series.recurrenceRule,
            recurrenceDescriptor: series.recurrenceDescriptor.map {
                PIMRecurrenceDescriptor(
                    rrules: $0.rrules, hasRDate: $0.hasRDate, hasUnrecognizedEntries: $0.hasUnrecognizedEntries,
                    startBasis: $0.startBasis
                )
            }
        )
        let projection = PIMOccurrenceProjector.project([dates], in: DateInterval(start: start, duration: 1))
        return !projection.incompleteSeries.isEmpty || projection.occurrences.contains { occurrence in
            occurrence.originalStart.map { occurrenceDatesMatch($0, start, isAllDay: series.isAllDay) } == true
        }
    }

    private func performUpdateOccurrence(
        _ exception: PIMEvent,
        originalStart: Date,
        resolved: ResolvedSeriesContext,
        resolveLatestPrecondition: Bool = false,
        in collection: PIMCollection,
        source: PIMSource,
        replaying operation: PIMOfflineWriteOperation? = nil
    ) async throws -> PIMEvent {
        var resolved = resolved
        let master: PIMEvent
        switch source.provider {
        case .calDAV:
            let credential = try await davCredential(for: source)
            master = try await loadObject(of: &resolved, replaying: operation, credential: credential)
            var normalized = exception
            normalized.uid = master.uid ?? exception.uid ?? master.providerItemKey
            normalized.recurrenceRule = nil
            normalized.recurrenceDescriptor = nil
            normalized.recurrenceID = originalStart
            if normalized.conference?.isCreationRequest == true {
                normalized.conference = nil
            }
            if normalized.organizer == nil, !normalized.attendees.isEmpty {
                normalized.organizer = Self.davOrganizer(
                    source: source,
                    credential: credential
                )
            }
            let updatedICS = try calendarData(changing: normalized, originalStart: originalStart, in: resolved)
            let result = try await mapDAVError {
                try await davWriter.update(
                    master,
                    ics: updatedICS,
                    in: collection,
                    credential: credential
                )
            }
            let saved = await savedObject(updatedICS, after: result, credential: credential)
            let mapped = Self.mapDAVCalendarData(
                saved.body,
                href: master.providerItemKey,
                etag: saved.version,
                collection: collection,
                source: source,
                syncedAt: now()
            )
            if await isFollowed(operation) {
                var sent = master
                sent.providerVersion = saved.version
                try await readdress(master.providerItemKey, as: sent, in: collection)
            } else {
                try await replaceItemGroup(
                    providerItemKey: master.providerItemKey,
                    with: mapped,
                    sourceID: source.id,
                    collectionID: collection.id
                )
            }
            if let storedException = mapped.first(where: { event in
                guard let recID = event.recurrenceID else { return false }
                return Self.occurrenceDatesMatch(recID, originalStart, isAllDay: master.isAllDay)
            }) {
                return storedException
            }
            return PIMEvent(
                id: PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: master.providerItemKey,
                    recurrenceID: originalStart
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: master.providerItemKey,
                providerVersion: saved.version,
                uid: normalized.uid,
                summary: normalized.summary,
                eventDescription: normalized.eventDescription,
                location: normalized.location,
                start: normalized.start,
                end: normalized.end,
                isAllDay: normalized.isAllDay,
                timeZoneIdentifier: normalized.timeZoneIdentifier ?? master.timeZoneIdentifier,
                status: normalized.status,
                organizer: normalized.organizer,
                attendees: normalized.attendees,
                reminders: normalized.reminders,
                conferenceURL: normalized.conferenceURL,
                conference: normalized.conference,
                attachments: normalized.attachments,
                recurrenceRule: nil,
                recurrenceID: originalStart,
                rawPayload: saved.body,
                providerUpdatedAt: normalized.providerUpdatedAt,
                syncedAt: now()
            )

        case .google:
            master = resolved.master
            let token = try await googleToken(for: source)
            let instanceID = Self.googleInstanceID(
                master: master,
                matchingException: resolved.matchingException,
                originalStart: originalStart
            )
            let found = try await resolveGoogleInstance(
                instanceID: instanceID,
                matchingException: resolved.matchingException,
                resolveLatestPrecondition: resolveLatestPrecondition,
                in: collection,
                accessToken: token
            )
            if found?.isCancelled ?? true {
                let hasSeries = try await googleHasEvent(master.seriesItemKey, in: collection, accessToken: token)
                guard hasSeries else { throw WriteError.eventGone }
            }
            guard let instance = found else { throw operation == nil ? WriteError.conflict : .occurrenceGone }
            var normalized = Self.restoring(exception, in: resolved, source: source)
            // Another device deleted the date, and no sync has told Brev yet.
            if instance.isCancelled { normalized.rawPayload = nil }
            normalized.uid = master.uid ?? exception.uid
            normalized.recurrenceRule = nil
            normalized.recurrenceDescriptor = nil
            normalized.recurrenceID = originalStart
            normalized.seriesMasterItemKey = master.seriesItemKey
            let result = try await mapGoogleError {
                try await googleWriter.patchInstance(
                    normalized,
                    instanceID: instanceID,
                    originalStart: originalStart,
                    masterIsAllDay: master.isAllDay,
                    masterTimeZoneIdentifier: master.timeZoneIdentifier,
                    etag: instance.etag,
                    in: collection,
                    accessToken: token
                )
            }
            normalized = googleWriter.applyingChanges(
                of: normalized, originalStart: originalStart, to: resolved.matchingException
            )
            if let conference = result.conference {
                normalized.conference = conference
                normalized.conferenceURL = conference.joinURL
            }
            let stored = PIMEvent(
                id: PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: result.eventID,
                    recurrenceID: originalStart
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: result.eventID,
                providerVersion: result.etag,
                uid: normalized.uid,
                summary: normalized.summary,
                eventDescription: normalized.eventDescription,
                location: normalized.location,
                start: normalized.start,
                end: normalized.end,
                isAllDay: normalized.isAllDay,
                timeZoneIdentifier: normalized.timeZoneIdentifier ?? master.timeZoneIdentifier,
                status: normalized.status,
                organizer: normalized.organizer,
                attendees: normalized.attendees,
                reminders: normalized.reminders,
                conferenceURL: normalized.conferenceURL,
                conference: normalized.conference,
                attachments: normalized.attachments,
                recurrenceRule: nil,
                recurrenceID: originalStart,
                rawPayload: normalized.rawPayload,
                providerUpdatedAt: normalized.providerUpdatedAt,
                syncedAt: now(),
                recurrenceDescriptor: nil,
                seriesMasterItemKey: master.seriesItemKey
            )
            if await isFollowed(operation) {
                try await readdress(resolved.matchingException?.providerItemKey ?? instanceID, as: stored, in: collection)
            } else {
                try await store(stored, in: collection, superseding: resolved.matchingException?.id)
            }
            return stored

        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
    }

    @discardableResult
    private func performDeleteOccurrence(
        originalStart: Date,
        resolved: ResolvedSeriesContext,
        resolveLatestPrecondition: Bool = false,
        in collection: PIMCollection,
        source: PIMSource,
        replaying operation: PIMOfflineWriteOperation? = nil
    ) async throws -> String? {
        var resolved = resolved
        let master: PIMEvent
        switch source.provider {
        case .calDAV:
            let credential = try await davCredential(for: source)
            do {
                master = try await loadObject(of: &resolved, replaying: operation, credential: credential)
            } catch WriteError.eventGone {
                return nil
            }
            let updatedICS = try calendarData(excluding: originalStart, in: resolved)
            if ICSParser.parseEvents(from: updatedICS).isEmpty {
                // RFC 4791 §4.1: an object holds at least one event, so it goes with the last one.
                try await deleteObject(of: master, in: collection, credential: credential)
                try await replaceItemGroup(
                    providerItemKey: master.providerItemKey, with: [], sourceID: source.id, collectionID: collection.id
                )
                return nil
            }
            let result = try await mapDAVError {
                try await davWriter.update(
                    master,
                    ics: updatedICS,
                    in: collection,
                    credential: credential
                )
            }
            let saved = await savedObject(updatedICS, after: result, credential: credential)
            let mapped = Self.mapDAVCalendarData(
                saved.body,
                href: master.providerItemKey,
                etag: saved.version,
                collection: collection,
                source: source,
                syncedAt: now()
            )
            if await isFollowed(operation) {
                var sent = master
                sent.providerVersion = saved.version
                try await readdress(master.providerItemKey, as: sent, in: collection)
            } else {
                try await replaceItemGroup(
                    providerItemKey: master.providerItemKey,
                    with: mapped,
                    sourceID: source.id,
                    collectionID: collection.id
                )
            }
            return saved.version

        case .google:
            master = resolved.master
            let token = try await googleToken(for: source)
            let instanceID = Self.googleInstanceID(
                master: master,
                matchingException: resolved.matchingException,
                originalStart: originalStart
            )
            let instance = try await resolveGoogleInstance(
                instanceID: instanceID,
                matchingException: resolved.matchingException,
                resolveLatestPrecondition: resolveLatestPrecondition,
                in: collection,
                accessToken: token
            )
            if let instance {
                try await mapGoogleError {
                    try await googleWriter.deleteInstance(
                        instanceID: instanceID,
                        etag: instance.etag,
                        in: collection,
                        accessToken: token
                    )
                }
            } else {
                // Google keeps deleted occurrences. An unknown one means that the series has other dates now,
                // unless the series is gone too.
                guard try await !googleHasEvent(master.seriesItemKey, in: collection, accessToken: token) else {
                    throw operation == nil ? WriteError.conflict : .occurrenceGone
                }
            }
            let marker = PIMEvent(
                id: PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: instanceID,
                    recurrenceID: originalStart
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: instanceID,
                providerVersion: nil,
                uid: master.uid,
                status: .cancelled,
                recurrenceID: originalStart,
                syncedAt: now(),
                seriesMasterItemKey: master.seriesItemKey
            )
            if await isFollowed(operation) {
                try await readdress(resolved.matchingException?.providerItemKey ?? instanceID, as: marker, in: collection)
            } else {
                try await store(marker, in: collection, superseding: resolved.matchingException?.id)
            }
            return nil

        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
    }

    private func applyOptimisticUpdateOccurrence(
        _ exception: PIMEvent,
        originalStart: Date,
        resolved: ResolvedSeriesContext,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent {
        let master = resolved.master
        switch source.provider {
        case .calDAV:
            var normalized = exception
            normalized.uid = master.uid ?? exception.uid ?? master.providerItemKey
            normalized.recurrenceRule = nil
            normalized.recurrenceDescriptor = nil
            normalized.recurrenceID = originalStart
            let updatedICS = try calendarData(changing: normalized, originalStart: originalStart, in: resolved)
            let mapped = Self.mapDAVCalendarData(
                updatedICS,
                href: master.providerItemKey,
                etag: master.providerVersion,
                collection: collection,
                source: source,
                syncedAt: now()
            )
            try await replaceItemGroup(
                providerItemKey: master.providerItemKey,
                with: mapped,
                sourceID: source.id,
                collectionID: collection.id
            )
            if let stored = mapped.first(where: { event in
                guard let recID = event.recurrenceID else { return false }
                return Self.occurrenceDatesMatch(recID, originalStart, isAllDay: master.isAllDay)
            }) {
                return stored
            }
            return normalized

        case .google:
            let instanceID = Self.googleInstanceID(
                master: master,
                matchingException: resolved.matchingException,
                originalStart: originalStart
            )
            var exception = exception
            exception.seriesMasterItemKey = master.seriesItemKey
            exception = googleWriter.applyingChanges(
                of: exception, originalStart: originalStart, to: resolved.matchingException
            )
            let optimistic = PIMEvent(
                id: PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: instanceID,
                    recurrenceID: originalStart
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: instanceID,
                // Never copy the series master's ETag onto an uncached Google
                // instance; replay fetches the concrete instance's own ETag.
                providerVersion: resolved.matchingException?.providerVersion,
                uid: master.uid ?? exception.uid,
                summary: exception.summary,
                eventDescription: exception.eventDescription,
                location: exception.location,
                start: exception.start,
                end: exception.end,
                isAllDay: exception.isAllDay,
                timeZoneIdentifier: exception.timeZoneIdentifier ?? master.timeZoneIdentifier,
                status: exception.status,
                organizer: exception.organizer,
                attendees: exception.attendees,
                reminders: exception.reminders,
                conferenceURL: exception.conferenceURL,
                conference: exception.conference,
                attachments: exception.attachments,
                recurrenceRule: nil,
                recurrenceID: originalStart,
                rawPayload: exception.rawPayload,
                providerUpdatedAt: exception.providerUpdatedAt,
                syncedAt: now(),
                recurrenceDescriptor: nil,
                seriesMasterItemKey: master.seriesItemKey
            )
            try await store(
                optimistic,
                in: collection,
                superseding: resolved.matchingException?.id
            )
            return optimistic

        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
    }

    private func applyOptimisticDeleteOccurrence(
        originalStart: Date,
        resolved: ResolvedSeriesContext,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws {
        let master = resolved.master
        switch source.provider {
        case .calDAV:
            let updatedICS = try calendarData(excluding: originalStart, in: resolved)
            let mapped = Self.mapDAVCalendarData(
                updatedICS,
                href: master.providerItemKey,
                etag: master.providerVersion,
                collection: collection,
                source: source,
                syncedAt: now()
            )
            try await replaceItemGroup(
                providerItemKey: master.providerItemKey,
                with: mapped,
                sourceID: source.id,
                collectionID: collection.id
            )

        case .google:
            let instanceID = Self.googleInstanceID(
                master: master,
                matchingException: resolved.matchingException,
                originalStart: originalStart
            )
            let marker = PIMEvent(
                id: PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: instanceID,
                    recurrenceID: originalStart
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: instanceID,
                // Replay sends the version that the user saw. Without one it asks Google.
                providerVersion: resolved.matchingException?.providerVersion,
                uid: master.uid,
                status: .cancelled,
                recurrenceID: originalStart,
                syncedAt: now(),
                seriesMasterItemKey: master.seriesItemKey
            )
            try await store(
                marker,
                in: collection,
                superseding: resolved.matchingException?.id
            )

        case .cardDAV:
            throw WriteError.unsupportedProvider
        }
    }

    /// Resolves the concrete Google Calendar instance's ETag before a
    /// conditional PATCH or DELETE. Never falls back to the series master's
    /// ETag because Google checks `If-Match` against the instance resource.
    /// - Returns: `nil` when Google does not know the instance. One that Google
    ///   had to be asked for also tells whether it is deleted.
    private func resolveGoogleInstance(
        instanceID: String,
        matchingException: PIMEvent?,
        resolveLatestPrecondition: Bool,
        in collection: PIMCollection,
        accessToken: String
    ) async throws -> GoogleCalendarEventWriter.WriteResult? {
        if !resolveLatestPrecondition, let cachedETag = matchingException?.providerVersion {
            return GoogleCalendarEventWriter.WriteResult(eventID: instanceID, etag: cachedETag)
        }
        return try await mapGoogleError {
            try await googleWriter.fetchEvent(
                eventID: instanceID,
                in: collection,
                accessToken: accessToken
            )
        }
    }

    /// Whether Google has the event, and does not only remember that it was deleted.
    private func googleHasEvent(_ eventID: String, in collection: PIMCollection, accessToken: String) async throws -> Bool {
        let event = try await mapGoogleError {
            try await googleWriter.fetchEvent(eventID: eventID, in: collection, accessToken: accessToken)
        }
        return event.map { !$0.isCancelled } ?? false
    }

    private static func googleInstanceID(
        master: PIMEvent,
        matchingException: PIMEvent?,
        originalStart: Date
    ) -> String {
        if let existing = matchingException,
           !existing.providerItemKey.isEmpty,
           existing.providerItemKey != "draft",
           // An occurrence changed before its series was sent has a key that Google never saw.
           !PIMOfflineWriteOperation.isOfflinePendingKey(existing.providerItemKey),
           // A guest invited to one date has no series. Then that date stands in for it.
           existing.providerItemKey != master.providerItemKey || master.recurrenceID != nil {
            return existing.providerItemKey
        }
        return GoogleCalendarEventWriter.recurringInstanceID(
            masterEventID: master.providerItemKey,
            originalStart: originalStart,
            isAllDay: master.isAllDay
        )
    }

    fileprivate static func occurrenceDatesMatch(
        _ lhs: Date,
        _ rhs: Date,
        isAllDay: Bool
    ) -> Bool {
        if isAllDay {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            return utc.isDate(lhs, inSameDayAs: rhs)
        }
        return abs(lhs.timeIntervalSince(rhs)) < 1.0
    }

    static func mapDAVCalendarData(
        _ calendarData: String,
        href: String,
        etag: String?,
        collection: PIMCollection,
        source: PIMSource,
        syncedAt: Date
    ) -> [PIMEvent] {
        ICSParser.parseEvents(from: calendarData).map { parsed in
            let conference: PIMConference? = {
                guard let url = parsed.conferenceURL, !url.isEmpty else {
                    return nil
                }
                let isMeet = parsed.conferenceIsGoogleMeet
                    || url.localizedCaseInsensitiveContains("meet.google.com")
                return PIMConference(
                    kind: isMeet ? .meet : .other,
                    providerKey: isMeet ? "hangoutsMeet" : nil,
                    name: parsed.conferenceLabel ?? (isMeet ? "Google Meet" : nil),
                    joinURL: url
                )
            }()
            return PIMEvent(
                id: PIMEvent.makeID(
                    collectionID: collection.id,
                    providerItemKey: href,
                    recurrenceID: parsed.recurrenceID
                ),
                sourceID: source.id,
                collectionID: collection.id,
                providerItemKey: href,
                providerVersion: etag,
                uid: parsed.uid,
                summary: parsed.summary,
                eventDescription: parsed.description,
                location: parsed.location,
                start: parsed.start,
                end: parsed.end,
                isAllDay: parsed.isAllDay,
                timeZoneIdentifier: parsed.timeZoneIdentifier,
                status: PIMEventStatus(rawValue: parsed.status),
                organizer: parsed.organizer.map {
                    PIMEventPerson(
                        name: $0.name,
                        email: $0.email,
                        rsvp: PIMEventPerson.RSVP(rawValue: $0.participation)
                    )
                },
                attendees: parsed.attendees.map {
                    PIMEventPerson(
                        name: $0.name,
                        email: $0.email,
                        rsvp: PIMEventPerson.RSVP(rawValue: $0.participation)
                    )
                },
                reminders: parsed.reminderMinutes.map {
                    PIMEventReminder(minutesBefore: $0, method: .alert)
                },
                conferenceURL: parsed.conferenceURL,
                conference: conference,
                attachments: parsed.attachments.map {
                    PIMEventAttachment(
                        url: $0.url,
                        title: $0.title,
                        mimeType: $0.mimeType
                    )
                },
                recurrenceRule: parsed.recurrenceRule,
                recurrenceID: parsed.recurrenceID,
                rawPayload: calendarData,
                providerUpdatedAt: parsed.lastModified,
                syncedAt: syncedAt,
                recurrenceDescriptor: parsed.recurrenceDescriptor
            )
        }
    }

    /// The repeat metadata after a write, in the provider's own rule text.
    private static func resolvedDescriptor(
        for event: PIMEvent
    ) -> PIMRecurrenceDescriptor? {
        guard event.recurrenceID == nil else { return event.recurrenceDescriptor }
        guard event.recurrenceRule != nil else {
            // Turning repeat off clears the rule. A rule Brev cannot read stays.
            return event.rruleValues == (event.recurrenceDescriptor?.rrules ?? []) ? event.recurrenceDescriptor : nil
        }
        let basis: PIMRecurrenceDescriptor.StartBasis = if event.isAllDay {
            .dateOnly
        } else if let tzid = event.timeZoneIdentifier, !tzid.isEmpty {
            .zoned(tzid)
        } else {
            .utc
        }
        let exdates = event.recurrenceDescriptor?.exdates ?? []
        return PIMRecurrenceDescriptor(
            rrules: event.rruleValues,
            hasRDate: event.recurrenceDescriptor?.hasRDate ?? false,
            hasExDate: !exdates.isEmpty || (event.recurrenceDescriptor?.hasExDate ?? false),
            exdates: exdates,
            hasUnrecognizedEntries: event.recurrenceDescriptor?.hasUnrecognizedEntries ?? false,
            startBasis: basis
        )
    }

    private static func withResolvedDescriptor(_ event: PIMEvent) -> PIMEvent {
        var event = event
        event.recurrenceDescriptor = resolvedDescriptor(for: event)
        return event
    }

    // MARK: - Cache

    /// Inserts or replaces the record inside its collection's cached
    /// event list — the sync engine owns full-generation saves, so the
    /// write path patches the single record instead. `superseding` names
    /// the caller's earlier record id when the write re-keyed onto a
    /// renamed href: that stale row goes away with the patch.
    private func store(
        _ event: PIMEvent,
        in collection: PIMCollection,
        superseding staleID: PIMEvent.ID? = nil
    ) async throws {
        var events = try await eventStore.events(
            for: event.sourceID,
            collectionID: collection.id
        )
        if let staleID, staleID != event.id {
            events.removeAll { $0.id == staleID }
        }
        if let index = events.firstIndex(where: { $0.id == event.id }) {
            events[index] = event
        } else {
            events.append(event)
        }
        try await eventStore.saveEvents(
            events,
            for: event.sourceID,
            collectionID: collection.id
        )
    }

    /// Replaces every cached record sharing `providerItemKey` (CalDAV master +
    /// exception VEVENTs) atomically with `replacement`. `superseding` also
    /// clears the records cached under the name the item had before.
    private func replaceItemGroup(
        providerItemKey: String,
        with replacement: [PIMEvent],
        superseding staleID: PIMEvent.ID? = nil,
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws {
        var events = try await eventStore.events(
            for: sourceID,
            collectionID: collectionID
        )
        let staleKey = events.first { $0.id == staleID }?.providerItemKey
        events.removeAll { $0.providerItemKey == providerItemKey || $0.providerItemKey == staleKey }
        events.append(contentsOf: replacement)
        try await eventStore.saveEvents(
            events,
            for: sourceID,
            collectionID: collectionID
        )
    }

    private func removeFromCache(
        ids: [PIMEvent.ID],
        sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws {
        var remaining = try await eventStore.events(
            for: sourceID,
            collectionID: collectionID
        )
        remaining.removeAll { ids.contains($0.id) }
        try await eventStore.saveEvents(
            remaining,
            for: sourceID,
            collectionID: collectionID
        )
    }

    private func replayTarget(
        _ pending: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource,
        context: PIMOfflineWriteReplayContext
    ) async throws -> (PIMEvent, PIMEvent.ID, PIMEvent?) {
        var event = pending
        if let key = context.rekeyedItemKey {
            event.providerItemKey = key
            event.providerVersion = context.updatedVersion
        } else if let version = context.updatedVersion {
            event.providerVersion = version
        }
        let retry = context.resolveLatestPrecondition && context.rekeyedItemKey == nil && context.updatedVersion == nil
        guard retry || source.provider == .calDAV else {
            return try await (event, pending.id, storedRecord(matching: event, in: collection, source: source))
        }
        if retry { event = try await withLastSeenVersion(event, in: collection, source: source) }
        guard let stored = try await storedRecord(matching: event, in: collection, source: source) else {
            return (event, pending.id, nil)
        }
        if try retry || event.canReplayRename(to: stored, conflict: WriteError.conflict) {
            event.providerItemKey = stored.providerItemKey
            event.providerVersion = stored.providerVersion
            return (event, stored.id, stored)
        }
        return (event, pending.id, stored)
    }

    private func storedRecord(
        matching event: PIMEvent,
        in collection: PIMCollection,
        source: PIMSource
    ) async throws -> PIMEvent? {
        guard event.sourceID == source.id, event.collectionID == collection.id else { throw WriteError.notWritable }
        let events = try await eventStore.events(for: source.id, collectionID: collection.id)
        if source.provider == .calDAV {
            return try event.matchingDAVRecord(in: events, conflict: WriteError.conflict) {
                $0.recurrenceID == event.recurrenceID
            }
        }
        if let exact = events.first(where: { $0.id == event.id }) {
            return exact
        }
        guard let uid = event.uid else { return nil }
        return events.first {
            $0.uid == uid && $0.recurrenceID == event.recurrenceID
        }
    }

    /// Re-anchors the record onto the provider key the write actually
    /// targeted — the id embeds the href, so a key re-resolution needs
    /// a rebuilt identity rather than a mutation.
    private func reanchored(
        _ event: PIMEvent,
        in collection: PIMCollection
    ) -> PIMEvent {
        let id = PIMEvent.makeID(
            collectionID: collection.id,
            providerItemKey: event.providerItemKey,
            recurrenceID: event.recurrenceID
        )
        guard id != event.id else { return event }
        return PIMEvent(
            id: id,
            sourceID: event.sourceID,
            collectionID: collection.id,
            providerItemKey: event.providerItemKey,
            providerVersion: event.providerVersion,
            uid: event.uid,
            summary: event.summary,
            eventDescription: event.eventDescription,
            location: event.location,
            start: event.start,
            end: event.end,
            isAllDay: event.isAllDay,
            timeZoneIdentifier: event.timeZoneIdentifier,
            status: event.status,
            organizer: event.organizer,
            attendees: event.attendees,
            reminders: event.reminders,
            conferenceURL: event.conferenceURL,
            conference: event.conference,
            attachments: event.attachments,
            recurrenceRule: event.recurrenceRule,
            recurrenceID: event.recurrenceID,
            rawPayload: event.rawPayload,
            providerUpdatedAt: event.providerUpdatedAt,
            syncedAt: event.syncedAt,
            recurrenceDescriptor: event.recurrenceDescriptor,
            seriesMasterItemKey: event.seriesMasterItemKey
        )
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

    /// The DAV identity claimed as ORGANIZER when an event has attendees
    /// but no organizer. A mailbox-shaped basic-auth username wins;
    /// otherwise the source's principal URL is the stable cal-address
    /// URI. `PIMEventPerson.email` carries the URI verbatim — the ICS
    /// writer omits the `mailto:` prefix for non-mailbox values.
    private static func davOrganizer(
        source: PIMSource,
        credential: CalDAVCredential
    ) -> PIMEventPerson? {
        if case .basic(let username, _) = credential,
           username.contains("@") {
            return PIMEventPerson(email: username)
        }
        if let principalURL = source.principalURL {
            return PIMEventPerson(email: principalURL.absoluteString)
        }
        return nil
    }

    // MARK: - Error mapping

    private func mapGoogleError<T>(
        _ work: () async throws -> T
    ) async throws -> T {
        do {
            return try await work()
        } catch let error as GoogleCalendarEventWriter.WriteError {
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
        } catch let error as PIMDAVEventWriter.WriteError {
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
}

private extension PIMEvent {
    /// The key of the series that the event is, or belongs to.
    var seriesItemKey: String {
        seriesMasterItemKey ?? providerItemKey
    }
}

private extension ICSParser.ParsedEvent {
    /// Whether a person would call both the same event. A server may add details of its own.
    func hasSameContent(as other: ICSParser.ParsedEvent) -> Bool {
        uid == other.uid && recurrenceID == other.recurrenceID && summary == other.summary
            && start == other.start && end == other.end && isAllDay == other.isAllDay
            && location == other.location && description == other.description && recurrenceRule == other.recurrenceRule
            && Set(attendees.map { $0.email.lowercased() }) == Set(other.attendees.map { $0.email.lowercased() })
    }
}

extension PIMOfflineWriteOperation.Payload {
    /// The event that the change belongs to, and its calendar. For one occurrence, that is the series.
    fileprivate var changedEvent: (event: PIMEvent, collection: PIMCollection)? {
        switch self {
        case .createEvent(let event, let collection), .updateEvent(let event, let collection),
             .deleteEvent(let event, let collection), .updateEventOccurrence(_, _, let event, let collection),
             .deleteEventOccurrence(_, let event, let collection):
            (event, collection)
        default:
            nil
        }
    }

    /// Whether this changes `event`, its series or another occurrence of it. CalDAV stores those as one
    /// object, and an occurrence in Google follows its series.
    func changes(_ event: PIMEvent, in collectionID: PIMCollection.ID) -> Bool {
        guard let changed = changedEvent, changed.collection.id == collectionID else { return false }
        let keys = [changed.event, event].map(\.seriesItemKey)
        // The address changes when the server gets a new event or renames one. The UID does not.
        return keys[0] == keys[1] || (event.uid.nonEmpty != nil && event.uid == changed.event.uid)
    }

    /// Whether both change the same event, so that the server must get them in the order they were made.
    func changesSameEvent(as other: Self) -> Bool {
        other.changedEvent.map { changes($0.event, in: $0.collection.id) } ?? false
    }

    /// The date of a repeating event that the change concerns, or `nil` for the whole event.
    private var changedDate: Date? {
        switch self {
        case .createEvent(let event, _), .updateEvent(let event, _), .deleteEvent(let event, _):
            event.recurrenceID
        case .updateEventOccurrence(_, let originalStart, _, _), .deleteEventOccurrence(let originalStart, _, _):
            originalStart
        default:
            nil
        }
    }

    /// Whether this deletes all that `other` changes: the event, or the one date of it that both concern.
    func deletesTarget(of other: Self) -> Bool {
        switch self {
        case .deleteEvent, .deleteEventOccurrence:
            guard changesSameEvent(as: other), let changedEvent else { return false }
            guard let date = changedDate else { return true }
            return other.changedDate.map {
                PIMEventWriteService.occurrenceDatesMatch($0, date, isAllDay: changedEvent.event.isAllDay)
            } ?? false
        default:
            return false
        }
    }
}
