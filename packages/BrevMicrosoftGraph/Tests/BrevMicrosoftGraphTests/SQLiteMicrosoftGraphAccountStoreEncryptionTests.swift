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

@Suite("SQLiteMicrosoftGraphAccountStore Layer B encryption")
struct SQLiteMicrosoftGraphAccountStoreEncryptionTests {
    @Test("encrypts all persisted Graph payloads with BRV1 and leaves zero plaintext in the sqlite file")
    func persistedPayloadsAreEncryptedOnDisk() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cipher = LocalStoreCipher.ephemeral()
        let accountID = "msgraph:enc@contoso.com"
        let mailboxKey = "primary"
        let baseDate = Date(timeIntervalSince1970: 1_796_300_000)

        let secretSubject = "ConfidentialGraphSubjectToken"
        let secretSnippet = "ConfidentialGraphSnippetToken"
        let secretSenderName = "ConfidentialGraphSenderName"
        let secretBodyText = "ConfidentialGraphBodyPlainToken"
        let secretBodyHTML = "ConfidentialGraphBodyHTMLToken"
        let secretRawMIME = "ConfidentialGraphRawSourceToken"
        let secretAttachmentText = "ConfidentialGraphAttachmentBytes"
        let secretDraftSubject = "ConfidentialGraphDraftSubject"
        let secretDraftBody = "ConfidentialGraphDraftBodyToken"
        let secretStagedFilename = "ConfidentialGraphPlan.pdf"
        let secretStagedAttachmentBytes = "ConfidentialGraphStagedBytes"

        do {
            let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: dbURL, cipher: cipher)
            try await store.replaceFolders(
                [Folder(id: "inbox", name: "Inbox", role: .inbox, unreadCount: 1, totalCount: 1)],
                accountID: accountID,
                mailboxKey: mailboxKey
            )

            let header = MessageHeader(
                id: "m-enc-1",
                threadID: "conv-enc-1",
                folderID: "inbox",
                from: Correspondent(name: secretSenderName, email: "sender@contoso.com"),
                to: [Correspondent(name: "Recipient", email: "enc@contoso.com")],
                subject: secretSubject,
                snippet: secretSnippet,
                date: baseDate,
                internalDate: baseDate,
                isRead: false,
                isFlagged: true,
                hasAttachments: true,
                messageID: "<m-enc-1@contoso.com>"
            )
            try await store.upsertMessages([header], accountID: accountID, mailboxKey: mailboxKey)
            try await store.storeBody(
                MessageBody(
                    messageID: "m-enc-1",
                    html: "<p>\(secretBodyHTML)</p>",
                    plainText: secretBodyText,
                    attachments: [
                        Attachment(
                            id: "att-1",
                            name: "report.pdf",
                            mimeType: "application/pdf",
                            sizeBytes: secretAttachmentText.utf8.count
                        )
                    ]
                ),
                accountID: accountID,
                mailboxKey: mailboxKey
            )
            try await store.storeRawMessageData(
                Data("From: sender@contoso.com\r\nSubject: \(secretSubject)\r\n\r\n\(secretRawMIME)\r\n".utf8),
                accountID: accountID,
                mailboxKey: mailboxKey,
                messageID: "m-enc-1"
            )
            try await store.storeAttachment(
                Data(secretAttachmentText.utf8),
                accountID: accountID,
                mailboxKey: mailboxKey,
                attachmentID: "att-1"
            )
            try await store.upsertStagedDraft(
                Draft(
                    id: "draft-local-1",
                    remoteID: "draft-remote-1",
                    to: [Correspondent(name: "Alice", email: "alice@contoso.com")],
                    subject: secretDraftSubject,
                    htmlBody: "<p>\(secretDraftBody)</p>",
                    attachmentIDs: ["staged-att-1"]
                ),
                remoteID: "draft-remote-1",
                accountID: accountID,
                mailboxKey: mailboxKey
            )
            try await store.upsertStagedAttachment(
                MicrosoftGraphStagedAttachment(
                    id: "staged-att-1",
                    draftID: "draft-local-1",
                    remoteAttachmentID: "remote-att-1",
                    filename: secretStagedFilename,
                    mimeType: "application/pdf",
                    data: Data(secretStagedAttachmentBytes.utf8),
                    isInline: false,
                    contentID: nil
                ),
                accountID: accountID,
                mailboxKey: mailboxKey
            )
        }

        try Self.checkpointWAL(at: dbURL)

        // Direct SQL inspection: every payload column is encrypted with BRV1 / BRV1:.
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT header_json FROM graph_messages WHERE message_id = 'm-enc-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT body_json FROM graph_bodies WHERE message_id = 'm-enc-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT raw_data FROM graph_raw_sources WHERE message_id = 'm-enc-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT data FROM graph_attachments WHERE attachment_id = 'att-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT draft_json FROM graph_staged_drafts WHERE remote_id = 'draft-remote-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT data FROM graph_staged_attachments WHERE attachment_id = 'staged-att-1';"
        )))
        #expect(try LocalStoreCipher.isEncryptedString(Self.readText(
            dbURL,
            "SELECT filename FROM graph_staged_attachments WHERE attachment_id = 'staged-att-1';"
        )))

        // Raw on-disk file contains zero plaintext markers across all persisted payloads.
        let diskBytes = try Data(contentsOf: dbURL)
        for secret in [
            secretSubject,
            secretSnippet,
            secretSenderName,
            secretBodyText,
            secretBodyHTML,
            secretRawMIME,
            secretAttachmentText,
            secretDraftSubject,
            secretDraftBody,
            secretStagedFilename,
            secretStagedAttachmentBytes
        ] {
            #expect(diskBytes.range(of: Data(secret.utf8)) == nil)
        }

        // Reopening with the same cipher round-trips every record cleanly, including bounded reads & search.
        let reopened = try SQLiteMicrosoftGraphAccountStore(databaseURL: dbURL, cipher: cipher)
        let bounded = try await reopened.boundedMessages(
            accountID: accountID,
            mailboxKey: mailboxKey,
            folderID: "inbox",
            since: nil,
            limit: 10
        )
        #expect(bounded.count == 1)
        #expect(bounded.first?.subject == secretSubject)

        let searchHits = try await reopened.searchCachedMessages(
            accountID: accountID,
            mailboxKey: mailboxKey,
            query: SearchQuery(text: secretSnippet),
            limit: 10
        )
        #expect(searchHits.map(\.id) == ["m-enc-1"])

        let attachmentMessages = try await reopened.cachedAttachmentMessages(
            accountID: accountID,
            mailboxKey: mailboxKey,
            folderIDs: ["inbox"]
        )
        #expect(attachmentMessages.count == 1)
        #expect(attachmentMessages.first?.body.plainText == secretBodyText)

        #expect(try await reopened.cachedBody(
            accountID: accountID,
            mailboxKey: mailboxKey,
            messageID: "m-enc-1"
        )?.html == "<p>\(secretBodyHTML)</p>")
        #expect(try await reopened.cachedRawMessageData(
            accountID: accountID,
            mailboxKey: mailboxKey,
            messageID: "m-enc-1"
        ).flatMap { String(data: $0, encoding: .utf8) }?.contains(secretRawMIME) == true)
        #expect(try await reopened.cachedAttachment(
            accountID: accountID,
            mailboxKey: mailboxKey,
            attachmentID: "att-1"
        ) == Data(secretAttachmentText.utf8))
        #expect(try await reopened.stagedDraft(
            idOrRemoteID: "draft-remote-1",
            accountID: accountID,
            mailboxKey: mailboxKey
        )?.subject == secretDraftSubject)
        let restoredStaged = try await reopened.stagedAttachment(
            id: "staged-att-1",
            accountID: accountID,
            mailboxKey: mailboxKey
        )
        #expect(restoredStaged?.filename == secretStagedFilename)
        #expect(restoredStaged?.data == Data(secretStagedAttachmentBytes.utf8))
    }

    @Test("reads pre-upgrade legacy plaintext Graph rows transparently and re-encrypts on write")
    func legacyPlaintextReadsAndReencrypts() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cipher = LocalStoreCipher.ephemeral()
        let accountID = "msgraph:legacy@contoso.com"
        let mailboxKey = "primary"
        let baseDate = Date(timeIntervalSince1970: 1_796_300_500)

        // Initialize schema, then write raw unencrypted legacy rows directly via SQLite.
        _ = try SQLiteMicrosoftGraphAccountStore(databaseURL: dbURL, cipher: cipher)
        let legacyHeader = MessageHeader(
            id: "m-legacy-1",
            threadID: "conv-legacy-1",
            folderID: "inbox",
            from: Correspondent(name: "Legacy", email: "legacy@contoso.com"),
            to: [Correspondent(name: "User", email: "user@contoso.com")],
            subject: "Legacy Graph Plaintext",
            snippet: "Before Layer B",
            date: baseDate
        )
        let legacyBody = MessageBody(messageID: "m-legacy-1", html: nil, plainText: "Legacy Graph body")
        let legacyRaw = Data("Raw legacy Graph MIME".utf8)
        let legacyHeaderJSON = try JSONEncoder().encode(legacyHeader)
        let legacyBodyJSON = try JSONEncoder().encode(legacyBody)

        try Self.withSQLite(at: dbURL) { db in
            try Self.exec(db, "INSERT INTO graph_accounts (account_id, created_at) VALUES ('\(accountID)', 1);")
            try Self.insertBlob(
                db,
                sql: """
                INSERT INTO graph_messages (
                    account_id, mailbox_key, message_id, folder_id, conversation_id,
                    received_at, is_read, is_flagged, has_attachments, header_json
                ) VALUES ('\(accountID)', '\(mailboxKey)', 'm-legacy-1', 'inbox', 'conv-legacy-1', 100, 0, 0, 0, ?);
                """,
                blob: legacyHeaderJSON
            )
            try Self.insertBlob(
                db,
                sql: "INSERT INTO graph_bodies (account_id, mailbox_key, message_id, body_json) VALUES ('\(accountID)', '\(mailboxKey)', 'm-legacy-1', ?);",
                blob: legacyBodyJSON
            )
            try Self.insertBlob(
                db,
                sql: "INSERT INTO graph_raw_sources (account_id, mailbox_key, message_id, raw_data) VALUES ('\(accountID)', '\(mailboxKey)', 'm-legacy-1', ?);",
                blob: legacyRaw
            )
        }

        let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: dbURL, cipher: cipher)
        #expect(try await store.message(accountID: accountID, mailboxKey: mailboxKey, messageID: "m-legacy-1")?
            .subject == "Legacy Graph Plaintext")
        #expect(try await store.cachedBody(accountID: accountID, mailboxKey: mailboxKey, messageID: "m-legacy-1")?
            .plainText == "Legacy Graph body")
        #expect(try await store
            .cachedRawMessageData(accountID: accountID, mailboxKey: mailboxKey, messageID: "m-legacy-1") == legacyRaw)

        // Next write encrypts the row with BRV1.
        try await store.upsertMessages([legacyHeader], accountID: accountID, mailboxKey: mailboxKey)
        try Self.checkpointWAL(at: dbURL)
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT header_json FROM graph_messages WHERE message_id = 'm-legacy-1';"
        )))
    }

    @Test("fails closed when opened with wrong key or when persisted Graph ciphertext is tampered")
    func failsClosedOnWrongKeyAndTampering() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let writerCipher = LocalStoreCipher.ephemeral()
        let wrongCipher = LocalStoreCipher.ephemeral()
        let accountID = "msgraph:tamper@contoso.com"
        let mailboxKey = "primary"
        let header = MessageHeader(
            id: "m-1",
            threadID: "c-1",
            folderID: "inbox",
            from: Correspondent(name: "Alice", email: "alice@contoso.com"),
            to: [Correspondent(name: "Bob", email: "bob@contoso.com")],
            subject: "Encrypted Graph Mail",
            snippet: "Protected snippet",
            date: Date(timeIntervalSince1970: 1_796_301_000)
        )

        do {
            let store = try SQLiteMicrosoftGraphAccountStore(databaseURL: dbURL, cipher: writerCipher)
            try await store.upsertMessages([header], accountID: accountID, mailboxKey: mailboxKey)
            try await store.storeBody(
                MessageBody(messageID: "m-1", html: nil, plainText: "Secret Graph body"),
                accountID: accountID,
                mailboxKey: mailboxKey
            )
            try await store.storeRawMessageData(
                Data("Secret raw MIME".utf8),
                accountID: accountID,
                mailboxKey: mailboxKey,
                messageID: "m-1"
            )
            try await store.storeAttachment(
                Data("Secret attachment".utf8),
                accountID: accountID,
                mailboxKey: mailboxKey,
                attachmentID: "a-1"
            )
        }

        let wrongStore = try SQLiteMicrosoftGraphAccountStore(databaseURL: dbURL, cipher: wrongCipher)
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.message(accountID: accountID, mailboxKey: mailboxKey, messageID: "m-1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.cachedBody(accountID: accountID, mailboxKey: mailboxKey, messageID: "m-1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.cachedRawMessageData(accountID: accountID, mailboxKey: mailboxKey, messageID: "m-1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.cachedAttachment(accountID: accountID, mailboxKey: mailboxKey, attachmentID: "a-1")
        }

        // Flip a ciphertext byte directly in SQLite and verify the original writer key fails closed.
        var tampered = try Self.readBlob(dbURL, "SELECT header_json FROM graph_messages WHERE message_id = 'm-1';")
        tampered[tampered.count - 1] ^= 0xFF
        try Self.withSQLite(at: dbURL) { db in
            try Self.insertBlob(
                db,
                sql: "UPDATE graph_messages SET header_json = ? WHERE message_id = 'm-1';",
                blob: tampered
            )
        }

        let writerReopened = try SQLiteMicrosoftGraphAccountStore(databaseURL: dbURL, cipher: writerCipher)
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await writerReopened.message(accountID: accountID, mailboxKey: mailboxKey, messageID: "m-1")
        }
    }

    // MARK: Helpers

    private static func makeTempDatabaseURL() -> (URL, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-graph-enc-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("microsoft-graph-cache.sqlite"))
    }

    private static func checkpointWAL(at url: URL) throws {
        try withSQLite(at: url) { db in
            try exec(db, "PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    private static func readBlob(_ url: URL, _ sql: String) throws -> Data {
        try withSQLite(at: url) { db in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw MicrosoftGraphAccountStoreError.databaseFailure
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw MicrosoftGraphAccountStoreError.databaseFailure
            }
            let count = Int(sqlite3_column_bytes(statement, 0))
            guard count > 0, let pointer = sqlite3_column_blob(statement, 0) else {
                return Data()
            }
            return Data(bytes: pointer, count: count)
        }
    }

    private static func readText(_ url: URL, _ sql: String) throws -> String {
        try withSQLite(at: url) { db in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw MicrosoftGraphAccountStoreError.databaseFailure
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let pointer = sqlite3_column_text(statement, 0)
            else {
                throw MicrosoftGraphAccountStoreError.databaseFailure
            }
            return String(cString: pointer)
        }
    }

    private static func withSQLite<T>(at url: URL, _ body: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw MicrosoftGraphAccountStoreError.openFailed
        }
        defer { sqlite3_close(db) }
        return try body(db)
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw MicrosoftGraphAccountStoreError.databaseFailure
        }
    }

    private static func insertBlob(_ db: OpaquePointer, sql: String, blob: Data) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw MicrosoftGraphAccountStoreError.databaseFailure
        }
        defer { sqlite3_finalize(statement) }
        _ = blob.withUnsafeBytes { rawBuffer in
            sqlite3_bind_blob(statement, 1, rawBuffer.baseAddress, Int32(rawBuffer.count), transient)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw MicrosoftGraphAccountStoreError.databaseFailure
        }
    }
}
