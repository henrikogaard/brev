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

/// Service-level contacts-sync failures that are not adapter errors.
public enum PIMContactSyncServiceError: Error, Sendable, Hashable, LocalizedError {
    /// No source exists for the requested ID.
    case unknownSource
    /// The source is disconnected or still connecting; reconnect first.
    case sourceNotReady
    /// The source record has no usable credential path.
    case missingCredential
    /// This session cannot resolve a Google access token.
    case googleAuthorizationUnavailable
    /// The source does not serve contacts.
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
                localized: "This account doesn't offer contacts.",
                bundle: .module
            )
        }
    }
}

/// Owns contact sync and the cached contact set per contacts source
/// (ADR-0072 sync rules 1–3).
///
/// Sync is always user-initiated in this slice — a Sync Now action or
/// the enable gesture — so it adds no background network traffic
/// (ADR-0006). CardDAV sources sync each visible address book
/// independently; Google sources sync the account-wide connections feed
/// once, with group memberships recorded on each contact. A failed scope
/// records an error and keeps its prior snapshot, so one unhealthy
/// address book never blanks the others. A new generation's cursor
/// commits only after its complete batch is saved; an expired cursor
/// retries once as a full sync.
public actor PIMContactSyncService {
    private let coordinator: PIMSourceCoordinator
    private let collectionStore: any PIMCollectionStore
    private let contactStore: any PIMContactStore
    private let cursorStore: any PIMContactSyncCursorStore
    private let credentials: any CalDAVCredentialStore
    private let googleSync: GooglePeopleContactSync
    private let davSync: PIMDAVContactSync
    /// Resolves a Google access token for a linked mail account ID.
    /// Injected by the session so this package stays provider-agnostic.
    private let googleAccessToken: (@Sendable (String) async throws -> String)?
    private let now: () -> Date

    public init(
        coordinator: PIMSourceCoordinator,
        collectionStore: any PIMCollectionStore,
        contactStore: any PIMContactStore,
        cursorStore: any PIMContactSyncCursorStore,
        credentials: any CalDAVCredentialStore,
        googleSync: GooglePeopleContactSync = GooglePeopleContactSync(),
        davSync: PIMDAVContactSync = PIMDAVContactSync(),
        googleAccessToken: (@Sendable (String) async throws -> String)? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.coordinator = coordinator
        self.collectionStore = collectionStore
        self.contactStore = contactStore
        self.cursorStore = cursorStore
        self.credentials = credentials
        self.googleSync = googleSync
        self.davSync = davSync
        self.googleAccessToken = googleAccessToken
        self.now = now
    }

    /// Statuses from which a sync may run.
    private static let syncableStatuses: Set<PIMSourceStatus> = [
        .ready, .syncing, .permissionLimited, .failed
    ]

    // MARK: - Queries

    /// Cached contacts for a source, sorted by display name. Offline
    /// browsing reads only this cache — it never issues provider
    /// requests.
    public func contacts(for sourceID: PIMSource.ID) async throws -> [PIMContact] {
        try await contactStore
            .contacts(for: sourceID)
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare(
                    $1.displayName
                ) == .orderedAscending
            }
    }

    /// Cached contacts belonging to one group/address book. CardDAV
    /// records match by collection; Google records match by group
    /// membership key.
    public func contacts(
        for sourceID: PIMSource.ID,
        collectionID: PIMCollection.ID
    ) async throws -> [PIMContact] {
        let all = try await contacts(for: sourceID)
        return all.filter {
            $0.collectionID == collectionID
                || $0.groupKeys.contains(collectionID)
        }
    }

    /// Local search over cached fields — names, nicknames,
    /// organizations, emails and phones. Never contacts the provider
    /// (ADR-0072 sync rule 1).
    public func searchContacts(
        matching query: String,
        for sourceID: PIMSource.ID,
        limit: Int = 50
    ) async throws -> [PIMContact] {
        let needle = query.trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard !needle.isEmpty else { return [] }
        return try await contacts(for: sourceID)
            .filter { contact in
                contact.displayName.lowercased().contains(needle)
                    || contact.nickname?.lowercased().contains(needle) == true
                    || contact.givenName?.lowercased().contains(needle) == true
                    || contact.familyName?.lowercased().contains(needle) == true
                    || contact.organization?.lowercased().contains(needle) == true
                    || contact.emails.contains {
                        $0.value.lowercased().contains(needle)
                    }
                    || contact.phones.contains {
                        $0.value.lowercased().contains(needle)
                    }
            }
            .prefix(limit)
            .map { $0 }
    }

    /// The cached contact that carries this exact email address on a
    /// source, or nil. Case-insensitive, trimmed; reads the local cache
    /// only — never contacts the provider (#10).
    public func contact(
        matchingEmail email: String,
        for sourceID: PIMSource.ID
    ) async throws -> PIMContact? {
        let needle = email.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !needle.isEmpty else { return nil }
        return try await contacts(for: sourceID)
            .first { contact in
                contact.emails.contains {
                    $0.value.trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased() == needle
                }
            }
    }

    // MARK: - Sync

    /// Syncs a contacts source: the account-wide connections feed for
    /// Google, or each visible address book for CardDAV. Hidden
    /// collections keep their cached records but do not sync.
    @discardableResult
    public func syncNow(
        sourceID: PIMSource.ID
    ) async throws -> PIMContactSyncSummary {
        guard let source = try await coordinator.source(id: sourceID) else {
            throw PIMContactSyncServiceError.unknownSource
        }
        guard source.kind == .contacts else {
            throw PIMContactSyncServiceError.unsupportedKind
        }
        guard Self.syncableStatuses.contains(source.status) else {
            throw PIMContactSyncServiceError.sourceNotReady
        }
        _ = try? await coordinator.markStatus(.syncing, for: sourceID)

        var summary = PIMContactSyncSummary()
        if source.provider == .google {
            await syncGoogleSource(source, into: &summary)
        } else {
            await syncDAVCollections(source, into: &summary)
        }

        // An auth rejection already moved the source to
        // authenticationRequired — that state is more actionable than a
        // generic failure and must not be overwritten.
        if let current = try? await coordinator.source(id: sourceID),
           current.status == .authenticationRequired {
            return summary
        }

        if summary.failures.isEmpty {
            _ = try? await coordinator.markStatus(.ready, for: sourceID)
        } else if summary.syncedScopes == 0 {
            _ = try? await coordinator.markStatus(
                .failed,
                for: sourceID,
                detail: summary.failures.first?.message
            )
        } else {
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
    /// offline change. A contact the server never received is removed.
    ///
    /// Throws before changing the cache when the server copy cannot be
    /// read, so the change can stay listed.
    public func restoreServerCopy(
        discarding operation: PIMOfflineWriteOperation
    ) async throws {
        guard operation.kind == .contacts else { throw PIMContactSyncServiceError.unsupportedKind }
        let itemKey = operation.payload.targetProviderItemKey
        var current: [PIMContact] = []
        if let itemKey {
            // The unsent create still owns a contact the server never had.
            guard !PIMOfflineWriteOperation.isOfflinePendingKey(itemKey) else { return }
            current = try await serverContacts(
                collectionID: operation.payload.targetCollectionID,
                sourceID: operation.sourceID
            ).filter { $0.providerItemKey == itemKey }
        }
        let cached = try await contactStore.contacts(for: operation.sourceID)
        if case .updateContact(let discarded) = operation.payload,
           try await coordinator.source(id: operation.sourceID)?.provider == .google {
            // Another photo than the discarded one still waits.
            current = Self.keepingUnsentPhotos(in: current, from: cached.filter { $0.photoData != discarded.photoData })
        }
        let others = cached.filter { $0.id != operation.localItemID && $0.providerItemKey != itemKey }
        try await contactStore.saveContacts(others + current, for: operation.sourceID)
    }

    /// Lists every contact because an incremental feed cannot return one
    /// that has not changed on the server.
    private func serverContacts(
        collectionID: PIMCollection.ID?,
        sourceID: PIMSource.ID
    ) async throws -> [PIMContact] {
        guard let source = try await coordinator.source(id: sourceID) else {
            throw PIMContactSyncServiceError.unknownSource
        }
        guard Self.syncableStatuses.contains(source.status) else {
            throw PIMContactSyncServiceError.sourceNotReady
        }
        if source.provider == .google {
            guard let accountID = source.linkedAccountID else {
                throw PIMContactSyncServiceError.missingCredential
            }
            guard let googleAccessToken else {
                throw PIMContactSyncServiceError.googleAuthorizationUnavailable
            }
            return try await googleSync.syncContacts(
                source: source,
                cursorToken: nil,
                accessToken: googleAccessToken(accountID)
            ).contacts
        }
        guard let account = source.credentialAccount,
              let credential = try await credentials.credential(for: account)
        else { throw PIMContactSyncServiceError.missingCredential }
        // The address book itself can be gone from the server.
        guard let collection = try await collectionStore.collections(for: sourceID)
            .first(where: { $0.id == collectionID })
        else { return [] }
        return try await davSync.syncCollection(
            collection,
            source: source,
            cursorToken: nil,
            cachedVersions: [:],
            credential: credential
        ).contacts
    }

    // MARK: - Google (account-wide)

    private func syncGoogleSource(
        _ source: PIMSource,
        into summary: inout PIMContactSyncSummary
    ) async {
        do {
            guard let accountID = source.linkedAccountID else {
                throw PIMContactSyncServiceError.missingCredential
            }
            guard let googleAccessToken else {
                throw PIMContactSyncServiceError
                    .googleAuthorizationUnavailable
            }
            let token = try await googleAccessToken(accountID)
            let cursor = try await cursorStore.cursor(
                for: source.id,
                scope: source.id
            )
            let cached = try await contactStore.contacts(for: source.id)
            var result = try await runGoogleSync(
                source: source,
                cursorToken: cursor?.token,
                accessToken: token
            )
            if result.nextCursorToken == nil {
                result.nextCursorToken = cursor?.token
            }
            let counts = try await commit(
                result,
                for: source,
                scope: source.id,
                cursor: cursor,
                cached: cached,
                scopeFilter: { _ in true }
            )
            summary.syncedScopes += 1
            summary.upsertedContacts += counts.upserted
            summary.removedContacts += counts.removed
        } catch let error as PIMContactSyncError
            where error == .authenticationRequired {
            _ = try? await coordinator.markStatus(
                .authenticationRequired,
                for: source.id,
                detail: PIMErrorText.text(for: error)
            )
            summary.failures.append(
                .init(scope: source.id, message: PIMErrorText.text(for: error))
            )
        } catch {
            summary.failures.append(
                .init(scope: source.id, message: PIMErrorText.text(for: error))
            )
        }
    }

    private func runGoogleSync(
        source: PIMSource,
        cursorToken: String?,
        accessToken: String
    ) async throws -> PIMContactSyncResult {
        do {
            return try await googleSync.syncContacts(
                source: source,
                cursorToken: cursorToken,
                accessToken: accessToken
            )
        } catch PIMContactSyncError.cursorExpired {
            guard cursorToken != nil else {
                throw PIMContactSyncError.cursorExpired
            }
            return try await googleSync.syncContacts(
                source: source,
                cursorToken: nil,
                accessToken: accessToken
            )
        }
    }

    // MARK: - CardDAV (per collection)

    private func syncDAVCollections(
        _ source: PIMSource,
        into summary: inout PIMContactSyncSummary
    ) async {
        let collections = await (try? collectionStore
            .collections(for: source.id)
            .filter(\.isVisible)) ?? []

        for collection in collections {
            do {
                let counts = try await syncDAVCollection(
                    collection,
                    source: source
                )
                summary.syncedScopes += 1
                summary.upsertedContacts += counts.upserted
                summary.removedContacts += counts.removed
            } catch let error as PIMContactSyncError
                where error == .authenticationRequired {
                // One credential serves every address book on the
                // source — a rejection cannot succeed for the rest.
                _ = try? await coordinator.markStatus(
                    .authenticationRequired,
                    for: source.id,
                    detail: PIMErrorText.text(for: error)
                )
                summary.failures.append(
                    .init(
                        scope: collection.id,
                        message: PIMErrorText.text(for: error)
                    )
                )
                return
            } catch {
                summary.failures.append(
                    .init(
                        scope: collection.id,
                        message: PIMErrorText.text(for: error)
                    )
                )
            }
        }
    }

    private func syncDAVCollection(
        _ collection: PIMCollection,
        source: PIMSource
    ) async throws -> (upserted: Int, removed: Int) {
        guard let account = source.credentialAccount,
              let credential = try await credentials.credential(
                  for: account
              )
        else {
            throw PIMContactSyncServiceError.missingCredential
        }
        let cursor = try await cursorStore.cursor(
            for: source.id,
            scope: collection.id
        )
        let cached = try await contactStore.contacts(for: source.id)
            .filter { $0.collectionID == collection.id }
        // Multiple components can share a DAV resource. Refetch if their ETags disagree.
        let cachedVersions = Dictionary(
            cached.map { ($0.providerItemKey, $0.providerVersion ?? "") },
            uniquingKeysWith: { first, next in first == next ? first : "" }
        )

        var result: PIMContactSyncResult
        do {
            result = try await davSync.syncCollection(
                collection,
                source: source,
                cursorToken: cursor?.token,
                cachedVersions: cachedVersions,
                credential: credential
            )
        } catch PIMContactSyncError.cursorExpired {
            guard cursor?.token != nil else {
                throw PIMContactSyncError.cursorExpired
            }
            result = try await davSync.syncCollection(
                collection,
                source: source,
                cursorToken: nil,
                cachedVersions: cachedVersions,
                credential: credential
            )
        }
        if result.nextCursorToken == nil {
            result.nextCursorToken = cursor?.token
        }
        return try await commit(
            result,
            for: source,
            scope: collection.id,
            cursor: cursor,
            cached: cached,
            scopeFilter: { $0.collectionID == collection.id }
        )
    }

    // MARK: - Commit

    /// Merges a scope result into the source's contact set and commits
    /// the generation before its cursor (ADR-0072 sync rule 1).
    private func commit(
        _ result: PIMContactSyncResult,
        for source: PIMSource,
        scope: String,
        cursor: PIMContactSyncCursor?,
        cached: [PIMContact],
        scopeFilter: (PIMContact) -> Bool
    ) async throws -> (upserted: Int, removed: Int) {
        let all = try await contactStore.contacts(for: source.id)
        var result = result
        if source.provider == .google { result.contacts = Self.keepingUnsentPhotos(in: result.contacts, from: all) }
        let inScope = all.filter(scopeFilter)
        let outOfScope = all.filter { !scopeFilter($0) }

        let local = PIMSyncLocalChanges(before: cached.filter(scopeFilter), now: inScope, key: \.providerItemKey)
        // The cursor would skip what the provider sent for a contact that changed here, so the next sync asks again.
        if local.overlap(result.contacts.map(\.providerItemKey) + result.removedItemKeys) {
            result.nextCursorToken = cursor?.token
        }
        let incoming = result.contacts.filter { !local.changedKeys.contains($0.providerItemKey) }
        var mergedInScope = local.kept(from: inScope, result: (
            isFullSnapshot: result.isFullSnapshot, keptKeys: result.keptItemKeys,
            upsertedKeys: incoming.map(\.providerItemKey), removedKeys: result.removedItemKeys
        ))
        mergedInScope = result.isFullSnapshot ? incoming + mergedInScope : mergedInScope + incoming
        mergedInScope = droppingStaleHrefs(
            in: mergedInScope,
            incoming: incoming
        )

        // An unchanged generation is already on disk. The first one is
        // always written, so an empty address book has a cache too.
        try await requireRegistered(source)
        if mergedInScope != inScope || cursor == nil {
            try await contactStore.saveContacts(
                outOfScope + mergedInScope,
                for: source.id
            )
        }
        try await requireRegistered(source)
        try await cursorStore.saveCursor(
            PIMContactSyncCursor(
                scope: scope,
                token: result.nextCursorToken,
                completedAt: now()
            ),
            for: source.id
        )
        return (result.contacts.count, result.removedItemKeys.count)
    }

    /// The user can remove the source while the provider answers. Nothing may be stored for it after that.
    private func requireRegistered(_ source: PIMSource) async throws {
        guard try await coordinator.source(id: source.id) != nil else { throw PIMContactSyncServiceError.unknownSource }
    }

    /// Google never returns the bytes of a photo. When it has no photo either, the cached bytes
    /// still wait to be sent.
    private static func keepingUnsentPhotos(in contacts: [PIMContact], from cached: [PIMContact]) -> [PIMContact] {
        let unsent = cached.filter { $0.photoURL == nil && $0.photoData != nil }
        return contacts.map { contact in
            guard contact.photoURL == nil else { return contact }
            var kept = contact
            kept.photoData = unsent.first { $0.providerItemKey == contact.providerItemKey }?.photoData
            return kept
        }
    }

    /// Drops cached records an incoming item supersedes by identity:
    /// a server-side rename reports the item at a new href while the
    /// dead-href copy stays cached (see `PIMSyncItemIdentity`).
    private func droppingStaleHrefs(
        in merged: [PIMContact],
        incoming: [PIMContact]
    ) -> [PIMContact] {
        var liveKeys: [PIMSyncItemIdentity: Set<String>] = [:]
        for contact in incoming {
            guard let uid = contact.uid else { continue }
            liveKeys[
                PIMSyncItemIdentity(uid: uid),
                default: []
            ].insert(contact.providerItemKey)
        }
        guard !liveKeys.isEmpty else { return merged }
        return merged.filter { contact in
            guard let uid = contact.uid,
                  let keys = liveKeys[PIMSyncItemIdentity(uid: uid)]
            else { return true }
            return keys.contains(contact.providerItemKey)
        }
    }
}
