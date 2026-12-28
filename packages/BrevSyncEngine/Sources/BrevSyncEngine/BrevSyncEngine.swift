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

import BrevBackend
import Foundation

// MARK: - BrevSyncEngine

/// Concrete implementation of `SyncEngineProtocol` backed by a persistent
/// SQLite store (ADR-0030).
///
/// ## Sync algorithm
///
/// Each `syncFolder` call executes one complete sync cycle for the given folder:
///
/// 1. Call the injected `FolderSyncOperation` to obtain a `FolderSyncResult`.
/// 2. Detect UIDVALIDITY changes; clear the local cache when one is found.
/// 3. Upsert received headers, skipping messages with queued local mutations
///    (`is_dirty = 1`).
/// 4. Delete expunged message IDs.
/// 5. Persist the updated `FolderSyncState`.
///
/// ## Tier selection
///
/// Tier is inferred from `FolderSyncResult.highestModSeq`: a non-nil value
/// means the server supports CONDSTORE and the sync engine records
/// `.condstore`; `nil` records `.uidScan`. The IMAP work itself (the
/// CHANGEDSINCE fetch vs. full UID SEARCH) is performed by the
/// `FolderSyncOperation` closure injected at call time — the engine only
/// interprets the result.
///
/// ## Pagination
///
/// `cachedHeaders` uses LIMIT/OFFSET pagination ordered by `(date DESC, uid
/// DESC)`. The page token is a string-encoded integer offset (`"50"`, `"100"`,
/// etc.).  `nil` token requests the first page.
///
/// ## Body storage
///
/// `cachedBody` reads raw RFC 5322 source bytes stored via `storeBody(_:for:account:)`,
/// which is a public method on the concrete type (not part of `SyncEngineProtocol`).
/// `IMAPSMTPBackend` can call it after fetching a message body to populate the cache.
public actor BrevSyncEngine: SyncEngineProtocol, MailLocalSearchIndex, MailConversationIndex, IMAPHeaderPageIndex {
    private static let pageSize = 50

    let store: any SyncStoreProtocol

    // MARK: Init

    /// Creates an engine backed by a new SQLite store at `databaseURL`.
    ///
    /// Defaults to `.defaultForDiskStore()`, which uses the persistent device-only
    /// Keychain key in normal processes so data remains decryptable across restarts
    /// and isolates automated test harnesses from the host login Keychain.
    public init(databaseURL: URL, cipher: LocalStoreCipher = .defaultForDiskStore()) throws {
        store = try SQLiteSyncStore(databaseURL: databaseURL, cipher: cipher)
    }

    /// Creates an engine with a custom store. Intended for unit tests.
    init(store: any SyncStoreProtocol) {
        self.store = store
    }

    // MARK: Convenience factory

    /// Returns the default database URL for a given account.
    public static func defaultDatabaseURL(accountID: String) -> URL {
        SQLiteSyncStore.defaultURL(accountID: accountID)
    }

    // MARK: SyncEngineProtocol — sync

    public func syncFolder(
        _ folder: Folder,
        for account: BrevAccount,
        using operation: FolderSyncOperation
    ) async throws {
        try await store.ensureAccount(id: account.id)

        let result = try await operation(account, folder)

        // Detect UIDVALIDITY change and clear stale cache.
        let existingState = await store.syncState(accountID: account.id, folderID: folder.id)
        if let prev = existingState?.uidValidity, prev != result.uidValidity {
            // Clear headers and sync state atomically so a crash cannot leave a
            // ghost folder (stale headers with no sync state, or vice versa).
            try await store.clearFolder(accountID: account.id, folderID: folder.id)
        }

        // Skip headers for messages that have queued local mutations.
        let dirtyIDs = await Set(store.dirtyMessageIDs(accountID: account.id))
        let headersToStore = result.updatedHeaders.filter { !dirtyIDs.contains($0.id) }
        if !headersToStore.isEmpty {
            try await store.upsertHeaders(headersToStore, accountID: account.id)
        }

        if !result.expungedMessageIDs.isEmpty {
            try await store.deleteHeaders(
                messageIDs: result.expungedMessageIDs,
                accountID: account.id
            )
        }

        // Persist the updated sync state.
        let tier: SyncTier = result.highestModSeq != nil ? .condstore : .uidScan
        let newState = FolderSyncState(
            folderID: folder.id,
            accountID: account.id,
            uidValidity: result.uidValidity,
            highestModSeq: result.highestModSeq,
            uidNext: result.uidNext,
            lastSyncDate: Date(),
            syncTier: tier
        )
        try await store.setSyncState(newState)
    }

    /// Walks only indexed reply links, with explicit partial coverage when work is bounded.
    public nonisolated func cachedConversation(
        around anchor: ConversationMember,
        excludingFolderIDs: Set<Folder.ID>
    ) async throws -> ConversationSnapshot {
        guard anchor.sourceID.accountID == anchor.sourceID.mailboxID else {
            throw ConversationLookupError.foreignSource
        }
        _ = try ConversationSnapshot(anchor: anchor.location, members: [anchor], coverage: .cached)
        try await validateConversationGeneration(anchor)
        let anchorReferences = anchor.effectiveReferences
        guard (anchorReferences ?? []).reduce(0, { $0 + $1.utf8.count }) <= 65536 else {
            throw ConversationLookupError.invalidMetadata
        }
        var pending = try ConversationMembershipResolver.identifiers(in: anchor.header.rfcMessageID)
        pending += try ConversationMembershipResolver.identifiers(in: anchor.header.inReplyTo)
        for value in anchorReferences ?? [] {
            pending += try ConversationMembershipResolver.identifiers(in: value)
        }
        let initialIdentifiers = Set(pending)
        pending = Array(initialIdentifiers.sorted().prefix(10000))
        var queued = Set(pending)
        var visited = Set<String>()
        var candidates: [ConversationLocation: ConversationMember] = [:]
        var partial = initialIdentifiers.count > pending.count
        let maxBatchIdentifiers = 400
        let perWaveCandidateLimit = 500
        while !pending.isEmpty {
            try Task.checkCancellation()
            let batchCapacity = min(maxBatchIdentifiers, max(0, 10000 - visited.count))
            guard batchCapacity > 0 else { partial = true; break }
            var batch: [String] = []
            batch.reserveCapacity(min(pending.count, batchCapacity))
            while batch.count < batchCapacity, !pending.isEmpty {
                let identifier = pending.removeLast()
                if visited.insert(identifier).inserted {
                    batch.append(identifier)
                }
            }
            guard !batch.isEmpty else { continue }
            let matches = try await store.conversationCandidates(
                identifiers: batch,
                source: anchor.sourceID,
                limit: perWaveCandidateLimit + 1
            )
            if matches.count > perWaveCandidateLimit { partial = true }
            for member in matches.prefix(perWaveCandidateLimit) where !excludingFolderIDs.contains(member.header.folderID) {
                // The selected header remains authoritative for its display and identity.
                guard member.header.id != anchor.header.id || member.header.folderID != anchor.header.folderID else { continue }
                guard candidates[member.location] == nil else { continue }
                guard candidates.count < 10000 else { partial = true; break }
                candidates[member.location] = member
                let memberLinks = ConversationMembershipResolver
                    .cachedLinkIdentifiers(for: member.header, references: member.references) ?? []
                for next in memberLinks where !queued.contains(next) {
                    guard queued.count < 10000 else { partial = true; break }
                    queued.insert(next)
                    pending.append(next)
                }
            }
            if candidates.count >= 10000 || visited.count >= 10000 { partial = true; break }
        }
        try Task.checkCancellation()
        try await validateConversationGeneration(anchor)
        var checkedFolders = Set<Folder.ID>()
        for member in candidates.values where member.folderGeneration != nil {
            if checkedFolders.insert(member.header.folderID).inserted {
                try await validateConversationGeneration(member)
            }
        }
        try Task.checkCancellation()
        let resolved = try ConversationMembershipResolver.cached(around: anchor, candidates: Array(candidates.values))
        return try ConversationSnapshot(anchor: resolved.anchor, members: resolved.members,
                                        coverage: partial ? .partial : .cached, excludedFolderIDs: Array(excludingFolderIDs),
                                        ambiguousIdentifiers: resolved.ambiguousIdentifiers)
    }

    private nonisolated func validateConversationGeneration(_ member: ConversationMember) async throws {
        guard let expected = member.folderGeneration else { return }
        let state = await store.syncState(accountID: member.sourceID.accountID, folderID: member.header.folderID)
        guard let current = state?.uidValidity, UInt64(exactly: current) == expected else {
            throw ConversationLookupError.invalidSnapshot
        }
    }

    // MARK: SyncEngineProtocol — reading cached data

    public nonisolated func cachedHeaders(
        for folder: Folder,
        account: BrevAccount,
        pageToken: String?
    ) async -> (headers: [MessageHeader], nextPageToken: String?)? {
        // Return nil (not an empty page) when no sync has ever completed for this folder.
        guard await store.syncState(accountID: account.id, folderID: folder.id) != nil else {
            return nil
        }

        let offset: Int
        if let pageToken {
            guard let parsedOffset = Int(pageToken) else { return nil }
            offset = parsedOffset
        } else {
            offset = 0
        }
        // Fetch one extra row to determine whether a next page exists.
        let fetched = await store.headers(
            accountID: account.id,
            folderID: folder.id,
            limit: Self.pageSize + 1,
            offset: offset
        )

        if fetched.count > Self.pageSize {
            return (
                headers: Array(fetched.prefix(Self.pageSize)),
                nextPageToken: "\(offset + Self.pageSize)"
            )
        }
        return (headers: fetched, nextPageToken: nil)
    }

    public nonisolated func cachedBody(
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async -> Data? {
        await store.body(accountID: account.id, messageID: messageID)
    }

    public nonisolated func cachedRawMessage(
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async -> Data? {
        await cachedBody(for: messageID, account: account)
    }

    /// Returns source bytes only when the cache records their original MIME provenance.
    public nonisolated func cachedOriginalRawMessage(for messageID: MessageHeader.ID, account: BrevAccount) async -> Data? {
        await store.originalBody(accountID: account.id, messageID: messageID)
    }

    /// Persists original source and provenance together using the normal content-cache lifecycle.
    public func storeOriginalRawMessage(_ data: Data, for messageID: MessageHeader.ID, account: BrevAccount) async {
        do {
            try await store.ensureAccount(id: account.id)
            try await store.storeOriginalBody(data, accountID: account.id, messageID: messageID)
        } catch { return }
    }

    public nonisolated func search(
        _ query: SearchQuery,
        account: BrevAccount,
        limit: Int = 200
    ) async -> [MessageHeader] {
        guard query.hasSearchCriteria else { return [] }
        return await store.searchHeaders(query, accountID: account.id, limit: limit)
    }

    public func storeHeaders(
        _ headers: [MessageHeader],
        account: BrevAccount
    ) async {
        guard !headers.isEmpty else { return }
        do {
            try await store.ensureAccount(id: account.id)
            let dirtyIDs = await Set(store.dirtyMessageIDs(accountID: account.id))
            let headersToStore = headers.filter { !dirtyIDs.contains($0.id) }
            guard !headersToStore.isEmpty else { return }
            try await store.upsertHeaders(headersToStore, accountID: account.id)
            await markFoldersCached(Set(headersToStore.map(\.folderID)), account: account)
        } catch {
            return
        }
    }

    /// Persists one server page atomically, propagating errors instead of reporting a false cache hit.
    public func storeIMAPPage(_ page: IMAPHeaderPageWrite, account: BrevAccount) async throws {
        try await store.ensureAccount(id: account.id)
        try await store.storeIMAPPage(page, accountID: account.id)
    }

    /// Returns paging metadata without decoding the folder's headers.
    public nonisolated func imapHeaderMetadata(
        folderID: Folder.ID,
        account: BrevAccount
    ) async throws -> IMAPHeaderMetadata? {
        guard let state = try await store.imapPageState(accountID: account.id, folderID: folderID) else { return nil }
        return IMAPHeaderMetadata(uidValidity: state.uidValidity, highestModSeq: state.highestModSeq,
                                  nextPageToken: state.nextPageToken)
    }

    /// Looks up explicitly requested IDs within their account and folder.
    public nonisolated func imapHeaders(
        ids: [MessageHeader.ID],
        folderID: Folder.ID,
        account: BrevAccount
    ) async throws -> [MessageHeader] {
        try await store.headersByID(ids, accountID: account.id, folderID: folderID)
    }

    /// Shares indexed reply-link traversal across every member of a cached page.
    public nonisolated func imapThreadingHeaders(
        for headers: [MessageHeader],
        folderID: Folder.ID,
        account: BrevAccount
    ) async throws -> [MessageHeader] {
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        let maximumCandidates = 10000
        var pending = Set(headers.flatMap { ConversationMembershipResolver.cachedLinkIdentifiers(for: $0) ?? [] })
        guard !pending.isEmpty else { return [] }
        var visited = Set<String>()
        if let sqliteStore = store as? SQLiteSyncStore {
            struct LocationKey: Hashable {
                let folderID: Folder.ID
                let uid: Int
            }
            var inputByUID: [Int: MessageHeader] = [:]
            inputByUID.reserveCapacity(headers.count)
            for header in headers where header.folderID == folderID {
                let uid = SQLiteSyncStore.uid(from: header.id)
                if uid > 0 {
                    inputByUID[uid] = header
                }
            }
            var excludedTargetUIDs = Set(inputByUID.keys)
            var seenLocations = Set<LocationKey>()
            var folderGenerations: [Folder.ID: UInt64] = [:]
            var targetHeaders: [MessageHeader.ID: MessageHeader] = [:]
            while !pending.isEmpty, seenLocations.count < maximumCandidates, visited.count < maximumCandidates {
                try Task.checkCancellation()
                let batch = Array(pending.sorted().prefix(min(400, maximumCandidates - visited.count)))
                pending.subtract(batch)
                visited.formUnion(batch)
                let matches = try sqliteStore.threadingCandidates(
                    identifiers: batch,
                    targetFolderID: folderID,
                    excludedTargetUIDs: excludedTargetUIDs,
                    source: source,
                    limit: maximumCandidates
                )
                for candidate in matches {
                    let location = LocationKey(folderID: candidate.folderID, uid: candidate.uid)
                    guard seenLocations.insert(location).inserted else { continue }
                    guard seenLocations.count <= maximumCandidates else { break }
                    if let generation = candidate.folderGeneration, folderGenerations[candidate.folderID] == nil {
                        folderGenerations[candidate.folderID] = generation
                    }
                    if let header = candidate.header {
                        targetHeaders[header.id] = header
                        excludedTargetUIDs.insert(candidate.uid)
                    } else if candidate.folderID == folderID,
                              let inputHeader = inputByUID[candidate.uid] {
                        targetHeaders[inputHeader.id] = inputHeader
                    }
                    for identifier in candidate.linkIdentifiers
                        where !visited.contains(identifier) && pending.count + visited.count < maximumCandidates {
                        pending.insert(identifier)
                    }
                }
            }
            for (checkedFolderID, expected) in folderGenerations {
                let state = await store.syncState(accountID: account.id, folderID: checkedFolderID)
                guard let current = state?.uidValidity, UInt64(exactly: current) == expected else {
                    throw ConversationLookupError.invalidSnapshot
                }
            }
            return targetHeaders.values.sorted { $0.id < $1.id }
        }
        var candidates: [ConversationLocation: ConversationMember] = [:]
        while !pending.isEmpty, candidates.count < maximumCandidates, visited.count < maximumCandidates {
            try Task.checkCancellation()
            let batch = Array(pending.sorted().prefix(min(400, maximumCandidates - visited.count)))
            pending.subtract(batch)
            visited.formUnion(batch)
            let matches = try await store.conversationCandidates(identifiers: batch, source: source, limit: maximumCandidates)
            for member in matches where candidates[member.location] == nil {
                guard candidates.count < maximumCandidates else { break }
                candidates[member.location] = member
                for identifier in ConversationMembershipResolver.cachedLinkIdentifiers(for: member.header) ?? []
                    where !visited.contains(identifier) && pending.count + visited.count < maximumCandidates {
                    pending.insert(identifier)
                }
            }
        }
        var checkedFolders = Set<Folder.ID>()
        for member in candidates.values where checkedFolders.insert(member.header.folderID).inserted {
            try await validateConversationGeneration(member)
        }
        return candidates.values.filter { $0.header.folderID == folderID }.map(\.header).sorted { $0.id < $1.id }
    }

    /// Compatibility snapshot for off-critical-path consumers during the staged migration.
    public func imapHeaderSnapshot(folderID: Folder.ID, account: BrevAccount) async throws -> IMAPMailboxHeaderCacheSnapshot? {
        try await store.imapSnapshot(accountID: account.id, folderID: folderID)
    }

    /// Atomically imports or updates rows, metadata and windows.
    public func storeIMAPSnapshot(_ snapshot: IMAPMailboxHeaderCacheSnapshot, folderID: Folder.ID,
                                  account: BrevAccount, importingLegacy: Bool) async throws {
        try await store.ensureAccount(id: account.id)
        try await store.storeIMAPSnapshot(snapshot, accountID: account.id, folderID: folderID, importingLegacy: importingLegacy)
    }

    /// Reads a selective cache-maintenance projection without decoding unrelated headers.
    public nonisolated func selectIMAPHeaders(
        _ selection: IMAPHeaderSelection,
        folderID: Folder.ID,
        account: BrevAccount
    ) async throws -> [MessageHeader] {
        try await store.selectIMAPHeaders(selection, accountID: account.id, folderID: folderID)
    }

    /// Checks whether retained legacy headers still need an ordinary server page fetch.
    public nonisolated func hasPendingIMAPRecovery(
        folderID: Folder.ID,
        account: BrevAccount
    ) async throws -> Bool {
        try await store.hasPendingIMAPRecovery(accountID: account.id, folderID: folderID)
    }

    /// Selects recovery-aware content reads without requiring a normal header row.
    public nonisolated func hasIMAPRecoveryRecord(
        messageID: MessageHeader.ID,
        account: BrevAccount
    ) async throws -> Bool {
        try await store.hasIMAPRecoveryRecord(accountID: account.id, messageID: messageID)
    }

    /// Commits freshly fetched source bytes together with their confirmation.
    public func storeConfirmedIMAPSource(
        _ source: IMAPMessageSource,
        messageID: MessageHeader.ID,
        account: BrevAccount
    ) async throws {
        try await store.ensureAccount(id: account.id)
        try await store.storeConfirmedIMAPSource(source.rawMessageData ?? Data(source.rawMessage.utf8),
                                                 isOriginal: source.rawMessageData != nil, accountID: account.id,
                                                 messageID: messageID)
    }

    /// Advances only the persisted folder watermark.
    public func updateIMAPModSeq(_ modSeq: UInt64, folderID: Folder.ID, account: BrevAccount) async throws {
        try await store.updateIMAPModSeq(modSeq, accountID: account.id, folderID: folderID)
    }

    private func markFoldersCached(_ folderIDs: Set<Folder.ID>, account: BrevAccount) async {
        for folderID in folderIDs {
            guard await store.syncState(accountID: account.id, folderID: folderID) == nil else {
                continue
            }
            try? await store.setSyncState(FolderSyncState(
                folderID: folderID,
                accountID: account.id,
                lastSyncDate: Date(),
                syncTier: .uidScan
            ))
        }
    }

    public func storeRawMessage(
        _ data: Data,
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async {
        await storeBody(data, for: messageID, account: account)
    }

    public func indexBodyText(
        _ bodyText: String,
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async {
        try? await store.indexBodyText(bodyText, accountID: account.id, messageID: messageID)
    }

    public func deleteMessages(
        _ messageIDs: [MessageHeader.ID],
        account: BrevAccount
    ) async {
        try? await store.deleteHeaders(messageIDs: messageIDs, accountID: account.id)
    }

    public func deleteRawMessages(
        _ messageIDs: [MessageHeader.ID],
        account: BrevAccount
    ) async {
        try? await store.deleteBodies(messageIDs: messageIDs, accountID: account.id)
    }

    public func deleteRawMessages(
        inFolder folderID: Folder.ID,
        account: BrevAccount
    ) async {
        try? await store.deleteBodies(accountID: account.id, folderID: folderID)
    }

    public func deleteRawMessages(
        inFolder folderID: Folder.ID,
        except exceptMessageIDs: Set<MessageHeader.ID>,
        account: BrevAccount
    ) async {
        try? await store.deleteBodies(
            accountID: account.id,
            folderID: folderID,
            exceptMessageIDs: exceptMessageIDs
        )
    }

    public func clearFolder(
        folderID: Folder.ID,
        account: BrevAccount
    ) async {
        try? await store.clearFolder(accountID: account.id, folderID: folderID)
    }

    public func clearAccount(_ account: BrevAccount) async {
        try? await store.clearAccount(id: account.id)
    }

    /// Clears cached payloads without reopening historical import or external-source recovery.
    public func clearIMAPCache(account: BrevAccount) async {
        try? await store.clearIMAPCache(accountID: account.id)
    }

    public nonisolated func metrics(for account: BrevAccount) async -> LocalSearchIndexMetrics? {
        await store.metrics(accountID: account.id)
    }

    // MARK: MailLocalSearchIndex — attachment text index (ADR-0078)

    public func indexAttachmentText(
        accountID: String,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws {
        try await store.indexAttachmentText(
            accountID: accountID,
            messageID: messageID,
            folderID: folderID,
            attachmentID: attachmentID,
            name: name,
            text: text
        )
    }

    public func removeAttachmentText(
        accountID: String,
        messageIDs: [MessageHeader.ID]
    ) async throws {
        try await store.removeAttachmentText(accountID: accountID, messageIDs: messageIDs)
    }

    public func removeAllAttachmentText(accountID: String) async throws {
        try await store.removeAllAttachmentText(accountID: accountID)
    }

    public nonisolated func attachmentIndexBytes(accountID: String) async -> Int {
        await store.attachmentIndexBytes(accountID: accountID)
    }

    public nonisolated func indexedAttachmentMessageIDs(accountID: String) async -> Set<MessageHeader.ID> {
        await store.indexedAttachmentMessageIDs(accountID: accountID)
    }

    public nonisolated func indexedAttachmentIDs(accountID: String) async -> [MessageHeader.ID: Set<String>] {
        await store.indexedAttachmentIDs(accountID: accountID)
    }

    public nonisolated func matchingAttachmentMessageIDs(
        for query: SearchQuery,
        account: BrevAccount
    ) async -> Set<MessageHeader.ID> {
        await store.matchingAttachmentMessageIDs(query, accountID: account.id)
    }

    public nonisolated func matchedAttachmentNames(
        matching query: SearchQuery,
        account: BrevAccount,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String] {
        await store.attachmentMatchNames(query, accountID: account.id, messageIDs: messageIDs)
    }

    public nonisolated func indexedAttachmentTexts(
        accountID: String,
        messageID: MessageHeader.ID
    ) async -> [LocalIndexedAttachmentText] {
        await store.indexedAttachmentTexts(accountID: accountID, messageID: messageID)
    }

    public nonisolated func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await store.searchIndexedAttachments(
            accountID: accountID,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            allowedFolderID: nil,
            allowedMessageIDs: nil,
            limit: limit
        )
    }

    public nonisolated func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await store.searchIndexedAttachments(
            accountID: accountID,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: [],
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: allowedMessageIDs,
            limit: limit
        )
    }

    public nonisolated func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await store.searchIndexedAttachments(
            accountID: accountID,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: excludedMessageIDs,
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: allowedMessageIDs,
            limit: limit
        )
    }

    // MARK: SyncEngineProtocol — invalidation

    public func invalidate(
        folder: Folder,
        account: BrevAccount,
        reason: SyncInvalidationReason
    ) async {
        switch reason {
        case .uidValidityChanged, .folderRemoved:
            // Single transaction: avoids a ghost-folder window on crash.
            try? await store.clearFolder(accountID: account.id, folderID: folder.id)

        case .mutationApplied:
            // Reset HIGHESTMODSEQ to 0 so the next sync performs a full CONDSTORE
            // fetch rather than relying on a potentially stale watermark.
            if var state = await store.syncState(accountID: account.id, folderID: folder.id) {
                state.highestModSeq = 0
                try? await store.setSyncState(state)
            }
        }
    }

    // MARK: SyncEngineProtocol — state inspection

    public nonisolated func syncState(
        for folder: Folder,
        account: BrevAccount
    ) async -> FolderSyncState? {
        await store.syncState(accountID: account.id, folderID: folder.id)
    }

    public func markDirty(
        messageIDs: [MessageHeader.ID],
        account: BrevAccount
    ) async {
        try? await store.setDirty(true, messageIDs: messageIDs, accountID: account.id)
    }

    public func clearDirty(
        messageIDs: [MessageHeader.ID],
        account: BrevAccount
    ) async {
        try? await store.setDirty(false, messageIDs: messageIDs, accountID: account.id)
    }

    // MARK: Body storage (beyond protocol)

    /// Persists raw RFC 5322 message source bytes so `cachedBody(for:account:)` can
    /// serve them without an IMAP round-trip.
    ///
    /// Call this from `IMAPSMTPBackend` after a successful body fetch, passing the
    /// same `account` and `messageID` used in the fetch.
    public func storeBody(
        _ data: Data,
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async {
        try? await store.ensureAccount(id: account.id)
        try? await store.storeBody(data, accountID: account.id, messageID: messageID)
    }
}
