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

// MARK: - Error

enum SyncStoreError: Error {
    case openFailed(String)
    case prepareFailed(String)
    case executeFailed(String)
    case encodingFailed(any Error)
    case invalidIMAPPage
    case imapGenerationMismatch
    /// The on-disk schema is newer than this build knows how to read
    /// (`PRAGMA user_version` exceeds `currentSchemaVersion`). Refuse to open
    /// rather than corrupt data written by a future version.
    case unknownSchemaVersion(found: Int, supported: Int)
}

/// Persisted IMAP paging metadata, separate from the generic sync scheduler state.
struct IMAPPageState: Equatable {
    let uidValidity: Int?
    let highestModSeq: UInt64?
    let nextPageToken: String?
}

// MARK: - SQLite sync store

/// Persistent SQLite-backed implementation of `SyncStoreProtocol` (ADR-0030).
///
/// Schema version 12. All writes use WAL journal mode for concurrent-read safety.
/// Persisted message headers, bodies, and legacy recovery payloads are encrypted
/// at rest with `LocalStoreCipher` (AES-256-GCM, `BRV1` envelope).
/// The NSLock serialises access from the BrevSyncEngine actor, which is the sole
/// owner of this store in production.
final class SQLiteSyncStore: SyncStoreProtocol, @unchecked Sendable {
    let currentSchemaVersion = 12

    private let lock = NSLock()
    private let readLock = NSLock()
    private let statsLock = NSLock()
    private let db: OpaquePointer?
    private var readDB: OpaquePointer?
    private let databaseURL: URL
    private let cipher: LocalStoreCipher
    /// Row counts per account, guarded by `readLock`, with the `data_version` they were read at.
    private var rowCountsByAccountID: [String: (dataVersion: Int, counts: LocalSearchIndexMetrics)] = [:]
    private var metricsCountPassStorage = 0
    private var conversationCandidateQueryCountStorage = 0
    private var threadingDecodedHeaderCountStorage = 0

    /// Number of times `metrics` has counted rows (testing hook).
    var metricsCountPasses: Int {
        statsLock.withLock { metricsCountPassStorage }
    }

    /// Number of SQLite conversation-candidate queries executed by this store (testing hook).
    var conversationCandidateQueryCount: Int {
        statsLock.withLock { conversationCandidateQueryCountStorage }
    }

    /// Number of `header_json` rows decoded by `threadingCandidates` (testing hook).
    var threadingDecodedHeaderCount: Int {
        statsLock.withLock { threadingDecodedHeaderCountStorage }
    }

    // Shared encoder/decoder. DateEncodingStrategy must match SQLite date_ts extraction.
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // MARK: Init / deinit

    init(databaseURL: URL, cipher: LocalStoreCipher = .defaultForDiskStore()) throws {
        self.databaseURL = databaseURL
        self.cipher = cipher
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var ptr: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &ptr, flags, nil) == SQLITE_OK else {
            let msg = ptr.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(ptr)
            throw SyncStoreError.openFailed(msg)
        }
        db = ptr
        // Retry instead of throwing SQLITE_BUSY when another connection (WAL
        // checkpoint or an App-Group extension) holds a write lock.
        sqlite3_busy_timeout(ptr, 3000)
        try applyPragmas()
        try migrateIfNeeded()

        if databaseURL.path != ":memory:" {
            var readPtr: OpaquePointer?
            let readFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
            if sqlite3_open_v2(databaseURL.path, &readPtr, readFlags, nil) == SQLITE_OK, let readPtr {
                sqlite3_busy_timeout(readPtr, 3000)
                readDB = readPtr
            } else {
                sqlite3_close(readPtr)
            }
        }
    }

    deinit {
        if let readDB {
            sqlite3_close(readDB)
        }
        sqlite3_close(db)
    }

    private func withReadConnection<T>(_ operation: (OpaquePointer?) throws -> T) rethrows -> T {
        if let readDB {
            return try readLock.withLock {
                try operation(readDB)
            }
        }
        return try lock.withLock {
            try operation(db)
        }
    }

    /// Isolates a multi-chunk search on its own short-lived read-only SQLite
    /// connection when backed by a file so an active `SQLITE_ROW` cursor never
    /// pins the shared `readDB` handle to a pre-write WAL snapshot across chunks.
    final class SearchReadSession {
        private var ownedConnection: OpaquePointer?
        private let store: SQLiteSyncStore

        init(store: SQLiteSyncStore) {
            self.store = store
            if store.databaseURL.path != ":memory:" {
                var ptr: OpaquePointer?
                let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
                if sqlite3_open_v2(store.databaseURL.path, &ptr, flags, nil) == SQLITE_OK, let ptr {
                    sqlite3_busy_timeout(ptr, 3000)
                    ownedConnection = ptr
                } else {
                    sqlite3_close(ptr)
                }
            }
        }

        deinit {
            close()
        }

        func close() {
            if let conn = ownedConnection {
                ownedConnection = nil
                sqlite3_close(conn)
            }
        }

        func withConnection<T>(_ operation: (OpaquePointer?) throws -> T) rethrows -> T {
            if let ownedConnection {
                return try operation(ownedConnection)
            }
            return try store.withReadConnection(operation)
        }
    }

    // MARK: Default URL

    static func defaultURL(accountID: String) -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return defaultURL(accountID: accountID, applicationSupportDirectory: appSupport)
    }

    static func defaultURL(
        accountID: String,
        applicationSupportDirectory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let directory = applicationSupportDirectory
            .appendingPathComponent("Brev", isDirectory: true)
            .appendingPathComponent("sync-cache", isDirectory: true)
        let encodedURL = directory.appendingPathComponent("\(hexKey(accountID)).sqlite")
        migrateLegacyDefaultFilesIfNeeded(
            accountID: accountID,
            directory: directory,
            encodedURL: encodedURL,
            fileManager: fileManager
        )
        return encodedURL
    }

    private static func migrateLegacyDefaultFilesIfNeeded(
        accountID: String,
        directory: URL,
        encodedURL: URL,
        fileManager: FileManager
    ) {
        let legacyURL = directory.appendingPathComponent("\(accountID).sqlite")
        guard legacyURL != encodedURL,
              fileManager.fileExists(atPath: legacyURL.path),
              !fileManager.fileExists(atPath: encodedURL.path)
        else { return }

        try? fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        for suffix in ["", "-wal", "-shm"] {
            let legacyFileURL = URL(fileURLWithPath: legacyURL.path + suffix)
            let encodedFileURL = URL(fileURLWithPath: encodedURL.path + suffix)
            guard fileManager.fileExists(atPath: legacyFileURL.path),
                  !fileManager.fileExists(atPath: encodedFileURL.path)
            else { continue }
            try? fileManager.moveItem(at: legacyFileURL, to: encodedFileURL)
        }
    }

    private static func hexKey(_ value: String) -> String {
        value.utf8.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: SyncStoreProtocol — accounts

    func ensureAccount(id: String) throws {
        try lock.withLock {
            var stmt: OpaquePointer?
            let sql = "INSERT OR IGNORE INTO accounts (id, created_at) VALUES (?, ?);"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SyncStoreError.prepareFailed("ensureAccount prepare failed")
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
            sqlite3_bind_int64(stmt, 2, Int64(Date().timeIntervalSince1970))
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SyncStoreError.executeFailed(errMsg())
            }
        }
    }

    func clearAccount(id: String) throws {
        try lock.withLock {
            try execSQL("BEGIN IMMEDIATE;")
            do {
                try deleteSearchRowsForAccount(accountID: id)
                try execStmt(
                    "DELETE FROM attachment_search WHERE account_id = ?;",
                    bindings: [.text(id)]
                )
                try execStmt(
                    "DELETE FROM message_bodies WHERE account_id = ?;",
                    bindings: [.text(id)]
                )
                try execStmt(
                    "DELETE FROM message_headers WHERE account_id = ?;",
                    bindings: [.text(id)]
                )
                try execStmt(
                    "DELETE FROM folder_sync_state WHERE account_id = ?;",
                    bindings: [.text(id)]
                )
                try execStmt(
                    "DELETE FROM accounts WHERE id = ?;",
                    bindings: [.text(id)]
                )
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    // MARK: SyncStoreProtocol — folder sync state

    func clearIMAPCache(accountID: String) throws {
        try lock.withLock {
            try inTransaction { try deleteIMAPCacheRows(accountID: accountID) }
        }
    }

    private func deleteIMAPCacheRows(accountID: String) throws {
        try deleteSearchRowsForAccount(accountID: accountID)
        for table in ["attachment_search", "message_bodies", "message_headers", "folder_sync_state"] {
            try execStmt("DELETE FROM \(table) WHERE account_id = ?;", bindings: [.text(accountID)])
        }
        try execStmt("""
            UPDATE imap_legacy_recovery SET header_json = NULL, uid_validity = NULL, header_confirmed = 0, source_confirmed = 0
            WHERE account_id = ?;
        """, bindings: [.text(accountID)])
    }

    /// Clears the rebuildable IMAP cache when its encryption key is gone. Payloads were first encrypted at version 12.
    private func recoverFromReplacedKey(schemaVersion: Int) {
        guard let db else { return }
        LocalStoreKeyRecovery(database: db, cipher: cipher).recoverIfKeyWasReplaced(
            mayContainEncryptedRows: schemaVersion >= 12,
            columns: [
                .init("message_headers", "header_json"),
                .init("imap_legacy_recovery", "header_json"),
                .init("message_bodies", "raw_source")
            ]
        ) {
            var accountIDs: [String] = []
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT id FROM accounts;", -1, &statement, nil) == SQLITE_OK else {
                throw SyncStoreError.prepareFailed(errMsg())
            }
            while sqlite3_step(statement) == SQLITE_ROW {
                if let id = sqlite3_column_text(statement, 0) { accountIDs.append(String(cString: id)) }
            }
            sqlite3_finalize(statement)
            try accountIDs.forEach(deleteIMAPCacheRows(accountID:))
        }
    }

    func syncState(accountID: String, folderID: String) -> FolderSyncState? {
        withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT uid_validity, highest_mod_seq, uid_next,
                       last_sync_date, sync_tier
                FROM folder_sync_state
                WHERE account_id = ? AND folder_id = ?
                LIMIT 1;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

            // `Int` is 64-bit on every supported platform (macOS 14 / iOS 17),
            // so the int64 round-trip for uid_validity / uid_next is lossless.
            let uidValidity = sqlite3_column_type(stmt, 0) != SQLITE_NULL
                ? Int(sqlite3_column_int64(stmt, 0)) : nil
            // highest_mod_seq is stored as a signed int64 via its bit pattern;
            // reinterpret it as UInt64 so the full 63-bit CONDSTORE range survives.
            let highestModSeq = sqlite3_column_type(stmt, 1) != SQLITE_NULL
                ? UInt64(bitPattern: sqlite3_column_int64(stmt, 1)) : nil
            let uidNext = sqlite3_column_type(stmt, 2) != SQLITE_NULL
                ? Int(sqlite3_column_int64(stmt, 2)) : nil
            let lastSyncTs = sqlite3_column_type(stmt, 3) != SQLITE_NULL
                ? TimeInterval(sqlite3_column_int64(stmt, 3)) : nil
            let syncTierRaw = Int(sqlite3_column_int64(stmt, 4))

            return FolderSyncState(
                folderID: folderID,
                accountID: accountID,
                uidValidity: uidValidity,
                highestModSeq: highestModSeq,
                uidNext: uidNext,
                lastSyncDate: lastSyncTs.map { Date(timeIntervalSince1970: $0) },
                syncTier: SyncTier(rawValue: syncTierRaw) ?? .condstore
            )
        }
    }

    func setSyncState(_ state: FolderSyncState) throws {
        try lock.withLock {
            var stmt: OpaquePointer?
            let sql = """
                INSERT INTO folder_sync_state
                    (account_id, folder_id, uid_validity, highest_mod_seq, uid_next,
                     last_sync_date, sync_tier)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, folder_id) DO UPDATE SET
                    uid_validity    = excluded.uid_validity,
                    highest_mod_seq = excluded.highest_mod_seq,
                    uid_next        = excluded.uid_next,
                    last_sync_date  = excluded.last_sync_date,
                    sync_tier       = excluded.sync_tier;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SyncStoreError.prepareFailed(errMsg())
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, state.accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, state.folderID, -1, Self.transient)
            bindNullableInt(stmt, 3, state.uidValidity)
            bindNullableModSeq(stmt, 4, state.highestModSeq)
            bindNullableInt(stmt, 5, state.uidNext)
            if let d = state.lastSyncDate {
                sqlite3_bind_int64(stmt, 6, Int64(d.timeIntervalSince1970))
            } else {
                sqlite3_bind_null(stmt, 6)
            }
            sqlite3_bind_int64(stmt, 7, Int64(state.syncTier.rawValue))

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SyncStoreError.executeFailed(errMsg())
            }
        }
    }

    func deleteSyncState(accountID: String, folderID: String) throws {
        try lock.withLock {
            try execStmt(
                "DELETE FROM folder_sync_state WHERE account_id = ? AND folder_id = ?;",
                bindings: [.text(accountID), .text(folderID)]
            )
        }
    }

    struct ThreadingCandidate: Sendable {
        let folderID: Folder.ID
        let uid: Int
        let folderGeneration: UInt64?
        let header: MessageHeader?
        let linkIdentifiers: [String]
    }

    func conversationCandidates(identifier: String, source: MailSourceID, limit: Int) throws -> [ConversationMember] {
        try conversationCandidates(identifiers: [identifier], source: source, limit: limit)
    }

    static func conversationCandidatesSQL(identifierCount: Int) -> String {
        let placeholders = Array(repeating: "?", count: identifierCount).joined(separator: ",")
        return """
        SELECT h.header_json, s.uid_validity FROM conversation_links c INDEXED BY idx_conversation_identifier
        JOIN message_headers h USING (account_id, folder_id, uid)
        LEFT JOIN folder_sync_state s ON s.account_id = h.account_id AND s.folder_id = h.folder_id
        WHERE c.account_id = ? AND c.identifier IN (\(placeholders))
        GROUP BY c.folder_id, c.uid
        ORDER BY c.folder_id, c.uid LIMIT ?;
        """
    }

    static func threadingCandidatesSQL(identifierCount: Int, excludedUIDCount: Int) -> String {
        let placeholders = (2 ..< identifierCount + 2).map { "?\($0)" }.joined(separator: ",")
        let limitIndex = identifierCount + 2
        let targetFolderIndex = identifierCount + 3
        let excludedClause: String
        if excludedUIDCount > 0 {
            let excludedStart = targetFolderIndex + 1
            let excludedPlaceholders = (excludedStart ..< excludedStart + excludedUIDCount)
                .map { "?\($0)" }
                .joined(separator: ",")
            excludedClause = " AND m.uid NOT IN (\(excludedPlaceholders))"
        } else {
            excludedClause = ""
        }
        return """
        WITH matched AS (
            SELECT DISTINCT c.folder_id, c.uid
            FROM conversation_links c INDEXED BY idx_conversation_identifier
            WHERE c.account_id = ?1 AND c.identifier IN (\(placeholders))
            ORDER BY c.folder_id, c.uid
            LIMIT ?\(limitIndex)
        )
        SELECT
            m.folder_id,
            m.uid,
            CASE WHEN m.folder_id = ?\(targetFolderIndex)\(excludedClause) THEN h.header_json ELSE NULL END,
            s.uid_validity,
            (
                SELECT group_concat(l.identifier, char(31))
                FROM conversation_links l
                WHERE l.account_id = ?1 AND l.folder_id = m.folder_id AND l.uid = m.uid
            )
        FROM matched m
        JOIN message_headers h
            ON h.account_id = ?1 AND h.folder_id = m.folder_id AND h.uid = m.uid
        LEFT JOIN folder_sync_state s
            ON s.account_id = ?1 AND s.folder_id = m.folder_id
        ORDER BY m.folder_id, m.uid;
        """
    }

    func conversationCandidates(identifiers: [String], source: MailSourceID, limit: Int) throws -> [ConversationMember] {
        guard limit > 0, !identifiers.isEmpty else { return [] }
        statsLock.withLock { conversationCandidateQueryCountStorage += 1 }
        let rawRows: [(data: Data, generation: UInt64?)] = try withReadConnection { connection in
            var statement: OpaquePointer?
            let sql = Self.conversationCandidatesSQL(identifierCount: identifiers.count)
            guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.prepareFailed(message)
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, source.accountID, -1, Self.transient)
            for (offset, identifier) in identifiers.enumerated() {
                sqlite3_bind_text(statement, Int32(offset + 2), identifier, -1, Self.transient)
            }
            sqlite3_bind_int64(statement, Int32(identifiers.count + 2), Int64(limit))
            var rows: [(data: Data, generation: UInt64?)] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(statement, 0) else { throw ConversationLookupError.invalidMetadata }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
                let generation = sqlite3_column_type(statement, 1) == SQLITE_NULL
                    ? nil
                    : UInt64(exactly: sqlite3_column_int64(statement, 1))
                rows.append((data, generation))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.executeFailed(message)
            }
            return rows
        }
        var result: [ConversationMember] = []
        result.reserveCapacity(rawRows.count)
        for row in rawRows {
            let header = try decodeStoredHeader(row.data)
            result.append(ConversationMember(
                sourceID: source,
                header: header,
                folderGeneration: row.generation,
                references: header.references
            ))
        }
        return result
    }

    /// Walks reply links for `imapThreadingHeaders` while decoding `header_json`
    /// only for rows belonging to `targetFolderID` whose UID is not already held
    /// in memory by the caller (`excludedTargetUIDs`). Other folders contribute
    /// only their indexed `conversation_links` identifiers to preserve
    /// cross-folder bridges without paying decryption/JSON-decode cost on discarded rows.
    func threadingCandidates(
        identifiers: [String],
        targetFolderID: String,
        excludedTargetUIDs: Set<Int> = [],
        source: MailSourceID,
        limit: Int
    ) throws -> [ThreadingCandidate] {
        guard limit > 0, !identifiers.isEmpty else { return [] }
        statsLock.withLock { conversationCandidateQueryCountStorage += 1 }
        struct RawThreadingCandidate {
            let folderID: Folder.ID
            let uid: Int
            let headerData: Data?
            let generation: UInt64?
            let linkIdentifiers: [String]
        }
        let sqlExcludedUIDs = excludedTargetUIDs.count <= 400 ? excludedTargetUIDs.sorted() : []
        let rawRows: [RawThreadingCandidate] = try withReadConnection { connection in
            var statement: OpaquePointer?
            let sql = Self.threadingCandidatesSQL(
                identifierCount: identifiers.count,
                excludedUIDCount: sqlExcludedUIDs.count
            )
            guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.prepareFailed(message)
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, source.accountID, -1, Self.transient)
            for (offset, identifier) in identifiers.enumerated() {
                sqlite3_bind_text(statement, Int32(offset + 2), identifier, -1, Self.transient)
            }
            sqlite3_bind_int64(statement, Int32(identifiers.count + 2), Int64(limit))
            sqlite3_bind_text(statement, Int32(identifiers.count + 3), targetFolderID, -1, Self.transient)
            let excludedStart = identifiers.count + 4
            for (offset, uid) in sqlExcludedUIDs.enumerated() {
                sqlite3_bind_int64(statement, Int32(excludedStart + offset), Int64(uid))
            }

            var rows: [RawThreadingCandidate] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                guard let folderPtr = sqlite3_column_text(statement, 0) else {
                    throw ConversationLookupError.invalidMetadata
                }
                let folderID = String(cString: folderPtr)
                let uid = Int(sqlite3_column_int64(statement, 1))
                let skipDecode = folderID == targetFolderID && excludedTargetUIDs.contains(uid)
                let headerData: Data?
                if !skipDecode, sqlite3_column_type(statement, 2) != SQLITE_NULL {
                    guard let bytes = sqlite3_column_blob(statement, 2) else {
                        throw ConversationLookupError.invalidMetadata
                    }
                    headerData = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
                } else {
                    headerData = nil
                }
                let generation = sqlite3_column_type(statement, 3) == SQLITE_NULL
                    ? nil
                    : UInt64(exactly: sqlite3_column_int64(statement, 3))
                let linkIdentifiers: [String]
                if let linksPtr = sqlite3_column_text(statement, 4) {
                    linkIdentifiers = String(cString: linksPtr)
                        .split(separator: "\u{1F}", omittingEmptySubsequences: true)
                        .map(String.init)
                } else {
                    linkIdentifiers = []
                }
                rows.append(RawThreadingCandidate(
                    folderID: folderID,
                    uid: uid,
                    headerData: headerData,
                    generation: generation,
                    linkIdentifiers: linkIdentifiers
                ))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.executeFailed(message)
            }
            return rows
        }

        var decodedCount = 0
        var result: [ThreadingCandidate] = []
        result.reserveCapacity(rawRows.count)
        for row in rawRows {
            let header: MessageHeader?
            if let data = row.headerData {
                header = try decodeStoredHeader(data)
                decodedCount += 1
            } else {
                header = nil
            }
            result.append(ThreadingCandidate(
                folderID: row.folderID,
                uid: row.uid,
                folderGeneration: row.generation,
                header: header,
                linkIdentifiers: row.linkIdentifiers
            ))
        }
        if decodedCount > 0 {
            statsLock.withLock { threadingDecodedHeaderCountStorage += decodedCount }
        }
        return result
    }

    private func createConversationSchema() throws {
        try execSQL("""
        CREATE TABLE IF NOT EXISTS conversation_links (
            account_id TEXT NOT NULL, folder_id TEXT NOT NULL, uid INTEGER NOT NULL, identifier TEXT NOT NULL,
            PRIMARY KEY(account_id, folder_id, uid, identifier),
            FOREIGN KEY(account_id, folder_id, uid) REFERENCES message_headers(account_id, folder_id, uid) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_conversation_identifier
            ON conversation_links(account_id, identifier, folder_id, uid);
        """)
    }

    private func prepareConversationStatements() throws -> (delete: OpaquePointer?, insert: OpaquePointer?) {
        var delete: OpaquePointer?
        var insert: OpaquePointer?
        guard sqlite3_prepare_v2(db,
                                 "DELETE FROM conversation_links WHERE account_id = ? AND folder_id = ? AND uid = ?;",
                                 -1, &delete, nil) == SQLITE_OK else { throw SyncStoreError.prepareFailed(errMsg()) }
        guard sqlite3_prepare_v2(db, "INSERT INTO conversation_links VALUES (?, ?, ?, ?);", -1, &insert, nil) == SQLITE_OK else {
            sqlite3_finalize(delete)
            throw SyncStoreError.prepareFailed(errMsg())
        }
        return (delete, insert)
    }

    private func upsertConversationLinks(_ header: MessageHeader, accountID: String,
                                         statements: (delete: OpaquePointer?, insert: OpaquePointer?)) throws {
        sqlite3_bind_text(statements.delete, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(statements.delete, 2, header.folderID, -1, Self.transient)
        sqlite3_bind_int64(statements.delete, 3, Int64(Self.uid(from: header.id)))
        let deleted = sqlite3_step(statements.delete)
        sqlite3_reset(statements.delete)
        sqlite3_clear_bindings(statements.delete)
        guard deleted == SQLITE_DONE else { throw SyncStoreError.executeFailed(errMsg()) }
        // Malformed linkage must not prevent ordinary mail from being cached.
        // Each References element is validated independently inside the helper
        // so one bad token cannot poison the message's remaining verified links.
        guard let linkIdentifiers = ConversationMembershipResolver
            .cachedLinkIdentifiers(for: header) else { return }
        for identifier in Set(linkIdentifiers) {
            sqlite3_bind_text(statements.insert, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(statements.insert, 2, header.folderID, -1, Self.transient)
            sqlite3_bind_int64(statements.insert, 3, Int64(Self.uid(from: header.id)))
            sqlite3_bind_text(statements.insert, 4, identifier, -1, Self.transient)
            guard sqlite3_step(statements.insert) == SQLITE_DONE else { throw SyncStoreError.executeFailed(errMsg()) }
            sqlite3_reset(statements.insert)
            sqlite3_clear_bindings(statements.insert)
        }
    }

    private func rebuildConversationLinks() throws {
        let links = try prepareConversationStatements()
        defer { sqlite3_finalize(links.delete); sqlite3_finalize(links.insert) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT account_id, header_json FROM message_headers;", -1, &statement, nil) == SQLITE_OK
        else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(statement) }
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            guard let account = sqlite3_column_text(statement, 0), let bytes = sqlite3_column_blob(statement, 1) else {
                throw ConversationLookupError.invalidMetadata
            }
            let header = try decodeStoredHeader(
                Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
            )
            try upsertConversationLinks(header, accountID: String(cString: account), statements: links)
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw SyncStoreError.executeFailed(errMsg()) }
    }

    // MARK: SyncStoreProtocol — message headers

    func headers(
        accountID: String,
        folderID: String,
        limit: Int,
        offset: Int
    ) -> [MessageHeader] {
        let blobs: [Data] = withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT header_json FROM message_headers
                WHERE account_id = ? AND folder_id = ?
                ORDER BY date_ts DESC, uid DESC
                LIMIT ? OFFSET ?;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
            sqlite3_bind_int64(stmt, 3, Int64(limit))
            sqlite3_bind_int64(stmt, 4, Int64(offset))

            var rawRows: [Data] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(stmt, 0) else { continue }
                rawRows.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
            }
            return rawRows
        }
        return blobs.compactMap { try? decodeStoredHeader($0) }
    }

    func upsertHeaders(_ headers: [MessageHeader], accountID: String) throws {
        try upsertHeaders(headers, accountID: accountID, imapPage: nil)
    }

    /// Writes one page and its membership atomically without changing other visited windows.
    func storeIMAPPage(_ page: IMAPHeaderPageWrite, accountID: String) throws {
        try storeIMAPPage(page.headers, accountID: accountID, folderID: page.folderID,
                          pageKey: page.pageToken ?? "first", uidValidity: page.uidValidity,
                          highestModSeq: page.highestModSeq, nextPageToken: page.nextPageToken)
    }

    /// Writes one page and its membership atomically without changing other visited windows.
    func storeIMAPPage(
        _ headers: [MessageHeader], accountID: String, folderID: String, pageKey: String,
        uidValidity: Int?, highestModSeq: UInt64?, nextPageToken: String?
    ) throws {
        guard !pageKey.isEmpty,
              headers.allSatisfy({ $0.folderID == folderID && Self.uid(from: $0.id) > 0 }) else {
            throw SyncStoreError.invalidIMAPPage
        }
        let page = IMAPPageWrite(folderID: folderID, pageKey: pageKey,
                                 state: IMAPPageState(uidValidity: uidValidity, highestModSeq: highestModSeq,
                                                      nextPageToken: nextPageToken))
        try upsertHeaders(headers, accountID: accountID, imapPage: page)
    }

    private struct IMAPPageWrite {
        let folderID: String
        let pageKey: String
        let state: IMAPPageState
    }

    private struct IMAPSnapshotWrite {
        let snapshot: IMAPMailboxHeaderCacheSnapshot
        let folderID: String
    }

    private func upsertHeaders(_ headers: [MessageHeader], accountID: String, imapPage: IMAPPageWrite?,
                               imapSnapshot: IMAPSnapshotWrite? = nil) throws {
        guard !headers.isEmpty || imapPage != nil || imapSnapshot != nil else { return }
        try lock.withLock {
            let links = try prepareConversationStatements()
            defer { sqlite3_finalize(links.delete); sqlite3_finalize(links.insert) }
            let searchRow = try prepareSearchRowStatements()
            defer { searchRow.finalize() }
            let recoveryStmt = try prepareRecoveryStateStatement()
            defer { sqlite3_finalize(recoveryStmt) }
            let storedHeaderStmt = try prepareStoredHeaderRowStatement()
            defer { sqlite3_finalize(storedHeaderStmt) }
            let bodyStmt = try prepareBodyForSearchStatement()
            defer { sqlite3_finalize(bodyStmt) }
            let sql = """
                INSERT INTO message_headers
                    (account_id, folder_id, uid, message_id, date_ts, has_attachments, header_json)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, folder_id, uid) DO UPDATE SET
                    message_id      = excluded.message_id,
                    date_ts         = excluded.date_ts,
                    has_attachments = excluded.has_attachments,
                    header_json     = excluded.header_json
                WHERE is_dirty = 0;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SyncStoreError.prepareFailed(errMsg())
            }
            defer { sqlite3_finalize(stmt) }

            // Wrap the batch in one transaction so a crash mid-loop cannot leave a
            // partially-written index; roll back on any error before rethrowing.
            try execSQL("BEGIN IMMEDIATE;")
            do {
                if let imapPage {
                    try writeIMAPPageState(imapPage, accountID: accountID)
                }
                if let imapSnapshot {
                    let snapshot = imapSnapshot.snapshot
                    let previous = try readIMAPPageState(accountID: accountID, folderID: imapSnapshot.folderID)
                    if let old = previous?.uidValidity, let new = snapshot.uidValidity, old != new {
                        throw SyncStoreError.imapGenerationMismatch
                    }
                    try writeIMAPPageState(IMAPPageWrite(folderID: imapSnapshot.folderID, pageKey: "first",
                                                         state: IMAPPageState(uidValidity: snapshot.uidValidity,
                                                                              highestModSeq: snapshot.highestModSeq,
                                                                              nextPageToken: snapshot.nextPageToken)),
                                           accountID: accountID)
                }
                for header in headers {
                    let recovery = try recoveryState(
                        accountID: accountID,
                        messageID: header.id,
                        statement: recoveryStmt
                    )
                    if imapPage == nil, recovery?.headerConfirmed == false {
                        continue
                    }
                    let uid = Self.uid(from: header.id)
                    let previous = storedHeaderRow(
                        accountID: accountID,
                        folderID: header.folderID,
                        uid: uid,
                        statement: storedHeaderStmt
                    )
                    if previous?.isDirty == true {
                        continue
                    }
                    var header = header
                    let storedHeader: MessageHeader?
                    if let previousHeaderBytes = previous?.headerJSON {
                        let plaintext = try openBlob(previousHeaderBytes)
                        storedHeader = try? Self.decoder.decode(MessageHeader.self, from: plaintext)
                    } else {
                        storedHeader = nil
                    }
                    // A refresh written without the References attribute (a
                    // flag-only update or a server that ignored the section)
                    // must not regress known links back to unknown.
                    if header.references == nil, let storedHeader {
                        header.references = storedHeader.references
                    }
                    if header.internalDate == nil, let storedHeader {
                        header.internalDate = storedHeader.internalDate
                    }
                    let previousMessageID = previous?.messageID
                    let needsRecoveryConfirmation = imapPage != nil && recovery != nil && recovery?.headerConfirmed == false
                    var precomputedRowID: Int64?
                    var didPrecomputeRowID = false
                    if !needsRecoveryConfirmation,
                       let previousHeaderBytes = previous?.headerJSON,
                       LocalStoreCipher.isEncrypted(previousHeaderBytes),
                       previousMessageID == header.id,
                       let storedHeader,
                       storedHeader == header {
                        precomputedRowID = searchRowID(
                            accountID: accountID,
                            messageID: header.id,
                            statements: searchRow
                        )
                        didPrecomputeRowID = true
                        if let precomputedRowID,
                           searchRowExists(ftsRowID: precomputedRowID, statements: searchRow) {
                            continue
                        }
                    }
                    let sealedData = try encodeAndSealHeader(header)
                    sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
                    sqlite3_bind_text(stmt, 2, header.folderID, -1, Self.transient)
                    sqlite3_bind_int64(stmt, 3, Int64(uid))
                    sqlite3_bind_text(stmt, 4, header.id, -1, Self.transient)
                    sqlite3_bind_int64(stmt, 5, Int64(header.date.timeIntervalSince1970))
                    sqlite3_bind_int64(stmt, 6, header.hasAttachments ? 1 : 0)
                    _ = sealedData.withUnsafeBytes { bytes in
                        sqlite3_bind_blob(stmt, 7, bytes.baseAddress, Int32(sealedData.count), Self.transient)
                    }
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SyncStoreError.executeFailed(errMsg())
                    }
                    let headerWasStored = sqlite3_changes(db) > 0
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    if headerWasStored {
                        if imapPage != nil, recovery != nil {
                            try execStmt(
                                "UPDATE imap_legacy_recovery SET header_confirmed = 1 WHERE account_id = ? AND message_id = ?;",
                                bindings: [.text(accountID), .text(header.id)]
                            )
                        }
                        // A flag-only refresh (CONDSTORE \Seen/\Flagged flips)
                        // leaves every field feeding message_search and
                        // conversation_links unchanged; rewriting them is pure
                        // churn, so it is skipped. The search row must still be
                        // verified to exist via the indexed rowid map — an
                        // absent row means this header was never indexed and
                        // takes the full path below. A changed stored message_id
                        // likewise takes the full path so stale-row cleanup runs.
                        let existingRowID = didPrecomputeRowID
                            ? precomputedRowID
                            : searchRowID(
                                accountID: accountID,
                                messageID: header.id,
                                statements: searchRow
                            )
                        let indexedContentUnchanged = storedHeader.map {
                            Self.hasSameIndexedContent($0, header)
                        } ?? false
                        if indexedContentUnchanged,
                           previousMessageID == nil || previousMessageID == header.id,
                           let existingRowID,
                           searchRowExists(ftsRowID: existingRowID, statements: searchRow) {
                            continue
                        }
                        try upsertConversationLinks(header, accountID: accountID, statements: links)
                        if let previousMessageID, previousMessageID != header.id {
                            let staleMessageIDs = [previousMessageID][...]
                            try deleteSearchRows(messageIDs: staleMessageIDs, accountID: accountID)
                            try deleteBodies(messageIDs: staleMessageIDs, accountID: accountID)
                        }
                        // On header refreshes where an FTS row already exists, reuse
                        // its indexed body text by rowid in O(log N) to avoid
                        // re-running the full MIME parser while the store lock is held.
                        // Falls back to bodyTextForSearch only when no search row
                        // exists yet (e.g. body arrived before this header via storeBody).
                        let suppressBody = recovery?.sourceConfirmed == false
                        let bodyText: String?
                        if suppressBody {
                            bodyText = nil
                        } else if let existingRowID,
                                  let cachedBody = existingSearchBodyText(
                                      ftsRowID: existingRowID,
                                      statements: searchRow
                                  ) {
                            bodyText = cachedBody
                        } else {
                            bodyText = bodyTextForSearch(
                                accountID: accountID,
                                messageID: header.id,
                                statement: bodyStmt
                            )
                        }
                        try upsertSearchRow(
                            header,
                            accountID: accountID,
                            bodyText: bodyText,
                            existingRowID: .some(existingRowID),
                            statements: searchRow
                        )
                    }
                }
                if let imapPage {
                    try replaceIMAPWindow(imapPage, headers: headers, accountID: accountID)
                }
                if let imapSnapshot {
                    try writeSnapshotWindows(imapSnapshot, accountID: accountID)
                }
                try execSQL("COMMIT;")
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
        }
    }

    /// Reads folder paging metadata without materializing any headers.
    func imapPageState(accountID: String, folderID: String) throws -> IMAPPageState? {
        try withReadConnection { connection in
            try readIMAPPageState(accountID: accountID, folderID: folderID, on: connection)
        }
    }

    func storeIMAPSnapshot(_ snapshot: IMAPMailboxHeaderCacheSnapshot, accountID: String,
                           folderID: String, importingLegacy: Bool) throws {
        guard snapshot.headers.allSatisfy({ $0.folderID == folderID && Self.uid(from: $0.id) > 0 }) else {
            throw SyncStoreError.invalidIMAPPage
        }
        if importingLegacy {
            try quarantineIMAPSnapshot(snapshot, accountID: accountID, folderID: folderID)
            return
        }
        try upsertHeaders(snapshot.headers, accountID: accountID, imapPage: nil,
                          imapSnapshot: IMAPSnapshotWrite(snapshot: snapshot, folderID: folderID))
    }

    private func quarantineIMAPSnapshot(_ snapshot: IMAPMailboxHeaderCacheSnapshot, accountID: String, folderID: String) throws {
        try lock.withLock {
            try inTransaction {
                if try recoveryQuery("SELECT 1 FROM imap_legacy_imports WHERE account_id = ? AND folder_id = ?;",
                                     accountID: accountID, value: folderID) { return }
                for header in snapshot.headers {
                    guard storedHeaderRow(accountID: accountID, folderID: folderID, uid: Self.uid(from: header.id)) == nil
                    else { continue }
                    let json = try String(decoding: Self.encoder.encode(header), as: UTF8.self)
                    let sealedJSON = try cipher.sealString(json)
                    try execStmt("""
                        INSERT INTO imap_legacy_recovery (account_id, folder_id, message_id, header_json, uid_validity)
                        VALUES (?, ?, ?, ?, ?);
                    """, bindings: [.text(accountID), .text(folderID), .text(header.id), .text(sealedJSON),
                                    snapshot.uidValidity.map { .int64(Int64($0)) } ?? .null])
                    try deleteSearchRows(messageIDs: [header.id], accountID: accountID)
                    try execStmt("DELETE FROM attachment_search WHERE account_id = ? AND message_id = ?;",
                                 bindings: [.text(accountID), .text(header.id)])
                }
                try execStmt("INSERT INTO imap_legacy_imports (account_id, folder_id) VALUES (?, ?);",
                             bindings: [.text(accountID), .text(folderID)])
            }
        }
    }

    func hasPendingIMAPRecovery(accountID: String, folderID: String) throws -> Bool {
        try withReadConnection { connection in
            try recoveryQuery("""
                SELECT 1 FROM imap_legacy_recovery WHERE account_id = ? AND folder_id = ?
                AND header_json IS NOT NULL AND header_confirmed = 0 LIMIT 1;
            """, accountID: accountID, value: folderID, on: connection)
        }
    }

    func hasIMAPRecoveryRecord(accountID: String, messageID: String) throws -> Bool {
        try withReadConnection { connection in
            try recoveryQuery("""
                SELECT 1 FROM imap_legacy_recovery WHERE account_id = ? AND message_id = ? LIMIT 1;
            """, accountID: accountID, value: messageID, on: connection)
        }
    }

    /// Reads and decrypts a quarantined legacy recovery header, failing closed on corrupted `BRV1:` rows.
    func legacyRecoveryHeader(accountID: String, messageID: String) throws -> MessageHeader? {
        let encryptedText: String? = try withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT header_json FROM imap_legacy_recovery
                WHERE account_id = ? AND message_id = ?
                LIMIT 1;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.prepareFailed(message)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.executeFailed(message)
            }
            guard sqlite3_column_type(stmt, 0) != SQLITE_NULL,
                  let ptr = sqlite3_column_text(stmt, 0)
            else { return nil }
            return String(cString: ptr)
        }
        guard let encryptedText else { return nil }
        let decrypted = try cipher.openString(encryptedText)
        return try Self.decoder.decode(MessageHeader.self, from: Data(decrypted.utf8))
    }

    private func recoveryQuery(
        _ sql: String,
        accountID: String,
        value: String,
        on connection: OpaquePointer? = nil
    ) throws -> Bool {
        let handle = connection ?? db
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SyncStoreError.prepareFailed(message)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, value, -1, Self.transient)
        let result = sqlite3_step(stmt)
        guard result == SQLITE_ROW || result == SQLITE_DONE else { throw SyncStoreError.executeFailed(errMsg()) }
        return result == SQLITE_ROW
    }

    private func prepareRecoveryStateStatement() throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "SELECT header_confirmed, source_confirmed FROM imap_legacy_recovery WHERE account_id = ? AND message_id = ?;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK else { throw SyncStoreError.prepareFailed(errMsg()) }
        return stmt
    }

    private func recoveryState(accountID: String, messageID: String) throws -> (headerConfirmed: Bool, sourceConfirmed: Bool)? {
        let stmt = try prepareRecoveryStateStatement()
        defer { sqlite3_finalize(stmt) }
        return try recoveryState(accountID: accountID, messageID: messageID, statement: stmt)
    }

    private func recoveryState(
        accountID: String,
        messageID: String,
        statement stmt: OpaquePointer?
    ) throws -> (headerConfirmed: Bool, sourceConfirmed: Bool)? {
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
        let result = sqlite3_step(stmt)
        let state: (headerConfirmed: Bool, sourceConfirmed: Bool)?
        if result == SQLITE_ROW {
            state = (sqlite3_column_int(stmt, 0) != 0, sqlite3_column_int(stmt, 1) != 0)
        } else {
            state = nil
        }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw SyncStoreError.executeFailed(errMsg()) }
        return state
    }

    private func discardRecovery(accountID: String, folderID: String) throws {
        try execStmt("""
            UPDATE imap_legacy_recovery SET header_json = NULL, uid_validity = NULL, header_confirmed = 0, source_confirmed = 0
            WHERE account_id = ? AND folder_id = ?;
        """, bindings: [.text(accountID), .text(folderID)])
    }

    func headersByID(_ ids: [String], accountID: String, folderID: String) throws -> [MessageHeader] {
        guard !ids.isEmpty else { return [] }
        var requestedUIDs: [Int] = []
        requestedUIDs.reserveCapacity(ids.count)
        for id in ids {
            let uid = Self.uid(from: id)
            if uid > 0 {
                requestedUIDs.append(uid)
            }
        }
        guard !requestedUIDs.isEmpty else { return [] }
        let uniqueUIDs = Array(Set(requestedUIDs))

        let blobsByID: [String: Data] = try withReadConnection { connection in
            var map: [String: Data] = [:]
            map.reserveCapacity(uniqueUIDs.count)
            var start = 0
            while start < uniqueUIDs.count {
                let end = min(start + Self.messageIDChunkSize, uniqueUIDs.count)
                let chunk = uniqueUIDs[start ..< end]
                start = end

                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                let sql = """
                    SELECT uid, message_id, header_json FROM message_headers
                    WHERE account_id = ? AND folder_id = ? AND uid IN (\(placeholders));
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else {
                    let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                    throw SyncStoreError.prepareFailed(message)
                }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
                sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
                for (offset, uid) in chunk.enumerated() {
                    sqlite3_bind_int64(stmt, Int32(offset + 3), Int64(uid))
                }
                var step = sqlite3_step(stmt)
                while step == SQLITE_ROW {
                    if let idPtr = sqlite3_column_text(stmt, 1),
                       let bytes = sqlite3_column_blob(stmt, 2) {
                        let storedID = String(cString: idPtr)
                        map[storedID] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 2)))
                    }
                    step = sqlite3_step(stmt)
                }
                guard step == SQLITE_DONE else {
                    let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                    throw SyncStoreError.executeFailed(message)
                }
            }
            return map
        }

        var result: [MessageHeader] = []
        result.reserveCapacity(ids.count)
        for id in ids where Self.uid(from: id) > 0 {
            guard let data = blobsByID[id] else { continue }
            try result.append(decodeStoredHeader(data))
        }
        return result
    }

    func selectIMAPHeaders(_ selection: IMAPHeaderSelection, accountID: String, folderID: String) throws -> [MessageHeader] {
        let blobs: [Data] = try withReadConnection { connection in
            let predicate: String
            var extra: Binding?
            switch selection {
            case .highestUID: predicate = "1"
            case .newerUIDs(let uid):
                predicate = "h.uid > ?"
                extra = .int64(Int64(uid))
            case .window(let token):
                predicate = ""
                extra = .text(token)
            case .olderThan(let date): predicate = "h.date_ts <= ?"; extra = .int64(Int64(date.timeIntervalSince1970))
            case .invalidDates: predicate = "h.date_ts = ?"; extra = .int64(Int64(Date.distantPast.timeIntervalSince1970))
            case .attachmentsOrCachedBodies:
                predicate = ""
            case .excludingIDs(let ids):
                predicate = "h.message_id NOT IN (SELECT value FROM json_each(?))"
                extra = try .text(String(decoding: JSONEncoder().encode(ids), as: UTF8.self))
            }
            let sql: String
            if case .highestUID = selection {
                sql = "SELECT header_json FROM message_headers WHERE account_id = ? AND folder_id = ? ORDER BY uid DESC LIMIT 1;"
            } else if case .attachmentsOrCachedBodies = selection {
                sql = Self.attachmentOrCachedBodyHeadersSQL
            } else if case .window = selection {
                sql = Self.windowHeadersSQL
            } else {
                sql = "SELECT h.header_json FROM message_headers h WHERE h.account_id = ? AND h.folder_id = ? AND \(predicate) ORDER BY h.date_ts DESC, h.uid DESC;"
            }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.prepareFailed(message)
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
            switch extra {
            case .text(let token): sqlite3_bind_text(stmt, 3, token, -1, Self.transient)
            case .int64(let value): sqlite3_bind_int64(stmt, 3, value)
            default: break
            }
            var rawRows: [Data] = []
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(stmt, 0) else { throw SyncStoreError.executeFailed("Missing header bytes") }
                rawRows.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
                step = sqlite3_step(stmt)
            }
            guard step == SQLITE_DONE else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.executeFailed(message)
            }
            return rawRows
        }
        var result: [MessageHeader] = []
        result.reserveCapacity(blobs.count)
        for data in blobs {
            let header = try decodeStoredHeader(data)
            // date_ts truncates toward zero; filter boundary candidates with the original date.
            switch selection {
            case .olderThan(let cutoff):
                if header.date < cutoff { result.append(header) }
            case .invalidDates:
                if header.date == .distantPast { result.append(header) }
            default: result.append(header)
            }
        }
        return result
    }

    // Reads one page window's rows from its membership table outward. Filtering every folder row
    // through an EXISTS probe cost a full folder pass per server page (#269 native run, finding 3).
    static let windowHeadersSQL = """
    SELECT h.header_json FROM imap_page_windows w
    CROSS JOIN message_headers h
    WHERE w.account_id = ?1 AND w.folder_id = ?2 AND w.page_key = ?3
      AND h.account_id = w.account_id AND h.folder_id = w.folder_id AND h.uid = w.uid
    ORDER BY h.date_ts DESC, h.uid DESC;
    """

    // CROSS JOIN keeps the selective candidates outermost instead of scanning the folder for ORDER BY.
    // Both UNION branches pin their selective indexes so SQLite 3.54+'s MERGE (UNION) planner
    // cannot fall back to a folder-wide primary-key scan just to avoid sorting candidate UIDs.
    static let attachmentOrCachedBodyHeadersSQL = """
    SELECT h.header_json FROM (
        SELECT uid FROM message_headers INDEXED BY idx_imap_attachment_headers
        WHERE account_id = ?1 AND folder_id = ?2
          AND has_attachments = 1
        UNION
        SELECT h.uid FROM message_bodies b
        CROSS JOIN message_headers h INDEXED BY idx_msg_message_id
        WHERE b.account_id = ?1 AND h.account_id = b.account_id
          AND h.message_id = b.message_id AND h.folder_id = ?2
    ) candidates
    CROSS JOIN message_headers h
    WHERE h.account_id = ?1 AND h.folder_id = ?2 AND h.uid = candidates.uid
    ORDER BY h.date_ts DESC, h.uid DESC;
    """

    func updateIMAPModSeq(_ modSeq: UInt64, accountID: String, folderID: String) throws {
        try lock.withLock {
            try execStmt("UPDATE folder_sync_state SET highest_mod_seq = ? WHERE account_id = ? AND folder_id = ?;",
                         bindings: [.int64(Int64(bitPattern: modSeq)), .text(accountID), .text(folderID)])
        }
    }

    func imapSnapshot(accountID: String, folderID: String) throws -> IMAPMailboxHeaderCacheSnapshot? {
        try lock.withLock {
            guard let state = try readIMAPPageState(accountID: accountID, folderID: folderID) else { return nil }
            var stmt: OpaquePointer?
            let sql = "SELECT page_key, uid FROM imap_page_windows WHERE account_id = ? AND folder_id = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SyncStoreError.prepareFailed(errMsg())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
            var windows: [String: Set<String>] = [:]
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                let key = String(cString: sqlite3_column_text(stmt, 0))
                windows[key, default: []].insert("\(folderID):\(sqlite3_column_int64(stmt, 1))")
                step = sqlite3_step(stmt)
            }
            guard step == SQLITE_DONE else { throw SyncStoreError.executeFailed(errMsg()) }
            return try IMAPMailboxHeaderCacheSnapshot(
                headers: headersUnlockedThrowing(accountID: accountID, folderID: folderID, limit: Int.max, offset: 0),
                uidValidity: state.uidValidity, highestModSeq: state.highestModSeq, nextPageToken: state.nextPageToken,
                firstPageHeaderIDs: windows["first"], pageHeaderIDsByToken: windows.filter { $0.key != "first" }
            )
        }
    }

    private func writeSnapshotWindows(_ write: IMAPSnapshotWrite, accountID: String) throws {
        try execStmt("DELETE FROM imap_page_windows WHERE account_id = ? AND folder_id = ?;",
                     bindings: [.text(accountID), .text(write.folderID)])
        var windows = write.snapshot.pageHeaderIDsByToken
        if let first = write.snapshot.firstPageHeaderIDs { windows["first"] = first }
        guard !windows.isEmpty else { return }
        let storedHeaderStmt = try prepareStoredHeaderRowStatement()
        defer { sqlite3_finalize(storedHeaderStmt) }
        var insertStmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT OR IGNORE INTO imap_page_windows VALUES (?, ?, ?, ?);",
            -1,
            &insertStmt,
            nil
        ) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(insertStmt) }
        for (key, ids) in windows {
            for id in ids {
                let uid = Self.uid(from: id)
                guard uid > 0,
                      storedHeaderRow(
                          accountID: accountID,
                          folderID: write.folderID,
                          uid: uid,
                          statement: storedHeaderStmt
                      ) != nil
                else { continue }
                sqlite3_bind_text(insertStmt, 1, accountID, -1, Self.transient)
                sqlite3_bind_text(insertStmt, 2, write.folderID, -1, Self.transient)
                sqlite3_bind_text(insertStmt, 3, key, -1, Self.transient)
                sqlite3_bind_int64(insertStmt, 4, Int64(uid))
                let step = sqlite3_step(insertStmt)
                sqlite3_reset(insertStmt)
                sqlite3_clear_bindings(insertStmt)
                guard step == SQLITE_DONE else { throw SyncStoreError.executeFailed(errMsg()) }
            }
        }
    }

    private func readIMAPPageState(
        accountID: String,
        folderID: String,
        on connection: OpaquePointer? = nil
    ) throws -> IMAPPageState? {
        let handle = connection ?? db
        var stmt: OpaquePointer?
        let sql = "SELECT uid_validity, highest_mod_seq, next_page_token FROM folder_sync_state WHERE account_id = ? AND folder_id = ?;"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SyncStoreError.prepareFailed(message)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
        let step = sqlite3_step(stmt)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SyncStoreError.executeFailed(message)
        }
        return IMAPPageState(
            uidValidity: sqlite3_column_type(stmt, 0) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 0)),
            highestModSeq: sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : UInt64(bitPattern: sqlite3_column_int64(stmt, 1)),
            nextPageToken: sqlite3_column_text(stmt, 2).map { String(cString: $0) }
        )
    }

    /// Reads one server window's membership, not the whole folder's header array.
    func imapPageUIDs(accountID: String, folderID: String, pageKey: String) throws -> [Int] {
        try withReadConnection { connection in
            try readIMAPPageUIDs(accountID: accountID, folderID: folderID, pageKey: pageKey, on: connection)
        }
    }

    private func readIMAPPageUIDs(
        accountID: String,
        folderID: String,
        pageKey: String,
        on connection: OpaquePointer? = nil
    ) throws -> [Int] {
        let handle = connection ?? db
        var stmt: OpaquePointer?
        let sql = "SELECT uid FROM imap_page_windows WHERE account_id = ? AND folder_id = ? AND page_key = ? ORDER BY uid;"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SyncStoreError.prepareFailed(message)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
        sqlite3_bind_text(stmt, 3, pageKey, -1, Self.transient)
        var result: [Int] = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            result.append(Int(sqlite3_column_int64(stmt, 0)))
            step = sqlite3_step(stmt)
        }
        guard step == SQLITE_DONE else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SyncStoreError.executeFailed(message)
        }
        return result
    }

    private func writeIMAPPageState(_ page: IMAPPageWrite, accountID: String) throws {
        let previous = try readIMAPPageState(accountID: accountID, folderID: page.folderID)
        if let old = previous?.uidValidity, let new = page.state.uidValidity, old != new {
            throw SyncStoreError.imapGenerationMismatch
        }
        if let previous,
           (page.state.uidValidity ?? previous.uidValidity) == previous.uidValidity,
           (page.state.highestModSeq ?? previous.highestModSeq) == previous.highestModSeq,
           page.state.nextPageToken == previous.nextPageToken {
            return
        }
        try execStmt("""
        INSERT INTO folder_sync_state (account_id, folder_id, uid_validity, highest_mod_seq, next_page_token)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(account_id, folder_id) DO UPDATE SET
            uid_validity = COALESCE(excluded.uid_validity, folder_sync_state.uid_validity),
            highest_mod_seq = COALESCE(excluded.highest_mod_seq, folder_sync_state.highest_mod_seq),
            next_page_token = excluded.next_page_token;
        """, bindings: [
            .text(accountID), .text(page.folderID),
            page.state.uidValidity.map { .int64(Int64($0)) } ?? .null,
            page.state.highestModSeq.map { .int64(Int64(bitPattern: $0)) } ?? .null,
            page.state.nextPageToken.map { .text($0) } ?? .null,
        ])
    }

    private func replaceIMAPWindow(_ page: IMAPPageWrite, headers: [MessageHeader], accountID: String) throws {
        let targetUIDs = Set(headers.map { Self.uid(from: $0.id) }).sorted()
        let existingUIDs = try readIMAPPageUIDs(accountID: accountID, folderID: page.folderID, pageKey: page.pageKey)
        if existingUIDs == targetUIDs {
            return
        }
        try execStmt("DELETE FROM imap_page_windows WHERE account_id = ? AND folder_id = ? AND page_key = ?;",
                     bindings: [.text(accountID), .text(page.folderID), .text(page.pageKey)])
        guard !targetUIDs.isEmpty else { return }
        var insertStmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "INSERT INTO imap_page_windows (account_id, folder_id, page_key, uid) VALUES (?, ?, ?, ?);",
            -1,
            &insertStmt,
            nil
        ) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(insertStmt) }
        for uid in targetUIDs {
            sqlite3_bind_text(insertStmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(insertStmt, 2, page.folderID, -1, Self.transient)
            sqlite3_bind_text(insertStmt, 3, page.pageKey, -1, Self.transient)
            sqlite3_bind_int64(insertStmt, 4, Int64(uid))
            let step = sqlite3_step(insertStmt)
            sqlite3_reset(insertStmt)
            sqlite3_clear_bindings(insertStmt)
            guard step == SQLITE_DONE else { throw SyncStoreError.executeFailed(errMsg()) }
        }
    }

    /// SQLite caps bound variables per prepared statement
    /// (`SQLITE_MAX_VARIABLE_NUMBER` — 999 on older builds, 32766 on newer). A
    /// folder that expunges or dirties more messages than that in one cycle would
    /// otherwise overflow a single `IN (?, …)` and fail `prepare`, aborting the
    /// whole sync write. Chunk well under the floor.
    private static let messageIDChunkSize = 400

    private func forEachMessageIDChunk(
        _ messageIDs: [MessageHeader.ID],
        _ body: (ArraySlice<MessageHeader.ID>) throws -> Void
    ) throws {
        var start = messageIDs.startIndex
        while start < messageIDs.endIndex {
            let end = messageIDs.index(
                start, offsetBy: Self.messageIDChunkSize, limitedBy: messageIDs.endIndex
            ) ?? messageIDs.endIndex
            try body(messageIDs[start ..< end])
            start = end
        }
    }

    func deleteHeaders(messageIDs: [MessageHeader.ID], accountID: String) throws {
        guard !messageIDs.isEmpty else { return }
        try lock.withLock {
            // One transaction across all chunks so a partial failure can't leave
            // some of the expunged headers behind.
            try execSQL("BEGIN IMMEDIATE;")
            do {
                try forEachMessageIDChunk(messageIDs) { chunk in
                    let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                    try execStmt("""
                        UPDATE imap_legacy_recovery SET header_json = NULL, uid_validity = NULL, header_confirmed = 0, source_confirmed = 0
                        WHERE account_id = ? AND message_id IN (\(placeholders));
                    """, bindings: [.text(accountID)] + chunk.map { .text($0) })
                    try deleteSearchRows(messageIDs: chunk, accountID: accountID)
                    try deleteBodies(messageIDs: chunk, accountID: accountID)
                    let sql = """
                        DELETE FROM message_headers
                        WHERE account_id = ? AND message_id IN (\(placeholders));
                    """
                    var stmt: OpaquePointer?
                    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                        throw SyncStoreError.prepareFailed(errMsg())
                    }
                    defer { sqlite3_finalize(stmt) }

                    sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
                    for (index, id) in chunk.enumerated() {
                        sqlite3_bind_text(stmt, Int32(index + 2), id, -1, Self.transient)
                    }
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SyncStoreError.executeFailed(errMsg())
                    }
                }
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func clearHeaders(accountID: String, folderID: String) throws {
        try lock.withLock {
            try execSQL("BEGIN IMMEDIATE;")
            do {
                try discardRecovery(accountID: accountID, folderID: folderID)
                try deleteBodiesForFolder(accountID: accountID, folderID: folderID)
                try deleteBodiesByMessageIDPrefix(accountID: accountID, folderID: folderID)
                try deleteSearchRowsForFolder(accountID: accountID, folderID: folderID)
                try execStmt(
                    "DELETE FROM message_headers WHERE account_id = ? AND folder_id = ?;",
                    bindings: [.text(accountID), .text(folderID)]
                )
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func clearFolder(accountID: String, folderID: String) throws {
        try lock.withLock {
            // Both deletes in one transaction so an interrupted invalidation cannot
            // leave a ghost folder (headers without sync state, or vice versa).
            try execSQL("BEGIN IMMEDIATE;")
            do {
                try discardRecovery(accountID: accountID, folderID: folderID)
                try deleteBodiesForFolder(accountID: accountID, folderID: folderID)
                try deleteBodiesByMessageIDPrefix(accountID: accountID, folderID: folderID)
                try deleteSearchRowsForFolder(accountID: accountID, folderID: folderID)
                try execStmt(
                    "DELETE FROM message_headers WHERE account_id = ? AND folder_id = ?;",
                    bindings: [.text(accountID), .text(folderID)]
                )
                try execStmt(
                    "DELETE FROM folder_sync_state WHERE account_id = ? AND folder_id = ?;",
                    bindings: [.text(accountID), .text(folderID)]
                )
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func allUIDs(accountID: String, folderID: String) -> [Int] {
        withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = "SELECT uid FROM message_headers WHERE account_id = ? AND folder_id = ?;"
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)

            var uids: [Int] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                uids.append(Int(sqlite3_column_int64(stmt, 0)))
            }
            return uids
        }
    }

    func setDirty(_ isDirty: Bool, messageIDs: [MessageHeader.ID], accountID: String) throws {
        guard !messageIDs.isEmpty else { return }
        try lock.withLock {
            try execSQL("BEGIN IMMEDIATE;")
            do {
                try forEachMessageIDChunk(messageIDs) { chunk in
                    let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                    let sql = """
                        UPDATE message_headers
                        SET is_dirty = ?
                        WHERE account_id = ? AND message_id IN (\(placeholders));
                    """
                    var stmt: OpaquePointer?
                    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                        throw SyncStoreError.prepareFailed(errMsg())
                    }
                    defer { sqlite3_finalize(stmt) }

                    sqlite3_bind_int64(stmt, 1, isDirty ? 1 : 0)
                    sqlite3_bind_text(stmt, 2, accountID, -1, Self.transient)
                    for (index, id) in chunk.enumerated() {
                        sqlite3_bind_text(stmt, Int32(index + 3), id, -1, Self.transient)
                    }
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SyncStoreError.executeFailed(errMsg())
                    }
                }
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func dirtyMessageIDs(accountID: String) -> [MessageHeader.ID] {
        withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT message_id FROM message_headers
                WHERE account_id = ? AND is_dirty = 1;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)

            var ids: [MessageHeader.ID] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let ptr = sqlite3_column_text(stmt, 0) {
                    ids.append(String(cString: ptr))
                }
            }
            return ids
        }
    }

    // MARK: SyncStoreProtocol — message bodies

    func body(accountID: String, messageID: MessageHeader.ID) -> Data? {
        (try? bodyStrict(accountID: accountID, messageID: messageID, requiresOriginal: false)) ?? nil
    }

    func originalBody(accountID: String, messageID: MessageHeader.ID) -> Data? {
        (try? bodyStrict(accountID: accountID, messageID: messageID, requiresOriginal: true)) ?? nil
    }

    /// Reads and decrypts a cached message body, throwing `LocalStoreCipherError` when a `BRV1` blob fails authentication.
    func bodyStrict(accountID: String, messageID: MessageHeader.ID, requiresOriginal: Bool = false) throws -> Data? {
        let stored: Data? = try withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT raw_source FROM message_bodies
                WHERE account_id = ? AND message_id = ? AND (? = 0 OR original_bytes = 1)
                AND NOT EXISTS (SELECT 1 FROM imap_legacy_recovery r
                    WHERE r.account_id = message_bodies.account_id AND r.message_id = message_bodies.message_id AND r.source_confirmed = 0)
                LIMIT 1;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.prepareFailed(message)
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
            sqlite3_bind_int(stmt, 3, requiresOriginal ? 1 : 0)
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW else {
                let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
                throw SyncStoreError.executeFailed(message)
            }
            guard let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        }
        guard let stored else { return nil }
        return try openBlob(stored)
    }

    func storeBody(_ data: Data, accountID: String, messageID: MessageHeader.ID) throws {
        try storeBody(data, accountID: accountID, messageID: messageID, isOriginal: false)
    }

    func storeOriginalBody(_ data: Data, accountID: String, messageID: MessageHeader.ID) throws {
        try storeBody(data, accountID: accountID, messageID: messageID, isOriginal: true)
    }

    func storeConfirmedIMAPSource(_ data: Data, isOriginal: Bool, accountID: String, messageID: String) throws {
        try storeBody(data, accountID: accountID, messageID: messageID, isOriginal: isOriginal, confirmedSource: true)
    }

    func indexBodyText(_ bodyText: String, accountID: String, messageID: MessageHeader.ID) throws {
        try lock.withLock {
            guard let header = header(accountID: accountID, messageID: messageID) else { return }
            let isQuarantinedRawBody = try recoveryState(
                accountID: accountID,
                messageID: messageID
            )?.sourceConfirmed == false
            // Preserve search rows derived from a confirmed raw MIME source so structured
            // background passes never downgrade a full raw-source index row, while still
            // allowing fresh structured body text to populate FTS when a legacy raw row
            // is quarantined (without unlocking the quarantined raw body).
            if !isQuarantinedRawBody, hasStoredBody(accountID: accountID, messageID: messageID) {
                return
            }
            try inTransaction {
                try upsertSearchRow(
                    header,
                    accountID: accountID,
                    bodyText: bodyText
                )
            }
        }
    }

    private func hasStoredBody(accountID: String, messageID: MessageHeader.ID) -> Bool {
        var stmt: OpaquePointer?
        let sql = """
            SELECT 1 FROM message_bodies
            WHERE account_id = ? AND message_id = ?
            LIMIT 1;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func storeBody(
        _ data: Data,
        accountID: String,
        messageID: MessageHeader.ID,
        isOriginal: Bool,
        confirmedSource: Bool = false
    ) throws {
        try lock.withLock {
            if !confirmedSource, try recoveryState(accountID: accountID, messageID: messageID) != nil { return }
            var stmt: OpaquePointer?
            let sql = """
                INSERT INTO message_bodies (account_id, message_id, raw_source, fetched_at, size_bytes, original_bytes)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, message_id) DO UPDATE SET
                    raw_source = excluded.raw_source,
                    fetched_at = excluded.fetched_at,
                    size_bytes = excluded.size_bytes,
                    original_bytes = excluded.original_bytes;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SyncStoreError.prepareFailed(errMsg())
            }
            defer { sqlite3_finalize(stmt) }

            let sealedData = try sealBlob(data)
            try execSQL("BEGIN IMMEDIATE;")
            do {
                sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
                sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
                _ = sealedData.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(stmt, 3, bytes.baseAddress, Int32(sealedData.count), Self.transient)
                }
                sqlite3_bind_int64(stmt, 4, Int64(Date().timeIntervalSince1970))
                sqlite3_bind_int64(stmt, 5, Int64(data.count))
                sqlite3_bind_int(stmt, 6, isOriginal ? 1 : 0)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SyncStoreError.executeFailed(errMsg())
                }
                if confirmedSource {
                    try execStmt("UPDATE imap_legacy_recovery SET source_confirmed = 1 WHERE account_id = ? AND message_id = ?;",
                                 bindings: [.text(accountID), .text(messageID)])
                }
                if let header = header(accountID: accountID, messageID: messageID) {
                    try upsertSearchRow(
                        header,
                        accountID: accountID,
                        bodyText: Self.searchableBodyText(from: data, messageID: messageID)
                    )
                }
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func deleteBodies(messageIDs: [MessageHeader.ID], accountID: String) throws {
        guard !messageIDs.isEmpty else { return }
        try lock.withLock {
            let searchRow = try prepareSearchRowStatements()
            defer { searchRow.finalize() }
            try execSQL("BEGIN IMMEDIATE;")
            do {
                try forEachMessageIDChunk(messageIDs) { chunk in
                    try deleteBodies(messageIDs: chunk, accountID: accountID)
                }
                try clearSearchBodyText(messageIDs: messageIDs, accountID: accountID, statements: searchRow)
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func deleteBodies(accountID: String, folderID: String) throws {
        try lock.withLock {
            let searchRow = try prepareSearchRowStatements()
            defer { searchRow.finalize() }
            try execSQL("BEGIN IMMEDIATE;")
            do {
                let messageIDs = messageIDsUnlocked(accountID: accountID, folderID: folderID)
                try deleteBodiesByMessageIDPrefix(
                    accountID: accountID,
                    folderID: folderID
                )
                try clearSearchBodyText(messageIDs: messageIDs, accountID: accountID, statements: searchRow)
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func deleteBodies(accountID: String, folderID: String, exceptMessageIDs: Set<MessageHeader.ID>) throws {
        try lock.withLock {
            let searchRow = try prepareSearchRowStatements()
            defer { searchRow.finalize() }
            try execSQL("BEGIN IMMEDIATE;")
            do {
                let messageIDs = messageIDsUnlocked(accountID: accountID, folderID: folderID)
                try deleteBodiesByMessageIDPrefix(
                    accountID: accountID,
                    folderID: folderID,
                    exceptMessageIDs: exceptMessageIDs
                )
                try clearSearchBodyText(
                    messageIDs: messageIDs.filter { !exceptMessageIDs.contains($0) },
                    accountID: accountID,
                    statements: searchRow
                )
            } catch {
                try? execSQL("ROLLBACK;")
                throw error
            }
            try execSQL("COMMIT;")
        }
    }

    func metrics(accountID: String) -> LocalSearchIndexMetrics? {
        withReadConnection { connection in
            // `data_version` changes when another connection commits, and nothing
            // is ever written through `readDB`. The counts are therefore exact for
            // as long as it stays the same. It is read first, so a commit during
            // the counts makes the next call count again. The single connection of
            // an in-memory store does not notice its own writes.
            let dataVersion = readDB == nil ? nil : countRows("PRAGMA data_version;", bindings: [], on: connection)
            if let saved = rowCountsByAccountID[accountID], saved.dataVersion == dataVersion {
                return LocalSearchIndexMetrics(
                    databaseBytes: Self.databaseBytes(at: databaseURL),
                    indexedHeaderCount: saved.counts.indexedHeaderCount,
                    cachedBodyCount: saved.counts.cachedBodyCount,
                    searchDocumentCount: saved.counts.searchDocumentCount,
                    syncedFolderCount: saved.counts.syncedFolderCount
                )
            }
            statsLock.withLock { metricsCountPassStorage += 1 }
            let metrics = LocalSearchIndexMetrics(
                databaseBytes: Self.databaseBytes(at: databaseURL),
                indexedHeaderCount: countRows(
                    "SELECT COUNT(*) FROM message_headers WHERE account_id = ?;",
                    bindings: [.text(accountID)],
                    on: connection
                ),
                cachedBodyCount: countRows(
                    "SELECT COUNT(*) FROM message_bodies WHERE account_id = ?;",
                    bindings: [.text(accountID)],
                    on: connection
                ),
                searchDocumentCount: countRows(
                    "SELECT COUNT(*) FROM message_search_index WHERE account_id = ?;",
                    bindings: [.text(accountID)],
                    on: connection
                ),
                syncedFolderCount: countRows(
                    "SELECT COUNT(*) FROM folder_sync_state WHERE account_id = ?;",
                    bindings: [.text(accountID)],
                    on: connection
                )
            )
            // Zero means that the version could not be read.
            if let dataVersion, dataVersion > 0 { rowCountsByAccountID[accountID] = (dataVersion, metrics) }
            return metrics
        }
    }

    // MARK: SyncStoreProtocol — search

    func searchHeaders(
        _ query: SearchQuery,
        accountID: String,
        limit: Int
    ) -> [MessageHeader] {
        guard query.hasSearchCriteria, limit > 0 else { return [] }
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prepared = query.prepared()
        let ftsQueries = Self.ftsQueries(for: text)
        let folderScope = Self.folderScope(for: query)
        let chunkSize = Self.searchCandidateChunkSize(limit: limit)
        let session = SearchReadSession(store: self)
        defer { session.close() }

        if !ftsQueries.isEmpty {
            return searchFTSHeaders(
                session: session,
                ftsQueries: ftsQueries,
                query: query,
                prepared: prepared,
                accountID: accountID,
                folderScope: folderScope,
                limit: limit,
                chunkSize: chunkSize
            )
        }

        // No usable FTS tokens: scan the header table directly on the isolated
        // search read session so multi-chunk cursors never pin `readDB`.
        let includeBody = !text.isEmpty
        var stream = session.withConnection { connection in
            headerCandidateStream(
                on: connection,
                accountID: accountID,
                folderScope: folderScope,
                dateRange: query.dateRange,
                hasAttachments: query.hasAttachments,
                includeBody: includeBody
            )
        }
        defer {
            session.withConnection { _ in
                _ = sqlite3_finalize(stream.stmt)
            }
        }
        var seen = Set<MessageHeader.ID>()
        var results: [MessageHeader] = []
        while !stream.exhausted {
            let rawChunk = session.withConnection { connection in
                fetchNextRawCandidateChunk(&stream, on: connection, count: chunkSize)
            }
            if rawChunk.isEmpty { continue }

            var bodyCheckQueue: [(header: MessageHeader, ftsRowID: Int64)] = []
            var orderedDecisions: [(header: MessageHeader, needsBody: Bool)] = []
            orderedDecisions.reserveCapacity(rawChunk.count)

            for raw in rawChunk {
                guard let header = try? decodeStoredHeader(raw.headerBlob),
                      seen.insert(header.id).inserted,
                      prepared.matchesMetadata(header)
                else { continue }
                if !includeBody || prepared.matches(header) {
                    orderedDecisions.append((header, false))
                } else if let ftsRowID = raw.ftsRowID {
                    orderedDecisions.append((header, true))
                    bodyCheckQueue.append((header, ftsRowID))
                }
            }

            let bodiesByRowID: [Int64: String] = bodyCheckQueue.isEmpty
                ? [:]
                : session.withConnection { connection in
                    fetchSearchBodies(rowIDs: bodyCheckQueue.map(\.ftsRowID), on: connection)
                }
            var bodyIndex = 0
            for item in orderedDecisions {
                if !item.needsBody {
                    results.append(item.header)
                    if results.count == limit { return results }
                } else {
                    let ftsRowID = bodyCheckQueue[bodyIndex].ftsRowID
                    bodyIndex += 1
                    if Self.searchQuery(prepared, matches: item.header, bodyText: bodiesByRowID[ftsRowID]) {
                        results.append(item.header)
                        if results.count == limit { return results }
                    }
                }
            }
        }
        return results
    }

    /// Message-search FTS path: streams sort only lightweight 8-byte rowids +
    /// timestamps on a search-owned WAL read connection, decrypt `header_json`
    /// outside any lock, and fetch `message_search.body` lazily only when
    /// metadata passes and header fields did not already match `prepared`.
    private func searchFTSHeaders(
        session: SearchReadSession,
        ftsQueries: [String],
        query _: SearchQuery,
        prepared: PreparedSearchQuery,
        accountID: String,
        folderScope: Set<String>?,
        limit: Int,
        chunkSize: Int
    ) -> [MessageHeader] {
        var streams = session.withConnection { connection in
            ftsQueries.map {
                ftsCandidateStream(on: connection, ftsQuery: $0, accountID: accountID, folderScope: folderScope)
            }
        }
        defer {
            session.withConnection { _ in
                for stream in streams {
                    _ = sqlite3_finalize(stream.stmt)
                }
            }
        }

        // `seen` doubles as the message-match ID set used below to keep
        // attachment hits out of the message path (ADR-0078 §5); it is
        // complete whenever the streams run to exhaustion.
        var seen = Set<MessageHeader.ID>()
        var passing: [MessageHeader] = []
        var cachedKthDate: Date?

        func horizonReached() -> Bool {
            guard passing.count >= limit else { return false }
            let kthDate: Date
            if let existing = cachedKthDate {
                kthDate = existing
            } else {
                let computed = Self.deduplicatedSearchHeaders(passing)[limit - 1].date
                cachedKthDate = computed
                kthDate = computed
            }
            let cutoff = Int64(kthDate.timeIntervalSince1970) - 1
            return streams.allSatisfy { $0.exhausted || $0.lastDateTs < cutoff }
        }

        while true {
            var progressed = false
            for index in streams.indices where !streams[index].exhausted {
                let rawChunk = session.withConnection { connection in
                    fetchNextRawCandidateChunk(&streams[index], on: connection, count: chunkSize)
                }
                if !rawChunk.isEmpty {
                    progressed = true
                }
                var pendingBodyChecks: [(header: MessageHeader, ftsRowID: Int64)] = []
                for raw in rawChunk {
                    guard let header = try? decodeStoredHeader(raw.headerBlob),
                          seen.insert(header.id).inserted,
                          prepared.matchesMetadata(header)
                    else { continue }
                    if prepared.matches(header) {
                        passing.append(header)
                        cachedKthDate = nil
                    } else if let ftsRowID = raw.ftsRowID {
                        pendingBodyChecks.append((header, ftsRowID))
                    } else if Self.searchQuery(prepared, matches: header, bodyText: nil) {
                        passing.append(header)
                        cachedKthDate = nil
                    }
                }
                if !pendingBodyChecks.isEmpty {
                    let bodiesByRowID = session.withConnection { connection in
                        fetchSearchBodies(rowIDs: pendingBodyChecks.map(\.ftsRowID), on: connection)
                    }
                    for candidate in pendingBodyChecks {
                        if Self.searchQuery(prepared, matches: candidate.header, bodyText: bodiesByRowID[candidate.ftsRowID]) {
                            passing.append(candidate.header)
                            cachedKthDate = nil
                        }
                    }
                }
            }
            if !progressed || horizonReached() { break }
        }

        let ordered = Self.deduplicatedSearchHeaders(passing)
        guard ordered.count < limit else {
            return Array(ordered.prefix(limit))
        }

        var results = ordered
        var headerByID: [MessageHeader.ID: MessageHeader] = [:]
        let candidateCap = Self.searchCandidateChunkSize(limit: limit)
        for ftsQuery in ftsQueries {
            let rawAttachmentCandidates = session.withConnection { connection in
                attachmentFTSRawCandidates(
                    on: connection,
                    ftsQuery: ftsQuery,
                    accountID: accountID,
                    folderScope: folderScope,
                    limit: candidateCap
                )
            }
            for raw in rawAttachmentCandidates {
                guard let header = try? decodeStoredHeader(raw.headerBlob),
                      !seen.contains(header.id),
                      headerByID[header.id] == nil
                else { continue }
                headerByID[header.id] = header
            }
        }
        for header in headerByID.values {
            guard Self.searchQuery(
                prepared,
                matches: header,
                bodyText: nil,
                attachmentMatched: true
            ) else { continue }
            results.append(header)
            if results.count == limit { break }
        }
        return results
    }

    // MARK: SyncStoreProtocol — attachment text index (ADR-0078)

    func indexAttachmentText(
        accountID: String,
        messageID: MessageHeader.ID,
        folderID: Folder.ID,
        attachmentID: String,
        name: String,
        text: String
    ) throws {
        try lock.withLock {
            if try recoveryState(accountID: accountID, messageID: messageID)?.sourceConfirmed == false { return }
            try inTransaction {
                try execStmt(
                    """
                    DELETE FROM attachment_search
                    WHERE account_id = ? AND message_id = ? AND attachment_id = ?;
                    """,
                    bindings: [.text(accountID), .text(messageID), .text(attachmentID)]
                )
                try execStmt(
                    """
                    INSERT INTO attachment_search
                        (account_id, message_id, folder_id, attachment_id,
                         name, content, content_normalized)
                    VALUES (?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(accountID),
                        .text(messageID),
                        .text(folderID),
                        .text(attachmentID),
                        .text(name),
                        .text(text),
                        .text(Self.normalizedSearchText(text)),
                    ]
                )
            }
        }
    }

    func removeAttachmentText(accountID: String, messageIDs: [MessageHeader.ID]) throws {
        guard !messageIDs.isEmpty else { return }
        try lock.withLock {
            try inTransaction {
                try forEachMessageIDChunk(messageIDs) { chunk in
                    let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                    try execStmt(
                        """
                        DELETE FROM attachment_search
                        WHERE account_id = ? AND message_id IN (\(placeholders));
                        """,
                        bindings: [.text(accountID)] + chunk.map { .text($0) }
                    )
                }
            }
        }
    }

    func removeAllAttachmentText(accountID: String) throws {
        try lock.withLock {
            try execStmt(
                "DELETE FROM attachment_search WHERE account_id = ?;",
                bindings: [.text(accountID)]
            )
        }
    }

    func attachmentIndexBytes(accountID: String) -> Int {
        withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT COALESCE(SUM(LENGTH(content)), 0)
                FROM attachment_search WHERE account_id = ?;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    func indexedAttachmentMessageIDs(accountID: String) -> Set<MessageHeader.ID> {
        withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT DISTINCT message_id FROM attachment_search
                WHERE account_id = ?;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            var result = Set<MessageHeader.ID>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let ptr = sqlite3_column_text(stmt, 0) else { continue }
                result.insert(String(cString: ptr))
            }
            return result
        }
    }

    func indexedAttachmentIDs(accountID: String) -> [MessageHeader.ID: Set<String>] {
        withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT message_id, attachment_id FROM attachment_search
                WHERE account_id = ?;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            var result: [MessageHeader.ID: Set<String>] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let msgPtr = sqlite3_column_text(stmt, 0),
                      let attPtr = sqlite3_column_text(stmt, 1)
                else { continue }
                result[String(cString: msgPtr), default: []].insert(String(cString: attPtr))
            }
            return result
        }
    }

    func matchingAttachmentMessageIDs(
        _ query: SearchQuery,
        accountID: String
    ) -> Set<MessageHeader.ID> {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsQueries = Self.ftsQueries(for: text)
        guard !ftsQueries.isEmpty else { return [] }
        return withReadConnection { connection in
            var result = Set<MessageHeader.ID>()
            for ftsQuery in ftsQueries {
                var stmt: OpaquePointer?
                let sql = """
                    SELECT DISTINCT message_id FROM attachment_search
                    WHERE attachment_search MATCH ?
                      AND account_id = ?;
                """
                guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_text(stmt, 1, ftsQuery, -1, Self.transient)
                sqlite3_bind_text(stmt, 2, accountID, -1, Self.transient)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let ptr = sqlite3_column_text(stmt, 0) else { continue }
                    result.insert(String(cString: ptr))
                }
            }
            return result
        }
    }

    /// Returns the matched attachment name for each given message whose hit
    /// came from `attachment_search` alone — messages that also match
    /// `message_search` for the same text are excluded (ADR-0078 §5). The name
    /// is deterministic: lowest by case-insensitive name, then attachment_id.
    func attachmentMatchNames(
        _ query: SearchQuery,
        accountID: String,
        messageIDs: [MessageHeader.ID]
    ) -> [MessageHeader.ID: String] {
        guard !messageIDs.isEmpty else { return [:] }
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsQueries = Self.ftsQueries(for: text)
        guard !ftsQueries.isEmpty else { return [:] }
        return withReadConnection { connection in
            var result: [MessageHeader.ID: String] = [:]
            for ftsQuery in ftsQueries {
                try? forEachMessageIDChunk(messageIDs) { chunk in
                    let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                    var stmt: OpaquePointer?
                    let sql = """
                        SELECT a.message_id, a.name FROM attachment_search a
                        WHERE attachment_search MATCH ?
                          AND a.account_id = ?
                          AND a.message_id IN (\(placeholders))
                          AND NOT EXISTS (
                              SELECT 1 FROM message_search m
                              WHERE m.account_id = a.account_id
                                AND m.message_id = a.message_id
                                AND message_search MATCH ?
                          )
                        ORDER BY a.name COLLATE NOCASE, a.attachment_id;
                    """
                    guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return }
                    defer { sqlite3_finalize(stmt) }
                    var index: Int32 = 1
                    sqlite3_bind_text(stmt, index, ftsQuery, -1, Self.transient)
                    index += 1
                    sqlite3_bind_text(stmt, index, accountID, -1, Self.transient)
                    index += 1
                    for id in chunk {
                        sqlite3_bind_text(stmt, index, id, -1, Self.transient)
                        index += 1
                    }
                    sqlite3_bind_text(stmt, index, ftsQuery, -1, Self.transient)
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        guard let idPtr = sqlite3_column_text(stmt, 0),
                              let namePtr = sqlite3_column_text(stmt, 1)
                        else { continue }
                        let messageID = String(cString: idPtr)
                        if result[messageID] == nil {
                            result[messageID] = String(cString: namePtr)
                        }
                    }
                }
            }
            return result
        }
    }

    func indexedAttachmentTexts(
        accountID: String,
        messageID: MessageHeader.ID
    ) -> [LocalIndexedAttachmentText] {
        withReadConnection { connection in
            var stmt: OpaquePointer?
            let sql = """
                SELECT message_id, folder_id, attachment_id, name, content
                FROM attachment_search
                WHERE account_id = ?
                  AND message_id = ?
                ORDER BY name COLLATE NOCASE, attachment_id;
            """
            guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
            sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)

            var results: [LocalIndexedAttachmentText] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let msgPtr = sqlite3_column_text(stmt, 0),
                      let folderPtr = sqlite3_column_text(stmt, 1),
                      let attPtr = sqlite3_column_text(stmt, 2),
                      let namePtr = sqlite3_column_text(stmt, 3),
                      let contentPtr = sqlite3_column_text(stmt, 4)
                else { continue }
                results.append(
                    LocalIndexedAttachmentText(
                        messageID: String(cString: msgPtr),
                        folderID: String(cString: folderPtr),
                        attachmentID: String(cString: attPtr),
                        filename: String(cString: namePtr),
                        text: String(cString: contentPtr)
                    )
                )
            }
            return results
        }
    }

    func searchIndexedAttachments(
        accountID: String,
        query: String,
        excludedFolderIDs: Set<Folder.ID>,
        limit: Int
    ) -> [LocalIndexedAttachmentText] {
        searchIndexedAttachments(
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
    ) -> [LocalIndexedAttachmentText] {
        searchIndexedAttachments(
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
    ) -> [LocalIndexedAttachmentText] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsQueries = Self.ftsQueries(for: trimmed)
        let boundedLimit = min(max(1, limit), 25)
        guard !ftsQueries.isEmpty else { return [] }

        let effectiveAllowedMessageIDs: Set<MessageHeader.ID>?
        if let allowedMessageIDs {
            let filtered = allowedMessageIDs.subtracting(excludedMessageIDs)
            guard !filtered.isEmpty else { return [] }
            effectiveAllowedMessageIDs = filtered
        } else {
            effectiveAllowedMessageIDs = nil
        }

        let sortedExcludedFolders = excludedFolderIDs.sorted()
        let folderClause = allowedFolderID == nil ? "" : " AND folder_id = ?"
        let exclusionClause = if sortedExcludedFolders.isEmpty {
            ""
        } else {
            " AND folder_id NOT IN (\(Array(repeating: "?", count: sortedExcludedFolders.count).joined(separator: ", ")))"
        }

        // Apply SQL `message_id NOT IN (...)` directly when small enough to stay safely under
        // SQLite's bind-parameter limit; for larger Trash/Spam sets, stream without SQL LIMIT
        // and skip excluded message IDs in the cursor loop so excluded rows never exhaust `limit`.
        let inlineExcludedMessageIDs: [MessageHeader.ID] =
            effectiveAllowedMessageIDs == nil && excludedMessageIDs.count <= 400
                ? excludedMessageIDs.sorted()
                : []
        let useSQLLimit = effectiveAllowedMessageIDs != nil
            || excludedMessageIDs.isEmpty
            || !inlineExcludedMessageIDs.isEmpty
        let excludedMessageClause = if inlineExcludedMessageIDs.isEmpty {
            ""
        } else {
            " AND message_id NOT IN (\(Array(repeating: "?", count: inlineExcludedMessageIDs.count).joined(separator: ", ")))"
        }

        let messageChunks: [[MessageHeader.ID]?]
        if let effectiveAllowedMessageIDs {
            let sortedIDs = effectiveAllowedMessageIDs.sorted()
            let chunkSize = 400
            var chunks: [[MessageHeader.ID]?] = []
            var start = 0
            while start < sortedIDs.count {
                let end = min(start + chunkSize, sortedIDs.count)
                chunks.append(Array(sortedIDs[start ..< end]))
                start = end
            }
            messageChunks = chunks
        } else {
            messageChunks = [nil]
        }

        return withReadConnection { connection in
            var results: [LocalIndexedAttachmentText] = []
            var seenKeys = Set<String>()
            for chunk in messageChunks {
                let messageClause = if let chunk {
                    " AND message_id IN (\(Array(repeating: "?", count: chunk.count).joined(separator: ", ")))"
                } else {
                    ""
                }
                let limitClause = useSQLLimit ? "\n                        LIMIT ?" : ""
                for ftsQuery in ftsQueries {
                    var stmt: OpaquePointer?
                    let sql = """
                        SELECT message_id, folder_id, attachment_id, name, content
                        FROM attachment_search
                        WHERE attachment_search MATCH ?
                          AND account_id = ?\(folderClause)\(exclusionClause)\(excludedMessageClause)\(messageClause)
                        ORDER BY name COLLATE NOCASE, message_id, attachment_id\(limitClause);
                    """
                    guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
                    defer { sqlite3_finalize(stmt) }
                    var bindIndex: Int32 = 1
                    sqlite3_bind_text(stmt, bindIndex, ftsQuery, -1, Self.transient)
                    bindIndex += 1
                    sqlite3_bind_text(stmt, bindIndex, accountID, -1, Self.transient)
                    bindIndex += 1
                    if let allowedFolderID {
                        sqlite3_bind_text(stmt, bindIndex, allowedFolderID, -1, Self.transient)
                        bindIndex += 1
                    }
                    for folderID in sortedExcludedFolders {
                        sqlite3_bind_text(stmt, bindIndex, folderID, -1, Self.transient)
                        bindIndex += 1
                    }
                    for excludedMessageID in inlineExcludedMessageIDs {
                        sqlite3_bind_text(stmt, bindIndex, excludedMessageID, -1, Self.transient)
                        bindIndex += 1
                    }
                    if let chunk {
                        for messageID in chunk {
                            sqlite3_bind_text(stmt, bindIndex, messageID, -1, Self.transient)
                            bindIndex += 1
                        }
                    }
                    if useSQLLimit {
                        sqlite3_bind_int64(stmt, bindIndex, Int64(boundedLimit))
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        guard let msgPtr = sqlite3_column_text(stmt, 0),
                              let folderPtr = sqlite3_column_text(stmt, 1),
                              let attPtr = sqlite3_column_text(stmt, 2),
                              let namePtr = sqlite3_column_text(stmt, 3),
                              let contentPtr = sqlite3_column_text(stmt, 4)
                        else { continue }
                        let folderID = String(cString: folderPtr)
                        let messageID = String(cString: msgPtr)
                        if excludedMessageIDs.contains(messageID) { continue }
                        let attachmentID = String(cString: attPtr)
                        let dedupeKey = "\(messageID)|\(attachmentID)"
                        guard seenKeys.insert(dedupeKey).inserted else { continue }
                        results.append(
                            LocalIndexedAttachmentText(
                                messageID: messageID,
                                folderID: folderID,
                                attachmentID: attachmentID,
                                filename: String(cString: namePtr),
                                text: String(cString: contentPtr)
                            )
                        )
                        if messageChunks.count == 1, results.count >= boundedLimit {
                            return results
                        }
                    }
                }
            }
            if messageChunks.count > 1 {
                results.sort { lhs, rhs in
                    let cmp = lhs.filename.localizedCaseInsensitiveCompare(rhs.filename)
                    if cmp != .orderedSame { return cmp == .orderedAscending }
                    if lhs.messageID != rhs.messageID { return lhs.messageID < rhs.messageID }
                    return lhs.attachmentID < rhs.attachmentID
                }
            }
            return Array(results.prefix(boundedLimit))
        }
    }

    // MARK: Private helpers

    /// Reads `PRAGMA user_version` and brings the schema up to date:
    /// - 0 (fresh database): create the schema and stamp `currentSchemaVersion`.
    /// - equal to `currentSchemaVersion`: nothing to do.
    /// - older: migrate search, byte provenance and reply-identifier metadata in order.
    /// - newer: refuse to open so we never write with an outdated layout.
    private func migrateIfNeeded() throws {
        let version = userVersion()
        if version <= currentSchemaVersion { recoverFromReplacedKey(schemaVersion: version) }
        switch version {
        case 0:
            // Fresh database: create everything and record the schema version.
            try createSchema()
            try execSQL("PRAGMA user_version = \(currentSchemaVersion);")
        case currentSchemaVersion:
            // Up to date.
            break
        case 1 ..< currentSchemaVersion:
            // Each migration step and its `user_version` bump run in one
            // transaction (PRAGMA user_version is transactional in SQLite), so a
            // crash mid-backfill can never leave a partially-built search index
            // recorded at the new version — the step re-runs cleanly on reopen.
            if version < 2 {
                try inTransaction {
                    try migrateV1ToV2()
                    try execSQL("PRAGMA user_version = 2;")
                }
            }
            if version < 3 {
                try inTransaction {
                    try migrateV2ToV3()
                    try execSQL("PRAGMA user_version = 3;")
                }
            }
            if version < 4 {
                try inTransaction {
                    try execSQL("ALTER TABLE message_bodies ADD COLUMN original_bytes INTEGER NOT NULL DEFAULT 0;")
                    try execSQL("PRAGMA user_version = 4;")
                }
            }
            if version < 5 {
                try inTransaction {
                    try createConversationSchema()
                    try rebuildConversationLinks()
                    try execSQL("PRAGMA user_version = 5;")
                }
            }
            if version < 6 {
                // ADR-0078: the attachment index starts empty on migration;
                // the indexer repopulates it from already-cached sources.
                try inTransaction {
                    try createAttachmentSearchSchema()
                    try execSQL("PRAGMA user_version = 6;")
                }
            }
            if version < 7 {
                try inTransaction {
                    try execSQL("ALTER TABLE folder_sync_state ADD COLUMN next_page_token TEXT;")
                    try createIMAPPageSchema()
                    try execSQL("PRAGMA user_version = 7;")
                }
            }
            if version < 8 {
                try inTransaction {
                    try createIMAPLegacyImportSchema()
                    try execSQL("PRAGMA user_version = 8;")
                }
            }
            if version < 9 {
                try inTransaction {
                    try createLegacyIMAPAttachmentHeaderIndex()
                    try execSQL("PRAGMA user_version = 9;")
                }
            }
            if version < 10 {
                try inTransaction {
                    try createIMAPRecoverySchema()
                    try execSQL("PRAGMA user_version = 10;")
                }
            }
            if version < 11 {
                try inTransaction {
                    try migrateV10ToV11()
                    try execSQL("PRAGMA user_version = 11;")
                }
            }
            if version < 12 {
                try inTransaction {
                    try migrateV11ToV12()
                    try execSQL("PRAGMA user_version = 12;")
                }
            }
        default:
            // version > currentSchemaVersion: written by a newer build.
            throw SyncStoreError.unknownSchemaVersion(
                found: version, supported: currentSchemaVersion
            )
        }
    }

    private func userVersion() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func createSchema() throws {
        // Wrap the DDL in a transaction so a crash cannot leave a half-created
        // schema that would then mismatch `user_version`.
        try inTransaction {
            try createSchemaDDL()
            try createConversationSchema()
            try createAttachmentSearchSchema()
            try createIMAPPageSchema()
            try createIMAPLegacyImportSchema()
            try createIMAPAttachmentHeaderIndex()
            try createIMAPRecoverySchema()
            try createSearchIndexSchema()
        }
    }

    private func createIMAPRecoverySchema() throws {
        try execSQL("""
            CREATE TABLE IF NOT EXISTS imap_legacy_recovery (
                account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                folder_id TEXT NOT NULL,
                message_id TEXT NOT NULL,
                header_json TEXT,
                uid_validity INTEGER,
                header_confirmed INTEGER NOT NULL DEFAULT 0,
                source_confirmed INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (account_id, message_id)
            );
            CREATE INDEX IF NOT EXISTS idx_imap_recovery_folder ON imap_legacy_recovery(account_id, folder_id, header_confirmed);
        """)
    }

    /// Runs `body` inside a single `BEGIN IMMEDIATE` … `COMMIT`, rolling back on
    /// any thrown error so the database is never left in a partial state.
    private func inTransaction(_ body: () throws -> Void) throws {
        try execSQL("BEGIN IMMEDIATE;")
        do {
            try body()
        } catch {
            try? execSQL("ROLLBACK;")
            throw error
        }
        try execSQL("COMMIT;")
    }

    private func createSchemaDDL() throws {
        try execSQL("""
            CREATE TABLE IF NOT EXISTS accounts (
                id         TEXT PRIMARY KEY,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS folder_sync_state (
                account_id      TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                folder_id       TEXT NOT NULL,
                uid_validity    INTEGER,
                highest_mod_seq INTEGER,
                uid_next        INTEGER,
                last_sync_date  INTEGER,
                sync_tier       INTEGER NOT NULL DEFAULT 0,
                next_page_token TEXT,
                PRIMARY KEY (account_id, folder_id)
            );

            CREATE TABLE IF NOT EXISTS message_headers (
                account_id      TEXT    NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                folder_id       TEXT    NOT NULL,
                uid             INTEGER NOT NULL,
                message_id      TEXT    NOT NULL,
                date_ts         INTEGER NOT NULL,
                is_dirty        INTEGER NOT NULL DEFAULT 0,
                has_attachments INTEGER NOT NULL DEFAULT 0,
                header_json     BLOB    NOT NULL,
                PRIMARY KEY (account_id, folder_id, uid)
            );
            CREATE INDEX IF NOT EXISTS idx_msg_message_id
                ON message_headers (account_id, message_id);
            CREATE INDEX IF NOT EXISTS idx_msg_date
                ON message_headers (account_id, folder_id, date_ts DESC);

            CREATE TABLE IF NOT EXISTS message_bodies (
                account_id  TEXT    NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                message_id  TEXT    NOT NULL,
                raw_source  BLOB    NOT NULL,
                fetched_at  INTEGER NOT NULL,
                size_bytes  INTEGER NOT NULL,
                original_bytes INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (account_id, message_id)
            );
        """)
        try createSearchSchema()
    }

    private func createIMAPPageSchema() throws {
        try execSQL("""
        CREATE TABLE IF NOT EXISTS imap_page_windows (
            account_id TEXT NOT NULL,
            folder_id TEXT NOT NULL,
            page_key TEXT NOT NULL,
            uid INTEGER NOT NULL,
            PRIMARY KEY (account_id, folder_id, page_key, uid),
            FOREIGN KEY (account_id, folder_id)
                REFERENCES folder_sync_state(account_id, folder_id) ON DELETE CASCADE,
            FOREIGN KEY (account_id, folder_id, uid)
                REFERENCES message_headers(account_id, folder_id, uid) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_imap_window_header
            ON imap_page_windows(account_id, folder_id, uid);
        """)
    }

    private func createIMAPAttachmentHeaderIndex() throws {
        try execSQL("""
        CREATE INDEX IF NOT EXISTS idx_imap_attachment_headers
            ON message_headers(account_id, folder_id, has_attachments);
        """)
    }

    private func createLegacyIMAPAttachmentHeaderIndex() throws {
        if hasColumn("has_attachments", in: "message_headers") {
            try createIMAPAttachmentHeaderIndex()
        } else {
            try execSQL("""
            CREATE INDEX IF NOT EXISTS idx_imap_attachment_headers
                ON message_headers(account_id, folder_id, json_extract(CAST(header_json AS TEXT), '$.hasAttachments'));
            """)
        }
    }

    private func createIMAPLegacyImportSchema() throws {
        try execSQL("""
        CREATE TABLE IF NOT EXISTS imap_legacy_imports (
            account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            folder_id TEXT NOT NULL,
            PRIMARY KEY (account_id, folder_id)
        );
        """)
    }

    private func createSearchSchema() throws {
        try execSQL("""
            CREATE VIRTUAL TABLE IF NOT EXISTS message_search USING fts5(
                account_id UNINDEXED,
                message_id UNINDEXED,
                folder_id UNINDEXED,
                subject,
                snippet,
                participants,
                body,
                subject_normalized,
                snippet_normalized,
                participants_normalized,
                body_normalized
            );
        """)
    }

    /// Second FTS5 table for opt-in attachment text (ADR-0078 §4). Rows are
    /// keyed by message so every message/folder/account purge path can cascade.
    private func createAttachmentSearchSchema() throws {
        try execSQL("""
            CREATE VIRTUAL TABLE IF NOT EXISTS attachment_search USING fts5(
                account_id UNINDEXED,
                message_id UNINDEXED,
                folder_id UNINDEXED,
                attachment_id UNINDEXED,
                name,
                content,
                content_normalized
            );
        """)
    }

    /// Indexed lookup table mapping `(account_id, message_id)` to the FTS5
    /// `message_search.rowid` so upserts, flag-only checks, body reads, and
    /// deletes target FTS5 by `rowid` in O(log N) instead of linearly scanning
    /// the `UNINDEXED` FTS5 columns, plus a partial covering index on dirty
    /// headers so `dirtyMessageIDs(accountID:)` never scans clean rows.
    private func createSearchIndexSchema() throws {
        try execSQL("""
            CREATE TABLE IF NOT EXISTS message_search_index (
                account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
                message_id TEXT NOT NULL,
                folder_id  TEXT NOT NULL,
                fts_rowid  INTEGER NOT NULL,
                PRIMARY KEY (account_id, message_id)
            );
            CREATE INDEX IF NOT EXISTS idx_message_search_folder
                ON message_search_index (account_id, folder_id);
            CREATE INDEX IF NOT EXISTS idx_msg_dirty
                ON message_headers (account_id, message_id)
                WHERE is_dirty = 1;
        """)
    }

    private func migrateV1ToV2() throws {
        try createSearchSchema()
        try rebuildSearchRowsFromStoredMessages()
    }

    private func migrateV2ToV3() throws {
        try execSQL("DROP TABLE IF EXISTS message_search;")
        try createSearchSchema()
        try rebuildSearchRowsFromStoredMessages()
    }

    private func migrateV10ToV11() throws {
        try createSearchIndexSchema()
        try execSQL("""
            INSERT OR REPLACE INTO message_search_index (account_id, message_id, folder_id, fts_rowid)
            SELECT m.account_id, m.message_id, m.folder_id, m.rowid
            FROM message_search m
            JOIN accounts a ON a.id = m.account_id
            ORDER BY m.rowid ASC;
        """)
        // If an older DB accumulated duplicate or orphaned FTS rows, prune the
        // superseded rowids so message_search and message_search_index stay 1:1.
        let ftsCount = countRows("SELECT COUNT(*) FROM message_search;", bindings: [])
        let indexCount = countRows("SELECT COUNT(*) FROM message_search_index;", bindings: [])
        if ftsCount != indexCount {
            var stmt: OpaquePointer?
            let sql = """
                SELECT rowid FROM message_search
                WHERE rowid NOT IN (SELECT fts_rowid FROM message_search_index);
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SyncStoreError.prepareFailed(errMsg())
            }
            defer { sqlite3_finalize(stmt) }
            var staleRowIDs: [Int64] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                staleRowIDs.append(sqlite3_column_int64(stmt, 0))
            }
            try deleteSearchRowsByRowIDs(staleRowIDs)
        }
    }

    private struct HeaderAttachmentsProjection: Decodable {
        let hasAttachments: Bool?
    }

    /// Adds the materialized `has_attachments` column on `message_headers`,
    /// backfills it from plaintext or `BRV1`-encrypted `header_json`, and
    /// replaces the legacy `json_extract` expression index with a composite
    /// column index so encrypted header blobs remain selectively queryable.
    private func migrateV11ToV12() throws {
        if !hasColumn("has_attachments", in: "message_headers") {
            try execSQL("ALTER TABLE message_headers ADD COLUMN has_attachments INTEGER NOT NULL DEFAULT 0;")
        }

        var selectStmt: OpaquePointer?
        let selectSQL = "SELECT account_id, folder_id, uid, header_json FROM message_headers;"
        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(selectStmt) }

        var updates: [(accountID: String, folderID: String, uid: Int64, hasAttachments: Int64)] = []
        var step = sqlite3_step(selectStmt)
        while step == SQLITE_ROW {
            guard let accountPtr = sqlite3_column_text(selectStmt, 0),
                  let folderPtr = sqlite3_column_text(selectStmt, 1),
                  let bytes = sqlite3_column_blob(selectStmt, 3)
            else {
                step = sqlite3_step(selectStmt)
                continue
            }
            let accountID = String(cString: accountPtr)
            let folderID = String(cString: folderPtr)
            let uid = sqlite3_column_int64(selectStmt, 2)
            let stored = Data(bytes: bytes, count: Int(sqlite3_column_bytes(selectStmt, 3)))
            let plaintext = try openBlob(stored)
            let hasAttachments = (try? Self.decoder.decode(HeaderAttachmentsProjection.self, from: plaintext))?
                .hasAttachments ?? false
            updates.append((accountID, folderID, uid, hasAttachments ? 1 : 0))
            step = sqlite3_step(selectStmt)
        }
        guard step == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }

        var updateStmt: OpaquePointer?
        let updateSQL = """
            UPDATE message_headers
            SET has_attachments = ?
            WHERE account_id = ? AND folder_id = ? AND uid = ?;
        """
        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(updateStmt) }

        for entry in updates {
            sqlite3_bind_int64(updateStmt, 1, entry.hasAttachments)
            sqlite3_bind_text(updateStmt, 2, entry.accountID, -1, Self.transient)
            sqlite3_bind_text(updateStmt, 3, entry.folderID, -1, Self.transient)
            sqlite3_bind_int64(updateStmt, 4, entry.uid)
            let updateStep = sqlite3_step(updateStmt)
            sqlite3_reset(updateStmt)
            sqlite3_clear_bindings(updateStmt)
            guard updateStep == SQLITE_DONE else {
                throw SyncStoreError.executeFailed(errMsg())
            }
        }

        try execSQL("DROP INDEX IF EXISTS idx_imap_attachment_headers;")
        try createIMAPAttachmentHeaderIndex()
    }

    private func hasColumn(_ columnName: String, in tableName: String) -> Bool {
        var stmt: OpaquePointer?
        let sql = "PRAGMA table_info(\(tableName));"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 1), String(cString: ptr) == columnName {
                return true
            }
        }
        return false
    }

    private func rebuildSearchRowsFromStoredMessages() throws {
        // Runs during v1->v2 and v2->v3 on a freshly created empty message_search
        // table before message_search_index exists (v11 backfills it afterward).
        let rows = storedHeaderRows()
        let insertStmt = try prepareSearchInsertStatement()
        defer { sqlite3_finalize(insertStmt) }
        let bodyStmt = try prepareBodyForSearchStatement()
        defer { sqlite3_finalize(bodyStmt) }
        var seen = Set<String>()
        for row in rows {
            guard seen.insert("\(row.accountID)\u{0}\(row.header.id)").inserted else { continue }
            _ = try insertFTSRow(
                row.header,
                accountID: row.accountID,
                bodyText: bodyTextForSearch(
                    accountID: row.accountID,
                    messageID: row.header.id,
                    statement: bodyStmt
                ),
                statement: insertStmt
            )
        }
    }

    private func storedHeaderRows() -> [(accountID: String, header: MessageHeader)] {
        var stmt: OpaquePointer?
        let sql = "SELECT account_id, header_json FROM message_headers;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        var rows: [(String, MessageHeader)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let accountPtr = sqlite3_column_text(stmt, 0),
                  let bytes = sqlite3_column_blob(stmt, 1)
            else { continue }
            let accountID = String(cString: accountPtr)
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            guard let header = try? decodeStoredHeader(data) else {
                continue
            }
            rows.append((accountID, header))
        }
        return rows
    }

    private func header(accountID: String, messageID: MessageHeader.ID) -> MessageHeader? {
        var stmt: OpaquePointer?
        let sql = """
            SELECT header_json FROM message_headers
            WHERE account_id = ? AND message_id = ?
            LIMIT 1;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let bytes = sqlite3_column_blob(stmt, 0)
        else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        return try? decodeStoredHeader(data)
    }

    private func prepareStoredHeaderRowStatement() throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        let sql = """
            SELECT message_id, header_json, is_dirty FROM message_headers
            WHERE account_id = ? AND folder_id = ? AND uid = ?
            LIMIT 1;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        return stmt
    }

    private func storedHeaderRow(
        accountID: String,
        folderID: String,
        uid: Int
    ) -> (messageID: MessageHeader.ID, headerJSON: Data?, isDirty: Bool)? {
        guard let stmt = try? prepareStoredHeaderRowStatement() else { return nil }
        defer { sqlite3_finalize(stmt) }
        return storedHeaderRow(accountID: accountID, folderID: folderID, uid: uid, statement: stmt)
    }

    private func storedHeaderRow(
        accountID: String,
        folderID: String,
        uid: Int,
        statement stmt: OpaquePointer?
    ) -> (messageID: MessageHeader.ID, headerJSON: Data?, isDirty: Bool)? {
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
        sqlite3_bind_int64(stmt, 3, Int64(uid))
        let result: (messageID: MessageHeader.ID, headerJSON: Data?, isDirty: Bool)?
        if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
            let json: Data?
            if let bytes = sqlite3_column_blob(stmt, 1) {
                json = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            } else {
                json = nil
            }
            let isDirty = sqlite3_column_int(stmt, 2) != 0
            result = (String(cString: ptr), json, isDirty)
        } else {
            result = nil
        }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return result
    }

    private func headersUnlocked(
        accountID: String,
        folderID: String,
        limit: Int,
        offset: Int
    ) -> [MessageHeader] {
        var stmt: OpaquePointer?
        let sql = """
            SELECT header_json FROM message_headers
            WHERE account_id = ? AND folder_id = ?
            ORDER BY date_ts DESC, uid DESC
            LIMIT ? OFFSET ?;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
        sqlite3_bind_int64(stmt, 3, Int64(limit))
        sqlite3_bind_int64(stmt, 4, Int64(offset))

        var result: [MessageHeader] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let bytes = sqlite3_column_blob(stmt, 0) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            if let header = try? decodeStoredHeader(data) {
                result.append(header)
            }
        }
        return result
    }

    private func headersUnlockedThrowing(
        accountID: String,
        folderID: String,
        limit: Int,
        offset: Int
    ) throws -> [MessageHeader] {
        var stmt: OpaquePointer?
        let sql = """
            SELECT header_json FROM message_headers
            WHERE account_id = ? AND folder_id = ?
            ORDER BY date_ts DESC, uid DESC
            LIMIT ? OFFSET ?;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
        sqlite3_bind_int64(stmt, 3, Int64(limit))
        sqlite3_bind_int64(stmt, 4, Int64(offset))

        var result: [MessageHeader] = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            guard let bytes = sqlite3_column_blob(stmt, 0) else {
                throw SyncStoreError.executeFailed("Missing header bytes")
            }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            try result.append(decodeStoredHeader(data))
            step = sqlite3_step(stmt)
        }
        guard step == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }
        return result
    }

    private func prepareBodyForSearchStatement() throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        let sql = """
            SELECT raw_source FROM message_bodies
            WHERE account_id = ? AND message_id = ?
            LIMIT 1;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        return stmt
    }

    private func bodyTextForSearch(
        accountID: String,
        messageID: MessageHeader.ID,
        statement stmt: OpaquePointer?
    ) -> String? {
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
        let rawData: Data?
        if sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) {
            rawData = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
        } else {
            rawData = nil
        }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        guard let rawData, let plaintext = try? openBlob(rawData) else { return nil }
        return Self.searchableBodyText(from: plaintext, messageID: messageID)
    }

    private struct SearchRowStatements {
        let lookupIndex: OpaquePointer?
        let existsByRowID: OpaquePointer?
        let readBodyByRowID: OpaquePointer?
        let deleteFTSByRowID: OpaquePointer?
        let insertFTS: OpaquePointer?
        let upsertIndex: OpaquePointer?

        func finalize() {
            sqlite3_finalize(lookupIndex)
            sqlite3_finalize(existsByRowID)
            sqlite3_finalize(readBodyByRowID)
            sqlite3_finalize(deleteFTSByRowID)
            sqlite3_finalize(insertFTS)
            sqlite3_finalize(upsertIndex)
        }
    }

    private func prepareSearchInsertStatement() throws -> OpaquePointer? {
        var insert: OpaquePointer?
        let insertSQL = """
            INSERT INTO message_search
                (
                    account_id,
                    message_id,
                    folder_id,
                    subject,
                    snippet,
                    participants,
                    body,
                    subject_normalized,
                    snippet_normalized,
                    participants_normalized,
                    body_normalized
                )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(db, insertSQL, -1, &insert, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        return insert
    }

    /// Prepared statements that look up, read, and rewrite `message_search` rows
    /// via `message_search_index.fts_rowid` in O(log N) instead of scanning
    /// `UNINDEXED` FTS5 columns.
    private func prepareSearchRowStatements() throws -> SearchRowStatements {
        var lookupIndex: OpaquePointer?
        var existsByRowID: OpaquePointer?
        var readBodyByRowID: OpaquePointer?
        var deleteFTSByRowID: OpaquePointer?
        var insertFTS: OpaquePointer?
        var upsertIndex: OpaquePointer?

        func cleanUp() {
            sqlite3_finalize(lookupIndex)
            sqlite3_finalize(existsByRowID)
            sqlite3_finalize(readBodyByRowID)
            sqlite3_finalize(deleteFTSByRowID)
            sqlite3_finalize(insertFTS)
            sqlite3_finalize(upsertIndex)
        }

        guard sqlite3_prepare_v2(
            db,
            "SELECT fts_rowid FROM message_search_index WHERE account_id = ? AND message_id = ? LIMIT 1;",
            -1, &lookupIndex, nil
        ) == SQLITE_OK else {
            cleanUp()
            throw SyncStoreError.prepareFailed(errMsg())
        }
        guard sqlite3_prepare_v2(
            db,
            "SELECT 1 FROM message_search WHERE rowid = ? LIMIT 1;",
            -1, &existsByRowID, nil
        ) == SQLITE_OK else {
            cleanUp()
            throw SyncStoreError.prepareFailed(errMsg())
        }
        guard sqlite3_prepare_v2(
            db,
            "SELECT body FROM message_search WHERE rowid = ? LIMIT 1;",
            -1, &readBodyByRowID, nil
        ) == SQLITE_OK else {
            cleanUp()
            throw SyncStoreError.prepareFailed(errMsg())
        }
        guard sqlite3_prepare_v2(
            db,
            "DELETE FROM message_search WHERE rowid = ?;",
            -1, &deleteFTSByRowID, nil
        ) == SQLITE_OK else {
            cleanUp()
            throw SyncStoreError.prepareFailed(errMsg())
        }
        do {
            insertFTS = try prepareSearchInsertStatement()
        } catch {
            cleanUp()
            throw error
        }
        let upsertIndexSQL = """
            INSERT INTO message_search_index (account_id, message_id, folder_id, fts_rowid)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(account_id, message_id) DO UPDATE SET
                folder_id = excluded.folder_id,
                fts_rowid = excluded.fts_rowid;
        """
        guard sqlite3_prepare_v2(db, upsertIndexSQL, -1, &upsertIndex, nil) == SQLITE_OK else {
            cleanUp()
            throw SyncStoreError.prepareFailed(errMsg())
        }
        return SearchRowStatements(
            lookupIndex: lookupIndex,
            existsByRowID: existsByRowID,
            readBodyByRowID: readBodyByRowID,
            deleteFTSByRowID: deleteFTSByRowID,
            insertFTS: insertFTS,
            upsertIndex: upsertIndex
        )
    }

    private func searchRowID(
        accountID: String,
        messageID: MessageHeader.ID,
        statements: SearchRowStatements
    ) -> Int64? {
        let stmt = statements.lookupIndex
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, messageID, -1, Self.transient)
        let rowID: Int64? = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return rowID
    }

    private func searchRowExists(ftsRowID: Int64, statements: SearchRowStatements) -> Bool {
        let stmt = statements.existsByRowID
        sqlite3_bind_int64(stmt, 1, ftsRowID)
        let exists = sqlite3_step(stmt) == SQLITE_ROW
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return exists
    }

    /// Returns the already-indexed body text from `message_search.body` via
    /// O(log N) rowid lookup, or `nil` if the FTS row does not exist.
    private func existingSearchBodyText(ftsRowID: Int64, statements: SearchRowStatements) -> String? {
        let stmt = statements.readBodyByRowID
        sqlite3_bind_int64(stmt, 1, ftsRowID)
        let body: String?
        if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
            body = String(cString: ptr)
        } else {
            body = nil
        }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return body
    }

    private func insertFTSRow(
        _ header: MessageHeader,
        accountID: String,
        bodyText: String?,
        statement stmt: OpaquePointer?
    ) throws -> Int64 {
        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, header.id, -1, Self.transient)
        sqlite3_bind_text(stmt, 3, header.folderID, -1, Self.transient)
        let participants = Self.participantSearchText(for: header)
        let body = bodyText ?? ""
        sqlite3_bind_text(stmt, 4, header.subject, -1, Self.transient)
        sqlite3_bind_text(stmt, 5, header.snippet, -1, Self.transient)
        sqlite3_bind_text(stmt, 6, participants, -1, Self.transient)
        sqlite3_bind_text(stmt, 7, body, -1, Self.transient)
        sqlite3_bind_text(stmt, 8, Self.normalizedSearchText(header.subject), -1, Self.transient)
        sqlite3_bind_text(stmt, 9, Self.normalizedSearchText(header.snippet), -1, Self.transient)
        sqlite3_bind_text(stmt, 10, Self.normalizedSearchText(participants), -1, Self.transient)
        sqlite3_bind_text(stmt, 11, Self.normalizedSearchText(body), -1, Self.transient)
        let step = sqlite3_step(stmt)
        let rowID = sqlite3_last_insert_rowid(db)
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        guard step == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }
        return rowID
    }

    private func upsertSearchRow(
        _ header: MessageHeader,
        accountID: String,
        bodyText: String?
    ) throws {
        let statements = try prepareSearchRowStatements()
        defer { statements.finalize() }
        try upsertSearchRow(header, accountID: accountID, bodyText: bodyText, statements: statements)
    }

    private func upsertSearchRow(
        _ header: MessageHeader,
        accountID: String,
        bodyText: String?,
        existingRowID: Int64?? = nil,
        statements: SearchRowStatements
    ) throws {
        let priorRowID: Int64?
        if let known = existingRowID {
            priorRowID = known
        } else {
            priorRowID = searchRowID(accountID: accountID, messageID: header.id, statements: statements)
        }
        if let priorRowID {
            sqlite3_bind_int64(statements.deleteFTSByRowID, 1, priorRowID)
            let deleteStep = sqlite3_step(statements.deleteFTSByRowID)
            sqlite3_reset(statements.deleteFTSByRowID)
            sqlite3_clear_bindings(statements.deleteFTSByRowID)
            guard deleteStep == SQLITE_DONE else {
                throw SyncStoreError.executeFailed(errMsg())
            }
        }

        let newRowID = try insertFTSRow(
            header,
            accountID: accountID,
            bodyText: bodyText,
            statement: statements.insertFTS
        )

        sqlite3_bind_text(statements.upsertIndex, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(statements.upsertIndex, 2, header.id, -1, Self.transient)
        sqlite3_bind_text(statements.upsertIndex, 3, header.folderID, -1, Self.transient)
        sqlite3_bind_int64(statements.upsertIndex, 4, newRowID)
        let indexStep = sqlite3_step(statements.upsertIndex)
        sqlite3_reset(statements.upsertIndex)
        sqlite3_clear_bindings(statements.upsertIndex)
        guard indexStep == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }
    }

    /// True when `stored` and `updated` would produce identical
    /// `message_search` and `conversation_links` rows — i.e. the upsert only
    /// touched fields the indexes don't read (read/flag state, labels,
    /// attachment markers). The search row additionally carries body text,
    /// but that text is preserved from the existing row rather than derived
    /// from the header, so it does not participate in this comparison.
    private static func hasSameIndexedContent(_ stored: MessageHeader, _ updated: MessageHeader) -> Bool {
        stored.id == updated.id
            && stored.folderID == updated.folderID
            && stored.subject == updated.subject
            && stored.snippet == updated.snippet
            && stored.from == updated.from
            && stored.to == updated.to
            && stored.cc == updated.cc
            && stored.bcc == updated.bcc
            && stored.messageID == updated.messageID
            && stored.threadID == updated.threadID
            && stored.inReplyTo == updated.inReplyTo
            && stored.references == updated.references
    }

    private func deleteSearchRows(messageIDs: ArraySlice<MessageHeader.ID>, accountID: String) throws {
        guard !messageIDs.isEmpty else { return }
        let placeholders = messageIDs.map { _ in "?" }.joined(separator: ", ")
        let selectSQL = """
            SELECT fts_rowid FROM message_search_index
            WHERE account_id = ? AND message_id IN (\(placeholders));
        """
        var selectStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(selectStmt) }

        sqlite3_bind_text(selectStmt, 1, accountID, -1, Self.transient)
        for (index, id) in messageIDs.enumerated() {
            sqlite3_bind_text(selectStmt, Int32(index + 2), id, -1, Self.transient)
        }
        var rowIDs: [Int64] = []
        var step = sqlite3_step(selectStmt)
        while step == SQLITE_ROW {
            rowIDs.append(sqlite3_column_int64(selectStmt, 0))
            step = sqlite3_step(selectStmt)
        }
        guard step == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }

        try deleteSearchRowsByRowIDs(rowIDs)

        let deleteIndexSQL = """
            DELETE FROM message_search_index
            WHERE account_id = ? AND message_id IN (\(placeholders));
        """
        var deleteStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, deleteIndexSQL, -1, &deleteStmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(deleteStmt) }

        sqlite3_bind_text(deleteStmt, 1, accountID, -1, Self.transient)
        for (index, id) in messageIDs.enumerated() {
            sqlite3_bind_text(deleteStmt, Int32(index + 2), id, -1, Self.transient)
        }
        guard sqlite3_step(deleteStmt) == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }
    }

    private func deleteSearchRowsForFolder(accountID: String, folderID: String) throws {
        var selectStmt: OpaquePointer?
        let selectSQL = """
            SELECT fts_rowid FROM message_search_index
            WHERE account_id = ? AND folder_id = ?;
        """
        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(selectStmt) }

        sqlite3_bind_text(selectStmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(selectStmt, 2, folderID, -1, Self.transient)
        var rowIDs: [Int64] = []
        var step = sqlite3_step(selectStmt)
        while step == SQLITE_ROW {
            rowIDs.append(sqlite3_column_int64(selectStmt, 0))
            step = sqlite3_step(selectStmt)
        }
        guard step == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }

        try deleteSearchRowsByRowIDs(rowIDs)
        try execStmt(
            "DELETE FROM message_search_index WHERE account_id = ? AND folder_id = ?;",
            bindings: [.text(accountID), .text(folderID)]
        )
    }

    private func deleteSearchRowsForAccount(accountID: String) throws {
        var selectStmt: OpaquePointer?
        let selectSQL = """
            SELECT fts_rowid FROM message_search_index
            WHERE account_id = ?;
        """
        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(selectStmt) }

        sqlite3_bind_text(selectStmt, 1, accountID, -1, Self.transient)
        var rowIDs: [Int64] = []
        var step = sqlite3_step(selectStmt)
        while step == SQLITE_ROW {
            rowIDs.append(sqlite3_column_int64(selectStmt, 0))
            step = sqlite3_step(selectStmt)
        }
        guard step == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }

        try deleteSearchRowsByRowIDs(rowIDs)
        try execStmt(
            "DELETE FROM message_search_index WHERE account_id = ?;",
            bindings: [.text(accountID)]
        )
    }

    private func deleteSearchRowsByRowIDs(_ rowIDs: [Int64]) throws {
        guard !rowIDs.isEmpty else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            "DELETE FROM message_search WHERE rowid = ?;",
            -1, &stmt, nil
        ) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(stmt) }
        for rowID in rowIDs {
            sqlite3_bind_int64(stmt, 1, rowID)
            let step = sqlite3_step(stmt)
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            guard step == SQLITE_DONE else {
                throw SyncStoreError.executeFailed(errMsg())
            }
        }
    }

    /// Drops indexed body text for `messageIDs` after their bodies were deleted.
    ///
    /// Retention passes every old (or, in Headers-only, every) message in a folder
    /// on each sweep. Only a row that still holds body text (from a raw source or
    /// indexBodyText) needs the header decode and FTS delete/insert that clears it;
    /// a header without a search row is left for header sync to index.
    private func clearSearchBodyText(
        messageIDs: [MessageHeader.ID],
        accountID: String,
        statements: SearchRowStatements
    ) throws {
        for messageID in messageIDs {
            guard let rowID = searchRowID(accountID: accountID, messageID: messageID, statements: statements),
                  existingSearchBodyText(ftsRowID: rowID, statements: statements)?.isEmpty == false,
                  let header = header(accountID: accountID, messageID: messageID)
            else { continue }
            try upsertSearchRow(
                header,
                accountID: accountID,
                bodyText: nil,
                existingRowID: .some(rowID),
                statements: statements
            )
        }
    }

    /// Lists one folder's stored message IDs without decoding their headers.
    private func messageIDsUnlocked(accountID: String, folderID: String) -> [MessageHeader.ID] {
        var stmt: OpaquePointer?
        let sql = """
            SELECT message_id FROM message_headers
            WHERE account_id = ? AND folder_id = ?;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, folderID, -1, Self.transient)
        var ids: [MessageHeader.ID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 0) {
                ids.append(String(cString: ptr))
            }
        }
        return ids
    }

    private func deleteBodies(messageIDs: ArraySlice<MessageHeader.ID>, accountID: String) throws {
        let placeholders = messageIDs.map { _ in "?" }.joined(separator: ", ")
        let bindings: [Binding] = [.text(accountID)] + messageIDs.map { .text($0) }
        // Source eviction loses the attachment rows with it (ADR-0078 §2).
        try execStmt(
            """
            DELETE FROM attachment_search
            WHERE account_id = ? AND message_id IN (\(placeholders));
            """,
            bindings: bindings
        )
        let sql = """
            DELETE FROM message_bodies
            WHERE account_id = ? AND message_id IN (\(placeholders));
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountID, -1, Self.transient)
        for (index, id) in messageIDs.enumerated() {
            sqlite3_bind_text(stmt, Int32(index + 2), id, -1, Self.transient)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }
    }

    private func deleteBodiesForFolder(accountID: String, folderID: String) throws {
        try execStmt(
            "DELETE FROM attachment_search WHERE account_id = ? AND folder_id = ?;",
            bindings: [.text(accountID), .text(folderID)]
        )
        try execStmt(
            """
            DELETE FROM message_bodies
            WHERE account_id = ?
              AND message_id IN (
                  SELECT message_id FROM message_headers
                  WHERE account_id = ? AND folder_id = ?
              );
            """,
            bindings: [.text(accountID), .text(accountID), .text(folderID)]
        )
    }

    private func deleteBodiesByMessageIDPrefix(accountID: String, folderID: String) throws {
        try execStmt(
            "DELETE FROM attachment_search WHERE account_id = ? AND folder_id = ?;",
            bindings: [.text(accountID), .text(folderID)]
        )
        try execStmt(
            """
            DELETE FROM message_bodies
            WHERE account_id = ?
              AND substr(message_id, 1, length(?) + 1) = ? || ':'
              AND substr(message_id, length(?) + 2) != ''
              AND substr(message_id, length(?) + 2) NOT GLOB '*[^0-9]*';
            """,
            bindings: [
                .text(accountID),
                .text(folderID),
                .text(folderID),
                .text(folderID),
                .text(folderID),
            ]
        )
    }

    private func deleteBodiesByMessageIDPrefix(
        accountID: String,
        folderID: String,
        exceptMessageIDs: Set<MessageHeader.ID>
    ) throws {
        guard !exceptMessageIDs.isEmpty else {
            try deleteBodiesByMessageIDPrefix(accountID: accountID, folderID: folderID)
            return
        }
        var attachmentBindings: [Binding] = [.text(accountID), .text(folderID)]
        let attachmentPlaceholders = exceptMessageIDs.map { _ in "?" }.joined(separator: ", ")
        attachmentBindings.append(contentsOf: exceptMessageIDs.map { .text($0) })
        try execStmt(
            """
            DELETE FROM attachment_search
            WHERE account_id = ? AND folder_id = ?
              AND message_id NOT IN (\(attachmentPlaceholders));
            """,
            bindings: attachmentBindings
        )
        let placeholders = exceptMessageIDs.map { _ in "?" }.joined(separator: ", ")
        let sql = """
        DELETE FROM message_bodies
        WHERE account_id = ?
          AND substr(message_id, 1, length(?) + 1) = ? || ':'
          AND substr(message_id, length(?) + 2) != ''
          AND substr(message_id, length(?) + 2) NOT GLOB '*[^0-9]*'
          AND message_id NOT IN (\(placeholders));
        """
        var bindings: [Binding] = [
            .text(accountID),
            .text(folderID),
            .text(folderID),
            .text(folderID),
            .text(folderID),
        ]
        bindings.append(contentsOf: exceptMessageIDs.map { .text($0) })
        try execStmt(sql, bindings: bindings)
    }

    /// The effective folder scope for a query: `nil` means no folder
    /// constraint; otherwise the query's `folderScope` (`folderID` wins).
    private static func folderScope(for query: SearchQuery) -> Set<String>? {
        query.folderScope
    }

    /// SQL predicate plus bound values for a folder scope. A single folder
    /// uses `= ?`; a set uses `IN (?,...)`.
    private static func folderPredicate(
        column: String,
        scope: Set<String>?
    ) -> (sql: String, values: [String]) {
        guard let scope, !scope.isEmpty else { return ("", []) }
        if scope.count == 1, let only = scope.first {
            return ("\(column) = ?", [only])
        }
        let placeholders = scope.map { _ in "?" }.joined(separator: ",")
        return ("\(column) IN (\(placeholders))", Array(scope))
    }

    /// One open candidate query. The prepared statement stays alive between
    /// chunk fetches so a search can stop reading (and stop paying for
    /// `header_json` decodes) the moment enough rows pass the metadata
    /// filter. Rows arrive in `date_ts DESC, uid DESC` order.
    private struct CandidateStream {
        var stmt: OpaquePointer?
        /// Set once `sqlite3_step` reports `SQLITE_DONE` — or when the
        /// statement failed to prepare and can never yield a row.
        var exhausted = false
        /// `date_ts` of the last row read. `Int64.max` before the first row
        /// so an unread stream can never satisfy the early-stop horizon.
        var lastDateTs = Int64.max
    }

    /// Candidate rows decoded per fetch round. 4× the requested limit lets a
    /// selective metadata filter stop after the first round; the 500 floor
    /// keeps the batch useful for tiny limits, and the cap bounds decode
    /// work when callers ask for an effectively unbounded page.
    private static func searchCandidateChunkSize(limit: Int) -> Int {
        let quadrupled = limit > Int.max / 4 ? Int.max : 4 * limit
        return min(max(quadrupled, 100), 4000)
    }

    private struct RawSearchCandidate {
        let headerBlob: Data
        let ftsRowID: Int64?
    }

    /// Steps `stream` up to `count` lightweight `(header_rowid, date_ts, fts_rowid)`
    /// rows on `connection` and fetches their encrypted `header_json` blobs by
    /// `rowid` without touching `message_search.body` overflow pages.
    private func fetchNextRawCandidateChunk(
        _ stream: inout CandidateStream,
        on connection: OpaquePointer?,
        count: Int
    ) -> [RawSearchCandidate] {
        var headerLookup: OpaquePointer?
        guard sqlite3_prepare_v2(
            connection,
            "SELECT header_json FROM message_headers WHERE rowid = ? LIMIT 1;",
            -1,
            &headerLookup,
            nil
        ) == SQLITE_OK else {
            stream.exhausted = true
            return []
        }
        defer { sqlite3_finalize(headerLookup) }

        var rows: [RawSearchCandidate] = []
        rows.reserveCapacity(count)
        let hasFTSColumn = sqlite3_column_count(stream.stmt) > 2
        while rows.count < count {
            guard sqlite3_step(stream.stmt) == SQLITE_ROW else {
                stream.exhausted = true
                break
            }
            let headerRowID = sqlite3_column_int64(stream.stmt, 0)
            stream.lastDateTs = sqlite3_column_int64(stream.stmt, 1)
            let ftsRowID: Int64? = if hasFTSColumn, sqlite3_column_type(stream.stmt, 2) != SQLITE_NULL {
                sqlite3_column_int64(stream.stmt, 2)
            } else {
                nil
            }

            sqlite3_bind_int64(headerLookup, 1, headerRowID)
            if sqlite3_step(headerLookup) == SQLITE_ROW,
               let bytes = sqlite3_column_blob(headerLookup, 0) {
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(headerLookup, 0)))
                rows.append(RawSearchCandidate(headerBlob: data, ftsRowID: ftsRowID))
            }
            sqlite3_reset(headerLookup)
            sqlite3_clear_bindings(headerLookup)
        }
        return rows
    }

    private func fetchSearchBodies(
        rowIDs: [Int64],
        on connection: OpaquePointer?
    ) -> [Int64: String] {
        guard !rowIDs.isEmpty else { return [:] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            connection,
            "SELECT body FROM message_search WHERE rowid = ? LIMIT 1;",
            -1,
            &stmt,
            nil
        ) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }

        var bodies: [Int64: String] = [:]
        bodies.reserveCapacity(rowIDs.count)
        for rowID in rowIDs where bodies[rowID] == nil {
            sqlite3_bind_int64(stmt, 1, rowID)
            if sqlite3_step(stmt) == SQLITE_ROW,
               let textPtr = sqlite3_column_text(stmt, 0) {
                bodies[rowID] = String(cString: textPtr)
            }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        return bodies
    }

    private func ftsCandidateStream(
        on connection: OpaquePointer?,
        ftsQuery: String,
        accountID: String,
        folderScope: Set<String>?
    ) -> CandidateStream {
        var stmt: OpaquePointer?
        let folderPredicate = Self.folderPredicate(column: "message_search.folder_id", scope: folderScope)
        let folderClause = folderPredicate.sql.isEmpty ? "" : "AND \(folderPredicate.sql)"
        // Sort only 24 bytes per match (`h.rowid, h.date_ts, message_search.rowid`)
        // instead of materializing multi-KB `header_json` + `body` payloads for the
        // entire FTS hit set inside SQLite's temp B-tree sorter.
        let sql = """
            SELECT h.rowid, h.date_ts, message_search.rowid
            FROM message_search
            JOIN message_headers h
              ON h.account_id = message_search.account_id
             AND h.message_id = message_search.message_id
            WHERE message_search MATCH ?
              AND message_search.account_id = ?
              \(folderClause)
            ORDER BY h.date_ts DESC, h.uid DESC;
        """
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else {
            return CandidateStream(stmt: nil, exhausted: true)
        }

        var index: Int32 = 1
        sqlite3_bind_text(stmt, index, ftsQuery, -1, Self.transient)
        index += 1
        sqlite3_bind_text(stmt, index, accountID, -1, Self.transient)
        index += 1
        for folderID in folderPredicate.values {
            sqlite3_bind_text(stmt, index, folderID, -1, Self.transient)
            index += 1
        }
        return CandidateStream(stmt: stmt)
    }

    private func headerCandidateStream(
        on connection: OpaquePointer?,
        accountID: String,
        folderScope: Set<String>?,
        dateRange: ClosedRange<Date>?,
        hasAttachments: Bool?,
        includeBody: Bool
    ) -> CandidateStream {
        var stmt: OpaquePointer?
        var predicates = ["h.account_id = ?"]
        let folderPredicate = Self.folderPredicate(column: "h.folder_id", scope: folderScope)
        if !folderPredicate.sql.isEmpty { predicates.append(folderPredicate.sql) }
        if dateRange != nil { predicates.append("h.date_ts BETWEEN ? AND ?") }
        if hasAttachments != nil { predicates.append("h.has_attachments = ?") }
        let ftsRowIDColumn = includeBody ? ", msi.fts_rowid" : ""
        let joinClause = includeBody
            ? """
            LEFT JOIN message_search_index msi
              ON msi.account_id = h.account_id
             AND msi.message_id = h.message_id
            """
            : ""
        let sql = """
            SELECT h.rowid, h.date_ts\(ftsRowIDColumn)
            FROM message_headers h
            \(joinClause)
            WHERE \(predicates.joined(separator: "\n              AND "))
            ORDER BY h.date_ts DESC, h.uid DESC;
        """
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else {
            return CandidateStream(stmt: nil, exhausted: true)
        }

        var index: Int32 = 1
        sqlite3_bind_text(stmt, index, accountID, -1, Self.transient)
        index += 1
        for folderID in folderPredicate.values {
            sqlite3_bind_text(stmt, index, folderID, -1, Self.transient)
            index += 1
        }
        if let dateRange {
            sqlite3_bind_int64(stmt, index, Int64(dateRange.lowerBound.timeIntervalSince1970))
            index += 1
            sqlite3_bind_int64(stmt, index, Int64(dateRange.upperBound.timeIntervalSince1970))
            index += 1
        }
        if let hasAttachments {
            sqlite3_bind_int64(stmt, index, hasAttachments ? 1 : 0)
            index += 1
        }
        return CandidateStream(stmt: stmt)
    }

    /// Raw FTS candidates from `attachment_search` (ADR-0078 §5) fetched on
    /// `connection` so AES-GCM decryption happens outside `readLock`.
    private func attachmentFTSRawCandidates(
        on connection: OpaquePointer?,
        ftsQuery: String,
        accountID: String,
        folderScope: Set<String>?,
        limit: Int
    ) -> [(headerBlob: Data, attachmentName: String)] {
        var stmt: OpaquePointer?
        let folderPredicate = Self.folderPredicate(column: "a.folder_id", scope: folderScope)
        let folderClause = folderPredicate.sql.isEmpty ? "" : "AND \(folderPredicate.sql)"
        let sql = """
            SELECT h.header_json, a.name
            FROM attachment_search a
            JOIN message_headers h
              ON h.account_id = a.account_id
             AND h.message_id = a.message_id
            WHERE attachment_search MATCH ?
              AND a.account_id = ?
              \(folderClause)
            ORDER BY a.name COLLATE NOCASE, a.attachment_id
            LIMIT ?;
        """
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        var index: Int32 = 1
        sqlite3_bind_text(stmt, index, ftsQuery, -1, Self.transient)
        index += 1
        sqlite3_bind_text(stmt, index, accountID, -1, Self.transient)
        index += 1
        for folderID in folderPredicate.values {
            sqlite3_bind_text(stmt, index, folderID, -1, Self.transient)
            index += 1
        }
        sqlite3_bind_int64(stmt, index, Int64(limit))

        var rows: [(headerBlob: Data, attachmentName: String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let bytes = sqlite3_column_blob(stmt, 0),
                  let namePtr = sqlite3_column_text(stmt, 1)
            else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            rows.append((data, String(cString: namePtr)))
        }
        return rows
    }

    private static func searchQuery(
        _ prepared: PreparedSearchQuery,
        matches header: MessageHeader,
        bodyText: String?,
        attachmentMatched: Bool = false
    ) -> Bool {
        guard prepared.matchesMetadata(header) else { return false }

        // Attachment content hits satisfy the text clause the same way a
        // body hit does; metadata predicates still apply.
        if attachmentMatched { return true }

        let text = prepared.query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        if prepared.matches(header) { return true }
        let searchableText = searchableText(for: header, bodyText: bodyText)
        let normalizedHaystack = normalizedSearchText(searchableText)
        if !text.contains("\""), normalizedHaystack.contains(prepared.normalizedText) {
            return true
        }
        let terms = searchTerms(for: text)
        return haystackMatches(normalizedHaystack, terms: terms)
    }

    private enum SearchTerm {
        case phrase([String])
        case token(String)
    }

    private static func ftsQueries(for text: String) -> [String] {
        [ftsQuery(for: text, normalize: false), ftsQuery(for: text, normalize: true)]
            .compactMap(\.self)
            .reduce(into: []) { queries, query in
                // FTS5 unicode61 is case-insensitive, so queries that only differ
                // by letter casing execute identical index scans.
                guard !queries.contains(where: { $0.lowercased() == query.lowercased() }) else { return }
                queries.append(query)
            }
    }

    private static func ftsQuery(for text: String, normalize: Bool) -> String? {
        let terms = searchTerms(for: text)
        guard !terms.isEmpty else { return nil }
        let clauses: [String] = terms.compactMap { term in
            switch term {
            case .phrase(let rawTokens):
                let tokens = rawTokens.flatMap { normalize ? searchTokens(for: normalizedSearchText($0)) : [$0] }
                guard !tokens.isEmpty else { return nil }
                return "\"\(tokens.joined(separator: " "))\""
            case .token(let rawToken):
                let tokens = normalize ? searchTokens(for: normalizedSearchText(rawToken)) : [rawToken]
                guard !tokens.isEmpty else { return nil }
                return tokens.map { "\($0)*" }.joined(separator: " ")
            }
        }
        guard !clauses.isEmpty else { return nil }
        return clauses.joined(separator: " ")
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
        // Unbalanced trailing quote falls back to regular token matching.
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

    private static func normalizedSearchText(_ value: String) -> String {
        // Shared with `SearchQuery`'s cache fallback so the FTS index and the
        // in-memory matcher normalize identically (BrevBackend.SearchTextNormalizer).
        SearchTextNormalizer.normalized(value)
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

    private static func deduplicatedSearchHeaders(
        _ candidates: [MessageHeader]
    ) -> [MessageHeader] {
        var seen = Set<MessageHeader.ID>()
        return candidates
            .filter { seen.insert($0.id).inserted }
            .sorted { first, second in
                if first.date != second.date {
                    return first.date > second.date
                }
                return first.id > second.id
            }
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

    private static func participantSearchText(for header: MessageHeader) -> String {
        ([header.from] + header.to + header.cc + header.bcc)
            .flatMap { correspondent in
                [correspondent.name, correspondent.email]
            }
            .compactMap { $0 }
            .joined(separator: " ")
    }

    private func applyPragmas() throws {
        try execSQL("PRAGMA foreign_keys = ON;")
        try execSQL("PRAGMA journal_mode = WAL;")
    }

    private func execSQL(_ sql: String) throws {
        guard let db else { return }
        var errPtr: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errPtr) == SQLITE_OK else {
            let msg = errPtr.map { String(cString: $0) } ?? errMsg()
            sqlite3_free(errPtr)
            throw SyncStoreError.executeFailed(msg)
        }
    }

    // Binding helper for simple one-shot statements.
    private enum Binding {
        case text(String)
        case int64(Int64)
        case null
    }

    private func execStmt(_ sql: String, bindings: [Binding]) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed(errMsg())
        }
        defer { sqlite3_finalize(stmt) }
        for (i, binding) in bindings.enumerated() {
            let col = Int32(i + 1)
            switch binding {
            case .text(let s): sqlite3_bind_text(stmt, col, s, -1, Self.transient)
            case .int64(let n): sqlite3_bind_int64(stmt, col, n)
            case .null: sqlite3_bind_null(stmt, col)
            }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SyncStoreError.executeFailed(errMsg())
        }
    }

    private func countRows(
        _ sql: String,
        bindings: [Binding],
        on connection: OpaquePointer? = nil
    ) -> Int {
        let handle = connection ?? db
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        for (i, binding) in bindings.enumerated() {
            let col = Int32(i + 1)
            switch binding {
            case .text(let s): sqlite3_bind_text(stmt, col, s, -1, Self.transient)
            case .int64(let n): sqlite3_bind_int64(stmt, col, n)
            case .null: sqlite3_bind_null(stmt, col)
            }
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private static func databaseBytes(at url: URL) -> Int64 {
        let urls = [
            url,
            URL(fileURLWithPath: url.path + "-wal"),
            URL(fileURLWithPath: url.path + "-shm")
        ]
        return urls.reduce(into: Int64(0)) { total, fileURL in
            let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
    }

    private func bindNullableInt(_ stmt: OpaquePointer?, _ index: Int32, _ value: Int?) {
        if let v = value {
            sqlite3_bind_int64(stmt, index, Int64(v))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    /// Binds a CONDSTORE mod-sequence as an int64 via its bit pattern, preserving
    /// the full 63-bit unsigned range that `Int64` could not represent directly.
    private func bindNullableModSeq(_ stmt: OpaquePointer?, _ index: Int32, _ value: UInt64?) {
        if let v = value {
            sqlite3_bind_int64(stmt, index, Int64(bitPattern: v))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func sealBlob(_ data: Data) throws -> Data {
        try cipher.seal(data)
    }

    private func openBlob(_ data: Data) throws -> Data {
        try cipher.open(data)
    }

    private func encodeAndSealHeader(_ header: MessageHeader) throws -> Data {
        let plaintext: Data
        do {
            plaintext = try Self.encoder.encode(header)
        } catch {
            throw SyncStoreError.encodingFailed(error)
        }
        return try sealBlob(plaintext)
    }

    private func decodeStoredHeader(_ data: Data) throws -> MessageHeader {
        let plaintext = try openBlob(data)
        return try Self.decoder.decode(MessageHeader.self, from: plaintext)
    }

    private func errMsg() -> String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "db is nil"
    }

    static func uid(from messageID: MessageHeader.ID) -> Int {
        guard let sep = messageID.lastIndex(of: ":"),
              let uid = Int(String(messageID[messageID.index(after: sep)...]))
        else { return 0 }
        return uid
    }
}
