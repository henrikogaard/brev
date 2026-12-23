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

// MARK: - GmailInMemoryFTSIndex

/// Zero-disk in-memory SQLite FTS5 trigram index accelerating cached Gmail header search
/// across 50k–100k+ messages while preserving Layer B on-disk payload encryption.
final class GmailInMemoryFTSIndex: @unchecked Sendable {
    struct HeaderDocument: Sendable {
        let docID: Int64
        let subject: String
        let snippet: String
        let sender: String
        let recipients: String
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let lock = NSLock()
    private var database: OpaquePointer?
    private var insertStatement: OpaquePointer?
    private var deleteStatement: OpaquePointer?

    init?() {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(":memory:", &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return nil
        }
        database = db

        let setupSQL = """
        PRAGMA temp_store = MEMORY;
        PRAGMA journal_mode = MEMORY;
        PRAGMA synchronous = OFF;
        CREATE VIRTUAL TABLE header_fts USING fts5(
            subject,
            snippet,
            sender,
            recipients,
            tokenize = 'trigram case_sensitive 1'
        );
        """
        guard sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            database = nil
            return nil
        }

        var ins: OpaquePointer?
        let insSQL = "INSERT INTO header_fts(rowid, subject, snippet, sender, recipients) VALUES (?, ?, ?, ?, ?);"
        guard sqlite3_prepare_v2(db, insSQL, -1, &ins, nil) == SQLITE_OK else {
            sqlite3_finalize(ins)
            sqlite3_close(db)
            database = nil
            return nil
        }
        insertStatement = ins

        var del: OpaquePointer?
        let delSQL = "DELETE FROM header_fts WHERE rowid = ?;"
        guard sqlite3_prepare_v2(db, delSQL, -1, &del, nil) == SQLITE_OK else {
            sqlite3_finalize(ins)
            sqlite3_finalize(del)
            sqlite3_close(db)
            database = nil
            insertStatement = nil
            return nil
        }
        deleteStatement = del
    }

    deinit {
        sqlite3_finalize(insertStatement)
        sqlite3_finalize(deleteStatement)
        sqlite3_close(database)
    }

    /// Replaces all indexed header documents in a single in-memory SQLite transaction.
    func replaceAllHeaders(_ documents: [HeaderDocument]) {
        lock.withLock {
            guard let db = database, let ins = insertStatement else { return }
            _ = sqlite3_exec(db, "DELETE FROM header_fts; BEGIN;", nil, nil, nil)
            for doc in documents {
                bindAndStepInsert(doc, statement: ins)
            }
            _ = sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        }
    }

    /// Applies incremental removals and upserts in a single in-memory SQLite transaction.
    func applyHeaderDelta(removedDocIDs: [Int64], upsertedDocuments: [HeaderDocument]) {
        guard !removedDocIDs.isEmpty || !upsertedDocuments.isEmpty else { return }
        lock.withLock {
            guard let db = database, let ins = insertStatement, let del = deleteStatement else { return }
            _ = sqlite3_exec(db, "BEGIN;", nil, nil, nil)
            for docID in removedDocIDs {
                bindAndStepDelete(docID, statement: del)
            }
            for doc in upsertedDocuments {
                bindAndStepDelete(doc.docID, statement: del)
                bindAndStepInsert(doc, statement: ins)
            }
            _ = sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        }
    }

    /// Returns true when `normalizedText` has at least 3 Unicode scalars and can use FTS5 trigram matching.
    static func supportsTrigramMatch(forNormalized normalizedText: String) -> Bool {
        ftsPhrase(forNormalized: normalizedText) != nil
    }

    /// Canonicalizes normalized text for SQLite UTF-8 trigram indexing without extra allocations on ASCII.
    static func canonicalFTSText(_ normalized: String) -> String {
        guard !normalized.isEmpty else { return "" }
        if normalized.utf8.allSatisfy({ $0 > 0 && $0 < 128 }) {
            return normalized
        }
        let cleaned = normalized.contains("\0")
            ? normalized.replacingOccurrences(of: "\0", with: "")
            : normalized
        return cleaned.precomposedStringWithCanonicalMapping
    }

    /// Builds an escaped double-quoted FTS5 trigram phrase when `normalized` has at least 3 Unicode scalars.
    static func ftsPhrase(forNormalized normalized: String) -> String? {
        guard !normalized.isEmpty else { return nil }
        let canonical = canonicalFTSText(normalized)
        var scalarCount = 0
        for _ in canonical.unicodeScalars {
            scalarCount += 1
            if scalarCount >= 3 { break }
        }
        guard scalarCount >= 3 else { return nil }
        let escaped = canonical.contains("\"")
            ? canonical.replacingOccurrences(of: "\"", with: "\"\"")
            : canonical
        return "\"\(escaped)\""
    }

    /// Queries `header_fts` for candidate `docID`s matching all FTS5-eligible clauses in `prepared`.
    /// Returns `nil` when no clause in `prepared` is eligible for FTS5 trigram narrowing (or on error).
    func queryHeaderDocIDs(
        for prepared: PreparedSearchQuery,
        includeSenderClause: Bool,
        includeFreeTextClause: Bool = true
    ) -> [Int64]? {
        var clauses: [String] = []
        if let subject = prepared.normalizedSubject,
           let phrase = Self.ftsPhrase(forNormalized: subject) {
            clauses.append("subject : \(phrase)")
        }
        if let to = prepared.normalizedTo,
           let phrase = Self.ftsPhrase(forNormalized: to) {
            clauses.append("recipients : \(phrase)")
        }
        if includeSenderClause,
           let from = prepared.normalizedFrom,
           let phrase = Self.ftsPhrase(forNormalized: from) {
            clauses.append("sender : \(phrase)")
        }
        if includeFreeTextClause,
           !prepared.normalizedText.isEmpty,
           prepared.normalizedFrom != prepared.normalizedText,
           let phrase = Self.ftsPhrase(forNormalized: prepared.normalizedText) {
            clauses.append(phrase)
        }
        guard !clauses.isEmpty else { return nil }
        let matchExpression = clauses.joined(separator: " AND ")

        return lock.withLock {
            guard let db = database else { return nil }
            var stmt: OpaquePointer?
            let sql = "SELECT rowid FROM header_fts WHERE header_fts MATCH ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                sqlite3_finalize(stmt)
                return nil
            }
            defer { sqlite3_finalize(stmt) }
            _ = matchExpression.withCString { ptr in
                sqlite3_bind_text(stmt, 1, ptr, -1, Self.transient)
            }
            var docIDs: [Int64] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_ROW {
                    docIDs.append(sqlite3_column_int64(stmt, 0))
                } else if step == SQLITE_DONE {
                    break
                } else {
                    return nil
                }
            }
            return docIDs
        }
    }

    private func bindAndStepInsert(_ doc: HeaderDocument, statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        sqlite3_bind_int64(statement, 1, doc.docID)
        bindText(Self.canonicalFTSText(doc.subject), to: statement, at: 2)
        bindText(Self.canonicalFTSText(doc.snippet), to: statement, at: 3)
        bindText(Self.canonicalFTSText(doc.sender), to: statement, at: 4)
        bindText(Self.canonicalFTSText(doc.recipients), to: statement, at: 5)
        _ = sqlite3_step(statement)
    }

    private func bindAndStepDelete(_ docID: Int64, statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        sqlite3_bind_int64(statement, 1, docID)
        _ = sqlite3_step(statement)
    }

    private func bindText(_ text: String, to statement: OpaquePointer, at index: Int32) {
        _ = text.withCString { ptr in
            sqlite3_bind_text(statement, index, ptr, -1, Self.transient)
        }
    }
}

// MARK: - GmailInMemoryBodyFTSIndex

/// Zero-disk bounded in-memory SQLite FTS5 trigram index for normalized Gmail message bodies,
/// eliminating linear `O(N)` body scans and 1,000-entry eviction thrashing during local search.
final class GmailInMemoryBodyFTSIndex: @unchecked Sendable {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let lock = NSLock()
    private let maxEntries: Int
    private let maxTotalUTF8Bytes: Int
    private var database: OpaquePointer?
    private var insertStatement: OpaquePointer?
    private var deleteStatement: OpaquePointer?
    private var selectByRowIDStatement: OpaquePointer?

    private var nextDocID: Int64 = 1
    private var docIDByMessageID: [String: Int64] = [:]
    private var messageIDByDocID: [Int64: String] = [:]
    private var utf8BytesByDocID: [Int64: Int] = [:]
    private var orderedDocIDs: [Int64] = []
    private var orderedHeadIndex = 0
    private var totalUTF8Bytes = 0

    init(maxEntries: Int = 10000, maxTotalUTF8Bytes: Int = 64 * 1024 * 1024) {
        self.maxEntries = max(1, maxEntries)
        self.maxTotalUTF8Bytes = max(1024, maxTotalUTF8Bytes)
        openDatabaseIfNeeded()
    }

    deinit {
        closeDatabase()
    }

    var indexedCount: Int {
        lock.withLock { docIDByMessageID.count }
    }

    func clear() {
        lock.withLock {
            docIDByMessageID.removeAll(keepingCapacity: false)
            messageIDByDocID.removeAll(keepingCapacity: false)
            utf8BytesByDocID.removeAll(keepingCapacity: false)
            orderedDocIDs.removeAll(keepingCapacity: false)
            orderedHeadIndex = 0
            totalUTF8Bytes = 0
            if let db = database {
                _ = sqlite3_exec(db, "DELETE FROM body_fts;", nil, nil, nil)
            }
        }
    }

    func upsert(messageID: String, normalizedText: String) {
        upsertBatch([(messageID: messageID, normalizedText: normalizedText)])
    }

    func upsertBatch(_ batch: [(messageID: String, normalizedText: String)]) {
        guard !batch.isEmpty else { return }
        lock.withLock {
            guard let db = database, let ins = insertStatement, let del = deleteStatement else { return }
            _ = sqlite3_exec(db, "BEGIN;", nil, nil, nil)
            for (messageID, normalizedText) in batch {
                if let existingDocID = docIDByMessageID.removeValue(forKey: messageID) {
                    messageIDByDocID.removeValue(forKey: existingDocID)
                    if let oldBytes = utf8BytesByDocID.removeValue(forKey: existingDocID) {
                        totalUTF8Bytes = max(0, totalUTF8Bytes - oldBytes)
                    }
                    stepDelete(existingDocID, statement: del)
                }

                let canonical = GmailInMemoryFTSIndex.canonicalFTSText(normalizedText)
                let byteCount = canonical.utf8.count
                while docIDByMessageID.count >= maxEntries
                    || (totalUTF8Bytes + byteCount > maxTotalUTF8Bytes && !docIDByMessageID.isEmpty) {
                    guard evictOldestLocked(deleteStatement: del) else { break }
                }

                let docID = nextDocID
                nextDocID &+= 1
                docIDByMessageID[messageID] = docID
                messageIDByDocID[docID] = messageID
                utf8BytesByDocID[docID] = byteCount
                orderedDocIDs.append(docID)
                totalUTF8Bytes += byteCount

                sqlite3_reset(ins)
                sqlite3_clear_bindings(ins)
                sqlite3_bind_int64(ins, 1, docID)
                _ = canonical.withCString { ptr in
                    sqlite3_bind_text(ins, 2, ptr, -1, Self.transient)
                }
                _ = sqlite3_step(ins)
            }
            _ = sqlite3_exec(db, "COMMIT;", nil, nil, nil)
            compactQueueIfNeededLocked()
        }
    }

    func remove(messageIDs: Set<String>) {
        guard !messageIDs.isEmpty else { return }
        lock.withLock {
            guard let db = database, let del = deleteStatement else { return }
            _ = sqlite3_exec(db, "BEGIN;", nil, nil, nil)
            for id in messageIDs {
                guard let docID = docIDByMessageID.removeValue(forKey: id) else { continue }
                messageIDByDocID.removeValue(forKey: docID)
                if let oldBytes = utf8BytesByDocID.removeValue(forKey: docID) {
                    totalUTF8Bytes = max(0, totalUTF8Bytes - oldBytes)
                }
                stepDelete(docID, statement: del)
            }
            _ = sqlite3_exec(db, "COMMIT;", nil, nil, nil)
            compactQueueIfNeededLocked()
        }
    }

    /// Evaluates a single cached message if already indexed; returns `nil` when unindexed.
    func matchesIfIndexed(messageID: String, needle: String) -> Bool? {
        lock.withLock {
            guard let docID = docIDByMessageID[messageID],
                  let sel = selectByRowIDStatement else {
                return nil
            }
            guard !needle.isEmpty else { return true }
            sqlite3_reset(sel)
            sqlite3_clear_bindings(sel)
            sqlite3_bind_int64(sel, 1, docID)
            defer { sqlite3_reset(sel) }
            guard sqlite3_step(sel) == SQLITE_ROW,
                  let cStr = sqlite3_column_text(sel, 0) else {
                return false
            }
            let body = String(cString: cStr)
            return SearchTextNormalizer.containsNormalized(body, needle: needle)
        }
    }

    /// Partitions `candidateMessageIDs` into already-indexed bodies vs unindexed IDs,
    /// matching all indexed bodies in one FTS5 trigram query (with exact `containsNormalized` post-check).
    func searchIndexed(
        needle: String,
        candidateMessageIDs: [String]
    ) -> (matchedIDs: Set<String>, unindexedIDs: Set<String>) {
        guard !candidateMessageIDs.isEmpty else { return ([], []) }
        return lock.withLock {
            var candidateDocIDs = Set<Int64>()
            candidateDocIDs.reserveCapacity(candidateMessageIDs.count)
            var unindexedIDs = Set<String>()
            for id in candidateMessageIDs {
                if let docID = docIDByMessageID[id] {
                    candidateDocIDs.insert(docID)
                } else {
                    unindexedIDs.insert(id)
                }
            }
            guard !candidateDocIDs.isEmpty, !needle.isEmpty, let db = database else {
                return ([], unindexedIDs)
            }

            var matchedIDs = Set<String>()
            if let phrase = GmailInMemoryFTSIndex.ftsPhrase(forNormalized: needle) {
                var stmt: OpaquePointer?
                let sql = "SELECT rowid, body FROM body_fts WHERE body_fts MATCH ?;"
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    _ = phrase.withCString { ptr in
                        sqlite3_bind_text(stmt, 1, ptr, -1, Self.transient)
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let docID = sqlite3_column_int64(stmt, 0)
                        guard candidateDocIDs.contains(docID),
                              let messageID = messageIDByDocID[docID],
                              let cStr = sqlite3_column_text(stmt, 1) else {
                            continue
                        }
                        let body = String(cString: cStr)
                        if SearchTextNormalizer.containsNormalized(body, needle: needle) {
                            matchedIDs.insert(messageID)
                        }
                    }
                    return (matchedIDs, unindexedIDs)
                }
                sqlite3_finalize(stmt)
            }

            // Fallback for 1–2 character needles (< 3 Unicode scalars): inspect only candidate docIDs.
            if let sel = selectByRowIDStatement {
                for docID in candidateDocIDs {
                    guard let messageID = messageIDByDocID[docID] else { continue }
                    sqlite3_reset(sel)
                    sqlite3_clear_bindings(sel)
                    sqlite3_bind_int64(sel, 1, docID)
                    if sqlite3_step(sel) == SQLITE_ROW,
                       let cStr = sqlite3_column_text(sel, 0) {
                        let body = String(cString: cStr)
                        if SearchTextNormalizer.containsNormalized(body, needle: needle) {
                            matchedIDs.insert(messageID)
                        }
                    }
                }
                sqlite3_reset(sel)
            }
            return (matchedIDs, unindexedIDs)
        }
    }

    private func evictOldestLocked(deleteStatement: OpaquePointer) -> Bool {
        while orderedHeadIndex < orderedDocIDs.count {
            let candidateDocID = orderedDocIDs[orderedHeadIndex]
            orderedHeadIndex += 1
            guard let messageID = messageIDByDocID.removeValue(forKey: candidateDocID) else {
                continue
            }
            docIDByMessageID.removeValue(forKey: messageID)
            if let bytes = utf8BytesByDocID.removeValue(forKey: candidateDocID) {
                totalUTF8Bytes = max(0, totalUTF8Bytes - bytes)
            }
            stepDelete(candidateDocID, statement: deleteStatement)
            return true
        }
        return false
    }

    private func compactQueueIfNeededLocked() {
        if orderedHeadIndex > 512, orderedHeadIndex * 2 >= orderedDocIDs.count {
            orderedDocIDs.removeFirst(orderedHeadIndex)
            orderedHeadIndex = 0
        } else if docIDByMessageID.isEmpty {
            orderedDocIDs.removeAll(keepingCapacity: false)
            orderedHeadIndex = 0
        }
    }

    private func stepDelete(_ docID: Int64, statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        sqlite3_bind_int64(statement, 1, docID)
        _ = sqlite3_step(statement)
    }

    private func openDatabaseIfNeeded() {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(":memory:", &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return
        }
        let setupSQL = """
        PRAGMA temp_store = MEMORY;
        PRAGMA journal_mode = MEMORY;
        PRAGMA synchronous = OFF;
        CREATE VIRTUAL TABLE body_fts USING fts5(
            body,
            tokenize = 'trigram case_sensitive 1'
        );
        """
        guard sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return
        }
        var ins: OpaquePointer?
        var del: OpaquePointer?
        var sel: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO body_fts(rowid, body) VALUES (?, ?);", -1, &ins, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "DELETE FROM body_fts WHERE rowid = ?;", -1, &del, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT body FROM body_fts WHERE rowid = ? LIMIT 1;", -1, &sel, nil) == SQLITE_OK else {
            sqlite3_finalize(ins)
            sqlite3_finalize(del)
            sqlite3_finalize(sel)
            sqlite3_close(db)
            return
        }
        database = db
        insertStatement = ins
        deleteStatement = del
        selectByRowIDStatement = sel
    }

    private func closeDatabase() {
        sqlite3_finalize(insertStatement)
        sqlite3_finalize(deleteStatement)
        sqlite3_finalize(selectByRowIDStatement)
        sqlite3_close(database)
        insertStatement = nil
        deleteStatement = nil
        selectByRowIDStatement = nil
        database = nil
    }
}
