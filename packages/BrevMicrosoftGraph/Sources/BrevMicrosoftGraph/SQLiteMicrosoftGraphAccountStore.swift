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
import SQLite3

/// Persistent SQLite-backed local cache for native Microsoft Graph accounts.
///
/// Opens under `Application Support/Brev/microsoft-graph-cache.sqlite` by default (or `:memory:`
/// for tests), enables `PRAGMA foreign_keys = ON`, `PRAGMA journal_mode = WAL`, and a 3-second busy
/// timeout, enforces `PRAGMA user_version` forward-version refusal without wiping, and indexes both
/// bounded folder reads and conversation reads.
public final class SQLiteMicrosoftGraphAccountStore: MicrosoftGraphAccountStore, @unchecked Sendable {
    /// Current on-disk SQLite schema version (`PRAGMA user_version`).
    public static let currentSchemaVersion = 1

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let folderDeltaScopeKey = "__folders__"
    /// How many headers a search reads and decrypts before it checks whether it is done or cancelled.
    static let searchChunkSize = 512
    private static let parallelDecodeThreshold = 64

    private let lock = NSLock()
    private let readLock = NSLock()
    private let database: OpaquePointer?
    private var readDatabase: OpaquePointer?
    private let isInMemory: Bool
    private let cipher: LocalStoreCipher

    /// Default per-device SQLite location (`Application Support/Brev/microsoft-graph-cache.sqlite`).
    public static func defaultDatabaseURL(applicationSupportURL: URL) -> URL {
        applicationSupportURL
            .appendingPathComponent("Brev", isDirectory: true)
            .appendingPathComponent("microsoft-graph-cache.sqlite")
    }

    /// Opens or creates a file-backed Microsoft Graph SQLite cache database.
    ///
    /// Defaults to `.defaultForDiskStore()` (persistent device-only Keychain key outside
    /// automated test harnesses) for Layer B AES-256-GCM payload encryption at rest.
    /// `onKeyRecovery` receives the drafts and attachments that were lost because their key is gone.
    public convenience init(
        databaseURL: URL,
        cipher: LocalStoreCipher = .defaultForDiskStore(),
        onKeyRecovery: ([LocalStoreRecoveryLoss]) -> Void = { LocalStoreRecoveryLog.record($0) }
    ) throws {
        let directory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        BrevStoreProtection.applyProtection()
        try self.init(databasePath: databaseURL.path, isInMemory: false, cipher: cipher, onKeyRecovery: onKeyRecovery)
    }

    /// Opens an in-memory SQLite database (`:memory:`) for isolated unit tests.
    public convenience init(
        inMemory: Bool = true,
        cipher: LocalStoreCipher = .ephemeral()
    ) throws {
        guard inMemory else {
            throw MicrosoftGraphAccountStoreError.openFailed
        }
        try self.init(databasePath: ":memory:", isInMemory: true, cipher: cipher)
    }

    private init(
        databasePath: String,
        isInMemory: Bool,
        cipher: LocalStoreCipher,
        onKeyRecovery: ([LocalStoreRecoveryLoss]) -> Void = { _ in }
    ) throws {
        self.isInMemory = isInMemory
        self.cipher = cipher
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databasePath, &pointer, flags, nil) == SQLITE_OK else {
            sqlite3_close(pointer)
            throw MicrosoftGraphAccountStoreError.openFailed
        }
        database = pointer
        sqlite3_busy_timeout(pointer, 3000)

        do {
            try configureAndMigrate(onKeyRecovery: onKeyRecovery)
            if !isInMemory {
                var openedRead: OpaquePointer?
                let readFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
                if sqlite3_open_v2(databasePath, &openedRead, readFlags, nil) == SQLITE_OK, let openedRead {
                    sqlite3_busy_timeout(openedRead, 3000)
                    readDatabase = openedRead
                } else {
                    sqlite3_close(openedRead)
                }
            }
        } catch let error as MicrosoftGraphAccountStoreError {
            // deinit closes the connections. It also runs when this initializer throws.
            throw error
        } catch {
            throw MicrosoftGraphAccountStoreError.migrationFailed
        }
    }

    deinit {
        if let readDatabase {
            sqlite3_close(readDatabase)
        }
        sqlite3_close(database)
    }

    private func withReadConnection<T>(_ operation: (OpaquePointer) throws -> T) throws -> T {
        if let readDatabase {
            return try readLock.withLock {
                try operation(readDatabase)
            }
        }
        return try lock.withLock {
            guard let database else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return try operation(database)
        }
    }

    // MARK: Diagnostic helpers (for verification tests)

    /// Returns the active SQLite `journal_mode` pragma value (e.g. `"wal"` or `"memory"`).
    public func currentJournalMode() throws -> String {
        try lock.withLock {
            let statement = try prepare("PRAGMA journal_mode;")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW, let mode = string(statement, column: 0) else {
                throw MicrosoftGraphAccountStoreError.databaseFailure
            }
            return mode.lowercased()
        }
    }

    /// Returns the `EXPLAIN QUERY PLAN` lines for the bounded folder header query.
    public func explainBoundedFolderQueryPlan(includeSince: Bool = true) throws -> [String] {
        let sinceClause = includeSince ? " AND received_at >= ?" : ""
        let sql = """
        EXPLAIN QUERY PLAN
        SELECT header_json FROM graph_messages
        WHERE account_id = ? AND mailbox_key = ? AND folder_id = ?\(sinceClause)
        ORDER BY received_at DESC, message_id ASC
        LIMIT ?;
        """
        return try explainPlan(sql)
    }

    /// Returns the `EXPLAIN QUERY PLAN` lines for a later chunk of a header search in `folderCount` folders, or in
    /// the whole mailbox when it is 0.
    func explainSearchQueryPlan(folderCount: Int) throws -> [String] {
        var clauses = ["account_id = ?", "mailbox_key = ?"]
        if let folderClause = Self.folderClause(count: folderCount) { clauses.append(folderClause) }
        clauses.append(Self.laterChunkClause)
        return try explainPlan("EXPLAIN QUERY PLAN " + Self.searchSQL(where: clauses))
    }

    /// Returns the `EXPLAIN QUERY PLAN` lines for the conversation header query.
    public func explainConversationQueryPlan() throws -> [String] {
        let sql = """
        EXPLAIN QUERY PLAN
        SELECT header_json FROM graph_messages
        WHERE account_id = ? AND mailbox_key = ? AND conversation_id = ?
        ORDER BY received_at ASC, message_id ASC;
        """
        return try explainPlan(sql)
    }

    // MARK: Folders

    public func folders(accountID: String, mailboxKey: String) async throws -> [Folder] {
        try validate(accountID)
        try validate(mailboxKey)
        return try withReadConnection { connection in
            let statement = try prepare("""
            SELECT folder_id, name, role, parent_id, unread_count, total_count
            FROM graph_folders
            WHERE account_id = ? AND mailbox_key = ?
            ORDER BY name COLLATE NOCASE ASC, folder_id ASC;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            var result: [Folder] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let id = string(statement, column: 0),
                      let name = string(statement, column: 1),
                      let roleRaw = string(statement, column: 2)
                else {
                    throw MicrosoftGraphAccountStoreError.malformedStoredRecord
                }
                let role = FolderRole(rawValue: roleRaw) ?? .custom
                let parentID = string(statement, column: 3)
                let unread = Int(sqlite3_column_int64(statement, 4))
                let total = Int(sqlite3_column_int64(statement, 5))
                result.append(
                    Folder(
                        id: id,
                        name: name,
                        role: role,
                        parentID: parentID,
                        unreadCount: unread,
                        totalCount: total
                    )
                )
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return result
        }
    }

    public func upsertFolders(_ folders: [Folder], accountID: String, mailboxKey: String) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !folders.isEmpty else { return }
        try lock.withLock {
            try begin()
            do {
                try ensureAccountRow(accountID: accountID)
                for folder in folders {
                    try upsertFolderRow(folder, accountID: accountID, mailboxKey: mailboxKey)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func replaceFolders(_ folders: [Folder], accountID: String, mailboxKey: String) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try lock.withLock {
            try begin()
            do {
                try ensureAccountRow(accountID: accountID)
                try execute(
                    "DELETE FROM graph_folders WHERE account_id = ? AND mailbox_key = ?;",
                    bindings: [.text(accountID), .text(mailboxKey)]
                )
                for folder in folders {
                    try upsertFolderRow(folder, accountID: accountID, mailboxKey: mailboxKey)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func removeFolders(ids: [String], accountID: String, mailboxKey: String) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !ids.isEmpty else { return }
        try lock.withLock {
            try begin()
            do {
                for folderID in ids {
                    try validate(folderID)
                    try execute(
                        "DELETE FROM graph_folders WHERE account_id = ? AND mailbox_key = ? AND folder_id = ?;",
                        bindings: [.text(accountID), .text(mailboxKey), .text(folderID)]
                    )
                    for scopeKey in [Self.messageDeltaScopeKey(folderID), Self.unlistedMessagesScopeKey(folderID)] {
                        try execute(
                            "DELETE FROM graph_delta_links WHERE account_id = ? AND mailbox_key = ? AND scope_key = ?;",
                            bindings: [.text(accountID), .text(mailboxKey), .text(scopeKey)]
                        )
                    }
                    try execute(
                        "DELETE FROM graph_messages WHERE account_id = ? AND mailbox_key = ? AND folder_id = ?;",
                        bindings: [.text(accountID), .text(mailboxKey), .text(folderID)]
                    )
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func wellKnownFolderIDs(accountID: String, mailboxKey: String) async throws -> [String: String] {
        var folderIDs: [String: String] = [:]
        for name in MicrosoftGraphMailFolder.wellKnownNames {
            folderIDs[name] = try await readDeltaLink(
                accountID: accountID,
                mailboxKey: mailboxKey,
                scopeKey: Self.wellKnownFolderScopeKey(name)
            )
        }
        return folderIDs
    }

    public func setWellKnownFolderID(
        _ folderID: String,
        name: String,
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(folderID)
        try await writeDeltaLink(
            folderID,
            accountID: accountID,
            mailboxKey: mailboxKey,
            scopeKey: Self.wellKnownFolderScopeKey(name)
        )
    }

    // MARK: Messages

    public func upsertMessages(_ headers: [MessageHeader], accountID: String, mailboxKey: String) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !headers.isEmpty else { return }
        let encoder = JSONEncoder()
        try lock.withLock {
            try begin()
            do {
                try ensureAccountRow(accountID: accountID)
                for header in headers {
                    try upsertMessageRow(header, accountID: accountID, mailboxKey: mailboxKey, encoder: encoder)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func removeMessages(ids: [String], accountID: String, mailboxKey: String) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !ids.isEmpty else { return }
        try lock.withLock {
            try begin()
            do {
                for messageID in ids {
                    try validate(messageID)
                    try deleteMessageArtifacts(accountID: accountID, mailboxKey: mailboxKey, messageID: messageID)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func message(accountID: String, mailboxKey: String, messageID: String) async throws -> MessageHeader? {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(messageID)
        let stored = try withReadConnection { connection in
            try readMessageBlob(accountID: accountID, mailboxKey: mailboxKey, messageID: messageID, on: connection)
        }
        return try stored.map { try decodeHeaderBlobs([$0]) }?.first
    }

    /// Looks up a delta's changed IDs with one indexed query per batch.
    public func messages(accountID: String, mailboxKey: String, ids: Set<String>) async throws -> [MessageHeader] {
        try validate(accountID)
        try validate(mailboxKey)
        let ids = Array(ids)
        let blobs: [Data] = try withReadConnection { connection in
            var blobs: [Data] = []
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = ids[start ..< min(start + 500, ids.count)]
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let statement = try prepare("""
                SELECT header_json FROM graph_messages
                WHERE account_id = ? AND mailbox_key = ? AND message_id IN (\(placeholders));
                """, on: connection)
                defer { sqlite3_finalize(statement) }
                bind(accountID, to: statement, at: 1)
                bind(mailboxKey, to: statement, at: 2)
                for (offset, id) in chunk.enumerated() {
                    bind(id, to: statement, at: Int32(offset + 3))
                }
                blobs += try collectHeaderBlobs(from: statement)
            }
            return blobs
        }
        return try decodeHeaderBlobs(blobs)
    }

    public func boundedMessages(
        accountID: String,
        mailboxKey: String,
        folderID: String,
        since: Date?,
        limit: Int
    ) async throws -> [MessageHeader] {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(folderID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let sincePredicate = since == nil ? "" : " AND received_at >= ?"
            let statement = try prepare("""
            SELECT header_json FROM graph_messages
            WHERE account_id = ? AND mailbox_key = ? AND folder_id = ?\(sincePredicate)
            ORDER BY received_at DESC, message_id ASC
            LIMIT ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            var index: Int32 = 1
            bind(accountID, to: statement, at: index)
            index += 1
            bind(mailboxKey, to: statement, at: index)
            index += 1
            bind(folderID, to: statement, at: index)
            index += 1
            if let since {
                sqlite3_bind_double(statement, index, since.timeIntervalSince1970)
                index += 1
            }
            sqlite3_bind_int64(statement, index, Int64(limit))
            return try collectHeaderBlobs(from: statement)
        }
        return try decodeHeaderBlobs(blobs)
    }

    public func messagesPage(
        accountID: String,
        mailboxKey: String,
        folderID: String,
        offset: Int,
        limit: Int
    ) async throws -> [MessageHeader] {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(folderID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT header_json FROM graph_messages
            WHERE account_id = ? AND mailbox_key = ? AND folder_id = ?
            ORDER BY received_at DESC, message_id ASC
            LIMIT ? OFFSET ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            bind(folderID, to: statement, at: 3)
            sqlite3_bind_int64(statement, 4, Int64(limit))
            sqlite3_bind_int64(statement, 5, Int64(max(0, offset)))
            return try collectHeaderBlobs(from: statement)
        }
        return try decodeHeaderBlobs(blobs)
    }

    public func conversationMessages(
        accountID: String,
        mailboxKey: String,
        conversationID: String
    ) async throws -> [MessageHeader] {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(conversationID)
        let blobs: [Data] = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT header_json FROM graph_messages
            WHERE account_id = ? AND mailbox_key = ? AND conversation_id = ?
            ORDER BY received_at ASC, message_id ASC;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            bind(conversationID, to: statement, at: 3)
            return try collectHeaderBlobs(from: statement)
        }
        return try decodeHeaderBlobs(blobs)
    }

    public func searchCachedMessages(
        accountID: String,
        mailboxKey: String,
        query: SearchQuery,
        limit: Int
    ) async throws -> [MessageHeader] {
        try validate(accountID)
        try validate(mailboxKey)
        guard limit > 0 else { return [] }
        var clauses = ["account_id = ?", "mailbox_key = ?"]
        var bindings: [SQLiteBinding] = [.text(accountID), .text(mailboxKey)]

        if let isUnread = query.isUnread {
            clauses.append("is_read = ?")
            bindings.append(.int(isUnread ? 0 : 1))
        }
        if let isFlagged = query.isFlagged {
            clauses.append("is_flagged = ?")
            bindings.append(.int(isFlagged ? 1 : 0))
        }
        if let hasAttachments = query.hasAttachments {
            clauses.append("has_attachments = ?")
            bindings.append(.int(hasAttachments ? 1 : 0))
        }
        if let folderScope = query.folderScope, let folderClause = Self.folderClause(count: folderScope.count) {
            clauses.append(folderClause)
            bindings += folderScope.sorted().map { .text($0) }
        }
        if let dateRange = query.dateRange {
            clauses.append("received_at >= ? AND received_at <= ?")
            bindings.append(.double(dateRange.lowerBound.timeIntervalSince1970))
            bindings.append(.double(dateRange.upperBound.timeIntervalSince1970))
        }

        let prepared = query.prepared()
        var matches: [MessageHeader] = []
        var last: SearchPosition?
        while true {
            try Task.checkCancellation()
            let rows = try searchRows(where: clauses, bindings: bindings, after: last)
            for slice in decodeMatches(rows.map(\.header), of: prepared) {
                matches += slice.matches
                // An unreadable row only matters when the search gets as far as that row.
                if matches.count >= limit { return Array(matches.prefix(limit)) }
                if let error = slice.error { throw error }
            }
            guard rows.count == Self.searchChunkSize else { return matches }
            last = rows.last?.position
        }
    }

    /// Where a row stands in the newest-first order.
    private struct SearchPosition {
        let receivedAt: Double
        let messageID: String
    }

    /// Reads the encrypted headers of the next chunk. The connection is free again between chunks.
    private func searchRows(
        where clauses: [String],
        bindings: [SQLiteBinding],
        after last: SearchPosition?
    ) throws -> [(header: Data, position: SearchPosition)] {
        var clauses = clauses
        var bindings = bindings
        if let last {
            clauses.append(Self.laterChunkClause)
            bindings += [.double(last.receivedAt), .double(last.receivedAt), .text(last.messageID)]
        }
        return try withReadConnection { connection in
            let statement = try prepare(Self.searchSQL(where: clauses), on: connection)
            defer { sqlite3_finalize(statement) }
            bindAll(bindings, to: statement)
            var rows: [(header: Data, position: SearchPosition)] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let header = blob(statement, column: 0), let messageID = string(statement, column: 2) else {
                    throw MicrosoftGraphAccountStoreError.malformedStoredRecord
                }
                let receivedAt = sqlite3_column_double(statement, 1)
                rows.append((header, SearchPosition(receivedAt: receivedAt, messageID: messageID)))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return rows
        }
    }

    private static let laterChunkClause = "received_at <= ? AND (received_at < ? OR message_id > ?)"

    /// One folder is read in date order from the folder index. For several, the plus sign keeps SQLite on the date
    /// index, since the folder index would sort every match again for each chunk.
    private static func folderClause(count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "folder_id = ?"
        default: "+folder_id IN (\(Array(repeating: "?", count: count).joined(separator: ",")))"
        }
    }

    private static func searchSQL(where clauses: [String]) -> String {
        """
        SELECT header_json, received_at, message_id FROM graph_messages
        WHERE \(clauses.joined(separator: " AND "))
        ORDER BY received_at DESC, message_id ASC
        LIMIT \(searchChunkSize);
        """
    }

    /// Decrypts `blobs` and keeps the headers that match, on several cores when there are many. The slices come
    /// back in the order of `blobs`, each up to its first unreadable row.
    private func decodeMatches(
        _ blobs: [Data],
        of query: PreparedSearchQuery
    ) -> [(matches: [MessageHeader], error: (any Error)?)] {
        guard !blobs.isEmpty else { return [] }
        let workers = blobs.count < Self.parallelDecodeThreshold
            ? 1 : min(max(2, ProcessInfo.processInfo.activeProcessorCount), 8)
        let sliceSize = (blobs.count + workers - 1) / workers
        let starts = Array(stride(from: 0, to: blobs.count, by: sliceSize))
        var slices = [(matches: [MessageHeader], error: (any Error)?)](repeating: ([], nil), count: starts.count)
        slices.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: starts.count) { index in
                let decoder = JSONDecoder()
                do {
                    for stored in blobs[starts[index] ..< min(starts[index] + sliceSize, blobs.count)] {
                        let header = try self.decodeHeader(stored, using: decoder)
                        if query.matches(header) { slots[index].matches.append(header) }
                    }
                } catch {
                    slots[index].error = error
                }
            }
        }
        return slices
    }

    public func updateMessageRead(
        accountID: String,
        mailboxKey: String,
        messageIDs: [String],
        isRead: Bool
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !messageIDs.isEmpty else { return }
        let encoder = JSONEncoder()
        try lock.withLock {
            try begin()
            do {
                for messageID in messageIDs {
                    guard var existing = try readMessageRow(
                        accountID: accountID,
                        mailboxKey: mailboxKey,
                        messageID: messageID
                    ) else { continue }
                    existing.isRead = isRead
                    try upsertMessageRow(existing, accountID: accountID, mailboxKey: mailboxKey, encoder: encoder)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func updateMessageFlagged(
        accountID: String,
        mailboxKey: String,
        messageIDs: [String],
        isFlagged: Bool
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !messageIDs.isEmpty else { return }
        let encoder = JSONEncoder()
        try lock.withLock {
            try begin()
            do {
                for messageID in messageIDs {
                    guard var existing = try readMessageRow(
                        accountID: accountID,
                        mailboxKey: mailboxKey,
                        messageID: messageID
                    ) else { continue }
                    existing.isFlagged = isFlagged
                    if !isFlagged { existing.flagColor = nil }
                    try upsertMessageRow(existing, accountID: accountID, mailboxKey: mailboxKey, encoder: encoder)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func updateMessageCategories(
        accountID: String,
        mailboxKey: String,
        messageID: String,
        categories: [String]
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(messageID)
        let encoder = JSONEncoder()
        try lock.withLock {
            try begin()
            do {
                if var existing = try readMessageRow(
                    accountID: accountID,
                    mailboxKey: mailboxKey,
                    messageID: messageID
                ) {
                    existing.labels = categories
                    try upsertMessageRow(existing, accountID: accountID, mailboxKey: mailboxKey, encoder: encoder)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func moveMessagesLocally(
        _ newHeaders: [String: MessageHeader],
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        for oldMessageID in newHeaders.keys {
            try validate(oldMessageID)
        }
        guard !newHeaders.isEmpty else { return }
        let encoder = JSONEncoder()
        try inTransaction {
            try ensureAccountRow(accountID: accountID)
            for (oldMessageID, newHeader) in newHeaders {
                if oldMessageID != newHeader.id {
                    // Preserve cached body/raw bytes under the new Exchange message ID when moving folders.
                    for table in ["graph_bodies", "graph_raw_sources"] {
                        try execute("""
                        UPDATE OR REPLACE \(table)
                        SET message_id = ?
                        WHERE account_id = ? AND mailbox_key = ? AND message_id = ?;
                        """, bindings: [.text(newHeader.id), .text(accountID), .text(mailboxKey), .text(oldMessageID)])
                    }
                    try execute(
                        "DELETE FROM graph_messages WHERE account_id = ? AND mailbox_key = ? AND message_id = ?;",
                        bindings: [.text(accountID), .text(mailboxKey), .text(oldMessageID)]
                    )
                }
                try upsertMessageRow(newHeader, accountID: accountID, mailboxKey: mailboxKey, encoder: encoder)
            }
        }
    }

    // MARK: Bodies, raw MIME & attachments

    public func cachedBody(
        accountID: String,
        mailboxKey: String,
        messageID: String
    ) async throws -> MessageBody? {
        guard let stored = try cachedPayload(
            "body_json", in: "graph_bodies", idColumn: "message_id",
            accountID: accountID, mailboxKey: mailboxKey, id: messageID
        ) else { return nil }
        guard let body = try? JSONDecoder().decode(MessageBody.self, from: stored) else {
            throw MicrosoftGraphAccountStoreError.malformedStoredRecord
        }
        return body
    }

    /// Reads one encrypted value on the read connection, so opening mail never waits for a sync that is writing,
    /// and decrypts it after the connection is free again.
    private func cachedPayload(
        _ column: String,
        in table: String,
        idColumn: String,
        accountID: String,
        mailboxKey: String,
        id: String
    ) throws -> Data? {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(id)
        let stored: Data? = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT \(column) FROM \(table)
            WHERE account_id = ? AND mailbox_key = ? AND \(idColumn) = ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            bind(id, to: statement, at: 3)
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return blob(statement, column: 0)
        }
        return try stored.map(cipher.open)
    }

    public func storeBody(_ body: MessageBody, accountID: String, mailboxKey: String) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(body.messageID)
        let data = try cipher.seal(JSONEncoder().encode(body))
        try lock.withLock {
            try ensureAccountRow(accountID: accountID)
            try execute("""
            INSERT INTO graph_bodies (account_id, mailbox_key, message_id, body_json)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(account_id, mailbox_key, message_id)
            DO UPDATE SET body_json = excluded.body_json;
            """, bindings: [.text(accountID), .text(mailboxKey), .text(body.messageID), .blob(data)])
        }
    }

    public func cachedRawMessageData(
        accountID: String,
        mailboxKey: String,
        messageID: String
    ) async throws -> Data? {
        try cachedPayload(
            "raw_data", in: "graph_raw_sources", idColumn: "message_id",
            accountID: accountID, mailboxKey: mailboxKey, id: messageID
        )
    }

    public func storeRawMessageData(
        _ data: Data,
        accountID: String,
        mailboxKey: String,
        messageID: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(messageID)
        let sealedData = try cipher.seal(data)
        try lock.withLock {
            try ensureAccountRow(accountID: accountID)
            try execute("""
            INSERT INTO graph_raw_sources (account_id, mailbox_key, message_id, raw_data)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(account_id, mailbox_key, message_id)
            DO UPDATE SET raw_data = excluded.raw_data;
            """, bindings: [.text(accountID), .text(mailboxKey), .text(messageID), .blob(sealedData)])
        }
    }

    public func cachedAttachment(
        accountID: String,
        mailboxKey: String,
        attachmentID: String
    ) async throws -> Data? {
        try cachedPayload(
            "data", in: "graph_attachments", idColumn: "attachment_id",
            accountID: accountID, mailboxKey: mailboxKey, id: attachmentID
        )
    }

    public func storeAttachment(
        _ data: Data,
        accountID: String,
        mailboxKey: String,
        attachmentID: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(attachmentID)
        let sealedData = try cipher.seal(data)
        try lock.withLock {
            try ensureAccountRow(accountID: accountID)
            try execute("""
            INSERT INTO graph_attachments (account_id, mailbox_key, attachment_id, data)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(account_id, mailbox_key, attachment_id)
            DO UPDATE SET data = excluded.data;
            """, bindings: [.text(accountID), .text(mailboxKey), .text(attachmentID), .blob(sealedData)])
        }
    }

    public func evictBodies(
        accountID: String,
        mailboxKey: String,
        folderID: String,
        olderThan cutoff: Date?,
        keepsBodies: Bool,
        keepingMessageIDs: Set<String>
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(folderID)
        guard !keepsBodies || cutoff != nil else { return }
        try lock.withLock {
            var clauses = ["m.account_id = ?", "m.mailbox_key = ?", "m.folder_id = ?"]
            var bindings: [SQLiteBinding] = [.text(accountID), .text(mailboxKey), .text(folderID)]
            if keepsBodies, let cutoff {
                clauses.append("m.received_at < ?")
                bindings.append(.double(cutoff.timeIntervalSince1970))
            }
            if !keepingMessageIDs.isEmpty {
                let sortedPins = keepingMessageIDs.sorted()
                let placeholders = sortedPins.map { _ in "?" }.joined(separator: ",")
                clauses.append("m.message_id NOT IN (\(placeholders))")
                for pin in sortedPins {
                    bindings.append(.text(pin))
                }
            }
            try begin()
            do {
                try execute("""
                DELETE FROM graph_bodies
                WHERE account_id = ? AND mailbox_key = ? AND message_id IN (
                    SELECT m.message_id FROM graph_messages AS m
                    WHERE \(clauses.joined(separator: " AND "))
                );
                """, bindings: [.text(accountID), .text(mailboxKey)] + bindings)
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func cachedAttachmentMessages(
        accountID: String,
        mailboxKey: String,
        folderIDs: Set<String>
    ) async throws -> [CachedAttachmentMessage] {
        try validate(accountID)
        try validate(mailboxKey)
        guard !folderIDs.isEmpty else { return [] }
        return try lock.withLock {
            let sortedFolders = folderIDs.sorted()
            let placeholders = sortedFolders.map { _ in "?" }.joined(separator: ",")
            let statement = try prepare("""
            SELECT
                m.header_json,
                b.body_json,
                f.folder_id,
                f.name,
                f.role,
                f.parent_id,
                f.unread_count,
                f.total_count
            FROM graph_messages AS m
            INNER JOIN graph_bodies AS b
                ON b.account_id = m.account_id
               AND b.mailbox_key = m.mailbox_key
               AND b.message_id = m.message_id
            LEFT JOIN graph_folders AS f
                ON f.account_id = m.account_id
               AND f.mailbox_key = m.mailbox_key
               AND f.folder_id = m.folder_id
            WHERE m.account_id = ? AND m.mailbox_key = ? AND m.folder_id IN (\(placeholders))
            ORDER BY m.received_at DESC, m.message_id ASC;
            """)
            defer { sqlite3_finalize(statement) }
            var bindings: [SQLiteBinding] = [.text(accountID), .text(mailboxKey)]
            for folder in sortedFolders {
                bindings.append(.text(folder))
            }
            bindAll(bindings, to: statement)
            let decoder = JSONDecoder()
            var results: [CachedAttachmentMessage] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let rawHeaderBlob = blob(statement, column: 0),
                      let rawBodyBlob = blob(statement, column: 1)
                else {
                    throw MicrosoftGraphAccountStoreError.malformedStoredRecord
                }
                let headerBlob = try cipher.open(rawHeaderBlob)
                let bodyBlob = try cipher.open(rawBodyBlob)
                guard let header = try? decoder.decode(MessageHeader.self, from: headerBlob),
                      let body = try? decoder.decode(MessageBody.self, from: bodyBlob)
                else {
                    throw MicrosoftGraphAccountStoreError.malformedStoredRecord
                }
                if !body.attachments.isEmpty {
                    let folder: Folder
                    if let folderID = string(statement, column: 2),
                       let name = string(statement, column: 3),
                       let roleRaw = string(statement, column: 4) {
                        folder = Folder(
                            id: folderID,
                            name: name,
                            role: FolderRole(rawValue: roleRaw) ?? .custom,
                            parentID: string(statement, column: 5),
                            unreadCount: Int(sqlite3_column_int64(statement, 6)),
                            totalCount: Int(sqlite3_column_int64(statement, 7))
                        )
                    } else {
                        folder = Folder(id: header.folderID, name: header.folderID, role: .custom)
                    }
                    results.append(CachedAttachmentMessage(folder: folder, header: header, body: body))
                }
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return results
        }
    }

    // MARK: Delta links

    public func folderDeltaLink(accountID: String, mailboxKey: String) async throws -> String? {
        try await readDeltaLink(accountID: accountID, mailboxKey: mailboxKey, scopeKey: Self.folderDeltaScopeKey)
    }

    public func setFolderDeltaLink(_ deltaLink: String?, accountID: String, mailboxKey: String) async throws {
        try await writeDeltaLink(
            deltaLink,
            accountID: accountID,
            mailboxKey: mailboxKey,
            scopeKey: Self.folderDeltaScopeKey
        )
    }

    public func messageDeltaLink(accountID: String, mailboxKey: String, folderID: String) async throws -> String? {
        try validate(folderID)
        return try await readDeltaLink(
            accountID: accountID,
            mailboxKey: mailboxKey,
            scopeKey: Self.messageDeltaScopeKey(folderID)
        )
    }

    public func setMessageDeltaLink(
        _ deltaLink: String?,
        accountID: String,
        mailboxKey: String,
        folderID: String
    ) async throws {
        try validate(folderID)
        try await writeDeltaLink(
            deltaLink,
            accountID: accountID,
            mailboxKey: mailboxKey,
            scopeKey: Self.messageDeltaScopeKey(folderID)
        )
    }

    public func unlistedMessageIDs(
        accountID: String,
        mailboxKey: String,
        folderID: String
    ) async throws -> Set<String>? {
        try validate(folderID)
        guard let json = try await readDeltaLink(
            accountID: accountID,
            mailboxKey: mailboxKey,
            scopeKey: Self.unlistedMessagesScopeKey(folderID)
        ) else { return nil }
        guard let messageIDs = try? JSONDecoder().decode(Set<String>.self, from: Data(json.utf8)) else {
            throw MicrosoftGraphAccountStoreError.malformedStoredRecord
        }
        return messageIDs
    }

    public func setUnlistedMessageIDs(
        _ messageIDs: Set<String>?,
        accountID: String,
        mailboxKey: String,
        folderID: String
    ) async throws {
        try validate(folderID)
        let json = try messageIDs.map { try String(decoding: JSONEncoder().encode($0), as: UTF8.self) }
        try await writeDeltaLink(
            json,
            accountID: accountID,
            mailboxKey: mailboxKey,
            scopeKey: Self.unlistedMessagesScopeKey(folderID)
        )
    }

    // MARK: Exchange categories

    public func categories(
        accountID: String,
        mailboxKey: String
    ) async throws -> [MicrosoftGraphOutlookCategory] {
        try validate(accountID)
        try validate(mailboxKey)
        return try lock.withLock {
            let statement = try prepare("""
            SELECT category_id, display_name, color_preset
            FROM graph_categories
            WHERE account_id = ? AND mailbox_key = ?
            ORDER BY display_name COLLATE NOCASE ASC, category_id ASC;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            var result: [MicrosoftGraphOutlookCategory] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let id = string(statement, column: 0),
                      let name = string(statement, column: 1)
                else {
                    throw MicrosoftGraphAccountStoreError.malformedStoredRecord
                }
                result.append(
                    MicrosoftGraphOutlookCategory(
                        id: id,
                        displayName: name,
                        color: string(statement, column: 2)
                    )
                )
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return result
        }
    }

    public func replaceCategories(
        _ categories: [MicrosoftGraphOutlookCategory],
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try lock.withLock {
            try begin()
            do {
                try ensureAccountRow(accountID: accountID)
                try execute(
                    "DELETE FROM graph_categories WHERE account_id = ? AND mailbox_key = ?;",
                    bindings: [.text(accountID), .text(mailboxKey)]
                )
                for category in categories {
                    try upsertCategoryRow(category, accountID: accountID, mailboxKey: mailboxKey)
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func upsertCategory(
        _ category: MicrosoftGraphOutlookCategory,
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try lock.withLock {
            try begin()
            do {
                try ensureAccountRow(accountID: accountID)
                try upsertCategoryRow(category, accountID: accountID, mailboxKey: mailboxKey)
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func removeCategory(id: String, accountID: String, mailboxKey: String) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(id)
        try lock.withLock {
            try execute(
                "DELETE FROM graph_categories WHERE account_id = ? AND mailbox_key = ? AND category_id = ?;",
                bindings: [.text(accountID), .text(mailboxKey), .text(id)]
            )
        }
    }

    // MARK: Shared mailboxes & account lifecycle

    public func sharedMailboxes(accountID: String) async throws -> [MicrosoftGraphSharedMailboxRecord] {
        try validate(accountID)
        return try lock.withLock {
            let statement = try prepare("""
            SELECT email, display_name, added_at
            FROM graph_shared_mailboxes
            WHERE account_id = ?
            ORDER BY added_at ASC, email COLLATE NOCASE ASC;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            var records: [MicrosoftGraphSharedMailboxRecord] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let email = string(statement, column: 0),
                      let displayName = string(statement, column: 1)
                else {
                    throw MicrosoftGraphAccountStoreError.malformedStoredRecord
                }
                let addedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 2))
                records.append(
                    MicrosoftGraphSharedMailboxRecord(
                        email: email,
                        displayName: displayName,
                        addedAt: addedAt
                    )
                )
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return records
        }
    }

    // MARK: Staged drafts & attachments

    public func upsertStagedDraft(
        _ record: MicrosoftGraphStagedDraft,
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try inTransaction {
            try ensureAccountRow(accountID: accountID)
            if let remoteID = record.draft.remoteID,
               let other = try? readStagedDraft(idOrRemoteID: remoteID, accountID: accountID, mailboxKey: mailboxKey),
               other.draft.id != record.draft.id, other.isUnsynced {
                try writeStagedDraft(other.withoutServerCopy(), accountID: accountID, mailboxKey: mailboxKey)
            }
            try writeStagedDraft(record, accountID: accountID, mailboxKey: mailboxKey)
        }
    }

    @discardableResult
    public func changeStagedDraft(
        idOrRemoteID: String,
        accountID: String,
        mailboxKey: String,
        _ change: @Sendable (MicrosoftGraphStagedDraft) -> MicrosoftGraphStagedDraft?
    ) async throws -> (before: MicrosoftGraphStagedDraft?, after: MicrosoftGraphStagedDraft?) {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(idOrRemoteID)
        return try inTransaction {
            guard let before = try readStagedDraft(idOrRemoteID: idOrRemoteID, accountID: accountID, mailboxKey: mailboxKey)
            else { return (nil, nil) }
            let after = change(before)
            if let after {
                if after != before { try writeStagedDraft(after, accountID: accountID, mailboxKey: mailboxKey) }
            } else {
                try execute(
                    "DELETE FROM graph_staged_drafts WHERE account_id = ? AND mailbox_key = ? AND local_id = ?;",
                    bindings: [.text(accountID), .text(mailboxKey), .text(before.draft.id)]
                )
            }
            return (before, after)
        }
    }

    /// Runs `body` as one transaction while holding the lock.
    private func inTransaction<Result>(_ body: () throws -> Result) throws -> Result {
        try lock.withLock {
            try begin()
            do {
                let result = try body()
                try commit()
                return result
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    /// Stores the only row of a draft, keyed by its remote ID or, without a server copy, by its local ID.
    private func writeStagedDraft(_ record: MicrosoftGraphStagedDraft, accountID: String, mailboxKey: String) throws {
        let key = record.draft.remoteID ?? record.draft.id
        try validate(key)
        try validate(record.draft.id)
        let data = try cipher.seal(JSONEncoder().encode(record))
        try execute(
            "DELETE FROM graph_staged_drafts WHERE account_id = ? AND mailbox_key = ? AND local_id = ? AND remote_id != ?;",
            bindings: [.text(accountID), .text(mailboxKey), .text(record.draft.id), .text(key)]
        )
        try execute("""
        INSERT INTO graph_staged_drafts (account_id, mailbox_key, remote_id, local_id, draft_json)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(account_id, mailbox_key, remote_id) DO UPDATE SET
            local_id = excluded.local_id,
            draft_json = excluded.draft_json;
        """, bindings: [
            .text(accountID),
            .text(mailboxKey),
            .text(key),
            .text(record.draft.id),
            .blob(data)
        ])
    }

    public func stagedDraftRecord(
        idOrRemoteID: String,
        accountID: String,
        mailboxKey: String
    ) async throws -> MicrosoftGraphStagedDraft? {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(idOrRemoteID)
        return try lock.withLock {
            try readStagedDraft(idOrRemoteID: idOrRemoteID, accountID: accountID, mailboxKey: mailboxKey)
        }
    }

    public func stagedDraftIDs(accountID: String, mailboxKey: String) async throws -> Set<String> {
        try validate(accountID)
        try validate(mailboxKey)
        return try withReadConnection { connection in
            let statement = try prepare(
                "SELECT remote_id, local_id FROM graph_staged_drafts WHERE account_id = ? AND mailbox_key = ?;",
                on: connection
            )
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            var ids: Set<String> = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                ids.formUnion([string(statement, column: 0), string(statement, column: 1)].compactMap(\.self))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return ids
        }
    }

    public func localOnlyDrafts(accountID: String, mailboxKey: String) async throws -> [MicrosoftGraphStagedDraft] {
        try stagedDrafts(accountID: accountID, mailboxKey: mailboxKey, hasServerCopy: false)
            .sorted { ($0.savedAt ?? .distantPast) > ($1.savedAt ?? .distantPast) }
    }

    public func unsyncedServerDrafts(accountID: String, mailboxKey: String) async throws -> [MicrosoftGraphStagedDraft] {
        try stagedDrafts(accountID: accountID, mailboxKey: mailboxKey, hasServerCopy: true).filter(\.isUnsynced)
    }

    private func stagedDrafts(
        accountID: String,
        mailboxKey: String,
        hasServerCopy: Bool
    ) throws -> [MicrosoftGraphStagedDraft] {
        try validate(accountID)
        try validate(mailboxKey)
        return try lock.withLock {
            let statement = try prepare("""
            SELECT draft_json FROM graph_staged_drafts
            WHERE account_id = ? AND mailbox_key = ? AND remote_id \(hasServerCopy ? "!=" : "=") local_id;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            var records: [MicrosoftGraphStagedDraft] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                // One damaged row must not hide the other drafts.
                if let record = try? decodeStagedDraftRow(statement), (record.draft.remoteID != nil) == hasServerCopy {
                    records.append(record)
                }
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return records
        }
    }

    public func unsyncedDraftCount(accountID: String) async throws -> Int {
        try validate(accountID)
        return try lock.withLock {
            let statement = try prepare(
                "SELECT draft_json, remote_id = local_id FROM graph_staged_drafts WHERE account_id = ?;"
            )
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            var count = 0
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                // A damaged row still counts when the server has no copy of it.
                let hasNoServerCopy = sqlite3_column_int(statement, 1) != 0
                if hasNoServerCopy || (try? decodeStagedDraftRow(statement))?.isUnsynced == true { count += 1 }
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return count
        }
    }

    private func readStagedDraft(
        idOrRemoteID: String,
        accountID: String,
        mailboxKey: String
    ) throws -> MicrosoftGraphStagedDraft? {
        let statement = try prepare("""
        SELECT draft_json FROM graph_staged_drafts
        WHERE account_id = ? AND mailbox_key = ? AND (remote_id = ? OR local_id = ?)
        LIMIT 1;
        """)
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        bind(mailboxKey, to: statement, at: 2)
        bind(idOrRemoteID, to: statement, at: 3)
        bind(idOrRemoteID, to: statement, at: 4)
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW else { throw MicrosoftGraphAccountStoreError.malformedStoredRecord }
        return try decodeStagedDraftRow(statement)
    }

    private func decodeStagedDraftRow(_ statement: OpaquePointer) throws -> MicrosoftGraphStagedDraft {
        guard let rawData = blob(statement, column: 0) else {
            throw MicrosoftGraphAccountStoreError.malformedStoredRecord
        }
        let data = try cipher.open(rawData)
        guard let record = try? JSONDecoder().decode(MicrosoftGraphStagedDraft.self, from: data) else {
            throw MicrosoftGraphAccountStoreError.malformedStoredRecord
        }
        return record
    }

    public func upsertStagedAttachment(
        _ attachment: MicrosoftGraphStagedAttachment,
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(attachment.id)
        try validate(attachment.draftID)
        try lock.withLock {
            try begin()
            do {
                try ensureAccountRow(accountID: accountID)
                try execute("""
                INSERT INTO graph_staged_attachments (
                    account_id, mailbox_key, attachment_id, draft_id, remote_attachment_id,
                    filename, mime_type, data, is_inline, content_id
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, mailbox_key, attachment_id) DO UPDATE SET
                    draft_id = excluded.draft_id,
                    remote_attachment_id = excluded.remote_attachment_id,
                    filename = excluded.filename,
                    mime_type = excluded.mime_type,
                    data = excluded.data,
                    is_inline = excluded.is_inline,
                    content_id = excluded.content_id;
                """, bindings: [
                    .text(accountID),
                    .text(mailboxKey),
                    .text(attachment.id),
                    .text(attachment.draftID),
                    .optionalText(attachment.remoteAttachmentID),
                    .text(cipher.sealString(attachment.filename)),
                    .text(attachment.mimeType),
                    .blob(cipher.seal(attachment.data)),
                    .int(attachment.isInline ? 1 : 0),
                    .optionalText(attachment.contentID)
                ])
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func stagedAttachment(
        id: String,
        accountID: String,
        mailboxKey: String
    ) async throws -> MicrosoftGraphStagedAttachment? {
        try validate(accountID)
        try validate(mailboxKey)
        try validate(id)
        return try lock.withLock {
            let statement = try prepare("""
            SELECT attachment_id, draft_id, remote_attachment_id, filename, mime_type, data, is_inline, content_id
            FROM graph_staged_attachments
            WHERE account_id = ? AND mailbox_key = ? AND attachment_id = ?;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            bind(id, to: statement, at: 3)
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return try decodeStagedAttachmentRow(statement)
        }
    }

    public func stagedAttachments(
        forDraftIDs draftIDs: Set<String>,
        accountID: String,
        mailboxKey: String
    ) async throws -> [MicrosoftGraphStagedAttachment] {
        try validate(accountID)
        try validate(mailboxKey)
        let sortedIDs = draftIDs.sorted()
        guard !sortedIDs.isEmpty else { return [] }
        for draftID in sortedIDs {
            try validate(draftID)
        }
        return try lock.withLock {
            let placeholders = Array(repeating: "?", count: sortedIDs.count).joined(separator: ", ")
            let statement = try prepare("""
            SELECT attachment_id, draft_id, remote_attachment_id, filename, mime_type, data, is_inline, content_id
            FROM graph_staged_attachments
            WHERE account_id = ? AND mailbox_key = ? AND draft_id IN (\(placeholders))
            ORDER BY rowid ASC;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            for (index, draftID) in sortedIDs.enumerated() {
                bind(draftID, to: statement, at: Int32(index + 3))
            }
            var result: [MicrosoftGraphStagedAttachment] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                try result.append(decodeStagedAttachmentRow(statement))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return result
        }
    }

    public func removeStagedAttachments(
        ids: [String],
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !ids.isEmpty else { return }
        try lock.withLock {
            try begin()
            do {
                for id in ids {
                    try validate(id)
                    try execute(
                        "DELETE FROM graph_staged_attachments WHERE account_id = ? AND mailbox_key = ? AND attachment_id = ?;",
                        bindings: [.text(accountID), .text(mailboxKey), .text(id)]
                    )
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func removeStagedAttachments(
        forDraftIDs draftIDs: Set<String>,
        accountID: String,
        mailboxKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        guard !draftIDs.isEmpty else { return }
        try lock.withLock {
            try begin()
            do {
                for draftID in draftIDs {
                    try validate(draftID)
                    try execute(
                        "DELETE FROM graph_staged_attachments WHERE account_id = ? AND mailbox_key = ? AND draft_id = ?;",
                        bindings: [.text(accountID), .text(mailboxKey), .text(draftID)]
                    )
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    private func decodeStagedAttachmentRow(
        _ statement: OpaquePointer
    ) throws -> MicrosoftGraphStagedAttachment {
        guard let id = string(statement, column: 0),
              let draftID = string(statement, column: 1),
              let rawFilename = string(statement, column: 3),
              let mimeType = string(statement, column: 4),
              let rawData = blob(statement, column: 5)
        else {
            throw MicrosoftGraphAccountStoreError.malformedStoredRecord
        }
        let filename = try cipher.openString(rawFilename)
        let data = try cipher.open(rawData)
        return MicrosoftGraphStagedAttachment(
            id: id,
            draftID: draftID,
            remoteAttachmentID: string(statement, column: 2),
            filename: filename,
            mimeType: mimeType,
            data: data,
            isInline: sqlite3_column_int64(statement, 6) != 0,
            contentID: string(statement, column: 7)
        )
    }

    public func upsertSharedMailbox(_ record: MicrosoftGraphSharedMailboxRecord, accountID: String) async throws {
        try validate(accountID)
        try validate(record.email)
        let mailboxKey = MicrosoftGraphMailboxScope.shared(email: record.email).mailboxKey
        try lock.withLock {
            try begin()
            do {
                try ensureAccountRow(accountID: accountID)
                try execute("""
                INSERT INTO graph_shared_mailboxes (account_id, mailbox_key, email, display_name, added_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(account_id, mailbox_key) DO UPDATE SET
                    email = excluded.email,
                    display_name = excluded.display_name;
                """, bindings: [
                    .text(accountID),
                    .text(mailboxKey),
                    .text(record.email),
                    .text(record.displayName),
                    .double(record.addedAt.timeIntervalSince1970)
                ])
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func removeSharedMailbox(email: String, accountID: String) async throws {
        try validate(accountID)
        let mailboxKey = MicrosoftGraphMailboxScope.shared(email: email).mailboxKey
        try lock.withLock {
            try begin()
            do {
                let tables = [
                    "graph_staged_attachments",
                    "graph_staged_drafts",
                    "graph_attachments",
                    "graph_raw_sources",
                    "graph_bodies",
                    "graph_messages",
                    "graph_folders",
                    "graph_delta_links",
                    "graph_categories",
                    "graph_shared_mailboxes"
                ]
                for table in tables {
                    try execute(
                        "DELETE FROM \(table) WHERE account_id = ? AND mailbox_key = ?;",
                        bindings: [.text(accountID), .text(mailboxKey)]
                    )
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func removeAccount(accountID: String) async throws {
        try validate(accountID)
        try lock.withLock {
            try begin()
            do {
                let tables = [
                    "graph_staged_attachments",
                    "graph_staged_drafts",
                    "graph_attachments",
                    "graph_raw_sources",
                    "graph_bodies",
                    "graph_messages",
                    "graph_folders",
                    "graph_delta_links",
                    "graph_categories",
                    "graph_shared_mailboxes",
                    "graph_accounts"
                ]
                for table in tables {
                    try execute(
                        "DELETE FROM \(table) WHERE account_id = ?;",
                        bindings: [.text(accountID)]
                    )
                }
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    // MARK: Schema & migration

    private func configureAndMigrate(onKeyRecovery: ([LocalStoreRecoveryLoss]) -> Void) throws {
        try execute("PRAGMA foreign_keys = ON;")
        if !isInMemory {
            try executeScript("PRAGMA journal_mode = WAL;")
        }
        guard let database else { throw MicrosoftGraphAccountStoreError.migrationFailed }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
            throw MicrosoftGraphAccountStoreError.migrationFailed
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw MicrosoftGraphAccountStoreError.migrationFailed
        }
        let version = Int(sqlite3_column_int64(statement, 0))
        sqlite3_finalize(statement)
        statement = nil

        if version > Self.currentSchemaVersion {
            throw MicrosoftGraphAccountStoreError.unsupportedFutureSchemaVersion(
                found: version,
                supported: Self.currentSchemaVersion
            )
        }
        guard version < Self.currentSchemaVersion else {
            if !isInMemory { recoverFromReplacedKey(database: database, onKeyRecovery: onKeyRecovery) }
            // Added without a new schema version, so an older Brev build can still open the cache. Search works
            // without the index, only slower, so a full disk must not keep the cache from opening.
            try? executeScript(Self.dateIndexSQL)
            return
        }

        try begin()
        do {
            try executeScript(Self.schemaSQL)
            try executeScript(Self.dateIndexSQL)
            try executeScript("PRAGMA user_version = \(Self.currentSchemaVersion);")
            try commit()
        } catch {
            try? rollback()
            throw error
        }
    }

    /// Drops cached mail and unreadable compose state when their encryption key is gone.
    /// Accounts, folders, categories and added shared mailboxes are not encrypted and stay.
    private func recoverFromReplacedKey(
        database: OpaquePointer,
        onKeyRecovery: ([LocalStoreRecoveryLoss]) -> Void
    ) {
        let recovery = LocalStoreKeyRecovery(database: database, cipher: cipher)
        var losses: [LocalStoreRecoveryLoss] = []
        let recovered = recovery.recoverIfKeyWasReplaced(
            mayContainEncryptedRows: true,
            columns: [
                .init("graph_messages", "header_json"),
                .init("graph_staged_drafts", "draft_json"),
                .init("graph_staged_attachments", "filename"),
                .init("graph_bodies", "body_json"),
                .init("graph_raw_sources", "raw_data"),
                .init("graph_staged_attachments", "data"),
                .init("graph_attachments", "data")
            ]
        ) {
            // A failed save leaves a draft that exists only here, with its local ID in place of the remote one.
            let drafts = try recovery.deleteUnreadableRows(
                table: "graph_staged_drafts", encryptedColumns: ["draft_json"],
                returning: ["account_id", "local_id", "remote_id", "mailbox_key"]
            )
            let attachments = try recovery.deleteUnreadableRows(
                table: "graph_staged_attachments", encryptedColumns: ["filename", "data"],
                returning: ["account_id", "draft_id", "remote_attachment_id"]
            )
            losses = try recoveryLosses(drafts: drafts, unsentAttachments: attachments.filter { $0[2] == nil })
            // The folder link stays with its folders. A message link would skip the discarded mail.
            try executeScript("""
            DELETE FROM graph_messages;
            DELETE FROM graph_bodies;
            DELETE FROM graph_raw_sources;
            DELETE FROM graph_attachments;
            DELETE FROM graph_delta_links WHERE scope_key != '\(Self.folderDeltaScopeKey)';
            """)
        }
        if recovered { onKeyRecovery(losses) }
    }

    /// Counts each lost draft once per account, also when both its text and its attachments are gone.
    private func recoveryLosses(
        drafts: [[String?]],
        unsentAttachments: [[String?]]
    ) throws -> [LocalStoreRecoveryLoss] {
        var localDrafts: [String: Set<String?>] = [:]
        var savedDrafts: [String: Set<String?>] = [:]
        for row in drafts {
            guard let accountID = row[0], let remoteID = row[2] else { continue }
            if row[1] == remoteID {
                localDrafts[accountID, default: []].insert(row[1])
            } else if try isMessageCached(remoteID, accountID: accountID, mailboxKey: row[3] ?? "") {
                // The stored text of a draft that was sent or deleted elsewhere is no loss.
                savedDrafts[accountID, default: []].insert(row[1])
            }
        }
        for row in unsentAttachments {
            localDrafts[row[0] ?? "", default: []].insert(row[1])
        }
        return Set(localDrafts.keys).union(savedDrafts.keys).sorted().map { accountID in
            let prefix = "\(BrevAccount.microsoftGraphBackendIdentifier):"
            let local = localDrafts[accountID] ?? []
            return LocalStoreRecoveryLoss(
                accountName: accountID.hasPrefix(prefix) ? String(accountID.dropFirst(prefix.count)) : accountID,
                localDrafts: local.count,
                savedDrafts: savedDrafts[accountID]?.subtracting(local).count ?? 0
            )
        }
    }

    private func isMessageCached(_ messageID: String, accountID: String, mailboxKey: String) throws -> Bool {
        let statement = try prepare(
            "SELECT 1 FROM graph_messages WHERE account_id = ? AND mailbox_key = ? AND message_id = ?;"
        )
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        bind(mailboxKey, to: statement, at: 2)
        bind(messageID, to: statement, at: 3)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    /// Lets a search across folders read the newest headers first without sorting the whole mailbox.
    private static let dateIndexSQL = """
    CREATE INDEX IF NOT EXISTS idx_graph_messages_date
        ON graph_messages (account_id, mailbox_key, received_at DESC, message_id ASC);
    """

    private static let schemaSQL = """
    CREATE TABLE IF NOT EXISTS graph_accounts (
        account_id TEXT PRIMARY KEY NOT NULL,
        created_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS graph_shared_mailboxes (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        email TEXT NOT NULL,
        display_name TEXT NOT NULL,
        added_at REAL NOT NULL,
        PRIMARY KEY (account_id, mailbox_key),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS graph_folders (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        folder_id TEXT NOT NULL,
        name TEXT NOT NULL,
        role TEXT NOT NULL,
        parent_id TEXT,
        unread_count INTEGER NOT NULL DEFAULT 0,
        total_count INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account_id, mailbox_key, folder_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS graph_messages (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        message_id TEXT NOT NULL,
        folder_id TEXT NOT NULL,
        conversation_id TEXT NOT NULL,
        received_at REAL NOT NULL,
        is_read INTEGER NOT NULL DEFAULT 0,
        is_flagged INTEGER NOT NULL DEFAULT 0,
        has_attachments INTEGER NOT NULL DEFAULT 0,
        header_json BLOB NOT NULL,
        PRIMARY KEY (account_id, mailbox_key, message_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE INDEX IF NOT EXISTS idx_graph_messages_folder_bounded
        ON graph_messages (account_id, mailbox_key, folder_id, received_at DESC, message_id ASC);

    CREATE INDEX IF NOT EXISTS idx_graph_messages_conversation
        ON graph_messages (account_id, mailbox_key, conversation_id, received_at ASC, message_id ASC);

    CREATE TABLE IF NOT EXISTS graph_bodies (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        message_id TEXT NOT NULL,
        body_json BLOB NOT NULL,
        PRIMARY KEY (account_id, mailbox_key, message_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS graph_raw_sources (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        message_id TEXT NOT NULL,
        raw_data BLOB NOT NULL,
        PRIMARY KEY (account_id, mailbox_key, message_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS graph_attachments (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        attachment_id TEXT NOT NULL,
        data BLOB NOT NULL,
        PRIMARY KEY (account_id, mailbox_key, attachment_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS graph_delta_links (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        scope_key TEXT NOT NULL,
        delta_link TEXT NOT NULL,
        updated_at REAL NOT NULL,
        PRIMARY KEY (account_id, mailbox_key, scope_key),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS graph_categories (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        category_id TEXT NOT NULL,
        display_name TEXT NOT NULL,
        color_preset TEXT,
        PRIMARY KEY (account_id, mailbox_key, category_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS graph_staged_drafts (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        remote_id TEXT NOT NULL,
        local_id TEXT NOT NULL,
        draft_json BLOB NOT NULL,
        PRIMARY KEY (account_id, mailbox_key, remote_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE INDEX IF NOT EXISTS idx_graph_staged_drafts_local
        ON graph_staged_drafts (account_id, mailbox_key, local_id);

    CREATE TABLE IF NOT EXISTS graph_staged_attachments (
        account_id TEXT NOT NULL,
        mailbox_key TEXT NOT NULL,
        attachment_id TEXT NOT NULL,
        draft_id TEXT NOT NULL,
        remote_attachment_id TEXT,
        filename TEXT NOT NULL,
        mime_type TEXT NOT NULL,
        data BLOB NOT NULL,
        is_inline INTEGER NOT NULL DEFAULT 0,
        content_id TEXT,
        PRIMARY KEY (account_id, mailbox_key, attachment_id),
        FOREIGN KEY (account_id) REFERENCES graph_accounts(account_id) ON DELETE CASCADE
    );

    CREATE INDEX IF NOT EXISTS idx_graph_staged_attachments_draft
        ON graph_staged_attachments (account_id, mailbox_key, draft_id);
    """

    // MARK: Private SQL helpers

    private enum SQLiteBinding {
        case text(String)
        case optionalText(String?)
        case int(Int)
        case double(Double)
        case blob(Data)
    }

    private static func messageDeltaScopeKey(_ folderID: String) -> String {
        "folder:\(folderID)"
    }

    // `graph_delta_links` holds one sync value per scope key. Folder IDs and unfinished full syncs share it so
    // an older Brev build can still open the cache, which a schema version bump would prevent.
    private static func unlistedMessagesScopeKey(_ folderID: String) -> String {
        "unlisted:\(folderID)"
    }

    private static func wellKnownFolderScopeKey(_ name: String) -> String {
        "wellknown:\(name)"
    }

    private func explainPlan(_ sql: String) throws -> [String] {
        try lock.withLock {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            var details: [String] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                if let detail = string(statement, column: 3) {
                    details.append(detail)
                }
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return details
        }
    }

    private func ensureAccountRow(accountID: String) throws {
        try execute("""
        INSERT OR IGNORE INTO graph_accounts (account_id, created_at)
        VALUES (?, ?);
        """, bindings: [.text(accountID), .double(Date().timeIntervalSince1970)])
    }

    private func upsertFolderRow(_ folder: Folder, accountID: String, mailboxKey: String) throws {
        try validate(folder.id)
        try execute("""
        INSERT INTO graph_folders (account_id, mailbox_key, folder_id, name, role, parent_id, unread_count, total_count)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id, mailbox_key, folder_id) DO UPDATE SET
            name = excluded.name,
            role = excluded.role,
            parent_id = excluded.parent_id,
            unread_count = excluded.unread_count,
            total_count = excluded.total_count;
        """, bindings: [
            .text(accountID),
            .text(mailboxKey),
            .text(folder.id),
            .text(folder.name),
            .text(folder.role.rawValue),
            .optionalText(folder.parentID),
            .int(folder.unreadCount),
            .int(folder.totalCount)
        ])
    }

    private func upsertMessageRow(
        _ header: MessageHeader,
        accountID: String,
        mailboxKey: String,
        encoder: JSONEncoder
    ) throws {
        try validate(header.id)
        try validate(header.folderID)
        let data = try cipher.seal(encoder.encode(header))
        let conversationID = header.threadID.isEmpty ? header.id : header.threadID
        try execute("""
        INSERT INTO graph_messages (
            account_id, mailbox_key, message_id, folder_id, conversation_id,
            received_at, is_read, is_flagged, has_attachments, header_json
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id, mailbox_key, message_id) DO UPDATE SET
            folder_id = excluded.folder_id,
            conversation_id = excluded.conversation_id,
            received_at = excluded.received_at,
            is_read = excluded.is_read,
            is_flagged = excluded.is_flagged,
            has_attachments = excluded.has_attachments,
            header_json = excluded.header_json;
        """, bindings: [
            .text(accountID),
            .text(mailboxKey),
            .text(header.id),
            .text(header.folderID),
            .text(conversationID),
            .double(header.date.timeIntervalSince1970),
            .int(header.isRead ? 1 : 0),
            .int(header.isFlagged ? 1 : 0),
            .int(header.hasAttachments ? 1 : 0),
            .blob(data)
        ])
    }

    /// Reads a header on the write connection, inside the transaction that is about to change it.
    private func readMessageRow(
        accountID: String,
        mailboxKey: String,
        messageID: String
    ) throws -> MessageHeader? {
        try readMessageBlob(accountID: accountID, mailboxKey: mailboxKey, messageID: messageID)
            .map { try decodeHeaderBlobs([$0]) }?.first
    }

    private func readMessageBlob(
        accountID: String,
        mailboxKey: String,
        messageID: String,
        on connection: OpaquePointer? = nil
    ) throws -> Data? {
        let statement = try prepare("""
        SELECT header_json FROM graph_messages
        WHERE account_id = ? AND mailbox_key = ? AND message_id = ?;
        """, on: connection)
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        bind(mailboxKey, to: statement, at: 2)
        bind(messageID, to: statement, at: 3)
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW, let stored = blob(statement, column: 0) else {
            throw MicrosoftGraphAccountStoreError.malformedStoredRecord
        }
        return stored
    }

    private func deleteMessageArtifacts(
        accountID: String,
        mailboxKey: String,
        messageID: String
    ) throws {
        try execute(
            "DELETE FROM graph_bodies WHERE account_id = ? AND mailbox_key = ? AND message_id = ?;",
            bindings: [.text(accountID), .text(mailboxKey), .text(messageID)]
        )
        try execute(
            "DELETE FROM graph_raw_sources WHERE account_id = ? AND mailbox_key = ? AND message_id = ?;",
            bindings: [.text(accountID), .text(mailboxKey), .text(messageID)]
        )
        try execute(
            "DELETE FROM graph_messages WHERE account_id = ? AND mailbox_key = ? AND message_id = ?;",
            bindings: [.text(accountID), .text(mailboxKey), .text(messageID)]
        )
    }

    private func upsertCategoryRow(
        _ category: MicrosoftGraphOutlookCategory,
        accountID: String,
        mailboxKey: String
    ) throws {
        try validate(category.id)
        try execute("""
        INSERT INTO graph_categories (account_id, mailbox_key, category_id, display_name, color_preset)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(account_id, mailbox_key, category_id) DO UPDATE SET
            display_name = excluded.display_name,
            color_preset = excluded.color_preset;
        """, bindings: [
            .text(accountID),
            .text(mailboxKey),
            .text(category.id),
            .text(category.displayName),
            .optionalText(category.color)
        ])
    }

    private func readDeltaLink(
        accountID: String,
        mailboxKey: String,
        scopeKey: String
    ) async throws -> String? {
        try validate(accountID)
        try validate(mailboxKey)
        return try lock.withLock {
            let statement = try prepare("""
            SELECT delta_link FROM graph_delta_links
            WHERE account_id = ? AND mailbox_key = ? AND scope_key = ?;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(mailboxKey, to: statement, at: 2)
            bind(scopeKey, to: statement, at: 3)
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW else { throw MicrosoftGraphAccountStoreError.databaseFailure }
            return string(statement, column: 0)
        }
    }

    private func writeDeltaLink(
        _ deltaLink: String?,
        accountID: String,
        mailboxKey: String,
        scopeKey: String
    ) async throws {
        try validate(accountID)
        try validate(mailboxKey)
        try lock.withLock {
            if let deltaLink, !deltaLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try ensureAccountRow(accountID: accountID)
                try execute("""
                INSERT INTO graph_delta_links (account_id, mailbox_key, scope_key, delta_link, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(account_id, mailbox_key, scope_key) DO UPDATE SET
                    delta_link = excluded.delta_link,
                    updated_at = excluded.updated_at;
                """, bindings: [
                    .text(accountID),
                    .text(mailboxKey),
                    .text(scopeKey),
                    .text(deltaLink),
                    .double(Date().timeIntervalSince1970)
                ])
            } else {
                try execute(
                    "DELETE FROM graph_delta_links WHERE account_id = ? AND mailbox_key = ? AND scope_key = ?;",
                    bindings: [.text(accountID), .text(mailboxKey), .text(scopeKey)]
                )
            }
        }
    }

    private func collectHeaderBlobs(from statement: OpaquePointer) throws -> [Data] {
        var blobs: [Data] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            guard let rawData = blob(statement, column: 0) else {
                throw MicrosoftGraphAccountStoreError.malformedStoredRecord
            }
            blobs.append(rawData)
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw MicrosoftGraphAccountStoreError.databaseFailure }
        return blobs
    }

    private func decodeHeaderBlobs(_ blobs: [Data]) throws -> [MessageHeader] {
        let decoder = JSONDecoder()
        var headers: [MessageHeader] = []
        headers.reserveCapacity(blobs.count)
        for stored in blobs {
            try headers.append(decodeHeader(stored, using: decoder))
        }
        return headers
    }

    private func decodeHeader(_ stored: Data, using decoder: JSONDecoder) throws -> MessageHeader {
        let data = try cipher.open(stored)
        guard let header = try? decoder.decode(MessageHeader.self, from: data) else {
            throw MicrosoftGraphAccountStoreError.malformedStoredRecord
        }
        return header
    }

    private func begin() throws {
        try execute("BEGIN IMMEDIATE TRANSACTION;")
    }

    private func commit() throws {
        try execute("COMMIT;")
    }

    private func rollback() throws {
        try execute("ROLLBACK;")
    }

    private func prepare(_ sql: String, on connection: OpaquePointer? = nil) throws -> OpaquePointer {
        guard let target = connection ?? database else { throw MicrosoftGraphAccountStoreError.databaseFailure }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(target, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw MicrosoftGraphAccountStoreError.databaseFailure
        }
        return statement
    }

    private func execute(_ sql: String, bindings: [SQLiteBinding] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindAll(bindings, to: statement)
        let status = sqlite3_step(statement)
        guard status == SQLITE_DONE || status == SQLITE_ROW else {
            throw MicrosoftGraphAccountStoreError.databaseFailure
        }
    }

    private func executeScript(_ sql: String) throws {
        guard let database else { throw MicrosoftGraphAccountStoreError.databaseFailure }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw MicrosoftGraphAccountStoreError.databaseFailure
        }
    }

    private func bindAll(_ bindings: [SQLiteBinding], to statement: OpaquePointer) {
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            switch binding {
            case .text(let value):
                bind(value, to: statement, at: index)
            case .optionalText(let value):
                if let value {
                    bind(value, to: statement, at: index)
                } else {
                    sqlite3_bind_null(statement, index)
                }
            case .int(let value):
                sqlite3_bind_int64(statement, index, Int64(value))
            case .double(let value):
                sqlite3_bind_double(statement, index, value)
            case .blob(let data):
                if data.isEmpty {
                    sqlite3_bind_blob(statement, index, nil, 0, Self.transient)
                } else {
                    _ = data.withUnsafeBytes { rawBuffer in
                        sqlite3_bind_blob(
                            statement,
                            index,
                            rawBuffer.baseAddress,
                            Int32(rawBuffer.count),
                            Self.transient
                        )
                    }
                }
            }
        }
    }

    private func bind(_ value: String, to statement: OpaquePointer, at index: Int32) {
        value.withCString { cString in
            _ = sqlite3_bind_text(statement, index, cString, -1, Self.transient)
        }
    }

    private func string(_ statement: OpaquePointer, column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, column)
        else {
            return nil
        }
        return String(cString: pointer)
    }

    private func blob(_ statement: OpaquePointer, column: Int32) -> Data? {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count >= 0 else { return nil }
        if count == 0 { return Data() }
        guard let pointer = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: pointer, count: count)
    }

    private func validate(_ identifier: String) throws {
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !identifier.contains("\0")
        else {
            throw MicrosoftGraphAccountStoreError.invalidIdentifier
        }
    }

    private func normalized(_ error: any Error) -> any Error {
        if error is LocalStoreCipherError {
            return error
        }
        if let storeError = error as? MicrosoftGraphAccountStoreError {
            return storeError
        }
        return MicrosoftGraphAccountStoreError.databaseFailure
    }
}
