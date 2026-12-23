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
import SQLite3

/// Zero-disk in-memory SQLite FTS5 trigram index accelerating cached header search
/// across 50k–100k+ messages while keeping zero plaintext on disk.
///
/// Queries whose normalized search predicates contain at least one 3-Unicode-scalar
/// token narrow the candidate set via `fts5(tokenize = 'trigram case_sensitive 1')`
/// before full `PreparedSearchQuery` confirmation; shorter queries return `nil` so
/// callers transparently fall back to exact scanning with 100% recall.
public final class InMemoryHeaderFTSIndex: @unchecked Sendable {
    private struct IndexedRecord {
        let docID: Int64
        let folderID: Folder.ID
        let messageID: MessageHeader.ID
        let subject: String
        let snippet: String
        let sender: String
        let recipients: String
        let labels: String
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let lock = NSLock()
    private let maxHeaders: Int
    private var database: OpaquePointer?
    private var insertStatement: OpaquePointer?
    private var deleteStatement: OpaquePointer?

    private var nextDocID: Int64 = 1
    private var recordsByMessageID: [MessageHeader.ID: IndexedRecord] = [:]
    private var messageIDByDocID: [Int64: MessageHeader.ID] = [:]
    private var messageIDsByFolder: [Folder.ID: Set<MessageHeader.ID>] = [:]
    private var completeFolderIDs: Set<Folder.ID> = []
    private var orderedDocIDs: [Int64] = []
    private var orderedHeadIndex = 0

    /// Creates an in-memory SQLite FTS5 trigram index bounded to `maxHeaders`.
    /// Returns `nil` only when SQLite lacks FTS5 trigram support.
    public init?(maxHeaders: Int = 100_000) {
        self.maxHeaders = max(1, maxHeaders)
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
            labels,
            tokenize = 'trigram case_sensitive 1'
        );
        """
        guard sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            database = nil
            return nil
        }

        var ins: OpaquePointer?
        let insSQL = "INSERT INTO header_fts(rowid, subject, snippet, sender, recipients, labels) VALUES (?, ?, ?, ?, ?, ?);"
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

    /// Number of header documents currently resident in the in-memory FTS5 table.
    public var indexedHeaderCount: Int {
        lock.withLock { recordsByMessageID.count }
    }

    /// Whether `folderID` is completely indexed in memory (no unindexed or evicted rows).
    public func hasIndexedFolder(_ folderID: Folder.ID) -> Bool {
        lock.withLock { completeFolderIDs.contains(folderID) }
    }

    /// Atomically synchronizes `folderID` with `headers`, skipping FTS5 writes for
    /// headers whose searchable text fields did not change (e.g. read/flag updates).
    public func syncFolder(_ folderID: Folder.ID, headers: [MessageHeader]) {
        lock.withLock {
            guard let db = database, let ins = insertStatement, let del = deleteStatement else { return }
            if headers.count > maxHeaders {
                removeFolderLocked(folderID, deleteStatement: del)
                completeFolderIDs.remove(folderID)
                return
            }

            let incomingIDs = Set(headers.map(\.id))
            let existingIDs = messageIDsByFolder[folderID] ?? []
            let removedIDs = existingIDs.subtracting(incomingIDs)

            _ = sqlite3_exec(db, "BEGIN;", nil, nil, nil)
            for removedID in removedIDs {
                removeMessageLocked(removedID, deleteStatement: del)
            }

            var folderMessageIDs = existingIDs.subtracting(removedIDs)
            var didEvictSelf = false
            for header in headers {
                let fields = Self.normalizedFields(for: header)
                if let existing = recordsByMessageID[header.id],
                   existing.folderID == folderID,
                   existing.subject == fields.subject,
                   existing.snippet == fields.snippet,
                   existing.sender == fields.sender,
                   existing.recipients == fields.recipients,
                   existing.labels == fields.labels {
                    folderMessageIDs.insert(header.id)
                    continue
                }

                if recordsByMessageID[header.id] != nil {
                    removeMessageLocked(header.id, deleteStatement: del)
                }

                while recordsByMessageID.count >= maxHeaders {
                    guard let evictedFolder = evictOldestLocked(deleteStatement: del) else { break }
                    if evictedFolder == folderID {
                        didEvictSelf = true
                    }
                }

                let docID = nextDocID
                nextDocID &+= 1
                let record = IndexedRecord(
                    docID: docID,
                    folderID: folderID,
                    messageID: header.id,
                    subject: fields.subject,
                    snippet: fields.snippet,
                    sender: fields.sender,
                    recipients: fields.recipients,
                    labels: fields.labels
                )
                recordsByMessageID[header.id] = record
                messageIDByDocID[docID] = header.id
                folderMessageIDs.insert(header.id)
                orderedDocIDs.append(docID)
                bindAndStepInsert(record, statement: ins)
            }
            _ = sqlite3_exec(db, "COMMIT;", nil, nil, nil)

            messageIDsByFolder[folderID] = folderMessageIDs
            if didEvictSelf {
                completeFolderIDs.remove(folderID)
            } else {
                completeFolderIDs.insert(folderID)
            }
        }
    }

    /// Removes all indexed rows for `folderID`.
    public func clearFolder(_ folderID: Folder.ID) {
        lock.withLock {
            guard let db = database, let del = deleteStatement else { return }
            _ = sqlite3_exec(db, "BEGIN;", nil, nil, nil)
            removeFolderLocked(folderID, deleteStatement: del)
            _ = sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        }
    }

    /// Clears the entire in-memory FTS5 index.
    public func clearAll() {
        lock.withLock {
            recordsByMessageID.removeAll(keepingCapacity: false)
            messageIDByDocID.removeAll(keepingCapacity: false)
            messageIDsByFolder.removeAll(keepingCapacity: false)
            completeFolderIDs.removeAll(keepingCapacity: false)
            orderedDocIDs.removeAll(keepingCapacity: false)
            orderedHeadIndex = 0
            if let db = database {
                _ = sqlite3_exec(db, "DELETE FROM header_fts;", nil, nil, nil)
            }
        }
    }

    /// Returns candidate `MessageHeader.ID`s in `folderID` matching `prepared`,
    /// or `nil` when `folderID` is not completely indexed or `prepared` has no
    /// 3+-scalar trigram-eligible text clause.
    public func candidateIDs(
        for prepared: PreparedSearchQuery,
        inFolder folderID: Folder.ID
    ) -> Set<MessageHeader.ID>? {
        guard let matchExpression = Self.matchExpression(for: prepared) else { return nil }
        return lock.withLock {
            guard completeFolderIDs.contains(folderID),
                  let db = database
            else { return nil }
            guard let folderSet = messageIDsByFolder[folderID], !folderSet.isEmpty else {
                return []
            }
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
            var matched = Set<MessageHeader.ID>()
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_ROW {
                    let docID = sqlite3_column_int64(stmt, 0)
                    if let messageID = messageIDByDocID[docID], folderSet.contains(messageID) {
                        matched.insert(messageID)
                    }
                } else if step == SQLITE_DONE {
                    break
                } else {
                    return nil
                }
            }
            return matched
        }
    }

    // MARK: - Helpers

    private static func matchExpression(for prepared: PreparedSearchQuery) -> String? {
        var clauses: [String] = []
        if let subject = prepared.normalizedSubject,
           let phrase = ftsPhrase(forNormalized: subject) {
            clauses.append("subject : \(phrase)")
        }
        if let to = prepared.normalizedTo,
           let phrase = ftsPhrase(forNormalized: to) {
            clauses.append("recipients : \(phrase)")
        }
        if let from = prepared.normalizedFrom,
           let phrase = ftsPhrase(forNormalized: from) {
            clauses.append("sender : \(phrase)")
        }
        if !prepared.normalizedText.isEmpty,
           let phrase = ftsPhrase(forNormalized: prepared.normalizedText) {
            clauses.append(phrase)
        }
        guard !clauses.isEmpty else { return nil }
        return clauses.joined(separator: " AND ")
    }

    private static func canonicalFTSText(_ normalized: String) -> String {
        guard !normalized.isEmpty else { return "" }
        if normalized.utf8.allSatisfy({ $0 > 0 && $0 < 128 }) {
            return normalized
        }
        let cleaned = normalized.contains("\0")
            ? normalized.replacingOccurrences(of: "\0", with: "")
            : normalized
        return cleaned.precomposedStringWithCanonicalMapping
    }

    private static func ftsPhrase(forNormalized normalized: String) -> String? {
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

    private static func normalizedFields(
        for header: MessageHeader
    ) -> (subject: String, snippet: String, sender: String, recipients: String, labels: String) {
        let subject = canonicalFTSText(SearchTextNormalizer.normalized(header.subject))
        let snippet = canonicalFTSText(SearchTextNormalizer.normalized(header.snippet))
        let senderRaw = if let name = header.from.name, !name.isEmpty {
            "\(name) \(header.from.email)"
        } else {
            header.from.email
        }
        let sender = canonicalFTSText(SearchTextNormalizer.normalized(senderRaw))

        var recipientParts: [String] = []
        recipientParts.reserveCapacity((header.to.count + header.cc.count + header.bcc.count) * 2)
        for correspondent in header.to {
            if let name = correspondent.name, !name.isEmpty { recipientParts.append(name) }
            recipientParts.append(correspondent.email)
        }
        for correspondent in header.cc {
            if let name = correspondent.name, !name.isEmpty { recipientParts.append(name) }
            recipientParts.append(correspondent.email)
        }
        for correspondent in header.bcc {
            if let name = correspondent.name, !name.isEmpty { recipientParts.append(name) }
            recipientParts.append(correspondent.email)
        }
        let recipients = canonicalFTSText(
            SearchTextNormalizer.normalized(recipientParts.joined(separator: " "))
        )
        let labels = canonicalFTSText(
            SearchTextNormalizer.normalized(header.labels.joined(separator: " "))
        )
        return (subject, snippet, sender, recipients, labels)
    }

    private func removeFolderLocked(_ folderID: Folder.ID, deleteStatement: OpaquePointer) {
        completeFolderIDs.remove(folderID)
        guard let ids = messageIDsByFolder.removeValue(forKey: folderID) else { return }
        for id in ids {
            if let existing = recordsByMessageID.removeValue(forKey: id) {
                messageIDByDocID.removeValue(forKey: existing.docID)
                bindAndStepDelete(existing.docID, statement: deleteStatement)
            }
        }
        compactOrderQueueIfNeededLocked()
    }

    private func removeMessageLocked(_ messageID: MessageHeader.ID, deleteStatement: OpaquePointer) {
        guard let existing = recordsByMessageID.removeValue(forKey: messageID) else { return }
        messageIDByDocID.removeValue(forKey: existing.docID)
        messageIDsByFolder[existing.folderID]?.remove(messageID)
        bindAndStepDelete(existing.docID, statement: deleteStatement)
        compactOrderQueueIfNeededLocked()
    }

    private func evictOldestLocked(deleteStatement: OpaquePointer) -> Folder.ID? {
        while orderedHeadIndex < orderedDocIDs.count {
            let candidateDocID = orderedDocIDs[orderedHeadIndex]
            orderedHeadIndex += 1
            guard let messageID = messageIDByDocID.removeValue(forKey: candidateDocID),
                  let record = recordsByMessageID.removeValue(forKey: messageID)
            else { continue }
            messageIDsByFolder[record.folderID]?.remove(messageID)
            completeFolderIDs.remove(record.folderID)
            bindAndStepDelete(candidateDocID, statement: deleteStatement)
            compactOrderQueueIfNeededLocked()
            return record.folderID
        }
        compactOrderQueueIfNeededLocked()
        return nil
    }

    private func compactOrderQueueIfNeededLocked() {
        if orderedHeadIndex > 1024, orderedHeadIndex * 2 >= orderedDocIDs.count {
            orderedDocIDs.removeFirst(orderedHeadIndex)
            orderedHeadIndex = 0
        } else if recordsByMessageID.isEmpty {
            orderedDocIDs.removeAll(keepingCapacity: true)
            orderedHeadIndex = 0
        }
    }

    private func bindAndStepInsert(_ record: IndexedRecord, statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        sqlite3_bind_int64(statement, 1, record.docID)
        bindText(record.subject, to: statement, at: 2)
        bindText(record.snippet, to: statement, at: 3)
        bindText(record.sender, to: statement, at: 4)
        bindText(record.recipients, to: statement, at: 5)
        bindText(record.labels, to: statement, at: 6)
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
