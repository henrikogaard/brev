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

@Suite("SQLiteJMAPAccountStore Layer B encryption")
struct SQLiteJMAPAccountStoreEncryptionTests {
    @Test("encrypts all persisted JMAP payloads with BRV1 and leaves zero plaintext in the sqlite file")
    func persistedPayloadsAreEncryptedOnDisk() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cipher = LocalStoreCipher.ephemeral()
        let accountID = "jmap:enc@fastmail.com"
        let baseDate = Date(timeIntervalSince1970: 1_796_200_000)

        let secretIdentityName = "ConfidentialJMAPIdentityName"
        let secretSignature = "ConfidentialJMAPSignatureToken"
        let secretMailboxName = "ConfidentialJMAPFolderName"
        let secretSubject = "ConfidentialJMAPSubjectToken"
        let secretSnippet = "ConfidentialJMAPSnippetToken"
        let secretSenderName = "ConfidentialJMAPSenderName"
        let secretBodyText = "ConfidentialJMAPBodyPlainToken"
        let secretBodyHTML = "ConfidentialJMAPBodyHTMLToken"
        let secretRawMIME = "ConfidentialJMAPRawSourceToken"

        do {
            let store = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: cipher)
            try await store.saveAccountState(JMAPAccountSyncState(
                accountID: accountID,
                primaryAccountID: "u999",
                mailboxState: "mb-1",
                emailState: "em-1",
                identities: [
                    JMAPIdentity(
                        id: "id-1",
                        name: secretIdentityName,
                        email: "alias@private.example",
                        textSignature: secretSignature,
                        htmlSignature: "<p>\(secretSignature)</p>"
                    )
                ],
                capabilities: [
                    JMAPCapability.submission: .object(["maxDelayedSend": .int(86400)])
                ],
                lastSuccessfulSyncAt: baseDate
            ))
            try await store.replaceMailboxes(
                [JMAPMailbox(id: "mb-secret", name: secretMailboxName, role: nil, sortOrder: 1, totalEmails: 1, unreadEmails: 1)],
                mailboxState: "mb-1",
                accountID: accountID
            )
            let header = MessageHeader(
                id: "e-enc-1",
                threadID: "t-enc-1",
                folderID: "mb-secret",
                from: Correspondent(name: secretSenderName, email: "sender@private.example"),
                to: [Correspondent(name: "Recipient", email: "enc@fastmail.com")],
                subject: secretSubject,
                snippet: secretSnippet,
                date: baseDate,
                internalDate: baseDate,
                isRead: false,
                isFlagged: true,
                hasAttachments: true,
                messageID: "<e-enc-1@private.example>"
            )
            try await store.replaceFolderHeaders(
                [header],
                blobIDsByMessageID: ["e-enc-1": "blob-1"],
                serverReceivedAtByMessageID: ["e-enc-1": baseDate],
                accountID: accountID,
                folderID: "mb-secret"
            )
            try await store.saveBody(
                MessageBody(
                    messageID: "e-enc-1",
                    html: "<p>\(secretBodyHTML)</p>",
                    plainText: secretBodyText
                ),
                accountID: accountID
            )
            try await store.saveRawSource(
                Data("From: sender@private.example\r\nSubject: \(secretSubject)\r\n\r\n\(secretRawMIME)\r\n".utf8),
                accountID: accountID,
                messageID: "e-enc-1"
            )
        }

        try Self.checkpointWAL(at: dbURL)

        // Direct SQL inspection: every payload BLOB starts with BRV1.
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT identities_json FROM jmap_accounts WHERE account_id = '\(accountID)';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT capabilities_json FROM jmap_accounts WHERE account_id = '\(accountID)';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT folder_json FROM jmap_mailboxes WHERE mailbox_id = 'mb-secret';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT header_json FROM jmap_headers WHERE message_id = 'e-enc-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT body_json FROM jmap_bodies WHERE message_id = 'e-enc-1';"
        )))
        #expect(try LocalStoreCipher.isEncrypted(Self.readBlob(
            dbURL,
            "SELECT raw_data FROM jmap_raw_sources WHERE message_id = 'e-enc-1';"
        )))

        // Raw file bytes on disk after WAL truncate contain ZERO plaintext tokens.
        let diskBytes = try Data(contentsOf: dbURL)
        for token in [
            secretIdentityName,
            secretSignature,
            secretMailboxName,
            secretSubject,
            secretSnippet,
            secretSenderName,
            secretBodyText,
            secretBodyHTML,
            secretRawMIME
        ] {
            #expect(diskBytes.range(of: Data(token.utf8)) == nil)
        }

        // Reopen with same cipher: verify bounded reads, conversation reads, and offline search work.
        let reopened = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: cipher)
        #expect(try await reopened.accountState(accountID: accountID)?.identities.first?.textSignature == secretSignature)
        #expect(try await reopened.mailboxes(accountID: accountID).first?.name == secretMailboxName)
        #expect(try await reopened.headers(accountID: accountID, folderID: "mb-secret", limit: 5, since: baseDate)
            .first?.subject == secretSubject)
        #expect(try await reopened.conversationHeaders(accountID: accountID, threadID: "t-enc-1").map(\.id) == ["e-enc-1"])
        let searchMatches = try await reopened.searchCachedHeaders(
            accountID: accountID,
            query: SearchQuery(text: secretSubject, hasAttachments: true, isUnread: true, isFlagged: true, execution: .cacheOnly)
        )
        #expect(searchMatches.map(\.id) == ["e-enc-1"])
        #expect(try await reopened.body(accountID: accountID, messageID: "e-enc-1")?.plainText == secretBodyText)
        let maybeRaw = try await reopened.rawSource(accountID: accountID, messageID: "e-enc-1")
        let loadedRaw = try #require(maybeRaw)
        #expect(String(decoding: loadedRaw, as: UTF8.self).contains(secretRawMIME))
    }

    @Test("reads pre-upgrade legacy plaintext JMAP rows transparently and re-encrypts on write")
    func legacyPlaintextCompatibility() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cipher = LocalStoreCipher.ephemeral()
        let accountID = "jmap:legacy@example.org"
        let baseDate = Date(timeIntervalSince1970: 1_796_000_000)

        // Create schema, then inject raw plaintext JSON / binary payloads via SQLite.
        _ = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: cipher)
        try Self.seedLegacyPlaintextRows(at: dbURL, accountID: accountID, date: baseDate)

        let store = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: cipher)
        #expect(try await store.accountState(accountID: accountID)?.identities.first?.name == "LegacyUser")
        #expect(try await store.mailboxes(accountID: accountID).first?.name == "LegacyInbox")
        #expect(try await store.header(accountID: accountID, folderID: "mb-1", messageID: "m-leg")?
            .subject == "LegacyJMAPSubject")
        #expect(try await store.body(accountID: accountID, messageID: "m-leg")?.plainText == "LegacyJMAPBody")
        #expect(try await store.rawSource(accountID: accountID, messageID: "m-leg") == Data("LegacyJMAPRaw".utf8))

        // Next write re-encrypts the row with BRV1.
        _ = try await store.updateHeaders(accountID: accountID, messageIDs: ["m-leg"]) { $0.isRead = true }
        let rawHeaderAfterUpdate = try Self.readBlob(
            dbURL,
            "SELECT header_json FROM jmap_headers WHERE message_id = 'm-leg';"
        )
        #expect(LocalStoreCipher.isEncrypted(rawHeaderAfterUpdate))
        #expect(try await store.header(accountID: accountID, folderID: "mb-1", messageID: "m-leg")?.isRead == true)
    }

    @Test("fails closed when opened with wrong key or when persisted JMAP ciphertext is tampered")
    func wrongKeyAndTamperingFailClosed() async throws {
        let (dir, dbURL) = Self.makeTempDatabaseURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let writerCipher = LocalStoreCipher.ephemeral()
        let wrongCipher = LocalStoreCipher.ephemeral()
        let accountID = "jmap:fail-closed@example.org"
        let now = Date(timeIntervalSince1970: 1_796_100_000)

        do {
            let store = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: writerCipher)
            try await store.saveAccountState(JMAPAccountSyncState(accountID: accountID, emailState: "s1"))
            try await store.replaceMailboxes(
                [JMAPMailbox(id: "mb-1", name: "Inbox", role: "inbox")],
                accountID: accountID
            )
            let header = MessageHeader(
                id: "m1",
                threadID: "t1",
                folderID: "mb-1",
                from: Correspondent(email: "a@example.org"),
                subject: "Protected",
                snippet: "",
                date: now
            )
            try await store.upsertHeaders([header], blobIDsByMessageID: [:], accountID: accountID)
            try await store.saveBody(MessageBody(messageID: "m1", plainText: "ProtectedBody"), accountID: accountID)
            try await store.saveRawSource(Data("ProtectedRaw".utf8), accountID: accountID, messageID: "m1")
        }

        let wrongStore = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: wrongCipher)
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.accountState(accountID: accountID)
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.mailboxes(accountID: accountID)
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.headers(accountID: accountID, folderID: "mb-1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.header(accountID: accountID, folderID: "mb-1", messageID: "m1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.conversationHeaders(accountID: accountID, threadID: "t1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.searchCachedHeaders(
                accountID: accountID,
                query: SearchQuery(text: "Protected", execution: .cacheOnly)
            )
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.body(accountID: accountID, messageID: "m1")
        }
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await wrongStore.rawSource(accountID: accountID, messageID: "m1")
        }

        // Tamper with jmap_raw_sources.raw_data and verify original key fails closed.
        var tampered = try Self.readBlob(dbURL, "SELECT raw_data FROM jmap_raw_sources WHERE message_id = 'm1';")
        tampered[tampered.count - 1] ^= 0xFF
        try Self.updateBlob(dbURL, "UPDATE jmap_raw_sources SET raw_data = ? WHERE message_id = 'm1';", blob: tampered)

        let originalStore = try SQLiteJMAPAccountStore(databaseURL: dbURL, cipher: writerCipher)
        await #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try await originalStore.rawSource(accountID: accountID, messageID: "m1")
        }
    }

    // MARK: - Helpers

    private static func makeTempDatabaseURL() -> (directory: URL, databaseURL: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-jmap-enc-\(UUID().uuidString)", isDirectory: true)
        return (dir, dir.appendingPathComponent("jmap-cache.sqlite", isDirectory: false))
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

    private static func seedLegacyPlaintextRows(at url: URL, accountID: String, date: Date) throws {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        let identitiesData = try encoder.encode([JMAPIdentity(id: "id-leg", name: "LegacyUser", email: "legacy@example.org")])
        let capabilitiesData = try encoder.encode([String: JMAPJSONValue]())
        var acctStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO jmap_accounts (account_id, identities_json, capabilities_json) VALUES (?, ?, ?);",
            -1, &acctStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(acctStmt) }
        sqlite3_bind_text(acctStmt, 1, accountID, -1, transient)
        _ = identitiesData
            .withUnsafeBytes { sqlite3_bind_blob(acctStmt, 2, $0.baseAddress, Int32(identitiesData.count), transient) }
        _ = capabilitiesData.withUnsafeBytes { sqlite3_bind_blob(
            acctStmt,
            3,
            $0.baseAddress,
            Int32(capabilitiesData.count),
            transient
        ) }
        try #require(sqlite3_step(acctStmt) == SQLITE_DONE)

        let mailboxData = try encoder.encode(JMAPMailbox(id: "mb-1", name: "LegacyInbox", role: "inbox"))
        var mbStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO jmap_mailboxes (account_id, mailbox_id, sort_order, unread_count, total_count, folder_json) VALUES (?, 'mb-1', 0, 0, 1, ?);",
            -1, &mbStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(mbStmt) }
        sqlite3_bind_text(mbStmt, 1, accountID, -1, transient)
        _ = mailboxData.withUnsafeBytes { sqlite3_bind_blob(mbStmt, 2, $0.baseAddress, Int32(mailboxData.count), transient) }
        try #require(sqlite3_step(mbStmt) == SQLITE_DONE)

        let headerData = try encoder.encode(MessageHeader(
            id: "m-leg",
            threadID: "t-leg",
            folderID: "mb-1",
            from: Correspondent(email: "from@example.org"),
            subject: "LegacyJMAPSubject",
            snippet: "LegacySnippet",
            date: date
        ))
        var hdrStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO jmap_headers (account_id, folder_id, message_id, thread_id, received_at, is_read, is_flagged, has_attachments, header_json) VALUES (?, 'mb-1', 'm-leg', 't-leg', ?, 0, 0, 0, ?);",
            -1, &hdrStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(hdrStmt) }
        sqlite3_bind_text(hdrStmt, 1, accountID, -1, transient)
        sqlite3_bind_double(hdrStmt, 2, date.timeIntervalSince1970)
        _ = headerData.withUnsafeBytes { sqlite3_bind_blob(hdrStmt, 3, $0.baseAddress, Int32(headerData.count), transient) }
        try #require(sqlite3_step(hdrStmt) == SQLITE_DONE)

        let bodyData = try encoder.encode(MessageBody(messageID: "m-leg", plainText: "LegacyJMAPBody"))
        var bodyStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO jmap_bodies (account_id, message_id, body_json) VALUES (?, 'm-leg', ?);",
            -1, &bodyStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(bodyStmt) }
        sqlite3_bind_text(bodyStmt, 1, accountID, -1, transient)
        _ = bodyData.withUnsafeBytes { sqlite3_bind_blob(bodyStmt, 2, $0.baseAddress, Int32(bodyData.count), transient) }
        try #require(sqlite3_step(bodyStmt) == SQLITE_DONE)

        let rawData = Data("LegacyJMAPRaw".utf8)
        var rawStmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(
            db,
            "INSERT INTO jmap_raw_sources (account_id, message_id, raw_data) VALUES (?, 'm-leg', ?);",
            -1, &rawStmt, nil
        ) == SQLITE_OK)
        defer { sqlite3_finalize(rawStmt) }
        sqlite3_bind_text(rawStmt, 1, accountID, -1, transient)
        _ = rawData.withUnsafeBytes { sqlite3_bind_blob(rawStmt, 2, $0.baseAddress, Int32(rawData.count), transient) }
        try #require(sqlite3_step(rawStmt) == SQLITE_DONE)
    }
}
