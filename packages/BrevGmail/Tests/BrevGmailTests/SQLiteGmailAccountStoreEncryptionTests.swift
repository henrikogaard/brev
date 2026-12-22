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

@Suite("SQLiteGmailAccountStore Layer B encryption")
struct SQLiteGmailAccountStoreEncryptionTests {
    @Test("encrypts persisted messages, bodies, raw sources, attachments, drafts, scheduled sends, and label names at rest")
    func persistedPayloadsAreEncryptedAndLeakZeroPlaintext() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cipher = LocalStoreCipher.ephemeral()
        let accountID = "gmail-api:sub-enc-1"

        let secretLabelName = "PrivateLegalLabelToken"
        let secretSubject = "ConfidentialGmailSubjectToken"
        let secretSnippet = "ConfidentialGmailSnippetToken"
        let secretBodyText = "ConfidentialGmailBodyToken"
        let secretRawBlobText = "ConfidentialGmailRawBlobMIMEToken"
        let secretRawTextSource = "ConfidentialGmailRawTextSourceToken"
        let secretAttachmentText = "ConfidentialGmailAttachmentBytesToken"
        let secretDraftBody = "ConfidentialGmailStagedDraftBodyToken"
        let secretStagedAttachmentText = "ConfidentialGmailStagedAttachmentToken"
        let secretScheduledSubject = "ConfidentialGmailScheduledSubjectToken"
        let secretScheduledMIME = "ConfidentialGmailScheduledMIMEToken"

        let dueDate = Date(timeIntervalSince1970: 1_800_000_000)

        do {
            let store = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: cipher)
            let message = GmailMessage(
                id: "msg-1",
                threadID: "thr-1",
                labelIDs: ["INBOX", "LBL-PRIV"],
                snippet: secretSnippet,
                internalDate: "1796120000000",
                payload: GmailMessagePart(
                    mimeType: "text/plain",
                    headers: [
                        GmailMessageHeader(name: "Subject", value: secretSubject),
                        GmailMessageHeader(name: "From", value: "Alice <alice@example.org>")
                    ]
                )
            )
            let snapshot = GmailAccountSnapshot(
                accountID: accountID,
                state: GmailAccountState(accountID: accountID, emailAddress: "user@example.org", historyID: "100"),
                labels: [
                    GmailLabel(id: "INBOX", name: "Inbox"),
                    GmailLabel(id: "LBL-PRIV", name: secretLabelName)
                ],
                messages: [message]
            )
            try await store.replaceSnapshot(snapshot)
            try await store.storeBody(
                MessageBody(messageID: "msg-1", html: "<p>\(secretBodyText)</p>", plainText: secretBodyText),
                accountID: accountID
            )
            try await store.storeRawMessageData(
                Data("From: alice@example.org\r\n\r\n\(secretRawBlobText)\r\n".utf8),
                accountID: accountID,
                messageID: "msg-1"
            )
            try await store.storeRawSource(
                "From: alice@example.org\r\n\r\n\(secretRawTextSource)\r\n",
                accountID: accountID,
                messageID: "msg-text-only"
            )
            try await store.storeAttachment(
                Data(secretAttachmentText.utf8),
                accountID: accountID,
                attachmentID: "att-1"
            )
            try await store.setDraft(
                Draft(id: "draft-1", subject: "StagedDraftSubject", htmlBody: "<p>\(secretDraftBody)</p>"),
                accountID: accountID
            )
            try await store.setAttachment(
                GmailStagedAttachment(
                    id: "staged-att-1",
                    draftID: "draft-1",
                    filename: "secret.txt",
                    mimeType: "text/plain",
                    data: Data(secretStagedAttachmentText.utf8)
                ),
                accountID: accountID
            )
            try await store.enqueueScheduledSend(
                Draft(id: "sched-1", subject: secretScheduledSubject, htmlBody: "<p>Scheduled</p>", scheduledFor: dueDate),
                rawMIME: Data("Subject: \(secretScheduledSubject)\r\n\r\n\(secretScheduledMIME)\r\n".utf8),
                accountID: accountID
            )
        }

        try Self.checkpointWAL(at: dbURL)

        // Direct SQL verification: every payload column starts with BRV1 / BRV1:.
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT message_json FROM gmail_messages WHERE message_id = 'msg-1';"
        )))
        #expect(try LocalStoreCipher.isEncryptedString(Self.readText(
            dbURL,
            "SELECT name FROM gmail_labels WHERE label_id = 'LBL-PRIV';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT body_json FROM gmail_bodies WHERE message_id = 'msg-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT raw_source FROM gmail_raw_sources WHERE message_id = 'msg-1';"
        )))
        #expect(try LocalStoreCipher.isEncryptedString(Self.readText(
            dbURL,
            "SELECT raw_source FROM gmail_raw_sources WHERE message_id = 'msg-text-only';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT data FROM gmail_attachments WHERE attachment_id = 'att-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT draft_json FROM gmail_staged_drafts WHERE draft_id = 'draft-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT attachment_json FROM gmail_staged_attachments WHERE attachment_id = 'staged-att-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT draft_json FROM gmail_scheduled_sends WHERE draft_id = 'sched-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT mime FROM gmail_scheduled_sends WHERE draft_id = 'sched-1';"
        )))

        // Raw file bytes on disk contain zero plaintext markers.
        let diskBytes = try Data(contentsOf: dbURL)
        for token in [
            secretLabelName,
            secretSubject,
            secretSnippet,
            secretBodyText,
            secretRawBlobText,
            secretRawTextSource,
            secretAttachmentText,
            secretDraftBody,
            secretStagedAttachmentText,
            secretScheduledSubject,
            secretScheduledMIME
        ] {
            #expect(diskBytes.range(of: Data(token.utf8)) == nil)
        }

        // Reopen with same cipher: verify bounded queries, search pages, scheduled sends, and reads all work.
        let reopened = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: cipher)
        #expect(try await reopened.labels(accountID: accountID).first(where: { $0.id == "LBL-PRIV" })?.name == secretLabelName)
        #expect(try await reopened.boundedMessages(accountID: accountID, labelID: "INBOX", since: nil, limit: 10)
            .first?.snippet == secretSnippet)
        #expect(try await reopened.allMailMessages(accountID: accountID, since: nil, limit: 10).map(\.id) == ["msg-1"])
        #expect(try await reopened.cachedSearchPage(accountID: accountID, afterMessageID: nil, limit: 10).map(\.id) == ["msg-1"])
        #expect(try await reopened.cachedConversationMessages(
            accountID: accountID,
            threadID: "thr-1",
            afterMessageID: nil,
            limit: 10
        ).map(\.id) == ["msg-1"])
        #expect(try await reopened.cachedBody(accountID: accountID, messageID: "msg-1")?.plainText == secretBodyText)
        let maybeRawBlobData = try await reopened.cachedRawMessageData(accountID: accountID, messageID: "msg-1")
        let rawBlobData = try #require(maybeRawBlobData)
        #expect(String(decoding: rawBlobData, as: UTF8.self).contains(secretRawBlobText))
        #expect(try await reopened.cachedRawMessageData(accountID: accountID, messageID: "msg-text-only") == nil)
        #expect(try await reopened.cachedRawSource(accountID: accountID, messageID: "msg-text-only")?
            .contains(secretRawTextSource) == true)
        #expect(try await reopened
            .cachedAttachment(accountID: accountID, attachmentID: "att-1") == Data(secretAttachmentText.utf8))
        #expect(try await reopened.draft(accountID: accountID, draftID: "draft-1")?.htmlBody == "<p>\(secretDraftBody)</p>")
        #expect(try await reopened.attachment(accountID: accountID, attachmentID: "staged-att-1")?.data ==
            Data(secretStagedAttachmentText.utf8))

        let pendingScheduled = try await reopened.scheduledSends(accountID: accountID)
        #expect(pendingScheduled.count == 1)
        #expect(pendingScheduled.first?.subject == secretScheduledSubject)

        let maybeClaimed = try await reopened.claimScheduledSend(
            accountID: accountID,
            draftID: "sched-1",
            now: dueDate
        )
        let claimed = try #require(maybeClaimed)
        #expect(claimed.draft.subject == secretScheduledSubject)
        #expect(String(decoding: claimed.rawMIME, as: UTF8.self).contains(secretScheduledMIME))
    }

    @Test("reads pre-upgrade legacy plaintext Gmail rows transparently and re-encrypts on write")
    func legacyPlaintextCompatibility() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cipher = LocalStoreCipher.ephemeral()
        let accountID = "gmail-api:legacy-1"

        // Initialize empty schema first, then seed unencrypted legacy rows directly via SQLite.
        _ = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: cipher)

        let legacyMessage = GmailMessage(
            id: "legacy-m1",
            threadID: "legacy-t1",
            labelIDs: ["INBOX"],
            snippet: "LegacySnippet",
            internalDate: "1796000000000"
        )
        let legacyBody = MessageBody(messageID: "legacy-m1", plainText: "LegacyBodyText")
        let legacyDraft = Draft(
            id: "legacy-d1",
            subject: "LegacyDraftSubject",
            htmlBody: "<p>Legacy</p>",
            scheduledFor: Date(timeIntervalSince1970: 1_800_000_000)
        )

        try Self.insertLegacyRows(
            at: dbURL,
            accountID: accountID,
            message: legacyMessage,
            body: legacyBody,
            draft: legacyDraft
        )

        let store = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: cipher)
        #expect(try await store.labels(accountID: accountID).first?.name == "LegacyPlainLabel")
        #expect(try await store.message(accountID: accountID, messageID: "legacy-m1")?.snippet == "LegacySnippet")
        #expect(try await store.cachedBody(accountID: accountID, messageID: "legacy-m1")?.plainText == "LegacyBodyText")
        #expect(try await store.cachedRawSource(accountID: accountID, messageID: "legacy-m1") == "LegacyRawSourceText")
        #expect(try await store.cachedAttachment(accountID: accountID, attachmentID: "legacy-att") == Data("LegacyAttBytes".utf8))
        #expect(try await store.draft(accountID: accountID, draftID: "legacy-d1")?.subject == "LegacyDraftSubject")
        #expect(try await store.scheduledSends(accountID: accountID).first?.subject == "LegacyDraftSubject")

        // Next write encrypts with BRV1.
        try await store.storeBody(MessageBody(messageID: "legacy-m1", plainText: "UpdatedEncryptedBody"), accountID: accountID)
        let rawBodyAfterWrite = try Self.readBlob(
            dbURL,
            "SELECT body_json FROM gmail_bodies WHERE message_id = 'legacy-m1';"
        )
        #expect(LocalStoreCipher.isEncrypted(rawBodyAfterWrite))
    }

    @Test("fails closed when opened with wrong key or when persisted ciphertext is tampered")
    func wrongKeyAndTamperingFailClosed() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let writerCipher = LocalStoreCipher.ephemeral()
        let wrongCipher = LocalStoreCipher.ephemeral()
        let accountID = "gmail-api:fail-closed"

        do {
            let store = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: writerCipher)
            try await store.replaceSnapshot(GmailAccountSnapshot(
                accountID: accountID,
                state: GmailAccountState(accountID: accountID, emailAddress: "fc@example.org", historyID: "1"),
                labels: [GmailLabel(id: "INBOX", name: "Inbox")],
                messages: [GmailMessage(id: "m1", threadID: "t1", labelIDs: ["INBOX"], snippet: "Secret")]
            ))
            try await store.storeBody(MessageBody(messageID: "m1", plainText: "SecretBody"), accountID: accountID)
            try await store.storeRawMessageData(Data("SecretMIME".utf8), accountID: accountID, messageID: "m1")
            try await store.storeAttachment(Data("SecretAtt".utf8), accountID: accountID, attachmentID: "a1")
            try await store.enqueueScheduledSend(
                Draft(id: "s1", subject: "SecretSched", scheduledFor: Date(timeIntervalSince1970: 1_800_000_000)),
                rawMIME: Data("SecretSchedMIME".utf8),
                accountID: accountID
            )
        }

        let wrongStore = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: wrongCipher)
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.messages(accountID: accountID)
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.labels(accountID: accountID)
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.cachedBody(accountID: accountID, messageID: "m1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.cachedRawMessageData(accountID: accountID, messageID: "m1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.cachedAttachment(accountID: accountID, attachmentID: "a1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.scheduledSends(accountID: accountID)
        }

        // Flip a byte in gmail_messages.message_json and verify original key fails closed.
        var tampered = try Self.readBlob(dbURL, "SELECT message_json FROM gmail_messages WHERE message_id = 'm1';")
        tampered[tampered.count - 1] ^= 0xFF
        try Self.updateBlob(dbURL, "UPDATE gmail_messages SET message_json = ? WHERE message_id = 'm1';", blob: tampered)

        let originalStore = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: writerCipher)
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await originalStore.message(accountID: accountID, messageID: "m1")
        }
    }

    // MARK: - Helpers

    @Test("a replaced key names lost drafts and scheduled sends and keeps readable ones", arguments: [true, false])
    func replacedKeyReportsLosses(hasFingerprint: Bool) async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        let keyA = try LocalStoreCipher(rawKeyData: Data(repeating: 0xA1, count: 32))
        let keyB = try LocalStoreCipher(rawKeyData: Data(repeating: 0xB2, count: 32))
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        let writer = "gmail-api:sub-writer", other = "gmail-api:sub-other"
        do {
            let store = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: keyA)
            for (id, email) in [(writer, "writer@example.test"), (other, "other@example.test")] {
                try await store.replaceSnapshot(GmailAccountSnapshot(
                    accountID: id,
                    state: GmailAccountState(accountID: id, emailAddress: email, historyID: "77"),
                    labels: [GmailLabel(id: "INBOX", name: "INBOX")],
                    messages: [GmailMessage(id: "m-1", threadID: "t-1", labelIDs: ["INBOX"], snippet: "Hello")]
                ))
            }
            try await store.setDraft(Draft(id: "local", subject: "Never saved"), accountID: writer)
            for id in ["a-1", "a-2"] {
                try await store.setAttachment(
                    GmailStagedAttachment(
                        id: id,
                        draftID: "local",
                        filename: "offer.pdf",
                        mimeType: "application/pdf",
                        data: Data("PDF".utf8)
                    ),
                    accountID: writer
                )
            }
            try await store.setDraft(Draft(id: "saved", remoteID: "r-1", subject: "Also at Gmail"), accountID: writer)
            for id in ["s-1", "s-2"] {
                try await store.enqueueScheduledSend(
                    Draft(id: id, subject: "Later", scheduledFor: due), rawMIME: Data("Subject: Later\r\n\r\nHi".utf8),
                    accountID: writer
                )
            }
        }
        // Compose state from before payload encryption.
        try Self.updateBlob(
            dbURL, "INSERT INTO gmail_staged_drafts VALUES ('\(writer)', 'legacy', NULL, ?);",
            blob: JSONEncoder().encode(Draft(id: "legacy", subject: "From 0.3.0"))
        )
        if !hasFingerprint { try Self.execute(dbURL, "DROP TABLE local_store_key;") }

        var reports: [[LocalStoreRecoveryLoss]] = []
        let store = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: keyB) { reports.append($0) }
        #expect(reports.map { $0.filter { $0 != .init(accountName: "other@example.test") } } == [
            [.init(accountName: "writer@example.test", localDrafts: 1, savedDrafts: 1, scheduledSends: 2)]
        ])
        for id in [writer, other] {
            let state = try #require(try await store.accountState(accountID: id))
            #expect(state.historyID == nil)
            #expect(try await store.messages(accountID: id).isEmpty)
            #expect(try await store.labels(accountID: id).isEmpty)
        }
        #expect(try await store.draft(accountID: writer, draftID: "local") == nil)
        #expect(try await store.draft(accountID: writer, draftID: "legacy")?.subject == "From 0.3.0")
        #expect(try await store.attachment(accountID: writer, attachmentID: "a-1") == nil)
        #expect(try await store.scheduledSends(accountID: writer).isEmpty)

        _ = try SQLiteGmailAccountStore(databaseURL: dbURL, cipher: keyB) { reports.append($0) }
        #expect(reports.count == 1)
    }

    private static func execute(_ url: URL, _ sql: String) throws {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    private static func makeTempDatabaseURL() -> (directory: URL, databaseURL: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-gmail-enc-\(UUID().uuidString)", isDirectory: true)
        return (dir, dir.appendingPathComponent("gmail.sqlite", isDirectory: false))
    }

    private static func checkpointWAL(at url: URL) throws {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil) == SQLITE_OK)
    }

    private static func readBlob(_ url: URL, _ sql: String) throws -> Data {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_step(stmt) == SQLITE_ROW)
        let bytes = try #require(sqlite3_column_blob(stmt, 0))
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
    }

    private static func readText(_ url: URL, _ sql: String) throws -> String {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        try #require(sqlite3_step(stmt) == SQLITE_ROW)
        let ptr = try #require(sqlite3_column_text(stmt, 0))
        return String(cString: ptr)
    }

    private static func updateBlob(_ url: URL, _ sql: String, blob: Data) throws {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = blob.withUnsafeBytes { bytes in
            sqlite3_bind_blob(stmt, 1, bytes.baseAddress, Int32(blob.count), transient)
        }
        try #require(sqlite3_step(stmt) == SQLITE_DONE)
    }

    private static func insertLegacyRows(
        at url: URL,
        accountID: String,
        message: GmailMessage,
        body: MessageBody,
        draft: Draft
    ) throws {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        try #require(sqlite3_exec(
            db,
            """
            INSERT INTO gmail_accounts (account_id, email_address, history_id) VALUES ('\(accountID)', 'legacy@example.org', '1');
            INSERT INTO gmail_labels (account_id, label_id, name) VALUES ('\(accountID)', 'INBOX', 'LegacyPlainLabel');
            INSERT INTO gmail_raw_sources (account_id, message_id, raw_source) VALUES ('\(
                accountID
            )', 'legacy-m1', 'LegacyRawSourceText');
            """,
            nil, nil, nil
        ) == SQLITE_OK)

        let msgData = try JSONEncoder().encode(message)
        var msgStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO gmail_messages (account_id, message_id, thread_id, internal_date, header_date, content_hash, message_json) VALUES (?, 'legacy-m1', 'legacy-t1', 1796000000000, 1796000000, 1, ?);",
            -1, &msgStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(msgStmt) }
        sqlite3_bind_text(msgStmt, 1, accountID, -1, transient)
        _ = msgData.withUnsafeBytes { sqlite3_bind_blob(msgStmt, 2, $0.baseAddress, Int32(msgData.count), transient) }
        try #require(sqlite3_step(msgStmt) == SQLITE_DONE)

        let bodyData = try JSONEncoder().encode(body)
        var bodyStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO gmail_bodies (account_id, message_id, body_json) VALUES (?, 'legacy-m1', ?);",
            -1, &bodyStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(bodyStmt) }
        sqlite3_bind_text(bodyStmt, 1, accountID, -1, transient)
        _ = bodyData.withUnsafeBytes { sqlite3_bind_blob(bodyStmt, 2, $0.baseAddress, Int32(bodyData.count), transient) }
        try #require(sqlite3_step(bodyStmt) == SQLITE_DONE)

        let attData = Data("LegacyAttBytes".utf8)
        var attStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO gmail_attachments (account_id, attachment_id, data) VALUES (?, 'legacy-att', ?);",
            -1, &attStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(attStmt) }
        sqlite3_bind_text(attStmt, 1, accountID, -1, transient)
        _ = attData.withUnsafeBytes { sqlite3_bind_blob(attStmt, 2, $0.baseAddress, Int32(attData.count), transient) }
        try #require(sqlite3_step(attStmt) == SQLITE_DONE)

        let draftData = try JSONEncoder().encode(draft)
        var draftStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO gmail_staged_drafts (account_id, draft_id, draft_json) VALUES (?, 'legacy-d1', ?);",
            -1, &draftStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(draftStmt) }
        sqlite3_bind_text(draftStmt, 1, accountID, -1, transient)
        _ = draftData.withUnsafeBytes { sqlite3_bind_blob(draftStmt, 2, $0.baseAddress, Int32(draftData.count), transient) }
        try #require(sqlite3_step(draftStmt) == SQLITE_DONE)

        let mimeData = Data("LegacyScheduledMIME".utf8)
        var schedStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO gmail_scheduled_sends (account_id, draft_id, draft_json, mime, scheduled_at) VALUES (?, 'legacy-d1', ?, ?, 1800000000);",
            -1, &schedStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(schedStmt) }
        sqlite3_bind_text(schedStmt, 1, accountID, -1, transient)
        _ = draftData.withUnsafeBytes { sqlite3_bind_blob(schedStmt, 2, $0.baseAddress, Int32(draftData.count), transient) }
        _ = mimeData.withUnsafeBytes { sqlite3_bind_blob(schedStmt, 3, $0.baseAddress, Int32(mimeData.count), transient) }
        try #require(sqlite3_step(schedStmt) == SQLITE_DONE)
    }
}
