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
@testable import BrevGmail
import Foundation
import SQLite3
import Testing

@Suite("Gmail account store")
struct GmailAccountStoreTests {
    @Test("conversation index migration preserves mail and scheduled drafts")
    func conversationIndexMigratesVersionThree() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gmail-conversations-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mail.sqlite")
        let draft = Draft(
            id: "unsent",
            to: [Correspondent(email: "recipient@example.org")],
            subject: "Keep draft",
            htmlBody: "Body",
            scheduledFor: .distantFuture
        )
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            try await store.replaceSnapshot(Self.snapshot(
                labels: [GmailLabel(id: "INBOX", name: "Inbox"), GmailLabel(id: "SENT", name: "Sent")],
                messages: [
                    GmailMessage(id: "a", threadID: "thread", labelIDs: ["INBOX"]),
                    GmailMessage(id: "b", threadID: "thread", labelIDs: ["SENT"]),
                    GmailMessage(id: "c", threadID: "other", labelIDs: ["INBOX"])
                ]
            ))
            try await store.enqueueScheduledSend(
                draft,
                rawMIME: Data("From: test@example.org\r\n\r\nBody".utf8),
                accountID: "acct-1"
            )
        }
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        guard let db else { return }
        #expect(sqlite3_exec(db, "DROP INDEX gmail_conversation_idx; PRAGMA user_version=3;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let migrated = try SQLiteGmailAccountStore(databaseURL: url)
        #expect(try await migrated.cachedConversationMessages(
            accountID: "acct-1",
            threadID: "thread",
            afterMessageID: nil,
            limit: 1
        ).map(\.id) == ["a"])
        #expect(try await migrated.cachedConversationMessages(
            accountID: "acct-1",
            threadID: "thread",
            afterMessageID: "a",
            limit: 1
        ).map(\.id) == ["b"])
        #expect(try await migrated.cachedConversationMessages(
            accountID: "absent",
            threadID: "thread",
            afterMessageID: nil,
            limit: 100
        ).isEmpty)
        #expect(try await migrated.scheduledDraft(accountID: "acct-1", draftID: "unsent") == draft)
        try await migrated.apply(GmailStoreDelta(
            accountID: "acct-1",
            upsertedMessages: [GmailMessage(id: "b", threadID: "other", labelIDs: ["SENT"])],
            removedMessageIDs: ["a"]
        ))
        #expect(try await migrated.cachedConversationMessages(
            accountID: "acct-1",
            threadID: "thread",
            afterMessageID: nil,
            limit: 100
        ).isEmpty)
        #expect(try await migrated.cachedConversationMessages(
            accountID: "acct-1",
            threadID: "other",
            afterMessageID: nil,
            limit: 100
        ).map(\.id) == ["b", "c"])
    }

    @Test("SQLite search pages use exclusive stable cursors and isolate accounts")
    func sqliteSearchPagesUseStableCursors() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gmail-search-pages-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store: any GmailAccountStore = try SQLiteGmailAccountStore(databaseURL: directory
            .appendingPathComponent("mail.sqlite"))
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "c"),
            Self.message(id: "a"),
            Self.message(id: "b")
        ]))
        #expect(try await store.cachedSearchPage(accountID: "acct-1", afterMessageID: nil, limit: 2).map(\.id) == ["a", "b"])
        #expect(try await store.cachedSearchPage(accountID: "acct-1", afterMessageID: "b", limit: 2).map(\.id) == ["c"])
        #expect(try await store.cachedSearchPage(accountID: "acct-1", afterMessageID: "c", limit: 2).isEmpty)
        #expect(try await store.cachedSearchPage(accountID: "other", afterMessageID: nil, limit: 2).isEmpty)
    }

    @Test("SQLite pages filter labels and order numeric dates before applying the limit")
    func sqliteLabelPagesAreBounded() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("brev-label-page-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store: any GmailAccountStore = try SQLiteGmailAccountStore(databaseURL: url)
        try await store.replaceSnapshot(Self.snapshot(
            labels: [GmailLabel(id: "INBOX", name: "Inbox"), GmailLabel(id: "SENT", name: "Sent")],
            messages: [
                GmailMessage(id: "old", labelIDs: ["INBOX"], internalDate: "9"),
                GmailMessage(id: "new", labelIDs: ["INBOX"], internalDate: "100"),
                GmailMessage(id: "sent", labelIDs: ["SENT"], internalDate: "1000")
            ]
        ))
        #expect(try await store.messages(accountID: "acct-1", labelID: "INBOX", offset: 0, limit: 1).map(\.id) == ["new"])
        #expect(try await store.messages(accountID: "acct-1", labelID: "INBOX", offset: 1, limit: 1).map(\.id) == ["old"])
        #expect(try await store.messages(accountID: "absent", labelID: "INBOX", offset: 0, limit: 1).isEmpty)
    }

    @Test("materialized-date migration backfills and preserves label page order")
    func internalDateMigrationBackfillsAndOrders() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-internal-date-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            try await store.replaceSnapshot(Self.snapshot(
                labels: [GmailLabel(id: "INBOX", name: "Inbox"), GmailLabel(id: "SENT", name: "Sent")],
                messages: [
                    GmailMessage(id: "old", labelIDs: ["INBOX"], internalDate: "9"),
                    GmailMessage(id: "new", labelIDs: ["INBOX"], internalDate: "100"),
                    GmailMessage(id: "undated", labelIDs: ["INBOX"]),
                    GmailMessage(id: "sent", labelIDs: ["SENT"], internalDate: "1000")
                ]
            ))
        }
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        guard let db else { return }
        // Simulate a pre-v5 database: drop the materialized columns and the
        // index, then rewind user_version so reopening re-runs the migration.
        #expect(sqlite3_exec(
            db,
            "DROP INDEX gmail_messages_received_idx; "
                + "ALTER TABLE gmail_messages DROP COLUMN internal_date; "
                + "ALTER TABLE gmail_messages DROP COLUMN content_hash; "
                + "PRAGMA user_version=4;",
            nil, nil, nil
        ) == SQLITE_OK)
        sqlite3_close(db)

        let migrated = try SQLiteGmailAccountStore(databaseURL: url)
        // Descending received order with NULLs last, identical to the former
        // json_extract sort.
        #expect(try await migrated.messages(accountID: "acct-1", labelID: "INBOX", offset: 0, limit: 10)
            .map(\.id) == ["new", "old", "undated"])
        #expect(try await migrated.messages(accountID: "acct-1", labelID: "INBOX", offset: 1, limit: 1)
            .map(\.id) == ["old"])
        // Upserts keep the materialized columns current.
        try await migrated.apply(GmailStoreDelta(
            accountID: "acct-1",
            upsertedMessages: [GmailMessage(id: "newest", labelIDs: ["INBOX"], internalDate: "200")]
        ))
        #expect(try await migrated.messages(accountID: "acct-1", labelID: "INBOX", offset: 0, limit: 1)
            .map(\.id) == ["newest"])
    }

    @Test("message summaries expose change markers and label order without decoding")
    func sqliteMessageSummariesTrackChanges() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-summaries-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        try await store.replaceSnapshot(Self.snapshot(messages: [
            Self.message(id: "a", labels: ["INBOX", "STARRED"]),
            Self.message(id: "b", labels: [])
        ]))

        let first = try await store.messageSummaries(accountID: "acct-1")
        let byID = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0) })
        #expect(byID["a"]?.labelIDs == ["INBOX", "STARRED"])
        #expect(byID["b"]?.labelIDs == [])
        #expect(byID["a"]?.contentHash != byID["b"]?.contentHash)

        // An identical re-upsert keeps the hash; a label change flips it.
        let original = try #require(byID["a"])
        try await store.apply(GmailStoreDelta(
            accountID: "acct-1",
            upsertedMessages: [Self.message(id: "a", labels: ["INBOX", "STARRED"])]
        ))
        var summaries = try await Dictionary(uniqueKeysWithValues: store
            .messageSummaries(accountID: "acct-1").map { ($0.id, $0) })
        #expect(summaries["a"]?.contentHash == original.contentHash)
        try await store.apply(GmailStoreDelta(
            accountID: "acct-1",
            upsertedMessages: [Self.message(id: "a", labels: ["INBOX"])]
        ))
        summaries = try await Dictionary(uniqueKeysWithValues: store
            .messageSummaries(accountID: "acct-1").map { ($0.id, $0) })
        #expect(summaries["a"]?.contentHash != original.contentHash)
        #expect(summaries["a"]?.labelIDs == ["INBOX"])
        #expect(try await store.messageSummaries(accountID: "other").isEmpty)
    }

    @Test("stores one message once while retaining two label joins")
    func storesManyToManyMessageLabels() async throws {
        let store = InMemoryGmailAccountStore()
        let message = Self.message(id: "message-1", labels: ["INBOX", "STARRED"])
        try await store.replaceSnapshot(Self.snapshot(messages: [message]))

        #expect(try await store.messages(accountID: "acct-1").count == 1)
        #expect(try await store.messageLabelIDs(accountID: "acct-1", messageID: "message-1") == ["INBOX", "STARRED"])
    }

    @Test("renaming a label preserves message joins")
    func renamingLabelPreservesJoins() async throws {
        let store = InMemoryGmailAccountStore()
        let message = Self.message(id: "message-1", labels: ["label-1"])
        try await store.replaceSnapshot(Self.snapshot(
            labels: [GmailLabel(id: "label-1", name: "Projects")],
            messages: [message]
        ))
        try await store.apply(GmailStoreDelta(
            accountID: "acct-1",
            upsertedLabels: [GmailLabel(id: "label-1", name: "Work")],
            historyID: "11"
        ))

        #expect(try await store.labels(accountID: "acct-1").first?.name == "Work")
        #expect(try await store.messageLabelIDs(accountID: "acct-1", messageID: "message-1") == ["label-1"])
    }

    @Test("metadata refresh preserves a richer cached payload and label deletion scrubs joins")
    func metadataRefreshPreservesPayloadAndDeletedLabel() async throws {
        let store = InMemoryGmailAccountStore()
        let rich = GmailMessage(
            id: "message-1",
            threadID: "thread-1",
            labelIDs: ["label-1"],
            payload: GmailMessagePart(mimeType: "text/plain"),
            raw: "raw"
        )
        try await store.replaceSnapshot(Self.snapshot(
            labels: [GmailLabel(id: "label-1", name: "Projects")],
            messages: [rich]
        ))
        try await store.apply(GmailStoreDelta(
            accountID: "acct-1",
            removedLabelIDs: ["label-1"],
            upsertedMessages: [GmailMessage(id: "message-1", labelIDs: [])]
        ))

        let message = try #require(try await store.message(accountID: "acct-1", messageID: "message-1"))
        #expect(message.payload == rich.payload)
        #expect(message.raw == "raw")
        #expect(try await store.messageLabelIDs(accountID: "acct-1", messageID: "message-1").isEmpty)
    }

    @Test("full snapshot replacement removes orphaned content cache")
    func snapshotReplacementPrunesOrphanedCache() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(id: "old")]))
        try await store.storeBody(MessageBody(messageID: "old", plainText: "old"), accountID: "acct-1")
        try await store.storeRawSource("old", accountID: "acct-1", messageID: "old")
        try await store.storeAttachment(Data("old".utf8), accountID: "acct-1", attachmentID: "gmail-attachment:old:part")
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(id: "new")]))

        #expect(try await store.cachedBody(accountID: "acct-1", messageID: "old") == nil)
        #expect(try await store.cachedRawSource(accountID: "acct-1", messageID: "old") == nil)
        #expect(try await store.cachedAttachment(accountID: "acct-1", attachmentID: "gmail-attachment:old:part") == nil)
    }

    @Test("a failed delta rolls back writes and leaves the history cursor unchanged")
    func failedDeltaRollsBack() async throws {
        let store = InMemoryGmailAccountStore()
        try await store.replaceSnapshot(Self.snapshot(
            state: GmailAccountState(accountID: "acct-1", emailAddress: "user@example.com", historyID: "10"),
            messages: [Self.message(id: "existing")]
        ))

        do {
            try await store.apply(GmailStoreDelta(
                accountID: "acct-1",
                upsertedMessages: [Self.message(id: "new"), Self.message(id: "")],
                historyID: "11"
            ))
            Issue.record("Expected invalid message ID")
        } catch let error as GmailAccountStoreError {
            #expect(error == .invalidMessageID)
        }

        #expect(try await store.accountState(accountID: "acct-1")?.historyID == "10")
        #expect(try await store.messages(accountID: "acct-1").map(\.id) == ["existing"])
    }

    @Test("SQLite state and joins survive a store restart")
    func sqliteRestartPersistsState() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-store-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            try await store.replaceSnapshot(Self.snapshot(
                labels: [GmailLabel(id: "label-1", name: "Projects")],
                messages: [Self.message(id: "message-1", labels: ["label-1"])]
            ))
        }

        let reopened = try SQLiteGmailAccountStore(databaseURL: url)
        #expect(try await reopened.accountState(accountID: "acct-1")?.historyID == "10")
        #expect(try await reopened.messages(accountID: "acct-1").map(\.id) == ["message-1"])
        #expect(try await reopened.messageLabelIDs(accountID: "acct-1", messageID: "message-1") == ["label-1"])
    }

    @Test("SQLite keeps accounts isolated even when Gmail IDs are equal")
    func sqliteAccountIsolation() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-store-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try SQLiteGmailAccountStore(databaseURL: url)

        try await store.replaceSnapshot(Self.snapshot(accountID: "acct-1", messages: [Self.message(id: "same")]))
        try await store.replaceSnapshot(Self.snapshot(accountID: "acct-2", messages: [Self.message(id: "same")]))

        #expect(try await store.messages(accountID: "acct-1").map(\.id) == ["same"])
        #expect(try await store.messages(accountID: "acct-2").map(\.id) == ["same"])
        #expect(try await store.accountState(accountID: "acct-3") == nil)
    }

    @Test("SQLite rollback keeps the cursor and prior messages")
    func sqliteDeltaRollback() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-store-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(id: "existing")]))

        do {
            try await store.apply(GmailStoreDelta(
                accountID: "acct-1",
                upsertedMessages: [Self.message(id: "new"), Self.message(id: "")],
                historyID: "11"
            ))
            Issue.record("Expected invalid message ID")
        } catch let error as GmailAccountStoreError {
            #expect(error == .invalidMessageID)
        }

        #expect(try await store.accountState(accountID: "acct-1")?.historyID == "10")
        #expect(try await store.messages(accountID: "acct-1").map(\.id) == ["existing"])
    }

    @Test("an empty SQLite file migrates to the current schema")
    func emptySchemaMigration() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-store-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        FileManager.default.createFile(atPath: url.path, contents: Data())

        let store = try SQLiteGmailAccountStore(databaseURL: url)
        #expect(try await store.accountState(accountID: "acct-1") == nil)
    }

    @Test("SQLite content cache survives a store restart")
    func sqliteContentCacheSurvivesRestart() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-content-cache-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let body = MessageBody(messageID: "message-1", plainText: "Cached body")

        do {
            let store = try SQLiteGmailAccountStore(databaseURL: url)
            try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(id: "message-1")]))
            try await store.storeBody(body, accountID: "acct-1")
            try await store.storeRawSource("Subject: Cached", accountID: "acct-1", messageID: "message-1")
            try await store.storeAttachment(Data("bytes".utf8), accountID: "acct-1", attachmentID: "attachment-1")
        }

        let reopened = try SQLiteGmailAccountStore(databaseURL: url)
        #expect(try await reopened.cachedBody(accountID: "acct-1", messageID: "message-1") == body)
        #expect(try await reopened.cachedRawSource(accountID: "acct-1", messageID: "message-1") == "Subject: Cached")
        #expect(try await reopened.cachedAttachment(accountID: "acct-1", attachmentID: "attachment-1") == Data("bytes".utf8))
    }

    @Test("SQLite removes canonical records and account-scoped cache")
    func sqliteRemovesAccountState() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-remove-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        try await store.replaceSnapshot(Self.snapshot(messages: [Self.message(id: "message-1")]))
        try await store.storeRawSource("Subject: cached", accountID: "acct-1", messageID: "message-1")

        try await store.removeAccount(accountID: "acct-1")

        #expect(try await store.accountState(accountID: "acct-1") == nil)
        #expect(try await store.messages(accountID: "acct-1").isEmpty)
        #expect(try await store.cachedRawSource(accountID: "acct-1", messageID: "message-1") == nil)
    }

    @Test("SQLite metadata refresh preserves content and scrubs deleted labels")
    func sqliteMetadataRefreshPreservesContentAndScrubsLabels() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-label-scrub-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let message = GmailMessage(
            id: "message-1",
            threadID: "thread-1",
            labelIDs: ["label-1"],
            payload: GmailMessagePart(mimeType: "text/plain"),
            raw: "raw"
        )
        try await store.replaceSnapshot(Self.snapshot(
            labels: [GmailLabel(id: "label-1", name: "Projects")],
            messages: [message]
        ))
        try await store.apply(GmailStoreDelta(
            accountID: "acct-1",
            removedLabelIDs: ["label-1"],
            upsertedMessages: [GmailMessage(id: "message-1", labelIDs: [])]
        ))

        let stored = try #require(try await store.message(accountID: "acct-1", messageID: "message-1"))
        #expect(stored.payload == message.payload)
        #expect(stored.raw == "raw")
        #expect(try await store.messageLabelIDs(accountID: "acct-1", messageID: "message-1").isEmpty)
    }

    @Test("SQLiteGmailAccountStore enables WAL journal mode on new and existing databases")
    func sqliteStoreEnablesWALJournalMode() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-wal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mail.sqlite")

        let store = try SQLiteGmailAccountStore(databaseURL: url)
        _ = store

        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "PRAGMA journal_mode;", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        let mode = sqlite3_column_text(statement, 0).map { String(cString: $0).lowercased() }
        #expect(mode == "wal")
    }

    @Test("SQLite bounded label and All Mail queries apply since, limit, Trash/Spam exclusion, and index order")
    func sqliteBoundedLabelAndAllMailQueries() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-bounded-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mail.sqlite")

        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let baseSeconds: Double = 1_800_000_000
        func ms(_ hoursOffset: Int) -> String {
            String(Int64((baseSeconds + Double(hoursOffset * 3600)) * 1000))
        }

        try await store.replaceSnapshot(Self.snapshot(
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox"),
                GmailLabel(id: "SENT", name: "Sent"),
                GmailLabel(id: "TRASH", name: "Trash"),
                GmailLabel(id: "SPAM", name: "Spam")
            ],
            messages: [
                GmailMessage(id: "inbox-1", labelIDs: ["INBOX"], internalDate: ms(1)),
                GmailMessage(id: "inbox-2", labelIDs: ["INBOX"], internalDate: ms(2)),
                GmailMessage(id: "inbox-3", labelIDs: ["INBOX"], internalDate: ms(3)),
                GmailMessage(id: "inbox-4", labelIDs: ["INBOX"], internalDate: ms(4)),
                GmailMessage(id: "archived-5", labelIDs: [], internalDate: ms(5)),
                GmailMessage(id: "sent-6", labelIDs: ["SENT"], internalDate: ms(6)),
                GmailMessage(id: "trash-7", labelIDs: ["INBOX", "TRASH"], internalDate: ms(7)),
                GmailMessage(id: "spam-8", labelIDs: ["SPAM"], internalDate: ms(8)),
                GmailMessage(id: "undated", labelIDs: ["INBOX"])
            ]
        ))

        let cutoff = Date(timeIntervalSince1970: baseSeconds + Double(3 * 3600))
        let boundedInbox = try await store.boundedMessages(
            accountID: "acct-1",
            labelID: "INBOX",
            since: cutoff,
            limit: 2
        )
        // Mail in Trash is listed only there, also when it keeps another label.
        #expect(boundedInbox.map(\.id) == ["inbox-4", "inbox-3"])

        let allRecentInbox = try await store.boundedMessages(
            accountID: "acct-1",
            labelID: "INBOX",
            since: cutoff,
            limit: 10
        )
        #expect(allRecentInbox.map(\.id) == ["inbox-4", "inbox-3"])
        let boundedTrash = try await store.boundedMessages(accountID: "acct-1", labelID: "TRASH", since: cutoff, limit: 10)
        #expect(boundedTrash.map(\.id) == ["trash-7"])

        let topAllMail = try await store.allMailMessages(accountID: "acct-1", since: nil, limit: 3)
        #expect(topAllMail.map(\.id) == ["sent-6", "archived-5", "inbox-4"])

        let recentAllMail = try await store.allMailMessages(accountID: "acct-1", since: cutoff, limit: 10)
        #expect(recentAllMail.map(\.id) == ["sent-6", "archived-5", "inbox-4", "inbox-3"])

        #expect(try await store.boundedMessages(accountID: "acct-1", labelID: "INBOX", since: nil, limit: 0).isEmpty)
        #expect(try await store.allMailMessages(accountID: "acct-1", since: nil, limit: 0).isEmpty)
        #expect(try await store.allMailMessages(accountID: "acct-1", since: nil, limit: -5).isEmpty)
        #expect(try await store.allMailMessages(accountID: "other", since: nil, limit: 10).isEmpty)

        // Confirm SQLite uses gmail_messages_received_idx without temp B-tree sorting.
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var planStmt: OpaquePointer?
        let planSQL = """
        EXPLAIN QUERY PLAN
        SELECT m.message_json FROM gmail_messages AS m
        WHERE m.account_id = 'acct-1' AND m.internal_date >= 1800010800000 AND NOT EXISTS (
            SELECT 1 FROM gmail_message_labels AS l
            WHERE l.account_id = m.account_id
              AND l.message_id = m.message_id
              AND l.label_id IN ('TRASH', 'SPAM')
        )
        ORDER BY m.internal_date DESC, m.message_id
        LIMIT 10;
        """
        #expect(sqlite3_prepare_v2(db, planSQL, -1, &planStmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(planStmt) }
        var planLines: [String] = []
        while sqlite3_step(planStmt) == SQLITE_ROW {
            if let detail = sqlite3_column_text(planStmt, 3) {
                planLines.append(String(cString: detail))
            }
        }
        let joinedPlan = planLines.joined(separator: "\n")
        #expect(joinedPlan.contains("gmail_messages_received_idx"))
        #expect(!joinedPlan.contains("USE TEMP B-TREE FOR ORDER BY"))
    }

    @Test("SQLite snapshot prune and retention cleanup succeed above SQLite's 1000-level expression depth limit")
    func sqlitePruneAndRetentionSucceedAtHighMessageCounts() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-depth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mail.sqlite")

        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let messages = (0 ..< 1200).map { idx in
            GmailMessage(
                id: String(format: "msg-%04d", idx),
                threadID: "thread-\(idx)",
                labelIDs: ["INBOX"],
                internalDate: String(1_800_000_000_000 + idx * 1000),
                payload: GmailMessagePart(
                    mimeType: "text/plain", headers: [GmailMessageHeader(name: "Subject", value: "Subject \(idx)")],
                    body: GmailMessageBody(data: "SGVsbG8")
                )
            )
        }
        try await store.replaceSnapshot(Self.snapshot(
            labels: [GmailLabel(id: "INBOX", name: "Inbox")],
            messages: messages
        ))

        // Store attachments & bodies for messages that will be evicted vs retained.
        try await store.storeBody(MessageBody(messageID: "msg-0001", plainText: "evict body"), accountID: "acct-1")
        try await store.storeBody(MessageBody(messageID: "msg-1199", plainText: "keep body"), accountID: "acct-1")
        try await store.storeAttachment(Data([1, 2, 3]), accountID: "acct-1", attachmentID: "gmail-attachment:msg-0001:p1")
        try await store.storeAttachment(Data([4, 5, 6]), accountID: "acct-1", attachmentID: "gmail-attachment:msg-1199:p1")
        try await store.storeAttachment(Data([7, 8, 9]), accountID: "acct-1", attachmentID: "gmail-attachment:orphan:p1")

        // Replace snapshot with 1,200 messages — previously crashed at ~997 messages with SQLite depth limit.
        try await store.replaceSnapshot(Self.snapshot(
            labels: [GmailLabel(id: "INBOX", name: "Inbox")],
            messages: messages
        ))
        #expect(try await store.cachedAttachment(accountID: "acct-1", attachmentID: "gmail-attachment:orphan:p1") == nil)
        #expect(try await store.cachedAttachment(accountID: "acct-1", attachmentID: "gmail-attachment:msg-0001:p1") == Data([
            1,
            2,
            3
        ]))
        #expect(try await store.cachedAttachment(accountID: "acct-1", attachmentID: "gmail-attachment:msg-1199:p1") == Data([
            4,
            5,
            6
        ]))

        // Verify batched body read APIs.
        let bodyIDs = try await store.cachedBodyMessageIDs(accountID: "acct-1")
        #expect(bodyIDs == Set(["msg-0001", "msg-1199"]))
        let fetchedBodies = try await store.cachedBodies(accountID: "acct-1", messageIDs: ["msg-0001", "msg-1199", "missing"])
        #expect(fetchedBodies["msg-0001"]?.plainText == "evict body")
        #expect(fetchedBodies["msg-1199"]?.plainText == "keep body")
        #expect(fetchedBodies["missing"] == nil)

        // Evict 600 messages via removeCachedContent — previously crashed at 500 messages!
        let evictIDs = Set((0 ..< 600).map { String(format: "msg-%04d", $0) })
        try await store.removeCachedContent(accountID: "acct-1", messageIDs: evictIDs)

        #expect(try await store.cachedBody(accountID: "acct-1", messageID: "msg-0001") == nil)
        #expect(try await store.cachedBody(accountID: "acct-1", messageID: "msg-1199")?.plainText == "keep body")
        #expect(try await store.cachedAttachment(accountID: "acct-1", attachmentID: "gmail-attachment:msg-0001:p1") == nil)
        #expect(try await store.cachedAttachment(accountID: "acct-1", attachmentID: "gmail-attachment:msg-1199:p1") == Data([
            4,
            5,
            6
        ]))
        #expect(try await store.cachedBodyMessageIDs(accountID: "acct-1") == Set(["msg-1199"]))
        let evicted = try await store.message(accountID: "acct-1", messageID: "msg-0001")
        #expect(evicted?.payload?.headers.map(\.value) == ["Subject 1"])
        #expect(evicted?.payload?.body == nil)

        // State-only no-op deltas (e.g. periodic sync with zero changed messages/labels)
        // must not bump mutationVersion and force unnecessary header index rebuilds.
        let versionBeforeNoOp = await store.currentMutationVersion()
        try await store.apply(GmailStoreDelta(
            accountID: "acct-1",
            historyID: "11",
            lastDeltaSyncAt: Date()
        ))
        #expect(await store.currentMutationVersion() == versionBeforeNoOp)
    }

    @Test("SQLite and in-memory stores compute per-label unread and total counts including All Mail")
    func labelCountsComputeUnreadAndTotal() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-label-counts-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let sqliteStore: any GmailAccountStore = try SQLiteGmailAccountStore(databaseURL: url)
        let memoryStore: any GmailAccountStore = InMemoryGmailAccountStore()
        let snapshot = Self.snapshot(
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox"),
                GmailLabel(id: "UNREAD", name: "Unread"),
                GmailLabel(id: "STARRED", name: "Starred"),
                GmailLabel(id: "TRASH", name: "Trash"),
                GmailLabel(id: "SPAM", name: "Spam"),
                GmailLabel(id: "label-work", name: "Work", type: "user")
            ],
            messages: [
                Self.message(id: "m1", labels: ["INBOX", "UNREAD", "STARRED"]),
                Self.message(id: "m2", labels: ["INBOX", "label-work"]),
                Self.message(id: "m3", labels: ["UNREAD", "label-work"]),
                Self.message(id: "m4", labels: ["TRASH", "UNREAD"]),
                Self.message(id: "m5", labels: ["SPAM", "UNREAD"]),
                Self.message(id: "m6", labels: ["TRASH", "UNREAD", "STARRED", "label-work"]),
                Self.message(id: "m7", labels: ["SPAM", "label-work"])
            ]
        )

        for store in [sqliteStore, memoryStore] {
            try await store.replaceSnapshot(snapshot)
            let counts = try await store.labelCounts(accountID: "acct-1")
            #expect(counts["INBOX"] == GmailLabelCount(unread: 1, total: 2))
            #expect(counts["STARRED"] == GmailLabelCount(unread: 1, total: 1))
            #expect(counts["label-work"] == GmailLabelCount(unread: 1, total: 2))
            // Mail in Trash and Spam counts only there, whatever other labels it keeps.
            #expect(counts["TRASH"] == GmailLabelCount(unread: 2, total: 2))
            #expect(counts["SPAM"] == GmailLabelCount(unread: 1, total: 2))
            for (labelID, ids) in ["label-work": ["m2", "m3"], "STARRED": ["m1"], "TRASH": ["m4", "m6"], "SPAM": ["m5", "m7"]] {
                let page = try await store.messages(accountID: "acct-1", labelID: labelID, offset: 0, limit: 10)
                #expect(page.map(\.id) == ids)
                let bounded = try await store.boundedMessages(accountID: "acct-1", labelID: labelID, since: nil, limit: 10)
                #expect(Set(bounded.map(\.id)) == Set(ids))
            }
            let second = try await store.messages(accountID: "acct-1", labelID: "label-work", offset: 1, limit: 1)
            #expect(second.map(\.id) == ["m3"])
            // ALL_MAIL excludes TRASH and SPAM messages.
            #expect(counts["ALL_MAIL"] == GmailLabelCount(unread: 0, total: 3))
            #expect(try await store.labelCounts(accountID: "other").isEmpty)

            // Synthetic ALL_MAIL cached paging returns non-Trash/non-Spam messages in order.
            let allMailPage1 = try await store.messages(accountID: "acct-1", labelID: "ALL_MAIL", offset: 0, limit: 2)
            let allMailPage2 = try await store.messages(accountID: "acct-1", labelID: "ALL_MAIL", offset: 2, limit: 2)
            #expect(Set((allMailPage1 + allMailPage2).map(\.id)) == ["m1", "m2", "m3"])
            #expect(allMailPage1.count == 2)
            #expect(allMailPage2.count == 1)
            #expect(try await store.labelCounts(accountID: "acct-1") == counts)
            try await store.apply(GmailStoreDelta(accountID: "acct-1", removedMessageIDs: ["m1"]))
            #expect(try await store.labelCounts(accountID: "acct-1")["INBOX"] == GmailLabelCount(unread: 0, total: 1))
        }
    }

    @Test("per-label pagination uses covering gmail_message_labels index and migrates v8 rows")
    func labelMessagesQueryUsesCoveringIndexAndMigratesVersionEight() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("gmail-label-idx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mail.sqlite")

        let store = try SQLiteGmailAccountStore(databaseURL: url)
        let plan = try store.explainLabelMessagesQueryPlan()
        #expect(
            plan.contains { $0.contains("gmail_message_labels_received_idx") },
            "Expected covering index on gmail_message_labels, got: \(plan)"
        )

        try await store.replaceSnapshot(Self.snapshot(
            labels: [
                GmailLabel(id: "INBOX", name: "Inbox"),
                GmailLabel(id: "STARRED", name: "Starred")
            ],
            messages: [
                GmailMessage(id: "older", threadID: "t1", labelIDs: ["STARRED"], internalDate: "1000"),
                GmailMessage(id: "newer", threadID: "t2", labelIDs: ["INBOX", "STARRED"], internalDate: "2000"),
                GmailMessage(id: "inbox-only", threadID: "t3", labelIDs: ["INBOX"], internalDate: "3000")
            ]
        ))

        // Simulate a v8 store whose gmail_message_labels rows predate denormalized timestamps.
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(url.path, &rawDB) == SQLITE_OK)
        if let rawDB {
            #expect(sqlite3_exec(
                rawDB,
                "UPDATE gmail_message_labels SET internal_date = NULL, header_date = NULL; PRAGMA user_version = 8;",
                nil,
                nil,
                nil
            ) == SQLITE_OK)
            sqlite3_close(rawDB)
        }

        let reopened = try SQLiteGmailAccountStore(databaseURL: url)
        let starred = try await reopened.messages(accountID: "acct-1", labelID: "STARRED", offset: 0, limit: 10)
        #expect(starred.map(\.id) == ["newer", "older"])
    }

    @Test("in-memory FTS5 index accelerates cached Gmail header and body searches while keeping zero plaintext on disk")
    func inMemoryFTS5SearchMatchesHeadersBodiesDeltasAndPreservesDiskEncryption() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("gmail-fts5.sqlite")
        let cipher = LocalStoreCipher.ephemeral()
        let store = try SQLiteGmailAccountStore(databaseURL: url, cipher: cipher)

        var seeded: [GmailMessage] = []
        seeded.reserveCapacity(1200)
        for index in 0 ..< 1200 {
            seeded.append(GmailMessage(
                id: String(format: "msg-%04d", index),
                threadID: "t-\(index)",
                labelIDs: ["INBOX"],
                snippet: "Routine status update \(index)",
                internalDate: String(1_800_000_000_000 + index * 1000),
                payload: GmailMessagePart(
                    mimeType: "text/plain",
                    headers: [
                        GmailMessageHeader(name: "Subject", value: "Daily digest \(index)"),
                        GmailMessageHeader(name: "From", value: "Sender \(index) <sender\(index)@example.org>"),
                        GmailMessageHeader(name: "To", value: "Team <team@example.org>")
                    ]
                )
            ))
        }
        seeded.append(GmailMessage(
            id: "msg-target-header",
            threadID: "t-target-header",
            labelIDs: ["INBOX"],
            snippet: "Årsrapport og fakturagrunnlag #99412",
            internalDate: "1800005000000",
            payload: GmailMessagePart(
                mimeType: "text/plain",
                headers: [
                    GmailMessageHeader(name: "Subject", value: "ConfidentialQuarterDeckReview"),
                    GmailMessageHeader(name: "From", value: "Astrid Østgård <astrid@nordic-ops.example>"),
                    GmailMessageHeader(name: "To", value: "Finance <billing-ops@example.org>")
                ]
            )
        ))
        seeded.append(GmailMessage(
            id: "msg-target-body",
            threadID: "t-target-body",
            labelIDs: ["INBOX"],
            snippet: "Plain benign preview",
            internalDate: "1800006000000",
            payload: GmailMessagePart(
                mimeType: "text/plain",
                headers: [
                    GmailMessageHeader(name: "Subject", value: "Follow-up notes"),
                    GmailMessageHeader(name: "From", value: "Astrid Østgård <astrid@nordic-ops.example>")
                ]
            )
        ))

        try await store.replaceSnapshot(Self.snapshot(
            accountID: "gmail-api:fts-1",
            labels: [GmailLabel(id: "INBOX", name: "Inbox")],
            messages: seeded
        ))
        try await store.storeBody(
            MessageBody(
                messageID: "msg-target-body",
                html: "<p>ProjectHyperionVaultPhrase inside body only</p>",
                plainText: "ProjectHyperionVaultPhrase inside body only"
            ),
            accountID: "gmail-api:fts-1"
        )

        actor OfflineTransport: GmailAPITransporting {
            func profile() async throws -> GmailProfile {
                GmailProfile(emailAddress: "user@example.com", messagesTotal: 1202, threadsTotal: 1202, historyID: "10")
            }

            func listLabels() async throws -> [GmailLabel] {
                [GmailLabel(id: "INBOX", name: "Inbox")]
            }

            func listMessages(
                labelID _: String?,
                query _: String?,
                pageToken _: String?,
                maxResults _: Int
            ) async throws -> GmailMessagePage {
                throw URLError(.notConnectedToInternet)
            }

            func getMessage(messageID _: String, format _: GmailMessageFormat) async throws -> GmailMessage {
                throw URLError(.notConnectedToInternet)
            }

            func getThread(threadID _: String, metadataHeaders _: [String]) async throws -> GmailThread {
                throw URLError(.notConnectedToInternet)
            }

            func getAttachment(messageID _: String, attachmentID _: String) async throws -> GmailAttachment {
                throw URLError(.notConnectedToInternet)
            }

            func createDraft(rawMIME _: String, threadID _: String?) async throws -> GmailDraft {
                throw URLError(.notConnectedToInternet)
            }

            func updateDraft(id _: String, rawMIME _: String, threadID _: String?) async throws -> GmailDraft {
                throw URLError(.notConnectedToInternet)
            }

            func deleteDraft(id _: String) async throws { throw URLError(.notConnectedToInternet) }
            func sendDraft(id _: String) async throws -> GmailMessage { throw URLError(.notConnectedToInternet) }
            func sendMessage(rawMIME _: String, threadID _: String?) async throws -> GmailMessage {
                throw URLError(.notConnectedToInternet)
            }

            func listSendAs() async throws -> [GmailSendAs] { [] }
        }

        let account = BrevAccount(
            id: "gmail-api:fts-1",
            displayName: "FTS Test",
            emailAddress: "user@example.com"
        )
        let backend = GmailAPIBackend(account: account, transport: OfflineTransport(), store: store)
        try await backend.connect()

        // Mid-word trigram match on header subject + Norwegian transliterated snippet + recipient column.
        let midWordHits: [MessageHeader] = try await backend.search(SearchQuery(text: "QuarterDeck", execution: .cacheOnly))
        #expect(midWordHits.map(\.id) == ["msg-target-header"])

        let norwegianHits: [MessageHeader] = try await backend.search(SearchQuery(text: "arsrapport", execution: .cacheOnly))
        #expect(norwegianHits.map(\.id) == ["msg-target-header"])

        let columnHits: [MessageHeader] = try await backend.search(SearchQuery(
            from: "ostgard",
            to: "billing-ops",
            execution: .cacheOnly
        ))
        #expect(columnHits.map(\.id) == ["msg-target-header"])

        // Body-only match via in-memory body FTS5 (run twice to cover both unindexed load and warm FTS5 hit).
        let bodyFirst: [MessageHeader] = try await backend.search(
            SearchQuery(text: "HyperionVaultPhrase", execution: .cacheOnly)
        )
        #expect(bodyFirst.map(\.id) == ["msg-target-body"])
        let bodySecond: [MessageHeader] = try await backend.search(
            SearchQuery(text: "HyperionVaultPhrase", execution: .cacheOnly)
        )
        #expect(bodySecond.map(\.id) == ["msg-target-body"])

        // Short < 3 scalar query falls back cleanly without losing recall.
        let shortHits: [MessageHeader] = try await backend.search(SearchQuery(text: "99", execution: .cacheOnly))
        #expect(shortHits.contains { $0.id == "msg-target-header" })

        // Verify zero plaintext leaked to the on-disk SQLite database or WAL files.
        for fileURL in [url, URL(fileURLWithPath: url.path + "-wal")]
            where FileManager.default.fileExists(atPath: fileURL.path) {
            let bytes = try Data(contentsOf: fileURL)
            #expect(bytes.range(of: Data("ConfidentialQuarterDeckReview".utf8)) == nil)
            #expect(bytes.range(of: Data("ProjectHyperionVaultPhrase".utf8)) == nil)
        }
    }

    private static func snapshot(
        accountID: String = "acct-1",
        state: GmailAccountState? = nil,
        labels: [GmailLabel] = [
            GmailLabel(id: "INBOX", name: "Inbox"),
            GmailLabel(id: "STARRED", name: "Starred")
        ],
        messages: [GmailMessage] = []
    ) -> GmailAccountSnapshot {
        GmailAccountSnapshot(
            accountID: accountID,
            state: state ?? GmailAccountState(
                accountID: accountID,
                emailAddress: "user@example.com",
                historyID: "10"
            ),
            labels: labels,
            messages: messages
        )
    }

    private static func message(id: String, labels: [String] = []) -> GmailMessage {
        GmailMessage(id: id, threadID: "thread-\(id)", labelIDs: labels)
    }
}
