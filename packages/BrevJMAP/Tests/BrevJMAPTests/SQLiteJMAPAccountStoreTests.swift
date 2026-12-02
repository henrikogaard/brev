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
@testable import BrevJMAP
import Foundation
import SQLite3
import Testing

@Suite("SQLiteJMAPAccountStore persistence, indexing, and schema safety")
struct SQLiteJMAPAccountStoreTests {
    private static func makeTempDatabaseURL() -> (directory: URL, databaseURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-jmap-store-\(UUID().uuidString)", isDirectory: true)
        return (directory, directory.appendingPathComponent("jmap-cache.sqlite", isDirectory: false))
    }

    private static func makeHeader(
        id: String,
        threadID: String = "thread-1",
        folderID: String = "mb-inbox",
        subject: String = "Subject",
        senderEmail: String = "alice@example.org",
        date: Date,
        isRead: Bool = false,
        isFlagged: Bool = false,
        hasAttachments: Bool = false,
        flagColor: FlagColor? = nil
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: threadID,
            folderID: folderID,
            from: Correspondent(name: "Alice", email: senderEmail),
            to: [Correspondent(name: "Henrik", email: "henrik@fastmail.com")],
            subject: subject,
            snippet: "Snippet for \(id)",
            date: date,
            internalDate: date,
            isRead: isRead,
            isFlagged: isFlagged,
            hasAttachments: hasAttachments,
            flagColor: flagColor,
            messageID: "<\(id)@example.org>"
        )
    }

    @Test("disk store activates WAL mode and preserves sync state, mailboxes, headers, bodies, and raw sources across reopen")
    func walModeAndColdReopenRoundTrip() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let accountID = "jmap:henrik@fastmail.com"
        let syncDate = Date(timeIntervalSince1970: 1_796_120_000)
        let msgDate = Date(timeIntervalSince1970: 1_796_119_500)

        let expectedState = JMAPAccountSyncState(
            accountID: accountID,
            primaryAccountID: "u123",
            mailboxState: "mb-state-7",
            emailState: "em-state-42",
            identities: [
                JMAPIdentity(
                    id: "id-1",
                    name: "Henrik",
                    email: "henrik@fastmail.com",
                    textSignature: "-- Henrik",
                    htmlSignature: "<p>-- Henrik</p>"
                )
            ],
            capabilities: [
                JMAPCapability.submission: .object([
                    "maxDelayedSend": .int(86400)
                ])
            ],
            lastSuccessfulSyncAt: syncDate
        )
        let expectedMailboxes = [
            JMAPMailbox(id: "mb-inbox", name: "Inbox", role: "inbox", sortOrder: 1, totalEmails: 10, unreadEmails: 2),
            JMAPMailbox(id: "mb-sent", name: "Sent", role: "sent", sortOrder: 2, totalEmails: 5, unreadEmails: 0)
        ]
        let expectedHeader = Self.makeHeader(
            id: "e-1",
            threadID: "t-1",
            folderID: "mb-inbox",
            subject: "Quarterly roadmap",
            date: msgDate,
            isRead: false,
            isFlagged: true,
            hasAttachments: true,
            flagColor: .orange
        )
        let expectedBody = MessageBody(
            messageID: "e-1",
            html: "<p>Roadmap attached</p>",
            plainText: "Roadmap attached",
            attachments: [
                Attachment(
                    id: "part-1",
                    name: "roadmap.pdf",
                    mimeType: "application/pdf",
                    sizeBytes: 4096,
                    resource: "blob-att-1"
                )
            ],
            isBulkPrecedence: true,
            authenticationResults: "mx.fastmail.com; dmarc=pass"
        )
        let expectedRaw = Data("From: alice@example.org\r\nSubject: Quarterly roadmap\r\n\r\nRaw body\r\n".utf8)

        do {
            let store = try SQLiteJMAPAccountStore(databaseURL: dbURL)
            #expect(store.currentJournalMode() == "wal")

            try await store.saveAccountState(expectedState)
            try await store.replaceMailboxes(expectedMailboxes, mailboxState: "mb-state-7", accountID: accountID)
            try await store.replaceFolderHeaders(
                [expectedHeader],
                blobIDsByMessageID: ["e-1": "blob-e-1"],
                accountID: accountID,
                folderID: "mb-inbox"
            )
            try await store.saveBody(expectedBody, accountID: accountID)
            try await store.saveRawSource(expectedRaw, accountID: accountID, messageID: "e-1")
        }

        // Reopen cold from disk and verify full state round-trip.
        let reopened = try SQLiteJMAPAccountStore(databaseURL: dbURL)
        #expect(reopened.currentJournalMode() == "wal")
        #expect(try await reopened.accountState(accountID: accountID) == expectedState)
        #expect(try await reopened.mailboxes(accountID: accountID) == expectedMailboxes)
        #expect(try await reopened
            .headers(accountID: accountID, folderID: "mb-inbox", limit: nil, since: nil) == [expectedHeader])
        #expect(try await reopened.header(accountID: accountID, folderID: "mb-inbox", messageID: "e-1") == expectedHeader)
        #expect(try await reopened.blobID(accountID: accountID, messageID: "e-1") == "blob-e-1")
        #expect(try await reopened.body(accountID: accountID, messageID: "e-1") == expectedBody)
        #expect(try await reopened.rawSource(accountID: accountID, messageID: "e-1") == expectedRaw)
        #expect(try await reopened.cachedMessageCount(accountID: accountID) == 1)
        #expect(try await reopened.cacheSizeBytes(accountID: accountID) > expectedRaw.count)
    }

    @Test("bounded limit and since queries use composite folder index and return newest-first slices")
    func boundedLimitAndSinceIndexedReads() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try SQLiteJMAPAccountStore(databaseURL: dbURL)
        let accountID = "jmap:bounded@example.org"
        let base = Date(timeIntervalSince1970: 1_796_000_000)

        let seeded = (0 ..< 8).map { index in
            Self.makeHeader(
                id: "m-\(index)",
                threadID: "t-\(index % 2)",
                folderID: "mb-inbox",
                subject: "Message \(index)",
                date: base.addingTimeInterval(TimeInterval(index * 600))
            )
        }
        try await store.replaceFolderHeaders(
            seeded,
            blobIDsByMessageID: [:],
            accountID: accountID,
            folderID: "mb-inbox"
        )

        let topThree = try await store.headers(accountID: accountID, folderID: "mb-inbox", limit: 3, since: nil)
        #expect(topThree.map(\.id) == ["m-7", "m-6", "m-5"])

        let cutoff = base.addingTimeInterval(TimeInterval(4 * 600))
        let sinceCutoff = try await store.headers(accountID: accountID, folderID: "mb-inbox", limit: nil, since: cutoff)
        #expect(sinceCutoff.map(\.id) == ["m-7", "m-6", "m-5", "m-4"])

        let boundedSince = try await store.headers(accountID: accountID, folderID: "mb-inbox", limit: 2, since: cutoff)
        #expect(boundedSince.map(\.id) == ["m-7", "m-6"])

        let zeroLimit = try await store.headers(accountID: accountID, folderID: "mb-inbox", limit: 0, since: nil)
        #expect(zeroLimit.isEmpty)

        // Verify SQLite chooses the composite (account_id, folder_id, received_at DESC, message_id ASC) index.
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var planStmt: OpaquePointer?
        let planSQL = """
        EXPLAIN QUERY PLAN
        SELECT header_json FROM jmap_headers
        WHERE account_id = 'jmap:bounded@example.org' AND folder_id = 'mb-inbox' AND received_at >= 1796002400
        ORDER BY received_at DESC, message_id ASC LIMIT 2;
        """
        #expect(sqlite3_prepare_v2(db, planSQL, -1, &planStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(planStmt) }
        var planDetails: [String] = []
        while sqlite3_step(planStmt) == SQLITE_ROW {
            if let text = sqlite3_column_text(planStmt, 3) {
                planDetails.append(String(cString: text))
            }
        }
        #expect(planDetails.contains(where: { $0.contains("jmap_headers_folder_received_idx") }))
    }

    @Test("conversationHeaders and searchCachedHeaders filter accurately and respect account isolation")
    func conversationAndSearchAndAccountIsolation() async throws {
        let store = try SQLiteJMAPAccountStore.inMemory()
        let accountA = "jmap:alice@example.org"
        let accountB = "jmap:bob@example.org"
        let base = Date(timeIntervalSince1970: 1_796_100_000)

        let aInbox = Self.makeHeader(
            id: "a-1",
            threadID: "thr-shared",
            folderID: "mb-inbox",
            subject: "Invoice Q4",
            date: base,
            isRead: false,
            isFlagged: true,
            hasAttachments: true
        )
        let aSent = Self.makeHeader(
            id: "a-2",
            threadID: "thr-shared",
            folderID: "mb-sent",
            subject: "Re: Invoice Q4",
            date: base.addingTimeInterval(120),
            isRead: true
        )
        let bInbox = Self.makeHeader(
            id: "b-1",
            threadID: "thr-shared",
            folderID: "mb-inbox",
            subject: "Invoice Q4",
            date: base.addingTimeInterval(60),
            isRead: false,
            isFlagged: true,
            hasAttachments: true
        )

        try await store.saveAccountState(JMAPAccountSyncState(accountID: accountA, emailState: "ea-1"))
        try await store.saveAccountState(JMAPAccountSyncState(accountID: accountB, emailState: "eb-1"))
        try await store.replaceMailboxes([JMAPMailbox(id: "mb-inbox", name: "Inbox", role: "inbox")], accountID: accountA)
        try await store.replaceMailboxes([JMAPMailbox(id: "mb-inbox", name: "Inbox", role: "inbox")], accountID: accountB)
        try await store.upsertHeaders([aInbox, aSent], blobIDsByMessageID: [:], accountID: accountA)
        try await store.upsertHeaders([bInbox], blobIDsByMessageID: [:], accountID: accountB)
        try await store.saveBody(MessageBody(messageID: "a-1", plainText: "A body"), accountID: accountA)
        try await store.saveBody(MessageBody(messageID: "b-1", plainText: "B body"), accountID: accountB)
        try await store.saveRawSource(Data("A raw".utf8), accountID: accountA, messageID: "a-1")
        try await store.saveRawSource(Data("B raw".utf8), accountID: accountB, messageID: "b-1")

        let aThread = try await store.conversationHeaders(accountID: accountA, threadID: "thr-shared")
        #expect(aThread.map(\.id) == ["a-1", "a-2"])

        let searchQuery = SearchQuery(
            text: "invoice",
            hasAttachments: true,
            isUnread: true,
            isFlagged: true,
            execution: .cacheOnly
        )
        let aMatches = try await store.searchCachedHeaders(accountID: accountA, query: searchQuery)
        #expect(aMatches.map(\.id) == ["a-1"])

        // Purge account A and confirm zero collateral impact on account B.
        try await store.removeAccount(accountID: accountA)
        #expect(try await store.accountState(accountID: accountA) == nil)
        #expect(try await store.mailboxes(accountID: accountA).isEmpty)
        #expect(try await store.headers(accountID: accountA, folderID: "mb-inbox").isEmpty)
        #expect(try await store.conversationHeaders(accountID: accountA, threadID: "thr-shared").isEmpty)
        #expect(try await store.body(accountID: accountA, messageID: "a-1") == nil)
        #expect(try await store.rawSource(accountID: accountA, messageID: "a-1") == nil)
        #expect(try await store.cachedMessageCount(accountID: accountA) == 0)

        #expect(try await store.accountState(accountID: accountB)?.emailState == "eb-1")
        #expect(try await store.mailboxes(accountID: accountB).map(\.id) == ["mb-inbox"])
        #expect(try await store.headers(accountID: accountB, folderID: "mb-inbox").map(\.id) == ["b-1"])
        #expect(try await store.body(accountID: accountB, messageID: "b-1")?.plainText == "B body")
        #expect(try await store.rawSource(accountID: accountB, messageID: "b-1") == Data("B raw".utf8))
    }

    @Test("future PRAGMA user_version is refused cleanly without wiping existing data")
    func refusesUnknownFutureSchemaVersionWithoutWiping() throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        do {
            var db: OpaquePointer?
            #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
            defer { sqlite3_close(db) }
            #expect(sqlite3_exec(db, "CREATE TABLE future_sentinel (val TEXT NOT NULL);", nil, nil, nil) == SQLITE_OK)
            #expect(sqlite3_exec(db, "INSERT INTO future_sentinel (val) VALUES ('keep-intact');", nil, nil, nil) == SQLITE_OK)
            #expect(sqlite3_exec(db, "PRAGMA user_version = 99;", nil, nil, nil) == SQLITE_OK)
        }

        #expect(
            throws: JMAPAccountStoreError.unknownSchemaVersion(
                found: 99,
                supported: SQLiteJMAPAccountStore.currentSchemaVersion
            )
        ) {
            _ = try SQLiteJMAPAccountStore(databaseURL: dbURL)
        }

        // Verify the sentinel table, row, and schema version were left completely untouched.
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }

        var versionStmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &versionStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(versionStmt) }
        #expect(sqlite3_step(versionStmt) == SQLITE_ROW)
        #expect(sqlite3_column_int64(versionStmt, 0) == 99)

        var sentinelStmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "SELECT val FROM future_sentinel;", -1, &sentinelStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(sentinelStmt) }
        #expect(sqlite3_step(sentinelStmt) == SQLITE_ROW)
        let preserved = sqlite3_column_text(sentinelStmt, 0).map { String(cString: $0) }
        #expect(preserved == "keep-intact")
    }
}
