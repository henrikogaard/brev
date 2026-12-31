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

/// Errors raised by the local JMAP SQLite account cache.
public enum JMAPAccountStoreError: Error, Equatable, Sendable {
    /// Opening or creating the SQLite database file failed.
    case openFailed(String)
    /// Preparing a SQL statement failed.
    case prepareFailed(String)
    /// Executing a SQL statement failed.
    case executeFailed(String)
    /// An account, folder, or message identifier was empty or contained NUL bytes.
    case invalidIdentifier
    /// Stored JSON payload could not be decoded into its expected model.
    case malformedStoredRecord
    /// The on-disk schema version exceeds what this build supports; refuse to open without wiping.
    case unknownSchemaVersion(found: Int, supported: Int)
}

/// Persisted per-account JMAP sync state, discovered capabilities, and sending identities.
public struct JMAPAccountSyncState: Codable, Equatable, Sendable {
    /// Stable Brev account identifier (`jmap:<normalized-email>`).
    public let accountID: String
    /// Primary JMAP mail account identifier from session discovery.
    public let primaryAccountID: String?
    /// Last reconciled JMAP `Mailbox` state token.
    public let mailboxState: String?
    /// Last reconciled JMAP `Email` state token.
    public let emailState: String?
    /// Cached RFC 8621 sending identities for aliases and signatures.
    public let identities: [JMAPIdentity]
    /// Cached JMAP session/account capability objects keyed by capability URI.
    public let capabilities: [String: JMAPJSONValue]
    /// Timestamp of the last completed sync, if any.
    public let lastSuccessfulSyncAt: Date?

    /// Creates a persisted JMAP account sync-state snapshot.
    public init(
        accountID: String,
        primaryAccountID: String? = nil,
        mailboxState: String? = nil,
        emailState: String? = nil,
        identities: [JMAPIdentity] = [],
        capabilities: [String: JMAPJSONValue] = [:],
        lastSuccessfulSyncAt: Date? = nil
    ) {
        self.accountID = accountID
        self.primaryAccountID = primaryAccountID
        self.mailboxState = mailboxState
        self.emailState = emailState
        self.identities = identities
        self.capabilities = capabilities
        self.lastSuccessfulSyncAt = lastSuccessfulSyncAt
    }
}

/// One upserted JMAP email's folder memberships and mapped headers for atomic delta-sync persistence.
public struct JMAPEmailCacheUpsert: Sendable, Equatable {
    /// JMAP `Email.id`.
    public let messageID: String
    /// Optional JMAP `Email.blobId` for raw RFC 5322 downloads after cold restart.
    public let blobID: String?
    /// Optional JMAP `Email.receivedAt` timestamp (matching `Email/query` sort order).
    public let serverReceivedAt: Date?
    /// Active mailbox IDs this email currently belongs to.
    public let activeFolderIDs: Set<String>
    /// Mapped `MessageHeader` per active folder ID.
    public let headersByFolder: [String: MessageHeader]

    /// Creates an email upsert payload for atomic delta persistence.
    public init(
        messageID: String,
        blobID: String?,
        serverReceivedAt: Date? = nil,
        activeFolderIDs: Set<String>,
        headersByFolder: [String: MessageHeader]
    ) {
        self.messageID = messageID
        self.blobID = blobID
        self.serverReceivedAt = serverReceivedAt
        self.activeFolderIDs = activeFolderIDs
        self.headersByFolder = headersByFolder
    }
}

/// Persistent per-account cache seam for `JMAPBackend`.
///
/// Implementations scope every record strictly by `accountID` so removing one
/// JMAP account never affects any other account.
public protocol JMAPAccountStore: Sendable {
    /// Returns persisted sync state tokens, capabilities, and identities for `accountID`.
    func accountState(accountID: String) async throws -> JMAPAccountSyncState?
    /// Persists or updates sync state tokens, capabilities, and identities for `state.accountID`.
    func saveAccountState(_ state: JMAPAccountSyncState) async throws

    /// Lists cached mailboxes for `accountID` in sort order.
    func mailboxes(accountID: String) async throws -> [JMAPMailbox]
    /// Atomically replaces all cached mailboxes for `accountID` (and optionally updates `mailboxState`).
    func replaceMailboxes(_ mailboxes: [JMAPMailbox], mailboxState: String?, accountID: String) async throws
    /// Atomically applies incremental mailbox additions, updates, and deletions alongside `newMailboxState`.
    func applyMailboxChanges(
        accountID: String,
        newMailboxState: String?,
        upsertedMailboxes: [JMAPMailbox],
        destroyedIDs: [String]
    ) async throws

    /// Returns cached headers in `folderID` ordered newest-first, optionally bounded by `limit` and `since`.
    func headers(
        accountID: String,
        folderID: String,
        limit: Int?,
        since: Date?
    ) async throws -> [MessageHeader]
    /// Returns up to `limit` cached headers in `folderID`, newest-first, after the first `offset` of them.
    func headers(accountID: String, folderID: String, limit: Int, offset: Int) async throws -> [MessageHeader]
    /// Returns one cached header in `folderID`, or `nil` when absent.
    func header(accountID: String, folderID: String, messageID: String) async throws -> MessageHeader?
    /// Returns the cached headers in one folder for a set of changed message IDs.
    func headers(accountID: String, folderID: String, ids: Set<String>) async throws -> [MessageHeader]
    /// Returns the cached `blobId` for `messageID`, if known.
    func blobID(accountID: String, messageID: String) async throws -> String?
    /// Returns all cached headers for `accountID` sharing `threadID`, ordered oldest-first.
    func conversationHeaders(accountID: String, threadID: String) async throws -> [MessageHeader]
    /// Searches cached headers for `accountID` matching `query`, deduplicated by message ID and sorted newest-first.
    func searchCachedHeaders(accountID: String, query: SearchQuery) async throws -> [MessageHeader]

    /// Atomically replaces all cached headers for `folderID` (used when an entire folder fits in page 0).
    func replaceFolderHeaders(
        _ headers: [MessageHeader],
        blobIDsByMessageID: [String: String],
        serverReceivedAtByMessageID: [String: Date],
        accountID: String,
        folderID: String
    ) async throws
    /// Atomically upserts headers into `jmap_headers`, optionally pruning stale entries whose
    /// `server_received_at` is strictly greater than `pruneStrictlyNewerThanServerReceivedAt`
    /// in `pruneFolderID` and absent from `headers`.
    func upsertHeaders(
        _ headers: [MessageHeader],
        blobIDsByMessageID: [String: String],
        serverReceivedAtByMessageID: [String: Date],
        accountID: String,
        pruneFolderID: String?,
        pruneStrictlyNewerThanServerReceivedAt: Date?
    ) async throws
    /// Atomically removes headers, bodies, and raw sources for `messageIDs` under `accountID`,
    /// returning removed message IDs grouped by the folder IDs they belonged to.
    @discardableResult
    func removeMessages(accountID: String, messageIDs: [String]) async throws -> [String: [String]]
    /// Atomically removes all cached headers across every folder for `accountID` (used on `cannotCalculateChanges`).
    func clearAllHeaders(accountID: String) async throws
    /// Transactionally mutates cached headers for `messageIDs` across all folders and returns affected folder IDs.
    func updateHeaders(
        accountID: String,
        messageIDs: [String],
        mutate: @Sendable (inout MessageHeader) -> Void
    ) async throws -> [String]
    /// Transactionally moves cached headers for `messageIDs` into `toFolderID`,
    /// returning removed message IDs grouped by their prior source folder IDs.
    @discardableResult
    func moveHeaders(accountID: String, messageIDs: [String], toFolderID: String) async throws -> [String: [String]]
    /// Transactionally copies cached headers for `messageIDs` into `toFolderID` while retaining existing memberships.
    func copyHeaders(accountID: String, messageIDs: [String], toFolderID: String) async throws
    /// Atomically applies email upserts and deletions, advancing the delta cursor when `newEmailState` is set.
    func applyEmailChanges(
        accountID: String,
        newEmailState: String?,
        upsertedEmails: [JMAPEmailCacheUpsert],
        destroyedIDs: [String]
    ) async throws

    /// Returns a cached parsed message body for `messageID`, or `nil` on a cache miss.
    func body(accountID: String, messageID: String) async throws -> MessageBody?
    /// Persists a parsed message body for `accountID`.
    func saveBody(_ body: MessageBody, accountID: String) async throws

    /// Returns cached raw RFC 5322 bytes for `messageID`, or `nil` on a cache miss.
    func rawSource(accountID: String, messageID: String) async throws -> Data?
    /// Persists raw RFC 5322 bytes for `messageID` under `accountID`.
    func saveRawSource(_ data: Data, accountID: String, messageID: String) async throws

    /// Removes every cached row for `accountID` across all tables without affecting other accounts.
    func removeAccount(accountID: String) async throws

    /// Returns the number of distinct cached messages for `accountID`.
    func cachedMessageCount(accountID: String) async throws -> Int
    /// Returns the approximate cached payload byte count for `accountID`.
    func cacheSizeBytes(accountID: String) async throws -> Int
}

/// Persistent SQLite-backed JMAP account cache with WAL mode, `PRAGMA user_version`
/// schema protection, iOS `BrevStoreProtection`, and composite indexes for bounded
/// header pagination and thread conversation queries.
public final class SQLiteJMAPAccountStore: JMAPAccountStore, @unchecked Sendable {
    /// Current on-disk SQLite schema version (`PRAGMA user_version`).
    public static let currentSchemaVersion = 1

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let sqlChunkSize = 400
    /// Rows that one search step reads, decrypts and matches before it checks for cancellation.
    private static let searchChunkSize = 512
    /// Decoding on several cores is faster but costs over twice the processor time, so small reads stay on one.
    private static let parallelDecodeThreshold = 512

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder = makeDecoder()

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    /// Shared default disk-backed store at `Application Support/Brev/jmap-cache.sqlite`
    /// encrypted with the device-only Keychain key outside automated test harnesses.
    public static let sharedDefault: SQLiteJMAPAccountStore? = try? SQLiteJMAPAccountStore(
        databaseURL: defaultDatabaseURL(),
        cipher: .defaultForDiskStore()
    )

    /// Default per-device SQLite cache location inside `BrevStoreProtection.storeRoot()`.
    public static func defaultDatabaseURL(fileManager: FileManager = .default) -> URL {
        let root = BrevStoreProtection.storeRoot(fileManager: fileManager)
            ?? fileManager.temporaryDirectory.appendingPathComponent("Brev", isDirectory: true)
        return root.appendingPathComponent("jmap-cache.sqlite", isDirectory: false)
    }

    private let lock = NSLock()
    private let readLock = NSLock()
    private let database: OpaquePointer?
    private var readDatabase: OpaquePointer?
    private let databaseURL: URL?
    private let cipher: LocalStoreCipher
    private let headerTexts = JMAPHeaderTextCache()
    /// Messages by account whose header rows the running transaction writes or deletes. Guarded by `lock`.
    private var changedMessageIDs: [String: Set<String>] = [:]

    /// Opens or creates a disk-backed SQLite JMAP cache at `databaseURL`.
    ///
    /// Configures `PRAGMA foreign_keys = ON`, `PRAGMA journal_mode = WAL`, a 3-second
    /// busy timeout, `BrevStoreProtection` on iOS, Layer B payload encryption via `cipher`,
    /// and migrates fresh schemas while refusing unknown future schema versions without
    /// modifying existing data.
    public init(databaseURL: URL, cipher: LocalStoreCipher = .defaultForDiskStore()) throws {
        self.databaseURL = databaseURL
        self.cipher = cipher
        let parentDirectory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentDirectory,
            withIntermediateDirectories: true
        )
        Self.applyFileProtection(at: parentDirectory)

        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &pointer, flags, nil) == SQLITE_OK else {
            let message = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(pointer)
            throw JMAPAccountStoreError.openFailed(message)
        }
        database = pointer
        sqlite3_busy_timeout(pointer, 3000)

        // deinit closes the connections. It also runs when this initializer throws from here on.
        try configureAndMigrate(isDiskBacked: true)
        Self.applyDatabaseFileProtection(databaseURL: databaseURL)
        if databaseURL.path != ":memory:" {
            var openedRead: OpaquePointer?
            let readFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
            if sqlite3_open_v2(databaseURL.path, &openedRead, readFlags, nil) == SQLITE_OK, let openedRead {
                sqlite3_busy_timeout(openedRead, 3000)
                readDatabase = openedRead
            } else {
                sqlite3_close(openedRead)
            }
        }
    }

    /// Creates an isolated in-memory (`:memory:`) SQLite JMAP cache for unit tests.
    public static func inMemory(cipher: LocalStoreCipher = .ephemeral()) throws -> SQLiteJMAPAccountStore {
        try SQLiteJMAPAccountStore(inMemory: true, cipher: cipher)
    }

    private init(inMemory _: Bool, cipher: LocalStoreCipher) throws {
        databaseURL = nil
        self.cipher = cipher
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(":memory:", &pointer, flags, nil) == SQLITE_OK else {
            let message = pointer.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(pointer)
            throw JMAPAccountStoreError.openFailed(message)
        }
        database = pointer
        sqlite3_busy_timeout(pointer, 3000)

        try configureAndMigrate(isDiskBacked: false)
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
            guard let database else { throw JMAPAccountStoreError.openFailed("database closed") }
            return try operation(database)
        }
    }

    /// Collects one value per row on the read connection. Decrypt and decode after it returns, so that no
    /// other reader waits for that work.
    private func readRows<Row>(
        _ sql: String,
        bindings: [Binding],
        row: (OpaquePointer) throws -> Row
    ) throws -> [Row] {
        try withReadConnection { connection in
            let statement = try prepare(sql, on: connection)
            defer { sqlite3_finalize(statement) }
            bindAll(bindings, to: statement)
            var rows: [Row] = []
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                try rows.append(row(statement))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else {
                throw JMAPAccountStoreError.executeFailed(String(cString: sqlite3_errmsg(connection)))
            }
            return rows
        }
    }

    private func readBlobs(_ sql: String, bindings: [Binding]) throws -> [Data] {
        try readRows(sql, bindings: bindings) { try requiredBlob($0) }
    }

    /// Reads stored headers by key in the given order, leaving out rows that no longer exist.
    private func readHeaderBlobs(
        accountID: String,
        keys: some Sequence<(folderID: String, messageID: String)>
    ) throws -> [Data] {
        try withReadConnection { connection in
            let statement = try prepare("""
            SELECT header_json FROM jmap_headers
            WHERE account_id = ? AND folder_id = ? AND message_id = ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            var blobs: [Data] = []
            for key in keys {
                sqlite3_reset(statement)
                bindAll([.text(accountID), .text(key.folderID), .text(key.messageID)], to: statement)
                switch sqlite3_step(statement) {
                case SQLITE_ROW: try blobs.append(requiredBlob(statement))
                case SQLITE_DONE: continue
                default: throw JMAPAccountStoreError.executeFailed(String(cString: sqlite3_errmsg(connection)))
                }
            }
            return blobs
        }
    }

    /// Reports the active SQLite journal mode (for example `"wal"` on disk or `"memory"` in memory).
    public func currentJournalMode() -> String {
        lock.withLock {
            guard let statement = try? prepare("PRAGMA journal_mode;") else { return "" }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { return "" }
            return (string(statement, column: 0) ?? "").lowercased()
        }
    }

    /// Synchronous lightweight bootstrap snapshot used during `JMAPBackend.init` for zero-latency hydration.
    func synchronousBootstrapSnapshot(
        accountID: String
    ) -> (state: JMAPAccountSyncState?, mailboxes: [JMAPMailbox]) {
        guard Self.isValidIdentifier(accountID) else { return (nil, []) }
        // The cursor goes first. Mailboxes that are newer than their cursor only get read once more.
        let state = try? readAccountState(accountID: accountID)
        let mailboxes = (try? readMailboxes(accountID: accountID)) ?? []
        return (state, mailboxes)
    }

    // MARK: - Account Sync State

    /// Returns persisted sync state tokens, capabilities, and identities for `accountID`.
    public func accountState(accountID: String) async throws -> JMAPAccountSyncState? {
        try validateIdentifier(accountID)
        return try readAccountState(accountID: accountID)
    }

    /// Persists or updates sync state tokens, capabilities, and identities for `state.accountID`.
    public func saveAccountState(_ state: JMAPAccountSyncState) async throws {
        try validateIdentifier(state.accountID)
        let identitiesData = try cipher.seal(Self.encoder.encode(state.identities))
        let capabilitiesData = try cipher.seal(Self.encoder.encode(state.capabilities))
        try lock.withLock {
            try inTransaction {
                try execute("""
                INSERT INTO jmap_accounts (
                    account_id, primary_account_id, mailbox_state, email_state,
                    identities_json, capabilities_json, last_successful_sync_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id) DO UPDATE SET
                    primary_account_id = excluded.primary_account_id,
                    mailbox_state = excluded.mailbox_state,
                    email_state = excluded.email_state,
                    identities_json = excluded.identities_json,
                    capabilities_json = excluded.capabilities_json,
                    last_successful_sync_at = excluded.last_successful_sync_at;
                """, bindings: [
                    .text(state.accountID),
                    .optionalText(state.primaryAccountID),
                    .optionalText(state.mailboxState),
                    .optionalText(state.emailState),
                    .blob(identitiesData),
                    .blob(capabilitiesData),
                    .optionalDouble(state.lastSuccessfulSyncAt?.timeIntervalSince1970)
                ])
            }
        }
    }

    // MARK: - Mailboxes

    /// Lists cached mailboxes for `accountID` in ascending `sort_order`, `mailbox_id` order.
    public func mailboxes(accountID: String) async throws -> [JMAPMailbox] {
        try validateIdentifier(accountID)
        return try readMailboxes(accountID: accountID)
    }

    /// Atomically replaces all cached mailboxes for `accountID`.
    public func replaceMailboxes(
        _ mailboxes: [JMAPMailbox],
        mailboxState: String? = nil,
        accountID: String
    ) async throws {
        try validateIdentifier(accountID)
        for mailbox in mailboxes {
            try validateIdentifier(mailbox.id)
        }
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                if let mailboxState {
                    try execute(
                        "UPDATE jmap_accounts SET mailbox_state = ? WHERE account_id = ?;",
                        bindings: [.text(mailboxState), .text(accountID)]
                    )
                }
                try execute(
                    "DELETE FROM jmap_mailboxes WHERE account_id = ?;",
                    bindings: [.text(accountID)]
                )
                for mailbox in mailboxes {
                    try upsertMailboxUnlocked(mailbox, accountID: accountID)
                }
            }
        }
    }

    /// Atomically applies incremental mailbox additions, updates, and deletions alongside `newMailboxState`.
    public func applyMailboxChanges(
        accountID: String,
        newMailboxState: String?,
        upsertedMailboxes: [JMAPMailbox],
        destroyedIDs: [String]
    ) async throws {
        try validateIdentifier(accountID)
        for mailbox in upsertedMailboxes {
            try validateIdentifier(mailbox.id)
        }
        for destroyedID in destroyedIDs {
            try validateIdentifier(destroyedID)
        }
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                if let newMailboxState {
                    try execute(
                        "UPDATE jmap_accounts SET mailbox_state = ? WHERE account_id = ?;",
                        bindings: [.text(newMailboxState), .text(accountID)]
                    )
                }
                for mailbox in upsertedMailboxes {
                    try upsertMailboxUnlocked(mailbox, accountID: accountID)
                }
                for destroyedID in destroyedIDs {
                    try execute(
                        "DELETE FROM jmap_mailboxes WHERE account_id = ? AND mailbox_id = ?;",
                        bindings: [.text(accountID), .text(destroyedID)]
                    )
                    try execute(
                        "DELETE FROM jmap_headers WHERE account_id = ? AND folder_id = ?;",
                        bindings: [.text(accountID), .text(destroyedID)]
                    )
                }
            }
            for destroyedID in destroyedIDs {
                headerTexts.forget(accountID: accountID, folderID: destroyedID)
            }
        }
    }

    // MARK: - Headers & Indexed Queries

    /// Returns cached headers in `folderID` ordered newest-first, optionally bounded by `limit` and `since`.
    public func headers(
        accountID: String,
        folderID: String,
        limit: Int? = nil,
        since: Date? = nil
    ) async throws -> [MessageHeader] {
        try validateIdentifier(accountID)
        try validateIdentifier(folderID)
        if let limit, limit <= 0 {
            return []
        }
        var sql = "SELECT header_json FROM jmap_headers WHERE account_id = ? AND folder_id = ?"
        var bindings: [Binding] = [.text(accountID), .text(folderID)]
        if let since {
            sql += " AND received_at >= ?"
            bindings.append(.double(since.timeIntervalSince1970))
        }
        sql += " ORDER BY received_at DESC, message_id ASC"
        if let limit {
            sql += " LIMIT ?"
            bindings.append(.int64(Int64(limit)))
        }
        return try decodeStoredHeaders(readBlobs(sql + ";", bindings: bindings))
    }

    /// Returns up to `limit` cached headers in `folderID`, newest-first, after the first `offset` of them.
    public func headers(accountID: String, folderID: String, limit: Int, offset: Int) async throws -> [MessageHeader] {
        try validateIdentifier(accountID)
        try validateIdentifier(folderID)
        guard limit > 0 else { return [] }
        return try decodeStoredHeaders(readBlobs("""
        SELECT header_json FROM jmap_headers WHERE account_id = ? AND folder_id = ?
        ORDER BY received_at DESC, message_id ASC LIMIT ? OFFSET ?;
        """, bindings: [.text(accountID), .text(folderID), .int64(Int64(limit)), .int64(Int64(max(0, offset)))]))
    }

    /// Returns one cached header in `folderID`, or `nil` when absent.
    public func header(
        accountID: String,
        folderID: String,
        messageID: String
    ) async throws -> MessageHeader? {
        try validateIdentifier(accountID)
        try validateIdentifier(folderID)
        try validateIdentifier(messageID)
        return try readHeaderBlobs(accountID: accountID, keys: [(folderID, messageID)]).first.map(decodeStoredHeader)
    }

    /// Bulk lookup for a delta or a list touching headers outside the current in-memory page.
    public func headers(accountID: String, folderID: String, ids: Set<String>) async throws -> [MessageHeader] {
        try validateIdentifier(accountID)
        try validateIdentifier(folderID)
        let keys = ids.filter(Self.isValidIdentifier).map { (folderID: folderID, messageID: $0) }
        return try Self.chunked(keys, maxSize: Self.sqlChunkSize).flatMap { chunk in
            try decodeStoredHeaders(readHeaderBlobs(accountID: accountID, keys: chunk))
        }
    }

    /// Returns the cached `blobId` for `messageID`, if known.
    public func blobID(accountID: String, messageID: String) async throws -> String? {
        try validateIdentifier(accountID)
        try validateIdentifier(messageID)
        return try readRows("""
        SELECT blob_id FROM jmap_headers
        WHERE account_id = ? AND message_id = ? AND blob_id IS NOT NULL AND blob_id != ''
        LIMIT 1;
        """, bindings: [.text(accountID), .text(messageID)]) { string($0, column: 0) }.first ?? nil
    }

    /// Returns all cached headers for `accountID` sharing `threadID`, ordered oldest-first.
    public func conversationHeaders(
        accountID: String,
        threadID: String
    ) async throws -> [MessageHeader] {
        try validateIdentifier(accountID)
        try validateIdentifier(threadID)
        return try decodeStoredHeaders(readBlobs("""
        SELECT header_json FROM jmap_headers
        WHERE account_id = ? AND thread_id = ?
        ORDER BY received_at ASC, message_id ASC;
        """, bindings: [.text(accountID), .text(threadID)]))
    }

    /// Searches cached headers for `accountID` matching `query`, deduplicated by message ID and sorted newest-first.
    ///
    /// Throws `CancellationError` when the calling task is cancelled.
    public func searchCachedHeaders(
        accountID: String,
        query: SearchQuery
    ) async throws -> [MessageHeader] {
        try validateIdentifier(accountID)
        var clauses = ["account_id = ?"]
        var bindings: [Binding] = [.text(accountID)]

        if let folderScope = query.folderScope, !folderScope.isEmpty {
            let sortedFolders = folderScope.sorted()
            if sortedFolders.count == 1, let single = sortedFolders.first {
                clauses.append("folder_id = ?")
                bindings.append(.text(single))
            } else {
                let placeholders = Array(repeating: "?", count: sortedFolders.count).joined(separator: ", ")
                clauses.append("folder_id IN (\(placeholders))")
                bindings.append(contentsOf: sortedFolders.map { .text($0) })
            }
        }
        if let isUnread = query.isUnread {
            clauses.append("is_read = ?")
            bindings.append(.int64(isUnread ? 0 : 1))
        }
        if let isFlagged = query.isFlagged {
            clauses.append("is_flagged = ?")
            bindings.append(.int64(isFlagged ? 1 : 0))
        }
        if let hasAttachments = query.hasAttachments {
            clauses.append("has_attachments = ?")
            bindings.append(.int64(hasAttachments ? 1 : 0))
        }
        if let dateRange = query.dateRange {
            clauses.append("received_at >= ?")
            bindings.append(.double(dateRange.lowerBound.timeIntervalSince1970))
            clauses.append("received_at <= ?")
            bindings.append(.double(dateRange.upperBound.timeIntervalSince1970))
        }

        // Only the keys are read at once. The rows follow in chunks, so that a long search holds little in memory,
        // lets other reads in between, and stops soon after it is cancelled.
        var keys = try readRows("""
        SELECT folder_id, message_id FROM jmap_headers
        WHERE \(clauses.joined(separator: " AND "))
        ORDER BY received_at DESC, message_id ASC, folder_id ASC;
        """, bindings: bindings) { row in
            (folderID: string(row, column: 0) ?? "", messageID: string(row, column: 1) ?? "")
        }

        let prepared = query.prepared()
        let needles = JMAPHeaderTextCache.needles(of: prepared)
        let known = needles.isEmpty ? [:] : headerTexts.texts(accountID: accountID)
        if !known.isEmpty {
            keys.removeAll { key in
                known[key.folderID]?[key.messageID].map { !JMAPHeaderTextCache.canMatch($0, needles: needles) } ?? false
            }
        }
        var results: [MessageHeader] = []
        var seenIDs: Set<String> = []
        for chunk in Self.chunked(keys, maxSize: Self.searchChunkSize) {
            try Task.checkCancellation()
            let revision = headerTexts.currentRevision
            let blobs = try readHeaderBlobs(
                accountID: accountID, keys: chunk.lazy.filter { !seenIDs.contains($0.messageID) }
            )
            let rows = try mapStoredHeaders(blobs) { header in
                let isNew = !needles.isEmpty && known[header.folderID]?[header.id] == nil
                return (
                    header: header,
                    text: isNew ? JMAPHeaderTextCache.text(for: header) : nil,
                    isMatch: prepared.matches(header)
                )
            }
            headerTexts.add(
                rows.compactMap { row in row.text.map { (row.header, $0) } }, accountID: accountID, readAt: revision
            )
            for row in rows where row.isMatch && seenIDs.insert(row.header.id).inserted {
                results.append(row.header)
            }
        }
        return results
    }

    // MARK: - Header Mutations & Delta Sync

    /// Atomically replaces all cached headers for `folderID`.
    public func replaceFolderHeaders(
        _ headers: [MessageHeader],
        blobIDsByMessageID: [String: String],
        serverReceivedAtByMessageID: [String: Date] = [:],
        accountID: String,
        folderID: String
    ) async throws {
        try validateIdentifier(accountID)
        try validateIdentifier(folderID)
        for header in headers {
            try validateIdentifier(header.id)
        }
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                try execute(
                    "DELETE FROM jmap_headers WHERE account_id = ? AND folder_id = ?;",
                    bindings: [.text(accountID), .text(folderID)]
                )
                for header in headers {
                    let normalized = header.folderID == folderID
                        ? header
                        : Self.headerWithFolderID(header, folderID: folderID)
                    try upsertHeaderUnlocked(
                        normalized,
                        blobID: blobIDsByMessageID[header.id],
                        serverReceivedAt: serverReceivedAtByMessageID[header.id],
                        accountID: accountID
                    )
                }
            }
            headerTexts.forget(accountID: accountID, folderID: folderID)
        }
    }

    /// Atomically upserts headers into `jmap_headers`, optionally pruning stale entries whose
    /// `server_received_at` is strictly greater than `pruneStrictlyNewerThanServerReceivedAt`
    /// in `pruneFolderID` and absent from `headers`.
    public func upsertHeaders(
        _ headers: [MessageHeader],
        blobIDsByMessageID: [String: String],
        serverReceivedAtByMessageID: [String: Date] = [:],
        accountID: String,
        pruneFolderID: String? = nil,
        pruneStrictlyNewerThanServerReceivedAt: Date? = nil
    ) async throws {
        try validateIdentifier(accountID)
        if let pruneFolderID {
            try validateIdentifier(pruneFolderID)
        }
        for header in headers {
            try validateIdentifier(header.id)
            try validateIdentifier(header.folderID)
        }
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                if let pruneFolderID, let cutoff = pruneStrictlyNewerThanServerReceivedAt {
                    let keepingIDs = Set(headers.filter { $0.folderID == pruneFolderID }.map(\.id))
                    try pruneFolderWindowUnlocked(
                        accountID: accountID,
                        folderID: pruneFolderID,
                        strictlyNewerThanServerReceivedAt: cutoff,
                        keepingMessageIDs: keepingIDs
                    )
                }
                for header in headers {
                    try upsertHeaderUnlocked(
                        header,
                        blobID: blobIDsByMessageID[header.id],
                        serverReceivedAt: serverReceivedAtByMessageID[header.id],
                        accountID: accountID
                    )
                }
            }
        }
    }

    /// Atomically removes headers, bodies, and raw sources for `messageIDs` under `accountID`,
    /// returning removed message IDs grouped by the folder IDs they belonged to.
    @discardableResult
    public func removeMessages(accountID: String, messageIDs: [String]) async throws -> [String: [String]] {
        try validateIdentifier(accountID)
        guard !messageIDs.isEmpty else { return [:] }
        for id in messageIDs {
            try validateIdentifier(id)
        }
        return try lock.withLock {
            try inTransaction {
                var removedByFolder: [String: [String]] = [:]
                changedMessageIDs[accountID, default: []].formUnion(messageIDs)
                for chunk in Self.chunked(messageIDs, maxSize: Self.sqlChunkSize) {
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let bindings: [Binding] = [.text(accountID)] + chunk.map { .text($0) }
                    let lookup = try prepare("""
                    SELECT folder_id, message_id FROM jmap_headers
                    WHERE account_id = ? AND message_id IN (\(placeholders));
                    """)
                    defer { sqlite3_finalize(lookup) }
                    bindAll(bindings, to: lookup)
                    while sqlite3_step(lookup) == SQLITE_ROW {
                        if let folderID = string(lookup, column: 0),
                           let messageID = string(lookup, column: 1) {
                            removedByFolder[folderID, default: []].append(messageID)
                        }
                    }
                    try execute(
                        "DELETE FROM jmap_headers WHERE account_id = ? AND message_id IN (\(placeholders));",
                        bindings: bindings
                    )
                    try execute(
                        "DELETE FROM jmap_bodies WHERE account_id = ? AND message_id IN (\(placeholders));",
                        bindings: bindings
                    )
                    try execute(
                        "DELETE FROM jmap_raw_sources WHERE account_id = ? AND message_id IN (\(placeholders));",
                        bindings: bindings
                    )
                }
                return removedByFolder
            }
        }
    }

    /// Atomically removes all cached headers across every folder for `accountID`.
    public func clearAllHeaders(accountID: String) async throws {
        try validateIdentifier(accountID)
        try lock.withLock {
            try inTransaction {
                try execute(
                    "DELETE FROM jmap_headers WHERE account_id = ?;",
                    bindings: [.text(accountID)]
                )
            }
            headerTexts.forget(accountID: accountID, folderID: nil)
        }
    }

    /// Transactionally mutates cached headers for `messageIDs` across all folders and returns affected folder IDs.
    public func updateHeaders(
        accountID: String,
        messageIDs: [String],
        mutate: @Sendable (inout MessageHeader) -> Void
    ) async throws -> [String] {
        try validateIdentifier(accountID)
        guard !messageIDs.isEmpty else { return [] }
        for id in messageIDs {
            try validateIdentifier(id)
        }
        return try lock.withLock {
            try inTransaction {
                var affectedFolders: Set<String> = []
                for chunk in Self.chunked(messageIDs, maxSize: Self.sqlChunkSize) {
                    let rows = try readHeaderRowsUnlocked(accountID: accountID, messageIDs: chunk)
                    for row in rows {
                        var updated = row.header
                        mutate(&updated)
                        try upsertHeaderUnlocked(updated, blobID: row.blobID, accountID: accountID)
                        affectedFolders.insert(updated.folderID)
                    }
                }
                return Array(affectedFolders).sorted()
            }
        }
    }

    /// Transactionally moves cached headers for `messageIDs` into `toFolderID`,
    /// returning removed message IDs grouped by their prior source folder IDs.
    @discardableResult
    public func moveHeaders(
        accountID: String,
        messageIDs: [String],
        toFolderID: String
    ) async throws -> [String: [String]] {
        try validateIdentifier(accountID)
        try validateIdentifier(toFolderID)
        guard !messageIDs.isEmpty else { return [:] }
        for id in messageIDs {
            try validateIdentifier(id)
        }
        return try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                var removedByFolder: [String: [String]] = [:]
                for chunk in Self.chunked(messageIDs, maxSize: Self.sqlChunkSize) {
                    let rows = try readHeaderRowsUnlocked(accountID: accountID, messageIDs: chunk)
                    var uniqueByMessageID: [String: (header: MessageHeader, blobID: String?)] = [:]
                    for row in rows {
                        if row.header.folderID != toFolderID {
                            removedByFolder[row.header.folderID, default: []].append(row.header.id)
                        }
                        if uniqueByMessageID[row.header.id] == nil || row.header.folderID == toFolderID {
                            uniqueByMessageID[row.header.id] = row
                        }
                    }
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let deleteBindings: [Binding] = [.text(accountID), .text(toFolderID)] + chunk.map { .text($0) }
                    try execute(
                        """
                        DELETE FROM jmap_headers
                        WHERE account_id = ? AND folder_id != ? AND message_id IN (\(placeholders));
                        """,
                        bindings: deleteBindings
                    )
                    for (_, entry) in uniqueByMessageID {
                        let moved = Self.headerWithFolderID(entry.header, folderID: toFolderID)
                        try upsertHeaderUnlocked(moved, blobID: entry.blobID, accountID: accountID)
                    }
                }
                return removedByFolder
            }
        }
    }

    /// Transactionally copies cached headers for `messageIDs` into `toFolderID` while keeping existing memberships.
    public func copyHeaders(
        accountID: String,
        messageIDs: [String],
        toFolderID: String
    ) async throws {
        try validateIdentifier(accountID)
        try validateIdentifier(toFolderID)
        guard !messageIDs.isEmpty else { return }
        for id in messageIDs {
            try validateIdentifier(id)
        }
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                for chunk in Self.chunked(messageIDs, maxSize: Self.sqlChunkSize) {
                    let rows = try readHeaderRowsUnlocked(accountID: accountID, messageIDs: chunk)
                    var uniqueByMessageID: [String: (header: MessageHeader, blobID: String?)] = [:]
                    for row in rows where uniqueByMessageID[row.header.id] == nil {
                        uniqueByMessageID[row.header.id] = row
                    }
                    for (_, entry) in uniqueByMessageID {
                        let copied = Self.headerWithFolderID(entry.header, folderID: toFolderID)
                        try upsertHeaderUnlocked(copied, blobID: entry.blobID, accountID: accountID)
                    }
                }
            }
        }
    }

    /// Atomically applies incremental `Email/changes` upserts, deletions, and `newEmailState`.
    public func applyEmailChanges(
        accountID: String,
        newEmailState: String?,
        upsertedEmails: [JMAPEmailCacheUpsert],
        destroyedIDs: [String]
    ) async throws {
        try validateIdentifier(accountID)
        for destroyedID in destroyedIDs {
            try validateIdentifier(destroyedID)
        }
        for item in upsertedEmails {
            try validateIdentifier(item.messageID)
            for folderID in item.activeFolderIDs {
                try validateIdentifier(folderID)
            }
        }
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                if let newEmailState {
                    try execute(
                        "UPDATE jmap_accounts SET email_state = ? WHERE account_id = ?;",
                        bindings: [.text(newEmailState), .text(accountID)]
                    )
                }
                changedMessageIDs[accountID, default: []].formUnion(destroyedIDs + upsertedEmails.map(\.messageID))
                for chunk in Self.chunked(destroyedIDs, maxSize: Self.sqlChunkSize) {
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let bindings: [Binding] = [.text(accountID)] + chunk.map { .text($0) }
                    try execute(
                        "DELETE FROM jmap_headers WHERE account_id = ? AND message_id IN (\(placeholders));",
                        bindings: bindings
                    )
                    try execute(
                        "DELETE FROM jmap_bodies WHERE account_id = ? AND message_id IN (\(placeholders));",
                        bindings: bindings
                    )
                    try execute(
                        "DELETE FROM jmap_raw_sources WHERE account_id = ? AND message_id IN (\(placeholders));",
                        bindings: bindings
                    )
                }
                for item in upsertedEmails {
                    let activeFolders = item.activeFolderIDs.sorted()
                    if activeFolders.isEmpty {
                        try execute(
                            "DELETE FROM jmap_headers WHERE account_id = ? AND message_id = ?;",
                            bindings: [.text(accountID), .text(item.messageID)]
                        )
                    } else {
                        let placeholders = Array(repeating: "?", count: activeFolders.count).joined(separator: ", ")
                        let deleteBindings: [Binding] = [.text(accountID), .text(item.messageID)]
                            + activeFolders.map { .text($0) }
                        try execute(
                            """
                            DELETE FROM jmap_headers
                            WHERE account_id = ? AND message_id = ? AND folder_id NOT IN (\(placeholders));
                            """,
                            bindings: deleteBindings
                        )
                        for folderID in activeFolders {
                            if let header = item.headersByFolder[folderID] {
                                try upsertHeaderUnlocked(
                                    header,
                                    blobID: item.blobID,
                                    serverReceivedAt: item.serverReceivedAt,
                                    accountID: accountID
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Bodies & Raw Sources

    /// Returns a cached parsed message body for `messageID`, or `nil` on a cache miss.
    public func body(accountID: String, messageID: String) async throws -> MessageBody? {
        try validateIdentifier(accountID)
        try validateIdentifier(messageID)
        let stored = try readBlobs("""
        SELECT body_json FROM jmap_bodies
        WHERE account_id = ? AND message_id = ?
        LIMIT 1;
        """, bindings: [.text(accountID), .text(messageID)])
        return try stored.first.map { try decodeStored(MessageBody.self, from: $0) }
    }

    /// Persists a parsed message body for `accountID`.
    public func saveBody(_ body: MessageBody, accountID: String) async throws {
        try validateIdentifier(accountID)
        try validateIdentifier(body.messageID)
        let data = try cipher.seal(Self.encoder.encode(body))
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                try execute("""
                INSERT INTO jmap_bodies (account_id, message_id, body_json)
                VALUES (?, ?, ?)
                ON CONFLICT(account_id, message_id) DO UPDATE SET body_json = excluded.body_json;
                """, bindings: [.text(accountID), .text(body.messageID), .blob(data)])
            }
        }
    }

    /// Returns cached raw RFC 5322 bytes for `messageID`, or `nil` on a cache miss.
    public func rawSource(accountID: String, messageID: String) async throws -> Data? {
        try validateIdentifier(accountID)
        try validateIdentifier(messageID)
        let stored = try readRows("""
        SELECT raw_data FROM jmap_raw_sources
        WHERE account_id = ? AND message_id = ?
        LIMIT 1;
        """, bindings: [.text(accountID), .text(messageID)]) { blob($0, column: 0) ?? Data() }
        return try stored.first.map(cipher.open)
    }

    /// Persists raw RFC 5322 bytes for `messageID` under `accountID`.
    public func saveRawSource(_ data: Data, accountID: String, messageID: String) async throws {
        try validateIdentifier(accountID)
        try validateIdentifier(messageID)
        let sealed = try cipher.seal(data)
        try lock.withLock {
            try inTransaction {
                try ensureAccountRowUnlocked(accountID: accountID)
                try execute("""
                INSERT INTO jmap_raw_sources (account_id, message_id, raw_data)
                VALUES (?, ?, ?)
                ON CONFLICT(account_id, message_id) DO UPDATE SET raw_data = excluded.raw_data;
                """, bindings: [.text(accountID), .text(messageID), .blob(sealed)])
            }
        }
    }

    // MARK: - Account Removal & Diagnostics

    /// Removes every cached row for `accountID` across all tables without affecting other accounts.
    public func removeAccount(accountID: String) async throws {
        try validateIdentifier(accountID)
        try lock.withLock {
            try inTransaction {
                try execute("DELETE FROM jmap_raw_sources WHERE account_id = ?;", bindings: [.text(accountID)])
                try execute("DELETE FROM jmap_bodies WHERE account_id = ?;", bindings: [.text(accountID)])
                try execute("DELETE FROM jmap_headers WHERE account_id = ?;", bindings: [.text(accountID)])
                try execute("DELETE FROM jmap_mailboxes WHERE account_id = ?;", bindings: [.text(accountID)])
                try execute("DELETE FROM jmap_accounts WHERE account_id = ?;", bindings: [.text(accountID)])
            }
            headerTexts.forget(accountID: accountID, folderID: nil)
        }
    }

    /// Returns the number of distinct cached messages for `accountID`.
    public func cachedMessageCount(accountID: String) async throws -> Int {
        try validateIdentifier(accountID)
        return try readRows("""
        SELECT COUNT(DISTINCT message_id) FROM jmap_headers WHERE account_id = ?;
        """, bindings: [.text(accountID)]) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }

    /// Returns the approximate cached payload byte count for `accountID`.
    public func cacheSizeBytes(accountID: String) async throws -> Int {
        try validateIdentifier(accountID)
        return try readRows("""
        SELECT
            COALESCE((SELECT SUM(LENGTH(header_json)) FROM jmap_headers WHERE account_id = ?), 0) +
            COALESCE((SELECT SUM(LENGTH(body_json)) FROM jmap_bodies WHERE account_id = ?), 0) +
            COALESCE((SELECT SUM(LENGTH(raw_data)) FROM jmap_raw_sources WHERE account_id = ?), 0) +
            COALESCE((SELECT SUM(LENGTH(folder_json)) FROM jmap_mailboxes WHERE account_id = ?), 0);
        """, bindings: Array(repeating: .text(accountID), count: 4)) { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }

    // MARK: - Schema & Pragmas

    private func configureAndMigrate(isDiskBacked: Bool) throws {
        try execRaw("PRAGMA foreign_keys = ON;")
        if isDiskBacked {
            try execRaw("PRAGMA journal_mode = WAL;")
        }
        let version = try readUserVersionUnlocked()
        switch version {
        case 0:
            try inTransaction {
                try execRaw(Self.schemaSQL)
                try execRaw("PRAGMA user_version = \(Self.currentSchemaVersion);")
            }
        case Self.currentSchemaVersion:
            if isDiskBacked { recoverFromReplacedKey() }
        default:
            // Refuse to open any newer schema version without modifying or wiping data.
            throw JMAPAccountStoreError.unknownSchemaVersion(
                found: version,
                supported: Self.currentSchemaVersion
            )
        }
    }

    /// Empties the cache when its encryption key is gone. Everything in it comes back from the server.
    private func recoverFromReplacedKey() {
        guard let database else { return }
        LocalStoreKeyRecovery(database: database, cipher: cipher).recoverIfKeyWasReplaced(
            mayContainEncryptedRows: true,
            columns: [
                .init("jmap_accounts", "identities_json"),
                .init("jmap_accounts", "capabilities_json"),
                .init("jmap_mailboxes", "folder_json"),
                .init("jmap_headers", "header_json"),
                .init("jmap_bodies", "body_json"),
                .init("jmap_raw_sources", "raw_data")
            ]
        ) {
            for table in ["jmap_raw_sources", "jmap_bodies", "jmap_headers", "jmap_mailboxes", "jmap_accounts"] {
                try execRaw("DELETE FROM \(table);")
            }
        }
    }

    private func readUserVersionUnlocked() throws -> Int {
        let statement = try prepare("PRAGMA user_version;")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw JMAPAccountStoreError.executeFailed(lastErrorMessage())
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: - Unlocked SQL Helpers

    private func readAccountState(accountID: String) throws -> JMAPAccountSyncState? {
        let stored = try readRows("""
        SELECT primary_account_id, mailbox_state, email_state,
               identities_json, capabilities_json, last_successful_sync_at
        FROM jmap_accounts
        WHERE account_id = ?
        LIMIT 1;
        """, bindings: [.text(accountID)]) { row in
            (
                primaryAccountID: string(row, column: 0),
                mailboxState: string(row, column: 1),
                emailState: string(row, column: 2),
                identities: blob(row, column: 3),
                capabilities: blob(row, column: 4),
                lastSync: double(row, column: 5)
            )
        }.first
        guard let stored else { return nil }
        return try JMAPAccountSyncState(
            accountID: accountID,
            primaryAccountID: stored.primaryAccountID,
            mailboxState: stored.mailboxState,
            emailState: stored.emailState,
            identities: stored.identities.map { try decodeStored([JMAPIdentity].self, from: $0) } ?? [],
            capabilities: stored.capabilities.map { try decodeStored([String: JMAPJSONValue].self, from: $0) } ?? [:],
            lastSuccessfulSyncAt: stored.lastSync.map { Date(timeIntervalSince1970: $0) }
        )
    }

    private func readMailboxes(accountID: String) throws -> [JMAPMailbox] {
        try readBlobs("""
        SELECT folder_json FROM jmap_mailboxes
        WHERE account_id = ?
        ORDER BY sort_order ASC, mailbox_id ASC;
        """, bindings: [.text(accountID)]).map { try decodeStored(JMAPMailbox.self, from: $0) }
    }

    private func ensureAccountRowUnlocked(accountID: String) throws {
        try execute(
            "INSERT OR IGNORE INTO jmap_accounts (account_id) VALUES (?);",
            bindings: [.text(accountID)]
        )
    }

    private func upsertMailboxUnlocked(_ mailbox: JMAPMailbox, accountID: String) throws {
        let data = try cipher.seal(Self.encoder.encode(mailbox))
        try execute("""
        INSERT INTO jmap_mailboxes (
            account_id, mailbox_id, sort_order, unread_count, total_count, folder_json
        )
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id, mailbox_id) DO UPDATE SET
            sort_order = excluded.sort_order,
            unread_count = excluded.unread_count,
            total_count = excluded.total_count,
            folder_json = excluded.folder_json;
        """, bindings: [
            .text(accountID),
            .text(mailbox.id),
            .int64(Int64(mailbox.sortOrder)),
            .int64(Int64(mailbox.unreadEmails)),
            .int64(Int64(mailbox.totalEmails)),
            .blob(data)
        ])
    }

    private func upsertHeaderUnlocked(
        _ header: MessageHeader,
        blobID: String?,
        serverReceivedAt: Date? = nil,
        accountID: String
    ) throws {
        changedMessageIDs[accountID, default: []].insert(header.id)
        let data = try cipher.seal(Self.encoder.encode(header))
        let threadID = header.threadID.isEmpty ? header.id : header.threadID
        try execute("""
        INSERT INTO jmap_headers (
            account_id, folder_id, message_id, thread_id, received_at, server_received_at,
            is_read, is_flagged, has_attachments, blob_id, header_json
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id, folder_id, message_id) DO UPDATE SET
            thread_id = excluded.thread_id,
            received_at = excluded.received_at,
            server_received_at = COALESCE(excluded.server_received_at, jmap_headers.server_received_at),
            is_read = excluded.is_read,
            is_flagged = excluded.is_flagged,
            has_attachments = excluded.has_attachments,
            blob_id = COALESCE(excluded.blob_id, jmap_headers.blob_id),
            header_json = excluded.header_json;
        """, bindings: [
            .text(accountID),
            .text(header.folderID),
            .text(header.id),
            .text(threadID),
            .double(header.date.timeIntervalSince1970),
            .optionalDouble(serverReceivedAt?.timeIntervalSince1970),
            .int64(header.isRead ? 1 : 0),
            .int64(header.isFlagged ? 1 : 0),
            .int64(header.hasAttachments ? 1 : 0),
            .optionalText(blobID),
            .blob(data)
        ])
    }

    private func pruneFolderWindowUnlocked(
        accountID: String,
        folderID: String,
        strictlyNewerThanServerReceivedAt cutoff: Date,
        keepingMessageIDs: Set<String>
    ) throws {
        let sortedKeeping = keepingMessageIDs.sorted()
        if sortedKeeping.isEmpty {
            try execute("""
            DELETE FROM jmap_headers
            WHERE account_id = ? AND folder_id = ?
              AND server_received_at IS NOT NULL
              AND server_received_at > ?;
            """, bindings: [.text(accountID), .text(folderID), .double(cutoff.timeIntervalSince1970)])
            return
        }
        let placeholders = Array(repeating: "?", count: sortedKeeping.count).joined(separator: ", ")
        let bindings: [Binding] = [
            .text(accountID),
            .text(folderID),
            .double(cutoff.timeIntervalSince1970)
        ] + sortedKeeping.map { .text($0) }
        try execute("""
        DELETE FROM jmap_headers
        WHERE account_id = ? AND folder_id = ?
          AND server_received_at IS NOT NULL
          AND server_received_at > ?
          AND message_id NOT IN (\(placeholders));
        """, bindings: bindings)
    }

    private func readHeaderRowsUnlocked(
        accountID: String,
        messageIDs: [String]
    ) throws -> [(header: MessageHeader, blobID: String?)] {
        guard !messageIDs.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: messageIDs.count).joined(separator: ", ")
        let statement = try prepare("""
        SELECT blob_id, header_json FROM jmap_headers
        WHERE account_id = ? AND message_id IN (\(placeholders));
        """)
        defer { sqlite3_finalize(statement) }
        bindAll([.text(accountID)] + messageIDs.map { .text($0) }, to: statement)

        var results: [(MessageHeader, String?)] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            let blobID = string(statement, column: 0)
            guard let data = blob(statement, column: 1) else {
                throw JMAPAccountStoreError.malformedStoredRecord
            }
            let header = try decodeStoredHeader(data)
            results.append((header, blobID))
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else {
            throw JMAPAccountStoreError.executeFailed(lastErrorMessage())
        }
        return results
    }

    // MARK: - Low-Level SQLite Utilities

    private enum Binding {
        case text(String)
        case optionalText(String?)
        case int64(Int64)
        case double(Double)
        case optionalDouble(Double?)
        case blob(Data)
    }

    private func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try execRaw("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execRaw("COMMIT;")
            for (accountID, messageIDs) in changedMessageIDs {
                headerTexts.forget(accountID: accountID, messageIDs: messageIDs)
            }
            changedMessageIDs = [:]
            return result
        } catch {
            changedMessageIDs = [:]
            try? execRaw("ROLLBACK;")
            throw error
        }
    }

    private func execRaw(_ sql: String) throws {
        guard let database else {
            throw JMAPAccountStoreError.openFailed("database closed")
        }
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? lastErrorMessage()
            sqlite3_free(errorPointer)
            throw JMAPAccountStoreError.executeFailed(message)
        }
    }

    private func prepare(_ sql: String, on connection: OpaquePointer? = nil) throws -> OpaquePointer {
        guard let target = connection ?? database else {
            throw JMAPAccountStoreError.openFailed("database closed")
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(target, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else {
            throw JMAPAccountStoreError.prepareFailed(String(cString: sqlite3_errmsg(target)))
        }
        return statement
    }

    private func execute(_ sql: String, bindings: [Binding]) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindAll(bindings, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw JMAPAccountStoreError.executeFailed(lastErrorMessage())
        }
    }

    private func bindAll(_ bindings: [Binding], to statement: OpaquePointer) {
        for (index, binding) in bindings.enumerated() {
            let column = Int32(index + 1)
            switch binding {
            case .text(let value):
                sqlite3_bind_text(statement, column, value, -1, Self.transient)
            case .optionalText(let value):
                if let value {
                    sqlite3_bind_text(statement, column, value, -1, Self.transient)
                } else {
                    sqlite3_bind_null(statement, column)
                }
            case .int64(let value):
                sqlite3_bind_int64(statement, column, value)
            case .double(let value):
                sqlite3_bind_double(statement, column, value)
            case .optionalDouble(let value):
                if let value {
                    sqlite3_bind_double(statement, column, value)
                } else {
                    sqlite3_bind_null(statement, column)
                }
            case .blob(let data):
                if data.isEmpty {
                    sqlite3_bind_blob(statement, column, "", 0, Self.transient)
                } else {
                    _ = data.withUnsafeBytes { rawBuffer in
                        sqlite3_bind_blob(
                            statement,
                            column,
                            rawBuffer.baseAddress,
                            Int32(data.count),
                            Self.transient
                        )
                    }
                }
            }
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

    private func double(_ statement: OpaquePointer, column: Int32) -> Double? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(statement, column)
    }

    private func blob(_ statement: OpaquePointer, column: Int32) -> Data? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else {
            return nil
        }
        let byteCount = Int(sqlite3_column_bytes(statement, column))
        guard byteCount > 0 else { return Data() }
        guard let pointer = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: pointer, count: byteCount)
    }

    private func requiredBlob(_ statement: OpaquePointer) throws -> Data {
        guard let data = blob(statement, column: 0) else { throw JMAPAccountStoreError.malformedStoredRecord }
        return data
    }

    private func decodeStored<Value: Decodable>(
        _ type: Value.Type,
        from data: Data,
        using decoder: JSONDecoder = SQLiteJMAPAccountStore.decoder
    ) throws -> Value {
        let plaintext = try cipher.open(data)
        guard let value = try? decoder.decode(type, from: plaintext) else {
            throw JMAPAccountStoreError.malformedStoredRecord
        }
        return value
    }

    private func decodeStoredHeader(_ data: Data) throws -> MessageHeader {
        try decodeStored(MessageHeader.self, from: data)
    }

    private func decodeStoredHeaders(_ blobs: [Data]) throws -> [MessageHeader] {
        try mapStoredHeaders(blobs) { $0 }
    }

    /// Decrypts headers and returns the result of `transform` for each, in order. Large batches use several cores.
    private func mapStoredHeaders<Output>(
        _ blobs: [Data],
        transform: @Sendable (MessageHeader) -> Output
    ) throws -> [Output] {
        guard blobs.count >= Self.parallelDecodeThreshold else {
            return try blobs.map { try transform(decodeStoredHeader($0)) }
        }
        let workerCount = min(max(2, ProcessInfo.processInfo.activeProcessorCount), 8)
        let chunks = Self.chunked(blobs, maxSize: (blobs.count + workerCount - 1) / workerCount)
        var results = [Result<[Output], Error>?](repeating: nil, count: chunks.count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: chunks.count) { index in
                let decoder = Self.makeDecoder()
                slots[index] = Result {
                    try chunks[index].map {
                        try transform(self.decodeStored(MessageHeader.self, from: $0, using: decoder))
                    }
                }
            }
        }
        return try results.flatMap { try $0?.get() ?? [] }
    }

    private func lastErrorMessage() -> String {
        guard let database else { return "database closed" }
        return String(cString: sqlite3_errmsg(database))
    }

    private func validateIdentifier(_ value: String) throws {
        guard Self.isValidIdentifier(value) else {
            throw JMAPAccountStoreError.invalidIdentifier
        }
    }

    private static func isValidIdentifier(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("\0")
    }

    private static func headerWithFolderID(_ header: MessageHeader, folderID: String) -> MessageHeader {
        MessageHeader(
            id: header.id,
            threadID: header.threadID,
            folderID: folderID,
            from: header.from,
            replyTo: header.replyTo,
            to: header.to,
            cc: header.cc,
            bcc: header.bcc,
            subject: header.subject,
            snippet: header.snippet,
            date: header.date,
            internalDate: header.internalDate,
            isRead: header.isRead,
            isFlagged: header.isFlagged,
            isAnswered: header.isAnswered,
            isForwarded: header.isForwarded,
            hasAttachments: header.hasAttachments,
            flagColor: header.flagColor,
            messageID: header.messageID,
            inReplyTo: header.inReplyTo,
            references: header.references,
            labels: header.labels
        )
    }

    private static func chunked<T>(_ items: [T], maxSize: Int) -> [[T]] {
        guard !items.isEmpty else { return [] }
        let limit = max(1, maxSize)
        var chunks: [[T]] = []
        var index = 0
        while index < items.count {
            let end = min(index + limit, items.count)
            chunks.append(Array(items[index ..< end]))
            index = end
        }
        return chunks
    }

    private static func applyDatabaseFileProtection(databaseURL: URL) {
        if let root = BrevStoreProtection.storeRoot(),
           databaseURL.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path) {
            BrevStoreProtection.applyProtection()
        }
        for suffix in ["", "-wal", "-shm"] {
            let fileURL = URL(fileURLWithPath: databaseURL.path + suffix)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                applyFileProtection(at: fileURL)
            }
        }
    }

    private static func applyFileProtection(at url: URL) {
        #if os(iOS)
        // Best-effort iOS file protection matching ADR-0082 Layer A (`BrevStoreProtection`).
        // Unsigned builds and simulator quirks must never prevent opening the cache.
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #else
        _ = url
        #endif
    }

    private static let schemaSQL = """
    CREATE TABLE IF NOT EXISTS jmap_accounts (
        account_id TEXT PRIMARY KEY NOT NULL,
        primary_account_id TEXT,
        mailbox_state TEXT,
        email_state TEXT,
        identities_json BLOB,
        capabilities_json BLOB,
        last_successful_sync_at REAL
    );
    CREATE TABLE IF NOT EXISTS jmap_mailboxes (
        account_id TEXT NOT NULL,
        mailbox_id TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        unread_count INTEGER NOT NULL DEFAULT 0,
        total_count INTEGER NOT NULL DEFAULT 0,
        folder_json BLOB NOT NULL,
        PRIMARY KEY (account_id, mailbox_id),
        FOREIGN KEY (account_id) REFERENCES jmap_accounts(account_id) ON DELETE CASCADE
    );
    CREATE INDEX IF NOT EXISTS jmap_mailboxes_account_order_idx
        ON jmap_mailboxes(account_id, sort_order ASC, mailbox_id ASC);
    CREATE TABLE IF NOT EXISTS jmap_headers (
        account_id TEXT NOT NULL,
        folder_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        thread_id TEXT NOT NULL,
        received_at REAL NOT NULL,
        server_received_at REAL,
        is_read INTEGER NOT NULL DEFAULT 0,
        is_flagged INTEGER NOT NULL DEFAULT 0,
        has_attachments INTEGER NOT NULL DEFAULT 0,
        blob_id TEXT,
        header_json BLOB NOT NULL,
        PRIMARY KEY (account_id, folder_id, message_id),
        FOREIGN KEY (account_id) REFERENCES jmap_accounts(account_id) ON DELETE CASCADE
    );
    CREATE INDEX IF NOT EXISTS jmap_headers_folder_received_idx
        ON jmap_headers(account_id, folder_id, received_at DESC, message_id ASC);
    CREATE INDEX IF NOT EXISTS jmap_headers_thread_idx
        ON jmap_headers(account_id, thread_id, received_at ASC, message_id ASC);
    CREATE INDEX IF NOT EXISTS jmap_headers_message_idx
        ON jmap_headers(account_id, message_id);
    CREATE TABLE IF NOT EXISTS jmap_bodies (
        account_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        body_json BLOB NOT NULL,
        PRIMARY KEY (account_id, message_id),
        FOREIGN KEY (account_id) REFERENCES jmap_accounts(account_id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS jmap_raw_sources (
        account_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        raw_data BLOB NOT NULL,
        PRIMARY KEY (account_id, message_id),
        FOREIGN KEY (account_id) REFERENCES jmap_accounts(account_id) ON DELETE CASCADE
    );
    """
}

public extension JMAPAccountStore {
    /// Reads the skipped headers too when a store has no offset query.
    func headers(accountID: String, folderID: String, limit: Int, offset: Int) async throws -> [MessageHeader] {
        let (end, overflows) = max(0, offset).addingReportingOverflow(max(0, limit))
        guard !overflows else { return [] }
        return try await Array(
            headers(accountID: accountID, folderID: folderID, limit: end, since: nil).dropFirst(max(0, offset))
        )
    }

    /// Picks the headers out of one read of the folder when a store has no bulk query.
    func headers(accountID: String, folderID: String, ids: Set<String>) async throws -> [MessageHeader] {
        guard !ids.isEmpty else { return [] }
        return try await headers(accountID: accountID, folderID: folderID, limit: nil, since: nil)
            .filter { ids.contains($0.id) }
    }
}
