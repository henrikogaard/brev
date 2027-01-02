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

/// SQLite-backed canonical Gmail account store.
public final class SQLiteGmailAccountStore: GmailReadCacheStore, GmailDraftStagingStore, GmailScheduledSendStore,
    GmailMessageSummaryScanning, GmailStoreAcceleratedRead, @unchecked Sendable {
    private static let currentSchemaVersion = 9
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let sqlBatchSize = 200
    private static let parallelDecodeThreshold = 64

    private let lock = NSLock()
    private let readLock = NSLock()
    private let database: OpaquePointer?
    private var readDatabase: OpaquePointer?
    /// Only for label counts, which take long in a big mailbox and must not hold up lists and bodies.
    private var countDatabase: OpaquePointer?
    private let maxStagedAttachmentBytes: Int
    private let cipher: LocalStoreCipher
    private let countLock = NSLock()
    // Accessed under `countLock`. SQLite advances data_version on commits from other connections.
    private var labelCountCache: [String: (version: Int64, counts: [String: GmailLabelCount])] = [:]
    /// How often the label rows have been counted from scratch (verification hook), also under `countLock`.
    private var labelCountScans = 0
    private var mutationVersion: UInt64 = 0

    /// Opens or creates a Gmail account database and migrates an empty schema.
    /// - Parameters:
    ///   - databaseURL: Local account database, including compose staging.
    ///   - maxStagedAttachmentBytes: Per-account attachment bound, default 25 MiB; values below one are clamped to one.
    ///   - cipher: Layer B AES-256-GCM payload cipher; defaults to `.defaultForDiskStore()` (persistent device-only Keychain
    /// outside test harnesses).
    ///   - onKeyRecovery: Receives drafts and scheduled sends that were lost because their encryption key is gone.
    public init(
        databaseURL: URL,
        maxStagedAttachmentBytes: Int = 25 * 1024 * 1024,
        cipher: LocalStoreCipher = .defaultForDiskStore(),
        onKeyRecovery: ([LocalStoreRecoveryLoss]) -> Void = { LocalStoreRecoveryLog.record($0) }
    ) throws {
        self.maxStagedAttachmentBytes = max(1, maxStagedAttachmentBytes)
        self.cipher = cipher
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &pointer, flags, nil) == SQLITE_OK else {
            sqlite3_close(pointer)
            throw GmailAccountStoreError.openFailed
        }
        database = pointer
        readDatabase = nil
        countDatabase = nil
        sqlite3_busy_timeout(pointer, 3000)

        do {
            try configureAndMigrate(onKeyRecovery: onKeyRecovery)
            // In WAL mode, a separate read-only connection allows search and
            // sender lookups to proceed without waiting behind sync writes.
            if databaseURL.path != ":memory:" {
                readDatabase = Self.openForReading(databaseURL)
                countDatabase = Self.openForReading(databaseURL)
            }
        } catch {
            // deinit closes the connections. It also runs when this initializer throws.
            if error is LocalStoreCipherError {
                throw error
            }
            throw error is GmailAccountStoreError ? error : GmailAccountStoreError.migrationFailed
        }
    }

    private static func openForReading(_ databaseURL: URL) -> OpaquePointer? {
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &pointer, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(pointer)
            return nil
        }
        sqlite3_busy_timeout(pointer, 3000)
        return pointer
    }

    deinit {
        // Closing without a connection does nothing.
        sqlite3_close(readDatabase)
        sqlite3_close(countDatabase)
        sqlite3_close(database)
    }

    /// Removes all canonical records and cached content for `accountID`.
    public func removeAccount(accountID: String) async throws {
        try validate(accountID: accountID)
        try lock.withLock {
            try begin()
            do {
                try clearStaging(accountID: accountID)
                try execute("DELETE FROM gmail_attachments WHERE account_id = ?;", bindings: [.text(accountID)])
                try execute("DELETE FROM gmail_raw_sources WHERE account_id = ?;", bindings: [.text(accountID)])
                try execute("DELETE FROM gmail_bodies WHERE account_id = ?;", bindings: [.text(accountID)])
                try deleteAccount(accountID: accountID)
                try commit()
                mutationVersion &+= 1
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    /// Returns current account state.
    public func accountState(accountID: String) async throws -> GmailAccountState? {
        try validate(accountID: accountID)
        return try readAccountState(accountID: accountID)
    }

    /// Atomically replaces all account data.
    public func replaceSnapshot(_ snapshot: GmailAccountSnapshot) async throws {
        try validate(snapshot: snapshot)
        try replaceSnapshotSynchronously(snapshot)
    }

    /// Atomically applies one history delta.
    public func apply(_ delta: GmailStoreDelta) async throws {
        try validate(accountID: delta.accountID)
        _ = try applySynchronously(delta)
    }

    /// Atomically applies one history delta and returns its exact before/after
    /// mutation version transition captured inside the SQLite write lock.
    public func applyReturningVersionTransition(
        _ delta: GmailStoreDelta
    ) async throws -> GmailStoreVersionTransition? {
        try validate(accountID: delta.accountID)
        return try applySynchronously(delta)
    }

    /// Lists account-wide messages in stable Gmail-ID order.
    public func messages(accountID: String) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        return try readMessages(accountID: accountID)
    }

    /// Current monotonic mutation version for cache coherence.
    public func currentMutationVersion() async -> UInt64 {
        lock.withLock { mutationVersion }
    }

    /// Fetches a batch of cached messages by ID in one SQLite query, decrypting outside the lock.
    public func messages(accountID: String, messageIDs: [String]) async throws -> [String: GmailMessage] {
        try validate(accountID: accountID)
        let uniqueIDs = Array(Set(messageIDs))
        guard !uniqueIDs.isEmpty else { return [:] }
        let rawPairs: [(String, Data)] = try withReadConnection { connection in
            var pairs: [(String, Data)] = []
            pairs.reserveCapacity(uniqueIDs.count)
            // Chunk IN-clauses to stay safely below SQLite's bind parameter limit.
            for start in stride(from: 0, to: uniqueIDs.count, by: Self.sqlBatchSize) {
                let slice = uniqueIDs[start ..< min(start + Self.sqlBatchSize, uniqueIDs.count)]
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                let statement = try prepare("""
                SELECT message_id, message_json FROM gmail_messages
                WHERE account_id = ? AND message_id IN (\(placeholders));
                """, on: connection)
                defer { sqlite3_finalize(statement) }
                bind(accountID, to: statement, at: 1)
                for (offset, id) in slice.enumerated() {
                    bind(id, to: statement, at: Int32(offset + 2))
                }
                var step = sqlite3_step(statement)
                while step == SQLITE_ROW {
                    guard let id = string(statement, column: 0),
                          let data = blob(statement, column: 1) else {
                        throw GmailAccountStoreError.malformedStoredMessage
                    }
                    pairs.append((id, data))
                    step = sqlite3_step(statement)
                }
                guard step == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
            }
            return pairs
        }
        let decodedList = try decodeMessageBlobs(rawPairs.map(\.1))
        var decoded: [String: GmailMessage] = [:]
        decoded.reserveCapacity(rawPairs.count)
        for (index, message) in decodedList.enumerated() {
            decoded[rawPairs[index].0] = message
        }
        return decoded
    }

    /// Reads the newest `limit` cached messages ordered by header date descending, decrypting outside the lock.
    public func newestCachedMessages(accountID: String, limit: Int) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT message_json FROM gmail_messages
            WHERE account_id = ? ORDER BY header_date DESC, message_id DESC LIMIT ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            sqlite3_bind_int64(statement, 2, Int64(limit))
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    /// Reads cached messages strictly older than `(headerDate, messageID)` in newest-first order.
    public func cachedMessagesOlderThan(
        accountID: String,
        headerDate: Date,
        messageID: String,
        limit: Int
    ) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT message_json FROM gmail_messages
            WHERE account_id = ?
              AND (header_date < ? OR (header_date = ? AND message_id < ?))
            ORDER BY header_date DESC, message_id DESC
            LIMIT ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            let timestamp = headerDate.timeIntervalSince1970
            bind(accountID, to: statement, at: 1)
            sqlite3_bind_double(statement, 2, timestamp)
            sqlite3_bind_double(statement, 3, timestamp)
            bind(messageID, to: statement, at: 4)
            sqlite3_bind_int64(statement, 5, Int64(limit))
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    /// Returns message IDs that currently have a cached parsed body in `gmail_bodies`.
    public func cachedBodyMessageIDs(accountID: String) async throws -> Set<String> {
        try validate(accountID: accountID)
        return try withReadConnection { connection in
            let statement = try prepare(
                "SELECT message_id FROM gmail_bodies WHERE account_id = ?;",
                on: connection
            )
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            var ids = Set<String>()
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                if let id = string(statement, column: 0) {
                    ids.insert(id)
                }
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
            return ids
        }
    }

    /// Fetches a batch of cached parsed bodies in chunked SQLite reads, decrypting in parallel outside the lock.
    public func cachedBodies(accountID: String, messageIDs: [String]) async throws -> [String: MessageBody] {
        try validate(accountID: accountID)
        let uniqueIDs = Array(Set(messageIDs))
        guard !uniqueIDs.isEmpty else { return [:] }
        let rawPairs: [(String, Data)] = try withReadConnection { connection in
            var pairs: [(String, Data)] = []
            pairs.reserveCapacity(uniqueIDs.count)
            for start in stride(from: 0, to: uniqueIDs.count, by: Self.sqlBatchSize) {
                let slice = uniqueIDs[start ..< min(start + Self.sqlBatchSize, uniqueIDs.count)]
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                let statement = try prepare("""
                SELECT message_id, body_json FROM gmail_bodies
                WHERE account_id = ? AND message_id IN (\(placeholders));
                """, on: connection)
                defer { sqlite3_finalize(statement) }
                bind(accountID, to: statement, at: 1)
                for (offset, id) in slice.enumerated() {
                    bind(id, to: statement, at: Int32(offset + 2))
                }
                var step = sqlite3_step(statement)
                while step == SQLITE_ROW {
                    guard let id = string(statement, column: 0),
                          let data = blob(statement, column: 1) else {
                        throw GmailAccountStoreError.malformedStoredMessage
                    }
                    pairs.append((id, data))
                    step = sqlite3_step(statement)
                }
                guard step == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
            }
            return pairs
        }
        return try decodeBodyPairs(rawPairs)
    }

    /// Decodes only one keyset-paginated cache batch for search.
    public func cachedSearchPage(accountID: String, afterMessageID: String?, limit: Int) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT message_json FROM gmail_messages
            WHERE account_id = ? AND message_id > ? ORDER BY message_id LIMIT ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(afterMessageID ?? "", to: statement, at: 2)
            sqlite3_bind_int64(statement, 3, Int64(limit))
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    /// Uses the native-thread keyset index and decodes only the requested page.
    public func cachedConversationMessages(accountID: String, threadID: String, afterMessageID: String?,
                                           limit: Int) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT message_json FROM gmail_messages
            WHERE account_id = ? AND COALESCE(NULLIF(thread_id, ''), message_id) = ?
              AND message_id > ? ORDER BY message_id LIMIT ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(threadID, to: statement, at: 2)
            bind(afterMessageID ?? "", to: statement, at: 3)
            sqlite3_bind_int64(statement, 4, Int64(limit))
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    /// Reads only one label page in internal receive-date order, with Gmail ID as a stable tie-breaker.
    public func messages(accountID: String, labelID: String, offset: Int, limit: Int) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0 else { return [] }
        let isAllMail = labelID.uppercased() == "ALL_MAIL"
        let blobs: [Data] = try withReadConnection { connection in
            let statement: OpaquePointer
            if isAllMail {
                statement = try prepare("""
                SELECT m.message_json FROM gmail_messages AS m
                WHERE m.account_id = ? AND NOT EXISTS (
                    SELECT 1 FROM gmail_message_labels AS l
                    WHERE l.account_id = m.account_id AND l.message_id = m.message_id AND l.label_id IN ('TRASH', 'SPAM')
                )
                ORDER BY m.internal_date DESC, m.message_id
                LIMIT ? OFFSET ?;
                """, on: connection)
                defer { sqlite3_finalize(statement) }
                bind(accountID, to: statement, at: 1)
                sqlite3_bind_int64(statement, 2, Int64(limit))
                sqlite3_bind_int64(statement, 3, Int64(max(0, offset)))
                return try collectBlobRows(from: statement)
            }
            statement = try prepare(Self.labelPageSQL(labelID: labelID), on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(labelID, to: statement, at: 2)
            sqlite3_bind_int64(statement, 3, Int64(limit))
            sqlite3_bind_int64(statement, 4, Int64(max(0, offset)))
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    private static func labelPageSQL(labelID: String) -> String {
        """
        SELECT m.message_json
        FROM gmail_message_labels AS l
        JOIN gmail_messages AS m
          ON m.account_id = l.account_id AND m.message_id = l.message_id
        WHERE l.account_id = ? AND l.label_id = ?\(hiddenMessagePredicate(labelID: labelID))
        ORDER BY l.internal_date DESC, l.message_id
        LIMIT ? OFFSET ?;
        """
    }

    /// Leaves mail in Trash and Spam out of every label `l` except those two.
    private static func hiddenMessagePredicate(labelID: String) -> String {
        guard !GmailLabelVisibility.hidingLabelIDs.contains(labelID) else { return "" }
        return """
         AND NOT EXISTS (
            SELECT 1 FROM gmail_message_labels AS ex
            WHERE ex.account_id = l.account_id AND ex.message_id = l.message_id
              AND ex.label_id IN \(GmailLabelVisibility.hidingLabelSQL)
        )
        """
    }

    /// Returns SQLite `EXPLAIN QUERY PLAN` details for the per-label pagination query (verification hook).
    public func explainLabelMessagesQueryPlan() throws -> [String] {
        try withReadConnection { connection in
            let statement = try prepare("EXPLAIN QUERY PLAN " + Self.labelPageSQL(labelID: "INBOX"), on: connection)
            defer { sqlite3_finalize(statement) }
            var details: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let detail = string(statement, column: 3) {
                    details.append(detail)
                }
            }
            return details
        }
    }

    /// Reads bounded label messages ordered and filtered by projected header date (`header_date`), matching `MessageHeader.date`.
    public func boundedMessages(
        accountID: String,
        labelID: String,
        since: Date?,
        limit: Int
    ) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let sincePredicate = since == nil ? "" : " AND l.header_date >= ?"
            let statement = try prepare("""
            SELECT m.message_json
            FROM gmail_message_labels AS l
            JOIN gmail_messages AS m
              ON m.account_id = l.account_id AND m.message_id = l.message_id
            WHERE l.account_id = ? AND l.label_id = ?\(sincePredicate)\(Self.hiddenMessagePredicate(labelID: labelID))
            ORDER BY l.header_date DESC, l.message_id
            LIMIT ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            var parameterIndex: Int32 = 1
            bind(accountID, to: statement, at: parameterIndex)
            parameterIndex += 1
            bind(labelID, to: statement, at: parameterIndex)
            parameterIndex += 1
            if let since {
                sqlite3_bind_double(statement, parameterIndex, since.timeIntervalSince1970)
                parameterIndex += 1
            }
            sqlite3_bind_int64(statement, parameterIndex, Int64(limit))
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    /// Reads bounded All Mail messages (excluding `TRASH` and `SPAM`) ordered and filtered by projected header date
    /// (`header_date`).
    public func allMailMessages(accountID: String, since: Date?, limit: Int) async throws -> [GmailMessage] {
        try validate(accountID: accountID)
        guard limit > 0 else { return [] }
        let blobs: [Data] = try withReadConnection { connection in
            let sincePredicate = since == nil ? "" : " AND m.header_date >= ?"
            let statement = try prepare("""
            SELECT m.message_json FROM gmail_messages AS m
            WHERE m.account_id = ?\(sincePredicate) AND NOT EXISTS (
                SELECT 1 FROM gmail_message_labels AS l
                WHERE l.account_id = m.account_id
                  AND l.message_id = m.message_id
                  AND l.label_id IN ('TRASH', 'SPAM')
            )
            ORDER BY m.header_date DESC, m.message_id
            LIMIT ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            var parameterIndex: Int32 = 1
            bind(accountID, to: statement, at: parameterIndex)
            parameterIndex += 1
            if let since {
                sqlite3_bind_double(statement, parameterIndex, since.timeIntervalSince1970)
                parameterIndex += 1
            }
            sqlite3_bind_int64(statement, parameterIndex, Int64(limit))
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    private func collectBlobRows(from statement: OpaquePointer) throws -> [Data] {
        var blobs: [Data] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard let data = blob(statement, column: 0) else {
                throw GmailAccountStoreError.malformedStoredMessage
            }
            blobs.append(data)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
        return blobs
    }

    private func decodeMessageBlobs(_ blobs: [Data]) throws -> [GmailMessage] {
        guard !blobs.isEmpty else { return [] }
        if blobs.count < Self.parallelDecodeThreshold {
            let decoder = JSONDecoder()
            var messages: [GmailMessage] = []
            messages.reserveCapacity(blobs.count)
            for data in blobs {
                try messages.append(decodeMessage(data, using: decoder))
            }
            return messages
        }
        let workerCount = min(max(2, ProcessInfo.processInfo.activeProcessorCount), 8)
        let chunkSize = (blobs.count + workerCount - 1) / workerCount
        let chunkCount = (blobs.count + chunkSize - 1) / chunkSize
        var results = [Result<[GmailMessage], Error>?](repeating: nil, count: chunkCount)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: chunkCount) { chunkIndex in
                let start = chunkIndex * chunkSize
                let end = min(start + chunkSize, blobs.count)
                let decoder = JSONDecoder()
                var decoded: [GmailMessage] = []
                decoded.reserveCapacity(end - start)
                do {
                    for index in start ..< end {
                        try decoded.append(self.decodeMessage(blobs[index], using: decoder))
                    }
                    slots[chunkIndex] = .success(decoded)
                } catch {
                    slots[chunkIndex] = .failure(error)
                }
            }
        }
        var combined: [GmailMessage] = []
        combined.reserveCapacity(blobs.count)
        for slot in results {
            switch slot {
            case .success(let chunk):
                combined.append(contentsOf: chunk)
            case .failure(let error):
                throw error
            case nil:
                throw GmailAccountStoreError.malformedStoredMessage
            }
        }
        return combined
    }

    private func decodeBodyPairs(_ rawPairs: [(String, Data)]) throws -> [String: MessageBody] {
        guard !rawPairs.isEmpty else { return [:] }
        if rawPairs.count < Self.parallelDecodeThreshold {
            let decoder = JSONDecoder()
            var bodies: [String: MessageBody] = [:]
            bodies.reserveCapacity(rawPairs.count)
            for (id, data) in rawPairs {
                let plaintext = try openPayload(data)
                guard let body = try? decoder.decode(MessageBody.self, from: plaintext) else {
                    throw GmailAccountStoreError.malformedStoredMessage
                }
                bodies[id] = body
            }
            return bodies
        }
        let workerCount = min(max(2, ProcessInfo.processInfo.activeProcessorCount), 8)
        let chunkSize = (rawPairs.count + workerCount - 1) / workerCount
        let chunkCount = (rawPairs.count + chunkSize - 1) / chunkSize
        var results = [Result<[(String, MessageBody)], Error>?](repeating: nil, count: chunkCount)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: chunkCount) { chunkIndex in
                let start = chunkIndex * chunkSize
                let end = min(start + chunkSize, rawPairs.count)
                let decoder = JSONDecoder()
                var decoded: [(String, MessageBody)] = []
                decoded.reserveCapacity(end - start)
                do {
                    for index in start ..< end {
                        let (id, data) = rawPairs[index]
                        let plaintext = try self.openPayload(data)
                        guard let body = try? decoder.decode(MessageBody.self, from: plaintext) else {
                            throw GmailAccountStoreError.malformedStoredMessage
                        }
                        decoded.append((id, body))
                    }
                    slots[chunkIndex] = .success(decoded)
                } catch {
                    slots[chunkIndex] = .failure(error)
                }
            }
        }
        var combined: [String: MessageBody] = [:]
        combined.reserveCapacity(rawPairs.count)
        for slot in results {
            switch slot {
            case .success(let chunk):
                for (id, body) in chunk {
                    combined[id] = body
                }
            case .failure(let error):
                throw error
            case nil:
                throw GmailAccountStoreError.malformedStoredMessage
            }
        }
        return combined
    }

    /// Looks up one account-wide message.
    public func message(accountID: String, messageID: String) async throws -> GmailMessage? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        return try readMessage(accountID: accountID, messageID: messageID)
    }

    /// Lists the label catalog in stable Gmail-ID order.
    public func labels(accountID: String) async throws -> [GmailLabel] {
        try validate(accountID: accountID)
        return try readLabels(accountID: accountID)
    }

    /// Returns the persisted many-to-many label joins for one message.
    public func messageLabelIDs(accountID: String, messageID: String) async throws -> [String] {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        return try readMessageLabelIDs(accountID: accountID, messageID: messageID)
    }

    /// Per-label unread and total counts. They are worked out from the label rows once, and then follow the changes
    /// this store makes. A change by another store or process on the same file works them out again.
    public func labelCounts(accountID: String) async throws -> [String: GmailLabelCount] {
        try validate(accountID: accountID)
        guard let countDatabase else {
            return try withReadConnection { try countLabels(accountID: accountID, on: $0) }
        }
        return try countLock.withLock {
            // One transaction, so that the version and the counts describe the same rows.
            guard sqlite3_exec(countDatabase, "BEGIN;", nil, nil, nil) == SQLITE_OK else {
                throw GmailAccountStoreError.databaseFailure
            }
            defer { sqlite3_exec(countDatabase, "ROLLBACK;", nil, nil, nil) }
            let version = try dataVersion(of: countDatabase)
            if let cached = labelCountCache[accountID], cached.version == version { return cached.counts }
            let counts = try countLabels(accountID: accountID, on: countDatabase)
            labelCountCache[accountID] = (version, counts)
            labelCountScans += 1
            return counts
        }
    }

    /// Returns how often `labelCounts` had to go through every label row (verification hook).
    func labelCountScanCount() -> Int { countLock.withLock { labelCountScans } }

    private func countLabels(accountID: String, on connection: OpaquePointer) throws -> [String: GmailLabelCount] {
        let statement = try prepare("""
        SELECT ml.label_id,
               COUNT(*) AS total_count,
               SUM(CASE WHEN u.message_id IS NOT NULL THEN 1 ELSE 0 END) AS unread_count
        FROM gmail_message_labels ml
        LEFT JOIN gmail_message_labels u
          ON u.account_id = ml.account_id
         AND u.message_id = ml.message_id
         AND u.label_id = 'UNREAD'
        WHERE ml.account_id = ? AND (ml.label_id IN \(GmailLabelVisibility.hidingLabelSQL) OR ml.message_id NOT IN (
            SELECT message_id FROM gmail_message_labels
            WHERE account_id = ? AND label_id IN \(GmailLabelVisibility.hidingLabelSQL)
        ))
        GROUP BY ml.label_id
        UNION ALL
        SELECT 'ALL_MAIL', COUNT(*), SUM(EXISTS (
            SELECT 1 FROM gmail_message_labels un
            WHERE un.account_id = m.account_id AND un.message_id = m.message_id AND un.label_id = 'UNREAD'
        )) FROM gmail_messages m
        WHERE m.account_id = ? AND NOT EXISTS (
            SELECT 1 FROM gmail_message_labels ex
            WHERE ex.account_id = m.account_id AND ex.message_id = m.message_id AND ex.label_id IN ('TRASH', 'SPAM')
        ) HAVING COUNT(*) > 0;
        """, on: connection)
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        bind(accountID, to: statement, at: 2)
        bind(accountID, to: statement, at: 3)
        var result: [String: GmailLabelCount] = [:]
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            defer { status = sqlite3_step(statement) }
            guard let labelID = string(statement, column: 0) else { continue }
            let total = Int(sqlite3_column_int64(statement, 1))
            let unread = Int(sqlite3_column_int64(statement, 2))
            result[labelID] = GmailLabelCount(unread: unread, total: total)
        }
        guard status == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
        return result
    }

    /// A number that changes when another connection commits, but not when `connection` itself does.
    private func dataVersion(of connection: OpaquePointer) throws -> Int64 {
        let statement = try prepare("PRAGMA data_version;", on: connection)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw GmailAccountStoreError.databaseFailure }
        return sqlite3_column_int64(statement, 0)
    }

    /// The versions both connections saw before a write.
    private struct LabelCountMark {
        let writer: Int64
        let counter: Int64
    }

    /// Notes which cached counts are current, before a write under `lock`. Returns `nil` when there are none, or when
    /// counting is under way. The write never waits for that.
    private func markLabelCounts() -> LabelCountMark? {
        guard let database, let countDatabase, countLock.try() else { return nil }
        defer { countLock.unlock() }
        guard !labelCountCache.isEmpty, let writer = try? dataVersion(of: database),
              let counter = try? dataVersion(of: countDatabase) else { return nil }
        return LabelCountMark(writer: writer, counter: counter)
    }

    /// Carries the cached counts over the write that was just committed under `lock`, with what it changed. When this is
    /// not called, or another connection committed in the meantime, the next read counts again.
    private func keepLabelCounts(
        since mark: LabelCountMark?, accountID: String, changes: [String: (unread: Int, total: Int)] = [:]
    ) {
        guard let mark, let database, let countDatabase, countLock.try() else { return }
        defer { countLock.unlock() }
        // The writer is asked first before the write and last after it, so its version covers the whole interval.
        guard let counter = try? dataVersion(of: countDatabase),
              let writer = try? dataVersion(of: database), writer == mark.writer else { return }
        for (id, cached) in labelCountCache where cached.version == mark.counter {
            var counts = cached.counts
            for (labelID, change) in id == accountID ? changes : [:] {
                let old = counts[labelID] ?? GmailLabelCount(unread: 0, total: 0)
                let new = GmailLabelCount(unread: old.unread + change.unread, total: old.total + change.total)
                counts[labelID] = new.total == 0 ? nil : new
            }
            labelCountCache[id] = (counter, counts)
        }
    }

    /// Runs one write that leaves messages and their labels alone, so the label counts stay.
    private func writeKeepingLabelCounts(accountID: String, _ body: () throws -> Void) throws {
        try lock.withLock {
            let mark = markLabelCounts()
            try body()
            keepLabelCounts(since: mark, accountID: accountID)
        }
    }

    /// The stored labels of these messages. A message without labels has an empty set.
    private func labelSets(accountID: String, messageIDs: [String]) throws -> [String: Set<String>] {
        var sets: [String: Set<String>] = [:]
        for ids in messageIDs.chunked(maxCount: Self.sqlBatchSize) {
            let statement = try prepare("""
            SELECT m.message_id, l.label_id FROM gmail_messages AS m
            LEFT JOIN gmail_message_labels AS l ON l.account_id = m.account_id AND l.message_id = m.message_id
            WHERE m.account_id = ? AND m.message_id IN (\(Array(repeating: "?", count: ids.count).joined(separator: ", ")));
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            for (offset, id) in ids.enumerated() {
                bind(id, to: statement, at: Int32(offset + 2))
            }
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                if let id = string(statement, column: 0) {
                    sets[id, default: []].formUnion(string(statement, column: 1).map { [$0] } ?? [])
                }
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
        }
        return sets
    }

    /// How the label counts differ between two states of the same messages, or `nil` when only counting again can tell.
    private static func labelCountChanges(
        from old: [String: Set<String>], to new: [String: Set<String>]
    ) -> [String: (unread: Int, total: Int)]? {
        var changes: [String: (unread: Int, total: Int)] = [:]
        for (sets, sign) in [(old, -1), (new, 1)] {
            for labels in sets.values {
                // The name of the synthetic count below. Gmail has no such label.
                guard !labels.contains("ALL_MAIL") else { return nil }
                for labelID in GmailLabelVisibility.listedLabelIDs(labels) {
                    changes[labelID, default: (0, 0)].total += sign
                    if labels.contains("UNREAD") { changes[labelID, default: (0, 0)].unread += sign }
                }
                if !GmailLabelVisibility.isHidden(labels) {
                    changes["ALL_MAIL", default: (0, 0)].total += sign
                    if labels.contains("UNREAD") { changes["ALL_MAIL", default: (0, 0)].unread += sign }
                }
            }
        }
        return changes
    }

    public func cachedBody(accountID: String, messageID: String) async throws -> MessageBody? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        let rawData: Data? = try withReadConnection { connection in
            let statement = try prepare(
                "SELECT body_json FROM gmail_bodies WHERE account_id = ? AND message_id = ?;",
                on: connection
            )
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(messageID, to: statement, at: 2)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            guard let data = blob(statement, column: 0) else {
                throw GmailAccountStoreError.malformedStoredMessage
            }
            return data
        }
        guard let rawData else { return nil }
        let plaintext = try openPayload(rawData)
        guard let body = try? JSONDecoder().decode(MessageBody.self, from: plaintext)
        else { throw GmailAccountStoreError.malformedStoredMessage }
        return body
    }

    public func storeBody(_ body: MessageBody, accountID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: body.messageID)
        let data = try sealPayload(JSONEncoder().encode(body))
        try writeKeepingLabelCounts(accountID: accountID) {
            try execute("""
            INSERT INTO gmail_bodies (account_id, message_id, body_json)
            VALUES (?, ?, ?)
            ON CONFLICT(account_id, message_id) DO UPDATE SET body_json = excluded.body_json;
            """, bindings: [.text(accountID), .text(body.messageID), .blob(data)])
        }
    }

    public func cachedRawSource(accountID: String, messageID: String) async throws -> String? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        return try lock.withLock {
            let statement = try prepare("SELECT raw_source FROM gmail_raw_sources WHERE account_id = ? AND message_id = ?;")
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(messageID, to: statement, at: 2)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            if sqlite3_column_type(statement, 0) == SQLITE_BLOB, let data = blob(statement, column: 0) {
                let plaintext = try openPayload(data)
                return IMAPMessageBodyParser().rawMessageString(from: plaintext)
            }
            guard let stored = string(statement, column: 0) else { return nil }
            return try openText(stored)
        }
    }

    public func storeRawSource(_ source: String, accountID: String, messageID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        let sealed = try sealText(source)
        try writeKeepingLabelCounts(accountID: accountID) {
            try execute("""
            INSERT INTO gmail_raw_sources (account_id, message_id, raw_source)
            VALUES (?, ?, ?)
            ON CONFLICT(account_id, message_id) DO UPDATE SET raw_source = excluded.raw_source;
            """, bindings: [.text(accountID), .text(messageID), .text(sealed)])
        }
    }

    /// Only BLOB entries preserve original octets; older TEXT entries remain rendering-only.
    public func cachedRawMessageData(accountID: String, messageID: String) async throws -> Data? {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        return try lock.withLock {
            let statement = try prepare("SELECT raw_source FROM gmail_raw_sources WHERE account_id = ? AND message_id = ?;")
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(messageID, to: statement, at: 2)
            guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_type(statement, 0) == SQLITE_BLOB else { return nil }
            guard let data = blob(statement, column: 0) else { return nil }
            return try openPayload(data)
        }
    }

    /// Stores original MIME as BLOB in the existing cache table, preserving its purge lifecycle.
    public func storeRawMessageData(_ data: Data, accountID: String, messageID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: messageID)
        let sealed = try sealPayload(data)
        try writeKeepingLabelCounts(accountID: accountID) {
            try execute("""
            INSERT INTO gmail_raw_sources (account_id, message_id, raw_source)
            VALUES (?, ?, ?)
            ON CONFLICT(account_id, message_id) DO UPDATE SET raw_source = excluded.raw_source;
            """, bindings: [.text(accountID), .text(messageID), .blob(sealed)])
        }
    }

    public func cachedAttachment(accountID: String, attachmentID: String) async throws -> Data? {
        try validate(accountID: accountID)
        try validate(messageID: attachmentID)
        return try lock.withLock {
            let statement = try prepare("SELECT data FROM gmail_attachments WHERE account_id = ? AND attachment_id = ?;")
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(attachmentID, to: statement, at: 2)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            guard let data = blob(statement, column: 0) else { return nil }
            return try openPayload(data)
        }
    }

    public func storeAttachment(_ data: Data, accountID: String, attachmentID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: attachmentID)
        let sealed = try sealPayload(data)
        let messageID = Self.attachmentMessageID(from: attachmentID)
        try writeKeepingLabelCounts(accountID: accountID) {
            try execute("""
            INSERT INTO gmail_attachments (account_id, attachment_id, message_id, data)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(account_id, attachment_id) DO UPDATE SET
                message_id = excluded.message_id,
                data = excluded.data;
            """, bindings: [.text(accountID), .text(attachmentID), .optionalText(messageID), .blob(sealed)])
        }
    }

    private static func attachmentMessageID(from attachmentID: String) -> String? {
        let prefix = "gmail-attachment:"
        guard attachmentID.hasPrefix(prefix) else { return nil }
        let remainder = attachmentID.dropFirst(prefix.count)
        guard let separator = remainder.firstIndex(of: ":"), separator > remainder.startIndex else {
            return nil
        }
        return String(remainder[..<separator])
    }

    private func configureAndMigrate(onKeyRecovery: ([LocalStoreRecoveryLoss]) -> Void) throws {
        try execute("PRAGMA foreign_keys = ON;")
        // `PRAGMA journal_mode = WAL` returns a result row, so run via sqlite3_exec.
        try executeScript("PRAGMA journal_mode = WAL;")
        guard let database else { throw GmailAccountStoreError.migrationFailed }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
            throw GmailAccountStoreError.migrationFailed
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw GmailAccountStoreError.migrationFailed
        }
        let version = Int(sqlite3_column_int64(statement, 0))
        sqlite3_finalize(statement)
        statement = nil
        guard version <= Self.currentSchemaVersion else {
            throw GmailAccountStoreError.migrationFailed
        }
        // Before the migration, which reads encrypted rows. Payloads were first encrypted at version 7.
        recoverFromReplacedKey(database: database, schemaVersion: version, onKeyRecovery: onKeyRecovery)
        guard version < Self.currentSchemaVersion else { return }
        try begin()
        do {
            try executeScript(Self.schemaSQL)
            // The v5 column ALTERs must land before the index that uses them.
            try migrateMaterializedColumns()
            try executeScript(Self.materializedIndexSQL)
            try commit()
        } catch {
            try? rollback()
            throw error
        }
    }

    /// Drops the message cache and unreadable compose state when their encryption key is gone.
    /// The account rows stay, so the next connect runs a full sync for the same accounts.
    private func recoverFromReplacedKey(
        database: OpaquePointer,
        schemaVersion: Int,
        onKeyRecovery: ([LocalStoreRecoveryLoss]) -> Void
    ) {
        let recovery = LocalStoreKeyRecovery(database: database, cipher: cipher)
        var losses: [LocalStoreRecoveryLoss] = []
        let recovered = recovery.recoverIfKeyWasReplaced(
            mayContainEncryptedRows: schemaVersion >= 7,
            columns: [
                .init("gmail_labels", "name"),
                .init("gmail_messages", "message_json"),
                .init("gmail_staged_drafts", "draft_json"),
                .init("gmail_scheduled_sends", "draft_json"),
                .init("gmail_bodies", "body_json"),
                .init("gmail_raw_sources", "raw_source"),
                .init("gmail_staged_attachments", "attachment_json"),
                .init("gmail_scheduled_sends", "mime"),
                .init("gmail_attachments", "data")
            ]
        ) {
            try executeScript("""
            DELETE FROM gmail_message_labels;
            DELETE FROM gmail_messages;
            DELETE FROM gmail_labels;
            DELETE FROM gmail_bodies;
            DELETE FROM gmail_raw_sources;
            DELETE FROM gmail_attachments;
            UPDATE gmail_accounts SET history_id = NULL, last_full_sync_at = NULL, last_delta_sync_at = NULL;
            """)
            let drafts = try recovery.deleteUnreadableRows(
                table: "gmail_staged_drafts", encryptedColumns: ["draft_json"],
                returning: ["account_id", "draft_id", "remote_id"]
            )
            let attachments = try recovery.deleteUnreadableRows(
                table: "gmail_staged_attachments", encryptedColumns: ["attachment_json"],
                returning: ["account_id", "draft_id"]
            )
            let scheduled = try recovery.deleteUnreadableRows(
                table: "gmail_scheduled_sends", encryptedColumns: ["draft_json", "mime"], returning: ["account_id"]
            )
            losses = try recoveryLosses(drafts: drafts, attachments: attachments, scheduled: scheduled)
        }
        if recovered { onKeyRecovery(losses) }
    }

    private func recoveryLosses(
        drafts: [[String?]], attachments: [[String?]], scheduled: [[String?]]
    ) throws -> [LocalStoreRecoveryLoss] {
        var losses: [LocalStoreRecoveryLoss] = []
        let accounts = try prepare("SELECT account_id, email_address FROM gmail_accounts ORDER BY account_id;")
        defer { sqlite3_finalize(accounts) }
        while sqlite3_step(accounts) == SQLITE_ROW {
            guard let accountID = string(accounts, column: 0) else { continue }
            let ownDrafts = drafts.filter { $0[0] == accountID }
            let saved = ownDrafts.filter { $0[2] != nil }
            let savedIDs = Set(saved.flatMap { [$0[1], $0[2]] })
            let localIDs = Set(ownDrafts.filter { $0[2] == nil }.map { $0[1] })
                .union(attachments.filter { $0[0] == accountID }.map { $0[1] })
                .subtracting(savedIDs)
            losses.append(LocalStoreRecoveryLoss(
                accountName: string(accounts, column: 1) ?? accountID,
                localDrafts: localIDs.count,
                savedDrafts: saved.count,
                scheduledSends: scheduled.count(where: { $0[0] == accountID })
            ))
        }
        return losses
    }

    /// Adds the materialized `internal_date`/`content_hash` columns to
    /// pre-v5 databases and backfills them from `message_json`. The column
    /// checks keep the migration idempotent and skip the ALTER on fresh
    /// schemas that already declare the columns.
    private func migrateMaterializedColumns() throws {
        var accountColumns = Set<String>()
        let accountInfo = try prepare("PRAGMA table_info(gmail_accounts);")
        while sqlite3_step(accountInfo) == SQLITE_ROW {
            if let name = string(accountInfo, column: 1) { accountColumns.insert(name) }
        }
        sqlite3_finalize(accountInfo)
        if !accountColumns.contains("metadata_headers_version") {
            try execute(
                "ALTER TABLE gmail_accounts ADD COLUMN metadata_headers_version INTEGER NOT NULL DEFAULT 0;"
            )
        }

        var existing = Set<String>()
        let statement = try prepare("PRAGMA table_info(gmail_messages);")
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = string(statement, column: 1) { existing.insert(name) }
        }
        sqlite3_finalize(statement)
        if !existing.contains("internal_date") {
            try execute("ALTER TABLE gmail_messages ADD COLUMN internal_date INTEGER;")
        }
        if !existing.contains("header_date") {
            try execute("ALTER TABLE gmail_messages ADD COLUMN header_date REAL;")
        }
        if !existing.contains("content_hash") {
            try execute("ALTER TABLE gmail_messages ADD COLUMN content_hash INTEGER;")
        }
        // Backfill internal_date, content_hash, and header_date in Swift so both
        // legacy plaintext rows and BRV1-encrypted rows migrate cleanly.
        let rows = try prepare("""
        SELECT account_id, message_id, message_json FROM gmail_messages
        WHERE internal_date IS NULL OR content_hash IS NULL OR header_date IS NULL;
        """)
        defer { sqlite3_finalize(rows) }
        let decoder = JSONDecoder()
        var updates: [(String, String, Int?, Int64, Date)] = []
        while sqlite3_step(rows) == SQLITE_ROW {
            guard let accountID = string(rows, column: 0),
                  let messageID = string(rows, column: 1),
                  let data = blob(rows, column: 2)
            else { continue }
            let plaintext = try openPayload(data)
            // Hash the canonical encoding so a backfilled marker matches the
            // one a later upsert computes for semantically identical content.
            let decoded = try? decoder.decode(GmailMessage.self, from: plaintext)
            let internalDate = decoded.flatMap(Self.internalDateMilliseconds(of:))
            let hash = decoded.map { GmailMessageSummary.contentHash(for: $0) }
                ?? GmailMessageSummary.contentHash(for: plaintext)
            let headerDate = decoded.map(GmailMessageDateOrdering.projectedDate(of:)) ?? .distantPast
            updates.append((accountID, messageID, internalDate, hash, headerDate))
        }
        for (accountID, messageID, internalDate, hash, headerDate) in updates {
            try execute("""
            UPDATE gmail_messages
            SET internal_date = COALESCE(internal_date, ?),
                content_hash = COALESCE(content_hash, ?),
                header_date = COALESCE(header_date, ?)
            WHERE account_id = ? AND message_id = ?;
            """, bindings: [
                .optionalInt(internalDate),
                .optionalInt(Int(hash)),
                .optionalDate(headerDate),
                .text(accountID),
                .text(messageID)
            ])
        }

        var attachmentColumns = Set<String>()
        let attachmentInfo = try prepare("PRAGMA table_info(gmail_attachments);")
        while sqlite3_step(attachmentInfo) == SQLITE_ROW {
            if let name = string(attachmentInfo, column: 1) { attachmentColumns.insert(name) }
        }
        sqlite3_finalize(attachmentInfo)
        if !attachmentColumns.contains("message_id") {
            try execute("ALTER TABLE gmail_attachments ADD COLUMN message_id TEXT;")
        }

        var labelColumns = Set<String>()
        let labelInfo = try prepare("PRAGMA table_info(gmail_message_labels);")
        while sqlite3_step(labelInfo) == SQLITE_ROW {
            if let name = string(labelInfo, column: 1) { labelColumns.insert(name) }
        }
        sqlite3_finalize(labelInfo)
        if !labelColumns.contains("internal_date") {
            try execute("ALTER TABLE gmail_message_labels ADD COLUMN internal_date INTEGER;")
        }
        if !labelColumns.contains("header_date") {
            try execute("ALTER TABLE gmail_message_labels ADD COLUMN header_date REAL;")
        }
        try execute("""
        UPDATE gmail_message_labels
        SET internal_date = (
                SELECT m.internal_date FROM gmail_messages AS m
                WHERE m.account_id = gmail_message_labels.account_id
                  AND m.message_id = gmail_message_labels.message_id
            ),
            header_date = (
                SELECT m.header_date FROM gmail_messages AS m
                WHERE m.account_id = gmail_message_labels.account_id
                  AND m.message_id = gmail_message_labels.message_id
            )
        WHERE internal_date IS NULL OR header_date IS NULL;
        """)
        let attachmentRows = try prepare("""
        SELECT account_id, attachment_id FROM gmail_attachments
        WHERE message_id IS NULL AND attachment_id LIKE 'gmail-attachment:%:%';
        """)
        defer { sqlite3_finalize(attachmentRows) }
        var attachmentUpdates: [(String, String, String)] = []
        while sqlite3_step(attachmentRows) == SQLITE_ROW {
            guard let accountID = string(attachmentRows, column: 0),
                  let attachmentID = string(attachmentRows, column: 1),
                  let messageID = Self.attachmentMessageID(from: attachmentID)
            else { continue }
            attachmentUpdates.append((accountID, attachmentID, messageID))
        }
        for (accountID, attachmentID, messageID) in attachmentUpdates {
            try execute("""
            UPDATE gmail_attachments SET message_id = ?
            WHERE account_id = ? AND attachment_id = ?;
            """, bindings: [.text(messageID), .text(accountID), .text(attachmentID)])
        }
    }

    private func replaceSnapshotSynchronously(_ snapshot: GmailAccountSnapshot) throws {
        try lock.withLock {
            try begin()
            do {
                try pruneCachedContent(
                    accountID: snapshot.accountID,
                    keepingMessageIDs: Set(snapshot.messages.map(\.id)),
                    keepingAttachmentIDs: Set(snapshot.messages.flatMap(Self.attachmentIDs))
                )
                try execute("DELETE FROM gmail_message_labels WHERE account_id = ?;", bindings: [.text(snapshot.accountID)])
                try execute("DELETE FROM gmail_messages WHERE account_id = ?;", bindings: [.text(snapshot.accountID)])
                try execute("DELETE FROM gmail_labels WHERE account_id = ?;", bindings: [.text(snapshot.accountID)])
                try insertState(snapshot.state)
                for label in snapshot.labels {
                    try insertLabel(label, accountID: snapshot.accountID)
                }
                if !snapshot.messages.isEmpty {
                    let batch = try makeMessageWriteBatch(preserveCachedContent: false, skipLabelDelete: true)
                    defer { batch.finalize() }
                    for message in snapshot.messages {
                        try insertMessage(
                            message,
                            accountID: snapshot.accountID,
                            preserveCachedContent: false,
                            batch: batch
                        )
                    }
                }
                try commit()
                mutationVersion &+= 1
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    private func applySynchronously(_ delta: GmailStoreDelta) throws -> GmailStoreVersionTransition {
        try lock.withLock {
            let versionBefore = mutationVersion
            let changedIDs = Array(Set(delta.upsertedMessages.map(\.id)).union(delta.removedMessageIDs))
            // A removed label or a very large delta is counted again instead.
            let mark = delta.removedLabelIDs.isEmpty && changedIDs.count <= 1000 ? markLabelCounts() : nil
            try begin()
            do {
                guard try accountExists(accountID: delta.accountID) else {
                    throw GmailAccountStoreError.accountMismatch
                }
                let labelsBefore = mark == nil ? [:] : try labelSets(accountID: delta.accountID, messageIDs: changedIDs)
                for label in delta.upsertedLabels {
                    try validate(label: label)
                    try insertLabel(label, accountID: delta.accountID)
                }
                for labelID in delta.removedLabelIDs {
                    try validate(labelID: labelID)
                    try execute(
                        "DELETE FROM gmail_labels WHERE account_id = ? AND label_id = ?;",
                        bindings: [.text(delta.accountID), .text(labelID)]
                    )
                    try scrubLabelFromMessages(accountID: delta.accountID, labelID: labelID)
                }
                if !delta.upsertedMessages.isEmpty {
                    let batch = try makeMessageWriteBatch(preserveCachedContent: true, skipLabelDelete: false)
                    defer { batch.finalize() }
                    for message in delta.upsertedMessages {
                        try validate(message: message)
                        try insertMessage(
                            message,
                            accountID: delta.accountID,
                            preserveCachedContent: true,
                            batch: batch
                        )
                    }
                }
                for messageID in delta.removedMessageIDs {
                    try validate(messageID: messageID)
                    try execute(
                        "DELETE FROM gmail_messages WHERE account_id = ? AND message_id = ?;",
                        bindings: [.text(delta.accountID), .text(messageID)]
                    )
                }
                try removeStoredParts(accountID: delta.accountID, messageIDs: Set(delta.removedMessageIDs))
                try updateState(
                    accountID: delta.accountID,
                    historyID: delta.historyID,
                    lastDeltaSyncAt: delta.lastDeltaSyncAt,
                    metadataHeadersVersion: delta.metadataHeadersVersion
                )
                let labelsAfter = mark == nil ? [:] : try labelSets(accountID: delta.accountID, messageIDs: changedIDs)
                try commit()
                if let changes = Self.labelCountChanges(from: labelsBefore, to: labelsAfter) {
                    keepLabelCounts(since: mark, accountID: delta.accountID, changes: changes)
                }
                if !delta.upsertedLabels.isEmpty
                    || !delta.removedLabelIDs.isEmpty
                    || !delta.upsertedMessages.isEmpty
                    || !delta.removedMessageIDs.isEmpty {
                    mutationVersion &+= 1
                }
                return GmailStoreVersionTransition(before: versionBefore, after: mutationVersion)
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    private func readAccountState(accountID: String) throws -> GmailAccountState? {
        try withReadConnection { connection in
            let statement = try prepare("""
            SELECT email_address, history_id, last_full_sync_at, last_delta_sync_at, metadata_headers_version
            FROM gmail_accounts WHERE account_id = ?;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return GmailAccountState(
                accountID: accountID,
                emailAddress: string(statement, column: 0) ?? "",
                historyID: string(statement, column: 1),
                lastFullSyncAt: date(statement, column: 2),
                lastDeltaSyncAt: date(statement, column: 3),
                metadataHeadersVersion: Int(sqlite3_column_int64(statement, 4))
            )
        }
    }

    private func readMessages(accountID: String) throws -> [GmailMessage] {
        let blobs: [Data] = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT message_json FROM gmail_messages
            WHERE account_id = ? ORDER BY message_id ASC;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            return try collectBlobRows(from: statement)
        }
        return try decodeMessageBlobs(blobs)
    }

    private func readMessage(accountID: String, messageID: String) throws -> GmailMessage? {
        let data: Data? = try withReadConnection { connection in
            let statement = try prepare("""
            SELECT message_json FROM gmail_messages
            WHERE account_id = ? AND message_id = ? LIMIT 1;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(messageID, to: statement, at: 2)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            guard let data = blob(statement, column: 0) else {
                throw GmailAccountStoreError.malformedStoredMessage
            }
            return data
        }
        guard let data else { return nil }
        return try decodeMessage(data)
    }

    private func readLabels(accountID: String) throws -> [GmailLabel] {
        try withReadConnection { connection in
            let statement = try prepare("""
            SELECT label_id, name, type, label_list_visibility,
                   message_list_visibility, color_json, messages_total,
                   messages_unread, threads_total, threads_unread
            FROM gmail_labels WHERE account_id = ? ORDER BY label_id ASC;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            var result: [GmailLabel] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let color = blob(statement, column: 5).flatMap {
                    try? JSONDecoder().decode(GmailLabelColor.self, from: $0)
                }
                let storedName = string(statement, column: 1) ?? ""
                let name = try openText(storedName)
                result.append(GmailLabel(
                    id: string(statement, column: 0) ?? "",
                    name: name,
                    type: string(statement, column: 2),
                    labelListVisibility: string(statement, column: 3),
                    messageListVisibility: string(statement, column: 4),
                    color: color,
                    messagesTotal: integer(statement, column: 6),
                    messagesUnread: integer(statement, column: 7),
                    threadsTotal: integer(statement, column: 8),
                    threadsUnread: integer(statement, column: 9)
                ))
            }
            return result
        }
    }

    private func readMessageLabelIDs(accountID: String, messageID: String) throws -> [String] {
        try withReadConnection { connection in
            let statement = try prepare("""
            SELECT label_id FROM gmail_message_labels
            WHERE account_id = ? AND message_id = ? ORDER BY label_id ASC;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            bind(messageID, to: statement, at: 2)
            var result: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let labelID = string(statement, column: 0) { result.append(labelID) }
            }
            return result
        }
    }

    private func accountExists(accountID: String) throws -> Bool {
        let statement = try prepare("SELECT 1 FROM gmail_accounts WHERE account_id = ? LIMIT 1;")
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func insertState(_ state: GmailAccountState) throws {
        try execute("""
        INSERT INTO gmail_accounts
            (account_id, email_address, history_id, last_full_sync_at, last_delta_sync_at, metadata_headers_version)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id) DO UPDATE SET
            email_address = excluded.email_address,
            history_id = excluded.history_id,
            last_full_sync_at = excluded.last_full_sync_at,
            last_delta_sync_at = excluded.last_delta_sync_at,
            metadata_headers_version = excluded.metadata_headers_version;
        """, bindings: [
            .text(state.accountID), .text(state.emailAddress), .optionalText(state.historyID),
            .optionalDate(state.lastFullSyncAt), .optionalDate(state.lastDeltaSyncAt),
            .optionalInt(state.metadataHeadersVersion)
        ])
    }

    private func updateState(
        accountID: String,
        historyID: String?,
        lastDeltaSyncAt: Date?,
        metadataHeadersVersion: Int?
    ) throws {
        try execute("""
        UPDATE gmail_accounts SET
            history_id = COALESCE(?, history_id),
            last_delta_sync_at = COALESCE(?, last_delta_sync_at),
            metadata_headers_version = COALESCE(?, metadata_headers_version)
        WHERE account_id = ?;
        """, bindings: [
            .optionalText(historyID),
            .optionalDate(lastDeltaSyncAt),
            .optionalInt(metadataHeadersVersion),
            .text(accountID)
        ])
    }

    private func insertLabel(_ label: GmailLabel, accountID: String) throws {
        let colorData = try label.color.map { try JSONEncoder().encode($0) }
        let sealedName = try sealText(label.name)
        try execute("""
        INSERT INTO gmail_labels
            (account_id, label_id, name, type, label_list_visibility,
             message_list_visibility, color_json, messages_total,
             messages_unread, threads_total, threads_unread)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(account_id, label_id) DO UPDATE SET
            name = excluded.name, type = excluded.type,
            label_list_visibility = excluded.label_list_visibility,
            message_list_visibility = excluded.message_list_visibility,
            color_json = excluded.color_json,
            messages_total = excluded.messages_total,
            messages_unread = excluded.messages_unread,
            threads_total = excluded.threads_total,
            threads_unread = excluded.threads_unread;
        """, bindings: [
            .text(accountID), .text(label.id), .text(sealedName), .optionalText(label.type),
            .optionalText(label.labelListVisibility), .optionalText(label.messageListVisibility),
            .optionalBlob(colorData), .optionalInt(label.messagesTotal), .optionalInt(label.messagesUnread),
            .optionalInt(label.threadsTotal), .optionalInt(label.threadsUnread)
        ])
    }

    private struct MessageWriteBatch {
        let selectExisting: OpaquePointer?
        let upsertMessage: OpaquePointer
        let deleteLabels: OpaquePointer?
        let insertLabel: OpaquePointer
        let encoder: JSONEncoder
        let decoder: JSONDecoder

        func finalize() {
            if let selectExisting { sqlite3_finalize(selectExisting) }
            sqlite3_finalize(upsertMessage)
            if let deleteLabels { sqlite3_finalize(deleteLabels) }
            sqlite3_finalize(insertLabel)
        }
    }

    private func makeMessageWriteBatch(
        preserveCachedContent: Bool,
        skipLabelDelete: Bool
    ) throws -> MessageWriteBatch {
        let selectExisting: OpaquePointer? = preserveCachedContent
            ? try prepare(
                "SELECT message_json, content_hash FROM gmail_messages WHERE account_id = ? AND message_id = ? LIMIT 1;"
            )
            : nil
        do {
            let upsertMessage = try prepare("""
            INSERT INTO gmail_messages
                (account_id, message_id, thread_id, internal_date, header_date, content_hash, message_json)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(account_id, message_id) DO UPDATE SET
                thread_id = excluded.thread_id, internal_date = excluded.internal_date,
                header_date = excluded.header_date, content_hash = excluded.content_hash,
                message_json = excluded.message_json;
            """)
            do {
                let deleteLabels: OpaquePointer? = skipLabelDelete
                    ? nil
                    : try prepare("DELETE FROM gmail_message_labels WHERE account_id = ? AND message_id = ?;")
                do {
                    let insertLabel = try prepare("""
                    INSERT INTO gmail_message_labels (account_id, message_id, label_id, internal_date, header_date)
                    VALUES (?, ?, ?, ?, ?);
                    """)
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    return MessageWriteBatch(
                        selectExisting: selectExisting,
                        upsertMessage: upsertMessage,
                        deleteLabels: deleteLabels,
                        insertLabel: insertLabel,
                        encoder: encoder,
                        decoder: JSONDecoder()
                    )
                } catch {
                    if let deleteLabels { sqlite3_finalize(deleteLabels) }
                    throw error
                }
            } catch {
                sqlite3_finalize(upsertMessage)
                throw error
            }
        } catch {
            if let selectExisting { sqlite3_finalize(selectExisting) }
            throw error
        }
    }

    private func insertMessage(
        _ message: GmailMessage,
        accountID: String,
        preserveCachedContent: Bool = true,
        batch: MessageWriteBatch? = nil
    ) throws {
        if let batch {
            try insertMessage(
                message,
                accountID: accountID,
                preserveCachedContent: preserveCachedContent,
                using: batch
            )
            return
        }
        let singleBatch = try makeMessageWriteBatch(
            preserveCachedContent: preserveCachedContent,
            skipLabelDelete: false
        )
        defer { singleBatch.finalize() }
        try insertMessage(
            message,
            accountID: accountID,
            preserveCachedContent: preserveCachedContent,
            using: singleBatch
        )
    }

    private func insertMessage(
        _ message: GmailMessage,
        accountID: String,
        preserveCachedContent: Bool,
        using batch: MessageWriteBatch
    ) throws {
        let merged: GmailMessage
        if preserveCachedContent, let selectExisting = batch.selectExisting {
            let existing = try storedMessageRecord(
                accountID: accountID,
                messageID: message.id,
                statement: selectExisting,
                decoder: batch.decoder
            )
            merged = message.preservingCachedContent(from: existing?.message)
            if let existing,
               existing.hasContentHash,
               existing.isEncrypted,
               existing.message == merged {
                return
            }
        } else {
            merged = message
        }

        // Encode once with `.sortedKeys` so the same canonical bytes produce both
        // the deterministic `content_hash` and the AES-256-GCM ciphertext.
        let encodedPlaintext = try batch.encoder.encode(merged)
        let contentHashValue = Int(GmailMessageSummary.contentHash(for: encodedPlaintext))
        let messageData = try sealPayload(encodedPlaintext)
        let internalDateValue = Self.internalDateMilliseconds(of: merged)
        let headerDateValue = GmailMessageDateOrdering.projectedDate(of: merged)

        sqlite3_reset(batch.upsertMessage)
        sqlite3_clear_bindings(batch.upsertMessage)
        bind(accountID, to: batch.upsertMessage, at: 1)
        bind(message.id, to: batch.upsertMessage, at: 2)
        bind(.optionalText(merged.threadID), to: batch.upsertMessage, at: 3)
        bind(.optionalInt(internalDateValue), to: batch.upsertMessage, at: 4)
        bind(.optionalDate(headerDateValue), to: batch.upsertMessage, at: 5)
        bind(.optionalInt(contentHashValue), to: batch.upsertMessage, at: 6)
        bind(messageData, to: batch.upsertMessage, at: 7)
        guard sqlite3_step(batch.upsertMessage) == SQLITE_DONE else {
            throw GmailAccountStoreError.databaseFailure
        }

        if let deleteLabels = batch.deleteLabels {
            sqlite3_reset(deleteLabels)
            sqlite3_clear_bindings(deleteLabels)
            bind(accountID, to: deleteLabels, at: 1)
            bind(message.id, to: deleteLabels, at: 2)
            guard sqlite3_step(deleteLabels) == SQLITE_DONE else {
                throw GmailAccountStoreError.databaseFailure
            }
        }

        for labelID in merged.labelIDs {
            sqlite3_reset(batch.insertLabel)
            sqlite3_clear_bindings(batch.insertLabel)
            bind(accountID, to: batch.insertLabel, at: 1)
            bind(message.id, to: batch.insertLabel, at: 2)
            bind(labelID, to: batch.insertLabel, at: 3)
            bind(.optionalInt(internalDateValue), to: batch.insertLabel, at: 4)
            bind(.optionalDate(headerDateValue), to: batch.insertLabel, at: 5)
            guard sqlite3_step(batch.insertLabel) == SQLITE_DONE else {
                throw GmailAccountStoreError.databaseFailure
            }
        }
    }

    /// Parses the stored millisecond date with the same semantics as the
    /// former `CAST(json_extract(..., '$.internalDate') AS INTEGER)` sort:
    /// missing stays NULL and non-numeric values coerce to zero.
    private static func internalDateMilliseconds(of message: GmailMessage) -> Int? {
        message.internalDate.map { Int(Int64($0.trimmingCharacters(in: .whitespaces)) ?? 0) }
    }

    private func storedMessageRecord(
        accountID: String,
        messageID: String,
        statement: OpaquePointer,
        decoder: JSONDecoder
    ) throws -> (message: GmailMessage, isEncrypted: Bool, hasContentHash: Bool)? {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        bind(accountID, to: statement, at: 1)
        bind(messageID, to: statement, at: 2)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let data = blob(statement, column: 0)
        else { return nil }
        let hasContentHash = sqlite3_column_type(statement, 1) != SQLITE_NULL
        let isEncrypted = LocalStoreCipher.isEncrypted(data)
        let plaintext = try openPayload(data)
        guard let decoded = try? decoder.decode(GmailMessage.self, from: plaintext) else { return nil }
        return (decoded, isEncrypted, hasContentHash)
    }

    private func scrubLabelFromMessages(accountID: String, labelID: String) throws {
        let statement = try prepare("SELECT message_id, message_json FROM gmail_messages WHERE account_id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        var messages: [GmailMessage] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let data = blob(statement, column: 1) else { continue }
            let plaintext = try openPayload(data)
            guard let message = try? JSONDecoder().decode(GmailMessage.self, from: plaintext)
            else { continue }
            if message.labelIDs.contains(labelID) {
                messages.append(message.withoutLabel(labelID))
            }
        }
        if !messages.isEmpty {
            let batch = try makeMessageWriteBatch(preserveCachedContent: true, skipLabelDelete: false)
            defer { batch.finalize() }
            for message in messages {
                try insertMessage(message, accountID: accountID, preserveCachedContent: true, batch: batch)
            }
        }
    }

    private func scrubContentFromMessages(accountID: String, messageIDs: Set<String>?) throws {
        // Decode only the targeted rows in bounded chunks so large retention sweeps
        // stay well below SQLite's bind/expression limits; a full scrub walks the table.
        var messages: [GmailMessage] = []
        let decoder = JSONDecoder()
        if let messageIDs {
            let sortedIDs = messageIDs.sorted()
            for start in stride(from: 0, to: sortedIDs.count, by: Self.sqlBatchSize) {
                let slice = sortedIDs[start ..< min(start + Self.sqlBatchSize, sortedIDs.count)]
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                let statement = try prepare("""
                SELECT message_id, message_json FROM gmail_messages
                WHERE account_id = ? AND message_id IN (\(placeholders));
                """)
                defer { sqlite3_finalize(statement) }
                bind(accountID, to: statement, at: 1)
                for (offset, id) in slice.enumerated() {
                    bind(id, to: statement, at: Int32(offset + 2))
                }
                while sqlite3_step(statement) == SQLITE_ROW {
                    guard let data = blob(statement, column: 1) else { continue }
                    let plaintext = try openPayload(data)
                    guard let message = try? decoder.decode(GmailMessage.self, from: plaintext) else { continue }
                    messages.append(message.withoutContent())
                }
            }
        } else {
            let statement = try prepare("""
            SELECT message_id, message_json FROM gmail_messages
            WHERE account_id = ?;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let data = blob(statement, column: 1) else { continue }
                let plaintext = try openPayload(data)
                guard let message = try? decoder.decode(GmailMessage.self, from: plaintext) else { continue }
                messages.append(message.withoutContent())
            }
        }
        if !messages.isEmpty {
            let batch = try makeMessageWriteBatch(preserveCachedContent: false, skipLabelDelete: false)
            defer { batch.finalize() }
            for message in messages {
                try insertMessage(message, accountID: accountID, preserveCachedContent: false, batch: batch)
            }
        }
    }

    private func pruneCachedContent(
        accountID: String,
        keepingMessageIDs: Set<String>,
        keepingAttachmentIDs: Set<String>
    ) throws {
        // Use temporary tables + `NOT EXISTS` rather than building dynamic OR-chains
        // or huge `NOT IN` lists so snapshots of 1,000+ messages never hit SQLite's
        // 1,000-level expression-tree depth limit.
        if keepingMessageIDs.isEmpty {
            try execute("DELETE FROM gmail_bodies WHERE account_id = ?;", bindings: [.text(accountID)])
            try execute("DELETE FROM gmail_raw_sources WHERE account_id = ?;", bindings: [.text(accountID)])
        } else {
            try populateTempIDTable("_brev_keep_message_ids", ids: keepingMessageIDs)
            try execute("""
            DELETE FROM gmail_bodies
            WHERE account_id = ?
              AND NOT EXISTS (SELECT 1 FROM _brev_keep_message_ids WHERE id = gmail_bodies.message_id);
            """, bindings: [.text(accountID)])
            try execute("""
            DELETE FROM gmail_raw_sources
            WHERE account_id = ?
              AND NOT EXISTS (SELECT 1 FROM _brev_keep_message_ids WHERE id = gmail_raw_sources.message_id);
            """, bindings: [.text(accountID)])
        }
        try deleteAttachmentCacheRows(
            accountID: accountID,
            keepingAttachmentIDs: keepingAttachmentIDs,
            keepingMessageIDs: keepingMessageIDs,
            keepMessageTablePopulated: !keepingMessageIDs.isEmpty
        )
        if !keepingMessageIDs.isEmpty {
            try execute("DELETE FROM _brev_keep_message_ids;")
        }
    }

    private func populateTempIDTable(_ tableName: String, ids: Set<String>) throws {
        try execute("CREATE TEMP TABLE IF NOT EXISTS \(tableName) (id TEXT PRIMARY KEY);")
        try execute("DELETE FROM \(tableName);")
        guard !ids.isEmpty else { return }
        let insertStatement = try prepare("INSERT OR IGNORE INTO \(tableName) (id) VALUES (?);")
        defer { sqlite3_finalize(insertStatement) }
        for id in ids {
            sqlite3_reset(insertStatement)
            sqlite3_clear_bindings(insertStatement)
            bind(id, to: insertStatement, at: 1)
            guard sqlite3_step(insertStatement) == SQLITE_DONE else {
                throw GmailAccountStoreError.databaseFailure
            }
        }
    }

    private func deleteAttachmentCacheRows(
        accountID: String,
        keepingAttachmentIDs: Set<String>,
        keepingMessageIDs: Set<String>,
        keepMessageTablePopulated: Bool
    ) throws {
        if keepingAttachmentIDs.isEmpty, keepingMessageIDs.isEmpty {
            try execute("DELETE FROM gmail_attachments WHERE account_id = ?;", bindings: [.text(accountID)])
            return
        }
        if !keepingAttachmentIDs.isEmpty {
            try populateTempIDTable("_brev_keep_attachment_ids", ids: keepingAttachmentIDs)
        }
        defer {
            if !keepingAttachmentIDs.isEmpty {
                try? execute("DELETE FROM _brev_keep_attachment_ids;")
            }
        }
        var keepClauses: [String] = []
        if !keepingAttachmentIDs.isEmpty {
            keepClauses.append(
                "EXISTS (SELECT 1 FROM _brev_keep_attachment_ids WHERE id = gmail_attachments.attachment_id)"
            )
        }
        if keepMessageTablePopulated {
            keepClauses.append("""
            (gmail_attachments.message_id IS NOT NULL
             AND EXISTS (SELECT 1 FROM _brev_keep_message_ids WHERE id = gmail_attachments.message_id))
            """)
            keepClauses.append(
                "EXISTS (SELECT 1 FROM _brev_keep_message_ids WHERE id = gmail_attachments.attachment_id)"
            )
        }
        try execute(
            "DELETE FROM gmail_attachments WHERE account_id = ? AND NOT (\(keepClauses.joined(separator: " OR ")));",
            bindings: [.text(accountID)]
        )
    }

    /// Runs inside the caller's transaction, alongside the message and cursor update.
    private func removeStoredParts(accountID: String, messageIDs: Set<String>) throws {
        let sortedIDs = messageIDs.sorted()
        // Delete in bounded 200-ID batches inside one transaction so retention
        // sweeps over 500+ messages stay constant-depth in SQLite's parser.
        for start in stride(from: 0, to: sortedIDs.count, by: Self.sqlBatchSize) {
            let slice = sortedIDs[start ..< min(start + Self.sqlBatchSize, sortedIDs.count)]
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
            var bindings: [Binding] = [.text(accountID)]
            bindings.append(contentsOf: slice.map { .text($0) })
            try execute(
                "DELETE FROM gmail_bodies WHERE account_id = ? AND message_id IN (\(placeholders));",
                bindings: bindings
            )
            try execute(
                "DELETE FROM gmail_raw_sources WHERE account_id = ? AND message_id IN (\(placeholders));",
                bindings: bindings
            )
            var attachmentBindings: [Binding] = [.text(accountID)]
            attachmentBindings.append(contentsOf: slice.map { .text($0) })
            attachmentBindings.append(contentsOf: slice.map { .text($0) })
            try execute("""
            DELETE FROM gmail_attachments
            WHERE account_id = ?
              AND (attachment_id IN (\(placeholders)) OR message_id IN (\(placeholders)));
            """, bindings: attachmentBindings)
        }
    }

    public func removeCachedContent(accountID: String, messageIDs: Set<String>) async throws {
        try validate(accountID: accountID)
        try lock.withLock {
            guard !messageIDs.isEmpty else { return }
            try begin()
            do {
                try removeStoredParts(accountID: accountID, messageIDs: messageIDs)
                try scrubContentFromMessages(accountID: accountID, messageIDs: messageIDs)
                try commit()
            } catch {
                try? rollback()
                throw normalized(error)
            }
        }
    }

    public func removeAllCachedContent(accountID: String) async throws {
        try validate(accountID: accountID)
        try lock.withLock {
            try execute("DELETE FROM gmail_bodies WHERE account_id = ?;", bindings: [.text(accountID)])
            try execute("DELETE FROM gmail_raw_sources WHERE account_id = ?;", bindings: [.text(accountID)])
            try execute("DELETE FROM gmail_attachments WHERE account_id = ?;", bindings: [.text(accountID)])
            try scrubContentFromMessages(accountID: accountID, messageIDs: nil)
        }
    }

    private func deleteAccount(accountID: String) throws {
        try execute("DELETE FROM gmail_accounts WHERE account_id = ?;", bindings: [.text(accountID)])
    }

    private func begin() throws { try execute("BEGIN IMMEDIATE;") }
    private func commit() throws { try execute("COMMIT;") }
    private func rollback() throws { try execute("ROLLBACK;") }

    private enum Binding {
        case text(String)
        case optionalText(String?)
        case blob(Data)
        case optionalBlob(Data?)
        case optionalInt(Int?)
        case optionalDate(Date?)
    }

    private func execute(_ sql: String, bindings: [Binding] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        for (offset, binding) in bindings.enumerated() {
            bind(binding, to: statement, at: Int32(offset + 1))
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw GmailAccountStoreError.databaseFailure
        }
    }

    private func executeScript(_ sql: String) throws {
        guard let database else { throw GmailAccountStoreError.databaseFailure }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw GmailAccountStoreError.databaseFailure
        }
    }

    private func withReadConnection<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        if let readDatabase {
            return try readLock.withLock {
                try body(readDatabase)
            }
        }
        return try lock.withLock {
            guard let database else { throw GmailAccountStoreError.databaseFailure }
            return try body(database)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let database else { throw GmailAccountStoreError.databaseFailure }
        return try prepare(sql, on: database)
    }

    private func prepare(_ sql: String, on connection: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK,
              let statement
        else { throw GmailAccountStoreError.databaseFailure }
        return statement
    }

    private func bind(_ value: Binding, to statement: OpaquePointer, at index: Int32) {
        switch value {
        case .text(let value): bind(value, to: statement, at: index)
        case .optionalText(let value):
            if let value { bind(value, to: statement, at: index) } else { sqlite3_bind_null(statement, index) }
        case .blob(let value): bind(value, to: statement, at: index)
        case .optionalBlob(let value):
            if let value { bind(value, to: statement, at: index) } else { sqlite3_bind_null(statement, index) }
        case .optionalInt(let value):
            if let value { sqlite3_bind_int64(statement, index, Int64(value)) } else { sqlite3_bind_null(statement, index) }
        case .optionalDate(let value):
            if let value { sqlite3_bind_double(statement, index, value.timeIntervalSince1970) } else { sqlite3_bind_null(
                statement,
                index
            ) }
        }
    }

    private func bind(_ value: String, to statement: OpaquePointer, at index: Int32) {
        sqlite3_bind_text(statement, index, value, -1, Self.transient)
    }

    private func bind(_ value: Data, to statement: OpaquePointer, at index: Int32) {
        _ = value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(value.count), Self.transient)
        }
    }

    private func string(_ statement: OpaquePointer, column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let value = sqlite3_column_text(statement, column)
        else { return nil }
        return String(cString: value)
    }

    private func integer(_ statement: OpaquePointer, column: Int32) -> Int? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(statement, column))
    }

    private func date(_ statement: OpaquePointer, column: Int32) -> Date? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(statement, column))
    }

    private func blob(_ statement: OpaquePointer, column: Int32) -> Data? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(statement, column)
        else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }

    private func sealPayload(_ data: Data) throws -> Data {
        try cipher.seal(data)
    }

    private func openPayload(_ data: Data) throws -> Data {
        try cipher.open(data)
    }

    private func sealText(_ value: String) throws -> String {
        try cipher.sealString(value)
    }

    private func openText(_ value: String) throws -> String {
        try cipher.openString(value)
    }

    private func decodeMessage(_ data: Data, using decoder: JSONDecoder = JSONDecoder()) throws -> GmailMessage {
        let plaintext = try openPayload(data)
        guard let message = try? decoder.decode(GmailMessage.self, from: plaintext) else {
            throw GmailAccountStoreError.malformedStoredMessage
        }
        return message
    }

    private func normalized(_ error: Error) -> Error {
        if error is LocalStoreCipherError {
            return error
        }
        return error as? GmailAccountStoreError ?? GmailAccountStoreError.databaseFailure
    }

    private static let schemaSQL = """
    CREATE TABLE IF NOT EXISTS gmail_accounts (
        account_id TEXT PRIMARY KEY NOT NULL,
        email_address TEXT NOT NULL,
        history_id TEXT,
        last_full_sync_at REAL,
        last_delta_sync_at REAL,
        metadata_headers_version INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS gmail_labels (
        account_id TEXT NOT NULL,
        label_id TEXT NOT NULL,
        name TEXT NOT NULL,
        type TEXT,
        label_list_visibility TEXT,
        message_list_visibility TEXT,
        color_json BLOB,
        messages_total INTEGER,
        messages_unread INTEGER,
        threads_total INTEGER,
        threads_unread INTEGER,
        PRIMARY KEY (account_id, label_id),
        FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS gmail_messages (
        account_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        thread_id TEXT,
        internal_date INTEGER,
        header_date REAL,
        content_hash INTEGER,
        message_json BLOB NOT NULL,
        PRIMARY KEY (account_id, message_id),
        FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS gmail_message_labels (
        account_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        label_id TEXT NOT NULL,
        internal_date INTEGER,
        header_date REAL,
        PRIMARY KEY (account_id, message_id, label_id),
        FOREIGN KEY (account_id, message_id)
            REFERENCES gmail_messages(account_id, message_id) ON DELETE CASCADE,
        FOREIGN KEY (account_id, label_id)
            REFERENCES gmail_labels(account_id, label_id) ON DELETE CASCADE
    );
    CREATE INDEX IF NOT EXISTS gmail_messages_thread_idx
        ON gmail_messages(account_id, thread_id);
    CREATE TABLE IF NOT EXISTS gmail_bodies (
        account_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        body_json BLOB NOT NULL,
        PRIMARY KEY (account_id, message_id),
        FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS gmail_raw_sources (
        account_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        raw_source TEXT NOT NULL,
        PRIMARY KEY (account_id, message_id),
        FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS gmail_attachments (
        account_id TEXT NOT NULL,
        attachment_id TEXT NOT NULL,
        message_id TEXT,
        data BLOB NOT NULL,
        PRIMARY KEY (account_id, attachment_id),
        FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS gmail_staged_drafts (
        account_id TEXT NOT NULL,
        draft_id TEXT NOT NULL,
        remote_id TEXT,
        draft_json BLOB NOT NULL,
        PRIMARY KEY (account_id, draft_id),
        FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE INDEX IF NOT EXISTS gmail_staged_drafts_remote_idx ON gmail_staged_drafts(account_id, remote_id);
    CREATE TABLE IF NOT EXISTS gmail_staged_attachments (
        account_id TEXT NOT NULL,
        attachment_id TEXT NOT NULL,
        draft_id TEXT NOT NULL,
        attachment_json BLOB NOT NULL,
        byte_count INTEGER NOT NULL,
        PRIMARY KEY (account_id, attachment_id),
        FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE INDEX IF NOT EXISTS gmail_staged_attachments_draft_idx ON gmail_staged_attachments(account_id, draft_id);
    CREATE TABLE IF NOT EXISTS gmail_scheduled_sends (
        account_id TEXT NOT NULL,
        draft_id TEXT NOT NULL,
        draft_json BLOB NOT NULL,
        mime BLOB NOT NULL,
        scheduled_at REAL NOT NULL,
        state TEXT NOT NULL DEFAULT 'waiting',
        attempt_id TEXT,
        owner_id TEXT,
        attempt_count INTEGER NOT NULL DEFAULT 0,
        next_attempt_at REAL,
        last_error TEXT,
        PRIMARY KEY(account_id, draft_id),
        FOREIGN KEY(account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
    );
    CREATE INDEX IF NOT EXISTS gmail_scheduled_due_idx ON gmail_scheduled_sends(account_id, state, scheduled_at);
    CREATE INDEX IF NOT EXISTS gmail_conversation_idx ON gmail_messages (
        account_id, COALESCE(NULLIF(thread_id, ''), message_id), message_id
    );
    PRAGMA user_version = 9;
    """

    /// Indexes over the materialized columns run after migrateMaterializedColumns:
    /// a pre-v5 database has no internal_date column until the ALTER lands.
    private static let materializedIndexSQL = """
    DROP INDEX IF EXISTS gmail_messages_received_idx;
    CREATE INDEX gmail_messages_received_idx
        ON gmail_messages(account_id, internal_date DESC, message_id);
    CREATE INDEX IF NOT EXISTS gmail_messages_header_date_idx
        ON gmail_messages(account_id, header_date DESC, message_id);
    CREATE INDEX IF NOT EXISTS gmail_message_labels_label_idx
        ON gmail_message_labels(account_id, label_id, message_id);
    CREATE INDEX IF NOT EXISTS gmail_message_labels_received_idx
        ON gmail_message_labels(account_id, label_id, internal_date DESC, message_id);
    CREATE INDEX IF NOT EXISTS gmail_message_labels_header_date_idx
        ON gmail_message_labels(account_id, label_id, header_date DESC, message_id);
    CREATE INDEX IF NOT EXISTS gmail_attachments_message_idx
        ON gmail_attachments(account_id, message_id);
    """
}

/// A lightweight per-message index row for refresh diffing and retention
/// sweeps, read without decoding `message_json`.
public struct GmailMessageSummary: Sendable, Equatable {
    /// Stable Gmail message identifier.
    public let id: String
    /// FNV-1a hash of the stored record; a content change flips the hash.
    public let contentHash: Int64
    /// Label membership in stored order, used for folder attribution.
    public let labelIDs: [String]
    /// Received timestamp in milliseconds since the epoch, when known.
    public let internalDateMilliseconds: Int64?

    /// Creates a message summary row.
    public init(id: String, contentHash: Int64, labelIDs: [String], internalDateMilliseconds: Int64?) {
        self.id = id
        self.contentHash = contentHash
        self.labelIDs = labelIDs
        self.internalDateMilliseconds = internalDateMilliseconds
    }

    /// Summarizes a decoded message for stores without a scan seam; hashing
    /// the canonical encoding preserves the decoded-diff semantics exactly.
    public init(encoding message: GmailMessage) {
        self.init(
            id: message.id,
            contentHash: Self.contentHash(for: message),
            labelIDs: message.labelIDs,
            internalDateMilliseconds: message.internalDate
                .map { Int64($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        )
    }

    /// FNV-1a 64-bit hash of the message's canonical encoding. The sort makes
    /// the marker deterministic: Foundation's keyed-container output order is
    /// otherwise unspecified, so hashing raw bytes can flip on an unchanged
    /// re-upsert even though the decoded content is identical.
    public static func contentHash(for message: GmailMessage) -> Int64 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(message) else { return 0 }
        return contentHash(for: data)
    }

    /// FNV-1a 64-bit hash of stored record bytes; stable across processes so
    /// it can also persist as a cheap change marker.
    public static func contentHash(for data: Data) -> Int64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return Int64(bitPattern: hash)
    }
}

/// Optional scan seam for stores that can summarize rows without decoding
/// every stored payload. `GmailAPIBackend` falls back to decode-based
/// snapshots when the store does not offer it.
public protocol GmailMessageSummaryScanning: GmailAccountStore {
    /// Lists one summary per stored message for diffing and retention sweeps.
    func messageSummaries(accountID: String) async throws -> [GmailMessageSummary]
}

public extension SQLiteGmailAccountStore {
    /// Reads every row's change marker and retention metadata without decoding
    /// payloads; label order follows insertion order for folder attribution.
    func messageSummaries(accountID: String) async throws -> [GmailMessageSummary] {
        try validate(accountID: accountID)
        return try withReadConnection { connection in
            let statement = try prepare("""
            SELECT m.message_id, m.content_hash, m.internal_date, l.label_id
            FROM gmail_messages AS m
            LEFT JOIN gmail_message_labels AS l
                ON l.account_id = m.account_id AND l.message_id = m.message_id
            WHERE m.account_id = ?
            ORDER BY m.message_id, l.rowid;
            """, on: connection)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            var result: [GmailMessageSummary] = []
            var currentID: String?
            var contentHash: Int64 = 0
            var internalDate: Int64?
            var labelIDs: [String] = []
            func flush() {
                guard let id = currentID else { return }
                result.append(GmailMessageSummary(
                    id: id,
                    contentHash: contentHash,
                    labelIDs: labelIDs,
                    internalDateMilliseconds: internalDate
                ))
            }
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                guard let id = string(statement, column: 0) else {
                    throw GmailAccountStoreError.malformedStoredMessage
                }
                if id != currentID {
                    flush()
                    currentID = id
                    contentHash = sqlite3_column_type(statement, 1) == SQLITE_NULL
                        ? 0 : sqlite3_column_int64(statement, 1)
                    internalDate = sqlite3_column_type(statement, 2) == SQLITE_NULL
                        ? nil : sqlite3_column_int64(statement, 2)
                    labelIDs = []
                }
                if let labelID = string(statement, column: 3) { labelIDs.append(labelID) }
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
            flush()
            return result
        }
    }
}

// Staged compose content is separate from the evictable message cache. It can
// exist before the first draft save, but always belongs to an initialized account.
public extension SQLiteGmailAccountStore {
    /// Reads local compose state by local or current provider draft identity.
    func stagedDraft(accountID: String, draftID: String) async throws -> GmailStagedDraft? {
        try validate(accountID: accountID)
        return try lock.withLock { try stagedDraftWithoutLock(accountID: accountID, draftID: draftID) }
    }

    /// Commits compose content before the caller reports that staging succeeded.
    func setStagedDraft(_ record: GmailStagedDraft, accountID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: record.draft.id)
        try writeKeepingLabelCounts(accountID: accountID) { try setStagedDraftWithoutLock(record, accountID: accountID) }
    }

    /// Commits a draft with all its files in one transaction.
    func setStagedDraft(_ record: GmailStagedDraft, files: [GmailStagedAttachment], accountID: String) async throws {
        try validate(accountID: accountID)
        try validate(messageID: record.draft.id)
        guard files.allSatisfy({ !$0.id.isEmpty && !$0.draftID.isEmpty }) else {
            throw GmailDraftStagingError.invalidIdentifier
        }
        guard files.reduce(0, { $0 + $1.data.count }) <= maxStagedAttachmentBytes else {
            throw GmailDraftStagingError.capacityExceeded(limit: maxStagedAttachmentBytes)
        }
        let payloads = try files.map { try sealPayload(JSONEncoder().encode($0)) }
        try lock.withLock {
            try begin()
            do {
                for (file, payload) in zip(files, payloads) {
                    try setAttachmentWithoutLock(file, payload: payload, accountID: accountID)
                }
                try setStagedDraftWithoutLock(record, accountID: accountID)
                try commit()
            } catch { try? rollback(); throw error }
        }
    }

    /// Reads every stored draft, leaving out a row that cannot be read.
    func stagedDrafts(accountID: String) async throws -> [GmailStagedDraft] {
        try stagedDraftRows(accountID: accountID).compactMap(\.record)
    }

    /// The local IDs of drafts that Gmail may lack. A row that cannot be read counts while it has no Gmail ID.
    func unsyncedDraftIDs(accountID: String) async throws -> Set<String> {
        try Set(stagedDraftRows(accountID: accountID)
            .filter { $0.record?.isUnsynced ?? !$0.hasRemoteID }.map(\.draftID))
    }

    private func stagedDraftRows(
        accountID: String
    ) throws -> [(draftID: String, hasRemoteID: Bool, record: GmailStagedDraft?)] {
        try validate(accountID: accountID)
        return try lock.withLock { try stagedDraftRowsWithoutLock(accountID: accountID) }
    }

    private func stagedDraftRowsWithoutLock(
        accountID: String
    ) throws -> [(draftID: String, hasRemoteID: Bool, record: GmailStagedDraft?)] {
        let statement = try prepare(
            "SELECT draft_id, remote_id, draft_json FROM gmail_staged_drafts WHERE account_id = ? ORDER BY draft_id;"
        )
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        var rows: [(draftID: String, hasRemoteID: Bool, record: GmailStagedDraft?)] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard let draftID = string(statement, column: 0) else { throw GmailAccountStoreError.databaseFailure }
            let record = blob(statement, column: 2).flatMap { bytes in
                try? JSONDecoder().decode(GmailStagedDraft.self, from: openPayload(bytes))
            }
            rows.append((draftID, string(statement, column: 1) != nil, record))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
        return rows
    }

    /// Reads original staged attachment content independently of the read cache.
    func attachment(accountID: String, attachmentID: String) async throws -> GmailStagedAttachment? {
        try validate(accountID: accountID)
        return try lock.withLock {
            try stagedValue("SELECT attachment_json FROM gmail_staged_attachments WHERE account_id = ? AND attachment_id = ?;",
                            values: [accountID, attachmentID], as: GmailStagedAttachment.self)
        }
    }

    /// Atomically stores one attachment while enforcing the account's aggregate byte bound.
    func setAttachment(_ attachment: GmailStagedAttachment, accountID: String) async throws {
        try validate(accountID: accountID)
        guard !attachment.id.isEmpty, !attachment.draftID.isEmpty else { throw GmailDraftStagingError.invalidIdentifier }
        guard attachment.data.count <= maxStagedAttachmentBytes else {
            throw GmailDraftStagingError.capacityExceeded(limit: maxStagedAttachmentBytes)
        }
        let bytes = try sealPayload(JSONEncoder().encode(attachment))
        try lock.withLock {
            try begin()
            do {
                guard try GmailStagedDraft.hasRoom(
                    for: attachment, among: attachmentSizesWithoutLock(accountID: accountID), limit: maxStagedAttachmentBytes,
                    records: { try stagedDraftRowsWithoutLock(accountID: accountID).compactMap(\.record) }
                ) else { throw GmailDraftStagingError.capacityExceeded(limit: maxStagedAttachmentBytes) }
                try setAttachmentWithoutLock(attachment, payload: bytes, accountID: accountID)
                try commit()
            } catch { try? rollback(); throw error }
        }
    }

    private func attachmentSizesWithoutLock(accountID: String) throws -> [String: Int] {
        let statement = try prepare("SELECT attachment_id, byte_count FROM gmail_staged_attachments WHERE account_id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(accountID, to: statement, at: 1)
        var sizes: [String: Int] = [:]
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard let id = string(statement, column: 0) else { throw GmailAccountStoreError.databaseFailure }
            sizes[id] = Int(sqlite3_column_int64(statement, 1))
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
        return sizes
    }

    private func setAttachmentWithoutLock(_ attachment: GmailStagedAttachment, payload: Data, accountID: String) throws {
        try execute("""
        INSERT INTO gmail_staged_attachments(account_id, attachment_id, draft_id, attachment_json, byte_count)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(account_id, attachment_id) DO UPDATE SET draft_id = excluded.draft_id,
            attachment_json = excluded.attachment_json, byte_count = excluded.byte_count;
        """, bindings: [.text(accountID), .text(attachment.id), .text(attachment.draftID), .blob(payload),
                        .optionalInt(attachment.data.count)])
    }

    /// Removes a draft and its owned attachments in one transaction, including unattached staging.
    func removeDraft(accountID: String, draftID: String) async throws {
        try validate(accountID: accountID)
        try lock.withLock {
            try begin()
            do {
                let stored = try stagedDraftWithoutLock(accountID: accountID, draftID: draftID)?.draft
                let localID = stored?.id ?? draftID
                let remoteID = stored?.remoteID ?? draftID
                try execute("DELETE FROM gmail_staged_attachments WHERE account_id = ? AND draft_id IN (?, ?);",
                            bindings: [.text(accountID), .text(localID), .text(remoteID)])
                try execute("DELETE FROM gmail_staged_drafts WHERE account_id = ? AND draft_id = ?;",
                            bindings: [.text(accountID), .text(localID)])
                try commit()
            } catch { try? rollback(); throw error }
        }
    }

    /// Clears only the account's compose staging, leaving other accounts and cached mail intact.
    func clear(accountID: String) async throws {
        try validate(accountID: accountID)
        try lock.withLock {
            try begin()
            do { try clearStaging(accountID: accountID); try commit() }
            catch { try? rollback(); throw error }
        }
    }

    private func clearStaging(accountID: String) throws {
        try execute("DELETE FROM gmail_staged_attachments WHERE account_id = ?;", bindings: [.text(accountID)])
        try execute("DELETE FROM gmail_staged_drafts WHERE account_id = ?;", bindings: [.text(accountID)])
    }

    private func stagedDraftWithoutLock(accountID: String, draftID: String) throws -> GmailStagedDraft? {
        try stagedValue("""
        SELECT draft_json FROM gmail_staged_drafts WHERE account_id = ? AND (draft_id = ? OR remote_id = ?)
        ORDER BY draft_id = ? DESC LIMIT 1;
        """, values: [accountID, draftID, draftID, draftID], as: GmailStagedDraft.self)
    }

    private func setStagedDraftWithoutLock(_ record: GmailStagedDraft, accountID: String) throws {
        try execute("""
        INSERT INTO gmail_staged_drafts(account_id, draft_id, remote_id, draft_json) VALUES (?, ?, ?, ?)
        ON CONFLICT(account_id, draft_id) DO UPDATE SET remote_id = excluded.remote_id, draft_json = excluded.draft_json;
        """, bindings: [
            .text(accountID),
            .text(record.draft.id),
            .optionalText(record.draft.remoteID),
            .blob(sealPayload(JSONEncoder().encode(record)))
        ])
    }

    private func stagedValue<Value: Decodable>(_ sql: String, values: [String], as type: Value.Type) throws -> Value? {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            bind(value, to: statement, at: Int32(index + 1))
        }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW, let bytes = blob(statement, column: 0) else { throw GmailAccountStoreError.databaseFailure }
        let plaintext = try openPayload(bytes)
        return try JSONDecoder().decode(type, from: plaintext)
    }
}

private struct GmailDraftSummaryProjection: Decodable {
    let subject: String?
    let to: [Correspondent]?
    let cc: [Correspondent]?
    let bcc: [Correspondent]?

    var recipients: [String] {
        ((to ?? []) + (cc ?? []) + (bcc ?? [])).map { $0.name ?? $0.email }
    }
}

public extension SQLiteGmailAccountStore {
    /// Lists scheduling metadata without loading MIME attachments.
    func scheduledSends(accountID: String) async throws -> [PendingScheduledSend] {
        try validate(accountID: accountID)
        return try lock.withLock {
            let statement = try prepare("""
            SELECT draft_id, scheduled_at, draft_json,
                   state, last_error, next_attempt_at FROM gmail_scheduled_sends
            WHERE account_id = ? ORDER BY scheduled_at, draft_id;
            """)
            defer { sqlite3_finalize(statement) }
            bind(accountID, to: statement, at: 1)
            let decoder = JSONDecoder()
            var result: [PendingScheduledSend] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                guard let id = string(statement, column: 0), let due = date(statement, column: 1),
                      let draftBytes = blob(statement, column: 2),
                      let state = string(statement, column: 3).flatMap(ScheduledSendState.init(rawValue:)) else {
                    throw GmailAccountStoreError.malformedStoredMessage
                }
                let plaintext = try openPayload(draftBytes)
                let summary = try? decoder.decode(GmailDraftSummaryProjection.self, from: plaintext)
                result.append(PendingScheduledSend(draftID: id, scheduledFor: due, subject: summary?.subject ?? "",
                                                   recipients: summary?.recipients ?? [],
                                                   state: state, lastError: string(statement, column: 4),
                                                   nextAttemptAt: date(statement, column: 5)))
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw GmailAccountStoreError.databaseFailure }
            return result
        }
    }

    /// Atomically records explicit scheduling intent and its immutable message content.
    func enqueueScheduledSend(_ draft: Draft, rawMIME: Data, accountID: String) async throws {
        try validate(accountID: accountID)
        guard let due = draft.scheduledFor, due.timeIntervalSince1970.isFinite, !rawMIME.isEmpty, !draft.id.isEmpty else {
            throw GmailScheduledSendError.invalidSchedule
        }
        let bytes = try sealPayload(JSONEncoder().encode(draft))
        let sealedMIME = try sealPayload(rawMIME)
        try lock.withLock {
            try execute("""
            INSERT INTO gmail_scheduled_sends(account_id, draft_id, draft_json, mime, scheduled_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(account_id, draft_id) DO UPDATE SET draft_json = excluded.draft_json,
                mime = excluded.mime, scheduled_at = excluded.scheduled_at, attempt_count = 0,
                next_attempt_at = NULL, last_error = NULL
            WHERE gmail_scheduled_sends.state = 'waiting';
            """, bindings: [.text(accountID), .text(draft.id), .blob(bytes), .blob(sealedMIME), .optionalDate(due)])
            guard sqlite3_changes(database) == 1 else { throw GmailScheduledSendError.inFlight }
        }
    }

    /// Reads the submitted snapshot, independently of later draft autosaves.
    func scheduledDraft(accountID: String, draftID: String) async throws -> Draft? {
        try validate(accountID: accountID)
        return try lock.withLock { try scheduledDraftWithoutLock(accountID: accountID, draftID: draftID) }
    }

    private func scheduledDraftWithoutLock(accountID: String, draftID: String) throws -> Draft? {
        try stagedValue("SELECT draft_json FROM gmail_scheduled_sends WHERE account_id = ? AND draft_id = ?;",
                        values: [accountID, draftID], as: Draft.self)
    }

    /// Claims a due row before any delivery request; simultaneous workers cannot both claim it.
    func claimScheduledSend(accountID: String, draftID: String, now: Date,
                            ownerID: String = "unowned") async throws -> GmailScheduledSendAttempt? {
        try validate(accountID: accountID)
        return try lock.withLock {
            try begin()
            do {
                let attemptID = UUID().uuidString
                try execute("""
                UPDATE gmail_scheduled_sends SET state = 'delivering', attempt_id = ?, owner_id = ?, attempt_count = attempt_count + 1
                WHERE account_id = ? AND draft_id = ? AND state = 'waiting' AND scheduled_at <= ?
                    AND (next_attempt_at IS NULL OR next_attempt_at <= ?);
                """, bindings: [
                    .text(attemptID),
                    .text(ownerID),
                    .text(accountID),
                    .text(draftID),
                    .optionalDate(now),
                    .optionalDate(now)
                ])
                guard sqlite3_changes(database) == 1 else { try commit(); return nil }
                let statement = try prepare("""
                SELECT draft_json, mime, attempt_count FROM gmail_scheduled_sends WHERE account_id = ? AND draft_id = ?;
                """)
                defer { sqlite3_finalize(statement) }
                bind(accountID, to: statement, at: 1)
                bind(draftID, to: statement, at: 2)
                guard sqlite3_step(statement) == SQLITE_ROW, let bytes = blob(statement, column: 0),
                      let storedMIME = blob(statement, column: 1) else {
                    throw GmailAccountStoreError.malformedStoredMessage
                }
                let plaintextDraft = try openPayload(bytes)
                let mime = try openPayload(storedMIME)
                guard !mime.isEmpty else { throw GmailAccountStoreError.malformedStoredMessage }
                let draft = try JSONDecoder().decode(Draft.self, from: plaintextDraft)
                let attempt = GmailScheduledSendAttempt(draft: draft, rawMIME: mime, attemptID: attemptID,
                                                        attemptCount: Int(sqlite3_column_int64(statement, 2)))
                try commit()
                return attempt
            } catch { try? rollback(); throw error }
        }
    }

    /// Removes confirmed intent, retaining newer edits; returns whether its provider draft can be removed.
    func completeScheduledSend(accountID: String, draftID: String, attemptID: String) async throws -> Bool {
        try lock.withLock {
            try begin()
            do {
                let draft = try scheduledDraftWithoutLock(accountID: accountID, draftID: draftID)
                try execute("""
                DELETE FROM gmail_scheduled_sends WHERE account_id = ? AND draft_id = ?
                    AND attempt_id = ? AND state = 'delivering';
                """, bindings: [.text(accountID), .text(draftID), .text(attemptID)])
                guard sqlite3_changes(database) == 1, let draft else { try commit(); return false }
                let staged = try stagedDraftWithoutLock(accountID: accountID, draftID: draftID)?.draft
                let canCleanUp = staged?.hasSameContent(as: draft) ?? true
                if canCleanUp {
                    let remoteID = staged?.remoteID ?? draft.remoteID ?? draft.id
                    try execute("DELETE FROM gmail_staged_attachments WHERE account_id = ? AND draft_id IN (?, ?);",
                                bindings: [.text(accountID), .text(draft.id), .text(remoteID)])
                    try execute("DELETE FROM gmail_staged_drafts WHERE account_id = ? AND draft_id = ?;",
                                bindings: [.text(accountID), .text(draft.id)])
                }
                try commit()
                return canCleanUp
            } catch { try? rollback(); throw error }
        }
    }

    /// Retries only known-safe failures; an absent retry date requires explicit review.
    func failScheduledSend(accountID: String, draftID: String, attemptID: String, message: String,
                           retryAt: Date?) async throws {
        try lock.withLock {
            try execute("""
            UPDATE gmail_scheduled_sends SET state = ?, last_error = ?, next_attempt_at = ?, attempt_id = NULL
            WHERE account_id = ? AND draft_id = ? AND attempt_id = ? AND state = 'delivering';
            """, bindings: [.text(retryAt == nil ? "needsReview" : "waiting"), .text(message), .optionalDate(retryAt),
                            .text(accountID), .text(draftID), .text(attemptID)])
        }
    }

    /// Interrupted attempts stay held for review after restart; they are never lease-expired into another send.
    func recoverInterruptedScheduledSends(accountID: String, activeOwnerIDs: @Sendable () -> Set<String> = { [] }) async throws {
        let message = String(
            localized: "Sending was interrupted. Look in Sent before you send it again.",
            bundle: .module
        )
        try lock.withLock {
            try begin()
            do {
                // Read live ownership after acquiring the SQLite write lock;
                // another connection cannot insert a claim between this snapshot and recovery.
                let owners = activeOwnerIDs().sorted()
                let ownerClause = owners.isEmpty ? "" : " AND (owner_id IS NULL OR owner_id NOT IN (" + owners.map { _ in "?" }
                    .joined(separator: ",") + "))"
                try execute("""
                UPDATE gmail_scheduled_sends SET state = 'needsReview', last_error = ?, next_attempt_at = NULL
                WHERE account_id = ? AND state = 'delivering'\(ownerClause);
                """, bindings: [.text(message), .text(accountID)] + owners.map { .text($0) })
                try commit()
            } catch { try? rollback(); throw error }
        }
    }

    /// Cancels waiting/reviewed intent while retaining a normal editable draft.
    func cancelScheduledSend(accountID: String, draftID: String) async throws -> Draft {
        try lock.withLock {
            try begin()
            do {
                guard let submitted = try scheduledDraftWithoutLock(accountID: accountID, draftID: draftID) else {
                    throw GmailScheduledSendError.notFound
                }
                var record = try stagedDraftWithoutLock(accountID: accountID, draftID: draftID)
                    ?? GmailStagedDraft(draft: submitted, isUnsynced: true)
                try execute("DELETE FROM gmail_scheduled_sends WHERE account_id = ? AND draft_id = ? AND state <> 'delivering';",
                            bindings: [.text(accountID), .text(draftID)])
                guard sqlite3_changes(database) == 1 else { throw GmailScheduledSendError.inFlight }
                record.draft.scheduledFor = nil
                // While it was scheduled, its Gmail draft may have been removed or changed.
                record.isUnsynced = true
                record.savedAt = Date()
                try setStagedDraftWithoutLock(record, accountID: accountID)
                try commit()
                return record.draft
            } catch { try? rollback(); throw error }
        }
    }

    /// Reschedules frozen content after an explicit user request; active deliveries cannot be changed.
    func rescheduleSend(accountID: String, draftID: String, date: Date, allowReview: Bool = false) async throws {
        guard date.timeIntervalSince1970.isFinite else { throw GmailScheduledSendError.invalidSchedule }
        try lock.withLock {
            try begin()
            do {
                guard var draft = try scheduledDraftWithoutLock(accountID: accountID, draftID: draftID) else {
                    throw GmailScheduledSendError.notFound
                }
                draft.scheduledFor = date
                try execute("""
                UPDATE gmail_scheduled_sends SET draft_json = ?, scheduled_at = ?, state = 'waiting',
                    attempt_id = NULL, attempt_count = 0, next_attempt_at = NULL, last_error = NULL
                WHERE account_id = ? AND draft_id = ? AND (state = 'waiting' OR (? = 1 AND state = 'needsReview'));
                """, bindings: [.blob(sealPayload(JSONEncoder().encode(draft))), .optionalDate(date), .text(accountID),
                                .text(draftID), .optionalInt(allowReview ? 1 : 0)])
                guard sqlite3_changes(database) == 1 else { throw GmailScheduledSendError.inFlight }
                try commit()
            } catch { try? rollback(); throw error }
        }
    }
}

private extension GmailMessage {
    func withoutLabel(_ labelID: String) -> GmailMessage {
        GmailMessage(
            id: id,
            threadID: threadID,
            labelIDs: labelIDs.filter { $0 != labelID },
            snippet: snippet,
            historyID: historyID,
            internalDate: internalDate,
            sizeEstimate: sizeEstimate,
            payload: payload,
            raw: raw
        )
    }
}

private extension SQLiteGmailAccountStore {
    static func attachmentIDs(_ message: GmailMessage) -> [String] {
        message.payload?.cachedAttachmentIDs(messageID: message.id) ?? []
    }
}
