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
@testable import BrevMicrosoftGraph
import Foundation
import SQLite3
import Testing

@Suite("SQLiteMicrosoftGraphAccountStore")
struct SQLiteMicrosoftGraphAccountStoreTests {
    private static func makeTempDatabaseURL() throws -> (directory: URL, url: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-graph-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, directory.appendingPathComponent("microsoft-graph-cache.sqlite"))
    }

    private static func makeHeader(
        id: String,
        folderID: String = "inbox",
        threadID: String = "conv-1",
        fromEmail: String = "alice@contoso.com",
        subject: String = "Hello",
        snippet: String = "Preview text",
        date: Date,
        isRead: Bool = false,
        isFlagged: Bool = false,
        hasAttachments: Bool = false,
        labels: [String] = []
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: threadID,
            folderID: folderID,
            from: Correspondent(name: "Alice", email: fromEmail),
            to: [Correspondent(email: "me@contoso.com")],
            subject: subject,
            snippet: snippet,
            date: date,
            internalDate: date,
            isRead: isRead,
            isFlagged: isFlagged,
            hasAttachments: hasAttachments,
            labels: labels
        )
    }

    @Test("file-backed store enables WAL mode and refuses future schema versions without wiping")
    func walModeAndForwardVersionRefusal() async throws {
        let (directory, url) = try Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
            #expect(try store.currentJournalMode() == "wal")
            try await store.upsertFolders(
                [Folder(id: "inbox", name: "Inbox", role: .inbox)],
                accountID: "microsoft-graph:user@contoso.com",
                mailboxKey: "me"
            )
            try await store.setFolderDeltaLink(
                "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=v1",
                accountID: "microsoft-graph:user@contoso.com",
                mailboxKey: "me"
            )
        }

        // Bump PRAGMA user_version above currentSchemaVersion to simulate a newer Brev build.
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        guard let db else { return }
        #expect(sqlite3_exec(db, "PRAGMA user_version = 99;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        #expect(throws: MicrosoftGraphAccountStoreError.unsupportedFutureSchemaVersion(
            found: 99,
            supported: SQLiteMicrosoftGraphAccountStore.currentSchemaVersion
        )) {
            _ = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
        }

        // Verify the database was NOT wiped: rewinding user_version restores the intact data.
        var dbCheck: OpaquePointer?
        #expect(sqlite3_open(url.path, &dbCheck) == SQLITE_OK)
        guard let dbCheck else { return }
        #expect(
            sqlite3_exec(
                dbCheck,
                "PRAGMA user_version = \(SQLiteMicrosoftGraphAccountStore.currentSchemaVersion);",
                nil,
                nil,
                nil
            ) == SQLITE_OK
        )
        sqlite3_close(dbCheck)

        let reopened = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
        let folders = try await reopened.folders(
            accountID: "microsoft-graph:user@contoso.com",
            mailboxKey: "me"
        )
        #expect(folders.map(\.id) == ["inbox"])
        let delta = try await reopened.folderDeltaLink(
            accountID: "microsoft-graph:user@contoso.com",
            mailboxKey: "me"
        )
        #expect(delta == "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=v1")
    }

    @Test("bounded folder reads and conversation reads use composite indexes without temp B-trees")
    func boundedAndConversationQueriesUseCompositeIndexes() async throws {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let accountID = "microsoft-graph:user@contoso.com"
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        try await store.upsertMessages(
            [
                Self.makeHeader(id: "m1", folderID: "inbox", threadID: "conv-A", date: baseDate.addingTimeInterval(100)),
                Self.makeHeader(id: "m2", folderID: "inbox", threadID: "conv-A", date: baseDate.addingTimeInterval(300)),
                Self.makeHeader(id: "m3", folderID: "inbox", threadID: "conv-B", date: baseDate.addingTimeInterval(200)),
                Self.makeHeader(id: "m4", folderID: "sent", threadID: "conv-A", date: baseDate.addingTimeInterval(250)),
                Self.makeHeader(id: "m5", folderID: "inbox", threadID: "conv-C", date: baseDate.addingTimeInterval(50))
            ],
            accountID: accountID,
            mailboxKey: "me"
        )

        // Verify SQLite query plans use the composite indexes with zero temp B-tree sorting.
        let folderPlan = try store.explainBoundedFolderQueryPlan(includeSince: true).joined(separator: "\n")
        #expect(folderPlan.contains("idx_graph_messages_folder_bounded"))
        #expect(!folderPlan.localizedCaseInsensitiveContains("TEMP B-TREE"))

        let conversationPlan = try store.explainConversationQueryPlan().joined(separator: "\n")
        #expect(conversationPlan.contains("idx_graph_messages_conversation"))
        #expect(!conversationPlan.localizedCaseInsensitiveContains("TEMP B-TREE"))

        // Bounded limit + since query on inbox.
        let topTwo = try await store.boundedMessages(
            accountID: accountID,
            mailboxKey: "me",
            folderID: "inbox",
            since: nil,
            limit: 2
        )
        #expect(topTwo.map(\.id) == ["m2", "m3"])

        let sinceFiltered = try await store.boundedMessages(
            accountID: accountID,
            mailboxKey: "me",
            folderID: "inbox",
            since: baseDate.addingTimeInterval(150),
            limit: 10
        )
        #expect(sinceFiltered.map(\.id) == ["m2", "m3"])

        // Conversation messages span inbox + sent and return oldest-first.
        let conversation = try await store.conversationMessages(
            accountID: accountID,
            mailboxKey: "me",
            conversationID: "conv-A"
        )
        #expect(conversation.map(\.id) == ["m1", "m4", "m2"])
    }

    @Test("delta links, Exchange categories, and shared mailboxes persist across reopen")
    func persistenceAcrossReopen() async throws {
        let (directory, url) = try Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accountID = "microsoft-graph:user@contoso.com"

        do {
            let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
            try await store.setFolderDeltaLink(
                "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=f-1",
                accountID: accountID,
                mailboxKey: "me"
            )
            try await store.setMessageDeltaLink(
                "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$deltatoken=m-1",
                accountID: accountID,
                mailboxKey: "me",
                folderID: "inbox"
            )
            try await store.replaceCategories(
                [
                    MicrosoftGraphOutlookCategory(id: "cat-1", displayName: "Finance", color: "preset4"),
                    MicrosoftGraphOutlookCategory(id: "cat-2", displayName: "Urgent", color: "preset0")
                ],
                accountID: accountID,
                mailboxKey: "me"
            )
            try await store.upsertSharedMailbox(
                MicrosoftGraphSharedMailboxRecord(email: "support@contoso.com", displayName: "Support"),
                accountID: accountID
            )
            try await store.upsertFolders(
                [Folder(id: "shared-inbox", name: "Inbox", role: .inbox)],
                accountID: accountID,
                mailboxKey: "shared:support@contoso.com"
            )
        }

        let reopened = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
        #expect(
            try await reopened.folderDeltaLink(accountID: accountID, mailboxKey: "me")
                == "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=f-1"
        )
        #expect(
            try await reopened.messageDeltaLink(accountID: accountID, mailboxKey: "me", folderID: "inbox")
                == "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?$deltatoken=m-1"
        )
        let categories = try await reopened.categories(accountID: accountID, mailboxKey: "me")
        #expect(categories.map(\.displayName) == ["Finance", "Urgent"])

        let shared = try await reopened.sharedMailboxes(accountID: accountID)
        #expect(shared.count == 1)
        #expect(shared.first?.email == "support@contoso.com")
        #expect(shared.first?.displayName == "Support")

        // Removing a shared mailbox purges only its mailbox rows, leaving primary intact.
        try await reopened.removeSharedMailbox(email: "support@contoso.com", accountID: accountID)
        #expect(try await reopened.sharedMailboxes(accountID: accountID).isEmpty)
        #expect(try await reopened.folders(accountID: accountID, mailboxKey: "shared:support@contoso.com").isEmpty)
        #expect(try await reopened.folderDeltaLink(accountID: accountID, mailboxKey: "me") != nil)
    }

    @Test("offline cacheOnly search evaluates text, sender, flags, attachments, and date predicates")
    func offlineCacheSearch() async throws {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let accountID = "microsoft-graph:user@contoso.com"
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        try await store.upsertMessages(
            [
                Self.makeHeader(
                    id: "match",
                    folderID: "inbox",
                    fromEmail: "billing@vendor.io",
                    subject: "Q4 Invoice ready",
                    snippet: "Please review attached PDF",
                    date: baseDate.addingTimeInterval(200),
                    isRead: false,
                    isFlagged: true,
                    hasAttachments: true
                ),
                Self.makeHeader(
                    id: "other",
                    folderID: "archive",
                    fromEmail: "news@digest.io",
                    subject: "Weekly digest",
                    snippet: "No attachments here",
                    date: baseDate.addingTimeInterval(100),
                    isRead: true,
                    isFlagged: false,
                    hasAttachments: false
                )
            ],
            accountID: accountID,
            mailboxKey: "me"
        )

        let query = SearchQuery(
            text: "invoice",
            folderID: "inbox",
            from: "vendor.io",
            dateRange: baseDate ... baseDate.addingTimeInterval(500),
            hasAttachments: true,
            isUnread: true,
            isFlagged: true,
            execution: .cacheOnly
        )
        let results = try await store.searchCachedMessages(
            accountID: accountID,
            mailboxKey: "me",
            query: query,
            limit: 20
        )
        #expect(results.map(\.id) == ["match"])
    }

    @Test("a chunked search returns exactly what a scan of every header returns, in the same order")
    func chunkedSearchMatchesFullScan() async throws {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let count = SQLiteMicrosoftGraphAccountStore.searchChunkSize * 2 + 100
        // Many headers share a date, also across the end of a chunk.
        let headers = (0 ..< count).map { index in
            Self.makeHeader(
                id: "m\((index * 7919) % count)", folderID: ["inbox", "archive", "sent"][index % 3],
                fromEmail: "sender\(index % 40)@contoso.com", subject: index % 5 == 0 ? "Årsmøte \(index)" : "Note \(index)",
                date: Date(timeIntervalSince1970: 1_700_000_000 + Double(index / 300)),
                isRead: index % 2 == 0, isFlagged: index % 11 == 0, hasAttachments: index % 7 == 0
            )
        }
        try await store.upsertMessages(headers, accountID: "a", mailboxKey: "me")
        try await store.upsertMessages([Self.makeHeader(id: "other", date: .now)], accountID: "a", mailboxKey: "shared:x@y.z")
        let ordered = headers.sorted { ($1.date, $0.id) < ($0.date, $1.id) }
        let day = Date(timeIntervalSince1970: 1_700_000_000) ... Date(timeIntervalSince1970: 1_700_000_002)
        let queries = [
            SearchQuery(), SearchQuery(text: "arsmote"), SearchQuery(text: "no such words"), SearchQuery(text: "å"),
            SearchQuery(text: "note", folderID: "inbox"), SearchQuery(text: "note", folderIDs: ["inbox", "sent"]),
            SearchQuery(from: "sender7@"), SearchQuery(text: "note", dateRange: day, isUnread: true),
            SearchQuery(hasAttachments: true, isFlagged: true), SearchQuery(to: "me@contoso", subject: "ÅRS")
        ]
        for query in queries {
            let all = ordered.filter(query.prepared().matches).map(\.id)
            for limit in [1, 50, 700, Int.max] {
                let found = try await store.searchCachedMessages(accountID: "a", mailboxKey: "me", query: query, limit: limit)
                #expect(found.map(\.id) == Array(all.prefix(limit)))
            }
        }
    }

    @Test("later search chunks are read in date order without sorting the mailbox again")
    func searchUsesDateOrderedIndexes() throws {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        for (folders, index) in [
            (0, "idx_graph_messages_date"),
            (1, "idx_graph_messages_folder_bounded"),
            (4, "idx_graph_messages_date")
        ] {
            let plan = try store.explainSearchQueryPlan(folderCount: folders).joined(separator: "\n")
            #expect(plan.contains(index))
            #expect(!plan.contains("TEMP B-TREE"))
        }
    }

    @Test("a cancelled search stops")
    func cancelledSearchStops() async throws {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        try await store.upsertMessages([Self.makeHeader(id: "m", date: .now)], accountID: "a", mailboxKey: "me")
        let search = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            return try await store.searchCachedMessages(accountID: "a", mailboxKey: "me", query: SearchQuery(), limit: 5)
        }
        search.cancel()
        await #expect(throws: CancellationError.self) { try await search.value }
    }

    @Test("an unreadable header fails a search only when the search gets that far")
    func damagedHeaderBehindTheLimit() async throws {
        let (directory, url) = try Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
        try await store.upsertMessages(
            (0 ..< 100).map { Self.makeHeader(id: "m\($0)", date: Date(timeIntervalSince1970: Double(1000 - $0))) },
            accountID: "a", mailboxKey: "me"
        )
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "UPDATE graph_messages SET header_json = x'00' WHERE message_id = 'm60';", nil, nil, nil) ==
            SQLITE_OK)
        sqlite3_close(db)
        let found = try await store.searchCachedMessages(accountID: "a", mailboxKey: "me", query: SearchQuery(), limit: 60)
        #expect(found.map(\.id) == (0 ..< 60).map { "m\($0)" })
        await #expect(throws: (any Error).self) {
            try await store.searchCachedMessages(accountID: "a", mailboxKey: "me", query: SearchQuery(), limit: 61)
        }
    }

    @Test("a cache from an earlier build gets the date index and keeps its version")
    func dateIndexIsAddedToExistingCache() async throws {
        let (directory, url) = try Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }
        do { _ = try SQLiteMicrosoftGraphAccountStore(databaseURL: url) }
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "DROP INDEX idx_graph_messages_date;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
        #expect(try store.explainSearchQueryPlan(folderCount: 0).joined().contains("idx_graph_messages_date"))
        #expect(SQLiteMicrosoftGraphAccountStore.currentSchemaVersion == 1)
    }

    @Test("cached mail opens while a sync is in the middle of a write")
    func readsDoNotWaitForWrites() async throws {
        let (directory, url) = try Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: url)
        try await store.upsertFolders([Folder(id: "inbox", name: "Inbox", role: .inbox)], accountID: "a", mailboxKey: "me")
        try await store.upsertMessages([Self.makeHeader(id: "m", date: .now)], accountID: "a", mailboxKey: "me")
        try await store.storeBody(MessageBody(messageID: "m", html: "", plainText: "Text"), accountID: "a", mailboxKey: "me")
        try await store.storeRawMessageData(Data("raw".utf8), accountID: "a", mailboxKey: "me", messageID: "m")
        try await store.storeAttachment(Data("file".utf8), accountID: "a", mailboxKey: "me", attachmentID: "f")
        try await store.upsertStagedDraft(
            MicrosoftGraphStagedDraft(draft: Draft(id: "d", to: [], subject: "", htmlBody: "")), accountID: "a", mailboxKey: "me"
        )
        // The store holds its write lock and an open transaction while this closure runs.
        try await store.changeStagedDraft(idOrRemoteID: "d", accountID: "a", mailboxKey: "me") { draft in
            let done = DispatchSemaphore(value: 0)
            _ = Task.detached { () async throws in
                #expect(try await store.folders(accountID: "a", mailboxKey: "me").count == 1)
                #expect(try await store.message(accountID: "a", mailboxKey: "me", messageID: "m")?.id == "m")
                #expect(try await store.messages(accountID: "a", mailboxKey: "me", ids: ["m", "n"]).count == 1)
                #expect(try await store.cachedBody(accountID: "a", mailboxKey: "me", messageID: "m")?.plainText == "Text")
                #expect(try await store
                    .cachedRawMessageData(accountID: "a", mailboxKey: "me", messageID: "m") == Data("raw".utf8))
                #expect(try await store
                    .cachedAttachment(accountID: "a", mailboxKey: "me", attachmentID: "f") == Data("file".utf8))
                done.signal()
            }
            #expect(done.wait(timeout: .now() + 5) == .success)
            return draft
        }
    }

    @Test("removeAccount purges every table for one account while preserving other accounts")
    func perAccountRemovalPurge() async throws {
        let store = try SQLiteMicrosoftGraphAccountStore(inMemory: true)
        let accountA = "microsoft-graph:a@contoso.com"
        let accountB = "microsoft-graph:b@contoso.com"
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        for account in [accountA, accountB] {
            try await store.upsertFolders(
                [Folder(id: "inbox", name: "Inbox", role: .inbox)],
                accountID: account,
                mailboxKey: "me"
            )
            try await store.upsertMessages(
                [Self.makeHeader(id: "m1", date: now)],
                accountID: account,
                mailboxKey: "me"
            )
            try await store.storeBody(
                MessageBody(messageID: "m1", html: "<p>Hi</p>", plainText: "Hi"),
                accountID: account,
                mailboxKey: "me"
            )
            try await store.storeRawMessageData(
                Data("Subject: Hi\r\n\r\nHi".utf8),
                accountID: account,
                mailboxKey: "me",
                messageID: "m1"
            )
            try await store.storeAttachment(
                Data([1, 2, 3]),
                accountID: account,
                mailboxKey: "me",
                attachmentID: "att-1"
            )
            try await store.setFolderDeltaLink(
                "https://graph.microsoft.com/v1.0/me/mailFolders/delta?$deltatoken=d",
                accountID: account,
                mailboxKey: "me"
            )
            try await store.upsertCategory(
                MicrosoftGraphOutlookCategory(id: "c1", displayName: "Work", color: "preset7"),
                accountID: account,
                mailboxKey: "me"
            )
            try await store.upsertSharedMailbox(
                MicrosoftGraphSharedMailboxRecord(email: "shared@contoso.com", displayName: "Shared"),
                accountID: account
            )
        }

        try await store.removeAccount(accountID: accountA)

        // Account A is completely purged across every table.
        #expect(try await store.folders(accountID: accountA, mailboxKey: "me").isEmpty)
        #expect(try await store.message(accountID: accountA, mailboxKey: "me", messageID: "m1") == nil)
        #expect(try await store.cachedBody(accountID: accountA, mailboxKey: "me", messageID: "m1") == nil)
        #expect(try await store.cachedRawMessageData(accountID: accountA, mailboxKey: "me", messageID: "m1") == nil)
        #expect(try await store.cachedAttachment(accountID: accountA, mailboxKey: "me", attachmentID: "att-1") == nil)
        #expect(try await store.folderDeltaLink(accountID: accountA, mailboxKey: "me") == nil)
        #expect(try await store.categories(accountID: accountA, mailboxKey: "me").isEmpty)
        #expect(try await store.sharedMailboxes(accountID: accountA).isEmpty)

        // Account B remains completely untouched.
        #expect(try await store.folders(accountID: accountB, mailboxKey: "me").count == 1)
        #expect(try await store.message(accountID: accountB, mailboxKey: "me", messageID: "m1") != nil)
        #expect(try await store.cachedBody(accountID: accountB, mailboxKey: "me", messageID: "m1") != nil)
        #expect(try await store.cachedRawMessageData(accountID: accountB, mailboxKey: "me", messageID: "m1") != nil)
        #expect(try await store.cachedAttachment(accountID: accountB, mailboxKey: "me", attachmentID: "att-1") == Data([1, 2, 3]))
        #expect(try await store.categories(accountID: accountB, mailboxKey: "me").count == 1)
        #expect(try await store.sharedMailboxes(accountID: accountB).count == 1)
    }
}
