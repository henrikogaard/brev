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

/// Provider-neutral contact write path (ADR-0072 #9).
///
/// Create, update, and delete dispatch on the source's provider —
/// Google via the People `people:*Contact` endpoints, CardDAV via
/// PUT/DELETE on the address object href — behind one capability
/// check: a write runs only when the source's enabledCapabilities
/// carries `.write` and, for collection-scoped creates, the target
/// address book or group is not read-only. Preconditions ride every
/// mutation (Google etag in the update body, CardDAV If-Match /
/// If-None-Match) so a stale edit surfaces as conflict instead of
/// overwriting a newer remote change.
///
/// After a successful write the local cache updates in place — the
/// next sync reconciles the provider's canonical record
/// (rawPayload included).
public actor PIMContactWriteService {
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
                    "This address book is read-only.",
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
                    "This contact changed on the server. Sync, then try again.",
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
    private let contactStore: any PIMContactStore
    private let credentials: any CalDAVCredentialStore
    private let googleWriter: GooglePeopleContactWriter
    private let davWriter: PIMDAVContactWriter
    /// Optional offline write queue; when provided, transport-unreachable writes
    /// apply optimistically to the local cache and enqueue for FIFO replay.
    public nonisolated let offlineQueue: PIMOfflineWriteQueue?
    /// Resolves a Google access token for a linked mail account ID —
    /// injected by the session so this package stays provider-agnostic.
    private let googleAccessToken: (@Sendable (String) async throws -> String)?
    private let now: () -> Date

    public init(
        coordinator: PIMSourceCoordinator,
        contactStore: any PIMContactStore,
        credentials: any CalDAVCredentialStore,
        googleWriter: GooglePeopleContactWriter = GooglePeopleContactWriter(),
        davWriter: PIMDAVContactWriter = PIMDAVContactWriter(),
        offlineQueue: PIMOfflineWriteQueue? = nil,
        googleAccessToken: (@Sendable (String) async throws -> String)? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.coordinator = coordinator
        self.contactStore = contactStore
        self.credentials = credentials
        self.googleWriter = googleWriter
        self.davWriter = davWriter
        self.offlineQueue = offlineQueue
        self.googleAccessToken = googleAccessToken
        self.now = now
    }

    // MARK: - Capability

    /// Whether a write may run: the source carries the `.write`
    /// capability and — when a collection is given — the collection is
    /// not read-only. Google updates and deletes pass no collection:
    /// contacts live source-wide and their groups are editable data.
    /// nonisolated: a pure function of the records, so UI code can gate
    /// affordances without an await.
    public nonisolated func canWrite(
        source: PIMSource,
        collection: PIMCollection?
    ) -> Bool {
        guard source.status != .disconnected, source.enabledCapabilities.contains(.write),
              source.kind == .contacts,
              [PIMSourceProvider.google, .cardDAV].contains(
                  source.provider
              )
        else { return false }
        if let collection {
            return collection.sourceID == source.id && collection.kind == .contacts && !collection.isReadOnly
        }
        return true
    }

    // MARK: - Create

    /// Creates a contact and stores the provider-assigned record in the
    /// cache. CardDAV targets an address book collection; Google
    /// contacts are account-wide, so the target collection — when one
    /// is chosen — lands as a group membership. The new UID is
    /// generated here — callers never invent one.
    @discardableResult
    public func create(
        _ contact: PIMContact,
        in collection: PIMCollection?,
        source: PIMSource
    ) async throws -> PIMContact {
        guard contact.sourceID == source.id, canWrite(source: source, collection: collection) else {
            throw WriteError.notWritable
        }
        let uid = contact.uid ?? UUID().uuidString + "@brev"
        var draft = contact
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
            var optimisticDraft = draft
            if source.provider == .google,
               let collection,
               !collection.providerKey.hasSuffix("/myContacts"),
               !optimisticDraft.groupKeys.contains(collection.providerKey) {
                optimisticDraft.groupKeys.append(collection.providerKey)
            } else if source.provider == .cardDAV, let collection {
                optimisticDraft.collectionID = collection.id
            }
            let optimistic = PIMContact(
                id: PIMContact.makeID(
                    sourceID: source.id,
                    providerItemKey: pendingKey
                ),
                sourceID: source.id,
                collectionID: optimisticDraft.collectionID,
                providerItemKey: pendingKey,
                providerVersion: nil,
                uid: uid,
                displayName: optimisticDraft.displayName,
                givenName: optimisticDraft.givenName,
                familyName: optimisticDraft.familyName,
                nickname: optimisticDraft.nickname,
                organization: optimisticDraft.organization,
                jobTitle: optimisticDraft.jobTitle,
                note: optimisticDraft.note,
                emails: optimisticDraft.emails,
                phones: optimisticDraft.phones,
                addresses: optimisticDraft.addresses,
                dates: optimisticDraft.dates,
                urls: optimisticDraft.urls,
                photoURL: optimisticDraft.photoURL,
                photoData: optimisticDraft.photoData,
                groupKeys: optimisticDraft.groupKeys,
                rawPayload: optimisticDraft.rawPayload,
                providerUpdatedAt: optimisticDraft.providerUpdatedAt,
                syncedAt: now()
            )
            try await store(optimistic)
            let operation = PIMOfflineWriteOperation(
                id: operationID,
                sourceID: source.id,
                payload: .createContact(contact: optimistic, collection: collection),
                localItemID: optimistic.id,
                itemTitle: optimistic.displayName,
                createdAt: now()
            )
            if source.provider == .google, PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error) {
                // Google cannot look up an earlier attempt, so the user must check before a repeat.
                try await offlineQueue.hold(operation, after: error)
            } else {
                try await offlineQueue.enqueue(operation)
            }
            return optimistic
        }
    }

    private func performCreate(
        _ contact: PIMContact,
        in collection: PIMCollection?,
        source: PIMSource,
        supersedingLocalID: PIMContact.ID?,
        existing policy: PIMExistingItemPolicy,
        preserveCard: Bool = false
    ) async throws -> PIMContact {
        var draft = contact
        var photoFailure: (any Error)?
        draft.uid = contact.uid ?? UUID().uuidString + "@brev"
        switch source.provider {
        case .google:
            let token = try await googleToken(for: source)
            // A chosen contact-group collection becomes a membership;
            // the system myContacts group is implicit on Google.
            if let collection,
               !collection.providerKey.hasSuffix("/myContacts"),
               !draft.groupKeys.contains(collection.providerKey) {
                draft.groupKeys.append(collection.providerKey)
            }
            let result = try await mapGoogleError {
                try await googleWriter.create(
                    draft,
                    accessToken: token
                )
            }
            draft.providerItemKey = result.resourceName
            draft.providerVersion = result.etag
            // Photo bytes ride their own endpoint — never the fields
            // mask. Runs after create so the resourceName exists.
            if draft.photoData?.isEmpty == false {
                do {
                    draft = try await sendPhotoChange(.set(replacing: nil), of: draft, token: token)
                } catch {
                    // The contact exists now. Save it first, then deal with the photo alone.
                    photoFailure = error
                }
            }
        case .cardDAV:
            guard let collection else {
                throw WriteError.notWritable
            }
            let credential = try await davCredential(for: source)
            let vcard = preserveCard
                ? PIMVCardWriter.mergedVCard(for: draft, revisedAt: now())
                : PIMVCardWriter.vcard(for: draft, revisedAt: now())
            let result: PIMDAVContactWriter.WriteResult
            do {
                result = try await mapDAVError {
                    try await davWriter.create(
                        draft,
                        vcard: vcard,
                        in: collection,
                        credential: credential
                    )
                }
            } catch {
                guard let saved = try await savedContact(
                    draft, vcard: vcard, in: collection, source: source, credential: credential,
                    after: error, existing: policy
                ) else { throw error }
                try await store(saved, superseding: supersedingLocalID)
                return saved
            }
            draft.providerItemKey = result.resourceURL.absoluteString
            draft.providerVersion = result.etag
            draft.collectionID = collection.id
            draft.rawPayload = vcard
        case .calDAV:
            throw WriteError.unsupportedProvider
        }
        // id is immutable identity — re-anchor the stored record onto
        // the provider-assigned item key via the memberwise init rather
        // than mutating the draft in place.
        let stored = PIMContact(
            id: PIMContact.makeID(
                sourceID: source.id,
                providerItemKey: draft.providerItemKey
            ),
            sourceID: source.id,
            collectionID: draft.collectionID,
            providerItemKey: draft.providerItemKey,
            providerVersion: draft.providerVersion,
            uid: draft.uid,
            displayName: draft.displayName,
            givenName: draft.givenName,
            familyName: draft.familyName,
            nickname: draft.nickname,
            organization: draft.organization,
            jobTitle: draft.jobTitle,
            note: draft.note,
            emails: draft.emails,
            phones: draft.phones,
            addresses: draft.addresses,
            dates: draft.dates,
            urls: draft.urls,
            photoURL: draft.photoURL,
            photoData: draft.photoData,
            groupKeys: draft.groupKeys,
            rawPayload: draft.rawPayload,
            providerUpdatedAt: draft.providerUpdatedAt,
            syncedAt: now()
        )
        try await store(stored, superseding: supersedingLocalID)
        if let photoFailure {
            try await finishPhotoLater(.set(replacing: nil), for: stored, after: photoFailure)
        }
        return stored
    }

    /// Queues only the photo change of a Google contact whose other fields are saved.
    @discardableResult
    private func finishPhotoLater(
        _ change: PIMContactPhotoChange,
        for contact: PIMContact,
        after error: any Error
    ) async throws -> PIMOfflineWriteOperation.ID {
        guard let offlineQueue else { throw error }
        var operation = PIMOfflineWriteOperation(
            sourceID: contact.sourceID,
            payload: .updateContact(contact: contact),
            localItemID: contact.id,
            itemTitle: contact.displayName,
            createdAt: now()
        )
        operation.isPhotoOnly = true
        operation.photoChange = change
        if case .conflicted(let reason, let message) = Self.mapReplayError(error, of: operation) {
            try await offlineQueue.recordConflict(PIMOfflineWriteConflict(
                operation: operation, reason: reason, message: message, detectedAt: now()
            ))
        } else {
            try await offlineQueue.enqueue(operation)
        }
        return operation.id
    }

    /// Sends a photo change that failed earlier. The user's later choices have dropped it from the
    /// queue, so it is only left out when the contact is gone.
    private func performPhotoChange(
        _ change: PIMContactPhotoChange,
        of queued: PIMContact,
        source: PIMSource,
        isRetry: Bool
    ) async throws {
        guard source.provider == .google, queued.sourceID == source.id, canWrite(source: source, collection: nil) else {
            throw WriteError.notWritable
        }
        guard let cached = try await storedRecord(matching: queued, source: source) else { return }
        // Google takes a photo without an ETag. One that has appeared since can be newer than this change.
        if !isRetry, let photoURL = cached.photoURL, photoURL != change.replacedPhotoURL { throw WriteError.conflict }
        var target = cached
        target.photoData = queued.photoData
        let saved = try await sendPhotoChange(change, of: target, token: googleToken(for: source))
        guard var current = try await storedRecord(matching: queued, source: source) else { return }
        if current == cached {
            current = saved
        } else if current.photoURL == cached.photoURL, current.photoData == cached.photoData {
            // The contact was edited or synced in the meantime. Its ETag no longer fits the answer.
            current.photoURL = saved.photoURL
            current.photoData = saved.photoData
        }
        try await store(current)
    }

    /// The card an earlier or interrupted create left on the server, when `policy` allows taking it over.
    private func savedContact(
        _ contact: PIMContact,
        vcard: String,
        in collection: PIMCollection,
        source: PIMSource,
        credential: CalDAVCredential,
        after error: any Error,
        existing policy: PIMExistingItemPolicy
    ) async throws -> PIMContact? {
        let isTaken = error as? WriteError == .conflict
        let isUnclear = policy == .adoptSameContent && PIMOfflineWriteErrorClassifier.mayHaveBeenSaved(error)
        guard policy != .conflict, isTaken || isUnclear else { return nil }
        let saved: (body: String, etag: String?, resourceURL: URL)?
        do {
            saved = try await mapDAVError { try await davWriter.existing(contact, in: collection, credential: credential) }
        } catch let lookupError {
            throw isTaken ? lookupError : error
        }
        guard let saved, var record = PIMDAVContactSync.record(
            from: saved.body, href: saved.resourceURL.absoluteString, etag: saved.etag, collection: collection, source: source
        ), record.uid == contact.uid else { return nil }
        if policy == .adoptSameContent {
            // Servers may convert the photo and stamp their own revision.
            let cards = [vcard, saved.body].map { text -> PIMVCardParser.ParsedContact? in
                var card = PIMVCardParser.parse(text)
                card?.revisedAt = nil
                card?.photoData = nil
                card?.photoURL = nil
                return card
            }
            guard cards[0] == cards[1] else { return nil }
        }
        record.syncedAt = now()
        return record
    }

    /// Moves a synced card between writable books on one account. Neither half can
    /// be queued independently. A failed conditional delete leaves both copies.
    @discardableResult
    public func move(
        _ contact: PIMContact,
        from origin: PIMCollection,
        to destination: PIMCollection,
        source: PIMSource
    ) async throws -> PIMContact {
        guard source.provider == .cardDAV, contact.sourceID == source.id, contact.collectionID == origin.id,
              origin.id != destination.id, origin.providerKey != destination.providerKey,
              canWrite(source: source, collection: origin), canWrite(source: source, collection: destination)
        else { throw WriteError.notWritable }
        guard let stored = try await storedRecord(matching: contact, source: source),
              stored.providerItemKey == contact.providerItemKey,
              !PIMOfflineWriteOperation.isOfflinePendingKey(stored.providerItemKey),
              let version = stored.providerVersion, version == contact.providerVersion,
              !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, version != "*"
        else { throw WriteError.conflict }
        try await checkMoveSource(stored, source: source)
        var copy = contact
        copy.collectionID = destination.id
        copy.rawPayload = stored.rawPayload ?? contact.rawPayload
        let created = try await performCreate(
            copy, in: destination, source: source, supersedingLocalID: nil, existing: .adoptSameContent, preserveCard: true
        )
        guard created.id != stored.id else { throw WriteError.conflict }
        try await checkMoveSource(stored, source: source)
        try await performDelete(stored, extraRemovedIDs: [], source: source, preserveReplacement: true)
        return created
    }

    private func checkMoveSource(_ stored: PIMContact, source: PIMSource) async throws {
        // An optimistic edit can retain the same ETag until replay succeeds.
        if let pending = try await offlineQueue?.pendingWrites(for: source.id),
           pending.contains(where: {
               $0.localItemID == stored.id || $0.payload.targetProviderItemKey == stored.providerItemKey
           }) {
            throw WriteError.conflict
        }
        guard try await storedRecord(matching: stored, source: source) == stored else { throw WriteError.conflict }
    }

    // MARK: - Update

    /// Replaces the writable fields of a cached contact under its
    /// stored version precondition. CardDAV merges the model's managed
    /// properties into the stored raw payload so unknown vCard fields
    /// survive; Google scopes the write to an updatePersonFields mask
    /// for the same guarantee. Returns the updated cache record.
    ///
    /// Callers may hold a copy older than the last sync, so the write
    /// re-resolves the target through the cache (same contract as
    /// `PIMEventWriteService`). The etag/href the provider sees always
    /// comes from the synced record; a remote change sync has not
    /// merged still conflicts.
    @discardableResult
    public func update(
        _ contact: PIMContact,
        source: PIMSource
    ) async throws -> PIMContact {
        guard contact.sourceID == source.id, canWrite(source: source, collection: nil) else {
            throw WriteError.notWritable
        }
        let stored = try await storedRecord(matching: contact, source: source)
        let target = Self.rebased(contact, on: stored, source: source)
        let photoChange = Self.changeToPhoto(in: target, replacing: stored, source: source)
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(target.providerItemKey) {
            return try await enqueueOptimisticUpdate(
                target,
                photoChange: photoChange,
                supersedingID: contact.id,
                source: source,
                queue: offlineQueue
            )
        }
        do {
            return try await performUpdate(
                target,
                photoChange: photoChange,
                source: source,
                supersedingID: contact.id
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            return try await enqueueOptimisticUpdate(
                target,
                photoChange: photoChange,
                supersedingID: contact.id,
                source: source,
                queue: offlineQueue
            )
        }
    }

    /// What an edit does to the photo of a Google contact. CardDAV sends the photo inside the vCard.
    private static func changeToPhoto(
        in edit: PIMContact,
        replacing stored: PIMContact?,
        source: PIMSource
    ) -> PIMContactPhotoChange {
        guard source.provider == .google else { return .keep }
        if let photo = edit.photoData, !photo.isEmpty {
            // The cache has no address for a photo that is not on the server yet.
            let isSent = stored?.photoURL != nil && stored?.photoData == photo
            return isSent ? .keep : .set(replacing: stored?.photoURL)
        }
        let hadPhoto = stored?.photoURL != nil || stored?.photoData != nil
        return edit.photoURL == nil && hadPhoto ? .remove(replacing: stored?.photoURL) : .keep
    }

    private func enqueueOptimisticUpdate(
        _ target: PIMContact,
        photoChange: PIMContactPhotoChange,
        supersedingID: PIMContact.ID,
        source: PIMSource,
        queue: PIMOfflineWriteQueue
    ) async throws -> PIMContact {
        var optimistic = target
        if source.provider == .cardDAV {
            optimistic.rawPayload = PIMVCardWriter.mergedVCard(
                for: optimistic,
                revisedAt: now()
            )
        }
        if photoChange != .keep { optimistic.photoURL = nil }
        optimistic.syncedAt = now()
        let record = reanchored(optimistic)
        try await store(record, superseding: supersedingID)
        var operation = PIMOfflineWriteOperation(
            sourceID: source.id,
            payload: .updateContact(contact: record),
            localItemID: record.id,
            itemTitle: record.displayName,
            createdAt: now()
        )
        operation.photoChange = photoChange
        try await queue.enqueue(operation)
        return record
    }

    private func performUpdate(
        _ contact: PIMContact,
        photoChange: PIMContactPhotoChange,
        source: PIMSource,
        supersedingID: PIMContact.ID?
    ) async throws -> PIMContact {
        var updated = contact
        var photoFailure: (any Error)?
        switch source.provider {
        case .google:
            let token = try await googleToken(for: source)
            let result = try await mapGoogleError {
                try await googleWriter.update(
                    updated,
                    accessToken: token
                )
            }
            updated.providerVersion = result.etag
            if photoChange == .keep {
                // Another change may have sent the photo since this one was made.
                let current = try await storedRecord(matching: updated, source: source) ?? updated
                updated.photoURL = current.photoURL
                updated.photoData = current.photoData
            }
            do {
                updated = try await sendPhotoChange(photoChange, of: updated, token: token)
            } catch {
                // The other fields are saved now, so sending them again would only meet a new ETag.
                photoFailure = error
                updated.photoURL = nil
            }
        case .cardDAV:
            let credential = try await davCredential(for: source)
            let vcard = PIMVCardWriter.mergedVCard(
                for: updated,
                revisedAt: now()
            )
            let result = try await mapDAVError {
                try await davWriter.update(
                    updated,
                    vcard: vcard,
                    credential: credential
                )
            }
            updated.providerVersion = result.etag
            updated.rawPayload = vcard
        case .calDAV:
            throw WriteError.unsupportedProvider
        }
        updated.syncedAt = now()
        let record = reanchored(updated)
        try await store(record, superseding: supersedingID)
        if photoChange != .keep {
            var waiting: PIMOfflineWriteOperation.ID?
            if let photoFailure { waiting = try await finishPhotoLater(photoChange, for: record, after: photoFailure) }
            await offlineQueue?.dropPhotoChanges(of: record, except: waiting)
        }
        return record
    }

    /// Sends the photo of a Google contact after its other fields and
    /// returns the contact as it is then. The new ETag covers every
    /// field, so it is only used together with the content Google sent
    /// with it. Alone it would hide a change from another device.
    private func sendPhotoChange(
        _ change: PIMContactPhotoChange,
        of contact: PIMContact,
        token: String
    ) async throws -> PIMContact {
        let answer: PIMContact?
        switch change {
        case .keep:
            return contact
        case .set:
            answer = try await mapGoogleError {
                try await googleWriter.updatePhoto(contact, photoData: contact.photoData ?? Data(), accessToken: token)
            }
        case .remove:
            answer = try await mapGoogleError {
                try await googleWriter.deletePhoto(contact, accessToken: token)
            }
        }
        var saved = answer ?? contact
        saved.photoURL = answer?.photoURL
        saved.photoData = contact.photoData
        saved.syncedAt = now()
        return saved
    }

    // MARK: - Delete

    /// Deletes a cached contact remotely, then removes it from the
    /// cache. A remote 404 still clears the local record — the desired
    /// end state already held.
    public func delete(
        _ contact: PIMContact,
        source: PIMSource
    ) async throws {
        guard contact.sourceID == source.id, canWrite(source: source, collection: nil) else {
            throw WriteError.notWritable
        }
        // Same staleness contract as update: the remote delete and its
        // precondition address the synced record, not the caller's
        // possibly older copy.
        let stored = try await storedRecord(matching: contact, source: source)
        var target = contact
        if let stored {
            target.providerItemKey = stored.providerItemKey
            target.providerVersion = stored.providerVersion
        }
        if let offlineQueue,
           PIMOfflineWriteOperation.isOfflinePendingKey(target.providerItemKey) {
            try await removeFromCache(
                ids: [contact.id, stored?.id, target.id].compactMap { $0 },
                sourceID: source.id
            )
            try await offlineQueue.enqueue(
                PIMOfflineWriteOperation(
                    sourceID: source.id,
                    payload: .deleteContact(contact: target),
                    localItemID: target.id,
                    itemTitle: target.displayName,
                    createdAt: now()
                )
            )
            return
        }
        do {
            try await performDelete(
                target,
                extraRemovedIDs: [contact.id, stored?.id].compactMap { $0 },
                source: source
            )
        } catch {
            guard let offlineQueue,
                  PIMOfflineWriteErrorClassifier.shouldQueueOffline(error)
            else { throw error }
            try await removeFromCache(
                ids: [contact.id, stored?.id, target.id].compactMap { $0 },
                sourceID: source.id
            )
            try await offlineQueue.enqueue(
                PIMOfflineWriteOperation(
                    sourceID: source.id,
                    payload: .deleteContact(contact: target),
                    localItemID: target.id,
                    itemTitle: target.displayName,
                    createdAt: now()
                )
            )
        }
    }

    private func performDelete(
        _ target: PIMContact,
        extraRemovedIDs: [PIMContact.ID],
        source: PIMSource,
        preserveReplacement: Bool = false
    ) async throws {
        switch source.provider {
        case .google:
            let token = try await googleToken(for: source)
            try await mapGoogleError {
                try await googleWriter.delete(
                    target,
                    accessToken: token
                )
            }
        case .cardDAV:
            let credential = try await davCredential(for: source)
            try await mapDAVError {
                try await davWriter.delete(target, credential: credential)
            }
        case .calDAV:
            throw WriteError.unsupportedProvider
        }
        var removedIDs = extraRemovedIDs
        removedIDs.append(target.id)
        removedIDs.append(
            PIMContact.makeID(
                sourceID: source.id,
                providerItemKey: target.providerItemKey
            )
        )
        try await removeFromCache(ids: removedIDs, sourceID: source.id, matching: preserveReplacement ? target : nil)
    }

    private func removeFromCache(
        ids: [PIMContact.ID],
        sourceID: PIMSource.ID,
        matching expected: PIMContact? = nil
    ) async throws {
        var remaining = try await contactStore.contacts(for: sourceID)
        remaining.removeAll { ids.contains($0.id) && (expected == nil || $0 == expected) }
        try await contactStore.saveContacts(remaining, for: sourceID)
        NotificationCenter.default.post(name: .pimContactsCacheDidChange, object: nil)
    }

    // MARK: - Offline replay

    /// Replays queued contact writes for `sourceID` in strict FIFO order.
    @discardableResult
    public func replayPendingWrites(
        for sourceID: PIMSource.ID
    ) async -> PIMOfflineWriteReplaySummary {
        guard let offlineQueue else { return PIMOfflineWriteReplaySummary() }
        return await offlineQueue.replayPendingWrites(for: sourceID) { op, context in
            await self.replayOperation(op, context: context)
        }
    }

    /// Replays queued contact writes across all contacts sources.
    @discardableResult
    public func replayAllPendingWrites() async -> PIMOfflineWriteReplaySummary {
        guard offlineQueue != nil else { return PIMOfflineWriteReplaySummary() }
        let sources = await (try? coordinator.allSources()) ?? []
        var total = PIMOfflineWriteReplaySummary()
        for source in sources where source.kind == .contacts {
            let sub = await replayPendingWrites(for: source.id)
            total.merge(sub)
        }
        return total
    }

    /// Executes one queued contact operation during FIFO replay.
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
            case .createContact(let contact, let collection):
                guard contact.sourceID == source.id, canWrite(source: source, collection: collection) else {
                    throw WriteError.notWritable
                }
                let created = try await performCreate(
                    contact,
                    in: collection,
                    source: source,
                    supersedingLocalID: operation.localItemID,
                    existing: .adoptSameUID
                )
                return .succeeded(
                    rekeyedItemKey: created.providerItemKey,
                    updatedVersion: created.providerVersion
                )

            case .updateContact(let queued) where operation.isPhotoOnly:
                try await performPhotoChange(
                    operation.photoChange ?? .set(replacing: queued.photoURL),
                    of: queued, source: source, isRetry: context.resolveLatestPrecondition
                )
                // No ETag, because an edit that came in meanwhile must notice a change from another device.
                return .succeeded()

            case .updateContact(let pending):
                let (contact, storedID) = try await replayTarget(pending, source: source, context: context)
                let saved = try await performUpdate(
                    contact,
                    photoChange: queuedPhotoChange(of: operation, contact: contact, source: source),
                    source: source,
                    supersedingID: storedID ?? pending.id
                )
                return .succeeded(
                    rekeyedItemKey: saved.providerItemKey,
                    updatedVersion: saved.providerVersion
                )

            case .deleteContact(let pending):
                let (contact, storedID) = try await replayTarget(pending, source: source, context: context)
                try await performDelete(
                    contact,
                    extraRemovedIDs: [operation.localItemID, pending.id, storedID].compactMap { $0 },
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
                // Google cannot tell whether this attempt got through, so do not repeat it.
                return .conflicted(reason: .outcomeUnknown, message: error.localizedDescription)
            }
            return Self.mapReplayError(error, of: operation)
        }
    }

    /// Queue files from before Brev recorded the change hold photo bytes only when they are to be
    /// sent. A removal can only be seen in the cache.
    private func queuedPhotoChange(
        of operation: PIMOfflineWriteOperation,
        contact: PIMContact,
        source: PIMSource
    ) async throws -> PIMContactPhotoChange {
        if let change = operation.photoChange { return change }
        if contact.photoData?.isEmpty == false { return .set(replacing: contact.photoURL) }
        return try await Self.changeToPhoto(
            in: contact, replacing: storedRecord(matching: contact, source: source), source: source
        )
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

    /// Inserts or replaces the record inside the source's cached
    /// contact list — the sync engine owns full-generation saves, so
    /// the write path patches the single record instead. `superseding`
    /// names the caller's earlier record id when the write re-keyed
    /// onto a renamed href: that stale row goes away with the patch.
    private func store(
        _ contact: PIMContact,
        superseding staleID: PIMContact.ID? = nil
    ) async throws {
        var contacts = try await contactStore.contacts(
            for: contact.sourceID
        )
        if let staleID, staleID != contact.id {
            contacts.removeAll { $0.id == staleID }
        }
        if let index = contacts.firstIndex(where: {
            $0.id == contact.id
        }) {
            contacts[index] = contact
        } else {
            contacts.append(contact)
        }
        try await contactStore.saveContacts(
            contacts,
            for: contact.sourceID
        )
        NotificationCenter.default.post(name: .pimContactsCacheDidChange, object: nil)
    }

    /// A queued operation keeps its original precondition until the user chooses Retry.
    /// Validate the effective href even when an earlier create just assigned it.
    private func replayTarget(
        _ pending: PIMContact,
        source: PIMSource,
        context: PIMOfflineWriteReplayContext
    ) async throws -> (PIMContact, PIMContact.ID?) {
        guard pending.sourceID == source.id, canWrite(source: source, collection: nil) else {
            throw WriteError.notWritable
        }
        var target = pending
        if let key = context.rekeyedItemKey {
            target.providerItemKey = key
            target.providerVersion = context.updatedVersion
        } else if let version = context.updatedVersion {
            target.providerVersion = version
        }
        let retry = context.resolveLatestPrecondition && context.rekeyedItemKey == nil && context.updatedVersion == nil
        guard retry || source.provider == .cardDAV else { return (target, nil) }
        let stored = try await storedRecord(matching: target, source: source)
        guard retry else { return (target, nil) }
        return (Self.rebased(target, on: stored, source: source), stored?.id)
    }

    /// Keep the vCard used for preserving unedited properties paired with its ETag.
    private static func rebased(_ contact: PIMContact, on stored: PIMContact?, source: PIMSource) -> PIMContact {
        guard let stored else { return contact }
        var target = contact
        target.providerItemKey = stored.providerItemKey
        target.providerVersion = stored.providerVersion
        if source.provider == .cardDAV, let raw = stored.rawPayload {
            target.rawPayload = raw
        }
        return target
    }

    /// A CardDAV move can leave the same UID in two books. Follow a rename only
    /// inside the original book and refuse to write through a reused href.
    private func storedRecord(matching contact: PIMContact, source: PIMSource) async throws -> PIMContact? {
        let contacts = try await contactStore.contacts(for: source.id)
        if let exact = contacts.first(where: { $0.providerItemKey == contact.providerItemKey }) {
            if source.provider == .cardDAV {
                guard contact.uid == exact.uid, contact.collectionID == exact.collectionID else { throw WriteError.conflict }
                if contact.uid == nil, contact.providerVersion != exact.providerVersion { throw WriteError.conflict }
            }
            return exact
        }
        guard let uid = contact.uid, !uid.isEmpty else { return nil }
        if source.provider == .google { return contacts.first { $0.uid == uid } }
        guard let book = contact.collectionID else { return nil }
        let matches = contacts.filter { $0.collectionID == book && $0.uid == uid }
        guard matches.count <= 1 else { throw WriteError.conflict }
        return matches.first
    }

    /// Re-anchors the record onto the provider key the write actually
    /// targeted — the id embeds the key, so a re-resolved key needs a
    /// rebuilt identity rather than a mutation.
    private func reanchored(_ contact: PIMContact) -> PIMContact {
        let id = PIMContact.makeID(
            sourceID: contact.sourceID,
            providerItemKey: contact.providerItemKey
        )
        guard id != contact.id else { return contact }
        return PIMContact(
            id: id,
            sourceID: contact.sourceID,
            collectionID: contact.collectionID,
            providerItemKey: contact.providerItemKey,
            providerVersion: contact.providerVersion,
            uid: contact.uid,
            displayName: contact.displayName,
            givenName: contact.givenName,
            familyName: contact.familyName,
            nickname: contact.nickname,
            organization: contact.organization,
            jobTitle: contact.jobTitle,
            note: contact.note,
            emails: contact.emails,
            phones: contact.phones,
            addresses: contact.addresses,
            dates: contact.dates,
            urls: contact.urls,
            photoURL: contact.photoURL,
            photoData: contact.photoData,
            groupKeys: contact.groupKeys,
            rawPayload: contact.rawPayload,
            providerUpdatedAt: contact.providerUpdatedAt,
            syncedAt: contact.syncedAt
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

    // MARK: - Error mapping

    private func mapGoogleError<T>(
        _ work: () async throws -> T
    ) async throws -> T {
        do {
            return try await work()
        } catch let error as GooglePeopleContactWriter.WriteError {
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
        } catch let error as PIMDAVContactWriter.WriteError {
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
