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
import Foundation
import SQLite3
import Testing

@Suite("IMAP WAL concurrent search and zero-churn delta sync budgets")
struct IMAPSyncAndSearchBudgetTests {
    @Test("unchanged rows in storeIMAPPage skip re-encryption and WAL writes while changed rows update")
    func storeIMAPPageSkipsUnchangedEncryptedRows() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-imap-delta-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sync.sqlite")

        let store = try SQLiteSyncStore(databaseURL: url, cipher: .ephemeral())
        let accountID = "imap:delta@example.org"
        try store.ensureAccount(id: accountID)

        let initialHeaders: [MessageHeader] = (1 ... 80).map { uid in
            MessageHeader(
                id: "INBOX:\(uid)",
                threadID: "<thread-\(uid)@example.org>",
                folderID: "INBOX",
                from: Correspondent(name: "Sender \(uid)", email: "sender\(uid)@example.org"),
                to: [Correspondent(email: "delta@example.org")],
                subject: "Status report #\(uid)",
                snippet: "Payload summary \(uid)",
                date: Date(timeIntervalSince1970: TimeInterval(1_780_000_000 + uid * 60)),
                isRead: false,
                isFlagged: false,
                messageID: "<msg-\(uid)@example.org>"
            )
        }

        try store.storeIMAPPage(
            IMAPHeaderPageWrite(
                folderID: "INBOX",
                pageToken: nil,
                headers: initialHeaders,
                uidValidity: 101,
                highestModSeq: 500,
                nextPageToken: "80"
            ),
            accountID: accountID
        )

        let initialBlobs = try Self.readRawBlobsByUID(at: url, accountID: accountID, folderID: "INBOX")
        #expect(initialBlobs.count == 80)

        // Flip flags on only 2 of the 80 headers; AES-256-GCM uses random nonces,
        // so any re-encrypted row produces a distinct ciphertext blob.
        var refreshedHeaders = initialHeaders
        refreshedHeaders[4] = MessageHeader(
            id: refreshedHeaders[4].id,
            threadID: refreshedHeaders[4].threadID,
            folderID: refreshedHeaders[4].folderID,
            from: refreshedHeaders[4].from,
            to: refreshedHeaders[4].to,
            subject: refreshedHeaders[4].subject,
            snippet: refreshedHeaders[4].snippet,
            date: refreshedHeaders[4].date,
            isRead: true,
            isFlagged: false,
            messageID: refreshedHeaders[4].messageID
        )
        refreshedHeaders[63] = MessageHeader(
            id: refreshedHeaders[63].id,
            threadID: refreshedHeaders[63].threadID,
            folderID: refreshedHeaders[63].folderID,
            from: refreshedHeaders[63].from,
            to: refreshedHeaders[63].to,
            subject: refreshedHeaders[63].subject,
            snippet: refreshedHeaders[63].snippet,
            date: refreshedHeaders[63].date,
            isRead: true,
            isFlagged: true,
            messageID: refreshedHeaders[63].messageID
        )

        try store.storeIMAPPage(
            IMAPHeaderPageWrite(
                folderID: "INBOX",
                pageToken: nil,
                headers: refreshedHeaders,
                uidValidity: 101,
                highestModSeq: 501,
                nextPageToken: "80"
            ),
            accountID: accountID
        )

        let afterBlobs = try Self.readRawBlobsByUID(at: url, accountID: accountID, folderID: "INBOX")
        #expect(afterBlobs.count == 80)

        var rewrittenUIDs: Set<Int> = []
        for (uid, beforeBlob) in initialBlobs where afterBlobs[uid] != beforeBlob {
            rewrittenUIDs.insert(uid)
        }
        #expect(rewrittenUIDs == [5, 64])

        let fetchedChanged = try store.headersByID(["INBOX:5", "INBOX:64", "INBOX:10"], accountID: accountID, folderID: "INBOX")
        #expect(fetchedChanged.map(\.id) == ["INBOX:5", "INBOX:64", "INBOX:10"])
        #expect(fetchedChanged[0].isRead && !fetchedChanged[0].isFlagged)
        #expect(fetchedChanged[1].isRead && fetchedChanged[1].isFlagged)
        #expect(!fetchedChanged[2].isRead && !fetchedChanged[2].isFlagged)
    }

    @Test("WAL search and batched headersByID stay within latency budget across 12k encrypted messages")
    func walSearchAndBatchedLookupLatencyBudget() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-imap-budget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sync.sqlite")

        let account = BrevAccount(id: "imap:perf@example.org", displayName: "Perf", emailAddress: "perf@example.org")
        let engine = try BrevSyncEngine(databaseURL: url, cipher: .ephemeral())

        let totalCount = 12000
        let batchSize = 2000
        for batchStart in stride(from: 0, to: totalCount, by: batchSize) {
            let headers: [MessageHeader] = (batchStart ..< (batchStart + batchSize)).map { idx in
                let uid = idx + 1
                let isNeedle = uid == 17 || uid == 6042 || uid == 11988
                return MessageHeader(
                    id: "INBOX:\(uid)",
                    threadID: "<t-\(uid)@example.org>",
                    folderID: "INBOX",
                    from: Correspondent(
                        name: isNeedle ? "Astrid Lindholm" : "Peer \(uid % 61)",
                        email: isNeedle ? "astrid@nordic.example" : "peer\(uid % 61)@example.org"
                    ),
                    to: [Correspondent(email: "perf@example.org")],
                    subject: isNeedle ? "Hyperion Cutover Verification \(uid)" : "Weekly summary \(uid)",
                    snippet: "Digest line \(uid)",
                    date: Date(timeIntervalSince1970: TimeInterval(1_780_000_000 + uid * 30)),
                    isRead: uid % 3 != 0,
                    messageID: "<m-\(uid)@example.org>"
                )
            }
            try await engine.storeIMAPPage(
                IMAPHeaderPageWrite(
                    folderID: "INBOX",
                    pageToken: batchStart == 0 ? nil : "\(batchStart)",
                    headers: headers,
                    uidValidity: 7,
                    highestModSeq: UInt64(100 + batchStart),
                    nextPageToken: nil
                ),
                account: account
            )
        }
        // Index one body-only match to verify lazy body lookup finds body-only hits.
        await engine.indexBodyText(
            "Contains hyperion runbook appendix token only in body.",
            for: "INBOX:4500",
            account: account
        )

        let clock = ContinuousClock()
        let searchStart = clock.now
        let hits = await engine.search(SearchQuery(text: "hyperion"), account: account, limit: 50)
        let searchElapsed = clock.now - searchStart

        #expect(hits.map(\.id) == ["INBOX:11988", "INBOX:6042", "INBOX:4500", "INBOX:17"])
        #expect(searchElapsed < .milliseconds(500))

        let requestedIDs = (1 ... 200).map { "INBOX:\($0 * 50)" }
        let lookupStart = clock.now
        let lookedUp = try await engine.imapHeaders(ids: requestedIDs, folderID: "INBOX", account: account)
        let lookupElapsed = clock.now - lookupStart

        #expect(lookedUp.map(\.id) == requestedIDs)
        #expect(lookupElapsed < .milliseconds(300))
    }

    @Test("active search cursor on SearchReadSession never pins readDB to a stale pre-write WAL snapshot")
    func activeSearchCursorDoesNotPinSharedReadConnection() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-imap-wal-pin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sync.sqlite")

        let store = try SQLiteSyncStore(databaseURL: url, cipher: .ephemeral())
        let accountID = "imap:wal@example.org"
        try store.ensureAccount(id: accountID)

        let initial = MessageHeader(
            id: "INBOX:1",
            threadID: "t-1",
            folderID: "INBOX",
            from: Correspondent(email: "sender@example.org"),
            subject: "Snapshot Isolation Probe",
            snippet: "Initial unread row",
            date: Date(timeIntervalSince1970: 1_780_000_060),
            isRead: false
        )
        try store.upsertHeaders([initial], accountID: accountID)

        // Hold an active SQLITE_ROW cursor open on a SearchReadSession (simulating a multi-chunk search paused mid-stream).
        let searchSession = SQLiteSyncStore.SearchReadSession(store: store)
        defer { searchSession.close() }
        var activeSearchStmt: OpaquePointer?
        searchSession.withConnection { conn in
            _ = sqlite3_prepare_v2(
                conn,
                "SELECT rowid FROM message_headers WHERE account_id = 'imap:wal@example.org';",
                -1,
                &activeSearchStmt,
                nil
            )
            #expect(sqlite3_step(activeSearchStmt) == SQLITE_ROW)
        }
        defer {
            searchSession.withConnection { _ in
                _ = sqlite3_finalize(activeSearchStmt)
            }
        }

        // Commit a flag mutation on `db` while the search session's statement is still active (`SQLITE_ROW`).
        let updated = MessageHeader(
            id: initial.id,
            threadID: initial.threadID,
            folderID: initial.folderID,
            from: initial.from,
            subject: initial.subject,
            snippet: initial.snippet,
            date: initial.date,
            isRead: true,
            isFlagged: true
        )
        try store.upsertHeaders([updated], accountID: accountID)

        // Shared `readDB` must immediately observe the committed write rather than a pinned pre-write snapshot.
        let reloaded = try store.headersByID(["INBOX:1"], accountID: accountID, folderID: "INBOX")
        #expect(reloaded.first?.isRead == true)
        #expect(reloaded.first?.isFlagged == true)
        let listed = store.headers(accountID: accountID, folderID: "INBOX", limit: 10, offset: 0)
        #expect(listed.first?.isRead == true)
    }

    private static func readRawBlobsByUID(
        at url: URL,
        accountID: String,
        folderID: String
    ) throws -> [Int: Data] {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let sql = "SELECT uid, header_json FROM message_headers WHERE account_id = ? AND folder_id = ?;"
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, accountID, -1, transient)
        sqlite3_bind_text(stmt, 2, folderID, -1, transient)

        var map: [Int: Data] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let uid = Int(sqlite3_column_int64(stmt, 0))
            if let bytes = sqlite3_column_blob(stmt, 1) {
                map[uid] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
            }
        }
        return map
    }
}
