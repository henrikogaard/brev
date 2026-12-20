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

// MARK: - Protocol

/// Seam between `BrevSyncEngine` and the underlying persistent store (ADR-0030 §1).
///
/// The default production implementation is `SQLiteSyncStore`. Tests use
/// `InMemorySyncStore` to avoid touching the filesystem. All methods are `async`
/// so both implementations can satisfy the requirement regardless of whether they
/// perform synchronous or actor-isolated work.
protocol SyncStoreProtocol: Sendable {
    /// The schema version currently installed in this store. Used by tests to
    /// assert that migration SQL runs correctly when upgrading from a prior version.
    var currentSchemaVersion: Int { get }

    // MARK: Accounts

    /// Ensures a row exists for `accountID` in the `accounts` table. Must be
    /// called before inserting any rows that reference the account.
    func ensureAccount(id: String) async throws

    /// Clears every local sync/index row for an account.
    func clearAccount(id: String) async throws
    func clearIMAPCache(accountID: String) async throws

    // MARK: Folder sync state

    func syncState(accountID: String, folderID: String) async -> FolderSyncState?
    func setSyncState(_ state: FolderSyncState) async throws
    func deleteSyncState(accountID: String, folderID: String) async throws

    /// Deletes both the cached headers and the sync state row for `folderID` in
    /// a single transaction. Used by the UIDVALIDITY-invalidation path so a crash
    /// cannot leave a ghost folder (headers without state, or state without headers).
    func clearFolder(accountID: String, folderID: String) async throws

    // MARK: Message headers

    /// Returns at most `limit` headers for `folderID`, ordered newest-first,
    /// skipping the first `offset` rows.
    func headers(
        accountID: String,
        folderID: String,
        limit: Int,
        offset: Int
    ) async -> [MessageHeader]

    /// Inserts or replaces headers. Dirty messages (pending mutations) are not
    /// overwritten — callers must filter them out before calling this method.
    func upsertHeaders(_ headers: [MessageHeader], accountID: String) async throws

    /// Commits header rows and one server window together.
    func storeIMAPPage(_ page: IMAPHeaderPageWrite, accountID: String) async throws
    func imapPageState(accountID: String, folderID: String) async throws -> IMAPPageState?
    func imapPageUIDs(accountID: String, folderID: String, pageKey: String) async throws -> [Int]
    func imapSnapshot(accountID: String, folderID: String) async throws -> IMAPMailboxHeaderCacheSnapshot?
    func storeIMAPSnapshot(_ snapshot: IMAPMailboxHeaderCacheSnapshot, accountID: String,
                           folderID: String, importingLegacy: Bool) async throws
    func headersByID(_ ids: [String], accountID: String, folderID: String) async throws -> [MessageHeader]
    func selectIMAPHeaders(_ selection: IMAPHeaderSelection, accountID: String, folderID: String) async throws -> [MessageHeader]
    func updateIMAPModSeq(_ modSeq: UInt64, accountID: String, folderID: String) async throws
    func hasPendingIMAPRecovery(accountID: String, folderID: String) async throws -> Bool
    func hasIMAPRecoveryRecord(accountID: String, messageID: String) async throws -> Bool
    func storeConfirmedIMAPSource(_ data: Data, isOriginal: Bool, accountID: String, messageID: String) async throws

    /// Deletes headers whose `MessageHeader.ID` is in `messageIDs`.
    func deleteHeaders(messageIDs: [MessageHeader.ID], accountID: String) async throws

    /// Deletes all headers for `folderID` under `accountID`.
    func clearHeaders(accountID: String, folderID: String) async throws

    /// Returns every UID currently stored for `folderID` under `accountID`.
    /// Used by `BrevSyncEngine.syncFolder` to detect expunged messages.
    func allUIDs(accountID: String, folderID: String) async -> [Int]

    func setDirty(
        _ isDirty: Bool,
        messageIDs: [MessageHeader.ID],
        accountID: String
    ) async throws

    /// Returns all messageIDs marked dirty under `accountID`.
    func dirtyMessageIDs(accountID: String) async -> [MessageHeader.ID]

    /// Reads bounded reply-identifier matches from the account's existing metadata index.
    func conversationCandidates(identifier: String, source: MailSourceID, limit: Int) async throws -> [ConversationMember]
    func conversationCandidates(identifiers: [String], source: MailSourceID, limit: Int) async throws -> [ConversationMember]

    // MARK: Message bodies

    func body(accountID: String, messageID: MessageHeader.ID) async -> Data?

    /// Reads only rows explicitly written as original MIME bytes.
    func originalBody(accountID: String, messageID: MessageHeader.ID) async -> Data?
    /// Stores original MIME data and its provenance atomically.
    func storeOriginalBody(_ data: Data, accountID: String, messageID: MessageHeader.ID) async throws

    /// Indexes extracted plain-text body content into the FTS search row for an
    /// already-stored header without writing raw RFC 5322 bytes.
    func indexBodyText(
        _ bodyText: String,
        accountID: String,
        messageID: MessageHeader.ID
    ) async throws

    func storeBody(
        _ data: Data,
        accountID: String,
        messageID: MessageHeader.ID
    ) async throws

    func deleteBodies(
        messageIDs: [MessageHeader.ID],
        accountID: String
    ) async throws

    func deleteBodies(
        accountID: String,
        folderID: String
    ) async throws

    func deleteBodies(
        accountID: String,
        folderID: String,
        exceptMessageIDs: Set<MessageHeader.ID>
    ) async throws

    func metrics(accountID: String) async -> LocalSearchIndexMetrics?

    // MARK: Attachment text index (ADR-0078)

    /// Inserts or replaces extracted text for one attachment of a message.
    func indexAttachmentText(
        accountID: String,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws

    /// Removes attachment rows for the given messages.
    func removeAttachmentText(accountID: String, messageIDs: [MessageHeader.ID]) async throws

    /// Removes every attachment row for the account (consent revocation).
    func removeAllAttachmentText(accountID: String) async throws

    /// Approximate index size in characters (`SUM(LENGTH(content))`).
    func attachmentIndexBytes(accountID: String) async -> Int

    /// Message IDs that already have at least one indexed attachment.
    func indexedAttachmentMessageIDs(accountID: String) async -> Set<MessageHeader.ID>

    /// Per-message sets of attachment IDs currently stored in `attachment_search`.
    func indexedAttachmentIDs(accountID: String) async -> [MessageHeader.ID: Set<String>]

    /// Message IDs whose indexed attachment content matches `query.text`.
    func matchingAttachmentMessageIDs(
        _ query: SearchQuery,
        accountID: String
    ) async -> Set<MessageHeader.ID>

    /// Deterministic matched-attachment name per message for hits that came
    /// from `attachment_search` only (not `message_search`).
    func attachmentMatchNames(
        _ query: SearchQuery,
        accountID: String,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String]

    /// Locally indexed attachment texts for one cached message (cache-only; zero network).
    func indexedAttachmentTexts(
        accountID: String,
        messageID: MessageHeader.ID
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs`.
    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs`, optionally
    /// constraining matches to `allowedFolderID` and/or `allowedMessageIDs` before limiting.
    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs` and `excludedMessageIDs`,
    /// optionally constraining matches to `allowedFolderID` and/or `allowedMessageIDs` before limiting.
    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]

    // MARK: Search

    func searchHeaders(
        _ query: SearchQuery,
        accountID: String,
        limit: Int
    ) async -> [MessageHeader]
}

extension SyncStoreProtocol {
    func originalBody(accountID: String, messageID: MessageHeader.ID) async -> Data? { nil }
    func storeOriginalBody(_ data: Data, accountID: String, messageID: MessageHeader.ID) async throws {
        try await storeBody(data, accountID: accountID, messageID: messageID)
    }
}

// MARK: - In-memory implementation (for tests)

/// Thread-safe in-memory implementation of `SyncStoreProtocol`.
///
/// Used in unit tests so that `BrevSyncEngine` can be exercised without a
/// real SQLite database file.
actor InMemorySyncStore: SyncStoreProtocol {
    let currentSchemaVersion = 12

    private var syncStates: [String: FolderSyncState] = [:]
    private struct RecoveryRecord {
        let folderID: String
        var header: MessageHeader?
        var uidValidity: Int?
        var headerConfirmed = false
        var sourceConfirmed = false
    }

    private var recovery: [String: RecoveryRecord] = [:]
    private var imapPageStates: [String: IMAPPageState] = [:]
    private var imapWindows: [String: [String: Set<Int>]] = [:]
    private var importedLegacyFolders: Set<String> = []
    // ["\(accountID)|\(folderID)": [messageID: MessageHeader]]
    private var headersByFolder: [String: [String: MessageHeader]] = [:]
    private struct StoredBody {
        let data: Data
        let isOriginal: Bool
    }

    private var bodies: [String: StoredBody] = [:]
    private var indexedBodyTexts: [String: String] = [:]
    // element format: "\(accountID)|\(messageID)"
    private var dirty: Set<String> = []
    private struct StoredAttachmentText {
        let folderID: String
        let attachmentID: String
        let name: String
        let text: String
    }

    // key format: "\(accountID)|\(messageID)"
    private var attachmentTexts: [String: [StoredAttachmentText]] = [:]

    func conversationCandidates(identifier: String, source: MailSourceID, limit: Int) throws -> [ConversationMember] {
        try conversationCandidates(identifiers: [identifier], source: source, limit: limit)
    }

    func conversationCandidates(identifiers: [String], source: MailSourceID, limit: Int) throws -> [ConversationMember] {
        guard limit > 0, !identifiers.isEmpty else { return [] }
        let requested = Set(identifiers)
        var result: [ConversationMember] = []
        for (key, headers) in headersByFolder where key.hasPrefix("\(source.accountID)|") {
            for header in headers.values.sorted(by: { $0.id < $1.id }) {
                guard let links = ConversationMembershipResolver.cachedLinkIdentifiers(for: header),
                      !requested.isDisjoint(with: links) else { continue }
                let generation = syncStates[folderKey(source.accountID, header.folderID)]?.uidValidity
                result.append(ConversationMember(sourceID: source, header: header,
                                                 folderGeneration: generation.flatMap { UInt64(exactly: $0) },
                                                 references: header.references))
                if result.count == limit { return result }
            }
        }
        return result
    }

    func ensureAccount(id: String) throws {}

    func clearAccount(id: String) throws {
        let prefix = "\(id)|"
        syncStates = syncStates.filter { !$0.key.hasPrefix(prefix) }
        imapPageStates = imapPageStates.filter { !$0.key.hasPrefix(prefix) }
        imapWindows = imapWindows.filter { !$0.key.hasPrefix(prefix) }
        importedLegacyFolders = importedLegacyFolders.filter { !$0.hasPrefix(prefix) }
        recovery = recovery.filter { !$0.key.hasPrefix(prefix) }
        headersByFolder = headersByFolder.filter { !$0.key.hasPrefix(prefix) }
        bodies = bodies.filter { !$0.key.hasPrefix(prefix) }
        dirty = dirty.filter { !$0.hasPrefix(prefix) }
        attachmentTexts = attachmentTexts.filter { !$0.key.hasPrefix(prefix) }
    }

    func syncState(accountID: String, folderID: String) -> FolderSyncState? {
        syncStates[folderKey(accountID, folderID)]
    }

    func clearIMAPCache(accountID: String) throws {
        let prefix = "\(accountID)|"
        let retainedRecovery = recovery.filter { $0.key.hasPrefix(prefix) }
        let retainedImports = importedLegacyFolders.filter { $0.hasPrefix(prefix) }
        try clearAccount(id: accountID)
        recovery.merge(retainedRecovery) { _, retained in retained }
        importedLegacyFolders.formUnion(retainedImports)
        for record in retainedRecovery.values {
            discardRecovery(accountID: accountID, folderID: record.folderID)
        }
    }

    func setSyncState(_ state: FolderSyncState) throws {
        syncStates[folderKey(state.accountID, state.folderID)] = state
    }

    func deleteSyncState(accountID: String, folderID: String) throws {
        syncStates.removeValue(forKey: folderKey(accountID, folderID))
        imapPageStates.removeValue(forKey: folderKey(accountID, folderID))
        imapWindows.removeValue(forKey: folderKey(accountID, folderID))
    }

    func clearFolder(accountID: String, folderID: String) throws {
        discardRecovery(accountID: accountID, folderID: folderID)
        let headers = headersByFolder[folderKey(accountID, folderID)] ?? [:]
        clearLocalMessageState(
            messageIDs: Array(headers.keys),
            accountID: accountID
        )
        try deleteBodies(accountID: accountID, folderID: folderID)
        headersByFolder.removeValue(forKey: folderKey(accountID, folderID))
        syncStates.removeValue(forKey: folderKey(accountID, folderID))
        imapPageStates.removeValue(forKey: folderKey(accountID, folderID))
        imapWindows.removeValue(forKey: folderKey(accountID, folderID))
    }

    func headers(
        accountID: String,
        folderID: String,
        limit: Int,
        offset: Int
    ) -> [MessageHeader] {
        let all = (headersByFolder[folderKey(accountID, folderID)] ?? [:])
            .values
            .sorted { lhs, rhs in
                lhs.date == rhs.date ? lhs.id > rhs.id : lhs.date > rhs.date
            }
        return Array(all.dropFirst(offset).prefix(limit))
    }

    func upsertHeaders(_ headers: [MessageHeader], accountID: String) throws {
        for header in headers {
            if recovery["\(accountID)|\(header.id)"]?.headerConfirmed == false { continue }
            let key = folderKey(accountID, header.folderID)
            if headersByFolder[key] == nil {
                headersByFolder[key] = [:]
            }
            let previousMessageID = messageID(
                accountID: accountID,
                folderID: header.folderID,
                uid: Self.uid(from: header.id)
            )
            if let previousMessageID, dirty.contains("\(accountID)|\(previousMessageID)") {
                continue
            }
            var header = header
            // A refresh written without References must not regress known links.
            if header.references == nil, let previousMessageID {
                header.references = headersByFolder[key]?[previousMessageID]?.references
            }
            if let previousMessageID, previousMessageID != header.id {
                headersByFolder[key]?.removeValue(forKey: previousMessageID)
                clearLocalMessageState(messageIDs: [previousMessageID], accountID: accountID)
            }
            headersByFolder[key]![header.id] = header
        }
    }

    func deleteHeaders(messageIDs: [MessageHeader.ID], accountID: String) throws {
        for id in messageIDs {
            discardRecovery(accountID: accountID, messageID: id)
        }
        let targets = Set(messageIDs)
        for key in headersByFolder.keys where key.hasPrefix("\(accountID)|") {
            let removed = (headersByFolder[key] ?? [:]).values.filter { targets.contains($0.id) }
            let removedUIDs = Set(removed.map { Self.uid(from: $0.id) })
            imapWindows[key] = imapWindows[key]?.mapValues { $0.subtracting(removedUIDs) }
            headersByFolder[key] = headersByFolder[key]?.filter { !targets.contains($0.key) }
        }
        clearLocalMessageState(
            messageIDs: messageIDs,
            accountID: accountID
        )
    }

    func storeIMAPPage(_ page: IMAPHeaderPageWrite, accountID: String) throws {
        guard page.pageToken?.isEmpty != true,
              page.headers.allSatisfy({ $0.folderID == page.folderID && Self.uid(from: $0.id) > 0 }) else {
            throw SyncStoreError.invalidIMAPPage
        }
        let key = folderKey(accountID, page.folderID)
        let previous = syncStates[key]
        if let old = previous?.uidValidity, let new = page.uidValidity, old != new {
            throw SyncStoreError.imapGenerationMismatch
        }
        for header in page.headers {
            recovery["\(accountID)|\(header.id)"]?.headerConfirmed = true
        }
        try upsertHeaders(page.headers, accountID: accountID)
        var state = previous ?? FolderSyncState(folderID: page.folderID, accountID: accountID)
        state.uidValidity = page.uidValidity ?? state.uidValidity
        state.highestModSeq = page.highestModSeq ?? state.highestModSeq
        syncStates[key] = state
        imapPageStates[key] = IMAPPageState(uidValidity: state.uidValidity, highestModSeq: state.highestModSeq,
                                            nextPageToken: page.nextPageToken)
        imapWindows[key, default: [:]][page.pageToken ?? "first"] = Set(page.headers.map { Self.uid(from: $0.id) })
    }

    func imapPageState(accountID: String, folderID: String) -> IMAPPageState? {
        guard let state = syncStates[folderKey(accountID, folderID)] else { return nil }
        return IMAPPageState(uidValidity: state.uidValidity, highestModSeq: state.highestModSeq,
                             nextPageToken: imapPageStates[folderKey(accountID, folderID)]?.nextPageToken)
    }

    func imapPageUIDs(accountID: String, folderID: String, pageKey: String) -> [Int] {
        (imapWindows[folderKey(accountID, folderID)]?[pageKey] ?? []).sorted()
    }

    func headersByID(_ ids: [String], accountID: String, folderID: String) -> [MessageHeader] {
        let stored = headersByFolder[folderKey(accountID, folderID)] ?? [:]
        return ids.compactMap { stored[$0] }
    }

    func selectIMAPHeaders(_ selection: IMAPHeaderSelection, accountID: String, folderID: String) -> [MessageHeader] {
        let key = folderKey(accountID, folderID)
        let all = headers(accountID: accountID, folderID: folderID, limit: Int.max, offset: 0)
        if case .highestUID = selection {
            return all.max { Self.uid(from: $0.id) < Self.uid(from: $1.id) }.map { [$0] } ?? []
        }
        return all.filter { header in
            switch selection {
            case .highestUID: return false
            case .newerUIDs(let uid): return Self.uid(from: header.id) > Int(uid)
            case .window(let token): return imapWindows[key]?[token]?.contains(Self.uid(from: header.id)) == true
            case .olderThan(let date): return header.date < date
            case .invalidDates: return header.date == .distantPast
            case .attachmentsOrCachedBodies: return header.hasAttachments || bodies["\(accountID)|\(header.id)"] != nil
            case .excludingIDs(let ids): return !ids.contains(header.id)
            }
        }
    }

    func updateIMAPModSeq(_ modSeq: UInt64, accountID: String, folderID: String) {
        let key = folderKey(accountID, folderID)
        guard var state = syncStates[key] else { return }
        state.highestModSeq = modSeq
        syncStates[key] = state
    }

    func imapSnapshot(accountID: String, folderID: String) -> IMAPMailboxHeaderCacheSnapshot? {
        let key = folderKey(accountID, folderID)
        guard let metadata = imapPageState(accountID: accountID, folderID: folderID) else { return nil }
        let windows = (imapWindows[key] ?? [:]).mapValues { Set($0.map { "\(folderID):\($0)" }) }
        return IMAPMailboxHeaderCacheSnapshot(headers: headers(accountID: accountID, folderID: folderID,
                                                               limit: Int.max, offset: 0),
                                              uidValidity: metadata.uidValidity, highestModSeq: metadata.highestModSeq,
                                              nextPageToken: metadata.nextPageToken, firstPageHeaderIDs: windows["first"],
                                              pageHeaderIDsByToken: windows.filter { $0.key != "first" })
    }

    func storeIMAPSnapshot(_ snapshot: IMAPMailboxHeaderCacheSnapshot, accountID: String,
                           folderID: String, importingLegacy: Bool) throws {
        let key = folderKey(accountID, folderID)
        if importingLegacy, importedLegacyFolders.contains(key) { return }
        if importingLegacy {
            guard snapshot.headers.allSatisfy({ $0.folderID == folderID && Self.uid(from: $0.id) > 0 }) else {
                throw SyncStoreError.invalidIMAPPage
            }
            for header in snapshot.headers where headersByFolder[key]?[header.id] == nil {
                recovery["\(accountID)|\(header.id)"] = RecoveryRecord(
                    folderID: folderID,
                    header: header,
                    uidValidity: snapshot.uidValidity
                )
                attachmentTexts.removeValue(forKey: "\(accountID)|\(header.id)")
            }
            importedLegacyFolders.insert(key)
            return
        }
        if let old = syncStates[key]?.uidValidity, let new = snapshot.uidValidity, old != new {
            throw SyncStoreError.imapGenerationMismatch
        }
        guard snapshot.headers.allSatisfy({ $0.folderID == folderID && Self.uid(from: $0.id) > 0 }) else {
            throw SyncStoreError.invalidIMAPPage
        }
        try upsertHeaders(snapshot.headers, accountID: accountID)
        var state = syncStates[key] ?? FolderSyncState(folderID: folderID, accountID: accountID)
        state.uidValidity = snapshot.uidValidity ?? state.uidValidity
        state.highestModSeq = snapshot.highestModSeq ?? state.highestModSeq
        syncStates[key] = state
        imapPageStates[key] = IMAPPageState(uidValidity: state.uidValidity, highestModSeq: state.highestModSeq,
                                            nextPageToken: snapshot.nextPageToken)
        imapWindows[key] = [:]
        var windows = snapshot.pageHeaderIDsByToken
        if let first = snapshot.firstPageHeaderIDs { windows["first"] = first }
        for (token, ids) in windows {
            imapWindows[key, default: [:]][token] = Set(ids.compactMap { id in
                headersByFolder[key]?[id].map { Self.uid(from: $0.id) }
            })
        }
    }

    func clearHeaders(accountID: String, folderID: String) throws {
        discardRecovery(accountID: accountID, folderID: folderID)
        imapWindows.removeValue(forKey: folderKey(accountID, folderID))
        let headers = headersByFolder[folderKey(accountID, folderID)] ?? [:]
        clearLocalMessageState(
            messageIDs: Array(headers.keys),
            accountID: accountID
        )
        try deleteBodies(accountID: accountID, folderID: folderID)
        headersByFolder.removeValue(forKey: folderKey(accountID, folderID))
    }

    func allUIDs(accountID: String, folderID: String) -> [Int] {
        (headersByFolder[folderKey(accountID, folderID)] ?? [:]).values.compactMap { header in
            guard let sep = header.id.lastIndex(of: ":") else { return nil }
            return Int(String(header.id[header.id.index(after: sep)...]))
        }
    }

    func setDirty(_ isDirty: Bool, messageIDs: [MessageHeader.ID], accountID: String) throws {
        for id in messageIDs {
            let key = "\(accountID)|\(id)"
            if isDirty { dirty.insert(key) } else { dirty.remove(key) }
        }
    }

    func dirtyMessageIDs(accountID: String) -> [MessageHeader.ID] {
        let prefix = "\(accountID)|"
        return dirty.compactMap { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil }
    }

    func body(accountID: String, messageID: MessageHeader.ID) -> Data? {
        guard recovery["\(accountID)|\(messageID)"]?.sourceConfirmed != false else { return nil }
        return bodies["\(accountID)|\(messageID)"]?.data
    }

    func originalBody(accountID: String, messageID: MessageHeader.ID) -> Data? {
        guard recovery["\(accountID)|\(messageID)"]?.sourceConfirmed != false else { return nil }
        guard let body = bodies["\(accountID)|\(messageID)"], body.isOriginal else { return nil }
        return body.data
    }

    func storeOriginalBody(_ data: Data, accountID: String, messageID: MessageHeader.ID) throws {
        guard recovery["\(accountID)|\(messageID)"] == nil else { return }
        bodies["\(accountID)|\(messageID)"] = StoredBody(data: data, isOriginal: true)
    }

    func storeBody(_ data: Data, accountID: String, messageID: MessageHeader.ID) throws {
        guard recovery["\(accountID)|\(messageID)"] == nil else { return }
        bodies["\(accountID)|\(messageID)"] = StoredBody(data: data, isOriginal: false)
    }

    func hasPendingIMAPRecovery(accountID: String, folderID: String) -> Bool {
        recovery
            .contains {
                $0.key.hasPrefix("\(accountID)|") && $0.value.folderID == folderID && $0.value.header != nil && !$0.value
                    .headerConfirmed
            }
    }

    func hasIMAPRecoveryRecord(accountID: String, messageID: String) -> Bool {
        recovery["\(accountID)|\(messageID)"] != nil
    }

    func storeConfirmedIMAPSource(_ data: Data, isOriginal: Bool, accountID: String, messageID: String) throws {
        bodies["\(accountID)|\(messageID)"] = StoredBody(data: data, isOriginal: isOriginal)
        recovery["\(accountID)|\(messageID)"]?.sourceConfirmed = true
    }

    private func discardRecovery(accountID: String, folderID: String) {
        for (key, record) in recovery where key.hasPrefix("\(accountID)|") && record.folderID == folderID {
            discardRecovery(accountID: accountID, messageID: String(key.dropFirst(accountID.count + 1)))
        }
    }

    private func discardRecovery(accountID: String, messageID: String) {
        let key = "\(accountID)|\(messageID)"
        recovery[key]?.header = nil
        recovery[key]?.uidValidity = nil
        recovery[key]?.headerConfirmed = false
        recovery[key]?.sourceConfirmed = false
    }

    func deleteBodies(messageIDs: [MessageHeader.ID], accountID: String) throws {
        for messageID in messageIDs {
            bodies.removeValue(forKey: "\(accountID)|\(messageID)")
            attachmentTexts.removeValue(forKey: "\(accountID)|\(messageID)")
        }
    }

    func deleteBodies(accountID: String, folderID: String) throws {
        let prefix = "\(accountID)|\(folderID):"
        bodies = bodies.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let suffix = key.dropFirst(prefix.count)
            return suffix.isEmpty || suffix.contains { !$0.isNumber }
        }
        attachmentTexts = attachmentTexts.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let suffix = key.dropFirst(prefix.count)
            return suffix.isEmpty || suffix.contains { !$0.isNumber }
        }
    }

    func deleteBodies(accountID: String, folderID: String, exceptMessageIDs: Set<MessageHeader.ID>) throws {
        let prefix = "\(accountID)|\(folderID):"
        bodies = bodies.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let messageID = String(key.dropFirst("\(accountID)|".count))
            let suffix = key.dropFirst(prefix.count)
            // Keep entries that are not a direct-UID member of this folder,
            // or whose message ID is in the except set.
            let isDirectMember = !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
            return !isDirectMember || exceptMessageIDs.contains(messageID)
        }
        attachmentTexts = attachmentTexts.filter { key, _ in
            guard key.hasPrefix(prefix) else { return true }
            let messageID = String(key.dropFirst("\(accountID)|".count))
            let suffix = key.dropFirst(prefix.count)
            let isDirectMember = !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
            return !isDirectMember || exceptMessageIDs.contains(messageID)
        }
    }

    func metrics(accountID: String) -> LocalSearchIndexMetrics? {
        let prefix = "\(accountID)|"
        let indexedHeaderCount = headersByFolder
            .filter { $0.key.hasPrefix(prefix) }
            .values
            .reduce(0) { $0 + $1.count }
        let cachedBodyCount = bodies.keys.filter { $0.hasPrefix(prefix) }.count
        let syncedFolderCount = syncStates.keys.filter { $0.hasPrefix(prefix) }.count
        return LocalSearchIndexMetrics(
            databaseBytes: 0,
            indexedHeaderCount: indexedHeaderCount,
            cachedBodyCount: cachedBodyCount,
            searchDocumentCount: indexedHeaderCount,
            syncedFolderCount: syncedFolderCount
        )
    }

    func searchHeaders(
        _ query: SearchQuery,
        accountID: String,
        limit: Int
    ) -> [MessageHeader] {
        guard query.hasSearchCriteria, limit > 0 else { return [] }
        let prefix = "\(accountID)|"
        var bodyTextByID: [MessageHeader.ID: String] = [:]
        for (key, text) in indexedBodyTexts where key.hasPrefix(prefix) {
            let messageID = String(key.dropFirst(prefix.count))
            bodyTextByID[messageID] = text
        }
        for (key, data) in bodies {
            guard key.hasPrefix(prefix), recovery[key]?.sourceConfirmed != false else { continue }
            let messageID = String(key.dropFirst(prefix.count))
            bodyTextByID[messageID] = Self.searchableBodyText(from: data.data, messageID: messageID)
        }
        var seen = Set<MessageHeader.ID>()
        let candidates = headersByFolder
            .filter { $0.key.hasPrefix(prefix) }
            .values
            .flatMap(\.values)
            .sorted { lhs, rhs in
                lhs.date == rhs.date ? lhs.id > rhs.id : lhs.date > rhs.date
            }
        var results: [MessageHeader] = []
        for header in candidates {
            guard seen.insert(header.id).inserted else { continue }
            let bodyText = bodyTextByID[header.id]
            guard Self.searchQuery(query, matches: header, bodyText: bodyText) else { continue }
            results.append(header)
            if results.count == limit { break }
        }
        return results
    }

    // MARK: Attachment text index (ADR-0078)

    func indexAttachmentText(
        accountID: String,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) throws {
        let key = "\(accountID)|\(messageID)"
        var rows = attachmentTexts[key] ?? []
        guard recovery[key]?.sourceConfirmed != false else { return }
        rows.removeAll { $0.attachmentID == attachmentID }
        rows.append(StoredAttachmentText(
            folderID: folderID, attachmentID: attachmentID, name: name, text: text
        ))
        attachmentTexts[key] = rows
    }

    func removeAttachmentText(accountID: String, messageIDs: [MessageHeader.ID]) throws {
        for messageID in messageIDs {
            attachmentTexts.removeValue(forKey: "\(accountID)|\(messageID)")
        }
    }

    func removeAllAttachmentText(accountID: String) throws {
        let prefix = "\(accountID)|"
        attachmentTexts = attachmentTexts.filter { !$0.key.hasPrefix(prefix) }
    }

    func attachmentIndexBytes(accountID: String) -> Int {
        let prefix = "\(accountID)|"
        return attachmentTexts
            .filter { $0.key.hasPrefix(prefix) }
            .values
            .flatMap { $0 }
            .reduce(0) { $0 + $1.text.count }
    }

    func indexedAttachmentMessageIDs(accountID: String) -> Set<MessageHeader.ID> {
        let prefix = "\(accountID)|"
        return Set(attachmentTexts.keys.compactMap {
            $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil
        })
    }

    func indexBodyText(_ bodyText: String, accountID: String, messageID: MessageHeader.ID) throws {
        let key = "\(accountID)|\(messageID)"
        let hasConfirmedBody = bodies[key] != nil && recovery[key]?.sourceConfirmed != false
        guard !hasConfirmedBody else { return }
        indexedBodyTexts[key] = bodyText
    }

    func indexedAttachmentIDs(accountID: String) -> [MessageHeader.ID: Set<String>] {
        let prefix = "\(accountID)|"
        var result: [MessageHeader.ID: Set<String>] = [:]
        for (key, rows) in attachmentTexts where key.hasPrefix(prefix) {
            let messageID = String(key.dropFirst(prefix.count))
            result[messageID] = Set(rows.map(\.attachmentID))
        }
        return result
    }

    func matchingAttachmentMessageIDs(
        _ query: SearchQuery,
        accountID: String
    ) -> Set<MessageHeader.ID> {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = Self.searchTerms(for: text)
        guard !terms.isEmpty else { return [] }
        let prefix = "\(accountID)|"
        var result = Set<MessageHeader.ID>()
        for (key, rows) in attachmentTexts where key.hasPrefix(prefix) {
            let messageID = String(key.dropFirst(prefix.count))
            let matched = rows.contains { row in
                Self.attachmentRowMatches(name: row.name, text: row.text, terms: terms)
            }
            if matched { result.insert(messageID) }
        }
        return result
    }

    func attachmentMatchNames(
        _ query: SearchQuery,
        accountID: String,
        messageIDs: [MessageHeader.ID]
    ) -> [MessageHeader.ID: String] {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = Self.searchTerms(for: text)
        guard !terms.isEmpty else { return [:] }
        var bodyTextByID: [MessageHeader.ID: String] = [:]
        for (key, data) in bodies where key.hasPrefix("\(accountID)|") {
            guard recovery[key]?.sourceConfirmed != false else { continue }
            let messageID = String(key.dropFirst(accountID.count + 1))
            bodyTextByID[messageID] = Self.searchableBodyText(from: data.data, messageID: messageID)
        }
        var result: [MessageHeader.ID: String] = [:]
        for messageID in messageIDs {
            let key = "\(accountID)|\(messageID)"
            guard let rows = attachmentTexts[key], !rows.isEmpty else { continue }
            // A message that itself matches the query gets no badge.
            if let header = headersByFolder.values
                .compactMap({ $0[messageID] })
                .first,
                Self.searchQuery(query, matches: header, bodyText: bodyTextByID[messageID]) {
                continue
            }
            let matchingNames = rows
                .filter { row in
                    Self.attachmentRowMatches(name: row.name, text: row.text, terms: terms)
                }
                .map(\.name)
            if let name = matchingNames.min(by: {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }) {
                result[messageID] = name
            }
        }
        return result
    }

    func indexedAttachmentTexts(
        accountID: String,
        messageID: MessageHeader.ID
    ) async -> [LocalIndexedAttachmentText] {
        let key = "\(accountID)|\(messageID)"
        guard let rows = attachmentTexts[key], !rows.isEmpty else { return [] }
        return rows
            .sorted { lhs, rhs in
                let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.attachmentID < rhs.attachmentID
            }
            .map { row in
                LocalIndexedAttachmentText(
                    messageID: messageID,
                    folderID: row.folderID,
                    attachmentID: row.attachmentID,
                    filename: row.name,
                    text: row.text
                )
            }
    }

    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await searchIndexedAttachments(
            accountID: accountID,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            allowedFolderID: nil,
            allowedMessageIDs: nil,
            limit: limit
        )
    }

    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        await searchIndexedAttachments(
            accountID: accountID,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            excludedMessageIDs: [],
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: allowedMessageIDs,
            limit: limit
        )
    }

    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = Self.searchTerms(for: trimmed)
        guard !terms.isEmpty, limit > 0 else { return [] }
        if let allowedMessageIDs, allowedMessageIDs.isEmpty { return [] }
        let prefix = "\(accountID)|"
        var matches: [LocalIndexedAttachmentText] = []
        for (key, rows) in attachmentTexts where key.hasPrefix(prefix) {
            let messageID = String(key.dropFirst(prefix.count))
            if excludedMessageIDs.contains(messageID) { continue }
            if let allowedMessageIDs, !allowedMessageIDs.contains(messageID) { continue }
            for row in rows where !excludedFolderIDs.contains(row.folderID) {
                if let allowedFolderID, row.folderID != allowedFolderID { continue }
                guard Self.attachmentRowMatches(name: row.name, text: row.text, terms: terms) else { continue }
                matches.append(
                    LocalIndexedAttachmentText(
                        messageID: messageID,
                        folderID: row.folderID,
                        attachmentID: row.attachmentID,
                        filename: row.name,
                        text: row.text
                    )
                )
            }
        }
        matches.sort { lhs, rhs in
            let cmp = lhs.filename.localizedCaseInsensitiveCompare(rhs.filename)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            if lhs.messageID != rhs.messageID { return lhs.messageID < rhs.messageID }
            return lhs.attachmentID < rhs.attachmentID
        }
        return Array(matches.prefix(min(limit, 25)))
    }

    /// Evaluates each search term against attachment `name` and `text` as separate
    /// columns, matching SQLite FTS5 so quoted phrases never span across the filename
    /// and extracted-text boundary.
    private static func attachmentRowMatches(
        name: String,
        text: String,
        terms: [SearchTerm]
    ) -> Bool {
        guard !terms.isEmpty else { return false }
        let columns = [normalizedSearchText(name), normalizedSearchText(text)]
        return terms.allSatisfy { term in
            columns.contains { haystackMatches($0, terms: [term]) }
        }
    }

    // MARK: Private

    private func folderKey(_ accountID: String, _ folderID: String) -> String {
        "\(accountID)|\(folderID)"
    }

    private func messageID(accountID: String, folderID: String, uid: Int) -> MessageHeader.ID? {
        (headersByFolder[folderKey(accountID, folderID)] ?? [:])
            .values
            .first { Self.uid(from: $0.id) == uid }?
            .id
    }

    private func clearLocalMessageState(
        messageIDs: [MessageHeader.ID],
        accountID: String
    ) {
        for messageID in messageIDs {
            let key = "\(accountID)|\(messageID)"
            bodies.removeValue(forKey: key)
            dirty.remove(key)
            attachmentTexts.removeValue(forKey: key)
        }
    }

    private static func searchQuery(
        _ query: SearchQuery,
        matches header: MessageHeader,
        bodyText: String?
    ) -> Bool {
        var metadataQuery = query
        metadataQuery.text = ""
        guard metadataQuery.matches(header) else { return false }

        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        if query.matches(header) { return true }
        let searchableText = normalizedSearchText(searchableText(for: header, bodyText: bodyText))
        let normalizedText = normalizedSearchText(text)
        if !text.contains("\""), searchableText.contains(normalizedText) {
            return true
        }
        let terms = searchTerms(for: text)
        return haystackMatches(searchableText, terms: terms)
    }

    private enum SearchTerm {
        case phrase([String])
        case token(String)
    }

    private static func searchTerms(for text: String) -> [SearchTerm] {
        var terms: [SearchTerm] = []
        var inQuotes = false
        var current = ""

        func flushUnquoted(_ segment: String) {
            for token in searchTokens(for: segment) {
                terms.append(.token(token))
            }
        }

        for char in text {
            if char == "\"" {
                if inQuotes {
                    let phraseTokens = searchTokens(for: current)
                    if !phraseTokens.isEmpty {
                        terms.append(.phrase(phraseTokens))
                    }
                    current = ""
                    inQuotes = false
                } else {
                    flushUnquoted(current)
                    current = ""
                    inQuotes = true
                }
            } else {
                current.append(char)
            }
        }
        flushUnquoted(current)
        return terms
    }

    private static func haystackMatches(_ normalizedHaystack: String, terms: [SearchTerm]) -> Bool {
        guard !terms.isEmpty else { return false }
        var cachedTokens: [String]?
        return terms.allSatisfy { term in
            switch term {
            case .token(let rawToken):
                return normalizedHaystack.contains(normalizedSearchText(rawToken))
            case .phrase(let rawTokens):
                let needle = rawTokens.flatMap { searchTokens(for: normalizedSearchText($0)) }
                guard !needle.isEmpty else { return false }
                let haystackTokens: [String]
                if let existing = cachedTokens {
                    haystackTokens = existing
                } else {
                    let computed = searchTokens(for: normalizedHaystack)
                    cachedTokens = computed
                    haystackTokens = computed
                }
                guard needle.count <= haystackTokens.count else { return false }
                for start in 0 ... (haystackTokens.count - needle.count) {
                    if Array(haystackTokens[start ..< (start + needle.count)]) == needle {
                        return true
                    }
                }
                return false
            }
        }
    }

    private static func searchTokens(for text: String) -> [String] {
        text
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func searchableText(
        for header: MessageHeader,
        bodyText: String?
    ) -> String {
        [
            header.subject,
            header.snippet,
            participantSearchText(for: header),
            bodyText ?? "",
        ].joined(separator: " ")
    }

    private static func participantSearchText(for header: MessageHeader) -> String {
        ([header.from] + header.to + header.cc + header.bcc)
            .flatMap { [$0.name ?? "", $0.email] }
            .joined(separator: " ")
    }

    private static func searchableBodyText(
        from rawData: Data,
        messageID: MessageHeader.ID
    ) -> String {
        let parser = IMAPMessageBodyParser()
        let rawMessage = parser.rawMessageString(from: rawData)
        let parsed = parser.parse(messageID: messageID, rawMessage: rawMessage)
        let searchableParts: [String?] = [
            parsed.plainText,
            parsed.html.map(htmlSearchText),
        ]
            + parsed.attachments.map { Optional($0.name) }
        let parsedText = searchableParts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return parsedText.isEmpty ? rawMessage : parsedText
    }

    private static func uid(from messageID: MessageHeader.ID) -> Int {
        guard let sep = messageID.lastIndex(of: ":"),
              let uid = Int(String(messageID[messageID.index(after: sep)...]))
        else { return 0 }
        return uid
    }

    private static func htmlSearchText(_ html: String) -> String {
        decodeNumericHTMLEntities(in: html)
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    private static func decodeNumericHTMLEntities(in html: String) -> String {
        let pattern = #"&#([xX][0-9A-Fa-f]+|[0-9]+);"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return html }
        var result = html
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
            guard let range = Range(match.range(at: 1), in: html),
                  let fullRange = Range(match.range, in: html)
            else { continue }
            let rawValue = String(html[range])
            let scalarValue: UInt32?
            if rawValue.lowercased().hasPrefix("x") {
                scalarValue = UInt32(rawValue.dropFirst(), radix: 16)
            } else {
                scalarValue = UInt32(rawValue, radix: 10)
            }
            guard let scalarValue,
                  let scalar = UnicodeScalar(scalarValue)
            else { continue }
            result.replaceSubrange(fullRange, with: String(Character(scalar)))
        }
        return result
    }

    private static func normalizedSearchText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "æ", with: "ae")
            .replacingOccurrences(of: "Æ", with: "ae")
            .replacingOccurrences(of: "ø", with: "o")
            .replacingOccurrences(of: "Ø", with: "o")
            .replacingOccurrences(of: "å", with: "a")
            .replacingOccurrences(of: "Å", with: "a")
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
    }
}
