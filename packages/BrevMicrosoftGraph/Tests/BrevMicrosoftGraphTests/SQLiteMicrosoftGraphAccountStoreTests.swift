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
