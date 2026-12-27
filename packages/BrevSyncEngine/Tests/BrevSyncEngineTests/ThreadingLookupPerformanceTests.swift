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
@testable import BrevSyncEngine
import Darwin
import Foundation
import SQLite3
import Testing

@Suite("SQLiteSyncStore conversation_links index pinning and threading decode avoidance", .serialized)
struct ThreadingLookupPerformanceTests {
    @Test("conversationCandidates and threadingCandidates use idx_conversation_identifier instead of account scan")
    func queryPlansUseConversationIdentifierIndex() throws {
        try Self.withTempDirectory { dir in
            let url = dir.appendingPathComponent("plan.sqlite")
            _ = try SQLiteSyncStore(databaseURL: url, cipher: .ephemeral())

            let convPlan = try Self.queryPlan(url, SQLiteSyncStore.conversationCandidatesSQL(identifierCount: 5))
            #expect(convPlan.contains { $0.contains("idx_conversation_identifier") && $0.contains("identifier=?") })
            #expect(!convPlan.contains { $0.contains("sqlite_autoindex_conversation_links_1 (account_id=?)") })

            let threadPlan = try Self.queryPlan(
                url,
                SQLiteSyncStore.threadingCandidatesSQL(identifierCount: 5, excludedUIDCount: 3)
            )
            #expect(threadPlan.contains { $0.contains("idx_conversation_identifier") && $0.contains("identifier=?") })
            #expect(!threadPlan.contains { $0.contains("sqlite_autoindex_conversation_links_1 (account_id=?)") })
        }
    }

    @Test("imapThreadingHeaders decodes zero rows for standalone page and only off-page replies when linked")
    func imapThreadingHeadersSkipsRedundantPageDecodes() async throws {
        try await Self.withTempDirectoryAsync { dir in
            let url = dir.appendingPathComponent("decode-count.sqlite")
            let cipher = LocalStoreCipher.ephemeral()
            let store = try SQLiteSyncStore(databaseURL: url, cipher: cipher)
            let engine = BrevSyncEngine(store: store)
            let account = BrevAccount(id: "acct", displayName: "Acct", emailAddress: "acct@example.org")

            let standalonePage: [MessageHeader] = (1 ... 50).map { uid in
                Self.makeHeader(uid: uid, messageID: "<solo-\(uid)@example.org>")
            }
            await engine.storeHeaders(standalonePage, account: account)

            let beforeStandalone = store.threadingDecodedHeaderCount
            let standaloneResult = try await engine.imapThreadingHeaders(
                for: standalonePage,
                folderID: "INBOX",
                account: account
            )
            let standaloneDecodes = store.threadingDecodedHeaderCount - beforeStandalone
            #expect(standaloneDecodes == 0)
            #expect(Set(standaloneResult.map(\.id)) == Set(standalonePage.map(\.id)))

            // Now add 10 off-page parents linked to UIDs 1...10.
            let parents: [MessageHeader] = (101 ... 110).map { uid in
                Self.makeHeader(uid: uid, messageID: "<parent-\(uid - 100)@example.org>")
            }
            let replies: [MessageHeader] = (201 ... 210).map { uid in
                Self.makeHeader(
                    uid: uid,
                    messageID: "<reply-\(uid - 200)@example.org>",
                    inReplyTo: "<parent-\(uid - 200)@example.org>",
                    references: ["<parent-\(uid - 200)@example.org>"]
                )
            }
            await engine.storeHeaders(parents + replies, account: account)

            let beforeLinked = store.threadingDecodedHeaderCount
            let linkedResult = try await engine.imapThreadingHeaders(
                for: replies,
                folderID: "INBOX",
                account: account
            )
            let linkedDecodes = store.threadingDecodedHeaderCount - beforeLinked
            // Only the 10 off-page parents are decrypted/decoded; the 10 input replies are reused.
            #expect(linkedDecodes == 10)
            #expect(Set(linkedResult.map(\.id)) == Set((parents + replies).map(\.id)))
        }
    }

    @Test("alternating benchmark: unpinned scan + re-decode vs pinned index + skip page decode at 10k and 50k rows")
    func alternatingThreadingBenchmark() async throws {
        try await Self.withTempDirectoryAsync { dir in
            for rowCount in [10000, 50000] {
                let url = dir.appendingPathComponent("thread-bench-\(rowCount).sqlite")
                let cipher = LocalStoreCipher.ephemeral()
                let account = BrevAccount(id: "imap:bench@example.org", displayName: "Bench", emailAddress: "bench@example.org")
                let page = try Self.seedConversationFixture(
                    at: url,
                    cipher: cipher,
                    accountID: account.id,
                    rowCount: rowCount,
                    pageSize: 50
                )
                let store = try SQLiteSyncStore(databaseURL: url, cipher: cipher)
                let engine = BrevSyncEngine(store: store)
                let source = MailSourceID(accountID: account.id, mailboxID: account.id)
                let identifiers = Array(Set(page.flatMap {
                    ConversationMembershipResolver.cachedLinkIdentifiers(for: $0) ?? []
                })).sorted()

                let legacyDB = try Self.openReadOnly(at: url)
                defer { sqlite3_close(legacyDB) }

                let expected = try await engine.imapThreadingHeaders(for: page, folderID: "INBOX", account: account)
                let legacyResult = try Self.runLegacyUnpinnedThreadingQuery(
                    on: legacyDB,
                    cipher: cipher,
                    accountID: account.id,
                    folderID: "INBOX",
                    identifiers: identifiers,
                    limit: 10000
                )
                #expect(expected.count == 100)
                #expect(legacyResult.count == expected.count)
                #expect(Set(legacyResult.map(\.id)) == Set(expected.map(\.id)))

                let excludedUIDs = Set(page.map { SQLiteSyncStore.uid(from: $0.id) })

                // Warm once.
                _ = try Self.runLegacyUnpinnedThreadingQuery(
                    on: legacyDB,
                    cipher: cipher,
                    accountID: account.id,
                    folderID: "INBOX",
                    identifiers: identifiers,
                    limit: 10000
                )
                _ = try store.threadingCandidates(
                    identifiers: identifiers,
                    targetFolderID: "INBOX",
                    excludedTargetUIDs: excludedUIDs,
                    source: source,
                    limit: 10000
                )

                let runs = 7
                var legacyUs: [Double] = []
                var optimizedUs: [Double] = []
                var optimizedDecodes = 0
                for run in 0 ..< runs {
                    if run.isMultiple(of: 2) {
                        try legacyUs.append(Self.measureThreadCPUUs {
                            _ = try Self.runLegacyUnpinnedThreadingQuery(
                                on: legacyDB,
                                cipher: cipher,
                                accountID: account.id,
                                folderID: "INBOX",
                                identifiers: identifiers,
                                limit: 10000
                            )
                        })
                        let decBefore = store.threadingDecodedHeaderCount
                        try optimizedUs.append(Self.measureThreadCPUUs {
                            _ = try store.threadingCandidates(
                                identifiers: identifiers,
                                targetFolderID: "INBOX",
                                excludedTargetUIDs: excludedUIDs,
                                source: source,
                                limit: 10000
                            )
                        })
                        optimizedDecodes = store.threadingDecodedHeaderCount - decBefore
                    } else {
                        let decBefore = store.threadingDecodedHeaderCount
                        try optimizedUs.append(Self.measureThreadCPUUs {
                            _ = try store.threadingCandidates(
                                identifiers: identifiers,
                                targetFolderID: "INBOX",
                                excludedTargetUIDs: excludedUIDs,
                                source: source,
                                limit: 10000
                            )
                        })
                        optimizedDecodes = store.threadingDecodedHeaderCount - decBefore
                        try legacyUs.append(Self.measureThreadCPUUs {
                            _ = try Self.runLegacyUnpinnedThreadingQuery(
                                on: legacyDB,
                                cipher: cipher,
                                accountID: account.id,
                                folderID: "INBOX",
                                identifiers: identifiers,
                                limit: 10000
                            )
                        })
                    }
                }
                let legMed = Self.median(legacyUs)
                let optMed = Self.median(optimizedUs)
                print(
                    String(
                        format: "PERF sync.threading rows=%d runs=%d legacy_cpu_us_med=%.1f [%.1f..%.1f] opt_cpu_us_med=%.1f [%.1f..%.1f] speedup=%.2fx legacy_decodes=100 opt_decodes=%d",
                        rowCount,
                        runs,
                        legMed,
                        legacyUs.min() ?? 0,
                        legacyUs.max() ?? 0,
                        optMed,
                        optimizedUs.min() ?? 0,
                        optimizedUs.max() ?? 0,
                        legMed / max(optMed, 0.001),
                        optimizedDecodes
                    )
                )
                #expect(optimizedDecodes == 50)
            }
        }
    }

    // MARK: Helpers

    private static func makeHeader(
        uid: Int,
        messageID: String,
        inReplyTo: String? = nil,
        references: [String]? = nil
    ) -> MessageHeader {
        MessageHeader(
            id: "INBOX:\(uid)",
            threadID: messageID,
            folderID: "INBOX",
            from: Correspondent(email: "sender@example.org"),
            to: [Correspondent(email: "acct@example.org")],
            subject: "Subject \(uid)",
            snippet: "Snippet \(uid)",
            date: Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + uid * 60)),
            messageID: messageID,
            inReplyTo: inReplyTo,
            references: references
        )
    }

    private static func seedConversationFixture(
        at url: URL,
        cipher: LocalStoreCipher,
        accountID: String,
        rowCount: Int,
        pageSize: Int
    ) throws -> [MessageHeader] {
        do {
            let store = try SQLiteSyncStore(databaseURL: url, cipher: cipher)
            try store.ensureAccount(id: accountID)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let templateBlob = try cipher.seal(encoder.encode(Self.makeHeader(uid: 1, messageID: "<t@example.org>")))

        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw SyncStoreError.openFailed("open failed")
        }
        defer { sqlite3_close(db) }
        try Self.execOnDB(db, "BEGIN IMMEDIATE;")

        var headerStmt: OpaquePointer?
        var linkStmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            """
            INSERT INTO message_headers
                (account_id, folder_id, uid, message_id, date_ts, is_dirty, has_attachments, header_json)
            VALUES (?, 'INBOX', ?, ?, ?, 0, 0, ?);
            """,
            -1, &headerStmt, nil
        ) == SQLITE_OK,
            sqlite3_prepare_v2(
                db,
                "INSERT INTO conversation_links (account_id, folder_id, uid, identifier) VALUES (?, 'INBOX', ?, ?);",
                -1, &linkStmt, nil
            ) == SQLITE_OK
        else {
            sqlite3_finalize(headerStmt)
            sqlite3_finalize(linkStmt)
            throw SyncStoreError.prepareFailed("prepare failed")
        }
        defer {
            sqlite3_finalize(headerStmt)
            sqlite3_finalize(linkStmt)
        }

        var firstPage: [MessageHeader] = []
        firstPage.reserveCapacity(pageSize)
        for uid in 1 ... rowCount {
            let ownID = "<m-\(uid)@example.org>"
            let isFirstPage = uid > rowCount - pageSize
            let isLinkedParent = uid <= pageSize
            let parentID = isFirstPage ? "<m-\(uid - rowCount + pageSize)@example.org>" : nil
            let blob: Data
            if isFirstPage || isLinkedParent {
                let header = Self.makeHeader(
                    uid: uid,
                    messageID: ownID,
                    inReplyTo: parentID,
                    references: parentID.map { [$0] }
                )
                if isFirstPage {
                    firstPage.append(header)
                }
                blob = try cipher.seal(encoder.encode(header))
            } else {
                blob = templateBlob
            }

            sqlite3_bind_text(headerStmt, 1, accountID, -1, transient)
            sqlite3_bind_int64(headerStmt, 2, Int64(uid))
            sqlite3_bind_text(headerStmt, 3, "INBOX:\(uid)", -1, transient)
            sqlite3_bind_int64(headerStmt, 4, Int64(1_700_000_000 + uid * 60))
            _ = blob.withUnsafeBytes { raw in
                sqlite3_bind_blob(headerStmt, 5, raw.baseAddress, Int32(blob.count), transient)
            }
            guard sqlite3_step(headerStmt) == SQLITE_DONE else {
                throw SyncStoreError.executeFailed("header insert failed")
            }
            sqlite3_reset(headerStmt)
            sqlite3_clear_bindings(headerStmt)

            let normalizedOwn = ownID.trimmingCharacters(in: CharacterSet(charactersIn: "<>")).lowercased()
            sqlite3_bind_text(linkStmt, 1, accountID, -1, transient)
            sqlite3_bind_int64(linkStmt, 2, Int64(uid))
            sqlite3_bind_text(linkStmt, 3, normalizedOwn, -1, transient)
            guard sqlite3_step(linkStmt) == SQLITE_DONE else {
                throw SyncStoreError.executeFailed("link insert failed")
            }
            sqlite3_reset(linkStmt)
            sqlite3_clear_bindings(linkStmt)

            if let parentID {
                let normalizedParent = parentID.trimmingCharacters(in: CharacterSet(charactersIn: "<>")).lowercased()
                sqlite3_bind_text(linkStmt, 1, accountID, -1, transient)
                sqlite3_bind_int64(linkStmt, 2, Int64(uid))
                sqlite3_bind_text(linkStmt, 3, normalizedParent, -1, transient)
                guard sqlite3_step(linkStmt) == SQLITE_DONE else {
                    throw SyncStoreError.executeFailed("parent link insert failed")
                }
                sqlite3_reset(linkStmt)
                sqlite3_clear_bindings(linkStmt)
            }
        }
        try Self.execOnDB(db, "COMMIT;")
        try Self.execOnDB(db, "PRAGMA wal_checkpoint(TRUNCATE);")
        return firstPage.reversed()
    }

    private static func openReadOnly(at url: URL) throws -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw SyncStoreError.openFailed("legacy open failed")
        }
        return db
    }

    /// Reproduces the pre-change unpinned query (no INDEXED BY, decodes all target rows).
    private static func runLegacyUnpinnedThreadingQuery(
        on db: OpaquePointer?,
        cipher: LocalStoreCipher,
        accountID: String,
        folderID: String,
        identifiers: [String],
        limit: Int
    ) throws -> [MessageHeader] {
        let placeholders = (2 ..< identifiers.count + 2).map { "?\($0)" }.joined(separator: ",")
        let limitIndex = identifiers.count + 2
        let targetFolderIndex = identifiers.count + 3
        let sql = """
        WITH matched AS (
            SELECT DISTINCT c.folder_id, c.uid
            FROM conversation_links c
            WHERE c.account_id = ?1 AND c.identifier IN (\(placeholders))
            ORDER BY c.folder_id, c.uid
            LIMIT ?\(limitIndex)
        )
        SELECT
            m.folder_id,
            m.uid,
            CASE WHEN m.folder_id = ?\(targetFolderIndex) THEN h.header_json ELSE NULL END,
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
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed("legacy prepare failed")
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, accountID, -1, transient)
        for (offset, id) in identifiers.enumerated() {
            sqlite3_bind_text(stmt, Int32(offset + 2), id, -1, transient)
        }
        sqlite3_bind_int64(stmt, Int32(limitIndex), Int64(limit))
        sqlite3_bind_text(stmt, Int32(targetFolderIndex), folderID, -1, transient)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var results: [MessageHeader] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if sqlite3_column_type(stmt, 2) != SQLITE_NULL,
               let bytes = sqlite3_column_blob(stmt, 2) {
                let raw = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 2)))
                let plaintext = try cipher.open(raw)
                try results.append(decoder.decode(MessageHeader.self, from: plaintext))
            }
        }
        return results
    }

    private static func measureThreadCPUUs(_ block: () throws -> Void) throws -> Double {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start)
        try block()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &end)
        return ((Double(end.tv_sec) * 1e9 + Double(end.tv_nsec)) - (Double(start.tv_sec) * 1e9 + Double(start.tv_nsec))) / 1000.0
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    private static func withTempDirectory(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-thread-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private static func withTempDirectoryAsync(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-thread-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir)
    }

    private static func execOnDB(_ db: OpaquePointer?, _ sql: String) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errPtr) == SQLITE_OK else {
            let msg = errPtr.map { String(cString: $0) } ?? "sqlite error"
            sqlite3_free(errPtr)
            throw SyncStoreError.executeFailed(msg)
        }
    }

    private static func queryPlan(_ url: URL, _ sql: String) throws -> [String] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw SyncStoreError.openFailed("open failed")
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "EXPLAIN QUERY PLAN \(sql)", -1, &stmt, nil) == SQLITE_OK else {
            throw SyncStoreError.prepareFailed("prepare plan failed")
        }
        defer { sqlite3_finalize(stmt) }
        var lines: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 3) {
                lines.append(String(cString: ptr))
            }
        }
        return lines
    }
}
