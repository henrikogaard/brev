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

/// Lightweight, provider-neutral metrics for a local mail search index.
///
/// Counts describe Brev-owned local records only. They intentionally avoid
/// exposing subjects, addresses, folder names, query text, or message content.
public struct LocalSearchIndexMetrics: Sendable, Hashable, Codable {
    public let databaseBytes: Int64
    public let indexedHeaderCount: Int
    public let cachedBodyCount: Int
    public let searchDocumentCount: Int
    public let syncedFolderCount: Int

    public init(
        databaseBytes: Int64,
        indexedHeaderCount: Int,
        cachedBodyCount: Int,
        searchDocumentCount: Int,
        syncedFolderCount: Int
    ) {
        self.databaseBytes = databaseBytes
        self.indexedHeaderCount = indexedHeaderCount
        self.cachedBodyCount = cachedBodyCount
        self.searchDocumentCount = searchDocumentCount
        self.syncedFolderCount = syncedFolderCount
    }
}

/// Provider-neutral local mail index used by standards-first backends.
///
/// The concrete implementation lives outside `BrevBackend` so the backend
/// package never imports a SQLite engine directly. Methods are best-effort:
/// callers keep the existing cache/network fallback behavior when an index is
/// absent or cold.
public protocol MailLocalSearchIndex: Sendable {
    func cachedHeaders(
        for folder: Folder,
        account: BrevAccount,
        pageToken: String?
    ) async -> (headers: [MessageHeader], nextPageToken: String?)?

    func cachedRawMessage(
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async -> Data?

    /// Original MIME octets whose provenance was recorded at write time.
    func cachedOriginalRawMessage(for messageID: MessageHeader.ID, account: BrevAccount) async -> Data?

    /// Stores original MIME with provenance distinct from legacy reconstructed text.
    func storeOriginalRawMessage(_ data: Data, for messageID: MessageHeader.ID, account: BrevAccount) async

    func search(
        _ query: SearchQuery,
        account: BrevAccount,
        limit: Int
    ) async -> [MessageHeader]

    func storeHeaders(
        _ headers: [MessageHeader],
        account: BrevAccount
    ) async

    func storeRawMessage(
        _ data: Data,
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async

    /// Indexes extracted plain-text body content into the local FTS search row
    /// for an already-cached header without requiring full raw RFC 5322 bytes.
    func indexBodyText(
        _ bodyText: String,
        for messageID: MessageHeader.ID,
        account: BrevAccount
    ) async

    func deleteMessages(
        _ messageIDs: [MessageHeader.ID],
        account: BrevAccount
    ) async

    func deleteRawMessages(
        _ messageIDs: [MessageHeader.ID],
        account: BrevAccount
    ) async

    func deleteRawMessages(
        inFolder folderID: Folder.ID,
        account: BrevAccount
    ) async

    /// Like `deleteRawMessages(inFolder:account:)` but keeps every body
    /// whose ID is in `except`. Also evicts orphan bodies (bodies with no
    /// matching header row) because the purge is prefix-based.
    func deleteRawMessages(
        inFolder folderID: Folder.ID,
        except exceptMessageIDs: Set<MessageHeader.ID>,
        account: BrevAccount
    ) async

    func clearFolder(
        folderID: Folder.ID,
        account: BrevAccount
    ) async

    func clearAccount(_ account: BrevAccount) async

    /// Returns privacy-safe persistence metrics for rebuild/readiness validation.
    ///
    /// Implementations must provide metrics so long-running download/index
    /// operations can prove headers, bodies, and search documents were actually
    /// persisted before reporting a ready local index.
    func metrics(for account: BrevAccount) async -> LocalSearchIndexMetrics?

    // MARK: Attachment text index (ADR-0078)

    /// Inserts or replaces extracted text for one attachment of a cached message.
    func indexAttachmentText(
        accountID: String,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws

    /// Removes attachment index rows for the given messages.
    func removeAttachmentText(accountID: String, messageIDs: [MessageHeader.ID]) async throws

    /// Removes every attachment index row for the account.
    func removeAllAttachmentText(accountID: String) async throws

    /// Approximate attachment-index size in characters for Mail Storage.
    func attachmentIndexBytes(accountID: String) async -> Int

    /// Message IDs that already have at least one indexed attachment row.
    func indexedAttachmentMessageIDs(accountID: String) async -> Set<MessageHeader.ID>

    /// Per-message sets of attachment IDs currently present in the attachment FTS index.
    func indexedAttachmentIDs(accountID: String) async -> [MessageHeader.ID: Set<String>]

    /// Message IDs whose indexed attachment text matches `query.text` in local FTS.
    func matchingAttachmentMessageIDs(
        for query: SearchQuery,
        account: BrevAccount
    ) async -> Set<MessageHeader.ID>

    /// Deterministic matched-attachment name per result message, set only for
    /// hits that came from attachment content rather than the message itself.
    func matchedAttachmentNames(
        matching query: SearchQuery,
        account: BrevAccount,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String]

    /// Locally indexed attachment texts for one cached message (cache-only; zero network).
    func indexedAttachmentTexts(
        accountID: String,
        messageID: MessageHeader.ID
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs` (cache-only; zero network).
    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs`, optionally
    /// restricting results to `allowedFolderID` and/or `allowedMessageIDs` before limiting.
    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]

    /// Searches locally indexed attachment texts excluding `excludedFolderIDs` and `excludedMessageIDs`,
    /// optionally restricting results to `allowedFolderID` and/or `allowedMessageIDs` before limiting.
    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        excludedMessageIDs: Set<MessageHeader.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText]
}

public extension MailLocalSearchIndex {
    /// Legacy index adapters cannot prove that existing source bytes are original.
    func cachedOriginalRawMessage(for messageID: MessageHeader.ID, account: BrevAccount) async -> Data? { nil }

    /// Keeps rendering/search caching available for adapters without provenance support.
    func storeOriginalRawMessage(_ data: Data, for messageID: MessageHeader.ID, account: BrevAccount) async {
        await storeRawMessage(data, for: messageID, account: account)
    }

    /// Default no-op for adapters that only index raw RFC 5322 message payloads.
    func indexBodyText(_ bodyText: String, for messageID: MessageHeader.ID, account: BrevAccount) async {
        _ = bodyText
        _ = messageID
        _ = account
    }

    func search(
        _ query: SearchQuery,
        account: BrevAccount
    ) async -> [MessageHeader] {
        await search(query, account: account, limit: 200)
    }

    // Attachment indexing defaults keep adapters without an attachment index
    // compiling; they simply store and match nothing.
    func indexAttachmentText(
        accountID: String,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) async throws {}

    func removeAttachmentText(accountID: String, messageIDs: [MessageHeader.ID]) async throws {}

    func removeAllAttachmentText(accountID: String) async throws {}

    func attachmentIndexBytes(accountID: String) async -> Int { 0 }

    func indexedAttachmentMessageIDs(accountID: String) async -> Set<MessageHeader.ID> { [] }

    func indexedAttachmentIDs(accountID: String) async -> [MessageHeader.ID: Set<String>] { [:] }

    func matchingAttachmentMessageIDs(
        for query: SearchQuery,
        account: BrevAccount
    ) async -> Set<MessageHeader.ID> {
        _ = query
        _ = account
        return []
    }

    func matchedAttachmentNames(
        matching query: SearchQuery,
        account: BrevAccount,
        messageIDs: [MessageHeader.ID]
    ) async -> [MessageHeader.ID: String] { [:] }

    func indexedAttachmentTexts(
        accountID: String,
        messageID: MessageHeader.ID
    ) async -> [LocalIndexedAttachmentText] {
        _ = accountID
        _ = messageID
        return []
    }

    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        _ = accountID
        _ = query
        _ = excludedFolderIDs
        _ = limit
        return []
    }

    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        allowedFolderID: Folder.ID?,
        allowedMessageIDs: Set<MessageHeader.ID>?,
        limit: Int
    ) async -> [LocalIndexedAttachmentText] {
        let boundedLimit = min(max(1, limit), 25)
        if allowedFolderID == nil, allowedMessageIDs == nil {
            return await searchIndexedAttachments(
                accountID: accountID,
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                limit: boundedLimit
            )
        }
        let terms = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }
        if let allowedMessageIDs {
            guard !allowedMessageIDs.isEmpty else { return [] }
            var matches: [LocalIndexedAttachmentText] = []
            for messageID in allowedMessageIDs.sorted() {
                let rows = await indexedAttachmentTexts(accountID: accountID, messageID: messageID)
                for row in rows {
                    if excludedFolderIDs.contains(row.folderID) { continue }
                    if let allowedFolderID, row.folderID != allowedFolderID { continue }
                    let nameLower = row.filename.lowercased()
                    let textLower = row.text.lowercased()
                    guard terms.allSatisfy({ nameLower.contains($0) || textLower.contains($0) }) else { continue }
                    matches.append(row)
                }
            }
            matches.sort { lhs, rhs in
                let cmp = lhs.filename.localizedCaseInsensitiveCompare(rhs.filename)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                if lhs.messageID != rhs.messageID { return lhs.messageID < rhs.messageID }
                return lhs.attachmentID < rhs.attachmentID
            }
            return Array(matches.prefix(boundedLimit))
        }
        let rows = await searchIndexedAttachments(
            accountID: accountID,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            limit: max(boundedLimit, 25)
        )
        return Array(
            rows.filter { !excludedFolderIDs.contains($0.folderID) && (allowedFolderID == nil || $0.folderID == allowedFolderID) }
                .prefix(boundedLimit)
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
        let boundedLimit = min(max(1, limit), 25)
        if excludedMessageIDs.isEmpty {
            return await searchIndexedAttachments(
                accountID: accountID,
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                allowedFolderID: allowedFolderID,
                allowedMessageIDs: allowedMessageIDs,
                limit: boundedLimit
            )
        }
        if let allowedMessageIDs {
            let eligible = allowedMessageIDs.subtracting(excludedMessageIDs)
            guard !eligible.isEmpty else { return [] }
            return await searchIndexedAttachments(
                accountID: accountID,
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                allowedFolderID: allowedFolderID,
                allowedMessageIDs: eligible,
                limit: boundedLimit
            )
        }
        let indexedIDs = await indexedAttachmentMessageIDs(accountID: accountID)
        if !indexedIDs.isEmpty {
            let eligible = indexedIDs.subtracting(excludedMessageIDs)
            guard !eligible.isEmpty else { return [] }
            return await searchIndexedAttachments(
                accountID: accountID,
                query: query,
                excludedFolderIDs: excludedFolderIDs,
                allowedFolderID: allowedFolderID,
                allowedMessageIDs: eligible,
                limit: boundedLimit
            )
        }
        let rows = await searchIndexedAttachments(
            accountID: accountID,
            query: query,
            excludedFolderIDs: excludedFolderIDs,
            allowedFolderID: allowedFolderID,
            allowedMessageIDs: nil,
            limit: max(boundedLimit, 25)
        )
        return Array(rows.filter { !excludedMessageIDs.contains($0.messageID) }.prefix(boundedLimit))
    }
}
